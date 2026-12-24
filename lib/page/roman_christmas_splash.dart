import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/limited_splash.dart';
import 'package:superxd/page/splash_signature.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_tokens.dart';

// 「初光」限时开屏：罗曼空间望远镜首光影像 × 平安夜，整段由 GPU 实时绘制，不含视频。
// 一条时间轴（_clock 走秒，归一成 0–1）驱动全部画面，曲线都写在 RomanSplashScore：
// 1) 校准：底色从启动窗的 #141A22 沉进黑曜石，香槟金发丝线画出 WFI 的 18 片探测器、刻度环和旋开的光圈；
// 2) 显影：底片按曝光从亮核到暗尘逐渐显出来，衍射芒伸开，上方升起冬星，微雪落下；
// 3) 致敬：四角星辉跟着笔尖写完签名，探测器线框化作绕冬星的星轨，主标与问候浮现；
// 4) 退场：画面最亮时溶解进主应用，星云继续推近一点。
// 签名在第二幕后半就起笔：4.4 秒开始退场，等到第三幕再写会赶，问候也来不及读。
// 着色器或底片没就绪、加载失败时由 Canvas 画同一构图的静态版；减少动画时只用静态版，不动、不飘雪。

typedef RomanShaderLoader = Future<ui.FragmentProgram?> Function();

const romanShaderAsset = 'shaders/roman_christmas_splash.frag';
// 着色器里浮点 uniform 的总数，与 .frag 的声明一致（测试按源码核对）。
const romanShaderFloatCount = 27;

// 加载失败返回空，由静态版接手；引擎自己缓存已加载的程序，这里不另存。
Future<ui.FragmentProgram?> _loadRomanShader() async {
  try {
    return await ui.FragmentProgram.fromAsset(romanShaderAsset);
  } catch (error, stack) {
    campusLog('[RomanSplash] action=load_shader errorType=${error.runtimeType}\n$stack');
    return null;
  }
}

// WFI 18 片 H4RG-10 探测器的中心（毫米，焦平面坐标），按 SCA 1–18 排列。
// 数据取自 GalSim 随附的 sca_positions_20210204.txt：外侧的列逐级错开成拱形，三行之间的两道缝宽窄不同。
const romanDetectors = <(double, double)>[
  (-22.14, 12.15), (-22.29, -37.03), (-22.44, -82.06), //
  (-66.42, 20.90), (-66.92, -28.28), (-67.42, -73.06), //
  (-110.70, 42.20), (-111.48, -6.98), (-112.64, -51.06), //
  (22.14, 12.15), (22.29, -37.03), (22.44, -82.06), //
  (66.42, 20.90), (66.92, -28.28), (67.42, -73.06), //
  (110.70, 42.20), (111.48, -6.98), (112.64, -51.06), //
];
// 单片感光区边长：4088 像素 × 10 微米。
const _detectorSide = 40.88;
const _focalPlaneWidth = 266.16;
const _focalPlaneCenterY = -19.93;

// 底片上梯形星团的位置（uv），压在焦平面中心上。
const _plateCore = Offset(.527, .497);

const _champagne = Color(0xFFE9D3A6);
// 品牌图标里四角星发卡的三个颜色：上翼的蓝、下翼的珊瑚粉，加上签名的金。
const _wingAzure = Color(0xFF86BDF5);
const _wingCoral = Color(0xFFF49AA0);
const _starGold = Color(0xFFFFDC9A);

double _span(double t, double from, double to, [Curve curve = Curves.linear]) => curve.transform(((t - from) / (to - from)).clamp(0.0, 1.0));

// 某一刻的全部包络值：t 是 0–1 的时间轴，seconds 只用于呼吸与飘落，leave 是退场进度，media 是底片解码好之后的淡入。
class RomanSplashScore {
  const RomanSplashScore({required this.t, required this.seconds, this.leave = 0, this.media = 1});

  // 减少动画时的定格：星云显影完、签名与问候都在，仪器线已经退净；退场也只淡出、不再推近。
  const RomanSplashScore.still({this.media = 1}) : t = 1, seconds = 0, leave = 0;

  final double t;
  final double seconds;
  final double leave;
  final double media;

  // 签名起笔到收笔、主应用可以挂载的时刻。
  static const writeFrom = .41, writeTo = .67, mountCue = .70;

  // 第一幕：校准。
  double get abyss => _span(t, 0, .16, Curves.easeInOutCubic);
  double get trace => _span(t, .04, .22, Curves.easeInOutSine);
  double get ring => _span(t, .01, .11, Curves.easeOut) * (1 - _span(t, .32, .48, Curves.easeInOutSine));
  double get iris => _span(t, .10, .30, Curves.easeInOutCubic);
  double get irisLine => _span(t, .08, .13) * (1 - _span(t, .23, .33, Curves.easeInOutSine));
  double get irisTurn => 1.05 * (1 - _span(t, .10, .36, Curves.easeOutCubic));
  double get irisCover => _span(t, .26, .52, Curves.easeInCubic);
  // 线框在显影时退成背景里的一层细线，第三幕化作星轨。
  double get detectors => (.80 - .58 * _span(t, .26, .42, Curves.easeInOutSine)) * (1 - _span(t, .64, .74, Curves.easeInOutSine));
  double get trails => _span(t, .64, .90);
  // 读数亮一下再定住。
  double get readout => (.62 * _span(t, .07, .10) + .30 * math.sin(math.pi * _span(t, .07, .12))) * (1 - _span(t, .29, .37, Curves.easeInOutSine));
  double get readoutFocus => _span(t, .07, .13, Curves.easeOutCubic);

