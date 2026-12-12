import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/native_glass.dart';

// off 关闭：实色，不做任何模糊（11-16 加，见下方人工决策）。
enum CampusGlassMode { auto, full, reduced, off }

// full 满档折射与色散；minimal 磨砂，不跑自定义着色器；solid 实色。
enum CampusGlassTier { full, minimal, solid }

// [人工决策-2026-10-02 16:27:06] 玻璃效果默认自动：按实测光栅帧耗时在满档、标准、磨砂之间升降（GlassAdaptiveScope）；用户可在我的—界面固定完整或简化。高对比度、无障碍导航、减少动画一律实色。上次以满档运行后进程崩溃、原生崩溃或 ANR，本版本内上限降为标准档，升级后重试。
// [人工决策-2026-10-14 13:34:56] 限档分不清崩溃是不是玻璃引起的（曾因地图闪退把「完整」限成标准档）：限档仍对自动与完整都生效（防启动即崩的死循环），
// 但用户在外观页点「完整」即解除本版本限档、当作重试，再异常退出照样限档；限档期间外观页说明一行（同 Chrome GPU 黑名单可手动覆盖）。
// [人工决策-2026-10-27 23:53:04] 取代上两条里的中间档（用户看了 vivo 2K 高刷屏的卡顿日志后选定）：只有完整（满档）与简化（磨砂）两档，自动档库报标准也画磨砂；
// 限档改为限到磨砂，点「完整」解除、升级后重试照旧；运行中降档按这块屏的刷新率算预算（120Hz 时连续两窗最慢 5% 的帧超过 12ms 就降，60Hz 仍是 24ms），启动时的初判阈值不动。
// [人工决策-2026-11-16 13:13:12] 加「关闭」一档（实色，不做模糊），并在安卓上做显示自检（见 campus_glass_probe.dart）：
// 用户的 OPPO（Android 17）在「简化」档底栏整块画成黑色、连图标都没了（驱动问题，同 campus_glass_material.dart 里弹层变黑那条），
// 用户选「加关闭档并自动识别」：截到底栏整块近乎纯黑就把这台手机改成关闭并提示，用户可以再手动改回（同 Chrome 显卡黑名单可手动覆盖）。
// 上面几条只管安卓：iOS 固定磨砂档（高对比度、无障碍导航、减少动画时实色），没有档位与限档（[人工决策] 见 native_glass.dart）。
CampusGlassTier resolveCampusGlassTier({
  required CampusGlassMode mode,
  required liquid.GlassQuality? adaptive,
  required bool capped,
  required bool ready,
  required bool accessible,
}) {
  if (accessible || mode == CampusGlassMode.off) return CampusGlassTier.solid;
  if (!ready || mode == CampusGlassMode.reduced || capped) return CampusGlassTier.minimal;
  if (mode == CampusGlassMode.full) return CampusGlassTier.full;
  return (adaptive ?? liquid.GlassQuality.premium) == liquid.GlassQuality.premium ? CampusGlassTier.full : CampusGlassTier.minimal;
}

// 自动档运行中降档的帧预算（毫秒，取整）：按屏幕刷新率算，120Hz 是 8，库在最慢 5% 的帧超过它的 1.5 倍时降档；读不到刷新率按 60Hz。
int campusGlassBudgetMs(double refreshRate) => 1000 ~/ (refreshRate > 0 ? refreshRate : 60);

class CampusGlassScope extends InheritedWidget {
  const CampusGlassScope({
    super.key,
    required this.mode,
    required this.capped,
    required super.child,
  });
  final CampusGlassMode mode;
  final bool capped;

