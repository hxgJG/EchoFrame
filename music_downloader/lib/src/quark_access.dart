import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'resumable_download.dart';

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

  /// 带 Range 的断点续传/边下边播由 Dart 自己做时，先只要签名直链。
  Future<Uri?> resolveDirectUrl(Uri url) async {
    if (!isAvailable) return null;
    final asset =
        url.host == 'pan.quark.cn' ? 'quark_download' : 'song_download';
    final script = await rootBundle.loadString(
      'packages/music_downloader/assets/$asset.js',
    );
    // 网页端要等广告倒计时，正常情况下 30–90 秒；锁屏或后台时 WebKit 会
    // 进一步限速，这里给一个硬上限，避免任务一直挂着。
    final values = await _channel.invokeMapMethod<String, Object?>('download', {
      'url': url.toString(),
      'script': script,
      'directUrl': true,
    }).timeout(const Duration(seconds: 150));
    final raw = values?['url'] as String?;
    if (raw == null || raw.isEmpty) return null;
    final parsed = Uri.tryParse(raw);
    if (parsed == null || parsed.scheme != 'https') return null;
    return parsed;
  }

  /// 带断点续传的下载：先取签名直链，再用 Range 自己下。
  ///
  /// [dir] 是稳定的缓存目录，[key] 决定 `.part` 的名字，重试时能接着下；
  /// 拿不到直链或服务器不支持 Range 时返回 null，由调用方回退到原生下载。
  Future<QuarkDownload?> downloadResumable(
    Uri url, {
    required Directory dir,
    required String key,
    bool allowLowQuality = false,
    void Function(int received, int? total)? onProgress,
    void Function(Uri directUrl)? onDirectUrl,
    bool Function()? isCancelled,
  }) async {
    final direct = await resolveDirectUrl(url);
    if (direct == null) return null;
    // 拿到直链就先交给播放器起播，下载并行进行（边下边播）。
    onDirectUrl?.call(direct);
    await dir.create(recursive: true);
    final target = File('${dir.path}/$key.mp3');
    final downloader = ResumableDownloader();
    try {
      final file = await downloader.fetch(
        direct,
        target,
        headers: const <String, String>{
          'User-Agent':
              'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15',
          'Referer': 'https://pan.quark.cn/',
        },
        maxBytes: 256 * 1024 * 1024,
        isCancelled: isCancelled,
        onProgress: (progress) =>
            onProgress?.call(progress.received, progress.total),
      );
      if (await file.length() < 128 * 1024) {
        await file.delete();
        return null;
      }
      Map<String, Object?>? metadata;
      try {
        metadata = await _channel.invokeMapMethod<String, Object?>('probe', {
          'path': file.path,
        });
      } on MissingPluginException {
        // 老平台插件没有探测方法时交给原生下载流程再校验。
        return null;
      } on PlatformException {
        return null;
      }
      if (metadata == null) return null;
      final durationMs = (metadata['durationMs'] as num?)?.toInt() ?? 0;
      if (durationMs <= 0) {
        await file.delete();
        throw const FormatException('下载的音频缺少有效时长。');
      }
      final bitrateBps = (metadata['bitrateBps'] as num?)?.toInt();
      final bitrateKbps = bitrateBps == null || bitrateBps <= 0
          ? null
          : (bitrateBps / 1000).round();
      if (!allowLowQuality &&
          (bitrateKbps == null || bitrateKbps < minimumBitrateKbps)) {
        await file.delete();
        throw PlatformException(
          code: 'lowAudioQuality',
          message: bitrateKbps == null
              ? '无法识别音质。勾选「允许低音质」后可重试。'
              : '音频为 $bitrateKbps kbps。勾选「允许低音质」后可重试。',
        );
      }
      final extension =
          metadata['extension']?.toString().trim().toLowerCase() ?? '';
      return QuarkDownload(
        file,
        extension.isEmpty ? 'mp3' : extension,
        Duration(milliseconds: durationMs),
      );
    } on DownloadAborted {
      rethrow;
    } on FormatException {
      rethrow;
    } on PlatformException {
      rethrow;
    } on Object {
      return null;
    } finally {
      downloader.close();
    }
  }

  Future<QuarkDownload?> download(Uri url,
      {bool allowLowQuality = false}) async {
    final asset =
        url.host == 'pan.quark.cn' ? 'quark_download' : 'song_download';
    final script = await rootBundle.loadString(
      'packages/music_downloader/assets/$asset.js',
    );
    // 原生下载走 WebView，异常时可能一直不回调；给一个上限避免永久挂起。
    final values = await _channel.invokeMapMethod<String, Object?>('download', {
      'url': url.toString(),
      'script': script,
    }).timeout(const Duration(minutes: 5));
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
