/// 榜单快照的本地存储：每天一个 JSON，保留最近若干天。
library;

import 'dart:convert';
import 'dart:io';

import 'chart_models.dart';

class ChartStore {
  ChartStore({required Future<Directory?> Function() directoryProvider})
      : _directoryProvider = directoryProvider;

  static const defaultRetainDays = 30;

  final Future<Directory?> Function() _directoryProvider;

  static String dateKey(DateTime time) {
    final month = time.month.toString().padLeft(2, '0');
    final day = time.day.toString().padLeft(2, '0');
    return '${time.year}-$month-$day';
  }

  Future<ChartSnapshot?> load(String date) async {
    final file = await _file(date);
    if (file == null) return null;
    try {
      if (!await file.exists()) return null;
      final raw = await file.readAsString();
      return ChartSnapshot.fromJson(jsonDecode(raw));
    } on OSError {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// 最近一天的快照；没有文件时返回 null。
  Future<ChartSnapshot?> loadLatest() async {
    final dates = await storedDates();
    if (dates.isEmpty) return null;
    return load(dates.first);
  }

  /// 已有的日期，倒序（最新在前）。
  Future<List<String>> storedDates() async {
    final directory = await _directoryProvider();
    if (directory == null) return const <String>[];
    final pattern = RegExp(r'^(\d{4}-\d{2}-\d{2})\.json$');
    try {
      final names =
          await directory.list().map((entity) => entity.path).toList();
      final dates = names
          .map((path) => path.split(Platform.pathSeparator).last)
          .map((name) => pattern.firstMatch(name)?.group(1))
          .whereType<String>()
          .toList(growable: false);
      dates.sort((a, b) => b.compareTo(a));
      return dates;
    } on OSError {
      return const <String>[];
    }
  }

  Future<bool> save(ChartSnapshot snapshot) async {
    final file = await _file(snapshot.date);
    if (file == null) return false;
    final temporary = File('${file.path}.tmp');
    try {
      await temporary.writeAsString(jsonEncode(snapshot.toJson()), flush: true);
      await temporary.rename(file.path);
      return true;
    } on OSError {
      try {
        await temporary.delete();
      } on OSError {
        // 清理失败时忽略，下一次写入会覆盖。
      }
      return false;
    }
  }

  /// 只保留最近 [keep] 天的快照。
  Future<void> prune({int keep = defaultRetainDays}) async {
    final dates = await storedDates();
    if (dates.length <= keep) return;
    final directory = await _directoryProvider();
    if (directory == null) return;
    for (final date in dates.skip(keep)) {
      try {
        await File('${directory.path}/$date.json').delete();
      } on OSError {
        // 单个文件删除失败不影响其他快照。
      }
    }
  }

  /// 上一次快照中的名次，用于计算新上榜和升降。
  Future<Map<String, int>> previousRanks() async {
    final latest = await loadLatest();
    if (latest == null) return const <String, int>{};
    return <String, int>{
      for (final (index, entry) in latest.entries.indexed) entry.key: index + 1,
    };
  }

  Future<File?> _file(String date) async {
    final directory = await _directoryProvider();
    if (directory == null) return null;
    return File('${directory.path}/$date.json');
  }
}
