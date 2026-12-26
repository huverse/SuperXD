import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';

@immutable
class CampusNavItem {
  const CampusNavItem({
    required this.label,
    required this.icon,
    this.selectedIcon,
    this.badge = 0,
    this.dot = false,
    this.dotColor,
    this.semanticHint,
  });

  final String label;
  final IconData icon;
  // 仅配了选中图标的栏目做图标形变。
  final IconData? selectedIcon;
  final int badge;
  final bool dot;
  final Color? dotColor;
  // 接在栏目名后的读屏提示。默认读出未读总数或新内容提示。
  final String? semanticHint;

  // 父页面切换分支时可能重建相同的栏目数据，内容没变的页签继续复用。
  (String, IconData, IconData?, int, bool, Color?, String?) get _content =>
      (label, icon, selectedIcon, badge, dot, dotColor, semanticHint);

  String? get _accessibilityValue =>
      semanticHint ?? (badge > 0 ? '$badge 条未读' : dot ? '有新的' : null);

  String get _semanticLabel {
    final hint = _accessibilityValue;
    return hint == null ? label : '$label，$hint';
  }
}

// 为漫画、动漫等多栏子壳统一订阅鸿蒙 API 校准与原生底栏实测高度；
// 安卓、iOS 16–18 与强制自绘场景不额外套 ListenableBuilder，保持原有子树与截图零差异。
class CampusAdaptiveNavScope extends StatelessWidget {
  const CampusAdaptiveNavScope({
    super.key,
    this.forceFlutter = false,
    required this.builder,
  });

  final bool forceFlutter;
  final Widget Function(BuildContext context, double? nativeHeight) builder;

  static final ValueNotifier<double?> _reportedHeight = ValueNotifier<double?>(null);

  @visibleForTesting
  static void resetReportedHeightForTest() => _reportedHeight.value = null;

  static double? resolveNativeHeight(BuildContext context, {bool forceFlutter = false}) {
    if (forceFlutter || !campusSystemTabBar) return null;
    return _reportedHeight.value ??
        (campusOhos ? NativeTabBar.hdsHeight : 49 + MediaQuery.paddingOf(context).bottom);
  }

  static void reportNativeHeight(double height) => _reportedHeight.value = height;

  @override
  Widget build(BuildContext context) {
    if (forceFlutter || (!campusOhos && !campusSystemTabBar)) {
      return builder(context, null);
    }
    return ListenableBuilder(
      listenable: campusOhos
          ? Listenable.merge([campusOhosApiChanges, _reportedHeight])
          : _reportedHeight,
      builder: (context, _) => builder(
        context,
        resolveNativeHeight(context, forceFlutter: forceFlutter),
      ),
    );
  }
}

// 统一适配系统底栏（iOS 26+ UITabBar / 鸿蒙 API 23+ HdsTabs）与自绘悬浮玻璃底栏：
// 启用系统底栏时挂载 NativeTabBar，进入多选操作条自动收起原生底栏并原地切出 Flutter 玻璃操作条；
// 其余平台直接回退既有 CampusFloatingBar + CampusNavigationBar。
class CampusAdaptiveNavigationBar extends StatelessWidget {
  const CampusAdaptiveNavigationBar({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    this.onReselected,
    required this.keyboard,
    this.active = true,
    this.nativeHeight,
    this.replacement,
    this.showReplacement = false,
    this.wrapFlutterMaterial = false,
    this.onNativeHeight,
  }) : assert(!showReplacement || replacement != null);

  final List<CampusNavItem> items;
  final int selected;
  final ValueChanged<int> onSelected;
  final ValueChanged<int>? onReselected;
  final bool keyboard;
  final bool active;
  final double? nativeHeight;
  final Widget? replacement;
  final bool showReplacement;
  final bool wrapFlutterMaterial;
  final ValueChanged<double>? onNativeHeight;

  @override
  Widget build(BuildContext context) {
    final height = nativeHeight;
    if (height == null) {
      final nav = CampusNavigationBar(
        items: items,
        selected: selected,
        onSelected: onSelected,
        onReselected: onReselected,
        replacement: replacement,
        showReplacement: showReplacement,
      );
      return CampusFloatingBar(
        count: items.length,
        keyboard: keyboard,
        replacement: showReplacement,
        child: wrapFlutterMaterial ? Material(type: MaterialType.transparency, child: nav) : nav,
      );
    }

    // 仅当前顶层路由响应键盘隐藏原生底栏：避免被上层搜索页盖住时受键盘高度影响触发 hide，返回时产生重建淡入。
    final isCurrentRoute = ModalRoute.isCurrentOf(context) ?? true;
    final showNative = active && (!keyboard || !isCurrentRoute) && !showReplacement;
    final nativeBar = Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      height: height,
      child: CampusToastAnchor(
        enabled: showNative,
        child: NativeTabBar(
          active: showNative,
          selected: selected,
          tint: CampusPalette.of(context).primary,
          items: [
            for (final item in items)
              NativeTabItem(
                title: item.label,
                icon: item.icon,
                selectedIcon: item.selectedIcon,
                badge: item.badge,
                dot: item.dot,
                dotColor: item.dotColor,
                accessibilityValue: item._accessibilityValue,
              ),
          ],
          onSelected: (index) {
            if (index == selected) {
              onReselected?.call(index);
            } else {
              onSelected(index);
            }
          },
          onHeight: onNativeHeight ?? CampusAdaptiveNavScope.reportNativeHeight,
        ),
      ),
    );

    return Positioned.fill(
      child: Stack(
        children: [
          nativeBar,
          if (showReplacement && replacement != null)
            CampusFloatingBar(
              count: items.length,
              keyboard: keyboard || !active,
              replacement: true,
              child: _CampusReplacementBar(
                child: wrapFlutterMaterial
                    ? Material(type: MaterialType.transparency, child: replacement!)
                    : replacement!,
              ),
            ),
        ],
      ),
    );
  }
}

