import Flutter
import UIKit

final class MangaOAuthBridge: NSObject, FlutterSceneLifeCycleDelegate {
  private var channel: FlutterMethodChannel?
  private var ready = false
  private enum Kind { case mangaAuth, mangaRepo, animeAuth, animeRepo }
  private struct Pending {
    let kind: Kind
    let value: String
    let deadline: DispatchTime
  }
  private var pending = [Pending]()
  private var expiry: DispatchWorkItem?

  func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "superxd/manga_oauth", binaryMessenger: registrar.messenger())
    self.channel = channel
    ready = false
    registrar.addSceneDelegate(self)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self, call.method == "takePending" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let now = DispatchTime.now()
      let values = self.pending.filter { $0.deadline > now }.map { $0.value }
      self.pending.removeAll()
      self.expiry?.cancel()
      self.expiry = nil
      self.ready = true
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

  // 每类独立限额，按最早到期项清理，重复回调不续期。
  private func updatePending(_ item: Pending? = nil) {
    expiry?.cancel()
    expiry = nil
    let now = DispatchTime.now()
    pending.removeAll { $0.deadline <= now }
    if let item, !pending.contains(where: { $0.value == item.value }) {
      let sameKind = pending.indices.filter { pending[$0].kind == item.kind }
      if sameKind.count >= 4, let first = sameKind.first { pending.remove(at: first) }
      pending.append(item)
    }
    guard let first = pending.first else { return }
    let task = DispatchWorkItem { [weak self] in self?.updatePending() }
    expiry = task
    DispatchQueue.main.asyncAfter(deadline: first.deadline, execute: task)
  }

  private func validRepo(_ value: String) -> Bool {
    guard value.utf8.count <= 2048,
          value.range(of: #"(?i)[\\?#\s]|%(?![a-f0-9]{2})|%(?:0.|1.|7f|25|2e|2f|5c)|/\.{1,2}(?:/|$)"#, options: .regularExpression) == nil,
          value.range(of: #"^https://[a-zA-Z0-9.-]{1,253}(?::[1-9][0-9]{0,4})?(?:/|$)"#, options: .regularExpression) != nil,
          let url = URL(string: value), (url.port ?? 443) <= 65535, let host = url.host?.lowercased(),
          host.range(of: #"\.[a-z][a-z0-9-]*$"#, options: .regularExpression) != nil,
          host.range(of: #"\.(?:local|localhost|lan|internal)$"#, options: .regularExpression) == nil else { return false }
    return host.components(separatedBy: ".").allSatisfy {
      $0.range(of: #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil
    }
  }

  private func callbackKind(_ value: String) -> Kind? {
    guard value.utf8.count <= 8192 else { return nil }
    if value.hasPrefix("superxd-manga:") {
      guard value.range(of: #"^superxd-manga://(?:oauth/(?:bangumi|mangabaka|anilist|myanimelist|shikimori)[?#]|add-repo\?)[^\x00-\x20\x7f]+\z"#, options: .regularExpression) != nil else { return nil }
      return value.hasPrefix("superxd-manga://oauth/") ? .mangaAuth : .mangaRepo
    }
    let repo = value.hasPrefix("superxd-plugins://add-repo?")
    guard repo ? value.utf8.count <= 4096 : value.hasPrefix("superxd-anime://oauth/bangumi?"),
          value.range(of: #"[^\x21-\x7e]|[#\\]"#, options: .regularExpression) == nil,
          let separator = value.firstIndex(of: "?") else { return nil }
    let parts = value[value.index(after: separator)...].split(separator: "&", omittingEmptySubsequences: false)
    guard (2...3).contains(parts.count) else { return nil }
    var fields = [String: String]()
    for part in parts {
      let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard pair.count == 2, fields[String(pair[0])] == nil,
            let field = String(pair[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
            !field.isEmpty, field.range(of: #"[^\x21-\x7e]|\\"#, options: .regularExpression) == nil else { return nil }
      fields[String(pair[0])] = field
    }
    if repo {
      guard validRepo(fields["url"] ?? ""),
            fields.count == 2 || fields["fingerprint"]?.range(of: "^[a-fA-F0-9]{64}$", options: .regularExpression) != nil else { return nil }
      switch fields["module"] {
      case "anime": return .animeRepo
      case "manga": return .mangaRepo
      default: return nil
      }
    }
    guard fields["code"] != nil, fields["state"]?.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil,
          fields.count == 2 || fields["iss"] == "https://bgm.tv" else { return nil }
    return .animeAuth
  }

  // 同协议但不匹配的链接直接丢弃，避免转发给其他插件。支付宝等其它协议继续正常分发。
  func consume(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), ["superxd-manga", "superxd-plugins", "superxd-anime"].contains(scheme) else { return false }
    let value = url.absoluteString
    guard let kind = callbackKind(value) else { return true }
    if ready {
      channel?.invokeMethod("callback", arguments: value)
    } else {
      updatePending(Pending(kind: kind, value: value, deadline: .now() + 600))
    }
    return true
  }
}
