import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_switch_source_sheet.dart';

class _RouteWorkspace extends Fake implements AnimeWorkspacePort {
  final calls = <String>[];
  final rows = <AnimeRouteStat>[];

  @override
  Future<List<AnimeRouteStat>> listRouteStats(String sourceId) async {
    calls.add(sourceId);
    return rows.where((row) => row.sourceId == sourceId).toList();
  }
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
  rttMs: rtt,
  score: score,
  resolve: (_, _) async => throw StateError('打开面板不应解析媒体'),
);

typedef _Choice = ({AnimePlayerSource source, bool automatic});

Future<({_RouteWorkspace workspace, Future<_Choice?> result})> _open(
  WidgetTester tester,
  List<AnimePlayerSource> alternatives, {
  List<AnimeRouteStat> stats = const [],
  Stream<AnimePlayerSourceBatch> Function()? loadSources,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final current = _source('甲源');
  final workspace = _RouteWorkspace()..rows.addAll(stats);
  await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('播放画面'))));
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
  }
  return (workspace: workspace, result: result);
}

AnimePlayerSourceBatch _batch(List<AnimePlayerSource> sources) => (
  name: sources.first.name,
  hit: AnimeSourceHit(sourceId: sources.first.sourceId, status: AnimeSourceStatus.ok),
  sources: sources,
);

void registerSourceTests() {
  group('动漫换源', () {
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
      expect(find.textContaining('请求受限'), findsOneWidget);
      expect(find.textContaining('后重试'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(await sheet.result, isNull);
    });

    testWidgets('其他片源按批追加，同路去重、错集过滤，新增线路参加择优', (tester) async {
      final results = StreamController<AnimePlayerSourceBatch>();
      var loads = 0;
      final sheet = await _open(tester, [], loadSources: () {
        loads++;
        return results.stream;
      });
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
      expect(find.text('没有本集'), findsOneWidget);
      expect(find.text('需要验证'), findsOneWidget);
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
            sourceId: '乙源', roadKey: '线路一', successes: 1,
            firstFrameMs: 520, updatedAt: DateTime.utc(2026),
          ),
        ],
      );
      expect(find.text('RTT 90 ms'), findsOneWidget);
      expect(find.text('首帧 520 ms'), findsOneWidget);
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
            AnimeRouteStat(
              sourceId: '甲源', roadKey: key, successes: 2,
              firstFrameMs: ms, updatedAt: DateTime.utc(2026),
            ),
        ],
      );
      expect(find.text('曾播成功'), findsNWidgets(2));
      await tester.tap(find.text('自动择优'));
      await tester.pumpAndSettle();
      expect(await sheet.result, (source: next, automatic: true));
    });

    testWidgets('片长差异沿用普通影院阈值，未测速可手选，取消不切换', (tester) async {
      final sheet = await _open(tester, [
        _source('乙源', minutes: 26),
        _source('丙源', minutes: 21),
      ]);
      expect(find.text('比当前长 2 分钟'), findsNothing);
      expect(find.text('比当前短 3 分钟'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '自动择优')).onPressed, isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(await sheet.result, isNull);
    });
  });
}
