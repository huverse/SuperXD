import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_view.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

const _source = '星图合成书库珍藏版';
const _longTitle = '沿着星轨去寻找沉睡已久的夏日列车';
final _retryAt = DateTime.utc(2030, 1, 2, 3, 4, 5);

MangaMigrationRecord _record(int id, {String? title}) => MangaMigrationRecord(
  migrationId: id,
  originalId: 2 * id,
  targetId: 2 * id + 1,
  title: title ?? '星图 $id',
  fromSource: '本地',
  toSource: '星图书库',
  migratedAt: 1000,
);

class _Workspace extends Fake implements MangaWorkspacePort {
  List<MangaSourceGroup> groups = const [MangaSourceGroup(sourceId: MihonSourceId.local, name: '本地', count: 1)];
  List<MangaMigrationRecord> records = [_record(42)];
  Completer<List<MangaMigrationRecord>>? pending;
  bool failRead = false;
  int historyReads = 0;
  final undone = <int>[];
  final targets = <String?>[];
  MangaErrorCode? searchError;

  @override
  Future<List<MangaSourceGroup>> librarySources() async => groups;

  @override
  Future<List<MangaMigrationRecord>> migrationHistory() async {
    historyReads++;
    if (failRead) throw StateError('合成读取失败');
    if (pending case final gate?) return gate.future;
    return records;
  }

  @override
  Future<int> rollbackMigration(int migrationId) async {
    undone.add(migrationId);
    return 0;
  }

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => const [
    MangaSourceDescriptor(name: '星图书库', instanceId: 'js_99', kind: MangaRuntimeKind.javascript, sourceId: MihonSourceId(99)),
  ];

  @override
  Future<List<MangaMigrationCandidate>> findMigrationCandidates(int mangaId, {String? instanceId}) async {
    targets.add(instanceId);
    if (searchError case final error?) {
      throw MangaRemoteException(
        '合成搜索失败',
        code: error,
        retryAt: error == MangaErrorCode.rateLimited ? _retryAt : null,
      );
    }
    return const [];
  }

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
  }) async => const [MangaLibraryEntry(id: 7, title: _longTitle)];
}

