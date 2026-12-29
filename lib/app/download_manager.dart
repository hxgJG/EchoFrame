import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:music_downloader/music_downloader.dart' show DownloadAborted;

import '../core/models/download_task.dart';
import '../core/models/media_item.dart';
import '../platform/downloads/download_task_store.dart';
import 'app_command.dart';

/// 下载任务的唯一写入者。进度走独立通知，其余变更才回调应用状态。
class DownloadManager {
  DownloadManager({
    required DownloadTaskStore store,
    required bool Function() writable,
    required bool Function() disposed,
    required VoidCallback onChanged,
  })  : _store = store,
        _writable = writable,
        _disposed = disposed,
        _onChanged = onChanged;

  final DownloadTaskStore _store;
  final bool Function() _writable;
  final bool Function() _disposed;
  final VoidCallback _onChanged;
  final List<DownloadTask> _tasks = <DownloadTask>[];
  final ValueNotifier<int> progress = ValueNotifier<int>(0);
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  void _changed() {
    changes.value++;
    _onChanged();
  }

  final Set<String> _unwinding = <String>{};
  Timer? _progressTimer;
  bool _archiveReadable = false;
  bool _archiveRetrying = false;
  String? _warning;
  int _revision = 0;

  List<DownloadTask> get tasks => List<DownloadTask>.unmodifiable(_tasks);
  bool get archiveReadable => _archiveReadable;
  bool get archiveRetrying => _archiveRetrying;
  String? get warning => _warning;
  bool get hasUnwinding => _unwinding.isNotEmpty;
  bool get hasRunning =>
      _tasks.any((task) => task.status == DownloadStatus.running);
  bool containsUnwinding(String id) => _unwinding.contains(id);
  DownloadTask? taskForId(String id) =>
      _tasks.where((task) => task.id == id).firstOrNull;
  bool isActive(DownloadTask task) =>
      !_disposed() &&
      identical(taskForId(task.id), task) &&
      task.status == DownloadStatus.running;

  Future<void> restore() async {
    try {
      final restored = await _store.load();
      if (_disposed()) return;
      final liveIds = _tasks.map((task) => task.id).toSet();
      _tasks.addAll(restored.where((task) => !liveIds.contains(task.id)));
      _archiveReadable = true;
      _warning = null;
    } catch (_) {
      if (_disposed()) return;
      _archiveReadable = false;
      _warning = '无法读取下载记录。已保留原存档，请重试读取。';
    }
    _changed();
  }

  Future<void> retryArchive() async {
    if (_archiveRetrying || _warning == null) return;
    _archiveRetrying = true;
    try {
      if (!_archiveReadable) await restore();
      if (_archiveReadable && !_disposed()) await persist();
    } finally {
      _archiveRetrying = false;
    }
  }

  Future<void> persist() async {
    if (!_archiveReadable) return;
    final revision = ++_revision;
    try {
      await _store.save(tasks);
      if (_disposed() || revision != _revision) return;
      if (_warning == null) return;
      _warning = null;
    } catch (_) {
      if (_disposed() || revision != _revision) return;
      _warning = '下载结果不受影响，但任务记录未保存。请重试保存。';
    }
    _changed();
  }

  bool canCancel(DownloadTask task) =>
      isActive(task) && !task.importing && !task.cancelRequested;

  bool canRetry(DownloadTask task) =>
      !_disposed() &&
      _writable() &&
      identical(taskForId(task.id), task) &&
      !_unwinding.contains(task.id) &&
      const {
        DownloadStatus.failed,
        DownloadStatus.interrupted,
        DownloadStatus.cancelled,
      }.contains(task.status);

  bool aborted(DownloadTask task) => !isActive(task) || task.cancelRequested;

  void checkAborted(DownloadTask task) {
    if (aborted(task)) throw const DownloadAborted();
  }

