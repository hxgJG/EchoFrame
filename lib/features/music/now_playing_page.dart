import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:music_downloader/music_downloader.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../core/models/lumio_settings.dart';
import '../../core/models/media_item.dart';
import '../../core/playback/playback_page_gesture.dart';
import '../../platform/media_library/artwork_loader.dart';
import '../../platform/media_library/cover_color.dart';
import '../../platform/media_library/lyrics_import.dart';
import '../../platform/online_enhancement/online_enhancement_repository.dart';
import '../../shared/widgets/cover_backdrop.dart';
import '../../shared/widgets/lyric_spectrum_background.dart';
import '../../shared/widgets/lyrics_export_action.dart';
import '../../shared/widgets/media_tile.dart';
import '../../shared/widgets/playback_mode_button.dart';
import '../../shared/widgets/scroll_art.dart';
import '../subtitle_workbench/subtitle_workbench_page.dart';
import 'lyric_authoring_page.dart';
import 'lyric_calibration_dialog.dart';
import 'sleep_timer_sheet.dart';

enum _LyricsSource { local, online }

class NowPlayingPage extends StatefulWidget {
  const NowPlayingPage({super.key, required this.state});

  static const routeName = '/now-playing';

  static Route<void> route(LumioAppState state) => MaterialPageRoute<void>(
        settings: const RouteSettings(name: routeName),
        builder: (_) => ListenableBuilder(
          listenable: state,
          builder: (context, _) => NowPlayingPage(state: state),
        ),
      );

  final LumioAppState state;

  @override
  State<NowPlayingPage> createState() => _NowPlayingPageState();
}

class _NowPlayingPageState extends State<NowPlayingPage> {
  Offset _dragDelta = Offset.zero;
  double _dismissOverscroll = 0;

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final item = state.currentItem;
    final scheme = Theme.of(context).colorScheme;
    if (item == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('暂无播放内容')),
      );
    }

    final isVideo = item.kind == MediaKind.video;
    if (isVideo && state.isInPictureInPicture) {
      final textureId = state.videoTextureId;
      return Scaffold(
        backgroundColor: Colors.black,
        body: textureId == null
            ? const Center(
                child: Icon(
                  Icons.play_circle_fill_rounded,
                  color: Colors.white70,
                  size: 64,
                ),
              )
            : _VideoTextureView(
                textureId: textureId,
                aspectRatio: state.videoAspectRatio ?? _videoAspectRatio(item),
              ),
      );
    }
    final page = Scaffold(
      backgroundColor: Colors.transparent,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          tooltip: '收起',
          onPressed: () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
        ),
        title: Text(isVideo ? '视频播放' : '正在播放'),
        actions: <Widget>[
          if (defaultTargetPlatform == TargetPlatform.macOS &&
              !isVideo &&
              item.lyrics.isNotEmpty)
            TextButton.icon(
              onPressed: () => showLyricCalibration(context, state),
              icon: const Icon(Icons.sync_alt_rounded),
              label: const Text('校准歌词'),
            ),
          IconButton(
            tooltip: item.isFavorite ? '取消收藏' : '收藏',
            onPressed: () => state.toggleFavorite(item.id),
            icon: Icon(
              item.isFavorite ? Icons.favorite_rounded : Icons.favorite_border,
              color: item.isFavorite ? scheme.secondary : null,
            ),
          ),
          IconButton(
            tooltip: '更多',
            onPressed: () => _showMoreActions(context, state),
            icon: const Icon(Icons.more_vert_rounded),
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (!isVideo)
            CoverBackdrop(item: item, spectrum: state.audioSpectrum),
          if (defaultTargetPlatform == TargetPlatform.macOS && !isVideo)
            _MacMusicDetails(state: state, item: item)
          else
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanUpdate: isVideo
                  ? null
                  : (details) {
                      _dragDelta += details.delta;
                    },
              onPanEnd: isVideo
                  ? null
                  : (_) {
                      final action = resolvePlaybackPageGesture(
                        deltaX: _dragDelta.dx,
                        deltaY: _dragDelta.dy,
                      );
                      _dragDelta = Offset.zero;
                      switch (action) {
                        case PlaybackPageGestureAction.none:
                          break;
                        case PlaybackPageGestureAction.toggleView:
                          state.togglePlaybackView();
                        case PlaybackPageGestureAction.dismiss:
                          Navigator.of(context).maybePop();
                      }
                    },
              onPanCancel: () {
                _dragDelta = Offset.zero;
              },
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  if (notification is OverscrollNotification &&
                      notification.overscroll < 0) {
                    _dismissOverscroll -= notification.overscroll;
                    if (_dismissOverscroll >= 72) {
                      _dismissOverscroll = 0;
                      Navigator.of(context).maybePop();
                    }
                  } else if (notification is ScrollEndNotification) {
                    _dismissOverscroll = 0;
                  }
                  return false;
                },
                child: ListView(
                  padding: EdgeInsets.fromLTRB(
                    22,
                    MediaQuery.paddingOf(context).top + kToolbarHeight + 8,
                    22,
                    28,
                  ),
                  children: <Widget>[
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: isVideo || state.playbackView == PlaybackView.video
                          ? _VideoStage(
                              state: state,
                              item: item,
                              textureId: state.videoTextureId,
                              subtitleText: state.currentSubtitleText,
                            )
                          : state.playbackView == PlaybackView.lyrics
                              ? _LyricsStage(state: state, item: item)
                              : _ArtworkStage(
                                  item: item,
                                  online: state.settings.autoArtwork),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: Theme.of(
                        context,
                      )
                          .textTheme
                          .headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      isVideo ? item.subtitle : item.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    const SizedBox(height: 24),
                    if (!isVideo && state.playbackError != null)
                      Card(
                        child: ListTile(
                          leading: const Icon(Icons.error_outline_rounded),
                          title: const Text('播放失败'),
                          subtitle: Text(
                              _playbackFailureSummary(state.playbackError!),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '查看详情',
                                onPressed: () => _showPlaybackError(
                                    context, state.playbackError!, '音频播放错误'),
                                icon: const Icon(Icons.info_outline_rounded),
                              ),
                              IconButton(
                                tooltip: '重新播放',
                                onPressed: () => state.play(item),
                                icon: const Icon(Icons.refresh_rounded),
                              ),
                            ],
                          ),
                        ),
                      ),
                    _ProgressControl(state: state, item: item),
                    const SizedBox(height: 16),
                    _PrimaryControls(state: state),
                    const SizedBox(height: 18),
                    _ToolRow(state: state, item: item),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) state.leaveVideoPlaybackPage();
      },
      child: page,
    );
  }
}

