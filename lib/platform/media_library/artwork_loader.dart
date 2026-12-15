import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/models/media_item.dart';
import 'artwork_cache.dart';
import 'artwork_thumbnail.dart';
import 'cover_color.dart';

const _mediaLibraryChannel = MethodChannel('lumio/media_library');

/// 全局封面缓存。界面只通过它取图，扫描完成后由状态层统一失效。
final ArtworkCache artworkCache = ArtworkCache(loadArtworkBytes);

Future<Color?> artworkColorFor(String key) async {
  final bytes = await artworkForDisplay(key, 56);
  return bytes == null ? null : coverColor(bytes);
}

/// 同步时只传可解码的静态封面，不携带原文件的路径和 EXIF。
Future<Uint8List?> artworkForSync(MediaItem item) async {
  try {
    final bytes = await artworkCache.load(artworkCacheKeyFor(
        kind: item.kind.name, mediaId: item.id, artworkPath: item.artworkPath));
    if (bytes == null || bytes.isEmpty) return null;
    return await artworkThumbnail(bytes, 320, forcePng: true);
  } on Exception {
    return null;
  }
}

final _previews = ArtworkCache((key) async {
  final split = key.indexOf(':');
  final bytes = await artworkCache.load(key.substring(split + 1));
  if (bytes == null || bytes.isEmpty) return null;
  return artworkThumbnail(bytes, int.parse(key.substring(0, split)));
},
    memoryBudget: 8 << 20,
    diskBudget: 48 << 20,
    directoryProvider: () async =>
        Directory('${(await getTemporaryDirectory()).path}/lumio_thumbnails'));

Future<Uint8List?> artworkForDisplay(String key, double size) => size >= 240
    ? artworkCache.load(key)
    : _previews.load('${size <= 80 ? 156 : 256}:$key');

/// 读取一张封面：优先使用平台内嵌封面，其次回退到本地文件路径。
///
/// cacheKey 形如 `kind|mediaId|编码后的封面路径`，由 [artworkCacheKeyFor] 生成。
Future<Uint8List?> loadArtworkBytes(String cacheKey) async {
  final parts = cacheKey.split('|');
  if (parts.length < 2 || parts[0].isEmpty || parts[1].isEmpty) {
    return null;
  }
  try {
    final embedded = await _mediaLibraryChannel.invokeMethod<Uint8List>(
      'loadArtwork',
      <String, Object?>{'kind': parts[0], 'mediaId': parts[1]},
    );
    if (embedded != null && embedded.isNotEmpty) return embedded;
  } on MissingPluginException {
    // 平台未实现时回退到文件路径。
  } on PlatformException {
    // 内嵌封面读取失败时同样回退，不影响占位图显示。
  }
  if (parts.length < 3 || parts[2].isEmpty) return null;
  try {
    final file = File(Uri.decodeComponent(parts[2]));
    return await file.exists() ? file.readAsBytes() : null;
  } on FileSystemException {
    return null;
  }
}

int _generation = 0;
final _versions = <String, ({int checked, String version})>{};
String _version(String? path) {
  if (path == null || path.isEmpty) return '';
  final now = DateTime.now().millisecondsSinceEpoch;
  final last = _versions[path];
  if (last != null && now - last.checked < 1500) return last.version;
  final stat = File(path).statSync();
  final version = '${stat.modified.microsecondsSinceEpoch}:${stat.size}';
  _versions[path] = (checked: now, version: version);
  return version;
}

/// 路径不变时，覆盖图片和重新扫描也需要使缩略图、歌词颜色同时失效。
String artworkCacheKeyFor({
  required String kind,
  required String mediaId,
  String? artworkPath,
}) =>
    '$kind|$mediaId|${Uri.encodeComponent(artworkPath ?? '')}|$_generation|${_version(artworkPath)}';

/// 扫描或标签改写后失效封面缓存：内存立即清空，磁盘仅在 [disk] 为真时删除。
Future<void> clearArtworkCache({bool disk = false}) async {
  if (disk) _generation++;
  _versions.clear();
  await Future.wait(
      [artworkCache.clear(disk: disk), _previews.clear(disk: disk)]);
}
