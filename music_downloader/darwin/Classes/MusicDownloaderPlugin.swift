import AVFoundation
import WebKit
#if os(iOS)
import Flutter
import UIKit
#else
import Cocoa
import FlutterMacOS
#endif

public final class MusicDownloaderPlugin: NSObject, FlutterPlugin, WKNavigationDelegate, WKUIDelegate {
  private static let sharePath = #"^/s/[A-Za-z0-9]+/?$"#
  private static let pageHosts: Set<String> = ["pan.quark.cn", "uop.quark.cn", "account.quark.cn"]
  fileprivate static let audioExtensions: Set<String> = ["mp3", "flac", "m4a", "aac", "wav", "ogg", "opus", "aiff", "alac"]
  fileprivate static let maxBytes: Int64 = 256 * 1024 * 1024
  private var webView: WKWebView?
  private var result: FlutterResult?
  private var downloadHandler: AnyObject?
  private var probe: Timer?
  private var deadline: TimeInterval = 0
  private var evaluating = false
  private var clicked = false
  private var attemptedLogin = false
  private var returnedToShare = false
  #if os(iOS)
  private var panel: UINavigationController?
  #else
  private var panel: NSWindow?
  #endif

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
    MusicDownloaderPlugin().bind(registrar.messenger())
    #else
    MusicDownloaderPlugin().bind(registrar.messenger)
    #endif
  }

  private func bind(_ messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "music_downloader/quark", binaryMessenger: messenger)
      .setMethodCallHandler { [self] call, reply in
        guard call.method == "download" else { reply(FlutterMethodNotImplemented); return }
        guard let arguments = call.arguments as? [String: Any],
              let raw = arguments["url"] as? String, let url = URL(string: raw),
              url.host == "pan.quark.cn", Self.trustedPage(url),
              url.path.range(of: Self.sharePath, options: .regularExpression) != nil,
              let script = arguments["script"] as? String, !script.isEmpty else {
          reply(FlutterError(code: "invalidRequest", message: "夸克下载请求无效。", details: nil))
          return
        }
        start(url, script: script, reply: reply)
      }
  }

  private static func trustedPage(_ url: URL) -> Bool {
    url.scheme == "https" && url.user == nil && url.port == nil && pageHosts.contains(url.host ?? "")
  }

  private func start(_ url: URL, script: String, reply: @escaping FlutterResult) {
    guard result == nil else {
      reply(FlutterError(code: "busy", message: "已有歌曲正在下载。", details: nil))
      return
    }
    guard #available(iOS 14.5, macOS 11.3, *) else {
      reply(FlutterError(code: "unsupported", message: "当前系统版本不支持夸克下载。", details: nil))
      return
    }
    let configuration = WKWebViewConfiguration()
    #if os(iOS)
    configuration.defaultWebpagePreferences.preferredContentMode = .desktop
    let frame = UIScreen.main.bounds
    #else
    let frame = NSRect(x: 0, y: 0, width: 860, height: 650)
    #endif
    let web = WKWebView(frame: frame, configuration: configuration)
    web.navigationDelegate = self
    web.uiDelegate = self
    let path = url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
    result = reply
    webView = web
    evaluating = false
    clicked = false
    attemptedLogin = false
    returnedToShare = false
    waitFor(20)
    probe = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self, weak web] _ in
      if let web { self?.inspectPage(web, url: url, script: script, path: path) }
    }
    web.load(URLRequest(url: url))
  }

  private func waitFor(_ seconds: TimeInterval) {
    deadline = ProcessInfo.processInfo.systemUptime + seconds
  }

  private func inspectPage(_ web: WKWebView, url: URL, script: String, path: String) {
    guard webView === web else { return }
    if ProcessInfo.processInfo.systemUptime >= deadline {
      let message: String
      if downloadHandler != nil { message = "下载音频超时，请重试。" }
      else if panel != nil { message = "夸克登录超时，请重试。" }
      else if clicked { message = "夸克未返回音频下载，请重试。" }
      else { message = "未找到夸克分享的下载入口，请重试。" }
      fail("timeout", message)
      return
    }
    guard downloadHandler == nil, !evaluating, web.url.map(Self.trustedPage) == true else { return }
    evaluating = true
    // The validated path contains only slashes and ASCII alphanumerics.
    web.evaluateJavaScript("\(script)('\(path)', \(!clicked))") { [weak self, weak web] status, _ in
      guard let self, let web, self.webView === web else { return }
      self.evaluating = false
      guard self.downloadHandler == nil else { return }
      switch status as? String {
      case "login": self.showLogin(web)
      case "clicked":
        self.clicked = true
        self.hideLogin()
        self.waitFor(25)
      case "home" where self.panel != nil && !self.returnedToShare:
        self.returnedToShare = true
        web.load(URLRequest(url: url))
      case "expired": self.fail("expired", "夸克分享已失效或文件已移除。")
      case "ambiguous": self.fail("ambiguous", "夸克分享中没有唯一的 MP3 文件。")
      case "client": self.fail("clientRequired", "该分享需要在夸克客户端处理。")
      default: break
      }
    }
  }

  private func showLogin(_ web: WKWebView) {
    guard panel == nil else { return }
    guard !attemptedLogin else { fail("loginRequired", "夸克登录未生效，请重试。"); return }
    #if os(iOS)
    guard let presenter = Self.topViewController() else {
      fail("unavailable", "无法打开夸克登录窗口。")
      return
    }
    let controller = UIViewController()
    controller.view = web
    controller.title = "登录夸克网盘"
    controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .close, target: self, action: #selector(close)
    )
    let navigation = UINavigationController(rootViewController: controller)
    navigation.modalPresentationStyle = .fullScreen
    panel = navigation
    presenter.present(navigation, animated: true)
    #else
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 860, height: 650),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    window.title = "登录夸克网盘"
    window.isReleasedWhenClosed = false
    window.contentView = web
    window.delegate = self
    window.center()
    panel = window
    window.makeKeyAndOrderFront(nil)
    #endif
    attemptedLogin = true
    clicked = false
    waitFor(300)
  }

  #if os(iOS)
  private static func topViewController() -> UIViewController? {
    let application = UIApplication.shared
    guard application.applicationState != .background else { return nil }
    let keyWindow = application.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    let window = keyWindow ?? (application.delegate?.window ?? nil)
    var controller = window?.rootViewController
    while let presented = controller?.presentedViewController {
      controller = presented
    }
    return controller
  }
  #endif

  @objc private func close() { finish(nil) }

  private func hideLogin() {
    let window = panel
    panel = nil
    #if os(iOS)
    window?.dismiss(animated: true)
    #else
    window?.delegate = nil
    window?.close()
    #endif
  }

  private func fail(_ code: String, _ message: String) {
    finish(FlutterError(code: code, message: message, details: nil))
  }

  private func finish(_ value: Any?) {
    guard let reply = result else { return }
    result = nil
    probe?.invalidate()
    probe = nil
    if #available(iOS 14.5, macOS 11.3, *) {
      (downloadHandler as? QuarkDownload)?.cancel()
    }
    downloadHandler = nil
    webView?.navigationDelegate = nil
    webView?.uiDelegate = nil
    webView?.stopLoading()
    webView = nil
    hideLogin()
    reply(value)
  }

  public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = action.request.url, Self.trustedPage(url) { webView.load(action.request) }
    return nil
  }

  public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    if action.targetFrame?.isMainFrame == false {
      decisionHandler(action.request.url?.scheme == "https" ? .allow : .cancel)
      return
    }
    if let url = action.request.url, Self.trustedPage(url) {
      if #available(iOS 14.5, macOS 11.3, *), action.shouldPerformDownload {
        decisionHandler(.download)
      } else {
        decisionHandler(.allow)
      }
    } else if #available(iOS 14.5, macOS 11.3, *),
              let url = action.request.url, QuarkDownload.trustedFile(url),
              action.shouldPerformDownload || Self.audioExtensions.contains(url.pathExtension.lowercased()) {
      decisionHandler(.download)
    } else {
      decisionHandler(.cancel)
    }
  }

  public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
    let attachment = disposition?.lowercased().hasPrefix("attachment") == true
    if response.isForMainFrame && (attachment || !response.canShowMIMEType) {
      if #available(iOS 14.5, macOS 11.3, *),
         let url = response.response.url, QuarkDownload.trustedFile(url) {
        decisionHandler(.download)
      } else {
        decisionHandler(.cancel)
        fail("invalidAudio", "夸克返回的文件无法作为音频下载。")
      }
    } else {
      decisionHandler(.allow)
    }
  }

  @available(iOS 14.5, macOS 11.3, *)
  public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
    beginDownload(download, from: webView)
  }

  @available(iOS 14.5, macOS 11.3, *)
  public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
    beginDownload(download, from: webView)
  }

  @available(iOS 14.5, macOS 11.3, *)
  private func beginDownload(_ download: WKDownload, from web: WKWebView) {
    guard webView === web, downloadHandler == nil, clicked || evaluating else {
      download.cancel { _ in }
      return
    }
    hideLogin()
    waitFor(300)
    let handler = QuarkDownload(download) { [weak self] file in
      guard let self else { return }
      self.downloadHandler = nil
      if let file { self.finish(file) }
      else { self.fail("downloadFailed", "下载或校验音频失败，请重试。") }
    }
    downloadHandler = handler
    download.delegate = handler
  }
}

