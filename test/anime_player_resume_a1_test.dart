import 'dart:async';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/app_anime_player.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';

import 'anime_app_ports.dart' show animeAppResponse, installAnimeAppSource;
import 'anime_player_flow.dart' show FlowFixture, flowEpisode, flowSubject;

void main() {
  const length = Duration(minutes: 24);
  final first = animeSourceRefDigest('edition-a');
  final second = animeSourceRefDigest('edition-b');

  test('组合根按原版本恢复线上剪辑和起点，候选撤权后不得认领来源或连播', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root = await Directory.systemTemp.createTemp('anime-resume-');
    addTearDown(() => root.delete(recursive: true));
    final workspace = await openAnimeGatewayWorkspace(
      root,
      network: const OnlineNetworkPolicy(),
      createClient: () => MockClient((request) async => animeAppResponse(request)),
    );
    addTearDown(workspace.close);
    final id = await installAnimeAppSource(bindAnimeGatewayUi(workspace));
    final sources = AnimeSourcesBinding(workspace);
    const ref = 'https://anime.example.test/show/42';
    final row = AnimeWatchProgress(
      subjectId: 'bgm:42',
      episodeId: 'ep:main:1',
      seasonId: 'season',
      sourceId: id,
      sourceDigest: animeSourceRefDigest(ref),
      sourceRef: ref,
      roadKey: 'road:0',
      positionMs: 1080000,
      cutDurationMs: length.inMilliseconds,
      updatedAt: DateTime.utc(2026),
    );
    final subject = AnimeSubject(subjectId: 'bgm:42', title: '合成新番', updatedAt: DateTime.utc(2026));
    final args = await sources.playerArgs(AnimePlayLaunchRequest(subject: subject, sourceId: id, progress: row));
    expect(args.start, const Duration(minutes: 18));
    expect(args.resumeProgress, same(row));
    expect(args.episode.seasonId, row.seasonId);
    final source = args.current!;
    expect(source.sourceDigest, row.sourceDigest);
    expect(source.canAutoPlayEpisode(args.episode), isTrue);
    final stop = Completer<void>();
    addTearDown(stop.complete);
    final media = await source.resolve(args.episode, stop.future);
    addTearDown(media.release);
    expect(media.isAuthorized!(), isTrue);
    await workspace.extensions.setEnabled(id, false);
    expect(media.isAuthorized!(), isFalse);
    expect(source.canAutoPlayEpisode(args.episode), isFalse);
    source.onPlayback!(true, 180);
    expect(workspace.router.playbackScore(id), isNull);
    await source.onFirstFrame!();
    expect(await workspace.listSourceBindings(subject.subjectId), isEmpty);
  });

  test('历史剪辑身份随起点传入，手动从头播放保留零，番、季、集任一不符都拒绝', () {
    final flow = FlowFixture();
    AnimeWatchProgress history({String subject = 'series', String season = 'season', String episode = 'ep1'}) =>
        AnimeWatchProgress(
          subjectId: subject,
          seasonId: season,
          episodeId: episode,
          sourceId: 'a',
          roadKey: 'road-a',
          sourceDigest: first,
          positionMs: 1080000,
          cutDurationMs: length.inMilliseconds,
          updatedAt: DateTime.utc(2026),
        );
    final row = history();
    final args = flow.args(start: Duration.zero, resumeProgress: row);
    expect(args.start, Duration.zero);
    expect(args.resumeProgress, same(row));
    for (final stale in [history(subject: 'other'), history(season: 'other'), history(episode: 'other')]) {
      expect(() => flow.args(start: const Duration(minutes: 18), resumeProgress: stale), throwsArgumentError);
    }
  });

  for (final watched in [true, false]) {
    for (final cancel in [true, false]) {
      testWidgets('从${watched ? '已看' : '未完播'}历史首开${cancel ? '取消' : '失败'}，同季换集只认目标集进度', (tester) async {
        final flow = FlowFixture()..reject = !cancel;
        final pending = flow.waitForSource = cancel ? Completer<void>() : null;
        final history = AnimeWatchProgress(
          subjectId: 'series', seasonId: 'season', episodeId: 'ep1', completed: watched,
          positionMs: watched ? length.inMilliseconds : 1080000, durationMs: length.inMilliseconds,
          updatedAt: DateTime.utc(2026),
        );
        flow.workspace.saved = AnimeWatchProgress(
          subjectId: 'series', seasonId: 'season', episodeId: 'ep2',
          positionMs: 71000, durationMs: length.inMilliseconds, updatedAt: DateTime.utc(2026),
        );
        await flow.mount(
          tester, size: const Size(390, 844),
          args: flow.args(start: watched ? Duration.zero : const Duration(minutes: 18), resumeProgress: history),
        );
        if (pending != null) {
          await tester.tap(find.text('换源').hitTestable().first);
          await tester.pumpAndSettle();
          expect(flow.cancelled, ['a/ep1']);
          pending.complete();
          await tester.tap(find.text('选集').hitTestable().first);
          await tester.pumpAndSettle();
        }
        flow.reject = false;
        await tester.tap(find.byTooltip('第 2 集 · 第二集'));
        await tester.pumpAndSettle();
        expect(flow.workspace.reads, [('series', 'ep2')]);
        expect(flow.engine.start, const Duration(seconds: 71));
        flow.engine.move(const Duration(seconds: 76));
        await tester.pump();
        await flow.close(tester);
        final record = flow.workspace.history.single;
        expect(record.episodeId, 'ep2');
        expect(record.positionMs, 76000);
        expect(record.completed, isFalse);
        expect(record.playbackCompleted, isFalse);
        expect(flow.synced, isEmpty);
      });
    }
  }

  testWidgets('同集首开失败后重试仍保留显式零起点和原集已看标记', (tester) async {
    final flow = FlowFixture()..reject = true;
    final history = AnimeWatchProgress(
      subjectId: 'series', seasonId: 'season', episodeId: 'ep1', completed: true, playbackCompleted: false,
      positionMs: 71000, durationMs: length.inMilliseconds, updatedAt: DateTime.utc(2026),
    );
    await flow.mount(tester, args: flow.args(start: Duration.zero, resumeProgress: history));
    flow.reject = false;
    await tester.tap(find.byTooltip('重新载入'));
    await tester.pumpAndSettle();
    expect(flow.engine.start, Duration.zero);
    expect(flow.workspace.reads, isEmpty);
    flow.engine.move(const Duration(seconds: 3));
    await tester.pump();
    await flow.close(tester);
    expect(flow.workspace.saved?.completed, isTrue);
    expect(flow.workspace.saved?.playbackCompleted, isFalse);
    expect(flow.synced, isEmpty);
  });

  testWidgets('同番同源同线路等长剪辑隔离自动跳过，旧校准无版本证据时不误认领', (tester) async {
    final legacy = animePlayerCutKey('a', 'road-a', length);
    final original = animePlayerCutKey('a', 'road-a', length, sourceDigest: first);
    final remake = animePlayerCutKey('a', 'road-a', length, sourceDigest: second);
    expect({legacy, original, remake}, hasLength(3));
    for (final key in [legacy, original, remake]) {
      final flow = FlowFixture();
      flow.workspace.settings = const AnimeSettings(skipMode: AnimeSkipMode.automatic);
      flow.workspace.segment = AnimeOpEdSegment(
        subjectId: flowEpisode.subjectId,
        seasonId: flowEpisode.seasonId,
        cutKey: key,
        opStartMs: 60000,
        opEndMs: 90000,
        updatedAt: DateTime.utc(2026),
      );
      final source = AnimePlayerSource(
        sourceId: 'a',
        name: '甲源',
        sourceDigest: second,
        roadKey: 'road-a',
        roadName: '主线',
        episodes: const [flowEpisode],
        resolve: flow.args().current!.resolve,
      );
      await flow.mount(
        tester,
        args: AnimePlayerArgs.online(subject: flowSubject, episode: flowEpisode, current: source, sources: [source]),
      );
      flow.engine.move(const Duration(seconds: 65));
      await tester.pump();
      expect(flow.engine.seeks, [if (key == remake) const Duration(seconds: 90)]);
      await flow.close(tester);
    }
  });
}
