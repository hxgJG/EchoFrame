import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../app/theme_catalog.dart';

class RiverScroll extends CustomPainter {
  const RiverScroll(this.colors);
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    canvas.drawCircle(Offset(.73 * w, .25 * h), size.shortestSide * .096,
        Paint()..color = colors.secondary.withValues(alpha: .72));
    canvas.save();
    canvas.scale(w / 220, h / 120);
    void ridge(Path path, double opacity) {
      final paint = Paint()
        ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              colors.primary.withValues(alpha: opacity),
              colors.primary.withValues(alpha: 0)
            ]).createShader(path.getBounds());
      canvas.drawPath(path, paint);
    }

    ridge(
        Path()
          ..moveTo(0, 44)
          ..lineTo(23, 27)
          ..lineTo(30, 30)
          ..lineTo(44, 17)
          ..quadraticBezierTo(61, 44, 81, 47)
          ..lineTo(98, 34)
          ..lineTo(133, 61)
          ..lineTo(196, 36)
          ..lineTo(220, 40)
          ..lineTo(220, 86)
          ..lineTo(0, 86)
          ..close(),
        .26);
    ridge(
        Path()
          ..moveTo(0, 36)
          ..quadraticBezierTo(32, 54, 51, 52)
          ..lineTo(71, 65)
          ..quadraticBezierTo(118, 81, 151, 54)
          ..lineTo(167, 58)
          ..lineTo(202, 32)
          ..lineTo(220, 25)
          ..lineTo(220, 97)
          ..lineTo(0, 97)
          ..close(),
        .4);
    ridge(
        Path()
          ..moveTo(0, 53)
          ..lineTo(22, 64)
          ..lineTo(45, 62)
          ..quadraticBezierTo(87, 87, 117, 88)
          ..lineTo(0, 100)
          ..close(),
        .55);
    final brush = Paint()
      ..color = colors.primary
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1;
    for (final p in [const Offset(98, 24), const Offset(112, 19)]) {
      canvas.drawPath(
          (Path()
                ..moveTo(-6, -2)
                ..quadraticBezierTo(-1, -1, 0, 2)
                ..quadraticBezierTo(2, -2, 6, -3))
              .shift(p),
          brush);
    }
    canvas.drawPath(
        Path()
          ..moveTo(141, 84)
          ..quadraticBezierTo(151, 87, 166, 83)
          ..lineTo(161, 87)
          ..lineTo(146, 87)
          ..close(),
        Paint()..color = colors.primary);
    canvas.drawPath(
        Path()
          ..moveTo(154, 84)
          ..lineTo(154, 66)
          ..quadraticBezierTo(144, 77, 146, 83)
          ..close(),
        Paint()..color = colors.secondary);
    canvas.drawLine(const Offset(130, 91), const Offset(177, 91),
        brush..color = colors.primary.withValues(alpha: .35));
    canvas.drawLine(const Offset(142, 95), const Offset(158, 95), brush);
    canvas.restore();
  }

  @override
  bool shouldRepaint(RiverScroll oldDelegate) => colors != oldDelegate.colors;
}

class ScrollIcon extends Icon {
  const ScrollIcon(super.icon, {super.key, super.color, super.size});

  @override
  Widget build(BuildContext context) {
    final media = LumioTheme.mediaColors(context);
    if (!media.custom) return super.build(context);
    if (!media.landscape) {
      final variants = switch (icon) {
        Icons.home_outlined || Icons.home_rounded => const [
            Icons.home_outlined,
            Icons.radio_rounded,
            Icons.dashboard_customize_sharp,
            Icons.cottage_rounded,
            Icons.house_rounded
          ],
        Icons.library_music_outlined || Icons.library_music_rounded => const [
            Icons.album_outlined,
            Icons.album,
            Icons.graphic_eq_sharp,
            Icons.headphones_rounded,
            Icons.music_note_rounded
          ],
        Icons.queue_music_outlined || Icons.queue_music_rounded => const [
            Icons.format_list_bulleted,
            Icons.library_music,
            Icons.queue_music_sharp,
            Icons.queue_music_rounded,
            Icons.playlist_play_rounded
          ],
        Icons.leaderboard_outlined || Icons.leaderboard_rounded => const [
            Icons.bar_chart_outlined,
            Icons.trending_up,
            Icons.stacked_line_chart_sharp,
            Icons.auto_graph_rounded,
            Icons.emoji_events_rounded
          ],
        Icons.movie_outlined || Icons.movie_rounded => const [
            Icons.videocam_outlined,
            Icons.live_tv,
            Icons.ondemand_video_sharp,
            Icons.video_library_rounded,
            Icons.movie_filter_rounded
          ],
        Icons.tune_rounded => const [
            Icons.settings_outlined,
            Icons.tune,
            Icons.settings_input_component_sharp,
            Icons.settings_rounded,
            Icons.build_circle_rounded
          ],
        _ => null,
      };
      if (variants == null) return super.build(context);
      final index = switch (media.style) {
        VisualStyle.mono => 0,
        VisualStyle.tape => 1,
        VisualStyle.pulse => 2,
        VisualStyle.cloud => 3,
        VisualStyle.pop => 4,
        _ => 0
      };
      return Icon(variants[index], color: color, size: size);
    }
    final theme = IconTheme.of(context);
    final ink = color ?? theme.color ?? Theme.of(context).colorScheme.primary;
    return SizedBox.square(
        dimension: size ?? theme.size ?? 24,
        child: CustomPaint(
            painter: _SealGlyph(
                icon!, ink.withValues(alpha: ink.a * (theme.opacity ?? 1)))));
  }
}

