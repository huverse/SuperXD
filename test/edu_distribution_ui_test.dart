import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/app_session.dart';
import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/domain/font_pack.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/edu/edu_plugin_package.dart';
import 'package:superxd/page/account_page.dart';
import 'package:superxd/page/edu_plugins_page.dart';
import 'package:superxd/page/login_page.dart';
import 'package:superxd/page/school_pages.dart';
import 'package:superxd/theme/campus_theme.dart';

import 'edu_plugin_manifest_test.dart' show sampleManifest;
import 'fixture_campus_gateway.dart';
import 'form_layout_support.dart';
import 'page_fixture_support.dart';
import 'text_fit_support.dart';

// P4 签名插件的界面（人工决策见 lib/page/edu_plugins_page.dart、school_pages.dart 与 account_page.dart 的 12-03 22:47:01）：
// 合成目录、合成插件与合成学校；目录替身直接解 JSON、不验签（验签与下载核对在 edu_distribution_test.dart），本机存储都在内存里。

const _zf = 'org.example.zfjw', _qz = 'org.example.qzjw', _jz = 'org.example.jzjw';
const _normal = '$_zf:normal';
const _sso = 'https://sso.normal.example';

Map<String, Object?> _manifestSchool(String id, String name, String origin) => {'id': id, 'name': name, 'aliases': <String>[], 'origin': origin, 'options': <String, String>{}};

// 合成插件包：所选学校的教务地址全部路径，extra 为真时多连一个只限 /cas/ 的固定地址（新版本权限变多用），tech 为真时多收录一所学校。
Uint8List _package(String id, String version, {String name = '示例正方插件', String system = '正方教务', bool extra = false, bool tech = false}) {
  final manifest = sampleManifest()
    ..['id'] = id
    ..['version'] = version
    ..['name'] = name
    ..['systemName'] = system
    ..['schools'] = [
      if (id == _zf) _manifestSchool('normal', '示例师范大学', 'https://jw.normal.example'),
      if (tech) _manifestSchool('tech', '示例理工大学', 'https://jw.tech.example'),
    ]
    ..['maintainers'] = [{'name': '示例同学'}]
    ..['network'] = [
      {'origin': r'$school', 'pathPrefix': '/', 'methods': ['GET', 'POST'], 'purposes': ['auth', 'query']},
      if (extra) {'origin': _sso, 'pathPrefix': '/cas/', 'methods': ['POST'], 'purposes': ['auth']},
    ];
  return Uint8List.fromList(ZipEncoder().encode(
    Archive()
      ..add(ArchiveFile.string('manifest.json', jsonEncode(manifest)))
      ..add(ArchiveFile.string('index.js', 'defineAdapter({});')),
    modified: DateTime.utc(1980),
  ));
}

String _file(String id, String version) => '${id.replaceAll('.', '-')}-$version.sxdedu';

Map<String, Object?> _entry(String id, List<int> bytes, String version, {String name = '示例正方插件', String system = '正方教务', int minAppBuild = 51, bool withdrawn = false}) => {
  'id': id,
  'version': version,
  'apiVersion': 1,
  'minAppBuild': minAppBuild,
  'name': name,
  'systemName': system,
  'description': '',
  'file': _file(id, version),
  'size': bytes.length,
  'sha256': sha256.convert(bytes).toString(),
  'maintainers': ['示例同学'],
  if (withdrawn) 'withdrawn': true,
};

Map<String, Object?> _school(String id, String name, String adapterId, String origin) => {'id': id, 'name': name, 'aliases': <String>[], 'adapterId': adapterId, 'origin': origin, 'options': <String, String>{}};

Map<String, Object?> _catalog(int version, {List<Map<String, Object?>> plugins = const [], List<Map<String, Object?>> schools = const []}) => {
  'format': 1,
  'version': version,
  'publishedAt': '2026-12-02T08:00:00Z',
  'plugins': plugins,
  'schools': schools,
};

// 目录来源替身：refresh 给当前这份目录，download 先报一半进度；给了 gate 就等它放行或取消（取消照编排的口径报「下载已取消」）。
// downloads 记每次下载的文件（数有没有多下一遍），fail 为真时下载失败（后台自动更新没下成）。
class _Source implements EduDistributionSource {
  _Source(this.catalog);
  Map<String, Object?> catalog;
  final files = <String, Uint8List>{};
  final downloads = <String>[];
  Completer<void>? gate;
  var fail = false;

  @override
  Future<EduCatalogCopy> verify(Uint8List envelope) async => EduCatalogCopy(EduCatalog.decode(envelope), envelope);

  @override
  Future<({EduCatalogCopy? copy, String? etag})> refresh(String? etag) async => (copy: await verify(Uint8List.fromList(utf8.encode(jsonEncode(catalog)))), etag: null);

  @override
  Future<Uint8List> download(EduCatalogPlugin plugin, {required Future<void> cancel, required void Function(int) progress}) async {
    downloads.add(plugin.file);
    if (fail) throw const EduPluginInvalid('包', '合成下载失败');
    final bytes = files[plugin.file]!;
    var cancelled = false;
    unawaited(cancel.then((_) => cancelled = true));
    progress(bytes.length ~/ 2);
    if (gate case final gate?) await Future.any([gate.future, cancel]);
    if (cancelled) throw const EduPluginInvalid('包', '下载已取消');
    progress(bytes.length);
    return bytes;
  }
}

