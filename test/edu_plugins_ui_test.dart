import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:synchronized/synchronized.dart';

import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/domain/font_pack.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/edu/edu_plugin_package.dart';
import 'package:superxd/local/developer_settings.dart';
import 'package:superxd/local/diagnostic_log.dart';
import 'package:superxd/page/developer_page.dart';
import 'package:superxd/page/edu_plugins_page.dart';
import 'package:superxd/page/school_pages.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_theme.dart';

import 'form_layout_support.dart';
import 'text_fit_support.dart';

// 教务插件页（人工决策见 lib/page/edu_plugins_page.dart 文件头）：用仓库里青果参考适配的真实清单打包，学校都是合成的。

class _Storage implements EduPluginStorage {
  final saved = <String, InstalledEduPlugin>{};
  @override
  Future<List<EduPluginStoredFile>> load() async => const [];
  @override
  Future<void> save(InstalledEduPlugin plugin) async => saved[plugin.package.manifest.id] = plugin;
  @override
  Future<void> remove(String id) async => saved.remove(id);
}

List<int> _kingo({Map<String, Object?> Function(Map<String, Object?> manifest)? edit}) {
  var manifest = jsonDecode(File('edu_plugins/kingo/manifest.json').readAsStringSync()) as Map<String, Object?>;
  if (edit != null) manifest = edit(manifest);
  return ZipEncoder().encode(Archive()
    ..add(ArchiveFile.string('manifest.json', jsonEncode(manifest)))
    ..add(ArchiveFile.string('index.js', File('edu_plugins/kingo/index.js').readAsStringSync())));
}

EduPlugins _plugins({int Function()? using, Future<void> Function(EduPluginPackage)? check, bool Function()? developerMode}) => EduPlugins(
  storage: _Storage(),
  read: (bytes) => readEduPluginPackage(bytes, appBuild: 51),
  checkPackage: check ?? (_) async {},
  bindingCount: (_) async => using?.call() ?? 0,
  developerMode: developerMode ?? () => true,
  mutationLock: Lock(),
);

// 审查 R4 用的合成清单：除了所选学校，还写死一个带路径的固定来源（协议、主机与 /dept 都要原样写给用户看）。
Map<String, Object?> _withPortal(Map<String, Object?> manifest) => manifest..['network'] = [
  ...manifest['network']! as List,
  {'origin': 'https://portal.example.test/dept', 'pathPrefix': '/', 'methods': ['POST'], 'purposes': ['auth']},
];

// 同组合根（app_services.dart）：插件变了学校注册表跟着通知。
Future<EduSchools> _schools(WidgetTester tester, EduPlugins plugins) async {
  final schools = EduSchools(memory: _Memory(), builtins: const [builtinKingoSchool], bindingCount: (_) async => 0, plugins: plugins);
  plugins.addListener(schools.pluginsChanged);
  await tester.runAsync(schools.load);
  return schools;
}

int _discarded = 0;
PickedPluginFile _file(List<int> bytes, {String name = 'kingo.sxdedu'}) => (name: name, length: bytes.length, read: () async => bytes, discard: () async => _discarded++);

Future<void> _tap(WidgetTester tester, String text) async {
  await tester.ensureVisible(find.text(text).last);
  await tester.tap(find.text(text).last);
  await tester.pumpAndSettle();
}

// 详情页是按需构建的列表：用一台高屏手机（411 × 1219），整页都建出来。
void _tall(WidgetTester tester) {
  tester.view.devicePixelRatio = 2.625;
  tester.view.physicalSize = const Size(1080, 3200);
  addTearDown(tester.view.reset);
}

