import '../core/models/media_item.dart';

/// 媒体条目集合、身份及关联索引的唯一所有者。
class LibraryStore {
  LibraryStore(Iterable<MediaItem> audio, Iterable<MediaItem> video)
      : _audio = List<MediaItem>.from(audio),
        _video = List<MediaItem>.from(video);

  List<MediaItem> _audio;
  List<MediaItem> _video;
  Map<String, MediaItem>? _index;
  List<MediaItem>? _indexAudio;
  List<MediaItem>? _indexVideo;

  List<MediaItem> get audio => _audio;
  List<MediaItem> get video => _video;

  void replaceAudio(Iterable<MediaItem> items) {
    _audio = items.toList(growable: false);
    _index = null;
  }

  void replaceVideo(Iterable<MediaItem> items) {
    _video = items.toList(growable: false);
    _index = null;
  }

  void replace(Iterable<MediaItem> audio, Iterable<MediaItem> video) {
    _audio = audio.toList(growable: false);
    _video = video.toList(growable: false);
    _index = null;
  }

  Map<String, MediaItem> get byId {
    final cached = _index;
    if (cached != null &&
        identical(_indexAudio, _audio) &&
        identical(_indexVideo, _video)) {
      return cached;
    }
    final index = <String, MediaItem>{
      for (final item in _audio) item.id: item,
      for (final item in _video) item.id: item,
    };
    _index = index;
    _indexAudio = _audio;
    _indexVideo = _video;
    return index;
  }
}
