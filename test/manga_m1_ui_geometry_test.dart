import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_module_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';

import 'form_layout_support.dart' show loadCampusFonts;
import 'manga_ui_support.dart';
import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

const _title = '雾港拾遗';
const _longTitle = '雾港拾遗与长夜漫游的合成测试书名用于核对两行省略';
const _longChapter = '第６８話 前往另一座港口的列车与长夜漫游';

MangaHistoryRecord _record({
  String title = _title,
  String chapter = '第６８話',
  int id = 1,
  int page = 22,
  bool read = false,
  bool offline = false,
  bool favorite = false,
}) => MangaHistoryRecord(
  mangaId: id,
  chapterId: id * 100 + 68,
  title: title,
  chapterName: chapter,
  readAt: campusMoment(campusToday(), 13 * 60 + 8).millisecondsSinceEpoch,
  readDuration: 1000,
  lastPageRead: page,
  read: read,
  offlineReadable: offline,
  favorite: favorite,
);

class _History extends Fake implements MangaWorkspacePort, MangaActivityWorkspacePort {
  _History(this.rows);

  final List<MangaHistoryRecord> rows;
  final removals = <({int? chapter, int? book})>[];
  final batches = <Set<int>>[];
  final added = <Set<int>>[];
  bool askCategory = false;
  Set<int>? assigned;
  final reads = <int>[];
  final readerReady = Completer<MangaReaderPreferences>();
  Completer<void>? opening;
  Completer<void>? removing;
  bool failWidget = false;
  int clears = 0;
  int syncs = 0;

  @override
  Future<List<MangaHistoryRecord>> history({String query = '', int offset = 0, int limit = 100}) async =>
      rows.where((r) => r.title.contains(query) || r.chapterName.contains(query)).skip(offset).take(limit).toList();

  @override
  Future<MangaRecord> manga(int mangaId) async {
    reads.add(mangaId);
    await opening?.future;
    final row = rows.firstWhere((r) => r.mangaId == mangaId);
    return MangaRecord(
      id: row.mangaId,
      data: BackupManga(source: MihonSourceId.local, url: 'fixture', title: row.title, favorite: row.favorite),
      recentChapterId: row.chapterId,
      resume: const MangaResume(chapterId: 169, chapterName: '下一话', chapterNumber: 69),
    );
  }

  @override
  Future<List<MangaChapterRecord>> chapters(int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(), int offset = 0, int limit = 100,
  }) async => const [];

  @override
  Future<MangaModuleSettings> moduleSettings() async => MangaModuleSettings(defaultCategoryId: askCategory ? null : 0);

  @override
  Future<List<MangaCategory>> categories() async => const [MangaCategory(id: 1, name: '其他分类', order: 1)];

  @override
  Future<int> createCategory(String name) async {
    expect(name, '合成新分类');
    return 42;
  }

  @override
  Future<MangaReaderPreferences> readerPreferences() => readerReady.future;

  @override
  Future<int> pruneCaches() async => 0;

  @override
  Future<void> setFavorite(Set<int> mangaIds, bool favorite, {Set<int>? categoryIds}) async {
    expect(favorite, isTrue);
    added.add({...mangaIds});
    assigned = categoryIds;
  }

  @override
  Future<void> resetHistory({int? chapterId, int? mangaId}) async {
    removals.add((chapter: chapterId, book: mangaId));
    rows.removeWhere((r) => r.mangaId == mangaId || r.chapterId == chapterId);
    if (chapterId == 168) {
      rows.add(MangaHistoryRecord(
        mangaId: 1, chapterId: 167, title: _title, chapterName: '第67話',
        readAt: campusMoment(campusToday(), 12 * 60).millisecondsSinceEpoch, readDuration: 800,
      ));
    }
  }

  @override
  Future<void> resetHistoryBooks(Set<int> mangaIds) async {
    batches.add({...mangaIds});
    await removing?.future;
    rows.removeWhere((r) => mangaIds.contains(r.mangaId));
  }

  @override
  Future<void> clearHistory() async {
    clears++;
    rows.clear();
    if (failWidget) throw MangaHistoryWidgetSyncException(StateError('合成的桌面卡发布失败'));
  }

  @override
  Future<void> syncReadingWidget() async => syncs++;
}

bool _fontsLoaded = false;

