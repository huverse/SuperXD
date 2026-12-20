import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

const _external = '内部存储/Pictures/SuperXD';

class _Workspace extends Fake implements MangaWorkspacePort {
  _Workspace(this.location);
  MangaStorageLocation location;
  int picks = 0;
  int scans = 0;
  int resets = 0;

  @override
  Future<MangaStorageLocation> storageLocation() async => location;

  @override
  Future<MangaStorageLocation?> pickExternalStorage() async {
    picks++;
    if (location.mode == MangaStorageMode.external) return null;
    return location = const MangaStorageLocation(mode: MangaStorageMode.external, displayPath: _external);
  }

  @override
  Future<MangaStorageLocation?> bindAppPublicStorage() async => location = MangaStorageLocation(
    mode: MangaStorageMode.external,
    displayPath: location.supportsAppDocumentsShortcut ? '我的 iPhone › SuperXD › Manga' : '下载 › SuperXD › Manga',
    supportsAppDocumentsShortcut: location.supportsAppDocumentsShortcut,
    supportsCustomPicker: location.supportsCustomPicker,
  );

  @override
  Future<void> resetStorageLocation() async {
    resets++;
    location = const MangaStorageLocation(mode: MangaStorageMode.private);
  }

  @override
  Future<MangaImportResult> scanLocal() async {
    scans++;
    return const MangaImportResult(mangaCount: 2, chapterCount: 7);
  }

  @override
  Future<MangaStorageBreakdown> storageBreakdown() async =>
      location.mode == MangaStorageMode.external && location.available
      ? const MangaStorageBreakdown(localBytes: 3 << 20, offlineBytes: 8 << 20)
      : const MangaStorageBreakdown();

  @override
  Future<MangaMaintenancePreferences> maintenancePreferences() async => const MangaMaintenancePreferences();
  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings();
  @override
  Future<MangaLibraryPreferences> preferences() async => const MangaLibraryPreferences();
  @override
  Future<MangaReaderPreferences> readerPreferences() async => const MangaReaderPreferences();
  @override
  Future<MangaDownloadPreferences> downloadPreferences() async => const MangaDownloadPreferences();
  @override
  Future<void> close() async {}
}

void main() {
  void check(
    String title,
    Future<void> Function(WidgetTester, _Workspace) verify, {
    MangaStorageLocation initial = const MangaStorageLocation(mode: MangaStorageMode.private),
    bool hub = false,
  }) {
    testWidgets(title, (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      final workspace = _Workspace(initial);
      final service = MangaService(workspace: workspace, publisher: FakePublisher());
      final runtime = MangaTestRuntime(service);
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: campusTheme(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(1.3)),
              child: child!,
            ),
            home: hub
                ? MangaSettingsPage(runtime: runtime, service: service, onClearData: (_) async {})
                : MangaStorageSettingsPage(runtime: runtime, service: service),
          ),
        );
        await verify(tester, workspace);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.resolve(service.close());
      }
    });
  }

  check('存储位置与子目录均可直接搜到，绑定后扫描并刷新占用，取消更换保留绑定', (tester, workspace) async {
    for (final keyword in ['存储位置', '外部目录', 'local', 'downloads', 'autobackup']) {
      await tester.enterText(find.byType(TextField), keyword);
      await tester.pump();
      expect(find.text('数据与存储'), findsOneWidget, reason: keyword);
      expect(find.text('书架'), findsNothing);
    }
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.see(find.text('应用私有目录'));
    expect(find.text('恢复默认私有目录'), findsNothing);
    await tester.tapWhenReady(find.text('选择外部存储目录'));
    await tester.see(find.text('共 2 本，7 章'));
    expect(workspace.scans, 1);
    expect(find.text(_external), findsOneWidget);
    expect(find.text('目录结构'), findsOneWidget);
    expect(find.textContaining('autobackup/'), findsOneWidget);
    await tester.see(find.text('3 MiB'));
    await tester.tapWhenReady(find.text('更换存储目录'));
    await tester.see(find.text(_external));
    expect((workspace.picks, workspace.scans, workspace.resets), (2, 1, 0));
  }, hub: true);

  check(
    '失效授权仍提示重选，恢复私有须确认且说明外部原件保留',
    (tester, workspace) async {
      await tester.see(find.text('授权已失效，请重新选择目录'));
      expect(find.text('更换存储目录'), findsOneWidget);
      await tester.tapWhenReady(find.text('恢复默认私有目录'));
      await tester.see(find.text('仅解除目录绑定，不会删除外部目录里的本地漫画、已下载章节或备份文件。'));
      await tester.tapWhenReady(find.text('取消'));
      await tester.see(find.text(_external));
      expect(workspace.resets, 0);
      await tester.tapWhenReady(find.text('恢复默认私有目录'));
      await tester.tapWhenReady(find.text('恢复默认'));
      await tester.see(find.text('应用私有目录'));
      expect(workspace.resets, 1);
      expect(find.text('恢复默认私有目录'), findsNothing);
      expect(find.text('授权已失效，请重新选择目录'), findsNothing);
    },
    initial: const MangaStorageLocation(
      mode: MangaStorageMode.external,
      displayPath: _external,
      available: false,
      error: '目录授权已失效，请重新选择',
    ),
  );

  for (final ios in [true, false]) {
    check(
      ios ? 'iOS 可选文件 App 或其他目录' : '鸿蒙只提供公共下载目录',
      (tester, workspace) async {
        final action = find.textContaining(ios ? '使用「文件」App 目录' : '启用公共下载目录');
        await tester.see(action);
        expect(find.text('选择其他目录'), ios ? findsOneWidget : findsNothing);
        expect(find.text('选择外部存储目录'), findsNothing);
        await tester.tapWhenReady(action);
        await tester.see(find.text('恢复默认私有目录'));
        expect(workspace.location.displayPath, ios ? '我的 iPhone › SuperXD › Manga' : '下载 › SuperXD › Manga');
        expect(workspace.scans, 1);
      },
      initial: MangaStorageLocation(
        mode: MangaStorageMode.private,
        supportsCustomPicker: ios,
        supportsAppDocumentsShortcut: ios,
      ),
    );
  }
}
