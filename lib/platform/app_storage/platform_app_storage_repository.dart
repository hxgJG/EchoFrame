import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../../core/models/lumio_settings.dart';
import '../../core/models/media_item.dart';
import '../../core/models/playlist.dart';
import 'app_storage_repository.dart';

class PlatformAppStorageRepository
    implements
        AppStorageRepository,
        PartitionedAppStorageRepository,
        TransactionalAppStorageRepository {
  const PlatformAppStorageRepository({
    MethodChannel channel = const MethodChannel('lumio/app_storage'),
  }) : _channel = channel;

  final MethodChannel _channel;

  bool get _isSupportedPlatform =>
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.isMacOS ||
      Platform.operatingSystem == 'ohos';

  @override
  Future<Map<String, Object?>?> load() async {
    final report = await readPartitions();
    if (report.values.any((entry) => !entry.readable)) {
      throw StateError('本地存储分区未全部读出。');
    }
    final merged = <String, Object?>{
      for (final entry in report.values) ...?entry.value,
    };
    return merged.isEmpty ? null : merged;
  }

  @override
  Future<Map<AppStoragePartition, AppStorageRead>> readPartitions() async => {
        for (final partition in AppStoragePartition.values)
          partition: await _readPartition(partition),
      };

  Future<AppStorageRead> _readPartition(AppStoragePartition partition) async {
    if (!_isSupportedPlatform)
      return const AppStorageRead(AppStorageReadStatus.unsupported);
    try {
      final value = await _channel.invokeMethod<Object?>(
          'loadPartition', {'partition': partition.name});
      if (value == null)
        return const AppStorageRead(AppStorageReadStatus.missing);
      if (value is! Map || value.keys.any((key) => key is! String)) {
        return const AppStorageRead(AppStorageReadStatus.malformed);
      }
      final data = Map<String, Object?>.from(value);
      final schema = data['schemaVersion'];
      if (schema is int && schema > 2)
        return const AppStorageRead(AppStorageReadStatus.unsupported);
      if (!isValidStoragePartition(data, partition))
        return const AppStorageRead(AppStorageReadStatus.malformed);
      final local = appStoragePartitionValue(data, partition)
        ..remove('schemaVersion');
      return AppStorageRead(AppStorageReadStatus.present, value: local);
    } on MissingPluginException {
      return const AppStorageRead(AppStorageReadStatus.unsupported);
    } on PlatformException catch (error) {
      return AppStorageRead(error.code == 'malformed'
          ? AppStorageReadStatus.malformed
          : AppStorageReadStatus.failed);
    } catch (_) {
      return const AppStorageRead(AppStorageReadStatus.failed);
    }
  }

  @override
  Future<void> commitRestore(Map<String, Object?> snapshot) async {
    if (!_isSupportedPlatform) throw UnsupportedError('当前平台不支持事务恢复。');
    final partitions = {
      for (final partition in AppStoragePartition.values)
        partition.name: appStoragePartitionValue(snapshot, partition),
    };
    await _channel.invokeMethod<void>('commitRestore', {
      if (Platform.operatingSystem == 'ohos')
        'partitionsJson': jsonEncode(partitions)
      else ...{'state': snapshot, 'partitions': partitions},
    });
  }

  @override
  Future<void> save(
    Map<String, Object?> value, {
    required Set<AppStoragePartition> partitions,
  }) async {
    if (!_isSupportedPlatform) return;
    try {
      await saveChecked(value, partitions: partitions);
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  // 显式保存交互需要知道写入结果；保留既有自动保存的容错行为。
  Future<void> saveChecked(
    Map<String, Object?> value, {
    required Set<AppStoragePartition> partitions,
  }) async {
    if (!_isSupportedPlatform) {
      throw UnsupportedError('当前平台不支持本地保存');
    }
    for (final partition in partitions) {
      final partitionValue = appStoragePartitionValue(value, partition);
      await _channel.invokeMethod<void>('savePartition', <String, Object?>{
        'partition': partition.name,
        if (Platform.operatingSystem == 'ohos')
          'valueJson': jsonEncode(partitionValue)
        else
          'value': partitionValue,
      });
    }
  }

  @override
  Future<AppBackupInfo?> createBackup(Map<String, Object?> value) async {
    if (!_isSupportedPlatform) {
      return null;
    }
    try {
      final result = await _channel.invokeMapMethod<String, Object?>(
        'createBackup',
        Platform.operatingSystem == 'ohos' ? jsonEncode(value) : value,
      );
      return _parseBackupInfo(result);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<Map<String, Object?>?> restoreLatestBackup() async {
    if (!_isSupportedPlatform) {
      throw UnsupportedError('当前平台不支持本机恢复。');
    }
    return _channel.invokeMapMethod<String, Object?>('restoreLatestBackup');
  }

  @override
  Future<AppBackupInfo?> latestBackup() async {
    if (!_isSupportedPlatform) {
      return null;
    }
    try {
      final result = await _channel.invokeMapMethod<String, Object?>(
        'latestBackup',
      );
      return _parseBackupInfo(result);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  AppBackupInfo? _parseBackupInfo(Map<String, Object?>? value) {
    if (value == null) {
      return null;
    }
    final path = value['path']?.toString();
    final updatedAtMs = _asInt(value['updatedAtMs']);
    if (path == null || path.isEmpty || updatedAtMs <= 0) {
      return null;
    }
    return AppBackupInfo(
      path: path,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedAtMs),
    );
  }

  int _asInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is double) {
      return value.round();
    }
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}

bool isValidStoragePartition(
    Map<String, Object?> value, AppStoragePartition partition) {
  if (value['schemaVersion'] != 1 && value['schemaVersion'] != 2) return false;
  bool checkList(String key, bool Function(Map<String, Object?>) check) {
    final records = value[key];
    return records is List &&
        records.every(
            (entry) => entry is Map && check(Map<String, Object?>.from(entry)));
  }

  bool checkMedia(Map<String, Object?> json, MediaKind kind) {
    final item = MediaItem.fromJson(json);
    return item.id.isNotEmpty && item.path.isNotEmpty && item.kind == kind;
  }

  try {
    switch (partition) {
      case AppStoragePartition.library:
        return checkList(
                'audioItems', (json) => checkMedia(json, MediaKind.audio)) &&
            checkList(
                'videoItems', (json) => checkMedia(json, MediaKind.video));
      case AppStoragePartition.playlists:
        return checkList(
            'playlists',
            (json) =>
                Playlist.fromJson(json).id.isNotEmpty &&
                json['mediaIds'] is List &&
                (json['mediaIds'] as List).every((id) => id is String));
      case AppStoragePartition.session:
        final settings = value['settings'];
        if (settings is! Map) return false;
        LumioSettings.fromJson(Map<String, Object?>.from(settings));
        final positions = value['resumePositionsMs'];
        if (value.containsKey('resumePositionsMs') &&
            (positions is! Map ||
                !positions.entries.every((e) =>
                    e.key is String &&
                    e.value is int &&
                    (e.value as int) >= 0))) {
          return false;
        }
        return ['queueIds', 'hiddenMediaIds', 'recentSearches'].every((key) =>
                !value.containsKey(key) ||
                (value[key] is List &&
                    (value[key] as List).every((id) => id is String))) &&
            (!value.containsKey('subtitleProjects') ||
                value['subtitleProjects'] is List);
    }
  } on Object {
    return false;
  }
}

Map<String, Object?> appStoragePartitionValue(
  Map<String, Object?> value,
  AppStoragePartition partition,
) {
  return switch (partition) {
    AppStoragePartition.library => <String, Object?>{
        'schemaVersion': value['schemaVersion'],
        'audioItems': value['audioItems'],
        'videoItems': value['videoItems'],
        if (value.containsKey('receivedMedia'))
          'receivedMedia': value['receivedMedia'],
        if (value.containsKey('lyricLibrary'))
          'lyricLibrary': value['lyricLibrary'],
        if (value.containsKey('lyricLibraryUndo'))
          'lyricLibraryUndo': value['lyricLibraryUndo'],
      },
    AppStoragePartition.playlists => <String, Object?>{
        'schemaVersion': value['schemaVersion'],
        'playlists': value['playlists'],
      },
    AppStoragePartition.session => <String, Object?>{
        for (final entry in value.entries)
          if (entry.key != 'audioItems' &&
              entry.key != 'videoItems' &&
              entry.key != 'receivedMedia' &&
              entry.key != 'lyricLibrary' &&
              entry.key != 'lyricLibraryUndo' &&
              entry.key != 'playlists')
            entry.key: entry.value,
      },
  };
}
