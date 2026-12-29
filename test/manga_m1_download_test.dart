import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'toolbox_test_support.dart';

class _Queue extends Fake implements MangaWorkspacePort, MangaDownloadReceiptPort, MangaChallengeBridgePort {
  final events = StreamController<List<MangaDownloadTask>>.broadcast();
  final retries = <int>[];
  final submitted = <int>[];
  final cancelled = <int>[];
  final instances = <String>[];
  final edited = <String>[];
  final saved = <String>[];
  bool editable = false;
  int loads = 0;
  Set<int>? receipt;
  bool scheduleFailed = false;
  Completer<void>? pending;

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => events.stream;

  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds, {void Function(Set<int>)? onAdded}) async {
    submitted.addAll(chapterIds);
    await pending?.future;
    if (receipt case final ids?) onAdded?.call(ids);
    if (scheduleFailed) throw StateError('调度异常');
  }

  @override
  Future<void> cancelDownload(int chapterId) async => cancelled.add(chapterId);

  @override
  Future<void> retryDownload(int chapterId) async => retries.add(chapterId);

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => const [
    MangaSourceDescriptor(
      instanceId: 'first', sourceId: MihonSourceId(71), kind: MangaRuntimeKind.https, name: '合成书库甲',
    ),
    MangaSourceDescriptor(
      instanceId: 'second', sourceId: MihonSourceId(71), kind: MangaRuntimeKind.https, name: '合成书库乙',
    ),
  ];

  @override
  Future<MangaRemoteServerConfig?> editRemoteServer(String instanceId) async {
    edited.add(instanceId);
    if (!editable) return null;
    return MangaRemoteServerConfig(
      instanceId: instanceId, displayName: '合成书库乙',
      kind: MangaRemoteKind.opds, origin: Uri.https('book.example.org'),
    );
  }

  @override
  Future<void> testRemoteServer(MangaRemoteServerConfig config) async {}

  @override
  Future<void> saveRemoteServer(MangaRemoteServerConfig config) async => saved.add(config.instanceId);

  @override
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    Future<void>? cancel,
  }) async {
    instances.add(instanceId);
    if (instances.length == 1) {
      throw MangaRemoteException(
        '请完成验证',
        code: MangaErrorCode.challengeRequired,
        challenge: MangaChallengeRequest(
          sourceId: instanceId, sourceName: '合成书库乙', targetUrl: Uri.https('book.example.org'),
          reason: MangaChallengeReason.interaction,
        ),
      );
    }
    return const MangaRemoteCatalogPage(items: []);
  }

  @override
  Future<MangaChallengeOutcome> open(MangaChallengeRequest request) async {
    instances.add(request.sourceId);
    return MangaChallengeOutcome(
      completed: true,
      session: MangaChallengeSession.sanitize(
        rawCookies: const {'book.example.org': 'session=test'},
        allowedHosts: const {'book.example.org'},
      ),
    );
  }

  @override
  Future<void> saveSourceSession(String sourceId, MangaChallengeSession session) async => instances.add(sourceId);

  void report(MangaDownloadStatus status, {MangaDownloadFailureReason? reason, String instance = 'second'}) {
    events.add([
      MangaDownloadTask(
        chapterId: 7, mangaId: 8, instanceId: instance, title: '雾谷', chapterName: '第七章',
        status: status, updatedAt: DateTime.utc(2026), failureReason: reason,
      ),
    ]);
  }
}

