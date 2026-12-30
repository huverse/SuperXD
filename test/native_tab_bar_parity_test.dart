import 'dart:async';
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
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/page/today_compass.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_symbols.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/cinema/anime/anime_discover_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_row.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_shell_page.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_library_view.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/manga_share_sheet.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/short_video/media_resource.dart';
import 'package:superxd/toolbox/short_video/media_result_page.dart';
import 'package:superxd/toolbox/short_video/parse_result.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'anime_ui_support.dart';
import 'manga_ui_support.dart' show MangaTestRuntime;
import 'toolbox_test_support.dart';

const _tabChannel = MethodChannel('superxd/tab_bar');
const _shareKitChannel = MethodChannel('superxd/share_kit');
const _toolboxFilesChannel = MethodChannel('superxd/toolbox_files');
const _antiPeepChannel = MethodChannel('superxd/anti_peep');
const _antiPeepEventsChannel = MethodChannel('superxd/anti_peep_events');
const _codec = StandardMethodCodec();

class _Display extends Fake implements DisplayOrientationPort {
  final guards = <bool>[];
  Completer<void>? pending;
  @override
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed) async {
    guards.add(suppressed);
    final confirmation = pending;
    pending = null;
    if (confirmation != null) await confirmation.future;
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
    List<MangaCategory>? categories,
    List<int>? unreadDownloadIds,
  }) : _categories = categories ?? [const MangaCategory(id: 0, name: '默认', order: 0)],
       _unreadDownloadIds = unreadDownloadIds ?? const [];

  final bool pin;
  bool incognito;
  final MangaSecureScreenMode secureMode;
  final int unreadUpdates;
  final String? coverPath;
  final List<MangaCategory> _categories;
  final List<int> _unreadDownloadIds;
  Completer<List<MangaCategory>>? pendingCategories;
  bool downloadedOnly = false;
  bool favorite = true;
  bool allRead = false;
  Set<int> bookCategories = <int>{};
  int assignCategoriesCalls = 0;
  int markAllReadCalls = 0;
  int setFavoriteCalls = 0;
  int enqueueDownloadsCalls = 0;
  List<int> lastEnqueued = const [];

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => const Stream.empty();

  @override
  Future<MangaModuleSettings> moduleSettings() async =>
      MangaModuleSettings(lockTimeoutMinutes: 0, secureScreenMode: secureMode);

  @override
  Future<MangaReaderPreferences> readerPreferences() async =>
      MangaReaderPreferences(incognito: incognito);

  @override
  Future<void> saveReaderPreferences(MangaReaderPreferences preferences) async => incognito = preferences.incognito;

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
      MangaLibraryPreferences(downloadedOnly: downloadedOnly);

  @override
  Future<List<MangaCategory>> categories() async => pendingCategories?.future ?? _categories;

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
    if (favorite != this.favorite) return const [];
    return [
      MangaLibraryEntry(
        id: 1,
        title: '合成星图',
        categoryIds: Set.unmodifiable(bookCategories),
        unreadCount: allRead ? 0 : 2,
      ),
    ];
  }

  @override
  Future<void> assignCategories(Set<int> mangaIds, {Set<int> add = const {}, Set<int> remove = const {}}) async {
    assignCategoriesCalls++;
    bookCategories = {...bookCategories, ...add}..removeAll(remove);
  }

  @override
  Future<void> markAllRead(Set<int> mangaIds, bool read) async {
    markAllReadCalls++;
    allRead = read;
  }

  @override
  Future<void> setFavorite(Set<int> mangaIds, bool favorite, {Set<int>? categoryIds}) async {
    setFavoriteCalls++;
    this.favorite = favorite;
    if (categoryIds != null) bookCategories = {...categoryIds};
  }

  @override
  Future<({List<int> ids, bool limited})> unreadDownloads(Set<int> mangaIds) async =>
      (ids: _unreadDownloadIds, limited: false);

  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds) async {
    enqueueDownloadsCalls++;
    lastEnqueued = chapterIds.toList();
  }

  @override
  Future<void> savePreferences(MangaLibraryPreferences preferences) async {}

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

class _PartialSettings extends _MangaWorkspace {
  MangaSecureScreenMode stored = MangaSecureScreenMode.off;
  bool failRead = false;
  final evict = Completer<void>();
  int writes = 0;

  @override
  Future<MangaModuleSettings> moduleSettings() async {
    if (failRead && writes > 0) throw StateError('安全设置回读失败');
    return MangaModuleSettings(secureScreenMode: stored);
  }

  @override
  Future<void> saveModuleSettings(MangaModuleSettings settings) async {
    writes++;
    stored = settings.secureScreenMode;
    await evict.future;
    throw StateError('提交后缓存驱逐失败');
  }
}

class _ReaderRoutes extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) pushes++;
  }
}

class _UndoWorkspace extends _MangaWorkspace {
  _UndoWorkspace() : super(incognito: true, secureMode: MangaSecureScreenMode.incognito);

  final resume = Completer<void>();
  Completer<void>? pendingPreferences;
  int lookups = 0;
  int writes = 0;
  final opened = <bool>[];

  @override
  Future<List<MangaHistoryRecord>> history({String query = '', int offset = 0, int limit = 100}) async => const [
    MangaHistoryRecord(mangaId: 1, chapterId: 7, title: '合成续读', chapterName: '第七章', readAt: 1, readDuration: 1),
  ];

  @override
  Future<MangaRecord> manga(int mangaId) async {
    lookups++;
    await resume.future;
    return MangaRecord(
      id: mangaId,
      data: BackupManga(source: MihonSourceId.local, url: 'local/1', title: '合成续读'),
      resume: const MangaResume(chapterId: 7, chapterName: '第七章', chapterNumber: 7),
    );
  }

  @override
  Future<MangaReaderPreferences> readerPreferences() async {
    final pending = pendingPreferences;
    pendingPreferences = null;
    await pending?.future;
    return super.readerPreferences();
  }

