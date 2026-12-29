import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_state.dart';
import '../../app/spectrum_palette.dart';
import '../../app/theme.dart';
import '../../app/theme_catalog.dart';
import '../../core/models/lumio_settings.dart';
import '../../core/models/media_item.dart';
import '../../platform/desktop_lyrics/desktop_lyrics_controller.dart';
import '../../platform/media_library/media_library_repository.dart';
import '../../shared/widgets/content_width.dart';
import '../../shared/widgets/lyrics_export_action.dart';
import '../../shared/widgets/portable_backup_action.dart';
import '../../shared/widgets/theme_art.dart';
import '../music/lyric_library_page.dart';
import '../music/sleep_timer_sheet.dart';
import 'settings_theme.dart';
import 'webdav_backup_page.dart';

const List<String> _equalizerBands = <String>['60', '230', '910', '4k', '14k'];

enum SettingsCategory {
  appearance('外观'),
  desktopLyrics('桌面歌词'),
  playback('播放页'),
  enhancement('封面与歌词'),
  audio('音频'),
  library('媒体库'),
  backup('备份与恢复'),
  about('关于');

  const SettingsCategory(this.title);
  final String title;
}

class SettingsDetailPage extends StatelessWidget {
  const SettingsDetailPage(
      {super.key, required this.state, required this.category});

  final LumioAppState state;
  final SettingsCategory category;

  @override
  Widget build(BuildContext context) => SettingsTheme(
          child: Builder(
        builder: (context) => AnimatedBuilder(
          animation: state,
          builder: (context, _) => _buildContent(context),
        ),
      ));

