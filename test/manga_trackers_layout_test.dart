import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';

import 'manga_ui_support.dart';
import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

const _provider = MangaTrackerProvider.myAnimeList;
const _title = '合成漫画的超长标题与副标题，第一部至最终部完整合订本';
const _remoteTitle = 'The Long Synthetic Title of a Translated Comic（合成译本）';

class _Workspace extends Fake implements MangaWorkspacePort {
  bool connected = true;
  bool bound = true;

  @override
  Future<MangaTrackerOAuthChallenge> beginTrackerOAuth(
    MangaTrackerProvider provider, {
    String? clientId,
    Uri? redirectUri,
  }) async => MangaTrackerOAuthChallenge(
    provider: provider,
    authorizationUrl: Uri.https('example.org', '/test'),
    redirectUri: provider.oauthRedirect,
    state: 'fixture',
    expiresAt: DateTime.utc(2028),
  );

  @override
  Future<List<MangaTrackerAccountSummary>> trackerAccounts() async => [
    if (connected)
      MangaTrackerAccountSummary(
        provider: _provider,
        accountId: 'fixture',
        displayName: '合成追踪账号',
        authMode: MangaTrackerAuthMode.oauth2,
        connectedAt: DateTime.utc(2026),
      ),
  ];

  @override
  Future<List<MangaTrackerEntryView>> trackerEntries(int mangaId) async => [
    if (bound)
      MangaTrackerEntryView(
        mangaId: mangaId,
        provider: _provider,
        mediaId: 200,
        title: _remoteTitle,
        status: 1,
        lastChapterRead: 20,
        totalChapters: 100,
        startedAt: DateTime.utc(2026, 1, 3),
      ),
  ];

  @override
  Future<List<MangaTrackerSearchItem>> searchTracker(MangaTrackerProvider provider, String query) async {
    expect(query, _title);
    return const [];
  }
}

void main() {
  late _Workspace workspace;
  late MangaTestRuntime runtime;

  setUp(() {
    workspace = _Workspace();
    runtime = MangaTestRuntime(MangaService(workspace: workspace, publisher: FakePublisher()));
    addTearDown(runtime.manga.dispose);
  });

  Future<void> openBook(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaBookTrackPage(
        service: runtime.manga,
        runtime: runtime,
        book: MangaRecord(
          id: 7,
          data: BackupManga(source: MihonSourceId.local, url: 'local', title: _title),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> checkSizes(WidgetTester tester, Future<void> Function(String reason) check) async {
    for (final width in mangaLayoutWidths) {
      for (final scale in mangaLayoutScales) {
        tester.view.physicalSize = Size(width, 640);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await tester.pumpAndSettle();
        await check('$width dp × $scale');
      }
    }
  }

  testWidgets('长书名、服务名、追踪摘要和操作在各档宽度及字号下完整可读', (tester) async {
    await openBook(tester);
    await checkSizes(tester, (reason) async {
      expect(findDotted('在读，第 20 章 · 共 100 章', containing: true), findsOneWidget);
      for (final label in [_title, _remoteTitle]) {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        expect(target.hitTestable(), findsOneWidget, reason: reason);
        tester.checkMangaLayout(reason);
      }
      final pull = mangaActionButton('拉取进度');
      final edit = mangaActionButton('编辑并推送');
      await tester.checkMangaTarget(pull);
      await tester.checkMangaTarget(edit);
      expect(tester.getRect(pull).overlaps(tester.getRect(edit)), isFalse, reason: reason);
      tester.checkMangaLayout(reason);
    });
  });

  testWidgets('未连接时能进入追踪服务，各档字号下个人令牌和浏览器回调均可操作', (tester) async {
    workspace.connected = false;
    workspace.bound = false;
    await openBook(tester);
    await tester.checkMangaTarget(mangaActionButton('前往追踪服务'));
    await tester.tapWhenReady(find.text('前往追踪服务'));
    await tester.pumpAndSettle();
    expect(find.byType(MangaTrackersPage), findsOneWidget);
    expect(find.text('连接账号'), findsNWidgets(6));
    final connect = find.descendant(
      of: find.byKey(const ValueKey(_provider)), matching: find.bySubtype<OutlinedButton>(),
    );
    await checkSizes(tester, (reason) async {
      await tester.checkMangaTarget(connect);
      tester.checkMangaLayout('$reason 追踪服务');
    });
    await tester.tap(connect);
    await tester.pumpAndSettle();
    final consent = mangaActionButton('同意并继续');
    await checkSizes(tester, (reason) async {
      await tester.checkMangaTarget(consent);
      await tester.checkMangaTarget(mangaActionButton('取消'));
      tester.checkMangaLayout('$reason 授权说明');
    });
    await tester.tap(consent);
    await tester.pumpAndSettle();
    expect(find.text('追踪授权'), findsOneWidget);
    final list = find.byType(ListView);
    final scroll = find.descendant(of: list, matching: find.byType(Scrollable)).first;
    final start = mangaActionButton('浏览器授权');
    await tester.scrollUntilVisible(start, 200, scrollable: scroll);
    await tester.pumpAndSettle();
    await tester.checkMangaTarget(start);
    await tester.tap(start);
    await tester.pumpAndSettle();
    await checkSizes(tester, (reason) async {
      for (final (label, distance) in [('验证并连接', -200.0), ('重新授权', 200.0), ('完成授权', 200.0)]) {
        final button = mangaActionButton(label);
        if (button.evaluate().isEmpty) {
          await tester.scrollUntilVisible(button, distance, scrollable: scroll);
          await tester.pumpAndSettle();
        }
        await tester.checkMangaTarget(button);
        tester.checkMangaLayout('$reason $label');
      }
      expect(find.textContaining(_provider.oauthRedirect.toString()), findsOneWidget);
    });
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(connect, findsOneWidget);
  });

  testWidgets('各档字号下搜索弹层保留服务名和换词提示', (tester) async {
    workspace.bound = false;
    await openBook(tester);
    await tester.checkMangaTarget(mangaActionButton('搜索并绑定'));
    await tester.tapWhenReady(find.text('搜索并绑定'));
    await tester.pumpAndSettle();
    expect(find.text('搜索漫画'), findsOneWidget);
    final list = find.byType(ListView);
    expect(find.descendant(of: list, matching: find.text(_provider.displayName)), findsOneWidget);
    await tester.tapWhenReady(find.text('搜索'));
    await tester.pumpAndSettle();
    await checkSizes(tester, (reason) async {
      await tester.checkMangaTarget(mangaActionButton('搜索'));
      tester.checkMangaLayout(reason);
      final hint = find.text('试试更短的书名或别名');
      await tester.ensureVisible(hint);
      await tester.pumpAndSettle();
      expect(find.text('未找到漫画'), findsOneWidget);
      expect(hint.hitTestable(), findsOneWidget, reason: reason);
      tester.checkMangaLayout(reason);
    });
  });

  testWidgets('各档字号下编辑追踪日期完整显示格式、浮动标签与推送操作', (tester) async {
    await openBook(tester);
    await tester.tapWhenReady(find.text('编辑并推送'));
    await tester.pumpAndSettle();
    expect(find.text('编辑追踪进度'), findsOneWidget);
    await checkSizes(tester, (reason) async {
      for (final label in ['开始日期', '完成日期']) {
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        tester.checkMangaLayout('$reason $label');
      }
      expect(find.textContaining('YYYY-MM-DD'), findsOneWidget);
      await tester.checkMangaTarget(mangaActionButton('推送'));
      tester.checkMangaLayout(reason);
    });
  });
}
