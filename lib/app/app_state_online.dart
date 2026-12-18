part of 'app_state.dart';

/// 在线取歌：搜索、下载并入库。助手和榜单共用同一条链路。
extension OnlineDownloadState on LumioAppState {
  /// 下载一首歌的 MV：三家一起比清晰度，优先 720p 以上。
  Future<String> downloadMv(MediaItem song,
      {void Function(String)? onStatus,
      NeteaseMvCatalog? catalog,
      QqMvCatalog? qqCatalog,
      KugouMvCatalog? kugouCatalog}) async {
    if (_mvDownloading) return '正在下载其它 MV，请稍后再试。';
    final linked = song.mvVideoId == null ? null : _findItem(song.mvVideoId!);
    if (linked != null) {
      return '《${song.title}》已经有 MV 了（${linked.resolution ?? '已下载'}），'
          '直接说「播放这首的 MV」就能看；想换更清晰的可以说「换成更清晰的 MV」。';
    }
    MediaItem? orphan;
    for (final item in _videoItems) {
      if (item.mvForAudioId == song.id) {
        orphan = item;
        break;
      }
    }
    if (orphan != null) {
      _replaceItem(song.copyWith(mvVideoId: orphan.id));
      _saveState(partitions: const {AppStoragePartition.library});
      _notify();
      return '《${song.title}》的 MV 已经在视频库里，已重新关联（${orphan.resolution ?? '已下载'}）。';
    }
    _mvDownloading = true;
    DownloadTask? downloadTask;
    final qq = qqCatalog ?? QqMvCatalog();
    final netease = catalog ?? NeteaseMvCatalog();
    final kugou = kugouCatalog ?? KugouMvCatalog();
    try {
      onStatus?.call('正在搜索 MV');
      final choices = await _resolveMvChoices(song, qq, netease, kugou);
      if (choices.isEmpty) {
        return '《${song.title}》的 MV 暂时取不到可下载地址。';
      }
      final high = choices.where((choice) => choice.height >= 720).toList();
      final chosen = high.isNotEmpty ? high.first : choices.first;
      if (chosen.previewOnly) {
        return '《${song.title}》的 MV 只有试看片段，未下载。';
      }
      // 边下边播：先把远程地址交给播放器起播，下载在后台继续。
      final streamId = 'mv-stream-${_shortHash(song.id)}';
      final streamItem = MediaItem(
        id: streamId,
        kind: MediaKind.video,
        title: chosen.name,
        artist: chosen.artist,
        album: '',
        duration:
            chosen.duration > Duration.zero ? chosen.duration : song.duration,
        path: chosen.url,
        folder: 'MV',
        addedAt: DateTime.now(),
        accentColor: const Color(0xff276d60),
        resolution: chosen.label,
        streaming: true,
        mvForAudioId: song.id,
      );
      playStreaming(streamItem);
      final task = downloadTask = _beginDownload(
        id: 'mv-${song.id}',
        title: '${song.title} 的 MV',
        kind: MediaKind.video,
        mediaId: song.id,
        sourceTitle: song.title,
        sourceArtist: song.artist,
      );
      final downloadDir = Directory(
          '${(await getApplicationSupportDirectory()).path}/downloads/mv');
      await downloadDir.create(recursive: true);
      final downloadKey = 'mv-${_shortHash(song.id)}';
      var lastPercent = -1;
      onStatus?.call('正在下载 ${chosen.label} 视频');
      final file = await _fetchMvFile(chosen, qq, netease, kugou,
          dir: downloadDir,
          key: downloadKey,
          isCancelled: () => downloadTask?.cancelRequested ?? false,
          onProgress: (received, total) {
            if (total == null || total <= 0) return;
            final percent = (received * 100 ~/ total).clamp(0, 100);
            _updateDownload(task, received: received, total: total);
            if (percent != lastPercent) {
              lastPercent = percent;
              onStatus?.call('正在下载 ${chosen.label} 视频 $percent%');
            }
          });
      try {
        final video = await importOnlineAudio(
          source: file,
          gequbaoId: 'mv-${song.id}',
          title: chosen.name,
          artist: chosen.artist,
          extension: 'mp4',
          duration:
              chosen.duration > Duration.zero ? chosen.duration : song.duration,
          folder: 'MV',
          kind: MediaKind.video,
          mvForAudioId: song.id,
        );
        if (chosen.height > 0) {
          _replaceItem(video.copyWith(resolution: chosen.label));
        }
        final latest = _findItem(song.id);
        if (latest != null) {
          _replaceItem(latest.copyWith(mvVideoId: video.id));
          _saveState(partitions: const {AppStoragePartition.library});
          _notify();
        }
        // 正在看的就是这条流，切到本地文件后接着播。
        if (_currentItem?.id == streamId) {
          final position = _position;
          play(video, startPosition: position);
          releaseTransient(streamId);
        }
        final qualityNote = chosen.height < 720 ? '，未找到 720p 以上版本' : '';
        task.resultMediaId = video.id;
        _finishDownload(task, ok: true, message: '已下载 ${chosen.label}');
        return '已下载《${chosen.name}》MV（${chosen.label}$qualityNote，来源${chosen.source}），'
            '并关联到《${song.title}》。';
      } finally {
        try {
          await file.delete();
        } on FileSystemException {
          // 缓存目录可能已被系统清理。
        }
      }
    } on DownloadAborted {
      if (downloadTask != null) _markCancelled(downloadTask);
      return '已取消下载，已保存的进度会保留。';
    } on FormatException catch (error) {
      if (downloadTask != null) {
        _finishDownload(downloadTask, ok: false, message: error.message);
      }
      return 'MV 下载失败：${error.message}';
    } finally {
      _mvDownloading = false;
      if (qqCatalog == null) qq.close();
      if (catalog == null) netease.close();
      if (kugouCatalog == null) kugou.close();
    }
  }

