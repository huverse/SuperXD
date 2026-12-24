import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'package:superxd/theme/native_glass.dart';

// [人工决策-2026-10-02 16:43:38] 只有玻璃控件用物理弹簧：按下近临界阻尼快速到位不回弹，松手低阻尼过冲一次再回位；页面转场、列表、切日、课表形变仍不回弹；减少动画时不用弹簧，直接到位。
SpringDescription? campusGlassSpring(BuildContext context, {required bool release}) =>
    MediaQuery.disableAnimationsOf(context) ? null : release ? _glassRelease : _glassPress;
// 指示器跨格移动用的弹簧：过冲约5%，比按压回位更收敛，避免长距离移动时晃动。
SpringDescription? campusGlassTravelSpring(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ? null : _glassTravel;
final _glassPress = SpringDescription.withDampingRatio(mass: 1, stiffness: 900, ratio: .9);
final _glassRelease = SpringDescription.withDampingRatio(mass: 1, stiffness: 340, ratio: .45);
final _glassTravel = SpringDescription.withDampingRatio(mass: 1, stiffness: 500, ratio: .7);

// [人工决策-2026-10-04 16:08:17] 页面推入、返回与底栏切换用临界阻尼弹簧曲线（先快后慢、不回弹），时长仍为 360/320/300ms；用户实测确认。
// 页面与底栏分支转场的曲线：临界阻尼弹簧（同鸿蒙 Navigation 默认转场 interpolatingSpring(0, 1, 342, 37)、
// iOS 推入），起步不突兀但立即跟上（约 1/7 处速度最大）、之后长尾减速，不回弹；按固定时长归一化，时长仍以
// campus_transitions.dart 为准。取代 easeInOutCubic：它前 15% 时长只走 1.4%，点按后页面像慢半拍才动。
// 返回、反向时用 flipped，同样先快后慢。
class CampusSpringCurve extends Curve {
  const CampusSpringCurve();
  // ωT：时长内走完约 99.3%，末端速度只剩约 4%，与归一化后的到位衔接无感。
  static const _stiffness = 7.0;
  static final _end = 1 - (1 + _stiffness) * math.exp(-_stiffness);

  @override
  double transformInternal(double t) => (1 - (1 + _stiffness * t) * math.exp(-_stiffness * t)) / _end;
}

const campusSpringCurve = CampusSpringCurve();

// 转场计时从新内容的首帧画完后开始（同 Android 活动转场、iOS 推入：等目标页首帧就绪才开始动）。
// 动画时钟在首帧的节拍上就开始走；首帧若因首次加载字体、编译着色器或慢机型而耗时，下一帧时整段转场
// 已经走完，看起来就是没有过渡的硬切。这里用真实时钟量出首帧到次帧的间隔，超出一帧的部分从计时里扣掉，
// 转场从次帧起完整播放；首帧正常时不扣。测试的假时钟里两帧之间几乎不耗真实时间，同样不扣。
class CampusFirstFrameVsync implements TickerProvider {
  const CampusFirstFrameVsync(
    this.parent, {
    this.holdWhile,
    this.guardOnstageFrames = 0,
    this.monotonicMicros,
  });
  final TickerProvider parent;
  // 返回 true 时锁定有效计时在 0（如 ModalRoute 第 0 帧 offstage 隐形预布局阶段，不消耗动画起步弧度）。
  final bool Function()? holdWhile;
  // 首次显形（offstage 结束）后的前 N 帧：遇真实卡顿（含 UI 构建与 GPU 光栅 2 帧管线回压）时，
  // 将单拍最大推进封顶为 1 帧周期，彻底消除前 40%~55% 弹簧位移在首屏光栅完成前被吃掉的过渡损失。
  final int guardOnstageFrames;
  // 可选单调时钟（微秒）：默认读取系统 Stopwatch，供单测确定性注入真实耗时差、避免依赖宿主负载。
  final int Function()? monotonicMicros;

  @override
  Ticker createTicker(TickerCallback onTick) => parent.createTicker(
    _FirstFrameClock(
      onTick,
      holdWhile: holdWhile,
      guardOnstageFrames: guardOnstageFrames,
      monotonicMicros: monotonicMicros,
    ).tick,
  );
}

class _FirstFrameClock {
  _FirstFrameClock(
    this.onTick, {
    this.holdWhile,
    this.guardOnstageFrames = 0,
    this.monotonicMicros,
  }) : _betweenTicks = monotonicMicros == null ? Stopwatch() : null;
  final TickerCallback onTick;
  final bool Function()? holdWhile;
  final int guardOnstageFrames;
  final int Function()? monotonicMicros;
  final Stopwatch? _betweenTicks;
  int? _markMicros;
  bool _measuring = false;
  Duration _lastElapsed = Duration.zero;
  Duration _skipped = Duration.zero;
  Duration? _lastFrameTs;
  Duration? _lastStartTime;
  bool _firstStep = false;
  bool _wasHeld = false;
  int _onstageFrames = 0;
  static const _fallbackFrame = Duration(milliseconds: 12);
  static const _fallbackFirstSlow = Duration(milliseconds: 28);
  static const _fallbackSlow = Duration(milliseconds: 34);
  static const _fallbackOnstageGuardSlow = Duration(milliseconds: 19);
  static const _guardWindow = Duration(milliseconds: 64);

  Duration _readGap() {
    if (monotonicMicros case final read?) {
      final start = _markMicros;
      if (!_measuring || start == null) return Duration.zero;
      final delta = read() - start;
      return delta > 0 ? Duration(microseconds: delta) : Duration.zero;
    }
    return _betweenTicks!.elapsed;
  }

  void _startMark() {
    _measuring = true;
    if (monotonicMicros case final read?) {
      _markMicros = read();
    } else {
      _betweenTicks!..reset()..start();
    }
  }

  void _stopMark() {
    _measuring = false;
    _markMicros = null;
    _betweenTicks?.stop();
  }

  // 按当前屏幕真实刷新率（90Hz 约 11.1ms、120Hz 约 8.3ms）计算单帧周期与真卡顿阈值：
  // 常规调用（guardOnstageFrames == 0）只拦截前 64ms 内重度卡顿（60Hz 容器 ≥28ms、高刷屏 ≥1.95 帧周期）；
  // 页面路由（guardOnstageFrames > 0）在显形首 4 帧内，只要 wallGap 超单帧保护阈值（60Hz 上报容器 >19ms，不误伤 60Hz 16.7ms / 90Hz 11.1ms 正常帧，
  // 但能拦截卓易通 90Hz 任意 22.2ms+ 掉帧与 GPU 管线回压），即封顶推进 1 帧周期，假时钟测试 wallGap≈0ms 不受影响。
  static (Duration frame, Duration firstSlow, Duration slow, Duration onstageSlow) _budgets() {
    final rate = WidgetsBinding.instance.platformDispatcher.views.firstOrNull?.display.refreshRate ?? 0;
    if (rate > 65) {
      final clamped = rate.clamp(65.0, 144.0);
      final frameUs = (1000000 / clamped).round();
      final frame = Duration(microseconds: frameUs);
      return (
        frame,
        Duration(microseconds: (frameUs * 1.95).round()),
        Duration(microseconds: (frameUs * 2.35).round()),
        Duration(microseconds: (frameUs * 1.65).round()),
      );
    }
    return (_fallbackFrame, _fallbackFirstSlow, _fallbackSlow, _fallbackOnstageGuardSlow);
  }

  void _emit(Duration elapsed) {
    final adjusted = elapsed > _skipped ? elapsed - _skipped : Duration.zero;
    onTick(adjusted);
  }

  void tick(Duration elapsed) {
    // 识别新一轮动画启动（含在 persistentCallbacks/build 期调 Ticker.start 导致首拍 elapsed > 0 的场景，
    // 此时 Ticker._startTime 已立即锁定为当帧时间戳，绝不可沿用上一轮残留的 _skipped 造成负 elapsed 断言崩溃）。
    final frameTs = SchedulerBinding.instance.currentFrameTimeStamp;
    final startTime = frameTs - elapsed;
    final frameAdvanced = _lastFrameTs != null && frameTs != _lastFrameTs;
    final isNewRun = elapsed == Duration.zero ||
        _lastStartTime == null ||
        elapsed < _lastElapsed ||
        (frameAdvanced && startTime != _lastStartTime);
    _lastFrameTs = frameTs;
    if (isNewRun) {
      _lastStartTime = startTime;
      _skipped = Duration.zero;
      _lastElapsed = Duration.zero;
      _firstStep = true;
      _onstageFrames = 0;
      _wasHeld = holdWhile?.call() ?? false;
      _startMark();
      if (elapsed == Duration.zero || _wasHeld) {
        _skipped = elapsed;
        _lastElapsed = elapsed;
        onTick(Duration.zero);
        return;
      }
      _lastElapsed = elapsed;
      onTick(elapsed);
      return;
    }
    final held = holdWhile?.call() ?? false;
    if (held) {
      _wasHeld = true;
      _skipped = elapsed;
      _lastElapsed = elapsed;
      _firstStep = true;
      _onstageFrames = 0;
      _startMark();
      onTick(Duration.zero);
      return;
    }
    final wallGap = _readGap();
    final tickGap = elapsed - _lastElapsed;
    final (frame, firstSlow, slow, onstageSlow) = _budgets();
    if (_wasHeld) {
      // 从 offstage 隐形布局帧进入首个真正可见帧：即使隐形帧耗了 20~50ms，也只从 1 帧微露（约 2% 屏宽）起步，
      // 既避开视口剔除让 GPU 立刻光栅化新页 RepaintBoundary，又保留 100% 起步过渡弧度。
      _wasHeld = false;
      if (wallGap > frame && tickGap > frame) {
        final stall = wallGap - frame;
        final maxDeduct = tickGap - frame;
        final deduct = stall < maxDeduct ? stall : maxDeduct;
        if (deduct > Duration.zero) _skipped += deduct;
      }
      _onstageFrames = 1;
      _firstStep = true;
      _startMark();
      _lastElapsed = elapsed;
      _emit(elapsed);
      return;
    }
    if (guardOnstageFrames > 0 && _onstageFrames < guardOnstageFrames) {
      _onstageFrames++;
      if (_measuring && wallGap > onstageSlow && tickGap > frame) {
        final stall = wallGap - frame;
        final maxDeduct = tickGap - frame;
        final deduct = stall < maxDeduct ? stall : maxDeduct;
        if (deduct > Duration.zero) _skipped += deduct;
      }
      if (_onstageFrames >= guardOnstageFrames && elapsed - _skipped >= _guardWindow) {
        _stopMark();
      } else {
        _startMark();
      }
      _lastElapsed = elapsed;
      _emit(elapsed);
      return;
    }
    final adjustedBefore = _lastElapsed - _skipped;
    if (_measuring) {
      final threshold = _firstStep ? firstSlow : slow;
      _firstStep = false;
      if (adjustedBefore < _guardWindow && wallGap > threshold && tickGap > frame) {
        final stall = wallGap - frame;
        final maxDeduct = tickGap - frame;
        final deduct = stall < maxDeduct ? stall : maxDeduct;
        if (deduct > Duration.zero) _skipped += deduct;
      }
      if (elapsed - _skipped >= _guardWindow) {
        _stopMark();
      } else {
        _startMark();
      }
    }
    _lastElapsed = elapsed;
    _emit(elapsed);
  }
}

// 页面推入返回、底栏切页、侧栏拖拉滑行等正在进行的活跃交互计数（[人工决策-2026-12-05 14:02:06]）：
// 期间暂停云雾贴图合成，并让预热与非紧急后台钩子让路，停稳后立即释放。
final campusInteractionActive = _InteractionDepth();

// 仅要求暂停背景云雾（如侧栏完全拉开静止浏览期间），不表示前景动画正忙，不阻滞预热队列与后台调度。
final campusDecorPaused = _InteractionDepth();

// 向下透传祖先水平平移动画源（页面推入/返回、底栏切栏、侧栏推开）：供 CampusScrollFade 的窄带云雾面纱在横移期间实时对齐屏幕坐标，
// 仅重绘边缘 24dp 窄带，不触发页面组件树重建或子内容 RepaintBoundary 重绘。
class CampusSlideMotion extends InheritedWidget {
  const CampusSlideMotion({super.key, required this.listenable, required super.child});
  final Listenable listenable;

  static Listenable? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CampusSlideMotion>()?.listenable;

  @override
  bool updateShouldNotify(CampusSlideMotion oldWidget) => listenable != oldWidget.listenable;
}

/// 将本层横移源（如横向 PageView）与祖先 CampusSlideMotion 合并后向下透传，
/// 让 CampusScrollFade 的云雾窄带在翻页中途同步重算屏幕坐标，不留在首次露出的宽度。
class CampusSlideScope extends StatefulWidget {
  const CampusSlideScope({super.key, required this.listenable, required this.child});
  final Listenable listenable;
  final Widget child;

  @override
  State<CampusSlideScope> createState() => _CampusSlideScopeState();
}

class _CampusSlideScopeState extends State<CampusSlideScope> {
  Listenable? _parent;
  late Listenable _merged = widget.listenable;

  void _sync() {
    _merged = _parent == null ? widget.listenable : Listenable.merge([widget.listenable, _parent!]);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final parent = CampusSlideMotion.maybeOf(context);
    if (!identical(parent, _parent)) {
      _parent = parent;
      _sync();
    }
  }

  @override
  void didUpdateWidget(CampusSlideScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.listenable, widget.listenable)) _sync();
  }

  @override
  Widget build(BuildContext context) => CampusSlideMotion(listenable: _merged, child: widget.child);
}

