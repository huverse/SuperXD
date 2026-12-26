import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import 'package:superxd/theme/campus_background.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_glass_blend.dart';
import 'package:superxd/theme/campus_glass_material.dart';
import 'package:superxd/theme/campus_glass_probe.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_light_glass.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/domain/campus_log.dart';

final campusGlassReady = ValueNotifier(false);

// 正在显示的弹窗层数；大于0时顶栏和底栏改实色，不让弹窗玻璃叠在栏玻璃上，也省下弹窗背后的玻璃渲染。
final campusOverlayDepth = ValueNotifier(0);

// 仍在导航栈上（含退场动画与暗色遮罩尚未消失期间）的浮层路由深度：install 加一、真正 dispose 才减一。
// 供鸿蒙顶层原生控件（如 CampusPasteButton）判断暗色遮罩是否完全退出，避免 didPop 第 0 帧提前闪白穿模。
final campusOverlayMountedDepth = ValueNotifier(0);

// 鸿蒙防窥遮罩深度（CampusPrivacyGuard）：旁人注视遮罩覆盖页面时原生底栏与粘贴按钮一并隐藏，解除或销毁时归零。
final campusPrivacyMaskDepth = ValueNotifier(0);

// 路由增删可能发生在构建期，此时延到帧末再通知，避免构建中触发重建；其余时刻立即生效。
void shiftCampusOverlayDepth(int delta) {
  final binding = SchedulerBinding.instance;
  if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
    binding.addPostFrameCallback((_) => campusOverlayDepth.value += delta);
  } else {
    campusOverlayDepth.value += delta;
  }
}

void shiftCampusOverlayMountedDepth(int delta) {
  final binding = SchedulerBinding.instance;
  if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
    binding.addPostFrameCallback((_) => campusOverlayMountedDepth.value += delta);
  } else {
    campusOverlayMountedDepth.value += delta;
  }
}

void shiftCampusPrivacyMaskDepth(int delta) {
  final binding = SchedulerBinding.instance;
  if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
    binding.addPostFrameCallback((_) => campusPrivacyMaskDepth.value += delta);
  } else {
    campusPrivacyMaskDepth.value += delta;
  }
}

// 浮层路由（弹窗、弹层、菜单）的层数登记：装入时加一；开始关闭（didPop）就减 campusOverlayDepth，栏和遮罩一起恢复玻璃，
// 不等关闭动画结束、遮罩已消失才突然换回；而 campusOverlayMountedDepth 保留到 dispose（退场动画彻底结束、遮罩消失）才减一。
mixin CampusOverlayDepthRoute<T> on Route<T> {
  bool _counted = false;
  bool _mountedCounted = false;

  @override
  void install() {
    super.install();
    _counted = true;
    _mountedCounted = true;
    shiftCampusOverlayDepth(1);
    shiftCampusOverlayMountedDepth(1);
  }

  @override
  bool didPop(T? result) {
    _release();
    return super.didPop(result);
  }

  @override
  void dispose() {
    _release();
    _releaseMounted();
    super.dispose();
  }

  void _release() {
    if (!_counted) return;
    _counted = false;
    shiftCampusOverlayDepth(-1);
  }

  void _releaseMounted() {
    if (!_mountedCounted) return;
    _mountedCounted = false;
    shiftCampusOverlayMountedDepth(-1);
  }
}

// 冷启动与重负载初始化期间暂停液态玻璃的掉帧计数，免得开屏阶段误判设备性能。
VoidCallback holdCampusGlassMeasurement() {
  if (campusIos) return () {};
  final hold = liquid.GlassAdaptiveScope.holdMeasurement();
  return hold.release;
}

Future<void> initializeCampusGlass() async {
  final fogLoad = CampusAtmosphereShaders.warmUp();
  // iOS 只画磨砂档（见 native_glass.dart），不预热液态玻璃库，但仍预加载云雾单遍与上屏着色器以消除 Impeller 渐变抖动网格。
  if (campusIos) {
    await fogLoad;
    campusGlassReady.value = true;
    return;
  }
  try {
    await Future.wait([
      fogLoad,
      liquid.LiquidGlassWidgets.initialize(enablePerformanceMonitor: false),
    ]);
    campusGlassReady.value = true;
    campusLog(
      '[CampusGlass] ready=true shaderFilter=${ui.ImageFilter.isShaderFilterSupported}',
    );
  } catch (error, stack) {
    campusLog('[CampusGlass] fallback=frosted errorType=${error.runtimeType}\n$stack');
  }
}

