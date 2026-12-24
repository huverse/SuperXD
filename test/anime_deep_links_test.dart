import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/device/manga_oauth_callback.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_link_inbox.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'anime_ui_support.dart';

const _catalog = 'https://repo.example.test/catalog.json';
const _redirect = 'superxd-anime://oauth/bangumi';
const _callback = '$_redirect?state=sample-state&code=sample-code';
const _channel = MethodChannel('superxd/manga_oauth');
const _links = MethodChannel('superxd/anime_links');
const _root = 'superxd-plugins://add-repo';
final _fingerprint = 'aB' * 32;
final _repo = '$_root?module=anime&url=${Uri.encodeQueryComponent(_catalog)}&fingerprint=$_fingerprint';

class _Gate implements FeatureGate {
  bool enabled = false;
  @override
  bool isOn(FeatureFlag flag) => enabled && flag == animeFlag;
  @override
  Stream<void> get changes => const Stream.empty();
}

class _Workspace extends FakeAnimeWorkspace implements AnimeGatewayPort, AnimeExtensionsPort, AnimeTrackingPort {
  int closed = 0;
  int disconnects = 0;
  int reads = 0;
  final callbacks = <Uri>[];
  final imported = <String>[];
  @override
  Future<List<String>> importKazumi(String input, {required AnimeSourceExpectation expected}) async {
    imported.add(importKazumiRules(input).single.name);
    return ['sample'];
  }

  @override
  Future<AnimeExtensionRepoPreview> inspectExtensionRepo(Uri url, {String? expectedFingerprint}) async {
    expect(expectedFingerprint, _fingerprint.toUpperCase());
    return AnimeExtensionRepoPreview(
      repo: AnimePluginRepo(
        repoId: 'sample',
        url: url,
        name: '合成目录',
        updatedAt: DateTime.utc(2026),
        trust: AnimeExtensionTrust.thirdPartyPinned,
        pinnedPublicKey: 'A' * 43,
        enabled: true,
      ),
      version: 1,
      pluginCount: 2,
      fingerprint: expectedFingerprint,
      keyId: 'sample',
    );
  }

