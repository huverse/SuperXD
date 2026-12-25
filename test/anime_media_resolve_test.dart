import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/device/anime_media_resolver.dart';
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/gateway/anime/anime_media_resolve_guard.dart';

const _channel = MethodChannel('superxd/anime_resolve');
const _site = 'anime.example.org';
const _cdn = 'media.example.org';
const _page = 'https://$_site/episode?number=1';
const _hls = 'https://$_cdn/index.m3u8?part=1';
const _mp4 = 'https://$_cdn/video.mp4';
const _manifest = '#EXTM3U\n#EXTINF:8,\npart.ts\n#EXT-X-ENDLIST\n';

AnimeMediaResolveRequest _request({
  String? sessionId,
  String page = _page,
  Set<String> hosts = const {_site, _cdn},
  String? userAgent,
  String? referer,
  bool legacy = false,
  Duration? timeout,
}) => AnimeMediaResolveRequest(
  sessionId: sessionId,
  episodePageUrl: Uri.parse(page),
  allowedHosts: hosts,
  userAgent: userAgent,
  referer: referer == null ? null : Uri.parse(referer),
  useLegacyIframeParser: legacy,
  timeout: timeout ?? const Duration(seconds: 15),
);

Map<String, Object?> _candidate({
  String url = _hls,
  String method = 'GET',
  String format = 'hls',
  String source = 'fetch',
  String? body,
}) => {
  'url': url,
  'httpMethod': method,
  'format': format,
  'discoveredBy': source,
  'manifestBody': ?body,
};

Map<Object?, Object?> _arguments(MethodCall call) => call.arguments as Map<Object?, Object?>;
String _id(MethodCall call) => _arguments(call)['sessionId'] as String;

Map<String, Object?> _found(MethodCall call, [List<Object?>? candidates]) => {
  'sessionId': _id(call),
  'status': 'found',
  'candidates': candidates ?? [_candidate()],
};

