import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;
import 'package:http/http.dart' as http;

import 'quark_access.dart';

/// 网易云歌曲：只用公开接口取元信息和外链音频，不需要登录或夸克分享。
class NeteaseSong {
  const NeteaseSong({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.duration,
    this.coverUrl,
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final Duration duration;
  final String? coverUrl;
}

class NeteaseCatalog {
  NeteaseCatalog({http.Client? client}) : _client = client ?? http.Client();

  static const _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Safari/537.36';
  static const _maxBytes = 128 * 1024 * 1024;
  static final _bareId = RegExp(r'^\d{4,20}$');
  static final _linkId =
      RegExp(r'music\.163\.com/(?:#/)?(?:song|m/song)(?:\?|.*?[?&])id=(\d+)');

  final http.Client _client;

  /// 识别分享链接或纯数字歌曲 ID；不是网易云地址时返回 null。
  static String? songIdFrom(String input) {
    final text = input.trim();
    if (_bareId.hasMatch(text)) return text;
    if (text.length > 2048 || !text.contains('music.163.com')) return null;
    return _linkId.firstMatch(text)?.group(1);
  }

  /// 按歌名+歌手搜索候选，用于挑选不同版本（例如繁体歌词）。
  Future<List<NeteaseSong>> search(String query, {int limit = 10}) async {
    final value = query.trim();
    if (value.isEmpty) return const [];
    final response = await _client.get(
      Uri.https('music.163.com', '/api/cloudsearch/pc', {
        'type': '1',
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
    final songs = body is Map && body['result'] is Map
        ? (body['result'] as Map)['songs']
        : null;
    if (songs is! List) return const [];
    final result = <NeteaseSong>[];
    for (final raw in songs) {
      if (raw is! Map) continue;
      final id = raw['id'];
      if (id is! int) continue;
      final artists = raw['ar'] is List
          ? (raw['ar'] as List)
              .whereType<Map>()
              .map((artist) => '${artist['name'] ?? ''}'.trim())
              .where((name) => name.isNotEmpty)
              .join('、')
          : '';
      final album = raw['al'] is Map ? raw['al'] as Map : const {};
      final duration = raw['dt'];
      result.add(NeteaseSong(
        id: '$id',
        title: '${raw['name'] ?? ''}'.trim(),
        artist: artists.isEmpty ? '未知艺术家' : artists,
        album: '${album['name'] ?? ''}'.trim(),
        duration: Duration(
            milliseconds: duration is int && duration > 0 ? duration : 0),
      ));
    }
    return result;
  }

  Future<NeteaseSong> resolve(String id) async {
    if (!_bareId.hasMatch(id)) {
      throw const FormatException('网易云歌曲 ID 无效。');
    }
    final response = await _client.get(
      Uri.https('music.163.com', '/api/v3/song/detail', {
        'c': jsonEncode([
          {'id': int.parse(id)}
        ]),
      }),
      headers: const {
        HttpHeaders.userAgentHeader: _userAgent,
        HttpHeaders.refererHeader: 'https://music.163.com/',
      },
    ).timeout(const Duration(seconds: 12));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('网易云暂时无法查询这首歌（${response.statusCode}）。');
    }
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    final songs = body is Map ? body['songs'] : null;
    if (songs is! List || songs.isEmpty || songs.first is! Map) {
      throw const FormatException('网易云没有这首歌，可能已下架。');
    }
    final song = songs.first as Map;
    final artists = song['ar'] is List
        ? (song['ar'] as List)
            .whereType<Map>()
            .map((artist) => '${artist['name'] ?? ''}'.trim())
            .where((name) => name.isNotEmpty)
            .join('、')
        : '';
    final album = song['al'] is Map ? song['al'] as Map : const {};
    final milliseconds = song['dt'];
    return NeteaseSong(
      id: id,
      title: '${song['name'] ?? ''}'.trim().isEmpty
          ? '网易云歌曲 $id'
          : '${song['name']}'.trim(),
      artist: artists.isEmpty ? '未知艺术家' : artists,
      album: '${album['name'] ?? ''}'.trim().isEmpty
          ? '未知专辑'
          : '${album['name']}'.trim(),
      duration: Duration(
          milliseconds:
              milliseconds is int && milliseconds > 0 ? milliseconds : 0),
      coverUrl: _httpsCover('${album['picUrl'] ?? ''}'),
    );
  }

  /// 外链音频只有标准音质（通常 128 kbps），下载后按实际大小复核码率。
  Future<QuarkDownload> download(NeteaseSong song,
      {bool allowLowQuality = false}) async {
    final response = await _client.get(
      Uri.https(
          'music.163.com', '/song/media/outer/url', {'id': '${song.id}.mp3'}),
      headers: const {
        HttpHeaders.userAgentHeader: _userAgent,
        HttpHeaders.refererHeader: 'https://music.163.com/',
      },
    ).timeout(const Duration(seconds: 60));
    final bytes = response.bodyBytes;
    final type = response.headers[HttpHeaders.contentTypeHeader] ?? '';
    final audio = type.startsWith('audio/') ||
        (bytes.length > 3 &&
            bytes[0] == 0x49 &&
            bytes[1] == 0x44 &&
            bytes[2] == 0x33) ||
        (bytes.length > 1 && bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0);
    if (response.statusCode != HttpStatus.ok ||
        !audio ||
        bytes.length < 64 * 1024 ||
        bytes.length > _maxBytes) {
      throw const FormatException('这首歌需要会员、已下架或暂不提供外链音频。');
    }
    final duration = song.duration;
    if (duration > Duration.zero) {
      final kbps = (bytes.length * 8) / duration.inMilliseconds;
      if (!allowLowQuality && kbps < QuarkAccessService.minimumBitrateKbps) {
        throw PlatformException(
          code: 'lowAudioQuality',
          message: '网易云外链音质约 ${kbps.round()} kbps。'
              '勾选「允许低音质」后可保存。',
        );
      }
    }
    final directory = await Directory.systemTemp.createTemp('lumio-netease-');
    final extension =
        type.contains('mp4') || type.contains('m4a') ? 'm4a' : 'mp3';
    final file = File('${directory.path}/${song.id}.$extension');
    await file.writeAsBytes(bytes, flush: true);
    return QuarkDownload(file, extension, duration);
  }

  Future<String> lyricsFor(NeteaseSong song) async {
    final response = await _client.get(
      Uri.https('music.163.com', '/api/song/lyric', {
        'id': song.id,
        'lv': '1',
        'kv': '1',
        'tv': '-1',
      }),
      headers: const {
        HttpHeaders.userAgentHeader: _userAgent,
        HttpHeaders.refererHeader: 'https://music.163.com/',
      },
    ).timeout(const Duration(seconds: 12));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('网易云歌词暂时不可用（${response.statusCode}）。');
    }
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    final lyric = body is Map && body['lrc'] is Map
        ? '${(body['lrc'] as Map)['lyric'] ?? ''}'.trim()
        : '';
    if (lyric.isEmpty) throw const FormatException('这首歌暂无带时间标签的歌词。');
    return lyric;
  }

  void close() => _client.close();

  static String? _httpsCover(String value) {
    final url = value.trim();
    if (url.isEmpty) return null;
    return url.replaceFirst(RegExp(r'^http://'), 'https://');
  }
}