class _InteractionDepth extends ValueNotifier<bool> {
  _InteractionDepth() : super(false);
  int _count = 0;

  VoidCallback acquire() {
    _count++;
    if (_count == 1) value = true;
    var released = false;
    return () {
      if (released) return;
      released = true;
      _count--;
      if (_count <= 0) {
        _count = 0;
        value = false;
      }
    };
  }
}

// 仅视觉生命周期；后台暂停不代表取消业务请求。低电量模式（iOS）与省电模式（安卓）下装饰动效也停（同苹果建议低电量时减少动画）。
class CampusMotion extends StatefulWidget {
  const CampusMotion({super.key, required this.child});
  final Widget child;
  static bool allowed(BuildContext context) {
    final scope = _MotionScope.maybeOf(context);
    return !MediaQuery.disableAnimationsOf(context) &&
        !WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion &&
        TickerMode.valuesOf(context).enabled &&
        (scope?.foreground ?? true) &&
        !(scope?.lowPower ?? false) &&
        (ModalRoute.isCurrentOf(context) ?? true);
  }
  @override
  State<CampusMotion> createState() => _CampusMotionState();
}

class _CampusMotionState extends State<CampusMotion>
    with WidgetsBindingObserver {
  bool _reduceMotion = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion;
  @override
  void didChangeAccessibilityFeatures() {
    setState(() => _reduceMotion = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion);
  }
  bool _foreground =
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool _lowPower = nativeLowPower.value;
  void _power() => setState(() => _lowPower = nativeLowPower.value);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    nativeLowPower.addListener(_power);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground != _foreground) setState(() => _foreground = foreground);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    nativeLowPower.removeListener(_power);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _MotionScope(foreground: _foreground, lowPower: _lowPower, child: MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: MediaQuery.disableAnimationsOf(context) || _reduceMotion), child: widget.child));
}

