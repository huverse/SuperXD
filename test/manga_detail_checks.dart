import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _Workspace extends Fake implements MangaWorkspacePort, MangaChallengeBridgePort {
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
  bool complete = false;
  bool connected = false;
  final tasks = StreamController<List<MangaDownloadTask>>.broadcast();
  int? paused;

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => tasks.stream;

  @override
  Future<Set<int>> offlineChapterIds(int mangaId) async => {};

  @override
  Future<void> pauseDownload(int chapterId) async => paused = chapterId;

  bool failWrite = false;
  String notes = '';
  MangaChapterFilter filter = const MangaChapterFilter();
  Set<String> excluded = {};
  int? previous;
  final readChanges = <(int, bool?)>[];

  @override
  Future<MangaRecord> manga(int mangaId) async => MangaRecord(
    id: mangaId,
    totalCount: 320,
    unreadCount: complete ? 0 : 318,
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
      for (var i = offset; i < offset + limit && i < 320; i++)
        MangaChapterRecord(
          id: i,
          mangaId: mangaId,
          data: BackupChapter(
            url: 'book/$i',
            name: '章节 $i',
            chapterNumber: (i + 1 + (i >= 50 ? 3 : 0)).toDouble(),
            read: complete || i == 1 || i == 2,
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

void main() {
  late _Workspace workspace;
  Future<void> open(WidgetTester tester, {bool complete = false, bool connected = false}) async {
    workspace = _Workspace()
      ..complete = complete
      ..connected = connected;
    addTearDown(workspace.tasks.close);
    final service = MangaService(workspace: workspace, publisher: _Publisher(), challengeBridge: workspace);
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
    final target = label == '筛选和排序' ? find.byTooltip(label) : find.text(label);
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
    await tap(tester, '筛选和排序');
    await tap(tester, '未读');
    await tap(tester, '降序');
    await tap(tester, '应用');
    expect(find.text('没有符合条件的章节'), findsOneWidget);
    final button = find.ancestor(of: find.text('重读'), matching: find.byType(FilledButton));
    expect(tester.widget<FilledButton>(button).enabled, isTrue);
    expect(workspace.filter.unread, MangaFilter.any);
    expect(workspace.filter.sort, MangaChapterSort.number);
    expect(workspace.filter.descending, isFalse);
  });

  testWidgets('单章下载进度只更新本章按钮，点击原地暂停，发布后显示已离线', (tester) async {
    await open(tester, connected: true);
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
    await progress(10);
    expect(find.byTooltip('已离线'), findsOneWidget);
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
}
