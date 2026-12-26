import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_background.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/campus_typesetting.dart';

// [人工决策-2026-09-25 16:24:31] 全应用页面360ms进入/320ms返回、弹层300ms，保留即时操作与减少动画，不保留旧账号截图。
// iOS 的页面推入与返回改用系统的 500ms（[人工决策] 见 _IosPageSlide），弹层照旧。
const campusEnter = Duration(milliseconds: 360);
const campusExit = Duration(milliseconds: 320);
const _iosPush = Duration(milliseconds: 500);
const campusOverlay = AnimationStyle(
  duration: Duration(milliseconds: 300),
  reverseDuration: Duration(milliseconds: 260),
  curve: Curves.easeInOutCubic,
  reverseCurve: Curves.easeInOutCubic,
);

// 非订阅式路由句柄：供异步回调（如 waitForCampusRouteSettle）用 getInheritedWidgetOfExactType 读取所在路由，
// 避免页面 State 永久订阅 ModalRoute._ModalScopeStatus 而在子路由推入/返回第 0 帧整页重建。
class _CampusRouteScope extends InheritedWidget {
  const _CampusRouteScope({required this.route, required super.child});
  final PageRoute<dynamic> route;

  static PageRoute<dynamic>? peekOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_CampusRouteScope>()?.route;

  @override
  bool updateShouldNotify(_CampusRouteScope oldWidget) => route != oldWidget.route;
}

Widget campusPageTransition(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  Widget child, {
  bool coversPopup = false,
  PageRoute<dynamic>? route,
}) {
  final Widget transition;
  if (campusIos) {
    transition = _IosPageSlide(animation: animation, secondaryAnimation: secondaryAnimation, child: _CoverBackdrop(animation: animation, child: child));
  } else if (MediaQuery.disableAnimationsOf(context)) {
    transition = child;
  } else {
    transition = _CampusPageSlide(
      route: route,
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      child: coversPopup ? _CoverBackdrop(animation: animation, child: child) : child,
    );
  }
  return route == null ? transition : _CampusRouteScope(route: route, child: transition);
}

// 记录某个下层 PageRoute 之上所有尚在转场中的上层路由（按入栈先后排列：前部可能为处于退出尾段的已 pop 路由，末尾为最新推入路由）。
// 解决旧二级页退出尾段（视觉已近归位但线性 controller 尚未到 0）时用户立即推入新透明页的两类叠层：
// 1. 下层页面按所有上层路由的最大曲线进度 max(p_i) 同步退让，消除 TrainHoppingAnimation 在线性空间等交汇导致的滞后叠层；
// 2. 已被新推入路由追上遮挡的退出尾段旧二级页在交界处精确裁剪直至完全跳过绘制，杜绝三层透明页面交叉叠画鬼影。
class _PreviousTransitionTracker extends ChangeNotifier {
  static final _trackers = Expando<_PreviousTransitionTracker>();
  static _PreviousTransitionTracker? _of(PageRoute<dynamic> route) => _trackers[route];
  static _PreviousTransitionTracker _ensure(PageRoute<dynamic> route) => _trackers[route] ??= _PreviousTransitionTracker();

  final List<_CampusCoverRoute<dynamic>> _above = [];

  bool get hasRoutes => _above.isNotEmpty;
  bool get hasMultipleRoutes => _above.length > 1;

  void attach(_CampusCoverRoute<dynamic> route) {
    if (_above.contains(route)) return;
    _above.add(route);
    final driver = route._progressDriver;
    driver?.addListener(_notify);
    driver?.addStatusListener(_notifyStatus);
    if (_above.length > 1) notifyListeners();
  }

  void detach(_CampusCoverRoute<dynamic> route) {
    if (!_above.remove(route)) return;
    final driver = route._progressDriver;
    driver?.removeListener(_notify);
    driver?.removeStatusListener(_notifyStatus);
    notifyListeners();
  }

  void _notify() => notifyListeners();
  void _notifyStatus(AnimationStatus _) => notifyListeners();

  double leaveProgress({required bool following}) {
    var furthest = 0.0;
    for (final route in _above) {
      final p = route._effectiveProgress(following: following);
      if (p > furthest) furthest = p;
    }
    return furthest;
  }

  double occluderFor(_CampusCoverRoute<dynamic> route, {required bool following}) {
    final index = _above.indexOf(route);
    if (index < 0 || index >= _above.length - 1) return 0.0;
    var furthest = 0.0;
    for (var i = index + 1; i < _above.length; i++) {
      final p = _above[i]._effectiveProgress(following: following);
      if (p > furthest) furthest = p;
    }
    return furthest;
  }
}

// 供 NativeTabBar 在鸿蒙快速退栈并立刻推入新页时共享多路由最大退让进度，与 _CampusPageSlide 保持逐帧对齐。
Listenable? campusRouteLeaveTracker(ModalRoute<Object?> route) =>
    route is PageRoute<dynamic> ? _PreviousTransitionTracker._ensure(route) : null;

double? campusRouteMultiLeaveProgress(ModalRoute<Object?> route, {required bool following}) {
  if (route is! PageRoute<dynamic>) return null;
  final tracker = _PreviousTransitionTracker._of(route);
  if (tracker == null || !tracker.hasMultipleRoutes) return null;
  return tracker.leaveProgress(following: following);
}

// 页面推在弹窗、弹层之上（如协议更新提示里点开政策）：页面透明，下面的弹窗不跟着退场，进出转场时会透过新页露出来、叠成两层，
// 停稳后才被路由摘掉。这时转场期间给页面垫一份同相位的背景副本，像原生打开新页面那样整页盖住弹窗；停稳即撤，背景仍只画一份。
mixin _CampusCoverRoute<T> on PageRoute<T> {
  bool _coversPopup = false;
  // 路由自己的动画控制器：iOS 跟手返回松手后要按系统的收尾曲线续接（见 _IosBackSwipe）。
  AnimationController? _campusController;
  PageRoute<dynamic>? _trackedPrevious;
  CampusRouteCurve? _routeProgress;

  // 直接读取路由自身控制器而非 ModalRoute._animationProxy：
  // Flutter 在新路由第 0 帧 offstage 预构建期间会把 _animationProxy 临时绑定到 kAlwaysCompleteAnimation（1.0），
  // 若直接读 route.animation 会把未出屏的新路由误算成 leave=1.0，把当前旧页整屏推到 -W 外造成一帧空白闪屏。
  Animation<double>? get _progressDriver => _campusController ?? animation;

  double _effectiveProgress({required bool following}) {
    if (offstage) return 0.0;
    final raw = _progressDriver;
    if (raw == null) return 0.0;
    if (following) return raw.value.clamp(0.0, 1.0);
    return (_routeProgress ??= CampusRouteCurve(
      parent: raw,
      curve: campusSpringCurve,
      reverseCurve: campusSpringCurve.flipped,
    )).value;
  }

  void _detachPrevious() {
    final previous = _trackedPrevious;
    if (previous == null) return;
    _trackedPrevious = null;
    _PreviousTransitionTracker._of(previous)?.detach(this);
  }

  void _onOwnStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !isActive) {
      _detachPrevious();
    }
  }

  @override
  void install() {
    super.install();
    animation?.addStatusListener(_onOwnStatus);
  }

  @override
  void didChangePrevious(Route<dynamic>? previousRoute) {
    _coversPopup = previousRoute is PopupRoute;
    final nextPrevious = previousRoute is PageRoute<dynamic> ? previousRoute : null;
    if (!identical(nextPrevious, _trackedPrevious)) {
      _detachPrevious();
      if (nextPrevious != null && (isActive || (animation?.isAnimating ?? false))) {
        _trackedPrevious = nextPrevious;
        _PreviousTransitionTracker._ensure(nextPrevious).attach(this);
      }
    }
    super.didChangePrevious(previousRoute);
  }

  // 新页面盖上来时收起旧页面的提示条（提示属于弹出它的那一页，同 Compose 每页各自的 SnackbarHost），
  // 它可点可划，留在新页面上会挡住点按；弹窗与弹层盖上来时由提示条自己看 campusOverlayDepth。
  @override
  TickerFuture didPush() {
    hideCampusToast();
    return super.didPush();
  }

  @override
  void dispose() {
    animation?.removeStatusListener(_onOwnStatus);
    _detachPrevious();
    _routeProgress?.dispose();
    _routeProgress = null;
    super.dispose();
  }
}

class _CoverBackdrop extends StatefulWidget {
  const _CoverBackdrop({required this.animation, required this.child});
  final Animation<double> animation;
  final Widget child;

  @override
  State<_CoverBackdrop> createState() => _CoverBackdropState();
}

