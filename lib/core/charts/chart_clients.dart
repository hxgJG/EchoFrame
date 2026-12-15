/// 网易云、QQ 音乐、酷狗音乐榜单的公开接口读取。
///
/// 每个平台按需取「热歌榜 / 新歌榜 / 飙升榜」前 [ChartClient.limit] 首，
/// 返回带名次的 [ChartTrack]。接口失败只抛 [ChartSourceException]，
/// 由调用方按平台隔离失败，不影响其他平台。
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'chart_models.dart';

class ChartSourceException implements Exception {
  ChartSourceException(this.platform, this.message);

  final ChartPlatform platform;
  final String message;

  @override
  String toString() => '${platform.label}：$message';
}

class ChartClient {
  ChartClient({http.Client? client, this.limit = 50})
      : _client = client ?? http.Client();

  static const _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const _mobileUserAgent =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  /// 每个榜单保留的条目数。
  final int limit;
  final http.Client _client;

  void close() => _client.close();

  /// 读取一个平台的一种榜单。名次从 1 开始。
  Future<List<ChartTrack>> fetch(ChartPlatform platform, ChartKind kind) =>
      switch (platform) {
        ChartPlatform.netease => _netease(kind),
        ChartPlatform.qq => _qq(kind),
        ChartPlatform.kugou => _kugou(kind),
      };

  Future<Object?> _json(ChartPlatform platform, Uri uri,
      {required String referer, String? userAgent}) async {
    final http.Response response;
    try {
      response = await _client.get(uri, headers: <String, String>{
        'User-Agent': userAgent ?? _userAgent,
        'Referer': referer,
      }).timeout(const Duration(seconds: 12));
    } on TimeoutException {
      throw ChartSourceException(platform, '请求超时');
    } on http.ClientException catch (error) {
      throw ChartSourceException(platform, error.message);
    }
    if (response.statusCode != 200) {
      throw ChartSourceException(platform, 'HTTP ${response.statusCode}');
    }
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    try {
      return jsonDecode(body);
    } on FormatException {
      throw ChartSourceException(platform, '返回内容不是有效 JSON');
    }
  }

  /// 网易云：先取榜单目录拿到三个官方榜单 id，再按 id 读歌单详情。
  Future<List<ChartTrack>> _netease(ChartKind kind) async {
    final catalog = await _json(
      ChartPlatform.netease,
      Uri.parse('https://music.163.com/api/toplist'),
      referer: 'https://music.163.com/',
    );
    final list = catalog is Map ? catalog['list'] : null;
    if (list is! List) {
      throw ChartSourceException(ChartPlatform.netease, '榜单目录格式异常');
    }
    Map? chart;
    for (final item in list) {
      if (item is Map && '${item['name'] ?? ''}'.trim() == kind.label) {
        chart = item;
        break;
      }
    }
    final id = '${chart?['id'] ?? ''}';
    if (chart == null || id.isEmpty) {
      throw ChartSourceException(ChartPlatform.netease, '没有找到${kind.label}');
    }
    final detail = await _json(
      ChartPlatform.netease,
      Uri.parse('https://music.163.com/api/playlist/detail?id=$id'),
      referer: 'https://music.163.com/',
    );
    final tracks = detail is Map && detail['result'] is Map
        ? (detail['result'] as Map)['tracks']
        : null;
    if (tracks is! List) {
      throw ChartSourceException(ChartPlatform.netease, '榜单歌曲格式异常');
    }
    final result = <ChartTrack>[];
    for (final track in tracks) {
      if (track is! Map) continue;
      final songId = '${track['id'] ?? ''}';
      final title = '${track['name'] ?? ''}'.trim();
      if (songId.isEmpty || title.isEmpty) continue;
      final artists = track['artists'] is List
          ? (track['artists'] as List)
              .whereType<Map>()
              .map((artist) => '${artist['name'] ?? ''}'.trim())
              .where((name) => name.isNotEmpty)
              .toList(growable: false)
          : const <String>[];
      final album = track['album'] is Map ? track['album'] as Map : const {};
      final duration = track['duration'];
      result.add(ChartTrack(
        platform: ChartPlatform.netease,
        kind: kind,
        rank: result.length + 1,
        id: songId,
        title: title,
        artists: artists,
        album: '${album['name'] ?? ''}'.trim(),
        duration: duration is num && duration > 0
            ? Duration(milliseconds: duration.toInt())
            : null,
        cover: _secureCover('${album['picUrl'] ?? ''}'),
        link: 'https://music.163.com/#/song?id=$songId',
      ));
      if (result.length >= limit) break;
    }
    return result;
  }

