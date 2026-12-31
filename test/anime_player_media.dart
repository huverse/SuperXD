import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'package:superxd/domain/anime_kazumi_rule.dart' as rule;
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/gateway/anime/anime_media_gateway.dart';
import 'package:superxd/local/anime_offline_store.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_episodes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';

import 'anime_ui_support.dart';

void main() => registerMediaTests();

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

AnimeMediaResolveRequest _request(AnimeEpisode episode) =>
    AnimeMediaResolveRequest(episodePageUrl: _page, allowedHosts: _hosts, userAgent: 'test/1', referer: _page);

AnimeMediaCandidate _video(AnimeEpisode episode) => AnimeMediaCandidate(
  url: _stream,
  format: AnimeMediaFormat.mp4,
  httpMethod: 'GET',
  discoveredBy: 'dom',
  userAgent: 'test/1',
  referer: _page,
  origin: Uri.parse(_page.origin),
  cookie: 'demo=one',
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
  _episodePanelTests();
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
      expect(sent.single.headers['origin'], _page.origin);
      expect(sent.single.headers['cookie'], 'demo=one');
      expect(media.remoteUrl, _stream);
      expect(media.externalHeaders, {'user-agent': 'test/1', 'referer': _page.toString()});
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
      observer.outcome.complete(
        AnimeMediaResolveOutcome(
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
        ),
      );
      final media = await pending;
      expect(media.playlist, isTrue);
      expect(media.remoteUrl, isNull);
      expect(media.externalHeaders, isEmpty);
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

    test('跨站 CDN 可以播放，但内网地址即使写在名单里也不能创建租约', () async {
      final media = await adapter.direct(_video, {_page.host})(_episode, Completer<void>().future);
      expect((await read(media.url)).body, 'video');
      expect(sent.single.url, _stream);
      await media.release();
      for (final host in ['localhost', '127.0.0.1', '192.168.1.1']) {
        final resolve = adapter.direct(
          (_) => AnimeMediaCandidate(
            url: Uri.http(host, '/video.mp4'),
            format: AnimeMediaFormat.mp4,
            httpMethod: 'GET',
            discoveredBy: 'dom',
          ),
          {host},
        );
        await expectLater(resolve(_episode, Completer<void>().future), throwsFormatException);
      }
      expect(sent, hasLength(1));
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
      for (final list in [
        <AnimePlayerSource>[],
        [current, other],
      ]) {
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

class _PanelWorkspace extends FakeAnimeWorkspace implements AnimeDownloadsPort {
  final reads = <Set<String>>[];
  final tasks = <AnimeDownloadItem>[];
  Completer<Map<String, AnimeWatchProgress?>>? progress;

  @override
  Future<Map<String, AnimeWatchProgress?>> loadTrackingProgress(String subjectId, Set<String> episodeIds) async {
    reads.add(episodeIds);
    if (progress case final pending?) return pending.future;
    return {
      if (episodeIds.contains('ep:main:2'))
        'ep:main:2': AnimeWatchProgress(
          subjectId: subjectId,
          episodeId: 'ep:main:2',
          seasonId: 'season',
          completed: true,
          playbackCompleted: false,
          positionMs: 30000,
          durationMs: 60000,
          updatedAt: DateTime.utc(2026),
        ),
    };
  }

  @override
  Future<void> downloadsReady({bool retry = false}) async {}
  @override
  Stream<void> get downloadChanges => const Stream.empty();
  @override
  List<AnimeDownloadItem> get downloadTasks => tasks;
}

class _IndexedPanelWorkspace extends _PanelWorkspace implements AnimeOfflineIndexPort {
  final checks = <(String, String, String, String, String?)>[];
  @override
  AnimeOfflineIndex get offlineIndex => (
    hasSubject: (_) => true,
    hasEpisode: (row) {
      final key = (row.subjectId, row.episodeId, row.sourceId, row.roadKey, row.sourceDigest);
      checks.add(key);
      return key == ('s', 'ep:main:2', 'source', 'road:1', animeSourceRefDigest('selected'));
    },
  );

  @override
  List<AnimeDownloadItem> get downloadTasks => throw StateError('已提供成品索引，无须扫描下载队列');
}

void _episodePanelTests() {
  AnimeEpisode episode(int i) => AnimeEpisode(
    subjectId: _subject.subjectId,
    episodeNumber: i.toDouble(),
    episodeId: 'ep:main:$i',
    seasonId: 'season',
  );
  AnimePlayerSource road(int index, List<AnimeEpisode> episodes, {String? digest}) => AnimePlayerSource(
    sourceId: 'source',
    sourceDigest: digest,
    name: '番源甲',
    roadKey: 'road:$index',
    roadName: index == 0 ? '主线' : '副线',
    episodes: episodes,
    resolve: (_, _) => throw StateError('只选集不取流'),
  );
  late _PanelWorkspace workspace;
  late List<(String, String)> plays;
  late List<bool> toggles;

  Future<void> mount(
    WidgetTester tester,
    AnimePlayerArgs args, {
    AnimeService? service,
    bool incognito = false,
    double height = 600,
  }) async {
    await animePump(
      tester,
      Scaffold(
        body: AnimePlayerEpisodesPanel(
          args: args,
          workspace: workspace,
          service: service,
          current: args.current!,
          episode: args.episode,
          sources: args.sources,
          autoNext: true,
          incognito: incognito,
          onAutoNext: toggles.add,
          onPlay: (road, item) => plays.add((road.roadKey, item.episodeId)),
        ),
      ),
      width: 320,
      height: height,
    );
  }

  group('播放器选集面板', () {
    setUp(() {
      workspace = _PanelWorkspace();
      plays = [];
      toggles = [];
    });

    testWidgets('切线路只改列表，点击分集才切播，已看进度一次取本段', (tester) async {
      final first = road(0, [episode(1), episode(2)]);
      final second = road(1, [episode(1), episode(3)]);
      await mount(
        tester,
        AnimePlayerArgs.online(
          subject: _subject,
          episode: first.episodes.first,
          sources: [first, second],
          current: first,
        ),
      );
      expect(find.byType(AnimeProgressLine), findsOneWidget);
      expect(workspace.reads, [
        {'ep:main:1', 'ep:main:2'},
      ]);
      final title = find.text('主线 · 番源甲');
      if (title.evaluate().isEmpty) expect(find.text('番源甲'), findsOneWidget);
      await tester.tap(title.evaluate().isEmpty ? find.text('主线') : title);
      await tester.pumpAndSettle();
      await tester.tap(find.text('副线'));
      await tester.pumpAndSettle();
      expect(find.text('3'), findsOneWidget);
      expect(find.text('2'), findsNothing);
      expect(find.byType(AnimeProgressLine), findsNothing);
      expect(workspace.reads.last, {'ep:main:1', 'ep:main:3'});
      expect(plays, isEmpty);
      await tester.tap(find.text('3'));
      expect(plays, [('road:1', 'ep:main:3')]);
      await tester.tap(find.byTooltip('定位当前集'));
      await tester.pumpAndSettle();
      expect(find.text('2'), findsOneWidget);
      await tester.tap(find.text('自动播放下一集'));
      expect(toggles, [false]);
    });

    testWidgets('工作区替换后重读当前段，旧进度晚到不能覆盖新记录', (tester) async {
      final first = road(0, [episode(1), episode(2)]);
      final args = AnimePlayerArgs.online(
        subject: _subject,
        episode: first.episodes.first,
        sources: [first],
        current: first,
      );
      final pending = workspace.progress = Completer<Map<String, AnimeWatchProgress?>>();
      await mount(tester, args);
      expect(workspace.reads, hasLength(1));
      expect(find.byType(AnimeProgressLine), findsNothing);
      final original = tester.state(find.byType(AnimePlayerEpisodesPanel));
      workspace = _PanelWorkspace();
      await mount(tester, args);
      expect(tester.state(find.byType(AnimePlayerEpisodesPanel)), same(original));
      expect(workspace.reads, hasLength(1));
      expect(find.byType(AnimeProgressLine), findsOneWidget);
      pending.complete({});
      await tester.pumpAndSettle();
      expect(tester.widget<AnimeProgressLine>(find.byType(AnimeProgressLine)).value, .5);
    });

    testWidgets('50 集分页自动选中当前段，定位滚到当前集，单线不带箭头，无痕不读取进度', (tester) async {
      final first = road(0, List.generate(110, (i) => episode(i + 1)));
      await mount(
        tester,
        AnimePlayerArgs.online(subject: _subject, episode: first.episodes[98], sources: [first], current: first),
        incognito: true,
        height: 284,
      );
      expect(find.text('99').hitTestable(), findsOneWidget);
      expect(find.text('1'), findsNothing);
      expect(find.byWidgetPredicate((w) => w is CampusIcon && w.icon == CampusIcons.next), findsNothing);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 1600));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1–50'));
      await tester.pumpAndSettle();
      expect(find.text('1'), findsOneWidget);
      await tester.tap(find.byTooltip('切换为列表'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('定位当前集'));
      await tester.pumpAndSettle();
      expect(find.text('第 99 集').hitTestable(), findsOneWidget);
      expect(workspace.reads, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('带完整标题的正片，网格按集号排版，列表补齐标题', (tester) async {
      final first = road(0, [
        for (int n = 1; n <= 8; n++)
          AnimeEpisode(
            subjectId: _subject.subjectId,
            seasonId: 'season',
            episodeId: 'ep:main:$n',
            episodeNumber: n.toDouble(),
            titleCn: '很长的合成分集标题$n',
          ),
      ]);
      await mount(
        tester,
        AnimePlayerArgs.online(subject: _subject, episode: first.episodes.first, sources: [first], current: first),
      );
      expect(tester.getCenter(find.text('1')).dy, tester.getCenter(find.text('4')).dy);
      expect(find.byTooltip('第 2 集 · 很长的合成分集标题2'), findsOneWidget);
      await tester.tap(find.byTooltip('切换为列表'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('第 2 集 · 很长的合成分集标题2'));
      expect(plays, [('road:0', 'ep:main:2')]);
    });

    testWidgets('离线缺集标未下载且不可播，不展示批量缓存', (tester) async {
      AnimePlayerDownload file(int n) =>
          AnimePlayerDownload(taskKey: 'task$n', sourceId: 'a', roadKey: 'road:0', path: '/private/$n/video.mp4');
      final args = AnimePlayerArgs.offline(
        subject: _subject,
        episode: episode(1),
        download: file(1),
        otherDownloads: {episode(3): file(3)},
      );
      await mount(tester, args);
      expect(animeOfflineGap(episode(1), episode(3)), isTrue);
      expect(animeOfflineGap(episode(1), episode(2)), isFalse);
      expect(find.text('未下载'), findsOneWidget);
      expect(find.byTooltip('批量缓存'), findsNothing);
      await tester.tap(find.text('2'));
      expect(plays, isEmpty);
      await tester.tap(find.text('3'));
      expect(plays, [('road:0', 'ep:main:3')]);
      expect(tester.takeException(), isNull);
    });

    for (final incognito in [false, true]) {
      testWidgets('批量缓存跨段保留原始下标，成品按副线与摘要匹配，无痕=$incognito', (tester) async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final indexed = _IndexedPanelWorkspace();
        workspace = indexed;
        final service = AnimeService(workspace: workspace);
        addTearDown(service.dispose);
        final digest = animeSourceRefDigest('selected');
        final second = road(1, List.generate(53, (i) => episode(i + 1)), digest: digest);
        final args = AnimePlayerArgs.online(
          subject: _subject,
          episode: second.episodes.first,
          sources: [second],
          current: second,
        );
        final original = rule.AnimeRuleRoad('副线', [
          for (var i = 1; i <= 53; i++)
            rule.AnimeRuleEpisode('第$i集', '', i.toDouble(), rule.AnimeEpisodeKind.regular),
        ]);
        final submitted = <(int, int)>[];
        Finder cell(int i) => find.byKey(ValueKey((0, i)));
        String label(int i) => tester.widget<Semantics>(cell(i)).properties.label!;
        await AnimePlayingRoad.attach(
          service,
          (index, item) => AnimePlayLaunchRequest(
            subject: _subject,
            sourceId: second.sourceId,
            seasonId: 'season',
            sourceRef: 'selected',
            roadIndex: index,
            episodeIndex: item,
            road: original,
          ),
          (road, index) async {
            submitted.add((road, index));
            return true;
          },
          () async {
            await mount(tester, args, service: service, incognito: incognito);
            await tester.tap(find.byTooltip('批量缓存'));
            await tester.pumpAndSettle();
            expect(label(0), contains('目标集'));
            expect(label(0), isNot(contains('已下载')));
            expect(label(1), contains('已下载'));
            expect(label(1), incognito ? isNot(contains('看过')) : contains('看过'));
            expect(find.byTooltip('第2集'), findsOneWidget);
            expect(find.text('2'), findsOneWidget);
            final line = find.descendant(of: cell(1), matching: find.byType(AnimeProgressLine));
            if (incognito) {
              expect(line, findsNothing);
            } else {
              expect(tester.widget<AnimeProgressLine>(line).value, .5);
            }
            await tester.tap(cell(2));
            await tester.pumpAndSettle();
            await tester.tap(find.text('51–53'));
            await tester.pumpAndSettle();
            expect(indexed.checks, contains(('s', 'ep:main:53', 'source', 'road:1', digest)));
            expect(indexed.checks.map((key) => key.$4).toSet(), {'road:1'});
            expect(indexed.checks.map((key) => key.$5).toSet(), {digest});
            if (incognito) {
              expect(indexed.reads, isEmpty);
            } else {
              expect(indexed.reads, [
                {for (int i = 1; i <= 50; i++) 'ep:main:$i'},
                {'ep:main:51', 'ep:main:52', 'ep:main:53'},
              ]);
            }
            await tester.tap(cell(52));
            await tester.pumpAndSettle();
            await tester.tap(find.textContaining('加入下载'));
            await tester.pumpAndSettle();
            expect(submitted, [(1, 0), (1, 2), (1, 52)]);
            expect(plays, isEmpty);
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      });
    }

    testWidgets('批量缓存只提交搜源时授权的原始线路和集号，播放退出后释放入口', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final service = AnimeService(workspace: workspace);
      addTearDown(service.dispose);
      final second = road(1, [episode(1), episode(2)]);
      final args = AnimePlayerArgs.online(
        subject: _subject,
        episode: second.episodes.first,
        sources: [second],
        current: second,
      );
      final submitted = <(int, int)>[];
      for (final (key, road, state) in [
        ('queued', 'road:1', AnimeDownloadState.queued),
        ('unrelated', 'road:0', AnimeDownloadState.completed),
      ]) {
        workspace.tasks.add(AnimeDownloadItem(
          taskKey: key,
          subject: _subject,
          episodeId: 'ep:main:2',
          episodeTitle: '正片乙',
          sourceId: second.sourceId,
          roadKey: road,
          state: state,
        ));
      }
      const original = rule.AnimeRuleRoad('副线', [
        rule.AnimeRuleEpisode('正片甲', '', 1, rule.AnimeEpisodeKind.regular),
        rule.AnimeRuleEpisode('正片乙', '', 2, rule.AnimeEpisodeKind.regular),
      ]);
      await AnimePlayingRoad.attach(
        service,
        (index, item) => AnimePlayLaunchRequest(
          subject: _subject,
          sourceId: second.sourceId,
          seasonId: 'season',
          sourceRef: 'selected',
          roadIndex: index,
          episodeIndex: item,
          road: original,
        ),
        (road, index) async {
          submitted.add((road, index));
          return true;
        },
        () async {
          await mount(tester, args, service: service);
          await tester.tap(find.byTooltip('批量缓存'));
          await tester.pumpAndSettle();
          expect(find.byTooltip('正片乙'), findsOneWidget);
          final cell = find.byKey(const ValueKey((0, 1)));
          expect(tester.widget<Semantics>(cell).properties.label, isNot(contains('已下载')));
          await tester.tap(cell);
          await tester.pumpAndSettle();
          await tester.tap(find.textContaining('加入下载'));
          await tester.pumpAndSettle();
          expect(submitted, [(1, 0), (1, 1)]);
          expect(plays, isEmpty);
          expect(find.byTooltip('批量缓存'), findsOneWidget);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
      await mount(tester, args, service: service);
      expect(find.byTooltip('批量缓存'), findsNothing);
    });
  });
}
