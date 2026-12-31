import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart' as cryptography;
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_player.dart';
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_subtitle_parser.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_download_queue.dart';
import 'package:superxd/gateway/anime/anime_extension_service.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/local/anime_offline_store.dart';
import 'package:superxd/local/anime_plugin_package.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_playback_session.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

import 'anime_extension_router_test.dart' show animeManifest, installAnimeExample;
import 'anime_player_flow.dart' show FlowEngine;

const _origin = 'https://source.example.test';
const _video = '\x00\x00\x00\x14ftypisom12345678';
final _subject = AnimeSubject(subjectId: 'bgm:123', title: '合成动画', updatedAt: DateTime.utc(2026));

final class _Policy implements NetworkPolicy {
  final denied = <NetworkService>{};

  @override
  bool allows(NetworkService service) => !denied.contains(service);
}

final class _Resolver implements AnimeSourceVerificationPort {
  final requests = <AnimeMediaResolveRequest>[];
  final verified = <Uri>[];
  AnimeMediaCandidate? candidate;

  @override
  Future<AnimeSourceVerification?> verifySource(Uri url, {String? sessionId, void Function()? onBackground}) async {
    verified.add(url);
    return const AnimeSourceVerification(cookie: 'demo=verified', userAgent: 'browser/1');
  }

  @override
  bool get isSupported => true;

  @override
  Future<AnimeMediaResolveOutcome> resolve(AnimeMediaResolveRequest request) async {
    requests.add(request);
    return AnimeMediaResolveOutcome(
      status: AnimeMediaResolveStatus.found,
      elapsedMs: 1,
      candidates: [
        candidate ??
            AnimeMediaCandidate(
              url: Uri.parse('$_origin/play/resolved.mp4'),
              format: AnimeMediaFormat.mp4,
              httpMethod: 'GET',
              discoveredBy: 'dom',
            ),
      ],
    );
  }

  @override
  Future<void> cancel(String sessionId) async => requests.removeWhere((item) => item.sessionId == sessionId);
}

final class _Loopback extends HttpOverrides {}

