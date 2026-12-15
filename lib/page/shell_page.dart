import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/application/developer_notes.dart';
import 'package:superxd/social/social_service.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/campus_side_drawer.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/status_bar_scroll.dart';

class ShellPage extends StatelessWidget {
  const ShellPage({super.key, required this.navigationShell, this.social, this.notes, this.revealed, this.reveal, this.drawer});
  final StatefulNavigationShell navigationShell;
  // 私信未读数显示在“消息”上；为空时不显示。
  final SocialService? social;
  // 开发者的话有没读的信时“我的”上一个小圆点（人工决策见 domain/developer_note.dart）。
  final DeveloperNotes? notes;
  // 开屏是否走完（系统底栏在 Flutter 之上，开屏未开始溶解时不出现）；为空当作没有开屏。
  final ValueListenable<bool>? revealed;
  // 开屏溶解进度（0–1）：供原生底栏随开屏淡出同步显形；为空时沿用 revealed。
  final ValueListenable<double>? reveal;
  // 今天页的侧栏（人工决策见 side_drawer.dart）：只在今天这一栏能拉出，整个壳（含底栏）跟着往右推；为空没有侧栏。
  final Widget? drawer;
  // iOS 26 起用系统底栏，更早的 iOS 与安卓用自绘的悬浮玻璃底栏（[人工决策] 见 theme/native_glass.dart 的 campusSystemTabBar）。
  @override
  Widget build(BuildContext context) {
    if (!campusOhos && !campusSystemTabBar) return _layout(context);
    return ListenableBuilder(
      listenable: campusOhos ? Listenable.merge([campusOhosApiChanges, _nativeBarHeight]) : _nativeBarHeight,
      builder: (context, _) => _layout(context, nativeHeight: campusSystemTabBar
          ? (_nativeBarHeight.value ?? 49 + MediaQuery.paddingOf(context).bottom)
          : null),
    );
  }

