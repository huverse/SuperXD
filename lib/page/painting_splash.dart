import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/painting.dart';
import 'package:superxd/page/splash_signature.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_tokens.dart';

// [人工决策-2026-10-23 16:48:13] 开屏画作（用户要求用自己以莫奈风格 AI 生成的画作做开屏背景，视觉交给助手；四项都选推荐）：
// 每次冷启动显示，恢复好账号再溶解进应用，点任意处立即进入，从后台切回不出现；画作随安装包内置、按清单驱动（不写死，加画只加图与清单一行），
// 按清单顺序轮换；画作单独声明保留所有权利、不随 GPL（README 许可一节与开源许可页）。
// 构图：画作贴底铺满屏宽（不够高时放大到约四成屏高、按 focus 裁两边，不把小图拉满整屏发糊），顶边渐隐融进上方的天空；天空横向按画作顶边的分段色铺开、
// 往上过渡到 sky 色。系统启动图（只有底色，不画应用图标，[人工决策] 在 android res/values-v31/styles.xml）淡出后，天空先在，画作从下方浮起淡入、极慢地推近；
// 离开时整层淡出、画作再推近一点。减少动画时只淡入淡出，不位移不缩放。
// [人工决策-2026-11-09 20:36:06] 加第三幅「星月夜」（用户以梵高风格 AI 生成、画中人物是游戏角色的二次创作，标题用户选定）：说明写「仿梵高风格 · AI 生成」，
// README 与开源许可第六节的画作声明改成「仿莫奈、梵高风格」，角色形象权利归原权利人（第六节原有这句，README 补上）；夜景天空不提亮，用深夜蓝。
// [人工决策-2026-11-09 21:27:57] 画作顶边与天空的过渡改柔（用户反馈星月夜那里生硬）：渐隐从顶边两成多的线性改成三成的缓动曲线（_fadeMask），
// 推近改为缩小原图取样区域、不让放大的图超出框（_ZoomedArt），分段色改取各通道中位数（tool/painting_colors.dart）。
// 试过没用的（别再提）：画作沿顶边翻转模糊接到上方（同 iOS 26 的 backgroundExtensionEffect），河畔树影的树冠被翻成天上的绿影；
// 渐隐带里叠一层模糊副本（渐进模糊），树冠糊成一顶暗绿帽子，模糊溢出框外还会漏线。
// [人工决策-2026-10-23 21:12:25] 天空里只写应用名，不写画名与「仿莫奈风格 · AI 生成」（画名与说明只在关于页的开屏画作里看）；应用名改成一笔写出的手写体
// （同苹果开机的 hello，见 splash_signature.dart）。用户选「写完再溶解」（未选保持 1.2 秒、字写得急）：上屏后 0.1 秒起笔、约 1.6 秒写完、停 0.3 秒，
// 开屏至少约 2 秒；点一下随时进入。减少动画时不写、直接显示写好的字，至少 1.2 秒。
// [人工决策-2026-11-17 21:24:25] 补充上面几条（用户同意，任务书第 6 项性能审查 P1-1；样子、时长与溶解条件都不变）：开屏完全不透明的这段，
// 下面的应用照常构建、布局（恢复会话、读本机数据照走），但不画、不接手势、动画不走（Offstage 加 TickerMode 关）：以前开屏每一帧都把下面整页
// （云雾贴图、底栏玻璃、页面边缘渐隐）重新合成一遍，Impeller 没有遮挡剔除。要溶解时先放出来画一帧（底栏玻璃的着色器、整页第一次栅格化都落在
// 仍然不透明的开屏下面），下一帧再开始溶解；溶解按 CampusFirstFrameVsync 计时，放出来那一帧栅格化得慢也不吃掉溶解的开头。
class PaintingSplash extends StatefulWidget {
  const PaintingSplash({
    super.key,
    required this.painting,
    required this.image,
    required this.ready,
    required this.child,
    this.shown,
    this.onGone,
    this.onRevealProgress,
    this.onReadyToMountChild,
    this.startWriteAfter = PaintingSplash.writeDelay,
    this.minimumDelay = PaintingSplash.minimum,
    this.settleDelay = PaintingSplash.settle,
    this.waitForReadyOnTap = false,
  });
  final Painting painting;
  // 组合根在 runApp 之前就开始解码的同一个图片（见 paintingSplashImage），开屏第一帧多半已经有图。
  final ImageProvider image;
  // 账号恢复完成：之后页面从启动页换到今天或登录页，等这段转场走完再溶解。
  final Future<void> ready;
  final Widget child;
  // 开屏第一帧真正上屏（栅格化完）；为空用引擎报的首帧（WidgetsBinding.waitUntilFirstFrameRasterized），测试里引擎不报帧耗时，传一个已完成的。
  final Future<void>? shown;
  // 溶解完、从树上拿掉之后：打扰时机等它（节日动画、新信不压在开屏下面），见 application/app_moments.dart。
  final VoidCallback? onGone;
  // 溶解进度（0–1，与开屏淡出同曲线）：供原生底栏（位于 Flutter 视图之上）在开屏溶解期间同步淡入，避免退场后才延迟跳出。
  final ValueChanged<double>? onRevealProgress;
  // 极少数慢设备上后台初始化晚于起笔时，等 D 最后一帧落屏后的帧后回调再通知外层挂载就绪主应用，避免在 D 落笔同一帧冻屏。
  final VoidCallback? onReadyToMountChild;
  // 起笔延迟、最短停留与就绪后落定等待：默认沿用既定契约，两阶段预挂启动时可按天空已先在的节奏收紧尾段，减少结尾空等。
  final Duration startWriteAfter;
  final Duration minimumDelay;
  final Duration settleDelay;
  // 后台初始化尚未完成时用户提前轻点：设为真则保持开屏不透明、待 ready 完成即刻溶解，不露空占位。
  final bool waitForReadyOnTap;

