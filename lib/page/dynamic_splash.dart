import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/limited_splash.dart';
import 'package:superxd/page/painting_splash.dart';
import 'package:superxd/page/splash_signature.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/glass_panel.dart';

// 可注入视频构造器：默认走原生 asset 视频解码器（纯画面无音轨且 mixWithOthers: true，不打断后台音乐），测试可注入替身。
typedef DynamicSplashVideoBuilder = VideoPlayerController Function(String asset);

// 预解码静态关键帧海报：供减弱动画模式、极慢解码首帧兜底与「开屏画作」限时卡片复用。
ImageProvider dynamicSplashPosterImage(LimitedSplash splash, Size screen, double devicePixelRatio) {
  final width = (screen.width * 1.2 * devicePixelRatio).round();
  return ResizeImage.resizeIfNeeded(math.min(math.max(width, 320), splash.width), null, ExactAssetImage(splash.posterAsset));
}

// [人工决策-2026-12-15 23:15:00] 「穹境画卷」限时动态开屏（SuperXD Spring 2.0 首发 7 天限定）：
// 1) 以 #141A22 极夜冰蓝天幕对齐三端原生启动窗消除黑闪；按视频稳态顶/底 6 段中位采样色铺展上下天幕并配三次缓动双边羽化遮罩（顶部 16%、底部 93–100% 避开「她所眷爱的世界」书法字），彻底消除 16:9 横屏视频在竖屏上的黑边与裁字；
// 2) 全屏叠 120fps 轻量 GPU 落雪星尘粒子层与开场同步极光光晕，把 30fps 视频与整块高刷屏幕融为同一雪境；
// 3) 上方极夜天幕以冰银→暖金微光墨色一笔写出 SuperXD 签名并浮现 SPRING 副标，右上角毛玻璃环形进度「跳过」胶囊与轻点任意处均可秒进；
// 4) 保持 Offstage + TickerMode 隔离下层主应用与 onRevealProgress 1:1 联动原生底栏淡入；减弱动画或解码异常时自动无感回退静态高清关键帧。
class DynamicSplash extends StatefulWidget {
  const DynamicSplash({
    super.key,
    required this.splash,
    required this.poster,
    required this.ready,
    required this.child,
    this.shown,
    this.onGone,
    this.onRevealProgress,
    this.onReadyToMountChild,
    this.startWriteAfter = const Duration(milliseconds: 120),
    this.waitForReadyOnTap = false,
    this.replayMode = false,
    this.videoBuilder,
  });

  final LimitedSplash splash;
  final ImageProvider poster;
  final Future<void> ready;
  final Widget child;
  final Future<void>? shown;
  final VoidCallback? onGone;
  final ValueChanged<double>? onRevealProgress;
  final VoidCallback? onReadyToMountChild;
  final Duration startWriteAfter;
  final bool waitForReadyOnTap;
  // 为真时用于「关于 › 开屏画作」内重温：右上角显示「关闭」，不挂载下层应用。
  final bool replayMode;
  final DynamicSplashVideoBuilder? videoBuilder;

  static const reducedDuration = Duration(milliseconds: 1800);
  // 自然播完走 760ms 电影级双向缓动溶解，点跳过走 480ms 利落过渡。
  static const exitDuration = Duration(milliseconds: 760);
  static const quickExitDuration = Duration(milliseconds: 480);
  // 在视频进入末尾纯黑前 1.2s 画面仍明亮时启动跨层溶解，消除先黑屏再硬切的无过渡感。
  static const naturalExitLead = Duration(milliseconds: 1200);
  static const fallbackTimeout = Duration(milliseconds: 1400);
  static const longest = Duration(seconds: 9);

  @override
  State<DynamicSplash> createState() => _DynamicSplashState();
}

