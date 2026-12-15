part of 'online_enhancement_repository.dart';

final detailArtwork = DetailArtwork();

class DetailArtwork {
  final _repo = FileOnlineEnhancementRepository();
  late final _cache = ArtworkCache(_lookup,
      memoryBudget: 12 << 20,
      diskBudget: 96 << 20,
      directoryProvider: () async => Directory(
          '${(await getTemporaryDirectory()).path}/lumio_detail_artwork'));

  Future<Uint8List?> _lookup(String key) async {
    final [String album, String query, List sample] = jsonDecode(key) as List;
    try {
      final response = await _repo._get(Uri.https(
          'c.y.qq.com',
          '/soso/fcgi-bin/client_search_cp',
          {'format': 'json', 'w': query, 'n': '20'}));
      if (response == null || response.statusCode != 200) return null;
      if (jsonDecode(utf8.decode(response.bodyBytes))
          case {'data': {'song': {'list': final List songs}}}) {
        final ids = <String>{};
        for (final song in songs) {
          if (song
              case {
                'albumname': final String name,
                'albummid': final String mid
              }) {
            if (_key(name) == _key(album) &&
                RegExp(r'^[a-zA-Z0-9]{6,32}$').hasMatch(mid)) ids.add(mid);
          }
        }
        for (final mid in ids.take(2)) {
          final image = await _repo._get(Uri.https(
              'y.gtimg.cn', '/music/photo_new/T002R800x800M000$mid.jpg'));
          if (image == null ||
              image.statusCode != 200 ||
              image.bodyBytes.length > 2 << 20) continue;
          final info = await _inspect(image.bodyBytes);
          if (info.edge < 640 || info.edge > 960) continue;
          // 同名专辑也可能有不同封面，核对缩小后的画面再切换。
          var error = 0;
          for (var i = 0; i < sample.length; i++) {
            error += (info.sample[i] - (sample[i] as int)).abs();
          }
          if (error < sample.length * 32) return image.bodyBytes;
        }
      }
    } on Exception {
      return null;
    }
    return null;
  }

  Future<({int edge, List<int> sample})> _inspect(Uint8List bytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    var edge = 0;
    final codec =
        await ui.instantiateImageCodecWithSize(buffer, getTargetSize: (w, h) {
      edge = w > h ? w : h;
      return const ui.TargetImageSize(width: 12, height: 12);
    });
    try {
      final frame = await codec.getNextFrame();
      try {
        final data = await frame.image.toByteData();
        if (data == null) throw const FormatException('无法读取封面');
        return (
          edge: edge,
          sample: [
            for (var i = 0; i < data.lengthInBytes; i++)
              if (i % 4 != 3) data.getUint8(i)
          ]
        );
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  Future<({Uint8List bytes, int edge})> resolve(
      MediaItem item, Uint8List bytes, bool online) async {
    final local = await _inspect(bytes);
    if (local.edge < 640 && !missingAlbum(item.album)) {
      for (final query in [item.album, '${item.title} ${item.artist}']) {
        final key = jsonEncode([item.album, query, local.sample]);
        final hd = await (online ? _cache.load(key) : _cache.cached(key));
        if (hd != null) return (bytes: hd, edge: 800);
      }
    }
    return (bytes: bytes, edge: local.edge);
  }
}
