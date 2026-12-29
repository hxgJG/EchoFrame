import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../../core/models/media_item.dart';
import 'media3_queue_payload.dart';
import 'playback_repository.dart';
import 'share_payload.dart';

class PlatformPlaybackRepository implements PlaybackRepository {
  PlatformPlaybackRepository({
    MethodChannel channel = const MethodChannel('lumio/playback'),
  }) : _channel = channel {
    if (_isSupportedPlatform) {
      _channel.setMethodCallHandler(_handleMethodCall);
    }
  }

  final MethodChannel _channel;
  final StreamController<PlaybackEvent> _events =
      StreamController<PlaybackEvent>.broadcast();
  int? _videoTextureId;

  static bool get _isSupportedPlatform =>
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.isMacOS ||
      Platform.operatingSystem == 'ohos';

  @override
  Stream<PlaybackEvent> get events => _events.stream;

  @override
  int? get videoTextureId => _videoTextureId;

  @override
  Future<void> play(
    MediaItem item,
    Duration position, {
    List<MediaItem> queue = const <MediaItem>[],
    bool prioritizeQueue = false,
  }) async {
    if (!_isSupportedPlatform) {
      return;
    }
    final result = await _channel.invokeMapMethod<String, Object?>(
      'play',
      Platform.isAndroid
          ? <String, Object?>{
              ...media3QueuePayload(
                current: item,
                queue: queue,
                position: position,
                prioritizeQueue: prioritizeQueue,
              ),
              'prioritizeQueue': prioritizeQueue,
            }
          : <String, Object?>{
              'mediaId': item.id,
              'kind': item.kind.name,
              'title': item.title,
              'artist': item.artist,
              'album': item.album,
              'path': item.path,
              'durationMs': item.duration.inMilliseconds,
              'positionMs': position.inMilliseconds,
            },
    );
    _setVideoTextureId(_asInt(result?['textureId']));
  }

  @override
  Future<void> updateQueue(
    MediaItem current,
    List<MediaItem> queue, {
    required bool prioritizeQueue,
  }) async {
    if (!Platform.isAndroid) {
      return;
    }
    await _channel.invokeMethod<void>('updateQueue', <String, Object?>{
      ...media3QueuePayload(
        current: current,
        queue: queue,
        position: Duration.zero,
        prioritizeQueue: prioritizeQueue,
      ),
      'prioritizeQueue': prioritizeQueue,
    });
  }

  @override
  Future<void> pause() => _invokeWithoutResult('pause');

  @override
  Future<void> resume() => _invokeWithoutResult('resume');

  @override
  Future<void> seek(Duration position) {
    if (!_isSupportedPlatform) {
      return Future<void>.value();
    }
    return _channel.invokeMethod<void>('seek', <String, Object?>{
      'positionMs': position.inMilliseconds,
    });
  }

  @override
  Future<void> setSpeed(double speed) {
    if (!_isSupportedPlatform) {
      return Future<void>.value();
    }
    return _channel.invokeMethod<void>('setSpeed', <String, Object?>{
      'speed': speed,
    });
  }

  @override
  Future<void> setEqualizerPreset(
    String presetName, {
    List<double> customGains = const <double>[],
  }) {
    if (!_isSupportedPlatform) {
      return Future<void>.value();
    }
    return _channel.invokeMethod<void>('setEqualizerPreset', <String, Object?>{
      'preset': presetName,
      'customGains': customGains,
    });
  }

  @override
  Future<void> setVolumeScale(double scale) {
    if (!_isSupportedPlatform) {
      return Future<void>.value();
    }
    return _channel.invokeMethod<void>('setVolumeScale', <String, Object?>{
      'scale': scale,
    });
  }

  @override
  Future<void> setCrossfadeDuration(Duration duration) {
    if (!_isSupportedPlatform) {
      return Future<void>.value();
    }
    return _channel
        .invokeMethod<void>('setCrossfadeDuration', <String, Object?>{
      'durationMs': duration.inMilliseconds,
    });
  }

  @override
  Future<void> setShuffleEnabled(bool enabled) {
    if (!_isSupportedPlatform) {
      return Future<void>.value();
    }
    return _channel.invokeMethod<void>('setShuffleEnabled', <String, Object?>{
      'enabled': enabled,
    });
  }

  @override
  Future<void> setRepeatMode(RepeatMode mode) {
    if (!_isSupportedPlatform) {
      return Future<void>.value();
    }
    return _channel.invokeMethod<void>('setRepeatMode', <String, Object?>{
      'mode': mode.name,
    });
  }

  @override
  Future<void> setShuffleWeights(Map<String, int> weights) async {
    if (!Platform.isAndroid) return;
    await _channel
        .invokeMethod<void>('setShuffleWeights', {'weights': weights});
  }

  @override
  Future<void> stop() => _invokeWithoutResult('stop');