  // GlassAdaptiveScope 常挂、按当前模式收紧上下界：按模式增减这一层会改变树结构，切换玻璃效果时整个应用
  // （背景相位、入场遮罩、路由页面的状态）都被重建；而若不按模式锁住 minQuality/maxQuality，库在「完整」档也会把
  // 显式传了 premium 的面板偷偷压回极耗时的 standard 或退成 minimal（造成栏面板降档而拖动透镜仍按满档隐去胶囊的错位），
  // 在「关闭」「简化」档也会空转跑帧率升降。iOS 固定磨砂档（见 native_glass.dart），不挂这一层。
  static Widget wrap({
    required CampusGlassMode mode,
    required bool capped,
    required Widget child,
    @visibleForTesting bool? shaderSupported,
  }) {
    if (campusIos) return CampusGlassScope(mode: mode, capped: capped, child: child);
    final shaderReady = shaderSupported ?? ui.ImageFilter.isShaderFilterSupported;
    final adaptive = mode == CampusGlassMode.auto && !capped && shaderReady;
    final fixedFull = mode == CampusGlassMode.full && !capped && shaderReady;
    final locked = fixedFull ? liquid.GlassQuality.premium : liquid.GlassQuality.minimal;
    return liquid.GlassAdaptiveScope(
      minQuality: adaptive ? liquid.GlassQuality.minimal : locked,
      maxQuality: adaptive ? liquid.GlassQuality.premium : locked,
      initialQuality: adaptive ? null : locked,
      allowStepUp: adaptive,
      targetFrameMs: campusGlassBudgetMs(WidgetsBinding.instance.platformDispatcher.views.firstOrNull?.display.refreshRate ?? 60),
      onQualityChanged: adaptive
          ? (from, to) => campusLog('[CampusGlass] action=quality from=${from.name} to=${to.name} mode=${mode.name}')
          : null,
      child: CampusGlassScope(mode: mode, capped: capped, child: child),
    );
  }

  static CampusGlassTier tierOf(BuildContext context, {required bool ready}) {
    final accessible =
        MediaQuery.highContrastOf(context) ||
        MediaQuery.accessibleNavigationOf(context) ||
        MediaQuery.disableAnimationsOf(context);
    // iOS 只画磨砂（系统模糊加半透明底，不跑自定义着色器），没有档位。
    if (campusIos) return accessible ? CampusGlassTier.solid : CampusGlassTier.minimal;
    final scope = context
        .dependOnInheritedWidgetOfExactType<CampusGlassScope>();
    final tier = resolveCampusGlassTier(
      mode: scope?.mode ?? CampusGlassMode.auto,
      adaptive: liquid.GlassAdaptiveScopeData.maybeOf(context)
          ?.effectiveQuality,
      capped: scope?.capped ?? false,
      ready: ready,
      accessible: accessible,
    );
    if (tier == CampusGlassTier.full) CampusGlassGuard.markFull();
    return tier;
  }

  @override
  bool updateShouldNotify(CampusGlassScope oldWidget) =>
      mode != oldWidget.mode || capped != oldWidget.capped;
}

// 本版本是否限档：启动时由 CampusGlassGuard.load 读出，外观页点「完整」重试时清掉。
final campusGlassCapped = ValueNotifier(false);

// 原生侧记录“本进程用过满档”，下次启动结合 ApplicationExitInfo 判断是否限档，见 GlassGuard.kt。
class CampusGlassGuard {
  static const _channel = MethodChannel('superxd/glass');
  static bool _marked = false;

  static Future<void> load() async {
    try {
      final capped = await _channel.invokeMethod<bool>('guard') == true;
      if (capped) campusLog('[CampusGlass] action=guard capped=true');
      campusGlassCapped.value = capped;
    } catch (error, stack) {
      campusLog(
        '[CampusGlass] action=guard errorType=${error.runtimeType}\n$stack',
      );
    }
  }

  // 显示自检：截 Flutter 画面里的一块（物理像素），返回近乎纯黑的像素占比；没有实现或截不到为空。
  // HarmonyOS 的 StandardMessageCodec 会把整数值 0.0 / 1.0 编成 int，按 num 解再转 double 避免 _TypeError。
  static Future<double?> probe(Rect area) async {
    try {
      final ratio = await _channel.invokeMethod<num>('probe', {'left': area.left.round(), 'top': area.top.round(), 'width': area.width.round(), 'height': area.height.round()});
      return ratio?.toDouble();
    } catch (error, stack) {
      campusLog('[CampusGlass] action=probe errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  // 用户要求重试满档：解除本版本限档，失败时保持限档。
  static Future<void> retry() async {
    try {
      await _channel.invokeMethod<void>('retry');
      campusLog('[CampusGlass] action=retry');
      campusGlassCapped.value = false;
    } catch (error, stack) {
      campusLog(
        '[CampusGlass] action=retry errorType=${error.runtimeType}\n$stack',
      );
    }
  }

  static void markFull() {
    if (_marked) return;
    _marked = true;
    _channel.invokeMethod<void>('markFull').catchError((
      Object error,
      StackTrace stack,
    ) {
      campusLog(
        '[CampusGlass] action=mark errorType=${error.runtimeType}\n$stack',
      );
    });
  }
}