  /// QQ 音乐：榜单 id 固定（热歌 26、新歌 27、飙升 62），一次取前 N 首。
  Future<List<ChartTrack>> _qq(ChartKind kind) async {
    const ids = <ChartKind, String>{
      ChartKind.hot: '26',
      ChartKind.fresh: '27',
      ChartKind.rising: '62',
    };
    final topId = ids[kind]!;
    final uri = Uri.https('c.y.qq.com', '/v8/fcg-bin/fcg_v8_toplist_cp.fcg', {
      'topid': topId,
      'song_begin': '0',
      'song_num': '$limit',
      'format': 'json',
      'inCharset': 'utf8',
      'outCharset': 'utf-8',
      'notice': '0',
      'platform': 'h5',
      'needNewCode': '1',
      'tpl': '3',
      'page': 'detail',
      'type': 'top',
    });
    final data =
        await _json(ChartPlatform.qq, uri, referer: 'https://y.qq.com/');
    final songs = data is Map ? data['songlist'] : null;
    if (songs is! List) {
      throw ChartSourceException(ChartPlatform.qq, '榜单歌曲格式异常');
    }
    final result = <ChartTrack>[];
    for (final item in songs) {
      final track = item is Map ? item['data'] : null;
      if (track is! Map) continue;
      final songId = '${track['songmid'] ?? ''}';
      final title = '${track['songname'] ?? ''}'.trim();
      if (songId.isEmpty || title.isEmpty) continue;
      final artists = track['singer'] is List
          ? (track['singer'] as List)
              .whereType<Map>()
              .map((singer) => '${singer['name'] ?? ''}'.trim())
              .where((name) => name.isNotEmpty)
              .toList(growable: false)
          : const <String>[];
      final albumMid = '${track['albummid'] ?? ''}';
      final interval = track['interval'];
      result.add(ChartTrack(
        platform: ChartPlatform.qq,
        kind: kind,
        rank: result.length + 1,
        id: songId,
        title: title,
        artists: artists,
        album: '${track['albumname'] ?? ''}'.trim(),
        duration: interval is num && interval > 0
            ? Duration(seconds: interval.toInt())
            : null,
        cover: albumMid.isEmpty
            ? null
            : 'https://y.gtimg.cn/music/photo_new/T002R300x300M000$albumMid.jpg',
        link: 'https://y.qq.com/n/ryqq/songDetail/$songId',
      ));
      if (result.length >= limit) break;
    }
    return result;
  }

  /// 服务端仍会返回 http 封面，统一升级为 https。
  static String? _secureCover(String value) {
    final url = value.trim();
    if (url.isEmpty) return null;
    return url.replaceFirst(RegExp(r'^http://'), 'https://');
  }

  /// 酷狗：榜单 id 固定（TOP500 8888、新歌 74534、飙升 6666）。
  Future<List<ChartTrack>> _kugou(ChartKind kind) async {
    const ids = <ChartKind, int>{
      ChartKind.hot: 8888,
      ChartKind.fresh: 74534,
      ChartKind.rising: 6666,
    };
    // 该接口的证书与域名不匹配，酷狗官方移动端同样用 http 访问。
    final uri = Uri.parse('http://mobilecdn.kugou.com/api/v3/rank/song'
        '?version=9108&plat=0&ranktype=0&area_code=1'
        '&rankid=${ids[kind]}&page=1&pagesize=$limit&with_res_tag=0');
    final data = await _json(ChartPlatform.kugou, uri,
        referer: 'https://m.kugou.com/', userAgent: _mobileUserAgent);
    final payload = data is Map ? data['data'] : null;
    final songs = payload is Map ? payload['info'] : null;
    if (songs is! List) {
      throw ChartSourceException(ChartPlatform.kugou, '榜单歌曲格式异常');
    }
    final result = <ChartTrack>[];
    for (final item in songs) {
      if (item is! Map) continue;
      final title = '${item['songname'] ?? ''}'.trim();
      final hash = '${item['hash'] ?? ''}';
      if (title.isEmpty || hash.isEmpty) continue;
      final authors = item['authors'];
      final artists = authors is List
          ? authors
              .whereType<Map>()
              .map((author) => '${author['author_name'] ?? ''}'.trim())
              .where((name) => name.isNotEmpty)
              .toList(growable: false)
          : const <String>[];
      final duration = item['duration'];
      final cover = '${item['album_sizable_cover'] ?? ''}'.trim();
      result.add(ChartTrack(
        platform: ChartPlatform.kugou,
        kind: kind,
        rank: result.length + 1,
        id: hash,
        title: title,
        artists: artists,
        album: '${item['album_name'] ?? ''}'.trim(),
        duration: duration is num && duration > 0
            ? Duration(seconds: duration.toInt())
            : null,
        cover: cover.isEmpty
            ? null
            : cover
                .replaceFirst('{size}', '400')
                .replaceFirst('http://', 'https://'),
        link: 'https://www.kugou.com/song/#hash=$hash',
      ));
      if (result.length >= limit) break;
    }
    return result;
  }
}
