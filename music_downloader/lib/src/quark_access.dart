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

  bool get isAvailable =>
      Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

  Future<QuarkDownload?> download(Uri url) async {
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
    return QuarkDownload(
      File(values['path'] as String),
      values['extension'] as String,
      Duration(milliseconds: values['durationMs'] as int),
    );
  }
}