class _MacMusicDetails extends StatelessWidget {
  const _MacMusicDetails({required this.state, required this.item});

  final LumioAppState state;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // 桌面窗口同时限制舞台的宽高，避免正方形封面把播放控制挤出视口。
        final stageHeight = (constraints.maxHeight - 64).clamp(180.0, 420.0);
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: SingleChildScrollView(
              padding:
                  const EdgeInsets.fromLTRB(32, kToolbarHeight + 20, 32, 32),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: SizedBox(
                      height: stageHeight,
                      child: Center(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 220),
                          child: state.playbackView == PlaybackView.lyrics
                              ? _LyricsStage(
                                  state: state,
                                  item: item,
                                  height: stageHeight,
                                )
                              : _ArtworkStage(
                                  item: item,
                                  online: state.settings.autoArtwork),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 48),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        // 歌词模式覆盖了大封面，这里补一个小的，避免整页看不到封面。
                        if (state.playbackView == PlaybackView.lyrics) ...[
                          MediaArtwork(item: item, size: 64),
                          const SizedBox(height: 14),
                        ],
                        Text(
                          item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          item.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 32),
                        _ProgressControl(state: state, item: item),
                        const SizedBox(height: 16),
                        _PrimaryControls(state: state),
                        const SizedBox(height: 18),
                        _ToolRow(state: state, item: item),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ArtworkStage extends StatefulWidget {
  const _ArtworkStage({required this.item, required this.online});

  final MediaItem item;
  final bool online;

  @override
  State<_ArtworkStage> createState() => _ArtworkStageState();
}

class _ArtworkStageState extends State<_ArtworkStage> {
  Object? _identity;
  Future<({Uint8List bytes, int edge})?>? _image;

  Future<({Uint8List bytes, int edge})?> _load(
      String key, MediaItem item, bool online) async {
    final bytes = await artworkCache.load(key);
    if (bytes == null || bytes.isEmpty) return null;
    return detailArtwork.resolve(item, bytes, online);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final key = artworkCacheKeyFor(
        kind: item.kind.name, mediaId: item.id, artworkPath: item.artworkPath);
    final identity = (key, item.title, item.artist, item.album, widget.online);
    if (identity != _identity) {
      _identity = identity;
      _image = _load(key, item, widget.online);
    }
    return Center(
        child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380, maxHeight: 380),
            child: AspectRatio(
              aspectRatio: 1,
              child: FutureBuilder(
                  key: ValueKey(identity),
                  future: _image,
                  builder: (context, snapshot) {
                    final image = snapshot.data;
                    if (image == null)
                      return Center(child: MediaArtwork(item: item, size: 240));
                    final ratio = MediaQuery.devicePixelRatioOf(context);
                    final side =
                        (image.edge * 1.35 / ratio).clamp(200.0, 380.0);
                    return Center(
                        child: SizedBox.square(
                            dimension: side,
                            child: ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: Image.memory(image.bytes,
                                    fit: BoxFit.cover,
                                    filterQuality: FilterQuality.high,
                                    cacheWidth: image.edge > 960 ? 960 : null,
                                    errorBuilder: (_, __, ___) =>
                                        MediaArtwork(item: item, size: 240)))));
                  }),
            )));
  }
}

class _LyricsStage extends StatefulWidget {
  const _LyricsStage(
      {required this.state, required this.item, this.height = 320});

  final LumioAppState state;
  final MediaItem item;
  final double height;

  @override
  State<_LyricsStage> createState() => _LyricsStageState();
}

class _LyricsStageState extends State<_LyricsStage> {
  static const double _lineExtent = 52;
  final ScrollController _scrollController = ScrollController();
  late int _lastLyricIndex;
  CoverPalette? _palette;
  String _paletteKey = '';

  @override
  void initState() {
    super.initState();
    _lastLyricIndex = widget.state.currentLyricIndex;
    widget.state.attachLyricView();
    widget.state.lyricChanges.addListener(_lyricTick);
    _scheduleCurrentLine();
  }

  void _lyricTick() {
    if (!mounted) return;
    final index = widget.state.currentLyricIndex;
    if (index != _lastLyricIndex) {
      setState(() => _lastLyricIndex = index);
      _scheduleCurrentLine();
    }
  }

  @override
  void didUpdateWidget(covariant _LyricsStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 两个 widget 共享可变的 AppState，必须保存行号快照才能检测进度变化。
    final currentIndex = widget.state.currentLyricIndex;
    if (_lastLyricIndex != currentIndex ||
        oldWidget.item.id != widget.item.id ||
        oldWidget.item.lyrics != widget.item.lyrics ||
        oldWidget.height != widget.height) {
      _lastLyricIndex = currentIndex;
      _scheduleCurrentLine();
    }
  }

