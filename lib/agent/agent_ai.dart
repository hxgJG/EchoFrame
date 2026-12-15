/// 把自然语言指令交给内置大模型解析成播放器动作。
///
/// 规则解析器（AgentQueryParser）只认识固定的句式；开启智能辅助后，这里用
/// 一次结构化调用理解更自由的说法，并支持「打开榜单」「在线下载」这类
/// 规则解析器没有的动作。模型不可用或输出不合法时返回 null，交给规则解析。
library;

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

class AgentDownloadOnline extends AgentSideAction {
  const AgentDownloadOnline({required this.title, this.artist = ''});

  final String title;
  final String artist;
}

/// 榜单类型，和界面上的四个视图对应。
enum ChartKindFilter { hot, fresh, rising }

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

  static const _system = '''
你是「忆光」音乐播放器的指令解析器。把用户的一句话解析成一个 JSON 对象，只输出 JSON，不要解释。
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
- reject：无法执行
输出字段（用不到的省略）：
{"action":"...", "title":"歌名", "artist":"歌手", "album":"专辑", "keyword":"关键词",
 "kind":"audio" 或 "video", "favorites": true/false, "unplayed": true, "limit": 数字,
 "sort":"recent" 或 "mostPlayed" 或 "leastPlayed" 或 "library",
 "minMinutes": 数字, "maxMinutes": 数字, "playlistName":"歌单名",
 "playSelection": true/false, "chartKind":"hot" 或 "fresh" 或 "rising",
 "reply":"给用户的一句话（动作是 reject 或 open_charts/download_online 时必填）"}
规则：不确定就返回 reject，不要编造歌名；limit 不超过 50；不要把「下载」当成播放。
媒体库只有歌名、歌手、专辑、时长、收藏、播放次数等字段，没有曲风、心情、语种标签；
遇到「推荐」「相似」「适合下雨天」这类请求，返回 reject 并说明只能按已有字段筛选。
用户说「放/听/来点某歌手的歌」时，用 action=play、artist=歌手，playSelection=true。''';

  /// 返回 null 表示模型不可用或输出不合法，应由规则解析器处理。
  Future<AgentAiCommand?> parse(
    String input, {
    required int audioCount,
    required int videoCount,
    String? playlistHint,
    bool hasPreviousQuery = false,
    String? currentTitle,
    bool playing = false,
    String? previousReply,
  }) async {
    final text = input.trim();
    if (text.isEmpty || text.length > 240) return null;
    final reply = await client.completeJson(_system, <String, Object?>{
      'input': text,
      'library': {'audio': audioCount, 'video': videoCount},
      if (playlistHint != null) 'playlistHint': playlistHint,
      'hasPreviousQuery': hasPreviousQuery,
      if (currentTitle != null)
        'nowPlaying': {'title': currentTitle, 'playing': playing},
      if (previousReply != null) 'previousReply': previousReply,
      'answer': '{"action":"...", ...}', // 提醒模型只输出一个对象
    });
    if (reply == null) return null;
    return _toCommand(reply, text);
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
