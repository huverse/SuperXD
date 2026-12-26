import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/device/manga_file_picker.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_symbols.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/cinema/anime/anime_discover_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_shell_page.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_share_sheet.dart';
import 'package:superxd/toolbox/short_video/media_resource.dart';
import 'package:superxd/toolbox/short_video/media_result_page.dart';
import 'package:superxd/toolbox/short_video/parse_result.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'anime_ui_support.dart';
import 'toolbox_test_support.dart';

const _tabChannel = MethodChannel('superxd/tab_bar');
const _shareKitChannel = MethodChannel('superxd/share_kit');
const _toolboxFilesChannel = MethodChannel('superxd/toolbox_files');
const _antiPeepChannel = MethodChannel('superxd/anti_peep');
const _antiPeepEventsChannel = MethodChannel('superxd/anti_peep_events');
const _codec = StandardMethodCodec();

class _Display extends Fake implements DisplayOrientationPort {
  final guards = <bool>[];
  @override
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed) async {
    guards.add(suppressed);
  }
}

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _MangaWorkspace extends Fake implements MangaWorkspacePort {
  _MangaWorkspace({
    this.pin = false,
    this.incognito = false,
    this.secureMode = MangaSecureScreenMode.off,
    this.unreadUpdates = 0,
    this.coverPath,
  });

  final bool pin;
  final bool incognito;
  final MangaSecureScreenMode secureMode;
  final int unreadUpdates;
  final String? coverPath;

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => const Stream.empty();

  @override
  Future<MangaModuleSettings> moduleSettings() async =>
      MangaModuleSettings(lockTimeoutMinutes: 0, secureScreenMode: secureMode);

  @override
  Future<MangaReaderPreferences> readerPreferences() async =>
      MangaReaderPreferences(incognito: incognito);

  @override
  Future<bool> hasMangaPin() async => pin;

  @override
  Future<bool> verifyMangaPin(String value) async => value == '1234';

  @override
  Future<MangaModuleOverview> overview() async => MangaModuleOverview(
    totalCount: 1,
    unreadUpdates: unreadUpdates,
  );

  @override
  Future<MangaLibraryPreferences> preferences() async =>
      const MangaLibraryPreferences();

  @override
  Future<List<MangaCategory>> categories() async => const [];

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
    const MangaLibraryEntry(id: 1, title: '合成星图'),
  ];

  @override
  Future<void> close() async {}

  @override
  Future<MangaRecord?> manga(int mangaId) async => MangaRecord(
    id: mangaId,
    coverPath: coverPath,
    data: BackupManga(
      source: MihonSourceId.local,
      url: 'local/1',
      title: '合成星图',
      favorite: true,
      initialized: true,
    ),
  );

  @override
  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {
    int offset = 0,
    int limit = 50,
    MangaChapterFilter filter = const MangaChapterFilter(),
  }) async => const [];

  @override
  Future<Set<int>> offlineChapterIds(int mangaId) async => const {};

  @override
  Future<MangaReadingListShare> buildPublicReadingList(
    Iterable<int> mangaIds, {
    String listTitle = '我的漫画书单',
  }) async => MangaReadingListShare(
    listTitle: listTitle,
    createdAt: DateTime.utc(2026),
    items: [for (final id in mangaIds) MangaReadingListItem(title: '合成书 $id', chapterCount: 1)],
  );
}

class _AnimeWorkspace extends FakeAnimeWorkspace implements AnimeGatewayPort {
  _AnimeWorkspace({this.incognito = false});

  bool incognito;

  @override
  Future<AnimeSettings> loadSettings() async => AnimeSettings(incognito: incognito);

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async => const [];

  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() async => const [];

  @override
  Future<void> close() async {}
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final tabCalls = <MethodCall>[];
  final shareCalls = <MethodCall>[];
  final fileCalls = <MethodCall>[];

