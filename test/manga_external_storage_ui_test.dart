import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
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
  final cleaned = <String>[];
  MangaStorageBreakdown? measurement;
  MangaMaintenancePreferences preferencesData = const MangaMaintenancePreferences();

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
  Future<MangaStorageBreakdown> storageBreakdown() async {
    if (measurement case final value?) return value;
    if (location.mode == MangaStorageMode.external) {
      return location.available
          ? const MangaStorageBreakdown(localBytes: 3 << 20, offlineBytes: 8 << 20)
          : const MangaStorageBreakdown();
    }
    return MangaStorageBreakdown(
      localBytes: 3 << 20,
      offlineBytes: 8 << 20,
      pageCacheBytes: cleaned.contains('读图缓存') ? 0 : 2 << 20,
      coverCacheBytes: cleaned.contains('封面缓存') ? 0 : 1 << 20,
      backupBytes: 4 << 20,
      databaseBytes: cleaned.contains('数据库') ? 1 << 20 : 2 << 20,
    );
  }

  @override
  Future<int> clearPageCache() async {
    cleaned.add('读图缓存');
    return 2 << 20;
  }

  @override
  Future<int> clearCoverCache() async {
    cleaned.add('封面缓存');
    return 1 << 20;
  }

  @override
  Future<int> compactDatabase() async {
    cleaned.add('数据库');
    return 1 << 20;
  }

  @override
  Future<MangaMaintenancePreferences> maintenancePreferences() async => preferencesData;
  @override
  Future<void> updateMaintenancePreferences(MangaMaintenanceEdit edit) async {
    preferencesData = edit(preferencesData);
  }
  @override
  Future<List<MangaBackupReviewItem>> reviewItems({int offset = 0, int limit = 100}) async => const [];
  @override
  Future<DateTime?> lastBackupExport() async => null;
  @override
  Future<DateTime?> lastSidecarExport() async => null;
  @override
  Future<void> recordSidecarExport() async {}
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
    double width = 360,
    double scale = 1.3,
  }) {
    testWidgets(title, (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(tester.view.reset);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final workspace = _Workspace(initial);
      final service = MangaService(workspace: workspace, publisher: FakePublisher());
      final runtime = MangaTestRuntime(service);
      service.reportAccess(runtime, unlocked: true);
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: campusTheme(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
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

  Finder row(String title) => find.byWidgetPredicate((w) => w is CampusSettingRow && w.title == title);

  check('存储位置与子目录均可直接搜到，绑定后扫描并刷新占用，取消更换保留绑定', (tester, workspace) async {
    await tester.see(find.byType(TextField));
    for (final (keyword, title) in const [
      ('存储位置', '存储位置'),
      ('外部目录', '存储位置'),
      ('应用私有目录', '存储位置'),
      ('更换存储目录', '更换存储目录'),
      ('使用「文件」App 目录', '使用「文件」App 目录'),
      ('local', '目录结构'),
      ('downloads', '目录结构'),
      ('autobackup', '目录结构'),
    ]) {
      await tester.enterText(find.byType(TextField), keyword);
      await tester.pump();
      expect(row(title), findsOneWidget, reason: keyword);
      expect(tester.widget<CampusSettingRow>(row(title)).subtitle, '数据与存储 › 存储位置', reason: keyword);
      expect(find.text('书架'), findsNothing);
    }
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.see(find.text('应用私有目录'));
    expect(row('存储位置').hitTestable(), findsOneWidget);
    expect(row('目录结构'), findsNothing);
    expect(find.textContaining('标准备份会另存未加密副本'), findsOneWidget);
    expect(find.text('恢复默认私有目录'), findsNothing);
    await tester.tapWhenReady(find.text('选择外部存储目录'));
    await tester.see(find.text('共 2 本，7 章'));
    expect(workspace.scans, 1);
    expect(find.text(_external), findsOneWidget);
    expect(find.text('目录结构'), findsOneWidget);
    expect(find.descendant(of: row('目录结构'), matching: find.textContaining('autobackup/')), findsOneWidget);
    await tester.see(find.text('3 MiB'));
    await tester.tapWhenReady(find.text('更换存储目录'));
    await tester.see(find.text(_external));
    expect((workspace.picks, workspace.scans, workspace.resets), (2, 1, 0));
  }, hub: true);

  check(
    '无自选目录权限时目录搜索只定位到存储位置，不暴露选择器',
    (tester, workspace) async {
      await tester.see(find.byType(TextField));
      await tester.enterText(find.byType(TextField), '选择其他目录');
      await tester.tapWhenReady(row('选择其他目录'));
      await tester.see(find.text('应用私有目录'));
      expect(row('存储位置').hitTestable(), findsOneWidget);
      expect(row('目录结构'), findsNothing);
      expect(row('启用公共下载目录'), findsOneWidget);
      expect(row('选择外部存储目录'), findsNothing);
      expect(row('选择其他目录'), findsNothing);
      expect((workspace.picks, workspace.scans), (0, 0));
    },
    initial: const MangaStorageLocation(mode: MangaStorageMode.private, supportsCustomPicker: false),
    hub: true,
  );

  check('占用按六项分成三段，行尾清理只释放本项并刷新总计', (tester, workspace) async {
    await tester.see(find.text('共 20 MiB'));
    expect(find.text('漫画内容 11 MiB'), findsOneWidget);
    expect(find.text('缓存 3 MiB'), findsOneWidget);
    expect(find.text('备份与数据库 6 MiB'), findsOneWidget);
    final bar = tester.getRect(find.byKey(const ValueKey('manga-storage-usage')));
    expect(bar.height, 12);
    final segments = [
      for (var i = 0; i < 3; i++)
        tester.getRect(find.byKey(ValueKey('manga-storage-segment-$i'))),
    ];
    expect(segments.first.left, closeTo(bar.left, .01));
    expect(segments.last.right, closeTo(bar.right, .01));
    for (final (i, rect) in segments.indexed) {
      expect(rect.width, closeTo((bar.width - 4) * [11, 3, 6][i] / 20, .01));
      expect(rect.height, 12);
      if (i > 0) expect(rect.left - segments[i - 1].right, closeTo(2, .01));
    }
    for (final (name, tooltip, released, total) in const [
      ('读图缓存', '清理读图页缓存', 2, 18),
      ('封面缓存', '清理封面缓存', 1, 17),
      ('数据库', '回收数据库空间', 1, 16),
    ]) {
      final action = find.descendant(of: row(name), matching: find.byTooltip(tooltip));
      await tester.checkMangaTarget(action);
      expect(find.descendant(of: row(name), matching: find.text('清理')), findsOneWidget);
      await tester.tap(action);
      await tester.see(find.text('已释放 $released MiB'));
      expect(find.text('共 $total MiB'), findsOneWidget);
    }
    expect(workspace.cleaned, ['读图缓存', '封面缓存', '数据库']);
    expect(find.text('缓存 0 B'), findsOneWidget);
    expect(find.text('备份与数据库 5 MiB'), findsOneWidget);
    expect(find.byKey(const ValueKey('manga-storage-segment-1')), findsNothing);
  });

  check(
    '容量悬殊时小段保留 4dp，空段不占位，整条仍在 320dp 屏内',
    (tester, workspace) async {
      await tester.see(find.text('共 20 MiB'));
      final page = tester.widget<MangaStorageSettingsPage>(find.byType(MangaStorageSettingsPage));
      workspace.measurement = const MangaStorageBreakdown(offlineBytes: 1 << 30, pageCacheBytes: 3, databaseBytes: 7);
      page.service.refresh();
      await tester.see(find.text('缓存 3 B'));
      final bar = tester.getRect(find.byKey(const ValueKey('manga-storage-usage')));
      final boxes = [
        for (var i = 0; i < 3; i++)
          tester.getRect(find.byKey(ValueKey('manga-storage-segment-$i'))),
      ];
      expect(boxes[0].width, closeTo(bar.width - 12, .01));
      expect(boxes[1].width, 4);
      expect(boxes[2].width, 4);
      expect(boxes.last.right, closeTo(bar.right, .01));
      workspace.measurement = const MangaStorageBreakdown();
      page.service.refresh();
      await tester.see(find.text('共 0 B'));
      for (var i = 0; i < 3; i++) {
        expect(find.byKey(ValueKey('manga-storage-segment-$i')), findsNothing);
      }
      expect(tester.takeException(), isNull);
    },
    width: 320,
  );

  check(
    '320dp 双倍字号保留长路径与完整容量，自动备份说明外部副本，导入入口可用',
    (tester, workspace) async {
      final path = find.text(workspace.location.displayPath);
      await tester.see(path);
      final scroll = find.byType(Scrollable).first;
      for (final target in [find.text('共 11 MiB'), path, find.text('自动备份并保存外部副本')]) {
        await tester.scrollUntilVisible(target, 320, scrollable: scroll);
        await tester.pumpAndSettle();
        expect(target.hitTestable(), findsOneWidget);
        tester.checkMangaLayout('320dp 双倍字号 $target');
      }
      final notice = find.textContaining('副本未加密');
      expect(notice, findsOneWidget);
      expect(tester.widget<Text>(notice).data, contains('阅读历史、追踪和笔记'));
      await tester.tapWhenReady(find.text('自动备份并保存外部副本'));
      expect(workspace.preferencesData.autoBackup, isTrue);
      await tester.tapWhenReady(find.text('导入与备份'));
      await tester.see(find.byType(MangaBackupPage));
      expect(find.text('导入漫画'), findsOneWidget);
    },
    width: 320,
    scale: 2,
    initial: const MangaStorageLocation(
      mode: MangaStorageMode.external,
      displayPath: '内部存储/合成图书馆/长期阅读与归档/外部漫画目录/漫画与下载/收藏',
    ),
  );

  check('保留份数菜单打开后后台完成备份，确认时只改份数', (tester, workspace) async {
    await tester.see(find.text('应用私有目录'));
    await tester.scrollUntilVisible(find.text('保留份数'), 320, scrollable: find.byType(Scrollable).first);
    await tester.tapWhenReady(find.text('保留份数'));
    await tester.see(find.text('5 份'));
    final latest = workspace.preferencesData.copyWith(
      lastSummary: '已创建私有备份',
      lastBackupAt: DateTime.utc(2026, 12, 21),
      wifiOnly: false,
    );
    workspace.preferencesData = latest;
    await tester.tapWhenReady(find.text('5 份'));
    await tester.pumpAndSettle();
    expect(workspace.preferencesData.toJson(), latest.copyWith(backupKeepCount: 5).toJson());
    expect(find.text('5 份'), findsOneWidget);
  });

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

  check(
    '解除外部目录绑定的确认跨过锁屏或恢复时失效',
    (tester, workspace) async {
      await tester.see(find.text(_external));
      final page = tester.widget<MangaStorageSettingsPage>(find.byType(MangaStorageSettingsPage));
      final service = page.service..mangaPinEnabled = true;
      for (final restore in [false, true]) {
        await tester.tapWhenReady(find.text('恢复默认私有目录'));
        await tester.see(find.text('恢复默认私有目录？'));
        if (restore) {
          service.refresh(restored: true);
        } else {
          service.reportAccess(page.runtime, unlocked: false);
          service.reportAccess(page.runtime, unlocked: true);
        }
        await tester.tapWhenReady(find.text('恢复默认'));
        await tester.pumpAndSettle();
        expect(workspace.resets, 0);
        expect(find.text(_external), findsOneWidget);
      }
    },
    initial: const MangaStorageLocation(mode: MangaStorageMode.external, displayPath: _external),
  );

  check(
    '在系统设置撤销外部授权，返回后更新提示和占用，不执行重扫或重绑',
    (tester, workspace) async {
      await tester.see(find.text(_external));
      expect(find.text('授权已失效，请重新选择目录'), findsNothing);
      final change = tester.binding.handleAppLifecycleStateChanged;
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.hidden);
      workspace.location = const MangaStorageLocation(
        mode: MangaStorageMode.external,
        displayPath: _external,
        available: false,
      );
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.resumed);
      await tester.see(find.text('授权已失效，请重新选择目录'));
      expect(row('更换存储目录'), findsOneWidget);
      expect(tester.widget<CampusSettingRow>(row('离线章节')).status, '0 B');
      expect((workspace.picks, workspace.scans, workspace.resets), (0, 0, 0));
    },
    initial: const MangaStorageLocation(mode: MangaStorageMode.external, displayPath: _external),
  );

  for (final ios in [true, false]) {
    check(
      ios ? 'iOS 可选文件 App 或其他目录' : '鸿蒙只提供公共下载目录',
      (tester, workspace) async {
        final action = find.textContaining(ios ? '使用「文件」App 目录' : '启用公共下载目录');
        await tester.see(action);
        expect(find.text('选择其他目录'), ios ? findsOneWidget : findsNothing);
        expect(find.text('选择外部存储目录'), findsNothing);
        for (final label in [action, if (ios) find.text('选择其他目录')]) {
          final row = find.ancestor(of: label, matching: find.byType(CampusSettingRow));
          expect(
            find.descendant(of: row, matching: find.textContaining('标准备份会另存未加密副本，可能含历史、追踪和笔记')),
            findsOneWidget,
          );
        }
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
