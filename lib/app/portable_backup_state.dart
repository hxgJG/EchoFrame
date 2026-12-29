part of 'app_state.dart';

extension PortableBackupState on LumioAppState {
  bool get portableBackupSupported => PortableBackupRepository.supported;
  bool get portableBackupBusy => _portableBackupBusy;

  void _beginPortableBackup() {
    final transfer = _deviceTransfer;
    if (_portableBackupBusy ||
        _playlistWriteInFlight ||
        !_storageReady ||
        _storageRetrying ||
        _isScanningLibrary ||
        _isDeletingSongFile ||
        _mvDownloading ||
        _downloads.hasUnwinding ||
        _downloads.hasRunning ||
        lyricLibraryBusy ||
        _isUpdatingMediaSources ||
        transfer?.preparing == true ||
        transfer?.receiving == true ||
        transfer?.connecting == true ||
        transfer?.sharing == true ||
        transfer?.approved == true) {
      throw StateError('请先完成扫描、歌词保存或设备互传，并关闭共享和连接。');
    }
    _restoreDeferredWrites.addAll(_takePendingSavePartitions());
    _portableBackupBusy = true;
    _restoreRevision = _storageRevision;
    _lyricLibraryBusy = true;
    _notifyTransferLibrary();
  }

  void endPortableBackup() {
    _portableBackupBusy = false;
    _lyricLibraryBusy = false;
    final deferred = Set<AppStoragePartition>.of(_restoreDeferredWrites);
    _restoreDeferredWrites.clear();
    if (!_disposed) {
      if (deferred.isNotEmpty) _saveState(partitions: deferred);
      _notifyTransferLibrary();
    }
  }

  Future<String?> exportPortableBackup() async {
    _beginPortableBackup();
    try {
      final snapshot = await _portableSnapshot();
      final path = await PortableBackupRepository().export(snapshot);
      _backupStatusMessage = path == null
          ? '已取消导出，尚未保存外部备份。'
          : '跨端数据备份已保存，包含压缩封面。卸载前请另行保存 App 内接收的音视频。';
      return path;
    } finally {
      endPortableBackup();
    }
  }

  Future<Map<String, Object?>> _portableSnapshot() async {
    if (_isStorageReadOnly) throw StateError('本地状态尚不可完整读取，未创建备份。');
    final audio = List<MediaItem>.of(_audioItems);
    final video = List<MediaItem>.of(_videoItems);
    final items = [...audio, ...video];
    final snapshot = _snapshotState(encodeMedia: false);
    final hashes = {
      ..._receivedFingerprints,
      ...await LyricPackageRepository().fingerprints(
          items
              .where((e) =>
                  e.sourceId != portableMediaSource &&
                  !_receivedFingerprints.containsKey(e.path))
              .take(5000)
              .toList(),
          includeVideo: true)
    };
    Map<String, Object?> encode(MediaItem item) =>
        item.copyWith(backupIdentity: {
          'key': portableKey(item),
          'fileName':
              item.backupIdentity['fileName'] ?? item.path.split('/').last,
          'fingerprint':
              hashes[item.path] ?? item.backupIdentity['fingerprint'] ?? '',
        }).toJson();
    snapshot['audioItems'] = audio.map(encode).toList();
    snapshot['videoItems'] = video.map(encode).toList();
    if (platformCapabilities.supportsSubtitleEditing) {
      snapshot['subtitleProjects'] =
          await SubtitleWorkbenchRepository().snapshot();
    }
    return snapshot;
  }

  Future<PreparedPortableBackup> prepareCloudBackup() async {
    _beginPortableBackup();
    try {
      return await PortableBackupRepository()
          .prepare(await _portableSnapshot());
    } catch (_) {
      endPortableBackup();
      rethrow;
    }
  }

  Future<PortableBackupPreview> receiveCloudBackup(
      Future<void> Function(File file) download) async {
    _beginPortableBackup();
    Directory? directory;
    try {
      final env = await PortableBackupRepository().environment();
      directory =
          await Directory(env['temporaryRoot'] as String).createTemp('cloud-');
      final file = File('${directory.path}/backup.zip');
      await download(file);
      return await PortableBackupRepository().read(file);
    } catch (_) {
      try {
        await directory?.delete(recursive: true);
      } finally {
        endPortableBackup();
      }
      rethrow;
    }
  }

