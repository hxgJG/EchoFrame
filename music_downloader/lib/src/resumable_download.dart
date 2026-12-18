import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// 一次下载的进度快照。
class DownloadProgress {
  const DownloadProgress(this.received, this.total);

  final int received;

  /// 服务器给出的总长度；未知时为 null。
  final int? total;

  double? get fraction {
    final value = total;
    if (value == null || value <= 0) return null;
    return (received / value).clamp(0, 1);
  }
}

/// 下载被主动取消。
class DownloadAborted implements Exception {
  const DownloadAborted();
}

/// 支持断点续传的下载器。
///
/// 目标文件先写成 `<target>.part`，同时在 `<target>.meta.json` 里记录
/// 来源、ETag、总长度和更新时间。再次下载同一个目标时：
/// - 来源一致、`If-Range` 校验通过，就带着 `Range` 续传；
/// - 服务器返回 200（不支持 Range 或文件已变），从头开始；
/// - 服务器返回 416 且本地已够长，直接收尾。
///
/// 中断、进程退出、断网都会保留 `.part`，下次继续。
class ResumableDownloader {
  ResumableDownloader({http.Client? client})
      : _client = client ?? http.Client();

  static const _defaultMaxBytes = 1024 * 1024 * 1024;

  final http.Client _client;

  File partFileOf(File target) => File('${target.path}.part');
  File metaFileOf(File target) => File('${target.path}.meta.json');

  /// 本地已经下载了多少字节（没有 `.part` 时为 0）。
  int receivedBytes(File target) {
    final part = partFileOf(target);
    return part.existsSync() ? part.lengthSync() : 0;
  }

  /// 下载 [url] 到 [target]，返回完成后的文件。
  ///
  /// [onProgress] 会在开始时和每个数据块到达时回调；[isCancelled] 返回 true
  /// 时立即中止并保留 `.part`。
  Future<File> fetch(
    Uri url,
    File target, {
    Map<String, String> headers = const <String, String>{},
    void Function(DownloadProgress progress)? onProgress,
    bool Function()? isCancelled,
    Duration idleTimeout = const Duration(seconds: 30),
    int maxBytes = _defaultMaxBytes,
  }) async {
    if (url.scheme != 'https' && url.scheme != 'http') {
      throw const FormatException('只支持 http/https 下载。');
    }
    await target.parent.create(recursive: true);
    final part = partFileOf(target);
    final metaFile = metaFileOf(target);

    var meta = await _readMeta(metaFile);
    if (meta == null || !part.existsSync()) {
      await _reset(part, metaFile);
      meta = <String, Object?>{'url': url.toString()};
    } else if (meta['url'] != url.toString()) {
      // 签名地址换了（夸克直链有时效），文件本身没变：保留已下载的部分，
      // 丢掉旧的校验器，重新协商 Range；服务器不认就从 0 覆盖。
      meta = <String, Object?>{...meta, 'url': url.toString(), 'etag': ''};
    }
    var received = part.existsSync() ? await part.length() : 0;
    if (received > maxBytes) {
      await _reset(part, metaFile);
      received = 0;
      meta = <String, Object?>{'url': url.toString()};
    }
    onProgress?.call(DownloadProgress(received, _intOf(meta['total'])));

    final requestHeaders = <String, String>{...headers};
    final etag = '${meta['etag'] ?? ''}';
    final lastModified = '${meta['lastModified'] ?? ''}';
    if (received > 0) {
      requestHeaders[HttpHeaders.rangeHeader] = 'bytes=$received-';
      if (etag.isNotEmpty) {
        requestHeaders[HttpHeaders.ifRangeHeader] = etag;
      } else if (lastModified.isNotEmpty) {
        requestHeaders[HttpHeaders.ifRangeHeader] = lastModified;
      }
    }

    final request = http.Request('GET', url)..headers.addAll(requestHeaders);
    final response = await _client.send(request).timeout(idleTimeout);
    final status = response.statusCode;
    final total = _totalFrom(response, expected: received);

    if (status == HttpStatus.requestedRangeNotSatisfiable) {
      // 本地已经拿到完整文件（或超出远端长度），直接收尾。
      final known = _intOf(meta['total']);
      if (known != null && received >= known) {
        return _finish(part, target, metaFile);
      }
      await _reset(part, metaFile);
      throw const FormatException('下载位置超出文件长度，已重新开始。');
    }
    if (status != HttpStatus.ok && status != HttpStatus.partialContent) {
      unawaited(response.stream.drain<void>().catchError((Object _) {}));
      throw FormatException('下载失败（HTTP $status）。');
    }

    final append = status == HttpStatus.partialContent && received > 0;
    if (!append) received = 0;
    if (total != null && total > maxBytes) {
      unawaited(response.stream.drain<void>().catchError((Object _) {}));
      await _reset(part, metaFile);
      throw FormatException('文件超过 ${maxBytes ~/ (1024 * 1024)} MiB，已取消。');
    }
    meta = <String, Object?>{
      ...meta,
      'url': url.toString(),
      'etag': response.headers['etag'] ?? '',
      'lastModified': response.headers['last-modified'] ?? '',
      if (total != null) 'total': total,
      'updatedAt': DateTime.now().toIso8601String(),
    };
    await metaFile.writeAsString(jsonEncode(meta));

    final sink =
        part.openWrite(mode: append ? FileMode.append : FileMode.write);
    try {
      await for (final chunk in response.stream.timeout(idleTimeout)) {
        if (isCancelled?.call() ?? false) throw const DownloadAborted();
        received += chunk.length;
        if (received > maxBytes) {
          throw FormatException('文件超过 ${maxBytes ~/ (1024 * 1024)} MiB，已取消。');
        }
        sink.add(chunk);
        onProgress?.call(DownloadProgress(received, total));
      }
    } on DownloadAborted {
      rethrow;
    } catch (error) {
      // 网络中断：保留 .part，下次从断点继续。
      rethrow;
    } finally {
      await sink.flush();
      await sink.close();
    }

    final expected = total ?? _intOf(meta['total']);
    if (expected != null && received < expected) {
      throw const FormatException('下载提前结束，已保留进度，可继续下载。');
    }
    return _finish(part, target, metaFile);
  }

