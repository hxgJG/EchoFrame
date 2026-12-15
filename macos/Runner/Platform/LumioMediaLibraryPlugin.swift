import AVFoundation
import Cocoa
import CryptoKit
import Darwin
import FlutterMacOS
import UniformTypeIdentifiers

final class LumioMediaLibraryPlugin: NSObject, FlutterPlugin {
  private struct IndexedMedia {
    let path: String
    let kind: String
    let sourceID: String
    let relativePath: String
  }

  private let channel: FlutterMethodChannel
  private let bookmarkStore: SecurityScopedBookmarkStore
  private weak var window: NSWindow?
  private let queue = DispatchQueue(label: "com.hxg.lumio.media-library", qos: .userInitiated)
  private let scanStateLock = NSLock()
  private var scanCancelled = false
  private var exportingLyrics = false
  private var externalOpenReady = false
  private var pendingExternalFiles: [URL] = []
  private var mediaIndex: [String: IndexedMedia] = [:]
  private let snapshotURL = LumioPaths.applicationSupportDirectory
    .appendingPathComponent("scan_snapshot.json")

  private let audioExtensions: Set<String> = [
    "aac", "flac", "m4a", "mp3", "wav",
  ]
  private let videoExtensions: Set<String> = [
    "m4v", "mov", "mp4",
  ]

  static func register(with registrar: FlutterPluginRegistrar) {
    // Registered by LumioMacOSPlugins so the bookmark store can be shared.
  }

