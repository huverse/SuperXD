import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_empty.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_library_settings.dart';
import 'package:superxd/toolbox/manga/manga_library_tiles.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'form_layout_support.dart' show loadCampusFonts;
import 'manga_ui_support.dart';
import 'text_fit_support.dart';
import 'toolbox_test_support.dart' show FakePublisher;

void main() {
  _detailChecks();
  _tileChecks();
  _shelfChecks();
  _importChecks();

  // L1.16 的主壳基准图在主壳测试中逐像素比较。此处只守护基准文件完整，
  // 本切片是否改动主题或基准图由集成时的 git diff 单独核对。
  test('主壳七种画面的深浅色基准都在', () {
    for (final scene in ['appearance', 'grades', 'login', 'mine', 'service', 'toolbox', 'toolbox_swiped']) {
      for (final mode in ['light', 'dark']) {
        final file = File('test/goldens/${scene}_$mode.png');
        expect(file.lengthSync(), greaterThan(0), reason: file.path);
      }
    }
  });
}

// 同一文件在同一测试隔离区执行，避免按窗口和配色重复加载完整字体包。
bool _loaded = false;

Future<void> _loadFonts(WidgetTester tester) async {
  if (_loaded) return;
  await loadCampusFonts(tester);
  _loaded = true;
}

const _description = '潮水退去，一支探险队在港湾发现一份旧地图。'
    '他们乘着帆船寻找传说中的小岛，沿途记录下星空和海岸的变化。'
    '夜色渐深，远处的灯光又引出一段新的旅程。';

class _Book extends Fake with MangaBatchWrites {
  _Book({
    this.instance = 'sample',
    this.local = false,
    this.missing = false,
    this.count = 48,
    this.group = false,
    this.longTitle = false,
    this.url = 'harbor',
  });

  final bool longTitle;
  final String url;

  final String? instance;
  final bool local;
  final bool missing;
  final bool group;
  int count;
  int refreshes = 0;
  final offline = <int>{1, 3};
  final removed = <int>[];
  final read = <int>{2};

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => Stream.value(const []);

  @override
  Future<Set<int>> offlineChapterIds(int mangaId) async => {...offline};

  @override
  Future<void> deleteOfflineChapter(int chapterId) async {
    removed.add(chapterId);
    offline.remove(chapterId);
  }

  @override
  Future<void> refreshRemoteManga(int mangaId, {bool automatic = false}) async {
    refreshes++;
    count = 4;
  }

  @override
  Future<MangaRecord?> manga(int mangaId) async => missing ? null : MangaRecord(
    id: mangaId,
    chapterFilterOverride: chapterFilterOverrides[mangaId],
    sourceName: local ? '本地' : '星图',
    remoteInstanceId: local ? null : instance,
    totalCount: count,
    unreadCount: count - read.where((id) => id <= count).length,
    resume: count == 0 ? null : const MangaResume(chapterId: 1, chapterName: '第1话', chapterNumber: 1),
    data: BackupManga(
      source: local ? MihonSourceId.local : const MihonSourceId(17),
      url: url,
      title: longTitle ? '星海航线与消失在海上的最后一盏明灯' : '星海航线',
      author: longTitle ? '星港画社' : '合成',
      artist: longTitle ? '深海工房' : '画社',
      description: _description,
      genre: const ['冒险', '奇幻', '旅行', '航海'],
      status: MangaStatus.ongoing.index,
      language: 'zh-hans',
    ),
  );

  @override
  Future<List<MangaChapterRecord>> chapters(int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    int offset = 0,
    int limit = 100,
  }) async => [
    for (var i = 1; i <= count; i++)
      if (filter.unread != MangaFilter.include || !read.contains(i))
        MangaChapterRecord(
          id: i,
          mangaId: mangaId,
          data: BackupChapter(
            url: 'chapter-$i',
            name: '第$i话',
            chapterNumber: i.toDouble(),
            read: read.contains(i),
            bookmark: i == 2,
            lastPageRead: i == 1 ? 11 : i == 3 ? 25 : 0,
            scanlator: i == 1 && !group ? null : '星光组',
          ),
        ),
  ].skip(offset).take(limit).toList();

  @override
  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark}) async {
    if (read == true) this.read.add(chapterId);
    if (read == false) this.read.remove(chapterId);
  }

  @override
  Future<void> setExcludedScanlators(int mangaId, Set<String> scanlators) async {
    expect(scanlators, isEmpty);
  }
}

Future<void> _openBook(WidgetTester tester, _Book book, {
  Size size = const Size(360, 800),
  double scale = 1,
  CampusPalette? palette,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final service = MangaService(workspace: book, publisher: FakePublisher());
  addTearDown(service.dispose);
  await tester.pumpWidget(MaterialApp(
    key: ObjectKey(service),
    theme: campusTheme(palette: palette ?? CampusPalette.values.first),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(scale),
        padding: const EdgeInsets.symmetric(vertical: 24),
        viewPadding: const EdgeInsets.symmetric(vertical: 24),
      ),
      child: child!,
    ),
    initialRoute: '/detail',
    home: const Scaffold(body: Text('书架入口')),
    routes: {'/detail': (_) => MangaDetailPage(runtime: MangaTestRuntime(service), service: service, mangaId: 1)},
  ));
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

Finder _chapter(int id) => find.ancestor(of: find.text('第$id话'), matching: find.byType(CampusCardRow));
Finder _ink(String text) => find.ancestor(of: find.text(text), matching: find.byType(InkWell)).first;
Finder get _resume => find.byType(CampusToastAnchor);
Finder get _filter => find.byTooltip('筛选与排序');
Finder get _bar => find.byType(CampusBatchBar);

void _targets(WidgetTester tester, List<Finder> finders) {
  final rects = <Rect>[];
  for (final finder in finders) {
    final rect = tester.getRect(finder);
    expect(rect.shortestSide, greaterThanOrEqualTo(48), reason: '$finder $rect');
    expect(rects.any(rect.overlaps), isFalse, reason: '$finder $rect 与 $rects 重叠');
    rects.add(rect);
  }
}

