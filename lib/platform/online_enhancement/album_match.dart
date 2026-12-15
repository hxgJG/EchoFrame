part of 'online_enhancement_repository.dart';

bool missingAlbum(String value) => const {
      '',
      '未知专辑',
      'unknown',
      'unknown album',
      '<unknown>'
    }.contains(value.trim().toLowerCase());

String _key(String name) =>
    name.toLowerCase().replaceAll(RegExp(r'[\s·‧•，,。!！?？、（）()\-_.]'), '');

String _trackName(String name) => _key(name.replaceFirst(
    RegExp(r'[(（](?:with\s+[^()]+|feat\.\s*[^()]+|粤语?|国语?)[)）]$',
        caseSensitive: false),
    ''));

bool missingArtist(String artist) =>
    artist.trim().isEmpty ||
    artist.trim().startsWith('未知') ||
    artist.trim().toLowerCase().startsWith('unknown');
typedef _AlbumMatch = ({String album, String? artist, String? path});
typedef AlbumAdvisor = Future<int?> Function(
    List<Map<String, Object?>> choices);

Future<void> _validateCover(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes, targetWidth: 32);
  try {
    (await codec.getNextFrame()).image.dispose();
  } finally {
    codec.dispose();
  }
}

extension AlbumLookup on FileOnlineEnhancementRepository {
  Future<_AlbumMatch?> findAlbum(
      MediaItem item, bool needsCover, bool Function() active,
      {AlbumAdvisor? advise}) async {
    if (!active() || item.title.trim().isEmpty) return null;
    _AlbumMatch? fallback;
    try {
      fallback = await _qqAlbum(item, needsCover, active, advise);
      if (fallback != null && (!needsCover || fallback.path != null))
        return fallback;
    } on Exception {
      // 备用目录独立处理网络和数据错误。
    }
    if (!active()) return null;
    try {
      return await _neteaseAlbum(item, needsCover, active) ?? fallback;
    } on Exception {
      return fallback;
    }
  }

  /// 找一张与当前封面不同的候选封面（换封面用），返回专辑名与本地缓存路径。
  Future<({String album, String path})?> findAlternateCover(
    MediaItem item, {
    required String currentHash,
    required bool Function() active,
  }) async {
    final artist = item.artist.trim();
    final title = item.title.trim();
    if (missingArtist(artist) || title.isEmpty || !active()) return null;
    final response = await _get(Uri.https(
        'c.y.qq.com',
        '/soso/fcgi-bin/client_search_cp',
        {'format': 'json', 'w': '$title $artist', 'n': '20'}));
    if (response == null || response.statusCode != 200) return null;
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    if (data case {'data': {'song': {'list': final List rows}}}) {
      final wanted = _trackName(title);
      final artistKey = _key(artist);
      final candidates = <String, String>{}; // albummid -> album
      for (final row in rows) {
        if (row
            case {
              'songname': final String name,
              'albumname': final String album,
              'albummid': final String mid,
              'singer': final List singers,
            }) {
          if (missingAlbum(album) ||
              !RegExp(r'^[a-zA-Z0-9]{6,32}$').hasMatch(mid)) continue;
          if (_trackName(name) != wanted) continue;
          final names =
              singers.whereType<Map>().map((s) => _key('${s['name']}'));
          if (!names.contains(artistKey)) continue;
          candidates.putIfAbsent(mid, () => album);
        }
      }
      for (final entry in candidates.entries) {
        if (!active()) return null;
        final path = await _cover(
          'alt-${entry.key}',
          Uri.https('y.gtimg.cn',
              '/music/photo_new/T002R500x500M000${entry.key}.jpg'),
          active,
        );
        if (path == null) continue;
        try {
          final bytes = await File(path).readAsBytes();
          if (sha256.convert(bytes).toString() == currentHash) continue;
        } on FileSystemException {
          continue;
        }
        return (album: entry.value, path: path);
      }
    }
    return null;
  }

