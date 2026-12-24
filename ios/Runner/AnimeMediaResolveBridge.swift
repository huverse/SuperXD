import Darwin
import Flutter
import UIKit
import WebKit

// [人工决策-2026-12-23 19:05:06] 只在前台使用独立无痕窗口，只注入宿主内置观察脚本。
// [人工决策-2026-12-24 17:20:00] 同番源跨集复用，跨域观察公网播放器。验证必须由用户在可见窗口完成。
@MainActor
final class AnimeMediaResolveBridge {
  private var active: AnimeResolveSession?
  private var spare: AnimeIdleBrowser?
  private let links = AnimeRuleLinks()

  func consumeRuleLink(_ url: URL) -> Bool {
    links.consume(url)
  }

  func register(with registrar: FlutterPluginRegistrar) {
    let messenger = registrar.messenger()
    active?.cancel()
    spare = nil
    links.register(with: registrar)
    FlutterMethodChannel(name: "superxd/anime_resolve", binaryMessenger: messenger).setMethodCallHandler { [weak self] call, result in
      guard let self, ["resolve", "verifySource", "cancel"].contains(call.method) else {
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
      let interactive = call.method == "verifySource"
      guard let request = AnimeResolveRequest(arguments, id: id, interactive: interactive),
            let presenter = UIApplication.shared.topViewController,
            let scene = presenter.viewIfLoaded?.window?.windowScene,
            scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive,
            !interactive || (!presenter.isBeingDismissed && !presenter.isBeingPresented) else {
        result(["sessionId": id, "status": "blocked", "candidates": [[String: String]]()])
        return
      }
      let web = interactive ? nil : self.spare?.take(for: request)
      self.spare = nil
      let session = AnimeResolveSession(request, startedAt: start) { [weak self] payload, spare in
        self?.active = nil
        self?.spare = spare
        result(payload)
      }
      self.active = session
      session.start(in: presenter, scene: scene, reusing: web)
    }
  }
}

// 隐式引擎尚未装入 UIWindow。按插件登记场景回调（同 MangaOAuthBridge），并由 AppDelegate 兜底 openURL。
private final class AnimeRuleLinks: NSObject, FlutterSceneLifeCycleDelegate {
  private var channel: FlutterMethodChannel?
  private var pending: [(raw: String, deadline: DispatchTime)] = []
  private var expiry: DispatchWorkItem?
  private var ready = false

  func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "superxd/anime_links", binaryMessenger: registrar.messenger())
    self.channel = channel
    ready = false
    registrar.addSceneDelegate(self)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self, call.method == "takePending" else { return result(FlutterMethodNotImplemented) }
      self.ready = true
      self.expiry?.cancel()
      self.expiry = nil
      let now = DispatchTime.now()
      let values = self.pending.filter { $0.deadline > now }.map { $0.raw }
      self.pending.removeAll()
      result(values)
    }
  }

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions?) -> Bool {
    consumeAll(connectionOptions?.urlContexts ?? [])
  }

  func scene(_ scene: UIScene, openURLContexts urlContexts: Set<UIOpenURLContext>) -> Bool {
    consumeAll(urlContexts)
  }

  private func consumeAll(_ contexts: Set<UIOpenURLContext>) -> Bool {
    var handled = false
    for context in contexts {
      if consume(context.url) { handled = true }
    }
    return handled
  }

  func consume(_ url: URL) -> Bool {
    // 原始 Base64 大小写敏感，不能经 URL.host 归一化。
    let raw = url.absoluteString
    guard raw.hasPrefix("kazumi://") else { return false }
    guard raw.utf16.count <= 131072 else { return true }
    if ready {
      channel?.invokeMethod("callback", arguments: raw)
    } else {
      updatePending(raw)
    }
    return true
  }

  private func updatePending(_ raw: String? = nil) {
    expiry?.cancel()
    expiry = nil
    let now = DispatchTime.now()
    pending.removeAll { $0.deadline <= now }
    if let raw, !pending.contains(where: { $0.raw == raw }) {
      if pending.count >= 4 { pending.removeFirst() }
      pending.append((raw, now + 600))
    }
    guard let first = pending.first else { return }
    let task = DispatchWorkItem { [weak self] in self?.updatePending() }
    expiry = task
    DispatchQueue.main.asyncAfter(deadline: first.deadline, execute: task)
  }
}

