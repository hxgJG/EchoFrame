import 'package:flutter/foundation.dart';
import 'package:music_downloader/music_downloader.dart'
    show KugouMvCatalog, NeteaseMvCatalog, QqMvCatalog;

import '../app/app_state.dart';
import '../core/ai/ai_client.dart';
import '../core/backup/portable_backup_format.dart';
import '../core/match/title_similarity.dart';
import '../core/models/media_item.dart';
import '../core/models/playlist.dart';
import '../platform/device_search/device_file_search.dart';
import 'agent_ai.dart';
import 'agent_query.dart';

class AgentReply {
  const AgentReply(
    this.text, {
    this.query,
    this.items = const [],
    this.plan,
    this.openVideo = false,
    this.selectionAction,
    this.selectionPlaylistName,
    this.sideAction,
  });

  final String text;
  final AgentQuery? query;
  final List<MediaItem> items;
  final AgentActionPlan? plan;
  final bool openVideo;
  final AgentAction? selectionAction;
  final String? selectionPlaylistName;

  /// 需要界面执行的一次性操作（打开榜单、在线下载）。
  final AgentSideAction? sideAction;
}

class AgentActionPlan {
  AgentActionPlan._({
    required this.action,
    required this.summary,
    required Iterable<MediaItem> items,
    this.playlistName,
    this.startPosition,
    Playlist? playlist,
    List<String>? queueIds,
    int? playbackRevision,
    AgentQuery? query,
    Iterable<MediaItem> playlistCandidates = const [],
  })  : items = List.unmodifiable(items),
        _playlist = playlist,
        _queueIds = queueIds,
        _playbackRevision = playbackRevision,
        _query = query,
        _playlistCandidates = List.unmodifiable(playlistCandidates);

  final AgentAction action;
  final String summary;
  final List<MediaItem> items;
  final String? playlistName;
  final Duration? startPosition;
  final Playlist? _playlist;
  final List<String>? _queueIds;
  final int? _playbackRevision;
  final AgentQuery? _query;
  final List<MediaItem> _playlistCandidates;
}

/// 只执行当前会话签发且仍待确认的动作。确认时按 ID 重新解析媒体。
class AgentSession {
  AgentSession(this._state);

  final LumioAppState _state;
  final _parser = const AgentQueryParser();
  AgentQuery? _previousQuery;
  AgentActionPlan? _pending;
  AgentReply? _candidates;

  AgentReply cancel({bool edit = false}) {
    _pending = null;
    return _restoreCandidates(AgentReply(edit ? '修改后重新发送。' : '已取消操作。'));
  }

  void clear() {
    _pending = null;
    _candidates = null;
    _previousQuery = null;
  }

  AgentReply _rememberCandidates(AgentReply reply) {
    _candidates = reply;
    return reply;
  }

  AgentReply _restoreCandidates(AgentReply reply) {
    final original = _candidates;
    if (original == null || reply.plan != null) return reply;
    final items = <MediaItem>[
      for (final candidate in original.items)
        if (_state.mediaForId(candidate.id) case final item?) item,
    ];
    final query = original.query;
    final activeVideo = query?.resumableOnly == true ? _activeVideo : null;
    return AgentReply(
      reply.text,
      query: query,
      items: query?.apply(items.where((item) => item.id != activeVideo?.id)) ??
          List.unmodifiable(items),
      openVideo: reply.openVideo,
      selectionAction: original.selectionAction,
      selectionPlaylistName: original.selectionPlaylistName,
    );
  }

  MediaItem? get _activeVideo {
    final item = _state.currentItem;
    return _state.isPlaying && item?.kind == MediaKind.video ? item : null;
  }

  /// 「换一份繁体/简体歌词」：先从在线曲库找对应版本，找不到再本地转换。
  Future<AgentReply?> convertLyricsScript(String input) async {
    final text = input.trim();
    final toTraditional = text.contains('繁体') || text.contains('繁體');
    final toSimplified = text.contains('简体') || text.contains('簡體');
    final mentionsLyrics = text.contains('歌词') || text.contains('歌詞');
    if ((!toTraditional && !toSimplified) || !mentionsLyrics) return null;
    final item = _songMentioned(text);
    if (item == null) {
      return const AgentReply('没找到要转换的歌曲。可以先播放那首歌，或说「把《东风破》的歌词换成繁体」。');
    }
    final message = await _state.swapOnlineLyrics(
      item.id,
      traditional: toTraditional,
    );
    return AgentReply(message);
  }

