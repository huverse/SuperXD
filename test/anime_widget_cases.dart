import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/local/anime_tracker_vault.dart';
import 'package:superxd/local/cinema_mode_store.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_paste_button.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/native_glass.dart' show debugCampusOhosOverride;
import 'package:superxd/toolbox/cinema/anime/anime_follow_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_more_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_timeline_view.dart';
import 'package:superxd/toolbox/cinema/cinema_models.dart';
import 'package:superxd/toolbox/cinema/cinema_page.dart';
import 'package:superxd/toolbox/cinema/cinema_parse_section.dart';
import 'package:superxd/toolbox/cinema/cinema_player_page.dart';
import 'package:superxd/toolbox/cinema/cinema_rule.dart';
import 'package:superxd/toolbox/cinema/cinema_service.dart';
import 'package:superxd/toolbox/cinema/cinema_shell.dart';
import 'package:superxd/toolbox/cinema/cinema_store.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_image.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'anime_shortcut_cases.dart' show AnimeTestGate;
import 'cinema_test.dart' show packageBytes;
import 'manga_ui_support.dart' show MangaWidgetTest;
import 'toolbox_test_support.dart';

const _title = '合成星轨';
const _subjectId = 'sky';

class _DeferredSources extends Fake implements CinemaStore {
  final pending = Completer<List<CinemaSourceRef>>();
  String? requestedKey;

  @override
  Future<List<CinemaSourceRef>> titleSources(String key) {
    requestedKey = key;
    return pending.future;
  }
}

/// 模式切换不卸载找片页，专门挂起同意查询和续播读取以模拟切走后收到结果。
class _DeferredCinema extends Fake implements CinemaService {
  final consent = Completer<List<CinemaRule>>();
  bool checking = false;
  final searches = <String>[];

  @override
  final _DeferredSources store = _DeferredSources();
  @override
  final CinemaPackage package = decodeCinemaPackage(packageBytes());
  @override
  Future<CinemaPackage> usable() async => package;
  @override
  Future<CinemaPackage> rules({bool force = false}) async => package;
  @override
  List<CinemaHistory> peekHistory() => [
    CinemaHistory(
      key: 'film', name: '合成旧片', cover: '', ruleId: 'alpha', source: '1',
      road: 0, episode: 0, episodeName: '第一集', position: const Duration(minutes: 1),
      duration: const Duration(minutes: 40), updatedAt: DateTime.now().toUtc(),
    ),
  ];

  @override
  Future<List<CinemaRule>> unconsentedRules(CinemaPackage package) {
    checking = true;
    return consent.future;
  }

  @override
  Stream<CinemaSearchResult> search(String keyword, {Future<void>? cancel, bool fresh = false}) {
    searches.add(keyword);
    return const Stream.empty();
  }

  @override
  Future<void> close() async {}
}

/// 使用百宝箱真实服务工厂、两个独立库与文件偏好。普通影院只读合成规则。
class _Cinema {
  _Cinema(this.tester);
  final WidgetTester tester;
  final tools = ToolboxFixture();
  final gate = AnimeTestGate(enabled: true);
  late final prefs = FileCinemaModePrefStore(tools.directory);
  final trackerVault = MemoryAnimeTrackerVault();
  final syncCredentialVault = MemoryAnimeSyncCredentialVault();
  final syncKeyVault = MemoryAnimeSyncKeyVault();
  final opened = <AnimeWorkspacePort>[];
  bool offline = false;
  _DeferredCinema? deferred;
  Completer<void>? pendingRules;
  int requests = 0;

  late final runtime = ToolboxRuntime.testing(
    catalog: toolboxCatalog,
    store: tools.store,
    downloads: tools.manager,
    base: Directory('${tools.directory.path}/toolbox'),
    features: gate,
    services: {CinemaService.serviceId: ?deferred},
    cinemaModePrefStore: prefs,
    cinemaRules: () async {
      requests++;
      await pendingRules?.future;
      if (offline) throw const SocketException('模拟断网');
      return Uint8List.fromList(packageBytes());
    },
    openAnimeGatewayWorkspace: () async {
      final workspace = await openAnimeGatewayWorkspace(
        tools.directory,
        network: const OnlineNetworkPolicy(),
        trackerVault: trackerVault,
        syncCredentialVault: syncCredentialVault,
        syncKeyVault: syncKeyVault,
      );
      opened.add(workspace);
      return workspace;
    },
  );

