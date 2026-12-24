import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/gateway/anime/anime_extension_service.dart';
import 'package:superxd/local/anime_plugin_store.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_review.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

const _publicKey = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
const _fingerprint = '66687aad f862bd77 6c8fc18b 8e9f8e20 08971485 6ee233b3 902a591d 0d5f2925';

AnimeExtensionVersion _version(int version) => (
  version: version,
  changelog: version == 2 ? '新增线路测速' : '',
  sha256: 'digest-$version',
  mode: 'script',
  maxContentRating: 'everyone',
  capabilities: {'search', if (version == 2) 'routes'},
  network: [
    (
      origin: Uri.parse('https://source.example.test'),
      pathPrefix: version == 2 ? '/' : '/api',
      methods: {'GET', if (version == 2) 'POST'},
      allowedHeaders: {'accept'},
      includeSubdomains: version == 2,
    ),
  ],
  pacing: (requests: 4, window: const Duration(seconds: 1)),
);

AnimeExtensionItem _signed({bool pending = false, bool enabled = false}) => AnimeExtensionItem(
  id: 'alpha',
  name: '合成星轨',
  repoId: 'sample',
  enabled: enabled,
  current: _version(1),
  pending: pending ? _version(2) : null,
  canRollback: true,
);

const _rule = AnimeKazumiRule(
  name: '星海拾光',
  baseUrl: 'https://source.example.test',
  searchUrl: '/find?q=@keyword',
  searchList: '//article',
  searchName: '//a',
  searchResult: '//a',
  chapterRoads: '//section',
  chapterResult: '//a',
);

class _Workspace extends FakeAnimeWorkspace implements AnimeExtensionsPort {
  final items = <String, AnimeExtensionItem>{
    'alpha': _signed(),
    'beta': AnimeExtensionItem(id: 'beta', name: _rule.name, rule: _rule, enabled: false),
    'disabled': const AnimeExtensionItem(id: 'disabled', name: '合成撤回源', revoked: true, enabled: false),
  };
  final repos = <AnimePluginRepo>[];
  final fetched = <(String, String?)>[];
  final updated = <(String, String)>[];
  final toggled = <(List<String>, bool)>[];
  final pinned = <(String, bool)>[];
  final ordered = <List<String>>[];
  int refreshed = 0;
  String? approved, rolledBack;
  bool reject = false;
  VoidCallback? atWrite;
  Completer<void>? fetching;

  @override
  Future<void> clearAll() async => repos.clear();

  @override
  Future<List<AnimeExtensionItem>> installedSources() async => items.values.toList();

  @override
  Future<void> pinSource(String id, [bool pinned = true]) async => this.pinned.add((id, pinned));

  @override
  Future<void> setSourceOrder(List<String> ids) async => ordered.add(ids);

  @override
  Future<void> removePluginRepo(String repoId, {AnimePluginRepo? expected}) async {
    expect(expected?.repoId, repoId);
    repos.remove(expected);
  }

  @override
  Future<Map<String, AnimeRepoRefreshStatus>> refreshAllRepos({
    bool Function()? isCurrent,
    Iterable<AnimePluginRepo>? expected,
  }) async {
    expect(isCurrent?.call(), isTrue);
    expect(expected, repos);
    refreshed++;
    return {for (final repo in repos) repo.repoId: AnimeRepoRefreshStatus.refreshed};
  }

  @override
  Future<void> setEnabledAll(Iterable<String> ids, bool enabled, {required AnimeSourceExpectation expected}) async {
    atWrite?.call();
    expected.verify(items.values);
    toggled.add((ids.toList(), enabled));
    for (final id in ids) {
      final item = items[id]!;
      items[id] = AnimeExtensionItem(
        id: id,
        name: item.name,
        enabled: enabled,
        repoId: item.repoId,
        current: item.current,
        rule: item.rule,
      );
    }
  }

  @override
  Future<List<AnimePluginRepo>> listPluginRepos() async => repos;

