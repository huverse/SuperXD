import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_symbols.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';

// [人工决策-2026-10-26 21:47:04] iOS 上的液态玻璃全部换成苹果官方组件（用户选定「换成系统组件」，原生侧见 ios/Runner/NativeDialogs.swift 与 NativeGlassViews.swift）：
// 底栏是系统 UITabBar，⋯ 菜单是系统 UIMenu，确认与提示是系统弹窗；玻璃的清透或着色、降低透明度等都跟随系统设置，应用里不再有玻璃档位。
// 这一条取代 iOS 上的 10-02、10-14 玻璃档位与限档、09-27 与 09-29 底栏拖动、10-04 与 10-19 弹窗按钮排布（安卓照旧）。
// [人工决策-2026-10-27 00:26:51] 真机上平台视图里的系统玻璃取不到 Flutter 画出的背景、每帧多合成一层、转场时跟着挪位置掉帧，改为（用户选定「底栏真玻璃，其余自绘」）：
// 系统组件只留底栏（直接挂在 Flutter 视图上，见 NativeTabBar）与系统弹出的弹窗、菜单、日期选择、分享面板；
// 顶栏圆钮、弹窗与弹层的底、提示条由 Flutter 画磨砂（campus_glass_tier.dart 在 iOS 上固定磨砂档），开关、滑杆用 Flutter 的 iOS 样式控件（campus_glass_controls.dart）。
// 上一条里顶栏系统玻璃按钮、系统开关滑杆、垫系统玻璃的做法就此取消；iOS 上仍没有玻璃档位。
// 测试默认按安卓跑；要测 iOS 分支时设 debugDefaultTargetPlatformOverride。
bool get campusIos => defaultTargetPlatform == TargetPlatform.iOS;

// [人工决策-2026-12-14 20:50:49] 取代 12-10 的鸿蒙浮层选择。系统菜单忽略锚点、长列表丢失图标和警示色，
// 系统提示与自定义弹窗风格不一，确认也无法沿用遮罩关闭策略。鸿蒙用 Flutter 锚定菜单与玻璃弹窗，
// 保留系统日期滚轮、外观同步与下述 HdsTabs。iOS 的系统组件选择不变。
// 官方 Flutter 无 TargetPlatform.ohos，按运行系统判别。
bool get campusOhos => debugCampusOhosOverride ?? Platform.operatingSystem == 'ohos';
@visibleForTesting
bool? debugCampusOhosOverride;

bool get campusNativeMenu => campusIos;
bool get campusNativeAlert => campusIos;
bool get campusNativeDatePicker => campusIos || campusOhos;

// 兼容原有引用，表示有原生浮层需要同步外观。具体控件分别判断上面的能力。
bool get campusNativeOverlay => campusIos || campusOhos;

// [人工决策-2026-11-09 20:07:11] 系统底栏只在 iOS 26 起用（Liquid Glass 悬浮底栏）；iOS 16–18 改用应用自绘的悬浮玻璃底栏（同安卓的 DragNavigationBar，
// 用户选定，没选「仍用系统底栏只改外观」）：旧系统的 UITabBar 是贴底整条的白底加分割线，同应用里的悬浮玻璃对不上（11-09 iOS 18 截图），
// 而 iOS 26 以前系统本来就没有玻璃底栏。自绘底栏照旧保留 iOS 习惯：点栏直接切、再点当前项回这一栏首页或滚回顶部。上一条的「底栏真玻璃」只在 iOS 26 起成立。
// [人工决策-2026-12-10 22:45:00] 原生鸿蒙基于 HUAWEI Mate 80 Pro Max（API 26 Release）同屏真机 A/B 实测，用户选定 API 23+ 启用外挂原生 HdsTabs
// （悬浮沉浸光感真玻璃折射 + 智感握姿左右跟手 + 温控自动降级，原生侧在 ohos/entry/.../SuperXdTabBarPlugin.ets 与 Index.ets），
// API 17–22 自动回退自绘果冻 DragNavigationBar，与 iOS 26 / 16–18 架构完全对称。
bool get campusSystemTabBar => (campusIos && campusIosVersion >= 26) || (campusOhos && campusOhosApiVersion >= 23);