class _DistStorage implements EduDistributionStorage {
  EduCachedCatalog cached = (bytes: null, etag: null, checkedAt: null);
  final retained = <String, EduCatalogSchool>{};
  final candidates = <String, EduPluginNotice?>{};
  final saved = <String, EduSignedVersions>{};
  final consents = <String, EduPluginScope?>{};
  @override
  Future<EduCachedCatalog> catalog() async => cached;
  @override
  Future<void> saveCatalog(EduCachedCatalog catalog) async => cached = catalog;
  @override
  Future<Uint8List?> snapshot() async => null;
  @override
  Future<List<EduCatalogSchool>> retainedSchools(Set<String> bound, {required bool prune}) async => retained.values.toList();
  @override
  Future<void> retainSchool(EduCatalogSchool school) async => retained[school.profile.id] = school;
  @override
  Future<EduPluginNotice?> candidate(String id) async => candidates[id];
  @override
  Future<void> saveCandidate(String id, EduPluginNotice? notice) async => candidates[id] = notice;
  @override
  Future<List<EduSignedVersions>> versions(EduPluginReader read) async => saved.values.toList();
  @override
  Future<void> saveVersions(EduSignedVersions versions) async => saved[versions.current.package.manifest.id] = versions;
  @override
  Future<void> removeVersions(String id) async => saved.remove(id);
  @override
  Future<EduPluginScope?> consent(String id) async => consents[id];
  @override
  Future<void> saveConsent(String id, EduPluginScope? scope) async => consents[id] = scope;
}

class _LocalStorage implements EduPluginStorage {
  @override
  Future<List<EduPluginStoredFile>> load() async => const [];
  @override
  Future<void> save(InstalledEduPlugin plugin) async {}
  @override
  Future<void> remove(String id) async {}
}

class _Memory implements EduSchoolMemory {
  _Memory(this.state);
  EduSchoolMemoryState state;
  @override
  Future<EduSchoolMemoryState> load() async => state;
  @override
  Future<void> save(EduSchoolMemoryState value) async => state = value;
}

// 同组合根（app_services.dart）：插件编排带签名分发，插件变了学校注册表跟着通知；时间由测试拨。
class _Harness {
  _Harness(this.source);
  final _Source source;
  final storage = _DistStorage();
  var now = DateTime.utc(2026, 12, 3, 1);
  var developer = false;
  late final EduDistribution distribution;
  late final EduPlugins plugins;
  late final EduSchools schools;

  Future<void> open(WidgetTester tester, {EduSchoolMemoryState memory = const EduSchoolMemoryState()}) async {
    distribution = EduDistribution(storage: storage, source: source, appBuild: 51, canRefresh: () => true, canDownload: () => true, now: () => now);
    plugins = EduPlugins(
      distribution: distribution,
      storage: _LocalStorage(),
      read: (bytes) => readEduPluginPackage(bytes, appBuild: 51),
      checkPackage: (_) async {},
      bindingCount: (_) async => 0,
      developerMode: () => developer,
      mutationLock: Lock(),
    );
    await tester.runAsync(plugins.load);
    await tester.runAsync(distribution.refresh);
    schools = EduSchools(memory: _Memory(memory), builtins: const [builtinKingoSchool], bindingCount: (_) async => 0, plugins: plugins);
    plugins.addListener(schools.pluginsChanged);
    await tester.runAsync(schools.load);
  }

  // 装上并同意（像用户之前已经在用）。
  Future<void> installAgreed(WidgetTester tester, String id) async {
    final installed = await tester.runAsync(() => distribution.install(id));
    expect(installed!.ok, isTrue, reason: installed.error);
    await tester.runAsync(() => distribution.agree(id, installed.plugin!.package.digest));
  }

  // 换一份目录、过一天再检查（后台按校园日检查，有更新就自动下载）。
  Future<void> publish(WidgetTester tester, Map<String, Object?> catalog) async {
    source.catalog = catalog;
    now = now.add(const Duration(days: 1));
    await tester.runAsync(distribution.refresh);
  }
}

final _zf130 = _package(_zf, '1.3.0'), _zf131 = _package(_zf, '1.3.1'), _zf140 = _package(_zf, '1.4.0', extra: true);
final _qz100 = _package(_qz, '1.0.0', name: '示例强智插件', system: '强智教务');

// 正方 1.3.0 与它的学校、一所配置型学校、一个要新版应用的金智插件与它的学校。
_Source _pickerSource() => _Source(_catalog(1, plugins: [
  _entry(_zf, _zf130, '1.3.0'),
  _entry(_jz, [1, 2, 3], '1.0.0', name: '示例金智插件', system: '金智教务', minAppBuild: 99),
], schools: [
  _school(_normal, '示例师范大学', _zf, 'https://jw.normal.example'),
  _school('catalog:business', '示例商学院', 'builtin.kingo', 'https://jw.business.example'),
  _school('$_jz:farm', '示例农业大学', _jz, 'https://jw.farm.example'),
]))..files[_file(_zf, '1.3.0')] = _zf130;

Future<void> _tap(WidgetTester tester, String text) async {
  await tester.ensureVisible(find.text(text).last);
  await tester.tap(find.text(text).last);
  await tester.pumpAndSettle();
}

ListTile _row(WidgetTester tester, String text) => tester.widget<ListTile>(find.ancestor(of: find.text(text), matching: find.byType(ListTile)).first);

// 详情与账号页是按需构建的列表：用一台高屏手机（411 × 1219），整页都建出来。
void _tall(WidgetTester tester) {
  tester.view.devicePixelRatio = 2.625;
  tester.view.physicalSize = const Size(1080, 3200);
  addTearDown(tester.view.reset);
}