  @override
  Future<void> fetchRepository(
    AnimePluginRepo repo, {
    String? keyId,
    bool adding = false,
    required bool Function() isCurrent,
  }) async {
    fetched.add((repo.repoId, keyId));
    if (reject) throw const FormatException();
    await fetching?.future;
    if (!isCurrent()) throw const AnimeSourceChanged();
    if (adding) repos.add(repo);
  }

  @override
  Future<List<AnimeExtensionOffer>> catalog(String repoId) async => [
    (id: 'alpha', version: 2, sha256: 'digest', compatible: true, url: Uri.https('cdn.example.test', '/alpha')),
    (id: 'star', version: 1, sha256: 'digest', compatible: true, url: Uri.https('cdn.example.test', '/star')),
  ];

  @override
  Future<void> install(String repoId, AnimeExtensionOffer offer, {required AnimeSourceExpectation expected}) async {
    expected.verify(items.values);
    updated.add((repoId, offer.id));
  }

  @override
  Future<void> approvePending(String id, {
    required String expectedSha256,
    required AnimeSourceExpectation expected,
  }) async {
    expected.verify(items.values);
    approved = expectedSha256;
  }

  @override
  Future<void> rollback(String id, {required AnimeSourceExpectation expected}) async {
    expected.verify(items.values);
    rolledBack = id;
  }

  @override
  Future<void> uninstall(String id, {required AnimeSourceExpectation expected}) async {
    expected.verify(items.values);
    items.remove(id);
  }

  @override
  Future<List<String>> importKazumi(String input, {required AnimeSourceExpectation expected}) async {
    expected.verify(items.values);
    final rules = importKazumiRules(input);
    for (final rule in rules) {
      final id = items.values.where((entry) => entry.name == rule.name).firstOrNull?.id ?? rule.name;
      items[id] = AnimeExtensionItem(id: id, name: rule.name, rule: rule, enabled: false);
    }
    return rules.map((r) => r.name).toList();
  }
}

// 只替换工作区的其余能力。授权、脱敏、读写及重启恢复走真实的双轨引擎。
class _DiskWorkspace extends FakeAnimeWorkspace implements AnimeExtensionsPort {
  _DiskWorkspace(this.engine);

  final AnimeExtensionService engine;

  @override
  Future<List<AnimeExtensionItem>> installedSources() async => [
    for (final source in await engine.installed())
      AnimeExtensionItem(
        id: source.id,
        name: source.name,
        enabled: source.enabled,
        revoked: source.revoked,
        rule: source.rule,
        repoId: source.repoId,
      ),
  ];

  @override
  Future<List<String>> importKazumi(String input, {required AnimeSourceExpectation expected}) async {
    expected.verify(await installedSources());
    return engine.importKazumi(input);
  }

  @override
  Future<void> setEnabledAll(Iterable<String> ids, bool enabled, {required AnimeSourceExpectation expected}) async {
    expected.verify(await installedSources());
    await engine.setEnabledAll(ids, enabled);
  }

  @override
  Future<void> close() async => engine.close();
}

class _Scene {
  _Scene(this.tester);

  final WidgetTester tester;
  final workspace = _Workspace();
  late final AnimeService service;
  String? pasted, copied;

  Future<void> open({bool offline = false}) async {
    final platform = tester.binding.defaultBinaryMessenger;
    platform.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': pasted};
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map<Object?, Object?>)['text'] as String;
      return null;
    });
    addTearDown(() => platform.setMockMethodCallHandler(SystemChannels.platform, null));
    service = AnimeService(workspace: offline ? FakeAnimeWorkspace() : workspace);
    addTearDown(service.dispose);
    await animePump(tester, AnimeExtensionsPage(service: service));
    check();
  }

  void check() {
    expect(tester.takeException(), isNull);
    expect(scanTexts(tester).where((e) => e.kind.startsWith('clip-') || e.kind == 'parent-clip'), isEmpty);
  }

  Future<void> tap(String label, {bool tooltip = false}) async {
    final target = tooltip ? find.byTooltip(label) : find.text(label);
    expect(target, findsOneWidget);
    await Scrollable.ensureVisible(tester.element(target), alignment: .5);
    await tester.pump();
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target);
    await tester.pumpAndSettle();
    check();
  }

  Future<void> repo({String url = 'https://catalog.example.test/anime.json'}) async {
    await tap('签名仓库');
    await tap('添加仓库');
    for (final (i, text) in ['sample', url, 'test-key', _publicKey].indexed) {
      await tester.enterText(find.byType(TextField).at(i), text);
    }
    await tap('核对指纹');
  }

  Future<void> batch(String action) async {
    await tap('来源管理', tooltip: true);
    await tap(action);
  }
}

