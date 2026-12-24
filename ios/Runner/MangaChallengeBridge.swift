import Flutter
import UIKit
import WebKit

// [人工决策-2026-12-24 17:20:00] 保留验证地址的查询与片段，录屏或切换到验证码应用时保持会话。
// 每次呈现都创建新的无痕数据区，用户点完成后仅读取白名单域名会话与 UA。
final class MangaChallengeBridge {
  private var active: MangaChallengeController?

  func register(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "superxd/manga_challenge", binaryMessenger: messenger).setMethodCallHandler { [weak self] call, result in
      guard let self, call.method == "open" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let arguments = call.arguments as? [String: Any], let text = arguments["targetUrl"] as? String,
            let rawHosts = arguments["allowedHosts"] as? [String],
            let target = URL(string: text), let site = mangaChallengeSite(target) else {
        result(FlutterError(code: "ARGUMENT", message: "图源地址不可用", details: nil))
        return
      }
      let hosts = Array(Set(rawHosts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })).sorted()
      guard (1...16).contains(hosts.count), hosts.contains(site.host),
            hosts.allSatisfy(mangaChallengeValidHost) else {
        result(FlutterError(code: "ARGUMENT", message: "图源地址不可用", details: nil))
        return
      }
      guard self.active == nil, let presenter = UIApplication.shared.topViewController,
            let scene = presenter.viewIfLoaded?.window?.windowScene, scene.activationState == .foregroundActive,
            !presenter.isBeingDismissed, !presenter.isBeingPresented else {
        result(FlutterError(code: "BUSY", message: "请从前台打开验证窗口", details: nil))
        return
      }
      let browser = MangaChallengeController(target: target, site: site, allowedHosts: hosts) { [weak self] payload in
        self?.active = nil
        result(payload)
      }
      self.active = browser
      let navigation = UINavigationController(rootViewController: browser)
      navigation.modalPresentationStyle = .fullScreen
      presenter.present(navigation, animated: false)
      browser.watch(scene)
    }
  }
}

private struct MangaChallengeSite: Equatable {
  let host: String
  let port: Int
}

private func mangaChallengeValidHost(_ host: String) -> Bool {
  !host.isEmpty && host.utf8.count <= 253 && !host.hasPrefix(".") && !host.hasSuffix(".") &&
    !host.contains("..") && host.range(of: "^[a-z0-9.-]+$", options: .regularExpression) != nil
}

private func mangaChallengeSite(_ url: URL?) -> MangaChallengeSite? {
  guard let url, url.absoluteString.utf8.count <= 8192, url.scheme == "https",
        url.user == nil, url.password == nil, let host = url.host?.lowercased(),
        mangaChallengeValidHost(host) else { return nil }
  let authority = url.absoluteString.dropFirst("https://".count).prefix { !"/?#".contains($0) }
  let port = url.port ?? 443
  guard (1...65535).contains(port), authority.lowercased() == host + (url.port == nil ? "" : ":\(port)") else { return nil }
  return MangaChallengeSite(host: host, port: port)
}

private func mangaChallengeCleanHeader(_ value: String, maxLen: Int) -> String? {
  let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmed.isEmpty, trimmed.utf8.count <= maxLen else { return nil }
  if trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return nil }
  return trimmed
}

private final class MangaChallengeController: UIViewController, WKNavigationDelegate, WKUIDelegate {
  private let target: URL
  private let site: MangaChallengeSite
  private let allowedHosts: [String]
  private let allowedHostSet: Set<String>
  private var browser: WKWebView?
  private var reply: (([String: Any]) -> Void)?
  private var deadline: DispatchWorkItem?
  private var capturing = false