  @override
  void dispose() {
    widget.state.lyricChanges.removeListener(_lyricTick);
    widget.state.detachLyricView();
    _scrollController.dispose();
    super.dispose();
  }

  /// 当前行颜色跟随封面主色，卡片底色也由同一张封面生成。
  Future<void> _syncPalette() async {
    final key = artworkCacheKeyFor(
      kind: widget.item.kind.name,
      mediaId: widget.item.id,
      artworkPath: widget.item.artworkPath,
    );
    if (key == _paletteKey) return;
    _paletteKey = key;
    final bytes = await artworkForDisplay(key, 120);
    if (!mounted || key != _paletteKey) return;
    final palette = bytes == null ? null : await coverPalette(bytes);
    if (!mounted || key != _paletteKey) return;
    setState(() => _palette = palette);
  }

  void _scheduleCurrentLine() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final currentIndex = widget.state.currentLyricIndex;
      final index = currentIndex < 0 ? 0 : currentIndex;
      if (index >= widget.item.lyrics.length || !_scrollController.hasClients) {
        return;
      }
      final target = (index * _lineExtent -
              _scrollController.position.viewportDimension / 2 +
              _lineExtent / 2)
          .clamp(0.0, _scrollController.position.maxScrollExtent);
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final audioColor = LumioTheme.audioColor(context);
    final textTheme = Theme.of(context).textTheme;
    final lines = widget.item.lyrics;
    final currentIndex = widget.state.currentLyricIndex;
    _syncPalette();
    final palette = _palette;
    final activeColor = palette == null
        ? audioColor
        : readableLyricColor(palette.primary, scheme.surface);
    return Container(
      key: const ValueKey<String>('lyrics'),
      height: widget.height,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Stack(fit: StackFit.expand, children: [
        CoverTintedSurface(item: widget.item),
        LyricSpectrumBackground(
          controller: widget.state.audioSpectrum,
          enabled:
              widget.state.settings.lyricSpectrumEnabled && lines.isNotEmpty,
          colorStyle: widget.state.settings.spectrumColorStyle,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
          child: lines.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '未找到本地歌词',
                        style: textTheme.titleMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 14),
                      OutlinedButton.icon(
                        onPressed: () => _importLyrics(
                          context,
                          widget.state,
                          widget.item,
                        ),
                        icon: const Icon(Icons.upload_file_rounded),
                        label: const Text('导入 LRC 歌词'),
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  controller: _scrollController,
                  itemExtent: _lineExtent,
                  itemCount: lines.length,
                  itemBuilder: (context, index) {
                    final isCurrent = index == currentIndex;
                    final distance = (index - currentIndex).abs();
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      child: Text(
                        lines[index].text,
                        textAlign: TextAlign.center,
                        style: (isCurrent
                                ? textTheme.titleLarge
                                : textTheme.titleMedium)
                            ?.copyWith(
                          color: isCurrent
                              ? activeColor
                              : scheme.onSurface.withValues(
                                  alpha: distance <= 1 ? 0.58 : 0.32,
                                ),
                          fontWeight:
                              isCurrent ? FontWeight.w900 : FontWeight.w700,
                        ),
                      ),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}

class _VideoStage extends StatelessWidget {
  const _VideoStage({
    required this.state,
    required this.item,
    required this.textureId,
    required this.subtitleText,
  });

  final LumioAppState state;
  final MediaItem item;
  final int? textureId;
  final String subtitleText;

  @override
  Widget build(BuildContext context) {
    final videoColor = LumioTheme.videoColor(context);
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Container(
        key: const ValueKey<String>('video'),
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(8),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (textureId == null) ...<Widget>[
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[
                      videoColor.withValues(alpha: 0.8),
                      Colors.black,
                    ],
                  ),
                ),
              ),
              Center(
                child: Icon(
                  Icons.play_circle_fill_rounded,
                  color: Colors.white.withValues(alpha: 0.9),
                  size: 70,
                ),
              ),
            ] else
              _VideoTextureView(
                textureId: textureId!,
                aspectRatio: state.videoAspectRatio ?? _videoAspectRatio(item),
              ),
            Positioned(
              left: 12,
              bottom: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.48),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${item.formatLabel ?? '视频'} • ${item.resolution ?? '自动'}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            Positioned(
              right: 8,
              top: 8,
              child: IconButton.filledTonal(
                tooltip: '全屏',
                onPressed: textureId == null
                    ? null
                    : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => AnimatedBuilder(
                              animation: state,
                              builder: (context, _) =>
                                  _FullscreenVideoPage(state: state),
                            ),
                          ),
                        ),
                icon: const Icon(Icons.fullscreen_rounded),
              ),
            ),
            if (state.platformCapabilities.supportsSubtitleEditing ||
                subtitleText.isNotEmpty)
              Positioned(
                left: 16,
                right: 16,
                bottom: _subtitleBottom(state.settings.subtitlePosition, false),
                child: state.platformCapabilities.supportsSubtitleEditing
                    ? _DesktopSubtitleOverlay(state: state)
                    : _SubtitleOverlayText(
                        text: subtitleText,
                        settings: state.settings,
                      ),
              ),
            if (state.playbackError != null)
              _VideoPlaybackError(state: state, item: item),
          ],
        ),
      ),
    );
  }
}

class _FullscreenVideoPage extends StatefulWidget {
  const _FullscreenVideoPage({required this.state});

  final LumioAppState state;

  @override
  State<_FullscreenVideoPage> createState() => _FullscreenVideoPageState();
}

class _FullscreenVideoPageState extends State<_FullscreenVideoPage> {
  static const Duration _controlsHideDelay = Duration(seconds: 3);

