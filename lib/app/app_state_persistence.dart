part of 'app_state.dart';

/// 分区快照、备份恢复与应用更新前的状态落盘。
extension PersistenceState on LumioAppState {
  bool get storageRetrying => _storageRetrying;

  bool get _isStorageReadOnly =>
      _restoreWriteBlocked ||
      !_storageReady ||
      _storageReads.values.any((read) => !read.readable);

  String? get storageReadWarning {
    final affected = [
      for (final MapEntry(:key, :value) in _storageReads.entries)
        if (!value.readable)
          '${switch (key) {
            AppStoragePartition.session => '设置与会话',
            AppStoragePartition.library => '媒体库',
            AppStoragePartition.playlists => '歌单',
          }}（${switch (value.status) {
            AppStorageReadStatus.malformed => '格式异常',
            AppStorageReadStatus.unsupported => '不支持的格式或存储服务',
            _ => '读取失败',
          }}）',
    ];
    if (_restoreWriteBlocked) return '备份恢复未能安全回退，已暂停保存。请重试读取。';
    return affected.isEmpty
        ? null
        : '${affected.join('、')}。已暂停本地状态写入，避免覆盖旧数据；请重试读取。';
  }

  Future<void> retryLocalStorage() async {
    if (_storageRetrying ||
        _portableBackupBusy ||
        !_storageReady ||
        storageReadWarning == null ||
        _isUpdatingMediaSources) return;
    _storageRetrying = true;
    _notify();
    try {
      await _storageWriteTail;
      await _readLocalStorage();
      if (_storageReads.values.every((read) => read.readable)) {
        _restoreWriteBlocked = false;
      }
    } finally {
      _storageRetrying = false;
      if (!_disposed) _notify();
    }
  }

  Future<void> createBackup() async {
    if (_isStorageReadOnly || _portableBackupBusy || _storageRetrying) {
      _backupStatusMessage = '本地状态尚不可完整读取，未创建备份。';
      _notify();
      return;
    }
    final snapshot = _snapshotState();
    snapshot['settings'] = backupSettings(snapshot['settings']);
    if (platformCapabilities.supportsSubtitleEditing) {
      try {
        snapshot['subtitleProjects'] =
            await SubtitleWorkbenchRepository().snapshot();
      } catch (e) {
        _backupStatusMessage = '字幕项目备份失败，未创建不完整备份：$e';
        _notify();
        return;
      }
    }
    final info = await _appStorageRepository.createBackup(snapshot);
    if (info == null) {
      _backupStatusMessage = '当前平台暂不支持备份导出。';
    } else {
      _backupStatusMessage = '已创建备份：${info.path}';
    }
    _notify();
  }

  Future<void> restoreLatestBackup() async {
    var acquired = false;
    try {
      _beginPortableBackup();
      acquired = true;
      final revision = _storageRevision;
      final candidate = await _appStorageRepository.restoreLatestBackup();
      if (candidate == null) {
        _backupStatusMessage = '没有找到可恢复的备份。';
        return;
      }
      _validateRestoreCandidate(candidate);
      final restored = <String, Object?>{
        ...candidate,
        'settings': restoredBackupSettings(candidate['settings'], _settings),
        'backupStatusMessage': '已从最近备份恢复。',
      };
      await _commitRestoredState(restored, revision);
    } catch (error) {
      _backupStatusMessage = '未能恢复本机备份：$error';
    } finally {
      if (acquired) endPortableBackup();
      if (!_disposed) _notify();
    }
  }

  void _validateRestoreCandidate(Map<String, Object?> snapshot) {
    for (final partition in AppStoragePartition.values) {
      if (!isValidStoragePartition(snapshot, partition)) {
        throw const FormatException('备份版本或数据结构不受支持。');
      }
    }
    final ids = <String>{};
    for (final key in ['audioItems', 'videoItems']) {
      for (final raw in snapshot[key] as List) {
        final id = (raw as Map)['id'];
        if (id is! String || !ids.add(id)) {
          throw const FormatException('备份包含无效或重复的媒体 ID。');
        }
      }
    }
    if (snapshot.containsKey('subtitleProjects')) {
      final projects = snapshot['subtitleProjects'];
      final seen = <String>{};
      final uuid = RegExp(r'^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$',
          caseSensitive: false);
      if (projects is! List || projects.length > 200) {
        throw const FormatException('字幕项目结构无效。');
      }
      for (final project in projects) {
        if (project is! Map ||
            project['id'] is! String ||
            !uuid.hasMatch(project['id'] as String) ||
            !seen.add((project['id'] as String).toLowerCase()) ||
            project['schemaVersion'] != 1 ||
            project['source'] is! Map) {
          throw const FormatException('字幕项目结构无效或 ID 重复。');
        }
      }
    }
  }

  Future<void> _commitRestoredState(Map<String, Object?> snapshot, int revision,
      {bool portable = false, void Function()? onCommitted}) async {
    await _storageWriteTail;
    if (_disposed || revision != _storageRevision) {
      throw StateError('本地数据已变化，请重新选择并确认备份。');
    }
    restoreBusy.value = true;
    try {
      try {
        final storage = _appStorageRepository;
        if (portable) {
          await PortableBackupRepository().commit(snapshot);
        } else if (storage is TransactionalAppStorageRepository) {
          await (storage as TransactionalAppStorageRepository)
              .commitRestore(snapshot);
        } else {
          throw UnsupportedError('当前存储服务不支持事务恢复。');
        }
      } on PlatformException catch (error) {
        if (error.code == 'rollbackFailed') _restoreWriteBlocked = true;
        rethrow;
      }
      onCommitted?.call();
      _restoreDeferredWrites.clear();
      _storageReads = const {};
      _storageReady = true;
      _restoreWriteBlocked = false;
      if (_disposed) return;
      ++_playbackEpoch;
      _interruptionController.cancelPendingResume();
      _stopPositionTimer();
      try {
        await _playbackRepository.stop();
      } catch (_) {
        // Disk is already committed. Reload playback when the user resumes.
      }
      if (_disposed) return;
      _videoTextureId = null;
      _videoAspectRatio = null;
      _playbackError = null;
      _applyPersistedState(snapshot);
      lyricChanges.value++;
      subtitleChanges.value++;
    } finally {
      restoreBusy.value = false;
    }
  }

  Future<void> _restorePersistedState() async {
    try {
      await _readLocalStorage();
    } finally {
      await _restoreDownloadTasks();
      _lyricLibraryReady = true;
      if (!_disposed && !_isStorageReadOnly) unawaited(refreshMissingArtwork());
      if (!_disposed) _notify();
      if (!_disposed) {
        await _mediaLibraryRepository
            .setExternalOpenHandler(_handleExternalMediaOpened);
      }
    }
  }

  Future<void> _readLocalStorage() async {
    final storage = _appStorageRepository;
    Map<String, Object?>? persisted;
    var confirmedEmpty = false;
    try {
      if (storage is PartitionedAppStorageRepository) {
        final reads =
            await (storage as PartitionedAppStorageRepository).readPartitions();
        if (_disposed) return;
        _storageReads = {
          for (final partition in AppStoragePartition.values)
            partition: reads[partition] ??
                const AppStorageRead(AppStorageReadStatus.failed),
        };
        persisted = <String, Object?>{
          for (final read in _storageReads.values)
            if (read.status == AppStorageReadStatus.present) ...?read.value,
        };
        confirmedEmpty = reads.length == AppStoragePartition.values.length &&
            reads.values
                .every((read) => read.status == AppStorageReadStatus.missing);
      } else {
        persisted = await storage.load();
        if (_disposed) return;
        _storageReads = const {};
        confirmedEmpty = persisted == null;
      }
      if (persisted != null && persisted.isNotEmpty) {
        _applyPersistedState(persisted);
      }
    } catch (_) {
      _storageReads = {
        for (final partition in AppStoragePartition.values)
          partition: const AppStorageRead(AppStorageReadStatus.failed),
      };
    } finally {
      _storageReady = true;
    }
    if (_disposed) return;
    if (confirmedEmpty && !_isStorageReadOnly) {
      await _restoreLastScan();
    } else if (!_isStorageReadOnly) {
      await _rebaseReceivedMedia();
    }
    await _refreshMediaSources(notify: false);
    if (!_isStorageReadOnly && _platformCapabilities.supportsFileImport)
      _rebaseImportedMedia();
    if (!_disposed) _notify();
  }

  Future<void> _restoreLastScan() async {
    var result = await _mediaLibraryRepository.restoreLastScan();
    if (result.status != MediaLibraryScanStatus.completed || !result.hasMedia) {
      return;
    }
    result = await _fingerprintLyricScan(result);
    final playlistsRemapped =
        _applyScanResult(result, emptyCompletedMessage: '');
    _libraryStatusMessage =
        '已恢复上次扫描：${_audioItems.length} 首音频、${_videoItems.length} 个视频。';
    _saveState(partitions: <AppStoragePartition>{
      AppStoragePartition.session,
      AppStoragePartition.library,
      if (playlistsRemapped) AppStoragePartition.playlists,
    });
    _notify();
  }

  bool _applyPersistedState(Map<String, Object?> json) {
    _portableRestorePending = json['portableRestorePending'] == true;
    _portableSubtitleProjects =
        List<Object?>.from(json['subtitleProjects'] as List? ?? []);
    _restoreLyricLibrary(json);
    _restoreTransferIndex(json['receivedMedia']);
    _hiddenMediaIds = _asStringList(json['hiddenMediaIds']).toSet();
    final audioItems = visibleMediaItems(
      _dropRemovedSeedItems(_parseMediaItems(json['audioItems'])),
      _hiddenMediaIds,
    );
    final videoItems = visibleMediaItems(
      _dropRemovedSeedItems(_parseMediaItems(json['videoItems'])),
      _hiddenMediaIds,
    );

    _libraryStore.replaceAudio(audioItems);
    _libraryStore.replaceVideo(videoItems);
    final validMediaIds = _mediaIdsFor(<MediaItem>[
      ..._audioItems,
      ..._videoItems,
    ]);
    final positions = json['resumePositionsMs'];
    _resumePositions.clear();
    if (positions is Map) {
      for (final entry in positions.entries) {
        final id = entry.key;
        final value = entry.value;
        if (id is String &&
            validMediaIds.contains(id) &&
            value is int &&
            value >= 0) {
          _resumePositions[id] = value;
        }
      }
    }
    final playlists = _parsePlaylists(json['playlists']);
    _playlistsStore.replace(
        _storageReads[AppStoragePartition.library]?.readable == false
            ? playlists
            : _dropRemovedSeedPlaylists(playlists, validMediaIds));
    _queueIds = _asStringList(json['queueIds'])
        .where(validMediaIds.contains)
        .toList(growable: false);
    _recentSearches = _asStringList(json['recentSearches'])
        .where((query) => query.trim().isNotEmpty)
        .take(LumioAppState.maxRecentSearches)
        .toList(growable: false);
    final seenHistory = <String>{};
    _playbackHistoryIds = <String>[
      for (final id in _asStringList(json['playbackHistoryIds']))
        if (validMediaIds.contains(id) && seenHistory.add(id)) id,
    ].take(LumioAppState.maxPlaybackHistory).toList(growable: false);
    final settings = json['settings'];
    if (settings is Map<Object?, Object?>) {
      _settingsStore.update((current) =>
          LumioSettings.fromJson(settings.cast<String, Object?>()));
    }
    _musicSort = _enumFromName(
      MusicSort.values,
      json['musicSort']?.toString(),
      MusicSort.addedAt,
    );
    _shuffleEnabled = json['shuffleEnabled'] == true;
    _repeatMode = _enumFromName(
      RepeatMode.values,
      json['repeatMode']?.toString(),
      RepeatMode.off,
    );
    _playbackView = _enumFromName(
      PlaybackView.values,
      json['playbackView']?.toString(),
      _settings.defaultPlaybackView,
    );
    _position = Duration(milliseconds: _asInt(json['positionMs']));
    _libraryStatusMessage =
        json['libraryStatusMessage']?.toString() ?? '已恢复本地媒体库。';
    if (_libraryStatusMessage.startsWith('播放失败')) {
      _libraryStatusMessage = '已恢复本地媒体库。';
    }
    _mediaScanStatusMessage = null;
    _backupStatusMessage =
        json['backupStatusMessage']?.toString() ?? _backupStatusMessage;
    _playbackSpeed = _asDouble(json['playbackSpeed'], 1.0).clamp(0.5, 2.0);
    _abLoopStart = _durationFromMs(json['abLoopStartMs']);
    _abLoopEnd = _durationFromMs(json['abLoopEndMs']);

    final currentId = json['currentItemId']?.toString();
    _currentItem = currentId == null ? null : _findItem(currentId);
    _currentItem ??= _audioItems.isNotEmpty
        ? _audioItems.first
        : _videoItems.isNotEmpty
            ? _videoItems.first
            : null;
    _lastAudioItemId = json['lastAudioItemId']?.toString();
    _lastAudioPosition =
        Duration(milliseconds: _asInt(json['lastAudioPositionMs']));
    if (_currentItem?.kind == MediaKind.audio) {
      _rememberAudioPlayback();
    } else if (_currentItem?.kind == MediaKind.video) {
      unawaited(_playbackRepository.stop().catchError((Object _) {}));
      _restoreAudioPlayback();
    }
    // Persisted records do not guarantee that the native player has this song
    // loaded (Android's service can outlive the Flutter page/process).
    _playbackNeedsReload = true;
    _isPlaying = false;
    _playbackRepository.setSpeed(_playbackSpeed);
    _playbackRepository.setCrossfadeDuration(
      Duration(seconds: _settings.crossfadeSeconds),
    );
    _applyEqualizerPreset();
    if (_audioItems.isEmpty && _videoItems.isEmpty) {
      _libraryStatusMessage = '尚未扫描本机媒体。';
    }
    return true;
  }

  Future<void> saveLocalPlayback() async {
    if (_disposed ||
        !_lyricLibraryReady ||
        _portableBackupBusy ||
        _isStorageReadOnly ||
        _storageRetrying) return;
    final pending = _takePendingSavePartitions();
    if (_currentItem == null && pending.isEmpty) return;
    if (_currentItem != null) _recordPosition();
    await _queueStateSave(
      <AppStoragePartition>{AppStoragePartition.session, ...pending},
      checked: false,
    );
  }

  Future<void> prepareForApplicationUpdate() async {
    if (_portableBackupBusy) throw StateError('备份或恢复尚未结束，请稍后更新。');
    _cancelPendingSavePartitions();
    _recordPosition();
    await _queueStateSave(LumioAppState._allStoragePartitions, checked: true);
  }

  void _saveState({
    Set<AppStoragePartition> partitions = const <AppStoragePartition>{
      AppStoragePartition.session,
    },
  }) {
    _storageRevision++;
    if (_portableBackupBusy) {
      _restoreDeferredWrites.addAll(_takePendingSavePartitions());
      _restoreDeferredWrites.addAll(partitions);
      return;
    }
    if (_isStorageReadOnly || _storageRetrying) return;
    unawaited(_queueStateSave(partitions, checked: false));
  }

  /// 合批非关键保存，避免连续收藏或播放计数逐次构造整库快照。
  void _scheduleSave({
    Set<AppStoragePartition> partitions = const <AppStoragePartition>{
      AppStoragePartition.session,
    },
  }) {
    _storageRevision++;
    if (_portableBackupBusy) {
      _restoreDeferredWrites.addAll(_takePendingSavePartitions());
      _restoreDeferredWrites.addAll(partitions);
      return;
    }
    if (_isStorageReadOnly || _storageRetrying) return;
    _pendingSavePartitions.addAll(partitions);
    _pendingSaveTimer?.cancel();
    _pendingSaveTimer = Timer(const Duration(milliseconds: 120), () {
      _pendingSaveTimer = null;
      final pending = <AppStoragePartition>{..._pendingSavePartitions};
      _pendingSavePartitions.clear();
      if (_disposed || pending.isEmpty) return;
      unawaited(_queueStateSave(pending, checked: false));
    });
  }

  Set<AppStoragePartition> _takePendingSavePartitions() {
    _pendingSaveTimer?.cancel();
    _pendingSaveTimer = null;
    final pending = <AppStoragePartition>{..._pendingSavePartitions};
    _pendingSavePartitions.clear();
    return pending;
  }

  void _cancelPendingSavePartitions() {
    _pendingSaveTimer?.cancel();
    _pendingSaveTimer = null;
    _pendingSavePartitions.clear();
  }

  Future<void> _queueStateSave(Set<AppStoragePartition> partitions,
      {required bool checked}) {
    if (_portableBackupBusy || _isStorageReadOnly || _storageRetrying) {
      return checked
          ? Future.error(StateError('本地状态暂不可写，请先重试读取或结束恢复。'))
          : Future.value();
    }
    final snapshot = _snapshotState(partitions: partitions);
    final previous = _storageWriteTail;
    final storage = _appStorageRepository;
    Future<void> save() async {
      if (previous != null) await previous;
      if (_isStorageReadOnly) throw StateError('本地状态暂不可写。');
      if (storage is PlatformAppStorageRepository) {
        await storage.saveChecked(snapshot, partitions: partitions);
      } else {
        await storage.save(snapshot, partitions: partitions);
      }
    }

    final future = save();
    late final Future<void> tail;
    tail = future.then<void>((_) {}, onError: (Object error) {
      if (!_disposed) {
        _backupStatusMessage = '最近一次状态写入失败，修改尚未保存。';
        _notify();
      }
    }).whenComplete(() {
      if (identical(_storageWriteTail, tail)) _storageWriteTail = null;
    });
    _storageWriteTail = tail;
    return checked ? future : tail;
  }

  void _savePlaylists() {
    _saveState(
      partitions: const <AppStoragePartition>{
        AppStoragePartition.playlists,
      },
    );
  }

  Map<String, Object?> _snapshotState({
    Set<AppStoragePartition> partitions = LumioAppState._allStoragePartitions,
    bool encodeMedia = true,
  }) {
    final snapshot = <String, Object?>{'schemaVersion': 2};
    if (partitions.contains(AppStoragePartition.library)) {
      snapshot.addAll(<String, Object?>{
        if (encodeMedia) ...{
          'audioItems': _audioItems.map((item) => item.toJson()).toList(),
          'videoItems': _videoItems.map((item) => item.toJson()).toList(),
        },
        'lyricLibrary': _unreadableLyricLibrary ??
            {
              'version': 1,
              'entries': _lyricLibrary
                  .map((entry) => entry.toJson(local: true))
                  .toList(),
            },
        'lyricLibraryUndo': _lyricLibraryUndo,
        'receivedMedia': _transferIndexSnapshot(),
      });
    }
    if (partitions.contains(AppStoragePartition.playlists)) {
      snapshot['playlists'] =
          _playlists.map((playlist) => playlist.toJson()).toList();
    }
    if (partitions.contains(AppStoragePartition.session)) {
      final suspended = _transientSession;
      final sessionCurrent = suspended?.current ?? _currentItem;
      final sessionPosition = suspended?.position ?? _position;
      final sessionLastAudioId = suspended != null
          ? suspended.lastAudioItemId
          : (sessionCurrent?.kind == MediaKind.audio
              ? sessionCurrent!.id
              : _lastAudioItemId);
      final sessionLastAudioPosition = suspended != null
          ? suspended.lastAudioPosition
          : (sessionCurrent?.kind == MediaKind.audio
              ? sessionPosition
              : _lastAudioPosition);
      snapshot.addAll(<String, Object?>{
        'queueIds': List<String>.of(suspended?.queueIds ?? _queueIds),
        'recentSearches': List<String>.of(_recentSearches),
        'playbackHistoryIds': List<String>.of(_playbackHistoryIds),
        'hiddenMediaIds': _hiddenMediaIds.toList(growable: false),
        'settings': _settings.toJson(),
        'currentItemId': sessionCurrent?.id,
        'lastAudioItemId': sessionLastAudioId,
        'lastAudioPositionMs': sessionLastAudioPosition.inMilliseconds,
        'musicSort': _musicSort.name,
        'shuffleEnabled': _shuffleEnabled,
        'repeatMode': _repeatMode.name,
        'playbackView': _playbackView.name,
        'positionMs': sessionPosition.inMilliseconds,
        'resumePositionsMs': Map<String, int>.of(_resumePositions),
        'libraryStatusMessage': _libraryStatusMessage,
        'backupStatusMessage': _backupStatusMessage,
        'playbackSpeed': _playbackSpeed,
        'abLoopStartMs': _abLoopStart?.inMilliseconds,
        'abLoopEndMs': _abLoopEnd?.inMilliseconds,
        'savedAtMs': DateTime.now().millisecondsSinceEpoch,
        'portableRestorePending': _portableRestorePending,
        if (_portableSubtitleProjects.isNotEmpty)
          'subtitleProjects': _portableSubtitleProjects,
      });
    }
    return snapshot;
  }

  T _enumFromName<T extends Enum>(List<T> values, String? name, T fallback) {
    return values.firstWhere(
      (value) => value.name == name,
      orElse: () => fallback,
    );
  }

  int _asInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is double) {
      return value.round();
    }
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  double _asDouble(Object? value, double fallback) {
    if (value is double) {
      return value;
    }
    if (value is int) {
      return value.toDouble();
    }
    return double.tryParse(value?.toString() ?? '') ?? fallback;
  }

  Duration? _durationFromMs(Object? value) {
    final milliseconds = _asInt(value);
    return milliseconds <= 0 ? null : Duration(milliseconds: milliseconds);
  }

  List<String> _asStringList(Object? value) {
    if (value is! List<Object?>) {
      return const <String>[];
    }
    return value.map((item) => item.toString()).toList(growable: false);
  }
}
