import '../core/models/playlist.dart';

/// 持久歌单与有序媒体引用的唯一所有者。
class PlaylistStore {
  PlaylistStore([Iterable<Playlist> initial = const <Playlist>[]])
      : _value = List<Playlist>.from(initial);

  List<Playlist> _value;
  List<Playlist> get value => _value;

  void replace(Iterable<Playlist> value) {
    _value = List<Playlist>.from(value, growable: false);
  }
}