class _DynamicSplashState extends State<DynamicSplash> with TickerProviderStateMixin {
  // 整体时间轴：驱动 120fps 落雪粒子、开场极光光晕、环形跳过进度与静态回退推近。
  late final _timeline = AnimationController(vsync: this, duration: widget.splash.duration);
  // 视频/海报首帧柔和显影（消除从系统启动窗切入首帧亮闪的生硬跳变）。
  late final _mediaReveal = AnimationController(vsync: this, duration: const Duration(milliseconds: 360));
  // SuperXD 签名一笔书写（1.6s）与收笔后的 SPRING 副标浮现。
  late final _write = AnimationController(vsync: this, duration: PaintingSplash.writing);
  late final _badge = AnimationController(vsync: this, duration: const Duration(milliseconds: 420));
  // 右上角毛玻璃「跳过」胶囊入场。
  late final _skipReveal = AnimationController(vsync: this, duration: const Duration(milliseconds: 320));
  // 溶解退场（与 PaintingSplash 同款首帧防吞帧 Vsync）。
  late final _exit = AnimationController(
    vsync: CampusFirstFrameVsync(this, guardOnstageFrames: 4),
    duration: DynamicSplash.exitDuration,
  );
  late final _exitCurve = CurvedAnimation(parent: _exit, curve: Curves.easeInOutCubic);
  late final _exitOpacity = Tween<double>(begin: 1.0, end: 0.0).animate(_exitCurve);

  final _timers = <Timer>[];
  VideoPlayerController? _video;
  bool _videoReady = false;
  bool _videoFallback = false;
  bool _stageStarted = false;
  bool _durationPassed = false;
  bool _readyDone = false;
  bool _waitingLong = false;
  bool _mountChildNotified = false;
  bool _pendingLeave = false;
  bool _pendingQuick = false;
  bool _covered = true;
  bool _gone = false;
  double _lastReveal = 0.0;
  (Rect, ui.Shader)? _featherShader;

  final _reduced = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations ||
      WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion;

