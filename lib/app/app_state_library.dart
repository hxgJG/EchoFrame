part of 'app_state.dart';

/// 把用户选择的图片保存为指定媒体的封面，只改忆光自己的副本，不动原文件。
extension CustomArtworkState on LumioAppState {
  /// 联网换一张与当前不同的专辑封面；没有候选时如实说明。
  Future<String> changeArtwork(String mediaId) async {
    final item = _findItem(mediaId);
    if (item == null) return '歌曲已移除，未更换封面。';
    final repository = _onlineEnhancementRepository;
    if (repository is! FileOnlineEnhancementRepository) {
      return '当前版本不支持联网换封面。';
    }
    final key = artworkCacheKeyFor(
      kind: item.kind.name,
      mediaId: item.id,
      artworkPath: item.artworkPath,
    );
    final current = await artworkCache.load(key);
    final currentHash = current == null || current.isEmpty
        ? ''
        : sha256.convert(current).toString();
    final hit = await repository.findAlternateCover(
      item,
      currentHash: currentHash,
      active: () => !_disposed,
    );
    if (hit == null) {
      return '没有找到《${item.title}》的其它封面；联网补全打开后可以再试，也可以上传图片设为封面。';
    }
    try {
      final bytes = await File(hit.path).readAsBytes();
      final message = await applyCustomArtwork(mediaId, bytes);
      return '$message（来源：${hit.album}）';
    } on FileSystemException {
      return '封面文件读取失败，请重试。';
    }
  }

  Future<String> applyCustomArtwork(String mediaId, Uint8List bytes) async {
    if (restoreBusy.value) return '正在恢复备份，请稍后再更换封面。';
    final item = _findItem(mediaId);
    if (item == null) return '歌曲已移除，未更换封面。';
    if (bytes.isEmpty || bytes.length > 20 * 1024 * 1024) {
      return '封面图片为空或超过 20 MiB。';
    }
    try {
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 64);
      (await codec.getNextFrame()).image.dispose();
      codec.dispose();
    } on Exception {
      return '无法识别这张图片，请换一张。';
    }
    try {
      final root = await getApplicationSupportDirectory();
      final directory = Directory('${root.path}/custom-artworks');
      await directory.create(recursive: true);
      final digest = sha256.convert(bytes).toString().substring(0, 16);
      final file = File('${directory.path}/$mediaId-$digest.img');
      if (!await file.exists()) await file.writeAsBytes(bytes, flush: true);
      final latest = _findItem(mediaId);
      if (latest == null) return '歌曲已移除，未更换封面。';
      if (restoreBusy.value) return '正在恢复备份，未更换封面。';
      _replaceItem(latest.copyWith(artworkPath: file.path));
      _saveState(partitions: const <AppStoragePartition>{
        AppStoragePartition.library,
      });
      _notify();
      return '已把这张图片设为《${latest.title}》的封面。';
    } on FileSystemException {
      return '封面保存失败，请检查磁盘空间。';
    }
  }
}

/// 媒体库扫描与来源管理、媒体文件操作、元数据与扫描结果合并。
extension MediaLibraryState on LumioAppState {
  Future<String?> share(MediaItem item) =>
      _shareFiles(() => _playbackRepository.share(item));

  Future<String?> shareMany(Iterable<String> mediaIds) async {
    final ids = mediaIds.toList(growable: false);
    final items = ids.map(_findItem).whereType<MediaItem>().toList();
    if (items.isEmpty || items.length != ids.length) {
      return '选中的媒体已发生变化，请重新选择。';
    }
    return _shareFiles(() => _playbackRepository.shareMany(items));
  }

  Future<String?> _shareFiles(Future<void> Function() openShareSheet) async {
    if (!_platformCapabilities.supportsShare) return '当前平台暂不支持分享。';
    try {
      await openShareSheet();
      return null;
    } on PlatformException catch (error) {
      return error.message ?? '无法分享所选媒体。';
    } on MissingPluginException {
      return '当前版本暂不支持分享。';
    }
  }

