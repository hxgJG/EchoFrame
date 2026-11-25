import AVFoundation
import Flutter
import MediaPlayer
import UIKit

/// 使用 AVPlayer 解码本地媒体，并向 Flutter 和系统媒体控制同步状态。
final class LumioPlaybackPlugin: NSObject, FlutterPlugin, FlutterTexture {
  private let channel: FlutterMethodChannel
  private let textures: FlutterTextureRegistry
  private let player = AVPlayer()
  private var textureId: Int64 = -1
  private var videoOutput: AVPlayerItemVideoOutput?
  private var displayLink: CADisplayLink?
  private var currentMetadata: [String: Any] = [:]
  private var endObserver: NSObjectProtocol?
  private var statusObservation: NSKeyValueObservation?
  private var timeControlObservation: NSKeyValueObservation?
  private let pixelBufferLock = NSLock()
  private var latestPixelBuffer: CVPixelBuffer?
  private var remoteTargets: [(MPRemoteCommand, Any)] = []
  private var preferredRate: Float = 1
  private var lastReportedSize: CGSize = .zero

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = LumioPlaybackPlugin(
      messenger: registrar.messenger(),
      textures: registrar.textures()
    )
    registrar.addMethodCallDelegate(instance, channel: instance.channel)
  }

  init(messenger: FlutterBinaryMessenger, textures: FlutterTextureRegistry) {
    self.textures = textures
    channel = FlutterMethodChannel(name: "lumio/playback", binaryMessenger: messenger)
    super.init()
    configureRemoteCommands()
    timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.updateNowPlaying()
        if self.player.timeControlStatus == .playing {
          self.startDisplayLink()
        } else {
          self.stopDisplayLink()
        }
      }
    }
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleInterruption(_:)),
      name: AVAudioSession.interruptionNotification,
      object: nil
    )
  }

  deinit {
    stopDisplayLink()
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
    }
    statusObservation?.invalidate()
    timeControlObservation?.invalidate()
    NotificationCenter.default.removeObserver(self)
    for (command, target) in remoteTargets {
      command.removeTarget(target)
    }
    if textureId >= 0 {
      textures.unregisterTexture(textureId)
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "play":
      guard let values = call.arguments as? [String: Any],
            let path = values["path"] as? String else {
        result(FlutterError(code: "invalidArguments", message: "缺少媒体路径。", details: nil))
        return
      }
      startPlayback(path: path, values: values, result: result)
    case "pause":
      player.pause()
      updateNowPlaying()
      result(nil)
    case "resume":
      guard player.currentItem != nil else {
        result(FlutterError(code: "missingMedia", message: "当前没有已加载的媒体。", details: nil))
        return
      }
      do {
        try activateAudioSession()
        if let item = player.currentItem, item.duration.seconds.isFinite,
           item.duration.seconds > 0, player.currentTime() >= item.duration {
          player.seek(to: .zero)
        }
        player.playImmediately(atRate: preferredRate)
        updateNowPlaying()
        result(nil)
      } catch {
        result(audioSessionError(error))
      }
    case "stop":
      resetPlayer()
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      result(nil)
    case "seek":
      let positionMs = (call.arguments as? [String: Any])?["positionMs"] as? NSNumber
      let target = CMTime(
        seconds: max(0, (positionMs?.doubleValue ?? 0) / 1000),
        preferredTimescale: 600
      )
      player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
        guard finished else { return }
        DispatchQueue.main.async { [weak self] in
          self?.updateNowPlaying()
          self?.step()
        }
      }
      result(nil)
    case "position":
      let seconds = CMTimeGetSeconds(player.currentTime())
      result(seconds.isFinite ? Int(seconds * 1000) : 0)
    case "setSpeed":
      let speed = (call.arguments as? [String: Any])?["speed"] as? NSNumber
      preferredRate = Float(max(0.5, min(2.0, speed?.doubleValue ?? 1)))
      if player.timeControlStatus == .playing {
        player.rate = preferredRate
      }
      updateNowPlaying()
      result(nil)
    case "setVolumeScale":
      let scale = (call.arguments as? [String: Any])?["scale"] as? NSNumber
      player.volume = Float(max(0, min(1, scale?.doubleValue ?? 1)))
      result(nil)
    case "share":
      guard let item = call.arguments as? [String: Any] else {
        result(FlutterError(code: "invalidShare", message: "缺少要分享的媒体信息。", details: nil))
        return
      }
      shareMedia([item], result: result)
    case "shareMany":
      guard let items = (call.arguments as? [String: Any])?["items"] as? [[String: Any]] else {
        result(FlutterError(code: "invalidShare", message: "缺少要分享的媒体信息。", details: nil))
        return
      }
      shareMedia(items, result: result)
    case "setEqualizerPreset", "setCrossfadeDuration", "setShuffleEnabled",
         "setRepeatMode", "setShuffleWeights", "setVideoFullscreen",
         "adjustBrightness", "adjustVolume":
      // iOS 尚未接入均衡器、淡入淡出与亮度调节。
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func shareMedia(_ items: [[String: Any]], result: @escaping FlutterResult) {
    let root = LumioAppPaths.mediaDirectory.resolvingSymlinksInPath().standardizedFileURL
    var urls: [URL] = []
    for item in items {
      guard let path = item["path"] as? String, path.hasPrefix("/"), !path.contains("\0") else {
        result(FlutterError(code: "unavailableShareFile", message: "选中的媒体尚未关联本机文件。", details: nil))
        return
      }
      let file = URL(fileURLWithPath: path)
      let resolved = file.resolvingSymlinksInPath().standardizedFileURL
      let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard resolved.deletingLastPathComponent().path == root.path,
            values?.isRegularFile == true, values?.isSymbolicLink != true,
            FileManager.default.isReadableFile(atPath: resolved.path) else {
        result(FlutterError(code: "unavailableShareFile", message: "选中的媒体文件无法读取，请检查后重试。", details: nil))
        return
      }
      urls.append(resolved)
    }
    guard !urls.isEmpty else {
      result(FlutterError(code: "invalidShare", message: "请选择要分享的媒体。", details: nil))
      return
    }
    guard let presenter = LumioAppPaths.topViewController(),
          let view = presenter.viewIfLoaded, view.window != nil,
          !presenter.isBeingPresented, !presenter.isBeingDismissed,
          !(presenter is UIActivityViewController), !(presenter is UIDocumentPickerViewController) else {
      result(FlutterError(code: "shareUnavailable", message: "暂时无法打开分享面板，请稍后重试。", details: nil))
      return
    }
    let sheet = UIActivityViewController(activityItems: urls, applicationActivities: nil)
    if let popover = sheet.popoverPresentationController {
      popover.sourceView = view
      popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
      popover.permittedArrowDirections = []
    }
    sheet.completionWithItemsHandler = { _, _, _, error in
      if let error {
        result(FlutterError(code: "shareFailed", message: error.localizedDescription, details: nil))
      } else {
        result(nil)
      }
    }
    presenter.present(sheet, animated: true)
  }

  // MARK: - 播放

  private func startPlayback(path: String, values: [String: Any], result: @escaping FlutterResult) {
    let url = URL(fileURLWithPath: path)
    resetPlayer()
    guard FileManager.default.fileExists(atPath: url.path) else {
      result(FlutterError(code: "missingFile", message: "媒体文件不存在或已被移动。", details: nil))
      return
    }
    do {
      try activateAudioSession()
    } catch {
      result(audioSessionError(error))
      return
    }
    currentMetadata = values
    let item = AVPlayerItem(url: url)
    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self, weak item] _ in
      guard let self, let item, self.player.currentItem === item else { return }
      self.updateNowPlaying()
      self.channel.invokeMethod("completed", arguments: ["mediaId": values["mediaId"] as? String ?? ""])
    }
    statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
      guard item.status == .failed else { return }
      DispatchQueue.main.async { [weak self, weak item] in
        guard let self, let item, self.player.currentItem === item else { return }
        self.resetPlayer()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        self.channel.invokeMethod("error", arguments: [
          "mediaId": values["mediaId"] as? String ?? "",
          "message": item.error?.localizedDescription ?? "播放失败。",
        ])
      }
    }
    player.replaceCurrentItem(with: item)
    let positionMs = (values["positionMs"] as? NSNumber)?.doubleValue ?? 0
    if positionMs > 0 {
      player.seek(to: CMTime(seconds: positionMs / 1000, preferredTimescale: 600))
    }
    let isVideo = (values["kind"] as? String) == "video"
    var payload: [String: Any] = [:]
    if isVideo {
      attachVideoOutput(to: item)
      payload["textureId"] = textureId
    }
    player.playImmediately(atRate: preferredRate)
    updateNowPlaying()
    result(payload)
  }

  // MARK: - 视频纹理

  private func attachVideoOutput(to item: AVPlayerItem) {
    if textureId < 0 {
      textureId = textures.register(self)
    }
    let attributes: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
      kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
    ]
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attributes)
    item.add(output)
    videoOutput = output
    setPixelBuffer(nil)
    lastReportedSize = .zero
    channel.invokeMethod("videoTextureChanged", arguments: ["textureId": textureId])
    reportVideoSize(item)
  }

  private func reportVideoSize(_ item: AVPlayerItem) {
    let size = item.presentationSize
    guard size.width > 0, size.height > 0, size != lastReportedSize else { return }
    lastReportedSize = size
    channel.invokeMethod("videoSizeChanged", arguments: [
      "mediaId": currentMetadata["mediaId"] as? String ?? "",
      "aspectRatio": Double(size.width / size.height),
    ])
  }

  private func releaseVideoOutput() {
    if let videoOutput, let item = player.currentItem {
      item.remove(videoOutput)
    }
    videoOutput = nil
    setPixelBuffer(nil)
  }

  private func startDisplayLink() {
    guard videoOutput != nil, displayLink == nil else { return }
    let link = CADisplayLink(target: self, selector: #selector(step))
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  private func stopDisplayLink() {
    displayLink?.invalidate()
    displayLink = nil
  }

  @objc private func step() {
    guard let output = videoOutput, UIApplication.shared.applicationState != .background else { return }
    let time = player.currentTime()
    if output.hasNewPixelBuffer(forItemTime: time),
       let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
      setPixelBuffer(buffer)
      textures.textureFrameAvailable(textureId)
      if let item = player.currentItem {
        reportVideoSize(item)
      }
    }
  }

  private func setPixelBuffer(_ buffer: CVPixelBuffer?) {
    pixelBufferLock.lock()
    defer { pixelBufferLock.unlock() }
    latestPixelBuffer = buffer
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    pixelBufferLock.lock()
    defer { pixelBufferLock.unlock() }
    guard let buffer = latestPixelBuffer else { return nil }
    return Unmanaged.passRetained(buffer)
  }

  // MARK: - 音频会话

  private func activateAudioSession() throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playback, mode: .default)
    try session.setActive(true)
  }

  private func audioSessionError(_ error: Error) -> FlutterError {
    FlutterError(code: "audioSession", message: "无法启动音频会话：\(error.localizedDescription)", details: nil)
  }

  @objc private func handleInterruption(_ notification: Notification) {
    guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
    let options = AVAudioSession.InterruptionOptions(
      rawValue: notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
    )
    DispatchQueue.main.async { [weak self] in
      guard let self, self.player.currentItem != nil else { return }
      switch type {
      case .began:
        self.player.pause()
        self.updateNowPlaying()
        self.channel.invokeMethod("interruptionBegan", arguments: ["mayResume": true])
      case .ended:
        self.channel.invokeMethod("interruptionEnded", arguments: ["mayResume": options.contains(.shouldResume)])
      @unknown default:
        break
      }
    }
  }

  private func resetPlayer() {
    stopDisplayLink()
    statusObservation?.invalidate()
    statusObservation = nil
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    player.pause()
    releaseVideoOutput()
    player.replaceCurrentItem(with: nil)
    currentMetadata.removeAll()
    updateNowPlaying()
  }

  // MARK: - 系统媒体控制

  private func configureRemoteCommands() {
    let center = MPRemoteCommandCenter.shared()
    let commands: [(MPRemoteCommand, String)] = [
      (center.playCommand, "play"),
      (center.pauseCommand, "pause"),
      (center.togglePlayPauseCommand, "toggle"),
      (center.nextTrackCommand, "next"),
      (center.previousTrackCommand, "previous"),
    ]
    for (command, method) in commands {
      command.isEnabled = false
      let target = command.addTarget { [weak self] _ in
        guard self != nil else { return .noActionableNowPlayingItem }
        DispatchQueue.main.async { [weak self] in
          guard let self, self.currentMetadata["kind"] as? String == "audio",
                self.player.currentItem != nil else { return }
          if method == "pause" {
            self.player.pause()
            self.updateNowPlaying()
          }
          self.channel.invokeMethod(method, arguments: nil)
        }
        return .success
      }
      remoteTargets.append((command, target))
    }
  }

  private func updateNowPlaying() {
    let center = MPNowPlayingInfoCenter.default()
    let hasAudio = currentMetadata["kind"] as? String == "audio" && player.currentItem != nil
    for (command, _) in remoteTargets where command.isEnabled != hasAudio {
      command.isEnabled = hasAudio
    }
    guard hasAudio else {
      center.nowPlayingInfo = nil
      return
    }
    let elapsed = player.currentTime().seconds
    let duration = (currentMetadata["durationMs"] as? NSNumber)?.doubleValue ?? 0
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: currentMetadata["title"] as? String ?? "",
      MPMediaItemPropertyArtist: currentMetadata["artist"] as? String ?? "",
      MPMediaItemPropertyAlbumTitle: currentMetadata["album"] as? String ?? "",
      MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed.isFinite ? max(0, elapsed) : 0,
      MPNowPlayingInfoPropertyPlaybackRate: player.timeControlStatus == .playing ? player.rate : 0,
    ]
    if duration > 0 {
      info[MPMediaItemPropertyPlaybackDuration] = duration / 1000
    }
    center.nowPlayingInfo = info
  }
}
