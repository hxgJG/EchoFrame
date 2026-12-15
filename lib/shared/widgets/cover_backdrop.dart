import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/models/media_item.dart';
import '../../platform/media_library/artwork_loader.dart';
import '../../platform/media_library/cover_color.dart';
import '../../platform/playback/audio_spectrum_controller.dart';

/// 播放详情页背景：封面高斯模糊 + 封面主色渐变 + 光晕，可选叠加律动频谱。
///
/// 颜色只从当前封面取，切换歌曲时淡入淡出；图片和取色都走已有的封面缓存，
/// 不额外下载。
class CoverBackdrop extends StatefulWidget {
  const CoverBackdrop({
    super.key,
    required this.item,
    required this.spectrum,
    this.spectrumEnabled = true,
  });

  final MediaItem item;
  final AudioSpectrumController spectrum;
  final bool spectrumEnabled;

  @override
  State<CoverBackdrop> createState() => _CoverBackdropState();
}

typedef _BackdropData = ({Uint8List bytes, CoverPalette? palette});

class _CoverBackdropState extends State<CoverBackdrop> {
  String _key = '';
  Future<_BackdropData?>? _data;

  /// 滤镜对象保持不变，父级重建时不会让模糊层重新光栅化。
  final ui.ImageFilter _blur =
      ui.ImageFilter.blur(sigmaX: 42, sigmaY: 42, tileMode: TileMode.clamp);

  Future<_BackdropData?> _load(String key) async {
    final bytes = await artworkForDisplay(key, 360);
    if (bytes == null || bytes.isEmpty) return null;
    return (bytes: bytes, palette: await coverPalette(bytes));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final key = artworkCacheKeyFor(
      kind: widget.item.kind.name,
      mediaId: widget.item.id,
      artworkPath: widget.item.artworkPath,
    );
    if (key != _key) {
      _key = key;
      _data = _load(key);
    }
    final base = scheme.surface;
    return RepaintBoundary(
      child: FutureBuilder<_BackdropData?>(
        future: _data,
        builder: (context, snapshot) {
          final data = snapshot.data;
          final primary = data?.palette?.primary ?? scheme.primary;
          final accent = data?.palette?.accent ?? scheme.tertiary;
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 650),
            child: Stack(
              key: ValueKey(key),
              fit: StackFit.expand,
              children: [
                if (data != null)
                  ImageFiltered(
                    imageFilter: _blur,
                    child: Transform.scale(
                      scale: 1.4,
                      child: Image.memory(
                        data.bytes,
                        fit: BoxFit.cover,
                        cacheWidth: 360,
                        gaplessPlayback: true,
                        opacity: AlwaysStoppedAnimation(dark ? .72 : .62),
                      ),
                    ),
                  ),
                // 主色光晕，压在模糊封面之上、文字之下。
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(-0.85, -0.95),
                      radius: 1.1,
                      colors: [
                        primary.withValues(alpha: dark ? .46 : .34),
                        primary.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0.95, 0.95),
                      radius: 1.0,
                      colors: [
                        accent.withValues(alpha: dark ? .34 : .26),
                        accent.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
                // 收敛到主题底色，保证标题、歌手和控件始终可读。
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        base.withValues(alpha: dark ? .52 : .58),
                        base.withValues(alpha: dark ? .80 : .84),
                        base.withValues(alpha: dark ? .93 : .95),
                      ],
                      stops: const [0, .55, 1],
                    ),
                  ),
                ),
                if (widget.spectrumEnabled && data != null)
                  _CoverSpectrum(
                    controller: widget.spectrum,
                    primary: primary,
                    accent: accent,
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _CoverSpectrum extends StatefulWidget {
  const _CoverSpectrum({
    required this.controller,
    required this.primary,
    required this.accent,
  });

  final AudioSpectrumController controller;
  final Color primary;
  final Color accent;

  @override
  State<_CoverSpectrum> createState() => _CoverSpectrumState();
}

class _CoverSpectrumState extends State<_CoverSpectrum> {
  static const _bars = 32;
  final _frame = ValueNotifier<List<double>>(List<double>.filled(_bars, 0));
  List<double> _target = List<double>.filled(_bars, 0);
  Timer? _timer;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_receive);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _CoverSpectrum oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final visible = TickerMode.of(context) &&
        !MediaQuery.disableAnimationsOf(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    if (visible == _visible) return;
    _visible = visible;
    widget.controller.setVisible(this, visible);
    if (!visible) {
      _timer?.cancel();
      _timer = null;
      _target = List<double>.filled(_bars, 0);
      _frame.value = List<double>.filled(_bars, 0);
    } else {
      _receive();
    }
  }

  void _receive() {
    if (!_visible) return;
    final bands = widget.controller.value;
    if (bands.isEmpty) return;
    _target = List<double>.generate(_bars, (index) {
      final position = index / (_bars - 1) * (bands.length - 1);
      final low = position.floor();
      final high = math.min(bands.length - 1, low + 1);
      final t = position - low;
      return bands[low] * (1 - t) + bands[high] * t;
    });
    _timer ??= Timer.periodic(const Duration(milliseconds: 40), (_) {
      var moving = false;
      final next = List<double>.generate(_bars, (index) {
        final old = _frame.value[index];
        final delta = _target[index] - old;
        if (delta.abs() < 0.004) return _target[index];
        moving = true;
        return old + delta * (delta > 0 ? 0.5 : 0.22);
      });
      _frame.value = next;
      if (!moving) {
        _timer?.cancel();
        _timer = null;
      }
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_receive);
    widget.controller.setVisible(this, false);
    _timer?.cancel();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _CoverSpectrumPainter(
              frame: _frame,
              primary: widget.primary,
              accent: widget.accent,
            ),
            child: const SizedBox.expand(),
          ),
        ),
      );
}

class _CoverSpectrumPainter extends CustomPainter {
  _CoverSpectrumPainter({
    required this.frame,
    required this.primary,
    required this.accent,
  }) : super(repaint: frame);

  final ValueNotifier<List<double>> frame;
  final Color primary;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final values = frame.value;
    final area = size.height * 0.34;
    final baseline = size.height - 18;
    final step = size.width / values.length;
    final width = math.max(2.0, math.min(9.0, step * 0.42));
    final shader = ui.Gradient.linear(
      Offset(0, baseline - area),
      Offset(size.width, baseline),
      [
        primary.withValues(alpha: .30),
        accent.withValues(alpha: .34),
        primary.withValues(alpha: .18),
      ],
      const [0, .55, 1],
    );
    final paint = Paint()..shader = shader;
    for (var i = 0; i < values.length; i++) {
      final level = values[i].clamp(0.0, 1.0);
      final height = 3 + area * math.pow(level, 1.25);
      final x = step * (i + .5);
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(x, baseline - height / 2),
          width: width,
          height: height,
        ),
        Radius.circular(width / 2),
      );
      canvas.drawRRect(rect, paint);
    }
    // 底部一条随封面主色变化的细光带，弱化纯色分界。
    canvas.drawRect(
      Rect.fromLTWH(0, baseline + 6, size.width, 1.2),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset.zero,
          Offset(size.width, 0),
          [
            primary.withValues(alpha: 0),
            primary.withValues(alpha: .35),
            accent.withValues(alpha: .35),
            accent.withValues(alpha: 0),
          ],
          const [0, .3, .7, 1],
        ),
    );
  }

  @override
  bool shouldRepaint(_CoverSpectrumPainter oldDelegate) =>
      oldDelegate.primary != primary ||
      oldDelegate.accent != accent ||
      oldDelegate.frame != frame;
}

