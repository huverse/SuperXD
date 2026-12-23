import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/gateway/anime/anime_media_gateway.dart';
import 'package:superxd/local/anime_offline_store.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';

const _episode = AnimeEpisode(subjectId: 's', seasonId: 'season', episodeId: 'e');
const _download = AnimeOfflineId(subjectId: 's', episodeId: 'e', sourceId: 'a', roadKey: 'main');
const _hosts = {'page.example.org', 'media.example.org'};
const _manifest = '#EXTM3U\n#EXTINF:4,\nseg_1.ts\n#EXT-X-ENDLIST\n';
final _subject = AnimeSubject(subjectId: 's', title: '测试番剧', updatedAt: DateTime.utc(2026));
final _page = Uri.https('page.example.org', '/watch');
final _stream = Uri.https('media.example.org', '/video.mp4', {'session': 'temporary'});
const _deadline = Duration(seconds: 3);

// 只为播放器与本机受控网关间的真实回环连接解除组件测试的 HTTP 替身。
final class _Loopback extends HttpOverrides {}

AnimeMediaResolveRequest _request(AnimeEpisode episode) => AnimeMediaResolveRequest(
  episodePageUrl: _page,
  allowedHosts: _hosts,
  userAgent: 'test/1',
  referer: _page,
);

AnimeMediaCandidate _video(AnimeEpisode episode) => AnimeMediaCandidate(
  url: _stream,
  format: AnimeMediaFormat.mp4,
  httpMethod: 'GET',
  discoveredBy: 'dom',
  userAgent: 'test/1',
  referer: _page,
);

final class _Observer implements AnimeMediaResolvePort {
  final started = Completer<AnimeMediaResolveRequest>();
  final cancelled = Completer<String>();
  final outcome = Completer<AnimeMediaResolveOutcome>();

  @override
  bool get isSupported => true;

  @override
  Future<AnimeMediaResolveOutcome> resolve(AnimeMediaResolveRequest request) {
    started.complete(request);
    return outcome.future;
  }

  @override
  Future<void> cancel(String sessionId) async {
    cancelled.complete(sessionId);
    if (!outcome.isCompleted) {
      outcome.complete(const AnimeMediaResolveOutcome(status: AnimeMediaResolveStatus.cancelled, elapsedMs: 1));
    }
  }
}

Future<Directory> _publish(Map<String, String> assets) async {
  final root = await Directory.systemTemp.createTemp('anime-player-');
  addTearDown(() => root.delete(recursive: true));
  final store = AnimeOfflineStore(root);
  addTearDown(store.close);
  await store.initialize();
  await store.stage(_download);
  final key = _download.taskKey;
  for (final entry in assets.entries) {
    await store.write(key, entry.key, utf8.encode(entry.value));
  }
  await store.commit(key);
  return (await store.readable(key))!;
}

Future<AnimePlayerArgs> _open(Directory directory) => AnimePlayerArgs.fromDownload(
  directory: directory,
  taskKey: _download.taskKey,
  subject: _subject,
  episode: _episode,
  sourceId: _download.sourceId,
  roadKey: _download.roadKey,
);

