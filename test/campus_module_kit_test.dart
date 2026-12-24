import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superxd/domain/font_pack.dart';
import 'package:superxd/theme/animated_branches.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_empty.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_metrics.dart';
import 'package:superxd/theme/campus_module_bar.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_section_header.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_skeleton.dart';
import 'package:superxd/theme/campus_swipe_action.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_symbols.dart';
import 'package:superxd/theme/campus_tabs.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';

import 'form_layout_support.dart';
import 'text_fit_support.dart';

Widget _app(
  Widget home, {
  double scale = 1,
  bool reduced = false,
  bool contrast = false,
  bool bold = false,
  ThemeData? theme,
}) => MaterialApp(
  theme: theme ?? campusTheme(),
  themeAnimationDuration: Duration.zero,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: reduced,
      highContrast: contrast,
      boldText: bold,
      textScaler: TextScaler.linear(scale),
      gestureSettings: const DeviceGestureSettings(touchSlop: 8),
    ),
    child: child!,
  ),
  home: home,
);

void _screen(WidgetTester tester, double width, [double height = 800]) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.reset);
}

void _noop() {}

const _metrics = [('今日', '8', null), ('本周', '24', null), ('累计', '312', null), ('缓存', '1.2 GB', '1.2 吉字节')];
const _labels = ['全部', '在看', '想看', '看过', '搁置', '抛弃'];
const _counts = [24, 8, 10, 5, 1, 0];
const _status = '1234567890 / 2345678901';
const _indicator = ValueKey('campus-tabs-indicator');

CampusGlassCircleButton _action(String label, IconData icon, [VoidCallback onTap = _noop]) =>
    CampusGlassCircleButton(size: 44, label: label, icon: CampusIcon(icon), onPressed: onTap);

Widget _empty(ValueChanged<int> select) => CampusIllustratedEmpty(
  icon: CampusIcons.follow,
  title: '还没有收藏',
  subtitle: '喜欢的作品都可以放在这里',
  action: CampusActionCard(
    actions: [
      CampusEmptyAction(icon: CampusIcons.compass, label: '去发现', onTap: () => select(0)),
      CampusEmptyAction(icon: CampusIcons.sync, label: '同步收藏', onTap: () => select(1)),
      CampusEmptyAction(icon: CampusIcons.add, label: '手动添加', onTap: () => select(2)),
    ],
  ),
);

Widget _bar(ValueChanged<int> select) => CampusFloatingBar(
  count: 2,
  keyboard: false,
  replacement: true,
  child: CampusNavigationBar(
    items: const [
      CampusNavItem(label: '发现', icon: CampusIcons.compass),
      CampusNavItem(label: '收藏', icon: CampusIcons.follow),
    ],
    selected: 0,
    onSelected: (_) => fail('多选时不能切栏'),
    showReplacement: true,
    replacement: CampusBatchBar(
      count: 2,
      actions: [
        for (final (index, (label, icon)) in const [
          ('全选', CampusIcons.success),
          ('反选', CampusIcons.invertSelection),
          ('下载', CampusIcons.download),
          ('移动', CampusIcons.folder),
          ('移除', CampusIcons.delete),
        ].indexed)
          CampusBatchButton(icon: icon, label: label, destructive: index == 4, onTap: () => select(index)),
      ],
    ),
  ),
);

Widget _sample() => Scaffold(
  appBar: CampusModuleBar(
    title: const CampusModeTitle(label: '动漫模式', compactLabel: '动漫', onTap: _noop),
    incognito: true,
    actions: [_action('搜索', CampusIcons.search), _action('筛选', CampusIcons.filter), _action('菜单', CampusIcons.manage)],
  ),
  body: Stack(
    children: [
      SingleChildScrollView(
        child: Column(
          children: [
            CampusTabs<int>(
              values: const [0, 1, 2, 3, 4, 5],
              label: (index) => _labels[index],
              count: (index) => _counts[index],
              selected: 0,
              onSelected: (_) {},
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
              child: Column(
                children: [
                  const CampusSectionHeader(title: '本机统计', count: 42),
                  CampusMetrics(values: _metrics, onTap: (_) {}),
                  const CampusSettingGroup(
                    rows: [
                      CampusSettingRow(
                        title: '缓存用量',
                        icon: CampusIcons.folder,
                        status: _status,
                        statusWarning: true,
                        subtitle: '已用空间',
                        onTap: _noop,
                      ),
                      CampusSettingRow(title: '同步', busy: true, status: '进行中', onTap: _noop),
                      CampusSettingRow(title: '更新', unavailable: '暂不可用', onTap: _noop),
                    ],
                  ),
                  const CampusSwipeAction(
                    label: '删除',
                    onAction: _noop,
                    child: CampusSettingRow(title: '历史记录', icon: CampusIcons.history),
                  ),
                  const CampusSkeletonGroup(label: '正在加载', skeleton: CampusSkeletonBox(height: 64)),
                ],
              ),
            ),
            const CampusActivityEmpty(icon: CampusIcons.search, title: '没有匹配项', subtitle: '换个关键词试试'),
            _empty((_) {}),
          ],
        ),
      ),
      _bar((_) {}),
    ],
  ),
);

