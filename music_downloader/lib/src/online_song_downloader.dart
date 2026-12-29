import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'download_advisor.dart';
import 'gequbao_catalog.dart';
import 'matching.dart';
import 'myfreemp3_catalog.dart';
import 'quark_access.dart';
import 'resumable_download.dart';

/// 按歌名和歌手取回一首可用的 MP3：先找歌曲宝，再退到 MyFreeMP3。
///
/// 用户在下载流程里关掉了登录窗口。
class DownloadCancelled implements Exception {
  const DownloadCancelled();
}

/// 候选顺序是规则优先：歌名、歌手署名、版本标记完全一致 > 原唱参与的合作版
/// （署名包含目标歌手）> 备用来源。存在多个同等候选或失败后是否继续，
/// 可以交给 [DownloadAdvisor] 判断；没有 advisor 时全部走固定规则。
class OnlineSongDownloader {
  OnlineSongDownloader({http.Client? client, DownloadAdvisor? advisor})
      : _gequbao = GequbaoCatalog(client: client),
        _myfreemp3 = MyFreeMp3Catalog(client: client),
        _advisor = advisor;

  final GequbaoCatalog _gequbao;
  final MyFreeMp3Catalog _myfreemp3;
  final DownloadAdvisor? _advisor;

  /// [expectedDuration] 已知目标时长时（例如榜单条目），文件时长差超过 3 秒
  /// 视为选错版本，继续换源。[onStatus] 用于界面提示换源进度。
  Future<QuarkDownload> download(
    String title,
    String artist, {
    bool allowLowQuality = false,
    Duration? expectedDuration,
    void Function(String message)? onStatus,
    Directory? resumeDir,
    String? resumeKey,
    void Function(int received, int? total)? onProgress,
    void Function(Uri directUrl)? onDirectUrl,
    bool Function()? isCancelled,
  }) async {
    final attempts = <DownloadAttempt>[];
    final song = await _findGequbao(title, artist);
    if (song != null) {
      for (var round = 1; round <= 2; round++) {
        try {
          final entry = await _gequbao.downloadEntryFor(song);
          const service = QuarkAccessService();
          QuarkDownload? download;
          if (resumeDir != null && resumeKey != null) {
            // 先试带 Range 的自下载：中断可续传；拿不到直链再交给原生下载。
            download = await service.downloadResumable(
              entry,
              dir: resumeDir,
              key: resumeKey,
              allowLowQuality: allowLowQuality,
              onProgress: onProgress,
              onDirectUrl: onDirectUrl,
              isCancelled: isCancelled,
            );
          }
          download ??=
              await service.download(entry, allowLowQuality: allowLowQuality);
          if (download == null) throw const DownloadCancelled();
          _checkDuration(download, expectedDuration);
          return download;
        } on DownloadCancelled {
          rethrow;
        } on DownloadAborted {
          rethrow;
        } on PlatformException catch (error) {
          // 登录、系统支持与并发状态对每个来源都一样，换源没有意义。
          if (const <String>{'loginRequired', 'unsupported', 'busy'}
              .contains(error.code)) {
            rethrow;
          }
          attempts.add(DownloadAttempt(
              source: '歌曲宝', stage: 'gequbao_share', error: '$error'));
        } catch (error) {
          attempts.add(DownloadAttempt(
              source: '歌曲宝', stage: 'gequbao_share', error: '$error'));
        }
        final action = await _advisor?.decideFailure(title, artist, attempts);
        if (action == DownloadAction.stop) {
          throw FormatException('已停止重试：${attempts.last.error}');
        }
        if (action == DownloadAction.retrySame && round == 1) {
          onStatus?.call('正在重试主来源');
          continue;
        }
        break;
      }
      onStatus?.call('正在尝试备用来源');
    }
    final share = await _myfreemp3.shareFor(title, artist);
    if (share == null) {
      throw FormatException(
          attempts.isEmpty ? '没有找到可下载的版本。' : '主来源失败，备用来源也没有同名同歌手的曲目。');
    }
    final download = await const QuarkAccessService()
        .download(share, allowLowQuality: allowLowQuality);
    if (download == null) {
      throw const DownloadCancelled();
    }
    _checkDuration(download, expectedDuration);
    return download;
  }

  static void _checkDuration(QuarkDownload download, Duration? expected) {
    if (download.duration <= Duration.zero) {
      throw const FormatException('下载到的音频缺少有效时长。');
    }
    if (expected == null || expected <= Duration.zero) return;
    final difference = (download.duration - expected).abs();
    if (difference > const Duration(seconds: 3)) {
      throw FormatException(
          '下载到的版本时长不符（目标 ${expected.inSeconds} 秒，文件 ${download.duration.inSeconds} 秒）。');
    }
  }

  Future<GequbaoSong?> _findGequbao(String title, String artist) async {
    final queries = <String>{
      title.trim(),
      '${title.trim()} ${artist.trim()}'.trim(),
    };
    for (final query in queries) {
      if (query.isEmpty) continue;
      final List<GequbaoSong> results;
      try {
        results = await _gequbao.search(query);
      } on Exception {
        return null;
      }
      final pick = await _chooseFrom(results, title, artist);
      if (pick != null) return pick;
    }
    return null;
  }

  /// 先按规则分层，再让 advisor 在同等候选里挑一个。
  Future<GequbaoSong?> _chooseFrom(
      List<GequbaoSong> results, String title, String artist) async {
    final wantedTitle = normalizeTitle(title);
    final wantedArtists = artistKey(artist);
    final wantedVersion = versionMarkers(title);
    final exact = <GequbaoSong>[];
    final containsOriginal = <GequbaoSong>[];
    for (final song in results) {
      if (normalizeTitle(song.title) != wantedTitle) continue;
      if (!sameVersion(wantedVersion, versionMarkers(song.title))) continue;
      final credits = artistKey(song.artist);
      if (sameArtistKey(wantedArtists, credits)) {
        exact.add(song);
      } else if (wantedArtists.isNotEmpty &&
          wantedArtists.every(credits.contains)) {
        containsOriginal.add(song);
      }
    }
    final pool = exact.isNotEmpty ? exact : containsOriginal;
    if (pool.isEmpty) return null;
    if (pool.length == 1) return pool.single;
    final choice = await _advisor?.chooseCandidate(
      title,
      artist,
      <DownloadCandidate>[
        for (final song in pool)
          DownloadCandidate(
              title: song.title, artist: song.artist, source: '歌曲宝'),
      ],
    );
    if (choice != null && choice >= 0 && choice < pool.length) {
      return pool[choice];
    }
    return pool.first;
  }

  void close() {
    _gequbao.close();
    _myfreemp3.close();
  }
}
