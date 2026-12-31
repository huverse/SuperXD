import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/device/manga_file_picker.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_tachibk_codec.dart';
import 'package:superxd/playground/playground_store.dart';
import 'package:superxd/router.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/download/toolbox_download_manager.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_viewport.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_page.dart';
import 'package:superxd/toolbox/toolbox_resource_manager.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';
import 'package:superxd/toolbox/toolbox_store.dart';

import 'fixture_campus_gateway.dart';
import 'manga_detail_checks.dart' as detail;
import 'manga_library_checks.dart' as shelf;
import 'page_fixture_support.dart';
import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

class _Gate implements FeatureGate {
  bool enabled = mangaFlag.fallback;

  @override
  bool isOn(FeatureFlag flag) => flag == mangaFlag && enabled;

  @override
  Stream<void> get changes => const Stream.empty();
}

class _Publisher extends FakePublisher {
  final reading = Completer<void>();
  String? mime;
  List<int>? data;

  @override
  Future<Uri?> publishExternal({required String source, required String filename, required String mimeType}) {
    mime = mimeType;
    data = File(source).readAsBytesSync();
    if (!reading.isCompleted) reading.complete();
    return super.publishExternal(source: source, filename: filename, mimeType: mimeType);
  }
}

const _codec = MangaTachibkCodec();
const _title = '合成星图';
const _other = '合成潮汐';
const _part = '第一话 起航';
const _part2 = '第二话 到岸';

Backup _sample() => Backup(
  backupCategories: const [BackupCategory(id: 3, name: '短篇', order: 7)],
  backupManga: [
    BackupManga(
      source: MihonSourceId.local,
      url: 'star',
      title: _title,
      author: '作者甲',
      genre: ['科幻'],
      initialized: true,
      chapters: [
        BackupChapter(
          url: 'star/1',
          name: _part,
          chapterNumber: 1,
          lastPageRead: 7,
          volume: '1',
          scanlators: ['甲组'],
          sourceOrder: 1,
        ),
        BackupChapter(url: 'star/2', name: _part2, chapterNumber: 2, volume: '1'),
      ],
      categories: [7],
      history: const [
        BackupHistory(url: 'star/1', lastRead: 1700000000000, readDuration: 1200),
        BackupHistory(url: 'star/2', lastRead: 1700100000000, readDuration: 2300),
      ],
    ),
    BackupManga(source: MihonSourceId.local, url: 'sea', title: _other, author: '作者乙'),
  ],
  backupExtensionStores: const [
    BackupExtensionStore(
      name: '待审测试仓库',
      indexUrl: 'https://example.invalid/list',
      contactWebsite: 'https://example.invalid',
      signingKey: 'synthetic-signing-key',
    ),
  ],
  backupPreferences: const [
    BackupPreference(key: '__PRIVATE_example', value: StringPreferenceValue('synthetic-private-value')),
  ],
);

// 真实文件 I/O 和假时钟交替推进。只靠 pumpAndSettle 无法等待备份流或数据库。
Future<void> _until(WidgetTester tester, bool Function() ready, String reason) async {
  for (var i = 0; !ready() && i < 750; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 4)));
    await tester.pump(const Duration(milliseconds: 32));
  }
  expect(ready(), isTrue, reason: reason);
}

Future<void> _see(WidgetTester tester, Finder target) async {
  await _until(tester, () => target.evaluate().length == 1, '等待 $target');
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 550));
  await tester.pump();
  expect(target, findsOneWidget);
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await _see(tester, target);
  if (target.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(target);
    await tester.pump();
  }
  await tester.tap(target);
  await tester.pump();
}

// 工作区队列在组件测试的假时钟里创建。后续查询和关闭要继续推进同一个时钟。
Future<T> _resolve<T>(WidgetTester tester, Future<T> task) async {
  late T result;
  var done = false;
  (Object, StackTrace)? failure;
  unawaited(
    task.then(
      (value) {
        result = value;
        done = true;
      },
      onError: (Object error, StackTrace stack) {
        failure = (error, stack);
        done = true;
      },
    ),
  );
  await _until(tester, () => done, '等待工作区完成');
  if (failure case (final error, final stack)) Error.throwWithStackTrace(error, stack);
  return result;
}

void main() {
  detail.main();
  shelf.main();
  group('漫画工作区', _integration);
}

