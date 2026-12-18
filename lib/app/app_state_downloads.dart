part of 'app_state.dart';

/// 下载中心：维护进行中/已完成/失败的下载任务。
extension DownloadTasksState on LumioAppState {
  /// 新建或重置一条下载任务。
  DownloadTask _beginDownload({
    required String id,
    required String title,
    required MediaKind kind,
    String? mediaId,
  }) {
    final task = DownloadTask(
      id: id,
      title: title,
      kind: kind,
      status: DownloadStatus.running,
      mediaId: mediaId,
    );
    _downloadTasks.removeWhere((item) => item.id == id);
    _downloadTasks.insert(0, task);
    _notify();
    return task;
  }

  void _updateDownload(
    DownloadTask task, {
    int? received,
    int? total,
    String? message,
  }) {
    if (received != null) task.received = received;
    if (total != null) task.total = total;
    if (message != null) task.message = message;
    task.updatedAt = DateTime.now();
    _notify();
  }

  void _finishDownload(DownloadTask task, {required bool ok, String? message}) {
    if (task.status != DownloadStatus.running) return;
    task.status = ok ? DownloadStatus.done : DownloadStatus.failed;
    if (message != null) task.message = message;
    if (ok && task.total != null) task.received = task.total!;
    task.updatedAt = DateTime.now();
    _notify();
  }

  /// 清空已完成的任务。
  void clearFinishedDownloads() {
    _downloadTasks.removeWhere((task) => task.status == DownloadStatus.done);
    _notify();
  }

  /// 重新下载一条失败或未完成的任务。
  Future<String> retryDownload(String taskId) async {
    final task = _downloadTasks.where((item) => item.id == taskId).firstOrNull;
    if (task == null) return '这条下载任务已经不在了。';
    if (task.status == DownloadStatus.running) return '这条任务还在下载中。';
    final mediaId = task.mediaId;
    final song = mediaId == null ? null : _findSong(mediaId);
    if (song == null) return '找不到对应的歌曲，可能已从音乐库移除。';
    return task.kind == MediaKind.video
        ? _redownloadMv(task, song)
        : _reuploadSong(task, song);
  }

  Future<String> _redownloadMv(DownloadTask task, MediaItem song) async {
    // 重新关联前先清掉旧的 MV 引用，否则会被当成「已经有 MV」。
    if (song.mvVideoId != null) {
      _replaceItem(song.copyWith(clearMvVideo: true));
      _saveState();
    }
    return downloadMv(
      _findSong(song.id) ?? song,
      onStatus: (message) => _updateDownload(task, message: message),
    );
  }

  Future<String> _reuploadSong(DownloadTask task, MediaItem song) async {
    try {
      await downloadOnlineSong(
        song.title,
        song.artist,
        onStatus: (message) => _updateDownload(task, message: message),
      );
      _finishDownload(task, ok: true, message: '已重新下载');
      return '已重新下载《${song.title}》。';
    } on Object catch (error) {
      _finishDownload(task, ok: false, message: '$error');
      return '重新下载失败：$error';
    }
  }

  MediaItem? _findSong(String id) {
    for (final item in _audioItems) {
      if (item.id == id) return item;
    }
    return _mediaByIdCache?[id];
  }
}
