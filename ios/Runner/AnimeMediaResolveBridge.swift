import CryptoKit
import Flutter
import UIKit
import WebKit

// [人工决策-2026-12-23 19:05:06] 动漫只在前台用独立无痕窗口，只注入宿主内置观察脚本。
@objc(SuperXDAnimeMediaResolveBridge)
@MainActor
final class AnimeMediaResolveBridge: NSObject, AnimeResolveRegistering {
  private var active: AnimeResolveSession?

  func register(messenger: FlutterBinaryMessenger) {
    active?.cancel()
    FlutterMethodChannel(name: "superxd/anime_resolve", binaryMessenger: messenger).setMethodCallHandler { [weak self] call, result in
      guard let self, call.method == "resolve" || call.method == "cancel" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let start = DispatchTime.now()
      guard let arguments = call.arguments as? [String: Any],
            let id = arguments["sessionId"] as? String, id.utf8.count == 32,
            id.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else {
        result(FlutterError(code: "ARGUMENT", message: "解析会话不可用", details: nil))
        return
      }
      if call.method == "cancel" {
        if self.active?.id == id { self.active?.cancel() }
        result(nil)
        return
      }
      self.active?.cancel()
      guard let request = AnimeResolveRequest(arguments, id: id),
            let view = UIApplication.shared.topViewController?.viewIfLoaded,
            let scene = view.window?.windowScene, scene.activationState == .foregroundActive else {
        result(["sessionId": id, "status": "blocked", "candidates": [[String: String]]()])
        return
      }
      let session = AnimeResolveSession(request, startedAt: start) { [weak self] payload in
        self?.active = nil
        result(payload)
      }
      self.active = session
      session.start(in: view, scene: scene)
    }
  }
}

private func validAnimeHost(_ host: String) -> Bool {
  guard (1...253).contains(host.utf8.count) else { return false }
  let parts = host.split(separator: ".", omittingEmptySubsequences: false)
  guard parts.count > 1, let suffix = parts.last,
        !["local", "localhost", "internal", "localdomain", "arpa", "lan", "home", "onion"].contains(String(suffix)),
        suffix.first?.isLetter == true else { return false }
  return parts.allSatisfy { part in
    (1...63).contains(part.utf8.count) && part.first != "-" && part.last != "-" &&
      part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
  }
}

private func animeURL(_ raw: String, hosts: Set<String>, allowHttpMedia: Bool = false) -> URL? {
  let direct = allowHttpMedia && raw.hasPrefix("http://")
  let prefix = direct ? "http://" : "https://"
  let port = direct ? 80 : 443
  guard raw.utf8.count <= 8192, raw.hasPrefix(prefix),
        !raw.utf8.contains(where: { $0 <= 32 || $0 == 92 || $0 == 127 }),
        raw.range(of: "%(?![a-f0-9]{2})|%(?:0[a-f0-9]|1[a-f0-9]|7f|5c)", options: [.regularExpression, .caseInsensitive]) == nil,
        let url = URL(string: raw), let host = url.host?.lowercased(), hosts.contains(host),
        url.user == nil, url.password == nil, (url.port ?? port) == port,
        !direct || ["m3u8", "mp4"].contains(url.pathExtension.lowercased()) else { return nil }
  let authority = raw.dropFirst(prefix.count).prefix { !"/?#".contains($0) }.lowercased()
  guard authority == host || authority == host + ":\(port)" else { return nil }
  return url
}

private struct AnimeResolveRequest {
  // 与 Dart 中固定模板的 UTF-8 字节一致。校验通过后只替换已约束的会话编号和布尔字面量。
  private static let observerDigest = "f759153f9abbdb597d37679c8d3744de95d15a55af31f088f2e7ba5cc62ffb75"

  let id: String
  let target: URL
  let hosts: Set<String>
  let timeoutMs: Int
  let script: String
  let legacy: Bool
  let allowHttpMedia: Bool
  let userAgent: String?
  let referer: String?

  init?(_ arguments: [String: Any], id: String) {
    guard let rawHosts = arguments["allowedHosts"] as? [String], (1...16).contains(rawHosts.count),
          rawHosts.allSatisfy(validAnimeHost), let text = arguments["episodePageUrl"] as? String,
          let target = animeURL(text, hosts: Set(rawHosts)),
          let timeout = arguments["timeoutMs"] as? Int, (1...60000).contains(timeout),
          let legacy = arguments["useLegacyIframeParser"] as? Bool,
          let template = arguments["observerScript"] as? String, template.utf8.count <= 65536 else { return nil }
    let digest = SHA256.hash(data: Data(template.utf8)).map { String(format: "%02x", $0) }.joined()
    guard digest == Self.observerDigest else { return nil }
    let hosts = Set(rawHosts)
    let agent = arguments["userAgent"] as? String
    if let agent, !(1...512).contains(agent.utf8.count) || !agent.utf8.allSatisfy({ (32...126).contains($0) }) ||
      agent.trimmingCharacters(in: .whitespaces).isEmpty {
      return nil
    }
    let referer = arguments["referer"] as? String
    if let referer, animeURL(referer, hosts: hosts) == nil { return nil }
    self.id = id
    self.target = target
    self.hosts = hosts
    self.timeoutMs = timeout
    self.legacy = legacy
    let allowHttpMedia = (arguments["allowHttpMedia"] as? Bool) == true
    self.allowHttpMedia = allowHttpMedia
    self.userAgent = agent
    self.referer = referer
    self.script = template.replacingOccurrences(of: "__ANIME_SESSION__", with: id)
      .replacingOccurrences(of: "__ANIME_LEGACY__", with: legacy ? "true" : "false")
      .replacingOccurrences(of: "__ANIME_HTTP__", with: allowHttpMedia ? "true" : "false")
  }
}

