/// 定时关闭的两种维度。
enum SleepTimerMode { duration, songs }

/// 时间维度的预设与上限。默认 15 分钟，最长一天。
const sleepTimerDurationPresets = <Duration>[
  Duration(minutes: 15),
  Duration(minutes: 30),
  Duration(hours: 1),
];
const sleepTimerMaxDuration = Duration(hours: 24);

/// 歌曲维度的预设与上限。
const sleepTimerSongPresets = <int>[3, 5, 10];
const sleepTimerMaxSongs = 100;

/// 把剩余时长写成「12:34」。
String sleepTimerClock(Duration remaining) {
  final total = remaining.inSeconds.clamp(0, 86400);
  final minutes = total ~/ 60;
  final seconds = total % 60;
  return '${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}';
}
