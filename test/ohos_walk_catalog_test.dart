import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/page/academic_catalog.dart';
import 'package:superxd/playground/playground_catalog.dart';
import 'package:superxd/playground/playground_store.dart';
import 'package:superxd/router.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_module.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

class _Gate implements FeatureGate {
  bool enabled = false;
  @override
  bool isOn(FeatureFlag flag) => enabled;
  @override
  Stream<void> get changes => const Stream.empty();
}

Iterable<String> _paths(List<RouteBase> routes) sync* {
  for (final route in routes) {
    if (route is GoRoute) yield route.path;
    yield* _paths(route.routes);
  }
}

class _EvaluationFixtureAccounts extends FixtureAccounts implements EvaluationPort {
  _EvaluationFixtureAccounts(super.inner, {required super.signedIn});
  @override
  bool get canEvaluate => true;
  @override
  bool get evaluationBusy => false;
  @override
  Future<GatewayResult<List<EvaluationRound>>> listEvaluationRounds({EduCancelToken? cancel}) async =>
      const GatewayResult(ok: true, source: 'edu', fetchedAt: 'stamp', data: []);
  @override
  Future<GatewayResult<List<EvaluationCourse>>> listEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel}) async =>
      const GatewayResult(ok: true, source: 'edu', fetchedAt: 'stamp', data: []);
  @override
  Future<GatewayResult<EvaluationForm>> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel}) async =>
      const GatewayResult(ok: false, source: 'local', fetchedAt: 'stamp', error: GatewayError(code: 'OPERATION_FAILED', message: 'fixture'));
  @override
  Future<GatewayResult<EvaluationWriteOutcome>> submitEvaluation(EvaluationForm form, EvaluationDraft draft, {bool tempSave = false, EduCancelToken? cancel}) async =>
      const GatewayResult(ok: false, source: 'local', fetchedAt: 'stamp', error: GatewayError(code: 'OPERATION_FAILED', message: 'fixture'));
}

void main() {
  for (final signedIn in [false, true]) {
    for (final canEvaluate in [false, true]) {
      testWidgets('会话恢复与教务登录状态 $signedIn（评教能力 $canEvaluate）下逐项核对路由门禁和灰度入口', (tester) async {
        const anchor = SizedBox();
        await tester.pumpWidget(anchor);
        final context = tester.element(find.byWidget(anchor));
        final inner = FixtureCampusGateway(readText: (_) async => throw StateError('unexpected read'));
        final session = AppSession(canEvaluate ? _EvaluationFixtureAccounts(inner, signedIn: signedIn) : FixtureAccounts(inner, signedIn: signedIn));
        final gate = _Gate();
        final toolbox = ToolboxRuntime(catalog: toolboxCatalog, features: gate);
        final playground = PlaygroundStore.memory();
        final router = buildRouter(session: session, services: AppServices(features: gate), toolbox: toolbox, playground: playground);
        addTearDown(session.dispose);
        addTearDown(toolbox.close);
        addTearDown(playground.dispose);
        addTearDown(router.dispose);

        final config = router.configuration;
        Future<String?> redirect(String path) async {
          final match = config.findMatch(Uri.parse(path));
          expect(match.isError, isFalse, reason: path);
          return config.topRedirect(context, config.buildTopLevelGoRouterState(match));
        }

        final paths = _paths(config.routes).expand((path) => path == '/legal/:kind'
            ? ['/legal/privacy', '/legal/service'] : [path]).toList();
        for (final path in paths) {
          expect(await redirect(path), path == '/boot' ? null : '/boot', reason: path);
        }
        await session.restore();
        expect(await redirect('/toolbox/lab'), '/toolbox');
        expect(await redirect('/toolbox/lab/panache'), '/toolbox');
        expect(await redirect('/toolbox/manga'), '/toolbox');
        expect(await redirect('/toolbox/cinema/anime'), '/toolbox/cinema');
        expect(await redirect('/toolbox/life/pangguai'), '/toolbox/life');
        gate.enabled = true;
        for (final path in paths) {
          final public = path.startsWith('/legal/') || path.startsWith('/toolbox') || path.startsWith('/playground');
          final expected = switch (path) {
            '/boot' => signedIn ? '/today' : '/login',
            '/login' => signedIn ? '/today' : null,
            '/evaluation' => signedIn ? (canEvaluate ? null : '/academic') : '/login',
            _ => signedIn || public ? null : '/login',
          };
          expect(await redirect(path), expected, reason: path);
        }
      });
    }
  }

  testWidgets('鸿蒙真机走查清单覆盖实际路由、工具子模块、快捷入口与自由模式游戏', (tester) async {
    final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (_) async => throw StateError('unexpected read')), signedIn: false));
    final toolbox = ToolboxRuntime(catalog: toolboxCatalog);
    final playground = PlaygroundStore.memory();
    final router = buildRouter(session: session, services: const AppServices(), toolbox: toolbox, playground: playground);
    addTearDown(session.dispose);
    addTearDown(toolbox.close);
    addTearDown(playground.dispose);
    addTearDown(router.dispose);

    final routes = _paths(router.configuration.routes).toList();
    final tools = toolboxRoutable(toolbox.modules).toList();
    final entries = {
      'tabs': {'/today': '今天', '/service': '服务', '/message': '消息', '/mine': '我的'},
      'academic': {for (final feature in academicFeatures) feature.path: feature.title},
      'tools': {for (final tool in tools) toolboxPath(tool): tool.name},
      'shortcuts': {
        for (final tool in tools)
          for (final shortcut in tool.shortcuts) '${toolboxPath(tool)}/${shortcut.id}': shortcut.label,
      },
      'games': {
        for (final group in playgroundGroups)
          for (final game in playgroundCatalog.where((g) => g.group == group)) '/playground/${game.id}': game.name,
      },
      'pages': {
        '/boot': '启动', '/login': '登录', '/switch-account': '切换账号', '/legal/:kind': '法务',
        '/toolbox': '百宝箱', '/playground': '游乐场', '/academic': '学业', '/academic/records': '同步记录',
      },
    };
    expect(routes.toSet(), hasLength(routes.length));
    expect(entries.values.expand((group) => group.keys), unorderedEquals(routes));
    expect(entries['games'], hasLength(playgroundCatalog.length));
    final config = jsonDecode(File('ohos/entry/src/main/resources/base/profile/shortcuts_config.json').readAsStringSync()) as Map;
    final shortcuts = (config['shortcuts'] as List).cast<Map<String, dynamic>>();
    // 鸿蒙长按菜单在打包时固定，不能随运行时灰度变化，仅纳入不带开关的快捷入口。
    expect(shortcuts.map((s) => s['shortcutId']), unorderedEquals([
      for (final tool in tools)
        for (final shortcut in tool.shortcuts)
          if (shortcut.flag == null) '${tool.id}.${shortcut.id}',
    ]));
    final app = jsonDecode(File('ohos/AppScope/app.json5').readAsStringSync()) as Map;
    for (final shortcut in shortcuts) {
      final want = (shortcut['wants'] as List).single as Map;
      expect(want['bundleName'], app['app']['bundleName']);
      expect(want['abilityName'], 'EntryAbility');
      expect(want['parameters']['shortcutId'], shortcut['shortcutId']);
    }
    entries['sections'] = {for (final tool in toolboxTree(toolbox.modules)) if (!tools.contains(tool)) tool.id: tool.name};
    if (const bool.fromEnvironment('SUPERXD_WALK_CATALOG')) {
      stdout.writeln('SUPERXD_CATALOG=${jsonEncode(entries)}');
    }
  });
}
