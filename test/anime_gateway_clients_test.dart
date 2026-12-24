import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart'
    show AnimeBangumiClient;
import 'package:superxd/gateway/anime/anime_gateway_http.dart';

import 'anime_gateway_bangumi.dart' show registerBangumiTests;
import 'anime_gateway_dandan.dart' show registerDanDanTests;
import 'anime_gateway_media.dart' show registerMediaTests;
import 'anime_gateway_trace.dart' show registerTraceTests;

Matcher _error(AnimeGatewayError code) =>
    isA<AnimeGatewayException>().having((e) => e.code, 'code', code);

// 单站协议样本按请求顺序回放。其他站点模拟断网，不能消费原站下一轮的响应。
// 多站成功、全部断网、备用站坏 JSON 与错番由 anime_catalog_gateway_test.dart 独立回放。
final class _SingleOriginReplay extends http.BaseClient {
  _SingleOriginReplay(this.originClient);
  final http.Client originClient;
  String? _origin;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    _origin ??= request.url.origin;
    if (request.url.origin != _origin) {
      throw http.ClientException('备用站断开', request.url);
    }
    return originClient.send(request);
  }

  @override
  void close() => originClient.close();
}

void main() {
  group('Bangumi 单站协议回放', () {
    setUp(() {
      AnimeBangumiClient.wrapReplayClient = _SingleOriginReplay.new;
      addTearDown(() => AnimeBangumiClient.wrapReplayClient = null);
    });
    registerBangumiTests();
  });
  registerTraceTests();
  registerDanDanTests();
  registerMediaTests();

  group('动漫请求内核', () {
    final url = Uri.https('host.example', '/private-path', {
      'q': 'query-value',
    });

    test('仅放行公网 HTTPS，拒绝混合进制、本机别名、映射地址和 NAT64 内网', () {
      for (final value in [
        'http://host.example',
        'https://someone@host.example',
        'https://host.example:0',
        'https://host.example:65536',
        'https://host.example/#data',
        'https://本机',
        'https://printer',
        'https://a.lan',
        'https://a.local',
        'https://a.localhost',
        'https://a.internal',
        'https://127.0.0.1.',
        'https://127.1',
        'https://2130706433',
        'https://0x7f000001',
        'https://0x7f.0.0.1',
        'https://0177.0.0.1',
        'https://169.254.169.254',
        'https://198.18.0.1',
        'https://100.64.0.1',
        'https://[::1]',
        'https://[::ffff:127.0.0.1]',
        'https://[64:ff9b::c0a8:1]',
        'https://[fd00::123]',
      ]) {
        expect(animePublicHttps(Uri.parse(value)), isFalse, reason: value);
      }
      expect(animePublicHttps(url), isTrue);
      expect(animePublicHttps(Uri.parse('https://8.8.8.8:8443/')), isTrue);
      expect(
        animePublicHttps(Uri.parse('https://[2606:4700:4700::1111]')),
        isTrue,
      );
    });

    test('连接对端不是公网属于网络故障，不能误报用户关闭动漫联网', () async {
      final gateway = AnimeGatewayHttp(
        'Test',
        client: MockClient((request) async {
          throw CampusHttpPrivateAddress(request.url.host);
        }),
      );
      addTearDown(gateway.close);
      await expectLater(
        gateway.send('GET', url, action: 'detail'),
        throwsA(_error(AnimeGatewayError.network)),
      );
    });

    test('429 搜索验证同时保留验证标记和等待时间，普通限流不触发验证', () async {
      var challenge = true;
      final gateway = AnimeGatewayHttp(
        'Test',
        client: MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(challenge ? '<title>搜索验证</title>' : '请求过多'),
            429,
            headers: {'Retry-After': '17'},
          ),
        ),
      );
      addTearDown(gateway.close);
      for (challenge in [true, false]) {
        await expectLater(
          gateway.send('GET', url, action: 'search'),
          throwsA(
            isA<AnimeGatewayException>()
                .having((e) => e.code, '分类', AnimeGatewayError.rateLimited)
                .having((e) => e.requiresVerification, '验证页', challenge)
                .having(
                  (e) => e.retryAfter,
                  '等待时间',
                  const Duration(seconds: 17),
                ),
          ),
        );
      }
    });

    test('策略拒绝不建请求，异常不会把调用方错误文本带出', () async {
      var sent = 0;
      final gateway = AnimeGatewayHttp(
        'Test',
        onBeforeRequest: () => throw StateError('private'),
        client: MockClient((request) async {
          sent++;
          return http.Response('', 200);
        }),
      );
      addTearDown(gateway.close);
      await expectLater(
        gateway.send('GET', url, action: 'detail'),
        throwsA(_error(AnimeGatewayError.denied)),
      );
      expect(sent, 0);
    });

    test('联网策略同步返回 false 时拒绝访问', () async {
      var sent = 0;
      final gateway = AnimeGatewayHttp(
        'Test',
        onBeforeRequest: () => false,
        client: MockClient((request) async {
          sent++;
          return http.Response('', 200);
        }),
      );
      addTearDown(gateway.close);
      await expectLater(
        gateway.send('GET', url, action: 'detail'),
        throwsA(_error(AnimeGatewayError.denied)),
      );
      expect(sent, 0);
    });

    test('策略尚未返回时能撤销，旧策略通过也不补发，下一代可继续', () async {
      final pending = Completer<bool>();
      var sent = 0;
      final gateway = AnimeGatewayHttp(
        'Test',
        onBeforeRequest: () => pending.future,
        client: MockClient((request) async {
          sent++;
          return http.Response('ok', 200);
        }),
      );
      addTearDown(gateway.close);
      final first = gateway.send('GET', url, action: 'detail');
      gateway.cancelPending();
      await expectLater(first, throwsA(_error(AnimeGatewayError.cancelled)));
      pending.complete(true);
      expect(await gateway.send('GET', url, action: 'detail'), 'ok');
      expect(sent, 1);
      gateway.close();
      await expectLater(
        gateway.send('GET', url, action: 'detail'),
        throwsA(_error(AnimeGatewayError.cancelled)),
      );
    });

    test('传输不响应时仍按时返回且只访问一次', () async {
      final lateReply = Completer<http.Response>();
      var sent = 0;
      final gateway = AnimeGatewayHttp(
        'Test',
        client: MockClient((request) {
          sent++;
          return lateReply.future;
        }),
      );
      addTearDown(gateway.close);
      await expectLater(
        gateway.send(
          'GET',
          url,
          action: 'detail',
          timeout: const Duration(milliseconds: 30),
        ),
        throwsA(_error(AnimeGatewayError.timeout)),
      );
      lateReply.complete(http.Response('late', 200));
      expect(sent, 1);
    });

    test('跟随公网跳转且限流大正文保留状态并解析 Retry-After', () async {
      var sent = 0;
      final gateway = AnimeGatewayHttp(
        'Test',
        client: MockClient((request) async {
          sent++;
          expect(request.followRedirects, isFalse);
          return sent == 1
              ? http.Response(
                  'redirect',
                  307,
                  headers: {'location': 'https://other.example/'},
                )
              : http.Response(
                  'rate limit',
                  429,
                  headers: {'Retry-After': '23'},
                );
        }),
      );
      addTearDown(gateway.close);
      await expectLater(
        gateway.send('GET', url, action: 'detail', limit: 1),
        throwsA(
          isA<AnimeGatewayException>()
              .having((e) => e.statusCode, 'statusCode', 429)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 23),
              ),
        ),
      );
      expect(sent, 2);
    });

    test('跨站跳转仅保留浏览器公开头，遇到内网地址立即停止', () async {
      final seen = <http.Request>[];
      final gateway = AnimeGatewayHttp(
        'Test',
        client: MockClient((req) async {
          seen.add(req);
          return http.Response(
            '',
            302,
            headers: {
              'location': seen.length == 1
                  ? 'https://other.example/detail'
                  : 'https://127.0.0.1/private',
            },
          );
        }),
      );
      addTearDown(gateway.close);
      await expectLater(
        gateway.send(
          'GET',
          url,
          action: 'detail',
          headers: {
            'Authorization': 'Bearer sample',
            'Cookie': 'a=b',
            'X-Private': 'sample',
            'User-Agent': 'Browser',
          },
        ),
        throwsA(_error(AnimeGatewayError.denied)),
      );
      expect(seen, hasLength(2));
      expect(seen.last.headers['authorization'], isNull);
      expect(seen.last.headers['cookie'], isNull);
      expect(seen.last.headers['x-private'], isNull);
      expect(seen.last.headers['user-agent'], 'Browser');
    });

    test('同站 POST 303 改为 GET 并保留会话，307 不跨站重发正文', () async {
      final seen = <http.Request>[];
      final gateway = AnimeGatewayHttp(
        'Test',
        client: MockClient((req) async {
          seen.add(req);
          if (seen.length == 1) {
            return http.Response('', 303, headers: {'location': '/landing'});
          }
          if (seen.length == 2) return http.Response('ok', 200);
          return http.Response(
            '',
            307,
            headers: {'location': 'https://other.example/detail'},
          );
        }),
      );
      addTearDown(gateway.close);
      Future<String> send() => gateway.send(
        'POST',
        url,
        action: 'search',
        body: 'sample',
        headers: const {'Cookie': 'a=b', 'Content-Type': 'application/json'},
      );
      expect(await send(), 'ok');
      expect(seen.last.url.path, '/landing');
      expect(seen.last.method, 'GET');
      expect(seen.last.headers['cookie'], 'a=b');
      expect(seen.last.headers['content-type'], isNull);
      expect(seen.last.body, isEmpty);
      await expectLater(send(), throwsA(_error(AnimeGatewayError.denied)));
      expect(seen, hasLength(3));
    });

    test('规则浏览器会话不跨端口或协议，拒绝注入换行且按时过期', () {
      var now = DateTime.utc(2026, 12, 24);
      final jar = AnimeSourceCookieJar(now: () => now);
      expect(
        jar.save('id', url, cookie: 'a=b\r\n', userAgent: 'Browser'),
        isFalse,
      );
      expect(jar.save('id', url, cookie: 'a=b', userAgent: 'Browser'), isTrue);
      expect(jar.headersFor('id', url)['cookie'], 'a=b');
      expect(jar.headersFor('id', url.replace(port: 8443)), isEmpty);
      expect(jar.headersFor('id', url.replace(scheme: 'http')), isEmpty);
      now = now.add(const Duration(hours: 3));
      expect(jar.headersFor('id', url), isEmpty);
      expect(
        animePublicMediaUri('http://media.example:8080/abc.mp4'),
        isNotNull,
      );
      expect(animePublicMediaUri('http://10.0.0.1:8080/abc.mp4'), isNull);
      expect(animePublicMediaUri('http://127.1:8080/abc.mp4'), isNull);
    });

    test('Retry-After 兼容 HTTP 日期，畸形、负值、溢出与缺失不伪造冷却', () {
      final future = HttpDate.format(
        DateTime.now().toUtc().add(const Duration(minutes: 1)),
      );
      expect(animeRetryAfter(future)?.inSeconds, inInclusiveRange(57, 60));
      expect(animeRetryAfter('Wed, 21 Oct 2015 07:28:00 GMT'), Duration.zero);
      for (final invalid in [null, '', '-1', '0x10', 'foo', '9' * 18]) {
        expect(animeRetryAfter(invalid), isNull);
      }
    });

    test('成功响应仍受长度与严格 UTF-8 校验约束', () async {
      var sent = 0;
      final gateway = AnimeGatewayHttp(
        'Test',
        client: MockClient(
          (request) async => ++sent == 1
              ? http.Response('too long', 200)
              : http.Response.bytes([0xff], 200),
        ),
      );
      addTearDown(gateway.close);
      await expectLater(
        gateway.send('GET', url, action: 'search', limit: 2),
        throwsA(_error(AnimeGatewayError.tooLarge)),
      );
      await expectLater(
        gateway.send('GET', url, action: 'search'),
        throwsA(_error(AnimeGatewayError.invalidResponse)),
      );
    });

    test('开发者诊断和网络异常只保留固定动作，不透出地址、用户输入和认证信息', () async {
      final messages = <String>[];
      final log = campusLog;
      final diagnostics = campusDiagnostics;
      addTearDown(() {
        campusLog = log;
        campusDiagnostics = diagnostics;
      });
      campusLog = messages.add;
      campusDiagnostics = true;
      final gateway = AnimeGatewayHttp(
        'Test',
        client: MockClient((request) async {
          throw http.ClientException(
            'token-value ${request.body}',
            request.url,
          );
        }),
      );
      addTearDown(gateway.close);
      try {
        await gateway.send(
          'POST',
          url,
          action: 'search',
          headers: {
            'Authorization': 'Bearer token-value',
            'X-Signature': 'test-signature',
          },
          body: 'sample-keyword',
        );
        fail('应返回网络错误');
      } on AnimeGatewayException catch (error) {
        expect(error.code, AnimeGatewayError.network);
        expect(messages.single, contains('path=/search '));
        for (final sensitive in [
          'host.example',
          'private-path',
          'query-value',
          'token-value',
          'test-signature',
          'sample-keyword',
        ]) {
          expect('$messages $error', isNot(contains(sensitive)));
        }
      }
    });

    test('TTL 从写入算起，替换、LRU 淘汰和总权重同时生效', () {
      var now = DateTime.utc(2026);
      final cache = AnimeTtlCache<int, String>(
        capacity: 2,
        maxWeight: 4,
        ttl: const Duration(minutes: 1),
        now: () => now,
      );
      cache.put(1, 'A', weight: 2);
      cache.put(2, 'B', weight: 1);
      now = now.add(const Duration(seconds: 50));
      expect(cache.get(1), 'A');
      cache.put(3, 'C', weight: 1);
      expect(cache.get(2), isNull);
      now = now.add(const Duration(seconds: 10));
      expect(cache.get(1), isNull);
      expect(cache.get(3), 'C');
      cache.put(4, 'D', weight: 4);
      expect(cache.get(3), isNull);
      cache.put(4, 'E', weight: 2);
      cache.put(5, 'F', weight: 2);
      expect(cache.get(4), 'E');
      cache.put(4, 'G', weight: 5);
      expect(cache.get(4), isNull);
      cache.clear();
      expect(cache.get(5), isNull);
    });
  });
}
