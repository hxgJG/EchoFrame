import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/models/download_task.dart';
import '../../core/models/media_item.dart';

/// 下载中心：查看进行中/已完成/已中断的下载，支持继续、取消与清理。
class DownloadsPage extends StatelessWidget {
  const DownloadsPage({required this.state, super.key});

  final LumioAppState state;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation:
          Listenable.merge([state.downloadChanges, state.downloadProgress]),
      builder: (context, _) {
        final tasks = state.downloadTasks;
        return Scaffold(
          appBar: AppBar(
            title: const Text('下载管理'),
            actions: <Widget>[
              if (tasks.any((task) => task.status == DownloadStatus.done))
                TextButton(
                  onPressed: state.canClearFinishedDownloads
                      ? () async {
                          final result = await state.clearFinishedDownloads();
                          if (context.mounted)
                            ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(result.message)));
                        }
                      : null,
                  child: const Text('清理已完成'),
                ),
            ],
          ),
          body: Column(children: [
            if (state.downloadArchiveWarning case final warning?)
              MaterialBanner(content: Text(warning), actions: [
                TextButton(
                    onPressed: state.retryDownloadArchive,
                    child: const Text('重试存档')),
              ]),
            Expanded(
                child: tasks.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(Icons.cloud_download_outlined,
                                size: 48,
                                color: Theme.of(context).colorScheme.outline),
                            const SizedBox(height: 12),
                            const Text('还没有下载任务'),
                            const SizedBox(height: 4),
                            Text(
                              '对忆光说「下载 晴天 周杰伦」或「下载这首的 MV」就会出现在这里',
                              style: Theme.of(context).textTheme.bodySmall,
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        itemCount: tasks.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, index) =>
                            _TaskTile(state: state, task: tasks[index]),
                      )),
          ]),
        );
      },
    );
  }
}

class _TaskTile extends StatelessWidget {
  const _TaskTile({required this.state, required this.task});

  final LumioAppState state;
  final DownloadTask task;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final running = task.status == DownloadStatus.running;
    final done = task.status == DownloadStatus.done;
    final icon = task.kind == MediaKind.video
        ? Icons.movie_outlined
        : Icons.music_note_outlined;
    return ListTile(
      leading: Icon(icon, color: theme.colorScheme.primary),
      title: Text(task.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SizedBox(height: 4),
          Text(
            _statusText(),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
          if (running) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: task.progress),
            ),
          ],
        ],
      ),
      isThreeLine: running,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (state.canCancelDownload(task))
            TextButton(
              onPressed: () async {
                final result = state.cancelDownloadTask(task.id);
                if (!context.mounted) return;
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(result.message)));
              },
              child: const Text('取消'),
            ),
          if (state.canRetryDownload(task))
            TextButton(
              onPressed: () async {
                final result = await state.retryDownloadTask(task.id);
                if (!context.mounted) return;
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(result.message)));
              },
              child:
                  Text(task.status == DownloadStatus.interrupted ? '继续' : '重试'),
            ),
          if (done) const Icon(Icons.check_circle_outline),
          if (done && task.resultMediaId != null)
            IconButton(
              tooltip: '播放',
              onPressed: () {
                final item = state.mediaForId(task.resultMediaId!);
                if (item != null) state.play(item);
              },
              icon: const Icon(Icons.play_arrow_rounded),
            ),
        ],
      ),
    );
  }

  String _statusText() {
    switch (task.status) {
      case DownloadStatus.running:
        return '${task.message ?? '下载中'} · ${task.sizeLabel}';
      case DownloadStatus.done:
        return task.message ?? '已完成';
      case DownloadStatus.interrupted:
        return task.message?.isNotEmpty == true ? task.message! : '上次没有下完';
      case DownloadStatus.cancelled:
        return '已取消 · ${task.sizeLabel}';
      case DownloadStatus.failed:
        return task.message ?? '下载失败';
      case DownloadStatus.unknown:
        return '无法识别的旧任务，请重新搜索来源';
    }
  }
}
