import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_bangumi_routes.dart';
import 'package:superxd/domain/anime_catalog.dart' show AnimeCatalogFailure, AnimeGatewayError;
import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_bangumi_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_shield.dart';
import 'package:superxd/toolbox/cinema/anime/anime_storage_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_shader_assets.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_controls.dart' show CinemaFit;
import 'package:superxd/toolbox/endpoint_route_sheet.dart';

import 'anime_ui_settings_shield.dart' show shieldTests;
import 'anime_ui_support.dart';
import 'form_layout_support.dart';
import 'text_fit_support.dart';

class _Store extends Fake implements AnimeGatewayPort, CinemaModePrefStore, AnimeDefaultsPort {
  @override
  bool danDanConfigured = false;

  final defaults = <AnimeDefault<Object>, Object>{};

  @override
  String? normalizeBangumiMirror(String raw) =>
      raw.isEmpty || raw == 'https://catalog.example.org/bgm/api' ? raw : null;

  @override
  T currentDefault<T extends Object>(AnimeDefault<T> key) => (defaults[key] as T?) ?? key.initial;

  @override
  Future<void> saveDefault<T extends Object>(AnimeDefault<T> key, T value) async => defaults[key] = value;

  late final service = AnimeService(workspace: this, modePrefStore: this);
  AnimeSettings saved = const AnimeSettings();
  CinemaStartupMode startup = CinemaStartupMode.normal;
  CinemaMode last = CinemaMode.normal;
  Completer<void>? pending;
  bool reject = false;
  int writes = 0;
  int clears = 0, historyClears = 0, searchClears = 0;
  AnimeFollowSort? sorted;

  @override
  Future<void> clearHistory() async => historyClears++;

  @override
  Future<void> clearSearchHistory() async => searchClears++;

  @override
  Future<AnimeWorkspaceStats> stats() async => const AnimeWorkspaceStats();

  @override
  Future<void> saveStartupMode(CinemaStartupMode mode) async => startup = mode;

  @override
  Future<void> saveLastMode(CinemaMode mode) async => last = mode;

  @override
  Future<void> saveSettings(AnimeSettings settings) async {
    writes++;
    await pending?.future;
    if (reject) throw StateError('本机写入失败');
    saved = AnimeSettings.fromJson(settings.toJson());
  }

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async {
    sorted = query.sort;
    return [];
  }

  @override
  Future<List<AnimeShieldRule>> listShieldRules() async => [];

  @override
  Future<void> clearAll() async {
    clears++;
    defaults.clear();
    saved = const AnimeSettings();
  }

  @override
  Future<void> close() async {}
}

class _NetworkStore extends _Store implements AnimeBangumiRoutePort, AnimeExtensionsPort, AnimeSettingsUpdater {
  @override
  AnimeSettings get currentSettings => saved;
  @override
  Future<void> updateSettings(AnimeSettings Function(AnimeSettings) change) => saveSettings(change(saved));

  DateTime? cooldown;
  final observations = StreamController<void>.broadcast();
  final probes = <String?>[];
  int cancelled = 0;
  bool denied = false;
  bool coverFirst = false;
  (int, DateTime)? measured;

  void observe(int latency) {
    measured = (latency, DateTime.now().toUtc());
    observations.add(null);
  }

  @override
  Future<List<AnimeExtensionItem>> installedSources() async =>
      List.generate(12, (i) => AnimeExtensionItem(id: 'source$i', name: '番源$i', enabled: true));

  @override
  Stream<void> get changes => observations.stream;

  @override
  List<EndpointGroupSnapshot> get bangumiGroups {
    final groups = defaultBangumiGroups(saved);
    if (measured == null) return groups;
    final catalog = groups.first;
    final (latency, now) = measured!;
    return [
      if (coverFirst) groups.last,
      EndpointGroupSnapshot(
        scope: catalog.scope, serviceId: catalog.serviceId, groupId: catalog.groupId, label: catalog.label,
        currentCandidateId: catalog.currentCandidateId, selectionOrigin: catalog.selectionOrigin,
        selectionRevision: catalog.selectionRevision, lastProbedAt: now,
        candidates: [
          for (final c in catalog.candidates)
            if (c.candidateId == catalog.currentCandidateId)
              EndpointCandidateSnapshot(
                candidateId: c.candidateId, label: c.label, host: c.host, retryAfter: cooldown,
                status: cooldown == null ? EndpointHealthStatus.available : EndpointHealthStatus.rateLimited,
                rttMs: latency, evidence: EndpointEvidenceLevel.contentVerified, probedAt: now,
              )
            else c,
        ],
      ),
      if (!coverFirst) groups.last,
    ];
  }

  @override
  Future<void> probeBangumiRoutes({String? candidateId, required Future<void> cancel}) async {
    probes.add(candidateId);
    if (denied) throw const AnimeCatalogFailure(AnimeGatewayError.denied);
    await cancel;
    cancelled++;
  }

  @override
  Future<void> close() => observations.close();
}

class _ClearingStore extends _Store {
  final clearing = Completer<void>();
  bool inProgress = false;
  int reads = 0;

  @override
  bool get danDanConfigured {
    reads++;
    if (inProgress) throw StateError('清除中不能访问引擎');
    return true;
  }

  @override
  Future<void> clearAll() async {
    inProgress = true;
    await clearing.future;
    await super.clearAll();
    inProgress = false;
  }
}

class _AutoTracker extends Fake implements AnimeAutoTrackingPort {
  @override
  bool autoPushEnabled = false;
  String? owner;

  @override
  Future<AnimeTrackingAccount?> trackingAccount() async => (
    nickname: '测试账号',
    username: 'test-account',
    pkce: false,
    linkedFromShared: false,
    needsReauth: false,
    pending: null,
  );

  @override
  Future<void> setAutoPush(bool enabled, {required String username}) async {
    owner = username;
    autoPushEnabled = enabled;
  }
}

class _CoverService extends AnimeService {
  _CoverService({required super.workspace});
  int clears = 0;

  @override
  Future<int> coverCacheBytes() async => 1536 << 10;

