import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../core/models/media_item.dart';
import '../../platform/online_music/gequbao_service.dart';
import '../../platform/online_music/quark_access_service.dart';
import '../../shared/widgets/content_width.dart';
import '../../shared/widgets/media_tile.dart';
import '../assistant/assistant_page.dart';
import '../music/audio_selection.dart';

class _OnlineSongAction {
  const _OnlineSongAction(this.song, {this.downloadLyrics = false});

  final GequbaoSong song;
  final bool downloadLyrics;
}

class SearchPage extends StatefulWidget {
  const SearchPage({super.key, required this.state});

  final LumioAppState state;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _searchOnline(BuildContext context) async {
    final keyword = _controller.text.trim();
    if (keyword.isEmpty) return;
    final service = GequbaoService();
    try {
      final result = await service.search(keyword);
      if (!context.mounted) return;
      if (result.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('歌曲宝没有找到匹配歌曲。')),
        );
        return;
      }
      final action = await showModalBottomSheet<_OnlineSongAction>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: result.length,
            itemBuilder: (context, index) {
              final item = result[index];
              return ListTile(
                title: Text(item.title),
                subtitle: Text(
                  '${item.artist.isEmpty ? '未知艺术家' : item.artist} · 歌曲宝编号 ${item.id}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Wrap(
                  spacing: 2,
                  children: <Widget>[
                    IconButton(
                      tooltip: '下载歌词',
                      icon: const Icon(Icons.lyrics_outlined),
                      onPressed: () => Navigator.pop(
                        context,
                        _OnlineSongAction(item, downloadLyrics: true),
                      ),
                    ),
                    IconButton(
                      tooltip: '下载歌曲',
                      icon: const Icon(Icons.download_rounded),
                      onPressed: () => Navigator.pop(
                        context,
                        _OnlineSongAction(item),
                      ),
                    ),
                  ],
                ),
                onTap: () => Navigator.pop(
                  context,
                  _OnlineSongAction(item),
                ),
              );
            },
          ),
        ),
      );
      if (action == null || !context.mounted) return;
      final song = action.song;
      if (action.downloadLyrics) {
        await _downloadOnlineLyrics(song, service);
        return;
      }
      final share = await service.resolveShare(song);
      if (share == null) throw const FormatException('歌曲宝未提供有效的夸克分享链接。');
      const quark = QuarkAccessService();
      final handedOff = await quark.openInstalledApp(share);
      if (handedOff) {
        if (!context.mounted) return;
        final useInAppDownload = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('已打开夸克客户端'),
            content: const Text(
              '当前下载任务已交给夸克处理，只会出现在夸克的下载列表，不会自动进入 Lumio 音乐库。\n\n'
              '如果希望歌曲显示在 Lumio 首页，请返回后选择“应用内下载”，在 Lumio 内完成登录和下载。',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('继续使用夸克'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('应用内下载'),
              ),
            ],
          ),
        );
        if (useInAppDownload == true && context.mounted) {
          await _downloadOnlineSong(song, share);
        }
        return;
      }
      await _downloadOnlineSong(song, share);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('在线下载失败：$error')),
        );
      }
    } finally {
      service.close();
    }
  }

  Future<void> _downloadOnlineLyrics(
    GequbaoSong song,
    GequbaoService service,
  ) async {
    try {
      final lyrics = await service.fetchLyrics(song);
      if (lyrics == null) throw const FormatException('歌曲宝没有提供歌词。');
      final message = await widget.state.saveOnlineLyrics(
        songId: song.id,
        title: song.title,
        artist: song.artist,
        lyricsText: lyrics.text,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('歌词下载失败：$error')),
        );
      }
    }
  }

  Future<void> _downloadOnlineSong(GequbaoSong song, Uri share) async {
    QuarkDownload? download;
    try {
      download = await const QuarkAccessService().openWeb(share);
      if (download == null) return;
      final item = await widget.state.importOnlineAudio(
        source: download.file,
        gequbaoId: song.id,
        title: song.title,
        artist: song.artist,
        extension: download.extension,
        duration: download.duration,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已加入音乐库：${item.title}')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('在线下载失败：$error')),
        );
      }
    } finally {
      try {
        await download?.file.delete();
      } on FileSystemException {
        // 临时目录可能已被系统清理。
      }
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: widget.state,
        builder: (context, _) => _build(context),
      );

  Widget _build(BuildContext context) {
    final state = widget.state;
    final query = _controller.text;
    final results = state.search(query);
    return Scaffold(
      appBar: AppBar(
        title: const Text('搜索'),
        actions: [AssistantButton(state: state)],
      ),
      body: CenteredPageContent(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: <Widget>[
            TextField(
              controller: _controller,
              onSubmitted: (_) => state.recordSearch(query),
              decoration: InputDecoration(
                hintText: '搜索歌曲、艺术家、专辑、视频或文件夹',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空',
                        onPressed: () {
                          _controller.clear();
                          setState(() {});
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
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 16),
            if (query.trim().isNotEmpty)
              FilledButton.tonalIcon(
                onPressed: () => _searchOnline(context),
                icon: const Icon(Icons.cloud_download_rounded),
                label: const Text('搜索歌曲宝并下载'),
              ),
            if (query.trim().isEmpty) ...<Widget>[
              if (state.recentSearches.isNotEmpty)
                _RecentSearches(
                  values: state.recentSearches,
                  onSelected: (value) {
                    _controller.text = value;
                    _controller.selection = TextSelection.collapsed(
                        offset: _controller.text.length);
                    state.recordSearch(value);
                    setState(() {});
                  },
                  onRemove: state.removeRecentSearch,
                  onClear: state.clearRecentSearches,
                ),
              if (state.recentSearches.isNotEmpty) const SizedBox(height: 16),
              const _SearchEmpty(
                icon: Icons.manage_search_rounded,
                title: '输入关键词开始本地搜索',
                message: '搜索只读取本机媒体索引，不需要网络。',
              ),
            ] else if (results.isEmpty)
              const _SearchEmpty(
                icon: Icons.search_off_rounded,
                title: '没有找到匹配内容',
                message: '可以尝试标题、艺术家、专辑或文件夹名。',
              )
            else
              ...results.map(
                (item) => MediaTile(
                  item: item,
                  onTap: () {
                    state.recordSearch(query);
                    selectAudioItem(context, state, item);
                  },
                  trailing: Icon(
                    item.kind == MediaKind.audio
                        ? Icons.music_note_rounded
                        : Icons.movie_rounded,
                    color: LumioTheme.mediaColor(
                      item.kind,
                      context,
                    ),
                  ),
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
