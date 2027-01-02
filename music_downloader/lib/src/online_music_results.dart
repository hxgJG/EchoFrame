part of '../music_downloader.dart';

enum MusicResultLayout { list, grid }

class MusicResultLayoutToggle extends StatelessWidget {
  const MusicResultLayoutToggle(
      {super.key, required this.value, required this.onChanged});

  final MusicResultLayout value;
  final ValueChanged<MusicResultLayout> onChanged;

  @override
  Widget build(BuildContext context) => SegmentedButton<MusicResultLayout>(
        segments: const [
          ButtonSegment(
              value: MusicResultLayout.list,
              label: Text('列表'),
              icon: Icon(Icons.view_list_rounded)),
          ButtonSegment(
              value: MusicResultLayout.grid,
              label: Text('网格'),
              icon: Icon(Icons.grid_view_rounded)),
        ],
        selected: {value},
        showSelectedIcon: false,
        onSelectionChanged: (selected) => onChanged(selected.single),
      );
}

SliverGridDelegate musicResultGridDelegate(BuildContext context, double width) {
  const gap = 12.0;
  final columns = width < 288 ? 1 : ((width + gap) / 180).floor().clamp(2, 5);
  final tileWidth = (width - (columns - 1) * gap) / columns;
  final textScaler = MediaQuery.textScalerOf(context);
  final textTheme = Theme.of(context).textTheme;
  final titleHeight =
      textScaler.scale(textTheme.titleSmall?.fontSize ?? 14) * 1.5;
  final artistHeight =
      textScaler.scale(textTheme.bodySmall?.fontSize ?? 12) * 1.5;
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    mainAxisExtent: tileWidth + titleHeight + artistHeight + 68,
    mainAxisSpacing: gap,
    crossAxisSpacing: gap,
  );
}

enum _DownloadKind { song, lyrics }

/// A sliver for embedding online results below the host's own results.
class OnlineMusicResults extends StatefulWidget {
  const OnlineMusicResults({
    super.key,
    required this.keyword,
    required this.layout,
    this.importSong,
    this.downloadSong,
    required this.saveLyrics,
    this.advisor,
    this.rewriteKeyword,
  });

  final String keyword;
  final MusicResultLayout layout;
  final ImportDownloadedSong? importSong;
  final DownloadOnlineSong? downloadSong;
  final SaveDownloadedLyrics saveLyrics;

  /// 可选的大模型决策钩子；为 null 时全部走规则。
  final DownloadAdvisor? advisor;

  /// 搜索没有结果时改写一次关键词；返回 null 表示不改写。
  final Future<String?> Function(String keyword)? rewriteKeyword;

  @override
  State<OnlineMusicResults> createState() => _OnlineMusicResultsState();
}

class _OnlineMusicResultsState extends State<OnlineMusicResults> {
  GequbaoCatalog _catalog = GequbaoCatalog();
  late final _downloader = OnlineSongDownloader(advisor: widget.advisor);
  NeteaseCatalog _netease = NeteaseCatalog();
  static const _access = QuarkAccessService();
  Timer? _debounce;
  var _searchToken = 0;
  var _searching = false;
  var _allowLowQuality = false;
  List<GequbaoSong> _songs = const [];
  NeteaseSong? _neteaseSong;
  String? _searchError;
  final Map<String, String> _activeDownloads = <String, String>{};
  String? _rewrittenKeyword;

  String _downloadKey(GequbaoSong song, _DownloadKind kind) =>
      'gequbao:${kind.name}:${song.id}';

  bool get _canDownloadSong =>
      (widget.importSong != null || widget.downloadSong != null) &&
      _access.isAvailable;

  @override
  void initState() {
    super.initState();
    _queueSearch();
  }