void _integration() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const selector = MethodChannel('plugins.flutter.io/file_selector');
  const nativePicker = MethodChannel('superxd/manga_files');
  late Directory root;
  late Directory cache;
  late Directory manga;
  late File backup;
  late _Publisher publisher;
  late ToolboxRuntime runtime;
  late _Gate gate;
  late bool discarded;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-ui-');
    addTearDown(() => root.delete(recursive: true));
    cache = await Directory(p.join(root.path, 'cache')).create();
    final base = await Directory(p.join(root.path, 'toolbox')).create();
    manga = Directory(p.join(base.path, 'manga'));
    backup = File(p.join(root.path, 'sample.tachibk'));
    await _codec.encode(_sample()).pipe(backup.openWrite());
    messenger.setMockMethodCallHandler(paths, (_) async => cache.path);
    messenger.setMockMethodCallHandler(selector, (_) async => [backup.path]);
    addTearDown(() {
      messenger.setMockMethodCallHandler(paths, null);
      messenger.setMockMethodCallHandler(selector, null);
      messenger.setMockMethodCallHandler(nativePicker, null);
    });
    final store = await ToolboxStore.open(p.join(base.path, 'toolbox.db'));
    publisher = _Publisher();
    final downloads = ToolboxDownloadManager(
      store: store,
      transfer: FakeTransfer(),
      publisher: publisher,
      directory: Directory(p.join(base.path, 'downloads')),
      resources: ToolboxResourceManager(
        directory: Directory(p.join(base.path, 'resources')),
        store: store,
        specifications: const {},
      ),
    );
    await downloads.initialize();
    discarded = false;
    gate = _Gate();
    runtime = ToolboxRuntime.testing(
      catalog: toolboxCatalog,
      downloads: downloads,
      base: base,
      store: store,
      features: gate,
      mangaFilePicker: const DeviceMangaFilePicker(),
      openMangaWorkspace: (directory, {cacheDirectory}) => openMangaGatewayWorkspace(
        directory,
        cacheDirectory: cacheDirectory,
        vault: MemoryMangaRemoteVault(),
        network: null,
      ),
      pickImage: ({required source, required maxSide, required quality}) async {
        final file = await File('test/fixtures/manga_native/page.png').copy(p.join(cache.path, 'cover.png'));
        return (
          path: file.path,
          discard: () async {
            await file.delete();
            discarded = true;
          },
        );
      },
    );
  });

  void checkPage(String name, WidgetTesterCallback check) {
    testWidgets(name, (tester) async {
      try {
        await check(tester);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await _resolve(tester, runtime.close());
      }
    });
  }

  MangaService service() => runtime.peekService<MangaService>('manga')!;

  Future<void> populate() async {
    final workspace = (await runtime.service<MangaService>('manga')).workspace;
    final plan = await workspace.inspectBackup(backup);
    try {
      await workspace.restoreBackup(plan);
    } finally {
      await workspace.discardBackup(plan);
    }
  }

  Finder cover(String title) => find.ancestor(of: find.text(title), matching: find.byType(MangaCoverTile));

  Future<void> open(WidgetTester tester, {bool seed = true, bool narrow = false}) async {
    gate.enabled = true;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = narrow ? const Size(360, 730) : const Size(412, 880);
    addTearDown(tester.view.reset);
    if (seed) await _resolve(tester, populate());
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(narrow ? 1.3 : 1)),
          child: child!,
        ),
        home: Builder(builder: runtime.module('manga')!.builder!),
      ),
    );
    await _see(tester, find.text(seed ? _title : '书架还是空的'));
  }

  checkPage('免教务登录，默认开启且关闭开关后退回百宝箱，左滑确认只清漫画', (tester) async {
    final accounts = FixtureAccounts(FixtureCampusGateway(readText: (_) async => fail('漫画无需教务数据')), signedIn: false);
    addTearDown(accounts.dispose);
    final session = AppSession(accounts);
    addTearDown(session.dispose);
    await session.restore();
    final playground = PlaygroundStore.memory();
    addTearDown(playground.dispose);
    final router = buildRouter(
      session: session,
      services: AppServices(features: gate),
      toolbox: runtime,
      playground: playground,
    );
    addTearDown(router.dispose);
    expect(mangaFlag.fallback, isTrue);
    expect(runtime.module('manga')!.flag, mangaFlag);
    gate.enabled = false;
    router.go('/toolbox/manga');
    await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: router));
    await tester.pumpAndSettle();
    expect(find.byType(ToolboxPage), findsOneWidget);
    expect(find.text('漫画'), findsNothing);
    expect(manga.existsSync(), isFalse);
    gate.enabled = true;
    await _resolve(tester, populate());
    router.go('/toolbox/manga');
    await _see(tester, find.text(_title));
    expect(find.byType(MangaPage), findsOneWidget);
    expect(session.loggedIn, isFalse);
    await _tap(tester, find.text('历史'));
    await _see(tester, find.byTooltip('搜索历史'));
    await _tap(tester, find.byTooltip('返回'));
    await _see(tester, find.text('漫画'));
    await tester.drag(find.text('漫画'), const Offset(-250, 0));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('清除数据'));
    await _see(tester, find.text('清除漫画的数据？'));
    expect(File(p.join(manga.path, 'manga.db')).existsSync(), isTrue);
    await _tap(tester, find.text('清除'));
    await _see(tester, find.text('已清除漫画的数据'));
    expect(runtime.peekService<MangaService>('manga'), isNull);
    expect(File(p.join(manga.path, 'manga.db')).existsSync(), isFalse);
    expect(backup.existsSync(), isTrue);
    await _tap(tester, find.text('漫画'));
    await _see(tester, find.text('书架还是空的'));
    expect(await _resolve(tester, service().workspace.library()), isEmpty);
    await _tap(tester, find.text('更多'));
    await _see(tester, find.text('下载队列'));
    await tester.binding.handlePopRoute();
    await _see(tester, find.text('书架还是空的'));
    await tester.binding.handlePopRoute();
    await _see(tester, find.text('漫画'));
    await _tap(tester, find.text('漫画'));
    await _see(tester, find.text('书架还是空的'));
    await _tap(tester, find.text('更多'));
    await _see(tester, find.text('下载队列'));
    await tester.drag(find.text('下载队列'), const Offset(0, -650));
    await tester.pumpAndSettle();
    expect(find.text('清除漫画数据'), findsNothing);
    final last = find.text('公开书单分享');
    expect(tester.getTopLeft(find.byType(CampusNavigationBar)).dy - tester.getBottomLeft(last).dy, greaterThanOrEqualTo(12));
    await _tap(tester, find.text('设置'));
    await _tap(tester, find.text('高级'));
    final clear = find.text('清除全部漫画数据');
    await _tap(tester, clear);
    await _see(tester, find.text('清除漫画数据？'));
    await _tap(tester, find.text('取消'));
    expect(runtime.peekService<MangaService>('manga'), isNotNull);
    await _tap(tester, clear);
    await _tap(tester, find.text('清除'));
    await _see(tester, find.byType(ToolboxPage));
    expect(runtime.peekService<MangaService>('manga'), isNull);
    expect(File(p.join(manga.path, 'manga.db')).existsSync(), isFalse);
    expect(backup.existsSync(), isTrue);
  });

  testWidgets('iOS 侧滑先退出多选和搜索，在历史再次侧滑直接退回百宝箱', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 730);
    addTearDown(tester.view.reset);
    gate.enabled = true;
    try {
      await _resolve(tester, populate());
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(context, CampusPageRoute<void>(
              builder: (_) => MangaPage(runtime: runtime),
            )),
            child: const Text('百宝箱'),
          ),
        ),
      ));
      Future<void> swipe() async {
        await tester.timedDragFrom(const Offset(35, 340), const Offset(291, 0), const Duration(milliseconds: 450));
        await tester.pumpAndSettle();
      }
      await _tap(tester, find.text('百宝箱'));
      await _see(tester, cover(_title));
      await tester.longPress(cover(_title));
      await _see(tester, find.text('已选 1 本'));
      await swipe();
      expect(find.byTooltip('书架操作'), findsOneWidget);
      expect(find.byType(NativeTabBar), findsOneWidget);
      expect(find.bySemanticsLabel('历史'), findsOneWidget);
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'superxd/tab_bar',
        const StandardMethodCodec().encodeMethodCall(const MethodCall('select', 2)),
        (_) {},
      );
      await tester.pumpAndSettle();
      await _see(tester, find.text(_part2));
      await tester.longPress(find.text(_part2));
      await _see(tester, find.text('已选1本'));
      expect(find.byType(CampusBatchBar), findsOneWidget);
      expect(tester.widget<NativeTabBar>(find.byType(NativeTabBar)).active, isFalse);
      await swipe();
      expect(tester.widget<NativeTabBar>(find.byType(NativeTabBar)).active, isTrue);
      expect(find.byType(CampusBatchBar), findsNothing);
      await _tap(tester, find.byTooltip('搜索历史'));
      await _see(tester, find.byType(TextField));
      await swipe();
      expect(find.byTooltip('搜索历史'), findsOneWidget);
      await swipe();
      expect(find.byType(MangaPage), findsNothing);
      expect(find.text('百宝箱'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await _resolve(tester, runtime.close());
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  checkPage('单一入口矩阵，五栏顶栏、书架菜单、浏览与更多不重复提供模块入口', (tester) async {
    await open(tester);
    const actions = {
      '书架': ['搜索', '筛选与排序', '书架操作'],
      '更新': ['重扫本地文件', '筛选', '更新操作'],
      '历史': ['搜索历史', '历史操作'],
      '浏览': ['全局搜源', '图源体检', '图源筛选'],
      '更多': <String>[],
    };
    const menu = ['检查更新', '重扫本地漫画', '随机来一本', '批量选择', '封面布局'];
    const more = [
      '仅限已下载', '无痕模式', '下载队列', '分类管理', '阅读统计', '导入与备份',
      'WebDAV 加密同步', '追踪服务', '设置', '扩展仓库', '后台维护', '公开书单分享',
    ];
    final seen = {...menu, ...more};
    expect(seen, hasLength(menu.length + more.length));
    for (final MapEntry(key: branch, value: expected) in actions.entries) {
      if (branch != '书架') await _tap(tester, find.text(branch));
      await _see(tester, find.descendant(of: find.byType(AppBar), matching: find.text(branch)));
      if (branch == '更新') await _see(tester, find.byTooltip('重扫本地文件'));
      if (branch == '历史') await _see(tester, find.byTooltip('搜索历史'));
      final buttons = tester.widgetList<CampusGlassCircleButton>(find.byType(CampusGlassCircleButton));
      expect(buttons.map((button) => button.label), expected);
      for (final button in buttons) {
        expect(button.size, 44);
        expect(seen.add(button.label), isTrue, reason: button.label);
      }
      expect(find.text('管理'), findsNothing);
      for (final name in menu) {
        expect(find.text(name), findsNothing);
      }
      if (branch == '更多') {
        await _see(tester, find.text('仅限已下载'));
        for (final name in more) {
          if (find.text(name).evaluate().isEmpty) {
            await tester.drag(find.text('下载队列'), const Offset(0, -460));
            await tester.pumpAndSettle();
          }
          expect(find.text(name), findsOneWidget);
        }
      } else {
        for (final name in more) {
          expect(find.text(name), findsNothing);
        }
      }
      if (branch == '书架' || branch == '更新' || branch == '历史') {
        final labels = switch (branch) {
          '更新' => ['预计日历', '下载队列', '检查范围'],
          '历史' => ['批量选择', '清空全部历史'],
          _ => menu,
        };
        await _tap(tester, find.byTooltip('$branch操作'));
        await _see(tester, find.text(labels.first));
        final entries = find.descendant(of: find.byType(CampusOverlayGlass), matching: find.byType(Text));
        expect(tester.widgetList<Text>(entries).map((text) => text.data), labels);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      } else if (branch == '浏览') {
        await _see(tester, find.text('添加自托管服务'));
        final local = find.byKey(const ValueKey('local'));
        expect(find.descendant(of: local, matching: find.byTooltip('图源操作')), findsOneWidget);
        expect(find.descendant(of: local, matching: find.byTooltip('置顶')), findsNothing);
        for (final tab in ['图源', '扩展', '迁移']) {
          expect(find.text(tab), findsOneWidget);
        }
      }
    }
    await _tap(tester, find.text('更多').last);
    await tester.pumpAndSettle();
    await _tap(tester, find.text('无痕模式'));
    await _see(tester, find.bySemanticsLabel('更多，无痕模式已开启'));
    expect((await _resolve(tester, service().workspace.readerPreferences())).incognito, isTrue);
    final toggle = find.descendant(of: find.byType(CampusSettingRow), matching: find.text('仅限已下载'));
    await _tap(tester, toggle);
    await _until(tester, () => find.text('仅限已下载').hitTestable().evaluate().length == 2, '开关与模式条均显示');
    expect(tester.widget<CampusNavigationBar>(find.byType(CampusNavigationBar)).selected, 4);
    expect((await _resolve(tester, service().workspace.preferences())).downloadedOnly, isTrue);
    await tester.binding.handlePopRoute();
    await _see(tester, find.byTooltip('筛选与排序'));
    await _tap(tester, find.byTooltip('筛选与排序'));
    await _see(tester, find.text('由更多页控制'));
  });

  checkPage('更新和更多打开空队列后均可直接切书架，收藏概览不退出漫画', (tester) async {
    await open(tester);
    for (final branch in ['更新', '更多']) {
      await _tap(tester, find.text(branch));
      if (branch == '更新') await _tap(tester, find.byTooltip('更新操作'));
      await _tap(tester, find.text('下载队列'));
      await _see(tester, find.text('暂无下载任务'));
      await _tap(tester, find.text('去书架'));
      await _see(tester, cover(_title));
      expect(tester.widget<CampusNavigationBar>(find.byType(CampusNavigationBar)).selected, 0);
    }
    await _tap(tester, find.text('更多'));
    await _tap(tester, find.text('藏书'));
    await _see(tester, cover(_title));
    expect(tester.widget<CampusNavigationBar>(find.byType(CampusNavigationBar)).selected, 0);
  });

  checkPage('五栏共享已确认的双模式，点胶囊正文定位更多开关，关闭后保留另一模式', (tester) async {
    await open(tester, narrow: true);
    await _resolve(tester, service().setDownloadedOnly(true));
    await _resolve(tester, service().setIncognito(true));
    final offline = find.byKey(const ValueKey('manga-mode-仅限已下载'));
    final private = find.byKey(const ValueKey('manga-mode-无痕模式'));
    await _see(tester, private);
    for (final label in ['书架', '更新', '历史', '浏览', '更多', '书架']) {
      if (tester.widget<CampusNavigationBar>(find.byType(CampusNavigationBar)).selected != 0 || label != '书架') {
        await _tap(tester, find.descendant(of: find.byType(CampusNavigationBar), matching: find.text(label)));
        await tester.pumpAndSettle();
      }
      expect(offline, findsOneWidget, reason: label);
      expect(private, findsOneWidget, reason: label);
      expect(tester.getTopLeft(offline).dy, tester.getBottomLeft(find.byType(AppBar)).dy + 8);
      expect(tester.getTopLeft(private).dy, tester.getTopLeft(offline).dy);
    }
    await _tap(tester, find.text('仅限已下载'));
    await tester.pumpAndSettle();
    final toggle = find.widgetWithText(CampusSettingRow, '仅限已下载');
    expect(toggle.hitTestable(), findsOneWidget);
    final control = find.descendant(of: toggle, matching: find.byType(Switch));
    expect(tester.widget<Switch>(control).value, isTrue);
    await _tap(tester, find.byTooltip('关闭仅限已下载'));
    await _until(tester, () => offline.evaluate().isEmpty, '已关闭离线限制');
    expect(tester.widget<Switch>(control).value, isFalse);
    expect(private, findsOneWidget);
    expect((await _resolve(tester, service().workspace.readerPreferences())).incognito, isTrue);
    expect((await _resolve(tester, service().workspace.preferences())).downloadedOnly, isFalse);
  });

  checkPage('单分类占 0dp，多分类占 48dp，紧凑书封保持 2 比 3', (tester) async {
    await open(tester);
    final covers = find.byType(MangaCoverTile);
    double gap() => tester.getTopLeft(covers.first).dy - tester.getBottomLeft(find.byType(AppBar)).dy;
    final withTabs = gap();
    expect(find.byType(MangaTabs), findsOneWidget);
    expect(withTabs, lessThanOrEqualTo(60));
    final workspace = service().workspace;
    final categories = await _resolve(tester, workspace.categories());
    await _resolve(tester, workspace.deleteCategory(categories.singleWhere((c) => c.name == '短篇').id));
    service().refresh();
    await _until(tester, () => find.byType(MangaTabs).evaluate().isEmpty, '仅默认分类时移除整条标签');
    await _see(tester, find.text(_title));
    expect(gap(), inInclusiveRange(0, 12));
    expect(withTabs - gap(), 48);
    final size = tester.getSize(covers.first);
    expect(size.height, closeTo(size.width * 1.5, 1));
    await tester.longPress(covers.first);
    await _see(tester, find.text('已选 1 本'));
    await tester.binding.handlePopRoute();
    await _see(tester, find.byTooltip('搜索'));
    await _tap(tester, find.byTooltip('搜索'));
    await _see(tester, find.byType(TextField));
    final bar = tester.element(find.byType(CampusNavigationBar));
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pump();
    expect(find.byType(CampusNavigationBar), findsNothing);
    tester.view.resetViewInsets();
    await tester.pump();
    expect(tester.element(find.byType(CampusNavigationBar)), same(bar));
    await tester.binding.handlePopRoute();
    await _see(tester, find.byTooltip('搜索'));
    expect(find.byType(TextField), findsNothing);
  });

  checkPage('360dp 宽和 1.3 倍字下可切列表、过滤未读并使用搜索表达式', (tester) async {
    await open(tester, narrow: true);
    expect(find.text(_other), findsOneWidget);
    await _tap(tester, find.byTooltip('书架操作'));
    await _tap(tester, find.text('封面布局'));
    await _tap(tester, find.text('列表'));
    await _tap(tester, find.byTooltip('筛选与排序'));
    expect(find.text('应用'), findsNothing);
    await _tap(tester, find.text('未读'));
    expect(find.text('包含'), findsOneWidget);
    await _tap(tester, find.text('排序'));
    await _tap(tester, find.text('书名'));
    expect(find.text('降序'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _until(tester, () => find.text(_other).evaluate().isEmpty, '未读筛选排除了没有章节的漫画');
    await _see(tester, find.text(_title));
    final saved = await _resolve(tester, service().workspace.preferences());
    expect(saved.view, MangaViewMode.list);
    expect(saved.descending, isTrue);
    expect(saved.unread, MangaFilter.include);
    await _tap(tester, find.byTooltip('搜索'));
    await tester.enterText(find.byType(TextField), 'author:作者乙');
    await tester.pump(const Duration(milliseconds: 300));
    await _see(tester, find.text('书架里没有找到'));
    expect(find.text('在图源中搜索'), findsNothing);
    expect(find.text('清除搜索'), findsOneWidget);
    expect(find.text(_title), findsNothing);
    await tester.enterText(find.byType(TextField), 'author:作者甲 AND unread:>=2');
    await tester.pump(const Duration(milliseconds: 300));
    await _see(tester, find.text(_title));
  });

  checkPage('书架全选四本后可取消或反选退出，单选反选只选另外三本', (tester) async {
    bool circleActive(String tooltip) => tester.widget<CampusGlassCircleButton>(
      find.ancestor(of: find.byTooltip(tooltip), matching: find.byType(CampusGlassCircleButton)),
    ).active;
    const titles = [_title, _other, '合成月色', '合成晨光'];
    await tester.runAsync(() async {
      final books = Backup(backupManga: [
        for (final (i, title) in titles.indexed) BackupManga(source: MihonSourceId.local, url: 'book-$i', title: title),
      ]);
      await _codec.encode(books).pipe(backup.openWrite());
    });
    await open(tester);
    Future<void> selectOne() async {
      await tester.longPress(cover(_title));
      await _see(tester, find.text('已选 1 本'));
    }
    for (final action in ['取消全选', '反选']) {
      await selectOne();
      await _tap(tester, find.byTooltip('全选'));
      await _see(tester, find.text('已选 4 本'));
      expect(find.byTooltip('取消全选'), findsOneWidget);
      expect(find.byTooltip('全选'), findsNothing);
      await _tap(tester, find.byTooltip(action));
      await _see(tester, find.byTooltip('书架操作'));
      expect(find.text('已选 0 本'), findsNothing);
      expect(find.byTooltip('反选'), findsNothing);
    }
    await selectOne();
    await _tap(tester, find.byTooltip('反选'));
    await _see(tester, find.text('已选 3 本'));
    for (final title in titles) {
      expect(tester.widget<MangaCoverTile>(cover(title)).selected, title != _title);
    }
    await _tap(tester, find.byTooltip('反选'));
    await _tap(tester, cover(_title));
    await _see(tester, find.byTooltip('书架操作'));
    await _tap(tester, find.byTooltip('书架操作'));
    await _tap(tester, find.text('批量选择'));
    await _see(tester, find.text('选择漫画'));
    await _tap(tester, find.byTooltip('全选'));
    await _see(tester, find.text('已选 4 本'));
    expect(circleActive('取消全选'), isTrue);
    await _tap(tester, find.byTooltip('取消全选'));
    await _see(tester, find.byTooltip('书架操作'));
  });

  checkPage('书架切换分类后全选、取消和反选均保留其他分类的选择', (tester) async {
    await open(tester);
    await _tap(tester, find.text('短篇'));
    await _until(tester, () => find.byType(MangaCoverTile).evaluate().length == 1, '等待短篇分类');
    await tester.longPress(cover(_title));
    await _see(tester, find.text('已选 1 本'));
    expect(find.byTooltip('取消全选'), findsOneWidget);
    expect(
      tester.widget<CampusGlassCircleButton>(
        find.ancestor(of: find.byTooltip('取消全选'), matching: find.byType(CampusGlassCircleButton)),
      ).active,
      isTrue,
    );
    await _tap(tester, find.text('默认'));
    await _see(tester, cover(_other));
    for (final action in ['取消全选', '反选']) {
      await _tap(tester, find.byTooltip('全选'));
      await _see(tester, find.text('已选 2 本'));
      await _tap(tester, find.byTooltip(action));
      await _see(tester, find.text('已选 1 本'));
      expect(tester.widget<MangaCoverTile>(cover(_other)).selected, isFalse);
    }
    await _tap(tester, find.text('短篇'));
    await _see(tester, cover(_title));
    expect(tester.widget<MangaCoverTile>(cover(_title)).selected, isTrue);
    await _tap(tester, find.byTooltip('取消全选'));
    await _see(tester, find.byTooltip('书架操作'));
  });

  checkPage('书架多选保留部分分类，用户勾选后统一分配', (tester) async {
    await open(tester);
    await tester.longPress(cover(_title));
    await _tap(tester, cover(_other));
    await _tap(tester, find.text('分类'));
    await _see(tester, find.text('部分已选，保持原样'));
    await _tap(tester, find.byType(CheckboxListTile));
    await _tap(tester, find.text('保存'));
    await _see(tester, find.text('分类已保存'));
    final rows = await _resolve(tester, service().workspace.library());
    expect(rows, hasLength(2));
    expect(rows.first.categoryIds, isNotEmpty);
    expect(rows.first.categoryIds, rows.last.categoryIds);
  });

  checkPage('批量移出前可取消，未收藏中可重新加入书架', (tester) async {
    await open(tester);
    await tester.longPress(cover(_title));
    await _tap(tester, find.byTooltip('移出书架'));
    await _tap(tester, find.text('取消'));
    await _see(tester, find.text('已选 1 本'));
    await _tap(tester, find.byTooltip('移出书架'));
    await _tap(tester, find.widgetWithText(FilledButton, '移出书架'));
    await _see(tester, find.text('已更新 1 本漫画'));
    await _see(tester, find.text(_other));
    expect(find.text(_title), findsNothing);
    await _tap(tester, find.byTooltip('筛选与排序'));
    await _tap(tester, find.text('未收藏'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _see(tester, find.text(_title));
    expect(find.text(_other), findsNothing);
    await tester.longPress(cover(_title));
    await _tap(tester, find.byTooltip('加入书架'));
    await _tap(tester, find.widgetWithText(FilledButton, '加入书架'));
    await _see(tester, find.text('没有未收藏的漫画'));
    await _tap(tester, find.text('返回书架'));
    await _see(tester, find.text(_title));
    expect(find.text(_other), findsOneWidget);
  });

  Future<void> chapterMenu(WidgetTester tester, String name) async {
    final chapter = find.descendant(of: find.byType(CustomScrollView), matching: find.text(name));
    await _see(tester, chapter);
    await tester.ensureVisible(chapter);
    await tester.longPress(chapter);
    await tester.pump();
  }

  checkPage('详情编辑笔记、自定义封面和章节预览，标记后重开仍保留', (tester) async {
    await open(tester);
    await _tap(tester, cover(_title));
    await _tap(tester, find.byTooltip('漫画操作'));
    await _tap(tester, find.text('编辑笔记'));
    await _see(tester, find.text('编辑笔记'));
    await tester.enterText(find.byType(TextField), '合成的笔记');
    await _tap(tester, find.text('保存'));
    await _see(tester, find.text('合成的笔记'));
    await _tap(tester, find.byTooltip('漫画操作'));
    await _tap(tester, find.text('自定义封面'));
    await _until(tester, () => discarded, '封面设置结束后释放系统图片副本');
    await chapterMenu(tester, _part);
    await _tap(tester, find.byTooltip('章节操作'));
    await _tap(tester, find.text('章节信息'));
    await _see(tester, find.byType(MangaSheet));
    expect(findDotted('未读', containing: true), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('标记已读'));
    await _see(tester, find.text('已标记已读'));
    // 提示成功时已回读最新章节，顶栏操作始终可用。
    expect(find.byTooltip('漫画操作'), findsOneWidget);
    await chapterMenu(tester, _part);
    await _see(tester, find.byTooltip('标记未读'));
    await _tap(tester, find.byTooltip('添加书签'));
    await _see(tester, find.text('已添加书签'));
    expect(find.byTooltip('漫画操作'), findsOneWidget);
    await _tap(tester, find.byTooltip('返回'));
    await _see(tester, find.byTooltip('筛选与排序'));
    await _tap(tester, cover(_title));
    await chapterMenu(tester, _part);
    await _see(tester, find.byTooltip('取消书签'));
    expect(find.byTooltip('标记未读'), findsOneWidget);
    final books = await _resolve(tester, service().workspace.library(query: _title));
    expect(books.single.coverPath, isNotNull);
    expect(books.single.notes, '合成的笔记');
    expect(books.single.bookmarkCount, 1);
    expect(books.single.readCount, 1);
    await _tap(tester, find.byTooltip('标记未读'));
    await _see(tester, find.text('标记未读？'));
    await _tap(tester, find.text('标记未读'));
    await _see(tester, find.text('已标记未读'));
    await _tap(tester, find.byTooltip('漫画操作'));
    await _tap(tester, find.text('重置封面'));
    await _tap(tester, find.text('重置'));
    await _see(tester, find.text('已恢复原封面'));
    await _see(tester, find.byTooltip('漫画操作'));
    final updated = (await _resolve(tester, service().workspace.library(query: _title))).single;
    expect(updated.coverPath, isNull);
    expect(updated.bookmarkCount, 1);
    expect(updated.readCount, 0);
  });

  checkPage('按章节名搜索历史，明确移除本书全部历史不再回退', (tester) async {
    await open(tester);
    await _tap(tester, find.text('历史'));
    await _see(tester, find.text(_part2));
    await _tap(tester, find.byTooltip('搜索历史'));
    await tester.enterText(find.byType(TextField), '不存在');
    await tester.pump(const Duration(milliseconds: 300));
    await _see(tester, find.text('没有匹配的历史'));
    await tester.enterText(find.byType(TextField), '到岸');
    await tester.pump(const Duration(milliseconds: 300));
    await _see(tester, find.text(_part2));
    expect(find.byTooltip('历史操作'), findsNothing);
    await _tap(tester, find.byTooltip('退出搜索'));
    await _tap(tester, find.byTooltip('历史记录操作'));
    expect(find.text('加入书架'), findsNothing);
    await _tap(tester, find.text('移除本书全部历史'));
    await _see(tester, find.text('移除本书全部历史？'));
    await _tap(tester, find.text('移除'));
    await _see(tester, find.text('还没有阅读历史'));
    expect(await _resolve(tester, service().workspace.history()), isEmpty);
  });

  checkPage('历史仅移除本章时回退上次记录，清空前可取消', (tester) async {
    await open(tester);
    await _tap(tester, find.text('历史'));
    await _see(tester, find.text(_part2));
    await _tap(tester, find.byTooltip('历史记录操作'));
    await _tap(tester, find.text('移除本章历史'));
    await _see(tester, find.textContaining('阅读时长不变'));
    await _see(tester, find.textContaining('仅从阅读历史移除「$_part2」'));
    await _tap(tester, find.text('移除'));
    await _see(tester, find.text('已移除本章，显示上一次阅读记录'));
    await _see(tester, find.text(_part));
    expect(find.text(_part2), findsNothing);
    await _tap(tester, find.byTooltip('历史操作'));
    await _tap(tester, find.text('清空全部历史'));
    await _tap(tester, find.text('取消'));
    expect(find.text(_part), findsOneWidget);
    await _tap(tester, find.byTooltip('历史操作'));
    await _tap(tester, find.text('清空全部历史'));
    await _tap(tester, find.text('清空'));
    await _see(tester, find.text('还没有阅读历史'));
  });

  checkPage('多条历史可从行菜单或长按多选后移除，不影响其他漫画', (tester) async {
    await tester.runAsync(() async {
      final books = Backup(
        backupManga: [
          BackupManga(
            source: MihonSourceId.local,
            url: 'star',
            title: _title,
            chapters: [BackupChapter(url: 'star/1', name: _part, chapterNumber: 1, sourceOrder: 1)],
            history: const [BackupHistory(url: 'star/1', lastRead: 1700000000000, readDuration: 1200)],
          ),
          BackupManga(
            source: MihonSourceId.local,
            url: 'sea',
            title: _other,
            chapters: [BackupChapter(url: 'sea/1', name: _part2, chapterNumber: 1, sourceOrder: 1)],
            history: const [BackupHistory(url: 'sea/1', lastRead: 1700200000000, readDuration: 800)],
          ),
        ],
      );
      await _codec.encode(books).pipe(backup.openWrite());
    });
    await open(tester);
    await _tap(tester, find.text('历史'));
    await _see(tester, find.text(_other));
    await _see(tester, find.text(_title));
    await _tap(tester, find.byTooltip('历史记录操作').first);
    await _tap(tester, find.text('移除本书全部历史'));
    await _see(tester, find.textContaining('将从阅读历史移除「$_other」'));
    await _tap(tester, find.text('移除'));
    await _until(tester, () => find.text(_other).evaluate().isEmpty, '等待移除第一条历史');
    expect(find.text(_title), findsOneWidget);
    await tester.longPress(find.text(_title));
    await _see(tester, find.text('已选1本'));
    expect(tester.widget<CampusAdaptiveNavigationBar>(find.byType(CampusAdaptiveNavigationBar)).showReplacement, isTrue);
    expect(find.text('更新').hitTestable(), findsNothing);
    // 弹出操作栏前已发出的原生切栏事件即使迟到，也不能切走活动多选。
    tester.widget<CampusAdaptiveNavigationBar>(find.byType(CampusAdaptiveNavigationBar)).onSelected(1);
    await tester.pumpAndSettle();
    expect(tester.widget<CampusAdaptiveNavigationBar>(find.byType(CampusAdaptiveNavigationBar)).selected, 2);
    await _tap(tester, find.text('移除历史'));
    await _see(tester, find.text('移除所选1本漫画的历史？'));
    await _tap(tester, find.text('取消'));
    expect(find.text(_title), findsOneWidget);
    await _see(tester, find.text('已选1本'));
    await tester.binding.handlePopRoute();
    await _see(tester, find.byTooltip('历史操作'));
    expect(tester.widget<CampusAdaptiveNavigationBar>(find.byType(CampusAdaptiveNavigationBar)).showReplacement, isFalse);
    await tester.longPress(find.text(_title));
    await _tap(tester, find.text('移除历史'));
    await _see(tester, find.text('移除所选1本漫画的历史？'));
    await _tap(tester, find.text('移除'));
    await _see(tester, find.text('还没有阅读历史'));
    expect(await _resolve(tester, service().workspace.history()), isEmpty);
  });

  checkPage('默认分类受保护，用户分类可新建、重命名、调序及删除', (tester) async {
    await open(tester);
    await _tap(tester, find.text('更多'));
    await _tap(tester, find.text('分类管理'));
    await _see(tester, find.byTooltip('系统默认分类'));
    expect(find.byTooltip('分类操作'), findsOneWidget);
    await _tap(tester, find.byTooltip('新建分类'));
    await tester.enterText(find.byType(TextField), '待看');
    await _tap(tester, find.text('保存'));
    await _tap(tester, find.text('待看'));
    await tester.enterText(find.byType(TextField), '长篇');
    await _tap(tester, find.text('保存'));
    await _see(tester, find.text('长篇'));
    await _tap(tester, find.byTooltip('分类操作').last);
    await _tap(tester, find.text('上移'));
    await _until(
      tester,
      () => tester.getTopLeft(find.text('长篇')).dy < tester.getTopLeft(find.text('短篇')).dy,
      '调序后长篇位于短篇上方',
    );
    await _tap(tester, find.byTooltip('分类操作').first);
    await _tap(tester, find.text('删除分类'));
    await _tap(tester, find.text('删除'));
    await _until(tester, () => find.text('长篇').evaluate().isEmpty, '删除后分类列表刷新');
    expect(find.text('短篇'), findsOneWidget);
    expect(find.byTooltip('系统默认分类'), findsOneWidget);
  });

  checkPage('备份预检可取消，确认后仅展示待审信息，导出不携带未授权内容', (tester) async {
    await open(tester, seed: false);
    await _tap(tester, find.text('更多'));
    await _tap(tester, find.text('导入与备份'));
    await _see(tester, find.text('恢复备份'));
    for (final kind in ['备份', '侧车']) {
      expect(tester.getCenter(find.text('导出$kind')).dx, lessThan(tester.getCenter(find.text('恢复$kind')).dx));
    }
    await _tap(tester, find.text('恢复备份'));
    await _see(tester, find.text('备份预检'));
    for (final heading in ['将恢复', '需要留意', '不会生效']) {
      expect(find.text(heading), findsOneWidget);
    }
    expect(find.textContaining('影子库'), findsNothing);
    expect(find.textContaining('临时空间'), findsOneWidget);
    expect(find.textContaining('待审仓库 1 个'), findsOneWidget);
    expect(find.textContaining('敏感偏好 1 项'), findsOneWidget);
    expect(find.textContaining('待审测试仓库'), findsOneWidget);
    expect(find.textContaining('__PRIVATE_example'), findsNothing);
    expect(find.textContaining('synthetic-'), findsNothing);
    await _tap(tester, find.text('取消'));
    await _until(tester, () => cache.listSync(recursive: true).whereType<File>().isEmpty, '取消后清理暂存备份');
    expect(await _resolve(tester, service().workspace.library()), isEmpty);
    await _tap(tester, find.text('恢复备份'));
    await _tap(tester, find.text('确认恢复'));
    await _see(tester, find.text('恢复完成'));
    await _tap(tester, find.text('知道了'));
    await _see(tester, find.textContaining('待审测试仓库'));
    expect(find.textContaining('synthetic-'), findsNothing);
    await _tap(tester, find.text('导出备份'));
    await _see(tester, find.text('导出范围'));
    await _tap(tester, find.text('分类'));
    await _tap(tester, find.text('阅读历史'));
    await _tap(tester, find.text('导出'));
    await _see(tester, find.descendant(of: find.byType(ListView), matching: find.text('已导出漫画备份')));
    expect(publisher.mime, 'application/x-tachibk');
    expect(publisher.externalFilename, endsWith('.tachibk'));
    expect(p.isWithin(cache.path, publisher.externalSource!), isTrue);
    expect(File(publisher.externalSource!).existsSync(), isFalse);
    final exported = <BackupManga>[];
    final report = await _resolve(tester, _codec.decode(Stream.value(publisher.data!), onManga: exported.add));
    expect(report.mangaCount, 2);
    expect(report.metadata.backupCategories, isEmpty);
    expect(exported.expand((book) => book.categories), isEmpty);
    expect(exported.expand((book) => book.history), isEmpty);
    expect(report.chapterCount, 2);
    expect(report.pendingPreferenceCount, 0);
    expect(report.pendingStoreCount, 0);
    await _tap(tester, find.byTooltip('待审项目操作').first);
    await _tap(tester, find.text('忽略此项'));
    await _tap(tester, find.text('取消'));
    expect(find.byTooltip('待审项目操作'), findsNWidgets(2));
    await _tap(tester, find.byTooltip('待审项目操作').first);
    await _tap(tester, find.text('忽略此项'));
    await _tap(tester, find.text('忽略'));
    await _see(tester, find.byTooltip('待审项目操作'));
    await _tap(tester, find.byTooltip('待审项目管理'));
    await _tap(tester, find.text('清空待审项目'));
    await _tap(tester, find.text('清空'));
    await _until(tester, () => find.byTooltip('待审项目管理').evaluate().isEmpty, '清空后隐藏待审分组');
    await _tap(tester, find.byTooltip('返回'));
    await _tap(tester, find.text('书架'));
    await _see(tester, find.text(_title));
  });

  Directory beginSelection() {
    debugCampusOsOverride = CampusOs.android;
    addTearDown(() => debugCampusOsOverride = null);
    return Directory(p.join(cache.path, 'manga_pick', '00000000-0000-4000-8000-000000000000'));
  }

  void selectFiles(Directory session, List<String> names, {Future<void>? waitForCopy}) {
    session.createSync(recursive: true);
    final files = <Map<String, String>>[];
    for (final name in names) {
      final copy = File('test/fixtures/manga_native/page${p.extension(name)}').copySync(p.join(session.path, name));
      files.add({'path': copy.path, 'root': session.path, 'name': name});
    }
    messenger.setMockMethodCallHandler(nativePicker, (call) async {
      expect(call.method, 'pickFiles');
      expect(call.arguments, {'multiple': true});
      await waitForCopy;
      return files;
    });
  }

  final importFields = find.descendant(of: find.byType(MangaSheet), matching: find.byType(TextField));

  checkPage('导入图片章节和归档后可重新扫描，选择器副本不残留', (tester) async {
    final session = beginSelection();
    await open(tester, seed: false);
    await _tap(tester, find.text('导入本地漫画'));
    for (final (label, file) in [('图片', 'page.png'), ('归档文件', '《星图》第2话.zip')]) {
      selectFiles(session, [file]);
      await _tap(tester, find.text(label));
      await _see(tester, find.text('漫画名'));
      if (file == 'page.png') {
        expect(find.byTooltip('选择本地漫画'), findsNothing);
        await tester.enterText(importFields.first, '星海');
        await tester.pump();
        expect(find.text('核对书名中'), findsOneWidget);
      } else {
        expect(tester.widget<TextField>(importFields.first).controller!.text, '星图');
        expect(tester.widget<TextField>(importFields.last).controller!.text, '第2话');
        await _tap(tester, find.byTooltip('选择本地漫画'));
        await _tap(tester, find.text('星海'));
        await _see(tester, find.text('星海'));
        await _see(tester, find.text('将追加到已有的这本书'));
      }
      await _tap(tester, find.text(file == 'page.png' ? '导入' : '追加导入'));
      await _until(tester, () => !session.existsSync(), '释放本次选择器副本');
      if (file == 'page.png') {
        await _see(tester, find.text('星海'));
        await _tap(tester, find.text('更多'));
        await _tap(tester, find.text('导入与备份'));
      } else {
        // 等到文件选择器副本和导入操作均已收尾再退页。
        await _see(tester, find.text('共 1 本，1 章'));
        expect(find.text(label), findsOneWidget);
      }
    }
    await _tap(tester, find.byTooltip('返回'));
    await _tap(tester, find.text('书架'));
    await _tap(tester, find.byTooltip('书架操作'));
    await _tap(tester, find.text('重扫本地漫画'));
    await _see(tester, find.text('共 1 本，2 章'));
    await _tap(tester, cover('星海'));
    await chapterMenu(tester, '第1话');
    await _tap(tester, find.byTooltip('章节操作'));
    await _tap(tester, find.text('章节信息'));
    await _see(tester, find.byType(MangaSheet));
    expect(findDotted('1 页', containing: true), findsOneWidget);
  });

  checkPage('本地图源直接批量导入，同一本书按章入库并刷新当前目录', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final session = beginSelection();
    await open(tester, seed: false, narrow: true);
    await _tap(tester, find.text('浏览'));
    await _tap(tester, find.text('本地图源'));
    await _tap(tester, find.byTooltip('导入'));
    final copying = Completer<void>();
    selectFiles(session, ['星河_010.zip', '星河_002.zip'], waitForCopy: copying.future);
    await _tap(tester, find.text('归档文件'));
    await _see(tester, find.text('读取文件中'));
    copying.complete();
    await _see(tester, find.text('2 个归档将合为一本'));
    expect(tester.widget<TextField>(importFields).controller!.text, '星河');
    expect(find.text('章节名'), findsNothing);
    await _tap(tester, find.text('导入'));
    await _until(tester, () => !session.existsSync(), '释放多选副本');
    await _see(tester, find.text('星河'));
    final workspace = service().workspace;
    final book = (await _resolve(tester, workspace.library())).single;
    expect(await _resolve(tester, workspace.chapters(book.id)), hasLength(2));
  });

  checkPage('文件夹导入可取消、改书名，完成和取消都会归还选择器目录', (tester) async {
    final session = beginSelection();
    await open(tester, seed: false);
    await _tap(tester, find.text('更多'));
    await _tap(tester, find.text('导入与备份'));
    final folder = Directory(p.join(session.path, '第66话'));
    messenger.setMockMethodCallHandler(nativePicker, (call) async {
      expect(call.method, 'pickDirectory');
      folder.createSync(recursive: true);
      File('test/fixtures/manga_native/page.png').copySync(p.join(folder.path, '01.png'));
      return {'path': folder.path, 'root': session.path, 'name': '第66话', 'fileCount': 1};
    });
    await _tap(tester, find.text('文件夹'));
    await _see(tester, find.text('第66话（1 个文件）'));
    expect(tester.widget<TextField>(importFields).controller!.text, '第66话');
    expect(find.text('自动识别多本漫画'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _until(tester, () => !session.existsSync(), '取消后释放目录');
    expect(await _resolve(tester, service().workspace.library()), isEmpty);
    await _tap(tester, find.text('文件夹'));
    await _see(tester, find.text('漫画名'));
    await tester.enterText(importFields, '星河');
    await tester.pump();
    await _tap(tester, find.text('导入'));
    await _until(tester, () => !session.existsSync(), '导入后释放目录');
    await _see(tester, find.text('共 1 本，1 章'));
    expect((await _resolve(tester, service().workspace.library())).single.title, '星河');
  });

  checkPage('真实归档阅读器连续进出 30 次，每轮都释放原生临时副本和瓦片纹理', (tester) async {
    gate.enabled = true;
    final current = await _resolve(tester, runtime.service<MangaService>('manga'));
    final workspace = current.workspace;
    await _resolve(tester, workspace.saveReaderPreferences(const MangaReaderPreferences(keepScreenOn: false)));
    await _resolve(
      tester,
      workspace.importArchive(File('test/fixtures/manga_native/page.zip'), title: '星海', fileName: '第一话.zip'),
    );
    final book = (await _resolve(tester, workspace.library())).single;
    final chapter = (await _resolve(tester, workspace.chapters(book.id))).single;
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MangaDetailPage(runtime: runtime, service: current, mangaId: book.id),
      ),
    );
    const spec = MangaReaderTileSpec(source: (x: 0, y: 0, width: 32, height: 24));
    final viewport = find.byType(MangaReaderViewport);
    for (var i = 0; i < 30; i++) {
      // 退场完成的微任务才让详情进入加载状态，先推进该帧再等操作恢复。
      await tester.pump();
      await _until(
        tester,
        () => find.byTooltip('漫画操作').evaluate().isNotEmpty && find.text(chapter.name).hitTestable().evaluate().isNotEmpty,
        '第 ${i + 1} 次等详情读取完成',
      );
      await _tap(tester, find.text(chapter.name));
      ui.Image? tile;
      await _until(tester, () {
        if (viewport.evaluate().isEmpty) return false;
        tile = tester.widget<MangaReaderViewport>(viewport).controller.image(0, spec);
        return tile != null;
      }, '第 ${i + 1} 次归档解码并生成纹理');
      expect(tile!.debugDisposed, isFalse);
      if (i == 0) {
        await _see(tester, viewport);
        await tester.longPressAt(tester.getCenter(viewport));
        await _tap(tester, find.text('保存图片'));
        await _see(tester, find.text('图片已保存'));
        expect(publisher.data, File('test/fixtures/manga_native/page.png').readAsBytesSync());
        expect(File(publisher.externalSource!).existsSync(), isFalse);
      }
      final reader = tester.widget<MangaReaderViewport>(viewport).controller;
      await _tap(tester, find.byTooltip('返回'));
      await _until(
        tester,
        () => viewport.evaluate().isEmpty && reader.session == null && tile!.debugDisposed && cache.listSync(recursive: true).whereType<File>().isEmpty,
        '第 ${i + 1} 次退页回收纹理与临时副本',
      );
    }
    expect((await _resolve(tester, workspace.history())).single.chapterId, chapter.id);
  });

  test('清除数据时先等发布读取完成，避免删掉原生仍在使用的文件', () async {
    addTearDown(runtime.close);
    await populate();
    final current = service();
    final gate = publisher.gate = Completer<void>();
    final export = current.exportBackup(const MangaExportOptions());
    await publisher.reading.future;
    final file = File(publisher.externalSource!);
    final clear = runtime.clearData('manga');
    try {
      await expectLater(current.exportBackup(const MangaExportOptions()), throwsException);
      expect(file.existsSync(), isTrue);
      expect(manga.existsSync(), isTrue);
    } finally {
      gate.complete();
    }
    expect(await export, isNotNull);
    await clear;
    expect(file.existsSync(), isFalse);
    expect(manga.existsSync(), isFalse);
  });

  checkPage('备份截断时没有恢复入口，回收选择器和预检副本，原书库不变', (tester) async {
    final session = beginSelection();
    await open(tester, narrow: true);
    final copy = File(p.join(session.path, 'broken.bin'));
    copy.parent.createSync(recursive: true);
    copy.writeAsBytesSync([0x1f, 0x8b, 0x08]);
    messenger.setMockMethodCallHandler(nativePicker, (call) async {
      expect(call.method, 'pickFiles');
      expect(call.arguments, {'multiple': false});
      return [{'path': copy.path, 'root': session.path, 'name': 'broken.bin'}];
    });
    await _tap(tester, find.text('更多'));
    await _tap(tester, find.text('导入与备份'));
    await _tap(tester, find.text('恢复备份'));
    await _see(tester, find.descendant(of: find.byType(ListView), matching: find.text('预检失败，请检查备份文件')));
    expect(find.text('确认恢复'), findsNothing);
    expect(copy.parent.existsSync(), isFalse);
    expect(cache.listSync(recursive: true).whereType<File>(), isEmpty);
    expect(backup.existsSync(), isTrue);
    final books = await _resolve(tester, service().workspace.library());
    expect(books.map((book) => book.title), unorderedEquals([_title, _other]));
  });

  test('单页以原格式发布，成功、取消与失败均清理临时文件', () async {
    addTearDown(runtime.close);
    final current = await runtime.service<MangaService>('manga');
    final workspace = current.workspace;
    for (final (extension, mime) in [('png', 'image/png'), ('jpg', 'image/jpeg'), ('webp', 'image/webp')]) {
      final sample = File('test/fixtures/manga_native/page.$extension');
      await workspace.importImages([sample], title: '星图', chapterName: extension);
      final book = (await workspace.library()).single;
      final chapter = (await workspace.chapters(book.id)).singleWhere((row) => row.name == extension);
      expect(await current.exportReaderPage(chapter.id, 0), isNotNull);
      expect(publisher.mime, mime);
      expect(publisher.externalFilename, endsWith('.$extension'));
      expect(publisher.data, sample.readAsBytesSync());
      expect(p.isWithin(cache.path, publisher.externalSource!), isTrue);
      expect(File(publisher.externalSource!).existsSync(), isFalse);
    }
    final book = (await workspace.library()).single;
    final chapter = (await workspace.chapters(book.id)).first;
    publisher.cancel = true;
    expect(await current.exportReaderPage(chapter.id, 0), isNull);
    expect(File(publisher.externalSource!).existsSync(), isFalse);
    publisher.fail = true;
    await expectLater(current.exportReaderPage(chapter.id, 0), throwsException);
    expect(File(publisher.externalSource!).existsSync(), isFalse);
  });

  for (final os in [CampusOs.android, CampusOs.ios, CampusOs.ohos]) {
    test('${os.wireName} 系统分享只交付所选页，取消和失败回收副本，接收方可延迟读取', () async {
      addTearDown(runtime.close);
      final current = await runtime.service<MangaService>('manga');
      final workspace = current.workspace;
      final sample = File('test/fixtures/manga_native/page.png');
      await workspace.importImages([sample], title: '星图', chapterName: '星河');
      final chapter = (await workspace.chapters((await workspace.library()).single.id)).single;
      final ohos = os == CampusOs.ohos;
      final channel = MethodChannel(ohos ? 'superxd/share_kit' : 'superxd/toolbox_files');
      debugCampusOsOverride = os;
      debugCampusOhosOverride = ohos;
      addTearDown(() {
        debugCampusOsOverride = null;
        debugCampusOhosOverride = null;
        messenger.setMockMethodCallHandler(channel, null);
      });
      late File received;
      bool? accept = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, ohos ? 'share' : 'shareImage');
        final args = call.arguments as Map;
        expect(args['mimeType'], 'image/png');
        received = File(args[ohos ? 'path' : 'source'] as String);
        expect(p.isWithin(cache.path, received.path), isTrue);
        expect(received.readAsBytesSync(), sample.readAsBytesSync());
        if (accept == null) throw PlatformException(code: 'shareFailed');
        return accept;
      });
      Future<bool> share() => current.shareReaderPage(chapter.id, 0);
      expect(await share(), isTrue);
      final first = received;
      if (os == CampusOs.ios) {
        expect(first.existsSync(), isFalse);
      } else {
        expect(await first.readAsBytes(), sample.readAsBytesSync());
      }
      accept = false;
      expect(await share(), isFalse);
      expect(first.existsSync(), isFalse);
      expect(received.existsSync(), isFalse);
      accept = null;
      if (ohos) {
        expect(await share(), isFalse);
      } else {
        await expectLater(share(), throwsA(isA<PlatformException>()));
      }
      expect(received.existsSync(), isFalse);
      expect(publisher.calls, 0);
      accept = true;
      expect(await share(), isTrue);
      await runtime.clearData('manga');
      expect(received.existsSync(), isFalse);
    });
  }

  test('导出遇到系统取消或发布失败，临时备份都能回收', () async {
    addTearDown(runtime.close);
    await populate();
    publisher.cancel = true;
    expect(await service().exportBackup(const MangaExportOptions()), isNull);
    expect(File(publisher.externalSource!).existsSync(), isFalse);
    publisher.fail = true;
    await expectLater(service().exportBackup(const MangaExportOptions()), throwsException);
    expect(publisher.calls, 2);
    expect(File(publisher.externalSource!).existsSync(), isFalse);
  });
}
