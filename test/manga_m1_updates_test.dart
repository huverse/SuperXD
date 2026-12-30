import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_updates_page.dart';

import 'form_layout_support.dart' show loadCampusFonts;
import 'manga_ui_support.dart';
import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

final _instant = campusMoment('2026-12-30', 8).millisecondsSinceEpoch;
const _first = '雾港拾遗';
const _second = '星河列车';

MangaUpdateEntry _entry(
  int chapter, {
  int book = 1,
  bool read = false,
  bool marked = false,
  int page = 0,
  bool local = false,
  bool offline = false,
  bool eligible = true,
}) => MangaUpdateEntry(
  mangaId: book,
  chapterId: chapter,
  title: switch (book) { 1 => _first, 2 => _second, _ => '书目$book' },
  chapterName: '第$chapter话',
  chapterNumber: chapter.toDouble(),
  fetchedAt: _instant - chapter,
  sourceId: local ? '0' : '99',
  sourceName: local ? '本地' : '测试图源',
  local: local,
  offline: offline,
  downloadable: eligible && !offline && !local,
  read: read,
  bookmarked: marked,
  lastPageRead: page,
);

class _Activity extends Fake implements MangaWorkspacePort, MangaActivityWorkspacePort {
  final entries = <MangaUpdateEntry>[];
  final pages = <MangaUpdateFilter>[];
  final groups = <({String day, int id, int days, int? before, MangaUpdateFilter filter})>[];
  final changes = <({Set<int> ids, bool? read, bool? bookmark})>[];
  final enqueued = <int>[];
  final deleted = <int>[];
  final offlineReads = <int>[];
  bool failSources = false;
  bool local = false;
  int upperBound = _instant;
  int scans = 0;
  int checks = 0;
  int? failAfterDelete;
  Completer<void>? writing;
  Completer<void>? checkingSelection;
  Completer<void>? deleting;

  @override
  Future<bool> hasMangaPin() async => false;
  @override
  Future<MangaReaderPreferences> readerPreferences() async => const MangaReaderPreferences();
  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings();
  @override
  Future<MangaModuleOverview> overview() async => MangaModuleOverview(lastCheckedAt: _instant);
  @override
  Future<MangaLibraryPreferences> preferences() async => const MangaLibraryPreferences();
  @override
  Future<List<MangaCategory>> categories() async => const [MangaCategory(id: 7, name: '连载中', order: 1)];
  @override
  Future<List<MangaLibraryEntry>> library({
    MangaLibraryPreferences preferences = const MangaLibraryPreferences(),
    String query = '',
    bool favorite = true,
    bool downloadedOnly = false,
    MihonSourceId? sourceId,
    int? categoryId,
    int offset = 0,
    int limit = 100,
  }) async => [];
  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => Stream.value(const []);
  @override
  Future<MangaDownloadQuotaUsage> downloadQuota() async => const MangaDownloadQuotaUsage(quotaBytes: 1 << 30, usedBytes: 0);

  @override
  Future<List<MangaSourceGroup>> librarySources() async {
    if (failSources) throw StateError('图源读取失败');
    return [
      const MangaSourceGroup(sourceId: MihonSourceId.local, name: '本地', count: 1),
      if (!local) const MangaSourceGroup(sourceId: MihonSourceId(99), name: '测试图源', count: 2),
    ];
  }

  @override
  Future<MangaImportResult> scanLocal() async {
    scans++;
    return const MangaImportResult(mangaCount: 1, chapterCount: 1);
  }

  @override
  Future<MangaLibraryUpdateResult> updateLibrary({
    void Function(MangaLibraryUpdateProgress)? onProgress,
    Future<void>? cancel,
  }) async {
    checks++;
    return const MangaLibraryUpdateResult();
  }

  Iterable<MangaUpdateEntry> _matching(MangaUpdateFilter filter) =>
      entries.where((e) => (!filter.unread || !e.read) && (!filter.bookmarked || e.bookmarked));