  /// 批量给多首歌找 MV：逐首执行，进度通过 [onProgress] 回传。
  Future<String> findMvForSongs(Iterable<MediaItem> songs,
      {void Function(String message)? onProgress}) async {
    final targets = songs
        .where((song) => song.kind == MediaKind.audio && song.mvVideoId == null)
        .toList(growable: false);
    if (targets.isEmpty) {
      return '这些歌都已经有 MV 了。';
    }
    final lines = <String>[];
    for (var index = 0; index < targets.length; index++) {
      final song = targets[index];
      onProgress?.call('（${index + 1}/${targets.length}）正在处理《${song.title}》…');
      final message = await downloadMv(song);
      lines.add('${index + 1}. ${song.title}：$message');
    }
    final done = lines.where((line) => line.contains('已下载')).length;
    return '批量找 MV 结束：${targets.length} 首里成功 $done 首。\n${lines.join('\n')}';
  }

  /// 换成更清晰的 MV：已有 MV 时只在能找到更高清晰度时替换，旧文件一并清理。
  Future<String> upgradeMv(MediaItem song,
      {void Function(String)? onStatus,
      NeteaseMvCatalog? catalog,
      QqMvCatalog? qqCatalog,
      KugouMvCatalog? kugouCatalog}) async {
    final linked = song.mvVideoId == null ? null : _findItem(song.mvVideoId!);
    if (linked == null) {
      return downloadMv(song,
          onStatus: onStatus,
          catalog: catalog,
          qqCatalog: qqCatalog,
          kugouCatalog: kugouCatalog);
    }
    if (_mvDownloading) return '正在下载其它 MV，请稍后再试。';
    final current = int.tryParse(
            RegExp(r'(\d+)p').firstMatch(linked.resolution ?? '')?.group(1) ??
                '') ??
        0;
    _mvDownloading = true;
    final qq = qqCatalog ?? QqMvCatalog();
    final netease = catalog ?? NeteaseMvCatalog();
    final kugou = kugouCatalog ?? KugouMvCatalog();
    try {
      onStatus?.call('正在查找更清晰的版本');
      final choices = await _resolveMvChoices(song, qq, netease, kugou);
      if (choices.isEmpty) return '暂时取不到《${song.title}》的 MV 地址。';
      final best = choices.first;
      if (best.previewOnly) return '《${song.title}》的 MV 只有试看片段，未替换。';
      if (best.height <= current) {
        return '《${song.title}》的 MV 已经是能找到的最高清晰度（${current}p）。';
      }
      final downloadDir = Directory(
          '${(await getApplicationSupportDirectory()).path}/downloads/mv');
      await downloadDir.create(recursive: true);
      var lastPercent = -1;
      onStatus?.call('正在下载 ${best.label} 视频');
      final file = await _fetchMvFile(best, qq, netease, kugou,
          dir: downloadDir,
          key: 'mv-${_shortHash(song.id)}', onProgress: (received, total) {
        if (total == null || total <= 0) return;
        final percent = (received * 100 ~/ total).clamp(0, 100);
        if (percent != lastPercent) {
          lastPercent = percent;
          onStatus?.call('正在下载 ${best.label} 视频 $percent%');
        }
      });
      final oldPath = linked.path;
      final oldId = linked.id;
      try {
        final video = await importOnlineAudio(
          source: file,
          gequbaoId: 'mv-${song.id}',
          title: best.name,
          artist: best.artist,
          extension: 'mp4',
          duration:
              best.duration > Duration.zero ? best.duration : song.duration,
          folder: 'MV',
          kind: MediaKind.video,
          mvForAudioId: song.id,
        );
        if (best.height > 0) {
          _replaceItem(video.copyWith(resolution: best.label));
        }
        final latest = _findItem(song.id);
        if (latest != null) {
          _replaceItem(latest.copyWith(mvVideoId: video.id));
        }
        await deleteMediaFiles(<String>[oldId]);
        try {
          await File(oldPath).delete();
        } on FileSystemException {
          // 旧文件可能已被移动或删除。
        }
        _saveState(partitions: const {AppStoragePartition.library});
        _notify();
        return '已把《${song.title}》的 MV 换成 ${best.label}（来源${best.source}）。';
      } finally {
        try {
          await file.parent.delete(recursive: true);
        } on FileSystemException {
          // 忽略临时目录清理失败。
        }
      }
    } on FormatException catch (error) {
      return 'MV 下载失败：${error.message}';
    } finally {
      _mvDownloading = false;
      if (qqCatalog == null) qq.close();
      if (catalog == null) netease.close();
      if (kugouCatalog == null) kugou.close();
    }
  }