  Future<_AlbumMatch?> _qqAlbum(MediaItem item, bool needsCover,
      bool Function() active, AlbumAdvisor? advise) async {
    final parts = item.title.split(RegExp(r'\s*[-–—]\s*'));
    final tagged = missingArtist(item.artist) &&
        parts.length == 2 &&
        parts.every((s) => s.isNotEmpty);
    final artist = tagged ? parts.last : item.artist.trim();
    final unknown = missingArtist(artist);
    final performers = unknown
        ? <String>[]
        : artist
            .split(RegExp(r'[/、&，,]'))
            .map(_key)
            .where((s) => s.isNotEmpty)
            .toList();
    final title = (tagged ? parts.first : item.title)
        .trim()
        .replaceFirst(RegExp(r'[(（](?:\d+秒)?(?:铃声版?|片段版?)[)）]$'), '')
        .trim();
    if (title.isEmpty || (unknown && item.duration == Duration.zero))
      return null;
    final query =
        [title, if (performers.isNotEmpty) performers.first].join(' ');
    await Future<void>.delayed(requestDelay);
    if (!active()) return null;
    final response = await _get(Uri.https(
        'c.y.qq.com',
        '/soso/fcgi-bin/client_search_cp',
        {'format': 'json', 'w': query, 'n': '20'}));
    if (response == null || response.statusCode != 200) return null;
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    if (data case {'data': {'song': {'list': final List rows}}}) {
      final wanted = _trackName(title);
      final known = !missingAlbum(item.album);
      final candidates = <({
        String album,
        String mid,
        double score,
        String artists,
        String name,
        num seconds
      })>[];
      for (final row in rows) {
        if (row
            case {
              'songname': final String name,
              'albumname': final String album,
              'albummid': final String mid,
              'interval': final num seconds,
              'singer': final List singers
            }) {
          if (missingAlbum(album) ||
              !RegExp(r'^[a-zA-Z0-9]{6,32}$').hasMatch(mid)) continue;
          final labels = singers
              .whereType<Map>()
              .map((s) => s['name'])
              .whereType<String>()
              .where((s) => !missingArtist(s))
              .toList();
          if (labels.isEmpty) continue;
          final names = labels.map(_key).toSet();
          final delta = (seconds - item.duration.inMilliseconds / 1000).abs();
          final exact = _trackName(name) == wanted;
          // 兼容漏掉一个字的长歌名，仅在歌手和时长同时吻合时使用。
          if (!exact) {
            final full = _trackName(name);
            if (unknown ||
                delta > 7 ||
                wanted.length < 4 ||
                (full.length - wanted.length).abs() != 1) continue;
            final longer = full.length > wanted.length ? full : wanted;
            final shorter = full.length > wanted.length ? wanted : full;
            if (!Iterable.generate(longer.length)
                .any((i) => longer.replaceRange(i, i + 1, '') == shorter))
              continue;
          }
          final band = artist == '黄家驹' &&
              names.contains('beyond') &&
              exact &&
              delta <= 3;
          if (!unknown && !band && !performers.every(names.contains)) continue;
          final same = known && _trackName(album) == _trackName(item.album);
          if (unknown && (!exact || delta > 1.5)) continue;
          if (!same && item.duration == Duration.zero && known) continue;
          if (item.duration != Duration.zero &&
              title == item.title.trim() &&
              delta > (same ? 12 : 7)) continue;
          if (!same &&
              RegExp(r'演唱会|现场|伴奏|\blive\b|remix', caseSensitive: false)
                  .hasMatch(album) &&
              !RegExp(r'演唱会|现场|伴奏|\blive\b|remix', caseSensitive: false)
                  .hasMatch(title)) continue;
          final score = (same ? 100 : 0) +
              (exact ? 25 : 0) +
              (known && _key(item.album).contains(_key(album)) ? 12 : 0) -
              delta -
              (names.length > performers.length ? 4 : 0);
          candidates.add((
            album: album,
            mid: mid,
            score: score,
            artists: labels.join('、'),
            name: name,
            seconds: seconds
          ));
        }
      }
      if (candidates.isEmpty || !active()) return null;
      final ranked = candidates.asMap().entries.toList()
        ..sort((a, b) {
          final order = b.value.score.compareTo(a.value.score);
          return order != 0 ? order : a.key.compareTo(b.key);
        });
      final options = ranked.map((e) => e.value).take(8).toList();
      final ambiguous =
          unknown && candidates.map((c) => c.artists).toSet().length > 1;
      int? selected;
      if (advise != null &&
          (missingArtist(item.artist) ||
              (options.length > 1 &&
                  options.first.score - options[1].score < 8))) {
        selected = await advise([
          for (final c in options)
            {
              'title': c.name,
              'artist': c.artists,
              'album': c.album,
              'seconds': c.seconds
            }
        ]);
        if (!active()) return null;
        if (selected != null && (selected < 0 || selected >= options.length))
          selected = null;
      }
      if (ambiguous && selected == null) return null;
      final best = options[selected ?? 0];
      final path = needsCover
          ? await _cover(
              'qq-${best.mid}',
              Uri.https('y.gtimg.cn',
                  '/music/photo_new/T002R500x500M000${best.mid}.jpg'),
              active)
          : null;
      return (album: best.album, artist: best.artists, path: path);
    }
    return null;
  }

