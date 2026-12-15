part of 'app_state.dart';

/// 在线取歌：搜索、下载并入库。助手和榜单共用同一条链路。
extension OnlineDownloadState on LumioAppState {
  Future<MediaItem> downloadOnlineSong(
    String title,
    String artist, {
    Duration? expectedDuration,
    void Function(String message)? onStatus,
  }) async {
    final downloader = OnlineSongDownloader(advisor: downloadAdvisor);
    try {
      final download = await downloader.download(
        title,
        artist,
        expectedDuration: expectedDuration,
        onStatus: onStatus,
      );
      try {
        return await importOnlineAudio(
          source: download.file,
          gequbaoId: 'agent',
          title: title,
          artist: artist,
          extension: download.extension,
          duration: download.duration,
        );
      } finally {
        try {
          await download.file.delete();
        } on FileSystemException {
          // 导入后临时文件可能已被系统清理。
        }
      }
    } finally {
      downloader.close();
    }
  }
}
