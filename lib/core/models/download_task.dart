import '../models/media_item.dart';

/// 一次下载任务的状态。
enum DownloadStatus { running, done, failed }

/// 下载中心里的一条任务：歌曲或 MV。
///
/// 只保存在内存里，应用退出后任务列表清空；未完成的文件本身留在
/// `downloads/` 目录，重新下载时会自动续传。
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
  }) : updatedAt = DateTime.now();

  final String id;

  /// 歌曲 id 或 MV 所属歌曲 id，用于重试。
  final String? mediaId;
  final String title;
  final MediaKind kind;
  DownloadStatus status;
  int received;
  int? total;
  String? message;
  DateTime updatedAt;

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
