import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../media_library/artwork_loader.dart';
import '../media_library/cover_color.dart';

class DesktopLyricsController extends ChangeNotifier {
  static const double maximumTransparency = 0.6;
  static const double defaultTransparency = 0;
  final MethodChannel _channel = const MethodChannel('lumio/desktop_lyrics');
  bool get supported => Platform.isMacOS;
  bool enabled = false;
  bool locked = false;
  double transparency = defaultTransparency;
  ValueChanged<String>? onOpenCalibration;
  String? error;
  bool _disposed = false;
  bool _sending = false;
  Map<String, Object> _latest = const {};
  Map<String, Object> _appearance = const {};
  Map<String, Object>? _sent;
  Future<void>? _ready;
  String? _coverKey;
  Uint8List? _coverBytes;
  int _coverRevision = 0;
  Color? _cover;
  int? _highlight;

  void initialize({
    required VoidCallback onPrevious,
    required VoidCallback onTogglePlaying,
    required VoidCallback onNext,
  }) {
    if (!supported || _ready != null) return;
    _channel.setMethodCallHandler((call) async {
      if (_disposed) return;
      if (call.method == 'openLyricCalibration' &&
          enabled &&
          !locked &&
          call.arguments is String &&
          call.arguments == _latest['mediaId'] &&
          _latest['canCalibrate'] == true) {
        onOpenCalibration?.call(call.arguments as String);
      }
      if (call.method == 'playbackAction' && enabled && !locked) {
        switch (call.arguments) {
          case 'previous':
            onPrevious();
          case 'togglePlaying':
            onTogglePlaying();
          case 'next':
            onNext();
        }
      }
      if (call.method == 'settingsChanged' && !_disposed) {
        _applySettings(Map<Object?, Object?>.from(call.arguments as Map));
      }
    });
    _ready = _configure('getSettings');
  }

  Future<void> setEnabled(bool value) async {
    await _ready;
    await _configure('configure', {'enabled': value});
  }

  Future<void> setLocked(bool value) async {
    await _ready;
    await _configure('configure', {'locked': value});
  }

  Future<void> resetPosition() => _configure('resetPosition');

  Future<void> setTransparency(double value) async {
    if (!value.isFinite) return;
    await _ready;
    await _configure('configure', {
      'transparency': value.clamp(0.0, maximumTransparency).toDouble(),
    });
  }

  Future<void> _configure(String method, [Map<String, Object>? args]) async {
    if (!supported || _disposed) return;
    try {
      final settings =
          await _channel.invokeMapMethod<Object?, Object?>(method, args);
      if (!_disposed && settings != null) {
        error = null;
        _applySettings(settings);
      }
    } catch (_) {
      if (!_disposed) {
        error = '桌面歌词暂不可用，请重启应用后重试。';
        notifyListeners();
      }
    }
  }

  void _applySettings(Map<Object?, Object?> settings) {
    enabled = settings['enabled'] == true;
    locked = settings['locked'] == true;
    final value = settings['transparency'];
    transparency = value is num && value.isFinite
        ? value.toDouble().clamp(0.0, maximumTransparency).toDouble()
        : defaultTransparency;
    _sent = null;
    notifyListeners();
    unawaited(_flush());
  }

  void publish(Map<String, Object> snapshot, {String? artworkKey}) {
    if (_coverKey != artworkKey) {
      _coverKey = artworkKey;
      _coverBytes = null;
      _coverRevision++;
      _cover = null;
      _highlight = null;
      if (artworkKey != null) unawaited(_loadCover(artworkKey));
    }
    _latest = {...snapshot, ..._appearance};
    if (supported && enabled && error == null) unawaited(_flush());
  }

  Future<void> _loadCover(String key) async {
    try {
      final revision = _coverRevision;
      final bytes = await artworkForDisplay(key, 56);
      if (_disposed || revision != _coverRevision || bytes == null) return;
      _coverBytes = bytes;
      _coverRevision++;
      if (enabled && error == null) unawaited(_flush());
      final color = await coverColor(bytes);
      if (_disposed || !identical(bytes, _coverBytes) || color == null) return;
      _cover = color;
      _updateHighlight();
      if (enabled && error == null) unawaited(_flush());
    } on Exception {
      // 封面不可读时沿用主题色。
    }
  }

  void _updateHighlight() {
    final cover = _cover, background = _appearance['backgroundColor'];
    _highlight = cover != null && background is int
        ? readableLyricColor(cover, Color(background)).toARGB32()
        : null;
  }

  void setAppearance(Map<String, Object> appearance) {
    if (!supported || mapEquals(_appearance, appearance)) return;
    _appearance = appearance;
    _updateHighlight();
    if (_latest.isEmpty) return;
    _latest = {..._latest, ...appearance};
    if (enabled && error == null) unawaited(_flush());
  }

  Future<void> _flush() async {
    if (_sending || _disposed || !enabled || _latest.isEmpty) return;
    _sending = true;
    try {
      // 合并变化后的歌词和量化进度快照，不逐动画帧刷新原生窗口。
      while (!_disposed && enabled) {
        final snapshot = {
          ..._latest,
          'coverRevision': _coverRevision,
          if (_highlight != null) 'songTitleColor': _highlight!,
          if (_highlight != null && _latest['activeLine'] == true)
            'lyricColor': _highlight!
        };
        if (mapEquals(_sent, snapshot)) break;
        await _channel.invokeMethod<void>('update', {
          ...snapshot,
          if (_sent?['coverRevision'] != _coverRevision && _coverBytes != null)
            'coverBytes': _coverBytes!,
        });
        _sent = snapshot;
      }
    } catch (_) {
      if (!_disposed) {
        error = '桌面歌词同步失败，请关闭后重新开启。';
        notifyListeners();
      }
    } finally {
      _sending = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (supported) _channel.setMethodCallHandler(null);
    super.dispose();
  }
}
