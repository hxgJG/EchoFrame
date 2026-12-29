part of 'app_state.dart';

/// 播放控制、队列、计时器与原生播放事件。
/// 拆到独立 part 只为可读性，状态仍由 LumioAppState 独占，订阅关系未变。
extension PlaybackState on LumioAppState {
  void play(MediaItem item, {Duration? startPosition}) =>
      _play(item, startPosition: startPosition, manual: true);

  /// 播放一首不在音乐库里的临时音频（在线试听）：不写库、不参与扫描，
  /// 队列只保留这一首，避免把临时文件混进用户歌单。
  void playTransient(MediaItem item) {
    if (restoreBusy.value) return;
    final entered = _enterTransientSession();
    if (entered) {
      _recordPosition();
      _saveState();
    }
    _transientMedia[item.id] = item;
    _queueIds = <String>[item.id];
    _play(item, useExplicitQueue: true, manual: true);
  }

  /// 边下边播：用远程地址直接起播，文件同时下载。
  ///
  /// 条目只存在于内存（[releaseTransient] 释放），下载完成后再换成入库条目。
  void playStreaming(MediaItem item, {Duration startPosition = Duration.zero}) {
    if (restoreBusy.value) return;
    final entered = _enterTransientSession();
    if (entered) {
      _recordPosition();
      _saveState();
    }
    _transientMedia[item.id] = item;
    _queueIds = <String>[item.id];
    _play(item,
        startPosition: startPosition, useExplicitQueue: true, manual: true);
  }

  /// 清理不再使用的试听条目与文件。
  void releaseTransient(String mediaId, {bool restoreSession = true}) {
    final item = _transientMedia.remove(mediaId);
    if (item == null) return;
    final wasCurrent = _currentItem?.id == mediaId;
    if (_queueIds.contains(mediaId)) {
      _queueIds =
          _queueIds.where((id) => id != mediaId).toList(growable: false);
    }
    _deleteTransientFile(item);
    if (wasCurrent && restoreSession) {
      _restoreMainSession();
      return;
    }
    if (wasCurrent && !restoreSession && _transientSession == null) {
      _currentItem = null;
    }
    _notify();
  }

  bool _enterTransientSession() {
    if (_transientSession != null) return false;
    _transientSession = _PlaybackSessionSnapshot(
      current: _currentItem,
      position: _position,
      queueIds: List<String>.of(_queueIds),
      isPlaying: _isPlaying,
      lastAudioItemId: _currentItem?.kind == MediaKind.audio
          ? _currentItem!.id
          : _lastAudioItemId,
      lastAudioPosition: _currentItem?.kind == MediaKind.audio
          ? _position
          : _lastAudioPosition,
    );
    return true;
  }

  void _deleteTransientFile(MediaItem item) {
    if (item.streaming ||
        item.path.isEmpty ||
        item.path.startsWith('http://') ||
        item.path.startsWith('https://')) {
      return;
    }
    try {
      File(item.path).deleteSync();
    } on FileSystemException {
      // 文件可能已随缓存清理删除。
    }
  }

  /// 用户改播正式媒体时丢弃临时会话，只保留正式的队列顺序。
  void _clearTransientSession({bool restoreQueue = true}) {
    final snapshot = _transientSession;
    if (snapshot == null && _transientMedia.isEmpty) return;
    final transientIds = _transientMedia.keys.toSet();
    _transientSession = null;
    for (final item in _transientMedia.values) {
      _deleteTransientFile(item);
    }
    _transientMedia.clear();
    final onlyTransient =
        _queueIds.isNotEmpty && _queueIds.every(transientIds.contains);
    if (restoreQueue && snapshot != null && onlyTransient) {
      _queueIds = List<String>.of(snapshot.queueIds);
    } else {
      _queueIds = _queueIds.where((id) => !transientIds.contains(id)).toList();
    }
    if (_currentItem != null && transientIds.contains(_currentItem!.id)) {
      _currentItem = null;
    }
  }

  /// 退出试听或流式播放后，恢复进入前的正式会话。
  void _restoreMainSession() {
    final snapshot = _transientSession;
    if (snapshot == null) {
      _stopPositionTimer();
      _isPlaying = false;
      _currentItem = null;
      unawaited(_playbackRepository.stop());
      _notify();
      return;
    }
    _transientSession = null;
    _queueIds = List<String>.of(snapshot.queueIds);
    _currentItem = snapshot.current == null
        ? null
        : (_findItem(snapshot.current!.id) ?? snapshot.current);
    _position = snapshot.position;
    _positionSampledAt = DateTime.now();
    _lastAudioItemId = snapshot.lastAudioItemId;
    _lastAudioPosition = snapshot.lastAudioPosition;
    _playbackError = null;
    _playbackNeedsReload = false;
    final current = _currentItem;
    final shouldPlay = snapshot.isPlaying && current != null;
    _isPlaying = shouldPlay;
    if (shouldPlay) _completionSuppressed = false;
    if (current == null) {
      _stopPositionTimer();
      unawaited(_playbackRepository.stop());
    } else {
      final prioritizeQueue = _queueIds.isNotEmpty;
      final playback = _playbackRepository.play(
        current,
        _position,
        queue: _nativePlaybackQueue(current, prioritizeQueue),
        prioritizeQueue: prioritizeQueue,
      );
      if (shouldPlay) {
        _startPositionTimer();
      } else {
        _stopPositionTimer();
        unawaited(playback.then((_) => _playbackRepository.pause()));
      }
    }
    _saveState();
    _notify();
  }