  /// 「下载这首的 MV」：下载入库并关联到歌曲。
  Future<AgentReply?> downloadMv(String input) async {
    final text = input.trim();
    if (!RegExp(r'(MV|mv|Mv)').hasMatch(text)) return null;
    if (!RegExp(r'(下载|下下来|保存|存下来)').hasMatch(text)) return null;
    final item = _songMentioned(text);
    if (item == null) {
      return const AgentReply('要下载哪首歌的 MV？先播放它，或说「下载《东风破》的 MV」。');
    }
    final message = await _state.downloadMv(item);
    return AgentReply(message);
  }

  /// 「播放这首的 MV」：只播放已关联的 MV。
  AgentReply? playMv(String input) {
    final text = input.trim();
    if (!RegExp(r'(MV|mv|Mv)').hasMatch(text)) return null;
    if (!RegExp(r'(播放|看看|看一下|打开|放一下)').hasMatch(text)) return null;
    final item = _songMentioned(text);
    if (item == null) return const AgentReply('要播放哪首歌的 MV？先播放它，或说出歌名。');
    final videoId = item.mvVideoId;
    if (videoId == null) {
      return AgentReply('《${item.title}》还没有下载 MV。说「下载这首的 MV」我先下下来。');
    }
    final video = _state.mediaForId(videoId);
    if (video == null) {
      return AgentReply('《${item.title}》关联的 MV 已不在媒体库里，可以重新说「下载这首的 MV」。');
    }
    _state.play(video);
    return AgentReply('正在播放《${item.title}》的 MV。');
  }

  /// 「这首歌有 MV 吗」：检索 MV 并列出候选，不做下载。
  Future<AgentReply?> findMv(String input) async {
    final text = input.trim();
    final mentionsMv = RegExp(r'(MV|mv|Mv|音乐录影|录影带|官方视频)').hasMatch(text);
    if (!mentionsMv) return null;
    if (RegExp(r'(下载|下下来|保存|存下来|换|重新)').hasMatch(text)) return null;
    final item = _songMentioned(text);
    final query = item == null
        ? _deviceKeyword(text)
        : '${item.title} ${item.artist}'.trim();
    if (query == null || query.isEmpty) {
      return const AgentReply('想查哪首歌的 MV？说「《东风破》有 MV 吗」这样就行。');
    }
    final title = item?.title ?? query;
    if (item?.mvVideoId != null) {
      final video = _state.mediaForId(item!.mvVideoId!);
      if (video != null) {
        return AgentReply(
            '《${item.title}》的 MV 已经在库里（${video.resolution ?? '已下载'}），'
            '说「播放这首的 MV」就能看。');
      }
    }
    // 三家一起查，按名称+歌手过滤后合并去重。
    final results = await Future.wait(<Future<
        List<
            ({String name, String artist, Duration duration, String source})>>>[
      _searchQqMv(query, title, item),
      _searchNeteaseMv(query, title, item),
      _searchKugouMv(query, title, item),
    ]);
    final seen = <String>{};
    final merged =
        <({String name, String artist, Duration duration, String source})>[];
    for (final list in results) {
      for (final mv in list) {
        final key = '${mv.name}.${mv.duration.inSeconds ~/ 3}';
        if (!seen.add(key)) continue;
        merged.add(mv);
      }
    }
    if (merged.isEmpty) {
      return AgentReply('QQ 音乐、网易云、酷狗都没有找到「$title」的 MV。');
    }
    final lines = <String>[];
    for (var index = 0; index < merged.length && index < 6; index++) {
      final mv = merged[index];
      final seconds = mv.duration.inSeconds;
      final length = mv.duration <= Duration.zero
          ? ''
          : ' · ${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
      lines.add('${index + 1}. ${mv.name} · ${mv.artist}$length（${mv.source}）');
    }
    return AgentReply(
        '找到 ${merged.length} 个「$title」的 MV：\n${lines.join('\n')}\n'
        '说「下载这首的 MV」我会取三家最高的清晰度（优先 720p 以上）。');
  }