/// 歌词卡片的封面底色：轻模糊纹理 + 主色/次色渐变，比纯色更有层次。
class CoverTintedSurface extends StatefulWidget {
  const CoverTintedSurface({
    super.key,
    required this.item,
    this.blurOpacity = .22,
    this.cornerRadius = 8,
  });

  final MediaItem item;
  final double blurOpacity;
  final double cornerRadius;

  @override
  State<CoverTintedSurface> createState() => _CoverTintedSurfaceState();
}

class _CoverTintedSurfaceState extends State<CoverTintedSurface> {
  String _key = '';
  Future<_BackdropData?>? _data;

  static final ui.ImageFilter _blur =
      ui.ImageFilter.blur(sigmaX: 26, sigmaY: 26, tileMode: TileMode.clamp);

  Future<_BackdropData?> _load(String key) async {
    final bytes = await artworkForDisplay(key, 200);
    if (bytes == null || bytes.isEmpty) return null;
    return (bytes: bytes, palette: await coverPalette(bytes));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final key = artworkCacheKeyFor(
      kind: widget.item.kind.name,
      mediaId: widget.item.id,
      artworkPath: widget.item.artworkPath,
    );
    if (key != _key) {
      _key = key;
      _data = _load(key);
    }
    return FutureBuilder<_BackdropData?>(
      future: _data,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final primary = data?.palette?.primary ?? scheme.primary;
        final accent = data?.palette?.accent ?? scheme.tertiary;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 500),
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: dark ? .82 : .74),
            borderRadius: BorderRadius.circular(widget.cornerRadius),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (data != null)
                ImageFiltered(
                  imageFilter: _blur,
                  child: Transform.scale(
                    scale: 1.3,
                    child: Image.memory(
                      data.bytes,
                      fit: BoxFit.cover,
                      cacheWidth: 200,
                      gaplessPlayback: true,
                      opacity: AlwaysStoppedAnimation(widget.blurOpacity),
                    ),
                  ),
                ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      primary.withValues(alpha: dark ? .34 : .26),
                      scheme.surface.withValues(alpha: dark ? .30 : .34),
                      accent.withValues(alpha: dark ? .28 : .22),
                    ],
                  ),
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-.7, -1),
                    radius: 1.2,
                    colors: [
                      primary.withValues(alpha: dark ? .26 : .20),
                      primary.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
