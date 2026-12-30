import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/app_anime_player.dart';
import 'package:superxd/device/anime_signed_verifier.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_models.dart' show AnimeSubject;
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_rule_origins.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/local/anime_plugin_package.dart';
import 'package:superxd/local/anime_plugin_store.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_review.dart';
import 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';

import 'anime_extension_router_test.dart' show animeManifest;
import 'content_signing_support.dart';

const _origin = 'https://source.example.test';
const _rule = AnimeKazumiRule(
  name: '合成星河',
  baseUrl: _origin,
  searchUrl: '/find?q=@keyword',
  searchList: '//a',
  chapterRoads: '//section',
  chapterResult: '//a',
);

class _Transport implements NetworkPolicy {
  final denied = <NetworkService>{};
  final requests = <Uri>[];
  final files = <String, List<int>>{
    '/find': utf8.encode('<a href="/item">合成星河</a>'),
    '/item': utf8.encode('<section><a href="/play">第2集</a></section>'),
  };
  Future<void> Function()? onDownload;
  Future<void> Function()? onCatalog;

  @override
  bool allows(NetworkService service) => !denied.contains(service);

  http.Client createClient() => MockClient((request) async {
    requests.add(request.url);
    if (request.url.path == '/catalog') await onCatalog?.call();
    if (request.url.path == '/sample.sxdanime') await onDownload?.call();
    return http.Response.bytes(files[request.url.path]!, 200);
  });