class _CoverBackdropState extends State<_CoverBackdrop> {
  late final _settled = ValueNotifier<bool>(widget.animation.isCompleted);
  // 副本画一次就拍成图，之后每帧只贴图：弹窗开着时云雾停着（见 CampusAtmosphere 的 overlays），副本不会变；
  // 直接画副本每帧要重画几层全屏大渐变，OPPO 上转场每帧多约 3ms。
  final _snapshot = SnapshotController(allowSnapshotting: true);

  void _status(AnimationStatus status) {
    _settled.value = status.isCompleted;
  }

  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_status);
  }

  @override
  void didUpdateWidget(_CoverBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation == widget.animation) return;
    oldWidget.animation.removeStatusListener(_status);
    widget.animation.addStatusListener(_status);
    _settled.value = widget.animation.isCompleted;
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_status);
    _settled.dispose();
    _snapshot.dispose();
    super.dispose();
  }

  // 副本与页面同在平移里；子树位置不变，转场停稳摘除快照时只局部更新背景槽，不触发上层页面重建。
  @override
  Widget build(BuildContext context) {
    final backdrop = CampusBackdrop.maybeOf(context);
    return Stack(fit: StackFit.expand, children: [
      if (backdrop == null)
        const SizedBox.shrink()
      else
        ValueListenableBuilder<bool>(
          valueListenable: _settled,
          builder: (context, settled, _) => settled ? const SizedBox.shrink() : SnapshotWidget(controller: _snapshot, child: backdrop(context)),
        ),
      widget.child,
    ]);
  }
}

// 页面透明、共用一份背景，新旧页整屏并排平移、互不重叠；不淡入淡出：玻璃在 Opacity 下取不到背景，
// 整段转场会显示成底色，最后一帧才突然变回玻璃。旧页由新页同一进度、同一曲线推出，全程连续退场。
// 曲线为临界阻尼弹簧（见 campus_motion.dart），推入与返回都先快后慢；跟手返回期间（含松手后的收尾）按进度线性
// 平移，页面严格跟着手指，收尾到端点时两种映射重合，切回曲线不跳。
class _CampusPageSlide extends StatefulWidget {
  const _CampusPageSlide({required this.animation, required this.secondaryAnimation, required this.child, this.route});
  final PageRoute<dynamic>? route;
  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<_CampusPageSlide> createState() => _CampusPageSlideState();
}

List<ScrollHoldController> _holdActiveScrolls(BuildContext context) {
  final holds = <ScrollHoldController>[];
  void visit(Element element) {
    if (element is StatefulElement) {
      final state = element.state;
      if (state is ScrollableState && state.mounted) {
        final position = state.position;
        if (position.hasPixels && position.isScrollingNotifier.value) {
          holds.add(position.hold(() {}));
        }
      }
    }
    element.visitChildren(visit);
  }

  if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) context.visitChildElements(visit);
    });
  } else {
    context.visitChildElements(visit);
  }
  return holds;
}

class _CampusPageSlideState extends State<_CampusPageSlide> {
  late CampusRouteCurve _enter = _curved(widget.animation);
  late CampusRouteCurve _leave = _curved(widget.secondaryAnimation);
  _PreviousTransitionTracker? _tracker;
  late Listenable _slideMotion;
  VoidCallback? _releaseInteraction;
  bool _haltedOnExit = false;

  void _rebuildSlideMotion() {
    _slideMotion = Listenable.merge([widget.animation, widget.secondaryAnimation, _tracker]);
  }

  static CampusRouteCurve _curved(Animation<double> parent) =>
      CampusRouteCurve(parent: parent, curve: campusSpringCurve, reverseCurve: campusSpringCurve.flipped);

  void _syncInteraction([AnimationStatus? status]) {
    if (status == AnimationStatus.reverse && !_haltedOnExit && mounted) {
      _haltedOnExit = true;
      _holdActiveScrolls(context);
    } else if (widget.animation.status == AnimationStatus.completed || widget.animation.status == AnimationStatus.forward) {
      _haltedOnExit = false;
    }
    final moving = widget.animation.isAnimating || widget.secondaryAnimation.isAnimating;
    if (moving) {
      _releaseInteraction ??= campusInteractionActive.acquire();
    } else {
      _releaseInteraction?.call();
      _releaseInteraction = null;
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.route != null) _tracker = _PreviousTransitionTracker._ensure(widget.route!);
    _rebuildSlideMotion();
    widget.animation.addStatusListener(_syncInteraction);
    widget.secondaryAnimation.addStatusListener(_syncInteraction);
    _syncInteraction();
  }