  // 第二幕：显影。末尾冲过头一点再落回，是曝光到顶的那一下。
  double get exposure => (_span(t, .21, .50, Curves.easeInOutSine) + .10 * math.sin(math.pi * _span(t, .43, .66))) * media;
  double get spikes => _span(t, .33, .62, Curves.easeOutCubic) * media;
  double get star => _span(t, .38, .62, Curves.easeInOutSine);
  double get starRise => _span(t, .36, .68, Curves.easeOutCubic);
  double get snow => _span(t, .32, .60, Curves.easeInOutSine);
  double get push => _span(t, .20, .93, Curves.easeInOutSine);
  double get zoom => ui.lerpDouble(1 + .085 * push, 1.14, leave * push)!;

  // 第三幕：签名与问候。
  double get write => _span(t, writeFrom, writeTo);
  double get glintIn => _span(t, writeFrom, writeFrom + .03);
  double get flare => _span(t, writeTo, .83, Curves.easeOutCubic);
  double get hollow => .66 * _span(t, .36, .56, Curves.easeInOutSine);
  double get label => _span(t, .60, .70, Curves.easeOutCubic);
  double get message => _span(t, .635, .745, Curves.easeOutCubic);

  // 首帧不抖动，保证与启动窗逐像素同色。
  double get dither => _span(t, 0, .06) / 255;
}

// 一块屏幕上的构图：焦平面压在偏上的视觉中心，冬星在左上，与底片右上角的奔跑者星云对角呼应，签名落在星云下方的暗处。
@immutable
class RomanSplashLayout {
  const RomanSplashLayout._({
    required this.screen,
    required this.focus,
    required this.plate,
    required this.star,
    required this.detectorScale,
    required this.ringRadius,
    required this.signature,
  });

  factory RomanSplashLayout.of(Size screen, EdgeInsets padding, double plateAspect) {
    final focus = Offset(screen.width / 2, screen.height * .43);
    // 竖屏取屏高的 68%、裁掉两侧，宽屏铺满屏宽；上下都留给羽化，不强行拉满。
    final plateHeight = math.max(screen.width * 1.1 / plateAspect, screen.height * .68);
    final reach = math.min(math.min(screen.width, screen.height * .62), 600.0);
    final bounds = SplashSignature.shared.bounds;
    final width = math.min(math.min(screen.width * .62, 300.0), screen.height * .42);
    final height = width * bounds.height / bounds.width;
    // 签名连同两行小字的占位：矮屏上从底边往回让。
    final top = math.min(screen.height * .725, screen.height - padding.bottom - CampusGap.section - height - 78);
    return RomanSplashLayout._(
      screen: screen,
      focus: focus,
      plate: Size(plateHeight * plateAspect, plateHeight),
      star: Offset(screen.width * .33, math.max(screen.height * .165, padding.top + 52)),
      detectorScale: reach * .76 / _focalPlaneWidth,
      ringRadius: reach * .455,
      signature: Rect.fromLTWH((screen.width - width) / 2, top, width, height),
    );
  }

  final Size screen;
  final Offset focus;
  final Size plate;
  final Offset star;
  // 每毫米焦平面对应的逻辑像素。
  final double detectorScale;
  final double ringRadius;
  final Rect signature;

  Offset starAt(RomanSplashScore score) => star + Offset(0, 24 * (1 - score.starRise));

  // 以星团为锚推近，另带几个像素的轨道漂移。
  Rect plateAt(RomanSplashScore score) {
    final size = plate * score.zoom;
    final anchor = focus + Offset(-5 * score.push, 3 * score.push);
    return Rect.fromLTWH(anchor.dx - size.width * _plateCore.dx, anchor.dy - size.height * _plateCore.dy, size.width, size.height);
  }

  Rect detectorAt(int index) {
    final (x, y) = romanDetectors[index];
    final side = _detectorSide * detectorScale;
    return Rect.fromCenter(center: focus + Offset(x, y - _focalPlaneCenterY) * detectorScale, width: side, height: side);
  }

  @override
  bool operator ==(Object other) =>
      other is RomanSplashLayout && other.screen == screen && other.focus == focus && other.plate == plate && other.star == star && other.signature == signature;

  @override
  int get hashCode => Object.hash(screen, focus, plate, star, signature);
}

class RomanChristmasSplash extends StatefulWidget {
  const RomanChristmasSplash({
    super.key,
    required this.splash,
    required this.plate,
    required this.ready,
    required this.child,
    this.shown,
    this.onGone,
    this.onRevealProgress,
    this.onReadyToMountChild,
    this.waitForReadyOnTap = false,
    this.replayMode = false,
    this.shaderLoader,
  });

  final LimitedSplash splash;
  // 罗曼底片，着色器采样它。
  final ImageProvider plate;
  // 以下参数含义同 DynamicSplash。
  final Future<void> ready;
  final Widget child;
  final Future<void>? shown;
  final VoidCallback? onGone;
  final ValueChanged<double>? onRevealProgress;
  final VoidCallback? onReadyToMountChild;
  final bool waitForReadyOnTap;
  final bool replayMode;
  // 测试用来模拟着色器不可用。
  final RomanShaderLoader? shaderLoader;

