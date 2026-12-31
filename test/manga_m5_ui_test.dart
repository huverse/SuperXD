import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/manga_maintenance_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_stats_page.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _OAuth implements MangaOAuthCallbackPort {
  final events = StreamController<Uri>.broadcast();
  @override
  Stream<Uri> get callbacks => events.stream;
  @override
  Future<Uri?> takePendingCallback() async => null;
}

class _Display extends Fake implements DisplayOrientationPort {
  late final ready = Completer<void>();
  final guards = <(Object, bool)>[];
  @override
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed) async {
    guards.add((owner, suppressed));
    if (suppressed) await ready.future;
  }
}

const _bangumi = MangaTrackerProvider.bangumi;
const _baka = MangaTrackerProvider.mangaBaka;

class _Workspace extends Fake implements MangaWorkspacePort {
  @override
  Future<bool> hasMangaPin() async => false;

  final builtIn = <MangaTrackerProvider>{};

  @override
  bool hasBuiltInClientId(MangaTrackerProvider provider) => builtIn.contains(provider);

  @override
  Future<MangaStatsSummary> statsSummary() async =>
      const MangaStatsSummary(books: 1, finished: 1, chapters: 2, readChapters: 2);

  @override
  Future<MangaWebDavSummary> webDavSummary() async => MangaWebDavSummary(
    serverOrigin: 'https://books.example.org',
    configured: true,
    keyFingerprint: '0123456789abcdef',
    autoSyncEnabled: prefs.autoSyncEnabled,
  );

  @override
  Future<void> saveWebDavConfig(MangaWebDavConfig config) async {
    prefs = MangaMaintenancePreferences(autoSyncEnabled: config.autoSyncEnabled);
  }

  final accounts = <MangaTrackerAccountSummary>[];
  Completer<void>? connecting;
  final entries = <MangaTrackerEntryView>[];
  MangaTrackerUpdateDraft? sent;
  int pulls = 0;
  MangaMaintenancePreferences prefs = const MangaMaintenancePreferences();
  final backups = <MangaAutoBackupEntry>[];
  MangaBackupWarning? backupWarning;
  bool mirrorRegistrationFailed = false;
  MangaStorageMode? storage = MangaStorageMode.private;
  String? backupWarningRevision;
  bool unreadable = false;
  int restored = 0;
  int discarded = 0;

  @override
  Future<List<MangaTrackerAccountSummary>> trackerAccounts() async => accounts;

  MangaTrackerAccountSummary _connect(MangaTrackerProvider provider, MangaTrackerAuthMode mode) {
    final a = MangaTrackerAccountSummary(
      provider: provider,
      accountId: '1',
      displayName: '账号甲',
      authMode: mode,
      connectedAt: DateTime.utc(2026),
    );
    accounts.add(a);
    return a;
  }

  @override
  Future<MangaTrackerAccountSummary> connectTrackerToken(MangaTrackerProvider provider, String token) async {
    expect(token, 'synthetic');
    await connecting?.future;
    return _connect(provider, MangaTrackerAuthMode.personalToken);
  }

  @override
  Future<MangaTrackerOAuthChallenge> beginTrackerOAuth(
    MangaTrackerProvider provider, {
    String? clientId,
    Uri? redirectUri,
  }) async {
    expect(clientId, builtIn.contains(provider) ? isNull : 'client');
    return MangaTrackerOAuthChallenge(
      provider: provider,
      authorizationUrl: Uri.https('example.org', '/test'),
      redirectUri: Uri.parse('superxd-manga://oauth/mangabaka'),
      state: 'fixture',
      expiresAt: DateTime.utc(2027),
    );
  }

  @override
  Future<MangaTrackerAccountSummary> completeTrackerOAuth(MangaTrackerProvider provider, Uri callbackUri, {bool fromDeepLink = false}) async {
    if (callbackUri.queryParameters['state'] != 'fixture') throw StateError('无效回调');
    await connecting?.future;
    return _connect(provider, MangaTrackerAuthMode.oauth2);
  }