  @override
  void didUpdateWidget(_CampusPageSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    var motionChanged = false;
    if (oldWidget.route != widget.route) {
      _tracker = widget.route == null ? null : _PreviousTransitionTracker._ensure(widget.route!);
      motionChanged = true;
    }
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeStatusListener(_syncInteraction);
      widget.animation.addStatusListener(_syncInteraction);
      _enter.dispose();
      _enter = _curved(widget.animation);
      motionChanged = true;
    }
    if (oldWidget.secondaryAnimation != widget.secondaryAnimation) {
      oldWidget.secondaryAnimation.removeStatusListener(_syncInteraction);
      widget.secondaryAnimation.addStatusListener(_syncInteraction);
      _leave.dispose();
      _leave = _curved(widget.secondaryAnimation);
      motionChanged = true;
    }
    if (motionChanged) _rebuildSlideMotion();
    _syncInteraction();
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_syncInteraction);
    widget.secondaryAnimation.removeStatusListener(_syncInteraction);
    _releaseInteraction?.call();
    _releaseInteraction = null;
    _enter.dispose();
    _leave.dispose();
    super.dispose();
  }

  double _leaveValue(bool following) {
    // 常规双页推入/返回（_above 仅 1 条路由）直接走 Flutter 原生 secondaryAnimation + CampusRouteCurve，零额外监听、永不与 offstage 代理错相；
    // 仅在旧页退出尾段立即推入新页（多条上层路由同时在场）时切入 _PreviousTransitionTracker 取 max(p_i) 同步退让。
    final tracker = _tracker;
    if (tracker != null && tracker.hasMultipleRoutes) {
      return tracker.leaveProgress(following: following);
    }
    return following ? widget.secondaryAnimation.value : _leave.value;
  }

  double _enterValue(bool following) => following ? widget.animation.value : _enter.value;

  double _visibleFraction(bool following, double enter, double widthPx) {
    final route = widget.route;
    if (route is _CampusCoverRoute<dynamic>) {
      final parent = route._trackedPrevious;
      final parentTracker = parent == null ? null : _PreviousTransitionTracker._of(parent);
      if (parentTracker != null) {
        final occluder = parentTracker.occluderFor(route, following: following);
        if (occluder > 0) return (enter - _alignProgress(occluder, widthPx)).clamp(0.0, 1.0);
      }
    }
    return 1.0;
  }

  // 鸿蒙 Impeller 按亚像素位置缓存字形。整页横移时对齐物理像素，让同一段文字沿用首帧字形。
  // 新旧页和快速退进时的裁剪边共用同一进度取整，半像素处也不会各自舍入而留缝。
  static double _alignProgress(double progress, double widthPx) =>
      widthPx > 0 ? (progress * widthPx).roundToDouble() / widthPx : progress;

  Widget _slide(BuildContext context, bool following) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final direction = rtl ? -1.0 : 1.0;
    final widthPx = campusOhos && !following
        ? (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context)).roundToDouble()
        : 0.0;
    final route = widget.route;
    final parentTracker = route is _CampusCoverRoute<dynamic> && route._trackedPrevious != null
        ? _PreviousTransitionTracker._of(route._trackedPrevious!)
        : null;
    final listenable = Listenable.merge([
      widget.animation,
      widget.secondaryAnimation,
      _tracker,
      parentTracker,
    ]);
    return AnimatedBuilder(
      animation: listenable,
      child: RepaintBoundary(
        child: CampusSlideMotion(listenable: _slideMotion, child: widget.child),
      ),
      builder: (context, child) {
        final enter = _alignProgress(_enterValue(following), widthPx);
        final leave = _alignProgress(_leaveValue(following), widthPx);
        final visibleFraction = _visibleFraction(following, enter, widthPx);
        return FractionalTranslation(
          translation: Offset(-direction * leave, 0),
          child: FractionalTranslation(
            translation: Offset(direction * (1 - enter), 0),
            child: _RouteViewportClip(
              visibleFraction: visibleFraction,
              rtl: rtl,
              child: child!,
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final gesture = Navigator.maybeOf(context)?.userGestureInProgressNotifier;
    return gesture == null
        ? _slide(context, false)
        : ValueListenableBuilder<bool>(valueListenable: gesture, builder: (context, following, _) => _slide(context, following));
  }
}

// 仅对快速退进时被新推入页追上的退出尾段旧页精确裁除重叠带（visibleFraction < 1）；
// 常规双页转场与静息态（visibleFraction >= 1）完全直通绘制、不建任何裁剪图层，且保持组件树深度恒定不重建子树。
class _RouteViewportClip extends SingleChildRenderObjectWidget {
  const _RouteViewportClip({
    required this.visibleFraction,
    required this.rtl,
    required Widget super.child,
  });

  final double visibleFraction;
  final bool rtl;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRouteViewportClip(visibleFraction, rtl);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    final box = renderObject as _RenderRouteViewportClip;
    box
      ..visibleFraction = visibleFraction
      ..rtl = rtl;
  }
}

class _RenderRouteViewportClip extends RenderProxyBox {
  _RenderRouteViewportClip(this._visibleFraction, this._rtl);

  double _visibleFraction;
  set visibleFraction(double value) {
    if (_visibleFraction == value) return;
    _visibleFraction = value;
    markNeedsPaint();
  }

  bool _rtl;
  set rtl(bool value) {
    if (_rtl == value) return;
    _rtl = value;
    markNeedsPaint();
  }

  final _clipLayer = LayerHandle<ClipRectLayer>();

  @override
  void paint(PaintingContext context, Offset offset) {
    final currentChild = child;
    if (currentChild == null) return;
    if (_visibleFraction <= 0) {
      _clipLayer.layer = null;
      return;
    }
    // 仅在被新推入页追上裁除重叠带（visibleFraction < 1，即快速退进三层路由叠层场景）时才压入 ClipRectLayer；
    // 常规双页推入/返回（visibleFraction >= 1）全程直通绘制，避免转场首尾反复重建/重挂整页裁剪层（侧栏与底栏分支已各自就近裁剪）。
    if (_visibleFraction >= 1.0) {
      _clipLayer.layer = null;
      context.paintChild(currentChild, offset);
      return;
    }
    final width = size.width * _visibleFraction.clamp(0.0, 1.0);
    final rect = _rtl
        ? Rect.fromLTWH(size.width - width, 0, width, size.height)
        : Rect.fromLTWH(0, 0, width, size.height);
    _clipLayer.layer = context.pushClipRect(
      needsCompositing,
      offset,
      rect,
      super.paint,
      clipBehavior: Clip.hardEdge,
      oldLayer: _clipLayer.layer,
    );
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    super.dispose();
  }
}

// [人工决策-2026-10-04 16:08:17] 开启跟手返回：侧滑时页面随手指平移，松手续接返回或回弹，只作用于最前面的页面；用户实测确认。
// 跟手返回（Android 14 起的预测性返回，同 iOS、鸿蒙的侧滑返回）：手势中页面随手指平移、露出上一页，
// 松手由系统判定返回或回弹，都从当前位置续接。只有真正在最前面的页面响应：底栏其他分支里压着的页面、
// 被上层页面盖住的页面都不响应，否则一次手势会把看不见的页面也返回掉。
// 不允许返回的页面（首页、有未保存编辑的 PopScope）和减少动画时不接管，手势按普通返回处理。
class _CampusBackGesture extends StatefulWidget {
  const _CampusBackGesture({required this.route, required this.child});
  final PageRoute<dynamic> route;
  final Widget child;

  @override
  State<_CampusBackGesture> createState() => _CampusBackGestureState();
}

class _CampusBackGestureState extends State<_CampusBackGesture> with WidgetsBindingObserver {
  bool _tracking = false;
  List<ScrollHoldController> _backHolds = const [];

  // 被不透明页面盖住的路由、底栏不可见的分支都处在关闭的 TickerMode 下，据此排除。
  bool get _frontmost => widget.route.isCurrent && widget.route.popGestureEnabled && TickerMode.valuesOf(context).enabled;

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent || MediaQuery.disableAnimationsOf(context) || !_frontmost) return false;
    _tracking = true;
    _backHolds = _holdActiveScrolls(context);
    widget.route.handleStartBackGesture(progress: 1 - backEvent.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (_tracking) widget.route.handleUpdateBackGestureProgress(progress: 1 - backEvent.progress);
  }

  @override
  void handleCancelBackGesture() {
    if (!_tracking) return;
    _tracking = false;
    final holds = _backHolds;
    _backHolds = const [];
    for (final hold in holds) {
      hold.cancel();
    }
    widget.route.handleCancelBackGesture();
  }

  // 不用路由自带的 handleCommitBackGesture：它在返回中把进度重置到 1 再倒放，并排平移会先跳回原位。
  // 直接返回，路由从手指松开的进度倒放；收尾结束再结束手势状态，期间保持线性跟手映射。
  @override
  void handleCommitBackGesture() {
    if (!_tracking) return;
    _tracking = false;
    _backHolds = const [];
    final navigator = widget.route.navigator!, animation = widget.route.animation!;
    navigator.pop();
    if (!animation.isAnimating) {
      navigator.didStopUserGesture();
      return;
    }
    late final AnimationStatusListener settled;
    settled = (status) {
      if (status.isAnimating) return;
      animation.removeStatusListener(settled);
      navigator.didStopUserGesture();
    };
    animation.addStatusListener(settled);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// [人工决策-2026-09-25 17:43:48] GoRouter与push统一Material路由契约，旧页在完整进度内退场，不前半段抢先消失。
MaterialPage<void> campusPage({required LocalKey key, required Widget child}) => _CampusPage<void>(key: key, child: child);

// 全应用页面路由一律用它（GoRouter 页面经 campusPage），不直接用 MaterialPageRoute：契约与转场同 Material，
// 只是转场计时从新页首帧画完后开始，首帧再慢也能完整滑入，不会硬切（见 CampusFirstFrameVsync）。
class CampusPageRoute<T> extends MaterialPageRoute<T> with _CampusCoverRoute<T> {
  CampusPageRoute({required super.builder, super.settings, this.name});
  // 开启 --obfuscate 后 runtimeType 会被混淆成短符号；关键命令式路由显式传 name（或走 settings.name），诊断日志可读。
  final String? name;
  // 开发者模式下记一笔命令式推入与返回的页面（go_router 的页面按路径另记，见 app_diagnostics.dart 的 watchRoutes），
  // 卡顿统计才对得上是哪个页面（10-27 iPhone 日志里卡得最重的两段落在这类页面上，看不出是哪页）。
  String? _page;
  // 缓存页面根组件实例：GoRouter 响应系统返回键重绘 Navigator 时会向栈内路由派发 changedExternalState()
  // 并清空 ModalRoute._page；若每次重调 builder(context) 会新建含新闭包的页面实例，导致正在退出的
  // 命令式页面（如 ScheduleEditorPage）在返回第 0 帧整页重建（600+ 节点、13ms+ BUILD）。
  Widget? _cachedContent;
  @override
  AnimationController createAnimationController() => _campusController = _firstFrameController(this);
  @override
  Widget buildContent(BuildContext context) {
    final page = _cachedContent ??= super.buildContent(context);
    if (_page == null) {
      _page = name ?? settings.name ?? page.runtimeType.toString();
      if (campusDiagnostics) campusLog('[Route] action=push page=$_page');
    }
    return page;
  }

  @override
  bool didPop(T? result) {
    if (campusDiagnostics && _page != null) campusLog('[Route] action=pop page=$_page');
    return super.didPop(result);
  }

  @override
  void dispose() {
    _cachedContent = null;
    super.dispose();
  }
}

AnimationController _firstFrameController(PageRoute<dynamic> route) => AnimationController(
  duration: route.transitionDuration,
  reverseDuration: route.reverseTransitionDuration,
  debugLabel: route.debugLabel,
  vsync: CampusFirstFrameVsync(
    route.navigator!,
    holdWhile: () => route.offstage,
    guardOnstageFrames: 6,
  ),
);

class _CampusPage<T> extends MaterialPage<T> {
  const _CampusPage({required super.key, required super.child});
  @override
  Route<T> createRoute(BuildContext context) => _CampusPageBasedRoute<T>(page: this);
}

class _CampusPageBasedRoute<T> extends PageRoute<T> with MaterialRouteTransitionMixin<T>, _CampusCoverRoute<T> {
  _CampusPageBasedRoute({required MaterialPage<T> page}) : super(settings: page);
  MaterialPage<T> get _page => settings as MaterialPage<T>;
  @override
  Widget buildContent(BuildContext context) => _page.child;
  @override
  bool get maintainState => _page.maintainState;
  @override
  bool get fullscreenDialog => _page.fullscreenDialog;
  @override
  String get debugLabel => '${super.debugLabel}(${_page.name})';
  @override
  AnimationController createAnimationController() => _campusController = _firstFrameController(this);
}

class CampusPageTransitions extends PageTransitionsBuilder {
  const CampusPageTransitions();
  @override
  Duration get transitionDuration => campusIos ? _iosPush : campusEnter;
  @override
  Duration get reverseTransitionDuration => campusIos ? _iosPush : campusExit;
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => campusIos
      ? _IosBackSwipe(route: route, child: campusPageTransition(context, animation, secondaryAnimation, child, route: route))
      : _CampusBackGesture(route: route, child: campusPageTransition(context, animation, secondaryAnimation, child, route: route, coversPopup: route is _CampusCoverRoute<T> && route._coversPopup));
}

// [人工决策-2026-10-27 00:26:51] iOS 的页面转场同系统推入（用户选定「iOS 系统推入样式」，取代 09-25「整屏并排平移」与 360/320ms 在 iOS 上的做法，安卓照旧）：
// 新页面从右边盖进来、左边缘带一道阴影，旧页面左移三分之一并略微变暗；两页的曲线与 500ms 时长同 Flutter 的 CupertinoPageRoute，
// 系统底栏跟着壳页走用的是同一对曲线（见 native_glass.dart 的 NativeTabBar）。页面透明、共用一份背景，所以新页面在转场期间垫一份背景副本
// （_CoverBackdrop，停稳即撤），盖住下面的旧页面。变暗是画在旧页面上的一层，不用祖先 Opacity（玻璃在半透明图层下取不到背景）。
// 跟手返回期间按进度线性平移；减少动画时推入与返回直接到位，跟手返回照样跟手。
class _IosPageSlide extends StatefulWidget {
  const _IosPageSlide({required this.animation, required this.secondaryAnimation, required this.child});
  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<_IosPageSlide> createState() => _IosPageSlideState();
}

class _IosPageSlideState extends State<_IosPageSlide> {
  late CampusRouteCurve _enter = NativeTabBar.enterCurve(widget.animation);
  late CampusRouteCurve _leave = NativeTabBar.leaveCurve(widget.secondaryAnimation);
  bool _haltedOnExit = false;

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.reverse && !_haltedOnExit && mounted) {
      _haltedOnExit = true;
      _holdActiveScrolls(context);
    } else if (status == AnimationStatus.completed || status == AnimationStatus.forward) {
      _haltedOnExit = false;
    }
  }

  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_onStatus);
  }

  @override
  void didUpdateWidget(_IosPageSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeStatusListener(_onStatus);
      widget.animation.addStatusListener(_onStatus);
      _enter.dispose();
      _enter = NativeTabBar.enterCurve(widget.animation);
    }
    if (oldWidget.secondaryAnimation != widget.secondaryAnimation) {
      _leave.dispose();
      _leave = NativeTabBar.leaveCurve(widget.secondaryAnimation);
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onStatus);
    _enter.dispose();
    _leave.dispose();
    super.dispose();
  }

  Widget _slide(BuildContext context, bool following) {
    if (MediaQuery.disableAnimationsOf(context) && !following) return widget.child;
    final direction = Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;
    final enter = following ? widget.animation : _enter, leave = following ? widget.secondaryAnimation : _leave;
    return SlideTransition(
      position: leave.drive(Tween(begin: Offset.zero, end: Offset(-direction / 3, 0))),
      transformHitTests: false,
      child: Stack(fit: StackFit.expand, children: [
        SlideTransition(
          position: enter.drive(Tween(begin: Offset(direction, 0), end: Offset.zero)),
          child: CustomPaint(painter: _IosEdgeShadow(enter, direction), child: RepaintBoundary(child: widget.child)),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: leave,
              builder: (context, _) => leave.value <= 0 ? const SizedBox.shrink() : ColoredBox(color: Colors.black.withValues(alpha: .094 * leave.value)),
            ),
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final gesture = Navigator.maybeOf(context)?.userGestureInProgressNotifier;
    return gesture == null
        ? _slide(context, false)
        : ValueListenableBuilder<bool>(valueListenable: gesture, builder: (context, following, _) => _slide(context, following));
  }
}

// 新页面左边缘外的阴影（同 Flutter 的 CupertinoPageTransition）：宽为页面的 5%，随进入的进度加深；停稳时在屏幕外。
class _IosEdgeShadow extends CustomPainter {
  _IosEdgeShadow(this.progress, this.direction) : super(repaint: progress);
  final Animation<double> progress;
  final double direction;

  @override
  void paint(Canvas canvas, Size size) {
    final strength = progress.value;
    if (strength <= 0 || strength >= 1) return;
    final width = size.width * .05;
    final rect = direction > 0 ? Rect.fromLTWH(-width, 0, width, size.height) : Rect.fromLTWH(size.width, 0, width, size.height);
    canvas.drawRect(rect, Paint()..shader = LinearGradient(
      begin: direction > 0 ? Alignment.centerLeft : Alignment.centerRight,
      end: direction > 0 ? Alignment.centerRight : Alignment.centerLeft,
      colors: [for (final alpha in const [0, 4, 18, 56]) Color.fromARGB((alpha * strength).round(), 0, 0, 0)],
      stops: const [0, .3, .6, 1],
    ).createShader(rect));
  }

  @override
  bool shouldRepaint(_IosEdgeShadow oldDelegate) => oldDelegate.progress != progress || oldDelegate.direction != direction;
}

// [人工决策] 见 _IosPageSlide：iOS 跟手返回在页面任意位置向右滑都能返回（同 iOS 26 的系统导航），页面随手指平移，
// 松手按速度与位置决定返回还是弹回（同 CupertinoPageRoute：快甩超过每秒一屏宽按方向，否则过半返回），收尾 350ms。
// 只有最前面的页面响应；首页与有未保存编辑（PopScope 不许返回）的页面不接；横向滚动的列表、滑杆、输入框等里层手势优先。
class _IosBackSwipe extends StatefulWidget {
  const _IosBackSwipe({required this.route, required this.child});
  final PageRoute<dynamic> route;
  final Widget child;

  @override
  State<_IosBackSwipe> createState() => _IosBackSwipeState();
}

class _IosBackSwipeState extends State<_IosBackSwipe> {
  static const _settle = Duration(milliseconds: 350);
  bool _tracking = false;

  void _start(DragStartDetails details) {
    final route = widget.route;
    if (!route.isCurrent || !route.popGestureEnabled || !TickerMode.valuesOf(context).enabled) return;
    _tracking = true;
    route.handleStartBackGesture(progress: 1);
  }

  double get _width => context.size?.width ?? 1;

  double get _direction => Directionality.of(context) == TextDirection.rtl ? -1 : 1;

  void _update(DragUpdateDetails details) {
    if (!_tracking) return;
    widget.route.handleUpdateBackGestureProgress(progress: (widget.route.animation!.value - _direction * details.primaryDelta! / _width).clamp(0.0, 1.0));
  }

  void _end(double velocity) {
    if (!_tracking) return;
    _tracking = false;
    final route = widget.route;
    final navigator = route.navigator!;
    final controller = route is _CampusCoverRoute ? route._campusController : null;
    if (controller == null || !route.isCurrent) {
      route.handleCommitBackGesture();
      return;
    }
    final back = velocity.abs() >= 1 ? velocity > 0 : controller.value < .5;
    if (back) {
      navigator.pop();
      if (controller.isAnimating) controller.animateBack(0, duration: _settle, curve: Curves.fastEaseInToSlowEaseOut);
    } else {
      controller.animateTo(1, duration: _settle, curve: Curves.fastEaseInToSlowEaseOut);
    }
    if (!controller.isAnimating) {
      navigator.didStopUserGesture();
      return;
    }
    // 收尾期间保持跟手状态，页面按进度线性走，不中途换曲线。
    late final AnimationStatusListener settled;
    settled = (status) {
      controller.removeStatusListener(settled);
      navigator.didStopUserGesture();
    };
    controller.addStatusListener(settled);
  }

  @override
  Widget build(BuildContext context) => widget.route.isFirst
      ? widget.child
      : GestureDetector(
          behavior: HitTestBehavior.translucent,
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: _start,
          onHorizontalDragUpdate: _update,
          onHorizontalDragEnd: (details) => _end(_direction * details.velocity.pixelsPerSecond.dx / _width),
          onHorizontalDragCancel: () => _end(0),
          child: widget.child,
        );
}

class CampusEntryFade extends StatefulWidget {
  const CampusEntryFade({super.key, required this.child});
  final Widget child;
  @override
  State<CampusEntryFade> createState() => _CampusEntryFadeState();
}

class _CampusEntryFadeState extends State<CampusEntryFade>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: campusEnter,
  );
  bool _started = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
      _started = true;
    } else if (!_started) {
      _started = true;
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // 内容不套透明度，改由上面一层同相位背景淡出，观感等同内容淡入，玻璃从第一帧起取到真实背景；没有背景时直接显示。
  @override
  Widget build(BuildContext context) {
    final backdrop = CampusBackdrop.maybeOf(context);
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) => Stack(
        fit: StackFit.expand,
        children: [
          child!,
          if (backdrop != null && !_controller.isCompleted)
            IgnorePointer(
              child: Opacity(
                opacity: 1 - Curves.easeInOutCubic.transform(_controller.value),
                child: backdrop(context),
              ),
            ),
        ],
      ),
    );
  }
}

