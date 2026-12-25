import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumio/agent/agent_ai.dart';
import 'package:lumio/agent/agent_loop.dart';
import 'package:lumio/agent/agent_query.dart';
import 'package:lumio/agent/agent_run.dart';
import 'package:lumio/agent/agent_session.dart';
import 'package:lumio/agent/agent_tools.dart';
import 'package:lumio/app/app_state.dart';
import 'package:lumio/core/ai/ai_client.dart';
import 'package:lumio/core/models/download_task.dart';
import 'package:lumio/core/models/media_item.dart';
import 'package:lumio/platform/downloads/download_task_store.dart';

Future<({LumioAppState state, int Function() timerCalls})> timerState() async {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  var calls = 0;
  for (final name in [
    'playback',
    'desktop_lyrics',
    'media_library',
    'app_storage',
    'audio_spectrum'
  ]) {
    binding.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannel('lumio/$name'), (call) async {
      if (name == 'playback' && call.method == 'setVolumeScale') calls++;
      return null;
    });
  }
  final state = LumioAppState();
  addTearDown(state.dispose);
  await state.startupReady;
  state.setSleepTimerBySongs(3);
  calls = 0;
  return (state: state, timerCalls: () => calls);
}

/// 按顺序返回预设结果的模型客户端，用来固定循环的确定性分支。
class FakeAiClient extends AiClient {
  FakeAiClient(this.replies)
      : super(config: const AiConfig(enabled: true, model: 'test-model'));

  final List<AiReply> replies;
  int calls = 0;
  final List<Map<String, Object?>> requests = [];

  @override
  Future<AiReply> completeChat({
    required String systemPrompt,
    required Map<String, Object?> payload,
    int maxTokens = 500,
    bool jsonObject = true,
    Duration? timeout,
  }) async {
    requests.add(payload);
    final index = calls++;
    if (index >= replies.length) {
      return const AiReply.content('{"type":"answer","text":"兜底回答"}');
    }
    return replies[index];
  }
}

class _TaskStore extends DownloadTaskStore {
  _TaskStore(this.tasks);
  List<DownloadTask> tasks;
  int saves = 0;

  @override
  Future<List<DownloadTask>> load() async => tasks;
  @override
  Future<void> save(Iterable<DownloadTask> value) async {
    saves++;
    tasks = List<DownloadTask>.of(value);
  }
}

