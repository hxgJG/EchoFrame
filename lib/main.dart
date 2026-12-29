import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/app_state.dart';
import 'app/spectrum_palette.dart';
import 'app/theme.dart';
import 'core/models/lumio_settings.dart';
import 'features/assistant/assistant_page.dart';
import 'features/charts/charts_page.dart';
import 'features/music/lyric_calibration_dialog.dart';
import 'features/music/music_home_page.dart';
import 'features/music/music_library_page.dart';
import 'features/music/now_playing_page.dart';
import 'features/music/playlists_page.dart';
import 'features/settings/settings_page.dart';
import 'features/subtitle_workbench/subtitle_workbench_page.dart';
import 'features/video/video_page.dart';
import 'shared/widgets/mini_player.dart';
import 'shared/widgets/mobile_player_shell.dart';
import 'shared/widgets/scroll_art.dart';
import 'shared/widgets/theme_art.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(LumioApp(state: LumioAppState()));
}

class LumioApp extends StatefulWidget {
  const LumioApp({super.key, required this.state});

  final LumioAppState state;

  @override
  State<LumioApp> createState() => _LumioAppState();
}

class _LumioAppState extends State<LumioApp> {
  static const _updateLifecycle = MethodChannel('lumio/app_update_lifecycle');
  final _navigatorKey = GlobalKey<NavigatorState>();
  LumioAppState get state => widget.state;
  late final AppLifecycleListener _lifecycle;
  late (ThemeAccent, String, ThemeMode, SpectrumColorStyle) _appearance;

  (ThemeAccent, String, ThemeMode, SpectrumColorStyle) _readAppearance() => (
        state.settings.themeAccent,
        state.settings.themeId,
        state.settings.themeMode,
        state.settings.spectrumColorStyle,
      );

  void _appearanceChanged() {
    final next = _readAppearance();
    if (next != _appearance) setState(() => _appearance = next);
  }

  @override
  void initState() {
    super.initState();
    _appearance = _readAppearance();
    state.addListener(_appearanceChanged);
    _lifecycle = AppLifecycleListener(
      onHide: () => state.saveLocalPlayback(),
      onDetach: () => state.saveLocalPlayback(),
      onExitRequested: () async {
        await state.saveLocalPlayback();
        return AppExitResponse.exit;
      },
    );
    state.desktopLyrics.onOpenCalibration = _openCalibration;
    state.onExternalMediaOpened = _openExternalMedia;
    if (Platform.isMacOS) {
      _updateLifecycle.setMethodCallHandler((call) async {
        if (call.method == 'prepareForInstall') {
          await state.prepareForApplicationUpdate();
          return null;
        }
        throw MissingPluginException();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        try {
          await state.startupReady;
          if (mounted)
            await _updateLifecycle.invokeMethod<void>('launchSucceeded');
        } on Object {
          // 启动未完成或清理失败时保留旧下载包，不影响应用继续运行。
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant LumioApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != state) {
      oldWidget.state.removeListener(_appearanceChanged);
      _appearance = _readAppearance();
      state.addListener(_appearanceChanged);
      oldWidget.state.desktopLyrics.onOpenCalibration = null;
      oldWidget.state.onExternalMediaOpened = null;
      state.desktopLyrics.onOpenCalibration = _openCalibration;
      state.onExternalMediaOpened = _openExternalMedia;
    }
  }

  void _openCalibration(String mediaId) {
    final context = _navigatorKey.currentContext;
    if (context != null && state.currentItem?.id == mediaId) {
      showLyricCalibration(context, state);
    }
  }

  void _openExternalMedia() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      var alreadyOpen = false;
      _navigatorKey.currentState?.popUntil((route) {
        alreadyOpen = route.settings.name == NowPlayingPage.routeName;
        return alreadyOpen || route.isFirst;
      });
      if (alreadyOpen) return;
      _navigatorKey.currentState?.push(NowPlayingPage.route(state));
    });
  }