// glassPanel 为真表示内容是 CampusGlassDialog 这类 overlay 玻璃面板，由面板按路由进度自己显隐；
// 日期选择器等系统弹窗传 false，仍整体改不透明度。
class CampusDialogRoute<T> extends DialogRoute<T> with CampusOverlayDepthRoute<T> {
  CampusDialogRoute({required super.context, required super.builder, super.barrierDismissible = true, this.glassPanel = true})
      : super(themes: InheritedTheme.capture(from: context, to: Navigator.of(context, rootNavigator: true).context),
          animationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : campusOverlay);
  final bool glassPanel;
  late final Animation<double> _reveal = animation!.drive(CurveTween(curve: Curves.easeInOutCubic));
  @override
  AnimationController createAnimationController() => AnimationController(
    duration: transitionDuration,
    reverseDuration: reverseTransitionDuration,
    debugLabel: debugLabel,
    vsync: CampusFirstFrameVsync(navigator!),
  );
  @override
  Curve get barrierCurve => Curves.easeInOutCubic;
  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    final media = MediaQuery.of(context);
    if (media.disableAnimations) return child;
    // [人工决策-2026-09-25 17:43:48] 遮罩与弹窗共用 route 进度，反向同程，不叠加默认 fade。
    // [人工决策-2026-12-05 14:02:06] 更新上一条：安卓与 iOS 统一遮罩只平滑压暗、不再每帧套全屏可变 sigma 的 BackdropFilter
    // （弹窗卡片本身已有 CampusOverlayGlass 雾化玻璃；全屏可变模糊在 300ms 转场的每一帧都要重采整屏纹理，开启玻璃时极易掉帧）。
    return AnimatedBuilder(animation: animation, child: glassPanel ? CampusOverlayReveal(animation: _reveal, child: child) : child, builder: (context, child) {
      final progress = Curves.easeInOutCubic.transform(animation.value);
      final moved = Transform.translate(offset: Offset(0, 8 * (1 - progress)), child: child);
      return glassPanel ? moved : Opacity(opacity: progress, child: moved);
    });
  }
}