  static const reducedDuration = Duration(milliseconds: 1800);
  static const exitDuration = Duration(milliseconds: 760);
  static const quickExitDuration = Duration(milliseconds: 480);
  // 5.6 秒的时间轴提前 1.2 秒退场，溶解时画面还在动、还是最亮的时候。
  static const naturalExitLead = Duration(milliseconds: 1200);
  static const longest = Duration(seconds: 9);

  @override
  State<RomanChristmasSplash> createState() => _RomanChristmasSplashState();
}

class _RomanChristmasSplashState extends State<RomanChristmasSplash> with TickerProviderStateMixin {
  // 按秒走的时钟：值就是秒数。比画面时间轴长，等主应用就绪时雪还在落。
  static const _clockSeconds = 60;
  late final _clock = AnimationController(vsync: this, duration: const Duration(seconds: _clockSeconds), upperBound: _clockSeconds.toDouble());
  // 底片解码完再淡入，解码慢也不会突然跳出来。
  late final _media = AnimationController(vsync: this, duration: const Duration(milliseconds: 360));
  late final _exit = AnimationController(
    vsync: CampusFirstFrameVsync(this, guardOnstageFrames: 4),
    duration: RomanChristmasSplash.exitDuration,
  );
  late final _exitCurve = CurvedAnimation(parent: _exit, curve: Curves.easeInOutCubic);
  late final _exitOpacity = Tween<double>(begin: 1.0, end: 0.0).animate(_exitCurve);
  // 着色器就绪时补画一次：趁画面还是纯底色就把渲染管线编好，不占后面的帧。
  final _shaderReady = ValueNotifier(false);
  late final _frame = Listenable.merge([_clock, _media, _exit, _shaderReady]);

  final _plate = _Plate();
  final _timers = <Timer>[];
  ImageStream? _stream;
  late final _listener = ImageStreamListener((info, _) {
    if (!mounted || _gone) return info.dispose();
    _plate.info?.dispose();
    _plate.info = info;
    _media.forward();
  }, onError: (Object error, StackTrace? stack) {
    campusLog('[RomanSplash] action=decode_plate errorType=${error.runtimeType}\n$stack');
  });

  late final _greeting = romanSplashGreetingAt(debugLimitedSplashNowOverride ?? DateTime.now());
  bool _durationPassed = false;
  bool _readyDone = false;
  bool _waitingLong = false;
  bool _mountChildNotified = false;
  bool _pendingLeave = false;
  bool _pendingQuick = false;
  bool _covered = true;
  bool _gone = false;
  double _lastReveal = 0.0;

  final _reduced = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations ||
      WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion;

  bool get _requiresReadyBeforeLeave => !widget.replayMode && (widget.waitForReadyOnTap || widget.onReadyToMountChild != null);

  double get _total => widget.splash.duration.inMicroseconds / Duration.microsecondsPerSecond;

  double get _t => (_clock.value / _total).clamp(0.0, 1.0);

  late final double _exitCue = 1 - RomanChristmasSplash.naturalExitLead.inMicroseconds / widget.splash.duration.inMicroseconds;

  RomanSplashScore _score() => _reduced
      ? RomanSplashScore.still(media: Curves.easeOut.transform(_media.value))
      : RomanSplashScore(t: _t, seconds: _clock.value, leave: _exitCurve.value, media: Curves.easeOut.transform(_media.value));

  @override
  void initState() {
    super.initState();
    _exit.addListener(_notifyReveal);
    _clock.addListener(_onTick);
    _stream = widget.plate.resolve(ImageConfiguration.empty)..addListener(_listener);
    if (_reduced) {
      _exit.duration = const Duration(milliseconds: 240);
    } else {
      unawaited(_prepareShader());
    }

    // 从第一帧真正上屏后起算，启动慢也不吃掉开头。
    (widget.shown ?? WidgetsBinding.instance.waitUntilFirstFrameRasterized).then((_) {
      if (!mounted || !_covered) return;
      if (_reduced) {
        _requestMountChild();
        _timers.add(Timer(RomanChristmasSplash.reducedDuration, _onDurationPassed));
      } else {
        _clock.forward();
      }
      if (!widget.replayMode) _timers.add(Timer(RomanChristmasSplash.longest, _onLongestTimeout));
    });

    if (widget.replayMode) {
      _readyDone = true;
      return;
    }
    widget.ready.then((_) {
      if (!mounted) return;
      _readyDone = true;
      _waitingLong = false;
      if (_pendingLeave || _durationPassed) _leave(quick: _pendingQuick);
    }, onError: (Object error, StackTrace stack) {
      // 错误由启动壳记录并切到恢复界面，这里只管让开。
      if (!mounted) return;
      _readyDone = true;
      _waitingLong = false;
      _leave();
    });
  }

  Future<void> _prepareShader() async {
    final program = await (widget.shaderLoader ?? _loadRomanShader)();
    if (program == null || !mounted || _gone) return;
    _plate.shader = program.fragmentShader();
    _shaderReady.value = true;
  }

