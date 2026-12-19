import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/device/manga_file_picker.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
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

class _Library extends Fake implements MangaWorkspacePort {
  final resolutions = <MangaSyncResolution?>[];
  final directions = <(bool, bool)>[];
  MangaWebDavConfig? saved;

  @override
  Future<void> saveWebDavConfig(MangaWebDavConfig config) async => saved = config;

  int generated = 0;
  String? imported;

  @override
  Future<MangaSyncKeyBackup> generateSyncKey() async {
    generated++;
    return MangaSyncKeyBackup(recoveryCode: 'SXDM-SYNTHETIC', fingerprint: '0123456789abcdef', createdAt: DateTime.utc(2026));
  }

  @override
  Future<void> importSyncKey(String recoveryCode) async {
    imported = recoveryCode;
  }

  bool restored = false;
  String? digest;

  @override
  Future<MangaWebDavSummary> webDavSummary() async => const MangaWebDavSummary(
    serverOrigin: 'https://books.example.org',
    configured: true,
    keyFingerprint: '0123456789abcdef',
    username: 'reader',
  );

  @override
  Future<MangaSyncOutcome> syncWebDav({
    bool pushOnly = false,
    bool pullOnly = false,
    MangaSyncResolution? resolution,
    MangaSyncConflict? confirmedConflict,
  }) async {
    resolutions.add(resolution);
    directions.add((pushOnly, pullOnly));
    if (resolution != null) return const MangaSyncOutcome(status: MangaSyncStatus.downloaded);
    return MangaSyncOutcome(
      status: MangaSyncStatus.conflict,
      conflict: MangaSyncConflict(
        remoteEtag: '"remote"',
        localEtag: '"local"',
        remoteMangaCount: 3,
        remoteChapterCount: 21,
        remoteCreatedAt: DateTime.utc(2026, 5),
        localMangaCount: 2,
        localChapterCount: 18,
      ),
    );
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
  }) async => [
    for (var i = 1; i <= 21; i++) MangaLibraryEntry(id: i, title: '合成书 $i', notes: '本地私密笔记', url: 'http://localhost/$i'),
  ];

  @override
  Future<MangaReadingListShare> buildPublicReadingList(Iterable<int> mangaIds, {String listTitle = '我的漫画书单'}) async =>
      MangaReadingListShare(
        listTitle: listTitle,
        createdAt: DateTime.utc(2026),
        items: [for (final id in mangaIds) MangaReadingListItem(title: '合成书 $id', chapterCount: 1)],
      );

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
        backupSha256: 'b' * 64,
        cipherSuite: 'AES',
        keyDerivation: 'HKDF',
        salt: [],
        nonce: [],
        authenticationTag: [],
        createdAt: DateTime.utc(2026),
      ),
      backupSha256Matches: false,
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
    restored = allowHashMismatch && useSyncKey && passphrase == null && expectedBackupSha256 == digest;
    return inspectSidecar(sidecarFile, expectedBackupSha256: expectedBackupSha256);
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

  testWidgets('同步显示指纹、匿名密码框，两端快照冲突等待明确合并', (tester) async {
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
    expect(display.guards, [true]);
    expect(find.byType(CampusPrivacyGuard), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('0123456789abcdef'), findsNothing);
    expect(find.text('推送'), findsNothing);
    expect(find.text('拉取'), findsNothing);
    await tap(tester, '密钥管理');
    expect(find.textContaining('0123456789abcdef'), findsOneWidget);
    await tap(tester, '服务器配置');
    expect(tester.widget<TextField>(find.byType(TextField).last).obscureText, isTrue);
    await tap(tester, '立即同步');
    expect(find.text('快照冲突'), findsOneWidget);
    expect(find.textContaining('ETag  "remote"'), findsOneWidget);
    expect(find.textContaining('ETag  "local"'), findsOneWidget);
    expect(find.textContaining('3 本，21 章'), findsOneWidget);
    expect(library.resolutions, [null]);
    await tap(tester, '以远端合并');
    expect(library.resolutions, [null, MangaSyncResolution.applyRemoteMerge]);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(display.guards, [true, false]);
  });

  testWidgets('单向推送和拉取收进同步操作，拉取先确认，冲突仍由用户处理', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tester.tap(find.byTooltip('同步操作'));
    await tester.pumpAndSettle();
    await tap(tester, '拉取');
    expect(library.resolutions, isEmpty);
    await tap(tester, '确认合并');
    expect(library.directions.single, (false, true));
    await tap(tester, '取消');
    expect(library.resolutions.last, MangaSyncResolution.cancel);
    await tester.tap(find.byTooltip('同步操作'));
    await tester.pumpAndSettle();
    await tap(tester, '推送');
    expect(library.directions.last, (true, false));
    await tap(tester, '取消');
    expect(library.resolutions.last, MangaSyncResolution.cancel);
  });

  testWidgets('兼容开关明确提示并发风险，切换服务器后撤销同意', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '服务器配置');
    await tap(tester, '兼容弱 ETag 网盘');
    expect(find.textContaining('同时写入'), findsOneWidget);
    await tap(tester, '开启兼容');
    await tap(tester, '保存配置');
    expect(library.saved!.allowWeakEtagCompat, isTrue);
    await tap(tester, '兼容弱 ETag 网盘');
    await tap(tester, '开启兼容');
    await tester.enterText(find.byType(TextField).first, 'https://other.example.org');
    await tap(tester, '保存配置');
    expect(library.saved!.allowWeakEtagCompat, isFalse);
  });

  testWidgets('冲突中使用远端先核对覆盖范围再执行', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '立即同步');
    await tap(tester, '使用远端');
    expect(find.textContaining('保留本机独有书目'), findsOneWidget);
    expect(library.resolutions, [null]);
    await tap(tester, '覆盖');
    expect(library.resolutions, [null, MangaSyncResolution.useRemote]);
  });

  testWidgets('已有密钥时先确认，恢复码只显示一次，切换服务器后清空密码', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '密钥管理');
    await tap(tester, '生成密钥');
    expect(library.generated, 0);
    await tap(tester, '确认替换');
    expect(library.generated, 1);
    expect(find.text('SXDM-SYNTHETIC'), findsOneWidget);
    expect(find.byType(CampusPrivacyGuard), findsOneWidget);
    await tap(tester, '我已保存');
    expect(find.text('SXDM-SYNTHETIC'), findsNothing);
    await tap(tester, '导入恢复码');
    await tap(tester, '确认替换');
    await tester.enterText(find.byType(TextField).last, 'SXDM-SYNTHETIC');
    await tap(tester, '导入');
    expect(library.imported, 'SXDM-SYNTHETIC');
    await tap(tester, '服务器配置');
    await tester.enterText(find.byType(TextField).last, 'synthetic-password');
    await tester.enterText(find.byType(TextField).first, 'https://other.example.org');
    expect(tester.widget<TextField>(find.byType(TextField).last).controller!.text, isEmpty);
  });

  testWidgets('仅本机模式即时阻止同步，私网、自动同步均需明确同意', (tester) async {
    await open(tester, MangaSyncPage(service: service, runtime: runtime));
    await tap(tester, '服务器配置');
    await tap(tester, '允许私有网络');
    expect(find.text('允许访问私有网络？'), findsOneWidget);
    await tap(tester, '取消');
    await tap(tester, '自动同步');
    expect(find.text('允许后台自动同步？'), findsOneWidget);
    await tap(tester, '取消');
    network.block();
    await tester.pumpAndSettle();
    expect(find.textContaining('仅本机模式已阻止'), findsOneWidget);
    await tap(tester, '立即同步');
    expect(library.resolutions, isEmpty);
  });

  testWidgets('公开分享选区不超过 20 本，预览与实际发送都只用脱敏卡片', (tester) async {
    await open(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showCampusSheet<void>(
              context: context,
              builder: (_) => MangaShareListSheet(runtime: runtime, service: service),
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tap(tester, '打开');
    for (var i = 1; i <= 21; i++) {
      await tap(tester, '合成书 $i');
    }
    expect(find.textContaining('已选 20 / 20'), findsOneWidget);
    expect(find.textContaining('最多选择 20 本'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tap(tester, '预览');
    expect(find.textContaining('我的漫画书单'), findsOneWidget);
    expect(find.textContaining('私密笔记'), findsNothing);
    expect(find.textContaining('localhost'), findsNothing);
    await tester.tap(find.byTooltip('关闭').last);
    await tester.pumpAndSettle();
    await tap(tester, '面对面蓝牙 / 好友分享');
    expect(shared!.items, hasLength(20));
  });

  testWidgets('详情分享只预览本书，不提供再次选书的入口', (tester) async {
    await open(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showCampusSheet<void>(
              context: context,
              builder: (_) => MangaShareListSheet(runtime: runtime, service: service, mangaId: 7),
            ),
            child: const Text('分享'),
          ),
        ),
      ),
    );
    await tap(tester, '分享');
    expect(find.text('分享本书'), findsOneWidget);
    expect(find.textContaining('合成书 7'), findsOneWidget);
    expect(find.text('合成书 1'), findsNothing);
    expect(find.textContaining('已选'), findsNothing);
    expect(find.textContaining('私密笔记'), findsNothing);
    expect(find.textContaining('localhost'), findsNothing);
    await tap(tester, '面对面蓝牙 / 好友分享');
    expect(shared!.items.single.title, '合成书 7');
  });

  testWidgets('收到的书单只显示公开字段，不自动加载图片或访问图源', (tester) async {
    await open(tester, MangaSharedListPage(runtime: runtime, card: await library.buildPublicReadingList([1])));
    expect(find.text('合成书 1'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(find.text('在全局搜源中查找'), findsOneWidget);
  });

  testWidgets('十二家追踪服务按实际能力分组', (tester) async {
    await open(tester, MangaTrackersPage(runtime: runtime, service: service));
    expect(find.text('直连追踪服务'), findsOneWidget);
    expect(find.text('自托管增强同步'), findsOneWidget);
    expect(find.text('迁移记录保留'), findsOneWidget);
    expect(find.text('连接账号'), findsNWidgets(6));
    for (final provider in MangaTrackerProvider.values) {
      expect(find.text(provider.displayName), findsOneWidget);
      if (provider.preservedOnly) expect(find.text(provider.unavailableReason), findsOneWidget);
    }
  });

  testWidgets('侧车预检通过隐私保护，摘要不匹配时必须再次确认', (tester) async {
    const selector = MethodChannel('plugins.flutter.io/file_selector');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(selector, (_) async => ['synthetic']);
    addTearDown(() => messenger.setMockMethodCallHandler(selector, null));
    await open(tester, MangaBackupPage(runtime: runtime, service: service));
    await tap(tester, '恢复侧车');
    expect(display.guards, [true]);
    expect(tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
    await tap(tester, '使用同步密钥');
    expect(display.guards, [true, false]);
    await tap(tester, '选择标准备份');
    await tap(tester, '选择侧车');
    expect(library.digest, 'a' * 64);
    expect(find.text('标准备份摘要不匹配'), findsOneWidget);
    expect(library.restored, isFalse);
    await tap(tester, '仍然恢复');
    expect(library.restored, isTrue);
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