  Future<PortableBackupPreview?> selectPortableBackup() async {
    _beginPortableBackup();
    try {
      final preview = await PortableBackupRepository().select();
      if (preview == null) endPortableBackup();
      return preview;
    } catch (_) {
      endPortableBackup();
      rethrow;
    }
  }

  Future<void> importPortableBackup(PortableBackupPreview preview) async {
    if (!_portableBackupBusy) throw StateError('请重新选择备份文件。');
    final created = <File>[];
    var committed = false;
    try {
      final store = preview.files.isEmpty
          ? null
          : await const PlatformTransferStorage().open();
      if (store != null &&
          await const PlatformTransferStorage().availableSpace() <
              preview.byteLength + 64 * 1024 * 1024) {
        throw StateError('应用内媒体恢复空间不足。');
      }
      final replacements = <String, String>{};
      for (final raw in preview.files) {
        final entry = raw as Map;
        final originalName = entry['name'] as String;
        final randomName =
            List.generate(16, (_) => Random.secure().nextInt(256))
                .map((e) => e.toRadixString(16).padLeft(2, '0'))
                .join();
        final destination = File(
            '${store!.root.path}/received/$randomName.${originalName.split('.').last}');
        if (await destination.exists()) throw StateError('恢复文件名冲突，请重新导入。');
        created.add(destination);
        await File('${preview.directory.path}/$originalName')
            .copy(destination.path);
        if (await destination.length() != entry['size'] ||
            (await sha256.bind(destination.openRead()).first).toString() !=
                entry['sha256']) {
          throw StateError('恢复文件校验失败，未覆盖应用数据。');
        }
        replacements[entry['originalPath'] as String] = destination.path;
      }
      final snapshot = preview.state;
      if (preview.metadataOnly) {
        // 旧版跨端备份可能携带进度，恢复时只采用接收端的播放位置。
        _recordPosition();
        final incoming = <String, List<MediaItem>>{
          for (final key in ['audioItems', 'videoItems'])
            key: (snapshot[key] as List)
                .map((raw) => MediaItem.fromJson(
                    Map<String, Object?>.from(raw as Map)
                      ..remove('lastPositionMs')))
                .toList(),
        };
        final local = [..._audioItems, ..._videoItems];
        final hashes = {
          ..._receivedFingerprints,
          ...await LyricPackageRepository().fingerprints(
              local
                  .where((e) => e.sourceId != portableMediaSource)
                  .take(5000)
                  .toList(),
              includeVideo: true)
        };
        final pending = incoming.values.expand((items) => items).toList();
        final matches = matchPortableMedia(pending, local, hashes);
        final remap = {
          for (final match in matches.entries) match.key: match.value.id
        };
        final links = portableMvLinks(pending, remap);
        final pathRemap = <String, String>{};
        for (final key in ['audioItems', 'videoItems']) {
          snapshot[key] = incoming[key]!.map((saved) {
            final match = matches[saved.id];
            if (match != null) pathRemap[saved.path] = match.path;
            return withPortableMvLink(
              match == null ? saved : bindPortableMedia(saved, match),
              links[saved.id],
            ).toJson();
          }).toList();
        }
        remapPortableCollections(snapshot, remap);
        _remapSubtitleSources(
            snapshot['subtitleProjects'] as List? ?? [], pathRemap);
        int localPosition(Object? id) {
          final item = id is String ? _findItem(id) : null;
          return item == null ? 0 : resumePositionFor(item).inMilliseconds;
        }

        snapshot['positionMs'] = localPosition(snapshot['currentItemId']);
        snapshot['lastAudioPositionMs'] =
            localPosition(snapshot['lastAudioItemId']);
        // Physical received files belong to this device, even after replacing metadata.
        final index = _transferIndexSnapshot();
        final restored = {
          for (final raw in [
            ...snapshot['audioItems'] as List,
            ...snapshot['videoItems'] as List
          ])
            (raw as Map)['id']: raw
        };
        index['items'] = (index['items'] as List)
            .map((raw) => restored[(raw as Map)['id']] ?? raw)
            .toList();
        snapshot['receivedMedia'] = index;
        final localResumeIds = {
          ...matches.values.map((item) => item.id),
          ..._receivedMedia.keys
        };
        snapshot['resumePositionsMs'] = {
          for (final entry in _resumePositions.entries)
            if (localResumeIds.contains(entry.key)) entry.key: entry.value,
        };
        for (final key in ['audioItems', 'videoItems']) {
          final list = snapshot[key] as List;
          final ids = list.map((raw) => (raw as Map)['id']).toSet();
          for (final raw in (index['items'] as List).whereType<Map>()) {
            if (raw['kind'] == (key == 'audioItems' ? 'audio' : 'video') &&
                !ids.contains(raw['id'])) {
              list.add(Map<String, Object?>.from(raw));
            }
          }
        }
        final settings = backupSettings(snapshot['settings']);
        settings['includedFolders'] = _settings.includedFolders;
        settings['excludedFolders'] = _settings.excludedFolders;
        snapshot['settings'] = settings;
      } else {
        final media = [
          for (final key in ['audioItems', 'videoItems'])
            ...(snapshot[key] as List).map((raw) =>
                MediaItem.fromJson(Map<String, Object?>.from(raw as Map)))
        ];
        final links = portableMvLinks(media, const {});
        for (final key in ['audioItems', 'videoItems']) {
          snapshot[key] = (snapshot[key] as List).map((raw) {
            final item =
                MediaItem.fromJson(Map<String, Object?>.from(raw as Map));
            return withPortableMvLink(item, links[item.id]).toJson();
          }).toList();
        }
        final index = snapshot['receivedMedia'] as Map;
        index['items'] = (index['items'] as List).map((raw) {
          final item =
              MediaItem.fromJson(Map<String, Object?>.from(raw as Map));
          return withPortableMvLink(item, links[item.id]).toJson();
        }).toList();
      }
      void rebase(Map raw) {
        final path = raw['path'];
        if (replacements.containsKey(path)) {
          raw['path'] = replacements[path];
          raw['relativePath'] = (raw['path'] as String).split('/').last;
          raw['availability'] = 'available';
        } else if (!preview.metadataOnly) {
          raw['availability'] = 'permissionRequired';
        }
        final artwork = raw['artworkPath'];
        if (replacements.containsKey(artwork))
          raw['artworkPath'] = replacements[artwork];
        else if (!preview.metadataOnly &&
            artwork is String &&
            artwork.startsWith('/')) raw['artworkPath'] = null;
      }

      for (final raw in [
        ...snapshot['audioItems'] as List,
        ...snapshot['videoItems'] as List
      ]) {
        rebase(raw as Map);
      }
      for (final raw in (snapshot['receivedMedia'] as Map)['items'] as List) {
        rebase(raw as Map);
      }
      for (final raw in snapshot['subtitleProjects'] as List? ?? []) {
        final source = (raw as Map)['source'] as Map;
        if (replacements.containsKey(source['path']))
          source['path'] = replacements[source['path']];
      }
      snapshot['backupStatusMessage'] =
          '已恢复备份数据。未找到的音视频记录会保留，添加或扫描文件后自动关联；设备安全码保持本机身份。';
      snapshot['libraryStatusMessage'] = '已恢复备份数据。请添加或扫描对应音视频。';
      snapshot['abLoopStartMs'] = null;
      snapshot['abLoopEndMs'] = null;
      snapshot['portableRestorePending'] = true;
      _validateRestoreCandidate(snapshot);
      snapshot['settings'] =
          restoredBackupSettings(snapshot['settings'], _settings);
      await _commitRestoredState(snapshot, _restoreRevision,
          portable: true, onCommitted: () => committed = true);
      _lyricFingerprints.clear();
      _lyricFingerprints.addAll(_receivedFingerprints);
      _section = AppSection.settings;
      _backupStatusMessage = snapshot['backupStatusMessage'] as String;
    } finally {
      if (!committed && !_restoreWriteBlocked) {
        for (final file in created) {
          if (await file.exists()) await file.delete();
        }
      }
    }
  }

