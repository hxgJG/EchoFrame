/// 智能体循环：模型决策 → 执行只读工具 → 回填观察 → 再决策。
///
/// 循环只自动执行只读工具。有副作用的动作不在这里执行，而是原样交给界面
/// 的预览/确认流程；这样「模型能查什么」和「用户批准了什么」始终分开。
library;

import 'dart:async';
import 'dart:convert';

import '../core/ai/ai_client.dart';
import 'agent_ai.dart';
import 'agent_run.dart';
import 'agent_tools.dart';

/// 一次循环的结果。调用方按 [command] 或 [text] 组装面向用户的回复。
class AgentLoopOutcome {
  const AgentLoopOutcome({
    required this.stop,
    required this.record,
    this.command,
    this.text,
  });

  final AgentRunStop stop;
  final AgentRunRecord record;

  /// 模型给出的播放器动作或一次性动作。
  final AgentAiCommand? command;

  /// 模型直接答复或追问。
  final String? text;

  /// 模型不可用时调用方应退回规则解析。
  bool get shouldFallBack =>
      stop == AgentRunStop.modelUnavailable && record.toolCalls == 0;
}

class AgentLoop {
  AgentLoop({
    required this.client,
    required this.registry,
    this.budget = const AgentRunBudget(),
  });

  final AiClient client;
  final AgentToolRegistry registry;
  final AgentRunBudget budget;

  /// 推理型模型的首轮实测可到 35 秒，单次调用需要比普通 JSON 请求宽得多的窗口。
  static const _modelTimeout = Duration(seconds: 60);
  static const _toolTimeout = Duration(seconds: 8);

  Future<AgentLoopOutcome> run(String input,
      {bool Function()? cancelled}) async {
    final record = AgentRunLog.begin(input, budget: budget);
    final watch = Stopwatch()..start();
    final parser = AgentAiParser(client);
    final prompt = AgentAiParser.buildDecisionPrompt(
      registry.describe(readOnlyOnly: true),
    );
    final observations = <Map<String, Object?>>[];
    var step = 0;
    var toolCalls = 0;
    var repaired = false;
    var stop = AgentRunStop.budgetExhausted;

    while (step < budget.maxSteps) {
      if (cancelled?.call() == true) {
        stop = AgentRunStop.cancelled;
        break;
      }
      if (watch.elapsed > budget.maxDuration) {
        record.add(AgentRunEvent(
            step: step,
            kind: 'stop',
            detail: '超出时间预算',
            elapsed: watch.elapsed));
        stop = AgentRunStop.budgetExhausted;
        break;
      }
      final reply = await client.completeChat(
        systemPrompt: prompt,
        payload: <String, Object?>{
          'input': input,
          'step': step,
          'observations': _trimObservations(observations),
          'answer': '{"type":"tool"|"answer"|"action", ...}',
        },
        timeout: _modelTimeout,
      );
      if (cancelled?.call() == true) {
        stop = AgentRunStop.cancelled;
        break;
      }
      if (watch.elapsed > budget.maxDuration) break;
      if (!reply.ok) {
        record.add(AgentRunEvent(
          step: step,
          kind: 'error',
          detail: reply.failure?.name ?? 'unknown',
          elapsed: watch.elapsed,
        ));
        stop = switch (reply.failure) {
          AiFailureKind.network ||
          AiFailureKind.timeout =>
            AgentRunStop.modelUnavailable,
          AiFailureKind.http when (reply.statusCode ?? 0) >= 500 =>
            AgentRunStop.modelUnavailable,
          AiFailureKind.refused => AgentRunStop.refused,
          _ => AgentRunStop.invalidDecision,
        };
        if (repaired && stop == AgentRunStop.modelUnavailable) {
          stop = AgentRunStop.invalidDecision;
        }
        break;
      }
      final raw = reply.truncated ? null : _decodeObject(reply.text!);
      if (raw == null) {
        record.add(AgentRunEvent(
          step: step,
          kind: 'error',
          detail: reply.truncated ? '输出被截断' : '输出不是 JSON 对象',
          elapsed: watch.elapsed,
        ));
        if (!repaired) {
          repaired = true;
          observations.add(<String, Object?>{
            'repair': reply.truncated
                ? '上一轮输出被截断，请只输出一个更短的 JSON 对象。'
                : '上一轮输出不是合法 JSON，请只输出一个 JSON 对象。',
          });
          step++;
          continue;
        }
        stop = AgentRunStop.invalidDecision;
        break;
      }

      final decision = parser.parseDecision(raw);
      record.add(AgentRunEvent(
        step: step,
        kind: 'decision',
        tool: decision is AgentDecisionTool ? decision.name : null,
        detail: _describe(decision),
        elapsed: watch.elapsed,
      ));

      if (decision is AgentDecisionTool) {
        final name = decision.name;
        final spec = registry.specFor(name);
        if (spec == null) {
          repaired = true;
          observations.add(<String, Object?>{
            'tool': name,
            'ok': false,
            'error': '未知工具「$name」，请只使用清单里的工具。',
          });
          record.add(AgentRunEvent(
              step: step, kind: 'denied', tool: name, detail: '未注册'));
          step++;
          continue;
        }
        if (toolCalls >= budget.maxToolCalls) {
          record.add(AgentRunEvent(
              step: step, kind: 'denied', tool: name, detail: '超出工具次数预算'));
          stop = AgentRunStop.budgetExhausted;
          break;
        }
        final check = registry.validate(name, decision.args);
        if (!check.ok) {
          repaired = true;
          observations.add(<String, Object?>{
            'tool': name,
            'ok': false,
            'error': check.errors.join(' '),
          });
          record.add(AgentRunEvent(
              step: step,
              kind: 'denied',
              tool: name,
              detail: check.errors.join(' ')));
          step++;
          continue;
        }
        if (!spec.risk.isReadOnly) {
          if (repaired) {
            stop = AgentRunStop.invalidDecision;
            break;
          }
          record.add(AgentRunEvent(
              step: step, kind: 'stop', tool: name, detail: '需要界面确认'));
          stop = AgentRunStop.needsConfirmation;
          AgentRunLog.finish(record, stop);
          return AgentLoopOutcome(
            stop: stop,
            record: record,
            command: AgentAiCommand.side(AgentToolCall(name, args: check.args)),
          );
        }
        toolCalls++;
        final result = await _execute(spec, check.args);
        record.add(AgentRunEvent(
          step: step,
          kind: 'tool',
          tool: name,
          detail: result.ok ? 'ok' : '${result.code}: ${result.error}',
          elapsed: watch.elapsed,
        ));
        record.toolCalls = toolCalls;
        observations
            .add(<String, Object?>{'tool': name, 'result': result.toJson()});
        step++;
        continue;
      }

      if (decision is AgentDecisionAnswer) {
        stop = AgentRunStop.answered;
        AgentRunLog.finish(record, stop);
        return AgentLoopOutcome(
            stop: stop, record: record, text: decision.text);
      }
      if (decision is AgentDecisionCommand) {
        if (repaired) {
          stop = AgentRunStop.invalidDecision;
          break;
        }
        stop = AgentRunStop.completed;
        AgentRunLog.finish(record, stop);
        return AgentLoopOutcome(
            stop: stop, record: record, command: decision.command);
      }

      // 无法识别的决策：允许模型修正一次。
      final hint = decision.repairHint ?? '无法识别的决策。';
      record.add(AgentRunEvent(
          step: step, kind: 'error', detail: hint, elapsed: watch.elapsed));
      if (repaired) {
        stop = AgentRunStop.invalidDecision;
        break;
      }
      repaired = true;
      observations.add(<String, Object?>{'repair': hint});
      step++;
    }

    record.toolCalls = toolCalls;
    AgentRunLog.finish(record, stop);
    return AgentLoopOutcome(stop: stop, record: record);
  }