  Future<String?> _cover(String id, Uri url, bool Function() active) async {
    final root = await _cacheDirectory();
    final file = File('${root.path}/lumio_online_enhancement/album-$id.cover');
    if (await file.exists() && await file.length() > 0) return file.path;
    if (!active()) return null;
    final image = await _get(url);
    if (image == null ||
        image.statusCode != 200 ||
        image.bodyBytes.length > (4 << 20) ||
        !active()) return null;
    await _validateCover(image.bodyBytes);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(image.bodyBytes, flush: true);
    return file.path;
  }

  Future<_AlbumMatch?> _neteaseAlbum(
      MediaItem item, bool needsCover, bool Function() active) async {
    final artist = item.artist.trim();
    final title = item.title
        .replaceFirst(RegExp(r'[(（](?:\d+秒)?(?:铃声版?|片段版?)[)）]$'), '')
        .trim();
    final excerpt = title != item.title.trim();
    if (artist.isEmpty ||
        artist.startsWith('未知') ||
        artist.toLowerCase().startsWith('unknown') ||
        title.isEmpty ||
        _isRateLimited) return null;
    await Future<void>.delayed(requestDelay);
    if (!active()) return null;
    final response = await _get(Uri.https(
        'music.163.com',
        '/api/cloudsearch/pc',
        {'type': '1', 'limit': '30', 'offset': '0', 's': '$title $artist'}));
    if (response == null || response.statusCode != 200) return null;
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    if (data case {'result': {'songs': final List songs}}) {
      final known = !missingAlbum(item.album);
      final special = RegExp(
          r'演唱会|现场|伴奏|混音|翻唱|remix|\blive\b|concert|instrumental',
          caseSensitive: false);
      final collection = RegExp(
          r'精选|合集|经典|金曲|精選|合輯|情歌集|天碟|系列|影视剧音乐|best of|greatest hits',
          caseSensitive: false);
      double best = double.negativeInfinity;
      String? album;
      Uri? picture;
      int? id;
      for (final song in songs) {
        if (song
            case {
              'name': final String name,
              'ar': final List artists,
              'dt': final num ms,
              'al': {
                'id': final int albumId,
                'name': final String record,
                'picUrl': final String url
              }
            }) {
          if (_key(name) != _key(title) || missingAlbum(record) || albumId <= 0)
            continue;
          final performers =
              artists.whereType<Map>().map((a) => _key('${a['name']}')).toSet();
          if (!performers.contains(_key(artist)) &&
              !artist
                  .split(RegExp(r'[/、&，,]'))
                  .every((a) => performers.contains(_key(a)))) continue;
          if (known && _key(record) != _key(item.album)) continue;
          if (!known && special.hasMatch(record) && !special.hasMatch(title))
            continue;
          final delta = item.duration == Duration.zero || excerpt
              ? 0.0
              : (item.duration.inMilliseconds - ms).abs() / 1000;
          if (delta > 12) continue;
          final score = -(delta > 3 ? delta - 3 : 0.0) -
              (collection.hasMatch(record) ? 8.0 : 0) -
              (performers.length > 1 ? 3.0 : 0);
          if (score <= best) continue;
          best = score;
          album = record;
          id = albumId;
          picture = Uri.tryParse(url);
        }
      }
      if (album == null && known && active()) {
        await Future<void>.delayed(requestDelay);
        if (!active()) return null;
        final direct = await _get(Uri.https(
            'music.163.com', '/api/cloudsearch/pc', {
          'type': '10',
          'limit': '15',
          'offset': '0',
          's': '${item.album} $artist'
        }));
        if (direct == null || direct.statusCode != 200) return null;
        if (jsonDecode(utf8.decode(direct.bodyBytes))
            case {'result': {'albums': final List records}}) {
          for (final record in records) {
            if (record
                case {
                  'id': final int albumId,
                  'name': final String name,
                  'artist': {'name': final String owner},
                  'picUrl': final String url
                }) {
              if (albumId > 0 &&
                  _key(name) == _key(item.album) &&
                  _key(owner) == _key(artist)) {
                album = name;
                id = albumId;
                picture = Uri.tryParse(url);
                break;
              }
            }
          }
        }
      }
      if (album == null || id == null) return null;
      String? path;
      if (needsCover &&
          picture != null &&
          picture.host.endsWith('.music.126.net') &&
          !picture.hasPort &&
          picture.userInfo.isEmpty &&
          active()) {
        try {
          path = await _cover(
              '$id',
              picture.replace(
                  scheme: 'https', queryParameters: {'param': '500y500'}),
              active);
        } on Exception {
          // 图片下载失败时仍保留已匹配的专辑名。
        }
      }
      return (album: album, artist: null, path: path);
    }
    return null;
  }
}
