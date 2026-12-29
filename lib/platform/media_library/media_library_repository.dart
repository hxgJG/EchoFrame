import '../../core/lyrics/lyrics_export.dart';
import '../../core/models/media_item.dart';
import 'lyrics_export_result.dart';
import 'lyrics_import.dart';
import 'media_file_operation.dart';

enum MediaLibraryScanStatus {
  completed,
  cancelled,
  permissionDenied,
  unsupported,
  failed,
}

class MediaSource {
  const MediaSource({
    required this.id,
    required this.displayName,
    required this.resolvedPath,
    required this.status,
    required this.readOnly,
  });

  factory MediaSource.fromJson(Map<Object?, Object?> json) {
    return MediaSource(
      id: json['id']?.toString() ?? '',
      displayName: json['displayName']?.toString() ?? '媒体文件夹',
      resolvedPath: json['resolvedPath']?.toString() ?? '',
      status: json['status']?.toString() ?? 'unavailable',
      readOnly: json['readOnly'] == true,
    );
  }

  final String id;
  final String displayName;
  final String resolvedPath;
  final String status;
  final bool readOnly;

  bool get isAvailable => status == 'available';
}

class MediaLibraryScanFilter {
  const MediaLibraryScanFilter({
    this.minimumAudioDuration = const Duration(seconds: 45),
    this.includedFolders = const <String>[],
    this.excludedFolders = const <String>[],
  });

  final Duration minimumAudioDuration;
  final List<String> includedFolders;
  final List<String> excludedFolders;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'minimumAudioDurationMs': minimumAudioDuration.inMilliseconds,
      'includedFolders': includedFolders,
      'excludedFolders': excludedFolders,
    };
  }
}

class MediaLibraryScanResult {
  const MediaLibraryScanResult({
    required this.status,
    this.audioItems = const <MediaItem>[],
    this.videoItems = const <MediaItem>[],
    this.message = '',
    this.partial = false,
    this.authoritativeKinds = const <MediaKind>{
      MediaKind.audio,
      MediaKind.video,
    },
  });

  final MediaLibraryScanStatus status;
  final List<MediaItem> audioItems;
  final List<MediaItem> videoItems;
  final String message;

  /// 结果只是本次新增或选中的子集，必须与现有媒体库合并，不能删除未返回的记录。
  final bool partial;

  /// 那些类别的结果代表该类别的完整扫描。未包含的类别保持不变。
  final Set<MediaKind> authoritativeKinds;

  bool get hasMedia => audioItems.isNotEmpty || videoItems.isNotEmpty;
}

abstract class MediaLibraryRepository {
  Future<LyricsImportResult> importLyricsText() async =>
      const LyricsImportResult(
          status: LyricsImportStatus.unsupported,
          message: '当前平台不支持 TXT 导入，可直接粘贴文本。');
  Future<LyricsExportResult> exportLyrics(LyricsExportFile file) async =>
      const LyricsExportResult(
          status: LyricsExportStatus.unsupported, message: '当前平台暂不支持歌词导出。');

  Future<List<MediaSource>> addSources() async => const <MediaSource>[];

  Future<List<MediaSource>> addVideoSources() async => const <MediaSource>[];

  Future<void> setExternalOpenHandler(
    void Function(List<MediaItem> items, String message)? handler,
  ) async {}

  Future<List<MediaSource>> listSources() async => const <MediaSource>[];

  Future<void> removeSource(String sourceId) async {}

  Future<void> cancelScan() async {}

  Future<LyricsImportResult> importLyrics() async {
    return const LyricsImportResult(
      status: LyricsImportStatus.unsupported,
      message: '当前平台暂不支持导入歌词文件。',
    );
  }

  Future<MediaLibraryScanResult> scan(MediaLibraryScanFilter filter);

  Future<MediaLibraryScanResult> restoreLastScan();

  Future<MediaFileOperationResult> performFileOperation(
    MediaFileOperationRequest request,
  );
}
