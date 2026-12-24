import AVKit
import Flutter
import UIKit

// AirPlay 只切换系统输出，不接收片源地址、请求头或离线文件。
@MainActor
final class AnimeCastBridge: NSObject, AVRoutePickerViewDelegate {
  private weak var active: AVRoutePickerView?
  private var pending: FlutterResult?

  func register(messenger: FlutterBinaryMessenger) {
    reset()
    FlutterMethodChannel(name: "superxd/anime_cast", binaryMessenger: messenger).setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "openCastPicker":
        guard let self, Thread.isMainThread else { result("failed"); return }
        self.open(result)
      case "openExternalPlayer":
        guard let self, Thread.isMainThread, let args = call.arguments as? [String: Any] else {
          result("failed")
          return
        }
        self.openExternalPlayer(args, result)
      case "renameExport":
        guard let args = call.arguments as? [String: String] else { result(false); return }
        DispatchQueue.global(qos: .utility).async {
          let renamed = (try? Self.renameExport(args)) ?? false
          DispatchQueue.main.async { result(renamed) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // 只认本轮导出回执与应用 Documents 下的普通文件。moveItem 遇同名拒绝覆盖。
  private nonisolated static func renameExport(_ args: [String: String]) throws -> Bool {
    let manager = FileManager.default
    guard let source = args["filename"], let name = args["displayName"], let raw = args["uri"],
          source.range(of: #"^Anime_[0-9a-f]{32}\.(mp4|zip|srt|vtt|ass|xml|json)\z"#, options: .regularExpression) != nil,
          name.utf8.count <= 240, name.contains(" - "), !name.hasPrefix("."),
          name.range(of: #"[/\\:*?"<>|#%\p{Cc}\p{Cf}]"#, options: .regularExpression) == nil,
          (name as NSString).pathExtension == (source as NSString).pathExtension,
          let directory = manager.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
    let current = directory.appendingPathComponent(source)
    guard raw == current.absoluteString,
          current.resolvingSymlinksInPath() == directory.resolvingSymlinksInPath().appendingPathComponent(source),
          try current.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return false }
    let target = directory.appendingPathComponent(name)
    do {
      try manager.moveItem(at: current, to: target)
    } catch CocoaError.fileWriteFileExists {
      let suffix = " (\(source.dropFirst(6).prefix(8)))"
      let alternate = target.deletingPathExtension().lastPathComponent + suffix + "." + target.pathExtension
      try manager.moveItem(at: current, to: directory.appendingPathComponent(alternate))
    }
    return true
  }

  // [人工决策-2026-12-24 17:20:00] 只启动用户选择的播放器。外部协议不改写媒体签名，
  // 不拼接 Cookie 等私有请求头。离线与 POST 清单只能交付本机根租约。
  private func openExternalPlayer(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard UIApplication.shared.applicationState == .active, active == nil,
          let player = args["player"] as? String, let raw = args["url"] as? String,
          !raw.contains("#"), raw.utf8.count <= 8192,
          animePublicURL(raw) != nil || validLease(raw) else {
      result("failed")
      return
    }
    // 作为另一个 URL 的查询项时，原串中的 +、&、% 等必须整体转义，不能重新解析签名参数。
    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
    guard let encoded = raw.addingPercentEncoding(withAllowedCharacters: safe) else {
      result("failed")
      return
    }
    let link: String
    switch player {
    case "vlc": link = "vlc-x-callback://x-callback-url/stream?url=" + encoded
    case "infuse": link = "infuse://x-callback-url/play?url=" + encoded
    case "senPlayer": link = "senplayer://x-callback-url/play?url=" + encoded
    case "nPlayer": link = "nplayer-" + raw
    default:
      result("unsupported")
      return
    }
    guard let url = URL(string: link) else { result("failed"); return }
    UIApplication.shared.open(url, options: [:]) { opened in
      result(opened ? "ok" : "unsupported")
    }
  }

  private func validLease(_ raw: String) -> Bool {
    let pattern = #"^http://127\.0\.0\.1:[1-9][0-9]{0,4}/[A-Za-z0-9_-]{22}/[A-Za-z0-9_-]{22}/0\.(m3u8|mp4|m4s|mp3|aac|m4a|webm|mkv|flv|ts|vtt|ac3|mov|bin)\z"#
    guard raw.range(of: pattern, options: .regularExpression) != nil,
          let port = URL(string: raw)?.port else { return false }
    return (1...65535).contains(port)
  }

  private func open(_ result: @escaping FlutterResult) {
    guard active == nil, UIApplication.shared.applicationState == .active,
          let presenter = UIApplication.shared.topViewController,
          !presenter.isBeingDismissed, !presenter.isBeingPresented,
          let view = presenter.viewIfLoaded, let window = view.window,
          window.isKeyWindow, !window.isHidden, let scene = window.windowScene, scene.activationState == .foregroundActive else {
      result("failed")
      return
    }
    let picker = AVRoutePickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
    picker.center = CGPoint(x: view.bounds.midX, y: view.safeAreaInsets.top + 22)
    picker.prioritizesVideoDevices = true
    picker.alpha = 0.02
    picker.isUserInteractionEnabled = false
    picker.delegate = self
    view.addSubview(picker)
    picker.layoutIfNeeded()
    guard let button = routeButton(in: picker), button.isEnabled else {
      picker.removeFromSuperview()
      result("unsupported")
      return
    }
    active = picker
    pending = result
    for name in [UIScene.didEnterBackgroundNotification, UIScene.didDisconnectNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(sceneClosed(_:)), name: name, object: scene)
    }
    button.sendActions(for: .touchUpInside)
    // 系统没有开始呈现时也要结束通道调用。短暂保留视图，避免窗口卸载丢失回调。
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, picker] in
      guard let self, self.active === picker, self.pending != nil else { return }
      self.reset()
    }
  }

  private func routeButton(in view: UIView) -> UIButton? {
    if let button = view as? UIButton { return button }
    for child in view.subviews {
      if let button = routeButton(in: child) { return button }
    }
    return nil
  }

  nonisolated func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.active === routePickerView else { return }
      let reply = self.pending
      self.pending = nil
      reply?("ok")
    }
  }

  nonisolated func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
    DispatchQueue.main.async { [weak self] in
      if let self, self.active === routePickerView { self.reset() }
    }
  }

  @objc private func sceneClosed(_ notification: Notification) {
    reset()
  }

  private func reset() {
    NotificationCenter.default.removeObserver(self)
    active?.delegate = nil
    active?.removeFromSuperview()
    active = nil
    let reply = pending
    pending = nil
    reply?("failed")
  }
}
