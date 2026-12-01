import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;

class GequbaoSong {
  const GequbaoSong(this.id, this.title, this.artist);

  final String id;
  final String title;
  final String artist;
}

class GequbaoLyrics {
  const GequbaoLyrics(this.text);

  final String text;
}

class GequbaoDetails {
  const GequbaoDetails({required this.lyricsText, this.lastLyric});

  final String lyricsText;
  final Duration? lastLyric;
}

class GequbaoService {
  GequbaoService({http.Client? client}) : _client = client ?? http.Client();

  static final Uri _origin = Uri.https('www.gequbao.com');
  static final _songPath = RegExp(r'^/music/(\d+)$');
  static final _sharePath = RegExp(r'^/s/[A-Za-z0-9_-]+/?$');
  static const _maxPageBytes = 2 * 1024 * 1024;
  final http.Client _client;
  final _songPages = <String, Future<Document>>{};

  Future<List<GequbaoSong>> search(String keyword) async {
    final query = keyword.trim();
    if (query.isEmpty) return const [];
    if (query.length > 80) throw const FormatException('关键词不能超过 80 字。');
    final page =
        await _page(_origin.resolve('/s/${Uri.encodeComponent(query)}'));
    final songs = <String, GequbaoSong>{};
    for (final link in page.querySelectorAll('a[href^="/music/"]')) {
      final id = _songPath.firstMatch(link.attributes['href'] ?? '')?.group(1);
      final label = link.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (id == null || label.isEmpty) continue;
      final parts = label.split(' - ');
      final title = parts.first.trim();
      if (title.isEmpty) continue;
      songs.putIfAbsent(
        id,
        () => GequbaoSong(id, title, parts.skip(1).join(' - ').trim()),
      );
    }
    return songs.values.toList(growable: false);
  }

  Future<Document> _songPage(GequbaoSong song) {
    final path = '/music/${song.id}';
    if (!_songPath.hasMatch(path)) throw const FormatException('歌曲编号无效。');
    return _songPages.putIfAbsent(song.id, () => _page(_origin.resolve(path)));
  }

  Future<GequbaoLyrics?> fetchLyrics(GequbaoSong song) async {
    final page = await _songPage(song);
    final content = page.querySelector('#content-lrc');
    if (content == null) return null;
    final lines = content.innerHtml
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n');
    final text = html.parseFragment(lines).text?.trim() ?? '';
    return text.isEmpty ? null : GequbaoLyrics(text);
  }

  Future<GequbaoDetails> details(GequbaoSong song) async {
    final lyrics = await fetchLyrics(song);
    if (lyrics == null) return const GequbaoDetails(lyricsText: '');
    final timestamps =
        RegExp(r'\[(\d+):(\d+(?:\.\d+)?)\]').allMatches(lyrics.text);
    Duration? last;
    for (final timestamp in timestamps) {
      final minutes = int.parse(timestamp.group(1)!);
      final seconds = double.parse(timestamp.group(2)!);
      last = Duration(milliseconds: ((minutes * 60 + seconds) * 1000).round());
    }
    return GequbaoDetails(
      lyricsText: lyrics.text,
      lastLyric: last,
    );
  }

  Future<Uri?> resolveShare(GequbaoSong song) async {
    final page = await _songPage(song);
    for (final link in page.querySelectorAll('a[href^="/dp/"]')) {
      final encoded = link.attributes['href']!.substring(4);
      try {
        final share = Uri.tryParse(utf8.decode(base64Url.decode(encoded)));
        if (share != null &&
            share.scheme == 'https' &&
            share.host == 'pan.quark.cn' &&
            share.authority == share.host &&
            _sharePath.hasMatch(share.path)) {
          return share;
        }
      } on FormatException {
        continue;
      }
    }
    return null;
  }

  Future<Document> _page(Uri uri) async {
    final cancelled = Completer<void>();
    final timer = Timer(const Duration(seconds: 15), cancelled.complete);
    try {
      final request =
          http.AbortableRequest('GET', uri, abortTrigger: cancelled.future)
            ..followRedirects = false;
      final response = await _client.send(request);
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (response.statusCode != 200) break;
        if (bytes.length + chunk.length > _maxPageBytes) {
          throw const FormatException('歌曲宝页面过大，请缩小搜索范围。');
        }
        bytes.add(chunk);
      }
      if (response.statusCode != 200) {
        throw HttpException('歌曲宝暂不可用（HTTP ${response.statusCode}）。');
      }
      return html.parse(utf8.decode(bytes.takeBytes()));
    } on http.RequestAbortedException {
      throw const HttpException('歌曲宝响应超时，请重试。');
    } finally {
      timer.cancel();
    }
  }

  void close() => _client.close();
}
