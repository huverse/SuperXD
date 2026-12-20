import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_glass_button.dart';

// 越界与 iOS、鸿蒙一致用弹性回弹，只平移内容。Android 默认的拉伸越界会给整个列表套图像滤镜，
// 列表里的玻璃在滤镜下取不到背景，拉到边缘或快速甩到边缘时就退成底色实板。显式指定夹紧的列表（今天页切日）不受影响。
// [人工决策-2026-10-03 19:52:06] 保留弹性回弹，取代设计文档旧的“页面与列表不做弹性过冲”；列表 stagger 与转场弹簧仍不做。
class _CampusBouncingScrollPhysics extends BouncingScrollPhysics {
  const _CampusBouncingScrollPhysics({super.parent, super.decelerationRate});

  @override
  _CampusBouncingScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _CampusBouncingScrollPhysics(parent: buildParent(ancestor), decelerationRate: decelerationRate);

  // 临界阻尼快速收尾：越界回弹干脆到位，不拖一段近一秒的亚像素蠕动尾巴阻塞列表末尾控件的首按命中。
  @override
  SpringDescription get spring => SpringDescription.withDampingRatio(mass: .5, stiffness: 200, ratio: 1);

  @override
  Tolerance toleranceFor(ScrollMetrics position) {
    final base = super.toleranceFor(position);
    return Tolerance(velocity: math.max(base.velocity, 20), distance: base.distance, time: base.time);
  }
}

class CampusScrollBehavior extends MaterialScrollBehavior {
  const CampusScrollBehavior();
  @override
  ScrollPhysics getScrollPhysics(BuildContext context) => const _CampusBouncingScrollPhysics();
  @override
  Widget buildOverscrollIndicator(BuildContext context, Widget child, ScrollableDetails details) => child;
  // iOS 惯例：拖动滚动区时收起键盘（同系统的设置与信息）；安卓照旧不收。
  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(BuildContext context) =>
      getPlatform(context) == TargetPlatform.iOS ? ScrollViewKeyboardDismissBehavior.onDrag : ScrollViewKeyboardDismissBehavior.manual;
}

