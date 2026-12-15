import 'dart:io';

import 'package:flutter/services.dart';

/// 简体/繁体互转，走系统 ICU；平台不支持时返回 null，由调用方提示。
class ScriptConverter {
  const ScriptConverter._();

  static const _channel = MethodChannel('lumio/text_convert');

  static bool get supported => Platform.isMacOS || Platform.isAndroid;

  static Future<String?> convert(String text,
      {required bool toTraditional}) async {
    if (text.isEmpty || !supported) return null;
    try {
      final value = await _channel.invokeMethod<String>('convert', {
        'text': text,
        'to': toTraditional ? 'traditional' : 'simplified',
      });
      return value;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
