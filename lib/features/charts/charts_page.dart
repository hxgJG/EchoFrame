import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:music_downloader/music_downloader.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../core/charts/chart_merge.dart';
import '../../core/charts/chart_models.dart';
import '../../core/charts/chart_paths.dart';
import '../../core/charts/chart_service.dart';
import '../../core/models/media_item.dart';
import '../../platform/online_enhancement/online_enhancement_repository.dart';

/// 每日榜单：把三平台的热歌、新歌、飙升榜合并去重，按榜单类型查看。
class ChartsPage extends StatefulWidget {
  const ChartsPage({super.key, required this.state});

  final LumioAppState state;

  @override
  State<ChartsPage> createState() => _ChartsPageState();
}

class _ChartsPageState extends State<ChartsPage> {
  late final ChartService _service;
  final _artwork = ChartArtwork();
  late final _downloader =
      OnlineSongDownloader(advisor: widget.state.downloadAdvisor);
  ChartSnapshot? _snapshot;
  ChartSnapshot? _previous;
  ChartSnapshot? _previousRanksSource;
  ChartKind? _previousRanksKind;
  Map<String, int>? _previousRanksCache;
  ChartKind? _kind;
  var _loading = true;
  var _refreshing = false;
  String? _error;
  String? _busyMessage;
  String? _previewId;

  @override
  void initState() {
    super.initState();
    _kind = widget.state.hasRequestedChartKind
        ? widget.state.takeRequestedChartKind()
        : null;
    widget.state.chartNavigation.addListener(_onChartNavigation);
    _service = ChartService(store: applicationChartStore());
    unawaited(_load());
  }

  void _onChartNavigation() {
    if (!mounted) return;
    final kind = widget.state.hasRequestedChartKind
        ? widget.state.takeRequestedChartKind()
        : _kind;
    if (kind != _kind) setState(() => _kind = kind);
  }

  @override
  void dispose() {
    widget.state.chartNavigation.removeListener(_onChartNavigation);
    _service.close();
    _artwork.close();
    _downloader.close();
    if (_previewId != null) widget.state.releaseTransient(_previewId!);
    super.dispose();
  }