  static const writeDelay = Duration(milliseconds: 100);
  static const writing = Duration(milliseconds: 1600);
  // 起笔前 0.1 秒、书写 1.6 秒，再停 0.3 秒。
  static const minimum = Duration(milliseconds: 2000);
  static const reducedMinimum = Duration(milliseconds: 1200);
  static const settle = Duration(milliseconds: 450);
  // 恢复一直不完成时最多等这么久，之后照常溶解（下面是启动页的加载动画）。
  static const longest = Duration(seconds: 4);

  @override
  State<PaintingSplash> createState() => _PaintingSplashState();
}

// 画作在屏幕上的高度：贴底铺满屏宽；比四成屏高矮就放大到四成（宽出来的按 focus 裁掉），比七成高就裁到七成（宽屏、横屏）。
double _paintingHeight(Painting painting, Size screen) => (screen.width / painting.aspect).clamp(screen.height * .42, screen.height * .72);

// 开屏要的图：按画作在屏幕上实际占的物理像素解码，原图更小就用原图，不多占内存。
ImageProvider paintingSplashImage(Painting painting, Size screen, double devicePixelRatio) {
  final width = math.max(screen.width, _paintingHeight(painting, screen) * painting.aspect) * devicePixelRatio;
  return ResizeImage.resizeIfNeeded(math.min(width.round(), painting.width), null, ExactAssetImage(painting.asset));
}

// 天空上应用名的墨色从画里调：取画作顶边最冷、最暖的两色，亮天空压成深色（红橙黄压暗发脏，色相转到梅紫），暗天空提成浅色；
// 沿书写方向从冷到暖渐变（雾城日出是靛蓝到梅紫，河畔树影两端都是蓝、几乎看不出渐变）。
({(Color, Color) ink, Brightness icons}) _inkOn(Painting painting) {
  final light = Color(painting.sky).computeLuminance() > .3;
  final horizon = [for (final color in painting.horizon) Color(color)];
  double warmth(Color color) => color.r - color.b;
  Color ink(Color color) {
    final hsl = HSLColor.fromColor(color);
    final hue = hsl.hue <= 75 ? 330 + hsl.hue * .3 : hsl.hue;
    return light ? HSLColor.fromAHSL(1, hue, (hsl.saturation * 2).clamp(.3, .65), .22).toColor() : HSLColor.fromAHSL(1, hue, hsl.saturation.clamp(.2, .5), .9).toColor();
  }

  final cool = horizon.reduce((a, b) => warmth(a) <= warmth(b) ? a : b), warm = horizon.reduce((a, b) => warmth(a) >= warmth(b) ? a : b);
  return (ink: (ink(cool), ink(warm)), icons: light ? Brightness.dark : Brightness.light);
}