  Future<MediaFileOperationResult> deleteMediaFiles(
    Iterable<String> mediaIds,
  ) async {
    if (restoreBusy.value) {
      return const MediaFileOperationResult(
        status: MediaFileOperationStatus.failed,
        message: '正在恢复备份，请稍后再移除媒体。',
      );
    }
    final ids = mediaIds.where((id) => _findItem(id) != null).toSet();
    if (ids.isEmpty) {
      return const MediaFileOperationResult(
        status: MediaFileOperationStatus.failed,
        message: '没有可从列表移除的媒体。',
      );
    }
    if (ids.contains(_currentItem?.id)) {
      _stopPlayback();
    }
    _hiddenMediaIds = <String>{..._hiddenMediaIds, ...ids};
    _playbackHistoryIds =
        _playbackHistoryIds.where((id) => !ids.contains(id)).toList();
    ids.forEach(_resumePositions.remove);
    _libraryStore.replaceAudio(visibleMediaItems(_audioItems, ids));
    _libraryStore.replaceVideo(visibleMediaItems(_videoItems, ids));
    _queueIds = _queueIds.where((id) => !ids.contains(id)).toList();
    if (ids.contains(_currentItem?.id)) {
      _currentItem = _audioItems.isNotEmpty
          ? _audioItems.first
          : _videoItems.isNotEmpty
              ? _videoItems.first
              : null;
    }
    _libraryStatusMessage = '已从忆光媒体库移除 ${ids.length} 个媒体，设备源文件未删除。';
    _saveState(
      partitions: const <AppStoragePartition>{
        AppStoragePartition.session,
        AppStoragePartition.library,
      },
    );
    _notify();
    return MediaFileOperationResult(
      status: MediaFileOperationStatus.completed,
      message: _libraryStatusMessage,
      affectedMediaIds: ids.toList(growable: false),
    );
  }

  bool canDeleteSongFile(MediaItem item) {
    if (item.kind != MediaKind.audio ||
        !item.path.startsWith('/') ||
        item.availability != 'available' ||
        item.sourceId == portableMediaSource) {
      return false;
    }
    if (item.sourceId == 'lumio-received') {
      return (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) &&
          _receivedMedia.containsKey(item.id);
    }
    if (Platform.isIOS) return item.sourceId == 'ios-imported';
    if (Platform.isAndroid) {
      return RegExp(r'^android-audio-[0-9]+$').hasMatch(item.id);
    }
    return Platform.isMacOS && item.sourceId != null;
  }

  Future<MediaFileOperationResult> deleteSongFile(MediaItem confirmed) async {
    const busy = MediaFileOperationResult(
      status: MediaFileOperationStatus.failed,
      message: '媒体库正在更新，请稍后重试。',
    );
    if (lyricLibraryBusy || _isUpdatingMediaSources || restoreBusy.value) {
      return busy;
    }
    final item = _findItem(confirmed.id);
    if (item == null ||
        item.path != confirmed.path ||
        !canDeleteSongFile(item)) {
      return const MediaFileOperationResult(
        status: MediaFileOperationStatus.failed,
        message: '歌曲文件位置或状态已变化，请重新选择。',
      );
    }
    final transfer = _deviceTransfer;
    final received = item.sourceId == 'lumio-received';
    if (received &&
        (transfer?.initializing == true || transfer?.receiving == true)) {
      return busy;
    }

    _isDeletingSongFile = true;
    try {
      final MediaFileOperationResult result;
      if (received) {
        final store =
            transfer?.store ?? await const PlatformTransferStorage().open();
        final name = item.relativePath;
        if (!_safeReceivedName(name) ||
            'transfer-${name!.split('.').first}' != item.id) {
          throw const FileSystemException('音频文件记录无效。');
        }
        await store.deleteReceivedAudio(name, expectedPath: item.path);
        result = MediaFileOperationResult(
          status: MediaFileOperationStatus.completed,
          message: '已永久删除歌曲文件。',
          affectedMediaIds: [item.id],
        );
      } else {
        result = await _mediaLibraryRepository.performFileOperation(
          MediaFileOperationRequest.delete(
              mediaId: item.id, expectedPath: item.path),
        );
      }
      if (result.didChangeFiles && result.affectedMediaIds.contains(item.id)) {
        _forgetDeletedSong(item);
        _libraryStatusMessage = result.message;
        _saveState(partitions: const {
          AppStoragePartition.library,
          AppStoragePartition.session,
          AppStoragePartition.playlists,
        });
      }
      return result;
    } catch (error) {
      return MediaFileOperationResult(
        status: MediaFileOperationStatus.failed,
        message:
            '无法删除歌曲文件：${error is FileSystemException ? error.message : error}',
      );
    } finally {
      _isDeletingSongFile = false;
      _notify();
    }
  }