  final attempts = <AnimeOAuthAttempt>[];
  Completer<bool>? exchange;
  @override
  Future<AnimeTrackingAccount?> trackingAccount() async {
    reads++;
    return (nickname: '合成账号', username: 'sample', pkce: true, linkedFromShared: false, needsReauth: false, pending: null);
  }
  @override
  Future<void> disconnectTracker() async => disconnects++;
  @override
  Future<bool> completeSystemOAuth(Uri callback, AnimeOAuthAttempt attempt) async {
    callbacks.add(callback);
    attempts.add(attempt);
    return await exchange?.future ?? true;
  }
  @override
  Future<void> close() async => closed++;
  @override
  Future<List<AnimeExtensionItem>> installedSources() async => [];
  @override
  Future<List<AnimePluginRepo>> listPluginRepos() async => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const port = DeviceMangaOAuthCallback();
  String? pending;
  setUp(() {
    messenger.setMockMethodCallHandler(_links, (_) async => <String>[]);
    addTearDown(() => messenger.setMockMethodCallHandler(_links, null));
    messenger.setMockMethodCallHandler(_channel, (call) async {
      expect(call.method, 'takePending');
      final result = pending;
      pending = null;
      return result;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  });

  test('插件中心按模块转交，拒收混淆路径、内网、重复参数和越界输入', () async {
    pending = _repo;
    final anime = parseAnimeAddRepoLink((await port.takePendingCallback())!)!;
    expect(anime.url.toString(), _catalog);
    expect(anime.fingerprint, _fingerprint.toUpperCase());
    pending = _repo.replaceFirst('anime', 'manga');
    final manga = (await port.takePendingCallback())!;
    expect(parseMangaAddRepoLink(manga)?.url, anime.url);
    expect(parseAnimeAddRepoLink(manga), isNull);
    for (final bad in [
      '$_repo&module=manga', '$_repo&extra=1', '$_repo#', '$_repo&url=test',
      _repo.replaceFirst('anime', 'novel'), _repo.replaceFirst(_fingerprint, 'bad'),
      _repo.replaceFirst('add-repo', 'add-repo/../'), _repo.replaceFirst('add-repo', 'add-repo:'),
      for (final url in [
        'https://127.0.0.1/a', 'http://repo.example.test/', 'https://repo.local/a', 'https://user@repo.example.test',
        'https://repo.example.test/../a', 'https://repo.example.test/%2e%2e/a', 'file:///private/a',
        '$_catalog?token=x', '$_catalog#fragment', '$_catalog${'x' * 4096}',
      ]) '$_root?module=anime&url=${Uri.encodeQueryComponent(url)}',
    ]) {
      pending = bad;
      expect(await port.takePendingCallback(), isNull, reason: bad);
    }
  });

  test('只接受精确的 Bangumi 授权路径和一次性参数', () async {
    pending = '$_callback&iss=https%3A%2F%2Fbgm.tv';
    expect((await port.takePendingCallback())?.queryParameters['iss'], 'https://bgm.tv');
    for (final bad in [
      '$_callback#', '$_callback&state=duplicate', '$_callback&code=x', '$_callback&iss=https://other.test',
      '$_callback&token=x', '$_redirect?code=x', '$_callback%00', '$_callback%FF', '$_callback${'x' * 8192}',
      _callback.replaceFirst('oauth', 'oauth:80'), _callback.replaceFirst('bangumi', 'fake/../bangumi'),
    ]) {
      pending = bad;
      expect(await port.takePendingCallback(), isNull);
    }
  });

  testWidgets('Kazumi 冷热启动保留编码大小写，外部链接只能预填，点一次导入', (tester) async {
    await animePump(tester, const Scaffold(body: Text('原页面')));
    final context = tester.element(find.text('原页面'));
    final workspace = _Workspace();
    final gate = _Gate();
    final inbox = AnimeLinkInbox(
      port: port,
      runtime: ToolboxRuntime(catalog: (_) => [], features: gate, openAnimeGatewayWorkspace: () async => workspace),
      navigatorContext: () => context,
      canOpen: () => true,
    );
    addTearDown(inbox.dispose);
    final link = exportRuleForShare(const AnimeKazumiRule(name: '合成星河 A', baseUrl: 'https://example.test')).link;
    messenger.setMockMethodCallHandler(_links, (call) async {
      expect(call.method, 'takePending');
      return ['kazumi://%xx', 'kazumi://bad?data', 'kazumi://${'a' * 131072}', link, link];
    });
    await inbox.takePendingCallback();
    await tester.pump();
    expect(find.text('合成星河 A'), findsNothing);
    gate.enabled = true;
    inbox.resume();
    await tester.pumpAndSettle();
    expect(find.text('合成星河 A'), findsOneWidget);
    expect(workspace.imported, isEmpty);
    await messenger.handlePlatformMessage(
      _links.name, _links.codec.encodeMethodCall(MethodCall('callback', link)), null,
    );
    await tester.tap(find.text('导入规则'));
    await tester.pumpAndSettle();
    expect(workspace.imported, ['合成星河 A']);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(workspace.closed, 1);
    final next = exportRuleForShare(const AnimeKazumiRule(name: '合成星河 B')).link;
    await messenger.handlePlatformMessage(
      _links.name, _links.codec.encodeMethodCall(MethodCall('callback', next)), null,
    );
    await tester.pumpAndSettle();
    expect(find.text('合成星河 B'), findsOneWidget);
    gate.enabled = false;
    inbox.resume();
    await tester.pumpAndSettle();
    expect(workspace.imported, ['合成星河 A']);
    expect(workspace.closed, 2);
  });

  testWidgets('冷启动等灰度和前台，热启动加仓先确认，撤权归还独立句柄', (tester) async {
    await animePump(tester, const Scaffold(body: Text('原页面')));
    final context = tester.element(find.text('原页面'));
    final gate = _Gate();
    final workspace = _Workspace();
    var foreground = false;
    final inbox = AnimeLinkInbox(
      port: port,
      runtime: ToolboxRuntime(catalog: (_) => [], features: gate, openAnimeGatewayWorkspace: () async => workspace),
      navigatorContext: () => context,
      canOpen: () => foreground,
    );
    final manga = <Uri>[];
    final subscription = inbox.callbacks.listen(manga.add);
    addTearDown(subscription.cancel);
    addTearDown(inbox.dispose);
    pending = _callback;
    expect(await inbox.takePendingCallback(), isNull);
    gate.enabled = true;
    inbox.resume();
    await tester.pump();
    expect(workspace.callbacks, isEmpty);
    foreground = true;
    inbox.resume();
    await tester.pumpAndSettle();
    expect(workspace.callbacks.single.toString(), _callback);
    expect(workspace.closed, 1);
    await messenger.handlePlatformMessage(
      _channel.name, _channel.codec.encodeMethodCall(MethodCall('callback', _repo)), null,
    );
    await tester.pumpAndSettle();
    expect(find.text('添加签名仓库'), findsOneWidget);
    expect(find.textContaining(_fingerprint.toUpperCase()), findsOneWidget);
    expect(find.text(_catalog), findsOneWidget);
    expect(manga, isEmpty);
    gate.enabled = false;
    inbox.resume();
    await tester.pumpAndSettle();
    expect(workspace.closed, 2);
    expect(find.text('原页面'), findsOneWidget);
  });

  testWidgets('后台授权回调按抵达顺序去重，迟到回调不覆盖当前回调且各自过期', (tester) async {
    final workspace = _Workspace();
    var foreground = false;
    final inbox = AnimeLinkInbox(
      port: port,
      runtime: ToolboxRuntime(
        catalog: (_) => [],
        features: _Gate()..enabled = true,
        openAnimeGatewayWorkspace: () async => workspace,
      ),
      navigatorContext: () => null,
      canOpen: () => foreground,
    );
    addTearDown(inbox.dispose);
    final subscription = inbox.callbacks.listen((_) => fail('授权回调不可转给漫画'));
    addTearDown(subscription.cancel);
    pending = _callback.replaceFirst('sample-state', 'expired');
    await inbox.takePendingCallback();
    await tester.pump(const Duration(minutes: 9));
    final lateCallback = _callback.replaceFirst('sample-state', 'old');
    for (final value in [_callback, _callback, lateCallback]) {
      await messenger.handlePlatformMessage(
        _channel.name, _channel.codec.encodeMethodCall(MethodCall('callback', value)), null,
      );
      await tester.pump();
    }
    await tester.pump(const Duration(minutes: 1));
    expect(workspace.callbacks, isEmpty);
    foreground = true;
    inbox.resume();
    await tester.pump();
    expect(workspace.callbacks, [Uri.parse(_callback), Uri.parse(lateCallback)]);
    expect(workspace.closed, 2);
  });

  testWidgets('自动换票期间灰度关闭再开启，迟到结果不触发授权变更', (tester) async {
    final gate = _Gate()..enabled = true;
    final workspace = _Workspace()..exchange = Completer<bool>();
    final inbox = AnimeLinkInbox(
      port: port,
      runtime: ToolboxRuntime(catalog: (_) => [], features: gate, openAnimeGatewayWorkspace: () async => workspace),
      navigatorContext: () => null,
      canOpen: () => true,
    );
    addTearDown(inbox.dispose);
    var changes = 0;
    void changed() => changes++;
    AnimeLinkInbox.authorizationChanges.addListener(changed);
    addTearDown(() => AnimeLinkInbox.authorizationChanges.removeListener(changed));
    pending = _callback;
    await inbox.takePendingCallback();
    await tester.pump();
    expect(workspace.attempts.single.active, isTrue);
    gate.enabled = false;
    inbox.resume();
    gate.enabled = true;
    inbox.resume();
    expect(workspace.attempts.single.active, isFalse);
    workspace.exchange!.complete(true);
    await tester.pump();
    expect(changes, 0);
    expect(workspace.closed, 1);
    pending = _callback.replaceFirst('sample-state', 'new');
    await inbox.takePendingCallback();
    await tester.pump();
    expect(workspace.attempts.last.active, isTrue);
    expect(changes, 1);
  });

  testWidgets('解绑确认时收到新的 OAuth 回调，旧确认不能移除新授权', (tester) async {
    final panel = _Workspace();
    final service = AnimeService(workspace: panel);
    expect(await service.load(), isTrue);
    await animePump(tester, AnimeSyncPage(service: service));
    final context = tester.element(find.byType(AnimeSyncPage));
    final callback = _Workspace();
    final inbox = AnimeLinkInbox(
      port: port,
      runtime: ToolboxRuntime(
        catalog: (_) => [],
        features: _Gate()..enabled = true,
        openAnimeGatewayWorkspace: () async => callback,
      ),
      navigatorContext: () => context,
      canOpen: () => true,
    );
    addTearDown(inbox.dispose);
    await tester.tap(find.byTooltip('授权管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解除绑定'));
    await tester.pumpAndSettle();
    expect(find.text('解除 Bangumi 绑定？'), findsOneWidget);
    pending = _callback;
    expect(await inbox.takePendingCallback(), isNull);
    await tester.pumpAndSettle();
    expect(callback.callbacks, [Uri.parse(_callback)]);
    expect(panel.reads, 2);
    await tester.tap(find.text('解除绑定'));
    await tester.pumpAndSettle();
    expect(panel.disconnects, 0);
    expect(callback.closed, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await service.close();
  });

  testWidgets('加仓弹窗仍在时重建账号导航器也归还工作区', (tester) async {
    await animePump(tester, const Scaffold(body: Text('原页面')));
    final context = tester.element(find.text('原页面'));
    final workspace = _Workspace();
    final inbox = AnimeLinkInbox(
      port: port,
      runtime: ToolboxRuntime(
        catalog: (_) => [],
        features: _Gate()..enabled = true,
        openAnimeGatewayWorkspace: () async => workspace,
      ),
      navigatorContext: () => context,
      canOpen: () => context.mounted,
    );
    addTearDown(inbox.dispose);
    pending = _repo;
    await inbox.takePendingCallback();
    await tester.pumpAndSettle();
    expect(find.text('添加签名仓库'), findsOneWidget);
    expect(workspace.closed, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(workspace.closed, 1);
  });
}