  @override
  void dispose() {
    state.removeListener(_appearanceChanged);
    _lifecycle.dispose();
    if (Platform.isMacOS) _updateLifecycle.setMethodCallHandler(null);
    state.desktopLyrics.onOpenCalibration = null;
    state.onExternalMediaOpened = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (accent, themeId, mode, spectrum) = _appearance;
    return MaterialApp(
      navigatorKey: _navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: LumioTheme.light(accent: accent, themeId: themeId),
      darkTheme: LumioTheme.dark(accent: accent, themeId: themeId),
      themeMode: mode,
      title: '忆光',
      builder: (context, child) {
        final scheme = Theme.of(context).colorScheme;
        final spectrumPalette = SpectrumPalette.preset(spectrum);
        state.desktopLyrics.setAppearance({
          'backgroundColor': scheme.surfaceContainerLow.toARGB32(),
          'foregroundColor': LumioTheme.audioColor(context).toARGB32(),
          'secondaryColor': scheme.onSurfaceVariant.toARGB32(),
          'borderColor': scheme.outlineVariant.toARGB32(),
          'dark': scheme.brightness == Brightness.dark,
          'spectrumAccentColor': scheme.secondary.toARGB32(),
          'spectrumColors': spectrumPalette.desktopColors,
          'spectrumStops': spectrumPalette.stops,
          'spectrumVertical': true,
        });
        return ValueListenableBuilder<bool>(
          valueListenable: state.restoreBusy,
          child: child,
          builder: (context, restoring, child) => Stack(
            fit: StackFit.expand,
            children: [
              AbsorbPointer(
                absorbing: restoring,
                child: ExcludeFocus(
                  excluding: restoring,
                  child: child!,
                ),
              ),
              if (restoring)
                const ColoredBox(
                  color: Color(0x66000000),
                  child: Center(
                    child: Card(
                      child: Padding(
                        padding: EdgeInsets.all(20),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 12),
                            Text('正在恢复备份，请稍候…'),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
      home: LumioShell(state: state),
    );
  }
}

class LumioShell extends StatelessWidget {
  const LumioShell({super.key, required this.state});

  final LumioAppState state;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: state,
        builder: (context, _) => _buildShell(context),
      );

  static const List<_LumioDestination> _destinations = <_LumioDestination>[
    _LumioDestination(
      section: AppSection.home,
      label: '首页',
      icon: Icons.home_outlined,
      selectedIcon: Icons.home_rounded,
    ),
    _LumioDestination(
      section: AppSection.music,
      label: '音乐库',
      icon: Icons.library_music_outlined,
      selectedIcon: Icons.library_music_rounded,
    ),
    _LumioDestination(
      section: AppSection.playlists,
      label: '播放列表',
      icon: Icons.queue_music_outlined,
      selectedIcon: Icons.queue_music_rounded,
    ),
    _LumioDestination(
      section: AppSection.charts,
      label: '榜单',
      icon: Icons.leaderboard_outlined,
      selectedIcon: Icons.leaderboard_rounded,
    ),
    _LumioDestination(
      section: AppSection.video,
      label: '视频',
      icon: Icons.movie_outlined,
      selectedIcon: Icons.movie_rounded,
    ),
    _LumioDestination(
      section: AppSection.settings,
      label: '设置',
      icon: Icons.tune_rounded,
      selectedIcon: Icons.tune_rounded,
    ),
  ];

  Widget _buildShell(BuildContext context) {
    final shell = CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.digit1, meta: true): () =>
            state.selectSection(AppSection.home),
        const SingleActivator(LogicalKeyboardKey.digit2, meta: true): () =>
            state.selectSection(AppSection.music),
        const SingleActivator(LogicalKeyboardKey.digit3, meta: true): () =>
            state.selectSection(AppSection.playlists),
        const SingleActivator(LogicalKeyboardKey.digit4, meta: true): () =>
            state.selectSection(AppSection.video),
        const SingleActivator(LogicalKeyboardKey.comma, meta: true): () =>
            state.selectSection(AppSection.settings),
        const SingleActivator(LogicalKeyboardKey.keyO, meta: true):
            state.addMediaSources,
        const SingleActivator(LogicalKeyboardKey.keyR, meta: true):
            state.scanMediaLibrary,
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          // CallbackShortcuts 即使回调不执行播放也会吞掉输入法选词用的空格。
          const space =
              SingleActivator(LogicalKeyboardKey.space, includeRepeats: false);
          if (!space.accepts(event, HardwareKeyboard.instance) ||
              _editingText()) {
            return KeyEventResult.ignored;
          }
          state.togglePlaying();
          return KeyEventResult.handled;
        },
        child: LayoutBuilder(
          builder: (context, constraints) {
            return constraints.maxWidth >= 1000
                ? _DesktopShell(
                    state: state,
                    destinations: _destinations,
                    onOpenNowPlaying: () => _openNowPlaying(context),
                  )
                : _CompactShell(
                    state: state,
                    destinations: _destinations,
                    onOpenNowPlaying: () => _openNowPlaying(context),
                  );
          },
        ),
      ),
    );
    if (!Platform.isMacOS) {
      return shell;
    }
    return PlatformMenuBar(
      menus: <PlatformMenuItem>[
        const PlatformMenu(
          label: 'Lumio',
          menus: <PlatformMenuItem>[
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.about,
            ),
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.servicesSubmenu,
            ),
            PlatformMenuItemGroup(
              members: <PlatformMenuItem>[
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.hide,
                ),
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.hideOtherApplications,
                ),
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.showAllApplications,
                ),
              ],
            ),
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.quit,
            ),
          ],
        ),
        PlatformMenu(
          label: '文件',
          menus: <PlatformMenuItem>[
            PlatformMenuItem(
                label: '字幕工作台…',
                onSelected: () => openSubtitleWorkbench(context, state)),
            PlatformMenuItem(
              label: '添加媒体文件夹…',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyO,
                meta: true,
              ),
              onSelected: state.addMediaSources,
            ),
            PlatformMenuItem(
              label: '重新扫描媒体库',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyR,
                meta: true,
              ),
              onSelected: state.scanMediaLibrary,
            ),
          ],
        ),
        PlatformMenu(
          label: '播放',
          menus: <PlatformMenuItem>[
            PlatformMenuItem(
              label: state.isPlaying ? '暂停' : '播放',
              onSelected: state.togglePlaying,
            ),
            PlatformMenuItem(label: '上一首', onSelected: state.previous),
            PlatformMenuItem(label: '下一首', onSelected: state.next),
          ],
        ),
        PlatformMenu(
          label: '前往',
          menus: <PlatformMenuItem>[
            PlatformMenuItem(
              label: '忆光助手…',
              shortcut:
                  const SingleActivator(LogicalKeyboardKey.keyK, meta: true),
              onSelected: () => openAssistant(context, state),
            ),
            for (final destination in _destinations)
              PlatformMenuItem(
                label: destination.label,
                onSelected: () => state.selectSection(destination.section),
              ),
          ],
        ),
        PlatformMenu(
          label: '显示',
          menus: <PlatformMenuItem>[
            PlatformMenuItem(
              label: state.desktopLyrics.enabled ? '关闭桌面歌词' : '开启桌面歌词',
              onSelected: () =>
                  state.desktopLyrics.setEnabled(!state.desktopLyrics.enabled),
            ),
            PlatformMenuItem(
              label: state.desktopLyrics.locked ? '解锁桌面歌词' : '锁定桌面歌词',
              onSelected: state.desktopLyrics.enabled
                  ? () =>
                      state.desktopLyrics.setLocked(!state.desktopLyrics.locked)
                  : null,
            ),
            PlatformMenuItem(
              label: '跟随系统外观',
              onSelected: () => state.setThemeMode(ThemeMode.system),
            ),
            PlatformMenuItem(
              label: '浅色外观',
              onSelected: () => state.setThemeMode(ThemeMode.light),
            ),
            PlatformMenuItem(
              label: '夜间模式',
              onSelected: () => state.setThemeMode(ThemeMode.dark),
            ),
            const PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.toggleFullScreen,
            ),
          ],
        ),
        const PlatformMenu(
          label: '窗口',
          menus: <PlatformMenuItem>[
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.minimizeWindow,
            ),
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.zoomWindow,
            ),
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.arrangeWindowsInFront,
            ),
          ],
        ),
        PlatformMenu(
          label: '帮助',
          menus: <PlatformMenuItem>[
            PlatformMenuItem(
              label: '关于与版本信息',
              onSelected: () => state.selectSection(AppSection.settings),
            ),
          ],
        ),
      ],
      child: shell,
    );
  }

  bool _editingText() {
    final context = FocusManager.instance.primaryFocus?.context;
    return context?.widget is EditableText ||
        context?.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  void _openNowPlaying(BuildContext context) {
    Navigator.of(context).push(NowPlayingPage.route(state));
  }
}

