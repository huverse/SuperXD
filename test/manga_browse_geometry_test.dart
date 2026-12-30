import 'dart:async';

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_brand_icons.dart';
import 'package:superxd/toolbox/manga/manga_browse_view.dart';
import 'package:superxd/toolbox/manga/manga_catalog.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_plugin_icon.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

import 'form_layout_support.dart';
import 'manga_ui_support.dart';
import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

MangaInstalledPluginSummary _plugin(
  String id,
  String name, {
  bool latest = false,
  bool routes = false,
  bool hasLabel = false,
  bool pending = false,
  bool enabled = true,
  String language = 'zh',
}) {
  MangaPluginManifest manifest(int version) => MangaPluginManifest.decode({
    'id': 'fixture.$id', 'name': name, 'apiVersion': 1, 'version': '$version.0.0', 'license': 'MIT',
    'network': [
      for (final host in ['books', if (version > 1) 'extra'])
        {'origin': 'https://$host.example.org', 'pathPrefix': '/', 'methods': ['GET'], 'purpose': 'metadata'},
    ],
    'sources': [
      {
        'stableId': 'catalog', 'name': name, 'language': language, 'rating': 'everyone',
        'capabilities': ['popular', if (latest) 'latest'],
        if (routes)
          'preferences': [
            {'id': 'line', 'type': 'choice', 'label': '线路', 'options': ['primary', 'backup']},
            if (hasLabel) {'id': 'label', 'type': 'text', 'label': '备注'},
          ],
      },
    ],
  });
  final current = manifest(1);
  final next = pending ? manifest(2) : null;
  return MangaInstalledPluginSummary(
    manifest: current, repoId: 'fixture', enabled: enabled,
    pendingUpgrade: next, pendingExpandedScope: next?.scope.difference(current.scope),
  );
}

const _annotatedName = '合成图源目录（JSON 扩展源）';
const _longName = '需要额外验证的超长中文图源标题';
final _annotated = _plugin('annotated', _annotatedName, enabled: false, language: 'all');
final _pinned = _plugin('first', '动漫屋', latest: true, routes: true);
final _plain = _plugin('plain', '咚漫漫画');
final _saved = _plugin('saved', '读漫屋', language: 'all');
final _verify = _plugin('verify', _longName, latest: true);
String _id(MangaInstalledPluginSummary plugin) => plugin.manifest.sources.single.instanceId;

MangaSourceHealthSummary _available(MangaInstalledPluginSummary plugin) => MangaSourceHealthSummary(
  instanceId: _id(plugin), sourceName: plugin.manifest.name, health: MangaRouteHealth.available,
  bestRttMs: 142, availableRoutes: 1, totalRoutes: 2, summary: '', checkedAt: DateTime.utc(2026, 12, 22),
);

class _Workspace extends Fake implements MangaWorkspacePort {
  _Workspace(this.plugins, {this.upgrades = false});

  final List<MangaInstalledPluginSummary> plugins;
  final bool upgrades;
  final wait = Completer<void>();
  final writes = <String>[];
  final pinWrites = <String>[];
  final recent = <String>[];
  final catalogs = <(String, bool)>[];
  final routes = <String, String>{};
  final edits = <Map<String, String>>[];
  final saved = {_id(_saved)};
  Completer<void>? sessionPause;
  StreamController<MangaSourceHealthSummary>? probes;
  bool failSession = false;
  bool failLoad = false;
  int checks = 0;
  int savedReads = 0;
  final pinned = {_id(_pinned)};

  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() async => plugins;
  @override
  Future<List<MangaSourceDescriptor>> allSources() async => const [];
  @override
  Future<List<MangaExtensionRepoSummary>> extensionRepos() async => [
    if (upgrades)
      MangaExtensionRepoSummary(
        id: 'fixture',
        url: Uri.parse('https://books.example.org/catalog.json'),
        plugins: [
          for (final plugin in plugins)
            MangaCatalogPlugin(
              id: plugin.id, name: plugin.manifest.name, version: const MangaPluginVersion(2, 0, 0),
              url: Uri.parse('https://books.example.org/${plugin.id}.sxdmanga'), sha256: '0' * 64, size: 100,
            ),
        ],
      ),
  ];
  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() async => failLoad ? throw StateError('读取失败') : const [
    MangaRemoteServerSummary(instanceId: 'server', kind: MangaRemoteKind.opds, displayName: '家中书库'),
  ];
  @override
  Future<MangaModuleOverview> overview() async => MangaModuleOverview(pinnedSourceIds: {...pinned});
  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings();
  @override
  Future<MangaUpdatePreferences> updatePreferences() async => const MangaUpdatePreferences();
  @override
  Future<bool> hasSourceSession(String sourceId) async {
    if (!saved.contains(sourceId)) return false;
    savedReads++;
    if (sessionPause case final pause?) await pause.future;
    if (failSession) throw StateError('合成会话读取失败');
    return true;
  }

  @override
  Stream<MangaSourceHealthSummary> probeEnabledSources({Future<void>? cancel}) {
    checks++;
    return probes?.stream ?? Stream.value(_available(_pinned));
  }

  @override
  Future<MangaSourceRoutes> sourceRoutes(String instanceId) async {
    final manifest = plugins.firstWhere((plugin) => _id(plugin) == instanceId).manifest;
    final source = manifest.sources.single;
    return MangaSourceRoutes(source: source, groups: mangaSourceRouteChoices(manifest, source),
        values: await sourcePreferences(instanceId), version: manifest.version);
  }

  @override
  Future<void> touchSource(String instanceId) async {
    recent.add(instanceId);
  }

  @override
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    bool readOnlyReplay = false,
    Future<void>? cancel,
  }) async {
    catalogs.add((instanceId, latest));
    return const MangaRemoteCatalogPage(items: []);
  }

  @override
  Future<Map<String, String>> sourcePreferences(String instanceId) async => {'line': routes[instanceId] ?? 'primary'};

  @override
  Future<void> saveSourcePreferences(
    String instanceId,
    Map<String, String> values, {
    MangaPluginVersion? expectedVersion,
  }) async {
    edits.add(values);
    if (values['line'] case final line?) routes[instanceId] = line;
  }

  @override
  Future<void> setSourcePinned(String instanceId, bool value) async {
    pinWrites.add(instanceId);
    await wait.future;
    if (value) {
      pinned.add(instanceId);
    } else {
      pinned.remove(instanceId);
    }
  }

  Future<void> _write(String id) async {
    writes.add(id);
    if (writes.length == 2) await wait.future;
  }

  @override
  Future<void> setPluginEnabled(String pluginId, bool enabled, {MangaPluginVersion? expectedVersion}) => _write(pluginId);
  @override
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion}) => _write(pluginId);
  @override
  Future<void> close() async {}
}

