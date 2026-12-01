import 'package:flutter/material.dart';

import 'media_item.dart';

enum EqualizerPreset { off, bassBoost, vocal, rock, classical, custom }

enum SubtitleTextColor { white, yellow, cyan }

enum SubtitlePosition { low, middle, high }

enum VideoScaleMode { fit, stretch, crop }

enum MusicViewMode { list, grid }

enum HomeMode { classic, agent }

// 保留已持久化的枚举名；显示名称与色值按当前品牌色板映射。
enum ThemeAccent { blue, coral, teal, violet }

enum SpectrumColorStyle { level, classic, rainbow, ocean, neon, fire, aurora }

class LumioSettings {
  const LumioSettings({
    this.homeMode = HomeMode.classic,
    this.themeMode = ThemeMode.light,
    this.themeId = 'mint',
    this.allowOnlineEnhancement = false,
    this.defaultPlaybackView = PlaybackView.artwork,
    this.dynamicColor = false,
    this.minimumAudioDuration = const Duration(seconds: 45),
    this.includedFolders = const <String>[],
    this.excludedFolders = const <String>[],
    this.crossfadeSeconds = 0,
    this.lyricOffset = Duration.zero,
    this.equalizerPreset = EqualizerPreset.off,
    this.customEqualizerGains = const <double>[0, 0, 0, 0, 0],
    this.subtitleFontSize = 16,
    this.subtitleTextColor = SubtitleTextColor.white,
    this.subtitlePosition = SubtitlePosition.low,
    this.videoScaleMode = VideoScaleMode.fit,
    this.musicViewMode = MusicViewMode.list,
    this.themeAccent = ThemeAccent.blue,
    this.lyricSpectrumEnabled = true,
    this.desktopSpectrumEnabled = true,
    this.spectrumColorStyle = SpectrumColorStyle.level,
  });

  factory LumioSettings.fromJson(Map<String, Object?> json) {
    return LumioSettings(
      homeMode: json['homeMode'] == HomeMode.agent.name
          ? HomeMode.agent
          : HomeMode.classic,
      themeMode: _themeModeFromName(json['themeMode']?.toString()),
      themeId: json['themeId'] is String ? json['themeId'] as String : 'mint',
      allowOnlineEnhancement: json['allowOnlineEnhancement'] == true,
      defaultPlaybackView: _playbackViewFromName(
        json['defaultPlaybackView']?.toString(),
      ),
      dynamicColor: json['dynamicColor'] == true,
      minimumAudioDuration: Duration(
        milliseconds: _asInt(json['minimumAudioDurationMs'], 45000),
      ),
      includedFolders: _asStringList(json['includedFolders']),
      excludedFolders: _asStringList(json['excludedFolders']),
      crossfadeSeconds: _asInt(json['crossfadeSeconds']),
      lyricOffset: Duration(milliseconds: _asInt(json['lyricOffsetMs'])),
      equalizerPreset: _equalizerPresetFromName(
        json['equalizerPreset']?.toString(),
      ),
      customEqualizerGains: _asDoubleList(
        json['customEqualizerGains'],
        fallbackLength: 5,
      ),
      subtitleFontSize: _asDouble(json['subtitleFontSize'], 16).clamp(12, 28),
      subtitleTextColor: _subtitleTextColorFromName(
        json['subtitleTextColor']?.toString(),
      ),
      subtitlePosition: _subtitlePositionFromName(
        json['subtitlePosition']?.toString(),
      ),
      videoScaleMode: _videoScaleModeFromName(
        json['videoScaleMode']?.toString(),
      ),
      musicViewMode: _musicViewModeFromName(
        json['musicViewMode']?.toString(),
      ),
      themeAccent: _themeAccentFromName(json['themeAccent']?.toString()),
      lyricSpectrumEnabled: json['lyricSpectrumEnabled'] != false,
      desktopSpectrumEnabled: json['desktopSpectrumEnabled'] != false,
      spectrumColorStyle: SpectrumColorStyle.values.firstWhere(
        (style) => style.name == json['spectrumColorStyle'],
        orElse: () => SpectrumColorStyle.level,
      ),
    );
  }

