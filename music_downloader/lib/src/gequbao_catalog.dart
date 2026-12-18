import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;

class GequbaoSong {
  const GequbaoSong(
      {required this.id, required this.title, required this.artist});

  final String id;
  final String title;
  final String artist;
}

class GequbaoCatalog {
  GequbaoCatalog({http.Client? client}) : _client = client ?? http.Client();

  static final _origin = Uri.https('www.gequbao.com');
  static const _songHosts = {'www.gequbao.com', 'gequbao.com'};
  static final _songPath = RegExp(r'^/music/(\d+)/?$');
  static final _quarkPath = RegExp(r'^/s/[a-z0-9]+/?$', caseSensitive: false);
  static const _maxPageBytes = 2 * 1024 * 1024;
  final http.Client _client;

  Future<List<GequbaoSong>> search(String keyword) async {
    final query = keyword.trim();
    if (query.isEmpty) return const [];
    if (query.length > 80) throw const FormatException('关键词不能超过 80 字。');
    final page = await _page(
      Uri(scheme: 'https', host: _origin.host, pathSegments: ['s', query]),
    );
    final songs = <String, GequbaoSong>{};
    for (final link in page.querySelectorAll('a[href^="/music/"]')) {
      final id = _songPath.firstMatch(link.attributes['href'] ?? '')?.group(1);
      final label = link.attributes['title']?.trim() ?? '';
      final text = (label.isEmpty ? link.text : label)
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (id == null || text.isEmpty) continue;
      final separator = text.lastIndexOf(' - ');
      final title = separator < 0 ? text : text.substring(0, separator);
      final artist = separator < 0 ? '' : text.substring(separator + 3);
      songs.putIfAbsent(
          id, () => GequbaoSong(id: id, title: title, artist: artist));
    }
    return songs.values.toList(growable: false);
  }

  Future<Uri> downloadEntryFor(GequbaoSong song) async {
    final detailUrl = _songUrl(song);
    final page = await _page(detailUrl);
    final button = page.querySelector('a#btn-download-mp3');
    if (button == null) {
      throw const FormatException('这首歌暂时没有可用的下载入口。');
    }
    // A button without a share link may prepare a direct download in the page.
    return _parseShare(button.attributes['href'], detailUrl) ?? detailUrl;
  }

  Future<String> lyricsFor(GequbaoSong song) async {
    final page = await _page(_songUrl(song));
    final content = page.querySelector('#content-lrc');
    final lines = content?.innerHtml
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n');
    final text =
        lines == null ? '' : html.parseFragment(lines).text?.trim() ?? '';
    if (text.isEmpty) throw const FormatException('这首歌暂无可下载的歌词。');
    return text;
  }

  static Uri _songUrl(GequbaoSong song) {
    final path = '/music/${song.id}';
    if (!_songPath.hasMatch(path) || song.id.endsWith('/')) {
      throw const FormatException('歌曲信息无效，请重新搜索。');
    }
    return _origin.resolve(path);
  }

  static Uri? _parseShare(String? href, Uri detailUrl) {
    if (href == null || href.trim().isEmpty) return null;
    try {
      var url = detailUrl.resolve(href.trim());
      if (url.scheme == 'https' &&
          url.authority == url.host &&
          _songHosts.contains(url.host) &&
          url.path.startsWith('/dp/')) {
        final encoded = Uri.decodeComponent(url.path.substring(4));
        url = Uri.parse(
            utf8.decode(base64Url.decode(base64Url.normalize(encoded))));
      }
      if (url.scheme == 'https' &&
          url.authority == 'pan.quark.cn' &&
          _quarkPath.hasMatch(url.path)) {
        return url;
      }
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
    return null;
  }

  /// 站点在高峰期单页要 10 秒以上，超时给宽一点，并且超时后重试一次。
  Future<Document> _page(Uri uri) async {
    try {
      return await _pageOnce(uri, const Duration(seconds: 30));
    } on Object catch (error) {
      final retryable = error is HttpException ||
          error is TimeoutException ||
          error is FormatException;
      if (!retryable) rethrow;
      return _pageOnce(uri, const Duration(seconds: 30));
    }
  }

  Future<Document> _pageOnce(Uri uri, Duration timeout) async {
    final cancelled = Completer<void>();
    final timer = Timer(timeout, cancelled.complete);
    try {
      final request =
          http.AbortableRequest('GET', uri, abortTrigger: cancelled.future)
            ..followRedirects = false;
      final response = await _client.send(request);
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (response.statusCode != 200) break;
        if (bytes.length + chunk.length > _maxPageBytes) {
          throw const FormatException('返回的内容过多，请缩小搜索范围。');
        }
        bytes.add(chunk);
      }
      if (response.statusCode != 200) {
        throw const HttpException('在线服务暂不可用，请稍后重试。');
      }
      try {
        return html.parse(utf8.decode(bytes.takeBytes()));
      } on FormatException {
        throw const FormatException('无法读取在线内容，请稍后重试。');
      }
    } on http.RequestAbortedException {
      throw const HttpException('请求超时，请重试。');
    } finally {
      timer.cancel();
    }
  }

  void close() => _client.close();
}