  Future<List<({String name, String artist, Duration duration, String source})>>
      _searchQqMv(String query, String title, MediaItem? item) async {
    final catalog = QqMvCatalog();
    try {
      final hits = await catalog.search(query);
      return [
        for (final mv in hits)
          if (titlesMatch(mv.name, title) && _artistLike(mv.artist, item))
            (
              name: mv.name,
              artist: mv.artist,
              duration: mv.duration,
              source: 'QQ 音乐'
            ),
      ];
    } on Object {
      return const [];
    } finally {
      catalog.close();
    }
  }

  Future<List<({String name, String artist, Duration duration, String source})>>
      _searchNeteaseMv(String query, String title, MediaItem? item) async {
    final catalog = NeteaseMvCatalog();
    try {
      final hits = await catalog.search(query);
      return [
        for (final mv in hits)
          if (titlesMatch(mv.name, title) && _artistLike(mv.artist, item))
            (
              name: mv.name,
              artist: mv.artist,
              duration: mv.duration,
              source: '网易云音乐'
            ),
      ];
    } on Object {
      return const [];
    } finally {
      catalog.close();
    }
  }

  Future<List<({String name, String artist, Duration duration, String source})>>
      _searchKugouMv(String query, String title, MediaItem? item) async {
    final catalog = KugouMvCatalog();
    try {
      final hits = await catalog.search(query);
      return [
        for (final mv in hits)
          if (titlesMatch(mv.name, title) && _artistLike(mv.singer, item))
            (
              name: mv.name,
              artist: mv.singer,
              duration: mv.duration,
              source: '酷狗音乐'
            ),
      ];
    } on Object {
      return const [];
    } finally {
      catalog.close();
    }
  }

  bool _artistLike(String artist, MediaItem? item) {
    if (item == null) return true;
    final songArtist = item.artist.trim();
    if (songArtist.isEmpty || songArtist.startsWith('未知')) return true;
    return artist.contains(songArtist) || songArtist.contains(artist);
  }

  /// 识别「批量找 MV」：返回要处理的歌曲；不是这类指令时返回 null。
  List<MediaItem>? batchMvSongs(String input) {
    final text = input.trim();
    if (!RegExp(r'(MV|mv|Mv)').hasMatch(text)) return null;
    final batch = RegExp(r'(批量|都|全部|每首|挨个|一起|这些|这几首|若干)').hasMatch(text) ||
        RegExp(r'\d+\s*首').hasMatch(text);
    if (!batch) return null;
    final limitMatch = RegExp(r'(\d+)\s*首').firstMatch(text);
    final limit = (int.tryParse(limitMatch?.group(1) ?? '') ?? 5).clamp(1, 8);
    var pool = _state.queueItems
        .where((item) => item.kind == MediaKind.audio)
        .toList();
    if (pool.isEmpty || RegExp(r'最近|新加|添加|收藏').hasMatch(text)) {
      pool = _state.audioItems.toList();
    }
    return pool
        .where((song) => song.mvVideoId == null)
        .take(limit)
        .toList(growable: false);
  }

  Future<String> runBatchMv(List<MediaItem> songs,
      {void Function(String message)? onProgress}) {
    return _state.findMvForSongs(songs, onProgress: onProgress);
  }

  /// 「换成更清晰的 MV」：已有 MV 且存在更高清晰度时替换。
  Future<AgentReply?> upgradeMv(String input) async {
    final text = input.trim();
    if (!RegExp(r'(MV|mv|Mv)').hasMatch(text)) return null;
    final wants = RegExp(r'(更清晰|更清|高清|超清|升级|替换|换个|换成|重新下载)').hasMatch(text);
    if (!wants) return null;
    final item = _songMentioned(text);
    if (item == null) {
      return const AgentReply('要换哪首歌的 MV？先播放它，或说「把《东风破》的 MV 换成更清晰的」。');
    }
    final message = await _state.upgradeMv(item);
    return AgentReply(message);
  }

  /// 「回到歌曲」：当前在放 MV 时切回对应的歌曲。
  AgentReply? backToSong(String input) {
    final text = input.trim();
    if (!RegExp(r'(回到|返回|切回).{0,4}(歌曲|原曲|歌)').hasMatch(text)) return null;
    final current = _state.currentItem;
    final audioId = current?.mvForAudioId;
    if (audioId == null) return null;
    final song = _state.mediaForId(audioId);
    if (song == null) {
      return const AgentReply('对应的歌曲已经不在库里了。');
    }
    _state.play(song);
    return AgentReply('已回到《${song.title}》。');
  }