  void _forgetDeletedSong(MediaItem item) {
    final id = item.id;
    final wasCurrent = _currentItem?.id == id;
    if (wasCurrent) {
      _playbackStartRevision++;
      _interruptionController.cancelPendingResume();
      _stopPlayback();
      _playbackNeedsReload = true;
      _playbackError = null;
    }
    _libraryStore.replaceAudio(visibleMediaItems(_audioItems, {id}));
    _resumePositions.remove(id);
    _hiddenMediaIds.remove(id);
    _queueIds = _queueIds.where((entry) => entry != id).toList();
    _playlistsStore.replace(_playlists.map((playlist) {
      if (!playlist.mediaIds.contains(id)) return playlist;
      return playlist.copyWith(
        mediaIds: playlist.mediaIds.where((entry) => entry != id).toList(),
        updatedAt: DateTime.now(),
      );
    }).toList());
    _receivedMedia.remove(id);
    _playbackHistoryIds =
        _playbackHistoryIds.where((entry) => entry != id).toList();
    _receivedDigests.remove(id);
    _appliedTransfers.removeWhere((_, localId) => 'transfer-$localId' == id);
    _lyricFingerprints.remove(item.path);
    if (_lastAudioItemId == id) {
      _lastAudioItemId = null;
      _lastAudioPosition = Duration.zero;
    }
    if (wasCurrent) {
      _currentItem = _audioItems.firstOrNull ?? _videoItems.firstOrNull;
    }
    _syncNativeQueue();
  }

  Future<void> restoreHiddenMedia() async {
    if (restoreBusy.value) return;
    if (_hiddenMediaIds.isEmpty) {
      return;
    }
    _hiddenMediaIds = <String>{};
    _saveState();
    await scanMediaLibrary();
  }

  Future<MediaFileOperationResult> renameMediaFile(
    String mediaId,
    String displayName,
  ) {
    return _performFileOperation(
      MediaFileOperationRequest.rename(
        mediaId: mediaId,
        displayName: displayName,
      ),
    );
  }

  Future<MediaFileOperationResult> moveMediaFiles(
    Iterable<String> mediaIds,
    String relativePath,
  ) {
    return _performFileOperation(
      MediaFileOperationRequest.move(
        mediaIds: mediaIds.toList(growable: false),
        relativePath: relativePath,
      ),
    );
  }

  Future<MediaFileOperationResult> writeMediaTags(
    String mediaId, {
    required String title,
    required String artist,
    required String album,
  }) {
    if (_currentItem?.id == mediaId) {
      _stopPlayback();
    }
    return _performFileOperation(
      MediaFileOperationRequest.writeTags(
        mediaId: mediaId,
        title: title,
        artist: artist,
        album: album,
      ),
    );
  }

  void toggleFavorite(String mediaId) {
    if (restoreBusy.value) return;
    final current = _findItem(mediaId);
    if (current == null) {
      return;
    }
    _replaceItem(current.copyWith(isFavorite: !current.isFavorite));
    _scheduleSave(partitions: const <AppStoragePartition>{
      AppStoragePartition.library,
    });
    _notify();
  }

  void updateMediaMetadata(
    String mediaId, {
    String? title,
    String? artist,
    String? album,
  }) {
    if (restoreBusy.value) return;
    final current = _findItem(mediaId);
    if (current == null) {
      return;
    }
    final nextTitle = title?.trim();
    if (nextTitle == null || nextTitle.isEmpty) {
      return;
    }
    final nextArtist = artist?.trim();
    final nextAlbum = album?.trim();
    _replaceItem(
      current.copyWith(
        title: nextTitle,
        lyricMatchAliases: rememberLyricAlias(current),
        artist: nextArtist == null || nextArtist.isEmpty
            ? current.artist
            : nextArtist,
        album:
            nextAlbum == null || nextAlbum.isEmpty ? current.album : nextAlbum,
      ),
    );
    _scheduleSave(partitions: const <AppStoragePartition>{
      AppStoragePartition.library,
    });
    _notify();
  }

  Future<void> scanMediaLibrary() async {
    if (_isScanningLibrary ||
        _lyricLibraryBusy ||
        _isDeletingSongFile ||
        restoreBusy.value) {
      return;
    }
    _isScanningLibrary = true;
    _libraryStatusMessage = '正在扫描或导入本机音频和视频...';
    _mediaScanStatusMessage = _libraryStatusMessage;
    _notify();

    try {
      var result = await _mediaLibraryRepository.scan(
        MediaLibraryScanFilter(
          minimumAudioDuration: _settings.minimumAudioDuration,
          includedFolders: _settings.includedFolders,
          excludedFolders: _settings.excludedFolders,
        ),
      );
      if (result.status == MediaLibraryScanStatus.completed) {
        result = await _fingerprintLyricScan(result);
        // 停止原生播放，但保留扫描前的进度，避免内部清零被当作新的续播点。
        final positionBefore = _position;
        _stopPlayback();
        _position = positionBefore;
      }
      final playlistsRemapped = _applyScanResult(
        result,
        emptyCompletedMessage: '没有找到或导入符合条件的本地媒体。',
      );
      if (result.status == MediaLibraryScanStatus.completed) {
        // 成功扫描后封面可能变化，清掉旧缓存；取消、拒权或失败不碰现有缓存与状态。
        unawaited(
            clearArtworkCache(disk: true).then((_) => refreshMissingArtwork()));
        _saveState(partitions: <AppStoragePartition>{
          AppStoragePartition.session,
          AppStoragePartition.library,
          if (playlistsRemapped) AppStoragePartition.playlists,
        });
      }
    } catch (error) {
      _lastScanStatus = MediaLibraryScanStatus.failed;
      _libraryStatusMessage =
          '媒体库扫描失败：${error is PlatformException ? error.message ?? error.code : error}';
      _mediaScanStatusMessage = _libraryStatusMessage;
    } finally {
      _isScanningLibrary = false;
      if (!_disposed) _notify();
    }
  }

