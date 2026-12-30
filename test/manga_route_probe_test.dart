import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
import 'package:superxd/gateway/manga/manga_route_probe_service.dart';

typedef _Json = Map<String, Object?>;

_Json _rule(String host, String path, {bool image = false, bool wildcard = false}) => {
  'origin': 'https://$host',
  'pathPrefix': path,
  'methods': ['GET'],
  'purpose': image ? 'image' : 'metadata',
  if (wildcard) 'includeSubdomains': true,
};

_Json _choice(String id, List<String> values) => {
  'id': id, 'label': id, 'type': 'choice', 'options': values,
};

MangaPluginManifest _manifest({
  String id = 'example.routes',
  required List<_Json> network,
  required List<_Json> preferences,
  List<_Json>? routes,
}) => MangaPluginManifest.decode({
  'id': id, 'name': '线路样本', 'version': '1.0.0', 'apiVersion': 1, 'license': 'MIT',
  'network': network,
  'pacing': {'requests': 30, 'windowMs': 1000},
  'sources': [
    {
      'stableId': id.split('.').last, 'name': '合成图源', 'language': 'zh', 'rating': 'everyone',
      'capabilities': ['popular', 'pages'], 'preferences': preferences, 'routes': ?routes,
    },
  ],
});

const _first = {'value': 'a', 'probeUri': 'https://a.example.org/v1/catalog', 'purpose': 'metadata'};

MangaPluginManifest _api({
  List<String> options = const ['a', 'b'],
  _Json? preference,
  _Json group = const {},
  _Json first = const {},
  bool contract = true,
}) => _manifest(
  network: [
    for (final key in options)
      {..._rule('$key.example.org', '/v1'), 'allowedHeaders': ['platform', 'authorization', 'x-http-method-override']},
  ],
  preferences: [
    preference ?? {..._choice('apiHost', options), 'optionLabels': {'a': '线路甲'}},
  ],
  routes: [
    {
      'prefId': 'apiHost', 'label': 'API 线路', 'kind': 'api',
      'options': [
        {..._first, if (contract && first['method'] != 'HEAD') 'responseFormat': 'jsonItems', ...first},
        for (final key in options.skip(1))
          {'value': key, 'probeUri': 'https://$key.example.org/v1/catalog', 'purpose': 'metadata',
            if (contract) 'responseFormat': 'jsonItems'},
      ],
      ...group,
    },
  ],
);

final class _Policy implements NetworkPolicy {
  _Policy(this.denied);
  final NetworkService? denied;

  @override
  bool allows(NetworkService service) =>
      denied == null ? networkModeAllows(NetworkMode.local, service) : denied != service;
}

MangaRouteProbeService _service(MockClient client, {NetworkPolicy network = const OnlineNetworkPolicy()}) {
  final transport = MangaRemoteHttp(network: network, client: client);
  addTearDown(transport.close);
  final service = MangaRouteProbeService(transport);
  addTearDown(service.close);
  return service;
}

