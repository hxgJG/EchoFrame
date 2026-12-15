import 'package:flutter/foundation.dart';

import '../app/app_state.dart';
import '../core/ai/ai_client.dart';
import '../core/backup/portable_backup_format.dart';
import '../core/models/media_item.dart';
import '../core/models/playlist.dart';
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
