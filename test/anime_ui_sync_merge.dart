import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/gateway/anime/anime_bangumi_sync.dart';
import 'package:superxd/local/anime_tracker_vault.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_merge.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';

import 'anime_ui_support.dart';

final _date = DateTime.utc(2026, 6);

AnimeSubject _subject(int id) => AnimeSubject(subjectId: 'bgm:$id', bangumiId: id, title: '合成番剧 $id', updatedAt: _date);

AnimeFollowRecord _follow(int id) => AnimeFollowRecord(
  subjectId: 'bgm:$id',
  subject: _subject(id),
  status: AnimeFollowStatus.watching,
  updatedAt: _date,
  customGroup: '假期',
);

AnimeWatchProgress _progress(int index, {bool completed = true}) => AnimeWatchProgress(
  subjectId: 'bgm:42',
  episodeId: 'ep:main:$index',
  episodeNumber: index.toDouble(),
  positionMs: 12345,
  durationMs: 90000,
  cutDurationMs: 89999,
  completed: completed,
  sourceId: 'example',
  updatedAt: _date,
);

AnimeTrackingEpisodeState _state(int index, {bool watched = false, bool dropped = false}) => (
  episode: AnimeEpisode(
    subjectId: 'bgm:42',
    episodeId: 'ep:main:$index',
    seasonId: 's1',
    episodeNumber: index.toDouble(),
    bangumiEpisodeId: 35000 + index,
  ),
  watched: watched,
  dropped: dropped,
);

class _Merge extends FakeAnimeWorkspace with AnimeTrackingMerge {
  @override
  FakeAnimeWorkspace get workspace => this;

  int generation = 0;
  bool invalidateOnRead = false;
  bool incognitoOnMeta = false;
  DateTime remoteVersion = _date.add(const Duration(days: 1));
  final follows = [_follow(42), _follow(52)];
  final push = <int>[];
  final episodes = <AnimeEpisode>[];
  final batch = <List<int>>[];
  final remote = [_state(1), _state(2, watched: true), _state(3, dropped: true)];
  final progress = <String, AnimeWatchProgress>{
    for (final index in [1, 2, 3]) 'ep:main:$index': _progress(index, completed: index != 2),
  };

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async =>
      follows.skip(query.offset).take(query.limit).toList();

  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async =>
      follows.where((r) => r.subjectId == subjectId).firstOrNull;

  @override
  Future<void> saveFollow(AnimeFollowRecord record) async {
    follows.removeWhere((r) => r.subjectId == record.subjectId);
    follows.add(record);
  }

  @override
  Future<void> commitTrackingFollow(
    AnimeFollowRecord record, {
    required AnimeFollowRecord? expected,
    required DateTime previewedAt,
    required bool Function() sessionCurrent,
  }) async {
    final current = await loadFollow(record.subjectId);
    if (!sessionCurrent() || expected?.sameRevision(current) != true) throw StateError('本机追番已变化');
    await saveFollow(record);
  }

  @override
  Future<List<AnimeEpisode>> listEpisodes(String subjectId, {String? seasonId}) async => episodes;

  @override
  Future<void> upsertEpisode(AnimeEpisode episode) async {
    episodes.add(episode);
    if (incognitoOnMeta) await saveSettings(const AnimeSettings(incognito: true));
  }

  @override
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId) async => progress[episodeId];

  @override
  Future<Map<String, AnimeWatchProgress?>> loadTrackingProgress(String subjectId, Set<String> episodeIds) async => {
    for (final id in episodeIds)
      if (progress.containsKey(id)) id: progress[id],
  };

  @override
  Future<void> saveProgress(AnimeWatchProgress value) async => progress[value.episodeId] = value;

  @override
  Future<AnimeTrackingPlan> planTracking(
    List<AnimeSyncCollection> local,
    AnimeTrackingStrategy strategy, {
    required AnimeCollectionLayer layer,
  }) async {
    final changes = <AnimeTrackingChange>[];
    final session = generation;
    for (final item in local) {
      final pull = item.subjectId == 42;
      final row = AnimeSyncCollection(
        subjectId: item.subjectId,
        status: AnimeSyncStatus.watched,
        updatedAt: remoteVersion,
        isPrivate: true,
        rate: 8,
        comment: '短评',
        tags: ['校园'],
      );
      changes.add((
        title: _subject(item.subjectId).title,
        local: item,
        remote: row,
        merged: pull ? row : item,
        direction: pull ? AnimeTrackingDirection.pull : AnimeTrackingDirection.push,
      ));
    }
    return (
      changes: changes,
      sessionCurrent: () => generation == session,
      currentCollection: (int id) async {
        if (invalidateOnRead) generation++;
        final row = changes.singleWhere((row) => row.merged.subjectId == id).remote!;
        return AnimeSyncCollection.fromJson({...row.toJson(), 'updatedAt': remoteVersion.toIso8601String()});
      },
      pushPlanned: (int id, AnimeSyncCollection? confirmedReview) async => push.add(id),
      subject: (int id) async => _subject(id),
      pullEpisodes: (int id) async => remote,
      pushEpisodes: (int id, List<int> ids) async => batch.add(ids),
    );
  }

  Future<AnimeTrackingPreview> plan() =>
      previewTracking(AnimeTrackingStrategy.newestFirst, layer: AnimeCollectionLayer.all);

  Future<AnimeTrackingEpisodes> diff() async => (await plan()).episodes(42);
}

