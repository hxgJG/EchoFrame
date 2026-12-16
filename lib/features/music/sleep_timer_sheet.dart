import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/playback/sleep_timer.dart';

/// 打开「定时关闭」面板：时间维度与歌曲维度各有一组预设，都支持自定义。
Future<void> showSleepTimerSheet(BuildContext context, LumioAppState state) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => _SleepTimerSheet(state: state),
  );
}

class _SleepTimerSheet extends StatefulWidget {
  const _SleepTimerSheet({required this.state});

  final LumioAppState state;

  @override
  State<_SleepTimerSheet> createState() => _SleepTimerSheetState();
}

class _SleepTimerSheetState extends State<_SleepTimerSheet> {
  /// 只在时间维度生效；默认关，和需求一致。
  bool _finishCurrentSong = false;

  LumioAppState get state => widget.state;

  void _startDuration(Duration duration) {
    state.setSleepTimer(duration, finishCurrentSong: _finishCurrentSong);
    Navigator.of(context).maybePop();
  }

  void _startSongs(int count) {
    state.setSleepTimerBySongs(count);
    Navigator.of(context).maybePop();
  }

  Future<void> _customDuration() async {
    final minutes = await _askNumber(
      title: '自定义时长',
      unit: '分钟',
      initial: 45,
      minimum: 1,
      maximum: sleepTimerMaxDuration.inMinutes,
    );
    if (minutes == null) return;
    _startDuration(Duration(minutes: minutes));
  }

  Future<void> _customSongs() async {
    final count = await _askNumber(
      title: '自定义歌曲数',
      unit: '首',
      initial: 6,
      minimum: 1,
      maximum: sleepTimerMaxSongs,
    );
    if (count == null) return;
    _startSongs(count);
  }

  Future<int?> _askNumber({
    required String title,
    required String unit,
    required int initial,
    required int minimum,
    required int maximum,
  }) async {
    final controller = TextEditingController(text: '$initial');
    final result = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            suffixText: unit,
            helperText: '范围 $minimum–$maximum $unit',
          ),
          onSubmitted: (value) =>
              Navigator.of(context).pop(int.tryParse(value.trim())),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(int.tryParse(controller.text.trim())),
            child: const Text('开始'),
          ),
        ],
      ),
    );
    if (result == null) return null;
    return result.clamp(minimum, maximum);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Icon(Icons.bedtime_outlined),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('定时关闭', style: theme.textTheme.titleMedium),
                        Text(
                          state.sleepTimerLabel,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (state.sleepTimerActive)
                    TextButton(
                      onPressed: () {
                        state.cancelSleepTimer();
                        Navigator.of(context).maybePop();
                      },
                      child: const Text('取消定时'),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Text('按时间', style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final preset in sleepTimerDurationPresets)
                    ActionChip(
                      label: Text(_durationLabel(preset)),
                      onPressed: () => _startDuration(preset),
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.edit_calendar_outlined, size: 16),
                    label: const Text('自定义'),
                    onPressed: _customDuration,
                  ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _finishCurrentSong,
                onChanged: (value) =>
                    setState(() => _finishCurrentSong = value),
                title: const Text('听完整首再停'),
                subtitle: const Text('默认关闭；打开后到点不会切在半途'),
              ),
              const Divider(height: 24),
              Text('按歌曲', style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final preset in sleepTimerSongPresets)
                    ActionChip(
                      label: Text('听完 $preset 首'),
                      onPressed: () => _startSongs(preset),
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text('自定义'),
                    onPressed: _customSongs,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '当前这首算第一首。定时只在本次运行有效，退出应用后自动取消。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _durationLabel(Duration duration) {
    if (duration.inHours >= 1 && duration.inMinutes % 60 == 0) {
      return '${duration.inHours} 小时';
    }
    return '${duration.inMinutes} 分钟';
  }
}
