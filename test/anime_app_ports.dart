import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart' show AnimeKazumiRule, exportRuleForShare;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/local/anime_offline_store.dart';
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/local/anime_tracker_vault.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';

const _subject = {'id': 42, 'name': '合成新番', 'type': 2};
const _image = 'https://images.example.test/scene.jpg';
const _rule = AnimeKazumiRule(
  name: '合成片源',
  baseUrl: 'https://anime.example.test',
  searchUrl: '/search?q=@keyword',
  searchList: '//a',
  chapterRoads: '//section',
  chapterResult: './/a',
  useWebview: false,
);

Future<String> installAnimeAppSource(AnimeUiPorts ports) async {
  final extensions = ports.extensions!;
  final ids = await extensions.importKazumi(
    exportRuleForShare(_rule).link,
    expected: AnimeSourceExpectation.rules([_rule.name], const []),
  );
  final installed = await extensions.installedSources();
  expectSync(installed.single.enabled, isFalse);
  await extensions.setEnabledAll(ids, true, expected: AnimeSourceExpectation.items(installed));
  return ids.single;
}

http.Response _reply(Object body) => http.Response.bytes(utf8.encode(body is String ? body : jsonEncode(body)), 200);

const _collection = {
  'subject_id': 42,
  'subject': _subject,
  'type': 3,
  'rate': 8,
  'comment': '合成短评',
  'tags': ['合成'],
  'private': true,
  'updated_at': '2026-12-23T03:00:00Z',
};
const _video = '\x00\x00\x00\x14ftypisom12345678';

// 假传输只在最后一跳替换 HTTP，搜索、目录、规则引擎、媒体注册与磁盘均走生产实现。
http.Response animeAppResponse(http.Request request) => switch ((request.url.host, request.url.path)) {
  ('next.bgm.tv', '/p1/trending/subjects') || ('api.bgm.tv', '/v0/search/subjects') => _reply({
    'total': 1,
    'data': [_subject],
  }),
  ('next.bgm.tv', '/p1/subjects/42') => _reply({..._subject, 'summary': '合成简介'}),
  ('next.bgm.tv', '/p1/calendar') => _reply({
    '2': [_subject],
  }),
  ('api.trace.moe', '/search') => _reply({
    'result': [
      {
        'anilist': {
          'id': 73,
          'title': {'chinese': '合成新番'},
        },
        'episode': 1,
        'similarity': .99,
      },
    ],
  }),
  ('anime.example.test', '/search') => _reply('<a href="/show/42">合成新番</a>'),
  ('anime.example.test', '/show/42') => _reply('<section><a href="/movie.mp4">第1集</a></section>'),
  ('anime.example.test', '/movie.mp4') => http.Response.bytes(ascii.encode(_video), 200),
  ('api.bgm.tv', '/v0/subjects/42/subjects') => _reply([
    {
      'id': 19,
      'type': 1,
      'name': '原作甲',
      'relation': '原作',
      'tags': ['漫画'],
    },
  ]),
  ('api.bgm.tv', '/v0/episodes') => _reply({
    'total': 1,
    'data': [
      {'id': 4217, 'subject_id': 42, 'ep': 1, 'sort': 1, 'type': 0},
    ],
  }),
  ('api.bgm.tv', '/v0/users/-/collections/42/episodes') when request.method == 'GET' => _reply({
    'total': 1,
    'data': [
      {'episode_id': 4217, 'subject_id': 42, 'type': 0},
    ],
  }),
  ('api.bgm.tv', '/v0/me') => _reply({'username': 'viewer', 'nickname': '账号甲'}),
  ('api.bgm.tv', '/v0/users/viewer/collections') => _reply({
    'total': 1,
    'data': [_collection],
  }),
  ('api.bgm.tv', '/v0/users/viewer/collections/42') => _reply(_collection),
  ('api.bgm.tv', '/v0/users/-/collections/42') when request.method == 'POST' => http.Response('', 204),
  _ => http.Response('', 404),
};

final class _Policy implements NetworkPolicy {
  final denied = <NetworkService>{};

  @override
  bool allows(NetworkService service) => !denied.contains(service);
}

