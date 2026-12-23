import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_library_tiles.dart';
import 'package:superxd/toolbox/manga/manga_library_view.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'form_layout_support.dart' show loadCampusFonts;
import 'manga_detail_checks.dart' show checkMangaBatchButtons, mangaDetailPolishChecks;
import 'manga_library_checks.dart' show mangaPagedInteractionChecks, mangaShelfBehaviorChecks;
import 'manga_shelf_feed_checks.dart';
import 'manga_ui_support.dart' show MangaWidgetTest;
import 'text_fit_support.dart' show scanTexts;
import 'toolbox_test_support.dart' show FakePublisher;

class _BatchWorkspace extends Fake implements MangaWorkspacePort {}

void main() {
  group('书架操作', mangaShelfBehaviorChecks);
  group('列表换范围', mangaPagedInteractionChecks);
  mangaDetailPolishChecks();
  mangaShelfFeedChecks();

  for (final scale in [1.3, 2.0]) {
    testWidgets('书架多选在 304dp 和 320dp × $scale 的真实悬浮栏触区和完整动作', (tester) async {
      await loadCampusFonts(tester);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final service = MangaService(workspace: _BatchWorkspace(), publisher: FakePublisher());
      final batch = MangaLibraryBatch()..select(true, const MangaLibraryEntry(id: 1, title: '山川'));
      addTearDown(service.dispose);
      addTearDown(batch.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(body: Stack(children: [
          CampusFloatingBar(
            count: 5,
            replacement: true,
            keyboard: false,
            child: Material(
              type: MaterialType.transparency,
              child: CampusNavigationBar(
                selected: 0,
                items: const [
                  CampusNavItem(label: '书架', icon: CampusIcons.library),
                  CampusNavItem(label: '更新', icon: CampusIcons.reminder),
                  CampusNavItem(label: '历史', icon: CampusIcons.history),
                  CampusNavItem(label: '浏览', icon: CampusIcons.compass),
                  CampusNavItem(label: '更多', icon: CampusIcons.manage),
                ],
                onSelected: (_) {},
                showReplacement: true,
                replacement: MangaBatchBar(batch: batch, service: service),
              ),
            ),
          ),
        ])),
      ));
      for (final width in [304.0, 320.0]) {
        tester.view.physicalSize = Size(width, 720);
        await tester.pumpAndSettle();
        checkMangaBatchButtons(tester, ['分配分类', '标记已读', '标记未读', '下载未读', '移出书架']);
      }
      tester.semantics.tap(find.semantics.byLabel('标记已读'));
      await tester.pumpAndSettle();
      expect(find.text('将所选 1 本漫画标记已读？'), findsOneWidget);
    });
  }

  testWidgets('不透明封面上方绘制按压高亮，读屏分别进入详情、长按多选与续读', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    final actions = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: Builder(
        builder: (context) => CustomScrollView(slivers: [
          mangaLibraryTiles(
            context,
            items: const [
              MangaLibraryEntry(id: 8, title: '山川', totalCount: 5, coverPath: 'test/fixtures/manga_native/page.jpg'),
            ],
            mode: MangaViewMode.compactGrid,
            settings: const MangaModuleSettings(portraitColumns: 6, showContinueButton: true, showLocalBadge: false),
            selected: null,
            onTap: (_) => actions.add('详情'),
            onLongPress: (_) => actions.add('多选'),
            onResume: (_) => actions.add('续读'),
          ),
        ]),
      )),
    ));
    final cover = find.byType(MangaCoverTile);
    final image = find.descendant(of: cover, matching: find.byType(RawImage));
    await tester.until(() => image.evaluate().isNotEmpty && tester.widget<RawImage>(image).image != null, '封面首帧');
    final press = await tester.startGesture(tester.getCenter(cover));
    await tester.pump(kPressTimeout);
    await tester.pump(const Duration(milliseconds: 250));
    final ink = find.descendant(of: cover, matching: find.byType(InkWell));
    final context = tester.element(ink);
    expect(Material.of(context), paints..rect(
      rect: Offset.zero & tester.getSize(cover), color: Theme.of(context).highlightColor,
    ));
    await press.up();
    await tester.pumpAndSettle();
    expect(actions, ['详情']);
    final book = find.semantics.byLabel(RegExp('^山川，共 5 章'));
    final resume = tester.getSemantics(find.byKey(const ValueKey('manga-continue-8')));
    expect(book.evaluate().single.id, isNot(resume.id));
    expect(resume.getSemanticsData().hasAction(SemanticsAction.longPress), isFalse);
    tester.semantics.tap(book);
    tester.semantics.longPress(book);
    tester.semantics.tap(find.semantics.byPredicate((node) => node.id == resume.id));
    await tester.pumpAndSettle();
    expect(actions, ['详情', '详情', '多选', '续读']);
  });

  group('书架续读触区', () {
    for (final width in [320, 360, 390, 411, 600, 720]) {
      for (final scale in [1.0, 1.3, 2.0]) {
        testWidgets('竖屏六列 ${width}dp × $scale', (tester) async {
          await _checkShelf(tester, Size(width.toDouble(), 880), scale);
        });
      }
    }
    for (final size in const [
      Size(304, 720), // 可用宽度不足六列。
      Size(360, 320), // 横屏不足七列。
      Size(390, 320),
      Size(411, 320),
      Size(536, 320), // 每格正好 72dp，封面中心不能落进续读区。
      Size(600, 320),
      Size(720, 360),
    ]) {
      testWidgets('分屏与横屏 $size', (tester) async {
        await _checkShelf(tester, size, 2);
      });
    }
  });
}

