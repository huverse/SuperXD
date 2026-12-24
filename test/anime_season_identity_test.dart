import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';

const _id = 'bgm:42';
final _now = DateTime.utc(2026);
final _show = AnimeSubject(subjectId: _id, bangumiId: 42, title: '合成动画', updatedAt: _now);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  late AnimeGatewayWorkspace workspace;
  late AnimeCatalogBinding catalog;
  late List<Map<String, Object>> rows;
  setUp(() async {
    final root = await Directory.systemTemp.createTemp('anime-season-');
    addTearDown(() => root.delete(recursive: true));
    rows = [
      {'id': 401, 'type': 0, 'ep': 1},
      {'id': 402, 'type': 0, 'ep': 2},
    ];
    workspace = await openAnimeGatewayWorkspace(
      root,
      network: const OnlineNetworkPolicy(),
      createClient: () => MockClient((request) async {
        expect(request.url.path, '/v0/episodes');
        final offset = int.parse(request.url.queryParameters['offset']!);
        final page = rows.skip(offset).take(100).toList();
        return http.Response.bytes(utf8.encode(jsonEncode({'total': rows.length, 'data': page})), 200);
      }),
    );
    addTearDown(workspace.close);
    catalog = AnimeCatalogBinding(workspace);
  });

  Future<void> follow() => workspace.saveFollow(
    AnimeFollowRecord(subject: _show, subjectId: _id, status: AnimeFollowStatus.watching, updatedAt: _now),
  );

  test('真实分集关联优先于目录和默认季，重号不映射到同一播放键', () async {
    rows = [
      {'id': 401, 'type': 0, 'ep': 1, 'season': 1},
      {'id': 402, 'type': 0, 'ep': 1, 'season_number': 2},
      {'id': 403, 'type': 0, 'ep': 2, 'season_number': 2},
      {'id': 404, 'type': 0, 'ep': 3, 'season_number': -2, 'name': '第六季'},
    ];
    await workspace.upsertSeason(const AnimeSeason(subjectId: _id, seasonId: 'winter', seasonNumber: 2));
    await workspace.upsertSeason(const AnimeSeason(subjectId: _id, seasonId: 'fall', seasonNumber: 3));
    await workspace.upsertEpisode(
      const AnimeEpisode(subjectId: _id, seasonId: 'fall', episodeId: 'ep:main:2', bangumiEpisodeId: 403),
    );
    final page = await catalog.fetchSubjectEpisodes(42);
    expect(page.items.map((row) => row.seasonId), ['s1', 'winter', 'fall', 's1']);
    final all = await catalog.catalogEpisodes(42);
    expect(all.map((row) => row.episodeId), ['bgmep:401', 'bgmep:402', 'ep:main:2', 'ep:main:3']);
    expect(all.map((row) => row.seasonId), page.items.map((row) => row.seasonId));
    expect(await workspace.listEpisodes(_id), hasLength(1));
  });

  test('按批查询跨页季映射，完整目录只为已有记录补明确季号的分集', () async {
    rows = [
      for (var i = 1; i <= 510; i++) {'id': 500 + i, 'ep': i, 'type': 0, 'season_number': 4},
    ];
    await follow();
    final page = await catalog.fetchSubjectEpisodes(42);
    expect(page.items.first.seasonId, 's4');
    expect(await workspace.listSeasons(_id), isEmpty);
    await workspace.upsertEpisode(const AnimeEpisode(subjectId: _id, seasonId: 'custom', episodeId: 'ep:main:403'));
    final all = await catalog.catalogEpisodes(42);
    expect(all[402].seasonId, 'custom');
    expect((await workspace.listSeasons(_id)).single.seasonId, 's4');
    expect((await workspace.listEpisodes(_id, seasonId: 's4')), hasLength(509));
    expect((await workspace.listEpisodes(_id, seasonId: 'custom')).single.bangumiEpisodeId, isNull);
    expect(await workspace.episodeSeasons(_id, {1010: 'bgmep:1010'}), {1010: 's4'});
  });

  test('无痕仅展示季号，非无痕的单页详情给已追番剧回填播放映射', () async {
    rows[0]['season'] = 3;
    await follow();
    await workspace.saveSettings(const AnimeSettings(incognito: true));
    expect((await catalog.fetchSubjectEpisodes(42)).items.first.seasonId, 's3');
    expect(await workspace.listSeasons(_id), isEmpty);
    expect(await workspace.listEpisodes(_id), isEmpty);
    await workspace.saveSettings(const AnimeSettings());
    expect((await catalog.fetchSubjectEpisodes(42)).items.first.episodeId, 'bgmep:401');
    expect((await workspace.listSeasons(_id)).single.seasonId, 's3');
    expect((await workspace.listEpisodes(_id)).single.episodeId, 'ep:main:1');
  });

  test('旧快照缺季号时按本机唯一季回填，无法确定时保留原键，明确季号可换机恢复', () async {
    AnimeSyncProgress item(int number, {String? season, int? bangumiId}) => AnimeSyncProgress(
      subjectId: _id,
      episodeId: 'ep:main:$number',
      seasonId: season,
      updatedAt: _now,
      positionMs: 1000,
      durationMs: 3000,
      bangumiEpisodeId: bangumiId,
    );
    await workspace.upsertSeason(const AnimeSeason(subjectId: _id, seasonId: 's2', seasonNumber: 2));
    final old = AnimeSyncSnapshot(
      progress: [
        item(1, bangumiId: 401),
        item(2, season: 'winter'),
      ],
    );
    expect(old.progress.first.toJson(), isNot(contains('seasonId')));
    await workspace.commitSyncState(await workspace.readSyncState(), AnimeSyncSnapshot.fromJson(old.toJson()));
    final progress = await workspace.loadProgress(_id, 'ep:main:1');
    expect(progress!.seasonId, 's2');
    expect(AnimePlayLaunchRequest(subject: _show, sourceId: 'demo', progress: progress).episode.seasonId, 's2');
    expect(await workspace.episodeSeasons(_id, {401: 'bgmep:401'}), {401: 's2'});
    final restored = (await workspace.readSyncState()).snapshot;
    expect(restored.progress.map((row) => row.seasonId), ['s2', 'winter']);
    expect(AnimeSyncSnapshot.fromJson(restored.toJson()).progress.last.seasonId, 'winter');
    await workspace.upsertSeason(const AnimeSeason(subjectId: _id, seasonId: 's3', seasonNumber: 3));
    await workspace.commitSyncState(await workspace.readSyncState(), AnimeSyncSnapshot(progress: [item(3)]));
    expect((await workspace.loadProgress(_id, 'ep:main:3'))!.seasonId, 's1');
    expect((await workspace.readSyncState()).snapshot.progress.single.toJson(), item(3).toJson());
    expect(() => item(1, season: 'https://example.test/path'), throwsFormatException);
    final previous = await workspace.readSyncState();
    for (final invalid in [item(1, season: 's9'), item(1, bangumiId: 402), item(5, bangumiId: 401)]) {
      await expectLater(
        workspace.validateSyncSnapshot(previous, AnimeSyncSnapshot(progress: [invalid])),
        throwsFormatException,
      );
    }
    await workspace.validateSyncSnapshot(previous, restored);
    expect((await workspace.readSyncState()).snapshot.toJson(), previous.snapshot.toJson());
    await expectLater(
      workspace.commitSyncState(await workspace.readSyncState(), AnimeSyncSnapshot(progress: [item(1, season: 's9')])),
      throwsFormatException,
    );
    expect((await workspace.loadProgress(_id, 'ep:main:3'))!.seasonId, 's1');
  });
}
