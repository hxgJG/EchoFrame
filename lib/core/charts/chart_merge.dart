/// 把三个平台的榜单条目归一化、去重并合并成忆光榜单。
///
/// 去重分两步：先按「归一化歌名 + 歌手集合」精确合并，再对同名但歌手写法
/// 不同的记录做一次近似合并（歌手有交集且时长相差不超过 3 秒）。合并后的
/// 名次由平台权重和原始名次折算，出现平台越多、原榜名次越靠前越靠前。
library;

import 'chart_models.dart';

class ChartMerger {
  const ChartMerger({this.durationTolerance = const Duration(seconds: 3)});

  final Duration durationTolerance;

  /// 合并一次抓取结果。同一平台同一榜单重复出现的条目只保留名次最好的。
  ChartSnapshot merge({
    required List<ChartTrack> tracks,
    required String date,
    required Map<String, String> failures,
    Map<String, int> previousRanks = const <String, int>{},
    DateTime? generatedAt,
    int limit = 50,
  }) {
    final groups = <String, List<ChartTrack>>{};
    for (final track in tracks) {
      final key = '${_titleKey(track.title)}|${_artistKey(track.artists)}';
      groups.putIfAbsent(key, () => <ChartTrack>[]).add(track);
    }

    final merged = <_MergedGroup>[
      for (final group in groups.values) _MergedGroup.fromTracks(group),
    ];
    _mergeSimilar(merged);

    final entries = <ChartEntry>[];
    for (final group in merged) {
      final hits = <String, ChartHit>{};
      for (final track in group.tracks) {
        final id = '${track.platform.name}:${track.kind.name}';
        final existing = hits[id];
        if (existing == null || track.rank < existing.rank) {
          hits[id] = ChartHit(
              platform: track.platform, kind: track.kind, rank: track.rank);
        }
      }
      final orderedHits = hits.values.toList(growable: false)
        ..sort((a, b) {
          final byRank = a.rank.compareTo(b.rank);
          if (byRank != 0) return byRank;
          return a.platform.index.compareTo(b.platform.index);
        });
      var score = 0.0;
      for (final hit in orderedHits) {
        final percentile = 1 - (hit.rank - 1) / limit.clamp(1, 1000);
        score += hit.platform.weight * percentile.clamp(0, 1);
      }
      final platforms = orderedHits.map((hit) => hit.platform).toSet().length;
      score += 0.2 * (platforms - 1);
      final reference = _reference(group.tracks, orderedHits.first.platform);
      String? cover;
      for (final track in group.tracks) {
        if (track.cover != null && track.cover!.isNotEmpty) {
          cover = track.cover;
          break;
        }
      }
      final key = group.key;
      entries.add(ChartEntry(
        key: key,
        title: reference?.title ?? group.title,
        artists: reference?.artists ?? group.artists,
        hits: orderedHits,
        score: double.parse(score.toStringAsFixed(3)),
        album: reference?.album ?? '',
        duration: reference?.duration,
        cover: cover,
        reference: reference,
        previousRank: previousRanks[key],
      ));
    }
    entries.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byPlatforms = b.platformCount.compareTo(a.platformCount);
      if (byPlatforms != 0) return byPlatforms;
      final byRank = (a.hits.first.rank).compareTo(b.hits.first.rank);
      if (byRank != 0) return byRank;
      return a.title.compareTo(b.title);
    });

    return ChartSnapshot(
      date: date,
      generatedAt: generatedAt ?? DateTime.now(),
      entries: entries,
      failures: Map<String, String>.unmodifiable(failures),
      trackCount: tracks.length,
    );
  }

  /// 从同一组里挑出用于下载解析的参考记录：优先名次最好的平台。
  ChartTrack? _reference(List<ChartTrack> tracks, ChartPlatform platform) {
    ChartTrack? best;
    for (final track in tracks) {
      if (track.platform != platform) continue;
      if (best == null || track.rank < best.rank) best = track;
    }
    if (best != null) return best;
    for (final track in tracks) {
      if (best == null || track.rank < best.rank) best = track;
    }
    return best;
  }

  /// 同名同版本、但歌手写法不同的记录合并到同一组。
  void _mergeSimilar(List<_MergedGroup> groups) {
    final byTitle = <String, List<_MergedGroup>>{};
    for (final group in groups) {
      byTitle
          .putIfAbsent(_titleKey(group.title), () => <_MergedGroup>[])
          .add(group);
    }
    final removed = <_MergedGroup>{};
    for (final bucket in byTitle.values) {
      if (bucket.length < 2) continue;
      for (var index = 0; index < bucket.length; index++) {
        final left = bucket[index];
        if (removed.contains(left)) continue;
        for (var other = index + 1; other < bucket.length; other++) {
          final right = bucket[other];
          if (removed.contains(right)) continue;
          if (!_looksSame(bucket[index], right)) continue;
          left.absorb(right);
          removed.add(right);
        }
      }
    }
    groups.removeWhere(removed.contains);
  }

  bool _looksSame(_MergedGroup left, _MergedGroup right) {
    final shared = left.artistSet.intersection(right.artistSet);
    if (shared.isEmpty) return false;
    final leftDuration = left.duration;
    final rightDuration = right.duration;
    if (leftDuration != null && rightDuration != null) {
      if ((leftDuration - rightDuration).abs() > durationTolerance)
        return false;
    }
    return true;
  }
}