Future<T?> showCampusDialog<T>({required BuildContext context, required WidgetBuilder builder, bool barrierDismissible = true, bool glassPanel = true}) => Navigator.of(context, rootNavigator: true).push<T>(CampusDialogRoute<T>(context: context, builder: builder, barrierDismissible: barrierDismissible, glassPanel: glassPanel));

// [人工决策-2026-12-06 13:09:54] 模块推入途中若恰好遇到政策/协议说明更新（如学习通同意版本升级、启动法务提示、第三方来源首次确认），
// 绝不在 360ms 页面推入动画半途叠弹模态框（真机诊断实测推入峰值叠弹遮罩、栏盖板与多段长文排版会引发剧烈掉帧）；
// 当前已在稳态（或测试直接挂首页）时同步零延迟返回，仅在页面转场或分支滑动进行中等候动画落定后再弹出。
ModalRoute<dynamic>? peekCampusModalRoute(BuildContext context) =>
    _CampusRouteScope.peekOf(context) ?? ModalRoute.of<dynamic>(context);

Future<void> waitForCampusRouteSettle(BuildContext context) {
  if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
    return SynchronousFuture<void>(null);
  }
  final route = peekCampusModalRoute(context);
  final routeMoving = route != null && !route.isFirst && (route.offstage || !(route.animation?.isCompleted ?? true));
  final secondaryMoving = route?.secondaryAnimation?.isAnimating ?? false;
  if (!routeMoving && !secondaryMoving && !campusInteractionActive.value) {
    return SynchronousFuture<void>(null);
  }
  return _awaitRouteSettle(context);
}

Future<void> _awaitRouteSettle(BuildContext context) async {
  const ceiling = Duration(milliseconds: 560);
  final watch = Stopwatch()..start();
  if (context.mounted) {
    final initial = peekCampusModalRoute(context);
    if (initial != null && !initial.isFirst && initial.offstage) {
      await WidgetsBinding.instance.endOfFrame;
    }
  }
  Future<void> waitAnimation(Animation<double>? animation) async {
    if (animation == null || !animation.isAnimating) return;
    final done = Completer<void>();
    void listener(AnimationStatus status) {
      if (!status.isAnimating && !done.isCompleted) done.complete();
    }
    animation.addStatusListener(listener);
    final remaining = ceiling - watch.elapsed;
    if (remaining > Duration.zero) {
      await done.future.timeout(remaining, onTimeout: () {});
    }
    animation.removeStatusListener(listener);
  }
  if (context.mounted) {
    final route = peekCampusModalRoute(context);
    await waitAnimation(route?.animation);
    await waitAnimation(route?.secondaryAnimation);
  }
  if (campusInteractionActive.value) {
    final remaining = ceiling - watch.elapsed;
    if (remaining > Duration.zero) {
      final done = Completer<void>();
      void listener() {
        if (!campusInteractionActive.value && !done.isCompleted) done.complete();
      }
      campusInteractionActive.addListener(listener);
      await done.future.timeout(remaining, onTimeout: () {});
      campusInteractionActive.removeListener(listener);
    }
  }
}

// 统一的玻璃弹窗：版式同 AlertDialog（标题、可滚动内容、右下操作），面板为 overlay 玻璃、圆角 24。
// options 对应 SimpleDialog 的选项行，贴边排列、整体可滚动；solid 为真时固定实色（如验证码需要稳定底色）。
// 弹窗操作区：两个以内按钮等宽并排；三个及以上，或并排时任一个按钮的文字在自己那一半里放不下，就竖排、主操作在最上
// （调用处仍按“取消在前”书写，竖排时倒过来摆；读屏与焦点顺序照写的顺序）。放不放得下按按钮的最大固有宽度判断。
class _CampusDialogActions extends MultiChildRenderObjectWidget {
  const _CampusDialogActions({required this.stacked, required super.children});
  final bool stacked;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderCampusDialogActions(stacked);

  @override
  void updateRenderObject(BuildContext context, _RenderCampusDialogActions renderObject) => renderObject.stacked = stacked;
}

class _DialogActionData extends ContainerBoxParentData<RenderBox> {}

