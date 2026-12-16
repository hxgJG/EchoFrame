/// 把自然语言指令交给内置大模型解析成播放器动作。
///
/// 规则解析器（AgentQueryParser）只认识固定的句式；开启智能辅助后，这里用
/// 一次结构化调用理解更自由的说法，并支持「打开榜单」「在线下载」这类
/// 规则解析器没有的动作。模型不可用或输出不合法时返回 null，交给规则解析。
library;

import 'dart:convert';

import '../core/ai/ai_client.dart';
import '../core/models/media_item.dart';
import 'agent_query.dart';

/// 助手发出的一次额外操作，由界面执行。
sealed class AgentSideAction {
  const AgentSideAction();
}

class AgentOpenCharts extends AgentSideAction {
  const AgentOpenCharts({this.kind});

  final ChartKindFilter? kind;
}

class AgentCalibrateLyrics extends AgentSideAction {
  const AgentCalibrateLyrics({required this.mediaId, required this.title});

  final String mediaId;
  final String title;
}

/// 模型识别出的功能级动作：交给 AgentSession.runTool 执行。
///
/// 与关键词匹配共用同一套执行函数，模型与兜底不会各做一份。
class AgentToolCall extends AgentSideAction {
  const AgentToolCall(this.tool, {this.args = const <String, Object?>{}});

  final String tool;
  final Map<String, Object?> args;
}

class AgentDownloadOnline extends AgentSideAction {
  const AgentDownloadOnline({required this.title, this.artist = ''});

  final String title;
  final String artist;
}

/// 榜单类型，和界面上的四个视图对应。
enum ChartKindFilter { hot, fresh, rising }

/// 模型这一轮的决策：调用只读工具、直接回答、执行动作或无法执行。
sealed class AgentDecision {
  const AgentDecision();

  const factory AgentDecision.tool(String name, Map<String, Object?> args) =
      AgentDecisionTool;
  const factory AgentDecision.answer(String text) = AgentDecisionAnswer;
  const factory AgentDecision.command(AgentAiCommand command) =
      AgentDecisionCommand;
  const factory AgentDecision.invalid(String reason) = AgentDecisionInvalid;

  /// 可以反馈给模型、让它修正一次的原因；null 表示不能靠修复继续。
  String? get repairHint => switch (this) {
        AgentDecisionInvalid(:final reason) => reason,
        _ => null,
      };
}

class AgentDecisionTool extends AgentDecision {
  const AgentDecisionTool(this.name, this.args);

  final String name;
  final Map<String, Object?> args;
}

class AgentDecisionAnswer extends AgentDecision {
  const AgentDecisionAnswer(this.text);

  final String text;
}

class AgentDecisionCommand extends AgentDecision {
  const AgentDecisionCommand(this.command);

  final AgentAiCommand command;
}

class AgentDecisionInvalid extends AgentDecision {
  const AgentDecisionInvalid(this.reason);

  final String reason;
}

class AgentAiCommand {
  const AgentAiCommand.intent(this.intent, {this.reply}) : side = null;
  const AgentAiCommand.side(AgentSideAction this.side, {this.reply})
      : intent = null;
  const AgentAiCommand.reject(this.reply)
      : intent = null,
        side = null;

  final AgentIntent? intent;
  final AgentSideAction? side;
  final String? reply;
}

class AgentAiParser {
  const AgentAiParser(this.client);

  final AiClient client;

  static const _role = '''
你是「忆光」音乐播放器的指令解析器，负责把用户的一句话转成播放器能执行的动作。
只输出一个 JSON 对象，不要输出解释或代码块。''';

