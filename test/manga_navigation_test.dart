import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_module_bar.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_library_view.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'manga_test_plugin_support.dart';
import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

Finder _navigation(String label) => find.descendant(of: find.byType(CampusNavigationBar), matching: find.text(label));

Future<void> _selectNavigation(WidgetTester tester, String label) async {
  final nativeBars = find.byType(NativeTabBar).evaluate();
  if (nativeBars.isNotEmpty) {
    final bar = nativeBars.first.widget as NativeTabBar;
    final index = bar.items.indexWhere((item) => item.title == label);
    expect(index, greaterThanOrEqualTo(0), reason: 'NativeTabBar 应包含 $label');
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'superxd/tab_bar',
      const StandardMethodCodec().encodeMethodCall(MethodCall('select', index)),
      (_) {},
    );
    await tester.pumpAndSettle();
    return;
  }
  await tester.tapWhenReady(_navigation(label));
}

final _tabs = find.byWidgetPredicate((widget) => widget is MangaTabs && widget.equal);

Finder _tab(String label) => find.descendant(of: _tabs, matching: find.text(label));

Future<MangaTestRuntime> _openWithCategories(WidgetTester tester) async {
  final runtime = await openMangaTestRuntime(tester);
  for (final name in ['短篇', '长篇']) {
    await tester.resolve(runtime.manga.workspace.createCategory(name));
  }
  return runtime;
}

