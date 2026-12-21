import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_glass_blend.dart';
import 'package:superxd/theme/campus_glass_material.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_light_glass.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/glass_panel.dart';

// 强调按钮底色：按下叠一层黑加深，禁用为四成透明（同鸿蒙禁用态）。
Color campusProminentFill(Color color, {required bool pressed, required bool disabled}) => disabled
    ? color.withValues(alpha: .4)
    : pressed
    ? Color.alphaBlend(Colors.black.withValues(alpha: .14), color)
    : color;

// 仅圆钮覆盖普通控件的禁用、按下与染色规则。空值沿用原材质。
enum CampusCircleStyle { disabled, active, busy }

// 按钮和手势反馈共用材质；不提供点击行为或按钮语义。
class CampusGlassSurface extends StatelessWidget {
  const CampusGlassSurface({
    super.key,
    required this.child,
    this.round = false,
    this.disabled = false,
    this.pressed = false,
    this.focused = false,
    this.softOutline = false,
    this.tint,
    this.circleStyle,
  });
  final Widget child;
  final bool round;
  final bool disabled;
  final bool pressed;
  final bool focused;
  final bool softOutline;
  final CampusCircleStyle? circleStyle;
  // 强调按钮的染色（accent，破坏性操作为 dangerFill）：玻璃底色几乎不透明地铺这个色，白字才可读；实色档直接用它。
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final nested = GlassPanelScope.maybeOf(context);
    final materialize = nested == null ? CampusGlassMaterialize.maybeOf(context) : null;
    final radius = round ? 1000.0 : 12.0;
    final tint = this.tint;
    // 深色下直接把光晕叠在 glassFallback 上会冲淡进度环，先在同色系深底上合成。
    final solidColor = switch (circleStyle) {
      CampusCircleStyle.busy => Color.alphaBlend(
        palette.accent.withValues(alpha: palette.isDark ? .16 : .10),
        palette.isDark ? palette.backgroundTop : Colors.white,
      ),
      CampusCircleStyle.active when disabled => Color.alphaBlend(
        palette.accent.withValues(alpha: .76),
        palette.isDark ? palette.backgroundTop : palette.onSurfaceVariant,
      ),
      CampusCircleStyle.disabled => palette.surface,
      _ => tint != null
          ? campusProminentFill(tint, pressed: pressed, disabled: disabled)
          : disabled || pressed
          ? palette.surfaceSelected
          : palette.glassFallback,
    };
    // 染色玻璃透出 8% 背景。补偿最亮的白底，保留内沿流光与白图标的对比度。
    final glassTint = switch (circleStyle) {
      CampusCircleStyle.active => Color.lerp(solidColor, Colors.black, .10),
      CampusCircleStyle.busy => solidColor,
      _ => tint == null ? null : solidColor,
    };
    final solid = nested?.opaque == true || (circleStyle == null && (disabled || (tint != null && nested != null)));
    return ValueListenableBuilder<bool>(
      valueListenable: campusGlassReady,
      child: child,
      // 普通按钮禁用时画实色，圆钮保留磨砂。实色互换和换档经盖板过渡。
      builder: (context, ready, content) => CampusGlassBlend<CampusGlassTier>(
        look: solid || !ready ? CampusGlassTier.solid : CampusGlassScope.tierOf(context, ready: ready),
        opaque: (tier) => tier == CampusGlassTier.solid,
        builder: (context, tier, cover) {
          if (tier == CampusGlassTier.solid) {
            return DecoratedBox(
              decoration: BoxDecoration(
                color: solidColor,
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(
                  color: focused
                      ? palette.primary
                      : circleStyle == CampusCircleStyle.busy
                      ? palette.navAccent.withValues(alpha: .16)
                      : glassTint != null
                      ? Colors.white.withValues(alpha: .18)
                      : disabled
                      ? palette.outlineSubtle
                      : palette.primary.withValues(alpha: softOutline ? .12 : .24),
                  width: focused ? 2 : circleStyle == CampusCircleStyle.disabled ? .75 : 1,
                ),
              ),
              child: content,
            );
          }
          final spec = campusLightGlassSpec(
            palette,
            CampusGlassRole.control,
            tier,
            pressed: pressed,
            focused: focused,
            softOutline: softOutline,
            nested: nested != null,
            tint: glassTint,
          );
          final body = cover <= 0
              ? content!
              : DecoratedBox(
                  decoration: BoxDecoration(
                    color: solidColor.withValues(alpha: cover),
                    borderRadius: BorderRadius.circular(radius),
                  ),
                  child: content,
                );
          return nested != null
              ? CampusLightGlass.vibrancy(radius: radius, spec: spec, child: body)
              : CampusLightGlass(radius: radius, spec: spec, reveal: materialize, child: body);
        },
      ),
    );
  }
}

