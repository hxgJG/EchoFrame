import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// QQ 音乐 MV 条目。
class QqMv {
  const QqMv({
    required this.mvId,
    required this.vid,
    required this.name,
    required this.artist,
    required this.duration,
    this.cover,
  });

  final String mvId;

  /// 腾讯视频的 vids，用于取播放地址。
  final String vid;
  final String name;
  final String artist;
  final Duration duration;
  final String? cover;
}

/// 解析出的可下载地址。
class QqMvPlay {
  const QqMvPlay({
    required this.url,
    required this.height,
    required this.sizeBytes,
    required this.preview,
    required this.duration,
  });

  final String url;

  /// 720 / 480 / 270 等，按短边分辨率。
  final int height;
  final int sizeBytes;

  /// 服务端允许的试看秒数；等于完整时长说明可完整播放。
  final Duration preview;
  final Duration duration;

  bool get previewOnly =>
      preview > Duration.zero &&
      preview + const Duration(seconds: 2) < duration;
  String get qualityLabel => '${height}p';
}

/// QQ 音乐 MV：搜索走 musicu 搜索接口，播放地址走腾讯视频 getinfo。
///
/// getinfo 返回 `fl.fi` 列表列出可用清晰度，`vl.vi[0]` 给出文件名、vkey 和
/// CDN 主机；直链是 `host + fn + ?vkey=`，实测返回 206 + video/mp4。
class QqMvCatalog {
  QqMvCatalog({http.Client? client}) : _client = client ?? http.Client();

  static const _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Safari/537.36';
  static const _musicu = 'https://u.y.qq.com/cgi-bin/musicu.fcg';
  static const _getinfo = 'https://vv.video.qq.com/getinfo';
  static const _heights = {'fhd': 1080, 'shd': 720, 'hd': 480, 'sd': 270};
  static const _maxBytes = 1 << 30;

  final http.Client _client;