  /// 流式下载完成时用本地文件接续当前播放，不把临时 ID 留给队列或存档。
  void replaceTransientWithLocal(
    String mediaId,
    MediaItem local, {
    required Duration position,
    required bool autoplay,
  }) {
    final wasCurrent = _currentItem?.id == mediaId;
    final snapshot = _transientSession;
    final transient = _transientMedia.remove(mediaId);
    if (transient != null) _deleteTransientFile(transient);
    _transientSession = null;
    if (!wasCurrent) {
      _notify();
      return;
    }
    final onlyTransient = _queueIds.isNotEmpty &&
        _queueIds
            .every((id) => id == mediaId || _transientMedia.containsKey(id));
    if (snapshot != null && onlyTransient) {
      _queueIds = List<String>.of(snapshot.queueIds);
    } else {
      _queueIds = _queueIds.where((id) => id != mediaId).toList();
    }
    _currentItem = null;
    _play(local, startPosition: position, autoplay: autoplay);
  }

  void _play(MediaItem item,
      {Duration? startPosition,
      bool useExplicitQueue = false,
      bool manual = false,
      bool autoplay = true}) {
    if (restoreBusy.value) {
      _playbackError = '正在恢复备份，请稍候再试。';
      _notify();
      return;
    }
    final revision = ++_playbackStartRevision;
    _completionSuppressed = false;
    // 用户主动点歌时，歌曲维度至少再留一首，避免刚点就被定时停掉。
    if (manual &&
        _sleepTimerMode == SleepTimerMode.songs &&
        _sleepTimerSongs < 1) {
      _sleepTimerSongs = 1;
    }
    if (item.sourceId == portableMediaSource) {
      _playbackError = '这是备份中的媒体记录，尚未关联本机文件。请添加或扫描对应音视频后再播放。';
      _notify();
      return;
    }
    final isTransient = _transientMedia.containsKey(item.id);
    if (!isTransient) {
      _clearTransientSession();
      _recordPosition();
      item = _findItem(item.id) ?? item;
      _rememberAudioPlayback();
    } else {
      item = _transientMedia[item.id] ?? item;
    }
    _playbackNeedsReload = false;
    _playbackEpoch++;
    _lyricCalibration = null;
    _interruptionController.cancelPendingResume();
    final initialPosition = startPosition ?? _initialPlaybackPosition(item);
    _videoAspectRatio = null;
    _playbackError = null;
    _currentItem =
        isTransient ? item : item.copyWith(playCount: item.playCount + 1);
    _position = initialPosition;
    _positionSampledAt = DateTime.now();
    _isPlaying = autoplay;
    if (autoplay) _completionSuppressed = false;
    if (!isTransient) _replaceItem(_currentItem!);
    if (autoplay) {
      _startPositionTimer();
    } else {
      _stopPositionTimer();
    }
    _playbackRepository.setSpeed(_playbackSpeed);
    _playbackRepository.setCrossfadeDuration(
      Duration(seconds: _settings.crossfadeSeconds),
    );
    _applyEqualizerPreset();
    _playbackRepository.setShuffleEnabled(_shuffleEnabled);
    _playbackRepository.setRepeatMode(_repeatMode);
    // Queue edits replace the list, including while native playback starts.
    final initialQueueIds = _queueIds;
    final prioritizeQueue = useExplicitQueue || initialQueueIds.isNotEmpty;
    final startedMediaId = _currentItem!.id;
    final playback = _playbackRepository.play(
      _currentItem!,
      _position,
      queue: _nativePlaybackQueue(_currentItem!, prioritizeQueue),
      prioritizeQueue: prioritizeQueue,
    );
    final ready =
        autoplay ? playback : playback.then((_) => _playbackRepository.pause());
    ready.catchError(
      (Object error) {
        if (_disposed || revision != _playbackStartRevision) return;
        _playbackError = error.toString();
        _isPlaying = false;
        _stopPositionTimer();
        _saveState();
        _notify();
      },
    ).whenComplete(
      () {
        if (_disposed || revision != _playbackStartRevision) return;
        if (_playbackError == null && !listEquals(initialQueueIds, _queueIds)) {
          _syncNativeQueue();
        }
        _videoTextureId = _playbackRepository.videoTextureId;
        _notify();
      },
    );
    if (autoplay && !isTransient) {
      unawaited(
        playback.then(
          (_) {
            if (_disposed || restoreBusy.value) return;
            if (_currentItem?.id == startedMediaId && _isPlaying) {
              _recordPlaybackHistory(startedMediaId);
            }
          },
          onError: (Object _, StackTrace __) {},
        ),
      );
    }
    if (!isTransient) {
      _saveState();
      _scheduleSave(partitions: const <AppStoragePartition>{
        AppStoragePartition.library,
      });
      unawaited(_loadOnlineEnhancement(_currentItem!));
    }
    _notify();
  }

