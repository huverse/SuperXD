import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/script_http.dart';
import 'package:superxd/edu/kingo_client.dart';

import 'edu_plugin_manifest_test.dart' show sampleManifest, parse;

const school = SchoolProfile(
  id: 'test',
  name: '合成学校',
  adapterId: 'io.github.synthetic.kingo',
  origin: 'https://jw.example.edu',
);
void main() {
  test('内置青果与共用配额在同一假时钟的请求时刻一致', () async {
    Future<List<int>> timings(bool builtin) async {
      var now = Duration.zero;
      final wake = Completer<void>();
      final waiting = Completer<void>();
      final sent = <int>[];
      Future<void> wait(Duration delay) {
        if (!waiting.isCompleted) waiting.complete();
        return wake.future;
      }

      final transport = MockClient((request) async {
        sent.add(now.inMilliseconds);
        return http.Response(
          '<h1>学生个人课表</h1><p>课程门数：0</p>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });
      final native = builtin
          ? KingoClient(
              school: school,
              client: transport,
              elapsed: () => now,
              waitForPacing: wait,
            )
          : null;
      final raw = sampleManifest()
        ..['pacing'] = [
          {
            'pathPrefixes': [
              '/wsxk/xkjg.ckdgxsxdkchj_data10319.jsp',
              '/student/xscj.stuckcj_data.jsp',
            ],
            'max': 6,
            'windowMs': 10000,
          },
        ];
      final script = builtin
          ? null
          : ScriptHttp(
              manifest: parse(raw),
              school: school,
              cookies: ScriptCookies(),
              client: transport,
              elapsedMilliseconds: () => now.inMilliseconds,
              waitForPacing: wait,
            );
      Future<void> request() async {
        if (native != null) {
          await native.fetchSchedule(
            xn: '2026',
            xq: '0',
            userCode: 'synthetic',
          );
        } else {
          script!.beginMethod();
          await script.request({
            'url': '/wsxk/xkjg.ckdgxsxdkchj_data10319.jsp',
            'method': 'GET',
            'purpose': 'query',
          });
        }
      }

      try {
        for (var i = 0; i < 6; i++) {
          await request();
        }
        final seventh = request();
        await waiting.future;
        expect(sent, List.filled(6, 0));
        now = const Duration(seconds: 10);
        wake.complete();
        await seventh;
        return sent;
      } finally {
        native?.dispose();
        script?.close();
      }
    }

    expect(await timings(false), await timings(true));
  });

  testWidgets('同组路径合计6次，跨方法保留，导出登录不排队，取消不发出', (tester) async {
    var now = 0;
    final paths = <String>[];
    final manifest = sampleManifest()
      ..['pacing'] = [
        {
          'pathPrefixes': ['/wsxk/data', '/student/data.jsp'],
          'max': 6,
          'windowMs': 10000,
        },
      ];
    final host = ScriptHttp(
      manifest: parse(manifest),
      school: school,
      cookies: ScriptCookies(),
      elapsedMilliseconds: () => now,
      client: MockClient((r) async {
        paths.add(r.url.path);
        return http.Response('ok', 200);
      }),
    );
    addTearDown(host.close);
    Future<void> issue(String path) async {
      await host.request({'url': path, 'method': 'GET', 'purpose': 'query'});
    }

    for (var i = 0; i < 6; i++) {
      host.beginMethod();
      unawaited(issue(i.isEven ? '/wsxk/data' : '/student/data.jsp'));
      await tester.pump();
    }
    expect(paths, hasLength(6));
    host.beginMethod();
    var done = false;
    unawaited(
      issue('/student/data.jsp').then((_) {
        done = true;
      }),
    );
    await tester.pump();
    expect(done, false);
    unawaited(issue('/student/data_exp.jsp'));
    unawaited(issue('/login'));
    await tester.pump();
    expect(paths, hasLength(8));
    now = 9999;
    await tester.pump(const Duration(milliseconds: 9999));
    expect(done, false);
    now = 10000;
    await tester.pump(const Duration(milliseconds: 1));
    expect(done, true);
    expect(paths, hasLength(9));
    for (var i = 0; i < 5; i++) {
      unawaited(issue('/wsxk/data'));
      await tester.pump();
    }
    final cancelled = issue('/wsxk/data');
    final check = expectLater(cancelled, throwsA(isA<EduAdapterException>()));
    await tester.pump();
    final count = paths.length;
    host.cancel();
    await tester.pump();
    await check;
    now += 10000;
    await tester.pump(const Duration(seconds: 10));
    expect(paths.length, count);
  });
  testWidgets('命中两份配额时在实际放行时同时记账', (tester) async {
    var now = 0;
    final sent = <String>[];
    final manifest = sampleManifest()
      ..['pacing'] = [
        {
          'pathPrefixes': ['/a'],
          'max': 1,
          'windowMs': 1000,
        },
        {
          'pathPrefixes': ['/a', '/b'],
          'max': 1,
          'windowMs': 2000,
        },
      ];
    final host = ScriptHttp(
      manifest: parse(manifest),
      school: school,
      cookies: ScriptCookies(),
      elapsedMilliseconds: () => now,
      client: MockClient((r) async {
        sent.add(r.url.path);
        return http.Response('ok', 200);
      }),
    );
    addTearDown(host.close);
    host.beginMethod();
    Future<void> issue(String path) async {
      await host.request({'url': path, 'method': 'GET', 'purpose': 'query'});
    }

    unawaited(issue('/b'));
    await tester.pump();
    unawaited(issue('/a'));
    await tester.pump();
    expect(sent, ['/b']);
    now = 2000;
    await tester.pump(const Duration(seconds: 2));
    expect(sent, ['/b', '/a']);
    unawaited(issue('/a'));
    await tester.pump();
    now = 3000;
    await tester.pump(const Duration(seconds: 1));
    expect(sent, hasLength(2));
    now = 4000;
    await tester.pump(const Duration(seconds: 1));
    expect(sent, hasLength(3));
  });
  test('旧字段、空前缀列表、过多前缀和非法前缀拒收', () {
    for (final rule in [
      {'pathPrefix': '/', 'max': 6, 'windowMs': 10000},
      {'pathPrefixes': <String>[], 'max': 6, 'windowMs': 10000},
      {'pathPrefixes': List.filled(9, '/'), 'max': 6, 'windowMs': 10000},
      {
        'pathPrefixes': ['x'],
        'max': 6,
        'windowMs': 10000,
      },
    ]) {
      expect(
        () => parse(sampleManifest()..['pacing'] = [rule]),
        throwsA(anything),
      );
    }
  });

  testWidgets('学校含 /jwweb 基础路径时，青果 JS 配额仍按 10 秒 6 次并守段边界', (tester) async {
    const subSchool = SchoolProfile(
      id: 'sub',
      name: '合成子路径学校',
      adapterId: 'io.github.huverse.kingo',
      origin: 'https://jw.example.edu/jwweb',
    );
    var now = 0;
    final sent = <String>[];
    final manifest = sampleManifest()
      ..['pacing'] = [
        {
          'pathPrefixes': [
            '/wsxk/xkjg.ckdgxsxdkchj_data10319.jsp',
            '/student/xscj.stuckcj_data.jsp',
          ],
          'max': 6,
          'windowMs': 10000,
        },
      ];
    final host = ScriptHttp(
      manifest: parse(manifest),
      school: subSchool,
      cookies: ScriptCookies(),
      elapsedMilliseconds: () => now,
      client: MockClient((r) async {
        sent.add(r.url.path);
        return http.Response('ok', 200);
      }),
    );
    addTearDown(host.close);
    host.beginMethod();
    for (var i = 0; i < 6; i++) {
      unawaited(
        host.request({
          'url': '/wsxk/xkjg.ckdgxsxdkchj_data10319.jsp',
          'method': 'GET',
          'purpose': 'query',
        }),
      );
      await tester.pump();
    }
    expect(sent, hasLength(6));
    var seventhDone = false;
    unawaited(
      host
          .request({
            'url': '/student/xscj.stuckcj_data.jsp',
            'method': 'POST',
            'purpose': 'query',
          })
          .then((_) => seventhDone = true),
    );
    await tester.pump();
    expect(seventhDone, isFalse);
    // 非段边界同前缀名不占配额也不排队。
    await host.request({
      'url': '/student/xscj.stuckcj_data.jsp.bak',
      'method': 'GET',
      'purpose': 'query',
    });
    expect(sent, hasLength(7));
    expect(seventhDone, isFalse);
    now = 10000;
    await tester.pump(const Duration(seconds: 10));
    expect(seventhDone, isTrue);
    expect(sent, hasLength(8));
  });
}
