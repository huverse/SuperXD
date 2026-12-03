import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/script_http.dart';

import 'edu_plugin_manifest_test.dart' show sampleManifest, parse;

const school = SchoolProfile(
  id: 'sample',
  name: '合成学校',
  adapterId: 'io.github.synthetic.kingo',
  origin: 'https://jw.example.edu',
);
Matcher failure(EduFailure code) =>
    isA<EduAdapterException>().having((e) => e.failure, 'failure', code);
void main() {
  test('只读 Cookie 名单、来源隔离、过期删除与同名覆盖', () {
    var now = DateTime.utc(2026, 12, 3);
    final jar = ScriptCookies(now: () => now);
    final manifest = parse(sampleManifest());
    jar.merge('https://other.example', 'JSESSIONID=other; Path=/; HttpOnly');
    expect(jar.read(manifest, school, 'JSESSIONID'), isNull);
    expect(
      () => jar.read(manifest, school, 'secret'),
      throwsA(failure(EduFailure.failed)),
    );
    jar.merge(school.origin, 'JSESSIONID=first%20raw; HttpOnly; Path=/');
    expect(jar.read(manifest, school, 'JSESSIONID'), 'first%20raw');
    jar.merge(school.origin, 'JSESSIONID=second; Max-Age=1');
    expect(jar.read(manifest, school, 'JSESSIONID'), 'second');
    now = now.add(const Duration(seconds: 2));
    expect(jar.read(manifest, school, 'JSESSIONID'), isNull);
    jar.merge(school.origin, 'JSESSIONID=third');
    jar.merge(school.origin, 'JSESSIONID=; Max-Age=0');
    expect(jar.read(manifest, school, 'JSESSIONID'), isNull);
    jar.merge(
      school.origin,
      'JSESSIONID=expired; Expires=Wed, 01 Jan 2020 00:00:00 GMT',
    );
    expect(jar.read(manifest, school, 'JSESSIONID'), isNull);
    final restored = ScriptCookies(now: () => now)
      ..restore(jsonDecode(jsonEncode(jar.snapshot())));
    expect(restored.read(manifest, school, 'JSESSIONID'), isNull);
  });
  test('响应去掉 Cookie，重定向不自动跟随且越界下一跳拒绝', () async {
    var count = 0;
    final jar = ScriptCookies();
    final host = ScriptHttp(
      manifest: parse(sampleManifest()),
      school: school,
      cookies: jar,
      client: MockClient((request) async {
        count++;
        return http.Response(
          '',
          302,
          headers: {
            'location': 'https://other.example/private',
            'set-cookie': 'JSESSIONID=synthetic; HttpOnly',
          },
        );
      }),
    );
    addTearDown(host.close);
    host.beginMethod();
    final response = await host.request({
      'url': '/login',
      'method': 'GET',
      'purpose': 'auth',
    });
    expect(response['status'], 302);
    expect((response['headers'] as Map).containsKey('set-cookie'), false);
    expect(count, 1);
    expect(jar.read(host.manifest, school, 'JSESSIONID'), 'synthetic');
    await expectLater(
      host.request({
        'url': response['location'],
        'method': 'GET',
        'purpose': 'auth',
      }),
      throwsA(failure(EduFailure.failed)),
    );
    expect(count, 1);
  });
  test('越界来源、路径、方法、用途与禁写头不发出请求', () async {
    final manifest = sampleManifest();
    manifest['network'] = [
      {
        'origin': r'$school',
        'pathPrefix': '/auth/',
        'methods': ['POST'],
        'purposes': ['auth'],
      },
    ];
    final host = ScriptHttp(
      manifest: parse(manifest),
      school: school,
      cookies: ScriptCookies(),
      client: MockClient((_) async => fail('不应联网')),
    );
    addTearDown(host.close);
    for (final bad in [
      {'url': 'https://evil.example/auth/'},
      {'url': '/query/'},
      {'method': 'GET'},
      {'purpose': 'query'},
      for (final header in [
        'Cookie',
        'Host',
        'Content-Length',
        'Transfer-Encoding',
        'Connection',
      ])
        {
          'headers': {header: 'value'},
        },
    ]) {
      host.beginMethod();
      await expectLater(
        host.request({
          'url': '/auth/',
          'method': 'POST',
          'purpose': 'auth',
          ...bad,
        }),
        throwsA(failure(EduFailure.failed)),
      );
    }
  });
  test('请求数量与响应上限、超时分别映射资源与网络错误', () async {
    var calls = 0;
    final host = ScriptHttp(
      manifest: parse(sampleManifest()),
      school: school,
      cookies: ScriptCookies(),
      client: MockClient((_) async {
        calls++;
        return http.Response('synthetic', 200);
      }),
    );
    addTearDown(host.close);
    host.beginMethod();
    for (var i = 0; i < 32; i++) {
      await host.request({'url': '/', 'method': 'GET', 'purpose': 'query'});
    }
    await expectLater(
      host.request({'url': '/', 'method': 'GET', 'purpose': 'query'}),
      throwsA(failure(EduFailure.failed)),
    );
    expect(calls, 32);
    host.beginMethod();
    await expectLater(
      host.request({
        'url': '/',
        'method': 'GET',
        'purpose': 'query',
        'maxBytes': 2,
      }),
      throwsA(failure(EduFailure.failed)),
    );
    final timeout = ScriptHttp(
      manifest: parse(sampleManifest()),
      school: school,
      cookies: ScriptCookies(),
      client: MockClient((_) => Completer<http.Response>().future),
    );
    addTearDown(timeout.close);
    timeout.beginMethod();
    await expectLater(
      timeout.request({
        'url': '/',
        'method': 'GET',
        'purpose': 'query',
        'timeoutMs': 20,
      }),
      throwsA(failure(EduFailure.networkTimeout)),
    );
  });
  test('取消在途请求不接收迟到 Cookie，GBK 请求和响应编码保持', () async {
    final gate = Completer<http.Response>();
    final sent = Completer<void>();
    final jar = ScriptCookies();
    final host = ScriptHttp(
      manifest: parse(sampleManifest()),
      school: school,
      cookies: jar,
      client: MockClient((request) {
        sent.complete();
        return gate.future;
      }),
    );
    addTearDown(host.close);
    host.beginMethod();
    final pending = host.request({
      'url': '/',
      'method': 'GET',
      'purpose': 'query',
    });
    final rejected = expectLater(
      pending,
      throwsA(failure(EduFailure.networkFailed)),
    );
    await sent.future;
    host.cancel();
    await rejected;
    gate.complete(
      http.Response('late', 200, headers: {'set-cookie': 'JSESSIONID=late'}),
    );
    await Future<void>.delayed(Duration.zero);
    expect(jar.values(school.origin), isEmpty);
    final text = '合成编码';
    expect(
      scriptDecode(
        scriptEncode(text, 'gbk'),
        'auto',
        contentType: 'text/html; charset=GB2312',
      ),
      text,
    );
    expect(scriptUrlEncode('检索', 'gbk'), '%BC%EC%CB%F7');
  });
}