/// 使用真实授权、合并与待办引擎，替换 HTTP 和系统凭据库，不发送网络请求。
class _TrackerEngine extends _Merge {
  _TrackerEngine(this.engine);

  final AnimeBangumiSync engine;

  @override
  Future<AnimeTrackingPlan> planTracking(
    List<AnimeSyncCollection> local,
    AnimeTrackingStrategy strategy, {
    required AnimeCollectionLayer layer,
  }) async {
    final session = generation;
    final report = await engine.planCollections(
      local,
      strategy: AnimeCollectionStrategy.values.byName(strategy.name),
      layer: layer,
    );
    final changes = <AnimeTrackingChange>[
      for (final row in report.changes)
        (
          title: _subject(row.merged.subjectId).title,
          local: row.local,
          remote: row.remote,
          merged: row.merged,
          direction: switch (row.decision) {
            AnimeCollectionDecision.keepLocal || AnimeCollectionDecision.localOnly => AnimeTrackingDirection.push,
            AnimeCollectionDecision.takeRemote || AnimeCollectionDecision.remoteOnly => AnimeTrackingDirection.pull,
            AnimeCollectionDecision.unchanged => AnimeTrackingDirection.unchanged,
          },
        ),
    ];
    return (
      changes: changes,
      sessionCurrent: () => generation == session,
      currentCollection: (int id) async =>
          (await engine.pullCollections()).where((row) => row.subjectId == id).firstOrNull,
      pushPlanned: (int id, AnimeSyncCollection? confirmedReview) async {
        await engine.pushPlanned(report, id, confirmedReview: confirmedReview);
      },
      subject: (int id) async => _subject(id),
      pullEpisodes: (int id) async => [
        for (final state in await engine.pullEpisodes(id))
          (
            episode: remote.singleWhere((r) => r.episode.bangumiEpisodeId == state.bangumiEpisodeId).episode,
            watched: state.status == AnimeBangumiEpisodeStatus.watched,
            dropped: state.status == AnimeBangumiEpisodeStatus.dropped,
          ),
      ],
      pushEpisodes: (int id, List<int> ids) async {
        await engine.pushEpisodes(id, ids);
      },
    );
  }
}

void main() => syncMergeTests();

