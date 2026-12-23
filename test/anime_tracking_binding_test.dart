import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_bangumi_sync.dart';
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

AnimeWatchProgress _progress(int number, {bool completed = true}) => AnimeWatchProgress(
  subjectId: _subject.subjectId,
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

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('anime-tracking-');
    addTearDown(() => root.delete(recursive: true));
    requests = [];
    policy = _Network();
    failWrite = blockAfterRead = false;
    final vault = MemoryAnimeTrackerVault();
    http.Client createClient() => MockClient((request) async {
      requests.add(request);
      http.Response reply(Object data) => http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
      if (request.method == 'PUT') return http.Response('', failWrite ? 500 : 204);
      final collection = {
        'subject_id': 42,
        'subject': {'id': 42, 'name_cn': '合成番剧'},
        'updated_at': _now.toIso8601String(),
        'type': 3,
        'private': true,
        'rate': 0,
        'tags': <String>[],
        'comment': '',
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

  test('换号排在解绑之前时，取到授权锁后再次核对原界面的代次', () async {
    final other = await secondEntry();
    final switching = other.connectPat('synthetic-other');
    final disconnect = expectLater(binding.disconnectTracker(), throwsA(isA<Exception>()));
    await switching;
    await disconnect;
    expect((await other.trackingAccount())!.username, 'other');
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
}