bool _glassGeometryPipelinesWarmed = false;
bool _glassShaderPipelinesWarmed = false;

// 开屏结束后分两拍在 16×16 离屏画布上把二级页核心光栅管线（第 0 拍：圆角与超椭圆描边、滚动边缘 dstIn 渐变遮罩；第 1 拍：高斯模糊与侧栏渐进模糊）
// 预编译进 GPU PSO，既不抢占开屏手写动画帧预算，也避免首次推入二级页时在滑入首帧现场编译管线。
// 后台长驻或系统触发内存回收后传入 force: true 复热已被驱逐的离屏纹理与管线。
Future<void> warmCampusGlassPipelines({int? stage, bool force = false}) async {
  if (campusIos || !campusGlassReady.value) return;
  if (stage == null) {
    await warmCampusGlassPipelines(stage: 0, force: force);
    await warmCampusGlassPipelines(stage: 1, force: force);
    return;
  }
  const bounds = Rect.fromLTWH(0, 0, 16, 16);
  if (stage == 0) {
    if (_glassGeometryPipelinesWarmed && !force) return;
    _glassGeometryPipelinesWarmed = true;
    try {
      final gradient = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0x66FFFFFF), Color(0x00FFFFFF)],
      ).createShader(bounds);
      final rrect = RRect.fromRectAndRadius(const Rect.fromLTWH(1, 1, 14, 14), const Radius.circular(6));
      final innerRrect = RRect.fromRectAndRadius(const Rect.fromLTWH(2, 2, 12, 12), const Radius.circular(5));
      final superellipse = RSuperellipse.fromRectAndRadius(const Rect.fromLTWH(1, 1, 14, 14), const Radius.circular(6));
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawRRect(rrect, Paint()..color = const Color(0x22FFFFFF))
        ..drawRRect(rrect, Paint()..style = PaintingStyle.stroke..strokeWidth = 1..color = const Color(0x44FFFFFF))
        ..drawDRRect(rrect, innerRrect, Paint()..color = const Color(0x33FFFFFF))
        ..drawOval(const Rect.fromLTWH(1, 1, 14, 14), Paint()..color = const Color(0x22FFFFFF))
        ..drawCircle(const Offset(8, 8), 5, Paint()..color = const Color(0x22FFFFFF))
        ..drawCircle(const Offset(8, 8), 5, Paint()..style = PaintingStyle.stroke..strokeWidth = 1..color = const Color(0x44FFFFFF))
        ..drawRSuperellipse(superellipse, Paint()..shader = gradient)
        ..drawRSuperellipse(superellipse, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.1..shader = gradient)
        ..save()
        ..clipRRect(rrect)
        ..drawRect(bounds, Paint()..color = const Color(0x18FFFFFF))
        ..restore()
        ..save()
        ..clipPath(Path()..addOval(const Rect.fromLTWH(2, 2, 12, 12)))
        ..drawRect(bounds, Paint()..color = const Color(0x18FFFFFF))
        ..drawCircle(const Offset(8, 8), 4, Paint()..color = const Color(0x22FFFFFF))
        ..restore()
        ..saveLayer(bounds, Paint())
        ..drawRect(bounds, Paint()..color = const Color(0x33FFFFFF))
        ..saveLayer(bounds, Paint()..blendMode = BlendMode.dstIn)
        ..drawRect(bounds, Paint()..shader = gradient)
        ..restore()
        ..restore();
      final picture = recorder.endRecording();
      final out = await picture.toImage(16, 16);
      out.dispose();
      picture.dispose();
    } catch (_) {}
    return;
  }
  if (_glassShaderPipelinesWarmed && !force) return;
  _glassShaderPipelinesWarmed = true;
  ui.FragmentShader? progressive;
  try {
    if (ui.ImageFilter.isShaderFilterSupported) {
      progressive = (await ui.FragmentProgram.fromAsset(
        'packages/liquid_glass_widgets/shaders/progressive_blur.frag',
      )).fragmentShader();
    }
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..saveLayer(bounds, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: 9, sigmaY: 9))
      ..drawRect(bounds, Paint()..color = const Color(0x18FFFFFF))
      ..restore();
    if (progressive != null) {
      canvas
        ..saveLayer(bounds, Paint()..imageFilter = ui.ImageFilter.shader(progressive))
        ..drawRect(bounds, Paint()..color = const Color(0x01FFFFFF))
        ..restore();
    }
    final picture = recorder.endRecording();
    final out = await picture.toImage(16, 16);
    out.dispose();
    picture.dispose();
  } catch (_) {
    // 测试环境或驱动不支持时静默跳过，不影响常规回退管线。
  } finally {
    progressive?.dispose();
  }
}

