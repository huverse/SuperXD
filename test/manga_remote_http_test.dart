import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_remote_connectors.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
import 'package:superxd/local/manga_native_adapter.dart';

const _page = [255, 216, 255];
final _restricted = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.restricted));

MangaRemoteServerConfig _server(String host) => MangaRemoteServerConfig(
  instanceId: 'source_${host.split('.').first}',
  displayName: '图书馆',
  origin: Uri.https(host),
  kind: MangaRemoteKind.komga,
  authKind: MangaRemoteAuthKind.bearer,
  secret: 'synthetic-auth',
);

class _Policy implements NetworkPolicy {
  NetworkService? disabled;
  @override
  bool allows(NetworkService service) => service != disabled;
}

void main() {
  test('局域网明文适配器直连回环服务，拦截公网目标', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final client = mangaLanHttp('test');
    addTearDown(client.close);
    final handled = server.first.then((request) async {
      request.response.write('ok');
      await request.response.close();
    });
    Future<http.Response> fetch(Uri uri) =>
        client.send('GET', uri, timeout: const Duration(seconds: 3), limit: 64, followRedirects: false);
    final response = await fetch(Uri.parse('http://127.0.0.1:${server.port}/'));
    expect(response.body, 'ok');
    await handled;
    await expectLater(fetch(Uri.parse('http://public.example.org/')), throwsA(isA<CampusHttpPrivateAddress>()));
  });

  test('同主机排队耗尽不签发重放资格，只有实际发送后的超时保留来源证据', () async {
    final manifest = MangaPluginManifest.decode({
      'id': 'example.routes', 'name': '线路', 'version': '1.0.0', 'apiVersion': 1, 'license': 'MIT',
      'network': [
        {'origin': 'https://a.example.org', 'pathPrefix': '/', 'methods': ['GET'], 'purpose': 'metadata'},
      ],
      'sources': [
        {'stableId': 'main', 'name': '书库', 'language': 'zh', 'rating': 'teen', 'capabilities': ['popular']},
      ],
    });
    final first = Completer<void>(), release = Completer<void>();
    var calls = 0;
    final transport = MangaRemoteHttp(
      network: const OnlineNetworkPolicy(),
      client: MockClient((request) async {
        if (++calls == MangaRemoteHttp.perSourceLimit) first.complete();
        if (request.url.path == '/timeout') throw TimeoutException('已发出');
        await release.future;
        return http.Response('{}', 200);
      }),
    );
    addTearDown(transport.close);
    Future<MangaRemoteResponse> send(String path, Duration timeout) => transport.script(
      mangaLocalRequest(MangaPurpose.browse), manifest,
      MangaHttpPlan(method: 'GET', uri: Uri.https('a.example.org', path)),
      image: false, timeout: timeout, authorize: (_, _, _) => null, challenge: (_, _) => null,
    );
    const wait = Duration(seconds: 5);
    final busy = List.generate(MangaRemoteHttp.perSourceLimit, (_) => send('/busy', wait));
    Matcher timeout(String? origin) => throwsA(isA<MangaRemoteException>()
        .having((e) => e.code, 'code', MangaErrorCode.timeout)
        .having((e) => e.sendPhase, 'phase', origin == null ? MangaSendPhase.preSend : MangaSendPhase.postSend)
        .having((e) => e.replayEligible, 'qualified before route match', isFalse)
        .having(transport.failedCatalogOrigin, 'origin', origin));
    try {
      await first.future.timeout(wait);
      await expectLater(send('/timeout', const Duration(milliseconds: 20)), timeout(null));
      expect(calls, MangaRemoteHttp.perSourceLimit);
    } finally {
      release.complete();
      await Future.wait(busy);
    }
    await expectLater(send('/timeout', wait), timeout('https://a.example.org'));
    expect(calls, MangaRemoteHttp.perSourceLimit + 1);
  });

  test('图片 403 或 503 没有验证头且错误正文断流，不按临时网络错误补图', () async {
    final server = _server('books.example.org');
    for (final status in [403, 503]) {
      final client = MangaRemoteHttp(network: _Policy(), client: MockClient.streaming((request, _) async =>
          http.StreamedResponse(Stream.error(const SocketException('断流')), status)));
      addTearDown(client.close);
      await expectLater(client.page(server, server.origin, purpose: MangaPurpose.browse),
          throwsA(isA<MangaRemoteException>()
            .having((e) => e.statusCode, 'status', status)
            .having((e) => e.code, 'code', status == 403 ? MangaErrorCode.unauthorized : MangaErrorCode.challengeRequired)));
    }
  });

  test('图片 200 的挑战头优先于截断、挂起和拒收清理超时，仍交回验证入口', () async {
    final server = _server('books.example.org');
    for (final mode in ['truncated', 'stalled', 'cleanup']) {
      var stopped = false;
      final client = MangaRemoteHttp(network: _Policy(), client: MockClient.streaming((request, _) async {
        final body = StreamController<List<int>>(onCancel: () async {
          stopped = true;
          if (mode == 'cleanup') throw TimeoutException('清理超时');
        });
        body.add(_page);
        if (mode == 'truncated') unawaited(body.close());
        return http.StreamedResponse(body.stream, 200, contentLength: 512, headers: {'cf-mitigated': 'challenge'});
      }));
      addTearDown(client.close);
      await expectLater(client.page(server, server.origin, purpose: MangaPurpose.browse).timeout(const Duration(seconds: 2)),
          throwsA(isA<MangaRemoteException>()
            .having((e) => e.code, 'code', MangaErrorCode.challengeRequired)
            .having((e) => e.statusCode, 'status', 200)
            .having((e) => e.challenge?.targetUrl, '验证入口', server.origin)), reason: mode);
      expect(stopped, isTrue, reason: mode);
    }
  });

  test('明确挑战头优先于重定向和原图缺失，不跟随到其他站点', () async {
    final server = _server('books.example.org');
    for (final status in [302, 404]) {
      var calls = 0;
      final client = MangaRemoteHttp(network: _Policy(), client: MockClient((request) async {
        calls++;
        return http.Response('', status, headers: {'cf-mitigated': 'challenge', 'location': '/other'});
      }));
      addTearDown(client.close);
      await expectLater(client.page(server, server.origin, purpose: MangaPurpose.browse),
          throwsA(isA<MangaRemoteException>()
            .having((e) => e.code, 'code', MangaErrorCode.challengeRequired)
            .having((e) => e.statusCode, 'status', status)));
      expect(calls, 1);
    }
  });

  test('自动重读每一步派发前阻止 POST，手动刷新使用独立权限', () async {
    final manifest = MangaPluginManifest.decode({
      'id': 'example.routes', 'name': '线路', 'version': '1.0.0', 'apiVersion': 1, 'license': 'MIT',
      'network': [
        {'origin': 'https://a.example.org', 'pathPrefix': '/', 'methods': ['GET', 'POST'], 'purpose': 'metadata'},
      ],
      'sources': [
        {'stableId': 'main', 'name': '书库', 'language': 'zh', 'rating': 'teen', 'capabilities': ['popular']},
      ],
    });
    final methods = <String>[];
    final client = MangaRemoteHttp(network: _Policy(), client: MockClient((request) async {
      methods.add(request.method);
      return http.Response('{}', 200);
    }));
    addTearDown(client.close);
    Future<MangaRemoteResponse> send(MangaRequest request, String method) => client.script(
      request, manifest, MangaHttpPlan(method: method, uri: Uri.https('a.example.org', '/graphql')),
      image: false, timeout: const Duration(seconds: 2), authorize: (_, _, _) => null, challenge: (_, _) => null,
    );
    final replay = mangaLocalRequest(MangaPurpose.browse);
    client.traceCatalog(replay, readOnlyReplay: true);
    await send(replay, 'GET');
    await expectLater(send(replay, 'POST'), _restricted);
    expect(replay.hasPost, isTrue);
    expect(methods, ['GET']);
    final manual = mangaLocalRequest(MangaPurpose.browse);
    client.traceCatalog(manual);
    await send(manual, 'POST');
    expect(methods, ['GET', 'POST']);
  });

  test('私服图片首跳和跳转均不能借常规通道进入中继', () async {
    var calls = 0;
    final server = _server('books.example.org');
    for (final host in ['wsrv.nl', 'cdn.wsrv.nl', 'images.weserv.nl', 'wsrv.nl.']) {
      final forbidden = Uri.https(host, '/');
      final client = MangaRemoteHttp(network: _Policy(), client: MockClient((request) async {
        calls++;
        expect(request.url.host, server.origin.host);
        return http.Response('', 302, headers: {'location': forbidden.toString()});
      }));
      addTearDown(client.close);
      await expectLater(client.page(server, forbidden), _restricted);
      await expectLater(client.page(server, server.origin), _restricted);
    }
    expect(calls, 4);
  });

  test('全局最多 16 个请求，每个实际主机与图源至多 6 个', () async {
    final ready = Completer<void>();
    final release = Completer<void>();
    final active = <String, int>{};
    final client = MangaRemoteHttp(
      network: const OnlineNetworkPolicy(),
      client: MockClient((request) async {
        final host = request.url.host;
        active[host] = (active[host] ?? 0) + 1;
        if (!ready.isCompleted && active.values.reduce((a, b) => a + b) == 16) ready.complete();
        await release.future;
        active[host] = active[host]! - 1;
        return http.Response.bytes(_page, 200);
      }),
    );
    addTearDown(client.close);
    final requests = [
      for (final name in ['a', 'b', 'c', 'd'])
        for (var i = 0; i < 9; i++) client.page(_server('$name.example.org'), Uri.https('$name.example.org', '/$i')),
    ];
    try {
      await ready.future.timeout(const Duration(seconds: 3));
      expect(active, {'a.example.org': 6, 'b.example.org': 6, 'c.example.org': 4});
    } finally {
      release.complete();
      await Future.wait(requests);
    }
  });

  test('签名仓库逐跳检查公网、自动联网与分发权限，保留 CDN 参数且不发送用户会话', () async {
    final policy = _Policy();
    final source = Uri.parse('https://repo.example.org/releases/a');
    final stop = Completer<void>();
    final requests = <http.Request>[];
    const cdn = 'https://cdn.example.org/release?signature=test';
    String target = cdn;
    final transport = MangaRemoteHttp(
      network: policy,
      readSession: (_) => fail('仓库不能读图源会话'),
      client: MockClient((request) async {
        requests.add(request);
        if (request.url == source) return http.Response('', 302, headers: {'location': target});
        return http.Response('ok', 200);
      }),
    );
    addTearDown(transport.close);
    policy.disabled = NetworkService.mangaAuto;
    await expectLater(transport.extensionFile(source, 4096, stop.future, automatic: true), _restricted);
    expect(requests, isEmpty);
    expect(await transport.extensionFile(source, 4096, stop.future), 'ok'.codeUnits);
    expect(requests.last.url.toString(), cdn);
    expect(requests.every((r) => !r.followRedirects && !r.headers.containsKey('cookie')), isTrue);
    for (final invalid in ['http://cdn.example.org/a', 'https://127.0.0.1/a', 'https://nas.local/a']) {
      target = invalid;
      await expectLater(transport.extensionFile(source, 4096, stop.future), _restricted);
    }
    policy.disabled = NetworkService.mangaExtensions;
    await expectLater(transport.extensionFile(source, 4096, stop.future), _restricted);
    expect(requests, hasLength(5));
  });

  test('分发只对正常 200 应用包大小限制，跳转拒收正文', () async {
    final source = Uri.https('repo.example.org', '/plugins/file');
    final stop = Completer<void>();
    final transport = MangaRemoteHttp(
      network: const OnlineNetworkPolicy(),
      client: MockClient.streaming((request, _) async {
        if (request.url == source) {
          return http.StreamedResponse(Stream.value([0, 1, 2, 3]), 302, contentLength: 4,
              headers: {'location': 'https://cdn.example.org/file'});
        }
        return http.StreamedResponse(Stream.value(_page), 200, contentLength: _page.length);
      }),
    );
    addTearDown(transport.close);
    expect(await transport.extensionFile(source, _page.length, stop.future), _page);
    await expectLater(transport.extensionFile(source, _page.length - 1, stop.future),
        throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.budgetExceeded)));
  });

  test('403/503 HTML 和常见验证标记引导手动验证，自动请求不生成入口', () async {
    final server = _server('books.example.org');
    final target = server.origin.resolve('/chapter?query=synthetic#page-4');
    for (final response in [
      http.Response('', 403, headers: {'server': 'DDoS-Guard'}),
      http.Response('', 503, headers: {'server': 'AkamaiGHost'}),
      http.Response('<title>DDoS-Guard</title>', 200),
      http.Response('<html><script src="/akam/13/script"></script></html>', 200),
      http.Response('required', 503, headers: {'content-type': 'text/html'}),
      http.Response('<!doctype html><body>Verify</body>', 403),
    ]) {
      final client = MangaRemoteHttp(
        network: const OnlineNetworkPolicy(),
        client: MockClient((request) async {
          expect(request.url, target.removeFragment());
          return response;
        }),
      );
      addTearDown(client.close);
      final challenge = isA<MangaRemoteException>()
          .having((e) => e.code, 'code', MangaErrorCode.challengeRequired)
          .having((e) => e.statusCode, 'status', response.statusCode);
      await expectLater(
        client.send(server, target),
        throwsA(challenge.having((e) => e.challenge?.targetUrl, 'url', target)),
      );
      await expectLater(
        client.page(server, target),
        throwsA(challenge.having((e) => e.challenge?.targetUrl, 'url', target)),
      );
      await expectLater(
        client.page(server, target, purpose: MangaPurpose.prefetch),
        throwsA(challenge.having((e) => e.challenge, 'challenge', isNull)),
      );
    }
  });

  test('Kavita 换票、含实例凭据的查询与片段只允许打开根入口，正常查询仍可完整打开', () async {
    final server = MangaRemoteServerConfig(
      instanceId: 'kavita',
      displayName: '自托管书库',
      origin: Uri.parse('https://library.example.org/reader'),
      kind: MangaRemoteKind.kavita,
      authKind: MangaRemoteAuthKind.apiKey,
      secret: 'synthetic-auth',
    );
    final transport = MangaRemoteHttp(
      network: const OnlineNetworkPolicy(),
      readSession: (_) async => MangaChallengeSession.sanitize(
        allowedHosts: {server.origin.host},
        rawCookies: {server.origin.host: 'theme=1; lang=zh; sid=synthetic-session'},
      ),
      client: MockClient((_) async => http.Response('<html>Verify</html>', 403)),
    );
    addTearDown(transport.close);
    final connector = createMangaRemoteConnector(transport, server);
    addTearDown(connector.close);
    Matcher opens(Uri target) => throwsA(
      isA<MangaRemoteException>()
          .having((e) => e.challenge?.targetUrl, 'url', target)
          .having((e) => e.toString(), 'message', isNot(contains(server.secret))),
    );
    await expectLater(connector.browse(), opens(server.origin));
    for (final suffix in [
      '?apiKey=synthetic-auth',
      '#token=synthetic-auth',
      '/synthetic-auth',
      '?id=synthetic-session',
    ]) {
      await expectLater(transport.send(server, server.origin.resolve('/api$suffix')), opens(server.origin));
    }
    final normal = server.origin.resolve('/api/1?lang=zh&page=1#page');
    await expectLater(transport.send(server, normal), opens(normal));
  });

  test('重新匹配已授权主机的验证会话，公网 HTTP 图片和未声明图床重定向均不发送凭据', () async {
    const hosts = ['a.example.org', 'b.example.org'];
    const headers = {'referer': 'https://a.example.org/view', 'origin': 'https://a.example.org'};
    final manifest = MangaPluginManifest.decode({
      'id': 'example.redirect',
      'name': '合成源',
      'version': '1.0.0',
      'apiVersion': 1,
      'license': 'MIT',
      'network': [
        for (final origin in ['https://a.example.org', 'https://b.example.org', 'http://b.example.org'])
          {
            'origin': origin,
            'pathPrefix': '/',
            'methods': ['GET'],
            'purpose': 'image',
            'allowedHeaders': ['referer', 'origin', 'authorization'],
          },
      ],
      'sources': [
        {
          'stableId': 'main',
          'name': '书库',
          'language': 'zh',
          'rating': 'teen',
          'capabilities': ['pages'],
        },
      ],
    });
    final requests = <http.Request>[];
    final transport = MangaRemoteHttp(
      network: const OnlineNetworkPolicy(),
      readSession: (_) async => MangaChallengeSession.sanitize(
        rawCookies: {hosts.first: 'sid=first', hosts.last: 'cf_clearance=second'},
        allowedHosts: hosts.toSet(),
        rawUserAgent: 'sample-agent',
      ),
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.host == hosts.first) {
          return http.Response('', 302, headers: {'location': 'https://b.example.org/next'});
        }
        if (request.url.path == '/next') {
          return http.Response('', 302, headers: {'location': 'http://cdn.example.org/final'});
        }
        if (request.url.path == '/upgrade') {
          return http.Response('', 302, headers: {'location': 'https://b.example.org/final'});
        }
        return http.Response.bytes(_page, 200);
      }),
    );
    addTearDown(transport.close);
    Future<MangaRemoteResponse> get(String url) => transport.script(
      mangaLocalRequest(MangaPurpose.read),
      manifest,
      MangaHttpPlan(
        method: 'GET',
        uri: Uri.parse(url),
        image: true,
        headers: {...headers, 'authorization': 'Bearer synthetic'},
      ),
      image: true,
      timeout: const Duration(seconds: 3),
      authorize: (_, _, _) => null,
      challenge: (_, _) => null,
    );
    expect((await get('https://a.example.org/read')).bytes, _page);
    expect(requests.first.headers['cookie'], 'sid=first');
    expect(requests[1].headers['cookie'], 'cf_clearance=second');
    expect(requests[1].headers['user-agent'], 'sample-agent');
    expect(requests[1].headers.containsKey('authorization'), isFalse);
    expect(requests[1].headers['origin'], headers['origin']);
    expect(requests[1].headers['referer'], headers['referer']);
    await expectLater(get('http://cdn.example.org/final'), _restricted);
    expect((await get('http://b.example.org/read')).bytes, _page);
    expect(requests, hasLength(4));
    for (final request in requests.skip(2)) {
      expect(request.headers.containsKey('authorization'), isFalse);
      expect(request.headers.containsKey('cookie'), isFalse);
    }
    expect((await get('http://b.example.org/upgrade')).bytes, _page);
    expect(requests[4].headers.containsKey('cookie'), isFalse);
    expect(requests[5].headers['cookie'], 'cf_clearance=second');
  });
}