private func unbracket(_ host: String) -> String {
  host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
}

// 与 campusPublicAddress 对齐。URL 字面量不接受缩写 IPv4、八进制或十六进制。
private func publicAnimeIP(_ bytes: [UInt8]) -> Bool {
  if bytes.count == 16 {
    if bytes.prefix(12).elementsEqual([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 255, 255]) ||
        bytes.prefix(12).elementsEqual([0, 100, 255, 155, 0, 0, 0, 0, 0, 0, 0, 0]) {
      return publicAnimeIP(Array(bytes.suffix(4)))
    }
    return bytes[0] & 0xe0 == 0x20
  }
  guard bytes.count == 4 else { return false }
  let first = bytes[0], second = bytes[1]
  return !([0, 10, 127].contains(first) || first >= 224 ||
    (first == 169 && second == 254) || (first == 172 && (16...31).contains(second)) ||
    (first == 192 && second == 168) || (first == 100 && (64...127).contains(second)) ||
    (first == 198 && (18...19).contains(second)))
}

private func validAnimeHost(_ host: String) -> Bool {
  guard (1...253).contains(host.utf8.count) else { return false }
  var ipv4 = in_addr()
  var ipv6 = in6_addr()
  if inet_pton(AF_INET, host, &ipv4) == 1 { return withUnsafeBytes(of: ipv4) { publicAnimeIP(Array($0)) } }
  if inet_pton(AF_INET6, host, &ipv6) == 1 { return withUnsafeBytes(of: ipv6) { publicAnimeIP(Array($0)) } }
  let parts = host.split(separator: ".", omittingEmptySubsequences: false)
  guard parts.count > 1, let suffix = parts.last,
        !["local", "localhost", "internal", "localdomain", "arpa", "lan", "home", "onion"].contains(String(suffix)),
        suffix.first?.isLetter == true else { return false }
  return parts.allSatisfy { part in
    (1...63).contains(part.utf8.count) && part.first != "-" && part.last != "-" &&
      part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
  }
}

// 供外播与嗅探共用。保留签名查询串，防止不同解析器对原始 authority 的解释不一致。
func animePublicURL(_ raw: String, allowHTTP: Bool = true) -> URL? {
  let direct = allowHTTP && raw.hasPrefix("http://")
  let prefix = direct ? "http://" : "https://"
  guard raw.utf8.count <= 8192, raw.hasPrefix(prefix),
        !raw.utf8.contains(where: { $0 <= 32 || $0 == 92 || $0 == 127 }),
        raw.range(of: "%(?![a-f0-9]{2})|%(?:0[a-f0-9]|1[a-f0-9]|7f|5c)", options: [.regularExpression, .caseInsensitive]) == nil,
        let url = URL(string: raw), let host = url.host?.lowercased(), validAnimeHost(unbracket(host)),
        url.user == nil, url.password == nil, (1...65535).contains(url.port ?? 443) else { return nil }
  let authority = raw.dropFirst(prefix.count).prefix { !"/?#".contains($0) }.lowercased()
  let literal = host.contains(":") ? "[\(unbracket(host))]" : host
  guard authority == literal + (url.port.map { ":\($0)" } ?? "") else { return nil }
  return url
}

private func animeOrigin(_ url: URL) -> String {
  let host = unbracket(url.host?.lowercased() ?? "")
  let authority = host.contains(":") ? "[\(host)]" : host
  let port: String? = url.port.flatMap { $0 == (url.scheme == "https" ? 443 : 80) ? nil : ":\($0)" }
  return "\(url.scheme ?? "")://\(authority)\(port ?? "")"
}

