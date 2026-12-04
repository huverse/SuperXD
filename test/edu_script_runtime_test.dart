import 'dart:async';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/script_http.dart';
import 'package:superxd/edu/script_runtime.dart';

import 'edu_plugin_manifest_test.dart' show sampleManifest, parse;

const school = SchoolProfile(
  id: 'synthetic',
  name: '合成学校',
  adapterId: 'io.github.synthetic.kingo',
  origin: 'https://jw.example.edu',
);
String source(String method) =>
    'defineAdapter({login:async()=>{$method},profile:()=>({loginId:"synthetic"}),terms:()=>({terms:[]})});';
Future<ScriptRunResult> run(
  String code, {
  String method = 'login',
  Duration limit = const Duration(seconds: 10),
  ScriptRuntime? runtime,
  http.Client? client,
  void Function(String level, String message)? log,
}) async {
  final manifest = parse(sampleManifest());
  final cookies = ScriptCookies();
  final host = ScriptHttp(
    manifest: manifest,
    school: school,
    cookies: cookies,
    client: client ?? MockClient((_) async => http.Response('synthetic', 200)),
  );
  final worker = runtime ?? ScriptRuntime();
  try {
    return await worker.run(
      manifest: manifest,
      school: school,
      source: code,
      method: method,
      input: {},
      session: {},
      http: host,
      cookies: cookies,
      wallLimit: limit,
      log: log,
    );
  } finally {
    worker.close();
    host.close();
  }
}