Future<void> _withEmptyLibrary(
  WidgetTester tester,
  Future<void> Function() verify, {
  bool pushRoute = false,
  Future<MangaTestRuntime> Function(WidgetTester)? openRuntime,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(411, 870);
  addTearDown(tester.view.reset);
  final runtime = await (openRuntime ?? openMangaTestRuntime)(tester);
  try {
    final page = MangaPage(runtime: runtime);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: pushRoute
          ? Builder(builder: (context) => TextButton(
              onPressed: () => Navigator.push(context, CampusPageRoute<void>(builder: (_) => page)),
              child: const Text('百宝箱'),
            ))
          : page,
    ));
    if (pushRoute) await tester.tapWhenReady(find.text('百宝箱'));
    await tester.see(find.text('书架还是空的'));
    await verify();
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.resolve(runtime.manga.close());
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  testWidgets('空库五栏及浏览三子栏的主列表都接受纵向拖拽', (tester) async {
    await _withEmptyLibrary(tester, () async {
      for (final (section, target, marker) in [
        ('书架', null, '书架还是空的'),
        ('更新', _navigation('更新'), '最近没有更新'),
        ('历史', _navigation('历史'), '还没有阅读历史'),
        ('浏览 · 图源', _navigation('浏览'), '本地图源'),
        ('浏览 · 扩展', _tab('扩展'), '一键添加 SuperXD 插件中心'),
        ('浏览 · 迁移', _tab('迁移'), '还没有可迁移的漫画'),
        ('更多', _navigation('更多'), '设置'),
      ]) {
        if (target != null) await tester.tapWhenReady(target);
        final content = find.text(marker).hitTestable();
        await tester.see(content);
        final position = Scrollable.of(tester.element(content), axis: Axis.vertical).position;
        expect(position.physics.shouldAcceptUserOffset(position), isTrue, reason: section);
        // 「更多」等即使有足够多的设置项，内容缩至一屏内也应接受下拉。
        final short = position.copyWith(minScrollExtent: 0, maxScrollExtent: 0, pixels: 0);
        expect(position.physics.shouldAcceptUserOffset(short), isTrue, reason: section);
        if (section == '浏览 · 扩展') {
          expect(find.text('安装签名扩展'), findsOneWidget);
          expect(find.text('添加自托管服务'), findsOneWidget);
          expect(find.text('公开漫画目录'), findsNothing);
          expect(find.text('已安装'), findsNothing);
          expect(find.byType(CampusSearchField), findsNothing);
          expect(find.byTooltip('批量操作'), findsNothing);
        }
      }
    });
  });

  testWidgets('浏览主区域左右滑、分栏条横拖与点按切换同一页', (tester) async {
    await _withEmptyLibrary(tester, () async {
      await tester.tapWhenReady(_navigation('浏览'));
      const markers = ['本地图源', '一键添加 SuperXD 插件中心', '还没有可迁移的漫画'];
      final pages = find.byType(PageView);
      final indicator = find.descendant(of: _tabs, matching: find.byKey(const ValueKey('manga-tabs-indicator')));
      Future<void> check(int index) async {
        await tester.see(find.text(markers[index]).hitTestable());
        expect(tester.widget<PageView>(pages).controller!.page, closeTo(index, .001));
        expect(tester.widget<MangaTabs>(_tabs).selected, index);
      }

      await check(0);
      final start = tester.getCenter(_tab('图源'));
      final step = tester.getCenter(_tab('扩展')).dx - start.dx;
      Color? labelColor(String label) => tester.widget<Text>(_tab(label)).style?.color;
      final active = labelColor('图源');
      final idle = labelColor('扩展');
      expect(active, isNot(idle));
      final slide = await tester.startGesture(tester.getCenter(pages));
      await slide.moveBy(const Offset(-30, 0));
      await slide.moveBy(const Offset(-120, 0));
      await tester.pump();
      final page = tester.widget<PageView>(pages).controller!.page!;
      expect(page, inExclusiveRange(0, .5));
      expect(tester.getCenter(indicator).dx, closeTo(start.dx + step * page, .01));
      expect(labelColor('扩展'), Color.lerp(idle, active, page));
      await slide.moveBy(const Offset(-150, 0));
      await slide.up();
      await check(1);
      for (final (dx, index) in [(-300.0, 2), (300.0, 1), (300.0, 0)]) {
        await tester.drag(pages, Offset(dx, 0));
        await check(index);
      }
      final messenger = tester.binding.defaultBinaryMessenger;
      var clicks = 0;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate' && call.arguments == 'HapticFeedbackType.selectionClick') clicks++;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final drag = await tester.startGesture(start);
      await drag.moveBy(const Offset(24, 0));
      for (final label in ['扩展', '迁移']) {
        final target = tester.getCenter(_tab(label));
        await drag.moveTo(target);
        await tester.pump();
        expect(tester.getCenter(indicator).dx, closeTo(target.dx, .01));
      }
      expect(clicks, 2);
      await drag.up();
      await tester.pump();
      expect(tester.getCenter(indicator).dx, closeTo(start.dx + 2 * step, .01), reason: '松手首帧不跳回原栏');
      await check(2);
      await tester.tap(_tab('图源'));
      await check(0);
      final cancelled = await tester.startGesture(start);
      await cancelled.moveTo(tester.getCenter(_tab('扩展')));
      await tester.pump();
      expect(tester.getCenter(indicator).dx, closeTo(start.dx + step, .01));
      await cancelled.cancel();
      await check(0);
    });
  });

  for (final started in [false, true]) {
    testWidgets('分栏${started ? "已开始拖动" : "按住未动"}时另一指进入多选，原指针不能切栏', (tester) async {
      final pages = PageController(initialPage: 1);
      addTearDown(pages.dispose);
      var locked = false;
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: StatefulBuilder(builder: (_, setState) => Column(children: [
            IgnorePointer(
              ignoring: locked,
              child: MangaTabs(
                labels: const ['图源', '扩展', '迁移'],
                selected: 1,
                equal: true,
                progress: pages,
                onSelected: pages.jumpToPage,
              ),
            ),
            TextButton(onPressed: () => setState(() => locked = true), child: const Text('多选')),
            Expanded(child: PageView(
              controller: pages,
              physics: locked ? const NeverScrollableScrollPhysics() : null,
              children: const [SizedBox(), SizedBox(), SizedBox()],
            )),
          ])),
        ),
      ));
      final finger = await tester.startGesture(tester.getCenter(_tab('扩展')));
      if (started) {
        await finger.moveBy(const Offset(36, 0));
        await tester.pump();
        expect(pages.page, inExclusiveRange(1, 1.5));
      }
      await tester.tap(find.text('多选'));
      await tester.pump();
      expect(locked, isTrue);
      var restarted = false;
      final scrolling = pages.position.isScrollingNotifier;
      scrolling.addListener(() {
        if (scrolling.value) restarted = true;
      });
      await finger.moveTo(tester.getCenter(_tab('迁移')));
      await tester.pumpAndSettle();
      expect(restarted, isFalse);
      expect(scrolling.value, isFalse);
      expect(pages.page, closeTo(1, .001));
      await finger.up();
      await tester.pumpAndSettle();
      expect(pages.page, closeTo(1, .001));
    });
  }

  testWidgets('浏览三子栏各自保留位置，重选底栏只滚动当前子栏', (tester) async {
    await _withEmptyLibrary(tester, () async {
      await tester.tapWhenReady(_navigation('浏览'));
      await tester.see(find.text('本地图源').hitTestable());
      // 短视口让三个子栏在空库状态下都有实际可滚动的距离。
      tester.view.physicalSize = const Size(411, 270);
      await tester.pumpAndSettle();
      final vertical = find.descendant(of: find.byType(PageView), matching: find.byType(CustomScrollView))
          .hitTestable(at: const Alignment(0, -.5));
      ScrollPosition current() => tester.widget<CustomScrollView>(vertical).controller!.position;
      final saved = <String, (ScrollPosition, double)>{};
      Future<void> select(String label) async {
        await tester.tap(_tab(label));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        if (!saved.containsKey(label)) {
          final marker = const {'图源': '本地图源', '扩展': '一键添加 SuperXD 插件中心', '迁移': '还没有可迁移的漫画'}[label]!;
          await tester.see(find.text(marker));
        }
        await tester.until(() => vertical.evaluate().length == 1 && current().maxScrollExtent > 0, '等待 $label 列表');
      }

      for (final label in ['图源', '扩展', '迁移']) {
        await select(label);
        final position = current();
        expect(position.pixels, 0);
        position.jumpTo(position.maxScrollExtent / 2);
        await tester.pump();
        saved[label] = (position, position.pixels);
        expect(position.pixels, greaterThan(0), reason: label);
      }
      await select('扩展');
      expect((current(), current().pixels), saved['扩展']);
      await tester.tap(_navigation('浏览'));
      await tester.pumpAndSettle();
      expect(current().pixels, 0);
      for (final label in ['图源', '迁移']) {
        await select(label);
        expect((current(), current().pixels), saved[label], reason: label);
      }
    });
  });

  testWidgets('iOS 在浏览正文右滑优先翻页，图源边界不误退，离开正文仍可侧滑返回', (tester) async {
    await _withEmptyLibrary(tester, () async {
      await _selectNavigation(tester, '浏览');
      await tester.tapWhenReady(_tab('扩展'));
      await tester.see(find.text('一键添加 SuperXD 插件中心').hitTestable());
      Future<void> swipe(double y) async {
        await tester.timedDragFrom(Offset(24, y), const Offset(320, 0), const Duration(milliseconds: 450));
        await tester.pumpAndSettle();
      }
      for (var i = 0; i < 2; i++) {
        await swipe(330);
        await tester.see(find.text('本地图源').hitTestable());
        expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, closeTo(0, .001));
      }
      await swipe(36);
      expect(find.byType(MangaPage), findsNothing);
      expect(find.text('百宝箱'), findsOneWidget);
    }, pushRoute: true);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('扩展反选至零仍锁住分栏，iOS 侧滑只收起多选顶栏', (tester) async {
    Future<MangaTestRuntime> openWithExtension(WidgetTester tester) async {
      final feed = await tester.resolve(MangaTestFeedPlugin.create());
      final root = Directory.systemTemp.createTempSync('manga-nav-ext-');
      addTearDown(() => root.delete(recursive: true));
      final workspace = await tester.resolve(openMangaGatewayWorkspace(
        Directory('${root.path}/manga'),
        cacheDirectory: Directory('${root.path}/cache'),
        vault: MemoryMangaRemoteVault(),
        network: null,
        envelopeVerifier: feed.verifier,
        client: MockClient((request) async => feed.handle(request) ?? (throw StateError('unexpected'))),
      ));
      await tester.resolve(feed.installInto(workspace));
      return MangaTestRuntime(MangaService(workspace: workspace, publisher: FakePublisher()));
    }

    await _withEmptyLibrary(tester, () async {
      await _selectNavigation(tester, '浏览');
      await tester.tapWhenReady(_tab('扩展'));
      final title = find.text(MangaTestFeedPlugin.pluginName);
      await tester.see(title.hitTestable());
      CampusAdaptiveNavigationBar shell() => tester.widget<CampusAdaptiveNavigationBar>(find.byType(CampusAdaptiveNavigationBar));
      final switchTab = shell().onSelected;
      expect(shell().showReplacement, isFalse);
      await tester.longPress(title);
      await tester.pumpAndSettle();
      final bar = find.byType(AppBar);
      Finder inBar(Finder target) => find.descendant(of: bar, matching: target);
      expect(inBar(find.text('已选 1 项')), findsOneWidget);
      final batch = find.byType(CampusBatchBar);
      expect(shell().showReplacement, isTrue);
      expect(tester.widget<CampusBatchBar>(batch).count, 1);
      expect(tester.widget<CampusBatchBar>(batch).actions.where((action) => action.onTap != null), hasLength(1));
      expect(_navigation('历史').hitTestable(), findsNothing);
      await tester.tap(inBar(find.byTooltip('反选')));
      await tester.pumpAndSettle();
      expect(inBar(find.text('已选 0 项')), findsOneWidget);
      expect(find.text('已选 0 项'), findsOneWidget);
      expect(inBar(find.byTooltip('全选')), findsOneWidget);
      expect(inBar(find.byTooltip('关闭')), findsOneWidget);
      // 选中数为 0 仍处于扩展多选。进入选择前发出的切栏回调到达也不能换栏。
      switchTab(2);
      await tester.pumpAndSettle();
      expect(shell().selected, 3);
      expect(shell().showReplacement, isTrue);
      final empty = tester.widget<CampusBatchBar>(batch);
      expect(empty.count, 0);
      expect(empty.actions.map((action) => action.label), ['启用 (0)', '停用 (0)']);
      expect(empty.actions.every((action) => action.onTap == null), isTrue);
      expect(tester.widget<PageView>(find.byType(PageView)).physics, isA<NeverScrollableScrollPhysics>());
      await tester.timedDragFrom(const Offset(24, 330), const Offset(320, 0), const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(find.text('已选 0 项'), findsNothing);
      expect(inBar(find.text('浏览')), findsOneWidget);
      expect(shell().showReplacement, isFalse);
      expect(batch, findsNothing);
      expect(tester.widget<MangaTabs>(_tabs).selected, 1);
      expect(title.hitTestable(), findsOneWidget);
    }, pushRoute: true, openRuntime: openWithExtension);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('书架分类条横拖只滚动，点击才切换分类', (tester) async {
    final selected = <int>[];
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(
        body: SizedBox(
          width: 260,
          child: MangaTabs(
            labels: [for (var i = 0; i < 8; i++) '分类 $i'],
            selected: 0,
            onSelected: selected.add,
          ),
        ),
      ),
    ));
    final last = find.text('分类 7').hitTestable();
    expect(last, findsNothing);
    await tester.drag(find.byType(MangaTabs), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(selected, [7]);
  });

  testWidgets('书架变宽分类按实际槽位跟手插值，翻到末页时自动露出完整选中项', (tester) async {
    final pages = PageController();
    addTearDown(pages.dispose);
    var selected = 0;
    const labels = ['全部', '春季新作推荐', '短篇', '一周一话', '长篇冒险', '科幻'];
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: SizedBox(
        width: 300,
        child: StatefulBuilder(builder: (_, setState) => Column(children: [
          MangaTabs(
            labels: labels,
            counts: const [200, 3, 0, 5, 69, 11],
            selected: selected,
            progress: pages,
            onSelected: pages.jumpToPage,
          ),
          Expanded(child: PageView.builder(
            controller: pages,
            onPageChanged: (index) => setState(() => selected = index),
            itemCount: labels.length,
            itemBuilder: (_, index) => Center(child: Text('分页 $index')),
          )),
        ])),
      )),
    ));
    final tabs = find.byType(MangaTabs);
    final slots = find.descendant(of: tabs, matching: find.byType(InkWell));
    final line = find.byKey(const ValueKey('manga-tabs-indicator'));
    expect(tester.getSize(tabs).height, 48);
    expect(tester.getSize(line).height, 3);
    expect(find.text('200'), findsOneWidget);
    expect(find.text('0'), findsNothing);
    expect(find.text(labels.last).hitTestable(), findsNothing);
    final start = tester.getCenter(slots.at(0)).dx;
    final end = tester.getCenter(slots.at(1)).dx;
    expect(tester.getSize(slots.at(1)).width, isNot(tester.getSize(slots.at(0)).width));
    final drag = await tester.startGesture(tester.getCenter(find.byType(PageView)));
    await drag.moveBy(const Offset(-30, 0));
    await drag.moveBy(const Offset(-75, 0));
    await tester.pump();
    final progress = pages.page!;
    expect(progress, inExclusiveRange(0, .5));
    expect(tester.getCenter(line).dx, closeTo(start + (end - start) * progress, .01));
    await drag.moveBy(const Offset(-150, 0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(selected, 1);
    for (var index = 2; index < labels.length; index++) {
      await tester.drag(find.byType(PageView), const Offset(-225, 0));
      await tester.pumpAndSettle();
      expect(selected, index);
      final slot = tester.getRect(slots.at(index));
      final viewport = tester.getRect(tabs);
      expect(slot.left, greaterThanOrEqualTo(viewport.left));
      expect(slot.right, lessThanOrEqualTo(viewport.right));
      expect(tester.getCenter(line).dx, closeTo(slot.center.dx, .01));
    }
  });

  testWidgets('书架重按回顶仅作用于当前分类，全部页位置保持不变', (tester) async {
    await _withEmptyLibrary(tester, () async {
      tester.view.physicalSize = const Size(411, 270);
      await tester.pumpAndSettle();
      ScrollController active() => tester.state<MangaLibraryViewState>(find.byType(MangaLibraryView)).activeController;
      final all = active();
      expect(all.positions, hasLength(1));
      all.jumpTo(all.position.maxScrollExtent / 2);
      await tester.pumpAndSettle();
      final saved = all.offset;
      expect(saved, greaterThan(0));
      await tester.tapWhenReady(find.text('短篇'));
      await tester.see(find.text('此分类还没有漫画'));
      final category = active();
      expect(category, isNot(same(all)));
      expect(category.positions, hasLength(1));
      expect(category.offset, 0);
      category.jumpTo(category.position.maxScrollExtent / 2);
      await tester.pumpAndSettle();
      expect(category.offset, greaterThan(0));
      await _selectNavigation(tester, '书架');
      await tester.pumpAndSettle();
      expect(category.offset, 0);
      await tester.tapWhenReady(find.text('全部'));
      await tester.see(find.text('书架还是空的'));
      expect(active(), same(all));
      expect(active().offset, saved);
    }, openRuntime: _openWithCategories);
  });

  testWidgets('iOS 书架正文横滑切分类，搜索态右滑只收起顶栏搜索', (tester) async {
    await _withEmptyLibrary(tester, () async {
      int index() => tester.widget<MangaTabs>(find.byType(MangaTabs)).selected;
      Future<void> back() async {
        await tester.timedDragFrom(const Offset(24, 340), const Offset(320, 0), const Duration(milliseconds: 450));
        await tester.pumpAndSettle();
      }
      await tester.drag(find.byType(PageView), const Offset(-310, 0));
      await tester.see(find.text('此分类还没有漫画'));
      expect(index(), 1);
      await tester.tapWhenReady(find.byTooltip('搜索'));
      await tester.see(find.byType(CampusSearchField));
      final search = tester.widget<CampusModuleBar>(find.byType(CampusModuleBar)).search!;
      expect(search.handleBack, isFalse);
      expect(search.hint, '搜索书名或章节');
      await back();
      expect(index(), 1);
      expect(find.byType(CampusSearchField), findsNothing);
      await back();
      expect(index(), 0);
      expect(find.byType(MangaPage), findsOneWidget);
    }, pushRoute: true, openRuntime: _openWithCategories);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  test('八套配色在黑、白及彩色头图上三种文字实绘对比度均达 4.8', () {
    const palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
    expect(palettes, hasLength(8));
    for (final palette in palettes) {
      for (final cover in const [
        Colors.white, Colors.black, Color(0xFF0074CE), Color(0xFFE96014),
        Color(0xFF814586), Color(0xFF29A36F), Color(0xFFFF00FF),
        // 雾蓝的两个临界色，先求浮点遮盖量再量化会跌破目标。
        Color(0xFFACB054), Color(0xFF505041),
      ]) {
        final alpha = mangaHeroVeil(cover, palette);
        expect(alpha, inInclusiveRange(0.0, .95));
        final blended = Color.alphaBlend(palette.backgroundTop.withValues(alpha: alpha), cover);
        // 包含上传到 8 位纹理后的通道量化误差。
        final background = Color(blended.toARGB32()).computeLuminance();
        for (final ink in [palette.onSurface, palette.onSurfaceVariant, palette.primary]) {
          final text = ink.computeLuminance();
          final contrast = (math.max(text, background) + .05) / (math.min(text, background) + .05);
          expect(contrast, greaterThanOrEqualTo(4.8), reason: '${palette.label} ${palette.brightness} $cover $ink');
        }
      }
    }
  });

  testWidgets('五栏窄屏大字可拖到末项，松手只提交一次，读屏有未读总数和无痕状态', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 730);
    addTearDown(tester.view.reset);
    final changes = <int>[], reselections = <int>[];
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(
        body: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: StatefulBuilder(builder: (context, setState) => Align(
              alignment: Alignment.bottomCenter,
              child: CampusNavigationBar(
                selected: changes.lastOrNull ?? 0,
                onSelected: (index) => setState(() => changes.add(index)),
                onReselected: reselections.add,
                items: const [
                  CampusNavItem(label: '书架', icon: CampusIcons.library),
                  CampusNavItem(label: '更新', icon: CampusIcons.reminder, badge: 123, semanticHint: '123 章未读'),
                  CampusNavItem(label: '历史', icon: CampusIcons.history),
                  CampusNavItem(label: '浏览', icon: CampusIcons.compass),
                  CampusNavItem(label: '更多', icon: CampusIcons.manage, dot: true, semanticHint: '无痕模式已开启'),
                ],
              ),
            )),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('99+'), findsOneWidget);
    expect(find.bySemanticsLabel('更新，123 章未读'), findsOneWidget);
    expect(find.bySemanticsLabel('更多，无痕模式已开启'), findsOneWidget);
    final gesture = await tester.startGesture(tester.getCenter(find.text('书架')));
    for (final label in ['更新', '历史', '浏览', '更多']) {
      await gesture.moveTo(tester.getCenter(find.text(label)));
      await tester.pump(const Duration(milliseconds: 40));
      expect(changes, isEmpty);
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(changes, [4]);
    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    expect(reselections, [4]);
    expect(changes, [4]);
    final reverse = await tester.startGesture(tester.getCenter(find.text('更多')));
    await reverse.moveTo(tester.getCenter(find.text('书架')));
    await reverse.cancel();
    await tester.pumpAndSettle();
    expect(changes, [4]);
  });
}
