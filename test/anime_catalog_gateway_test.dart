import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';

http.Response _reply(Object value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), 200);

AnimeBangumiClient _client(
  FutureOr<http.Response> Function(http.Request) respond, {
  FutureOr<bool> Function()? guard,
  AnimeBangumiHostMode hostMode = AnimeBangumiHostMode.auto,
  String mirror = '',
  String? token,
  String pin = '',
  EndpointRouteHub? hub,
}) {
  final client = AnimeBangumiClient(
    client: MockClient((req) async => respond(req)),
    onBeforeRequest: guard,
    hostMode: hostMode,
    mirror: mirror,
    accessToken: token,
    pinnedApiCandidate: pin,
    routeHub: hub,
    now: () => DateTime.utc(2026, 9, 30, 20),
  );
  addTearDown(client.close);
  return client;
}

Matcher _error(AnimeGatewayError code) =>
    throwsA(isA<AnimeCatalogFailure>().having((e) => e.code, '分类', code));

const _edge = String.fromEnvironment('SUPERXD_ANIME_BANGUMI_MIRROR');
final _edgeHost = _edge.isEmpty ? null : Uri.parse(_edge).host;

void main() {
  test('大陆优先只提升已验证的条目查询，搜索、评论及分集按自身能力选线', () async {
    final calls = <http.Request>[];
    final client = _client((request) {
      calls.add(request);
      return switch (request.url.path) {
        '/v0/subjects/7' => _reply({'id': 7}),
        '/p1/characters/8' => _reply({'id': 8}),
        '/p1/calendar' => _reply({'1': <Object>[]}),
        _ => _reply([]),
      };
    }, hostMode: AnimeBangumiHostMode.mainlandFirst, mirror: 'https://proxy.example', token: 'sample');
    expect(client.catalogSnapshot.currentCandidateId, BangumiCandidate.builtin);
    final page = await client.searchSubjects(AnimeBangumiSearchQuery.parse('id:7'));
    expect(page.single.id, 7);
    expect(page.source, AnimeCatalogSource.mirror);
    await client.fetchCharacterDetail(8);
    await client.fetchTrending();
    await client.fetchByTag('夏');
    await client.fetchSubjectCharacters(7);
    await client.fetchSubjectStaff(7);
    await client.fetchEpisodes(7);
    await client.fetchRelationGraph(7);
    await client.fetchSubjectComments(7);
    await client.fetchCharacterComments(8);
    await client.fetchEpisodeComments(9);
    await client.fetchCurrentCalendar();
    expect(calls.map((r) => '${r.url.host}${r.url.path}'), [
      'api.bgmapi.com/v0/subjects/7',
      'next.bgm.tv/p1/characters/8',
      'next.bgm.tv/p1/trending/subjects',
      'api.bgm.tv/v0/search/subjects',
      'api.bgm.tv/v0/subjects/7/characters',
      'api.bgm.tv/v0/subjects/7/persons',
      'api.bgm.tv/v0/episodes',
      'api.bgm.tv/v0/subjects/7/subjects',
      'next.bgm.tv/p1/subjects/7/comments',
      'next.bgm.tv/p1/characters/8/comments',
      'next.bgm.tv/p1/episodes/9/comments',
      'next.bgm.tv/p1/calendar',
    ]);
    expect(calls.first.headers['authorization'], isNull);
    expect(calls.first.headers['cookie'], isNull);
    expect(calls[3].method, 'POST');
  });

  test('手选受能力、分页和仅官方约束，清空或配置失效恢复自动', () async {
    final calls = <http.Request>[];
    const proxy = 'https://proxy.example';
    final client = _client((request) {
      calls.add(request);
      return _reply([]);
    }, mirror: proxy, pin: BangumiCandidate.custom, token: 'sample');
    expect(client.catalogSnapshot.selectionOrigin, EndpointSelectionOrigin.manual);
    await client.fetchTrending();
    await client.fetchTrending(offset: 3, source: AnimeCatalogSource.next);
    await client.fetchSubjectComments(3);
    client.configure(hostMode: AnimeBangumiHostMode.auto,
        mirror: proxy, pinnedApiCandidate: BangumiCandidate.next);
    await client.fetchTrending(offset: 3, source: AnimeCatalogSource.mirror);
    await client.fetchEpisodes(3);
    client.configure(hostMode: AnimeBangumiHostMode.official,
        mirror: proxy, pinnedApiCandidate: BangumiCandidate.custom);
    expect(client.catalogSnapshot.selectionOrigin, EndpointSelectionOrigin.auto);
    expect(client.supportsCandidate(BangumiCandidate.custom), isTrue);
    await client.fetchTrending();
    client.configure(hostMode: AnimeBangumiHostMode.auto, mirror: proxy, pinnedApiCandidate: '');
    await client.fetchTrending();
    client.configure(hostMode: AnimeBangumiHostMode.auto, mirror: '', pinnedApiCandidate: BangumiCandidate.custom);
    expect(client.supportsCandidate(BangumiCandidate.custom), isFalse);
    await client.fetchTrending();
    expect(calls.map((r) => r.url.host), [
      'proxy.example', 'next.bgm.tv', 'next.bgm.tv', 'api.bgm.tv',
      'api.bgm.tv', 'next.bgm.tv', 'next.bgm.tv', 'next.bgm.tv',
    ]);
    expect(calls.first.headers['authorization'], isNull);
    expect(calls[3].method, 'POST');
    expect(() => client.configure(hostMode: AnimeBangumiHostMode.auto, mirror: '', pinnedApiCandidate: 'invalid'),
        _error(AnimeGatewayError.invalidInput));
  });

  test('只有同操作同协议的健康证据可改变默认次序，手选与网络换代优先', () async {
    final hub = EndpointRouteHub();
    addTearDown(hub.dispose);
    final hosts = <String>[];
    final client = _client((req) {
      hosts.add(req.url.host);
      return _reply([]);
    }, hub: hub);
    EndpointRouteKey key(String id) => EndpointRouteKey(
        scope: EndpointScope.animeBangumi, serviceId: 'bangumi', groupId: 'catalog',
        candidateId: id, networkGeneration: hub.networkGeneration, operation: 'episodes', protocol: 'v0');
    hub.record(key(BangumiCandidate.api), rttMs: 420, evidence: EndpointEvidenceLevel.contentVerified);
    hub.record(key(BangumiCandidate.builtin), rttMs: 180, evidence: EndpointEvidenceLevel.contentVerified);
    await client.fetchEpisodes(1);
    await client.fetchSubjectStaff(1);
    client.configure(hostMode: AnimeBangumiHostMode.auto, mirror: '', pinnedApiCandidate: BangumiCandidate.api);
    await client.fetchEpisodes(2);
    client.configure(hostMode: AnimeBangumiHostMode.auto, mirror: '');
    hub.onNetworkChanged();
    await client.fetchEpisodes(3);
    expect(hosts, ['api.bgmapi.com', 'api.bgm.tv', 'api.bgm.tv', 'api.bgm.tv']);
  });

  test('自选地址与官方 next 重合时仍用手选身份和公开头，分页协议保持 p1', () async {
    final calls = <http.Request>[];
    final client = _client((request) {
      calls.add(request);
      return _reply([{'id': 8}]);
    }, mirror: 'https://next.bgm.tv/', pin: BangumiCandidate.custom, token: 'sample');
    final first = await client.fetchTrending(limit: 1);
    expect(first.source, AnimeCatalogSource.next);
    await client.fetchTrending(limit: 1, offset: first.nextOffset, source: first.source);
    expect(calls.map((r) => r.url.path), ['/p1/trending/subjects', '/p1/trending/subjects']);
    expect(calls.every((r) => r.headers['authorization'] == null && r.headers['cookie'] == null), isTrue);
    expect(client.catalogSnapshot.currentCandidateId, BangumiCandidate.custom);
  });

  test('策略等待、私网拒绝、验证、鉴权、限流和非临时 HTTP 均在原站停止', () async {
    for (final (status, body, cause) in [
      (401, '', EndpointFailureClass.authRejected),
      (403, '', EndpointFailureClass.authRejected),
      (403, 'forbidden', EndpointFailureClass.authRejected),
      (429, '', EndpointFailureClass.rateLimited),
      (404, '', EndpointFailureClass.notFound),
      (501, '', EndpointFailureClass.httpRejected),
      (200, '<html>captcha</html>', EndpointFailureClass.challengeRequired),
      (503, 'captcha', EndpointFailureClass.challengeRequired),
      (0, '', EndpointFailureClass.privateHostDenied),
      (-1, '', EndpointFailureClass.localQueueExhausted),
      (-2, '', EndpointFailureClass.policyDenied),
    ]) {
      var requests = 0, checks = 0;
      final client = _client((request) {
        requests++;
        if (status == 0) throw CampusHttpPrivateAddress(request.url.host);
        return http.Response(body, status, headers: status == 200 ? {'cf-mitigated': 'challenge'} : const {});
      }, guard: () {
        checks++;
        if (status == -1) throw TimeoutException('策略等待超时');
        return status != -2;
      });
      await expectLater(client.fetchSubjectDetail(1),
          throwsA(isA<AnimeGatewayException>().having((e) => e.failureClass, '失败原因', cause)));
      expect(checks, 1);
      expect(requests, status < 0 ? 0 : 1);
    }
  });

  test('验证响应即使附带同源规范化跳转也立即停止，测速与真实请求都不跟随或换线', () async {
    final calls = <Uri>[];
    final client = _client((request) {
      calls.add(request.url);
      if (request.url.path.endsWith('/')) throw const SocketException('意外跳转');
      return http.Response('', 302, headers: {
        'cf-mitigated': 'challenge', 'location': '${request.url.path}/',
      });
    });
    await expectLater(client.fetchSubjectDetail(8), throwsA(isA<AnimeGatewayException>()
        .having((e) => e.failureClass, '验证', EndpointFailureClass.challengeRequired)));
    await client.probeCatalogCandidate(BangumiCandidate.next, Completer<void>().future);
    expect(calls.map((u) => u.toString()), List.filled(2, 'https://next.bgm.tv/p1/subjects/8'));
    expect(client.catalogSnapshot.candidates.first.failureClass, EndpointFailureClass.challengeRequired);
  });

  test('主动测速不带凭据且绕过缓存，不覆盖已有原文；仅官方禁止自选、内置与编译期镜像', () async {
    final hub = EndpointRouteHub();
    addTearDown(hub.dispose);
    final calls = <http.Request>[];
    var changes = 0;
    final listener = hub.changes.listen((_) => changes++);
    addTearDown(listener.cancel);
    final client = _client((req) {
      calls.add(req);
      return _reply({'id': 8, 'name': '样本${calls.length}'});
    }, mirror: 'https://proxy.example', hub: hub, token: 'sample');
    final cancel = Completer<void>();
    expect((await client.fetchSubjectDetail(8)).name, '样本1');
    await Future<void>.delayed(Duration.zero);
    expect(changes, 1);
    await client.fetchSubjectDetail(8);
    await Future<void>.delayed(Duration.zero);
    expect(changes, 1, reason: '缓存命中不采集健康');
    Future<void> probeAll() => Future.wait([
      for (final row in client.catalogSnapshot.candidates) client.probeCatalogCandidate(row.candidateId, cancel.future),
    ]);
    await probeAll();
    expect(calls.first.headers['authorization'], 'Bearer sample');
    expect(calls.skip(1).map((r) => r.url.host), unorderedEquals([
      'next.bgm.tv', 'api.bgm.tv', 'api.bgmapi.com', 'proxy.example', ?_edgeHost,
    ]));
    expect(calls.skip(1).every((r) => r.headers['authorization'] == null && r.headers['cookie'] == null), isTrue);
    expect(client.catalogSnapshot.candidates.every((row) => row.evidence == EndpointEvidenceLevel.contentVerified), isTrue);
    expect((await client.fetchSubjectDetail(8)).name, '样本1');
    calls.clear();
    client.configure(hostMode: AnimeBangumiHostMode.official,
        mirror: 'https://proxy.example', pinnedApiCandidate: BangumiCandidate.builtin);
    await probeAll();
    expect(calls.map((r) => r.url.host), unorderedEquals(['next.bgm.tv', 'api.bgm.tv']));
    expect(calls.every((r) => r.headers['authorization'] == null), isTrue);
    expect(changes, greaterThan(1));
  });

  test('测速与真实请求共用策略门禁，配置变化中断旧探测，迟到结果无效', () async {
    final started = Completer<void>();
    final reply = Completer<http.Response>();
    var allowed = false, sent = 0;
    final client = _client((req) {
      sent++;
      started.complete();
      return reply.future;
    }, guard: () => allowed);
    final cancel = Completer<void>();
    await client.probeCatalogCandidate(BangumiCandidate.builtin, cancel.future);
    expect(sent, 0);
    allowed = true;
    final probe = client.probeCatalogCandidate(BangumiCandidate.builtin, cancel.future);
    await started.future;
    client.configure(hostMode: AnimeBangumiHostMode.official, mirror: '');
    await probe.timeout(const Duration(seconds: 1));
    reply.complete(_reply({'id': 8}));
    client.configure(hostMode: AnimeBangumiHostMode.auto, mirror: '');
    await Future<void>.delayed(Duration.zero);
    final row = client.catalogSnapshot.candidates.singleWhere((r) => r.candidateId == BangumiCandidate.builtin);
    expect(row.isProbing, isFalse);
    expect(row.status, EndpointHealthStatus.blocked);
    expect(sent, 1);
  });

  test('已取消的探测不派发请求，不留下失败读数', () async {
    var sent = 0;
    final client = _client((request) {
      sent++;
      return _reply({'id': 8});
    });
    await client.probeCatalogCandidate(BangumiCandidate.api, Future<void>.value());
    expect(sent, 0);
    final row = client.catalogSnapshot.candidates.singleWhere((r) => r.candidateId == BangumiCandidate.api);
    expect(row.status, EndpointHealthStatus.unknown);
    expect(row.probedAt, isNull);
  });

  test('首选入口超时后快速切换，迟到的响应不影响下一次请求', () async {
    final pending = Completer<http.Response>();
    final hosts = <String>[];
    final client = _client((req) {
      hosts.add(req.url.host);
      if (req.url.host == 'next.bgm.tv') return pending.future;
      return _reply([
        {'id': 1},
      ]);
    });
    final result = await client.fetchTrending().timeout(
      const Duration(seconds: 10),
    );
    expect(hosts, ['next.bgm.tv', 'api.bgm.tv']);
    expect(result.single.id, 1);
    pending.complete(
      _reply([
        {'id': 2},
      ]),
    );
    await Future<void>.delayed(Duration.zero);
    expect((await client.fetchTrending()).single.id, 1);
    expect(hosts, hasLength(2));
  });

  test('趋势下一页不跨协议或访问未核实的 p1 镜像，内置主机即便自填也不接收评论', () async {
    final calls = <Uri>[];
    final client = _client((req) {
      calls.add(req.url);
      if (req.url.host == 'proxy.example') return _reply([]);
      return http.Response('', 503);
    }, mirror: 'https://proxy.example/bgm');
    await expectLater(
      client.fetchTrending(offset: 24, source: AnimeCatalogSource.next),
      _error(AnimeGatewayError.http),
    );
    expect(calls.single.path, '/p1/trending/subjects');
    expect(calls.last.queryParameters['offset'], '24');
    calls.clear();
    client.configure(
      hostMode: AnimeBangumiHostMode.apiFirst,
      mirror: 'https://api.bgmapi.com/prefix',
    );
    await expectLater(
      client.fetchEpisodeComments(3),
      _error(AnimeGatewayError.http),
    );
    expect(calls.single.host, 'next.bgm.tv');
  });

  test('两条官方路径都不可达后，内置镜像只承接公开 v0 与日历，各操作独立记录', () async {
    final calls = <http.Request>[];
    final client = _client((req) {
      calls.add(req);
      if (req.url.host == 'next.bgm.tv' || req.url.host == _edgeHost) {
        throw TimeoutException('超时');
      }
      if (req.url.host == 'api.bgm.tv') return http.Response('', 502);
      return _reply(switch (req.url.path) {
        '/v0/search/subjects' => {
          'total': 2,
          'data': [
            {'id': 1, 'air_weekday': 1},
          ],
        },
        '/v0/subjects/1' || '/v0/characters/1' => {'id': 1},
        _ => [],
      });
    }, token: 'sample');
    final first = await client.fetchTrending(limit: 1);
    expect(first.source, AnimeCatalogSource.mirror);
    expect(calls.map((req) => req.url.host), [
      'next.bgm.tv',
      'api.bgm.tv',
      ?_edgeHost,
      'api.bgmapi.com',
    ]);
    final start = calls.length - 1;
    await client.fetchTrending(
      limit: 1,
      offset: first.nextOffset,
      source: first.source,
    );
    expect(calls.last.url.queryParameters['offset'], '1');
    expect(
      (await client.fetchCurrentCalendar()).source,
      AnimeCatalogSource.mirror,
    );
    expect((await client.fetchByTag('合成')).source, AnimeCatalogSource.mirror);
    expect(
      (await client.fetchSeasonCalendar(2026, 1)).source,
      AnimeCatalogSource.mirror,
    );
    expect(
      (await client.searchSubjects(AnimeBangumiSearchQuery.parse('id:1')))
          .source,
      AnimeCatalogSource.mirror,
    );
    expect((await client.fetchSubjectDetail(1)).id, 1);
    expect((await client.fetchCharacterDetail(1)).id, 1);
    expect((await client.fetchEpisodes(1)).source, AnimeCatalogSource.mirror);
    await client.fetchSubjectCharacters(1);
    await client.fetchSubjectStaff(1);
    await client.fetchRelationGraph(1);
    expect(calls.skip(start).where((r) => r.url.host == 'api.bgmapi.com').map((r) => r.url.path), [
      '/v0/search/subjects',
      '/v0/search/subjects',
      '/calendar',
      '/v0/search/subjects',
      '/v0/search/subjects',
      '/v0/search/subjects',
      '/v0/subjects/1',
      '/v0/characters/1',
      '/v0/episodes',
      '/v0/subjects/1/characters',
      '/v0/subjects/1/persons',
      '/v0/subjects/1/subjects',
    ]);
    expect(calls.where((r) => r.url.host == 'next.bgm.tv').map((r) => r.url.path), [
      '/p1/trending/subjects', '/p1/calendar', '/p1/subjects/1', '/p1/characters/1',
    ]);
    expect(calls.where((r) => r.url.host == 'api.bgm.tv').map((r) => r.url.path), containsAll([
      '/v0/episodes', '/v0/subjects/1/characters', '/v0/subjects/1/persons', '/v0/subjects/1/subjects',
    ]));
    for (final call in calls.where((r) => !r.url.host.endsWith('.bgm.tv'))) {
      expect(call.headers['authorization'], isNull);
      expect(call.headers['cookie'], isNull);
    }
    await expectLater(
      client.fetchEpisodeComments(1),
      _error(AnimeGatewayError.timeout),
    );
    expect(calls.last.url.host, 'next.bgm.tv');
  });

  test('自选镜像保留多级路径、端口和分页，三种评论只走官方 p1', () async {
    const prefix = 'https://proxy.example:8443/catalog/bgm';
    expect(AnimeBangumiClient.validateMirror('  $prefix///  '), prefix);
    final calls = <http.Request>[];
    final client = _client(
      (req) {
        calls.add(req);
        if (req.url.host != 'proxy.example') return http.Response('', 503);
        return _reply(req.url.path.endsWith('/8') ? {'id': 8} : []);
      },
      mirror: '$prefix/',
      token: 'sample',
    );
    await client.fetchByTag('春', offset: 12);
    expect(
      calls.last.url.toString(),
      '$prefix/v0/search/subjects?limit=24&offset=12',
    );
    expect(calls.last.method, 'POST');
    expect(jsonDecode(calls.last.body)['filter']['tag'], ['春']);
    await client.fetchCurrentCalendar();
    expect(calls.last.url.toString(), '$prefix/calendar');
    expect((await client.fetchSubjectDetail(8)).id, 8);
    expect((await client.fetchCharacterDetail(8)).id, 8);
    await expectLater(client.fetchSubjectComments(8), _error(AnimeGatewayError.http));
    await expectLater(client.fetchCharacterComments(8), _error(AnimeGatewayError.http));
    await expectLater(client.fetchEpisodeComments(8), _error(AnimeGatewayError.http));
    final mirrors = calls.where((r) => r.url.host == 'proxy.example');
    expect(mirrors.map((r) => r.url.path), [
      '/catalog/bgm/v0/search/subjects',
      '/catalog/bgm/calendar',
      '/catalog/bgm/v0/subjects/8',
      '/catalog/bgm/v0/characters/8',
    ]);
    expect(mirrors.every((r) => r.headers['Authorization'] == null), isTrue);
    expect(calls.where((r) => r.url.host == 'next.bgm.tv').map((r) => r.url.path), [
      '/p1/calendar', '/p1/subjects/8', '/p1/characters/8',
      '/p1/subjects/8/comments', '/p1/characters/8/comments', '/p1/episodes/8/comments',
    ]);
    calls.clear();
    client.configure(hostMode: AnimeBangumiHostMode.official, mirror: prefix);
    await expectLater(client.fetchTrending(), _error(AnimeGatewayError.http));
    await expectLater(
      client.fetchSubjectDetail(8),
      _error(AnimeGatewayError.http),
    );
    await expectLater(client.fetchByTag('春'), _error(AnimeGatewayError.http));
    await expectLater(
      client.fetchCharacterComments(8),
      _error(AnimeGatewayError.http),
    );
    expect(calls.map((r) => r.url.host), [
      'next.bgm.tv',
      'api.bgm.tv',
      'next.bgm.tv',
      'api.bgm.tv',
      'api.bgm.tv',
      'next.bgm.tv',
    ]);
  });

  test('仅官方不接受跳向镜像的重定向，安全拒绝后不换线', () async {
    final calls = <Uri>[];
    final client = _client(
      (req) {
        calls.add(req.url);
        if (req.url.host == 'next.bgm.tv') {
          return http.Response(
            '',
            302,
            headers: {'location': 'https://proxy.example/p1/subjects/1'},
          );
        }
        return _reply({'id': 1});
      },
      hostMode: AnimeBangumiHostMode.official,
      mirror: 'https://proxy.example',
    );
    await expectLater(client.fetchSubjectDetail(1), throwsA(isA<AnimeGatewayException>()
        .having((e) => e.failureClass, '安全策略', EndpointFailureClass.policyDenied)));
    expect(calls.single.toString(), 'https://next.bgm.tv/p1/subjects/1');
  });

  test('公开镜像仅承接白名单协议，不跟随跳转去账号、评论或其他站点', () async {
    for (final path in [
      '/oauth/authorize',
      '/v0/me',
      '/p1/subjects/2/comments',
      'https://other.example/',
    ]) {
      final calls = <Uri>[];
      final client = _client((req) {
        calls.add(req.url);
        if (req.url.host == 'api.bgmapi.com') {
          return http.Response('', 302, headers: {'location': path});
        }
        return http.Response('', 503);
      }, token: 'sample');
      await expectLater(
        client.fetchEpisodes(2),
        _error(AnimeGatewayError.http),
      );
      expect(calls.where((u) => !u.path.endsWith('/v0/episodes')), isEmpty);
    }
  });

  test('条目和角色详情分别从官方 p1、v0 切换到兼容的公开路由，失败不写缓存', () async {
    for (final character in [false, true]) {
      var offline = true;
      final hosts = <String>[];
      final client = _client((req) {
        hosts.add(req.url.host);
        if (offline) throw http.ClientException('断开', req.url);
        if (req.url.host != 'api.bgmapi.com') throw const SocketException('断开');
        expect(req.url.path, character ? '/v0/characters/2' : '/v0/subjects/2');
        return _reply({'id': 2});
      });
      Future<int> detail() async => character
          ? (await client.fetchCharacterDetail(2)).id
          : (await client.fetchSubjectDetail(2)).id;
      await expectLater(detail(), _error(AnimeGatewayError.network));
      final chain = ['next.bgm.tv', 'api.bgm.tv', ?_edgeHost, 'api.bgmapi.com'];
      expect(hosts, chain);
      hosts.clear();
      offline = false;
      expect(await detail(), 2);
      expect(await detail(), 2);
      expect(hosts, chain);
    }
  });

  test('详情断网后备用站返回坏 JSON 或错番均拒收，下次可恢复且只缓存正确条目', () async {
    final calls = <String>[];
    var round = 0;
    final client = _client((req) {
      calls.add(req.url.host);
      if (req.url.host == 'next.bgm.tv') throw http.ClientException('断开');
      if (req.url.host == 'api.bgm.tv') round++;
      return switch (round) {
        1 => throw http.ClientException('断开'),
        2 => http.Response('<html>', 200),
        3 => _reply({'id': 2}),
        _ => _reply({'id': 1}),
      };
    });
    await expectLater(
      client.fetchSubjectDetail(1),
      _error(AnimeGatewayError.network),
    );
    expect(calls, ['next.bgm.tv', 'api.bgm.tv', ?_edgeHost, 'api.bgmapi.com']);
    calls.clear();
    for (var i = 0; i < 2; i++) {
      await expectLater(
        client.fetchSubjectDetail(1),
        _error(AnimeGatewayError.invalidResponse),
      );
    }
    expect((await client.fetchSubjectDetail(1)).id, 1);
    expect((await client.fetchSubjectDetail(1)).id, 1);
    expect(calls, [
      'next.bgm.tv', 'api.bgm.tv', 'api.bgm.tv', 'api.bgm.tv', // 连续两次失败后 p1 熔断。
    ]);
  });

  test('仅有 v0 的接口冷启动也会切换，镜像失效后恢复官方，解析失败不轮询', () async {
    for (final (index, fetch) in <Future<Object> Function(AnimeBangumiClient)>[
      (c) => c.searchSubjects(AnimeBangumiSearchQuery.parse('春')),
      (c) => c.fetchSeasonCalendar(2026, 1),
      (c) => c.fetchEpisodes(2),
      (c) => c.fetchSubjectStaff(2),
      (c) => c.fetchSubjectCharacters(2),
      (c) => c.fetchRelationGraph(2),
    ].indexed) {
      final hosts = <String>[];
      final client = _client((r) {
        hosts.add(r.url.host);
        if (hosts.length == 1) throw http.ClientException('断开');
        if (hosts.length == 3) return http.Response('', 503);
        if (hosts.length == 5) return http.Response('bad', 200);
        return _reply([]);
      });
      await fetch(client);
      await client.fetchByTag('夏');
      await expectLater(
        client.fetchByTag('冬'),
        _error(AnimeGatewayError.invalidResponse),
      );
      final backup = _edgeHost ?? 'api.bgmapi.com';
      // 关键词、标签与季历共用搜索，分集、人员、角色与关联不影响搜索。
      if (index < 2) {
        expect(hosts, ['api.bgm.tv', backup, backup, 'api.bgm.tv', 'api.bgm.tv']);
      } else {
        expect(hosts, ['api.bgm.tv', backup, 'api.bgm.tv', backup, backup]);
      }
    }
  });

  test('编译期镜像位于公开兜底之前，沿用同一前缀与认证隔离', () async {
    final calls = <http.Request>[];
    final client = _client(
      (r) {
        calls.add(r);
        return http.Response('', 503);
      },
      token: 'sample',
      mirror: 'https://proxy.example/bgm',
    );
    await expectLater(client.fetchEpisodes(1), _error(AnimeGatewayError.http));
    expect(calls.map((r) => r.url.toString().split('?').first), [
      'https://api.bgm.tv/v0/episodes',
      'https://proxy.example/bgm/v0/episodes',
      if (_edge.isNotEmpty)
        '${AnimeBangumiClient.validateMirror(_edge)}/v0/episodes',
      'https://api.bgmapi.com/v0/episodes',
    ]);
    expect(
      calls.skip(1).every((r) => r.headers['authorization'] == null),
      isTrue,
    );
  });

  test('本机分级同时控制检索请求、热门和放送表，切换时刷新缓存且保留普通条目', () async {
    final seen = <Object?>[];
    const rows = [
      {'id': 1, 'type': 2, 'nsfw': false},
      {'id': 2, 'type': 2, 'nsfw': true},
      {'id': 3, 'type': 1, 'nsfw': true},
    ];
    final client = _client((request) {
      if (request.method == 'POST') {
        seen.add(jsonDecode(request.body)['filter']['nsfw']);
      }
      if (request.url.path == '/p1/calendar') return _reply({'1': rows});
      return _reply({'data': rows});
    });
    final query = AnimeBangumiSearchQuery.parse('nsfw:true');
    for (final show in [false, true, false]) {
      client.configure(
        hostMode: AnimeBangumiHostMode.auto,
        mirror: '',
        showNsfw: show,
      );
      final expected = [1, if (show) 2];
      final search = await client.searchSubjects(query);
      expect(search.map((item) => item.id), expected);
      expect(search.nextOffset, 3);
      expect((await client.fetchTrending()).map((item) => item.id), expected);
      final days = await client.fetchCurrentCalendar();
      expect(days[1]!.map((item) => item.id), expected);
    }
    expect(seen, [false, true, false]);
  });

  test('关闭分级展示时撤回旧请求，晚到的响应不进入新目录缓存', () async {
    final sent = Completer<void>();
    final pending = Completer<http.Response>();
    var calls = 0;
    final client = _client((request) {
      if (++calls == 1) {
        sent.complete();
        return pending.future;
      }
      return _reply([
        {'id': 1},
      ]);
    });
    client.configure(
      hostMode: AnimeBangumiHostMode.auto,
      mirror: '',
      showNsfw: true,
    );
    final stale = client.fetchTrending();
    await sent.future;
    client.configure(
      hostMode: AnimeBangumiHostMode.auto,
      mirror: '',
      showNsfw: false,
    );
    pending.complete(
      _reply([
        {'id': 2, 'nsfw': true},
      ]),
    );
    await expectLater(stale, _error(AnimeGatewayError.cancelled));
    expect((await client.fetchTrending()).single.id, 1);
    expect(calls, 2);
  });

  test('本周日历在 HTTP 失败后切换协议，保留一至七日、旧放送资料与新旧字段', () async {
    final calls = <String>[];
    var guards = 0;
    final client = _client((request) {
      calls.add(request.url.toString());
      if (request.url.host == 'next.bgm.tv') return http.Response('', 503);
      return _reply([
        {
          'weekday': {'id': 1},
          'items': [
            'broken',
            {
              'id': 8,
              'air_weekday': 5,
              'air_time': '9:00',
              'air_date': '2026-04-06',
            },
            {'id': 8},
          ],
        },
        null,
        {
          'weekday': {'id': 7},
          'items': [
            {'id': 9, 'nsfw': true},
            {'id': 7, 'name_cn': '周末'},
          ],
        },
      ]);
    }, guard: () => ++guards <= 2);
    final days = await client.fetchCurrentCalendar();
    expect(calls, [
      'https://next.bgm.tv/p1/calendar',
      'https://api.bgm.tv/calendar',
    ]);
    expect(days.source, AnimeCatalogSource.api);
    expect(days.partial, isFalse);
    expect(days.keys, [1, 2, 3, 4, 5, 6, 7]);
    final item = days[1]!.single;
    expect((item.weekday, item.date, item.airTime), (1, '2026-04-06', '09:00'));
    expect(days[7]!.single.nameCn, '周末');
    expect(guards, 2);
  });

  test('热门超时后走近半年热度搜索，以校园日期跨季，继续翻页保持路径', () async {
    final calls = <http.Request>[];
    final client = _client((req) {
      calls.add(req);
      if (req.url.host == 'next.bgm.tv') throw TimeoutException('超时');
      return _reply({
        'total': 12,
        'data': [
          null,
          {'id': 3},
          {'id': 3},
          {'id': 0},
        ],
      });
    });
    final page = await client.fetchTrending(limit: 4);
    expect(page.map((s) => s.id), [3]);
    expect((page.rawCount, page.hasMore, page.nextOffset), (4, true, 4));
    expect(page.source, AnimeCatalogSource.api);
    final fallback = calls.last;
    expect(
      (fallback.method, fallback.url.host, fallback.url.path),
      ('POST', 'api.bgm.tv', '/v0/search/subjects'),
    );
    expect(jsonDecode(fallback.body), {
      'keyword': '',
      'sort': 'heat',
      'filter': {
        'type': [2],
        'nsfw': false,
        'air_date': ['>=2026-04-01', '<=2026-10-01'],
      },
    });
    await client.fetchTrending(offset: page.nextOffset, source: page.source);
    expect(calls.length, 3);
    expect(calls.last.url.host, 'api.bgm.tv');
    expect(calls.last.url.queryParameters['offset'], '4');
  });

  test('网络异常才降级，取消和联网拒绝不走旁路，备用请求再次核对策略', () async {
    var calls = 0;
    var checks = 0;
    final client = _client((request) {
      calls++;
      throw http.ClientException('断开');
    }, guard: () => ++checks == 1);
    await expectLater(client.fetchTrending(), _error(AnimeGatewayError.denied));
    expect((checks, calls), (2, 1));
    await expectLater(
      client.fetchCurrentCalendar(),
      _error(AnimeGatewayError.denied),
    );
    expect((checks, calls), (3, 1));
    await expectLater(
      client.fetchTrending(cancel: Future<void>.value()),
      _error(AnimeGatewayError.cancelled),
    );
    expect((checks, calls), (3, 1));
  });

  test('订阅者只中断自己的请求，撤销自动联网时不影响手动访问', () async {
    final pending = <Completer<http.Response>>[];
    final ready = Completer<void>();
    final client = _client((_) {
      pending.add(Completer<http.Response>());
      if (pending.length == 3) ready.complete();
      return pending.last.future;
    });
    final cancel = Completer<void>();
    final old = client.fetchTrending(cancel: cancel.future);
    final automatic = client.fetchCurrentCalendar(allowed: () => true);
    final current = client.fetchTrending();
    await ready.future;
    cancel.complete();
    await expectLater(old, _error(AnimeGatewayError.cancelled));
    client.cancelAutomatic();
    await expectLater(automatic, _error(AnimeGatewayError.cancelled));
    expect(pending.length, 3);
    for (final response in pending) {
      response.complete(
        _reply([
          {'id': 4},
        ]),
      );
    }
    expect((await current).single.id, 4);
  });

  test('配置镜像只转交已选择的公开目录，认证只走官方，切换官方后绕过镜像', () async {
    final calls = <http.Request>[];
    final client = _client(
      (req) {
        calls.add(req);
        if (req.url.path.contains('calendar')) {
          return _reply(
            req.url.host == 'next.bgm.tv'
                ? {'1': <Object>[]}
                : [
                    {
                      'weekday': {'id': 2},
                      'items': <Object>[],
                    },
                  ],
          );
        }
        return _reply(
          req.url.path.endsWith('/4')
              ? {'id': 4}
              : [
                  {'id': 4},
                ],
        );
      },
      hostMode: AnimeBangumiHostMode.apiFirst,
      mirror: 'https://mirror.example/',
      token: 'sample',
    );
    expect(
      (await client.fetchCurrentCalendar()).source,
      AnimeCatalogSource.mirror,
    );
    expect((await client.fetchTrending()).source, AnimeCatalogSource.mirror);
    await client.fetchByTag('春');
    await client.fetchSubjectDetail(4);
    expect(
      calls
          .take(3)
          .every(
            (r) =>
                r.url.host == 'mirror.example' &&
                !r.headers.containsKey('Authorization'),
          ),
      isTrue,
    );
    expect(calls.last.url.host, 'next.bgm.tv');
    expect(calls.last.headers['authorization'], 'Bearer sample');
    client.configure(
      hostMode: AnimeBangumiHostMode.official,
      mirror: 'https://mirror.example',
    );
    expect(
      (await client.fetchCurrentCalendar()).source,
      AnimeCatalogSource.next,
    );
    expect(calls.last.url.host, 'next.bgm.tv');
    for (final bad in [
      'https://localhost',
      'https://10.0.0.1',
      'https://u@host.example',
      'http://bad.example',
      'https://x.example/?k=1',
      'https://x.example/path#part',
      'https://x.example/path?',
      'https://user:pass@x.example/path',
      'https://127.1/path',
      'https://wsrv.nl',
      'https://other.wsrv.nl',
      'https://images.weserv.nl',
      'https://[fd00::1]/path',
    ]) {
      expect(
        () => AnimeBangumiClient.validateMirror(bad),
        _error(AnimeGatewayError.invalidInput),
      );
    }
  });

  test('官方 API 优先时 429 与 403 均不访问 p1，限流与 403 明确分类', () async {
    final hosts = <String>[];
    final client = _client((req) {
      hosts.add(req.url.host);
      return http.Response(
        '',
        hosts.length == 1 ? 429 : 403,
        headers: {'retry-after': '23'},
      );
    }, hostMode: AnimeBangumiHostMode.apiFirst);
    await expectLater(
      client.fetchTrending(),
      throwsA(
        isA<AnimeCatalogFailure>()
            .having((e) => e.statusCode, 'HTTP', 429)
            .having((e) => e.retryAfter, '重试', const Duration(seconds: 23))
            .having((e) => e.message, '提示', contains('23')),
      ),
    );
    expect(hosts, ['api.bgm.tv']);
    await expectLater(
      client.fetchByTag('夏'),
      throwsA(
        isA<AnimeCatalogFailure>()
            .having((e) => e.statusCode, 'HTTP', 403)
            .having((e) => e.message, '提示', contains('受限')),
      ),
    );
  });

  test('异常行不拖垮 p1 日历或推荐，所有行畸形不降级也不伪造空页', () async {
    var malformed = false;
    var calls = 0;
    final client = _client((req) {
      calls++;
      final rows = [
        null,
        <String, Object>{},
        {'subject': 'bad'},
        if (!malformed)
          {
            'subject': {'id': 7},
          },
      ];
      return _reply(
        req.url.path.contains('calendar')
            ? {'4': rows, '5': 'bad'}
            : {'data': rows},
      );
    });
    expect((await client.fetchCurrentCalendar())[4]!.single.id, 7);
    final page = await client.fetchTrending();
    expect(page.single.id, 7);
    expect(page.rawCount, 4);
    malformed = true;
    await expectLater(
      client.fetchCurrentCalendar(refresh: true),
      _error(AnimeGatewayError.invalidResponse),
    );
    await expectLater(
      client.fetchTrending(refresh: true),
      _error(AnimeGatewayError.invalidResponse),
    );
    expect((await client.fetchTrending()).single.id, 7);
    expect(calls, 4);
  });

  test('季度翻页保留成功部分和失败原因，有界页数与总预算', () async {
    for (final mode in ['late', 'limit', 'http']) {
      final late = Completer<http.Response>();
      var calls = 0;
      final client = _client((_) {
        if (++calls == 1) {
          return _reply({
            'total': 2,
            'data': [
              {'id': 4, 'air_weekday': 1},
            ],
          });
        }
        if (mode == 'late') return late.future;
        return http.Response('', 503);
      });
      final page = await client.fetchSeasonCalendar(
        2026,
        1,
        maxPages: mode == 'limit' ? 1 : 8,
        budget: mode == 'late'
            ? const Duration(milliseconds: 100)
            : const Duration(seconds: 3),
      );
      expect(page[1]!.single.id, 4);
      expect(page.partial, isTrue);
      expect(page.failure?.code, switch (mode) {
        'late' => AnimeGatewayError.timeout,
        'limit' => null,
        _ => AnimeGatewayError.http,
      });
      expect(calls, switch (mode) {
        'limit' => 1,
        'late' => 2,
        _ => _edge.isEmpty ? 3 : 4, // 第二页的官方和所有镜像都返回 503。
      });
      if (mode == 'late') late.complete(_reply(<Object>[]));
    }
  });

  test('季度取消与拒绝不返回部分结果，旧分页也不继续请求', () async {
    var allowed = true;
    var calls = 0;
    final client = _client((req) {
      calls++;
      allowed = false;
      return _reply({
        'total': 2,
        'data': [
          {'id': 4, 'air_weekday': 1},
        ],
      });
    });
    await expectLater(
      client.fetchSeasonCalendar(2026, 1, allowed: () => allowed),
      _error(AnimeGatewayError.denied),
    );
    expect(calls, 1);
    await expectLater(
      client.fetchSeasonCalendar(2026, 2, cancel: Future<void>.value()),
      _error(AnimeGatewayError.cancelled),
    );
    expect(calls, 1);
  });

  test('结构化标签按字面传入，ID、关键词、标签、日期、排名、评分取交集', () async {
    const tag = '青春,春季 id:1';
    final query = AnimeBangumiSearchQuery.structured(
      keyword: 'id:3 夜空',
      tags: [tag],
      weekdays: [3, 3],
      date: '2026-01-01..2026-01-31',
      season: '2026Q1',
      rank: '2..10',
      score: '7..8',
    );
    expect(query.keyword, 'id:3 夜空');
    expect(query.tags, [tag]);
    expect(query.id, isNull);
    expect(query.weekdays, [3]);
    expect(query.airDate, [
      '>=2026-01-01',
      '<2026-04-01',
      '>=2026-01-01',
      '<=2026-01-31',
    ]);
    final client = _client(
      (req) => _reply({
        'id': 3,
        'name': '星空',
        'date': '2026-01-07',
        'rating': {'score': 7.5, 'rank': 2},
        'tags': [
          {'name': tag, 'count': 5},
        ],
        'aliases': ['夜空'],
        'meta_tags': ['春季'],
        'images': {'medium': 'medium', 'large': 'large'},
      }),
    );
    final matched = AnimeBangumiSearchQuery.parse(
      'id:3 夜空 season:2026Q1 rank:2..10 score:7..8',
    ).withAdditionalTags([tag]);
    final item = (await client.searchSubjects(matched)).single;
    expect((item.coverMediumUrl, item.coverLargeUrl), ('medium', 'large'));
    expect(item.tagCounts, {tag: 5});
    expect(item.metaTags, ['春季']);
    for (final condition in [
      '星海',
      'tag:科幻',
      'season:2026Q2',
      'date:2026-01-01..2026-01-06',
      'rank:3..',
      'score:..7',
      'weekday:1',
    ]) {
      expect(
        await client.searchSubjects(
          AnimeBangumiSearchQuery.parse('id:3 $condition'),
        ),
        isEmpty,
        reason: condition,
      );
    }
  });

  test('关联图真实路径区分旁支、剧场版与番外，分集类型保留明确的电影和总集篇', () async {
    final client = _client(
      (req) => _reply(switch (req.url.path) {
        '/v0/subjects/2/subjects' => [
          {'id': 1, 'relation': '前传'},
          {'id': 3, 'relation': '续集'},
          {'id': 4, 'relation': '番外篇'},
          {'id': 5, 'relation': '剧场版'},
          {'id': 6, 'relation': 'OVA'},
          {'id': 7, 'relation': '其他'},
        ],
        '/v0/subjects/1/subjects' => [
          {'id': 8, 'relation': '续集'},
        ],
        '/v0/episodes' => [
          {'id': 1, 'type': 0, 'name': '剧场版 动画'},
          {'id': 2, 'type': 1, 'name_cn': '总集篇'},
        ],
        _ => [],
      }),
    );
    final graph = await client.fetchRelationGraph(2);
    expect(graph.prequels.map((s) => s.id), [1]);
    expect(graph.sequels.map((s) => s.id), [3]);
    expect(graph.moviesOva.map((s) => s.id), [5, 6]);
    expect(graph.sideStories.map((s) => s.id), [4]);
    expect(graph.otherAnime.map((s) => s.id), unorderedEquals([7, 8]));
    expect(graph.successors[1], {2, 8});
    expect((await client.fetchEpisodes(2)).map((e) => e.kind), [
      AnimeBangumiEpisodeKind.movie,
      AnimeBangumiEpisodeKind.recap,
    ]);
  });

  test('目录行拒绝非布尔分级、无效类型和超出跨设备身份范围的编号', () async {
    final client = _client(
      (_) => _reply([
        {'id': 12, 'type': 'wrong'},
        {'id': 11, 'type': 2, 'nsfw': 'true'},
        {'id': 42949672960},
      ]),
    );
    await expectLater(
      client.fetchTrending(),
      _error(AnimeGatewayError.invalidResponse),
    );
  });

  test('用户已取消时缓存命中也不得交付，缓存原文保留', () async {
    var calls = 0;
    final client = _client((_) => _reply({'id': ++calls}));
    await client.fetchSubjectDetail(1);
    await expectLater(
      client.fetchSubjectDetail(1, cancel: Future<void>.value()),
      _error(AnimeGatewayError.cancelled),
    );
    expect((await client.fetchSubjectDetail(1)).id, 1);
    expect(calls, 1);
  });

  test('次层关联传输失败保留根的漫画和已取到的邻居，标记截断', () async {
    final client = _client((request) {
      if (request.url.path.endsWith('/v0/subjects/3/subjects')) {
        throw TimeoutException('超时');
      }
      return _reply([
        {'id': 3, 'relation': '续集'},
        {'id': 9, 'relation': '原作', 'type': 1},
      ]);
    });
    final graph = await client.fetchRelationGraph(2);
    expect(graph.truncated, isTrue);
    expect(graph.relatedBooks.single.id, 9);
    expect(graph.sequels.single.id, 3);
  });
}
