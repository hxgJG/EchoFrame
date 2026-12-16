import 'package:flutter_test/flutter_test.dart';
import 'package:lumio/agent/agent_ai.dart';
import 'package:lumio/agent/agent_loop.dart';
import 'package:lumio/agent/agent_query.dart';
import 'package:lumio/agent/agent_run.dart';
import 'package:lumio/agent/agent_tools.dart';
import 'package:lumio/core/ai/ai_client.dart';

/// 按顺序返回预设结果的模型客户端，用来固定循环的确定性分支。
class FakeAiClient extends AiClient {
  FakeAiClient(this.replies)
      : super(config: const AiConfig(enabled: true, model: 'test-model'));

  final List<AiReply> replies;
  int calls = 0;

  @override
  Future<AiReply> completeChat({
    required String systemPrompt,
    required Map<String, Object?> payload,
    int maxTokens = 500,
    bool jsonObject = true,
    Duration? timeout,
  }) async {
    final index = calls++;
    if (index >= replies.length) {
      return const AiReply.content('{"type":"answer","text":"兜底回答"}');
    }
    return replies[index];
  }
}

AgentToolSpec tool(
  String name, {
  AgentToolRisk risk = AgentToolRisk.readOnly,
  List<AgentParam> params = const <AgentParam>[],
  List<Map<String, Object?>>? observed,
}) =>
    AgentToolSpec(
      name: name,
      description: '测试工具',
      risk: risk,
      params: params,
      execute: (args) async {
        observed?.add(args);
        return const AgentToolResult.ok({'hits': 1});
      },
    );

void main() {
  setUp(AgentRunLog.clear);

  test('只读工具执行一次后回答', () async {
    final observed = <Map<String, Object?>>[];
    final registry = AgentToolRegistry()
      ..register(tool(
        'search_library',
        observed: observed,
        params: const [AgentParam(name: 'keyword')],
      ));
    final client = FakeAiClient([
      const AiReply.content(
          '{"type":"tool","tool":"search_library","args":{"keyword":"周杰伦"}}'),
      const AiReply.content('{"type":"answer","text":"找到 1 首"}'),
    ]);

    final outcome =
        await AgentLoop(client: client, registry: registry).run('找周杰伦');

    expect(outcome.stop, AgentRunStop.answered);
    expect(outcome.text, '找到 1 首');
    expect(client.calls, 2);
    expect(observed.single['keyword'], '周杰伦');
  });

  test('模型直接给出动作时不再调用工具', () async {
    final registry = AgentToolRegistry()..register(tool('search_library'));
    final client = FakeAiClient([
      const AiReply.content('{"type":"action","action":"play","title":"晴天"}'),
    ]);

    final outcome =
        await AgentLoop(client: client, registry: registry).run('播放晴天');

    expect(outcome.stop, AgentRunStop.completed);
    expect(outcome.command?.intent?.action, AgentAction.play);
    expect(client.calls, 1);
  });

  test('未注册工具的错误回填给模型，不执行任何业务函数', () async {
    final observed = <Map<String, Object?>>[];
    final registry = AgentToolRegistry()
      ..register(tool('search_library', observed: observed));
    final client = FakeAiClient([
      const AiReply.content('{"type":"tool","tool":"delete_all","args":{}}'),
      const AiReply.content('{"type":"answer","text":"换个说法试试"}'),
    ]);

    final outcome =
        await AgentLoop(client: client, registry: registry).run('清空媒体库');

    expect(outcome.stop, AgentRunStop.answered);
    expect(outcome.text, '换个说法试试');
    expect(observed, isEmpty);
    expect(
      outcome.record.events.where((event) => event.kind == 'denied'),
      isNotEmpty,
    );
  });

  test('有副作用的工具交给界面确认，循环内不执行', () async {
    var executed = false;
    final registry = AgentToolRegistry()
      ..register(AgentToolSpec(
        name: 'download_mv',
        description: '下载 MV',
        risk: AgentToolRisk.sideEffect,
        execute: (args) async {
          executed = true;
          return const AgentToolResult.ok({});
        },
      ));
    final client = FakeAiClient([
      const AiReply.content('{"type":"tool","tool":"download_mv","args":{}}'),
    ]);

    final outcome =
        await AgentLoop(client: client, registry: registry).run('下载 MV');

    expect(outcome.stop, AgentRunStop.needsConfirmation);
    expect(executed, isFalse);
    expect((outcome.command?.side as AgentToolCall).tool, 'download_mv');
  });

  test('模型不可用时交给规则兜底', () async {
    final registry = AgentToolRegistry();
    final client = FakeAiClient([
      const AiReply.error(AiFailureKind.timeout, '模型响应超时。'),
    ]);

    final outcome =
        await AgentLoop(client: client, registry: registry).run('随便');

    expect(outcome.shouldFallBack, isTrue);
    expect(outcome.record.stop, AgentRunStop.modelUnavailable);
  });

  test('参数不合法时先退回给模型修正', () async {
    final observed = <Map<String, Object?>>[];
    final registry = AgentToolRegistry()
      ..register(tool(
        'search_library',
        observed: observed,
        params: const [AgentParam(name: 'keyword', required: true)],
      ));
    final client = FakeAiClient([
      const AiReply.content(
          '{"type":"tool","tool":"search_library","args":{}}'),
      const AiReply.content(
          '{"type":"tool","tool":"search_library","args":{"keyword":"晴天"}}'),
      const AiReply.content('{"type":"answer","text":"找到 1 首"}'),
    ]);

    final outcome =
        await AgentLoop(client: client, registry: registry).run('找歌');

    expect(outcome.stop, AgentRunStop.answered);
    expect(observed.single['keyword'], '晴天');
  });

  test('输出不是 JSON 时允许修正一次', () async {
    final registry = AgentToolRegistry();
    final client = FakeAiClient([
      const AiReply.content('{"type":"tool"'),
      const AiReply.content('{"type":"answer","text":"好的"}'),
    ]);

    final outcome =
        await AgentLoop(client: client, registry: registry).run('嗯');

    expect(outcome.stop, AgentRunStop.answered);
    expect(outcome.text, '好的');
    expect(client.calls, 2);
  });

  test('超过步数预算就停止，不继续请求模型', () async {
    final registry = AgentToolRegistry()
      ..register(tool(
        'search_library',
        observed: [],
        params: const [AgentParam(name: 'keyword')],
      ));
    final client = FakeAiClient([
      const AiReply.content(
          '{"type":"tool","tool":"search_library","args":{"keyword":"a"}}'),
      const AiReply.content(
          '{"type":"tool","tool":"search_library","args":{"keyword":"b"}}'),
      const AiReply.content(
          '{"type":"tool","tool":"search_library","args":{"keyword":"c"}}'),
    ]);

    final outcome = await AgentLoop(
      client: client,
      registry: registry,
      budget: const AgentRunBudget(maxSteps: 2),
    ).run('一直查');

    expect(outcome.stop, AgentRunStop.budgetExhausted);
    expect(client.calls, 2);
    expect(outcome.record.toolCalls, 2);
  });

  test('回答被截断且无法解析时不再重试', () async {
    final registry = AgentToolRegistry();
    final client = FakeAiClient([
      const AiReply.content('半截内容', finishReason: 'length'),
      const AiReply.content('还是半截', finishReason: 'length'),
    ]);

    final outcome =
        await AgentLoop(client: client, registry: registry).run('讲个故事');

    expect(outcome.shouldFallBack, isTrue);
    expect(client.calls, 2);
  });
}