class _MergedGroup {
  _MergedGroup(this.key, this.title, this.artists, this.artistSet, this.tracks);

  factory _MergedGroup.fromTracks(List<ChartTrack> tracks) {
    final first = tracks.first;
    final artistSet = tracks.expand((track) => track.artists).toSet();
    return _MergedGroup(
      '${_titleKey(first.title)}|${_artistKey(first.artists)}',
      first.title,
      first.artists,
      artistSet,
      List<ChartTrack>.from(tracks),
    );
  }

  final String key;
  final String title;
  final List<String> artists;
  final Set<String> artistSet;
  final List<ChartTrack> tracks;

  Duration? get duration {
    for (final track in tracks) {
      if (track.duration != null) return track.duration;
    }
    return null;
  }

  void absorb(_MergedGroup other) {
    tracks.addAll(other.tracks);
    artistSet.addAll(other.artistSet);
  }
}

/// 全半角、大小写与空白的归一化，用于跨平台比对。
String normalizeChartText(String value) {
  final buffer = StringBuffer();
  for (final rune in value.runes) {
    if (rune >= 0xFF01 && rune <= 0xFF5E) {
      buffer.writeCharCode(rune - 0xFEE0);
    } else if (rune == 0x3000 || rune == 0x00A0) {
      buffer.writeCharCode(0x20);
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString().toLowerCase().trim();
}

final _space = RegExp(r'\s+');
final _creditSplit = RegExp(r'[/、,&;]|\bfeat\.?\b|\bft\.?\b');

String _titleKey(String title) {
  final text = normalizeChartText(title);
  return text
      .replaceAll(RegExp(r'\s*-\s*(live|remix|伴奏|翻唱|cover|demo).*$'), '')
      .replaceAll(_space, '')
      .replaceAll(RegExp('["\'“”‘’《》<>()]'), '');
}

String _artistKey(List<String> artists) {
  final names = <String>{};
  for (final artist in artists) {
    for (final part in normalizeChartText(artist).split(_creditSplit)) {
      final name = part.replaceAll(_space, '');
      if (name.isNotEmpty) names.add(name);
    }
  }
  final sorted = names.toList(growable: false)..sort();
  return sorted.join(',');
}

/// 按榜单类型重新排序：只统计该类型下的命中，跨平台合成一个名次。
///
/// [kind] 为 null 时按快照里已经算好的综合名次返回。
List<ChartEntry> rankEntries(
  List<ChartEntry> entries, {
  ChartKind? kind,
  int limit = 50,
}) {
  if (kind == null) return List<ChartEntry>.unmodifiable(entries);
  final scored = <(double, ChartEntry)>[];
  for (final entry in entries) {
    final hits =
        entry.hits.where((hit) => hit.kind == kind).toList(growable: false);
    if (hits.isEmpty) continue;
    var score = 0.0;
    final platforms = <ChartPlatform>{};
    for (final hit in hits) {
      final percentile = 1 - (hit.rank - 1) / limit.clamp(1, 1000);
      score += hit.platform.weight * percentile.clamp(0, 1);
      platforms.add(hit.platform);
    }
    score += 0.2 * (platforms.length - 1);
    scored.add((score, entry));
  }
  scored.sort((left, right) {
    final byScore = right.$1.compareTo(left.$1);
    if (byScore != 0) return byScore;
    final leftBest = _bestRank(left.$2, kind);
    final rightBest = _bestRank(right.$2, kind);
    final byRank = leftBest.compareTo(rightBest);
    if (byRank != 0) return byRank;
    return left.$2.title.compareTo(right.$2.title);
  });
  return [for (final (_, entry) in scored) entry];
}

int _bestRank(ChartEntry entry, ChartKind kind) {
  var best = 1 << 30;
  for (final hit in entry.hits) {
    if (hit.kind == kind && hit.rank < best) best = hit.rank;
  }
  return best;
}
