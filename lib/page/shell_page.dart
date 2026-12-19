import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/application/developer_notes.dart';
import 'package:superxd/social/social_service.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_side_drawer.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/status_bar_scroll.dart';

export 'package:superxd/theme/campus_navigation_bar.dart' show CampusBarJellyMetrics, HarmonyBarLightPainter;

class ShellPage extends StatelessWidget {
  const ShellPage({super.key, required this.navigationShell, this.social, this.notes, this.revealed, this.reveal, this.drawer});
  final StatefulNavigationShell navigationShell;
  // 私信未读数显示在“消息”上；为空时不显示。
  final SocialService? social;
  // 开发者的话有没读的信时“我的”上一个小圆点（人工决策见 domain/developer_note.dart）。
  final DeveloperNotes? notes;
  // 开屏是否走完（系统底栏在 Flutter 之上，开屏未开始溶解时不出现）；为空当作没有开屏。
  final ValueListenable<bool>? revealed;
  // 开屏溶解进度（0–1）：供原生底栏随开屏淡出同步显形；为空时沿用 revealed。
  final ValueListenable<double>? reveal;
  // 今天页的侧栏（人工决策见 side_drawer.dart）：只在今天这一栏能拉出，整个壳（含底栏）跟着往右推；为空没有侧栏。
  final Widget? drawer;
  // iOS 26 起用系统底栏，更早的 iOS 与安卓用自绘的悬浮玻璃底栏（[人工决策] 见 theme/native_glass.dart 的 campusSystemTabBar）。
  @override
  Widget build(BuildContext context) {
    if (!campusOhos && !campusSystemTabBar) return _layout(context);
    return ListenableBuilder(
      listenable: campusOhos ? Listenable.merge([campusOhosApiChanges, _nativeBarHeight]) : _nativeBarHeight,
      builder: (context, _) => _layout(context, nativeHeight: campusSystemTabBar
          ? (_nativeBarHeight.value ?? 49 + MediaQuery.paddingOf(context).bottom)
          : null),
    );
  }

