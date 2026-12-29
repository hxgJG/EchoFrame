part of 'app_state.dart';

/// 持久播放列表的增删改与排序。
extension PlaylistState on LumioAppState {
  AppCommandResult? _playlistWriteBlocked() {
    if (_portableBackupBusy || _playlistWriteInFlight) {
      return const AppCommandResult.conflict('正在备份、恢复或保存歌单，请稍后再试。');
    }
    if (_isStorageReadOnly || _storageRetrying) {
      return const AppCommandResult.unavailable('本地歌单暂不可写，原状态未改变。请先重试读取或结束恢复。');
    }
    return null;
  }

  Future<AppCommandResult> _commitPlaylistChange(
    List<Playlist> previous,
    List<Playlist> next,
    String successMessage,
  ) async {
    _playlistsStore.replace(next);
    _notify();
    try {
      await _queueStateSave(
        const <AppStoragePartition>{AppStoragePartition.playlists},
        checked: true,
      );
      return AppCommandResult.succeeded(successMessage);
    } on Object {
      if (listEquals(_playlists, next)) {
        _playlistsStore.replace(previous);
        _notify();
      }
      return const AppCommandResult.failed('歌单未保存，原状态已保留，请重试。');
    }
  }

  Future<AppCommandResult> createPlaylist(String name,
      {Iterable<String> mediaIds = const []}) async {
    final blocked = _playlistWriteBlocked();
    if (blocked != null) return blocked;
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return const AppCommandResult.invalid('歌单名称不能为空。');
    }
    _playlistWriteInFlight = true;
    try {
      final previous = _playlists;
      final validIds =
          mediaIds.where((id) => _findItem(id) != null).toSet().toList();
      final now = DateTime.now();
      final playlist = Playlist(
        id: 'playlist-${now.microsecondsSinceEpoch}',
        name: trimmed,
        description: '自定义播放列表',
        mediaIds: validIds,
        updatedAt: now,
      );
      return await _commitPlaylistChange(
        previous,
        <Playlist>[playlist, ...previous],
        '已创建「$trimmed」，包含 ${validIds.length} 项媒体。',
      );
    } finally {
      _playlistWriteInFlight = false;
    }
  }

  Future<AppCommandResult> renamePlaylist(
      String playlistId, String name) async {
    final blocked = _playlistWriteBlocked();
    if (blocked != null) return blocked;
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return const AppCommandResult.invalid('歌单名称不能为空。');
    }
    final current =
        _playlists.where((playlist) => playlist.id == playlistId).firstOrNull;
    if (current == null) {
      return const AppCommandResult.notFound('这个歌单已经不在了。');
    }
    if (current.name == trimmed) {
      return const AppCommandResult.unchanged('歌单名称没有变化。');
    }
    _playlistWriteInFlight = true;
    try {
      final previous = _playlists;
      _playlistsStore.replace(_playlists
          .map(
            (playlist) => playlist.id == playlistId
                ? playlist.copyWith(name: trimmed, updatedAt: DateTime.now())
                : playlist,
          )
          .toList(growable: false));
      return await _commitPlaylistChange(
          previous, _playlists, '已重命名为「$trimmed」。');
    } finally {
      _playlistWriteInFlight = false;
    }
  }

  Future<AppCommandResult> deletePlaylist(String playlistId) async {
    final blocked = _playlistWriteBlocked();
    if (blocked != null) return blocked;
    final current =
        _playlists.where((playlist) => playlist.id == playlistId).firstOrNull;
    if (current == null) {
      return const AppCommandResult.notFound('这个歌单已经不在了。');
    }
    _playlistWriteInFlight = true;
    try {
      final previous = _playlists;
      _playlistsStore.replace(_playlists
          .where((playlist) => playlist.id != playlistId)
          .toList(growable: false));
      return await _commitPlaylistChange(
          previous, _playlists, '已删除歌单「${current.name}」。');
    } finally {
      _playlistWriteInFlight = false;
    }
  }

  Future<AppCommandResult> addToPlaylist(
      String playlistId, String mediaId) async {
    final blocked = _playlistWriteBlocked();
    if (blocked != null) return blocked;
    if (_findItem(mediaId) == null) {
      return const AppCommandResult.notFound('找不到要加入歌单的媒体。');
    }
    final current =
        _playlists.where((playlist) => playlist.id == playlistId).firstOrNull;
    if (current == null) {
      return const AppCommandResult.notFound('这个歌单已经不在了。');
    }
    if (current.mediaIds.contains(mediaId)) {
      return const AppCommandResult.unchanged('媒体已经在这个歌单中。');
    }
    _playlistWriteInFlight = true;
    try {
      final previous = _playlists;
      _playlistsStore.replace(_playlists.map((playlist) {
        if (playlist.id != playlistId) {
          return playlist;
        }
        return playlist.copyWith(
          mediaIds: <String>[...playlist.mediaIds, mediaId],
          updatedAt: DateTime.now(),
        );
      }).toList(growable: false));
      return await _commitPlaylistChange(
          previous, _playlists, '已向「${current.name}」加入媒体。');
    } finally {
      _playlistWriteInFlight = false;
    }
  }

  Future<AppCommandResult> addManyToPlaylist(
      String playlistId, Iterable<String> mediaIds) async {
    final blocked = _playlistWriteBlocked();
    if (blocked != null) return blocked;
    final validIds = mediaIds.where((id) => _findItem(id) != null).toSet();
    if (validIds.isEmpty) {
      return const AppCommandResult.notFound('找不到要加入歌单的可用媒体。');
    }
    final current =
        _playlists.where((playlist) => playlist.id == playlistId).firstOrNull;
    if (current == null) {
      return const AppCommandResult.notFound('这个歌单已经不在了。');
    }
    final nextIds = <String>{...current.mediaIds, ...validIds}.toList();
    if (nextIds.length == current.mediaIds.length) {
      return const AppCommandResult.unchanged('这些媒体已经在这个歌单中。');
    }
    _playlistWriteInFlight = true;
    try {
      final previous = _playlists;
      _playlistsStore.replace(_playlists.map((playlist) {
        if (playlist.id != playlistId) {
          return playlist;
        }
        return playlist.copyWith(mediaIds: nextIds, updatedAt: DateTime.now());
      }).toList(growable: false));
      final added = nextIds.length - current.mediaIds.length;
      return await _commitPlaylistChange(
          previous, _playlists, '已向「${current.name}」加入 $added 项媒体。');
    } finally {
      _playlistWriteInFlight = false;
    }
  }

  Future<AppCommandResult> removeFromPlaylist(
      String playlistId, String mediaId) async {
    final blocked = _playlistWriteBlocked();
    if (blocked != null) return blocked;
    final current =
        _playlists.where((playlist) => playlist.id == playlistId).firstOrNull;
    if (current == null) {
      return const AppCommandResult.notFound('这个歌单已经不在了。');
    }
    if (!current.mediaIds.contains(mediaId)) {
      return const AppCommandResult.unchanged('媒体已经不在这个歌单中。');
    }
    _playlistWriteInFlight = true;
    try {
      final previous = _playlists;
      _playlistsStore.replace(_playlists.map((playlist) {
        if (playlist.id != playlistId) {
          return playlist;
        }
        return playlist.copyWith(
          mediaIds: playlist.mediaIds
              .where((id) => id != mediaId)
              .toList(growable: false),
          updatedAt: DateTime.now(),
        );
      }).toList(growable: false));
      return await _commitPlaylistChange(
          previous, _playlists, '已从「${current.name}」移除媒体。');
    } finally {
      _playlistWriteInFlight = false;
    }
  }

  Future<AppCommandResult> removeManyFromPlaylist(
      String playlistId, Iterable<String> mediaIds) async {
    final blocked = _playlistWriteBlocked();
    if (blocked != null) return blocked;
    final idsToRemove = mediaIds.toSet();
    if (idsToRemove.isEmpty) {
      return const AppCommandResult.invalid('没有选择要移除的媒体。');
    }
    final current =
        _playlists.where((playlist) => playlist.id == playlistId).firstOrNull;
    if (current == null) {
      return const AppCommandResult.notFound('这个歌单已经不在了。');
    }
    final nextIds = current.mediaIds
        .where((id) => !idsToRemove.contains(id))
        .toList(growable: false);
    if (nextIds.length == current.mediaIds.length) {
      return const AppCommandResult.unchanged('所选媒体已经不在这个歌单中。');
    }
    _playlistWriteInFlight = true;
    try {
      final previous = _playlists;
      _playlistsStore.replace(_playlists.map((playlist) {
        if (playlist.id != playlistId) {
          return playlist;
        }
        return playlist.copyWith(mediaIds: nextIds, updatedAt: DateTime.now());
      }).toList(growable: false));
      final removed = current.mediaIds.length - nextIds.length;
      return await _commitPlaylistChange(
          previous, _playlists, '已从「${current.name}」移除 $removed 项媒体。');
    } finally {
      _playlistWriteInFlight = false;
    }
  }

  Future<AppCommandResult> reorderPlaylistItems(
      String playlistId, int oldIndex, int newIndex) async {
    final blocked = _playlistWriteBlocked();
    if (blocked != null) return blocked;
    final current =
        _playlists.where((playlist) => playlist.id == playlistId).firstOrNull;
    if (current == null) {
      return const AppCommandResult.notFound('这个歌单已经不在了。');
    }
    final mediaIds = List<String>.from(current.mediaIds);
    if (!_canReorder(mediaIds, oldIndex, newIndex)) {
      return const AppCommandResult.invalid('无法调整歌单顺序。');
    }
    _reorder(mediaIds, oldIndex, newIndex);
    _playlistWriteInFlight = true;
    try {
      final previous = _playlists;
      _playlistsStore.replace(_playlists.map((playlist) {
        if (playlist.id != playlistId) {
          return playlist;
        }
        return playlist.copyWith(mediaIds: mediaIds, updatedAt: DateTime.now());
      }).toList(growable: false));
      return await _commitPlaylistChange(previous, _playlists, '已调整歌单顺序。');
    } finally {
      _playlistWriteInFlight = false;
    }
  }
}
