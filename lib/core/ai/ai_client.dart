/// 兼容 OpenAI Chat Completions 的模型调用：歧义排序、失败决策与关键词重解。
///
/// 三类调用都只做“判断”：输入结构化元数据，要求模型输出一段 JSON。
/// 任何网络、格式或超时问题都返回 null，由调用方退回规则，绝不阻塞下载。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:music_downloader/music_downloader.dart';

class AiException implements Exception {
  const AiException(this.message);

  final String message;

  @override
  String toString() => message;
}

class AiConfig {
  const AiConfig({
    this.enabled = false,
    this.displayName = '',
    this.baseUrls = const <String>['https://api.deepseek.com'],
    this.model = 'deepseek-chat',
    this.apiKey = '',
  });

  final bool enabled;

  /// 仅用于设置页展示。
  final String displayName;

  /// 最多 10 个服务地址，连接失败时按顺序尝试。
  final List<String> baseUrls;
  final String model;

  /// 允许匿名访问的服务可以留空。
  final String apiKey;

  bool get usable =>
      enabled && model.trim().isNotEmpty && normalizedBaseUrls.isNotEmpty;

  /// 去掉空白、尾部斜杠并去重后的地址列表。
  List<String> get normalizedBaseUrls {
    final urls = <String>{};
    for (final raw in baseUrls) {
      final value = raw.trim().replaceAll(RegExp(r'/+$'), '');
      if (value.isNotEmpty) urls.add(value);
      if (urls.length >= 10) break;
    }
    return urls.toList(growable: false);
  }
}

/// 模型返回的动作；解析失败返回 null。
enum AiDownloadAction { retrySame, nextSource, stop }

/// 一次模型调用的失败原因。智能体需要区分这些情况：超时可以重试，
/// 拒答不能换模型绕过，截断则说明输出被上限截掉。
enum AiFailureKind { timeout, network, http, refused, truncated }

/// 一次对话调用的结果：成功时带正文与结束原因，失败时带分类后的原因。
class AiReply {
  const AiReply.content(
    this.text, {
    this.finishReason,
    this.completionTokens,
  })  : failure = null,
        message = null,
        statusCode = null;

  const AiReply.error(
    AiFailureKind this.failure,
    this.message, {
    this.statusCode,
  })  : text = null,
        finishReason = null,
        completionTokens = null;

  final String? text;
  final AiFailureKind? failure;
  final String? message;
  final String? finishReason;
  final int? completionTokens;
  final int? statusCode;

  bool get ok => text != null;

  /// 输出被 max_tokens 截断，内容不完整，不能当作合法决策。
  bool get truncated => finishReason == 'length';
}

/// 连接自检结果：模型列表与一次最小对话分别记录。
class AiProbeResult {
  const AiProbeResult({
    required this.modelCount,
    required this.modelsLatency,
    required this.chatLatency,
    required this.chatOk,
    this.modelError,
    this.chatError,
  });

  final int modelCount;
  final Duration modelsLatency;
  final Duration chatLatency;
  final bool chatOk;
  final String? modelError;
  final String? chatError;

  bool get healthy => chatOk;
}

class AiClient {
  AiClient({
    required this.config,
    http.Client? client,
    this.timeout = const Duration(seconds: 12),
  }) : _client = client ?? http.Client();

  final AiConfig config;
  final Duration timeout;
  final http.Client _client;
  final _cache = <String, Object?>{};

  static const _maxCacheEntries = 200;
  static const _systemPrompt = '你是一个音乐下载助手，只输出一个 JSON 对象，不要输出解释或代码块。';

  void close() => _client.close();

  /// 通用结构化请求：给一段系统提示和 JSON 载荷，返回模型输出的 JSON 对象。
  ///
  /// 供智能体把自然语言解析成动作；失败返回 null，调用方退回规则解析。
  Future<Map<String, Object?>?> completeJson(
    String systemPrompt,
    Map<String, Object?> payload,
  ) {
    if (!config.usable) return Future<Map<String, Object?>?>.value();
    return _ask('agent', payload, systemPrompt: systemPrompt);
  }

