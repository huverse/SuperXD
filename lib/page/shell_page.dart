import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:go_router/go_router.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import 'package:superxd/application/developer_notes.dart';
import 'package:superxd/social/social_service.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_glass_material.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/campus_side_drawer.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/status_bar_scroll.dart';

class ShellPage extends StatelessWidget {
  const ShellPage({super.key, required this.navigationShell, this.social, this.notes, this.revealed, this.drawer});
  final StatefulNavigationShell navigationShell;
  // 私信未读数显示在“消息”上；为空时不显示。
  final SocialService? social;
  // 开发者的话有没读的信时“我的”上一个小圆点（人工决策见 domain/developer_note.dart）。
  final DeveloperNotes? notes;
  // 开屏是否走完（iOS 的系统底栏在 Flutter 之上，开屏没走完时不出现）；为空当作没有开屏。
  final ValueListenable<bool>? revealed;
  // 今天页的侧栏（人工决策见 side_drawer.dart）：只在今天这一栏能拉出，整个壳（含底栏）跟着往右推；为空没有侧栏。
  final Widget? drawer;
  // iOS 26 起用系统底栏，更早的 iOS 与安卓用自绘的悬浮玻璃底栏（[人工决策] 见 theme/native_glass.dart 的 campusSystemTabBar）。
  @override
  Widget build(BuildContext context) => campusSystemTabBar
      ? ValueListenableBuilder(valueListenable: _nativeBarHeight, builder: (context, height, _) => _layout(context, nativeHeight: height ?? 49 + MediaQuery.paddingOf(context).bottom))
      : _layout(context);