  Future<List<QqMv>> search(String query, {int limit = 8}) async {
    final value = query.trim();
    if (value.isEmpty) return const [];
    final body = jsonEncode({
      'comm': {'ct': '19', 'cv': '1859', 'uin': '0'},
      'req': {
        'method': 'DoSearchForQQMusicDesktop',
        'module': 'music.search.SearchCgiService',
        'param': {
          'num_per_page': limit.clamp(1, 20),
          'page_num': 1,
          'query': value,
          'search_type': 4,
        },
      },
    });
    try {
      final response = await _client
          .post(Uri.parse(_musicu),
              headers: const {
                HttpHeaders.userAgentHeader: _userAgent,
                HttpHeaders.refererHeader: 'https://y.qq.com/',
                HttpHeaders.contentTypeHeader: 'application/json',
              },
              body: body)
          .timeout(const Duration(seconds: 12));
      if (response.statusCode != HttpStatus.ok) return const [];
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map) return const [];
      final req = decoded['req'];
      final data = req is Map ? req['data'] : null;
      final inner = data is Map ? data['body'] : null;
      final mv = inner is Map ? inner['mv'] : null;
      final list = mv is Map ? mv['list'] : null;
      if (list is! List) return const [];
      final result = <QqMv>[];
      for (final raw in list) {
        if (raw is! Map) continue;
        final vid = '${raw['v_id'] ?? ''}'.trim();
        final name = '${raw['mv_name'] ?? ''}'.trim();
        if (vid.isEmpty || name.isEmpty) continue;
        final seconds = raw['duration'];
        result.add(QqMv(
          mvId: '${raw['mv_id'] ?? ''}',
          vid: vid,
          name: name,
          artist: '${raw['singer_name'] ?? ''}'.trim().isEmpty
              ? '未知歌手'
              : '${raw['singer_name']}'.trim(),
          duration:
              Duration(seconds: seconds is int && seconds > 0 ? seconds : 0),
          cover: _https('${raw['mv_pic_url'] ?? ''}'),
        ));
      }
      return result;
    } on Object {
      return const [];
    }
  }

  /// 取可下载地址；[minimumHeight]（如 720）以上才算命中，否则返回 null。
  Future<QqMvPlay?> resolve(String vid, {int minimumHeight = 0}) async {
    final first = await _getinfoFor(vid, 'fhd');
    if (first == null) return null;
    final available = first.available;
    final best =
        available.isEmpty ? null : available.reduce((a, b) => a >= b ? a : b);
    if (best == null || best < minimumHeight) return null;
    // 目标清晰度的名称
    final name = _heights.entries
        .where((entry) => entry.value == best)
        .map((entry) => entry.key)
        .first;
    final info = name == 'fhd' ? first : await _getinfoFor(vid, name);
    if (info == null || info.play == null) return null;
    return info.play;
  }

  Future<_GetInfo?> _getinfoFor(String vid, String defn) async {
    final uri = Uri.parse(_getinfo).replace(queryParameters: {
      'vids': vid,
      'platform': '101001',
      'charge': '0',
      'otype': 'json',
      'defn': defn,
    });
    try {
      final response = await _client.get(uri, headers: const {
        HttpHeaders.userAgentHeader: _userAgent,
        HttpHeaders.refererHeader: 'https://y.qq.com/',
      }).timeout(const Duration(seconds: 15));
      if (response.statusCode != HttpStatus.ok) return null;
      var text = utf8.decode(response.bodyBytes, allowMalformed: true).trim();
      if (text.startsWith('QZOutputJson=')) {
        text = text.substring('QZOutputJson='.length);
      }
      text = text.replaceAll(RegExp(r';+\s*$'), '');
      final decoded = jsonDecode(text);
      if (decoded is! Map) return null;
      final formats = decoded['fl'] is Map
          ? ((decoded['fl'] as Map)['fi'] as List? ?? const [])
          : const [];
      final available = <int>[];
      for (final raw in formats) {
        if (raw is! Map) continue;
        final name = '${raw['name'] ?? ''}';
        final height = _heights[name];
        if (height != null) available.add(height);
      }
      final vl = decoded['vl'];
      final vi = vl is Map && vl['vi'] is List && (vl['vi'] as List).isNotEmpty
          ? (vl['vi'] as List).first
          : null;
      if (vi is! Map) return _GetInfo(available: available, play: null);
      final host = vi['ul'] is Map && (vi['ul'] as Map)['ui'] is List
          ? (((vi['ul'] as Map)['ui'] as List).first?['url'] ?? '')
          : '';
      final fn = '${vi['fn'] ?? ''}';
      final vkey = '${vi['fvkey'] ?? ''}';
      if (host is! String || host.isEmpty || fn.isEmpty || vkey.isEmpty) {
        return _GetInfo(available: available, play: null);
      }
      final size = vi['fs'];
      final preview = decoded['preview'];
      final duration = decoded['tm'];
      final height = _heights[defn] ?? 0;
      return _GetInfo(
        available: available,
        play: QqMvPlay(
          url: '${_https(host)!}$fn?vkey=$vkey',
          height: height,
          sizeBytes: size is int && size > 0 ? size : 0,
          preview:
              Duration(seconds: preview is int && preview > 0 ? preview : 0),
          duration:
              Duration(seconds: duration is int && duration > 0 ? duration : 0),
        ),
      );
    } on Object {
      return null;
    }
  }

  Future<File> download(String url) async {
    final request = http.Request('GET', Uri.parse(url))
      ..headers[HttpHeaders.userAgentHeader] = _userAgent
      ..headers[HttpHeaders.refererHeader] = 'https://y.qq.com/';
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
    final directory = await Directory.systemTemp.createTemp('lumio-qqmv-');
    final file = File('${directory.path}/mv.mp4');
    final sink = file.openWrite();
    var total = 0;
    try {
      await for (final chunk in response.stream) {
        total += chunk.length;
        if (total > _maxBytes) {
          throw const FormatException('MV 超过 1 GiB，已停止下载。');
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

class _GetInfo {
  const _GetInfo({required this.available, required this.play});

  final List<int> available;
  final QqMvPlay? play;
}