  double _horizontalDrag = 0;
  bool _verticalDragStartedOnLeft = true;
  bool? _landscapeVideo;
  double? _gestureLevel;
  bool _gestureVisible = false;
  int _gestureEpoch = 0;
  Timer? _gestureHideTimer;
  bool _controlsVisible = true;
  late bool _lastIsPlaying;
  Timer? _controlsHideTimer;

  @override
  void initState() {
    super.initState();
    _lastIsPlaying = widget.state.isPlaying;
    widget.state.addListener(_handlePlaybackStateChanged);
    if (_lastIsPlaying) {
      _scheduleControlsHide();
    }
    if (widget.state.platformCapabilities.supportsBrightnessAdjustment) {
      unawaited(widget.state.setVideoFullscreen(true));
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      _syncVideoOrientation();
    }
  }

  @override
  void dispose() {
    _controlsHideTimer?.cancel();
    _gestureHideTimer?.cancel();
    widget.state.removeListener(_handlePlaybackStateChanged);
    if (widget.state.platformCapabilities.supportsBrightnessAdjustment) {
      unawaited(widget.state.setVideoFullscreen(false));
      SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  void _handlePlaybackStateChanged() {
    _syncVideoOrientation();
    final isPlaying = widget.state.isPlaying;
    if (_lastIsPlaying == isPlaying) {
      return;
    }
    _lastIsPlaying = isPlaying;
    if (isPlaying) {
      _showControls();
    } else {
      _showControls(scheduleHide: false);
    }
  }

  void _syncVideoOrientation() {
    if (!widget.state.platformCapabilities.supportsBrightnessAdjustment) return;
    final ratio = widget.state.videoAspectRatio ??
        _videoAspectRatio(widget.state.currentItem);
    final landscape = ratio > 1;
    if (_landscapeVideo == landscape) return;
    _landscapeVideo = landscape;
    SystemChrome.setPreferredOrientations(landscape
        ? const [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight
          ]
        : const [DeviceOrientation.portraitUp]);
  }

  void _startVerticalGesture(DragStartDetails details) {
    _controlsHideTimer?.cancel();
    _gestureHideTimer?.cancel();
    _gestureEpoch++;
    setState(() {
      _verticalDragStartedOnLeft =
          details.localPosition.dx < MediaQuery.sizeOf(context).width / 2;
      _gestureLevel = null;
      _gestureVisible = true;
    });
  }

  void _updateVerticalGesture(DragUpdateDetails details) {
    final epoch = _gestureEpoch;
    final delta = -(details.primaryDelta ?? 0) /
        (MediaQuery.sizeOf(context).height * 0.8);
    final adjustment = _verticalDragStartedOnLeft
        ? widget.state.adjustBrightness(delta)
        : widget.state.adjustVolume(delta);
    unawaited(adjustment.then((level) {
      if (!mounted || epoch != _gestureEpoch || level == null) return;
      setState(() => _gestureLevel = level.clamp(0, 1));
    }));
  }

  void _endVerticalGesture() {
    _gestureHideTimer?.cancel();
    _gestureHideTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => _gestureVisible = false);
    });
    _scheduleControlsHide();
  }

  void _scheduleControlsHide() {
    _controlsHideTimer?.cancel();
    if (!widget.state.isPlaying) {
      return;
    }
    _controlsHideTimer = Timer(_controlsHideDelay, () {
      if (!mounted || !widget.state.isPlaying) {
        return;
      }
      setState(() => _controlsVisible = false);
    });
  }

  void _showControls({bool scheduleHide = true}) {
    _controlsHideTimer?.cancel();
    if (mounted && !_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    if (scheduleHide) {
      _scheduleControlsHide();
    }
  }

  void _toggleControls() {
    _controlsHideTimer?.cancel();
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) {
      _scheduleControlsHide();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final item = state.currentItem;
    final textureId = state.videoTextureId;
    final canAdjust = state.platformCapabilities.supportsBrightnessAdjustment &&
        MediaQuery.orientationOf(context) == Orientation.landscape;
    return Scaffold(
      backgroundColor: Colors.black,
      body: MouseRegion(
        onHover: (_) => _showControls(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleControls,
          onHorizontalDragStart: (_) {
            _horizontalDrag = 0;
            _showControls(scheduleHide: false);
          },
          onHorizontalDragUpdate: (details) {
            _horizontalDrag += details.primaryDelta ?? 0;
          },
          onHorizontalDragEnd: (_) {
            final media = state.currentItem;
            if (media != null && _horizontalDrag.abs() >= 24) {
              final deltaMs = _horizontalDrag * 45;
              final nextPosition =
                  state.position + Duration(milliseconds: deltaMs.round());
              state.seekToFraction(
                media.duration.inMilliseconds == 0
                    ? 0
                    : nextPosition.inMilliseconds /
                        media.duration.inMilliseconds,
              );
            }
            _horizontalDrag = 0;
            _scheduleControlsHide();
          },
          onHorizontalDragCancel: () {
            _horizontalDrag = 0;
            _scheduleControlsHide();
          },
          onVerticalDragStart: canAdjust ? _startVerticalGesture : null,
          onVerticalDragUpdate: canAdjust ? _updateVerticalGesture : null,
          onVerticalDragEnd: canAdjust ? (_) => _endVerticalGesture() : null,
          onVerticalDragCancel: canAdjust ? _endVerticalGesture : null,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              if (textureId == null)
                const Center(
                  child: Icon(
                    Icons.play_circle_fill_rounded,
                    color: Colors.white70,
                    size: 80,
                  ),
                )
              else
                _VideoTextureView(
                  textureId: textureId,
                  aspectRatio:
                      state.videoAspectRatio ?? _videoAspectRatio(item),
                ),
              if (state.platformCapabilities.supportsSubtitleEditing ||
                  state.currentSubtitleText.isNotEmpty)
                Positioned(
                  left: 24,
                  right: 24,
                  bottom: _subtitleBottom(
                        state.settings.subtitlePosition,
                        true,
                      ) -
                      (_controlsVisible ? 0 : 72) +
                      MediaQuery.paddingOf(context).bottom,
                  child: state.platformCapabilities.supportsSubtitleEditing
                      ? _DesktopSubtitleOverlay(state: state)
                      : _SubtitleOverlayText(
                          text: state.currentSubtitleText,
                          settings: state.settings,
                        ),
                ),
              if (state.playbackError != null && item != null)
                _VideoPlaybackError(state: state, item: item),
              Positioned(
                left: 8,
                right: 8,
                top: 8,
                child: IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: AnimatedOpacity(
                    opacity: _controlsVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: SafeArea(
                      bottom: false,
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: IconButton(
                          tooltip: '退出全屏',
                          onPressed: () => Navigator.of(context).maybePop(),
                          icon: const Icon(
                            Icons.fullscreen_exit_rounded,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: AnimatedOpacity(
                    opacity: _controlsVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: MouseRegion(
                      onEnter: (_) => _showControls(scheduleHide: false),
                      onExit: (_) => _showControls(),
                      child: Listener(
                        onPointerDown: (_) =>
                            _showControls(scheduleHide: false),
                        onPointerUp: (_) => _scheduleControlsHide(),
                        child: item == null
                            ? const SizedBox.shrink()
                            : _FullscreenControlBar(state: state, item: item),
                      ),
                    ),
                  ),
                ),
              ),
              if (_gestureVisible)
                Center(
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 12),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                              _verticalDragStartedOnLeft
                                  ? Icons.brightness_6_rounded
                                  : Icons.volume_up_rounded,
                              color: Colors.white),
                          const SizedBox(width: 10),
                          Text(
                            '${_verticalDragStartedOnLeft ? '亮度' : '音量'}'
                            '${_gestureLevel == null ? '' : ' ${(_gestureLevel! * 100).round()}%'}',
                            style: const TextStyle(color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VideoPlaybackError extends StatelessWidget {
  const _VideoPlaybackError({required this.state, required this.item});

  final LumioAppState state;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final message = state.playbackError ?? '视频播放失败。';
    return ColoredBox(
      color: Colors.black.withValues(alpha: 0.85),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('视频播放失败',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Text(_playbackFailureSummary(message),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70, fontSize: 12)),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_isMediaPermissionError(message))
                    TextButton(
                      onPressed: () => _openMediaPermissions(context),
                      child: const Text('检查权限',
                          style: TextStyle(color: Colors.white)),
                    ),
                  TextButton(
                      onPressed: () => state.play(item),
                      child: const Text('重新播放',
                          style: TextStyle(color: Colors.white))),
                  TextButton(
                    onPressed: () =>
                        _showPlaybackError(context, message, '视频播放错误'),
                    child: const Text('查看详情',
                        style: TextStyle(color: Colors.white70)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

bool _isMediaPermissionError(String message) =>
    defaultTargetPlatform == TargetPlatform.android &&
    RegExp(r'IO_NO_PERMISSION|EACCES|SecurityException|mediaPermissionDenied|媒体访问未获授权',
            caseSensitive: false)
        .hasMatch(message);

String _playbackFailureSummary(String message) =>
    _isMediaPermissionError(message)
        ? '无法读取此媒体，请检查访问权限；若仅允许部分视频，请将此视频加入授权范围。'
        : message;

Future<void> _openMediaPermissions(BuildContext context) async {
  try {
    await const MethodChannel('lumio/playback')
        .invokeMethod<void>('openMediaPermissions');
  } on Object {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('请在系统设置 → 应用 → Lumio → 权限中允许访问所需媒体，然后返回重新播放。')));
    }
  }
}

Future<void> _showPlaybackError(
    BuildContext context, String message, String title) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: SelectableText(message)),
      actions: [
        if (_isMediaPermissionError(message))
          TextButton(
              onPressed: () => _openMediaPermissions(context),
              child: const Text('检查权限')),
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭')),
      ],
    ),
  );
}

class _VideoTextureView extends StatelessWidget {
  const _VideoTextureView({
    required this.textureId,
    required this.aspectRatio,
  });

  final int textureId;
  final double aspectRatio;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width;
          return FittedBox(
            child: SizedBox(
              width: width,
              height: width / aspectRatio,
              child: Texture(textureId: textureId),
            ),
          );
        },
      ),
    );
  }
}

class _DesktopSubtitleOverlay extends StatelessWidget {
  const _DesktopSubtitleOverlay({required this.state});
  final LumioAppState state;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: state.subtitleChanges,
        builder: (_, __, ___) {
          final text = state.currentSubtitleText;
          if (text.isEmpty) return const SizedBox.shrink();
          return ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: SingleChildScrollView(
                  child: _SubtitleOverlayText(
                      text: text, settings: state.settings, maxLines: null)));
        },
      );
}

