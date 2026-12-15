import 'dart:io';
import 'package:flutter/services.dart';

enum AttachmentKind { image, lyrics, media }

/// 智能体输入框里的一个附件。
class PickedAttachment {
  const PickedAttachment({
    required this.name,
    required this.kind,
    this.bytes,
    this.path,
    this.duration = Duration.zero,
    this.extension = '',
    this.error,
  });

  final String name;
  final AttachmentKind kind;
  final Uint8List? bytes;

  /// 音视频已由原生端复制到临时目录。
  final String? path;
  final Duration duration;
  final String extension;

  /// 非空表示这个文件被拒绝，界面直接提示原因。
  final String? error;

  String get label => switch (kind) {
        AttachmentKind.image => '图片',
        AttachmentKind.lyrics => '歌词',
        AttachmentKind.media => '媒体',
      };
}

class AttachmentPicker {
  const AttachmentPicker._();

  static const _channel = MethodChannel('lumio/attachments');

  static bool get supported => Platform.isMacOS || Platform.isAndroid;

  /// 弹出系统选择面板；取消时返回空列表。
  static Future<List<PickedAttachment>> pick({required bool imagesOnly}) async {
    if (!supported) {
      throw const FormatException('当前平台暂不支持选择附件。');
    }
    final values = await _channel.invokeListMethod<Object?>(
      'pick',
      <String, Object?>{'mode': imagesOnly ? 'image' : 'file'},
    );
    if (values == null) return const <PickedAttachment>[];
    final result = <PickedAttachment>[];
    for (final raw in values) {
      if (raw is! Map) continue;
      final name = '${raw['name'] ?? ''}'.trim();
      final kind = '${raw['kind'] ?? ''}';
      if (kind == 'rejected') {
        result.add(PickedAttachment(
          name: name.isEmpty ? '未命名文件' : name,
          kind: AttachmentKind.media,
          error: '${raw['message'] ?? '文件不可用。'}',
        ));
        continue;
      }
      final bytes = raw['bytes'];
      final durationMs = raw['durationMs'];
      result.add(PickedAttachment(
        name: name.isEmpty ? '未命名文件' : name,
        kind: switch (kind) {
          'image' => AttachmentKind.image,
          'lyrics' => AttachmentKind.lyrics,
          _ => AttachmentKind.media,
        },
        bytes: bytes is Uint8List && bytes.isNotEmpty ? bytes : null,
        path: raw['path'] is String ? raw['path'] as String : null,
        duration: Duration(
            milliseconds: durationMs is int && durationMs > 0 ? durationMs : 0),
        extension: '${raw['extension'] ?? ''}',
      ));
    }
    return result;
  }
}
