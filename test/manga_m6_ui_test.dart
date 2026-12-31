import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/device/manga_file_picker.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_pin_lock.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_share_sheet.dart';
import 'package:superxd/toolbox/manga/manga_shared_list_page.dart';
import 'package:superxd/toolbox/manga/manga_sync_page.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'manga_ui_support.dart';

class _Display extends Fake implements DisplayOrientationPort {
  final guards = <bool>[];
  @override
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed) async {
    guards.add(suppressed);
  }
}

class _Network extends ChangeNotifier implements NetworkPolicy {
  bool local = false;
  @override
  bool allows(NetworkService service) => !local;
  void block() {
    local = true;
    notifyListeners();
  }
}

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _Receiver extends MangaTestRuntime {
  _Receiver(super.manga, {super.displayOrientation});

  int opens = 0;

  @override
  Future<void> initialize() async {
    opens++;
  }
}

class _Library extends Fake implements MangaWorkspacePort {
  final resolutions = <MangaSyncResolution?>[];
  final directions = <(bool, bool)>[];
  MangaWebDavConfig? saved;
  MangaWebDavConfig? tested;
  bool failSchedule = false;
  bool configured = true;
  bool autoSync = false;
  bool failNextRead = false;
  MangaSyncStatus lastStatus = MangaSyncStatus.idle;
  MangaSyncConflict conflict = MangaSyncConflict(
    remoteEtag: '"remote"',
    localEtag: '"local"',
    remoteMangaCount: 3,
    remoteChapterCount: 21,
    remoteCreatedAt: DateTime.utc(2026, 5),
    localMangaCount: 2,
    localChapterCount: 18,
  );

  @override
  Future<DateTime?> lastBackupExport() async => null;

  @override
  Future<DateTime?> lastSidecarExport() async => null;

  @override
  Future<void> testWebDavConnection(MangaWebDavConfig config) async => tested = config;

  @override
  Future<void> saveWebDavConfig(MangaWebDavConfig config) async {
    configured = true;
    autoSync = config.autoSyncEnabled;
    saved = config;
    if (failSchedule) throw MangaScheduleException(StateError('schedule'));
  }

  int generated = 0;
  final imported = <String>[];
  String fingerprint = '0123456789abcdef';

  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings(lockTimeoutMinutes: 0);

  @override
  Future<MangaReaderPreferences> readerPreferences() async => const MangaReaderPreferences();

  @override
  Future<bool> hasMangaPin() async => true;

  @override
  Future<bool> verifyMangaPin(String pin) async => pin == '2468';

  @override
  Future<MangaSyncKeyBackup> generateSyncKey() async {
    generated++;
    return MangaSyncKeyBackup(recoveryCode: 'SXDM-SYNTHETIC', fingerprint: '0123456789abcdef', createdAt: DateTime.utc(2026));
  }

  @override
  Future<void> importSyncKey(String recoveryCode) async {
    fingerprint = MangaSyncKey.parse(recoveryCode).fingerprint;
    imported.add(recoveryCode);
    autoSync = false;
  }

  bool restored = false;
  bool backupMatches = false;
  String? digest;

  @override
  Future<MangaWebDavSummary> webDavSummary() async {
    if (failNextRead) {
      failNextRead = false;
      throw StateError('summary');
    }
    if (!configured) return MangaWebDavSummary(keyFingerprint: fingerprint);
    return MangaWebDavSummary(
      serverOrigin: saved?.serverUrl ?? 'https://books.example.org',
      configured: true,
      keyFingerprint: fingerprint,
      lastStatus: lastStatus,
      username: saved?.username ?? 'reader',
      remotePath: saved?.remotePath ?? mangaWebDavDefaultPath,
      autoSyncEnabled: autoSync,
      allowPrivateNetwork: saved?.allowPrivateNetwork ?? false,
      allowWeakEtagCompat: saved?.allowWeakEtagCompat ?? false,
    );
  }

  @override
  Future<MangaSyncOutcome> syncWebDav({
    bool pushOnly = false,
    bool pullOnly = false,
    MangaSyncResolution? resolution,
    MangaSyncConflict? confirmedConflict,
  }) async {
    resolutions.add(resolution);
    directions.add((pushOnly, pullOnly));
    if (resolution != null) {
      expect(confirmedConflict, same(conflict));
      return const MangaSyncOutcome(status: MangaSyncStatus.downloaded);
    }
    return MangaSyncOutcome(status: MangaSyncStatus.conflict, conflict: conflict);
  }

  final queries = <String>[];
  Future<void> Function(List<int>)? validate;
  String titlePrefix = '合成书';
  String author = '';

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
  }) async {
    queries.add(query);
    return [
      for (var i = 1; i <= 21; i++)
        if ('合成书 $i'.contains(query))
          MangaLibraryEntry(id: i, title: '合成书 $i', notes: '本地私密笔记', url: 'http://localhost/$i'),
    ].skip(offset).take(limit).toList();
  }

  @override
  Future<MangaReadingListShare> buildPublicReadingList(Iterable<int> mangaIds, {String listTitle = '我的漫画书单'}) async {
    final ids = mangaIds.toList();
    await validate?.call(ids);
    return MangaReadingListShare(
      listTitle: listTitle,
      createdAt: DateTime.utc(2026),
      items: [for (final id in ids) MangaReadingListItem(title: '$titlePrefix $id', author: author, chapterCount: 1)],
    );
  }

  @override
  Future<List<MangaTrackerAccountSummary>> trackerAccounts() async => [];

  @override
  Future<List<MangaBackupReviewItem>> reviewItems({int offset = 0, int limit = 100}) async => [];

  @override
  Future<MangaBackupPlan> inspectBackup(File file) async => MangaBackupPlan(
    report: BackupInspectReport(
      metadata: Backup(),
      mangaCount: 1,
      chapterCount: 3,
      isGzip: true,
      expandedBytes: 2048,
      sourceIds: [],
      trackerIds: [],
    ),
    plan: (
      input: (opaqueHandle: 'copy', sha256: 'a' * 64),
      revision: '1',
      generation: 1,
      estimatedBytes: 2048,
      records: 1,
      missingSources: 0,
      conflicts: 0,
      conversions: 0,
    ),
  );

  @override
  Future<void> discardBackup(MangaBackupPlan plan) async {}

  @override
  Future<MangaSidecarInspectReport> inspectSidecar(
    File sidecarFile, {
    String? passphrase,
    bool useSyncKey = false,
    String? expectedBackupSha256,
  }) async {
    digest = expectedBackupSha256;
    return MangaSidecarInspectReport(
      meta: MangaSidecarMeta(
        version: 1,
        backupSha256: (backupMatches ? 'a' : 'b') * 64,
        cipherSuite: 'AES',
        keyDerivation: 'HKDF',
        salt: [],
        nonce: [],
        authenticationTag: [],
        createdAt: DateTime.utc(2026),
      ),
      backupSha256Matches: backupMatches,
      bookSettingCount: 1,
      anchorCount: 3,
      readingDayCount: 1,
      keyMode: MangaSidecarKeyMode.recoveryKey,
    );
  }

  @override
  Future<MangaSidecarInspectReport> restoreSidecar(
    File sidecarFile, {
    String? passphrase,
    bool useSyncKey = false,
    String? expectedBackupSha256,
    bool allowHashMismatch = false,
  }) async {
    restored = true;
    expect(allowHashMismatch, !backupMatches);
    expect(useSyncKey, isTrue);
    expect(passphrase, isNull);
    expect(expectedBackupSha256, digest);
    final result = await inspectSidecar(sidecarFile, expectedBackupSha256: expectedBackupSha256);
    return failSchedule ? result.withScheduleFailure() : result;
  }
}