  static const _actionCatalog = '''
可用 action：
- search：在当前媒体库查找（不播放）
- play：播放找到的内容
- pause / resume：暂停或继续播放
- append_queue：把找到的歌曲加入当前播放队列
- create_playlist：新建歌单（需要 playlistName）
- add_to_playlist：把找到的歌曲加入歌单（需要 playlistName）
- continue_video：续播视频
- open_charts：打开每日榜单
- download_online：在网上搜索并下载一首歌入库（需要 title，可带 artist）
- sleep_timer：设置睡眠定时（minutes 或 hours 或 songs；cancel=true 表示取消；finishCurrentSong=true 表示听完整首再停）
- change_cover：给一首歌换一张专辑封面
- lyrics_script：把一首歌的歌词换成繁体（traditional=true）或简体（traditional=false）
- calibrate_lyrics：打开某首歌的歌词校正
- find_mv：查询某首歌有没有 MV
- download_mv：下载某首歌的 MV
- play_mv：播放某首歌的 MV
- app_version：回答忆光当前版本
- upgrade_app：检查并安装最新版本
- batch_download_mv：批量下载多首歌的 MV（scope=queue/recent/favorites/library，limit 1-8）
- search_device_files：在设备上按关键词找音频或视频文件（keyword）
- upgrade_mv_quality：把已下载的 MV 换成更清晰的版本
- reject：无法执行''';

  static const _fieldCatalog = '''
输出字段（用不到的省略）：
{"action":"...", "title":"歌名", "artist":"歌手", "album":"专辑", "keyword":"关键词",
 "kind":"audio" 或 "video", "favorites": true/false, "unplayed": true, "limit": 数字,
 "sort":"recent" 或 "mostPlayed" 或 "leastPlayed" 或 "library",
 "minMinutes": 数字, "maxMinutes": 数字, "playlistName":"歌单名",
 "playSelection": true/false, "chartKind":"hot" 或 "fresh" 或 "rising",
 "minutes": 数字, "hours": 数字, "songs": 数字, "cancel": true/false,
 "finishCurrentSong": true/false, "traditional": true/false,
 "reply":"给用户的一句话（动作是 reject 或带副作用的动作时必填）"}''';

  static const _rules = '''
规则：不确定就返回 reject，不要编造歌名；limit 不超过 50；不要把「下载」当成播放。
媒体库只有歌名、歌手、专辑、时长、收藏、播放次数等字段，没有曲风、心情、语种标签；
遇到「推荐」「相似」「适合下雨天」这类请求，返回 reject 并说明只能按已有字段筛选。
用户说「放/听/来点某歌手的歌」时，用 action=play、artist=歌手，playSelection=true。''';

  /// 多轮循环使用的提示词：额外列出可自动执行的只读工具，并约定三种出口。
  ///
  /// 工具清单由注册表生成，新增工具不需要改这里。
  static String buildDecisionPrompt(List<Map<String, Object?>> tools) => '''
$_role
你可以先调用只读工具查看媒体库和播放状态，再决定下一步；只有工具返回的事实才能当作依据。
$_actionCatalog
$_fieldCatalog
可自动执行的只读工具（每次运行最多调用 4 次）：
${tools.isEmpty ? '（无）' : const JsonEncoder.withIndent('  ').convert(tools)}
输出协议（三选一，不要混用）：
1. 需要看数据：{"type":"tool","tool":"工具名","args":{...}}
2. 可以直接回答，或需要用户补充信息：{"type":"answer","text":"给用户的话"}
3. 要执行播放器动作：{"type":"action", ...上面 action 字段...}
$_rules
信息不足时先用工具查或返回 answer 追问，不要猜歌名。
工具报错时不要原样重试同一个调用，换个条件或直接说明原因。''';

  /// 解析多轮循环里的一轮输出。
  ///
  /// 认不出协议时返回 [AgentDecisionInvalid]，由循环决定是否让模型修正一次；
  /// 这里不抛异常，也不直接退回关键词解析。
  AgentDecision parseDecision(Map<String, Object?> raw) {
    final type = '${raw['type'] ?? ''}'.trim().toLowerCase();
    switch (type) {
      case 'tool':
        final name = _text(raw['tool']) ?? _text(raw['name']);
        if (name == null) {
          return const AgentDecision.invalid('type=tool 时缺少 tool 字段。');
        }
        final args = raw['args'];
        if (args is String) {
          try {
            final decoded = jsonDecode(args);
            if (decoded is! Map) {
              return const AgentDecision.invalid('args 必须是 JSON 对象。');
            }
            return AgentDecision.tool(name, decoded.cast<String, Object?>());
          } on FormatException {
            return const AgentDecision.invalid('args 不是合法的 JSON。');
          }
        }
        if (args != null && args is! Map) {
          return const AgentDecision.invalid('args 必须是 JSON 对象。');
        }
        return AgentDecision.tool(
          name,
          (args as Map?)?.cast<String, Object?>() ?? const <String, Object?>{},
        );
      case 'answer':
      case 'clarify':
        final text = _longText(raw['text']) ?? _longText(raw['reply']);
        if (text == null) return const AgentDecision.invalid('缺少 text 字段。');
        return AgentDecision.answer(text);
      case 'reject':
        return AgentDecision.answer(_longText(raw['reply']) ?? '这条指令暂时无法执行。');
    }
    final command = _toCommand(raw, '');
    if (command == null) {
      return const AgentDecision.invalid('无法识别的动作，请按输出协议返回 type 字段。');
    }
    return AgentDecision.command(command);
  }