void main() {
  test('脚本日志由监督方记录、掩码 Cookie/链接/页面，关闭诊断不记', () async {
    final previous = campusLog;
    final enabled = campusDiagnostics;
    final lines = <String>[];
    final memory = <String>[];
    campusLog = lines.add;
    campusDiagnostics = true;
    try {
      await run(
        source(
          'await sxd.http.request({url:"/",method:"GET",purpose:"auth"});sxd.log("info","memory-only-marker SECRET https://synthetic.example/path");sxd.log("warn","<html>synthetic page</html>");return 1;',
        ),
        log: (_, message) => memory.add(message),
        client: MockClient(
          (_) async => http.Response(
            'ok',
            200,
            headers: {'set-cookie': 'JSESSIONID=SECRET'},
          ),
        ),
      );
      expect(
        lines.any(
          (line) =>
              line.contains('SECRET') ||
              line.contains('synthetic.example') ||
              line.contains('synthetic page'),
        ),
        false,
      );
      expect(memory.first, contains('memory-only-marker'));
      expect(memory.join(), isNot(contains('SECRET')));
      expect(lines.join(), isNot(contains('memory-only-marker')));
      expect(lines.any((line) => line.contains('[EduPlugin]')), true);
      lines.clear();
      campusDiagnostics = false;
      await run(source('sxd.log("info","synthetic");return 1;'));
      expect(lines, isEmpty);
    } finally {
      campusLog = previous;
      campusDiagnostics = enabled;
    }
  });

  test('worker 宿主往返、JSON 与方法间状态隔离', () async {
    final code = source(
      'globalThis.privateValue=42;const response=await sxd.http.request({url:"/",method:"GET",purpose:"query"});return {text:response.text,secret:typeof privateValue};',
    );
    expect((await run(code)).output['ok'], true);
    expect(
      ((await run(source('return {secret:typeof privateValue};')))
              .output['value']
          as Map)['secret'],
      'undefined',
    );
  });
  test('没有 eval、各类 constructor 和默认 Web API', () async {
    final output = (await run(
      source(
        'return [typeof eval,typeof Function,typeof (()=>{}).constructor,typeof (async()=>{}).constructor,typeof (function*(){}).constructor,typeof (async function*(){}).constructor,typeof fetch,typeof console,typeof setTimeout,typeof TextEncoder];',
      ),
    )).output;
    expect(output['value'], List.filled(10, 'undefined'));
  });
  test('自检不联网，defineAdapter 必须一次且方法与能力一致', () async {
    for (final script in [
      '0;',
      'defineAdapter({});',
      'defineAdapter({});defineAdapter({});',
      source('return 1;').replaceFirst('profile:', 'extra:'),
    ]) {
      expect((await run(script, method: 'check')).output['scriptError'], true);
    }
    expect(
      (await run(source('return 1;'), method: 'check')).output['ok'],
      true,
    );
  });
  test('普通死循环按段预算结束并回收 worker', () async {
    final watch = Stopwatch()..start();
    await expectLater(
      run(source('while(true){}')),
      throwsA(
        isA<EduAdapterException>().having(
          (e) => e.failure,
          'code',
          EduFailure.failed,
        ),
      ),
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(ScriptRuntime.abandonedWorkers, 0);
    expect((await run(source('return 42;'))).output['value'], 42);
  });
  test('取消正在等待的 HTTP 立即返回，关闭后晚到结果不执行', () async {
    final runtime = ScriptRuntime();
    final sent = Completer<void>();
    final gate = Completer<http.Response>();
    final future = run(
      source(
        'await sxd.http.request({url:"/",method:"GET",purpose:"auth"});return 42;',
      ),
      runtime: runtime,
      client: MockClient((_) {
        sent.complete();
        return gate.future;
      }),
    );
    final failed = expectLater(future, throwsA(isA<EduAdapterException>()));
    await sent.future;
    runtime.cancel();
    await failed.timeout(const Duration(seconds: 1));
    // 取消后零延迟紧接着调用，正常取消不标弃置，新调用立即可跑。
    expect((await run(source('return 42;'))).output['value'], 42);
    gate.complete(http.Response('late', 200));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(ScriptRuntime.abandonedWorkers, 0);
  });

  test('持有运行或取消中名额的后台 isolate 被销毁后，名额自动收回', () async {
    final started = ReceivePort();
    final isolate = await Isolate.spawn((SendPort notify) async {
      final manifest = parse(sampleManifest());
      final cookies = ScriptCookies();
      final gate = Completer<http.Response>();
      final host = ScriptHttp(
        manifest: manifest,
        school: school,
        cookies: cookies,
        client: MockClient((_) {
          notify.send('in-http');
          return gate.future;
        }),
      );
      final runtime = ScriptRuntime();
      unawaited(
        runtime
            .run(
              manifest: manifest,
              school: school,
              source: source(
                'await sxd.http.request({url:"/",method:"GET",purpose:"auth"});return 1;',
              ),
              method: 'login',
              input: {},
              session: {},
              http: host,
              cookies: cookies,
            )
            .catchError((Object _) => ScriptRunResult(const {}, const {}, Duration.zero, Duration.zero, Duration.zero)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      runtime.cancel();
      notify.send('cancelled');
      await Completer<void>().future;
    }, started.sendPort);
    final events = StreamIterator<Object?>(started);
    expect(await events.moveNext(), true);
    expect(events.current, 'in-http');
    expect(await events.moveNext(), true);
    expect(events.current, 'cancelled');
    // 模拟系统在 worker onExit 送达前直接销毁后台引擎 isolate。
    isolate.kill(priority: Isolate.immediate);
    await events.cancel();
    started.close();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(ScriptRuntime.abandonedWorkers, 0);
    expect((await run(source('return 42;'))).output['value'], 42);
  });

  test('日志掩码覆盖额外认证源的 Cookie 与 sxd.session 长令牌', () async {
    final rawManifest = sampleManifest();
    rawManifest['network'] = [
      {
        'origin': r'$school',
        'pathPrefix': '/',
        'methods': ['GET', 'POST'],
        'purposes': ['auth', 'query'],
      },
      {
        'origin': 'https://sso.example.edu',
        'pathPrefix': '/',
        'methods': ['GET'],
        'purposes': ['auth'],
      },
    ];
    final manifest = parse(rawManifest);
    final cookies = ScriptCookies();
    final host = ScriptHttp(
      manifest: manifest,
      school: school,
      cookies: cookies,
      client: MockClient(
        (_) async => http.Response(
          'ok',
          200,
          headers: {'set-cookie': 'CASTGC=SSO_COOKIE_SECRET'},
        ),
      ),
    );
    final runtime = ScriptRuntime();
    final previous = campusDiagnostics;
    final memory = <String>[];
    campusDiagnostics = true;
    try {
      await runtime.run(
        manifest: manifest,
        school: school,
        source: source(
          'await sxd.http.request({url:"https://sso.example.edu/",method:"GET",purpose:"auth"});'
          'sxd.session.set("newTok","NEW_SESSION_TOK");'
          'sxd.log("info","leak SSO_COOKIE_SECRET INIT_SESSION_TOK NEW_SESSION_TOK short7");'
          'return 1;',
        ),
        method: 'login',
        input: {},
        session: {'initTok': 'INIT_SESSION_TOK', 'short': 'short7'},
        http: host,
        cookies: cookies,
        log: (_, msg) => memory.add(msg),
      );
      expect(memory.single, isNot(contains('SSO_COOKIE_SECRET')));
      expect(memory.single, isNot(contains('INIT_SESSION_TOK')));
      expect(memory.single, isNot(contains('NEW_SESSION_TOK')));
      expect(memory.single, contains('short7'));
    } finally {
      campusDiagnostics = previous;
      runtime.close();
      host.close();
    }
  });
}