  bool get _requiresReadyBeforeLeave => !widget.replayMode && (widget.waitForReadyOnTap || widget.onReadyToMountChild != null);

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
    final progress = Curves.easeInOutCubic.transform(_exit.value);
    if (progress != _lastReveal) {
      _lastReveal = progress;
      widget.onRevealProgress?.call(progress);
    }
  }

  Duration _exitLeadFor(Duration total) {
    if (total <= const Duration(milliseconds: 2600)) return const Duration(milliseconds: 120);
    return DynamicSplash.naturalExitLead;
  }

  double _triggerFraction() {
    final total = widget.splash.duration;
    if (total <= Duration.zero) return 1.0;
    return ((total - _exitLeadFor(total)).inMilliseconds / total.inMilliseconds).clamp(.55, 1.0);
  }

  void _onTimelineTick() {
    if (!mounted || !_covered || _durationPassed) return;
    if (widget.splash.duration <= Duration.zero) return;
    if (_timeline.value >= _triggerFraction()) {
      _durationPassed = true;
      if (_readyDone || widget.replayMode) _leave();
    }
  }

  @override
  void initState() {
    super.initState();
    _exit.addListener(_notifyReveal);
    _timeline.addListener(_onTimelineTick);
    _write.addStatusListener((status) {
      if (_reduced || status != AnimationStatus.completed) return;
      _badge.forward();
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _requestMountChild();
      });
    });
    _timeline.addStatusListener((status) {
      if (status != AnimationStatus.completed || !mounted || !_covered) return;
      _durationPassed = true;
      if (_readyDone || widget.replayMode) _leave();
    });

    if (_reduced) {
      _videoFallback = true;
      _mediaReveal.value = 1;
      _write.value = 1;
      _badge.value = 1;
      _skipReveal.value = 1;
      _exit.duration = const Duration(milliseconds: 240);
    } else {
      unawaited(_prepareVideo());
    }

    (widget.shown ?? WidgetsBinding.instance.waitUntilFirstFrameRasterized).then((_) {
      if (!mounted || !_covered) return;
      _stageStarted = true;
      if (_reduced) {
        _requestMountChild();
        _timers.add(Timer(DynamicSplash.reducedDuration, () {
          _durationPassed = true;
          if (_readyDone || widget.replayMode) _leave();
        }));
      } else {
        _timeline.forward();
        if (widget.startWriteAfter <= Duration.zero) {
          _write.forward();
        } else {
          _timers.add(Timer(widget.startWriteAfter, () {
            if (mounted && _covered) _write.forward();
          }));
        }
        _timers.add(Timer(const Duration(milliseconds: 480), () {
          if (mounted && _covered) _skipReveal.forward();
        }));
        if (_videoReady) {
          _startVideoPlayback();
        } else if (_videoFallback) {
          _mediaReveal.forward();
        } else {
          // 若极慢机型 1.4 秒仍未吐出首帧视频，平滑切换至高清静态关键帧，绝不留黑屏。
          _timers.add(Timer(DynamicSplash.fallbackTimeout, () {
            if (!mounted || !_covered || _videoReady) return;
            setState(() => _videoFallback = true);
            _mediaReveal.forward();
          }));
        }
      }
      if (!widget.replayMode) {
        _timers.add(Timer(DynamicSplash.longest, _onLongestTimeout));
      }
    });

    if (widget.replayMode) {
      _readyDone = true;
    } else {
      widget.ready.then((_) {
        if (!mounted) return;
        _readyDone = true;
        _waitingLong = false;
        if (_pendingLeave || _durationPassed) {
          final quick = _pendingQuick;
          _pendingLeave = false;
          _pendingQuick = false;
          _leave(quick: quick);
        }
      }, onError: (Object error, StackTrace stack) {
        if (!mounted) return;
        _readyDone = true;
        _waitingLong = false;
        _pendingLeave = false;
        _leave();
      });
    }
  }

  Future<void> _prepareVideo() async {
    await Future<void>.value();
    if (!mounted || !_covered) return;
    VideoPlayerController? controller;
    try {
      controller = widget.videoBuilder != null
          ? widget.videoBuilder!(widget.splash.videoAsset)
          : VideoPlayerController.asset(
              widget.splash.videoAsset,
              videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
            );
      await controller.initialize();
      await controller.setLooping(false);
      await controller.setVolume(0);
      if (!mounted || !_covered) {
        await controller.dispose();
        return;
      }
      controller.addListener(_onVideoTick);
      setState(() {
        _video = controller;
        _videoReady = true;
        _videoFallback = false;
      });
      if (_stageStarted) {
        _startVideoPlayback();
      }
    } catch (error, stack) {
      campusLog('[DynamicSplash] action=video_fallback errorType=${error.runtimeType}\n$stack');
      if (controller != null) {
        unawaited(controller.dispose());
      }
      if (!mounted) return;
      setState(() => _videoFallback = true);
      if (_stageStarted && _mediaReveal.status == AnimationStatus.dismissed) {
        _mediaReveal.forward();
      }
    }
  }

  void _startVideoPlayback() {
    final controller = _video;
    if (controller == null || !_videoReady || !_covered) return;
    unawaited(controller.play().catchError((Object error, StackTrace stack) {
      campusLog('[DynamicSplash] action=video_play errorType=${error.runtimeType}\n$stack');
      if (mounted && _covered) {
        setState(() => _videoFallback = true);
      }
    }));
    if (_mediaReveal.status == AnimationStatus.dismissed) {
      _mediaReveal.forward();
    }
  }

  void _onVideoTick() {
    final controller = _video;
    if (controller == null || !mounted || !_covered) return;
    final value = controller.value;
    if (value.hasError) {
      campusLog('[DynamicSplash] action=video_error');
      setState(() => _videoFallback = true);
      return;
    }
    final duration = value.duration;
    if (duration > Duration.zero && value.position >= duration - _exitLeadFor(duration)) {
      _durationPassed = true;
      if (_readyDone || widget.replayMode) _leave();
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

  void _onUserTap() {
    _requestMountChild();
    if (_requiresReadyBeforeLeave && !_readyDone) {
      _pendingLeave = true;
      _pendingQuick = true;
      return;
    }
    _leave(quick: true);
  }

  void _releaseVideo() {
    final controller = _video;
    _video = null;
    if (controller != null) {
      controller.removeListener(_onVideoTick);
      unawaited(controller.dispose());
    }
  }

  void _leave({bool quick = false}) {
    _pendingLeave = false;
    _requestMountChild();
    for (final timer in _timers) {
      timer.cancel();
    }
    if (!mounted || !_covered) return;
    // 退场期间不立刻暂停视频，让视频尾段自然淡出与开屏跨层溶解同步融合，彻底消除先静止/黑屏再突兀切换的断层感。
    _exit.duration = _reduced
        ? const Duration(milliseconds: 240)
        : (quick ? DynamicSplash.quickExitDuration : DynamicSplash.exitDuration);
    setState(() => _covered = false);
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _exit.forward().whenCompleteOrCancel(() {
        _releaseVideo();
        if (mounted) {
          _timeline.stop();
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

  ui.Shader _featherMaskFor(Rect rect) {
    if (_featherShader case (final cachedRect, final shader) when cachedRect == rect) return shader;
    final shader = _stageFeatherMask.createShader(rect);
    _featherShader = (rect, shader);
    return shader;
  }

  @override
  void dispose() {
    for (final timer in _timers) {
      timer.cancel();
    }
    _releaseVideo();
    _timeline.removeListener(_onTimelineTick);
    _timeline.dispose();
    _mediaReveal.dispose();
    _write.dispose();
    _badge.dispose();
    _skipReveal.dispose();
    _exit.removeListener(_notifyReveal);
    _exitCurve.dispose();
    _exit.dispose();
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
                // 主应用随开屏溶解从 0.972 轻盈浮现至 1.000；常驻 Transform 在退场完成后回单位阵零额外图层且绝不重建子树。
                final scale = _reduced || _gone || _covered || _exit.value >= 1
                    ? 1.0
                    : .972 + .028 * Curves.easeOutCubic.transform(_exit.value);
                return Transform(
                  alignment: Alignment.center,
                  transform: scale == 1.0 ? Matrix4.identity() : Matrix4.diagonal3Values(scale, scale, 1.0),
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
    final screen = media.size;
    final splash = widget.splash;
    final skyTop = Color(splash.skyTop);
    final abyssBottom = Color(splash.abyssBottom);
    final topHorizon = [for (final c in splash.topHorizon) Color(c)];
    final bottomHorizon = [for (final c in splash.bottomHorizon) Color(c)];
    final ink = (Color(splash.inkStart), Color(splash.inkEnd));

    // 宽幅画卷尺寸：竖屏放大至 1.22× 既让群像更具电影压迫感，又保留 82% 横幅完整展示「她所眷爱的世界」七字；宽屏/平板按高封顶 64%。
    final baseHeight = screen.width / splash.aspect;
    final isPortrait = screen.height >= screen.width;
    final stageHeight = isPortrait
        ? (baseHeight * 1.22).clamp(screen.height * .36, screen.height * .58)
        : (screen.height * .64).clamp(240.0, screen.height * .72);
    final stageWidth = isPortrait ? screen.width : math.min(screen.width, stageHeight * splash.aspect);
    // 黄金偏下构图：上方极夜留给 SuperXD Spring 签名，核心视频落于视觉重心偏下，下方深海冰蓝轻盈承托。
    final upperBudget = math.max(media.padding.top + 118.0, (screen.height - stageHeight) * .60);
    final stageTop = upperBudget
        .clamp(media.padding.top + 92.0, math.max(media.padding.top + 92.0, screen.height - stageHeight - media.padding.bottom - 28.0))
        .toDouble();
    final stageBottom = stageTop + stageHeight;

    final signatureWidth = math.min(screen.width * .68, 300.0);
    final signatureBounds = SplashSignature.shared.bounds;
    final signatureHeight = signatureWidth * signatureBounds.height / signatureBounds.width;
    final skyBandCenter = media.padding.top + (stageTop - media.padding.top) * .52;
    final signatureTop = (skyBandCenter - signatureHeight * .62)
        .clamp(media.padding.top + CampusGap.large, math.max(media.padding.top + CampusGap.large, stageTop - signatureHeight - CampusGap.section))
        .toDouble();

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
                // 层 0：全屏极夜冰蓝与深海雪境无缝天幕（静态预绘，进出不重绘）。
                RepaintBoundary(
                  child: _CelestialBackdrop(
                    screen: screen,
                    stageTop: stageTop,
                    stageBottom: stageBottom,
                    skyTop: skyTop,
                    abyssBottom: abyssBottom,
                    topHorizon: topHorizon,
                    bottomHorizon: bottomHorizon,
                  ),
                ),
                // 层 0.5：同步开场极光脉冲光晕（呼应视频首帧冰金光瀑，让高光自然溢出至整块竖屏）。
                if (!_reduced)
                  RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: Listenable.merge([_mediaReveal, _timeline, _exit]),
                      builder: (context, _) {
                        final burstIn = Curves.easeOutCubic.transform(_mediaReveal.value);
                        final t = _timeline.value;
                        final leave = Curves.easeInOutCubic.transform(_exit.value);
                        // 开场 0–22% 柔和极光闪耀，中段轻盈呼吸，随跨层溶解柔和收束。
                        final openingFlash = t < .22 ? math.sin((t / .22) * math.pi) * .36 : 0.0;
                        final breath = (.14 + .04 * math.sin(t * math.pi * 2)) * (1 - leave);
                        final intensity = (burstIn * (breath + openingFlash)).clamp(0.0, .55);
                        if (intensity <= .005) return const SizedBox.shrink();
                        return CustomPaint(
                          size: screen,
                          painter: _AuroraBloomPainter(
                            centerY: (stageTop + stageBottom) * .48,
                            intensity: intensity,
                            iceColor: Color(splash.inkStart),
                            goldColor: Color(splash.inkEnd),
                          ),
                        );
                      },
                    ),
                  ),
                // 层 1：居中羽化宽幅动态视窗（退场时柔和推近 1.00 → 1.065 营造穿幕步入主应用的空间感）。
                Positioned(
                  left: (screen.width - stageWidth) / 2,
                  top: stageTop,
                  width: stageWidth,
                  height: stageHeight,
                  child: AnimatedBuilder(
                    animation: Listenable.merge([_mediaReveal, _timeline, _exit]),
                    builder: (context, _) {
                      final reveal = Curves.easeOutCubic.transform(_mediaReveal.value);
                      final leave = Curves.easeInOutCubic.transform(_exit.value);
                      final driftScale = _reduced ? 1.0 : 1.0 + .025 * _timeline.value;
                      final exitZoom = _reduced ? 1.0 : 1.0 + .065 * leave;
                      return Opacity(
                        opacity: reveal,
                        child: Transform(
                          alignment: Alignment.center,
                          transform: exitZoom == 1.0 ? Matrix4.identity() : Matrix4.diagonal3Values(exitZoom, exitZoom, 1.0),
                          child: ShaderMask(
                            blendMode: BlendMode.dstIn,
                            shaderCallback: _featherMaskFor,
                            child: _buildMediaContent(stageWidth, stageHeight, driftScale),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                // 层 2：全屏 120fps 实时漂浮冰晶与暖金光尘（随跨层溶解留驻最后一缕星芒轻拂进入主页）。
                if (!_reduced)
                  RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: Listenable.merge([_mediaReveal, _timeline, _exit]),
                      builder: (context, _) {
                        final t = _timeline.value;
                        final leave = Curves.easeInOutCubic.transform(_exit.value);
                        final fadeIn = Curves.easeOut.transform(_mediaReveal.value);
                        return CustomPaint(
                          size: screen,
                          painter: _FrostParticlesPainter(
                            progress: t,
                            opacity: fadeIn * (1 - leave * .85),
                            iceColor: Color(splash.inkStart),
                            goldColor: Color(splash.inkEnd),
                          ),
                        );
                      },
                    ),
                  ),
                // 层 3：极夜天幕中的 SuperXD 冰金签名与 S P R I N G 副标（退场时轻盈上浮 -18dp 并先行淡出）。
                Positioned(
                  left: 0,
                  right: 0,
                  top: signatureTop,
                  child: AnimatedBuilder(
                    animation: _exit,
                    builder: (context, child) {
                      final leave = Curves.easeInOutCubic.transform(_exit.value);
                      return Opacity(
                        opacity: (1 - leave * 1.25).clamp(0.0, 1.0),
                        child: Transform.translate(
                          offset: Offset(0, _reduced ? 0 : -18 * leave),
                          child: child,
                        ),
                      );
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        RepaintBoundary(
                          child: AnimatedBuilder(
                            animation: _write,
                            builder: (context, _) => CustomPaint(
                              size: Size(signatureWidth, signatureHeight),
                              painter: SplashSignaturePainter(progress: _write.value, ink: ink, glow: true),
                            ),
                          ),
                        ),
                        const SizedBox(height: CampusGap.small),
                        AnimatedBuilder(
                          animation: _badge,
                          builder: (context, child) {
                            final v = Curves.easeOutCubic.transform(_badge.value);
                            return Opacity(
                              opacity: v,
                              child: Transform.translate(offset: Offset(0, _reduced ? 0 : 6 * (1 - v)), child: child),
                            );
                          },
                          child: _SpringSubtitle(label: splash.badgeLabel, ink: ink),
                        ),
                      ],
                    ),
                  ),
                ),
                // 层 4：右上角毛玻璃环形进度「跳过 / 关闭」胶囊（≥48dp 舒适触区）。
                Positioned(
                  top: media.padding.top + CampusGap.small,
                  right: media.padding.right + CampusGap.large,
                  child: AnimatedBuilder(
                    animation: Listenable.merge([_skipReveal, _timeline]),
                    builder: (context, _) {
                      final shownOpacity = Curves.easeOut.transform(_skipReveal.value);
                      if (shownOpacity <= .01) return const SizedBox.shrink();
                      return Opacity(
                        opacity: shownOpacity,
                        child: _SkipPill(
                          label: widget.replayMode ? '关闭' : '跳过',
                          progress: _reduced ? 1.0 : (_timeline.value / _triggerFraction()).clamp(0.0, 1.0),
                          accent: Color(splash.inkStart),
                          onTap: _onUserTap,
                        ),
                      );
                    },
                  ),
                ),
                // 极慢设备阶段 B 尚未就绪时的底部轻提示（与 PaintingSplash 一致）。
                if (_waitingLong && !_readyDone)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: media.padding.bottom + CampusGap.section,
                    child: Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .42),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const CampusLoader(size: CampusFontSize.body, color: Colors.white),
                              const SizedBox(width: CampusGap.small),
                              const Text(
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
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMediaContent(double stageWidth, double stageHeight, double driftScale) {
    final controller = _video;
    if (_videoReady && !_videoFallback && controller != null && controller.value.isInitialized) {
      final size = controller.value.size;
      final videoWidth = size.width > 0 ? size.width : widget.splash.width.toDouble();
      final videoHeight = size.height > 0 ? size.height : widget.splash.height.toDouble();
      return ClipRect(
        child: FittedBox(
          fit: BoxFit.cover,
          alignment: Alignment.center,
          child: SizedBox(width: videoWidth, height: videoHeight, child: VideoPlayer(controller)),
        ),
      );
    }
    if (_videoFallback) {
      return ClipRect(
        child: Transform.scale(
          scale: driftScale,
          child: Image(
            image: widget.poster,
            width: stageWidth,
            height: stageHeight,
            fit: BoxFit.cover,
            alignment: Alignment.center,
            filterQuality: FilterQuality.medium,
            excludeFromSemantics: true,
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }
}

// 顶边 0–16% 三次缓动羽化融进冰蓝极夜；底边 93–100% 轻羽化落入深海冰蓝，完全避开 77–94% 处的「她所眷爱的世界」书法字。
final _stageFeatherMask = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [
    for (var step = 0; step <= 6; step++) Colors.black.withValues(alpha: Curves.easeInOut.transform(step / 6)),
    Colors.black,
    for (var step = 1; step <= 4; step++) Colors.black.withValues(alpha: 1 - Curves.easeInOut.transform(step / 4)),
  ],
  stops: [
    for (var step = 0; step <= 6; step++) .16 * step / 6,
    .93,
    for (var step = 1; step <= 4; step++) .93 + .07 * step / 4,
  ],
);

class _CelestialBackdrop extends StatelessWidget {
  const _CelestialBackdrop({
    required this.screen,
    required this.stageTop,
    required this.stageBottom,
    required this.skyTop,
    required this.abyssBottom,
    required this.topHorizon,
    required this.bottomHorizon,
  });

  final Size screen;
  final double stageTop;
  final double stageBottom;
  final Color skyTop;
  final Color abyssBottom;
  final List<Color> topHorizon;
  final List<Color> bottomHorizon;

  @override
  Widget build(BuildContext context) {
    final topStop = (stageTop / screen.height).clamp(.15, .6);
    final bottomStop = (stageBottom / screen.height).clamp(topStop + .1, .95);
    return Stack(fit: StackFit.expand, children: [
      ColoredBox(color: skyTop),
      // 上半极夜冰蓝：由视频顶边 6 段采样色自然延伸至羽化区深处，向上渐隐入 #141A22。
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: stageTop + (stageBottom - stageTop) * .34,
        child: Stack(fit: StackFit.expand, children: [
          DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(colors: topHorizon))),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  skyTop,
                  skyTop.withValues(alpha: .94),
                  const Color(0xFF192B44).withValues(alpha: .56),
                  skyTop.withValues(alpha: 0),
                ],
                stops: const [0, .22, .62, 1],
              ),
            ),
          ),
        ]),
      ),
      // 下半深海冰蓝：由视频底边 6 段采样色向下渐隐入极深午夜蓝。
      Positioned(
        left: 0,
        right: 0,
        top: math.max(0, stageBottom - 36),
        bottom: 0,
        child: Stack(fit: StackFit.expand, children: [
          DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(colors: bottomHorizon))),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [abyssBottom.withValues(alpha: 0), abyssBottom.withValues(alpha: .72), abyssBottom],
                stops: const [0, .48, 1],
              ),
            ),
          ),
        ]),
      ),
      // 背后极轻纵贯暗角，保证视频加载首帧与羽化衔接处丝滑无断层。
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [skyTop.withValues(alpha: 0), const Color(0xFF101D33).withValues(alpha: .42), abyssBottom.withValues(alpha: 0)],
            stops: [topStop, (topStop + bottomStop) / 2, bottomStop],
          ),
        ),
      ),
    ]);
  }
}

