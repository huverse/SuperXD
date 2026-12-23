import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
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
}) async {
  final current = _source('甲源');
  final workspace = _RouteWorkspace()..rows.addAll(stats);
  await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('播放画面'))));
  final result = showAnimeSwitchSourceSheet(
    tester.element(find.text('播放画面')),
    sources: [current, ...alternatives],
    current: current,
    episodeId: 'episode',
    workspace: workspace,
  );
  await tester.pumpAndSettle();
  return (workspace: workspace, result: result);
}

void registerSourceTests() {
  group('动漫换源', () {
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