  Widget _layout(BuildContext context, {double? nativeHeight}) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final barHeight = DragNavigationBar.heightOf(context) + 8;
    final bottom = MediaQuery.paddingOf(context).bottom + 12;
    // 底栏上方都多留 12：回今天胶囊、列表末项同底栏之间的间隙（today_page.dart 10-05 的人工决策：可见间隙约 18dp）；
    // iOS 原来只留系统底栏的总高，胶囊几乎贴着底栏（10-27 真机截图约 6pt）。
    final reserved = keyboard ? 0.0 : (nativeHeight ?? barHeight + bottom) + 12;
    // [人工决策-2026-09-29 04:01:38] 四项底栏悬浮于安全区之上；内容层延伸到玻璃下方透出，底栏占位作为底部安全区交给各页，末项滚到底仍停在底栏上方；拖动仍仅预览，松手提交一次。
    // [人工决策-2026-10-19 17:55:48] 在服务、消息、我的按返回键先回到「今天」，在「今天」再按才退出（用户选定，同 Material 底部导航与 Google 相册、YouTube）。
    // iOS 上底栏是挂在 Flutter 视图上的系统 UITabBar（悬浮、按住拖动的放大镜都由系统做，[人工决策] 见 theme/native_glass.dart），内容照样延伸到栏下、留出栏的总高；
    // 键盘弹出时系统键盘盖住它，不拆掉重建。
    return PopScope(
      canPop: navigationShell.currentIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) navigationShell.goBranch(0);
      },
      // 底栏是提示条的锚点（theme 的 CampusToastAnchor）：提示条停在底栏上方，不挡住它。
      child: _drawer(Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            // 结构固定只换数据，键盘弹出时不重建分支导航状态。
            Positioned.fill(
              child: Builder(builder: (context) {
                final body = MediaQuery.of(context);
                return MediaQuery(
                  data: keyboard ? body : body.copyWith(padding: body.padding.copyWith(bottom: reserved), viewPadding: body.viewPadding.copyWith(bottom: reserved)),
                  child: navigationShell,
                );
              }),
            ),
            if (nativeHeight != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: nativeHeight,
                child: CampusToastAnchor(child: _ShellBadges(
                  social: social,
                  notes: notes,
                  builder: (context, unread, dot) => NativeTabBar(
                    selected: navigationShell.currentIndex,
                    tint: CampusPalette.of(context).primary,
                    items: [
                      for (final (index, label) in _DragNavigationBarState.labels.indexed)
                        NativeTabItem(
                          title: label,
                          icon: _DragNavigationBarState.icons[index],
                          selectedIcon: _DragNavigationBarState.selectedIcons[index],
                          badge: index == 2 ? unread : 0,
                          dot: index == 3 && dot,
                          accessibilityValue: index == 2 && unread > 0 ? '$unread 条未读' : index == 3 && dot ? '有新的' : null,
                        ),
                    ],
                    onSelected: (index) => index != navigationShell.currentIndex ? navigationShell.goBranch(index) : _reselect(index),
                    onHeight: (height) => _nativeBarHeight.value = height,
                    revealed: revealed,
                    shift: CampusSideDrawer.maybeOf(context)?.shift,
                  ),
                )),
              ),
            if (nativeHeight == null)
              Positioned(
                left: 16,
                right: 16,
                bottom: bottom,
                child: Offstage(
                  offstage: keyboard,
                  child: TickerMode(
                    enabled: !keyboard,
                    child: IgnorePointer(
                      ignoring: keyboard,
                      child: ExcludeSemantics(
                        excluding: keyboard,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 620),
                            child: CampusToastAnchor(
                              enabled: !keyboard,
                              child: _ShellBadges(
                                social: social,
                                notes: notes,
                                builder: (context, unread, dot) => DragNavigationBar(
                                  selected: navigationShell.currentIndex,
                                  badges: [0, 0, unread, 0],
                                  dots: [false, false, false, dot],
                                  onSelected: (index) {
                                    if (index != navigationShell.currentIndex) {
                                      navigationShell.goBranch(index);
                                    }
                                  },
                                  // iOS 16–18 用的也是这条自绘底栏，照旧保留 iOS 的再点当前项；安卓不变。
                                  onReselected: campusIos ? _reselect : null,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      )),
    );
  }

  Widget _drawer(Widget shell) => switch (drawer) {
    final drawer? => CampusSideDrawer(enabled: navigationShell.currentIndex == 0, drawer: drawer, child: shell),
    null => shell,
  };
}

// iOS 系统底栏的总高（含底部安全区），由原生按系统排好的样子量好报上来；量到之前按 49 加底部安全区留位置。
final _nativeBarHeight = ValueNotifier<double?>(null);

// 只在私信未读数或开发者的话小圆点真的变了时重建底栏（忽略好友状态刷新、发送心跳等无关通知）。
class _ShellBadges extends StatefulWidget {
  const _ShellBadges({required this.social, required this.notes, required this.builder});
  final SocialService? social;
  final DeveloperNotes? notes;
  final Widget Function(BuildContext context, int unread, bool dot) builder;

  @override
  State<_ShellBadges> createState() => _ShellBadgesState();
}

class _ShellBadgesState extends State<_ShellBadges> {
  late int _unread = widget.social?.unread ?? 0;
  late bool _dot = widget.notes?.unread ?? false;

  @override
  void initState() {
    super.initState();
    widget.social?.addListener(_check);
    widget.notes?.addListener(_check);
  }

  @override
  void didUpdateWidget(_ShellBadges oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.social != widget.social) {
      oldWidget.social?.removeListener(_check);
      widget.social?.addListener(_check);
    }
    if (oldWidget.notes != widget.notes) {
      oldWidget.notes?.removeListener(_check);
      widget.notes?.addListener(_check);
    }
    _unread = widget.social?.unread ?? 0;
    _dot = widget.notes?.unread ?? false;
  }

  @override
  void dispose() {
    widget.social?.removeListener(_check);
    widget.notes?.removeListener(_check);
    super.dispose();
  }

  void _check() {
    final unread = widget.social?.unread ?? 0;
    final dot = widget.notes?.unread ?? false;
    if (unread == _unread && dot == _dot) return;
    if (mounted) {
      setState(() {
        _unread = unread;
        _dot = dot;
      });
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _unread, _dot);
}

extension on ShellPage {
  // [人工决策-2026-10-27 00:45:04] 再点当前项（同 iOS 系统）：这一栏有推入的页面时回到这一栏首页，已在首页时滚回顶部（用户选定「同系统：直接切」）。
  void _reselect(int index) => (navigationShell.route.branches[index].navigatorKey.currentState?.canPop() ?? false)
      ? navigationShell.goBranch(index, initialLocation: true)
      : CampusStatusBarScroll.scrollToTop();
}

class DragNavigationBar extends StatefulWidget {
  const DragNavigationBar({
    super.key,
    required this.selected,
    required this.onSelected,
    this.onReselected,
    this.badges = const [],
    this.dots = const [],
  });
  final int selected;
  final ValueChanged<int> onSelected;
  // 点了已选中的那一项（只算点按，拖回原位不算）；为空时什么也不做。
  final ValueChanged<int>? onReselected;
  // 各项的未读角标数，0 或缺省不显示。
  final List<int> badges;
  // 各项有没有不计数的新内容（小圆点），有角标时不画。
  final List<bool> dots;

  // [人工决策-2026-11-25 23:22:02] 底栏高度不再按字号倍数放大（用户截图：有的手机上底栏过高，要求参考业界规范按最佳实践改）：
  // 原来栏高 = 72 × 字号倍数，图标 24、留白与选中胶囊的边距跟着一起放大，1.3 倍字号下多出约 20dp、胶囊又高又空。
  // 现在标准字号下仍是 72，字号变大时只按文字那一行实际多出来的高度长（campusLineGrowth）；文字最多放大到 labelMaxScale 倍，
  // 同 Material 3 的 NavigationBar（Flutter 源码里同样封顶 1.3，为保持图标为主的层级）与 iOS 底栏（文字不随字号变）。读屏照旧读整项。
  // [人工决策-2026-11-26 18:13:35] 整栏 80 压到 66（用户 11-26 说底栏偏高，从「保留样子压到 66」「换成 Material 3 现行底栏 64」里选前者）：
  // 选中胶囊照旧包住图标与文字（同 iOS 26 底栏，拖动透镜不变），只去掉多余留白：胶囊贴着栏的上下沿（玻璃边到胶囊 4）、
  // 图标与文字间距 4 改 2，胶囊里图标与文字上下各留 6。标准字号下栏高 58、加上下各 4 的外边距共 66（原来 72 + 8 = 80）；
  // Material 3 现行底栏容器是 64（Compose 的 NavigationBarTokens.ContainerHeight，旧的高底栏 80），我们的文字是 14 号（它是 12），所以多 2。
  static const labelMaxScale = 1.3;
  // 底栏文字：行高写明（同正文 20/14），壳层（在 Scaffold 外面）与栏里量出来的才一样。
  static const labelStyle = TextStyle(fontSize: 14, height: 20 / 14);
  // 一栏的高（不含上下各 4 的外边距），壳层按它给各页留出底部安全区。
  static double heightOf(BuildContext context) =>
      (58 + campusLineGrowth(context, style: labelStyle, textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: labelMaxScale))).ceilToDouble();

  @override
  State<DragNavigationBar> createState() => _DragNavigationBarState();
}

// [人工决策-2026-09-27 16:30:11] 栏内起拖后即使离栏仍跟随横坐标；正常松手吸附最近模块且只提交一次，系统取消/后台不提交。
// [人工决策-2026-12-05 14:02:06] 补充上一条：普通快按切栏只让选中胶囊按弹簧滑过去并驱动图标形变，不挂载折射玻璃透镜（省去快按时的
// 着色器挂载与整屏背景采样重算，避免和分支切页抢首帧）；按住满 _lensHoldDelay 或起拖时才升起折射透镜，松手无论有没有切栏都可靠回落。
class _DragNavigationBarState extends State<DragNavigationBar>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // 普通点按时长约 80–150ms，留到 180ms 才升起按住透镜，避免常规点按在抬指瞬间闪一下透镜又立刻收起。
  static const _lensHoldDelay = Duration(milliseconds: 180);
  static const _velocityWindow = Duration(milliseconds: 60);
  static const labels = ['今天', '服务', '消息', '我的'];
  int _badge(int index) => index < widget.badges.length ? widget.badges[index] : 0;
  bool _dot(int index) => _badge(index) == 0 && index < widget.dots.length && widget.dots[index];
  static const icons = [
    CampusIcons.today,
    CampusIcons.services,
    CampusIcons.messages,
    CampusIcons.account,
  ];
  static const selectedIcons = [
    CampusIcons.todaySelected,
    CampusIcons.servicesSelected,
    CampusIcons.messagesSelected,
    CampusIcons.accountSelected,
  ];
  final _barKey = GlobalKey();
  late final _position = AnimationController(
    vsync: this,
    lowerBound: 0,
    upperBound: 3,
    value: widget.selected.toDouble(),
  );
  // 透镜升起进度：按下升起为玻璃透镜，回位完成后落回静态胶囊。
  late final _lift = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 260),
  );
  int? _pointer;
  bool _dragging = false;
  bool _held = false;
  bool _tapCommitted = false;
  Timer? _holdTimer;
  bool _rtl = false;
  bool _initialized = false;
  Offset? _lastGlobal;
  // 拖动速度（每秒多少槽）：用 60ms 滑动窗口加停手帧衰减驱动果冻形变，滤掉停手时高采样率触控屏的微米级抖动尖峰。
  final _velocity = ValueNotifier<double>(0);
  final _samples = <({Duration time, double slot})>[];
  late final Ticker _decayTicker = createTicker(_onDecayTick);
  int _moveGeneration = 0;
  int _seenMoveGeneration = -1;
  Duration _stillSince = Duration.zero;
  Duration _lastTick = Duration.zero;

  double _slotFor(int index) => (_rtl ? 3 - index : index).toDouble();
  int _indexAt(double slot) => _rtl ? 3 - slot.round() : slot.round();
  double _slotAt(Offset global) {
    final box = _barKey.currentContext!.findRenderObject()! as RenderBox;
    final x = box.globalToLocal(global).dx;
    return (x / (box.size.width / 4) - .5).clamp(0.0, 3.0);
  }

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
    final spring = mounted ? campusGlassTravelSpring(context) : null;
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
    _stopDecay();
    _settle(widget.selected);
  }

  void _rest() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _pointer = null;
    _dragging = false;
    _held = false;
    _velocity.value = 0;
    _stopDecay();
    _position.stop();
    _position.value = _slotFor(widget.selected);
    _lift.value = 0;
  }

  void _commit(int index) {
    _settle(index);
    if (index != widget.selected) widget.onSelected(index);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final rtl = Directionality.of(context) == TextDirection.rtl;
    if (!_initialized || rtl != _rtl) {
      _rtl = rtl;
      _initialized = true;
      _pointer = null;
      _dragging = false;
      _position.value = _slotFor(widget.selected);
    }
    if (!TickerMode.valuesOf(context).enabled) _rest();
  }

  @override
  void didUpdateWidget(DragNavigationBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      _holdTimer?.cancel();
      _holdTimer = null;
      _pointer = null;
      _dragging = false;
      _held = false;
      _lastGlobal = null;
      _stopDecay();
      _settle(widget.selected);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _rest();
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _decayTicker.dispose();
    _velocity.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _position.dispose();
    _lift.dispose();
    super.dispose();
  }

  // 拖动和回位期间升起玻璃透镜（与 iOS 底栏一致），静止后落回着色胶囊；磨砂、实色档和弹窗打开（栏改实色）时不升起。
  bool _lensUp(BuildContext context) {
    final tier = CampusGlassScope.tierOf(context, ready: campusGlassReady.value);
    return _lift.value > .01 &&
        campusOverlayDepth.value == 0 &&
        tier == CampusGlassTier.full;
  }

  // 透镜与栏是兄弟层而非栏玻璃的子节点：栏的玻璃按自身形状裁剪，透镜放在里面就被限制在栏内。
  // 放在栏上方、不裁剪，上下略超出栏沿，左右与栏外沿齐平（静止胶囊离栏边 8 + 4 = 12，横向鼓出 12 正好贴边不悬空）。
  static const _lensExpansion = EdgeInsets.symmetric(horizontal: 12, vertical: 10);
  // 球面清透放大镜：不用 1.22 默认的近轴深色内阴影环（会在图标上方压出灰暗边带），只留柔和边缘高光与轻微凹面收束。
  static final _lensSettings = liquid.LiquidGlassSettings.classicIndicator.copyWith(
    refractiveIndex: 1.13,
    rimLight: .45,
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final slotWidth = (constraints.maxWidth - 16) / 4;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          GlassPanel(edge: GlassEdge.top, floating: true, child: _bar(context)),
          Positioned.fill(
            child: IgnorePointer(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: AnimatedBuilder(
                  animation: Listenable.merge([_position, _lift, _velocity, campusGlassReady, campusOverlayDepth]),
                  builder: (context, _) => !_lensUp(context)
                      ? const SizedBox.shrink()
                      // 透镜叠在栏玻璃之上，须脱离外层共享背景组才能折射底下的栏与图标；指示器自带 Positioned.fill，直接放在 Stack 里。
                      : liquid.GlassBackdropGroup(
                          enabled: false,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              liquid.AnimatedGlassIndicator(
                                velocity: ((_position.isAnimating ? _position.velocity : _velocity.value) * .32).clamp(-2.8, 2.8),
                                itemCount: labels.length,
                                alignment: Alignment(_position.value / 3 * 2 - 1, 0),
                                thickness: _lift.value,
                                quality: campusGlassQuality(CampusGlassScope.tierOf(context, ready: campusGlassReady.value)),
                                settings: _lensSettings,
                                paintInnerShadow: false,
                                pinchStrength: .35,
                                indicatorColor: CampusPalette.of(context).surfaceSelected,
                                isBackgroundIndicator: false,
                                paintBackground: false,
                                paintGlass: true,
                                // 同静止胶囊：左右各让 4，上下贴着栏。
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                expansion: _lensExpansion,
                                exactOffset: _position.value * slotWidth,
                                exactWidth: slotWidth - 8,
                                // 鼓出后按胶囊形收圆角（库默认），有限圆角在放大后会显方。
                                borderRadius: 1000,
                              ),
                            ],
                          ),
                        ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget _bar(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: SizedBox(
        height: DragNavigationBar.heightOf(context),
        // 栏里的字（名字与未读角标）最多放大到 labelMaxScale 倍，见 heightOf 上的人工决策。
        child: MediaQuery.withClampedTextScaling(maxScaleFactor: DragNavigationBar.labelMaxScale, child: LayoutBuilder(
          builder: (context, constraints) {
            final slotWidth = constraints.maxWidth / 4;
            return Listener(
              onPointerDown: (event) {
                if (_pointer != null) return;
                _pointer = event.pointer;
                _held = false;
                _tapCommitted = false;
                _lastGlobal = event.position;
                _velocity.value = 0;
                _stopDecay();
                _samples.add((time: event.timeStamp, slot: _slotAt(event.position)));
                _position.stop();
                _holdTimer?.cancel();
                if (!MediaQuery.disableAnimationsOf(context)) {
                  _holdTimer = Timer(_lensHoldDelay, () {
                    if (!mounted || _pointer != event.pointer) return;
                    _held = true;
                    final global = _lastGlobal;
                    final spring = campusGlassTravelSpring(context);
                    if (global != null && spring != null) {
                      _position.animateWith(SpringSimulation(spring, _position.value, _slotAt(global), 0));
                    }
                    _lift.forward();
                  });
                }
              },
              onPointerMove: (event) {
                if (event.pointer != _pointer) return;
                _lastGlobal = event.position;
                if (!_dragging) return;
                final slot = _slotAt(event.position);
                _recordMove(event.timeStamp, slot, slotWidth);
                if ((slot - _position.value).abs() * slotWidth >= .35 || slot == 0 || slot == 3) {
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
                _stopDecay();
                if (dragging || held) {
                  _tapCommitted = true;
                  _commit(_indexAt(slot));
                } else if (_lift.value > 0 || _lift.isAnimating) {
                  _settle(widget.selected);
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
                  if (!MediaQuery.disableAnimationsOf(context)) {
                    if (_lift.value < .02) _lift.value = .02;
                    _lift.forward();
                  }
                  _position.value = _slotAt(_lastGlobal!);
                },
                onPanUpdate: (_) {},
                // PointerUp/Cancel是提交边界，不把识别器的onEnd当成正常松手。
                onPanCancel: () {
                  if (_pointer != null) _cancel();
                },
                child: AnimatedBuilder(
                  animation: Listenable.merge([_position, _lift, campusGlassReady, campusOverlayDepth]),
                  builder: (context, _) {
                    final preview = _indexAt(_position.value);
                    final palette = CampusPalette.of(context);
                    final tier = CampusGlassScope.tierOf(context, ready: campusGlassReady.value);
                    final glassyCapsule = campusGlassReady.value && campusOverlayDepth.value == 0 && tier != CampusGlassTier.solid;
                    // 透镜升起时静止胶囊随之淡出（同库的底栏），否则透镜会把这块着色胶囊折射成镜内的色块。
                    final rest = _lensUp(context) ? (1 - _lift.value / .15).clamp(0.0, 1.0) : 1.0;
                    return Stack(
                      children: [
                        Positioned(
                          left: _position.value * slotWidth + 4,
                          top: 0,
                          bottom: 0,
                          width: slotWidth - 8,
                          child: Opacity(
                            opacity: rest,
                            child: DecoratedBox(
                            key: const ValueKey('navigation-capsule'),
                            decoration: BoxDecoration(
                              // 玻璃开启时选中胶囊改为鸿蒙同款半透微光内衬胶囊，透出底栏雾化光感而不糊成死板实色块；实色/无障碍保持原不透明胶囊。
                              color: !glassyCapsule
                                  ? palette.surfaceSelected
                                  : palette.isDark
                                  ? Color.lerp(palette.surfaceSelected, Colors.white, .10)!.withValues(alpha: .46)
                                  : palette.surfaceSelected.withValues(alpha: .68),
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(
                                color: !glassyCapsule
                                    ? palette.outlineSubtle
                                    : palette.isDark
                                    ? Colors.white.withValues(alpha: tier == CampusGlassTier.full ? .16 : .11)
                                    : Colors.white.withValues(alpha: tier == CampusGlassTier.full ? .68 : .45),
                              ),
                            ),
                          ),
                          ),
                        ),
                        Row(
                          children: [
                            for (var index = 0; index < labels.length; index++)
                              Expanded(
                                child: Semantics(
                                  button: true,
                                  selected: index == widget.selected,
                                  label: _badge(index) > 0 ? '${labels[index]}，${_badge(index)} 条未读' : _dot(index) ? '${labels[index]}，有新的' : labels[index],
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(24),
                                    // 底栏的按压反馈由玻璃透镜承担，不再叠按下变暗，否则会被透镜折射成镜内色块。
                                    highlightColor: Colors.transparent,
                                    onTap: () {
                                      if (_tapCommitted) {
                                        _tapCommitted = false;
                                        return;
                                      }
                                      if (_pointer != null || _dragging) return;
                                      if (index == widget.selected) widget.onReselected?.call(index);
                                      _commit(index);
                                    },
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Stack(clipBehavior: Clip.none, children: [
                                          CampusMorphIcon(
                                            from: icons[index],
                                            to: selectedIcons[index],
                                            selected: widget.selected == index,
                                            size: 24,
                                            color: preview == index
                                                ? CampusPalette.of(context)
                                                      .primary
                                                : CampusPalette.of(context)
                                                      .onSurfaceVariant,
                                          ),
                                          // 未读角标：警示红底白字（同 iOS 角标），状态信息不用主色。
                                          if (_badge(index) > 0)
                                            PositionedDirectional(
                                              start: 14,
                                              top: -6,
                                              child: ExcludeSemantics(child: Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 5),
                                                constraints: const BoxConstraints(minWidth: 18),
                                                decoration: BoxDecoration(color: CampusPalette.of(context).dangerFill, borderRadius: BorderRadius.circular(9)),
                                                child: Text(_badge(index) > 99 ? '99+' : '${_badge(index)}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, height: 1.3, color: Colors.white)),
                                              )),
                                            ),
                                          // 不计数的新内容：同色小圆点，落在角标的位置上（图标右上）。
                                          if (_dot(index))
                                            PositionedDirectional(
                                              start: 20,
                                              top: -2,
                                              child: SizedBox.square(dimension: 8, child: DecoratedBox(decoration: BoxDecoration(color: CampusPalette.of(context).dangerFill, shape: BoxShape.circle))),
                                            ),
                                        ]),
                                        const SizedBox(height: CampusGap.hairline),
                                        Text(
                                          labels[index],
                                          style: DragNavigationBar.labelStyle.copyWith(
                                            color: preview == index
                                                ? CampusPalette.of(context)
                                                      .primary
                                                : CampusPalette.of(context)
                                                      .onSurfaceVariant,
                                            fontWeight: preview == index
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
            );
          },
        )),
      ),
    );
  }
}
