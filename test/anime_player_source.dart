import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_switch_source_sheet.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';

class _RouteWorkspace extends Fake implements AnimeWorkspacePort {
  final calls = <String>[];
  final rows = <AnimeRouteStat>[];

  @override
  Future<List<AnimeRouteStat>> listRouteStats(String sourceId) async {
    calls.add(sourceId);
    return rows.where((row) => row.sourceId == sourceId).toList();
  }
}

class _ProbePort extends Fake implements AnimeSourcePort {
  final calls = <String>[];
  final cancelled = <String>[];
  final switched = <String>[];
  final response = Completer<List<AnimeRouteMeasurement>>();

  @override
  Future<List<AnimeRouteMeasurement>> probeSource(String id, {required Future<void> cancel}) {
    calls.add(id);
    unawaited(cancel.then((_) => cancelled.add(id)));
    return response.future;
  }
}

class _ChallengePort extends Fake implements AnimeSourcePort, AnimeSourceChallengePort {
  final calls = <String>[];
  @override
  Future<bool> verifySource(String id, {required Future<void> cancel, void Function()? onBackground}) async {
    calls.add(id);
    return true;
  }
}

class _Installed extends Fake implements AnimeExtensionsPort {
  @override
  Future<List<AnimeExtensionItem>> installedSources() async => const [
    AnimeExtensionItem(id: '慢源', name: '慢源', enabled: true, pinned: true),
    AnimeExtensionItem(id: '已停用', name: '已停用', enabled: false),
    AnimeExtensionItem(id: '快源', name: '快源', enabled: true),
  ];
}

AnimePlayerSource _source(
  String name, {
  String? id,
  String road = '线路一',
  String subject = 'subject',
  String season = 'season',
  String episode = 'episode',
  int minutes = 24,
  AnimePlayerHealth? health,
  int? rtt,
  String? probeRouteId,
  bool multiSite = false,
  bool Function()? isAuthorized,
  DateTime? probedAt,
  double? score,
}) => AnimePlayerSource(
  name: name,
  sourceId: id ?? name,
  roadKey: road,
  roadName: road,
  ruleName: '规则$name',
  episodes: [
    AnimeEpisode(
      subjectId: subject,
      seasonId: season,
      episodeId: episode,
      episodeNumber: 1,
      durationMs: Duration(minutes: minutes).inMilliseconds,
    ),
  ],
  health: health,
  probeRouteId: probeRouteId,
  multiSite: multiSite,
  isAuthorized: isAuthorized,
  probedAt: probedAt,
  rttMs: rtt,
  score: score,
  resolve: (_, _) async => throw StateError('打开面板不应解析媒体'),
);

typedef _Choice = ({AnimePlayerSource source, bool automatic});

Future<_ProbePort> _startProbe(WidgetTester tester, List<AnimePlayerSource> sources) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final port = _ProbePort();
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      home: Scaffold(
        body: AnimePlayerSourcesPanel(
          current: sources.first,
          episode: sources.first.episodes.single,
          sources: sources,
          workspace: _RouteWorkspace(),
          port: port,
          onSwitch: (source, {automatic = false}) async {
            port.switched.add(source.roadKey);
            return false;
          },
        ),
      ),
    ),
  );
  addTearDown(() => expect(port.switched, isEmpty, reason: '测速和只读诊断都不能切换线路'));
  await tester.pumpAndSettle();
  expect(port.calls, isEmpty);
  expect(find.byType(EndpointHealthPill), findsNothing);
  expect(find.textContaining(RegExp(r'\d+\s*ms')), findsNothing);
  await tester.tap(find.byTooltip('测速').first);
  await tester.pump();
  expect(port.calls, [sources.first.sourceId]);
  return port;
}

Future<({_RouteWorkspace workspace, Future<_Choice?> result})> _open(
  WidgetTester tester,
  List<AnimePlayerSource> alternatives, {
  List<AnimeRouteStat> stats = const [],
  Stream<AnimePlayerSourceBatch> Function()? loadSources,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final current = _source('甲源');
  final workspace = _RouteWorkspace()..rows.addAll(stats);
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      home: const Scaffold(body: Text('播放画面')),
    ),
  );
  final result = showAnimeSwitchSourceSheet(
    tester.element(find.text('播放画面')),
    sources: [current, ...alternatives],
    current: current,
    episodeId: 'episode',
    workspace: workspace,
    loadSources: loadSources,
  );
  if (loadSources == null) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('重新检测'), findsOneWidget);
    await tester.tap(find.text('重新检测'));
    await tester.pump();
  }
  return (workspace: workspace, result: result);
}

