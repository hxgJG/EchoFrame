import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumio/app/app_state.dart';
import 'package:lumio/core/backup/portable_backup_format.dart';
import 'package:lumio/core/models/lumio_settings.dart';
import 'package:lumio/core/models/media_item.dart';
import 'package:lumio/platform/app_storage/app_storage_repository.dart';
import 'package:lumio/platform/app_storage/platform_app_storage_repository.dart';
import 'package:lumio/platform/media_library/lyric_package_repository.dart';
import 'package:lumio/platform/media_library/media_library_repository.dart';
import 'package:lumio/platform/media_library/platform_media_library_repository.dart';

class _Storage implements AppStorageRepository {
  Map<String, Object?> data = {
    'schemaVersion': 2,
    'portableRestorePending': true,
    'audioItems': [
      {
        'id': 'old-id',
        'kind': 'audio',
        'path': '/external/song.mp3',
        'title': '自定义名字',
        'artist': '自定义歌手',
        'album': '自定义专辑',
        'isFavorite': true,
        'shuffleWeight': 6,
        'hasCustomLyrics': true,
        'lyrics': [
          {'timeMs': 1000, 'text': '自定义歌词'}
        ],
        'lastPositionMs': 12000,
        'availability': 'permissionRequired',
      }
    ],
    'videoItems': [],
    'playlists': [
      {
        'id': 'p1',
        'name': '歌单',
        'mediaIds': ['old-id']
      }
    ],
    'queueIds': ['old-id'],
    'currentItemId': 'old-id',
    'positionMs': 12000,
  };
  @override
  Future<Map<String, Object?>?> load() async => data;
  @override
  Future<void> save(Map<String, Object?> value,
      {required Set<AppStoragePartition> partitions}) async {
    data = {
      ...data,
      for (final partition in partitions)
        ...appStoragePartitionValue(value, partition),
    };
  }

  @override
  Future<AppBackupInfo?> createBackup(Map<String, Object?> value) async => null;
  @override
  Future<AppBackupInfo?> latestBackup() async => null;
  @override
  Future<Map<String, Object?>?> restoreLatestBackup() async => null;
}

class _Library extends PlatformMediaLibraryRepository {
  MediaLibraryScanResult result =
      const MediaLibraryScanResult(status: MediaLibraryScanStatus.completed);
  @override
  Future<MediaLibraryScanResult> scan(MediaLibraryScanFilter filter) async =>
      result;
  @override
  Future<List<MediaSource>> listSources() async => [];
}