  Future<void> addMediaSources() => _addMediaSources();

  Future<void> addVideoSources() => _addMediaSources(videos: true);

  Future<void> _addMediaSources({bool videos = false}) async {
    final fileImport = _platformCapabilities.supportsFileImport;
    if ((!fileImport && !_platformCapabilities.supportsFolderPicker) ||
        restoreBusy.value ||
        _isUpdatingMediaSources ||
        _isDeletingSongFile ||
        _isScanningLibrary ||
        (fileImport && !_lyricLibraryReady)) {
      return;
    }
    _isUpdatingMediaSources = true;
    _notify();
    try {
      final added = videos
          ? await _mediaLibraryRepository.addVideoSources()
          : await _mediaLibraryRepository.addSources();
      await _refreshMediaSources(notify: false);
      if (added.isNotEmpty) {
        _libraryStatusMessage =
            fileImport ? '已复制媒体文件，正在建立索引。' : '已添加媒体来源，正在建立索引。';
        await scanMediaLibrary();
      }
    } catch (error) {
      _libraryStatusMessage = fileImport
          ? (error is PlatformException ? error.message : null) ??
              '导入媒体失败：$error'
          : '添加媒体来源失败：$error';
      if (fileImport) _mediaScanStatusMessage = _libraryStatusMessage;
    } finally {
      _isUpdatingMediaSources = false;
      _notify();
    }
  }

  Future<void> removeMediaSource(MediaSource source) async {
    if (_isUpdatingMediaSources || _isDeletingSongFile || restoreBusy.value) {
      return;
    }
    _isUpdatingMediaSources = true;
    _notify();
    try {
      await _mediaLibraryRepository.removeSource(source.id);
      await _refreshMediaSources(notify: false);
      _libraryStatusMessage = '已移除媒体来源「${source.displayName}」，源文件未删除。';
    } catch (error) {
      _libraryStatusMessage = '移除媒体来源失败：$error';
    } finally {
      _isUpdatingMediaSources = false;
      _saveState();
      _notify();
    }
  }

  Future<void> cancelMediaLibraryScan() async {
    if (!_isScanningLibrary || !_platformCapabilities.supportsScanCancel) {
      return;
    }
    await _mediaLibraryRepository.cancelScan();
    _libraryStatusMessage = '正在取消扫描…';
    _mediaScanStatusMessage = _libraryStatusMessage;
    _notify();
  }

  Future<void> _refreshMediaSources({bool notify = true}) async {
    if (!_platformCapabilities.supportsPersistentFolderAccess &&
        !_platformCapabilities.supportsFileImport) {
      return;
    }
    _mediaSources = await _mediaLibraryRepository.listSources();
    if (notify) {
      _notify();
    }
  }

  void _rebaseImportedMedia() {
    final root = _mediaSources
        .where((source) => source.id == 'ios-imported' && source.isAvailable)
        .firstOrNull
        ?.resolvedPath;
    if (root == null || root.isEmpty) return;
    MediaItem rebase(MediaItem item) {
      final name = item.relativePath;
      if (item.sourceId != 'ios-imported' ||
          name == null ||
          name.isEmpty ||
          name == '.' ||
          name == '..' ||
          name.contains('/') ||
          name.contains('\u0000')) {
        return item;
      }
      final path = '$root/$name';
      return item.path == path && item.folder == root
          ? item
          : item.copyWith(path: path, folder: root);
    }

    _libraryStore.replaceAudio(_audioItems.map(rebase).toList(growable: false));
    _libraryStore.replaceVideo(_videoItems.map(rebase).toList(growable: false));
    final current = _currentItem;
    if (current != null)
      _currentItem = _findItem(current.id) ?? rebase(current);
  }