  Future<void> _load({bool force = false}) async {
    if (_snapshot == null) {
      final cached = await _service.latest();
      if (!mounted) return;
      if (cached != null) {
        final previous = await _service.previous();
        if (!mounted) return;
        setState(() {
          _snapshot = cached;
          _previous = previous;
          _loading = false;
        });
      }
    }
    if (mounted) {
      setState(() {
        _loading = _snapshot == null;
        _refreshing = _snapshot != null;
        _error = null;
      });
    }
    try {
      final snapshot = await _service.refresh(force: force);
      final previous = await _service.previous();
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot;
        _previous = previous;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  List<ChartEntry> get _visibleEntries {
    final snapshot = _snapshot;
    if (snapshot == null) return const <ChartEntry>[];
    return rankEntries(snapshot.entries, kind: _kind);
  }

  /// 上一次快照里同一类型的名次，用于计算新上榜与升降。
  Map<String, int> get _previousRanks {
    final previous = _previous;
    if (previous == null) return const <String, int>{};
    final cached = _previousRanksCache;
    if (cached != null &&
        identical(previous, _previousRanksSource) &&
        _previousRanksKind == _kind) {
      return cached;
    }
    final ranked = _kind == null
        ? previous.entries
        : rankEntries(previous.entries, kind: _kind);
    final ranks = <String, int>{
      for (final (index, entry) in ranked.indexed) entry.key: index + 1,
    };
    _previousRanksSource = previous;
    _previousRanksKind = _kind;
    _previousRanksCache = ranks;
    return ranks;
  }

  Future<void> _preview(ChartEntry entry) async {
    if (_busyMessage != null) return;
    final accent = LumioTheme.audioColor(context);
    final label = '${entry.title} · ${entry.artistText}';
    setState(() => _busyMessage = '正在准备试听 · ${entry.title}');
    try {
      final download = await _downloader.download(
        entry.title,
        entry.artistText,
        allowLowQuality: true,
        expectedDuration: entry.duration,
        onStatus: (message) => _setBusy('$message · ${entry.title}'),
      );
      final file = await _moveToPreviewCache(download.file, entry);
      try {
        await download.file.delete();
      } on FileSystemException {
        // 源文件在系统缓存里，删除失败不影响试听。
      }
      final item = MediaItem(
        id: 'preview-${entry.key.hashCode}-${DateTime.now().microsecondsSinceEpoch}',
        kind: MediaKind.audio,
        title: entry.title,
        artist: entry.artistText,
        album: entry.album,
        duration: download.duration,
        path: file.path,
        folder: file.parent.path,
        addedAt: DateTime.now(),
        accentColor: accent,
        formatLabel: download.extension.toUpperCase(),
      );
      if (_previewId != null) {
        widget.state.releaseTransient(_previewId!, restoreSession: false);
      }
      _previewId = item.id;
      widget.state.playTransient(item);
      _showMessage('正在试听：$label');
    } catch (error) {
      _showMessage('试听失败：${_detail(error)}');
    } finally {
      if (mounted) setState(() => _busyMessage = null);
    }
  }

  Future<void> _download(ChartEntry entry) async {
    if (_busyMessage != null) return;
    setState(() => _busyMessage = '正在下载 · ${entry.title}');
    try {
      final item = await widget.state.downloadOnlineSong(
        entry.title,
        entry.artistText,
        expectedDuration: entry.duration,
        streamWhileDownloading: false,
        gequbaoId: entry.reference?.id ?? entry.key,
      );
      _showMessage('已加入音乐库：${item.title}');
    } catch (error) {
      _showMessage('下载失败：${_detail(error)}');
    } finally {
      if (mounted) setState(() => _busyMessage = null);
    }
  }

  void _setBusy(String message) {
    if (!mounted) return;
    setState(() => _busyMessage = message);
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  static String _detail(Object error) => switch (error) {
        FormatException(:final message) => message,
        HttpException(:final message) => message,
        _ => '$error',
      };

  /// 试听文件放到独立的缓存目录，并按数量和时长清理旧文件。
  Future<File> _moveToPreviewCache(File source, ChartEntry entry) async {
    final root = await getTemporaryDirectory();
    final directory = Directory('${root.path}/chart-preview');
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    await _prunePreviewCache(directory);
    final name = '${entry.title} - ${entry.artistText}'
        .replaceAll(RegExp(r'[<>:"/\\|?*\u0000-\u001f]'), '_');
    final target = File('${directory.path}/$name${_extension(source)}');
    return source.copy(target.path);
  }

  String _extension(File source) => source.path.contains('.')
      ? source.path.substring(source.path.lastIndexOf('.'))
      : '.mp3';

  Future<void> _prunePreviewCache(Directory directory) async {
    try {
      final files = await directory
          .list()
          .where((entity) => entity is File)
          .cast<File>()
          .toList();
      files.sort((a, b) {
        final aTime = a.statSync().modified;
        final bTime = b.statSync().modified;
        return bTime.compareTo(aTime);
      });
      final cutoff = DateTime.now().subtract(const Duration(days: 2));
      for (final (index, file) in files.indexed) {
        final stale = file.statSync().modified.isBefore(cutoff);
        if (index < 10 && !stale) continue;
        await file.delete();
      }
    } on FileSystemException {
      // 缓存清理失败不影响本次试听。
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final snapshot = _snapshot;
    final entries = _visibleEntries;
    return Scaffold(
      appBar: AppBar(
        title: const Text('每日榜单'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _refreshing ? null : () => _load(force: true),
            icon: _refreshing
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (snapshot != null) _header(theme, snapshot),
            _filters(theme),
            if (_busyMessage != null)
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  children: [
                    const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2)),
                    const SizedBox(width: 12),
                    Expanded(child: Text(_busyMessage!)),
                  ],
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text('榜单更新失败：$_error',
                    style: TextStyle(color: theme.colorScheme.error)),
              ),
            Expanded(child: _body(theme, entries)),
          ],
        ),
      ),
    );
  }