  Future<AgentToolResult> _execute(
      AgentToolSpec spec, Map<String, Object?> args) async {
    try {
      return await spec.execute(args).timeout(_toolTimeout);
    } on TimeoutException {
      return const AgentToolResult.fail('工具执行超时。', code: 'timeout');
    } on Object {
      // 不把异常细节和堆栈交给模型，避免内部实现泄漏到回答里。
      return const AgentToolResult.fail('工具执行失败。', code: 'internal');
    }
  }

  /// 观察总长超过预算时丢掉最早的记录，保留最近的工具结果。
  List<Map<String, Object?>> _trimObservations(
      List<Map<String, Object?>> observations) {
    if (observations.isEmpty) return const <Map<String, Object?>>[];
    final kept = <Map<String, Object?>>[];
    var size = 0;
    for (final item in observations.reversed) {
      final encoded = jsonEncode(item);
      if (kept.isNotEmpty &&
          size + encoded.length > budget.maxObservationChars) {
        break;
      }
      final clipped = encoded.length > budget.maxObservationChars
          ? <String, Object?>{'truncated': true}
          : item;
      kept.insert(0, clipped);
      size += encoded.length;
    }
    return kept;
  }

  static Map<String, Object?>? _decodeObject(String text) {
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      final decoded = jsonDecode(text.substring(start, end + 1));
      return decoded is Map ? decoded.cast<String, Object?>() : null;
    } on FormatException {
      return null;
    }
  }

  static String _describe(AgentDecision decision) => switch (decision) {
        AgentDecisionTool(:final name) => 'tool:$name',
        AgentDecisionAnswer(:final text) => 'answer:${_head(text)}',
        AgentDecisionCommand(:final command) =>
          'command:${command.intent?.action.name ?? 'side'}',
        AgentDecisionInvalid(:final reason) => 'invalid:$reason',
      };

  static String _head(String text) =>
      text.length <= 40 ? text : '${text.substring(0, 40)}…';
}