  AgentAiCommand? _toCommand(Map<String, Object?> raw, String input) {
    final action = '${raw['action'] ?? ''}'.trim().toLowerCase();
    final replyText = _text(raw['reply']);
    final playlistName = _text(raw['playlistName']);
    switch (action) {
      case 'reject':
        return AgentAiCommand.reject(replyText ?? '这条指令暂时无法执行。');
      case 'open_charts':
        return AgentAiCommand.side(
          AgentOpenCharts(kind: _chartKind(raw['chartKind'])),
          reply: replyText ?? '已打开每日榜单。',
        );
      case 'sleep_timer':
        final minutes = _looseInt(raw['minutes']);
        final hours = _looseInt(raw['hours']);
        final songs = _looseInt(raw['songs']);
        final cancel = raw['cancel'] == true;
        if (!cancel && minutes == null && hours == null && songs == null) {
          return null;
        }
        return AgentAiCommand.side(
          AgentToolCall('sleep_timer', args: <String, Object?>{
            'cancel': cancel,
            if (minutes != null) 'minutes': minutes,
            if (hours != null) 'hours': hours,
            if (songs != null) 'songs': songs,
            'finishCurrentSong': raw['finishCurrentSong'] == true,
          }),
          reply: replyText,
        );
      case 'change_cover':
      case 'lyrics_script':
      case 'calibrate_lyrics':
      case 'find_mv':
      case 'download_mv':
      case 'play_mv':
        return AgentAiCommand.side(
          AgentToolCall(action, args: <String, Object?>{
            if (_text(raw['title']) != null) 'title': _text(raw['title']),
            if (_text(raw['artist']) != null) 'artist': _text(raw['artist']),
            if (action == 'lyrics_script')
              'traditional': raw['traditional'] != false,
          }),
          reply: replyText,
        );
      case 'app_version':
      case 'upgrade_app':
      case 'upgrade_mv_quality':
        return AgentAiCommand.side(
          AgentToolCall(action, args: <String, Object?>{
            if (_text(raw['title']) != null) 'title': _text(raw['title']),
            if (_text(raw['artist']) != null) 'artist': _text(raw['artist']),
          }),
          reply: replyText,
        );
      case 'batch_download_mv':
        return AgentAiCommand.side(
          AgentToolCall('batch_download_mv', args: <String, Object?>{
            if (_text(raw['scope']) != null) 'scope': _text(raw['scope']),
            if (_looseInt(raw['limit']) case final limit?) 'limit': limit,
          }),
          reply: replyText,
        );
      case 'search_device_files':
        final keyword = _text(raw['keyword']) ?? _text(raw['title']);
        if (keyword == null) return null;
        return AgentAiCommand.side(
          AgentToolCall('search_device_files', args: {'keyword': keyword}),
          reply: replyText,
        );
      case 'download_online':
        final title = _text(raw['title']);
        if (title == null) return null;
        return AgentAiCommand.side(
          AgentDownloadOnline(title: title, artist: _text(raw['artist']) ?? ''),
          reply: replyText ?? '正在下载「$title」。',
        );
    }
    final mapped = _actions[action];
    if (mapped == null) return null;
    final query = _queryFrom(raw);
    if (mapped == AgentAction.addToPlaylist ||
        mapped == AgentAction.createPlaylist) {
      if (playlistName == null) return null;
    }
    return AgentAiCommand.intent(
      AgentIntent(
        mapped,
        query: query,
        playlistName: mapped == AgentAction.createPlaylist ||
                mapped == AgentAction.addToPlaylist
            ? playlistName
            : null,
        playSelection: mapped == AgentAction.play &&
            (raw['playSelection'] == true ||
                query.hasExplicitLimit ||
                (query.title == null &&
                    (query.artist != null ||
                        query.keyword != null ||
                        query.album != null))),
      ),
      reply: replyText,
    );
  }