  @override
  Future<MangaReaderChapterSession> openChapter(
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    bool prefetch = false,
    bool requireDownload = false,
    bool verifyIndexedDownload = false,
    bool incognito = false,
    Future<void>? cancel,
  }) async {
    opened.add(incognito);
    // 只核对交给工作区的开章参数，退出时再释放，避免引入读图和平台方向租约。
    await cancel;
    throw StateError('开章已取消');
  }

  @override
  Future<MangaWriteOutcome> commitReadingProgress(MangaReaderProgressCommit commit) async {
    writes++;
    return MangaWriteOutcome.applied;
  }

  @override
  Future<int> pruneCaches() async => 0;
}

class _AnimeWorkspace extends FakeAnimeWorkspace implements AnimeGatewayPort {
  _AnimeWorkspace({this.incognito = false, this.history = const []});

  bool incognito;
  final List<AnimeWatchProgress> history;

  @override
  Future<AnimeSettings> loadSettings() async => AnimeSettings(incognito: incognito);

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async =>
      history.skip(offset).take(limit).toList();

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
    campusPrivacyMaskDepth.value = 0;
    campusGlassReady.value = false;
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
    campusPrivacyMaskDepth.value = 0;
    campusGlassReady.value = false;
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

      // 模拟系统回报一个明显不同于 Flutter 批量栏的高度，核对列表的实际滚动留白。
      CampusAdaptiveNavScope.reportNativeHeight(105);
      await tester.pumpAndSettle();
      final shell = tester.element(find.byType(CampusAdaptiveNavigationBar));
      final native = CampusFloatingBar.reservedOf(shell, nativeHeight: 105);
      final replacement = CampusFloatingBar.reservedOf(shell);
      expect(native, isNot(replacement));
      void expectReserved(double expected) {
        final shelf = tester.element(find.byType(MangaLibraryView));
        expect(MediaQuery.paddingOf(shelf).bottom, expected);
        expect(MediaQuery.viewPaddingOf(shelf).bottom, expected);
      }
      expectReserved(native);

      // 长按书架书籍进入多选：原生底栏撤下，原地切出 Flutter 玻璃操作条；退出多选恢复原生底栏
      tabCalls.clear();
      await tester.longPress(find.text('合成星图'));
      await tester.pumpAndSettle();
      expect(tabCalls.map((c) => c.method), contains('hide'));
      expect(find.byType(CampusFloatingBar), findsOneWidget);
      expectReserved(replacement);
      expect(tester.widget<NativeTabBar>(find.byType(NativeTabBar)).active, isFalse);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expectReserved(native);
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

