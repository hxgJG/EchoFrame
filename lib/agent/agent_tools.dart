/// 智能体工具注册表：把「模型能提出什么动作」和「程序怎么执行」分开登记。
///
/// 模型只看到工具名、描述和参数定义；执行入口统一走 [AgentToolRegistry]，
/// 参数校验、风险判断和错误回传都在一处完成，避免模型协议与实现各写一份。
library;

/// 工具的风险等级。只读工具可以在一轮内自动执行；有副作用的动作必须
/// 由界面确认后再执行，不能凭模型一句话直接改业务数据。
enum AgentToolRisk {
  readOnly,
  sideEffect;

  bool get isReadOnly => this == AgentToolRisk.readOnly;
}

/// 参数类型，只覆盖模型协议里实际需要的几类。
enum AgentParamType { text, integer, boolean, enumeration }

class AgentParam {
  const AgentParam({
    required this.name,
    this.type = AgentParamType.text,
    this.required = false,
    this.values = const <String>[],
    this.maxLength = 120,
    this.minimum,
    this.maximum,
  });

  final String name;
  final AgentParamType type;
  final bool required;

  /// [AgentParamType.enumeration] 允许的取值。
  final List<String> values;

  /// [AgentParamType.text] 的最大字符数。
  final int maxLength;

  /// 数值参数的闭区间上下限。
  final num? minimum;
  final num? maximum;

  /// 给模型看的参数说明，格式与 JSON Schema 接近。
  Map<String, Object?> toJson() => <String, Object?>{
        'name': name,
        'type': switch (type) {
          AgentParamType.text => 'string',
          AgentParamType.integer => 'integer',
          AgentParamType.boolean => 'boolean',
          AgentParamType.enumeration => 'string',
        },
        if (values.isNotEmpty) 'enum': values,
        if (minimum != null) 'minimum': minimum,
        if (maximum != null) 'maximum': maximum,
        if (type == AgentParamType.text) 'maxLength': maxLength,
        'required': required,
      };
}

/// 一个可被模型调用的工具。
///
/// [execute] 只做「给定合法参数时的执行」，不负责确认和权限：确认由界面
/// 的预览流程处理，权限判断由 [AgentToolRisk] 与调用方共同决定。
class AgentToolSpec {
  const AgentToolSpec({
    required this.name,
    required this.description,
    required this.risk,
    required this.execute,
    this.params = const <AgentParam>[],
    this.version = 1,
  });

  final String name;
  final String description;
  final AgentToolRisk risk;
  final List<AgentParam> params;
  final int version;
  final Future<AgentToolResult> Function(Map<String, Object?> args) execute;

  Map<String, Object?> toJson() => <String, Object?>{
        'tool': name,
        'description': description,
        'risk': risk.isReadOnly ? 'read_only' : 'side_effect',
        'version': version,
        if (params.isNotEmpty) 'params': [for (final p in params) p.toJson()],
      };
}

/// 工具执行结果。失败也要带上稳定错误码，方便模型和界面区分原因。
class AgentToolResult {
  const AgentToolResult.ok(this.data, {this.payload})
      : error = null,
        code = null;

  const AgentToolResult.fail(this.error, {this.code})
      : data = null,
        payload = null;

  final Map<String, Object?>? data;
  final String? error;
  final String? code;

  /// 执行方需要的原样结果（例如一次完整回复），不参与模型协议。
  final Object? payload;

  bool get ok => error == null;

  Map<String, Object?> toJson() => ok
      ? <String, Object?>{'ok': true, 'data': data ?? const <String, Object?>{}}
      : <String, Object?>{'ok': false, 'error': error, 'code': code};
}

/// 参数校验结果。[errors] 会原样反馈给模型，让它有机会修正。
class AgentArgCheck {
  const AgentArgCheck({required this.args, required this.errors});

  final Map<String, Object?> args;
  final List<String> errors;

  bool get ok => errors.isEmpty;
}

class AgentToolRegistry {
  AgentToolRegistry();

  final _specs = <String, AgentToolSpec>{};

