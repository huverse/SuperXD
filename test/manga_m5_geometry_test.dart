import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/font_pack.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_metrics.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_downloads_page.dart';
import 'package:superxd/toolbox/manga/manga_maintenance_controls.dart';
import 'package:superxd/toolbox/manga/manga_maintenance_page.dart';
import 'package:superxd/toolbox/manga/manga_more_view.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/manga_stats_page.dart';
import 'package:superxd/toolbox/manga/manga_sync_page.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart' show MangaSheet;

import 'form_layout_support.dart';
import 'manga_ui_support.dart';
import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

const _phone = Size(360, 800);
const _small = Size(320, 740);
const _wide = Size(840, 900);
const _sizes = [
  (_phone, 1.0), (_phone, 1.3), (_small, 1.0), (_small, 1.3), (_small, 2.0), (_wide, 1.0), (_wide, 1.3),
];
const _palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
const _title = '合成漫画的远行与归来';
const _second = '下一本书';

MangaDownloadTask _task(int id, MangaDownloadStatus status, [MangaDownloadFailureReason? reason]) =>
    MangaDownloadTask(
      chapterId: id, mangaId: id, instanceId: 'test', status: status, title: id == 1 ? _title : _second,
      chapterName: '第$id话', totalPages: 48, completedPages: 12, updatedAt: DateTime.utc(2026),
      failureReason: reason,
    );

class _Workspace extends Fake implements MangaWorkspacePort, MangaFilePickerPort {
  final events = StreamController<List<MangaDownloadTask>>.broadcast();
  final retries = <int>[];
  final cancelled = <int>[];
  @override
  Future<void> cancelDownload(int chapterId) async => cancelled.add(chapterId);
  final moves = <(int, int)>[];
  var tasks = [_task(1, MangaDownloadStatus.downloading), _task(2, MangaDownloadStatus.paused)];
  var usage = const MangaDownloadQuotaUsage(quotaBytes: 2 << 30, usedBytes: 1 << 30);
  var maintenance = const MangaMaintenancePreferences();
  var dav = const MangaWebDavSummary();

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() async* {
    yield tasks;
    yield* events.stream;
  }

  void replaceFirst(MangaDownloadTask task) {
    tasks = [task, ...tasks.skip(1)];
    events.add(tasks);
  }

  @override
  Future<List<MangaDownloadTask>> downloads() async => tasks;
  @override
  Future<void> retryDownload(int chapterId, {MangaDownloadTask? expected}) async => retries.add(chapterId);
  @override
  Future<void> moveDownload(int chapterId, int delta) async => moves.add((chapterId, delta));
  @override
  Future<MangaDownloadQuotaUsage> downloadQuota() async => usage;
  @override
  Future<MangaDownloadPreferences> downloadPreferences() async => const MangaDownloadPreferences();
  @override
  Future<List<MangaSourceDescriptor>> allSources() async => const [
    MangaSourceDescriptor(
      instanceId: 'test', sourceId: MihonSourceId(23), kind: MangaRuntimeKind.javascript, name: '合成图源',
    ),
  ];
  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings();
  @override
  Future<MangaLibraryPreferences> preferences() async => const MangaLibraryPreferences();
  @override
  Future<MangaReaderPreferences> readerPreferences() async => const MangaReaderPreferences();
  @override
  Future<MangaUpdatePreferences> updatePreferences() async => const MangaUpdatePreferences();
  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() async => [];
  @override
  Future<List<MangaCategory>> categories() async => const [MangaCategory(id: 1, name: '星图', order: 1)];
  @override
  Future<bool> hasMangaPin() async => false;
  @override
  Future<MangaMaintenancePreferences> maintenancePreferences() async => maintenance;
  @override
  Future<void> updateMaintenancePreferences(MangaMaintenanceEdit edit) async => maintenance = edit(maintenance);
  @override
  Future<List<MangaAutoBackupEntry>> autoBackups() async => [];
  @override
  Future<DateTime?> lastBackupExport() async => DateTime.utc(2026);
  @override
  Future<DateTime?> lastSidecarExport() async => null;
  @override
  Future<List<MangaBackupReviewItem>> reviewItems({int offset = 0, int limit = 100}) async => [];
  @override
  Future<MangaStorageLocation> storageLocation() async =>
      const MangaStorageLocation(mode: MangaStorageMode.external, displayPath: '合成目录');
  @override
  Future<int> localMangaBytes() async => 768 << 20;
  @override
  Future<MangaStorageBreakdown> storageBreakdown() async => const MangaStorageBreakdown(
    localBytes: 768 << 20, offlineBytes: 256 << 20, coverCacheBytes: 2, pageCacheBytes: 1,
    backupBytes: 80 << 20, databaseBytes: 48 << 20,
  );
  int discarded = 0;

  @override
  Future<List<MangaPickedFile>> pickFiles({bool multiple = false}) async =>
      [MangaPickedFile(name: '合成样本', file: File('sample'))];

  @override
  Future<MangaBackupPlan> inspectBackup(File file) async => MangaBackupPlan(
    report: BackupInspectReport(
      metadata: Backup(), mangaCount: 128, chapterCount: 6204, isGzip: true,
      expandedBytes: 2048, sourceIds: [], trackerIds: [],
    ),
    plan: (
      input: (opaqueHandle: 'example', sha256: 'a' * 64), revision: '1', generation: 1,
      estimatedBytes: 120 << 20, records: 128, missingSources: 3, conflicts: 2, conversions: 4,
    ),
  );

  @override
  Future<void> discardBackup(MangaBackupPlan plan) async => discarded++;