  void togglePlaying() {
    if (restoreBusy.value) return;
    _interruptionController.cancelPendingResume();
    if (_currentItem == null) {
      _currentItem = _audioItems.isNotEmpty
          ? _audioItems.first
          : _videoItems.isNotEmpty
              ? _videoItems.first
              : null;
    }
    if (_currentItem == null) {
      return;
    }
    if (_playbackNeedsReload) {
      play(_currentItem!, startPosition: _position);
      return;
    }
    if (_playbackError != null && !_isPlaying) {
      play(_currentItem!);
      return;
    }
    _isPlaying = !_isPlaying;
    if (_isPlaying) {
      _completionSuppressed = false;
      if (_currentItem != null &&
          !_transientMedia.containsKey(_currentItem!.id)) {
        _recordPlaybackHistory(_currentItem!.id);
      }
      _playbackStartRevision++;
      _playbackRepository.setVolumeScale(1.0);
      _startPositionTimer();
      _playbackRepository.resume().catchError(
        (Object error) {
          final item = _currentItem;
          if (item != null) {
            final prioritizeQueue = _queueIds.isNotEmpty;
            _playbackRepository
                .play(
              item,
              _position,
              queue: _nativePlaybackQueue(item, prioritizeQueue),
              prioritizeQueue: prioritizeQueue,
            )
                .catchError(
              (Object retryError) {
                _playbackError = retryError.toString();
                _isPlaying = false;
                _stopPositionTimer();
                _saveState();
                _notify();
              },
            );
          } else {
            _playbackError = error.toString();
            _isPlaying = false;
            _stopPositionTimer();
          }
        },
      );
    } else {
      if (_currentItem != null &&
          _transientMedia.containsKey(_currentItem!.id)) {
        _transientSession = _transientSession?.copyWith(isPlaying: false);
      }
      _saveResumePosition(forceSave: true);
      _stopPositionTimer();
      _playbackRepository.pause();
    }
    if (_isPlaying) _saveState();
    _notify();
  }

  void _rememberAudioPlayback() {
    if (_currentItem?.kind != MediaKind.audio) return;
    if (_findItem(_currentItem!.id) == null) return;
    _lastAudioItemId = _currentItem!.id;
    _lastAudioPosition = _position;
  }

  void _recordPlaybackHistory(String mediaId) {
    if (restoreBusy.value ||
        _transientMedia.containsKey(mediaId) ||
        _findItem(mediaId) == null) {
      return;
    }
    if (_playbackHistoryIds.isNotEmpty &&
        _playbackHistoryIds.first == mediaId) {
      return;
    }
    _playbackHistoryIds = <String>[
      mediaId,
      ..._playbackHistoryIds.where((id) => id != mediaId),
    ].take(LumioAppState.maxPlaybackHistory).toList(growable: false);
    _scheduleSave();
    _notify();
  }

  Future<AppCommandResult> clearPlaybackHistory() async {
    if (restoreBusy.value || _portableBackupBusy) {
      return const AppCommandResult.conflict('正在备份或恢复，请稍后再清空播放记录。');
    }
    if (_isStorageReadOnly || _storageRetrying) {
      return const AppCommandResult.unavailable('本地状态暂不可写，未清空播放记录。');
    }
    if (_playbackHistoryIds.isEmpty) {
      return const AppCommandResult.unchanged('还没有播放记录。');
    }
    final previous = _playbackHistoryIds;
    _playbackHistoryIds = const <String>[];
    _notify();
    try {
      await _queueStateSave(const <AppStoragePartition>{
        AppStoragePartition.session,
      }, checked: true);
      return const AppCommandResult.succeeded('已清空播放记录，播放次数不受影响。');
    } on Object {
      _playbackHistoryIds = previous;
      _notify();
      return const AppCommandResult.failed('播放记录未保存，原记录已保留，请重试。');
    }
  }

  void _restoreAudioPlayback() {
    final previous =
        _lastAudioItemId == null ? null : _findItem(_lastAudioItemId!);
    _currentItem = previous?.kind == MediaKind.audio ? previous : null;
    final duration = _currentItem?.duration ?? Duration.zero;
    _position = Duration(
        milliseconds: _lastAudioPosition.inMilliseconds
            .clamp(0, duration.inMilliseconds));
    _isPlaying = false;
    _playbackNeedsReload = true;
    _videoTextureId = null;
    _videoAspectRatio = null;
    _playbackError = null;
    _playbackView = _settings.defaultPlaybackView;
    _abLoopStart = null;
    _abLoopEnd = null;
  }

  void leaveVideoPlaybackPage() {
    if (_disposed ||
        _currentItem?.kind != MediaKind.video ||
        _isInPictureInPicture) return;
    _interruptionController.cancelPendingResume();
    _saveResumePosition(forceSave: true);
    _stopPositionTimer();
    // Release the video without loading or auto-playing the remembered song.
    unawaited(_playbackRepository.stop().catchError((Object error) {
      if (_disposed) return;
      _libraryStatusMessage = '暂停视频失败：$error';
      _notify();
    }));
    _restoreAudioPlayback();
    _saveState();
    _notify();
  }

  void next() {
    if (restoreBusy.value) return;
    final queued = _popNextQueuedItem();
    if (queued != null) {
      play(queued);
      return;
    }
    final current = _currentItem;
    final pool =
        (current?.kind == MediaKind.video ? _videoItems : _sortedAudioItems())
            .where((e) => e.sourceId != portableMediaSource)
            .toList();
    if (pool.isEmpty) {
      return;
    }
    final index =
        current == null ? -1 : pool.indexWhere((item) => item.id == current.id);
    final nextIndex = _shuffleEnabled
        ? _randomOtherIndex(pool)
        : _repeatMode == RepeatMode.all
            ? (index + 1) % pool.length
            : (index + 1).clamp(0, pool.length - 1);
    play(pool[nextIndex]);
  }

