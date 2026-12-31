import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_downloads_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

class _Workspace extends Fake implements MangaWorkspacePort {
  final books = <int, Set<int>>{7: {31, 33}};
  final cursors = <int>[];
  final deleted = <int>[];
  int indexReads = 0;
  bool partial = false;
  Completer<void>? reading;

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => Stream.value(const []);

  @override
  Future<MangaDownloadPreferences> downloadPreferences() async => const MangaDownloadPreferences();

  @override
  Future<MangaDownloadQuotaUsage> downloadQuota() async =>
      const MangaDownloadQuotaUsage(quotaBytes: 2 << 30, usedBytes: ((2 << 30) * 9 + 9) ~/ 10);

  @override
  Future<List<({int mangaId, String title, int chapters})>> offlineBooks({int afterMangaId = 0, int limit = 30}) async {
    cursors.add(afterMangaId);
    return [
      for (final id in books.keys.where((id) => id > afterMangaId).take(limit))
        (mangaId: id, title: '索引藏书 $id', chapters: books[id]!.length),
    ];
  }

  @override
  Future<Set<int>> offlineChapterIds(int mangaId) async {
    indexReads++;
    await reading?.future;
    return {...?books[mangaId]};
  }

  @override
  Future<void> deleteOfflineManga(int mangaId) async {
    deleted.add(mangaId);
    if (partial) {
      books[mangaId]!.remove(31);
      throw StateError('模拟外部目录失效');
    }
    books.remove(mangaId);
  }
}

void main() {
  late _Workspace workspace;
  late MangaService service;
  final owner = Object();

  Future<void> open(WidgetTester tester, {int extraBooks = 0}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    workspace = _Workspace();
    for (var i = 1; i <= extraBooks; i++) {
      workspace.books[7 + 3 * i] = {i};
    }
    service = MangaService(workspace: workspace, publisher: FakePublisher())
      ..mangaPinEnabled = true
      ..reportAccess(owner, unlocked: true);
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaDownloadsPage(service: service, runtime: MangaTestRuntime(service)),
    ));
    await tester.pumpAndSettle();
    expect(find.text('暂无下载任务'), findsOneWidget);
    await tester.tap(find.text('清理离线'));
    await tester.pumpAndSettle();
    expect(find.text('索引藏书 7'), findsOneWidget);
    expect(find.text('2 章'), findsOneWidget);
    expect(workspace.cursors, [0]);
  }

  Future<void> confirm(WidgetTester tester) async {
    final trigger = find.byTooltip('删除全书离线');
    await tester.checkMangaTarget(trigger);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(find.text('删除全书离线？'), findsOneWidget);
    expect(find.textContaining('外部目录'), findsOneWidget);
  }

  testWidgets('队列没有终态记录时仍可清理离线书，取消不删除，确认后合并刷新', (tester) async {
    await open(tester);
    await confirm(tester);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(workspace.indexReads, 0);
    expect(workspace.deleted, isEmpty);
    await confirm(tester);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(workspace.deleted, [7]);
    expect(workspace.cursors, [0, 0]);
    expect(service.offlineRefreshEpoch, 1);
    expect(service.hasActiveOfflineDelete, isFalse);
    expect(find.text('暂无离线漫画'), findsOneWidget);
    await tester.tap(find.text('返回队列'));
    await tester.pumpAndSettle();
    expect(find.text('下载队列'), findsOneWidget);
  });

  testWidgets('整书部分删除后核对本次目标，显示剩余章节并提示', (tester) async {
    await open(tester);
    workspace.partial = true;
    await confirm(tester);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(workspace.deleted, [7]);
    expect(workspace.indexReads, 2);
    expect(find.text('1 章'), findsOneWidget);
    expect(find.textContaining('已移除 1 章离线记录'), findsOneWidget);
    expect(service.hasActiveOfflineDelete, isFalse);
  });

  testWidgets('清理离线分页从最后一本的编号续查，不提前读全量', (tester) async {
    await open(tester, extraBooks: 64);
    await tester.scrollUntilVisible(
      find.text('索引藏书 199'), 480,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(workspace.cursors, [0, 184]);
    expect(find.text('索引藏书 199'), findsOneWidget);
  });

  testWidgets('确认期间恢复书库使旧书号失效', (tester) async {
    await open(tester);
    await confirm(tester);
    service.refresh(restored: true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(workspace.indexReads, 0);
    expect(workspace.deleted, isEmpty);
    expect(find.text('书库已变化，请重新打开'), findsOneWidget);
    expect(find.text('暂无离线漫画'), findsNothing);
  });

  testWidgets('确认后核对索引期间重锁再解锁，旧授权不能继续整书删除', (tester) async {
    await open(tester);
    await confirm(tester);
    final reading = workspace.reading = Completer<void>();
    await tester.tap(find.text('删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(workspace.indexReads, 1);
    expect(service.hasActiveOfflineDelete, isTrue);
    service.reportAccess(owner, unlocked: false);
    service.reportAccess(owner, unlocked: true);
    reading.complete();
    await tester.pumpAndSettle();
    expect(workspace.deleted, isEmpty);
    expect(service.hasActiveOfflineDelete, isFalse);
    // 重锁只撤销上一次确认。保留的清理页仍可在解锁后发起新的操作。
    await confirm(tester);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(workspace.deleted, [7]);
  });
}