  @override
  void didUpdateWidget(covariant OnlineMusicResults oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keyword != widget.keyword) _queueSearch();
  }

  void _queueSearch() {
    _debounce?.cancel();
    final token = ++_searchToken;
    final previousCatalog = _catalog;
    _catalog = GequbaoCatalog();
    previousCatalog.close();
    final previousNetease = _netease;
    _netease = NeteaseCatalog();
    previousNetease.close();
    final keyword = widget.keyword.trim();
    _songs = const [];
    _neteaseSong = null;
    _searchError = null;
    _searching = keyword.isNotEmpty;
    if (_searching) {
      _debounce = Timer(
          const Duration(milliseconds: 450), () => _search(keyword, token));
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchToken++;
    _catalog.close();
    _downloader.close();
    _netease.close();
    super.dispose();
  }

  Future<void> _search(String keyword, int token) async {
    final catalog = _catalog;
    final netease = _netease;
    final neteaseId = NeteaseCatalog.songIdFrom(keyword);
    if (neteaseId != null) {
      try {
        final song = await netease.resolve(neteaseId);
        if (mounted && token == _searchToken) {
          setState(() {
            _neteaseSong = song;
            _songs = const [];
            _searching = false;
            _searchError = null;
            _rewrittenKeyword = null;
          });
        }
      } catch (error) {
        if (mounted && token == _searchToken) {
          setState(() {
            _searchError = _failureDetail(error, '网易云链接解析失败，请稍后重试。');
            _searching = false;
          });
        }
      }
      return;
    }
    try {
      var songs = await catalog.search(keyword);
      if (!mounted || token != _searchToken) return;
      String? rewritten;
      if (songs.isEmpty && widget.rewriteKeyword != null) {
        final suggestion = await widget.rewriteKeyword!(keyword);
        if (!mounted || token != _searchToken) return;
        if (suggestion != null && suggestion.trim().isNotEmpty) {
          final retried = await catalog.search(suggestion.trim());
          if (!mounted || token != _searchToken) return;
          if (retried.isNotEmpty) {
            songs = retried;
            rewritten = suggestion.trim();
          }
        }
      }
      if (mounted && token == _searchToken) {
        setState(() {
          _songs = songs;
          _searching = false;
          _rewrittenKeyword = rewritten;
        });
      }
    } catch (error) {
      if (mounted && token == _searchToken) {
        setState(() {
          _searchError = _failureDetail(error, '请检查网络后重试。');
          _searching = false;
        });
      }
    }
  }

  void _cancelSearch() {
    _debounce?.cancel();
    _searchToken++;
    final previousCatalog = _catalog;
    _catalog = GequbaoCatalog();
    previousCatalog.close();
    final previousNetease = _netease;
    _netease = NeteaseCatalog();
    previousNetease.close();
    if (!mounted) return;
    setState(() {
      _searching = false;
      _searchError = null;
      _songs = const [];
      _neteaseSong = null;
      _rewrittenKeyword = null;
    });
  }

  static String _failureDetail(Object error, String fallback) =>
      switch (error) {
        FormatException(:final message) => message,
        HttpException(:final message) => message,
        _ => fallback,
      };

  Future<void> _download(GequbaoSong song, _DownloadKind kind) async {
    final key = _downloadKey(song, kind);
    if (_activeDownloads.containsKey(key)) return;
    final isLyrics = kind == _DownloadKind.lyrics;
    final label = isLyrics ? '歌词下载' : '歌曲下载';
    final saveLyrics = widget.saveLyrics;
    final importSong = widget.importSong;
    final allowLowQuality = _allowLowQuality;
    setState(() => _activeDownloads[key] =
        '${isLyrics ? '正在下载歌词' : '正在下载歌曲'} · ${song.title}');
    QuarkDownload? download;
    try {
      final String message;
      if (isLyrics) {
        final lyrics = await _catalog.lyricsFor(song);
        if (!mounted) return;
        message = await saveLyrics(song, lyrics);
      } else {
        if (!mounted || (importSong == null && widget.downloadSong == null))
          return;
        if (widget.downloadSong case final task?) {
          message = await task(
            song.title,
            song.artist,
            allowLowQuality: allowLowQuality,
            gequbaoId: song.id,
          );
        } else {
          download = await _downloadAudio(song, allowLowQuality, key);
          if (download == null) return;
          message = await importSong!(song, download);
        }
      }
      _showMessage(message);
    } on PlatformException catch (error) {
      _showMessage('$label失败：${error.message ?? '请重试。'}');
    } on StateError catch (error) {
      _showMessage('$label失败：${error.message}');
    } catch (error) {
      _showMessage('$label失败：${_failureDetail(error, '请检查网络或稍后重试。')}');
    } finally {
      try {
        await download?.file.delete();
      } on FileSystemException {
        // 临时文件可能已被系统清理。
      }
      _activeDownloads.remove(key);
      if (mounted) setState(() {});
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  /// 先取歌曲宝，失败后换 MyFreeMP3；大模型只决定候选与是否继续。
  Future<void> _downloadNetease(NeteaseSong song, _DownloadKind kind) async {
    final key = 'netease:${kind.name}:${song.id}';
    if (_activeDownloads.containsKey(key)) return;
    final isLyrics = kind == _DownloadKind.lyrics;
    final label = isLyrics ? '歌词下载' : '歌曲下载';
    final saveLyrics = widget.saveLyrics;
    final importSong = widget.importSong;
    final allowLowQuality = _allowLowQuality;
    setState(() => _activeDownloads[key] =
        '${isLyrics ? '正在下载歌词' : '正在从网易云下载'} · ${song.title}');
    QuarkDownload? download;
    try {
      final synthetic = GequbaoSong(
          id: 'n163-${song.id}', title: song.title, artist: song.artist);
      final String message;
      if (isLyrics) {
        final lyrics = await _netease.lyricsFor(song);
        if (!mounted) return;
        message = await saveLyrics(synthetic, lyrics);
      } else {
        if (!mounted || (importSong == null && widget.downloadSong == null))
          return;
        if (widget.downloadSong case final task?) {
          message = await task(
            song.title,
            song.artist,
            allowLowQuality: allowLowQuality,
            neteaseId: song.id,
          );
        } else {
          download =
              await _netease.download(song, allowLowQuality: allowLowQuality);
          if (!mounted) return;
          message = await importSong!(synthetic, download);
        }
      }
      _showMessage(message);
    } on PlatformException catch (error) {
      _showMessage('$label失败：${error.message ?? '请重试。'}');
    } on FormatException catch (error) {
      _showMessage('$label失败：${error.message}');
    } catch (error) {
      _showMessage('$label失败：${_failureDetail(error, '请检查网络或稍后重试。')}');
    } finally {
      try {
        await download?.file.delete();
      } on FileSystemException {
        // 临时文件可能已被系统清理。
      }
      _activeDownloads.remove(key);
      if (mounted) setState(() {});
    }
  }

  Future<QuarkDownload?> _downloadAudio(
      GequbaoSong song, bool allowLowQuality, String key) async {
    try {
      return await _downloader.download(
        song.title,
        song.artist,
        allowLowQuality: allowLowQuality,
        onStatus: (message) {
          if (!mounted) return;
          setState(() => _activeDownloads[key] = '$message · ${song.title}');
        },
      );
    } on DownloadCancelled {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = _activeDownloads.values.toList(growable: false);
    final statusText = active.isEmpty
        ? null
        : active.length == 1
            ? active.single
            : '${active.last}（另有 ${active.length - 1} 项）';
    if (widget.keyword.isEmpty && statusText == null)
      return const SliverToBoxAdapter();
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 20, bottom: 8),
            child: Row(
              children: [
                Expanded(
                    child: Text('网络结果',
                        style: Theme.of(context).textTheme.titleLarge)),
                if (_searching)
                  TextButton(
                    onPressed: _cancelSearch,
                    child: const Text('取消搜索'),
                  )
                else if (_neteaseSong == null && _songs.isNotEmpty)
                  Text('${_songs.length} 首',
                      style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ),
        if (_rewrittenKeyword != null)
          SliverToBoxAdapter(
            child:
                _OnlineStatus(message: '没有直接匹配的结果，已按「$_rewrittenKeyword」重新检索。'),
          ),
        if (_neteaseSong case final song?)
          SliverToBoxAdapter(
            child: _NeteaseCard(
              song: song,
              downloadingSong: _activeDownloads
                  .containsKey('netease:${_DownloadKind.song.name}:${song.id}'),
              downloadingLyrics: _activeDownloads.containsKey(
                  'netease:${_DownloadKind.lyrics.name}:${song.id}'),
              onSong: _canDownloadSong
                  ? () => _downloadNetease(song, _DownloadKind.song)
                  : null,
              onLyrics: () => _downloadNetease(song, _DownloadKind.lyrics),
            ),
          ),
        if (_canDownloadSong && (_songs.isNotEmpty || _neteaseSong != null))
          SliverToBoxAdapter(
            child: CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('允许低音质'),
              subtitle: const Text(
                  '也可保存低于 ${QuarkAccessService.minimumBitrateKbps} kbps 或音质未知的歌曲'),
              value: _allowLowQuality,
              onChanged: (value) =>
                  setState(() => _allowLowQuality = value ?? false),
            ),
          ),
        if (statusText != null)
          SliverToBoxAdapter(
              child: _OnlineStatus(message: statusText, loading: true)),
        if (_searching)
          const SliverToBoxAdapter(
              child: _OnlineStatus(message: '正在搜索歌曲…', loading: true))
        else if (_searchError case final error?)
          SliverToBoxAdapter(
            child: _OnlineStatus(
              message: '搜索失败，$error',
              onRetry: () {
                setState(() {
                  _searching = true;
                  _searchError = null;
                });
                _search(widget.keyword.trim(), ++_searchToken);
              },
            ),
          )
        else if (_songs.isEmpty &&
            _neteaseSong == null &&
            widget.keyword.isNotEmpty)
          const SliverToBoxAdapter(
              child: _OnlineStatus(message: '没有找到匹配的歌曲。试试其他歌名或歌手。'))
        else if (widget.layout == MusicResultLayout.grid)
          SliverLayoutBuilder(
            builder: (context, constraints) => SliverGrid.builder(
              gridDelegate:
                  musicResultGridDelegate(context, constraints.crossAxisExtent),
              itemCount: _songs.length,
              itemBuilder: (context, index) =>
                  _result(_songs[index], grid: true),
            ),
          )
        else
          SliverList.separated(
            itemCount: _songs.length,
            itemBuilder: (context, index) =>
                _result(_songs[index], grid: false),
            separatorBuilder: (context, index) => const Divider(height: 1),
          ),
      ],
    );
  }

  Widget _result(GequbaoSong song, {required bool grid}) => _SongResult(
        title: song.title,
        artist: song.artist.isEmpty ? '未知艺术家' : song.artist,
        grid: grid,
        showSongAction: _canDownloadSong,
        busySong: _activeDownloads
            .containsKey(_downloadKey(song, _DownloadKind.song)),
        busyLyrics: _activeDownloads
            .containsKey(_downloadKey(song, _DownloadKind.lyrics)),
        onSong: () => _download(song, _DownloadKind.song),
        onLyrics: () => _download(song, _DownloadKind.lyrics),
      );
}

class _SongResult extends StatelessWidget {
  const _SongResult({
    required this.title,
    required this.artist,
    required this.grid,
    required this.showSongAction,
    required this.busySong,
    required this.busyLyrics,
    required this.onSong,
    required this.onLyrics,
  });

  final String title;
  final String artist;
  final bool grid;
  final bool showSongAction;
  final bool busySong;
  final bool busyLyrics;
  final VoidCallback? onSong;
  final VoidCallback? onLyrics;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final titleText = Text(title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: grid ? theme.textTheme.titleSmall : theme.textTheme.titleMedium);
    final artistText = Text(artist,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: (grid ? theme.textTheme.bodySmall : theme.textTheme.bodyMedium)
            ?.copyWith(color: colors.onSurfaceVariant));
    final artwork = _TrackArtwork(tone: Object.hash(title, artist) % 3);
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showSongAction)
          IconButton.filledTonal(
              onPressed: onSong,
              tooltip: busySong ? '正在下载歌曲' : '下载歌曲',
              icon: busySong
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.download_rounded)),
        IconButton(
            onPressed: onLyrics,
            tooltip: busyLyrics ? '正在下载歌词' : '下载歌词',
            icon: busyLyrics
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.lyrics_outlined)),
      ],
    );
    if (!grid) {
      return ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        leading: SizedBox.square(dimension: 46, child: artwork),
        title: titleText,
        subtitle: artistText,
        trailing: actions,
      );
    }
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.55)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(aspectRatio: 1, child: artwork),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [titleText, artistText]),
          ),
          const Spacer(),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 4), child: actions),
          ),
        ],
      ),
    );
  }
}

