import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_source_vault.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_server_editor.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

const _address = 'https://books.example.org';
const _secret = 'synthetic-secret';

MangaRemoteServerConfig _config(String secret) => MangaRemoteServerConfig(
  instanceId: 'sample', displayName: '合成书库', origin: Uri.parse(_address),
  kind: MangaRemoteKind.komga, authKind: MangaRemoteAuthKind.basic, username: 'reader', secret: secret,
);

class _Editor extends Fake implements MangaWorkspacePort, MangaServerEditorPort, MangaChallengeBridgePort {
  final probes = <MangaRemoteServerConfig>[];
  int stops = 0, saves = 0, checks = 0, opens = 0;
  bool challenge = false, privatePeer = false, unknown = false;
  Completer<void>? probe;
  Completer<void>? saving;

  @override
  Future<void> testRemoteServer(
    MangaRemoteServerConfig config, {Future<void>? cancel, MangaChallengeSession? session}
  ) async {
    probes.add(config);
    if (probe != null) {
      unawaited(cancel!.then((_) => stops++));
      await probe!.future;
    }
    if (challenge) {
      throw MangaRemoteException('需验证', code: MangaErrorCode.challengeRequired, challenge: MangaChallengeRequest(
        sourceId: config.instanceId, sourceName: config.displayName, targetUrl: config.origin,
        reason: MangaChallengeReason.protectedPage,
      ));
    }
    if (privatePeer && !config.allowPrivateNetwork) throw const MangaServerPrivateAddress();
  }

  @override
  Future<void> saveRemoteServer(MangaRemoteServerConfig config) async {
    saves++;
    await saving?.future;
    if (unknown) throw const MangaRemoteException('待核对', code: MangaErrorCode.writeUnknown);
  }

  @override
  Future<bool> checkRemoteServer(MangaRemoteServerConfig config) async {
    checks++;
    return true;
  }

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => const [];

  @override
  Future<MangaChallengeOutcome> open(MangaChallengeRequest request) async {
    opens++;
    challenge = false;
    return const MangaChallengeOutcome(completed: true);
  }
}

class _Vault extends Fake implements MangaRemoteVaultPort {
  final memory = MemoryMangaRemoteVault();
  bool reject = false, uncertain = false, unavailable = false, failFinish = false;
  int saves = 0;

  @override
  Future<MangaServerWrite?> pendingWrite() => memory.pendingWrite();
  @override
  Future<void> prepareWrite(MangaServerWrite write) => memory.prepareWrite(write);
  @override
  Future<void> finishWrite() async {
    if (failFinish) throw TimeoutException('未收到写入完成回执');
    await memory.finishWrite();
  }
  @override
  Future<void> removeUnpublished(String instanceId) => memory.removeUnpublished(instanceId);

  @override
  Future<MangaRemoteServerConfig?> read(String instanceId) async {
    if (unavailable) throw StateError('安全存储暂不可读');
    return memory.read(instanceId);
  }

  @override
  Future<void> save(MangaRemoteServerConfig config) async {
    saves++;
    if (reject) throw StateError('安全存储拒绝写入');
    await memory.save(config);
    if (uncertain) {
      unavailable = true;
      throw TimeoutException('安全存储响应超时');
    }
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  Finder input(String label) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == label);
  Future<void> enter(WidgetTester tester, String label, String value) async {
    await tester.ensureVisible(input(label));
    await tester.enterText(input(label), value);
    await tester.pump();
  }