void main() {
  late Directory temp;
  late DiagnosticLog logs;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('edu_plugins_ui_test');
    logs = await DiagnosticLog.open(directory: Directory(path.join(temp.path, 'logs')), exports: Directory(path.join(temp.path, 'cache')), publish: (archive, filename) async => true);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  testWidgets('开发者选项保留教务插件入口', (tester) async {
    _tall(tester);
    final plugins = _plugins();
    await tester.runAsync(plugins.load);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: EduPluginsScope(plugins: plugins, child: DeveloperPage(developer: DeveloperSettings.memory(enabled: true), logs: logs))));
    await tester.pumpAndSettle();
    expect(find.text('从文件安装本机插件'), findsOneWidget, reason: '没装插件时入口写怎么装');
    await _tap(tester, '教务插件');
    expect(find.text('还没有教务插件'), findsOneWidget);
  });

  // [人工决策-2026-12-24 17:20:00] 本机安装与开发者工具分开，选中一个文件只安装一次。
  testWidgets('未开开发者模式也能从文件安装，选完进详情看来源与权限，不显示开发工具', (tester) async {
    _tall(tester);
    final plugins = _plugins(developerMode: () => false);
    await tester.runAsync(plugins.load);
    final schools = await _schools(tester, plugins);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: SchoolPickerPage(schools: schools)));
    await tester.pumpAndSettle();
    await _tap(tester, '教务插件');
    expect(find.text('从文件安装'), findsOneWidget);
    expect(find.text('写一个插件'), findsNothing);

    var picks = 0;
    Future<PickedPluginFile?> pick() async {
      picks++;
      return picks == 1 ? null : _file(_kingo());
    }

    // 换成可注入选文件的页面（入口默认用系统的选文件）；先清掉旧导航器里推进来的那页。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: EduPluginsPage(plugins: plugins, pickFile: pick)));
    await tester.pumpAndSettle();
    await _tap(tester, '从文件安装');
    expect(picks, 1, reason: '直接打开系统文件选择器');
    expect(plugins.installed, isEmpty, reason: '在系统选择器取消时不安装');
    expect(find.text('还没有教务插件'), findsOneWidget);

    await _tap(tester, '从文件安装');
    expect(picks, 2);
    expect(plugins.usable.single.package.manifest.id, 'io.github.huverse.kingo');
    expect(find.byType(EduPluginDetailPage), findsOneWidget, reason: '装好直接看详情');
    expect(find.text('从文件安装'), findsOneWidget);
    expect(find.textContaining('未审核'), findsNothing);
    expect(find.text('自检'), findsNothing);
    expect(find.text('运行日志'), findsNothing);
    expect(find.text('所选学校的教务地址'), findsOneWidget);
    expect(find.text('读取 cookie'), findsOneWidget);
    expect(find.text('JSESSIONID'), findsOneWidget);
    expect(find.text('没有，可以自己添加学校'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('青果参考适配'), findsOneWidget);
    expect(find.text('本机安装'), findsOneWidget);
    expect(find.textContaining('未审核'), findsNothing);
  });

  testWidgets('安装失败原样说明是哪个字段；超过 1MiB 的文件不读；两种情况都删掉选文件时的副本', (tester) async {
    _discarded = 0;
    final plugins = _plugins();
    await tester.runAsync(plugins.load);
    var reads = 0;
    final bad = _kingo(edit: (manifest) => manifest..['readCookies'] = ['bad cookie']);
    var next = _file(bad);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: EduPluginsPage(plugins: plugins, pickFile: () async => next)));
    await tester.pumpAndSettle();

    await _tap(tester, '从文件安装');
    expect(find.textContaining('readCookies[0]'), findsOneWidget);
    await _tap(tester, '知道了');

    expect(_discarded, 1, reason: '读完就删选文件时复制的副本');
    next = (name: 'big.sxdedu', length: eduPluginPackageLimit + 1, read: () async {
      reads++;
      return const <int>[];
    }, discard: () async => _discarded++);
    await _tap(tester, '从文件安装');
    expect(find.text('插件包不能超过1MiB'), findsOneWidget);
    expect(reads, 0);
    await _tap(tester, '知道了');
    expect(_discarded, 2, reason: '太大不读也要删副本');
  });

  testWidgets('详情：自检原地转圈、通过只说插件本身；删除先确认，在用时不删并说明，删了回列表', (tester) async {
    _tall(tester);
    var using = 1;
    final checking = <Future<void> Function()>[];
    final plugins = _plugins(using: () => using, check: (_) async {
      for (final wait in checking) {
        await wait();
      }
    });
    await tester.runAsync(plugins.load);
    await tester.runAsync(() => plugins.install(_kingo(), 'kingo.sxdedu'));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: EduPluginsPage(plugins: plugins)));
    await tester.pumpAndSettle();
    await _tap(tester, '青果参考适配');

    await _tap(tester, '自检');
    expect(find.textContaining('插件本身检查通过'), findsOneWidget);
    expect(find.textContaining('没有联网'), findsOneWidget);

    await _tap(tester, '删除插件');
    expect(find.text('删除插件？'), findsOneWidget);
    expect(find.textContaining('「青果参考适配」只从这台手机上删除'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(find.text('有1个账号在用，不能删除'), findsOneWidget);
    await _tap(tester, '知道了');
    expect(find.byType(EduPluginDetailPage), findsOneWidget);

    using = 0;
    await _tap(tester, '删除插件');
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(find.byType(EduPluginDetailPage), findsNothing);
    expect(find.text('已删除'), findsOneWidget);
    expect(find.text('还没有教务插件'), findsOneWidget);
  });

  testWidgets('自检失败原样写原因；运行日志最新在上、来新日志就更新', (tester) async {
    _tall(tester);
    var fail = false;
    final plugins = _plugins(check: (_) async {
      if (fail) throw const EduPluginInvalid('index.js', '没有调用 defineAdapter');
    });
    await tester.runAsync(plugins.load);
    await tester.runAsync(() => plugins.install(_kingo(), 'kingo.sxdedu'));
    fail = true;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: EduPluginDetailPage(plugins: plugins, id: 'io.github.huverse.kingo')));
    await tester.pumpAndSettle();
    await _tap(tester, '自检');
    expect(find.text('index.js：没有调用 defineAdapter'), findsOneWidget);

    await _tap(tester, '运行日志');
    expect(find.text('还没有日志'), findsOneWidget);
    plugins.record('io.github.huverse.kingo', 'debug', '登录页没有 _ssessionid，改用 cookie');
    plugins.record('io.github.huverse.kingo', 'warn', '课表页没有教学班编号');
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('课表页没有教学班编号')).dy, lessThan(tester.getTopLeft(find.text('登录页没有 _ssessionid，改用 cookie')).dy), reason: '最新的在上');
    expect(find.text('警告'), findsOneWidget);
  });

  testWidgets('选择学校：本机插件学校只标来源，当前所选高对比度才画对勾', (tester) async {
    final plugins = _plugins();
    await tester.runAsync(plugins.load);
    await tester.runAsync(() => plugins.install(_kingo(), 'kingo.sxdedu'));
    final schools = EduSchools(memory: _Memory(), builtins: const [builtinKingoSchool], bindingCount: (_) async => 0, plugins: plugins);
    await tester.runAsync(schools.load);
    final added = await tester.runAsync(() => schools.addCustom('io.github.huverse.kingo', '本机测试学校', 'http://127.0.0.1:8765'));
    expect(added!.ok, isTrue);

    addTearDown(tester.platformDispatcher.clearAllTestValues);
    Future<void> pump({bool highContrast = false}) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(highContrast: highContrast);
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: SchoolPickerPage(schools: schools, selected: added.entry!.profile.id)));
      await tester.pumpAndSettle();
    }

    await pump();
    expect(find.text('本机插件'), findsOneWidget);
    expect(find.textContaining('未审核'), findsNothing);
    expect(find.byWidgetPredicate((widget) => widget is CampusIcon && widget.icon == CampusIcons.check), findsNothing);
    await pump(highContrast: true);
    expect(find.byWidgetPredicate((widget) => widget is CampusIcon && widget.icon == CampusIcons.check), findsOneWidget);

    await pump();
    await _tap(tester, '添加学校');
    expect(find.textContaining('（本机插件）'), findsNothing, reason: '默认选的是内置青果');
    await tester.tap(find.text('青果教务（Kingo）'));
    await tester.pumpAndSettle();
    await _tap(tester, '青果教务 JS（本机插件）');
    expect(find.text('这个教务系统来自未审核的本机插件，学号和密码会先交给插件，再由它发到这个地址。'), findsOneWidget);
    expect(find.text('学号和密码会直接发到这个地址，请只填学校官方的教务系统。'), findsNothing, reason: '插件的不是直接发');
  });

  testWidgets('审查 R4：权限原样写出固定来源的协议与路径；添加学校按插件声明写出账号会发到哪些地址', (tester) async {
    _tall(tester);
    final plugins = _plugins();
    await tester.runAsync(plugins.load);
    final installed = await tester.runAsync(() => plugins.install(_kingo(edit: _withPortal), 'kingo.bin'));
    expect(installed!.ok, isTrue, reason: '${installed.error}');
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: EduPluginDetailPage(plugins: plugins, id: 'io.github.huverse.kingo')));
    await tester.pumpAndSettle();
    expect(find.text('https://portal.example.test/dept'), findsOneWidget);
    expect(find.text('portal.example.test'), findsNothing);
    expect(findDotted('这个地址下的全部路径 · POST · 登录'), findsOneWidget);
    expect(find.text('所选学校的教务地址'), findsOneWidget);

    final schools = await _schools(tester, plugins);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: SchoolAddPage(schools: schools)));
    await tester.pumpAndSettle();
    expect(find.text('学号和密码会直接发到这个地址，请只填学校官方的教务系统。'), findsOneWidget, reason: '内置青果直接发');
    await tester.tap(find.text('青果教务（Kingo）'));
    await tester.pumpAndSettle();
    await _tap(tester, '青果教务 JS（本机插件）');
    expect(find.text('这个教务系统来自未审核的本机插件，学号和密码会先交给插件，再由它发到这个地址，以及：'), findsOneWidget);
    expect(find.text('https://portal.example.test/dept'), findsOneWidget);
    expect(find.text('请只填学校官方的教务系统。'), findsOneWidget);
  });

  testWidgets('添加学校选着插件时关掉开发者模式保留选择，删掉插件才回到内置', (tester) async {
    var developer = true;
    final plugins = _plugins(developerMode: () => developer);
    await tester.runAsync(plugins.load);
    await tester.runAsync(() => plugins.install(_kingo(), 'kingo.sxdedu'));
    final schools = await _schools(tester, plugins);

    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: SchoolAddPage(schools: schools)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('青果教务（Kingo）'));
    await tester.pumpAndSettle();
    await _tap(tester, '青果教务 JS（本机插件）');
    await tester.enterText(find.widgetWithText(TextField, '学校名称'), '本机测试');
    await tester.pumpAndSettle();
    developer = false;
    plugins.developerModeChanged();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('所选的教务插件不能用了'), findsNothing);
    expect(find.text('青果教务 JS（本机插件）'), findsOneWidget);
    expect(find.text('本机测试'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, '学校名称'), '本机测试学校');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('本机测试学校'), findsOneWidget, reason: '填过的留着、还能接着填');

    await tester.runAsync(() => plugins.remove('io.github.huverse.kingo'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('所选的教务插件不能用了，已改回「青果教务（Kingo）」'), findsOneWidget);
    expect(find.text('青果教务（Kingo）'), findsOneWidget);
    expect(find.text('本机测试学校'), findsOneWidget);
  });

  // 外部审查 2.2（12-04，核实见 build/superxd_verify/edu-plugin/review-ext-1204/VERIFY.md）：插件停用或删掉后，按它添加的自填学校原来被藏起来、
  // 还占着 20 所的名额；现在列在「暂不可用」写原因、⋯ 里能删。
  testWidgets('关闭开发者模式保留本机插件学校，删插件后学校列在暂不可用、写原因，⋯ 里能删', (tester) async {
    var developer = true;
    final plugins = _plugins(developerMode: () => developer);
    await tester.runAsync(plugins.load);
    await tester.runAsync(() => plugins.install(_kingo(), 'kingo.sxdedu'));
    final schools = await _schools(tester, plugins);
    final added = await tester.runAsync(() => schools.addCustom('io.github.huverse.kingo', '本机测试学校', 'http://127.0.0.1:8765'));
    expect(added!.ok, isTrue);
    Future<void> pump() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: SchoolPickerPage(schools: schools)));
      await tester.pumpAndSettle();
    }

    developer = false;
    plugins.developerModeChanged();
    await pump();
    expect(find.text('暂不可用'), findsNothing);
    expect(find.text('本机测试学校'), findsOneWidget);
    expect(schools.byId(added.entry!.profile.id)?.availability, EduSchoolAvailability.available);

    await tester.runAsync(() => plugins.remove('io.github.huverse.kingo'));
    await pump();
    expect(find.text('暂不可用'), findsOneWidget);
    expect(findDotted('io.github.huverse.kingo · 插件已删除'), findsOneWidget, reason: '插件删掉了，写插件 id 与原因（不写需要新版应用）');
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await _tap(tester, '删除');
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(find.text('本机测试学校'), findsNothing);
    expect(schools.schools.any((entry) => entry.profile.id == added.entry!.profile.id), isFalse);
  });

  // 人工决策-2026-12-04 15:27:04：投稿入口只在开发者模式下，列表末尾一行，打开适配仓库的教程；页底「从文件安装」用文件图标。
  testWidgets('开发者模式下列表末尾「写一个插件」打开适配仓库的教程，打不开写出地址；关了开发者模式不显示', (tester) async {
    _tall(tester);
    var developer = true;
    final plugins = _plugins(developerMode: () => developer);
    await tester.runAsync(plugins.load);
    final opened = <Uri>[];
    var canOpen = true;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: EduPluginsPage(plugins: plugins, openUrl: (uri) async {
      opened.add(uri);
      return canOpen;
    })));
    await tester.pumpAndSettle();
    expect(find.widgetWithIcon(FilledButton, CampusIcons.installFile), findsOneWidget, reason: '从文件安装用文件图标，不用外链箭头');
    await _tap(tester, '写一个插件');
    expect(opened, [Uri.parse(eduPluginTutorialUrl)]);
    expect(find.text('知道了'), findsNothing);

    canOpen = false;
    await _tap(tester, '写一个插件');
    expect(find.text('没有可打开链接的浏览器。\n$eduPluginTutorialUrl'), findsOneWidget);
    await _tap(tester, '知道了');

    developer = false;
    plugins.developerModeChanged();
    await tester.pumpAndSettle();
    expect(find.text('写一个插件'), findsNothing);
    expect(find.text('从文件安装'), findsOneWidget);
  });

  // 新页面在 360dp 大字号、宋体加粗体文本与 411dp 标准下不裁字、不剩一行标点、不留孤字（口径同 text_layout_test.dart）。
  for (final (font, width, scale, bold) in [('maple', 360.0, 1.3, false), ('serif', 360.0, 1.3, true), ('maple', 411.0, 1.0, false)]) {
    testWidgets('排版：$font ${width.toInt()}dp ×$scale${bold ? ' 粗体文本' : ''}：插件列表、详情、日志、选择与添加学校', (tester) async {
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = Size(width * 3, 1800 * 3);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      if (bold) tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(boldText: true);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      addTearDown(tester.view.reset);
      await loadCampusFonts(tester);
      final family = font == 'serif' ? fontPacks['serif']!.family : 'Maple Mono NF CN';
      final plugins = _plugins();
      await tester.runAsync(plugins.load);
      await tester.runAsync(() => plugins.install(_kingo(edit: _withPortal), 'kingo.sxdedu'));
      plugins.record('io.github.huverse.kingo', 'warn', '课表页没有教学班编号，按课程代码合并');
      final schools = EduSchools(memory: _Memory(), builtins: const [builtinKingoSchool], bindingCount: (_) async => 0, plugins: plugins);
      await tester.runAsync(schools.load);
      final added = await tester.runAsync(() => schools.addCustom('io.github.huverse.kingo', '本机测试学校', 'http://127.0.0.1:8765'));
      List<String> problems() => [for (final issue in scanTexts(tester)) if (issue.kind != 'truncate') '$issue'];
      Future<void> page(Widget home) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(MaterialApp(theme: campusTheme(fontFamily: family), home: home));
        await tester.pumpAndSettle();
      }

      await page(EduPluginsPage(plugins: plugins, pickFile: () async => null));
      expect(problems(), isEmpty, reason: '插件列表');
      await _tap(tester, '从文件安装');
      expect(find.text('安装本机插件'), findsNothing);
      await page(EduPluginDetailPage(plugins: plugins, id: 'io.github.huverse.kingo'));
      await _tap(tester, '自检');
      expect(problems(), isEmpty, reason: '插件详情');
      await _tap(tester, '删除插件');
      expect(problems(), isEmpty, reason: '删除确认');
      await page(EduPluginLogsPage(plugins: plugins, id: 'io.github.huverse.kingo'));
      expect(problems(), isEmpty, reason: '运行日志');
      await page(SchoolPickerPage(schools: schools, selected: added!.entry!.profile.id));
      expect(problems(), isEmpty, reason: '选择学校');
      await page(SchoolAddPage(schools: schools));
      await tester.tap(find.text('青果教务（Kingo）'));
      await tester.pumpAndSettle();
      await _tap(tester, '青果教务 JS（本机插件）');
      expect(problems(), isEmpty, reason: '添加学校');
    });
  }
}

class _Memory implements EduSchoolMemory {
  EduSchoolMemoryState state = const EduSchoolMemoryState();
  @override
  Future<EduSchoolMemoryState> load() async => state;
  @override
  Future<void> save(EduSchoolMemoryState value) async => state = value;
}
