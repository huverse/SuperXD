import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_view.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

const _source = MangaSourceDescriptor(
  name: '远端甲', instanceId: 'js_99', sourceId: MihonSourceId(99), kind: MangaRuntimeKind.javascript,
);
const _slow = MangaSourceDescriptor(
  name: '远端乙', instanceId: 'js_98', sourceId: MihonSourceId(98), kind: MangaRuntimeKind.javascript,
);
const _item = MangaRemoteMangaItem(id: 'book', title: '搜索标题', chapterCount: 7);
const _candidate = MangaMigrationCandidate(source: _source, item: _item, score: .4);
const _receipt = MangaMigrationResult(migrationId: 23, originalId: 7, targetId: 9);

class _Workspace extends Fake implements MangaWorkspacePort, MangaMigrationSessionPort, MangaMigrationContinuationPort {
  bool waitForStop = false, stopped = false, conflict = true;
  final requests = <(String?, String?)>[];
  int previews = 0, checks = 0;
  final undo = <int>[];
  MangaMigrationResult? checkedResult;
  final commits = <MangaMigrationOptions>[];
  MangaErrorCode? failure;
  bool partialFailure = false;
  bool more = false, unknownUndo = false;
  final continuations = <String?>[];
  final records = <MangaMigrationRecord>[];
  MangaMigrationDiff? preview;
  bool Function()? current;
  Completer<void>? waiting;
  final confirmed = Completer<void>();

  @override
  Future<MangaRecord> manga(int mangaId) async => MangaRecord(
    id: mangaId,
    data: BackupManga(source: _source.sourceId, url: 'book', title: '迁移后的目标'),
  );

  @override
  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {int offset = 0, int limit = 100, MangaChapterFilter filter = const MangaChapterFilter()}
  ) async => const [];

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => [_source, _slow];

  @override
  Future<List<MangaSourceGroup>> librarySources() async => [];

  @override
  Future<List<MangaMigrationRecord>> migrationHistory() async => List.of(records);

  @override
  Future<List<MangaMigrationCandidate>> searchMigration(
    int mangaId, {
    String? instanceId,
    String? query,
    Future<void>? cancel,
    void Function(MangaAggregateSearchHit hit, List<MangaMigrationCandidate> candidates)? onResult,
  }) async {
    requests.add((instanceId, query));
    final candidates = [if (instanceId != _slow.instanceId) _candidate];
    if (candidates.isNotEmpty) {
      onResult?.call(MangaAggregateSearchHit(source: _source, items: [_item], nextCursor: more ? 'page2' : null),
          candidates);
    }
    if (waitForStop) {
      await cancel!;
      stopped = true;
      return [];
    }
    onResult?.call(MangaAggregateSearchHit(
      source: _slow, error: partialFailure ? MangaErrorCode.timeout : null,
    ), candidates);
    return candidates;
  }

  @override
  Future<MangaMigrationCandidatePage> continueMigrationSearch(
    MangaAggregateSearchHit hit, {Future<void>? cancel}
  ) async {
    continuations.add(hit.nextCursor);
    const item = MangaRemoteMangaItem(id: 'next', title: '续页候选');
    return (
      hit: const MangaAggregateSearchHit(source: _source, items: [item]),
      candidates: const [MangaMigrationCandidate(item: item, source: _source, score: .5)],
    );
  }

  @override
  Future<MangaMigrationDiff> previewMigration(
    int mangaId, MangaMigrationCandidate candidate, {Future<void>? cancel, MangaChallengeSession? session, bool Function()? authorized}
  ) async {
    current = authorized;
    expect(candidate, _candidate);
    return preview = MangaMigrationDiff(
      originalId: 7, targetId: 9, titleSimilarity: .4, score: .4, chapterCountDelta: -2,
      matches: const [
        MangaMigrationChapterMatch(
          originalChapterId: 101, targetChapterId: 201, number: 1, originalName: '出发', targetName: '旅程',
        ),
      ],
      reasons: const ['章号均已核实'],
      verifiedTitle: '详情标题', author: '合成工作室', chapterCount: 7, originalChapterCount: 9,
      unmatchedCount: 6, duplicateNumberCount: 2, previewSnapshotRevision: 'rev-${++previews}',
      progressCount: 1, newCategoryCount: 2, newTrackerCount: 1, retainedTrackerCount: 1,
      hasOriginalNotes: true, hasExistingNotes: conflict, hasOriginalCustomCover: true, hasExistingCustomCover: conflict,
    );
  }

  @override
  Future<MangaMigrationResult> executeMigration(MangaMigrationDiff diff, MangaMigrationOptions options) async {
    expect(diff, same(preview));
    if (waiting != null) {
      confirmed.complete();
      await waiting!.future;
      if (!current!()) throw const MangaRemoteException('授权已失效', code: MangaErrorCode.conflict);
    }
    commits.add(options);
    if (failure case final code?) throw MangaRemoteException('合成异常', code: code);
    return _receipt;
  }

  @override
  Future<MangaMigrationResult?> checkMigrationResult(MangaMigrationDiff diff) async {
    checks++;
    expect(diff, same(preview));
    return checkedResult;
  }

  @override
  Future<int> rollbackMigration(int migrationId) async {
    undo.add(migrationId);
    if (unknownUndo) throw const MangaRemoteException('合成中断', code: MangaErrorCode.writeUnknown);
    return 0;
  }
}

