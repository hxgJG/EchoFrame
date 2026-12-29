import 'package:music_downloader/music_downloader.dart';

import 'ai_client.dart';

/// 把应用内的大模型配置接到下载编排的决策钩子上。
///
/// 客户端在每次决策时通过 [clientProvider] 读取当前配置，而不是长期持有
/// 创建时的引用。页面可能缓存下载器，但关闭或修改智能辅助后仍会立即降级
/// 到本地规则。
class AiDownloadAdvisor implements DownloadAdvisor {
  const AiDownloadAdvisor(this.clientProvider);

  final AiClient? Function() clientProvider;

  @override
  Future<int?> chooseCandidate(
    String title,
    String artist,
    List<DownloadCandidate> candidates,
  ) async {
    final client = clientProvider();
    if (client == null) return null;
    return client.chooseCandidate(title, artist, candidates);
  }

  @override
  Future<DownloadAction?> decideFailure(
    String title,
    String artist,
    List<DownloadAttempt> attempts,
  ) async {
    final client = clientProvider();
    if (client == null) return null;
    final action = await client.decideFailure(title, artist, attempts);
    return switch (action) {
      AiDownloadAction.retrySame => DownloadAction.retrySame,
      AiDownloadAction.nextSource => DownloadAction.nextSource,
      AiDownloadAction.stop => DownloadAction.stop,
      null => null,
    };
  }
}
