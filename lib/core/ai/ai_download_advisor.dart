import 'package:music_downloader/music_downloader.dart';

import 'ai_client.dart';

/// 把应用内的大模型配置接到下载编排的决策钩子上。
class AiDownloadAdvisor implements DownloadAdvisor {
  const AiDownloadAdvisor(this.client);

  final AiClient client;

  @override
  Future<int?> chooseCandidate(
    String title,
    String artist,
    List<DownloadCandidate> candidates,
  ) =>
      client.chooseCandidate(title, artist, candidates);

  @override
  Future<DownloadAction?> decideFailure(
    String title,
    String artist,
    List<DownloadAttempt> attempts,
  ) async {
    final action = await client.decideFailure(title, artist, attempts);
    return switch (action) {
      AiDownloadAction.retrySame => DownloadAction.retrySame,
      AiDownloadAction.nextSource => DownloadAction.nextSource,
      AiDownloadAction.stop => DownloadAction.stop,
      null => null,
    };
  }
}
