import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_palette.dart';

// navigation 顶栏与底栏；control 按钮、开关、标签；overlay 菜单、弹层、弹窗、提示条。
// [人工决策-2026-10-02 16:27:06] 液态玻璃覆盖整个导航与控件层，弹窗也改为玻璃；课程卡、列表等内容保持高遮色磨砂实卡，不叠玻璃。
// [人工决策-2026-10-03 17:37:24] 上条的“控件层”收窄为导航层与浮层：内容区的按钮和选择标签不再是玻璃，改为色调胶囊（见 campus_glass_button.dart）。
enum CampusGlassRole { navigation, control, overlay }

// [人工决策-2026-12-06 13:09:54] 鸿蒙沉浸光感光学材质参数（CampusLightGlassSpec）：
// 满档采用精细高斯散射 + 浅色珠光/深色曜石通透底 + 左上微面光 + 4 段斜向边缘流光；
// 简化档收至轻量模糊 + 纯净单色内细边，关闭微面光与流光着色器；两档均保持 saturation=1 单层采样。
@immutable
class CampusLightGlassSpec {
  const CampusLightGlassSpec({
    required this.blur,
    required this.fill,
    this.sheen,
    this.rimFlow,
    this.rimSolid,
    this.rimWidth = 1,
    this.shadows,
  });

  final double blur;
  final Color fill;
  final (Color, Color, Color)? sheen;
  final (Color, Color, Color, Color)? rimFlow;
  final Color? rimSolid;
  final double rimWidth;
  final List<BoxShadow>? shadows;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CampusLightGlassSpec &&
          other.blur == blur &&
          other.fill == fill &&
          other.sheen == sheen &&
          other.rimFlow == rimFlow &&
          other.rimSolid == rimSolid &&
          other.rimWidth == rimWidth &&
          listEquals(other.shadows, shadows);

  @override
  int get hashCode => Object.hash(
    blur,
    fill,
    sheen,
    rimFlow,
    rimSolid,
    rimWidth,
    shadows == null ? null : Object.hashAll(shadows!),
  );
}

CampusLightGlassSpec campusLightGlassSpec(
  CampusPalette palette,
  CampusGlassRole role,
  CampusGlassTier tier, {
  bool floating = false,
  bool pressed = false,
  bool focused = false,
  bool softOutline = false,
  bool nested = false,
  Color? tint,
}) {
  final dark = palette.isDark;
  final full = tier == CampusGlassTier.full;
  final floatingBar = role == CampusGlassRole.navigation && floating;
  final blur = nested || tier == CampusGlassTier.solid
      ? 0.0
      : full
      ? switch (role) {
          CampusGlassRole.navigation => floating ? 12.0 : 10.0,
          CampusGlassRole.overlay => 16.0,
          CampusGlassRole.control => 10.0,
        }
      : switch (role) {
          CampusGlassRole.navigation => floating ? 9.0 : 7.0,
          CampusGlassRole.overlay => 9.0,
          CampusGlassRole.control => 6.0,
        };

  final Color fill;
  if (tint != null) {
    fill = tint.withValues(alpha: .92);
  } else if (nested) {
    fill = pressed
        ? palette.surfaceSelected.withValues(alpha: dark ? .68 : .78)
        : dark
        ? Colors.white.withValues(alpha: .08)
        : palette.onSurface.withValues(alpha: .055);
  } else {
    fill = switch (role) {
      CampusGlassRole.navigation => dark
          ? Color.lerp(palette.glassTint, const Color(0xFF181E26), .42)!.withValues(alpha: full ? (floating ? .58 : .68) : (floating ? .72 : .80))
          : Color.lerp(palette.glassTint, Colors.white, .52)!.withValues(alpha: full ? (floating ? .65 : .74) : (floating ? .76 : .82)),
      CampusGlassRole.control => pressed
          ? palette.surfaceSelected.withValues(alpha: dark ? .88 : .90)
          : dark
          ? Color.lerp(palette.glassTint, const Color(0xFF1C232C), .34)!.withValues(alpha: full ? .58 : .74)
          : Color.lerp(palette.glassTint, Colors.white, .48)!.withValues(alpha: full ? .68 : .78),
      CampusGlassRole.overlay => dark
          ? Color.lerp(palette.surface, const Color(0xFF1A2029), .22)!.withValues(alpha: full ? .80 : .88)
          : Color.lerp(palette.surface, Colors.white, .55)!.withValues(alpha: full ? .85 : .90),
    };
  }

  final sheen = !full || nested || tint != null
      ? null
      : dark
      ? (
          Colors.white.withValues(alpha: role == CampusGlassRole.overlay ? .085 : .115),
          Colors.white.withValues(alpha: .015),
          Colors.black.withValues(alpha: .10),
        )
      : (
          Colors.white.withValues(alpha: role == CampusGlassRole.overlay ? .26 : .34),
          Colors.white.withValues(alpha: .04),
          Colors.black.withValues(alpha: .02),
        );

  double rimWidth = full && !nested && !focused ? 1.1 : 1.0;
  (Color, Color, Color, Color)? rimFlow;
  Color? rimSolid;
  if (focused) {
    rimWidth = 2;
    rimSolid = palette.primary;
  } else if (tint != null) {
    if (full) {
      rimFlow = (
        Colors.white.withValues(alpha: .54),
        Colors.white.withValues(alpha: .18),
        Colors.white.withValues(alpha: .12),
        Colors.white.withValues(alpha: .30),
      );
    } else {
      rimSolid = Colors.white.withValues(alpha: .24);
    }
  } else if (full) {
    final scale = nested ? .74 : (softOutline ? .86 : 1.0);
    final bar = floatingBar && !nested;
    rimFlow = dark
        ? (
            Colors.white.withValues(alpha: (bar ? .54 : .48) * scale),
            Colors.white.withValues(alpha: (bar ? .14 : .16) * scale),
            Colors.white.withValues(alpha: (bar ? .08 : .11) * scale),
            Colors.white.withValues(alpha: (bar ? .34 : .28) * scale),
          )
        : (
            Colors.white.withValues(alpha: (bar ? .96 : .90) * scale),
            Color.lerp(Colors.white, palette.primary, .45)!.withValues(alpha: (bar ? .22 : .28) * scale),
            palette.primary.withValues(alpha: (bar ? .11 : .14) * scale),
            Colors.white.withValues(alpha: (bar ? .72 : .64) * scale),
          );
  } else {
    rimSolid = dark
        ? Colors.white.withValues(alpha: nested ? .12 : .18)
        : palette.primary.withValues(alpha: nested ? .12 : (softOutline ? .14 : .20));
  }

  final shadows = role == CampusGlassRole.overlay && floating
      ? campusFloatingShadow
      : floatingBar
      ? (dark ? _darkBarShadow : _lightBarShadow)
      : null;

  return CampusLightGlassSpec(
    blur: blur,
    fill: fill,
    sheen: sheen,
    rimFlow: rimFlow,
    rimSolid: rimSolid,
    rimWidth: rimWidth,
    shadows: shadows,
  );
}