  void _requestMountChild() {
    if (_mountChildNotified || widget.replayMode) return;
    _mountChildNotified = true;
    final callback = widget.onReadyToMountChild;
    if (callback == null) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks || phase == SchedulerPhase.midFrameMicrotasks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) callback();
      });
    } else {
      callback();
    }
  }

  void _notifyReveal() {
    final progress = _exitCurve.value;
    if (progress == _lastReveal) return;
    _lastReveal = progress;
    widget.onRevealProgress?.call(progress);
  }

  void _onTick() {
    if (!mounted || !_covered) return;
    if (_t >= RomanSplashScore.mountCue) _requestMountChild();
    if (_t >= _exitCue) _onDurationPassed();
  }

  void _onDurationPassed() {
    if (_durationPassed) return;
    _durationPassed = true;
    if (_readyDone) _leave();
  }

  void _onLongestTimeout() {
    if (!mounted || !_covered) return;
    if (_requiresReadyBeforeLeave && !_readyDone) {
      _requestMountChild();
      _pendingLeave = true;
      if (!_waitingLong) setState(() => _waitingLong = true);
      return;
    }
    _leave();
  }

  void _onUserTap() {
    _requestMountChild();
    if (_requiresReadyBeforeLeave && !_readyDone) {
      _pendingLeave = true;
      _pendingQuick = true;
      return;
    }
    _leave(quick: true);
  }

  // 先让主应用在仍不透明的开屏下面画一帧，下一帧再开始溶解。
  void _leave({bool quick = false}) {
    if (!mounted || !_covered) return;
    _requestMountChild();
    for (final timer in _timers) {
      timer.cancel();
    }
    if (!_reduced) _exit.duration = quick ? RomanChristmasSplash.quickExitDuration : RomanChristmasSplash.exitDuration;
    setState(() => _covered = false);
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _exit.forward().whenCompleteOrCancel(() {
        if (mounted) {
          _clock.stop();
          setState(() => _gone = true);
          // 本组件要陪着主应用一直在树上，底片与着色器现在就还。
          _releasePlate();
        }
        if (_lastReveal < 1.0) {
          _lastReveal = 1.0;
          widget.onRevealProgress?.call(1.0);
        }
        widget.onGone?.call();
      });
      setState(() {});
    });
  }

  void _releasePlate() {
    _stream?.removeListener(_listener);
    _stream = null;
    _plate.release();
  }

  @override
  void dispose() {
    for (final timer in _timers) {
      timer.cancel();
    }
    _releasePlate();
    _clock.dispose();
    _media.dispose();
    _exit.removeListener(_notifyReveal);
    _exitCurve.dispose();
    _exit.dispose();
    _shaderReady.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(textDirection: TextDirection.ltr, children: [
    if (!widget.replayMode)
      TickerMode(
        enabled: !_covered,
        child: Offstage(
          offstage: _covered,
          child: RepaintBoundary(
            child: AnimatedBuilder(
              animation: _exit,
              child: widget.child,
              builder: (context, child) {
                final settled = _reduced || _gone || _covered || _exit.value >= 1;
                final scale = settled ? 1.0 : .972 + .028 * Curves.easeOutCubic.transform(_exit.value);
                return Transform(
                  alignment: Alignment.center,
                  transform: settled ? Matrix4.identity() : Matrix4.diagonal3Values(scale, scale, 1.0),
                  child: child,
                );
              },
            ),
          ),
        ),
      ),
    if (!_gone)
      Positioned.fill(
        child: MediaQuery.fromView(
          view: View.of(context),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: IgnorePointer(ignoring: _exit.status != AnimationStatus.dismissed, child: Builder(builder: _buildStage)),
          ),
        ),
      ),
  ]);

  Widget _buildStage(BuildContext context) {
    final media = MediaQuery.of(context);
    final splash = widget.splash;
    final layout = RomanSplashLayout.of(media.size, media.padding, splash.aspect);
    final ink = (Color(splash.inkStart), Color(splash.inkEnd));
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
      child: Semantics(
        container: true,
        button: true,
        label: widget.replayMode ? '限时开屏《${splash.title}》，轻点关闭' : '限时开屏《${splash.title}》，轻点进入应用',
        onTap: _onUserTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _onUserTap,
          child: ExcludeSemantics(
            child: FadeTransition(
              opacity: _exitOpacity,
              child: Stack(fit: StackFit.expand, children: [
                RepaintBoundary(
                  child: CustomPaint(
                    painter: _RomanStagePainter(
                      layout: layout,
                      plate: _plate,
                      score: _score,
                      sky: (Color(splash.skyTop), Color(splash.abyssBottom)),
                      ratio: media.devicePixelRatio,
                      frame: _frame,
                    ),
                  ),
                ),
                if (!_reduced) ...[
                  RepaintBoundary(child: CustomPaint(painter: _InstrumentPainter(layout: layout, score: _score, frame: _clock))),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: layout.focus.dy + layout.ringRadius + CampusGap.large,
                    child: _buildReadout(),
                  ),
                ],
                Positioned(left: 0, right: 0, top: layout.signature.top, child: _buildTribute(layout, ink)),
                Positioned(
                  top: media.padding.top + CampusGap.small,
                  right: media.padding.right + CampusGap.large,
                  child: AnimatedBuilder(
                    animation: _clock,
                    builder: (context, _) {
                      final shown = _reduced ? 1.0 : _span(_clock.value, .48, .80, Curves.easeOut);
                      if (shown <= .01) return const SizedBox.shrink();
                      return Opacity(
                        opacity: shown,
                        child: SplashSkipPill(
                          label: widget.replayMode ? '关闭' : '跳过',
                          progress: _reduced ? 1.0 : (_t / _exitCue).clamp(0.0, 1.0),
                          accent: _champagne,
                          onTap: _onUserTap,
                        ),
                      );
                    },
                  ),
                ),
                if (_waitingLong && !_readyDone)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: media.padding.bottom + CampusGap.section,
                    child: const Center(child: _PreparingPill()),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  // 焦平面下方的仪器读数：M42 的真实坐标。
  Widget _buildReadout() => AnimatedBuilder(
    animation: _clock,
    child: Column(mainAxisSize: MainAxisSize.min, children: const [
      _Caption('ROMAN WFI · L2 · M42 ORION', color: _champagne, tracking: 2.4),
      SizedBox(height: CampusGap.tight),
      _Caption('RA 05h 35m · DEC −05° 23′', color: _champagne, tracking: 1.8),
    ]),
    builder: (context, child) {
      final score = _score();
      if (score.readout <= .004) return const SizedBox.shrink();
      return Opacity(
        opacity: score.readout.clamp(0.0, 1.0),
        child: Transform.scale(scale: 1.05 - .05 * score.readoutFocus, child: child),
      );
    },
  );

  // 签名、主标与问候：退场时先一步淡出、略微上浮。
  Widget _buildTribute(RomanSplashLayout layout, (Color, Color) ink) => AnimatedBuilder(
    animation: _exitCurve,
    builder: (context, child) => Opacity(
      opacity: (1 - _exitCurve.value * 1.25).clamp(0.0, 1.0),
      child: Transform.translate(offset: Offset(0, _reduced ? 0 : -14 * _exitCurve.value), child: child),
    ),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      RepaintBoundary(
        child: AnimatedBuilder(
          animation: _clock,
          builder: (context, _) {
            final score = _score();
            return CustomPaint(
              size: layout.signature.size,
              painter: SplashSignaturePainter(progress: score.write, ink: ink, glow: true),
              foregroundPainter: _reduced ? null : _GlintPainter(write: score.write, fadeIn: score.glintIn, flare: score.flare),
            );
          },
        ),
      ),
      const SizedBox(height: CampusGap.medium),
      _rise((score) => score.label, _Caption(_greeting.label, color: ink.$2.withValues(alpha: .88), tracking: 2.6)),
      const SizedBox(height: CampusGap.small),
      _rise((score) => score.message, _Caption(_greeting.message, color: ink.$1.withValues(alpha: .94), tracking: 4.2, size: CampusFontSize.body)),
    ]),
  );

  Widget _rise(double Function(RomanSplashScore score) read, Widget child) => AnimatedBuilder(
    animation: _clock,
    child: child,
    builder: (context, child) {
      final value = read(_score());
      return Opacity(opacity: value, child: Transform.translate(offset: Offset(0, 6 * (1 - value)), child: child));
    },
  );
}

// 底片与着色器的持有者：画笔每帧来取，没就绪时为空。
class _Plate {
  ImageInfo? info;
  ui.FragmentShader? shader;

  void release() {
    info?.dispose();
    info = null;
    shader?.dispose();
    shader = null;
  }
}

class _RomanStagePainter extends CustomPainter {
  _RomanStagePainter({
    required this.layout,
    required this.plate,
    required this.score,
    required this.sky,
    required this.ratio,
    required Listenable frame,
  }) : super(repaint: frame);

  final RomanSplashLayout layout;
  final _Plate plate;
  final RomanSplashScore Function() score;
  // 启动窗底色与宇宙底色。
  final (Color, Color) sky;
  final double ratio;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final now = score();
    final base = Color.lerp(sky.$1, sky.$2, now.abyss)!;
    final image = plate.info?.image, shader = plate.shader;
    if (image == null || shader == null) return _paintStill(canvas, size, now, base, image);
    _configure(shader, now, base, image);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  void _configure(ui.FragmentShader shader, RomanSplashScore now, Color base, ui.Image image) {
    final rect = layout.plateAt(now), star = layout.starAt(now), signature = layout.signature;
    final values = <double>[
      layout.screen.width, layout.screen.height, // uSize
      ratio, // uRatio
      now.seconds, // uTime
      base.r, base.g, base.b, // uBase
      rect.left, rect.top, rect.width, rect.height, // uPlate
      1 / image.width, 1 / image.height, // uTexel
      now.exposure, // uExposure
      layout.focus.dx, layout.focus.dy, // uFocus
      layout.ringRadius * now.iris + layout.screen.longestSide * 1.35 * now.irisCover, now.irisTurn, // uIris
      now.spikes, // uSpikes
      star.dx, star.dy, now.star, // uStar
      now.snow, // uSnow
      signature.center.dy + 26, signature.height / 2 + 62, now.hollow, // uHollow
      now.dither, // uDither
    ];
    assert(values.length == romanShaderFloatCount, '着色器的浮点参数个数与 romanShaderFloatCount 不一致');
    for (var index = 0; index < values.length; index++) {
      shader.setFloat(index, values[index]);
    }
    // 着色器采样默认取最近点，底片要放大，必须写明双线性。
    shader.setImageSampler(0, image, filterQuality: FilterQuality.low);
  }

  // 静态版：同一构图，用渐变盖出羽化边，不占离屏图层。
  void _paintStill(Canvas canvas, Size size, RomanSplashScore now, Color base, ui.Image? image) {
    final screen = Offset.zero & size;
    canvas.drawRect(screen, Paint()..color = base);
    final exposure = now.exposure.clamp(0.0, 1.0);
    if (image != null && exposure > 0) {
      final rect = layout.plateAt(now);
      canvas
        ..save()
        ..clipRect(screen)
        ..drawImageRect(
          image,
          Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
          rect,
          Paint()
            ..filterQuality = FilterQuality.medium
            ..color = Color.fromRGBO(255, 255, 255, exposure),
        );
      final cover = rect.inflate(1);
      _fade(canvas, Rect.fromLTRB(cover.left, cover.top, cover.right, cover.top + rect.height * .20), cover.topCenter, Offset(0, rect.height * .20), base);
      _fade(canvas, Rect.fromLTRB(cover.left, cover.bottom - rect.height * .30, cover.right, cover.bottom), cover.bottomCenter, Offset(0, -rect.height * .30), base);
      _fade(canvas, Rect.fromLTRB(cover.left, cover.top, cover.left + rect.width * .11, cover.bottom), cover.centerLeft, Offset(rect.width * .11, 0), base);
      _fade(canvas, Rect.fromLTRB(cover.right - rect.width * .11, cover.top, cover.right, cover.bottom), cover.centerRight, Offset(-rect.width * .11, 0), base);
      if (now.hollow > 0) {
        final center = layout.signature.center + const Offset(0, 26);
        final radius = math.max(size.width * .62, layout.signature.height + 90);
        canvas.drawRect(
          screen,
          Paint()
            ..shader = ui.Gradient.radial(center, radius, [base.withValues(alpha: now.hollow), base.withValues(alpha: now.hollow * .55), base.withValues(alpha: 0)], const [0, .5, 1]),
        );
      }
      canvas.restore();
      final core = rect.topLeft + Offset(_plateCore.dx * rect.width, _plateCore.dy * rect.height);
      _rays(canvas, core, const [90, 30, 150], 92 * now.spikes, 1.5, const Color(0xFFE4F0FF).withValues(alpha: .62 * now.spikes));
      _rays(canvas, core, const [0, 60, 120], 44 * now.spikes, 1.1, const Color(0xFFFFE9C8).withValues(alpha: .34 * now.spikes));
    }
    if (now.star > 0) {
      final star = layout.starAt(now);
      final glow = Rect.fromCircle(center: star, radius: 104);
      canvas.drawRect(
        glow,
        Paint()
          ..shader = ui.Gradient.radial(
            star,
            104,
            [_starGold.withValues(alpha: .46 * now.star), _starGold.withValues(alpha: .13 * now.star), _starGold.withValues(alpha: 0)],
            const [0, .24, 1],
          ),
      );
      final light = const Color(0xFFFFF3DC).withValues(alpha: .92 * now.star);
      _rays(canvas, star, const [90], 86, 2.0, light);
      _rays(canvas, star, const [0], 40, 1.8, light);
      canvas.drawCircle(star, 2.6, Paint()..color = light);
    }
  }

  // 从 from 往 toward 方向，由底色渐隐到透明；中间多给两个停靠点，近似缓动。
  void _fade(Canvas canvas, Rect rect, Offset from, Offset toward, Color base) => canvas.drawRect(
    rect,
    Paint()
      ..shader = ui.Gradient.linear(
        from,
        from + toward,
        [base, base.withValues(alpha: .84), base.withValues(alpha: .16), base.withValues(alpha: 0)],
        const [0, .25, .75, 1],
      ),
  );

  // 几道穿过中心的细菱形，合成一条路径、用一个放射渐变画完。
  void _rays(Canvas canvas, Offset center, List<double> degrees, double length, double width, Color color) {
    if (length <= 0) return;
    final path = Path();
    for (final degree in degrees) {
      final along = Offset.fromDirection(degree * math.pi / 180, length);
      final side = Offset(-along.dy, along.dx) / length * (width / 2);
      path.addPolygon([center + side, center + along, center - side, center - along], true);
    }
    canvas.drawPath(
      path,
      Paint()..shader = ui.Gradient.radial(center, length, [color, color.withValues(alpha: color.a * .34), color.withValues(alpha: 0)], const [0, .34, 1]),
    );
  }

  @override
  bool shouldRepaint(_RomanStagePainter oldDelegate) =>
      oldDelegate.layout != layout || oldDelegate.plate != plate || oldDelegate.sky != sky || oldDelegate.ratio != ratio;
}

// 仪器层：探测器线框、刻度环、经纬线、光圈叶片与星轨，每样拼成一条路径一次画完。
class _InstrumentPainter extends CustomPainter {
  _InstrumentPainter({required this.layout, required this.score, required Listenable frame}) : super(repaint: frame);

  final RomanSplashLayout layout;
  final RomanSplashScore Function() score;

  // 描线先从中间两列起，往外侧和上排依次跟上。
  static const _stagger = .62;
  static final _delays = [
    for (final (index, (x, _)) in romanDetectors.indexed) _stagger * (.78 * x.abs() / 112.64 + .22 * (index % 3) / 2),
  ];

  late final _ticks = _buildTicks();
  late final _graticule = _buildGraticule();

  Path _buildTicks() {
    final radius = layout.ringRadius;
    final path = Path()..addOval(Rect.fromCircle(center: Offset.zero, radius: radius));
    for (var step = 0; step < 72; step++) {
      final direction = Offset.fromDirection(step * math.pi / 36);
      final from = direction * (radius - (step % 6 == 0 ? 8 : 4)), to = direction * radius;
      path
        ..moveTo(from.dx, from.dy)
        ..lineTo(to.dx, to.dy);
    }
    return path;
  }

  Path _buildGraticule() {
    final radius = layout.ringRadius;
    final path = Path()
      ..moveTo(-radius, 0)
      ..lineTo(radius, 0)
      ..moveTo(0, -radius)
      ..lineTo(0, radius);
    for (final share in const [.38, .74]) {
      path
        ..addOval(Rect.fromCenter(center: Offset.zero, width: radius * 2 * share, height: radius * 2))
        ..addOval(Rect.fromCenter(center: Offset.zero, width: radius * 2, height: radius * 2 * share));
    }
    return path;
  }

  Paint _hairline(double alpha) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = .6
    ..strokeCap = StrokeCap.round
    ..color = _champagne.withValues(alpha: alpha.clamp(0.0, 1.0));

  @override
  void paint(Canvas canvas, Size size) {
    final now = score();
    if (now.ring > .004) {
      canvas
        ..save()
        ..translate(layout.focus.dx, layout.focus.dy);
      canvas.drawPath(_graticule, _hairline(.13 * now.ring));
      canvas.rotate(now.seconds * .045);
      canvas.drawPath(_ticks, _hairline(.46 * now.ring));
      canvas.restore();
    }
    if (now.irisLine > .004) canvas.drawPath(_blades(now), _hairline(.52 * now.irisLine));
    if (now.trace > 0 && now.detectors > .004) canvas.drawPath(_outlines(now.trace), _hairline(now.detectors));
    if (now.trails > 0 && now.trails < 1) canvas.drawPath(_trails(now), _hairline(.44 * math.sin(math.pi * now.trails)));
  }

  // 六片叶片：每片的刃口与内六边形相切，另一头搭在外圈上，内径与着色器里的光圈同步。
  Path _blades(RomanSplashScore now) {
    final outer = layout.ringRadius, inner = math.min(outer * now.iris, outer * .985);
    final reach = math.sqrt(outer * outer - inner * inner);
    final path = Path();
    for (var blade = 0; blade < 6; blade++) {
      final angle = now.irisTurn + blade * math.pi / 3;
      final normal = Offset.fromDirection(angle), tangent = Offset(-normal.dy, normal.dx);
      final foot = layout.focus + normal * inner;
      final from = foot - tangent * (inner * math.tan(math.pi / 6)), to = foot + tangent * reach;
      path
        ..moveTo(from.dx, from.dy)
        ..lineTo(to.dx, to.dy);
    }
    return path;
  }

  Path _outlines(double trace) {
    final path = Path();
    for (var index = 0; index < romanDetectors.length; index++) {
      final share = (trace * (1 + _stagger) - _delays[index]).clamp(0.0, 1.0);
      if (share <= 0) continue;
      final rect = layout.detectorAt(index);
      if (share >= 1) {
        path.addRect(rect);
        continue;
      }
      final corners = [rect.topLeft, rect.topRight, rect.bottomRight, rect.bottomLeft, rect.topLeft];
      path.moveTo(rect.left, rect.top);
      final drawn = share * 4;
      for (var side = 0; side < 4 && drawn > side; side++) {
        final to = Offset.lerp(corners[side], corners[side + 1], math.min(drawn - side, 1))!;
        path.lineTo(to.dx, to.dy);
      }
    }
    return path;
  }

  // 每片探测器的两个对角各拖出一段弧，绕冬星转：长曝光里星星绕天极的样子。
  Path _trails(RomanSplashScore now) {
    final head = Curves.easeOutCubic.transform(now.trails) * .46, tail = Curves.easeInOutCubic.transform(now.trails) * .46;
    final pole = layout.star;
    final path = Path();
    for (var index = 0; index < romanDetectors.length; index++) {
      final rect = layout.detectorAt(index);
      for (final corner in [rect.topLeft, rect.bottomRight]) {
        final arm = corner - pole;
        path.addArc(Rect.fromCircle(center: pole, radius: arm.distance), arm.direction + tail, head - tail);
      }
    }
    return path;
  }

  @override
  bool shouldRepaint(_InstrumentPainter oldDelegate) => oldDelegate.layout != layout;
}

// 只记下画过的路径，用来从现有签名里问出笔尖此刻在哪，不另存一份字形。
class _PenProbe implements Canvas {
  final paths = <Path>[];

  @override
  void drawPath(Path path, Paint paint) => paths.add(path);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

// 书写到 progress 时笔尖的位置（签名的设计坐标）；还没落笔时为空。
Offset? splashPenTip(double progress) {
  final probe = _PenProbe();
  SplashSignature.shared.paint(probe, progress, Paint());
  for (final path in probe.paths.reversed) {
    final metrics = path.computeMetrics().toList();
    if (metrics.isEmpty) continue;
    return metrics.last.getTangentForOffset(metrics.last.length)?.position;
  }
  return null;
}

// 跟着笔尖走的四角星辉：上蓝下珊瑚、中间留白，取自应用图标里的发卡；收笔时亮一下，转金后散去。
class _GlintPainter extends CustomPainter {
  const _GlintPainter({required this.write, required this.fadeIn, required this.flare});
  final double write;
  final double fadeIn;
  final double flare;

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = fadeIn * (1 - flare);
    if (write <= 0 || alpha <= .004) return;
    final tip = splashPenTip(write);
    if (tip == null) return;
    final bounds = SplashSignature.shared.bounds;
    final scale = math.min(size.width / bounds.width, size.height / bounds.height);
    final at = Offset(
      (size.width - bounds.width * scale) / 2 + (tip.dx - bounds.left) * scale,
      (size.height - bounds.height * scale) / 2 + (tip.dy - bounds.top) * scale,
    );
    final swell = math.sin(math.pi * flare);
    final radius = 9.0 + 13.0 * swell;
    final hue = write < .5 ? Color.lerp(_wingAzure, _wingCoral, write * 2)! : Color.lerp(_wingCoral, _starGold, write * 2 - 1)!;
    final halo = radius * 2.1;
    canvas.drawCircle(
      at,
      halo,
      Paint()..shader = ui.Gradient.radial(at, halo, [hue.withValues(alpha: .42 * alpha), hue.withValues(alpha: .10 * alpha), hue.withValues(alpha: 0)], const [0, .42, 1]),
    );
    final top = at - Offset(0, radius * 1.25), bottom = at + Offset(0, radius * 1.25);
    final left = at - Offset(radius * .82, 0), right = at + Offset(radius * .82, 0);
    final star = Path()
      ..moveTo(top.dx, top.dy)
      ..quadraticBezierTo(at.dx, at.dy, right.dx, right.dy)
      ..quadraticBezierTo(at.dx, at.dy, bottom.dx, bottom.dy)
      ..quadraticBezierTo(at.dx, at.dy, left.dx, left.dy)
      ..quadraticBezierTo(at.dx, at.dy, top.dx, top.dy)
      ..close();
    canvas.drawPath(
      star,
      Paint()
        ..shader = ui.Gradient.linear(
          top,
          bottom,
          [
            Color.lerp(_wingAzure, _starGold, flare)!.withValues(alpha: alpha),
            Colors.white.withValues(alpha: alpha),
            Colors.white.withValues(alpha: alpha),
            Color.lerp(_wingCoral, _starGold, flare)!.withValues(alpha: alpha),
          ],
          const [0, .38, .62, 1],
        ),
    );
  }

  @override
  bool shouldRepaint(_GlintPainter oldDelegate) => oldDelegate.write != write || oldDelegate.fadeIn != fadeIn || oldDelegate.flare != flare;
}

// 一行拉开字距的小字：左侧补一个字距抵掉末字后面的空，才是真的居中；大字号或窄屏放不下时整行缩小，不折行。
class _Caption extends StatelessWidget {
  const _Caption(this.text, {required this.color, required this.tracking, this.size = CampusFontSize.secondary});
  final String text;
  final Color color;
  final double tracking;
  final double size;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Padding(
        padding: EdgeInsets.only(left: tracking),
        child: Text(
          text,
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            color: color,
            fontSize: size,
            fontWeight: FontWeight.w400,
            letterSpacing: tracking,
            height: 1.25,
            decoration: TextDecoration.none,
          ),
        ),
      ),
    ),
  );
}