class _MotionScope extends InheritedWidget {
  const _MotionScope({required this.foreground, required this.lowPower, required super.child});
  final bool foreground;
  final bool lowPower;
  static _MotionScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_MotionScope>();
  @override
  bool updateShouldNotify(_MotionScope oldWidget) =>
      foreground != oldWidget.foreground || lowPower != oldWidget.lowPower;
}

// [人工决策-2026-11-09 19:18:09] 慢装饰动效共用一个节拍（用户选「跟云雾同拍」）：背景云雾与上课中此刻点的漾开都每 50ms 走一步（每秒约 20 次），
// 同一拍里一起更新、合成同一帧，不各按屏幕刷新率出帧。起因是 11-09 华为 90Hz 手机的日志：上课时漾开按满刷新率画，今天页一直每秒约 50 帧、七成超出预算。
// 有人听时才计时，最后一个走了就停；暂停与否由各自按 CampusMotion 决定。
// [人工决策-2026-11-17 21:24:25] 补充上一条（用户选定）：云雾没人操作 8 秒就停在原处、不再听这个节拍（见 campus_background.dart 的 _ticking），
// 上课中此刻点的漾开照旧听，节拍只要还有人听就照常走，漾开不因云雾停下而停。
final campusDecorTick = _DecorTick();
const campusDecorStep = Duration(milliseconds: 50);