class _HubWorkspace extends _Workspace implements MangaEndpointPort {
  _HubWorkspace(super.plugins);

  @override
  final EndpointRouteHub endpointRoutes = EndpointRouteHub();

  EndpointRouteKey key(String id) => EndpointRouteKey(
    scope: EndpointScope.mangaSource, serviceId: id, operation: 'metadata', protocol: 'https',
    groupId: 'entry', candidateId: 'entry', networkGeneration: endpointRoutes.networkGeneration,
  );

  @override
  List<EndpointGroupSnapshot> routeSnapshots(String instanceId) => [
    endpointRoutes.snapshot(key(instanceId), currentCandidateId: 'entry', label: '主站',
        declared: const [('entry', '主站', 'books.example.org')]),
  ];

  @override
  Future<void> close() async => endpointRoutes.dispose();
}

Finder _row(String id) => find.byKey(ValueKey(id));
Finder _in(String id, Finder target) => find.descendant(of: _row(id), matching: target);
Finder _menu(String id) => _in(id, find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '图源操作'));
Finder _ink(Finder label) => find.ancestor(of: label, matching: find.byType(InkWell)).first;
Finder _button(Finder label) => find.ancestor(of: label, matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));
Finder _icon(IconData icon) => find.byWidgetPredicate((w) => w is CampusIcon && w.icon == icon);

Future<void> _tap(WidgetTester tester, Finder target) async {
  if (target.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
  }
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _health(WidgetTester tester) async {
  await _tap(tester, find.byTooltip('图源体检'));
  expect(find.text('142ms'), findsOneWidget);
  hideCampusToast();
  await tester.pumpAndSettle();
}

// 同一测试进程共享字体注册表，整组只加载一次项目字体。
bool _fontsLoaded = false;

Future<MangaService> _open(
  WidgetTester tester,
  _Workspace workspace, {
  Size size = const Size(360, 840),
  double scale = 1,
  bool extensions = false,
  bool incognito = false,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  if (!_fontsLoaded) {
    await loadCampusFonts(tester);
    _fontsLoaded = true;
  }
  final service = MangaService(workspace: workspace, publisher: FakePublisher())
    ..setNeedsVerification(_id(_verify), true);
  final controller = ScrollController();
  addTearDown(controller.dispose);
  addTearDown(service.close);
  final page = GlobalKey<MangaBrowseViewState>();
  await tester.pumpWidget(MaterialApp(
    theme: campusTheme(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: MangaBrowseView(
      key: page,
      runtime: MangaTestRuntime(service),
      service: service,
      controller: controller,
      active: true,
      incognito: incognito,
      onBack: () => page.currentState!.closeSelection(),
    ),
  ));
  await tester.pumpAndSettle();
  if (extensions) await _tap(tester, find.text('扩展'));
  return service;
}

void _touch(WidgetTester tester, Finder target) {
  final rect = tester.getRect(target);
  expect(rect.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension - precisionErrorTolerance), reason: '$target 触区 $rect');
  // 四边各内收 1dp，核对命中路径里的轻点手势。子按钮旁的整行也能点，只命中外层不算。
  final detector = find.descendant(of: target, matching: find.byType(GestureDetector)).first;
  expect(tester.widget<GestureDetector>(detector).onTap, isNotNull, reason: '$target');
  final handler = tester.renderObject(detector);
  final edge = rect.deflate(1);
  for (final point in [edge.centerLeft, edge.centerRight, edge.topCenter, edge.bottomCenter]) {
    final path = tester.hitTestOnBinding(point).path;
    expect(path.any((hit) => hit.target == handler), isTrue, reason: '$target 触区 $rect 未命中 $point');
  }
}

void _fit(WidgetTester tester) {
  expect(tester.takeException(), isNull);
  final issues = scanTexts(tester);
  expect(issues.where((e) => e.kind.contains('clip') || e.kind == 'truncate'), isEmpty);
  expect(issues.where((e) => e.kind == 'orphan' && _annotatedName.contains(e.text)), isEmpty);
}

void _fourTargets(WidgetTester tester, String id, String name) {
  final title = _in(id, find.text(name));
  final catalog = _ink(title);
  final pill = _in(id, find.byType(EndpointHealthPill));
  final latest = _ink(_in(id, find.text('最新')));
  final menu = _menu(id);
  final row = tester.getRect(catalog);
  // 目录占据图标、标题和其余空白。取贯穿行高的图标区，另验标题点按与三个子按钮的实际命中路径。
  final catalogArea = Rect.fromLTRB(row.left, row.top, tester.getTopLeft(title).dx, row.bottom);
  final targets = {catalog: catalogArea, for (final button in [pill, latest, menu]) button: tester.getRect(button)};
  final handlers = <Finder, RenderObject>{};
  for (final target in targets.keys) {
    final detector = find.descendant(of: target, matching: find.byType(GestureDetector)).first;
    expect(tester.widget<GestureDetector>(detector).onTap, isNotNull, reason: '$target');
    handlers[target] = tester.renderObject(detector);
  }
  for (final MapEntry(key: target, value: rect) in targets.entries) {
    expect(rect.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension - precisionErrorTolerance), reason: '$target $rect');
    for (final other in targets.keys.where((other) => other != target)) {
      expect(rect.overlaps(targets[other]!), isFalse, reason: '$target $rect 与 $other ${targets[other]}');
    }
    final inner = rect.deflate(1);
    for (final point in [inner.center, inner.centerLeft, inner.centerRight, inner.topCenter, inner.bottomCenter,
        if (target == catalog) tester.getCenter(title)]) {
      final hit = tester.hitTestOnBinding(point).path.firstWhere((hit) => handlers.containsValue(hit.target));
      expect(hit.target, handlers[target], reason: '$target 未独立命中 $point');
    }
  }
}

// 横屏和大字号下列表是懒加载的。逐屏检查，不能只测首屏几个可见元素。
Future<void> _scan(WidgetTester tester, String key, List<String> rows) async {
  final list = find.byKey(PageStorageKey(key));
  final position = tester.widget<CustomScrollView>(list).controller!.position;
  final unseen = rows.toSet();
  for (var step = 0; step < 30; step++) {
    _fit(tester);
    for (final id in unseen.toList()) {
      final row = _row(id);
      if (row.hitTestable().evaluate().isEmpty) continue;
      // 首尾可能只露出半行，先滚到行内操作的四边都可测，量完后恢复逐屏扫描位置。
      final offset = position.pixels;
      final viewport = tester.getRect(list);
      final bounds = tester.getRect(row);
      if (bounds.top < viewport.top || bounds.bottom > viewport.bottom) {
        await position.ensureVisible(tester.renderObject(row), alignment: .5);
        await tester.pumpAndSettle();
      }
      _touch(tester, _in(id, find.byType(InkWell)).first);
      if (key == 'manga-sources') {
        _touch(tester, _menu(id));
        final latest = _in(id, find.text('最新'));
        if (latest.evaluate().isNotEmpty) _touch(tester, _ink(latest));
      } else if (find.byType(Checkbox).evaluate().isNotEmpty) {
        _touch(tester, _in(id, find.byType(Checkbox)));
      }
      if (position.pixels != offset) {
        position.jumpTo(offset);
        await tester.pumpAndSettle();
      }
      unseen.remove(id);
    }
    if (position.extentAfter <= .5) break;
    position.jumpTo((position.pixels + position.viewportDimension * .7).clamp(0.0, position.maxScrollExtent));
    await tester.pumpAndSettle();
  }
  expect(unseen, isEmpty, reason: '未实际测到的列表项');
  position.jumpTo(0);
  await tester.pumpAndSettle();
}

Future<void> _oneToolRow(WidgetTester tester) async {
  final search = tester.getRect(find.byType(CampusSearchField));
  final menu = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '批量操作');
  _touch(tester, menu);
  final tools = tester.getRect(menu);
  final languages = find.byKey(const PageStorageKey('manga-extension-languages'));
  expect(tester.widget<SingleChildScrollView>(languages).scrollDirection, Axis.horizontal);
  expect(find.byType(MangaTabs), findsOneWidget);
  expect(find.descendant(of: find.byType(MangaExtensionsPage), matching: find.byType(MangaTabs)), findsNothing);
  final chips = find.descendant(of: languages, matching: find.byType(CampusGlassChip));
  expectChipLabelsUnclipped(tester, '扩展语言', scope: languages);
  expect(tester.widgetList<CampusGlassChip>(chips).map((c) => c.label), ['全部', '多语言', '中文']);
  final strip = tester.getRect(languages);
  for (final chip in tester.widgetList<CampusGlassChip>(chips).toList()) {
    final target = find.byWidget(chip);
    final position = Scrollable.of(tester.element(target), axis: Axis.horizontal).position;
    if (tester.getRect(target).right > strip.right) {
      await position.ensureVisible(tester.renderObject(target), alignment: .5);
      await tester.pumpAndSettle();
    }
    _touch(tester, target);
    expect(tester.getCenter(target).dy, closeTo(tools.center.dy, 1));
    if (position.pixels != 0) {
      position.jumpTo(0);
      await tester.pumpAndSettle();
    }
  }
  expect(strip.right, lessThanOrEqualTo(tools.left + 1));
  expect(strip.top, closeTo(search.bottom + CampusGap.small, 1));
  expect(tester.getTopLeft(find.text('已安装')).dy, closeTo(strip.bottom + CampusGap.medium, 1));
  expect(find.textContaining('全部更新'), findsNothing);
  expect(find.text('批量选择'), findsNothing);
}

