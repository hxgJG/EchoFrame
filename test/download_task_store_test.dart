import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumio/core/models/download_task.dart';
import 'package:lumio/core/models/media_item.dart';
import 'package:lumio/platform/downloads/download_task_store.dart';

void main() {
  late Directory root;
  late DownloadTaskStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lumio-download-store-');
    store = DownloadTaskStore(directory: () async => root);
  });
  tearDown(() async => root.delete(recursive: true));

  DownloadTask task(String id, DownloadStatus status) => DownloadTask(
        id: id,
        title: id,
        kind: MediaKind.audio,
        status: status,
      );

  test('立即捕获快照；重启只把运行中改为中断；清除后不复现', () async {
    final running = task('running', DownloadStatus.running);
    final cancelled = task('cancelled', DownloadStatus.cancelled);
    final saved =
        store.save([running, cancelled, task('done', DownloadStatus.done)]);
    running.status = DownloadStatus.done;
    await saved;
    final restored = await store.load();
    expect(restored.map((task) => task.status), [
      DownloadStatus.interrupted,
      DownloadStatus.cancelled,
      DownloadStatus.done,
    ]);
    await store
        .save(restored.where((task) => task.status != DownloadStatus.done));
    final restarted = DownloadTaskStore(directory: () async => root);
    expect((await restarted.load()).map((task) => task.id),
        ['running', 'cancelled']);
  });

  test('格式错误不是空存档；写失败不会卡住下一次保存', () async {
    final file = File('${root.path}/tasks.json');
    await file.writeAsString('{');
    await expectLater(store.load(), throwsFormatException);
    expect(await file.readAsString(), '{');

    var available = false;
    final retryable = DownloadTaskStore(directory: () async {
      if (!available) throw const FileSystemException('test failure');
      return root;
    });
    await expectLater(retryable.save([]), throwsA(isA<FileSystemException>()));
    expect(await file.readAsString(), '{');
    available = true;
    await retryable.save([task('future', DownloadStatus.unknown)]);
    expect((await retryable.load()).single.status, DownloadStatus.unknown);
  });
}