  @override
  Future<MangaUpdatesPageResult> recentUpdatesPage({
    int days = 30,
    int limit = 60,
    MangaUpdateFilter filter = const MangaUpdateFilter(),
    MangaUpdateCursor? after,
    int? beforeMs,
  }) async {
    pages.add(filter);
    final rows = _matching(filter).toList();
    final start = after == null ? 0 : rows.indexWhere((e) => e.chapterId == after.chapterId) + 1;
    final items = rows.skip(start).take(limit).toList();
    final more = start + items.length < rows.length;
    return MangaUpdatesPageResult(
      items: items,
      beforeMs: beforeMs ?? upperBound,
      hasMore: more,
      nextCursor: more ? MangaUpdateCursor(
        fetchedAt: items.last.fetchedAt, mangaId: items.last.mangaId,
        chapterNumber: items.last.chapterNumber, chapterId: items.last.chapterId,
      ) : null,
    );
  }

  @override
  Future<List<MangaUpdateEntry>> updatesForBookDay(
    DateTime campusDay,
    int mangaId, {
    int days = 30,
    MangaUpdateFilter filter = const MangaUpdateFilter(),
    int? beforeMs,
  }) async {
    groups.add((day: formatCampusDate(campusDay), id: mangaId, days: days, before: beforeMs, filter: filter));
    if (checkingSelection case final gate?) await gate.future;
    return _matching(filter).where((e) => e.mangaId == mangaId).toList();
  }

  @override
  Future<void> setChapters(
    Set<int> chapterIds, {
    bool? read,
    bool? bookmark,
    required void Function(Iterable<int>) onApplied,
  }) async {
    changes.add((ids: Set.of(chapterIds), read: read, bookmark: bookmark));
    onApplied(chapterIds);
    if (writing case final gate?) await gate.future;
  }

  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds) async => enqueued.addAll(chapterIds);

  @override
  Future<Set<int>> offlineChapterIds(int mangaId) async {
    offlineReads.add(mangaId);
    return {for (final row in entries) if (row.mangaId == mangaId && row.offline) row.chapterId};
  }

  @override
  Future<void> deleteOfflineChapter(int chapterId) async {
    deleted.add(chapterId);
    if (deleting case final gate?) await gate.future;
    final index = entries.indexWhere((e) => e.chapterId == chapterId);
    entries[index] = _entry(chapterId, book: entries[index].mangaId);
    if (chapterId == failAfterDelete) throw StateError('索引已删除，外部清理失败');
  }
}

Finder _cover(String title) => find.byWidgetPredicate((w) => w is MangaCoverTile && w.fallbackTitle == title);
Finder _action(String label) => find.byWidgetPredicate((w) => w is CampusBatchButton && w.action == label);
Finder _arrow(String label) => find.byWidgetPredicate((w) => w is IconButton && w.tooltip == label);
Finder _nav(String label) => find.descendant(of: find.byType(CampusNavigationBar), matching: find.text(label));