  Future<void> seed() async {
    final workspace = await openAnimeGatewayWorkspace(tools.directory, network: const OnlineNetworkPolicy());
    try {
      // 同一个 UTC 日期、校园日界前后两分钟，避免运行恰好跨日时分组断言漂移。
      final now = DateTime.utc(2024, 12, 31, 16, 1);
      final subject = AnimeSubject(subjectId: _subjectId, title: _title, updatedAt: now);
      await workspace.upsertSubject(subject);
      await workspace.saveFollow(AnimeFollowRecord(
        subjectId: _subjectId,
        status: AnimeFollowStatus.watching,
        updatedAt: now,
      ));
      for (final episode in [1, 2]) {
        await workspace.saveProgress(AnimeWatchProgress(
          subjectId: _subjectId,
          episodeId: 'ep$episode',
          episodeTitle: episode == 1 ? '黎明' : '日落',
          episodeNumber: episode.toDouble(),
          positionMs: 60000,
          durationMs: 1200000,
          updatedAt: now.subtract(Duration(minutes: (2 - episode) * 2)),
        ));
      }
    } finally {
      await workspace.close();
    }
  }

  Future<void> show({CinemaMode? initialMode, Widget? page, double scale = 1}) async {
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: page ?? CinemaShell(runtime: runtime, initialMode: initialMode),
    ));
  }

  Future<void> unmount() async {
    await tester.pumpWidget(const SizedBox.shrink());
    // 关库由页面发起，等待同一个 Future，避免上一页尚在释放时重开。
    for (final workspace in opened) {
      await tester.resolve(workspace.close());
    }
    opened.clear();
    await tester.resolve(prefs.loadLastMode());
  }

  Future<void> selectMode(CinemaMode mode) async {
    await tester.tapWhenReady(find.byTooltip('切换模式'));
    await tester.tapWhenReady(find.text(mode == CinemaMode.normal ? '普通模式（影视找片与解析）' : '动漫模式（番剧追更与弹幕）'));
  }

  Future<void> tab(String label, int index) async {
    final bar = find.byType(CampusNavigationBar);
    await tester.tapWhenReady(find.descendant(of: bar, matching: find.text(label)));
    if (label == '时间表') await tester.see(find.byType(AnimeTimelineView));
    await tester.pumpAndSettle();
    expect(tester.widget<CampusNavigationBar>(bar).selected, index);
  }
}

Future<void> _withCinema(WidgetTester tester, Future<void> Function(_Cinema) verify) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(430, 910);
  addTearDown(tester.view.reset);
  final cinema = _Cinema(tester);
  await tester.runAsync(cinema.tools.initialize);
  try {
    await verify(cinema);
  } finally {
    final pending = cinema.pendingRules;
    if (pending != null && !pending.isCompleted) pending.complete();
    await cinema.unmount();
    await cinema.gate.close();
    final service = cinema.runtime.peekService<CinemaService>(CinemaService.serviceId);
    if (service != null) await tester.resolve(service.close());
    await tester.runAsync(cinema.tools.close);
  }
}

