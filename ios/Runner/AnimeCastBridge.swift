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
        result("unsupported")
      default:
        result(FlutterMethodNotImplemented)
      }
    }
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