  /// 「当前版本」：回答忆光自身的安装版本。
  Future<AgentReply?> currentVersion(String input) async {
    final text = input.trim();
    if (!RegExp(r'版本').hasMatch(text)) return null;
    if (RegExp(r'(升级|更新|升到|更新到)').hasMatch(text)) return null;
    // 问的是歌曲/专辑/文件的版本时不抢答。
    if (RegExp(r'(歌|专辑|MV|mv|视频|文件|榜单)').hasMatch(text)) return null;
    final asks =
        RegExp(r'(当前|现在|这个|我的|软件|应用|App|app|忆光)?\s*版本').hasMatch(text) ||
            RegExp(r'(什么版本|哪个版本|版本是多少|版本号)').hasMatch(text);
    if (!asks) return null;
    return AgentReply(await _state.describeCurrentVersion());
  }

  /// 「升级到最新版本」：检查、下载并交给系统安装。
  Future<AgentReply?> upgradeApp(String input) async {
    final text = input.trim();
    if (RegExp(r'(歌词|封面|媒体库|榜单|缩略图)').hasMatch(text)) return null;
    final wants = RegExp(r'(升级|更新|升到|更新到).{0,10}(版本|软件|应用|App|app|忆光|最新)')
            .hasMatch(text) ||
        RegExp(r'(检查|看看|有没有).{0,6}更新').hasMatch(text) ||
        RegExp(r'最新版本').hasMatch(text);
    if (!wants) return null;
    final message = await _state.upgradeToLatest();
    return AgentReply(message);
  }

  /// 「换一个封面」：联网找一张与当前不同的专辑封面并应用。
  Future<AgentReply?> changeCover(String input) async {
    final text = input.trim();
    final wants = RegExp(r'(换|更换|替换|重新).{0,12}封面').hasMatch(text) ||
        RegExp(r'封面.{0,8}(换|替换|不好看|不喜欢)').hasMatch(text);
    if (!wants) return null;
    final item = _songMentioned(text);
    if (item == null) {
      return const AgentReply('没找到要换封面的歌曲。可以先播放它，或说「换掉《东风破》的封面」。');
    }
    final message = await _state.changeArtwork(item.id);
    return AgentReply(message);
  }

  /// 「校正/校准歌词」：定位歌曲后交给界面打开校正面板。
  Future<AgentReply?> calibrateLyrics(String input) async {
    final text = input.trim();
    if (!RegExp(r'(校正|校准|对齐).{0,6}歌词').hasMatch(text)) return null;
    final item = _songMentioned(text);
    if (item == null) {
      return const AgentReply('没找到要校正的歌曲。可以先播放那首歌，或说出歌名，例如「校正《东风破》的歌词」。');
    }
    if (item.lyrics.isEmpty) {
      return AgentReply('《${item.title}》还没有歌词，先下载或导入歌词再校正。');
    }
    final generated = await _state.ensureLyricsTimeline(item.id);
    final note = generated ? '歌词原本没有时间轴，已按时长生成初稿；' : '';
    return AgentReply('$note已打开《${item.title}》的歌词校正。',
        sideAction: AgentCalibrateLyrics(mediaId: item.id, title: item.title));
  }

  /// 从一句话里定位歌曲：优先书名号内容，其次当前播放的音乐。
  MediaItem? _songMentioned(String text) {
    final quoted = RegExp(r'[《「"“]([^》」"”]{1,60})[》」"”]').firstMatch(text);
    final name = quoted?.group(1)?.trim();
    if (name != null && name.isNotEmpty) {
      for (final item in _state.audioItems) {
        if (item.title.contains(name) || name.contains(item.title)) return item;
      }
      return null;
    }
    final current = _state.currentItem;
    return current != null && current.kind == MediaKind.audio ? current : null;
  }

  /// 匹配「这台设备上有没有 XXX」这类请求；不是这类请求时返回 null。
  static final _deviceScope =
      RegExp(r'(?:这台设备|本机|当前设备|这个设备|这台电脑|这个电脑|电脑上|手机上|平板上|设备上|硬盘里)');