  Future<(_MangaWorkspace, _Display, MangaService)> openIncognito(
    WidgetTester tester, {
    _MangaWorkspace? source,
    List<NavigatorObserver> observers = const [],
  }) async {
    debugCampusOhosOverride = true;
    debugCampusOhosApiVersion = 26;
    debugCampusOsOverride = CampusOs.ohos;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final display = _Display();
    final workspace = source ?? _MangaWorkspace(incognito: true, secureMode: MangaSecureScreenMode.incognito);
    final service = MangaService(workspace: workspace, publisher: _Publisher());
    addTearDown(service.dispose);
    final runtime = MangaTestRuntime(service, displayOrientation: display);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), navigatorObservers: observers, home: MangaPage(runtime: runtime)));
    await tester.pumpAndSettle();
    expect(display.guards, [true]);
    expect(find.text('无痕模式'), findsOneWidget);
    expect(find.text('合成星图'), findsOneWidget);
    return (workspace, display, service);
  }

  testWidgets('分类查询未完成或失败时，仍按已读到的书架偏好展示离线模式', (tester) async {
    final workspace = _MangaWorkspace()..downloadedOnly = true;
    final categories = workspace.pendingCategories = Completer<List<MangaCategory>>();
    final service = MangaService(workspace: workspace, publisher: _Publisher());
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: MangaTestRuntime(service))));
    // 开库、校验、挂载书架和读取偏好分别在独立帧完成，分类请求始终未返回。
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(categories.isCompleted, isFalse);
    expect(find.byTooltip('关闭仅限已下载'), findsOneWidget);
    categories.completeError(StateError('分类暂不可用'));
    await tester.pumpAndSettle();
    expect(find.text('书架加载失败'), findsOneWidget);
    expect(find.byTooltip('关闭仅限已下载'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final failure in ['无', '原生确认', '权威回读']) {
    testWidgets('防截屏写库后缓存驱逐失败，$failure异常时按实际窗口保护结果放行', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final display = _Display();
      final workspace = _PartialSettings()..failRead = failure == '权威回读';
      final service = MangaService(workspace: workspace, publisher: _Publisher());
      addTearDown(service.dispose);
      final runtime = MangaTestRuntime(service, displayOrientation: display);
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: MangaAccessGuard(
          service: service, runtime: runtime, onLeave: () {},
          builder: (_) => MangaSecuritySettingsPage(service: service, runtime: runtime),
        ),
      ));
      await tester.pumpAndSettle();
      expect(service.secureScreenMode, MangaSecureScreenMode.off);
      expect(display.guards, isEmpty);
      await tester.tap(find.text('防截屏策略'));
      await tester.pumpAndSettle();
      final native = display.pending = Completer<void>();
      await tester.tap(find.text('漫画全程开启'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(workspace.stored, MangaSecureScreenMode.always);
      expect(service.applyingPrivacy, isTrue);
      expect(find.text('防截屏策略'), findsNothing);
      expect(find.text('漫画全程开启').hitTestable(), findsNothing);
      expect(display.guards, isEmpty);
      service.refresh();
      await tester.pump();
      expect(find.text('防截屏策略'), findsNothing, reason: '驱逐挂起期间普通刷新不得放行');
      workspace.evict.complete();
      await tester.pump();
      await tester.pump();
      if (failure == '权威回读') {
        expect(display.guards, isEmpty);
        workspace.failRead = false;
      } else {
        expect(display.guards, [true]);
        expect(find.text('正在核对窗口保护'), findsOneWidget);
        if (failure == '原生确认') native.completeError(PlatformException(code: 'NO_WINDOW'));
      }
      if (failure != '无') {
        await tester.pumpAndSettle();
        expect(find.text('无法读取漫画安全设置'), findsOneWidget);
        expect(find.text('防截屏策略'), findsNothing);
        expect(service.mangaUnlocked, isFalse);
        expect(service.applyingPrivacy, isTrue);
        await tester.tap(find.text('重试'));
        await tester.pump();
      }
      if (!native.isCompleted) native.complete();
      await tester.pumpAndSettle();
      expect(workspace.writes, 1);
      expect(display.guards, failure == '原生确认' ? [true, true] : [true]);
      expect(service.secureScreenMode, MangaSecureScreenMode.always);
      expect(service.applyingPrivacy, isFalse);
      expect(service.mangaUnlocked, isTrue);
      expect(find.text('漫画全程开启'), findsOneWidget);
      if (failure == '无') expect(find.text('防截屏策略已保存，缓存或队列调整失败'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('恢复偏好期间立即拦截续读，窗口确认成功后才完成恢复', (tester) async {
    final (workspace, display, service) = await openIncognito(tester);
    final native = display.pending = Completer<void>();
    final restored = Completer<void>();
    final navigation = service.navigationRevision;
    var finished = false;
    final pending = service.restorePreferences(() async {
      await restored.future;
      workspace.incognito = false;
    }).then((_) => finished = true);
    expect(service.navigationRevision, greaterThan(navigation));
    expect(service.applyingPrivacy, isTrue);
    restored.complete();
    await tester.pump();
    expect(display.guards, [true, false]);
    expect(finished, isFalse);
    expect(service.applyingPrivacy, isTrue);
    native.complete();
    await tester.pumpAndSettle();
    await pending;
    expect(service.confirmedIncognito, isFalse);
    expect(service.applyingPrivacy, isFalse);
    expect(service.restoreRevision, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('原生保护等待期间切后台，解锁后仍须重试，保护确认后恢复原子路由', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final display = _Display();
    final workspace = _MangaWorkspace(pin: true, secureMode: MangaSecureScreenMode.incognito);
    final service = MangaService(workspace: workspace, publisher: _Publisher());
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaPage(runtime: MangaTestRuntime(service, displayOrientation: display)),
    ));
    Future<void> unlock() async {
      await tester.pumpAndSettle();
      for (final digit in '1234'.split('')) {
        await tester.tap(find.text(digit).first);
        await tester.pump();
      }
      await tester.tap(find.text('解锁'));
      await tester.pumpAndSettle();
    }
    await unlock();
    final context = tester.element(find.byType(MangaLibraryView));
    unawaited(Navigator.push(context, CampusPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('保护前的子页')),
    )));
    await tester.pumpAndSettle();
    final protect = display.pending = Completer<void>();
    final result = expectLater(service.setIncognito(true), throwsStateError);
    await tester.pump();
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.paused);
    protect.completeError(PlatformException(code: 'NO_WINDOW'));
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.resumed);
    await tester.pump();
    await result;
    await unlock();
    expect(find.text('保护前的子页'), findsNothing);
    expect(find.text('无法读取漫画安全设置'), findsOneWidget);
    expect(service.mangaUnlocked, isFalse);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('保护前的子页'), findsOneWidget);
    expect(service.confirmedIncognito, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('无痕模式'), findsOneWidget);
    expect(service.mangaUnlocked, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('无痕模式等待原生释放后收起，撤销重新申请窗口保护且书架状态不丢失', (tester) async {
    final (workspace, display, _) = await openIncognito(tester);
    final shelf = tester.state(find.byType(MangaLibraryView));
    final release = display.pending = Completer<void>();
    final close = find.byTooltip('关闭无痕模式');
    await tester.tap(close);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(display.guards, [true, false]);
    expect(find.text('无痕模式'), findsOneWidget);
    expect(find.descendant(of: close, matching: find.byType(CampusLoader)), findsOneWidget);
    expect(find.text('已关闭无痕模式'), findsNothing);
    expect(find.text('撤销'), findsNothing);
    expect(find.text('合成星图').hitTestable(), findsNothing);
    expect(find.byTooltip('搜索').hitTestable(), findsNothing);
    release.complete();
    await tester.pumpAndSettle();
    expect(workspace.incognito, isFalse);
    expect(find.text('合成星图').hitTestable(), findsOneWidget);
    expect(find.text('无痕模式'), findsNothing);
    expect(find.text('已关闭无痕模式'), findsOneWidget);
    expect(tester.state(find.byType(MangaLibraryView)), same(shelf));

    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(display.guards, [true, false, true]);
    expect(workspace.incognito, isTrue);
    expect(find.text('无痕模式'), findsOneWidget);
    expect(tester.state(find.byType(MangaLibraryView)), same(shelf));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final resumeFirst in [true, false]) {
    testWidgets('撤销关闭无痕时，${resumeFirst ? '偏好读取中' : '窗口确认后'}返回的旧续读不得推页或写历史', (tester) async {
      final workspace = _UndoWorkspace();
      final routes = _ReaderRoutes();
      final (_, display, service) = await openIncognito(tester, source: workspace, observers: [routes]);
      await sendNativeTab('select', 2);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭无痕模式').hitTestable());
      await tester.pumpAndSettle();
      expect(workspace.incognito, isFalse);
      await tester.tap(find.text('合成续读'));
      await tester.pump();
      expect(workspace.lookups, 1);

      final preference = workspace.pendingPreferences = Completer<void>();
      final protect = display.pending = Completer<void>();
      await tester.tap(find.text('撤销'));
      expect(service.applyingPrivacy, isTrue);
      await tester.pump();
      expect(workspace.pendingPreferences, isNull, reason: '撤销已进入偏好读取');
      if (resumeFirst) {
        workspace.resume.complete();
        await tester.pump();
        expect(routes.pushes, 0);
        expect(workspace.opened, isEmpty);
        expect(workspace.writes, 0);
      }
      preference.complete();
      await tester.pump();
      expect(display.guards, [true, false, true]);
      expect(service.applyingPrivacy, isTrue);
      protect.complete();
      await tester.pumpAndSettle();
      expect(service.confirmedIncognito, isTrue);
      expect(service.applyingPrivacy, isFalse);
      if (!resumeFirst) {
        workspace.resume.complete();
        await tester.pumpAndSettle();
      }
      expect(routes.pushes, 0);
      expect(workspace.opened, isEmpty);
      expect(workspace.writes, 0);

      await tester.tap(find.text('合成续读'));
      await tester.pump();
      await tester.pump();
      expect(routes.pushes, 1);
      expect(find.byType(MangaReaderPage), findsOneWidget);
      expect(workspace.opened, [true]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(workspace.writes, 0);
    });
  }

  testWidgets('释放保护失败时阻断书架，重试确认释放后再次开启无痕须重新申请', (tester) async {
    final (workspace, display, service) = await openIncognito(tester);
    final release = display.pending = Completer<void>();
    await tester.tap(find.byTooltip('关闭无痕模式'));
    await tester.pump();
    expect(display.guards, [true, false]);
    release.completeError(PlatformException(code: 'NO_WINDOW'));
    await tester.pumpAndSettle();
    expect(workspace.incognito, isFalse);
    expect(find.text('无法读取漫画安全设置'), findsOneWidget);
    expect(find.text('已关闭无痕模式'), findsNothing);
    expect(find.text('合成星图'), findsNothing);
    final retry = display.pending = Completer<void>();
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(display.guards, [true, false, false]);
    expect(find.text('合成星图'), findsNothing);
    retry.complete();
    await tester.pumpAndSettle();
    expect(find.text('合成星图'), findsOneWidget);
    expect(find.text('无痕模式'), findsNothing);

    final protect = display.pending = Completer<void>();
    var confirmed = false;
    final change = service.setIncognito(true).then((_) => confirmed = true);
    await tester.pump();
    expect(display.guards, [true, false, false, true]);
    expect(confirmed, isFalse);
    protect.complete();
    await tester.pumpAndSettle();
    await change;
    expect(confirmed, isTrue);
    expect(workspace.incognito, isTrue);
    expect(find.text('无痕模式'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('原生释放失败后偏好恢复为无痕，不得复用先前开启保护的确认', (tester) async {
    final (workspace, display, _) = await openIncognito(tester);
    final release = display.pending = Completer<void>();
    await tester.tap(find.byTooltip('关闭无痕模式'));
    await tester.pump();
    release.completeError(PlatformException(code: 'NO_WINDOW'));
    await tester.pumpAndSettle();
    expect(display.guards, [true, false]);
    expect(find.text('合成星图'), findsNothing);

    // 其他入口已把偏好改回无痕。上次释放结果未知，重试时仍要向宿主重新确认。
    workspace.incognito = true;
    final protect = display.pending = Completer<void>();
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(display.guards, [true, false, true]);
    expect(find.text('合成星图'), findsNothing);
    protect.complete();
    await tester.pumpAndSettle();
    expect(find.text('合成星图'), findsOneWidget);
    expect(find.text('无痕模式'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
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
      (CampusOs.ohos, true, '碰一碰'),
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

  for (final ios in [false, true]) {
    testWidgets('AnimeShellPage ${ios ? 'iOS' : '鸿蒙'} 26 历史多选按替换栏留白，键盘与失活不抢回原生底栏', (tester) async {
      if (ios) {
        debugCampusIosVersion = 26;
      } else {
        debugCampusOhosOverride = true;
        debugCampusOhosApiVersion = 26;
      }
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      tester.view.padding = const FakeViewPadding(bottom: 18);
      tester.view.viewPadding = const FakeViewPadding(bottom: 18);
      addTearDown(tester.view.reset);
      final time = DateTime.utc(2026);
      final subject = AnimeSubject(subjectId: 'bgm:9', title: '云端散步', updatedAt: time);
      final workspace = _AnimeWorkspace(history: [
        AnimeWatchProgress(subject: subject, subjectId: subject.subjectId, episodeId: 'ep:1', updatedAt: time),
      ]);
      final runtime = ToolboxRuntime(catalog: (_) => const [], openAnimeGatewayWorkspace: () async => workspace);
      var active = true;
      late StateSetter change;
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: StatefulBuilder(builder: (_, setState) {
          change = setState;
          return AnimeShellPage(active: active, runtime: runtime, onSwitchToNormal: () {});
        }),
      ));
      await tester.pumpAndSettle();
      await sendNativeTab('height', 117);
      await sendNativeTab('select', 3);
      await tester.pumpAndSettle();
      final nav = find.byType(CampusAdaptiveNavigationBar);
      final shell = tester.element(nav);
      final native = CampusFloatingBar.reservedOf(shell, nativeHeight: 117);
      final replacement = CampusFloatingBar.reservedOf(shell);
      expect(native, isNot(replacement));
      void checkBar({required bool selecting}) {
        final view = tester.element(find.byType(AnimeHistoryView));
        final expected = selecting ? replacement : native;
        expect(MediaQuery.paddingOf(view).bottom, expected);
        expect(MediaQuery.viewPaddingOf(view).bottom, expected);
        final bar = tester.widget<CampusAdaptiveNavigationBar>(nav);
        expect(bar.nativeHeight, 117);
        expect(bar.selected, 3);
        expect(bar.showReplacement, selecting);
        expect(tester.widget<NativeTabBar>(find.byType(NativeTabBar)).active, !selecting);
        expect(find.byType(CampusBatchBar), selecting ? findsOneWidget : findsNothing);
      }

      checkBar(selecting: false);
      tabCalls.clear();
      await tester.longPress(find.byType(AnimeHistoryRow));
      await tester.pumpAndSettle();
      expect(tabCalls.map((call) => call.method), contains('hide'));
      checkBar(selecting: true);
      expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).actions.map((e) => e.label), ['加入追番', '删除记录']);
      await sendNativeTab('select', 0);
      await tester.pumpAndSettle();
      checkBar(selecting: true);
      tester.view.viewInsets = const FakeViewPadding(bottom: 250);
      await tester.pumpAndSettle();
      expect(find.byType(CampusBatchBar), findsNothing);
      expect(tester.widget<NativeTabBar>(find.byType(NativeTabBar)).active, isFalse);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      checkBar(selecting: true);
      change(() => active = false);
      await tester.pumpAndSettle();
      expect(find.byType(CampusBatchBar), findsNothing);
      expect(tester.widget<NativeTabBar>(find.byType(NativeTabBar)).active, isFalse);
      change(() => active = true);
      await tester.pumpAndSettle();
      checkBar(selecting: true);
      expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      checkBar(selecting: false);
      expect(tabCalls.map((call) => call.method), contains('show'));
      expect(lastGeometry()['visible'], isTrue);

      change(() => active = false);
      await tester.pumpAndSettle();
      expect(tester.widget<NativeTabBar>(find.byType(NativeTabBar)).active, isFalse);
      await sendNativeTab('select', 0);
      change(() => active = true);
      await tester.pumpAndSettle();
      checkBar(selecting: false);
      expect(lastGeometry()['visible'], isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(ios ? TargetPlatform.iOS : TargetPlatform.android));
  }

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

  testWidgets('R1-C1 鸿蒙 API 26：推入普通整页停稳再返回，主壳 4 栏与漫画 5 栏全程零 hide、不重发 show、无淡入', (tester) async {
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
      NativeTabItem(title: '更新', icon: CampusIcons.reminder),
      NativeTabItem(title: '历史', icon: CampusIcons.history),
      NativeTabItem(title: '浏览', icon: CampusIcons.compass),
      NativeTabItem(title: '更多', icon: CampusIcons.manage),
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
              child: NativeTabBar(items: fourItems, selected: 0, onSelected: (_) {}, onHeight: (_) {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final width = tester.getSize(find.byType(MaterialApp)).width;

    // 1) 主壳 4 栏推入普通整页 → 停稳 → 返回：全程 0 hide、0 重发 show
    tabCalls.clear();
    nav.currentState!.push<void>(CampusPageRoute<void>(builder: (_) => const Scaffold(body: Text('课表页'))));
    await tester.pumpAndSettle();
    expect(tabCalls.where((c) => c.method == 'hide'), isEmpty);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);
    expect(lastGeometry(), {'shift': -width, 'cover': 0.0, 'visible': true, 'interactive': false});

    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final popMid4 = lastGeometry();
    expect(tabCalls.where((c) => c.method == 'hide'), isEmpty);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);
    expect(popMid4.containsKey('opacity'), isFalse);
    expect(popMid4['shift']! as double, inExclusiveRange(-width, 0));
    expect(popMid4['cover']! as double, closeTo(width + (popMid4['shift']! as double), 1e-6));
    await tester.pumpAndSettle();
    expect(tabCalls.where((c) => c.method == 'hide'), isEmpty);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);
    expect(lastGeometry(), {'shift': 0.0, 'cover': width, 'visible': true, 'interactive': true});

    // 2) 推入 5 栏子壳后再推入详情页 → 停稳 → 返回：同样 0 hide、0 重发 show；且 5 栏切 active=false 时下层 4 栏不得抢占
    var fiveActive = true;
    late StateSetter setFiveState;
    nav.currentState!.push<void>(
      CampusPageRoute<void>(
        builder: (_) => StatefulBuilder(
          builder: (context, setState) {
            setFiveState = setState;
            return Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  height: NativeTabBar.hdsHeight,
                  child: NativeTabBar(
                    active: fiveActive,
                    items: fiveItems,
                    selected: 0,
                    onSelected: (_) {},
                    onHeight: (_) {},
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect((lastShow()['items'] as List), hasLength(5));

    tabCalls.clear();
    nav.currentState!.push<void>(CampusPageRoute<void>(builder: (_) => const Scaffold(body: Text('漫画详情'))));
    await tester.pumpAndSettle();
    expect(tabCalls.where((c) => c.method == 'hide'), isEmpty);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);
    expect(lastGeometry(), {'shift': -width, 'cover': 0.0, 'visible': true, 'interactive': false});

    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final popMid5 = lastGeometry();
    expect(tabCalls.where((c) => c.method == 'hide'), isEmpty);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);
    expect(popMid5.containsKey('opacity'), isFalse);
    expect(popMid5['cover']! as double, closeTo(width + (popMid5['shift']! as double), 1e-6));
    await tester.pumpAndSettle();
    expect(lastGeometry(), {'shift': 0.0, 'cover': width, 'visible': true, 'interactive': true});

    // 5 栏进入多选/切回普通模式（active=false）：必须发 hide，下层被盖住的主壳 4 栏不得抢回
    tabCalls.clear();
    setFiveState(() => fiveActive = false);
    await tester.pump();
    expect(tabCalls.map((c) => c.method), ['hide']);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('R1-C1 iOS 26：推入普通整页停稳再返回，主壳 4 栏与漫画 5 栏全程零 hide、不重发 show、无淡入', (tester) async {
    debugCampusIosVersion = 26;
    final nav = GlobalKey<NavigatorState>();
    const fourItems = [
      NativeTabItem(title: '今天', icon: CampusIcons.today, selectedIcon: CampusIcons.todaySelected),
      NativeTabItem(title: '服务', icon: CampusIcons.services, selectedIcon: CampusIcons.servicesSelected),
      NativeTabItem(title: '消息', icon: CampusIcons.messages, selectedIcon: CampusIcons.messagesSelected),
      NativeTabItem(title: '我的', icon: CampusIcons.account, selectedIcon: CampusIcons.accountSelected),
    ];
    const fiveItems = [
      NativeTabItem(title: '书架', icon: CampusIcons.library),
      NativeTabItem(title: '更新', icon: CampusIcons.reminder),
      NativeTabItem(title: '历史', icon: CampusIcons.history),
      NativeTabItem(title: '浏览', icon: CampusIcons.compass),
      NativeTabItem(title: '更多', icon: CampusIcons.manage),
    ];

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: campusTheme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              height: 83,
              child: NativeTabBar(items: fourItems, selected: 0, onSelected: (_) {}, onHeight: (_) {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final width = tester.getSize(find.byType(MaterialApp)).width;

    // 1) 主壳 4 栏推入普通整页 → 停稳 → 返回
    tabCalls.clear();
    nav.currentState!.push<void>(CampusPageRoute<void>(builder: (_) => const Scaffold(body: Text('课表页'))));
    await tester.pumpAndSettle();
    expect(tabCalls.where((c) => c.method == 'hide'), isEmpty);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);
    expect(lastGeometry()['cover'], 0.0);
    expect(lastGeometry()['shift']! as double, closeTo(-width / 3, 1e-6));
    expect(lastGeometry()['visible'], isTrue);
    expect(lastGeometry()['interactive'], isFalse);

    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    final popMid4 = lastGeometry();
    expect(tabCalls.where((c) => c.method == 'hide'), isEmpty);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);
    expect(popMid4.containsKey('opacity'), isFalse);
    expect(popMid4['shift']! as double, inExclusiveRange(-width / 3, 0));
    expect(popMid4['cover']! as double, inExclusiveRange(0, width));
    await tester.pumpAndSettle();
    expect(tabCalls.where((c) => c.method == 'hide'), isEmpty);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);
    expect(lastGeometry(), {'shift': 0.0, 'cover': width, 'visible': true, 'interactive': true});

    // 2) 漫画 5 栏推入详情页 → 停稳 → 返回
    nav.currentState!.push<void>(
      CampusPageRoute<void>(
        builder: (_) => Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              height: 83,
              child: NativeTabBar(items: fiveItems, selected: 0, onSelected: (_) {}, onHeight: (_) {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect((lastShow()['items'] as List), hasLength(5));

    tabCalls.clear();
    nav.currentState!.push<void>(CampusPageRoute<void>(builder: (_) => const Scaffold(body: Text('漫画详情'))));
    await tester.pumpAndSettle();
    expect(tabCalls.where((c) => c.method == 'hide'), isEmpty);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);
    expect(lastGeometry()['cover'], 0.0);
    expect(lastGeometry()['interactive'], isFalse);

    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    final popMid5 = lastGeometry();
    expect(tabCalls.where((c) => c.method == 'hide'), isEmpty);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);
    expect(popMid5.containsKey('opacity'), isFalse);
    expect(popMid5['cover']! as double, inExclusiveRange(0, width));
    await tester.pumpAndSettle();
    expect(lastGeometry(), {'shift': 0.0, 'cover': width, 'visible': true, 'interactive': true});

    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('R1-X1 鸿蒙 API 26 默认玻璃模式下真实 MangaPage 批量操作完整提交、取消保留选区且受代次/锁屏保护', (tester) async {
    debugCampusOhosOverride = true;
    debugCampusOhosApiVersion = 26;
    debugCampusOsOverride = CampusOs.ohos;
    // 打开玻璃就绪，真实触发 GlassPanel 在弹层/弹窗打开 240ms 后的容器切换。
    campusGlassReady.value = true;
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    final workspace = _MangaWorkspace(
      categories: const [
        MangaCategory(id: 0, name: '默认', order: 0),
        MangaCategory(id: 10, name: '追更', order: 1),
      ],
      unreadDownloadIds: const [101, 102],
    );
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
      displayOrientation: _Display(),
    );
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: MangaPage(runtime: runtime),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(NativeTabBar), findsOneWidget);

      // 1) 批量分类：长按 → 分类 → 等待 >300ms 过玻璃切换 → 勾选「追更」→ 保存（写库一次，退出多选并恢复原生底栏）
      await tester.longPress(find.text('合成星图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('分类'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('追更'));
      await tester.pump();
      tabCalls.clear();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(workspace.assignCategoriesCalls, 1);
      expect(workspace.bookCategories, {10});
      expect(find.byType(MangaBatchBar), findsNothing);
      expect(tabCalls.any((c) => c.method == 'show'), isTrue);

      // 2) 批量已读：先取消保留选区，再重试确认成功写入
      await tester.longPress(find.text('合成星图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('标已读'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(workspace.markAllReadCalls, 0);
      expect(find.byType(MangaBatchBar), findsOneWidget);

      await tester.tap(find.text('标已读'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('标记已读'));
      await tester.pumpAndSettle();
      expect(workspace.markAllReadCalls, 1);
      expect(workspace.allRead, isTrue);
      expect(find.byType(MangaBatchBar), findsNothing);

      // 3) 批量未读
      await tester.longPress(find.text('合成星图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('标未读'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('标记未读'));
      await tester.pumpAndSettle();
      expect(workspace.markAllReadCalls, 2);
      expect(workspace.allRead, isFalse);

      // 4) 批量下载未读
      await tester.longPress(find.text('合成星图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载未读'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('下载').last);
      await tester.pumpAndSettle();
      expect(workspace.enqueueDownloadsCalls, 1);
      expect(workspace.lastEnqueued, [101, 102]);

      // 5) 批量移出书架 → 切到「未收藏」再批量加入书架
      await tester.longPress(find.text('合成星图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移出书架'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.widgetWithText(FilledButton, '移出书架'));
      await tester.pumpAndSettle();
      expect(workspace.favorite, isFalse);
      expect(workspace.setFavoriteCalls, 1);

      await tester.tap(find.byTooltip('筛选与排序'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('未收藏'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('合成星图'), findsOneWidget);

      await tester.longPress(find.text('合成星图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加入书架'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.widgetWithText(FilledButton, '加入书架'));
      await tester.pumpAndSettle();
      expect(workspace.favorite, isTrue);
      expect(workspace.setFavoriteCalls, 2);

      // 6) 切回「书架」并验证恢复代次变更后旧弹窗确认不得提交
      await tester.tap(find.byTooltip('筛选与排序'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('书架').last);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.longPress(find.text('合成星图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('标已读'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      service.refresh(restored: true);
      await tester.tap(find.text('标记已读'));
      await tester.pumpAndSettle();
      expect(workspace.markAllReadCalls, 2, reason: '恢复代次变更后旧弹窗不得继续写库');
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      service.dispose();
      await tester.runAsync(fixture.close);
    }
  });

  testWidgets('R1-X1 iOS 26 原生底栏模式下真实 MangaPage 批量分类等待弹层展开后仅写库一次并恢复原生底栏', (tester) async {
    debugCampusIosVersion = 26;
    campusGlassReady.value = true;
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    final workspace = _MangaWorkspace(
      categories: const [
        MangaCategory(id: 0, name: '默认', order: 0),
        MangaCategory(id: 20, name: '科幻', order: 1),
      ],
    );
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
      displayOrientation: _Display(),
    );
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: MangaPage(runtime: runtime),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(NativeTabBar), findsOneWidget);

      await tester.longPress(find.text('合成星图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('分类'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('科幻'));
      await tester.pump();
      tabCalls.clear();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(workspace.assignCategoriesCalls, 1);
      expect(workspace.bookCategories, {20});
      expect(find.byType(MangaBatchBar), findsNothing);
      expect(tabCalls.any((c) => c.method == 'show'), isTrue);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      service.dispose();
      await tester.runAsync(fixture.close);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('R1-X3 / R1-X6 / R1-X7 / R1-X8 与安卓清除回退：多路由追踪、罗盘退场深度、失活读屏与防窥同步', (tester) async {
    debugCampusOhosOverride = true;
    debugCampusOhosApiVersion = 26;
    final nav = GlobalKey<NavigatorState>();
    final compass = TodayCompassController();
    addTearDown(compass.dispose);
    var selectedTab = 0;
    final selectedEvents = <int>[];
    var barActive = true;
    late StateSetter setHostState;
    late BuildContext hostContext;

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: campusTheme(),
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            hostContext = context;
            return CampusPrivacyGuard(
              child: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: SizedBox(
                    height: NativeTabBar.hdsHeight,
                    child: NativeTabBar(
                      active: barActive,
                      items: const [
                        NativeTabItem(title: '今天', icon: CampusIcons.today, selectedIcon: CampusIcons.todaySelected),
                        NativeTabItem(title: '服务', icon: CampusIcons.services, selectedIcon: CampusIcons.servicesSelected),
                        NativeTabItem(title: '消息', icon: CampusIcons.messages, selectedIcon: CampusIcons.messagesSelected),
                        NativeTabItem(title: '我的', icon: CampusIcons.account, selectedIcon: CampusIcons.accountSelected),
                      ],
                      selected: selectedTab,
                      onSelected: (index) {
                        selectedTab = index;
                        selectedEvents.add(index);
                      },
                      onHeight: (_) {},
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final width = tester.getSize(find.byType(MaterialApp)).width;

    // R1-X7: 越界索引（如 5 栏残余的 4 或 -1）被忽略；有效索引正常触发
    await sendNativeTab('select', 4);
    await sendNativeTab('select', -1);
    expect(selectedEvents, isEmpty);
    await sendNativeTab('select', 2);
    expect(selectedEvents, [2]);

    // R1-X7: 失活时读屏排除栏目语义且不接受 select 回调
    final semantics = tester.ensureSemantics();
    setHostState(() => barActive = false);
    await tester.pump();
    expect(find.semantics.byLabel('今天'), findsNothing);
    await sendNativeTab('select', 1);
    expect(selectedEvents, [2]);
    setHostState(() => barActive = true);
    await tester.pump();
    expect(find.semantics.byLabel('今天'), findsOneWidget);
    semantics.dispose();

    // R1-X8: 防窥事件 hide → 隐藏原生底栏；继续查看(pass) → 恢复
    await messenger.handlePlatformMessage(
      _antiPeepEventsChannel.name,
      _codec.encodeSuccessEnvelope('hide'),
      (_) {},
    );
    await tester.pump();
    expect(campusPrivacyMaskDepth.value, 1);
    expect(lastGeometry()['visible'], isFalse);
    expect(lastGeometry()['interactive'], isFalse);
    await sendNativeTab('select', 3);
    expect(selectedEvents, [2]);
    await tester.tap(find.text('继续查看'));
    await tester.pump();
    expect(campusPrivacyMaskDepth.value, 0);
    expect(lastGeometry()['visible'], isTrue);

    // R1-X6: TodayCompass 打开时 depth=1 & mountedDepth=1；关闭动画中 depth=0 但 mountedDepth=1 保持隐藏；退场完恢复
    compass.openInteractive(
      context: hostContext,
      anchorRect: const Rect.fromLTWH(20, 40, 120, 44),
      currentWeek: 5,
      todayWeek: 5,
      weekCount: 20,
      termStartDate: '2026-09-01',
      currentMode: TodayViewMode.week,
      onCommitWeek: (_) {},
      onCommitMode: (_) {},
    );
    await tester.pumpAndSettle();
    expect(campusOverlayDepth.value, 1);
    expect(campusOverlayMountedDepth.value, 1);
    expect(lastGeometry()['visible'], isFalse);

    compass.dismiss();
    await tester.pump(const Duration(milliseconds: 80));
    expect(campusOverlayDepth.value, 0);
    expect(campusOverlayMountedDepth.value, 1);
    expect(lastGeometry()['visible'], isFalse, reason: '罗盘 160ms 退场期间原生底栏不得提前恢复');
    await tester.pumpAndSettle();
    expect(campusOverlayMountedDepth.value, 0);
    expect(lastGeometry()['visible'], isTrue);

    // R1-X3: 鸿蒙快速退栈 180ms 后立即推入新页，再过 64ms，底栏裁剪边与多路由最大进度严格对齐
    nav.currentState!.push<void>(CampusPageRoute<void>(builder: (_) => const Scaffold(body: Text('页 A'))));
    await tester.pumpAndSettle();
    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    nav.currentState!.push<void>(CampusPageRoute<void>(builder: (_) => const Scaffold(body: Text('页 B'))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    final multiGeo = lastGeometry();
    final multiLeave = campusRouteMultiLeaveProgress(ModalRoute.of(hostContext)!, following: false);
    expect(multiLeave, isNotNull);
    expect(multiGeo['cover']! as double, closeTo(width * (1 - multiLeave!), 1e-3));
    expect(multiGeo['shift']! as double, closeTo(-width * multiLeave, 1e-3));
    await tester.pumpAndSettle();
    nav.currentState!.pop();
    await tester.pumpAndSettle();

    // P2-1: 安卓/自绘回退分支 active=false（如清除漫画数据）不隐藏 CampusFloatingBar，仅键盘弹出时隐藏
    debugCampusOhosOverride = false;
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: campusTheme(),
        home: Scaffold(
          body: Stack(
            children: [
              CampusAdaptiveNavigationBar(
                items: const [
                  CampusNavItem(label: '书架', icon: CampusIcons.library),
                  CampusNavItem(label: '更多', icon: CampusIcons.manage),
                ],
                selected: 0,
                onSelected: (_) {},
                keyboard: false,
                active: false,
                nativeHeight: null,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    final offstage = tester.widget<Offstage>(find.descendant(of: find.byType(CampusFloatingBar), matching: find.byType(Offstage)));
    expect(offstage.offstage, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(campusPrivacyMaskDepth.value, 0);
  });

  testWidgets('R2-X6 TodayCompass 首帧建树前立即关闭不残留浮层、不抛异常、深度归零且底层可点击', (tester) async {
    final compass = TodayCompassController();
    addTearDown(compass.dispose);
    var underlyingTaps = 0;
    late BuildContext hostContext;

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              hostContext = context;
              return Center(
                child: ElevatedButton(
                  onPressed: () => underlyingTaps++,
                  child: const Text('底层按钮'),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // openInteractive() 与 dismiss(immediate: true) 之间不执行任何 pump（OverlayEntry.mounted 仍为 false）。
    compass.openInteractive(
      context: hostContext,
      anchorRect: const Rect.fromLTWH(20, 40, 120, 44),
      currentWeek: 5,
      todayWeek: 5,
      weekCount: 20,
      termStartDate: '2026-09-01',
      currentMode: TodayViewMode.week,
      onCommitWeek: (_) {},
      onCommitMode: (_) {},
    );
    compass.dismiss(immediate: true);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(compass.isOpen, isFalse);
    expect(campusOverlayDepth.value, 0);
    expect(campusOverlayMountedDepth.value, 0);
    await tester.tap(find.text('底层按钮'));
    await tester.pump();
    expect(underlyingTaps, 1, reason: '不得残留全屏 HitTestBehavior.opaque 遮罩挡住底层点击');
  });

  testWidgets('R1-X1 PIN 锁屏再重新解锁后，锁定前打开的批量操作确认弹窗不得继续写入', (tester) async {
    debugCampusOhosOverride = true;
    debugCampusOhosApiVersion = 26;
    debugCampusOsOverride = CampusOs.ohos;
    campusGlassReady.value = true;
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    final workspace = _MangaWorkspace(pin: true);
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
      displayOrientation: _Display(),
    );
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: MangaPage(runtime: runtime),
        ),
      );
      await tester.pumpAndSettle();
      // 首次 PIN 解锁（1234）
      for (final digit in '1234'.split('')) {
        await tester.tap(find.text(digit).first);
        await tester.pump();
      }
      await tester.tap(find.text('解锁'));
      await tester.pumpAndSettle();

      // 长按进入多选并打开「标未读」确认弹窗
      await tester.longPress(find.text('合成星图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('标未读'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('标记未读'), findsOneWidget);

      // 切后台触发 PIN 锁定（lockRevision 递增），回前台并再次输入 1234 解锁
      final change = tester.binding.handleAppLifecycleStateChanged;
      change(AppLifecycleState.resumed);
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.hidden);
      change(AppLifecycleState.paused);
      await tester.pump();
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

      // 重新解锁后，锁定前残留的旧确认弹窗即使被点按确认，也绝不得写入数据库
      if (find.text('标记未读').evaluate().isNotEmpty) {
        await tester.tap(find.text('标记未读'));
        await tester.pumpAndSettle();
      }
      expect(workspace.markAllReadCalls, 0, reason: '重新解锁后不得沿用锁定前的批量授权');
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      service.dispose();
      await tester.runAsync(fixture.close);
    }
  });

  testWidgets('R2-N2 被上层整页盖住的五栏页不受上层键盘影响触发 hide，返回无淡入', (tester) async {
    debugCampusOhosOverride = true;
    debugCampusOhosApiVersion = 26;
    final nav = GlobalKey<NavigatorState>();
    var keyboardInset = 0.0;
    late StateSetter setAppState;
    const fiveItems = [
      CampusNavItem(label: '书架', icon: CampusIcons.library),
      CampusNavItem(label: '更新', icon: CampusIcons.reminder),
      CampusNavItem(label: '历史', icon: CampusIcons.history),
      CampusNavItem(label: '浏览', icon: CampusIcons.compass),
      CampusNavItem(label: '更多', icon: CampusIcons.manage),
    ];

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          setAppState = setState;
          return MaterialApp(
            navigatorKey: nav,
            theme: campusTheme(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(viewInsets: EdgeInsets.only(bottom: keyboardInset)),
              child: child!,
            ),
            home: CampusAdaptiveNavScope(
              builder: (context, nativeHeight) => Scaffold(
                body: Stack(
                  children: [
                    const Center(child: Text('五栏页')),
                    CampusAdaptiveNavigationBar(
                      items: fiveItems,
                      selected: 0,
                      onSelected: (_) {},
                      keyboard: MediaQuery.viewInsetsOf(context).bottom > 0,
                      nativeHeight: nativeHeight,
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    await tester.pumpAndSettle();

    // 推入上层搜索页并在上层页弹出再收起键盘：底层五栏页全程 0 hide、0 重发 show
    tabCalls.clear();
    nav.currentState!.push<void>(CampusPageRoute<void>(builder: (_) => const Scaffold(body: Text('全局搜索'))));
    await tester.pumpAndSettle();
    setAppState(() => keyboardInset = 280);
    await tester.pump();
    setAppState(() => keyboardInset = 0);
    await tester.pump();
    nav.currentState!.pop();
    await tester.pumpAndSettle();

    expect(tabCalls.where((c) => c.method == 'hide'), isEmpty);
    expect(tabCalls.where((c) => c.method == 'show'), isEmpty);
    expect(lastGeometry()['visible'], isTrue);
    expect(lastGeometry()['interactive'], isTrue);

    // 回到顶层五栏页后自己弹出键盘：仍正常发 hide
    tabCalls.clear();
    setAppState(() => keyboardInset = 280);
    await tester.pump();
    expect(tabCalls.map((c) => c.method), contains('hide'));
  });
}
