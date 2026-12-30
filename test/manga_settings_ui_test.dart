import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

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

  check('下载与全局搜源都能选到八路，并分别保存', (tester, runtime) async {
    Future<void> chooseEight(Widget page, String label) async {
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: page));
      await tester.tapWhenReady(find.text(label));
      expect(find.text('9'), findsNothing);
      await tester.tapWhenReady(find.text('8'));
      final row = find.ancestor(of: find.text(label), matching: find.byType(MangaSettingRow));
      await tester.see(find.descendant(of: row, matching: find.text('8')));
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
    final tile = find.ancestor(of: label, matching: find.byType(CampusSwitchTile));
    bool enabled() => tester.widget<CampusSwitchTile>(tile).value;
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
      final tile = find.ancestor(of: find.text(label), matching: find.byType(CampusSwitchTile));
      await tester.until(() => tester.widget<CampusSwitchTile>(tile).value == value, label);
    }

    final service = runtime.manga;
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MangaDownloadSettingsPage(runtime: runtime, service: service),
      ),
    );
    await toggle('新章自动下载', true);
    final enabled = await tester.resolve(service.workspace.maintenancePreferences());
    expect((enabled.autoUpdate, enabled.autoDownloadNewChapters, enabled.autoTrack), (true, true, false));
    await toggle('自动更新书架', false);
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
}
