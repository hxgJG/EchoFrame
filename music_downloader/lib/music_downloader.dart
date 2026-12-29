import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'src/download_advisor.dart';
import 'src/gequbao_catalog.dart';
import 'src/netease_catalog.dart';
import 'src/online_song_downloader.dart';
import 'src/quark_access.dart';

export 'src/download_advisor.dart';
export 'src/gequbao_catalog.dart' show GequbaoSong;
export 'src/kugou_mv_catalog.dart' show KugouMv, KugouMvCatalog;
export 'src/netease_catalog.dart' show NeteaseCatalog, NeteaseSong;
export 'src/netease_mv_catalog.dart' show NeteaseMv, NeteaseMvCatalog;
export 'src/online_song_downloader.dart'
    show DownloadCancelled, OnlineSongDownloader;
export 'src/qq_mv_catalog.dart' show QqMv, QqMvCatalog, QqMvPlay;
export 'src/quark_access.dart' show QuarkDownload;
export 'src/resumable_download.dart'
    show DownloadAborted, DownloadProgress, ResumableDownloader;

part 'src/music_search_page.dart';
part 'src/online_music_results.dart';

typedef ImportDownloadedSong = Future<String> Function(
  GequbaoSong song,
  QuarkDownload download,
);
typedef DownloadOnlineSong = Future<String> Function(
  String title,
  String artist, {
  required bool allowLowQuality,
  String? gequbaoId,
  String? neteaseId,
});
typedef SaveDownloadedLyrics = Future<String> Function(
  GequbaoSong song,
  String lyrics,
);

Future<void> showMusicDownloader(
  BuildContext context, {
  required String keyword,
  ImportDownloadedSong? importSong,
  DownloadOnlineSong? downloadSong,
  required SaveDownloadedLyrics saveLyrics,
}) async {
  final query = keyword.trim();
  if (query.isEmpty) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => _MusicSearchPage(
        keyword: query,
        importSong: importSong,
        downloadSong: downloadSong,
        saveLyrics: saveLyrics,
      ),
    ),
  );
}