class _PreparingPill extends StatelessWidget {
  const _PreparingPill();

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(color: Colors.black.withValues(alpha: .42), borderRadius: BorderRadius.circular(999)),
    child: const Padding(
      padding: EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        CampusLoader(size: CampusFontSize.body, color: Colors.white),
        SizedBox(width: CampusGap.small),
        Text(
          '正在准备…',
          style: TextStyle(color: Colors.white, fontSize: CampusFontSize.secondary, decoration: TextDecoration.none, fontWeight: FontWeight.w500),
        ),
      ]),
    ),
  );
}

// 右上角「跳过 / 关闭」胶囊，圆环显示离自动进入还有多久；视频与着色器两种限时开屏共用。
class SplashSkipPill extends StatelessWidget {
  const SplashSkipPill({super.key, required this.label, required this.progress, required this.accent, required this.onTap});
  final String label;
  final double progress;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: '$label开屏动画',
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
        child: Center(
          widthFactor: 1,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xFF141A22).withValues(alpha: .54),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: Colors.white.withValues(alpha: .22)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.small),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CustomPaint(painter: _SkipRingPainter(progress: progress, accent: accent)),
                  ),
                  const SizedBox(width: CampusGap.small),
                  Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: CampusFontSize.secondary,
                      fontWeight: FontWeight.w500,
                      decoration: TextDecoration.none,
                      height: 1.15,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _SkipRingPainter extends CustomPainter {
  const _SkipRingPainter({required this.progress, required this.accent});
  final double progress;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = math.min(size.width, size.height) / 2 - 1.2;
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = Colors.white.withValues(alpha: .24),
    );
    final sweep = (1 - progress.clamp(0.0, 1.0)) * math.pi * 2;
    if (sweep > .02) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        sweep,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..strokeCap = StrokeCap.round
          ..color = accent,
      );
    }
  }

  @override
  bool shouldRepaint(_SkipRingPainter oldDelegate) => oldDelegate.progress != progress || oldDelegate.accent != accent;
}
