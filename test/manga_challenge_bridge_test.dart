import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/device/manga_challenge_bridge.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
import 'package:superxd/gateway/manga/manga_script_arbiter.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_source_vault.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

import 'toolbox_test_support.dart';

class _Workspace extends Fake implements MangaWorkspacePort {
  final saved = <MangaChallengeSession>[];

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => const [
    MangaSourceDescriptor(instanceId: 'feed', sourceId: MihonSourceId(42), kind: MangaRuntimeKind.https, name: '书库'),
  ];

  @override
  Future<void> saveSourceSession(String sourceId, MangaChallengeSession session) async {
    expect(sourceId, 'feed');
    saved.add(session);
  }
}

MangaInteraction _access(_Workspace workspace, MangaChallengeBridgePort bridge) {
  final service = MangaService(workspace: workspace, publisher: FakePublisher(), challengeBridge: bridge)
    ..reportAccess(workspace, unlocked: true);
  addTearDown(service.dispose);
  return MangaInteraction(() => service, 'feed');
}

final class _Policy implements NetworkPolicy {
  NetworkMode mode = NetworkMode.online;
  NetworkService? denied;

  @override
  bool allows(NetworkService service) => service != denied && networkModeAllows(mode, service);
}

final class _Display implements DisplayOrientationPort {
  final events = <bool>[];
  final owners = <Object>{};
  bool unsupported = false;

  @override
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed) async {
    if (suppressed) {
      if (unsupported) throw UnsupportedError('不支持防截屏');
      owners.add(owner);
    } else {
      expect(owners.remove(owner), isTrue);
    }
    events.add(suppressed);
  }

  @override
  DisplayLease acquire(Object owner, DisplayOrientationRequest orientation, DisplayUiChrome chrome) =>
      throw UnsupportedError('本测试不改变方向');
}

const _host = 'library.example.org';
const _url = 'https://$_host/feed';
const _channel = MethodChannel('superxd/manga_challenge');
MangaChallengeRequest request([String url = _url]) => MangaChallengeRequest(
  sourceId: 'feed',
  sourceName: '书库',
  targetUrl: Uri.parse(url),
  allowedHosts: const {_host},
  reason: MangaChallengeReason.protectedPage,
);

final _config = MangaRemoteServerConfig(
  instanceId: 'library',
  kind: MangaRemoteKind.komga,
  displayName: '合成书库',
  origin: Uri.parse(_url),
  authKind: MangaRemoteAuthKind.bearer,
  secret: 'sample-credential',
);

