import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';

/// 一张封面的两个代表色：主色与一个对比色，用于渐变和光晕。
class CoverPalette {
  const CoverPalette(this.primary, this.accent);

  final Color primary;
  final Color accent;
}

final _palettes = <String, Future<CoverPalette?>>{};
Future<Directory>? _root;

Future<CoverPalette?> coverPalette(Uint8List bytes) {
  final hash = sha256.convert(bytes).toString();
  if (_palettes.length >= 1024) _palettes.remove(_palettes.keys.first);
  return _palettes.putIfAbsent(hash, () => _readOrExtract(hash, bytes));
}

Future<Color?> coverColor(Uint8List bytes) async =>
    (await coverPalette(bytes))?.primary;

Future<CoverPalette?> _readOrExtract(String hash, Uint8List bytes) async {
  File? file;
  try {
    final root = await (_root ??= getApplicationSupportDirectory().then(
        (d) => Directory('${d.path}/cover-colors-v1').create(recursive: true)));
    file = File('${root.path}/$hash.argb');
    if (await file.exists()) {
      final value = await file.readAsBytes();
      final data = ByteData.sublistView(value);
      if (value.length >= 8) {
        final primary = data.getUint32(0), accent = data.getUint32(4);
        if (primary != 0) {
          return CoverPalette(
              Color(primary), accent == 0 ? Color(primary) : Color(accent));
        }
      } else if (value.length == 4) {
        final argb = data.getUint32(0);
        if (argb != 0) return CoverPalette(Color(argb), Color(argb));
      }
    }
  } on Exception {
    _root = null;
  }
  try {
    final palette = await _extract(bytes);
    if (file != null) {
      final value = ByteData(8)
        ..setUint32(0, palette?.primary.toARGB32() ?? 0)
        ..setUint32(4, palette?.accent.toARGB32() ?? 0);
      try {
        await file.writeAsBytes(value.buffer.asUint8List());
      } on FileSystemException {/* 只读目录仍可使用内存颜色。 */}
    }
    return palette;
  } on Exception {
    return null;
  }
}

Future<CoverPalette?> _extract(Uint8List bytes) async {
  final codec =
      await ui.instantiateImageCodec(bytes, targetWidth: 36, targetHeight: 36);
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final data =
          await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      if (data == null) return null;
      // 按色相聚合阴影和高光，降低灰白背景对主色的影响。
      final bins = <int, List<int>>{};
      final hues = <int, int>{};
      for (var i = 0; i < data.lengthInBytes; i += 4) {
        if (data.getUint8(i + 3) < 160) continue;
        final r = data.getUint8(i),
            g = data.getUint8(i + 1),
            b = data.getUint8(i + 2);
        final hsv = HSVColor.fromColor(Color.fromARGB(255, r, g, b));
        final chroma = hsv.saturation * hsv.value;
        if (chroma < .08) continue;
        final key = (hsv.hue / 20).round() % 18;
        final bin = bins.putIfAbsent(key, () => [0, 0, 0, 0]);
        final weight = (chroma * 100).round();
        bin[0] += weight;
        bin[1] += r * weight;
        bin[2] += g * weight;
        bin[3] += b * weight;
        hues[key] = (hsv.hue).round();
      }
      if (bins.isEmpty) return null;
      final order = bins.entries.toList()
        ..sort((a, b) => b.value[0].compareTo(a.value[0]));
      Color colorOf(List<int> bin) => Color.fromARGB(
          255, bin[1] ~/ bin[0], bin[2] ~/ bin[0], bin[3] ~/ bin[0]);
      final primary = colorOf(order.first.value);
      final primaryHue = hues[order.first.key] ?? 0;
      // 次色取色相差 40° 以上、且仍有足够分量的一簇；没有就偏移主色。
      int hueGap(int hue) {
        final raw = (hue - primaryHue).abs() % 360;
        return raw > 180 ? 360 - raw : raw;
      }

      for (final entry in order.skip(1)) {
        final weight = entry.value[0];
        if (weight * 4 < order.first.value[0]) break;
        if (hueGap(hues[entry.key] ?? 0) >= 40) {
          return CoverPalette(primary, colorOf(entry.value));
        }
      }
      final hsl = HSLColor.fromColor(primary);
      return CoverPalette(
        primary,
        hsl
            .withHue((hsl.hue + 34) % 360)
            .withLightness((hsl.lightness + 0.12).clamp(0.0, 1.0))
            .toColor(),
      );
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

Color readableLyricColor(Color cover, Color background) {
  final bg = background.computeLuminance() + .05;
  final hsl = HSLColor.fromColor(cover);
  final target = bg > .23 ? 0.0 : 1.0;
  for (var step = 0; step <= 40; step++) {
    final color = hsl
        .withLightness(ui.lerpDouble(hsl.lightness, target, step / 40)!)
        .toColor();
    final fg = color.computeLuminance() + .05;
    if (fg / bg >= 4.5 || bg / fg >= 4.5) return color;
  }
  return hsl.withLightness(target).toColor();
}