  Future<AgentReply?> searchDeviceFiles(String input) async {
    final text = input.trim();
    if (text.isEmpty || !_deviceScope.hasMatch(text)) return null;
    final keyword = _deviceKeyword(text);
    if (keyword == null) return null;
    if (!DeviceFileSearch.supported) {
      return const AgentReply('当前平台暂不支持搜索设备文件。');
    }
    final hits = await DeviceFileSearch.search(keyword);
    if (hits.isEmpty) {
      return AgentReply('这台设备上没有找到和「$keyword」相关的音频或视频。\n'
          '我查的是忆光已授权的媒体文件夹和它自己的下载目录；系统里其他位置需要你先把这些文件夹添加为媒体来源。');
    }
    final known = <String>{
      for (final item in _state.audioItems.followedBy(_state.videoItems))
        item.path,
    };
    final lines = <String>[];
    for (var index = 0; index < hits.length && index < 10; index++) {
      final hit = hits[index];
      final suffix = known.contains(hit.path) ? '（已在音乐库）' : '';
      lines.add('${index + 1}. ${hit.name}$suffix\n   位置：${hit.folder}');
    }
    final more = hits.length > 10 ? '\n只显示前 10 个。' : '';
    return AgentReply('这台设备上找到 ${hits.length} 个相关的${hits.first.kindLabel}文件：\n'
        '${lines.join('\n')}$more');
  }