// 鸿蒙 SDK API 级别：启动时由 watchNativeLowPower 经 superxd/native_ui 的 materialInfo 写入精确的 deviceInfo.sdkApiVersion；
// 在通道返回前按 Platform.operatingSystemVersion（如 OpenHarmony-7.0.0.130 → 26、6.1.x → 23）做同步兜底。
int get campusOhosApiVersion => debugCampusOhosApiVersion ?? _ohosApiVersion.value;
ValueListenable<int> get campusOhosApiChanges => _ohosApiVersion;
@visibleForTesting
int? debugCampusOhosApiVersion;
final _ohosApiVersion = ValueNotifier<int>(_parseOhosApiFallback(Platform.operatingSystem == 'ohos' ? Platform.operatingSystemVersion : ''));

int _parseOhosApiFallback(String osVersion) {
  final match = RegExp(r'(\d+)\.(\d+)').firstMatch(osVersion);
  if (match == null) return 0;
  final major = int.tryParse(match.group(1) ?? '') ?? 0;
  final minor = int.tryParse(match.group(2) ?? '') ?? 0;
  if (major >= 7) return 26;
  if (major == 6 && minor >= 1) return 23;
  return 0;
}

// iOS 主版本号，只在真跑在 iOS 上时读系统（Platform.operatingSystemVersion 形如「Version 18.4.1 (Build 22E252)」）；
// 测试与安卓上模拟 iOS 时当作最新系统，测试要模拟旧系统时设 debugCampusIosVersion。
int get campusIosVersion => debugCampusIosVersion ?? _iosVersion;
@visibleForTesting
int? debugCampusIosVersion;
final _iosVersion = Platform.isIOS ? int.tryParse(RegExp(r'\d+').firstMatch(Platform.operatingSystemVersion)?.group(0) ?? '') ?? 26 : 26;

const _nativeUi = MethodChannel('superxd/native_ui');

// 鸿蒙只传播放器的意图。设备折叠和窗口切换时由同一份原生策略重新计算。
Future<void> setOhosCinemaLandscape(bool landscape) =>
    _nativeUi.invokeMethod<void>('cinemaLandscape', {'landscape': landscape});

// 系统弹窗的一个按钮：cancel 是取消（系统放在固定位置），destructive 是警示红，preferred 是主操作（加粗）。
class NativeAlertAction {
  const NativeAlertAction(this.title, {this.cancel = false, this.destructive = false, this.preferred = false});
  final String title;
  final bool cancel;
  final bool destructive;
  final bool preferred;
}

// 弹系统弹窗，返回点的是第几个按钮；系统弹窗点空白关不掉，只能点按钮。
Future<int?> showNativeAlert({String? title, String? message, required List<NativeAlertAction> actions}) async {
  try {
    return await _nativeUi.invokeMethod<int>('alert', {
      'title': title,
      'message': message,
      'actions': [
        for (final action in actions) {'title': action.title, 'style': action.cancel ? 'cancel' : action.destructive ? 'destructive' : 'default', 'preferred': action.preferred},
      ],
    });
  } catch (error, stack) {
    campusLog('[NativeUi] action=alert errorType=${error.runtimeType}\n$stack');
    return null;
  }
}

// 系统菜单的一项。
class NativeMenuEntry {
  const NativeMenuEntry(this.title, {this.icon, this.destructive = false, this.checked = false});
  final String title;
  final IconData? icon;
  final bool destructive;
  final bool checked;
}

// 从 rect（全局逻辑坐标）处弹系统菜单，返回点的是第几项，点空白关掉为空。
Future<int?> showNativeMenu(Rect rect, List<NativeMenuEntry> entries) async {
  try {
    return await _nativeUi.invokeMethod<int>('menu', {
      'rect': [rect.left, rect.top, rect.width, rect.height],
      'items': [
        for (final entry in entries) {'title': entry.title, 'symbol': campusSymbol(entry.icon), 'destructive': entry.destructive, 'checked': entry.checked},
      ],
    });
  } catch (error, stack) {
    campusLog('[NativeUi] action=menu errorType=${error.runtimeType}\n$stack');
    return null;
  }
}

String _isoDay(DateTime day) => '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';