Future<void> _checkShelf(WidgetTester tester, Size size, double scale) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final available = size.width - CampusGap.large * 2;
  final columns = min(size.width > size.height ? 7 : 6, available ~/ 48);
  final pitch = available / columns;
  final seam = pitch < 72;
  final books = [
    for (var index = 0; index <= columns; index++)
      MangaLibraryEntry(
        id: 8 + index, title: '漫游星海第$index卷', totalCount: 1200, unreadCount: 1001,
        offlineCount: 13, language: 'zh',
      ),
  ];
  final theme = campusTheme();
  final taps = <int>[];
  final resumes = <int>[];
  final selections = <int>[];
  Finder tile(int index) => find.byKey(ValueKey(books[index].id));
  Finder button(int index) => find.byKey(ValueKey('manga-continue-${books[index].id}'));
  Rect cover(int index) => tester.getRect(find.descendant(of: tile(index), matching: find.byType(MangaCoverTile)));

  for (final mode in [MangaViewMode.compactGrid, MangaViewMode.comfortableGrid, MangaViewMode.coverOnly]) {
    taps.clear();
    resumes.clear();
    selections.clear();
    Future<void> show({bool selecting = false}) async {
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(body: Builder(
          builder: (context) => CustomScrollView(slivers: [
            mangaLibraryTiles(
              context,
              items: books,
              mode: mode,
              settings: const MangaModuleSettings(
                portraitColumns: 6, landscapeColumns: 7, showContinueButton: true, showLanguageBadge: true,
              ),
              selected: selecting ? {books.first.id} : null,
              onTap: (item) => taps.add(item.id),
              onResume: (item) => resumes.add(item.id),
              onLongPress: (item) => selections.add(item.id),
            ),
          ]),
        )),
      ));
      expect(tester.takeException(), isNull, reason: mode.name);
      final titles = books.map((book) => book.title).toSet();
      expect(scanTexts(tester).where((issue) => issue.kind.contains('clip') ||
          (issue.kind == 'truncate' && !titles.contains(issue.text))), isEmpty, reason: mode.name);
    }

    await show();
    final first = tester.getRect(tile(0));
    final nextRow = tester.getRect(tile(columns));
    expect(nextRow.top, greaterThanOrEqualTo(first.bottom));
    final targets = <Rect>[];
    for (var i = 0; i < columns; i++) {
      final cell = tester.getRect(tile(i));
      final art = cover(i);
      final target = tester.getRect(button(i));
      expect(cell.top, first.top);
      expect(cell.width, closeTo(pitch, .001));
      expect(art.height, closeTo(1.5 * art.width, .001));
      expect(art.height, greaterThanOrEqualTo(48));
      expect(tester.getSize(button(i)), const Size.square(48));
      expect(target.intersect(cell).width, closeTo(48, .001));
      expect(target.intersect(cell).height, closeTo(48, .001));
      expect(target.contains(art.center), isFalse);
      expect(targets.any(target.overlaps), isFalse);
      targets.add(target);
      if (seam) {
        expect(target.center.dx, closeTo(cell.center.dx, .001));
        expect(target.top, closeTo(art.bottom - (art.height - 48).clamp(0, 22), .001));
        expect(target.top - art.top, greaterThanOrEqualTo(48 - .001));
        expect(tester.getTopLeft(find.text(books[i].title)).dy, greaterThanOrEqualTo(target.bottom - .001));
      } else {
        expect(target.right, closeTo(art.right, .001));
        expect(target.bottom, closeTo(art.bottom, .001));
      }
    }
    final disc = find.descendant(of: button(0), matching: find.byType(Material));
    expect(tester.getSize(disc), Size.square(seam ? 30 : 40));
    // 命中测试覆盖视觉圆之外的四角和两个相邻格之间的分界。
    final inside = targets.first.deflate(.5);
    for (final point in [inside.topLeft, inside.topRight, inside.bottomLeft, inside.bottomRight]) {
      await tester.tapAt(point);
    }
    await tester.tapAt(targets[1].centerLeft + const Offset(.5, 0));
    expect(resumes, [8, 8, 8, 8, 9]);
    expect(taps, isEmpty);
    await tester.tapAt(cover(0).center);
    await tester.longPressAt(cover(0).center);
    expect(taps, [8]);
    expect(selections, [8]);
    await show(selecting: true);
    expect(find.byTooltip('继续阅读'), findsNothing);
    expect(tester.getRect(tile(0)), first);
    expect(tester.getRect(tile(columns)), nextRow);
    await tester.tapAt(targets.first.center);
    expect(taps, [8, 8]);
    expect(resumes, hasLength(5));
  }
}