class _RenderCampusDialogActions extends RenderBox with ContainerRenderObjectMixin<RenderBox, _DialogActionData>, RenderBoxContainerDefaultsMixin<RenderBox, _DialogActionData> {
  _RenderCampusDialogActions(this._stacked);
  static const _rowGap = 12.0, _columnGap = 8.0;
  bool _stacked;
  set stacked(bool value) {
    if (value == _stacked) return;
    _stacked = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _DialogActionData) child.parentData = _DialogActionData();
  }

  List<RenderBox> get _children {
    final children = <RenderBox>[];
    var child = firstChild;
    while (child != null) {
      children.add(child);
      child = childAfter(child);
    }
    return children;
  }

  bool _fitsRow(double width) {
    if (_stacked || childCount == 0) return !_stacked;
    final each = (width - _rowGap * (childCount - 1)) / childCount;
    return _children.every((child) => child.getMaxIntrinsicWidth(double.infinity) <= each);
  }

  @override
  double computeMinIntrinsicWidth(double height) => _children.fold(0.0, (widest, child) => math.max(widest, child.getMinIntrinsicWidth(height)));

  @override
  double computeMaxIntrinsicWidth(double height) => _children.fold(0.0, (sum, child) => sum + child.getMaxIntrinsicWidth(height)) + _rowGap * math.max(0, childCount - 1);

  @override
  double computeMinIntrinsicHeight(double width) => _fitsRow(width)
      ? _children.fold(0.0, (tallest, child) => math.max(tallest, child.getMinIntrinsicHeight((width - _rowGap * (childCount - 1)) / childCount)))
      : _children.fold(0.0, (sum, child) => sum + child.getMinIntrinsicHeight(width)) + _columnGap * math.max(0, childCount - 1);

  @override
  double computeMaxIntrinsicHeight(double width) => computeMinIntrinsicHeight(width);

  @override
  Size computeDryLayout(BoxConstraints constraints) => _layout(constraints, dry: true);

  @override
  void performLayout() => size = _layout(constraints, dry: false);

  Size _layout(BoxConstraints constraints, {required bool dry}) {
    final width = constraints.maxWidth;
    final children = _children;
    if (children.isEmpty) return constraints.smallest;
    if (_fitsRow(width)) {
      final each = (width - _rowGap * (children.length - 1)) / children.length;
      final sizes = [for (final child in children) dry ? child.getDryLayout(BoxConstraints.tightFor(width: each)) : (child..layout(BoxConstraints.tightFor(width: each), parentUsesSize: true)).size];
      final height = sizes.fold(0.0, (tallest, size) => math.max(tallest, size.height));
      if (!dry) {
        for (final (index, child) in children.indexed) {
          (child.parentData! as _DialogActionData).offset = Offset(index * (each + _rowGap), (height - child.size.height) / 2);
        }
      }
      return constraints.constrain(Size(width, height));
    }
    var y = 0.0;
    for (final child in children.reversed) {
      final size = dry ? child.getDryLayout(BoxConstraints.tightFor(width: width)) : (child..layout(BoxConstraints.tightFor(width: width), parentUsesSize: true)).size;
      if (!dry) (child.parentData! as _DialogActionData).offset = Offset(0, y);
      y += size.height + _columnGap;
    }
    return constraints.constrain(Size(width, y - _columnGap));
  }

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) => defaultHitTestChildren(result, position: position);
}

class CampusGlassDialog extends StatelessWidget {
  const CampusGlassDialog({
    super.key,
    this.title,
    this.content,
    this.actions = const [],
    this.options,
    this.scrollable = false,
    this.solid = false,
  });
  final Widget? title;
  final Widget? content;
  final List<Widget> actions;
  final List<Widget>? options;
  final bool scrollable;
  final bool solid;

  @override
  Widget build(BuildContext context) {
    final dialogTheme = Theme.of(context).dialogTheme;
    final textTheme = Theme.of(context).textTheme;
    final titleStyle = dialogTheme.titleTextStyle ?? textTheme.headlineSmall!;
    final contentStyle = dialogTheme.contentTextStyle ?? textTheme.bodyMedium!;
    final options = this.options;
    final body = options != null
        ? SingleChildScrollView(child: Material(type: MaterialType.transparency, child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: options)))
        : scrollable
        ? SingleChildScrollView(child: Material(type: MaterialType.transparency, child: content))
        : content;
    final compact = title == null && actions.isEmpty && options == null;
    final contentColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title case final title?)
          Padding(
            padding: EdgeInsets.fromLTRB(24, 24, 24, options == null && body == null ? 20 : 0),
            child: DefaultTextStyle(style: titleStyle, child: title),
          ),
        if (body != null)
          Flexible(
            child: Padding(
              padding: options == null
                  ? EdgeInsets.fromLTRB(24, title == null ? 24 : 16, 24, actions.isEmpty ? 24 : 0)
                  : const EdgeInsets.fromLTRB(0, 12, 0, 16),
              child: DefaultTextStyle(style: contentStyle, child: body),
            ),
          ),
        // [人工决策-2026-10-04 15:29:32] 操作按钮同鸿蒙对话框、iOS 26 弹窗：一到两个等宽并排铺满（取消在左、主操作在右），
        // 三个及以上竖排；操作区的 FilledButton 即本弹窗主操作，自动为强调按钮，TextButton 为中性胶囊。
        // [人工决策-2026-10-19 19:22:39] 两个按钮并排时任一个的文字在半宽里放不下（窄屏、大字号），改为竖排（用户选定，同 iOS、鸿蒙放不下时的做法）：
        // 以前硬并排，「开始同步」在 360dp、1.3 倍字号下折出单独一个「步」。竖排同三个及以上：主操作在最上。
        // iOS 上确认与提示改用系统弹窗、按系统排布（[人工决策] 见 native_glass.dart），带自定义内容的弹窗仍按上两条。
        if (actions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
            child: FilledButtonTheme(
              data: FilledButtonThemeData(style: campusProminent.merge(Theme.of(context).filledButtonTheme.style)),
              child: _CampusDialogActions(stacked: actions.length > 2, children: actions),
            ),
          ),
      ],
    );
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        explicitChildNodes: true,
        label: title == null ? MaterialLocalizations.of(context).alertDialogLabel : null,
        child: CampusOverlayGlass(
          radius: 24,
          solid: solid,
          // 仅无标题无按钮的紧凑等待框保留 IntrinsicWidth 按短标签收缩；带标题/长文/按钮的常规与协议弹窗一律走有界单遍排版，
          // 消除 IntrinsicWidth 对多段 CampusProse/BalancedText 递归测量 4 遍导致的主线程卡顿。
          child: compact
              ? IntrinsicWidth(child: contentColumn)
              : ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 280, maxWidth: 400),
                  child: contentColumn,
                ),
        ),
      ),
    );
  }
}

// 轻提示：同一时刻一条、新的顶掉旧的，插进根 Overlay 浮在最上层；内容是 overlay 玻璃胶囊（实色档面板为 surface），
// 不用库的 GlassToast，因为它的操作按钮触区只有 32，低于 48 的下限。进场 250ms 从下方上浮并显形、退场 200ms 沉下隐去
// （显隐交给 CampusOverlayReveal，同菜单；不裁剪，以前的高度展开用矩形裁剪，把 32 模糊的投影切成了一个方框），
// 减少动画时直接出现、直接拿掉；不带操作 4 秒、带操作 6 秒收起，手指按着时暂停、松手重新计时（同 Material 的 Snackbar），
// 读屏开着时带操作的不自动收起（同 SnackBar），读屏的关闭操作可关。上面又推入页面、打开弹层弹窗菜单时收起（提示属于弹出它的那一层）。
// [人工决策-2026-10-15 23:17:30] 弹层、弹窗、菜单里发的提示浮在最上层（用户选定主题层统一修，同 Android 弹层里的 Snackbar、
// iOS 窗口最上层的提示）：SnackBar 只会进底下那页的 Scaffold，被弹层盖住（真机试用时发现内嵌地图与签到弹层的提示都看不到）；
// 也不能给弹层套 Scaffold，它的 Material 会吃掉点按，点遮罩关不掉弹层。
// [人工决策-2026-11-09 19:18:09] 提示条不挡要点的地方（用户选「上浮避让 + 点穿」；11-09 截图里「已开启开发者模式」压着列表末项，安卓底栏也被它挡住）：
// 停在最上层页面里 CampusToastAnchor 包着的底栏、底部按钮上方（同 Android Material 的 Snackbar.setAnchorView）；
// 不带操作的提示不拦点按，手指直接点到下面（同安卓系统 Toast；11-13 改为胶囊本身可点可划，见下条）；带「撤销」「去打开」的照常可点、下滑收起。
// 所以页面上也不再用 SnackBar：它外层整条 Material 连两边透明的留白都吃掉点按，做不了点穿，位置也只认 Scaffold 自己的底部栏位。
// [人工决策-2026-11-13 13:48:52] 提示条可点可划（用户选「可点可划」，取代上条的「不带操作的不拦点按」；用户反馈提示只能干等它自己消失）：
// 胶囊本身接住触摸，点一下收起，下滑或左右滑划走，按着时暂停计时（同 Sonner、iOS 通知横幅）；胶囊四周的透明留白照旧点穿，
// 带操作的点按钮执行操作；停在锚点上方照旧。
void showCampusToast(BuildContext context, String message, {String? action, VoidCallback? onAction}) {
  _dismissToast();
  late final OverlayEntry entry;
  void remove() {
    if (_toast == entry) _dismissToast();
  }
  entry = OverlayEntry(
    builder: (context) => _CampusToast(
      message: message,
      duration: Duration(seconds: action == null ? 4 : 6),
      action: action,
      onAction: () {
        remove();
        onAction!();
      },
      onDone: remove,
    ),
  );
  _toast = entry;
  // 从导航器自己的 context 发时（开发者工具的标记）祖先里没有 Overlay，用这个导航器的。
  (Overlay.maybeOf(context, rootOverlay: true) ?? Navigator.of(context, rootNavigator: true).overlay!).insert(entry);
}