class _TrackArtwork extends StatelessWidget {
  const _TrackArtwork({required this.tone});

  final int tone;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (sleeve, record) = switch (tone) {
      0 => (colors.primaryContainer, colors.onPrimaryContainer),
      1 => (colors.tertiaryContainer, colors.onTertiaryContainer),
      _ => (colors.secondaryContainer, colors.onSecondaryContainer),
    };
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: ColoredBox(
          color: sleeve,
          child: CustomPaint(painter: _RecordPainter(sleeve, record))),
    );
  }
}

class _RecordPainter extends CustomPainter {
  const _RecordPainter(this.sleeve, this.record);

  final Color sleeve;
  final Color record;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.shortestSide * 0.38;
    final center = Offset(size.width * 0.59, size.height * 0.59);
    final paint = Paint()..color = record.withValues(alpha: 0.88);
    canvas.drawCircle(center, radius, paint);
    paint
      ..color = sleeve.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final groove in [0.55, 0.72, 0.87]) {
      canvas.drawCircle(center, radius * groove, paint);
    }
    paint
      ..style = PaintingStyle.fill
      ..color = sleeve;
    canvas.drawCircle(center, radius * 0.30, paint);
    paint.color = record;
    canvas.drawCircle(center, radius * 0.075, paint);
  }

  @override
  bool shouldRepaint(_RecordPainter oldDelegate) =>
      sleeve != oldDelegate.sleeve || record != oldDelegate.record;
}