// 单帧微切片字形预热：每次仅塑形少量去重字符（最多 2 次 TextPainter.layout + 192×32 物理像素 24KB 离屏光栅），单拍耗时 <2ms。
Future<void> warmCampusTextSlice({
  required String? fontFamily,
  required TextScaler textScaler,
  required double devicePixelRatio,
  required double fontSize,
  required FontWeight fontWeight,
  required Iterable<String> samples,
  int maxGlyphs = 96,
  Iterable<IconData> icons = const [],
}) async {
  if (campusIos || !campusGlassReady.value) return;
  try {
    final seen = <int>{};
    final unique = <int>[];
    for (final sample in samples) {
      for (final rune in sample.runes) {
        if (rune <= 0x20 || !seen.add(rune)) continue;
        unique.add(rune);
        if (unique.length >= maxGlyphs) break;
      }
      if (unique.length >= maxGlyphs) break;
    }
    if (unique.isEmpty && icons.isEmpty) return;
    final dpr = devicePixelRatio.clamp(1.0, 4.0);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(dpr, dpr);
    if (unique.isNotEmpty) {
      final style = TextStyle(fontFamily: fontFamily, fontSize: fontSize, fontWeight: fontWeight, color: const Color(0x02FFFFFF));
      const chunkSize = 36;
      for (var i = 0; i < unique.length; i += chunkSize) {
        final end = i + chunkSize < unique.length ? i + chunkSize : unique.length;
        final painter = TextPainter(
          text: TextSpan(text: String.fromCharCodes(unique.sublist(i, end)), style: style),
          textDirection: TextDirection.ltr,
          textScaler: textScaler,
          maxLines: 2,
        )..layout(maxWidth: 180 / dpr * 3.0);
        painter.paint(canvas, Offset.zero);
        painter.dispose();
      }
    }
    if (icons.isNotEmpty) {
      IconData? first;
      final codes = <int>[];
      final seenIcons = <int>{};
      for (final icon in icons) {
        first ??= icon;
        if (seenIcons.add(icon.codePoint)) codes.add(icon.codePoint);
      }
      if (first != null && codes.isNotEmpty) {
        final painter = TextPainter(
          text: TextSpan(
            text: String.fromCharCodes(codes),
            style: TextStyle(
              fontFamily: first.fontFamily,
              package: first.fontPackage,
              fontSize: 24,
              color: const Color(0x02FFFFFF),
            ),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 2,
        )..layout(maxWidth: 180 / dpr * 3.0);
        painter.paint(canvas, Offset.zero);
        painter.dispose();
      }
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(192, 32);
    image.dispose();
    picture.dispose();
  } catch (_) {
    // 字体未就绪或测试环境静默跳过。
  }
}

// 按屏幕真实像素比（devicePixelRatio）把二级页高频字形预先写入 Impeller 共享字形图集（Glyph Atlas）。
Future<void> warmCampusTextAtlas({
  required String? fontFamily,
  required TextScaler textScaler,
  required double devicePixelRatio,
  required Iterable<String> samples,
  Iterable<IconData> icons = const [],
}) async {
  await warmCampusTextSlice(
    fontFamily: fontFamily,
    textScaler: textScaler,
    devicePixelRatio: devicePixelRatio,
    fontSize: 16,
    fontWeight: FontWeight.w500,
    samples: samples,
    icons: icons,
  );
}

enum GlassEdge { top, bottom }

class GlassPanelScope extends InheritedWidget {
  const GlassPanelScope({super.key, required this.opaque, required super.child});
  final bool opaque;
  static GlassPanelScope? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<GlassPanelScope>();
  @override
  bool updateShouldNotify(GlassPanelScope oldWidget) => opaque != oldWidget.opaque;
}

class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.edge,
    required this.child,
    this.solid = false,
    this.floating = false,
  });
  final GlassEdge edge;
  final Widget child;
  final bool solid;
  final bool floating;
  @override
  Widget build(BuildContext context) {
    final fallback = CampusPalette.of(context).glassFallback;
    return ListenableBuilder(
      listenable: Listenable.merge([campusGlassReady, campusOverlayDepth]),
      builder: (context, _) {
        final ready = campusGlassReady.value;
        // 弹窗打开时改实色、换档时都经盖板过渡；弹窗从开始关闭就恢复玻璃（见 campus_transitions.dart），和遮罩一起淡出。
        return CampusGlassBlend<(bool, CampusGlassTier)>(
          look: (
            ready,
            solid || campusOverlayDepth.value > 0 ? CampusGlassTier.solid : CampusGlassScope.tierOf(context, ready: ready),
          ),
          opaque: (look) => look.$2 == CampusGlassTier.solid,
          // 显示自检（安卓）：稳定在某个玻璃档位后截一下，整块画黑就改关闭，见 campus_glass_probe.dart。
          builder: (context, look, cover) => CampusGlassProbe(tier: look.$2, child: _surface(context, look.$1, look.$2, cover, fallback)),
        );
      },
    );
  }

  Widget _surface(BuildContext context, bool ready, CampusGlassTier tier, double cover, Color fallback) {
    final radius = floating ? 100.0 : 0.0;
    final opaque = tier == CampusGlassTier.solid;
    final content = Stack(
      children: [
        if (!opaque && cover > 0)
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(color: fallback.withValues(alpha: cover), borderRadius: BorderRadius.circular(radius)),
            ),
          ),
        GlassPanelScope(opaque: opaque || !ready, child: child),
      ],
    );
    if (opaque) {
      return DecoratedBox(
        decoration: BoxDecoration(color: fallback, borderRadius: BorderRadius.circular(radius)),
        child: content,
      );
    }
    if (!ready) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 8, sigmaY: 8),
          child: ColoredBox(
            color: CampusPalette.of(context).glassTint.withValues(alpha: .86),
            child: content,
          ),
        ),
      );
    }
    // 浮动栏采用鸿蒙沉浸光感：自适应珠光/曜石通透底、高斯雾化与斜向边缘流光，兼顾立体光感与极低 GPU 开销。
    return CampusLightGlass(
      radius: radius,
      spec: campusLightGlassSpec(
        CampusPalette.of(context),
        CampusGlassRole.navigation,
        tier,
        floating: floating,
      ),
      child: content,
    );
  }
}