  final HomeMode homeMode;
  final ThemeMode themeMode;
  final String themeId;
  final bool allowOnlineEnhancement;
  final PlaybackView defaultPlaybackView;
  final bool dynamicColor;
  final Duration minimumAudioDuration;
  final List<String> includedFolders;
  final List<String> excludedFolders;
  final int crossfadeSeconds;
  final Duration lyricOffset;
  final EqualizerPreset equalizerPreset;
  final List<double> customEqualizerGains;
  final double subtitleFontSize;
  final SubtitleTextColor subtitleTextColor;
  final SubtitlePosition subtitlePosition;
  final VideoScaleMode videoScaleMode;
  final MusicViewMode musicViewMode;
  final ThemeAccent themeAccent;
  final bool lyricSpectrumEnabled;
  final bool desktopSpectrumEnabled;
  final SpectrumColorStyle spectrumColorStyle;

  bool get crossfadeEnabled => crossfadeSeconds > 0;

  LumioSettings withCrossfadeEnabled(bool enabled) {
    return copyWith(
      crossfadeSeconds: enabled
          ? crossfadeSeconds > 0
              ? crossfadeSeconds
              : 3
          : 0,
    );
  }

  LumioSettings copyWith({
    HomeMode? homeMode,
    ThemeMode? themeMode,
    String? themeId,
    bool? allowOnlineEnhancement,
    PlaybackView? defaultPlaybackView,
    bool? dynamicColor,
    Duration? minimumAudioDuration,
    List<String>? includedFolders,
    List<String>? excludedFolders,
    int? crossfadeSeconds,
    Duration? lyricOffset,
    EqualizerPreset? equalizerPreset,
    List<double>? customEqualizerGains,
    double? subtitleFontSize,
    SubtitleTextColor? subtitleTextColor,
    SubtitlePosition? subtitlePosition,
    VideoScaleMode? videoScaleMode,
    MusicViewMode? musicViewMode,
    ThemeAccent? themeAccent,
    bool? lyricSpectrumEnabled,
    bool? desktopSpectrumEnabled,
    SpectrumColorStyle? spectrumColorStyle,
  }) {
    return LumioSettings(
      homeMode: homeMode ?? this.homeMode,
      themeMode: themeMode ?? this.themeMode,
      themeId: themeId ?? this.themeId,
      allowOnlineEnhancement:
          allowOnlineEnhancement ?? this.allowOnlineEnhancement,
      defaultPlaybackView: defaultPlaybackView ?? this.defaultPlaybackView,
      dynamicColor: dynamicColor ?? this.dynamicColor,
      minimumAudioDuration: minimumAudioDuration ?? this.minimumAudioDuration,
      includedFolders: includedFolders ?? this.includedFolders,
      excludedFolders: excludedFolders ?? this.excludedFolders,
      crossfadeSeconds: crossfadeSeconds ?? this.crossfadeSeconds,
      lyricOffset: lyricOffset ?? this.lyricOffset,
      equalizerPreset: equalizerPreset ?? this.equalizerPreset,
      customEqualizerGains: customEqualizerGains ?? this.customEqualizerGains,
      subtitleFontSize: subtitleFontSize ?? this.subtitleFontSize,
      subtitleTextColor: subtitleTextColor ?? this.subtitleTextColor,
      subtitlePosition: subtitlePosition ?? this.subtitlePosition,
      videoScaleMode: videoScaleMode ?? this.videoScaleMode,
      musicViewMode: musicViewMode ?? this.musicViewMode,
      themeAccent: themeAccent ?? this.themeAccent,
      lyricSpectrumEnabled: lyricSpectrumEnabled ?? this.lyricSpectrumEnabled,
      desktopSpectrumEnabled:
          desktopSpectrumEnabled ?? this.desktopSpectrumEnabled,
      spectrumColorStyle: spectrumColorStyle ?? this.spectrumColorStyle,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'homeMode': homeMode.name,
      'themeMode': themeMode.name,
      'themeId': themeId,
      'allowOnlineEnhancement': allowOnlineEnhancement,
      'defaultPlaybackView': defaultPlaybackView.name,
      'dynamicColor': dynamicColor,
      'minimumAudioDurationMs': minimumAudioDuration.inMilliseconds,
      'includedFolders': includedFolders,
      'excludedFolders': excludedFolders,
      'crossfadeSeconds': crossfadeSeconds,
      'lyricOffsetMs': lyricOffset.inMilliseconds,
      'equalizerPreset': equalizerPreset.name,
      'customEqualizerGains': customEqualizerGains,
      'subtitleFontSize': subtitleFontSize,
      'subtitleTextColor': subtitleTextColor.name,
      'subtitlePosition': subtitlePosition.name,
      'videoScaleMode': videoScaleMode.name,
      'musicViewMode': musicViewMode.name,
      'themeAccent': themeAccent.name,
      'lyricSpectrumEnabled': lyricSpectrumEnabled,
      'desktopSpectrumEnabled': desktopSpectrumEnabled,
      'spectrumColorStyle': spectrumColorStyle.name,
    };
  }
}