  void previous() {
    if (restoreBusy.value) return;
    final current = _currentItem;
    final pool =
        (current?.kind == MediaKind.video ? _videoItems : _sortedAudioItems())
            .where((e) => e.sourceId != portableMediaSource)
            .toList();
    if (pool.isEmpty) {
      return;
    }
    final index =
        current == null ? 0 : pool.indexWhere((item) => item.id == current.id);
    final previousIndex = index <= 0 ? 0 : index - 1;
    play(pool[previousIndex]);
  }

  void shuffleAll(MediaKind kind) {
    final pool = (kind == MediaKind.audio ? _audioItems : _videoItems)
        .where((e) => e.sourceId != portableMediaSource)
        .toList();
    if (pool.isEmpty) {
      return;
    }
    setPlaybackMode(PlaybackMode.shuffle);
    play(pool[_randomOtherIndex(pool)]);
  }

  int _randomOtherIndex(List<MediaItem> pool) {
    final currentIndex = pool.indexWhere((item) => item.id == _currentItem?.id);
    if (pool.first.kind == MediaKind.audio) {
      return weightedShuffleIndex(
        pool.map((item) => item.shuffleWeight).toList(growable: false),
        _random,
        currentIndex: currentIndex,
      );
    }
    if (pool.length == 1 || currentIndex < 0) {
      return _random.nextInt(pool.length);
    }
    final index = _random.nextInt(pool.length - 1);
    return index >= currentIndex ? index + 1 : index;
  }

  void toggleShuffle() {
    _shuffleEnabled = !_shuffleEnabled;
    if (_shuffleEnabled && _repeatMode == RepeatMode.one) {
      _repeatMode = RepeatMode.off;
      _playbackRepository.setRepeatMode(_repeatMode);
    }
    if (_shuffleEnabled) {
      _playbackRepository.setShuffleWeights({
        for (final song in _audioItems) song.id: song.shuffleWeight,
      });
    }
    _playbackRepository.setShuffleEnabled(_shuffleEnabled);
    _saveState();
    _notify();
  }

  void setPlaybackMode(PlaybackMode mode) {
    _shuffleEnabled = mode == PlaybackMode.shuffle;
    _repeatMode = switch (mode) {
      PlaybackMode.sequential => RepeatMode.off,
      PlaybackMode.repeatOne => RepeatMode.one,
      PlaybackMode.repeatAll || PlaybackMode.shuffle => RepeatMode.all,
    };
    if (_shuffleEnabled) {
      _playbackRepository.setShuffleWeights({
        for (final song in _audioItems) song.id: song.shuffleWeight,
      });
    }
    _playbackRepository.setShuffleEnabled(_shuffleEnabled);
    _playbackRepository.setRepeatMode(_repeatMode);
    _saveState();
    _notify();
  }

  Future<void> setShuffleWeight(String mediaId, int value) async {
    final item = _findItem(mediaId);
    if (item == null || item.kind != MediaKind.audio) return;
    final weight = value.clamp(1, MediaItem.maximumShuffleWeight);
    if (weight == item.shuffleWeight) return;
    _replaceItem(item.copyWith(shuffleWeight: weight));
    _saveState(partitions: const {AppStoragePartition.library});
    _notify();
    await _playbackRepository.setShuffleWeights({
      for (final song in _audioItems) song.id: song.shuffleWeight,
    });
  }

  void cycleRepeatMode() {
    _repeatMode = switch (_repeatMode) {
      RepeatMode.off => RepeatMode.all,
      RepeatMode.all => RepeatMode.one,
      RepeatMode.one => RepeatMode.off,
    };
    _playbackRepository.setRepeatMode(_repeatMode);
    _saveState();
    _notify();
  }

  void togglePlaybackView() {
    if (_currentItem?.kind == MediaKind.video) {
      _playbackView = PlaybackView.video;
    } else {
      _playbackView = _playbackView == PlaybackView.artwork
          ? PlaybackView.lyrics
          : PlaybackView.artwork;
    }
    _saveState();
    _notify();
  }

  void setPlaybackView(PlaybackView view) {
    _playbackView = view;
    _saveState();
    _notify();
  }

  void seekToFraction(double fraction) {
    if (restoreBusy.value) return;
    final item = _currentItem;
    if (item == null) {
      return;
    }
    _playbackEpoch++;
    _position = item.duration * fraction.clamp(0, 1);
    _positionSampledAt = DateTime.now();
    if (!_playbackNeedsReload) _playbackRepository.seek(_position);
    _saveResumePosition(forceSave: true);
    _notify();
  }

  void enterPictureInPicture() {
    _playbackRepository.enterPictureInPicture().catchError((Object error) {
      _libraryStatusMessage = '进入小窗失败：$error';
      _saveState();
      _notify();
    });
  }

  Future<double?> adjustBrightness(double delta) {
    return _playbackRepository
        .adjustBrightness(delta)
        .catchError((Object error) {
      _libraryStatusMessage = '亮度调节失败：$error';
      _saveState();
      _notify();
      return null;
    });
  }

  Future<double?> adjustVolume(double delta) {
    return _playbackRepository.adjustVolume(delta).catchError((Object error) {
      _libraryStatusMessage = '音量调节失败：$error';
      _saveState();
      _notify();
      return null;
    });
  }

  Future<void> setVideoFullscreen(bool enabled) async {
    try {
      await _playbackRepository.setVideoFullscreen(enabled);
    } catch (error) {
      _libraryStatusMessage = '全屏亮度状态恢复失败：$error';
      _notify();
    }
  }

  void setPlaybackSpeed(double speed) {
    _playbackEpoch++;
    _playbackSpeed = ((speed * 10).roundToDouble() / 10).clamp(0.5, 2.0);
    _playbackRepository.setSpeed(_playbackSpeed);
    _saveState();
    _notify();
  }