class _AuroraBloomPainter extends CustomPainter {
  const _AuroraBloomPainter({required this.centerY, required this.intensity, required this.iceColor, required this.goldColor});
  final double centerY;
  final double intensity;
  final Color iceColor;
  final Color goldColor;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = math.max(size.width, size.height) * .62;
    final center = Offset(size.width * .46, centerY);
    final rect = Rect.fromCircle(center: center, radius: radius);
    final shader = ui.Gradient.radial(
      center,
      radius,
      [goldColor.withValues(alpha: intensity * .55), iceColor.withValues(alpha: intensity * .42), iceColor.withValues(alpha: 0)],
      const [0.0, 0.44, 1.0],
    );
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader..blendMode = BlendMode.plus);
    final upperCenter = Offset(size.width * .32, centerY * .45);
    final upperRadius = size.width * .72;
    final upperShader = ui.Gradient.radial(
      upperCenter,
      upperRadius,
      [iceColor.withValues(alpha: intensity * .28), iceColor.withValues(alpha: 0)],
      const [0.0, 1.0],
    );
    canvas.drawRect(rect.intersect(Offset.zero & size), Paint()..shader = upperShader..blendMode = BlendMode.plus);
  }

  @override
  bool shouldRepaint(_AuroraBloomPainter oldDelegate) =>
      oldDelegate.centerY != centerY || oldDelegate.intensity != intensity || oldDelegate.iceColor != iceColor || oldDelegate.goldColor != goldColor;
}