class _SubtitleOverlayText extends StatelessWidget {
  const _SubtitleOverlayText(
      {required this.text, required this.settings, this.maxLines = 3});

  final String text;
  final LumioSettings settings;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      maxLines: maxLines,
      overflow: maxLines == null ? TextOverflow.clip : TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: TextStyle(
        color: _subtitleColor(settings.subtitleTextColor),
        fontSize: settings.subtitleFontSize,
        fontWeight: FontWeight.w800,
        shadows: const <Shadow>[
          Shadow(
            blurRadius: 4,
            offset: Offset(0, 1),
          ),
        ],
      ),
    );
  }
}

Color _subtitleColor(SubtitleTextColor color) {
  return switch (color) {
    SubtitleTextColor.white => Colors.white,
    SubtitleTextColor.yellow => const Color(0xFFFFF176),
    SubtitleTextColor.cyan => const Color(0xFF80DEEA),
  };
}

double _videoAspectRatio(MediaItem? item) {
  final resolution = item?.resolution;
  if (resolution == null) {
    return 16 / 9;
  }
  final parts = resolution.toLowerCase().split(RegExp(r'[x×]'));
  if (parts.length != 2) {
    return 16 / 9;
  }
  final width = double.tryParse(parts[0]);
  final height = double.tryParse(parts[1]);
  if (width == null ||
      height == null ||
      !width.isFinite ||
      !height.isFinite ||
      width <= 0 ||
      height <= 0) {
    return 16 / 9;
  }
  return width / height;
}