  @override
  Future<Duration> position() async {
    if (!_isSupportedPlatform) {
      return Duration.zero;
    }
    final value = await _channel.invokeMethod<int>('position');
    return Duration(milliseconds: value ?? 0);
  }

  @override
  Future<void> enterPictureInPicture() => _invokeWithoutResult(
        'enterPictureInPicture',
      );

  @override
  Future<double?> adjustBrightness(double delta) {
    if (!_isSupportedPlatform) {
      return Future<double?>.value();
    }
    return _channel.invokeMethod<double>('adjustBrightness', <String, Object?>{
      'delta': delta,
    });
  }

  @override
  Future<double?> adjustVolume(double delta) {
    if (!_isSupportedPlatform) {
      return Future<double?>.value();
    }
    return _channel.invokeMethod<double>('adjustVolume', <String, Object?>{
      'delta': delta,
    });
  }

  @override
  Future<void> setVideoFullscreen(bool enabled) async {
    if (!Platform.isAndroid) return;
    await _channel
        .invokeMethod<void>('setVideoFullscreen', {'enabled': enabled});
  }

  @override
  Future<void> share(MediaItem item) {
    if (!_isSupportedPlatform) {
      return Future<void>.value();
    }
    return _channel.invokeMethod<void>('share', mediaSharePayload(item));
  }

  @override
  Future<void> shareMany(List<MediaItem> items) {
    if (!_isSupportedPlatform || items.isEmpty) {
      return Future<void>.value();
    }
    return _channel.invokeMethod<void>(
      'shareMany',
      <String, Object?>{
        'items': items.map(mediaSharePayload).toList(growable: false),
      },
    );
  }

  Future<void> _invokeWithoutResult(String method) async {
    if (!_isSupportedPlatform) {
      return;
    }
    await _channel.invokeMethod<void>(method);
  }

  Future<void> _handleMethodCall(MethodCall call) async {
    final arguments = call.arguments;
    final values = arguments is Map<Object?, Object?>
        ? arguments.cast<String, Object?>()
        : const <String, Object?>{};
    switch (call.method) {
      case 'completed':
        _events.add(
          PlaybackEvent(
            type: PlaybackEventType.completed,
            mediaId: values['mediaId']?.toString(),
          ),
        );
      case 'error':
        _events.add(
          PlaybackEvent(
            type: PlaybackEventType.error,
            mediaId: values['mediaId']?.toString(),
            message: values['message']?.toString() ?? '播放失败。',
          ),
        );
      case 'videoTextureChanged':
        _setVideoTextureId(_asInt(values['textureId']));
      case 'videoSizeChanged':
        final ratio = (values['aspectRatio'] as num?)?.toDouble();
        if (ratio != null && ratio.isFinite && ratio > 0) {
          _events.add(PlaybackEvent(
            type: PlaybackEventType.videoAspectRatioChanged,
            mediaId: values['mediaId']?.toString(),
            videoAspectRatio: ratio,
          ));
        }
      case 'play':
        _events.add(const PlaybackEvent(type: PlaybackEventType.play));
      case 'pause':
        _events.add(const PlaybackEvent(type: PlaybackEventType.pause));
      case 'toggle':
        _events.add(const PlaybackEvent(type: PlaybackEventType.toggle));
      case 'next':
        _events.add(const PlaybackEvent(type: PlaybackEventType.next));
      case 'previous':
        _events.add(const PlaybackEvent(type: PlaybackEventType.previous));
      case 'interruptionBegan':
        _events.add(
          PlaybackEvent(
            type: PlaybackEventType.interruptionBegan,
            mayResume: values['mayResume'] == true,
          ),
        );
      case 'interruptionEnded':
        _events.add(
          PlaybackEvent(
            type: PlaybackEventType.interruptionEnded,
            mayResume: values['mayResume'] != false,
          ),
        );
      case 'pipModeChanged':
        _events.add(
          PlaybackEvent(
            type: PlaybackEventType.pictureInPictureChanged,
            isInPictureInPicture: values['isInPictureInPicture'] == true,
          ),
        );
      case 'mediaItemChanged':
        _events.add(
          PlaybackEvent(
            type: PlaybackEventType.mediaItemChanged,
            mediaId: values['mediaId']?.toString(),
            restarted: values['restarted'] == true,
            natural: values['natural'] == true,
          ),
        );
      case 'nativePlaybackStateChanged':
        _events.add(
          PlaybackEvent(
            type: PlaybackEventType.nativePlaybackStateChanged,
            isPlaying: values['isPlaying'] == true,
          ),
        );
    }
  }

  void _setVideoTextureId(int? textureId) {
    if (_videoTextureId == textureId) {
      return;
    }
    _videoTextureId = textureId;
    _events.add(
      PlaybackEvent(
        type: PlaybackEventType.videoTextureChanged,
        videoTextureId: textureId,
      ),
    );
  }

  int? _asInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is double) {
      return value.round();
    }
    return int.tryParse(value?.toString() ?? '');
  }
}
