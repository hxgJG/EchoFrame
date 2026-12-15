import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';

final _colors = <String, Future<Color?>>{};
Future<Directory>? _root;

Future<Color?> coverColor(Uint8List bytes) {
  final hash = sha256.convert(bytes).toString();
  if (_colors.length >= 1024) _colors.remove(_colors.keys.first);
  return _colors.putIfAbsent(hash, () => _readOrExtract(hash, bytes));
}

Future<Color?> _readOrExtract(String hash, Uint8List bytes) async {
  File? file;
  try {
    final root = await (_root ??= getApplicationSupportDirectory().then(
        (d) => Directory('${d.path}/cover-colors-v1').create(recursive: true)));
    file = File('${root.path}/$hash.argb');
    if (await file.exists()) {
      final value = await file.readAsBytes();
      if (value.length == 4) {
        final argb = ByteData.sublistView(value).getUint32(0);
        return argb == 0 ? null : Color(argb);
      }
    }
  } on Exception {
    _root = null;
  }
  try {
    final color = await _extract(bytes);
    if (file != null) {
      final value = ByteData(4)..setUint32(0, color?.toARGB32() ?? 0);
      try {
        await file.writeAsBytes(value.buffer.asUint8List());
      } on FileSystemException {/* 只读目录仍可使用内存颜色。 */}
    }
    return color;
  } on Exception {
    return null;
  }
}

Future<Color?> _extract(Uint8List bytes) async {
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
      for (var i = 0; i < data.lengthInBytes; i += 4) {
        if (data.getUint8(i + 3) < 160) continue;
        final r = data.getUint8(i),
            g = data.getUint8(i + 1),
            b = data.getUint8(i + 2);
        final hsv = HSVColor.fromColor(Color.fromARGB(255, r, g, b));
        final chroma = hsv.saturation * hsv.value;
        if (chroma < .08) continue;
        final bin =
            bins.putIfAbsent((hsv.hue / 20).round() % 18, () => [0, 0, 0, 0]);
        final weight = (chroma * 100).round();
        bin[0] += weight;
        bin[1] += r * weight;
        bin[2] += g * weight;
        bin[3] += b * weight;
      }
      if (bins.isEmpty) return null;
      final best = bins.values.reduce((a, b) => a[0] >= b[0] ? a : b);
      return Color.fromARGB(
          255, best[1] ~/ best[0], best[2] ~/ best[0], best[3] ~/ best[0]);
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
