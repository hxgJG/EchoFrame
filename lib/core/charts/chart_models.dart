/// 三个音乐平台的榜单条目与合并规则所需的模型。
///
/// 只保存榜单元数据和平台引用，不保存音频；音频按需通过现有下载链路获取。
library;

T? _firstOrNull<T>(Iterable<T> values, bool Function(T) test) {
  for (final value in values) {
    if (test(value)) return value;
  }
  return null;
}

enum ChartPlatform { netease, qq, kugou }

extension ChartPlatformLabel on ChartPlatform {
  String get label => switch (this) {
        ChartPlatform.netease => '网易云音乐',
        ChartPlatform.qq => 'QQ 音乐',
        ChartPlatform.kugou => '酷狗音乐',
      };

  String get shortLabel => switch (this) {
        ChartPlatform.netease => '网易云',
        ChartPlatform.qq => 'QQ',
        ChartPlatform.kugou => '酷狗',
      };

  /// 合并计分权重：三平台地位相当，酷狗榜单更新频率稍低，权重略减。
  double get weight => switch (this) {
        ChartPlatform.netease => 1,
        ChartPlatform.qq => 1,
        ChartPlatform.kugou => 0.9,
      };
}

enum ChartKind { hot, fresh, rising }

extension ChartKindLabel on ChartKind {
  String get label => switch (this) {
        ChartKind.hot => '热歌榜',
        ChartKind.fresh => '新歌榜',
        ChartKind.rising => '飙升榜',
      };
}

/// 单个平台榜单中的一条记录。
class ChartTrack {
  const ChartTrack({
    required this.platform,
    required this.kind,
    required this.rank,
    required this.id,
    required this.title,
    required this.artists,
    this.album = '',
    this.duration,
    this.cover,
    this.link,
  });

  final ChartPlatform platform;
  final ChartKind kind;
  final int rank;
  final String id;
  final String title;
  final List<String> artists;
  final String album;
  final Duration? duration;
  final String? cover;
  final String? link;

  String get artistText => artists.join('、');

  Map<String, Object?> toJson() => <String, Object?>{
        'platform': platform.name,
        'kind': kind.name,
        'rank': rank,
        'id': id,
        'title': title,
        'artists': artists,
        'album': album,
        if (duration != null) 'durationSeconds': duration!.inSeconds,
        if (cover != null) 'cover': cover,
        if (link != null) 'link': link,
      };

  static ChartTrack? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final platform = _firstOrNull(
        ChartPlatform.values, (value) => value.name == raw['platform']);
    final kind =
        _firstOrNull(ChartKind.values, (value) => value.name == raw['kind']);
    final title = raw['title'];
    final id = raw['id'];
    if (platform == null || kind == null || title is! String || id is! String) {
      return null;
    }
    final seconds = raw['durationSeconds'];
    return ChartTrack(
      platform: platform,
      kind: kind,
      rank: raw['rank'] is int ? raw['rank'] as int : 0,
      id: id,
      title: title,
      artists: raw['artists'] is List
          ? (raw['artists'] as List).whereType<String>().toList(growable: false)
          : const <String>[],
      album: raw['album'] is String ? raw['album'] as String : '',
      duration:
          seconds is int && seconds > 0 ? Duration(seconds: seconds) : null,
      cover: raw['cover'] is String ? raw['cover'] as String : null,
      link: raw['link'] is String ? raw['link'] as String : null,
    );
  }
}

/// 同一个人气歌曲在某个平台榜单中的位置。
class ChartHit {
  const ChartHit(
      {required this.platform, required this.kind, required this.rank});

  final ChartPlatform platform;
  final ChartKind kind;
  final int rank;

  Map<String, Object?> toJson() => <String, Object?>{
        'platform': platform.name,
        'kind': kind.name,
        'rank': rank
      };

  static ChartHit? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final platform = _firstOrNull(
        ChartPlatform.values, (value) => value.name == raw['platform']);
    final kind =
        _firstOrNull(ChartKind.values, (value) => value.name == raw['kind']);
    final rank = raw['rank'];
    if (platform == null || kind == null || rank is! int) return null;
    return ChartHit(platform: platform, kind: kind, rank: rank);
  }
}

/// 跨平台去重后的榜单条目。
class ChartEntry {
  const ChartEntry({
    required this.key,
    required this.title,
    required this.artists,
    required this.hits,
    required this.score,
    this.album = '',
    this.duration,
    this.cover,
    this.reference,
    this.previousRank,
  });

