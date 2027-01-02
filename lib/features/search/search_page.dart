import 'package:flutter/material.dart';
import 'package:music_downloader/music_downloader.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../core/models/download_task.dart';
import '../../core/models/media_item.dart';
import '../../shared/widgets/content_width.dart';
import '../../shared/widgets/media_tile.dart';
import '../assistant/assistant_page.dart';
import '../music/audio_selection.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key, required this.state});

  final LumioAppState state;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  var _layout = MusicResultLayout.list;
  var _onlineSearch = false;
  var _onlineKeyword = '';

  @override
  void dispose() {
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _queryChanged() {
    final composing = _controller.value.composing.isValid;
    final query = _controller.text.trim();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      if (!composing) _onlineKeyword = query;
    });
  }

  void _play(BuildContext context, MediaItem item) {
    widget.state.recordSearch(_controller.text);
    selectAudioItem(context, widget.state, item);
  }

  Future<String> _importSong(
    LumioAppState state,
    GequbaoSong song,
    QuarkDownload download,
  ) async {
    final item = await state.importOnlineAudio(
      source: download.file,
      gequbaoId: song.id,
      title: song.title,
      artist: song.artist,
      extension: download.extension,
      duration: download.duration,
    );
    return '已加入音乐库：${item.title}';
  }

  Future<String> _saveLyrics(
    LumioAppState state,
    GequbaoSong song,
    String lyrics,
  ) =>
      state.saveOnlineLyrics(
        songId: song.id,
        title: song.title,
        artist: song.artist,
        lyricsText: lyrics,
      );

  Future<String> _downloadOnlineSong(
    String title,
    String artist, {
    required bool allowLowQuality,
    String? gequbaoId,
    String? neteaseId,
  }) async {
    final state = widget.state;
    final item = neteaseId != null
        ? await state.downloadNeteaseOnlineSong(
            title,
            artist,
            neteaseId,
            allowLowQuality: allowLowQuality,
          )
        : await state.downloadOnlineSong(
            title,
            artist,
            allowLowQuality: allowLowQuality,
            streamWhileDownloading: false,
            gequbaoId: gequbaoId ?? 'search',
          );
    return '已加入音乐库：${item.title}';
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final query = _controller.text.trim();
    return Scaffold(
      appBar: AppBar(
        title: const Text('搜索'),
        actions: [AssistantButton(state: state)],
      ),
      body: SafeArea(
        child: CenteredPageContent(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Column(
              children: [
                TextField(
                  controller: _controller,
                  onSubmitted: (value) => state.recordSearch(value),
                  decoration: InputDecoration(
                    hintText: _onlineSearch
                        ? '联网搜索歌曲，或粘贴网易云歌曲链接下载'
                        : '搜索本地媒体；需要时切换到联网搜索',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _controller.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空搜索',
                            onPressed: () {
                              _controller.clear();
                              _queryChanged();
                            },
                            icon: const Icon(Icons.close_rounded),
                          ),
                    filled: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  textInputAction: TextInputAction.search,
                  onChanged: (_) => _queryChanged(),
                ),
                const SizedBox(height: 8),
                SegmentedButton<bool>(
                  segments: const <ButtonSegment<bool>>[
                    ButtonSegment<bool>(
                      value: false,
                      icon: Icon(Icons.offline_pin_outlined),
                      label: Text('仅本地'),
                    ),
                    ButtonSegment<bool>(
                      value: true,
                      icon: Icon(Icons.public_rounded),
                      label: Text('联网搜索'),
                    ),
                  ],
                  selected: <bool>{_onlineSearch},
                  onSelectionChanged: (selection) {
                    final online = selection.first;
                    setState(() {
                      _onlineSearch = online;
                      if (online && !_controller.value.composing.isValid) {
                        _onlineKeyword = _controller.text.trim();
                      }
                    });
                  },
                ),
                const SizedBox(height: 8),
                AnimatedBuilder(
                  animation: Listenable.merge([
                    state.downloadChanges,
                    state.downloadProgress,
                  ]),
                  builder: (context, _) =>
                      _buildSearchDownloadBanner(context, state),
                ),
                if (query.isNotEmpty)
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: MusicResultLayoutToggle(
                      value: _layout,
                      onChanged: (layout) => setState(() => _layout = layout),
                    ),
                  ),
                Expanded(
                  child: CustomScrollView(
                    controller: _scroll,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    slivers: [
                      AnimatedBuilder(
                        animation: state,
                        builder: (context, _) =>
                            _buildLocalResults(context, query),
                      ),
                      if (_onlineSearch)
                        OnlineMusicResults(
                          keyword: _onlineKeyword,
                          layout: _layout,
                          importSong: (song, download) =>
                              _importSong(state, song, download),
                          downloadSong: _downloadOnlineSong,
                          saveLyrics: (song, lyrics) =>
                              _saveLyrics(state, song, lyrics),
                          advisor: state.downloadAdvisor,
                          rewriteKeyword: state.rewriteSearchKeyword,
                        ),
                      const SliverToBoxAdapter(child: SizedBox(height: 24)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLocalResults(BuildContext context, String query) {
    final state = widget.state;
    if (query.isEmpty) {
      return SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (state.recentSearches.isNotEmpty) ...[
              _RecentSearches(
                values: state.recentSearches,
                onSelected: (value) {
                  _controller.value = TextEditingValue(
                    text: value,
                    selection: TextSelection.collapsed(offset: value.length),
                  );
                  state.recordSearch(value);
                  _queryChanged();
                },
                onRemove: state.removeRecentSearch,
                onClear: state.clearRecentSearches,
              ),
              const SizedBox(height: 16),
            ],
            _SearchEmpty(
              icon: Icons.manage_search_rounded,
              title: '输入关键词开始搜索',
              message: _onlineSearch
                  ? '当前为联网搜索，输入完整歌名或歌手后再发起网络检索。'
                  : '当前只搜索本地媒体，不会自动联网。',
            ),
          ],
        ),
      );
    }
    final results = state.search(query);
    final text = Theme.of(context).textTheme;
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 8),
            child: Row(
              children: [
                Expanded(child: Text('本地结果', style: text.titleLarge)),
                if (results.isNotEmpty)
                  Text('${results.length} 项', style: text.bodySmall),
              ],
            ),
          ),
        ),
        if (results.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '本地没有匹配内容。',
                style: text.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
          )
        else if (_layout == MusicResultLayout.grid)
          SliverLayoutBuilder(
            builder: (context, constraints) => SliverGrid.builder(
              gridDelegate:
                  musicResultGridDelegate(context, constraints.crossAxisExtent),
              itemCount: results.length,
              itemBuilder: (context, index) => _LocalMediaCard(
                item: results[index],
                resumePosition: state.resumePositionFor(results[index]),
                onTap: () => _play(context, results[index]),
              ),
            ),
          )
        else
          SliverList.separated(
            itemCount: results.length,
            itemBuilder: (context, index) {
              final item = results[index];
              return MediaTile(
                item: item,
                resumePosition: state.resumePositionFor(item),
                onTap: () => _play(context, item),
                trailing: Icon(
                  item.kind == MediaKind.audio
                      ? Icons.music_note_rounded
                      : Icons.movie_rounded,
                  color: LumioTheme.mediaColor(item.kind, context),
                ),
              );
            },
            separatorBuilder: (context, index) => const Divider(height: 1),
          ),
      ],
    );
  }

  Widget _buildSearchDownloadBanner(BuildContext context, LumioAppState state) {
    final tasks = state.downloadTasks
        .where((task) =>
            task.status == DownloadStatus.running &&
            task.kind == MediaKind.audio)
        .toList(growable: false);
    if (tasks.isEmpty) return const SizedBox.shrink();
    final task = tasks.first;
    final total = task.total;
    final fraction = total != null && total > 0
        ? (task.received / total).clamp(0.0, 1.0).toDouble()
        : null;
    final percent = fraction == null ? null : '${(fraction * 100).round()}%';
    final title = tasks.length == 1
        ? '正在下载「${task.title}」'
        : '正在下载 ${tasks.length} 项 · 「${task.title}」';
    final detail = task.message?.trim();
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleSmall,
                    ),
                    Text(
                      detail?.isNotEmpty == true
                          ? detail!
                          : percent ?? '下载任务已创建，正在准备…',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () {
                  final result = state.cancelDownloadTask(task.id);
                  if (!result.ok) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(result.message)),
                    );
                  }
                },
                child: Text(tasks.length > 1 ? '取消当前' : '取消'),
              ),
            ],
          ),
          if (fraction != null)
            Padding(
              padding: const EdgeInsets.only(top: 6, right: 8),
              child: LinearProgressIndicator(value: fraction),
            ),
        ],
      ),
    );
  }
}