Future<void> _tapBook(WidgetTester tester, Finder target, {bool hold = false}) async {
  expect(target.hitTestable(), findsOneWidget);
  if (hold) {
    await tester.longPress(target);
  } else {
    await tester.tap(target);
  }
  await tester.pumpAndSettle();
}

void _chapterActions(WidgetTester tester, {required int count, bool local = false}) {
  final bar = tester.widget<CampusBatchBar>(_bar);
  expect(bar.count, count);
  expect(bar.actions.map((a) => a.label), [
    if (!local) '下载', '标已读', '标未读', '书签', if (!local) '删除离线',
  ]);
  expect(bar.actions.where((a) => a.destructive), local ? isEmpty : [bar.actions.last]);
  _targets(tester, [for (var i = 0; i < bar.actions.length; i++) find.byType(CampusBatchButton).at(i)]);
}

void _detailChecks() {
  for (final size in [const Size(360, 800), const Size(320, 740)]) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('详情 $size × $scale 首屏可读章节、藏书印、触区与侧滑前后的行高', (tester) async {
        await _loadFonts(tester);
        final book = _Book(group: size.width == 320 && scale > 1);
        await _openBook(tester, book, size: size, scale: scale);
        expect(find.byType(MangaChapterDownloads), findsOneWidget);
        expect(find.byType(MangaHeroBackdrop), findsNothing);
        expect(tester.getSize(find.byType(MangaCoverTile)), const Size(120, 180));
        expect(tester.widget<MangaBookSeal>(find.byType(MangaBookSeal)).title, '星海航线');
        expect(findDotted('中文', containing: true), findsOneWidget);
        expect(find.textContaining('第12页'), findsOneWidget);
        final button = tester.getRect(_resume);
        expect(button.bottom, lessThanOrEqualTo(size.height - 24));
        final row = tester.getRect(_chapter(1));
        if (book.group) {
          final team = find.descendant(of: _chapter(1), matching: find.text('星光组'));
          expect(tester.getTopLeft(team).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.textContaining('第12页')).dy));
          expect(tester.getSize(_chapter(2)).height, inInclusiveRange(64, 80));
        } else {
          expect(row.height, scale == 1 ? 64 : inInclusiveRange(64, 80));
        }
        expect(row.top, greaterThanOrEqualTo(24 + kToolbarHeight));
        expect(row.bottom, lessThanOrEqualTo(button.top), reason: '$row / $button');
        if (size.width == 360 && scale == 1) {
          expect(tester.getBottomLeft(_chapter(2)).dy, lessThanOrEqualTo(button.top));
          expect(tester.getBottomLeft(find.text('第3话')).dy, lessThanOrEqualTo(button.top));
          expect(tester.getCenter(_ink('合成')).dy, tester.getCenter(_ink('画社')).dy);
        }
        final tail = find.descendant(of: _chapter(1), matching: find.byType(MangaChapterDownloadButton));
        final tailRect = tester.getRect(tail);
        expect(tailRect.size, const Size.square(48));
        expect(row.right - tailRect.right, 8);
        _targets(tester, [
          find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '返回'), _filter, find.byTooltip('漫画操作'),
          _ink(_description),
          for (final text in ['合成', '画社', '已入架', '分类', '追踪', '分享', '冒险', '奇幻']) _ink(text),
          find.byTooltip('批量管理章节'), find.byTooltip('下载未读章节'),
          _ink('第1话'), tail,
          _resume,
        ]);
        final prominent = find.byWidgetPredicate((w) => w is FilledButton && w.style == campusProminent);
        expect(prominent, findsOneWidget);
        expect(find.descendant(of: find.byType(CustomScrollView), matching: find.byType(CampusOverlayGlass)), findsNothing);
        expect(scanTexts(tester).where((i) => i.kind != 'truncate' || i.text != _description), isEmpty);

        final x = tester.getTopLeft(find.text('第1话')).dx;
        expect(x - row.left, 24);
        expect(tester.getTopLeft(find.text('第2话')).dx, x);
        final title = tester.renderObject<RenderParagraph>(find.text('第1话')).text.style!;
        expect(title.fontSize, 16);
        expect(title.fontWeight, FontWeight.w600);
        void stable() {
          expect(tester.getTopLeft(find.text('第1话')).dx, x);
          expect(tester.getSize(_chapter(1)).height, row.height);
        }

        await tester.dragFrom(Offset(100, row.center.dy), const Offset(90, 0));
        await tester.pumpAndSettle();
        expect(book.read, contains(1));
        expect(tester.renderObject<RenderParagraph>(find.text('第1话')).text.style!.fontWeight, FontWeight.w400);
        stable();
        await _tapBook(tester, find.text('第1话'), hold: true);
        stable();
        final checked = find.descendant(of: _chapter(1), matching: find.byIcon(CampusIcons.check));
        expect(tester.getCenter(checked).dx, tailRect.center.dx);
        _chapterActions(tester, count: 1);
        if (size.width == 320 && scale == 1.3) {
          expect(find.descendant(of: _bar, matching: find.text('删除')), findsOneWidget);
        }
        await _tapBook(tester, find.byTooltip('关闭'));
        stable();
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final size in [const Size(320, 740), const Size(360, 800)]) {
    testWidgets('$size 大字号长书名与两位四字创作者仍为完整首章留出空间', (tester) async {
      await _loadFonts(tester);
      await _openBook(tester, _Book(longTitle: true, group: true), size: size, scale: 1.3);
      final author = _ink('星港画社');
      final artist = _ink('深海工房');
      if (size.width == 320) {
        expect(tester.getRect(artist).left - tester.getRect(author).right, closeTo(8, .01));
      }
      for (final target in [author, artist]) {
        expect(tester.widget<InkWell>(target).onTap, isNotNull);
        expect(target.hitTestable(), findsOneWidget);
      }
      _targets(tester, [author, artist, _ink('第1话'), _resume]);
      expect(tester.getBottomLeft(_chapter(1)).dy, lessThanOrEqualTo(tester.getTopLeft(_resume).dy));
      expect(find.descendant(of: _chapter(1), matching: find.textContaining('星光组')), findsOneWidget);
      expect(scanTexts(tester).where((i) => i.kind != 'truncate' ||
          i.text != _description && !i.text.startsWith('星海航线')), isEmpty);
    });
  }

  testWidgets('简介展开前后保留同宽同起点，标签由单行滑动切为换行', (tester) async {
    await _loadFonts(tester);
    await _openBook(tester, _Book(), size: const Size(320, 740), scale: 1.3);
    final description = find.text(_description);
    final initial = tester.getRect(description);
    expect(tester.widget<Text>(description).maxLines, 3);
    final action = tester.getRect(_ink(_description));
    expect(action.right - initial.right, closeTo(48, .01));
    expect(action.height, greaterThanOrEqualTo(48));
    final horizontal = find.ancestor(of: find.text('冒险'), matching: find.byWidgetPredicate(
      (w) => w is Scrollable && axisDirectionToAxis(w.axisDirection) == Axis.horizontal,
    ));
    expect(horizontal, findsOneWidget);
    expect(tester.getRect(_ink('奇幻')).left - tester.getRect(_ink('冒险')).right, closeTo(8, .01));
    await tester.tapAt(action.centerRight - const Offset(24, 0));
    await tester.pumpAndSettle();
    final expanded = tester.getRect(description);
    expect(expanded.topLeft, initial.topLeft);
    expect(expanded.width, initial.width);
    expect(expanded.height, greaterThan(initial.height));
    expect(horizontal, findsNothing);
    expect(tester.getCenter(_ink('航海')).dy, greaterThan(tester.getCenter(_ink('冒险')).dy));
    await _tapBook(tester, description);
    expect(tester.getRect(description), initial);
    expect(horizontal, findsOneWidget);
  });

  testWidgets('章节首屏、中部和末尾从固定顶栏一步打开筛选，弹层内容无嵌套玻璃', (tester) async {
    await _loadFonts(tester);
    await _openBook(tester, _Book());
    final position = Scrollable.of(tester.element(_chapter(1)), axis: Axis.vertical).position;
    final rect = tester.getRect(_filter);
    for (final fraction in [0.0, .5, 1.0]) {
      position.jumpTo(position.maxScrollExtent * fraction);
      await tester.pumpAndSettle();
      expect(tester.getRect(_filter), rect);
      await _tapBook(tester, _filter);
      final panel = find.byType(MangaFilterPanel);
      expect(panel, findsOneWidget);
      // CampusSheetPanel 既有的弹层外壳仍然保留，正文不再套第二层。
      expect(find.descendant(of: panel, matching: find.byType(CampusOverlayGlass)), findsOneWidget);
      expect(find.descendant(of: find.byType(MangaFilterRow), matching: find.byType(CampusOverlayGlass)), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('混选只删除交集，离线但未选的章和未离线的书签章都保留', (tester) async {
    await _loadFonts(tester);
    final book = _Book();
    await _openBook(tester, book);
    await _tapBook(tester, find.text('第1话'), hold: true);
    _chapterActions(tester, count: 1);
    expect(tester.widget<CampusBatchBar>(_bar).actions.first.onTap, isNull);
    await _tapBook(tester, find.text('第2话'));
    _chapterActions(tester, count: 2);
    expect(tester.widget<CampusBatchBar>(_bar).actions.first.onTap, isNotNull);
    await _tapBook(tester, find.byType(CampusBatchButton).last);
    expect(find.textContaining('删除所选中 1 章的离线副本，其余 1 章不受影响'), findsOneWidget);
    expect(find.textContaining('外部目录'), findsOneWidget);
    expect(find.textContaining('保留阅读记录'), findsOneWidget);
    expect(book.removed, isEmpty);
    await _tapBook(tester, find.descendant(of: find.byType(CampusGlassDialog), matching: find.text('删除')));
    expect(book.removed, [1]);
    expect(book.offline, {3});
    _chapterActions(tester, count: 1);
    final actions = tester.widget<CampusBatchBar>(_bar).actions;
    expect(actions.last.onTap, isNull);
    expect(actions[3].action, '取消书签');
  });

  for (final type in ['本地', '断源', '未绑定']) {
    testWidgets('$type 的章节多选格数与离线权限', (tester) async {
      await _loadFonts(tester);
      final local = type == '本地';
      await _openBook(tester, _Book(local: local, instance: type == '断源' ? '' : null));
      await _tapBook(tester, find.text('第1话'), hold: true);
      _chapterActions(tester, count: 1, local: local);
      if (!local) {
        final actions = tester.widget<CampusBatchBar>(_bar).actions;
        expect(actions.first.onTap, isNull);
        expect(actions.last.onTap, type == '断源' ? isNotNull : isNull);
      }
    });
  }

  testWidgets('详情空态可清筛选、刷新远端和返回书架，断源时不开放刷新', (tester) async {
    await _loadFonts(tester);
    Future<void> emptyAction(String label) async {
      final action = find.descendant(of: find.byType(CampusActivityEmpty), matching: find.text(label));
      await Scrollable.ensureVisible(tester.element(action), alignment: .5);
      await tester.pumpAndSettle();
      await _tapBook(tester, action);
    }

    final filtered = _Book(count: 1)..read.add(1);
    filtered.chapterFilterOverrides[1] = MangaChapterFilterCodec.encode(
      const MangaChapterFilter(unread: MangaFilter.include, sort: MangaChapterSort.number),
    );
    await _openBook(tester, filtered);
    expect(_chapter(1), findsNothing);
    await emptyAction('清除筛选');
    expect(_chapter(1), findsOneWidget);
    final remote = _Book(count: 0);
    await _openBook(tester, remote);
    await emptyAction('刷新章节');
    expect(remote.refreshes, 1);
    expect(_chapter(1), findsOneWidget);
    final unbound = _Book(instance: '', count: 0);
    await _openBook(tester, unbound);
    expect(find.text('刷新章节'), findsNothing);
    expect(unbound.refreshes, 0);
    await _openBook(tester, _Book(missing: true));
    await emptyAction('返回书架');
    expect(find.text('书架入口'), findsOneWidget);
  });

  for (final (label, url, showBrowser) in [
    ('备份中文相对书键', '/series/星海', false),
    ('未编码中文绝对地址', 'https://example.org/漫画/1', false),
    ('百分号编码公网地址', 'https://example.org/%E6%BC%AB%E7%94%BB/1', true),
  ]) {
    testWidgets('详情更多菜单对$label不抛异常，合法公网地址才显示网页打开', (tester) async {
      await _loadFonts(tester);
      await _openBook(tester, _Book(url: url));
      await tester.tap(find.byTooltip('漫画操作'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('网页打开'), showBrowser ? findsOneWidget : findsNothing);
      expect(find.text('迁移到其他图源'), findsOneWidget);
      expect(find.text('编辑笔记'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    });
  }

  testWidgets('839dp 保留单栏，头部与章节共用同一滚动位置', (tester) async {
    await _loadFonts(tester);
    await _openBook(tester, _Book(), size: const Size(839, 800));
    final cover = find.byType(MangaCoverTile);
    expect(tester.getSize(cover), const Size(120, 180));
    final header = Scrollable.of(tester.element(cover), axis: Axis.vertical);
    expect(Scrollable.of(tester.element(_chapter(1)), axis: Axis.vertical), same(header));
    expect(tester.getSize(find.byWidget(header.widget)).width, 720);
  });

  for (final width in [840.0, 1280.0]) {
    testWidgets('宽 $width 的双栏独立滚动，续读与多选在右栏，下载作用域唯一', (tester) async {
      await _loadFonts(tester);
      await _openBook(tester, _Book(), size: Size(width, 600));
      expect(find.byType(MangaChapterDownloads), findsOneWidget);
      final cover = find.byType(MangaCoverTile);
      expect(tester.getSize(cover), const Size(180, 270));
      final left = Scrollable.of(tester.element(cover), axis: Axis.vertical);
      final right = Scrollable.of(tester.element(_chapter(1)), axis: Axis.vertical);
      expect(left, isNot(same(right)));
      final a = tester.getRect(find.byWidget(left.widget));
      final b = tester.getRect(find.byWidget(right.widget));
      expect(a.width, 344);
      expect(b.left - a.right, 24);
      expect(b.width, lessThanOrEqualTo(640));
      void checkBottom() {
        final bottom = tester.getRect(_resume);
        expect(bottom.center.dx, closeTo(b.center.dx, .01));
        expect(bottom.width, lessThanOrEqualTo(420));
        expect(bottom.bottom, lessThanOrEqualTo(b.bottom));
      }

      checkBottom();
      final y = tester.getTopLeft(cover).dy;
      await tester.drag(cover, const Offset(0, -110));
      await tester.pumpAndSettle();
      expect(left.position.pixels, greaterThan(0));
      expect(right.position.pixels, 0);
      left.position.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.drag(find.text('第3话'), const Offset(0, -180));
      await tester.pumpAndSettle();
      expect(right.position.pixels, greaterThan(0));
      expect(tester.getTopLeft(cover).dy, y);
      right.position.jumpTo(0);
      await tester.pumpAndSettle();
      await _tapBook(tester, find.text('第1话'), hold: true);
      _chapterActions(tester, count: 1);
      checkBottom();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('八套配色逐一核对章名、未读点、书签、标签、作者搜索和滑动底色', _contrastChecks);
}

Future<void> _contrastChecks(WidgetTester tester) async {
  await _loadFonts(tester);
  const palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
  expect(palettes, hasLength(8));
  Color ink(Finder finder) => tester.renderObject<RenderParagraph>(finder).text.style!.color!;
  for (final palette in palettes) {
    await _openBook(tester, _Book(), palette: palette);
    final name = '${palette.id} ${palette.brightness.name}';
    void check(Color foreground, Color fill, [double threshold = 4.5]) {
      final a = Color.alphaBlend(foreground, fill).computeLuminance();
      final b = fill.computeLuminance();
      expect((math.max(a, b) + .05) / (math.min(a, b) + .05), greaterThanOrEqualTo(threshold),
          reason: '$name $foreground / $fill');
    }

    final author = find.descendant(of: _ink('合成'), matching: find.byIcon(CampusIcons.search));
    final search = tester.widget<Icon>(author).color!;
    expect(search, palette.onSurfaceVariant);
    for (final extreme in [Colors.white, Colors.black]) {
      final veil = palette.backgroundTop.withValues(alpha: mangaHeroVeil(extreme, palette));
      check(search, Color(Color.alphaBlend(veil, extreme).toARGB32()), 4.8);
    }
    final genre = find.text('冒险');
    final tag = find.ancestor(of: genre, matching: find.byType(Ink));
    final fill = (tester.widget<Ink>(tag).decoration! as ShapeDecoration).color!;
    expect(tester.getSize(tag).height, 32);
    expect(tester.getSize(_ink('冒险')).height, 48);
    check(ink(genre), fill);
    final card = find.ancestor(of: _chapter(1), matching: find.byType(DecoratedSliver));
    final surface = (tester.widget<DecoratedSliver>(card).decoration as ShapeDecoration).color!;
    final symbol = find.descendant(of: _chapter(2), matching: find.byIcon(CampusIcons.bookmark));
    final bookmark = tester.widget<Icon>(symbol);
    expect(bookmark.size, 14);
    expect(bookmark.color, palette.accentText);
    expect(tester.getTopLeft(symbol).dx - tester.getTopRight(find.text('第2话')).dx, closeTo(4, .01));
    final dot = find.descendant(of: _chapter(1), matching: find.byWidgetPredicate((w) =>
        w is Container && w.constraints == BoxConstraints.tight(const Size.square(8)) &&
        w.decoration is BoxDecoration && (w.decoration as BoxDecoration).shape == BoxShape.circle));
    final mark = (tester.widget<Container>(dot).decoration as BoxDecoration).color!;
    expect(mark, palette.accentText);
    expect(tester.getCenter(dot).dx - tester.getTopLeft(_chapter(1)).dx, closeTo(12, .01));
    final drag = await tester.startGesture(tester.getCenter(find.text('第1话')));
    final revealed = find.text('已读');
    final backdrop = find.ancestor(of: revealed, matching: find.byType(ColoredBox)).first;
    await drag.moveBy(const Offset(40, 0));
    await tester.pump();
    final pre = tester.widget<ColoredBox>(backdrop).color;
    expect(pre, palette.selectedFill);
    final preInk = ink(revealed);
    await drag.moveBy(const Offset(28, 0));
    await tester.pump();
    final ready = tester.widget<ColoredBox>(backdrop).color;
    expect(ready, palette.accent);
    expect(ink(revealed), Colors.white);
    check(ink(revealed), ready);
    // 规格配色表保留两位小数，燕麦浅色的原始比值为 4.60539…，L1 的 4.5 直接核对原值。
    final ratio = (Colors.white.computeLuminance() + .05) / (ready.computeLuminance() + .05);
    expect((ratio * 100).round(), greaterThanOrEqualTo(461));
    final tick = find.descendant(of: backdrop, matching: find.byIcon(CampusIcons.check));
    expect(tester.widget<Icon>(tick).color, Colors.white);
    check(tester.widget<Icon>(tick).color!, ready, 3);
    await drag.moveBy(const Offset(-68, 0));
    await drag.up();
    await tester.pumpAndSettle();

    for (final selected in [false, true]) {
      if (selected) {
        await _tapBook(tester, find.text('第1话'), hold: true);
        await _tapBook(tester, find.text('第2话'));
      }
      final background = tester.widget<Container>(
        find.ancestor(of: find.text('第1话'), matching: find.byType(Container)).first,
      ).color;
      expect(background, selected ? palette.selectedFill : null);
      for (final base in [palette.backgroundTop, palette.backgroundBottom, palette.fogPearl, palette.fogChampagne, palette.fogSage]) {
        final normal = Color.alphaBlend(surface, base);
        final row = background == null ? normal : Color.alphaBlend(background, normal);
        check(mark, row, 3);
        check(bookmark.color!, row, 3);
        check(ink(find.text('第1话')), row);
        check(ink(find.text('第2话')), row);
        check(ink(find.textContaining('第12页')), row);
        check(preInk, Color.alphaBlend(pre, normal));
      }
    }
  }
}

void _tileChecks() {
  const book = MangaLibraryEntry(
    id: 8, title: '雾港拾遗', totalCount: 1200, unreadCount: 11, offlineCount: 2, language: 'zh-hant',
    recentChapterName: '第66话', lastPageRead: 1,
  );
  Future<void> show(WidgetTester tester, MangaViewMode mode, double scale, {
    required MangaModuleSettings settings,
    List<MangaLibraryEntry> books = const [book],
    List<String>? actions,
  }) async {
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(body: Builder(
        builder: (context) => CustomScrollView(slivers: [
          mangaLibraryTiles(
            context, mode: mode, items: books, settings: settings, selected: null,
            onTap: (_) => actions?.add('详情'),
            onLongPress: (_) => actions?.add('多选'),
            onResume: (_) => actions?.add('续读'),
          ),
        ]),
      )),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: mode.name);
    expect(find.byType(CampusGlassSurface), findsNothing);
    expect(find.byType(GlassPanel), findsNothing);
    expect(find.byWidgetPredicate((w) => w is Scrollable && axisDirectionToAxis(w.axisDirection) == Axis.horizontal),
        findsNothing, reason: mode.name);
    expect(scanTexts(tester).where((issue) => issue.kind != 'truncate' || issue.text != book.title),
        isEmpty, reason: mode.name);
  }

  testWidgets('列表未读胶囊覆盖在读和未读书，状态图标、页码与开关互不干扰', (tester) async {
    await _loadFonts(tester);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const books = [
      book,
      MangaLibraryEntry(id: 9, title: '月夜漫游', totalCount: 1270, unreadCount: 1270),
      MangaLibraryEntry(id: 10, title: '深海回声', totalCount: 1),
    ];
    Future<void> list(bool enabled) => show(
      tester, MangaViewMode.list, 1.3, books: books,
      settings: MangaModuleSettings(showUnreadBadge: enabled, showContinueButton: true),
    );
    for (final width in [320.0, 360.0]) {
      tester.view.physicalSize = Size(width, 740);
      await list(true);
      final palette = CampusPalette.of(tester.element(find.text('11')));
      expect(find.text('0'), findsNothing);
      for (final label in ['11', '999+']) {
        final count = find.text(label);
        final fill = find.ancestor(of: count, matching: find.byType(DecoratedBox)).first;
        expect((tester.widget<DecoratedBox>(fill).decoration as BoxDecoration).color, palette.accent);
        expect(tester.widget<Text>(count).style!.color, Colors.white);
        expect(tester.getRect(fill).left, greaterThan(tester.getRect(find.byType(MangaCoverTile).first).right));
      }
      final unread = tester.getRect(find.ancestor(of: find.text('11'), matching: find.byType(DecoratedBox)).first);
      final downloaded = find.byIcon(CampusIcons.download);
      final local = find.byIcon(CampusIcons.folder).first;
      for (final icon in [downloaded, local]) {
        expect(tester.widget<Icon>(icon).size, 14);
        expect(tester.widget<Icon>(icon).color, palette.onSurfaceVariant);
        expect(tester.getCenter(icon).dy, closeTo(unread.center.dy, .5));
      }
      expect(tester.getRect(downloaded).left - unread.right, closeTo(6, .01));
      expect(tester.getRect(local).left - tester.getRect(downloaded).right, closeTo(6, .01));
      expect(tester.getCenter(find.textContaining('第66话')).dy, greaterThanOrEqualTo(unread.center.dy - 5));
      expect(tester.getCenter(find.text('第 2 页')).dy, greaterThan(unread.center.dy));
      await list(false);
      expect(find.text('11'), findsNothing);
      expect(find.text('999+'), findsNothing);
      expect(downloaded, findsOneWidget);
      expect(find.text('第 2 页'), findsOneWidget);
    }
  });

  testWidgets('自动列数在 360 默认三列紧凑，宽松网格在大字号保持两列', (tester) async {
    await _loadFonts(tester);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (width, scale, mode, expected) in [
      (360.0, 1.0, MangaViewMode.compactGrid, 101.33),
      (360.0, 1.0, MangaViewMode.comfortableGrid, 152.0),
      (360.0, 1.3, MangaViewMode.comfortableGrid, 152.0),
      (320.0, 1.3, MangaViewMode.comfortableGrid, 132.0),
    ]) {
      tester.view.physicalSize = Size(width, 800);
      await show(tester, mode, scale, settings: const MangaModuleSettings());
      final size = tester.getSize(find.byType(MangaCoverTile));
      expect(size.width, closeTo(expected, .1), reason: '$width × $scale ${mode.name}');
      expect(size.height, closeTo(size.width * 1.5, .1));
    }
  });

  testWidgets('六列宽松网格的章数窄于原文字宽时仍完整显示且不抢横滑', (tester) async {
    await _loadFonts(tester);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    await show(tester, MangaViewMode.comfortableGrid, 1.3,
      books: const [MangaLibraryEntry(id: 12, title: '雾岛', totalCount: 1200)],
      settings: const MangaModuleSettings(portraitColumns: 6, showLocalBadge: false),
    );
    final cell = tester.getRect(find.byKey(const ValueKey(12)));
    final count = find.text('1200章');
    expect(tester.getTopLeft(count).dx, greaterThanOrEqualTo(cell.left - .01));
    expect(tester.getBottomRight(count).dx, lessThanOrEqualTo(cell.right + .01));
  });

  for (final (width, scale) in [(360.0, 1.0), (320.0, 1.3), (360.0, 1.3)]) {
    testWidgets('四种书架布局 $width × $scale，藏书印、整枚角标与续读触区', (tester) async {
      await _loadFonts(tester);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, width == 320 ? 740 : 800);
      addTearDown(tester.view.reset);
      Decoration? background;
      for (final mode in MangaViewMode.values) {
        final actions = <String>[];
        final compact = mode == MangaViewMode.compactGrid;
        await show(tester, mode, scale,
          settings: MangaModuleSettings(
            portraitColumns: compact ? 3 : 2, showLanguageBadge: true, showContinueButton: scale > 1,
          ),
          actions: actions,
        );
        final cover = find.byType(MangaCoverTile);
        final frame = tester.getRect(cover);
        final gradient = find.descendant(of: cover, matching: find.byWidgetPredicate((w) =>
            w is DecoratedBox && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).gradient != null));
        final decoration = tester.widget<DecoratedBox>(gradient).decoration;
        background ??= decoration;
        expect(decoration, background);
        if (mode == MangaViewMode.coverOnly) {
          expect(find.byType(MangaBookSeal), findsNothing);
          expect(find.descendant(of: cover, matching: find.text(book.title)), findsOneWidget);
        } else {
          expect(tester.widget<MangaBookSeal>(find.byType(MangaBookSeal)).title, book.title);
        }
        if (mode == MangaViewMode.list) {
          expect(frame.size, const Size(48, 72));
        } else {
          if (compact && scale == 1) {
            expect(frame.width, closeTo(101, .5));
            expect(find.descendant(of: cover, matching: find.text(book.title)), findsOneWidget);
          }
          final badges = [find.text('11'), find.byIcon(CampusIcons.download), find.byIcon(CampusIcons.folder), find.text('繁')];
          var next = frame.left + 6;
          var omitted = false;
          for (final badge in badges) {
            if (badge.evaluate().isEmpty) {
              omitted = true;
              continue;
            }
            expect(omitted, isFalse);
            final pill = tester.getRect(find.ancestor(of: badge, matching: find.byType(Container)).first);
            expect(pill.left, closeTo(next, .01));
            expect(pill.top, closeTo(frame.top + 6, .01));
            expect(pill.height, 21);
            expect(pill.right, lessThanOrEqualTo(frame.right - 6 + .01));
            expect(pill.intersect(tester.getRect(badge)), tester.getRect(badge));
            next = pill.right + 3;
          }
          expect(badges.first, findsOneWidget);
          expect(omitted, compact);
        }
        if (scale > 1) {
          final button = tester.getRect(find.byKey(const ValueKey('manga-continue-8')));
          final detail = Rect.fromLTWH(frame.left, frame.top, 48, 48);
          expect(button.size, const Size.square(48));
          expect(button.overlaps(detail), isFalse);
          await tester.tapAt(detail.center);
          await tester.tapAt(button.center);
          expect(actions, ['详情', '续读']);
        }
      }
    });
  }
}

class _ShelfPolicy implements NetworkPolicy {
  bool allowUpdates = true;

  @override
  bool allows(NetworkService service) => service != NetworkService.mangaExtensions &&
      (service != NetworkService.mangaAuto || allowUpdates);
}

class _ShelfWorkspace extends Fake implements MangaWorkspacePort {
  final network = _ShelfPolicy();
  final calls = <String>[];
  var saved = const MangaLibraryPreferences(view: MangaViewMode.list);
  bool empty = false;
  bool hasUncollected = false;

  // 未声明的端口即使被页面捕获后吞掉异常，也必须出现在本次调用记录中。
  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add(invocation.memberName.toString());
    return super.noSuchMethod(invocation);
  }

  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings();

  @override
  Future<MangaReaderPreferences> readerPreferences() async => const MangaReaderPreferences();

  @override
  Future<bool> hasMangaPin() async => false;

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => const Stream.empty();

  @override
  Future<MangaLibraryPreferences> preferences() async => saved;

  @override
  Future<void> savePreferences(MangaLibraryPreferences preferences) async => saved = preferences;

  @override
  Future<List<MangaCategory>> categories() async => const [
    MangaCategory(id: 0, name: '默认', order: 0),
    MangaCategory(id: 7, name: '短篇', order: 1),
  ];

  @override
  Future<MangaModuleOverview> overview() async => empty
      ? const MangaModuleOverview()
      : const MangaModuleOverview(totalCount: 1, categoryCounts: {0: 1});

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
  }) async {
    if (empty || offset != 0 || query.isNotEmpty || downloadedOnly || categoryId == 7 ||
        preferences.completed == MangaFilter.include || !favorite && !hasUncollected) {
      return const [];
    }
    return [
      MangaLibraryEntry(id: favorite ? 1 : 2, source: const MihonSourceId(9), title: favorite ? '星河列车' : '海上列车'),
    ];
  }

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => const [];

  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() async => const [];

  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() async => const [];

  @override
  Future<MangaUpdatePreferences> updatePreferences() async => const MangaUpdatePreferences();

  @override
  Future<List<MangaSourceGroup>> librarySources() async {
    calls.add('检查收藏来源');
    return const [MangaSourceGroup(sourceId: MihonSourceId(9), name: '合成图源', count: 1)];
  }

  @override
  Future<MangaLibraryUpdateResult> updateLibrary({
    void Function(MangaLibraryUpdateProgress)? onProgress,
    Future<void>? cancel,
  }) async {
    calls.add(cancel != null && onProgress != null ? '联网更新' : '缺少取消或进度回调');
    return const MangaLibraryUpdateResult(updated: 1);
  }

  @override
  Future<MangaImportResult> scanLocal() async {
    calls.add('本地扫描');
    return const MangaImportResult(mangaCount: 1, chapterCount: 3);
  }
}

void _shelfChecks() {
  Future<void> open(WidgetTester tester, _ShelfWorkspace workspace, {double width = 360}) async {
    await _loadFonts(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, width == 320 ? 740 : 800);
    addTearDown(tester.view.reset);
    final service = MangaService(workspace: workspace, publisher: FakePublisher());
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
        child: child!,
      ),
      home: MangaPage(runtime: MangaTestRuntime(service, network: workspace.network)),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target.hitTestable());
    await tester.pumpAndSettle();
  }

  Future<void> uncollected(WidgetTester tester) async {
    await tap(tester, find.byTooltip('筛选与排序'));
    await tap(tester, find.text('未收藏'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Future<void> emptyAction(WidgetTester tester, String title, String action) async {
    final empty = find.byWidgetPredicate((w) => w is CampusActivityEmpty && w.title == title);
    await tap(tester, find.descendant(of: empty, matching: find.text(action)));
  }

  for (final favorite in [true, false]) {
    testWidgets('M3 书架 320 × 1.3 五格固定，末格${favorite ? '移出警示' : '入架中性'}', (tester) async {
      await open(tester, _ShelfWorkspace()..hasUncollected = true, width: 320);
      if (!favorite) await uncollected(tester);
      await tap(tester, find.byTooltip('书架操作'));
      await tap(tester, find.text('批量选择'));
      for (final selected in [false, true]) {
        if (selected) await tap(tester, find.text(favorite ? '星河列车' : '海上列车'));
        final bar = tester.widget<CampusBatchBar>(find.byType(CampusBatchBar));
        expect(bar.actions.map((a) => a.label), ['下载未读', '标已读', '标未读', '分类', favorite ? '移出书架' : '加入书架']);
        expect(bar.actions.map((a) => a.destructive), [false, false, false, false, favorite]);
        expect(bar.count, selected ? 1 : 0);
        final cells = find.byType(CampusBatchButton);
        expect(cells, findsNWidgets(5));
        var right = 0.0;
        for (var i = 0; i < bar.actions.length; i++) {
          expect(bar.actions[i].onTap != null, selected);
          final rect = tester.getRect(cells.at(i));
          expect(rect.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension));
          expect(rect.left, greaterThanOrEqualTo(right - .01));
          right = rect.right;
        }
        expect(find.text('下载'), findsOneWidget);
        if (favorite) expect(find.text('移出'), findsOneWidget);
      }
    });
  }

  testWidgets('M3 菜单检查更新与下拉同路，重扫只调用本地扫描，禁网时隐藏检查更新', (tester) async {
    final workspace = _ShelfWorkspace();
    await open(tester, workspace);
    final menu = find.byTooltip('书架操作');
    await tap(tester, menu);
    await tap(tester, find.text('检查更新'));
    expect(workspace.calls, ['检查收藏来源', '联网更新']);
    workspace.calls.clear();
    await tester.drag(find.text('星河列车'), const Offset(0, 330));
    await tester.pumpAndSettle();
    expect(workspace.calls, ['检查收藏来源', '联网更新']);
    workspace.calls.clear();
    await tap(tester, menu);
    await tap(tester, find.text('重扫本地漫画'));
    expect(workspace.calls, ['本地扫描']);
    workspace.network.allowUpdates = false;
    await tap(tester, menu);
    expect(find.text('检查更新'), findsNothing);
    await tap(tester, find.text('重扫本地漫画'));
    expect(workspace.calls, ['本地扫描', '本地扫描']);
  });

  testWidgets('M3 空书架两个入口分别打开导入方式和浏览图源', (tester) async {
    await open(tester, _ShelfWorkspace()..empty = true);
    await emptyAction(tester, '书架还是空的', '导入本地漫画');
    expect(find.text('归档文件'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await emptyAction(tester, '书架还是空的', '接入图源');
    expect(find.text('本地图源').hitTestable(), findsOneWidget);
  });

  testWidgets('M3 空分类和未收藏空态都能返回全部收藏', (tester) async {
    await open(tester, _ShelfWorkspace());
    await tap(tester, find.text('短篇'));
    await emptyAction(tester, '此分类还没有漫画', '查看全部');
    expect(find.text('星河列车').hitTestable(), findsOneWidget);
    await uncollected(tester);
    await emptyAction(tester, '没有未收藏的漫画', '返回书架');
    expect(find.text('星河列车').hitTestable(), findsOneWidget);
  });

  testWidgets('M3 筛选空态清除条件后恢复书目', (tester) async {
    final workspace = _ShelfWorkspace();
    workspace.saved = workspace.saved.copyWith(completed: MangaFilter.include);
    await open(tester, workspace);
    await emptyAction(tester, '没有符合条件的漫画', '清除筛选');
    expect(workspace.saved.completed, MangaFilter.any);
    expect(find.text('星河列车').hitTestable(), findsOneWidget);
  });

  testWidgets('M3 搜索空态以普通关键词打开搜源', (tester) async {
    await open(tester, _ShelfWorkspace());
    await tap(tester, find.byTooltip('搜索'));
    await tester.enterText(find.byType(TextField), '晴空');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await emptyAction(tester, '书架里没有找到', '在图源中搜索');
    expect(tester.widget<MangaGlobalSearchPage>(find.byType(MangaGlobalSearchPage)).initialQuery, '晴空');
  });

  testWidgets('M3 离线空态隐藏检查更新，正文按钮可直接关闭仅限已下载', (tester) async {
    final workspace = _ShelfWorkspace();
    workspace.saved = workspace.saved.copyWith(downloadedOnly: true);
    await open(tester, workspace);
    await tap(tester, find.byTooltip('书架操作'));
    expect(find.text('检查更新'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await emptyAction(tester, '还没有离线漫画', '关闭仅限已下载');
    expect(workspace.saved.downloadedOnly, isFalse);
    expect(find.text('星河列车').hitTestable(), findsOneWidget);
  });
}

class _ImportWorkspace extends Fake implements MangaWorkspacePort, MangaFilePickerPort {
  final names = [for (var i = 1; i <= 5; i++) '星河_00$i.cbz'];
  final folder = Directory('合成书箱');
  final checked = <String>[];
  final autoChecks = <String>[];
  final imported = <String>[];

  @override
  Future<List<MangaPickedFile>> pickFiles({bool multiple = false}) async {
    expect(multiple, isTrue);
    return [for (final name in names) MangaPickedFile(file: File(name), name: name)];
  }

  @override
  Future<MangaPickedDirectory?> pickDirectory() async =>
      MangaPickedDirectory(directory: folder, name: folder.path, fileCount: 5);

  // 模拟推断出的目录不在收藏候选中，但真实目录已经存在。
  @override
  Future<List<String>> localMangaTitles() async => const ['远帆'];

  @override
  Future<Set<String>> existingLocalBookKeys(Iterable<String> titles, {Directory? autoDirectory}) async {
    if (autoDirectory != null) {
      expect(titles, isEmpty);
      autoChecks.add(autoDirectory.path);
      return {'星河'};
    }
    checked.addAll(titles);
    return titles.toSet().intersection({'星河', '远帆'});
  }

  @override
  Future<MangaImportResult> importArchives(List<({File file, String fileName})> archives, {required String title}) async {
    expect(archives.map((item) => item.fileName), names);
    imported.add(title);
    return MangaImportResult(mangaCount: 1, chapterCount: archives.length);
  }
}

void _importChecks() {
  Future<_ImportWorkspace> open(WidgetTester tester, double width) async {
    await _loadFonts(tester);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 740);
    addTearDown(tester.view.reset);
    final workspace = _ImportWorkspace();
    final service = MangaService(workspace: workspace, publisher: FakePublisher(), filePicker: workspace);
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(1.3)),
        child: child!,
      ),
      home: Scaffold(body: Builder(
        builder: (context) => TextButton(
          onPressed: () => importLocalManga(context, service),
          child: const Text('选择方式'),
        ),
      )),
    ));
    await tester.tap(find.text('选择方式'));
    await tester.pumpAndSettle();
    Rect? previous;
    for (final label in ['归档文件', '文件夹', '图片']) {
      final row = find.ancestor(of: find.text(label), matching: find.byType(InkWell));
      final rect = await tester.checkMangaTarget(row);
      expect(rect.height, greaterThanOrEqualTo(64));
      if (previous != null) expect(rect.top, greaterThanOrEqualTo(previous.bottom));
      previous = rect;
    }
    expect(scanTexts(tester), isEmpty);
    return workspace;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
  }

  testWidgets('归档合并在提交前显示前三个文件与剩余数，推断、手输和选书均核对真实目录', (tester) async {
    final workspace = await open(tester, 320);
    await tester.tap(find.text('归档文件'));
    await settle(tester);
    expect(find.text('5 个归档将合为一本'), findsOneWidget);
    for (final (i, name) in workspace.names.indexed) {
      expect(find.text(name), i < 3 ? findsOneWidget : findsNothing);
    }
    expect(find.text('另有 2 个'), findsOneWidget);
    expect(workspace.checked, contains('星河'));
    final warning = find.text('将追加到已有的这本书');
    final append = mangaActionButton('追加导入');
    expect(warning, findsOneWidget);
    expect(append, findsOneWidget);
    expect(scanTexts(tester), isEmpty);
    final field = find.byType(TextField);
    await tester.enterText(field, '新书');
    await settle(tester);
    expect(workspace.checked, contains('新书'));
    expect(warning, findsNothing);
    expect(mangaActionButton('导入'), findsOneWidget);
    await tester.tap(find.byTooltip('选择本地漫画'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('远帆'));
    await settle(tester);
    expect(workspace.checked, contains('远帆'));
    expect(warning, findsOneWidget);
    expect(workspace.imported, isEmpty);
    await tester.checkMangaTarget(append);
    await tester.tap(append);
    await tester.pumpAndSettle();
    expect(workspace.imported, ['远帆']);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('文件夹自动分书按实际子目录预检，切为单本后撤下旧提示', (tester) async {
    final workspace = await open(tester, 360);
    await tester.tap(find.text('文件夹'));
    await settle(tester);
    expect(workspace.autoChecks, contains(workspace.folder.path));
    expect(find.text('将追加到已有的这本书'), findsOneWidget);
    expect(mangaActionButton('追加导入'), findsOneWidget);
    await tester.tap(find.text('自动识别多本漫画'));
    await settle(tester);
    expect(workspace.checked, contains(workspace.folder.path));
    expect(find.text('将追加到已有的这本书'), findsNothing);
    expect(mangaActionButton('导入'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });
}
