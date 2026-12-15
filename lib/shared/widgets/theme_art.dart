import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme_catalog.dart';
import 'scroll_art.dart';

class ThemeArt extends CustomPainter {
  const ThemeArt(this.style, this.colors);
  final VisualStyle style;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    if (style == VisualStyle.scroll) {
      RiverScroll(colors).paint(canvas, size);
      return;
    }
    final ink = colors.primary,
        accent = colors.secondary,
        paper = colors.surface;
    final scale = math.min(size.width / 200, size.height / 110);
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    Paint fill(Color c) => Paint()..color = c;
    Paint pen(Color c, double width) => fill(c)
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round;
    void box(double x, double y, double w, double h, double r, Paint p) =>
        canvas.drawRRect(
            RRect.fromRectAndRadius(
                Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
            p);
    void circle(double x, double y, double r, Paint p) =>
        canvas.drawCircle(Offset(x, y), r, p);
    switch (style) {
      case VisualStyle.mono:
        circle(-8, 0, 46, fill(ink));
        for (double r = 21; r < 46; r += 4) {
          circle(-8, 0, r, pen(paper.withValues(alpha: .26), .9));
        }
        circle(-8, 0, 15, fill(accent));
        circle(-8, 0, 3, fill(paper));
        canvas.drawPath(
            Path()
              ..moveTo(54, -35)
              ..lineTo(54, 4)
              ..lineTo(21, 27),
            pen(ink, 5));
        circle(54, -35, 7, fill(accent));
      case VisualStyle.tape:
        canvas.rotate(-.09);
        box(-69, -39, 144, 86, 8, fill(accent));
        box(-73, -44, 144, 86, 8, fill(ink));
        box(-65, -36, 128, 58, 4, fill(paper));
        for (final y in [-29.0, -23.0]) {
          box(-57, y, 112, 2, 1, fill(ink));
        }
        box(-65, -10, 128, 16, 0, fill(accent));
        box(-46, -16, 90, 28, 14, fill(ink));
        for (final x in [-31.0, 29.0]) {
          circle(x, -2, 11, fill(paper));
          circle(x, -2, 5, fill(accent));
          circle(x, 32, 3, fill(paper));
        }
        box(-14, -6, 26, 8, 2, fill(paper));
      case VisualStyle.pulse:
        for (int i = -15; i <= 15; i++) {
          final h = 4 + math.pow(math.cos(i * .42), 2) * (38 - i.abs() * 1.8);
          final c = Color.lerp(ink, accent, (i + 15) / 30)!;
          box(i * 6 - 2, -h, 4, h * 2, 0, fill(c));
          box(i * 6 - 2, -h - 6, 4, 2, 0, fill(c));
        }
      case VisualStyle.cloud:
        for (final side in [-1, 1]) {
          final x = side * 44.0;
          circle(x, 10, 30, fill(accent.withValues(alpha: .22)));
          circle(x * 1.45, 19, 21, fill(accent.withValues(alpha: .22)));
          box(x - 11, -1, 22, 41, 11, fill(ink));
          box(x * .72 - 6, -5, 12, 49, 6, fill(accent));
        }
        canvas.drawArc(const Rect.fromLTWH(-44, -42, 88, 92), math.pi, math.pi,
            false, pen(ink, 9));
        circle(-6, 16, 7, fill(accent));
        canvas.drawPath(
            Path()
              ..moveTo(-1, 16)
              ..lineTo(-1, -8)
              ..lineTo(10, -4),
            pen(accent, 4));
      case VisualStyle.pop:
        for (int i = 0; i < 16; i++) {
          for (int j = 0; j < 6; j++) {
            circle(i * 10 - 75, j * 10 - 25, 1.6, fill(ink));
          }
        }
        final burst = Path();
        for (int i = 0; i < 24; i++) {
          final r = i.isEven ? 52.0 : 35.0;
          final point = Offset.fromDirection(math.pi * i / 12, r);
          if (i == 0) {
            burst.moveTo(r, 0);
          } else {
            burst.lineTo(point.dx * 1.27, point.dy);
          }
        }
        burst.close();
        canvas.drawPath(burst.shift(const Offset(4, 3)), fill(ink));
        canvas.drawPath(burst, fill(accent));
        canvas.rotate(-.18);
        canvas.drawPath(
            Path()
              ..moveTo(-12, -22)
              ..lineTo(23, 0)
              ..lineTo(-12, 22)
              ..close(),
            fill(paper));
      case VisualStyle.mint:
        circle(
            -18, 0, 32, fill(LumioThemeCatalog.themes.first.lightMedia.audio));
        circle(23, 0, 32, fill(accent));
      case VisualStyle.scroll:
        break;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(ThemeArt oldDelegate) =>
      oldDelegate.style != style || oldDelegate.colors != colors;
}