  @override
  Future<void> disconnectTracker(MangaTrackerProvider provider) async => accounts.removeWhere((a) => a.provider == provider);

  @override
  Future<List<MangaTrackerEntryView>> trackerEntries(int mangaId) async => entries;

  @override
  Future<List<MangaTrackerSearchItem>> searchTracker(MangaTrackerProvider provider, String query) async {
    expect(query, '星图');
    return [MangaTrackerSearchItem(provider: provider, mediaId: 12, title: '星图原作')];
  }

  @override
  Future<MangaTrackerEntryView> bindTracker(int mangaId, MangaTrackerSearchItem item) async {
    final entry = MangaTrackerEntryView(
      mangaId: mangaId,
      provider: item.provider,
      mediaId: item.mediaId,
      title: item.title,
      lastChapterRead: 10,
      status: 1,
      syncState: MangaTrackerSyncState.pending,
    );
    entries.add(entry);
    return entry;
  }

  @override
  Future<MangaTrackerSyncOutcome> syncTrackerEntry(
    int mangaId,
    MangaTrackerProvider provider, {
    MangaTrackerUpdateDraft? draft,
    bool push = false,
  }) async {
    if (push) {
      sent = draft;
    } else {
      pulls++;
    }
    final current = entries.last;
    entries[entries.length - 1] = current.copyWith(
      lastChapterRead: draft?.lastChapterRead,
      syncState: push ? MangaTrackerSyncState.unknown : MangaTrackerSyncState.synced,
    );
    return MangaTrackerSyncOutcome(outcome: push ? MangaWriteOutcome.unknown : MangaWriteOutcome.applied);
  }

  @override
  Future<void> unlinkTracker(int mangaId, MangaTrackerProvider provider) async =>
      entries.removeWhere((e) => e.provider == provider);

  @override
  Future<MangaReadingHeatmap> readingHeatmap({int days = 366, DateTime? now}) async {
    expect(days, 366);
    final start = DateTime.utc(2026, 1, 4);
    final rows = List.generate(
      days,
      (i) => MangaDailyReading(
        day: formatCampusDate(start.add(Duration(days: i))),
        pagesRead: i == 364 ? 15 : 0,
        durationMs: i == 364 ? 62000 : 0,
        chaptersCompleted: i == 364 ? 2 : 0,
        level: i == 364 ? 3 : 0,
      ),
    );
    return MangaReadingHeatmap(
      days: rows,
      totalDurationMs: 62000,
      totalPagesRead: 15,
      totalChaptersCompleted: 2,
      activeDays: 1,
      currentStreak: 0,
      longestStreak: 1,
      generatedDay: rows.last.day,
    );
  }

  @override
  Future<MangaMaintenancePreferences> maintenancePreferences() async => prefs;

  @override
  Future<MangaStorageLocation> storageLocation() async =>
      MangaStorageLocation(mode: storage ?? (throw const FormatException()), backupWarningRevision: backupWarningRevision);

  @override
  Future<void> acknowledgeBackupWarning(String revision) async {
    expect(revision, backupWarningRevision);
    backupWarningRevision = null;
  }

  @override
  Future<void> updateMaintenancePreferences(MangaMaintenanceEdit edit) async => prefs = edit(prefs);

  @override
  Future<MangaMaintenancePreferences> runMaintenanceNow({DateTime? deadline, bool Function()? keepGoing}) async {
    expect(keepGoing!(), isTrue);
    return prefs = prefs.copyWith(lastSummary: '本轮已处理');
  }

  @override
  Future<List<MangaAutoBackupEntry>> autoBackups() async {
    if (unreadable) throw const FormatException();
    return backups;
  }

