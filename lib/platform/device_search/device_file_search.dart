import 'dart:io';

import 'package:flutter/services.dart';

class DeviceFileHit {
  const DeviceFileHit({
    required this.name,
    required this.path,
    required this.folder,
    required this.kind,
    required this.sizeBytes,
  });

  final String name;
  final String path;
  final String folder;

  /// audio / video
  final String kind;
  final int sizeBytes;

  String get kindLabel => kind == 'video' ? '视频' : '音频';
}

/// 在系统里按文件名找音视频：macOS 枚举已授权来源，Android 查 MediaStore。
class DeviceFileSearch {
  const DeviceFileSearch._();

  static const _channel = MethodChannel('lumio/media_library');

  static bool get supported => Platform.isMacOS || Platform.isAndroid;

  static Future<List<DeviceFileHit>> search(String keyword,
      {int limit = 20}) async {
    final value = keyword.trim();
    if (value.isEmpty || !supported) return const [];
    try {
      final rows = await _channel.invokeListMethod<Object?>(
        'searchDeviceFiles',
        <String, Object?>{'keyword': value, 'limit': limit},
      );
      if (rows == null) return const [];
      return [
        for (final raw in rows)
          if (raw is Map)
            DeviceFileHit(
              name: '${raw['name'] ?? ''}',
              path: '${raw['path'] ?? ''}',
              folder: '${raw['folder'] ?? ''}',
              kind: '${raw['kind'] ?? 'audio'}',
              sizeBytes: raw['sizeBytes'] is int ? raw['sizeBytes'] as int : 0,
            ),
      ];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }
}