void main() {
  late _Activity workspace;
  late MangaService service;
  setUp(() {
    workspace = _Activity();
    service = MangaService(workspace: workspace, publisher: FakePublisher());
    addTearDown(service.dispose);
  });

  Future<void> open(WidgetTester tester, {bool shell = false, double scale = 1}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 730);
    addTearDown(tester.view.reset);
    final runtime = MangaTestRuntime(service);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(palette: CampusPalette.darkValues.first),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: shell ? MangaPage(runtime: runtime) : MangaUpdatesPage(
        service: service, runtime: runtime, lastCheckedAt: _instant,
      ),
    ));
    await tester.pumpAndSettle();
    if (shell) {
      if (Theme.of(tester.element(find.byType(MangaPage))).platform == TargetPlatform.iOS && _nav('更新').evaluate().isEmpty) {
        tester.widget<CampusAdaptiveNavigationBar>(find.byType(CampusAdaptiveNavigationBar)).onSelected(1);
      } else {
        await tester.tap(_nav('更新'));
      }
      await tester.pumpAndSettle();
    }
  }

  Future<void> select(WidgetTester tester) async {
    await tester.longPress(find.text(_first));
    await tester.pumpAndSettle();
  }

  for (final scale in [1.0, 1.3]) {
    testWidgets('360dp × $scale 同日 A-B-A 合组，展开折叠不移动封面、标题和箭头，读态不移动书名', (tester) async {
      await loadCampusFonts(tester);
      workspace.entries.addAll([_entry(1), _entry(2, book: 2), _entry(3, read: true)]);
      await open(tester, scale: scale);
      expect(find.text('检查于 00:08'), findsOneWidget);
      expect(findDotted('2章更新 · 1未读'), findsOneWidget);
      expect(find.text('第1话'), findsNothing);
      expect(find.byType(MangaBookSeal), findsNWidgets(2));
      final cover = tester.getRect(_cover(_first));
      final title = tester.getRect(find.text(_first));
      final arrow = tester.getRect(_arrow('展开'));
      final row = find.ancestor(of: find.text(_first), matching: find.byType(CampusCardRow));
      expect(tester.getSize(row).height, inInclusiveRange(84, 120));
      expect(cover.size, const Size(40, 60));
      expect(cover.left, 28);
      expect(title.left - cover.right, 16);
      expect(arrow.size, const Size.square(48));
      final dot = find.descendant(
        of: row, matching: find.byWidgetPredicate((w) => w is DecoratedBox && w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).color == CampusPalette.darkValues.first.unreadMark),
      );
      final fade = find.ancestor(of: dot, matching: find.byType(AnimatedOpacity)).first;
      final rotation = find.descendant(of: row, matching: find.byType(AnimatedRotation));
      expect(tester.getSize(dot), const Size.square(8));
      expect(tester.getCenter(dot).dx, cover.right + 8);
      expect(tester.widget<AnimatedOpacity>(fade).opacity, 1);
      expect(tester.widget<AnimatedRotation>(rotation).turns, 0);
      final secondX = tester.getTopLeft(find.text(_second)).dx;
      expect(secondX, title.left);
      await tester.tap(_arrow('展开'));
      await tester.pumpAndSettle();
      expect(tester.getRect(_cover(_first)), cover);
      expect(tester.getRect(find.text(_first)), title);
      expect(tester.getRect(_arrow('收起')), arrow);
      expect(tester.widget<AnimatedOpacity>(fade).opacity, 0);
      expect(tester.widget<AnimatedRotation>(rotation).turns, .5);
      expect(tester.widget<AnimatedRotation>(rotation).duration, const Duration(milliseconds: 200));
      expect(find.byType(MangaCoverTile), findsNWidgets(2));
      expect(tester.widget<Text>(find.text('第1话')).style!.color, CampusPalette.darkValues.first.onSurface);
      expect(tester.widget<Text>(find.text('第3话')).style!.color, CampusPalette.darkValues.first.onSurfaceVariant);
      expect(tester.getTopLeft(find.text('第3话')).dy, lessThan(tester.getTopLeft(find.text('第1话')).dy));
      expect(find.byType(MangaChapterDownloadButton), findsNWidgets(3));
      for (final chapter in ['第1话', '第3话']) {
        final target = find.text(chapter);
        expect(tester.getTopLeft(target).dx, title.left);
        final subrow = find.ancestor(of: target, matching: find.byType(CampusCardRow));
        expect(tester.getSize(subrow).height, greaterThanOrEqualTo(48));
      }
      final dividers = find.descendant(of: find.byType(CampusSliverCard), matching: find.byType(Divider));
      expect(dividers, findsOneWidget);
      // scanTexts 用左上角加原始宽高，旋转半圈后左上角其实在右下。单独验这个字形的四角投影。
      final glyph = tester.renderObject<RenderBox>(find.descendant(of: rotation, matching: find.byType(RichText)));
      final rect = MatrixUtils.transformRect(glyph.getTransformTo(null), Offset.zero & glyph.size);
      expect(rect.center, arrow.center);
      expect(arrow.intersect(rect), rect);
      expect(rect.size, const Size.square(20));
      expect(scanTexts(tester).where((issue) =>
          issue.kind != 'parent-clip' || issue.text != String.fromCharCode(CampusIcons.expand.codePoint)), isEmpty);
      await tester.tap(find.text(_first));
      await tester.pumpAndSettle();
      expect(tester.getRect(_cover(_first)), cover);
      expect(tester.getRect(find.text(_first)), title);
      expect(tester.getRect(_arrow('展开')), arrow);
      workspace.entries[1] = _entry(2, book: 2, read: true);
      service.refresh();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text(_second)).dx, secondX);
      expect(tester.takeException(), isNull);
    });

    testWidgets('360dp × $scale 折叠多选有全选、半选角标，固定五格替换底栏并锁定切栏', (tester) async {
      await loadCampusFonts(tester);
      workspace.entries.addAll([_entry(1, local: true), _entry(2, local: true)]);
      await open(tester, scale: scale, shell: true);
      final nav = find.byType(CampusAdaptiveNavigationBar);
      final before = tester.widget<CampusAdaptiveNavigationBar>(nav);
      await select(tester);
      expect(workspace.groups.single.day, '2026-12-30');
      expect(workspace.groups.single.id, 1);
      expect(workspace.groups.single.before, _instant);
      expect(find.text('已选2/2章'), findsOneWidget);
      expect(tester.widget<MangaCoverTile>(_cover(_first)).selected, isTrue);
      final badge = find.descendant(
        of: _cover(_first),
        matching: find.byWidgetPredicate((w) => w is DecoratedBox &&
            w.decoration is BoxDecoration && (w.decoration as BoxDecoration).shape == BoxShape.circle),
      );
      final badgeRect = tester.getRect(badge);
      expect(badgeRect.size, const Size.square(24));
      expect(badgeRect.right, closeTo(tester.getRect(_cover(_first)).right, 2));
      expect(find.descendant(of: badge, matching: find.byIcon(CampusIcons.check)), findsOneWidget);
      expect(tester.widget<CampusAdaptiveNavigationBar>(nav).showReplacement, isTrue);
      expect(_nav('书架'), findsNothing);
      final batch = find.byType(CampusBatchBar);
      final actions = tester.widget<CampusBatchBar>(batch).actions;
      expect(actions.map((a) => a.action), ['下载', '标已读', '标未读', '书签', '删除离线']);
      expect(actions.map((a) => a.compact), ['下载', '已读', '未读', '书签', '删除']);
      expect(actions.first.onTap, isNull);
      expect(actions.last.onTap, isNull);
      expect(actions.last.destructive, isTrue);
      for (final action in actions) {
        expect(tester.getRect(_action(action.action!)).shortestSide, greaterThanOrEqualTo(48));
      }
      expect(scanTexts(tester), isEmpty);
      before.onSelected(2);
      await tester.pumpAndSettle();
      expect(tester.widget<CampusAdaptiveNavigationBar>(nav).selected, 1);
      await tester.tap(_arrow('展开'));
      await tester.pumpAndSettle();
      expect(find.byType(MangaChapterDownloadButton), findsNothing);
      await tester.tap(find.text('第1话'));
      await tester.pumpAndSettle();
      await tester.tap(_arrow('收起'));
      await tester.pumpAndSettle();
      expect(tester.widget<MangaCoverTile>(_cover(_first)).partialSelected, isTrue);
      expect(tester.getRect(badge), badgeRect);
      expect(find.descendant(of: badge, matching: find.byIcon(CampusIcons.operatorSubtract)), findsOneWidget);
      expect(find.text('已选1/2章'), findsOneWidget);
      await tester.tap(find.byTooltip('全选'));
      await tester.pumpAndSettle();
      expect(find.text('已选2/2章'), findsOneWidget);
      await tester.tap(find.byTooltip('取消全部选择'));
      await tester.pumpAndSettle();
      expect(tester.widget<CampusAdaptiveNavigationBar>(nav).showReplacement, isFalse);
      expect(_nav('书架'), findsOneWidget);
      expect(batch, findsNothing);
    });
  }

  testWidgets('整组选取沿用第一页时间上界，取消全部选择也移除尚未翻到的章节', (tester) async {
    workspace.entries.addAll([
      _entry(1), _entry(2),
      for (var i = 3; i <= 60; i++) _entry(i, book: i),
      _entry(61),
    ]);
    await open(tester);
    expect(workspace.pages, hasLength(1));
    await select(tester);
    expect(workspace.groups.single.before, _instant);
    expect(workspace.groups.single.filter, workspace.pages.first);
    expect(find.text('已选3/3章'), findsOneWidget);
    expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 3);
    await tester.tap(_arrow('展开'));
    await tester.pumpAndSettle();
    expect(find.text('已选3/3章'), findsOneWidget, reason: '跨窗整组只展开一部分时，必须继续显示实际操作范围');
    await tester.tap(find.byTooltip('全选'));
    await tester.pumpAndSettle();
    expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 61);
    await tester.tap(find.byTooltip('取消全部选择'));
    await tester.pumpAndSettle();
    expect(find.byType(CampusBatchBar), findsNothing);
    expect(find.byTooltip('检查更新'), findsOneWidget);
  });

  Future<void> selectWindowEnd(WidgetTester tester, int tail) async {
    // 另一书的章节折成一行，视口未满自动续页，仍要读足十页才会出现换窗按钮。
    workspace.entries.addAll([
      for (var chapter = 1; chapter <= 598; chapter++) _entry(chapter, book: 2, local: true),
      for (var chapter = 599; chapter <= 600 + tail; chapter++) _entry(chapter, offline: true),
    ]);
    await open(tester);
    expect(workspace.pages, hasLength(10));
    expect(find.text('下一组'), findsOneWidget);
    workspace.upperBound++;
    await tester.tap(find.text(_first));
    await tester.pumpAndSettle();
    expect(find.text('第601话'), findsNothing);
    final gate = workspace.checkingSelection = Completer<void>();
    await tester.longPress(find.text('第599话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第600话'));
    await tester.pumpAndSettle();
    await tester.tap(_arrow('收起'));
    await tester.pumpAndSettle();
    expect(find.text('已选2/2章'), findsNothing);
    expect(tester.widget<MangaCoverTile>(_cover(_first)).partialSelected, isTrue);
    expect(workspace.groups.single, (day: '2026-12-30', id: 1, days: 30, before: _instant, filter: workspace.pages.first));
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('已选2/${tail + 2}章'), findsOneWidget);
  }

  Future<void> pendingDelete(WidgetTester tester, String window) async {
    final gate = workspace.deleting = Completer<void>();
    await tester.tap(_action('删除离线'));
    await tester.pumpAndSettle();
    expect(find.textContaining('所选 2 章'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(workspace.deleted, hasLength(1));
    final jump = find.ancestor(of: find.text(window), matching: find.byWidgetPredicate((w) => w is FilledButton));
    expect(tester.widget<FilledButton>(jump).enabled, isFalse);
    await tester.tap(jump);
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();
    expect(workspace.deleted, unorderedEquals([599, 600]));
    expect(find.byType(CampusBatchBar), findsNothing);
  }

  for (final tail in [1, 2]) {
    testWidgets('同日同书跨 600 条窗口，尾窗 $tail 章半选和展开共用成员，只删首窗 599 与 600', (tester) async {
      await selectWindowEnd(tester, tail);
      await tester.tap(find.text('下一组'));
      await tester.pumpAndSettle();
      expect(workspace.pages, hasLength(11));
      expect(find.text('已选2/${tail + 2}章'), findsOneWidget);
      expect(tester.widget<MangaCoverTile>(_cover(_first)).selected, isFalse);
      expect(tester.widget<MangaCoverTile>(_cover(_first)).partialSelected, isTrue);
      expect(find.descendant(of: _cover(_first), matching: find.byIcon(CampusIcons.operatorSubtract)), findsOneWidget);
      await tester.tap(_arrow('展开'));
      await tester.pumpAndSettle();
      expect(find.text('已选2/${tail + 2}章'), findsOneWidget);
      expect(find.text('第599话'), findsNothing);
      expect(find.text('第600话'), findsNothing);
      for (var chapter = 601; chapter <= 600 + tail; chapter++) {
        final row = find.ancestor(of: find.text('第$chapter话'), matching: find.byType(CampusCardRow));
        final check = find.descendant(of: row, matching: find.byType(Checkbox));
        expect(tester.widget<Checkbox>(check).value, isFalse);
      }
      await pendingDelete(tester, '上一组');
      expect(workspace.groups.last, workspace.groups.first);
    });
  }

  testWidgets('首窗同书仅一章，未核实前不显示全选，核实后显示跨窗半选', (tester) async {
    workspace.entries.addAll([
      for (var i = 1; i < 600; i++) _entry(i, book: 2, local: true),
      _entry(600), _entry(601),
    ]);
    await open(tester);
    final gate = workspace.checkingSelection = Completer<void>();
    await tester.longPress(find.text(_first));
    await tester.pumpAndSettle();
    expect(tester.widget<MangaCoverTile>(_cover(_first)).partialSelected, isTrue);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('已选1/2章'), findsOneWidget);
    expect(tester.widget<MangaCoverTile>(_cover(_first)).partialSelected, isTrue);
  });

  testWidgets('首窗批量删除等待文件回执时禁用下一组', (tester) async {
    await selectWindowEnd(tester, 2);
    await pendingDelete(tester, '下一组');
  });

  testWidgets('整组查询允许三种返回退出，迟到结果不能覆盖新一轮选择', (tester) async {
    workspace.entries.addAll([_entry(1), _entry(2)]);
    await open(tester, shell: true);
    Completer<void>? previous;
    for (final back in ['系统', '顶栏', '侧滑']) {
      final gate = workspace.checkingSelection = Completer<void>();
      await tester.longPress(find.text(_first));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      if (previous != null) {
        previous.complete();
        await tester.pump();
      }
      expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 0);
      switch (back) {
        case '顶栏':
          await tester.tap(find.byTooltip('关闭'));
        case '系统':
          await tester.binding.handlePopRoute();
        case '侧滑':
          await tester.timedDragFrom(const Offset(24, 330), const Offset(300, 0), const Duration(milliseconds: 450));
      }
      await tester.pumpAndSettle();
      expect(find.byType(CampusBatchBar), findsNothing);
      expect(find.byTooltip('检查更新'), findsOneWidget);
      previous = gate;
    }
    previous!.complete();
    await tester.pumpAndSettle();
    expect(workspace.groups, hasLength(3));
    expect(find.byType(CampusBatchBar), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('未读进度与书签图标在章节名后显示，使用书签反向动作且提交期间拦截返回和切栏', (tester) async {
    workspace.entries.add(_entry(1, marked: true, page: 11));
    await open(tester, shell: true);
    expect(findDotted('第1话 · 第12页'), findsOneWidget);
    final mark = tester.widget<CampusIcon>(find.byWidgetPredicate((w) => w is CampusIcon && w.icon == CampusIcons.bookmark));
    expect(mark.size, 14);
    expect(mark.color, CampusPalette.darkValues.first.accentText);
    await select(tester);
    final flag = _action('取消书签');
    expect(tester.widget<CampusBatchButton>(flag).compact, '取消');
    final gate = workspace.writing = Completer<void>();
    await tester.tap(flag);
    await tester.pumpAndSettle();
    expect(find.text('取消书签？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '取消书签'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(workspace.changes.single.bookmark, isFalse);
    expect(workspace.changes.single.ids, {1});
    final nav = find.byType(CampusAdaptiveNavigationBar);
    tester.widget<CampusAdaptiveNavigationBar>(nav).onSelected(0);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(tester.widget<CampusAdaptiveNavigationBar>(nav).selected, 1);
    expect(tester.widget<CampusBatchButton>(flag).busy, isTrue);
    expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 1);
    gate.complete();
    await tester.pumpAndSettle();
    expect(_nav('书架'), findsOneWidget);
    expect(find.byType(CampusBatchBar), findsNothing);
  });

  testWidgets('批量标未读必须确认，取消保留选择，仅修改已读状态', (tester) async {
    workspace.entries.add(_entry(1, read: true, marked: true));
    await open(tester);
    await select(tester);
    expect(tester.widget<CampusBatchButton>(_action('标已读')).onTap, isNull);
    await tester.tap(_action('标未读'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(workspace.changes, isEmpty);
    await tester.tap(_action('标未读'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '标记未读'));
    await tester.pumpAndSettle();
    expect(workspace.changes.single.ids, {1});
    expect(workspace.changes.single.read, isFalse);
    expect(workspace.changes.single.bookmark, isNull);
    expect(find.byType(CampusBatchBar), findsNothing);
  });

  testWidgets('确认取消书签时书签状态变化，刷新后保留选择，不反向添加', (tester) async {
    workspace.entries.add(_entry(1, marked: true));
    await open(tester);
    await select(tester);
    await tester.tap(_action('取消书签'));
    await tester.pumpAndSettle();
    workspace.entries[0] = _entry(1);
    await tester.tap(find.widgetWithText(FilledButton, '取消书签'));
    await tester.pumpAndSettle();
    expect(workspace.changes, isEmpty);
    expect(find.text('书签已变化，请重新核对'), findsOneWidget);
    expect(_action('书签'), findsOneWidget);
  });

  testWidgets('筛选只改本地更新查询，过滤后可重置，纯本地已有章节仍可重扫', (tester) async {
    workspace.entries.addAll([_entry(1), _entry(2, book: 2, read: true), _entry(3)]);
    await open(tester);
    workspace.upperBound++;
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    for (final label in ['未读', '已开始', '已下载', '有书签', '分类', '图源', '重置']) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('未读'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(workspace.pages.last, const MangaUpdateFilter(unread: true));
    expect(find.text(_second), findsNothing);
    final filter = find.byWidgetPredicate((w) => w is CampusGlassCircleButton && w.label == '筛选');
    expect(tester.widget<CampusGlassCircleButton>(filter).active, isTrue);
    await select(tester);
    expect(workspace.groups.single.filter, workspace.pages.last);
    expect(workspace.groups.single.before, workspace.upperBound);
    await tester.tap(find.byTooltip('取消全部选择'));
    await tester.pumpAndSettle();
    await tester.tap(filter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(workspace.pages.last.isEmpty, isTrue);
    expect(find.text(_second), findsOneWidget);
    expect(tester.widget<CampusGlassCircleButton>(filter).active, isFalse);
    workspace.local = true;
    workspace.entries
      ..clear()
      ..add(_entry(1, local: true));
    service.refresh();
    await tester.pumpAndSettle();
    expect(find.byType(MangaChapterDownloadButton), findsNothing);
    for (var round = 1; round <= 2; round++) {
      await tester.tap(find.byTooltip('重扫本地文件'));
      await tester.pumpAndSettle();
      expect(workspace.scans, round);
      expect(workspace.checks, 0);
      expect(find.text(_first), findsOneWidget);
    }
  });

  testWidgets('读取书架图源失败不能误触远端检查，重试后恢复本地重扫入口', (tester) async {
    workspace
      ..local = true
      ..failSources = true;
    await open(tester);
    expect(find.text('无法读取书架图源'), findsOneWidget);
    expect(find.byTooltip('检查更新'), findsNothing);
    workspace.failSources = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('重扫本地文件'), findsOneWidget);
    expect(workspace.checks, 0);
  });

  testWidgets('批量下载前重查组内资格，书签、离线与绑定变动只提交仍可下载项', (tester) async {
    workspace.entries.addAll([_entry(1), _entry(2), _entry(3)]);
    await open(tester);
    await select(tester);
    workspace.entries[0] = _entry(1, eligible: false);
    workspace.entries[1] = _entry(2, offline: true);
    workspace.entries[2] = _entry(3, marked: true);
    await tester.tap(_action('下载'));
    await tester.pumpAndSettle();
    expect(workspace.enqueued, [3]);
    expect(workspace.groups.length, greaterThanOrEqualTo(2));
    expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 2);
  });

  for (final restored in [false, true]) {
    void invalidate(Object owner) {
      if (restored) {
        service.refresh(restored: true);
      } else {
        service
          ..reportAccess(owner, unlocked: false)
          ..reportAccess(owner, unlocked: true);
      }
    }

    final change = restored ? '恢复备份' : '锁定再解锁';
    testWidgets('批量删除等待确认时$change，作废旧代次操作', (tester) async {
      final owner = Object();
      service
        ..mangaPinEnabled = true
        ..reportAccess(owner, unlocked: true);
      workspace.entries.add(_entry(1, offline: true));
      await open(tester);
      await select(tester);
      await tester.tap(_action('删除离线'));
      await tester.pumpAndSettle();
      expect(workspace.deleted, isEmpty);
      invalidate(owner);
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.pumpAndSettle();
      expect(workspace.deleted, isEmpty);
      expect(service.hasActiveOfflineDelete, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('重新核对标已读资格期间$change，禁止提交旧章节', (tester) async {
      final owner = Object();
      service
        ..mangaPinEnabled = true
        ..reportAccess(owner, unlocked: true);
      workspace.entries.addAll([_entry(1), _entry(2)]);
      await open(tester);
      await select(tester);
      final gate = workspace.checkingSelection = Completer<void>();
      await tester.tap(_action('标已读'));
      await tester.pump();
      expect(workspace.groups.length, greaterThanOrEqualTo(2));
      expect(workspace.changes, isEmpty);
      invalidate(owner);
      gate.complete();
      await tester.pumpAndSettle();
      expect(workspace.changes, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('批量删除发生部分提交时回读离线索引，只保留未删除章节供手动重试', (tester) async {
    workspace.entries.addAll([_entry(1, offline: true), _entry(2, offline: true)]);
    await open(tester);
    await select(tester);
    final gate = workspace.deleting = Completer<void>();
    final epoch = service.offlineRefreshEpoch;
    await tester.tap(_action('删除离线'));
    await tester.pumpAndSettle();
    expect(workspace.deleted, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(service.hasActiveOfflineDelete, isTrue);
    workspace.failAfterDelete = workspace.deleted.single;
    gate.complete();
    await tester.pumpAndSettle();
    expect(service.hasActiveOfflineDelete, isFalse);
    expect(service.offlineRefreshEpoch, epoch + 1);
    expect(workspace.offlineReads, [1, 1], reason: '删除前检查索引，异常后再次核对提交结果');
    expect(workspace.deleted, hasLength(1));
    expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 1);
    await tester.tap(_action('删除离线'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(workspace.deleted, unorderedEquals([1, 2]));
    expect(find.byType(CampusBatchBar), findsNothing);
    expect(service.hasActiveOfflineDelete, isFalse);
  });
}