// 鸿蒙滚轮直接传递年月日。iOS 底部面板使用 UIDatePicker 的 inline 样式，导航栏左边「取消」、右边 confirm。
// iOS 只取年月日：按 timeZone（IANA 名）的公历换算，日历里标的「今天」也按它；返回选中那天（本地零点，同 Material 日期选择），取消为空。
Future<DateTime?> showNativeDatePicker({required String title, required String confirm, required DateTime initial, required DateTime first, required DateTime last, required String timeZone}) async {
  try {
    final picked = await _nativeUi.invokeMethod<String>('date', {
      'title': title,
      'confirm': confirm,
      'initial': _isoDay(initial),
      'first': _isoDay(first),
      'last': _isoDay(last),
      'timeZone': timeZone,
    });
    return picked == null ? null : DateTime.parse(picked);
  } catch (error, stack) {
    campusLog('[NativeUi] action=date errorType=${error.runtimeType}\n$stack');
    return null;
  }
}

// 让系统组件（弹窗、菜单、玻璃、分享面板）跟应用的深浅色与控件激活色走，而不是跟系统：应用可以固定浅色或深色。
// 组合根套在 MaterialApp.builder 里，配色或深浅色一变就同步一次。
class NativeAppearanceSync extends StatefulWidget {
  const NativeAppearanceSync({super.key, required this.themeMode, required this.child});
  final ThemeMode themeMode;
  final Widget child;

  @override
  State<NativeAppearanceSync> createState() => _NativeAppearanceSyncState();
}

class _NativeAppearanceSyncState extends State<NativeAppearanceSync> {
  (ThemeMode?, bool, int)? _sent;

  @override
  void didUpdateWidget(NativeAppearanceSync oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (campusOhos && oldWidget.themeMode != widget.themeMode) _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (campusNativeOverlay) _sync();
  }