// fontFamily 为空是系统字体（iOS 的「系统字体」）。
ThemeData campusTheme({CampusPalette? palette, String? fontFamily = 'Maple Mono NF CN'}) {
  final colors = palette ?? CampusPalette.values.first;
  final scheme = ColorScheme.fromSeed(
    seedColor: colors.primary,
    brightness: colors.brightness,
    primary: colors.primary,
    onPrimary: colors.onPrimary,
    secondary: colors.primary,
    onSecondary: colors.onPrimary,
    error: colors.danger,
    onError: colors.onDanger,
    surface: colors.surface,
    onSurface: colors.onSurface,
    onSurfaceVariant: colors.onSurfaceVariant,
    outline: colors.outline,
    outlineVariant: colors.outlineSubtle,
    surfaceContainerLow: colors.surface,
    surfaceContainer: colors.glassFallback,
    surfaceContainerHigh: colors.glassTint,
    surfaceContainerHighest: colors.surfaceSelected,
  );
  return ThemeData(
    useMaterial3: true,
    // [人工决策-2026-10-03 18:10:44] 按压反馈同 iOS：按下整块变暗（深色下按 iOS 惯例是浅一档的灰），松手淡出；不用 Material 3 在手指处扩散的水波（InkSparkle 呈一团模糊灰斑）。
    splashFactory: NoSplash.splashFactory,
    highlightColor: colors.onSurface.withValues(alpha: colors.isDark ? .12 : .10),
    extensions: [colors],
    // [人工决策-2026-09-25 17:43:48] Maple仍为默认，可选内置Noto Serif SC；全局字体和测量口径一致，不引入在线字体。
    // 其中「内置」「不引入在线字体」两处已被 2026-11-10 的字体包决定取代（用户选定衬线改为选用时从自建中转下载、核对哈希后注册，见 lib/domain/font_pack.dart）；Maple 仍随包、仍是默认。
    fontFamily: fontFamily,
    dialogTheme: DialogThemeData(backgroundColor: colors.surface, surfaceTintColor: Colors.transparent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)), titleTextStyle: TextStyle(fontFamily: fontFamily, fontSize: CampusFontSize.dialogTitle, fontWeight: FontWeight.w600, color: colors.onSurface), contentTextStyle: TextStyle(fontFamily: fontFamily, fontSize: CampusFontSize.body, color: colors.onSurface)),
    datePickerTheme: DatePickerThemeData(locale: Locale('zh', 'CN'), backgroundColor: colors.surface, surfaceTintColor: Colors.transparent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24))),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: colors.surface, shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24)))),
    popupMenuTheme: PopupMenuThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
    // 弹层或内容卡内独立的列表项。贴边分组由 CampusSurface、CampusSliverCard 统一裁外角。
    listTileTheme: const ListTileThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(CampusGap.medium)))),
    chipTheme: ChipThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)), backgroundColor: colors.surface, selectedColor: colors.surfaceSelected, disabledColor: colors.glassFallback, checkmarkColor: colors.primary, side: BorderSide(color: colors.outline), labelStyle: TextStyle(fontFamily: fontFamily, fontSize: CampusFontSize.secondary, fontWeight: FontWeight.w600, color: colors.onSurface)),
    // 复选框选中与开关开启同为控件激活色 accent（同鸿蒙 component_activated）；对勾同强调按钮的白字（深色的 onPrimary 是墨绿黑，压在激活色上只有约 3.6:1）。
    checkboxTheme: CheckboxThemeData(checkColor: const WidgetStatePropertyAll(Colors.white), fillColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? colors.accent : colors.surface), side: BorderSide(color: colors.outline, width: 1.5), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5))),
    // 次要按钮（同 iOS、鸿蒙的灰底次要按钮）：内容区为中性浅底胶囊配主色字、不加描边；导航层与浮层里仍是玻璃。
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.primary,
        iconColor: colors.primary,
        disabledForegroundColor: colors.onSurfaceVariant,
        disabledIconColor: colors.onSurfaceVariant,
        overlayColor: colors.primary.withValues(alpha: .08),
        side: BorderSide.none,
        shape: StadiumBorder(),
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        minimumSize: Size(40, 38),
        tapTargetSize: MaterialTapTargetSize.padded,
        textStyle: TextStyle(fontFamily: fontFamily, fontSize: CampusFontSize.body, fontWeight: FontWeight.w500, height: 1.25),
        backgroundBuilder: (context, states, child) => CampusGlassButtonSurface(states: states, neutral: true, child: child!),
      ),
    ),
    // 文字按钮与次要按钮同一形态（中性胶囊）：只有文字的按钮看着像普通标签，认不出能点；句中的链接改用 campusLink。
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: colors.primary,
        iconColor: colors.primary,
        disabledForegroundColor: colors.onSurfaceVariant,
        disabledIconColor: colors.onSurfaceVariant,
        overlayColor: colors.primary.withValues(alpha: .08),
        shape: StadiumBorder(),
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        minimumSize: Size(40, 38),
        tapTargetSize: MaterialTapTargetSize.padded,
        textStyle: TextStyle(fontFamily: fontFamily, fontSize: CampusFontSize.body, fontWeight: FontWeight.w500, height: 1.25),
        backgroundBuilder: (context, states, child) => CampusGlassButtonSurface(states: states, neutral: true, child: child!),
      ),
    ),
    colorScheme: scheme,
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: colors.surface,
    // [人工决策-2026-10-06 15:46:09] 二级页顶栏统一：返回图标与内容左边距 16 对齐（AppBar 前导区 56），标题紧跟其后从 56 起；自绘顶栏（课表、成绩、协议）同此，用户选定。
    appBarTheme: AppBarTheme(titleSpacing: 0, backgroundColor: Colors.transparent, surfaceTintColor: Colors.transparent, elevation: 0, scrolledUnderElevation: 0, foregroundColor: colors.onSurface, systemOverlayStyle: campusSystemOverlay(colors)),
    cardTheme: CardThemeData(color: colors.surface.withValues(alpha: .91), surfaceTintColor: Colors.transparent, elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: colors.surfaceBorder))),
    pageTransitionsTheme: PageTransitionsTheme(builders: {for (final platform in TargetPlatform.values) platform: CampusPageTransitions()}),
    snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, backgroundColor: colors.onSurface, contentTextStyle: TextStyle(color: colors.surface), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: colors.primary),
    textTheme: TextTheme(
      bodySmall: TextStyle(fontSize: CampusFontSize.secondary, color: colors.onSurfaceVariant),
      labelMedium: TextStyle(fontSize: CampusFontSize.secondary),
      labelSmall: TextStyle(fontSize: CampusFontSize.secondary),
      // 底栏根页的大标题（同 iOS Large Title、鸿蒙根页大标题），推入的二级页仍用 titleLarge。
      headlineMedium: TextStyle(fontSize: CampusFontSize.headline, fontWeight: FontWeight.w600, color: colors.onSurface, height: 32 / 26),
      titleLarge: TextStyle(fontSize: CampusFontSize.title, fontWeight: FontWeight.w600, color: colors.onSurface, height: 24 / 18),
      titleMedium: TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600, color: colors.onSurface, height: 24 / 16),
      bodyLarge: TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w500, color: colors.onSurface, height: 24 / 16),
      bodyMedium: TextStyle(fontSize: CampusFontSize.secondary, fontWeight: FontWeight.w500, color: colors.onSurfaceVariant, height: 20 / 14),
      labelLarge: TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600, color: colors.onSurface),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Colors.transparent,
        foregroundColor: colors.primary,
        iconColor: colors.primary,
        disabledBackgroundColor: Colors.transparent,
        disabledForegroundColor: colors.onSurfaceVariant,
        disabledIconColor: colors.onSurfaceVariant,
        overlayColor: colors.primary.withValues(alpha: .08),
        elevation: 0,
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        alignment: Alignment.center,
        minimumSize: Size(40, 38),
        tapTargetSize: MaterialTapTargetSize.padded,
        visualDensity: VisualDensity.standard,
        shape: StadiumBorder(),
        textStyle: TextStyle(fontFamily: fontFamily, fontSize: CampusFontSize.body, fontWeight: FontWeight.w500, height: 1.25),
        backgroundBuilder: campusButtonBackground,
      ),
    ),
    // 描边框浮动标签凸出上边框且随字号增长：带标签的输入框/下拉框上方用campusFieldGap，选择标签换行行距8dp，固定高度容器不得裁切随字号变化的文字。
    // [人工决策-2026-11-17 21:24:25] 输入框边框改用轮廓色 outline（用户从三种对比图里选定，同 Material 3 描边输入框）：输入框底色与卡片同色，
    // 边界只靠这条线，原来的 outlineSubtle 对卡片底只有 1.35–1.82:1，亮处看不出框；outline 八套配色对卡片底都在 3.4:1 以上（组件边界要 3:1，
    // test/dark_mode_test.dart 守护）。聚焦时主色加粗到 2，和平时分得开。没选灰底无边框（像按钮的色调胶囊）。
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.surface,
      contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      hintStyle: TextStyle(fontSize: 16, color: colors.onSurfaceVariant),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.outline),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.outline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.primary, width: 2),
      ),
    ),
  );
}

// [人工决策-2026-09-29 01:15:11] 导航栏全透明透出背景，三键导航也关闭系统半透明遮罩；内容避让导航栏，按键明暗随主题保证对比度。
// 带浮动标签的描边框上方间距：实测标签凸出约5.9dp×字号倍率，间距按同一字号放大，任何字号都留出余量。
double campusFieldGap(BuildContext context) => MediaQuery.textScalerOf(context).scale(16);

SystemUiOverlayStyle campusSystemOverlay(CampusPalette palette) => (palette.isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
  statusBarColor: Colors.transparent,
  systemNavigationBarColor: Colors.transparent,
  systemNavigationBarIconBrightness: palette.isDark ? Brightness.light : Brightness.dark,
  systemNavigationBarContrastEnforced: false,
);

class CampusBackground extends StatelessWidget {
  const CampusBackground({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 背景统一由MaterialApp上方的CampusAtmosphere绘制，避免各路由重复循环与遮挡。
    return child;
  }
}