void main() => extensionsTests();

void extensionsTests() {
  testWidgets('来源菜单可置顶和调整顺序，刷新与移除仓库均先确认', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.repos.add(AnimePluginRepo(
      repoId: 'sample',
      name: '示例仓库',
      url: Uri.https('catalog.example.test', '/anime.json'),
      trust: AnimeExtensionTrust.officialSigned,
      updatedAt: DateTime.utc(2026),
      enabled: true,
    ));
    await scene.open();
    await scene.tap('管理合成星轨', tooltip: true);
    await scene.tap('置顶来源');
    expect(scene.workspace.pinned, [('alpha', true)]);
    await scene.tap('管理合成星轨', tooltip: true);
    await scene.tap('下移来源');
    expect(scene.workspace.ordered.single, ['beta', 'alpha', 'disabled']);
    await scene.tap('签名仓库');
    await scene.tap('仓库管理', tooltip: true);
    await scene.tap('刷新全部仓库');
    expect(scene.workspace.refreshed, 0);
    await scene.tap('刷新');
    expect(scene.workspace.refreshed, 1);
    await scene.tap('仓库管理', tooltip: true);
    await scene.tap('移除示例仓库');
    await scene.tap('取消');
    expect(scene.workspace.repos, hasLength(1));
    await scene.tap('仓库管理', tooltip: true);
    await scene.tap('移除示例仓库');
    await scene.tap('移除');
    expect(scene.workspace.repos, isEmpty);
    expect(find.text('暂无签名仓库'), findsOneWidget);
  });

  testWidgets('同名规则替换后，旧授权不可启用或删除新内容', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.tap('Kazumi 规则');
    await scene.tap('启用');
    final old = scene.workspace.items['beta']!;
    scene.workspace.items['beta'] = AnimeExtensionItem(
      id: old.id,
      name: old.name,
      enabled: false,
      rule: AnimeKazumiRule(name: old.name, baseUrl: 'https://new.example.test'),
    );
    await scene.tap('确认启用');
    expect(scene.workspace.toggled, isEmpty);
    expect(find.text('来源已变化，请重新核对'), findsOneWidget);
    await scene.tap('管理星海拾光', tooltip: true);
    await scene.tap('删除来源');
    scene.workspace.items['beta'] = old;
    await scene.tap('删除');
    expect(scene.workspace.items['beta'], same(old));
  });

  testWidgets('写前复查后的换包也会被端口拒绝，整批不改动', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.atWrite = () => scene.workspace.items['alpha'] = _signed(pending: true);
    await scene.open();
    await scene.batch('批量管理');
    await scene.batch('全选');
    await scene.batch('批量启用');
    await scene.tap('确认启用');
    expect(scene.workspace.toggled, isEmpty);
    expect(find.text('来源已变化，请重新核对'), findsOneWidget);
  });

  testWidgets('导入等待确认时出现同名来源，禁止静默覆盖', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.tap('Kazumi 规则');
    scene.pasted = '{"name":"春日"}';
    await scene.tap('粘贴');
    const newRule = AnimeExtensionItem(
      id: 'spring',
      name: '春日',
      enabled: true,
      rule: AnimeKazumiRule(name: '春日'),
    );
    scene.workspace.items['spring'] = newRule;
    await scene.tap('确认导入');
    expect(scene.workspace.items['spring'], same(newRule));
    expect(find.text('同名规则已变化，请重新核对'), findsOneWidget);
  });

  testWidgets('清空完成后，迟到的签名仓库响应不能重建记录', (tester) async {
    final scene = _Scene(tester);
    final pending = scene.workspace.fetching = Completer<void>();
    await scene.open();
    await scene.repo();
    await tester.tap(find.text('确认添加'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pump();
    expect(scene.workspace.fetched, hasLength(1));
    await scene.service.clearAll();
    pending.complete();
    await tester.pumpAndSettle();
    expect(scene.workspace.repos, isEmpty);
    expect(find.text('已添加签名仓库'), findsNothing);
  });

  for (final (label, rule) in [
    ('嵌入式凭据', const AnimeKazumiRule(name: '星海拾光', baseUrl: 'https://demo@source.example.test')),
    ('编码后的查询参数', const AnimeKazumiRule(name: '星海拾光', searchUrl: '/find?access_%74oken=abc')),
    ('未启用的分集模式嵌套密码', const AnimeKazumiRule(
      name: '星海拾光',
      chapterApiConfig: AnimeChapterApiConfig(request: AnimeApiRequestConfig(body: {
        'params': [{'passWord': 'sample'}],
      })),
    )),
  ]) {
    testWidgets('分享拦截$label', (tester) async {
      final scene = _Scene(tester);
      scene.workspace.items['beta'] = AnimeExtensionItem(id: 'beta', name: rule.name, enabled: false, rule: rule);
      await scene.open();
      await scene.tap('管理星海拾光', tooltip: true);
      await scene.tap('分享规则');
      expect(find.text('规则含凭据，请移除后再分享'), findsOneWidget);
      expect(find.text('复制链接'), findsNothing);
      expect(scene.copied, isNull);
    });
  }

  testWidgets('真实双轨引擎离线导入、授权启用、停用和重开回读', (tester) async {
    final temp = Directory.systemTemp.createTempSync('anime-ui-engine-');
    addTearDown(() => temp.delete(recursive: true));
    var networkChecks = 0;
    AnimeExtensionService engine() => AnimeExtensionService(
      store: AnimePluginStore(temp),
      appBuild: 1,
      verify: AnimeEd25519Verifier({}).call,
      onBeforeRequest: () {
        networkChecks++;
        return false;
      },
    );
    final workspace = _DiskWorkspace(engine());
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    final platform = tester.binding.defaultBinaryMessenger;
    platform.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method != 'Clipboard.getData') return null;
      return {
        'text': jsonEncode({
          ..._rule.toJson(),
          'searchApiConfig': {
            'request': {'headers': {'Cookie': 'test-only', 'accept': 'text/plain'}},
          },
          'antiCrawlerConfig': {'captchaScript': 'test-only'},
        }),
      };
    });
    addTearDown(() => platform.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: AnimeExtensionsPage(service: service)));
    Future<void> waitFor(String text) async {
      final ready = find.text(text).hitTestable();
      // 文件系统使用真实时钟，Flutter 动画与后续 await 回调走测试时钟。
      for (var i = 0; i < 750 && ready.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 4)));
        await tester.pump(const Duration(milliseconds: 24));
      }
      expect(ready, findsOneWidget);
      await tester.pumpAndSettle();
    }
    await waitFor('尚未安装来源');
    await tester.tap(find.text('Kazumi 规则'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('粘贴'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认导入'));
    await waitFor('启用');
    final imported = (await tester.runAsync(workspace.engine.installed))!.single;
    expect(imported.enabled, isFalse);
    expect(imported.rule!.searchApiConfig.request.headers, {'accept': 'text/plain'});
    expect(imported.rule!.antiCrawlerConfig.captchaScript, isEmpty);
    await tester.tap(find.text('启用'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认启用'));
    await waitFor('停用');
    final enabled = await tester.runAsync(() => workspace.engine.requireEnabled(imported.id));
    expect(enabled?.id, imported.id);
    await tester.tap(find.text('停用'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认停用'));
    await waitFor('启用');
    await tester.pumpWidget(const SizedBox.shrink());
    await service.close();
    final reopened = engine();
    addTearDown(reopened.close);
    final item = (await tester.runAsync(reopened.installed))!.single;
    expect(item.id, imported.id);
    expect(item.enabled, isFalse);
    expect(networkChecks, 0);
  });

  test('文件选择器按 UTF-8 导入本机规则，超限时拒绝整份文件', () async {
    final temp = await Directory.systemTemp.createTemp('anime-rule-');
    addTearDown(() => temp.delete(recursive: true));
    final file = File('${temp.path}/sample.json');
    final input = jsonEncode(_rule.toJson());
    await file.writeAsString(input);
    const selector = MethodChannel('plugins.flutter.io/file_selector');
    final platform = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    platform.setMockMethodCallHandler(selector, (_) async => [file.path]);
    addTearDown(() => platform.setMockMethodCallHandler(selector, null));
    expect(await pickAnimeRuleFile(), input);
    await file.writeAsString(' ' * (2 << 20), mode: FileMode.append);
    await expectLater(pickAnimeRuleFile(), throwsFormatException);
    expect(await file.exists(), isTrue);
  });

  testWidgets('签名仓库只在确认 8 字符分组 SHA-256 指纹后固定公钥', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.repo();
    expect(find.textContaining(_fingerprint), findsOneWidget);
    expect(scene.workspace.fetched, isEmpty);
    await scene.tap('取消');
    expect(scene.workspace.repos, isEmpty);
    await scene.tap('核对指纹');
    await scene.tap('确认添加');
    expect(scene.workspace.fetched, [('sample', 'test-key')]);
    final repo = scene.workspace.repos.single;
    expect(repo.trust, AnimeExtensionTrust.thirdPartyPinned);
    expect(repo.pinnedPublicKey, _publicKey);
    expect(find.text('查看指纹'), findsOneWidget);
  });

  testWidgets('签名验证失败不记录仓库', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.reject = true;
    await scene.open();
    await scene.repo();
    await scene.tap('确认添加');
    expect(scene.workspace.fetched, hasLength(1));
    expect(scene.workspace.repos, isEmpty);
    expect(find.textContaining('添加失败'), findsOneWidget);
  });

  testWidgets('拒绝目录 URL 带查询参数，保留输入以便修正', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.repo(url: 'https://catalog.example.test/anime.json?key=demo');
    expect(find.text('确认添加'), findsNothing);
    expect(find.textContaining('无查询参数'), findsOneWidget);
    expect(scene.workspace.fetched, isEmpty);
  });

  testWidgets('一键更新只处理已安装扩展，未安装项单独确认', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.repos.add(AnimePluginRepo(
      repoId: 'sample',
      name: '示例仓库',
      url: Uri.https('catalog.example.test', '/anime.json'),
      trust: AnimeExtensionTrust.officialSigned,
      updatedAt: DateTime.utc(2026),
    ));
    await scene.open();
    await scene.tap('签名仓库');
    expect(scene.workspace.fetched, isEmpty);
    await scene.tap('一键更新');
    await scene.tap('确认更新');
    expect(scene.workspace.updated, [('sample', 'alpha')]);
    await scene.tap('更新已下载，请核对待审权限');
    await scene.tap('浏览目录');
    await scene.tap('安装');
    await scene.tap('确认安装');
    expect(scene.workspace.updated.last, ('sample', 'star'));
  });

  testWidgets('待审权限对照披露网络范围与能力并绑定包摘要', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.items['alpha'] = _signed(pending: true, enabled: true);
    await scene.open();
    await scene.tap('待审权限');
    expect(find.textContaining('新增能力  测速'), findsOneWidget);
    expect(find.textContaining('新增或变更的网络权限'), findsOneWidget);
    expect(find.textContaining('新增线路测速'), findsOneWidget);
    expect(find.textContaining('含子域名'), findsOneWidget);
    expect(find.textContaining('POST'), findsOneWidget);
    await scene.tap('取消');
    expect(scene.workspace.approved, isNull);
    await scene.tap('待审权限');
    await scene.tap('批准更新');
    expect(scene.workspace.approved, 'digest-2');
  });

  testWidgets('名称过滤、全选与批量启停跳过撤回来源，状态变化不重排', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.batch('批量管理');
    await scene.batch('全选');
    expect(find.text('已选 2 项'), findsOneWidget);
    await scene.batch('批量启用');
    await scene.tap('确认启用');
    expect(scene.workspace.toggled.single.$1, ['alpha', 'beta']);
    expect(scene.workspace.toggled.single.$2, isTrue);
    expect(tester.getTopLeft(find.text('合成星轨')).dy, lessThan(tester.getTopLeft(find.text(_rule.name)).dy));
    await scene.batch('批量管理');
    await scene.batch('全选');
    await tester.enterText(find.byType(TextField), '星海');
    await tester.pumpAndSettle();
    expect(find.text('已选 0 项'), findsOneWidget);
    await scene.batch('全选');
    await scene.batch('批量停用');
    await scene.tap('确认停用');
    expect(scene.workspace.toggled.last.$1, ['beta']);
    expect(scene.workspace.toggled.last.$2, isFalse);
    expect(scene.workspace.items['alpha']!.enabled, isTrue);
  });

  testWidgets('逐源启用须确认权限，回滚与移除各自确认', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.tap('管理合成星轨', tooltip: true);
    await scene.tap('查看权限');
    expect(find.textContaining('source.example.test/api'), findsOneWidget);
    await scene.tap('知道了');
    await scene.tap('管理合成星轨', tooltip: true);
    await scene.tap('回滚上版');
    await scene.tap('回滚');
    expect(scene.workspace.rolledBack, 'alpha');
    await tester.enterText(find.byType(TextField), '合成星轨');
    await tester.pumpAndSettle();
    await scene.tap('启用');
    await scene.tap('取消');
    expect(scene.workspace.toggled, isEmpty);
    await scene.tap('启用');
    await scene.tap('确认启用');
    expect(scene.workspace.toggled.single.$1, ['alpha']);
    await scene.tap('管理合成星轨', tooltip: true);
    await scene.tap('删除来源');
    await scene.tap('删除');
    expect(scene.workspace.items, isNot(contains('alpha')));
  });

  testWidgets('Kazumi 粘贴 JSON 后分享脱敏链接，并以链接覆盖同名规则', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.tap('Kazumi 规则');
    scene.pasted = jsonEncode({
      'name': '合成秋日',
      'searchApiConfig': {
        'request': {'headers': {'Authorization': 'demo', 'Accept': 'text/plain'}},
      },
      'antiCrawlerConfig': {'captchaScript': 'unused'},
    });
    await scene.tap('粘贴');
    await scene.tap('确认导入');
    expect(scene.workspace.items['合成秋日']!.enabled, isFalse);
    await scene.tap('管理合成秋日', tooltip: true);
    await scene.tap('分享规则');
    await scene.tap('复制链接');
    expect(scene.copied, startsWith('kazumi://'));
    final clean = importKazumiRules(scene.copied!).single;
    expect(clean.searchApiConfig.request.headers, {'Accept': 'text/plain'});
    expect(clean.antiCrawlerConfig.captchaScript, isEmpty);
    scene.pasted = scene.copied;
    await scene.tap('粘贴');
    await scene.tap('覆盖导入');
    expect(scene.workspace.items['合成秋日']!.rule!.searchApiConfig.request.headers, {'Accept': 'text/plain'});
  });

  testWidgets('Kazumi 无效输入不覆盖，已有规则可进入编辑并确认保存', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.tap('Kazumi 规则');
    scene.pasted = 'kazumi://bad';
    await scene.tap('粘贴');
    expect(find.textContaining('请检查规则格式'), findsOneWidget);
    await scene.tap('管理星海拾光', tooltip: true);
    await scene.tap('编辑规则');
    expect(find.text('编辑规则'), findsOneWidget);
    await scene.tap('保存规则', tooltip: true);
    await scene.tap('覆盖保存');
    expect(find.text('动漫扩展'), findsOneWidget);
  });

  testWidgets('仅有本机端口时可打开单条草稿并复制脱敏链接，不误报已保存', (tester) async {
    final scene = _Scene(tester);
    await scene.open(offline: true);
    scene.pasted = jsonEncode(_rule.toJson());
    await scene.tap('粘贴');
    await scene.tap('复制规则', tooltip: true);
    await scene.tap('复制链接');
    expect(importKazumiRules(scene.copied!).single.name, _rule.name);
    expect(find.text('规则已保存'), findsNothing);
  });
}