class _CampusReplacementBar extends StatelessWidget {
  const _CampusReplacementBar({required this.child});
  final Widget child;

  // 沿用 CampusNavigationBar 的背景/前景分离结构：GlassPanel 仅承载空背景，
  // 防止打开批量操作弹窗或弹层后 campusOverlayDepth 变化导致 GlassPanel 切容器时卸载操作条上下文。
  @override
  Widget build(BuildContext context) => SizedBox(
    height: CampusNavigationBar.heightOf(context),
    child: Stack(
      fit: StackFit.expand,
      children: [
        const Positioned.fill(
          child: GlassPanel(
            edge: GlassEdge.top,
            floating: true,
            child: SizedBox.expand(),
          ),
        ),
        Padding(
          padding: CampusNavigationBar._insets,
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: CampusNavigationBar.labelMaxScale,
            child: child,
          ),
        ),
      ],
    ),
  );
}

// 主壳、漫画和鸿蒙对比页都按实际内容区宽度居中。键盘弹出时保留栏的状态，撤下提示条锚点。
class CampusFloatingBar extends StatelessWidget {
  const CampusFloatingBar({super.key, required this.count, required this.child, required this.keyboard, this.replacement = false});

  final int count;
  final Widget child;
  final bool replacement;
  // 用外层数据，Scaffold 会从 body 的 MediaQuery 移去键盘高度。
  final bool keyboard;

  static double reservedOf(BuildContext context, {double? nativeHeight}) {
    if (MediaQuery.viewInsetsOf(context).bottom > 0) return 0;
    return (nativeHeight ?? CampusNavigationBar.heightOf(context) + CampusNavigationBar.bottomOffsetOf(context)) + CampusGap.medium;
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Offstage(
        offstage: keyboard,
        child: TickerMode(
          enabled: !keyboard,
          child: Stack(
            children: [
              const CampusBottomBarMask(),
              Positioned(
                left: 0,
                right: 0,
                bottom: CampusNavigationBar.bottomOffsetOf(context),
                child: LayoutBuilder(builder: (context, constraints) => Center(
                  child: SizedBox(
                    width: CampusNavigationBar.widthOf(context, availableWidth: constraints.maxWidth, count: count, replacement: replacement),
                    child: CampusToastAnchor(enabled: !keyboard, child: child),
                  ),
                )),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// 悬浮栏下方的托底只混合主题背景色，滚动和点击交给下面的页面。
class CampusBottomBarMask extends StatelessWidget {
  const CampusBottomBarMask({super.key});

  @override
  Widget build(BuildContext context) {
    final color = CampusPalette.of(context).backgroundBottom;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      height: 92,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [color.withValues(alpha: 0), color.withValues(alpha: .42), color.withValues(alpha: .72)],
            ),
          ),
        ),
      ),
    );
  }
}

// 主壳的高度、拖动、光随指动与弹簧参数沿用 DragNavigationBar 的人工决策。
class CampusNavigationBar extends StatefulWidget {
  const CampusNavigationBar({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    this.onReselected,
    this.replacement,
    this.showReplacement = false,
  }) : assert(!showReplacement || replacement != null);

  final List<CampusNavItem> items;
  final int selected;
  final ValueChanged<int> onSelected;
  final ValueChanged<int>? onReselected;
  // 操作条只传图文，常驻与导航栏共用一个玻璃面板。
  final Widget? replacement;
  final bool showReplacement;

  static const labelMaxScale = 1.3;
  static const iconSize = 22.0;
  static const iconLabelGap = 3.0;
  static const labelStyle = TextStyle(fontSize: CampusFontSize.navLabel, height: 14 / 11);
  static const _insets = EdgeInsets.symmetric(horizontal: 8, vertical: 3);

  // 包含上下内边距的跑道外高。只让文字增高，图标、留白和基础触区不跟着缩放。
  static double heightOf(BuildContext context) {
    final growth = campusLineGrowth(
      context,
      style: labelStyle,
      textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: labelMaxScale),
    );
    return 56 + math.max(0.0, growth).ceilToDouble();
  }

  static double widthOf(
    BuildContext context, {
    required double availableWidth,
    required int count,
    bool replacement = false,
  }) {
    final compact = !replacement && count <= 4;
    final enlarged = MediaQuery.textScalerOf(context).scale(CampusFontSize.navLabel) > CampusFontSize.navLabel;
    final margin = compact && !enlarged ? CampusGap.section : CampusGap.large;
    final maxWidth = replacement ? 620.0 : (compact ? 328.0 : 376.0);
    return (availableWidth - 2 * margin).clamp(0.0, maxWidth);
  }

  static double bottomOffsetOf(BuildContext context) =>
      math.max(MediaQuery.paddingOf(context).bottom + CampusGap.small, 22.0);

  @override
  State<CampusNavigationBar> createState() => _CampusNavigationBarState();
}

class _CampusNavigationBarState extends State<CampusNavigationBar>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // 按住满 150ms 视为驻留选栏（松手直接按驻留槽位提交，同滑动松手）。
  static const _holdCommitDelay = Duration(milliseconds: 150);
  static const _velocityWindow = Duration(milliseconds: 60);
  int get _count => widget.items.length;
  int get _last => _count - 1;
  final _barKey = GlobalKey();
  late AnimationController _position;
  late final _jellyShellListenable = Listenable.merge([_jellyPress, _pullX, _pullY, _velocity]);

