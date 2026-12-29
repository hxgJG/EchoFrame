part of 'app_state.dart';

/// 下载中心：每次执行使用独立的任务对象作为轮次令牌。
extension DownloadTasksState on LumioAppState {
  String? get downloadArchiveWarning => _downloads.warning;

  Future<void> _restoreDownloadTasks() => _downloads.restore();

  Future<void> retryDownloadArchive() => _downloads.retryArchive();

  DownloadTask? _taskForId(String id) => _downloads.taskForId(id);

  bool canCancelDownload(DownloadTask task) => _downloads.canCancel(task);

  bool canRetryDownload(DownloadTask task) => _downloads.canRetry(task);

  bool get canClearFinishedDownloads => _downloads.archiveReadable;

  bool _downloadAborted(DownloadTask task) => _downloads.aborted(task);

  void _checkDownload(DownloadTask task) => _downloads.checkAborted(task);

  void cancelDownload(String taskId) => _downloads.cancel(taskId);

  AppCommandResult cancelDownloadTask(String taskId) =>
      _downloads.cancel(taskId);

  DownloadTask _beginDownload({
    required String id,
    required String title,
    required MediaKind kind,
    String? mediaId,
    String? sourceTitle,
    String? sourceArtist,
    Duration? expectedDuration,
    bool upgradeQuality = false,
  }) {
    return _downloads.begin(
      id: id,
      title: title,
      kind: kind,
      mediaId: mediaId,
      sourceTitle: sourceTitle,
      sourceArtist: sourceArtist,
      expectedDuration: expectedDuration,
      upgradeQuality: upgradeQuality,
    );
  }

  void _updateDownload(DownloadTask task,
          {int? received, int? total, String? message}) =>
      _downloads.update(task,
          received: received, total: total, message: message);

  void _finishDownload(DownloadTask task,
          {required bool ok, String? message, String? resultMediaId}) =>
      _downloads.finish(task,
          ok: ok, message: message, resultMediaId: resultMediaId);

  void _markCancelled(DownloadTask task) => _downloads.markCancelled(task);

  Future<AppCommandResult> clearFinishedDownloads() =>
      _downloads.clearFinished();

  Future<String> retryDownload(String taskId) async =>
      (await retryDownloadTask(taskId)).message;

  Future<AppCommandResult> retryDownloadTask(String taskId) async {
    await startupReady;
    final task = _taskForId(taskId);
    if (task == null || _disposed)
      return const AppCommandResult.notFound('这条下载任务已经不在了。');
    if (_portableBackupBusy || _isStorageReadOnly || _storageRetrying)
      return const AppCommandResult.unavailable('本地媒体库暂不可写，未重试下载。');
    if (task.status == DownloadStatus.running ||
        _downloads.containsUnwinding(taskId)) {
      return const AppCommandResult.conflict('这条任务仍在执行或正在结束，请稍后再试。');
    }
    if (task.status == DownloadStatus.unknown)
      return const AppCommandResult.invalid('无法识别这条下载任务，请重新搜索来源。');
    if (task.status == DownloadStatus.done)
      return const AppCommandResult.conflict('这条任务已经完成。');
    final song = task.mediaId == null ? null : _findItem(task.mediaId!);
    if (task.kind == MediaKind.video) {
      if (task.mediaId == null)
        return const AppCommandResult.invalid('无法重试 MV：任务缺少关联歌曲 ID。');
      if (song == null || song.kind != MediaKind.audio) {
        return const AppCommandResult.notFound('找不到对应的歌曲，可能已从音乐库移除。');
      }
      final message = await downloadMv(song,
          retryTaskId: task.id, upgradeQuality: task.upgradeQuality);
      if (message.startsWith('已下载')) {
        return AppCommandResult.succeeded(message);
      }
      return message.contains('已取消')
          ? AppCommandResult.cancelled(message)
          : AppCommandResult.failed(message);
    }
    final title = (task.sourceTitle ?? song?.title)?.trim();
    final artist = (task.sourceArtist ?? song?.artist)?.trim();
    if (title == null || title.isEmpty)
      return const AppCommandResult.invalid('无法重试音频：任务缺少来源歌名。');
    if (artist == null)
      return const AppCommandResult.invalid('无法重试音频：任务缺少来源歌手字段。');
    try {
      final result = task.id.startsWith('song-netease-')
          ? await downloadNeteaseOnlineSong(
              title,
              artist,
              task.id.substring('song-netease-'.length),
              expectedDuration: task.expectedDuration,
              retryTaskId: task.id,
            )
          : await downloadOnlineSong(title, artist,
              expectedDuration: task.expectedDuration, retryTaskId: task.id);
      return AppCommandResult.succeeded('已重新下载《${result.title}》。');
    } on Object catch (error) {
      return AppCommandResult.failed('未完成重新下载：$error');
    }
  }
}