  Future<AnimePluginRepo> publish(TestSigning signing, int version, {String id = 'demo', String path = '/catalog'}) async {
    final manifest = animeManifest(mode: 'declarative', version: version);
    if (version == 1) {
      manifest['capabilities'] = ['search'];
    } else {
      manifest['routes'] = [
        {'id': 'main', 'name': '主线', 'url': '$_origin/probe'},
      ];
    }
    final bytes = packAnimePlugin(manifest: manifest, license: 'MIT', rule: _rule.toJson());
    files['/sample.sxdanime'] = bytes;
    final envelope = await signing.seal(
      {
        'format': 1,
        'repoId': id,
        'version': version,
        'publishedAt': '2025-01-01T00:00:00Z',
        'plugins': [
          {
            'id': 'sample',
            'name': '合成星河',
            'summary': '合成目录摘要',
            'changelog': '新增线路',
            'iconUrl': '$_origin/icon.png',
            'version': version,
            'url': '$_origin/sample.sxdanime',
            'size': bytes.length,
            'sha256': parseAnimePluginPackage(bytes).sha256,
          },
        ],
      },
      SignedContent.animePlugin,
      [signing.offline],
    );
    files[path] = utf8.encode(jsonEncode(envelope));
    return AnimePluginRepo(
      repoId: id,
      name: '合成目录',
      url: Uri.parse('$_origin$path'),
      updatedAt: DateTime.now().toUtc(),
      trust: AnimeExtensionTrust.thirdPartyPinned,
      pinnedPublicKey: signing.keys.singleWhere((key) => key.keyId == 'offline-test').publicKey,
      enabled: true,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Transport transport;
  late AnimeGatewayWorkspace workspace;
  late EndpointRouteHub routes;
  late AnimeExtensionBinding binding;
  final changed = throwsA(isA<AnimeSourceChanged>());
  final denied = throwsA(isA<AnimeGatewayException>().having((e) => e.code, 'code', AnimeGatewayError.denied));

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<void> open() async {
    workspace = await openAnimeGatewayWorkspace(
      root,
      network: transport,
      routeHub: routes,
      appBuild: 1,
      createClient: transport.createClient,
      envelopeVerifier: const DeviceAnimeSignedVerifier(keys: []).verify,
    );
    addTearDown(workspace.close);
    binding = AnimeExtensionBinding(workspace);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('anime-extension-binding-');
    addTearDown(() => root.delete(recursive: true));
    transport = _Transport();
    routes = EndpointRouteHub();
    addTearDown(routes.dispose);
    await open();
  });

  Future<AnimeExtensionItem> installed() async => (await binding.installedSources()).single;

  Future<void> addRepo(AnimePluginRepo repo) =>
      binding.fetchRepository(repo, keyId: 'offline-test', adding: true, isCurrent: () => true);

  test('扩展页提供插件中心，信任卡从验签预览直接登记，单次读取目录', () async {
    final ports = bindAnimeGatewayUi(workspace);
    expect(ports.officialCenter.toString(), 'https://huverse.github.io/superxd-plugins-hub/anime/catalog.json');
    final repo = await transport.publish(await TestSigning.create(), 1);
    final envelope = jsonDecode(utf8.decode(transport.files['/catalog']!)) as Map<String, Object?>;
    envelope['signers'] = [
      {'keyId': 'offline-test', 'publicKey': repo.pinnedPublicKey},
    ];
    transport.files['/catalog'] = utf8.encode(jsonEncode(envelope));
    final port = ports.extensions!;
    final preview = await port.inspectExtensionRepo(repo.url);
    expect(preview.fingerprint, matches(RegExp(r'^[A-F0-9]{64}$')));
    expect(await workspace.listPluginRepos(), isEmpty);
    await port.fetchRepository(preview.repo, adding: true, keyId: preview.keyId, isCurrent: () => true);
    final offer = (await port.catalog(repo.repoId)).single;
    expect((offer.name, offer.summary, offer.changelog), ('合成星河', '合成目录摘要', '新增线路'));
    expect(offer.iconUrl, isNull);
    expect(ports.endpointRoutes, same(routes));
    expect(await ports.pluginIcons!.resolvePluginIcon(repo.repoId, offer.id, offer.sha256), isNull);
    expect(transport.requests, [repo.url]);
    expect((await workspace.listPluginRepos()).single.pinnedPublicKey, repo.pinnedPublicKey);
  });

  test('第三方动漫仓库同版本有效签名换摘要，保留原目录并区分普通回退', () async {
    final signing = await TestSigning.create();
    final repo = await transport.publish(signing, 2);
    await addRepo(repo);
    final before = (await binding.catalog(repo.repoId)).single;
    transport.files['/catalog'] = utf8.encode(jsonEncode(await signing.seal({
      'format': 1, 'version': 2, 'repoId': repo.repoId,
      'publishedAt': '2025-01-01T00:00:00Z', 'plugins': <Object>[],
    }, SignedContent.animePlugin, [signing.offline])));
    transport.requests.clear();
    Future<void> refresh() => binding.fetchRepository(repo, isCurrent: () => true);
    await expectLater(refresh(), throwsA(allOf(isA<StateError>(), isA<AnimePluginDigestMismatch>())));
    expect(transport.requests, [repo.url]);
    expect((await binding.catalog(repo.repoId)).single, before);
    expect((await binding.refreshAllRepos())[repo.repoId], AnimeRepoRefreshStatus.invalid);
    await transport.publish(signing, 1);
    await expectLater(refresh(), throwsA(allOf(isA<StateError>(), isNot(isA<AnimePluginDigestMismatch>()))));
  });

  test('移除仓库撤销已装来源和待审包，保留当前版与防回退水位，重新添加需再次授权', () async {
    final signing = await TestSigning.create();
    final repo = await transport.publish(signing, 1);
    await addRepo(repo);
    final first = (await binding.catalog('demo')).single;
    await binding.install('demo', first, expected: AnimeSourceExpectation.install(first.id, null));
    await binding.setEnabledAll([first.id], true, expected: AnimeSourceExpectation.items([await installed()]));
    final original = List<int>.of(transport.files['/catalog']!);
    await transport.publish(signing, 2);
    expect(await binding.refreshAllRepos(), {'demo': AnimeRepoRefreshStatus.refreshed});
    final second = (await binding.catalog('demo')).single;
    await binding.install('demo', second, expected: AnimeSourceExpectation.install(second.id, await installed()));
    expect((await installed()).pending?.version, 2);
    await workspace.extensions.requireEnabled(first.id);
    final grant = workspace.extensions.validWhileUnchanged(first.id);
    expect(grant(), isTrue);
    await binding.removePluginRepo('demo', expected: repo);
    expect(grant(), isFalse);
    expect(await workspace.listPluginRepos(), isEmpty);
    await expectLater(binding.catalog('demo'), throwsFormatException);
    final store = AnimePluginStore(root);
    expect((await store.readRegistry())['repos'], isEmpty);
    final retained = (await store.read(first.id))!;
    expect(retained.current.sha256, first.sha256);
    expect(retained.pending, isNull);
    expect(retained.enabled, isFalse);
    await expectLater(workspace.extensions.setEnabled(first.id, true), throwsStateError);

    await workspace.close();
    await open();
    expect((await installed()).revoked, isTrue);
    final latest = transport.files['/catalog']!;
    transport.files['/catalog'] = original;
    await expectLater(addRepo(repo), throwsStateError);
    final other = AnimePluginRepo.fromJson({...repo.toJson(), 'pinnedPublicKey': signing.keys.first.publicKey});
    transport.files['/catalog'] = latest;
    await expectLater(addRepo(other), throwsStateError);
    await addRepo(repo);
    expect((await installed()).enabled, isFalse);
    await workspace.extensions.setEnabled(first.id, true);
    expect((await installed()).enabled, isTrue);
    await workspace.deletePluginRepo(repo.repoId);
    await workspace.extensions.uninstall(first.id);
    expect(await store.readRegistry(), isNot(contains('detached')));
  });

  test('移仓索引写入中断后离线重放，旧请求和重复移除都不能恢复原目录', () async {
    final repo = await transport.publish(await TestSigning.create(), 1);
    await addRepo(repo);
    final db = await databaseFactory.openDatabase(
      '${root.path}/toolbox/anime/anime.db',
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(db.close);
    await db.execute('''CREATE TRIGGER interrupt_removal BEFORE DELETE ON anime_plugin_repo
        BEGIN SELECT RAISE(ABORT, 'interrupted'); END''');
    await expectLater(binding.removePluginRepo('demo'), throwsA(isA<DatabaseException>()));
    final store = AnimePluginStore(root);
    expect(await store.readRegistry(), contains('removal'));
    await workspace.close();
    await db.execute('DROP TRIGGER interrupt_removal');
    await open();
    expect(await workspace.listPluginRepos(), isEmpty);
    expect(await store.readRegistry(), isNot(contains('removal')));
    expect(transport.requests, [repo.url]);
    await addRepo(repo);
    transport.onCatalog = () => binding.removePluginRepo('demo');
    await expectLater(binding.fetchRepository(repo, isCurrent: () => true), throwsA(isA<AnimeGatewayException>()));
    await binding.removePluginRepo('demo');
    expect(await workspace.listPluginRepos(), isEmpty);
    await expectLater(binding.catalog('demo'), throwsFormatException);
  });

  test('全部刷新跳过未启用仓库，首仓验签失败不影响后仓，拒绝联网时不发请求', () async {
    final signing = await TestSigning.create();
    final first = await transport.publish(signing, 1);
    final second = await transport.publish(signing, 1, id: 'next', path: '/next');
    await addRepo(first);
    await addRepo(second);
    await workspace.savePluginRepo(AnimePluginRepo.fromJson({...first.toJson(), 'repoId': 'skip', 'enabled': false}));
    transport.files['/catalog'] = [1];
    await transport.publish(signing, 2, id: 'next', path: '/next');
    transport.requests.clear();
    expect(await binding.refreshAllRepos(), {
      'demo': AnimeRepoRefreshStatus.invalid,
      'next': AnimeRepoRefreshStatus.refreshed,
      'skip': AnimeRepoRefreshStatus.skipped,
    });
    expect(transport.requests, [first.url, second.url]);
    expect((await binding.catalog('demo')).single.version, 1);
    expect((await binding.catalog('next')).single.version, 2);
    final changed = AnimePluginRepo.fromJson({...first.toJson(), 'url': '$_origin/elsewhere'});
    await expectLater(binding.removePluginRepo('demo', expected: changed), throwsStateError);
    final skipped = await binding.refreshAllRepos(expected: [changed]);
    expect(skipped.values, everyElement(AnimeRepoRefreshStatus.skipped));
    expect(transport.requests, hasLength(2));
    transport.denied.add(NetworkService.animeExtensions);
    expect((await binding.refreshAllRepos())['demo'], AnimeRepoRefreshStatus.denied);
    expect(transport.requests, hasLength(2));
  });

  test('手动顺序和置顶跨重开保留，删除清理偏好且不改变启用授权', () async {
    final ids = await workspace.extensions.importKazumi('[{"name":"甲"},{"name":"乙"},{"name":"丙"}]');
    Future<List<String>> order() async => (await binding.installedSources()).map((item) => item.id).toList();
    await binding.setSourceOrder(ids);
    expect(await order(), ids);
    await binding.pinSource(ids.last);
    expect(await order(), [ids.last, ids.first, ids[1]]);
    expect((await binding.installedSources()).first.pinned, isTrue);
    await workspace.close();
    await open();
    expect(await order(), [ids.last, ids.first, ids[1]]);
    await binding.pinSource(ids.last, false);
    expect(await order(), ids);
    await expectLater(binding.setSourceOrder([ids.first, ids.first]), throwsArgumentError);
    await expectLater(binding.pinSource('missing'), throwsStateError);
    await binding.pinSource(ids.last);
    await workspace.extensions.uninstall(ids.last);
    expect(await order(), ids.take(2));
    expect((await binding.installedSources()).every((item) => item.enabled), isTrue);
    expect(jsonEncode(await AnimePluginStore(root).readRegistry()), isNot(contains(ids.last)));
  });

  test('Kazumi 分享导入即启用，同名覆盖保留开关并撤销旧代次', () async {
    final initial = AnimeSourceExpectation.rules([_rule.name], []);
    final ids = await binding.importKazumi(exportRuleForShare(_rule).link, expected: initial);
    final item = await installed();
    expect(item.isKazumi, isTrue);
    expect(item.enabled, isTrue);
    expect(item.rule!.api, '10');
    final before = AnimeSourceExpectation.items([item]);
    await workspace.extensions.requireEnabled(item.id);
    expect(workspace.extensions.validWhileUnchanged(item.id)(), isTrue);
    await binding.setEnabledAll(ids, false, expected: before);
    expect(workspace.extensions.validWhileUnchanged(item.id)(), isFalse);
    await expectLater(binding.uninstall(item.id, expected: before), changed);
    await binding.setEnabledAll(ids, true, expected: AnimeSourceExpectation.items([await installed()]));
    expect((await installed()).canProbe, isTrue);
    expect((await workspace.extensions.requireEnabled(ids.single)).rule!.name, _rule.name);
    final grant = workspace.extensions.validWhileUnchanged(item.id);
    expect(grant(), isTrue);
    final edit = jsonEncode({..._rule.toJson(), 'version': '2'});
    await expectLater(binding.importKazumi(edit, expected: initial), changed);
    final update = AnimeSourceExpectation.rules([_rule.name], await binding.installedSources());
    expect(await binding.importKazumi(edit, expected: update), ids);
    expect(grant(), isFalse);
    final next = await installed();
    expect(next.rule!.version, '2');
    expect(next.enabled, isTrue);
    await expectLater(binding.setEnabledAll(ids, true, expected: before), changed);
    await binding.setEnabledAll(ids, true, expected: AnimeSourceExpectation.items([next]));
    await workspace.extensions.requireEnabled(item.id);
    expect(grant(), isFalse);
    expect(workspace.extensions.validWhileUnchanged(item.id)(), isTrue);
    await binding.uninstall(item.id, expected: AnimeSourceExpectation.items([await installed()]));
    expect(await workspace.extensions.installed(), isEmpty);
    expect(transport.requests, isEmpty);
  });

  test('深链加仓在提交前退后台不固定身份，提交中退后台仍完成列表登记', () async {
    final repo = await transport.publish(await TestSigning.create(), 1);
    Future<void> add(bool Function() active) =>
        binding.fetchRepository(repo, adding: true, keyId: 'offline-test', isCurrent: active);
    await expectLater(add(() => transport.requests.isEmpty), changed);
    expect(await workspace.listPluginRepos(), isEmpty);
    await expectLater(binding.catalog(repo.repoId), throwsFormatException);

    var foreground = true;
    await add(() {
      if (transport.requests.length == 2) scheduleMicrotask(() => foreground = false);
      return foreground;
    });
    expect(foreground, isFalse);
    expect((await workspace.listPluginRepos()).single.toJson(), repo.toJson());
    expect((await binding.catalog(repo.repoId)).single.id, 'sample');
    await expectLater(add(() => true), throwsStateError);
    expect(await workspace.listPluginRepos(), hasLength(1));
  });

  test('加仓中断后重开离线补登记，已入库时只清理待办', () async {
    final repo = await transport.publish(await TestSigning.create(), 1);
    final store = AnimePluginStore(root);
    final db = await databaseFactory.openDatabase(
      '${root.path}/toolbox/anime/anime.db',
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(db.close);
    const interrupt = '''CREATE TRIGGER interrupt_registration BEFORE INSERT ON anime_plugin_repo
      BEGIN SELECT RAISE(ABORT, 'interrupted'); END''';
    await db.execute(interrupt);
    await expectLater(
      binding.fetchRepository(repo, adding: true, keyId: 'offline-test', isCurrent: () => true),
      throwsA(isA<DatabaseException>()),
    );
    final interrupted = await store.readRegistry();
    expect(interrupted['registration'], repo.toJson());
    expect(await db.query('anime_plugin_repo'), isEmpty);
    await workspace.close();
    await db.execute('DROP TRIGGER interrupt_registration');
    transport.denied.add(NetworkService.animeExtensions);
    await open();
    expect((await workspace.listPluginRepos()).single.toJson(), repo.toJson());
    expect(await store.readRegistry(), isNot(contains('registration')));

    // 若中断发生在 SQLite 提交之后，原登记仍存在，恢复过程不得再次插入。
    await db.execute(interrupt);
    await store.writeRegistry(interrupted);
    expect((await binding.catalog(repo.repoId)).single.id, 'sample');
    expect((await workspace.listPluginRepos()).single.toJson(), repo.toJson());
    expect(await store.readRegistry(), isNot(contains('registration')));
    expect(transport.requests, [repo.url]);
  });

  test('固定签名身份后安装，下载中授权变化拦截落盘，升级扩权须批准且可回滚', () async {
    final signing = await TestSigning.create();
    final repo = await transport.publish(signing, 1);
    Future<void> fetch(String keyId) => binding.fetchRepository(repo, keyId: keyId, isCurrent: () => true);
    transport.denied.add(NetworkService.animeExtensions);
    await expectLater(fetch('offline-test'), denied);
    expect(transport.requests, isEmpty);
    transport.denied.clear();
    await expectLater(
      binding.fetchRepository(repo, keyId: 'offline-test', isCurrent: () => transport.requests.isEmpty),
      changed,
    );
    await expectLater(binding.catalog('demo'), throwsFormatException);
    await expectLater(fetch('another-key'), throwsFormatException);
    await fetch('offline-test');
    final first = (await binding.catalog('demo')).single;
    await binding.install('demo', first, expected: AnimeSourceExpectation.install(first.id, null));
    final item = await installed();
    expect(item.isKazumi, isFalse);
    expect(item.enabled, isTrue);
    expect(item.current!.sha256, first.sha256);
    expect(item.current!.network.single.origin.toString(), _origin);
    await binding.setEnabledAll([item.id], true, expected: AnimeSourceExpectation.items([item]));
    final enabled = await installed();

    await transport.publish(signing, 2);
    await binding.fetchRepository(repo, isCurrent: () => true);
    final second = (await binding.catalog('demo')).single;
    final confirmed = AnimeSourceExpectation.install(item.id, enabled);
    final sent = transport.requests.length;
    await expectLater(binding.install('demo', first, expected: confirmed), changed);
    expect(transport.requests, hasLength(sent));
    transport.onDownload = () => workspace.extensions.setEnabled(item.id, false);
    await expectLater(binding.install('demo', second, expected: confirmed), changed);
    final disabled = await installed();
    expect(disabled.enabled, isFalse);
    expect(disabled.pending, isNull);
    transport.onDownload = null;
    await binding.install('demo', second, expected: AnimeSourceExpectation.install(item.id, disabled));
    final pending = await installed();
    expect(pending.current!.version, 1);
    expect(pending.pending!.capabilities, contains('routes'));
    await binding.approvePending(
      item.id,
      expectedSha256: second.sha256,
      expected: AnimeSourceExpectation.items([pending]),
    );
    final updated = await installed();
    expect(updated.current!.version, 2);
    expect(updated.canRollback, isTrue);
    await binding.rollback(item.id, expected: AnimeSourceExpectation.items([updated]));
    final previous = await installed();
    expect(previous.current!.version, 1);
    expect(previous.canRollback, isFalse);
    await binding.uninstall(item.id, expected: AnimeSourceExpectation.items([previous]));
    expect(await workspace.extensions.installed(), isEmpty);
  });

  test('本机草稿复用可取消的解析线程，无需联网或安装规则', () async {
    transport.denied.add(NetworkService.animeBrowse);
    final parse = bindAnimeGatewayUi(workspace).runRuleSample!;
    final input = (rule: _rule, body: '<a href="/show">合成剧集</a>', url: Uri.parse(_origin));
    final stop = Completer<void>();
    final result = await parse(
      input,
      (sample) => parseSearchResponse(sample.rule, sample.body, sample.url),
      cancel: stop,
      timeout: const Duration(seconds: 2),
    );
    expect(result.items.single.sourceRef, '$_origin/show');
    expect(transport.requests, isEmpty);
    expect(await binding.installedSources(), isEmpty);
  });

  test('规则草稿经真实请求和解析返回搜索与分集诊断，禁止浏览后不再发送', () async {
    final cancel = Completer<void>();
    final results = await binding.testSearch(_rule, '合成 & 星河', cancel.future);
    expect(transport.requests.single.queryParameters['q'], '合成 & 星河');
    final ref = results.items.single.sourceRef;
    expect(ref, '$_origin/item');
    final chapters = await binding.testChapters(_rule, ref, cancel.future);
    expect(chapters.roads.single.episodes.single.url, '$_origin/play');
    expect(chapters.trace, isNotEmpty);
    transport.denied.add(NetworkService.animeBrowse);
    await expectLater(binding.testSearch(_rule, '合成', cancel.future), denied);
    await expectLater(binding.testChapters(_rule, ref, cancel.future), denied);
    cancel.complete();
    expect(transport.requests, hasLength(2));
    expect(await binding.installedSources(), isEmpty);
  });

  test('API 搜索与 XPath 选集跨域时，启用确认只公开静态来源，搜索结果不可扩权', () async {
    const search = 'https://find.example.test:8443';
    const details = 'https://show.example.test';
    const inactive = 'https://unused.example.test';
    const rule = AnimeKazumiRule(
      name: '跨域样本',
      baseUrl: _origin,
      searchMode: 'api',
      searchApiConfig: AnimeSearchApiConfig(
        request: AnimeApiRequestConfig(url: '$search/list?q=@keyword'),
        sourceTemplate: '$details/@source',
      ),
      chapterRoads: '//section',
      chapterResult: './/a',
      chapterApiConfig: AnimeChapterApiConfig(
        request: AnimeApiRequestConfig(url: '$inactive/list'),
        episodePage: AnimeEpisodePageConfig(url: '$inactive/@episodeIndex'),
      ),
    );
    transport.files['/list'] = utf8.encode('{"data":[{"name":"合成","url":"item"}]}');
    transport.files['/item'] = utf8.encode('<section><a href="/play.mp4">第2集</a></section>');
    final ids = await binding.importKazumi(
      jsonEncode(rule.toJson()),
      expected: AnimeSourceExpectation.rules([rule.name], []),
    );
    final item = await installed();
    final permissions = animeExtensionPermissions(item);
    expect(animeRuleOrigins(rule), {_origin, search, details});
    for (final origin in animeRuleOrigins(rule)) {
      expect(permissions, contains(origin));
    }
    expect(permissions, isNot(contains(inactive)));
    expect(permissions, isNot(contains('@keyword')));
    await binding.setEnabledAll(ids, true, expected: AnimeSourceExpectation.items([item]));
    final cancel = Completer<void>();
    final engine = workspace.extensionSearch;
    final sources = AnimeSourcesBinding(workspace);
    final results = await sources.searchSources('合成', ids).single;
    final ref = results.value!.items.single.sourceRef;
    expect(ref, '$details/item');
    final chapters = await sources.sourceChapters(ids.single, ref, cancel: cancel.future);
    final media = await sources.downloadMedia(
      AnimePlayLaunchRequest(
        subject: AnimeSubject(subjectId: 'local:example', title: '合成', updatedAt: DateTime.utc(2026)),
        sourceId: ids.single,
        sourceRef: ref,
        road: chapters.roads.single,
      ),
    );
    expect(media.candidate.url.toString(), '$details/play.mp4');
    expect(media.allowTarget(Uri.parse('$details/play.mp4')), isTrue);
    expect(media.allowTarget(Uri.parse('$inactive/play.mp4')), isFalse);
    expect(media.allowTarget(Uri.parse('https://find.example.test/play.mp4')), isFalse);
    await expectLater(engine.chapters(ids.single, '$inactive/item', cancel.future), denied);
    expect(transport.requests.map((uri) => uri.origin), [search, details]);
    cancel.complete();
  });

  test('XPath 搜索与 API 选集只授权合法的播放模板，拒绝动态主机和私网', () {
    const chapter = 'https://episode.example.test';
    const video = 'https://video.example.test';
    AnimeKazumiRule draft(String template) => AnimeKazumiRule(
      baseUrl: _origin,
      searchUrl: '/find?q=@keyword',
      chapterMode: 'api',
      chapterApiConfig: AnimeChapterApiConfig(
        request: const AnimeApiRequestConfig(url: '$chapter/list?ref=@source'),
        episodePage: AnimeEpisodePageConfig(url: template),
      ),
    );
    final rule = draft('$video/play/@episodeUrl');
    final permissions = animeExtensionPermissions(
      AnimeExtensionItem(id: 'demo', name: '样本', enabled: false, rule: rule),
    );
    expect(animeRuleOrigins(rule), {_origin, chapter, video});
    expect(permissions, contains(video));
    expect(
      animeRuleOrigins(draft('http://video.example.test:8080/@episodeUrl')),
      {_origin, chapter, 'http://video.example.test:8080'},
    );
    for (final template in [
      'https://@episodeUrl.example.test/',
      'https://@video.example.test/',
      'https://127.0.0.1/@episodeUrl',
      'https://video.example.test:99999/@episodeUrl',
      'https://video.local/@episodeUrl',
      'http://192.168.1.1/@episodeUrl',
      '$video/play/@unknown',
      '//video.example.test/@episodeUrl',
      '$video/play/%ZZ',
    ]) {
      expect(animeRuleOrigins(draft(template)), {_origin, chapter}, reason: template);
    }
  });
}