// 提示条的锚点（同 Android Material 的 Snackbar.setAnchorView）：包住页面底部常驻的栏或按钮（底栏、回今天胶囊、页面底部的主按钮），
// 提示条停在它上方、不挡住它。只认最上层路由里、所在分支可见、enabled 的锚点，有几个取最靠上的；弹层开着时底下页面的锚点不算。
// 跟着内容滚动的按钮不包：提示条会停到页面中间、压住它上面的内容（11-28 胖乖订单页的付款按钮，真机截图）。
class CampusToastAnchor extends StatefulWidget {
  const CampusToastAnchor({super.key, this.enabled = true, required this.child});
  final bool enabled;
  final Widget child;

  @override
  State<CampusToastAnchor> createState() => _CampusToastAnchorState();
}

final _toastAnchors = <_CampusToastAnchorState>{};

class _CampusToastAnchorState extends State<CampusToastAnchor> {
  ModalRoute<Object?>? _route;
  var _branchVisible = true;

  // 锚点上沿在屏幕里的纵坐标；不在最上层路由、分支不可见、没启用或还没排版时为空。
  double? get top {
    if (!widget.enabled || !_branchVisible || !(_route?.isCurrent ?? true)) return null;
    final box = context.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box.localToGlobal(Offset.zero).dy : null;
  }