  init(
    registrar: FlutterPluginRegistrar,
    bookmarkStore: SecurityScopedBookmarkStore,
    window: NSWindow
  ) {
    self.bookmarkStore = bookmarkStore
    self.window = window
    channel = FlutterMethodChannel(
      name: "lumio/media_library",
      binaryMessenger: registrar.messenger
    )
    super.init()
    registrar.addMethodCallDelegate(self, channel: channel)
    registrar.addApplicationDelegate(self)
    queue.async { [weak self] in
      guard let self, let snapshot = self.loadSnapshot() else { return }
      self.rebuildIndex(from: snapshot)
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "externalOpenReady":
      externalOpenReady = (call.arguments as? [String: Any])?["ready"] as? Bool ?? false
      result(nil)
      deliverExternalFiles()
    case "addSources":
      presentSourcePicker(result: result)
    case "addVideoSources":
      presentSourcePicker(result: result, videos: true)
    case "listSources":
      result(bookmarkStore.list())
    case "removeSource":
      guard let id = (call.arguments as? [String: Any])?["sourceId"] as? String else {
        result(invalidArguments("缺少媒体来源 ID。"))
        return
      }
      do {
        try bookmarkStore.remove(id: id)
        result(nil)
      } catch {
        result(mediaError(error))
      }
    case "scan":
      let arguments = call.arguments as? [String: Any] ?? [:]
      if bookmarkStore.resolvedSources().compactMap(\.url).isEmpty {
        presentSourcePicker { [weak self] pickerResult in
          guard let self else { return }
          if pickerResult is FlutterError {
            result(pickerResult)
          } else if (pickerResult as? [[String: Any]])?.isEmpty != false {
            result([
              "status": "cancelled",
              "message": "未选择媒体文件夹，媒体库保持不变。",
            ])
          } else {
            self.startScan(arguments: arguments, result: result)
          }
        }
      } else {
        startScan(arguments: arguments, result: result)
      }
    case "cancelScan":
      setScanCancelled(true)
      result(nil)
    case "restoreLastScan":
      queue.async { [weak self] in
        guard let self else { return }
        let snapshot = self.loadSnapshot()
        if let snapshot {
          self.rebuildIndex(from: snapshot)
        }
        self.finish(result, value: snapshot)
      }
    case "searchDeviceFiles":
      let arguments = call.arguments as? [String: Any] ?? [:]
      let keyword = (arguments["keyword"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let limit = min(max(arguments["limit"] as? Int ?? 20, 1), 50)
      guard !keyword.isEmpty else {
        result([])
        return
      }
      queue.async { [weak self] in
        guard let self else { return }
        let hits = self.searchDeviceFiles(keyword: keyword, limit: limit)
        self.finish(result, value: hits)
      }
    case "loadArtwork":
      guard let arguments = call.arguments as? [String: Any],
            let mediaID = arguments["mediaId"] as? String else {
        result(invalidArguments("缺少媒体 ID。"))
        return
      }
      queue.async { [weak self] in
        guard let self else { return }
        let data = self.loadArtwork(mediaID: mediaID)
        self.finish(
          result,
          value: data.map { FlutterStandardTypedData(bytes: $0) }
        )
      }
    case "performFileOperation":
      guard let arguments = call.arguments as? [String: Any] else {
        result(invalidArguments("文件操作参数无效。"))
        return
      }
      queue.async { [weak self] in
        guard let self else { return }
        self.finish(result, value: self.performFileOperation(arguments))
      }
    case "importLyrics":
      presentLyricsPicker(result: result)
    case "importLyricsText":
      presentLyricsPicker(result: result, plainText: true)
    case "importLyricsPackage":
      presentLyricsPackagePicker(result: result)
    case "lyricAudioFingerprints", "backupMediaFingerprints":
      let extensions = call.method == "backupMediaFingerprints" ? self.audioExtensions.union(self.videoExtensions) : self.audioExtensions
      let items = (call.arguments as? [String: Any])?["items"] as? [[String: Any]] ?? []
      guard items.count <= 5000 else { result(invalidArguments("单次最多检查 5000 首音频。")); return }
      queue.async {
        var hashes: [String: String] = [:]
        for item in items {
          guard let path = item["path"] as? String,
                extensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()) else { continue }
          let scope = self.bookmarkStore.startAccess(forFilePath: path)
          defer { scope?.stopAccessingSecurityScopedResource() }
          do {
            let url = URL(fileURLWithPath: path)
            let before = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard let size = before.fileSize, size > 0, size <= 512 * 1024 * 1024 else { continue }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var digest = SHA256()
            var count = 0
            while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
              count += chunk.count
              if count > 512 * 1024 * 1024 { break }
              digest.update(data: chunk)
            }
            let after = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard count == size, before.fileSize == after.fileSize,
                  before.contentModificationDate == after.contentModificationDate else { continue }
            hashes[path] = "sha256:" + digest.finalize().map { String(format: "%02x", $0) }.joined()
          } catch { continue }
        }
        self.finish(result, value: hashes)
      }
    case "exportLyrics":
      exportLyrics(call.arguments, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func handleOpen(_ urls: [URL]) -> Bool {
    let files = urls.filter(\.isFileURL)
    guard !files.isEmpty else { return false }
    window?.deminiaturize(nil)
    window?.makeKeyAndOrderFront(nil)
    openExternalFiles(files)
    return true
  }

  private func openExternalFiles(_ urls: [URL]) {
    pendingExternalFiles.append(contentsOf: urls)
    deliverExternalFiles()
  }

  private func deliverExternalFiles() {
    // 冷启动时先等待 Dart 恢复媒体库，避免新导入的条目被旧状态覆盖。
    guard externalOpenReady, !pendingExternalFiles.isEmpty else { return }
    let urls = pendingExternalFiles
    pendingExternalFiles.removeAll()
    queue.async { [weak self] in
      guard let self else { return }
      var items: [[String: Any]] = []
      var failures: [String] = []
      for url in urls {
        let requested = url.standardizedFileURL
        guard self.videoExtensions.contains(requested.pathExtension.lowercased()) else {
          failures.append("\(requested.lastPathComponent)：仅支持 MP4、MOV、M4V。")
          continue
        }
        let scoped = requested.startAccessingSecurityScopedResource()
        defer { if scoped { requested.stopAccessingSecurityScopedResource() } }
        do {
          let values = try requested.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            .creationDateKey, .contentModificationDateKey, .fileResourceIdentifierKey,
          ])
          guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw CocoaError(.fileReadUnsupportedScheme)
          }
          let file = requested.resolvingSymlinksInPath()
          var source = self.bookmarkStore.resolvedSources().first {
            guard let root = $0.url else { return false }
            return self.path(file.path, isInside: root.standardizedFileURL.path)
          }
          if source == nil {
            _ = try self.bookmarkStore.add(urls: [file])
            source = self.bookmarkStore.resolvedSources().first { $0.url?.standardizedFileURL == file }
          }
          guard let source, let root = source.url else { throw CocoaError(.fileReadNoPermission) }
          items.append(self.mediaItem(url: file, root: root.standardizedFileURL, sourceID: source.record.id,
                                      kind: "video", resourceValues: values))
        } catch {
          failures.append("\(requested.lastPathComponent)：\(error.localizedDescription)")
        }
      }
      if !items.isEmpty {
        do {
          var snapshot = self.loadSnapshot() ?? ["schemaVersion": 2, "status": "completed", "audioItems": [], "videoItems": []]
          var videos = snapshot["videoItems"] as? [[String: Any]] ?? []
          for item in items {
            if let index = videos.firstIndex(where: {
              $0["id"] as? String == item["id"] as? String ||
                URL(fileURLWithPath: $0["path"] as? String ?? "").standardizedFileURL.path == item["path"] as? String
            }) {
              videos[index] = item
            } else { videos.append(item) }
          }
          snapshot["videoItems"] = videos
          try self.writeSnapshot(snapshot)
          self.rebuildIndex(from: snapshot)
        } catch { failures.append("保存索引失败：\(error.localizedDescription)") }
      }
      let response: [String: Any] = ["items": items, "message": failures.joined(separator: "\n")]
      DispatchQueue.main.async {
        self.channel.invokeMethod("externalMediaOpened", arguments: response)
      }
    }
  }