  static const _actions = <String, AgentAction>{
    'search': AgentAction.search,
    'play': AgentAction.play,
    'pause': AgentAction.pause,
    'resume': AgentAction.resume,
    'append_queue': AgentAction.appendQueue,
    'create_playlist': AgentAction.createPlaylist,
    'add_to_playlist': AgentAction.addToPlaylist,
    'continue_video': AgentAction.continueVideo,
  };

  /// 模型偶尔把数字写成「15分钟」「五首」，放宽解析，避免整条指令被丢弃。
  int? _looseInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.round();
    final text = '${value ?? ''}'.trim();
    if (text.isEmpty) return null;
    final digits = RegExp(r'\d{1,4}').firstMatch(text);
    if (digits != null) return int.tryParse(digits.group(0)!);
    const table = <String, int>{
      '一': 1,
      '两': 2,
      '二': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
      '十': 10,
      '半': 30,
    };
    if (text.length == 1) return table[text];
    if (text.startsWith('十') && text.length == 2) {
      return 10 + (table[text[1]] ?? 0);
    }
    if (text.length == 2 && text[1] == '十') return (table[text[0]] ?? 0) * 10;
    if (text.length == 3 && text[1] == '十') {
      return (table[text[0]] ?? 0) * 10 + (table[text[2]] ?? 0);
    }
    return null;
  }

  AgentQuery _queryFrom(Map<String, Object?> raw) {
    final kind = switch ('${raw['kind'] ?? ''}') {
      'audio' => MediaKind.audio,
      'video' => MediaKind.video,
      _ => null,
    };
    final favorites = raw['favorites'];
    final sort = switch ('${raw['sort'] ?? ''}') {
      'recent' => AgentQuerySort.recentlyAdded,
      'mostPlayed' => AgentQuerySort.mostPlayed,
      'leastPlayed' => AgentQuerySort.leastPlayed,
      'library' => AgentQuerySort.libraryOrder,
      _ => AgentQuerySort.libraryOrder,
    };
    final limit = _int(raw['limit']);
    final minMinutes = _int(raw['minMinutes']);
    final maxMinutes = _int(raw['maxMinutes']);
    return AgentQuery(
      keyword: _text(raw['keyword']),
      title: _text(raw['title']),
      artist: _text(raw['artist']),
      album: _text(raw['album']),
      kind: kind,
      favoriteFilter: favorites is bool
          ? favorites
              ? AgentFavoriteFilter.favorite
              : AgentFavoriteFilter.notFavorite
          : AgentFavoriteFilter.any,
      unplayedOnly: raw['unplayed'] == true,
      minimumDuration:
          minMinutes == null ? null : Duration(minutes: minMinutes),
      maximumDuration:
          maxMinutes == null ? null : Duration(minutes: maxMinutes),
      sort: sort,
      limit: limit == null ? AgentQuery.maxResults : limit.clamp(1, 50),
      hasExplicitLimit: limit != null,
    );
  }

  static String? _text(Object? value) {
    if (value is! String) return null;
    final text = value.trim();
    if (text.isEmpty || text.length > 120) return null;
    return text;
  }

  /// 回答正文可能比字段长，单独放宽到 400 个字符。
  static String? _longText(Object? value) {
    if (value is! String) return null;
    final text = value.trim();
    if (text.isEmpty || text.length > 400) return null;
    return text;
  }

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  static ChartKindFilter? _chartKind(Object? value) => switch ('$value') {
        'hot' => ChartKindFilter.hot,
        'fresh' => ChartKindFilter.fresh,
        'rising' => ChartKindFilter.rising,
        _ => null,
      };
}