  /// 从一句话里取出要搜的文件名：优先引号内容，否则去掉口令词。
  String? _deviceKeyword(String text) {
    final quoted = RegExp(r'[《「"“]([^》」"”]{1,60})[》」"”]').firstMatch(text);
    if (quoted != null) {
      final value = quoted.group(1)!.trim();
      if (value.isNotEmpty) return value;
    }
    final value = text
        .replaceAll(_deviceScope, ' ')
        .replaceAll(
            RegExp(r'(帮我|请|麻烦|给我|能|可以|一下|找找|找|搜索|搜|查询|查|看看|看|'
                r'有没有|有|没有|在|的)'),
            ' ')
        .replaceAll(
            RegExp(r'(这首歌|这个文件|这个视频|歌曲|歌|文件|视频|音频|吗|呢|？|\?|。|！|!)'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (value.isEmpty || value.length > 60) return null;
    return value;
  }

  AgentReply submit(String input) {
    _pending = null;
    if (_ruleSideAction(input) case final side?) return side;
    final parsed = _parser.parse(input, previousQuery: _previousQuery);
    final intent = parsed.intent;
    if (intent == null) {
      return _restoreCandidates(AgentReply(parsed.message ?? '请试试页面上的示例。'));
    }
    return _runIntent(intent);
  }

  /// 不依赖模型也能执行的固定说法：打开榜单、在线下载。
  static final _charts =
      RegExp(r'^(?:打开|看看|查看|来)?\s*(?:一下)?\s*(?:今天|今日|每日)?\s*的?\s*'
          r'(热歌榜|新歌榜|飙升榜|榜单|排行榜)');
  static final _download =
      RegExp(r'^(?:帮我|请|给我|麻烦)?\s*(?:下载|下)\s*(?:一下|一首|歌曲)?\s*(.+)$');

  AgentReply? _ruleSideAction(String input) {
    final text = input.trim().replaceFirst(RegExp(r'[。！!]+$'), '');
    final charts = _charts.firstMatch(text);
    if (charts != null) {
      return const AgentReply('已打开每日榜单。', sideAction: AgentOpenCharts());
    }
    final download = _download.firstMatch(text);
    if (download != null) {
      final rest = download.group(1)!.trim();
      String title;
      String artist = '';
      final quoted = RegExp(r'《([^》]+)》\s*(.*)').firstMatch(rest);
      if (quoted != null) {
        title = quoted.group(1)!.trim();
        artist = quoted.group(2)!.trim();
      } else {
        final parts = rest
            .split(RegExp(r'[\s，,、]+'))
            .where((part) => part.isNotEmpty)
            .toList();
        if (parts.isEmpty) return null;
        title = parts.first;
        artist = parts.skip(1).join(' ').trim();
      }
      if (title.isEmpty) return null;
      return AgentReply('正在下载「$title」。',
          sideAction: AgentDownloadOnline(title: title, artist: artist));
    }
    return null;
  }

  /// 先交给内置大模型理解，失败时退回规则解析。
  Future<AgentReply> submitWithAi(String input, AiClient client) async {
    _pending = null;
    final command = await AgentAiParser(client).parse(
      input,
      audioCount: _state.audioItems.length,
      videoCount: _state.videoItems.length,
      hasPreviousQuery: _previousQuery != null,
      currentTitle: _state.currentItem?.title,
      playing: _state.isPlaying,
    );
    if (command == null) return submit(input);
    if (command.intent case final intent?) return _runIntent(intent);
    return AgentReply(command.reply ?? '这条指令暂时无法执行。', sideAction: command.side);
  }

  AgentReply _runIntent(AgentIntent intent) {
    _candidates = null;
    final action = intent.action;
    if (action == AgentAction.pause || action == AgentAction.resume) {
      return _previewPlaybackControl(action);
    }
    final query = intent.query;
    final activeVideo = query?.resumableOnly == true ? _activeVideo : null;
    final library = _state.audioItems.followedBy(_state.videoItems);
    final items =
        query?.apply(library.where((item) => item.id != activeVideo?.id)) ??
            const <MediaItem>[];
    if (query != null) {
      _previousQuery = query;
      if (items.isEmpty) {
        return _rememberCandidates(AgentReply(
          activeVideo == null
              ? '没有找到符合条件的媒体。可继续调整筛选条件。'
              : '「${activeVideo.title}」正在播放，没有其他符合条件的视频可续播。',
          query: query,
        ));
      }
    }
    switch (action) {
      case AgentAction.search:
        return _rememberCandidates(
            AgentReply('找到 ${items.length} 项。', query: query, items: items));
      case AgentAction.continueVideo:
        return _rememberCandidates(AgentReply(
          activeVideo == null
              ? '请选择要续播的视频。'
              : '「${activeVideo.title}」正在播放。请选择其他要续播的视频。',
          query: query,
          items: items,
          selectionAction: action,
        ));
      case AgentAction.play:
        if (!intent.playSelection && items.length != 1) {
          return _rememberCandidates(AgentReply(
            '找到 ${items.length} 个候选，请选择要播放的一项。',
            query: query,
            items: items,
            selectionAction: action,
          ));
        }
        return preview(action, items,
            replaceQueue: intent.playSelection, query: query);
      case AgentAction.appendQueue:
      case AgentAction.createPlaylist:
      case AgentAction.addToPlaylist:
        if (query?.title != null && items.length != 1) {
          return _rememberCandidates(AgentReply(
            '找到 ${items.length} 个同名候选，请选择要操作的一项。',
            query: query,
            items: items,
            selectionAction: action,
            selectionPlaylistName: intent.playlistName,
          ));
        }
        return preview(action, items,
            playlistName: intent.playlistName, query: query);
      case AgentAction.pause:
      case AgentAction.resume:
        throw StateError('Playback control already handled');
    }
  }

  static bool isAvailable(MediaItem item) =>
      item.sourceId != portableMediaSource &&
      item.availability == 'available' &&
      item.path.isNotEmpty;

  AgentReply preview(
    AgentAction action,
    Iterable<MediaItem> candidates, {
    String? playlistName,
    bool replaceQueue = false,
    AgentQuery? query,
  }) {
    _pending = null;
    return _restoreCandidates(_buildPreview(action, candidates,
        playlistName: playlistName, replaceQueue: replaceQueue, query: query));
  }

  AgentReply _buildPreview(
    AgentAction action,
    Iterable<MediaItem> candidates, {
    String? playlistName,
    bool replaceQueue = false,
    AgentQuery? query,
    String confirmationText = '请核对以下操作。',
  }) {
    final selected = {for (final item in candidates) item.id: item};
    if (query?.hasTitleAndQuantity == true &&
        (replaceQueue || selected.length != 1)) {
      return const AgentReply('按标题限制数量后，请明确选择一项媒体。');
    }
    final items = [
      for (final id in selected.keys)
        if (_state.mediaForId(id) case final item? when isAvailable(item)) item,
    ];
    final unavailable = selected.length - items.length;
    if (unavailable > 0 &&
        (action != AgentAction.addToPlaylist || items.isEmpty)) {
      return AgentReply('有 $unavailable 项媒体已不可用，请重新查询或选择。', query: query);
    }
    if (items.isEmpty && action != AgentAction.createPlaylist) {
      return AgentReply('请选择可用的媒体。', query: query);
    }
    Playlist? playlist;
    List<String>? queueIds;
    Duration? startPosition;
    var plannedAction = action;
    late final String summary;
    final name = playlistName?.trim();
    switch (action) {
      case AgentAction.play:
        if (replaceQueue) {
          if (items.any((item) => item.kind != items.first.kind)) {
            return AgentReply('请先筛选为歌曲或视频，再播放整组媒体。',
                query: query, items: items);
          }
          queueIds = _state.queueItems.map((item) => item.id).toList();
          summary =
              '从「${items.first.title}」开始播放。移除原队列中的 ${queueIds.length} 项，加入余下 ${items.length - 1} 项。';
        } else {
          if (items.length != 1) return const AgentReply('请选择一项媒体。');
          summary = '播放「${items.single.title}」。';
        }
      case AgentAction.continueVideo:
        if (items.length != 1) return const AgentReply('请选择一个视频。');
        final item = items.single;
        if (_activeVideo?.id == item.id) {
          return AgentReply('「${item.title}」正在播放，无需续播。');
        }
        if (!const AgentQuery(resumableOnly: true)
            .apply(items)
            .contains(item)) {
          return const AgentReply('这个视频没有可用的续播点，请重新查询。');
        }
        startPosition = item.lastPosition;
        summary = '从 ${formatDuration(startPosition)} 续播「${item.title}」。';
      case AgentAction.appendQueue:
        summary = '将 ${items.length} 项媒体追加到队列末尾。';
      case AgentAction.createPlaylist:
      case AgentAction.addToPlaylist:
        if (name == null || name.isEmpty || name.length > 80) {
          return const AgentReply('请提供 1 到 80 个字符的歌单名称。');
        }
        final matches = _playlistsNamed(name);
        if (action == AgentAction.createPlaylist) {
          if (matches.isNotEmpty)
            return const AgentReply('已有同名歌单，请换个名称或添加到已有歌单。');
          summary = '创建歌单「$name」，包含 ${items.length} 项媒体。';
        } else if (matches.isEmpty) {
          plannedAction = AgentAction.createPlaylist;
          summary = '歌单「$name」不存在。新建并加入 ${items.length} 项媒体。'
              '${unavailable > 0 ? '跳过 $unavailable 项不可用媒体。' : ''}';
        } else {
          if (matches.length > 1) {
            return AgentReply('有多个名为「$name」的歌单。请先在播放列表页面区分名称。');
          }
          playlist = matches.single;
          final existing = playlist.mediaIds.toSet();
          final before = items.length;
          items.removeWhere((item) => existing.contains(item.id));
          final duplicates = before - items.length;
          if (items.isEmpty) return AgentReply('这些可用媒体已在「${playlist.name}」中。');
          summary = '向「${playlist.name}」加入 ${items.length} 项媒体。'
              '${duplicates > 0 ? '跳过 $duplicates 项重复媒体。' : ''}'
              '${unavailable > 0 ? '跳过 $unavailable 项不可用媒体。' : ''}';
        }
      case AgentAction.search:
      case AgentAction.pause:
      case AgentAction.resume:
        return const AgentReply('此操作需要从对话中发起。');
    }
    final plan = AgentActionPlan._(
      action: plannedAction,
      summary: summary,
      items: items,
      playlistName: name,
      startPosition: startPosition,
      playlist: playlist,
      queueIds: queueIds,
      query: query,
      playlistCandidates:
          action == AgentAction.addToPlaylist ? selected.values : const [],
    );
    _pending = plan;
    return AgentReply(
      confirmationText,
      query: query,
      items: plan.items,
      plan: plan,
      selectionAction: _candidates?.selectionAction,
      selectionPlaylistName: _candidates?.selectionPlaylistName,
    );
  }

  AgentReply _previewPlaybackControl(AgentAction action) {
    final item = _state.currentItem;
    if (item == null || !isAvailable(item))
      return const AgentReply('当前没有可操作的媒体。');
    final pause = action == AgentAction.pause;
    if (_state.isPlaying != pause) {
      return AgentReply(pause ? '当前没有正在播放的媒体。' : '当前已在播放。');
    }
    final plan = AgentActionPlan._(
      action: action,
      summary: '${pause ? '暂停' : '恢复播放'}「${item.title}」。',
      items: [item],
      playbackRevision: _state.playbackStartRevision,
    );
    _pending = plan;
    return AgentReply('请核对以下操作。', plan: plan);
  }

  AgentReply confirm(AgentActionPlan plan) {
    if (!identical(_pending, plan)) {
      return _restoreCandidates(const AgentReply('此预览已失效，请重新发起请求。'));
    }
    _pending = null;
    return _restoreCandidates(_execute(plan));
  }

  AgentReply _execute(AgentActionPlan plan) {
    final items = <MediaItem>[];
    for (final previewed in plan.items) {
      final current = _state.mediaForId(previewed.id);
      if (current == null ||
          !isAvailable(current) ||
          current.title != previewed.title ||
          current.kind != previewed.kind ||
          current.path != previewed.path) {
        return const AgentReply('媒体已发生变化，请重新查询并确认。');
      }
      items.add(current);
    }
    final query = plan._query;
    if (query != null &&
        !query.resumableOnly &&
        query.apply(items).length != items.length) {
      return const AgentReply('预览中的媒体已不再符合筛选条件，请重新查询并确认。');
    }
    final ids = items.map((item) => item.id);
    final queueIds = plan._queueIds;
    final playlist = plan._playlist;
    final playlistName = plan.playlistName;
    final action = plan.action;
    switch (action) {
      case AgentAction.play:
        if (queueIds == null) {
          _state.play(items.single);
        } else {
          if (!listEquals(
              queueIds, _state.queueItems.map((item) => item.id).toList())) {
            return _buildPreview(action, items,
                replaceQueue: true,
                query: plan._query,
                confirmationText: '当前队列已变化，请核对后再次确认。');
          }
          _state.playAll(ids, replaceQueue: true);
        }
        return _playbackReply(items.first);
      case AgentAction.continueVideo:
        final item = items.single;
        if (_activeVideo?.id == item.id) {
          return AgentReply('「${item.title}」已经开始播放，无需续播。');
        }
        if (const AgentQuery(resumableOnly: true).apply(items).isEmpty) {
          return const AgentReply('这个视频没有可用的续播点，请重新选择。');
        }
        if (item.lastPosition != plan.startPosition) {
          return _buildPreview(action, items,
              query: plan._query, confirmationText: '续播点已更新，请核对时间后再次确认。');
        }
        _state.play(item, startPosition: plan.startPosition);
        return _playbackReply(item);
      case AgentAction.pause:
      case AgentAction.resume:
        final item = items.single;
        final pause = action == AgentAction.pause;
        if (_state.currentItem?.id != item.id ||
            _state.isPlaying != pause ||
            _state.playbackStartRevision != plan._playbackRevision) {
          return const AgentReply('当前播放状态已变化，请重新发起请求。');
        }
        _state.togglePlaying();
        return pause ? AgentReply('已暂停「${item.title}」。') : _playbackReply(item);
      case AgentAction.appendQueue:
        _state.addManyToQueue(ids);
        return AgentReply('已向队列追加 ${items.length} 项媒体。');
      case AgentAction.createPlaylist:
        if (playlistName == null || _playlistsNamed(playlistName).isNotEmpty) {
          return const AgentReply('歌单名称已被占用，请重新确认。');
        }
        final created = _state.createPlaylist(playlistName, mediaIds: ids);
        return created == null
            ? const AgentReply('未能创建歌单，请检查名称。')
            : AgentReply(
                '已创建「${created.name}」，包含 ${created.mediaIds.length} 项媒体。');
      case AgentAction.addToPlaylist:
        final matches = _playlistsNamed(playlistName!);
        if (matches.length != 1 || matches.single.id != playlist!.id) {
          return const AgentReply('目标歌单已发生变化，请重新发起请求。');
        }
        if (!listEquals(matches.single.mediaIds, playlist.mediaIds)) {
          return _buildPreview(action, plan._playlistCandidates,
              playlistName: playlistName,
              query: plan._query,
              confirmationText: '目标歌单内容已变化，请核对后再次确认。');
        }
        _state.addManyToPlaylist(playlist.id, ids);
        return AgentReply('已向「${playlist.name}」加入 ${items.length} 项媒体。');
      case AgentAction.search:
        return const AgentReply('查询无需确认。');
    }
  }

  List<Playlist> _playlistsNamed(String name) {
    final normalized = name.toLowerCase();
    return _state.playlists
        .where((playlist) => playlist.name.trim().toLowerCase() == normalized)
        .toList();
  }

  AgentReply _playbackReply(MediaItem item) => AgentReply(
        '已请求播放「${item.title}」。',
        openVideo: item.kind == MediaKind.video,
      );
}
