import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_glass_press.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/glass_panel.dart';

// [人工决策-2026-10-02 16:43:38] 主按钮紧凑玻璃胶囊、轻描边，视觉约38dp但触区至少48dp；按下液态鼓起、松手轻过冲回位（取代09-27的按压轻收缩），满档时手指处有高光；父玻璃内仍只做vibrancy，原生交互不变。
// [人工决策-2026-10-03 17:37:24] 上条的玻璃胶囊与鼓起只用于导航层和浮层（顶栏、底栏、悬浮按钮、弹窗、菜单、弹层、提示条）；
// 内容区（页面与卡片里）的按钮和选择标签改为不透明的色调胶囊，与苹果 HIG、鸿蒙 7 沉浸光感的使用范围一致：内容区不用液态玻璃。
Widget campusButtonBackground(
  BuildContext context,
  Set<WidgetState> states,
  Widget? child,
) => CampusGlassButtonSurface(states: states, child: child!);

// [人工决策-2026-10-04 15:29:32] 新增强调按钮（同 iOS 26 glassProminent、鸿蒙 EMPHASIZED）：每屏、每个弹窗只给一个主操作，
// 控件激活色 accent 为底、白字带图标；内容区是实底胶囊，导航层与浮层是 accent 染色玻璃（扩展上两条，其余按钮形态不变）。
// 禁用时整体变淡、形态不变，仍看得出是本页主操作。用法：FilledButton(style: campusProminent, ...)；弹窗操作区的 FilledButton 自动是强调。
final campusProminent = _tinted((palette) => palette.accent);

// 句中的链接（如“服务协议”“隐私政策”）：只有主色文字、不画胶囊，触区仍至少 48。
final campusLink = ButtonStyle(
  padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 4)),
  minimumSize: const WidgetStatePropertyAll(Size(0, 48)),
  backgroundBuilder: (context, states, child) => child!,
);

// 破坏性操作（删除、清空、退出、覆盖等）的确认按钮：同强调按钮，底色为警示红（同 iOS destructive、鸿蒙警示按钮）。
final campusDestructive = _tinted((palette) => palette.dangerFill);

ButtonStyle _tinted(Color Function(CampusPalette palette) color) {
  final foreground = WidgetStateProperty.resolveWith((states) => Colors.white.withValues(alpha: states.contains(WidgetState.disabled) ? .9 : 1));
  return ButtonStyle(
    foregroundColor: foreground,
    iconColor: foreground,
    backgroundBuilder: (context, states, child) => CampusGlassButtonSurface(states: states, tint: color(CampusPalette.of(context)), child: child!),
  );
}

class CampusGlassButtonSurface extends StatelessWidget {
  const CampusGlassButtonSurface({
    super.key,
    required this.states,
    required this.child,
    this.round = false,
    this.neutral = false,
    this.tint,
    this.circleStyle,
  });
  final Set<WidgetState> states;
  final Widget child;
  final bool round;
  final CampusCircleStyle? circleStyle;
  // 选择标签：内容区未选时为中性底，不着主色，与操作按钮区分。
  final bool neutral;
  // 强调按钮的底色（accent 或 dangerFill），白字；为空是普通按钮。见 campusProminent、campusDestructive。
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final disabled = states.contains(WidgetState.disabled);
    final pressed = states.contains(WidgetState.pressed) && !disabled;
    final scope = GlassPanelScope.maybeOf(context);
    // 普通按钮在内容区及实色浮层（如修改密码、验证码等 solid: true 弹窗或关闭玻璃档位）用实底色调/强调胶囊（内收 97% 轻压），
    // 不叠液态外扩与径向光斑，既符合非玻璃材质规范，也杜绝外扩被外层 StadiumBorder 裁剪或在退场淡出时产生四角暗影。
    if (circleStyle == null && ((scope == null && !CampusChrome.of(context)) || scope?.opaque == true)) {
      final tint = this.tint;
      return tint != null ? CampusProminentSurface(states: states, color: tint, child: child) : CampusTonalSurface(states: states, neutral: neutral, child: child);
    }
    final nested = scope != null;
    final overlayReveal = nested ? CampusOverlayReveal.maybeOf(context) : null;
    return ValueListenableBuilder<bool>(
      valueListenable: campusGlassReady,
      builder: (context, ready, _) {
        final palette = CampusPalette.of(context);
        final tier = CampusGlassScope.tierOf(context, ready: ready);
        return CampusGlassPress(
          pressed: pressed,
          radius: 1000,
          contained: nested,
          reveal: overlayReveal,
          glowColor: tier != CampusGlassTier.solid && scope?.opaque != true
              ? Colors.white.withValues(alpha: palette.isDark ? .22 : .34)
              : null,
          rimAccent: tint == null ? palette.accent : null,
          // 选中的标签在玻璃上再铺一层选中着色（浅激活色底加激活色实线细边，见 CampusPalette.selectedFill），与内容区的色调胶囊一致。
          builder: (context, contentScale) => CampusGlassSurface(
            round: true,
            softOutline: !round || circleStyle == CampusCircleStyle.disabled,
            circleStyle: circleStyle,
            disabled: disabled,
            tint: tint,
            pressed: pressed,
            focused: states.contains(WidgetState.focused),
            child: states.contains(WidgetState.selected) && !disabled
                ? DecoratedBox(
                    // 细边画在里沿：玻璃自己会按形状裁剪，画在外沿的部分被裁掉、只剩一圈淡灰（模拟器 11-16 看到的）；装饰的边不占布局，尺寸照样不变。
                    decoration: ShapeDecoration(color: palette.selectedFill, shape: StadiumBorder(side: palette.selectedEdge().copyWith(strokeAlign: BorderSide.strokeAlignInside))),
                    child: Transform.scale(scale: contentScale, child: child),
                  )
                : Transform.scale(scale: contentScale, child: child),
          ),
        );
      },
    );
  }
}