Future<({LumioAppState state, _TaskStore store})> downloadState(
    List<DownloadTask> tasks) async {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final name in [
    'playback',
    'desktop_lyrics',
    'media_library',
    'app_storage',
    'audio_spectrum'
  ]) {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel('lumio/$name'), (_) async => null);
  }
  final store = _TaskStore(tasks);
  final state = LumioAppState(downloadTaskStore: store);
  addTearDown(state.dispose);
  await state.startupReady;
  return (state: state, store: store);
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

  test('下载任务只读查询返回状态和任务 ID，取消预览不提前执行且只确认一次', () async {
    final running = DownloadTask(
        id: 'run-1',
        title: '合成下载',
        kind: MediaKind.audio,
        status: DownloadStatus.running);
    final fixture = await downloadState([running]);
    final session = AgentSession(fixture.state);
    final queryClient = FakeAiClient([
      const AiReply.content(
          '{"type":"tool","tool":"list_download_tasks","args":{}}'),
      const AiReply.content('{"type":"answer","text":"有一条进行中的下载。"}'),
    ]);
    final query = await session.runAi('查看下载任务', queryClient);
    expect(query, isA<AgentModelReply>());
    expect((queryClient.requests[1]['observations'] as List).single.toString(),
        contains('run-1'));

    final client = FakeAiClient([
      const AiReply.content(
          '{"action":"cancel_download_task","taskId":"run-1"}'),
    ]);
    final preview = await session.runAi('取消这条下载', client);
    final plan = (preview as AgentModelReply).reply.sidePlan!;
    expect(running.status, DownloadStatus.running);
    final result = await session.confirmSide(plan);
    expect(result.text, contains('已取消'));
    expect(running.status, DownloadStatus.cancelled);
    final duplicate = await session.confirmSide(plan);
    expect(duplicate.text, contains('失效'));
    expect(running.status, DownloadStatus.cancelled);
  });

  test('清理已完成预览绑定集合，确认只移除完成记录并保留运行任务', () async {
    final done = DownloadTask(
        id: 'done-1',
        title: '已完成',
        kind: MediaKind.audio,
        status: DownloadStatus.done);
    final running = DownloadTask(
        id: 'run-1',
        title: '进行中',
        kind: MediaKind.video,
        status: DownloadStatus.running);
    final fixture = await downloadState([done, running]);
    final session = AgentSession(fixture.state);
    final preview = await session.runAi(
        '清理已完成',
        FakeAiClient([
          const AiReply.content('{"action":"clear_finished_downloads"}'),
        ]));
    final plan = (preview as AgentModelReply).reply.sidePlan!;
    expect(fixture.state.downloadTasks.length, 2);
    final result = await session.confirmSide(plan);
    expect(result.text, contains('1 条'));
    expect(fixture.state.downloadTasks.single.id, 'run-1');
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

  test('拒绝、无效输出后超时、调用过工具后断线均不降级', () async {
    final registry = AgentToolRegistry()..register(tool('library_info'));
    const unavailable = AiReply.error(AiFailureKind.network, 'offline');
    for (final replies in <List<AiReply>>[
      [const AiReply.error(AiFailureKind.refused, 'refused')],
      [const AiReply.content('{'), unavailable],
      [
        const AiReply.content('{"type":"tool","tool":"library_info"}'),
        unavailable
      ],
    ]) {
      final outcome =
          await AgentLoop(client: FakeAiClient(replies), registry: registry)
              .run('取消定时');
      expect(outcome.shouldFallBack, isFalse);
      expect(outcome.command, isNull);
    }
  });

  test('模型有无回复文案及规则兜底共用确认，重复点击不执行', () async {
    for (final suffix in ['', ',"reply":"已设置"', 'fallback']) {
      final (:state, :timerCalls) = await timerState();
      final session = AgentSession(state);
      final result = await session.runAi(
          '取消定时',
          FakeAiClient([
            if (suffix == 'fallback')
              const AiReply.error(AiFailureKind.timeout, 'timeout')
            else
              AiReply.content(
                  '{"type":"action","action":"sleep_timer","cancel":true$suffix}'),
          ]));
      final reply = switch (result) {
        AgentModelReply(:final reply) => reply,
        AgentModelFallback() => (await session.sleepTimer('取消定时'))!,
      };
      expect(state.sleepTimerActive, isTrue);
      expect(timerCalls(), 0);
      await Future.wait(
          List.generate(2, (_) => session.confirmSide(reply.sidePlan!)));
      expect(state.sleepTimerActive, isFalse);
      expect(timerCalls(), 1);
    }
  });

  test('取消、过期或定时已经变更时不执行确认', () async {
    for (final scenario in ['cancel', 'expired', 'changed']) {
      final (:state, :timerCalls) = await timerState();
      final session = AgentSession(state,
          confirmationLifetime: scenario == 'expired'
              ? Duration.zero
              : const Duration(minutes: 2));
      final plan = (await session.sleepTimer('取消定时'))!.sidePlan!;
      if (scenario == 'cancel') session.cancel();
      if (scenario == 'changed') state.setSleepTimerBySongs(5);
      final previous = timerCalls();
      await session.confirmSide(plan);
      expect(state.sleepTimerActive, isTrue);
      expect(timerCalls(), previous);
    }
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

  test('连续截断时停止，不把无效判定降级为本地操作', () async {
    final registry = AgentToolRegistry();
    final client = FakeAiClient([
      const AiReply.content('半截内容', finishReason: 'length'),
      const AiReply.content('还是半截', finishReason: 'length'),
    ]);

    final outcome =
        await AgentLoop(client: client, registry: registry).run('讲个故事');

    expect(outcome.stop, AgentRunStop.invalidDecision);
    expect(outcome.shouldFallBack, isFalse);
    expect(client.calls, 2);
  });
}