class _RecoverableStorage extends _Storage
    implements
        PartitionedAppStorageRepository,
        TransactionalAppStorageRepository {
  AppStoragePartition? unreadable;
  PlatformException? commitError;
  late Map<String, Object?> candidate;
  int saves = 0;
  int commits = 0;

  @override
  Future<Map<AppStoragePartition, AppStorageRead>> readPartitions() async => {
        for (final partition in AppStoragePartition.values)
          partition: partition == unreadable
              ? const AppStorageRead(AppStorageReadStatus.failed)
              : AppStorageRead(AppStorageReadStatus.present,
                  value: appStoragePartitionValue(data, partition)),
      };

  @override
  Future<void> save(Map<String, Object?> value,
      {required Set<AppStoragePartition> partitions}) async {
    saves++;
    for (final partition in partitions) {
      data.addAll(appStoragePartitionValue(value, partition));
    }
  }

  @override
  Future<Map<String, Object?>?> restoreLatestBackup() async => candidate;

  @override
  Future<void> commitRestore(Map<String, Object?> snapshot) async {
    commits++;
    if (commitError case final error?) throw error;
    data = snapshot;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late LumioAppState app;
  late _Library library;
  late _Storage storage;
  setUp(() async {
    for (final name in [
      'lumio/playback',
      'lumio/desktop_lyrics',
      'lumio/media_library',
      'lumio/app_storage'
    ]) {
      binding.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
    }
    library = _Library();
    storage = _Storage();
    app = LumioAppState(
        appStorageRepository: storage, mediaLibraryRepository: library);
    for (var i = 0; i < 200 && app.lyricLibraryBusy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(app.lyricLibraryBusy, false);
  });
  tearDown(() {
    app.dispose();
  });

  Future<void> restartWith(_Storage storage) async {
    app.dispose();
    app = LumioAppState(
        appStorageRepository: storage, mediaLibraryRepository: library);
    for (var i = 0; i < 200 && app.lyricLibraryBusy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(app.lyricLibraryBusy, false);
  }

  test('视频续播兼容旧字段，拖动、暂停、片尾及重启只保存会话位置', () async {
    storage.data['videoItems'] = [
      {
        'id': 'video',
        'kind': 'video',
        'path': '/synthetic/fixture.mp4',
        'durationMs': 120000,
        'lastPositionMs': 18000,
      }
    ];
    await restartWith(storage);
    var video = app.videoItems.single;
    expect(app.resumePositionFor(video), const Duration(seconds: 18));
    app.play(video);
    expect(app.position, const Duration(seconds: 18));
    await app.saveLocalPlayback();
    final library = storage.data['videoItems'];
    app.seekToFraction(.5);
    app.togglePlaying();
    await app.saveLocalPlayback();
    expect(identical(storage.data['videoItems'], library), isTrue);
    expect((storage.data['resumePositionsMs'] as Map)['video'], 60000);

    await restartWith(storage);
    video = app.videoItems.single;
    app.play(video);
    expect(app.position, const Duration(seconds: 60));
    app.seekToFraction(.98);
    await app.saveLocalPlayback();
    expect((storage.data['resumePositionsMs'] as Map)['video'], 0);
    await restartWith(storage);
    video = app.videoItems.single;
    expect(video.lastPosition, const Duration(seconds: 18));
    expect(app.resumePositionFor(video), Duration.zero);
    app.play(video);
    expect(app.position, Duration.zero);
    await app.deleteMediaFiles([video.id]);
    await app.saveLocalPlayback();
    expect((storage.data['resumePositionsMs'] as Map).containsKey('video'),
        isFalse);
  });

  test('媒体库读取失败仍保留歌单，重读成功前冻结写入', () async {
    final storage = _RecoverableStorage()
      ..unreadable = AppStoragePartition.library;
    storage.data['settings'] = const LumioSettings().toJson();
    await restartWith(storage);
    expect(app.audioItems, isEmpty);
    expect(app.playlists.single.mediaIds, ['old-id']);
    expect(app.storageReadWarning, contains('媒体库'));
    await app.saveLocalPlayback();
    await expectLater(app.prepareForApplicationUpdate(), throwsStateError);
    expect(storage.saves, 0);
    storage.unreadable = null;
    await app.retryLocalStorage();
    expect(app.audioItems.single.id, 'old-id');
    expect(app.storageReadWarning, isNull);
    await app.prepareForApplicationUpdate();
    expect(storage.saves, 1);
  });

  test('跨端 MV 先恢复歌曲再恢复视频，重扫、重启和再次导出保留双向关系', () async {
    final song = MediaItem.fromJson({
      'id': 'old-id',
      'kind': 'audio',
      'title': '测试曲',
      'artist': '测试者',
      'path': '/device-a/song.mp3',
      'durationMs': 9000,
      'fileSizeBytes': 123,
      'mvVideoId': 'old-video',
      'isFavorite': true,
    });
    final video = MediaItem.fromJson({
      'id': 'old-video',
      'kind': 'video',
      'title': '测试视频',
      'artist': '测试者',
      'path': '/device-a/mv.mp4',
      'durationMs': 9000,
      'fileSizeBytes': 456,
      'mvForAudioId': 'old-id',
    });
    storage.data.addAll({
      'audioItems': [song.toJson()],
      'videoItems': [video.toJson()],
      'settings': const LumioSettings().toJson(),
      'playlists': [
        {
          'id': 'p1',
          'name': '歌单',
          'mediaIds': [video.id, song.id]
        }
      ],
      'lastAudioItemId': song.id,
      'subtitleProjects': [
        {
          'id': 'test-project',
          'source': {'path': video.path}
        }
      ],
    });
    storage.data = portableState(storage.data)
      ..['portableRestorePending'] = true;
    validatePortableState(storage.data);
    await restartWith(storage);
    final localSong = song.copyWith(
        id: 'new-song', path: '/device-b/song.mp3', clearMvVideo: true);
    final localVideo = video.copyWith(
        id: 'new-video', path: '/device-b/mv.mp4', clearMvForAudio: true);
    library.result = MediaLibraryScanResult(
        status: MediaLibraryScanStatus.completed, audioItems: [localSong]);
    await app.scanMediaLibrary();
    expect(app.audioItems.single.id, localSong.id);
    expect(app.audioItems.single.isFavorite, true);
    expect(app.playableMvPartner(app.audioItems.single), isNull);
    expect(app.audioItems.single.mvVideoId, startsWith('portable-'));
    final duplicate =
        localVideo.copyWith(id: 'duplicate-video', path: '/duplicate/mv.mp4');
    library.result = MediaLibraryScanResult(
        status: MediaLibraryScanStatus.completed,
        audioItems: [localSong],
        videoItems: [localVideo, duplicate]);
    await app.scanMediaLibrary();
    expect(app.playableMvPartner(app.audioItems.single), isNull);
    library.result = MediaLibraryScanResult(
        status: MediaLibraryScanStatus.completed,
        audioItems: [localSong],
        videoItems: [localVideo]);
    await app.scanMediaLibrary();
    await app.saveLocalPlayback();
    await restartWith(storage);
    expect(app.playableMvPartner(app.audioItems.single)?.id, localVideo.id);
    expect(app.playableMvPartner(app.videoItems.single)?.id, localSong.id);
    expect(app.playlists.single.mediaIds, [localVideo.id, localSong.id]);
    expect(app.queueItems.single.id, localSong.id);
    expect(storage.data['lastAudioItemId'], localSong.id);
    final exported = portableState(storage.data);
    validatePortableState(exported);
    final a = (exported['audioItems'] as List).single as Map;
    final v = (exported['videoItems'] as List).single as Map;
    expect(a['mvVideoId'], v['id']);
    expect(v['mvForAudioId'], a['id']);
    expect(
        ((exported['subtitleProjects'] as List).single as Map)['source']
            ['path'],
        v['path']);
  });

  test('恢复失败不发布候选，回退失败冻结写入直到重读', () async {
    final storage = _RecoverableStorage();
    storage.data['settings'] = const LumioSettings().toJson();
    storage.candidate = {
      ...storage.data,
      'playlists': <Object>[],
      'queueIds': <String>[]
    };
    await restartWith(storage);
    storage.commitError =
        PlatformException(code: 'backupCommit', message: 'disk full');
    await app.restoreLatestBackup();
    expect(app.playlists.single.mediaIds, ['old-id']);
    expect(storage.saves, 0);
    await restartWith(storage);
    expect(app.playlists.single.mediaIds, ['old-id']);

    storage.commitError = PlatformException(code: 'rollbackFailed');
    await app.restoreLatestBackup();
    expect(app.storageReadWarning, contains('安全回退'));
    await expectLater(app.prepareForApplicationUpdate(), throwsStateError);
    expect(storage.saves, 0);
    await app.retryLocalStorage();
    expect(app.storageReadWarning, isNull);
    storage.commitError = null;
    await app.restoreLatestBackup();
    expect(storage.commits, 3);
    expect(app.playlists, isEmpty);
    await restartWith(storage);
    expect(app.playlists, isEmpty);
  });

  test('迁移后空扫描保留尚未授权的媒体和歌单', () async {
    await app.scanMediaLibrary();
    expect(app.audioItems.single.id, 'old-id');
    expect(app.audioItems.single.lyrics.single.text, '自定义歌词');
    expect(app.playlists.single.mediaIds, ['old-id']);
    expect(app.position.inMilliseconds, 12000);
  });

  test('重新授权后以新原生标识关联旧歌词、歌单及进度', () async {
    storage.data['resumePositionsMs'] = {'old-id': 21000};
    storage.data['positionMs'] = 21000;
    await restartWith(storage);
    library.result = MediaLibraryScanResult(
        status: MediaLibraryScanStatus.completed,
        audioItems: [
          MediaItem.fromJson({
            'id': 'new-id',
            'kind': 'audio',
            'path': '/external/song.mp3',
            'title': '原文件名字',
            'artist': '原标签',
            'availability': 'available',
          })
        ]);
    await app.scanMediaLibrary();
    final item = app.audioItems.single;
    expect(item.id, 'new-id');
    expect(item.title, '自定义名字');
    expect(item.artist, '自定义歌手');
    expect(item.album, '自定义专辑');
    expect(item.lyrics.single.text, '自定义歌词');
    expect(item.isFavorite, true);
    expect(item.shuffleWeight, 6);
    expect(app.resumePositionFor(item).inMilliseconds, 21000);
    expect(app.playlists.single.mediaIds, ['new-id']);
    expect(app.currentItem?.id, 'new-id');
    expect(app.position.inMilliseconds, 21000);
    expect(app.isPlaying, false);
  });

  // 这条用例验证「按文件内容指纹跨端关联」，依赖 Android/macOS 才有的指纹通道；
  // Linux 等平台指纹为空，只能退化为元数据匹配，因此按平台跳过。
  test('先恢复跨端数据、后添加原文件，恢复歌曲信息与全部引用',
      skip: !LyricPackageRepository.supported ? '当前平台没有媒体指纹通道' : false,
      () async {
    app.dispose();
    final old = (storage.data['audioItems'] as List).single as Map;
    old['durationMs'] = 240000;
    old['fileSizeBytes'] = 1234;
    old['backupIdentity'] = {
      'key': 'a' * 32,
      'fileName': 'song.mp3',
      'fingerprint': 'sha256:${'b' * 64}'
    };
    storage.data['settings'] = const LumioSettings().toJson();
    storage.data['receivedMedia'] = {'version': 1, 'items': []};
    storage.data['lyricLibrary'] = {'version': 1, 'entries': []};
    storage.data = portableState(storage.data)
      ..['portableRestorePending'] = true;
    app = LumioAppState(
        appStorageRepository: storage, mediaLibraryRepository: library);
    for (var i = 0; i < 200 && app.lyricLibraryBusy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await app.scanMediaLibrary();
    expect(app.audioItems.single.sourceId, portableMediaSource);
    app.togglePlaying();
    expect(app.isPlaying, false);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('lumio/media_library'), (call) async {
      if (call.method == 'backupMediaFingerprints')
        return {'/new-device/renamed.mp3': 'sha256:${'b' * 64}'};
      return null;
    });
    library.result = MediaLibraryScanResult(
        status: MediaLibraryScanStatus.completed,
        audioItems: [
          MediaItem.fromJson({
            'id': 'android-local-id',
            'kind': 'audio',
            'path': '/new-device/renamed.mp3',
            'title': '原文件曲名',
            'artist': '原标签',
            'durationMs': 240005,
            'fileSizeBytes': 1234,
          })
        ]);
    await app.scanMediaLibrary();
    final item = app.audioItems.single;
    expect(item.id, 'android-local-id');
    expect(item.sourceId, isNot(portableMediaSource));
    expect(item.title, '自定义名字');
    expect(item.artist, '自定义歌手');
    expect(item.lyrics.single.text, '自定义歌词');
    expect(item.isFavorite, true);
    expect(item.shuffleWeight, 6);
    expect(app.playlists.single.mediaIds, [item.id]);
    expect(app.queueItems.single.id, item.id);
    expect(app.currentItem?.id, item.id);
    expect(app.position, Duration.zero);
    expect(item.lastPosition, Duration.zero);
    expect(app.isPlaying, false);
  });
}
