import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/device/manga_oauth_callback.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/legal_notice_memory.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_tracker_vault.dart';
import 'package:superxd/page/legal_page.dart';
import 'package:superxd/page/today_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _Gate implements FeatureGate {
  final updates = StreamController<void>.broadcast();
  bool enabled = false;
  @override
  bool isOn(FeatureFlag flag) => enabled && flag == mangaFlag;
  @override
  Stream<void> get changes => updates.stream;
}

class _Workspace extends Fake implements MangaWorkspacePort {
  int calls = 0;
  bool locked = false;
  @override
  Future<bool> hasMangaPin() async => locked;
  @override
  Future<MangaReaderPreferences> readerPreferences() async => const MangaReaderPreferences();
  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings();

  @override
  Future<MangaTrackerAccountSummary> completeTrackerOAuth(MangaTrackerProvider provider, Uri callbackUri, {bool fromDeepLink = false}) async {
    calls++;
    return MangaTrackerAccountSummary(provider: provider, accountId: '1', displayName: '样例',
      authMode: MangaTrackerAuthMode.oauth2, connectedAt: DateTime.utc(2026));
  }
}

class _Runtime extends ToolboxRuntime {
  _Runtime(this.manga, _Gate gate) : super(catalog: toolboxCatalog, features: gate, mangaOAuthCallback: _port);
  final MangaService manga;
  @override
  Future<void> initialize() async {}
  @override
  Future<T> service<T extends ToolboxService>(String id) async => manga as T;
}

