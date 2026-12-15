import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;

/// 酷狗 MV 条目。
class KugouMv {
  const KugouMv({
    required this.hash,
    required this.name,
    required this.singer,
    required this.duration,
  });

  final String hash;
  final String name;
  final String singer;
  final Duration duration;
}

/// 酷狗 MV 搜索与直链解析。
///
/// 网页播放器走 `wwwapi.kugou.com/play/mv`：
/// 先用 mv hash 取 video_id，再从 MV 页面拿到 `encode_mvid`，最后按
/// `md5(secret + 参数按名排序无分隔拼接 + secret)` 签名换直链。
class KugouMvCatalog {
  KugouMvCatalog({http.Client? client}) : _client = client ?? http.Client();

  static const _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Safari/537.36';
  static const _secret = 'NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt';
  static const _maxBytes = 512 * 1024 * 1024;

  /// 清晰度代号按从高到低排列，高度用于判断是否达到 720p。
  static const _qualities = <String, int>{
    'fhd': 1080,
    'hd': 720,
    'qhd': 540,
    'sd': 432,
    'ld': 270,
  };

  final http.Client _client;

  /// video_id → encode_mvid，避免同一首歌重复解析时多次抓页面。
  final Map<int, String> _encodeCache = {};

  Future<List<KugouMv>> search(String query, {int limit = 5}) async {
    final value = query.trim();
    if (value.isEmpty) return const [];
    final uri = Uri.parse('https://mobiles.kugou.com/api/v3/search/mv').replace(
      queryParameters: {
        'keyword': value,
        'page': '1',
        'pagesize': '${limit.clamp(1, 20)}',
        'format': 'json',
      },
    );
    try {
      final response = await _client.get(
        uri,
        headers: const {
          HttpHeaders.userAgentHeader: _userAgent,
          HttpHeaders.refererHeader: 'https://m.kugou.com/',
        },
      ).timeout(const Duration(seconds: 10));
      if (response.statusCode != HttpStatus.ok) return const [];
      final body =
          jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
      final data = body is Map ? body['data'] : null;
      final info = data is Map ? data['info'] : null;
      if (info is! List) return const [];
      final result = <KugouMv>[];
      for (final raw in info) {
        if (raw is! Map) continue;
        final hash = '${raw['hash'] ?? ''}'.trim();
        final name = '${raw['filename'] ?? raw['songname'] ?? ''}'.trim();
        final singer = '${raw['singername'] ?? ''}'.trim();
        final seconds = raw['duration'];
        if (hash.isEmpty || name.isEmpty) continue;
        result.add(KugouMv(
          hash: hash,
          name: name,
          singer: singer,
          duration:
              Duration(seconds: seconds is int && seconds > 0 ? seconds : 0),
        ));
      }
      return result;
    } on Object {
      return const [];
    }
  }

  /// 解析可下载直链。[minimumQuality] 形如 '720'，低于它时返回 null。
  Future<
      ({
        String url,
        String? backup,
        String quality,
        int height,
        Duration duration,
      })?> resolve(String hash, {String? minimumQuality}) async {
    final minimum = int.tryParse(minimumQuality ?? '0') ?? 0;
    try {
      final detail = await _getJson(
          'https://mobiles.kugou.com/api/v3/mv/detail?mvhash=$hash&format=json');
      final info = detail is Map && detail['data'] is Map
          ? (detail['data'] as Map)['info']
          : null;
      if (info is! Map) return null;
      final videoId = info['video_id'];
      final seconds = info['mv_timelength'];
      if (videoId is! int) return null;
      final duration = Duration(
          seconds: seconds is int && seconds > 0
              ? seconds
              : (seconds is String ? int.tryParse(seconds) ?? 0 : 0));

      final encode = await _encodeMvid(videoId);
      if (encode == null) return null;
      final payload = await _playInfo(encode);
      if (payload == null) return null;
      final infoMap = payload['info'];
      final h264 = infoMap is Map ? infoMap['h264'] : null;
      final urls = payload['play'];
      if (h264 is! Map || urls is! Map) return null;

      for (final entry in _qualities.entries) {
        if (entry.value < minimum) continue;
        final qualityHash = h264['${entry.key}_hash'];
        if (qualityHash is! String || qualityHash.isEmpty) continue;
        final item = urls[qualityHash.toUpperCase()] ?? urls[qualityHash];
        if (item is! Map) continue;
        final url = '${item['downurl'] ?? ''}'.trim();
        if (url.isEmpty) continue;
        final backups = item['backupdownurl'];
        final backup = backups is List && backups.isNotEmpty
            ? '${backups.first}'.trim()
            : null;
        return (
          url: url,
          backup: backup == null || backup.isEmpty ? null : backup,
          quality: '${entry.value}',
          height: entry.value,
          duration: duration,
        );
      }
      return null;
    } on Object {
      return null;
    }
  }