class _PaintingSplashState extends State<PaintingSplash> with TickerProviderStateMixin {
  late final _entry = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  // 一笔写出应用名；书写的快慢（转弯慢、直线快、提笔停顿）在 SplashSignature 里按进度换算，这里匀速走进度。
  late final _write = AnimationController(vsync: this, duration: PaintingSplash.writing);
  // 极慢的推近（Ken Burns），整段开屏都在动，不停在一帧静止画面上。
  late final _drift = AnimationController(vsync: this, duration: const Duration(seconds: 6));
  late final _exit = AnimationController(vsync: CampusFirstFrameVsync(this, guardOnstageFrames: 4), duration: const Duration(milliseconds: 380));
  // 两个条件都到了才溶解：满 minimum，且账号恢复后又过了 settle（页面换到今天或登录页的转场走完）。
  final _timers = <Timer>[];
  bool _minimumPassed = false;
  bool _settled = false;
  bool _gone = false;
  bool _readyDone = false;
  bool _waitingLong = false;
  bool _mountChildNotified = false;
  bool _pendingLeave = false;
  // 开屏还完全不透明：下面的应用不画、动画不走（[人工决策] 在类上）。要溶解时先放出来画一帧。
  bool _covered = true;
  double _lastReveal = 0.0;
  (Rect, ui.Shader)? _fadeShader;
  // 开屏挂在应用的 MaterialApp 之外，减少动画直接读系统设置（同组合根的主题过渡）。
  final _reduced = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations || WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion;

  // 两阶段延后挂载（或明确要求等待就绪）时，主应用在 ready 前仅占空壳；超时与轻点都不得提前退场露出空白。
  bool get _requiresReadyBeforeLeave => widget.waitForReadyOnTap || widget.onReadyToMountChild != null;