  private func exportLyrics(_ arguments: Any?, result: @escaping FlutterResult) {
    guard !exportingLyrics else {
      result(["status": "failed", "message": "已有歌词正在导出。"])
      return
    }
    guard let args = arguments as? [String: Any],
          let name = args["fileName"] as? String,
          !name.contains("/"), !name.contains("\\"),
          name.hasSuffix(".lrc") || name.hasSuffix(".zip"),
          let payload = args["bytes"] as? FlutterStandardTypedData,
          !payload.data.isEmpty, payload.data.count <= 32 * 1024 * 1024 else {
      result(["status": "failed", "message": "歌词导出内容无效或超过 32 MB。"])
      return
    }
    exportingLyrics = true
    let panel = NSSavePanel()
    panel.title = name.hasSuffix(".zip") ? "导出全部歌词" : "导出歌词"
    panel.nameFieldStringValue = name
    panel.canCreateDirectories = true
    panel.allowedContentTypes = [name.hasSuffix(".zip") ? .zip : (UTType(filenameExtension: "lrc", conformingTo: .plainText) ?? .plainText)]
    let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
      guard let self else { return }
      guard response == .OK, let url = panel.url else {
        self.exportingLyrics = false
        result(["status": "cancelled", "message": "已取消导出。"])
        return
      }
      let scoped = url.startAccessingSecurityScopedResource()
      self.queue.async {
        let response: [String: String]
        do {
          try payload.data.write(to: url, options: .atomic)
          response = ["status": "completed", "message": "歌词已保存。"]
        } catch {
          response = ["status": "failed", "message": "保存失败：\(error.localizedDescription)"]
        }
        if scoped { url.stopAccessingSecurityScopedResource() }
        DispatchQueue.main.async {
          self.exportingLyrics = false
          result(response)
        }
      }
    }
    if let window {
      panel.beginSheetModal(for: window, completionHandler: completion)
    } else {
      completion(panel.runModal())
    }
  }

  private func presentLyricsPackagePicker(result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.title = "导入跨设备歌词包"
    panel.allowedContentTypes = [.zip]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    let completion: (NSApplication.ModalResponse) -> Void = { response in
      guard response == .OK, let url = panel.url else {
        result(["status": "cancelled"])
        return
      }
      let scoped = url.startAccessingSecurityScopedResource()
      self.queue.async {
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
          let handle = try FileHandle(forReadingFrom: url)
          defer { try? handle.close() }
          let data = try handle.read(upToCount: 32 * 1024 * 1024 + 1) ?? Data()
          guard !data.isEmpty, data.count <= 32 * 1024 * 1024 else {
            self.finish(result, value: ["status": "failed", "message": "歌词包为空或超过 32 MiB。"])
            return
          }
          self.finish(result, value: ["status": "completed", "fileName": url.lastPathComponent,
            "bytes": FlutterStandardTypedData(bytes: data)])
        } catch {
          self.finish(result, value: ["status": "failed", "message": "无法读取歌词包：\(error.localizedDescription)"])
        }
      }
    }
    if let window { panel.beginSheetModal(for: window, completionHandler: completion) }
    else { completion(panel.runModal()) }
  }

  private func presentSourcePicker(result: @escaping FlutterResult, videos: Bool = false) {
    let panel = NSOpenPanel()
    panel.title = videos ? "添加视频或文件夹" : "添加媒体文件夹"
    panel.message = videos ? "选择 MP4、MOV、M4V 视频或所在文件夹；仅建立索引，不复制视频。" : "忆光只会读取你明确选择的文件夹。"
    panel.prompt = "添加"
    panel.canChooseDirectories = true
    panel.canChooseFiles = videos
    if videos {
      panel.allowedContentTypes = videoExtensions.compactMap { UTType(filenameExtension: $0) }
    }
    panel.allowsMultipleSelection = true
    panel.canCreateDirectories = false
    panel.resolvesAliases = true

    let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
      guard let self else { return }
      guard response == .OK else {
        result([])
        return
      }
      do {
        result(try self.bookmarkStore.add(urls: panel.urls))
      } catch {
        result(self.mediaError(error))
      }
    }
    if let window {
      panel.beginSheetModal(for: window, completionHandler: completion)
    } else {
      completion(panel.runModal())
    }
  }

  private func presentLyricsPicker(result: @escaping FlutterResult, plainText: Bool = false) {
    let fileExtension = plainText ? "txt" : "lrc"
    let panel = NSOpenPanel()
    panel.title = plainText ? "选择 TXT 歌词文本" : "选择 LRC 歌词文件"
    panel.message = plainText ? "导入文本用于制作草稿，不会替换正式歌词。" : "所选歌词会绑定到当前歌曲，并保存在忆光媒体库中。"
    panel.prompt = "导入"
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = true
    panel.allowedContentTypes = [
      UTType(filenameExtension: fileExtension) ?? .plainText,
      .plainText,
    ]

    let completion: (NSApplication.ModalResponse) -> Void = { response in
      guard response == .OK, let url = panel.url else {
        result(self.lyricsImportResult(status: "cancelled", message: "已取消选择歌词文件。"))
        return
      }
      guard url.pathExtension.caseInsensitiveCompare(fileExtension) == .orderedSame else {
        result(self.lyricsImportResult(status: "failed", message: "请选择 .\(fileExtension) 格式的歌词文件。"))
        return
      }
      let isAccessing = url.startAccessingSecurityScopedResource()
      defer {
        if isAccessing {
          url.stopAccessingSecurityScopedResource()
        }
      }
      do {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard (values.fileSize ?? 0) <= 2 * 1024 * 1024 else {
          result(self.lyricsImportResult(status: "failed", message: "歌词文件不能超过 2 MB。"))
          return
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= 2 * 1024 * 1024 else {
          result(self.lyricsImportResult(status: "failed", message: "歌词文件不能超过 2 MB。"))
          return
        }
        guard let decoded = String(data: data, encoding: .utf8)
          ?? String(data: data, encoding: .utf16)
          ?? String(data: data, encoding: .utf16LittleEndian)
          ?? String(data: data, encoding: .utf16BigEndian) else {
          result(self.lyricsImportResult(status: "failed", message: "歌词文件编码无法识别，请使用 UTF-8 或 UTF-16。"))
          return
        }
        let text = decoded.replacingOccurrences(
          of: "\u{FEFF}",
          with: "",
          options: .anchored
        )
        result(self.lyricsImportResult(
          status: "completed",
          message: "歌词文件已读取。",
          fileName: url.lastPathComponent,
          lyricsText: text
        ))
      } catch {
        result(self.lyricsImportResult(
          status: "failed",
          message: error.localizedDescription
        ))
      }
    }
    if let window {
      panel.beginSheetModal(for: window, completionHandler: completion)
    } else {
      completion(panel.runModal())
    }
  }

  private func lyricsImportResult(
    status: String,
    message: String,
    fileName: String = "",
    lyricsText: String = ""
  ) -> [String: Any] {
    [
      "status": status,
      "message": message,
      "fileName": fileName,
      "lyricsText": lyricsText,
    ]
  }

  private func startScan(
    arguments: [String: Any],
    result: @escaping FlutterResult
  ) {
    setScanCancelled(false)
    queue.async { [weak self] in
      guard let self else { return }
      do {
        let response = try self.scan(arguments: arguments)
        if response["status"] as? String == "completed" {
          try self.writeSnapshot(response)
          self.rebuildIndex(from: response)
        }
        self.finish(result, value: response)
      } catch {
        self.finish(result, value: self.mediaError(error))
      }
    }
  }

  private func scan(arguments: [String: Any]) throws -> [String: Any] {
    let minimumDurationMs = int64(arguments["minimumAudioDurationMs"])
    let includedFolders = stringList(arguments["includedFolders"])
    let excludedFolders = stringList(arguments["excludedFolders"])
    var audioItems: [[String: Any]] = []
    var videoItems: [[String: Any]] = []
    var inaccessibleSources = 0
    var indexedPaths: Set<String> = []

    for source in bookmarkStore.resolvedSources() {
      guard !isScanCancelled() else {
        return ["status": "cancelled", "message": "已取消扫描，媒体库保持不变。"]
      }
      guard let root = source.url,
            root.startAccessingSecurityScopedResource() else {
        inaccessibleSources += 1
        continue
      }
      defer { root.stopAccessingSecurityScopedResource() }

      let keys: [URLResourceKey] = [
        .isRegularFileKey,
        .isSymbolicLinkKey,
        .fileSizeKey,
        .contentModificationDateKey,
        .creationDateKey,
        .fileResourceIdentifierKey,
      ]
      let isDirectory = (try? root.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
      let files: AnySequence<URL>
      if isDirectory {
        guard let enumerator = FileManager.default.enumerator(
          at: root,
          includingPropertiesForKeys: keys,
          options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { continue }
        files = AnySequence { AnyIterator { enumerator.nextObject() as? URL } }
      } else {
        files = AnySequence(CollectionOfOne(root))
      }

      for fileURL in files {
        guard !isScanCancelled() else {
          return ["status": "cancelled", "message": "已取消扫描，媒体库保持不变。"]
        }
        let values = try? fileURL.resourceValues(forKeys: Set(keys))
        guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
        let normalizedPath = fileURL.standardizedFileURL.path
        if isDirectory, !includedFolders.isEmpty,
           !includedFolders.contains(where: { path(normalizedPath, isInside: $0) }) {
          continue
        }
        if excludedFolders.contains(where: { path(normalizedPath, isInside: $0) }) {
          continue
        }
        let fileExtension = fileURL.pathExtension.lowercased()
        let kind: String
        if audioExtensions.contains(fileExtension) {
          kind = "audio"
        } else if videoExtensions.contains(fileExtension) {
          kind = "video"
        } else {
          continue
        }
        guard indexedPaths.insert(normalizedPath).inserted else { continue }
        let item = mediaItem(
          url: fileURL,
          root: root,
          sourceID: source.record.id,
          kind: kind,
          resourceValues: values
        )
        if kind == "audio" {
          if int64(item["durationMs"]) >= minimumDurationMs {
            audioItems.append(item)
          }
        } else {
          videoItems.append(item)
        }
      }
    }

    audioItems.sort { ($0["title"] as? String ?? "") < ($1["title"] as? String ?? "") }
    videoItems.sort { ($0["title"] as? String ?? "") < ($1["title"] as? String ?? "") }
    var message = "已索引 \(audioItems.count) 首音乐、\(videoItems.count) 个视频。"
    if inaccessibleSources > 0 {
      message += " \(inaccessibleSources) 个来源需要重新授权。"
    }
    return [
      "schemaVersion": 2,
      "status": "completed",
      "message": message,
      "audioItems": audioItems,
      "videoItems": videoItems,
    ]
  }

  private func mediaItem(
    url: URL,
    root: URL,
    sourceID: String,
    kind: String,
    resourceValues: URLResourceValues?
  ) -> [String: Any] {
    let asset = AVURLAsset(url: url)
    let durationSeconds = CMTimeGetSeconds(asset.duration)
    let durationMs = durationSeconds.isFinite && durationSeconds > 0
      ? Int64(durationSeconds * 1000)
      : 0
    let relativePath = url.standardizedFileURL == root.standardizedFileURL
      ? url.lastPathComponent : url.path.replacingOccurrences(
      of: root.path.hasSuffix("/") ? root.path : root.path + "/",
      with: "",
      options: [.anchored]
    )
    let id = stableID(sourceID: sourceID, relativePath: relativePath)
    let title = metadataString(asset, key: .commonKeyTitle)
      ?? url.deletingPathExtension().lastPathComponent
    let artist = metadataString(asset, key: .commonKeyArtist) ?? "未知艺术家"
    let album = metadataString(asset, key: .commonKeyAlbumName) ?? "未知专辑"
    let date = resourceValues?.creationDate
      ?? resourceValues?.contentModificationDate
      ?? Date()
    var item: [String: Any] = [
      "id": id,
      "kind": kind,
      "title": title,
      "artist": artist,
      "album": album,
      "durationMs": durationMs,
      "path": url.path,
      "folder": url.deletingLastPathComponent().path,
      "addedAtMs": Int64(date.timeIntervalSince1970 * 1000),
      "sizeBytes": Int64(resourceValues?.fileSize ?? 0),
      "format": url.pathExtension.uppercased(),
      "sourceId": sourceID,
      "relativePath": relativePath,
      "availability": "available",
    ]
    if kind == "video", let resolution = videoResolution(asset) {
      item["resolution"] = resolution
    }
    let base = url.deletingPathExtension()
    item["lyricsText"] = readTextSidecar(base: base, extensions: ["lrc"])
    item["subtitleText"] = readTextSidecar(base: base, extensions: ["srt"])
    item["assSubtitleText"] = readTextSidecar(base: base, extensions: ["ass", "ssa"])
    return LumioMetadataRepair.record(item)
  }

  private func metadataString(_ asset: AVAsset, key: AVMetadataKey) -> String? {
    AVMetadataItem.metadataItems(
      from: asset.commonMetadata,
      withKey: key,
      keySpace: .common
    ).first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func videoResolution(_ asset: AVAsset) -> String? {
    guard let track = asset.tracks(withMediaType: .video).first else { return nil }
    let transformed = track.naturalSize.applying(track.preferredTransform)
    let width = Int(abs(transformed.width).rounded())
    let height = Int(abs(transformed.height).rounded())
    guard width > 0, height > 0 else { return nil }
    return "\(width)x\(height)"
  }

  private func readTextSidecar(base: URL, extensions: [String]) -> String {
    for fileExtension in extensions {
      let url = base.appendingPathExtension(fileExtension)
      if let text = try? String(contentsOf: url, encoding: .utf8) {
        return text
      }
    }
    return ""
  }

  private func stableID(sourceID: String, relativePath: String) -> String {
    let digest = SHA256.hash(data: Data("\(sourceID)|\(relativePath)".utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  /// 在当前设备可访问的媒体来源里按文件名找文件，供智能体回答「这台设备上有没有」。
  ///
  /// 只枚举用户已授权的来源和忆光自己的接收目录，并有条数上限，避免长时间扫描。
  private func searchDeviceFiles(keyword: String, limit: Int) -> [[String: Any]] {
    let audioExtensions: Set<String> = [
      "mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "ogg", "opus", "wma",
    ]
    let videoExtensions: Set<String> = [
      "mp4", "m4v", "mov", "mkv", "webm", "avi", "flv", "ts", "mpg", "mpeg",
    ]
    let maximumEntries = 40000
    var roots: [URL] = []
    var scoped: [URL] = []
    for source in bookmarkStore.resolvedSources() {
      guard let url = source.url else { continue }
      if url.startAccessingSecurityScopedResource() { scoped.append(url) }
      roots.append(url)
    }
    let received = LumioPaths.applicationSupportDirectory
      .appendingPathComponent("device_transfer", isDirectory: true)
      .appendingPathComponent("received", isDirectory: true)
    if FileManager.default.fileExists(atPath: received.path) { roots.append(received) }
    defer { for url in scoped { url.stopAccessingSecurityScopedResource() } }
    guard !roots.isEmpty else { return [] }
    let needle = keyword.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                locale: .current)
    var hits: [[String: Any]] = []
    var visited = 0
    let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
    for root in roots {
      guard let enumerator = FileManager.default.enumerator(
        at: root,
        includingPropertiesForKeys: keys,
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
      ) else { continue }
      for case let url as URL in enumerator {
        visited += 1
        if visited > maximumEntries || hits.count >= limit { break }
        let name = url.lastPathComponent
        guard name.folding(options: [.caseInsensitive, .diacriticInsensitive],
                           locale: .current).contains(needle) else { continue }
        let ext = url.pathExtension.lowercased()
        let kind: String
        if audioExtensions.contains(ext) {
          kind = "audio"
        } else if videoExtensions.contains(ext) {
          kind = "video"
        } else {
          continue
        }
        let values = try? url.resourceValues(forKeys: Set(keys))
        guard values?.isRegularFile == true else { continue }
        hits.append([
          "name": name,
          "path": url.path,
          "folder": url.deletingLastPathComponent().path,
          "kind": kind,
          "sizeBytes": values?.fileSize ?? 0,
        ])
      }
      if hits.count >= limit { break }
    }
    return hits
  }

  private func loadArtwork(mediaID: String) -> Data? {
    guard let indexed = mediaIndex[mediaID] else { return nil }
    let accessRoot = bookmarkStore.startAccess(forFilePath: indexed.path)
    defer { accessRoot?.stopAccessingSecurityScopedResource() }
    let asset = AVURLAsset(url: URL(fileURLWithPath: indexed.path))
    if indexed.kind == "audio" {
      let artwork = AVMetadataItem.metadataItems(
        from: asset.commonMetadata,
        withKey: AVMetadataKey.commonKeyArtwork,
        keySpace: .common
      ).first
      if let data = artwork?.dataValue { return data }
    } else {
      let generator = AVAssetImageGenerator(asset: asset)
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = NSSize(width: 960, height: 540)
      if let image = try? generator.copyCGImage(
        at: CMTime(seconds: 1, preferredTimescale: 600),
        actualTime: nil
      ) {
        let representation = NSBitmapImageRep(cgImage: image)
        return representation.representation(
          using: .jpeg,
          properties: [.compressionFactor: 0.82]
        )
      }
    }
    return nil
  }

  private func performFileOperation(_ arguments: [String: Any]) -> [String: Any] {
    guard let type = arguments["type"] as? String,
          let mediaIDs = arguments["mediaIds"] as? [String],
          !mediaIDs.isEmpty else {
      return ["status": "failed", "message": "文件操作参数无效。"]
    }
    if type == "delete" {
      return deleteSongFile(mediaIDs: mediaIDs, expectedPath: arguments["expectedPath"] as? String)
    }
    if type == "writeTags" {
      return ["status": "unsupported", "message": "macOS 首版暂不写回媒体标签。"]
    }
    var affected: [String] = []
    do {
      for mediaID in mediaIDs {
        guard let indexed = mediaIndex[mediaID] else { continue }
        let source = URL(fileURLWithPath: indexed.path)
        let accessRoot = bookmarkStore.startAccess(forFilePath: indexed.path)
        defer { accessRoot?.stopAccessingSecurityScopedResource() }
        let destination: URL
        switch type {
        case "rename":
          guard let rawName = arguments["displayName"] as? String else { continue }
          let requested = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
          let name = URL(fileURLWithPath: requested).pathExtension.isEmpty
            ? requested + "." + source.pathExtension
            : requested
          destination = source.deletingLastPathComponent().appendingPathComponent(name)
        case "move":
          guard let relativePath = arguments["relativePath"] as? String,
                let root = accessRoot else { continue }
          let directory = root.appendingPathComponent(relativePath, isDirectory: true)
          try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
          )
          destination = directory.appendingPathComponent(source.lastPathComponent)
        default:
          return ["status": "unsupported", "message": "当前文件操作不受支持。"]
        }
        try FileManager.default.moveItem(at: source, to: destination)
        affected.append(mediaID)
      }
      return [
        "status": "completed",
        "message": affected.isEmpty ? "没有可操作的媒体文件。" : "已完成文件操作。",
        "affectedMediaIds": affected,
      ]
    } catch {
      return ["status": "failed", "message": error.localizedDescription]
    }
  }

  private func deleteSongFile(mediaIDs: [String], expectedPath: String?) -> [String: Any] {
    let unavailable = ["status": "failed", "message": "歌曲文件不存在、位置已变化或未获得文件访问权限。"]
    guard mediaIDs.count == 1, let id = mediaIDs.first, let indexed = mediaIndex[id],
          indexed.kind == "audio", indexed.path == expectedPath,
          let root = bookmarkStore.startAccess(forFilePath: indexed.path) else {
      return unavailable
    }
    defer { root.stopAccessingSecurityScopedResource() }

    let source = URL(fileURLWithPath: indexed.path).standardizedFileURL
    let rootURL = root.standardizedFileURL
    let resolvedRoot = rootURL.resolvingSymlinksInPath()
    let expectedURL = source.path == rootURL.path
      ? resolvedRoot
      : resolvedRoot.appendingPathComponent(String(source.path.dropFirst(rootURL.path.count + 1)))
    do {
      let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard audioExtensions.contains(source.pathExtension.lowercased()),
            values.isRegularFile == true, values.isSymbolicLink == false,
            source.resolvingSymlinksInPath().path == expectedURL.path else {
        return unavailable
      }
      guard unlink(source.path) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    } catch {
      return ["status": "failed", "message": "无法删除歌曲文件：\(error.localizedDescription)"]
    }

    mediaIndex.removeValue(forKey: id)
    if var snapshot = loadSnapshot(), let audio = snapshot["audioItems"] as? [[String: Any]] {
      snapshot["audioItems"] = audio.filter { ($0["id"] as? String) != id }
      try? writeSnapshot(snapshot)
    }
    return ["status": "completed", "message": "已永久删除歌曲文件。", "affectedMediaIds": [id]]
  }

  private func rebuildIndex(from snapshot: [String: Any]) {
    var next: [String: IndexedMedia] = [:]
    for key in ["audioItems", "videoItems"] {
      guard let items = snapshot[key] as? [[String: Any]] else { continue }
      for item in items {
        guard let id = item["id"] as? String,
              let path = item["path"] as? String,
              let kind = item["kind"] as? String else { continue }
        next[id] = IndexedMedia(
          path: path,
          kind: kind,
          sourceID: item["sourceId"] as? String ?? "",
          relativePath: item["relativePath"] as? String ?? ""
        )
      }
    }
    mediaIndex = next
  }

  private func writeSnapshot(_ snapshot: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys])
    try data.write(to: snapshotURL, options: .atomic)
  }

  private func loadSnapshot() -> [String: Any]? {
    guard let data = try? Data(contentsOf: snapshotURL),
          let object = try? JSONSerialization.jsonObject(with: data),
          let snapshot = object as? [String: Any] else { return nil }
    return LumioMetadataRepair.library(snapshot)
  }

  private func setScanCancelled(_ value: Bool) {
    scanStateLock.lock()
    scanCancelled = value
    scanStateLock.unlock()
  }

  private func isScanCancelled() -> Bool {
    scanStateLock.lock()
    defer { scanStateLock.unlock() }
    return scanCancelled
  }

  private func stringList(_ value: Any?) -> [String] {
    (value as? [Any])?.map { String(describing: $0) } ?? []
  }

  private func int64(_ value: Any?) -> Int64 {
    if let value = value as? Int64 { return value }
    if let value = value as? Int { return Int64(value) }
    if let value = value as? NSNumber { return value.int64Value }
    return Int64(String(describing: value ?? "")) ?? 0
  }

  private func path(_ candidate: String, isInside folder: String) -> Bool {
    let root = URL(fileURLWithPath: folder).standardizedFileURL.path
    return candidate == root || candidate.hasPrefix(root + "/")
  }

  private func finish(_ result: @escaping FlutterResult, value: Any?) {
    DispatchQueue.main.async { result(value) }
  }

  private func invalidArguments(_ message: String) -> FlutterError {
    FlutterError(code: "invalidArguments", message: message, details: nil)
  }

  private func mediaError(_ error: Error) -> FlutterError {
    FlutterError(code: "mediaLibraryError", message: error.localizedDescription, details: nil)
  }
}