void main() {
  group('图源线路清单', () {
    test('GET 缺省、HEAD 复用 GET 请求头和路径授权，回写不扩大权限', () {
      final manifest = _api(first: {'method': 'HEAD', 'headers': {'Platform': 'app'}});
      final source = manifest.sources.single;
      final group = deriveMangaSourceRouteGroups(manifest, source).single;
      expect(group.kind, MangaPluginRouteKind.api);
      expect(group.options.first.method, 'HEAD');
      expect(group.options.first.headers, {'platform': 'app'});
      expect(group.options.last.method, 'GET');
      expect(group.options.first.responseFormat, isNull);
      expect(group.options.last.responseFormat, MangaPluginProbeFormat.jsonItems);
      expect(group.options.last.probeUri, Uri.https('b.example.org', '/v1/catalog'));
      expect(() => group.options.first.headers.clear(), throwsUnsupportedError);
      expect(MangaPluginManifest.decode(manifest.toJson()).toJson(), manifest.toJson());
      expect(manifest.scope.difference(_api().scope).isEmpty, isTrue);
    });

    test('拒绝不属于本图源的偏好、敏感选择、文本偏好和未知或重复的选项', () {
      expect(() => _api(group: {'prefId': 'missing'}), throwsFormatException);
      expect(() => _api(group: {'kind': 'invalid'}), throwsFormatException);
      expect(() => _api(preference: {..._choice('apiHost', ['a', 'b']), 'sensitive': true}), throwsFormatException);
      expect(() => _api(preference: {'id': 'apiHost', 'label': '接口', 'type': 'text'}), throwsFormatException);
      for (final value in ['missing', 'b']) {
        expect(() => _api(first: {'value': value}), throwsFormatException);
      }
    });

    test('拒绝未授权地址、用途、方法、凭据与无效状态声明', () {
      for (final patch in <_Json>[
        for (final uri in [
          'https://foreign.example.org/v1', 'http://a.example.org/v1', 'https://127.0.0.1/v1',
          'https://10.0.0.1/v1', 'https://[::1]/v1', 'https://a.example.org:8443/v1',
          'https://a.example.org/v10', 'https://a.example.org/v1/%2e%2e/v1',
          'https://user@a.example.org/v1', 'https://a.example.org/v1?token=sample', 'https://a.example.org/v1?_method=POST',
        ]) {'probeUri': uri},
        {'method': 'POST'}, {'method': 'get'}, {'purpose': 'image'},
        {'responseFormat': 'unknown'}, {'method': 'HEAD', 'responseFormat': 'jsonItems'},
        for (final header in ['Cookie', 'Authorization', 'x-unknown', 'x-http-method-override']) {'headers': {header: 'sample'}},
        for (final code in [404, 429, 500]) {'expectedStatuses': [200, code]},
      ]) {
        expect(() => _api(first: patch), throwsFormatException, reason: '$patch');
      }
      expect(() => _manifest(
        network: [{..._rule('a.example.org', '/v1'), 'methods': ['POST']}],
        preferences: [_choice('apiHost', ['a'])],
        routes: [
          {
            'prefId': 'apiHost', 'label': '接口', 'kind': 'api',
            'options': [{..._first, 'method': 'HEAD'}],
          },
        ],
      ), throwsFormatException);
    });

    test('旧扩展按 API、主站、阅读、通配封面和图床的 GET 授权推导，不把清晰度或敏感项当线路', () {
      final manifest = _manifest(
        network: [
          _rule('api1.example.org', '/api/v3'), _rule('api2.example.org', '/api/comic/'),
          _rule('site1.example.org', '/'), _rule('site2.example.org', '/'),
          _rule('reader1.example.org', '/reader'), _rule('reader2.example.org', '/reader'),
          _rule('cdn.example.org', '/', image: true, wildcard: true),
          _rule('img1.example.org', '/images/', image: true), _rule('img2.example.org', '/images/', image: true),
        ],
        preferences: [
          _choice('apiHost', ['api1.example.org', 'api2.example.org']),
          _choice('siteHost', ['site1.example.org', 'site2.example.org']),
          _choice('readerHost', ['reader1.example.org', 'reader2.example.org']),
          _choice('coverHost', ['s1.cdn.example.org', 's2.cdn.example.org']),
          _choice('imageHost', ['img1.example.org', 'img2.example.org']),
          _choice('region', ['0', '1']), _choice('resolution', ['1200', '800']),
          {..._choice('secretHost', ['site1.example.org', 'site2.example.org']), 'sensitive': true},
        ],
      );
      final source = manifest.sources.single;
      expect(source.toJson(), isNot(contains('routes')));
      final groups = {for (final g in deriveMangaSourceRouteGroups(manifest, source)) g.prefId: g};
      expect(groups.keys, unorderedEquals(['apiHost', 'siteHost', 'readerHost', 'coverHost', 'imageHost', 'region']));
      expect(groups['region']!.options.every((o) => o.probeUri == null), isTrue);
      expect(groups['coverHost']!.kind, MangaPluginRouteKind.image);
      expect(groups['readerHost']!.kind, MangaPluginRouteKind.reader);
      for (final group in groups.values.where((g) => g.prefId != 'region')) {
        for (final option in group.options) {
          expect(option.method, 'GET');
          expect(option.probeUri!.host, option.value);
          expect(manifest.network.any((r) => r.allows(option.probeUri!, 'GET', option.purpose)), isTrue);
        }
      }
    });

    test('未声明 routes 的非主机线路选项保留手动切换，不按规则顺序猜测主机', () {
      final manifest = _manifest(
        network: [
          _rule('img-b.example.org', '/i/', image: true),
          _rule('img-a.example.org', '/i/', image: true),
        ],
        preferences: [_choice('readingLine', ['line1', 'line2'])],
      );
      final group = deriveMangaSourceRouteGroups(manifest, manifest.sources.single).single;
      expect(group.options.map((o) => o.value), ['line1', 'line2']);
      expect(group.options.every((o) => o.probeUri == null), isTrue);
    });

    test('显式声明只测指定目标，遗漏的选项和地区保留手动切换', () {
      final manifest = _manifest(
        network: [_rule('a.example.org', '/v1'), _rule('b.example.org', '/v1')],
        preferences: [
          _choice('apiHost', ['a.example.org', 'b.example.org']),
          _choice('region', ['0', '1']),
        ],
        routes: [
          {
            'prefId': 'apiHost', 'label': 'API 线路', 'kind': 'api',
            'options': [{..._first, 'value': 'a.example.org'}],
          },
        ],
      );
      final source = manifest.sources.single;
      expect(deriveMangaSourceRouteGroups(manifest, source).single.options.single.probeUri!.path, '/v1/catalog');
      final choices = mangaSourceRouteChoices(manifest, source);
      expect(choices.first.options.last.value, 'b.example.org');
      expect(choices.first.options.last.probeUri, isNull);
      expect(choices.last.prefId, 'region');
      expect(choices.last.options.every((o) => o.probeUri == null), isTrue);
    });
  });

  group('前台测速', () {
    test('仅 POST 授权或选中无目标候选，体检不发请求且显示未测速', () async {
      final service = _service(MockClient((_) async => fail('没有合法测速目标')));
      final post = _manifest(
        network: [{..._rule('api.example.org', '/search'), 'methods': ['POST']}],
        preferences: [],
      );
      final manual = _api(group: {'options': [_first]});
      for (final manifest in [post, manual]) {
        final source = manifest.sources.single;
        final summary = await service.inspect(
          MangaSourceDescriptor(instanceId: source.instanceId, sourceId: source.sourceId,
              name: source.name, kind: MangaRuntimeKind.javascript),
          manifest: manifest, source: source, values: const {'apiHost': 'b'},
        );
        expect(summary.health, MangaRouteHealth.unprobed);
        expect(summary.summary, '未测速');
        expect(summary.totalRoutes, 0);
        expect(summary.bestRttMs, isNull);
        expect(summary.routeKey?.groupId, manifest == post ? 'entry' : 'apiHost');
        expect(summary.routeKey?.candidateId, manifest == post ? 'entry' : 'b');
      }
    });

    test('不同主机最多四路，HEAD 和重定向仅证明连通，默认不写偏好', () async {
      final manifest = _api(
        options: List.generate(18, (i) => String.fromCharCode(97 + i)),
        first: {'method': 'HEAD', 'headers': {'Platform': 'app'}},
      );
      final requests = <http.Request>[];
      final ready = Completer<void>();
      var active = 0, peak = 0;
      final service = _service(MockClient((request) async {
        requests.add(request);
        active++;
        if (active > peak) peak = active;
        if (active == 4 && !ready.isCompleted) ready.complete();
        try {
          await ready.future.timeout(const Duration(seconds: 2));
          if (request.url.host == 'a.example.org') {
            await Future<void>.delayed(const Duration(milliseconds: 40));
            return http.Response('', 204);
          }
          if (request.url.host == 'b.example.org') {
            return http.Response('', 302, headers: {'location': 'https://foreign.example.org/'});
          }
          return http.Response('', 502);
        } finally {
          active--;
        }
      }));
      final report = await service.probe(manifest, manifest.sources.single, const {}, save: (_) async => fail('开关默认关闭'));
      final group = report.groups.single;
      expect(peak, 4);
      expect(requests, hasLength(18));
      expect(requests.every((r) => !r.followRedirects && r.bodyBytes.isEmpty), isTrue);
      final head = requests.singleWhere((r) => r.method == 'HEAD');
      expect(head.headers['platform'], 'app');
      expect(group.currentValue, 'a');
      expect(group.recommendedValue, isNull);
      expect(group.switchedToValue, isNull);
      expect(report.autoSwitched, isFalse);
      final current = group.results.singleWhere((r) => r.isCurrent);
      final best = group.results.singleWhere((r) => r.statusCode == 302);
      expect(group.results.any((r) => r.isRecommended), isFalse);
      expect(best.evidence, EndpointEvidenceLevel.connectivity);
      expect(current.optionLabel, '线路甲');
      expect(best.statusCode, 302);
      expect(best.optionValue, 'b');
      expect(best.rttMs!, lessThan(current.rttMs!));
      expect(best.health, MangaRouteHealth.available);
    });

    test('区分挑战、限流、超时、授权失败和网络错误，429 冷却不重试，诊断不含原地址或异常正文', () async {
      final manifest = _api(
        options: ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'],
        first: {'probeUri': 'https://a.example.org/v1/catalog?limit=2'},
      );
      final previous = campusLog, diagnostic = campusDiagnostics;
      final logs = <String>[];
      campusLog = logs.add;
      campusDiagnostics = true;
      addTearDown(() {
        campusLog = previous;
        campusDiagnostics = diagnostic;
      });
      var limited = 0;
      final service = _service(MockClient((request) async {
        if (request.url.host == 'd.example.org') limited++;
        return switch (request.url.host.split('.').first) {
          'a' => http.Response('', 403, headers: {'cf-mitigated': 'challenge'}),
          'b' => http.Response('<title>Just a moment', 503),
          'c' => http.Response('window._cf_chl_opt = {}', 403),
          'd' => http.Response('', 429, headers: {'retry-after': '60'}),
          'e' => throw TimeoutException('synthetic-timeout'),
          'f' => throw const SocketException('synthetic-socket'),
          'g' => http.Response('synthetic-body', 502),
          _ => http.Response('', 403),
        };
      }));
      for (var i = 0; i < 2; i++) {
        final report = await service.probe(manifest, manifest.sources.single, const {});
        final group = report.groups.single;
        expect(group.recommendedValue, isNull);
        expect(group.results.where((r) => r.isRecommended), isEmpty);
        expect(group.results.map((r) => r.health), [
          MangaRouteHealth.challengeRequired, MangaRouteHealth.challengeRequired, MangaRouteHealth.challengeRequired,
          MangaRouteHealth.rateLimited, MangaRouteHealth.timeout, MangaRouteHealth.unavailable,
          MangaRouteHealth.unavailable, MangaRouteHealth.unavailable,
        ]);
        expect(group.results.last.statusCode, 403);
        expect(group.results.map((r) => r.reason).join(), isNot(contains('synthetic-')));
      }
      expect(limited, 1);
      expect(logs, isNotEmpty);
      expect(logs.join(), isNot(contains(RegExp(r'example\.org|/v1/catalog|limit=2|synthetic-'))));
    });

    test('主站 403 正文挂起至整轮截止，合法备站也不得自动替换', () async {
      final manifest = _api();
      final paths = <String>[];
      final cancelled = Completer<void>();
      final service = _service(MockClient.streaming((request, _) async {
        paths.add(request.url.host);
        if (request.url.host == 'a.example.org') {
          final body = StreamController<List<int>>(onCancel: cancelled.complete);
          return http.StreamedResponse(body.stream, 403);
        }
        return http.StreamedResponse(Stream.value('{"items":[]}'.codeUnits), 200);
      }));
      final report = await service.probe(manifest, manifest.sources.single, const {},
          budget: const Duration(milliseconds: 200),
          autoSwitch: true, failedGroup: 'apiHost', save: (_) async => fail('已收到拒绝响应，禁止切线'));
      expect(paths, unorderedEquals(['a.example.org', 'b.example.org']));
      final group = report.groups.single;
      expect(group.results.first.statusCode, 403);
      expect(group.results.first.failureClass, EndpointFailureClass.authRejected);
      expect(group.results.last.evidence, EndpointEvidenceLevel.protocolValid);
      expect(group.recommendedValue, 'b');
      expect(report.autoSwitched, isFalse);
      await cancelled.future.timeout(const Duration(seconds: 2));
    });

    test('带验证标记的 200 和返回通用 HTML 的 403 不能判为可用线路', () async {
      final manifest = _api();
      final service = _service(MockClient((request) async {
        final success = request.url.host == 'a.example.org';
        return http.Response(
          success ? '<html><title>Just a moment</title></html>' : '<html>Verification required</html>',
          success ? 200 : 403,
          headers: {'content-type': 'text/html'},
        );
      }));
      final report = await service.probe(manifest, manifest.sources.single, const {});
      expect(report.groups.single.results.map((r) => r.health), everyElement(MangaRouteHealth.challengeRequired));
      expect(report.groups.single.recommendedValue, isNull);
    });

    test('只看错误页前 32 KiB，识别跨块挑战标记并提前取消响应流', () async {
      final manifest = _api();
      final cancelled = <String>[];
      final service = _service(MockClient.streaming((request, _) async {
        final body = StreamController<List<int>>(onCancel: () => cancelled.add(request.url.host));
        if (request.url.host == 'a.example.org') {
          body.add('<title>Just a'.codeUnits);
          body.add(' moment'.codeUnits);
        } else {
          body.add(List.filled(32 << 10, 32));
          body.add('_cf_chl_opt'.codeUnits);
        }
        // 故意不结束响应，收到足够前缀后客户端必须主动取消。
        return http.StreamedResponse(body.stream, 503, contentLength: 128 << 10);
      }));
      final report = await service.probe(manifest, manifest.sources.single, const {});
      expect(cancelled, unorderedEquals(['a.example.org', 'b.example.org']));
      expect(report.groups.single.results.map((r) => r.health), [
        MangaRouteHealth.challengeRequired, MangaRouteHealth.unavailable,
      ]);
    });

    test('只有图床无参数授权路径可以把 404 声明为边缘可达', () async {
      MangaPluginManifest image(String path) => _manifest(
        network: [_rule('cdn.example.org', '/img/', image: true)],
        preferences: [_choice('imageHost', ['a', 'b'])],
        routes: [
          {
            'prefId': 'imageHost', 'kind': 'image', 'label': '图床线路',
            'options': [
              {'value': 'a', 'purpose': 'image', 'probeUri': 'https://cdn.example.org$path', 'expectedStatuses': [200, 404]},
              {'value': 'b', 'purpose': 'image', 'probeUri': 'https://cdn.example.org/img/sample.png'},
            ],
          },
        ],
      );
      expect(() => image('/img/probe.jpg?v=1'), throwsFormatException);
      expect(() => image('/other/probe.jpg'), throwsFormatException);
      final manifest = image('/img/probe.jpg');
      final service = _service(MockClient((_) async => http.Response('', 404)));
      final report = await service.probe(manifest, manifest.sources.single, const {});
      expect(report.groups.single.recommendedValue, isNull);
      expect(report.groups.single.results.first.evidence, EndpointEvidenceLevel.connectivity);
      expect(report.groups.single.results.last.health, MangaRouteHealth.unavailable);
    });

    test('已授权的 HTTP 图床线路可测速', () async {
      const origin = 'http://img.example.org';
      final manifest = _manifest(
        network: [{..._rule('img.example.org', '/img', image: true), 'origin': origin}],
        preferences: [_choice('imageHost', ['a'])],
        routes: [
          {
            'prefId': 'imageHost', 'kind': 'image', 'label': '图床',
            'options': [
              {'value': 'a', 'purpose': 'image', 'probeUri': '$origin/img/probe.jpg'},
            ],
          },
        ],
      );
      final service = _service(MockClient((request) async {
        expect(request.url, Uri.parse('$origin/img/probe.jpg'));
        return http.Response('', 204);
      }));
      final report = await service.probe(manifest, manifest.sources.single, const {});
      expect(report.groups.single.recommendedValue, isNull);
      expect(report.groups.single.results.first.evidence, EndpointEvidenceLevel.connectivity);
    });

    test('体检以声明的当前阅读线路为准，不回退至无关目录主机', () async {
      final manifest = _manifest(
        network: [
          _rule('site.example.org', '/v1'),
          _rule('img-a.example.org', '/i/', image: true),
          _rule('img-b.example.org', '/i/', image: true),
        ],
        preferences: [_choice('readingLine', ['line1', 'line2'])],
        routes: [
          {
            'prefId': 'readingLine',
            'label': '阅读线路',
            'kind': 'image',
            'options': [
              {'value': 'line1', 'probeUri': 'https://img-a.example.org/i/', 'purpose': 'image', 'expectedStatuses': [200, 404]},
              {'value': 'line2', 'probeUri': 'https://img-b.example.org/i/', 'purpose': 'image', 'expectedStatuses': [200, 404]},
            ],
          },
        ],
      );
      final source = manifest.sources.single;
      final seen = <String>[];
      final service = _service(MockClient((request) async {
        seen.add(request.url.host);
        return http.Response('', 404);
      }));
      final summary = await service.inspect(
        MangaSourceDescriptor(
          instanceId: source.instanceId, sourceId: source.sourceId, name: source.name, kind: MangaRuntimeKind.javascript,
        ),
        manifest: manifest, source: source, values: const {'readingLine': 'line2'},
      );
      expect(summary.health, MangaRouteHealth.available);
      expect(seen, ['img-b.example.org']);
    });

    test('仅本机或关闭自动联网时仍可手动测速，浏览或远端服务禁用时零请求', () async {
      final manifest = _api();
      for (final denied in [null, NetworkService.mangaBrowse, NetworkService.mangaRemote, NetworkService.mangaAuto]) {
        var requests = 0;
        final service = _service(MockClient((_) async {
          requests++;
          return http.Response('{"items":[]}', 200);
        }), network: _Policy(denied));
        final blocked = denied == NetworkService.mangaBrowse || denied == NetworkService.mangaRemote;
        final report = await service.probe(manifest, manifest.sources.single, const {}, autoSwitch: blocked,
          save: (_) async => fail('不应自动切换'));
        expect(report.groups.single.results.map((r) => r.health),
            everyElement(blocked ? MangaRouteHealth.blocked : MangaRouteHealth.available));
        expect(report.autoSwitched, isFalse);
        expect(requests, blocked ? 0 : 2);
      }
    });

    test('已保存的旧版书库和授权私网 HTTP 可测速，拒绝公网明文和未授权私网', () async {
      final seen = <Uri>[];
      final service = _service(MockClient((request) async {
        seen.add(request.url);
        return http.Response('', 200);
      }));
      Future<MangaRouteHealth> inspect(String origin, {bool allow = false, int consent = mangaRemoteConsentVersion}) async {
        final config = MangaRemoteServerConfig(
          instanceId: 'server', kind: MangaRemoteKind.komga, displayName: '合成书库', origin: Uri.parse(origin),
          allowPrivateNetwork: allow, consentVersion: consent,
        );
        final summary = await service.inspect(
          MangaSourceDescriptor(instanceId: config.instanceId, sourceId: config.summary.sourceId,
            name: config.displayName, kind: MangaRuntimeKind.https),
          server: config,
        );
        return summary.health;
      }
      expect(await inspect('http://shelf.example.org', allow: true), MangaRouteHealth.blocked);
      expect(await inspect('http://192.168.1.10'), MangaRouteHealth.blocked);
      expect(await inspect('https://192.168.1.10'), MangaRouteHealth.blocked);
      expect(seen, isEmpty);
      expect(await inspect('https://shelf.example.org', consent: 0), MangaRouteHealth.available);
      expect(await inspect('http://localhost', allow: true), MangaRouteHealth.available);
      expect(await inspect('http://192.168.1.10:25600', allow: true), MangaRouteHealth.available);
      expect(await inspect('https://192.168.1.10', allow: true), MangaRouteHealth.available);
      expect(seen.map((u) => u.origin), [
        'https://shelf.example.org', 'http://localhost', 'http://192.168.1.10:25600', 'https://192.168.1.10',
      ]);
    });

    test('体检与整组共用当前候选，取消体检不终止整组探测', () async {
      final manifest = _api(), source = manifest.sources.single;
      final gate = Completer<void>(), started = Completer<void>(), cancel = Completer<void>();
      final hosts = <String>[];
      final service = _service(MockClient((request) async {
        hosts.add(request.url.host);
        if (!started.isCompleted) started.complete();
        await gate.future;
        return http.Response('{"items":[{"key":"1","title":"sample"}],"code":0,"success":true}', 200);
      }));
      final descriptor = MangaSourceDescriptor(instanceId: source.instanceId, sourceId: source.sourceId,
          name: source.name, kind: MangaRuntimeKind.javascript);
      final single = service.inspect(descriptor, manifest: manifest, source: source, cancel: cancel.future);
      await started.future;
      final group = service.probe(manifest, source, const {});
      cancel.complete();
      await expectLater(single, throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.cancelled)));
      gate.complete();
      expect((await group).groups.single.results.first.evidence, EndpointEvidenceLevel.protocolValid);
      expect(hosts, unorderedEquals(['a.example.org', 'b.example.org']));
      final skipped = await service.inspect(descriptor, manifest: manifest, source: source, budget: Duration.zero);
      expect(skipped.summary, '未测完');
      expect(skipped.health, MangaRouteHealth.unfinished);
      expect(skipped.bestRttMs, isNull);
      expect(hosts, hasLength(2));
    });

    test('已发出的短预算体检合并长预算，HTTP 传输不沿用首个截止时间', () async {
      final manifest = _api(), source = manifest.sources.single;
      final started = Completer<void>();
      var requests = 0;
      final service = _service(MockClient((_) async {
        if (++requests == 1) started.complete();
        await Future<void>.delayed(const Duration(milliseconds: 250));
        return http.Response('{"items":[]}', 200);
      }));
      final descriptor = MangaSourceDescriptor(instanceId: source.instanceId, sourceId: source.sourceId,
          name: source.name, kind: MangaRuntimeKind.javascript);
      Future<MangaSourceHealthSummary> inspect(int ms) => service.inspect(descriptor, manifest: manifest,
          source: source, budget: Duration(milliseconds: ms));
      final short = inspect(100);
      await started.future;
      final long = inspect(700);
      expect((await short).health, MangaRouteHealth.timeout);
      expect((await long).health, MangaRouteHealth.available);
      expect(requests, 1);
    });

    test('体检排在同主机探测之后耗尽预算，未发送的图源标为未测完', () async {
      final manifest = _api(), source = manifest.sources.single;
      final gate = Completer<void>(), started = Completer<void>();
      var requests = 0;
      final service = _service(MockClient((_) async {
        if (++requests == 1) started.complete();
        await gate.future;
        return http.Response('{"items":[]}', 200);
      }));
      final descriptor = MangaSourceDescriptor(instanceId: source.instanceId, sourceId: source.sourceId,
          name: source.name, kind: MangaRuntimeKind.javascript);
      final running = service.inspect(descriptor, manifest: manifest, source: source);
      try {
        await started.future;
        final queued = await service.inspect(descriptor, manifest: manifest, source: source,
            configurationRevision: 1, budget: const Duration(milliseconds: 50));
        expect(queued.health, MangaRouteHealth.unfinished);
        expect(queued.summary, '未测完');
        expect(queued.bestRttMs, isNull);
        expect(requests, 1);
      } finally {
        gate.complete();
      }
      expect((await running).health, MangaRouteHealth.available);
      expect(requests, 1);
    });

    test('取消终止在途和排队请求，不保存部分结果', () async {
      final manifest = _api(options: List.generate(18, (i) => String.fromCharCode(97 + i)));
      final cancel = Completer<void>(), started = Completer<void>(), release = Completer<void>();
      var requests = 0;
      final service = _service(MockClient((_) async {
        if (++requests == 4) started.complete();
        await release.future;
        return http.Response('', 200);
      }));
      final pending = service.probe(manifest, manifest.sources.single, const {}, cancel: cancel.future,
        autoSwitch: true, save: (_) async => fail('取消后不应保存'));
      try {
        await started.future.timeout(const Duration(seconds: 2));
        cancel.complete();
        await expectLater(pending, throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.cancelled)));
        expect(requests, 4);
      } finally {
        release.complete();
      }
    });
  });

  group('自动切换', () {
    test('全部测速合并多组偏好写入，目录失败只探测并切换目录线路', () async {
      final manifest = _manifest(
        network: [
          for (final key in ['a', 'b']) ...[
            _rule('$key.example.org', '/v1'),
            _rule('reader-$key.example.org', '/pages'),
            _rule('site-$key.example.org', '/catalog'),
            _rule('$key.example.org', '/images', image: true),
          ],
        ],
        preferences: [
          _choice('apiHost', ['a.example.org', 'b.example.org']),
          _choice('readerHost', ['reader-a.example.org', 'reader-b.example.org']),
          _choice('siteHost', ['site-a.example.org', 'site-b.example.org']),
          _choice('coverHost', ['a.example.org', 'b.example.org']),
        ],
        routes: [
          for (final (pref, kind, prefix, path) in [
            ('apiHost', 'api', '', '/v1'), ('readerHost', 'reader', 'reader-', '/pages'),
            ('coverHost', 'image', '', '/images'), ('siteHost', 'site', 'site-', '/catalog'),
          ]) {
            'prefId': pref, 'kind': kind, 'label': pref,
            'options': [
              for (final key in ['a', 'b']) {
                'value': '$prefix$key.example.org', 'probeUri': 'https://$prefix$key.example.org$path',
                'purpose': kind == 'image' ? 'image' : 'metadata',
                if (kind != 'image') 'responseFormat': 'jsonItems',
              },
            ],
          },
        ],
      );
      final seen = <String>[];
      final service = _service(MockClient((request) async {
        seen.add(request.url.path);
        return http.Response('{"items":[]}', request.url.host.endsWith('a.example.org') ? 502 : 200);
      }));
      final writes = <Map<String, String>>[];
      for (final failover in [false, true]) {
        seen.clear();
        writes.clear();
        final report = await service.probe(manifest, manifest.sources.single, const {},
          autoSwitch: true, failedGroup: failover ? 'apiHost' : null, save: (changes) async { writes.add(changes); return 17; });
        expect(report.autoSwitched, isTrue);
        expect(writes.single, {
          'apiHost': 'b.example.org',
          if (!failover) 'readerHost': 'reader-b.example.org',
          if (!failover) 'siteHost': 'site-b.example.org',
        });
        expect(seen, unorderedEquals(['/v1', '/v1', if (!failover) ...['/pages', '/pages', '/images', '/images', '/catalog', '/catalog']]));
      }
    });

    test('登录、维护和业务错误即便返回 200 也不能推荐或替换故障线路', () async {
      final manifest = _api();
      for (final body in [
        '{"code":401,"message":"login required"}',
        '<html><body><main>Login required</main></body></html>',
        '<html><main>Maintenance</main></html>',
        '{"code":1,"items":[]}', '{"code":503,"items":[]}', '{"error":403,"items":[]}',
        '{"success":false,"items":[]}', '{"message":"login required","items":[]}',
        '{"items":[1]}', '{"items":[{"key":"1"}]}', '{"ok":true}', '[1]', 'invalid',
      ]) {
        final service = _service(MockClient((request) async => request.url.host == 'a.example.org'
            ? http.Response('', 502)
            : http.Response(body, 200, headers: {'content-type': body.startsWith('<') ? 'text/html' : 'application/json'})));
        final report = await service.probe(manifest, manifest.sources.single, const {},
            autoSwitch: true, save: (_) async => fail('错误的成功响应不应写入偏好'));
        final group = report.groups.single;
        expect(group.results.last.evidence, EndpointEvidenceLevel.connectivity, reason: body);
        expect(group.results.last.health, MangaRouteHealth.unavailable, reason: body);
        expect(group.recommendedValue, isNull, reason: body);
        expect(report.autoSwitched, isFalse);
      }
    });

    test('旧包推导目标与未声明成功格式的显式目标最多证明连通性', () async {
      final legacy = _manifest(
        network: [_rule('a.example.org', '/v1'), _rule('b.example.org', '/v1')],
        preferences: [_choice('apiHost', ['a.example.org', 'b.example.org'])],
      );
      for (final manifest in [legacy, _api(contract: false)]) {
        final service = _service(MockClient((request) async => http.Response('{"items":[]}',
            request.url.host == 'a.example.org' ? 502 : 200)));
        final report = await service.probe(manifest, manifest.sources.single, const {},
            autoSwitch: true, save: (_) async => fail('未声明成功格式不应写入偏好'));
        expect(report.groups.single.results.last.evidence, EndpointEvidenceLevel.connectivity);
        expect(report.groups.single.recommendedValue, isNull);
        expect(report.autoSwitched, isFalse);
      }
    });

    test('拒绝、限流或挑战后断流也不得把当前线路当作临时网络故障', () async {
      final manifest = _api();
      for (final status in [401, 403, 429, 502, 503]) {
        final service = _service(MockClient.streaming((request, _) async {
          if (request.url.host == 'b.example.org') {
            return http.StreamedResponse(Stream.value('{"items":[]}'.codeUnits), 200);
          }
          return http.StreamedResponse(Stream.error(const SocketException('断流')), status,
              headers: {if (status >= 500) 'cf-mitigated': 'challenge'});
        }));
        final report = await service.probe(manifest, manifest.sources.single, const {},
            autoSwitch: true, save: (_) async => fail('拒绝或挑战后不可自动切线'));
        final active = report.groups.single.results.first;
        expect(active.statusCode, status);
        expect(active.failureClass.transient, isFalse);
        expect(report.autoSwitched, isFalse);
      }
    });

    test('空正文、错误 JSON 不能推荐，限流、挑战和拒绝授权不能触发换线', () async {
      final manifest = _api();
      for (final status in [200, 401, 403, 429, 500, 502, 503]) {
        final service = _service(MockClient((request) async {
          if (request.url.host == 'b.example.org') return http.Response('{"items":[]}', 200);
          return http.Response(status >= 500 ? '<title>Just a moment' : '', status);
        }));
        final report = await service.probe(manifest, manifest.sources.single, const {},
            autoSwitch: true, save: (_) async => fail('不应触发故障换线'));
        expect(report.groups.single.recommendedValue, 'b');
      }
      final invalid = _service(MockClient((_) async => http.Response('{"error":"invalid"}', 200)));
      expect((await invalid.probe(manifest, manifest.sources.single, const {})).groups.single.recommendedValue, isNull);
    });

    test('故障时只保存变化的偏好，记录可撤销的前后值', () async {
      final manifest = _api();
      final service = _service(MockClient((request) async => http.Response('{"items":[]}', request.url.host == 'a.example.org' ? 200 : 502)));
      final writes = <Map<String, String>>[];
      final preview = await service.probe(manifest, manifest.sources.single, const {'apiHost': 'b'},
        save: (changes) async { writes.add(changes); return 17; });
      expect(preview.groups.single.recommendedValue, 'a');
      expect(preview.autoSwitched, isFalse);
      expect(writes, isEmpty);
      final report = await service.probe(manifest, manifest.sources.single, const {'apiHost': 'b'},
        autoSwitch: true, save: (changes) async { writes.add(changes); return 17; });
      expect(report.autoSwitched, isTrue);
      expect(report.selectionRevision, 17);
      expect(report.groups.single.previousValue, 'b');
      expect(report.groups.single.switchedToValue, 'a');
      expect(writes.single, {'apiHost': 'a'});
      final next = await service.probe(manifest, manifest.sources.single, writes.single,
        autoSwitch: true, save: (changes) async { writes.add(changes); return 17; });
      expect(next.autoSwitched, isFalse);
      expect(writes, hasLength(1));
    });

    test('本机清单限频未发出请求，不把当前线路判为故障并切换', () async {
      final manifest = MangaPluginManifest.decode({
        ..._api().toJson(), 'pacing': {'requests': 2, 'windowMs': 60000},
      });
      final service = _service(MockClient((_) async => http.Response('', 200)));
      final report = await service.probe(manifest, manifest.sources.single, const {'apiHost': 'b'},
        autoSwitch: true, save: (_) async => fail('本机排队不应影响线路'));
      final current = report.groups.single.results.last;
      expect(current.isCurrent, isTrue);
      expect(current.failureClass, EndpointFailureClass.localQueueExhausted);
      expect(current.reason, '未测完');
      expect(current.health, MangaRouteHealth.unfinished);
      expect(current.statusCode, isNull);
      expect(report.autoSwitched, isFalse);
    });

    test('可用线路须同时快至少 20% 和 80 毫秒才切换', () {
      MangaRouteProbeResult result(String key, int ms) => MangaRouteProbeResult(
        prefId: 'apiHost', optionValue: key, optionLabel: key, health: MangaRouteHealth.available,
        rttMs: ms, evidence: EndpointEvidenceLevel.protocolValid, checkedAt: DateTime.utc(2026),
      );
      bool switchTo(int current, int best) => MangaRouteProbeService.shouldSwitch(result('a', current), result('b', best));
      expect(switchTo(400, 320), isTrue);
      expect(switchTo(500, 400), isTrue);
      expect(switchTo(500, 401), isFalse);
      expect(switchTo(200, 121), isFalse);
      expect(switchTo(200, 120), isTrue);
    });
  });
}
