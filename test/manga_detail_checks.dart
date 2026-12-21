import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'manga_ui_support.dart' show MangaBatchWrites;

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _Workspace extends Fake with MangaBatchWrites implements MangaChallengeBridgePort {
  final verification = <String>[];

  @override
  Future<void> refreshRemoteManga(int mangaId, {bool automatic = false}) async {
    verification.add('刷新');
    if (verification.length == 1) {
      throw MangaRemoteException(
        '验证',
        code: MangaErrorCode.challengeRequired,
        challenge: MangaChallengeRequest(
          sourceId: 'test',
          sourceName: '合成书库',
          targetUrl: Uri.parse('https://test.example.org'),
          reason: MangaChallengeReason.protectedPage,
        ),
      );
    }
  }

  @override
  Future<MangaChallengeOutcome> open(MangaChallengeRequest request) async {
    verification.add('验证');
    return MangaChallengeOutcome(
      completed: true,
      session: MangaChallengeSession.sanitize(
        rawCookies: const {'test.example.org': 'synthetic'},
        allowedHosts: request.allowedHosts,
      ),
    );
  }

  @override
  Future<void> saveSourceSession(String sourceId, MangaChallengeSession session) async {
    expect(sourceId, 'test');
    expect(session.cookieForHost('test.example.org'), 'synthetic');
    verification.add('保存');
  }

  final offsets = <int>[];
  List<String>? chapterNames;
  bool complete = false;
  bool connected = false;
  bool downloadedOnly = false;
  final available = <int>{};
  bool recent = false;
  String? cover;
  final tasks = StreamController<List<MangaDownloadTask>>.broadcast();
  int? paused;

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => tasks.stream;

  @override
  Future<Set<int>> offlineChapterIds(int mangaId) async => {...available};

  @override
  Future<void> pauseDownload(int chapterId) async => paused = chapterId;

  bool failWrite = false;
  String notes = '';
  MangaChapterFilter filter = const MangaChapterFilter();
  Set<String> excluded = {};
  int? previous;
  final readChanges = <(int, bool?)>[];
  final bookmarks = <int, bool>{};
  final queued = <int>[];
  int? failChapter;
  Completer<MangaRecord>? nextRead;
  Completer<void>? chapterWrite;
  final readerPrefs = Completer<MangaReaderPreferences>();

  @override
  Future<MangaReaderPreferences> readerPreferences() => readerPrefs.future;

  @override
  Future<MangaRecord> manga(int mangaId) async {
    final pending = nextRead;
    nextRead = null;
    return pending == null ? record(mangaId) : pending.future;
  }

  MangaRecord record(int mangaId) => MangaRecord(
    id: mangaId,
    totalCount: chapterNames?.length ?? 320,
    unreadCount: complete ? 0 : chapterNames?.length ?? 318,
    coverPath: cover,
    customCover: cover != null,
    recentChapterId: recent ? 65 : null,
    recentChapterName: recent ? '第66话' : null,
    downloadedOnly: downloadedOnly,
    resume: downloadedOnly && available.isEmpty ? null : MangaResume(
      chapterId: recent ? 65 : 0, chapterName: recent ? '第66话' : chapterNames?.first ?? '章节 0', chapterNumber: recent ? 66 : 1,
      started: recent, restart: complete,
    ),
    remoteInstanceId: connected ? 'test' : null,
    data: BackupManga(source: MihonSourceId.local, title: '山川', url: 'book', notes: notes, excludedScanlators: excluded),
    scanlators: const {'甲组', ''},
  );

  @override
  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    int offset = 0,
    int limit = 100,
  }) async {
    this.filter = filter;
    offsets.add(offset);
    if (complete && filter.unread == MangaFilter.include) return [];
    return [
      for (var i = offset; i < offset + limit && i < (chapterNames?.length ?? 320); i++)
        MangaChapterRecord(
          id: i,
          mangaId: mangaId,
          data: BackupChapter(
            url: i == 0 ? 'book/0.cbz' : 'book/$i',
            name: chapterNames?[i] ?? '章节 $i',
            chapterNumber: (i + 1 + (i >= 50 ? 3 : 0)).toDouble(),
            read: complete || chapterNames == null && (i == 1 || i == 2),
            bookmark: bookmarks[i] ?? false,
            lastPageRead: i == 1 ? 7 : 0,
          ),
          pageCount: 9,
          pageNames: i == 0 ? const ['folder/p1.png', 'folder/p2.png'] : const ['p1.png', 'p2.png'],
        ),
    ];
  }

  @override
  Future<void> setNotes(int mangaId, String notes) async {
    if (failWrite) throw StateError('写入失败');
    this.notes = notes;
  }

  @override
  Future<void> setExcludedScanlators(int mangaId, Set<String> scanlators) async {
    excluded = scanlators;
  }

  @override
  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark}) async {
    await chapterWrite?.future;
    if (failChapter == chapterId) throw StateError('写入失败');
    if (read != null) readChanges.add((chapterId, read));
    if (bookmark != null) bookmarks[chapterId] = bookmark;
  }

  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds) async => queued.addAll(chapterIds);

  @override
  Future<void> markPreviousRead(int chapterId) async => previous = chapterId;
}