class _SealGlyph extends CustomPainter {
  const _SealGlyph(this.icon, this.color);
  final IconData icon;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24);
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    void line(double x, double y, double u, double v) =>
        canvas.drawLine(Offset(x, y), Offset(u, v), pen);
    void dot(double x, double y, double r) =>
        canvas.drawCircle(Offset(x, y), r, Paint()..color = color);
    switch (icon) {
      case Icons.home_rounded || Icons.home_outlined:
        canvas.drawPath(
            Path()
              ..moveTo(2, 7)
              ..quadraticBezierTo(5, 10, 12, 3)
              ..quadraticBezierTo(19, 10, 22, 7)
              ..lineTo(19, 11)
              ..lineTo(5, 11)
              ..close(),
            pen);
        for (final x in [6.0, 18.0]) {
          line(x, 11, x, 20);
        }
        line(3, 20, 21, 20);
        dot(12, 15.5, 2);
      case Icons.library_music_rounded || Icons.library_music_outlined:
        canvas.drawCircle(const Offset(12, 12), 9.4, pen);
        line(10, 15, 10, 8);
        line(10, 8, 16, 7);
        line(16, 7, 16, 14);
        dot(8.5, 15, 2);
        dot(14.5, 14, 2);
      case Icons.queue_music_rounded || Icons.queue_music_outlined:
        for (final x in [4.0, 20.0]) {
          line(x, 3, x, 21);
        }
        for (final y in [5.0, 19.0]) {
          line(4, y, 20, y);
        }
        line(8, 9, 16, 9);
        line(8, 12, 16, 12);
        line(8, 15, 12, 15);
      case Icons.leaderboard_outlined || Icons.leaderboard_rounded:
        canvas.drawPath(
            Path()
              ..moveTo(2, 19)
              ..lineTo(7, 10)
              ..lineTo(9, 13)
              ..lineTo(14, 4)
              ..lineTo(22, 19)
              ..close(),
            pen);
        line(14, 13, 14, 19);
        dot(6, 5, 1.8);
      case Icons.movie_outlined || Icons.movie_rounded:
        canvas.drawRect(const Rect.fromLTRB(3, 5, 21, 19), pen);
        for (final x in [6.0, 18.0]) {
          line(x, 3, x, 21);
        }
        canvas.drawPath(
            Path()
              ..moveTo(10, 9)
              ..lineTo(15, 12)
              ..lineTo(10, 15)
              ..close(),
            Paint()..color = color);
      case Icons.tune_rounded:
        for (final y in [5.0, 12.0, 19.0]) {
          line(3, y, 21, y);
          dot(y == 12 ? 15 : 9, y, 2.5);
        }
      case Icons.skip_previous_rounded || Icons.skip_next_rounded:
        if (icon == Icons.skip_previous_rounded) {
          canvas.translate(24, 0);
          canvas.scale(-1, 1);
        }
        line(18, 5, 18, 19);
        canvas.drawPath(
            Path()
              ..moveTo(6, 5)
              ..lineTo(15, 12)
              ..lineTo(6, 19)
              ..close(),
            pen);
      case Icons.play_circle_fill_rounded || Icons.pause_circle_filled_rounded:
        canvas.drawPath(
            Path()
              ..moveTo(6, 2)
              ..lineTo(18, 2)
              ..lineTo(22, 6)
              ..lineTo(22, 18)
              ..lineTo(18, 22)
              ..lineTo(6, 22)
              ..lineTo(2, 18)
              ..lineTo(2, 6)
              ..close(),
            pen);
        if (icon == Icons.play_circle_fill_rounded) {
          canvas.drawPath(
              Path()
                ..moveTo(9, 6.5)
                ..lineTo(17, 12)
                ..lineTo(9, 17.5)
                ..close(),
              Paint()..color = color);
        } else {
          line(10, 8, 10, 16);
          line(14, 8, 14, 16);
        }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SealGlyph oldDelegate) =>
      icon != oldDelegate.icon || color != oldDelegate.color;
}
