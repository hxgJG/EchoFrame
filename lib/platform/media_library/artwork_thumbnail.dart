import 'dart:typed_data';
import 'dart:ui' as ui;

/// 在解码阶段限制长边，避免大封面先展开为全尺寸 RGBA。
Future<Uint8List> artworkThumbnail(Uint8List bytes, int edge,
    {bool forcePng = false}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  var resize = false;
  final codec =
      await ui.instantiateImageCodecWithSize(buffer, getTargetSize: (w, h) {
    resize = w > edge || h > edge;
    if (!resize) return const ui.TargetImageSize();
    return w >= h
        ? ui.TargetImageSize(width: edge)
        : ui.TargetImageSize(height: edge);
  });
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      if (!forcePng && !resize && bytes.length < 100 * 1024) return bytes;
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw const FormatException('封面压缩失败');
      return Uint8List.sublistView(data);
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