  @override
  Future<bool> clearCoverCache() async {
    clears++;
    return true;
  }
}

Future<void> _open(WidgetTester tester, _Store store, {bool dark = false}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 720);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(palette: dark ? CampusPalette.darkValues.last : CampusPalette.values.first),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
        child: child!,
      ),
      home: AnimeSettingsPage(service: store.service),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _select(WidgetTester tester, String label, [String? option]) async {
  final field = label == '自动' || label == '关闭'
      ? find.descendant(of: find.byKey(const ValueKey('setting-skip')), matching: find.text(label))
      : find.text(label);
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
  await tester.tap(field);
  await tester.pumpAndSettle();
  if (option != null) {
    final item = find.text(option).last;
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
  }
  expect(tester.takeException(), isNull);
  expect(scanTexts(tester).where((issue) => issue.kind.startsWith('clip-') || issue.kind == 'parent-clip'), isEmpty);
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

void _settingsTest(
  String name,
  Future<void> Function(WidgetTester tester, _Store store) exercise, {
  bool dark = false,
}) => _testWithStore(name, _Store.new, exercise, dark: dark);

void _testWithStore<T extends _Store>(
  String name,
  T Function() create,
  Future<void> Function(WidgetTester tester, T store) exercise, {
  bool dark = false,
}) {
  testWidgets(name, (tester) async {
    final store = create();
    try {
      await _open(tester, store, dark: dark);
      await exercise(tester, store);
    } finally {
      if (store.pending case final pending? when !pending.isCompleted) pending.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await store.service.close();
    }
  });
}

void main() {
  settingsTests();
  bangumiRouteTests();
}

void bangumiRouteTests() {
  const entry = 'Bangumi 线路与测速';
  const disabled = '仅官方模式下停用';
  final sheet = find.byType(EndpointRouteSheet);
  Finder inside(Finder finder) => find.descendant(of: sheet, matching: finder);
  Finder option(AnimeBangumiHostMode mode) => inside(find.byKey(ValueKey(mode)));
  void networkTest(
    String name,
    Future<void> Function(WidgetTester, _NetworkStore) exercise, {
    bool dark = false,
  }) => _testWithStore(name, _NetworkStore.new, (tester, store) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await exercise(tester, store);
  }, dark: dark);

  networkTest('搜索按别名定位线路和中继，两张卡间隔 12dp，打开不测速', (tester, store) async {
    for (final (words, target) in [
      ('Bangumi 线路 测速 接口 镜像 API CDN 大陆优先', 'bangumiRoutes'),
      ('封面 海报 中继 图床 wsrv', 'coverRelay'),
    ]) {
      for (final word in words.split(' ')) {
        await tester.enterText(find.byType(TextField), word);
        await tester.pumpAndSettle();
        expect(find.byKey(ValueKey('setting-hit-$target')), findsOneWidget, reason: word);
      }
    }
    await _select(tester, '封面大陆中继');
    final cards = find.byType(CampusSettingGroup);
    expect(cards, findsNWidgets(2));
    expect(tester.getTopLeft(cards.last).dy - tester.getBottomLeft(cards.first).dy, 12);
    expect(find.descendant(of: cards.first, matching: find.text('番源管理')), findsOneWidget);
    expect(find.text('12个'), findsOneWidget);
    for (final label in [entry, '访问方式', '公共目录镜像', '封面大陆中继']) {
      expect(find.descendant(of: cards.last, matching: find.text(label)), findsOneWidget);
    }
    expect(findDotted('自动 · 未测速'), findsOneWidget);
    expect(find.text('官方图床连不上时使用'), findsOneWidget);
    expect(store.probes, isEmpty);
    expect(store.writes, 0);
  });

  networkTest('360dp 大字号访问方式四格同步，官方模式保留并停用镜像与中继', (tester, store) async {
    const mirror = 'https://catalog.example.org/bgm/api';
    await store.service.updateSettings((s) => s.copyWith(bangumiMirror: mirror));
    await _select(tester, '番源与网络');
    await _select(tester, '访问方式', '大陆优先');
    await _select(tester, entry);
    expect(tester.widget<EndpointRouteSheet>(sheet).subtitle, 'Bangumi');
    expect(inside(find.text('优先用已核验的大陆可达线路')), findsOneWidget);
    expect(inside(find.text('镜像可收到搜索词和筛选条件，账号授权只发给官方')), findsOneWidget);
    expect(inside(find.textContaining('不支持评论，评论仍走官方')), findsOneWidget);
    expect(inside(find.textContaining('部分接口未核实')), findsWidgets);
    expect(tester.widget<EndpointRouteSheet>(sheet).groups.map((g) => g.label), ['公共目录', '封面']);
    final boxes = [for (final m in AnimeBangumiHostMode.values) tester.getRect(option(m))];
    expect(boxes.map((b) => b.height), everyElement(48));
    expect(boxes.map((b) => b.width), everyElement(152));
    for (final m in AnimeBangumiHostMode.values) {
      final surface = find.descendant(of: option(m), matching: find.byType(CampusGlassButtonSurface));
      expect(tester.getSize(surface).height, 38);
    }
    expect(boxes[0].top, boxes[1].top);
    expect(boxes[2].top, boxes[3].top);
    expect(boxes[2].left, boxes[0].left);
    expect(boxes[3].left - boxes[2].right, 8);
    expect(boxes[2].top - boxes[0].bottom, 8);
    expect(store.probes, isEmpty);
    await tester.tap(option(AnimeBangumiHostMode.official));
    await tester.pumpAndSettle();
    expect(store.saved.bangumiHostMode, AnimeBangumiHostMode.official);
    expect(inside(find.text('只连 Bangumi 官方，不用镜像和中继')), findsOneWidget);
    expect(inside(find.text(disabled)), findsNWidgets(3));
    for (final name in ['内置镜像', '自选镜像', '大陆中继']) {
      final probe = inside(find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '重新测速 $name'));
      expect(tester.widget<IconButton>(probe).onPressed, isNull);
      final row = inside(find.text(name));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.text('开启封面大陆中继？'), findsNothing);
      expect(store.saved.bangumiPinnedApiCandidate, isEmpty);
      expect(store.saved.bangumiPinnedCoverCandidate, isEmpty);
    }
    await tester.tap(inside(find.text('重新测速')));
    await tester.pump();
    expect(inside(find.text('停止 0/3')), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(store.cancelled, 1);
    await _back(tester);
    expect(find.text('仅官方'), findsOneWidget);
    expect(find.text(disabled), findsNWidgets(2));
    expect(store.saved.bangumiMirror, mirror);
    expect(store.probes, [null]);
    await _select(tester, '访问方式', '自动');
    expect(find.text(mirror), findsOneWidget);
  }, dark: true);

  networkTest('摘要只接收观察流，300ms 和 950ms 都用提示色，无胶囊且不写偏好', (tester, store) async {
    await _select(tester, '番源与网络');
    for (final latency in [299, 300, 950]) {
      store.observe(latency);
      await tester.pumpAndSettle();
      final summary = findDotted('自动 · 官方 next · ${latency}ms');
      final palette = CampusPalette.of(tester.element(summary));
      final style = tester.widget<DotSeparatedText>(summary).style!;
      expect(style.color, latency < 300 ? palette.onSurfaceVariant : palette.attentionText);
      expect(tester.getTopLeft(summary).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.text(entry)).dy));
      expect(find.byType(EndpointHealthPill), findsNothing);
    }
    expect(store.probes, isEmpty);
    expect(store.writes, 0);
  });

  testWidgets('目录状态按分组和当前候选取值，十分钟到期自行变灰且不触发探测', (tester) async {
    final store = _NetworkStore()
      ..coverFirst = true
      ..saved = const AnimeSettings(bangumiPinnedApiCandidate: BangumiCandidate.api);
    final status = find.byType(EndpointHealthPill);
    BoxDecoration dot() => tester.widget<Container>(find.descendant(
      of: status,
      matching: find.byWidgetPredicate((w) =>
          w is Container && w.decoration is BoxDecoration && (w.decoration! as BoxDecoration).shape == BoxShape.circle),
    )).decoration! as BoxDecoration;
    try {
      store.observe(185);
      await animePump(tester, Scaffold(body: AnimeCatalogRouteStatus(service: store.service)));
      expect(find.text('官方 API'), findsOneWidget);
      expect(find.text('官方图床'), findsNothing);
      expect(tester.widget<EndpointHealthPill>(status).onTap, isNull);
      expect(find.text('185ms'), findsOneWidget);
      expect(dot().color, isNotNull);
      store.observe(300);
      await tester.pumpAndSettle();
      expect(find.text('300ms'), findsOneWidget);
      expect(dot().color, CampusPalette.of(tester.element(status)).attentionText);
      // Widget 测试仅推进 Timer。让下一次读取看见已到期的时间戳，不再发送 changes。
      store.measured = (300, DateTime.now().toUtc().subtract(EndpointCandidateSnapshot.ttl));
      await tester.pump(EndpointCandidateSnapshot.ttl);
      expect(find.text('300ms'), findsOneWidget);
      expect(dot().color, isNull);
      expect(dot().border, isNotNull);
      expect(store.probes, isEmpty);
      expect(store.writes, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await store.service.close();
    }
  });

  networkTest('切线路和封面分开保存，未启用的中继要确认，恢复自动同时清除手选', (tester, store) async {
    await _select(tester, '番源与网络');
    await _select(tester, entry);
    await _select(tester, '内置镜像');
    expect(store.saved.bangumiPinnedApiCandidate, BangumiCandidate.builtin);
    await _select(tester, '大陆中继');
    expect(find.text('开启封面大陆中继？'), findsOneWidget);
    await _select(tester, '取消');
    expect(store.saved.bangumiPinnedCoverCandidate, isEmpty);
    expect(store.saved.coverRelayConsentGiven, isFalse);
    await _select(tester, '大陆中继');
    await _select(tester, '开启');
    expect(store.saved.coverRelayConsentGiven && store.saved.coverRelayEnabled, isTrue);
    expect(store.saved.bangumiPinnedCoverCandidate, BangumiCandidate.wsrv);
    expect(store.saved.bangumiPinnedApiCandidate, BangumiCandidate.builtin);
    for (final (group, candidate, api, cover) in [
      ('公共目录', '内置镜像', '', BangumiCandidate.wsrv),
      ('封面', '大陆中继', BangumiCandidate.builtin, ''),
    ]) {
      final reset = inside(find.byTooltip('恢复自动 · $group'));
      await tester.ensureVisible(reset);
      await tester.pumpAndSettle();
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(store.saved.bangumiPinnedApiCandidate, api);
      expect(store.saved.bangumiPinnedCoverCandidate, cover);
      expect(store.saved.coverRelayEnabled, isTrue);
      await _select(tester, candidate);
    }
    await tester.tap(inside(find.text('恢复自动')).hitTestable());
    await tester.pumpAndSettle();
    expect(store.saved.bangumiPinnedApiCandidate, isEmpty);
    expect(store.saved.bangumiPinnedCoverCandidate, isEmpty);
    expect(store.saved.coverRelayEnabled, isTrue);
    expect(store.probes, isEmpty);
  });

  networkTest('当前目录限流时仍可测其它候选，冷却站不进入进度分母', (tester, store) async {
    store.cooldown = DateTime.now().add(const Duration(minutes: 1));
    store.observe(150);
    await _select(tester, '番源与网络');
    await _select(tester, entry);
    await tester.tap(inside(find.text('重新测速')));
    await tester.pump();
    expect(inside(find.text('停止 0/3')), findsOneWidget);
    await tester.tap(inside(find.text('停止 0/3')));
    await tester.pumpAndSettle();
    expect(store.cancelled, 1);
  });

  networkTest('排队写入时另一入口改址，不把旧自选手选交给新站', (tester, store) async {
    await store.service.updateSettings((s) => s.copyWith(bangumiMirror: 'https://catalog.example.org/bgm/api'));
    await _select(tester, '番源与网络');
    await _select(tester, entry);
    final row = inside(find.text('自选镜像'));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    store.saved = store.saved.copyWith(bangumiMirror: 'https://new.example.org');
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(store.saved.bangumiPinnedApiCandidate, isEmpty);
    expect(store.saved.bangumiMirror, 'https://new.example.org');
    expect(find.text('设置未保存，请重试'), findsOneWidget);
  });

  networkTest('联网受限时明确反馈，退出测速进度，偏好不变', (tester, store) async {
    store.denied = true;
    await _select(tester, '番源与网络');
    await _select(tester, entry);
    await tester.tap(inside(find.text('重新测速')));
    await tester.pumpAndSettle();
    expect(find.text('联网受限'), findsOneWidget);
    expect(inside(find.text('重新测速')), findsOneWidget);
    expect(store.probes, [null]);
    expect(store.writes, 0);
  });

  networkTest('手选写入未完成时阻止关闭，失败后保留原线路并可重试', (tester, store) async {
    await _select(tester, '番源与网络');
    await _select(tester, entry);
    final row = inside(find.text('官方 API'));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    final pending = store.pending = Completer<void>();
    store.reject = true;
    await tester.tap(row);
    await tester.pump();
    expect(tester.widget<EndpointRouteSheet>(sheet).savingCandidate, ('catalog', BangumiCandidate.api));
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.widget<EndpointRouteSheet>(sheet).groups.first.currentCandidateId, BangumiCandidate.next);
    pending.complete();
    await tester.pumpAndSettle();
    expect(store.saved.bangumiPinnedApiCandidate, isEmpty);
    expect(find.text('设置未保存，请重试'), findsOneWidget);
    store.reject = false;
    await _select(tester, '官方 API');
    expect(store.saved.bangumiPinnedApiCandidate, BangumiCandidate.api);
    expect(store.writes, 2);
  });

  networkTest('中继开关只反映已提交的授权，关闭后再次开启无需确认', (tester, store) async {
    bool enabled() => tester.widget<CampusSwitchTile>(find.byType(CampusSwitchTile)).value;
    await _select(tester, '番源与网络');
    expect(enabled(), isFalse);
    await _select(tester, '封面大陆中继');
    expect(store.writes, 0);
    expect(find.text('你的 IP 地址和公开图片路径'), findsOneWidget);
    await _select(tester, '取消');
    expect(enabled(), isFalse);
    expect(store.writes, 0);
    await _select(tester, '封面大陆中继');
    store.reject = true;
    await _select(tester, '开启');
    expect(store.saved.coverRelayConsentGiven, isFalse);
    expect(enabled(), isFalse);
    store.reject = false;
    await _select(tester, '封面大陆中继');
    final pending = store.pending = Completer<void>();
    await tester.tap(find.text('开启'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(store.writes, 2);
    expect(enabled(), isFalse);
    expect(store.saved.coverRelayConsentGiven, isFalse);
    pending.complete();
    await tester.pumpAndSettle();
    expect(enabled(), isTrue);
    await _select(tester, '封面大陆中继');
    expect(enabled(), isFalse);
    expect(store.saved.coverRelayConsentGiven, isTrue);
    await _select(tester, '封面大陆中继');
    expect(enabled(), isTrue);
    expect(store.writes, 4);
  });

  networkTest('整组测速与单行复测可取消，灰度撤回同时收起线路和同意弹层', (tester, store) async {
    await _select(tester, '番源与网络');
    await _select(tester, entry);
    int changes = 0;
    store.service.addListener(() => changes++);
    await tester.tap(inside(find.text('重新测速')));
    await tester.pump();
    expect(store.probes, [null]);
    expect(inside(find.text('停止 0/4')), findsOneWidget);
    store.observe(142);
    await tester.pump();
    await tester.pump();
    expect(inside(find.text('停止 1/4')), findsOneWidget);
    expect(store.writes, 0);
    await tester.tap(inside(find.textContaining('停止 ')));
    await tester.pumpAndSettle();
    expect(store.cancelled, 1);
    final single = inside(find.byTooltip('重新测速 官方 API'));
    await tester.ensureVisible(single);
    await tester.pumpAndSettle();
    await tester.tap(single);
    await tester.pump();
    expect(store.probes, [null, BangumiCandidate.api]);
    expect(changes, 0);
    store.service.dismissPages();
    await tester.pumpAndSettle();
    expect(store.cancelled, 2);
    expect(sheet, findsNothing);
    expect(find.text('动漫设置'), findsOneWidget);
    await _select(tester, '番源与网络');
    await _select(tester, entry);
    await _select(tester, '大陆中继');
    expect(find.text('开启封面大陆中继？'), findsOneWidget);
    store.service.dismissPages();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(find.text('开启封面大陆中继？'), findsNothing);
    expect(store.writes, 0);
  });
}

void settingsTests() {
  shieldTests();

  _settingsTest('推荐版式的纯封面和旧名紧凑都可检索，保存不改追番布局', (tester, store) async {
    for (final alias in ['纯封面', '紧凑']) {
      await tester.enterText(find.byType(TextField), alias);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('setting-hit-density')), findsOneWidget, reason: alias);
    }
    await _select(tester, '推荐海报密度');
    final layout = store.saved.followLayout;
    await _select(tester, '推荐海报密度', '纯封面');
    expect(store.saved.readDefault(AnimeDefault.discoverDensity), AnimePosterDensity.cover.index);
    expect(store.saved.followLayout, layout);
  });

  testWidgets('T18 端口缺失时目录和搜索均不展示无法生效的开关', (tester) async {
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    try {
      await animePump(tester, AnimeSettingsPage(service: service));
      expect(find.byType(CampusSearchField), findsOneWidget);
      expect(find.text('账号与同步'), findsNothing);
      expect(find.text('追番提醒'), findsNothing);
      expect(find.text('番源与网络'), findsNothing);
      for (final missing in ['自动连播', '字幕字号', '公共目录镜像', '硬件解码', '后台播放', '画中画', '同时下载']) {
        await tester.enterText(find.byType(TextField), missing);
        await tester.pumpAndSettle();
        expect(find.text('没有匹配的设置'), findsOneWidget, reason: missing);
      }
      await tester.tap(find.byTooltip('清空搜索'));
      await tester.pumpAndSettle();
      await _select(tester, '播放');
      expect(find.text('跳过片头片尾'), findsOneWidget);
      expect(find.text('默认倍速'), findsNothing);
      expect(find.text('未接入'), findsNothing);
      expect(find.byType(CampusSwitchTile), findsNothing);
      await _back(tester);
      expect(find.text('画面与解码'), findsNothing);
      expect(find.byTooltip('数据管理'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  _settingsTest('按别名命中深处设置，滚到该行并高亮 1.2 秒，返回保留搜索词', (tester, store) async {
    await tester.enterText(find.byType(TextField), '去重');
    await tester.pumpAndSettle();
    expect(find.text('合并重复弹幕'), findsOneWidget);
    await tester.tap(find.text('合并重复弹幕'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final target = find.byKey(const ValueKey('setting-deduplication'));
    final highlighted = find.descendant(of: target, matching: find.byType(Ink)).first;
    expect(tester.widget<Ink>(highlighted).decoration, isNotNull);
    expect(find.text('合并重复弹幕').hitTestable(), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 599));
    expect(tester.widget<Ink>(highlighted).decoration, isNotNull);
    await tester.pump(const Duration(milliseconds: 1));
    expect(tester.widget<Ink>(highlighted).decoration, isNull);
    await _select(tester, '合并重复弹幕');
    expect(store.currentDefault(AnimeDefault.deduplication), isTrue);
    await _back(tester);
    expect(tester.widget<CampusSearchField>(find.byType(CampusSearchField)).controller.text, '去重');
    await tester.enterText(find.byType(TextField), '浏览与追番');
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('追番布局'), findsOneWidget);
  });

  testWidgets('840dp 左目录右详情，八区直达，完播同步按刚读取的授权写入', (tester) async {
    final store = _Store();
    final tracker = _AutoTracker();
    final service = AnimeService(
      workspace: store,
      bindUi: (_) => AnimeUiPorts(
        defaults: store,
        tracking: tracker,
        maintenance: AnimeMaintenancePort(load: () async => const AnimeMaintenancePreferences(), save: (_) async {}),
      ),
    );
    try {
      await animePump(
        tester,
        AnimeSettingsPage(service: service, initialSection: AnimeSettingsSection.sync),
        width: 840,
      );
      expect(find.byType(VerticalDivider), findsOneWidget);
      final menu = find.descendant(of: find.byType(ListView), matching: find.byType(CampusSettingRow));
      expect(menu, findsNWidgets(8));
      expect(tester.getCenter(menu.first).dx, lessThan(tester.getCenter(find.text('看完自动同步')).dx));
      await _select(tester, '看完自动同步');
      expect(tracker.autoPushEnabled, isTrue);
      expect(tracker.owner, 'test-account');
      await _select(tester, '浏览与追番');
      expect(find.byType(CampusSearchField), findsOneWidget);
      await _select(tester, '纯封面');
      expect(store.saved.followLayout, AnimeFollowLayout.cover);
      await _select(tester, '推荐海报密度', '宽松');
      expect(service.discoverDensity, AnimePosterDensity.comfortable);
      expect(store.saved.readDefault(AnimeDefault.discoverDensity), AnimePosterDensity.comfortable.index);
      expect(find.text('仅本次会话'), findsNothing);
      await tester.enterText(find.byType(TextField), '每集并发');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('setting-hit-segmentConcurrency')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('setting-segmentConcurrency')), findsOneWidget);
      expect(find.text('离线配额'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  testWidgets('直达配额不读追番提醒，清除前的慢读取不覆盖重绑后的摘要', (tester) async {
    final store = _Store();
    final delayed = Completer<AnimeMaintenancePreferences>();
    var reads = 0;
    // 清库后仍可复用同一组端口，只有工作区代次会变化。
    final ports = AnimeUiPorts(
      defaults: store,
      maintenance: AnimeMaintenancePort(
        load: () async => ++reads == 1 ? delayed.future : const AnimeMaintenancePreferences(),
        save: (_) async {},
      ),
    );
    final service = AnimeService(workspace: store, bindUi: (_) => ports);
    try {
      await animePump(tester, AnimeSettingsPage(service: service, initialSection: AnimeSettingsSection.downloads));
      expect(find.text('离线配额'), findsOneWidget);
      expect(reads, 0);
      await animePump(tester, AnimeSettingsPage(service: service));
      expect(reads, 1);
      expect(await service.clearAll(), isTrue);
      await tester.pumpAndSettle();
      expect(reads, 2);
      delayed.complete(const AnimeMaintenancePreferences(enabled: true, intervalHours: 24));
      await tester.pumpAndSettle();
      expect(find.text('已关闭'), findsOneWidget);
      expect(find.text('每 24 小时'), findsNothing);
      await _select(tester, '追番提醒');
      expect(find.text('每 12 小时'), findsOneWidget);
    } finally {
      if (!delayed.isCompleted) delayed.complete(const AnimeMaintenancePreferences());
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  testWidgets('清库中首次搜索弹幕能力不访问旧引擎，重绑后显示最新来源', (tester) async {
    final store = _ClearingStore();
    try {
      await animePump(tester, AnimeSettingsPage(service: store.service));
      final clearing = store.service.clearAll();
      await tester.pump();
      expect(store.inProgress, isTrue);
      await tester.enterText(find.byType(TextField), '弹弹');
      await tester.pump();
      expect(store.reads, 0);
      expect(find.text('弹弹play'), findsNothing);
      store.clearing.complete();
      expect(await clearing, isTrue);
      await tester.pumpAndSettle();
      expect(store.reads, 1);
      expect(find.text('弹弹play'), findsOneWidget);
    } finally {
      if (!store.clearing.isCompleted) store.clearing.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await store.service.close();
    }
  });

  _settingsTest('弹幕滑杆覆盖播放器所有档位，非精确值就近显示且不改写', (tester, store) async {
    await store.service.updateSettings(
      (s) => s.copyWith(danmakuOpacity: .85, danmakuFontSize: 21, danmakuSpeed: 2.25, danmakuArea: .625),
    );
    await _select(tester, '弹幕');
    double position(String label) =>
        tester.widget<CampusSlider>(find.byWidgetPredicate((w) => w is CampusSlider && w.label == label)).value;
    expect(position('不透明度'), 15 / 18);
    expect(position('弹幕字号'), 7 / 34);
    expect(position('滚动速度'), 7 / 14);
    expect(position('显示区域'), 4 / 7);
    await store.service.updateSettings(
      (s) => s.copyWith(danmakuOpacity: .851, danmakuFontSize: 21.01, danmakuSpeed: 3.75, danmakuArea: .626),
    );
    await tester.pumpAndSettle();
    expect(position('不透明度'), 15 / 18);
    expect(position('弹幕字号'), 7 / 34);
    expect(position('滚动速度'), 13 / 14);
    expect(position('显示区域'), 4 / 7);
    expect(store.writes, 2);
    expect(store.saved.danmakuOpacity, .851);
  });

  _settingsTest('滑杆拖动只预览，松手保存一次，失败回到已提交档位', (tester, store) async {
    await _select(tester, '弹幕');
    final slider = find.byType(CampusSlider).first;
    final gesture = await tester.startGesture(tester.getCenter(slider));
    await gesture.moveBy(const Offset(-100, 0));
    await tester.pump();
    expect(store.writes, 0);
    expect(find.text('80%'), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(store.writes, 1);
    final saved = store.saved.danmakuOpacity;
    expect(saved, lessThan(.8));
    store.reject = true;
    await tester.tapAt(tester.getCenter(slider) + const Offset(100, 0));
    await tester.pumpAndSettle();
    expect(store.writes, 2);
    expect(store.saved.danmakuOpacity, saved);
    expect(find.text('${(saved * 100).round()}%'), findsOneWidget);
    expect(find.text('设置未保存，请重试'), findsOneWidget);
  });

  _settingsTest('清空观看与搜索记录各自确认，取消和清除均不影响另一项', (tester, store) async {
    await _select(tester, '隐私与数据');
    await _select(tester, '清空观看历史', '取消');
    expect((store.historyClears, store.searchClears), (0, 0));
    await _select(tester, '清空搜索记录', '清空');
    expect((store.historyClears, store.searchClears), (0, 1));
    await _select(tester, '清空观看历史', '清空');
    expect((store.historyClears, store.searchClears), (1, 1));
    expect(store.clears, 0);
  });

  _settingsTest('公共目录按设备选择访问方式，无效镜像不写入，保存失败保留草稿和行内错误', (tester, store) async {
    await _select(tester, '番源与网络');
    await _select(tester, '访问方式', 'API优先');
    expect(store.saved.bangumiHostMode, AnimeBangumiHostMode.apiFirst);
    await _select(tester, '公共目录镜像');
    await tester.enterText(find.byType(TextFormField), 'http://example.org');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('请检查公网 HTTPS 地址和镜像路径'), findsOneWidget);
    expect(store.saved.bangumiMirror, isEmpty);
    await tester.enterText(find.byType(TextFormField), 'https://catalog.example.org/bgm/api');
    store.reject = true;
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.saved.bangumiMirror, isEmpty);
    expect(tester.widget<EditableText>(find.byType(EditableText)).controller.text, 'https://catalog.example.org/bgm/api');
    expect(find.descendant(of: find.byType(TextFormField), matching: find.text('设置未保存，请重试')), findsOneWidget);
    store.reject = false;
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.saved.bangumiMirror, 'https://catalog.example.org/bgm/api');
    await _select(tester, '公共目录镜像');
    expect(find.textContaining('留空自动使用内置回退'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.saved.bangumiMirror, isEmpty);
  });

  _settingsTest('分级条目与 HLS 广告过滤默认关闭，开关独立保存', (tester, store) async {
    expect((store.saved.showNsfw, store.saved.filterHlsAds), (false, false));
    await _select(tester, '浏览与追番');
    await _select(tester, '显示成人条目');
    expect((store.saved.showNsfw, store.saved.filterHlsAds), (true, false));
    await _back(tester);
    await _select(tester, '播放');
    await _select(tester, '过滤 HLS 插播广告');
    expect((store.saved.showNsfw, store.saved.filterHlsAds), (true, true));
    await _back(tester);
    await _select(tester, '浏览与追番');
    await _select(tester, '显示成人条目');
    expect((store.saved.showNsfw, store.saved.filterHlsAds), (false, true));
  });

  test('旧版与损坏设置沿用默认分级和内置仓库，自选仓库不随其它偏好改写', () {
    for (final json in [
      <String, Object?>{},
      {'showNsfw': 'true', 'filterHlsAds': 1, 'kazumiRepository': 'x' * 2049},
    ]) {
      final settings = AnimeSettings.fromJson(json);
      expect((settings.showNsfw, settings.filterHlsAds, settings.kazumiRepository), (false, false, ''));
    }
    const repository = 'https://catalog.example.org/rules/';
    final next = const AnimeSettings(kazumiRepository: repository).copyWith(showNsfw: true);
    final restored = AnimeSettings.fromJson(next.toJson());
    expect((restored.showNsfw, restored.kazumiRepository), (true, repository));
  });

  _settingsTest('动漫设置在 360dp 大字号下同步启动偏好及三个跳过策略', (tester, store) async {
    await _select(tester, '浏览与追番');
    await _select(tester, '记住上次');
    expect(
      (store.saved.startupMode, store.startup, store.last),
      (CinemaStartupMode.rememberLast, CinemaStartupMode.rememberLast, CinemaMode.anime),
    );
    await _back(tester);
    await _select(tester, '播放');
    for (final (label, mode) in [
      ('询问', AnimeSkipMode.ask),
      ('自动', AnimeSkipMode.automatic),
      ('关闭', AnimeSkipMode.off),
    ]) {
      await _select(tester, label);
      expect(store.saved.skipMode, mode);
      expect(store.saved.startupMode, CinemaStartupMode.rememberLast);
    }
  });

  _settingsTest('默认倍速与自动连播独立于普通影院，下载并发分开调节', (tester, store) async {
    await _select(tester, '播放');
    // 短分区也从顶栏下方开始，不能在整页垂直居中。
    final top = tester.getBottomLeft(find.byType(AppBar)).dy;
    expect(tester.getTopLeft(find.text('默认倍速')).dy - top, inInclusiveRange(0, 80));
    await _select(tester, '默认倍速', '1.5×');
    await _select(tester, '自动连播');
    await _back(tester);
    await _select(tester, '下载与存储');
    await _select(tester, '同时下载', '4 集');
    await _select(tester, '分片并发', '6 路');
    expect(store.currentDefault(AnimeDefault.playbackSpeed), 1.5);
    expect(store.currentDefault(AnimeDefault.autoNext), isFalse);
    expect(store.currentDefault(AnimeDefault.episodeConcurrency), 4);
    expect(store.currentDefault(AnimeDefault.segmentConcurrency), 6);
  });

  _settingsTest('按手势组名搜索直接定位三项操作', (tester, store) async {
    await tester.enterText(find.byType(TextField), '手势');
    await tester.pumpAndSettle();
    expect(find.text('长按倍速'), findsOneWidget);
    expect(find.text('双击播放或暂停'), findsOneWidget);
    expect(find.text('左侧调音量，右侧调亮度'), findsOneWidget);
    expect(find.text('默认画面比例'), findsNothing);
  });

  _settingsTest('播放三组共用本机偏好，切内核立即改变 Anime4K 可用性', (tester, store) async {
    await _select(tester, '播放');
    expect(find.text('画面'), findsOneWidget);
    expect(find.text('手势'), findsOneWidget);
    expect(find.text('需 mpv 内核'), findsOneWidget);
    await _select(tester, 'Anime4K 默认档位');
    expect(find.text('质量'), findsNothing);
    await _select(tester, '默认播放内核', 'mpv');
    expect(find.text('需 mpv 内核'), findsNothing);
    await _select(tester, 'Anime4K 默认档位', '质量');
    await _select(tester, '默认画面比例', '裁切填充');
    await _select(tester, '长按倍速', '3×');
    await _select(tester, '双击播放或暂停');
    await _select(tester, '左侧调音量，右侧调亮度');
    expect(store.currentDefault(AnimeDefault.playbackEngine), CinemaEngineKind.mpv.index);
    expect(store.currentDefault(AnimeDefault.videoFit), CinemaFit.crop.index);
    expect(store.currentDefault(AnimeDefault.shaderPreset), AnimeShaderPreset.quality.index);
    expect(store.currentDefault(AnimeDefault.holdSpeed), 3);
    expect(store.currentDefault(AnimeDefault.doubleTapPlayback), isFalse);
    expect(store.currentDefault(AnimeDefault.volumeOnLeft), isTrue);
    await _select(tester, '默认播放内核', '系统播放器');
    expect(find.text('需 mpv 内核'), findsOneWidget);
    expect(store.currentDefault(AnimeDefault.shaderPreset), AnimeShaderPreset.quality.index);
  });

  testWidgets('鸿蒙旧画面直达播放设置，只显示系统超分，开关可保存', (tester) async {
    debugCampusOsOverride = CampusOs.ohos;
    addTearDown(() => debugCampusOsOverride = null);
    final store = _Store();
    try {
      await animePump(tester, AnimeSettingsPage(service: store.service, initialSection: AnimeSettingsSection.picture));
      expect(find.text('默认播放内核'), findsNothing);
      expect(find.text('Anime4K 默认档位'), findsNothing);
      expect(find.text('支持时自动开启'), findsOneWidget);
      expect(find.text('手势'), findsOneWidget);
      await _select(tester, '系统硬件超分');
      expect(store.currentDefault(AnimeDefault.systemSuperResolution), isTrue);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await store.service.close();
    }
  });

  _settingsTest('访问方式按整行居中，文字和图标沿用分组网格', (tester, store) async {
    await _select(tester, '番源与网络');
    final row = find.byKey(const ValueKey('setting-host'));
    final arrow = find.descendant(
      of: row,
      matching: find.byWidgetPredicate((widget) => widget is CampusIcon && widget.icon == CampusIcons.expand),
    );
    final rect = tester.getRect(row);
    expect(tester.getCenter(arrow).dy, closeTo(rect.center.dy, .01));
    expect(tester.getCenter(find.text('自动')).dy, closeTo(rect.center.dy, .01));
    expect(tester.getTopLeft(find.text('访问方式')).dx - rect.left, 52);
    expect(rect.right - tester.getTopRight(arrow).dx, 16);
  });

  _settingsTest('弹幕高级设置覆盖位置、避让、播放与密度、分来源过滤', (tester, store) async {
    await _select(tester, '弹幕');
    expect(store.service.danDanConfigured, isFalse);
    await _select(tester, '底部弹幕');
    await _select(tester, '底部避让', '20%');
    await _select(tester, '合并重复弹幕');
    await _select(tester, '同屏上限', '75 条');
    await _select(tester, '本地导入');
    expect(find.text('外观'), findsOneWidget);
    expect(find.text('弹幕来源'), findsOneWidget);
    expect(find.text('哔哩哔哩'), findsNothing);
    expect(find.text('巴哈姆特'), findsNothing);
    expect(find.text('简繁转换'), findsNothing);
    expect(find.text('弹弹play'), findsNothing);
    expect(store.currentDefault(AnimeDefault.bottom), isTrue);
    expect(store.currentDefault(AnimeDefault.avoidBottomFraction), .2);
    expect(store.currentDefault(AnimeDefault.deduplication), isTrue);
    expect(store.currentDefault(AnimeDefault.maxOnScreen), 75);
    expect(store.currentDefault(AnimeDefault.local), isFalse);
  }, dark: true);

  _settingsTest('已配置的构建可在高级设置开关弹弹play', (tester, store) async {
    store.danDanConfigured = true;
    await _select(tester, '弹幕');
    expect(store.service.danDanConfigured, isTrue);
    expect(find.text('哔哩哔哩'), findsOneWidget);
    expect(find.text('巴哈姆特'), findsOneWidget);
    await _select(tester, '弹弹play');
    expect(store.currentDefault(AnimeDefault.danDan), isFalse);
  });

  _settingsTest('默认弹幕、透明度、速度、字号和区域逐项保存，屏蔽词入口可达', (tester, store) async {
    await _select(tester, '弹幕');
    await _select(tester, '默认开启弹幕');
    await _select(tester, '不透明度', '70%');
    await _select(tester, '滚动速度', '1.25×');
    await _select(tester, '弹幕字号', '22 px');
    await _select(tester, '显示区域', '75%');
    final settings = store.saved;
    expect(settings.danmakuEnabled, isTrue);
    expect(
      (settings.danmakuOpacity, settings.danmakuSpeed, settings.danmakuFontSize, settings.danmakuArea),
      (.7, 1.25, 22.0, .75),
    );
    await _select(tester, '屏蔽词管理');
    expect(find.byType(AnimeShieldPage), findsOneWidget);
  }, dark: true);

  _settingsTest('下载配额与设置共用写入，外观和隐私切换保留已选配额', (tester, store) async {
    await _select(tester, '下载与存储');
    await _select(tester, '离线配额', '16 GiB');
    expect(store.saved.offlineQuotaBytes, 16 << 30);
    expect(find.text('16 GiB'), findsOneWidget);
    await _back(tester);
    await _select(tester, '浏览与追番');
    await _select(tester, '列表');
    await _select(tester, '追番排序', '评分');
    await _back(tester);
    await _select(tester, '隐私与数据');
    await _select(tester, '无痕模式');
    expect(store.saved.incognito, isTrue);
    expect(store.saved.followLayout, AnimeFollowLayout.list);
    expect(store.sorted, AnimeFollowSort.rating);
    expect(store.saved.offlineQuotaBytes, 16 << 30);
  });

  _settingsTest('设置写入期间保留原值、原地指示，失败后可以重试', (tester, store) async {
    await _select(tester, '播放');
    final pending = store.pending = Completer<void>();
    store.reject = true;
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('setting-skip')), matching: find.text('自动')));
    await tester.pump();
    expect(find.byType(CampusProgressRing), findsOneWidget);
    expect(store.saved.skipMode, AnimeSkipMode.off);
    await tester.tap(find.text('询问'));
    await tester.pump();
    expect(store.writes, 1);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('设置未保存，请重试'), findsOneWidget);
    expect(find.byType(CampusProgressRing), findsNothing);
    expect(store.service.settings.skipMode, AnimeSkipMode.off);
    store.reject = false;
    await _select(tester, '自动');
    expect(store.saved.skipMode, AnimeSkipMode.automatic);
    expect(store.writes, 2);
  });

  _settingsTest('动漫封面按需单独统计，空缓存不触发全库清理', (tester, store) async {
    expect(find.byTooltip('数据管理'), findsNothing);
    await _select(tester, '下载与存储');
    await _select(tester, '存储与缓存');
    await _select(tester, '图片缓存');
    expect(find.text('暂无图片缓存'), findsOneWidget);
    expect(store.clears, 0);
  });

  testWidgets('清除封面提示实际容量，取消保留，确认只清缓存', (tester) async {
    final store = _Store();
    final service = _CoverService(workspace: store);
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(palette: CampusPalette.values.first),
          home: AnimeStoragePage(service: service),
        ),
      );
      await tester.pumpAndSettle();
      for (final label in ['取消', '清理']) {
        expect(find.text('1.5 MB'), findsOneWidget);
        await _select(tester, '图片缓存');
        expect(find.text('清理图片缓存？'), findsOneWidget);
        expect(service.clears, 0);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      expect(find.text('已清理图片缓存'), findsOneWidget);
      expect(service.clears, 1);
      expect(store.clears, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  _settingsTest('动漫设置一次确认清除范围，取消后保留原设置', (tester, store) async {
    await _select(tester, '浏览与追番');
    await _select(tester, '动漫');
    await _back(tester);
    await _select(tester, '隐私与数据');
    for (final action in ['取消', '确认清除']) {
      for (final label in ['清除全部动漫数据', action]) {
        expect(store.clears, 0);
        expect(store.saved.startupMode, CinemaStartupMode.anime);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
    }
    expect(store.clears, 1);
    expect(store.saved.startupMode, CinemaStartupMode.normal);
    expect(store.startup, CinemaStartupMode.normal);
    expect(store.last, CinemaMode.normal);
  });

  testWidgets('八区在窄屏和系统最大粗体字号下不截断设置文字', (tester) async {
    await loadCampusFonts(tester);
    final store = _Store()..danDanConfigured = true;
    final tracker = _AutoTracker();
    final service = AnimeService(
      workspace: store,
      bindUi: (_) => AnimeUiPorts(
        defaults: store,
        tracking: tracker,
        maintenance: AnimeMaintenancePort(load: () async => const AnimeMaintenancePreferences(), save: (_) async {}),
      ),
    );
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    try {
      for (final (width, scale, palette) in [
        (320.0, 1.3, CampusPalette.values.first),
        (360.0, 2.0, CampusPalette.darkValues.first),
      ]) {
        tester.view.physicalSize = Size(width, 800);
        for (final section in AnimeSettingsSection.values) {
          final scene = '$width / $scale / $section';
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey(scene),
              theme: campusTheme(palette: palette),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale), boldText: scale == 2, highContrast: scale == 2),
                child: child!,
              ),
              home: AnimeSettingsPage(service: service, initialSection: section),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: scene);
          final clipped = scanTexts(tester).where((row) => row.kind.contains('clip') || row.kind == 'truncate');
          expect(clipped, isEmpty, reason: scene);
        }
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });
}