  init(target: URL, site: MangaChallengeSite, allowedHosts: [String], reply: @escaping ([String: Any]) -> Void) {
    self.target = target
    self.site = site
    self.allowedHosts = allowedHosts
    self.allowedHostSet = Set(allowedHosts)
    self.reply = reply
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { return nil }

  private func allowsMain(_ origin: MangaChallengeSite?) -> Bool {
    guard let origin else { return false }
    return origin == site || (allowedHostSet.contains(origin.host) && origin.port == 443)
  }

  // [人工决策-2026-12-24 17:20:00] 验证组件可加载第三方 HTTPS 框架及其空白占位页，顶层仍限授权站点。
  private func allowsNavigation(_ url: URL?, main: Bool) -> Bool {
    if main { return allowsMain(mangaChallengeSite(url)) }
    guard let url else { return false }
    return url.absoluteString == "about:blank" || url.absoluteString == "about:srcdoc" ||
      mangaChallengeSite(url) != nil
  }

  func watch(_ scene: UIWindowScene) {
    NotificationCenter.default.addObserver(self, selector: #selector(cancel), name: UIScene.didDisconnectNotification, object: scene)
    let task = DispatchWorkItem { [weak self] in self?.cancel() }
    deadline = task
    DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: task)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    guard reply != nil else { return }
    view.backgroundColor = .systemBackground
    navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
    navigationItem.rightBarButtonItem = UIBarButtonItem(title: "完成验证", style: .done, target: self, action: #selector(done))
    navigationItem.rightBarButtonItem?.isEnabled = false
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = WKWebsiteDataStore.nonPersistent()
    if #available(iOS 17.0, *) {
      // 仅在本次无痕窗口允许 Cookie，跨站存储仍由 WebKit 管理。
      configuration.websiteDataStore.httpCookieStore.setCookiePolicy(.allow, completionHandler: nil)
    }
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    let web = WKWebView(frame: .zero, configuration: configuration)
    web.navigationDelegate = self
    web.uiDelegate = self
    web.allowsLinkPreview = false
    web.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(web)
    let safe = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      web.topAnchor.constraint(equalTo: safe.topAnchor),
      web.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
      web.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
      web.trailingAnchor.constraint(equalTo: safe.trailingAnchor)
    ])
    browser = web
    web.load(URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if navigationController?.presentingViewController == nil { cancel() }
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
               decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
    // 新窗口请求没有 targetFrame，按顶层规则校验。
    let main = navigationAction.targetFrame?.isMainFrame ?? true
    guard reply != nil, !navigationAction.shouldPerformDownload,
          allowsNavigation(navigationAction.request.url, main: main) else {
      decisionHandler(.cancel)
      return
    }
    // 主框架的用户链接在本窗口加载，避免交给关联应用。
    if main && navigationAction.navigationType == .linkActivated {
      decisionHandler(.cancel)
      webView.load(navigationAction.request)
      return
    }
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    // 用户手势触发的 window.open 仍在这次无痕窗口内，不向系统浏览器交付地址。
    if reply != nil, action.targetFrame == nil, !action.shouldPerformDownload,
       allowsNavigation(action.request.url, main: true) {
      webView.load(action.request)
    }
    return nil
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
    guard reply != nil, response.canShowMIMEType,
          allowsNavigation(response.response.url, main: response.isForMainFrame) else {
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    navigationItem.rightBarButtonItem?.isEnabled = !capturing && allowsMain(mangaChallengeSite(webView.url))
  }

  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
               initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
               decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
    decisionHandler(.deny)
  }

  @available(iOS 18.4, *)
  func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
               initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
    completionHandler(nil)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { cancel() }

  @objc private func done() {
    guard !capturing, reply != nil, let web = browser, allowsMain(mangaChallengeSite(web.url)) else {
      finish(["completed": false])
      return
    }
    capturing = true
    navigationItem.rightBarButtonItem?.isEnabled = false
    let hosts = allowedHosts
    web.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] allCookies in
      guard let self, self.reply != nil else { return }
      let now = Date()
      var cookiesByHost: [String: String] = [:]
      var total = 0
      for host in hosts {
        var pairs: [String] = []
        for cookie in allCookies {
          if let expires = cookie.expiresDate, expires <= now { continue }
          let domain = cookie.domain.lowercased()
          let normalized = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
          let matches = normalized == host || (domain.hasPrefix(".") && host.hasSuffix(".\(normalized)"))
          if !matches { continue }
          pairs.append("\(cookie.name)=\(cookie.value)")
        }
        let header = pairs.joined(separator: "; ")
        guard let clean = mangaChallengeCleanHeader(header, maxLen: 4096),
              total + clean.utf8.count <= 16384 else { continue }
        cookiesByHost[host] = clean
        total += clean.utf8.count
      }
      web.evaluateJavaScript("navigator.userAgent") { [weak self] value, _ in
        guard let self else { return }
        var payload: [String: Any] = ["completed": true, "cookies": cookiesByHost]
        if let rawUa = value as? String, let ua = mangaChallengeCleanHeader(rawUa, maxLen: 512) {
          payload["userAgent"] = ua
        }
        self.finish(payload)
      }
    }
  }

  @objc private func cancel() { finish(["completed": false]) }

  private func finish(_ payload: [String: Any]) {
    guard let reply else { return }
    self.reply = nil
    deadline?.cancel()
    NotificationCenter.default.removeObserver(self)
    browser?.stopLoading()
    browser?.navigationDelegate = nil
    browser?.uiDelegate = nil
    browser?.removeFromSuperview()
    browser = nil
    if let navigationController, navigationController.presentingViewController != nil {
      navigationController.dismiss(animated: false)
    }
    // 场景断开时 UIKit 可能没有转场回调，释放验证占位不依赖回调。
    reply(payload)
  }
}
