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

  static const _channel = MethodChannel('lumio/quark');
  static final accountUrl = Uri.https('pan.quark.cn', '/');

  bool get supportsNativeHandoff => Platform.isAndroid || Platform.isIOS;
  bool get isAvailable => supportsNativeHandoff || Platform.isMacOS;

  Future<bool> openInstalledApp(Uri shareUrl) async {
    if (!supportsNativeHandoff) return false;
    return await _channel.invokeMethod<bool>('openShare', {
          'url': shareUrl.toString(),
        }) ??
        false;
  }

  Future<QuarkDownload?> openWeb(Uri url) async {
    final values = await _channel.invokeMapMethod<String, Object?>('openWeb', {
      'url': url.toString(),
    });
    if (values == null) return null;
    return QuarkDownload(
      File(values['path'] as String),
      values['extension'] as String,
      Duration(milliseconds: values['durationMs'] as int),
    );
  }
}