const _port = DeviceMangaOAuthCallback();
const _channel = MethodChannel('superxd/manga_oauth');
const _provider = MangaTrackerProvider.mangaBaka;
const _sample = 'superxd-manga://oauth/mangabaka';
const _repo = 'superxd-manga://add-repo';
const _catalog = 'https://repo.example.com/catalog.json';
const _code = 'sample-code';
const _token = 'sample-token';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Future<void> send(Object? value, {String method = 'callback'}) async {
    await messenger.handlePlatformMessage(_channel.name, _channel.codec.encodeMethodCall(MethodCall(method, value)), null);
    await pumpEventQueue();
  }

  Object? cold;
  late List<String> logs;
  setUp(() {
    final original = campusLog;
    logs = [];
    campusLog = logs.add;
    cold = null;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      expect(call.method, 'takePending');
      final value = cold;
      cold = null;
      return value;
    });
    addTearDown(() {
      campusLog = original;
      messenger.setMockMethodCallHandler(_channel, null);
    });
  });

  test('冷启动只取一次，热启动仅接收白名单回调，取消订阅后停止投递', () async {
    final received = <Uri>[];
    final subscription = _port.callbacks.listen(received.add);
    cold = '$_sample?code=$_code&state=sample-state';
    expect((await _port.takePendingCallback())!.queryParameters['code'], _code);
    expect(await _port.takePendingCallback(), isNull);
    for (final bad in <Object>[
      17, 'https://oauth/mangabaka', 'superxd-manga://evil/mangabaka', 'superxd-manga://oauth.invalid/mangabaka',
      'superxd-manga://user@oauth/mangabaka', 'superxd-manga://oauth:81/mangabaka', 'superxd-manga://oauth/kitsu',
      'superxd-manga://oauth/../mangabaka', '$_sample/more', '$_sample\n', '$_sample?code=${'x' * 8192}',
    ]) {
      cold = bad;
      expect(await _port.takePendingCallback(), isNull);
      await send(bad);
    }
    await send(_sample, method: 'unknown');
    expect(received, isEmpty);
    await send('$_sample#state=sample-state&code=$_code');
    expect(received.single.fragment, 'state=sample-state&code=$_code');
    await subscription.cancel();
    await send('$_sample?state=sample-state&code=$_code');
    expect(received, hasLength(1));
    expect(logs, isEmpty);
  });

  test('冷启动批量交接逐条校验并去重，漫画和动漫授权、加仓都只交付一次', () async {
    final received = <Uri>[];
    final subscription = _port.callbacks.listen(received.add);
    addTearDown(subscription.cancel);
    const manga = '$_sample?code=$_code&state=sample-state';
    const anime = 'superxd-anime://oauth/bangumi?code=synthetic&state=nonce';
    final repo = 'superxd-plugins://add-repo?module=anime&url=${Uri.encodeQueryComponent(_catalog)}';
    cold = [manga, 17, '$anime&state=duplicate', repo, manga, anime, repo.replaceFirst('anime', 'manga')];
    expect(await _port.takePendingCallback(), isNull);
    expect(await _port.takePendingCallback(), isNull);
    await pumpEventQueue();
    expect(received.take(3), [Uri.parse(manga), Uri.parse(repo), Uri.parse(anime)]);
    expect(received, hasLength(4));
    expect(parseMangaAddRepoLink(received.last)?.url, Uri.parse(_catalog));
    expect(logs, isEmpty);
  });

  test('仓库冷、热启动只转交安全地址和有效指纹，重复或异常参数拒绝投递', () async {
    final received = <Uri>[];
    final subscription = _port.callbacks.listen(received.add);
    addTearDown(subscription.cancel);
    final url = Uri.encodeQueryComponent(_catalog);
    final fingerprint = 'aB' * 32;
    cold = '$_repo?url=$url&fingerprint=$fingerprint';
    final link = parseMangaAddRepoLink((await _port.takePendingCallback())!)!;
    expect(link.url, Uri.parse(_catalog));
    expect(link.fingerprint, fingerprint.toUpperCase());
    expect(await _port.takePendingCallback(), isNull);
    await send('$_repo?url=$url&fp=$fingerprint');
    expect(parseMangaAddRepoLink(received.single)?.fingerprint, link.fingerprint);
    await send('$_repo/?url=$url');
    expect(parseMangaAddRepoLink(received.last)?.url, link.url);
    expect(parseMangaAddRepoLink(received.last)?.fingerprint, isNull);
    for (final bad in [
      '$_repo?url=', '$_repo?fp=$fingerprint', '$_repo?url=$url#',
      '$_repo/path?url=$url', '$_repo/path/..?url=$url', '$_repo:90?url=$url',
      '$_repo?url=$url&url=$url', '$_repo?url=$url&auto=true',
      '$_repo?url=$url&fp=invalid', '$_repo?url=$url&fingerprint=$fingerprint&fp=$fingerprint',
      '$_repo?url=$url&fp=%0A$fingerprint', '$_repo?url=$url&fp=%FF', '$_repo?url=$url%00',
      '$_repo?url=$url&fp=${' ' * 128}$fingerprint', '$_repo?url=$url${'x' * 4096}',
      for (final address in [
        'http://repo.example.com/catalog.json', 'https://user@repo.example.com/catalog.json',
        for (final host in ['127.0.0.1', '192.168.0.1']) Uri.https(host, '/catalog.json').toString(),
        'https://repo.example.com/../catalog.json', '$_catalog?query=1', '$_catalog#fragment',
      ]) '$_repo?url=${Uri.encodeQueryComponent(address)}',
    ]) {
      cold = bad;
      expect(await _port.takePendingCallback(), isNull, reason: bad);
      await send(bad);
    }
    expect(received, hasLength(2));
    expect(logs, isEmpty);
  });

  testWidgets('打开工作区期间退后台保留仓库链接，等待解锁期间超时或退出则取消', (tester) async {
    final service = MangaService(workspace: _Workspace(), publisher: _Publisher());
    addTearDown(service.dispose);
    final ready = Completer<MangaService>();
    final received = <Uri>[];
    var allowed = true;
    final inbox = MangaOAuthInbox(
      canConsume: () => allowed,
      openService: () => ready.future,
      onAddRepo: (link) async => received.add(link.url),
      onResult: (_) => fail('仓库链接不能触发追踪提示'),
    );
    addTearDown(inbox.dispose);
    final link = '$_repo?url=${Uri.encodeQueryComponent(_catalog)}';
    cold = link;
    await inbox.listen(_port);
    allowed = false;
    ready.complete(service);
    await tester.pump();
    expect(received, isEmpty);
    allowed = true;
    inbox.resume();
    await tester.pump();
    expect(received, [Uri.parse(_catalog)]);

    Future<void> resend() async {
      await messenger.handlePlatformMessage(_channel.name, _channel.codec.encodeMethodCall(MethodCall('callback', link)), null);
      await tester.pump();
    }
    final owner = Object();
    service.reportAccess(owner, unlocked: false);
    await resend();
    await tester.pump(const Duration(minutes: 11));
    service.reportAccess(owner, unlocked: true);
    await tester.pump();
    expect(received, hasLength(1));
    service.reportAccess(owner, unlocked: false);
    await resend();
    service.reportAccess(owner, unlocked: null);
    await tester.pump();
    expect(received, hasLength(1));
    await resend();
    expect(received, hasLength(2));
  });

  test('桌面无原生桥以及通道异常都不外泄回调', () async {
    messenger.setMockMethodCallHandler(_channel, null);
    expect(await _port.takePendingCallback(), isNull);
    messenger.setMockMethodCallHandler(_channel, (_) async => throw PlatformException(code: _code, message: _token));
    expect(await _port.takePendingCallback(), isNull);
    expect(logs.join(), contains('PlatformException'));
    expect(logs.join(), isNot(contains(_code)));
    expect(logs.join(), isNot(contains(_token)));
  });

  testWidgets('应用外壳等协议与灰度放行才交回调，后台暂存、回到前台只提示并保持原页面', (tester) async {
    final gate = _Gate();
    final workspace = _Workspace();
    final service = MangaService(workspace: workspace, publisher: _Publisher());
    final fixtures = pageFixtures();
    final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true));
    await session.restore();
    final legal = LegalNoticeMemory.memory();
    cold = '$_sample?code=$_code&state=sample-state';
    await tester.pumpWidget(SuperXdApp(session: session, backgroundPhase: .18,
      services: AppServices(features: gate, legal: legal, toolbox: _Runtime(service, gate))));
    await tester.pumpAndSettle();
    expect(workspace.calls, 0);
    await legal.markAgreed(legalRevision);
    await tester.pumpAndSettle();
    expect(workspace.calls, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    gate.enabled = true;
    gate.updates.add(null);
    await tester.pump();
    expect(workspace.calls, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(workspace.calls, 1);
    expect(find.textContaining('MangaBaka 已连接'), findsOneWidget);
    expect(find.byType(TodayPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await gate.updates.close();
    session.dispose();
    legal.dispose();
    service.dispose();
  });

  testWidgets('动漫灰度关闭时，后到的动漫仓库链接不覆盖冷启动时的漫画授权', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final gate = _Gate()..enabled = true;
    final workspace = _Workspace();
    final service = MangaService(workspace: workspace, publisher: _Publisher());
    final fixtures = pageFixtures();
    final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true));
    await session.restore();
    final legal = LegalNoticeMemory.memory();
    await legal.markAgreed(legalRevision);
    cold = [
      '$_sample?code=$_code&state=sample-state',
      'superxd-plugins://add-repo?module=anime&url=${Uri.encodeQueryComponent(_catalog)}',
    ];
    await tester.pumpWidget(SuperXdApp(session: session, backgroundPhase: .18,
      services: AppServices(features: gate, legal: legal, toolbox: _Runtime(service, gate))));
    await tester.pumpAndSettle();
    expect(workspace.calls, 1);
    expect(find.textContaining('MangaBaka 已连接'), findsOneWidget);
    expect(find.text('添加签名仓库'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await gate.updates.close();
    session.dispose();
    legal.dispose();
    service.dispose();
  });

  testWidgets('应用外壳等待开屏、协议、灰度和前台放行，仓库深链先验证漫画密码', (tester) async {
    final gate = _Gate();
    final workspace = _Workspace()..locked = true;
    final service = MangaService(workspace: workspace, publisher: _Publisher());
    final fixtures = pageFixtures();
    final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true));
    await session.restore();
    final legal = LegalNoticeMemory.memory();
    final splash = ValueNotifier(false);
    cold = '$_repo?url=${Uri.encodeQueryComponent(_catalog)}';
    await tester.pumpWidget(SuperXdApp(session: session, backgroundPhase: .18, splashGone: splash,
      services: AppServices(features: gate, legal: legal, toolbox: _Runtime(service, gate))));
    await tester.pumpAndSettle();
    await legal.markAgreed(legalRevision);
    gate.enabled = true;
    gate.updates.add(null);
    await tester.pumpAndSettle();
    expect(find.text('漫画已锁定'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    splash.value = true;
    await tester.pump();
    expect(find.text('漫画已锁定'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('漫画已锁定'), findsOneWidget);
    expect(workspace.calls, 0);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(TodayPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await gate.updates.close();
    session.dispose();
    splash.dispose();
    legal.dispose();
    service.dispose();
  });

  group('授权回调', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    late Directory base;
    late MemoryMangaTrackerVault vault;
    late DateTime now;
    late List<http.Request> requests;
    late MangaWorkspacePort workspace;
    late List<String> notices;
    late MangaOAuthInbox inbox;
    late bool allowed;
    late MangaService service;
    late Map<String, String> values;
    Future<MangaWorkspacePort> open() => openMangaGatewayWorkspace(
      base,
      network: null,
      trackerVault: vault,
      vault: MemoryMangaRemoteVault(),
      now: () => now,
      launchExternal: (_) async => true,
      client: MockClient((request) async {
        requests.add(request);
        return switch (request.url.path) {
          '/auth/oauth2/token' => http.Response(jsonEncode({'access_token': _token}), 200),
          '/v1/my/profile' => http.Response(jsonEncode({'data': {'id': '1', 'username': 'sample'}}), 200),
          _ => http.Response('', 500),
        };
      }),
    );

    setUp(() async {
      now = DateTime.utc(2026, 12, 15);
      values = {};
      vault = MemoryMangaTrackerVault(values: values);
      base = await Directory.systemTemp.createTemp('manga-oauth-');
      requests = [];
      notices = [];
      allowed = true;
      workspace = await open();
      service = MangaService(workspace: workspace, publisher: _Publisher());
      inbox = MangaOAuthInbox(canConsume: () => allowed, openService: () async => service, onResult: notices.add);
      addTearDown(() async {
        inbox.dispose();
        await service.close();
        if (await base.exists()) await base.delete(recursive: true);
      });
    });

    Future<MangaTrackerOAuthChallenge> begin() => workspace.beginTrackerOAuth(_provider, clientId: 'sample-client');
    String callback(String state) => '$_sample?state=$state&code=$_code';

    test('冷启动恢复仅本机安全库待办，前台放行后才换票，热启动重放不重复提示', () async {
      final challenge = await begin();
      expect(values.values.single, isNot(contains(challenge.state)));
      await service.close();
      workspace = await open();
      service = MangaService(workspace: workspace, publisher: _Publisher());
      final events = <MangaOAuthEvent>[];
      final sub = service.oauthEvents.listen(events.add);
      addTearDown(sub.cancel);
      allowed = false;
      cold = callback(challenge.state);
      await inbox.listen(_port);
      expect(requests, isEmpty);
      allowed = true;
      final done = service.oauthEvents.firstWhere((event) => event.connected == true);
      inbox.resume();
      await done.timeout(const Duration(seconds: 5));
      await send(callback(challenge.state));
      expect(events.first.busy, isTrue);
      expect(events.where((e) => e.connected == true), hasLength(1));
      expect(notices, ['MangaBaka 已连接']);
      expect(requests.map((r) => r.url.path), ['/auth/oauth2/token', '/v1/my/profile']);
      expect(requests.first.bodyFields['code'], _code);
      expect(requests.last.headers['authorization'], 'Bearer $_token');
      expect(requests.last.headers['x-api-key'], isNull);
      expect(values.keys, ['tracker.11']);
      for (final secret in [challenge.state, _code, _token, requests.first.bodyFields['code_verifier']!]) {
        expect(logs.join(), isNot(contains(secret)));
      }
    });

    test('漫画设置密码时仍完成授权，应用其他页面不提示绑定状态', () async {
      await workspace.setMangaPin('6789');
      await inbox.listen(_port);
      final state = (await begin()).state;
      final done = service.oauthEvents.firstWhere((event) => event.connected == true);
      await send(callback(state));
      await done.timeout(const Duration(seconds: 5));
      await pumpEventQueue();
      expect(requests, hasLength(2));
      expect(notices, isEmpty);
      expect((await workspace.trackerAccounts()).single.provider, _provider);
    });

    test('热启动接受独立 fragment，消费后拒绝并发和手动重复提交', () async {
      await inbox.listen(_port);
      final state = (await begin()).state;
      final uri = '$_sample#code=$_code&state=$state';
      final done = service.oauthEvents.firstWhere((event) => event.connected == true);
      await Future.wait([send(uri), send(uri)]);
      await done.timeout(const Duration(seconds: 5));
      await expectLater(workspace.completeTrackerOAuth(_provider, Uri.parse(uri)), throwsA(isA<MangaRemoteException>()));
      expect(requests, hasLength(2));
      expect(notices, hasLength(1));
    });

    test('迟到的旧回调和伪造链接不能清掉当前服务新授权，前台消费保留队列顺序', () async {
      await inbox.listen(_port);
      final old = await begin();
      final current = await begin();
      await send(callback(old.state));
      await send(callback('forged'));
      await send('$_sample#state=${current.state}&state=second&code=$_code');
      expect(values.keys, ['oauth.11']);
      expect(requests, isEmpty);
      expect(notices, isEmpty);
      allowed = false;
      await send(callback(current.state));
      await send(callback(old.state));
      final done = service.oauthEvents.firstWhere((e) => e.connected == true);
      allowed = true;
      inbox.resume();
      await done.timeout(const Duration(seconds: 5));
      await pumpEventQueue();
      expect(values.keys, ['tracker.11']);
      expect(requests, hasLength(2));
      expect(notices, hasLength(1));
    });

    test('拒绝错误、参数混用、重复值、错签发者、过期和跨服务回调', () async {
      await inbox.listen(_port);
      for (final invalid in <String Function(String)>[
        (state) => '$_sample#error=access_denied&state=$state',
        (state) => '${callback(state)}#code=second',
        (state) => '$_sample#state=$state&code=$_code&code=second',
        (state) => '${callback(state)}&iss=https://mangabaka.dev/auth',
      ]) {
        final state = (await begin()).state;
        await send(invalid(state));
        await send(callback(state));
        expect(values, isEmpty);
      }
      final challenge = await begin();
      await send(callback(challenge.state).replaceFirst('mangabaka', 'bangumi'));
      expect(values.keys, ['oauth.11']);
      now = challenge.expiresAt;
      await send(callback(challenge.state));
      expect(values, isEmpty);
      expect(requests, isEmpty);
      expect(notices, hasLength(5));
      expect(logs.join(), isNot(contains(challenge.state)));
    });

    test('断开账号、工具清除和停止监听后均不能继续消费', () async {
      await inbox.listen(_port);
      final first = await begin();
      await workspace.disconnectTracker(_provider);
      await send(callback(first.state));
      expect(values, isEmpty);
      final second = await begin();
      inbox.dispose();
      await send(callback(second.state));
      expect(values, hasLength(1));
      await service.clearData();
      expect(values, isEmpty);
      expect(requests, isEmpty);
    });
  });
}
