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
import 'package:superxd/gateway/anime/anime_extension_service.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/local/anime_plugin_package.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';

import 'anime_extension_router_test.dart' show animeManifest, installAnimeExample;

const _origin = 'https://source.example.test';
const _video = '\x00\x00\x00\x14ftypisom12345678';
final _subject = AnimeSubject(subjectId: 'bgm:123', title: '合成动画', updatedAt: DateTime.utc(2026));

final class _Policy implements NetworkPolicy {
  final denied = <NetworkService>{};

  @override
  bool allows(NetworkService service) => !denied.contains(service);
}

final class _Resolver implements AnimeMediaResolvePort {
  final requests = <AnimeMediaResolveRequest>[];

  @override
  bool get isSupported => true;

  @override
  Future<AnimeMediaResolveOutcome> resolve(AnimeMediaResolveRequest request) async {
    requests.add(request);
    return AnimeMediaResolveOutcome(
      status: AnimeMediaResolveStatus.found,
      elapsedMs: 1,
      candidates: [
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
  late AnimeSourcesBinding sources;
  late _Policy policy;
  late _Resolver resolver;
  late Completer<void> stop;
  late cryptography.SimpleKeyPair signer;
  var duplicatedTitle = false;
  final sent = <String>[];
  final denied = throwsA(isA<AnimeGatewayException>().having((error) => error.code, 'code', AnimeGatewayError.denied));

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    signer = await cryptography.Ed25519().newKeyPair();
  });

  setUp(() async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final root = await Directory.systemTemp.createTemp('anime-sources-');
    addTearDown(() => root.delete(recursive: true));
    policy = _Policy();
    resolver = _Resolver();
    duplicatedTitle = false;
    sent.clear();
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
        if (path == '/play/redirect.mp4') {
          return http.Response('', 302, headers: {'location': '/private/outside.mp4'});
        }
        final body = switch (path) {
          '/other/search' => '<a href="/other/show">合成动画 第二季</a>',
          '/main/search' when duplicatedTitle => '<a href="/other/show">合成动画</a><a href="/main/show">合成动画</a>',
          '/duplicate/show' || '/similar/show' =>
            '<section><a href="/play/show-1.mp4">第1集</a><a href="/play/b.mp4">第1集</a>'
            '<a href="/play/c.mp4">SP</a><a href="/play/d.mp4"></a></section>',
          '/main/show' => '<section><a href="/play/main.mp4">第1集</a></section>',
          '/hls/show' => '<section><a href="/play/index.m3u8">第1集</a></section>',
          '/play/index.m3u8' => '#EXTM3U\n#EXTINF:5,\nfirst.ts\n#EXT-X-ENDLIST\n',
          '/play/show-1.mp4' => _video,
          '/play/comments.json' => '[{"timeSec":1.2,"text":"离线弹幕"}]',
          '/play/subtitle.srt' => '1\n00:00:01,000 --> 00:00:03,000\n离线字幕\n',
          '/web/show' => '<section><a href="/play/page">第1集</a></section>',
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
        'useWebview': name == 'web',
      }),
    )).single;
    await workspace.extensions.setEnabled(id, true);
    return id;
  }

  Future<AnimePlayLaunchRequest> select(String id) async {
    final hit = await sources.searchSources(_subject.title, [id]).single;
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
    roadKey: args.current!.roadKey,
    positionMs: 17000,
    durationMs: 90000,
    updatedAt: DateTime.now().toUtc(),
  );

  test('续播从本机摘要找回原条目，重搜时同名结果换序仍按原集与进度恢复', () async {
    final id = await enable('main');
    final args = await sources.playerArgs(await select(id));
    await (await play(args)).release();
    await workspace.saveProgress(progress(args));
    final saved = (await workspace.listHistory()).single;
    final record = (await workspace.listSourceBindings(_subject.subjectId)).single;
    expect(record.sourceSubjectId, matches(RegExp(r'^sha256:[a-f0-9]{64}$')));
    duplicatedTitle = true;
    sent.clear();
    final resume = await AnimeSourcesBinding(workspace)
        .playerArgs(AnimePlayLaunchRequest(subject: saved.subject!, sourceId: saved.sourceId, progress: saved));
    expect(resume.episode.episodeId, args.episode.episodeId);
    expect(resume.start, const Duration(seconds: 17));
    expect((await _read((await play(resume)).url)).body, 'video');
    expect(sent, ['/main/search', '/main/show', '/play/main.mp4']);
  });

  test('无痕时手动播放仍可取流，不保存片源摘要和历史进度', () async {
    await workspace.saveSettings(workspace.currentSettings.copyWith(incognito: true));
    final args = await sources.playerArgs(await select(await enable('main')));
    expect((await _read((await play(args)).url)).body, 'video');
    await workspace.saveProgress(progress(args));
    expect(await workspace.listSourceBindings(_subject.subjectId), isEmpty);
    expect(await workspace.listHistory(), isEmpty);
  });

  Future<void> installSigned() async {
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
      ];
    final package = packAnimePlugin(
      manifest: manifest,
      license: 'MIT',
      script:
          '''
const done = value => ({type:'Done', value});
defineAnimeSource({
  search: ({keyword}) => done([{name:keyword, sourceRef:'show'}]),
  episodes: ({sourceRef}) => done([{name:'主线', episodes:[
    {name:'第1集', number:1, url:sourceRef + '-1'},
    {name:'第2集', number:2, url:'redirect'}
  ]}]),
  resolve: ({url}) => done({
    url:'$_origin/play/' + url + '.mp4',
    danmaku:'$_origin/play/comments.json',
    subtitle:'$_origin/play/subtitle.srt'
  })
});
''',
    );
    final extensions = workspace.extensions;
    await installAnimeExample(extensions, package, signer: signer);
    await extensions.setEnabled('sample', true);
  }

  test('已启用签名源经脚本取集、测速和解析，媒体逐跳受清单路径和授权代次约束', () async {
    await installSigned();
    final extensions = workspace.extensions;
    final route = (await sources.probeSource('sample', cancel: stop.future)).single;
    expect(route.id, 'main');
    expect(route.health, AnimeRouteHealth.ok);
    expect(route.rttMs, isNonNegative);
    final request = await select('sample');
    final args = await sources.playerArgs(request);
    final download = await sources.downloadMedia(request);
    expect(download.candidate.url.path, '/play/show-1.mp4');
    expect(download.danmaku?.path, '/play/comments.json');
    expect(download.subtitle?.path, '/play/subtitle.srt');
    expect(download.allowTarget(Uri.parse('$_origin/private/outside.mp4')), isFalse);
    final media = await play(args);
    expect((await _read(media.url)).body, _video);
    final redirect = await args.current!.resolve(args.current!.episodes.last, stop.future);
    addTearDown(redirect.release);
    expect((await _read(redirect.url)).statusCode, 502);
    await extensions.setEnabled('sample', false);
    await extensions.setEnabled('sample', true);
    expect(download.allowTarget(download.candidate.url), isFalse);
    expect((await _read(media.url)).statusCode, 404);
    expect(sent, ['/play/probe', '/play/show-1.mp4', '/play/redirect.mp4']);
    expect(resolver.requests, isEmpty);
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

  test('切源只匹配同番，同号番外和正片按统一分集编号区分', () async {
    final main = await enable('main');
    final backup = await enable('backup');
    await enable('other');
    final args = await sources.playerArgs(await select(main));
    expect(sent, ['/main/search', '/main/show']);
    final options = await sources.alternatives(args).expand((items) => items).toList();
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
    expect(args.current!.canAutoNext, isFalse);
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

  test('签名声明式扩展只获路径授权时，不能把路径权限放大为整站网页解析权限', () async {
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
    await expectLater(args.current!.resolve(args.episode, stop.future), denied);
    await expectLater(sources.downloadMedia(request), denied);
    expect(resolver.requests, isEmpty);
    expect(sent, ['/play/search', '/play/show']);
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