  void setEqualizerPreset(EqualizerPreset preset) {
    if (_settings.equalizerPreset == preset) {
      return;
    }
    _settingsStore
        .update((current) => current.copyWith(equalizerPreset: preset));
    _applyEqualizerPreset();
    _saveState();
    _notify();
  }

  void setCustomEqualizerGain(int index, double gain) {
    if (index < 0 || index >= _settings.customEqualizerGains.length) {
      return;
    }
    final gains = List<double>.from(_settings.customEqualizerGains);
    gains[index] = gain.clamp(-10, 10).toDouble();
    _settingsStore.update((current) => current.copyWith(
          equalizerPreset: EqualizerPreset.custom,
          customEqualizerGains: gains,
        ));
    _applyEqualizerPreset();
    _saveState();
    _notify();
  }

  /// 时间维度定时：到点暂停；[finishCurrentSong] 为真时等本首放完再停。
  void setSleepTimer(Duration duration, {bool finishCurrentSong = false}) {
    _cancelSleepTimers();
    _playbackRepository.setVolumeScale(1.0);
    _sleepTimerMode = SleepTimerMode.duration;
    _sleepTimerSongs = 0;
    _sleepTimerFinishSong = finishCurrentSong;
    _sleepTimerWaitingForEnd = false;
    _sleepTimerEndsAt = DateTime.now().add(duration);
    _sleepTimer = Timer(duration, _onSleepTimerExpired);
    if (duration > LumioAppState._sleepFadeDuration) {
      _sleepFadeTimer =
          Timer(duration - LumioAppState._sleepFadeDuration, _startSleepFade);
    } else {
      _startSleepFade();
    }
    _saveState();
    _notify();
  }

  /// 歌曲维度定时：听完 [count] 首后暂停，当前这首算第一首。
  void setSleepTimerBySongs(int count) {
    _cancelSleepTimers();
    _playbackRepository.setVolumeScale(1.0);
    _sleepTimerMode = SleepTimerMode.songs;
    _sleepTimerSongs = count.clamp(1, sleepTimerMaxSongs);
    _sleepTimerFinishSong = false;
    _sleepTimerWaitingForEnd = false;
    _sleepTimerEndsAt = null;
    _saveState();
    _notify();
  }

  void _onSleepTimerExpired() {
    if (_sleepTimerFinishSong && _isPlaying) {
      // 已经到点但还在播：等这一首放完再停，不把歌切在半途。
      _sleepTimerWaitingForEnd = true;
      _notify();
      return;
    }
    _stopForSleepTimer();
  }

  /// 定时真正生效：淡出后暂停并清空状态。
  void _stopForSleepTimer() {
    _cancelSleepTimers();
    _transientSession = _transientSession?.copyWith(isPlaying: false);
    _completionSuppressed = true;
    _isPlaying = false;
    _stopPositionTimer();
    _saveResumePosition(forceSave: true);
    _playbackRepository.pause();
    _playbackRepository.setVolumeScale(1.0);
    _saveState();
    _notify();
  }

  void _cancelSleepTimers() {
    _sleepTimer?.cancel();
    _sleepFadeTimer?.cancel();
    _sleepTimer = null;
    _sleepFadeTimer = null;
    _sleepTimerEndsAt = null;
    _sleepTimerMode = null;
    _sleepTimerSongs = 0;
    _sleepTimerFinishSong = false;
    _sleepTimerWaitingForEnd = false;
  }

  void cancelSleepTimer() {
    _cancelSleepTimers();
    _playbackRepository.setVolumeScale(1.0);
    _saveState();
    _notify();
  }

  /// 一首歌放完时调用；返回 true 表示定时器接管了这一轮，不要再自动续播。
  bool _sleepTimerHandledCompletion() {
    if (_sleepTimerWaitingForEnd) {
      _stopForSleepTimer();
      return true;
    }
    if (_sleepTimerMode != SleepTimerMode.songs) return false;
    if (_sleepTimerSongs <= 1) {
      _stopForSleepTimer();
      return true;
    }
    _sleepTimerSongs--;
    _notify();
    return false;
  }