class _DecorTick extends ChangeNotifier {
  Timer? _timer;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _timer ??= Timer.periodic(campusDecorStep, (_) => notifyListeners());
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (hasListeners) return;
    _timer?.cancel();
    _timer = null;
  }
}

// HarmonyOS LTPO 高刷动态投票桥：CPF Flutter SDK 的 recordTranslateVelocity 仅覆盖 PageRoute 与 Scroll，
// 组件级水平滑动（如底栏 AnimatedBranches 切栏与侧栏 CampusSideDrawer 展开/收起）未向原生 flutter/nativevsync
// 上报平移速度，导致 LTPO 屏停在 60Hz（16.7ms）。这里通过标准 MethodChannel('flutter/nativevsync') 在动画进行期间
// 按帧合并上报真实逻辑像素速度（vp/s），动画结束即停止上报，不锁死高刷，且不依赖任何 OHOS 分支专用 Dart API。
const _ohosNativeVsyncChannel = MethodChannel('flutter/nativevsync');
const _ohosLtpoOn = 1;

enum _OhosLtpoState { unknown, checking, enabled, disabled }

_OhosLtpoState _ohosLtpoState = _OhosLtpoState.unknown;
double _ohosPendingVelocity = 0;
bool _ohosFlushScheduled = false;

@visibleForTesting
void resetOhosTranslateVelocityStateForTest() {
  _ohosLtpoState = _OhosLtpoState.unknown;
  _ohosPendingVelocity = 0;
  _ohosFlushScheduled = false;
}