  void _initSlots() {
    assert(_count > 0 && widget.selected >= 0 && widget.selected < _count);
    _position = AnimationController(
      vsync: this,
      lowerBound: 0,
      upperBound: _last.toDouble(),
      value: widget.selected.toDouble(),
    )..addListener(_onPositionChanged);
    _activeTab = widget.selected;
    _activeSlots = List.generate(_count, (index) => ValueNotifier(index == _activeTab));
    _tabs = List.generate(_count, _slot);
  }

  Widget _slot(int index) => ValueListenableBuilder<bool>(
    valueListenable: _activeSlots[index],
    builder: (context, active, _) => _tab(widget.items[index], index, active, CampusPalette.of(context)),
  );

  void _disposeSlots() {
    _position.dispose();
    for (final slot in _activeSlots) {
      slot.dispose();
    }
  }

  // 点光源亮度进度：触指即刻柔和亮起，松手吸附回落时平滑消散。
  late final _lift = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 110),
    reverseDuration: const Duration(milliseconds: 240),
  );
  // 果冻弹性三轴物理控制器：按压充盈（_jellyPress）与二维边缘阻尼牵引（_pullX、_pullY），静息归零时完全旁路矩阵层。
  static final _jellyPressSpring = SpringDescription.withDampingRatio(mass: 1, stiffness: 1150, ratio: .95);
  static final _jellyReleaseSpring = SpringDescription.withDampingRatio(mass: 1, stiffness: 440, ratio: .56);
  static final _jellyPullReleaseSpring = SpringDescription.withDampingRatio(mass: 1, stiffness: 420, ratio: .58);
  static const _jellyTolerance = Tolerance(distance: .025, velocity: .35);
  late final _jellyPress = AnimationController.unbounded(vsync: this);
  late final _pullX = AnimationController.unbounded(vsync: this);
  late final _pullY = AnimationController.unbounded(vsync: this);
  late final Listenable _jellyRowListenable = Listenable.merge([
    _jellyPress,
    _pullX,
    _pullY,
  ]);
  // 外层跑道坐标系下的实时触点与快按落点锚定（仅驱动独立光晕画布重绘，不触发组件树 build）。
  final _pointerOuter = ValueNotifier<Offset?>(null);
  final _tapAnchorOuter = ValueNotifier<Offset?>(null);
  late int _committedIndex = widget.selected;
  late int _activeTab;
  late List<ValueNotifier<bool>> _activeSlots;
  late List<Widget> _tabs;
  int? _pointer;
  bool _dragging = false;
  bool _held = false;
  bool _tapCommitted = false;
  Timer? _holdTimer;
  bool _rtl = false;
  bool _initialized = false;
  SpringDescription? _travelSpring;
  Offset? _lastGlobal;
  // 拖动速度（每秒多少槽）：用 60ms 滑动窗口加停手帧衰减，滤掉停手时高采样率触控屏的微米级抖动尖峰。
  final _velocity = ValueNotifier<double>(0);
  final _samples = <({Duration time, double slot})>[];
  late final Ticker _decayTicker = createTicker(_onDecayTick);
  int _moveGeneration = 0;
  int _seenMoveGeneration = -1;
  Duration _stillSince = Duration.zero;
  Duration _lastTick = Duration.zero;

  double _slotFor(int index) => (_rtl ? _last - index : index).toDouble();
  int _indexAt(double slot) => _rtl ? _last - slot.round() : slot.round();
  double _slotAt(Offset global) {
    final box = _barKey.currentContext!.findRenderObject()! as RenderBox;
    final x = box.globalToLocal(global).dx;
    return (x / (box.size.width / _count) - .5).clamp(0.0, _last.toDouble());
  }

  Offset _outerAt(Offset global) {
    final box = _barKey.currentContext!.findRenderObject()! as RenderBox;
    return CampusNavigationBar._insets.topLeft + box.globalToLocal(global);
  }

  void _syncActiveTab({bool haptic = false}) {
    final next = (_dragging || _held) ? _indexAt(_position.value) : _committedIndex;
    if (next == _activeTab) return;
    // 跨槽只更新失活和激活两项，按压动画只驱动激活项的变换。
    _activeSlots[_activeTab].value = false;
    _activeSlots[next].value = true;
    _activeTab = next;
    if (haptic && _dragging) HapticFeedback.selectionClick();
  }

  void _pressJelly(Offset outer, Size outerSize) {
    if (!_lightEnabled(context)) return;
    _pullX.stop();
    _pullY.stop();
    _updatePull(outer, outerSize, immediate: true);
    _jellyPress.animateWith(
      SpringSimulation(_jellyPressSpring, _jellyPress.value, 1, _jellyPress.velocity, tolerance: _jellyTolerance),
    );
  }

  void _updatePull(Offset outer, Size outerSize, {bool immediate = false}) {
    if (outerSize.isEmpty || !_lightEnabled(context)) return;
    const insets = CampusNavigationBar._insets;
    final innerWidth = math.max(1.0, outerSize.width - insets.horizontal);
    final slotWidth = innerWidth / _count;
    final firstCenter = insets.left + .5 * slotWidth;
    final lastCenter = insets.left + (_count - .5) * slotWidth;
    final overX = outer.dx < firstCenter
        ? outer.dx - firstCenter
        : (outer.dx > lastCenter ? outer.dx - lastCenter : 0.0);
    final rawX = overX / 48.0;
    final targetX = rawX / (1 + rawX.abs());
    final rawY = (outer.dy - outerSize.height * .5) / 52.0;
    final targetY = rawY / (1 + rawY.abs());
    if (immediate) {
      _pullX.value = targetX * .55;
      _pullY.value = targetY * .55;
      return;
    }
    if ((targetX - _pullX.value).abs() >= .006 || (targetX == 0 && _pullX.value != 0)) {
      _pullX.value = targetX == 0 && _pullX.value.abs() < .01 ? 0 : _pullX.value * .35 + targetX * .65;
    }
    if ((targetY - _pullY.value).abs() >= .006 || (targetY == 0 && _pullY.value != 0)) {
      _pullY.value = targetY == 0 && _pullY.value.abs() < .01 ? 0 : _pullY.value * .35 + targetY * .65;
    }
  }

  void _releaseJelly({bool quickTap = false}) {
    if (!mounted || !_lightEnabled(context)) {
      _jellyPress.value = 0;
      _pullX.value = 0;
      _pullY.value = 0;
      return;
    }
    final pressVelocity = quickTap && _jellyPress.value < .65
        ? math.max(_jellyPress.velocity, 3.6)
        : _jellyPress.velocity;
    if (_jellyPress.value.abs() > .001 || pressVelocity.abs() > .01) {
      _jellyPress
          .animateWith(
            SpringSimulation(_jellyReleaseSpring, _jellyPress.value, 0, pressVelocity, tolerance: _jellyTolerance),
          )
          .whenCompleteOrCancel(() {
            if (mounted && _pointer == null && !_jellyPress.isAnimating) _jellyPress.value = 0;
          });
    } else {
      _jellyPress.value = 0;
    }
    if (_pullX.value.abs() > .001) {
      _pullX
          .animateWith(
            SpringSimulation(_jellyPullReleaseSpring, _pullX.value, 0, _pullX.velocity, tolerance: _jellyTolerance),
          )
          .whenCompleteOrCancel(() {
            if (mounted && _pointer == null && !_pullX.isAnimating) _pullX.value = 0;
          });
    } else {
      _pullX.value = 0;
    }
    if (_pullY.value.abs() > .001) {
      _pullY
          .animateWith(
            SpringSimulation(_jellyPullReleaseSpring, _pullY.value, 0, _pullY.velocity, tolerance: _jellyTolerance),
          )
          .whenCompleteOrCancel(() {
            if (mounted && _pointer == null && !_pullY.isAnimating) _pullY.value = 0;
          });
    } else {
      _pullY.value = 0;
    }
  }

  void _onPositionChanged() => _syncActiveTab(haptic: true);

  void _ensureDecay() {
    if (_decayTicker.isActive) return;
    _seenMoveGeneration = -1;
    _lastTick = Duration.zero;
    _decayTicker.start();
  }

  void _stopDecay() {
    if (_decayTicker.isActive) _decayTicker.stop();
    _samples.clear();
  }

  void _onDecayTick(Duration elapsed) {
    if (!_dragging || _velocity.value.abs() < .02) {
      _velocity.value = 0;
      _stopDecay();
      return;
    }
    final dt = ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(0.0, .1);
    _lastTick = elapsed;
    if (_seenMoveGeneration != _moveGeneration) {
      _seenMoveGeneration = _moveGeneration;
      _stillSince = elapsed;
      return;
    }
    if (elapsed - _stillSince < const Duration(milliseconds: 20)) return;
    final next = _velocity.value * math.exp(-dt * 30);
    if (next.abs() < .04) {
      _velocity.value = 0;
      _stopDecay();
    } else {
      _velocity.value = next;
    }
  }

  void _recordMove(Duration timeStamp, double slot, double slotWidth) {
    _samples.add((time: timeStamp, slot: slot));
    while (_samples.length > 1 && timeStamp - _samples.first.time > _velocityWindow) {
      _samples.removeAt(0);
    }
    final first = _samples.first;
    final seconds = (timeStamp - first.time).inMicroseconds / 1e6;
    final deltaSlot = slot - first.slot;
    if (seconds < .012 || deltaSlot.abs() * slotWidth < 2.2) {
      final cooled = _velocity.value * .35;
      _velocity.value = cooled.abs() < .04 ? 0 : cooled;
      if (_velocity.value == 0) _decayTicker.stop();
      return;
    }
    final raw = (deltaSlot / seconds).clamp(-10.0, 10.0);
    _velocity.value = _velocity.value * .55 + raw * .45;
    _moveGeneration++;
    if (_velocity.value.abs() > .02) _ensureDecay();
  }

  void _settle(int index) {
    final target = _slotFor(index);
    final spring = mounted ? _travelSpring : null;
    final velocity = _velocity.value;
    _velocity.value = 0;
    _stopDecay();
    if (spring == null) {
      _position.value = target;
      _lift.value = 0;
      return;
    }
    _position
        .animateWith(
          SpringSimulation(spring, _position.value, target, velocity),
        )
        .whenCompleteOrCancel(() {
          if (mounted && _pointer == null) _lift.reverse();
        });
  }

  void _cancel() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _pointer = null;
    _dragging = false;
    _held = false;
    _lastGlobal = null;
    _pointerOuter.value = null;
    _tapAnchorOuter.value = null;
    _committedIndex = widget.selected;
    _syncActiveTab();
    _stopDecay();
    _releaseJelly();
    _settle(widget.selected);
  }

  void _rest() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _pointer = null;
    _dragging = false;
    _held = false;
    _pointerOuter.value = null;
    _tapAnchorOuter.value = null;
    _committedIndex = widget.selected;
    _velocity.value = 0;
    _stopDecay();
    _position.stop();
    _position.value = _slotFor(widget.selected);
    _lift.value = 0;
    _jellyPress.stop();
    _jellyPress.value = 0;
    _pullX.stop();
    _pullX.value = 0;
    _pullY.stop();
    _pullY.value = 0;
    _syncActiveTab();
  }

  void _commit(int index) {
    _committedIndex = index;
    _syncActiveTab();
    _settle(index);
    if (index != widget.selected) widget.onSelected(index);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initSlots();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _travelSpring = campusGlassTravelSpring(context);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    if (!_initialized || rtl != _rtl) {
      _rtl = rtl;
      _initialized = true;
      _pointer = null;
      _dragging = false;
      _held = false;
      _pointerOuter.value = null;
      _tapAnchorOuter.value = null;
      _committedIndex = widget.selected;
      _position.value = _slotFor(widget.selected);
      _syncActiveTab();
    }
    if (!TickerMode.valuesOf(context).enabled) _rest();
  }

  @override
  void didUpdateWidget(CampusNavigationBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != _count) {
      _disposeSlots();
      _initSlots();
      _rest();
      return;
    }
    for (var index = 0; index < _count; index++) {
      if ((oldWidget.selected == index) != (widget.selected == index) ||
          oldWidget.items[index]._content != widget.items[index]._content) {
        _tabs[index] = _slot(index);
      }
    }
    if (oldWidget.showReplacement != widget.showReplacement) {
      _rest();
    } else if (oldWidget.selected != widget.selected) {
      _holdTimer?.cancel();
      _holdTimer = null;
      _pointer = null;
      _dragging = false;
      _held = false;
      _lastGlobal = null;
      _pointerOuter.value = null;
      _committedIndex = widget.selected;
      _syncActiveTab();
      _stopDecay();
      _settle(widget.selected);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _rest();
  }

  @override
  void deactivate() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _pointer = null;
    _dragging = false;
    _held = false;
    _stopDecay();
    _position.stop();
    _lift.stop();
    _jellyPress.stop();
    _pullX.stop();
    _pullY.stop();
    super.deactivate();
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _position.removeListener(_onPositionChanged);
    _decayTicker.dispose();
    _velocity.dispose();
    _pointerOuter.dispose();
    _tapAnchorOuter.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _disposeSlots();
    _lift.dispose();
    _jellyPress.dispose();
    _pullX.dispose();
    _pullY.dispose();
    super.dispose();
  }

  bool _lightEnabled(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context) || campusOverlayDepth.value > 0) return false;
    return CampusGlassScope.tierOf(context, ready: campusGlassReady.value) != CampusGlassTier.solid;
  }

  CampusBarJellyMetrics _computeJelly(double barWidth) {
    final p = _jellyPress.value.clamp(-.25, 1.35);
    final px = _pullX.value.clamp(-1.2, 1.2);
    final py = _pullY.value.clamp(-1.2, 1.2);
    // 只取跟手拖动时的真实指速做跑道速度拉伸：普通点按松手后不再沿 360ms 切栏平移全程非均匀缩放 BackdropFilter，
    // 避免整屏分支并排滑入期间每帧重算底栏高斯核与外投影。
    final vel = _velocity.value.clamp(-10.0, 10.0);
    if (p.abs() < .004 && px.abs() < .004 && py.abs() < .004 && vel.abs() < .01) {
      return CampusBarJellyMetrics.identity;
    }
    final speed = (vel.abs() / 8.5).clamp(0.0, 1.0);
    final baseScaleX = 1.0 + .024 * p;
    final baseScaleY = 1.0 + .056 * p;
    final stretch = .030 * px.abs() + .024 * speed - .028 * py.abs();
    final scaleX = baseScaleX * (1.0 + stretch);
    final scaleY = baseScaleY / (1.0 + stretch * .62);
    final capAnchorShift = .36 * barWidth * (scaleX - baseScaleX) * px.sign;
    final translateX = 5.4 * px + capAnchorShift;
    final translateY = 5.8 * py - .85 * p;
    return CampusBarJellyMetrics(
      scaleX: scaleX,
      scaleY: scaleY,
      translateX: translateX,
      translateY: translateY,
      rowTranslateX: 0,
      rowTranslateY: translateY * .72,
    );
  }

  @override
  Widget build(BuildContext context) {
    final outerHeight = CampusNavigationBar.heightOf(context);
    const insets = CampusNavigationBar._insets;
    final highContrast = MediaQuery.highContrastOf(context);
    return SizedBox(
      height: outerHeight,
      child: LayoutBuilder(
        builder: (context, outerConstraints) {
          final outerWidth = outerConstraints.maxWidth;
          final outerSize = Size(outerWidth, outerHeight);
          final slotWidth = math.max(1.0, (outerWidth - insets.horizontal) / _count);
          final glassShell = GlassPanel(
            edge: GlassEdge.top,
            floating: true,
            child: SizedBox.expand(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: ListenableBuilder(
                    listenable: Listenable.merge([campusGlassReady, campusOverlayDepth]),
                    builder: (context, _) {
                      final palette = CampusPalette.of(context);
                      return CustomPaint(
                        key: const ValueKey('navigation-point-light'),
                        painter: HarmonyBarLightPainter(
                          count: _count,
                          position: _position,
                          lift: _lift,
                          pointerOuter: _pointerOuter,
                          tapAnchorOuter: _tapAnchorOuter,
                          velocity: _velocity,
                          jellyPress: _jellyPress,
                          pullX: _pullX,
                          enabled: _lightEnabled(context),
                          accent: palette.accent,
                          isDark: palette.isDark,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          return Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              // 鸿蒙果冻弹性悬浮跑道层（含点光源液态水滴与流光边）：常驻同一个 RenderTransform 节点避免按压/松手重挂载 GlassPanel，
              // 静息态传入单位矩阵由 RenderTransform 原生零开销直通绘制（不建 TransformLayer）。
              Positioned.fill(
                child: AnimatedBuilder(
                  animation: _jellyShellListenable,
                  child: glassShell,
                  builder: (context, child) {
                    final jelly = _computeJelly(outerWidth);
                    final transform = jelly.isIdentity
                        ? Matrix4.identity()
                        : (Matrix4.identity()
                            ..translateByDouble(jelly.translateX, jelly.translateY, 0, 1)
                            ..scaleByDouble(jelly.scaleX, jelly.scaleY, 1, 1));
                    return Transform(
                      key: const ValueKey('navigation-jelly-shell'),
                      alignment: Alignment.center,
                      transformHitTests: false,
                      transform: transform,
                      child: child,
                    );
                  },
                ),
              ),
              Padding(
                padding: insets,
                // 栏里的字（名字与未读角标）最多放大到 labelMaxScale 倍，见主壳的人工决策。
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: CampusNavigationBar.labelMaxScale,
                  child: _foreground(Listener(
                    onPointerDown: (event) {
                      if (_pointer != null) return;
                      _pointer = event.pointer;
                      _held = false;
                      _tapCommitted = false;
                      _lastGlobal = event.position;
                      final outer = event.localPosition + insets.topLeft;
                      _pointerOuter.value = outer;
                      _tapAnchorOuter.value = outer;
                      _velocity.value = 0;
                      _stopDecay();
                      _samples.add((time: event.timeStamp, slot: _slotAt(event.position)));
                      _position.stop();
                      _holdTimer?.cancel();
                      if (_lightEnabled(context)) {
                        _lift.forward();
                        _pressJelly(outer, outerSize);
                      }
                      if (!MediaQuery.disableAnimationsOf(context)) {
                        _holdTimer = Timer(_holdCommitDelay, () {
                          if (!mounted || _pointer != event.pointer) return;
                          _held = true;
                          _tapAnchorOuter.value = null;
                          final global = _lastGlobal;
                          if (global != null) {
                            _position.value = _slotAt(global);
                          }
                          _syncActiveTab(haptic: true);
                        });
                      }
                    },
                    onPointerMove: (event) {
                      if (event.pointer != _pointer) return;
                      _lastGlobal = event.position;
                      final outer = _outerAt(event.position);
                      final previousOuter = _pointerOuter.value;
                      if (previousOuter == null || (outer - previousOuter).distance >= 1.0) {
                        _pointerOuter.value = outer;
                        _updatePull(outer, outerSize);
                      }
                      if (!_dragging) return;
                      final slot = _slotAt(event.position);
                      _recordMove(event.timeStamp, slot, slotWidth);
                      if ((slot - _position.value).abs() * slotWidth >= .35 || slot == 0 || slot == _last) {
                        _position.value = slot;
                      }
                    },
                    onPointerUp: (event) {
                      if (event.pointer != _pointer) return;
                      _holdTimer?.cancel();
                      _holdTimer = null;
                      final dragging = _dragging;
                      final held = _held;
                      final slot = _slotAt(event.position);
                      _pointer = null;
                      _dragging = false;
                      _held = false;
                      _lastGlobal = null;
                      _pointerOuter.value = null;
                      _stopDecay();
                      _releaseJelly(quickTap: !dragging && !held);
                      if (dragging || held) {
                        _tapAnchorOuter.value = null;
                        _tapCommitted = true;
                        _commit(_indexAt(slot));
                      } else {
                        _syncActiveTab();
                        if (_lift.value > 0 || _lift.isAnimating) {
                          _lift.reverse();
                        }
                      }
                    },
                    onPointerCancel: (event) {
                      if (event.pointer == _pointer) _cancel();
                    },
                    child: GestureDetector(
                      key: _barKey,
                      behavior: HitTestBehavior.opaque,
                      dragStartBehavior: DragStartBehavior.down,
                      onPanStart: (_) {
                        if (_pointer == null) return;
                        _holdTimer?.cancel();
                        _holdTimer = null;
                        _dragging = true;
                        _held = false;
                        _tapAnchorOuter.value = null;
                        if (_lightEnabled(context)) {
                          if (_lift.value < .02) _lift.value = .02;
                          _lift.forward();
                        }
                        _position.value = _slotAt(_lastGlobal!);
                        _syncActiveTab();
                      },
                      onPanUpdate: (_) {},
                      // PointerUp/Cancel是提交边界，不把识别器的onEnd当成正常松手。
                      onPanCancel: () {
                        if (_pointer != null) _cancel();
                      },
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          // 槽位几何锚点：外层 Positioned 几何恒定不随滑动修改，改由 Transform.translate 驱动绘制偏移，
                          // 彻底消除切栏与拖滑期间每帧标脏父级 RenderStack 重排全部页签子树。
                          Positioned(
                            left: 4,
                            top: 0,
                            bottom: 0,
                            width: math.max(0.0, slotWidth - 8),
                            child: IgnorePointer(
                              child: AnimatedBuilder(
                                animation: _position,
                                builder: (context, child) => Transform.translate(
                                  offset: Offset(_position.value * slotWidth, 0),
                                  transformHitTests: false,
                                  child: child,
                                ),
                                child: highContrast
                                    ? DecoratedBox(
                                        key: const ValueKey('navigation-capsule'),
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(24),
                                          border: Border.all(
                                            color: CampusPalette.of(context).primary,
                                            width: 1.5,
                                          ),
                                        ),
                                      )
                                    : const SizedBox.expand(
                                        key: ValueKey('navigation-capsule'),
                                      ),
                              ),
                            ),
                          ),
                          AnimatedBuilder(
                            animation: _jellyRowListenable,
                            builder: (context, child) {
                              final jelly = _computeJelly(outerWidth);
                              return Transform.translate(
                                offset: jelly.rowTranslateY.abs() < .01
                                    ? Offset.zero
                                    : Offset(0, jelly.rowTranslateY),
                                transformHitTests: false,
                                child: child,
                              );
                            },
                            child: Row(children: [..._tabs]),
                          ),
                        ],
                      ),
                    ),
                  )),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _foreground(Widget navigation) {
    final replacement = widget.replacement;
    if (replacement == null) return navigation;
    return Stack(fit: StackFit.expand, clipBehavior: Clip.none, children: [
      CampusGlassPresence.content(visible: !widget.showReplacement, child: navigation),
      CampusGlassPresence.content(visible: widget.showReplacement, child: replacement),
    ]);
  }

  Widget _tab(CampusNavItem item, int index, bool active, CampusPalette palette) {
    final color = active ? palette.navAccent : palette.onSurfaceVariant;
    return Expanded(
      child: Semantics(
        button: true,
        selected: index == widget.selected,
        label: item._semanticLabel,
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          // 底栏按压反馈由鸿蒙光随指动承担，不叠常规灰暗按压底块。
          highlightColor: Colors.transparent,
          onTap: () {
            if (widget.showReplacement) return;
            if (_tapCommitted) {
              _tapCommitted = false;
              return;
            }
            if (_pointer != null || _dragging) return;
            if (index == widget.selected) widget.onReselected?.call(index);
            _commit(index);
          },
          child: AnimatedBuilder(
            animation: active ? _jellyPress : kAlwaysDismissedAnimation,
            builder: (context, tabChild) {
              final raw = active ? _jellyPress.value.clamp(-.18, 1.25) : 0.0;
              final p = raw.abs() < .002 ? 0.0 : raw;
              final s = 1.0 + .068 * p;
              return Transform(
                alignment: Alignment.center,
                transformHitTests: false,
                transform: p == 0
                    ? Matrix4.identity()
                    : (Matrix4.identity()
                        ..translateByDouble(0, -1.5 * p, 0, 1)
                        ..scaleByDouble(s, s, 1, 1)),
                child: tabChild,
              );
            },
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(clipBehavior: Clip.none, children: [
                  if (item.selectedIcon case final selectedIcon?)
                    CampusMorphIcon(
                      from: item.icon,
                      to: selectedIcon,
                      selected: widget.selected == index,
                      size: CampusNavigationBar.iconSize,
                      color: color,
                    )
                  else
                    CampusIcon(item.icon, size: CampusNavigationBar.iconSize, color: color),
                  if (item.badge > 0)
                    PositionedDirectional(
                      start: 15,
                      top: -5,
                      child: ExcludeSemantics(child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                        constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                        alignment: Alignment.center,
                        decoration: ShapeDecoration(color: palette.dangerFill, shape: const StadiumBorder()),
                        child: Text(
                          item.badge > 99 ? '99+' : '${item.badge}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: CampusFontSize.navBadge, height: 1.2, color: Colors.white),
                        ),
                      )),
                    )
                  else if (item.dot)
                    PositionedDirectional(
                      start: 18,
                      top: -2,
                      child: SizedBox.square(
                        dimension: 7,
                        child: DecoratedBox(decoration: BoxDecoration(color: item.dotColor ?? palette.dangerFill, shape: BoxShape.circle)),
                      ),
                    ),
                ]),
                const SizedBox(height: CampusNavigationBar.iconLabelGap),
                ExcludeSemantics(child: Text(
                  item.label,
                  maxLines: 1,
                  style: CampusNavigationBar.labelStyle.copyWith(
                    color: color,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  ),
                )),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

@immutable
class CampusBarJellyMetrics {
  const CampusBarJellyMetrics({
    required this.scaleX,
    required this.scaleY,
    required this.translateX,
    required this.translateY,
    required this.rowTranslateX,
    required this.rowTranslateY,
  });

  static const identity = CampusBarJellyMetrics(
    scaleX: 1,
    scaleY: 1,
    translateX: 0,
    translateY: 0,
    rowTranslateX: 0,
    rowTranslateY: 0,
  );

  final double scaleX;
  final double scaleY;
  final double translateX;
  final double translateY;
  final double rowTranslateX;
  final double rowTranslateY;

  bool get isIdentity =>
      (scaleX - 1).abs() < .001 &&
      (scaleY - 1).abs() < .001 &&
      translateX.abs() < .01 &&
      translateY.abs() < .01;
}

// 华为鸿蒙 HdsTabs 光随指动 + 液态果冻水滴绘制器（pointLight + IlluminatedType.BORDER_CONTENT）：
// 1. CONTENT 外晕层：随横向滑速与边缘牵引做体积守恒椭圆拉伸的激活色漫射光晕；
// 2. CONTENT 水滴核：指尖中心柔润凝聚的果冻水滴高光体，滑动时沿轨迹丝滑拉长、落定回弹凝聚；
// 3. BORDER 边缘层：以指尖为圆心点亮外层跑道上下沿与两端圆弧的高光流光细边。
class HarmonyBarLightPainter extends CustomPainter {
  HarmonyBarLightPainter({
    required this.count,
    required this.position,
    required this.lift,
    required this.pointerOuter,
    required this.tapAnchorOuter,
    required this.velocity,
    required this.jellyPress,
    required this.pullX,
    required this.enabled,
    required this.accent,
    required this.isDark,
  }) : super(repaint: Listenable.merge([position, lift, pointerOuter, velocity, jellyPress, pullX]));

  final int count;
  final AnimationController position;
  final Animation<double> lift;
  final ValueListenable<Offset?> pointerOuter;
  final ValueListenable<Offset?> tapAnchorOuter;
  final ValueListenable<double> velocity;
  final Animation<double> jellyPress;
  final Animation<double> pullX;
  final bool enabled;
  final Color accent;
  final bool isDark;

  double get intensity =>
      enabled ? Curves.easeOutCubic.transform(lift.value.clamp(0.0, 1.0)) : 0.0;

  double get currentVelocity =>
      position.isAnimating ? position.velocity : velocity.value;

  double get jellyStretchX {
    if (!enabled) return 1.0;
    final v = currentVelocity.abs().clamp(0.0, 10.0);
    final px = pullX.value.abs().clamp(0.0, 1.2);
    return 1.0 + (v * .058).clamp(0.0, .42) + px * .14;
  }

  Offset centerForSize(Size size) {
    const insets = CampusNavigationBar._insets;
    final innerWidth = math.max(1.0, size.width - insets.horizontal);
    final slotWidth = innerWidth / count;
    final slotCenter = Offset(insets.left + (position.value + .5) * slotWidth, size.height / 2);
    final live = pointerOuter.value ?? tapAnchorOuter.value;
    final rawX = live?.dx ?? slotCenter.dx;
    final reach = size.height * .10;
    final offsetY = live == null ? 0.0 : ((live.dy - slotCenter.dy) * .45).clamp(-reach, reach);
    final endInset = math.min(size.height * .44, size.width * .25);
    return Offset(
      rawX.clamp(endInset, size.width - endInset),
      slotCenter.dy + offsetY,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final alphaScale = intensity;
    if (alphaScale <= .002 || size.isEmpty) return;
    final innerWidth = math.max(1.0, size.width - CampusNavigationBar._insets.horizontal);
    final slotWidth = innerWidth / count;
    final center = centerForSize(size);
    final stadium = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.height / 2),
    );

    final vel = currentVelocity.clamp(-10.0, 10.0);
    final stretchX = jellyStretchX;
    final squashY = 1.0 / math.sqrt(stretchX);
    final trailX = (-vel * 2.1).clamp(-11.0, 11.0);
    final pressBoost = (1.0 + .12 * jellyPress.value.clamp(-.2, 1.2)).clamp(.85, 1.16);

    final haloRadius = math.max(slotWidth * 1.08, size.height * 1.42);
    final coreColor = Color.lerp(accent, Colors.white, isDark ? .28 : .24)!;
    final dropletGlow = Color.lerp(Colors.white, accent, isDark ? .48 : .42)!;

    canvas
      ..save()
      ..clipRRect(stadium)
      ..save()
      ..translate(center.dx + trailX * .32, center.dy)
      ..scale(stretchX, squashY)
      ..drawCircle(
        Offset.zero,
        haloRadius,
        Paint()
          ..shader = RadialGradient(
            colors: [
              coreColor.withValues(alpha: ((isDark ? .52 : .46) * alphaScale * pressBoost).clamp(0.0, .68)),
              accent.withValues(alpha: ((isDark ? .40 : .36) * alphaScale).clamp(0.0, .54)),
              accent.withValues(alpha: ((isDark ? .17 : .15) * alphaScale).clamp(0.0, .28)),
              accent.withValues(alpha: ((isDark ? .05 : .04) * alphaScale).clamp(0.0, .10)),
              accent.withValues(alpha: 0),
            ],
            stops: const [0, .28, .58, .84, 1],
          ).createShader(Rect.fromCircle(center: Offset.zero, radius: haloRadius)),
      )
      ..restore();

    // 柔润果冻水滴内核：体积守恒横向拉伸，赋予光源可感知的果冻软弹凝聚体质感。
    final dropStretchX = stretchX * 1.08;
    final dropSquashY = 1.0 / math.sqrt(dropStretchX);
    final dropRx = math.min(slotWidth * .44, size.height * .62);
    final dropRy = size.height * .40;
    canvas
      ..save()
      ..translate(center.dx + trailX * .14, center.dy)
      ..scale(dropStretchX, dropSquashY * (dropRy / dropRx))
      ..drawCircle(
        Offset.zero,
        dropRx,
        Paint()
          ..shader = RadialGradient(
            colors: [
              dropletGlow.withValues(alpha: ((isDark ? .30 : .34) * alphaScale * pressBoost).clamp(0.0, .46)),
              coreColor.withValues(alpha: ((isDark ? .16 : .18) * alphaScale).clamp(0.0, .26)),
              accent.withValues(alpha: 0),
            ],
            stops: const [0, .54, 1],
          ).createShader(Rect.fromCircle(center: Offset.zero, radius: dropRx)),
      )
      ..restore()
      ..restore();

    final rimRadius = math.max(slotWidth * 1.45, size.height * 2);
    final rimBright = Color.lerp(Colors.white, accent, isDark ? .28 : .20)!;
    final rimMid = Color.lerp(Colors.white, accent, .46)!;
    canvas.drawRRect(
      stadium.deflate(.68),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.42
        ..shader = RadialGradient(
          colors: [
            rimBright.withValues(alpha: ((isDark ? .86 : .96) * alphaScale * pressBoost).clamp(0.0, 1.0)),
            rimMid.withValues(alpha: ((isDark ? .40 : .54) * alphaScale).clamp(0.0, .70)),
            accent.withValues(alpha: ((isDark ? .11 : .15) * alphaScale).clamp(0.0, .25)),
            accent.withValues(alpha: 0),
          ],
          stops: const [0, .42, .78, 1],
        ).createShader(Rect.fromCircle(center: center, radius: rimRadius)),
    );
  }

  @override
  bool shouldRepaint(HarmonyBarLightPainter oldDelegate) =>
      oldDelegate.count != count ||
      oldDelegate.enabled != enabled ||
      oldDelegate.accent != accent ||
      oldDelegate.isDark != isDark ||
      oldDelegate.position != position ||
      oldDelegate.lift != lift ||
      oldDelegate.pointerOuter != pointerOuter ||
      oldDelegate.tapAnchorOuter != tapAnchorOuter ||
      oldDelegate.velocity != velocity ||
      oldDelegate.jellyPress != jellyPress ||
      oldDelegate.pullX != pullX;
}
