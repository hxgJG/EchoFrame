import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../core/models/media_item.dart';
import 'media_tile.dart';
import 'playback_mode_button.dart';
import 'scroll_art.dart';

class MiniPlayer extends StatelessWidget {
  const MiniPlayer(
      {super.key, required this.state, required this.onExpand, this.onClose});

  final LumioAppState state;
  final VoidCallback onExpand;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final item = state.currentItem;
    if (item == null ||
        (state.section == AppSection.home && item.kind == MediaKind.video)) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final mediaColor = LumioTheme.mediaColor(item.kind, context);
    final textTheme = Theme.of(context).textTheme;
    final fraction = item.duration.inMilliseconds == 0
        ? 0.0
        : state.position.inMilliseconds / item.duration.inMilliseconds;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Material(
        color: scheme.surface,
        elevation: 4,
        shadowColor: Colors.black.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onExpand,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              LinearProgressIndicator(
                minHeight: 3,
                value: fraction.clamp(0, 1),
                color: mediaColor,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                child: LayoutBuilder(builder: (context, constraints) {
                  final compact = constraints.maxWidth < 480;
                  final details = Row(children: <Widget>[
                    MediaArtwork(item: item, size: 44),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          Text(
                            item.kind == MediaKind.video
                                ? item.subtitleWithResume(
                                    state.resumePositionFor(item))
                                : '${item.artist} • ${item.album}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (onClose != null)
                      IconButton(
                        tooltip: '关闭播放条（保留播放记录）',
                        onPressed: onClose,
                        icon: const Icon(Icons.close_rounded),
                      ),
                  ]);
                  final controls = Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      PlaybackModeButton(state: state, color: mediaColor),
                      IconButton(
                        tooltip: '上一首',
                        onPressed: state.previous,
                        icon: const ScrollIcon(Icons.skip_previous_rounded),
                      ),
                      IconButton(
                        tooltip: state.isPlaying ? '暂停' : '播放',
                        onPressed: state.togglePlaying,
                        icon: ScrollIcon(
                          state.isPlaying
                              ? Icons.pause_circle_filled_rounded
                              : Icons.play_circle_fill_rounded,
                          color: mediaColor,
                          size: 34,
                        ),
                      ),
                      IconButton(
                        tooltip: '下一首',
                        onPressed: state.next,
                        icon: const ScrollIcon(Icons.skip_next_rounded),
                      ),
                    ],
                  );
                  if (compact) {
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [details, controls],
                    );
                  }
                  return Row(children: [
                    Expanded(child: details),
                    const SizedBox(width: 12),
                    controls,
                  ]);
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