void registerAnimeAppPortsTests() {
  group('组合根端口与同一动漫工作区', () {
    late Directory root;
    late _Policy network;
    late AnimeGatewayWorkspace workspace;
    late AnimeUiPorts ports;
    final requests = <http.Request>[];
    http.Response? Function(http.Request)? customResponse;
    final denied = throwsA(isA<AnimeGatewayException>().having((e) => e.code, '联网门禁', AnimeGatewayError.denied));

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    Future<void> open() async {
      final credentials = MemoryAnimeSyncCredentialVault();
      final keys = MemoryAnimeSyncKeyVault();
      addTearDown(credentials.dispose);
      addTearDown(keys.dispose);
      workspace = await openAnimeGatewayWorkspace(
        root,
        network: network,
        trackerVault: MemoryAnimeTrackerVault(),
        syncCredentialVault: credentials,
        syncKeyVault: keys,
        createClient: () => MockClient((request) async {
          requests.add(request);
          return customResponse?.call(request) ?? animeAppResponse(request);
        }),
      );
      addTearDown(workspace.close);
      ports = bindAnimeGatewayUi(workspace);
    }

    setUp(() async {
      requests.clear();
      customResponse = null;
      root = await Directory.systemTemp.createTemp('anime-app-ports-');
      addTearDown(() => root.delete(recursive: true));
      network = _Policy();
      await open();
    });

    test('十个端口绑定后不预联网，图搜、日历、检索和详情使用同一番剧身份', () async {
      expect([
        ports.browse,
        ports.detail,
        ports.images,
        ports.sources,
        ports.extensions,
        ports.ruleTest,
        ports.downloads,
        ports.tracking,
        ports.webDav,
        ports.defaults,
      ], everyElement(isNotNull));
      expect(requests, isEmpty);
      final match = (await ports.images!.searchByImageUrl(_image)).single;
      expect(match.episodes, [1]);
      expect(requests.single.url.queryParameters['url'], _image);
      final browse = ports.browse!;
      final found = (await browse.searchSubjects(match.title)).items.single;
      expect(found.bangumiId, 42);
      expect(found.displayTitle, match.title);
      expect((await browse.calendar())[2]!.single.subjectId, found.subjectId);
      final detail = await ports.detail!.fetchSubjectDetail(found.bangumiId!);
      expect(detail.subjectId, found.subjectId);
      expect(detail.summary, '合成简介');
      expect(requests.map((r) => r.headers['authorization']), everyElement(isNull));
    });

    test('草稿诊断不授权，导入启用后经路由选集，重启保留下载与偏好且能离线取回', () async {
      final cancel = Completer<void>();
      addTearDown(cancel.complete);
      final show = (await ports.browse!.discover()).items.single;
      final bench = ports.ruleTest!;
      final draft = await bench.testSearch(_rule, show.displayTitle, cancel.future);
      final ref = draft.items.single.sourceRef;
      final chapter = await bench.testChapters(_rule, ref, cancel.future);
      expect(chapter.roads.single.episodes.single.number, 1);
      expect(await ports.extensions!.installedSources(), isEmpty);
      final id = await installAnimeAppSource(ports);
      final source = ports.sources!;
      final hit = await source.searchSources(show.displayTitle, [id]).single;
      expect(hit.status, AnimeSourceStatus.ok);
      expect(hit.value!.items.single.sourceRef, ref);
      final road = (await source.sourceChapters(id, ref, cancel: cancel.future)).roads.single;
      final request = AnimePlayLaunchRequest(subject: show, sourceId: id, sourceRef: ref, road: road);
      await workspace.upsertSubject(show);
      await workspace.upsertEpisode(request.episode);
      final downloads = ports.downloads!;
      final done = downloads.downloadChanges.firstWhere(
        (_) => downloads.downloadTasks.any(
          (row) => row.state == AnimeDownloadState.completed || row.state == AnimeDownloadState.failed,
        ),
      );
      expect(await downloads.enqueueEpisode(request), isTrue);
      await done.timeout(const Duration(seconds: 5));
      final task = downloads.downloadTasks.single;
      expect(task.state, AnimeDownloadState.completed, reason: task.failure?.name);
      expect(downloads.downloadUsedBytes, greaterThanOrEqualTo(_video.length));
      await ports.defaults!.saveDefault(AnimeDefault.playbackSpeed, 1.5);
      await workspace.close();

      network.denied.addAll(NetworkService.values);
      requests.clear();
      await open();
      expect(ports.defaults!.currentDefault(AnimeDefault.playbackSpeed), 1.5);
      final local = ports.downloads!;
      await local.downloadsReady();
      final recovered = local.downloadTasks.single;
      expect(recovered.taskKey, task.taskKey);
      expect(recovered.subject.displayTitle, show.displayTitle);
      final path = (await local.offlinePath(task.taskKey))!;
      expect(await File(path).readAsBytes(), ascii.encode(_video));
      await local.deleteDownload(task.taskKey);
      expect(local.downloadTasks, isEmpty);
      expect(await File(path).exists(), isFalse);
      expect(requests, isEmpty);
    });

    test('重开后点全部继续才按来源和条目摘要合并搜源，恢复原分集，缺少摘要或改版须手选', () async {
      customResponse = (request) => switch (request.url.path) {
        '/show/42' => _reply('<section><a href="/one.mp4">第1集</a><a href="/two.mp4">第2集</a></section>'),
        '/one.mp4' || '/two.mp4' => http.Response.bytes(ascii.encode(_video), 200),
        _ => null,
      };
      final show = (await ports.browse!.discover()).items.single;
      final source = await installAnimeAppSource(ports);
      final hit = await ports.sources!.searchSources(show.displayTitle, [source]).single;
      final ref = hit.value!.items.single.sourceRef;
      final digest = 'sha256:${sha256.convert(utf8.encode(ref))}';
      final cancel = Completer<void>();
      addTearDown(cancel.complete);
      final road = (await ports.sources!.sourceChapters(source, ref, cancel: cancel.future)).roads.single;
      await workspace.upsertSubject(show);
      await workspace.saveSourceBinding(AnimeSourceBinding(
        subjectId: show.subjectId, sourceId: source, sourceSubjectId: digest, updatedAt: show.updatedAt, searchAlias: '合成别名',
      ));
      await ports.downloads!.downloadsReady();
      Future<AnimeOfflineId> stage(int index, String? version) async {
        final request = AnimePlayLaunchRequest(
          subject: show, sourceId: source, sourceRef: ref, road: road, episodeIndex: index,
        );
        await workspace.upsertEpisode(request.episode);
        final id = AnimeOfflineId(
          subjectId: show.subjectId,
          episodeId: request.episodeId,
          sourceId: source,
          roadKey: request.roadKey,
          sourceDigest: version,
        );
        await workspace.offlineStore.stage(id);
        return id;
      }

      final first = await stage(0, digest);
      final second = await stage(1, digest);
      final legacy = await stage(0, null);
      final stale = await stage(1, 'sha256:${'a' * 64}');
      await workspace.close();
      requests.clear();
      await open();
      final downloads = ports.downloads!;
      await downloads.downloadsReady();
      expect(downloads.downloadTasks, hasLength(4));
      expect(downloads.downloadTasks.every((task) => task.needsSource), isTrue);
      await downloads.resumeAll(cancel: Future.value());
      expect(requests, isEmpty);
      network.denied.add(NetworkService.animeDownload);
      await downloads.resumeAll();
      expect(requests, isEmpty);
      network.denied.clear();
      await downloads.resumeAll(cancel: cancel.future);
      await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
      final states = {for (final task in downloads.downloadTasks) task.taskKey: task.state};
      expect(states[first.taskKey], AnimeDownloadState.completed);
      expect(states[second.taskKey], AnimeDownloadState.completed);
      expect(states[legacy.taskKey], AnimeDownloadState.paused);
      expect(states[stale.taskKey], AnimeDownloadState.paused);
      expect(requests.map((r) => r.url.path), unorderedEquals(['/search', '/search', '/show/42', '/one.mp4', '/two.mp4']));
      expect(requests.where((r) => r.url.queryParameters['q'] == '合成别名'), hasLength(1));
      requests.clear();
      expect(await downloads.recoverDownload(legacy.taskKey, cancel: cancel.future), isFalse);
      expect(requests, isEmpty);
      expect(await downloads.recoverDownload(stale.taskKey, cancel: cancel.future), isFalse);
      expect(requests.map((r) => r.url.path), ['/search']);
    });

    test('手动同步按选择拉取和推送，WebDAV 恢复码与追踪授权互不覆盖', () async {
      final tracking = ports.tracking!;
      final dav = ports.webDav!;
      await tracking.connectPat('synthetic-pat');
      expect((await tracking.trackingAccount())!.nickname, '账号甲');
      await dav.saveWebDavConfig(
        endpointUrl: 'https://dav.example.test/files/',
        username: 'backup',
        password: 'synthetic-only',
        allowWeakEtag: false,
        lanConsentOrigin: null,
      );
      final code = await dav.generateWebDavCode();
      expect((await dav.readWebDavProfile()).keyFingerprint, isEmpty);
      await dav.importWebDavCode(code, expectedFingerprint: '');
      final profile = await dav.readWebDavProfile();
      expect(profile.keyFingerprint, isNotEmpty);
      expect(profile.username, 'backup');

      final pull = await tracking.previewTracking(AnimeTrackingStrategy.remoteFirst, layer: AnimeCollectionLayer.all);
      expect(pull.changes.single.direction, AnimeTrackingDirection.pull);
      final done = <int>[];
      await pull.apply({42}, done.add, () => false);
      final follow = (await workspace.listFollows()).single;
      expect(follow.subject!.bangumiId, 42);
      expect(follow.comment, '合成短评');
      expect(follow.status, AnimeFollowStatus.watching);
      await workspace.saveFollow(
        follow.copyWith(status: AnimeFollowStatus.watched, updatedAt: DateTime.utc(2026, 12, 24)),
      );
      final push = await tracking.previewTracking(AnimeTrackingStrategy.localFirst);
      expect(push.changes.single.direction, AnimeTrackingDirection.push);
      await push.apply({42}, done.add, () => false);
      expect(done, [1, 1]);
      final written = requests.singleWhere((r) => r.method == 'POST');
      expect(written.url.path, '/v0/users/-/collections/42');
      expect(jsonDecode(utf8.decode(written.bodyBytes)), containsPair('private', true));
      expect(jsonDecode(utf8.decode(written.bodyBytes)), containsPair('type', 2));
      await tracking.disconnectTracker();
      expect(await tracking.trackingAccount(), isNull);
      expect((await dav.readWebDavProfile()).keyFingerprint, profile.keyFingerprint);
      await dav.forgetWebDavConfig();
      expect(await workspace.syncCredentialVault.read(), isNull);
      expect((await workspace.syncKeyVault.read())!.fingerprint, profile.keyFingerprint);
    });

    test('绑定后撤销各项联网权限，诊断、检索、图搜、授权与同步不发出请求', () async {
      final id = await installAnimeAppSource(ports);
      network.denied.addAll({NetworkService.animeAuto, NetworkService.animeTracker, NetworkService.animeSync});
      expect(ports.browse!.autoBrowseAllowed, isFalse);
      await expectLater(ports.tracking!.connectPat('synthetic-pat'), denied);
      expect(await ports.tracking!.trackingAccount(), isNull);
      expect((await ports.webDav!.readWebDavProfile()).syncAllowed, isFalse);
      final result = await ports.webDav!.syncWebDav() as AnimeWebDavReport;
      expect(result.status, AnimeWebDavStatus.denied);
      expect(requests, isEmpty);
      expect((await ports.browse!.discover()).items.single.bangumiId, 42);
      network.denied.add(NetworkService.animeBrowse);
      final cancel = Completer<void>();
      addTearDown(cancel.complete);
      await expectLater(ports.browse!.discover(refresh: true), denied);
      await expectLater(ports.detail!.fetchSubjectDetail(42), denied);
      await expectLater(ports.images!.searchByImageUrl(_image), denied);
      await expectLater(ports.ruleTest!.testSearch(_rule, '合成新番', cancel.future), denied);
      expect((await ports.sources!.searchSources('合成新番', [id]).single).status, AnimeSourceStatus.denied);
      expect(requests.single.url.path, '/p1/trending/subjects');
    });
  });
}