#if os(macOS)
extension MusicDownloaderPlugin: NSWindowDelegate {
  public func windowWillClose(_ notification: Notification) {
    panel = nil
    close()
  }
}
#endif

@available(iOS 14.5, macOS 11.3, *)
private final class QuarkDownload: NSObject, WKDownloadDelegate {
  private let download: WKDownload
  private let completion: ([String: Any]?) -> Void
  private var destination: URL?
  private var progressObservation: NSKeyValueObservation?
  private var done = false

  init(_ download: WKDownload, completion: @escaping ([String: Any]?) -> Void) {
    self.download = download
    self.completion = completion
    super.init()
    progressObservation = download.progress.observe(\.completedUnitCount, options: [.new]) { [weak self] progress, _ in
      if progress.completedUnitCount > MusicDownloaderPlugin.maxBytes {
        DispatchQueue.main.async { self?.finish(nil, cancelDownload: true) }
      }
    }
  }

  static func trustedFile(_ url: URL) -> Bool {
    guard url.scheme == "https", url.user == nil, url.port == nil, let host = url.host else { return false }
    return [".quark.cn", ".uc.cn", ".alicdn.com", ".aliyuncs.com"].contains(where: { host.hasSuffix($0) })
  }

  func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                newRequest request: URLRequest, decisionHandler: @escaping (WKDownload.RedirectPolicy) -> Void) {
    decisionHandler(request.url.map(Self.trustedFile) == true ? .allow : .cancel)
  }

  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
    let ext = (suggestedFilename as NSString).pathExtension.lowercased()
    guard !done, MusicDownloaderPlugin.audioExtensions.contains(ext),
          response.url.map(Self.trustedFile) == true,
          (response as? HTTPURLResponse)?.statusCode == 200,
          response.expectedContentLength <= MusicDownloaderPlugin.maxBytes else {
      completionHandler(nil)
      finish(nil, cancelDownload: false)
      return
    }
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent("lumio-quark-\(UUID().uuidString).\(ext)")
    destination = path
    completionHandler(path)
  }

  func downloadDidFinish(_ download: WKDownload) {
    guard let file = destination, !done else { return }
    let asset = AVURLAsset(url: file)
    asset.loadValuesAsynchronously(forKeys: ["tracks", "duration"]) { [weak self] in
      DispatchQueue.main.async {
        guard let self, !self.done else { return }
        let duration = asset.duration.seconds
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0, size <= MusicDownloaderPlugin.maxBytes, duration.isFinite, duration > 0,
              duration < Double(Int64.max) / 1000,
              !asset.tracks(withMediaType: .audio).isEmpty, asset.tracks(withMediaType: .video).isEmpty else {
          self.finish(nil, cancelDownload: false)
          return
        }
        self.finish(["path": file.path, "extension": file.pathExtension, "durationMs": Int64(duration * 1000)],
                    cancelDownload: false)
      }
    }
  }

  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
    finish(nil, cancelDownload: false)
  }

  func cancel() { finish(nil, cancelDownload: true) }

  private func finish(_ value: [String: Any]?, cancelDownload: Bool) {
    guard !done else { return }
    done = true
    progressObservation = nil
    let file = destination
    destination = nil
    if cancelDownload {
      download.cancel { _ in if let file { try? FileManager.default.removeItem(at: file) } }
    } else if value == nil, let file {
      try? FileManager.default.removeItem(at: file)
    }
    completion(value)
  }
}