  Widget _layout(BuildContext context, {double? nativeHeight}) {
    final permanent = campusOhos && drawer != null && MediaQuery.sizeOf(context).width >= 840;
    if (permanent) nativeHeight = null;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final barHeight = DragNavigationBar.heightOf(context) + 8;
    final bottom = MediaQuery.paddingOf(context).bottom + 12;
    // 底栏上方都多留 12：回今天胶囊、列表末项同底栏之间的间隙（today_page.dart 10-05 的人工决策：可见间隙约 18dp）；
    // iOS 原来只留系统底栏的总高，胶囊几乎贴着底栏（10-27 真机截图约 6pt）。
    final reserved = keyboard ? 0.0 : (nativeHeight ?? barHeight + bottom) + 12;
    // [人工决策-2026-09-29 04:01:38] 四项底栏悬浮于安全区之上；内容层延伸到玻璃下方透出，底栏占位作为底部安全区交给各页，末项滚到底仍停在底栏上方；拖动仍仅预览，松手提交一次。
    // [人工决策-2026-10-19 17:55:48] 在服务、消息、我的按返回键先回到「今天」，在「今天」再按才退出（用户选定，同 Material 底部导航与 Google 相册、YouTube）。
    // iOS 上底栏是挂在 Flutter 视图上的系统 UITabBar（悬浮、按住拖动的放大镜都由系统做，[人工决策] 见 theme/native_glass.dart），内容照样延伸到栏下、留出栏的总高；
    // 键盘弹出时系统键盘盖住它，不拆掉重建。
    return PopScope(
      canPop: navigationShell.currentIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) navigationShell.goBranch(0);
      },
      // 底栏是提示条的锚点（theme 的 CampusToastAnchor）：提示条停在底栏上方，不挡住它。
      // 顶栏按钮与悬浮底栏分处分支内外、纵距横跨整屏且模糊半径不同：顶栏由 CampusTopBar 自行持有稳定 BackdropKey，
      // 避免跨 AnimatedBranches 共享同一键导致底栏采样到切栏前旧帧缓冲或迫使引擎扩窗全屏模糊。
      child: _drawer(context, permanent, Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            // 结构固定只换数据，键盘弹出时不重建分支导航状态。
            Positioned.fill(
              child: Builder(builder: (context) {
                final body = MediaQuery.of(context);
                return MediaQuery(
                  data: keyboard ? body : body.copyWith(padding: body.padding.copyWith(bottom: reserved), viewPadding: body.viewPadding.copyWith(bottom: reserved)),
                  child: navigationShell,
                );
              }),
            ),
            if (nativeHeight != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: nativeHeight,
                child: CampusToastAnchor(child: _ShellBadges(
                  social: social,
                  notes: notes,
                  builder: (context, unread, dot) => NativeTabBar(
                    selected: navigationShell.currentIndex,
                    tint: CampusPalette.of(context).primary,
                    items: [
                      for (final (index, item) in _shellItems.indexed)
                        NativeTabItem(
                          title: item.label,
                          icon: item.icon,
                          selectedIcon: item.selectedIcon,
                          badge: index == 2 ? unread : 0,
                          dot: index == 3 && dot,
                          accessibilityValue: index == 2 && unread > 0 ? '$unread 条未读' : index == 3 && dot ? '有新的' : null,
                        ),
                    ],
                    onSelected: (index) => index != navigationShell.currentIndex ? navigationShell.goBranch(index) : _reselect(index),
                    onHeight: (height) => _nativeBarHeight.value = height,
                    revealed: revealed,
                    reveal: reveal,
                    shift: CampusSideDrawer.maybeOf(context)?.shift,
                  ),
                )),
              ),
            if (nativeHeight == null)
              Positioned(
                left: 16,
                right: 16,
                bottom: bottom,
                child: Offstage(
                  offstage: keyboard,
                  child: TickerMode(
                    enabled: !keyboard,
                    child: IgnorePointer(
                      ignoring: keyboard,
                      child: ExcludeSemantics(
                        excluding: keyboard,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 620),
                            child: CampusToastAnchor(
                              enabled: !keyboard,
                              child: _ShellBadges(
                                social: social,
                                notes: notes,
                                builder: (context, unread, dot) => DragNavigationBar(
                                  selected: navigationShell.currentIndex,
                                  badges: [0, 0, unread, 0],
                                  dots: [false, false, false, dot],
                                  onSelected: (index) {
                                    if (index != navigationShell.currentIndex) {
                                      navigationShell.goBranch(index);
                                    }
                                  },
                                  // iOS 16–18 与鸿蒙 API 17–22 用的也是这条自绘底栏，保留再点当前项回首页或滚回顶部；安卓不变。
                                  onReselected: campusIos || campusOhos ? _reselect : null,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      )),
    );
  }

  Widget _drawer(BuildContext context, bool permanent, Widget shell) => switch (drawer) {
    final drawer? when permanent => Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(width: 280, child: drawer),
      VerticalDivider(width: 1, thickness: 1, color: Theme.of(context).colorScheme.outlineVariant),
      Expanded(child: LayoutBuilder(builder: (context, constraints) {
        final media = MediaQuery.of(context);
        return MediaQuery(data: media.copyWith(size: constraints.biggest), child: shell);
      })),
    ]),
    final drawer? => CampusSideDrawer(enabled: navigationShell.currentIndex == 0, drawer: drawer, child: shell),
    null => shell,
  };
}

// iOS 系统底栏的总高（含底部安全区），由原生按系统排好的样子量好报上来；量到之前按 49 加底部安全区留位置。
final _nativeBarHeight = ValueNotifier<double?>(null);

// 只在私信未读数或开发者的话小圆点真的变了时重建底栏（忽略好友状态刷新、发送心跳等无关通知）。
class _ShellBadges extends StatefulWidget {
  const _ShellBadges({required this.social, required this.notes, required this.builder});
  final SocialService? social;
  final DeveloperNotes? notes;
  final Widget Function(BuildContext context, int unread, bool dot) builder;

  @override
  State<_ShellBadges> createState() => _ShellBadgesState();
}

class _ShellBadgesState extends State<_ShellBadges> {
  late int _unread = widget.social?.unread ?? 0;
  late bool _dot = widget.notes?.unread ?? false;

  @override
  void initState() {
    super.initState();
    widget.social?.addListener(_check);
    widget.notes?.addListener(_check);
  }

  @override
  void didUpdateWidget(_ShellBadges oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.social != widget.social) {
      oldWidget.social?.removeListener(_check);
      widget.social?.addListener(_check);
    }
    if (oldWidget.notes != widget.notes) {
      oldWidget.notes?.removeListener(_check);
      widget.notes?.addListener(_check);
    }
    _unread = widget.social?.unread ?? 0;
    _dot = widget.notes?.unread ?? false;
  }

  @override
  void dispose() {
    widget.social?.removeListener(_check);
    widget.notes?.removeListener(_check);
    super.dispose();
  }

  void _check() {
    final unread = widget.social?.unread ?? 0;
    final dot = widget.notes?.unread ?? false;
    if (unread == _unread && dot == _dot) return;
    if (mounted) {
      setState(() {
        _unread = unread;
        _dot = dot;
      });
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _unread, _dot);
}

extension on ShellPage {
  // [人工决策-2026-10-27 00:45:04] 再点当前项（同 iOS 系统）：这一栏有推入的页面时回到这一栏首页，已在首页时滚回顶部（用户选定「同系统：直接切」）。
  void _reselect(int index) => (navigationShell.route.branches[index].navigatorKey.currentState?.canPop() ?? false)
      ? navigationShell.goBranch(index, initialLocation: true)
      : CampusStatusBarScroll.scrollToTop();
}

// [人工决策-2026-12-19 18:48:35] 自绘底栏与分支动画上移到主题层。主壳沿用四个分支和原有动效，其他模块按需传入栏目。
// [人工决策-2026-09-27 16:30:11] 栏内起拖后即使离栏仍跟随横坐标；正常松手吸附最近模块且只提交一次，系统取消/后台不提交。
// [人工决策-2026-12-06 14:40:00] 底栏全面升级为华为鸿蒙 HdsTabs 沉浸光感 + 光随指动（pointLight / IlluminatedType.BORDER_CONTENT，取代内层选中胶囊框与折射放大镜）：
// 1. 静息态去掉内层选中胶囊框，仅保留外层跑道形通透雾化玻璃底栏；当前项以鲜明激活色（palette.navAccent，八套深浅配色对比度 >= 4.5:1）直染填充图标与半粗体文字，高对比度无障碍模式下补充清晰轮廓框。
// 2. 触控、按住与滑动全程零延迟触发鸿蒙同款光随指动：在独立 RepaintBoundary 画布上绘制连续跟随指尖的激活色体积漫射光晕（CONTENT）与跑道边缘动态流光轮廓（BORDER），
//    零离屏折射着色器、零二次背景采样、拖动帧零子树组件重建，彻底消除底栏交互掉帧。
// [人工决策-2026-12-06 16:24:45] 底栏补齐华为鸿蒙 HdsTabs 果冻弹性物理（interpolatingSpring / 体积守恒液态形变，取代刚性静态跑道）：
// 1. 容器果冻充盈与二维牵引：触指瞬间整条悬浮跑道以弹簧充盈鼓起，手指上下偏移或拉过左右端帽时沿牵引方向阻尼拉伸、正交轴体积守恒微收，松手（含快按脉冲）以欠阻尼弹簧轻弹一次回位；
// 2. 液态光滴与活跃项微弹：光随指动内层凝聚柔润水滴光核，随横向滑速与边缘牵引做体积守恒椭圆拉伸，跨槽切换与点按同步赋予当前活跃图标文字轻盈浮起回弹，静息态完全旁路矩阵零开销。
class DragNavigationBar extends StatelessWidget {
  const DragNavigationBar({
    super.key,
    required this.selected,
    required this.onSelected,
    this.onReselected,
    this.badges = const [],
    this.dots = const [],
  });
  final int selected;
  final ValueChanged<int> onSelected;
  // 点了已选中的那一项（只算点按，拖回原位不算）；为空时什么也不做。
  final ValueChanged<int>? onReselected;
  // 各项的未读角标数，0 或缺省不显示。
  final List<int> badges;
  // 各项有没有不计数的新内容（小圆点），有角标时不画。
  final List<bool> dots;

  // [人工决策-2026-11-25 23:22:02] 底栏高度不再按字号倍数放大（用户截图：有的手机上底栏过高，要求参考业界规范按最佳实践改）：
  // 原来栏高 = 72 × 字号倍数，图标 24、留白与选中胶囊的边距跟着一起放大，1.3 倍字号下多出约 20dp、胶囊又高又空。
  // 现在标准字号下仍是 72，字号变大时只按文字那一行实际多出来的高度长（campusLineGrowth）；文字最多放大到 labelMaxScale 倍，
  // 同 Material 3 的 NavigationBar（Flutter 源码里同样封顶 1.3，为保持图标为主的层级）与 iOS 底栏（文字不随字号变）。读屏照旧读整项。
  // [人工决策-2026-11-26 18:13:35] 整栏 80 压到 66（用户 11-26 说底栏偏高，从「保留样子压到 66」「换成 Material 3 现行底栏 64」里选前者）：
  // 选中胶囊照旧包住图标与文字（同 iOS 26 底栏，拖动透镜不变），只去掉多余留白：胶囊贴着栏的上下沿（玻璃边到胶囊 4）、
  // 图标与文字间距 4 改 2，胶囊里图标与文字上下各留 6。标准字号下栏高 58、加上下各 4 的外边距共 66（原来 72 + 8 = 80）；
  // Material 3 现行底栏容器是 64（Compose 的 NavigationBarTokens.ContainerHeight，旧的高底栏 80），我们的文字是 14 号（它是 12），所以多 2。
  static const labelMaxScale = CampusNavigationBar.labelMaxScale;
  static const labelStyle = CampusNavigationBar.labelStyle;
  static double heightOf(BuildContext context) => CampusNavigationBar.heightOf(context);

  @override
  Widget build(BuildContext context) => CampusNavigationBar(
    items: [
      for (final (index, item) in _shellItems.indexed)
        CampusNavItem(
          label: item.label,
          icon: item.icon,
          selectedIcon: item.selectedIcon,
          badge: index < badges.length ? badges[index] : 0,
          dot: index < dots.length && dots[index],
        ),
    ],
    selected: selected,
    onSelected: onSelected,
    onReselected: onReselected,
  );
}

const _shellItems = [
  (label: '今天', icon: CampusIcons.today, selectedIcon: CampusIcons.todaySelected),
  (label: '服务', icon: CampusIcons.services, selectedIcon: CampusIcons.servicesSelected),
  (label: '消息', icon: CampusIcons.messages, selectedIcon: CampusIcons.messagesSelected),
  (label: '我的', icon: CampusIcons.account, selectedIcon: CampusIcons.accountSelected),
];
