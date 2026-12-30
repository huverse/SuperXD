import 'dart:async';
import 'dart:io';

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
