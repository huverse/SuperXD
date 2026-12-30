import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_player.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/anime/anime_offline_lease.dart';
import 'package:superxd/local/anime_offline_store.dart';
import 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_playback_session.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';

import 'anime_player_flow.dart' show FlowFixture, flowEpisode, flowSubject;

final class _Disabled implements NetworkPolicy {
  @override
  bool allows(NetworkService service) => false;
}

final _original = 'sha256:${'1' * 64}';
final _remake = 'sha256:${'2' * 64}';

AnimeOfflineId _id(int number, {String? digest, String subject = 'series', String road = 'main'}) => AnimeOfflineId(
  subjectId: subject,
  episodeId: 'ep:main:$number',
  sourceId: 'source',
  roadKey: road,
  sourceDigest: digest ?? _original,
);

AnimePlayLaunchRequest _resume(int number) => AnimePlayLaunchRequest(
  subject: flowSubject,
  sourceId: 'source',
  progress: AnimeWatchProgress(
    subjectId: flowSubject.subjectId,
    episodeId: _id(number).episodeId,
    sourceId: 'source',
    roadKey: 'main',
    sourceDigest: _original,
    episodeNumber: number.toDouble(),
    updatedAt: DateTime.utc(2026),
  ),
);

void main() {
  group('离线整季', () {
    late Directory root;
    late AnimeGatewayWorkspace workspace;
    late AnimeDownloadBinding downloads;
    late AnimeOfflineStore store;

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    Future<void> open() async {
      workspace = await openAnimeGatewayWorkspace(
        root,
        network: _Disabled(),
        createClient: () => MockClient((_) async => fail('离线播放不得回源')),
      );
      downloads = AnimeDownloadBinding(workspace, AnimeSourcesBinding(workspace));
      store = workspace.offlineStore;
    }

    setUp(() async {
      root = await Directory.systemTemp.createTemp('anime-offline-play-');
      addTearDown(() => root.delete(recursive: true));
      await open();
      addTearDown(() => workspace.close());
      await downloads.downloadsReady();
    });

    Future<void> publish(AnimeOfflineId id, {bool hls = false, int size = 20}) async {
      final key = id.taskKey;
      await store.stage(id);
      if (hls) {
        await store.write(key, 'seg_1.ts', [1, 2, 3]);
        await store.write(key, 'playlist.m3u8', ascii.encode('#EXTM3U\n#EXTINF:2,\nseg_1.ts\n#EXT-X-ENDLIST\n'));
        await store.write(key, 'danmaku.json', ascii.encode('[]'));
        await store.write(key, 'subtitle.srt', ascii.encode('subtitles'));
      } else {
        await store.write(key, 'video.mp4', List.filled(size, 1));
      }
      await store.commit(key);
    }

    test('离线续播带回原剪辑片长与已看状态，切换工作区后旧成品不得提交', () async {
      await publish(_id(1));
      await publish(_id(2));
      await workspace.close();
      await open();
      final progress = AnimeWatchProgress(
        subjectId: flowSubject.subjectId,
        episodeId: _id(1).episodeId,
        seasonId: 'season',
        sourceId: 'source',
        roadKey: 'main',
        sourceDigest: _original,
        positionMs: 1080000,
        durationMs: 1500000,
        cutDurationMs: 1440000,
        completed: true,
        playbackCompleted: false,
        updatedAt: DateTime.utc(2026),
      );
      final request = AnimePlayLaunchRequest(subject: flowSubject, sourceId: progress.sourceId, progress: progress);
      final args = (await downloads.offlineArgs(request)).args;
      expect(args.start, const Duration(minutes: 18));
      expect(args.resumeProgress, same(progress));
      expect(args.episode.seasonId, progress.seasonId);
      final second = args.current!.episodes.firstWhere((entry) => entry.episodeId == _id(2).episodeId);
      expect(args.current!.canAutoPlayEpisode(second), isTrue);
      await workspace.close();
      await open();
      expect(args.offline!.isCurrent!(), isFalse);
      expect(args.current!.canAutoPlayEpisode(second), isFalse);
      await workspace.saveSettings(workspace.currentSettings.copyWith(incognito: true));
      final private = (await downloads.offlineArgs(request)).args;
      expect(private.resumeProgress, isNull);
      expect(private.start, isNull);
    });

    test('重启即续播，隔离其他番和损坏成品，同集原版优先，按集号排序并随集重签 HLS 租约', () async {
      await publish(_id(10));
      await publish(_id(1));
      await publish(_id(2, digest: _remake));
      await publish(_id(2), hls: true);
      await publish(_id(3));
      await publish(_id(4, subject: 'other'));
      await publish(_id(5, digest: _remake));
      await File('${store.root.path}/${_id(3).taskKey}/video.mp4').writeAsBytes([2]);
      await workspace.close();
      await open();

      final playback = await downloads.offlineArgs(_resume(1));
      final args = playback.args;
      expect(args.sources.single, same(args.current));
      final episodes = args.current!.episodes;
      expect(episodes.map((e) => e.episodeNumber), [1, 2, 5, 10]);
      const otherSeason = AnimeEpisode(subjectId: 'series', seasonId: 'other', episodeId: 'ep:main:2');
      expect(() => args.downloadFor(otherSeason), throwsArgumentError);
      expect(args.current!.canAutoPlayEpisode(otherSeason), isFalse);
      expect(args.canAutoContinue(episodes.first, episodes[1]), isTrue);
      expect(args.canAutoContinue(episodes[1], episodes[2]), isFalse);
      final first = args.downloadFor(episodes.first)!;
      final second = args.downloadFor(episodes[1])!;
      expect(first.subtitlePath, isNull);
      expect(first.danmakuPath, isNull);
      expect(second.taskKey, _id(2).taskKey);
      expect(second.subtitlePath, endsWith('/${_id(2).taskKey}/subtitle.srt'));
      expect(second.danmakuPath, endsWith('/${_id(2).taskKey}/danmaku.json'));
      expect(() => playback.publicationFor(second.path), throwsStateError);
      expect(playback.publicationFor(first.path), same(playback.publication));
      final input = AnimePlayerInput(null, episodes[1], second);
      var releases = 0;
      await input.resolve((path) async {
        final publication = playback.publicationFor(path);
        expect(publication, isNot(same(playback.publication)));
        final lease = await AnimeOfflineLease.open(publication, path);
        return AnimePlayerMedia(
          url: lease.url,
          playlist: true,
          release: () async {
            releases++;
            await lease.close();
          },
        );
      });
      expect(input.url?.host, '127.0.0.1');
      await input.release();
      await input.release();
      expect(releases, 1);
      expect(playback.publication.isCurrent(), isTrue);
    });

    test('清除完成记录仍可按历史键离线续播，不恢复队列展示，也不自动认领同号重下', () async {
      await publish(_id(1));
      await publish(_id(2));
      await workspace.close();
      await open();
      await downloads.clearCompleted();
      expect(downloads.downloadTasks, isEmpty);
      final playback = await downloads.offlineArgs(_resume(1));
      expect(store.hasPublished(_id(1).taskKey), isTrue);
      expect(downloads.downloadTasks, isEmpty);
      final next = playback.args.current!.episodes.last;
      final file = playback.args.downloadFor(next)!;
      await store.deleteEpisode(file.taskKey);
      await publish(_id(2));
      expect(playback.args.current!.canAutoPlayEpisode(next), isFalse);
      await expectLater(AnimePlayerInput(null, next, file).resolve(), throwsStateError);
      expect(playback.publication.isCurrent(), isTrue);
    });

    test('离线预检排除清单后遭等长改写的成品，返回首集时重新核对内容', () async {
      await publish(_id(1));
      await publish(_id(2), size: 128 << 10);
      final directory = '${store.root.path}/${_id(2).taskKey}';
      final video = File('$directory/video.mp4');
      final manifest = await File('$directory/meta.json').lastModified();
      await video.writeAsBytes(List.filled(128 << 10, 2));
      await video.setLastModified(manifest.add(const Duration(seconds: 10)));
      final playback = await downloads.offlineArgs(_resume(1));
      expect(playback.args.current!.episodes.single.episodeNumber, 1);
      final first = playback.args.offline!;
      await first.verify!();
      await File(first.path).writeAsBytes(List.filled(20, 2));
      await expectLater(first.verify!(), throwsFormatException);
    });

    test('选集预检后视频遭等长篡改，切集完整复核失败且不授予租约，取消准备无需逐集扫描', () async {
      await publish(_id(1));
      await publish(_id(2), size: 128 << 10);
      final playback = await downloads.offlineArgs(_resume(1));
      final next = playback.args.current!.episodes.last;
      final file = playback.args.downloadFor(next)!;
      await File(file.path).writeAsBytes(List.filled(128 << 10, 2));
      await expectLater(AnimePlayerInput(null, next, file).resolve(), throwsFormatException);
      expect(() => playback.publicationFor(file.path), throwsStateError);
      await expectLater(
        downloads.offlineArgs(_resume(1), cancelled: () => true),
        throwsA(isA<AnimeGatewayException>().having((error) => error.code, 'code', AnimeGatewayError.cancelled)),
      );
    });
  });

  testWidgets('离线连播与手动切集按集复验，本机切集失败保留上一集且不写网络线路统计', (tester) async {
    final flow = FlowFixture();
    const second = AnimeEpisode(subjectId: 'series', seasonId: 'season', episodeId: 'ep2', episodeNumber: 2);
    const third = AnimeEpisode(subjectId: 'series', seasonId: 'season', episodeId: 'ep3', episodeNumber: 3);
    final verified = <int>[];
    AnimePlayerDownload video(int number) => AnimePlayerDownload(
      taskKey: 'file$number',
      sourceId: 'source',
      roadKey: 'main',
      path: '/private/$number/video.mp4',
      verify: () async {
        verified.add(number);
        if (number == 3) throw const FormatException('成品已损坏');
      },
    );
    await flow.mount(
      tester,
      args: AnimePlayerArgs.offline(
        subject: flowSubject,
        episode: flowEpisode,
        download: video(1),
        otherDownloads: {third: video(3), second: video(2)},
      ),
    );
    expect(flow.engine.localPath, '/private/1/video.mp4');
    flow.engine.completed.add(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 8));
    await tester.pumpAndSettle();
    expect(flow.engine.localPath, '/private/2/video.mp4');
    expect(verified, [1, 2]);
    expect(flow.workspace.history.first.nextEpisode?.episodeId, 'ep2');
    final old = flow.engine;
    await tester.tap(find.byTooltip('下一集').hitTestable().first);
    await tester.pumpAndSettle();
    expect(verified, [1, 2, 3]);
    expect(old.disposed, isFalse);
    expect(old.state.playing, isTrue);
    expect(flow.workspace.routeStats, isEmpty);
    expect(flow.workspace.fetches, isEmpty);
    await flow.close(tester);
  });
}
