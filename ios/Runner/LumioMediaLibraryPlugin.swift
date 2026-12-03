import AVFoundation
import Darwin
import Flutter
import UIKit
import UniformTypeIdentifiers

/// iOS 媒体库：按 PRD D4 采用「用户主动导入」，不做全盘扫描。
///
/// 选中的音视频会被复制进应用沙盒的 `Media` 目录，之后由本插件负责
/// 元数据读取、封面抽取与视频首帧。来源列表固定为该目录一项。
final class LumioMediaLibraryPlugin: NSObject, FlutterPlugin, UIDocumentPickerDelegate,
  UIAdaptivePresentationControllerDelegate
{
  private let channel: FlutterMethodChannel
  private let queue = DispatchQueue(label: "com.hxg.lumio.media")
  private var pendingPicker: FlutterResult?
  private weak var activePicker: UIDocumentPickerViewController?
  private var pickerPurpose: PickerPurpose?

  private enum PickerPurpose {
    case media(videosOnly: Bool)
    case lyrics(fileExtension: String)
    case exportLyrics(stagingDirectory: URL)
  }

  private var mediaDirectory: URL {
    let directory = LumioAppPaths.mediaDirectory
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private static let sourceID = "ios-imported"
  private static let audioExtensions: Set<String> = [
    "mp3", "m4a", "aac", "wav", "flac", "aiff", "aif", "caf", "alac", "ogg", "opus"
  ]
  private static let videoExtensions: Set<String> = [
    "mp4", "mov", "m4v", "avi", "mkv"
  ]

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = LumioMediaLibraryPlugin(messenger: registrar.messenger())
    registrar.addMethodCallDelegate(instance, channel: instance.channel)
  }

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "lumio/media_library", binaryMessenger: messenger)
    super.init()
    _ = mediaDirectory
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "listSources":
      queue.async { [weak self] in
        guard let self else { return }
        self.finish(result, value: self.hasImportedMedia() ? [self.sourcePayload()] : [Any]())
      }
    case "addSources", "addVideoSources":
      presentMediaPicker(videos: call.method == "addVideoSources", result: result)
    case "importLyrics", "importLyricsText":
      presentLyricsPicker(fileExtension: call.method == "importLyricsText" ? "txt" : "lrc", result: result)
    case "exportLyrics":
      exportLyrics(arguments: call.arguments, result: result)
    case "scan":
      queue.async { [weak self] in
        guard let self else { return }
        self.scan(arguments: call.arguments, result: result)
      }
    case "performFileOperation":
      queue.async { [weak self] in
        guard let self else { return }
        self.finish(result, value: self.deleteImportedSong(arguments: call.arguments))
      }
    case "loadArtwork":
      queue.async { [weak self] in
        guard let self else { return }
        if (call.arguments as? [String: Any])?["kind"] as? String == "video" {
          self.loadVideoFrame(arguments: call.arguments, result: result)
        } else {
          self.loadArtwork(arguments: call.arguments, result: result)
        }
      }
    case "loadVideoFrame":
      queue.async { [weak self] in
        guard let self else { return }
        self.loadVideoFrame(arguments: call.arguments, result: result)
      }
    case "cancelScan":
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - 导入

  private func presentMediaPicker(videos: Bool, result: @escaping FlutterResult) {
    let picker: UIDocumentPickerViewController
    if #available(iOS 14.0, *) {
      let types: [UTType] = videos ? [.movie, .video] : [.audio, .movie, .video]
      picker = UIDocumentPickerViewController(forOpeningContentTypes: types)
    } else {
      let types = videos ? ["public.movie", "public.video"] : ["public.audio", "public.movie", "public.video"]
      picker = UIDocumentPickerViewController(documentTypes: types, in: .open)
    }
    picker.allowsMultipleSelection = true
    presentPicker(picker, purpose: .media(videosOnly: videos), result: result)
  }

  private func presentLyricsPicker(fileExtension: String, result: @escaping FlutterResult) {
    let picker: UIDocumentPickerViewController
    if #available(iOS 14.0, *) {
      // Some file providers report LRC as generic data. Validate the extension after selection.
      let types: [UTType] = fileExtension == "lrc" ? [.data] : [.plainText]
      picker = UIDocumentPickerViewController(forOpeningContentTypes: types)
    } else {
      let types = fileExtension == "lrc" ? ["public.data"] : ["public.plain-text"]
      picker = UIDocumentPickerViewController(documentTypes: types, in: .open)
    }
    presentPicker(picker, purpose: .lyrics(fileExtension: fileExtension), result: result)
  }

  private func exportLyrics(arguments: Any?, result: @escaping FlutterResult) {
    guard let args = arguments as? [String: Any], let name = args["fileName"] as? String,
          !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"), !name.contains("\0"),
          name.hasSuffix(".lrc") || name.hasSuffix(".zip"),
          let payload = args["bytes"] as? FlutterStandardTypedData,
          !payload.data.isEmpty, payload.data.count <= 32 * 1024 * 1024 else {
      result(["status": "failed", "message": "歌词导出内容无效或超过 32 MiB。"])
      return
    }
    let staging = FileManager.default.temporaryDirectory
      .appendingPathComponent("LumioLyrics-\(UUID().uuidString)", isDirectory: true)
    let file = staging.appendingPathComponent(name)
    let purpose = PickerPurpose.exportLyrics(stagingDirectory: staging)
    queue.async {
      do {
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        try payload.data.write(to: file, options: .atomic)
      } catch {
        self.removeStagedExport(purpose)
        self.finish(result, value: ["status": "failed", "message": "无法准备歌词文件：\(error.localizedDescription)"])
        return
      }
      DispatchQueue.main.async {
        let picker: UIDocumentPickerViewController
        if #available(iOS 14.0, *) {
          picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        } else {
          picker = UIDocumentPickerViewController(url: file, in: .exportToService)
        }
        self.presentPicker(picker, purpose: purpose, result: result)
      }
    }
  }

  private func presentPicker(_ picker: UIDocumentPickerViewController, purpose: PickerPurpose,
                             result: @escaping FlutterResult) {
    guard pendingPicker == nil else {
      removeStagedExport(purpose)
      result(FlutterError(code: "busy", message: "已有文件选择器正在打开。", details: nil))
      return
    }
    guard let presenter = LumioAppPaths.topViewController(), !presenter.isBeingDismissed,
          !presenter.isBeingPresented, presenter.viewIfLoaded?.window != nil,
          !(presenter is UIDocumentPickerViewController), !(presenter is UIActivityViewController) else {
      removeStagedExport(purpose)
      result(FlutterError(code: "pickerUnavailable", message: "暂时无法打开文件选择器，请返回应用后重试。", details: nil))
      return
    }
    pendingPicker = result
    activePicker = picker
    pickerPurpose = purpose
    picker.delegate = self
    picker.presentationController?.delegate = self
    presenter.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard activePicker === controller, let purpose = pickerPurpose else { return }
    guard let first = urls.first else {
      cancelPicker()
      return
    }
    activePicker = nil
    switch purpose {
    case .media(let videosOnly):
      queue.async {
        do {
          try self.importFiles(urls, videosOnly: videosOnly)
          let source = self.sourcePayload()
          DispatchQueue.main.async { self.completePicker(value: [source]) }
        } catch {
          DispatchQueue.main.async {
            self.completePicker(value: FlutterError(
              code: "importFailed", message: "导入失败：\(error.localizedDescription)", details: nil
            ))
          }
        }
      }
    case .lyrics(let fileExtension):
      let scoped = first.startAccessingSecurityScopedResource()
      queue.async {
        defer { if scoped { first.stopAccessingSecurityScopedResource() } }
        let response = self.readLyrics(at: first, fileExtension: fileExtension)
        DispatchQueue.main.async { self.completePicker(value: response) }
      }
    case .exportLyrics:
      completePicker(value: ["status": "completed", "message": "歌词已保存。"])
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard activePicker === controller else { return }
    cancelPicker()
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    guard activePicker === presentationController.presentedViewController else { return }
    cancelPicker()
  }

  private func cancelPicker() {
    switch pickerPurpose {
    case .media:
      completePicker(value: [Any]())
    case .lyrics:
      completePicker(value: ["status": "cancelled", "message": "已取消选择歌词文件。"])
    case .exportLyrics:
      completePicker(value: ["status": "cancelled", "message": "已取消导出歌词。"])
    case nil:
      break
    }
  }

  private func completePicker(value: Any?) {
    let result = pendingPicker
    let purpose = pickerPurpose
    activePicker = nil
    pendingPicker = nil
    pickerPurpose = nil
    if let purpose { removeStagedExport(purpose) }
    result?(value)
  }

  private func removeStagedExport(_ purpose: PickerPurpose) {
    guard case .exportLyrics(let directory) = purpose else { return }
    try? FileManager.default.removeItem(at: directory)
  }

  private func readLyrics(at url: URL, fileExtension: String) -> [String: String] {
    guard url.pathExtension.lowercased() == fileExtension else {
      return ["status": "failed", "message": "请选择 .\(fileExtension) 格式的歌词文件。"]
    }
    let limit = 2 * 1024 * 1024
    var coordinationError: NSError?
    var response = ["status": "failed", "message": "无法读取歌词文件。"]
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
      do {
        let values = try readable.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { return }
        guard let stream = InputStream(url: readable) else { return }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while data.count <= limit {
          let count = stream.read(&buffer, maxLength: min(buffer.count, limit + 1 - data.count))
          guard count >= 0 else { throw stream.streamError ?? CocoaError(.fileReadUnknown) }
          if count == 0 { break }
          data.append(contentsOf: buffer.prefix(count))
        }
        guard !data.isEmpty, data.count <= limit else {
          response["message"] = "歌词文件为空或超过 2 MiB。"
          return
        }
        let encoding: String.Encoding = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
          ? .utf16 : .utf8
        guard let text = String(data: data, encoding: encoding), !text.contains("\0") else {
          response["message"] = "无法识别歌词编码，请使用 UTF-8 或带 BOM 的 UTF-16。"
          return
        }
        response = [
          "status": "completed", "fileName": url.lastPathComponent,
          "lyricsText": text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text,
        ]
      } catch {
        response["message"] = "无法读取歌词文件：\(error.localizedDescription)"
      }
    }
    if let coordinationError {
      return ["status": "failed", "message": "无法读取歌词文件：\(coordinationError.localizedDescription)"]
    }
    return response
  }

  private func importFiles(_ urls: [URL], videosOnly: Bool) throws {
    let manager = FileManager.default
    var imported: [URL] = []
    do {
      for url in urls {
        let ext = url.pathExtension.lowercased()
        guard Self.videoExtensions.contains(ext) ||
                (!videosOnly && Self.audioExtensions.contains(ext)) else {
          throw NSError(domain: "com.hxg.lumio.import", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "不支持的媒体文件：\(url.lastPathComponent)"])
        }
        imported.append(try importFile(at: url))
      }
    } catch {
      // 只撤销本次已经复制的文件，保留以前导入的媒体和用户原件。
      for url in imported { try? manager.removeItem(at: url) }
      throw error
    }
  }

  /// 把选中文件复制进沙盒；同名文件自动追加序号，不覆盖已导入内容。
  private func importFile(at url: URL) throws -> URL {
    let manager = FileManager.default
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let destination = uniqueDestination(for: url.lastPathComponent)
    let temporary = mediaDirectory.appendingPathComponent(".import-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: temporary) }
    // 使用协调读取，兼容 iCloud Drive 等尚未下载到本地的文件。
    var coordinationError: NSError?
    var copyError: Error?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
      do {
        let values = try readable.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
          throw CocoaError(.fileReadUnsupportedScheme)
        }
        try manager.copyItem(at: readable, to: temporary)
      } catch {
        copyError = error
      }
    }
    if let coordinationError { throw coordinationError }
    if let copyError { throw copyError }
    try manager.moveItem(at: temporary, to: destination)
    return destination
  }

  private func uniqueDestination(for fileName: String) -> URL {
    let manager = FileManager.default
    let directory = mediaDirectory
    let base = (fileName as NSString).deletingPathExtension
    let ext = (fileName as NSString).pathExtension
    var candidate = directory.appendingPathComponent(fileName)
    var index = 1
    while manager.fileExists(atPath: candidate.path) {
      let name = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
      candidate = directory.appendingPathComponent(name)
      index += 1
    }
    return candidate
  }

  private func hasImportedMedia() -> Bool {
    let contents = try? FileManager.default.contentsOfDirectory(
      at: mediaDirectory,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    )
    return !(contents ?? []).isEmpty
  }

  private func sourcePayload() -> [String: Any] {
    [
      "id": Self.sourceID,
      "displayName": "本机导入",
      "resolvedPath": mediaDirectory.path,
      "status": "available",
      "readOnly": false,
    ]
  }

  // MARK: - 扫描

  private func scan(arguments: Any?, result: @escaping FlutterResult) {
    let values = arguments as? [String: Any] ?? [:]
    let minimumDurationMs = (values["minimumAudioDurationMs"] as? NSNumber)?.int64Value ?? 0
    let excluded = Set((values["excludedFolders"] as? [String] ?? []).map { URL(fileURLWithPath: $0).standardizedFileURL.path })
    let files = (try? FileManager.default.contentsOfDirectory(
      at: mediaDirectory,
      includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey],
      options: [.skipsHiddenFiles]
    )) ?? []
    var audioItems: [[String: Any]] = []
    var videoItems: [[String: Any]] = []
    for url in files {
      let ext = url.pathExtension.lowercased()
      let kind: String
      if Self.audioExtensions.contains(ext) {
        kind = "audio"
      } else if Self.videoExtensions.contains(ext) {
        kind = "video"
      } else {
        continue
      }
      if excluded.contains(url.deletingLastPathComponent().standardizedFileURL.path) { continue }
      guard let item = makeItem(url: url, kind: kind) else { continue }
      if kind == "audio", (item["durationMs"] as? Int64 ?? 0) < minimumDurationMs { continue }
      if kind == "audio" { audioItems.append(item) } else { videoItems.append(item) }
    }
    audioItems.sort { ($0["title"] as? String ?? "") < ($1["title"] as? String ?? "") }
    videoItems.sort { ($0["title"] as? String ?? "") < ($1["title"] as? String ?? "") }
    let payload: [String: Any] = [
      "status": "completed",
      "message": audioItems.isEmpty && videoItems.isEmpty
        ? "还没有导入媒体。点击「添加媒体」从「文件」中选择音视频。"
        : "已导入 \(audioItems.count) 首音频、\(videoItems.count) 个视频。",
      "audioItems": audioItems,
      "videoItems": videoItems,
    ]
    finish(result, value: payload)
  }

  private func deleteImportedSong(arguments: Any?) -> [String: Any] {
    let unavailable = ["status": "failed", "message": "导入的歌曲文件不存在或位置已变化。"]
    guard let values = arguments as? [String: Any], values["type"] as? String == "delete",
          let ids = values["mediaIds"] as? [String], ids.count == 1, let id = ids.first,
          let path = values["expectedPath"] as? String else { return unavailable }
    let directory = mediaDirectory
    do {
      let files = try FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles]
      )
      guard let file = files.first(where: {
        $0.path == path && Self.audioExtensions.contains($0.pathExtension.lowercased()) &&
          "ios-audio-\(stableKey($0.lastPathComponent))" == id
      }) else { return unavailable }
      let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard info.isRegularFile == true, info.isSymbolicLink == false,
            file.resolvingSymlinksInPath().deletingLastPathComponent().path ==
              directory.resolvingSymlinksInPath().path else { return unavailable }
      guard unlink(file.path) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      return ["status": "completed", "message": "已永久删除忆光中的歌曲副本。", "affectedMediaIds": [id]]
    } catch {
      return ["status": "failed", "message": "无法删除歌曲文件：\(error.localizedDescription)"]
    }
  }

  private func makeItem(url: URL, kind: String) -> [String: Any]? {
    let asset = AVURLAsset(url: url)
    let values = try? url.resourceValues(forKeys: [
      .fileSizeKey, .contentModificationDateKey, .creationDateKey,
    ])
    let durationSeconds = CMTimeGetSeconds(asset.duration)
    let durationMs = durationSeconds.isFinite && durationSeconds > 0
      ? Int64(durationSeconds * 1000) : 0
    let date = values?.creationDate ?? values?.contentModificationDate ?? Date()
    var item: [String: Any] = [
      "id": "ios-\(kind)-\(stableKey(url.lastPathComponent))",
      "kind": kind,
      "title": metadataString(asset, key: .commonKeyTitle)
        ?? url.deletingPathExtension().lastPathComponent,
      "artist": metadataString(asset, key: .commonKeyArtist) ?? "未知艺术家",
      "album": metadataString(asset, key: .commonKeyAlbumName) ?? "未知专辑",
      "durationMs": durationMs,
      "path": url.path,
      "folder": url.deletingLastPathComponent().path,
      "addedAtMs": Int64(date.timeIntervalSince1970 * 1000),
      "sizeBytes": Int64(values?.fileSize ?? 0),
      "format": url.pathExtension.uppercased(),
      "sourceId": Self.sourceID,
      "relativePath": url.lastPathComponent,
      "availability": "available",
    ]
    if kind == "video", let resolution = videoResolution(asset) {
      item["resolution"] = resolution
    }
    let base = url.deletingPathExtension()
    item["lyricsText"] = readTextSidecar(base: base, extensions: ["lrc"])
    item["subtitleText"] = readTextSidecar(base: base, extensions: ["srt"])
    item["assSubtitleText"] = readTextSidecar(base: base, extensions: ["ass", "ssa"])
    return item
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

  private func stableKey(_ value: String) -> String {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in Data(value.utf8) {
      hash ^= UInt64(byte)
      hash = hash &* 0x100000001b3
    }
    return String(hash, radix: 16)
  }

  // MARK: - 封面与首帧

  private func loadArtwork(arguments: Any?, result: @escaping FlutterResult) {
    let values = arguments as? [String: Any] ?? [:]
    let mediaId = values["mediaId"] as? String ?? ""
    guard let url = url(forMediaId: mediaId) else {
      finish(result, value: nil)
      return
    }
    let asset = AVURLAsset(url: url)
    let artworkKey: AVMetadataKey = .commonKeyArtwork
    for item in AVMetadataItem.metadataItems(
      from: asset.commonMetadata,
      withKey: artworkKey,
      keySpace: .common
    ) {
      if let data = item.dataValue {
        finish(result, value: FlutterStandardTypedData(bytes: data))
        return
      }
    }
    finish(result, value: nil)
  }

  private func loadVideoFrame(arguments: Any?, result: @escaping FlutterResult) {
    let values = arguments as? [String: Any] ?? [:]
    let mediaId = values["mediaId"] as? String ?? ""
    guard let url = url(forMediaId: mediaId) else {
      finish(result, value: nil)
      return
    }
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 480, height: 480)
    guard let image = try? generator.copyCGImage(at: .zero, actualTime: nil),
          let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.8) else {
      finish(result, value: nil)
      return
    }
    finish(result, value: FlutterStandardTypedData(bytes: data))
  }

  /// 由媒体 ID 反查文件：ID 后缀是文件名的稳定摘要，避免路径随沙盒迁移失效。
  private func url(forMediaId mediaId: String) -> URL? {
    guard mediaId.hasPrefix("ios-") else { return nil }
    let key = String(mediaId.split(separator: "-").last ?? "")
    let files = (try? FileManager.default.contentsOfDirectory(
      at: mediaDirectory,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    )) ?? []
    return files.first { stableKey($0.lastPathComponent) == key }
  }

  // MARK: - 辅助

  private func finish(_ result: @escaping FlutterResult, value: Any?) {
    DispatchQueue.main.async {
      result(value)
    }
  }
}
