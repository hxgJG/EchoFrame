import '../models/media_item.dart';

/// 一次下载任务的状态。
enum DownloadStatus { running, done, failed, interrupted, cancelled, unknown }

/// 下载中心里的一条任务：歌曲或 MV。
///
/// 任务状态会存档；下载器自己的临时文件可用于续传。
class DownloadTask {
  DownloadTask({
    required this.id,
    required this.title,
    required this.kind,
    required this.status,
    this.received = 0,
    this.total,
    this.message,
    this.mediaId,
    this.resultMediaId,
    this.sourceTitle,
    this.sourceArtist,
    this.expectedDuration,
    this.upgradeQuality = false,
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now();

  final String id;

  /// 歌曲 id 或 MV 所属歌曲 id，用于重试。
  final String? mediaId;
  final String title;
  final MediaKind kind;

  /// 入库后的媒体 id，用于「播放」已完成的任务。
  String? resultMediaId;

  /// 原始歌名/歌手，重试时用。
  final String? sourceTitle;
  final String? sourceArtist;
  final Duration? expectedDuration;
  final bool upgradeQuality;
  DownloadStatus status;
  int received;
  int? total;
  String? message;
  DateTime updatedAt;

  /// 用户点了取消；下载器每个数据块检查一次。
  bool cancelRequested = false;
  bool importing = false;

  double? get progress {
    final value = total;
    if (value == null || value <= 0) return null;
    return (received / value).clamp(0, 1);
  }

  String get sizeLabel {
    final done = received;
    final all = total;
    if (all == null || all <= 0) return _mb(done);
    return '${_mb(done)} / ${_mb(all)}';
  }

  static String _mb(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}