double _subtitleBottom(SubtitlePosition position, bool fullscreen) {
  return switch (position) {
    SubtitlePosition.low => fullscreen ? 116 : 52,
    SubtitlePosition.middle => fullscreen ? 180 : 104,
    SubtitlePosition.high => fullscreen ? 260 : 164,
  };
}

class _FullscreenControlBar extends StatelessWidget {
  const _FullscreenControlBar({required this.state, required this.item});

  final LumioAppState state;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final fraction = item.duration.inMilliseconds == 0
        ? 0.0
        : (state.position.inMilliseconds / item.duration.inMilliseconds)
            .clamp(0, 1)
            .toDouble();
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent,
            Colors.black.withValues(alpha: 0.65),
            Colors.black.withValues(alpha: 0.9)
          ],
          stops: const [0, 0.45, 1],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Row(
                children: <Widget>[
                  Text(
                    formatDuration(state.position),
                    style: const TextStyle(
                      color: Colors.white70,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      value: fraction,
                      onChanged: state.seekToFraction,
                    ),
                  ),
                  Text(
                    formatDuration(item.duration),
                    style: const TextStyle(
                      color: Colors.white70,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  IconButton(
                    tooltip: '上一个',
                    onPressed: state.previous,
                    icon: const ScrollIcon(
                      Icons.skip_previous_rounded,
                      color: Colors.white,
                      size: 30,
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: Colors.black,
                      shape: const CircleBorder(),
                      padding: const EdgeInsets.all(12),
                    ),
                    onPressed: state.togglePlaying,
                    child: Icon(
                      state.isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 30,
                    ),
                  ),
                  const SizedBox(width: 12),
                  IconButton(
                    tooltip: '下一个',
                    onPressed: state.next,
                    icon: const ScrollIcon(
                      Icons.skip_next_rounded,
                      color: Colors.white,
                      size: 30,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProgressControl extends StatelessWidget {
  const _ProgressControl({required this.state, required this.item});

  final LumioAppState state;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mediaColor = LumioTheme.mediaColor(item.kind, context);
    final fraction = item.duration.inMilliseconds == 0
        ? 0.0
        : state.position.inMilliseconds / item.duration.inMilliseconds;
    return Column(
      children: <Widget>[
        Slider(
          value: fraction.clamp(0, 1),
          activeColor: mediaColor,
          onChanged: state.seekToFraction,
        ),
        Row(
          children: <Widget>[
            Text(
              formatDuration(state.position),
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const Spacer(),
            Text(
              formatDuration(item.duration),
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ],
    );
  }
}

class _PrimaryControls extends StatelessWidget {
  const _PrimaryControls({required this.state});

  final LumioAppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final current = state.currentItem;
    final mediaColor = current == null
        ? scheme.primary
        : LumioTheme.mediaColor(current.kind, context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: <Widget>[
        PlaybackModeButton(state: state, color: mediaColor),
        IconButton(
          tooltip: '上一首',
          onPressed: state.previous,
          icon: const ScrollIcon(Icons.skip_previous_rounded, size: 34),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: current == null
                ? scheme.brightness == Brightness.light
                    ? scheme.primaryContainer
                    : scheme.primary
                : LumioTheme.mediaContainerColor(current.kind, context),
            foregroundColor: LumioTheme.onMediaColor(context),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            padding: const EdgeInsets.all(18),
          ),
          onPressed: state.togglePlaying,
          child: Icon(
            state.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
            size: 36,
          ),
        ),
        IconButton(
          tooltip: '下一首',
          onPressed: state.next,
          icon: const ScrollIcon(Icons.skip_next_rounded, size: 34),
        ),
      ],
    );
  }
}

class _ToolRow extends StatelessWidget {
  const _ToolRow({required this.state, required this.item});

  final LumioAppState state;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final isVideo = item.kind == MediaKind.video;
    final mediaColor = LumioTheme.mediaColor(item.kind, context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: <Widget>[
        IconButton(
          tooltip: '收起',
          onPressed: () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
        ),
        if (!isVideo || state.platformCapabilities.supportsPictureInPicture)
          IconButton(
            tooltip: isVideo ? '小窗播放' : '封面/歌词',
            onPressed: isVideo
                ? state.enterPictureInPicture
                : state.togglePlaybackView,
            icon: Icon(
              isVideo
                  ? Icons.picture_in_picture_alt_rounded
                  : Icons.lyrics_rounded,
              color: mediaColor,
            ),
          ),
        if (!isVideo && item.mvVideoId == null)
          IconButton(
            tooltip: '找 MV',
            onPressed: () => _findMvFor(context, state, item),
            icon: Icon(Icons.movie_outlined, color: mediaColor),
          ),
        if (state.sleepTimerActive)
          IconButton(
            tooltip: '定时关闭：${state.sleepTimerLabel}',
            onPressed: () => showSleepTimerSheet(context, state),
            icon: Icon(Icons.bedtime_rounded, color: mediaColor),
          ),
        if (isVideo && item.mvForAudioId != null)
          IconButton(
            tooltip: '回到歌曲',
            onPressed: () {
              final song = state.mediaForId(item.mvForAudioId!);
              if (song != null) state.play(song);
            },
            icon: Icon(Icons.music_note_rounded, color: mediaColor),
          ),
        if (isVideo && item.mvForAudioId != null)
          IconButton(
            tooltip: '回到歌曲',
            onPressed: () {
              final song = state.mediaForId(item.mvForAudioId!);
              if (song != null) state.play(song);
            },
            icon: Icon(Icons.music_note_rounded, color: mediaColor),
          ),
        if (!isVideo && item.mvVideoId != null)
          IconButton(
            tooltip: '播放 MV',
            onPressed: () {
              final video = state.mediaForId(item.mvVideoId!);
              if (video != null) state.play(video);
            },
            icon: Icon(Icons.movie_creation_outlined, color: mediaColor),
          ),
        IconButton(
          tooltip: item.isFavorite ? '取消收藏' : '收藏',
          onPressed: () => state.toggleFavorite(item.id),
          icon: Icon(
            item.isFavorite ? Icons.favorite_rounded : Icons.favorite_border,
          ),
        ),
        IconButton(
          tooltip: '查看队列',
          onPressed: () {
            Navigator.of(context).maybePop();
            state.selectSection(AppSection.playlists);
          },
          icon: const Icon(Icons.queue_music_rounded),
        ),
        IconButton(
          tooltip: '更多',
          onPressed: () => _showMoreActions(context, state),
          icon: const Icon(Icons.more_horiz_rounded),
        ),
      ],
    );
  }
}

void _showMoreActions(BuildContext context, LumioAppState state) {
  final pageContext = context;
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
        child: ListView(
          shrinkWrap: true,
          children: <Widget>[
            if (state.currentItem?.kind == MediaKind.audio)
              ListTile(
                leading: const Icon(Icons.edit_note_rounded),
                title: const Text('制作歌词 / 继续草稿'),
                onTap: () {
                  final item = state.currentItem!;
                  Navigator.of(context).pop();
                  Navigator.of(pageContext).push(MaterialPageRoute<void>(
                      builder: (_) =>
                          LyricAuthoringPage(state: state, item: item)));
                },
              ),
            ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: const Text('定时关闭'),
              subtitle: Text(state.sleepTimerLabel),
              onTap: () {
                Navigator.of(context).pop();
                showSleepTimerSheet(pageContext, state);
              },
            ),
            if (state.currentItem?.kind == MediaKind.audio) ...[
              ListTile(
                leading: const Icon(Icons.image_outlined),
                title: const Text('换一张封面'),
                subtitle: const Text('联网找一张同名专辑的另一张封面'),
                onTap: () async {
                  final item = state.currentItem!;
                  Navigator.of(context).pop();
                  final message = await state.changeArtwork(item.id);
                  if (!pageContext.mounted) return;
                  ScaffoldMessenger.of(pageContext)
                      .showSnackBar(SnackBar(content: Text(message)));
                },
              ),
              ListTile(
                leading: const Icon(Icons.translate_rounded),
                title: Text(state.currentItem?.lyrics.isNotEmpty == true
                    ? '歌词转繁体'
                    : '歌词转繁体（暂无歌词）'),
                subtitle: const Text('优先换一份繁体版本，找不到才本地转换'),
                onTap: state.currentItem?.lyrics.isEmpty == true
                    ? null
                    : () async {
                        final item = state.currentItem!;
                        Navigator.of(context).pop();
                        final message = await state.swapOnlineLyrics(item.id,
                            traditional: true);
                        if (!pageContext.mounted) return;
                        ScaffoldMessenger.of(pageContext)
                            .showSnackBar(SnackBar(content: Text(message)));
                      },
              ),
              if (state.currentItem?.lyrics.isNotEmpty == true)
                ListTile(
                  leading: const Icon(Icons.translate_outlined),
                  title: const Text('歌词转简体'),
                  subtitle: const Text('优先换一份简体版本，找不到才本地转换'),
                  onTap: () async {
                    final item = state.currentItem!;
                    Navigator.of(context).pop();
                    final message = await state.swapOnlineLyrics(item.id,
                        traditional: false);
                    if (!pageContext.mounted) return;
                    ScaffoldMessenger.of(pageContext)
                        .showSnackBar(SnackBar(content: Text(message)));
                  },
                ),
            ],
            if (state.currentItem?.kind == MediaKind.video &&
                state.platformCapabilities.supportsSubtitleEditing) ...[
              ListTile(
                  leading: const Icon(Icons.subtitles_outlined),
                  title: const Text('编辑 / 校准字幕'),
                  subtitle: const Text('打开独立字幕工作台，也可导出带字幕视频'),
                  onTap: () {
                    final item = state.currentItem!;
                    Navigator.pop(context);
                    openSubtitleWorkbench(pageContext, state, item: item);
                  }),
              ListTile(
                  leading: const Icon(Icons.closed_caption),
                  title: Text(
                      state.currentItem!.subtitleState['visible'] == false
                          ? '显示字幕'
                          : '隐藏字幕'),
                  onTap: () async {
                    final item = state.currentItem!;
                    Navigator.pop(context);
                    try {
                      await state.setVideoSubtitlesVisible(
                          item.id, item.subtitleState['visible'] == false);
                    } catch (e) {
                      if (pageContext.mounted)
                        ScaffoldMessenger.of(pageContext)
                            .showSnackBar(SnackBar(content: Text('$e')));
                    }
                  }),
            ],
            ListTile(
              leading: const Icon(Icons.looks_one_rounded),
              title: const Text('设置 A 点'),
              subtitle: Text('当前位置 ${formatDuration(state.position)}'),
              onTap: () {
                state.setAbLoopStart();
                Navigator.of(context).pop();
              },
            ),
            ListTile(
              leading: const Icon(Icons.looks_two_rounded),
              title: const Text('设置 B 点'),
              subtitle: Text(state.abLoopLabel),
              onTap: () {
                state.setAbLoopEnd();
                Navigator.of(context).pop();
              },
            ),
            ListTile(
              leading: const Icon(Icons.clear_rounded),
              title: const Text('清除 AB 循环'),
              subtitle: Text(state.abLoopLabel),
              onTap: () {
                state.clearAbLoop();
                Navigator.of(context).pop();
              },
            ),
            if (state.currentItem != null)
              ListTile(
                leading: const Icon(Icons.edit_rounded),
                title: const Text('编辑媒体信息'),
                subtitle: Text(state.currentItem!.title),
                onTap: () {
                  final item = state.currentItem!;
                  Navigator.of(context).pop();
                  _showMetadataDialog(context, state, item);
                },
              ),
            if (state.currentItem case final item?
                when item.kind == MediaKind.audio)
              ListTile(
                leading: const Icon(Icons.upload_file_rounded),
                title: Text(item.lyrics.isEmpty ? '导入歌词' : '替换歌词'),
                subtitle: const Text('选择单独的 LRC 歌词文件'),
                onTap: () async {
                  Navigator.of(context).pop();
                  final choice = await showModalBottomSheet<_LyricsSource>(
                    context: pageContext,
                    showDragHandle: true,
                    builder: (context) => SafeArea(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          ListTile(
                            leading: const Icon(Icons.upload_file_rounded),
                            title: const Text('从本地导入'),
                            subtitle: const Text('选择单独的 LRC 歌词文件'),
                            onTap: () =>
                                Navigator.pop(context, _LyricsSource.local),
                          ),
                          ListTile(
                            leading: const Icon(Icons.cloud_download_rounded),
                            title: const Text('从网络下载'),
                            onTap: () =>
                                Navigator.pop(context, _LyricsSource.online),
                          ),
                        ],
                      ),
                    ),
                  );
                  if (!pageContext.mounted || choice == null) return;
                  if (choice == _LyricsSource.local) {
                    await _importLyrics(pageContext, state, item);
                  } else {
                    await _downloadOnlineLyrics(pageContext, state, item);
                  }
                },
              ),
            if (state.currentItem case final item?
                when item.kind == MediaKind.audio && item.lyrics.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: const Text('导出当前歌词'),
                subtitle: const Text('LRC 文件，包含已保存的单曲校准'),
                enabled: !state.isExportingLyrics,
                onTap: () {
                  Navigator.of(context).pop();
                  runLyricsExport(pageContext, state, mediaId: item.id);
                },
              ),
            if (state.currentItem case final item?
                when item.kind == MediaKind.audio && item.lyrics.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.lyrics_outlined),
                title: const Text('移除歌词'),
                onTap: () {
                  state.removeLyrics(item.id);
                  Navigator.of(context).pop();
                  ScaffoldMessenger.of(pageContext).showSnackBar(
                    const SnackBar(content: Text('已移除当前歌曲的歌词。')),
                  );
                },
              ),
          ],
        ),
      ),
    ),
  );
}

