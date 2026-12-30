import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_updates_page.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';

import 'manga_ui_support.dart';
import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

const _title = '星河列车';
final _instant = DateTime.utc(2026, 1, 1, 6, 20).millisecondsSinceEpoch;

MangaUpdateEntry _update(int id, {int? book, bool offline = false, bool local = false}) => MangaUpdateEntry(
  mangaId: book ?? id,
  chapterId: id,
  title: _title,
  chapterName: '第 $id 话',
  fetchedAt: _instant,
  offline: offline,
  downloadable: !offline && !local,
  local: local,
);

class _FeedWorkspace extends Fake implements MangaWorkspacePort, MangaDownloadReceiptPort {
  final updates = <MangaUpdateEntry>[];
  final available = <int>{};
  final checkedBooks = <int>[];
  final opened = <int>[];
  final tasks = <int, MangaDownloadStatus>{};
  final submissions = <Set<int>>[];
  final deleted = <int>[];
  final cancelled = <int>[];
  Completer<void>? queueGate;
  Stream<List<MangaDownloadTask>>? nextSnapshot;
  int? rejected;
  bool failVerification = false;
  bool failAfterSubmit = false;
  bool downloadedOnly = false;
  Completer<MangaImportResult>? scan;
  Completer<Set<int>>? checking;
  Completer<List<MangaUpdateEntry>>? refreshing;

  @override
  Future<MangaImportResult> scanLocal() => (scan = Completer<MangaImportResult>()).future;

  @override
  Future<List<MangaSourceGroup>> librarySources() async => [
    if (updates.isEmpty) const MangaSourceGroup(sourceId: MihonSourceId.local, name: '本地', count: 1),
  ];

  @override
  Future<List<MangaUpdateEntry>> recentUpdates({int days = 30, int offset = 0, int limit = 60}) async {
    if (refreshing case final pending?) return pending.future;
    return updates.skip(offset).take(limit).toList();
  }

  @override
  Future<List<MangaHistoryRecord>> history({String query = '', int offset = 0, int limit = 100}) async => [
    MangaHistoryRecord(
      chapterId: 9, mangaId: 7, title: _title, chapterName: '第 9 话',
      readAt: _instant, readDuration: 5000, lastPageRead: 119,
    ),
  ];

  @override
  Future<MangaLibraryPreferences> preferences() async => MangaLibraryPreferences(downloadedOnly: downloadedOnly);

  @override
  Future<MangaRecord> manga(int mangaId) async => MangaRecord(
    id: mangaId,
    data: BackupManga(source: const MihonSourceId(99), url: 'book', title: _title),
    remoteInstanceId: 'sample',
    downloadedOnly: downloadedOnly,
    resume: const MangaResume(chapterId: 11, chapterName: '第 11 话', chapterNumber: 11, restart: true),
  );

  @override
  Future<Set<int>> offlineChapterIds(int mangaId) async {
    checkedBooks.add(mangaId);
    if (checking case final check?) return check.future;
    return Set.of(available);
  }

  @override
  Future<MangaReaderPreferences> readerPreferences() async => const MangaReaderPreferences();

  @override
  Future<int> pruneCaches() async => 0;

  // 只核对入口交给阅读器的章节，等页面卸载后结束，不开文件和纹理。
  @override
  Future<MangaReaderChapterSession> openChapter(
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(sort: MangaChapterSort.number),
    bool prefetch = false,
    bool requireDownload = false,
    bool verifyIndexedDownload = false,
    bool incognito = false,
    Future<void>? cancel,
  }) async {
    opened.add(chapterId);
    await cancel;
    throw const MangaRemoteException('取消打开', code: MangaErrorCode.cancelled);
  }

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() {
    if (nextSnapshot case final stream?) {
      nextSnapshot = null;
      return stream;
    }
    if (failVerification && submissions.isNotEmpty) {
      failVerification = false;
      return Stream.error(StateError('无法回读队列'));
    }
    return Stream.value([
      for (final task in tasks.entries)
        MangaDownloadTask(
          chapterId: task.key, mangaId: task.key, instanceId: 'sample', title: _title,
          chapterName: '第 ${task.key} 话', updatedAt: DateTime.utc(2026), status: task.value,
        ),
    ]);
  }

  @override
  Future<void> deleteOfflineChapter(int chapterId) async => deleted.add(chapterId);

  @override
  Future<void> cancelDownload(int chapterId) async => cancelled.add(chapterId);

  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds, {void Function(Set<int>)? onAdded}) async {
    submissions.add(chapterIds.toSet());
    if (queueGate case final gate?) await gate.future;
    if (chapterIds.contains(rejected)) throw StateError('章节不可下载');
    final added = <int>{};
    for (final id in chapterIds) {
      if (available.contains(id)) continue;
      if (tasks[id] == null || tasks[id] == MangaDownloadStatus.cancelled) {
        tasks[id] = MangaDownloadStatus.queued;
        added.add(id);
      }
    }
    onAdded?.call(added);
    if (failAfterSubmit) throw StateError('调度失败');
  }
}