void registerMediaTests() {
  group('播放入参与受控媒体租约', () {
    late AnimeMediaGateway gateway;
    late AnimePlayerGateway<AnimeMediaLease> adapter;
    late IOClient client;
    late List<http.Request> sent;

    setUp(() {
      client = IOClient(
        HttpOverrides.runWithHttpOverrides<HttpClient>(HttpClient.new, _Loopback())..findProxy = (_) => 'DIRECT',
      );
      addTearDown(client.close);
      sent = [];
      gateway = AnimeMediaGateway(
        client: MockClient((request) async {
          sent.add(request);
          return http.Response('video', 200);
        }),
      );
      addTearDown(gateway.close);
      adapter = AnimePlayerGateway(
        registerHls: gateway.registerHls,
        registerStream: gateway.registerStream,
        url: (lease) => lease.url,
        release: (lease) => gateway.releaseLease(lease.leaseId),
      );
    });

    Future<http.Response> read(Uri local) async {
      expect(local.scheme, 'http');
      expect(local.host, '127.0.0.1');
      expect(local.hasQuery, isFalse);
      final request = http.Request('GET', local)..followRedirects = false;
      final response = await client.send(request).timeout(_deadline);
      return http.Response.fromStream(response).timeout(_deadline);
    }

    test('直链只交给受控网关，播放端看不到来源或查询串，离开后租约失效', () async {
      final resolve = adapter.direct(_video, _hosts);
      final media = await resolve(_episode, Completer<void>().future);
      expect(media.playlist, isFalse);
      expect(media.url.toString(), isNot(contains(_stream.host)));
      expect(sent, isEmpty);
      expect((await read(media.url)).body, 'video');
      expect(sent.single.url, _stream);
      expect(sent.single.headers['user-agent'], 'test/1');
      expect(sent.single.headers['referer'], _page.toString());
      await media.release();
      expect((await read(media.url)).statusCode, 404);
      expect(sent, hasLength(1));
    });

    test('取消只回收对应的播放租约，其他线路可继续请求', () async {
      final resolve = adapter.direct(_video, _hosts);
      final cancel = Completer<void>();
      final first = await resolve(_episode, cancel.future);
      final second = await resolve(_episode, Completer<void>().future);
      cancel.complete();
      await cancel.future;
      expect((await read(first.url)).statusCode, 404);
      expect((await read(second.url)).body, 'video');
      await second.release();
      expect(sent, hasLength(1));
    });

    test('观察得到的 POST 清单沿用原文，分片走受控网关且不重发原请求', () async {
      final observer = _Observer();
      final pending = adapter.observe(observer, _request)(_episode, Completer<void>().future);
      final request = await observer.started.future.timeout(_deadline);
      expect(request.episodePageUrl, _page);
      observer.outcome.complete(AnimeMediaResolveOutcome(
        status: AnimeMediaResolveStatus.found,
        elapsedMs: 1,
        candidates: [
          AnimeMediaCandidate(
            url: Uri.https('media.example.org', '/media/watch'),
            format: AnimeMediaFormat.hls,
            httpMethod: 'POST',
            discoveredBy: 'fetch',
            manifestBody: _manifest,
          ),
        ],
      ));
      final media = await pending;
      expect(media.playlist, isTrue);
      final playlist = await read(media.url);
      expect(playlist.statusCode, 200);
      expect(sent, isEmpty);
      final segment = Uri.parse(LineSplitter.split(playlist.body).singleWhere((s) => !s.startsWith('#')));
      expect((await read(segment)).body, 'video');
      expect(sent.single.method, 'GET');
      expect(sent.single.url, Uri.https('media.example.org', '/media/seg_1.ts'));
      await media.release();
      expect((await read(segment)).statusCode, 404);
    });

    test('观察窗口在解析中被撤销，取消会话编号与发起时相同', () async {
      final observer = _Observer();
      final cancel = Completer<void>();
      final pending = adapter.observe(observer, _request)(_episode, cancel.future);
      final request = await observer.started.future.timeout(_deadline);
      final failed = expectLater(pending, throwsStateError);
      cancel.complete();
      expect(await observer.cancelled.future.timeout(_deadline), request.sessionId);
      await failed;
      expect(sent, isEmpty);
    });

    test('快照授权名单，后续添加候选域名不能给既有线路扩权', () async {
      final hosts = {_page.host};
      final resolve = adapter.direct(_video, hosts);
      hosts.add(_stream.host);
      await expectLater(resolve(_episode, Completer<void>().future), throwsFormatException);
      expect(sent, isEmpty);
    });

    test('网关交付了非回环地址时立即撤销真实租约', () async {
      late Uri local;
      final invalid = AnimePlayerGateway<AnimeMediaLease>(
        registerHls: gateway.registerHls,
        registerStream: gateway.registerStream,
        url: (lease) {
          local = lease.url;
          return _stream;
        },
        release: (lease) => gateway.releaseLease(lease.leaseId),
      );
      final resolve = invalid.direct(_video, _hosts);
      await expectLater(resolve(_episode, Completer<void>().future), throwsFormatException);
      expect((await read(local)).statusCode, 404);
      expect(sent, isEmpty);
    });

    test('并行归还只执行一次，两个调用方均等待同一结果', () async {
      final done = Completer<void>();
      var releases = 0;
      final media = AnimePlayerMedia(
        url: Uri.http('127.0.0.1:1234', '/local'),
        release: () {
          releases++;
          return done.future;
        },
      );
      final first = media.release();
      expect(media.release(), same(first));
      expect(releases, 1);
      done.complete();
      await first;
      await media.release();
      expect(releases, 1);
    });

    test('在线入参拒绝其他番剧同编号的分集与未列入片源列表的线路', () {
      AnimePlayerSource source(AnimeEpisode item) => AnimePlayerSource(
        sourceId: 'a',
        name: '片源甲',
        roadKey: 'main',
        roadName: '主线',
        episodes: [item],
        resolve: adapter.direct(_video, _hosts),
      );
      final current = source(_episode);
      final other = source(const AnimeEpisode(subjectId: 'other', seasonId: 'season', episodeId: 'e'));
      for (final list in [<AnimePlayerSource>[], [current, other]]) {
        expect(
          () => AnimePlayerArgs.online(subject: _subject, episode: _episode, sources: list, current: current),
          throwsArgumentError,
        );
      }
      expect(sent, isEmpty);
    });
  });

  group('离线播放入参', () {
    test('从已发布离线 HLS 目录恢复原任务和两类伴随文件', () async {
      final directory = await _publish({
        'playlist.m3u8': _manifest,
        'seg_1.ts': 'segment',
        'danmaku.json': '[]',
        'subtitle.ass': '[Events]',
      });
      final task = (await _open(directory)).offline!;
      expect(task.taskKey, _download.taskKey);
      expect(task.path, p.join(directory.path, 'playlist.m3u8'));
      expect(task.danmakuPath, p.join(directory.path, 'danmaku.json'));
      expect(task.subtitlePath, p.join(directory.path, 'subtitle.ass'));
    });

    test('只下载了 MP4 时字幕和弹幕路径都为空', () async {
      final directory = await _publish({'video.mp4': 'video'});
      final task = (await _open(directory)).offline!;
      expect(task.path, p.join(directory.path, 'video.mp4'));
      expect(task.danmakuPath, isNull);
      expect(task.subtitlePath, isNull);
    });

    test('离线目录缺少成品时拒绝打开', () async {
      final empty = await Directory.systemTemp.createTemp('anime-player-empty-');
      addTearDown(empty.delete);
      await expectLater(_open(empty), throwsFormatException);
    });

    test('离线任务拒绝网络地址和相对路径', () {
      for (final path in [_stream.toString(), 'video.mp4']) {
        expect(
          () => AnimePlayerArgs.offline(
            subject: _subject,
            episode: _episode,
            download: AnimePlayerDownload(
              taskKey: _download.taskKey,
              sourceId: _download.sourceId,
              roadKey: _download.roadKey,
              path: path,
            ),
          ),
          throwsArgumentError,
        );
      }
    });

    test('字幕和弹幕按文件实际字节数设上限，等于限额能完整读取', () async {
      final directory = await _publish({'video.mp4': 'video', 'subtitle.srt': '文字'});
      final file = p.join(directory.path, 'subtitle.srt');
      expect(utf8.decode(await readAnimeSidecar(file, 6)), '文字');
      await expectLater(readAnimeSidecar(file, 5), throwsFormatException);
    });
  });
}