  Future<MediaFileOperationResult> _performFileOperation(
    MediaFileOperationRequest request,
  ) async {
    if (restoreBusy.value) {
      return const MediaFileOperationResult(
        status: MediaFileOperationStatus.failed,
        message: '正在恢复备份，请稍后再操作文件。',
      );
    }
    if (_isDeletingSongFile) {
      return const MediaFileOperationResult(
        status: MediaFileOperationStatus.failed,
        message: '正在删除歌曲文件，请稍后重试。',
      );
    }
    final result = await _mediaLibraryRepository.performFileOperation(request);
    _libraryStatusMessage = result.message;
    if (result.didChangeFiles) {
      await scanMediaLibrary();
      _libraryStatusMessage = result.message;
      _saveState();
    } else {
      _saveState();
      _notify();
    }
    return result;
  }

  void _handleExternalMediaOpened(List<MediaItem> items, String message) {
    if (_disposed || restoreBusy.value) return;
    if (items.isEmpty) {
      _libraryStatusMessage = message;
      _notify();
      return;
    }
    final opened = <MediaItem>[];
    if (_portableRestorePending) _associatePortableItems(items);
    for (final item in items) {
      final index = _videoItems.indexWhere(
          (existing) => existing.id == item.id || existing.path == item.path);
      // 再次从 Finder 打开同一文件时保留用户的标题、字幕和播放记录。
      if (index >= 0) {
        opened.add(_videoItems[index]);
      } else {
        _libraryStore.replaceVideo([..._videoItems, item]);
        opened.add(item);
      }
    }
    _section = AppSection.video;
    _libraryStatusMessage =
        message.isEmpty ? '已打开 ${opened.length} 个视频，源文件未复制。' : message;
    unawaited(_refreshMediaSources());
    play(opened.first);
    onExternalMediaOpened?.call();
  }

  List<MediaItem> _parseMediaItems(Object? value) {
    if (value is! List<Object?>) {
      return const <MediaItem>[];
    }
    return value
        .whereType<Map<Object?, Object?>>()
        .map((item) => MediaItem.fromJson(item.cast<String, Object?>()))
        .where((item) => item.id.isNotEmpty && item.path.isNotEmpty)
        .toList(growable: false);
  }

  List<MediaItem> _dropRemovedSeedItems(List<MediaItem> items) {
    return items
        .where((item) => !removedSeedMediaIds.contains(item.id))
        .toList(growable: false);
  }

  Set<String> _mediaIdsFor(List<MediaItem> items) {
    return items.map((item) => item.id).toSet();
  }

  List<Playlist> _dropRemovedSeedPlaylists(
    List<Playlist> playlists,
    Set<String> validMediaIds,
  ) {
    return playlists
        .where((playlist) => !removedSeedPlaylistIds.contains(playlist.id))
        .map(
          (playlist) => playlist.copyWith(
            mediaIds: playlist.mediaIds
                .where(validMediaIds.contains)
                .toList(growable: false),
          ),
        )
        .toList(growable: false);
  }

  List<Playlist> _parsePlaylists(Object? value) {
    if (value is! List<Object?>) {
      return const <Playlist>[];
    }
    return value
        .whereType<Map<Object?, Object?>>()
        .map((item) => Playlist.fromJson(item.cast<String, Object?>()))
        .where((playlist) => playlist.id.isNotEmpty)
        .toList(growable: false);
  }