class _Reader extends Fake implements MangaReaderController {
  @override
  MangaReaderPreferences preferences = const MangaReaderPreferences(doublePageMode: MangaDoublePageMode.wide, doublePageCoverAlone: false);
  @override
  MangaReadingMode get mode => MangaReadingMode.ltr;
  @override
  final session = MangaReaderChapterSession(
    chapter: MangaChapterRecord(
      id: 1,
      mangaId: 1,
      data: BackupChapter(name: '合成章节', url: '/1'),
    ),
    pages: List.generate(2, (i) => MangaReaderPageDescriptor(pageIndex: i)),
    revision: '1',
  );
  @override
  MangaBookReaderSettings get book => const MangaBookReaderSettings();
  @override
  int get jumpGeneration => 0;
  @override
  int get pageIndex => 0;
  @override
  int get pageCount => 2;
  @override
  MangaChapterAnchor? get initialAnchor => null;
  @override
  MangaReaderPageProbe? probe(int index) => MangaReaderPageProbe(width: index == 0 ? 500 : 720, height: 900);
  @override
  Rect? crop(int index) => null;
  @override
  bool pageFailed(int index) => false;
}

void main() {
  late _Library library;
  late MangaService service;
  late ToolboxRuntime runtime;
  late _Display display;
  late _Network network;
  MangaReadingListShare? shared;
  setUp(() {
    library = _Library();
    service = MangaService(workspace: library, publisher: _Publisher(), filePicker: const DeviceMangaFilePicker());
    display = _Display();
    network = _Network();
    shared = null;
    runtime = ToolboxRuntime(
      catalog: (_) => const [],
      displayOrientation: display,
      network: network,
      shareCard: (_, card) async {
        shared = card as MangaReadingListShare;
      },
    );
    addTearDown(service.dispose);
    addTearDown(network.dispose);
  });

  Future<void> open(WidgetTester tester, Widget child) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 1000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: child));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label).first;
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> openSync(WidgetTester tester) async {
    await open(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => pushMangaPrivate<void>(context, display, MangaSyncPage(runtime: runtime, service: service)),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tap(tester, '打开');
  }

  testWidgets('首次配置按服务器、密钥、保存、同步推进，密钥回读失败重试保留全部草稿', (tester) async {
    library.configured = false;
    library.fingerprint = '';
    await openSync(tester);
    await tap(tester, '填写服务器');
    final fields = find.byType(TextField);
    final draft = ['https://draft.example.org', '/draft/', 'reader', 'synthetic-password'];
    for (var i = 0; i < draft.length; i++) {
      await tester.enterText(fields.at(i), draft[i]);
      await tester.pumpAndSettle();
    }
    await tester.enterText(fields.at(1), '/demo%/');
    await tester.pumpAndSettle();
    expect(find.text('填写服务器'), findsOneWidget);
    await tester.enterText(fields.at(1), draft[1]);
    await tester.enterText(fields.last, draft.last);
    await tester.pumpAndSettle();
    final show = find.byTooltip('显示密码');
    expect(tester.getSize(show), const Size.square(48));
    await tester.tap(show);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(fields.last).obscureText, isFalse);
    await tester.tap(find.byTooltip('隐藏密码'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(fields.last).obscureText, isTrue);
    await tap(tester, '设置加密密钥');
    expect(find.text('生成密钥').hitTestable(), findsOneWidget);
    await tap(tester, '生成密钥');
    expect(library.saved, isNull);
    expect(library.imported, isEmpty);
    library.failNextRead = true;
    await tap(tester, '我已保存');
    expect(library.imported, hasLength(1));
    await tap(tester, '重试');
    expect(library.saved, isNull);
    for (var i = 0; i < draft.length; i++) {
      expect(tester.widget<TextField>(fields.at(i)).controller!.text, draft[i]);
    }
    await tap(tester, '保存配置');
    final saved = library.saved!;
    expect([saved.serverUrl, saved.remotePath, saved.username, saved.password], draft);
    expect(tester.widget<TextField>(fields.last).controller!.text, isEmpty);
    expect(find.text('立即同步').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.byType(MangaSyncPage), findsNothing);
    expect(display.guards, [true, false]);
  });

  testWidgets('改密钥关闭自动同步，尚未提交的服务器草稿不随指纹回读被覆盖', (tester) async {
    library.autoSync = true;
    await openSync(tester);
    await tap(tester, '服务器配置');
    await tester.enterText(find.byType(TextField).last, 'synthetic-password');
    await tap(tester, '密钥管理');
    await tap(tester, '导入恢复码');
    await tap(tester, '确认替换');
    final code = MangaSyncKey.generate().recoveryCode;
    await tester.enterText(find.byType(TextField).last, code);
    await tap(tester, '导入');
    expect(library.imported.single, code);
    expect(library.saved, isNull);
    await tap(tester, '保存配置');
    expect(library.saved!.autoSyncEnabled, isFalse);
    expect(library.saved!.password, 'synthetic-password');
  });

  testWidgets('WebDAV 顶栏和系统返回都可取消放弃草稿，确认后离开并解除快照保护', (tester) async {
    await openSync(tester);
    await tap(tester, '服务器配置');
    await tester.enterText(find.byType(TextField).last, 'synthetic-password');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的配置？'), findsOneWidget);
    await tap(tester, '继续编辑');
    expect(display.guards, [true]);
    expect(tester.widget<TextField>(find.byType(TextField).last).controller!.text, 'synthetic-password');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的配置？'), findsOneWidget);
    await tap(tester, '放弃');
    expect(find.byType(MangaSyncPage), findsNothing);
    expect(library.saved, isNull);
    expect(display.guards, [true, false]);
  });

  testWidgets('iOS 侧滑一次只触发一个原生放弃草稿确认，取消保留配置', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    const native = MethodChannel('superxd/native_ui');
    final messenger = tester.binding.defaultBinaryMessenger;
    final alerts = <String>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method != 'alert') return null;
      alerts.add(call.arguments['title'] as String);
      return alerts.length - 1;
    });
    try {
      await openSync(tester);
      await tap(tester, '服务器配置');
      await tester.enterText(find.byType(TextField).last, 'synthetic-password');
      await tester.pumpAndSettle();
      for (var n = 1; n <= 2; n++) {
        await tester.dragFrom(const Offset(4, 150), const Offset(315, 0));
        await tester.pumpAndSettle();
        expect(alerts, List.filled(n, '放弃未保存的配置？'));
        expect(find.byType(MangaSyncPage), n == 1 ? findsOneWidget : findsNothing);
      }
      expect(library.saved, isNull);
      expect(display.guards, [true, false]);
    } finally {
      messenger.setMockMethodCallHandler(native, null);
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('远端摘要未知且无校验时不能接收远端，本机覆盖仍需明确确认', (tester) async {
    library.conflict = const MangaSyncConflict(remoteEtag: '', localMangaCount: 2, localChapterCount: 18);
    await openSync(tester);
    await tap(tester, '立即同步');
    expect(find.text('未知'), findsNWidgets(3));
    expect(find.text('合并两端'), findsNothing);
    expect(find.text('以远端为准'), findsNothing);
    await tap(tester, '以本机为准');
    expect(library.resolutions, [null]);
    await tap(tester, '覆盖');
    expect(library.resolutions, [null, MangaSyncResolution.keepLocalForcePush]);
  });

  testWidgets('WebDAV 异常提示区分密钥不匹配、失败和冲突，详情位于胶囊下方', (tester) async {
    for (final (status, label, detail) in [
      (MangaSyncStatus.keyMismatch, '密钥不匹配', '请导入对应的恢复码'),
      (MangaSyncStatus.failed, '同步失败', '请检查配置与网络'),
      (MangaSyncStatus.conflict, '快照冲突', '远端已变更，请核对'),
    ]) {
      library.lastStatus = status;
      await open(tester, MangaSyncPage(key: ValueKey(status), service: service, runtime: runtime));
      final target = find.byType(EndpointStatusPill);
      final pill = tester.widget<EndpointStatusPill>(target);
      final palette = CampusPalette.of(tester.element(target));
      expect(pill.label, label);
      expect(pill.tone, status == MangaSyncStatus.conflict ? palette.attentionText : palette.danger);
      expect(tester.getTopLeft(find.text(detail)).dy, greaterThanOrEqualTo(tester.getBottomLeft(target).dy));
    }
  });

  testWidgets('冲突覆盖二次确认前书库已恢复，只取消原冲突，不提交旧的覆盖授权', (tester) async {
    await openSync(tester);
    await tap(tester, '立即同步');
    await tap(tester, '以本机为准');
    service.refresh(restored: true);
    await tester.pumpAndSettle();
    await tap(tester, '覆盖');
    expect(library.resolutions, [null, MangaSyncResolution.cancel]);
  });

  testWidgets('同步显示指纹、匿名密码框，两端快照冲突等待明确合并', (tester) async {
    await openSync(tester);
    expect(display.guards, [true]);
    expect(find.byType(CampusPrivacyGuard), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('0123456789abcdef'), findsNothing);
    expect(find.text('推送'), findsNothing);
    expect(find.text('拉取并合并'), findsNothing);
    await tap(tester, '密钥管理');
    expect(find.textContaining('0123456789abcdef'), findsOneWidget);
    await tap(tester, '服务器配置');
    expect(tester.widget<TextField>(find.byType(TextField).last).obscureText, isTrue);
    for (final tooltip in ['同步操作', '配置操作']) {
      expect(tester.getSize(find.byTooltip(tooltip)).shortestSide, greaterThanOrEqualTo(48));
    }
    await tap(tester, '立即同步');
    expect(find.text('快照冲突'), findsOneWidget);
    expect(find.textContaining('ETag  '), findsNothing);
    expect(find.text('本机'), findsOneWidget);
    expect(find.text('远端'), findsOneWidget);
    expect(find.text('2 本'), findsOneWidget);
    expect(find.text('18'), findsOneWidget);
    await tap(tester, '校验信息');
    expect(find.textContaining('ETag  "remote"'), findsOneWidget);
    expect(find.textContaining('ETag  "local"'), findsOneWidget);
    expect(find.text('3 本'), findsOneWidget);
    expect(find.text('21'), findsOneWidget);
    expect(library.resolutions, [null]);
    await tap(tester, '合并两端');
    expect(library.resolutions, [null, MangaSyncResolution.applyRemoteMerge]);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(display.guards, [true, false]);
  });

  testWidgets('单向推送和拉取直接执行，遇到冲突先选择再确认覆盖', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tester.tap(find.byTooltip('同步操作'));
    await tester.pumpAndSettle();
    await tap(tester, '拉取并合并');
    expect(library.directions.single, (false, true));
    await tap(tester, '取消');
    expect(library.resolutions.last, MangaSyncResolution.cancel);
    await tester.tap(find.byTooltip('同步操作'));
    await tester.pumpAndSettle();
    await tap(tester, '推送');
    expect(library.directions.last, (true, false));
    await tap(tester, '以本机为准');
    expect(find.text('确认覆盖远端？'), findsOneWidget);
    expect(library.resolutions.last, isNull);
    await tap(tester, '取消');
    expect(library.resolutions.last, MangaSyncResolution.cancel);
  });

  testWidgets('兼容开关直接启用并显示并发风险，切换服务器后关闭', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '服务器配置');
    await tap(tester, '兼容弱 ETag 网盘');
    expect(find.textContaining('同时写入'), findsOneWidget);
    await tap(tester, '保存配置');
    expect(library.saved!.allowWeakEtagCompat, isTrue);
    expect(find.textContaining('同时写入'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'https://other.example.org');
    await tester.enterText(find.byType(TextField).last, 'synthetic-password');
    await tester.pumpAndSettle();
    await tap(tester, '保存配置');
    expect(library.saved!.allowWeakEtagCompat, isFalse);
    expect(library.saved!.serverUrl, 'https://other.example.org');
  });

  testWidgets('WebDAV 配置已保存但排程失败，回读配置并清空密码', (tester) async {
    library.failSchedule = true;
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '服务器配置');
    final password = find.byType(TextField).last;
    await tester.enterText(password, 'synthetic-password');
    await tester.pumpAndSettle();
    expect(find.text('请先保存配置。'), findsOneWidget);
    await tap(tester, '保存配置');
    expect(library.saved, isNotNull);
    expect(find.text('配置已保存，排程更新失败'), findsOneWidget);
    expect(find.text('请先保存配置。'), findsNothing);
    expect(tester.widget<TextField>(password).controller!.text, isEmpty);
  });

  testWidgets('仅原地址、目录与账号能留空沿用 WebDAV 密码，匿名访问无需密码', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '服务器配置');
    final fields = find.byType(TextField);
    Future<void> edit(int index, String value) async {
      await tester.enterText(fields.at(index), value);
      await tester.pumpAndSettle();
    }

    void expectEnabled(bool enabled) {
      final test = find.ancestor(of: find.text('测试连接'), matching: find.bySubtype<ButtonStyleButton>());
      expect(tester.widget<ButtonStyleButton>(test).enabled, enabled);
      final label = !enabled ? '填写服务器' : find.text('请先保存配置。').evaluate().isEmpty ? '立即同步' : '保存配置';
      final main = find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>());
      expect(tester.widget<ButtonStyleButton>(main).enabled, isTrue, reason: label);
    }

    for (final (index, value) in [(0, 'https://other.example.org'), (1, '/new/'), (2, 'other')]) {
      final original = tester.widget<TextField>(fields.at(index)).controller!.text;
      await edit(3, 'synthetic-password');
      await edit(index, value);
      expect(tester.widget<TextField>(fields.last).controller!.text, isEmpty);
      expect(find.text('留空沿用原密码'), findsNothing);
      expect(find.text('请重新填写密码'), findsOneWidget);
      expectEnabled(false);
      await edit(index, original);
      expect(find.text('留空沿用原密码'), findsOneWidget);
      expectEnabled(true);
    }
    await edit(1, '/new/');
    await edit(3, 'synthetic-password');
    expectEnabled(true);
    await tap(tester, '测试连接');
    expect(library.tested!.remotePath, '/new/');
    expect(library.tested!.password, 'synthetic-password');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await edit(2, '');
    expect(find.text('留空沿用原密码'), findsNothing);
    expect(find.text('请重新填写密码'), findsNothing);
    expectEnabled(true);
    await tap(tester, '保存配置');
    expect(library.saved!.username, isEmpty);
    expect(library.saved!.password, isEmpty);
  });

  testWidgets('冲突中使用远端先核对覆盖范围再执行', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '立即同步');
    await tap(tester, '以远端为准');
    expect(find.textContaining('保留本机独有书目'), findsOneWidget);
    expect(library.resolutions, [null]);
    await tap(tester, '覆盖');
    expect(library.resolutions, [null, MangaSyncResolution.useRemote]);
  });

  testWidgets('首次生成密钥，看到候选恢复码时安全库仍为空，明确保存后才安装', (tester) async {
    library.fingerprint = '';
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '密钥管理');
    expect(find.text('尚未设置密钥'), findsOneWidget);
    await tap(tester, '生成密钥');
    final code = tester.widget<Text>(find.textContaining('SXDM-')).data!;
    expect(library.generated, 0);
    expect(library.imported, isEmpty);
    expect(library.fingerprint, isEmpty);
    await tap(tester, '我已保存');
    expect(library.imported.single == code, isTrue);
    expect(find.textContaining(MangaSyncKey.parse(code).fingerprint), findsOneWidget);
    expect(find.text('尚未设置密钥'), findsNothing);
  });

  testWidgets('已有密钥时先确认，恢复码只显示一次，切换服务器后清空密码', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '密钥管理');
    await tap(tester, '生成密钥');
    expect(library.generated, 0);
    await tap(tester, '确认替换');
    expect(library.generated, 0);
    expect(library.imported, isEmpty);
    final code = tester.widget<Text>(find.textContaining('SXDM-')).data!;
    expect(find.byType(CampusPrivacyGuard), findsOneWidget);
    await tap(tester, '我已保存');
    expect(find.textContaining('SXDM-'), findsNothing);
    expect(library.imported.single == code, isTrue);
    expect(find.textContaining(MangaSyncKey.parse(code).fingerprint), findsOneWidget);
    await tap(tester, '导入恢复码');
    await tap(tester, '确认替换');
    final another = MangaSyncKey.generate().recoveryCode;
    await tester.enterText(find.byType(TextField).last, another);
    await tap(tester, '导入');
    expect(library.imported, hasLength(2));
    expect(library.imported.last == another, isTrue);
    await tap(tester, '服务器配置');
    await tester.enterText(find.byType(TextField).last, 'synthetic-password');
    await tester.enterText(find.byType(TextField).first, 'https://other.example.org');
    expect(tester.widget<TextField>(find.byType(TextField).last).controller!.text, isEmpty);
  });

  testWidgets('恢复码禁止遮罩与下拉关闭，关闭和系统返回都要明确放弃', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    tester.view.physicalSize = const Size(320, 640);
    await tester.pumpAndSettle();
    await tap(tester, '密钥管理');
    await tap(tester, '生成密钥');
    await tap(tester, '确认替换');
    final code = find.textContaining('SXDM-');
    expect(code, findsOneWidget);
    expect(tester.getSize(find.byTooltip('关闭')).shortestSide, greaterThanOrEqualTo(48));
    expect(tester.renderObject<RenderParagraph>(code).didExceedMaxLines, isFalse);
    await tester.tapAt(const Offset(8, 8));
    await tester.drag(find.text('保存一次性恢复码'), const Offset(0, 360));
    await tester.pumpAndSettle();
    expect(code, findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('放弃保存恢复码？'), findsOneWidget);
    await tap(tester, '继续查看');
    expect(code, findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃保存恢复码？'), findsOneWidget);
    await tap(tester, '放弃保存');
    expect(code, findsNothing);
    expect(find.text('已取消生成密钥'), findsOneWidget);
    expect(find.textContaining('0123456789abcdef'), findsOneWidget);
    expect(library.generated, 0);
    expect(library.imported, isEmpty);
  });

  testWidgets('首次导入恢复码，切后台复制后解锁，主动提交才安装密钥', (tester) async {
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.resumed);
    library
      ..configured = false
      ..fingerprint = '';
    await open(tester, MangaAccessGuard(
      runtime: runtime, service: service, onLeave: () {},
      builder: (_) => MangaSyncPage(service: service, runtime: runtime),
    ));
    Future<void> unlock() async {
      for (final digit in '2468'.split('')) {
        await tap(tester, digit);
      }
      await tap(tester, '解锁');
    }

    await unlock();
    await tap(tester, '密钥管理');
    await tap(tester, '导入恢复码');
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.hidden);
    await tester.pump();
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('漫画已锁定'), findsOneWidget);
    await unlock();
    final copied = MangaSyncKey.generate().recoveryCode;
    await tester.enterText(find.byType(TextField).last, copied);
    expect(library.imported, isEmpty);
    await tap(tester, '导入');
    expect(library.imported.single == copied, isTrue);
    expect(find.textContaining(MangaSyncKey.parse(copied).fingerprint), findsOneWidget);
  });

  testWidgets('恢复码待确认时退后台，PIN 锁屏返回清栈不启用新密钥', (tester) async {
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.resumed);
    await open(
      tester,
      Scaffold(
        body: Builder(
          builder: (home) => TextButton(
            onPressed: () => Navigator.push(home, CampusPageRoute<void>(
              builder: (page) => MangaAccessGuard(
                runtime: runtime,
                service: service,
                onLeave: () => Navigator.pop(page),
                builder: (_) => Scaffold(
                  body: TextButton(
                    onPressed: () => pushMangaPrivate<void>(page, display, MangaSyncPage(runtime: runtime, service: service)),
                    child: const Text('打开同步'),
                  ),
                ),
              ),
            )),
            child: const Text('打开漫画'),
          ),
        ),
      ),
    );

    Future<void> unlock() async {
      for (final digit in '2468'.split('')) {
        await tap(tester, digit);
      }
      await tap(tester, '解锁');
    }

    Future<void> enterSync() async {
      await tap(tester, '打开漫画');
      await unlock();
      await tap(tester, '打开同步');
      await tap(tester, '密钥管理');
      expect(find.textContaining('0123456789abcdef'), findsOneWidget);
    }

    Future<void> lock() async {
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.hidden);
      change(AppLifecycleState.paused);
      try {
        await tester.pump();
      } finally {
        change(AppLifecycleState.hidden);
        change(AppLifecycleState.inactive);
        change(AppLifecycleState.resumed);
      }
      await tester.pumpAndSettle();
      expect(find.text('漫画已锁定'), findsOneWidget);
    }

    await enterSync();
    await tap(tester, '生成密钥');
    await tap(tester, '确认替换');
    final pending = tester.widget<Text>(find.textContaining('SXDM-')).data!;
    await lock();
    await unlock();
    expect(tester.widget<Text>(find.textContaining('SXDM-')).data == pending, isTrue);
    expect(library.imported, isEmpty);
    await lock();
    await tester.tap(find.descendant(of: find.byType(MangaPinLockView), matching: find.byTooltip('返回')));
    await tester.pumpAndSettle();
    expect(find.byType(MangaSyncPage, skipOffstage: false), findsNothing);
    expect(library.generated, 0);
    expect(library.imported, isEmpty);
    await enterSync();
    expect(find.textContaining('SXDM-'), findsNothing);
    await tap(tester, '服务器配置');
    await tester.enterText(find.byType(TextField).last, 'synthetic-password');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的配置？'), findsOneWidget);
    await lock();
    await tester.tap(find.descendant(of: find.byType(MangaPinLockView), matching: find.byTooltip('返回')));
    await tester.pumpAndSettle();
    expect(find.byType(MangaSyncPage, skipOffstage: false), findsNothing);
    expect(find.text('放弃未保存的配置？', skipOffstage: false), findsNothing);
    expect(library.saved, isNull);

    await enterSync();
    await tap(tester, '导入恢复码');
    await tap(tester, '确认替换');
    await lock();
    await unlock();
    final copied = MangaSyncKey.generate().recoveryCode;
    await tester.enterText(find.byType(TextField).last, copied);
    await tap(tester, '导入');
    expect(library.imported, isEmpty);
    expect(find.text('替换当前密钥？'), findsOneWidget);
    await tap(tester, '确认替换');
    expect(library.imported.single == copied, isTrue);
    expect(find.textContaining(MangaSyncKey.parse(copied).fingerprint), findsOneWidget);
  });

  testWidgets('WebDAV 展开的配置、密码提示和密钥指纹在窄屏与大字号下完整呈现', (tester) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '服务器配置');
    await tap(tester, '密钥管理');
    for (final width in [320.0, 360.0, 390.0, 411.0, 600.0, 720.0]) {
      tester.view.physicalSize = Size(width, 720);
      for (final scale in [1.0, 1.3, 2.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await tester.pumpAndSettle();
        for (final label in ['留空沿用原密码', '密钥指纹  0123456789abcdef', '立即同步', '导入恢复码']) {
          final title = tester.renderObject<RenderParagraph>(find.text(label));
          expect(title.didExceedMaxLines, isFalse, reason: '$label $width × $scale');
        }
        expect(tester.takeException(), isNull, reason: '$width × $scale');
      }
    }
  });

  testWidgets('私网和自动同步直接修改配置，网络策略仍即时阻止同步', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '服务器配置');
    await tap(tester, '允许私有网络');
    await tap(tester, '自动同步');
    await tap(tester, '保存配置');
    expect(library.saved!.allowPrivateNetwork, isTrue);
    expect(library.saved!.autoSyncEnabled, isTrue);
    network.block();
    await tester.pumpAndSettle();
    expect(find.textContaining('仅本机模式已阻止'), findsOneWidget);
    await tap(tester, '立即同步');
    expect(library.resolutions, isEmpty);
  });

  testWidgets('WebDAV 局域网 HTTP 仅在开启私网开关后提交，地址变化后重新选择', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '服务器配置');
    final fields = find.byType(TextField);
    const address = 'http://nas.local:4567';
    await tester.enterText(fields.first, address);
    await tester.enterText(fields.at(2), '');
    await tester.pumpAndSettle();
    expect(find.textContaining('明文传输'), findsOneWidget);
    await tap(tester, '填写服务器');
    expect(library.saved, isNull);
    await tap(tester, '允许私有网络');
    await tap(tester, '测试连接');
    expect(library.tested?.serverUrl, address);
    expect(library.tested?.allowPrivateNetwork, isTrue);
    await tester.enterText(fields.first, 'http://10.0.0.5:8080');
    await tester.pumpAndSettle();
    await tap(tester, '填写服务器');
    expect(library.saved, isNull);
  });

  Future<void> openShare(WidgetTester tester, {int? mangaId}) async {
    await open(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showCampusSheet<void>(
              context: context,
              builder: (_) => MangaShareListSheet(runtime: runtime, service: service, mangaId: mangaId),
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tap(tester, '打开');
  }

  testWidgets('公开分享选区不超过 20 本，预览与实际发送都只用脱敏卡片', (tester) async {
    await openShare(tester);
    for (var i = 1; i <= 21; i++) {
      await tap(tester, '合成书 $i');
    }
    expect(find.text('已选 20 / 20 本'), findsOneWidget);
    expect(find.textContaining('KiB'), findsNothing);
    expect(find.text('内容接近上限'), findsNothing);
    expect(find.textContaining('最多选择 20 本'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tap(tester, '预览');
    expect(find.textContaining('我的漫画书单'), findsOneWidget);
    expect(find.textContaining('私密笔记'), findsNothing);
    expect(find.textContaining('localhost'), findsNothing);
    await tester.tap(find.byTooltip('关闭').last);
    await tester.pumpAndSettle();
    await tap(tester, '发给好友');
    expect(shared!.items, hasLength(20));
    expect(shared!.toPublicShareText(), isNot(contains('私密笔记')));
    expect(shared!.toPublicShareText(), isNot(contains('localhost')));
  });

  testWidgets('书单打开不弹键盘，筛选与清空搜索保留原选择', (tester) async {
    await openShare(tester);
    expect(find.text('搜索书架'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    await tap(tester, '合成书 1');
    await tester.enterText(find.byType(TextField), '合成书 21');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(library.queries.last, '合成书 21');
    expect(find.byType(ListTile), findsOneWidget);
    await tester.tap(find.byType(ListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(library.queries.last, isEmpty);
    expect(tester.widget<ListTile>(find.widgetWithText(ListTile, '合成书 1')).selected, isTrue);
    await tap(tester, '发给好友');
    expect(shared!.items.map((item) => item.title), ['合成书 1', '合成书 21']);
  });

  List<MethodCall> watchKnock(WidgetTester tester) {
    const channel = MethodChannel('superxd/share_kit');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    debugCampusOsOverride = CampusOs.ohos;
    debugCampusOhosOverride = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'clearKnockPayload' ? null : true;
    });
    addTearDown(() {
      debugCampusOsOverride = null;
      debugCampusOhosOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    return calls;
  }

  testWidgets('书单连选立即勾选，校验时撤下碰一碰并禁用所有分享，迟到响应不再覆盖', (tester) async {
    final calls = watchKnock(tester);
    await openShare(tester);
    await tap(tester, '合成书 1');
    final send = await tester.checkMangaTarget(mangaActionButton('发给好友'));
    final knock = await tester.checkMangaTarget(mangaActionButton('碰一碰'));
    final copy = await tester.checkMangaTarget(mangaActionButton('复制文字'));
    final preview = await tester.checkMangaTarget(mangaActionButton('预览'));
    expect(send.top, knock.top);
    expect(copy.top, preview.top);
    expect(send.right, lessThan(knock.left));
    expect(send.bottom, lessThan(copy.top));
    expect(copy.right, lessThan(preview.left));
    expect(calls.single.method, 'setKnockPayload');
    final attempts = <List<int>>[];
    final checks = <Completer<void>>[];
    library.validate = (ids) {
      attempts.add(ids);
      final check = Completer<void>();
      checks.add(check);
      return check.future;
    };
    void expectEnabled(bool enabled) {
      final scope = tester.widget<CampusKnockShareScope>(find.byType(CampusKnockShareScope));
      expect(scope.enabled, enabled);
      for (final label in ['发给好友', '碰一碰', '复制文字', '预览']) {
        expect(tester.widget<ButtonStyleButton>(mangaActionButton(label)).enabled, enabled, reason: label);
      }
    }

    expectEnabled(true);
    for (var id = 2; id <= 4; id++) {
      await tester.tap(find.text('合成书 $id'));
      await tester.pump();
      expect(tester.widget<ListTile>(find.widgetWithText(ListTile, '合成书 $id')).selected, isTrue);
      expect(find.text('已选 $id / 20 本'), findsOneWidget);
      expectEnabled(false);
    }
    expect(attempts, [
      [1, 2], [1, 2, 3], [1, 2, 3, 4],
    ]);
    expect(calls.last.method, 'clearKnockPayload');
    expect(shared, isNull);
    checks.last.complete();
    await tester.pumpAndSettle();
    expectEnabled(true);
    final payload = calls.last.arguments as Map<Object?, Object?>;
    expect(payload['content'], contains('合成书 4'));
    checks[1].completeError(const ShareCardException('旧候选已过期'));
    checks.first.complete();
    await tester.pumpAndSettle();
    expect(find.text('旧候选已过期'), findsNothing);
    expect(find.text('已选 4 / 20 本'), findsOneWidget);
    expect(calls.map((call) => call.method), ['setKnockPayload', 'clearKnockPayload', 'setKnockPayload']);
    await tap(tester, '发给好友');
    expect(shared!.toPublicShareText(), payload['content']);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(calls.last.method, 'clearKnockPayload');
  });

  testWidgets('书单超过八成才提醒，超出字节上限回到上次有效的勾选、提示与卡片', (tester) async {
    library.author = '甲' * 500;
    await openShare(tester);
    for (var i = 1; i <= 8; i++) {
      await tap(tester, '合成书 $i');
    }
    expect(find.textContaining('内容接近上限'), findsNothing);
    await tap(tester, '合成书 9');
    expect(find.textContaining('内容接近上限'), findsOneWidget);
    await tap(tester, '合成书 10');
    expect(find.textContaining('已选 10 / 20 本'), findsOneWidget);
    await tap(tester, '合成书 11');
    expect(find.textContaining('书单超过 16 KiB'), findsOneWidget);
    expect(find.textContaining('已选 10 / 20 本'), findsOneWidget);
    expect(find.textContaining('内容接近上限'), findsOneWidget);
    expect(tester.widget<ListTile>(find.widgetWithText(ListTile, '合成书 11')).selected, isFalse);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.drag(find.text('合成书 11'), const Offset(0, 100));
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(find.widgetWithText(ListTile, '合成书 10')).selected, isTrue);
    await tap(tester, '发给好友');
    expect(shared!.items, hasLength(10));
    expect(shared!.items.last.title, '合成书 10');
  });

  testWidgets('取消最后一本或恢复书库后，旧校验成功也不能重新开放分享', (tester) async {
    await openShare(tester);
    for (final restore in [false, true]) {
      final pending = Completer<void>();
      library.validate = (_) => pending.future;
      final first = find.widgetWithText(ListTile, '合成书 1');
      await tester.tap(first);
      await tester.pump();
      expect(tester.widget<ListTile>(first).selected, isTrue);
      if (restore) {
        service.refresh(restored: true);
      } else {
        await tester.tap(first);
      }
      await tester.pump();
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.text('已选 0 / 20 本'), findsOneWidget);
      expect(tester.widget<ListTile>(first).selected, isFalse);
      expect(tester.widget<CampusKnockShareScope>(find.byType(CampusKnockShareScope)).enabled, isFalse);
      expect(tester.widget<ButtonStyleButton>(mangaActionButton('发给好友')).enabled, isFalse);
    }
  });

  testWidgets('详情分享只预览本书，不提供再次选书的入口', (tester) async {
    await openShare(tester, mangaId: 7);
    expect(find.text('分享本书'), findsOneWidget);
    expect(find.textContaining('合成书 7'), findsOneWidget);
    expect(find.text('合成书 1'), findsNothing);
    expect(find.textContaining('已选'), findsNothing);
    expect(find.textContaining('私密笔记'), findsNothing);
    expect(find.textContaining('localhost'), findsNothing);
    await tap(tester, '发给好友');
    expect(shared!.items.single.title, '合成书 7');
  });

  testWidgets('单书分享出卡后恢复书库，撤下碰一碰且旧面板不能重试同号新书', (tester) async {
    final calls = watchKnock(tester);
    final reads = <List<int>>[];
    library.validate = (ids) async => reads.add(ids);
    await openShare(tester, mangaId: 7);
    expect(calls.single.method, 'setKnockPayload');
    expect(calls.single.arguments['content'], contains('合成书 7'));
    final oldSend = tester.widget<ButtonStyleButton>(mangaActionButton('发给好友')).onPressed!;
    library.titlePrefix = '恢复书';
    service.refresh(restored: true);
    oldSend();
    await tester.pumpAndSettle();
    expect(shared, isNull);
    expect(find.text('书库已恢复，请返回重新选择'), findsOneWidget);
    expect(find.textContaining('重试'), findsNothing);
    expect(find.textContaining('合成书 7'), findsNothing);
    expect(find.textContaining('恢复书 7'), findsNothing);
    expect(find.text('发给好友'), findsNothing);
    expect(find.text('复制文字'), findsNothing);
    expect(find.text('碰一碰'), findsNothing);
    expect(tester.widget<CampusKnockShareScope>(find.byType(CampusKnockShareScope)).enabled, isFalse);
    expect(calls.map((call) => call.method), ['setKnockPayload', 'clearKnockPayload']);
    expect(reads, [[7]]);
    await tap(tester, '返回');
    expect(find.byType(MangaShareListSheet), findsNothing);
    await tap(tester, '打开');
    expect(reads, [[7], [7]]);
    expect(find.textContaining('恢复书 7'), findsOneWidget);
    expect(calls.last.method, 'setKnockPayload');
    expect(calls.last.arguments['content'], contains('恢复书 7'));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(calls.last.method, 'clearKnockPayload');
  });

  testWidgets('收到的书单只显示公开字段，不自动加载图片或访问图源，复制链接不触发搜源', (tester) async {
    final receiver = _Receiver(service, displayOrientation: display);
    const link = 'https://books.example.org/comic/1?chapter=8';
    final card = MangaReadingListShare(
      listTitle: '公开书单',
      createdAt: DateTime.utc(2026),
      items: const [
        MangaReadingListItem(title: '合成书 1', author: '合成作者', status: 1, chapterCount: 68, referenceUrl: link),
        MangaReadingListItem(title: '合成书 2'),
      ],
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    final copied = <String>[];
    final launched = <String>[];
    const urlLauncher = MethodChannel('plugins.flutter.io/url_launcher');
    messenger.setMockMethodCallHandler(urlLauncher, (call) async {
      launched.add(call.method);
      return true;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add(call.arguments['text'] as String);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(urlLauncher, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await open(tester, MangaSharedListPage(runtime: receiver, card: card));
    expect(find.text('合成书 1'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(find.byTooltip('在全局搜源中查找'), findsNWidgets(2));
    expect(find.byWidgetPredicate((w) => w is CampusIcon && w.icon == CampusIcons.back), findsOneWidget);
    expect(tester.widget<DotSeparatedText>(find.byType(DotSeparatedText)).text, '合成作者 · 连载中 · 68章');
    expect(find.text('books.example.org'), findsOneWidget);
    expect(find.textContaining('/comic/1'), findsNothing);
    final search = await tester.checkMangaTarget(find.ancestor(of: find.text('合成书 1'), matching: find.byType(InkWell)));
    final menu = await tester.checkMangaTarget(find.ancestor(of: find.byTooltip('链接操作'), matching: find.byType(IconButton)));
    expect(search.height, greaterThanOrEqualTo(64));
    expect(search.overlaps(menu), isFalse);
    expect(copied, isEmpty);
    expect(receiver.opens, 0);
    await tester.tap(find.byTooltip('链接操作'));
    await tester.pumpAndSettle();
    await tap(tester, '复制链接');
    expect(copied, [link]);
    expect(receiver.opens, 0);
    expect(display.guards, isEmpty);
    await tap(tester, '合成书 1');
    expect(receiver.opens, 1);
    expect(find.byType(MangaPinLockView), findsOneWidget);
    expect(service.mangaUnlocked, isFalse);
    expect(display.guards, [true]);
    expect(launched, isEmpty);
  });

  testWidgets('十二家追踪服务按实际能力分组', (tester) async {
    await open(tester, MangaTrackersPage(runtime: runtime, service: service));
    expect(find.text('直连追踪服务'), findsOneWidget);
    expect(find.text('自托管增强同步'), findsOneWidget);
    expect(find.text('迁移记录保留'), findsOneWidget);
    expect(find.text('连接'), findsNWidgets(6));
    expect(find.text('复用自托管连接，在书目详情手动回写进度。'), findsOneWidget);
    expect(find.text('只保留备份中的追踪记录，不参与同步。'), findsOneWidget);
    for (final provider in MangaTrackerProvider.values) {
      expect(find.text(provider.displayName), findsOneWidget);
      if (provider.preservedOnly) expect(find.text(provider.authorizationLimit), findsOneWidget);
    }
  });

  Future<void> previewSidecar(WidgetTester tester) async {
    const selector = MethodChannel('plugins.flutter.io/file_selector');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(selector, (_) async => ['synthetic']);
    addTearDown(() => messenger.setMockMethodCallHandler(selector, null));
    await open(tester, MangaBackupPage(runtime: runtime, service: service));
    await tap(tester, '恢复侧车');
    expect(find.textContaining('.tachibk 核对摘要'), findsOneWidget);
    expect(display.guards, [true]);
    expect(tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
    await tap(tester, '使用同步密钥');
    expect(display.guards, [true, false]);
    expect(library.digest, 'a' * 64);
    expect(find.textContaining('3 处阅读位置'), findsOneWidget);
    expect(library.restored, isFalse);
  }

  testWidgets('配套侧车预检汇总位置与覆盖范围，取消后保持原书库', (tester) async {
    library.backupMatches = true;
    await previewSidecar(tester);
    expect(find.text('侧车预检'), findsOneWidget);
    expect(find.textContaining('覆盖匹配的偏好与位置'), findsOneWidget);
    final revision = service.restoreRevision;
    await tap(tester, '取消');
    expect(library.restored, isFalse);
    expect(service.restoreRevision, revision);
  });

  testWidgets('恢复侧车只在预检后确认，摘要不匹配时明确提示', (tester) async {
    await previewSidecar(tester);
    expect(find.text('摘要不匹配'), findsOneWidget);
    expect(find.textContaining('与所选标准备份不配套'), findsOneWidget);
    library.failSchedule = true;
    final before = service.restoreRevision;
    await tap(tester, '仍然恢复');
    expect(library.restored, isTrue);
    expect(service.restoreRevision, before + 1);
    expect(find.text('已合并侧车数据，排程更新失败'), findsWidgets);
  });

  test('宽屏包含方形和展开屏，非居中铰链和无宽度折痕均隔离两页', () {
    final reader = _Reader();
    expect(MangaReaderLayout.usesDoublePages(reader, const Size(599, 600)), isFalse);
    expect(MangaReaderLayout.usesDoublePages(reader, const Size(600, 600)), isTrue);
    expect(MangaReaderLayout.usesDoublePages(reader, const Size(600, 820)), isTrue);
    expect(MangaReaderLayout.usesDoublePages(reader, const Size(540, 360)), isTrue);
    final layout = MangaReaderLayout(reader);
    for (final width in [25.0, 0.0]) {
      void redraw() => layout.layout(const Size(760, 800), 2, hingeWidth: width, hingeLeft: 320);
      for (final scale in [1.0, 2.0]) {
        redraw();
        layout.move(const Offset(10, 0), scale: scale, focalPoint: const Offset(520, 400));
        redraw();
        expect(layout.pages, hasLength(2));
        expect(layout.pages.first.bounds.right, lessThanOrEqualTo(320));
        expect(layout.pages.last.bounds.left, greaterThanOrEqualTo(320 + width));
        expect(layout.pages.every((p) => p.tiles.isNotEmpty), isTrue);
      }
    }
    reader.preferences = const MangaReaderPreferences(doublePageMode: MangaDoublePageMode.never);
    expect(MangaReaderLayout.usesDoublePages(reader, const Size(820, 800)), isFalse);
    reader.preferences = const MangaReaderPreferences(doublePageMode: MangaDoublePageMode.always);
    expect(MangaReaderLayout.usesDoublePages(reader, const Size(420, 800)), isTrue);
  });
}