  AppCommandResult cancel(String taskId) {
    final task = taskForId(taskId);
    if (task == null) return const AppCommandResult.notFound('这条下载任务已经不在了。');
    if (task.status == DownloadStatus.done) {
      return const AppCommandResult.conflict('这条任务已经完成，无需取消。');
    }
    if (task.status != DownloadStatus.running) {
      return const AppCommandResult.conflict('这条任务已经结束，无需取消。');
    }
    if (!canCancel(task)) {
      return const AppCommandResult.conflict('这条任务正在结束或入库，请稍后再试。');
    }
    task.cancelRequested = true;
    markCancelled(task);
    return const AppCommandResult.succeeded('已取消下载，已保存的进度会保留。');
  }

  DownloadTask begin({
    required String id,
    required String title,
    required MediaKind kind,
    String? mediaId,
    String? sourceTitle,
    String? sourceArtist,
    Duration? expectedDuration,
    bool upgradeQuality = false,
  }) {
    if (!_writable()) throw StateError('本地媒体库暂不可写，未开始下载。');
    final previous = taskForId(id);
    if (previous?.status == DownloadStatus.running || _unwinding.contains(id)) {
      throw StateError('这条任务仍在执行或正在结束，请稍后再试。');
    }
    final task = DownloadTask(
      id: id,
      title: title,
      kind: kind,
      status: DownloadStatus.running,
      mediaId: mediaId,
      resultMediaId: previous?.resultMediaId,
      sourceTitle: sourceTitle,
      sourceArtist: sourceArtist,
      expectedDuration: expectedDuration,
      upgradeQuality: upgradeQuality,
    );
    _unwinding.add(id);
    _tasks.removeWhere((item) => item.id == id);
    _tasks.insert(0, task);
    unawaited(persist());
    _changed();
    return task;
  }

  void update(DownloadTask task, {int? received, int? total, String? message}) {
    if (aborted(task)) return;
    final progressChanged = (received != null && received != task.received) ||
        (total != null && total != task.total);
    if (received != null) task.received = received;
    if (total != null) task.total = total;
    if (message != null) task.message = message;
    task.updatedAt = DateTime.now();
    if (message != null) {
      _changed();
    } else if (progressChanged) {
      _progressTimer ??= Timer(const Duration(milliseconds: 150), () {
        _progressTimer = null;
        if (!_disposed()) progress.value++;
      });
    }
  }

  void finish(DownloadTask task,
      {required bool ok, String? message, String? resultMediaId}) {
    if (aborted(task)) return;
    task.status = ok ? DownloadStatus.done : DownloadStatus.failed;
    if (resultMediaId != null) task.resultMediaId = resultMediaId;
    if (message != null) task.message = message;
    if (ok && task.total != null) task.received = task.total!;
    task.updatedAt = DateTime.now();
    unawaited(persist());
    _changed();
  }

  void markCancelled(DownloadTask task) {
    if (!isActive(task)) return;
    task.status = DownloadStatus.cancelled;
    task.message = '已取消';
    task.updatedAt = DateTime.now();
    unawaited(persist());
    _changed();
  }

  void markImporting(DownloadTask task) {
    if (isActive(task)) task.importing = true;
  }

  Future<AppCommandResult> clearFinished() async {
    if (!_archiveReadable) {
      return const AppCommandResult.unavailable('下载记录尚不可读，未清理。请先重试读取。');
    }
    final count =
        _tasks.where((task) => task.status == DownloadStatus.done).length;
    if (count == 0) {
      return const AppCommandResult.unchanged('没有可清理的已完成记录。');
    }
    _tasks.removeWhere((task) => task.status == DownloadStatus.done);
    _changed();
    await persist();
    return AppCommandResult.succeeded('已清理 $count 条已完成记录，媒体文件未删除。');
  }

  void endUnwinding(String id) {
    if (!_unwinding.remove(id)) return;
    if (!_disposed()) _changed();
  }

  void dispose() {
    _progressTimer?.cancel();
    _progressTimer = null;
    progress.dispose();
    changes.dispose();
  }
}