  Future<File> _finish(File part, File target, File metaFile) async {
    if (await target.exists()) await target.delete();
    await part.rename(target.path);
    if (await metaFile.exists()) await metaFile.delete();
    return target;
  }

  Future<void> _reset(File part, File metaFile) async {
    if (await part.exists()) await part.delete();
    if (await metaFile.exists()) await metaFile.delete();
  }

  Future<Map<String, Object?>?> _readMeta(File file) async {
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map ? decoded.cast<String, Object?>() : null;
    } on Object {
      return null;
    }
  }

  int? _totalFrom(http.StreamedResponse response, {required int expected}) {
    final range = response.headers['content-range'];
    if (range != null) {
      final slash = range.lastIndexOf('/');
      if (slash >= 0) {
        final parsed = int.tryParse(range.substring(slash + 1).trim());
        if (parsed != null && parsed > 0) return parsed;
      }
    }
    final length = response.contentLength;
    if (length == null || length <= 0) return null;
    return response.statusCode == HttpStatus.partialContent
        ? length + expected
        : length;
  }

  int? _intOf(Object? value) {
    if (value is int) return value;
    if (value is num) return value.round();
    return int.tryParse('${value ?? ''}');
  }

  void close() => _client.close();
}

/// 下载一个视频文件到 [dir]，文件名由 [key] 决定，便于续传时找到同一个 `.part`。
///
/// 三个 MV 源（QQ / 酷狗 / 网易云）都走这里，保证行为一致。
Future<File> downloadVideoFile(
  String url, {
  required Directory dir,
  required String key,
  Map<String, String> headers = const <String, String>{},
  void Function(int received, int? total)? onProgress,
  bool Function()? isCancelled,
  int maxBytes = 1024 * 1024 * 1024,
}) async {
  final downloader = ResumableDownloader();
  try {
    final file = await downloader.fetch(
      Uri.parse(url),
      File('${dir.path}/$key.mp4'),
      headers: headers,
      maxBytes: maxBytes,
      isCancelled: isCancelled,
      onProgress: (progress) =>
          onProgress?.call(progress.received, progress.total),
    );
    if (!await _looksLikeVideo(file)) {
      await file.delete();
      throw const FormatException('MV 地址返回的不是视频。');
    }
    return file;
  } finally {
    downloader.close();
  }
}

Future<bool> _looksLikeVideo(File file) async {
  if (await file.length() < 1024) return false;
  final handle = await file.open();
  try {
    final head = await handle.read(16);
    return String.fromCharCodes(head).contains('ftyp');
  } finally {
    await handle.close();
  }
}