  bool _applyScanResult(
    MediaLibraryScanResult result, {
    required String emptyCompletedMessage,
  }) {
    var playlistsRemapped = false;
    _lastScanStatus = result.status;
    switch (result.status) {
      case MediaLibraryScanStatus.completed:
        _recordPosition();
        if (_portableRestorePending) {
          _associatePortableItems([
            ...result.audioItems,
            ...result.videoItems,
            ..._receivedMedia.values
          ]);
        }
        final previousPaths = _audioItems.map((item) => item.path).toSet();
        final restoring = _portableRestorePending;
        final scanned = result.audioItems.followedBy(result.videoItems);
        final scannedAudio = result.partial ||
                result.authoritativeKinds.contains(MediaKind.audio)
            ? result.audioItems
            : const <MediaItem>[];
        final scannedVideo = result.partial ||
                result.authoritativeKinds.contains(MediaKind.video)
            ? result.videoItems
            : const <MediaItem>[];
        final scannedPaths =
            restoring ? scanned.map((e) => e.path).toSet() : <String>{};
        Iterable<MediaItem> retainMissing(List<MediaItem> items) => items
            .where((e) =>
                e.sourceId != 'lumio-received' &&
                !scannedPaths.contains(e.path) &&
                (e.sourceId == portableMediaSource ||
                    e.backupIdentity.isNotEmpty ||
                    e.availability != 'available'))
            .map((e) => e.availability == 'available'
                ? e.copyWith(availability: 'permissionRequired')
                : e);
        final retainedAudio =
            restoring ? retainMissing(_audioItems).toList() : <MediaItem>[];
        final retainedVideo =
            restoring ? retainMissing(_videoItems).toList() : <MediaItem>[];
        final previousByPath = <String, MediaItem>{};
        final duplicatePreviousPaths = <String>{};
        for (final item in _audioItems.followedBy(_videoItems)) {
          if (previousByPath.containsKey(item.path)) {
            duplicatePreviousPaths.add(item.path);
          } else {
            previousByPath[item.path] = item;
          }
        }
        // 同一路径对应多个旧记录时无法判断身份，不做猜测性重映射。
        for (final path in duplicatePreviousPaths) {
          previousByPath.remove(path);
        }
        if (restoring) {
          _remapPortableReferences(scanned, previousByPath);
        } else {
          final remapped = _remapPortableReferences(
            scannedAudio.followedBy(scannedVideo),
            previousByPath,
            persistPlaylists: false,
          );
          playlistsRemapped = remapped;
        }
        final restoredCurrentId = _currentItem?.id;
        final existingAudio = _audioItems;
        final existingVideo = _videoItems;
        List<MediaItem> scanItems(
          MediaKind kind,
          List<MediaItem> scannedItems,
          List<MediaItem> existing,
          List<MediaItem> retained,
        ) {
          final applies =
              result.partial || result.authoritativeKinds.contains(kind);
          if (!restoring && !applies) {
            return visibleMediaItems(
                List<MediaItem>.of(existing), _hiddenMediaIds);
          }
          final mergedScanned =
              _mergePersistedMediaMetadata(scannedItems, previousByPath)
                  .toList();
          if (restoring) {
            return visibleMediaItems([
              ...mergedScanned,
              ...retained,
              ..._receivedMedia.values.where((item) => item.kind == kind),
            ], _hiddenMediaIds);
          }
          if (result.partial) {
            return visibleMediaItems(
              _mergePartialScanItems(mergedScanned, existing),
              _hiddenMediaIds,
            );
          }
          return visibleMediaItems([
            ...mergedScanned,
            ..._receivedMedia.values.where((item) => item.kind == kind),
          ], _hiddenMediaIds);
        }
        _libraryStore.replaceAudio(scanItems(
          MediaKind.audio,
          result.audioItems,
          existingAudio,
          retainedAudio,
        ));
        _libraryStore.replaceVideo(scanItems(
          MediaKind.video,
          result.videoItems,
          existingVideo,
          retainedVideo,
        ));
        _playbackHistoryIds = _playbackHistoryIds
            .where((id) => _findItem(id) != null)
            .toList(growable: false);
        if (_resumePositions.isNotEmpty) {
          final index = _mediaById;
          _resumePositions.removeWhere((id, _) => !index.containsKey(id));
        }
        final matchedLyrics = _applyPendingLyricLibrary(
            newPaths: _audioItems
                .map((item) => item.path)
                .toSet()
                .difference(previousPaths));
        final fallbackCurrent = _audioItems.isNotEmpty
            ? _audioItems.first
            : _videoItems.isNotEmpty
                ? _videoItems.first
                : null;
        if (restoring) {
          _currentItem = restoredCurrentId == null
              ? fallbackCurrent
              : _findItem(restoredCurrentId);
          _playbackNeedsReload = true;
          _portableRestorePending =
              retainedAudio.isNotEmpty || retainedVideo.isNotEmpty;
        } else {
          _currentItem = restoredCurrentId == null
              ? fallbackCurrent
              : (_findItem(restoredCurrentId) ?? fallbackCurrent);
        }
        if (_currentItem?.id != restoredCurrentId) {
          final current = _currentItem;
          _position =
              current == null ? Duration.zero : resumePositionFor(current);
          _playbackNeedsReload = true;
        }
        _isPlaying = false;
        if (result.hasMedia) {
          _libraryStatusMessage = result.message.isNotEmpty
              ? '${result.message} 当前媒体库：${_audioItems.length} 首音频、${_videoItems.length} 个视频。'
              : '已扫描到 ${_audioItems.length} 首音频、${_videoItems.length} 个视频。';
        } else {
          _libraryStatusMessage = result.message.isNotEmpty
              ? result.message
              : emptyCompletedMessage;
        }
        if (matchedLyrics > 0)
          _libraryStatusMessage += ' 已自动关联 $matchedLyrics 首歌词包歌词。';
        final missingKinds = <String>[
          if (!result.partial &&
              !result.authoritativeKinds.contains(MediaKind.audio))
            '音频',
          if (!result.partial &&
              !result.authoritativeKinds.contains(MediaKind.video))
            '视频',
        ];
        if (missingKinds.isNotEmpty) {
          _libraryStatusMessage +=
              ' 未授权读取${missingKinds.join('、')}，已有内容保持不变；请在系统设置中允许媒体权限后重新扫描。';
        }
        if (_portableRestorePending)
          _libraryStatusMessage +=
              ' 仍有 ${retainedAudio.length + retainedVideo.length} 个备份媒体未重新授权或找到，已保留其歌词、歌单和播放记录。';
      case MediaLibraryScanStatus.cancelled:
        _libraryStatusMessage = result.message;
      case MediaLibraryScanStatus.permissionDenied:
        _libraryStatusMessage = result.message;
      case MediaLibraryScanStatus.unsupported:
        _libraryStatusMessage = result.message;
      case MediaLibraryScanStatus.failed:
        _libraryStatusMessage = result.message;
    }
    _mediaScanStatusMessage = _libraryStatusMessage;
    return playlistsRemapped;
  }