ThemeMode _themeModeFromName(String? name) {
  return ThemeMode.values.firstWhere(
    (value) => value.name == name,
    orElse: () => ThemeMode.light,
  );
}

PlaybackView _playbackViewFromName(String? name) {
  return PlaybackView.values.firstWhere(
    (value) => value.name == name && value != PlaybackView.video,
    orElse: () => PlaybackView.artwork,
  );
}

EqualizerPreset _equalizerPresetFromName(String? name) {
  return EqualizerPreset.values.firstWhere(
    (value) => value.name == name,
    orElse: () => EqualizerPreset.off,
  );
}

SubtitleTextColor _subtitleTextColorFromName(String? name) {
  return SubtitleTextColor.values.firstWhere(
    (value) => value.name == name,
    orElse: () => SubtitleTextColor.white,
  );
}

SubtitlePosition _subtitlePositionFromName(String? name) {
  return SubtitlePosition.values.firstWhere(
    (value) => value.name == name,
    orElse: () => SubtitlePosition.low,
  );
}

VideoScaleMode _videoScaleModeFromName(String? name) {
  return VideoScaleMode.values.firstWhere(
    (value) => value.name == name,
    orElse: () => VideoScaleMode.fit,
  );
}

MusicViewMode _musicViewModeFromName(String? name) {
  return MusicViewMode.values.firstWhere(
    (value) => value.name == name,
    orElse: () => MusicViewMode.list,
  );
}

ThemeAccent _themeAccentFromName(String? name) {
  return ThemeAccent.values.firstWhere(
    (value) => value.name == name,
    orElse: () => ThemeAccent.blue,
  );
}

int _asInt(Object? value, [int fallback = 0]) {
  if (value is int) {
    return value;
  }
  if (value is double) {
    return value.round();
  }
  return int.tryParse(value?.toString() ?? '') ?? fallback;
}

double _asDouble(Object? value, [double fallback = 0]) {
  if (value is double) {
    return value;
  }
  if (value is int) {
    return value.toDouble();
  }
  return double.tryParse(value?.toString() ?? '') ?? fallback;
}

List<String> _asStringList(Object? value) {
  if (value is! List<Object?>) {
    return const <String>[];
  }
  return value.map((item) => item.toString()).toList(growable: false);
}

List<double> _asDoubleList(Object? value, {required int fallbackLength}) {
  if (value is! List<Object?>) {
    return List<double>.filled(fallbackLength, 0);
  }
  final values = value
      .map((item) => _asDouble(item).clamp(-10, 10).toDouble())
      .toList(growable: false);
  if (values.length >= fallbackLength) {
    return values.take(fallbackLength).toList(growable: false);
  }
  return <double>[
    ...values,
    ...List<double>.filled(fallbackLength - values.length, 0),
  ];
}