  /// 正在执行的工具可以向界面回报进度；由 runTool 在调用期间挂上。
  void Function(String message)? progressSink;

  void emitProgress(String message) => progressSink?.call(message);

  Iterable<AgentToolSpec> get all => _specs.values;

  int get length => _specs.length;

  /// 注册时检查重名，避免同一工具被两处实现覆盖。
  void register(AgentToolSpec spec) {
    if (_specs.containsKey(spec.name)) {
      throw StateError('工具「${spec.name}」重复注册。');
    }
    final seen = <String>{};
    for (final param in spec.params) {
      if (!seen.add(param.name)) {
        throw StateError('工具「${spec.name}」的参数「${param.name}」重复。');
      }
      if (param.type == AgentParamType.enumeration && param.values.isEmpty) {
        throw StateError('工具「${spec.name}」的枚举参数「${param.name}」没有取值。');
      }
    }
    _specs[spec.name] = spec;
  }

  AgentToolSpec? specFor(String name) => _specs[name];

  /// 生成本轮模型可见的工具清单：只读工具与副作用工具分开标注，
  /// 让模型知道哪些动作需要用户确认。
  List<Map<String, Object?>> describe({bool readOnlyOnly = false}) => [
        for (final spec in _specs.values)
          if (!readOnlyOnly || spec.risk.isReadOnly) spec.toJson(),
      ];

  /// 按工具定义校验并归一化参数。
  ///
  /// 未知参数、显式空值、缺失必填、类型不符和越界均拒绝。
  AgentArgCheck validate(String name, Map<String, Object?> raw) {
    final spec = _specs[name];
    if (spec == null) {
      return AgentArgCheck(args: const <String, Object?>{}, errors: [
        '未知工具「$name」。',
      ]);
    }
    final allowed = spec.params.map((param) => param.name).toSet();
    final errors = <String>[
      for (final key in raw.keys)
        if (!allowed.contains(key)) '未知参数「$key」。',
    ];
    final args = <String, Object?>{};
    for (final param in spec.params) {
      final value = raw[param.name];
      if (!raw.containsKey(param.name)) {
        if (param.required) errors.add('缺少必填参数「${param.name}」。');
        continue;
      }
      if (value == null || (value is String && value.trim().isEmpty)) {
        errors.add('参数「${param.name}」不能为空。');
        continue;
      }
      switch (param.type) {
        case AgentParamType.text:
          if (value is! String) {
            errors.add('参数「${param.name}」应为字符串。');
            continue;
          }
          final text = value.trim();
          if (text.length > param.maxLength) {
            errors.add('参数「${param.name}」超过 ${param.maxLength} 个字符。');
            continue;
          }
          args[param.name] = text;
        case AgentParamType.integer:
          final number = _asInt(value);
          if (number == null) {
            errors.add('参数「${param.name}」应为整数。');
            continue;
          }
          if ((param.minimum != null && number < param.minimum!) ||
              (param.maximum != null && number > param.maximum!)) {
            errors.add('参数「${param.name}」应在 '
                '${param.minimum ?? '-∞'} 到 ${param.maximum ?? '∞'} 之间。');
            continue;
          }
          args[param.name] = number;
        case AgentParamType.boolean:
          final flag = _asBool(value);
          if (flag == null) {
            errors.add('参数「${param.name}」应为布尔值。');
            continue;
          }
          args[param.name] = flag;
        case AgentParamType.enumeration:
          final text = '$value'.trim();
          if (!param.values.contains(text)) {
            errors.add('参数「${param.name}」只能是 '
                '${param.values.join('、')} 之一。');
            continue;
          }
          args[param.name] = text;
      }
    }
    if (errors.isNotEmpty) {
      return AgentArgCheck(args: const <String, Object?>{}, errors: errors);
    }
    return AgentArgCheck(args: args, errors: const <String>[]);
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num && value == value.roundToDouble()) return value.round();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  static bool? _asBool(Object? value) {
    if (value is bool) return value;
    if (value is String) {
      return switch (value.trim().toLowerCase()) {
        'true' => true,
        'false' => false,
        _ => null,
      };
    }
    return null;
  }
}
