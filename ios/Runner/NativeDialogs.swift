import Flutter
import UIKit

// 系统弹窗、系统菜单、系统日期选择、外观同步与低电量模式（lib/theme/native_glass.dart 的 showNativeAlert、showNativeMenu、showNativeDatePicker、NativeAppearanceSync、nativeLowPower）。
// [人工决策-2026-10-26 21:47:04] iOS 上的玻璃换成苹果官方组件（用户选定「换成系统组件」）：确认与提示用 UIAlertController，⋯ 菜单用系统 UIMenu，
// 都由系统画 Liquid Glass、跟随系统的清透或着色与降低透明度等设置；应用里不再有玻璃档位。
final class NativeDialogs: NSObject {
  private var pendingMenu: MenuAnchorButton?
  private weak var activeDateSheet: DatePickerSheet?

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "superxd/native_ui", binaryMessenger: messenger)
    // 低电量模式开关时告诉 Dart，装饰动效（云雾流动等）跟着停下或恢复。
    _ = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
      channel.invokeMethod("lowPower", arguments: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return }
      let arguments = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "appearance":
        Self.applyAppearance(arguments)
        result(nil)
      case "alert":
        self.alert(arguments, result: result)
      case "menu":
        self.menu(arguments, result: result)
      case "date":
        self.date(arguments, result: result)
      case "lowPower":
        result(ProcessInfo.processInfo.isLowPowerModeEnabled)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // 应用自己有浅色、深色与跟随系统：系统组件（弹窗、菜单、玻璃、分享面板）按应用这一份显示，主题色同应用的控件激活色。
  private static func applyAppearance(_ arguments: [String: Any]) {
    let style: UIUserInterfaceStyle = arguments["dark"] as? Bool == true ? .dark : .light
    let tint = (arguments["tint"] as? Int).map(UIColor.init(argb:))
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      for window in scene.windows {
        window.overrideUserInterfaceStyle = style
        if let tint { window.tintColor = tint }
      }
    }
  }

  // 等待正在退场中的控制器（例如 UIMenu 刚关闭或上一个弹窗正在收起）结束后再弹出新模态控制器，避免 UIKit 静默丢弃 present() 导致 Dart 永久挂起。
  private func presentSafely(_ controller: UIViewController, attempt: Int = 0, onUnavailable: @escaping () -> Void) {
    guard let presenter = UIApplication.shared.topViewController else {
      onUnavailable()
      return
    }
    if presenter.isBeingDismissed || presenter.presentedViewController?.isBeingDismissed == true {
      guard attempt < 15 else {
        onUnavailable()
        return
      }
      if let coordinator = presenter.transitionCoordinator ?? presenter.presentedViewController?.transitionCoordinator {
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
          DispatchQueue.main.async {
            self?.presentSafely(controller, attempt: attempt + 1, onUnavailable: onUnavailable)
          }
        }
      } else {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
          self?.presentSafely(controller, attempt: attempt + 1, onUnavailable: onUnavailable)
        }
      }
      return
    }
    guard presenter.presentedViewController == nil else {
      onUnavailable()
      return
    }
    presenter.present(controller, animated: true)
  }

  // 操作按钮按 Dart 侧给的顺序；cancel 是取消（系统把它排在固定位置），destructive 是警示红，preferred 是主操作（加粗）。点哪个返回第几个。
  private func alert(_ arguments: [String: Any], result: @escaping FlutterResult) {
    guard UIApplication.shared.topViewController != nil, let actions = arguments["actions"] as? [[String: Any]] else {
      result(FlutterError(code: "NO_WINDOW", message: nil, details: nil))
      return
    }
    let controller = UIAlertController(title: arguments["title"] as? String, message: arguments["message"] as? String, preferredStyle: .alert)
    var answered = false
    for (index, action) in actions.enumerated() {
      let style: UIAlertAction.Style = switch action["style"] as? String {
      case "cancel": .cancel
      case "destructive": .destructive
      default: .default
      }
      let item = UIAlertAction(title: action["title"] as? String, style: style) { _ in
        guard !answered else { return }
        answered = true
        result(index)
      }
      controller.addAction(item)
      if action["preferred"] as? Bool == true { controller.preferredAction = item }
    }
    presentSafely(controller) {
      guard !answered else { return }
      answered = true
      result(FlutterError(code: "NO_WINDOW", message: nil, details: nil))
    }
  }

  // 系统菜单从 Dart 侧点的那个控件弹出：在它的位置放一个透明按钮挂上 UIMenu，用公开的 performPrimaryAction 打开（iOS 17.4 起，同 WebKit 的下拉框）；
  // 更早的系统改用从同一位置弹出的 action sheet（没有图标与勾）。点了哪项返回第几项，点空白关掉返回空。
  private func menu(_ arguments: [String: Any], result: @escaping FlutterResult) {
    guard let presenter = UIApplication.shared.topViewController, let host = presenter.view,
          let rect = arguments["rect"] as? [Double], rect.count == 4, let items = arguments["items"] as? [[String: Any]]
    else {
      result(FlutterError(code: "NO_WINDOW", message: nil, details: nil))
      return
    }
    let frame = host.convert(CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3]), from: host.window)
    pendingMenu?.finish(nil)
    if #available(iOS 17.4, *) {
      let button = MenuAnchorButton(frame: frame)
      button.onFinish = { [weak self, weak button] index in
        result(index)
        if self?.pendingMenu === button { self?.pendingMenu = nil }
        button?.isUserInteractionEnabled = false
        // 等 UIContextMenuInteraction 退场动画完成后再移除锚点视图，避免选中菜单项紧接着弹出系统面板时在退场途中拆掉交互宿主。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
          button?.removeFromSuperview()
        }
      }
      button.menu = UIMenu(children: items.enumerated().map { index, item in
        var attributes: UIMenuElement.Attributes = []
        if item["destructive"] as? Bool == true { attributes.insert(.destructive) }
        if item["disabled"] as? Bool == true { attributes.insert(.disabled) }
        return UIAction(title: item["title"] as? String ?? "", image: (item["symbol"] as? String).flatMap { UIImage(systemName: $0) }, attributes: attributes, state: item["checked"] as? Bool == true ? .on : .off) { [weak button] _ in
          button?.finish(index)
        }
      })
      host.addSubview(button)
      pendingMenu = button
      button.performPrimaryAction()
      return
    }
    let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
    var answered = false
    for (index, item) in items.enumerated() {
      let action = UIAlertAction(title: item["title"] as? String, style: item["destructive"] as? Bool == true ? .destructive : .default) { _ in
        guard !answered else { return }
        answered = true
        result(index)
      }
      action.isEnabled = item["disabled"] as? Bool != true
      sheet.addAction(action)
    }
    sheet.addAction(UIAlertAction(title: arguments["cancel"] as? String ?? "取消", style: .cancel) { _ in
      guard !answered else { return }
      answered = true
      result(nil)
    })
    sheet.popoverPresentationController?.sourceView = host
    sheet.popoverPresentationController?.sourceRect = frame
    presentSafely(sheet) {
      guard !answered else { return }
      answered = true
      result(nil)
    }
  }

  // 系统日期选择：底部面板里是系统日历，采用稳定高度 + UIScrollView 容器，切换大小月或年月滚轮时绝不在布局回调里递归重算 detent。
  // 只取年月日，按 Dart 侧给的时区的公历换算，来回都是 yyyy-MM-dd。
  private func date(_ arguments: [String: Any], result: @escaping FlutterResult) {
    guard activeDateSheet == nil else {
      result(nil)
      return
    }
    guard let presenter = UIApplication.shared.topViewController, let zone = (arguments["timeZone"] as? String).flatMap(TimeZone.init(identifier:)) else {
      result(FlutterError(code: "NO_WINDOW", message: nil, details: nil))
      return
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = zone
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    guard let initial = (arguments["initial"] as? String).flatMap(formatter.date(from:)), let first = (arguments["first"] as? String).flatMap(formatter.date(from:)),
          let last = (arguments["last"] as? String).flatMap(formatter.date(from:))
    else {
      result(FlutterError(code: "BAD_ARGUMENTS", message: nil, details: nil))
      return
    }
    let sheetWidth = max(presenter.view.bounds.width, 320)
    let sheet = DatePickerSheet(title: arguments["title"] as? String, confirm: arguments["confirm"] as? String ?? "完成", initial: initial, first: first, last: last, formatter: formatter, width: sheetWidth) { [weak self] value in
      self?.activeDateSheet = nil
      result(value)
    }
    activeDateSheet = sheet
    let navigation = UINavigationController(rootViewController: sheet)
    navigation.presentationController?.delegate = sheet
    let targetHeight = sheet.fittedHeight
    navigation.sheetPresentationController?.detents = [.custom { context in min(context.maximumDetentValue, targetHeight) }]
    navigation.sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
    // 若紧接在 UIMenu（如课表「••• → 开学日」）之后拉起，让当前 RunLoop 先完成菜单收起与状态清理再 present，避免与上下文菜单退场冲突。
    DispatchQueue.main.async { [weak self] in
      guard let self else {
        sheet.cancelWithoutDismiss()
        return
      }
      self.presentSafely(navigation) {
        sheet.cancelWithoutDismiss()
      }
    }
  }
}

