import '../core/models/media_item.dart';

/// 播放会话数据的所有者。采样、原生事件和界面都经兼容门面修改它，
/// 页面不直接保存另一份队列、当前项或续播记录。
class PlaybackStore {
  MediaItem? currentItem;
  String? lastAudioItemId;
  Duration lastAudioPosition = Duration.zero;
  bool needsReload = false;
  bool isPlaying = false;
  List<String> queueIds = const <String>[];
  Duration position = const Duration(minutes: 1, seconds: 12);
  DateTime? positionSampledAt;
  final Map<String, int> resumePositions = <String, int>{};
}