  @override
  Future<MangaSidecarInspectReport> inspectSidecar(
    File sidecarFile, {
    String? passphrase,
    bool useSyncKey = false,
    String? expectedBackupSha256,
  }) async {
    expect(expectedBackupSha256, 'a' * 64);
    expect(discarded, 2);
    return MangaSidecarInspectReport(
      meta: MangaSidecarMeta(
        version: 1, backupSha256: 'b' * 64, cipherSuite: 'AES', keyDerivation: 'HKDF',
        salt: [], nonce: [], authenticationTag: [], createdAt: DateTime.utc(2026),
      ),
      backupSha256Matches: false, bookSettingCount: 3, anchorCount: 30, readingDayCount: 180,
      keyMode: MangaSidecarKeyMode.recoveryKey,
    );
  }

  @override
  Future<List<MangaTrackerAccountSummary>> trackerAccounts() async => [];
  @override
  Future<List<MangaTrackerEntryView>> trackerEntries(int mangaId) async => [];
  @override
  Future<MangaWebDavSummary> webDavSummary() async => dav;
  @override
  Future<void> importSyncKey(String recoveryCode) async =>
      dav = MangaWebDavSummary(keyFingerprint: MangaSyncKey.parse(recoveryCode).fingerprint);
  @override
  Future<void> saveWebDavConfig(MangaWebDavConfig config) async {
    dav = MangaWebDavSummary(
      serverUrl: config.serverUrl, remotePath: config.remotePath, username: config.username,
      configured: true, keyFingerprint: dav.keyFingerprint,
    );
  }

  @override
  Future<MangaSyncOutcome> syncWebDav({
    bool pushOnly = false,
    bool pullOnly = false,
    MangaSyncResolution? resolution,
    MangaSyncConflict? confirmedConflict,
  }) async => resolution != null
      ? const MangaSyncOutcome(status: MangaSyncStatus.idle)
      : MangaSyncOutcome(
          status: MangaSyncStatus.conflict,
          conflict: MangaSyncConflict(
            remoteEtag: '"remote"', localEtag: '"local"', remoteMangaCount: 131, remoteChapterCount: 6310,
            localMangaCount: 128, localChapterCount: 6204, remoteCreatedAt: DateTime.utc(2026),
          ),
        );

  @override
  Future<MangaStatsSummary> statsSummary() async =>
      const MangaStatsSummary(books: 128, finished: 71, chapters: 6204, readChapters: 3019);

  @override
  Future<MangaReadingHeatmap> readingHeatmap({int days = 366, DateTime? now}) async {
    final rows = List.generate(days, (i) => MangaDailyReading(
      day: formatCampusDate(DateTime.utc(2024).add(Duration(days: i))),
      level: i % 5, pagesRead: i % 5,
    ));
    return MangaReadingHeatmap(
      days: rows, totalDurationMs: 123000, totalPagesRead: 730, totalChaptersCompleted: 45,
      activeDays: 292, currentStreak: 0, longestStreak: 4, generatedDay: rows.last.day,
    );
  }
}

Finder _key<T>(T value) => find.byKey(ValueKey(value));
Finder _taskRow(int id) => find.byWidgetPredicate((w) => w is CampusCardRow && w.key == ValueKey(id));
Finder _inside(Finder of, Finder child) => find.descendant(of: of, matching: child);
Finder _row(String title) => find.byWidgetPredicate((w) => w is CampusSettingRow && w.title == title, description: title);
Finder _button(String tooltip) => find.byWidgetPredicate((w) => w is IconButton && w.tooltip == tooltip, description: tooltip);
Finder _cta() => find.byWidgetPredicate((w) => w is FilledButton && w.style == campusProminent);

void _targets(Iterable<Rect> rects, String scene) {
  final prior = <Rect>[];
  for (final rect in rects) {
    expect(rect.shortestSide, greaterThanOrEqualTo(48 - 1e-6), reason: '$scene $rect');
    for (final other in prior) {
      expect(rect.overlaps(other), isFalse, reason: '$scene $rect / $other');
    }
    prior.add(rect);
  }
  expect(prior, isNotEmpty, reason: scene);
}

void _layout(WidgetTester tester, String scene, {Set<String>? problems}) {
  expect(tester.takeException(), isNull, reason: scene);
  // 外部提供的长书名最多两行，允许末尾省略。固定文案不许截断。
  final issues = scanTexts(tester).where((issue) => !(issue.kind == 'truncate' && issue.text == _title));
  if (problems == null) {
    expect(issues, isEmpty, reason: scene);
  } else {
    problems.addAll(issues.map((issue) => '$scene $issue'));
  }
  // 只量真正接收点击的控件，跳过按钮内的 InkWell 和整行开关下的原生滑块。
  final controls = find.byWidgetPredicate((w) =>
      w is OutlinedButton && w.enabled ||
      w is FilledButton && w.enabled ||
      w is TextButton && w.enabled ||
      w is IconButton && w.onPressed != null ||
      w is CampusSettingRow && w.onTap != null ||
      w is ReorderableDragStartListener && w.enabled);
  final rects = <Rect>[];
  for (final item in controls.evaluate()) {
    final box = item.renderObject! as RenderBox;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    // 滚动时探出半行是正常现象，先排除被裁掉的部分，再判断可见触区。
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport case final RenderBox view) {
      final visible = view.localToGlobal(Offset.zero) & view.size;
      if (visible.inflate(.5).intersect(rect) != rect) continue;
    }
    if (tester.hitTestOnBinding(rect.center).path.any((entry) => entry.target == box)) {
      rects.add(rect);
    }
  }
  _targets(rects, scene);
  expect(find.byType(CampusProminentSurface).evaluate().length, lessThanOrEqualTo(1), reason: scene);
  expect(_inside(find.byType(CampusSurface), find.byType(CampusGlassSurface)), findsNothing, reason: scene);
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

