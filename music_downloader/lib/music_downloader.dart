import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'src/gequbao_catalog.dart';
import 'src/quark_access.dart';

export 'src/gequbao_catalog.dart' show GequbaoSong;
export 'src/quark_access.dart' show QuarkDownload;

typedef ImportDownloadedSong = Future<String> Function(
  GequbaoSong song,
  QuarkDownload download,
);
typedef SaveDownloadedLyrics = Future<String> Function(
  GequbaoSong song,
  String lyrics,
);

enum _DownloadKind { song, lyrics }

Future<void> showMusicDownloader(
  BuildContext context, {
  required String keyword,
  ImportDownloadedSong? importSong,
  required SaveDownloadedLyrics saveLyrics,
}) async {
  if (keyword.trim().isEmpty) return;
  final catalog = GequbaoCatalog();
  const quark = QuarkAccessService();
  final canDownloadSong = importSong != null && quark.isAvailable;
  QuarkDownload? download;
  var failureLabel = '歌曲宝搜索失败';
  try {
    final songs = await catalog.search(keyword);
    if (!context.mounted) return;
    if (songs.isEmpty) {
      _showMessage(context, '歌曲宝没有找到匹配歌曲。');
      return;
    }
    final selection =
        await showModalBottomSheet<({GequbaoSong song, _DownloadKind kind})>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: songs.length,
          itemBuilder: (context, index) {
            final song = songs[index];
            void select(_DownloadKind kind) {
              Navigator.pop(context, (song: song, kind: kind));
            }

            return ListTile(
              title: Text(song.title),
              subtitle: Text(
                '${song.artist.isEmpty ? '未知艺术家' : song.artist} · 歌曲宝编号 ${song.id}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Wrap(
                spacing: 2,
                children: [
                  IconButton(
                    tooltip: '下载歌词',
                    icon: const Icon(Icons.lyrics_outlined),
                    onPressed: () => select(_DownloadKind.lyrics),
                  ),
                  if (canDownloadSong)
                    IconButton(
                      tooltip: '下载歌曲',
                      icon: const Icon(Icons.download_rounded),
                      onPressed: () => select(_DownloadKind.song),
                    ),
                ],
              ),
              onTap: () => select(
                canDownloadSong ? _DownloadKind.song : _DownloadKind.lyrics,
              ),
            );
          },
        ),
      ),
    );
    if (selection == null || !context.mounted) return;
    final song = selection.song;
    if (selection.kind == _DownloadKind.lyrics) {
      failureLabel = '歌词下载失败';
      final lyrics = await catalog.lyricsFor(song);
      if (!context.mounted) return;
      final message = await saveLyrics(song, lyrics);
      if (context.mounted) _showMessage(context, message);
    } else if (importSong != null) {
      failureLabel = '在线下载失败';
      final share = await catalog.shareFor(song);
      if (!context.mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      final progress = messenger.showSnackBar(
        const SnackBar(
          content: Text('正在下载歌曲…'),
          duration: Duration(minutes: 12),
        ),
      );
      try {
        download = await quark.download(share);
      } finally {
        if (messenger.mounted) progress.close();
      }
      if (download == null) return;
      final message = await importSong(song, download);
      if (context.mounted) _showMessage(context, message);
    }
  } on PlatformException catch (error) {
    if (context.mounted) {
      _showMessage(context, '$failureLabel：${error.message ?? error.code}');
    }
  } catch (error) {
    if (context.mounted) _showMessage(context, '$failureLabel：$error');
  } finally {
    catalog.close();
    try {
      await download?.file.delete();
    } on FileSystemException {
      // 临时文件可能已被系统清理。
    }
  }
}

void _showMessage(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