void mangaShelfFeedChecks() {
  group('更新与历史', () {
    late _FeedWorkspace workspace;
    late MangaTestRuntime runtime;

    setUp(() {
      workspace = _FeedWorkspace();
      runtime = MangaTestRuntime(MangaService(workspace: workspace, publisher: FakePublisher()));
      addTearDown(runtime.manga.dispose);
    });

    Future<void> open(WidgetTester tester, {
      bool history = false, Size size = const Size(411, 900), double scale = 1, bool incognito = false,
    }) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: history
            ? MangaHistoryView(service: runtime.manga, runtime: runtime, incognito: incognito, onSearch: () {})
            : MangaUpdatesPage(service: runtime.manga, runtime: runtime, incognito: incognito),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('M2 更新页重扫完成时若已锁屏，不在根浮层显示书库数量', (tester) async {
      final owner = Object();
      final service = runtime.manga
        ..mangaPinEnabled = true
        ..reportAccess(owner, unlocked: true);
      await open(tester);
      for (final (locked, failed) in [(true, false), (true, true), (false, false)]) {
        await tester.tap(find.byTooltip('重扫本地文件'));
        await tester.pump();
        expect(workspace.scan?.isCompleted, isFalse);
        if (locked) service.reportAccess(owner, unlocked: false);
        if (failed) {
          workspace.scan!.completeError(StateError('重扫失败'));
        } else {
          workspace.scan!.complete(const MangaImportResult(mangaCount: 27, chapterCount: 345));
        }
        await tester.pumpAndSettle();
        expect(find.text('共 27 本，345 章'), locked ? findsNothing : findsOneWidget);
        expect(find.text('重扫本地文件失败'), findsNothing);
        service.reportAccess(owner, unlocked: true);
      }
    });

    Future<void> completeInBackground(WidgetTester tester, VoidCallback complete) async {
      final change = tester.binding.handleAppLifecycleStateChanged;
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.hidden);
      change(AppLifecycleState.paused);
      try {
        complete();
        await tester.pump();
      } finally {
        change(AppLifecycleState.hidden);
        change(AppLifecycleState.inactive);
        change(AppLifecycleState.resumed);
      }
    }

    for (final failed in [false, true]) {
      testWidgets('M2 无 PIN 退后台时不显示更新页重扫${failed ? '失败' : '成功'}提示', (tester) async {
        await open(tester);
        await tester.tap(find.byTooltip('重扫本地文件'));
        await tester.pump();
        await completeInBackground(tester, () {
          if (failed) {
            workspace.scan!.completeError(StateError('扫描失败'));
          } else {
            workspace.scan!.complete(const MangaImportResult(mangaCount: 27, chapterCount: 345));
          }
        });
        await tester.pumpAndSettle();
        expect(find.text('共 27 本，345 章'), findsNothing);
        expect(find.text('重扫本地文件失败'), findsNothing);
      });
    }

    for (final delete in [false, true]) {
      final action = delete ? '删除' : '取消下载';
      for (final phase in ['未替换', '等待', '失败', '成功']) {
        testWidgets('#11 更新行$action确认时列表$phase，仅发起时的代次可写入', (tester) async {
          workspace.updates.add(_update(1, offline: delete));
          if (!delete) workspace.tasks[1] = MangaDownloadStatus.queued;
          await open(tester);
          final button = tester.element(find.byType(MangaChapterDownloadButton));
          await tester.tap(find.byTooltip(delete ? '已离线' : '取消下载'));
          await tester.pumpAndSettle();
          if (delete) {
            await tester.tap(find.text('删除离线'));
            await tester.pumpAndSettle();
          }
          expect(find.text(delete ? '删除离线章节？' : '取消下载？'), findsOneWidget);
          if (phase == '未替换') {
            await tester.tap(find.text(action));
            await tester.pumpAndSettle();
            expect(workspace.deleted, delete ? [1] : isEmpty);
            expect(workspace.cancelled, delete ? isEmpty : [1]);
            return;
          }
          final refresh = workspace.refreshing = Completer<List<MangaUpdateEntry>>();
          runtime.manga.refresh();
          await tester.pump();
          if (phase == '失败') refresh.completeError(StateError('回读失败'));
          if (phase == '成功') refresh.complete(workspace.updates);
          if (phase == '等待') {
            await tester.pump(const Duration(milliseconds: 200));
          } else {
            await tester.pumpAndSettle();
          }
          expect(tester.element(find.byType(MangaChapterDownloadButton)), same(button));
          await tester.tap(find.text(action));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          if (!refresh.isCompleted) refresh.complete(workspace.updates);
          await tester.pumpAndSettle();
          expect(workspace.deleted, isEmpty);
          expect(workspace.cancelled, isEmpty);
          expect(tester.takeException(), isNull);
        });
      }
    }

    Future<void> openReader(WidgetTester tester, {required bool restart}) async {
      await tester.tap(find.text(_title));
      // 先等异步核对和新路由首帧，模拟开章会一直等到页面取消，不能等动画停稳。
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(workspace.opened, [11]);
      expect(tester.widget<MangaReaderPage>(find.byType(MangaReaderPage)).restart, restart);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }

    for (final history in [false, true]) {
      testWidgets('M5 ${history ? '历史续读' : '更新列表'}按最新离线索引决定是否打开目标章', (tester) async {
        workspace.updates.add(_update(11, book: 7, offline: true));
        workspace.available.add(9);
        await open(tester, history: history);
        workspace.downloadedOnly = true;
        await tester.tap(history ? find.text(_title) : find.text('第 11 话'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(MangaReaderPage, skipOffstage: false), findsNothing);
        expect(workspace.opened, isEmpty);
        expect(workspace.checkedBooks, [7]);
        expect(find.text(history ? '暂无可读的离线章节' : '本章尚未下载'), findsOneWidget);

        workspace.available.add(11);
        await openReader(tester, restart: history);
      });

      testWidgets('#11 M5 ${history ? '历史' : '更新'}回读列表后丢弃上一轮离线核对结果', (tester) async {
        workspace.updates.add(_update(11, book: 7));
        workspace.downloadedOnly = true;
        final check = workspace.checking = Completer<Set<int>>();
        await open(tester, history: history);
        await tester.tap(find.text(_title));
        await tester.pump();
        expect(workspace.checkedBooks, [7]);
        runtime.manga.refresh();
        await tester.pump();
        await tester.pump();
        check.complete({11});
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(MangaReaderPage, skipOffstage: false), findsNothing);
        expect(workspace.opened, isEmpty);
        expect(find.text(_title), findsOneWidget);
      });

      for (final result in ['成功', '缺章', '失败']) {
        testWidgets('M01 ${history ? '历史' : '更新'}无 PIN 后台核对离线章$result，不开阅读器也不插入根浮层提示', (tester) async {
          workspace.updates.add(_update(11, book: 7, offline: true));
          workspace.downloadedOnly = true;
          final check = workspace.checking = Completer<Set<int>>();
          await open(tester, history: history);
          expect(runtime.manga.mangaPinEnabled, isFalse);
          await tester.tap(history ? find.text(_title) : find.text('第 11 话'));
          await tester.pump();
          expect(workspace.checkedBooks, [7]);
          await completeInBackground(tester, () {
            if (result == '失败') {
              check.completeError(StateError('离线核对失败'));
            } else {
              check.complete({if (result == '成功') 11});
            }
          });
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          expect(find.byType(MangaReaderPage, skipOffstage: false), findsNothing);
          expect(workspace.opened, isEmpty);
          expect(find.byType(CampusOverlayGlass, skipOffstage: false), findsNothing);
          expect(find.text(_title), findsOneWidget);
        });
      }
    }

    for (final local in [false, true]) {
      testWidgets('M5 ${local ? '仅限已下载的本地漫画' : '联网的远端漫画'}从更新进入时不要求离线索引', (tester) async {
        workspace.updates.add(_update(11, book: 7, local: local));
        workspace.downloadedOnly = local;
        await open(tester);
        await openReader(tester, restart: false);
        expect(workspace.checkedBooks, isEmpty);
      });
    }

    Future<void> selectDownloads(WidgetTester tester) async {
      await tester.longPress(find.text('第 1 话'));
      await tester.pumpAndSettle();
      if (workspace.updates.length > 1) {
        await tester.tap(find.byTooltip('全选'));
        await tester.pumpAndSettle();
      }
    }

    // [人工决策-2026-12-29 21:46:00] 不可下载时保留五格，禁用第一格，避免误触相邻操作。
    void expectDownload(WidgetTester tester, {required bool enabled}) {
      final actions = tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).actions;
      expect(actions, hasLength(5));
      expect(actions.first.label, '下载');
      expect(actions.first.onTap, enabled ? isNotNull : isNull);
      expect(find.text('下载'), findsOneWidget);
    }

    Future<void> download(WidgetTester tester) async {
      await selectDownloads(tester);
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();
    }

    testWidgets('#11 更新多选回读时保留展开分组，回读失败时禁用批量操作', (tester) async {
      workspace.updates.addAll([_update(2, book: 7), _update(1, book: 7)]);
      await open(tester);
      await tester.tap(find.byTooltip('展开'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('第 1 话'));
      await tester.pumpAndSettle();
      final refresh = workspace.refreshing = Completer<List<MangaUpdateEntry>>();
      runtime.manga.refresh();
      for (final failed in [false, true]) {
        if (failed) refresh.completeError(StateError('回读失败'));
        await tester.pump();
        await tester.pump();
        expect(find.text('第 1 话'), findsOneWidget);
        await tester.tapAt(tester.getCenter(find.text('下载')));
        await tester.pump();
        expect(workspace.submissions, isEmpty);
        expect(find.text('已选 1 章'), findsOneWidget);
      }
      workspace.refreshing = null;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();
      expect(workspace.submissions.single, {1});
    });

    testWidgets('M8 更新多选跳过旧任务与已离线章，已取消可重下，重复提交无新增', (tester) async {
      workspace.updates.addAll([for (var id = 1; id <= 6; id++) _update(id)]);
      workspace.tasks.addAll({
        1: MangaDownloadStatus.failed,
        2: MangaDownloadStatus.paused,
        3: MangaDownloadStatus.authRequired,
        4: MangaDownloadStatus.cancelled,
      });
      await open(tester);
      // 下载后清理了队列终态，仍有离线索引，队列不会重新接收。
      workspace.available.add(6);
      await download(tester);
      expect(workspace.submissions.single, {4, 5, 6});
      expect(workspace.tasks[4], MangaDownloadStatus.queued);
      expect(workspace.tasks[5], MangaDownloadStatus.queued);
      expect(find.text('已将 2 章加入下载队列'), findsOneWidget);
      await download(tester);
      expect(find.text('没有新增下载任务'), findsOneWidget);
    });

    testWidgets('M8 入队后回读失败，保留提交事实且不重放写入', (tester) async {
      workspace.updates.add(_update(1));
      workspace.failVerification = true;
      await open(tester);
      await download(tester);
      expect(workspace.submissions, hasLength(1));
      expect(find.text('已提交，新增数量请查看下载队列'), findsOneWidget);
      expect(find.text('已将 1 章加入下载队列'), findsNothing);
    });

    testWidgets('M8 入队后调度抛错，核对已入队数量且不重放写入', (tester) async {
      workspace.updates.add(_update(1));
      workspace.failAfterSubmit = true;
      await open(tester);
      await download(tester);
      expect(workspace.submissions, hasLength(1));
      expect(find.text('新增 1 章，调度异常请查看下载队列'), findsOneWidget);
    });

    for (final failed in [false, true]) {
      testWidgets('M8 单章先于批次写入，不冒领并发新增，批次${failed ? '失败仅保留未入队章' : '成功只计自身新增'}', (tester) async {
        workspace.updates.addAll([_update(1), _update(2)]);
        await open(tester);
        await selectDownloads(tester);
        final gate = workspace.queueGate = Completer<void>();
        if (failed) workspace.rejected = 2;
        final single = workspace.enqueueDownloads([1]);
        await tester.tap(find.text('下载'));
        await tester.pump();
        expect(workspace.submissions, [{1}, {1, 2}]);
        expect(workspace.tasks, isEmpty);
        gate.complete();
        await single;
        await tester.pumpAndSettle();
        expect(find.text('新增 1 章，调度异常请查看下载队列'), findsNothing);
        if (failed) {
          expect(find.text('已选 1 章'), findsOneWidget);
          expect(find.text('操作失败，请重试'), findsOneWidget);
          expect(workspace.tasks.keys, [1]);
          workspace.rejected = null;
          await tester.tap(find.text('下载'));
          await tester.pumpAndSettle();
          expect(workspace.submissions.last, {2});
        }
        expect(find.text('已将 1 章加入下载队列'), findsOneWidget);
        expect(find.text('已将 2 章加入下载队列'), findsNothing);
        expect(workspace.tasks.keys, [1, 2]);
      });
    }

    testWidgets('M8 收到首帧后退订超时，三秒解除忙态，迟到退订不触发写入', (tester) async {
      workspace.updates.add(_update(1));
      await open(tester);
      await selectDownloads(tester);
      final cancel = Completer<void>();
      var cancelling = false;
      final snapshots = StreamController<List<MangaDownloadTask>>(onCancel: () {
        cancelling = true;
        return cancel.future;
      });
      workspace.nextSnapshot = snapshots.stream;
      await tester.tap(find.text('下载'));
      await tester.pump();
      snapshots.add(const []);
      await tester.pump();
      expect(cancelling, isTrue);
      await tester.pump(const Duration(milliseconds: 2900));
      expect(find.text('操作失败，请重试'), findsNothing);
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(find.text('操作失败，请重试'), findsOneWidget);
      expect(find.text('已选 1 章'), findsOneWidget);
      expect(workspace.submissions, isEmpty);
      cancel.complete();
      unawaited(snapshots.close());
      await tester.pumpAndSettle();
      expect(snapshots.isClosed, isTrue);
      expect(workspace.submissions, isEmpty);
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();
      expect(workspace.submissions.single, {1});
    });

    testWidgets('M8 提交失败且核对失败，保留结果未知的章节且不重放', (tester) async {
      workspace.updates.add(_update(1));
      workspace.rejected = 1;
      workspace.failVerification = true;
      await open(tester);
      await download(tester);
      expect(find.text('提交结果未知，请查看下载队列'), findsOneWidget);
      expect(find.text('已选 1 章'), findsOneWidget);
      expect(workspace.submissions.single, {1});
      expect(workspace.tasks, isEmpty);
    });

    testWidgets('M8 批次等待写入时另一已选章读后删除，回读后保留该章供下次提交', (tester) async {
      workspace.updates.addAll([_update(1, offline: true), _update(2)]);
      await open(tester);
      await selectDownloads(tester);
      final gate = workspace.queueGate = Completer<void>();
      await tester.tap(find.text('下载'));
      await tester.pump();
      expect(workspace.submissions.single, {2});
      workspace.updates[0] = _update(1);
      runtime.manga.refresh();
      await tester.pump();
      await tester.pump();
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('已选 1 章'), findsOneWidget);
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();
      expect(workspace.submissions, [{2}, {1}]);
    });

    for (final failed in [false, true]) {
      testWidgets('M05 入队先完成，列表回读${failed ? '失败再重试' : '随后完成'}后只补交读后删除的已选章', (tester) async {
        workspace.updates.addAll([_update(1, offline: true), _update(2)]);
        await open(tester);
        await selectDownloads(tester);
        final gate = workspace.queueGate = Completer<void>();
        await tester.tap(find.text('下载'));
        await tester.pump();
        expect(workspace.submissions.single, {2});

        workspace.updates[0] = _update(1);
        final refresh = workspace.refreshing = Completer<List<MangaUpdateEntry>>();
        runtime.manga.refresh();
        await tester.pump();
        gate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        expect(workspace.tasks.keys, [2]);
        expect(find.text('已将 1 章加入下载队列'), findsOneWidget);
        expect(find.text('已选 1 章'), findsOneWidget);
        expectDownload(tester, enabled: false);

        if (failed) {
          refresh.completeError(StateError('列表回读失败'));
          await tester.pumpAndSettle();
          expect(find.text('已选 1 章'), findsOneWidget);
          expectDownload(tester, enabled: false);
          workspace.refreshing = null;
          await tester.tap(find.text('重试'));
        } else {
          refresh.complete(workspace.updates);
        }
        await tester.pumpAndSettle();
        expect(find.text('已选 1 章'), findsOneWidget);
        expect(workspace.submissions.single, {2});
        await tester.tap(find.text('下载'));
        await tester.pumpAndSettle();
        expect(workspace.submissions, [{2}, {1}]);
        expect(find.byTooltip('检查更新'), findsOneWidget);
      });
    }

    testWidgets('M8 折叠的已选章读后删除，回读恢复下载资格，其他章转离线后不再提交', (tester) async {
      workspace.updates.addAll([_update(2, book: 7), _update(1, book: 7, offline: true)]);
      await open(tester);
      await tester.tap(find.byTooltip('展开'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('第 1 话'));
      await tester.pumpAndSettle();
      expectDownload(tester, enabled: false);
      await tester.tap(find.byTooltip('收起'));
      await tester.pumpAndSettle();
      expect(find.text('第 1 话'), findsNothing);
      workspace.updates[1] = _update(1, book: 7);
      runtime.manga.refresh();
      await tester.pumpAndSettle();
      expectDownload(tester, enabled: true);
      expect(find.text('已选1/2章'), findsOneWidget);
      await tester.tap(find.byWidgetPredicate((w) => w is Semantics && w.properties.label == '切换选择$_title'));
      await tester.pumpAndSettle();
      workspace.updates[0] = _update(2, book: 7, offline: true);
      runtime.manga.refresh();
      await tester.pumpAndSettle();
      expect(find.text('已选 2 章'), findsOneWidget);
      expect(find.text('第 1 话'), findsNothing);
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();
      expect(workspace.submissions.single, {1});
    });

    for (final size in const [
      Size(320, 720), Size(360, 730), Size(390, 844), Size(411, 870),
      Size(600, 900), Size(720, 1024), Size(720, 320),
    ]) {
      for (final scale in [1.0, 1.3, 2.0]) {
        testWidgets('更新和历史的封面及行内按钮互不重叠 $size × $scale', (tester) async {
          workspace.updates.addAll([_update(11, book: 7), _update(10, book: 7)]);
          for (final history in [false, true]) {
            await open(tester, history: history, size: size, scale: scale, incognito: true);
            expect(tester.takeException(), isNull);
            expect(scanTexts(tester).where((issue) => issue.kind.contains('clip') || issue.kind == 'truncate'), isEmpty);
            final controls = [
              find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '返回'),
              find.byWidgetPredicate((w) => w is Semantics && w.properties.label == '查看$_title详情'),
              if (history) ...[
                find.byTooltip('搜索历史'),
                find.byTooltip('历史操作'),
                find.byKey(const ValueKey('manga-history-tail-7')),
              ] else ...[
                find.byTooltip('检查更新'),
                find.byTooltip('筛选'),
                find.byTooltip('更新操作'),
                find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '展开'),
              ],
            ];
            final bounds = <Rect>[];
            for (final target in controls) {
              final rect = tester.getRect(target);
              expect(rect.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension));
              expect(rect.intersect(Offset.zero & size), rect);
              expect(bounds.any(rect.overlaps), isFalse);
              expect(rect.overlaps(tester.getRect(find.text(_title))), isFalse);
              bounds.add(rect);
            }
            if (!history) {
              await tester.tap(find.byTooltip('展开'));
              await tester.pumpAndSettle();
              final chapters = find.byType(MangaChapterDownloadButton);
              expect(chapters, findsNWidgets(2));
              for (var index = 0; index < 2; index++) {
                final rect = tester.getRect(chapters.at(index));
                expect(rect.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension));
                expect(bounds.any(rect.overlaps), isFalse);
                expect(rect.overlaps(tester.getRect(find.text('第 ${11 - index} 话'))), isFalse);
                bounds.add(rect);
              }
            }
          }
        });
      }
    }
  });
}