  Widget _buildContent(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final capabilities = state.platformCapabilities;
    final showsFolderFilters =
        !capabilities.supportsFolderPicker && !capabilities.supportsFileImport;
    return Scaffold(
      appBar: AppBar(title: Text(category.title)),
      body: CenteredPageContent(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: <Widget>[
            if (category == SettingsCategory.appearance) ...[
              _SettingsCard(
                children: <Widget>[
                  _SettingsChoiceTile(
                    leading: const Icon(Icons.style_outlined),
                    title: const Text('主题方案'),
                    subtitle: const Text('每套方案均包含日间与夜间配色'),
                    controlWidth: 220,
                    control: DropdownButton<String>(
                      isExpanded: true,
                      style: Theme.of(context).textTheme.bodyLarge,
                      value:
                          LumioThemeCatalog.resolve(state.settings.themeId).id,
                      underline: const SizedBox.shrink(),
                      items: LumioThemeCatalog.themes
                          .map(
                            (theme) => DropdownMenuItem(
                                value: theme.id,
                                child: Row(children: [
                                  CustomPaint(
                                      size: const Size(42, 24),
                                      painter: ThemeArt(
                                          theme.lightMedia.style,
                                          scheme.brightness == Brightness.dark
                                              ? theme.dark
                                              : theme.light)),
                                  const SizedBox(width: 8),
                                  Flexible(child: Text(theme.label)),
                                ])),
                          )
                          .toList(growable: false),
                      onChanged: (id) {
                        if (id != null) state.setThemeId(id);
                      },
                    ),
                  ),
                  _SettingsChoiceTile(
                    leading: const Icon(Icons.brightness_6_rounded),
                    title: const Text('明暗模式'),
                    subtitle: Text(_themeLabel(state.settings.themeMode)),
                    control: SegmentedButton<ThemeMode>(
                      segments: const <ButtonSegment<ThemeMode>>[
                        ButtonSegment(
                          value: ThemeMode.system,
                          tooltip: '跟随系统',
                          icon: Icon(Icons.phone_android_rounded),
                        ),
                        ButtonSegment(
                          value: ThemeMode.light,
                          tooltip: '日间模式',
                          icon: Icon(Icons.light_mode_rounded),
                        ),
                        ButtonSegment(
                          value: ThemeMode.dark,
                          tooltip: '夜间模式',
                          icon: Icon(Icons.dark_mode_rounded),
                        ),
                      ],
                      selected: <ThemeMode>{state.settings.themeMode},
                      onSelectionChanged: (value) =>
                          state.setThemeMode(value.first),
                    ),
                  ),
                  const SwitchListTile(
                    secondary: Icon(Icons.palette_rounded),
                    title: Text('动态取色'),
                    subtitle: Text('当前构建尚未接入 Material You，暂不可用'),
                    value: false,
                    onChanged: null,
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.graphic_eq_rounded),
                    title: const Text('歌词律动背景'),
                    subtitle: const Text('随音乐轻柔起伏，暂停或离开歌词页后停止'),
                    value: state.settings.lyricSpectrumEnabled,
                    onChanged: state.setLyricSpectrumEnabled,
                  ),
                  _spectrumColorTile(context),
                  if (!LumioTheme.mediaColors(context).custom) ...[
                    ListTile(
                      leading: const Icon(Icons.color_lens_rounded),
                      title: const Text('主题色'),
                      subtitle:
                          Text(_themeAccentLabel(state.settings.themeAccent)),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: SegmentedButton<ThemeAccent>(
                        segments: ThemeAccent.values
                            .map(
                              (accent) => ButtonSegment<ThemeAccent>(
                                value: accent,
                                icon: Icon(
                                  Icons.circle,
                                  color: scheme.brightness == Brightness.dark
                                      ? LumioTheme.darkAccentColor(accent)
                                      : LumioTheme.accentColor(accent),
                                ),
                              ),
                            )
                            .toList(growable: false),
                        selected: <ThemeAccent>{state.settings.themeAccent},
                        onSelectionChanged: (value) =>
                            state.setThemeAccent(value.first),
                      ),
                    ),
                  ],
                ],
              ),
            ],
            if (category == SettingsCategory.desktopLyrics &&
                state.desktopLyrics.supported) ...<Widget>[
              _SettingsCard(children: <Widget>[
                SwitchListTile(
                  secondary: const Icon(Icons.graphic_eq_rounded),
                  title: const Text('桌面歌词律动背景'),
                  subtitle: const Text('轻量频谱，不改变歌词窗口大小与透明度'),
                  value: state.settings.desktopSpectrumEnabled,
                  onChanged: (value) =>
                      state.setLyricSpectrumEnabled(value, desktop: true),
                ),
                _spectrumColorTile(context),
                SwitchListTile(
                  secondary: const Icon(Icons.lyrics_outlined),
                  title: const Text('显示桌面歌词'),
                  subtitle: Text(state.desktopLyrics.error ??
                      'macOS 置顶显示当前句和下一句，最小化主窗口后仍可查看。'),
                  value: state.desktopLyrics.enabled,
                  onChanged: state.desktopLyrics.setEnabled,
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.lock_outline_rounded),
                  title: const Text('锁定桌面歌词'),
                  subtitle: const Text('锁定后鼠标穿透；可从此处或“显示”菜单解锁。'),
                  value: state.desktopLyrics.locked,
                  onChanged: state.desktopLyrics.enabled
                      ? state.desktopLyrics.setLocked
                      : null,
                ),
                ListTile(
                  leading: const Icon(Icons.opacity_rounded),
                  title: Text(
                      '整体透明度 · ${(state.desktopLyrics.transparency * 100).round()}%'),
                  subtitle: const Text('背景、歌词和按钮一起变透明。范围 0%–60%；0% 保留原有显示效果。'),
                  trailing: TextButton(
                    onPressed: state.desktopLyrics.transparency !=
                            DesktopLyricsController.defaultTransparency
                        ? () => state.desktopLyrics.setTransparency(
                            DesktopLyricsController.defaultTransparency)
                        : null,
                    child: const Text('恢复默认'),
                  ),
                ),
                Slider(
                  max: DesktopLyricsController.maximumTransparency,
                  divisions: 12,
                  label: '${(state.desktopLyrics.transparency * 100).round()}%',
                  semanticFormatterCallback: (value) =>
                      '透明度 ${(value * 100).round()}%',
                  value: state.desktopLyrics.transparency,
                  onChanged: state.desktopLyrics.setTransparency,
                ),
                ListTile(
                  leading: const Icon(Icons.center_focus_strong_rounded),
                  title: const Text('重置歌词窗口位置'),
                  subtitle: const Text('恢复到主屏幕底部，并解除锁定。'),
                  enabled: state.desktopLyrics.enabled,
                  onTap: state.desktopLyrics.enabled
                      ? state.desktopLyrics.resetPosition
                      : null,
                ),
              ]),
            ],
            if (category == SettingsCategory.playback) ...[
              _SettingsCard(
                children: <Widget>[
                  _SettingsChoiceTile(
                    leading: const Icon(Icons.slideshow_rounded),
                    title: const Text('默认播放页视图'),
                    subtitle: const Text('控制打开播放页时优先显示的内容'),
                    control: SegmentedButton<PlaybackView>(
                      segments: const <ButtonSegment<PlaybackView>>[
                        ButtonSegment(
                          value: PlaybackView.artwork,
                          icon: Icon(Icons.album_rounded),
                        ),
                        ButtonSegment(
                          value: PlaybackView.lyrics,
                          icon: Icon(Icons.lyrics_rounded),
                        ),
                      ],
                      selected: <PlaybackView>{
                        state.settings.defaultPlaybackView
                      },
                      onSelectionChanged: (value) =>
                          state.setDefaultPlaybackView(value.first),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.subtitles_rounded),
                    title: const Text('字幕字号'),
                    subtitle: Text(
                      '${state.settings.subtitleFontSize.toStringAsFixed(0)} px',
                    ),
                  ),
                  Slider(
                    min: 12,
                    max: 28,
                    divisions: 8,
                    label:
                        '${state.settings.subtitleFontSize.toStringAsFixed(0)} px',
                    value: state.settings.subtitleFontSize,
                    onChanged: state.setSubtitleFontSize,
                  ),
                  _SettingsChoiceTile(
                    leading: const Icon(Icons.format_color_text_rounded),
                    title: const Text('字幕颜色'),
                    subtitle: Text(
                      _subtitleTextColorLabel(state.settings.subtitleTextColor),
                    ),
                    control: SegmentedButton<SubtitleTextColor>(
                      segments: const <ButtonSegment<SubtitleTextColor>>[
                        ButtonSegment(
                          value: SubtitleTextColor.white,
                          icon: Icon(Icons.circle_rounded),
                        ),
                        ButtonSegment(
                          value: SubtitleTextColor.yellow,
                          icon: Icon(Icons.circle_rounded),
                        ),
                        ButtonSegment(
                          value: SubtitleTextColor.cyan,
                          icon: Icon(Icons.circle_rounded),
                        ),
                      ],
                      selected: <SubtitleTextColor>{
                        state.settings.subtitleTextColor,
                      },
                      onSelectionChanged: (value) =>
                          state.setSubtitleTextColor(value.first),
                    ),
                  ),
                  _SettingsChoiceTile(
                    leading: const Icon(Icons.vertical_align_bottom_rounded),
                    title: const Text('字幕位置'),
                    subtitle: Text(
                      _subtitlePositionLabel(state.settings.subtitlePosition),
                    ),
                    control: SegmentedButton<SubtitlePosition>(
                      segments: const <ButtonSegment<SubtitlePosition>>[
                        ButtonSegment(
                          value: SubtitlePosition.low,
                          icon: Icon(Icons.vertical_align_bottom_rounded),
                        ),
                        ButtonSegment(
                          value: SubtitlePosition.middle,
                          icon: Icon(Icons.vertical_align_center_rounded),
                        ),
                        ButtonSegment(
                          value: SubtitlePosition.high,
                          icon: Icon(Icons.vertical_align_top_rounded),
                        ),
                      ],
                      selected: <SubtitlePosition>{
                        state.settings.subtitlePosition,
                      },
                      onSelectionChanged: (value) =>
                          state.setSubtitlePosition(value.first),
                    ),
                  ),
                  const ListTile(
                    leading: Icon(Icons.aspect_ratio_rounded),
                    title: Text('视频画面比例'),
                    subtitle: Text('始终保持原始比例，居中完整展示；全屏方向随视频自动适配。'),
                    trailing: Icon(Icons.fit_screen_rounded),
                  ),
                ],
              ),
            ],
            if (category == SettingsCategory.enhancement) ...[
              _SettingsCard(
                children: <Widget>[
                  SwitchListTile(
                      secondary: const Icon(Icons.album_outlined),
                      title: const Text('自动补全专辑与封面'),
                      subtitle: const Text(
                          '启动、扫描和新歌入库时查询 QQ 音乐与网易云音乐。启用大模型后，缺少歌手或版本难辨时会发送曲目信息和候选专辑辅助选择，不发送音频。'),
                      value: state.settings.autoArtwork,
                      onChanged: state.toggleAutoArtwork),
                  if (state.settings.autoArtwork && state.coverStatus != null)
                    ListTile(
                        title: Text(state.coverStatus!),
                        trailing: TextButton(
                            onPressed: state.refreshMissingArtwork,
                            child: const Text('重新检查'))),
                  SwitchListTile(
                    secondary: Icon(
                      state.settings.allowOnlineEnhancement
                          ? Icons.cloud_sync_rounded
                          : Icons.cloud_off_rounded,
                    ),
                    title: const Text('允许联网获取封面/歌词'),
                    subtitle: const Text(
                      '默认关闭；开启后仅在本地内容不足时按需查询并写入文件缓存',
                    ),
                    value: state.settings.allowOnlineEnhancement,
                    onChanged: state.toggleOnlineEnhancement,
                  ),
                  ListTile(
                    leading:
                        Icon(Icons.offline_pin_rounded, color: scheme.primary),
                    title: const Text('离线优先保护'),
                    subtitle: const Text(
                      '关闭以上两项后不再联网补全，已缓存内容仍可离线使用。',
                    ),
                  ),
                ],
              ),
            ],
            if (category == SettingsCategory.audio) ...[
              _SettingsCard(
                children: <Widget>[
                  SwitchListTile(
                    secondary: const Icon(Icons.compare_arrows_rounded),
                    title: const Text('交叉淡入淡出'),
                    subtitle: Text(capabilities.supportsCrossfade
                        ? (state.settings.crossfadeEnabled
                            ? '切歌时重叠渐变 3 秒'
                            : '默认关闭；开启后使用 3 秒')
                        : '当前平台首版暂不支持'),
                    value: capabilities.supportsCrossfade &&
                        state.settings.crossfadeEnabled,
                    onChanged: capabilities.supportsCrossfade
                        ? state.toggleCrossfade
                        : null,
                  ),
                  ListTile(
                    leading: const Icon(Icons.speed_rounded),
                    title: const Text('播放速度'),
                    subtitle:
                        Text('${state.playbackSpeed.toStringAsFixed(1)}x'),
                  ),
                  Slider(
                    min: 0.5,
                    max: 2.0,
                    divisions: 15,
                    label: '${state.playbackSpeed.toStringAsFixed(1)}x',
                    value: state.playbackSpeed,
                    onChanged: state.setPlaybackSpeed,
                  ),
                  ListTile(
                    leading: const Icon(Icons.equalizer_rounded),
                    title: const Text('均衡器预设'),
                    subtitle: Text(
                      _equalizerPresetLabel(state.settings.equalizerPreset),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: SegmentedButton<EqualizerPreset>(
                      segments: const <ButtonSegment<EqualizerPreset>>[
                        ButtonSegment(
                          value: EqualizerPreset.off,
                          icon: Icon(Icons.power_settings_new_rounded),
                        ),
                        ButtonSegment(
                          value: EqualizerPreset.bassBoost,
                          icon: Icon(Icons.graphic_eq_rounded),
                        ),
                        ButtonSegment(
                          value: EqualizerPreset.vocal,
                          icon: Icon(Icons.record_voice_over_rounded),
                        ),
                        ButtonSegment(
                          value: EqualizerPreset.rock,
                          icon: Icon(Icons.music_note_rounded),
                        ),
                        ButtonSegment(
                          value: EqualizerPreset.classical,
                          icon: Icon(Icons.piano_rounded),
                        ),
                        ButtonSegment(
                          value: EqualizerPreset.custom,
                          icon: Icon(Icons.tune_rounded),
                        ),
                      ],
                      selected: <EqualizerPreset>{
                        state.settings.equalizerPreset,
                      },
                      onSelectionChanged: capabilities.supportsEqualizer
                          ? (value) => state.setEqualizerPreset(value.first)
                          : null,
                    ),
                  ),
                  if (capabilities.supportsEqualizer &&
                      state.settings.equalizerPreset == EqualizerPreset.custom)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Column(
                        children: <Widget>[
                          for (final band in _equalizerBands.indexed)
                            Row(
                              children: <Widget>[
                                SizedBox(
                                  width: 44,
                                  child: Text(
                                    band.$2,
                                    style:
                                        Theme.of(context).textTheme.labelMedium,
                                  ),
                                ),
                                Expanded(
                                  child: Slider(
                                    min: -10,
                                    max: 10,
                                    divisions: 20,
                                    label:
                                        '${state.settings.customEqualizerGains[band.$1].toStringAsFixed(0)} dB',
                                    value: state
                                        .settings.customEqualizerGains[band.$1],
                                    onChanged: (value) => state
                                        .setCustomEqualizerGain(band.$1, value),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ListTile(
                    leading: const Icon(Icons.timer_rounded),
                    title: const Text('睡眠定时器'),
                    subtitle: Text(state.sleepTimerLabel),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => showSleepTimerSheet(context, state),
                  ),
                  ListTile(
                    leading: const Icon(Icons.repeat_on_rounded),
                    title: const Text('AB 循环'),
                    subtitle: Text(state.abLoopLabel),
                  ),
                  ListTile(
                    leading: const Icon(Icons.lyrics_rounded),
                    title: const Text('全局歌词偏移（影响所有歌曲）'),
                    subtitle:
                        Text(_lyricOffsetLabel(state.settings.lyricOffset)),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: <Widget>[
                        OutlinedButton.icon(
                          onPressed: () => state.adjustLyricOffset(
                            const Duration(milliseconds: -500),
                          ),
                          icon: const Icon(Icons.remove_rounded),
                          label: const Text('500ms'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => state.adjustLyricOffset(
                            const Duration(milliseconds: 500),
                          ),
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('500ms'),
                        ),
                        TextButton(
                          onPressed: () => state.adjustLyricOffset(
                            -state.settings.lyricOffset,
                          ),
                          child: const Text('重置'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
            if (category == SettingsCategory.library) ...[
              _SettingsCard(
                children: <Widget>[
                  if (capabilities.supportsFileImport)
                    _SettingsChoiceTile(
                      leading: const Icon(Icons.file_upload_outlined),
                      title: const Text('导入媒体文件'),
                      subtitle: const Text('从「文件」选择音频或视频，副本保存在忆光中。'),
                      expandControl: false,
                      control: FilledButton.icon(
                        onPressed: state.isUpdatingMediaSources ||
                                state.isScanningLibrary
                            ? null
                            : state.addMediaSources,
                        icon: const Icon(Icons.add_rounded),
                        label: Text(
                            state.isUpdatingMediaSources ? '导入中…' : '选择文件'),
                      ),
                    ),
                  if (capabilities.supportsFolderPicker) ...<Widget>[
                    _SettingsChoiceTile(
                      leading: const Icon(Icons.create_new_folder_rounded),
                      title: const Text('媒体来源'),
                      subtitle: Text(state.mediaSources.isEmpty
                          ? '添加音乐或视频所在的文件夹'
                          : '已授权 ${state.mediaSources.length} 个文件夹或文件'),
                      expandControl: false,
                      control: FilledButton.icon(
                        onPressed: state.isUpdatingMediaSources
                            ? null
                            : state.addMediaSources,
                        icon: state.isUpdatingMediaSources
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.add_rounded),
                        label: const Text('添加'),
                      ),
                    ),
                    for (final source in state.mediaSources)
                      ListTile(
                        contentPadding:
                            const EdgeInsets.only(left: 48, right: 12),
                        leading: Icon(
                          source.isAvailable
                              ? Icons.folder_rounded
                              : Icons.folder_off_rounded,
                          color: source.isAvailable
                              ? scheme.primary
                              : scheme.error,
                        ),
                        title: Text(source.displayName),
                        subtitle: Text(
                          source.isAvailable
                              ? source.resolvedPath
                              : '授权已失效，请移除后重新添加',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: IconButton(
                          tooltip: '移除来源（不删除文件）',
                          onPressed: state.isUpdatingMediaSources
                              ? null
                              : () => state.removeMediaSource(source),
                          icon: const Icon(Icons.remove_circle_outline_rounded),
                        ),
                      ),
                  ],
                  _SettingsChoiceTile(
                    leading: state.isScanningLibrary
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2.5),
                          )
                        : const Icon(Icons.manage_search_rounded),
                    title: Text(
                      capabilities.supportsFileImport ? '刷新已导入媒体' : '扫描/导入本机媒体',
                      maxLines: 2,
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(state.mediaScanStatusMessage,
                            maxLines: 2, overflow: TextOverflow.ellipsis),
                        if (state.hasMediaScanStatus &&
                            !state.isScanningLibrary)
                          Wrap(children: [
                            TextButton(
                                onPressed: () => showDialog<void>(
                                    context: context,
                                    builder: (context) => AlertDialog(
                                          title: const Text('媒体扫描详情'),
                                          content: ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                  maxWidth: 560,
                                                  maxHeight: 320),
                                              child: SingleChildScrollView(
                                                  child: SelectableText(state
                                                      .mediaScanStatusMessage))),
                                          actions: [
                                            TextButton(
                                                onPressed: () =>
                                                    Navigator.pop(context),
                                                child: const Text('关闭'))
                                          ],
                                        )),
                                child: const Text('查看详情')),
                            TextButton(
                                onPressed: state.dismissMediaScanStatus,
                                child: const Text('关闭提示')),
                            if (capabilities.supportsMediaPermissionSettings &&
                                (state.lastScanStatus ==
                                        MediaLibraryScanStatus
                                            .permissionDenied ||
                                    state.mediaScanStatusMessage
                                        .contains('未授权读取')))
                              TextButton(
                                onPressed: () =>
                                    _openMediaPermissionSettings(context),
                                child: const Text('打开系统权限设置'),
                              ),
                          ]),
                      ],
                    ),
                    expandControl: false,
                    control: state.isScanningLibrary
                        ? capabilities.supportsScanCancel
                            ? OutlinedButton.icon(
                                onPressed: state.cancelMediaLibraryScan,
                                icon: const Icon(Icons.stop_rounded),
                                label: const Text('取消'),
                              )
                            : const SizedBox.shrink()
                        : FilledButton.icon(
                            onPressed: capabilities.supportsFileImport &&
                                    state.isUpdatingMediaSources
                                ? null
                                : state.scanMediaLibrary,
                            icon: const Icon(Icons.refresh_rounded),
                            label: Text(
                                capabilities.supportsFileImport ? '刷新' : '开始'),
                          ),
                  ),
                  _SettingsChoiceTile(
                    leading: const Icon(Icons.restore_from_trash_rounded),
                    title: const Text('恢复已移除媒体'),
                    subtitle: Text(
                      state.hiddenMediaCount == 0
                          ? '没有被隐藏的媒体'
                          : '重新显示 ${state.hiddenMediaCount} 个媒体并扫描',
                    ),
                    expandControl: false,
                    control: TextButton(
                      onPressed: state.hiddenMediaCount == 0
                          ? null
                          : state.restoreHiddenMedia,
                      child: const Text('恢复'),
                    ),
                  ),
                  if (showsFolderFilters)
                    ListTile(
                      leading: const Icon(Icons.folder_open_rounded),
                      title: const Text('包含文件夹'),
                      subtitle: Text(
                        state.settings.includedFolders.isEmpty
                            ? '未设置，扫描全部媒体'
                            : '${state.settings.includedFolders.length} 个路径',
                      ),
                      trailing: IconButton(
                        tooltip: '添加',
                        onPressed: () => _showAddIncludedFolderDialog(context),
                        icon: const Icon(Icons.add_rounded),
                      ),
                    ),
                  if (showsFolderFilters &&
                      state.settings.includedFolders.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: state.settings.includedFolders
                            .map(
                              (folder) => InputChip(
                                label: Text(folder),
                                onDeleted: () =>
                                    state.removeIncludedFolder(folder),
                              ),
                            )
                            .toList(),
                      ),
                    ),
                  if (showsFolderFilters)
                    ListTile(
                      leading: const Icon(Icons.folder_off_rounded),
                      title: const Text('排除文件夹'),
                      subtitle: Text(
                        state.settings.excludedFolders.isEmpty
                            ? '未设置'
                            : '${state.settings.excludedFolders.length} 个路径',
                      ),
                      trailing: IconButton(
                        tooltip: '添加',
                        onPressed: () => _showAddExcludedFolderDialog(context),
                        icon: const Icon(Icons.add_rounded),
                      ),
                    ),
                  if (showsFolderFilters &&
                      state.settings.excludedFolders.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: state.settings.excludedFolders
                            .map(
                              (folder) => InputChip(
                                label: Text(folder),
                                onDeleted: () =>
                                    state.removeExcludedFolder(folder),
                              ),
                            )
                            .toList(),
                      ),
                    ),
                  ListTile(
                    leading: const Icon(Icons.filter_alt_rounded),
                    title: const Text('最短音频时长'),
                    subtitle: Text(
                      '当前默认 ${state.settings.minimumAudioDuration.inSeconds} 秒',
                    ),
                  ),
                  Slider(
                    max: 300,
                    divisions: 20,
                    label: '${state.settings.minimumAudioDuration.inSeconds} 秒',
                    value: state.settings.minimumAudioDuration.inSeconds
                        .clamp(0, 300)
                        .toDouble(),
                    onChanged: (value) => state.setMinimumAudioDuration(
                      Duration(seconds: value.round()),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.folder_zip_outlined),
                    title: Text(state.isExportingLyrics ? '正在导出歌词…' : '导出全部歌词'),
                    subtitle: Text(
                        '${state.exportableLyricsCount} 首可导出 · ZIP 内每首一个 LRC\n包含单曲校准，不包含全局偏移'),
                    trailing: state.isExportingLyrics
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.download_rounded),
                    enabled: !state.isExportingLyrics &&
                        state.exportableLyricsCount > 0,
                    onTap: () => runLyricsExport(context, state),
                  ),
                  if (state.lyricPackageSupported)
                    ListTile(
                      leading: const Icon(Icons.library_music_outlined),
                      title: const Text('歌词库与跨设备迁移'),
                      subtitle: const Text('导入/导出歌词包、选择覆盖方式；未匹配歌词保留，后续扫描自动关联'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                              builder: (_) => LyricLibraryPage(state: state))),
                    ),
                ],
              ),
            ],
            if (category == SettingsCategory.backup)
              _SettingsCard(
                children: [
                  ListTile(
                    leading: const Icon(Icons.backup_rounded),
                    title: const Text('备份状态'),
                    subtitle: Text(state.backupStatusMessage),
                  ),
                  if (state.storageReadWarning case final warning?)
                    ListTile(
                      leading: const Icon(Icons.warning_amber_rounded),
                      title: const Text('本地状态写保护'),
                      subtitle: Text(warning),
                      trailing: TextButton(
                        onPressed: state.storageRetrying
                            ? null
                            : state.retryLocalStorage,
                        child: Text(state.storageRetrying ? '读取中…' : '重试读取'),
                      ),
                    ),
                  if (state.portableBackupSupported)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                                '跨端备份包含应用数据和压缩封面，不含音视频原文件。App 内接收的媒体请另行保存，卸载前务必确认。'),
                            const SizedBox(height: 8),
                            Wrap(spacing: 10, runSpacing: 10, children: [
                              FilledButton.icon(
                                  onPressed: state.portableBackupBusy
                                      ? null
                                      : () =>
                                          exportPortableBackup(context, state),
                                  icon: const Icon(Icons.folder_zip_outlined),
                                  label: const Text('导出数据备份')),
                              OutlinedButton.icon(
                                  onPressed: state.portableBackupBusy
                                      ? null
                                      : () =>
                                          importPortableBackup(context, state),
                                  icon: const Icon(Icons.upload_file_outlined),
                                  label: const Text('选择备份导入')),
                            ]),
                            const SizedBox(height: 12),
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.cloud_sync_outlined),
                              title: const Text('云端备份（WebDAV）'),
                              subtitle: const Text('兼容坚果云 · 手动上传与跨端恢复'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: state.portableBackupBusy
                                  ? null
                                  : () => Navigator.of(context).push(
                                      MaterialPageRoute<void>(
                                          builder: (_) =>
                                              WebDavBackupPage(state: state))),
                            ),
                            const SizedBox(height: 12),
                            const Text('以下为本机临时备份，卸载后可能丢失，不能替代迁移备份。'),
                          ]),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: <Widget>[
                        FilledButton.icon(
                          onPressed: state.createBackup,
                          icon: const Icon(Icons.save_alt_rounded),
                          label: const Text('创建本机备份'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _confirmRestoreBackup(context),
                          icon: const Icon(Icons.restore_rounded),
                          label: const Text('恢复最近备份'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            if (category == SettingsCategory.about)
              const _SettingsCard(
                children: <Widget>[
                  ListTile(
                    leading: Icon(Icons.info_rounded),
                    title: Text('忆光'),
                    subtitle: Text('本地媒体核心链路 • 兼容鸿蒙构建'),
                  ),
                  ListTile(
                    leading: Icon(Icons.favorite_rounded),
                    title: Text('致谢'),
                    subtitle: Text('设计参考经典音乐播放器与主流本地播放器体验'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openMediaPermissionSettings(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await const MethodChannel('lumio/playback')
          .invokeMethod<void>('openMediaPermissions');
    } on Object catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('无法打开系统权限设置：$error')),
      );
    }
  }

  String _themeLabel(ThemeMode mode) {
    return switch (mode) {
      ThemeMode.system => '跟随系统',
      ThemeMode.light => '日间 · 浅色',
      ThemeMode.dark => '夜间 · 深色',
    };
  }

  String _themeAccentLabel(ThemeAccent accent) {
    return switch (accent) {
      ThemeAccent.blue => '薄荷绿',
      ThemeAccent.coral => '柔桃粉',
      ThemeAccent.teal => '深青绿',
      ThemeAccent.violet => '鼠尾草',
    };
  }

  String _lyricOffsetLabel(Duration offset) {
    final milliseconds = offset.inMilliseconds;
    if (milliseconds == 0) {
      return '0ms';
    }
    return '${milliseconds > 0 ? '+' : ''}${milliseconds}ms';
  }

  String _equalizerPresetLabel(EqualizerPreset preset) {
    return switch (preset) {
      EqualizerPreset.off => '关闭',
      EqualizerPreset.bassBoost => '低音增强',
      EqualizerPreset.vocal => '人声',
      EqualizerPreset.rock => '摇滚',
      EqualizerPreset.classical => '古典',
      EqualizerPreset.custom => '自定义',
    };
  }

  String _subtitleTextColorLabel(SubtitleTextColor color) {
    return switch (color) {
      SubtitleTextColor.white => '白色',
      SubtitleTextColor.yellow => '黄色',
      SubtitleTextColor.cyan => '青色',
    };
  }

  String _subtitlePositionLabel(SubtitlePosition position) {
    return switch (position) {
      SubtitlePosition.low => '靠下',
      SubtitlePosition.middle => '居中',
      SubtitlePosition.high => '靠上',
    };
  }

  Future<void> _showAddExcludedFolderDialog(BuildContext context) async {
    final controller = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('添加排除文件夹'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '/storage/emulated/0/录音',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value != null) {
      state.addExcludedFolder(value);
    }
  }

  Widget _spectrumColorTile(BuildContext context) => _SettingsChoiceTile(
        leading: const Icon(Icons.gradient_rounded),
        title: const Text('频谱配色'),
        subtitle: const Text('按固定电平阈值分层着色，歌词页与桌面歌词共用'),
        controlWidth: 220,
        control: DropdownButton<SpectrumColorStyle>(
          isExpanded: true,
          underline: const SizedBox.shrink(),
          style: Theme.of(context).textTheme.bodyLarge,
          value: state.settings.spectrumColorStyle,
          items: SpectrumColorStyle.values.map((style) {
            final palette = SpectrumPalette.preset(style);
            return DropdownMenuItem(
              value: style,
              child: Row(children: [
                Container(
                  width: 40,
                  height: 14,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(3),
                    gradient: LinearGradient(colors: palette.swatches),
                  ),
                ),
                const SizedBox(width: 10),
                Flexible(
                    child: Text(style.label, overflow: TextOverflow.ellipsis)),
              ]),
            );
          }).toList(growable: false),
          onChanged: (style) {
            if (style != null) state.setSpectrumColorStyle(style);
          },
        ),
      );

  Future<void> _showAddIncludedFolderDialog(BuildContext context) async {
    final controller = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('添加包含文件夹'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '/storage/emulated/0/音乐',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value != null) {
      state.addIncludedFolder(value);
    }
  }

  Future<void> _confirmRestoreBackup(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('恢复最近备份'),
        content: const Text('会用最近的备份覆盖当前播放列表、设置和本地媒体索引。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await state.restoreLatestBackup();
    }
  }
}

class _SettingsChoiceTile extends StatelessWidget {
  const _SettingsChoiceTile({
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.control,
    this.controlWidth,
    this.expandControl = true,
  });

  final Widget leading;
  final Widget title;
  final Widget subtitle;
  final Widget control;
  final double? controlWidth;
  final bool expandControl;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
          if (constraints.maxWidth < 600 * textScale) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(leading: leading, title: title, subtitle: subtitle),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: expandControl
                      ? control
                      : Align(alignment: Alignment.centerLeft, child: control),
                ),
              ],
            );
          }
          return ListTile(
            leading: leading,
            title: title,
            subtitle: subtitle,
            trailing: controlWidth == null
                ? control
                : SizedBox(width: controlWidth, child: control),
          );
        },
      );
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: ListTileTheme(
        data: ListTileTheme.of(context).copyWith(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          horizontalTitleGap: 12,
          minLeadingWidth: 24,
          minVerticalPadding: 12,
          titleTextStyle: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: scheme.onSurface,
              ),
          subtitleTextStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.45,
              ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}