// 玻璃控件的出现与消失（AnimatedOpacity 的玻璃版）：玻璃档由 CampusGlassMaterialize 驱动内层模糊与流光显隐，
// 避免外层祖先 Opacity 打断背景采样；实色档没有玻璃，直接改不透明度。减少动画时实色、立即到位。
class CampusGlassPresence extends StatelessWidget {
  const CampusGlassPresence({super.key, required this.visible, required this.child}) : _contentOnly = false;
  // 共用同一个玻璃面板时只切换前景图文。child 内不能有玻璃。
  const CampusGlassPresence.content({super.key, required this.visible, required this.child}) : _contentOnly = true;
  final bool _contentOnly;
  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (_contentOnly) {
      return CampusGlassMaterialize(
        visible: visible,
        child: Builder(builder: (context) => FadeTransition(
          opacity: CampusGlassMaterialize.maybeOf(context)!,
          child: ExcludeSemantics(excluding: !visible, child: ExcludeFocus(excluding: !visible, child: child)),
        )),
      );
    }
    return ValueListenableBuilder<bool>(
      valueListenable: campusGlassReady,
      child: child,
      builder: (context, ready, child) => !ready || CampusGlassScope.tierOf(context, ready: ready) == CampusGlassTier.solid
          ? AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 180),
              child: child,
            )
          : CampusGlassMaterialize(visible: visible, child: child!),
    );
  }
}

// 浮层路由把显隐进度交给面板。玻璃的背景采样要么整块绘制、要么不画，祖先 Opacity 会让玻璃在淡入末尾才突然出现，
// 所以由面板自己显隐：有玻璃时由 CampusLightGlass 按进度同步驱动模糊半径、底色与流光，实色时改不透明度。
class CampusOverlayReveal extends InheritedWidget {
  const CampusOverlayReveal({super.key, required this.animation, required super.child});
  final Animation<double> animation;

  static Animation<double>? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CampusOverlayReveal>()?.animation;

  @override
  bool updateShouldNotify(CampusOverlayReveal oldWidget) => animation != oldWidget.animation;
}

// 浮层面板（弹窗、菜单、弹层、提示条）共用的 overlay 鸿蒙光感玻璃；实色档和未就绪时用 surface，与升级前的弹窗底色一致。
// floating 为真表示没有遮罩、直接压在内容上（菜单、提示条），带柔和投影分层。
class CampusOverlayGlass extends StatelessWidget {
  const CampusOverlayGlass({
    super.key,
    required this.radius,
    required this.child,
    this.solid = false,
    this.floating = false,
  });
  final double radius;
  final Widget child;
  final bool solid;
  final bool floating;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final reveal = CampusOverlayReveal.maybeOf(context);
    return ValueListenableBuilder<bool>(
      valueListenable: campusGlassReady,
      builder: (context, ready, _) {
        final tier = solid
            ? CampusGlassTier.solid
            : CampusGlassScope.tierOf(context, ready: ready);
        final opaque = tier == CampusGlassTier.solid || !ready;
        // 面板内的按钮、开关按父玻璃处理（只做 vibrancy 或随面板实色），不再叠一层玻璃；
        // 墨水画在最近的 Material 上，内容外包透明 Material，点按涟漪才不被面板背景盖住；
        // 菜单、弹层的内容会滚动，按面板形状裁剪，不溢出圆角。
        final content = GlassPanelScope(
          opaque: opaque,
          child: ClipRSuperellipse(
            borderRadius: BorderRadius.circular(radius),
            // 弹层会捕获来源处的主题，避免把分组卡片的直边接缝带进选项列表。
            child: ListTileTheme(
              data: Theme.of(context).listTileTheme,
              child: Material(type: MaterialType.transparency, child: child),
            ),
          ),
        );
        if (opaque) {
          final panel = DecoratedBox(
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(radius),
              boxShadow: floating ? campusFloatingShadow : null,
            ),
            child: content,
          );
          return reveal == null ? panel : FadeTransition(opacity: reveal, child: panel);
        }
        return CampusLightGlass(
          radius: radius,
          spec: campusLightGlassSpec(palette, CampusGlassRole.overlay, tier, floating: floating),
          reveal: reveal,
          child: content,
        );
      },
    );
  }
}