Future<void> _importLyrics(
  BuildContext context,
  LumioAppState state,
  MediaItem item,
) async {
  final result = await state.importLyrics(item.id);
  if (!context.mounted || result.status == LyricsImportStatus.cancelled) {
    return;
  }
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        result.message.isEmpty
            ? result.didImport
                ? '歌词已导入。'
                : '歌词导入失败。'
            : result.message,
      ),
    ),
  );
}

Future<void> _downloadOnlineLyrics(
  BuildContext context,
  LumioAppState state,
  MediaItem item,
) {
  return showMusicDownloader(
    context,
    keyword: [item.title, item.artist]
        .where((value) => value.trim().isNotEmpty)
        .join(' '),
    saveLyrics: (song, lyrics) => state.saveOnlineLyrics(
      songId: song.id,
      title: song.title,
      artist: song.artist,
      lyricsText: lyrics,
      mediaId: item.id,
    ),
  );
}

Future<void> _showMetadataDialog(
  BuildContext context,
  LumioAppState state,
  MediaItem item,
) async {
  final titleController = TextEditingController(text: item.title);
  final artistController = TextEditingController(text: item.artist);
  final albumController = TextEditingController(text: item.album);
  final saved = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('编辑媒体信息'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          TextField(
            controller: titleController,
            autofocus: true,
            decoration: const InputDecoration(labelText: '标题'),
            textInputAction: TextInputAction.next,
          ),
          TextField(
            controller: artistController,
            decoration: const InputDecoration(labelText: '艺术家'),
            textInputAction: TextInputAction.next,
          ),
          TextField(
            controller: albumController,
            decoration: const InputDecoration(labelText: '专辑'),
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => Navigator.of(context).pop(true),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('保存'),
        ),
      ],
    ),
  );
  final title = titleController.text;
  final artist = artistController.text;
  final album = albumController.text;
  titleController.dispose();
  artistController.dispose();
  albumController.dispose();
  if (saved == true) {
    state.updateMediaMetadata(
      item.id,
      title: title,
      artist: artist,
      album: album,
    );
  }
}

/// 播放页手动找 MV：确认后走三家取最高清晰度。
Future<void> _findMvFor(
    BuildContext context, LumioAppState state, MediaItem item) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('找《${item.title}》的 MV'),
      content: const Text('将从 QQ 音乐、网易云、酷狗挑最高清晰度（优先 720p 以上）下载到视频库，并和这首歌关联。'),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消')),
        FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('开始下载')),
      ],
    ),
  );
  if (confirmed != true) return;
  final message = await state.downloadMv(item);
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