class _DesktopShell extends StatelessWidget {
  const _DesktopShell({
    required this.state,
    required this.destinations,
    required this.onOpenNowPlaying,
  });

  final LumioAppState state;
  final List<_LumioDestination> destinations;
  final VoidCallback onOpenNowPlaying;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Row(
        children: <Widget>[
          _MediaShelf(state: state, destinations: destinations),
          const VerticalDivider(width: 1),
          Expanded(
            child: Column(
              children: <Widget>[
                Expanded(
                  child: SafeArea(bottom: false, child: _pageFor(state)),
                ),
                MiniPlayer(state: state, onExpand: onOpenNowPlaying),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MediaShelf extends StatelessWidget {
  const _MediaShelf({required this.state, required this.destinations});

  final LumioAppState state;
  final List<_LumioDestination> destinations;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final media = LumioTheme.mediaColors(context);
    final scroll = media.custom;
    return Container(
      width: 220,
      color: scheme.surfaceContainerLowest,
      child: Stack(
        children: <Widget>[
          if (!scroll)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: Container(
                width: 3,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      LumioTheme.brandMint,
                      LumioTheme.brandJade,
                      LumioTheme.peach,
                    ],
                  ),
                ),
              ),
            ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 22, 14, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.asset(
                          'assets/branding/lumio_logo_128.png',
                          width: 38,
                          height: 38,
                          cacheWidth: 114,
                          cacheHeight: 114,
                        ),
                      ),
                      const SizedBox(width: 12),
                      const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '忆光',
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          Text('LUMIO', style: TextStyle(fontSize: 10)),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 28),
                  for (final destination in destinations)
                    _ShelfDestination(
                      destination: destination,
                      selected: state.section == destination.section,
                      onTap: () => state.selectSection(destination.section),
                    ),
                  if (scroll)
                    Expanded(
                        child: Align(
                            alignment: Alignment.bottomCenter,
                            child: AspectRatio(
                                aspectRatio: 1.7,
                                child: CustomPaint(
                                    painter: ThemeArt(media.style, scheme)))))
                  else
                    const Spacer(),
                  if (state.mediaSources.isEmpty &&
                      state.platformCapabilities.supportsFolderPicker)
                    OutlinedButton.icon(
                      onPressed: state.addMediaSources,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('添加媒体'),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    '${state.audioCount} 首音乐  ·  '
                    '${state.videoCount} 个视频',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ShelfDestination extends StatelessWidget {
  const _ShelfDestination({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final _LumioDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final media = LumioTheme.mediaColors(context);
    final scroll = media.landscape;
    final radius = BorderRadius.circular(media.style.radius);
    final solid = selected && media.custom && !scroll;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: solid
            ? scheme.primary
            : selected
                ? scheme.primaryContainer
                : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: <Widget>[
                ScrollIcon(
                  selected ? destination.selectedIcon : destination.icon,
                  color: solid
                      ? scheme.onPrimary
                      : selected
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Text(
                  destination.label,
                  style: (media.custom
                          ? Theme.of(context).textTheme.titleMedium!
                          : const TextStyle())
                      .copyWith(
                    color: solid
                        ? scheme.onPrimary
                        : selected
                            ? scheme.onPrimaryContainer
                            : scheme.onSurface,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  ),
                ),
                if (scroll && selected) ...[
                  const Spacer(),
                  Icon(Icons.diamond_outlined,
                      size: 15, color: scheme.secondary)
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactShell extends StatelessWidget {
  const _CompactShell({
    required this.state,
    required this.destinations,
    required this.onOpenNowPlaying,
  });

  final LumioAppState state;
  final List<_LumioDestination> destinations;
  final VoidCallback onOpenNowPlaying;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final navigationColor = switch (state.section) {
      AppSection.home ||
      AppSection.music ||
      AppSection.playlists ||
      AppSection.charts =>
        LumioTheme.audioColor(context),
      AppSection.video => LumioTheme.videoColor(context),
      AppSection.settings => scheme.primary,
    };
    final navigation = NavigationBarTheme(
      data: NavigationBarThemeData(
        indicatorColor: navigationColor.withValues(
          alpha: scheme.brightness == Brightness.dark ? 0.24 : 0.14,
        ),
      ),
      child: NavigationBar(
        selectedIndex: state.section.index,
        onDestinationSelected: (index) {
          state.selectSection(destinations[index].section);
        },
        destinations: destinations
            .map(
              (destination) => NavigationDestination(
                icon: ScrollIcon(destination.icon),
                selectedIcon: ScrollIcon(destination.selectedIcon),
                label: destination.label,
              ),
            )
            .toList(growable: false),
      ),
    );
    if (Platform.isAndroid ||
        Platform.isIOS ||
        Platform.operatingSystem == 'ohos') {
      return MobilePlayerShell(
        state: state,
        body: _pageFor(state),
        navigationBar: navigation,
        onOpenNowPlaying: onOpenNowPlaying,
      );
    }
    return Scaffold(
      body: SafeArea(bottom: false, child: _pageFor(state)),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MiniPlayer(state: state, onExpand: onOpenNowPlaying),
          navigation
        ],
      ),
    );
  }
}

Widget _pageFor(LumioAppState state) =>
    _ShellPages(key: _ShellPagesKey(state), state: state);

// Keep the assistant session when resizing between desktop and compact shells.
class _ShellPagesKey extends GlobalObjectKey<State<_ShellPages>> {
  const _ShellPagesKey(super.value);
}

class _ShellPages extends StatefulWidget {
  const _ShellPages({super.key, required this.state});

  final LumioAppState state;

  @override
  State<_ShellPages> createState() => _ShellPagesState();
}

class _ShellPagesState extends State<_ShellPages> {
  bool _openedAssistant = false;

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final showAssistant = state.section == AppSection.home &&
        state.settings.homeMode == HomeMode.agent;
    _openedAssistant |= showAssistant;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (!showAssistant)
          switch (state.section) {
            AppSection.home => MusicHomePage(state: state),
            AppSection.music => MusicLibraryPage(state: state),
            AppSection.playlists => PlaylistsPage(state: state),
            AppSection.charts => ChartsPage(state: state),
            AppSection.video => VideoPage(state: state),
            AppSection.settings => SettingsPage(state: state),
          },
        if (_openedAssistant)
          Visibility(
            key: const ValueKey('assistant-home'),
            visible: showAssistant,
            maintainState: true,
            child: AssistantPage(state: state, isHome: true),
          ),
      ],
    );
  }
}

class _LumioDestination {
  const _LumioDestination({
    required this.section,
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });

  final AppSection section;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
}