  /// 三家各自解析一次，按清晰度从高到低排序（同清晰度优先非试看）。
  Future<List<_MvChoice>> _resolveMvChoices(MediaItem song, QqMvCatalog qq,
      NeteaseMvCatalog netease, KugouMvCatalog kugou) async {
    final choices = <_MvChoice>[];
    final qqHit = await _pickQqMv(song, qq);
    if (qqHit != null) {
      final play = await qq.resolve(qqHit.vid);
      if (play != null) {
        choices.add(_MvChoice(
          url: play.url,
          height: play.height,
          source: 'QQ 音乐',
          name: qqHit.name,
          artist: qqHit.artist,
          duration: qqHit.duration,
          previewOnly: play.previewOnly,
        ));
      }
    }
    final neHit = await _pickNeteaseMv(song, netease);
    if (neHit != null) {
      final play = await netease.resolve(neHit.id);
      if (play != null) {
        choices.add(_MvChoice(
          url: play.url,
          height: int.tryParse(play.quality) ?? 0,
          source: '网易云音乐',
          name: neHit.name,
          artist: neHit.artist,
          duration: neHit.duration,
        ));
      }
    }
    final kgHit = await _pickKugouMv(song, kugou);
    if (kgHit != null) {
      final play = await kugou.resolve(kgHit.hash);
      if (play != null) {
        choices.add(_MvChoice(
          url: play.url,
          height: play.height,
          source: '酷狗音乐',
          name: kgHit.name,
          artist: kgHit.singer,
          duration: kgHit.duration,
          backup: play.backup,
        ));
      }
    }
    choices.sort((a, b) {
      if (a.height != b.height) return b.height.compareTo(a.height);
      if (a.previewOnly != b.previewOnly) return a.previewOnly ? 1 : -1;
      return 0;
    });
    return choices;
  }

  Future<File> _fetchMvFile(
    _MvChoice choice,
    QqMvCatalog qq,
    NeteaseMvCatalog netease,
    KugouMvCatalog kugou, {
    required Directory dir,
    required String key,
    void Function(int received, int? total)? onProgress,
    bool Function()? isCancelled,
  }) {
    return switch (choice.source) {
      'QQ 音乐' => qq.download(choice.url,
          directory: dir,
          key: key,
          onProgress: onProgress,
          isCancelled: isCancelled),
      '酷狗音乐' => kugou.download(choice.url,
          backup: choice.backup,
          directory: dir,
          key: key,
          onProgress: onProgress,
          isCancelled: isCancelled),
      _ => netease.download(choice.url,
          duration: Duration.zero,
          directory: dir,
          key: key,
          onProgress: onProgress,
          isCancelled: isCancelled),
    };
  }