AnimePlayerSourceBatch _batch(List<AnimePlayerSource> sources) => (
  name: sources.first.name,
  hit: AnimeSourceHit(sourceId: sources.first.sourceId, status: AnimeSourceStatus.ok),
  sources: sources,
);

void main() => registerSourceTests();

void registerSourceTests() {
  group('动漫换源', () {
    testWidgets('未拿到线路时只能由用户点开验证，成功后只重查该源', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final current = _source('甲源');
      final port = _ChallengePort();
      final retries = <String>[];
      var scans = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: AnimePlayerSourcesPanel(
              current: current,
              episode: current.episodes.single,
              sources: [current],
              workspace: _RouteWorkspace(),
              port: port,
              loadSources: () {
                scans++;
                return Stream.value((
                  name: '待验证',
                  hit: const AnimeSourceHit(sourceId: 'verify', status: AnimeSourceStatus.needVerify),
                  sources: const <AnimePlayerSource>[],
                ));
              },
              retrySource: (id) {
                retries.add(id);
                return Stream.value(_batch([_source('乙源', id: id)]));
              },
              onSwitch: (_, {automatic = false}) async => false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('重新检测'));
      await tester.pumpAndSettle();
      expect(port.calls, isEmpty);
      await tester.tap(find.text('去验证'));
      await tester.pumpAndSettle();
      expect(scans, 1);
      expect(port.calls, ['verify']);
      expect(retries, ['verify']);
      expect(find.text('乙源'), findsOneWidget);
      expect(find.text('去验证'), findsNothing);
    });

    testWidgets('需验证的测速结果仍可直接切换，不弹出额外确认', (tester) async {
      final source = _source('乙源', health: AnimePlayerHealth.needVerify);
      final sheet = await _open(tester, [source]);
      await tester.tap(find.text('验证'));
      await tester.pumpAndSettle();
      expect(find.text('继续打开这个番源？'), findsNothing);
      expect(await sheet.result, (source: source, automatic: false));
    });

    testWidgets('只读已启用清单，检测结果反序到达仍按置顶排序，超时保留已找到线路', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final current = _source('甲源');
      final other = _source('快源');
      final workspace = _RouteWorkspace();
      final results = StreamController<AnimePlayerSourceBatch>();
      addTearDown(results.close);
      final found = <AnimePlayerSource>[];
      final invalidated = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnimePlayerSourcesPanel(
              current: current,
              episode: current.episodes.single,
              sources: [current],
              workspace: workspace,
              loadSources: () => results.stream,
              extensions: _Installed(),
              onInvalidate: invalidated.add,
              onDiscovered: found.addAll,
              onSwitch: (_, {automatic = false}) async => false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(results.hasListener, isFalse);
      expect(find.text('未检测'), findsNWidgets(2));
      expect(find.text('已停用'), findsNothing);
      expect(workspace.calls, ['甲源']);
      await tester.tap(find.text('重新检测'));
      results.add(_batch([other]));
      await tester.pump();
      await tester.pump();
      expect(tester.getTopLeft(find.text('慢源')).dy, lessThan(tester.getTopLeft(find.text('快源')).dy));
      expect(found, [other]);
      expect(invalidated, ['快源']);
      await tester.pump(const Duration(minutes: 1, seconds: 1));
      await tester.pumpAndSettle();
      expect(results.hasListener, isFalse);
      expect(find.text('检测超时，已保留现有番源'), findsOneWidget);
      expect(find.text('快源'), findsOneWidget);
      expect(find.text('重新检测'), findsOneWidget);
    });

    testWidgets('重检的首个回包只清一次旧线路，错集和已撤权的番源不交给选集栏', (tester) async {
      final current = _source('甲源');
      final stale = _source('无效', health: AnimeRouteHealth.ok);
      final latest = _source('新线路', road: '线路二');
      final invalidated = <String>[];
      final added = <AnimePlayerSource>[];
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnimePlayerSourcesPanel(
              current: current,
              episode: current.episodes.single,
              sources: [current, stale],
              workspace: _RouteWorkspace(),
              loadSources: () => Stream.fromIterable([
                (
                  name: stale.name,
                  hit: AnimeSourceHit(sourceId: stale.sourceId, status: AnimeSourceStatus.denied),
                  sources: [stale],
                ),
                _batch([_source('新线路', episode: 'missing')]),
                _batch([latest]),
              ]),
              onInvalidate: invalidated.add,
              onDiscovered: added.addAll,
              onSwitch: (_, {automatic = false}) async => false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('重新检测'));
      await tester.pumpAndSettle();
      expect(invalidated, ['无效', '新线路']);
      expect(added, [latest]);
      expect(find.text('联网受限'), findsOneWidget);
      expect(find.text('切换'), findsOneWidget);
    });

    testWidgets('T18 无检测端口时隐藏检测，T17 无痕不读本机线路统计', (tester) async {
      final current = _source('甲源');
      final workspace = _RouteWorkspace();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnimePlayerSourcesPanel(
              current: current,
              episode: current.episodes.single,
              sources: [current, _source('乙源')],
              workspace: workspace,
              incognito: true,
              onSwitch: (_, {automatic = false}) async => false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(workspace.calls, isEmpty);
      expect(find.text('重新检测'), findsNothing);
      expect(find.byTooltip('测速'), findsNothing);
    });

    testWidgets('T15 进入换源栏不发检测请求，手动重新检测明确区分没有目标集、不可达与超时', (tester) async {
      final current = _source('甲源');
      var calls = 0;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnimePlayerSourcesPanel(
              current: current,
              episode: current.episodes.single,
              sources: [current],
              workspace: _RouteWorkspace(),
              loadSources: () {
                calls++;
                return Stream.fromIterable([
                  _batch([_source('缺集', episode: 'another')]),
                  for (final status in [AnimeSourceStatus.failed, AnimeSourceStatus.timeout, AnimeSourceStatus.noMatch])
                    (
                      name: status.name,
                      hit: AnimeSourceHit(sourceId: status.name, status: status),
                      sources: const <AnimePlayerSource>[],
                    ),
                ]);
              },
              onSwitch: (_, {automatic = false}) async => fail('不可用条目不能切换'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, 0);
      await tester.tap(find.text('重新检测'));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.text('没有第 1 集'), findsNWidgets(2));
      expect(find.text('不可达'), findsOneWidget);
      expect(find.text('超时'), findsOneWidget);
      expect(find.text('切换'), findsNothing);
    });

    testWidgets('取消换源不标记失败，真正失败才允许行内重试', (tester) async {
      final current = _source('甲源');
      var change = Completer<bool>();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnimePlayerSourcesPanel(
              current: current,
              episode: current.episodes.single,
              sources: [
                current,
                _source('乙源', health: AnimePlayerHealth.ok),
              ],
              workspace: _RouteWorkspace(),
              onSwitch: (_, {automatic = false}) => change.future,
              onCancel: () => change.complete(false),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('乙源'));
      await tester.pump();
      expect(find.text('正在切换'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('正在切换'), findsNothing);
      expect(find.text('不可达'), findsNothing);
      expect(find.text('可用'), findsOneWidget);
      change = Completer<bool>();
      await tester.tap(find.text('切换'));
      await tester.pump();
      change.complete(false);
      await tester.pumpAndSettle();
      expect(find.text('不可达'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
    });

    testWidgets('窄屏大字下保留真实统计，低延迟不足三次样本不标推荐', (tester) async {
      final current = _source('当前源', health: AnimePlayerHealth.ok);
      final workspace = _RouteWorkspace()
        ..rows.addAll([
          for (final (name, count) in [('当前源', 9), ('慢源', 3), ('快源', 2)])
            AnimeRouteStat(
              sourceId: name,
              roadKey: '线路一',
              successes: count,
              firstFrameMs: 480,
              updatedAt: DateTime.utc(2026),
            ),
        ]);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
            child: Scaffold(
              body: SizedBox(
                width: 320,
                child: AnimePlayerSourcesPanel(
                  current: current,
                  episode: current.episodes.single,
                  sources: [
                    current,
                    _source('慢源', health: AnimePlayerHealth.ok, rtt: 520),
                    _source('快源', health: AnimePlayerHealth.ok, rtt: 20),
                  ],
                  workspace: workspace,
                  onSwitch: (_, {automatic = false}) async => false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('成功 9 次'), findsOneWidget);
      expect(find.text('推荐'), findsOneWidget);
      expect(tester.getTopLeft(find.text('推荐')).dy, greaterThan(tester.getTopLeft(find.text('慢源')).dy));
      expect(tester.getTopLeft(find.text('推荐')).dy, lessThan(tester.getTopLeft(find.text('快源')).dy));
    });

    testWidgets('多站测速按线路清单匹配，未匹配的行不借用最快读数，诊断只读原始快照', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(440, 900);
      addTearDown(tester.view.reset);
      final port = await _startProbe(tester, [
        _source('首路', id: 'alpha', road: '主线', probeRouteId: 'main', multiSite: true),
        _source('次路', id: 'alpha', road: '备线', probeRouteId: 'backup', multiSite: true),
        _source('未知路', id: 'alpha', road: 'backup', multiSite: true),
      ]);
      port.response.complete([
        (id: 'backup', health: AnimeRouteHealth.ok, rttMs: 47),
        (id: 'main', health: AnimeRouteHealth.ok, rttMs: 901),
        (id: 'unrelated', health: AnimeRouteHealth.timeout, rttMs: 23),
      ]);
      await tester.pumpAndSettle();
      Finder pill(String name) => find.descendant(
        of: find.ancestor(of: find.text(name), matching: find.byType(CampusSurface)),
        matching: find.byType(EndpointHealthPill),
      );
      expect(find.text('47ms'), findsOneWidget);
      expect(find.text('901ms'), findsOneWidget);
      expect(find.textContaining(RegExp(r'23\s*ms')), findsNothing);
      expect(find.text('未知路'), findsOneWidget);
      expect(pill('未知路'), findsNothing);
      final first = tester.widget<EndpointHealthPill>(pill('首路')).snapshot;
      final second = tester.widget<EndpointHealthPill>(pill('次路')).snapshot;
      expect((first.candidateId, first.rttMs, first.isSlow), ('main', 901, true));
      expect((second.candidateId, second.rttMs, second.isSlow), ('backup', 47, false));
      expect(first.probedAt?.isUtc, isTrue);
      expect(first.probedAt, second.probedAt);
      expect(find.text('推荐'), findsNothing);
      await tester.tap(pill('首路'));
      await tester.pumpAndSettle();
      final sheet = tester.widget<EndpointRouteSheet>(find.byType(EndpointRouteSheet));
      expect(sheet.diagnostic, '');
      expect(
        [sheet.onProbe, sheet.onSelect, sheet.onProbeOne, sheet.onReset, sheet.onVerify, sheet.onEdit],
        everyElement(isNull),
      );
      final group = sheet.groups.single;
      expect(group.scope, EndpointScope.animeSource);
      expect(group.currentCandidateId, isNull);
      expect(group.lastProbedAt, first.probedAt);
      expect(group.candidates.map((item) => item.rttMs), [47, 901, null]);
      expect(group.candidates.last.status, EndpointHealthStatus.timeout);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(port.calls, ['alpha']);
      expect(tester.widget<EndpointHealthPill>(pill('首路')).snapshot.probedAt, first.probedAt);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('单站测速覆盖同源各路，不向同名其他源传播', (tester) async {
      final port = await _startProbe(tester, [
        _source('甲源', id: 'alpha', road: '主线'),
        _source('甲源', id: 'alpha', road: '副线'),
        _source('甲源', id: 'beta', road: '主线'),
      ]);
      port.response.complete([(id: 'site', health: AnimeRouteHealth.ok, rttMs: 167)]);
      await tester.pumpAndSettle();
      expect(find.text('167ms'), findsNWidgets(2));
      expect(find.text('未测速'), findsOneWidget);
      expect(port.calls, ['alpha']);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('来源授权在测速中撤回，晚到读数不得用于诊断与择优', (tester) async {
      var allowed = true;
      final port = await _startProbe(tester, [
        _source('甲源', isAuthorized: () => allowed),
        _source('甲源', road: '备用线', isAuthorized: () => allowed),
      ]);
      allowed = false;
      port.response.complete([(id: 'site', health: AnimeRouteHealth.ok, rttMs: 47)]);
      await tester.pumpAndSettle();
      expect(find.textContaining(RegExp(r'\d+\s*ms')), findsNothing);
      expect(find.byType(EndpointHealthPill), findsNothing);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '自动择优')).onPressed, isNull);
    });

    testWidgets('过期缓存只显示上次读数，不冒充现场可用线路参与择优', (tester) async {
      final old = _source(
        '乙源',
        health: AnimePlayerHealth.ok,
        rtt: 88,
        probedAt: DateTime.now().toUtc().subtract(EndpointCandidateSnapshot.ttl),
      );
      final sheet = await _open(tester, [old]);
      expect(find.text('上次 88 ms'), findsOneWidget);
      expect(find.text('可用'), findsNothing);
      expect(find.byType(EndpointHealthPill), findsNothing);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '自动择优')).onPressed, isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(await sheet.result, isNull);
    });

    testWidgets('手动测速前不联网，退后台取消测速，不显示晚到结果', (tester) async {
      final port = await _startProbe(tester, [_source('甲源')]);
      expect(find.text('重新检测'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      port.response.complete([(id: '线路一', health: AnimeRouteHealth.ok, rttMs: 47)]);
      await tester.pumpAndSettle();
      expect(port.cancelled, ['甲源']);
      expect(find.textContaining(RegExp(r'47\s*ms')), findsNothing);
      expect(find.byType(EndpointHealthPill), findsNothing);
    });

    testWidgets('没有成功候选也逐源展示超时、限流和等待时刻', (tester) async {
      final results = StreamController<AnimePlayerSourceBatch>();
      final sheet = await _open(tester, [], loadSources: () => results.stream);
      results.add((
        name: '慢源',
        hit: const AnimeSourceHit(sourceId: 'slow', status: AnimeSourceStatus.timeout),
        sources: const [],
      ));
      results.add((
        name: '备用源',
        hit: AnimeSourceHit(sourceId: 'limited', status: AnimeSourceStatus.rateLimited, retryAt: DateTime.utc(2026)),
        sources: const [],
      ));
      await results.close();
      await tester.pumpAndSettle();
      expect(find.text('没有其他线路提供本集'), findsNothing);
      expect(find.text('慢源'), findsOneWidget);
      expect(find.text('超时'), findsOneWidget);
      expect(find.text('备用源'), findsOneWidget);
      expect(find.text('限流'), findsOneWidget);
      expect(find.textContaining('后重试'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(await sheet.result, isNull);
    });

    testWidgets('其他片源按批追加，同路去重、错集过滤，新增线路参加择优', (tester) async {
      final results = StreamController<AnimePlayerSourceBatch>();
      var loads = 0;
      final sheet = await _open(
        tester,
        [],
        loadSources: () {
          loads++;
          return results.stream;
        },
      );
      expect(find.text('停止查找'), findsOneWidget);
      final next = _source('乙源', road: '线路二', health: AnimePlayerHealth.ok);
      results.add(_batch([_source('甲源'), _source('特别篇', episode: 'sp'), _source('乙源')]));
      await tester.pump();
      await tester.pump();
      expect(find.text('乙源'), findsOneWidget);
      expect(find.text('特别篇'), findsNothing);
      results.add(_batch([_source('乙源'), next]));
      await results.close();
      await tester.pumpAndSettle();
      expect(find.text('乙源'), findsNWidgets(2));
      expect(sheet.workspace.calls, ['甲源', '乙源']);
      expect(loads, 1);
      await tester.tap(find.text('自动择优'));
      await tester.pumpAndSettle();
      expect(await sheet.result, (source: next, automatic: true));
    });

    testWidgets('未匹配和需验证按返回顺序保留，后到的健康线路仍可择优', (tester) async {
      final results = StreamController<AnimePlayerSourceBatch>();
      final sheet = await _open(tester, [], loadSources: () => results.stream);
      results.add(_batch([_source('错集', episode: 'sp')]));
      results.add((
        name: '待验证源',
        hit: const AnimeSourceHit(sourceId: 'verify', status: AnimeSourceStatus.needVerify),
        sources: const [],
      ));
      final next = _source('乙源', health: AnimePlayerHealth.ok);
      results.add(_batch([next]));
      await results.close();
      await tester.pumpAndSettle();
      expect(find.text('没有第 1 集'), findsOneWidget);
      expect(find.text('需验证'), findsOneWidget);
      expect(tester.getTopLeft(find.text('待验证源')).dy, lessThan(tester.getTopLeft(find.text('乙源')).dy));
      await tester.tap(find.text('自动择优'));
      await tester.pumpAndSettle();
      expect(await sheet.result, (source: next, automatic: true));
    });

    testWidgets('主动停止保留已找到的线路，可以继续手选', (tester) async {
      final results = StreamController<AnimePlayerSourceBatch>();
      final next = _source('乙源');
      final sheet = await _open(tester, [], loadSources: () => results.stream);
      results.add(_batch([next]));
      await tester.pump();
      await tester.tap(find.text('停止查找'));
      await tester.pumpAndSettle();
      expect(results.hasListener, isFalse);
      await tester.tap(find.text('乙源'));
      await tester.pumpAndSettle();
      expect(await sheet.result, (source: next, automatic: false));
    });

    testWidgets('手选已有片源立即取消其他线路查询', (tester) async {
      final results = StreamController<AnimePlayerSourceBatch>();
      final next = _source('乙源');
      final sheet = await _open(tester, [next], loadSources: () => results.stream);
      expect(results.hasListener, isTrue);
      await tester.tap(find.text('乙源'));
      expect(results.hasListener, isFalse);
      await tester.pumpAndSettle();
      expect(await sheet.result, (source: next, automatic: false));
    });

    testWidgets('退后台取消换源请求，恢复后不自动重搜', (tester) async {
      final results = StreamController<AnimePlayerSourceBatch>();
      final sheet = await _open(tester, [], loadSources: () => results.stream);
      expect(results.hasListener, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(results.hasListener, isFalse);
      expect(find.text('已停止查找'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(await sheet.result, isNull);
    });

    testWidgets('跨规则手选保留统一集身份，集号相同的其他番季和特别篇不出现', (tester) async {
      final next = _source('乙源');
      final sheet = await _open(tester, [
        _source('其他番', subject: 'subject2'),
        _source('其他季', season: 'season2'),
        _source('特别篇', episode: 'sp'),
        next,
      ]);
      expect(sheet.workspace.calls, ['甲源', '乙源']);
      expect(find.text('特别篇'), findsNothing);
      expect(find.text('规则乙源'), findsOneWidget);
      await tester.tap(find.text('乙源'));
      await tester.pumpAndSettle();
      expect(await sheet.result, (source: next, automatic: false));
    });

    testWidgets('同源仅查一次统计，自动择优排除当前线路、超时和待验证', (tester) async {
      final next = _source('甲源', road: '线路二', health: AnimePlayerHealth.ok, rtt: 80);
      final sheet = await _open(tester, [
        _source('乙源', health: AnimePlayerHealth.timeout, rtt: 1),
        _source('丙源', health: AnimePlayerHealth.needVerify, rtt: 2),
        _source('丁源', health: AnimePlayerHealth.ok, rtt: 200),
        next,
      ]);
      expect(sheet.workspace.calls, ['甲源', '乙源', '丙源', '丁源']);
      expect(find.text('需验证'), findsOneWidget);
      expect(find.text('超时'), findsOneWidget);
      await tester.tap(find.text('自动择优'));
      await tester.pumpAndSettle();
      expect(await sheet.result, (source: next, automatic: true));
    });

    testWidgets('有评分按网关综合评分择优，测速和首帧标注分开', (tester) async {
      final next = _source('乙源', health: AnimePlayerHealth.ok, score: .9, rtt: 90);
      final sheet = await _open(
        tester,
        [_source('丙源', health: AnimePlayerHealth.ok, score: .6, rtt: 40), next],
        stats: [
          AnimeRouteStat(
            sourceId: '乙源',
            roadKey: '线路一',
            successes: 1,
            firstFrameMs: 520,
            updatedAt: DateTime.utc(2026),
          ),
        ],
      );
      expect(find.text('上次 90 ms'), findsOneWidget);
      expect(find.text('首帧 520 ms'), findsOneWidget);
      expect(find.byType(EndpointHealthPill), findsNothing);
      await tester.tap(find.text('自动择优'));
      await tester.pumpAndSettle();
      expect(await sheet.result, (source: next, automatic: true));
    });

    testWidgets('未测速时可按本机线路成功率与首帧择优', (tester) async {
      final next = _source('甲源', road: '线路三');
      final sheet = await _open(
        tester,
        [_source('甲源', road: '线路二'), next],
        stats: [
          for (final (key, ms) in [('线路二', 400), ('线路三', 300)])
            AnimeRouteStat(sourceId: '甲源', roadKey: key, successes: 2, firstFrameMs: ms, updatedAt: DateTime.utc(2026)),
        ],
      );
      expect(find.text('曾播成功'), findsNWidgets(2));
      await tester.tap(find.text('自动择优'));
      await tester.pumpAndSettle();
      expect(await sheet.result, (source: next, automatic: true));
    });

    testWidgets('片长差异沿用普通影院阈值，未测速可手选，取消不切换', (tester) async {
      final sheet = await _open(tester, [_source('乙源', minutes: 26), _source('丙源', minutes: 21)]);
      expect(find.text('比当前长 2 分钟'), findsNothing);
      expect(find.text('比当前短 3 分钟'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '自动择优')).onPressed, isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(await sheet.result, isNull);
    });
  });
}
