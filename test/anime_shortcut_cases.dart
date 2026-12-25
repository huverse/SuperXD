import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/application/quick_nav.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/quick_nav.dart';
import 'package:superxd/local/quick_nav_memory.dart';
import 'package:superxd/playground/playground_store.dart';
import 'package:superxd/router.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/cinema_page.dart';
import 'package:superxd/toolbox/cinema/cinema_shell.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

const _path = '/toolbox/cinema/anime';

// 停在普通影院准备阶段，验证实际回落页面而不启动插件与网络。
class _LoadingRuntime extends ToolboxRuntime {
  _LoadingRuntime(FeatureGate gate) : super(catalog: toolboxCatalog, features: gate);

  @override
  Future<void> initialize() => Completer<void>().future;
}

class AnimeTestGate implements FeatureGate {
  AnimeTestGate({this._enabled = false});

  final _updates = StreamController<void>.broadcast(sync: true);
  bool _enabled;
  bool _parseEnabled = cinemaParseFlag.fallback;

  @override
  Stream<void> get changes => _updates.stream;

  @override
  bool isOn(FeatureFlag flag) => switch (flag) {
    animeFlag => _enabled,
    cinemaParseFlag => _parseEnabled,
    _ => flag.fallback,
  };

  void enable(bool value) {
    _enabled = value;
    _updates.add(null);
  }

  void enableParse(bool value) {
    _parseEnabled = value;
    _updates.add(null);
  }

  Future<void> close() => _updates.close();
}

AppSession _session({required bool signedIn}) {
  final data = pageFixtures();
  final accounts = FixtureAccounts(FixtureCampusGateway(readText: (name) async => data[name]!), signedIn: signedIn);
  addTearDown(accounts.dispose);
  final session = AppSession(accounts);
  addTearDown(session.dispose);
  return session;
}

void animeShortcutTests() {
  for (final signedIn in [false, true]) {
    testWidgets('快捷路由先等会话恢复，灰度关闭回普通影院，打开直达动漫（教务登录 $signedIn）', (tester) async {
      const anchor = SizedBox();
      await tester.pumpWidget(anchor);
      final context = tester.element(find.byWidget(anchor));
      final gate = AnimeTestGate();
      addTearDown(gate.close);
      final session = _session(signedIn: signedIn);
      final toolbox = _LoadingRuntime(gate);
      addTearDown(toolbox.close);
      final playground = PlaygroundStore.memory();
      addTearDown(playground.dispose);
      final router = buildRouter(session: session, services: AppServices(features: gate), toolbox: toolbox, playground: playground);
      addTearDown(router.dispose);

      final cinema = toolbox.module('cinema')!;
      final entry = cinema.shortcuts.singleWhere((item) => item.id == 'anime');
      expect((entry.label, entry.flag), ('动漫模式', animeFlag));
      expect(entry.visible(null), isFalse, reason: '未接入灰度服务时动漫快捷入口默认隐藏');
      expect((entry.builder(context) as CinemaShell).initialMode, CinemaMode.anime);

      final config = router.configuration;
      Future<String?> redirect(String path) async {
        final match = config.findMatch(Uri.parse(path));
        expect(match.isError, isFalse, reason: path);
        return config.topRedirect(context, config.buildTopLevelGoRouterState(match));
      }

      expect(await redirect(_path), '/boot');
      await session.restore();
      expect(await redirect(_path), '/toolbox/cinema');
      expect(await redirect('/toolbox/cinema'), isNull);

      gate.enable(true);
      expect(await redirect(_path), isNull);
      gate.enable(false);
      expect(await redirect(_path), '/toolbox/cinema');

      router.go(_path);
      await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: router));
      await tester.pump();
      expect(router.state.matchedLocation, '/toolbox/cinema');
      expect(find.byType(CinemaPage), findsOneWidget);
      expect(find.byTooltip('切换模式'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('已收藏或最近访问过动漫时，侧栏和搜索跟随开关即时更新', (tester) async {
    final gate = AnimeTestGate();
    addTearDown(gate.close);
    final session = _session(signedIn: true);
    await session.restore();
    const prefs = QuickNavPrefs(pinned: ['/toolbox/cinema'], recent: [_path]);
    final nav = QuickNav(memory: FileQuickNavMemory.memory(prefs));
    addTearDown(nav.dispose);
    await tester.pumpWidget(SuperXdApp(
      session: session,
      backgroundPhase: .18,
      services: AppServices(features: gate, quickNav: nav),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('侧栏'));
    await tester.pumpAndSettle();
    expect(find.text('电影院'), findsOneWidget);
    expect(find.text('动漫模式'), findsNothing);

    gate.enable(true);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('recent-$_path')), findsOneWidget);
    await nav.pin(['/toolbox/cinema', _path]);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pinned-$_path')), findsOneWidget);
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(find.text('动漫模式'), findsOneWidget);
    gate.enable(false);
    await tester.pumpAndSettle();
    expect(find.text('动漫模式'), findsNothing);
    await tester.tap(find.text('电影院'));
    await tester.pumpAndSettle();
    expect(nav.prefs.pinned, [_path], reason: '开关关闭时编辑常用，隐藏项仍保留');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    gate.enable(true);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pinned-$_path')), findsOneWidget);
    gate.enable(false);
    await tester.pumpAndSettle();
    expect(find.text('动漫模式'), findsNothing);

    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    expect(find.text('最近使用'), findsNothing);
    await tester.enterText(find.byType(TextField), '动漫');
    await tester.pump();
    expect(find.text('没有找到'), findsOneWidget);
    gate.enable(true);
    await tester.pumpAndSettle();
    expect(find.text('动漫模式'), findsOneWidget);
    gate.enable(false);
    await tester.pumpAndSettle();
    expect(find.text('动漫模式'), findsNothing);
    expect(find.text('没有找到'), findsOneWidget);
    expect(nav.prefs.recent, [_path]);
    await tester.pumpWidget(const SizedBox());
  });
}