void _flushOhosTranslateVelocity() {
  _ohosFlushScheduled = false;
  final velocity = _ohosPendingVelocity;
  _ohosPendingVelocity = 0;
  if (velocity <= 0 || _ohosLtpoState != _OhosLtpoState.enabled) return;
  unawaited(
    _ohosNativeVsyncChannel
        .invokeMethod<void>('sendVelocity', <String, Object>{
          'type': 'translate',
          'velocity': velocity,
        })
        .catchError((Object _) {}),
  );
}

void _scheduleOhosVelocityFlush() {
  if (_ohosFlushScheduled) return;
  if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
    _flushOhosTranslateVelocity();
    return;
  }
  _ohosFlushScheduled = true;
  SchedulerBinding.instance.addPostFrameCallback((_) => _flushOhosTranslateVelocity());
}

void reportOhosTranslateVelocity(double logicalPxPerSec) {
  if (!campusOhos || !logicalPxPerSec.isFinite || logicalPxPerSec <= 0) return;
  if (_ohosLtpoState == _OhosLtpoState.disabled) return;
  if (logicalPxPerSec > _ohosPendingVelocity) {
    _ohosPendingVelocity = logicalPxPerSec;
  }
  if (_ohosLtpoState == _OhosLtpoState.enabled) {
    _scheduleOhosVelocityFlush();
    return;
  }
  if (_ohosLtpoState == _OhosLtpoState.checking) return;
  _ohosLtpoState = _OhosLtpoState.checking;
  unawaited(
    _ohosNativeVsyncChannel.invokeMethod<num>('checkLTPOSwitchStatus').then(
      (status) {
        if (status?.toInt() == _ohosLtpoOn) {
          _ohosLtpoState = _OhosLtpoState.enabled;
          if (_ohosPendingVelocity > 0) _scheduleOhosVelocityFlush();
        } else {
          _ohosLtpoState = _OhosLtpoState.disabled;
          _ohosPendingVelocity = 0;
        }
      },
      onError: (Object _) {
        _ohosLtpoState = _OhosLtpoState.disabled;
        _ohosPendingVelocity = 0;
      },
    ),
  );
}