Future<MangaService> _open(
  WidgetTester tester,
  _History workspace, {
  double scale = 1,
  bool incognito = false,
  bool downloadedOnly = false,
  bool dark = false,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 730);
  addTearDown(tester.view.reset);
  if (!_fontsLoaded) {
    await loadCampusFonts(tester);
    _fontsLoaded = true;
  }
  final service = MangaService(workspace: workspace, publisher: FakePublisher());
  addTearDown(service.dispose);
  await tester.pumpWidget(MaterialApp(
    theme: campusTheme(palette: dark ? CampusPalette.darkValues.first : CampusPalette.values.first),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: MangaHistoryView(
      service: service, runtime: MangaTestRuntime(service),
      downloadedOnly: downloadedOnly, incognito: incognito,
    ),
  ));
  await tester.pumpAndSettle();
  return service;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _confirm(WidgetTester tester, String scope) async {
  if (scope == '所选') {
    await tester.longPress(find.text(_title));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('移除历史'));
  } else if (scope == '清空') {
    await _tap(tester, find.byTooltip('历史操作'));
    await _tap(tester, find.text('清空全部历史'));
  } else {
    await _tap(tester, find.byTooltip('历史记录操作'));
    await _tap(tester, find.text('移除$scope历史'));
  }
  expect(find.text(scope == '清空' ? '清空' : '移除'), findsOneWidget);
}