class _LocalMediaCard extends StatelessWidget {
  const _LocalMediaCard(
      {required this.item, required this.onTap, required this.resumePosition});

  final MediaItem item;
  final Duration resumePosition;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: LayoutBuilder(
                builder: (context, constraints) =>
                    MediaArtwork(item: item, size: constraints.maxWidth),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall),
                  Text(item.subtitleWithResume(resumePosition),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
            ),
            const Spacer(),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 12, 8),
                child: Icon(Icons.play_circle_outline_rounded,
                    size: 32, color: LumioTheme.mediaColor(item.kind, context)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchEmpty extends StatelessWidget {
  const _SearchEmpty({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        children: <Widget>[
          Icon(icon, color: scheme.primary, size: 42),
          const SizedBox(height: 12),
          Text(title, style: textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// 搜索历史：点按直接复用，右侧可单条删除，也可整体清空。
class _RecentSearches extends StatelessWidget {
  const _RecentSearches({
    required this.values,
    required this.onSelected,
    required this.onRemove,
    required this.onClear,
  });

  final List<String> values;
  final ValueChanged<String> onSelected;
  final ValueChanged<String> onRemove;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child:
                  Text('最近搜索', style: Theme.of(context).textTheme.titleMedium),
            ),
            TextButton(onPressed: onClear, child: const Text('清空')),
          ],
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: values
              .map((value) => InputChip(
                    label: Text(value),
                    avatar: Icon(Icons.history_rounded,
                        size: 18, color: scheme.onSurfaceVariant),
                    onPressed: () => onSelected(value),
                    onDeleted: () => onRemove(value),
                    deleteButtonTooltipMessage: '删除这条记录',
                  ))
              .toList(growable: false),
        ),
      ],
    );
  }
}