void animeWidgetTests() {
  for (final consented in [true, false]) {
    testWidgets('切入动漫后迟到的${consented ? "已同意" : "未同意"}结果不再发起搜索或弹授权', (tester) async {
      await _withCinema(tester, (cinema) async {
        final service = cinema.deferred = _DeferredCinema();
        await cinema.show();
        await tester.see(find.text('片名'));
        await tester.enterText(find.byType(TextField), '合成片名');
        await tester.tapWhenReady(find.text('搜索'));
        await tester.until(() => service.checking, '等待查到片源同意的请求');
        await cinema.selectMode(CinemaMode.anime);
        await tester.see(find.text('当前版本尚未接入番剧库'));
        service.consent.complete(consented ? const [] : service.package.rules);
        await tester.pumpAndSettle();
        expect(service.searches, isEmpty);
        expect(find.text('同意并搜索'), findsNothing);
        await cinema.selectMode(CinemaMode.normal);
        await tester.see(find.text('合成片名'));
        await tester.tapWhenReady(find.text('搜索'));
        await tester.pumpAndSettle();
        expect(find.text('同意并搜索'), findsNothing);
        expect(service.searches, ['合成片名']);
      });
    });
  }

  testWidgets('续播读取历史片源期间切入动漫，迟到的结果不能推入播放器', (tester) async {
    await _withCinema(tester, (cinema) async {
      final service = cinema.deferred = _DeferredCinema();
      await cinema.show();
      await tester.tapWhenReady(find.text('合成旧片'));
      expect(service.store.requestedKey, 'film');
      await cinema.selectMode(CinemaMode.anime);
      await tester.see(find.text('当前版本尚未接入番剧库'));
      service.store.pending.complete(const []);
      await tester.pumpAndSettle();
      expect(find.byType(CinemaPlayerPage), findsNothing);
      expect(find.text('当前版本尚未接入番剧库'), findsOneWidget);
    });
  });

  testWidgets('动漫换栏动画中立即返回普通影院，空闲时释放交互标记', (tester) async {
    await _withCinema(tester, (cinema) async {
      await cinema.show();
      await tester.see(find.text('片名'));
      await cinema.selectMode(CinemaMode.anime);
      await tester.see(find.text('当前版本尚未接入番剧库'));
      await tester.pumpAndSettle();
      expect(campusInteractionActive.value, isFalse);
      await tester.tap(find.text('追番'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(campusInteractionActive.value, isTrue);
      // 不能用 tapWhenReady，等待按钮的过程中切栏动画就播完了。
      await tester.tap(find.byTooltip('切换模式').last);
      await tester.pump();
      await tester.tapWhenReady(find.text('普通模式（影视找片与解析）'));
      await tester.pumpAndSettle();
      expect(find.text('片名'), findsOneWidget);
      expect(campusInteractionActive.value, isFalse);
    });
  });

  testWidgets('历史分段切换滑动期间切栏，隐藏分段释放交互标记并保留选项', (tester) async {
    await _withCinema(tester, (cinema) async {
      await tester.resolve(cinema.seed());
      await cinema.show(initialMode: CinemaMode.anime);
      await tester.see(find.text('查看在看'));
      await cinema.tab('历史', 3);
      await tester.see(find.text('2025年1月1日'));
      await tester.tap(find.text('离线'));
      await tester.pump();
      await tester.tap(find.descendant(of: find.byType(CampusNavigationBar), matching: find.text('推荐')));
      await tester.pumpAndSettle();
      expect(campusInteractionActive.value, isFalse);
      await cinema.tab('历史', 3);
      expect(find.text('离线'), findsOneWidget);
      await tester.see(find.text('没有离线观看记录'));
    });
  });

  testWidgets('普通影院数据库无法打开时可改用动漫工作区', (tester) async {
    await _withCinema(tester, (cinema) async {
      await tester.runAsync(() async {
        final file = File('${cinema.tools.directory.path}/toolbox/cinema/cinema.db');
        await file.parent.create(recursive: true);
        await file.writeAsString('invalid database');
      });
      await cinema.show();
      await tester.see(find.text('准备失败'));
      await cinema.selectMode(CinemaMode.anime);
      await tester.see(find.text('当前版本尚未接入番剧库'));
      await cinema.tab('追番', 2);
      expect(find.text('还没有追番'), findsOneWidget);
      expect(cinema.requests, 0);
    });
  });

  testWidgets('灰度关闭优先于快捷入口与偏好，保留普通影院两段且不开动漫库', (tester) async {
    await _withCinema(tester, (cinema) async {
      await tester.resolve(cinema.prefs.saveStartupMode(CinemaStartupMode.anime));
      cinema.gate.enable(false);
      await cinema.show(initialMode: CinemaMode.anime);
      await tester.see(find.text('片名'));
      expect(find.text('电影院'), findsOneWidget);
      expect(find.byTooltip('切换模式'), findsNothing);
      expect(find.byTooltip('普通模式管理'), findsNothing);
      expect(find.byType(CampusNavigationBar), findsNothing);
      expect(cinema.opened, isEmpty);
      await tester.tapWhenReady(find.text('解析'));
      await tester.see(find.text('视频页面地址'));
      await tester.tapWhenReady(find.text('找片'));
      await tester.see(find.text('片名'));
      expect(await tester.resolve(cinema.prefs.loadStartupMode()), CinemaStartupMode.anime);
      await tester.enterText(find.byType(TextField), '保留搜索词');
      cinema.gate.enable(true);
      await tester.see(find.byTooltip('切换模式'));
      expect(find.text('保留搜索词'), findsOneWidget);
      cinema.gate.enable(false);
      await tester.pump();
      expect(find.text('保留搜索词'), findsOneWidget);
      expect(cinema.opened, isEmpty);
    });
  });

  testWidgets('解析忙碌时远程收回分段，顶栏立即恢复模式切换', (tester) async {
    await _withCinema(tester, (cinema) async {
      await cinema.show();
      await tester.see(find.text('片名'));
      await tester.tapWhenReady(find.text('解析'));
      await tester.see(find.text('视频页面地址'));
      CinemaScope.of(tester.element(find.byType(CinemaParseSection))).busy(CinemaParseSection.sectionId, true);
      await tester.pump();
      CinemaModeTitle title() => tester.widget<CinemaModeTitle>(find.byType(CinemaModeTitle));
      expect(title().onSwitch, isNull);
      cinema.gate.enableParse(false);
      await tester.pump();
      expect(find.text('视频页面地址'), findsNothing);
      expect(title().onSwitch, isNotNull);
      await cinema.selectMode(CinemaMode.anime);
      await tester.see(find.text('当前版本尚未接入番剧库'));
    });
  });

  testWidgets('普通模式规则断网仍可切换、操作五栏并保留两个模式的状态', (tester) async {
    await _withCinema(tester, (cinema) async {
      cinema.offline = true;
      await tester.resolve(cinema.seed());
      await cinema.show();
      await tester.see(find.text('连不上服务器，拿不到片源规则'));
      expect(cinema.requests, 1);
      await cinema.selectMode(CinemaMode.anime);
      await tester.see(find.text('查看在看'));
      await cinema.tab('时间表', 1);
      expect(find.text('查看在看'), findsOneWidget);
      await cinema.tab('推荐', 0);
      await cinema.tab('追番', 2);
      await tester.see(find.text(_title));
      await cinema.tab('历史', 3);
      expect(find.byType(AnimeHistoryView), findsOneWidget);
      await cinema.tab('更多', 4);
      expect(find.text('离线占用'), findsOneWidget);
      await cinema.selectMode(CinemaMode.normal);
      await tester.see(find.text('重试'));
      cinema.offline = false;
      await tester.tapWhenReady(find.text('重试'));
      await tester.see(find.text('片名'));
      await tester.enterText(find.byType(TextField), '保留输入');
      await cinema.selectMode(CinemaMode.anime);
      await tester.see(find.text('离线占用'));
      expect(cinema.opened, hasLength(1));
      await cinema.selectMode(CinemaMode.normal);
      await tester.see(find.text('保留输入'));
      expect(cinema.requests, 2);
    });
  });

  testWidgets('快捷入口跳过普通规则，设置记住上次后重开仍进入动漫，远程关闭立即回普通', (tester) async {
    await _withCinema(tester, (cinema) async {
      cinema.offline = true;
      await cinema.show(initialMode: CinemaMode.anime);
      await tester.see(find.text('当前版本尚未接入番剧库'));
      await cinema.tab('更多', 4);
      final service = tester.widget<AnimeMoreView>(find.byType(AnimeMoreView)).service;
      expect(cinema.requests, 0);
      await tester.tapWhenReady(find.byTooltip('设置'));
      await tester.tapWhenReady(find.text('浏览与追番'));
      await tester.tapWhenReady(find.text('记住上次'));
      await tester.until(() => !service.busy && service.settings.startupMode == CinemaStartupMode.rememberLast, '保存启动模式');
      await cinema.unmount();
      final file = FileCinemaModePrefStore(cinema.tools.directory);
      expect(await tester.resolve(file.loadStartupMode()), CinemaStartupMode.rememberLast);
      expect(await tester.resolve(file.loadLastMode()), CinemaMode.anime);
      await cinema.show();
      await tester.see(find.byType(CampusNavigationBar));
      expect(cinema.requests, 0);
      cinema.gate.enable(false);
      await tester.see(find.text('连不上服务器，拿不到片源规则'));
      expect(find.byTooltip('切换模式'), findsNothing);
      expect(find.byType(CampusNavigationBar), findsNothing);
    });
  });

  testWidgets('默认动漫独立启动，普通规则仍在加载时可立即切回，迟到的失败只在普通页显示', (tester) async {
    await _withCinema(tester, (cinema) async {
      cinema.offline = true;
      final pending = cinema.pendingRules = Completer<void>();
      await tester.resolve(cinema.prefs.saveStartupMode(CinemaStartupMode.anime));
      await cinema.show();
      await tester.see(find.text('当前版本尚未接入番剧库'));
      expect(cinema.requests, 0);
      await cinema.selectMode(CinemaMode.normal);
      await tester.until(() => cinema.requests == 1, '普通影院开始取规则');
      await cinema.selectMode(CinemaMode.anime);
      await tester.see(find.text('当前版本尚未接入番剧库'));
      pending.complete();
      await cinema.tab('更多', 4);
      expect(find.text('重试'), findsNothing);
      await cinema.selectMode(CinemaMode.normal);
      await tester.see(find.text('连不上服务器，拿不到片源规则'));
      expect(cinema.requests, 1);
    });
  });

  testWidgets('鸿蒙解析粘贴控件随模式隐藏和恢复，保留原输入', (tester) async {
    const channel = MethodChannel('superxd/paste_button');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    debugCampusOhosOverride = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugCampusOhosOverride = null;
    });
    await _withCinema(tester, (cinema) async {
      await cinema.show();
      await tester.see(find.text('片名'));
      await tester.tapWhenReady(find.text('解析'));
      await tester.see(find.text('视频页面地址'));
      await tester.enterText(find.byType(TextField), '合成播放页');
      expect(calls.last, 'sync');
      await cinema.selectMode(CinemaMode.anime);
      await tester.see(find.text('当前版本尚未接入番剧库'));
      expect(calls.last, 'hide');
      final paste = find.byType(CampusPasteButton, skipOffstage: false);
      expect(tester.widget<CampusPasteButton>(paste).enabled, isFalse);
      await cinema.selectMode(CinemaMode.normal);
      await tester.see(find.text('合成播放页'));
      expect(tester.widget<CampusPasteButton>(paste).enabled, isTrue);
      expect(calls.last, 'sync');
    });
  });

  testWidgets('空库离线手动添加在看，重新打开后可从推荐进入在看分组', (tester) async {
    await _withCinema(tester, (cinema) async {
      cinema.offline = true;
      await cinema.show(initialMode: CinemaMode.anime);
      await tester.see(find.text('当前版本尚未接入番剧库'));
      await cinema.tab('追番', 2);
      expect(find.text('还没有追番'), findsOneWidget);
      expect(find.text('手动添加'), findsNothing);
      await tester.tapWhenReady(find.byTooltip('更多操作'));
      await tester.tapWhenReady(find.text('手动添加'));
      await tester.see(find.text('手动添加追番'));
      final name = find.byType(TextField);
      await tester.tapWhenReady(find.text('添加'));
      await tester.see(find.text('输入番剧名称'));
      await tester.enterText(name, '合成番.mp4');
      await tester.tapWhenReady(find.text('添加'));
      await tester.see(find.textContaining('移除链接'));
      expect(await tester.resolve(cinema.opened.single.listFollows()), isEmpty);
      await tester.enterText(name, '  $_title  ');
      await tester.tapWhenReady(find.text('添加'));
      await tester.see(find.text(_title));
      final entry = (await tester.resolve(cinema.opened.single.listFollows())).single;
      expect(entry.status, AnimeFollowStatus.watching);
      expect(entry.subject?.title, _title);
      await cinema.unmount();
      await cinema.show(initialMode: CinemaMode.anime);
      await tester.tapWhenReady(find.text('查看在看'));
      await tester.see(find.byType(AnimeFollowView));
      await tester.see(find.text(_title));
      final service = tester.widget<AnimeFollowView>(find.byType(AnimeFollowView)).service;
      await tester.longPress(find.widgetWithText(ToolboxImageButton, _title));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tapWhenReady(find.text('状态'));
      await tester.tapWhenReady(find.text('修改番名'));
      await tester.see(find.text('保存'));
      await tester.enterText(find.byType(TextField), '合成新番');
      await tester.tapWhenReady(find.text('保存'));
      await tester.until(
        () => !service.busy && service.followShelf(AnimeFollowStatus.watching).items.singleOrNull?.subject?.title == '合成新番',
        '原位改名',
      );
      await tester.see(find.text('合成新番'));
      final renamed = await tester.resolve(cinema.opened.last.loadFollow(entry.subjectId));
      expect(renamed?.subject?.title, '合成新番');
      expect(cinema.requests, 0);
    });
  });

  testWidgets('320dp 宽两倍字号可切遍五栏并切回普通影院', (tester) async {
    await _withCinema(tester, (cinema) async {
      tester.view.physicalSize = const Size(320, 700);
      await tester.resolve(cinema.seed());
      await cinema.show(initialMode: CinemaMode.anime, scale: 2);
      await tester.see(find.text('查看在看'));
      for (final (index, label) in const ['推荐', '时间表', '追番', '历史', '更多'].indexed) {
        await cinema.tab(label, index);
        expect(tester.takeException(), isNull, reason: label);
      }
      await cinema.selectMode(CinemaMode.normal);
      await tester.see(find.text('片名'));
    });
  });

  testWidgets('追番搜索、排序、布局、五态菜单与确认移除，保留历史', (tester) async {
    await _withCinema(tester, (cinema) async {
      await tester.resolve(cinema.seed());
      await cinema.show(initialMode: CinemaMode.anime);
      await tester.see(find.text('查看在看'));
      await cinema.tab('追番', 2);
      await tester.see(find.byType(AnimeFollowView));
      final service = tester.widget<AnimeFollowView>(find.byType(AnimeFollowView)).service;
      final workspace = cinema.opened.single;
      await tester.tapWhenReady(find.byTooltip('搜索追番'));
      await tester.enterText(find.byType(TextField), '无匹配词');
      await tester.see(find.text('没找到「无匹配词」'));
      await tester.enterText(find.byType(TextField), '合成 星轨');
      await tester.see(find.text(_title));
      await tester.tapWhenReady(find.byTooltip('退出搜索'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tapWhenReady(find.byTooltip('排序与分组'));
      await tester.tapWhenReady(find.text('评分'));
      await tester.tapWhenReady(find.text('应用'));
      await tester.until(() => !service.busy && service.settings.followSort == AnimeFollowSort.rating, '保存排序');
      await tester.tapWhenReady(find.byTooltip('追番布局'));
      await tester.tapWhenReady(find.text('列表'));
      await tester.until(() => !service.busy && service.settings.followLayout == AnimeFollowLayout.list, '保存列表布局');
      expect((await tester.resolve(workspace.loadSettings())).followLayout, AnimeFollowLayout.list);
      for (final next in [
        AnimeFollowStatus.wish,
        AnimeFollowStatus.watched,
        AnimeFollowStatus.onHold,
        AnimeFollowStatus.dropped,
        AnimeFollowStatus.watching,
      ]) {
        await tester.longPress(find.text(_title));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tapWhenReady(find.text('状态'));
        await tester.tapWhenReady(find.text(next.label).last);
        await tester.until(() => !service.busy && service.followCounts[next] == 1, '切换到${next.label}');
        expect((await tester.resolve(workspace.loadFollow(_subjectId)))?.status, next);
      }
      await tester.tapWhenReady(find.text('想看'));
      await tester.see(find.text('没有「想看」的番'));
      await tester.tapWhenReady(find.text('全部'));
      await tester.see(find.text(_title));
      await tester.longPress(find.text(_title));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tapWhenReady(find.text('移除'));
      await tester.see(find.text('移出追番？'));
      expect(await tester.resolve(workspace.listFollows()), hasLength(1));
      await tester.tapWhenReady(find.text('移除').last);
      await tester.see(find.text('还没有追番'));
      expect(await tester.resolve(workspace.listFollows()), isEmpty);
      expect(await tester.resolve(workspace.listHistory()), hasLength(2));
    });
  });

  testWidgets('历史按校园日分组，搜索后单删可撤销，清空所有记录保留追番', (tester) async {
    await _withCinema(tester, (cinema) async {
      await tester.resolve(cinema.seed());
      await cinema.show(initialMode: CinemaMode.anime);
      await tester.see(find.text('查看在看'));
      await cinema.tab('历史', 3);
      final workspace = cinema.opened.single;
      await tester.see(find.text('2025年1月1日'));
      expect(find.text('2024年12月31日'), findsOneWidget);
      await tester.tapWhenReady(find.byTooltip('搜索历史'));
      await tester.enterText(find.byType(TextField), '黎');
      await tester.pump(const Duration(milliseconds: 260));
      await tester.until(() => find.textContaining('日落', findRichText: true).evaluate().isEmpty, '等待搜索结果收敛');
      await tester.see(find.textContaining('黎明', findRichText: true));
      await tester.tapWhenReady(find.byTooltip('更多操作').first);
      await tester.tapWhenReady(find.text('删除这条'));
      await tester.see(find.text('已删除 1 条记录'));
      expect((await tester.resolve(workspace.listHistory())).single.episodeId, 'ep2');
      await tester.tapWhenReady(find.byTooltip('退出搜索'));
      await tester.see(find.textContaining('日落', findRichText: true));
      await tester.tapWhenReady(find.byTooltip('选择'));
      await tester.tapWhenReady(find.text('更多').last);
      await tester.tapWhenReady(find.text('清空历史'));
      await tester.tapWhenReady(find.text('清空'));
      await tester.see(find.text('还没有观看记录'));
      expect(find.text('去发现新番'), findsNothing);
      expect(find.byTooltip('选择'), findsNothing);
      expect(find.text('在线'), findsNothing);
      expect(await tester.resolve(workspace.listHistory()), isEmpty);
      expect(await tester.resolve(workspace.listFollows()), hasLength(1));
    });
  });

  testWidgets('更多页开启无痕，确认清除只影响动漫，不破坏普通影院', (tester) async {
    await _withCinema(tester, (cinema) async {
      await tester.resolve(cinema.seed());
      await cinema.show();
      await tester.see(find.text('片名'));
      final ordinary = cinema.runtime.peekService<CinemaService>(CinemaService.serviceId)!;
      await tester.resolve(ordinary.chooseEngine('mpv'));
      await cinema.selectMode(CinemaMode.anime);
      await tester.see(find.text('查看在看'));
      await cinema.tab('更多', 4);
      final service = tester.widget<AnimeMoreView>(find.byType(AnimeMoreView)).service;
      final workspace = cinema.opened.single;
      await tester.tapWhenReady(find.byType(CampusSwitchTile).first);
      await tester.until(() => !service.busy && service.settings.incognito, '保存无痕模式');
      expect((await tester.resolve(workspace.loadSettings())).incognito, isTrue);
      await cinema.tab('历史', 3);
      expect(find.textContaining('无痕中'), findsOneWidget);
      await cinema.tab('更多', 4);
      await tester.tapWhenReady(find.byTooltip('设置'));
      await tester.tapWhenReady(find.text('浏览与追番'));
      await tester.tapWhenReady(find.text('动漫'));
      await tester.until(() => !service.busy && service.settings.startupMode == CinemaStartupMode.anime, '保存默认动漫模式');
      expect(await tester.resolve(cinema.prefs.loadStartupMode()), CinemaStartupMode.anime);
      await tester.tapWhenReady(find.byTooltip('返回'));
      await tester.tapWhenReady(find.text('隐私与数据'));
      await tester.tapWhenReady(find.text('清除全部动漫数据'));
      await tester.see(find.text('确认清除动漫数据？'));
      expect(await tester.resolve(workspace.listHistory()), hasLength(2));
      await tester.tapWhenReady(find.text('确认清除'));
      await tester.see(find.text('已清除动漫数据'));
      expect(await tester.resolve(workspace.listHistory()), isEmpty);
      expect(await tester.resolve(workspace.listFollows()), isEmpty);
      expect((await tester.resolve(workspace.loadSettings())).incognito, isFalse);
      expect(await tester.resolve(cinema.prefs.loadStartupMode()), CinemaStartupMode.normal);
      expect(await tester.resolve(ordinary.store.preference('engine')), 'mpv');
      expect(await tester.resolve(ordinary.store.package()), isNotNull);
      await tester.tapWhenReady(find.byTooltip('返回'));
      await tester.tapWhenReady(find.byTooltip('返回'));
      await tester.pump(const Duration(milliseconds: 300));
      await cinema.selectMode(CinemaMode.normal);
      await tester.see(find.text('片名'));
    });
  });

  testWidgets('普通影院只在显式注入清理回调时展示菜单，确认前不执行', (tester) async {
    await _withCinema(tester, (cinema) async {
      var calls = 0;
      await cinema.show(page: CinemaPage(runtime: cinema.runtime, titleWidget: const Text('普通模式'), onClearData: () async {
        calls++;
      }));
      await tester.see(find.text('片名'));
      expect(find.text('普通模式'), findsOneWidget);
      await tester.tapWhenReady(find.byTooltip('普通模式管理'));
      await tester.tapWhenReady(find.text('清除普通模式数据'));
      await tester.see(find.text('清除普通模式数据？'));
      expect(calls, 0);
      await tester.tapWhenReady(find.text('清除'));
      await tester.see(find.text('已清除普通模式数据'));
      expect(calls, 1);
      expect(cinema.opened, isEmpty);
    });
  });
}