// 导航层标记：顶栏、悬浮按钮这类浮在内容之上的控件层，其中的按钮画玻璃。
// 不在导航层、也不在玻璃面板或浮层（GlassPanelScope）里的按钮属于内容区，画色调胶囊，见 campus_glass_button.dart。
class CampusChrome extends InheritedWidget {
  const CampusChrome({super.key, required super.child});

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<CampusChrome>() != null;

  @override
  bool updateShouldNotify(CampusChrome oldWidget) => false;
}

// [人工决策-2026-10-03 17:37:24] 顶栏保留整条，静止时透明、与主体同一背景，无底板和分割线；内容滚到栏下时由内容自身渐隐露出真实背景
// （鸿蒙 GRADIENT_BLUR、iOS 滚动边缘的轻量做法），不额外模糊背景；栏内按钮仍是玻璃胶囊。取代整宽玻璃顶栏（与主体割裂）。
// 栏内并排的多个光感玻璃按钮经原生 BackdropGroup 共享同一次背景纹理读取：
// 在 State 内持有稳定 BackdropKey，避免每次父级重建重新分配新 Key 失效 Impeller 背景缓存；
// 同时不与跨分支的底栏共用键，确保分支平移期间底栏与新页顶栏各自采样最新帧缓冲且只模糊局部窄带。
class CampusTopBar extends StatefulWidget {
  const CampusTopBar({super.key, required this.child});
  final Widget child;

  @override
  State<CampusTopBar> createState() => _CampusTopBarState();
}

class _CampusTopBarState extends State<CampusTopBar> {
  BackdropKey? _ownKey;

  @override
  Widget build(BuildContext context) {
    final safe = SafeArea(bottom: false, child: widget.child);
    final grouped = campusIos
        ? safe
        : BackdropGroup(backdropKey: _ownKey ??= BackdropKey(), child: safe);
    return CampusChrome(child: grouped);
  }
}
