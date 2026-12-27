import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme_catalog.dart';
import '../../shared/widgets/content_width.dart';
import '../../shared/widgets/section_header.dart';
import '../device_transfer/device_transfer_page.dart';
import '../downloads/downloads_page.dart';
import '../subtitle_workbench/subtitle_workbench_page.dart';
import 'ai_settings_page.dart';
import 'app_update_page.dart';
import 'settings_detail_page.dart';
import 'settings_theme.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.state});

  final LumioAppState state;

  @override
  Widget build(BuildContext context) => SettingsTheme(
          child: Builder(
        builder: (context) => AnimatedBuilder(
          animation: state,
          builder: (context, _) {
            final theme = Theme.of(context);
            return Scaffold(
              appBar: AppBar(title: const Text('设置')),
              body: ListTileTheme(
                data: ListTileTheme.of(context).copyWith(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                  horizontalTitleGap: 12,
                  minLeadingWidth: 24,
                  minVerticalPadding: 12,
                  titleTextStyle: theme.textTheme.titleMedium,
                  subtitleTextStyle: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant, height: 1.45),
                ),
                child: CenteredPageContent(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    children: [
                      const SectionHeader(title: '个性化与播放'),
                      Card(
                        child: Column(children: [
                          _category(
                              context,
                              SettingsCategory.appearance,
                              Icons.palette_outlined,
                              '${LumioThemeCatalog.resolve(state.settings.themeId).label} · ${_themeModeLabel(state.settings.themeMode)}'),
                          if (state.desktopLyrics.supported)
                            _category(context, SettingsCategory.desktopLyrics,
                                Icons.lyrics_outlined, '悬浮歌词、透明度、锁定与律动'),
                          _category(context, SettingsCategory.playback,
                              Icons.slideshow_rounded, '默认视图、字幕字号、颜色与位置'),
                          _category(context, SettingsCategory.audio,
                              Icons.tune_rounded, '速度、均衡器、定时器与歌词偏移'),
                          _category(context, SettingsCategory.enhancement,
                              Icons.cloud_off_rounded, '封面与歌词联网补全、离线保护'),
                        ]),
                      ),
                      const SectionHeader(title: '智能辅助'),
                      Card(
                        child: Column(children: [
                          _entry(
                              title: '智能辅助',
                              subtitle: state.settings.aiConfigured
                                  ? '已开启 · ${state.settings.aiDisplayName.isNotEmpty ? state.settings.aiDisplayName : state.settings.aiModel}'
                                  : '大模型候选排序、失败决策与关键词重解',
                              icon: Icons.auto_awesome_rounded,
                              onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                      builder: (_) =>
                                          AiSettingsPage(state: state)))),
                        ]),
                      ),
                      const SectionHeader(title: '媒体与数据'),
                      Card(
                        child: Column(children: [
                          _category(
                              context,
                              SettingsCategory.library,
                              Icons.video_library_outlined,
                              '${state.audioCount} 首音乐 · ${state.videoCount} 个视频 · 扫描与歌词管理'),
                          _category(
                              context,
                              SettingsCategory.backup,
                              Icons.backup_outlined,
                              state.portableBackupSupported
                                  ? '导出、导入、本机备份与云端备份'
                                  : '创建与恢复本机备份'),
                          _entry(
                              title: '下载管理',
                              subtitle: state.downloadTasks.isEmpty
                                  ? '还没有下载任务'
                                  : '${state.downloadTasks.length} 条任务',
                              icon: Icons.cloud_download_outlined,
                              onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                      builder: (_) =>
                                          DownloadsPage(state: state)))),
                          if (state.platformCapabilities.supportsDeviceTransfer)
                            _entry(
                                title: '设备互传',
                                subtitle: '局域网传输音乐、视频与歌词',
                                icon: Icons.devices_rounded,
                                onTap: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                        builder: (_) =>
                                            DeviceTransferPage(state: state)))),
                          if (state
                              .platformCapabilities.supportsSubtitleEditing)
                            _entry(
                                title: '字幕工作台',
                                subtitle: '给视频做字幕，或导出带字幕的视频',
                                icon: Icons.subtitles_outlined,
                                onTap: () =>
                                    openSubtitleWorkbench(context, state)),
                        ]),
                      ),
                      const SectionHeader(title: '应用'),
                      Card(
                        child: Column(children: [
                          if (state.platformCapabilities.supportsAppUpdate)
                            _entry(
                                title: '应用更新',
                                subtitle: '查看版本、检查和下载更新',
                                icon: Icons.system_update_alt,
                                onTap: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                        builder: (_) =>
                                            AppUpdatePage(state: state)))),
                          _category(context, SettingsCategory.about,
                              Icons.info_outline_rounded, '应用介绍与致谢'),
                        ]),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ));

  Widget _category(BuildContext context, SettingsCategory category,
          IconData icon, String subtitle) =>
      _entry(
        title: category.title,
        subtitle: subtitle,
        icon: icon,
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) =>
                SettingsDetailPage(state: state, category: category))),
      );

  Widget _entry(
          {required String title,
          required String subtitle,
          required IconData icon,
          required VoidCallback onTap}) =>
      ListTile(
        leading: Icon(icon),
        title: Text(title),
        subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: onTap,
      );

  String _themeModeLabel(ThemeMode mode) => switch (mode) {
        ThemeMode.system => '跟随系统',
        ThemeMode.light => '日间',
        ThemeMode.dark => '夜间',
      };
}