// 登录与换适配都按失败返回，页面停在原处；第一次登录要先同意授权（ADAPTER_CONSENT_REQUIRED）。
class _Accounts extends FixtureAccounts {
  _Accounts({this.binding, this.school}) : super(FixtureCampusGateway(readText: (name) async => pageFixtures()[name]!), signedIn: binding != null);
  final AccountAdapterBinding? binding;
  final SchoolProfile? school;
  final logins = <(String, String, String?)>[];
  final changes = <(String, String, int)>[];
  final remembers = <String>[];
  @override
  AccountAdapterBinding? get activeAdapterBinding => binding;
  @override
  SchoolProfile? get activeSchool => school;
  @override
  Future<GatewayResult<LoginView>> loginRemembered(String account, String password, {required bool remember, String? schoolId}) async {
    logins.add((account, password, schoolId));
    return logins.length == 1
      ? const GatewayResult(ok: false, source: 'local', fetchedAt: '', error: GatewayError(code: GatewayCode.adapterConsentRequired, message: '请先确认教务插件的授权说明'))
      : const GatewayResult(ok: false, source: 'edu', fetchedAt: 'stamp', error: GatewayError(code: 'LOGIN_FAILED', message: '合成登录失败'));
  }

  @override
  Future<GatewayResult<LoginView>> rememberWithPassword(String password) async {
    remembers.add(password);
    // 前两次（第一次关掉说明、第二次同意前）要授权，同意后的那次按失败返回。
    return remembers.length <= 2
      ? const GatewayResult(ok: false, source: 'local', fetchedAt: '', error: GatewayError(code: GatewayCode.adapterConsentRequired, message: '请先确认教务插件的授权说明'))
      : const GatewayResult(ok: false, source: 'edu', fetchedAt: 'stamp', error: GatewayError(code: 'LOGIN_FAILED', message: '合成核对失败'));
  }

  @override
  Future<GatewayResult<LoginView>> changeAdapter(String schoolId, String password, {required int expectedGeneration}) async {
    changes.add((schoolId, password, expectedGeneration));
    return const GatewayResult(ok: false, source: 'edu', fetchedAt: 'stamp', error: GatewayError(code: 'LOGIN_FAILED', message: '合成登录失败'));
  }
}