  void _startSleepFade() {
    if (_sleepTimerFinishSong) return;
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final endsAt = _sleepTimerEndsAt;
      if (endsAt == null) {
        _sleepFadeTimer?.cancel();
        _sleepFadeTimer = null;
        _playbackRepository.setVolumeScale(1.0);
        return;
      }
      final remaining = endsAt.difference(DateTime.now());
      final scale = (remaining.inMilliseconds /
              LumioAppState._sleepFadeDuration.inMilliseconds)
          .clamp(0.0, 1.0)
          .toDouble();
      _playbackRepository.setVolumeScale(scale);
      if (remaining <= Duration.zero) {
        _sleepFadeTimer?.cancel();
        _sleepFadeTimer = null;
      }
    });
  }

  void setAbLoopStart() {
    _abLoopStart = _position;
    final end = _abLoopEnd;
    if (end != null && end <= _abLoopStart!) {
      _abLoopEnd = null;
    }
    _saveState();
    _notify();
  }

  void setAbLoopEnd() {
    final start = _abLoopStart;
    if (start == null || _position <= start) {
      return;
    }
    _abLoopEnd = _position;
    _saveState();
    _notify();
  }

  void clearAbLoop() {
    _abLoopStart = null;
    _abLoopEnd = null;
    _saveState();
    _notify();
  }

  void addToQueue(String mediaId) {
    if (restoreBusy.value) return;
    if (_findItem(mediaId) == null) {
      return;
    }
    _queueIds = <String>[..._queueIds, mediaId];
    _syncNativeQueue();
    _saveState();
    _notify();
  }

  /// 从合集（专辑/艺术家/歌单）第一首开始播放，其余按顺序排入队列。
  /// 备份中尚未关联本机文件的记录会被跳过。
  /// 默认保留原有队列。允许调用方在用户确认后以合集替换队列。
  void playAll(Iterable<String> mediaIds, {bool replaceQueue = false}) {
    if (restoreBusy.value) return;
    final items = _itemsForIds(mediaIds.toList(growable: false))
        .where((item) => item.sourceId != portableMediaSource)
        .toList(growable: false);
    if (items.isEmpty) return;
    final rest = items.skip(1).map((item) => item.id).toList(growable: false);
    // 原生播放器启动时就需要拿到更新后的队列。
    _queueIds = replaceQueue ? rest : <String>[..._queueIds, ...rest];
    _play(items.first, useExplicitQueue: replaceQueue);
  }

  void addManyToQueue(Iterable<String> mediaIds) {
    if (restoreBusy.value) return;
    final validIds = mediaIds.where((id) => _findItem(id) != null).toList();
    if (validIds.isEmpty) {
      return;
    }
    _queueIds = <String>[..._queueIds, ...validIds];
    _syncNativeQueue();
    _saveState();
    _notify();
  }

  void removeFromQueue(String mediaId) {
    if (restoreBusy.value) return;
    final ids = List<String>.from(_queueIds);
    ids.remove(mediaId);
    _queueIds = ids;
    _syncNativeQueue();
    _saveState();
    _notify();
  }

  void removeFromQueueAt(int index) {
    if (restoreBusy.value) return;
    final ids = List<String>.from(_queueIds);
    if (index < 0 || index >= ids.length) {
      return;
    }
    ids.removeAt(index);
    _queueIds = ids;
    _syncNativeQueue();
    _saveState();
    _notify();
  }

  void reorderQueue(int oldIndex, int newIndex) {
    if (restoreBusy.value) return;
    final ids = List<String>.from(_queueIds);
    if (!_canReorder(ids, oldIndex, newIndex)) {
      return;
    }
    _reorder(ids, oldIndex, newIndex);
    _queueIds = ids;
    _syncNativeQueue();
    _saveState();
    _notify();
  }

  void clearQueue() {
    if (restoreBusy.value) return;
    if (_queueIds.isEmpty) {
      return;
    }
    _queueIds = const <String>[];
    _syncNativeQueue();
    _saveState();
    _notify();
  }

  void _handlePlaybackEvent(PlaybackEvent event) {
    if (restoreBusy.value) return;
    if (_playbackNeedsReload &&
        (event.type == PlaybackEventType.completed ||
            event.type == PlaybackEventType.mediaItemChanged ||
            event.type == PlaybackEventType.nativePlaybackStateChanged)) return;
    switch (event.type) {
      case PlaybackEventType.completed:
        if (event.mediaId == null || event.mediaId == _currentItem?.id) {
          _handlePlaybackCompleted();
        }
      case PlaybackEventType.error:
        if (event.mediaId != null && event.mediaId != _currentItem?.id) return;
        _playbackError = event.message.isEmpty ? '媒体播放失败。' : event.message;
        _isPlaying = false;
        _stopPositionTimer();
        _saveState();
        _notify();
      case PlaybackEventType.videoTextureChanged:
        _videoTextureId = event.videoTextureId;
        _videoAspectRatio = null;
        _notify();
      case PlaybackEventType.videoAspectRatioChanged:
        if (event.mediaId != null && event.mediaId != _currentItem?.id) return;
        _videoAspectRatio = event.videoAspectRatio;
        _notify();
      case PlaybackEventType.play:
        _resumeFromSystem();
      case PlaybackEventType.pause:
        _interruptionController.cancelPendingResume();
        _pauseFromSystem();
      case PlaybackEventType.toggle:
        togglePlaying();
      case PlaybackEventType.next:
        next();
      case PlaybackEventType.previous:
        previous();
      case PlaybackEventType.interruptionBegan:
        _interruptionController.begin(
          wasPlaying: _isPlaying,
          mayResume: event.mayResume,
        );
        _pauseFromSystem();
      case PlaybackEventType.interruptionEnded:
        if (_interruptionController.end() && event.mayResume) {
          _resumeFromSystem();
        }
      case PlaybackEventType.pictureInPictureChanged:
        _isInPictureInPicture = event.isInPictureInPicture;
        _notify();
      case PlaybackEventType.mediaItemChanged:
        final stopForSleepTimer =
            event.natural && _sleepTimerHandledCompletion();
        _handleNativeMediaItemChanged(
          event.mediaId,
          restarted: event.restarted ||
              (event.natural && event.mediaId == _currentItem?.id),
          autoplay: !stopForSleepTimer,
        );
      case PlaybackEventType.nativePlaybackStateChanged:
        _handleNativePlaybackStateChanged(event.isPlaying);
    }
  }

  void _handleNativeMediaItemChanged(String? mediaId,
      {bool restarted = false, bool autoplay = true}) {
    if (mediaId == null || (mediaId == _currentItem?.id && !restarted)) {
      return;
    }
    final item = _findItem(mediaId);
    if (item == null) {
      return;
    }
    final isTransient = _transientMedia.containsKey(mediaId);
    if (!isTransient) _clearTransientSession();
    final queueIndex = _queueIds.indexOf(mediaId);
    if (queueIndex >= 0) {
      final nextQueueIds = List<String>.from(_queueIds)..removeAt(queueIndex);
      _queueIds = nextQueueIds;
    }
    _playbackStartRevision++;
    _playbackEpoch++;
    _lyricCalibration = null;
    if (!isTransient) {
      _recordPosition();
      _rememberAudioPlayback();
    }
    final resume = restarted ? Duration.zero : _initialPlaybackPosition(item);
    _setResumePosition(item, resume);
    _currentItem =
        isTransient ? item : item.copyWith(playCount: item.playCount + 1);
    _videoAspectRatio = null;
    _playbackError = null;
    if (!isTransient) _replaceItem(_currentItem!);
    _position = resume;
    _positionSampledAt = DateTime.now();
    if (autoplay && !isTransient) _recordPlaybackHistory(item.id);
    if (resume > Duration.zero) unawaited(_playbackRepository.seek(resume));
    _isPlaying = autoplay;
    if (autoplay) {
      _startPositionTimer();
    } else {
      _stopPositionTimer();
    }
    if (_queueIds.isNotEmpty) _syncNativeQueue();
    _saveState(
      partitions: const <AppStoragePartition>{
        AppStoragePartition.session,
        AppStoragePartition.library,
      },
    );
    _notify();
  }

  void _handleNativePlaybackStateChanged(bool isPlaying) {
    if (_isPlaying == isPlaying) {
      return;
    }
    _isPlaying = isPlaying;
    if (isPlaying) {
      _startPositionTimer();
    } else {
      if (_currentItem != null &&
          _transientMedia.containsKey(_currentItem!.id)) {
        _transientSession = _transientSession?.copyWith(isPlaying: false);
      }
      _stopPositionTimer();
      _recordPosition();
    }
    _saveState();
    _notify();
  }

  void _pauseFromSystem() {
    if (!_isPlaying) {
      return;
    }
    _isPlaying = false;
    if (_currentItem != null && _transientMedia.containsKey(_currentItem!.id)) {
      _transientSession = _transientSession?.copyWith(isPlaying: false);
    }
    _stopPositionTimer();
    _recordPosition();
    _saveState();
    _notify();
  }

  void _resumeFromSystem() {
    if (_isPlaying) {
      return;
    }
    togglePlaying();
  }

  void _handlePlaybackCompleted() {
    final current = _currentItem;
    if (_completionSuppressed) {
      return;
    }
    if (current != null && _transientMedia.containsKey(current.id)) {
      _position = Duration.zero;
      releaseTransient(current.id);
      return;
    }
    if (_sleepTimerHandledCompletion()) return;
    if (current == null) {
      _isPlaying = false;
      _stopPositionTimer();
      _notify();
      return;
    }
    _position = Duration.zero;
    _setResumePosition(current, Duration.zero);
    if (_repeatMode == RepeatMode.one) {
      _position = Duration.zero;
      play(_currentItem ?? current);
      return;
    }
    final pool =
        (current.kind == MediaKind.video ? _videoItems : _sortedAudioItems())
            .where((e) => e.sourceId != portableMediaSource)
            .toList();
    final index = pool.indexWhere((item) => item.id == current.id);
    final isLast = index < 0 || index >= pool.length - 1;
    final queued = _popNextQueuedItem();
    if (queued != null) {
      play(queued);
      return;
    }
    if (_repeatMode == RepeatMode.off && isLast && !_shuffleEnabled) {
      _position = Duration.zero;
      _isPlaying = false;
      _stopPositionTimer();
      _saveState();
      _notify();
      return;
    }
    next();
  }

  void _startPositionTimer() {
    _playbackEpoch++;
    _positionTimer?.cancel();
    _positionTimer = Timer.periodic(const Duration(milliseconds: 700), (_) {
      _syncPlaybackPosition();
    });
  }

  void _stopPositionTimer() {
    _playbackEpoch++;
    _positionTimer?.cancel();
    _positionTimer = null;
  }

  Future<void> _syncPlaybackPosition() async {
    if (!_isPlaying ||
        _positionQueryInFlight ||
        _disposed ||
        restoreBusy.value) {
      return;
    }
    final epoch = _playbackEpoch;
    _positionQueryInFlight = true;
    Duration position;
    try {
      position = await _playbackRepository
          .position()
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      return;
    } finally {
      _positionQueryInFlight = false;
    }
    if (_disposed ||
        !_isPlaying ||
        epoch != _playbackEpoch ||
        position == Duration.zero) {
      return;
    }
    final item = _currentItem;
    _position = item == null || item.duration == Duration.zero
        ? position
        : position > item.duration
            ? item.duration
            : position;
    _positionSampledAt = DateTime.now();
    if (_currentItem?.kind == MediaKind.video) _saveResumePosition();
    final loopStart = _abLoopStart;
    final loopEnd = _abLoopEnd;
    if (loopStart != null && loopEnd != null && _position >= loopEnd) {
      _playbackEpoch++;
      _position = loopStart;
      _positionSampledAt = DateTime.now();
      await _playbackRepository.seek(loopStart);
    }
    if (_disposed) return;
    _notify();
  }

  /// 歌词/字幕高亮的刷新节拍。只做本地插值与通知，不读平台通道；
  /// 真实进度由 700ms 的位置采样校正。
  void _tickHighlight() {
    if (!_isPlaying || _disposed) return;
    if (_currentItem?.kind == MediaKind.video &&
        platformCapabilities.supportsSubtitleEditing) {
      subtitleChanges.value++;
    } else {
      lyricChanges.value++;
      _syncDesktopLyrics();
    }
  }

  void _stopPlayback() {
    _lyricCalibration = null;
    _saveResumePosition(forceSave: true);
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _playbackRepository.setVolumeScale(1.0);
    _isPlaying = false;
    _position = Duration.zero;
    _stopPositionTimer();
    _playbackRepository.stop();
  }

  Duration resumePositionFor(MediaItem item) {
    final milliseconds = _resumePositions[item.id];
    return milliseconds == null
        ? item.lastPosition
        : Duration(milliseconds: milliseconds);
  }

  void _remapResumePositions(Map<String, String> remap) {
    final moved = <String, int>{};
    for (final entry in remap.entries) {
      final position = _resumePositions.remove(entry.key);
      if (position != null) moved[entry.value] = position;
    }
    for (final entry in moved.entries) {
      _resumePositions.putIfAbsent(entry.key, () => entry.value);
    }
  }

  bool _setResumePosition(MediaItem item, Duration position) {
    if (position.isNegative) position = Duration.zero;
    if (_transientMedia.containsKey(item.id) ||
        _findItem(item.id) == null ||
        resumePositionFor(item) == position) return false;
    // An explicit zero must override positions from old library snapshots.
    _resumePositions[item.id] = position.inMilliseconds;
    return true;
  }

  bool _recordPosition() {
    final item = _currentItem;
    if (item == null) return false;
    final nextLastPosition = item.duration > Duration.zero &&
            _position >= item.duration - LumioAppState._resumeEndThreshold
        ? Duration.zero
        : _position;
    return _setResumePosition(item, nextLastPosition);
  }

  void _saveResumePosition({bool forceSave = false}) {
    if (!_recordPosition() && !forceSave) return;
    if (!forceSave) {
      final now = DateTime.now();
      final lastSaveAt = _lastResumePositionSaveAt;
      if (lastSaveAt != null &&
          now.difference(lastSaveAt) < LumioAppState._resumeSaveInterval) {
        return;
      }
      _lastResumePositionSaveAt = now;
    }
    _saveState();
  }

  void _applyEqualizerPreset() {
    _playbackRepository.setEqualizerPreset(
      _settings.equalizerPreset.name,
      customGains: _settings.customEqualizerGains,
    );
  }

  Duration _initialPlaybackPosition(MediaItem item) {
    final resume = resumePositionFor(item);
    if (resume <= Duration.zero) {
      return Duration.zero;
    }
    if (item.duration <= LumioAppState._resumeEndThreshold ||
        resume >= item.duration - LumioAppState._resumeEndThreshold) {
      return Duration.zero;
    }
    return resume;
  }

  List<MediaItem> _nativePlaybackQueue(
      MediaItem current, bool prioritizeQueue) {
    // 流式条目只能单独播放：远程地址进不了原生队列（队列按文件路径构造）。
    if (current.streaming) return <MediaItem>[current];
    if (prioritizeQueue) {
      // Media3 handles contiguous items of this kind. Dart starts the next
      // timeline when the queue switches between audio and video.
      return _queueIds
          .map(_findItem)
          .whereType<MediaItem>()
          .where((item) => item.sourceId != portableMediaSource)
          .takeWhile((item) => item.kind == current.kind)
          .toList(growable: false);
    }
    return (current.kind == MediaKind.video ? _videoItems : _sortedAudioItems())
        .where((item) => item.sourceId != portableMediaSource)
        .toList(growable: false);
  }

  void _syncNativeQueue() {
    final current = _currentItem;
    if (current == null || _playbackNeedsReload || _playbackError != null)
      return;
    final prioritizeQueue = _queueIds.isNotEmpty;
    unawaited(_playbackRepository
        .updateQueue(
      current,
      _nativePlaybackQueue(current, prioritizeQueue),
      prioritizeQueue: prioritizeQueue,
    )
        .catchError((Object error) {
      debugPrint('Unable to synchronize the native playback queue: $error');
    }));
  }

  MediaItem? _popNextQueuedItem() {
    final unresolved = <String>[];
    while (_queueIds.isNotEmpty) {
      final ids = List<String>.from(_queueIds);
      final nextId = ids.removeAt(0);
      _queueIds = ids;
      final item = _findItem(nextId);
      if (item?.sourceId == portableMediaSource) unresolved.add(nextId);
      if (item != null && item.sourceId != portableMediaSource) {
        _queueIds = [...unresolved, ...ids];
        _saveState();
        _notify();
        return item;
      }
    }
    _queueIds = unresolved;
    return null;
  }
}

class _PlaybackSessionSnapshot {
  const _PlaybackSessionSnapshot({
    required this.current,
    required this.position,
    required this.queueIds,
    required this.isPlaying,
    required this.lastAudioItemId,
    required this.lastAudioPosition,
  });

  final MediaItem? current;
  final Duration position;
  final List<String> queueIds;
  final bool isPlaying;
  final String? lastAudioItemId;
  final Duration lastAudioPosition;

  _PlaybackSessionSnapshot copyWith({bool? isPlaying}) =>
      _PlaybackSessionSnapshot(
        current: current,
        position: position,
        queueIds: queueIds,
        isPlaying: isPlaying ?? this.isPlaying,
        lastAudioItemId: lastAudioItemId,
        lastAudioPosition: lastAudioPosition,
      );
}
