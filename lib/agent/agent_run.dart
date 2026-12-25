/// 智能体一次运行的预算、时间线与日志。
///
/// 一次运行（run）从接收用户目标开始，到给出答复、等待确认或中止结束。
/// 每一步都记录到 [AgentRunRecord]，界面可以在调试时回看发生了什么；
/// [AgentRunBudget] 决定最多走几步、调几次工具、花多长时间。
library;

import 'package:flutter/foundation.dart';

/// 单次运行的硬上限。超限必须停止，不能继续请求模型或执行工具。
class AgentRunBudget {
  const AgentRunBudget({
    this.maxSteps = 3,
    this.maxToolCalls = 4,
    this.maxDuration = const Duration(seconds: 180),
    this.maxObservationChars = 1200,
  });

  /// 最多几轮「模型决策 → 执行”。
  final int maxSteps;

  /// 整轮运行最多执行几次工具。
  final int maxToolCalls;

  /// 整轮运行的最长耗时。
  final Duration maxDuration;

  /// 回填给模型的单条观察最大字符数，避免长列表挤占预算。
  final int maxObservationChars;
}

/// 运行结束的原因。只有 [completed] 和 [answered] 属于正常终态。
enum AgentRunStop {
  /// 模型给出了可直接执行的意图或一次性动作。
  completed,

  /// 模型直接回答了问题，或反问用户。
  answered,

  /// 遇到有副作用的动作，转交界面确认。
  needsConfirmation,

  /// 用完了步数、工具次数或时间。
  budgetExhausted,

  /// 仅服务不可用，且尚无执行时，才允许退回规则解析。
  modelUnavailable,

  invalidDecision,
  refused,

  /// 运行被取消。
  cancelled,
}

class AgentRunEvent {
  const AgentRunEvent({
    required this.step,
    required this.kind,
    this.tool,
    this.detail = '',
    this.elapsed = Duration.zero,
  });

  /// 第几轮，从 0 开始。
  final int step;

  /// 事件类型：decision、tool、denied、error、stop。
  final String kind;
  final String? tool;
  final String detail;
  final Duration elapsed;

  Map<String, Object?> toJson() => <String, Object?>{
        'step': step,
        'kind': kind,
        if (tool != null) 'tool': tool,
        if (detail.isNotEmpty) 'detail': detail,
        'ms': elapsed.inMilliseconds,
      };
}

/// 一次运行的完整记录。
class AgentRunRecord {
  AgentRunRecord({
    required this.input,
    required this.startedAt,
    this.budget = const AgentRunBudget(),
  });

  final String input;
  final DateTime startedAt;
  final AgentRunBudget budget;
  final List<AgentRunEvent> events = <AgentRunEvent>[];
  AgentRunStop? stop;
  int toolCalls = 0;

  Duration get elapsed => DateTime.now().difference(startedAt);

  void add(AgentRunEvent event) => events.add(event);

  String get runId => '${startedAt.millisecondsSinceEpoch}';

  /// 一行摘要，用于调试日志。
  String get summary {
    final tools = events
        .where((event) => event.kind == 'tool')
        .map((event) => event.tool ?? '?')
        .join('→');
    return 'run=${runId.substring(runId.length - 6)} '
        'steps=${events.where((e) => e.kind == 'decision').length} '
        'tools=${toolCalls}${tools.isEmpty ? '' : '($tools)'} '
        'stop=${stop?.name ?? 'running'} ${elapsed.inMilliseconds}ms';
  }
}

/// 保留最近若干次运行，供设置页或问题排查使用。
///
/// 只存摘要与事件，不存完整提示词和用户原文以外的内容；默认上限 30 条，
/// 避免长时间使用后占用内存。
class AgentRunLog {
  AgentRunLog._();

  static const _capacity = 30;
  static final List<AgentRunRecord> _records = <AgentRunRecord>[];

  static List<AgentRunRecord> get records => List.unmodifiable(_records);

  static AgentRunRecord begin(String input,
      {AgentRunBudget budget = const AgentRunBudget()}) {
    final record = AgentRunRecord(
      input: input,
      startedAt: DateTime.now(),
      budget: budget,
    );
    _records.add(record);
    if (_records.length > _capacity) _records.removeAt(0);
    return record;
  }

  static void finish(AgentRunRecord record, AgentRunStop stop) {
    record.stop = stop;
    if (kDebugMode) {
      debugPrint('[agent] ${record.summary}');
      for (final event in record.events) {
        debugPrint('[agent]   ${event.toJson()}');
      }
    }
  }

  /// 最近一次运行，便于调试与测试断言。
  static AgentRunRecord? get latest => _records.isEmpty ? null : _records.last;

  static void clear() => _records.clear();
}