List<AnimeMediaCandidate> _clean(List<Object?> raw, {bool allowHttpMedia = true, bool legacy = false}) =>
    sanitizeAnimeResolveCandidates(raw, request: _request(legacy: legacy), allowHttpMedia: allowHttpMedia);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late DeviceAnimeMediaResolver resolver;
  late bool allowed;

  void mock(Future<Object?> Function(MethodCall call) respond) {
    messenger.setMockMethodCallHandler(_channel, (call) {
      calls.add(call);
      return respond(call);
    });
  }

  setUp(() {
    debugCampusOsOverride = CampusOs.android;
    allowed = true;
    resolver = DeviceAnimeMediaResolver(canResolve: () => allowed);
    calls.clear();
    mock((call) async => call.method == 'resolve' ? _found(call) : null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    debugCampusOsOverride = null;
  });

  test('默认预算为 15 秒、旧版 iframe 观察关闭，每次请求可用自己的编号撤销', () {
    final request = AnimeMediaResolveRequest(episodePageUrl: Uri.parse(_page), allowedHosts: const {_site});
    expect(request.timeout, const Duration(seconds: 15));
    expect(request.useLegacyIframeParser, isFalse);
    expect(request.sessionId, isNotEmpty);
    expect(request.sessionId, isNot(_request().sessionId));
  });

  test('授权域名转小写并快照，后续修改入参不能放宽权限', () {
    final hosts = {_site.toUpperCase(), _cdn};
    final request = _request(hosts: hosts);
    hosts.add('other.example.org');
    expect(request.allowedHosts, {_site, _cdn});
    expect(() => request.allowedHosts.add('other.example.org'), throwsUnsupportedError);
    expect(_request(page: 'https://other.example.org/', hosts: request.allowedHosts).isValid, isFalse);
    expect(sanitizeAnimeResolveCandidates([
      _candidate(url: 'https://other.example.org/index.m3u8'), _candidate(),
    ], request: request), hasLength(2));
  });

  test('只支持三端原生宿主，桌面不尝试打开通道', () async {
    for (final os in [CampusOs.android, CampusOs.ios, CampusOs.ohos]) {
      debugCampusOsOverride = os;
      expect(resolver.isSupported, isTrue);
    }
    debugCampusOsOverride = CampusOs.other;
    expect(resolver.isSupported, isFalse);
    expect((await resolver.resolve(_request())).status, AnimeMediaResolveStatus.unsupported);
    expect(calls, isEmpty);
  });

  test('极快回执不丢失，通道仅接收宿主固定脚本和限定字段', () async {
    const referer = 'https://$_site/detail';
    const agent = 'SuperXD-Test/1.0';
    final request = _request(sessionId: 'episode-1', userAgent: agent, referer: referer, legacy: true);
    final outcome = await resolver.resolve(request);
    expect(calls.single.method, 'resolve');
    final arguments = _arguments(calls.single);
    expect(_id(calls.single), matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(arguments.keys, unorderedEquals([
      'sessionId', 'episodePageUrl', 'allowedHosts', 'userAgent', 'referer',
      'useLegacyIframeParser', 'timeoutMs', 'observerScript', 'allowHttpMedia',
    ]));
    expect(arguments['episodePageUrl'], _page);
    expect(arguments['allowedHosts'], unorderedEquals([_site, _cdn]));
    expect(arguments['userAgent'], agent);
    expect(arguments['referer'], referer);
    expect(arguments['useLegacyIframeParser'], isTrue);
    expect(arguments['timeoutMs'], inInclusiveRange(1, 15000));
    expect(arguments['observerScript'], animeMediaObserverScript);
    expect(outcome.status, AnimeMediaResolveStatus.found);
    expect(outcome.elapsedMs, greaterThanOrEqualTo(0));
    final candidate = outcome.candidates.single;
    expect(candidate.url, Uri.parse(_hls));
    expect(candidate.httpMethod, 'GET');
    expect(candidate.format, AnimeMediaFormat.hls);
    expect(candidate.discoveredBy, 'fetch');
  });

  test('策略禁止 WebView 时入口不发给原生', () async {
    allowed = false;
    expect((await resolver.resolve(_request())).status, AnimeMediaResolveStatus.blocked);
    expect(calls, isEmpty);
  });

  test('拒绝无效取消编号与超出原生定时器范围的预算', () async {
    for (final request in [
      _request(sessionId: ''), _request(sessionId: 'a\nb'),
      _request(timeout: Duration.zero), _request(timeout: const Duration(milliseconds: 60001)),
    ]) {
      expect((await resolver.resolve(request)).status, AnimeMediaResolveStatus.blocked);
    }
    expect(calls, isEmpty);
  });

  test('入口必须为精确授权的公网网页且不含凭据', () async {
    for (final page in [
      'http://$_site:0/', 'https://$_site:65536/', 'https://user@$_site/',
      'https://child.$_site/', 'https://$_site.evil.example.org/', 'https://other.example.org/',
      'file:///tmp/test', 'javascript:void(0)', 'blob:https://$_site/id', '/episode',
    ]) {
      expect((await resolver.resolve(_request(page: page))).status, AnimeMediaResolveStatus.blocked, reason: page);
    }
    expect(calls, isEmpty);
  });

  test('白名单即使显式声明也不能放行本机、私网、单段地址及混淆 IP', () async {
    for (final host in [
      'localhost', 'intranet', 'router.local', 'page.internal', 'x.localhost',
      '127.0.0.1', '127.1', '0177.0.0.1', '0x7f.0.0.1', '2130706433',
      '192.168.1.1', '172.16.1.1', '10.0.0.1', '169.254.169.254', '[::1]', '[::ffff:127.0.0.1]',
    ]) {
      final page = Uri.parse('https://$host/');
      final request = _request(page: page.toString(), hosts: {page.host});
      expect((await resolver.resolve(request)).status, AnimeMediaResolveStatus.blocked, reason: host);
      expect(sanitizeAnimeResolveCandidates([_candidate(url: 'https://$host/a.m3u8')], request: request), isEmpty);
    }
    expect(calls, isEmpty);
  });

  test('白名单为空、超额、含通配符或不安全附加域名时整次拒绝', () async {
    for (final hosts in [
      <String>{}, {_site, '*.example.org'}, {_site, '127.0.0.1'}, {_site, 'a..example.org'},
      {_site, for (var i = 0; i < 16; i++) 'cdn$i.example.org'},
    ]) {
      expect((await resolver.resolve(_request(hosts: hosts))).status, AnimeMediaResolveStatus.blocked);
    }
    expect(calls, isEmpty);
  });

  test('User-Agent 拦截换行、控制字符和超长值', () async {
    for (final agent in ['Test\r\nX-Test: value', 'bad\u0000agent', 'a' * 513]) {
      expect((await resolver.resolve(_request(userAgent: agent))).status, AnimeMediaResolveStatus.blocked);
    }
    expect(calls, isEmpty);
  });

  test('Referer 允许跨域公网网页，拒绝本机和非网页协议', () async {
    for (final referer in ['file:///tmp/test', 'https://127.0.0.1/']) {
      expect((await resolver.resolve(_request(referer: referer))).status, AnimeMediaResolveStatus.blocked);
    }
    expect(calls, isEmpty);
    expect((await resolver.resolve(_request(referer: 'http://other.example.org:8080/'))).status, AnimeMediaResolveStatus.found);
  });

  test('来源页片段不进入 WebView 请求头和播放器候选', () async {
    final outcome = await resolver.resolve(_request(referer: '$_page#private'));
    expect(_arguments(calls.single)['referer'], _page);
    expect(outcome.candidates.single.referer, Uri.parse(_page));
  });

  test('媒体和网页请求仅在同源时保留来源查询串，跨域、协议或端口均去掉签名和片段', () async {
    final request = _request(referer: '$_page#hidden');
    final candidates = sanitizeAnimeResolveCandidates([
      _candidate(url: 'https://$_site/a.m3u8'),
      _candidate(url: 'https://$_site:8443/a.m3u8'),
      _candidate(url: 'http://$_site/a.m3u8'),
      _candidate(),
    ], request: request);
    expect(candidates.map((media) => media.headers['referer']), [
      _page,
      ...List.filled(3, 'https://$_site/episode'),
    ]);
    await resolver.resolve(_request(referer: 'https://$_cdn/watch?sig=sample#private'));
    expect(_arguments(calls.single)['referer'], 'https://$_cdn/watch');
  });

  test('在途撤回授权后不交付候选', () async {
    mock((call) async {
      allowed = false;
      return _found(call);
    });
    final outcome = await resolver.resolve(_request());
    expect(outcome.status, AnimeMediaResolveStatus.blocked);
    expect(outcome.candidates, isEmpty);
  });

  test('缺失插件降级为 unsupported', () async {
    messenger.setMockMethodCallHandler(_channel, null);
    final outcome = await resolver.resolve(_request());
    expect(outcome.status, AnimeMediaResolveStatus.unsupported);
    expect(outcome.candidates, isEmpty);
  });

  test('原生异常中包含链接与凭据时诊断只保留宿主定义的安全码', () async {
    mock((call) async => throw PlatformException(code: 'error:$_page', message: 'Cookie: sample'));
    final outcome = await resolver.resolve(_request());
    expect(outcome.status, AnimeMediaResolveStatus.error);
    expect(outcome.diagnosticCode, isNot(contains(_site)));
    expect(outcome.diagnosticCode, isNot(contains('sample')));
    expect(outcome.candidates, isEmpty);
  });

  test('非 found 回执丢弃夹带的候选和任意诊断内容', () async {
    for (final status in AnimeMediaResolveStatus.values.where((value) => value != AnimeMediaResolveStatus.found)) {
      mock((call) async => {..._found(call), 'status': status.name, 'diagnosticCode': _page});
      final outcome = await resolver.resolve(_request());
      expect(outcome.status, status);
      expect(outcome.candidates, isEmpty);
      expect(outcome.diagnosticCode, isNot(contains(_site)));
    }
  });

  test('原生自报 found 仍须复核所有候选', () async {
    mock((call) async => _found(call, [_candidate(url: 'https://127.0.0.1/live.m3u8'), _candidate()]));
    expect((await resolver.resolve(_request())).candidates.single.url, Uri.parse(_hls));
    mock((call) async => _found(call, [_candidate(url: 'blob:https://$_site/id')]));
    final outcome = await resolver.resolve(_request());
    expect(outcome.status, AnimeMediaResolveStatus.blocked);
    expect(outcome.candidates, isEmpty);
  });

  test('默认允许 HTTP 与非默认端口，显式关闭后入口和候选都受限', () async {
    const url = 'http://$_cdn:8080/clip.mp4';
    mock((call) async => _found(call, [_candidate(url: url, format: 'mp4')]));
    final media = (await resolver.resolve(_request(page: 'http://$_site:8080/', referer: _page))).candidates.single;
    expect(media.url, Uri.parse(url));
    expect(media.referer, Uri.parse(_page));
    expect(_arguments(calls.last)['allowHttpMedia'], isTrue);
    final controlled = DeviceAnimeMediaResolver(canResolve: () => allowed, allowHttpMedia: false);
    expect((await controlled.resolve(_request(page: 'https://$_site:8443/'))).status, AnimeMediaResolveStatus.blocked);
    expect(_arguments(calls.last)['allowHttpMedia'], isFalse);
    expect((await controlled.resolve(_request(page: 'http://$_site/'))).status, AnimeMediaResolveStatus.blocked);
  });

  test('交互验证带原始查询，不注入观察脚本，关闭后仅交付 Cookie 和 User-Agent', () async {
    final AnimeMediaResolvePort guard = AnimeMediaResolveGuard(resolver, canResolve: () => allowed);
    mock((call) async => {
      'sessionId': _id(call), 'status': 'found', 'cookie': 'session=sample', 'userAgent': 'Test/1',
    });
    expect(await guard.verifySource(Uri.parse('https://127.0.0.1/')), isNull);
    expect(calls, isEmpty);
    final result = await guard.verifySource(Uri.parse(_page));
    expect(calls.single.method, 'verifySource');
    expect(_arguments(calls.single).keys, unorderedEquals(['url', 'sessionId', 'timeoutMs']));
    expect(_arguments(calls.single)['url'], _page);
    expect(_arguments(calls.single)['timeoutMs'], inInclusiveRange(60001, 300000));
    expect(result?.cookie, 'session=sample');
    expect(result?.userAgent, 'Test/1');
  });

  test('验证结果拒绝污染头、空回执、撤权及取消', () async {
    mock((call) async => {'sessionId': _id(call), 'status': 'found', 'cookie': '', 'userAgent': 'Test'});
    expect((await resolver.verifySource(Uri.parse(_page)))?.userAgent, 'Test');
    for (final cookie in [null, 'session=sample\r\nX-Test: bad', 'a' * 8193]) {
      mock((call) async => {'sessionId': _id(call), 'status': 'found', 'cookie': cookie, 'userAgent': 'Test'});
      expect(await resolver.verifySource(Uri.parse(_page)), isNull);
    }
    mock((call) async {
      allowed = false;
      return {'sessionId': _id(call), 'status': 'found', 'cookie': 'session=sample', 'userAgent': 'Test'};
    });
    expect(await resolver.verifySource(Uri.parse(_page)), isNull);
    allowed = true;
    mock((call) async => {'sessionId': _id(call), 'status': 'cancelled', 'cookie': 'session=sample', 'userAgent': 'Test'});
    expect(await resolver.verifySource(Uri.parse(_page)), isNull);
  });

  testWidgets('验证窗口关闭时暂时失焦，等到 resumed 再交付，不重放验证', (tester) async {
    final binding = tester.binding;
    final device = DeviceAnimeMediaResolver(canResolve: () => binding.lifecycleState == AppLifecycleState.resumed);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    mock((call) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      return {'sessionId': _id(call), 'status': 'found', 'cookie': 'session=sample', 'userAgent': 'Test'};
    });
    var done = false;
    final result = device.verifySource(Uri.parse(_page)).whenComplete(() => done = true);
    await tester.pump(const Duration(milliseconds: 100));
    expect(done, isFalse);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect((await result)?.cookie, 'session=sample');
    expect(calls.single.method, 'verifySource');
  });

  testWidgets('独立验证页回传时 Android 宿主单调恢复可交付，回程退后台、超时及非 Android 退后台均拦截', (tester) async {
    final binding = tester.binding;
    final device = DeviceAnimeMediaResolver(canResolve: () => binding.lifecycleState == AppLifecycleState.resumed);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    mock((call) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      return {'sessionId': _id(call), 'status': 'found', 'cookie': 'session=activity', 'userAgent': 'Test/2'};
    });
    var done = false;
    final first = device.verifySource(Uri.parse(_page)).whenComplete(() => done = true);
    await tester.pump(const Duration(milliseconds: 100));
    expect(done, isFalse);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(milliseconds: 50));
    expect(done, isFalse);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect((await first)?.cookie, 'session=activity');

    // Android 回程从 inactive 再次退回 hidden/paused（真实退后台）后再回来：立即拦截，绝不交付凭据。
    mock((call) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      return {'sessionId': _id(call), 'status': 'found', 'cookie': 'session=leaked', 'userAgent': 'Test/2'};
    });
    final regressed = device.verifySource(Uri.parse(_page));
    await tester.pump(const Duration(milliseconds: 50));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(await regressed, isNull);

    // Android 实际退后台未回到 resumed：3 秒交接限时后按 blocked 拦截，不悬挂也不交付凭据。
    mock((call) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      return {'sessionId': _id(call), 'status': 'found', 'cookie': 'session=stale', 'userAgent': 'Test/2'};
    });
    final timedOut = device.verifySource(Uri.parse(_page));
    await tester.pump(const Duration(seconds: 3));
    expect(await timedOut, isNull);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    // iOS / 鸿蒙保持原有语义：进入 hidden/paused 立即拒绝，即使 3 秒内恢复前台也不交付。
    for (final os in const [CampusOs.ios, CampusOs.ohos]) {
      debugCampusOsOverride = os;
      mock((call) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        return {'sessionId': _id(call), 'status': 'found', 'cookie': 'session=other', 'userAgent': 'Test/2'};
      });
      final other = device.verifySource(Uri.parse(_page));
      await tester.pump(const Duration(milliseconds: 50));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(await other, isNull, reason: os.name);
    }
    debugCampusOsOverride = CampusOs.android;
  });

  testWidgets('原生验证页退入后台信号仅通知匹配的交互验证会话', (tester) async {
    final reply = Completer<Object?>();
    String? nativeId;
    mock((call) async {
      if (call.method == 'verifySource') {
        nativeId = _id(call);
        return reply.future;
      }
      return null;
    });
    var backgroundCalls = 0;
    final pending = resolver.verifySource(Uri.parse(_page), onBackground: () => backgroundCalls++);
    await tester.pump();
    expect(nativeId, isNotNull);

    Future<void> emitBackground(String id) async {
      final bytes = const StandardMethodCodec().encodeMethodCall(
        MethodCall('verifyBackgrounded', {'sessionId': id}),
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage('superxd/anime_resolve', bytes, (_) {});
    }

    await emitBackground('00000000000000000000000000000000');
    expect(backgroundCalls, 0);
    await emitBackground(nativeId!);
    expect(backgroundCalls, 1);

    reply.complete({'sessionId': nativeId, 'status': 'cancelled'});
    expect(await pending, isNull);
    await emitBackground(nativeId!);
    expect(backgroundCalls, 1);
  });

  test('复用键只在相同工作区、番源和验证会话内稳定，不泄露来源和凭据', () async {
    AnimeMediaResolveGuard createGuard() => AnimeMediaResolveGuard(resolver, canResolve: () => true);
    var guard = createGuard();
    Future<String> scope(String sourceId, String cookie) async {
      final request = AnimeMediaResolveRequest(
        episodePageUrl: Uri.parse(_page), allowedHosts: {_site}, sourceId: sourceId, cookie: cookie,
      );
      expect((await guard.resolve(request)).status, AnimeMediaResolveStatus.found);
      return _arguments(calls.last)['sourceId'] as String;
    }
    final first = await scope('source', 'session=sample');
    expect(first, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(await scope('source', 'session=sample'), first);
    expect(await scope('another', 'session=sample'), isNot(first));
    expect(await scope('source', 'session=changed'), isNot(first));
    await guard.close();
    guard = createGuard();
    expect(await scope('source', 'session=sample'), isNot(first));
    await guard.close();
  });

  testWidgets('清除工作区取消交互验证，晚到的验证不会恢复 Cookie', (tester) async {
    final guard = AnimeMediaResolveGuard(resolver, canResolve: () => allowed);
    final reply = Completer<Object?>();
    mock((call) async => call.method == 'verifySource' ? reply.future : null);
    final result = guard.verifySource(Uri.parse(_page), sessionId: 'verify');
    await tester.pump();
    await guard.close();
    expect(await result, isNull);
    expect(calls.map((call) => call.method), ['verifySource', 'cancel']);
    expect(_id(calls.first), _id(calls.last));
    reply.complete({'sessionId': _id(calls.first), 'status': 'found', 'cookie': 'session=sample', 'userAgent': 'Test'});
    await tester.pump();
    expect(await guard.verifySource(Uri.parse(_page)), isNull);
  });

  test('同番源回填验证后的站点 Cookie，拒绝污染的请求头', () async {
    AnimeMediaResolveRequest withCookie(String cookie) => AnimeMediaResolveRequest(
      episodePageUrl: Uri.parse(_page), allowedHosts: {_site}, sourceId: 'source', cookie: cookie,
    );
    expect((await resolver.resolve(withCookie('a=b\n'))).status, AnimeMediaResolveStatus.blocked);
    expect((await resolver.resolve(withCookie('session=sample'))).status, AnimeMediaResolveStatus.found);
    expect(_arguments(calls.single)['sourceId'], 'source');
    expect(_arguments(calls.single)['cookie'], 'session=sample');
  });

  testWidgets('显式取消先完成 Dart 会话，重复取消和迟到回执不产生第二次取消', (tester) async {
    final native = Completer<Object?>();
    final cancel = Completer<Object?>();
    mock((call) => call.method == 'resolve' ? native.future : cancel.future);
    final request = _request();
    AnimeMediaResolveOutcome? outcome;
    final result = resolver.resolve(request).then((value) => outcome = value);
    await tester.pump();
    await resolver.cancel('other');
    expect(calls.single.method, 'resolve');
    final stopping = resolver.cancel(request.sessionId);
    await tester.pump();
    expect(outcome?.status, AnimeMediaResolveStatus.cancelled);
    expect(outcome?.candidates, isEmpty);
    expect(calls.last.method, 'cancel');
    expect(_arguments(calls.last), {'sessionId': _id(calls.first)});
    cancel.complete(null);
    native.complete(_found(calls.first));
    await tester.pump();
    await stopping;
    await result;
    await resolver.cancel(request.sessionId);
    expect(calls, hasLength(2));
  });

  testWidgets('连续换集先取消旧会话再开新会话，旧结果不能覆盖新集', (tester) async {
    final previous = Completer<Object?>();
    final current = Completer<Object?>();
    mock((call) async {
      if (call.method == 'cancel') return null;
      return calls.length == 1 ? previous.future : current.future;
    });
    final first = resolver.resolve(_request(sessionId: 'a'));
    await tester.pump();
    final second = resolver.resolve(_request(sessionId: 'b', page: 'https://$_site/episode?number=2'));
    await tester.pump();
    expect(calls.map((call) => call.method), ['resolve', 'cancel', 'resolve']);
    expect(_id(calls[1]), _id(calls.first));
    expect(_id(calls.last), isNot(_id(calls.first)));
    expect((await first).status, AnimeMediaResolveStatus.cancelled);
    previous.complete(_found(calls.first));
    await tester.pump();
    await resolver.cancel('a');
    current.complete(_found(calls.last, [_candidate(url: _mp4, format: 'mp4', source: 'dom')]));
    await tester.pump();
    expect((await second).candidates.single.url, Uri.parse(_mp4));
    expect(calls, hasLength(3));
  });

  test('同一调用方编号重用时原生会话号仍然一次一换', () async {
    final request = _request(sessionId: 'same');
    await resolver.resolve(request);
    await resolver.resolve(request);
    expect(calls, hasLength(2));
    expect(_id(calls.first), isNot(_id(calls.last)));
  });

  testWidgets('跨适配器连续三次换集，旧窗口清理后只打开最后一集', (tester) async {
    final firstNative = Completer<Object?>();
    final closing = Completer<Object?>();
    mock((call) async {
      if (call.method == 'cancel') return closing.future;
      return calls.length == 1 ? firstNative.future : _found(call);
    });
    final first = resolver.resolve(_request());
    await tester.pump();
    final second = resolver.resolve(_request());
    final next = DeviceAnimeMediaResolver(canResolve: () => true);
    final third = next.resolve(_request(page: 'https://$_site/third'));
    await tester.pump();
    expect((await first).status, AnimeMediaResolveStatus.cancelled);
    expect((await second).status, AnimeMediaResolveStatus.cancelled);
    expect(calls.map((call) => call.method), ['resolve', 'cancel']);
    firstNative.complete(_found(calls.first));
    closing.complete(null);
    await tester.pump();
    expect((await third).status, AnimeMediaResolveStatus.found);
    expect(calls, hasLength(3));
    expect(_arguments(calls.last)['episodePageUrl'], 'https://$_site/third');
  });

  testWidgets('等待上集交接时可超时，交接完成也不能补开过期页面', (tester) async {
    final firstNative = Completer<Object?>();
    final closing = Completer<Object?>();
    mock((call) => call.method == 'resolve' ? firstNative.future : closing.future);
    final first = resolver.resolve(_request());
    await tester.pump();
    final second = resolver.resolve(_request(timeout: const Duration(milliseconds: 80)));
    await tester.pump(const Duration(milliseconds: 80));
    expect((await first).status, AnimeMediaResolveStatus.cancelled);
    expect((await second).status, AnimeMediaResolveStatus.timedOut);
    firstNative.complete(_found(calls.first));
    closing.complete(null);
    await tester.pump();
    expect(calls.map((call) => call.method), ['resolve', 'cancel']);
  });

  testWidgets('创建期就开始计时，原生卡住时按总预算取消并丢弃迟到结果', (tester) async {
    final native = Completer<Object?>();
    mock((call) async => call.method == 'resolve' ? native.future : null);
    const timeout = Duration(milliseconds: 500);
    final result = resolver.resolve(_request(timeout: timeout));
    await tester.pump();
    expect(_arguments(calls.single)['timeoutMs'], inInclusiveRange(1, timeout.inMilliseconds));
    await tester.pump(const Duration(milliseconds: 250));
    expect(calls, hasLength(1));
    await tester.pump(const Duration(milliseconds: 250));
    expect(calls.map((call) => call.method), ['resolve', 'cancel']);
    expect(_id(calls.first), _id(calls.last));
    final outcome = await result;
    expect(outcome.status, AnimeMediaResolveStatus.timedOut);
    expect(outcome.candidates, isEmpty);
    native.complete(_found(calls.first));
    await tester.pump();
    expect(calls, hasLength(2));
  });

  testWidgets('回执上的 sessionId 不匹配时忽略，不提前结束当前会话', (tester) async {
    mock((call) async => call.method == 'resolve' ? {..._found(call), 'sessionId': '0' * 32} : null);
    AnimeMediaResolveOutcome? outcome;
    final result = resolver.resolve(_request()).then((value) => outcome = value);
    await tester.pump();
    expect(outcome, isNull);
    await tester.pump(const Duration(seconds: 15));
    expect(outcome?.status, AnimeMediaResolveStatus.timedOut);
    expect(calls.last.method, 'cancel');
    expect(_id(calls.last), _id(calls.first));
    await result;
  });

  group('候选二次过滤', () {
    test('沿用原生捕获的媒体请求头，丢弃控制字符、非法来源和任意头', () {
      const referer = 'https://player.example:8443/detail';
      final request = _request(userAgent: 'Test/1', referer: _page);
      final result = sanitizeAnimeResolveCandidates([
        {..._candidate(), 'referer': '$referer#hidden', 'origin': referer, 'userAgent': 'Test/2',
          'cookie': 'session=sample', 'Authorization': 'secret'},
        {..._candidate(url: _mp4), 'referer': 'file:///tmp/test', 'origin': 'http://127.1/',
          'userAgent': 'bad\r\nheader', 'cookie': 'cookie\n'},
      ], request: request);
      expect(result.first.headers, {
        'user-agent': 'Test/2', 'referer': referer, 'origin': 'https://player.example:8443', 'cookie': 'session=sample',
      });
      expect(result.last.headers, {'user-agent': 'Test/1', 'referer': 'https://$_site/episode'});
    });

    test('拒绝非网页协议、用户信息、私网主机、无效端口与混淆地址', () {
      for (final url in [
        'blob:https://$_site/id', 'file:///tmp/a.mp4', 'javascript:void(0)', 'data:video/mp4,abc',
        '//$_cdn/index.m3u8', 'https://$_site@$_cdn/a.m3u8', 'https://@$_cdn/a.m3u8',
        'https://$_cdn:65536/a.m3u8', 'https://127.0.0.1/a.m3u8', 'https://10.20.30.40/a.m3u8',
        'https://[::ffff:127.0.0.1]/', 'https://[::1]/', 'https://[fd00::1]/', 'https://[64:ff9b::a00:1]/',
        'https://0x7f.0.0.1/', 'https://0177.0.0.1/', 'https://127.1/', 'https://2130706433/',
        'https://$_cdn./a.m3u8', 'https://$_cdn\\@other.example.org/a.m3u8', '$_hls\r\nX-Test: value',
        'https://%6dedia.example.org/a.m3u8', 'https://$_cdn/%0d%0aX-Test:a', '$_hls${'x' * 8192}',
      ]) {
        expect(_clean([_candidate(url: url)]), isEmpty, reason: url);
      }
    });

    test('动态公网 CDN 接受 HTTP、自定端口、无后缀接口和公网 IP', () {
      for (final url in ['http://video.example/api', 'http://$_cdn:8080/a.mp4', 'https://$_cdn:8443/a.m3u8',
        'http://93.184.216.34/v', 'https://[2606:4700:4700::1111]/v']) {
        expect(_clean([_candidate(url: url)]).single.url, Uri.parse(url));
      }
      expect(_clean([_candidate(url: 'http://video.example/api')], allowHttpMedia: false), isEmpty);
    });

    test('非 GET 的 HLS 保留原始清单，支持无后缀接口', () {
      for (final source in ['xhr', 'fetch']) {
        final candidate = _candidate(url: 'https://$_cdn/api', method: 'POST', body: _manifest, source: source);
        final result = _clean([candidate]).single;
        expect(result.format, AnimeMediaFormat.hls);
        expect(result.httpMethod, 'POST');
        expect(result.manifestBody, _manifest);
        expect(result.discoveredBy, source);
      }
    });

    test('GET 候选不携带正文', () {
      expect(_clean([_candidate(body: _manifest)]).single.manifestBody, isNull);
    });

    test('清单大小按 UTF-8 字节统计，正好 2 MiB 可用，再多一个字节拒绝', () {
      const limit = 2 * 1024 * 1024;
      final body = '#EXTM3U\n#片${'a' * (limit - 13)}\n';
      expect(_clean([_candidate(method: 'POST', body: body)]), hasLength(1));
      expect(_clean([_candidate(method: 'POST', body: '${body}b')]), isEmpty);
      expect(_clean([_candidate(method: 'POST', body: '#EXTM3U\n${'a' * limit}')]), isEmpty);
    });

    test('非 GET 缺失清单、伪造标记、非 HLS 和不允许的方法都拒绝', () {
      expect(_clean([
        _candidate(method: 'POST'),
        _candidate(method: 'POST', body: '<html>#EXTM3U</html>'),
        _candidate(method: 'POST', body: '#EXTM3Uextra\n'),
        _candidate(method: 'POST', url: _mp4, format: 'mp4'),
        _candidate(method: 'DELETE', body: _manifest),
      ]), isEmpty);
    });

    test('只接受契约中的来源，所有 iframe 默认参与发现', () {
      expect(_clean([_candidate(source: 'unexpected')]), isEmpty);
      expect(_clean([_candidate(source: 'iframe')]).single.discoveredBy, 'iframe');
      expect(_clean([_candidate(source: 'iframe')], legacy: true).single.discoveredBy, 'iframe');
    });

    test('畸形回执字段逐项丢弃，保留有效候选', () {
      final result = _clean([
        null, true, 1, 'url', <String, Object?>{}, {..._candidate(), 'url': 42},
        {..._candidate(), 'httpMethod': false}, {..._candidate(), 'discoveredBy': 0},
        {..._candidate(), 'format': 1}, _candidate(format: 'unexpected'),
        _candidate(format: 'mp4', method: 'POST', body: _manifest),
        _candidate(url: _mp4, format: 'mp4', source: 'intercept'),
      ]);
      expect(result.single.url, Uri.parse(_mp4));
    });

    test('同一地址多个来源只保留一次，不合并不同查询参数', () {
      final result = _clean([
        _candidate(), _candidate(source: 'intercept'), _candidate(url: 'https://$_cdn/index.m3u8?part=2'),
      ]);
      expect(result.map((candidate) => candidate.url.query), ['part=1', 'part=2']);
    });

    test('最多八条，优先保留后发现的 HLS 与 MP4', () {
      final result = _clean([
        for (var i = 0; i < 10; i++)
          _candidate(url: 'https://$_cdn/clip$i.webm', format: 'other', source: 'dom'),
        _candidate(url: _mp4, format: 'mp4', source: 'dom'),
        _candidate(),
      ]);
      expect(result, hasLength(8));
      expect(result.take(2).map((candidate) => candidate.format), [AnimeMediaFormat.hls, AnimeMediaFormat.mp4]);
    });

    test('畸形候选列表的遍历量有上限', () {
      Iterable<Object?> oversized() sync* {
        for (var i = 0; i < 64; i++) {
          yield null;
        }
        fail('超出本次校验预算');
      }

      expect(sanitizeAnimeResolveCandidates(oversized(), request: _request()), isEmpty);
    });
  });
}