  setUp(() {
    tabCalls.clear();
    shareCalls.clear();
    fileCalls.clear();
    campusOverlayDepth.value = 0;
    campusOverlayMountedDepth.value = 0;
    CampusAdaptiveNavScope.resetReportedHeightForTest();
    messenger.setMockMethodCallHandler(_tabChannel, (call) async {
      tabCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(_shareKitChannel, (call) async {
      shareCalls.add(call);
      return call.method == 'clearKnockPayload' ? null : true;
    });
    messenger.setMockMethodCallHandler(_toolboxFilesChannel, (call) async {
      fileCalls.add(call);
      return true;
    });
    messenger.setMockMethodCallHandler(_antiPeepChannel, (call) async => true);
    messenger.setMockMethodCallHandler(_antiPeepEventsChannel, (call) async => null);
  });

  tearDown(() {
    debugCampusOhosOverride = null;
    debugCampusOhosApiVersion = null;
    debugCampusIosVersion = null;
    debugCampusOsOverride = null;
    debugDefaultTargetPlatformOverride = null;
    campusOverlayDepth.value = 0;
    campusOverlayMountedDepth.value = 0;
    CampusAdaptiveNavScope.resetReportedHeightForTest();
    messenger.setMockMethodCallHandler(_tabChannel, null);
    messenger.setMockMethodCallHandler(_shareKitChannel, null);
    messenger.setMockMethodCallHandler(_toolboxFilesChannel, null);
    messenger.setMockMethodCallHandler(_antiPeepChannel, null);
    messenger.setMockMethodCallHandler(_antiPeepEventsChannel, null);
  });

  Map<Object?, Object?> lastGeometry() =>
      tabCalls.lastWhere((call) => call.method == 'geometry').arguments as Map;

  Map<Object?, Object?> lastShow() =>
      tabCalls.lastWhere((call) => call.method == 'show').arguments as Map;

  Future<void> sendNativeTab(String method, Object? arg) async {
    await messenger.handlePlatformMessage(
      _tabChannel.name,
      _codec.encodeMethodCall(MethodCall(method, arg)),
      (_) {},
    );
  }

  test('SF Symbols 补全 7 个菜单图标且 campusSelectedSymbol 正确推导实心底栏符号', () {
    expect(campusSymbol(CampusIcons.speed), 'gauge.with.needle');
    expect(campusSymbol(CampusIcons.dailySchedule), 'list.bullet');
    expect(campusSymbol(CampusIcons.arrowDown), 'arrow.down');
    expect(campusSymbol(CampusIcons.erase), 'eraser');
    expect(campusSymbol(CampusIcons.web), 'globe');
    expect(campusSymbol(CampusIcons.aspectRatio), 'aspectratio');
    expect(campusSymbol(CampusIcons.skipIntro), 'forward.end');

    expect(campusSelectedSymbol(CampusIcons.library), 'books.vertical.fill');
    expect(campusSelectedSymbol(CampusIcons.reminder), 'bell.fill');
    expect(campusSelectedSymbol(CampusIcons.compass), 'safari.fill');
    expect(campusSelectedSymbol(CampusIcons.follow), 'heart.fill');
    expect(campusSelectedSymbol(CampusIcons.history), 'clock.arrow.circlepath');
    expect(campusSelectedSymbol(CampusIcons.manage), 'ellipsis');
    expect(campusSelectedSymbol(CampusIcons.today), 'calendar');
  });

  testWidgets('鸿蒙 API 26 NativeTabBar：推入 5 栏子壳、详情全宽滑移、退栈交还 4 栏与罗盘浮层隐藏', (tester) async {
    debugCampusOhosOverride = true;
    debugCampusOhosApiVersion = 26;
    final nav = GlobalKey<NavigatorState>();
    const fourItems = [
      NativeTabItem(title: '今天', icon: CampusIcons.today, selectedIcon: CampusIcons.todaySelected),
      NativeTabItem(title: '服务', icon: CampusIcons.services, selectedIcon: CampusIcons.servicesSelected),
      NativeTabItem(title: '消息', icon: CampusIcons.messages, selectedIcon: CampusIcons.messagesSelected),
      NativeTabItem(title: '我的', icon: CampusIcons.account, selectedIcon: CampusIcons.accountSelected),
    ];
    const fiveItems = [
      NativeTabItem(title: '书架', icon: CampusIcons.library),
      NativeTabItem(title: '更新', icon: CampusIcons.reminder, badge: 2),
      NativeTabItem(title: '历史', icon: CampusIcons.history),
      NativeTabItem(title: '浏览', icon: CampusIcons.compass),
      NativeTabItem(title: '更多', icon: CampusIcons.manage, dot: true, dotColor: Color(0xFFD97706)),
    ];

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: campusTheme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              height: NativeTabBar.hdsHeight,
              child: NativeTabBar(
                items: fourItems,
                selected: 0,
                onSelected: (_) {},
                onHeight: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final width = tester.getSize(find.byType(MaterialApp)).width;
    expect((lastShow()['items'] as List), hasLength(4));
    expect(lastGeometry(), {'shift': 0.0, 'cover': width, 'visible': true, 'interactive': true});

    // 模拟 TodayCompass 等根浮层（仅增加 campusOverlayDepth）：原生底栏立即撤下不重叠
    campusOverlayDepth.value = 1;
    await tester.pump();
    expect(lastGeometry()['visible'], isFalse);
    expect(lastGeometry()['interactive'], isFalse);
    campusOverlayDepth.value = 0;
    await tester.pump();
    expect(lastGeometry()['visible'], isTrue);
    expect(lastGeometry()['interactive'], isTrue);

    // 模拟弹窗退场期间（depth=0 但 mountedDepth=1）：保持隐藏直至彻底退场
    campusOverlayMountedDepth.value = 1;
    await tester.pump();
    expect(lastGeometry()['visible'], isFalse);
    campusOverlayMountedDepth.value = 0;
    await tester.pump();
    expect(lastGeometry()['visible'], isTrue);

    // 推入 5 栏子壳（如漫画/动漫）：推入过程中从右滑入（shift > 0），停稳后接管并带自定义 dotColor
    tabCalls.clear();
    nav.currentState!.push<void>(
      CampusPageRoute<void>(
        builder: (_) => Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              height: NativeTabBar.hdsHeight,
              child: NativeTabBar(
                items: fiveItems,
                selected: 1,
                onSelected: (_) {},
                onHeight: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final enterShow = lastShow();
    expect((enterShow['items'] as List), hasLength(5));
    expect(((enterShow['items'] as List).last as Map)['dotColor'], 0xFFD97706);
    expect((lastGeometry()['shift']! as double), inExclusiveRange(0, width));
    expect(lastGeometry()['interactive'], isFalse);
    await tester.pumpAndSettle();
    expect(lastGeometry(), {'shift': 0.0, 'cover': width, 'visible': true, 'interactive': true});

    // 再推入详情页：鸿蒙全宽左移（-width）并按同进度裁剪交界（cover = width * (1 - leave)）
    nav.currentState!.push<void>(
      CampusPageRoute<void>(builder: (_) => const Scaffold(body: Text('详情页'))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final coveredMid = lastGeometry();
    final midShift = coveredMid['shift']! as double;
    final midCover = coveredMid['cover']! as double;
    expect(midShift, inExclusiveRange(-width, 0));
    expect(midCover, closeTo(width + midShift, 1e-6), reason: '鸿蒙底栏 shift=-W*leave 与 cover=W*(1-leave) 须严格对齐');
    await tester.pumpAndSettle();
    expect(lastGeometry(), {'shift': -width, 'cover': 0.0, 'visible': true, 'interactive': false});

    // 退出详情页：5 栏底栏复位
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(lastGeometry(), {'shift': 0.0, 'cover': width, 'visible': true, 'interactive': true});

    // 退出 5 栏子壳：退场中向右滑出（shift > 0），退场完成后 4 栏主壳干净收回所有权
    tabCalls.clear();
    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect((lastGeometry()['shift']! as double), inExclusiveRange(0, width));
    expect(lastGeometry()['visible'], isTrue);
    expect(lastGeometry()['interactive'], isFalse);
    await tester.pumpAndSettle();
    expect((lastShow()['items'] as List), hasLength(4));
    expect(lastGeometry(), {'shift': 0.0, 'cover': width, 'visible': true, 'interactive': true});

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('iOS 26 NativeTabBar：active=false / Offstage 不抢占所有权，推入 5 栏与浮层深度同步正常', (tester) async {
    debugCampusIosVersion = 26;
    var activeSecond = false;
    var offstageSecond = true;
    late StateSetter setHostState;
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 83,
                    child: NativeTabBar(
                      items: const [NativeTabItem(title: '主壳', icon: CampusIcons.today, selectedIcon: CampusIcons.todaySelected)],
                      selected: 0,
                      onSelected: (_) {},
                      onHeight: (_) {},
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 83,
                    child: Offstage(
                      offstage: offstageSecond,
                      child: NativeTabBar(
                        active: activeSecond,
                        items: const [
                          NativeTabItem(title: '推荐', icon: CampusIcons.compass),
                          NativeTabItem(title: '更多', icon: CampusIcons.manage, dot: true, dotColor: Color(0xFFFF9800)),
                        ],
                        selected: 0,
                        onSelected: (_) {},
                        onHeight: (_) {},
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(((lastShow()['items'] as List).single as Map)['title'], '主壳');

    // Offstage=false 但 active=false 时仍不得抢占
    setHostState(() => offstageSecond = false);
    await tester.pump();
    expect(((lastShow()['items'] as List).single as Map)['title'], '主壳');

    // active=true 接管并携带 dotColor
    setHostState(() => activeSecond = true);
    await tester.pump();
    expect((lastShow()['items'] as List), hasLength(2));
    expect(((lastShow()['items'] as List).last as Map)['dotColor'], 0xFFFF9800);

    // TodayCompass 浮层深度 > 0 时 iOS 同样撤下
    campusOverlayDepth.value = 1;
    await tester.pump();
    expect(lastGeometry()['visible'], isFalse);
    campusOverlayDepth.value = 0;
    await tester.pump();
    expect(lastGeometry()['visible'], isTrue);

    // 切回 active=false 立即交还主壳
    setHostState(() => activeSecond = false);
    await tester.pump();
    expect(((lastShow()['items'] as List).single as Map)['title'], '主壳');
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('MangaPage 鸿蒙 API 26 使用原生 5 栏底栏，API 22 自动回退自绘，且多选与 PIN 锁正确联动', (tester) async {
    debugCampusOhosOverride = true;
    debugCampusOhosApiVersion = 26;
    debugCampusOsOverride = CampusOs.ohos;
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    final workspace = _MangaWorkspace(pin: true, incognito: true, unreadUpdates: 5);
    final display = _Display();
    final service = MangaService(
      workspace: workspace,
      publisher: _Publisher(),
      filePicker: const DeviceMangaFilePicker(),
    );
    final runtime = ToolboxRuntime.testing(
      catalog: toolboxCatalog,
      store: fixture.store,
      downloads: fixture.manager,
      services: {MangaService.serviceId: service},
      displayOrientation: display,
    );
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: MangaPage(runtime: runtime),
        ),
      );
      await tester.pumpAndSettle();
      // PIN 解锁（1234）
      for (final digit in '1234'.split('')) {
        await tester.tap(find.text(digit).first);
        await tester.pump();
      }
      await tester.tap(find.text('解锁'));
      await tester.pumpAndSettle();

      // 漫画页在鸿蒙 API 26 上挂载 NativeTabBar（5 栏），无自绘 CampusNavigationBar
      expect(find.byType(NativeTabBar), findsOneWidget);
      expect(find.byType(CampusNavigationBar), findsNothing);
      final show = lastShow();
      final items = (show['items'] as List).cast<Map<Object?, Object?>>();
      expect(items.map((e) => e['title']), ['书架', '更新', '历史', '浏览', '更多']);
      expect(items[1]['badge'], 5);
      expect(items[4]['dot'], isTrue);
      expect(items[4]['dotColor'], isNotNull);

      // 长按书架书籍进入多选：原生底栏撤下，原地切出 Flutter 玻璃操作条；退出多选恢复原生底栏
      tabCalls.clear();
      await tester.longPress(find.text('合成星图'));
      await tester.pumpAndSettle();
      expect(tabCalls.map((c) => c.method), contains('hide'));
      expect(find.byType(CampusFloatingBar), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(tabCalls.any((c) => c.method == 'show'), isTrue);
      expect(lastGeometry()['visible'], isTrue);

      // 模拟退后台触发 MangaAccessGuard PIN 遮罩：overlayDepth & overlayMountedDepth 同时 +1，原生底栏隐藏
      final change = tester.binding.handleAppLifecycleStateChanged;
      change(AppLifecycleState.resumed);
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.hidden);
      change(AppLifecycleState.paused);
      await tester.pump();
      expect(campusOverlayDepth.value, 1);
      expect(campusOverlayMountedDepth.value, 1);
      expect(lastGeometry()['visible'], isFalse);

      // 回前台解锁：深度归 0，原生底栏恢复
      change(AppLifecycleState.hidden);
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      for (final digit in '1234'.split('')) {
        await tester.tap(find.text(digit).first);
        await tester.pump();
      }
      await tester.tap(find.text('解锁'));
      await tester.pumpAndSettle();
      expect(campusOverlayDepth.value, 0);
      expect(campusOverlayMountedDepth.value, 0);
      expect(lastGeometry()['visible'], isTrue);

      // 降级到鸿蒙 API 22：回退自绘 CampusNavigationBar
      await tester.pumpWidget(const SizedBox.shrink());
      debugCampusOhosApiVersion = 22;
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: MangaPage(runtime: runtime),
        ),
      );
      await tester.pumpAndSettle();
      for (final digit in '1234'.split('')) {
        await tester.tap(find.text(digit).first);
        await tester.pump();
      }
      await tester.tap(find.text('解锁'));
      await tester.pumpAndSettle();
      expect(find.byType(NativeTabBar), findsNothing);
      expect(find.byType(CampusNavigationBar), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      service.dispose();
      await tester.runAsync(fixture.close);
    }
  });

  testWidgets('MangaAccessGuard 在鸿蒙缺少窗口保护且要求保护时显式报错（与安卓一致）', (tester) async {
    debugCampusOsOverride = CampusOs.ohos;
    final workspace = _MangaWorkspace(secureMode: MangaSecureScreenMode.always);
    final service = MangaService(workspace: workspace, publisher: _Publisher(), filePicker: const DeviceMangaFilePicker());
    addTearDown(service.dispose);
    final runtime = ToolboxRuntime(catalog: (_) => const []);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MangaAccessGuard(
          runtime: runtime,
          service: service,
          onLeave: () {},
          builder: (_) => const Text('书架正文'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('无法读取漫画安全设置'), findsOneWidget);
    expect(find.text('书架正文'), findsNothing);
  });

  testWidgets('MangaDetailPage 封面大图路由登记 CampusOverlayDepthRoute，退场彻底归零', (tester) async {
    final dir = await tester.runAsync(() => Directory.systemTemp.createTemp('manga_cover_test_'));
    final coverFile = File('${dir!.path}/cover.png');
    await tester.runAsync(() => coverFile.writeAsBytes(base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    )));
    final workspace = _MangaWorkspace(coverPath: coverFile.path);
    final service = MangaService(workspace: workspace, publisher: _Publisher(), filePicker: const DeviceMangaFilePicker());
    addTearDown(service.dispose);
    addTearDown(() => tester.runAsync(() async {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }));
    final runtime = ToolboxRuntime(catalog: (_) => const []);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MangaDetailPage(runtime: runtime, service: service, mangaId: 1),
      ),
    );
    await tester.pumpAndSettle();
    expect(campusOverlayDepth.value, 0);
    expect(campusOverlayMountedDepth.value, 0);

    await tester.tap(find.bySemanticsLabel('查看封面大图'));
    await tester.pumpAndSettle();
    expect(campusOverlayDepth.value, 1);
    expect(campusOverlayMountedDepth.value, 1);

    await tester.tap(find.byTooltip('关闭封面大图'));
    await tester.pumpAndSettle();
    expect(campusOverlayDepth.value, 0);
    expect(campusOverlayMountedDepth.value, 0);
  });

  testWidgets('MangaShareListSheet 在安卓、iOS 与鸿蒙均提供系统分享入口', (tester) async {
    final workspace = _MangaWorkspace();
    final service = MangaService(workspace: workspace, publisher: _Publisher(), filePicker: const DeviceMangaFilePicker());
    addTearDown(service.dispose);
    final runtime = ToolboxRuntime(catalog: (_) => const []);

    for (final (os, ohosFlag, label) in const [
      (CampusOs.android, false, '系统分享'),
      (CampusOs.ios, false, '系统分享'),
      (CampusOs.ohos, true, '碰一碰 / 系统分享'),
    ]) {
      debugCampusOsOverride = os;
      debugCampusOhosOverride = ohosFlag;
      shareCalls.clear();
      fileCalls.clear();
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(os),
          theme: campusTheme(),
          home: Scaffold(
            body: MangaShareListSheet(runtime: runtime, service: service, mangaId: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget, reason: '$os 应展示「$label」');
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      if (ohosFlag) {
        expect(shareCalls.any((c) => c.method == 'share'), isTrue);
      } else {
        expect(fileCalls.any((c) => c.method == 'shareText'), isTrue);
      }
    }
  });

  testWidgets('AnimeShellPage 鸿蒙 API 26 使用原生 5 栏，切普通模式(active=false)收起，返回先回推荐再退出', (tester) async {
    debugCampusOhosOverride = true;
    debugCampusOhosApiVersion = 26;
    final workspace = _AnimeWorkspace(incognito: true);
    var active = true;
    late StateSetter setHostState;
    final nav = GlobalKey<NavigatorState>();

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: campusTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push<void>(
                context,
                CampusPageRoute<void>(
                  builder: (_) => StatefulBuilder(
                    builder: (context, setState) {
                      setHostState = setState;
                      return AnimeShellPage(
                        active: active,
                        runtime: ToolboxRuntime(
                          catalog: (_) => const [],
                          openAnimeGatewayWorkspace: () async => workspace,
                        ),
                        onSwitchToNormal: () {},
                      );
                    },
                  ),
                ),
              ),
              child: const Text('打开动漫'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开动漫'));
    await tester.pumpAndSettle();

    expect(find.byType(NativeTabBar), findsOneWidget);
    expect(find.byType(CampusNavigationBar), findsNothing);
    final items = (lastShow()['items'] as List).cast<Map<Object?, Object?>>();
    expect(items.map((e) => e['title']), ['推荐', '时间表', '追番', '历史', '更多']);
    expect(items[4]['dot'], isTrue);
    expect(items[4]['dotColor'], isNotNull);

    // 原生切到「历史」栏（索引 3），按系统返回键先回「推荐」（索引 0），再按才退出动漫页
    await sendNativeTab('select', 3);
    await tester.pumpAndSettle();
    expect(find.byType(AnimeHistoryView), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AnimeDiscoverView), findsOneWidget);
    expect(find.byType(AnimeShellPage), findsOneWidget);

    // 切回普通模式（active=false）时原生底栏自动撤下（hide）
    tabCalls.clear();
    setHostState(() => active = false);
    await tester.pump();
    expect(tabCalls.map((c) => c.method), contains('hide'));

    // 恢复 active=true 后重新挂回，再按系统返回离开动漫页
    tabCalls.clear();
    setHostState(() => active = true);
    await tester.pump();
    expect(tabCalls.any((c) => c.method == 'show'), isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AnimeShellPage), findsNothing);
  });

  testWidgets('AnimeShellPage 在 iOS 26 保持侧滑/返回直接退出（非多选态不先回推荐）', (tester) async {
    debugCampusIosVersion = 26;
    final workspace = _AnimeWorkspace();
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push<void>(
                context,
                CampusPageRoute<void>(
                  builder: (_) => AnimeShellPage(
                    runtime: ToolboxRuntime(
                      catalog: (_) => const [],
                      openAnimeGatewayWorkspace: () async => workspace,
                    ),
                    onSwitchToNormal: () {},
                  ),
                ),
              ),
              child: const Text('打开动漫'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开动漫'));
    await tester.pumpAndSettle();
    expect(find.byType(NativeTabBar), findsOneWidget);

    await sendNativeTab('select', 3);
    await tester.pumpAndSettle();
    expect(find.byType(AnimeHistoryView), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AnimeShellPage), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('MediaResultPage 三个复制链接按钮统一使用 CampusIcons.copy，不含误用的粘贴图标', (tester) async {
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: MediaResultPage(
            runtime: fixture.runtime,
            service: fixture.shortVideo,
            outcome: ParseOutcome(
              ParseResult(
                sourceUrl: Uri.parse('https://v.douyin.com/Example/'),
                providerId: 'bugpk',
                title: '示例作品',
                author: '示例作者',
                resources: [
                  ...ToolboxFixture.video.resources,
                  MediaResource(
                    id: 'img_1',
                    kind: MediaKind.image,
                    label: '图片 1',
                    url: Uri.parse('https://cdn.example.com/1.jpg'),
                  ),
                ],
              ),
              attempts: const [],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final icons = tester.widgetList<CampusIcon>(find.byType(CampusIcon)).map((w) => w.icon).toList();
      expect(icons, isNot(contains(CampusIcons.paste)));
      expect(icons.where((i) => i == CampusIcons.copy).length, greaterThanOrEqualTo(2));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(fixture.close);
    }
  });

  testWidgets('CampusKnockShareScope 识别 SliverOffstage / Offstage / TickerMode 离屏自动撤销碰一碰载荷', (tester) async {
    debugCampusOhosOverride = true;
    var sliverOffstage = false;
    var tickerEnabled = true;
    late StateSetter setHostState;
    final cachedScope = CampusKnockShareScope(
      payloadKey: 'doc-1',
      onActivate: () => CampusOhosShare.setKnockText(title: '文档', text: '公开内容'),
      child: const SizedBox(height: 40),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return CustomScrollView(
              slivers: [
                SliverOffstage(
                  offstage: sliverOffstage,
                  sliver: SliverToBoxAdapter(
                    child: TickerMode(
                      enabled: tickerEnabled,
                      child: cachedScope,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.pump();
    expect(shareCalls.map((c) => c.method), ['setKnockPayload']);

    shareCalls.clear();
    setHostState(() => sliverOffstage = true);
    await tester.pump();
    expect(shareCalls.map((c) => c.method), ['clearKnockPayload']);

    shareCalls.clear();
    setHostState(() => sliverOffstage = false);
    await tester.pump();
    expect(shareCalls.map((c) => c.method), ['setKnockPayload']);

    shareCalls.clear();
    setHostState(() => tickerEnabled = false);
    await tester.pump();
    expect(shareCalls.map((c) => c.method), ['clearKnockPayload']);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
