import 'package:flutter/material.dart';

// [人工决策-2026-09-25 17:43:48] 配色是设备级完整色彩角色，默认苔灰；允许雾蓝、藕粉、暮紫、燕麦，不只替换按钮。
// [人工决策-2026-10-22 21:44:49] 默认配色改为雾蓝，取代上一条的「默认苔灰」（只改默认值、不动已存的设置，见 local/display_settings.dart 的 defaultPaletteId）；
// values.first 只是没有主题扩展时（测试）的兜底。
// [人工决策-2026-10-27 20:11:01] 删掉苔灰（用户要求），剩四套，选择顺序不变；存着苔灰的换成雾蓝，见 local/display_settings.dart 的 paletteIds。
class CampusPalette extends ThemeExtension<CampusPalette> {
  const CampusPalette({
    required this.id,
    required this.label,
    required this.primary,
    required this.accent,
    required this.backgroundTop,
    required this.backgroundBottom,
    required this.surface,
    required this.surfaceSelected,
    required this.onSurface,
    required this.onSurfaceVariant,
    required this.outline,
    required this.outlineSubtle,
    required this.glassTint,
    required this.glassFallback,
    required this.fogSage,
    required this.fogChampagne,
    required this.fogPearl,
    this.brightness = Brightness.light,
    this.onPrimary = Colors.white,
    this.danger = const Color(0xFFBA1A1A),
    this.onDanger = Colors.white,
    this.surfaceBorder = const Color(0xB8FFFFFF),
  });
  final String id;
  final String label;
  final Color primary;
  // [人工决策-2026-10-04 16:08:17] 开关、滑杆、复选框与强调按钮用各配色专属的鲜亮激活色 accent，不用文字主色；色值见各配色。用户实测确认。
  // 控件激活色：开关开启轨道、滑杆已选段（同鸿蒙 component_activated、iOS 开关 onTintColor），与文字主色分开。
  // primary 为文字可读压得深而灰，铺成大块轨道发闷；accent 同色系、更鲜亮。也是强调按钮的底色，白字对它不低于 4.5:1。
  final Color accent;
  final Brightness brightness;
  final Color onPrimary;
  final Color danger;
  final Color onDanger;
  final Color surfaceBorder;
  bool get isDark => brightness == Brightness.dark;
  // 破坏性操作按钮的红底（白字不低于 4.5:1）；深色下的 danger 是给深底文字用的浅红，压不住白字。
  Color get dangerFill => isDark ? const Color(0xFFC63A31) : danger;
  // [人工决策-2026-12-29 21:46:00] 内容行未读点在普通和选中底上都要清晰。白字角标仍用 dangerFill。
  Color get unreadMark => isDark ? const Color(0xFFF87171) : danger;
  // 激活色作大号强调文字（如快开课时的倒计时数字）：浅色就是 accent；深色的 accent 是给白字垫底的，压在深卡片上只有约 2.8:1，
  // 向正文色混 35% 后八套配色（四套各分浅深）对卡片底都不低于 4.5:1（test/dark_mode_test.dart 守护）。
  Color get accentText => isDark ? Color.lerp(accent, onSurface, .35)! : accent;
  // 鸿蒙 HdsTabs 底栏当前项着色（图标与半粗体标签直染，不套内层胶囊框）：保留各配色鲜明色相，
  // 浅色略压深、深色提亮，八套配色在悬浮光感玻璃、实色退路与页面底色上对比度均不低于 4.5:1。
  Color get navAccent => isDark
      ? Color.lerp(accent, Colors.white, .38)!
      : Color.lerp(accent, const Color(0xFF0A121C), .22)!;
  // [人工决策-2026-11-16 13:18:05] 选中着色（用户：选择框选中后太不显眼，选「着色选中」，同淘宝、美团的筛选标签）：浅激活色底 selectedFill、
  // 激活色实线细边 selectedEdge、主色文字 primary（激活色作 14 号字压在选中底上只有 3.2–4.3:1，主色八套都在 4.9:1 以上）；
  // 仍不带对号（11-11 那条），字重不变免得选中时变宽、同行的挪位置。选择标签、选择卡片（配色、字体）与菜单选中项共用（test/dark_mode_test.dart 守护对比度）。
  Color get selectedFill => accent.withValues(alpha: isDark ? .24 : .12);
  BorderSide selectedEdge({double width = 1.5}) => BorderSide(color: accentText, width: width, strokeAlign: BorderSide.strokeAlignOutside);
  // 提醒色（如「刚发起」的小圆点）：只读状态标记，与主色、警示红都区分开；深色下提亮一档保证在深底上醒目。
  Color get attention => isDark ? const Color(0xFFFBBF24) : const Color(0xFFF59E0B);
  // 提醒色当文字、小图标与小圆点用（快递身份码的倒计时、学习通「刚发起」、字号超出推荐的提示）：浅色的 attention 对卡片底只有约 2:1，
  // 文字与小标记改用压深的琥珀，八套配色的卡片底与全屏白底都不低于 4.5:1（test/dark_mode_test.dart 守护）；深色沿用 attention。
  // 游戏插画里的 attention 填色（企鹅嘴、球、船）不换。
  Color get attentionText => isDark ? attention : const Color(0xFFB45309);
  // 排行榜奖牌用实色底，名次数字与底色成对使用，深浅主题共用。
  Color get medalGold => const Color(0xFFF5C445);
  Color get medalGoldForeground => const Color(0xFF2A1C00);
  Color get medalSilver => const Color(0xFFD3DAE2);
  Color get medalSilverForeground => const Color(0xFF1D232A);
  Color get medalBronze => const Color(0xFFD9965B);
  Color get medalBronzeForeground => const Color(0xFF2A1600);
  // 标签色（如学习通的账号标签）：只给标签小图标着色，名字仍用正文色；各套配色共用，浅色深、深色亮，
  // 对卡片底都不低于 3:1（图形元素的对比度要求），由 test/dark_mode_test.dart 守护。顺序即存储里的序号，只能在末尾追加。
  List<Color> get tagColors => isDark ? _darkTagColors : _lightTagColors;
  static const _lightTagColors = [Color(0xFFDC2626), Color(0xFFC2410C), Color(0xFF15803D), Color(0xFF0F766E), Color(0xFF2563EB), Color(0xFF7C3AED)];
  static const _darkTagColors = [Color(0xFFF87171), Color(0xFFFB923C), Color(0xFF4ADE80), Color(0xFF2DD4BF), Color(0xFF60A5FA), Color(0xFFA78BFA)];
  final Color backgroundTop;
  final Color backgroundBottom;
  final Color surface;
  final Color surfaceSelected;
  final Color onSurface;
  final Color onSurfaceVariant;
  final Color outline;
  final Color outlineSubtle;
  final Color glassTint;
  final Color glassFallback;
  final Color fogSage;
  final Color fogChampagne;
  // [人工决策-2026-09-25 20:18:09] 五套主题保留；云雾加入主题适配的珠光冷暖层次，不改变文字、卡片遮色或用户显示设置。
  final Color fogPearl;
  static CampusPalette of(BuildContext context) =>
      Theme.of(context).extension<CampusPalette>() ?? values.first;
  static CampusPalette byId(
    String id, {
    Brightness brightness = Brightness.light,
  }) => (brightness == Brightness.dark ? darkValues : values).firstWhere(
    (palette) => palette.id == id,
  );
  static List<CampusPalette> forBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? darkValues : values;
  static const values = [
    CampusPalette(
      id: 'mist',
      label: '雾蓝',
      primary: Color(0xFF3F566C),
      accent: Color(0xFF3377BE),
      backgroundTop: Color(0xFFEFF3F5),
      backgroundBottom: Color(0xFFDFE7EE),
      surface: Color(0xFFF6F9FC),
      surfaceSelected: Color(0xFFD7E4F0),
      onSurface: Color(0xFF252D36),
      onSurfaceVariant: Color(0xFF4F5D6A),
      outline: Color(0xFF778794),
      outlineSubtle: Color(0xFFCDD8E2),
      glassTint: Color(0xFFEDF3F9),
      glassFallback: Color(0xFFE5ECF3),
      fogSage: Color(0xFF9DCBE0),
      fogChampagne: Color(0xFFE2BDD0),
      fogPearl: Color(0xFFBEC1E4),
    ),
    CampusPalette(
      id: 'rose',
      label: '藕粉',
      primary: Color(0xFF76525F),
      accent: Color(0xFFBA5075),
      backgroundTop: Color(0xFFF6F0F0),
      backgroundBottom: Color(0xFFEEDFE3),
      surface: Color(0xFFFCF7F8),
      surfaceSelected: Color(0xFFEBD7E0),
      onSurface: Color(0xFF33292E),
      onSurfaceVariant: Color(0xFF66545D),
      outline: Color(0xFF987C87),
      outlineSubtle: Color(0xFFE1CCD3),
      glassTint: Color(0xFFF5EBEF),
      glassFallback: Color(0xFFF0E4E8),
      fogSage: Color(0xFFE5BACE),
      fogChampagne: Color(0xFFE8C7AB),
      fogPearl: Color(0xFF90CDE6),
    ),
    CampusPalette(
      id: 'dusk',
      label: '暮紫',
      primary: Color(0xFF605275),
      accent: Color(0xFF7558C2),
      backgroundTop: Color(0xFFF2F0F7),
      backgroundBottom: Color(0xFFE5DFEF),
      surface: Color(0xFFF9F7FC),
      surfaceSelected: Color(0xFFE1D7EE),
      onSurface: Color(0xFF2E2937),
      onSurfaceVariant: Color(0xFF5D546B),
      outline: Color(0xFF8C7F9C),
      outlineSubtle: Color(0xFFD6CDE3),
      glassTint: Color(0xFFF0ECF8),
      glassFallback: Color(0xFFEAE4F2),
      fogSage: Color(0xFFC4B2DF),
      fogChampagne: Color(0xFFE2BED0),
      fogPearl: Color(0xFFACCDD8),
    ),
    CampusPalette(
      id: 'oat',
      label: '燕麦',
      primary: Color(0xFF70563A),
      accent: Color(0xFFA8652A),
      backgroundTop: Color(0xFFF6F2EA),
      backgroundBottom: Color(0xFFECE1D0),
      surface: Color(0xFFFCF9F2),
      surfaceSelected: Color(0xFFEBDDCA),
      onSurface: Color(0xFF342D24),
      onSurfaceVariant: Color(0xFF64594B),
      outline: Color(0xFF95836B),
      outlineSubtle: Color(0xFFDFD2BF),
      glassTint: Color(0xFFF4EDE0),
      glassFallback: Color(0xFFEFE6D8),
      fogSage: Color(0xFFE2C39D),
      fogChampagne: Color(0xFFBDD0B5),
      fogPearl: Color(0xFFC8BADE),
    ),
  ];
  // [人工决策-2026-09-27 18:22:49] 五套暗色独立设计基底、抬升面与低亮度雾光，不反色；完整显示设置仍属设备。
  static const darkValues = [
    CampusPalette(
      id: 'mist',
      label: '雾蓝',
      brightness: Brightness.dark,
      onPrimary: Color(0xFF15201A),
      danger: Color(0xFFFFB4AB),
      onDanger: Color(0xFF4B1814),
      surfaceBorder: Color(0x385C7082),
      primary: Color(0xFFB4D1EA),
      accent: Color(0xFF3677BB),
      backgroundTop: Color(0xFF141A22),
      backgroundBottom: Color(0xFF1A2430),
      surface: Color(0xFF263340),
      surfaceSelected: Color(0xFF34485A),
      onSurface: Color(0xFFE4ECF4),
      onSurfaceVariant: Color(0xFFB8C8D8),
      outline: Color(0xFF839FB7),
      outlineSubtle: Color(0xFF425A70),
      glassTint: Color(0xFF2D4051),
      glassFallback: Color(0xFF2B3948),
      fogSage: Color(0xFF28596C),
      fogChampagne: Color(0xFF59465C),
      fogPearl: Color(0xFF424C73),
    ),
    CampusPalette(
      id: 'rose',
      label: '藕粉',
      brightness: Brightness.dark,
      onPrimary: Color(0xFF15201A),
      danger: Color(0xFFFFB4AB),
      onDanger: Color(0xFF4B1814),
      surfaceBorder: Color(0x385C7082),
      primary: Color(0xFFE6C0D0),
      accent: Color(0xFFBD4F77),
      backgroundTop: Color(0xFF21181D),
      backgroundBottom: Color(0xFF2B2027),
      surface: Color(0xFF3B2D35),
      surfaceSelected: Color(0xFF513A46),
      onSurface: Color(0xFFF2E6EB),
      onSurfaceVariant: Color(0xFFD4BFC9),
      outline: Color(0xFFB38C9D),
      outlineSubtle: Color(0xFF654753),
      glassTint: Color(0xFF45323D),
      glassFallback: Color(0xFF3C2D35),
      fogSage: Color(0xFF634352),
      fogChampagne: Color(0xFF645040),
      fogPearl: Color(0xFF345465),
    ),
    CampusPalette(
      id: 'dusk',
      label: '暮紫',
      brightness: Brightness.dark,
      onPrimary: Color(0xFF15201A),
      danger: Color(0xFFFFB4AB),
      onDanger: Color(0xFF4B1814),
      surfaceBorder: Color(0x385C7082),
      primary: Color(0xFFD4C4EF),
      accent: Color(0xFF7D62CC),
      backgroundTop: Color(0xFF1B1824),
      backgroundBottom: Color(0xFF252030),
      surface: Color(0xFF332D40),
      surfaceSelected: Color(0xFF493C5B),
      onSurface: Color(0xFFEBE6F4),
      onSurfaceVariant: Color(0xFFC9BEDB),
      outline: Color(0xFFA191BA),
      outlineSubtle: Color(0xFF574B6C),
      glassTint: Color(0xFF3D344E),
      glassFallback: Color(0xFF342C43),
      fogSage: Color(0xFF514064),
      fogChampagne: Color(0xFF5C4257),
      fogPearl: Color(0xFF335763),
    ),
    CampusPalette(
      id: 'oat',
      label: '燕麦',
      brightness: Brightness.dark,
      onPrimary: Color(0xFF15201A),
      danger: Color(0xFFFFB4AB),
      onDanger: Color(0xFF4B1814),
      surfaceBorder: Color(0x385C7082),
      primary: Color(0xFFE2CBAC),
      accent: Color(0xFFA3662F),
      backgroundTop: Color(0xFF201B15),
      backgroundBottom: Color(0xFF29231B),
      surface: Color(0xFF383026),
      surfaceSelected: Color(0xFF4C4030),
      onSurface: Color(0xFFF1EADD),
      onSurfaceVariant: Color(0xFFCDBFA8),
      outline: Color(0xFFAA9678),
      outlineSubtle: Color(0xFF5F513E),
      glassTint: Color(0xFF413729),
      glassFallback: Color(0xFF383024),
      fogSage: Color(0xFF62503A),
      fogChampagne: Color(0xFF435940),
      fogPearl: Color(0xFF55455F),
    ),
  ];
  @override
  CampusPalette copyWith({
    Color? primary,
    Color? accent,
    Color? backgroundTop,
    Color? backgroundBottom,
    Color? surface,
    Color? surfaceSelected,
    Color? onSurface,
    Color? onSurfaceVariant,
    Color? outline,
    Color? outlineSubtle,
    Color? glassTint,
    Color? glassFallback,
    Color? fogSage,
    Color? fogChampagne,
    Color? fogPearl,
    Color? onPrimary,
    Color? danger,
    Color? onDanger,
    Color? surfaceBorder,
  }) => CampusPalette(
    id: id,
    label: label,
    brightness: brightness,
    onPrimary: onPrimary ?? this.onPrimary,
    danger: danger ?? this.danger,
    onDanger: onDanger ?? this.onDanger,
    surfaceBorder: surfaceBorder ?? this.surfaceBorder,
    primary: primary ?? this.primary,
    accent: accent ?? this.accent,
    backgroundTop: backgroundTop ?? this.backgroundTop,
    backgroundBottom: backgroundBottom ?? this.backgroundBottom,
    surface: surface ?? this.surface,
    surfaceSelected: surfaceSelected ?? this.surfaceSelected,
    onSurface: onSurface ?? this.onSurface,
    onSurfaceVariant: onSurfaceVariant ?? this.onSurfaceVariant,
    outline: outline ?? this.outline,
    outlineSubtle: outlineSubtle ?? this.outlineSubtle,
    glassTint: glassTint ?? this.glassTint,
    glassFallback: glassFallback ?? this.glassFallback,
    fogSage: fogSage ?? this.fogSage,
    fogChampagne: fogChampagne ?? this.fogChampagne,
    fogPearl: fogPearl ?? this.fogPearl,
  );
  @override
  CampusPalette lerp(covariant CampusPalette? other, double t) {
    if (other == null) return this;
    Color blend(Color a, Color b) => Color.lerp(a, b, t)!;
    return CampusPalette(
      id: other.id,
      label: other.label,
      brightness: t < .5 ? brightness : other.brightness,
      onPrimary: blend(onPrimary, other.onPrimary),
      danger: blend(danger, other.danger),
      onDanger: blend(onDanger, other.onDanger),
      surfaceBorder: blend(surfaceBorder, other.surfaceBorder),
      primary: blend(primary, other.primary),
      accent: blend(accent, other.accent),
      backgroundTop: blend(backgroundTop, other.backgroundTop),
      backgroundBottom: blend(backgroundBottom, other.backgroundBottom),
      surface: blend(surface, other.surface),
      surfaceSelected: blend(surfaceSelected, other.surfaceSelected),
      onSurface: blend(onSurface, other.onSurface),
      onSurfaceVariant: blend(onSurfaceVariant, other.onSurfaceVariant),
      outline: blend(outline, other.outline),
      outlineSubtle: blend(outlineSubtle, other.outlineSubtle),
      glassTint: blend(glassTint, other.glassTint),
      glassFallback: blend(glassFallback, other.glassFallback),
      fogSage: blend(fogSage, other.fogSage),
      fogChampagne: blend(fogChampagne, other.fogChampagne),
      fogPearl: blend(fogPearl, other.fogPearl),
    );
  }
}
