import 'dart:io';

/// 清理发布时留下的临时 git worktree，只保留当前检出。
///
/// 约定：`EchoFrame-release-*` 这类目录是发布构建用的临时 worktree，发布完成后不再保留。
/// 其他 worktree 会被跳过，避免误删正在开发的分支。
Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln('用法：dart run tool/clean_worktrees.dart [--dry-run]');
    return;
  }
  final dryRun = args.contains('--dry-run');
  final removed = await removeReleaseWorktrees(
    dryRun: dryRun,
    log: (message) => stdout.writeln(message),
    onError: (message) => stderr.writeln(message),
  );
  if (removed == 0) {
    stdout.writeln('当前仓库只有一份检出，无需清理。');
  } else if (!dryRun) {
    stdout.writeln('已清理 $removed 份发布 worktree。');
  }
}

/// 移除多余的发布 worktree，返回实际移除数量。
Future<int> removeReleaseWorktrees({
  bool dryRun = false,
  void Function(String message)? log,
  void Function(String message)? onError,
}) async {
  final current = (await _git(['rev-parse', '--show-toplevel'])).trim();
  final entries = <String>[];
  for (final line
      in (await _git(['worktree', 'list', '--porcelain'])).split('\n')) {
    if (line.startsWith('worktree ')) {
      entries.add(line.substring('worktree '.length).trim());
    }
  }
  var removed = 0;
  for (final path in entries.where((path) => path != current)) {
    final name = path.split(Platform.pathSeparator).last;
    if (!RegExp(r'^EchoFrame-release-|^release-').hasMatch(name)) {
      log?.call('跳过非发布 worktree：$path');
      continue;
    }
    log?.call('${dryRun ? '将移除' : '移除'} $path');
    if (dryRun) continue;
    final result =
        await Process.run('git', ['worktree', 'remove', '--force', path]);
    if (result.exitCode == 0) {
      removed++;
    } else {
      onError?.call('移除失败：$path\n${result.stderr}');
    }
  }
  if (!dryRun) await _git(['worktree', 'prune']);
  return removed;
}

Future<String> _git(List<String> arguments) async {
  final result = await Process.run('git', arguments);
  if (result.exitCode != 0) {
    throw StateError('git ${arguments.join(' ')} 失败：${result.stderr}');
  }
  return result.stdout.toString();
}