  Future<String?> _encodeMvid(int videoId) async {
    final cached = _encodeCache[videoId];
    if (cached != null) return cached;
    final response = await _client.get(
      Uri.parse('https://www.kugou.com/mv/$videoId.html'),
      headers: const {
        HttpHeaders.userAgentHeader: _userAgent,
        HttpHeaders.refererHeader: 'https://www.kugou.com/',
      },
    ).timeout(const Duration(seconds: 12));
    if (response.statusCode != HttpStatus.ok) return null;
    final html = utf8.decode(response.bodyBytes, allowMalformed: true);
    final match = RegExp(r'encode_mvid\s*=\s*"([0-9a-z]+)"').firstMatch(html);
    return match?.group(1);
  }

  Future<Map<String, Object?>?> _playInfo(String encodeMvid) async {
    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    final params = <String, String>{
      'appid': '1014',
      'clienttime': timestamp,
      'clientver': '1000',
      'dfid': '-',
      'id': encodeMvid,
      'mid': timestamp,
      'srcappid': '2919',
      'uuid': timestamp,
    };
    params['signature'] = _sign(params);
    final uri = Uri.parse('https://wwwapi.kugou.com/play/mv')
        .replace(queryParameters: params);
    final json = await _getJson(uri.toString());
    if (json is! Map || json['status'] != 1) return null;
    final data = json['data'];
    if (data is! Map) return null;
    return data.cast<String, Object?>();
  }

  Future<File> download(String url, {String? backup}) async {
    try {
      return await _downloadOnce(url);
    } on Object {
      if (backup == null || backup.isEmpty || backup == url) rethrow;
      return _downloadOnce(backup);
    }
  }

  Future<File> _downloadOnce(String url) async {
    final request = http.Request('GET', Uri.parse(url))
      ..headers['User-Agent'] = _userAgent
      ..headers['Referer'] = 'https://www.kugou.com/';
    final response =
        await _client.send(request).timeout(const Duration(seconds: 60));
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      throw FormatException('酷狗 MV 下载失败（${response.statusCode}）。');
    }
    final type = response.headers[HttpHeaders.contentTypeHeader] ?? '';
    if (type.isNotEmpty && !type.startsWith('video/')) {
      throw const FormatException('酷狗 MV 地址返回的不是视频。');
    }
    final directory = await Directory.systemTemp.createTemp('lumio-kugou-mv-');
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

  Future<Object?> _getJson(String url) async {
    final response = await _client.get(
      Uri.parse(url),
      headers: const {
        HttpHeaders.userAgentHeader: _userAgent,
        HttpHeaders.refererHeader: 'https://www.kugou.com/',
      },
    ).timeout(const Duration(seconds: 12));
    if (response.statusCode != HttpStatus.ok) return null;
    return jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
  }

  /// 网页签名：盐 + 参数按名排序后无分隔拼接 + 盐，取 md5。
  static String _sign(Map<String, String> params) {
    final keys = params.keys.toList()..sort();
    final buffer = StringBuffer(_secret);
    for (final key in keys) {
      buffer.write('$key=${params[key]}');
    }
    buffer.write(_secret);
    return crypto.md5.convert(utf8.encode(buffer.toString())).toString();
  }

  void close() => _client.close();
}