void main() {
  late _Workspace workspace;
  Future<void> open(WidgetTester tester, {
    bool complete = false, bool connected = false, bool recent = false, bool downloadedOnly = false, String? cover,
    CampusPalette? palette, List<String>? chapterNames,
  }) async {
    workspace = _Workspace()
      ..chapterNames = chapterNames
      ..complete = complete
      ..downloadedOnly = downloadedOnly
      ..recent = recent
      ..cover = cover
      ..connected = connected;
    addTearDown(workspace.tasks.close);
    final service = MangaService(workspace: workspace, publisher: _Publisher(), challengeBridge: workspace);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 730);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(palette: palette),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: MangaDetailPage(
          runtime: ToolboxRuntime(catalog: (_) => const []),
          service: service,
          mangaId: 1,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label, {bool preview = false}) async {
    final tool = const {'筛选与排序', '全选', '取消全选', '反选', '批量管理章节', '关闭封面大图'}.contains(label);
    final target = tool ? find.byTooltip(label) : find.text(label);
    if (target.hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
    }
    if (preview) {
      await tester.longPress(target);
    } else {
      await tester.tap(target);
    }
    await tester.pumpAndSettle();
  }

  testWidgets('八套配色的已读章节使用不透明次要文字，卡片上符合 AA 对比度', (tester) async {
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      await open(tester, palette: palette);
      final ink = tester.widget<Text>(find.text('章节 1')).style!.color!;
      expect(ink, palette.onSurfaceVariant);
      expect(ink.a, 1);
      final a = ink.computeLuminance() + .05;
      final b = palette.surface.computeLuminance() + .05;
      expect(a > b ? a / b : b / a, greaterThanOrEqualTo(4.5), reason: palette.label);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('书名随详情滚动进入顶栏，回到封面后收起', (tester) async {
    await open(tester);
    final title = find.descendant(of: find.byType(AppBar), matching: find.text('山川'));
    expect(title, findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    expect(tester.getRect(find.byType(AppBar)).contains(tester.getCenter(title)), isTrue);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(title, findsNothing);
  });

  testWidgets('章节横滑按 56dp 触发读标记和书签，边缘、短滑、纵滚和多选不触发', (tester) async {
    await open(tester);
    final row = find.text('章节 0');
    Future<void> swipe(double dx, {double x = 180, double dy = 0}) async {
      await tester.dragFrom(Offset(x, tester.getCenter(row).dy), Offset(dx, dy));
      await tester.pumpAndSettle();
    }

    await swipe(100, x: 24);
    await swipe(-100, x: 336);
    await swipe(55);
    await swipe(-55);
    await swipe(12, dy: -90);
    final vertical = await tester.startGesture(tester.getCenter(row));
    await vertical.moveBy(const Offset(60, -70));
    await vertical.up();
    await tester.pumpAndSettle();
    expect(workspace.readChanges, isEmpty);
    expect(workspace.bookmarks, isEmpty);
    final origin = tester.getCenter(row);
    await swipe(56);
    expect(workspace.readChanges, [(0, true)]);
    expect(tester.getCenter(row), origin);
    await swipe(-56);
    expect(workspace.bookmarks, {0: true});
    expect(tester.getCenter(row).dy, origin.dy);
    final drag = await tester.startGesture(Offset(180, origin.dy));
    final x = tester.getCenter(row).dx;
    await drag.moveBy(const Offset(-60, 0));
    await drag.moveBy(const Offset(-60, 0));
    await drag.moveBy(const Offset(-30, 0));
    // 超过视觉上限后回拉 30，手指净位移 120，仍应停在 84 并触发。
    await drag.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(x - tester.getCenter(row).dx, closeTo(84, .1));
    expect(workspace.bookmarks, {0: true});
    await drag.up();
    await tester.pumpAndSettle();
    expect(workspace.bookmarks, {0: false});
    expect(tester.getCenter(row), origin);
    await tap(tester, '批量管理章节');
    await swipe(110);
    await swipe(-110);
    expect(workspace.readChanges, [(0, true)]);
    expect(workspace.bookmarks, {0: false});
    expect(find.text('选择章节'), findsOneWidget);
  });

  for (final names in const [['第66话'], ['第66话', '第67话', '第68话']]) {
    testWidgets('详情 ${names.length} 章的按压和多选填色从卡顶连续贴到卡底', (tester) async {
      final palette = CampusPalette.darkValues.first;
      await open(tester, chapterNames: names, palette: palette);
      await tap(tester, '批量管理章节');
      final card = tester.renderObject<RenderSliver>(find.byType(CampusSliverCard));
      final fill = find.byWidgetPredicate((w) => w is ColoredBox && w.color == palette.selectedFill);
      var bottom = 0.0;
      for (final (i, name) in names.indexed) {
        final title = find.text(name);
        final row = find.ancestor(of: title, matching: find.byType(CampusCardRow));
        final slice = tester.widget<CampusCardRow>(row);
        expect(slice.first, i == 0);
        expect(slice.last, i == names.length - 1);
        expect(slice.radius, 24);

        // 先等按压高亮完全显现，再越过长按阈值触发区间选择。
        final press = await tester.startGesture(tester.getCenter(title));
        await tester.pump(kPressTimeout);
        await tester.pump(const Duration(milliseconds: 250));
        final ink = find.ancestor(of: title, matching: find.byType(InkWell));
        final box = tester.renderObject<RenderBox>(ink);
        final context = tester.element(ink);
        expect(Material.of(context), paints..rect(rect: Offset.zero & box.size, color: Theme.of(context).highlightColor));
        expect(box.localToGlobal(Offset.zero, ancestor: card), Offset(0, bottom));
        expect(box.size.width, card.constraints.crossAxisExtent);
        expect(box.size.height, greaterThanOrEqualTo(60));
        final pressed = tester.getRect(ink);
        bottom += box.size.height;

        await tester.pump(kLongPressTimeout);
        await press.up();
        await tester.pumpAndSettle();
        expect(tester.getRect(find.descendant(of: row, matching: fill)), pressed);
      }
      expect(bottom, card.geometry!.scrollExtent);
      expect(find.text('已选 ${names.length} 章'), findsOneWidget);
    });
  }

  testWidgets('章节多选长按从最近选中项向前补齐连续区间', (tester) async {
    await open(tester);
    await tap(tester, '批量管理章节');
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -140));
    await tester.pumpAndSettle();
    await tap(tester, '章节 0');
    await tap(tester, '章节 4');
    await tap(tester, '章节 2', preview: true);
    expect(find.text('章节预览'), findsNothing);
    expect(find.text('已选 4 章'), findsOneWidget);
    await tap(tester, '书签');
    expect(workspace.bookmarks, {0: true, 2: true, 3: true, 4: true});
  });

  testWidgets('未保存笔记在关闭、向下拖动和系统返回时询问，继续编辑保留草稿，放弃不写入', (tester) async {
    await open(tester);
    await tap(tester, '添加笔记');
    await tester.enterText(find.byType(TextField), '未完成的笔记');
    await tester.pump();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的笔记更改？'), findsOneWidget);
    await tap(tester, '继续编辑');
    expect(find.text('未完成的笔记'), findsOneWidget);
    await tester.fling(find.text('编辑笔记'), const Offset(0, 220), 1200);
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的笔记更改？'), findsOneWidget);
    await tap(tester, '继续编辑');
    expect(find.text('未完成的笔记'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的笔记更改？'), findsOneWidget);
    await tap(tester, '放弃');
    expect(find.byType(TextField), findsNothing);
    expect(workspace.notes, isEmpty);
  });

  testWidgets('归档章节预览只列页数和来源，不显示归档内的路径', (tester) async {
    await open(tester);
    await tap(tester, '章节 0', preview: true);
    expect(find.textContaining('p1.png'), findsNothing);
    expect(find.byWidgetPredicate((w) => w is DotSeparatedText && w.text.contains('共 9 页 · 本地归档')), findsOneWidget);
  });

  testWidgets('详情窄屏下滚动续载，跨页提示缺章，预览不写进度，此前已读须确认', (tester) async {
    await open(tester);
    expect(find.text('下一页'), findsNothing);
    final button = tester.getRect(find.byType(CampusToastAnchor));
    await tester.scrollUntilVisible(find.text('可能缺少 3 话'), 500);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(CampusToastAnchor)), button);
    expect(workspace.offsets, [0, 49]);
    expect(find.text('可能缺少 3 话').hitTestable(), findsOneWidget);
    expect(find.text('章节 50').hitTestable(), findsOneWidget);
    await tap(tester, '章节 50', preview: true);
    expect(find.textContaining('p1.png'), findsOneWidget);
    await tap(tester, '标记此前已读');
    expect(workspace.previous, isNull);
    await tap(tester, '标记已读');
    expect(workspace.previous, 50);
  });

  testWidgets('滚过驻留窗口后可逆向加载，更早的跨页缺章提示仍在', (tester) async {
    await open(tester);
    await tester.scrollUntilVisible(find.text('章节 319'), 630);
    await tester.pumpAndSettle();
    expect(find.text('章节 319').hitTestable(), findsOneWidget);
    expect(workspace.offsets, containsAllInOrder([0, 49, 99, 149, 199, 249, 299]));
    await tester.scrollUntilVisible(find.text('可能缺少 3 话'), -630);
    await tester.pumpAndSettle();
    expect(find.text('章节 50').hitTestable(), findsOneWidget);
    expect(workspace.offsets.where((n) => n == 49), hasLength(2));
  });

  testWidgets('章节未读、书签、排序与汉化组同时应用，页面只重查一次', (tester) async {
    await open(tester);
    await tap(tester, '筛选与排序');
    await tap(tester, '未读');
    await tap(tester, '书签');
    expect(find.text('仅未读'), findsOneWidget);
    expect(find.text('有书签'), findsOneWidget);
    await tap(tester, '甲组');
    await tap(tester, '排序');
    await tap(tester, '话号');
    expect(find.text('降序'), findsOneWidget);
    expect(workspace.offsets, [0]);
    await tap(tester, '应用');
    expect(workspace.excluded, {'甲组'});
    expect(workspace.filter.unread, MangaFilter.include);
    expect(workspace.filter.bookmarked, MangaFilter.include);
    expect(workspace.filter.descending, isTrue);
    expect(workspace.offsets, [0, 0]);
  });

  testWidgets('章节三态筛选与排序可统一重置，应用前不查库', (tester) async {
    await open(tester);
    await tap(tester, '筛选与排序');
    for (final label in ['未读', '书签', '未读', '书签']) {
      await tap(tester, label);
    }
    expect(find.text('仅已读'), findsOneWidget);
    expect(find.text('无书签'), findsOneWidget);
    await tap(tester, '甲组');
    await tap(tester, '排序');
    await tap(tester, '上传时间');
    await tap(tester, '上传时间');
    expect(find.text('降序'), findsOneWidget);
    await tap(tester, '重置');
    expect(find.text('升序'), findsOneWidget);
    await tap(tester, '筛选');
    expect(find.text('不限'), findsNWidgets(2));
    expect(workspace.offsets, [0]);
    await tap(tester, '应用');
    expect(workspace.filter.unread, MangaFilter.any);
    expect(workspace.filter.bookmarked, MangaFilter.any);
    expect(workspace.filter.sort, MangaChapterSort.number);
    expect(workspace.excluded, isEmpty);
  });

  testWidgets('阅读器返回后逐帧检查继续阅读和章节操作，回读完成直接切到重读', (tester) async {
    await open(tester, recent: true);
    final primary = find.ancestor(of: find.text('继续阅读'), matching: find.byType(FilledButton));
    await tester.tap(primary);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(MangaReaderPage, skipOffstage: false), findsOneWidget);
    final pending = workspace.nextRead = Completer<MangaRecord>();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    // 让控制器在退场完成后才收尾，随后挂起详情页的本机回读。
    workspace.readerPrefs.complete(const MangaReaderPreferences());
    await tester.pump();
    expect(workspace.nextRead, isNull);
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.widget<FilledButton>(primary).onPressed, isNotNull, reason: '返回后第 $frame 帧');
      expect(find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '筛选与排序' && w.onPressed != null), findsOneWidget);
      final batch = find.ancestor(of: find.text('批量选择'), matching: find.byWidgetPredicate((w) => w is TextButton && w.enabled));
      expect(batch, findsOneWidget);
      for (final label in ['已入架', '分类', '追踪', '分享', '章节 0']) {
        final action = find.ancestor(of: find.text(label), matching: find.byType(InkWell));
        expect(tester.widget<InkWell>(action.first).onTap, isNotNull, reason: label);
      }
    }
    workspace.complete = true;
    pending.complete(workspace.record(1));
    await tester.pumpAndSettle();
    expect(primary, findsNothing);
    final restart = find.ancestor(of: find.text('重读'), matching: find.byType(FilledButton));
    expect(tester.widget<FilledButton>(restart).enabled, isTrue);
  });

  testWidgets('回读期间双击只打开一次阅读器，退出后较早的回读不能覆盖新进度', (tester) async {
    await open(tester, recent: true);
    final old = workspace.record(1);
    final filtering = workspace.nextRead = Completer<MangaRecord>();
    await tap(tester, '筛选与排序');
    await tap(tester, '应用');
    expect(workspace.nextRead, isNull);
    final primary = find.ancestor(of: find.text('继续阅读'), matching: find.byType(FilledButton));
    final read = tester.widget<FilledButton>(primary).onPressed!;
    read();
    read();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final reader = find.byType(MangaReaderPage, skipOffstage: false);
    expect(tester.widget<MangaReaderPage>(reader).chapterId, 65);
    workspace.complete = true;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    workspace.readerPrefs.complete(const MangaReaderPreferences());
    await tester.pumpAndSettle();
    expect(find.text('重读'), findsOneWidget);
    filtering.complete(old);
    await tester.pumpAndSettle();
    expect(find.text('重读'), findsOneWidget);
  });

  testWidgets('章节写入和回读不禁用主按钮，写入前开始的旧回读不能覆盖新进度', (tester) async {
    await open(tester, recent: true);
    final old = workspace.record(1);
    final pending = workspace.nextRead = Completer<MangaRecord>();
    await tap(tester, '筛选与排序');
    await tap(tester, '应用');
    expect(workspace.nextRead, isNull);
    final write = workspace.chapterWrite = Completer<void>();
    await tester.drag(find.text('章节 0'), const Offset(100, 0));
    await tester.pumpAndSettle();
    final primary = find.ancestor(of: find.text('继续阅读'), matching: find.byType(FilledButton));
    expect(tester.widget<FilledButton>(primary).enabled, isTrue);
    final newer = workspace.nextRead = Completer<MangaRecord>();
    write.complete();
    await tester.pumpAndSettle();
    expect(workspace.readChanges, [(0, true)]);
    expect(workspace.nextRead, isNull);
    expect(tester.widget<FilledButton>(primary).enabled, isTrue);
    expect(find.text('已标记已读'), findsNothing);
    workspace.complete = true;
    newer.complete(workspace.record(1));
    await tester.pumpAndSettle();
    expect(find.text('已标记已读'), findsOneWidget);
    expect(find.text('重读'), findsOneWidget);
    pending.complete(old);
    await tester.pumpAndSettle();
    expect(find.text('重读'), findsOneWidget);
    expect(workspace.offsets, [0, 0]);
  });

  testWidgets('阅读器系统栏收起再恢复，详情的顶栏、封面和继续阅读位置保持不动', (tester) async {
    const bars = FakeViewPadding(top: 32, bottom: 24);
    tester.view.padding = bars;
    tester.view.viewPadding = bars;
    await open(tester, recent: true);
    final targets = [find.byTooltip('返回'), find.byType(MangaCoverTile), find.text('继续阅读'), find.text('第66话')];
    final before = targets.map(tester.getRect).toList();
    expect(tester.getRect(find.byType(CampusToastAnchor)).bottom, 730 - 24 - 12);
    for (final padding in [FakeViewPadding.zero, bars]) {
      tester.view.padding = padding;
      tester.view.viewPadding = padding;
      await tester.pump();
      expect(targets.map(tester.getRect), before);
    }
  });

  testWidgets('详情封面支持放大，关闭和轻点背景都能退出', (tester) async {
    await open(tester, cover: 'assets/font_previews/maple.png');
    final cover = find.bySemanticsLabel('查看封面大图');
    await tester.tap(cover);
    await tester.pumpAndSettle();
    final viewer = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    expect(viewer.minScale, 1);
    expect(viewer.maxScale, 4);
    expect(find.text('重置封面').hitTestable(), findsOneWidget);
    await tap(tester, '关闭封面大图');
    expect(find.byType(InteractiveViewer), findsNothing);
    await tester.tap(cover);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(24, 36));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  testWidgets('详情全选后取消或反选均退出，点掉最后一章也退出', (tester) async {
    await open(tester, chapterNames: ['甲章', '乙章', '丙章', '丁章']);
    for (final action in ['取消全选', '反选']) {
      await tap(tester, '批量管理章节');
      await tap(tester, '甲章');
      expect(find.text('已选 1 章'), findsOneWidget);
      await tap(tester, '全选');
      expect(find.text('已选 4 章'), findsOneWidget);
      expect(find.byTooltip('取消全选'), findsOneWidget);
      await tap(tester, action);
      expect(find.text('已选 0 章'), findsNothing);
      expect(find.byTooltip('反选'), findsNothing);
      expect(find.byTooltip('批量管理章节'), findsOneWidget);
    }
    await tap(tester, '批量管理章节');
    await tap(tester, '乙章');
    await tap(tester, '乙章');
    expect(find.byTooltip('批量管理章节'), findsOneWidget);
  });

  testWidgets('详情批量选择与预览多选共用读标记、书签和下载操作', (tester) async {
    await open(tester, connected: true);
    final first = find.byType(CampusCardRow).first;
    final height = tester.getSize(first).height;
    await tap(tester, '批量管理章节');
    expect(tester.getSize(first).height, height, reason: '勾选标记替换下载按钮后，章节不能变矮');
    expect(find.text('选择章节'), findsOneWidget);
    await tap(tester, '全选');
    expect(find.text('已选 50 章'), findsOneWidget);
    await tap(tester, '反选');
    expect(find.text('已选 0 章'), findsNothing);
    await tap(tester, '批量管理章节');
    await tap(tester, '章节 0');
    await tap(tester, '章节 3');
    expect(find.text('已选 2 章'), findsOneWidget);
    await tap(tester, '标记已读');
    expect(workspace.readChanges, [(0, true), (3, true)]);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 640));
    await tester.pumpAndSettle();
    await tap(tester, '章节 1', preview: true);
    await tap(tester, '多选章节');
    expect(find.text('已选 1 章'), findsOneWidget);
    await tap(tester, '章节 2');
    await tap(tester, '书签');
    expect(workspace.bookmarks, {1: true, 2: true});
    await tap(tester, '批量管理章节');
    await tap(tester, '章节 1');
    await tap(tester, '下载');
    expect(workspace.queued, [1]);
  });

  testWidgets('批量写入中断后保留未完成项，重试不重复标记', (tester) async {
    await open(tester);
    final previousLog = campusLog;
    final logs = <String>[];
    campusLog = logs.add;
    addTearDown(() => campusLog = previousLog);
    await tap(tester, '批量管理章节');
    await tap(tester, '章节 0');
    await tap(tester, '章节 3');
    workspace.failChapter = 3;
    await tap(tester, '标记已读');
    expect(find.text('已选 1 章'), findsOneWidget);
    expect(logs.join(), contains('errorType=StateError'));
    expect(workspace.readChanges, [(0, true)]);
    workspace.failChapter = null;
    await tap(tester, '标记已读');
    expect(workspace.readChanges, [(0, true), (3, true)]);
  });

  testWidgets('标记未读前仅在有阅读页码时确认，取消不写入', (tester) async {
    await open(tester);
    await tap(tester, '章节 1', preview: true);
    await tap(tester, '标记未读');
    expect(find.text('将重置本章阅读页码，保留历史和书签。'), findsOneWidget);
    await tap(tester, '取消');
    expect(workspace.readChanges, isEmpty);
    await tap(tester, '章节 1', preview: true);
    await tap(tester, '标记未读');
    await tap(tester, '标记未读');
    expect(workspace.readChanges, [(1, false)]);
    await tap(tester, '章节 2', preview: true);
    await tap(tester, '标记未读');
    expect(workspace.readChanges, [(1, false), (2, false)]);
  });

  testWidgets('笔记写入失败时保留输入，可以原地重试', (tester) async {
    await open(tester);
    await tap(tester, '添加笔记');
    await tester.enterText(find.byType(TextField), '草稿');
    final previousLog = campusLog;
    final logs = <String>[];
    campusLog = logs.add;
    addTearDown(() => campusLog = previousLog);
    workspace.failWrite = true;
    await tap(tester, '保存');
    expect(find.text('草稿'), findsOneWidget);
    expect(workspace.notes, isEmpty);
    expect(logs.join(), isNot(contains('草稿')));
    expect(find.text('笔记保存失败，请重试'), findsOneWidget);
    workspace.failWrite = false;
    await tap(tester, '保存');
    expect(workspace.notes, '草稿');
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('已读完全书显示单一重读主按钮，窄屏下四项快捷操作与精装封面可见', (tester) async {
    await open(tester, complete: true);
    expect(tester.getSize(find.byType(MangaCoverTile)), const Size(120, 180));
    for (final label in ['已入架', '分类', '追踪', '分享']) {
      expect(find.text(label).hitTestable(), findsOneWidget);
    }
    expect(find.text('重读').hitTestable(), findsOneWidget);
    expect(find.text('开始阅读'), findsNothing);
    expect(find.text('继续阅读'), findsNothing);
    expect(tester.getRect(find.byType(CampusToastAnchor)).bottom, 730 - 12);
    await tap(tester, '筛选与排序');
    await tap(tester, '未读');
    await tap(tester, '排序');
    await tap(tester, '话号');
    await tap(tester, '应用');
    expect(find.text('没有符合条件的章节'), findsOneWidget);
    final button = find.ancestor(of: find.text('重读'), matching: find.byType(FilledButton));
    expect(tester.widget<FilledButton>(button).enabled, isTrue);
    // 目录仍按用户选择筛选，重读来自书目续读决策，无需二次查询目录。
    expect(workspace.filter.unread, MangaFilter.include);
    expect(workspace.filter.sort, MangaChapterSort.number);
    expect(workspace.filter.descending, isTrue);
    expect(workspace.offsets, [0, 0]);
  });

  testWidgets('单章下载进度只更新本章按钮，点击原地暂停，发布后显示已离线', (tester) async {
    await open(tester, connected: true, downloadedOnly: true);
    expect(find.text('暂无可读的离线章节'), findsOneWidget);
    final header = tester.widget<Text>(find.text('山川'));
    final downloads = find.byWidgetPredicate((widget) => widget is IconButton && widget.tooltip == '下载');
    final other = tester.widget<IconButton>(downloads.at(1));
    Future<void> progress(int pages) async {
      workspace.tasks.add([
        MangaDownloadTask(
          chapterId: 0,
          mangaId: 1,
          instanceId: 'test',
          title: '山川',
          chapterName: '章节 0',
          updatedAt: DateTime.utc(2026),
          status: pages == 10 ? MangaDownloadStatus.published : MangaDownloadStatus.downloading,
          completedPages: pages,
          totalPages: 10,
        ),
      ]);
      await tester.pumpAndSettle();
    }
    await progress(3);
    expect(tester.widget<MangaProgressRing>(find.byType(MangaProgressRing)).progress, .3);
    await progress(8);
    expect(tester.widget<MangaProgressRing>(find.byType(MangaProgressRing)).progress, .8);
    expect(tester.widget<Text>(find.text('山川')), same(header));
    expect(tester.widget<IconButton>(downloads.first), same(other));
    await tester.tap(find.byTooltip('暂停下载'));
    await tester.pumpAndSettle();
    expect(workspace.paused, 0);
    workspace.available.add(0);
    await progress(10);
    expect(find.byTooltip('已离线'), findsOneWidget);
    expect(find.text('开始阅读'), findsOneWidget);
    workspace.available.clear();
    workspace.tasks.add([]);
    await tester.pumpAndSettle();
    expect(find.text('暂无可读的离线章节'), findsOneWidget);
    expect(workspace.offsets, [0]);
  });

  testWidgets('详情刷新章节遇验证，用户同意并保存会话后仅重读一次', (tester) async {
    await open(tester, connected: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.tap(find.byTooltip('刷新章节'));
    await tester.pumpAndSettle();
    expect(find.text('图源需要验证'), findsOneWidget);
    expect(workspace.verification, ['刷新']);
    await tap(tester, '进行验证');
    expect(workspace.verification, ['刷新', '验证', '保存', '刷新']);
    expect(workspace.offsets, [0, 0]);
  });

  Future<void> openCategories(WidgetTester tester, _CategoryHistoryWorkspace store) async {
    final service = MangaService(workspace: store, publisher: _Publisher());
    addTearDown(store.tasks.close);
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaDetailPage(service: service, runtime: ToolboxRuntime(catalog: (_) => const []), mangaId: 1),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('未入架详情保留既有分类，不被自动入架分类覆盖', (tester) async {
    final store = _CategoryHistoryWorkspace()..existing = {9};
    await openCategories(tester, store);
    await tap(tester, '加入书架');
    expect(store.selection, {9});
    expect(find.text('已入架'), findsOneWidget);
  });

  testWidgets('未入架详情可当场新建分类，勾选后随收藏一次保存', (tester) async {
    final store = _CategoryHistoryWorkspace();
    await openCategories(tester, store);
    await tap(tester, '分类');
    await tap(tester, '新建分类');
    await tap(tester, '创建');
    expect(find.text('请输入分类名称'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '  短篇  ');
    await tap(tester, '创建');
    expect(find.text('短篇'), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value, isTrue);
    expect(store.selection, isNull);
    await tester.tap(find.text('加入书架').last);
    await tester.pumpAndSettle();
    expect(store.selection, {9});
    expect(find.text('已入架'), findsOneWidget);
  });

  testWidgets('历史空态可直接导入和接入图源，续读显示实际页码，离线无可读章时不跳转', (tester) async {
    final store = _CategoryHistoryWorkspace();
    final service = MangaService(workspace: store, publisher: _Publisher());
    addTearDown(store.tasks.close);
    addTearDown(service.dispose);
    var browse = false;
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaHistoryView(
        service: service,
        runtime: ToolboxRuntime(catalog: (_) => const []),
        onBrowse: () => browse = true,
      ),
    ));
    await tester.pumpAndSettle();
    await tap(tester, '接入图源');
    expect(browse, isTrue);
    await tap(tester, '导入本地漫画');
    expect(find.text('导入归档'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    store.rows.add(MangaHistoryRecord(
      mangaId: 1, chapterId: 65, title: '山川', chapterName: '第66话',
      readAt: DateTime.utc(2026, 1, 1, 6, 20).millisecondsSinceEpoch, readDuration: 5000, lastPageRead: 1,
    ));
    service.refresh();
    await tester.pumpAndSettle();
    expect(find.text('第66话'), findsOneWidget);
    expect(find.textContaining('第 2 页 · 14:20'), findsOneWidget);
    await tester.tap(find.byTooltip('继续阅读'));
    await tester.pumpAndSettle();
    expect(find.text('暂无可读的离线章节'), findsOneWidget);
  });
}

class _CategoryHistoryWorkspace extends _Workspace {
  Set<int>? selection;
  Set<int> existing = {};
  final rows = <MangaHistoryRecord>[];

  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings(defaultCategoryId: 0);

  @override
  Future<MangaRecord> manga(int mangaId) async => MangaRecord(
    id: mangaId,
    totalCount: 320,
    unreadCount: 318,
    downloadedOnly: true,
    remoteInstanceId: 'test',
    categoryIds: selection ?? existing,
    data: BackupManga(source: const MihonSourceId(11), title: '山川', url: 'book', favorite: selection != null),
  );

  @override
  Future<List<MangaCategory>> categories() async => const [MangaCategory(id: 0, order: 0, name: '默认')];

  @override
  Future<int> createCategory(String name) async {
    expect(name, '短篇');
    return 9;
  }

  @override
  Future<void> setFavorite(Set<int> mangaIds, bool favorite, {Set<int>? categoryIds}) async {
    expect(mangaIds, {1});
    expect(favorite, isTrue);
    expect(selection, isNull);
    selection = categoryIds ?? existing;
  }

  @override
  Future<List<MangaHistoryRecord>> history({String query = '', int offset = 0, int limit = 100}) async => rows;
}
