import 'package:music_downloader/music_downloader.dart';

import '../../core/models/media_item.dart';
import 'lyrics_script.dart';

/// 从在线曲库找一份“繁体版/简体版”歌词，而不是本地转换。
class OnlineLyricsSwap {
  OnlineLyricsSwap({NeteaseCatalog? catalog})
      : _catalog = catalog ?? NeteaseCatalog();

  final NeteaseCatalog _catalog;

  /// 候选歌词文本与来源说明；找不到符合字形要求的版本时返回 null。
  Future<({String lyricsText, String source, double ratio})?> find(
    MediaItem item, {
    required bool traditional,
  }) async {
    final title = item.title.trim();
    final artist = item.artist.trim();
    if (title.isEmpty) return null;
    final query =
        artist.isEmpty || artist.startsWith('未知') ? title : '$title $artist';
    final candidates = await _catalog.search(query);
    ({String lyricsText, String source, double ratio})? best;
    var tried = 0;
    for (final song in candidates) {
      if (tried >= 5) break;
      final sameTitle =
          song.title.contains(title) || title.contains(song.title);
      final sameArtist = artist.isEmpty ||
          artist.startsWith('未知') ||
          song.artist.contains(artist) ||
          artist.contains(song.artist);
      if (!sameTitle || !sameArtist) continue;
      tried++;
      final String lyrics;
      try {
        lyrics = await _catalog.lyricsFor(song);
      } on Object {
        continue;
      }
      if (lyrics.trim().length < 40) continue;
      final ratio = traditionalRatio(lyrics);
      final matches = traditional ? ratio >= 0.25 : ratio <= 0.15;
      if (!matches) continue;
      final score = traditional ? ratio : 1 - ratio;
      if (best == null || score > best.ratio) {
        best = (
          lyricsText: lyrics,
          source: song.album.isEmpty
              ? song.title
              : '${song.album} · ${song.artist}',
          ratio: score,
        );
      }
    }
    return best;
  }

  void close() => _catalog.close();
}