Future<MangaRemoteException> _failure(Future<Object?> call) async {
  try {
    await call;
    fail('应拒绝本次操作');
  } on MangaRemoteException catch (error) {
    return error;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  test('手动验证保留完整 HTTPS 地址，受联网权限与白名单约束，完成后只提取白名单会话', () async {
    final policy = _Policy()..mode = NetworkMode.local;
    final bridge = DeviceMangaChallengeBridge(network: policy);
    final calls = <MethodCall>[];
    final result = Completer<Object?>();
    messenger.setMockMethodCallHandler(_channel, (call) {
      calls.add(call);
      return result.future;
    });
    for (final service in [NetworkService.mangaBrowse, NetworkService.mangaRemote]) {
      policy.denied = service;
      expect((await _failure(bridge.open(request()))).code, MangaErrorCode.restricted);
    }
    policy.denied = null;
    for (final url in [
      'http://$_host/', 'https://evil.example.org/', 'https://$_host.evil.example.org/',
      'file:///tmp/example', 'content://$_host/feed', 'intent://$_host/feed', 'javascript:void(0)',
      'https://x@$_host/feed', 'https://$_host:65536/feed', '$_url?x=${'a' * 8192}',
    ]) {
      expect((await _failure(bridge.open(request(url)))).code, MangaErrorCode.restricted);
    }
    expect(calls, isEmpty);
    final url = '$_url?next=%2Ffeed%2Fall&query=${'a' * 2048}#page-1';
    final first = bridge.open(request(url));
    expect((await _failure(bridge.open(request()))).code, MangaErrorCode.restricted);
    policy.denied = NetworkService.mangaRemote;
    result.complete({
      'completed': true,
      'cookies': {_host: 'cf_clearance=sample; sid=1', 'evil.example.org': 'leak=1'},
      'userAgent': 'SuperXD-Test/1.0',
    });
    final cancelled = await first;
    expect(cancelled.completed, isFalse);
    expect(cancelled.session, isNull);
    expect(calls.single.method, 'open');
    expect(calls.single.arguments, {'targetUrl': url, 'allowedHosts': [_host]});
    policy.denied = null;
    final outcome = await bridge.open(request());
    expect(outcome.completed, isTrue);
    expect(outcome.session!.cookiesByHost, {_host: 'cf_clearance=sample; sid=1'});
    expect(outcome.session!.cookiesByHost.containsKey('evil.example.org'), isFalse);
    expect(outcome.session!.userAgent, 'SuperXD-Test/1.0');
    messenger.setMockMethodCallHandler(_channel, null);
    expect((await _failure(bridge.open(request()))).code, MangaErrorCode.unsupported);
  });

  test('隔离会话写入安全库后仅向匹配白名单主机重放，跨源剥离、过期自动失效且可清除', () async {
    final vault = MemoryMangaSourceVault();
    var now = DateTime.utc(2026, 12, 19, 10, 0);
    final session = MangaChallengeSession.sanitize(
      rawCookies: {
        _host: 'cf_clearance=ok; path_token=1',
        'evil.example.org': 'forged=1',
      },
      allowedHosts: const {_host},
      rawUserAgent: 'SuperXD-Agent/2.0',
      now: now,
    )!;
    await vault.saveSession(_config.instanceId, session);
    expect(await vault.hasSession(_config.instanceId, now: now), isTrue);

    final seen = <http.Request>[];
    final transport = MangaRemoteHttp(
      network: const OnlineNetworkPolicy(),
      now: () => now,
      readSession: (id) => vault.readSession(id, now: now),
      client: MockClient((r) async {
        seen.add(r);
        if (r.url.host == _host && r.url.path == '/redirect') {
          return http.Response('', 302, headers: {'location': 'https://cdn.other.example/img.png'});
        }
        if (r.url.host == 'cdn.other.example') {
          return http.Response.bytes(
            const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        return http.Response('{"ok":true}', 200, headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(transport.close);

    await transport.send(_config, Uri.parse('$_url/books'));
    expect(seen.last.headers['cookie'], 'cf_clearance=ok; path_token=1');
    expect(seen.last.headers['user-agent'], 'SuperXD-Agent/2.0');

    // 跨源重定向时必须剥离 Cookie 与 User-Agent。
    await transport.page(_config, Uri.parse('https://$_host/redirect'));
    expect(seen.last.url.host, 'cdn.other.example');
    expect(seen.last.headers.containsKey('cookie'), isFalse);
    expect(seen.last.headers.containsKey('user-agent'), isFalse);

    // 过期后自动忽略并清理存储。
    now = now.add(MangaChallengeSession.defaultTtl + const Duration(minutes: 1));
    await transport.send(_config, Uri.parse('$_url/after-expiry'));
    expect(seen.last.headers.containsKey('cookie'), isFalse);
    expect(await vault.hasSession(_config.instanceId, now: now), isFalse);

    // 手动清除后立刻失效。
    await vault.saveSession(_config.instanceId, MangaChallengeSession.sanitize(
      rawCookies: {_host: 'sid=fresh'},
      allowedHosts: const {_host},
      now: now,
    )!);
    expect(await vault.hasSession(_config.instanceId, now: now), isTrue);
    await vault.clearSession(_config.instanceId);
    expect(await vault.hasSession(_config.instanceId, now: now), isFalse);
  });

  test('区分 403 授权错误和 403、503 验证页，保留同源的失败地址，自动任务不产生入口', () async {
    final policy = _Policy();
    var status = 403;
    var headers = <String, String>{};
    var body = 'unauthorized';
    final wireUrls = <Uri>[];
    final transport = MangaRemoteHttp(network: policy, client: MockClient((r) async {
      wireUrls.add(r.url);
      return http.Response(body, status, headers: headers);
    }));
    addTearDown(transport.close);
    final uri = Uri.parse('$_url/page?key=synthetic#viewer');
    expect((await _failure(transport.send(_config, uri))).code, MangaErrorCode.unauthorized);
    for (final code in [403, 503]) {
      status = code;
      for (final value in ['', '<title>Just a moment...</title>', '<script>window._cf_chl_opt={}</script>${' ' * 65536}']) {
        body = value;
        headers = value.isEmpty ? {'cf-mitigated': 'challenge'} : {};
        for (final error in [
          await _failure(transport.send(_config, uri)),
          await _failure(transport.page(_config, uri)),
        ]) {
          expect(error.code, MangaErrorCode.challengeRequired);
          expect(error.statusCode, code);
          expect(error.challenge!.targetUrl, uri);
          expect(error.challenge!.allowedHosts, {_host});
          expect(error.toString(), isNot(contains(_host)));
        }
      }
    }
    for (final purpose in [MangaPurpose.download, MangaPurpose.prefetch, MangaPurpose.maintenance]) {
      expect((await _failure(transport.page(_config, uri, purpose: purpose))).challenge, isNull);
    }
    policy.mode = NetworkMode.local;
    expect((await _failure(transport.send(_config, uri))).challenge?.targetUrl, uri);
    policy.denied = NetworkService.mangaBrowse;
    expect((await _failure(transport.send(_config, uri))).challenge, isNull);
    expect(wireUrls, everyElement(uri.removeFragment()));
  });

  test('跨源跳转不会携带 Cookie、认证头或产生验证窗口入口', () async {
    final transport = MangaRemoteHttp(network: const OnlineNetworkPolicy(), client: MockClient((r) async {
      if (r.url.host == _host) return http.Response('', 302, headers: {'location': 'https://img.example.org/a'});
      for (final header in ['cookie', 'authorization', 'x-api-key']) {
        expect(r.headers.containsKey(header), isFalse);
      }
      return http.Response('', 403, headers: {'cf-mitigated': 'challenge'});
    }));
    addTearDown(transport.close);
    final error = await _failure(transport.page(_config, _config.origin, headers: {'Cookie': 'sample=value'}));
    expect(error.code, MangaErrorCode.challengeRequired);
    expect(error.challenge, isNull);
  });

  test('真实 QuickJS 的手动确认仅重跑相同图源和同一操作一次，不向脚本交付站内会话', () async {
    const script = '''
defineMangaSource({popular: input => input.interaction === 'confirm' ?
  {type:'Done', value: Object.keys(input).sort()} : {type:'NeedInteraction',handle:'confirm'}});
''';
    final package = MangaPluginPackage(
      manifest: MangaPluginManifest.decode({
        'id': 'example.challenge', 'name': '合成源', 'version': '1.0.0', 'apiVersion': 1, 'license': 'MIT',
        'pacing': {'requests': 10, 'windowMs': 10000},
        'network': [
          {'origin': 'https://$_host', 'pathPrefix': '/feed', 'methods': ['GET'], 'purpose': 'metadata'},
        ],
        'sources': [
          {'stableId': 'feed', 'name': '书库', 'language': 'zh', 'rating': 'teen', 'capabilities': ['popular']},
        ],
      }),
      script: script, license: 'MIT', sha256: 'example', bytes: utf8.encode(script),
    );
    final executor = MangaScriptExecutor(network: const OnlineNetworkPolicy());
    addTearDown(executor.close);
    Future<Object?> run([String query = 'a', MangaPurpose purpose = MangaPurpose.browse]) => executor.execute(
      mangaLocalRequest(purpose), package, package.manifest.sources.single, 'popular', {'query': query},
    );
    final challenge = (await _failure(run())).challenge!;
    expect(challenge.handle, 'confirm');
    expect(challenge.targetUrl.toString(), _url);
    await challenge.retry(() async {
      expect((await _failure(run('b'))).code, MangaErrorCode.challengeRequired);
      expect((await _failure(run('a', MangaPurpose.maintenance))).challenge, isNull);
      expect(await run(), ['interaction', 'preferences', 'query', 'source']);
      expect((await _failure(run())).code, MangaErrorCode.challengeRequired);
    });
    expect((await _failure(run())).code, MangaErrorCode.challengeRequired);
  });

  testWidgets('主动点击后直接打开隔离窗口，退出时归还隐私保护、保存会话并重跑一次', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final display = _Display();
    final bridge = DeviceMangaChallengeBridge(network: const OnlineNetworkPolicy());
    var opened = 0;
    var reads = 0;
    final workspace = _Workspace();
    final access = _access(workspace, bridge);
    messenger.setMockMethodCallHandler(_channel, (call) async {
      expect(display.events, [true]);
      opened++;
      return {
        'completed': true,
        'cookies': {_host: 'cf_clearance=widget_ok'},
        'userAgent': 'SuperXD-Widget/1.0',
      };
    });
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => mangaManualRead(context, access, display, () async {
        if (++reads == 1) throw MangaRemoteException('需要验证', code: MangaErrorCode.challengeRequired, challenge: request());
      }), child: const Text('加载'))))));
    await tester.tap(find.text('加载'));
    await tester.pumpAndSettle();
    expect(find.text('图源需要验证'), findsNothing);
    expect(opened, 1);
    expect(reads, 2);
    final saved = workspace.saved.single;
    expect(saved.cookieForHost(_host), 'cf_clearance=widget_ok');
    expect(saved.userAgent, 'SuperXD-Widget/1.0');
    expect(display.events, [true, false]);
    expect(display.owners, isEmpty);
  });

  testWidgets('验证等待 PIN 时替换服务，即使两个服务均已解锁也不能向任何工作区写会话', (tester) async {
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.resumed);
    final bridge = DeviceMangaChallengeBridge(network: const OnlineNetworkPolicy());
    final old = _Workspace();
    final next = _Workspace();
    final original = _access(old, bridge).service..mangaPinEnabled = true;
    var service = original;
    final access = MangaInteraction(() => service, 'feed');
    final pending = Completer<Object>();
    messenger.setMockMethodCallHandler(_channel, (_) => pending.future);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold(body: Text('前台'))));
    final context = tester.element(find.text('前台'));
    final result = confirmMangaInteraction(context, access, null, request());
    await tester.pump();
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.paused);
    original.reportAccess(old, unlocked: false);
    pending.complete({'completed': true, 'cookies': {_host: 'token=sample'}});
    await tester.pump();
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await tester.pump();
    service = _access(next, bridge).service;
    original.reportAccess(old, unlocked: true);
    await tester.pumpAndSettle();
    expect(await result, isFalse);
    expect(old.saved, isEmpty);
    expect(next.saved, isEmpty);
  });

  testWidgets('宿主不支持防截屏仍可验证，平台清理失败后能重开，取消不保存会话', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final display = _Display()..unsupported = true;
    final bridge = DeviceMangaChallengeBridge(network: const OnlineNetworkPolicy());
    var calls = 0;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (++calls == 1) throw PlatformException(code: 'cleanup', message: 'sensitive');
      return {'completed': false, 'cookies': {_host: 'sid=ignored'}};
    });
    final first = await _failure(bridge.open(request()));
    expect(first.code, MangaErrorCode.unsupported);
    expect(first.toString(), isNot(contains('sensitive')));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold(body: Text('前台'))));
    final context = tester.element(find.text('前台'));
    final workspace = _Workspace();
    expect(await confirmMangaInteraction(context, _access(workspace, bridge), display, request()), isFalse);
    expect(workspace.saved, isEmpty);
    expect(display.owners, isEmpty);
    expect(calls, 2);
  });

  testWidgets('平台清理超时后允许重开，旧会话迟到不能释放新窗口', (tester) async {
    final bridge = DeviceMangaChallengeBridge(network: const OnlineNetworkPolicy());
    final old = Completer<bool>();
    final latest = Completer<bool>();
    var calls = 0;
    messenger.setMockMethodCallHandler(_channel, (_) => ++calls == 1 ? old.future : latest.future);
    final expired = _failure(bridge.open(request()));
    await tester.pump(const Duration(seconds: 191));
    expect((await expired).code, MangaErrorCode.timeout);
    final current = bridge.open(request());
    old.complete(true);
    await tester.pump();
    expect((await _failure(bridge.open(request()))).code, MangaErrorCode.restricted);
    latest.complete(false);
    expect((await current).completed, isFalse);
    expect(calls, 2);
  });

  testWidgets('图源错误只补一次 HTTP 状态及标准原因，不回显原始异常或凭据', (tester) async {
    final logs = <String>[];
    final previous = campusLog;
    campusLog = logs.add;
    addTearDown(() => campusLog = previous);
    const error = MangaRemoteException('https://$_host/?token=sensitive', statusCode: 503);
    const expected = '目录读取失败（HTTP 503 Service Unavailable）';
    final message = mangaRemoteError(error, '目录读取失败');
    expect(message, expected);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold(body: Text('前台'))));
    showMangaError(tester.element(find.text('前台')), error, StackTrace.current, message: message);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text(expected), findsOneWidget);
    expect(logs.join(), isNot(contains('sensitive')));
    expect(find.textContaining('sensitive'), findsNothing);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}
