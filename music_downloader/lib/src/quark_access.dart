import 'dart:io';

import 'package:flutter/services.dart';

class QuarkDownload {
  const QuarkDownload(this.file, this.extension, this.duration);

  final File file;
  final String extension;
  final Duration duration;
}

class QuarkAccessService {
  const QuarkAccessService();

  static const _channel = MethodChannel('music_downloader/quark');
  static const minimumBitrateKbps = 192;

  bool get isAvailable =>
      Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

  Future<QuarkDownload?> download(Uri url,
      {bool allowLowQuality = false}) async {
    final asset =
        url.host == 'pan.quark.cn' ? 'quark_download' : 'song_download';
    final script = await rootBundle.loadString(
      'packages/music_downloader/assets/$asset.js',
    );
    final values = await _channel.invokeMapMethod<String, Object?>('download', {
      'url': url.toString(),
      'script': script,
    });
    if (values == null) return null;
    final file = File(values['path'] as String);
    // Round the native estimate to kbps so a nominal 192 kbps track passes.
    final bitrateBps = values['bitrateBps'] as int?;
    final bitrateKbps = bitrateBps == null || bitrateBps <= 0
        ? null
        : (bitrateBps / 1000).round();
    if (!allowLowQuality &&
        (bitrateKbps == null || bitrateKbps < minimumBitrateKbps)) {
      try {
        await file.delete();
      } on FileSystemException {
        // The OS may already have removed the temporary file.
      }
      throw PlatformException(
        code: 'lowAudioQuality',
        message: bitrateKbps == null
            ? '无法识别音质。勾选「允许低音质」后可重试。'
            : '音频为 $bitrateKbps kbps。勾选「允许低音质」后可重试。',
      );
    }
    return QuarkDownload(
      file,
      values['extension'] as String,
      Duration(milliseconds: values['durationMs'] as int),
    );
  }
}