double _contrast(Color ink, Color background) {
  final a = Color.alphaBlend(ink, background).computeLuminance() + .05;
  final b = background.computeLuminance() + .05;
  return a >= b ? a / b : b / a;
}

class _CalendarPaint extends TestRecordingCanvas {
  final fills = <(Rect, Color)>[];
  final outlines = <Color>[];

  @override
  Rect getLocalClipBounds() => Rect.largest;

  @override
  void drawRRect(RRect rrect, Paint paint) {
    if (paint.style == PaintingStyle.fill) {
      fills.add((rrect.outerRect, paint.color));
    } else if (paint.strokeWidth == 1) {
      outlines.add(paint.color);
    }
  }
}

// L1.16 的主题与基准图零差异由集成时对照本轮 Git 基线核实，组件测试不改写基准。
void main() {
  late _Workspace workspace;
  late MangaService service;
  late MangaTestRuntime runtime;
  var loaded = false;

  setUp(() {
    workspace = _Workspace();
    service = MangaService(workspace: workspace, publisher: FakePublisher(), filePicker: workspace);
    runtime = MangaTestRuntime(service);
    addTearDown(workspace.events.close);
    addTearDown(service.dispose);
  });

  Future<void> open(
    WidgetTester tester,
    Widget child, {
    Size size = _phone,
    double scale = 1,
    CampusPalette? palette,
    bool serif = false,
    bool accessible = false,
  }) async {
    if (!loaded) {
      await loadCampusFonts(tester);
      await tester.runAsync(() async {
        final icons = FontLoader('packages/lucide_icons_flutter/Lucide');
        icons.addFont(rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'));
        await icons.load();
      });
      loaded = true;
    }
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    await tester.pumpWidget(MaterialApp(
      key: UniqueKey(),
      theme: campusTheme(palette: palette, fontFamily: serif ? fontPacks['serif']!.family : 'Maple Mono NF CN'),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale), accessibleNavigation: accessible),
        child: child!,
      ),
      home: child,
    ));
    await tester.pumpAndSettle();
  }

  Widget queue() => MangaDownloadsPage(runtime: runtime, service: service, onLibrary: () {});
  Widget settings() => MangaSettingsPage(service: service, runtime: runtime, onClearData: (_) async {});
  Widget download() => MangaDownloadSettingsPage(service: service, runtime: runtime);
  Widget storage() => MangaStorageSettingsPage(service: service, runtime: runtime);
  Widget maintenance() => MangaMaintenancePage(service: service, runtime: runtime);
  Widget sync() => MangaSyncPage(service: service, runtime: runtime);

  testWidgets('L1.1、3、4、12 下载按原因给出操作，配额越线、进度、异常和本次完成均不推动下一行', (tester) async {
    addTearDown(tester.view.reset);
    final problems = <String>{};
    for (final (size, scale) in _sizes) {
      final scene = '$size ×$scale';
      final first = _task(1, MangaDownloadStatus.downloading);
      workspace.tasks = [first, _task(2, MangaDownloadStatus.paused)];
      workspace.usage = const MangaDownloadQuotaUsage(quotaBytes: 2 << 30, usedBytes: 1 << 30);
      await open(tester, queue(), size: size, scale: scale);
      final title = find.text(_title);
      final anchor = tester.getRect(_taskRow(2));
      final titleColumn = find.ancestor(of: title, matching: find.byType(Column)).first;
      expect(tester.getSize(titleColumn).width, greaterThanOrEqualTo(size.width == 320 ? 128 : 168), reason: scene);
      final paragraph = tester.renderObject<RenderParagraph>(title);
      final measured = paragraph.textSize.height;
      expect(measured, lessThanOrEqualTo(paragraph.getMaxIntrinsicHeight(double.infinity) * 2 + .5), reason: scene);
      _layout(tester, scene, problems: problems);
      Future<void> replace(MangaDownloadTask task) async {
        workspace.replaceFirst(task);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(tester.getRect(_taskRow(2)), anchor, reason: '$scene ${task.status} ${task.failureReason}');
      }

      await replace(first.copyWith(totalPages: 1024, completedPages: 955));
      workspace.usage = const MangaDownloadQuotaUsage(quotaBytes: 2 << 30, usedBytes: 1900 << 20);
      await replace(first.copyWith(status: MangaDownloadStatus.paused));
      expect(find.text('清理离线'), findsOneWidget);
      for (final (reason, label, action) in [
        (MangaDownloadFailureReason.challengeRequired, '需验证', '进行验证'),
        (MangaDownloadFailureReason.unauthorized, '需登录', '更新登录'),
        (MangaDownloadFailureReason.rateLimited, '限流', '重试'),
        (MangaDownloadFailureReason.noSpace, '空间不足', '调高配额'),
        (MangaDownloadFailureReason.externalStorageUnavailable, '目录失效', '检查目录'),
        (MangaDownloadFailureReason.timeout, '失败', '重试'),
      ]) {
        await replace(_task(1, MangaDownloadStatus.failed, reason));
        _layout(tester, scene, problems: problems);
        final row = _taskRow(1);
        expect(_inside(row, find.widgetWithText(EndpointStatusPill, label)), findsOneWidget, reason: scene);
        final button = _inside(row, _button(action));
        expect(tester.widget<IconButton>(button).onPressed, isNotNull, reason: scene);
        _targets([tester.getRect(button), tester.getRect(_inside(row, _button('任务操作')))], scene);
        expect(find.text('全部重试'), reason == MangaDownloadFailureReason.timeout ? findsOneWidget : findsNothing);
        if (size == _phone && scale == 1 && (label == '需验证' || label == '需登录')) {
          await tester.tap(button.hitTestable());
          await tester.pumpAndSettle();
          expect(find.text('已处理，重试'), findsOneWidget);
          expect(workspace.retries, isEmpty);
          await _tap(tester, find.text('取消'));
        }
      }
      await replace(_task(1, MangaDownloadStatus.published));
      await replace(_task(1, MangaDownloadStatus.cancelled));
    }
    expect(problems, isEmpty);
  });

  testWidgets('排队时打开取消确认，下载中仍可取消，解析期间的调序也不丢失', (tester) async {
    addTearDown(tester.view.reset);
    final queued = _task(1, MangaDownloadStatus.queued);
    workspace.replaceFirst(queued);
    await open(tester, queue(), size: const Size(420, 1000));
    final menu = _inside(_taskRow(1), _button('任务操作'));
    await _tap(tester, menu);
    await _tap(tester, find.text('取消下载'));
    expect(find.text('取消下载？'), findsOneWidget);
    workspace.replaceFirst(queued.copyWith(status: MangaDownloadStatus.downloading));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('取消下载'));
    expect(workspace.cancelled, [1]);
    workspace.replaceFirst(queued.copyWith(status: MangaDownloadStatus.resolving));
    await tester.pumpAndSettle();
    await _tap(tester, menu);
    workspace.replaceFirst(queued.copyWith(status: MangaDownloadStatus.downloading));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('置底'));
    expect(workspace.moves.single, (1, MangaDownloadPreferences.maxTasks));
  });

  testWidgets('系统读屏直接下移，越过刚结束的章节，终态不提供移动动作', (tester) async {
    addTearDown(tester.view.reset);
    workspace.tasks.insert(1, _task(3, MangaDownloadStatus.paused));
    await open(tester, queue(), size: const Size(420, 1200), accessible: true);
    final labels = WidgetsLocalizations.of(tester.element(_taskRow(1)));
    final down = CustomSemanticsAction.getIdentifier(CustomSemanticsAction(label: labels.reorderItemDown));
    Future<void> move() async {
      final node = tester.getSemantics(_taskRow(1));
      expect(node.getSemanticsData().customSemanticsActionIds, contains(down));
      node.owner!.performAction(node.id, SemanticsAction.customAction, down);
      await tester.pumpAndSettle();
      expect(workspace.moves.last, (1, 1));
    }
    await move();
    workspace.tasks = [workspace.tasks.first, _task(3, MangaDownloadStatus.published), workspace.tasks.last];
    workspace.events.add(workspace.tasks);
    await tester.pumpAndSettle();
    expect(tester.getSemantics(_taskRow(3)).getSemanticsData().customSemanticsActionIds, isEmpty);
    await move();
    expect(workspace.moves, hasLength(2));
    expect(tester.getTopLeft(_taskRow(1)).dy, greaterThan(tester.getTopLeft(_taskRow(2)).dy));
  });

  testWidgets('L1.2 读屏按相邻未结束章移动，越过常驻终态时提交非零位移', (tester) async {
    addTearDown(tester.view.reset);
    workspace.tasks.insert(1, _task(3, MangaDownloadStatus.queued));
    await open(tester, queue(), size: const Size(420, 1200), accessible: true);
    workspace.tasks = [workspace.tasks.first, _task(3, MangaDownloadStatus.published), workspace.tasks.last];
    workspace.events.add(workspace.tasks);
    await tester.pumpAndSettle();
    for (final (id, action, delta) in [(1, '下移', 1), (1, '上移', -1)]) {
      await _tap(tester, _inside(_taskRow(id), _button('任务操作')));
      await _tap(tester, find.text(action));
      expect(workspace.moves.last, (id, delta));
      final order = [1, 2].map((id) => tester.getTopLeft(_taskRow(id)).dy).toList();
      expect(order.first > order.last, delta > 0);
      expect(tester.getTopLeft(_taskRow(3)).dy, inInclusiveRange(
        delta > 0 ? order.last : order.first, delta > 0 ? order.first : order.last,
      ));
    }
  });

  List<Widget> sections() => [
    MangaLibrarySettingsPage(runtime: runtime, service: service),
    MangaReaderGlobalSettingsPage(runtime: runtime, service: service),
    download(),
    MangaBrowseSettingsPage(runtime: runtime, service: service),
    MangaTrackerSettingsPage(runtime: runtime, service: service),
    storage(),
    MangaSecuritySettingsPage(runtime: runtime, service: service),
    MangaAdvancedSettingsPage(runtime: runtime, service: service, onClearData: (_) async {}),
  ];

  testWidgets('L1.5、6 八区逐行实测文字起点、行尾留白和按真实控件名称反查索引', (tester) async {
    addTearDown(tester.view.reset);
    final names = <String>{};
    for (final section in sections()) {
      await open(tester, section, size: _small, scale: 1.3);
      final rows = tester.widgetList<CampusSettingRow>(find.byType(CampusSettingRow));
      expect(rows, isNotEmpty, reason: '${section.runtimeType}');
      for (final row in rows) {
        final target = find.byWidget(row);
        final rect = tester.getRect(target);
        final scene = '${section.runtimeType} ${row.title}';
        names.add(row.title);
        expect(rect.height, greaterThanOrEqualTo(60), reason: scene);
        expect(find.ancestor(of: target, matching: find.byType(CampusSettingGroup)), findsWidgets, reason: scene);
        final label = tester.getRect(_inside(target, find.text(row.title)).first);
        expect(label.left - rect.left, closeTo(52, .5), reason: scene);
        final footer = row.trailing;
        if (footer != null || row.onTap != null && !row.destructive) {
          final end = _inside(target, footer == null ? find.byIcon(CampusIcons.next) : find.byWidget(footer));
          expect(rect.right - tester.getRect(end).right, closeTo(16, .5), reason: scene);
        }
      }
      _layout(tester, '${section.runtimeType}');
    }

    expect(names, containsAll(['竖屏列数', '默认阅读模式', '颜色滤镜', '自动更新书架', '默认图源语言',
      '管理追踪账号', '保留份数', '设置密码', '清除全部漫画数据']));
    await open(tester, settings(), size: _wide);
    final master = _key('manga-settings-master');
    final glow = _key('manga-setting-highlight');
    for (final name in names) {
      await tester.enterText(find.byType(TextField), name);
      await tester.pump();
      final results = _inside(master, _row(name));
      final count = name == '排除分类' ? 2 : 1;
      expect(results, findsNWidgets(count), reason: name);
      for (var i = 0; i < count; i++) {
        await tester.tap(results.at(i));
        await tester.pumpAndSettle();
        final target = _inside(glow, _row(name));
        expect(target, findsOneWidget, reason: name);
        expect(tester.widget<ColoredBox>(glow).color, CampusPalette.of(tester.element(glow)).selectedFill);
        final scroll = Scrollable.of(tester.element(target), axis: Axis.vertical);
        final viewport = tester.getRect(find.byWidget(scroll.widget));
        final rect = tester.getRect(target);
        expect(viewport.inflate(.5).intersect(rect), rect, reason: name);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('L1.5 搜索定位跨 720、839、840 断点在第一帧命中，双栏独立滚动', (tester) async {
    addTearDown(tester.view.reset);
    final master = _key('manga-settings-master');
    final glow = _key('manga-setting-highlight');
    for (final width in [320.0, 720.0, 839.0, 840.0, 1160.0]) {
      await open(tester, settings(), scale: width == 320 ? 2 : 1.3, size: Size(width, 740));
      final wide = width >= 840;
      expect(tester.getSize(master).width, wide ? 320 : width.clamp(0, 620));
      await tester.enterText(find.byType(TextField), '保留份数');
      await tester.pumpAndSettle();
      final result = wide ? _inside(master, _row('保留份数')) : _row('保留份数');
      await tester.tap(result);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 480));
      await tester.pump();
      final page = find.byType(MangaStorageSettingsPage);
      final target = _inside(page, _row('保留份数'));
      expect(target.hitTestable(), findsOneWidget, reason: '$width');
      expect(tester.getRect(glow).overlaps(tester.getRect(target)), isTrue);
      final scroll = Scrollable.of(tester.element(target), axis: Axis.vertical);
      final viewport = tester.getRect(find.byWidget(scroll.widget));
      final row = tester.getRect(target);
      expect(viewport.width, lessThanOrEqualTo(620));
      expect(row.top - viewport.top, closeTo((viewport.height - row.height) / 3, 1), reason: '$width');
      if (wide) {
        final left = Scrollable.of(tester.element(result), axis: Axis.vertical);
        final offset = left.position.pixels;
        scroll.position.jumpTo(0);
        await tester.pumpAndSettle();
        expect(left.position.pixels, offset);
        expect(scroll.position.pixels, 0);
      }
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(glow, findsNothing);
    }
  });

  testWidgets('L1.12、13 320 双倍字号时多选标题完整，清空和关闭互不遮挡', (tester) async {
    addTearDown(tester.view.reset);
    await open(tester, MangaBrowseSettingsPage(service: service, runtime: runtime), size: _small, scale: 2);
    await _tap(tester, _row('默认图源语言'));
    final sheet = find.byType(MangaSheet);
    final title = _inside(sheet, find.text('默认图源语言'));
    final clear = _inside(sheet, find.bySubtype<TextButton>());
    final close = _inside(sheet, _button('关闭'));
    expect(tester.renderObject<RenderParagraph>(title).didExceedMaxLines, isFalse);
    expect(tester.getRect(title).overlaps(tester.getRect(clear)), isFalse);
    _targets([tester.getRect(clear), tester.getRect(close)], '多选标题栏');
    expect(tester.takeException(), isNull);
    await _tap(tester, close);
    expect(sheet, findsNothing);
  });

  testWidgets('L1.7–9、12 服务器草稿直达密钥、保留字段，四个主按钮和密码眼标均可触达', (tester) async {
    addTearDown(tester.view.reset);
    await open(tester, sync(), size: _small, scale: 1.3);
    Future<void> next(String label) async {
      final button = _cta();
      expect(_inside(button, find.text(label)), findsOneWidget);
      await tester.checkMangaTarget(button);
      await _tap(tester, button);
    }

    await next('填写服务器');
    final fields = find.byType(TextField);
    const draft = ['https://books.example.org', '/shelf/', 'demo', 'synthetic'];
    for (final (i, value) in draft.indexed) {
      await tester.enterText(fields.at(i), value);
      await tester.pumpAndSettle();
    }
    for (final (label, hidden) in [('显示密码', true), ('隐藏密码', false)]) {
      final eye = _button(label);
      expect(tester.widget<TextField>(fields.last).obscureText, hidden);
      await tester.checkMangaTarget(eye);
      await _tap(tester, eye);
    }
    // 原生侧滑防重入及 PIN 清栈的回归在 manga_m6_ui_test.dart。
    for (final system in [false, true]) {
      if (system) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      } else {
        await _tap(tester, _button('返回'));
      }
      expect(find.text('放弃未保存的配置？'), findsOneWidget);
      await _tap(tester, find.text('继续编辑'));
      expect(tester.widgetList<TextField>(fields).map((w) => w.controller!.text), draft);
    }
    await next('设置加密密钥');
    await _tap(tester, find.text('生成密钥'));
    expect(find.text('保存一次性恢复码'), findsOneWidget);
    expect(workspace.dav.keyFingerprint, isEmpty);
    await _tap(tester, find.text('我已保存'));
    expect(workspace.dav.keyFingerprint, isNotEmpty);
    expect(tester.widgetList<TextField>(fields).map((w) => w.controller!.text), draft);
    await next('保存配置');
    expect(tester.widget<TextField>(fields.last).controller!.text, isEmpty);
    await next('立即同步');
    expect(find.text('校验信息'), findsOneWidget);
    expect(find.textContaining('ETag  "remote"'), findsNothing);
    final choices = [for (final label in ['合并两端', '以远端为准', '以本机为准']) mangaActionButton(label)];
    _targets(choices.map(tester.getRect), '冲突选择');
    await _tap(tester, choices.last);
    expect(find.text('确认覆盖远端？'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    await _tap(tester, find.text('生成密钥'));
    expect(find.text('替换当前密钥？'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('320 Maple 1.3 长日期展开校验信息，四个冲突按钮完整，取消固定在滚动区外', (tester) async {
    addTearDown(tester.view.reset);
    workspace.dav = MangaWebDavSummary(
      configured: true, serverUrl: 'https://books.example.org', keyFingerprint: '0123456789abcdef',
      lastSyncedAt: DateTime.utc(2026, 12, 28, 1, 12),
    );
    await open(tester, sync(), size: _small, scale: 1.3);
    await _tap(tester, find.text('立即同步'));
    final sheet = find.byType(MangaSheet);
    final cancel = mangaActionButton('取消');
    final button = tester.getRect(cancel);
    expect(find.ancestor(of: cancel, matching: find.byType(SingleChildScrollView)), findsNothing);
    for (final expand in [false, true]) {
      if (expand) {
        await _tap(tester, find.text('校验信息'));
        final scroll = Scrollable.of(tester.element(find.text('校验信息')), axis: Axis.vertical).position;
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(find.textContaining('ETag  "remote"').hitTestable(), findsOneWidget);
      }
      expect(tester.getRect(cancel), button);
      expect(tester.getRect(sheet).bottom - button.bottom, greaterThanOrEqualTo(16));
      for (final label in ['合并两端', '以远端为准', '以本机为准', '取消']) {
        final target = mangaActionButton(label);
        expect(target.hitTestable(), findsOneWidget);
        final rect = tester.getRect(target);
        expect(tester.getRect(sheet).intersect(rect), rect);
        expect(tester.getRect(_inside(sheet, find.byType(SingleChildScrollView))).bottom, lessThanOrEqualTo(rect.top));
      }
    }
  });

  testWidgets('L1.9、12 窄屏真实字体下三段预检和侧车不匹配确认可见可点，取消释放副本', (tester) async {
    addTearDown(tester.view.reset);
    await open(tester, MangaBackupPage(runtime: runtime, service: service), size: _small, scale: 1.3);
    await _tap(tester, mangaActionButton('恢复备份'));
    for (final label in ['将恢复', '需要留意', '涉及 3 个图源，恢复后需重新接入', '需要约 120 MiB 临时空间', '不会生效']) {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      expect(target.hitTestable(), findsOneWidget);
    }
    expect(find.textContaining('影子库'), findsNothing);
    await tester.checkMangaTarget(mangaActionButton('确认恢复'));
    await _tap(tester, find.text('取消'));
    expect(workspace.discarded, 1);
    await _tap(tester, mangaActionButton('恢复侧车'));
    await _tap(tester, find.text('使用同步密钥'));
    expect(find.text('摘要不匹配'), findsOneWidget);
    expect(find.textContaining('与所选标准备份不配套'), findsOneWidget);
    await tester.checkMangaTarget(mangaActionButton('仍然恢复'));
    await _tap(tester, find.text('取消'));
    expect(service.restoreRevision, 0);
  });

  testWidgets('L1.9、10 双入口维护项按同名、同显隐和最新授权联动，外部副本两次披露', (tester) async {
    addTearDown(tester.view.reset);
    for (final page in [download(), maintenance()]) {
      workspace.maintenance = const MangaMaintenancePreferences();
      await open(tester, page);
      if (page is MangaMaintenancePage) {
        expect(find.text('先开启任一自动任务'), findsOneWidget);
        expect(find.text('未运行'), findsNWidgets(4));
        expect(find.text(mangaBackupMirrorNotice), findsNWidgets(2));
        expect(find.ancestor(of: find.text('暂无私有备份'), matching: find.byType(CampusSurface)), findsNothing);
      }
      expect(_row('更新间隔'), findsNothing);
      await _tap(tester, _row('新章自动下载'));
      expect(workspace.maintenance.autoUpdate, isTrue);
      expect(workspace.maintenance.autoDownloadNewChapters, isTrue);
      expect(_row('更新间隔'), findsOneWidget);
      await _tap(tester, _row('自动更新书架'));
      expect(workspace.maintenance.autoDownloadNewChapters, isFalse);
      expect(_row('更新间隔'), findsNothing);
      // 此时授权被另一个入口撤回，旧页面的下载开关不能反向恢复授权。
      workspace.maintenance = const MangaMaintenancePreferences(autoUpdate: true);
      await open(tester, page);
      workspace.maintenance = const MangaMaintenancePreferences();
      await _tap(tester, _row('新章自动下载'));
      expect(workspace.maintenance.enabled, isFalse);
      expect(workspace.maintenance.autoDownloadNewChapters, isFalse);
    }
    final labels = <String>{};
    for (final page in [download(), storage(), MangaTrackerSettingsPage(service: service, runtime: runtime)]) {
      await open(tester, page);
      labels.addAll(tester.widgetList<CampusSettingRow>(find.byType(CampusSettingRow)).map((row) => row.title));
    }
    await open(tester, maintenance());
    for (final item in MangaMaintenanceSetting.values.where((item) => item.parent == null)) {
      final title = item.labelFor(MangaStorageMode.external);
      expect(labels, contains(title));
      expect(_row(title), findsOneWidget);
    }
  });

  testWidgets('L1.11、12 真实字形下全年日期全可见，逐日读屏触区覆盖 366 天且互不重叠', (tester) async {
    addTearDown(tester.view.reset);
    final overview = _key('manga-heatmap-overview');
    final grid = _key('manga-heatmap');
    for (final (size, scale) in [..._sizes, (const Size(720, 840), 1.3)]) {
      final scene = '$size ×$scale';
      await open(tester, MangaStatsPage(service: service), size: size, scale: scale);
      final box = await tester.checkMangaTarget(overview);
      final overviewPaint = tester.widget<CustomPaint>(overview).painter!;
      expect(overviewPaint.semanticsBuilder, isNull);
      final days = _CalendarPaint();
      overviewPaint.paint(days, box.size);
      expect(days.fills, hasLength(366));
      final columns = days.fills.map((entry) => entry.$1.left).toSet();
      expect(columns, hasLength(size.width >= 720 ? 53 : 27));
      final bounds = Offset.zero & box.size;
      for (final (rect, _) in days.fills) {
        expect(bounds.intersect(rect), rect, reason: scene);
      }
      final semantics = tester.widget<CustomPaint>(grid).painter!.semanticsBuilder!(tester.getSize(grid));
      expect(semantics, hasLength(366));
      _targets(semantics.map((item) => item.rect), scene);
      _layout(tester, scene);
    }
  });

  testWidgets('L1.12、13、15 真实字体覆盖更多、八区、工具页与空态，触区完整且内容区不叠玻璃', (tester) async {
    addTearDown(tester.view.reset);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    workspace.tasks = [];
    final more = MangaMoreView(
      service: service, runtime: runtime, active: true, incognito: false, onBack: () {}, onLibrary: () {},
      onClearing: (_) {}, controller: controller, overview: const MangaModuleOverview(totalCount: 128),
    );
    final tracker = MangaBookTrackPage(
      runtime: runtime, service: service,
      book: MangaRecord(id: 1, data: BackupManga(source: MihonSourceId.local, url: 'local', title: '星图')),
    );
    final problems = <String>{};
    final pages = [
      more, settings(), ...sections(), MangaTrackersPage(runtime: runtime, service: service),
      tracker, sync(), MangaBackupPage(runtime: runtime, service: service), maintenance(), queue(),
    ];
    for (final (size, scale) in _sizes) {
      for (final page in pages) {
        final scene = '${page.runtimeType} $size ×$scale';
        await open(tester, page, size: size, scale: scale);
        _layout(tester, scene, problems: problems);
        if (page == more) {
          final taps = _inside(find.byType(CampusMetrics), find.byType(InkWell));
          expect(taps, findsNWidgets(4));
          _targets([for (var i = 0; i < 4; i++) tester.getRect(taps.at(i))], scene);
          expect(find.text('今天还没读'), findsOneWidget);
        }
        if (page == tracker || page is MangaDownloadsPage) {
          final label = page == tracker ? '还没有连接追踪服务' : '暂无下载任务';
          expect(find.text(label), findsOneWidget);
          expect(find.ancestor(of: find.text(label), matching: find.byType(CampusSurface)), findsNothing);
          await tester.checkMangaTarget(mangaActionButton(page == tracker ? '连接服务' : '去书架'));
        }
        final scroll = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);
        if (scale == 2 && page is! MangaBackupPage) {
          final position = tester.state<ScrollableState>(scroll.first).position;
          for (var pass = 0; position.extentAfter > .5 && pass < 20; pass++) {
            position.jumpTo((position.pixels + position.viewportDimension * .8).clamp(0, position.maxScrollExtent));
            await tester.pumpAndSettle();
            _layout(tester, scene, problems: problems);
          }
          expect(position.extentAfter, lessThanOrEqualTo(.5), reason: scene);
        }
        if (page is MangaBackupPage) {
          for (final kind in ['备份', '侧车']) {
            final left = mangaActionButton('导出$kind');
            final right = mangaActionButton('恢复$kind');
            await tester.scrollUntilVisible(left, 200, scrollable: scroll);
            await tester.pumpAndSettle();
            final a = tester.getRect(left);
            final b = tester.getRect(right);
            expect(a.center.dx, lessThan(b.center.dx));
            expect(a.center.dy, closeTo(b.center.dy, .5));
            _targets([a, b], scene);
            _layout(tester, scene, problems: problems);
          }
        }
      }
    }
    for (final page in [more, queue(), settings(), download(), storage(), sync(), maintenance()]) {
      await open(tester, page, size: _small, scale: 1.3, serif: true, palette: CampusPalette.darkValues.first);
      _layout(tester, '衬线 ${page.runtimeType}', problems: problems);
    }
    expect(problems, isEmpty);
  });

  testWidgets('L1.14 八套配色按实际卡底、进度条、胶囊、占用段与全年画笔验算对比度', (tester) async {
    addTearDown(tester.view.reset);
    expect(_palettes, hasLength(8));
    workspace.usage = const MangaDownloadQuotaUsage(quotaBytes: 2 << 30, usedBytes: 1900 << 20);
    workspace.tasks = [
      _task(1, MangaDownloadStatus.downloading),
      _task(2, MangaDownloadStatus.failed, MangaDownloadFailureReason.challengeRequired),
      _task(3, MangaDownloadStatus.failed, MangaDownloadFailureReason.timeout),
      _task(4, MangaDownloadStatus.paused),
    ];
    for (final palette in _palettes) {
      final scene = '${palette.id} ${palette.brightness}';
      void check(Color color, Color background, double minimum) {
        expect(background.a, 1);
        expect(_contrast(color, background), greaterThanOrEqualTo(minimum), reason: '$scene $color / $background');
      }
      Iterable<Color> card(Finder target) sync* {
        final surface = find.ancestor(of: target, matching: find.byType(CampusSurface));
        final Color fill;
        if (surface.evaluate().isNotEmpty) {
          fill = tester.widget<Material>(_inside(surface.first, find.byType(Material)).first).color!;
        } else {
          final sliver = find.ancestor(of: target, matching: find.byType(DecoratedSliver)).first;
          fill = (tester.widget<DecoratedSliver>(sliver).decoration as ShapeDecoration).color!;
        }
        expect(fill, campusSurfaceFill(tester.element(target)));
        for (final bg in [palette.backgroundTop, palette.backgroundBottom]) {
          yield Color.alphaBlend(fill, bg);
        }
      }
      Color ink(Finder target) => tester.renderObject<RenderParagraph>(target).text.style!.color!;

      await open(tester, queue(), size: const Size(420, 1500), palette: palette);
      final bars = find.byType(LinearProgressIndicator);
      expect(bars.evaluate().length, greaterThanOrEqualTo(2), reason: scene);
      final colors = <Color>{};
      for (final bar in tester.widgetList<LinearProgressIndicator>(bars)) {
        colors.add(bar.color!);
        expect(tester.getSize(find.byWidget(bar)).height, 4);
        expect(bar.borderRadius, isNotNull);
        for (final bg in card(find.byWidget(bar))) {
          check(bar.color!, Color.alphaBlend(bar.backgroundColor!, bg), 3.72);
        }
      }
      expect(colors, containsAll([palette.accentText, palette.attentionText]));
      final labels = <String>{};
      for (final pill in tester.widgetList<EndpointStatusPill>(find.byType(EndpointStatusPill))) {
        labels.add(pill.label);
        final target = find.byWidget(pill);
        final shape = tester.widget<DecoratedBox>(_inside(target, find.byType(DecoratedBox)).first);
        final base = (shape.decoration as ShapeDecoration).color!;
        final icon = tester.widget<CampusIcon>(_inside(target, find.byType(CampusIcon)));
        final label = _inside(target, find.text(pill.label));
        expect(base, Color.alphaBlend(pill.tone.withValues(alpha: .08), palette.surface));
        check(ink(label), base, 4.5);
        check(icon.color!, base, 3);
      }
      expect(labels, containsAll(['需验证', '失败', '已暂停']));

      await open(tester, storage(), palette: palette);
      final bar = _key('manga-storage-usage');
      expect(tester.getSize(bar).height, 12);
      final segments = [for (var i = 0; i < 3; i++) _key('manga-storage-segment-$i')];
      final rects = segments.map(tester.getRect).toList();
      expect(rects[1].width, 4);
      expect(rects.first.left, tester.getTopLeft(bar).dx);
      expect(rects.last.right, closeTo(tester.getBottomRight(bar).dx, .01));
      for (final (i, segment) in segments.indexed) {
        if (i > 0) expect(rects[i].left - rects[i - 1].right, closeTo(2, .01));
        final color = tester.widget<ColoredBox>(_inside(segment, find.byType(ColoredBox))).color;
        expect(color, [palette.accentText, palette.attentionText, palette.onSurfaceVariant][i]);
        final label = find.text(['漫画内容 1 GiB', '缓存 3 B', '备份与数据库 128 MiB'][i]);
        for (final bg in card(segment)) {
          check(color, bg, 3);
          check(ink(label), bg, 4.5);
        }
      }
      expect(find.text('共 1.1 GiB'), findsOneWidget);
      await open(tester, MangaStatsPage(service: service), palette: palette);
      final overview = _key('manga-heatmap-overview');
      final canvas = _CalendarPaint();
      tester.widget<CustomPaint>(overview).painter!.paint(canvas, tester.getSize(overview));
      expect(canvas.fills.map((entry) => entry.$2).toSet(), hasLength(5));
      expect(canvas.outlines, hasLength(292));
      final outline = canvas.outlines.toSet().single;
      expect(outline.toARGB32(), palette.accentText.toARGB32());
      for (final bg in card(overview)) {
        check(outline, Color.alphaBlend(canvas.fills.first.$2, bg), 3.72);
      }
      await open(tester, MangaTrackersPage(runtime: runtime, service: service), palette: palette);
      final connect = find.text('连接').first;
      for (final bg in card(connect)) {
        check(ink(connect), bg, 4.5);
      }
    }
  });
}