void syncMergeTests() {
  test('T13 关闭我的评价后，真实引擎只更新状态，远端评分、吐槽、标签不变', () async {
    final writes = <Map<String, dynamic>>[];
    const remote = {
      'subject_id': 42,
      'updated_at': '2026-12-23T00:00:00Z',
      'type': 2,
      'private': true,
      'rate': 9,
      'comment': '远端短评',
      'tags': ['校园', '原创'],
    };
    final vault = MemoryAnimeTrackerVault();
    await vault.save(
      const AnimeTrackerTokenRecord(
        username: 'demo',
        nickname: '账号甲',
        accessToken: 'synthetic-demo-token',
        authMode: AnimeTrackerAuthMode.pat,
      ),
    );
    final engine = AnimeBangumiSync(
      vault: vault,
      onBeforeRequest: () => true,
      client: MockClient((request) async {
        http.Response reply(Object data) => http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
        return switch ((request.method, request.url.path)) {
          ('GET', '/v0/users/demo/collections') => reply({
            'data': [remote],
          }),
          ('GET', '/v0/users/demo/collections/42') => reply(remote),
          ('POST', '/v0/users/-/collections/42') => () {
            writes.add(jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>);
            return http.Response('', 204);
          }(),
          _ => fail('意外的追踪请求'),
        };
      }),
    );
    addTearDown(engine.close);
    final tracker = _TrackerEngine(engine);
    tracker.follows
      ..clear()
      ..add(_follow(42).copyWith(score: 5, comment: '本机短评', tags: ['冒险']));
    final preview = await tracker.previewTracking(AnimeTrackingStrategy.localFirst);
    expect(preview.reviewOverwrites, isEmpty);
    expect(preview.changes.single.direction, AnimeTrackingDirection.push);
    expect(writes, isEmpty);
    await preview.apply({42}, (_) {}, () => false);
    expect(writes.single, {
      'type': AnimeFollowStatus.watching.bangumiId,
      'private': true,
      'rate': remote['rate'],
      'comment': remote['comment'],
      'tags': remote['tags'],
    });
    expect(await engine.pendingWrite(), isNull);
  });

  test('追踪正在等待下一次请求窗口时退出，取消限频计时器', () async {
    final vault = MemoryAnimeTrackerVault();
    await vault.save(
      const AnimeTrackerTokenRecord(
        username: 'demo',
        nickname: '账号甲',
        accessToken: 'synthetic-demo-token',
        authMode: AnimeTrackerAuthMode.pat,
      ),
    );
    var sent = 0;
    final engine = AnimeBangumiSync(
      vault: vault,
      onBeforeRequest: () => true,
      client: MockClient((request) async {
        sent++;
        return http.Response('{"data":[]}', 200);
      }),
    );
    addTearDown(engine.close);
    expect(await engine.pullCollections(), isEmpty);
    Timer? timer;
    await runZoned(
      () => expectLater(engine.pullCollections(), throwsA(isA<Exception>())),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          final scheduled = parent.createTimer(zone, duration, callback);
          if (duration <= const Duration(milliseconds: 225)) {
            timer = scheduled;
            scheduleMicrotask(engine.close);
          }
          return scheduled;
        },
      ),
    );
    expect(timer?.isActive, isFalse);
    expect(sent, 1);
  });

  test('Bangumi 合并器接真实追踪引擎，收藏与分集分开提交，回执确认后无待办', () async {
    final sent = <http.Request>[];
    final engine = AnimeBangumiSync(
      vault: MemoryAnimeTrackerVault(),
      onBeforeRequest: () => true,
      client: MockClient((request) async {
        http.Response reply(Object data) => http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
        if (request.method != 'GET') {
          sent.add(request);
          return http.Response('', 204);
        }
        return switch (request.url.path) {
          '/v0/me' => reply({'username': 'demo', 'nickname': '合成账号甲'}),
          '/v0/users/demo/collections' => reply({
            'data': [
              {
                'subject_id': 42,
                'updated_at': '2026-12-23T00:00:00Z',
                'type': 2,
                'private': true,
                'rate': 8,
                'tags': ['校园'],
                'comment': '合成短评',
              },
            ],
          }),
          '/v0/users/demo/collections/52' => http.Response('', 404),
          '/v0/users/-/collections/42/episodes' => reply({
            'data': [
              for (final (id, status) in [(35001, 1), (35002, 2), (35003, 3)])
                {
                  'episode': {'id': id, 'subject_id': 42, 'ep': 1},
                  'type': status,
                },
            ],
          }),
          _ => fail('意外的追踪请求'),
        };
      }),
    );
    addTearDown(engine.close);
    await engine.connectPat('synthetic-demo-token');
    final tracker = _TrackerEngine(engine);
    final preview = await tracker.plan();
    expect(sent, isEmpty);
    await preview.apply({42, 52}, (_) {}, () => false);
    expect((await tracker.loadFollow('bgm:42'))?.comment, '合成短评');
    final after = await tracker.plan();
    expect(after.changes.first.direction, AnimeTrackingDirection.unchanged);
    expect(after.changes.first.remote?.isPrivate, isTrue);
    expect(after.changes.first.local?.isPrivate, isNull);
    expect(sent.single.method, 'POST');
    expect(sent.single.url.path, '/v0/users/-/collections/52');
    expect(jsonDecode(sent.single.body), isNot(contains('ep_status')));
    final episodes = await tracker.diff();
    expect(episodes.push, [35001]);
    expect(episodes.pull, [35002]);
    await episodes.apply();
    expect(tracker.progress['ep:main:2']?.completed, isTrue);
    expect(sent.last.method, 'PATCH');
    expect(sent.last.url.path, '/v0/users/-/collections/42/episodes');
    expect(jsonDecode(sent.last.body), {
      'episode_id': [35001],
      'type': 2,
    });
    expect(await engine.pendingWrite(), isNull);
  });

  test('收藏按授权报告分向写入，拉取保留本机分组', () async {
    final tracker = _Merge();
    final preview = await tracker.plan();
    final done = <int>[];
    await preview.apply({42, 52}, done.add, () => false, confirmedReviewOverwrites: {52});
    expect(done, [1, 2]);
    expect(tracker.push, [52]);
    final local = await tracker.loadFollow('bgm:42');
    expect(local?.status, AnimeFollowStatus.watched);
    expect(local?.score, 8);
    expect(local?.comment, '短评');
    expect(local?.tags, ['校园']);
    expect(local?.customGroup, '假期');
    await expectLater(preview.apply({52}, done.add, () => false), throwsStateError);
    expect(tracker.push, [52]);
  });

  test('本机追番在预览后被更改时中止并拒绝推送', () async {
    final tracker = _Merge();
    final preview = await tracker.plan();
    tracker.follows[1] = _follow(52).copyWith(updatedAt: _date.add(const Duration(days: 2)));
    await expectLater(preview.apply({52}, (_) {}, () => false, confirmedReviewOverwrites: {52}), throwsStateError);
    expect(tracker.push, isEmpty);
  });

  test('拉取收藏前回读远端版本并再次核对授权代次', () async {
    final tracker = _Merge();
    final preview = await tracker.plan();
    tracker.remoteVersion = tracker.remoteVersion.add(const Duration(seconds: 1));
    await expectLater(preview.apply({42}, (_) {}, () => false), throwsStateError);
    final refreshed = await tracker.plan();
    tracker.invalidateOnRead = true;
    await expectLater(refreshed.apply({42}, (_) {}, () => false), throwsStateError);
    expect((await tracker.loadFollow('bgm:42'))?.status, AnimeFollowStatus.watching);
    expect(tracker.push, isEmpty);
  });

  test('分集回读与写入之间启用无痕时不再写历史', () async {
    final tracker = _Merge()..incognitoOnMeta = true;
    final diff = await tracker.diff();
    await expectLater(diff.apply(), throwsStateError);
    expect(tracker.progress['ep:main:2']?.completed, isFalse);
  });

  test('手填收藏无编号不推送，翻页超过 200 部仍包含末条', () async {
    final tracker = _Merge();
    tracker.follows.add(
      AnimeFollowRecord(subjectId: 'local:unbound', status: AnimeFollowStatus.watching, updatedAt: _date),
    );
    tracker.follows.addAll(List.generate(203, (i) => _follow(1000 + i)));
    final preview = await tracker.plan();
    expect(preview.changes.length, 205);
    expect(preview.changes.last.merged.subjectId, 1202);
  });

  test('拉回此前从未播放的分集只记同步时间，不伪造观看时间', () async {
    final tracker = _Merge()..progress.remove('ep:main:2');
    await (await tracker.diff()).apply();
    final saved = tracker.progress['ep:main:2']!;
    expect(saved.completed, isTrue);
    expect(saved.lastPlayedAt, isNull);
    expect(saved.syncedAt, saved.updatedAt);
  });

  test('同步真实分集编号，保留本机播放轴并跳过抛弃', () async {
    final tracker = _Merge();
    final diff = await tracker.diff();
    expect(diff.push, [35001]);
    expect(diff.pull, [35002]);
    await diff.apply();
    expect(tracker.batch.single, [35001]);
    expect(tracker.episodes.single.bangumiEpisodeId, 35002);
    final saved = tracker.progress['ep:main:2']!;
    expect(saved.completed, isTrue);
    expect(saved.positionMs, 12345);
    expect(saved.cutDurationMs, 89999);
    expect(saved.sourceId, 'example');
    expect(saved.syncedAt, saved.updatedAt);
    expect(saved.lastPlayedAt, _date);
    expect(saved.playbackCompleted, isFalse);
    await expectLater(diff.apply(), throwsStateError);
  });

  test('同步超过 100 集自动分批，每批使用真实编号', () async {
    final tracker = _Merge();
    tracker.remote
      ..clear()
      ..addAll(List.generate(101, _state));
    for (var i = 0; i < 101; i++) {
      tracker.progress['ep:main:$i'] = _progress(i);
    }
    await (await tracker.diff()).apply();
    expect(tracker.batch.first, List.generate(100, (i) => 35000 + i));
    expect(tracker.batch.last, [35100]);
  });

  test('预览后远端已改为抛弃或用户开启无痕，停止双向写入', () async {
    final tracker = _Merge();
    final diff = await tracker.diff();
    tracker.remote[0] = _state(1, dropped: true);
    await expectLater(diff.apply(), throwsStateError);
    final next = await tracker.diff();
    await tracker.saveSettings(const AnimeSettings(incognito: true));
    await expectLater(next.apply(), throwsStateError);
    expect(tracker.batch, isEmpty);
    expect(tracker.progress['ep:main:2']!.completed, isFalse);
  });
}