  /// 供智能体循环使用的对话调用：返回正文、结束原因与用量，失败按原因分类。
  ///
  /// 与 [completeJson] 的区别是不读缓存、保留 `finish_reason`，让调用方
  /// 能区分「输出被截断」「模型拒答」和「网络失败」，而不是一律当成空结果。
  Future<AiReply> completeChat({
    required String systemPrompt,
    required Map<String, Object?> payload,
    int maxTokens = 500,
    bool jsonObject = true,
    Duration? timeout,
  }) async {
    final endpoints = config.normalizedBaseUrls;
    if (!config.usable || endpoints.isEmpty) {
      return const AiReply.error(AiFailureKind.network, '模型未配置。');
    }
    final body = jsonEncode(<String, Object?>{
      'model': config.model.trim(),
      'temperature': 0,
      'max_tokens': maxTokens,
      if (jsonObject)
        'response_format': <String, Object?>{'type': 'json_object'},
      'messages': <Map<String, String>>[
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': jsonEncode(payload)},
      ],
    });
    final headers = <String, String>{
      'Content-Type': 'application/json',
      if (config.apiKey.trim().isNotEmpty)
        'Authorization': 'Bearer ${config.apiKey.trim()}',
    };
    AiFailureKind lastFailure = AiFailureKind.network;
    String lastMessage = '没有可用的服务地址。';
    int? lastStatus;
    for (final base in endpoints) {
      final http.Response response;
      try {
        response = await _client
            .post(Uri.parse('$base/chat/completions'),
                headers: headers, body: body)
            .timeout(timeout ?? this.timeout);
      } on TimeoutException {
        lastFailure = AiFailureKind.timeout;
        lastMessage = '模型响应超时。';
        continue;
      } on http.ClientException catch (error) {
        lastFailure = AiFailureKind.network;
        lastMessage = '无法连接模型服务：${error.message}';
        continue;
      }
      final status = response.statusCode;
      if (status >= 500) {
        lastFailure = AiFailureKind.http;
        lastMessage = '模型服务返回 HTTP $status。';
        lastStatus = status;
        continue;
      }
      if (status < 200 || status >= 300) {
        // 4xx 通常是地址、模型名或密钥配置问题，换地址也没有意义。
        return AiReply.error(
          AiFailureKind.http,
          '模型服务返回 HTTP $status。',
          statusCode: status,
        );
      }
      return _readChatReply(
          utf8.decode(response.bodyBytes, allowMalformed: true));
    }
    return AiReply.error(lastFailure, lastMessage, statusCode: lastStatus);
  }

