import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// 网易云 MV 条目。
class NeteaseMv {
  const NeteaseMv({
    required this.id,
    required this.name,
    required this.artist,
    required this.duration,
    this.cover,
    this.playCount = 0,
  });

  final String id;
  final String name;
  final String artist;
  final Duration duration;
  final String? cover;
  final int playCount;
}

/// MV 搜索与直链下载。只用公开接口，不需要登录。
class NeteaseMvCatalog {
  NeteaseMvCatalog({http.Client? client}) : _client = client ?? http.Client();

  static const _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Safari/537.36';
  static const _maxBytes = 512 * 1024 * 1024;
  static const _qualityOrder = ['1080', '720', '480', '240'];

  final http.Client _client;

  Future<List<NeteaseMv>> search(String query, {int limit = 8}) async {
    final value = query.trim();
    if (value.isEmpty) return const [];
    final response = await _client.get(
      Uri.https('music.163.com', '/api/cloudsearch/pc', {
        'type': '1004',
        'limit': '${limit.clamp(1, 20)}',
        's': value,
      }),
      headers: const {
        HttpHeaders.userAgentHeader: _userAgent,
        HttpHeaders.refererHeader: 'https://music.163.com/',
      },
    ).timeout(const Duration(seconds: 12));
    if (response.statusCode != HttpStatus.ok) return const [];
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    final mvs = body is Map && body['result'] is Map
        ? (body['result'] as Map)['mvs']
        : null;
    if (mvs is! List) return const [];
    final result = <NeteaseMv>[];
    for (final raw in mvs) {
      if (raw is! Map) continue;
      final id = raw['id'];
      if (id is! int) continue;
      final duration = raw['duration'];
      result.add(NeteaseMv(
        id: '$id',
        name: '${raw['name'] ?? ''}'.trim(),
        artist: '${raw['artistName'] ?? ''}'.trim().isEmpty
            ? '未知歌手'
            : '${raw['artistName']}'.trim(),
        duration: Duration(
            milliseconds: duration is int && duration > 0 ? duration : 0),
        cover: _https('${raw['cover'] ?? ''}'),
        playCount: raw['playCount'] is int ? raw['playCount'] as int : 0,
      ));
    }
    return result;
  }

  /// 取 MV 直链。[minimumQuality] 指定最低清晰度（如 '720'），低于它时返回 null。
  Future<({String url, String quality, Duration duration})?> resolve(String id,
      {String? minimumQuality}) async {
    final response = await _client.get(
      Uri.https('music.163.com', '/api/mv/detail', {'id': id}),
      headers: const {
        HttpHeaders.userAgentHeader: _userAgent,
        HttpHeaders.refererHeader: 'https://music.163.com/',
      },
    ).timeout(const Duration(seconds: 12));
    if (response.statusCode != HttpStatus.ok) return null;
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    final data = body is Map ? body['data'] : null;
    if (data is! Map) return null;
    final brs = data['brs'];
    if (brs is! Map) return null;
    final floor =
        minimumQuality == null ? 0 : (int.tryParse(minimumQuality) ?? 0);
    for (final quality in _qualityOrder) {
      final url = brs[quality];
      if ((int.tryParse(quality) ?? 0) < floor) continue;
      if (url is String && url.trim().isNotEmpty) {
        final duration = data['duration'];
        return (
          url: _https(url)!,
          quality: quality,
          duration: Duration(
              milliseconds: duration is int && duration > 0 ? duration : 0),
        );
      }
    }
    return null;
  }

  /// 下载 MV 到临时目录；超过大小上限或不是视频时抛出 FormatException。
  Future<File> download(String url, {required Duration duration}) async {
    final request = http.Request('GET', Uri.parse(url))
      ..headers['User-Agent'] = _userAgent
      ..headers['Referer'] = 'https://music.163.com/';
    final response =
        await _client.send(request).timeout(const Duration(seconds: 60));
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      throw FormatException('MV 下载失败（${response.statusCode}）。');
    }
    final type = response.headers[HttpHeaders.contentTypeHeader] ?? '';
    if (type.isNotEmpty && !type.startsWith('video/')) {
      throw const FormatException('MV 地址返回的不是视频。');
    }
    final directory = await Directory.systemTemp.createTemp('lumio-mv-');
    final file = File('${directory.path}/mv.mp4');
    final sink = file.openWrite();
    var total = 0;
    try {
      await for (final chunk in response.stream) {
        total += chunk.length;
        if (total > _maxBytes) {
          throw const FormatException('MV 超过 512 MiB，已停止下载。');
        }
        sink.add(chunk);
      }
    } finally {
      await sink.close();
    }
    if (total < 1024 * 1024) {
      await file.delete();
      throw const FormatException('MV 文件过小，可能不是有效视频。');
    }
    return file;
  }

  void close() => _client.close();

  static String? _https(String value) {
    final url = value.trim();
    if (url.isEmpty) return null;
    return url.replaceFirst(RegExp(r'^http://'), 'https://');
  }
}
