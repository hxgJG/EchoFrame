import 'package:flutter/material.dart';

import '../../agent/agent_ai.dart';
import '../../agent/agent_query.dart';
import '../../agent/agent_session.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../core/models/lumio_settings.dart';
import '../../core/models/media_item.dart';
import '../../shared/widgets/content_width.dart';
import '../music/now_playing_page.dart';
import 'home_mode_button.dart';

void openAssistant(BuildContext context, LumioAppState state) {
  final route = ModalRoute.of(context);
  if (state.settings.homeMode == HomeMode.agent &&
      route != null &&
      route.isFirst &&
      route.isCurrent) {
    state.selectSection(AppSection.home);
    return;
  }
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => ListenableBuilder(
      listenable: state,
      builder: (context, _) => AssistantPage(state: state),
    ),
  ));
}

class AssistantButton extends StatelessWidget {
  const AssistantButton({super.key, required this.state});

  final LumioAppState state;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: '忆光助手',
        onPressed: () => openAssistant(context, state),
        icon: const Icon(Icons.auto_awesome_outlined),
      );
}

class AssistantPage extends StatefulWidget {
  const AssistantPage({super.key, required this.state, this.isHome = false});

  final LumioAppState state;
  final bool isHome;

  @override
  State<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends State<AssistantPage> {
  static const _examples = [
    (Icons.music_note_outlined, '找最近添加的 10 首歌'),
    (Icons.favorite_border_rounded, '查找收藏的歌曲'),
    (Icons.leaderboard_outlined, '看看今天的热歌榜'),
    (Icons.download_rounded, '下载 晴天 周杰伦'),
  ];

  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _messages = <({String text, bool fromUser})>[];
  late final _session = AgentSession(widget.state);
  AgentReply? _reply;
  String _lastRequest = '';
  ({int revision, String id})? _playbackRequest;

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _recordReply(AgentReply reply) {
    if (_reply case final previous?) {
      _messages.add(
          (text: previous.plan?.summary ?? previous.text, fromUser: false));
    }
    _reply = reply;
    if (_messages.length > 40) {
      _messages.removeRange(0, _messages.length - 40);
    }
  }

  void _showReply(AgentReply reply) {
    setState(() => _recordReply(reply));
    _scrollToLatest();
  }

  void _scrollToLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _submit(String text) async {
    final request = text.trim();
    if (request.isEmpty) return;
    final client = widget.state.aiClient;
    final reply = client == null
        ? _session.submit(request)
        : await _session.submitWithAi(request, client);
    if (!mounted) return;
    setState(() {
      _recordReply(reply);
      _messages.add((text: request, fromUser: true));
      _lastRequest = request;
      _input.clear();
      _playbackRequest = null;
    });
    _focus.unfocus();
    _scrollToLatest();
    if (reply.sideAction case final side?) await _runSideAction(side);
  }

  /// 执行助手解析出的一次性动作：打开榜单、在线下载。
  Future<void> _runSideAction(AgentSideAction action) async {
    final state = widget.state;
    switch (action) {
      case AgentOpenCharts():
        if (!widget.isHome && mounted) {
          await Navigator.of(context).maybePop();
        }
        state.selectSection(AppSection.charts);
      case AgentDownloadOnline(:final title, :final artist):
        _appendMessage('正在下载「$title」…');
        try {
          final item = await state.downloadOnlineSong(
            title,
            artist,
            onStatus: (message) => _appendMessage('$message · $title'),
          );
          if (!mounted) return;
          _appendMessage('已加入音乐库：${item.title}');
        } catch (error) {
          if (!mounted) return;
          _appendMessage(
              '下载失败：${error is FormatException ? error.message : error}');
        }
    }
  }

  void _appendMessage(String text) {
    if (!mounted) return;
    setState(() => _messages.add((text: text, fromUser: false)));
    _scrollToLatest();
  }

  void _cancel({bool edit = false}) {
    final reply = _session.cancel(edit: edit);
    _showReply(reply);
    if (edit) {
      _input.value = TextEditingValue(
        text: _lastRequest,
        selection: TextSelection.collapsed(offset: _lastRequest.length),
      );
      _focus.requestFocus();
    }
  }

  void _clear() {
    _session.clear();
    setState(() {
      _messages.clear();
      _reply = null;
      _lastRequest = '';
      _playbackRequest = null;
      _input.clear();
    });
  }

  void _confirm(AgentActionPlan plan) {
    final state = widget.state;
    final previousRevision = state.playbackStartRevision;
    final reply = _session.confirm(plan);
    final item = state.currentItem;
    if (state.playbackStartRevision != previousRevision && item != null) {
      _playbackRequest = (revision: state.playbackStartRevision, id: item.id);
    }
    _showReply(reply);
    if (reply.openVideo && state.playbackError == null) _openPlayer();
  }

  void _openPlayer() {
    Navigator.of(context).push(NowPlayingPage.route(widget.state));
  }

  @override
  Widget build(BuildContext context) {
    final reply = _reply;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isHome ? '智能体模式' : '忆光助手'),
        actions: [
          if (reply != null)
            IconButton(
              tooltip: '新会话',
              onPressed: _clear,
              icon: const Icon(Icons.add_comment_outlined),
            ),
          if (widget.isHome) HomeModeButton(state: widget.state),
        ],
      ),
      body: SafeArea(
        top: false,
        child: CenteredPageContent(
          maxWidth: 820,
          child: reply == null
              ? _buildWelcome(context)
              : _buildConversation(context, reply),
        ),
      ),
    );
  }

  Widget _buildWelcome(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final state = widget.state;
    final canAdd = state.platformCapabilities.supportsFileImport ||
        state.platformCapabilities.supportsFolderPicker;
    return LayoutBuilder(builder: (context, constraints) {
      const padding = EdgeInsets.symmetric(horizontal: 20, vertical: 20);
      return SingleChildScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: padding,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - padding.vertical)
                .clamp(0, double.infinity),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(15),
                    child: Image.asset('assets/branding/lumio_logo_128.png',
                        width: 52, height: 52),
                  ),
                ),
                const SizedBox(height: 14),
                Text('问忆光',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    )),
                const SizedBox(height: 8),
                Text(
                    state.aiClient == null
                        ? '查找本地音乐和视频，接续播放或整理歌单。'
                        : '查找本地音乐和视频，也能搜索下载在线歌曲、打开榜单。',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    )),
                const SizedBox(height: 8),
                Text(
                  state.aiClient == null
                      ? '开启 设置 → 智能辅助 后，支持「下载 晴天 周杰伦」「打开飙升榜」等更自由的说法。'
                      : '已接入智能辅助：可以直接说「下载 晴天 周杰伦」「打开飙升榜」，也可以描述得随意一些。',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 24),
                _buildComposer(context),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final (icon, example) in _examples)
                      ActionChip(
                        avatar: Icon(icon, size: 16),
                        label: Text(example),
                        onPressed: () => _submit(example),
                      ),
                  ],
                ),
                if (state.audioCount + state.videoCount == 0)
                  Center(
                    child: TextButton.icon(
                      onPressed: state.isScanningLibrary ||
                              state.isUpdatingMediaSources
                          ? null
                          : canAdd
                              ? state.addMediaSources
                              : state.scanMediaLibrary,
                      icon: const Icon(Icons.add_rounded),
                      label: Text(canAdd ? '添加本地媒体' : '扫描本地媒体'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    });
  }

  Widget _buildConversation(BuildContext context, AgentReply reply) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        Expanded(
          child: ListView(
            controller: _scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            children: [
              for (final message in _messages)
                Align(
                  alignment: message.fromUser
                      ? AlignmentDirectional.centerEnd
                      : AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: message.fromUser
                            ? colors.primaryContainer
                            : colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 9),
                        child: Text(message.text),
                      ),
                    ),
                  ),
                ),
              _buildReply(context, reply),
            ],
          ),
        ),
        if (_playbackRequest case final request?)
          ListenableBuilder(
            listenable: widget.state,
            builder: (context, _) {
              final state = widget.state;
              if (state.playbackStartRevision != request.revision ||
                  state.currentItem?.id != request.id) {
                return const SizedBox.shrink();
              }
              if (state.playbackError != null) {
                return const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  child: Text('播放失败，请检查本地媒体是否存在、可访问，并确认系统支持该格式。'),
                );
              }
              return TextButton.icon(
                onPressed: _openPlayer,
                icon: const Icon(Icons.play_circle_outline),
                label: const Text('打开播放器'),
              );
            },
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
          child: _buildComposer(context, inConversation: true),
        ),
      ],
    );
  }

  Widget _buildComposer(BuildContext context, {bool inConversation = false}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _input,
              focusNode: _focus,
              maxLength: 240,
              minLines: inConversation ? 1 : 2,
              maxLines: 3,
              textInputAction: TextInputAction.send,
              onSubmitted: _submit,
              decoration: InputDecoration(
                hintText: inConversation ? '继续提问或下达指令' : '想听什么，或想找哪段视频？',
                counterText: '',
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              ),
            ),
            Row(
              children: [
                Icon(Icons.storage_rounded,
                    size: 16, color: colors.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(
                  child: Text('离线助手',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      )),
                ),
                ValueListenableBuilder(
                  valueListenable: _input,
                  builder: (context, value, _) => IconButton.filled(
                    tooltip: '发送',
                    onPressed: value.text.trim().isEmpty
                        ? null
                        : () => _submit(value.text),
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReply(BuildContext context, AgentReply reply) {
    final theme = Theme.of(context);
    final plan = reply.plan;
    final query = reply.query;
    final items = reply.items;
    final titleCounts = <String, int>{};
    for (final item in items) {
      titleCounts.update(_titleKey(item), (count) => count + 1,
          ifAbsent: () => 1);
    }
    final canSelect = plan == null;
    final canQueue = canSelect &&
        query?.title == null &&
        items.isNotEmpty &&
        items.every(AgentSession.isAvailable);
    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(plan?.summary ?? reply.text,
                style: theme.textTheme.titleMedium),
            if (plan != null) ...[
              const SizedBox(height: 6),
              Text(reply.text),
            ],
            if (query != null) ...[
              const SizedBox(height: 6),
              Text('筛选条件 · ${_describe(query)}',
                  style: theme.textTheme.bodySmall),
            ],
            if (items.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final item in items)
                _AssistantMediaRow(
                  item: item,
                  showLocation: titleCounts[_titleKey(item)]! > 1 ||
                      query?.hasTitleAndQuantity == true ||
                      plan != null && items.length == 1,
                  onTap: canSelect && AgentSession.isAvailable(item)
                      ? () => _showReply(_session.preview(
                            reply.selectionAction ??
                                (query?.resumableOnly == true
                                    ? AgentAction.continueVideo
                                    : AgentAction.play),
                            [item],
                            playlistName: reply.selectionPlaylistName,
                            query: query,
                          ))
                      : null,
                ),
            ],
            if (plan != null) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton(
                      onPressed: () => _confirm(plan),
                      child: const Text('确认执行')),
                  OutlinedButton(
                      onPressed: () => _cancel(edit: true),
                      child: const Text('修改条件')),
                  TextButton(onPressed: _cancel, child: const Text('取消')),
                ],
              ),
            ] else if (canQueue &&
                query?.resumableOnly != true &&
                reply.selectionAction == null) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton(
                    onPressed: () => _showReply(_session
                        .preview(AgentAction.appendQueue, items, query: query)),
                    child: const Text('加入队列…'),
                  ),
                  if (items.length > 1 &&
                      items.every((item) => item.kind == items.first.kind))
                    OutlinedButton(
                      onPressed: () => _showReply(_session.preview(
                          AgentAction.play, items,
                          replaceQueue: true, query: query)),
                      child: const Text('播放整组…'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  static String _titleKey(MediaItem item) => item.title.trim().toLowerCase();

  String _describe(AgentQuery query) {
    final filters = [
      if (query.kind != null) query.kind == MediaKind.audio ? '歌曲' : '视频',
      if (query.keyword case final value?) '关键词「$value」',
      if (query.title case final value?) '标题「$value」',
      if (query.artist case final value?) '艺术家「$value」',
      if (query.album case final value?) '专辑「$value」',
      if (query.folder case final value?) '文件夹「$value」',
      if (query.favoriteFilter == AgentFavoriteFilter.favorite) '已收藏',
      if (query.favoriteFilter == AgentFavoriteFilter.notFavorite) '未收藏',
      if (query.unplayedOnly) '未播放',
      if (query.minimumPlayCount case final value?) '播放次数 ≥ $value',
      if (query.maximumPlayCount case final value?) '播放次数 ≤ $value',
      if (query.resumableOnly) '有续播点',
      if (query.minimumDuration case final value?)
        '时长 ${query.minimumDurationInclusive ? '≥' : '>'} ${formatDuration(value)}',
      if (query.maximumDuration case final value?)
        '时长 ${query.maximumDurationInclusive ? '≤' : '<'} ${formatDuration(value)}',
      switch (query.sort) {
        AgentQuerySort.libraryOrder => '按媒体库顺序',
        AgentQuerySort.recentlyAdded => '最新添加优先',
        AgentQuerySort.mostPlayed => '播放次数从多到少',
        AgentQuerySort.leastPlayed => '播放次数从少到多',
      },
      '最多 ${query.limit} 项',
    ];
    return filters.join(' · ');
  }
}

class _AssistantMediaRow extends StatelessWidget {
  const _AssistantMediaRow({
    required this.item,
    required this.showLocation,
    required this.onTap,
  });

  final MediaItem item;
  final bool showLocation;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final video = item.kind == MediaKind.video;
    final details = [
      if (item.artist.trim().isNotEmpty) item.artist,
      if (!video && item.album.trim().isNotEmpty) item.album,
      if (item.folder.trim().isNotEmpty)
        item.folder.split(RegExp(r'[/\\]')).last,
      formatDuration(item.duration),
      if (item.isFavorite) '已收藏',
      '${item.playCount} 次播放',
      if (video && item.lastPosition > Duration.zero)
        '续播点 ${formatDuration(item.lastPosition)}',
      if (!AgentSession.isAvailable(item)) '本机不可用',
    ];
    final location =
        item.path.isNotEmpty ? item.path : item.relativePath ?? item.folder;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        video ? Icons.movie_outlined : Icons.music_note_rounded,
        color: LumioTheme.mediaColor(item.kind, context),
      ),
      title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(details.join(' · '),
              maxLines: 2, overflow: TextOverflow.ellipsis),
          if (showLocation && location.isNotEmpty) Text(location),
        ],
      ),
      trailing: onTap == null ? null : const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}
