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
import 'package:superxd/gateway/anime/anime_bangumi_sync.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/local/anime_tracker_vault.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';

class _Network implements NetworkPolicy {
  NetworkService? blocked;

  @override
  bool allows(NetworkService service) => service != blocked;
}

final _now = DateTime.utc(2026, 12, 23);
final _subject = AnimeSubject(subjectId: 'bgm:42', title: '合成番剧', bangumiId: 42, updatedAt: _now);

AnimeWatchProgress _progress(int number, {bool completed = true, String? seasonId}) => AnimeWatchProgress(
  subjectId: _subject.subjectId,
  seasonId: seasonId,
  subject: _subject,
  episodeId: 'ep:main:$number',
  episodeNumber: number.toDouble(),
  durationMs: 120000,
  positionMs: completed ? 119999 : 12000,
  completed: completed,
  updatedAt: _now,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AnimeGatewayWorkspace workspace;
  late AnimeAutoTrackingPort binding;
  late Future<AnimeAutoTrackingPort> Function() secondEntry;
  late _Network policy;
  late List<http.Request> requests;
  late bool failWrite;
  late bool blockAfterRead;
  late bool hasRemoteReview;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('anime-tracking-');
    addTearDown(() => root.delete(recursive: true));
    requests = [];
    policy = _Network();
    failWrite = blockAfterRead = false;
    hasRemoteReview = false;
    final vault = MemoryAnimeTrackerVault();
    http.Client createClient() => MockClient((request) async {
      requests.add(request);
      http.Response reply(Object data) => http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
      if (request.method == 'PUT') return http.Response('', failWrite ? 500 : 204);
      if (request.method == 'POST') return http.Response('', failWrite ? 500 : 204);
      final collection = {
        'subject_id': 42,
        'subject': {'id': 42, 'name_cn': '合成番剧'},
        'updated_at': _now.toIso8601String(),
        'type': 3,
        'private': true,
        'rate': hasRemoteReview ? 9 : 0,
        'tags': <String>[if (hasRemoteReview) '校园'],
        'comment': hasRemoteReview ? '合成评价' : '',
      };
      if (request.url.path.endsWith('/42/episodes') && blockAfterRead) policy.blocked = NetworkService.animeAuto;
      return switch (request.url.path) {
        '/v0/me' => reply({
          'username': request.headers['Authorization'] == 'Bearer synthetic-other' ? 'other' : 'demo',
        }),
        '/v0/users/demo/collections' => reply({
          'data': [collection],
        }),
        '/v0/users/demo/collections/42' => reply(collection),
        '/p1/subjects/42' => reply(collection['subject']!),
        '/p1/subjects/52' || '/p1/subjects/54' => reply({
          'id': int.parse(request.url.pathSegments.last),
          'name': '合成名称',
          'name_cn': '合成译名',
          'air_time': '20:30',
          'images': {'medium': 'https://images.example.test/cover.jpg'},
        }),
        '/p1/subjects/53' => reply({'id': 99}),
        '/v0/episodes' => reply({
          'data': [
            for (final (id, ep) in [(45001, 1), (45002, 2), (45003, 2), (45004, 3)])
              {'id': id, 'subject_id': 42, 'ep': ep, 'type': 0},
          ],
        }),
        '/v0/users/-/collections/42/episodes' => reply({
          'data': [
            for (final (id, status) in [(45001, 1), (45002, 0), (45003, 3), (45004, 2)])
              {'episode_id': id, 'subject_id': 42, 'type': status},
          ],
        }),
        _ => fail('意外的请求'),
      };
    });
    Future<AnimeGatewayWorkspace> open() async {
      final handle = await openAnimeGatewayWorkspace(
        root,
        network: policy,
        trackerVault: vault,
        createClient: createClient,
      );
      addTearDown(handle.close);
      return handle;
    }

    secondEntry = () async => bindAnimeGatewayUi(await open()).tracking! as AnimeAutoTrackingPort;
    workspace = await open();
    binding = bindAnimeGatewayUi(workspace).tracking! as AnimeAutoTrackingPort;
    await workspace.saveProgress(_progress(1));
    await binding.connectPat('synthetic-demo');
    expect((await binding.trackingAccount())?.username, 'demo');
    expect(binding.autoPushEnabled, isFalse);
    requests.clear();
  });

  test('第二入口换号后，旧页面不能预览、解绑或更改新账号的完播开关', () async {
    final other = await secondEntry();
    await other.connectPat('synthetic-other');
    expect((await other.trackingAccount())!.username, 'other');
    await other.setAutoPush(true, username: 'other');
    final before = requests.length;
    await expectLater(binding.previewTracking(AnimeTrackingStrategy.localFirst), throwsStateError);
    await expectLater(binding.disconnectTracker(), throwsStateError);
    await expectLater(binding.setAutoPush(false, username: 'demo'), throwsStateError);
    expect(requests.length, before);
    expect((await other.trackingAccount())!.username, 'other');
    expect(other.autoPushEnabled, isTrue);
  });

  test('联合追踪只在用户明确选择时生效，官方账号核对失败保留原授权', () async {
    expect((await binding.trackingAccount())!.linkedFromShared, isFalse);
    await expectLater(
      binding.connectPat('synthetic-other', linkedFromShared: true, expectedUsername: 'demo'),
      throwsA(isA<Exception>()),
    );
    expect((await binding.trackingAccount())!.username, 'demo');
    await binding.connectPat('synthetic-other', linkedFromShared: true, expectedUsername: 'other');
    expect((await binding.trackingAccount())!.linkedFromShared, isTrue);
    expect((await workspace.trackerVault.read())!.linkedFromShared, isTrue);
    expect(requests.map((r) => r.url.host), ['api.bgm.tv', 'api.bgm.tv']);
    await binding.disconnectTracker();
    expect(await binding.trackingAccount(), isNull);
  });

  Future<void> saveWatched() => workspace.saveFollow(AnimeFollowRecord(
    subjectId: _subject.subjectId,
    subject: _subject,
    status: AnimeFollowStatus.watched,
    updatedAt: _now.add(const Duration(days: 1)),
  ));

  test('两入口同刻改过状态或评价，旧预览不得覆盖本机或推送旧值', () async {
    hasRemoteReview = true;
    await saveWatched();
    final pull = await binding.previewTracking(AnimeTrackingStrategy.remoteFirst);
    final push = await binding.previewTracking(AnimeTrackingStrategy.localFirst);
    final before = (await workspace.loadFollow(_subject.subjectId))!;
    await workspace.saveFollow(before.copyWith(comment: '另一入口'));
    await expectLater(pull.apply({42}, (_) {}, () => false), throwsStateError);
    await expectLater(push.apply({42}, (_) {}, () => false), throwsStateError);
    expect(requests.where((r) => r.method != 'GET'), isEmpty);
    final latest = (await workspace.loadFollow(_subject.subjectId))!;
    expect(latest.comment, '另一入口');
    final fresh = await binding.previewTracking(AnimeTrackingStrategy.remoteFirst);
    await fresh.apply({42}, (_) {}, () => false);
    final saved = (await workspace.loadFollow(_subject.subjectId))!;
    expect(saved.updatedAt.isAfter(latest.updatedAt), isTrue);
    expect(saved.comment, '另一入口');
    expect(saved.status, AnimeFollowStatus.watching);
  });

  test('分层拉取保留删除水位，只有重新预览并选中后可恢复已删追番', () async {
    final preview = await binding.previewTracking(AnimeTrackingStrategy.remoteFirst);
    await workspace.saveFollow(AnimeFollowRecord(
      subjectId: _subject.subjectId,
      subject: _subject,
      status: AnimeFollowStatus.wish,
      updatedAt: DateTime.utc(2026),
    ));
    await workspace.deleteFollow(_subject.subjectId);
    await expectLater(preview.apply({42}, (_) {}, () => false), throwsStateError);
    expect(await workspace.loadFollow(_subject.subjectId), isNull);
    final fresh = await binding.previewTracking(AnimeTrackingStrategy.remoteFirst);
    await fresh.apply({42}, (_) {}, () => false);
    expect((await workspace.loadFollow(_subject.subjectId))?.status, AnimeFollowStatus.watching);
    expect((await workspace.readSyncState()).snapshot.tombstones, isEmpty);
  });

  test('默认推送状态时空评价不能覆盖 Bangumi 已有评分、吐槽及标签', () async {
    hasRemoteReview = true;
    await saveWatched();
    final plan = await binding.previewTracking(AnimeTrackingStrategy.newestFirst);
    expect(plan.reviewOverwrites, isEmpty);
    await plan.apply({42}, (_) {}, () => false);
    final write = requests.singleWhere((r) => r.method == 'POST');
    expect(jsonDecode(utf8.decode(write.bodyBytes)), {
      'type': 2, 'rate': 9, 'comment': '合成评价', 'tags': ['校园'], 'private': true,
    });
  });

  test('待办重试仍需确认覆盖远端非空评价', () async {
    hasRemoteReview = failWrite = true;
    await saveWatched();
    final plan = await binding.previewTracking(AnimeTrackingStrategy.localFirst, layer: AnimeCollectionLayer.review);
    await expectLater(plan.apply({42}, (_) {}, () => false, confirmedReviewOverwrites: {42}), throwsA(isA<Exception>()));
    final pending = (await binding.trackingAccount())!.pending!;
    expect(pending.overwritesReview, isTrue);
    failWrite = false;
    await expectLater(pending.retry(), throwsA(isA<AnimeBangumiWriteConflict>()));
    expect(requests.where((r) => r.method == 'POST'), hasLength(1));
    await pending.retry(confirmReviewOverwrite: true);
    expect(requests.where((r) => r.method == 'POST'), hasLength(2));
    expect((await binding.trackingAccount())!.pending, isNull);
  });

  test('只同步状态忽略两端的评价差异，拉取评价时保持本机追番状态', () async {
    hasRemoteReview = true;
    final add = await binding.previewTracking(AnimeTrackingStrategy.remoteFirst);
    await add.apply({42}, (_) {}, () => false);
    expect((await workspace.loadFollow('bgm:42'))!.score, 0);
    final same = await binding.previewTracking(AnimeTrackingStrategy.localFirst);
    expect(same.changes.single.direction, AnimeTrackingDirection.unchanged);
    await saveWatched();
    final reviews = await binding.previewTracking(AnimeTrackingStrategy.remoteFirst, layer: AnimeCollectionLayer.review);
    await reviews.apply({42}, (_) {}, () => false);
    final saved = (await workspace.loadFollow('bgm:42'))!;
    expect(saved.score, 9);
    expect(saved.status, AnimeFollowStatus.watched);
    expect(requests.where((r) => r.method != 'GET'), isEmpty);
  });

  for (final layer in [AnimeCollectionLayer.review, AnimeCollectionLayer.all]) {
    test('按 $layer 覆盖远端非空评价须确认对应条目，确认前零写入', () async {
      hasRemoteReview = true;
      await saveWatched();
      final plan = await binding.previewTracking(AnimeTrackingStrategy.localFirst, layer: layer);
      expect(plan.reviewOverwrites, {42});
      await expectLater(plan.apply({42}, (_) {}, () => false), throwsStateError);
      await expectLater(
        plan.apply({42}, (_) {}, () => false, confirmedReviewOverwrites: {52}),
        throwsStateError,
      );
      expect(requests.where((r) => r.method != 'GET'), isEmpty);
      await plan.apply({42}, (_) {}, () => false, confirmedReviewOverwrites: {42});
      final write = requests.singleWhere((r) => r.method == 'POST');
      expect(jsonDecode(utf8.decode(write.bodyBytes)), {
        'type': layer == AnimeCollectionLayer.review ? 3 : 2,
        'rate': 0, 'comment': '', 'tags': <String>[], 'private': true,
      });
    });
  }

  test('换机后批次仅补占位，单条编号不符不覆盖，游标继续补仅有历史的番剧', () async {
    final before = await workspace.readSyncState();
    await workspace.commitSyncState(before, AnimeSyncSnapshot(
      collections: [
        for (final id in [42, 52, 53]) AnimeSyncCollection(subjectId: id, status: AnimeSyncStatus.wish, updatedAt: _now),
      ],
      progress: [
        AnimeSyncProgress(subjectId: 'bgm:54', episodeId: 'ep:1', positionMs: 100, durationMs: 200, updatedAt: _now),
      ],
    ));
    final detail = bindAnimeGatewayUi(workspace).detail!;
    expect((await workspace.loadFollow('bgm:52'))!.subject!.title, 'bgm:52');
    final first = await detail.hydrateMissingSubjects(limit: 2);
    expect(first.updated, 1);
    expect(first.failed, ['bgm:53']);
    expect(first.nextCursor, 'bgm:53');
    final restored = (await workspace.loadFollow('bgm:52'))!.subject!;
    expect(restored.displayTitle, '合成译名');
    expect(restored.airTime, '20:30');
    expect(restored.coverMediumUrl, 'https://images.example.test/cover.jpg');
    final last = await detail.hydrateMissingSubjects(after: first.nextCursor!);
    expect(last.updated, 1);
    expect(last.nextCursor, isNull);
    expect((await workspace.loadProgress('bgm:54', 'ep:1'))!.subject!.displayTitle, '合成译名');
    expect((await workspace.loadFollow('bgm:42'))!.subject!.title, _subject.title);
    expect((await workspace.loadFollow('bgm:53'))!.subject!.title, 'bgm:53');
    expect(requests.length, 3);
    expect(requests.every((r) => !r.headers.containsKey('Authorization')), isTrue);
    await workspace.deleteFollow('bgm:53');
    expect((await detail.hydrateMissingSubjects()).updated, 0);
    expect(requests.length, 3);
  });

  test('批量补齐命中详情缓存前已取消，或失去浏览许可，不落库', () async {
    final detail = bindAnimeGatewayUi(workspace).detail!;
    await detail.fetchSubjectDetail(52);
    await workspace.commitSyncState(await workspace.readSyncState(), AnimeSyncSnapshot(
      collections: [AnimeSyncCollection(subjectId: 52, status: AnimeSyncStatus.wish, updatedAt: _now)],
    ));
    await expectLater(
      detail.hydrateMissingSubjects(cancel: Future<void>.value()),
      throwsA(isA<AnimeCatalogFailure>().having((e) => e.code, 'code', AnimeGatewayError.cancelled)),
    );
    policy.blocked = NetworkService.animeBrowse;
    await expectLater(
      detail.hydrateMissingSubjects(),
      throwsA(isA<AnimeCatalogFailure>().having((e) => e.code, 'code', AnimeGatewayError.denied)),
    );
    expect((await workspace.loadSubject('bgm:52'))!.title, 'bgm:52');
    expect(requests.length, 1);
  });

  test('待审规则按轨道与版本精确忽略，不授权也不误删同名屏蔽词墓碑', () async {
    AnimePendingRule rule(String kind, [String version = '1']) =>
        AnimePendingRule(ruleId: 'example', name: '合成条目', kind: kind, version: version, updatedAt: _now);
    await workspace.commitSyncState(await workspace.readSyncState(), AnimeSyncSnapshot(
      pendingRules: [rule('kazumiJson'), rule('sxdAnime')],
      shields: [AnimeSyncShield(ruleId: 'example', deleted: true, updatedAt: _now)],
    ));
    final dav = bindAnimeGatewayUi(workspace).webDav!;
    final page = await dav.listPendingRestoredRules(limit: 1);
    expect(page.single.kind, 'kazumiJson');
    expect((await dav.listPendingRestoredRules(offset: 1)).single.kind, 'sxdAnime');
    await expectLater(dav.dismissPendingRestoredRule(rule('kazumiJson', '2')), throwsStateError);
    await dav.dismissPendingRestoredRule(page.single);
    expect((await workspace.listPendingRestoredRules()).single.kind, 'sxdAnime');
    expect((await workspace.readSyncState()).snapshot.shields.single.deleted, isTrue);
    expect(await workspace.listInstalledRules(), isEmpty);
    expect(requests, isEmpty);
  });

  test('换号排在解绑之前时，取到授权锁后再次核对原界面的代次', () async {
    final other = await secondEntry();
    final switching = other.connectPat('synthetic-other');
    final disconnect = expectLater(binding.disconnectTracker(), throwsA(isA<Exception>()));
    await switching;
    await disconnect;
    expect((await other.trackingAccount())!.username, 'other');
  });

  test('明确季号冲突时终止完播回写，不用同号分集猜测季归属', () async {
    await binding.setAutoPush(true, username: 'demo');
    final progress = _progress(1, seasonId: 's2');
    await workspace.saveProgress(progress);
    await workspace.upsertEpisode(const AnimeEpisode(
      subjectId: 'bgm:42', episodeId: 'ep:main:1', seasonId: 's1', bangumiEpisodeId: 45001,
    ));
    await binding.autoPush(progress);
    expect(requests, isEmpty);
    final plan = await binding.previewTracking(AnimeTrackingStrategy.newestFirst);
    await expectLater(plan.episodes(42), throwsStateError);
    expect(requests.where((r) => r.method != 'GET'), isEmpty);
  });

  test('完播回写默认关闭，受自动、追踪和无痕开关限制，只写真实分集编号', () async {
    await binding.autoPush(_progress(1));
    await binding.setAutoPush(true, username: 'demo');
    expect((await workspace.trackerVault.read())?.autoPush, isTrue);
    await binding.autoPush(_progress(1, completed: false));
    for (final service in [NetworkService.animeAuto, NetworkService.animeTracker]) {
      policy.blocked = service;
      await binding.autoPush(_progress(1));
    }
    policy.blocked = null;
    await workspace.saveSettings(const AnimeSettings(incognito: true));
    await binding.autoPush(_progress(1));
    expect(requests, isEmpty);
    await workspace.saveSettings(const AnimeSettings());
    await workspace.saveProgress(_progress(2));
    await binding.autoPush(_progress(2));
    expect(requests.single.url.path, '/v0/episodes', reason: '同类同号多集无法唯一对齐');
    await binding.autoPush(_progress(1));
    final sent = requests.where((row) => row.method == 'PUT').single;
    expect(sent.url.path, '/v0/users/-/collections/-/episodes/45001');
    expect(jsonDecode(sent.body), {'type': 2});
    expect((await binding.trackingAccount())?.pending, isNull);
    await binding.disconnectTracker();
    await binding.connectPat('another-synthetic-token');
    await binding.trackingAccount();
    expect(binding.autoPushEnabled, isFalse);
  });

  test('回写中途撤回自动联网，读取后不再发送写请求', () async {
    blockAfterRead = true;
    await binding.setAutoPush(true, username: 'demo');
    await binding.autoPush(_progress(1));
    expect(requests.map((row) => row.url.path), ['/v0/episodes', '/v0/users/-/collections/42/episodes']);
    expect((await workspace.loadProgress('bgm:42', 'ep:main:1'))!.completed, isTrue);
    expect((await binding.trackingAccount())!.pending, isNull);
  });

  test('回执异常保留意向，旧弹窗不能重试或删除后续意向', () async {
    failWrite = true;
    await binding.setAutoPush(true, username: 'demo');
    await binding.autoPush(_progress(1));
    final old = (await binding.trackingAccount())!.pending!;
    expect(old.episodeIds, [45001]);
    await old.discard();
    await binding.autoPush(_progress(1));
    final before = requests.length;
    final conflict = throwsA(isA<AnimeBangumiWriteConflict>());
    await expectLater(old.retry(), conflict);
    await expectLater(old.discard(), conflict);
    expect(requests.length, before);
    failWrite = false;
    await (await binding.trackingAccount())!.pending!.retry();
    expect((await binding.trackingAccount())!.pending, isNull);
  });

  test('收藏报告按原始授权拉取，分集按真实编号区分推送与拉取', () async {
    final plan = await binding.previewTracking(AnimeTrackingStrategy.remoteFirst);
    expect(plan.changes.single.title, '合成番剧');
    expect(plan.changes.single.direction, AnimeTrackingDirection.pull);
    final episodes = await plan.episodes(42);
    expect(episodes.push, [45001]);
    expect(episodes.pull, [45004]);
    await plan.apply({42}, (_) {}, () => false);
    expect((await workspace.loadFollow('bgm:42'))!.status, AnimeFollowStatus.watching);
    await binding.disconnectTracker();
    await expectLater(episodes.apply(), throwsStateError);
    expect(requests.where((row) => row.method != 'GET'), isEmpty);
  });

  test('分集删除墓碑阻止待拉回的已看，旧预览不得虚报完成', () async {
    final plan = await binding.previewTracking(AnimeTrackingStrategy.remoteFirst);
    final old = await plan.episodes(42);
    expect(old.pull, [45004]);
    await workspace.saveProgress(_progress(3));
    await workspace.deleteHistory(_subject.subjectId, 'ep:main:3');
    await expectLater(old.apply(), throwsStateError);
    final fresh = await plan.episodes(42);
    expect(fresh.pull, isEmpty);
    expect(fresh.push, [45001]);
    expect(await workspace.loadProgress(_subject.subjectId, 'ep:main:3'), isNull);
  });
}