  AiReply _readChatReply(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      return const AiReply.error(AiFailureKind.http, '模型返回的不是 JSON。');
    }
    if (decoded is! Map) {
      return const AiReply.error(AiFailureKind.http, '模型返回格式不正确。');
    }
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) {
      final error = decoded['error'];
      final message = error is Map && error['message'] is String
          ? '${error['message']}'
          : null;
      return AiReply.error(
        AiFailureKind.refused,
        message ?? '模型没有返回任何候选。',
      );
    }
    final choice = choices.first;
    if (choice is! Map) {
      return const AiReply.error(AiFailureKind.http, '模型返回格式不正确。');
    }
    final finish = choice['finish_reason'];
    final message = choice['message'];
    final content = message is Map ? message['content'] : null;
    final text = switch (content) {
      final String value => value,
      final List parts => parts
          .whereType<Map>()
          .map((part) => part['text'])
          .whereType<String>()
          .join('\n'),
      _ => null,
    };
    final trimmed = text?.trim();
    if (finish == 'content_filter') {
      return const AiReply.error(AiFailureKind.refused, '模型拒绝了这次请求。');
    }
    if (trimmed == null || trimmed.isEmpty) {
      return const AiReply.error(AiFailureKind.refused, '模型没有给出内容。');
    }
    final usage = decoded['usage'];
    final tokens = usage is Map ? usage['completion_tokens'] : null;
    return AiReply.content(
      trimmed,
      finishReason: finish is String ? finish : null,
      completionTokens: tokens is int ? tokens : null,
    );
  }

  /// 把图片交给支持视觉的模型回答；模型不支持图片时返回 null。
  Future<String?> describeImage(String question, Uint8List bytes,
      {String mime = 'image/png'}) async {
    final endpoints = config.normalizedBaseUrls;
    if (!config.usable || endpoints.isEmpty || bytes.isEmpty) return null;
    final body = jsonEncode(<String, Object?>{
      'model': config.model.trim(),
      'temperature': 0,
      'max_tokens': 700,
      'messages': <Map<String, Object?>>[
        {
          'role': 'system',
          'content': '你是「忆光」音乐播放器里的助手。用户上传图片并向你提问，'
              '请用简体中文简洁回答；看不清或与音乐无关时直接说明。',
        },
        {
          'role': 'user',
          'content': <Map<String, Object?>>[
            {'type': 'text', 'text': question},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:$mime;base64,${base64Encode(bytes)}'},
            },
          ],
        },
      ],
    });
    final headers = <String, String>{
      'Content-Type': 'application/json',
      if (config.apiKey.trim().isNotEmpty)
        'Authorization': 'Bearer ${config.apiKey.trim()}',
    };
    for (final base in endpoints) {
      final http.Response response;
      try {
        response = await _client
            .post(Uri.parse('$base/chat/completions'),
                headers: headers, body: body)
            .timeout(const Duration(seconds: 60));
      } on TimeoutException {
        continue;
      } on http.ClientException {
        continue;
      }
      if (response.statusCode >= 500) continue;
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      final text =
          _plainContent(utf8.decode(response.bodyBytes, allowMalformed: true));
      return text == null || text.trim().isEmpty ? null : text.trim();
    }
    return null;
  }

  String? _plainContent(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final choices = decoded['choices'];
      if (choices is! List || choices.isEmpty) return null;
      final message =
          choices.first is Map ? (choices.first as Map)['message'] : null;
      final content = message is Map ? message['content'] : null;
      if (content is String) return content;
      if (content is List) {
        final parts = <String>[];
        for (final part in content) {
          if (part is Map && part['text'] is String)
            parts.add('${part['text']}');
        }
        return parts.join('\n');
      }
      return null;
    } on FormatException {
      return null;
    }
  }

  /// 设置页的连接自检：先读模型列表，再发一次最小对话。
  ///
  /// 两项分别记录结果，网关不支持模型列表时仍能看到对话是否可用。
  Future<AiProbeResult> probe() async {
    final modelsWatch = Stopwatch()..start();
    var modelCount = 0;
    String? modelError;
    try {
      modelCount = (await listModels()).length;
    } on AiException catch (error) {
      modelError = error.message;
    }
    modelsWatch.stop();

    final chatWatch = Stopwatch()..start();
    var chatOk = false;
    String? chatError;
    try {
      final reply = await _ask('probe', <String, Object?>{
        'task': 'probe',
        'answer': '{"ok": true}',
      });
      chatOk = reply != null;
      if (!chatOk) chatError = '模型没有返回可解析的 JSON。';
    } catch (error) {
      chatError = '$error';
    }
    chatWatch.stop();

    return AiProbeResult(
      modelCount: modelCount,
      modelsLatency: modelsWatch.elapsed,
      chatLatency: chatWatch.elapsed,
      chatOk: chatOk,
      modelError: modelError,
      chatError: chatError,
    );
  }

  /// 读取服务提供的模型列表；只用于设置页选择模型。
  ///
  /// 依次尝试每个地址：连接失败或 5xx 换下一个，4xx 直接报错。
  Future<List<String>> listModels() async {
    final endpoints = config.normalizedBaseUrls;
    if (endpoints.isEmpty) {
      throw const AiException('请先填写服务地址。');
    }
    final headers = <String, String>{
      if (config.apiKey.trim().isNotEmpty)
        'Authorization': 'Bearer ${config.apiKey.trim()}',
    };
    String? failure;
    for (final base in endpoints) {
      final http.Response response;
      try {
        response = await _client
            .get(Uri.parse('$base/models'), headers: headers)
            .timeout(timeout);
      } on TimeoutException {
        failure = '获取模型列表超时，请检查服务地址。';
        continue;
      } on http.ClientException catch (error) {
        failure = '无法连接服务：${error.message}';
        continue;
      }
      if (response.statusCode >= 500) {
        failure = '获取模型列表失败（HTTP ${response.statusCode}）。';
        continue;
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw AiException('获取模型列表失败（HTTP ${response.statusCode}）。');
      }
      final models =
          _parseModels(utf8.decode(response.bodyBytes, allowMalformed: true));
      if (models.isEmpty) throw const AiException('服务没有返回可用的模型。');
      return models;
    }
    throw AiException(failure ?? '没有可用的服务地址。');
  }

  List<String> _parseModels(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      return const <String>[];
    }
    final data = decoded is Map ? decoded['data'] : decoded;
    if (data is! List) return const <String>[];
    final models = <String>{};
    for (final item in data) {
      final id = item is Map
          ? item['id']
          : item is String
              ? item
              : null;
      if (id is String && id.trim().isNotEmpty) models.add(id.trim());
    }
    final sorted = models.toList(growable: false)..sort();
    return sorted;
  }

  /// 在多个候选里选一个，返回下标；无法判断时返回 null。
  Future<int?> chooseCandidate(
    String title,
    String artist,
    List<DownloadCandidate> candidates,
  ) async {
    if (!config.usable || candidates.length < 2) return null;
    final payload = <String, Object?>{
      'task': 'choose_candidate',
      'target': {'title': title, 'artist': artist},
      'rules': '优先原唱；其次包含原唱的合作版；再次录音室版优先于现场、伴奏、Remix。',
      'answer': '{"index": 候选下标(从0开始), "reason": "不超过30字"}',
      'candidates': [for (final item in candidates) item.toJson()],
    };
    final reply = await _ask('choose', payload);
    final index = reply?['index'];
    if (index is int && index >= 0 && index < candidates.length) return index;
    if (index is num) {
      final value = index.toInt();
      if (value >= 0 && value < candidates.length) return value;
    }
    return null;
  }

  /// 失败后的下一步动作；无法判断时返回 null。
  Future<AiDownloadAction?> decideFailure(
    String title,
    String artist,
    List<DownloadAttempt> attempts,
  ) async {
    if (!config.usable || attempts.isEmpty) return null;
    final payload = <String, Object?>{
      'task': 'decide_failure',
      'target': {'title': title, 'artist': artist},
      'rules': '已重试过的来源不要再 retry_same；登录失败、内容不存在或接口明确拒绝时 stop；'
          '其余情况优先 next_source，最多允许一次 retry_same。',
      'answer': '{"action": "retry_same|next_source|stop", "reason": "不超过30字"}',
      'attempts': [for (final item in attempts) item.toJson()],
    };
    final reply = await _ask('failure', payload);
    return switch (reply?['action']) {
      'retry_same' => AiDownloadAction.retrySame,
      'next_source' => AiDownloadAction.nextSource,
      'stop' => AiDownloadAction.stop,
      _ => null,
    };
  }

  /// 搜索没有结果时改写关键词；返回 null 表示沿用原关键词。
  Future<String?> rewriteKeyword(String keyword) async {
    if (!config.usable) return null;
    final trimmed = keyword.trim();
    if (trimmed.isEmpty || trimmed.length > 120) return null;
    final payload = <String, Object?>{
      'task': 'rewrite_keyword',
      'rules': '关键词可能含错别字、多余描述或中英混写；给出更可能命中的“歌名 歌手”组合，'
          '保持版本信息（如 Live、伴奏）。',
      'answer': '{"keyword": "改写后的关键词"}',
      'keyword': trimmed,
    };
    final reply = await _ask('rewrite', payload);
    final rewritten = reply?['keyword'];
    if (rewritten is! String) return null;
    final value = rewritten.trim();
    if (value.isEmpty || value.length > 120 || value == trimmed) return null;
    return value;
  }

  Future<Map<String, Object?>?> _ask(String kind, Map<String, Object?> payload,
      {String? systemPrompt}) async {
    final body = jsonEncode(payload);
    final prompt = systemPrompt ?? _systemPrompt;
    final cacheKey =
        '$kind\n${config.normalizedBaseUrls.join(',')}\n${config.model}\n$prompt\n$body';
    if (_cache.containsKey(cacheKey))
      return _cache[cacheKey] as Map<String, Object?>?;
    final reply = await _post(body, systemPrompt: prompt);
    if (_cache.length >= _maxCacheEntries) _cache.clear();
    _cache[cacheKey] = reply;
    return reply;
  }

  Future<Map<String, Object?>?> _post(String payload,
      {String? systemPrompt}) async {
    final endpoints = config.normalizedBaseUrls;
    if (endpoints.isEmpty) return null;
    final body = jsonEncode(<String, Object?>{
      'model': config.model.trim(),
      'temperature': 0,
      'max_tokens': 200,
      'response_format': <String, Object?>{'type': 'json_object'},
      'messages': <Map<String, String>>[
        {'role': 'system', 'content': systemPrompt ?? _systemPrompt},
        {'role': 'user', 'content': payload},
      ],
    });
    final headers = <String, String>{
      'Content-Type': 'application/json',
      if (config.apiKey.trim().isNotEmpty)
        'Authorization': 'Bearer ${config.apiKey.trim()}',
    };
    for (final base in endpoints) {
      final http.Response response;
      try {
        response = await _client
            .post(Uri.parse('$base/chat/completions'),
                headers: headers, body: body)
            .timeout(timeout);
      } on TimeoutException {
        continue;
      } on http.ClientException {
        continue;
      }
      if (response.statusCode >= 500) continue;
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      return _parseContent(
          utf8.decode(response.bodyBytes, allowMalformed: true));
    }
    return null;
  }

  Map<String, Object?>? _parseContent(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) return null;
    final message =
        choices.first is Map ? (choices.first as Map)['message'] : null;
    final content = message is Map ? message['content'] : null;
    if (content is! String) return null;
    final start = content.indexOf('{');
    final end = content.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      final parsed = jsonDecode(content.substring(start, end + 1));
      return parsed is Map ? parsed.cast<String, Object?>() : null;
    } on FormatException {
      return null;
    }
  }
}
