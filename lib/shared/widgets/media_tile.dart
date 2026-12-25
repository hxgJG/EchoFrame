import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../core/models/media_item.dart';
import '../../platform/media_library/artwork_loader.dart';
import 'theme_art.dart';

class MediaArtwork extends StatelessWidget {
  const MediaArtwork({
    super.key,
    required this.item,
    this.size = 56,
    this.icon,
  });

  final MediaItem item;
  final double size;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mediaColor = LumioTheme.mediaColor(item.kind, context);
    final placeholder = _ArtworkPlaceholder(
      item: item,
      icon: icon,
      scheme: scheme,
      size: size,
    );
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: mediaColor,
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: FutureBuilder<Uint8List?>(
        future: artworkForDisplay(
            artworkCacheKeyFor(
              kind: item.kind.name,
              mediaId: item.id,
              artworkPath: item.artworkPath,
            ),
            size),
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          if (bytes == null || bytes.isEmpty) {
            return placeholder;
          }
          return Image.memory(
            bytes,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => placeholder,
          );
        },
      ),
    );
  }
}

class _ArtworkPlaceholder extends StatelessWidget {
  const _ArtworkPlaceholder({
    required this.item,
    required this.icon,
    required this.scheme,
    required this.size,
  });

  final MediaItem item;
  final IconData? icon;
  final ColorScheme scheme;
  final double size;

  @override
  Widget build(BuildContext context) {
    final isVideo = item.kind == MediaKind.video;
    final media = LumioTheme.mediaColors(context);
    final mediaColor = LumioTheme.mediaColor(item.kind, context);
    final background = scheme.brightness == Brightness.dark
        ? Color.alphaBlend(
            mediaColor.withValues(alpha: 0.16), scheme.surfaceContainerLow)
        : LumioTheme.mediaContainerColor(item.kind, context);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[
                background,
                Color.alphaBlend(
                  mediaColor.withValues(alpha: 0.12),
                  background,
                ),
              ],
            ),
          ),
        ),
        if (media.custom && !media.landscape)
          Padding(
              padding: EdgeInsets.all(size * .04),
              child: CustomPaint(painter: ThemeArt(media.style, scheme)))
        else if (media.landscape)
          Align(
              alignment: Alignment.bottomCenter,
              child: CustomPaint(
                  size: Size(size, size * .48),
                  painter: ThemeArt(media.style, scheme)))
        else
          Positioned(
            right: -size * 0.18,
            bottom: -size * 0.18,
            child: Icon(
              isVideo ? Icons.movie_rounded : Icons.graphic_eq_rounded,
              color: mediaColor.withValues(alpha: 0.16),
              size: size * 0.88,
            ),
          ),
        if (!media.custom || media.landscape)
          Center(
            child: Icon(
              icon ??
                  (isVideo ? Icons.play_arrow_rounded : Icons.album_rounded),
              color: mediaColor,
              size: size * 0.42,
            ),
          )
        else if (icon != null || isVideo)
          Align(
              alignment: Alignment.bottomRight,
              child: Icon(icon ?? Icons.movie_outlined,
                  color: mediaColor, size: size * .23)),
      ],
    );
  }
}

class MediaTile extends StatelessWidget {
  const MediaTile({
    super.key,
    required this.item,
    required this.onTap,
    this.trailing,
    this.showMeta = true,
    this.badge,
    this.resumePosition,
  });

  final MediaItem item;
  final VoidCallback onTap;
  final Widget? trailing;
  final bool showMeta;
  final Duration? resumePosition;

  /// 标题后的小角标，例如「MV」。
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      leading: MediaArtwork(item: item),
      title: badge == null
          ? Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.titleMedium,
            )
          : Row(
              children: <Widget>[
                Flexible(
                  child: Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleMedium,
                  ),
                ),
                const SizedBox(width: 8),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    child: Text(
                      badge!,
                      style: textTheme.labelSmall?.copyWith(
                        color: scheme.onSecondaryContainer,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
      subtitle: Text(
        showMeta
            ? item.subtitleWithResume(resumePosition ?? item.lastPosition)
            : formatDuration(item.duration),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
      trailing: trailing ??
          IconButton(
            tooltip: '更多',
            icon: const Icon(Icons.more_vert_rounded),
            onPressed: () {},
          ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      onTap: onTap,
    );
  }
}
