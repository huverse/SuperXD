import Flutter
import UIKit

final class MangaOAuthBridge: NSObject, FlutterSceneLifeCycleDelegate {
  private var channel: FlutterMethodChannel?
  private var ready = false
  private var pending: String?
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
      let value = self.pending
      self.pending = nil
      self.expiry?.cancel()
      self.expiry = nil
      self.ready = true
      result(value)
    }
  }

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions?) -> Bool {
    connectionOptions?.urlContexts.contains { self.consume($0.url) } ?? false
  }

  func scene(_ scene: UIScene, openURLContexts urlContexts: Set<UIOpenURLContext>) -> Bool {
    urlContexts.contains { self.consume($0.url) }
  }

  // 同协议但不匹配的链接直接丢弃，避免转发给其他插件。支付宝等其它协议继续正常分发。
  func consume(_ url: URL) -> Bool {
    guard url.scheme == "superxd-manga" else { return false }
    let value = url.absoluteString
    guard value.utf8.count <= 8192,
          value.range(of: #"^superxd-manga://(?:oauth/(?:bangumi|mangabaka|anilist|myanimelist|shikimori)[?#]|add-repo\?)[^\x00-\x20\x7f]+\z"#, options: .regularExpression) != nil
    else { return true }
    if ready {
      channel?.invokeMethod("callback", arguments: value)
    } else {
      pending = value
      expiry?.cancel()
      let task = DispatchWorkItem { [weak self] in self?.pending = nil }
      expiry = task
      DispatchQueue.main.asyncAfter(deadline: .now() + 600, execute: task)
    }
    return true
  }
}