Future<http.Response> _read(Uri uri) async {
  expect(uri.host, '127.0.0.1');
  expect(uri.query, isEmpty);
  final client = IOClient(
    HttpOverrides.runWithHttpOverrides<HttpClient>(HttpClient.new, _Loopback())..findProxy = (_) => 'DIRECT',
  );
  const deadline = Duration(seconds: 4);
  try {
    final response = await client.send(http.Request('GET', uri)..followRedirects = false).timeout(deadline);
    return await http.Response.fromStream(response).timeout(deadline);
  } finally {
    client.close();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late AnimeGatewayWorkspace workspace;
  late Directory root;
  late AnimeSourcesBinding sources;
  late _Policy policy;
  late _Resolver resolver;
  late Completer<void> stop;
  late cryptography.SimpleKeyPair signer;
  var duplicatedTitle = false;
  var replacedTitle = false;
  final queries = <String>[];
  var unavailableSubtitle = false;
  final sent = <String>[];
  final sentHeaders = <Map<String, String>>[];
  final denied = throwsA(isA<AnimeGatewayException>().having((error) => error.code, 'code', AnimeGatewayError.denied));

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    signer = await cryptography.Ed25519().newKeyPair();
  });

  Future<void> open() async {
    workspace = await openAnimeGatewayWorkspace(
      root,
      network: policy,
      mediaResolver: resolver,
      appBuild: 1,
      envelopeVerifier: AnimeEd25519Verifier({'official': base64UrlNoPad((await signer.extractPublicKey()).bytes)})
          .call,
      createClient: () => MockClient((request) async {
        final path = request.url.path;
        sent.add(path);
        sentHeaders.add(request.headers);
        if (path == '/main/show' && replacedTitle) return http.Response('', 404);
        if (path == '/waf/search' && request.headers['cookie'] != 'demo=verified') {
          return http.Response('<html><title>Just a moment</title></html>', 403);
        }
        if (request.url.queryParameters['q'] case final query?) queries.add(query);
        if (path == '/lmm/search') {
          return http.Response.bytes(utf8.encode('<title>搜索验证</title>'), 429, headers: {'retry-after': '9'});
        }
        if (path == '/limited/search') return http.Response('', 429, headers: {'retry-after': '36'});
        if (path == '/failed/search') return http.Response('', 503);
        if (path == '/timeout/search') throw TimeoutException('合成超时');
        if (path == '/play/subtitle.srt' && unavailableSubtitle) return http.Response('', 503);
        if (path == '/play/redirect.mp4') {
          return http.Response('', 302, headers: {'location': '/private/outside.mp4'});
        }
        final body = switch (path) {
          '/versions/search' => '<a href="/versions/a">合成动画</a><a href="/versions/b">合成动画</a>',
          '/versions/a' || '/versions/b' => '<section><a href="$path.mp4">第1集</a></section>',
          '/versions/a.mp4' || '/versions/b.mp4' => '$_video$path',
          '/other/search' => '<a href="/other/show">合成动画 第二季</a>',
          '/verify/search' => '<div>请验证</div>',
          '/main/search' when replacedTitle => '<a href="/backup/show">合成动画</a>',
          '/mix/show' => '<section><a href="/play/1.mp4">第1集</a><a href="/play/2.mp4">第2集</a>'
              '<a href="/play/page">第3集</a></section>',
          '/main/search' when duplicatedTitle => '<a href="/other/show">合成动画</a><a href="/main/show">合成动画</a>',
          '/duplicate/show' || '/similar/show' =>
            '<section><a href="/play/show-1.mp4">第1集</a><a href="/play/b.mp4">第1集</a>'
            '<a href="/play/c.mp4">SP</a><a href="/play/d.mp4"></a></section>',
          '/main/show' => '<section><a href="/play/main.mp4">第1集</a></section>',
          '/hls/show' => '<section><a href="/play/index.m3u8">第1集</a></section>',
          '/play/index.m3u8' => '#EXTM3U\n#EXTINF:5,\nfirst.ts\n#EXT-X-ENDLIST\n',
          '/play/without-extension' => '#EXTM3U\n#EXTINF:5,\nfirst.ts\n#EXT-X-ENDLIST\n',
          '/play/show-1.mp4' => _video,
          '/play/comments.json' => '[{"timeSec":1.2,"text":"离线弹幕"}]',
          '/play/subtitle.srt' => '1\n00:00:01,000 --> 00:00:03,000\n离线字幕\n',
          '/web/show' => '<section><a href="/play/page">第1集</a></section>',
          '/waf/show' => '<section><a href="/play/page">第1集</a></section>',
          '/play/search' => '<a href="/play/show">合成动画</a>',
          '/play/show' => '<section><a href="/play/page">第1集</a></section>',
          '/backup/show' => '<section><a href="/play/sp.mp4">SP1</a><a href="/play/backup.mp4">第1集</a></section>',
          _ when path.endsWith('/search') => '<a href="/${request.url.pathSegments.first}/show">合成动画</a>',
          _ => 'video',
        };
        return http.Response.bytes(utf8.encode(body), 200);
      }),
    );
    addTearDown(workspace.close);
    sources = AnimeSourcesBinding(workspace);
  }

  setUp(() async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    root = await Directory.systemTemp.createTemp('anime-sources-');
    addTearDown(() => root.delete(recursive: true));
    policy = _Policy();
    resolver = _Resolver();
    duplicatedTitle = false;
    replacedTitle = false;
    queries.clear();
    unavailableSubtitle = false;
    sent.clear();
    sentHeaders.clear();
    await open();
    stop = Completer<void>();
    addTearDown(stop.complete);
  });

  Future<String> enable(String name, {String version = '1'}) async {
    final id = (await workspace.extensions.importKazumi(
      jsonEncode({
        'api': '10',
        'name': name,
        'version': version,
        'baseURL': _origin,
        'searchURL': '/$name/search?q=@keyword',
        'searchList': '//a',
        'chapterRoads': '//section',
        'chapterResult': './/a',
        'useWebview': name == 'web' || name == 'mix' || name == 'waf',
        if (name == 'verify')
          'antiCrawlerConfig': {'enabled': true, 'captchaType': 3, 'captchaDetectType': 2, 'captchaDetectValue': '请验证'},
      }),
    )).single;
    expect((await workspace.extensions.requireEnabled(id)).id, id);
    return id;
  }

  Future<AnimePlayLaunchRequest> select(String id, {String? query}) async {
    final hit = await sources.searchSources(query ?? _subject.title, [id]).single;
    expect(hit.status, AnimeSourceStatus.ok);
    final ref = hit.value!.items.single.sourceRef;
    final chapters = await sources.sourceChapters(id, ref, cancel: stop.future);
    return AnimePlayLaunchRequest(subject: _subject, sourceId: id, sourceRef: ref, road: chapters.roads.single);
  }

  Future<AnimePlayerMedia> play(AnimePlayerArgs args) async {
    final media = await args.current!.resolve(args.episode, stop.future);
    addTearDown(media.release);
    return media;
  }

  AnimeWatchProgress progress(AnimePlayerArgs args) => AnimeWatchProgress(
    subject: args.subject,
    subjectId: args.subject.subjectId,
    episodeId: args.episode.episodeId,
    sourceId: args.current!.sourceId,
    sourceDigest: args.current!.sourceDigest,
    roadKey: args.current!.roadKey,
    positionMs: 17000,
    durationMs: 90000,
    updatedAt: DateTime.now().toUtc(),
  );

  test('续播直接恢复公开条目，旧版仅有摘要时按原词重搜，同名换序不串条目', () async {
    final id = await enable('main');
    final args = await sources.playerArgs(await select(id));
    await (await play(args)).release();
    expect(await workspace.listSourceBindings(_subject.subjectId), isEmpty);
    await args.current!.onFirstFrame!();
    await workspace.saveProgress(progress(args));
    final saved = (await workspace.listHistory()).single;
    final record = (await workspace.listSourceBindings(_subject.subjectId)).single;
    expect(record.sourceSubjectId, matches(RegExp(r'^sha256:[a-f0-9]{64}$')));
    expect(record.sourceRef, '$_origin/main/show');
    duplicatedTitle = true;
    sent.clear();
    final resume = await AnimeSourcesBinding(workspace)
        .playerArgs(AnimePlayLaunchRequest(subject: saved.subject!, sourceId: saved.sourceId, progress: saved));
    expect(resume.episode.episodeId, args.episode.episodeId);
    expect(resume.start, const Duration(seconds: 17));
    expect((await _read((await play(resume)).url)).body, 'video');
    expect(sent, ['/main/show', '/play/main.mp4']);
    await workspace.saveSourceBinding(AnimeSourceBinding.fromJson(record.toJson()..remove('sourceRef')));
    sent.clear();
    final legacy = await sources.playerArgs(
      AnimePlayLaunchRequest(subject: saved.subject!, sourceId: saved.sourceId, progress: saved),
    );
    expect(legacy.episode.episodeId, args.episode.episodeId);
    expect(legacy.start, const Duration(seconds: 17));
    expect(sent, ['/main/search', '/main/show']);
  });

  test('只在首帧确认后保存该番该源的改词，续看命中原摘要，原条目消失须重选', () async {
    final id = await enable('main');
    final args = await sources.playerArgs(await select(id, query: '合成别名'));
    final request = AnimePlayLaunchRequest(subject: _subject, sourceId: id, progress: progress(args));
    final other = await sources.playerArgs(await select(await enable('backup')));
    expect(await workspace.listSourceBindings(_subject.subjectId), isEmpty);
    await expectLater(sources.playerArgs(request), throwsStateError);
    await args.current!.onFirstFrame!();
    final record = (await workspace.listSourceBindings(_subject.subjectId)).single;
    expect(record.searchAlias, '合成别名');
    expect(record.sourceSubjectId, args.current!.sourceDigest);
    final legacy = record.toJson()..remove('searchAlias');
    expect(AnimeSourceBinding.fromJson(legacy).searchAlias, isEmpty);
    final reopened = AnimeSourcesBinding(workspace);
    expect((await reopened.playerArgs(request)).episode.episodeId, args.episode.episodeId);
    expect(queries, ['合成别名', _subject.title]);
    replacedTitle = true;
    sent.clear();
    await expectLater(reopened.playerArgs(request), throwsStateError);
    final alternative = await reopened.alternatives(other).single;
    expect(alternative.hit.status, AnimeSourceStatus.reselect);
    expect(alternative.sources, isEmpty);
    expect(sent, ['/main/show', '/main/search', '/main/search']);
    expect(queries.last, '合成别名');
    await (await sources.playerArgs(await select(id))).current!.onFirstFrame!();
    sent.clear();
    await expectLater(reopened.playerArgs(request), throwsStateError);
    expect(sent, isEmpty);
  });

  test('敏感改词不持久化，原始媒体链接不写入摘要', () async {
    final id = await enable('main');
    final args = await sources.playerArgs(await select(id, query: 'https://invalid.example.test/path?token=example'));
    await args.current!.onFirstFrame!();
    final record = (await workspace.listSourceBindings(_subject.subjectId)).single;
    expect(record.searchAlias, isEmpty);
    expect(record.sourceRef, '$_origin/main/show');
    expect(jsonEncode(record), isNot(contains('/play/main.mp4')));
    expect(jsonEncode(record), isNot(contains('token')));
  });

  test('同源换版本后，历史仍按分集保留的公开引用恢复原条目', () async {
    final id = await enable('versions');
    final results = await sources.searchSources(_subject.title, [id]).single;
    Future<AnimePlayerArgs> choose(String ref) async {
      final chapters = await sources.sourceChapters(id, ref, cancel: stop.future, hit: results);
      final args = await sources.playerArgs(
        AnimePlayLaunchRequest(subject: _subject, sourceId: id, sourceRef: ref, road: chapters.roads.single),
      );
      await args.current!.onFirstFrame!();
      return args;
    }

    final first = await choose(results.value!.items.first.sourceRef);
    await workspace.saveProgress(
      AnimeWatchProgress.fromJson({...progress(first).toJson(), 'sourceRef': first.current!.sourceRef}),
    );
    await choose(results.value!.items.last.sourceRef);
    final saved = (await workspace.listHistory()).single;
    expect(saved.sourceRef, '$_origin/versions/a');
    expect((await workspace.listSourceBindings(_subject.subjectId)).single.sourceRef, '$_origin/versions/b');
    sent.clear();
    final restored = await sources.playerArgs(AnimePlayLaunchRequest(subject: _subject, sourceId: id, progress: saved));
    expect(restored.current!.sourceDigest, first.current!.sourceDigest);
    expect(sent, ['/versions/a']);
  });

  test('同源两个面板交错选集，别名按命中的那轮记录，换版后旧命中不能重新授权', () async {
    final id = await enable('main');
    final first = await sources.searchSources('合成第一别名', [id]).single;
    await sources.searchSources('另一番的别名', [id]).single;
    final ref = first.value!.items.single.sourceRef;
    final chapters = await sources.sourceChapters(id, ref, cancel: stop.future, hit: first);
    final args = await sources.playerArgs(
      AnimePlayLaunchRequest(subject: _subject, sourceId: id, sourceRef: ref, road: chapters.roads.single),
    );
    await args.current!.onFirstFrame!();
    expect((await workspace.listSourceBindings(_subject.subjectId)).single.searchAlias, '合成第一别名');
    await enable('main', version: '2');
    await sources.searchSources('另一轮搜索', [id]).single;
    await expectLater(sources.sourceChapters(id, ref, cancel: stop.future, hit: first), denied);
  });

  test('换源逐个交付超时、失败、验证和无匹配，保留故障冷却时刻', () async {
    final args = await sources.playerArgs(await select(await enable('main')));
    final failed = await enable('failed');
    final timeout = await enable('timeout');
    final verify = await enable('verify');
    final other = await enable('other');
    final batches = await sources.alternatives(args).toList();
    expect(batches, hasLength(4));
    expect(batches.expand((batch) => batch.sources), isEmpty);
    expect({for (final batch in batches) batch.hit.sourceId: batch.hit.status}, {
      failed: AnimeSourceStatus.failed,
      timeout: AnimeSourceStatus.timeout,
      verify: AnimeSourceStatus.needVerify,
      other: AnimeSourceStatus.noMatch,
    });
    expect(batches.singleWhere((batch) => batch.hit.sourceId == other).hit.value!.items.single.name, '合成动画 第二季');
    for (var i = 0; i < 2; i++) {
      await sources.searchSources(_subject.title, [failed]).single;
    }
    final cooled = await sources.alternatives(args).firstWhere((r) => r.hit.sourceId == failed);
    expect(cooled.hit.status, AnimeSourceStatus.coolingDown);
    expect(cooled.hit.retryAt, isNotNull);
  });

  test('上游 429 的重试时刻传到换源与单源重搜，两者共享冷却', () async {
    final args = await sources.playerArgs(await select(await enable('main')));
    final limited = await enable('limited');
    final before = DateTime.now().toUtc();
    final batch = await sources.alternatives(args).single;
    final direct = await sources.searchSources(_subject.title, [limited]).single;
    for (final hit in [batch.hit, direct]) {
      expect(hit.status, AnimeSourceStatus.rateLimited);
      expect(hit.retryAt!.difference(before).inSeconds, greaterThanOrEqualTo(35));
      expect(hit.label, contains('后重试'));
    }
    expect(sent.where((path) => path == '/limited/search'), hasLength(1));
  });

  test('LMM 搜索验证保留手动入口与 429 等待时间，冷却中不重新发请求', () async {
    final id = await enable('lmm');
    final before = DateTime.now().toUtc();
    final hit = await sources.searchSources(_subject.title, [id]).single;
    expect(hit.status, AnimeSourceStatus.needVerify);
    expect(hit.retryAt!.difference(before).inSeconds, greaterThanOrEqualTo(8));
    expect(resolver.verified, isEmpty);
    final next = await sources.searchSources(_subject.title, [id]).single;
    expect(next.status, AnimeSourceStatus.rateLimited);
    expect(sent, ['/lmm/search']);
  });

  test('真实测速进入换源候选，首帧统计进入排序，重新授权后旧评分和探测数据失效', () async {
    final args = await sources.playerArgs(await select(await enable('main')));
    final id = await enable('backup');
    final started = DateTime.now().toUtc();
    final probe = (await sources.probeSource(id, cancel: stop.future)).single;
    final received = DateTime.now().toUtc();
    final source = (await sources.alternatives(args).single).sources.single;
    expect(source.health, AnimePlayerHealth.ok);
    expect(source.rttMs, probe.rttMs);
    expect(source.probedAt?.isUtc, isTrue);
    expect(source.probedAt!.isBefore(started), isFalse);
    expect(source.probedAt!.isAfter(received), isFalse);
    expect(source.ruleName, 'backup');
    expect(source.score, isNull);
    source.onPlayback!(true, 320);
    final score = workspace.router.playbackScore(id);
    expect(score, isNotNull);
    final cached = (await sources.alternatives(args).single).sources.single;
    expect(cached.score, score);
    expect(cached.probedAt, source.probedAt);
    source.onPlayback!(false, 250);
    expect(workspace.router.playbackScore(id), lessThan(score!));
    await workspace.extensions.setEnabled(id, false);
    await workspace.extensions.setEnabled(id, true);
    final fresh = (await sources.alternatives(args).single).sources.single;
    expect(fresh.health, isNull);
    expect(fresh.rttMs, isNull);
    expect(fresh.probedAt, isNull);
    expect(fresh.score, isNull);
  });

  test('混合线路可连播网页和直链，两者都要复核联网策略', () async {
    final args = await sources.playerArgs(await select(await enable('mix')));
    final source = args.current!;
    expect(source.episodes.map(source.canAutoPlayEpisode), [true, true, true]);
    final pageLease = await source.resolveAuto!(source.episodes.last, stop.future);
    addTearDown(pageLease.release);
    expect(resolver.requests.single.episodePageUrl.path, '/play/page');
    expect((await _read(pageLease.url)).body, 'video');
    final lease = await source.resolveAuto!(source.episodes[1], stop.future);
    addTearDown(lease.release);
    sent.clear();
    policy.denied.add(NetworkService.animeAuto);
    await expectLater(source.resolveAuto!(source.episodes.last, stop.future), denied);
    expect(resolver.requests, hasLength(1));
    expect((await _read(pageLease.url)).statusCode, 404);
    await expectLater(source.resolveAuto!(source.episodes[1], stop.future), denied);
    expect((await _read(lease.url)).statusCode, 404);
    expect(sent, isEmpty);
    expect((await _read((await play(args)).url)).body, 'video');
    expect(sent, ['/play/1.mp4']);
  });

  test('无痕时手动播放仍可取流，不保存片源摘要和历史进度', () async {
    await workspace.saveSettings(workspace.currentSettings.copyWith(incognito: true));
    final args = await sources.playerArgs(await select(await enable('main')));
    expect((await _read((await play(args)).url)).body, 'video');
    await args.current!.onFirstFrame!();
    await workspace.saveProgress(progress(args));
    expect(await workspace.listSourceBindings(_subject.subjectId), isEmpty);
    expect(await workspace.listHistory(), isEmpty);
  });

  Future<void> installSigned({
    String comments = '$_origin/play/comments.json',
    String subtitle = '$_origin/play/subtitle.srt',
    String road = '主线',
    String? backupName,
  }) async {
    final manifest = animeManifest()
      ..['network'] = [
        {
          'origin': _origin,
          'pathPrefix': '/play',
          'methods': ['GET'],
        },
      ]
      ..['routes'] = [
        {'id': 'main', 'name': '主线', 'url': '$_origin/play/probe'},
        if (backupName != null) {'id': 'backup', 'name': backupName, 'url': '$_origin/play/backup'},
      ];
    final package = packAnimePlugin(
      manifest: manifest,
      license: 'MIT',
      script:
          '''
const done = value => ({type:'Done', value});
defineAnimeSource({
  search: ({keyword}) => done([{name:keyword, sourceRef:'show'}]),
  episodes: ({sourceRef}) => done([{name:${jsonEncode(road)}, episodes:[
    {name:'第1集', number:1, url:sourceRef + '-1'},
    {name:'第2集', number:2, url:'redirect'}
  ]}]),
  resolve: ({url}) => done({
    url:'$_origin/play/' + url + '.mp4',
    danmaku:${jsonEncode(comments)},
    subtitle:${jsonEncode(subtitle)}
  })
});
''',
    );
    final extensions = workspace.extensions;
    await installAnimeExample(extensions, package, signer: signer);
    await extensions.setEnabled('sample', true);
  }

  for (final (road, backupName, expectedId) in [
    ('主线', '副线', 'main'),
    ('backup', '副线', 'backup'),
    ('主线', '主线', null),
    ('main', 'main', null),
  ]) {
    test('签名多站清单仅按唯一编号或名称绑定线路 $road / $backupName', () async {
      await installSigned(road: road, backupName: backupName);
      final request = await select('sample');
      final before = (await sources.playerArgs(request)).current!;
      expect(before.probeRouteId, expectedId);
      expect(before.multiSite, isTrue);
      expect(before.probedAt, isNull);
      expect(sent, isEmpty);
      final routes = await sources.probeSource('sample', cancel: stop.future);
      expect(routes.map((item) => item.id), ['main', 'backup']);
      expect(routes.map((item) => item.health), everyElement(AnimeRouteHealth.ok));
      final current = (await sources.playerArgs(request)).current!;
      expect(current.probeRouteId, expectedId);
      expect(current.roadKey, 'road:0');
      final match = routes.where((item) => item.id == expectedId).singleOrNull;
      expect(current.health, match?.health);
      expect(current.rttMs, match?.rttMs);
      expect(current.probedAt?.isUtc, expectedId == null ? isNull : isTrue);
      expect(sent, unorderedEquals(['/play/probe', '/play/backup']));
    });
  }

  test('签名源在线附属文件只在当前播放器激活后读取，关闭的弹幕不预取', () async {
    await installSigned();
    final args = await sources.playerArgs(await select('sample'));
    final input = AnimePlayerInput(args.current, args.episode, null);
    final session = AnimePlaybackSession(
      input: input,
      engine: FlowEngine(CinemaEngineKind.system),
      workspace: workspace,
      settings: workspace.currentSettings.copyWith(danmakuEnabled: false),
      onState: () {},
      onFailure: () => fail('附属文件不得导致播放失败'),
      onShaderError: () {},
      onSeek: (_) async {},
      sendChat: null,
      searchDanDan: null,
    );
    addTearDown(session.close);
    await input.resolve();
    expect(() => session.activate(() {}), throwsA(isA<CinemaEngineException>()));
    await session.open(Duration.zero, play: () => true, rate: 1, volume: 100);
    expect(sent, isEmpty);
    final loaded = Completer<void>();
    session.subtitles.addListener(() {
      if (session.subtitles.hasExternalTrack && !loaded.isCompleted) loaded.complete();
    });
    session.activate(() => fail('片源字幕加载失败'));
    await loaded.future.timeout(const Duration(seconds: 3));
    expect(sent, ['/play/subtitle.srt']);
    expect(session.comments.count, 0);
    await session.comments.setEnabled(true);
    expect(session.comments.count, 1);
    expect(sent, ['/play/subtitle.srt', '/play/comments.json']);
    expect((await _read(input.url!)).body, _video);
  });

  test('签名源在线附属请求遵守自动联网和独立用途授权，手动读取只在租约有效时可用', () async {
    await installSigned();
    final media = await play(await sources.playerArgs(await select('sample')));
    policy.denied.add(NetworkService.animeAuto);
    expect(await media.readSubtitle!(stop.future, automatic: true), isNull);
    expect(await media.readDanmaku!(stop.future, automatic: true), isNull);
    expect(sent, isEmpty);
    policy.denied.add(NetworkService.animeDanmaku);
    await expectLater(media.readDanmaku!(stop.future, automatic: false), denied);
    final subtitle = await media.readSubtitle!(stop.future, automatic: false);
    expect(AnimeSubtitleParser.parse(utf8.decode(subtitle!)).cues.single.text, '离线字幕');
    policy.denied.clear();
    await workspace.extensions.setEnabled('sample', false);
    await expectLater(media.readSubtitle!(stop.future, automatic: false), denied);
    expect(sent, ['/play/subtitle.srt']);
  });

  test('签名源在线附属的非法路径、非公网地址不扩大清单权限，也不阻断正片', () async {
    await installSigned(comments: '$_origin/private/comments.json', subtitle: 'https://127.0.0.1/file.srt');
    final request = await select('sample');
    final media = await play(await sources.playerArgs(request));
    expect(media.readDanmaku, isNull);
    expect(media.readSubtitle, isNull);
    final download = await sources.downloadMedia(request);
    expect(download.invalidDanmaku, isTrue);
    expect(download.invalidSubtitle, isTrue);
    expect((await _read(media.url)).body, _video);
    expect(sent, ['/play/show-1.mp4']);
  });

  test('已启用签名脚本可连播，媒体允许跳转到动态路径，授权代次仍受控', () async {
    await installSigned();
    final extensions = workspace.extensions;
    final route = (await sources.probeSource('sample', cancel: stop.future)).single;
    expect(route.id, 'main');
    expect(route.health, AnimeRouteHealth.ok);
    expect(route.rttMs, isNonNegative);
    final request = await select('sample');
    final args = await sources.playerArgs(request);
    expect(args.current!.health, AnimePlayerHealth.ok);
    expect(args.current!.rttMs, route.rttMs);
    expect(args.current!.ruleName, isNotEmpty);
    final download = await sources.downloadMedia(request);
    expect(download.candidate.url.path, '/play/show-1.mp4');
    expect(download.danmaku?.path, '/play/comments.json');
    expect(download.subtitle?.path, '/play/subtitle.srt');
    expect(download.allowTarget(Uri.parse('$_origin/private/outside.mp4')), isFalse);
    final media = await play(args);
    expect((await _read(media.url)).body, _video);
    expect(args.current!.canAutoPlayEpisode(args.current!.episodes.last), isTrue);
    final redirect = await args.current!.resolveAuto!(args.current!.episodes.last, stop.future);
    addTearDown(redirect.release);
    expect((await _read(redirect.url)).statusCode, 200);
    expect(redirect.lastRequest?.call(), (stage: '视频流', status: 200, host: 'source.example.test'));
    await extensions.setEnabled('sample', false);
    await extensions.setEnabled('sample', true);
    expect(download.allowTarget(download.candidate.url), isFalse);
    expect((await _read(media.url)).statusCode, 404);
    expect(sent, ['/play/probe', '/play/show-1.mp4', '/play/redirect.mp4', '/private/outside.mp4']);
    expect(resolver.requests, isEmpty);
  });

  test('签名源离线附件声明越权时不请求，也不阻断视频下载', () async {
    await installSigned(comments: '$_origin/private/comments.json', subtitle: 'https://127.0.0.1/file.srt');
    await workspace.saveSettings(workspace.currentSettings.copyWith(danmakuEnabled: true));
    final downloads = AnimeDownloadBinding(workspace, sources);
    expect(await downloads.enqueueEpisode(await select('sample')), isTrue);
    await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
    final item = downloads.downloadTasks.single;
    expect(item.state, AnimeDownloadState.completed);
    expect(item.sidecarStatus, {
      AnimeSidecarKind.danmaku: AnimeSidecarStatus.failed,
      AnimeSidecarKind.subtitle: AnimeSidecarStatus.failed,
    });
    expect(await downloads.offlinePath(item.taskKey), endsWith('video.mp4'));
    expect(sent, ['/play/show-1.mp4']);
  });

  test('签名源字幕失败后通过下载端口只补字幕，主视频在重试前后均可播放', () async {
    await installSigned();
    await workspace.saveSettings(workspace.currentSettings.copyWith(danmakuEnabled: true));
    final request = await select('sample');
    final downloads = AnimeDownloadBinding(workspace, sources);
    unavailableSubtitle = true;
    expect(await downloads.enqueueEpisode(request), isTrue);
    await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
    final item = downloads.downloadTasks.single;
    expect(item.state, AnimeDownloadState.completed);
    expect(item.sidecarStatus, {
      AnimeSidecarKind.danmaku: AnimeSidecarStatus.completed,
      AnimeSidecarKind.subtitle: AnimeSidecarStatus.failed,
    });
    final path = await downloads.offlinePath(item.taskKey);
    expect(path, endsWith('video.mp4'));
    sent.clear();
    unavailableSubtitle = false;
    await downloads.retrySidecars(item.taskKey, kind: AnimeSidecarKind.subtitle);
    await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
    expect(sent, ['/play/subtitle.srt']);
    expect(downloads.downloadTasks.single.sidecarStatus.values, everyElement(AnimeSidecarStatus.completed));
    expect(await downloads.offlinePath(item.taskKey), path);
  });

  test('签名源解析后下载视频、弹幕和字幕，断网后按任务键取回三份可读成品', () async {
    await installSigned();
    await workspace.saveSettings(workspace.currentSettings.copyWith(danmakuEnabled: true));
    final request = await select('sample');
    await workspace.upsertSubject(request.subject);
    await workspace.upsertEpisode(request.episode);
    final downloads = AnimeDownloadBinding(workspace, sources);
    expect(await downloads.enqueueEpisode(request), isTrue);
    await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
    final item = downloads.downloadTasks.single;
    expect(item.state, AnimeDownloadState.completed);
    expect(item.sourceName, '合成动画');
    expect(item.roadName, '主线');
    expect(item.receivedBytes, _video.length);
    expect(item.totalBytes, _video.length);
    expect(item.totalSegments, isNull);
    policy.denied.addAll(NetworkService.values);
    final path = await downloads.offlinePath(item.taskKey);
    expect(path, endsWith('video.mp4'));
    final download = await downloads.offlineArgs(
      AnimePlayLaunchRequest(
        subject: item.subject,
        sourceId: item.sourceId,
        roadKey: item.roadKey,
        offlinePath: path,
        offlineEpisode: item.episode,
      ),
    );
    final offline = download.args.offline!;
    expect(offline.path, path);
    expect(await File(offline.path).readAsBytes(), ascii.encode(_video));
    final comments = AnimeDanmakuParser.parseCache(await File(offline.danmakuPath!).readAsString());
    final subtitles = AnimeSubtitleParser.parse(await File(offline.subtitlePath!).readAsString());
    expect(comments.single.text, '离线弹幕');
    expect(subtitles.cues.single.text, '离线字幕');
    expect(sent, ['/play/show-1.mp4', '/play/comments.json', '/play/subtitle.srt']);
  });

  test('离线校验后同键重新下载，旧页面和交接中的播放请求都不能认领新成品', () async {
    await installSigned();
    final request = await select('sample');
    final downloads = AnimeDownloadBinding(workspace, sources);
    Future<void> enqueue() async {
      expect(await downloads.enqueueEpisode(request), isTrue);
      await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
    }

    await enqueue();
    final item = downloads.downloadTasks.single;
    final path = (await downloads.offlinePath(item.taskKey))!;
    final launch = AnimePlayLaunchRequest(
      subject: item.subject,
      sourceId: item.sourceId,
      roadKey: item.roadKey,
      offlinePath: path,
      offlineEpisode: item.episode,
    );
    final previous = await downloads.offlineArgs(launch);
    expect(previous.args.offline!.isCurrent?.call(), isTrue);
    expect(await downloads.offlinePath(item.taskKey), path);
    await downloads.deleteDownload(item.taskKey);
    await enqueue();
    expect(previous.publication.isCurrent(), isFalse);
    expect(previous.args.offline!.isCurrent?.call(), isFalse);
    await expectLater(downloads.offlineArgs(launch), throwsFormatException);
    expect(await downloads.offlinePath(item.taskKey), path);
    expect((await downloads.offlineArgs(launch)).publication.isCurrent(), isTrue);
  });

  test('同源同线路同集两个条目各自下载，条目原文不落盘，续播锁定所选版本', () async {
    final source = await enable('versions');
    final downloads = AnimeDownloadBinding(workspace, sources);
    final hit = await sources.searchSources(_subject.title, [source]).single;
    for (final item in hit.value!.items) {
      final road = (await sources.sourceChapters(source, item.sourceRef, cancel: stop.future)).roads.single;
      final request = AnimePlayLaunchRequest(
        subject: _subject,
        sourceId: source,
        sourceRef: item.sourceRef,
        road: road,
      );
      expect(await downloads.enqueueEpisode(request), isTrue);
      await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
      expect(await downloads.enqueueEpisode(request), isTrue);
    }
    final tasks = downloads.downloadTasks;
    expect(tasks.map((e) => e.taskKey).toSet(), hasLength(2));
    expect(tasks.map((e) => e.sourceDigest).toSet(), hasLength(2));
    expect(sent.where((path) => path.endsWith('.mp4')), ['/versions/a.mp4', '/versions/b.mp4']);
    policy.denied.addAll(NetworkService.values);
    for (final (index, task) in tasks.indexed) {
      expect(task.sourceDigest, matches(RegExp(r'^sha256:[a-f0-9]{64}$')));
      final progress = AnimeWatchProgress(
        subjectId: task.subject.subjectId,
        episodeId: task.episodeId,
        sourceId: source,
        sourceDigest: task.sourceDigest,
        roadKey: task.roadKey,
        updatedAt: DateTime.utc(2026),
      );
      final resumed = await downloads.offlineArgs(
        AnimePlayLaunchRequest(subject: _subject, sourceId: source, progress: progress),
      );
      final file = resumed.args.offline!;
      expect(file.sourceDigest, task.sourceDigest);
      expect(file.taskKey, task.taskKey);
      expect(await File(file.path).readAsString(), '$_video/versions/${index == 0 ? 'a' : 'b'}.mp4');
      final meta = File('${resumed.publication.directory.path}/meta.json');
      expect(await meta.readAsString(), isNot(contains('/versions/')));
    }
  });

  test('没有条目摘要的旧下载需要明确认领，取消不写入，确认后直接复用已核验成品', () async {
    final request = await select(await enable('main'));
    final downloads = AnimeDownloadBinding(workspace, sources);
    final legacy = AnimeOfflineId(
      subjectId: request.subject.subjectId,
      episodeId: request.episodeId,
      sourceId: request.sourceId,
      roadKey: request.roadKey,
    );
    await workspace.downloads.enqueue(AnimeDownloadRequest(
      id: legacy,
      url: Uri.parse('$_origin/play/show-1.mp4'),
      kind: AnimeDownloadKind.mp4,
    ));
    await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
    sent.clear();
    expect(await downloads.enqueueEpisode(request, confirmLegacy: () async => null), isFalse);
    expect(downloads.downloadTasks.single.taskKey, legacy.taskKey);
    expect(await downloads.enqueueEpisode(request, confirmLegacy: () async => true), isTrue);
    final task = downloads.downloadTasks.single;
    expect(task.taskKey, isNot(legacy.taskKey));
    expect(task.sourceDigest, isNotNull);
    expect(await downloads.offlinePath(task.taskKey), endsWith('video.mp4'));
    final previous = AnimeWatchProgress(
      subjectId: legacy.subjectId,
      episodeId: legacy.episodeId,
      sourceId: legacy.sourceId,
      roadKey: legacy.roadKey,
      updatedAt: DateTime.utc(2026),
    );
    final resumed = await downloads.offlineArgs(
      AnimePlayLaunchRequest(subject: request.subject, sourceId: legacy.sourceId, progress: previous),
    );
    expect(resumed.args.offline!.taskKey, task.taskKey);
    expect(sent, isEmpty);
  });

  test('选集与换源沿用番剧的季身份，单集已有明确归属时不能被覆盖', () async {
    await workspace.upsertSeason(AnimeSeason(subjectId: _subject.subjectId, seasonId: 's3', seasonNumber: 3));
    final main = await enable('main');
    await enable('backup');
    final args = await sources.playerArgs(await select(main));
    expect(args.episode.seasonId, 's3');
    final options = await sources.alternatives(args).expand((batch) => batch.sources).toList();
    expect(options.single.episodes.map((e) => e.seasonId), everyElement('s3'));
    await workspace.upsertEpisode(AnimeEpisode(
      subjectId: _subject.subjectId, episodeId: args.episode.episodeId, seasonId: 'special', bangumiEpisodeId: 55,
    ));
    final marked = await sources.playerArgs(await select(main));
    expect((marked.episode.seasonId, marked.episode.bangumiEpisodeId), ('special', 55));
  });

  test('切源只匹配同番，同号番外和正片按统一分集编号区分', () async {
    final main = await enable('main');
    final backup = await enable('backup');
    await enable('other');
    final args = await sources.playerArgs(await select(main));
    expect(sent, ['/main/search', '/main/show']);
    final options = await sources.alternatives(args).expand((batch) => batch.sources).toList();
    final alternative = options.where((option) => option.sourceId != main).single;
    expect(alternative.sourceId, backup);
    expect(sent, isNot(contains('/other/show')));
    final episode = alternative.episodes.singleWhere((item) => item.episodeId == args.episode.episodeId);
    expect(episode.kind, AnimeEpisodeKind.main);
    final media = await alternative.resolve(episode, stop.future);
    addTearDown(media.release);
    expect((await _read(media.url)).body, 'video');
    expect(sent.last, '/play/backup.mp4');
  });

  test('重号和缺号仅保留来源内身份，下载不与远端真实集号或其他来源重叠', () async {
    final id = await enable('duplicate');
    final selected = await select(id);
    final player = await sources.playerArgs(selected);
    final ids = player.current!.episodes.map((e) => e.episodeId).toSet();
    expect(ids, hasLength(4));
    expect(ids, everyElement(startsWith('src:')));
    expect(selected.episodeId, player.episode.episodeId);
    final other = await sources.playerArgs(await select(await enable('similar')));
    expect(other.current!.episodes.map((e) => e.episodeId).where(ids.contains), isEmpty);
    await workspace.upsertSubject(_subject);
    await workspace.upsertEpisode(selected.episode);
    final downloads = AnimeDownloadBinding(workspace, sources);
    expect(await downloads.enqueueEpisode(selected), isTrue);
    await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
    final item = downloads.downloadTasks.single;
    expect(item.state, AnimeDownloadState.completed);
    expect(item.episodeId, selected.episodeId);
    expect(item.episode!.bangumiEpisodeId, isNull);
  });

  test('同名规则覆盖并重新启用后，旧分集和播放授权不能重新用于取流或下载', () async {
    final id = await enable('main');
    final selection = await select(id);
    final args = await sources.playerArgs(selection);
    expect(await enable('main', version: '2'), id);
    await expectLater(sources.sourceChapters(id, selection.sourceRef!, cancel: stop.future), denied);
    await expectLater(sources.downloadMedia(selection), denied);
    await expectLater(args.current!.resolve(args.episode, stop.future), denied);
    expect(sent, ['/main/search', '/main/show']);
    final refreshed = await sources.playerArgs(await select(id));
    expect((await _read((await play(refreshed)).url)).body, 'video');
    expect(sent.last, '/play/main.mp4');
  });

  test('网页线路只在前台选播后观察，撤掉网页解析权限不得调用原生桥', () async {
    final args = await sources.playerArgs(await select(await enable('web')));
    expect(args.current!.canAutoNext, isTrue);
    expect(resolver.requests, isEmpty);
    final media = await play(args);
    expect(resolver.requests.single.episodePageUrl.path, '/play/page');
    expect((await _read(media.url)).body, 'video');
    expect(sent.last, '/play/resolved.mp4');
    policy.denied.add(NetworkService.animeWebResolve);
    await expectLater(args.current!.resolve(args.episode, stop.future), denied);
    expect(resolver.requests, hasLength(1));
    expect(sent, ['/web/search', '/web/show', '/play/resolved.mp4']);
  });

  test('同源连续两集复用隔离分区，停用再启用后更换分区，分屏失焦仍能解析', () async {
    final id = await enable('web');
    final args = await sources.playerArgs(await select(id));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    addTearDown(() => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await (await play(args)).release();
    await (await play(args)).release();
    final partition = resolver.requests.first.sourceId;
    expect(resolver.requests.last.sourceId, partition);
    await workspace.extensions.setEnabled(id, false);
    await workspace.extensions.setEnabled(id, true);
    await (await play(await sources.playerArgs(await select(id)))).release();
    expect(resolver.requests.last.sourceId, isNot(partition));
  });

  test('网页验证仅在用户选择后启动，同源搜源、观察和取流使用验证会话', () async {
    final id = await enable('waf');
    final blocked = await sources.searchSources(_subject.title, [id]).single;
    expect(blocked.status, AnimeSourceStatus.needVerify);
    expect(resolver.verified, isEmpty);
    expect(await sources.verifySource(id, cancel: stop.future), isTrue);
    expect(resolver.verified.single.path, '/waf/search');
    expect(resolver.verified.single.queryParameters['q'], _subject.title);
    final media = await play(await sources.playerArgs(await select(id)));
    expect(resolver.requests.single.sourceId, matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(resolver.requests.single.sourceId, isNot(id));
    expect(resolver.requests.single.cookie, 'demo=verified');
    expect(resolver.requests.single.userAgent, 'browser/1');
    expect((await _read(media.url)).body, 'video');
    expect(sentHeaders.skip(1), everyElement(containsPair('cookie', 'demo=verified')));
    expect(await select(await enable('main')), isA<AnimePlayLaunchRequest>());
    expect(sentHeaders.last.containsKey('cookie'), isFalse);
  });

  test('工作区重开后恢复网页下载和历史，重新观察 POST 清单且不重放、不重搜', () async {
    final id = await enable('web');
    final request = await select(id);
    final initial = await sources.playerArgs(request);
    await initial.current!.onFirstFrame!();
    await workspace.upsertSubject(request.subject);
    await workspace.upsertEpisode(request.episode);
    await workspace.saveProgress(progress(initial));
    final paused = AnimeOfflineId(
      subjectId: request.subject.subjectId,
      episodeId: request.episodeId,
      roadKey: request.roadKey,
      sourceId: id,
      sourceRef: request.sourceRef,
      sourceDigest: initial.current!.sourceDigest,
    );
    await workspace.offlineStore.stage(paused);
    await workspace.close();
    sent.clear();
    await open();
    final saved = (await workspace.listHistory()).single;
    final args = await sources.playerArgs(AnimePlayLaunchRequest(subject: _subject, sourceId: id, progress: saved));
    expect(args.start, const Duration(seconds: 17));
    resolver.candidate = AnimeMediaCandidate(
      url: Uri.parse('https://cdn.example.test:8443/api/list'),
      format: AnimeMediaFormat.hls,
      httpMethod: 'POST',
      discoveredBy: 'fetch',
      manifestBody: '#EXTM3U\n#EXTINF:3,\npart.ts\n#EXT-X-ENDLIST\n',
      cookie: 'demo=media',
    );
    final media = await play(args);
    expect((await _read(media.url)).body, contains('#EXTM3U'));
    expect(media.remoteUrl, isNull);
    await media.release();
    final downloads = AnimeDownloadBinding(workspace, sources);
    await downloads.downloadsReady();
    expect(downloads.downloadTasks.single.needsSource, isTrue);
    expect(await downloads.recoverDownload(paused.taskKey, cancel: stop.future), isTrue);
    await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
    expect(downloads.downloadTasks.single.state, AnimeDownloadState.completed);
    expect(resolver.requests, hasLength(2));
    expect(sent, ['/web/show', '/web/show', '/api/part.ts']);
    expect(sentHeaders.last, containsPair('cookie', 'demo=media'));
  });

  test('观察到的无后缀地址按实际正文识别为 HLS，下载只消费一次票据', () async {
    final request = await select(await enable('web'));
    resolver.candidate = AnimeMediaCandidate(
      url: Uri.parse('https://cdn.example.test:8443/play/without-extension?key=one'),
      format: AnimeMediaFormat.other,
      httpMethod: 'GET',
      discoveredBy: 'intercept',
    );
    final downloads = AnimeDownloadBinding(workspace, sources);
    sent.clear();
    expect(await downloads.enqueueEpisode(request), isTrue);
    await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
    final task = downloads.downloadTasks.single;
    expect(task.state, AnimeDownloadState.completed);
    expect(await downloads.offlinePath(task.taskKey), endsWith('playlist.m3u8'));
    expect(sent, ['/play/without-extension', '/play/first.ts']);
  });

  test('签名声明式扩展可打开授权路径内的播放页，第三方 CDN 无需整站授权', () async {
    final package = packAnimePlugin(
      manifest: animeManifest(mode: 'declarative')
        ..['network'] = [
          {
            'origin': _origin,
            'pathPrefix': '/play',
            'methods': ['GET', 'POST'],
          },
        ],
      license: 'MIT',
      rule: const {
        'api': '10',
        'name': '路径授权',
        'baseURL': _origin,
        'searchURL': '/play/search?q=@keyword',
        'searchList': '//a',
        'chapterRoads': '//section',
        'chapterResult': './/a',
        'useWebview': true,
      },
    );
    await installAnimeExample(workspace.extensions, package, signer: signer);
    await workspace.extensions.setEnabled('sample', true);
    final request = await select('sample');
    final args = await sources.playerArgs(request);
    resolver.candidate = AnimeMediaCandidate(
      url: Uri.parse('http://cdn.example.test:8080/file?q=1'),
      format: AnimeMediaFormat.other,
      httpMethod: 'GET',
      discoveredBy: 'intercept',
      origin: Uri.parse(_origin),
      referer: Uri.parse('$_origin/play/page'),
      userAgent: 'media/1',
      cookie: 'demo=media',
    );
    final media = await play(args);
    expect(media.remoteUrl, resolver.candidate!.url);
    expect((await _read(media.url)).body, 'video');
    expect((await sources.downloadMedia(request)).candidate.url.host, 'cdn.example.test');
    expect(resolver.requests, hasLength(2));
    expect(sent, ['/play/search', '/play/show', '/file']);
    expect(sentHeaders.last, containsPair('cookie', 'demo=media'));
    expect(sentHeaders.last, containsPair('origin', _origin));
    expect(media.externalHeaders, {'user-agent': 'media/1', 'referer': '$_origin/play/page'});
  });

  test('真实下载绑定传递清单分片进度，恢复记录后可检查并清理损坏成品', () async {
    final downloads = AnimeDownloadBinding(workspace, sources);
    final request = await select(await enable('hls'));
    expect(await downloads.enqueueEpisode(request), isTrue);
    await workspace.downloads.waitIdle().timeout(const Duration(seconds: 5));
    final item = downloads.downloadTasks.single;
    expect(item.state, AnimeDownloadState.completed);
    expect(item.completedSegments, 1);
    expect(item.totalSegments, 1);
    expect(item.receivedBytes, 'video'.length);
    expect(item.totalBytes, isNull);
    final path = File((await downloads.offlinePath(item.taskKey))!);
    final used = downloads.downloadUsedBytes;
    await downloads.clearCompleted();
    expect(downloads.downloadTasks, isEmpty);
    expect(downloads.downloadUsedBytes, used);
    await downloads.restoreCompleted();
    expect(downloads.downloadTasks.single.taskKey, item.taskKey);
    await path.writeAsString('损坏');
    final preview = await downloads.listCorruptArtifacts();
    expect(preview.single.taskKey, item.taskKey);
    expect(preview.single.bytes, used);
    expect(await downloads.cleanCorruptArtifacts(taskKeys: {item.taskKey}), 1);
    expect(downloads.downloadUsedBytes, 0);
    expect(downloads.downloadTasks, isEmpty);
    expect(sent, ['/hls/search', '/hls/show', '/play/index.m3u8', '/play/first.ts']);
  });

  test('Kazumi 直连清单只交付回环分片，停用后已缓存清单和分片一同失效', () async {
    final id = await enable('hls');
    final args = await sources.playerArgs(await select(id));
    final media = await play(args);
    expect(media.playlist, isTrue);
    final manifest = await _read(media.url);
    expect(manifest.statusCode, 200);
    final segment = Uri.parse(LineSplitter.split(manifest.body).singleWhere((line) => !line.startsWith('#')));
    expect((await _read(segment)).body, 'video');
    await workspace.extensions.setEnabled(id, false);
    expect((await _read(media.url)).statusCode, 404);
    expect((await _read(segment)).statusCode, 404);
    expect(sent, ['/hls/search', '/hls/show', '/play/index.m3u8', '/play/first.ts']);
    expect(resolver.requests, isEmpty);
  });

  test('Kazumi 规则只对已启用的静态来源测速', () async {
    final id = await enable('main');
    expect((await sources.probeSource(id, cancel: stop.future)).single.health, AnimeRouteHealth.ok);
    expect(sent, hasLength(1));
    await workspace.extensions.setEnabled(id, false);
    await expectLater(sources.probeSource(id, cancel: stop.future), denied);
    expect(sent, hasLength(1));
  });
}
