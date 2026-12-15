import AVFoundation
import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

/// 智能体附件选择：图片、歌词与音视频文件共用一个面板。
///
/// 图片和歌词直接回传字节（有大小上限）；音视频复制到应用临时目录再回传路径，
/// 避免沙盒里的安全作用域在 Dart 侧失效。
final class LumioAttachmentPlugin: NSObject, FlutterPlugin {
  private weak var window: NSWindow?
  private let queue = DispatchQueue(label: "com.hxg.lumio.attachments")
  private var presenting = false

  private static let imageLimit = 20 * 1024 * 1024
  private static let lyricsLimit = 8 * 1024 * 1024
  private static let mediaLimit = 512 * 1024 * 1024
  private static let mediaExtensions: Set<String> = [
    "mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "ogg", "opus", "wma",
    "mp4", "m4v", "mov", "mkv", "webm", "avi", "flv", "ts", "mpg", "mpeg",
  ]
  private static let lyricsExtensions: Set<String> = ["lrc", "txt"]

  static func register(with registrar: FlutterPluginRegistrar) {}

  init(registrar: FlutterPluginRegistrar, window: NSWindow?) {
    self.window = window
    super.init()
    let channel = FlutterMethodChannel(
      name: "lumio/attachments", binaryMessenger: registrar.messenger)
    registrar.addMethodCallDelegate(self, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "pick" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard !presenting else {
      result(FlutterError(code: "busy", message: "请先完成当前的文件选择。", details: nil))
      return
    }
    let imagesOnly = (call.arguments as? [String: Any])?["mode"] as? String == "image"
    presenting = true
    let panel = NSOpenPanel()
    panel.title = imagesOnly ? "选择图片" : "选择文件"
    panel.message = imagesOnly
      ? "图片可设为当前歌曲封面，或交给已接入的模型识别。"
      : "支持音频、视频、LRC/TXT 歌词和其他文件。"
    panel.prompt = "选择"
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = true
    panel.resolvesAliases = true
    if imagesOnly {
      panel.allowedContentTypes = [.image]
    } else {
      var types: [UTType] = [.audio, .movie, .image, .plainText]
      for name in ["lrc", "flac", "mkv", "opus"] {
        if let type = UTType(filenameExtension: name) { types.append(type) }
      }
      panel.allowedContentTypes = types
    }
    let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
      guard let self else { return }
      self.presenting = false
      guard response == .OK else {
        result([])
        return
      }
      let urls = panel.urls
      self.queue.async {
        let items = urls.map { self.describe($0) }
        DispatchQueue.main.async { result(items) }
      }
    }
    if let window {
      panel.beginSheetModal(for: window, completionHandler: completion)
    } else {
      DispatchQueue.main.async { completion(panel.runModal()) }
    }
  }

  private func describe(_ url: URL) -> [String: Any] {
    let name = url.lastPathComponent
    let fileExtension = url.pathExtension.lowercased()
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    if Self.mediaExtensions.contains(fileExtension) {
      return copyMedia(url, name: name, fileExtension: fileExtension)
    }
    let limit = Self.lyricsExtensions.contains(fileExtension)
      ? Self.lyricsLimit : Self.imageLimit
    do {
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      guard !data.isEmpty, data.count <= limit else {
        return ["name": name, "kind": "rejected", "message": "文件为空或超过 20 MiB。"]
      }
      return [
        "name": name,
        "kind": Self.lyricsExtensions.contains(fileExtension) ? "lyrics" : "image",
        "extension": fileExtension,
        "bytes": FlutterStandardTypedData(bytes: data),
      ]
    } catch {
      return ["name": name, "kind": "rejected", "message": "无法读取：\(error.localizedDescription)"]
    }
  }

  private func copyMedia(_ url: URL, name: String, fileExtension: String) -> [String: Any] {
    do {
      let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
      guard size > 0, size <= Self.mediaLimit else {
        return ["name": name, "kind": "rejected", "message": "音视频为空或超过 512 MiB。"]
      }
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("lumio-attachments", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let target = directory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension(fileExtension)
      try FileManager.default.copyItem(at: url, to: target)
      let asset = AVURLAsset(url: target)
      let seconds = CMTimeGetSeconds(asset.duration)
      let durationMs = seconds.isFinite && seconds > 0 ? Int(seconds * 1000) : 0
      return [
        "name": name,
        "kind": "media",
        "extension": fileExtension,
        "path": target.path,
        "durationMs": durationMs,
        "bytes": FlutterStandardTypedData(bytes: Data()),  // 仅占位，媒体不随消息上传
      ]
    } catch {
      return ["name": name, "kind": "rejected", "message": "无法复制：\(error.localizedDescription)"]
    }
  }
}