void main() {
  for (final scale in [1.0, 1.3]) {
    for (final dark in [false, true]) {
      testWidgets('历史 360dp × $scale 深色=$dark，长书名与章名的菜单、进度、选择共用同一尾槽', (tester) async {
        final workspace = _History([_record(title: _longTitle, chapter: _longChapter)]);
        final service = await _open(tester, workspace, scale: scale, dark: dark);
        final row = find.byType(MangaHistoryRow);
        final title = find.text(_longTitle);
        final tail = find.byKey(const ValueKey('manga-history-tail-1'));
        final cover = find.byType(MangaCoverTile);
        final rowRect = tester.getRect(row);
        final tailRect = tester.getRect(tail);
        expect(rowRect.width, 328);
        expect(rowRect.height, inInclusiveRange(96, scale == 1 ? 120 : 148));
        expect(tailRect.size, const Size.square(48));
        expect(tailRect.right, rowRect.right);
        expect(tester.getCenter(tail).dy, rowRect.center.dy);
        final day = find.textContaining('今天', findRichText: true);
        expect(tester.getRect(day).left, 28);
        expect(find.textContaining('1本', findRichText: true), findsNothing);
        expect(tester.getRect(cover).left, 28);
        expect(tester.getSize(cover), const Size(48, 72));
        expect(tester.getTopLeft(title).dx, 88);
        expect(tester.widget<Text>(title).maxLines, 2);
        expect(tester.widget<Text>(title).overflow, TextOverflow.ellipsis);
        expect(tester.widget<Text>(title).style?.fontSize, 16);
        expect(find.byType(MangaBookSeal), findsOneWidget);
        expect(find.byType(Dismissible), findsNothing);
        expect(find.byTooltip('历史记录操作'), findsOneWidget);
        for (final icon in [CampusIcons.delete, CampusIcons.resume]) {
          expect(find.descendant(of: row, matching: find.byIcon(icon)), findsNothing);
        }
        expect(find.descendant(of: row, matching: find.byType(CampusOverlayGlass)), findsNothing);
        expect(find.textContaining('第68話'), findsOneWidget);
        expect(findDotted('第23页 · 13:08'), findsOneWidget);
        expect(scanTexts(tester).where((issue) => issue.kind != 'truncate'), isEmpty);

        await tester.dragFrom(tailRect.center, const Offset(-240, 0));
        await tester.pumpAndSettle();
        expect(workspace.removals, isEmpty);
        expect(find.text('移除'), findsNothing);
        expect(tester.getRect(tail), tailRect);

        final pending = workspace.opening = Completer<void>();
        await tester.tap(title);
        await tester.pump(const Duration(milliseconds: 149));
        expect(find.byType(CampusProgressRing), findsNothing);
        await tester.tap(title);
        await tester.pump(const Duration(milliseconds: 2));
        await tester.pump(const Duration(milliseconds: 220));
        final ring = find.descendant(of: tail, matching: find.byType(CampusProgressRing));
        expect(tester.getSize(ring), const Size.square(28));
        expect(workspace.reads, [1], reason: '慢续读期间重复按下正文只请求一次');
        expect(tester.getRect(row), rowRect);
        expect(tester.getRect(tail), tailRect);
        // 读书信息返回前锁屏又解锁，旧导航失效，原行可继续多选。
        _relock(service);
        pending.complete();
        await tester.pumpAndSettle();
        expect(find.byType(MangaReaderPage), findsNothing);
        await tester.longPress(title);
        await tester.pumpAndSettle();
        expect(find.text('已选1本'), findsOneWidget);
        expect(find.byTooltip('历史记录操作'), findsNothing);
        expect(tester.getRect(tail), tailRect);
        expect(tester.getRect(row), rowRect);
        final actions = tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).actions;
        expect(actions.map((a) => a.label), ['加入书架', '移除历史']);
        expect(actions.last.destructive, isTrue);
        for (final item in find.byType(CampusBatchButton).evaluate()) {
          expect((item.renderObject as RenderBox).size.shortestSide, greaterThanOrEqualTo(48));
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('窄屏放大一档的九字书名不把末字独留在第二行', (tester) async {
    await _open(tester, _History([_record(title: '雾港拾遗与长夜漫游')]), scale: 1.3);
    expect(scanTexts(tester), isEmpty);
    expect(tester.getSize(find.byType(MangaHistoryRow)).height, lessThanOrEqualTo(148));
  });

  testWidgets('八套配色历史正文与次信息在卡底和选中底上均达到 4.5:1', (tester) async {
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      final workspace = _History([_record()]);
      final service = MangaService(workspace: workspace, publisher: FakePublisher());
      addTearDown(service.dispose);
      await tester.pumpWidget(MaterialApp(
        key: ValueKey((palette.id, palette.brightness)),
        theme: campusTheme(palette: palette),
        home: MangaHistoryView(service: service, runtime: MangaTestRuntime(service)),
      ));
      await tester.pumpAndSettle();
      for (final label in [find.text(_title), find.text('13:08')]) {
        final ink = tester.renderObject<RenderParagraph>(label).text.style!;
        expect(ink.fontSize, greaterThanOrEqualTo(14));
        final surface = campusSurfaceFill(tester.element(label));
        for (final base in [palette.backgroundTop, palette.backgroundBottom, palette.fogSage, palette.fogChampagne, palette.fogPearl]) {
          final normal = Color.alphaBlend(surface, base);
          for (final fill in [normal, Color.alphaBlend(palette.selectedFill, normal)]) {
            final a = Color.alphaBlend(ink.color!, fill).computeLuminance();
            final b = fill.computeLuminance();
            expect((math.max(a, b) + .05) / (math.min(a, b) + .05), greaterThanOrEqualTo(4.5),
                reason: '${palette.id} ${palette.brightness.name} $label');
          }
        }
      }
    }
  });

  testWidgets('历史封面含左侧留白进详情，正文按书籍最新目标续读', (tester) async {
    final workspace = _History([_record()]);
    await _open(tester, workspace);
    final target = tester.getRect(find.byKey(const ValueKey('manga-history-cover-1')));
    expect(target.width, 72);
    expect(target.height, greaterThanOrEqualTo(72));
    await tester.tapAt(Offset(target.left + 2, target.center.dy));
    await tester.pumpAndSettle();
    expect(tester.widget<MangaDetailPage>(find.byType(MangaDetailPage)).mangaId, 1);
    expect(find.byType(MangaReaderPage), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text(_title));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    // 历史停在 168，当前续读候选已是 169。保持加载期间检查实际入栈参数。
    expect(tester.widget<MangaReaderPage>(find.byType(MangaReaderPage)).chapterId, 169);
    await tester.pumpWidget(const SizedBox.shrink());
    workspace.readerReady.complete(const MangaReaderPreferences());
    await tester.pump();
  });

  testWidgets('仅限已下载只淡化不可读的封面与书名，首屏完整日期才显示本数', (tester) async {
    final workspace = _History([
      _record(read: true),
      _record(id: 2, title: '已离线', offline: true, page: 0),
    ]);
    final service = await _open(tester, workspace, downloadedOnly: true);
    final faded = find.byWidgetPredicate((w) => w is Opacity && w.opacity == .5);
    expect(find.ancestor(of: find.byType(MangaCoverTile).first, matching: faded), findsOneWidget);
    expect(find.ancestor(of: find.byType(MangaCoverTile).last, matching: faded), findsNothing);
    final palette = CampusPalette.of(tester.element(find.text(_title)));
    expect(tester.widget<Text>(find.text(_title)).style?.color, palette.onSurfaceVariant);
    expect(tester.widget<Text>(find.text('已离线')).style?.color, palette.onSurface);
    expect(find.textContaining('已读完'), findsOneWidget);
    expect(find.textContaining('第23页'), findsNothing);
    expect(find.textContaining('第1页'), findsNothing);
    expect(find.textContaining('2本', findRichText: true), findsOneWidget);
    workspace.rows.addAll([for (var i = 3; i <= 61; i++) _record(id: i, title: '合成漫画$i')]);
    service.refresh();
    await tester.pumpAndSettle();
    expect(find.textContaining('60本', findRichText: true), findsNothing);
  });

  testWidgets('无痕历史空态可清空时长，不显示搜索，非空时仅有顶栏输入且禁止输入法学习', (tester) async {
    final workspace = _History([]);
    final service = await _open(tester, workspace, incognito: true);
    expect(find.text('无痕阅读不会新增历史'), findsOneWidget);
    expect(find.byTooltip('搜索历史'), findsNothing);
    await _tap(tester, find.byTooltip('历史操作'));
    expect(find.text('清空全部历史'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    workspace.rows.add(_record());
    service.refresh();
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('搜索历史'));
    final field = find.byType(TextField);
    expect(field, findsOneWidget);
    expect(find.descendant(of: find.byType(CampusModuleBar), matching: field), findsOneWidget);
    expect(tester.widget<TextField>(field).enableIMEPersonalizedLearning, isFalse);
    expect(find.byTooltip('历史操作'), findsNothing);
    await tester.enterText(field, '不存在');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的历史'), findsOneWidget);
    expect(find.byTooltip('历史操作'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(_title), findsOneWidget);
    expect(field, findsNothing);
  });

  testWidgets('行菜单按收藏显示加入书架，单章回退与移除整书明确区分', (tester) async {
    final workspace = _History([_record()]);
    final service = await _open(tester, workspace);
    await _tap(tester, find.byTooltip('历史记录操作'));
    final menu = find.byType(CampusOverlayGlass);
    final labels = find.descendant(of: menu, matching: find.byType(Text));
    expect(tester.widgetList<Text>(labels).map((t) => t.data), ['查看详情', '加入书架', '移除本章历史', '移除本书全部历史']);
    expect(find.descendant(of: menu, matching: find.byType(Divider)), findsOneWidget);
    await _tap(tester, find.text('加入书架'));
    expect(workspace.added, [{1}]);
    workspace.rows[0] = _record(favorite: true);
    service.refresh();
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('历史记录操作'));
    expect(find.text('加入书架'), findsNothing);
    await _tap(tester, find.text('移除本章历史'));
    await _tap(tester, find.text('移除'));
    expect(workspace.removals, [(chapter: 168, book: null)]);
    expect(find.text('已移除本章，显示上一次阅读记录'), findsOneWidget);
    expect(find.textContaining('第67話'), findsOneWidget);
    await _confirm(tester, '本书全部');
    await _tap(tester, find.text('移除'));
    expect(workspace.removals.last, (chapter: null, book: 1));
    expect(workspace.rows, isEmpty);
  });

  for (final change in ['普通刷新', '锁屏再解锁', '恢复备份']) {
    testWidgets('历史行菜单新建分类后加入书架，核对$change', (tester) async {
      final workspace = _History([_record()])..askCategory = true;
      final service = await _open(tester, workspace);
      await _tap(tester, find.byTooltip('历史记录操作'));
      await _tap(tester, find.text('加入书架'));
      await _tap(tester, find.text('新建'));
      await tester.enterText(find.byType(TextFormField), '合成新分类');
      await _tap(tester, find.text('创建'));
      expect(find.text('合成新分类'), findsOneWidget);
      expect(workspace.added, isEmpty);
      if (change == '锁屏再解锁') _relock(service);
      if (change == '恢复备份') service.refresh(restored: true);
      await tester.pumpAndSettle();
      await _tap(tester, find.widgetWithText(FilledButton, '加入书架'));
      if (change == '普通刷新') {
        expect(workspace.added, [{1}]);
        expect(workspace.assigned, {42});
      } else {
        expect(workspace.added, isEmpty);
      }
    });
  }

  testWidgets('批量选择、全选与反选使用当前书目，移除一次提交整批', (tester) async {
    final workspace = _History([_record(), _record(id: 2, title: '潮汐往复')]);
    await _open(tester, workspace);
    await _tap(tester, find.byTooltip('历史操作'));
    await _tap(tester, find.text('批量选择'));
    expect(find.text('选择漫画'), findsOneWidget);
    await _tap(tester, find.text(_title));
    await _tap(tester, find.byTooltip('反选'));
    expect(find.text('已选1本'), findsOneWidget);
    await _tap(tester, find.byTooltip('全选'));
    expect(find.text('已选2本'), findsOneWidget);
    await _tap(tester, find.text('移除历史'));
    await _tap(tester, find.text('移除'));
    expect(workspace.batches, [{1, 2}]);
    expect(workspace.rows, isEmpty);
  });

  testWidgets('长按封面进入多选，批量入架排除已收藏漫画，旧锁屏确认不能提交', (tester) async {
    final workspace = _History([_record(), _record(id: 2, title: '已入架书目', favorite: true)]);
    final service = await _open(tester, workspace);
    await tester.longPress(find.byKey(const ValueKey('manga-history-cover-1')));
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('全选'));
    final add = find.descendant(of: find.byType(CampusBatchBar), matching: find.text('加入书架'));
    await _tap(tester, add);
    _relock(service);
    final confirm = find.widgetWithText(FilledButton, '加入书架');
    await _tap(tester, confirm);
    expect(workspace.added, isEmpty);
    if (find.byType(CampusBatchBar).evaluate().isEmpty) {
      await tester.longPress(find.byKey(const ValueKey('manga-history-cover-1')));
      await tester.pumpAndSettle();
      await _tap(tester, find.byTooltip('全选'));
    }
    await _tap(tester, add);
    await _tap(tester, confirm);
    expect(workspace.added, [{1}]);
  });

  testWidgets('移除提交期间保留已选项与底栏，返回不打断提交，完成后退出', (tester) async {
    final workspace = _History([_record()]);
    await _open(tester, workspace);
    await _confirm(tester, '所选');
    final pending = workspace.removing = Completer<void>();
    await tester.tap(find.text('移除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(workspace.batches, [{1}]);
    final bar = find.byType(CampusBatchBar);
    expect(tester.widget<CampusBatchBar>(bar).actions.last.busy, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('已选1本'), findsOneWidget);
    expect(tester.widget<CampusBatchBar>(bar).count, 1);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('还没有阅读历史'), findsOneWidget);
    expect(bar.hitTestable(), findsNothing);
  });

  for (final scope in ['本章', '本书全部', '清空', '所选']) {
    for (final restore in [false, true]) {
      testWidgets('历史$scope 的旧确认在${restore ? "恢复备份" : "锁屏再解锁"}后失效', (tester) async {
        final workspace = _History([_record()]);
        final service = await _open(tester, workspace);
        await _confirm(tester, scope);
        if (restore) {
          service.refresh(restored: true);
        } else {
          _relock(service);
        }
        await tester.pumpAndSettle();
        await _tap(tester, find.text(scope == '清空' ? '清空' : '移除'));
        expect(workspace.removals, isEmpty);
        expect(workspace.batches, isEmpty);
        expect(workspace.clears, 0);
        expect(workspace.rows, hasLength(1));
      });
    }
  }

  testWidgets('清空已落库而桌面卡发布失败仍刷新，重试只同步最新快照', (tester) async {
    final workspace = _History([_record()])..failWidget = true;
    final service = await _open(tester, workspace);
    var refreshes = 0;
    service.addListener(() => refreshes++);
    await _confirm(tester, '清空');
    await _tap(tester, find.text('清空'));
    expect(refreshes, greaterThan(0));
    expect(find.text('还没有阅读历史'), findsOneWidget);
    expect(find.text('阅读历史已清空，桌面卡片未更新'), findsOneWidget);
    expect(workspace.clears, 1);
    workspace.rows.add(_record(id: 2, title: '新进度'));
    await _tap(tester, find.text('重试同步卡片'));
    expect(workspace.syncs, 1);
    expect(workspace.clears, 1);
    expect(workspace.rows.single.title, '新进度');
  });
}

void _relock(MangaService service) {
  final owner = Object();
  service.mangaPinEnabled = true;
  service.reportAccess(owner, unlocked: true);
  final before = service.lockRevision;
  service.reportAccess(owner, unlocked: false);
  service.reportAccess(owner, unlocked: true);
  expect(service.lockRevision, before + 1);
  expect(service.mangaUnlocked, isTrue);
}
