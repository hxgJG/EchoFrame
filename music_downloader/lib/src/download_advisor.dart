/// 下载编排中的可选决策钩子：由调用方（应用内的大模型适配层）实现。
///
/// 插件本身不依赖任何模型服务；没有 advisor 时全部走确定性规则。
library;

/// 供 advisor 判断的候选曲目。
class DownloadCandidate {
  const DownloadCandidate({
    required this.title,
    required this.artist,
    this.album = '',
    this.source = '',
  });

  final String title;
  final String artist;
  final String album;
  final String source;

  Map<String, Object?> toJson() => <String, Object?>{
        'title': title,
        'artist': artist,
        if (album.isNotEmpty) 'album': album,
        if (source.isNotEmpty) 'source': source,
      };
}

/// 失败后的下一步动作。
enum DownloadAction { retrySame, nextSource, stop }

/// 失败记录，交给 advisor 判断是否继续。
class DownloadAttempt {
  const DownloadAttempt({
    required this.source,
    required this.stage,
    required this.error,
  });

  final String source;
  final String stage;
  final String error;

  Map<String, Object?> toJson() =>
      <String, Object?>{'source': source, 'stage': stage, 'error': error};
}

/// 决策钩子。返回值都是可选的：null 表示交给默认规则。
abstract class DownloadAdvisor {
  /// 在多个同名候选里挑一个，返回候选下标。
  Future<int?> chooseCandidate(
    String title,
    String artist,
    List<DownloadCandidate> candidates,
  );

  /// 决定失败后的动作。
  Future<DownloadAction?> decideFailure(
    String title,
    String artist,
    List<DownloadAttempt> attempts,
  );
}