void main() {
  test('四种配色的深浅主题使用同一组奖牌色，数字对比度至少 4.5:1', () {
    final palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
    expect(palettes, hasLength(8));
    for (final palette in palettes) {
      final medals = [
        (palette.medalGold, palette.medalGoldForeground),
        (palette.medalSilver, palette.medalSilverForeground),
        (palette.medalBronze, palette.medalBronzeForeground),
      ];
      expect(medals, const [
        (Color(0xFFF5C445), Color(0xFF2A1C00)),
        (Color(0xFFD3DAE2), Color(0xFF1D232A)),
        (Color(0xFFD9965B), Color(0xFF2A1600)),
      ]);
      for (final (fill, ink) in medals) {
        final ratio = (fill.computeLuminance() + .05) / (ink.computeLuminance() + .05);
        expect(ratio, greaterThanOrEqualTo(4.5), reason: '${palette.id} ${palette.brightness} $fill');
      }
    }
  });

  test('模块图标与 Lucide 对应，系统菜单可获取符号', () {
    const icons = [
      CampusIcons.follow,
      CampusIcons.captions,
      CampusIcons.pictureInPicture,
      CampusIcons.mirror,
      CampusIcons.gridView,
      CampusIcons.coverView,
      CampusIcons.route,
      CampusIcons.fastForward,
    ];
    expect(icons, const [
      LucideIcons.heart,
      LucideIcons.captions,
      LucideIcons.pictureInPicture2,
      LucideIcons.flipHorizontal2,
      LucideIcons.layoutGrid,
      LucideIcons.galleryVertical,
      LucideIcons.route,
      LucideIcons.fastForward,
    ]);
    expect(icons.map(campusSymbol), everyElement(isA<String>().having((value) => value.isNotEmpty, '非空', isTrue)));
    expect(campusSymbol(CampusIcons.gridView), campusSymbol(CampusIcons.services));
  });

  testWidgets('模块顶栏圆钮和胶囊保留 48 触区，玻璃直径 44，间距 8，边距 14', (tester) async {
    _screen(tester, 392);
    var taps = 0;
    await tester.pumpWidget(
      _app(
        Scaffold(
          appBar: CampusModuleBar(
            title: const CampusModeTitle(label: '动漫模式', compactLabel: '动漫', onTap: _noop),
            incognito: true,
            actions: [_action('搜索', CampusIcons.search), _action('菜单', CampusIcons.manage, () => taps++)],
          ),
        ),
      ),
    );
    Rect glass(Finder finder) =>
        tester.getRect(find.descendant(of: finder, matching: find.byType(CampusGlassButtonSurface)));
    final search = glass(find.byTooltip('搜索'));
    final menu = glass(find.byTooltip('菜单'));
    expect(glass(find.byType(CampusModeTitle)).height, 44);
    expect(search.size, const Size.square(44));
    expect(menu.size, const Size.square(44));
    expect(menu.left - search.right, 8);
    expect(392 - menu.right, 14);
    expect(tester.getSize(find.byIcon(CampusIcons.search)), const Size.square(20));
    expect(tester.getSize(find.byIcon(CampusIcons.hatGlasses)), const Size.square(18));
    expect(tester.getSize(find.byTooltip('菜单')), const Size.square(48));
    await tester.tapAt(menu.centerRight + const Offset(1, 0));
    expect(taps, 1, reason: '圆钮视觉右缘以外的 2dp 仍在触区内');
    await tester.pumpWidget(
      _app(
        const Scaffold(
          body: Center(
            child: CampusGlassCircleButton(label: '回顶', icon: CampusIcon(CampusIcons.arrowUp), onPressed: _noop),
          ),
        ),
      ),
    );
    expect(glass(find.byTooltip('回顶')).size, const Size.square(52));
    expect(tester.getSize(find.byIcon(CampusIcons.arrowUp)), const Size.square(24));
  });

  testWidgets('设置组开关与设置行共用 52 文字起点、16 尾距和 60 最小行高', (tester) async {
    _screen(tester, 392);
    for (final scale in [1.0, 1.5]) {
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: CampusSettingGroup(
              rows: [
                CampusSwitchTile(
                  leading: const CampusIcon(CampusIcons.resume),
                  title: const Text('自动连播'),
                  value: true,
                  onChanged: (_) {},
                ),
                const CampusSettingRow(
                  icon: CampusIcons.filter,
                  title: '画面比例',
                  subtitle: '默认画面',
                  status: '标准',
                  trailing: CampusIcon(CampusIcons.expand, size: 20),
                ),
              ],
            ),
          ),
          scale: scale,
        ),
      );
      expect(tester.getTopLeft(find.text('自动连播')).dx, 52);
      expect(tester.getTopLeft(find.text('画面比例')).dx, 52);
      expect(tester.getTopRight(find.byType(Switch)).dx, 392 - 16);
      expect(tester.getTopRight(find.byIcon(CampusIcons.expand)).dx, 392 - 16);
      expect(tester.getSize(find.byType(CampusSwitchTile)).height, greaterThanOrEqualTo(60));
      expect(tester.getCenter(find.text('标准')).dy, tester.getCenter(find.byIcon(CampusIcons.expand)).dy);
    }
  });

  testWidgets('长设置组只构建可见区域与缓存行，破坏操作不带导航箭头', (tester) async {
    _screen(tester, 392, 480);
    var built = 0;
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: CustomScrollView(
            slivers: [
              CampusSettingGroup.sliver(
                itemCount: 500,
                itemBuilder: (context, index) {
                  built++;
                  return CampusSettingRow(
                    title: '移除第 $index 项',
                    icon: CampusIcons.delete,
                    destructive: true,
                    onTap: _noop,
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
    expect(built, lessThan(30));
    expect(find.byType(CampusSliverCard), findsOneWidget);
    expect(find.byIcon(CampusIcons.next), findsNothing);
    expect(tester.widget<Divider>(find.byType(Divider).first).indent, 52);
    final first = find.text('移除第 0 项');
    final danger = CampusPalette.of(tester.element(first)).danger;
    expect(tester.widget<Text>(first).style!.color, danger);
    expect(tester.widget<Icon>(find.byIcon(CampusIcons.delete).first).color, danger);
  });

  testWidgets('九类组件在不同宽度、字号、深浅色、高对比度和减少动画下完整排版', (tester) async {
    await loadCampusFonts(tester);
    _screen(tester, 320, 1600);
    for (final width in [320.0, 360.0, 390.0, 411.0, 600.0, 720.0, 900.0]) {
      tester.view.physicalSize = Size(width, 1600);
      for (final scale in [1.0, 1.3]) {
        for (final palette in [CampusPalette.values.first, CampusPalette.darkValues.first]) {
          for (final contrast in [false, true]) {
            for (final reduced in [false, true]) {
              final scene = '$width × $scale ${palette.brightness} 高对比度=$contrast 减少动画=$reduced';
              await tester.pumpWidget(
                _app(
                  _sample(),
                  theme: campusTheme(palette: palette),
                  scale: scale,
                  contrast: contrast,
                  reduced: reduced,
                ),
              );
              await tester.pump(const Duration(milliseconds: 250));
              expect(tester.takeException(), isNull, reason: scene);
              expect(scanTexts(tester), isEmpty, reason: scene);
              expect(find.byType(CampusSkeletonBox), findsOneWidget);
              expect(find.byType(CampusBatchButton), findsNWidgets(5));
              expect(tester.getTopRight(find.byTooltip('菜单')).dx, closeTo(width - 12, .01));
              expect(tester.getSize(find.byType(CampusGlassCircleButton).first).shortestSide, greaterThanOrEqualTo(48));
              if (width == 320) expect(find.text('动漫'), findsOneWidget);
              if (width == 900) expect(find.text('动漫模式'), findsOneWidget);
              expect(find.bySemanticsLabel('动漫模式，切换'), findsOneWidget);
              expect(find.bySemanticsLabel('无痕模式已开启'), findsOneWidget);
              expect(tester.widget<Text>(find.text(_status)).style!.color, palette.attentionText);
            }
          }
        }
      }
    }
    tester.view.physicalSize = const Size(360, 1800);
    for (final palette in [CampusPalette.values.first, CampusPalette.darkValues.first]) {
      await tester.pumpWidget(
        _app(_sample(), theme: campusTheme(palette: palette), scale: 2, bold: true, contrast: true),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(scanTexts(tester), isEmpty, reason: '360dp 粗体大字号 ${palette.brightness}');
    }
    for (final (width, scale) in [(360.0, 1.3), (411.0, 1.0)]) {
      tester.view.physicalSize = Size(width, 1600);
      await tester.pumpWidget(
        _app(
          _sample(),
          theme: campusTheme(fontFamily: fontPacks['serif']!.family),
          scale: scale,
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(scanTexts(tester), isEmpty);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('翻页器内左滑行优先展开，右滑仍可回到上一页', (tester) async {
    final pages = PageController(initialPage: 1);
    addTearDown(pages.dispose);
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: PageView(
            controller: pages,
            children: [
              const Text('前页'),
              Center(
                child: CampusSwipeAction(label: '移除', onAction: () => fail('滑动不应提交'), child: const Text('记录')),
              ),
              const Text('后页'),
            ],
          ),
        ),
      ),
    );
    final finger = await tester.startGesture(tester.getCenter(find.text('记录')));
    for (var i = 0; i < 12; ++i) {
      await finger.moveBy(const Offset(-10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await finger.up();
    await tester.pumpAndSettle();
    expect(pages.page, 1);
    expect(find.text('移除').hitTestable(), findsOneWidget);
    await tester.drag(find.byType(CampusSwipeAction), const Offset(140, 0));
    await tester.pumpAndSettle();
    expect(find.text('移除'), findsNothing);
    expect(pages.page, 1);
    await tester.drag(find.text('记录'), const Offset(550, 0));
    await tester.pumpAndSettle();
    expect(pages.page, 0);
  });
  for (final reduced in [false, true]) {
    testWidgets('原地搜索展开、清空、提交和两种退出，减少动画=$reduced', (tester) async {
      _screen(tester, 360);
      final query = TextEditingController();
      final focus = FocusNode();
      final scroll = ScrollController(initialScrollOffset: 120);
      addTearDown(query.dispose);
      addTearDown(focus.dispose);
      addTearDown(scroll.dispose);
      var editing = false;
      var exits = 0;
      String? submitted;
      final home = StatefulBuilder(
        builder: (_, setState) => Scaffold(
          appBar: CampusModuleBar(
            title: const Text('收藏'),
            actions: [_action('搜索收藏', CampusIcons.search, () => setState(() => editing = true))],
            search: !editing
                ? null
                : CampusBarSearch(
                    controller: query,
                    focusNode: focus,
                    hint: '输入关键词',
                    onExit: () {
                      exits++;
                      setState(() => editing = false);
                    },
                    onSubmitted: (value) => submitted = value,
                  ),
          ),
          body: ListView(controller: scroll, children: const [SizedBox(height: 1800)]),
        ),
      );
      await tester.pumpWidget(_app(home, reduced: reduced, scale: 1.3));
      final field = find.byType(CampusSearchField);
      for (final systemBack in [false, true]) {
        await tester.tap(find.byTooltip('搜索收藏'));
        await tester.pump();
        double width() => tester.getSize(field).width;
        if (reduced) {
          expect(width(), 292);
        } else {
          expect(width(), 48);
          await tester.pump(const Duration(milliseconds: 100));
          expect(width(), inExclusiveRange(48, 292));
          expect(tester.getTopRight(field).dx, closeTo(348, .01));
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pump();
        expect(width(), 292);
        expect(focus.hasFocus, isTrue);
        expect(find.text('收藏'), findsNothing);
        expect(find.byTooltip('清空搜索'), findsNothing);
        await tester.enterText(find.byType(TextField), '甲');
        await tester.pump();
        await tester.tap(find.byTooltip('清空搜索'));
        await tester.pump();
        expect(query.text, isEmpty);
        expect(exits, systemBack ? 1 : 0);
        await tester.enterText(find.byType(TextField), '乙');
        await tester.pump();
        if (systemBack) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.testTextInput.receiveAction(TextInputAction.search);
          expect(submitted, '乙');
          await tester.tap(find.byTooltip('退出搜索'));
        }
        await tester.pumpAndSettle();
        expect(field, findsNothing);
        expect(focus.hasFocus, isFalse);
        expect(query.text, isEmpty);
        expect(find.text('收藏'), findsOneWidget);
        expect(exits, systemBack ? 2 : 1);
        expect(scroll.offset, 120);
      }
    });

    testWidgets('T4/T20 分栏跟手时插值位置与宽度，减少动画=$reduced', (tester) async {
      _screen(tester, 411);
      final pages = PageController();
      addTearDown(pages.dispose);
      int? selected;
      final indicator = find.byKey(_indicator);
      final home = Scaffold(
        body: StatefulBuilder(
          builder: (_, setState) => Column(
            children: [
              CampusTabs<int?>(
                values: const [null, 1, 2],
                label: (item) => ['全部', '已看过', '搁置'][item ?? 0],
                count: (item) => [24, 8, 0][item ?? 0],
                selected: selected,
                controller: pages,
                onSelected: (item) => pages.jumpToPage(item ?? 0),
              ),
              Expanded(
                child: PageView(
                  dragStartBehavior: DragStartBehavior.down,
                  controller: pages,
                  onPageChanged: (page) => setState(() => selected = page == 0 ? null : page),
                  children: const [SizedBox(), SizedBox(), SizedBox()],
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpWidget(_app(home, reduced: reduced));
      expect(find.text('0'), findsNothing);
      expect(tester.widget<Text>(find.text('24')).style!.fontFeatures, contains(const FontFeature.tabularFigures()));
      expect(
        tester.getSemantics(find.bySemanticsLabel('全部 24')),
        isSemantics(isSelected: true, isButton: true, hasTapAction: true),
      );
      final start = tester.getRect(indicator);
      expect(start.height, 3);
      expect(start.center.dx, closeTo(4 + (411 - 8) / 6, .01));
      final drag = await tester.startGesture(tester.getCenter(find.byType(PageView)));
      await drag.moveBy(const Offset(-102.75, 0));
      await tester.pump();
      final quarter = tester.getRect(indicator);
      expect(pages.page, closeTo(.25, .001));
      await drag.moveBy(const Offset(-102.75, 0));
      await tester.pump();
      expect(pages.page, closeTo(.5, .001));
      final middle = tester.getRect(indicator);
      final middleSelection = selected;
      await drag.moveBy(const Offset(-90, 0));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      final end = tester.getRect(indicator);
      expect(selected, 1);
      expect(end.center.dx, closeTo(411 / 2, .01));
      expect(end.width, greaterThan(start.width));
      if (reduced) {
        expect(quarter, start);
        expect(middle, middleSelection == null ? start : end);
      } else {
        for (final (position, progress) in [(quarter, .25), (middle, .5)]) {
          final expected = Rect.lerp(start, end, progress)!;
          expect(position.left, closeTo(expected.left, .01));
          expect(position.width, closeTo(expected.width, .01));
        }
      }
      await tester.tap(find.text('搁置'));
      await tester.pump();
      expect(pages.page, 2);
      expect(tester.getCenter(indicator).dx, closeTo(tester.getCenter(find.text('搁置')).dx, .01));
    });

    testWidgets('横滚分栏自动居中且不会滚动外层正文，减少动画=$reduced', (tester) async {
      _screen(tester, 320);
      final outer = ScrollController(initialScrollOffset: 200);
      addTearDown(outer.dispose);
      final selected = ValueNotifier<int>(0);
      addTearDown(selected.dispose);
      final home = Scaffold(
        body: SingleChildScrollView(
          controller: outer,
          child: Column(
            children: [
              const SizedBox(height: 280),
              ValueListenableBuilder(
                valueListenable: selected,
                builder: (_, value, _) => CampusTabs<int>(
                  values: List.generate(13, (i) => i),
                  label: (i) => '分类$i',
                  selected: value,
                  onSelected: (i) => selected.value = i,
                ),
              ),
              const SizedBox(height: 900),
            ],
          ),
        ),
      );
      await tester.pumpWidget(_app(home, reduced: reduced));
      expect(tester.getTopLeft(find.text('分类0')).dx, closeTo(16, .01));
      selected.value = 6;
      await tester.pump();
      await tester.pump();
      if (!reduced) {
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.getCenter(find.text('分类6')).dx, greaterThan(160));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.getCenter(find.text('分类6')).dx, closeTo(160, .01));
      expect(tester.getCenter(find.byKey(_indicator)).dx, closeTo(160, .01));
      expect(outer.offset, 200);
      await tester.pumpAndSettle();
      await tester.tap(find.text('分类7'));
      await tester.pumpAndSettle();
      expect(selected.value, 7);
      expect(tester.getCenter(find.text('分类7')).dx, closeTo(160, .01));
    });
  }
  testWidgets('骨架的短等待不闪现，显示后满 300ms 才交付内容，连续加载不被旧定时器关闭', (tester) async {
    Future<void> load(bool loading) => tester.pumpWidget(
      _app(
        Scaffold(
          body: CampusSkeletonGroup(
            loading: loading,
            label: '正在加载',
            skeleton: const CampusSkeletonBox(height: 72),
            child: const Text('已完成'),
          ),
        ),
      ),
    );
    final box = find.byType(CampusSkeletonBox);
    await load(true);
    await tester.pump(const Duration(milliseconds: 149));
    expect(box, findsNothing);
    await load(false);
    expect(find.text('已完成'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 151));
    expect(box, findsNothing);
    await load(true);
    await tester.pump(const Duration(milliseconds: 150));
    expect(box, findsOneWidget);
    await load(false);
    await tester.pump(const Duration(milliseconds: 299));
    expect(box, findsOneWidget);
    expect(find.text('已完成'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('已完成'), findsOneWidget);
    expect(box, findsNothing);
    await load(true);
    await tester.pump(const Duration(milliseconds: 150));
    await load(false);
    await load(true);
    await tester.pump(const Duration(milliseconds: 301));
    expect(box, findsOneWidget);
    await load(false);
    expect(find.text('已完成'), findsOneWidget);
  });

  testWidgets('T20 骨架只有一个读屏节点，共享节拍呼吸，减少动画或停用时静止', (tester) async {
    Future<void> pump({bool reduced = false, bool ticking = true}) => tester.pumpWidget(
      _app(
        Scaffold(
          body: TickerMode(
            enabled: ticking,
            child: const CampusSkeletonGroup(
              label: '正在加载列表',
              skeleton: Column(
                children: [CampusSkeletonBox(height: 30), CampusSkeletonBox(height: 14, width: 90), Text('占位说明')],
              ),
            ),
          ),
        ),
        reduced: reduced,
      ),
    );
    double opacity() => tester
        .widget<FadeTransition>(
          find.descendant(of: find.byType(CampusSkeletonGroup), matching: find.byType(FadeTransition)),
        )
        .opacity
        .value;
    await pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.bySemanticsLabel('正在加载列表'), findsOneWidget);
    expect(find.bySemanticsLabel('占位说明'), findsNothing);
    expect(tester.getSize(find.byType(CampusSkeletonBox).last), const Size(90, 14));
    expect(opacity(), 1);
    await tester.pump(campusDecorStep);
    expect(opacity(), inExclusiveRange(.55, 1));
    await tester.pump(const Duration(milliseconds: 650));
    expect(opacity(), closeTo(.55, .001));
    await tester.pump(const Duration(milliseconds: 700));
    expect(opacity(), closeTo(1, .001));
    for (final reduced in [true, false]) {
      await pump(reduced: reduced, ticking: reduced);
      expect(opacity(), 1);
      await tester.pump(const Duration(milliseconds: 700));
      expect(opacity(), 1);
      expect(tester.binding.hasScheduledFrame, isFalse);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('左滑限位 88，点按和读屏分别执行一次，禁用撤下动作', (tester) async {
    _screen(tester, 360);
    var count = 0;
    var taps = 0;
    Future<void> pump(bool enabled) => tester.pumpWidget(
      _app(
        Scaffold(
          body: Center(
            child: CampusSwipeAction(
              label: '删除',
              onAction: enabled ? () => count++ : null,
              child: InkWell(
                onTap: () => taps++,
                child: const SizedBox(height: 88, child: Center(child: Text('记录甲'))),
              ),
            ),
          ),
        ),
        reduced: true,
      ),
    );
    final row = find.byType(CampusSwipeAction);
    final item = find.text('记录甲');
    final action = CustomSemanticsAction.getIdentifier(const CustomSemanticsAction(label: '删除'));
    await pump(true);
    final node = tester.getSemantics(item);
    expect(node.getSemanticsData().customSemanticsActionIds, contains(action));
    node.owner!.performAction(node.id, SemanticsAction.customAction, action);
    await tester.pump();
    expect(count, 1);
    expect(taps, 0);
    final x = tester.getCenter(item).dx;
    await tester.drag(row, const Offset(150, 0));
    await tester.pump();
    expect(tester.getCenter(item).dx, x);
    await tester.drag(row, const Offset(-32, 0));
    await tester.pump();
    expect(find.text('删除'), findsNothing);
    await tester.drag(row, const Offset(-480, 0));
    await tester.pump();
    expect(tester.getCenter(item).dx, x - 88);
    expect(count, 1);
    await tester.tap(find.text('删除'));
    await tester.pump();
    expect(find.text('删除'), findsNothing);
    expect(count, 2);
    await tester.drag(row, const Offset(-80, 0));
    await tester.pump();
    expect(find.text('删除'), findsOneWidget);
    await pump(false);
    expect(find.text('删除'), findsNothing);
    expect(tester.getSemantics(item).getSemanticsData().customSemanticsActionIds, isNot(contains(action)));
    await tester.tap(item);
    expect(taps, 1);
    expect(count, 2);
  });

  testWidgets('多选关闭按钮与五个等分操作共用原导航面板', (tester) async {
    _screen(tester, 320);
    final actions = <int>[];
    var closed = false;
    await tester.pumpWidget(
      _app(
        Scaffold(
          appBar: CampusModuleBar(title: const Text('已选 2 项'), closing: true, onBack: () => closed = true),
          body: Stack(children: [_bar(actions.add)]),
        ),
        scale: 1.3,
      ),
    );
    await tester.pumpAndSettle();
    final width = tester.getSize(find.byType(CampusBatchBar)).width;
    for (var index = 0; index < 5; index++) {
      final button = find.byType(CampusBatchButton).at(index);
      final size = tester.getSize(button);
      expect(size.width, closeTo(width / 5, .01));
      expect(size.shortestSide, greaterThanOrEqualTo(48));
      await tester.tap(button);
    }
    expect(actions, [0, 1, 2, 3, 4]);
    await tester.tap(find.byTooltip('关闭'));
    expect(closed, isTrue);
  });
  testWidgets('设置行状态过宽折到下方，禁用与忙碌不冒泡，标题计数对齐基线', (tester) async {
    _screen(tester, 320);
    var taps = 0;
    void tap() => taps++;
    final home = Scaffold(
      body: Column(
        children: [
          CampusSectionHeader(
            title: '存储',
            count: 320,
            trailing: IconButton(icon: const CampusIcon(CampusIcons.add), tooltip: '添加', onPressed: tap),
          ),
          CampusSettingGroup(
            rows: [
              CampusSettingRow(title: '容量', icon: CampusIcons.folder, status: _status, statusWarning: true, onTap: tap),
              CampusSettingRow(title: '离线', status: '已启用', onTap: tap),
              CampusSettingRow(title: '刷新', status: '进行中', busy: true, onTap: tap),
              CampusSettingRow(
                title: '同步',
                subtitle: '旧说明',
                unavailable: '需要授权',
                onTap: tap,
                trailing: IconButton(icon: const CampusIcon(CampusIcons.sync), tooltip: '同步操作', onPressed: tap),
              ),
            ],
          ),
        ],
      ),
    );
    await tester.pumpWidget(_app(home, scale: 1.3, reduced: true));
    double baseline(String label) {
      final text = find.text(label);
      final painter = campusTextPainter(tester.element(text), label, style: tester.widget<Text>(text).style);
      final line = painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
      painter.dispose();
      return tester.getTopLeft(text).dy + line;
    }

    expect(baseline('存储'), closeTo(baseline('320'), .01));
    expect(tester.getBottomLeft(find.text('容量')).dy, lessThanOrEqualTo(tester.getTopLeft(find.text(_status)).dy));
    expect(tester.getTopLeft(find.text('已启用')).dx, greaterThan(tester.getTopRight(find.text('离线')).dx));
    expect(find.text('旧说明'), findsNothing);
    expect(find.text('需要授权'), findsOneWidget);
    expect(find.byType(CampusProgressRing), findsOneWidget);
    expect(tester.getSemantics(find.text('刷新')).value, isEmpty);
    expect(scanTexts(tester), isEmpty);
    for (final label in ['刷新', '同步']) {
      await tester.tapAt(tester.getCenter(find.text(label)));
      expect(tester.getSemantics(find.text(label)), isSemantics(hasTapAction: false, isEnabled: false));
    }
    await tester.tapAt(tester.getCenter(find.byTooltip('同步操作')));
    expect(taps, 0);
    await tester.tap(find.byTooltip('添加'));
    await tester.tap(find.text(_status));
    expect(taps, 2);
  });

  testWidgets('指标逐列响应并保留完整读屏值，窄屏或长数值整组排成两行', (tester) async {
    _screen(tester, 411);
    await loadCampusFonts(tester);
    final hits = <int>[];
    for (final (width, long) in [(411.0, false), (320.0, false), (411.0, true)]) {
      tester.view.physicalSize = Size(width, 800);
      final values = [..._metrics];
      if (long) values[2] = ('累计', '12345678901234', null);
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: CampusMetrics(values: values, onTap: hits.add),
          ),
        ),
      );
      final positions = [for (final item in values) tester.getCenter(find.text(item.$1))];
      expect(positions[0].dy, positions[1].dy);
      if (long || width == 320) {
        expect(positions[2].dy, greaterThan(positions[1].dy));
        expect(positions[2].dy, positions[3].dy);
        expect(positions[0].dx, positions[2].dx);
      } else {
        expect(positions[0].dy, positions[3].dy);
      }
      expect(scanTexts(tester), isEmpty);
      expect(find.bySemanticsLabel('缓存，1.2 吉字节'), findsOneWidget);
      hits.clear();
      for (final item in values) {
        await tester.tap(find.text(item.$1));
      }
      expect(hits, [0, 1, 2, 3]);
    }
  });

  testWidgets('三叶插画居中，矮屏可以滚至最后一个行动入口', (tester) async {
    _screen(tester, 320);
    await loadCampusFonts(tester);
    final actions = <int>[];
    await tester.pumpWidget(_app(Scaffold(body: _empty(actions.add)), scale: 1.3));
    final illustration = find.descendant(of: find.byType(CampusIllustratedEmpty), matching: find.byType(Stack)).first;
    expect(tester.getSize(illustration), const Size(168, 132));
    expect(tester.getCenter(illustration).dx, 160);
    expect(find.descendant(of: illustration, matching: find.byType(BackdropFilter)), findsNothing);
    expect(find.descendant(of: illustration, matching: find.byType(CampusIcon)), findsOneWidget);
    final card = find.byType(CampusActionCard);
    final center = (tester.getTopLeft(illustration).dy + tester.getBottomLeft(card).dy) / 2;
    expect(center, closeTo(800 * .42, .01));
    final buttons = find.descendant(of: card, matching: find.byType(InkWell));
    expect(buttons, findsNWidgets(3));
    for (var i = 0; i < 3; i++) {
      expect(tester.getSize(buttons.at(i)).height, greaterThanOrEqualTo(64));
    }
    tester.view.physicalSize = const Size(320, 320);
    await tester.pump();
    expect(tester.getTopLeft(illustration).dy, CampusGap.large);
    await tester.drag(find.text('还没有收藏'), const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('手动添加'));
    expect(actions, [2]);
  });
  testWidgets('带独立语义的设置行在同一个读屏节点提供常规点按和左滑动作', (tester) async {
    var tapped = false;
    var removed = false;
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Center(
            child: CampusSwipeAction(
              label: '移除',
              onAction: () => removed = true,
              child: CampusSettingRow(title: '记录乙', onTap: () => tapped = true),
            ),
          ),
        ),
      ),
    );
    final node = tester.getSemantics(find.bySemanticsLabel('记录乙'));
    final action = CustomSemanticsAction.getIdentifier(const CustomSemanticsAction(label: '移除'));
    expect(node.getSemanticsData().customSemanticsActionIds, contains(action));
    node.owner!.performAction(node.id, SemanticsAction.customAction, action);
    expect(removed, isTrue);
    expect(tapped, isFalse);
    node.owner!.performAction(node.id, SemanticsAction.tap);
    expect(tapped, isTrue);
  });
  testWidgets('指定左滑行标签后，行内的详情和菜单仍可独立读屏操作', (tester) async {
    final actions = <String>[];
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: CampusSwipeAction(
            label: '移除',
            semanticLabel: '记录丙',
            onAction: () => actions.add('移除'),
            child: Row(
              children: [
                for (final name in ['详情', '菜单'])
                  TextButton.icon(
                    icon: const CampusIcon(CampusIcons.next),
                    label: Text(name),
                    onPressed: () => actions.add(name),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    for (final name in ['详情', '菜单']) {
      final button = tester.getSemantics(find.bySemanticsLabel(name));
      button.owner!.performAction(button.id, SemanticsAction.tap);
    }
    final row = tester.getSemantics(find.bySemanticsLabel('记录丙'));
    final action = CustomSemanticsAction.getIdentifier(const CustomSemanticsAction(label: '移除'));
    row.owner!.performAction(row.id, SemanticsAction.customAction, action);
    expect(actions, ['详情', '菜单', '移除']);
  });

  testWidgets('保活的搜索栏不抢焦点，也不响应其他分支的返回', (tester) async {
    final exits = <int>[];
    final queries = [TextEditingController(text: '甲'), TextEditingController(text: '乙')];
    final focus = [FocusNode(), FocusNode()];
    for (final node in [...queries, ...focus]) {
      addTearDown(node.dispose);
    }
    final branches = StatefulBuilder(
      builder: (_, setState) => AnimatedBranches(
        index: 0,
        children: [
          for (var i = 0; i < 2; i++)
            Scaffold(
              appBar: CampusModuleBar(
                title: Text('分支$i'),
                search: exits.contains(i)
                    ? null
                    : CampusBarSearch(
                        controller: queries[i],
                        focusNode: focus[i],
                        hint: '搜索',
                        onExit: () => setState(() => exits.add(i)),
                      ),
              ),
            ),
        ],
      ),
    );
    await tester.pumpWidget(_app(branches, reduced: true));
    await tester.pump();
    final activeFocused = focus.first.hasFocus;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(exits, [0]);
    expect(activeFocused, isTrue);
    expect(queries.first.text, isEmpty);
    expect(queries.last.text, '乙');
    final route = ModalRoute.of(tester.element(find.text('分支0')))!;
    expect(route.popDisposition, isNot(RoutePopDisposition.doNotPop));
  });
}