  void _remapSubtitleSources(List projects, Map<String, String> paths) {
    for (final project in projects.whereType<Map>()) {
      final source = project['source'] as Map?;
      final path = paths[source?['path']];
      if (path != null) source!['path'] = path;
    }
  }

  void _associatePortableItems(List<MediaItem> scanned) {
    final pending = [..._audioItems, ..._videoItems];
    final boundIds = {
      for (final item in pending)
        if (item.sourceId != portableMediaSource &&
            item.backupIdentity['key'] != null)
          item.id,
    };
    final matches = matchPortableMedia(
        pending,
        scanned.where((item) => !boundIds.contains(item.id)).toList(),
        _lyricFingerprints);
    if (matches.isEmpty) return;
    final remap = {for (final e in matches.entries) e.key: e.value.id};
    final links = portableMvLinks(pending, remap);
    final matchedIds = remap.values.toSet();
    _remapLiveCollections(remap);
    final paths = <String, String>{};
    MediaItem bind(MediaItem saved) {
      final local = matches[saved.id];
      final bound = withPortableMvLink(
          local == null ? saved : bindPortableMedia(saved, local),
          links[saved.id]);
      if (local != null) paths[saved.path] = local.path;
      if (_receivedMedia.containsKey(bound.id))
        _receivedMedia[bound.id] = bound;
      if (_currentItem?.id == saved.id) _currentItem = bound;
      return bound;
    }

    _libraryStore.replaceAudio(_audioItems
        .where((item) => !matchedIds.contains(item.id))
        .map(bind)
        .toList());
    _libraryStore.replaceVideo(_videoItems
        .where((item) => !matchedIds.contains(item.id))
        .map(bind)
        .toList());
    _remapSubtitleSources(_portableSubtitleProjects, paths);
    _savePlaylists();
  }