/// 顶栏刷新期间禁止重复提交，进度沿用玻璃圆钮的内圈。
class CampusRefreshButton extends StatelessWidget {
  const CampusRefreshButton({super.key, required this.label, required this.onPressed, this.busy = false});

  final String label;
  final VoidCallback? onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) => CampusGlassCircleButton(
    label: label,
    size: 44,
    busy: busy,
    onPressed: busy ? null : onPressed,
    icon: const CampusIcon(CampusIcons.sync),
  );
}

// [人工决策-2026-12-21 18:24:22] 顶栏圆钮选中用激活色配白图标，禁用保留浅磨砂，忙碌时保留原图标并在内沿显示进度。
// 未知或零进度转动，减少动画时保留静态弧。普通按钮与选择标签沿用原材质。
class CampusGlassCircleButton extends StatelessWidget {
  const CampusGlassCircleButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.size = 52,
    this.active = false,
    this.busy = false,
    this.progress,
    this.badge = false,
  });
  final Widget icon;
  final String label;
  final VoidCallback? onPressed;
  // 顶栏操作用44，视觉更轻；触区仍由按钮主题的padded保证至少48。
  final double size;
  final bool active;
  final bool busy;
  // 仅忙碌时生效。未知或尚未开始计数时传 null 或 0。
  final double? progress;
  // 被动提醒点，读屏含义由调用方放在 label 里。
  final bool badge;

  // 忙碌时优先显示进度，能否停止仍由 onPressed 决定。空闲时沿用原图标主题。
  CampusCircleStyle? get _style {
    if (busy) return CampusCircleStyle.busy;
    if (active) return CampusCircleStyle.active;
    return onPressed == null ? CampusCircleStyle.disabled : null;
  }

  Widget _content(CampusPalette palette, CampusCircleStyle? style) {
    final content = switch (style) {
      CampusCircleStyle.busy => CampusProgressRing(size: size - 5, progress: progress, child: icon),
      CampusCircleStyle.active => IconTheme.merge(data: const IconThemeData(color: Colors.white, opacity: 1), child: icon),
      CampusCircleStyle.disabled => IconTheme.merge(
        data: IconThemeData(color: palette.onSurfaceVariant.withValues(alpha: .42), opacity: 1),
        child: icon,
      ),
      null => icon,
    };
    if (!badge) return content;
    return Stack(
      fit: StackFit.expand,
      children: [
        Center(child: content),
        PositionedDirectional(
          top: size * .12,
          end: size * .12,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: palette.attentionText,
              border: Border.all(color: palette.surface, width: 1.5),
            ),
            child: const SizedBox.square(dimension: 10),
          ),
        ),
      ],
    );
  }

  @override
  // 读屏标签由按钮内的 Semantics 提供，提示框不再重复生成一个同名节点，避免读两遍。
  // 圆形按钮只用于顶栏操作和悬浮按钮，属于导航层，始终画玻璃（iOS 上是磨砂，见 native_glass.dart）。
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final style = _style;
    return CampusChrome(child: Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          shape: const CircleBorder(),
          fixedSize: Size.square(size),
          minimumSize: Size.square(size),
          iconSize: size >= 50 ? 24 : 20,
          padding: EdgeInsets.zero,
          backgroundBuilder: (context, states, child) => CampusGlassButtonSurface(
            states: states,
            round: true,
            circleStyle: style,
            tint: style == CampusCircleStyle.active ? palette.accent : null,
            child: child!,
          ),
        ),
        child: Semantics(
          label: label,
          selected: active ? true : null,
          value: busy ? CampusProgressRing.valueLabel(progress) : null,
          excludeSemantics: true,
          child: _content(palette, style),
        ),
      ),
    ));
  }
}

// 内容区按钮的零静息控制器壳：首次挂载且未交互时不创建任何 AnimationController / Ticker；
// 保持恒定 Transform → DecoratedBox 树深（避免按压/松手切换祖先链重建子 State），静息态传 Matrix4.identity() 由 RenderTransform 自动旁路 TransformLayer，
// 仅在按下、选中或禁用状态变化时按需懒建单控制器同步驱动缩放到 97% 与底色/描边过渡。
class _CampusButtonBox extends StatefulWidget {
  const _CampusButtonBox({
    required this.scale,
    required this.decoration,
    required this.duration,
    required this.child,
  });

