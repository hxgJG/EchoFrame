/// 榜单日常刷新：抓取三平台九张榜、合并去重、落盘，并给出当日结果。
library;

import 'dart:async';

import 'chart_clients.dart';
import 'chart_merge.dart';
import 'chart_models.dart';
import 'chart_store.dart';

class ChartService {
  ChartService({required ChartStore store, ChartClient? client})
      : _client = client ?? ChartClient(),
        _store = store;

  static const _platforms = <ChartPlatform>[
    ChartPlatform.netease,
    ChartPlatform.qq,
    ChartPlatform.kugou,
  ];
  static const _kinds = <ChartKind>[
    ChartKind.hot,
    ChartKind.fresh,
    ChartKind.rising,
  ];

  final ChartClient _client;
  final ChartStore _store;

  Future<ChartSnapshot?> latest() => _store.loadLatest();

  /// 上一份快照，用于按类型计算新上榜与升降。
  Future<ChartSnapshot?> previous() async {
    final dates = await _store.storedDates();
    if (dates.length < 2) return null;
    return _store.load(dates[1]);
  }

  /// 当天没有快照时抓取一次；[force] 为 true 时即使当天已有也重新抓取。
  ///
  /// 单个平台失败只记录在 [ChartSnapshot.failures] 里，其余平台照常合并。
  /// 全部平台都失败时保留旧快照并抛出 [ChartSourceException]，避免把榜单清空。
  Future<ChartSnapshot> refresh({bool force = false, DateTime? now}) async {
    final today = ChartStore.dateKey(now ?? DateTime.now());
    final previous = await _store.loadLatest();
    if (!force && previous != null && previous.date == today) {
      return previous;
    }
    final tracks = <ChartTrack>[];
    final failures = <String, String>{};
    await Future.wait(<Future<void>>[
      for (final platform in _platforms) _collect(platform, tracks, failures),
    ]);
    if (tracks.isEmpty) {
      throw ChartSourceException(ChartPlatform.netease, '所有平台榜单都读取失败');
    }
    final previousRanks = <String, int>{
      if (previous != null && previous.date != today)
        for (final (index, entry) in previous.entries.indexed)
          entry.key: index + 1,
    };
    final snapshot = const ChartMerger().merge(
      tracks: tracks,
      date: today,
      failures: failures,
      previousRanks: previousRanks,
      generatedAt: now ?? DateTime.now(),
    );
    await _store.save(snapshot);
    await _store.prune();
    return snapshot;
  }

  Future<void> _collect(
    ChartPlatform platform,
    List<ChartTrack> tracks,
    Map<String, String> failures,
  ) async {
    final platformTracks = <ChartTrack>[];
    for (final kind in _kinds) {
      try {
        platformTracks.addAll(await _client.fetch(platform, kind));
      } on ChartSourceException catch (error) {
        failures['${platform.name}:${kind.name}'] = error.message;
      } on Exception catch (error) {
        failures['${platform.name}:${kind.name}'] = '$error';
      }
    }
    if (platformTracks.isEmpty) {
      failures.putIfAbsent(platform.name, () => '没有任何榜单返回数据');
    }
    tracks.addAll(platformTracks);
  }

  void close() => _client.close();
}
