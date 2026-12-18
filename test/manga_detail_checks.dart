import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _Workspace extends Fake implements MangaWorkspacePort {
  final offsets = <int>[];
  bool failWrite = false;
  String notes = '';
  MangaChapterFilter filter = const MangaChapterFilter();
  Set<String> excluded = {};
  int? previous;
  final readChanges = <(int, bool?)>[];

  @override
  Future<MangaRecord> manga(int mangaId) async => MangaRecord(
    id: mangaId,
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
    return [
      for (var i = offset; i < offset + limit && i < 120; i++)
        MangaChapterRecord(
          id: i,
          mangaId: mangaId,
          data: BackupChapter(
            url: 'book/$i',
            name: '章节 $i',
            chapterNumber: (i + 1 + (i >= 50 ? 3 : 0)).toDouble(),
            read: i == 1 || i == 2,
            lastPageRead: i == 1 ? 7 : 0,
          ),
          pageCount: 9,
          pageNames: const ['p1.png', 'p2.png'],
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
  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark}) async => readChanges.add((chapterId, read));

  @override
  Future<void> markPreviousRead(int chapterId) async => previous = chapterId;
}

Finder chapterActions(String title) => find.descendant(
  of: find.ancestor(of: find.text(title), matching: find.byType(CampusSurface)),
  matching: find.byTooltip('章节操作'),
);

void main() {
  late _Workspace workspace;
  Future<void> open(WidgetTester tester) async {
    workspace = _Workspace();
    final service = MangaService(workspace: workspace, publisher: _Publisher());
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 730);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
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
    final target = preview ? chapterActions(label) : find.text(label);
    if (target.hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
    }
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('详情窄屏下翻页定位首话，跨页提示缺章，预览不写进度，此前已读须确认', (tester) async {
    await open(tester);
    await tester.scrollUntilVisible(find.text('下一页'), 500);
    await tap(tester, '下一页');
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

  testWidgets('章节未读、书签、排序与汉化组同时应用，页面只重查一次', (tester) async {
    await open(tester);
    await tap(tester, '筛选和排序');
    await tap(tester, '未读');
    await tap(tester, '有书签');
    await tap(tester, '降序');
    await tester.drag(find.byType(ListView), const Offset(0, -280));
    await tester.pumpAndSettle();
    await tap(tester, '甲组');
    await tap(tester, '应用');
    expect(workspace.excluded, {'甲组'});
    expect(workspace.filter.unread, MangaFilter.include);
    expect(workspace.filter.bookmarked, MangaFilter.include);
    expect(workspace.filter.descending, isTrue);
    expect(workspace.offsets, [0, 0]);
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
    await tap(tester, '笔记');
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
}
