import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 一条聊天记录。只存文本，不存附件内容。
class AssistantMessageRecord {
  const AssistantMessageRecord({
    required this.text,
    required this.fromUser,
    required this.at,
  });

  final String text;
  final bool fromUser;
  final DateTime at;

  Map<String, Object?> toJson() => {
        't': text,
        'u': fromUser,
        'a': at.millisecondsSinceEpoch,
      };

  static AssistantMessageRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final text = raw['t'];
    if (text is! String || text.isEmpty) return null;
    return AssistantMessageRecord(
      text: text,
      fromUser: raw['u'] == true,
      at: DateTime.fromMillisecondsSinceEpoch(
          raw['a'] is int ? raw['a'] as int : 0),
    );
  }
}

/// 只保留一个会话：当前会话写 `session.json`，重启时归档到 `previous.json`。
///
/// 轮数和体积都有上限，超出后从最旧的开始丢。
class AssistantHistoryStore {
  const AssistantHistoryStore();

  /// 最多保留的对话轮数（一问一答算一轮）。
  static const int maxRounds = 20;

  /// 单会话文本上限，按 UTF-8 字节计。
  static const int maxBytes = 64 * 1024;

  static const int _maxMessages = maxRounds * 2;

  Future<Directory?> _directory() async {
    try {
      final root = await getApplicationSupportDirectory();
      final directory = Directory('${root.path}/assistant');
      await directory.create(recursive: true);
      return directory;
    } on Object {
      return null;
    }
  }

  Future<List<AssistantMessageRecord>> loadCurrent() => _read('session.json');

  Future<List<AssistantMessageRecord>> loadPrevious() => _read('previous.json');

  /// 启动时把上次的会话归档，当前会话从空开始。
  Future<void> archiveCurrent() async {
    final directory = await _directory();
    if (directory == null) return;
    final current = File('${directory.path}/session.json');
    if (!await current.exists()) return;
    try {
      await current.rename('${directory.path}/previous.json');
    } on FileSystemException {
      // 归档失败时保留当前文件，下次启动再试。
    }
  }

  Future<void> saveCurrent(List<AssistantMessageRecord> messages) async {
    final directory = await _directory();
    if (directory == null) return;
    final kept = trim(messages);
    try {
      await File('${directory.path}/session.json').writeAsString(
        jsonEncode(
            {'version': 1, 'messages': kept.map((e) => e.toJson()).toList()}),
        flush: true,
      );
    } on FileSystemException {
      // 写不进磁盘时只影响历史，不影响对话。
    }
  }

  /// 先按条数截断，再按字节数从旧到新丢弃。
  static List<AssistantMessageRecord> trim(
      List<AssistantMessageRecord> messages) {
    var list = messages.length > _maxMessages
        ? messages.sublist(messages.length - _maxMessages)
        : List<AssistantMessageRecord>.of(messages);
    var bytes = list.fold<int>(
        0, (sum, message) => sum + utf8.encode(message.text).length);
    var start = 0;
    while (bytes > maxBytes && start < list.length - 1) {
      bytes -= utf8.encode(list[start].text).length;
      start++;
    }
    if (start > 0) list = list.sublist(start);
    return list;
  }

  Future<List<AssistantMessageRecord>> _read(String name) async {
    final directory = await _directory();
    if (directory == null) return const [];
    final file = File('${directory.path}/$name');
    if (!await file.exists()) return const [];
    try {
      final value = jsonDecode(await file.readAsString());
      if (value is! Map) return const [];
      final raw = value['messages'];
      if (raw is! List) return const [];
      return [
        for (final item in raw)
          if (AssistantMessageRecord.fromJson(item) case final record?) record,
      ];
    } on Exception {
      return const [];
    }
  }
}