void main() {
  testWidgets('选择学校：分三组，目录学校写 SuperXD 收录；要下载的原地显示进度，取消不弹窗；下好先看授权说明，不同意留在原组原地变样', (tester) async {
    _tall(tester);
    final harness = _Harness(_pickerSource());
    await harness.open(tester);
    EduSchoolEntry? picked;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Builder(builder: (context) => Scaffold(body: Center(child: TextButton(onPressed: () async => picked = await pickSchool(context, harness.schools), child: const Text('打开')))))));
    await _tap(tester, '打开');
    for (final title in ['这台手机上可用', '需要下载', '暂不可用']) {
      expect(find.text(title), findsOneWidget);
    }
    expect(findDotted('青果教务 · SuperXD 收录'), findsOneWidget, reason: '配置型学校写目录维护者');
    expect(findDotted('正方教务 · ${eduSize(_zf130.length)}'), findsOneWidget);
    expect(findDotted('示例同学维护 · 已审核'), findsOneWidget);
    expect(findDotted('金智教务 · 需要新版应用'), findsOneWidget);
    expect(_row(tester, '示例农业大学').onTap, isNull, reason: '暂不可用的点不了');
    expect(find.text('教务插件'), findsOneWidget, reason: '目录里有插件，页底给入口');

    harness.source.gate = Completer<void>();
    await tester.tap(find.byTooltip('下载'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.textContaining('正在下载'), findsOneWidget);
    await tester.tap(find.byTooltip('取消下载'));
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('知道了'), findsNothing, reason: '自己取消的不弹窗');
    expect(find.byTooltip('下载'), findsOneWidget);

    harness.source.gate = null;
    await _tap(tester, '示例师范大学');
    expect(find.text('授权说明'), findsOneWidget, reason: '下好先列出地址');
    expect(find.text('示例正方插件'), findsOneWidget);
    expect(findDotted('正方教务 · 版本 1.3.0'), findsOneWidget);
    expect(find.text('登录时，学号和密码会交给这个插件，由它发到下面的地址。'), findsOneWidget);
    expect(find.text('所选学校的教务地址'), findsOneWidget);
    expect(find.text('https://jw.normal.example'), findsOneWidget, reason: '并列所选学校的地址');
    expect(find.text('这个地址下的全部路径'), findsOneWidget);
    expect(find.text('JSESSIONID'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(SchoolPickerPage), findsOneWidget, reason: '不同意留在本页');
    expect(find.text('需要下载'), findsOneWidget, reason: '那一行留在原来的组');
    expect(find.byTooltip('下载'), findsNothing, reason: '原地变成能选的样子');
    expect(harness.plugins.consented(harness.plugins.byId(_zf)!), isFalse);
    await _tap(tester, '示例师范大学');
    expect(picked?.profile.id, _normal, reason: '装好的学校能直接选，登录前还会再问');
  });

  testWidgets('选择学校：下好同意后直接选中回到登录页', (tester) async {
    final harness = _Harness(_pickerSource());
    await harness.open(tester);
    EduSchoolEntry? picked;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Builder(builder: (context) => Scaffold(body: Center(child: TextButton(onPressed: () async => picked = await pickSchool(context, harness.schools), child: const Text('打开')))))));
    await _tap(tester, '打开');
    await _tap(tester, '示例师范大学');
    await _tap(tester, '同意并继续');
    expect(find.byType(SchoolPickerPage), findsNothing);
    expect(picked?.profile.id, _normal);
    expect(harness.plugins.consented(harness.plugins.byId(_zf)!), isTrue);
  });

  testWidgets('登录遇到没同意的插件：弹授权说明，同意后用同一组学号密码重试；不同意就停下、不再提示', (tester) async {
    final harness = _Harness(_pickerSource());
    await harness.open(tester, memory: const EduSchoolMemoryState(lastSelectedSchoolId: _normal));
    await tester.runAsync(() => harness.distribution.install(_zf));
    Future<_Accounts> pump() async {
      final accounts = _Accounts();
      final session = AppSession(accounts);
      await session.restore();
      addTearDown(session.dispose);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: LoginPage(gateway: accounts, session: session, schools: harness.schools)));
      await tester.pumpAndSettle();
      expect(find.text('示例师范大学'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, '学号'), '20260001');
      await tester.enterText(find.widgetWithText(TextField, '密码'), 'synthetic');
      await tester.tap(find.byKey(const ValueKey('agree-terms')));
      await tester.pump();
      await _tap(tester, '登录');
      expect(find.text('授权说明'), findsOneWidget);
      return accounts;
    }

    var accounts = await pump();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(accounts.logins, hasLength(1), reason: '不同意不重试');
    expect(find.text('请先确认教务插件的授权说明'), findsNothing, reason: '自己关掉的不再弹「请先确认」');

    accounts = await pump();
    await _tap(tester, '同意并继续');
    expect(accounts.logins, [('20260001', 'synthetic', _normal), ('20260001', 'synthetic', _normal)], reason: '同意后用同一组学号密码重试一次');
    expect(find.text('合成登录失败'), findsOneWidget);
  });

  testWidgets('插件中心：已安装与可下载两组；待同意的点更新先看多了什么，同意才换上；能回滚；可下载的原地下载、装好先列地址', (tester) async {
    _tall(tester);
    final source = _Source(_catalog(1, plugins: [_entry(_zf, _zf130, '1.3.0'), _entry(_qz, _qz100, '1.0.0', name: '示例强智插件', system: '强智教务')]))
      ..files[_file(_zf, '1.3.0')] = _zf130
      ..files[_file(_zf, '1.4.0')] = _zf140
      ..files[_file(_qz, '1.0.0')] = _qz100;
    final harness = _Harness(source);
    await harness.open(tester);
    await harness.installAgreed(tester, _zf);
    await harness.publish(tester, _catalog(2, plugins: [_entry(_zf, _zf140, '1.4.0'), _entry(_qz, _qz100, '1.0.0', name: '示例强智插件', system: '强智教务')]));
    expect(harness.distribution.pending(_zf), EduUpdatePending.consent, reason: '新版本多连一个地址，等用户同意');

    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: EduPluginsPage(plugins: harness.plugins)));
    await tester.pumpAndSettle();
    expect(find.text('已安装'), findsOneWidget);
    expect(find.text('可下载'), findsOneWidget);
    expect(findDotted('正方教务 · 1.3.0'), findsOneWidget);
    expect(findDotted('新版本 1.4.0 · 待同意'), findsOneWidget);
    expect(find.text('从文件安装'), findsNothing, reason: '没开开发者模式');
    expect(find.textContaining('检查过插件目录'), findsOneWidget);

    await _tap(tester, '更新');
    expect(find.text('新版本要多连 1 个地址。'), findsOneWidget);
    expect(find.text('不同意就继续用 1.3.0。'), findsOneWidget);
    expect(find.text('新增'), findsOneWidget);
    expect(find.text(_sso), findsOneWidget);
    expect(find.text('只限 /cas/ 开头的路径'), findsOneWidget);
    await _tap(tester, '同意并更新');
    expect(find.text('已更新到 1.4.0'), findsOneWidget);
    expect(findDotted('正方教务 · 1.4.0'), findsOneWidget);
    expect(find.text('更新'), findsNothing);

    await _tap(tester, '示例正方插件');
    expect(find.text('上一版本'), findsOneWidget);
    await _tap(tester, '回滚到 1.3.0');
    expect(find.text('回滚到 1.3.0？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '回滚'));
    await tester.pumpAndSettle();
    expect(find.text('已换回 1.3.0'), findsOneWidget);
    expect(harness.plugins.byId(_zf)!.package.manifest.version.toString(), '1.3.0');
    // 回滚过一次，1.4.0 成了上一版：按方向写「换成」（人工决策见 eduRollbackLabel）。
    await _tap(tester, '换成 1.4.0');
    expect(find.text('换成 1.4.0？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '换成'));
    await tester.pumpAndSettle();
    expect(find.text('已换成 1.4.0'), findsOneWidget);
    expect(harness.plugins.byId(_zf)!.package.manifest.version.toString(), '1.4.0');
    expect(find.text('回滚到 1.3.0'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await _tap(tester, '示例强智插件');
    expect(find.text('授权说明'), findsOneWidget, reason: '装好先列出它要连的地址');
    await _tap(tester, '同意');
    expect(harness.plugins.byId(_qz), isNotNull);
    expect(tester.getTopLeft(find.text('可下载')).dy, lessThan(tester.getTopLeft(find.text('示例强智插件')).dy), reason: '装好那一行原地变样，留在可下载组');
    expect(find.byTooltip('下载'), findsNothing);
  });

  testWidgets('教务账号页：插件账号写版本与审核，能换适配（先输密码）与回滚；下架写原因；内置账号一行只读，没有可看的插件不给入口', (tester) async {
    _tall(tester);
    final source = _Source(_catalog(1, plugins: [_entry(_zf, _zf130, '1.3.0')], schools: [_school(_normal, '示例师范大学', _zf, 'https://jw.normal.example')]))
      ..files[_file(_zf, '1.3.0')] = _zf130
      ..files[_file(_zf, '1.3.1')] = _zf131;
    final harness = _Harness(source);
    final custom = SchoolProfile(id: customSchoolId('builtin.kingo', 'https://jw.normal.example'), name: '示例师范大学', adapterId: 'builtin.kingo', origin: 'https://jw.normal.example');
    await harness.open(tester, memory: EduSchoolMemoryState(custom: [custom]));
    await harness.installAgreed(tester, _zf);
    await harness.publish(tester, _catalog(2, plugins: [_entry(_zf, _zf131, '1.3.1')], schools: [_school(_normal, '示例师范大学', _zf, 'https://jw.normal.example')]));
    final school = harness.schools.byId(_normal)!.profile;
    final accounts = _Accounts(binding: const AccountAdapterBinding(schoolId: _normal, adapterId: _zf, adapterVersion: '1.3.1'), school: school);
    final session = AppSession(accounts);
    await session.restore();
    addTearDown(session.dispose);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: AccountPage(session: session, name: '同学甲', schools: harness.schools)));
    await tester.pumpAndSettle();
    expect(find.text('示例正方插件'), findsOneWidget);
    expect(findDotted('正方教务 · 1.3.1 · 已审核'), findsOneWidget);
    expect(find.text('回滚到 1.3.0'), findsOneWidget);
    expect(find.text('教务插件'), findsOneWidget);

    await _tap(tester, '换一个适配');
    expect(findDotted('正方教务 · 正在用'), findsOneWidget);
    expect(_row(tester, '示例正方插件').onTap, isNotNull, reason: '页面上的那一行（不是弹层里当前这项）');
    await _tap(tester, '青果教务');
    expect(find.text('重新登录'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, '教务密码'), 'synthetic');
    await tester.pump();
    await _tap(tester, '登录');
    expect(accounts.changes, [(custom.id, 'synthetic', 1)]);
    expect(find.text('合成登录失败'), findsOneWidget);
    await _tap(tester, '知道了');

    // 这个版本下架、目录里又没有新的：写原因，照样能回滚到没下架的上一版。
    await harness.publish(tester, _catalog(3, plugins: [_entry(_zf, _zf131, '1.3.1', withdrawn: true)]));
    await tester.pumpAndSettle();
    expect(find.text('已下架'), findsOneWidget);
    expect(find.text('回滚到 1.3.0'), findsOneWidget);

    final builtin = _Harness(_Source(_catalog(1)));
    await builtin.open(tester);
    final plain = _Accounts(binding: AccountAdapterBinding(schoolId: builtinKingoSchool.id, adapterId: 'builtin.kingo', adapterVersion: '1'), school: builtinKingoSchool);
    final plainSession = AppSession(plain);
    await plainSession.restore();
    addTearDown(plainSession.dispose);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: AccountPage(session: plainSession, name: '同学乙', schools: builtin.schools)));
    await tester.pumpAndSettle();
    expect(find.text('青果教务'), findsOneWidget);
    expect(findDotted('内置 · 跟着应用更新'), findsOneWidget);
    expect(_row(tester, '青果教务').onTap, isNull, reason: '内置的只读');
    expect(find.text('换一个适配'), findsNothing);
    expect(find.text('教务插件'), findsNothing, reason: '没装、目录为空、没开开发者模式时不给入口');
  });

  // 人工决策-2026-12-04 14:28:38：新版装好、账号要等下一轮同步才换时，账号页写明，并把回滚写成「继续用」。
  testWidgets('教务账号页：新版装好而账号还在用旧版时写「下次同步换成」与「继续用」，确认后换回旧版、上一版写「换成」；主版本不同写要重新登录', (tester) async {
    _tall(tester);
    final source = _Source(_catalog(1, plugins: [_entry(_zf, _zf130, '1.3.0')], schools: [_school(_normal, '示例师范大学', _zf, 'https://jw.normal.example')]))
      ..files[_file(_zf, '1.3.0')] = _zf130
      ..files[_file(_zf, '1.3.1')] = _zf131;
    final harness = _Harness(source);
    await harness.open(tester);
    await harness.installAgreed(tester, _zf);
    await harness.publish(tester, _catalog(2, plugins: [_entry(_zf, _zf131, '1.3.1')], schools: [_school(_normal, '示例师范大学', _zf, 'https://jw.normal.example')]));
    expect(harness.plugins.byId(_zf)!.package.manifest.version.toString(), '1.3.1', reason: '权限没变多，自动换上');
    Future<void> pump(String inUse) async {
      final accounts = _Accounts(binding: AccountAdapterBinding(schoolId: _normal, adapterId: _zf, adapterVersion: inUse), school: harness.schools.byId(_normal)!.profile);
      final session = AppSession(accounts);
      await session.restore();
      addTearDown(session.dispose);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: AccountPage(session: session, name: '同学甲', schools: harness.schools)));
      await tester.pumpAndSettle();
    }

    await pump('1.3.0');
    expect(findDotted('正方教务 · 1.3.0 · 已审核'), findsOneWidget, reason: '写账号在用的版本');
    expect(find.text('下次同步换成 1.3.1'), findsOneWidget);
    expect(find.text('回滚到 1.3.0'), findsNothing);
    await _tap(tester, '继续用 1.3.0');
    expect(find.text('继续用 1.3.0？'), findsOneWidget);
    expect(find.text('下次同步不换成 1.3.1。1.3.1 留在手机上，以后还能换上。'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '继续用'));
    await tester.pumpAndSettle();
    expect(find.text('下次同步继续用 1.3.0'), findsOneWidget);
    expect(harness.plugins.byId(_zf)!.package.manifest.version.toString(), '1.3.0');
    expect(find.textContaining('下次同步换成'), findsNothing, reason: '已装的和在用的一样了');
    expect(find.text('换成 1.3.1'), findsOneWidget, reason: '上一版比现在的新');

    // 账号在用的是上一个主版本（例如 0.9.0）：换版要重新登录；上一版不是在用的那版，照旧写回滚。
    await tester.runAsync(() => harness.distribution.rollback(_zf));
    await pump('0.9.0');
    expect(find.text('下次同步换成 1.3.1，要重新登录'), findsOneWidget);
    expect(find.text('回滚到 1.3.0'), findsOneWidget);
  });

  test('换到上一版的文案按方向写', () {
    expect(eduRollbackLabel(const EduPluginVersion(1, 3, 0), const EduPluginVersion(1, 3, 1)), '回滚到 1.3.0');
    expect(eduRollbackLabel(const EduPluginVersion(1, 3, 1), const EduPluginVersion(1, 3, 0)), '换成 1.3.1');
  });

  // 12-04 审查 R2：P3 升级来的旧插件没有同意记录、或有待同意的新版本时，开启记住账号的核对也会要授权。
  testWidgets('审查 R2：开启记住账号遇到没同意的插件，弹授权说明，同意后用同一个密码再核对一次；不同意就停下', (tester) async {
    _tall(tester);
    final harness = _Harness(_pickerSource());
    await harness.open(tester);
    await harness.installAgreed(tester, _zf);
    final accounts = _Accounts(binding: const AccountAdapterBinding(schoolId: _normal, adapterId: _zf, adapterVersion: '1.3.0'), school: harness.schools.byId(_normal)!.profile);
    final session = AppSession(accounts);
    await session.restore();
    addTearDown(session.dispose);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: AccountPage(session: session, name: '同学甲', schools: harness.schools)));
    await tester.pumpAndSettle();
    Future<void> remember() async {
      await _tap(tester, '记住账号');
      await tester.enterText(find.widgetWithText(TextField, '教务密码'), 'synthetic');
      await tester.pump();
      await _tap(tester, '开启');
      expect(find.text('授权说明'), findsOneWidget);
    }

    await remember();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(accounts.remembers, ['synthetic'], reason: '不同意不再核对');
    expect(find.text('请先确认教务插件的授权说明'), findsNothing, reason: '自己关掉的不再弹「请先确认」');

    await remember();
    await _tap(tester, '同意并继续');
    expect(accounts.remembers, ['synthetic', 'synthetic', 'synthetic'], reason: '同意后用同一个密码再核对一次');
    expect(find.text('合成核对失败'), findsOneWidget);
  });

  test('大小：不满 1MB 按 KB 向上取整，满了按 MB 一位小数', () {
    expect(eduSize(696), '1 KB');
    expect(eduSize(300 * 1024), '300 KB');
    expect(eduSize(1048576 + 104858), '1.1 MB');
  });

  testWidgets('审查 R3：本机插件的授权说明也写维护者，下面写未审核', (tester) async {
    final harness = _Harness(_pickerSource())..developer = true;
    await harness.open(tester);
    final installed = await tester.runAsync(() => harness.plugins.install(_package('org.example.local', '1.0.0', name: '示例本机插件'), 'local.sxdedu'));
    expect(installed!.ok, isTrue, reason: installed.error);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Builder(builder: (context) => Scaffold(body: Center(child: TextButton(onPressed: () => showEduPluginConsent(context, harness.plugins, 'org.example.local'), child: const Text('打开')))))));
    await _tap(tester, '打开');
    expect(find.text('示例同学维护'), findsOneWidget);
    expect(find.text('本机安装，未审核'), findsOneWidget);
  });

  testWidgets('审查 R4：同意权限变多的新版本后重新下载，在按钮的位置原地显示进度、能取消；取消后留在说明里、旧版照用，再同意能换上', (tester) async {
    final harness = _Harness(_pickerSource()..files[_file(_zf, '1.4.0')] = _zf140);
    await harness.open(tester);
    await harness.installAgreed(tester, _zf);
    await harness.publish(tester, _catalog(2, plugins: [_entry(_zf, _zf140, '1.4.0')], schools: [_school(_normal, '示例师范大学', _zf, 'https://jw.normal.example')]));
    bool? agreed;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Builder(builder: (context) => Scaffold(body: Center(child: TextButton(onPressed: () async => agreed = await showEduPluginConsent(context, harness.plugins, _zf, optional: true), child: const Text('打开')))))));
    await _tap(tester, '打开');
    harness.source.gate = Completer<void>();
    await tester.tap(find.text('同意并更新'));
    await tester.pump();
    expect(find.textContaining('正在下载'), findsOneWidget);
    await tester.tap(find.byTooltip('取消下载'));
    await tester.pumpAndSettle();
    expect(find.text('授权说明'), findsOneWidget, reason: '取消后留在说明里');
    expect(find.text('同意并更新'), findsOneWidget);
    expect(find.text('知道了'), findsNothing, reason: '自己取消的不弹窗');
    expect(harness.plugins.byId(_zf)!.package.manifest.version.toString(), '1.3.0', reason: '旧版照用');
    expect(harness.distribution.pending(_zf), EduUpdatePending.consent);

    harness.source.gate = null;
    await _tap(tester, '同意并更新');
    expect(agreed, isTrue);
    expect(harness.plugins.byId(_zf)!.package.manifest.version.toString(), '1.4.0');
  });

  // 外部审查 1.1（12-04，核实见 build/superxd_verify/edu-plugin/review-ext-1204/VERIFY.md）：装着旧版、新版才收录这所学校又多要权限时，
  // 新版成了待同意的候选；原来点了只是再下一遍、静默留在「需要下载」。
  testWidgets('外部审查 1.1：新版才收录又多要权限的学校，点了直接看授权说明、不先多下一遍；不同意再点照样问，同意后换上新版并选中', (tester) async {
    _tall(tester);
    final zf140 = _package(_zf, '1.4.0', extra: true, tech: true);
    final source = _pickerSource()..files[_file(_zf, '1.4.0')] = zf140;
    final harness = _Harness(source);
    await harness.open(tester);
    await harness.installAgreed(tester, _zf);
    await harness.publish(tester, _catalog(2, plugins: [_entry(_zf, zf140, '1.4.0')], schools: [
      _school(_normal, '示例师范大学', _zf, 'https://jw.normal.example'),
      _school('$_zf:tech', '示例理工大学', _zf, 'https://jw.tech.example'),
    ]));
    expect(harness.distribution.pending(_zf), EduUpdatePending.consent, reason: '后台已下好、记成候选');
    final before = source.downloads.length;
    EduSchoolEntry? picked;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Builder(builder: (context) => Scaffold(body: Center(child: TextButton(onPressed: () async => picked = await pickSchool(context, harness.schools), child: const Text('打开')))))));
    await _tap(tester, '打开');
    expect(find.text('需要下载'), findsOneWidget);

    await _tap(tester, '示例理工大学');
    expect(find.text('授权说明'), findsOneWidget);
    expect(find.text('新版本要多连 1 个地址。'), findsOneWidget);
    expect(source.downloads, hasLength(before), reason: '已有和目录一致的候选，不先下一遍');
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(SchoolPickerPage), findsOneWidget, reason: '不同意留在本页');

    await _tap(tester, '示例理工大学');
    expect(find.text('授权说明'), findsOneWidget, reason: '再点照样问，不静默');
    await _tap(tester, '同意并更新');
    expect(picked?.profile.id, '$_zf:tech');
    expect(harness.plugins.byId(_zf)!.package.manifest.version.toString(), '1.4.0');
    expect(source.downloads, hasLength(before + 1), reason: '只在同意后下载一次');
  });

  // 整合时 Gemini 审查指出：主版本更新在后台也记成候选（不自动换），没多要权限的候选不该当成待同意的。
  testWidgets('外部审查 1.1：已同意的插件出了没多要权限的新主版本、又新收录这所学校，点了直接换上并选中、不弹授权说明', (tester) async {
    _tall(tester);
    final zf200 = _package(_zf, '2.0.0', tech: true);
    final source = _pickerSource()..files[_file(_zf, '2.0.0')] = zf200;
    final harness = _Harness(source);
    await harness.open(tester);
    await harness.installAgreed(tester, _zf);
    await harness.publish(tester, _catalog(2, plugins: [_entry(_zf, zf200, '2.0.0')], schools: [
      _school(_normal, '示例师范大学', _zf, 'https://jw.normal.example'),
      _school('$_zf:tech', '示例理工大学', _zf, 'https://jw.tech.example'),
    ]));
    expect(harness.distribution.pending(_zf), EduUpdatePending.update, reason: '主版本不自动换');
    EduSchoolEntry? picked;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Builder(builder: (context) => Scaffold(body: Center(child: TextButton(onPressed: () async => picked = await pickSchool(context, harness.schools), child: const Text('打开')))))));
    await _tap(tester, '打开');
    await _tap(tester, '示例理工大学');
    expect(find.text('授权说明'), findsNothing, reason: '没多要权限、旧版同意过');
    expect(picked?.profile.id, '$_zf:tech');
    expect(harness.plugins.byId(_zf)!.package.manifest.version.toString(), '2.0.0');
  });

  testWidgets('外部审查 1.1：后台没下成时，点了先下载，下好成了候选就弹授权说明，同意后换上并选中', (tester) async {
    _tall(tester);
    final zf140 = _package(_zf, '1.4.0', extra: true, tech: true);
    final source = _pickerSource()..files[_file(_zf, '1.4.0')] = zf140;
    final harness = _Harness(source);
    await harness.open(tester);
    await harness.installAgreed(tester, _zf);
    source.fail = true;
    await harness.publish(tester, _catalog(2, plugins: [_entry(_zf, zf140, '1.4.0')], schools: [
      _school(_normal, '示例师范大学', _zf, 'https://jw.normal.example'),
      _school('$_zf:tech', '示例理工大学', _zf, 'https://jw.tech.example'),
    ]));
    source.fail = false;
    expect(harness.distribution.pending(_zf), isNull, reason: '后台没下成，还没有候选');
    EduSchoolEntry? picked;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Builder(builder: (context) => Scaffold(body: Center(child: TextButton(onPressed: () async => picked = await pickSchool(context, harness.schools), child: const Text('打开')))))));
    await _tap(tester, '打开');
    await _tap(tester, '示例理工大学');
    expect(find.text('授权说明'), findsOneWidget, reason: '下好成了候选，接着问');
    await _tap(tester, '同意并更新');
    expect(picked?.profile.id, '$_zf:tech');
    expect(harness.plugins.byId(_zf)!.package.manifest.version.toString(), '1.4.0');
  });

  // 外部审查 2.3：装好没同意、期间出了新版，候选的「新增」是对空同意集算的；原来按更新写，漏了首次告知、还写继续用没同意过的旧版。
  testWidgets('外部审查 2.3：已装的版本没同意过时，新版本的授权说明按第一次用写（学号和密码交给插件），不写继续用旧版、不标新增', (tester) async {
    _tall(tester);
    final source = _Source(_catalog(1, plugins: [_entry(_zf, _zf130, '1.3.0')]))
      ..files[_file(_zf, '1.3.0')] = _zf130
      ..files[_file(_zf, '1.3.1')] = _zf131;
    final harness = _Harness(source);
    await harness.open(tester);
    await tester.runAsync(() => harness.distribution.install(_zf));
    await harness.publish(tester, _catalog(2, plugins: [_entry(_zf, _zf131, '1.3.1')]));
    expect(harness.distribution.pending(_zf), EduUpdatePending.consent);

    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: EduPluginsPage(plugins: harness.plugins)));
    await tester.pumpAndSettle();
    await _tap(tester, '更新');
    expect(find.text('登录时，学号和密码会交给这个插件，由它发到下面的地址。'), findsOneWidget);
    expect(find.textContaining('新版本要'), findsNothing);
    expect(find.textContaining('不同意就继续用'), findsNothing, reason: '1.3.0 没同意过，谈不上继续用');
    expect(find.text('新增'), findsNothing, reason: '第一次用，全部都是要同意的，不逐条标新增');
    await _tap(tester, '同意并更新');
    expect(find.text('已更新到 1.3.1'), findsOneWidget);
    expect(harness.plugins.consented(harness.plugins.byId(_zf)!), isTrue);
  });

  testWidgets('外部审查 2.3：主版本更新又多要权限、后台已下好候选时，点更新直接看授权说明，只在同意后下载一次', (tester) async {
    _tall(tester);
    final zf200 = _package(_zf, '2.0.0', extra: true);
    final source = _Source(_catalog(1, plugins: [_entry(_zf, _zf130, '1.3.0')]))
      ..files[_file(_zf, '1.3.0')] = _zf130
      ..files[_file(_zf, '2.0.0')] = zf200;
    final harness = _Harness(source);
    await harness.open(tester);
    await harness.installAgreed(tester, _zf);
    await harness.publish(tester, _catalog(2, plugins: [_entry(_zf, zf200, '2.0.0')]));
    expect(harness.distribution.pending(_zf), EduUpdatePending.update);
    final before = source.downloads.length;

    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: EduPluginsPage(plugins: harness.plugins)));
    await tester.pumpAndSettle();
    await _tap(tester, '更新');
    expect(find.text('新版本要多连 1 个地址。'), findsOneWidget);
    expect(source.downloads, hasLength(before), reason: '已有同一摘要的候选，不先下一遍');
    await _tap(tester, '同意并更新');
    expect(find.text('已更新到 2.0.0，需要重新登录'), findsOneWidget);
    expect(source.downloads, hasLength(before + 1));
  });

  // 新页面在 360dp 大字号、宋体加粗体文本与 411dp 标准下不裁字、不剩一行标点、不留孤字（口径同 text_layout_test.dart）。
  for (final (font, width, scale, bold) in [('maple', 360.0, 1.3, false), ('serif', 360.0, 1.3, true), ('maple', 411.0, 1.0, false)]) {
    testWidgets('排版：$font ${width.toInt()}dp ×$scale${bold ? ' 粗体文本' : ''}：选择学校三组、授权说明、插件中心、详情的新版本、账号页适配与换适配', (tester) async {
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = Size(width * 3, 1800 * 3);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      if (bold) tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(boldText: true);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      addTearDown(tester.view.reset);
      await loadCampusFonts(tester);
      final family = font == 'serif' ? fontPacks['serif']!.family : 'Maple Mono NF CN';
      final source = _pickerSource()..files[_file(_zf, '1.4.0')] = _zf140;
      final harness = _Harness(source);
      await harness.open(tester);
      List<String> problems() => [for (final issue in scanTexts(tester)) if (issue.kind != 'truncate') '$issue'];
      Future<void> page(Widget home) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(MaterialApp(theme: campusTheme(fontFamily: family), home: home));
        await tester.pumpAndSettle();
      }

      await page(SchoolPickerPage(schools: harness.schools));
      expect(problems(), isEmpty, reason: '选择学校');
      await _tap(tester, '示例师范大学');
      expect(problems(), isEmpty, reason: '授权说明');
      await _tap(tester, '同意并继续');

      await harness.publish(tester, _catalog(2, plugins: [_entry(_zf, _zf140, '1.4.0')], schools: [_school(_normal, '示例师范大学', _zf, 'https://jw.normal.example')]));
      await page(EduPluginsPage(plugins: harness.plugins));
      expect(problems(), isEmpty, reason: '插件中心');
      await _tap(tester, '更新');
      expect(problems(), isEmpty, reason: '权限变多的授权说明');
      await page(EduPluginDetailPage(plugins: harness.plugins, id: _zf));
      expect(problems(), isEmpty, reason: '详情的新版本');

      final custom = SchoolProfile(id: customSchoolId('builtin.kingo', 'https://jw.normal.example'), name: '示例师范大学', adapterId: 'builtin.kingo', origin: 'https://jw.normal.example');
      await tester.runAsync(() => harness.schools.addCustom(custom.adapterId, custom.name, custom.origin));
      final accounts = _Accounts(binding: const AccountAdapterBinding(schoolId: _normal, adapterId: _zf, adapterVersion: '1.3.0'), school: harness.schools.byId(_normal)!.profile);
      final session = AppSession(accounts);
      await session.restore();
      addTearDown(session.dispose);
      await page(AccountPage(session: session, name: '同学甲', schools: harness.schools));
      expect(problems(), isEmpty, reason: '教务账号页的适配');
      await _tap(tester, '换一个适配');
      expect(problems(), isEmpty, reason: '换一个适配');
    });
  }
}