private struct AnimeObservation: Decodable {
  let sessionId: String
  let url: String
  let format: String
  let httpMethod: String
  let discoveredBy: String
  let manifestBody: String?

  func candidate(for request: AnimeResolveRequest) -> [String: String]? {
    guard sessionId == request.id,
          animeURL(url, hosts: request.hosts, allowHttpMedia: request.allowHttpMedia && httpMethod == "GET") != nil,
          ["hls", "mp4", "other", "unknown"].contains(format),
          ["dom", "fetch", "xhr"].contains(discoveredBy) || (request.legacy && discoveredBy == "iframe") else { return nil }
    var value = ["url": url, "format": format, "httpMethod": httpMethod, "discoveredBy": discoveredBy]
    if httpMethod == "POST" {
      guard format == "hls", discoveredBy == "fetch" || discoveredBy == "xhr",
            let manifestBody, manifestBody.utf8.count <= 2 * 1024 * 1024,
            manifestBody.range(of: "^\u{FEFF}?#EXTM3U(?:\\r?\\n|$)", options: .regularExpression) != nil else { return nil }
      value["manifestBody"] = manifestBody
    } else if httpMethod != "GET" {
      return nil
    }
    return value
  }
}

@MainActor
private final class AnimeResolveSession: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
  private static let handler = "SuperXdAnime"
  private let request: AnimeResolveRequest
  private let expires: DispatchTime
  private var deadline: DispatchWorkItem?
  private var browser: WKWebView?
  private var reply: (([String: Any]) -> Void)?
  var id: String { request.id }

  init(_ request: AnimeResolveRequest, startedAt: DispatchTime, reply: @escaping ([String: Any]) -> Void) {
    self.request = request
    self.expires = startedAt + .milliseconds(request.timeoutMs)
    self.reply = reply
    super.init()
  }

  func start(in view: UIView, scene: UIWindowScene) {
    let task = DispatchWorkItem { [weak self] in self?.finish("timedOut") }
    deadline = task
    DispatchQueue.main.asyncAfter(deadline: expires, execute: task)
    NotificationCenter.default.addObserver(self, selector: #selector(cancel), name: UIScene.willDeactivateNotification, object: scene)

    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = WKWebsiteDataStore.nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    let controller = configuration.userContentController
    controller.add(self, name: Self.handler)
    for time in [WKUserScriptInjectionTime.atDocumentStart, .atDocumentEnd] {
      controller.addUserScript(WKUserScript(source: request.script, injectionTime: time, forMainFrameOnly: false))
    }
    let web = WKWebView(frame: view.bounds.offsetBy(dx: -view.bounds.width, dy: 0), configuration: configuration)
    browser = web
    web.navigationDelegate = self
    web.uiDelegate = self
    web.isUserInteractionEnabled = false
    web.accessibilityElementsHidden = true
    web.customUserAgent = request.userAgent
    view.insertSubview(web, at: 0)
    guard scene.activationState == .foregroundActive else { return cancel() }
    guard DispatchTime.now() < expires else { return finish("timedOut") }
    var page = URLRequest(url: request.target, cachePolicy: .reloadIgnoringLocalCacheData,
                          timeoutInterval: Double(request.timeoutMs) / 1000)
    page.setValue(request.referer, forHTTPHeaderField: "Referer")
    web.load(page)
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    let origin = message.frameInfo.securityOrigin
    guard reply != nil, let browser, message.webView === browser, message.name == Self.handler,
          origin.protocol == "https", origin.port == 0 || origin.port == 443, request.hosts.contains(origin.host.lowercased()),
          let text = message.body as? String, text.utf8.count <= 4 * 1024 * 1024 + 32768,
          let observation = try? JSONDecoder().decode(AnimeObservation.self, from: Data(text.utf8)),
          let candidate = observation.candidate(for: request) else { return }
    guard browser.window?.windowScene?.activationState == .foregroundActive else { return cancel() }
    guard DispatchTime.now() < expires else { return finish("timedOut") }
    finish("found", candidates: [candidate])
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
               decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
    guard reply != nil, navigationAction.targetFrame != nil,
          !navigationAction.shouldPerformDownload, navigationAction.navigationType != .linkActivated,
          let target = navigationAction.request.url, animeURL(target.absoluteString, hosts: request.hosts) != nil else {
      decisionHandler(.cancel)
      if navigationAction.targetFrame?.isMainFrame == true { finish("blocked") }
      return
    }
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
    guard reply != nil, response.canShowMIMEType, let target = response.response.url,
          animeURL(target.absoluteString, hosts: request.hosts) != nil else {
      decisionHandler(.cancel)
      if response.isForMainFrame { finish("blocked") }
      return
    }
    decisionHandler(.allow)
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

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish("error") }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    if (error as NSError).code != NSURLErrorCancelled { finish("error") }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    if (error as NSError).code != NSURLErrorCancelled { finish("error") }
  }

  @objc func cancel() { finish("cancelled") }

  private func finish(_ status: String, candidates: [[String: String]] = []) {
    guard let reply else { return }
    self.reply = nil
    deadline?.cancel()
    deadline = nil
    NotificationCenter.default.removeObserver(self)
    let controller = browser?.configuration.userContentController
    controller?.removeScriptMessageHandler(forName: Self.handler)
    controller?.removeAllUserScripts()
    browser?.navigationDelegate = nil
    browser?.uiDelegate = nil
    browser?.stopLoading()
    browser?.removeFromSuperview()
    browser = nil
    reply(["sessionId": id, "status": status, "candidates": candidates])
  }
}