class _FrostSeed {
  const _FrostSeed(this.x, this.y, this.radius, this.speedY, this.driftX, this.phase, this.gold, this.star);
  final double x;
  final double y;
  final double radius;
  final double speedY;
  final double driftX;
  final double phase;
  final bool gold;
  final bool star;
}

final List<_FrostSeed> _frostSeeds = () {
  final rng = math.Random(20261216);
  return List.generate(34, (index) {
    final gold = index % 3 == 0;
    final star = index % 6 == 0;
    return _FrostSeed(
      rng.nextDouble(),
      rng.nextDouble(),
      star ? 1.4 + rng.nextDouble() * 1.1 : (gold ? .9 + rng.nextDouble() * 1.1 : .8 + rng.nextDouble() * 1.5),
      .08 + rng.nextDouble() * .16,
      (rng.nextDouble() - .35) * .08,
      rng.nextDouble() * math.pi * 2,
      gold,
      star,
    );
  });
}();

class _FrostParticlesPainter extends CustomPainter {
  const _FrostParticlesPainter({required this.progress, required this.opacity, required this.iceColor, required this.goldColor});
  final double progress;
  final double opacity;
  final Color iceColor;
  final Color goldColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= .01 || size.isEmpty) return;
    final paint = Paint()..style = PaintingStyle.fill;
    final rayPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (final seed in _frostSeeds) {
      final yNorm = (seed.y + progress * seed.speedY) % 1.0;
      final sway = math.sin(progress * math.pi * 3.2 + seed.phase) * .022;
      final xNorm = (seed.x + progress * seed.driftX + sway) % 1.0;
      final twinkle = .42 + .58 * math.sin(progress * math.pi * 4.5 + seed.phase).abs();
      final alpha = (opacity * twinkle * (seed.gold ? .82 : .68)).clamp(0.0, 1.0);
      final center = Offset(xNorm * size.width, yNorm * size.height);
      final base = seed.gold ? goldColor : iceColor;
      // 三层柔光焦外散景：外圈极淡星晕 + 中圈柔光 + 中心亮核。
      paint.color = base.withValues(alpha: alpha * .07);
      canvas.drawCircle(center, seed.radius * 4.2, paint);
      paint.color = base.withValues(alpha: alpha * .18);
      canvas.drawCircle(center, seed.radius * 2.2, paint);
      paint.color = base.withValues(alpha: alpha);
      canvas.drawCircle(center, seed.radius, paint);
      if (seed.star) {
        final arm = seed.radius * 3.6 * (.7 + .3 * twinkle);
        rayPaint
          ..strokeWidth = .9
          ..color = base.withValues(alpha: alpha * .65);
        canvas.drawLine(Offset(center.dx - arm, center.dy), Offset(center.dx + arm, center.dy), rayPaint);
        canvas.drawLine(Offset(center.dx, center.dy - arm), Offset(center.dx, center.dy + arm), rayPaint);
      }
    }
  }

  @override
  bool shouldRepaint(_FrostParticlesPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.opacity != opacity;
}