  void _requestMountChild() {
    if (_mountChildNotified) return;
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

  void _notifyReveal() {
    final progress = Curves.easeOutCubic.transform(_exit.value);
    if (progress != _lastReveal) {
      _lastReveal = progress;
      widget.onRevealProgress?.call(progress);
    }
  }

  @override
  void initState() {
    super.initState();
    _exit.addListener(_notifyReveal);
    _write.addStatusListener((status) {
      if (_reduced || status != AnimationStatus.completed) return;
      // 延到本帧末尾（D 100% 落屏之后）再回调，防止慢设备上延迟挂载主应用把最后一笔冻在 98%。
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _requestMountChild();
      });
    });
    if (_reduced) {
      _entry.value = 1;
      _write.value = 1;
      _exit.duration = const Duration(milliseconds: 240);
    }
    // 计时与入场动画都从开屏第一帧真正上屏之后开始：首帧要编译着色器、runApp 之后还有初始化，上屏可能比建好晚一两秒（模拟器调试包实测），
    // 从 initState 或建好那一帧起算的话，开屏一出现就已经满了 1.2 秒、紧接着溶解，入场动画也在上屏之前就走完了。
    (widget.shown ?? WidgetsBinding.instance.waitUntilFirstFrameRasterized).then((_) {
      if (!mounted || !_covered) return;
      if (_reduced) {
        _requestMountChild();
      } else {
        _entry.forward();
        _drift.forward();
        if (widget.startWriteAfter <= Duration.zero) {
          _write.forward();
        } else {
          _timers.add(Timer(widget.startWriteAfter, _write.forward));
        }
      }
      _timers
        ..add(Timer(_reduced ? PaintingSplash.reducedMinimum : widget.minimumDelay, () {
          _minimumPassed = true;
          if (_settled) _leave();
        }))
        ..add(Timer(PaintingSplash.longest, _onLongestTimeout));
    });
    widget.ready.then((_) {
      if (!mounted) return;
      _readyDone = true;
      _waitingLong = false;
      if (_pendingLeave) {
        _pendingLeave = false;
        _leave();
        return;
      }
      if (widget.settleDelay <= Duration.zero) {
        _settled = true;
        if (_minimumPassed) _leave();
      } else {
        _timers.add(Timer(widget.settleDelay, () {
          _settled = true;
          if (_minimumPassed) _leave();
        }));
      }
    }, onError: (Object error, StackTrace stack) {
      if (!mounted) return;
      _readyDone = true;
      _waitingLong = false;
      _pendingLeave = false;
      _leave();
    });
  }

  void _onUserTap() {
    _requestMountChild();
    if (_requiresReadyBeforeLeave && !_readyDone) {
      // 启动后半段初始化仍在收尾：先通知挂载，待就绪即刻溶解，避免露出空白占位。
      _pendingLeave = true;
      return;
    }
    _leave();
  }

  // 溶解进应用：只走一次；先把下面的应用放出来画一帧，这一帧画完再开始溶解，途中手指已能点到下面的页面。
  // 走完从树上拿掉（子树位置不变，下面的应用不重建）。
  void _leave() {
    _pendingLeave = false;
    _requestMountChild();
    for (final timer in _timers) {
      timer.cancel();
    }
    if (!mounted || !_covered) return;
    setState(() => _covered = false);
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _exit.forward().whenCompleteOrCancel(() {
        if (mounted) {
          _drift.stop();
          setState(() => _gone = true);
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

  ui.Shader _maskFor(Rect rect) {
    if (_fadeShader case (final cachedRect, final shader) when cachedRect == rect) return shader;
    final shader = _fadeMask.createShader(rect);
    _fadeShader = (rect, shader);
    return shader;
  }

  @override
  void dispose() {
    for (final timer in _timers) {
      timer.cancel();
    }
    _entry.dispose();
    _write.dispose();
    _drift.dispose();
    _exit.removeListener(_notifyReveal);
    _exit.dispose();
    super.dispose();
  }

  // 应用在下面照常启动（开屏不透明时不画、动画不走）；开屏这层自带 MediaQuery 与文字方向（它在应用的 MaterialApp 之外）。
  // 两层包装溶解完也留着，下面的应用在树上的位置一直不变、不重建。
  @override
  Widget build(BuildContext context) => Stack(textDirection: TextDirection.ltr, children: [
    TickerMode(enabled: !_covered, child: Offstage(offstage: _covered, child: RepaintBoundary(child: widget.child))),
    if (!_gone)
      Positioned.fill(
        child: MediaQuery.fromView(
          view: View.of(context),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: IgnorePointer(ignoring: _exit.status != AnimationStatus.dismissed, child: Builder(builder: _splash)),
          ),
        ),
      ),
  ]);

  Widget _splash(BuildContext context) {
    final media = MediaQuery.of(context);
    final screen = media.size;
    final painting = widget.painting;
    final sky = Color(painting.sky);
    final ink = _inkOn(painting);
    final height = _paintingHeight(painting, screen);
    final focus = painting.focus * 2 - 1;
    // 画作按 cover 铺进「屏宽 × height」时左右边缘在屏幕上的位置（换成 Alignment 的 -1 到 1），天空的分段色按同样的位置铺，和画作顶边逐段对上。
    final shown = math.max(screen.width, height * painting.aspect);
    final left = -(shown - screen.width) * painting.focus;
    final from = left / screen.width * 2 - 1, to = (left + shown) / screen.width * 2 - 1;
    final top = (screen.height - height) / screen.height * 2 - 1;
    final reduced = _reduced;
    // 签名宽约屏宽的八成（宽屏不超过 360），高按字形比例。
    final signatureWidth = math.min(screen.width * .8, 360.0);
    final signatureBounds = SplashSignature.shared.bounds;
    final signatureHeight = signatureWidth * signatureBounds.height / signatureBounds.width;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        statusBarIconBrightness: ink.icons,
        statusBarBrightness: ink.icons == Brightness.dark ? Brightness.light : Brightness.dark,
      ),
      child: Semantics(
        container: true,
        button: true,
        label: '开屏画作《${painting.title}》，轻点进入应用',
        onTap: _onUserTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _onUserTap,
          child: ExcludeSemantics(
            child: AnimatedBuilder(
              animation: Listenable.merge([_entry, _drift, _exit]),
              child: RepaintBoundary(
                child: Stack(fit: StackFit.expand, children: [
                  // 天空：画作顶边那条按分段色横向铺开，往上渐变到屏幕顶端的 sky 色。
                  DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment(from, 0), end: Alignment(to, 0), colors: [for (final color in painting.horizon) Color(color)]))),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment(0, top), colors: [sky, sky, sky.withValues(alpha: 0)], stops: const [0, .3, 1]),
                    ),
                  ),
                ]),
              ),
              builder: (context, skyBackdrop) {
                final rise = Curves.easeOutCubic.transform((_entry.value / .78).clamp(0.0, 1.0));
                final leave = Curves.easeOutCubic.transform(_exit.value);
                final zoom = reduced ? 1.0 : 1 + .05 * (1 - rise) + .035 * _drift.value + .02 * leave;
                return Opacity(
                  opacity: 1 - leave,
                  child: Stack(fit: StackFit.expand, children: [
                    skyBackdrop!,
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: height,
                      child: Transform.translate(
                        offset: Offset(0, reduced ? 0 : 28 * (1 - rise)),
                        // 顶边三成按缓动曲线渐隐，融进天空（见 _fadeMask）；入场淡入直接乘进画笔透明度，省去写 S 期间每帧第二层整屏 Opacity saveLayer。
                        child: ShaderMask(
                          blendMode: BlendMode.dstIn,
                          shaderCallback: _maskFor,
                          child: _ZoomedArt(image: widget.image, zoom: zoom, focus: focus, opacity: rise),
                        ),
                      ),
                    ),
                    // 应用名一笔写出，写在天空里约四成高的地方；离开时随整层淡出、略微上浮。
                    // 单独挂在 RepaintBoundary 与 _write 监听内，2.5 秒连续笔迹期间不重绘底层画作与 ShaderMask。
                    Positioned(
                      left: 0,
                      right: 0,
                      top: media.padding.top + (screen.height - height - media.padding.top) * .4 - signatureHeight / 2,
                      child: Center(
                        child: Transform.translate(
                          offset: Offset(0, reduced ? 0 : -8 * leave),
                          child: RepaintBoundary(
                            child: AnimatedBuilder(
                              animation: _write,
                              builder: (context, _) => CustomPaint(
                                size: Size(signatureWidth, signatureHeight),
                                painter: SplashSignaturePainter(progress: _write.value, ink: ink.ink),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_waitingLong && !_readyDone)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: media.padding.bottom + CampusGap.section,
                        child: Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: .36),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const CampusLoader(size: CampusFontSize.body, color: Colors.white),
                                  const SizedBox(width: CampusGap.small),
                                  Text(
                                    '正在准备…',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: CampusFontSize.secondary,
                                      decoration: TextDecoration.none,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ]),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

// 画作顶边的渐隐：透明度按缓动曲线从顶边到三成高走完，线性渐隐的起止处看得出一道边。
final _fadeMask = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [for (var step = 0; step <= 8; step++) Colors.black.withValues(alpha: Curves.easeInOut.transform(step / 8))],
  stops: [for (var step = 0; step <= 8; step++) .3 * step / 8],
);

// 画作按 cover 铺满自己的框，推近时只缩小原图的取样区域（以横向 focus、底边为锚），画的范围始终就是这个框：
// 不让放大的图超出框再靠裁剪去掉（Impeller 上超出的部分会在框外漏出一行像素，星月夜顶边上方一条亮线）。
class _ZoomedArt extends StatefulWidget {
  const _ZoomedArt({required this.image, required this.zoom, required this.focus, this.opacity = 1});
  final ImageProvider image;
  final double zoom;
  final double focus;
  final double opacity;

  @override
  State<_ZoomedArt> createState() => _ZoomedArtState();
}

class _ZoomedArtState extends State<_ZoomedArt> {
  ImageStream? _stream;
  ImageInfo? _info;
  late final _listener = ImageStreamListener((info, _) {
    if (!mounted) return info.dispose();
    setState(() {
      _info?.dispose();
      _info = info;
    });
  });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(_ZoomedArt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image) _resolve();
  }

  void _resolve() {
    final stream = widget.image.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = stream..addListener(_listener);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _info?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.infinite,
    painter: _ZoomedArtPainter(image: _info?.image, zoom: widget.zoom, focus: widget.focus, opacity: widget.opacity),
  );
}

class _ZoomedArtPainter extends CustomPainter {
  _ZoomedArtPainter({required this.image, required this.zoom, required this.focus, required this.opacity});
  final ui.Image? image;
  final double zoom;
  final double focus;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final image = this.image;
    final alpha = opacity.clamp(0.0, 1.0);
    if (image == null || size.isEmpty || alpha <= 0) return;
    final whole = Offset.zero & Size(image.width.toDouble(), image.height.toDouble());
    final cover = Alignment(focus, 1).inscribe(applyBoxFit(BoxFit.cover, whole.size, size).source, whole);
    final width = cover.width / zoom, height = cover.height / zoom;
    final source = Rect.fromLTWH(cover.left + (cover.width - width) * (focus + 1) / 2, cover.bottom - height, width, height);
    final paint = Paint()..filterQuality = FilterQuality.medium;
    if (alpha < 1) paint.color = Color.fromRGBO(255, 255, 255, alpha);
    canvas.drawImageRect(image, source, Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(_ZoomedArtPainter oldDelegate) =>
      oldDelegate.image != image || oldDelegate.zoom != zoom || oldDelegate.focus != focus || oldDelegate.opacity != opacity;
}
