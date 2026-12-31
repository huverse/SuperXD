import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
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
  bool builtIn = false;
  bool reauth = false;
  int tokenCalls = 0;
  String accountId = 'fixture';
  int mediaId = 200;
  MangaTrackerUpdateDraft? draft;
  final idQueries = <MangaTrackerProvider>[];

  @override
  bool hasBuiltInClientId(MangaTrackerProvider provider) {
    idQueries.add(provider);
    return builtIn;
  }

  @override
  Future<MangaTrackerSyncOutcome> syncTrackerEntry(
    int mangaId,
    MangaTrackerProvider provider, {
    MangaTrackerUpdateDraft? draft,
    bool push = false,
  }) async {
    expect(push, isTrue);
    this.draft = draft;
    return const MangaTrackerSyncOutcome(outcome: MangaWriteOutcome.applied);
  }

  @override
  Future<MangaTrackerAccountSummary> connectTrackerToken(MangaTrackerProvider provider, String token) async {
    expect(provider, _provider);
    expect(token, 'synthetic');
    tokenCalls++;
    connected = true;
    return (await trackerAccounts()).single;
  }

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
        accountId: accountId,
        displayName: '合成追踪账号',
        authMode: MangaTrackerAuthMode.oauth2,
        connectedAt: DateTime.utc(2026),
        needsReauth: reauth,
      ),
  ];

  @override
  Future<List<MangaTrackerEntryView>> trackerEntries(int mangaId) async => [
    if (bound)
      MangaTrackerEntryView(
        mangaId: mangaId,
        provider: _provider,
        mediaId: mediaId,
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
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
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
    final empty = find.text('还没有连接追踪服务');
    expect(empty, findsOneWidget);
    expect(find.ancestor(of: empty, matching: find.byType(CampusSurface)), findsNothing);
    await tester.checkMangaTarget(mangaActionButton('连接服务'));
    await tester.tapWhenReady(find.text('连接服务'));
    await tester.pumpAndSettle();
    expect(find.byType(MangaTrackersPage), findsOneWidget);
    expect(find.text('连接'), findsNWidgets(6));
    final connect = find.descendant(
      of: find.byKey(const ValueKey(_provider)), matching: find.byType(InkWell),
    );
    await checkSizes(tester, (reason) async {
      await tester.checkMangaTarget(connect);
      tester.checkMangaLayout('$reason 追踪服务');
    });
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(find.text('追踪授权'), findsOneWidget);
    final list = find.byType(ListView);
    final scroll = find.descendant(of: list, matching: find.byType(Scrollable)).first;
    expect(workspace.idQueries, [_provider]);
    await tester.checkMangaTarget(mangaActionButton('获取令牌'));
    final start = mangaActionButton('浏览器授权');
    await tester.scrollUntilVisible(start, 200, scrollable: scroll);
    await tester.pumpAndSettle();
    await tester.checkMangaTarget(start);
    expect(tester.getTopLeft(find.text('个人令牌')).dy, lessThan(tester.getTopLeft(start).dy));
    await tester.enterText(find.byType(TextField).last, 'fixture');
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

  testWidgets('各档字号下编辑追踪日期、章节加减、浮动标签与推送操作均可用', (tester) async {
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
      expect(find.text('2026-01-03'), findsOneWidget);
      expect(find.text('未设置'), findsOneWidget);
      final subtract = await tester.checkMangaTarget(find.byTooltip('减一章'));
      final add = await tester.checkMangaTarget(find.byTooltip('加一章'));
      expect(subtract.overlaps(add), isFalse);
      await tester.checkMangaTarget(find.byTooltip('清空开始日期'));
      await tester.checkMangaTarget(mangaActionButton('推送'));
      tester.checkMangaLayout(reason);
    });
  });

  testWidgets('待重授权整行带琥珀提示，内置客户端优先浏览器且不显示客户端字段', (tester) async {
    workspace.reauth = true;
    workspace.builtIn = true;
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaTrackersPage(service: runtime.manga, runtime: runtime),
    ));
    await tester.pumpAndSettle();
    final badge = find.byType(EndpointStatusPill);
    expect(tester.widget<EndpointStatusPill>(badge).tone, CampusPalette.of(tester.element(badge)).attentionText);
    final row = find.byKey(const ValueKey(_provider));
    final menu = find.descendant(of: row, matching: find.byTooltip('账号操作'));
    expect(menu, findsOneWidget);
    expect(tester.getSize(menu), const Size.square(48));
    expect(tester.getRect(menu).overlaps(tester.getRect(badge)), isFalse);
    await tester.tapWhenReady(find.text('待重新授权'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('浏览器授权')).dy, lessThan(tester.getTopLeft(find.text('个人令牌')).dy));
    expect(find.text('客户端 ID'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(workspace.idQueries, [_provider]);
  });

  testWidgets('授权页从浏览器返回并重新解锁后，可由用户确认新的令牌提交', (tester) async {
    workspace.connected = false;
    final owner = Object();
    runtime.manga.mangaPinEnabled = true;
    runtime.manga.reportAccess(owner, unlocked: true);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaTrackersPage(service: runtime.manga, runtime: runtime),
    ));
    await tester.pumpAndSettle();
    await tester.tapWhenReady(find.text(_provider.displayName));
    await tester.pumpAndSettle();
    runtime.manga.reportAccess(owner, unlocked: false);
    await tester.enterText(find.byType(TextField).first, 'synthetic');
    await tester.tapWhenReady(find.text('验证并连接'));
    expect(workspace.tokenCalls, 0);
    runtime.manga.reportAccess(owner, unlocked: true);
    await tester.tapWhenReady(find.text('验证并连接'));
    await tester.pumpAndSettle();
    expect(workspace.tokenCalls, 1);
    expect(find.text('已连接'), findsOneWidget);
  });

  testWidgets('六家令牌入口交给外部浏览器，不带输入内容，仅 OAuth 服务读取内置客户端', (tester) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    workspace.connected = false;
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaTrackersPage(service: runtime.manga, runtime: runtime),
    ));
    await tester.pumpAndSettle();
    const pages = {
      MangaTrackerProvider.bangumi: 'https://next.bgm.tv/demo/access-token',
      MangaTrackerProvider.mangaBaka: 'https://mangabaka.org/my/settings/developer',
      MangaTrackerProvider.aniList: 'https://docs.anilist.co/guide/auth/',
      MangaTrackerProvider.myAnimeList: 'https://myanimelist.net/apiconfig/references/authorization',
      MangaTrackerProvider.shikimori: 'https://shikimori.io/oauth',
      MangaTrackerProvider.mangaUpdates: 'https://api.mangaupdates.com/',
    };
    for (final MapEntry(key: provider, value: page) in pages.entries) {
      await tester.tapWhenReady(find.text(provider.displayName));
      await tester.pumpAndSettle();
      expect(workspace.idQueries, provider.supportsOAuthPkce ? [provider] : isEmpty);
      expect(find.text('浏览器授权'), provider.supportsOAuthPkce ? findsOneWidget : findsNothing);
      await tester.enterText(find.byType(TextField).first, 'synthetic');
      await tester.tapWhenReady(find.text('获取令牌'));
      await tester.pumpAndSettle();
      final args = calls.single.arguments as Map<Object?, Object?>;
      expect(args['url'], page);
      expect(args.toString(), isNot(contains('synthetic')));
      expect(args['useWebView'], isFalse);
      expect(args['useSafariVC'], isFalse);
      calls.clear();
      workspace.idQueries.clear();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });

  Future<void> edit(WidgetTester tester) async {
    await openBook(tester);
    tester.view.physicalSize = const Size(360, 800);
    tester.platformDispatcher.textScaleFactorTestValue = 1;
    await tester.pumpAndSettle();
    await tester.tapWhenReady(find.text('编辑并推送'));
    await tester.pumpAndSettle();
  }

  testWidgets('取消安卓日期选择时两项仍为保留，章节加减以当前输入为准', (tester) async {
    await edit(tester);
    await tester.tapWhenReady(find.text('开始日期'));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tester.tapWhenReady(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('2026-01-03'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, '0');
    await tester.tapWhenReady(find.byTooltip('减一章'));
    await tester.tapWhenReady(find.byTooltip('加一章'));
    await tester.tapWhenReady(find.text('推送'));
    await tester.pumpAndSettle();
    expect(workspace.draft!.lastChapterRead, 1);
    expect(workspace.draft!.editsStart, isFalse);
    expect(workspace.draft!.editsFinish, isFalse);
  });

  for (final change in ['恢复书库', '锁屏解锁', '切换账号', '替换绑定']) {
    testWidgets('追踪草稿在$change后不得沿用旧的推送资格', (tester) async {
      await edit(tester);
      switch (change) {
        case '恢复书库':
          runtime.manga.refresh(restored: true);
        case '锁屏解锁':
          final owner = Object();
          runtime.manga.mangaPinEnabled = true;
          runtime.manga.reportAccess(owner, unlocked: true);
          runtime.manga.reportAccess(owner, unlocked: false);
          runtime.manga.reportAccess(owner, unlocked: true);
        case '切换账号':
          workspace.accountId = 'other';
        case '替换绑定':
          workspace.mediaId = 201;
      }
      await tester.pumpAndSettle();
      await tester.tapWhenReady(find.text('推送'));
      await tester.pumpAndSettle();
      expect(workspace.draft, isNull);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('系统日期按校园时区传日历日，独立清空开始日期并设置完成日期', (tester) async {
    const channel = MethodChannel('superxd/native_ui');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    debugCampusOhosOverride = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return '2026-02-10';
    });
    addTearDown(() {
      debugCampusOhosOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    await edit(tester);
    await tester.tapWhenReady(find.byTooltip('清空开始日期'));
    await tester.pumpAndSettle();
    expect(find.text('将清空'), findsOneWidget);
    await tester.tapWhenReady(find.text('完成日期'));
    await tester.pumpAndSettle();
    expect(calls.single.method, 'date');
    expect(calls.single.arguments['timeZone'], campusTimeZone);
    await tester.tapWhenReady(find.text('推送'));
    await tester.pumpAndSettle();
    expect(workspace.draft!.clearStartedAt, isTrue);
    expect(workspace.draft!.startedAt, isNull);
    expect(workspace.draft!.clearFinishedAt, isFalse);
    expect(workspace.draft!.finishedAt, campusMoment('2026-02-10', 0));
  });
}
