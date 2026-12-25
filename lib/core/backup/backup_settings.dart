import '../models/lumio_settings.dart';

// This list is intentionally independent of the local session serialization.
const _preferences = <String>{
  'homeMode',
  'themeMode',
  'themeId',
  'allowOnlineEnhancement',
  'autoArtwork',
  'defaultPlaybackView',
  'dynamicColor',
  'minimumAudioDurationMs',
  'includedFolders',
  'excludedFolders',
  'crossfadeSeconds',
  'lyricOffsetMs',
  'equalizerPreset',
  'customEqualizerGains',
  'subtitleFontSize',
  'subtitleTextColor',
  'subtitlePosition',
  'videoScaleMode',
  'musicViewMode',
  'themeAccent',
  'lyricSpectrumEnabled',
  'desktopSpectrumEnabled',
  'spectrumColorStyle',
};

Map<String, Object?> backupSettings(Object? raw) => {
      if (raw is Map)
        for (final key in _preferences)
          if (raw.containsKey(key)) key: raw[key],
    };

Map<String, Object?> restoredBackupSettings(Object? raw, LumioSettings local) =>
    LumioSettings.fromJson({
      ...local.toJson(),
      ...backupSettings(raw),
    }).toJson();
