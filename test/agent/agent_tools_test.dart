import 'package:flutter_test/flutter_test.dart';
import 'package:lumio/agent/agent_tools.dart';

AgentToolSpec spec({
  String name = 'search_library',
  List<AgentParam> params = const <AgentParam>[],
  AgentToolRisk risk = AgentToolRisk.readOnly,
}) =>
    AgentToolSpec(
      name: name,
      description: '测试工具',
      risk: risk,
      params: params,
      execute: (args) async => AgentToolResult.ok(args),
    );

void main() {
  group('AgentToolRegistry', () {
    test('重名注册直接失败', () {
      final registry = AgentToolRegistry()..register(spec());
      expect(() => registry.register(spec()), throwsStateError);
    });

    test('缺失必填参数形成可修复错误', () {
      final registry = AgentToolRegistry()
        ..register(spec(params: const [
          AgentParam(name: 'keyword', required: true),
        ]));
      final check = registry.validate('search_library', const {});
      expect(check.ok, isFalse);
      expect(check.errors.single, contains('keyword'));
      expect(check.args, isEmpty);
    });

    test('枚举之外的取值被拒绝', () {
      final registry = AgentToolRegistry()
        ..register(spec(params: const [
          AgentParam(
            name: 'kind',
            type: AgentParamType.enumeration,
            values: ['audio', 'video'],
          ),
        ]));
      expect(registry.validate('search_library', {'kind': 'song'}).ok, isFalse);
      expect(
        registry.validate('search_library', {'kind': 'video'}).args['kind'],
        'video',
      );
    });

    test('数值越界被拒绝，合法值归一化为整数', () {
      final registry = AgentToolRegistry()
        ..register(spec(params: const [
          AgentParam(
            name: 'limit',
            type: AgentParamType.integer,
            minimum: 1,
            maximum: 20,
          ),
        ]));
      expect(registry.validate('search_library', {'limit': 0}).ok, isFalse);
      expect(registry.validate('search_library', {'limit': 99}).ok, isFalse);
      expect(
          registry.validate('search_library', {'limit': 5.0}).args['limit'], 5);
      expect(
          registry.validate('search_library', {'limit': '5'}).args['limit'], 5);
    });

    test('未知参数使调用失效，不透传给业务函数', () {
      final registry = AgentToolRegistry()
        ..register(spec(params: const [
          AgentParam(name: 'keyword'),
        ]));
      final check = registry.validate('search_library', {
        'keyword': '周杰伦',
        'album': '十一月的萧邦',
      });
      expect(check.ok, isFalse);
      expect(check.errors.single, contains('album'));
      expect(check.args, isEmpty);
    });

    test('只读视图不含副作用工具', () {
      final registry = AgentToolRegistry()
        ..register(spec())
        ..register(spec(name: 'download_mv', risk: AgentToolRisk.sideEffect));
      final names = [
        for (final tool in registry.describe(readOnlyOnly: true)) tool['tool'],
      ];
      expect(names, ['search_library']);
    });

    test('未注册工具给出未知工具错误', () {
      final registry = AgentToolRegistry();
      expect(
          registry.validate('nope', const {}).errors.single, contains('nope'));
    });
  });
}
