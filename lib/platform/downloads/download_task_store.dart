import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../core/models/download_task.dart';
import '../../core/models/media_item.dart';

/// 按提交顺序写入任务的不可变快照。只有完整写入后才替换活动存档。
class DownloadTaskStore {
  DownloadTaskStore({Future<Directory> Function()? directory})
      : _directory = directory ?? _defaultDirectory;

  final Future<Directory> Function() _directory;
  Future<void> _tail = Future<void>.value();

  static Future<Directory> _defaultDirectory() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/downloads');

  Future<List<DownloadTask>> load() async {
    await _tail;
    final file = File('${(await _directory()).path}/tasks.json');
    final String text;
    try {
      text = await file.readAsString();
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode == 2 ||
          (Platform.isWindows && error.osError?.errorCode == 3)) return [];
      rethrow;
    }
    final decoded = jsonDecode(text);
    if (decoded is! List) throw const FormatException('下载存档不是任务列表。');
    final ids = <String>{};
    return [
      for (final raw in decoded) _decodeTask(raw, ids),
    ];
  }

  DownloadTask _decodeTask(Object? raw, Set<String> ids) {
    if (raw is! Map ||
        raw['id'] is! String ||
        raw['title'] is! String ||
        (raw['id'] as String).isEmpty ||
        !ids.add(raw['id'] as String)) {
      throw const FormatException('下载存档包含无效或重复任务。');
    }
    final kind = raw['kind'];
    final status = kind != 'audio' && kind != 'video'
        ? DownloadStatus.unknown
        : switch (raw['status']) {
            'running' || 'interrupted' => DownloadStatus.interrupted,
            'done' => DownloadStatus.done,
            'failed' => DownloadStatus.failed,
            'cancelled' => DownloadStatus.cancelled,
            _ => DownloadStatus.unknown,
          };
    final duration = raw['expectedDurationMs'] as int?;
    final updated = raw['updatedAtMs'] as int?;
    return DownloadTask(
      id: raw['id'] as String,
      title: raw['title'] as String,
      kind: kind == 'video' ? MediaKind.video : MediaKind.audio,
      status: status,
      received: raw['received'] as int? ?? 0,
      total: raw['total'] as int?,
      message:
          raw['status'] == 'running' ? '上次下载已中断' : raw['message'] as String?,
      mediaId: raw['mediaId'] as String?,
      resultMediaId: raw['resultMediaId'] as String?,
      sourceTitle: raw['sourceTitle'] as String?,
      sourceArtist: raw['sourceArtist'] as String?,
      expectedDuration:
          duration == null ? null : Duration(milliseconds: duration),
      upgradeQuality: raw['upgradeQuality'] == true,
      updatedAt:
          updated == null ? null : DateTime.fromMillisecondsSinceEpoch(updated),
    );
  }

  Future<void> save(Iterable<DownloadTask> tasks) {
    final snapshot = jsonEncode([
      for (final task in tasks)
        <String, Object?>{
          'id': task.id,
          'title': task.title,
          'kind': task.kind.name,
          'status': task.status.name,
          'received': task.received,
          'total': task.total,
          'message': task.message,
          'mediaId': task.mediaId,
          'resultMediaId': task.resultMediaId,
          'sourceTitle': task.sourceTitle,
          'sourceArtist': task.sourceArtist,
          'expectedDurationMs': task.expectedDuration?.inMilliseconds,
          if (task.upgradeQuality) 'upgradeQuality': true,
          'updatedAtMs': task.updatedAt.millisecondsSinceEpoch,
        },
    ]);
    final write = _tail.then((_) => _replace(snapshot));
    _tail = write.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return write;
  }

  Future<void> _replace(String snapshot) async {
    final root = await _directory();
    await root.create(recursive: true);
    final staging = await root.createTemp('.tasks-');
    final staged = File('${staging.path}/tasks.json');
    try {
      await staged.writeAsString(snapshot, flush: true);
      await staged.rename('${root.path}/tasks.json');
    } finally {
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        // A temporary directory left behind does not affect the active store.
      }
    }
  }
}