// 系统日期选择的面板：导航栏左边系统的取消、右边确认，下面是系统日历（UIDatePicker 的 inline 样式）。点按钮或拉下面板都只回复一次，拉下算取消。
final class DatePickerSheet: UIViewController, UIAdaptivePresentationControllerDelegate {
  private let scrollView = UIScrollView()
  private let picker = UIDatePicker()
  private let confirmTitle: String
  private let formatter: DateFormatter
  private var reply: ((String?) -> Void)?
  // 面板稳定高度：按屏幕宽度预留导航栏 + 6 周日历/年月滚轮空间，由 UIScrollView 兜底特大字号与横屏，绝不在 viewDidLayoutSubviews 调 invalidateDetents。
  let fittedHeight: CGFloat

  init(title: String?, confirm: String, initial: Date, first: Date, last: Date, formatter: DateFormatter, width: CGFloat, reply: @escaping (String?) -> Void) {
    confirmTitle = confirm
    self.formatter = formatter
    self.reply = reply
    picker.datePickerMode = .date
    picker.preferredDatePickerStyle = .inline
    picker.calendar = formatter.calendar
    picker.timeZone = formatter.timeZone
    // 应用只有简体中文，日历的月份与星期跟应用一致，不跟系统语言。
    picker.locale = Locale(identifier: "zh_Hans_CN")
    picker.minimumDate = first
    picker.maximumDate = last
    picker.date = initial
    fittedHeight = max(460, min(540, width + 92))
    super.init(nibName: nil, bundle: nil)
    self.title = title
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  deinit {
    guard let callback = reply else { return }
    reply = nil
    DispatchQueue.main.async { callback(nil) }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    // iOS 26 起面板本身是系统玻璃，不铺底色；更早的系统铺系统底色。
    if #unavailable(iOS 26.0) { view.backgroundColor = .systemBackground }
    navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.finish(nil) })
    let confirm = UIBarButtonItem(title: confirmTitle, primaryAction: UIAction(title: confirmTitle) { [weak self] _ in
      guard let self else { return }
      self.finish(self.formatter.string(from: self.picker.date))
    })
    confirm.style = .done
    navigationItem.rightBarButtonItem = confirm
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.alwaysBounceVertical = false
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.contentInsetAdjustmentBehavior = .never
    picker.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scrollView)
    scrollView.addSubview(picker)
    let preferredWidth = picker.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32)
    preferredWidth.priority = .defaultHigh
    NSLayoutConstraint.activate([
      scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      scrollView.contentLayoutGuide.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
      picker.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
      picker.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -8),
      picker.centerXAnchor.constraint(equalTo: scrollView.contentLayoutGuide.centerXAnchor),
      picker.widthAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
      picker.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
      preferredWidth,
    ])
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    reply?(nil)
    reply = nil
  }

  func cancelWithoutDismiss() {
    guard let callback = reply else { return }
    reply = nil
    callback(nil)
  }

  private func finish(_ value: String?) {
    guard let callback = reply else { return }
    reply = nil
    if presentingViewController != nil || navigationController?.presentingViewController != nil {
      dismiss(animated: true) { callback(value) }
    } else {
      callback(value)
    }
  }
}

// 只用来挂菜单的透明按钮：菜单收起时（选了一项或点空白）结束这一次，只回复一次。
final class MenuAnchorButton: UIButton {
  var onFinish: ((Int?) -> Void)?
  private var chosen: Int?

  override init(frame: CGRect) {
    super.init(frame: frame)
    showsMenuAsPrimaryAction = true
    isAccessibilityElement = false
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func finish(_ index: Int?) {
    if index != nil { chosen = index }
    guard let onFinish else { return }
    if index == nil || chosen != nil {
      self.onFinish = nil
      onFinish(chosen)
    }
  }

  override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionAnimating?) {
    super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
    // 选中项的回调可能在收起动画之后才到：收起走完再多等一会儿，还没选才算点了空白。
    let settle = { [weak self] in DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self?.finish(nil) } }
    if let animator {
      animator.addCompletion(settle)
    } else {
      settle()
    }
  }
}

extension UIColor {
  convenience init(argb: Int) {
    self.init(red: CGFloat((argb >> 16) & 0xFF) / 255, green: CGFloat((argb >> 8) & 0xFF) / 255, blue: CGFloat(argb & 0xFF) / 255, alpha: CGFloat((argb >> 24) & 0xFF) / 255)
  }
}