  @override
  Future<MangaAutoBackupEntry> createAutoBackupNow() async {
    final backup = MangaAutoBackupEntry(
      fileName: 'test.tachibk',
      sha256: '0' * 64,
      createdAt: DateTime.utc(2026),
      bytes: 1600,
      warning: backupWarning,
      mirrorRegistrationFailed: mirrorRegistrationFailed,
      mangaCount: 3,
      chapterCount: 24,
    );
    backups.add(backup);
    return backup;
  }

  @override
  Future<MangaBackupPlan> inspectAutoBackup(String fileName) async => MangaBackupPlan(
    report: BackupInspectReport(
      metadata: Backup(),
      mangaCount: 3,
      chapterCount: 24,
      isGzip: true,
      expandedBytes: 2048,
      sourceIds: [],
      trackerIds: [],
    ),
    plan: (
      input: (opaqueHandle: fileName, sha256: '0' * 64),
      revision: '1',
      generation: 1,
      estimatedBytes: 2048,
      records: 3,
      missingSources: 0,
      conflicts: 1,
      conversions: 0,
    ),
  );
  @override
  Future<MangaRestoreSummary> restoreBackup(MangaBackupPlan plan) async {
    restored++;
    return const MangaRestoreSummary(
      mangaCount: 3,
      chapterCount: 24,
      historyCount: 1,
      trackingCount: 1,
      conflicts: 1,
      reviewCount: 0,
    );
  }

  @override
  Future<void> discardBackup(MangaBackupPlan plan) async => discarded++;
  @override
  Future<void> deleteAutoBackup(String fileName) async => backups.removeWhere((b) => b.fileName == fileName);
}