/// 粘贴网易云链接或歌曲 ID 时显示的直连结果，不经过夸克分享。
class _NeteaseCard extends StatelessWidget {
  const _NeteaseCard({
    required this.song,
    required this.downloadingSong,
    required this.downloadingLyrics,
    required this.onSong,
    required this.onLyrics,
  });

  final NeteaseSong song;
  final bool downloadingSong;
  final bool downloadingLyrics;
  final VoidCallback? onSong;
  final VoidCallback onLyrics;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final duration = song.duration;
    final label = duration <= Duration.zero
        ? ''
        : '${duration.inMinutes}:${(duration.inSeconds % 60).toString().padLeft(2, '0')}';
    final detail = [
      song.artist,
      song.album,
      if (label.isNotEmpty) label,
    ].join(' · ');
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.55)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Row(
          children: [
            const SizedBox.square(dimension: 46, child: _TrackArtwork(tone: 0)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(song.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium),
                  Text(detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall),
                  Text('网易云音乐直连 · 标准音质',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: colors.primary)),
                ],
              ),
            ),
            IconButton.filledTonal(
                onPressed: downloadingSong ? null : onSong,
                tooltip: downloadingSong ? '正在下载歌曲' : '下载歌曲',
                icon: downloadingSong
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.download_rounded)),
            IconButton(
                onPressed: downloadingLyrics ? null : onLyrics,
                tooltip: downloadingLyrics ? '正在下载歌词' : '下载歌词',
                icon: downloadingLyrics
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.lyrics_outlined)),
          ],
        ),
      ),
    );
  }
}

class _OnlineStatus extends StatelessWidget {
  const _OnlineStatus(
      {required this.message, this.loading = false, this.onRetry});

  final String message;
  final bool loading;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(8)),
      child: Row(
        children: [
          if (loading) ...[
            const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 12),
          ],
          Expanded(
              child: Semantics(
                  liveRegion: true,
                  child: Text(message, style: theme.textTheme.bodyMedium))),
          if (onRetry case final retry?)
            TextButton(onPressed: retry, child: const Text('重试')),
        ],
      ),
    );
  }
}