void main() {
  late _Workspace workspace;
  late MangaTestRuntime runtime;
  late ScrollController controller;

  setUp(() {
    workspace = _Workspace();
    runtime = MangaTestRuntime(MangaService(workspace: workspace, publisher: FakePublisher()));
    controller = ScrollController();
    addTearDown(runtime.manga.dispose);
    addTearDown(controller.dispose);
  });

  Future<void> open(WidgetTester tester, {double scale = 1}) async {
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: MangaMigrationView(runtime: runtime, service: runtime.manga, controller: controller),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets('撤销后回读保留旧列表和滚动位置，旧记录不可再次确认，回读结束可操作新记录', (tester) async {
    workspace.records = List.generate(10, (index) => _record(42 - index));
    await open(tester);
    controller.jumpTo(120);
    await tester.pumpAndSettle();
    final scroll = controller.position;
    final pending = workspace.pending = Completer<List<MangaMigrationRecord>>();
    final undo = find.descendant(of: find.byKey(const ValueKey(40)), matching: find.text('撤销'));
    await tester.tap(undo);
    await tester.pumpAndSettle();
    await tap(tester, '确认撤销');
    expect(workspace.undone, [40]);
    expect(find.text('星图 40'), findsOneWidget);
    expect(find.byType(CampusLoading), findsNothing);
    expect(controller.position, same(scroll));
    expect(controller.offset, 120);
    expect(undo.hitTestable(), findsNothing);
    expect(Focus.of(tester.element(undo)).canRequestFocus, isFalse);
    await tester.tapAt(tester.getCenter(undo));
    await tester.pumpAndSettle();
    expect(find.text('撤销迁移？'), findsNothing);
    expect(workspace.undone, [40]);

    pending.complete(workspace.records.where((record) => record.migrationId != 40).toList());
    await tester.pumpAndSettle();
    expect(undo, findsNothing);
    expect(controller.position, same(scroll));
    final next = find.descendant(of: find.byKey(const ValueKey(39)), matching: find.text('撤销'));
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('撤销迁移？'), findsOneWidget);
    await tap(tester, '取消');
  });

  testWidgets('撤销确认期间迁移记录刷新，不按旧记录写入', (tester) async {
    await open(tester);
    await tap(tester, '撤销');
    workspace.records = [_record(43)];
    runtime.manga.refresh();
    await tester.pumpAndSettle();
    await tap(tester, '确认撤销');
    expect(workspace.undone, isEmpty);
    expect(find.text('迁移记录已刷新，请重新确认'), findsOneWidget);
    expect(find.text('星图 43'), findsOneWidget);
  });

  testWidgets('迁移记录首次加载失败，重试等待期间不显示旧错误与重试按钮', (tester) async {
    workspace.failRead = true;
    await open(tester);
    expect(find.text('读取迁移记录失败'), findsOneWidget);
    workspace.failRead = false;
    final pending = workspace.pending = Completer<List<MangaMigrationRecord>>();
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(find.byType(CampusLoading), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    pending.complete(workspace.records);
    await tester.pumpAndSettle();
    expect(find.text('星图 42'), findsOneWidget);
  });

  testWidgets('一帧内连续刷新，旧请求失败不泄漏异常，当前请求失败仍展示重试', (tester) async {
    await open(tester);
    workspace.failRead = true;
    runtime.manga.refresh();
    runtime.manga.refresh();
    // 在 FutureBuilder 订阅前让两次读取都完成。
    await tester.idle();
    expect(workspace.historyReads, 3);
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(find.text('读取迁移记录失败'), findsOneWidget);
    workspace.failRead = false;
    workspace.records = [_record(43)];
    await tap(tester, '重试');
    expect(find.text('星图 43'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('只剩迁移记录时直接展示可撤销的历史，记录也为空才展示整页空态', (tester) async {
    workspace.groups = const [];
    await open(tester);
    expect(find.text('撤销').hitTestable(), findsOneWidget);
    expect(find.text('还没有可迁移的漫画'), findsNothing);
    workspace.records = const [];
    runtime.manga.refresh();
    await tester.pumpAndSettle();
    expect(find.text('最近迁移'), findsNothing);
    expect(find.text('还没有可迁移的漫画'), findsOneWidget);
  });

  testWidgets('指定迁移目标按书名搜索，超时、验证和限流截止时间与正常空结果分开', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaMigrationPage(
        detailBuilder: MangaDetailPage.new,
        runtime: runtime,
        service: runtime.manga,
        book: MangaRecord(id: 7, data: BackupManga(source: MihonSourceId.local, url: '/book', title: '星图')),
      ),
    ));
    await tester.pumpAndSettle();
    await tap(tester, '全部可用图源');
    await tap(tester, '星图书库');
    for (final (code, message) in [
      (MangaErrorCode.timeout, '连接超时，请重试'),
      (MangaErrorCode.challengeRequired, '图源要求额外验证'),
      (MangaErrorCode.rateLimited, mangaRetryMessage(_retryAt)),
    ]) {
      workspace.searchError = code;
      await tap(tester, '按书名搜索');
      expect(find.text(message), findsOneWidget);
      expect(find.text('未找到候选书目'), findsNothing);
      await tap(tester, message);
    }
    workspace.searchError = null;
    await tap(tester, '按书名搜索');
    expect(find.text('未找到候选书目'), findsOneWidget);
    expect(workspace.targets, List.filled(4, 'js_99'));
  });

  testWidgets('迁移列表按宽度与字号折行，图源、藏书量、长标题和选书弹层不省略', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    workspace.groups = const [MangaSourceGroup(sourceId: MihonSourceId.local, name: _source, count: 1234567)];
    workspace.records = [_record(42, title: _longTitle)];
    for (final width in mangaLayoutWidths) {
      for (final scale in mangaLayoutScales) {
        final reason = '${width}dp × $scale';
        tester.view.physicalSize = Size(width, 640);
        await open(tester, scale: scale);
        expect(find.text('1234567 本'), findsOneWidget);
        expect(find.text(_longTitle), findsOneWidget);
        tester.checkMangaLayout('图源 $reason');
        await tester.checkMangaTarget(find.ancestor(of: find.text('撤销'), matching: find.bySubtype<ButtonStyleButton>()));
        tester.checkMangaLayout('撤销 $reason');
        await tester.checkMangaTarget(find.ancestor(of: find.text(_source), matching: find.byType(InkWell)));
        await tap(tester, _source);
        expect(find.text('选择漫画'), findsOneWidget);
        final row = find.byKey(const ValueKey(7));
        expect(find.descendant(of: row, matching: find.text(_longTitle)), findsOneWidget);
        tester.checkMangaLayout('选书弹层 $reason');
        await tester.checkMangaTarget(find.descendant(of: row, matching: find.byType(InkWell)));
        tester.checkMangaLayout('选书 $reason');
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
        expect(find.text('选择漫画'), findsNothing);
      }
    }
  });
}