  Iterable<MediaItem> _mergePersistedMediaMetadata(
      List<MediaItem> scannedItems, Map<String, MediaItem> previousByPath) {
    return scannedItems.map((item) {
      final previous = previousByPath[item.path];
      if (previous == null) {
        return item;
      }
      return item.copyWith(
        title: previous.title,
        artist: previous.artist,
        album: previous.album,
        artworkPath: item.artworkPath ?? previous.artworkPath,
        lyricMatchAliases: rememberLyricAlias(previous, additional: {
          'title': item.title,
          'artist': item.artist,
          'album': item.album,
        }),
        playCount: previous.playCount,
        shuffleWeight: previous.shuffleWeight,
        isFavorite: previous.isFavorite,
        lastPosition: previous.lastPosition,
        // 用户单独选择的歌词优先于扫描时发现的同名歌词。
        lyrics: previous.hasCustomLyrics ? previous.lyrics : item.lyrics,
        lyricTiming: previous.hasCustomLyrics ||
                LyricTiming.signatureFor(item.lyrics) ==
                    previous.lyricTiming.lyricsSignature
            ? previous.lyricTiming
            : const LyricTiming(),
        hasCustomLyrics: previous.hasCustomLyrics,
        lyricDraft: previous.lyricDraft,
        subtitles: previous.subtitleState['origin'] == 'edited' ||
                (previous.subtitleState.isNotEmpty &&
                    previous.subtitleState['version'] != 1)
            ? previous.subtitles
            : item.subtitles,
        subtitleState: previous.subtitleState,
        mvVideoId: previous.mvVideoId,
        mvForAudioId: previous.mvForAudioId,
        resolution: previous.resolution ?? item.resolution,
        backupIdentity: previous.backupIdentity,
      );
    });
  }

  void dismissMediaScanStatus() {
    _mediaScanStatusMessage = null;
    _notify();
  }

  String? get coverStatus => _coverStatus;

  /// 只保留本次选中的记录并更新已存在的同路径媒体；其余旧记录原样保留。
  /// 扫描结果中同一路径出现多个新记录时不做路径替换，避免把歌单指向错的副本。
  List<MediaItem> _mergePartialScanItems(
    List<MediaItem> scanned,
    List<MediaItem> existing,
  ) {
    final scannedById = <String, MediaItem>{
      for (final item in scanned) item.id: item,
    };
    final scannedByPath = <String, MediaItem>{};
    final ambiguousPaths = <String>{};
    for (final item in scanned) {
      if (scannedByPath.containsKey(item.path)) {
        ambiguousPaths.add(item.path);
      } else {
        scannedByPath[item.path] = item;
      }
    }
    final merged = <MediaItem>[];
    final usedScannedIds = <String>{};
    for (final old in existing) {
      final replacement = scannedById[old.id] ??
          (ambiguousPaths.contains(old.path) ? null : scannedByPath[old.path]);
      if (replacement != null) {
        merged.add(replacement);
        usedScannedIds.add(replacement.id);
      } else {
        merged.add(old);
      }
    }
    for (final item in scanned) {
      if (usedScannedIds.contains(item.id)) continue;
      if (merged.any((old) => old.id == item.id || old.path == item.path)) {
        continue;
      }
      merged.add(item);
    }
    return merged;
  }