void main() {
  late _Workspace workspace;
  late _Display display;
  late MangaService service;
  late ToolboxRuntime runtime;

  setUp(() {
    workspace = _Workspace();
    service = MangaService(workspace: workspace, publisher: _Publisher());
    display = _Display();
    runtime = ToolboxRuntime(catalog: (_) => const [], displayOrientation: display);
    addTearDown(service.dispose);
  });

  Future<void> open(WidgetTester tester, Widget page, {bool narrow = false, bool extreme = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = extreme ? const Size(320, 640) : narrow ? const Size(360, 740) : const Size(432, 960);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(extreme ? 2 : narrow ? 1.3 : 1)),
          child: child!,
        ),
        home: page,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label, {bool tooltip = false}) async {
    final target = (tooltip ? find.byTooltip(label) : find.text(label)).first;
    if (target.hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
    }
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('连接直达授权页，防截屏生效后才显示令牌，退场后解除并可断开', (tester) async {
    await open(tester, MangaTrackersPage(service: service, runtime: runtime));
    expect(find.textContaining('MyAnimeList'), findsOneWidget);
    expect(find.textContaining('Comick'), findsOneWidget);
    await tester.tap(find.text('连接').first);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(display.guards.single.$2, isTrue);
    expect(find.byType(TextField), findsNothing);
    display.ready.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('api.bgm.tv'), findsOneWidget);
    expect(find.byType(CampusPrivacyGuard), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField).first).obscureText, isTrue);
    await tester.enterText(find.byType(TextField).first, 'synthetic');
    await tap(tester, '验证并连接');
    expect(workspace.accounts.single.provider, _bangumi);
    expect(display.guards.last, (display.guards.first.$1, false));
    expect(tester.getTopLeft(find.text('已连接')).dy, lessThan(tester.getTopLeft(find.text('直连追踪服务')).dy));
    await tap(tester, '账号操作', tooltip: true);
    await tap(tester, '断开账号');
    await tap(tester, '断开账号');
    expect(workspace.accounts, isEmpty);
  });

  testWidgets('令牌提交后失焦，凭据回执只处理一次，回到前台刷新账号列表', (tester) async {
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.resumed);
    final gate = workspace.connecting = Completer<void>();
    display.ready.complete();
    await open(tester, MangaTrackersPage(service: service, runtime: runtime));
    await tap(tester, '连接');
    await tester.enterText(find.byType(TextField).first, 'synthetic');
    await tester.tap(find.text('验证并连接'));
    await tester.pump();
    change(AppLifecycleState.inactive);
    try {
      gate.complete();
      await tester.pump();
      expect(workspace.accounts, hasLength(1));
      expect(find.byType(CampusPrivacyGuard), findsOneWidget);
      expect(find.text('验证并连接'), findsNothing);
      expect(find.text('已连接'), findsOneWidget);
    } finally {
      change(AppLifecycleState.resumed);
    }
    await tester.pumpAndSettle();
    expect(find.byType(CampusPrivacyGuard), findsNothing);
    expect(find.text('已连接'), findsOneWidget);
    expect(find.byTooltip('账号操作'), findsOneWidget);
    expect(workspace.accounts, hasLength(1));
  });

  testWidgets('浏览器授权由本人粘贴完整回调，失焦期间完成授权，解锁后安全返回', (tester) async {
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.resumed);
    service
      ..mangaPinEnabled = true
      ..reportAccess(workspace, unlocked: true);
    display.ready.complete();
    workspace._connect(_bangumi, MangaTrackerAuthMode.personalToken);
    await open(tester, MangaTrackersPage(service: service, runtime: runtime), narrow: true);
    await tap(tester, '连接');
    expect(find.textContaining('api.mangabaka.org'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'client');
    await tap(tester, '浏览器授权');
    expect(find.textContaining('superxd-manga://oauth/mangabaka'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'superxd-manga://oauth/mangabaka?code=example&state=fixture');
    final gate = workspace.connecting = Completer<void>();
    await tester.ensureVisible(find.text('完成授权'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成授权'));
    await tester.pump();
    change(AppLifecycleState.inactive);
    service.reportAccess(workspace, unlocked: false);
    gate.complete();
    await tester.pump();
    change(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byType(CampusPrivacyGuard), findsOneWidget);
    service.reportAccess(workspace, unlocked: true);
    await tester.pumpAndSettle();
    expect(find.byType(CampusPrivacyGuard), findsNothing);
    expect(find.text('账号甲（OAuth）'), findsOneWidget);
    expect(workspace.accounts.last.provider, _baka);
    expect(workspace.accounts.last.authMode, MangaTrackerAuthMode.oauth2);
    expect(display.guards.last.$2, isFalse);
  });

  testWidgets('浏览器热启动回调自动连接并关闭当前授权页，隐私保护随页面撤回', (tester) async {
    workspace.builtIn.add(_baka);
    final port = _OAuth();
    final messages = <String>[];
    final inbox = MangaOAuthInbox(canConsume: () => true, openService: () async => service, onResult: messages.add);
    await inbox.listen(port);
    addTearDown(port.events.close);
    addTearDown(inbox.dispose);
    display.ready.complete();
    workspace._connect(_bangumi, MangaTrackerAuthMode.personalToken);
    await open(tester, MangaTrackersPage(service: service, runtime: runtime));
    await tap(tester, '连接');
    expect(find.text('客户端 ID'), findsNothing);
    expect(tester.getTopLeft(find.text('浏览器授权')).dy, lessThan(tester.getTopLeft(find.text('个人令牌')).dy));
    await tap(tester, '浏览器授权');
    port.events.add(Uri.parse('superxd-manga://oauth/mangabaka?code=example&state=fixture'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('账号甲（OAuth）'), findsOneWidget);
    expect(messages, ['MangaBaka 已连接']);
    expect(display.guards.last.$2, isFalse);
  });

  testWidgets('保留迁移记录，手动绑定、编辑后直接推送、核对与本机解绑', (tester) async {
    workspace._connect(_baka, MangaTrackerAuthMode.personalToken);
    workspace.entries.add(
      const MangaTrackerEntryView(
        mangaId: 7,
        provider: MangaTrackerProvider.kitsu,
        mediaId: 1,
        title: '迁移原作',
        status: 5,
        lastChapterRead: 4.5,
      ),
    );
    await open(
      tester,
      MangaBookTrackPage(
        service: service,
        runtime: runtime,
        book: MangaRecord(
          id: 7,
          data: BackupManga(source: MihonSourceId.local, url: 'local', title: '星图'),
        ),
      ),
    );
    expect(find.text('仅保留迁移记录'), findsOneWidget);
    expect(find.text('连接服务'), findsNothing);
    expect(find.textContaining('计划，第 4.5 章'), findsOneWidget);
    await tap(tester, '搜索并绑定');
    await tap(tester, '搜索');
    await tap(tester, '绑定', tooltip: true);
    expect(find.text('待同步'), findsOneWidget);
    await tap(tester, '编辑并推送');
    await tester.enterText(find.byType(TextFormField).first, '12.5');
    await tester.enterText(find.byType(TextFormField).at(1), '85');
    debugCampusOhosOverride = true;
    const native = MethodChannel('superxd/native_ui');
    final messenger = tester.binding.defaultBinaryMessenger;
    final dates = ['2026-02-28', '2026-02-27'];
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method != 'date') return null;
      expect(call.arguments['timeZone'], campusTimeZone);
      return dates.removeAt(0);
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(native, null);
      debugCampusOhosOverride = null;
    });
    await tap(tester, '开始日期');
    await tap(tester, '完成日期');
    await tap(tester, '推送');
    expect(find.textContaining('请检查日期'), findsOneWidget);
    await tester.tap(find.textContaining('请检查日期'));
    await tester.pumpAndSettle();
    await tap(tester, '清空完成日期', tooltip: true);
    await tap(tester, '私密');
    await tap(tester, '推送');
    expect(workspace.sent?.lastChapterRead, 12.5);
    expect(workspace.sent?.private, isTrue);
    expect(workspace.sent?.startedAt, campusMoment('2026-02-28', 0));
    expect(workspace.sent?.clearStartedAt, isFalse);
    expect(workspace.sent?.finishedAt, isNull);
    expect(workspace.sent?.clearFinishedAt, isTrue);
    expect(workspace.sent?.score, 85);
    expect(find.text('待核对'), findsOneWidget);
    expect(find.text('编辑并推送'), findsNothing);
    await tap(tester, '拉取进度');
    expect(workspace.pulls, 1);
    expect(find.text('已同步'), findsOneWidget);
    await tester.tap(find.byTooltip('追踪操作').last);
    await tester.pumpAndSettle();
    await tap(tester, '解除绑定');
    await tap(tester, '解除绑定');
    expect(workspace.entries.single.provider, MangaTrackerProvider.kitsu);
  });

  testWidgets('周日开头的 366 日热力图可点选任意一天', (tester) async {
    await open(tester, MangaStatsPage(service: service), narrow: true);
    expect(find.text('近 366 天（北京时间）'), findsOneWidget);
    expect(find.text('阅读统计'), findsOneWidget);
    final duration = tester.getTopLeft(find.text('1 分 2 秒')).dy;
    for (final metric in ['阅读页数', '完成章节', '活跃天数', '当前连续']) {
      expect(tester.getTopLeft(find.text(metric)).dy, greaterThan(duration));
    }
    expect(find.byKey(const ValueKey('manga-heatmap-overview')), findsOneWidget);
    final grid = find.byKey(const ValueKey('manga-heatmap'));
    await tester.ensureVisible(grid);
    await tester.pumpAndSettle();
    final rect = tester.getRect(grid);
    final cell = rect.height / 7;
    expect(rect.width, 53 * cell);
    expect(find.text('2027-01-04'), findsOneWidget);
    await tester.tapAt(rect.topRight + Offset(-cell / 2, cell / 2));
    await tester.pumpAndSettle();
    expect(find.text('2027-01-03'), findsOneWidget);
    expect(find.textContaining('1 分 2 秒，15 页，完成 2 章'), findsOneWidget);
  });

  testWidgets('外部备份在立即创建与自动开关附近均披露未加密内容，窄屏大字可操作', (tester) async {
    workspace.storage = MangaStorageMode.external;
    await open(tester, MangaMaintenancePage(service: service), extreme: true);
    expect(find.text('立即创建私有备份'), findsNothing);
    final notice = find.textContaining('副本未加密，可能含阅读历史、追踪和笔记');
    await tester.ensureVisible(notice.first);
    await tester.pumpAndSettle();
    expect(notice.first.hitTestable(), findsOneWidget);
    await tap(tester, '立即创建备份');
    expect(workspace.backups, hasLength(1));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    final toggle = find.text('自动备份并保存外部副本');
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    expect(notice, findsNWidgets(2));
    await tester.ensureVisible(notice.last);
    await tester.pumpAndSettle();
    expect(notice.last.hitTestable(), findsOneWidget);
    await tap(tester, '自动备份并保存外部副本');
    expect(workspace.prefs.autoBackup, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('维护页提示外部副本归属未确认，核对后可解除提醒', (tester) async {
    workspace.storage = MangaStorageMode.external;
    workspace.backupWarningRevision = 'pending';
    await open(tester, MangaMaintenancePage(service: service));
    final warning = find.textContaining('有未确认的外部副本');
    expect(warning, findsOneWidget);
    await tap(tester, '已核对，解除提醒');
    expect(warning, findsNothing);
    expect(workspace.backupWarningRevision, isNull);
  });

  testWidgets('目录状态读取失败仍提示可能生成外部副本且允许关闭自动备份', (tester) async {
    workspace.storage = null;
    workspace.prefs = const MangaMaintenancePreferences(autoBackup: true);
    await open(tester, MangaMaintenancePage(service: service));
    expect(find.textContaining('无法核对存储位置'), findsOneWidget);
    expect(find.textContaining('副本未加密'), findsWidgets);
    await tap(tester, '立即创建备份');
    expect(workspace.backups, hasLength(1));
    expect(find.text('私有备份已创建，暂无法核对外部目录'), findsOneWidget);
    expect(find.textContaining('请在 autobackup/ 核对外部副本'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tap(tester, '自动备份');
    expect(workspace.prefs.autoBackup, isFalse);
  });

  testWidgets('从维护的只读行安全进入 WebDAV，返回后回读同步开关和维护资格', (tester) async {
    display.ready.complete();
    await open(tester, MangaMaintenancePage(service: service, runtime: runtime));
    for (final title in ['最近更新', '最近追踪', '最近备份', '最近同步']) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.text('未运行'), findsNWidgets(4));
    expect(find.text('先开启任一自动任务'), findsOneWidget);
    await tap(tester, 'WebDAV 自动同步');
    expect(display.guards.single.$2, isTrue);
    await tap(tester, '服务器配置');
    await tap(tester, '自动同步');
    await tap(tester, '保存配置');
    await tap(tester, '返回', tooltip: true);
    expect(display.guards.last, (display.guards.first.$1, false));
    expect(workspace.prefs.autoSyncEnabled, isTrue);
    expect(find.text('已开启'), findsOneWidget);
    expect(find.text('先开启任一自动任务'), findsNothing);
  });

  testWidgets('维护页改 Wi-Fi 时保留页面打开后写入的维护结果和其他设置', (tester) async {
    await open(tester, MangaMaintenancePage(service: service));
    final latest = workspace.prefs.copyWith(
      lastBackupAt: DateTime.utc(2026, 12, 21),
      lastTrackAt: DateTime.utc(2026, 12, 20),
      lastUpdateAt: DateTime.utc(2026, 12, 19),
      lastSummary: '后台已完成维护',
      backupKeepCount: 7,
    );
    workspace.prefs = latest;
    await tap(tester, '仅 Wi-Fi 同步');
    expect(workspace.prefs.toJson(), latest.copyWith(wifiOnly: false).toJson());
    expect(find.text('后台已完成维护'), findsOneWidget);
  });

  testWidgets('私有备份提交后排程失败，显示部分成功并回读备份列表', (tester) async {
    workspace.backupWarning = MangaBackupWarning.schedule;
    await open(tester, MangaMaintenancePage(service: service));
    await tap(tester, '立即创建私有备份');
    expect(find.textContaining('私有备份已创建，排程更新失败'), findsOneWidget);
    expect(find.textContaining('创建备份失败'), findsNothing);
    expect(workspace.backups, hasLength(1));
    expect(find.text('3 本，24 章，1.6 KiB'), findsOneWidget);
  });

  testWidgets('外部副本登记失败和排程失败同时提示，保留已创建的私有备份', (tester) async {
    workspace.storage = MangaStorageMode.external;
    workspace.mirrorRegistrationFailed = true;
    workspace.backupWarning = MangaBackupWarning.schedule;
    await open(tester, MangaMaintenancePage(service: service));
    await tap(tester, '立即创建备份');
    expect(find.textContaining('私有备份已创建，外部副本登记失败'), findsOneWidget);
    expect(find.textContaining('排程更新失败'), findsOneWidget);
    expect(find.textContaining('请在 autobackup/ 核对外部副本'), findsNothing);
    expect(workspace.backups, hasLength(1));
  });

  testWidgets('备份清单损坏不阻止撤销自动追踪', (tester) async {
    workspace.unreadable = true;
    workspace.prefs = const MangaMaintenancePreferences(autoTrack: true);
    await open(tester, MangaMaintenancePage(service: service));
    expect(find.textContaining('备份清单读取失败'), findsOneWidget);
    await tap(tester, '读完自动同步进度');
    expect(workspace.prefs.enabled, isFalse);
    expect(find.textContaining('备份清单读取失败'), findsOneWidget);
  });

  testWidgets('维护默认关闭，切换直接生效，私有备份预览可取消、合并和删除', (tester) async {
    await open(tester, MangaMaintenancePage(service: service));
    expect(workspace.prefs.enabled, isFalse);
    expect(find.text('先开启任一自动任务'), findsOneWidget);
    expect(find.text('更新间隔'), findsNothing);
    expect(find.text('备份间隔'), findsOneWidget);
    expect(find.text('保留份数'), findsOneWidget);
    await tap(tester, '自动更新书架');
    expect(find.text('更新间隔'), findsOneWidget);
    expect(workspace.prefs.autoUpdate, isTrue);
    await tap(tester, '新章自动下载');
    expect(workspace.prefs.autoDownloadNewChapters, isTrue);
    await tap(tester, '自动更新书架');
    expect(workspace.prefs.autoUpdate, isFalse);
    expect(workspace.prefs.autoDownloadNewChapters, isFalse);
    await tap(tester, '读完自动同步进度');
    expect(workspace.prefs.autoTrack, isTrue);
    await tap(tester, '自动私有备份');
    expect(workspace.prefs.autoBackup, isTrue);
    expect(find.text('备份间隔'), findsOneWidget);
    await tap(tester, '立即维护');
    expect(find.text('本轮已处理'), findsWidgets);
    await tap(tester, '立即创建私有备份');
    expect(workspace.backups, hasLength(1));
    // 等待「已创建」提示条撤下，避免它拦住刚滚到视口底部的新备份。
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tap(tester, '3 本，24 章，1.6 KiB');
    for (final label in ['将恢复', '需要留意', '不会生效']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.textContaining('影子库'), findsNothing);
    await tap(tester, '取消');
    expect(workspace.restored, 0);
    expect(workspace.discarded, 1);
    await tap(tester, '3 本，24 章，1.6 KiB');
    await tap(tester, '确认恢复');
    await tap(tester, '知道了');
    expect(workspace.restored, 1);
    expect(workspace.discarded, 2);
    await tap(tester, '备份操作', tooltip: true);
    await tap(tester, '删除备份');
    await tap(tester, '删除');
    expect(workspace.backups, isEmpty);
  });
}
