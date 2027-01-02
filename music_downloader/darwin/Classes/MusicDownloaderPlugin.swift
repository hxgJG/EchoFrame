import AudioToolbox
import AVFoundation
import WebKit
#if os(iOS)
import Flutter
import UIKit
#else
import Cocoa
import FlutterMacOS
#endif

public final class MusicDownloaderPlugin: NSObject, FlutterPlugin, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
  private static let sharePath = #"^/s/[A-Za-z0-9]+/?$"#
  private static let songPath = #"^/music/[0-9]+/?$"#
  private static let songHosts: Set<String> = ["www.gequbao.com", "gequbao.com"]
  private static let pageHosts: Set<String> = ["pan.quark.cn", "uop.quark.cn", "account.quark.cn"]
  fileprivate static let audioExtensions: Set<String> = ["mp3", "flac", "m4a", "aac", "wav", "ogg", "opus", "aiff", "alac"]
  fileprivate static let maxBytes: Int64 = 256 * 1024 * 1024
  private static let loginTapHookScript = #"""
  (function () {
    if (window.__lumioLoginTapHooked) return;
    window.__lumioLoginTapHooked = true;
    function text(el) {
      return ((el.innerText || el.textContent || '') + ' ' +
        (el.getAttribute('aria-label') || '')).replace(/\s+/g, ' ').trim();
    }
    function isAppButton(el) {
      var value = text(el);
      if (!value || value.length > 60) return false;
      return /打开|客户端/.test(value) && /夸克|APP|客户端/i.test(value);
    }
    function findControl(target) {
      var el = target && target.nodeType === 1 ? target : target && target.parentElement;
      for (var depth = 0; depth < 4 && el; depth++) {
        if (el.matches && el.matches('a,button,[role="button"]') && isAppButton(el)) return el;
        if (el.matches && el.matches('div,span') &&
            text(el).length <= 30 && isAppButton(el)) return el;
        el = el.parentElement;
      }
      return null;
    }
    document.addEventListener('click', function (event) {
      var control = findControl(event.target);
      if (!control) return;
      event.preventDefault();
      event.stopPropagation();
      var href = control.getAttribute('href') || control.getAttribute('data-url') ||
        control.getAttribute('data-href') || control.getAttribute('data-scheme') || '';
      if (window.webkit && window.webkit.messageHandlers &&
          window.webkit.messageHandlers.lumioLogin) {
        window.webkit.messageHandlers.lumioLogin.postMessage(href);
      } else if (window.LumioLogin && window.LumioLogin.openApp) {
        window.LumioLogin.openApp(href);
      }
    }, true);
  })();
  """#
  #if os(iOS)
  private static let mobileUserAgent =
    "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
  #endif
  private var webView: WKWebView?
  private var songPage: URL?
  private var result: FlutterResult?
  private var directUrlOnly = false
  private var downloadHandler: AnyObject?
  private var probe: Timer?
  private var deadline: TimeInterval = 0
  private var evaluating = false
  private var clicked = false
  private var preparingSong = false
  private var attemptedLogin = false
  private var mobileLogin = false
  private var externalAppAlertShown = false
  private var sourceURL: URL?
  private var signedDownloadStarted = false
  private var returnedToShare = false
  #if os(iOS)
  private var panel: UINavigationController?
  #else
  private var panel: NSWindow?
  private var backgroundWindow: NSWindow?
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
        if call.method == "probe" {
          guard let arguments = call.arguments as? [String: Any],
                let path = arguments["path"] as? String, !path.isEmpty else {
            reply(FlutterError(code: "invalidMedia", message: "无法读取本地音频文件。", details: nil))
            return
          }
          Self.probeAudio(URL(fileURLWithPath: path)) { metadata in
            if let metadata {
              reply(metadata)
            } else {
              reply(FlutterError(code: "invalidMedia", message: "音频文件无法识别。", details: nil))
            }
          }
          return
        }
        guard call.method == "download" else { reply(FlutterMethodNotImplemented); return }
        guard let arguments = call.arguments as? [String: Any],
              let raw = arguments["url"] as? String, let url = URL(string: raw),
              Self.isShare(url) || Self.isSong(url),
              let script = arguments["script"] as? String, !script.isEmpty else {
          reply(FlutterError(code: "invalidRequest", message: "下载请求无效。", details: nil))
          return
        }
        directUrlOnly = arguments["directUrl"] as? Bool ?? false
        start(url, script: script, reply: reply)
      }
  }

  private static func trustedPage(_ url: URL) -> Bool {
    url.scheme == "https" && url.user == nil && url.port == nil && pageHosts.contains(url.host ?? "")
  }

  private static func trustedLoginPage(_ url: URL) -> Bool {
    guard url.scheme == "https", url.user == nil, url.port == nil, let host = url.host else {
      return false
    }
    return host == "quark.cn" || host.hasSuffix(".quark.cn") ||
      host == "uc.cn" || host.hasSuffix(".uc.cn")
  }

  private static func isShare(_ url: URL) -> Bool {
    url.host == "pan.quark.cn" && trustedPage(url) &&
      url.path.range(of: sharePath, options: .regularExpression) != nil
  }

  private static func isSong(_ url: URL) -> Bool {
    url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil &&
      songHosts.contains(url.host ?? "") && !url.path.isEmpty && url.query == nil && url.fragment == nil &&
      url.path.range(of: songPath, options: .regularExpression) != nil
  }

  private func start(_ url: URL, script: String, reply: @escaping FlutterResult) {
    guard result == nil else {
      reply(FlutterError(code: "busy", message: "已有歌曲正在下载。", details: nil))
      return
    }
    guard #available(iOS 14.5, macOS 11.3, *) else {
      reply(FlutterError(code: "unsupported", message: "当前系统版本不支持歌曲下载。", details: nil))
      return
    }
    let configuration = WKWebViewConfiguration()
    if Self.isSong(url) {
      songPage = url
      configuration.websiteDataStore = .nonPersistent()
      configuration.mediaTypesRequiringUserActionForPlayback = []
      #if os(iOS)
      configuration.allowsInlineMediaPlayback = true
      #endif
    }
    #if os(iOS)
    configuration.defaultWebpagePreferences.preferredContentMode = .desktop
    let loginController = WKUserContentController()
    loginController.add(self, name: "lumioLogin")
    configuration.userContentController = loginController
    let frame = UIScreen.main.bounds
    #else
    let frame = NSRect(x: 0, y: 0, width: 860, height: 650)
    #endif
    let web = WKWebView(frame: frame, configuration: configuration)
    sourceURL = url
    web.navigationDelegate = self
    web.uiDelegate = self
    if songPage != nil {
      // Media preloading requires an attached WebView even while the page stays offscreen.
      #if os(iOS)
      guard let host = Self.topViewController()?.view.window else {
        songPage = nil
        reply(FlutterError(code: "unavailable", message: "无法开始下载。", details: nil))
        return
      }
      web.frame.origin.x = -frame.width
      web.isUserInteractionEnabled = false
      web.accessibilityElementsHidden = true
      host.insertSubview(web, at: 0)
      #else
      let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = web
      backgroundWindow = window
      #endif
    }
    let path = url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
    result = reply
    webView = web
    evaluating = false
    clicked = false
    preparingSong = false
    attemptedLogin = false
    externalAppAlertShown = false
    returnedToShare = false
    signedDownloadStarted = false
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
      else if panel != nil { message = "登录超时，请重试。" }
      else if clicked || preparingSong { message = "未能获取音频文件，请重试。" }
      else { message = "未找到下载入口，请重试。" }
      fail("timeout", message)
      return
    }
    guard downloadHandler == nil, !evaluating, let current = web.url else { return }
    if let songPage {
      guard !clicked, current == songPage else { return }
      inspectSong(web, script: script, path: path)
      return
    }
    guard Self.trustedPage(current) || (mobileLogin && Self.trustedLoginPage(current)) else { return }
    if mobileLogin, panel != nil { return }
    evaluating = true
    // The validated path contains only slashes and ASCII alphanumerics.
    web.evaluateJavaScript("\(script)('\(path)', \(!clicked))") { [weak self, weak web] status, _ in
      guard let self, let web, self.webView === web else { return }
      self.evaluating = false
      guard self.downloadHandler == nil else { return }
      let loginResult = status as? String
      switch loginResult {
      case "login": self.showLogin(web)
      case "clicked":
        self.clicked = true
        self.hideLogin()
        self.waitFor(25)
      case "home" where self.panel != nil && !self.returnedToShare:
        self.returnedToShare = true
        web.load(URLRequest(url: url))
      case "expired": self.fail("expired", "下载链接已失效或文件已移除。")
      case "ambiguous": self.fail("ambiguous", "未能确定要下载的音频文件。")
      case "client": self.fail("clientRequired", "该歌曲暂时无法在应用内下载。")
      default:
        // The site builds its download with a script-triggered navigation, which WebKit
        // blocks without a user gesture. The page script reads the signed file address and
        // hands it over, so the download starts from the app instead.
        if #available(iOS 14.5, macOS 11.3, *) {
          self.startSignedDownload(status as? String, web: web)
        }
      }
    }
  }

  private func inspectSong(_ web: WKWebView, script: String, path: String) {
    guard #available(iOS 14.5, macOS 11.3, *) else { return }
    // The validated path contains only slashes and digits. A new session gets one click.
    let mayPrepare = !preparingSong
    evaluating = true
    web.evaluateJavaScript("\(script)('\(path)', \(mayPrepare))") { [weak self, weak web] value, _ in
      guard let self, let web, self.webView === web else { return }
      self.evaluating = false
      guard web.url == self.songPage, let status = value as? String else { return }
      switch status {
      case "preparing":
        self.preparingSong = true
        // WebKit throttles the provider's countdown while the page is hidden.
        self.waitFor(100)
      case "mediaTimeout":
        self.fail("timeout", "音频加载超时，请重试。")
      case "unavailable":
        self.fail("unavailable", "这首歌暂时没有可用的下载链接。")
      default:
        guard let url = URL(string: status), DownloadedAudio.trustedDirectFile(url) else { return }
        self.clicked = true
        self.waitFor(25)
        web.startDownload(using: URLRequest(url: url)) { [weak self, weak web] download in
          guard let self, let web else { download.cancel { _ in }; return }
          self.beginDownload(download, from: web)
        }
      }
    }
  }

  @available(iOS 14.5, macOS 11.3, *)
  private func startSignedDownload(_ status: String?, web: WKWebView) {
    guard let status, status.hasPrefix("download:"),
          let url = URL(string: String(status.dropFirst("download:".count))),
          DownloadedAudio.trustedFile(url), !signedDownloadStarted else { return }
    signedDownloadStarted = true
    waitFor(25)
    // Dart 侧要自己做带 Range 的下载（断点续传/边下边播），把签名地址直接交回去。
    if directUrlOnly {
      finish(["url": url.absoluteString])
      return
    }
    guard #available(iOS 14.5, macOS 11.3, *) else { return }
    web.startDownload(using: URLRequest(url: url)) { [weak self, weak web] download in
      guard let self, let web else { download.cancel { _ in }; return }
      self.beginDownload(download, from: web)
    }
  }

  private func showLogin(_ web: WKWebView) {
    guard panel == nil else { return }
    guard !attemptedLogin else { fail("loginRequired", "登录未完成，请重试。"); return }
    #if os(iOS)
    guard let presenter = Self.topViewController() else {
      fail("unavailable", "无法打开登录窗口。")
      return
    }
    let controller = UIViewController()
    controller.view = web
    web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    controller.title = "登录后继续下载（手机号登录）"
    controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .close, target: self, action: #selector(close)
    )
    controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: "已登录，继续", style: .done, target: self, action: #selector(continueAfterLogin)
    )
    let navigation = UINavigationController(rootViewController: controller)
    navigation.modalPresentationStyle = .fullScreen
    panel = navigation
    mobileLogin = true
    web.customUserAgent = Self.mobileUserAgent
    if let sourceURL {
      web.load(URLRequest(url: sourceURL))
    }
    presenter.present(navigation, animated: true)
    #else
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 860, height: 650),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    window.title = "登录后继续下载"
    window.isReleasedWhenClosed = false
    window.contentView = web
    window.delegate = self
    window.center()
    panel = window
    window.makeKeyAndOrderFront(nil)
    #endif
    attemptedLogin = true
    clicked = false
    waitFor(900)
  }

  @objc private func continueAfterLogin() {
    guard mobileLogin, let web = webView, let sourceURL else { return }
    exitMobileLoginAndReload(web, url: sourceURL)
  }

  private func exitMobileLoginAndReload(_ web: WKWebView, url: URL) {
    guard mobileLogin else { return }
    mobileLogin = false
    web.customUserAgent = nil
    clicked = false
    signedDownloadStarted = false
    preparingSong = false
    returnedToShare = false
    waitFor(25)
    web.load(URLRequest(url: url))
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
      (downloadHandler as? DownloadedAudio)?.cancel()
    }
    downloadHandler = nil
    webView?.navigationDelegate = nil
    webView?.uiDelegate = nil
    webView?.stopLoading()
    #if os(iOS)
    webView?.configuration.userContentController.removeScriptMessageHandler(forName: "lumioLogin")
    #endif
    if songPage != nil {
      #if os(iOS)
      webView?.removeFromSuperview()
      #else
      backgroundWindow?.contentView = nil
      backgroundWindow = nil
      #endif
    }
    webView = nil
    songPage = nil
    mobileLogin = false
    sourceURL = nil
    hideLogin()
    reply(value)
  }

  public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if songPage == nil, let url = action.request.url {
      if openExternalLogin(url) { return nil }
      if Self.trustedPage(url) || (mobileLogin && Self.trustedLoginPage(url)) {
        webView.load(action.request)
      }
    }
    return nil
  }

  private func openExternalLogin(_ url: URL) -> Bool {
    guard mobileLogin, let scheme = url.scheme?.lowercased() else { return false }
    if scheme == "http" || scheme == "https" { return false }
    let allowed = scheme.hasPrefix("quark") || scheme.hasPrefix("uc") ||
      scheme == "alipays" || scheme == "alipay"
    guard allowed else { return false }
    #if os(iOS)
    UIApplication.shared.open(url, options: [:]) { [weak self] success in
      if !success {
        DispatchQueue.main.async { self?.showExternalAppUnavailable() }
      }
    }
    return true
    #else
    return false
    #endif
  }

  #if os(iOS)
  private func showExternalAppUnavailable() {
    guard !externalAppAlertShown, let presenter = Self.topViewController() else { return }
    externalAppAlertShown = true
    let alert = UIAlertController(
      title: "无法打开 App",
      message: "未检测到对应的 App，请使用页面上的手机号或短信登录。",
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "知道了", style: .default))
    presenter.present(alert, animated: true)
  }
  #endif

  public func userContentController(_ userContentController: WKUserContentController,
                                    didReceive message: WKScriptMessage) {
    guard message.name == "lumioLogin", mobileLogin else { return }
    #if os(iOS)
    let raw = message.body as? String ?? ""
    DispatchQueue.main.async { [weak self] in
      guard let self, self.mobileLogin else { return }
      self.openLoginAppFromBridge(raw)
    }
    #endif
  }

  #if os(iOS)
  private func openLoginAppFromBridge(_ raw: String) {
    externalAppAlertShown = false
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.isEmpty, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
       scheme != "http" && scheme != "https" {
      if ["javascript", "data", "blob", "file", "content", "about"].contains(scheme) { return }
      UIApplication.shared.open(url, options: [:]) { [weak self] success in
        guard !success else { return }
        DispatchQueue.main.async { self?.openQuarkAppHome() }
      }
      return
    }
    if !text.isEmpty, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
       (scheme == "http" || scheme == "https") {
      UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { [weak self] success in
        guard !success else { return }
        DispatchQueue.main.async { self?.openQuarkAppHome() }
      }
      return
    }
    openQuarkAppHome()
  }

  private func openQuarkAppHome(_ schemes: [String] = ["quark://", "quarkcn://", "quarkpan://", "quarkapp://"]) {
    guard let first = schemes.first, let url = URL(string: first) else {
      showExternalAppUnavailable()
      return
    }
    UIApplication.shared.open(url, options: [:]) { [weak self] success in
      DispatchQueue.main.async {
        guard let self else { return }
        if !success {
          self.openQuarkAppHome(Array(schemes.dropFirst()))
        }
      }
    }
  }
  #endif

  public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    if mobileLogin {
      webView.evaluateJavaScript(Self.loginTapHookScript, completionHandler: nil)
    }
  }

  public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               preferences: WKWebpagePreferences,
               decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
    preferences.preferredContentMode = mobileLogin ? .mobile : .desktop
    if let url = action.request.url, openExternalLogin(url) {
      decisionHandler(.cancel, preferences)
      return
    }
    if action.targetFrame?.isMainFrame == false {
      decisionHandler(action.request.url?.scheme == "https" ? .allow : .cancel, preferences)
      return
    }
    if let songPage {
      decisionHandler(action.request.url == songPage ? .allow : .cancel, preferences)
      return
    }
    if let url = action.request.url,
       Self.trustedPage(url) || (mobileLogin && Self.trustedLoginPage(url)) {
      if #available(iOS 14.5, macOS 11.3, *), action.shouldPerformDownload {
        decisionHandler(.download, preferences)
      } else {
        decisionHandler(.allow, preferences)
      }
    } else if #available(iOS 14.5, macOS 11.3, *),
              let url = action.request.url, DownloadedAudio.trustedFile(url),
              action.shouldPerformDownload || Self.audioExtensions.contains(url.pathExtension.lowercased()) {
      decisionHandler(.download, preferences)
    } else {
      decisionHandler(.cancel, preferences)
    }
  }

  public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    if let songPage, response.isForMainFrame {
      decisionHandler(response.response.url == songPage ? .allow : .cancel)
      return
    }
    let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
    let attachment = disposition?.lowercased().hasPrefix("attachment") == true
    if response.isForMainFrame && (attachment || !response.canShowMIMEType) {
      if #available(iOS 14.5, macOS 11.3, *),
         let url = response.response.url, DownloadedAudio.trustedFile(url) {
        decisionHandler(.download)
      } else {
        decisionHandler(.cancel)
        fail("invalidAudio", "该文件无法作为音频下载。")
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
    let handler = DownloadedAudio(download, direct: songPage != nil) { [weak self] file in
      guard let self else { return }
      self.downloadHandler = nil
      if let file { self.finish(file) }
      else { self.fail("downloadFailed", "下载或校验音频失败，请重试。") }
    }
    downloadHandler = handler
    download.delegate = handler
  }

  fileprivate static func audioBitrate(_ file: URL) -> Int? {
    var handle: AudioFileID?
    guard AudioFileOpenURL(file as CFURL, .readPermission, 0, &handle) == noErr,
          let handle else { return nil }
    defer { AudioFileClose(handle) }
    var bitrate: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioFileGetProperty(handle, kAudioFilePropertyBitRate, &size, &bitrate) == noErr,
          bitrate > 0 else { return nil }
    return Int(bitrate)
  }

  private static func probeAudio(_ file: URL, completion: @escaping ([String: Any]?) -> Void) {
    let asset = AVURLAsset(url: file)
    asset.loadValuesAsynchronously(forKeys: ["tracks", "duration"]) {
      let bitrate = audioBitrate(file)
      DispatchQueue.main.async {
        let duration = asset.duration.seconds
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0, Int64(size) <= maxBytes, duration.isFinite, duration > 0,
              duration < Double(Int64.max) / 1000,
              !asset.tracks(withMediaType: .audio).isEmpty,
              asset.tracks(withMediaType: .video).isEmpty else {
          completion(nil)
          return
        }
        var metadata: [String: Any] = [
          "path": file.path,
          "extension": file.pathExtension,
          "durationMs": Int64(duration * 1000),
        ]
        if let bitrate {
          metadata["bitrateBps"] = bitrate
        }
        completion(metadata)
      }
    }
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
private final class DownloadedAudio: NSObject, WKDownloadDelegate {
  private static let directFileHosts: Set<String> = ["kw-lv.kuwo.cn", "kw-er.kuwo.cn"]
  private let download: WKDownload
  private let direct: Bool
  private let completion: ([String: Any]?) -> Void
  private var destination: URL?
  private var progressObservation: NSKeyValueObservation?
  private var done = false

  init(_ download: WKDownload, direct: Bool, completion: @escaping ([String: Any]?) -> Void) {
    self.download = download
    self.direct = direct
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

  static func trustedDirectFile(_ url: URL) -> Bool {
    url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil &&
      directFileHosts.contains(url.host ?? "") && url.pathExtension.lowercased() == "mp3"
  }

  private func trustedSource(_ url: URL) -> Bool {
    direct ? Self.trustedDirectFile(url) : Self.trustedFile(url)
  }

  func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                newRequest request: URLRequest, decisionHandler: @escaping (WKDownload.RedirectPolicy) -> Void) {
    decisionHandler(request.url.map(trustedSource) == true ? .allow : .cancel)
  }

  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
    let ext = direct ? "mp3" : (suggestedFilename as NSString).pathExtension.lowercased()
    guard !done, MusicDownloaderPlugin.audioExtensions.contains(ext),
          response.url.map(trustedSource) == true,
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
      let bitrate = MusicDownloaderPlugin.audioBitrate(file)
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
        var metadata: [String: Any] = ["path": file.path, "extension": file.pathExtension,
                                       "durationMs": Int64(duration * 1000)]
        if let bitrate { metadata["bitrateBps"] = bitrate }
        self.finish(metadata, cancelDownload: false)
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