void main() {
  late _Queue workspace;
  late MangaService service;

  Future<void> open(WidgetTester tester, {bool downloadable = true, bool paged = false}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    workspace = _Queue();
    service = MangaService(workspace: workspace, publisher: FakePublisher(), challengeBridge: workspace);
    addTearDown(workspace.events.close);
    addTearDown(service.dispose);
    final button = MangaChapterDownloads(
      service: service,
      runtime: ToolboxRuntime(catalog: (_) => const []),
      child: MangaChapterDownloadButton(chapterId: 7, offline: false, downloadable: downloadable),
    );
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(
        body: !paged ? button : MangaPagedList<int>(
          service: service,
          searching: false,
          hint: '',
          load: (_, _, _) async {
            workspace.loads++;
            return [7];
          },
          emptyBuilder: (_, _) => const SizedBox.shrink(),
          sliverBuilder: (_, _) => SliverToBoxAdapter(child: Center(child: button)),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  for (final (receipt, failed, notice) in <(Set<int>?, bool, String)>[
    ({7}, false, '已加入下载队列'),
    ({}, false, '没有新增下载任务'),
    (null, false, '已提交，新增数量请查看下载队列'),
    ({7}, true, '新增 1 章，调度异常请查看下载队列'),
  ]) {
    testWidgets('单章按实际回执提示「$notice」，慢提交只执行一次', (tester) async {
      await open(tester);
      workspace
        ..receipt = receipt
        ..scheduleFailed = failed
        ..pending = Completer<void>();
      final download = find.byTooltip('下载');
      expect(tester.getSize(find.byType(MangaChapterDownloadButton)), const Size.square(48));
      await tester.tap(download);
      await tester.pump();
      await tester.tap(download);
      workspace.pending!.complete();
      await tester.pumpAndSettle();
      expect(workspace.submitted, [7]);
      expect(find.text(notice), findsOneWidget);
      if (receipt == null || receipt.isEmpty || failed) expect(find.text('已加入下载队列'), findsNothing);
    });
  }

  testWidgets('新增资格失效仍能操作已有任务，取消确认后曾重新锁定则不提交', (tester) async {
    await open(tester, downloadable: false);
    expect(tester.widget<IconButton>(find.byType(IconButton)).onPressed, isNull);
    final owner = Object();
    service
      ..mangaPinEnabled = true
      ..reportAccess(owner, unlocked: true);
    workspace.report(MangaDownloadStatus.queued);
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('取消下载'));
    expect(find.text('取消下载？'), findsOneWidget);
    service
      ..reportAccess(owner, unlocked: false)
      ..reportAccess(owner, unlocked: true);
    await tap(tester, find.text('取消下载'));
    expect(find.text('下载操作失败'), findsNothing);
    expect(workspace.cancelled, isEmpty);
    expect(workspace.submitted, isEmpty);
  });

  for (final reason in MangaDownloadFailureReason.values.where((reason) =>
      reason != MangaDownloadFailureReason.unauthorized && reason != MangaDownloadFailureReason.challengeRequired)) {
    testWidgets('单章失败显示 ${reason.name} 原因，明确确认后才重试', (tester) async {
      await open(tester);
      workspace.report(MangaDownloadStatus.failed, reason: reason);
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('重试下载'));
      expect(find.text(reason.message), findsOneWidget);
      expect(workspace.retries, isEmpty);
      await tap(tester, find.text('重试下载'));
      expect(workspace.retries, [7]);
    });
  }

  testWidgets('验证与重放只发给任务所属图源实例，验证完成后仍需明确重试', (tester) async {
    await open(tester);
    workspace.report(MangaDownloadStatus.failed, reason: MangaDownloadFailureReason.challengeRequired);
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('验证图源'));
    expect(find.textContaining('合成书库乙'), findsOneWidget);
    expect(service.needsVerification('second'), isTrue);
    expect(service.needsVerification('first'), isFalse);
    expect(workspace.instances, isEmpty);
    await tap(tester, find.text('进行验证'));
    expect(workspace.instances, List.filled(4, 'second'));
    expect(service.needsVerification('second'), isFalse);
    expect(workspace.retries, isEmpty);
    await tap(tester, find.text('重试下载'));
    expect(workspace.retries, [7]);
  });

  testWidgets('自托管保存认证回读后，更新行按新代次重试，不重复打开编辑器', (tester) async {
    await open(tester, paged: true);
    workspace
      ..editable = true
      ..report(MangaDownloadStatus.authRequired);
    await tester.pumpAndSettle();
    final login = find.byTooltip('重新登录图源');
    await tap(tester, login);
    await tap(tester, find.text('更新认证'));
    await tester.tap(find.text('连接并保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(workspace.saved, ['second']);
    expect(workspace.loads, 2);
    expect(workspace.retries, isEmpty);
    expect(find.text('重试下载？'), findsNothing);

    await tap(tester, login);
    service.refresh();
    await tester.pumpAndSettle();
    await tap(tester, find.text('已处理，重试'));
    expect(workspace.retries, isEmpty, reason: '再次回读使旧重试失效');

    await tap(tester, login);
    await tap(tester, find.text('已处理，重试'));
    expect(workspace.edited, ['second']);
    expect(workspace.retries, [7]);
  });

  for (final replace in [false, true]) {
    testWidgets('旧版待认证任务按实例引导重新登录，跨实例确认失效 replace=$replace', (tester) async {
      await open(tester);
      workspace.report(MangaDownloadStatus.authRequired);
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('重新登录图源'));
      expect(find.textContaining('合成书库乙'), findsOneWidget);
      expect(workspace.edited, isEmpty);
      if (replace) {
        workspace.report(MangaDownloadStatus.authRequired, instance: 'first');
        await tester.pumpAndSettle();
      }
      await tap(tester, find.text('更新认证'));
      expect(workspace.edited, replace ? isEmpty : ['second']);
      expect(workspace.retries, isEmpty);
    });
  }
}