double _ohosViewportLogicalWidth() {
  final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
  if (view == null || view.devicePixelRatio <= 0) return 390.0;
  final width = view.physicalSize.width / view.devicePixelRatio;
  return width > 0 ? width : 390.0;
}

class OhosTranslateVelocityTracker {
  double? _lastProgress;
  Duration? _lastStamp;

  void reset() {
    _lastProgress = null;
    _lastStamp = null;
  }

  /// 在动画起跑首拍先给一次基于位移和时长的初速投票，让首帧之后的次拍即可切入 120Hz。
  void start({
    double initialProgress = 0,
    double? spanLogicalPx,
    Duration duration = const Duration(milliseconds: 300),
  }) {
    if (!campusOhos) return;
    _lastProgress = initialProgress;
    _lastStamp = SchedulerBinding.instance.currentFrameTimeStamp;
    final span = spanLogicalPx ?? _ohosViewportLogicalWidth();
    final seconds = duration.inMicroseconds / 1000000.0;
    if (span > 0 && seconds > 0) {
      reportOhosTranslateVelocity(span / seconds);
    }
  }

  /// 在动画每一帧上报真实瞬时平移速度（vp/s）。
  void sample(double progress, {double? spanLogicalPx}) {
    if (!campusOhos) return;
    final now = SchedulerBinding.instance.currentFrameTimeStamp;
    final prevProgress = _lastProgress;
    final prevStamp = _lastStamp;
    _lastProgress = progress;
    _lastStamp = now;
    if (prevProgress == null || prevStamp == null) return;
    final dtMicros = (now - prevStamp).inMicroseconds;
    if (dtMicros <= 0) return;
    final span = spanLogicalPx ?? _ohosViewportLogicalWidth();
    final deltaPx = (progress - prevProgress).abs() * span;
    if (deltaPx <= 0) return;
    reportOhosTranslateVelocity(deltaPx * 1000000.0 / dtMicros);
  }
}

// 零开销叶子监听节点：仅负责读取 ModalRoute.of(context)?.secondaryAnimation 并在变化时回调给父状态，
// 避免父级页面状态直接订阅 ModalRoute.of 而在子路由推入/返回第 0 帧整页重建与重跑 LayoutBuilder。
class CampusRouteCoverObserver extends StatefulWidget {
  const CampusRouteCoverObserver({super.key, required this.onSecondaryChanged});
  final ValueChanged<Animation<double>?> onSecondaryChanged;

  @override
  State<CampusRouteCoverObserver> createState() => _CampusRouteCoverObserverState();
}

class _CampusRouteCoverObserverState extends State<CampusRouteCoverObserver> {
  Animation<double>? _last;
  bool _reported = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = ModalRoute.of(context)?.secondaryAnimation;
    if (_reported && identical(next, _last)) return;
    _reported = true;
    _last = next;
    widget.onSecondaryChanged(next);
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