  Future<void> refreshMissingArtwork() async {
    final revision = ++_coverRevision;
    _coverStatus = null;
    await _checkArtwork(List.of(_audioItems), revision);
  }

  void _queueArtwork(MediaItem item) {
    if (_disposed || item.kind != MediaKind.audio) return;
    final revision = _coverRevision;
    _pendingArtwork = _pendingArtwork.then((_) async {
      final current = _findItem(item.id);
      if (current != null)
        await _checkArtwork([current], revision, report: false);
    });
  }

  Future<void> _checkArtwork(List<MediaItem> tracks, int revision,
      {bool report = true}) async {
    bool active() => !_disposed && revision == _coverRevision;
    final repo = _onlineEnhancementRepository;
    if (!active() ||
        repo is! FileOnlineEnhancementRepository ||
        _audioItems.isEmpty) return;
    var added = 0, missing = 0, checked = 0, albums = 0;
    var dirtyArtwork = 0;
    void flushArtworkSaves() {
      if (dirtyArtwork == 0) return;
      dirtyArtwork = 0;
      _scheduleSave(
        partitions: const <AppStoragePartition>{AppStoragePartition.library},
      );
    }

    for (final item in tracks) {
      if (!active()) {
        flushArtworkSaves();
        return;
      }
      checked++;
      try {
        final key = artworkCacheKeyFor(
            kind: item.kind.name,
            mediaId: item.id,
            artworkPath: item.artworkPath);
        await artworkColorFor(key);
        if (!_settings.autoArtwork) continue;
        final local = await artworkCache.load(key);
        if (!active()) {
          flushArtworkSaves();
          return;
        }
        final needsCover = local == null || local.isEmpty;
        final needsAlbum = missingAlbum(item.album);
        final needsArtist = missingArtist(item.artist);
        if (!needsCover && !needsAlbum && !needsArtist) continue;
        if (needsCover) missing++;
        if (report) {
          _coverStatus =
              '已检查 $checked/${tracks.length} 首，补全 $albums 个专辑名、$added 张封面';
          _notify();
        }
        final match = await repo.findAlbum(item, needsCover, active,
            advise: _settings.aiConfigured
                ? (choices) => _selectAlbum(item, choices)
                : null);
        if (!active()) {
          flushArtworkSaves();
          return;
        }
        final current = _findItem(item.id);
        if (match == null ||
            current == null ||
            current.title != item.title ||
            current.artist != item.artist ||
            current.album != item.album ||
            current.artworkPath != item.artworkPath) continue;
        if (!needsAlbum &&
            match.path == null &&
            !(needsArtist && match.artist != null)) continue;
        _replaceItem(current.copyWith(
            artist: needsArtist ? match.artist : null,
            album: needsAlbum ? match.album : null,
            artworkPath: match.path));
        if (match.path != null) added++;
        if (needsAlbum) albums++;
        dirtyArtwork++;
        if (dirtyArtwork >= 8) flushArtworkSaves();
        _notify();
        if (match.path != null)
          await artworkColorFor(artworkCacheKeyFor(
              kind: item.kind.name, mediaId: item.id, artworkPath: match.path));
      } on Exception {
        // 单曲文件或网络异常不阻断其余曲目。
      }
    }
    flushArtworkSaves();
    if (report && active() && _settings.autoArtwork) {
      _coverStatus =
          '检查 ${tracks.length} 首，补全 $albums 个专辑名、$added 张封面，仍有 ${missing - added} 首缺图';
      _notify();
    }
  }

  Future<void> _loadOnlineEnhancement(MediaItem item) async {
    if (!_onlineEnhancementRequests.add(item.id)) {
      return;
    }
    try {
      final enhancement = await _onlineEnhancementRepository.fetch(
        item,
        enabled: _settings.allowOnlineEnhancement,
      );
      if (!_settings.allowOnlineEnhancement || enhancement.isEmpty) {
        return;
      }
      final current = _findItem(item.id);
      if (current == null) {
        return;
      }
      final fetchedLyrics = enhancement.lyricsText == null
          ? const <LyricLine>[]
          : parseLrc(enhancement.lyricsText!);
      final updated = current.copyWith(
        lyrics: current.lyrics.isEmpty && fetchedLyrics.isNotEmpty
            ? fetchedLyrics
            : current.lyrics,
        artworkPath: current.artworkPath ?? enhancement.artworkPath,
      );
      _replaceItem(updated);
      _saveState(
        partitions: const <AppStoragePartition>{
          AppStoragePartition.library,
        },
      );
      _notify();
    } finally {
      _onlineEnhancementRequests.remove(item.id);
    }
  }
}