  @override
  void initState() {
    super.initState();
    _toastAnchors.add(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _branchVisible = TickerMode.valuesOf(context).enabled;
  }

  @override
  void dispose() {
    _toastAnchors.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// 提示条底边离所在 Overlay 底边的距离：系统手势区、键盘与锚点里最高的那个。锚点与 Overlay 的位置读的是上一帧排好的，
// 锚点按 Overlay 自己的坐标换算（不拿 MediaQuery 的屏幕尺寸，Overlay 不一定铺在屏幕原点）。
double _toastBottom(BuildContext context) {
  final media = MediaQuery.of(context);
  var bottom = math.max(media.viewInsets.bottom, media.padding.bottom);
  final overlay = Overlay.of(context).context.findRenderObject();
  if (overlay is! RenderBox || !overlay.attached || !overlay.hasSize) return bottom;
  for (final anchor in _toastAnchors) {
    if (anchor.top case final top?) bottom = math.max(bottom, overlay.size.height - overlay.globalToLocal(Offset(0, top)).dy);
  }
  return bottom;
}

Widget _toastCapsule(CampusPalette palette, String message, {required String? action, required VoidCallback onAction}) => CampusOverlayGlass(
  radius: 18,
  floating: true,
  child: Padding(
    padding: EdgeInsets.fromLTRB(16, action == null ? 14 : 0, action == null ? 16 : 4, action == null ? 14 : 0),
    child: Row(children: [
      Expanded(child: campusDottedText(message, style: TextStyle(color: palette.onSurface, fontSize: 14), plain: (line) => Text(line, style: TextStyle(color: palette.onSurface, fontSize: 14)))),
      if (action != null) TextButton(onPressed: onAction, child: Text(action)),
    ]),
  ),
);

// 进场从下方上浮的距离。
const _toastRise = 16.0;

OverlayEntry? _toast;
_CampusToastState? _toastState;

// 收起正在显示的提示条（同 Android 的 Snackbar.dismiss()）：用户接着做了一步正常操作、提示已经过时时调（如过河问题犯规后又成功开了船），
// 走同自然收起一样的退场，减少动画时直接拿掉；没有提示条时什么也不做。
void hideCampusToast() {
  final state = _toastState;
  if (state == null || !state.mounted) return _dismissToast();
  state._hide();
}

void _dismissToast() {
  final entry = _toast;
  _toast = null;
  if (entry == null || !entry.mounted) return;
  entry
    ..remove()
    ..dispose();
}

class _CampusToast extends StatefulWidget {
  const _CampusToast({required this.message, required this.duration, required this.action, required this.onAction, required this.onDone});
  final String message;
  final Duration duration;
  final String? action;
  final VoidCallback onAction;
  final VoidCallback onDone;

  @override
  State<_CampusToast> createState() => _CampusToastState();
}

class _CampusToastState extends State<_CampusToast> with TickerProviderStateMixin {
  // 显形进度：进场上浮显形，退场原路沉下隐去（反向 200ms），受首帧保护不硬跳。
  late final _reveal = AnimationController(vsync: CampusFirstFrameVsync(this), duration: const Duration(milliseconds: 250), reverseDuration: const Duration(milliseconds: 200));
  // 松手后划出去或弹回原位。
  late final _settle = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  Animation<Offset>? _settleOffset;
  // 手指拖动的位移，方向在第一次移动时锁定成横划或竖划；往上拖带阻尼。
  var _drag = Offset.zero;
  Axis? _axis;
  var _started = false;
  var _leaving = false;
  Timer? _hold;
  var _depth = campusOverlayDepth.value;

  @override
  void initState() {
    super.initState();
    _toastState = this;
    _settle.addListener(() => setState(() => _drag = _settleOffset!.value));
    campusOverlayDepth.addListener(_covered);
  }

  // 上面又盖了弹窗、弹层或菜单（层数变多）就收起：提示属于弹出它的那一层（同 Android 弹窗盖住 Snackbar），
  // 不留在新弹层上挡住它底部的按钮。在弹层里弹出的提示，弹层关上时照旧留着。
  void _covered() {
    final depth = campusOverlayDepth.value;
    if (depth > _depth) _hide();
    _depth = depth;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _reveal.value = 1;
    } else {
      _reveal.forward();
    }
    _holdOn();
  }

  // 开始倒计时到点收起；读屏开着时带操作的不自动收起。手指松开时也从头计（同 Material 的 Snackbar）。
  void _holdOn() {
    _hold?.cancel();
    if (_leaving) return;
    if (widget.action != null && MediaQuery.accessibleNavigationOf(context)) return;
    _hold = Timer(widget.duration, _hide);
  }

  // 收起：到时、点一下与 hideCampusToast 共用。
  void _hide() => _leave(Offset.zero);

  // 退场：朝 away 移开（划走时是划出去的方向）的同时隐去，走完拿掉；减少动画时直接拿掉。
  void _leave(Offset away) {
    if (_leaving) return;
    _leaving = true;
    _hold?.cancel();
    if (MediaQuery.disableAnimationsOf(context)) return widget.onDone();
    if (away != Offset.zero) _slide(away);
    _reveal.reverse().then((_) {
      if (mounted) widget.onDone();
    });
  }

  void _slide(Offset to) {
    _settleOffset = Tween(begin: _drag, end: to).animate(CurvedAnimation(parent: _settle, curve: Curves.easeOutCubic));
    _settle.forward(from: 0);
  }

  void _dragUpdate(DragUpdateDetails details) {
    if (_leaving) return;
    _settle.stop();
    final next = _drag + details.delta;
    _axis ??= next.dx.abs() > next.dy.abs() ? Axis.horizontal : Axis.vertical;
    setState(() => _drag = _axis == Axis.horizontal ? Offset(next.dx, 0) : Offset(0, next.dy));
  }

  // 横划过三分之一宽或甩得够快就划出屏幕，下拉过 24 或往下甩就沉下去，不然弹回原位。
  void _dragEnd(DragEndDetails details) {
    if (_leaving) return;
    final velocity = details.velocity.pixelsPerSecond;
    final width = context.size!.width;
    final flung = velocity.dx.abs() > 700 && velocity.dx.sign == _drag.dx.sign;
    if (_axis == Axis.horizontal && (_drag.dx.abs() > width / 3 || flung)) return _leave(Offset(_drag.dx.sign * width, 0));
    if (_axis == Axis.vertical && (_drag.dy > 24 || velocity.dy > 700)) return _leave(Offset(0, _drag.dy + 48));
    if (MediaQuery.disableAnimationsOf(context)) return setState(() => _drag = Offset.zero);
    _slide(Offset.zero);
  }

  @override
  void dispose() {
    if (_toastState == this) _toastState = null;
    campusOverlayDepth.removeListener(_covered);
    _hold?.cancel();
    _reveal.dispose();
    _settle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final capsule = _toastCapsule(CampusPalette.of(context), widget.message, action: widget.action, onAction: widget.onAction);
    return Positioned(
      left: 0,
      right: 0,
      bottom: _toastBottom(context),
      child: Semantics(
        container: true,
        liveRegion: true,
        onDismiss: widget.onDone,
        child: AnimatedBuilder(
          animation: _reveal,
          builder: (context, child) => Transform.translate(
            offset: Offset(_drag.dx, (_drag.dy < 0 ? _drag.dy / 4 : _drag.dy) + _toastRise * (1 - Curves.easeOutCubic.transform(_reveal.value))),
            child: child,
          ),
          // 只有胶囊接住触摸，四周的留白照旧点穿；读屏用关闭操作收起，不把拖动报成可滚动。
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Listener(
              onPointerDown: (_) => _hold?.cancel(),
              onPointerUp: (_) => _holdOn(),
              onPointerCancel: (_) => _holdOn(),
              // 位移从按下处算起（不扣掉越过拖动阈值的那段）：快甩只有一两个移动事件时，扣掉就没有位移可判、划不走。
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                dragStartBehavior: DragStartBehavior.down,
                onTap: _hide,
                onPanStart: (_) => _axis = null,
                onPanUpdate: _dragUpdate,
                onPanEnd: _dragEnd,
                child: CampusOverlayReveal(animation: _reveal, child: capsule),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// 底部弹层：沿用系统弹层的拖动关闭、返回键与读屏，背景透明，内容放进 CampusSheetPanel。
class CampusSheetRoute<T> extends ModalBottomSheetRoute<T> with CampusOverlayDepthRoute<T> {
  CampusSheetRoute({
    required super.builder,
    required super.capturedThemes,
    required super.barrierLabel,
    required super.barrierOnTapHint,
    required super.sheetAnimationStyle,
    super.modalBarrierColor,
  }) : super(isScrollControlled: true, useSafeArea: true, backgroundColor: Colors.transparent, elevation: 0);

  @override
  AnimationController createAnimationController() => BottomSheet.createAnimationController(
    CampusFirstFrameVsync(navigator!),
    sheetAnimationStyle: sheetAnimationStyle,
  );
}

// 同弹窗与菜单挂根导航器：遮罩盖住底栏，弹层开着时切不了分支，返回键先关弹层
// （挂在分支导航器上时遮罩盖不到底栏，开着弹层切走再切回，返回键会直接退出应用）。
Future<T?> showCampusSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? modalBarrierColor,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final localizations = MaterialLocalizations.of(context);
  return navigator.push(CampusSheetRoute<T>(
    builder: builder,
    modalBarrierColor: modalBarrierColor,
    capturedThemes: InheritedTheme.capture(from: context, to: navigator.context),
    barrierLabel: localizations.scrimLabel,
    barrierOnTapHint: localizations.scrimOnTapHint(localizations.bottomSheetLabel),
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : campusOverlay,
  ));
}

// [人工决策-2026-12-06 13:09:54] 底部滑动卡片框高度与半模态交互重设（参考华为鸿蒙 bindSheet SheetSize.MEDIUM/LARGE 与苹果 UISheetPresentationController）：
// 四周留 8 悬浮、圆角 24 的鸿蒙光感玻璃，顶部增设胶囊拖拽指示条（dragBar）；
// 内容较少时按自身高度紧致收缩，内容增多（如多账号管理、长成绩详情）时默认封顶在舒适半高档（约 62% 屏高，窄矮横屏保底 420dp），
// 保留上方约四成母页面视野与单手拇指触达；上拉或轻点顶部指示条可丝滑展开至 88% 大档，键盘弹出时自动解除半高封顶并整块浮到键盘上方。
class CampusSheetPanel extends StatefulWidget {
  const CampusSheetPanel({
    super.key,
    required this.child,
    this.initialMaxFraction = .62,
    this.expandedMaxFraction = .88,
    this.showDragHandle = true,
  });
  final Widget child;
  final double initialMaxFraction;
  final double expandedMaxFraction;
  final bool showDragHandle;

  @override
  State<CampusSheetPanel> createState() => _CampusSheetPanelState();
}

class _CampusSheetPanelState extends State<CampusSheetPanel>
    with SingleTickerProviderStateMixin {
  late final _detent = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );

  @override
  void dispose() {
    _detent.dispose();
    super.dispose();
  }

  void _animateDetent(double target) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _detent.value = target;
    } else {
      _detent.animateTo(target, curve: campusSpringCurve);
    }
  }

  void _toggleDetent() => _animateDetent(_detent.value >= .5 ? 0 : 1);

  void _dragUpdate(DragUpdateDetails details, double span) {
    if (span <= 1) return;
    _detent.value = (_detent.value - (details.primaryDelta ?? 0) / span).clamp(0.0, 1.0);
  }

  void _dragEnd(DragEndDetails details) {
    final vy = details.velocity.pixelsPerSecond.dy;
    if (vy > 900 && _detent.value <= .05) {
      unawaited(Navigator.maybePop(context));
      return;
    }
    if (vy < -320) {
      _animateDetent(1);
    } else if (vy > 320) {
      _animateDetent(0);
    } else {
      _animateDetent(_detent.value >= .5 ? 1 : 0);
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final media = MediaQuery.of(context);
      final keyboardOpen = media.viewInsets.bottom > 0;
      final bottomInset = keyboardOpen ? media.viewInsets.bottom : media.padding.bottom;
      final viewportHeight = constraints.hasBoundedHeight && constraints.maxHeight.isFinite
          ? constraints.maxHeight
          : media.size.height;
      final available = math.max(180.0, viewportHeight - bottomInset - 16);
      final mediumCap = math.min(available, math.max(viewportHeight * widget.initialMaxFraction, 420.0));
      final largeCap = math.min(available, math.max(mediumCap, viewportHeight * widget.expandedMaxFraction));
      final span = math.max(0.0, largeCap - mediumCap);
      final handleColor = CampusPalette.of(context).onSurfaceVariant.withValues(alpha: .28);
      return Padding(
        padding: EdgeInsets.fromLTRB(8, 0, 8, 8 + bottomInset),
        child: AnimatedBuilder(
          animation: _detent,
          child: widget.showDragHandle
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      excludeFromSemantics: true,
                      onTap: span > 8 ? _toggleDetent : null,
                      onVerticalDragUpdate: span > 8 ? (details) => _dragUpdate(details, span) : null,
                      onVerticalDragEnd: span > 8 ? _dragEnd : null,
                      child: CustomPaint(
                        size: const Size(double.infinity, 14),
                        painter: _SheetGrabberPainter(handleColor),
                      ),
                    ),
                    Flexible(child: widget.child),
                  ],
                )
              : widget.child,
          builder: (context, content) {
            final cap = keyboardOpen
                ? available
                : ui.lerpDouble(mediumCap, largeCap, _detent.value)!;
            return ConstrainedBox(
              constraints: BoxConstraints(maxHeight: cap),
              child: CampusOverlayGlass(radius: 24, child: content!),
            );
          },
        ),
      );
    },
  );
}

class _SheetGrabberPainter extends CustomPainter {
  const _SheetGrabberPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final left = (size.width - 36) / 2;
    final rect = RRect.fromRectAndRadius(Rect.fromLTWH(left, 6, 36, 4), const Radius.circular(2));
    canvas.drawRRect(rect, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_SheetGrabberPainter oldDelegate) => oldDelegate.color != color;
}

// 只读提示：长文本可滚动，唯一按钮“知道了”。仅 iOS 走系统弹窗（[人工决策] 见 native_glass.dart）。
Future<void> showCampusNotice(BuildContext context, String message, {String? title}) async {
  if (campusNativeAlert) {
    await showNativeAlert(title: title, message: message, actions: const [NativeAlertAction('知道了', preferred: true)]);
    return;
  }
  await showCampusDialog<void>(
    context: context,
    builder: (context) => CampusGlassDialog(
      title: title == null ? null : Text(title),
      content: SingleChildScrollView(child: campusDottedText(message, plain: BalancedText.new)),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('知道了'))],
    ),
  );
}

// 二次确认：仅点确认按钮返回true，取消、点遮罩或系统返回都视为不确认。
// destructive 为真时主按钮是警示红（删除、清空、退出、覆盖、放弃修改等不可撤销的操作）。
// 仅 iOS 走系统弹窗：取消在系统给的位置，确认按钮是主操作（警示时为系统警示红）；系统弹窗点空白关不掉。
Future<bool> showCampusConfirm(BuildContext context, {required String title, required String message, required String action, String cancel = '取消', bool barrierDismissible = true, bool destructive = false}) async => campusNativeAlert
    ? await showNativeAlert(title: title, message: message, actions: [NativeAlertAction(cancel, cancel: true), NativeAlertAction(action, destructive: destructive, preferred: !destructive)]) == 1
    : await showCampusDialog<bool>(
  context: context,
  barrierDismissible: barrierDismissible,
  builder: (context) => CampusGlassDialog(
    title: Text(title),
    content: SingleChildScrollView(child: campusDottedText(message, plain: BalancedText.new)),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context, false), child: Text(cancel)),
      FilledButton(style: destructive ? campusDestructive : null, onPressed: () => Navigator.pop(context, true), child: Text(action)),
    ],
  ),
) == true;