liquid.GlassQuality campusGlassQuality(CampusGlassTier tier) => switch (tier) {
  CampusGlassTier.full => liquid.GlassQuality.premium,
  CampusGlassTier.minimal ||
  CampusGlassTier.solid => liquid.GlassQuality.minimal,
};

// 供开关、滑杆使用的光学参数；饱和度统一锁在 1，杜绝任何档位派生第二层饱和度 BackdropFilter。
liquid.LiquidGlassSettings campusGlassSettings(
  CampusPalette palette,
  CampusGlassRole role,
  CampusGlassTier tier, {
  bool floating = false,
  bool pressed = false,
}) {
  final navigation = role == CampusGlassRole.navigation;
  final tint = (pressed ? palette.surfaceSelected : palette.glassTint)
      .withValues(
        alpha: switch (role) {
          CampusGlassRole.navigation => floating ? .48 : .62,
          CampusGlassRole.control => .74,
          CampusGlassRole.overlay => .82,
        },
      );
  final whiten = role == CampusGlassRole.overlay && !palette.isDark ? .65 : 0.0;
  final shadow = role == CampusGlassRole.overlay && floating ? campusFloatingShadow : null;
  if (tier == CampusGlassTier.full) {
    return (palette.isDark
            ? liquid.LiquidGlassSettings.ios27Dark
            : liquid.LiquidGlassSettings.ios27Light)
        .copyWith(
          glassColor: (pressed ? palette.surfaceSelected : palette.glassTint).withValues(
            alpha: switch (role) {
              CampusGlassRole.navigation => floating ? .30 : .40,
              CampusGlassRole.control => pressed ? .92 : .36,
              CampusGlassRole.overlay => .56,
            },
          ),
          thickness: switch (role) {
            CampusGlassRole.navigation => floating ? 32 : 20,
            CampusGlassRole.control => 16,
            CampusGlassRole.overlay => 24,
          },
          blur: 0,
          frostWeight: 1,
          chromaticAberration: 0,
          saturation: 1,
          frostOpacity: role == CampusGlassRole.overlay ? 1 : null,
          whitenStrength: whiten > 0 ? .8 : 0,
          whitenGated: false,
          shadowElevation: navigation && floating ? 1 : 0,
          shadow: shadow,
          platformViewFallbackColor: palette.glassFallback,
        );
  }
  return liquid.LiquidGlassSettings(
    glassColor: tint,
    thickness: navigation && floating ? 16 : 8,
    blur: navigation ? (floating ? 10 : 8) : 6,
    saturation: 1,
    refractiveIndex: navigation && floating ? 1.15 : 1.10,
    lightIntensity: navigation ? (floating ? .40 : .25) : .35,
    ambientStrength: navigation ? .12 : .16,
    chromaticAberration: 0,
    glowIntensity: 0,
    shadowElevation: navigation && floating ? 1 : 0,
    whitenStrength: whiten,
    whitenGated: false,
    shadow: shadow,
    platformViewFallbackColor: palette.glassFallback,
  );
}

const campusFloatingShadow = [BoxShadow(color: Color(0x24000000), blurRadius: 32, offset: Offset(0, 8))];
const _lightBarShadow = [
  BoxShadow(color: Color(0x10162434), blurRadius: 8, offset: Offset(0, 2)),
  BoxShadow(color: Color(0x16162434), blurRadius: 24, offset: Offset(0, 8)),
];
const _darkBarShadow = [
  BoxShadow(color: Color(0x30000000), blurRadius: 8, offset: Offset(0, 2)),
  BoxShadow(color: Color(0x38000000), blurRadius: 26, offset: Offset(0, 8)),
];