// WKNavigationDelegate 可拦截主文档与 iframe。解析放在后台，实际媒体取流仍由网关对连接对端复核。
private func publicAnimeDestination(_ host: String) -> Bool {
  var first: UnsafeMutablePointer<addrinfo>?
  guard getaddrinfo(host, nil, nil, &first) == 0, let list = first else { return false }
  defer { freeaddrinfo(list) }
  var current = first
  while let info = current?.pointee {
    guard let address = info.ai_addr else { return false }
    let bytes: [UInt8]
    if info.ai_family == AF_INET {
      let ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
      bytes = withUnsafeBytes(of: ipv4) { Array($0) }
    } else if info.ai_family == AF_INET6 {
      let ipv6 = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
      bytes = withUnsafeBytes(of: ipv6) { Array($0) }
    } else {
      return false
    }
    // 与 campusPublicPeer 一致，代理软件 fake-ip 仅对域名解析结果生效。
    let fake = bytes.count == 4 ? bytes[0] == 198 && (18...19).contains(bytes[1]) : bytes[0] == 0xfc
    if !fake && !publicAnimeIP(bytes) { return false }
    current = info.ai_next
  }
  return true
}

private func animeHeader(_ raw: String?, max: Int = 8192) -> String? {
  guard let raw, (1...max).contains(raw.utf8.count), raw.utf8.allSatisfy({ (32...126).contains($0) }),
        !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
  return raw
}

private struct AnimeResolveRequest {
  let id: String
  let target: URL
  let timeoutMs: Int
  let script: String?
  let allowHttpMedia: Bool
  let userAgent: String?
  let referer: String?
  let cookie: String?
  let sourceID: String?
  var interactive: Bool { script == nil }

  init?(_ arguments: [String: Any], id: String, interactive: Bool) {
    guard let text = arguments[interactive ? "url" : "episodePageUrl"] as? String,
          let target = animePublicURL(text), let host = target.host?.lowercased(),
          let timeout = arguments["timeoutMs"] as? Int, (1...(interactive ? 300000 : 60000)).contains(timeout) else { return nil }
    self.id = id
    self.target = target
    self.timeoutMs = timeout
    let allowHTTP = arguments["allowHttpMedia"] as? Bool ?? true
    self.allowHttpMedia = allowHTTP
    let userAgent = animeHeader(arguments["userAgent"] as? String, max: 512)
    let referer = arguments["referer"] as? String
    let cookie = animeHeader(arguments["cookie"] as? String)
    let sourceID = arguments["sourceId"] as? String
    guard (sourceID?.utf16.count ?? 0) <= 1024, arguments["userAgent"] == nil || userAgent != nil,
          arguments["cookie"] == nil || cookie != nil, allowHTTP || target.scheme == "https" else { return nil }
    if let referer, animePublicURL(referer) == nil { return nil }
    self.userAgent = userAgent
    self.referer = referer
    self.cookie = cookie
    self.sourceID = sourceID
    if interactive {
      script = nil
      return
    }
    guard let hosts = arguments["allowedHosts"] as? [String], (1...16).contains(hosts.count),
          hosts.allSatisfy(validAnimeHost), hosts.contains(unbracket(host)),
          let legacy = arguments["useLegacyIframeParser"] as? Bool,
          let template = arguments["observerScript"] as? String, template.utf8.count <= 65536,
          template.contains("__ANIME_SESSION__"), template.contains("SuperXdAnime") else { return nil }
    script = template.replacingOccurrences(of: "__ANIME_SESSION__", with: id)
      .replacingOccurrences(of: "__ANIME_LEGACY__", with: legacy ? "true" : "false")
      .replacingOccurrences(of: "__ANIME_HTTP__", with: allowHTTP ? "true" : "false")
  }
}

