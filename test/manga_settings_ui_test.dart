import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_settings_sheet.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

Finder _row(String title) => find.byWidgetPredicate(
  (widget) => widget is CampusSettingRow && widget.title == title,
  description: '设置行「$title」',
);

bool _selected(WidgetTester tester, String title) => tester.widget<Switch>(
  find.descendant(of: _row(title), matching: find.byType(Switch)),
).value;

class _PendingSave extends MangaService {
  _PendingSave(MangaWorkspacePort workspace) : super(workspace: workspace, publisher: FakePublisher());
  final gate = Completer<void>();
  bool saving = false;

  @override
  Future<void> saveModuleSettings(MangaModuleSettings settings) async {
    saving = true;
    await gate.future;
    await super.saveModuleSettings(settings);
  }
}

class _RelayWorkspace extends Fake implements MangaWorkspacePort {
  _RelayWorkspace(this.storage, {this.trusted = true});
  final MangaWorkspacePort storage;
  final bool trusted;

  @override
  Future<MangaModuleSettings> moduleSettings() => storage.moduleSettings();
  @override
  Future<void> saveModuleSettings(MangaModuleSettings settings) => storage.saveModuleSettings(settings);
  @override
  Future<MangaUpdatePreferences> updatePreferences() => storage.updatePreferences();
  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() async => [
    MangaInstalledPluginSummary(enabled: true, manifest: MangaPluginManifest.decode({
      'id': 'community.zh.komiic', 'name': '合成图源', 'apiVersion': 1, 'version': '1.0.0', 'license': 'MIT',
      'network': <Object>[],
      'sources': [
        {'name': '合成图源', 'stableId': 'komiic', 'rating': 'everyone', 'language': 'zh', 'capabilities': ['popular']},
      ],
    }, verifiedPluginHubDigest: trusted ? 'a' * 64 : null)),
  ];
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  void check(String title, Future<void> Function(WidgetTester, MangaTestRuntime) verify) {
    testWidgets(title, (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 920);
      addTearDown(tester.view.reset);
      final runtime = await openMangaTestRuntime(tester);
      try {
        await verify(tester, runtime);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.resolve(runtime.manga.close());
      }
    });
  }

  Future<void> openHub(WidgetTester tester, MangaTestRuntime runtime, {bool reduceMotion = false}) async {
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
      home: MangaSettingsPage(runtime: runtime, service: runtime.manga, onClearData: (_) async {}),
    ));
    await tester.see(find.byType(TextField));
  }

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextField), query);
    await tester.pump();
  }

  final highlight = find.byKey(const ValueKey('manga-setting-highlight'));

  check('全局阅读器每个控件都能按标题检索，书内专属项不进入设置', (tester, runtime) async {
    await openHub(tester, runtime);
    for (final item in MangaReaderSetting.values) {
      await search(tester, item.label);
      final row = _row(item.label);
      expect(row, findsOneWidget, reason: item.name);
      expect(
        find.descendant(of: row, matching: find.text('阅读器 › ${item.section.label}')),
        findsOneWidget,
        reason: item.name,
      );
    }
    for (final label in ['修改密码', '自动备份并保存外部副本']) {
      await search(tester, label);
      expect(_row(label), findsOneWidget, reason: label);
    }
    await search(tester, '本书双页纠偏');
    expect(find.text('没有匹配的设置'), findsOneWidget);
    await tester.tapWhenReady(find.text('查看全部设置'));
    await tester.see(_row('阅读器'));
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
  });

  check('同名设置按分区区分，隐藏项命中后高亮可操作的上级，未改动偏好', (tester, runtime) async {
    final storage = runtime.manga.workspace;
    final reader = (await tester.resolve(storage.readerPreferences())).copyWith(doubleTapZoom: false);
    await tester.resolve(storage.saveReaderPreferences(reader));
    await openHub(tester, runtime);
    await search(tester, '排除分类');
    expect(_row('排除分类'), findsNWidgets(2));
    for (final path in ['书架 › 收藏与更新', '下载 › 自动更新与下载']) {
      await tester.tapWhenReady(find.text(path));
      await tester.see(highlight);
      expect(find.descendant(of: highlight, matching: find.text('排除分类')), findsOneWidget);
      expect(find.byType(path.startsWith('书架') ? MangaLibrarySettingsPage : MangaDownloadSettingsPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.see(find.byType(TextField));
      await search(tester, '排除分类');
    }
    for (final (query, parent) in const [
      ('延迟时间', '读后删除'), ('更新间隔', '自动更新书架'),
      ('切后台自动锁定', '设置密码'), ('关闭密码锁', '设置密码'),
      ('双击缩放倍率', '双击缩放'), ('反转音量键', '音量键翻页'),
      ('亮度', '自定义亮度'), ('不透明度', '颜色滤镜'),
    ]) {
      await search(tester, query);
      await tester.tapWhenReady(_row(query));
      await tester.see(highlight);
      expect(tester.widget<ColoredBox>(highlight).color, CampusPalette.of(tester.element(highlight)).selectedFill);
      expect(find.descendant(of: highlight, matching: find.text(parent)).hitTestable(), findsOneWidget, reason: query);
      expect(_row(query), findsNothing, reason: query);
      await tester.binding.handlePopRoute();
      await tester.see(find.byType(TextField));
    }
    expect((await tester.resolve(storage.readerPreferences())).toJson(), reader.toJson());
    expect((await tester.resolve(storage.maintenancePreferences())).autoUpdate, isFalse);
    expect((await tester.resolve(storage.downloadPreferences())).deleteAfterRead, isFalse);
    expect(await tester.resolve(storage.hasMangaPin()), isFalse);
  });

  check('搜索命中只定位一次，用户滚动后写入和回读不抢位置', (tester, runtime) async {
    tester.view.physicalSize = const Size(360, 730);
    await openHub(tester, runtime);
    await search(tester, '排除分类');
    await tester.tapWhenReady(find.text('书架 › 收藏与更新'));
    await tester.see(highlight);
    final scroll = Scrollable.of(tester.element(highlight));
    final bounds = tester.getRect(find.byWidget(scroll.widget));
    final rect = tester.getRect(highlight);
    expect(rect.top - bounds.top, closeTo((bounds.height - rect.height) / 3, 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(highlight, findsNothing);
    scroll.position.jumpTo(0);
    await tester.pump();
    await tester.tapWhenReady(find.text('未读角标'));
    await tester.until(() => !_selected(tester, '未读角标'), '等待书架设置回读');
    expect(scroll.position.pixels, 0);
    expect(highlight, findsNothing);
  });

  check('减少动画时高亮到期直接撤去，期间打开的选单仍能保存', (tester, runtime) async {
    await openHub(tester, runtime, reduceMotion: true);
    await search(tester, '保留份数');
    await tester.tapWhenReady(find.text('数据与存储 › 备份与侧车'));
    await tester.until(() => highlight.evaluate().isNotEmpty, '保留份数高亮');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.descendant(of: highlight, matching: find.text('保留份数')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(highlight, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 110));
    expect(highlight, findsNothing);
    await tester.tapWhenReady(find.text('5 份'));
    await tester.see(find.descendant(of: _row('保留份数'), matching: find.text('5 份')));
    expect((await tester.resolve(runtime.manga.workspace.maintenancePreferences())).backupKeepCount, 5);
  });

  check('同一查询在 840 与 839 间切换，左栏滚动位置与搜索焦点保留', (tester, runtime) async {
    tester.view.physicalSize = const Size(840, 740);
    await openHub(tester, runtime);
    await search(tester, '阅读器');
    final master = find.byKey(const ValueKey('manga-settings-master'));
    final field = find.descendant(of: master, matching: find.byType(EditableText));
    final scroll = find.descendant(of: master, matching: find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    ));
    final focus = tester.widget<EditableText>(field).focusNode;
    focus.requestFocus();
    final position = tester.state<ScrollableState>(scroll).position;
    expect(position.maxScrollExtent, greaterThan(160));
    position.jumpTo(160);
    await tester.pump();
    for (final width in [839.0, 840.0]) {
      tester.view.physicalSize = Size(width, 740);
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(scroll).position.pixels, 160);
      expect(tester.widget<EditableText>(field).focusNode, same(focus));
      expect(focus.hasFocus, isTrue);
    }
  });

  check('双栏左侧切换分区，右侧保留各自位置，写入后更新摘要', (tester, runtime) async {
    tester.view.physicalSize = const Size(840, 740);
    await openHub(tester, runtime);
    final master = find.byKey(const ValueKey('manga-settings-master'));
    Finder entry(String title) => find.descendant(of: master, matching: _row(title));
    await tester.tapWhenReady(entry('下载'));
    await tester.see(_row('仅 Wi-Fi 下载'));
    final left = Scrollable.of(tester.element(entry('下载'))).position;
    final leftOffset = left.pixels;
    final right = Scrollable.of(tester.element(_row('仅 Wi-Fi 下载'))).position;
    expect(left, isNot(same(right)));
    final offset = right.maxScrollExtent / 2;
    expect(offset, greaterThan(0));
    right.jumpTo(offset);
    await tester.pump();
    expect(left.pixels, leftOffset);
    await tester.tapWhenReady(_row('仅 Wi-Fi 下载'));
    await tester.until(() => _selected(tester, '仅 Wi-Fi 下载'), '下载设置回读');
    await tester.until(() {
      final row = tester.widget<CampusSettingRow>(entry('下载'));
      return (row.subtitle ?? row.status) == '2 GiB · 仅 Wi-Fi';
    }, '左栏摘要回读');
    expect(right.pixels, offset);
    await tester.tapWhenReady(entry('阅读器'));
    await tester.see(_row('屏幕常亮'));
    final reader = Scrollable.of(tester.element(_row('屏幕常亮'))).position;
    expect(reader.pixels, 0);
    reader.jumpTo(240);
    await tester.pump();
    await tester.tapWhenReady(entry('下载'));
    await tester.see(_row('仅 Wi-Fi 下载'));
    expect(Scrollable.of(tester.element(_row('仅 Wi-Fi 下载'))).position.pixels, offset);
    expect(_selected(tester, '仅 Wi-Fi 下载'), isTrue);
    await tester.tapWhenReady(entry('阅读器'));
    await tester.see(_row('屏幕常亮'));
    expect(Scrollable.of(tester.element(_row('屏幕常亮'))).position.pixels, 240);

    await search(tester, '屏幕常亮');
    await tester.tapWhenReady(entry('屏幕常亮'));
    final detail = find.descendant(of: find.byType(MangaReaderGlobalSettingsPage), matching: _row('屏幕常亮'));
    await tester.see(highlight);
    final position = Scrollable.of(tester.element(detail)).position;
    expect(position.pixels, greaterThan(240));
    position.jumpTo(240);
    await tester.pump();
    tester.view.physicalSize = const Size(839, 740);
    await tester.pump();
    expect(tester.getSize(master).width, 620);
    expect(detail, findsNothing);
    tester.view.physicalSize = const Size(840, 740);
    await tester.see(detail);
    expect(Scrollable.of(tester.element(detail)).position.pixels, 240, reason: '重挂详情不重复定位');
    expect(highlight, findsNothing);
    await tester.tapWhenReady(entry('屏幕常亮'));
    await tester.see(highlight);
    expect(detail.hitTestable(), findsOneWidget, reason: '再次点击相同命中项仍可重新定位');
  });

  check('保存中从 840 收到 839 隐藏详情，完成后恢复可用目录和权威值', (tester, runtime) async {
    final service = _PendingSave(runtime.manga.workspace);
    addTearDown(service.dispose);
    tester.view.physicalSize = const Size(840, 740);
    await openHub(tester, MangaTestRuntime(service));
    final master = find.byKey(const ValueKey('manga-settings-master'));
    await tester.tapWhenReady(find.descendant(of: master, matching: _row('下载')));
    await tester.tapWhenReady(_row('仅 Wi-Fi 下载'));
    expect(service.saving, isTrue);
    tester.view.physicalSize = const Size(839, 740);
    await tester.pump();
    expect(tester.getSize(master).width, 620);
    expect(_row('仅 Wi-Fi 下载').hitTestable(), findsNothing);
    expect(_row('下载').hitTestable(), findsNothing);
    service.gate.complete();
    await tester.until(() {
      final row = tester.widget<CampusSettingRow>(_row('下载'));
      return row.subtitle == '2 GiB · 仅 Wi-Fi' && _row('下载').hitTestable().evaluate().isNotEmpty;
    }, '写入提交后单栏恢复操作并刷新偏好');
    expect((await tester.resolve(service.workspace.moduleSettings())).downloadWifiOnly, isTrue);
    tester.view.physicalSize = const Size(840, 740);
    await tester.pump();
    await tester.tapWhenReady(find.descendant(of: master, matching: _row('下载')));
    await tester.see(_row('仅 Wi-Fi 下载'));
    expect(_selected(tester, '仅 Wi-Fi 下载'), isTrue);
    await tester.tapWhenReady(find.descendant(of: master, matching: _row('书架')));
    await tester.see(_row('竖屏列数'));
  });

  check('多选弹层清空只改草稿，关闭丢弃，完成后恢复全部语言', (tester, runtime) async {
    final workspace = runtime.manga.workspace;
    const languages = {'zh', 'en'};
    await tester.resolve(workspace.saveModuleSettings(const MangaModuleSettings(defaultSourceLanguages: languages)));
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaBrowseSettingsPage(runtime: runtime, service: runtime.manga),
    ));
    final sheet = find.byType(MangaSheet);
    for (final save in [false, true]) {
      await tester.tapWhenReady(_row('默认图源语言'));
      await tester.see(sheet);
      expect(
        find.descendant(
          of: sheet,
          matching: find.byWidgetPredicate((w) => w is CampusIcon && w.icon == CampusIcons.web),
        ),
        findsNothing,
      );
      await tester.tapWhenReady(find.descendant(of: sheet, matching: find.text('清空')));
      expect((await tester.resolve(workspace.moduleSettings())).defaultSourceLanguages, languages);
      await tester.tapWhenReady(save ? find.text('完成') : find.byTooltip('关闭'));
      await tester.see(find.text(save ? '全部语言' : '已选 2 项'));
      expect((await tester.resolve(workspace.moduleSettings())).defaultSourceLanguages, save ? isEmpty : languages);
    }
  });

  check('多选图源语言期间从 840 缩到 839，完成后仍保存并恢复单栏摘要', (tester, runtime) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final workspace = runtime.manga.workspace;
    const languages = {'zh', 'en'};
    await tester.resolve(workspace.saveModuleSettings(const MangaModuleSettings(defaultSourceLanguages: languages)));
    tester.view.physicalSize = const Size(840, 740);
    await openHub(tester, runtime);
    final master = find.byKey(const ValueKey('manga-settings-master'));
    await tester.tapWhenReady(find.descendant(of: master, matching: _row('浏览与图源')));
    await tester.tapWhenReady(_row('默认图源语言'));
    final sheet = find.byType(MangaSheet);
    await tester.tapWhenReady(find.descendant(of: sheet, matching: find.text('清空')));
    tester.view.physicalSize = const Size(839, 740);
    await tester.pump();
    expect(tester.getSize(master).width, 620);
    expect(sheet, findsOneWidget);
    expect((await tester.resolve(workspace.moduleSettings())).defaultSourceLanguages, languages);
    await tester.tapWhenReady(find.descendant(of: sheet, matching: find.text('完成')));
    final browse = _row('浏览与图源');
    await tester.until(() {
      final row = tester.widget<CampusSettingRow>(browse);
      return row.subtitle?.startsWith('全部语言') == true && browse.hitTestable().evaluate().isNotEmpty;
    }, '多选结果提交后刷新目录');
    expect((await tester.resolve(workspace.moduleSettings())).defaultSourceLanguages, isEmpty);
  });

  check('防截屏菜单跨过密码锁后失效，重新打开才允许关闭', (tester, runtime) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final service = runtime.manga..mangaPinEnabled = true;
    service.reportAccess(runtime, unlocked: true);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaSecuritySettingsPage(runtime: runtime, service: service),
    ));
    final setting = _row('防截屏策略');
    for (final relock in [true, false]) {
      await tester.tapWhenReady(setting);
      await tester.see(find.text('关闭'));
      if (relock) {
        final before = service.lockRevision;
        service.reportAccess(runtime, unlocked: false);
        service.reportAccess(runtime, unlocked: true);
        expect(service.lockRevision, greaterThan(before));
      }
      await tester.tapWhenReady(find.text('关闭'));
      final idle = find.byWidgetPredicate((w) => w is MangaToolPage<Object> && !w.saving);
      await tester.until(() => find.text('漫画全程开启').evaluate().isEmpty && idle.evaluate().isNotEmpty, '等待关闭菜单并完成写入');
      final current = await tester.resolve(service.workspace.moduleSettings());
      expect(current.secureScreenMode, relock ? MangaSecureScreenMode.incognito : MangaSecureScreenMode.off);
      expect(tester.widget<CampusSettingRow>(setting).status, relock ? '仅无痕与凭据页' : '关闭');
    }
  });

  check('下载与全局搜源都能选到八路，并分别保存', (tester, runtime) async {
    Future<void> chooseEight(Widget page, String label) async {
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: page));
      await tester.tapWhenReady(find.text(label));
      expect(find.text('9'), findsNothing);
      await tester.tapWhenReady(find.text('8'));
      await tester.see(find.descendant(of: _row(label), matching: find.text('8')));
    }

    final service = runtime.manga;
    await chooseEight(MangaDownloadSettingsPage(runtime: runtime, service: service), '最大并发数');
    await chooseEight(MangaBrowseSettingsPage(runtime: runtime, service: service), '全局搜源并发数');
    final settings = await tester.resolve(service.workspace.moduleSettings());
    expect((settings.downloadConcurrency, settings.globalSearchConcurrency), (8, 8));
  });

  check('封面中继先确认再开启，锁屏使确认失效，关闭和再次开启都不重复询问', (tester, runtime) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final service = MangaService(workspace: _RelayWorkspace(runtime.manga.workspace), publisher: FakePublisher())
      ..mangaPinEnabled = true;
    addTearDown(service.dispose);
    service.reportAccess(runtime, unlocked: true);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaBrowseSettingsPage(runtime: runtime, service: service)));
    final label = find.text('封面大陆中继');
    bool enabled() => _selected(tester, '封面大陆中继');
    await tester.tapWhenReady(label);
    await tester.see(find.text('你的 IP 地址和公开图片路径'));
    service.reportAccess(runtime, unlocked: false);
    service.reportAccess(runtime, unlocked: true);
    await tester.tapWhenReady(find.text('开启'));
    await tester.pumpAndSettle();
    expect((await tester.resolve(service.workspace.moduleSettings())).coverRelayConsentGiven, isFalse);
    await tester.tapWhenReady(label);
    await tester.see(find.text('账号凭据、私服封面和漫画正文'));
    expect(enabled(), isFalse);
    await tester.tapWhenReady(find.text('开启'));
    await tester.until(enabled, '开启中继');
    for (final expected in [false, true]) {
      await tester.tapWhenReady(label);
      await tester.until(() => enabled() == expected, '直接切换');
      expect(find.text('开启封面大陆中继？'), findsNothing);
    }
    expect(service.coverRelayRevision, 3);
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    final latest = await tester.resolve(service.workspace.moduleSettings());
    await tester.resolve(service.workspace.saveModuleSettings(latest.copyWith(coverRelayEnabled: false)));
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await tester.until(() => !enabled(), '回到设置页按已提交的值刷新');
    expect(service.coverRelayRevision, 4);
  });

  check('第三方同名图源不能打开中继，曾开启的仍能撤回', (tester, runtime) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final service = MangaService(workspace: _RelayWorkspace(runtime.manga.workspace, trusted: false), publisher: FakePublisher());
    addTearDown(service.dispose);
    Future<void> open() async {
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaBrowseSettingsPage(
        key: UniqueKey(), runtime: runtime, service: service,
      )));
      await tester.see(find.text('自动切至最快线路'));
    }
    await open();
    final label = find.text('封面大陆中继');
    expect(label, findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.resolve(service.workspace.saveModuleSettings(
      const MangaModuleSettings(coverRelayEnabled: true, coverRelayConsentGiven: true),
    ));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.tapWhenReady(label);
    await tester.until(() => label.evaluate().isEmpty, '关闭后不再提供开启入口');
    expect((await tester.resolve(service.workspace.moduleSettings())).coverRelayEnabled, isFalse);
  });

  check('新章自动下载联动书架更新，自动追踪独立生效，均无需二次确认', (tester, runtime) async {
    Future<void> toggle(String label, bool value) async {
      await tester.tapWhenReady(find.text(label));
      expect(find.text('允许自动联网？'), findsNothing);
      await tester.until(() => _selected(tester, label) == value, label);
    }

    final service = runtime.manga;
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MangaDownloadSettingsPage(runtime: runtime, service: service),
      ),
    );
    await toggle('新章自动下载', true);
    expect(find.text('更新间隔'), findsOneWidget);
    final enabled = await tester.resolve(service.workspace.maintenancePreferences());
    expect((enabled.autoUpdate, enabled.autoDownloadNewChapters, enabled.autoTrack), (true, true, false));
    await toggle('自动更新书架', false);
    expect(find.text('更新间隔'), findsNothing);
    expect(_selected(tester, '新章自动下载'), isFalse);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MangaTrackerSettingsPage(runtime: runtime, service: service),
      ),
    );
    await toggle('读完自动同步进度', true);
    final prefs = await tester.resolve(service.workspace.maintenancePreferences());
    expect((prefs.autoUpdate, prefs.autoDownloadNewChapters, prefs.autoTrack), (false, false, true));
  });

  check('另一入口已撤销自动更新时，旧下载页不能借开启新章下载恢复授权', (tester, runtime) async {
    final workspace = runtime.manga.workspace;
    await tester.resolve(workspace.updateMaintenancePreferences((p) => p.copyWith(autoUpdate: true)));
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaDownloadSettingsPage(runtime: runtime, service: runtime.manga),
    ));
    await tester.see(_row('更新间隔'));
    await tester.resolve(workspace.updateMaintenancePreferences((p) => p.copyWith(autoUpdate: false)));
    await tester.tapWhenReady(_row('新章自动下载'));
    await tester.until(() => _row('更新间隔').evaluate().isEmpty, '回读其他入口关闭的更新设置');
    final latest = await tester.resolve(workspace.maintenancePreferences());
    expect((latest.autoUpdate, latest.autoDownloadNewChapters), (false, false));
    expect(_selected(tester, '新章自动下载'), isFalse);
  });
}