  Future<_Editor> open(WidgetTester tester, {bool editing = false}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.reset);
    final editor = _Editor();
    final service = MangaService(workspace: editor, publisher: FakePublisher(), challengeBridge: editor)
      ..reportAccess(editor, unlocked: true);
    addTearDown(service.dispose);
    final runtime = MangaTestRuntime(service);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)), child: child!,
      ),
      home: const Scaffold(body: Text('图源列表')),
    ));
    final navigation = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigation.push(CampusPageRoute<bool>(builder: (_) =>
        MangaServerEditor(service: service, runtime: runtime, existing: editing ? _config(_secret) : null))));
    await tester.pumpAndSettle();
    if (!editing) {
      await tester.tapWhenReady(find.text('Kavita'));
      await enter(tester, '服务地址', _address);
      await enter(tester, 'API Key', _secret);
    }
    return editor;
  }

  testWidgets('连接中返回会取消探测，迟到的响应不能保存，草稿和 48dp 底栏保留', (tester) async {
    final editor = await open(tester, editing: true);
    expect(tester.widget<TextField>(input('服务地址')).enabled, isFalse);
    expect(tester.widgetList<TextField>(find.byType(TextField)).every((w) => !w.enableIMEPersonalizedLearning), isTrue);
    editor.probe = Completer<void>();
    final initial = await tester.checkMangaTarget(mangaActionButton('连接并保存'));
    await tester.tap(find.text('连接并保存'));
    await tester.pump();
    expect(tester.getSize(mangaActionButton('停止')), const Size(104, 48));
    expect(tester.getTopLeft(mangaActionButton('正在连接')).dy, initial.top);
    expect(tester.widget<ButtonStyleButton>(mangaActionButton('正在连接')).enabled, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(editor.stops, 1);
    expect(tester.widget<TextField>(input('密码')).controller!.text, _secret);
    expect(find.text('连接并保存'), findsOneWidget);
    editor.probe!.complete();
    await tester.pumpAndSettle();
    expect(editor.saves, 0);
    expect(find.byType(MangaServerEditor), findsOneWidget);
  });

  testWidgets('改址清空 Basic 用户名与密码，校验失败不联网并滚到第一个错误字段', (tester) async {
    final editor = await open(tester);
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.tapWhenReady(find.text('Komga'));
    await tester.tapWhenReady(find.text('无需认证'));
    await tester.tapWhenReady(find.text('Basic'));
    await enter(tester, '用户名', 'reader');
    await enter(tester, '密码', _secret);
    await enter(tester, '服务地址', 'https://other.example.org/?invalid=true');
    await tester.pumpAndSettle();
    for (final field in ['用户名', '密码']) {
      expect(tester.widget<TextField>(input(field)).controller!.text, isEmpty);
    }
    expect(find.text('地址已更改，请重新填写'), findsOneWidget);
    tester.view.physicalSize = const Size(360, 420);
    await tester.pump();
    await tester.ensureVisible(input('密码'));
    await tester.pumpAndSettle();
    expect(input('服务地址').hitTestable(), findsNothing);
    await tester.tap(find.text('连接并保存'));
    await tester.pumpAndSettle();
    expect(input('服务地址').hitTestable(), findsOneWidget);
    expect(tester.widget<TextField>(input('服务地址')).decoration!.errorText, isNotNull);
    expect(tester.widget<TextField>(input('用户名')).decoration!.errorText, isNotNull);
    expect(editor.probes, isEmpty);
  });

  testWidgets('公网主机被实际私网对端拦截后显示授权，开关只改草稿', (tester) async {
    final editor = await open(tester);
    editor.privatePeer = true;
    expect(find.text('允许局域网访问'), findsNothing);
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.see(find.text('该地址指向局域网'));
    await tester.tapWhenReady(find.text('允许局域网访问'));
    expect(editor.probes, hasLength(1));
    expect(editor.probes.first.allowPrivateNetwork, isFalse);
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(editor.probes.last.allowPrivateNetwork, isTrue);
    expect(editor.saves, 1);
  });

  testWidgets('草稿同一主机换反代路径、端口或类型都作废原验证身份', (tester) async {
    final editor = await open(tester);
    editor.privatePeer = true;
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.see(find.text('该地址指向局域网'));
    for (final origin in ['$_address/other', '$_address:8443/other']) {
      await enter(tester, '服务地址', origin);
      expect(tester.widget<TextField>(input('API Key')).controller!.text, isEmpty);
      await enter(tester, 'API Key', _secret);
      await tester.tapWhenReady(find.text('连接并保存'));
      await tester.see(find.text('该地址指向局域网'));
    }
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.tapWhenReady(find.text('Komga'));
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.see(find.text('该地址指向局域网'));
    expect(editor.probes.map((config) => config.instanceId).toSet(), hasLength(4));
    expect(editor.saves, 0);
  });

  testWidgets('验证必须主动点开，可取消，保存时不能返回，已连接停留 350ms', (tester) async {
    final editor = await open(tester);
    editor.challenge = true;
    editor.saving = Completer<void>();
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.see(find.text('服务要求网页验证'));
    expect(editor.opens, 0);
    await tester.tapWhenReady(find.text('取消'));
    expect(find.text('连接并保存'), findsOneWidget);
    expect(editor.saves, 0);
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.tapWhenReady(find.text('进行验证'));
    await tester.see(find.text('正在保存'));
    expect(editor.opens, 1);
    expect(editor.probes, hasLength(3));
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('正在保存'), findsOneWidget);
    editor.saving!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 349));
    expect(find.text('已连接'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('图源列表'), findsOneWidget);
    expect(editor.saves, 1);
  });

  testWidgets('保存未知仅提供核对结果，核实成功不重发探测或提交', (tester) async {
    final editor = await open(tester);
    editor.unknown = true;
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.see(find.text('核对结果'));
    expect(find.text('连接并保存'), findsNothing);
    await tester.tapWhenReady(find.text('核对结果'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect((editor.probes.length, editor.saves, editor.checks), (1, 1, 1));
    expect(find.text('图源列表'), findsOneWidget);
  });

  Future<MangaWorkspacePort> gateway(_Vault vault, MockClient client, {Directory? directory, MangaSourceVault? sessions}) async {
    final temp = directory ?? await Directory.systemTemp.createTemp('editor-');
    if (directory == null) addTearDown(() => temp.delete(recursive: true));
    final workspace = await openMangaGatewayWorkspace(
      temp, network: null, vault: vault, sourceVault: sessions ?? MemoryMangaSourceVault(), client: client,
    );
    addTearDown(workspace.close);
    return workspace;
  }

  test('真实连接器区分私网对端拒绝，网关停止能结束仍未响应的目录测试', () async {
    final vault = _Vault();
    final stop = Completer<void>(), started = Completer<void>();
    final reply = Completer<http.Response>();
    var attempts = 0;
    final workspace = await gateway(vault, MockClient((request) async {
      if (++attempts == 1) throw CampusHttpPrivateAddress(request.url.host);
      started.complete();
      return reply.future;
    }));
    final editor = workspace as MangaServerEditorPort;
    final config = _config(_secret);
    await expectLater(editor.testRemoteServer(config), throwsA(isA<MangaServerPrivateAddress>()));
    final cancelled = expectLater(editor.testRemoteServer(config, cancel: stop.future),
        throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.cancelled)));
    await started.future.timeout(const Duration(seconds: 3));
    stop.complete();
    try {
      await cancelled.timeout(const Duration(seconds: 3));
      expect(await workspace.remoteServers(), isEmpty);
      expect(vault.saves, 0);
    } finally {
      reply.complete(http.Response('', 401));
    }
  });

  test('并发一，改名回执丢失期间前章结束，解除冻结立即调度排队章', () async {
    final vault = _Vault();
    final started = Completer<void>(), release = Completer<void>();
    const wait = Duration(seconds: 10);
    final workspace = await gateway(vault, MockClient((request) async {
      if (request.url.path.endsWith('/books')) {
        return http.Response('{"content":[{"id":"a","name":"A","number":1},{"id":"b","name":"B","number":2}],"last":true}', 200);
      }
      if (request.url.path.endsWith('/pages')) return http.Response('[{"number":1}]', 200);
      if (!started.isCompleted) started.complete();
      await release.future.timeout(wait);
      return http.Response.bytes(await File('test/fixtures/manga_native/page.png').readAsBytes(), 200);
    }));
    await workspace.saveModuleSettings(const MangaModuleSettings(downloadConcurrency: 1));
    final old = _config(_secret);
    await workspace.saveRemoteServer(old);
    final id = await workspace.syncRemoteManga(old.instanceId, const MangaRemoteMangaItem(id: 's1', title: '星海'));
    final chapters = await workspace.chapters(id);
    await workspace.enqueueDownloads(chapters.map((c) => c.id).toList());
    await started.future.timeout(wait);
    final next = MangaRemoteServerConfig(
      instanceId: old.instanceId, displayName: '新书库名', origin: old.origin, kind: old.kind,
      username: old.username, authKind: old.authKind, secret: old.secret,
    );
    vault.failFinish = true;
    try {
      await expectLater(workspace.saveRemoteServer(next),
          throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.writeUnknown)));
    } finally {
      release.complete();
    }
    final frozen = await workspace.watchDownloads().firstWhere((tasks) => !tasks.first.running).timeout(wait);
    expect(frozen.last.status, MangaDownloadStatus.queued);
    vault.failFinish = false;
    expect(await (workspace as MangaServerEditorPort).checkRemoteServer(next), isTrue);
    final done = await workspace.watchDownloads().firstWhere((tasks) => !tasks.last.running).timeout(wait);
    expect(done.last.status, MangaDownloadStatus.published);
  });

  test('只改显示名时写入回执丢失，批量重试保留原失败，核对成功后才放行', () async {
    final vault = _Vault();
    var requests = 0;
    final workspace = await gateway(vault, MockClient((request) async {
      requests++;
      if (request.url.path == '/api/v1/series/s1/books') {
        return http.Response('{"content":[{"id":"b1","name":"chapter","number":1}],"last":true}', 200);
      }
      throw const SocketException('模拟断网');
    }));
    final old = _config(_secret);
    await workspace.saveRemoteServer(old);
    final id = await workspace.syncRemoteManga(old.instanceId, const MangaRemoteMangaItem(id: 's1', title: '星海'));
    final chapter = (await workspace.chapters(id)).single.id;
    await workspace.enqueueDownloads([chapter]);
    Future<MangaDownloadTask> failure() async => (await workspace.watchDownloads()
        .firstWhere((tasks) => tasks.single.canBatchRetry)
        .timeout(const Duration(seconds: 10))).single;
    final original = await failure();
    final before = requests;
    final next = MangaRemoteServerConfig(
      instanceId: old.instanceId, displayName: '新书库名', origin: old.origin, kind: old.kind,
      username: old.username, authKind: old.authKind, secret: old.secret,
    );
    vault.failFinish = true;
    await expectLater(workspace.saveRemoteServer(next),
        throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.writeUnknown)));
    await workspace.retryFailedDownloads();
    expect((await workspace.downloads()).single.sameTargetAs(original), isTrue);
    expect(requests, before);
    vault.failFinish = false;
    expect(await (workspace as MangaServerEditorPort).checkRemoteServer(next), isTrue);
    await workspace.retryFailedDownloads();
    await failure();
    expect(requests, greaterThan(before));
  });

  test('安全存储写后失联冻结图源，核对同名配置按真实凭据与授权代次，禁止重复保存', () async {
    final vault = _Vault();
    final workspace = await gateway(vault, MockClient((request) async => http.Response('', 401)));
    final editor = workspace as MangaServerEditorPort;
    await workspace.saveRemoteServer(_config(_secret));
    final updated = _config('replacement-secret');
    vault.uncertain = true;
    final unknown = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.writeUnknown));
    await expectLater(workspace.saveRemoteServer(updated), unknown);
    await expectLater(workspace.saveRemoteServer(updated), unknown);
    await expectLater(workspace.browseRemote(updated.instanceId), throwsA(isA<MangaRemoteException>()));
    vault.unavailable = false;
    expect(await editor.checkRemoteServer(updated), isTrue);
    expect(vault.saves, 2);
  });

  for (final existing in [false, true]) {
    test('安全存储写后失联并关闭工作区，重开无网络核对${existing ? "已有实例" : "未发布实例"}', () async {
      final vault = _Vault();
      final temp = await Directory.systemTemp.createTemp('editor-recover-');
      addTearDown(() => temp.delete(recursive: true));
      var requests = 0;
      MockClient client() => MockClient((request) async {
        requests++;
        return http.Response('', 401);
      });
      final original = await gateway(vault, client(), directory: temp);
      if (existing) await original.saveRemoteServer(_config(_secret));
      vault.uncertain = true;
      final next = _config('replacement-secret');
      await expectLater(original.saveRemoteServer(next),
          throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.writeUnknown)));
      expect(await vault.pendingWrite(), isNotNull);
      await original.close();
      final reopened = await gateway(vault, client(), directory: temp);
      vault.unavailable = false;
      await expectLater(reopened.browseRemote(next.instanceId), throwsA(isA<MangaRemoteException>()));
      expect(requests, 0);
      expect(await reopened.remoteServers(), hasLength(existing ? 1 : 0));
      expect(await vault.pendingWrite(), isNull);
      expect((await vault.read(next.instanceId))?.secret, existing ? next.secret : null);
      expect(requests, 0);
    });
  }

  test('换账号或无需认证的草稿不得借旧会话通过，失败保留半章，成功重开不再复用', () async {
    final vault = _Vault();
    final image = await File('test/fixtures/manga_native/page.png').readAsBytes();
    final lastPage = Completer<void>();
    final root = await Directory.systemTemp.createTemp('editor-session-');
    addTearDown(() => root.delete(recursive: true));
    final sessions = MemoryMangaSourceVault();
    final cookies = <String?>[];
    final changed = _config('new-synthetic-secret');
    Future<http.Response> handle(http.Request request) async {
      switch (request.url.path) {
        case '/api/v1/series':
          cookies.add(request.headers['cookie']);
          if (cookies.last != 'account=old' && request.headers['authorization'] != 'Basic ${changed.basicToken}') {
            return http.Response('', 401);
          }
          return http.Response('{"content":[],"last":true}', 200);
        case '/api/v1/series/s1/books':
          return http.Response('{"content":[{"id":"b1","name":"chapter","number":1}],"last":true}', 200);
        case '/api/v1/books/b1/pages':
          return http.Response('[{"number":1},{"number":2}]', 200);
        case '/api/v1/books/b1/pages/2':
          await lastPage.future;
        case '/api/v1/books/b1/pages/1':
          break;
        default:
          throw StateError('请求与测试样本不符');
      }
      return http.Response.bytes(image, 200, headers: {'content-type': 'image/png'});
    }
    Future<MangaWorkspacePort> reopen() => gateway(vault, MockClient(handle), directory: root, sessions: sessions);
    final workspace = await reopen();
    final old = _config(_secret);
    await workspace.saveRemoteServer(old);
    await workspace.saveSourceSession(old.instanceId, MangaChallengeSession.sanitize(
      rawCookies: {old.origin.host: 'account=old'}, allowedHosts: {old.origin.host},
    )!);
    await workspace.testRemoteServer(old);
    expect(cookies.single, 'account=old');
    final id = await workspace.syncRemoteManga(old.instanceId, const MangaRemoteMangaItem(id: 's1', title: '星海'));
    final chapter = (await workspace.chapters(id)).single.id;
    try {
      await workspace.enqueueDownloads([chapter]);
      await workspace.watchDownloads().firstWhere((tasks) => tasks.single.completedPages == 1)
          .timeout(const Duration(seconds: 5));
      await workspace.pauseDownload(chapter);
      final bytes = (await workspace.downloadQuota()).stagingBytes;
      expect(bytes, greaterThan(0));
      for (final draft in [
        MangaRemoteServerConfig(instanceId: old.instanceId, displayName: old.displayName, kind: old.kind,
            origin: old.origin, authKind: MangaRemoteAuthKind.basic, username: 'other', secret: 'wrong'),
        MangaRemoteServerConfig(instanceId: old.instanceId, displayName: old.displayName, kind: old.kind, origin: old.origin),
      ]) {
        await expectLater(workspace.testRemoteServer(draft), throwsA(isA<MangaRemoteException>()));
        expect(cookies.last, isNull);
        expect(vault.saves, 1);
        expect((await workspace.downloadQuota()).stagingBytes, bytes);
        expect((await workspace.downloads()).single.completedPages, 1);
      }
      await workspace.browseRemote(old.instanceId);
      expect(cookies.last, 'account=old');
      await workspace.testRemoteServer(changed);
      expect(cookies.last, isNull);
      vault.reject = true;
      await expectLater(workspace.saveRemoteServer(changed), throwsStateError);
      expect((await workspace.downloadQuota()).stagingBytes, bytes);
      expect((await workspace.downloads()).single.completedPages, 1);
      expect((await workspace.downloads()).single.status, MangaDownloadStatus.paused);
      expect(old.sameConfigurationAs(await vault.read(old.instanceId)), isTrue);
      vault.reject = false;
      await workspace.saveRemoteServer(changed);
      expect((await workspace.downloads()).single.status, MangaDownloadStatus.cancelled);
      expect((await workspace.downloadQuota()).stagingBytes, 0);
      await workspace.close();
      final reopened = await reopen();
      expect(await reopened.hasSourceSession(old.instanceId), isFalse);
      await reopened.browseRemote(old.instanceId);
      expect(cookies.last, isNull);
    } finally {
      lastPage.complete();
    }
  });
}