// 只有空白页提交完毕才能复用，避免上一集迟到的导航和脚本落入新会话。始终至多保留一份。
@MainActor
private final class AnimeIdleBrowser: NSObject, WKNavigationDelegate {
  private var browser: WKWebView?
  private let sourceID: String?
  private let origin: String
  private var cookie: String?
  private var reset: WKNavigation?
  private var ready = false

  init(_ web: WKWebView, request: AnimeResolveRequest) {
    sourceID = request.sourceID
    origin = animeOrigin(request.target)
    cookie = request.cookie
    browser = web
    super.init()
    web.navigationDelegate = self
    reset = web.load(URLRequest(url: URL(string: "about:blank")!))
    for event in [UIApplication.didReceiveMemoryWarningNotification, UIApplication.didEnterBackgroundNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(discard), name: event, object: nil)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1800) { [weak self] in self?.discard() }
  }

  @objc private func discard() {
    cookie = nil
    reset = nil
    ready = false
    browser?.stopLoading()
    browser = nil
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
    decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { discard() }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    ready = navigation === reset && webView.url?.absoluteString == "about:blank"
  }

  func take(for request: AnimeResolveRequest) -> WKWebView? {
    guard ready, sourceID == request.sourceID, origin == animeOrigin(request.target), cookie == request.cookie else { return nil }
    defer { browser = nil }
    return browser
  }
}

private struct AnimeObservation: Decodable {
  let sessionId: String
  let url: String
  let format: String
  let httpMethod: String
  let discoveredBy: String
  let manifestBody: String?
  let referer: String?