  bool _remapPortableReferences(
      Iterable<MediaItem> scanned, Map<String, MediaItem> previousByPath,
      {bool persistPlaylists = true}) {
    final scannedByPath = <String, List<MediaItem>>{};
    for (final item in scanned) {
      (scannedByPath[item.path] ??= <MediaItem>[]).add(item);
    }
    final remap = <String, String>{};
    for (final entry in previousByPath.entries) {
      final matches = scannedByPath[entry.key];
      if (matches == null ||
          matches.length != 1 ||
          matches.single.id == entry.value.id ||
          matches.single.kind != entry.value.kind) {
        continue;
      }
      remap[entry.value.id] = matches.single.id;
    }
    if (remap.isEmpty) return false;
    if (_currentItem?.kind == MediaKind.audio) {
      _lastAudioItemId = _currentItem!.id;
    }
    _remapLiveCollections(remap);
    final links = portableMvLinks([..._audioItems, ..._videoItems], remap);
    MediaItem update(MediaItem item) {
      final updated = withPortableMvLink(item, links[item.id]);
      if (_receivedMedia.containsKey(item.id))
        _receivedMedia[item.id] = updated;
      return updated;
    }

    MediaItem updateIndexed(MediaItem item) {
      final updated = update(item);
      if (identical(previousByPath[item.path], item)) {
        previousByPath[item.path] = updated;
      }
      return updated;
    }

    _libraryStore.replaceAudio(_audioItems.map(updateIndexed).toList());
    _libraryStore.replaceVideo(_videoItems.map(updateIndexed).toList());
    final current = _currentItem;
    if (current != null) {
      _currentItem = update(current).copyWith(id: remap[current.id]);
    }
    if (persistPlaylists) _savePlaylists();
    return true;
  }

  void _remapLiveCollections(Map<String, String> remap) {
    String id(String value) => remap[value] ?? value;
    _playlistsStore.replace(_playlists.map((playlist) {
      if (!playlist.mediaIds.any(remap.containsKey)) return playlist;
      return playlist.copyWith(mediaIds: playlist.mediaIds.map(id).toList());
    }).toList());
    _queueIds = _queueIds.map(id).toList();
    _playbackHistoryIds = _playbackHistoryIds.map(id).toList(growable: false);
    _hiddenMediaIds = _hiddenMediaIds.map(id).toSet();
    _lastAudioItemId = remap[_lastAudioItemId] ?? _lastAudioItemId;
    _remapResumePositions(remap);
  }
}