  /// 归一化歌名与歌手组成的稳定键，用于跨天比对。
  final String key;
  final String title;
  final List<String> artists;
  final List<ChartHit> hits;
  final double score;
  final String album;
  final Duration? duration;
  final String? cover;

  /// 用于解析下载的首选平台引用。
  final ChartTrack? reference;

  /// 上一次榜单中的名次，null 表示新上榜。
  final int? previousRank;

  int get platformCount => hits.map((hit) => hit.platform).toSet().length;

  String get artistText => artists.join('、');

  ChartEntry copyWith({int? previousRank, bool clearPreviousRank = false}) =>
      ChartEntry(
        key: key,
        title: title,
        artists: artists,
        hits: hits,
        score: score,
        album: album,
        duration: duration,
        cover: cover,
        reference: reference,
        previousRank:
            clearPreviousRank ? null : previousRank ?? this.previousRank,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'key': key,
        'title': title,
        'artists': artists,
        'hits': hits.map((hit) => hit.toJson()).toList(growable: false),
        'score': score,
        'album': album,
        if (duration != null) 'durationSeconds': duration!.inSeconds,
        if (cover != null) 'cover': cover,
        if (reference != null) 'reference': reference!.toJson(),
        if (previousRank != null) 'previousRank': previousRank,
      };

  static ChartEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['key'];
    final title = raw['title'];
    if (key is! String || title is! String) return null;
    final artists = raw['artists'] is List
        ? (raw['artists'] as List).whereType<String>().toList(growable: false)
        : const <String>[];
    final hits = raw['hits'] is List
        ? (raw['hits'] as List)
            .map(ChartHit.fromJson)
            .whereType<ChartHit>()
            .toList(growable: false)
        : const <ChartHit>[];
    final seconds = raw['durationSeconds'];
    return ChartEntry(
      key: key,
      title: title,
      artists: artists,
      hits: hits,
      score: raw['score'] is num ? (raw['score'] as num).toDouble() : 0,
      album: raw['album'] is String ? raw['album'] as String : '',
      duration:
          seconds is int && seconds > 0 ? Duration(seconds: seconds) : null,
      cover: raw['cover'] is String ? raw['cover'] as String : null,
      reference: ChartTrack.fromJson(raw['reference']),
      previousRank:
          raw['previousRank'] is int ? raw['previousRank'] as int : null,
    );
  }
}

/// 某一天的完整榜单快照。
class ChartSnapshot {
  const ChartSnapshot({
    required this.date,
    required this.generatedAt,
    required this.entries,
    this.failures = const <String, String>{},
    this.trackCount = 0,
  });

  /// ISO 日期（本地时区的 yyyy-MM-dd）。
  final String date;
  final DateTime generatedAt;
  final List<ChartEntry> entries;

  /// 抓取失败的平台，值为失败原因；失败的平台不参与当次合并。
  final Map<String, String> failures;

  /// 原始条目数，用于展示“来自 N 条榜单记录”。
  final int trackCount;

  int get platformCount => entries
      .expand((entry) => entry.hits.map((hit) => hit.platform))
      .toSet()
      .length;

  /// 参与合并的榜单张数（平台 × 类型）。
  int get chartCount => entries
      .expand((entry) => entry.hits)
      .map((hit) => '${hit.platform.name}:${hit.kind.name}')
      .toSet()
      .length;

  Map<String, Object?> toJson() => <String, Object?>{
        'date': date,
        'generatedAt': generatedAt.toIso8601String(),
        'trackCount': trackCount,
        'failures': failures,
        'entries':
            entries.map((entry) => entry.toJson()).toList(growable: false),
      };

  static ChartSnapshot? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final date = raw['date'];
    final generatedAt = DateTime.tryParse(raw['generatedAt'] as String? ?? '');
    if (date is! String || generatedAt == null) return null;
    final entries = raw['entries'] is List
        ? (raw['entries'] as List)
            .map(ChartEntry.fromJson)
            .whereType<ChartEntry>()
            .toList(growable: false)
        : const <ChartEntry>[];
    return ChartSnapshot(
      date: date,
      generatedAt: generatedAt,
      entries: entries,
      failures: raw['failures'] is Map
          ? (raw['failures'] as Map)
              .map((key, value) => MapEntry('$key', '$value'))
          : const <String, String>{},
      trackCount: raw['trackCount'] is int ? raw['trackCount'] as int : 0,
    );
  }
}