  Widget _layout(BuildContext context, {double? nativeHeight}) {
    final permanent = campusOhos && drawer != null && MediaQuery.sizeOf(context).width >= 840;
    if (permanent) nativeHeight = null;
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
      // 顶栏按钮与悬浮底栏分处分支内外、纵距横跨整屏且模糊半径不同：顶栏由 CampusTopBar 自行持有稳定 BackdropKey，
      // 避免跨 AnimatedBranches 共享同一键导致底栏采样到切栏前旧帧缓冲或迫使引擎扩窗全屏模糊。
      child: _drawer(context, permanent, Scaffold(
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
                    reveal: reveal,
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
                                  // iOS 16–18 与鸿蒙 API 17–22 用的也是这条自绘底栏，保留再点当前项回首页或滚回顶部；安卓不变。
                                  onReselected: campusIos || campusOhos ? _reselect : null,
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

  Widget _drawer(BuildContext context, bool permanent, Widget shell) => switch (drawer) {
    final drawer? when permanent => Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(width: 280, child: drawer),
      VerticalDivider(width: 1, thickness: 1, color: Theme.of(context).colorScheme.outlineVariant),
      Expanded(child: LayoutBuilder(builder: (context, constraints) {
        final media = MediaQuery.of(context);
        return MediaQuery(data: media.copyWith(size: constraints.biggest), child: shell);
      })),
    ]),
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

// [人工决策-2026-09-27 16:30:11] 栏内起拖后即使离栏仍跟随横坐标；正常松手吸附最近模块且只提交一次，系统取消/后台不提交。
// [人工决策-2026-12-06 14:40:00] 底栏全面升级为华为鸿蒙 HdsTabs 沉浸光感 + 光随指动（pointLight / IlluminatedType.BORDER_CONTENT，取代内层选中胶囊框与折射放大镜）：
// 1. 静息态去掉内层选中胶囊框，仅保留外层跑道形通透雾化玻璃底栏；当前项以鲜明激活色（palette.navAccent，八套深浅配色对比度 >= 4.5:1）直染填充图标与半粗体文字，高对比度无障碍模式下补充清晰轮廓框。
// 2. 触控、按住与滑动全程零延迟触发鸿蒙同款光随指动：在独立 RepaintBoundary 画布上绘制连续跟随指尖的激活色体积漫射光晕（CONTENT）与跑道边缘动态流光轮廓（BORDER），
//    零离屏折射着色器、零二次背景采样、拖动帧零子树组件重建，彻底消除底栏交互掉帧。
// [人工决策-2026-12-06 16:24:45] 底栏补齐华为鸿蒙 HdsTabs 果冻弹性物理（interpolatingSpring / 体积守恒液态形变，取代刚性静态跑道）：
// 1. 容器果冻充盈与二维牵引：触指瞬间整条悬浮跑道以弹簧充盈鼓起，手指上下偏移或拉过左右端帽时沿牵引方向阻尼拉伸、正交轴体积守恒微收，松手（含快按脉冲）以欠阻尼弹簧轻弹一次回位；
// 2. 液态光滴与活跃项微弹：光随指动内层凝聚柔润水滴光核，随横向滑速与边缘牵引做体积守恒椭圆拉伸，跨槽切换与点按同步赋予当前活跃图标文字轻盈浮起回弹，静息态完全旁路矩阵零开销。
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

class _DragNavigationBarState extends State<DragNavigationBar>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // 按住满 150ms 视为驻留选栏（松手直接按驻留槽位提交，同滑动松手）。
  static const _holdCommitDelay = Duration(milliseconds: 150);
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
  late final Listenable _jellyShellListenable = Listenable.merge([
    _jellyPress,
    _pullX,
    _pullY,
    _velocity,
    _position,
  ]);
  late final Listenable _jellyRowListenable = Listenable.merge([
    _jellyPress,
    _pullX,
    _pullY,
  ]);
  // 外层跑道坐标系下的实时触点与快按落点锚定（仅驱动独立光晕画布重绘，不触发组件树 build）。
  final _pointerOuter = ValueNotifier<Offset?>(null);
  final _tapAnchorOuter = ValueNotifier<Offset?>(null);
  late int _committedIndex = widget.selected;
  late final _activeTab = ValueNotifier<int>(widget.selected);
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

  double _slotFor(int index) => (_rtl ? 3 - index : index).toDouble();
  int _indexAt(double slot) => _rtl ? 3 - slot.round() : slot.round();
  double _slotAt(Offset global) {
    final box = _barKey.currentContext!.findRenderObject()! as RenderBox;
    final x = box.globalToLocal(global).dx;
    return (x / (box.size.width / 4) - .5).clamp(0.0, 3.0);
  }

  Offset _outerAt(Offset global) {
    final box = _barKey.currentContext!.findRenderObject()! as RenderBox;
    return box.globalToLocal(global) + const Offset(8, 4);
  }

  void _syncActiveTab({bool haptic = false}) {
    final next = (_dragging || _held) ? _indexAt(_position.value) : _committedIndex;
    if (next == _activeTab.value) return;
    _activeTab.value = next;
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
    final innerWidth = math.max(1.0, outerSize.width - 16);
    final slotWidth = innerWidth / 4;
    final firstCenter = 8 + .5 * slotWidth;
    final lastCenter = 8 + 3.5 * slotWidth;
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
    _position.addListener(_onPositionChanged);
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
  void didUpdateWidget(DragNavigationBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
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
    _activeTab.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _position.dispose();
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
    final innerHeight = DragNavigationBar.heightOf(context);
    final outerHeight = innerHeight + 8;
    final highContrast = MediaQuery.highContrastOf(context);
    return SizedBox(
      height: outerHeight,
      child: LayoutBuilder(
        builder: (context, outerConstraints) {
          final outerWidth = outerConstraints.maxWidth;
          final outerSize = Size(outerWidth, outerHeight);
          final slotWidth = math.max(1.0, (outerWidth - 16) / 4);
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
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                // 栏里的字（名字与未读角标）最多放大到 labelMaxScale 倍，见 heightOf 上的人工决策。
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: DragNavigationBar.labelMaxScale,
                  child: Listener(
                    onPointerDown: (event) {
                      if (_pointer != null) return;
                      _pointer = event.pointer;
                      _held = false;
                      _tapCommitted = false;
                      _lastGlobal = event.position;
                      final outer = event.localPosition + const Offset(8, 4);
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
                          // 彻底消除切栏与拖滑期间每帧标脏父级 RenderStack 重排全部四个页签子树。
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
                            child: ValueListenableBuilder<int>(
                              valueListenable: _activeTab,
                              builder: (context, active, _) {
                                final palette = CampusPalette.of(context);
                                final activeColor = palette.navAccent;
                                final inactiveColor = palette.onSurfaceVariant;
                                return Row(
                                  children: [
                                    for (var index = 0; index < labels.length; index++)
                                      Expanded(
                                        child: Semantics(
                                          button: true,
                                          selected: index == widget.selected,
                                          label: _badge(index) > 0
                                              ? '${labels[index]}，${_badge(index)} 条未读'
                                              : _dot(index)
                                              ? '${labels[index]}，有新的'
                                              : labels[index],
                                          child: InkWell(
                                            borderRadius: BorderRadius.circular(24),
                                            // 底栏按压反馈由鸿蒙光随指动承担，不叠常规灰暗按压底块。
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
                                            child: AnimatedBuilder(
                                              animation: _jellyPress,
                                              builder: (context, tabChild) {
                                                final raw = active == index ? _jellyPress.value.clamp(-.18, 1.25) : 0.0;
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
                                                CampusMorphIcon(
                                                  from: icons[index],
                                                  to: selectedIcons[index],
                                                  selected: widget.selected == index,
                                                  size: 24,
                                                  color: active == index ? activeColor : inactiveColor,
                                                ),
                                                // 未读角标：警示红底白字（同 iOS 角标），状态信息不用主色。
                                                if (_badge(index) > 0)
                                                  PositionedDirectional(
                                                    start: 14,
                                                    top: -6,
                                                    child: ExcludeSemantics(child: Container(
                                                      padding: const EdgeInsets.symmetric(horizontal: 5),
                                                      constraints: const BoxConstraints(minWidth: 18),
                                                      decoration: BoxDecoration(color: palette.dangerFill, borderRadius: BorderRadius.circular(9)),
                                                      child: Text(_badge(index) > 99 ? '99+' : '${_badge(index)}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, height: 1.3, color: Colors.white)),
                                                    )),
                                                  ),
                                                // 不计数的新内容：同色小圆点，落在角标的位置上（图标右上）。
                                                if (_dot(index))
                                                  PositionedDirectional(
                                                    start: 20,
                                                    top: -2,
                                                    child: SizedBox.square(dimension: 8, child: DecoratedBox(decoration: BoxDecoration(color: palette.dangerFill, shape: BoxShape.circle))),
                                                  ),
                                              ]),
                                                const SizedBox(height: CampusGap.hairline),
                                                ExcludeSemantics(child: Text(
                                                  labels[index],
                                                  style: DragNavigationBar.labelStyle.copyWith(
                                                    color: active == index ? activeColor : inactiveColor,
                                                    fontWeight: active == index ? FontWeight.w600 : FontWeight.w400,
                                                  ),
                                                )),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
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
    final innerWidth = math.max(1.0, size.width - 16);
    final slotWidth = innerWidth / 4;
    final slotCenter = Offset(8 + (position.value + .5) * slotWidth, size.height * .52);
    final live = pointerOuter.value ?? tapAnchorOuter.value;
    final rawX = live?.dx ?? slotCenter.dx;
    final rawY = live == null
        ? slotCenter.dy
        : size.height * .52 + (live.dy - size.height * .52).clamp(-16.0, 16.0) * .45;
    final endInset = math.min(size.height * .44, size.width * .25);
    return Offset(
      rawX.clamp(endInset, size.width - endInset),
      rawY.clamp(size.height * .22, size.height * .80),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final alphaScale = intensity;
    if (alphaScale <= .002 || size.isEmpty) return;
    final innerWidth = math.max(1.0, size.width - 16);
    final slotWidth = innerWidth / 4;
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

    final haloRadius = math.max(slotWidth * 1.16, 96.0);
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
    final dropRx = math.max(slotWidth * .46, 38.0);
    final dropRy = size.height * .44;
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

    final rimRadius = math.max(slotWidth * 1.56, 134.0);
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
