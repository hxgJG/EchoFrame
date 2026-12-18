import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/models/download_task.dart';
import '../../core/models/media_item.dart';

/// 下载中心：查看进行中/已完成/失败的下载，支持重试与清理。
class DownloadsPage extends StatelessWidget {
  const DownloadsPage({required this.state, super.key});

  final LumioAppState state;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final tasks = state.downloadTasks;
        return Scaffold(
          appBar: AppBar(
            title: const Text('下载管理'),
            actions: <Widget>[
              if (tasks.any((task) => task.status == DownloadStatus.done))
                TextButton(
                  onPressed: state.clearFinishedDownloads,
                  child: const Text('清理已完成'),
                ),
            ],
          ),
          body: tasks.isEmpty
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
                ),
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
    final failed = task.status == DownloadStatus.failed;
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
            running
                ? '${task.message ?? '下载中'} · ${task.sizeLabel}'
                : failed
                    ? (task.message ?? '下载失败')
                    : (task.message ?? '已完成'),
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
      trailing: failed
          ? TextButton(
              onPressed: () async {
                final message = await state.retryDownload(task.id);
                if (!context.mounted) return;
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(message)));
              },
              child: const Text('重试'),
            )
          : task.status == DownloadStatus.done
              ? const Icon(Icons.check_circle_outline)
              : null,
    );
  }
}
