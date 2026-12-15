import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'src/download_advisor.dart';
import 'src/gequbao_catalog.dart';
import 'src/online_song_downloader.dart';
import 'src/quark_access.dart';

export 'src/download_advisor.dart';
export 'src/gequbao_catalog.dart' show GequbaoSong;
export 'src/online_song_downloader.dart'
    show DownloadCancelled, OnlineSongDownloader;
export 'src/quark_access.dart' show QuarkDownload;

part 'src/music_search_page.dart';
part 'src/online_music_results.dart';

typedef ImportDownloadedSong = Future<String> Function(
  GequbaoSong song,
  QuarkDownload download,
);
typedef SaveDownloadedLyrics = Future<String> Function(
  GequbaoSong song,
  String lyrics,
);

Future<void> showMusicDownloader(
  BuildContext context, {
  required String keyword,
  ImportDownloadedSong? importSong,
  required SaveDownloadedLyrics saveLyrics,
}) async {
  final query = keyword.trim();
  if (query.isEmpty) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => _MusicSearchPage(
        keyword: query,
        importSong: importSong,
        saveLyrics: saveLyrics,
      ),
    ),
  );
}
