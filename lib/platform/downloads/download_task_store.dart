import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../core/models/download_task.dart';
import '../../core/models/media_item.dart';

/// 把下载中心的任务落到 `downloads/tasks.json`，重启后还能看到未完成的任务。
///
/// 只保存恢复需要的信息：标题、来源、状态、已下载字节与结果媒体 id。
/// `.part` 文件本身按 url/key 命名，任务里只存 key，重启后重新下载即可续上。
class DownloadTaskStore {
  const DownloadTaskStore();

  Future<File> _file() async {
    final root = await getApplicationSupportDirectory();
    final dir = Directory('${root.path}/downloads');
    await dir.create(recursive: true);
    return File('${dir.path}/tasks.json');
  }

  Future<List<DownloadTask>> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return const <DownloadTask>[];
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return const <DownloadTask>[];
      final tasks = <DownloadTask>[];
      for (final raw in decoded) {
        if (raw is! Map) continue;
        final id = '${raw['id'] ?? ''}'.trim();
        final title = '${raw['title'] ?? ''}'.trim();
        if (id.isEmpty || title.isEmpty) continue;
        final kind = '${raw['kind'] ?? 'audio'}' == 'video'
            ? MediaKind.video
            : MediaKind.audio;
        final status = switch ('${raw['status'] ?? ''}') {
          'done' => DownloadStatus.done,
          'failed' => DownloadStatus.failed,
          _ => DownloadStatus.interrupted,
        };
        tasks.add(DownloadTask(
          id: id,
          title: title,
          kind: kind,
          status: status,
          received: (raw['received'] as num?)?.toInt() ?? 0,
          total: (raw['total'] as num?)?.toInt(),
          message: raw['message'] as String?,
          mediaId: raw['mediaId'] as String?,
          resultMediaId: raw['resultMediaId'] as String?,
          sourceTitle: raw['sourceTitle'] as String?,
          sourceArtist: raw['sourceArtist'] as String?,
        ));
      }
      return tasks;
    } on Object {
      return const <DownloadTask>[];
    }
  }

  Future<void> save(List<DownloadTask> tasks) async {
    try {
      final file = await _file();
      // 已完成且没有结果的任务没有恢复价值，避免文件无限增长。
      final keep = tasks
          .where((task) =>
              task.status != DownloadStatus.done || task.resultMediaId != null)
          .take(30)
          .toList(growable: false);
      await file.writeAsString(jsonEncode(<Map<String, Object?>>[
        for (final task in keep)
          <String, Object?>{
            'id': task.id,
            'title': task.title,
            'kind': task.kind.name,
            'status': task.status.name,
            'received': task.received,
            if (task.total != null) 'total': task.total,
            if (task.message != null) 'message': task.message,
            if (task.mediaId != null) 'mediaId': task.mediaId,
            if (task.resultMediaId != null) 'resultMediaId': task.resultMediaId,
            if (task.sourceTitle != null) 'sourceTitle': task.sourceTitle,
            if (task.sourceArtist != null) 'sourceArtist': task.sourceArtist,
          },
      ]));
    } on Object {
      // 存档失败不影响下载本身。
    }
  }
}