void main() {
  for (final size in [
    for (final width in [320.0, 360.0, 390.0, 411.0, 600.0, 720.0]) Size(width, 900),
    const Size(730, 360),
  ]) {
    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('图源与扩展 ${size.width}×${size.height} @$scale 无裁切，语言和批量同排，触区至少 48dp', (tester) async {
        final plugins = [_annotated, _pinned, _plain, _saved, _verify];
        await _open(tester, _Workspace(plugins), size: size, scale: scale);
        for (final label in ['图源', '扩展', '迁移']) {
          _touch(tester, _ink(find.text(label)));
        }
        for (final button in tester.widgetList<CampusGlassCircleButton>(find.byType(CampusGlassCircleButton))) {
          _touch(tester, find.byWidget(button));
        }
        await _health(tester);
        await _scan(tester, 'manga-sources', ['local', 'server', _id(_pinned), _id(_plain), _id(_saved), _id(_verify)]);
        await _tap(tester, find.text('扩展'));
        await _oneToolRow(tester);
        if (size.width == 320 && scale == 2) {
          final strip = find.byKey(const PageStorageKey('manga-extension-languages'));
          final menu = find.byTooltip('批量操作');
          final edge = tester.getCenter(menu);
          final chinese = find.descendant(of: strip, matching: find.text('中文'));
          final x = tester.getCenter(chinese).dx;
          await tester.drag(strip, const Offset(-180, 0));
          await tester.pumpAndSettle();
          expect(tester.getCenter(chinese).dx, lessThan(x));
          expect(chinese.hitTestable(), findsOneWidget);
          expect(tester.getCenter(menu), edge);
          expect(tester.widget<MangaTabs>(find.byType(MangaTabs)).selected, 1);
        }
        final ids = [for (final plugin in plugins) plugin.id];
        await _scan(tester, 'manga-extensions', ids);
        await _tap(tester, find.byTooltip('批量操作'));
        await _tap(tester, find.text('批量选择'));
        expect(find.text('已选 0 项'), findsOneWidget);
        for (final label in ['启用 (0)', '停用 (0)']) {
          final button = _button(find.text(label));
          expect(tester.widget<ButtonStyleButton>(button).onPressed, isNull);
          expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension));
        }
        for (final label in ['全选', '反选']) {
          _touch(tester, find.byWidgetPredicate((w) => w is CampusGlassCircleButton && w.label == label));
        }
        _touch(tester, find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '关闭'));
        await _tap(tester, find.byTooltip('全选'));
        for (final label in ['启用 (1)', '停用 (4)']) {
          _touch(tester, _button(find.text(label)));
        }
        await _tap(tester, find.byTooltip('取消全选'));
        await _scan(tester, 'manga-extensions', ids);
      });
    }
  }

  testWidgets('320dp 双倍字号下清空搜索触区至少 48dp 且四边可点，点左缘清空并恢复列表', (tester) async {
    await _open(tester, _Workspace([_pinned, _plain]), extensions: true, size: const Size(320, 900), scale: 2);
    final field = find.byType(CampusSearchField);
    final input = find.descendant(of: field, matching: find.byType(TextField));
    expect(tester.widget<TextField>(input).enableIMEPersonalizedLearning, isTrue);
    await tester.enterText(input, _plain.manifest.name);
    await tester.pumpAndSettle();
    expect(_row(_pinned.id), findsNothing);
    final clear = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '清空搜索');
    _touch(tester, clear);
    await tester.tapAt(tester.getRect(clear).deflate(1).centerLeft);
    await tester.pumpAndSettle();
    expect(tester.widget<CampusSearchField>(field).controller.text, isEmpty);
    expect(clear, findsNothing);
    expect(_row(_pinned.id), findsOneWidget);
  });

  for (final (width, scale) in [(360.0, 1.0), (411.0, 1.3), (720.0, 2.0)]) {
    testWidgets('普通两行图源同高，图标和菜单居中，忙碌槽不跳动 $width @$scale', (tester) async {
      final workspace = _Workspace([_pinned, _plain, _saved]);
      await _open(tester, workspace, size: Size(width, 1000), scale: scale);
      final pinned = _id(_pinned);
      final plain = _id(_plain);
      final latest = _in(pinned, find.text('最新'));
      expect(latest, findsOneWidget);
      expect(_in(plain, find.text('最新')), findsNothing);
      expect(_button(latest), findsNothing);
      final latestIcon = find.descendant(of: _ink(latest), matching: _icon(CampusIcons.today));
      expect(tester.widget<CampusIcon>(latestIcon).size, 16);
      _touch(tester, _ink(latest));
      expect(_in(_id(_saved), find.bySemanticsLabel('已保存会话')), findsOneWidget);
      expect(tester.widget<CampusIcon>(_in(_id(_saved), _icon(CampusIcons.key))).size, 16);
      expect(find.text('已置顶'), findsOneWidget);
      Rect bounds(String id) => tester.getRect(_in(id, find.byType(InkWell)).first);
      final initial = bounds(pinned);
      await _health(tester);
      expect(bounds(pinned), initial);
      final pill = _in(pinned, find.byType(EndpointHealthPill));
      final rect = tester.getRect(pill);
      _touch(tester, pill);
      _fourTargets(tester, pinned, _pinned.manifest.name);
      expect(rect.bottom, closeTo(initial.bottom, .01));
      for (final target in [_ink(latest), _menu(pinned), _in(pinned, find.text(_pinned.manifest.name))]) {
        expect(rect.overlaps(tester.getRect(target)), isFalse);
      }
      expect(tester.getSemantics(pill).label, contains('142毫秒，查看线路与测速'));
      await _tap(tester, pill);
      final panel = find.byType(EndpointRouteSheet);
      expect(panel, findsOneWidget);
      expect(find.descendant(of: panel, matching: find.textContaining('142ms', findRichText: true)), findsWidgets);
      expect(workspace.checks, 1);
      expect(workspace.catalogs, isEmpty);
      expect(workspace.recent, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      final ordinary = bounds(plain);
      expect(ordinary.height, (28 + scale * 44).ceilToDouble());
      final glyphs = {
        'local': _icon(CampusIcons.folder),
        'server': find.byType(MangaServerBrandIcon),
        for (final plugin in workspace.plugins) _id(plugin): find.byType(MangaPluginIcon),
      };
      final heights = <double>[], edges = <double>[];
      for (final entry in glyphs.entries) {
        final id = entry.key;
        final icon = tester.getRect(_in(id, entry.value));
        final dots = tester.getRect(_in(id, _icon(CampusIcons.manage)));
        expect(icon.center.dy, closeTo(dots.center.dy, 1), reason: id);
        expect(icon.center.dy, closeTo(bounds(id).center.dy, 1), reason: id);
        heights.add(bounds(id).height);
        edges.add(dots.right);
      }
      for (final measures in [heights, edges]) {
        measures.sort();
        expect(measures.last - measures.first, lessThanOrEqualTo(1), reason: '$measures');
      }

      await _tap(tester, _menu(plain));
      expect(find.text('线路与测速'), findsOneWidget);
      expect(find.text('置顶'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      final before = bounds(pinned);
      final slot = tester.getRect(_menu(pinned));
      final latestBefore = tester.getRect(_ink(latest));
      await _tap(tester, _menu(pinned));
      expect(find.text('线路与测速'), findsOneWidget);
      expect(find.text('取消置顶'), findsOneWidget);
      await tester.tap(find.text('取消置顶'));
      await tester.until(() => workspace.pinWrites.isNotEmpty && find.text('取消置顶').evaluate().isEmpty, '等待菜单退场');
      expect(workspace.pinWrites, [pinned]);
      final loader = _in(pinned, find.byType(CampusLoader));
      expect(tester.getCenter(loader).dy, closeTo(slot.center.dy, 1));
      expect(tester.widget<IconButton>(_menu(pinned)).onPressed, isNull);
      for (final (old, current) in [
        (before, bounds(pinned)),
        (slot, tester.getRect(_menu(pinned))),
        (latestBefore, tester.getRect(_ink(latest))),
      ]) {
        expect(current.width, closeTo(old.width, 1));
        expect(current.height, closeTo(old.height, 1));
        expect(current.right, closeTo(old.right, 1));
      }
      workspace.wait.complete();
      await tester.pumpAndSettle();
      expect(loader, findsNothing);
      expect(find.text('已置顶'), findsNothing);
      expect(bounds(pinned).size, before.size);
    });
  }

  testWidgets('360dp 1.3× 已保存会话长标题经 Hub 首测、重测到联网受限，四触区独立且行高变化为零', (tester) async {
    const title = '有点长的图源标题';
    final source = _plugin('long', title, latest: true);
    final id = _id(source);
    final workspace = _HubWorkspace([source, _plain])
      ..saved.add(id)
      ..pinned.addAll([id, _id(_plain)]);
    await _open(tester, workspace, scale: 1.3);
    final hub = workspace.endpointRoutes;
    final pill = _in(id, find.byType(EndpointHealthPill));
    final latest = _ink(_in(id, find.text('最新')));
    final initial = tester.getRect(_row(id));
    final next = tester.getTopLeft(_row(_id(_plain)));
    final latestRect = tester.getRect(latest);
    expect(pill, findsNothing);
    expect(hub.snapshot(workspace.key(id)).candidates, isEmpty);
    void stable(String label, {bool probing = false}) {
      expect(_in(id, find.text(label)), findsOneWidget);
      expect(_in(id, find.bySemanticsLabel('已保存会话')), findsOneWidget);
      expect(tester.widget<EndpointHealthPill>(pill).snapshot.isProbing, probing);
      expect(tester.getRect(_row(id)), initial, reason: label);
      expect(tester.getTopLeft(_row(_id(_plain))), next, reason: label);
      expect(tester.getRect(latest), latestRect, reason: label);
      _fourTargets(tester, id, title);
      _fit(tester);
    }

    for (final (during, observation, after) in [
      ('测速中', const EndpointObservation(rttMs: 142, evidence: EndpointEvidenceLevel.protocolValid), '142ms'),
      ('142ms', const EndpointObservation(failureClass: EndpointFailureClass.policyDenied), '联网受限'),
      ('联网受限', const EndpointObservation(failureClass: EndpointFailureClass.challengeRequired), '需验证'),
      ('需验证', const EndpointObservation(failureClass: EndpointFailureClass.corruptContent), '校验失败'),
      ('校验失败', const EndpointObservation(rttMs: 5120, evidence: EndpointEvidenceLevel.connectivity), '5120ms'),
    ]) {
      final pending = Completer<EndpointObservation>();
      final reading = hub.probe(workspace.key(id), host: 'books.example.org', budget: const Duration(seconds: 6),
          run: (_, _) => pending.future);
      await tester.until(() => _in(id, find.byType(CampusLoader)).evaluate().isNotEmpty, '等待 Hub 探测快照上屏');
      stable(during, probing: true);
      await tester.pump(const Duration(milliseconds: 200));
      stable(during, probing: true);
      pending.complete(observation);
      await reading;
      await tester.pumpAndSettle();
      stable(after);
    }
  });

  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('360dp @$scale 需验证且会话读取失败时，测速前后两项提示与读数不重叠，行高不变', (tester) async {
      final id = _id(_verify);
      final workspace = _HubWorkspace([_verify, _plain])
        ..saved.add(id)
        ..failSession = true
        ..pinned.addAll([id, _id(_plain)]);
      await _open(tester, workspace, scale: scale);
      final initial = tester.getRect(_row(id));
      final next = tester.getTopLeft(_row(_id(_plain)));
      final verification = _in(id, find.text('需要网页验证'));
      final failed = _in(id, find.text('会话读取失败'));
      final pill = _in(id, find.byType(EndpointHealthPill));
      expect(verification, findsOneWidget);
      expect(failed, findsOneWidget);
      expect(pill, findsNothing);
      for (final (failure, label) in [
        (EndpointFailureClass.none, '142ms'),
        (EndpointFailureClass.policyDenied, '联网受限'),
      ]) {
        workspace.endpointRoutes.record(workspace.key(id), rttMs: 142, failureClass: failure);
        await tester.pumpAndSettle();
        expect(_in(id, find.text(label)), findsOneWidget);
        expect(tester.getRect(_row(id)), initial, reason: label);
        expect(tester.getTopLeft(_row(_id(_plain))), next, reason: label);
        expect(tester.getRect(verification).overlaps(tester.getRect(failed)), isFalse);
        for (final message in [verification, failed]) {
          expect(tester.getRect(message).overlaps(tester.getRect(pill)), isFalse);
        }
        _fit(tester);
      }
    });
  }

  for (final scale in [1.0, 1.3]) {
    testWidgets('360dp @$scale 长状态先舍语言，再收起最新，最后折行且预留高度', (tester) async {
      final id = _id(_pinned);
      final workspace = _Workspace([_pinned])..saved.add(id)..failSession = true;
      await _open(tester, workspace, scale: scale);
      final height = tester.getSize(_row(id)).height;
      await _health(tester);
      expect(tester.getSize(_row(id)).height, height);
      expect(_in(id, find.text('中文')), findsNothing);
      expect(_in(id, find.text('最新')), findsNothing);
      final failed = tester.getCenter(_in(id, find.text('会话读取失败')));
      final latency = tester.getCenter(_in(id, find.text('142ms')));
      expect(latency.dy, scale == 1 ? closeTo(failed.dy, 1) : greaterThan(failed.dy + 20));
      await _tap(tester, _menu(id));
      expect(find.text('最新'), findsOneWidget);
    });
  }

  testWidgets('360dp 1.3× 仅舍语言，体检逐条计数，停止保留结果', (tester) async {
    final workspace = _Workspace([_pinned, _plain]);
    final probes = workspace.probes = StreamController<MangaSourceHealthSummary>.broadcast();
    await _open(tester, workspace, scale: 1.3);
    final id = _id(_pinned);
    expect(_in(id, find.text('中文')), findsOneWidget);
    await tester.tap(find.byTooltip('图源体检'));
    await tester.pump();
    probes.add(_available(_pinned));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('体检中 1/3'), findsOneWidget);
    expect(_in(id, find.text('中文')), findsNothing);
    expect(_in(id, find.text('最新')), findsOneWidget);
    _fourTargets(tester, id, _pinned.manifest.name);
    expect(tester.getSize(_in(id, find.byType(InkWell)).first).height, 86);
    await tester.tap(find.text('停止'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已停止，完成 1/3'), findsOneWidget);
    expect(_in(id, find.text('142ms')), findsOneWidget);
    await probes.close();
  });

  testWidgets('没有图源可安装扩展，回读失败保留旧列表和重试按钮', (tester) async {
    final workspace = _Workspace([]);
    final service = await _open(tester, workspace);
    expect(find.text('安装扩展'), findsOneWidget);
    workspace.failLoad = true;
    service.refreshExtensions();
    await tester.pumpAndSettle();
    expect(find.text('安装扩展'), findsOneWidget);
    expect(find.byType(MangaRefreshBanner), findsOneWidget);
    workspace.failLoad = false;
    await _tap(tester, find.text('重试'));
    expect(find.byType(MangaRefreshBanner), findsNothing);
    await _tap(tester, find.text('安装扩展'));
    expect(find.byType(MangaExtensionsPage), findsOneWidget);
  });

  testWidgets('320dp 双倍字号下标题和验证提示折行，最新收进菜单且验证源无此捷径', (tester) async {
    final workspace = _Workspace([_pinned, _verify]);
    await _open(tester, workspace, size: const Size(320, 1000), scale: 2);
    final id = _id(_verify);
    final title = _in(id, find.text(_longName));
    final verify = _in(id, find.text('需要网页验证'));
    for (final text in [title, verify]) {
      await tester.ensureVisible(text);
      await tester.pumpAndSettle();
      final paragraph = tester.renderObject<RenderParagraph>(text);
      final length = paragraph.text.toPlainText().length;
      final boxes = paragraph.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: length));
      expect(boxes.map((box) => box.top).toSet().length, greaterThan(1));
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(boxes.last.bottom, lessThanOrEqualTo(paragraph.size.height + 1));
      _fit(tester);
    }
    expect(find.text('最新'), findsNothing);
    await _tap(tester, _menu(id));
    expect(find.text('最新'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final menu = _menu(_id(_pinned));
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await _tap(tester, menu);
    expect(find.text('最新').hitTestable(), findsOneWidget);
    _touch(tester, _ink(find.text('最新')));
    await _tap(tester, find.text('最新'));
    expect(find.bySubtype<MangaCatalogView>(), findsOneWidget);
    expect(workspace.catalogs, [(_id(_pinned), true)]);
    expect(workspace.recent, [_id(_pinned)]);
  });

  for (final state in ['锁定期间', '重新解锁后', '扩展批末修订变化后']) {
    for (final action in ['取消置顶', '最新']) {
      testWidgets('iOS 图源菜单在$state迟到的「$action」不写置顶、不开目录、不记最近使用', (tester) async {
        final workspace = _Workspace([_pinned, _plain]);
        final service = await _open(tester, workspace, size: const Size(320, 1000), scale: 2);
        final owner = Object();
        service.mangaPinEnabled = true;
        service.reportAccess(owner, unlocked: true);
        final revision = service.extensionRevision;
        final lock = service.lockRevision;
        final batch = state == '扩展批末修订变化后'
            ? service.setExtensionsEnabled([_plain, _pinned], enabled: false)
            : null;
        await tester.pump();
        if (batch != null) expect(service.extensionToggles.value?.done, 1);

        const channel = MethodChannel('superxd/native_ui');
        final messenger = tester.binding.defaultBinaryMessenger;
        final response = Completer<int>();
        final labels = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'menu') return null;
          for (final item in call.arguments['items'] as List) {
            labels.add(item['title'] as String);
          }
          return response.future;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await _tap(tester, _menu(_id(_pinned)));
        expect(labels, containsAll(['取消置顶', '最新']));
        expect(service.extensionRevision, revision);
        expect(service.lockRevision, lock);
        workspace.wait.complete();
        if (batch != null) {
          await batch;
          expect(service.extensionRevision, revision + 1);
          expect(service.lockRevision, lock);
        } else {
          service.reportAccess(owner, unlocked: false);
          if (state == '重新解锁后') service.reportAccess(owner, unlocked: true);
          expect(service.lockRevision, lock + 1);
          expect(service.extensionRevision, revision);
        }
        await tester.pumpAndSettle();
        expect(service.mangaUnlocked, state != '锁定期间');
        expect(ModalRoute.isCurrentOf(tester.element(find.byType(MangaBrowseView))), isTrue);
        response.complete(labels.indexOf(action));
        await tester.pumpAndSettle();
        expect(workspace.pinWrites, isEmpty);
        expect(workspace.pinned, {_id(_pinned)});
        expect(find.bySubtype<MangaCatalogView>(skipOffstage: false), findsNothing);
        expect(workspace.catalogs, isEmpty);
        expect(workspace.recent, isEmpty);
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
    }
  }

  testWidgets('390dp 重测期间验证、会话、延迟组合行和下一行位置保持稳定', (tester) async {
    final id = _id(_pinned);
    final workspace = _Workspace([_pinned, _plain])
      ..saved.add(id)
      ..pinned.add(_id(_plain));
    final service = await _open(tester, workspace, size: const Size(390, 900));
    service.setNeedsVerification(id, true);
    await _health(tester);
    final height = tester.getSize(_in(id, find.byType(InkWell)).first).height;
    double nextOffset() => tester.getTopLeft(_row(_id(_plain))).dy - tester.getTopLeft(_row(id)).dy;
    final next = nextOffset();
    final session = _in(id, find.bySemanticsLabel('已保存会话'));
    final latency = _in(id, find.text('142ms'));
    expect(height, greaterThan(64));
    expect(tester.getRect(latency).overlaps(tester.getRect(session)), isFalse);
    void stable() {
      expect(_in(id, find.text('需要网页验证')), findsOneWidget);
      expect(session, findsOneWidget);
      expect(latency, findsOneWidget);
      expect(tester.getSize(_in(id, find.byType(InkWell)).first).height, closeTo(height, .01));
      expect(nextOffset(), closeTo(next, .01));
    }

    final probes = workspace.probes = StreamController<MangaSourceHealthSummary>();
    await tester.tap(find.byTooltip('图源体检'));
    await tester.pump();
    expect(find.byTooltip('停止体检'), findsOneWidget);
    stable();
    await tester.pump(const Duration(milliseconds: 200));
    stable();
    probes.add(_available(_pinned));
    await tester.pump(const Duration(milliseconds: 16));
    stable();
    await probes.close();
    await tester.pumpAndSettle();
    expect(find.byTooltip('图源体检'), findsOneWidget);
    stable();
  });

  for (final end in ['正常结束', '手动停止', '切到后台', '锁定再解锁', '扩展修订变化']) {
    testWidgets('重测$end时清除未返回的上轮结果，不接受取消后的回填', (tester) async {
      final workspace = _Workspace([_pinned, _plain]);
      final service = await _open(tester, workspace);
      await _health(tester);
      final probes = workspace.probes = StreamController<MangaSourceHealthSummary>.broadcast();
      await tester.tap(find.byTooltip('图源体检'));
      await tester.pump();
      final old = _in(_id(_pinned), find.text('142ms'));
      final fresh = _in(_id(_plain), find.text('142ms'));
      expect(old, findsOneWidget);
      probes.add(_available(_plain));
      await tester.pump(const Duration(milliseconds: 16));
      expect(fresh, findsOneWidget);
      if (end != '正常结束') {
        if (end == '手动停止') {
          await tester.tap(find.byTooltip('停止体检'));
        } else if (end == '切到后台') {
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        } else if (end == '锁定再解锁') {
          final owner = Object();
          service.mangaPinEnabled = true;
          service.reportAccess(owner, unlocked: true);
          service.reportAccess(owner, unlocked: false);
          service.reportAccess(owner, unlocked: true);
        } else {
          service.refreshExtensions();
        }
        await tester.pump();
        expect(old, findsNothing);
        expect(fresh, end == '扩展修订变化' ? findsNothing : findsOneWidget);
        probes.add(_available(_pinned));
      }
      await probes.close();
      await tester.pumpAndSettle();
      expect(old, findsNothing);
      expect(fresh, end == '扩展修订变化' ? findsNothing : findsOneWidget);
    });
  }

  testWidgets('取消扩展批量菜单后仍保留脚本图源体检结果', (tester) async {
    final workspace = _Workspace([_pinned, _plain]);
    await _open(tester, workspace);
    await _health(tester);
    await _tap(tester, find.text('扩展'));
    await _tap(tester, find.byTooltip('批量操作'));
    expect(find.text('批量选择'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('图源'));
    expect(_in(_id(_pinned), find.text('142ms')), findsOneWidget);
    expect(workspace.writes, isEmpty);
  });

  testWidgets('在扩展详情保存线路后，回图源栏不再显示旧线路的体检结果', (tester) async {
    final workspace = _Workspace([_pinned]);
    await _open(tester, workspace);
    await _health(tester);
    await _tap(tester, find.text('扩展'));
    await _tap(tester, _row(_pinned.id));
    await _tap(tester, find.byTooltip('图源偏好'));
    await _tap(tester, find.text('primary'));
    await _tap(tester, find.text('backup'));
    await _tap(tester, find.text('保存'));
    expect(workspace.routes, {_id(_pinned): 'backup'});
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('图源'));
    expect(_row(_id(_pinned)), findsOneWidget);
    expect(find.text('142ms'), findsNothing);
  });

  testWidgets('偏好表单打开后其他入口已换线，只改备注不会写回旧线路', (tester) async {
    final plugin = _plugin('editing', '编辑图源', routes: true, hasLabel: true);
    final workspace = _Workspace([plugin]);
    await _open(tester, workspace, extensions: true);
    await _tap(tester, _row(plugin.id));
    await _tap(tester, find.byTooltip('图源偏好'));
    expect(find.text('primary'), findsOneWidget);
    workspace.routes[_id(plugin)] = 'backup';
    await tester.enterText(find.byType(TextFormField), '新备注');
    await _tap(tester, find.text('保存'));
    expect(workspace.edits.single, {'label': '新备注'});
    expect(workspace.routes[_id(plugin)], 'backup');
  });

  testWidgets('会话回读仅在等待时沿用已保存状态，失败时菜单只能重读会话', (tester) async {
    final workspace = _Workspace([_saved]);
    final service = await _open(tester, workspace);
    final id = _id(_saved);
    final saved = _in(id, find.bySemanticsLabel('已保存会话'));
    expect(saved, findsOneWidget);
    final pause = workspace.sessionPause = Completer<void>();
    service.refreshExtensions();
    await tester.pumpAndSettle();
    expect(workspace.savedReads, 2);
    expect(saved, findsOneWidget);
    expect(_menu(id).hitTestable(), findsNothing);
    await tester.tapAt(tester.getCenter(_menu(id)));
    await tester.pump();
    expect(find.text('清除验证会话'), findsNothing);
    workspace.failSession = true;
    pause.complete();
    await tester.pumpAndSettle();
    expect(saved, findsNothing);
    expect(_in(id, findDotted('会话读取失败', containing: true)), findsOneWidget);
    await _tap(tester, _menu(id));
    expect(find.text('清除验证会话'), findsNothing);
    final retry = workspace.sessionPause = Completer<void>();
    workspace.failSession = false;
    await tester.tap(find.text('重新读取会话'));
    await tester.until(() => workspace.savedReads == 3 && find.text('重新读取会话').evaluate().isEmpty, '等重读开始并关闭菜单');
    expect(saved, findsNothing);
    expect(_in(id, findDotted('会话读取失败', containing: true)), findsNothing);
    expect(_in(id, find.byType(CampusLoader)), findsOneWidget);
    expect(_menu(id).hitTestable(), findsNothing);
    expect(workspace.savedReads, 3);
    retry.complete();
    await tester.pumpAndSettle();
    expect(saved, findsOneWidget);
    expect(_menu(id).hitTestable(), findsOneWidget);
  });

  testWidgets('移除图源后迟到的会话读取不会在重新添加时恢复旧状态', (tester) async {
    final workspace = _Workspace([_saved, _plain]);
    final service = await _open(tester, workspace);
    final id = _id(_saved);
    final saved = _in(id, find.bySemanticsLabel('已保存会话'));
    expect(saved, findsOneWidget);
    final old = workspace.sessionPause = Completer<void>();
    service.refreshExtensions();
    await tester.pumpAndSettle();
    expect(workspace.savedReads, 2);
    workspace.plugins.remove(_saved);
    service.refreshExtensions();
    await tester.pumpAndSettle();
    expect(_row(id), findsNothing);
    expect(workspace.savedReads, 2, reason: '收起动画期间不应为移除项再次读会话');
    old.complete();
    await tester.pump();
    final fresh = workspace.sessionPause = Completer<void>();
    workspace.plugins.add(_saved);
    service.refreshExtensions();
    await tester.until(() => workspace.savedReads == 3, '等重新添加的图源开始读取会话');
    expect(_row(id), findsOneWidget);
    expect(workspace.savedReads, 3);
    expect(saved, findsNothing);
    fresh.complete();
    await tester.pumpAndSettle();
    expect(saved, findsOneWidget);
  });

  testWidgets('会话读取失败从行菜单重读，原地恢复已保存状态', (tester) async {
    final workspace = _Workspace([_saved])..failSession = true;
    await _open(tester, workspace);
    final id = _id(_saved);
    expect(_in(id, findDotted('会话读取失败', containing: true)), findsOneWidget);
    expect(workspace.savedReads, 1);
    workspace.failSession = false;
    await _tap(tester, _menu(id));
    await _tap(tester, find.text('重新读取会话'));
    expect(workspace.savedReads, 2);
    expect(_in(id, find.bySemanticsLabel('已保存会话')), findsOneWidget);
    expect(find.byType(MangaBrowseView), findsOneWidget);
  });

  testWidgets('只有一项待审更新时仍可从批量操作进入多选并清空', (tester) async {
    final pending = _plugin('review', '待审样本', pending: true);
    await _open(tester, _Workspace([pending]), extensions: true);
    expect(find.text('待审更新'), findsOneWidget);
    expect(find.text('已安装'), findsNothing);
    expect(find.byType(CampusGlassChip), findsNothing);
    final count = tester.getRect(find.text('1 个扩展'));
    final menu = find.byTooltip('批量操作');
    expect(count.center.dy, closeTo(tester.getCenter(menu).dy, 1));
    await _tap(tester, menu);
    expect(find.text('全部停用 (1)'), findsOneWidget);
    await _tap(tester, find.text('批量选择'));
    await _tap(tester, find.byTooltip('全选'));
    expect(find.text('已选 1 项'), findsOneWidget);
    await _tap(tester, find.byTooltip('取消全选'));
    expect(find.text('已选 0 项'), findsOneWidget);
    await _tap(tester, find.byTooltip('关闭'));
    expect(menu, findsOneWidget);
  });

  testWidgets('320dp 带括注副标题的扩展只拆视觉标题，读屏、完整搜索、详情仍用原名，启用无二次确认', (tester) async {
    final workspace = _Workspace([_annotated, _plain]);
    await _open(tester, workspace, extensions: true, size: const Size(320, 800));
    expect(_annotated.manifest.name, _annotatedName);
    final short = _in(_annotated.id, find.text('合成图源目录'));
    final note = _in(_annotated.id, find.text('JSON 扩展源'));
    expect(tester.getTopLeft(note).dy, greaterThanOrEqualTo(tester.getBottomLeft(short).dy));
    _fit(tester);
    final label = tester.getSemantics(short).label;
    expect(label, contains(_annotatedName));
    expect('JSON 扩展源'.allMatches(label), hasLength(1));
    final field = find.descendant(of: find.byType(CampusSearchField), matching: find.byType(TextField));
    await tester.enterText(field, _annotatedName);
    await tester.pumpAndSettle();
    expect(short, findsOneWidget);
    expect(_row(_plain.id), findsNothing);
    await _tap(tester, short);
    final sheet = find.byType(MangaSheet);
    expect(tester.widget<MangaSheet>(sheet).title, _annotatedName);
    expect(find.descendant(of: sheet, matching: find.text(_annotatedName)), findsOneWidget);
    expect(find.text('卸载扩展'), findsOneWidget);
    await _tap(tester, find.text('启用扩展'));
    expect(find.text('启用扩展？'), findsNothing);
    expect(workspace.writes, [_annotated.id]);
  });

  for (final verb in ['启用', '停用', '更新']) {
    testWidgets('#14 批量$verb 处理中是 48dp 只读进度行，读屏播报且不能点按', (tester) async {
      final updating = verb == '更新';
      final workspace = _Workspace([
        _plugin('one', '星海', enabled: verb != '启用'),
        _plugin('two', '绘本', enabled: verb != '启用', language: 'all'),
      ], upgrades: updating);
      await _open(tester, workspace, extensions: true);
      if (!updating) await _tap(tester, find.byTooltip('批量操作'));
      await tester.tap(find.text('全部$verb (2)'));
      final label = '$verb中 1/2';
      final line = find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label);
      await tester.until(() => line.evaluate().isNotEmpty, '等待批操作停在第二项');
      expect(find.byType(CampusGlassDialog), findsNothing);
      expect(tester.getSize(line).height, closeTo(48, .01));
      expect(tester.getSemantics(line), isSemantics(label: label, isLiveRegion: true, isButton: false, hasTapAction: false));
      final text = find.text(label);
      expect(_button(text), findsNothing);
      expect(find.ancestor(of: text, matching: find.byType(InkWell)), findsNothing);
      expect(find.descendant(of: line, matching: find.byType(GestureDetector)), findsNothing);
      expect(find.descendant(of: line, matching: find.byType(MangaProgressRing)), findsOneWidget);
      await tester.tapAt(tester.getCenter(line));
      await tester.pump();
      expect(line, findsOneWidget);
      expect(workspace.writes, ['fixture.one', 'fixture.two']);
      workspace.wait.complete();
      await tester.pumpAndSettle();
      expect(line, findsNothing);
      expect(find.byTooltip('批量操作').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('批量启用多个停用扩展，每项只提交一次且无需额外确认', (tester) async {
    final other = _plugin('another', '星海', enabled: false);
    final workspace = _Workspace([_annotated, other]);
    await _open(tester, workspace, extensions: true, size: const Size(320, 900));
    await _tap(tester, find.byTooltip('批量操作'));
    workspace.wait.complete();
    await _tap(tester, find.text('全部启用 (2)'));
    expect(find.byType(CampusGlassDialog), findsNothing);
    expect(workspace.writes, [_annotated.id, other.id]);
  });

  for (final migration in [false, true]) {
    for (final scale in [1.3, 2.0]) {
      testWidgets('${migration ? "迁移独立扩展页" : "浏览扩展栏"} 320dp @$scale 无痕双位数多选不省略且读屏完整', (tester) async {
        final workspace = _Workspace([for (var i = 1; i <= 10; i++) _plugin('book$i', '书库$i', enabled: false)]);
        final service = await _open(
          tester, workspace,
          size: const Size(320, 900), scale: scale, extensions: !migration, incognito: true,
        );
        if (migration) {
          final browse = tester.element(find.byType(MangaBrowseView));
          unawaited(Navigator.push(browse, CampusPageRoute<void>(
            builder: (_) => MangaMigrationPage(
              detailBuilder: MangaDetailPage.new,
              runtime: MangaTestRuntime(service), service: service, incognito: true,
              book: MangaRecord(id: 1, data: BackupManga(source: MihonSourceId.local, url: 'local', title: '星图')),
            ),
          )));
          await tester.pumpAndSettle();
          await _tap(tester, find.text('前往扩展管理'));
        }
        final search = find.descendant(of: find.byType(MangaExtensionsPage), matching: find.byType(TextField));
        expect(tester.widget<TextField>(search).enableIMEPersonalizedLearning, isFalse);
        await _tap(tester, find.byTooltip('批量操作'));
        await _tap(tester, find.text('批量选择'));
        await _tap(tester, find.byTooltip('全选'));
        final bar = find.byType(AppBar);
        expect(find.descendant(of: bar, matching: _icon(CampusIcons.hatGlasses)), findsOneWidget);
        final title = find.descendant(of: bar, matching: find.text('10 项'));
        expect(title, findsOneWidget);
        expect(tester.getSemantics(title).label, contains('已选 10 项'));
        expect(tester.renderObject<RenderParagraph>(title).didExceedMaxLines, isFalse);
        _fit(tester);

        // 仍处于无痕多选，宽度恢复后应按新约束重新展示完整标题。
        tester.view.physicalSize = const Size(411, 900);
        await tester.pumpAndSettle();
        expect(find.descendant(of: bar, matching: find.text('已选 10 项')), findsOneWidget);
        await _tap(tester, find.byTooltip('取消全选'));
        expect(find.descendant(of: bar, matching: find.text('已选 0 项')), findsOneWidget);
        _fit(tester);
      });
    }
  }
}
