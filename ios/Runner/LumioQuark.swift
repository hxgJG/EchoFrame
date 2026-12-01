import AVFoundation
import WebKit
#if os(iOS)
import Flutter
import UIKit
#else
import FlutterMacOS
#endif

final class LumioQuark: NSObject, WKNavigationDelegate, WKUIDelegate {
  private static let sharePath = #"^/s/[A-Za-z0-9_-]+/?$"#
  private static let pageHosts: Set<String> = ["pan.quark.cn", "uop.quark.cn", "account.quark.cn"]
  fileprivate static let audioExtensions: Set<String> = ["mp3", "flac", "m4a", "aac", "wav", "ogg", "opus", "aiff", "alac"]
  fileprivate static let maxBytes: Int64 = 256 * 1024 * 1024
  private var webView: WKWebView?
  private var result: FlutterResult?
  private var allowsDownload = false
  private var downloadHandler: AnyObject?
  #if os(iOS)
  private weak var panel: UIViewController?
  #else
  private var panel: NSWindow?
  #endif

  static func register(_ messenger: FlutterBinaryMessenger) {
    LumioQuark().bind(messenger)
  }

  private func bind(_ messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "lumio/quark", binaryMessenger: messenger)
      .setMethodCallHandler { [self] call, reply in
        guard let arguments = call.arguments as? [String: Any],
              let raw = arguments["url"] as? String, let url = URL(string: raw),
              url.host == "pan.quark.cn", Self.trustedPage(url),
              url.path == "/" || url.path.range(of: Self.sharePath, options: .regularExpression) != nil else {
          reply(FlutterError(code: "invalidUrl", message: "夸克链接无效。", details: nil))
          return
        }
        switch call.method {
        #if os(iOS)
        case "openShare":
          UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { reply($0) }
        #endif
        case "openWeb": open(url, reply: reply)
        default: reply(FlutterMethodNotImplemented)
        }
      }
  }

  private static func trustedPage(_ url: URL) -> Bool {
    url.scheme == "https" && url.user == nil && url.port == nil && pageHosts.contains(url.host ?? "")
  }

  private func open(_ url: URL, reply: @escaping FlutterResult) {
    guard result == nil else {
      reply(FlutterError(code: "busy", message: "夸克窗口已打开。", details: nil))
      return
    }
    let web = WKWebView(frame: .zero)
    web.navigationDelegate = self
    web.uiDelegate = self
    #if os(iOS)
    guard let presenter = LumioAppPaths.topViewController() else {
      reply(FlutterError(code: "unavailable", message: "无法打开夸克窗口。", details: nil))
      return
    }
    let controller = UIViewController()
    controller.view = web
    controller.title = "夸克网盘"
    controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .close, target: self, action: #selector(close)
    )
    let navigation = UINavigationController(rootViewController: controller)
    navigation.modalPresentationStyle = .fullScreen
    panel = controller
    presenter.present(navigation, animated: true)
    #else
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 860, height: 650),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    window.title = "夸克网盘"
    window.isReleasedWhenClosed = false
    window.contentView = web
    window.delegate = self
    window.center()
    window.makeKeyAndOrderFront(nil)
    panel = window
    #endif
    result = reply
    webView = web
    allowsDownload = url.path != "/"
    web.load(URLRequest(url: url))
  }

  @objc private func close() { finish(nil) }

  private func setTitle(_ title: String) { panel?.title = title }

  private func finish(_ value: [String: Any]?) {
    guard let reply = result else { return }
    result = nil
    if #available(iOS 14.5, macOS 11.3, *) {
      (downloadHandler as? QuarkDownload)?.cancel()
    }
    downloadHandler = nil
    webView?.stopLoading()
    webView = nil
    #if os(iOS)
    let navigation = panel?.navigationController
    panel = nil
    if let navigation {
      navigation.dismiss(animated: true) { reply(value) }
    } else {
      reply(value)
    }
    #else
    let window = panel
    panel = nil
    window?.delegate = nil
    window?.close()
    reply(value)
    #endif
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = action.request.url, Self.trustedPage(url) { webView.load(action.request) }
    return nil
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    if action.targetFrame?.isMainFrame == false {
      decisionHandler(action.request.url?.scheme == "https" ? .allow : .cancel)
      return
    }
    if let url = action.request.url, Self.trustedPage(url) {
      if #available(iOS 14.5, macOS 11.3, *), allowsDownload, action.shouldPerformDownload {
        decisionHandler(.download)
      } else {
        decisionHandler(.allow)
      }
    } else if #available(iOS 14.5, macOS 11.3, *), allowsDownload,
              let url = action.request.url, QuarkDownload.trustedFile(url),
              action.shouldPerformDownload || Self.audioExtensions.contains(url.pathExtension.lowercased()) {
      decisionHandler(.download)
    } else {
      decisionHandler(.cancel)
    }
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
    let attachment = disposition?.lowercased().hasPrefix("attachment") == true
    if response.isForMainFrame && (attachment || !response.canShowMIMEType) {
      if #available(iOS 14.5, macOS 11.3, *), allowsDownload,
         let url = response.response.url, QuarkDownload.trustedFile(url) {
        decisionHandler(.download)
      } else {
        setTitle("当前页面无法下载此文件")
        decisionHandler(.cancel)
      }
    } else {
      decisionHandler(.allow)
    }
  }

  @available(iOS 14.5, macOS 11.3, *)
  func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
    beginDownload(download)
  }

  @available(iOS 14.5, macOS 11.3, *)
  func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
    beginDownload(download)
  }

  @available(iOS 14.5, macOS 11.3, *)
  private func beginDownload(_ download: WKDownload) {
    guard downloadHandler == nil else { download.cancel { _ in }; return }
    setTitle("正在下载音频…")
    let handler = QuarkDownload(download) { [weak self] file in
      guard let self else { return }
      self.downloadHandler = nil
      if let file { self.finish(file) } else { self.setTitle("下载失败，请选择可下载的音频文件") }
    }
    downloadHandler = handler
    download.delegate = handler
  }
}

#if os(macOS)
extension LumioQuark: NSWindowDelegate {
  func windowWillClose(_ notification: Notification) {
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
      if progress.completedUnitCount > LumioQuark.maxBytes {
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
    guard !done, LumioQuark.audioExtensions.contains(ext),
          response.url.map(Self.trustedFile) == true,
          (response as? HTTPURLResponse)?.statusCode == 200,
          response.expectedContentLength <= LumioQuark.maxBytes else {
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
        guard size > 0, size <= LumioQuark.maxBytes, duration.isFinite, duration > 0,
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