class _SpringSubtitle extends StatelessWidget {
  const _SpringSubtitle({required this.label, required this.ink});
  final String label;
  final (Color, Color) ink;

  @override
  Widget build(BuildContext context) {
    final lineColor = ink.$1.withValues(alpha: .34);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 22, height: 1, decoration: BoxDecoration(gradient: LinearGradient(colors: [lineColor.withValues(alpha: 0), lineColor]))),
        const SizedBox(width: CampusGap.medium),
        Text(
          label,
          style: TextStyle(
            color: ink.$2.withValues(alpha: .88),
            fontSize: CampusFontSize.secondary,
            fontWeight: FontWeight.w500,
            letterSpacing: 5.5,
            decoration: TextDecoration.none,
            height: 1.2,
          ),
        ),
        const SizedBox(width: CampusGap.medium),
        Container(width: 22, height: 1, decoration: BoxDecoration(gradient: LinearGradient(colors: [lineColor, lineColor.withValues(alpha: 0)]))),
      ],
    );
  }
}

class _SkipPill extends StatelessWidget {
  const _SkipPill({required this.label, required this.progress, required this.accent, required this.onTap});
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

// 供「关于 › 开屏画作」内重温限时动态开屏的全屏浮层路由：登记 campusOverlayDepth 暂停底栏与云雾动效，播完或点按优雅淡出返回。
class DynamicSplashReplayRoute extends PopupRoute<void> with CampusOverlayDepthRoute<void> {
  DynamicSplashReplayRoute({required this.splash, this.videoBuilder});

  final LimitedSplash splash;
  final DynamicSplashVideoBuilder? videoBuilder;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => false;
  @override
  String? get barrierLabel => null;
  @override
  Duration get transitionDuration => const Duration(milliseconds: 220);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 220);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    final media = MediaQuery.of(context);
    final poster = dynamicSplashPosterImage(splash, media.size, media.devicePixelRatio);
    return FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
      child: DynamicSplash(
        splash: splash,
        poster: poster,
        ready: Future<void>.value(),
        shown: Future<void>.value(),
        replayMode: true,
        videoBuilder: videoBuilder,
        onGone: () {
          if (isActive && navigator != null) {
            navigator!.removeRoute(this);
          }
        },
        child: const SizedBox.shrink(),
      ),
    );
  }
}
