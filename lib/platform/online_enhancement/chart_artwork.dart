part of 'online_enhancement_repository.dart';

/// 榜单的网络图与本地媒体分别缓存，避免刷新媒体库时清掉榜单图片。
class ChartArtwork {
  final _repository = FileOnlineEnhancementRepository();
  late final _cache = ArtworkCache(_load,
      directoryProvider: () async => Directory(
          '${(await getTemporaryDirectory()).path}/lumio_chart_artwork'));
  bool _closed = false;
  void close() {
    _closed = true;
    _repository._client.close();
  }

  Future<Uint8List?> load(
          {required String? url,
          required String title,
          required String artists,
          required String album,
          required Duration? duration,
          required bool lookup}) =>
      _cache.load(jsonEncode(
          [url, title, artists, album, duration?.inMilliseconds, lookup, 156]));

  Future<Uint8List?> _load(String key) async {
    final [
      String? source,
      String title,
      String artists,
      String album,
      int? duration,
      bool lookup,
      int edge
    ] = jsonDecode(key) as List;
    final url = Uri.tryParse(source?.trim() ?? '');
    if (url != null &&
        url.scheme == 'https' &&
        (url.host.endsWith('.music.126.net') ||
            url.host.endsWith('.kugou.com') ||
            url.host == 'y.gtimg.cn')) {
      final small = url.host.endsWith('.music.126.net')
          ? url.replace(queryParameters: {'param': '240y240'})
          : url;
      for (final uri in [small, url]) {
        if (_closed) return null;
        try {
          final response = await _repository._get(uri);
          if (response == null ||
              response.statusCode != 200 ||
              response.bodyBytes.length > (4 << 20)) continue;
          return await artworkThumbnail(response.bodyBytes, edge);
        } on Exception {
          continue;
        }
      }
    }
    if (!lookup || _closed) return null;
    final item = MediaItem(
        id: key,
        kind: MediaKind.audio,
        title: title,
        artist: artists,
        album: album,
        duration: Duration(milliseconds: duration ?? 0),
        path: '',
        folder: '',
        addedAt: DateTime.now(),
        accentColor: const ui.Color(0));
    final match = await _repository.findAlbum(item, true, () => !_closed);
    final path = match?.path;
    if (path == null) return null;
    try {
      return await artworkThumbnail(await File(path).readAsBytes(), edge);
    } on FileSystemException {
      return null;
    }
  }
}