  final double scale;
  final ShapeDecoration decoration;
  final Duration duration;
  final Widget child;

  @override
  State<_CampusButtonBox> createState() => _CampusButtonBoxState();
}

class _CampusButtonBoxState extends State<_CampusButtonBox> with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  double _fromScale = 1;
  late double _toScale = widget.scale;
  late ShapeDecoration _fromDecoration = widget.decoration;
  late ShapeDecoration _toDecoration = widget.decoration;

  void _onTick() {
    if (mounted) setState(() {});
  }

  double get _currentScale {
    final controller = _controller;
    if (controller == null || !controller.isAnimating) return _toScale;
    final t = Curves.easeOutCubic.transform(controller.value);
    return _fromScale + (_toScale - _fromScale) * t;
  }

  ShapeDecoration get _currentDecoration {
    final controller = _controller;
    if (controller == null || !controller.isAnimating) return _toDecoration;
    final t = Curves.easeOutCubic.transform(controller.value);
    return ShapeDecoration.lerp(_fromDecoration, _toDecoration, t) ?? _toDecoration;
  }

  @override
  void didUpdateWidget(_CampusButtonBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = oldWidget.scale != widget.scale || oldWidget.decoration != widget.decoration;
    if (!changed) return;
    if (widget.duration == Duration.zero) {
      _controller?.stop();
      _fromScale = _toScale = widget.scale;
      _fromDecoration = _toDecoration = widget.decoration;
      return;
    }
    _fromScale = _currentScale;
    _toScale = widget.scale;
    _fromDecoration = _currentDecoration;
    _toDecoration = widget.decoration;
    final controller = _controller ??= (AnimationController(vsync: this, duration: widget.duration)..addListener(_onTick));
    controller
      ..duration = widget.duration
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _controller?.removeListener(_onTick);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scale = _currentScale;
    return Transform(
      transform: (scale - 1.0).abs() < .001
          ? Matrix4.identity()
          : Matrix4.diagonal3Values(scale, scale, 1.0),
      alignment: Alignment.center,
      child: DecoratedBox(
        decoration: _currentDecoration,
        child: widget.child,
      ),
    );
  }
}

// 内容区的强调按钮：accent 实底胶囊；按下加深一档并轻缩到 97%（同色调胶囊），禁用时底色变淡、形态不变。减少动画时不缩放。
class CampusProminentSurface extends StatelessWidget {
  const CampusProminentSurface({super.key, required this.states, required this.color, required this.child});
  final Set<WidgetState> states;
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final disabled = states.contains(WidgetState.disabled);
    final pressed = states.contains(WidgetState.pressed) && !disabled;
    final duration = MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 120);
    return _CampusButtonBox(
      scale: pressed && duration > Duration.zero ? .97 : 1,
      duration: duration,
      decoration: ShapeDecoration(
        color: campusProminentFill(color, pressed: pressed, disabled: disabled),
        shape: StadiumBorder(side: states.contains(WidgetState.focused) ? BorderSide(color: palette.onSurface, width: 2) : BorderSide.none),
      ),
      child: child,
    );
  }
}

// 内容区按钮与选择标签的色调胶囊：不透明、不取背景，不随背景变化；操作按钮着主色浅底配主色字，
// 选择标签未选为中性浅底、选中为浅激活色底加激活色实线细边（见 CampusPalette.selectedFill）。按下底色加深并轻缩到 97%（鸿蒙按压缩放），减少动画时不缩放。
class CampusTonalSurface extends StatelessWidget {
  const CampusTonalSurface({super.key, required this.states, required this.child, this.neutral = false});
  final Set<WidgetState> states;
  final Widget child;
  final bool neutral;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final disabled = states.contains(WidgetState.disabled);
    final pressed = states.contains(WidgetState.pressed) && !disabled;
    final selected = states.contains(WidgetState.selected);
    final focused = states.contains(WidgetState.focused);
    final dark = palette.isDark;
    final fill = disabled
        ? palette.onSurface.withValues(alpha: .05)
        : selected
        ? (pressed ? Color.alphaBlend(palette.onSurface.withValues(alpha: .08), palette.selectedFill) : palette.selectedFill)
        : neutral
        ? palette.onSurface.withValues(alpha: dark ? (pressed ? .18 : .10) : (pressed ? .13 : .07))
        : palette.primary.withValues(alpha: dark ? (pressed ? .22 : .14) : (pressed ? .14 : .08));
    final duration = MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 120);
    return _CampusButtonBox(
      scale: pressed && duration > Duration.zero ? .97 : 1,
      duration: duration,
      decoration: ShapeDecoration(
        color: fill,
        shape: StadiumBorder(
          side: focused
              ? BorderSide(color: palette.primary, width: 2)
              : selected && !disabled
              // 选中的细边画在外沿、不占内边距：占了的话选中那一下胶囊宽高各多 2，同一行的其他标签跟着挪（选中着色见 CampusPalette.selectedFill）。
              ? palette.selectedEdge()
              : BorderSide.none,
        ),
      ),
      child: child,
    );
  }
}