  /// 给下载缓存用的短标识，重试时能找到同一份「.part」。
  String _shortHash(String value) {
    var hash = 0;
    for (final unit in value.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return hash.toRadixString(16);
  }

  String _normName(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[\s·・]'), '');

  bool _artistMatches(String a, String b) {
    final left = _normName(a);
    final right = _normName(b);
    if (left.isEmpty || right.isEmpty) return true;
    return left.contains(right) || right.contains(left);
  }

  Future<QqMv?> _pickQqMv(MediaItem song, QqMvCatalog catalog) async {
    final results = await catalog.search('${song.title} ${song.artist}'.trim());
    for (final mv in results) {
      if (!titlesMatch(mv.name, song.title)) continue;
      if (!_artistMatches(mv.artist, song.artist)) continue;
      return mv;
    }
    return null;
  }

  Future<KugouMv?> _pickKugouMv(MediaItem song, KugouMvCatalog catalog) async {
    final results = await catalog.search('${song.title} ${song.artist}'.trim());
    for (final mv in results) {
      if (!titlesMatch(mv.name, song.title)) continue;
      if (!_artistMatches(mv.singer, song.artist)) continue;
      return mv;
    }
    return null;
  }

  Future<NeteaseMv?> _pickNeteaseMv(
      MediaItem song, NeteaseMvCatalog catalog) async {
    final results = await catalog.search('${song.title} ${song.artist}'.trim());
    for (final mv in results) {
      if (!titlesMatch(mv.name, song.title)) continue;
      if (!_artistMatches(mv.artist, song.artist)) continue;
      return mv;
    }
    return null;
  }

  Future<MediaItem> downloadOnlineSong(
    String title,
    String artist, {
    Duration? expectedDuration,
    void Function(String message)? onStatus,
  }) async {
    final downloader = OnlineSongDownloader(advisor: downloadAdvisor);
    final task = _beginDownload(
      id: 'song-$title-$artist',
      title: artist.isEmpty ? title : '$title - $artist',
      kind: MediaKind.audio,
      sourceTitle: title,
      sourceArtist: artist,
    );
    try {
      final resumeDir = Directory(
          '${(await getApplicationSupportDirectory()).path}/downloads/songs');
      await resumeDir.create(recursive: true);
      var lastPercent = -1;
      String? streamId;
      final download = await downloader
          .download(
        title,
        artist,
        expectedDuration: expectedDuration,
        onStatus: onStatus,
        isCancelled: () => task.cancelRequested,
        onDirectUrl: (direct) {
          // 拿到直链立刻起播，下载在后台继续。
          final id = 'song-stream-${_shortHash('$title|$artist')}';
          streamId = id;
          playStreaming(MediaItem(
            id: id,
            kind: MediaKind.audio,
            title: title,
            artist: artist,
            album: '',
            duration: expectedDuration ?? Duration.zero,
            path: direct.toString(),
            folder: '在线',
            addedAt: DateTime.now(),
            accentColor: const Color(0xff276d60),
            streaming: true,
          ));
        },
        resumeDir: resumeDir,
        resumeKey: 'song-${_shortHash('$title|$artist')}',
        onProgress: (received, total) {
          if (total == null || total <= 0) return;
          final percent = (received * 100 ~/ total).clamp(0, 100);
          _updateDownload(task, received: received, total: total);
          if (percent == lastPercent) return;
          lastPercent = percent;
          onStatus?.call('正在下载 $percent%');
        },
      )
          .timeout(const Duration(minutes: 5), onTimeout: () {
        throw const FormatException('下载超时，已保留进度，稍后可以继续下载。');
      });
      try {
        final imported = await importOnlineAudio(
          source: download.file,
          gequbaoId: 'agent',
          title: title,
          artist: artist,
          extension: download.extension,
          duration: download.duration,
        );
        task.resultMediaId = imported.id;
        _finishDownload(task, ok: true, message: '已入库');
        // 正在听这条流时切到本地文件，避免继续占着网络。
        if (streamId != null && _currentItem?.id == streamId) {
          final position = _position;
          play(imported, startPosition: position);
          releaseTransient(streamId!);
        }
        return imported;
      } finally {
        try {
          await download.file.delete();
        } on FileSystemException {
          // 导入后临时文件可能已被系统清理。
        }
      }
    } on DownloadAborted {
      _markCancelled(task);
      throw const FormatException('已取消下载，已保存的进度会保留。');
    } on FormatException catch (error) {
      _finishDownload(task, ok: false, message: error.message);
      rethrow;
    } on Object catch (error) {
      _finishDownload(task, ok: false, message: '$error');
      rethrow;
    } finally {
      downloader.close();
    }
  }
}

/// MV 候选：把一个可下载地址和它的来源、清晰度放在一起比较。
class _MvChoice {
  const _MvChoice({
    required this.url,
    required this.height,
    required this.source,
    required this.name,
    required this.artist,
    required this.duration,
    this.backup,
    this.previewOnly = false,
  });

  final String url;
  final int height;
  final String source;
  final String name;
  final String artist;
  final Duration duration;
  final String? backup;
  final bool previewOnly;

  String get label => '${height}p';
}
