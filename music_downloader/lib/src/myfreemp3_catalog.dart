import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'matching.dart';

/// Finds the same song in the MyFreeMP3 catalog and returns its Quark share.
///
/// The catalog searches one keyword against both the title and the artist, so
/// every entry is filtered here by title, artist credits and version markers
/// before it is used.
class MyFreeMp3Catalog {
  MyFreeMp3Catalog({http.Client? client}) : _client = client ?? http.Client();

  static final _api = Uri.https('www.myfreemp3.com.cn', '/api.php');
  static const _titlePages = 3;
  static const _artistPages = 2;
  static const _maxMatches = 5;
  static const _maxBytes = 1024 * 1024;
  static final _quarkPath = RegExp(r'^/s/[0-9a-z]+/?$', caseSensitive: false);
  final http.Client _client;

  /// Returns the Quark share of the first identical entry, or null when the
  /// catalog has no entry with the same title, artist credits and version.
  Future<Uri?> shareFor(String title, String artist) async {
    final credits = artistKey(artist);
    if (credits.isEmpty) return null;
    final titles = {normalizeTitle(title)};
    final version = versionMarkers(title);
    final ids = <String>[];
    for (final query in {title.trim(), shortTitle(title)}) {
      if (query.isEmpty) continue;
      await _collect(query, _titlePages, ids, titles, credits, version);
      if (ids.length >= _maxMatches) break;
    }
    if (ids.isEmpty) {
      // Exact titles sort to the first pages, so the artist is only a fallback.
      for (final credit in artistCredits(artist).take(2)) {
        await _collect(credit, _artistPages, ids, titles, credits, version);
        if (ids.isNotEmpty) break;
      }
    }
    if (ids.isEmpty) return null;
    return _share(ids.first);
  }

  void close() => _client.close();

  Future<void> _collect(String query, int pages, List<String> ids,
      Set<String> titles, List<String> credits, List<bool> version) async {
    for (var page = 1; page <= pages; page++) {
      final data =
          await _send({'action': 'songs', 'q': query, 'page': '$page'});
      final items = data['items'];
      if (items is! List) throw const FormatException('无法读取在线内容，请稍后重试。');
      for (final item in items) {
        if (item is! Map) continue;
        final id = item['id']?.toString() ?? '';
        final name = item['name']?.toString() ?? '';
        final artist = item['artist']?.toString() ?? '';
        if (id.isEmpty || id == '0' || ids.contains(id) || name.isEmpty) {
          continue;
        }
        if (!titles.contains(normalizeTitle(name))) continue;
        if (!sameArtistKey(credits, artistKey(artist))) continue;
        if (!sameVersion(version, versionMarkers(name))) continue;
        ids.add(id);
        if (ids.length >= _maxMatches) return;
      }
      if (data['has_more'] != true) return;
    }
  }

  Future<Uri> _share(String id) async {
    final state = await _send({'action': 'download-state'}, form: const {});
    final proof = state['proof'];
    final data = await _send({
      'action': 'share'
    }, form: {
      'id': id,
      if (proof is String && proof.isNotEmpty) 'proof': proof,
    });
    final url = data['url'];
    final share = url is String ? Uri.tryParse(url) : null;
    if (share == null ||
        share.scheme != 'https' ||
        share.host != 'pan.quark.cn' ||
        !_quarkPath.hasMatch(share.path)) {
      throw const FormatException('备用来源没有返回可用的音频地址。');
    }
    return share;
  }

  Future<Map<String, dynamic>> _send(Map<String, String> query,
      {Map<String, String>? form}) async {
    final uri = _api.replace(queryParameters: query);
    final cancelled = Completer<void>();
    final timer = Timer(const Duration(seconds: 12), cancelled.complete);
    try {
      final request = http.AbortableRequest(form == null ? 'GET' : 'POST', uri,
          abortTrigger: cancelled.future);
      if (form != null) {
        request.headers['X-Quark-Request'] = '1';
        request.bodyFields = form;
      }
      final response = await _client.send(request);
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (response.statusCode != 200) break;
        if (bytes.length + chunk.length > _maxBytes) {
          throw const FormatException('返回的内容过多，请稍后重试。');
        }
        bytes.add(chunk);
      }
      if (response.statusCode != 200) {
        throw const HttpException('备用在线服务暂不可用，请稍后重试。');
      }
      Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
      } on FormatException {
        throw const FormatException('无法读取在线内容，请稍后重试。');
      }
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('无法读取在线内容，请稍后重试。');
      }
      return decoded;
    } on http.RequestAbortedException {
      throw const HttpException('请求超时，请重试。');
    } finally {
      timer.cancel();
    }
  }
}