void main() {
  late _Workspace workspace;
  late MangaService service;

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label);
    if (target.hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
    }
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, {double scale = 1.3, double width = 360}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    workspace = _Workspace();
    service = MangaService(workspace: workspace, publisher: FakePublisher())
      ..reportAccess(workspace, unlocked: true);
    addTearDown(service.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 860);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!,
      ),
      home: Builder(builder: (context) => Scaffold(body: Center(child: TextButton(
        onPressed: () => Navigator.pushNamed(context, '/migration'), child: const Text('选书'),
      )))),
      routes: {
        '/migration': (_) => MangaMigrationPage(
          detailBuilder: MangaDetailPage.new,
          runtime: MangaTestRuntime(service), service: service, incognito: true,
          book: MangaRecord(
            id: 7,
            data: BackupManga(source: MihonSourceId.local, title: '原书标题', url: '/original', favorite: true),
          ),
        ),
      },
    ));
    await tap(tester, '选书');
  }

  Future<void> compare(WidgetTester tester) async {
    await tap(tester, '按书名搜索');
    expect(tester.getSize(find.byType(MangaRemoteCover)), const Size(40, 60));
    expect(find.text('7章'), findsOneWidget);
    await tap(tester, '搜索标题');
    expect(find.text('详情标题'), findsOneWidget);
    expect(find.text('目标书名与搜索结果不同'), findsOneWidget);
    expect(find.text('搜索时为《搜索标题》，实际为《详情标题》'), findsOneWidget);
    expect(find.text('可能是不同作品，请核对书名与话号'), findsOneWidget);
    expect(find.byType(MangaMigrationWarning), findsOneWidget);
  }

  bool enabled(WidgetTester tester, String label) =>
      tester.widget<CampusSwitchTile>(find.widgetWithText(CampusSwitchTile, label)).value;

  testWidgets('历史行刷新后消失，仍可核对撤销结果且不会再次写入', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const record = MangaMigrationRecord(
      migrationId: 23, originalId: 7, targetId: 9, title: '详情标题', fromSource: '本地', toSource: '远端甲', migratedAt: 1,
    );
    workspace = _Workspace()
      ..records.add(record)
      ..unknownUndo = true;
    service = MangaService(workspace: workspace, publisher: FakePublisher())
      ..reportAccess(workspace, unlocked: true);
    addTearDown(service.dispose);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: MangaMigrationView(
        runtime: MangaTestRuntime(service), service: service, controller: controller,
      )),
    ));
    await tester.pumpAndSettle();
    await tap(tester, '撤销');
    await tap(tester, '确认撤销');
    workspace.records.clear();
    service.refresh();
    await tester.pumpAndSettle();
    expect(find.text('撤销'), findsNothing);
    await tap(tester, '核对结果');
    expect(workspace.undo, [23]);
    expect(find.text('还没有可迁移的漫画'), findsOneWidget);
  });

  testWidgets('按源继续查找使用已提交的游标，回到首批无需重搜', (tester) async {
    await open(tester);
    workspace.more = true;
    await tap(tester, '按书名搜索');
    await tester.enterText(find.byType(TextField), '未提交');
    await tap(tester, '继续查找 · 远端甲');
    expect(workspace.continuations, ['page2']);
    expect(find.text('续页候选'), findsOneWidget);
    expect(find.text('搜索标题'), findsNothing);
    await tap(tester, '回到首批');
    expect(workspace.requests, [(null, null)]);
    expect(find.text('搜索标题'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '未提交');
  });

  testWidgets('候选改词、停止保留快源结果，继续和失败重试仅查询缺失源', (tester) async {
    await open(tester);
    workspace.waitForStop = true;
    expect(tester.widget<TextField>(find.byType(TextField)).enableIMEPersonalizedLearning, isFalse);
    await tester.enterText(find.byType(TextField), '新检索词');
    await tap(tester, '按书名搜索');
    expect(find.text('已完成 1/2'), findsOneWidget);
    expect(workspace.requests, [(null, '新检索词')]);
    await tap(tester, '停止');
    expect(workspace.stopped, isTrue);
    expect(find.text('已停止 · 完成 1/2'), findsOneWidget);
    expect(find.text('搜索标题'), findsOneWidget);
    workspace.waitForStop = false;
    workspace.partialFailure = true;
    await tap(tester, '继续');
    expect(workspace.requests.last, ('js_98', '新检索词'));
    expect(find.text('连接超时，请重试'), findsOneWidget);
    expect(find.text('搜索标题'), findsOneWidget);
    workspace.partialFailure = false;
    await tap(tester, '重试');
    expect(workspace.requests.last, ('js_98', '新检索词'));
    expect(find.text('连接超时，请重试'), findsNothing);
    expect(find.text('搜索标题'), findsOneWidget);
  });

  testWidgets('目标书名三处一致，已有笔记与封面默认关闭，明确选择后逐项确认并支持立即撤销', (tester) async {
    await open(tester);
    await compare(tester);
    final covers = find.byType(MangaRemoteCover);
    expect(tester.getSize(covers.first), const Size(72, 108));
    expect(tester.getTopLeft(covers.first).dy, tester.getTopLeft(covers.at(1)).dy);
    expect(tester.getSize(covers.last), const Size(32, 48));
    expect(find.text('将覆盖'), findsNWidgets(2));
    expect(enabled(tester, '笔记'), isFalse);
    expect(enabled(tester, '自定义封面'), isFalse);
    expect(find.text('更新1章，跳过2章重号'), findsOneWidget);
    expect(find.text('新增2'), findsOneWidget);
    expect(find.text('新增1，保留1'), findsOneWidget);
    await tap(tester, '查看章节对应');
    expect(find.text('出发'), findsOneWidget);
    expect(find.text('旅程'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tap(tester, '笔记');
    await tap(tester, '自定义封面');
    final commit = find.widgetWithText(FilledButton, '迁移到此书');
    expect(tester.widget<FilledButton>(commit).style!.backgroundBuilder, campusDestructive.backgroundBuilder);
    await tap(tester, '迁移到此书');
    expect(find.textContaining('目标为「远端甲」的《详情标题》'), findsOneWidget);
    expect(find.textContaining('将覆盖目标书的笔记'), findsOneWidget);
    expect(find.textContaining('将覆盖目标书的自定义封面'), findsOneWidget);
    await tap(tester, '取消');
    expect(workspace.commits, isEmpty);
    await tap(tester, '迁移到此书');
    await tap(tester, '确认迁源');
    expect(workspace.commits.single.notes && workspace.commits.single.cover, isTrue);
    expect(find.text('已迁移到《详情标题》'), findsOneWidget);
    expect(find.text('打开目标书'), findsOneWidget);
    await tap(tester, '打开目标书');
    final target = tester.widget<MangaDetailPage>(find.byType(MangaDetailPage));
    expect(target.mangaId, _receipt.targetId);
    expect(target.service, same(service));
    expect(find.text('迁移后的目标'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('完成'), findsOneWidget);
    await tap(tester, '撤销');
    await tap(tester, '确认撤销');
    expect(workspace.undo, [23]);
    expect(find.text('选书'), findsOneWidget);
  });

  for (final (width, scale) in [(320.0, 1.0), (360.0, 1.6)]) {
    testWidgets('内容宽小于280或1.6倍字号时封面上下排列，重选不提交 $width × $scale', (tester) async {
      await open(tester, width: width, scale: scale);
      workspace.conflict = false;
      await compare(tester);
      final covers = find.byType(MangaRemoteCover);
      expect(tester.getTopLeft(covers.first).dy, lessThan(tester.getTopLeft(covers.last).dy));
      expect(find.byIcon(CampusIcons.arrowDown), findsOneWidget);
      expect(enabled(tester, '笔记'), isTrue);
      expect(enabled(tester, '自定义封面'), isTrue);
      await tap(tester, '重选');
      expect(find.text('搜索标题'), findsOneWidget);
      expect(workspace.commits, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('过期确认不会重交旧预览，重新预览时重置覆盖选择', (tester) async {
    await open(tester);
    workspace.failure = MangaErrorCode.conflict;
    await compare(tester);
    await tap(tester, '笔记');
    await tap(tester, '迁移到此书');
    await tap(tester, '确认迁源');
    expect(find.text('书目已变化'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '迁移到此书')).enabled, isFalse);
    expect(find.text('核对结果'), findsNothing);
    await tap(tester, '重新预览');
    expect(workspace.previews, 2);
    expect(workspace.commits, hasLength(1));
    expect(enabled(tester, '笔记'), isFalse);
  });

  testWidgets('已确认且正在排队时锁屏，解锁后旧授权持续失效，必须从候选重新预览', (tester) async {
    await open(tester);
    await compare(tester);
    workspace.waiting = Completer<void>();
    service.mangaPinEnabled = true;
    await tap(tester, '迁移到此书');
    await tester.tap(find.text('确认迁源'));
    await tester.until(() => workspace.confirmed.isCompleted, '等待提交进入队列');
    expect(workspace.current!(), isTrue);
    service.reportAccess(workspace, unlocked: false);
    service.reportAccess(workspace, unlocked: true);
    expect(workspace.current!(), isFalse);
    workspace.waiting!.complete();
    await tester.pumpAndSettle();
    expect(workspace.commits, isEmpty);
    expect(find.text('按书名搜索'), findsOneWidget);
    expect(find.text('迁移到此书'), findsNothing);
    await compare(tester);
    expect(workspace.current!(), isTrue);
  });

  testWidgets('确认期间锁定后旧预览作废，解锁也不执行旧操作', (tester) async {
    await open(tester);
    await compare(tester);
    await tap(tester, '迁移到此书');
    service.mangaPinEnabled = true;
    service.reportAccess(workspace, unlocked: false);
    await tester.pumpAndSettle();
    service.reportAccess(workspace, unlocked: true);
    await tap(tester, '确认迁源');
    expect(workspace.commits, isEmpty);
    expect(find.text('按书名搜索'), findsOneWidget);
  });

  for (final committed in [false, true]) {
    testWidgets('结果未知只查询本次回执，核实生效为 $committed', (tester) async {
      await open(tester);
      workspace.failure = MangaErrorCode.writeUnknown;
      workspace.checkedResult = committed ? _receipt : null;
      await compare(tester);
      await tap(tester, '迁移到此书');
      await tap(tester, '确认迁源');
      expect(workspace.commits.single.notes || workspace.commits.single.cover, isFalse);
      expect(find.text('迁移到此书'), findsNothing);
      expect(find.text('重选'), findsNothing);
      expect(find.text('重试'), findsNothing);
      await tap(tester, '核对结果');
      expect(workspace.checks, 1);
      expect(workspace.commits, hasLength(1));
      expect(find.text(committed ? '已迁移到《详情标题》' : '重新预览'), findsOneWidget);
    });
  }
}