  func candidate(for request: AnimeResolveRequest) -> [String: String]? {
    guard sessionId == request.id, animePublicURL(url, allowHTTP: request.allowHttpMedia) != nil,
          ["hls", "mp4", "other", "unknown"].contains(format),
          ["dom", "fetch", "xhr", "iframe"].contains(discoveredBy) else { return nil }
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

// 导航委托收不到一般子资源。WebKit 按规范化 URL 在加载前屏蔽内网字面量。
// 嗅探额外拦截图片与检测脚本，人工验证时保留所有挑战资源。
@MainActor
private enum AnimeResourceRules {
  private static var cache: [Bool: WKContentRuleList] = [:]

  static func prepare(interactive: Bool, completion: @escaping (WKContentRuleList?) -> Void) {
    if let list = cache[interactive] { return completion(list) }
    var rules: [[String: Any]] = []
    func block(_ pattern: String, resource: String? = nil) {
      var trigger: [String: Any] = ["url-filter": pattern]
      if let resource { trigger["resource-type"] = [resource] }
      rules.append(["trigger": trigger, "action": ["type": "block"]])
    }
    block("^file:")
    block("^content:")
    for scheme in ["https?", "wss?"] {
      let prefix = "^\(scheme)://"
      block(prefix + "[^/?#]*@")
      block(prefix + "[a-z0-9-]+[:/]")
      for suffix in ["localhost", "local", "internal", "localdomain", "lan", "arpa", "home", "onion"] {
        block(prefix + "([a-z0-9-]+[.])*" + suffix + "[.]?[:/]")
      }
      for network in ["0", "10", "127", "169[.]254", "172[.]1[6-9]", "172[.]2[0-9]", "172[.]3[01]",
                      "192[.]168", "100[.]6[4-9]", "100[.][7-9][0-9]", "100[.]1[01][0-9]", "100[.]12[0-7]",
                      "198[.]1[89]", "22[4-9]", "2[3-5][0-9]"] {
        block(prefix + network + "[.][0-9.]+[:/]")
      }
      for network in [":", "f[cd]", "fe[89ab]", "ff", "64:ff9b::"] {
        block(prefix + "\\[" + network)
      }
    }
    if !interactive {
      block(".*", resource: "image")
      block("devtools-detector[.]js", resource: "script")
    }
    guard let data = try? JSONSerialization.data(withJSONObject: rules),
          let encoded = String(data: data, encoding: .utf8) else { return completion(nil) }
    let identifier = interactive ? "SuperXdAnimeVerify" : "SuperXdAnimeResolve"
    WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: encoded) {
      list, _ in
      cache[interactive] = list
      completion(list)
    }
  }
}

private func animeCookieHeader(_ cookies: [HTTPCookie], for url: URL) -> String? {
  guard let host = url.host?.lowercased() else { return nil }
  let now = Date()
  let encoded = url.path(percentEncoded: true)
  let path = encoded.isEmpty ? "/" : encoded
  let matching = cookies.filter { cookie in
    if cookie.isSecure && url.scheme != "https" { return false }
    if let expires = cookie.expiresDate, expires <= now { return false }
    let domain = cookie.domain.lowercased()
    let matches = domain == host || (domain.hasPrefix(".") && (host.hasSuffix(domain) || host == String(domain.dropFirst())))
    let directory = cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/"
    return matches && (path == cookie.path || path.hasPrefix(directory))
  }.sorted { $0.path.count > $1.path.count }
  return animeHeader(matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; "))
}

private func mediaFormat(_ url: URL, mime: String? = nil, range: String? = nil) -> String? {
  let type = mime?.lowercased() ?? ""
  let suffix = url.pathExtension.lowercased()
  if suffix == "m3u8" || ["application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl"].contains(type) {
    return "hls"
  }
  if suffix == "mp4" || type == "video/mp4" { return "mp4" }
  if type.hasPrefix("video/") || range?.lowercased().hasPrefix("bytes=") == true { return "other" }
  return nil
}

@MainActor
private final class AnimeResolveSession: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
  private static let handler = "SuperXdAnime"
  private let request: AnimeResolveRequest
  private let expires: DispatchTime
  private var deadline: DispatchWorkItem?
  private var browser: WKWebView?
  private var verification: UINavigationController?
  private var reply: (([String: Any], AnimeIdleBrowser?) -> Void)?
  private var capturing = false
  private var navigationHeaders: [URL: URLRequest] = [:]
  private typealias Decision = @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  private var checks: [String: [Decision]] = [:]
  var id: String { request.id }

  init(_ request: AnimeResolveRequest, startedAt: DispatchTime, reply: @escaping ([String: Any], AnimeIdleBrowser?) -> Void) {
    self.request = request
    self.expires = startedAt + .milliseconds(request.timeoutMs)
    self.reply = reply
    super.init()
  }

  func start(in presenter: UIViewController, scene: UIWindowScene, reusing spare: WKWebView?) {
    let task = DispatchWorkItem { [weak self] in self?.finish("timedOut") }
    deadline = task
    DispatchQueue.main.asyncAfter(deadline: expires, execute: task)
    for name in [UIScene.didEnterBackgroundNotification, UIScene.didDisconnectNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(cancel), name: name, object: scene)
    }
    let web: WKWebView
    if let spare {
      web = spare
    } else {
      let configuration = WKWebViewConfiguration()
      configuration.websiteDataStore = WKWebsiteDataStore.nonPersistent()
      configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
      configuration.preferences.isFraudulentWebsiteWarningEnabled = request.interactive
      configuration.mediaTypesRequiringUserActionForPlayback = []
      configuration.allowsInlineMediaPlayback = true
      configuration.allowsAirPlayForMediaPlayback = false
      configuration.allowsPictureInPictureMediaPlayback = false
      if #available(iOS 17.0, *) {
        configuration.websiteDataStore.httpCookieStore.setCookiePolicy(.allow, completionHandler: nil)
      }
      web = WKWebView(frame: .zero, configuration: configuration)
    }
    browser = web
    web.navigationDelegate = self
    web.uiDelegate = self
    web.allowsLinkPreview = false
    web.customUserAgent = request.userAgent
    let controller = web.configuration.userContentController
    if let script = request.script {
      controller.add(self, name: Self.handler)
      for time in [WKUserScriptInjectionTime.atDocumentStart, .atDocumentEnd] {
        controller.addUserScript(WKUserScript(source: script, injectionTime: time, forMainFrameOnly: false))
      }
      guard let view = presenter.viewIfLoaded else { return cancel() }
      web.frame = view.bounds.offsetBy(dx: -view.bounds.width, dy: 0)
      web.isUserInteractionEnabled = false
      web.accessibilityElementsHidden = true
      view.insertSubview(web, at: 0)
    } else {
      verifySource(in: presenter, web: web)
    }
    // 旧实例已带同一组拦截规则与 Cookie。不要用前次验证时的旧值覆盖站点刷新的 Cookie。
    if spare != nil { return navigate(web) }
    AnimeResourceRules.prepare(interactive: request.interactive) { [weak self] rules in
      guard let self, self.reply != nil, let browser = self.browser else { return }
      guard let rules else { return self.finish("error") }
      let controller = browser.configuration.userContentController
      controller.add(rules)
      self.loadPage(in: browser)
    }
  }

  // 验证时不挂观察脚本、消息桥或自动化动作。用户主动点完成后只读取原站点可用的会话。
  private func verifySource(in presenter: UIViewController, web: WKWebView) {
    let page = UIViewController()
    page.view.backgroundColor = .systemBackground
    page.title = request.target.host
    page.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
    page.navigationItem.rightBarButtonItem = UIBarButtonItem(title: "完成验证", style: .done, target: self, action: #selector(verified))
    page.navigationItem.rightBarButtonItem?.isEnabled = false
    page.view.addSubview(web)
    web.translatesAutoresizingMaskIntoConstraints = false
    let safe = page.view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      web.topAnchor.constraint(equalTo: safe.topAnchor),
      web.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
      web.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
      web.trailingAnchor.constraint(equalTo: safe.trailingAnchor)
    ])
    let navigation = UINavigationController(rootViewController: page)
    navigation.modalPresentationStyle = .fullScreen
    verification = navigation
    presenter.present(navigation, animated: false)
  }

  private func loadPage(in web: WKWebView) {
    guard let header = request.cookie, !request.interactive else { return navigate(web) }
    // 通过 Cookie store 限制到入口站点，避免 URLRequest 发生跨站重定向时复制原始请求头。
    let store = web.configuration.websiteDataStore.httpCookieStore
    let pending = DispatchGroup()
    let pairs = header.split(separator: ";")
    guard pairs.count <= 256 else { return finish("blocked") }
    let attributes = request.target.scheme == "https" ? "; Path=/; HttpOnly; Secure" : "; Path=/; HttpOnly"
    for pair in pairs {
      let field = String(pair).trimmingCharacters(in: .whitespaces) + attributes
      let parsed = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": field], for: request.target)
      guard parsed.count == 1, let cookie = parsed.first, cookie.isHTTPOnly else { continue }
      pending.enter()
      store.setCookie(cookie) { pending.leave() }
    }
    pending.notify(queue: .main) { [weak self] in self?.navigate(web) }
  }

  private func navigate(_ web: WKWebView) {
    guard reply != nil, browser === web else { return }
    guard DispatchTime.now() < expires else { return finish("timedOut") }
    var page = URLRequest(url: request.target, cachePolicy: .reloadIgnoringLocalCacheData,
                          timeoutInterval: min(30, Double(request.timeoutMs) / 1000))
    page.setValue(request.referer, forHTTPHeaderField: "Referer")
    web.load(page)
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    let origin = message.frameInfo.securityOrigin
    guard reply != nil, !capturing, !request.interactive,
          let browser, message.webView === browser, message.name == Self.handler,
          ["http", "https"].contains(origin.protocol), (0...65535).contains(origin.port),
          validAnimeHost(unbracket(origin.host.lowercased())),
          let text = message.body as? String, text.utf8.count <= 4 * 1024 * 1024 + 32768,
          let observation = try? JSONDecoder().decode(AnimeObservation.self, from: Data(text.utf8)),
          let candidate = observation.candidate(for: request),
          let target = URL(string: observation.url) else { return }
    let frameHost = unbracket(origin.host.lowercased())
    let authority = frameHost.contains(":") ? "[\(frameHost)]" : frameHost
    let port = origin.port == 0 ? "" : ":\(origin.port)"
    guard let frame = animePublicURL("\(origin.protocol)://\(authority)\(port)/") else { return }
    let source = animeOrigin(frame)
    let reported = observation.referer.flatMap { animePublicURL($0) }
    let referer = [reported, message.frameInfo.request.url].compactMap { $0 }.first { animeOrigin($0) == source }
    capture(target, candidate: candidate, referer: referer?.absoluteString ?? source + "/", origin: source)
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
               decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
    let page = navigationAction.request
    guard reply != nil, !capturing, let target = page.url else {
      return decisionHandler(.cancel)
    }
    let frame = navigationAction.targetFrame
    if frame?.isMainFrame == false && ["about:blank", "about:srcdoc"].contains(target.absoluteString) {
      return decisionHandler(.allow)
    }
    guard animePublicURL(target.absoluteString) != nil, let host = target.host?.lowercased() else {
      decisionHandler(.cancel)
      if frame?.isMainFrame == true { finish("blocked") }
      return
    }
    if !request.interactive && page.httpMethod == "GET" {
      if let format = mediaFormat(target, range: page.value(forHTTPHeaderField: "Range")),
         target.scheme == "https" || request.allowHttpMedia {
        decisionHandler(.cancel)
        intercept(target, format: format, page: page)
        return
      }
      if navigationHeaders.count >= 32 { navigationHeaders.removeAll() }
      navigationHeaders[target] = page
    }
    guard !navigationAction.shouldPerformDownload else { return decisionHandler(.cancel) }
    if frame == nil || (frame?.isMainFrame == true && navigationAction.navigationType == .linkActivated) {
      // 留在当前 WebView，避免跳转到外部应用。
      decisionHandler(.cancel)
      webView.load(page)
      return
    }
    if let pending = checks[host] {
      guard pending.count < 64 else { return decisionHandler(.cancel) }
      checks[host]?.append(decisionHandler)
      return
    }
    guard checks.count < 32 else { return decisionHandler(.cancel) }
    checks[host] = [decisionHandler]
    let isMainFrame = frame?.isMainFrame == true
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let allowed = publicAnimeDestination(unbracket(host))
      DispatchQueue.main.async { [weak self] in
        guard let self, let pending = self.checks.removeValue(forKey: host) else { return }
        for decision in pending { decision(allowed && self.reply != nil ? .allow : .cancel) }
        if !allowed && isMainFrame { self.finish("blocked") }
      }
    }
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
    guard reply != nil, let target = response.response.url else { return decisionHandler(.cancel) }
    if !response.isForMainFrame && ["about:blank", "about:srcdoc"].contains(target.absoluteString) {
      return decisionHandler(.allow)
    }
    guard animePublicURL(target.absoluteString) != nil else { return decisionHandler(.cancel) }
    if !request.interactive, target.scheme == "https" || request.allowHttpMedia,
       let page = navigationHeaders.removeValue(forKey: target),
       let http = response.response as? HTTPURLResponse, (200...299).contains(http.statusCode),
       let format = mediaFormat(target, mime: http.mimeType) {
      decisionHandler(.cancel)
      intercept(target, format: format, page: page)
      return
    }
    decisionHandler(response.canShowMIMEType ? .allow : .cancel)
  }

  private func intercept(_ target: URL, format: String, page: URLRequest) {
    let candidate = ["url": target.absoluteString, "format": format, "httpMethod": "GET", "discoveredBy": "intercept"]
    capture(target, candidate: candidate, referer: page.value(forHTTPHeaderField: "Referer"),
            origin: page.value(forHTTPHeaderField: "Origin"), userAgent: page.value(forHTTPHeaderField: "User-Agent"))
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    verification?.topViewController?.title = webView.url?.host
    verification?.topViewController?.navigationItem.rightBarButtonItem?.isEnabled = false
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    verification?.topViewController?.title = webView.url?.host
    verification?.topViewController?.navigationItem.rightBarButtonItem?.isEnabled = true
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
    if !capturing && (error as NSError).code != NSURLErrorCancelled { finish("error") }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    if !capturing && (error as NSError).code != NSURLErrorCancelled { finish("error") }
  }

  @objc private func verified() {
    guard verification != nil else { return }
    verification?.topViewController?.navigationItem.rightBarButtonItem?.isEnabled = false
    capture(request.target)
  }

  // 只向原始目标回传匹配的 Cookie（含 HttpOnly），UA 从宿主或隔离脚本世界读取。
  private func capture(_ url: URL, candidate: [String: String]? = nil, referer: String? = nil,
                       origin: String? = nil, userAgent: String? = nil) {
    guard let browser, reply != nil, !capturing else { return }
    guard DispatchTime.now() < expires else { return finish("timedOut") }
    capturing = true
    let source = referer.flatMap { animePublicURL($0) }
    let fallback = browser.url.flatMap { animePublicURL($0.absoluteString) } ?? request.target
    let sourceOrigin = animeOrigin(origin.flatMap { animePublicURL($0) } ?? source ?? fallback)
    browser.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
      guard let self, self.reply != nil, let web = self.browser else { return }
      let cookie = animeCookieHeader(cookies, for: url)
      let deliver: (String?) -> Void = { [weak self] agent in
        guard let self, self.reply != nil else { return }
        if var candidate {
          candidate["referer"] = source.map { String($0.absoluteString.prefix { $0 != "#" }) } ?? sourceOrigin + "/"
          candidate["origin"] = sourceOrigin
          candidate["userAgent"] = agent
          candidate["cookie"] = cookie
          self.finish("found", candidates: [candidate])
        } else {
          self.finish("found", verification: ["userAgent": agent ?? "", "cookie": cookie ?? ""])
        }
      }
      if let agent = animeHeader(userAgent ?? self.request.userAgent, max: 512) {
        deliver(agent)
      } else {
        web.evaluateJavaScript("navigator.userAgent", in: nil, in: .defaultClient) { value in
          let agent = (try? value.get()) as? String
          deliver(animeHeader(agent, max: 512))
        }
      }
    }
  }

  @objc func cancel() { finish("cancelled") }

  private func finish(_ status: String, candidates: [[String: String]] = [], verification details: [String: String] = [:]) {
    guard let reply else { return }
    self.reply = nil
    deadline?.cancel()
    deadline = nil
    NotificationCenter.default.removeObserver(self)
    let pending = checks
    checks.removeAll()
    for decisions in pending.values { for decision in decisions { decision(.cancel) } }
    let controller = browser?.configuration.userContentController
    controller?.removeScriptMessageHandler(forName: Self.handler)
    controller?.removeAllUserScripts()
    browser?.navigationDelegate = nil
    browser?.uiDelegate = nil
    browser?.stopLoading()
    browser?.removeFromSuperview()
    var spare: AnimeIdleBrowser?
    if let browser, !request.interactive, status == "found" {
      spare = AnimeIdleBrowser(browser, request: request)
    }
    browser = nil
    verification?.dismiss(animated: false)
    verification = nil
    var payload: [String: Any] = ["sessionId": id, "status": status, "candidates": candidates]
    for (key, value) in details { payload[key] = value }
    reply(payload, spare)
  }
}