  void _sync() {
    var palette = CampusPalette.of(context);
    final mode = campusOhos ? widget.themeMode : null;
    if (mode != null) {
      // 鸿蒙会把应用覆盖色回传给 Flutter。即便颜色相同，也必须单独同步是否跟随系统。
      final brightness = switch (mode) {
        ThemeMode.system => MediaQuery.platformBrightnessOf(context),
        ThemeMode.light => Brightness.light,
        ThemeMode.dark => Brightness.dark,
      };
      palette = CampusPalette.byId(palette.id, brightness: brightness);
    }
    final look = (mode, palette.isDark, palette.accent.toARGB32());
    if (look == _sent) return;
    _sent = look;
    _nativeUi.invokeMethod<void>('appearance', {
      if (mode != null) 'mode': mode.name,
      'dark': look.$2,
      'tint': look.$3,
    }).catchError((Object error, StackTrace stack) {
      if (_sent == look) _sent = null;
      campusLog('[NativeUi] action=appearance errorType=${error.runtimeType}\n$stack');
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// 低电量模式（iOS 的低电量模式、安卓的省电模式）：开着时装饰动效停下（见 campus_motion.dart 的 CampusMotion，同苹果建议低电量时减少动画）。
// 原生在开关时发 lowPower 过来；当前状态由组合根启动时经 watchNativeLowPower 要一次（测试里不向原生要）。
// 锁屏解锁或从后台切回前台重建 SurfaceView 时，原生亦经同一通道发回 surfaceWake，立即请求强制帧并唤醒交换链，避免等待数秒白屏。
final ValueNotifier<bool> _lowPower = ValueNotifier(false);
final ValueNotifier<int> _surfaceWake = ValueNotifier(0);
bool _nativeUiBound = false;

void _ensureNativeUiHandler() {
  if (_nativeUiBound) return;
  _nativeUiBound = true;
  _nativeUi.setMethodCallHandler((call) async {
    if (call.method == 'lowPower') {
      _lowPower.value = call.arguments == true;
    } else if (call.method == 'surfaceWake') {
      _surfaceWake.value++;
      SchedulerBinding.instance.scheduleForcedFrame();
    }
  });
}

ValueListenable<bool> get nativeLowPower {
  _ensureNativeUiHandler();
  return _lowPower;
}

ValueListenable<int> get nativeSurfaceWake {
  _ensureNativeUiHandler();
  return _surfaceWake;
}

Future<void> watchNativeLowPower() async {
  _ensureNativeUiHandler();
  try {
    _lowPower.value = await _nativeUi.invokeMethod<bool>('lowPower') == true;
  } catch (error, stack) {
    campusLog('[NativeUi] action=lowPower errorType=${error.runtimeType}\n$stack');
  }
  if (campusOhos) {
    try {
      final info = await _nativeUi.invokeMapMethod<String, Object?>('materialInfo');
      final api = info?['sdkApiVersion'];
      if (api is num && api > 0) _ohosApiVersion.value = api.toInt();
    } catch (error, stack) {
      campusLog('[NativeUi] action=materialInfo errorType=${error.runtimeType}\n$stack');
    }
  }
}

// [人工决策-2026-12-26 19:55:00] 漫画（MangaPage）与动漫（AnimeShellPage）五栏底栏与主壳（ShellPage）共用同一套 NativeTabBar
// （鸿蒙 API 23+ 原生 HdsTabs 悬浮沉浸光感，iOS 26+ 原生 Liquid Glass UITabBar），进入多选操作条、键盘弹出、
// 浮层遮罩（含今天页罗盘与漫画 PIN 锁）或动漫切回普通影院时自动隐藏并无缝切换 Flutter 玻璃操作条；
// 推入与退出路由按平台曲线（鸿蒙全宽 campusSpringCurve、iOS CupertinoPageTransition）同步滑移，退栈后自动交还主壳接管。
// 系统底栏的一项。
class NativeTabItem {
  const NativeTabItem({
    required this.title,
    required this.icon,
    this.selectedIcon,
    this.badge = 0,
    this.dot = false,
    this.dotColor,
    this.accessibilityValue,
  });
  final String title;
  final IconData icon;
  final IconData? selectedIcon;
  final int badge;
  final bool dot;
  final Color? dotColor;
  final String? accessibilityValue;
}

// 系统底栏（[人工决策] 见文件头）：原生 UITabBar / HdsTabs 直接挂在 Flutter 视图之上（ios/Runner/NativeGlassViews.swift 与 ohos Index.ets），不是平台视图。
// 它总在 Flutter 内容之上，所以本组件逐帧把底栏该在的样子交给原生：
// - 推入与返回壳页时按对应平台曲线同步滑入/滑出；被上层页面盖住时，iOS 跟着左移三分之一、鸿蒙整屏随 campusSpringCurve 左移并精确裁剪交界；
// - 壳页上面开着弹窗、弹层、罗盘、PIN 锁等浮层（campusOverlayDepth / campusOverlayMountedDepth），或 active 为假 / 开屏未完时撤下；只有完全露出时才接点按。
// 本组件放在底栏壳的底部、高度同系统底栏：不画东西，只给读屏一排同样的按钮（系统底栏对读屏隐藏，免得读两遍）。
// 选中由 Dart 决定（点了先回 onSelected，切分支后 selected 跟着变）；onHeight 报系统排好的底栏总高（含底部安全区）。
class NativeTabBar extends StatefulWidget {
  // 鸿蒙首帧按 Index.ets 的 HdsTabs 栏高和下边距占位，不再叠加手势区。
  static const double hdsHeight = 56 + 22;

  const NativeTabBar({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    required this.onHeight,
    this.tint,
    this.revealed,
    this.reveal,
    this.shift,
    this.active = true,
  });
  final List<NativeTabItem> items;
  final int selected;
  final ValueChanged<int> onSelected;
  final ValueChanged<double> onHeight;
  final Color? tint;
  final ValueListenable<bool>? revealed;
  // 连续显形进度（0–1，优先于 revealed）：开屏溶解时逐帧同步给原生底栏，避免开屏退完才延迟跳出。
  final ValueListenable<double>? reveal;
  // 壳页被侧栏往右推了多少（theme 的 CampusSideDrawer.shift）：底栏跟着走，推开时不接点按。
  final ValueListenable<double>? shift;
  // 是否参与原生底栏接管：多选操作条、键盘弹出或电影院切回普通模式时置假，自动收起或交还下层壳。
  final bool active;

  // 推入页面时新页面与旧页面的曲线，同 Flutter 的 CupertinoPageTransition（campus_transitions.dart 的 iOS 转场也用这两个）；
  // 用 CampusRouteCurve 识别 ProxyAnimation / TrainHoppingAnimation 切轨，避免旧路由返回尾段立即推入新页时被锁死在 reverseCurve。
  static CampusRouteCurve enterCurve(Animation<double> parent) => CampusRouteCurve(parent: parent, curve: Curves.fastEaseInToSlowEaseOut, reverseCurve: Curves.fastEaseInToSlowEaseOut.flipped);
  static CampusRouteCurve leaveCurve(Animation<double> parent) => CampusRouteCurve(parent: parent, curve: Curves.linearToEaseOut, reverseCurve: Curves.easeInToLinear);
  // 鸿蒙页面并排平移曲线（同 campus_transitions.dart 的 _CampusPageSlide）。
  static CampusRouteCurve ohosCurve(Animation<double> parent) => CampusRouteCurve(parent: parent, curve: campusSpringCurve, reverseCurve: campusSpringCurve.flipped);

  @override
  State<NativeTabBar> createState() => _NativeTabBarState();
}

class _NativeTabBarState extends State<NativeTabBar> {
  static const _channel = MethodChannel('superxd/tab_bar');
  // 按挂载栈顺序记录所有 NativeTabBar，实际接管者由 _reconcileOwners 按路由存活、active 与在屏可见性动态仲裁：
  // 离屏或停用的栏不会抢占所有权，推入的五栏子壳退场完成后自动交还下层主壳。
  static final List<_NativeTabBarState> _owners = [];
  static _NativeTabBarState? _activeOwner;
  static int _ownerGeneration = 0;
  static bool _persistentBound = false;

  ModalRoute<Object?>? _route;
  ValueListenable<bool>? _gesture;
  Listenable? _leaveTracker;
  CampusRouteCurve? _ownEnter;
  CampusRouteCurve? _secEnter, _secLeave;
  bool _current = true;
  bool _tickerEnabled = true;
  double _width = 0;
  String? _sentLook;
  double? _sentShift, _sentCover, _sentOpacity;
  bool? _sentVisible, _sentInteractive;

  static void _ensurePersistentCallback() {
    if (_persistentBound) return;
    _persistentBound = true;
    SchedulerBinding.instance.addPersistentFrameCallback((_) {
      if (_owners.isEmpty) return;
      _reconcileOwners();
    });
  }

  static void _reconcileOwners() {
    _NativeTabBarState? next;
    for (var i = _owners.length - 1; i >= 0; i--) {
      final candidate = _owners[i];
      if (candidate._canClaimOwnership) {
        next = candidate;
        break;
      }
    }
    final prev = _activeOwner;
    // 普通不透明整页盖在壳页之上停稳时，Overlay 会关闭下层 TickerMode；
    // 若当前所有权本来就在该壳页，则保持挂载并用 cover=0 裁掉，避免返回时重新 show 触发 0→1 淡入；
    // 若所有权不在该壳页（例如上层五栏页进入多选或切回普通模式），下层壳页不得抢占接管。
    if (next == null && prev != null && prev._canHoldOwnership) {
      next = prev;
    }
    if (identical(prev, next)) {
      if (next != null) {
        next._show();
        next._sync();
      }
      return;
    }
    _ownerGeneration++;
    _activeOwner = next;
    if (next == null) {
      _channel.setMethodCallHandler(null);
      prev?._invoke('hide');
      return;
    }
    next._restoreOwnership();
  }

  bool get _routeEligible {
    final route = _route;
    if (route == null) return true;
    if (route.isActive) return true;
    final anim = route.animation;
    return anim != null && !anim.isDismissed;
  }

  bool get _coveredByPushedRoute {
    final route = _route;
    if (route == null || !route.isActive) return false;
    final secondary = route.secondaryAnimation;
    return secondary != null && !secondary.isDismissed;
  }

  bool get _isOffstage {
    var hidden = false;
    context.visitAncestorElements((element) {
      final ancestor = element.widget;
      if ((ancestor is Offstage && ancestor.offstage) ||
          (ancestor is SliverOffstage && ancestor.offstage)) {
        hidden = true;
        return false;
      }
      final ro = element.renderObject;
      if ((ro is RenderOffstage && ro.offstage) ||
          (ro is RenderSliverOffstage && ro.offstage)) {
        hidden = true;
        return false;
      }
      return true;
    });
    if (hidden) return true;
    var node = context.findRenderObject();
    while (node != null) {
      if ((node is RenderOffstage && node.offstage) ||
          (node is RenderSliverOffstage && node.offstage)) {
        return true;
      }
      final parent = node.parent;
      if (parent is RenderIndexedStack) {
        final idx = parent.index;
        if (idx == null) return true;
        var child = parent.firstChild;
        var i = 0;
        while (child != null && !identical(child, node)) {
          child = parent.childAfter(child);
          i++;
        }
        if (child == null || idx != i) return true;
      }
      node = parent;
    }
    return false;
  }

  bool get _canClaimOwnership =>
      mounted &&
      widget.active &&
      _tickerEnabled &&
      _routeEligible &&
      !_isOffstage;

  bool get _canHoldOwnership =>
      mounted &&
      widget.active &&
      _routeEligible &&
      !_isOffstage &&
      (_tickerEnabled || _coveredByPushedRoute);

  void _bindChannel() {
    final generation = _ownerGeneration;
    _channel.setMethodCallHandler((call) async {
      if (!mounted || !identical(_activeOwner, this) || _ownerGeneration != generation) return;
      if (call.method == 'select') {
        final raw = call.arguments;
        if (raw is! int || !widget.active || _sentInteractive != true) return;
        if (raw < 0 || raw >= widget.items.length) return;
        widget.onSelected(raw);
      } else if (call.method == 'height') {
        final raw = call.arguments;
        if (raw is num) widget.onHeight(raw.toDouble());
      }
    });
  }

  void _restoreOwnership() {
    _sentLook = null;
    _sentShift = null;
    _sentCover = null;
    _sentOpacity = null;
    _sentVisible = null;
    _sentInteractive = null;
    _bindChannel();
    _show();
    _sync();
  }

  @override
  void initState() {
    super.initState();
    _owners.add(this);
    _ensurePersistentCallback();
    widget.revealed?.addListener(_onSignal);
    widget.reveal?.addListener(_onSignal);
    widget.shift?.addListener(_onSignal);
    campusOverlayDepth.addListener(_onSignal);
    campusOverlayMountedDepth.addListener(_onSignal);
    campusPrivacyMaskDepth.addListener(_onSignal);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _width = MediaQuery.sizeOf(context).width;
    _current = ModalRoute.isCurrentOf(context) ?? true;
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    final route = ModalRoute.of(context);
    if (route != _route) {
      _unbind();
      _route = route;
      final own = route?.animation;
      if (own != null) {
        own.addListener(_onSignal);
        own.addStatusListener(_status);
        _ownEnter = campusIos ? NativeTabBar.enterCurve(own) : NativeTabBar.ohosCurve(own);
      }
      final secondary = route?.secondaryAnimation;
      if (secondary != null) {
        secondary.addListener(_onSignal);
        secondary.addStatusListener(_status);
        _secEnter = campusIos ? NativeTabBar.enterCurve(secondary) : NativeTabBar.ohosCurve(secondary);
        _secLeave = campusIos ? NativeTabBar.leaveCurve(secondary) : NativeTabBar.ohosCurve(secondary);
      }
      if (!campusIos && route != null) {
        _leaveTracker = campusRouteLeaveTracker(route);
        _leaveTracker?.addListener(_onSignal);
      }
      _gesture = route?.navigator?.userGestureInProgressNotifier;
      _gesture?.addListener(_onSignal);
    }
    _reconcileOwners();
  }

  @override
  void didUpdateWidget(NativeTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revealed != widget.revealed) {
      oldWidget.revealed?.removeListener(_onSignal);
      widget.revealed?.addListener(_onSignal);
    }
    if (oldWidget.reveal != widget.reveal) {
      oldWidget.reveal?.removeListener(_onSignal);
      widget.reveal?.addListener(_onSignal);
    }
    if (oldWidget.shift != widget.shift) {
      oldWidget.shift?.removeListener(_onSignal);
      widget.shift?.addListener(_onSignal);
    }
    _reconcileOwners();
  }

  void _unbind() {
    _route?.animation?.removeListener(_onSignal);
    _route?.animation?.removeStatusListener(_status);
    _route?.secondaryAnimation?.removeListener(_onSignal);
    _route?.secondaryAnimation?.removeStatusListener(_status);
    _leaveTracker?.removeListener(_onSignal);
    _leaveTracker = null;
    _gesture?.removeListener(_onSignal);
    _ownEnter?.dispose();
    _secEnter?.dispose();
    _secLeave?.dispose();
    _ownEnter = _secEnter = _secLeave = null;
  }

  @override
  void dispose() {
    _unbind();
    widget.revealed?.removeListener(_onSignal);
    widget.reveal?.removeListener(_onSignal);
    widget.shift?.removeListener(_onSignal);
    campusOverlayDepth.removeListener(_onSignal);
    campusOverlayMountedDepth.removeListener(_onSignal);
    campusPrivacyMaskDepth.removeListener(_onSignal);
    final wasActive = identical(_activeOwner, this);
    _owners.remove(this);
    if (wasActive) {
      _ownerGeneration++;
      _activeOwner = null;
      _NativeTabBarState? next;
      for (var i = _owners.length - 1; i >= 0; i--) {
        if (_owners[i]._canClaimOwnership) {
          next = _owners[i];
          break;
        }
      }
      if (next != null) {
        _activeOwner = next;
        next._restoreOwnership();
      } else {
        _channel.setMethodCallHandler(null);
        _invoke('hide');
      }
    }
    super.dispose();
  }

  void _onSignal() {
    if (!mounted) return;
    _reconcileOwners();
  }

  void _status(AnimationStatus _) {
    if (!mounted) return;
    _reconcileOwners();
  }

  void _invoke(String method, [Object? arguments]) => _channel.invokeMethod<void>(method, arguments).catchError((Object error, StackTrace stack) {
    campusLog('[NativeTabBar] action=$method errorType=${error.runtimeType}\n$stack');
  });

  void _show() {
    if (!identical(_activeOwner, this)) return;
    final look = {
      'selected': widget.selected,
      'tint': widget.tint?.toARGB32(),
      'items': [
        for (final item in widget.items)
          {
            'title': item.title,
            'symbol': campusSymbol(item.icon),
            'selectedSymbol': campusSelectedSymbol(item.icon, selectedIcon: item.selectedIcon),
            'badge': item.badge,
            'dot': item.dot,
            if (item.dotColor != null) 'dotColor': item.dotColor!.toARGB32(),
          },
      ],
    };
    final encoded = jsonEncode(look);
    if (encoded == _sentLook) return;
    _sentLook = encoded;
    _invoke('show', look);
  }

  // 推入本页时随本路由动画从右滑入/退栈滑出；被上层页面盖住时按平台曲线（iOS 移 1/3、鸿蒙整屏随 campusSpringCurve）退让并裁剪交界；
  // 上层盖有弹窗、弹层、罗盘、PIN 锁或开屏未完时撤下不接点按。
  void _sync() {
    if (!mounted || !identical(_activeOwner, this)) return;
    final ownAnim = _route?.animation;
    final secondary = _route?.secondaryAnimation;
    final following = _gesture?.value ?? false;

    final ownMoving = ownAnim != null && !ownAnim.isCompleted;
    final ownEnter = !ownMoving
        ? 1.0
        : following
            ? ownAnim.value.clamp(0.0, 1.0)
            : (_ownEnter?.value ?? ownAnim.value).clamp(0.0, 1.0);

    final multiLeave = !campusIos && _route != null
        ? campusRouteMultiLeaveProgress(_route!, following: following)
        : null;
    final pushed = (secondary != null && !secondary.isDismissed) || (multiLeave != null && multiLeave > 0);
    final secEnter = !pushed
        ? 0.0
        : following
            ? (secondary?.value ?? 0.0).clamp(0.0, 1.0)
            : (_secEnter?.value ?? secondary?.value ?? 0.0).clamp(0.0, 1.0);
    final secLeave = multiLeave != null
        ? multiLeave.clamp(0.0, 1.0)
        : !pushed
            ? 0.0
            : following
                ? (secondary?.value ?? 0.0).clamp(0.0, 1.0)
                : (_secLeave?.value ?? secondary?.value ?? 0.0).clamp(0.0, 1.0);

    final overlayCovered =
        campusOverlayDepth.value > 0 ||
        campusOverlayMountedDepth.value > 0 ||
        campusPrivacyMaskDepth.value > 0;
    final reveal = (widget.reveal?.value ?? ((widget.revealed?.value ?? true) ? 1.0 : 0.0)).clamp(0.0, 1.0);
    final ownAnimating = ownAnim != null && !ownAnim.isCompleted && !ownAnim.isDismissed;
    final routeVisible = _current || pushed || ownAnimating;
    final visible = !overlayCovered && reveal > 0.0 && routeVisible;
    final opacity = visible ? reveal : 0.0;
    final drawer = widget.shift?.value ?? 0.0;

    final double shift;
    final double cover;
    if (campusIos) {
      shift = drawer + _width * (1 - ownEnter) - _width * secLeave / 3;
      cover = _width * (1 - secEnter);
    } else {
      shift = drawer + _width * (1 - ownEnter) - _width * secLeave;
      cover = _width * (1 - secLeave);
    }

    final interactive = !overlayCovered && !pushed && !ownMoving && _current && drawer == 0;
    if (shift == _sentShift && cover == _sentCover && visible == _sentVisible && interactive == _sentInteractive && opacity == _sentOpacity) return;
    _sentShift = shift;
    _sentCover = cover;
    _sentVisible = visible;
    _sentInteractive = interactive;
    _sentOpacity = opacity;
    _invoke('geometry', <String, Object>{
      'shift': shift,
      'cover': cover,
      'visible': visible,
      'interactive': interactive,
      if (visible && opacity < 1.0) 'opacity': opacity,
    });
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    excluding: !widget.active,
    child: Row(children: [
      for (final (index, item) in widget.items.indexed)
        Expanded(
          child: Semantics(
            button: true,
            selected: index == widget.selected,
            label: item.title,
            value: item.accessibilityValue,
            onTap: () => widget.onSelected(index),
            child: const SizedBox.expand(),
          ),
        ),
    ]),
  );
}

// 感知路由代理切轨的双向曲线包装：同一条底层路由动画中途折返（如推入半途立刻 pop）保持原曲线防位置突变；
// 当 secondaryAnimation（ProxyAnimation / TrainHoppingAnimation）从正在退出的旧路由切到新推入路由时立即重取新源方向，
// 修复 Flutter 原生 CurvedAnimation 在 reverse → forward 不经 dismissed 直接切轨时永久锁死 reverseCurve 的缺陷。
class CampusRouteCurve extends Animation<double> with AnimationWithParentMixin<double> {
  CampusRouteCurve({required this.parent, required this.curve, this.reverseCurve}) {
    _syncSource();
    parent.addListener(_onTick);
    parent.addStatusListener(_onStatus);
  }

  @override
  final Animation<double> parent;
  final Curve curve;
  final Curve? reverseCurve;
  Animation<double>? _source;
  AnimationStatus? _direction;

  static Animation<double> _unwrap(Animation<double> animation) {
    var current = animation;
    while (true) {
      if (current is ProxyAnimation && current.parent != null) {
        current = current.parent!;
      } else if (current is TrainHoppingAnimation && current.currentTrain != null) {
        current = current.currentTrain!;
      } else {
        return current;
      }
    }
  }

  void _syncSource() {
    final next = _unwrap(parent);
    if (!identical(next, _source)) {
      _source = next;
      _direction = next.status.isAnimating ? next.status : null;
    } else if (!next.status.isAnimating) {
      _direction = null;
    } else {
      _direction ??= next.status;
    }
  }

  void _onTick() => _syncSource();
  void _onStatus(AnimationStatus _) => _syncSource();

  void dispose() {
    parent.removeListener(_onTick);
    parent.removeStatusListener(_onStatus);
  }

  @override
  double get value {
    _syncSource();
    final source = _source ?? parent;
    final t = source.value;
    if (t <= 0.0 || t >= 1.0) return t.clamp(0.0, 1.0);
    final useForward = reverseCurve == null || (_direction ?? source.status) != AnimationStatus.reverse;
    return (useForward ? curve : reverseCurve!).transform(t);
  }
}