  Widget _header(ThemeData theme, ChartSnapshot snapshot) {
    final failures = snapshot.failures;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    '${snapshot.date} · ${_visibleEntries.length} 首'
                    '${_kind == null ? '' : ' · ${_kind!.label}'}',
                    style: theme.textTheme.titleMedium),
                if (failures.isNotEmpty)
                  Text('部分榜单更新失败，稍后点刷新重试。',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.error)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _filters(ThemeData theme) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          _chip('综合', null),
          for (final kind in ChartKind.values) _chip(kind.label, kind),
        ],
      ),
    );
  }

  Widget _chip(String label, ChartKind? kind) {
    final selected = _kind == kind;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => setState(() => _kind = kind),
      ),
    );
  }

  Widget _body(ThemeData theme, List<ChartEntry> entries) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (entries.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error ?? '今天还没有可用的榜单，稍后点刷新重试。'),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: () => _load(force: true),
      child: ListView.separated(
        padding: const EdgeInsets.only(bottom: 24),
        itemCount: entries.length,
        separatorBuilder: (_, __) => const Divider(height: 1),
        itemBuilder: (context, index) => _row(theme, entries[index], index),
      ),
    );
  }

  Widget _row(ThemeData theme, ChartEntry entry, int index) {
    final rank = index + 1;
    final previous = _previousRanks[entry.key];
    final delta = previous == null ? null : previous - rank;
    final deltaWidget = switch (delta) {
      null =>
        const Text('NEW', style: TextStyle(fontSize: 11, color: Colors.orange)),
      0 => const SizedBox(height: 14),
      final value when value > 0 => Text('▲$value',
          style: const TextStyle(fontSize: 11, color: Colors.green)),
      final value => Text('▼${-value}',
          style: const TextStyle(fontSize: 11, color: Colors.red)),
    };
    return InkWell(
      onTap: _busyMessage == null ? () => _preview(entry) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 44,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('$rank', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 2),
                  deltaWidget,
                ],
              ),
            ),
            _ChartCover(
                key: ValueKey(entry.key),
                entry: entry,
                cache: _artwork,
                lookup: widget.state.settings.autoArtwork),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall),
                  const SizedBox(height: 2),
                  Text(entry.artistText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
            IconButton(
              tooltip: '试听',
              onPressed: _busyMessage == null ? () => _preview(entry) : null,
              icon: const Icon(Icons.play_circle_outline_rounded),
            ),
            IconButton(
              tooltip: '下载到音乐库',
              onPressed: _busyMessage == null ? () => _download(entry) : null,
              icon: const Icon(Icons.download_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

/// 榜单条目的封面；缺图或加载失败时显示占位。
class _ChartCover extends StatelessWidget {
  const _ChartCover(
      {super.key,
      required this.entry,
      required this.cache,
      required this.lookup});
  final ChartEntry entry;
  final ChartArtwork cache;
  final bool lookup;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Icon(Icons.music_note_rounded,
          size: 22, color: colors.onSurfaceVariant),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox.square(
        dimension: 52,
        child: FutureBuilder(
            future: cache.load(
                url: entry.cover,
                title: entry.title,
                artists: entry.artistText,
                album: entry.album,
                duration: entry.duration,
                lookup: lookup),
            builder: (context, snapshot) {
              final data = snapshot.data;
              return data == null
                  ? placeholder
                  : Image.memory(
                      data,
                      fit: BoxFit.cover,
                      cacheWidth: 156,
                      errorBuilder: (context, error, stackTrace) => placeholder,
                    );
            }),
      ),
    );
  }
}
