import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_more_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_restore_guide.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_storage_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';

import 'anime_ui_support.dart';
import 'form_layout_support.dart';
import 'text_fit_support.dart';

final class _Workspace extends Fake implements AnimeGatewayPort {
  AnimeMaintenancePreferences saved = const AnimeMaintenancePreferences();
  bool failLoad = false;
  bool denied = false;
  bool failSchedule = false;
  bool failSettings = false;
  bool failWidget = false;
  int publishes = 0;
  int opens = 0;
  AnimeSettings settings = const AnimeSettings();
  Completer<void>? pending;
  int saves = 0;

  Future<AnimeMaintenancePreferences> load() async {
    if (failLoad) throw StateError('读取失败');
    return saved;
  }

  Future<void> save(AnimeMaintenancePreferences next) async {
    saves++;
    await pending?.future;
    if (denied) throw const AnimeNotificationDenied();
    saved = next;
    if (failSchedule) throw const AnimeScheduleException();
  }

  late final maintenance = AnimeMaintenancePort(load: load, save: save);
  late final service = AnimeService(
    workspace: this,
    bindUi: (_) => AnimeUiPorts(
      maintenance: maintenance,
      publishAnimeWidget: () async {
        publishes++;
        if (failWidget) throw StateError('桌面更新未确认');
      },
      openAnimeFormManager: () async {
        opens++;
        return true;
      },
    ),
  );

  @override
  Future<void> saveSettings(AnimeSettings value) async {
    if (failSettings) throw StateError('偏好写入失败');
    settings = value;
  }

  @override
  Future<void> clearAll() async => saved = const AnimeMaintenancePreferences();

  @override
  Future<void> close() async {}
}

Future<_Workspace> _open(WidgetTester tester, {required AnimeSettingsSection section, bool failLoad = false}) async {
  final store = _Workspace()..failLoad = failLoad;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 720);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(palette: CampusPalette.values.first),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
        child: child!,
      ),
      home: AnimeSettingsPage(service: store.service, initialSection: section),
    ),
  );
  await tester.pumpAndSettle();
  return store;
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

bool _value(WidgetTester tester, String label) =>
    tester.widget<CampusSwitchTile>(find.ancestor(of: find.text(label), matching: find.byType(CampusSwitchTile))).value;

void _case(
  String name,
  Future<void> Function(WidgetTester, _Workspace) body, {
  bool failLoad = false,
  AnimeSettingsSection section = AnimeSettingsSection.reminders,
}) {
  testWidgets(name, (tester) async {
    final store = await _open(tester, section: section, failLoad: failLoad);
    try {
      await body(tester, store);
    } finally {
      if (store.pending case final pending? when !pending.isCompleted) pending.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await store.service.close();
    }
  });
}

void main() {
  _managementTests();
  testWidgets('桌面快照未更新时不打开卡片管理，恢复后可以重试', (tester) async {
    debugCampusOsOverride = CampusOs.ohos;
    addTearDown(() => debugCampusOsOverride = null);
    final store = _Workspace()..failWidget = true;
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(palette: CampusPalette.values.first),
          home: Scaffold(body: AnimeMoreView(service: store.service)),
        ),
      );
      const label = '添加追番桌面卡片';
      await tester.scrollUntilVisible(find.text(label), 180, scrollable: find.byType(Scrollable).first);
      await _tap(tester, label);
      expect(store.opens, 0);
      expect(find.text('追番卡片更新失败，请重试'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      store.failWidget = false;
      await _tap(tester, label);
      expect(store.opens, 1);
      expect(store.publishes, 2);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await store.service.close();
    }
  });

  _case('开启无痕时撤卡失败，保留已保存的开关并提示前台重试', (tester, store) async {
    store.failWidget = true;
    await _tap(tester, '无痕模式');
    expect(store.settings.incognito, isTrue);
    expect(_value(tester, '无痕模式'), isTrue);
    expect(store.publishes, 1);
    expect(find.textContaining('桌面卡片撤下未确认，回到前台时重试'), findsOneWidget);
    expect(find.text('设置未保存，请重试'), findsNothing);
  }, section: AnimeSettingsSection.privacy);

  _case('无痕设置写入失败，保留原值且不误报桌面撤卡', (tester, store) async {
    store.failSettings = true;
    await _tap(tester, '无痕模式');
    expect(store.settings.incognito, isFalse);
    expect(_value(tester, '无痕模式'), isFalse);
    expect(store.publishes, 0);
    expect(find.text('设置未保存，请重试'), findsOneWidget);
    expect(find.textContaining('桌面卡片撤下未确认'), findsNothing);
  }, section: AnimeSettingsSection.privacy);

  _case('追番更新提醒默认关闭，开关直接生效并说明定时联网', (tester, store) async {
    expect(_value(tester, '新集播出时提醒'), isFalse);
    expect(_value(tester, '仅 Wi-Fi'), isTrue);
    expect(_value(tester, '校园免打扰时段静音'), isTrue);
    expect(find.text('每 12 小时'), findsOneWidget);
    expect(find.textContaining('定时查询 Bangumi'), findsOneWidget);
    expect(store.saves, 0);
    await _tap(tester, '新集播出时提醒');
    expect(find.text('允许自动联网？'), findsNothing);
    expect(store.saved.enabled, isTrue);
    expect(_value(tester, '新集播出时提醒'), isTrue);
    await _tap(tester, '新集播出时提醒');
    expect(store.saved.enabled, isFalse);
    expect(store.saves, 2);
  });

  _case('检查频率与两个限制逐项更新，保留最新后台时间，清空后重新读取', (tester, store) async {
    expect(scanTexts(tester).where((issue) => issue.kind.startsWith('clip-') || issue.kind == 'parent-clip'), isEmpty);
    final last = DateTime.utc(2026, 1, 1);
    store.saved = store.saved.copyWith(lastCheckedAt: last);
    for (final hours in [6, 24]) {
      await _tap(tester, '检查频率');
      await _tap(tester, '每 $hours 小时');
      expect(store.saved.intervalHours, hours);
    }
    await _tap(tester, '仅 Wi-Fi');
    await _tap(tester, '校园免打扰时段静音');
    expect(store.saved.lastCheckedAt, last);
    expect(store.saved.wifiOnly, isFalse);
    expect(store.saved.respectQuietHours, isFalse);
    expect(store.saved.enabled, isFalse);
    expect(store.saves, 4);
    expect(await store.service.clearAll(), isTrue);
    await tester.pumpAndSettle();
    expect(_value(tester, '仅 Wi-Fi'), isTrue);
    expect(find.text('每 12 小时'), findsOneWidget);
  });

  _case('通知权限被拒保留原值，排程失败回显已保存的值', (tester, store) async {
    store.denied = true;
    await _tap(tester, '新集播出时提醒');
    expect(find.textContaining('未获得通知权限'), findsOneWidget);
    expect(_value(tester, '新集播出时提醒'), isFalse);
    store.denied = false;
    store.failSchedule = true;
    await _tap(tester, '新集播出时提醒');
    expect(find.text('设置已保存，后台排程未确认'), findsOneWidget);
    expect(_value(tester, '新集播出时提醒'), isTrue);
    expect(find.text('设置未保存，请重试'), findsNothing);
  });

  _case('读取失败可重试，写入期间显示进度、保留原值并拦住第二次操作', (tester, store) async {
    store.failLoad = false;
    await _tap(tester, '读取设置失败，点按重试');
    final gate = store.pending = Completer<void>();
    await tester.tap(find.text('仅 Wi-Fi'));
    await tester.pump();
    expect(find.byType(CampusProgressRing), findsOneWidget);
    expect(_value(tester, '仅 Wi-Fi'), isTrue);
    await tester.tap(find.text('校园免打扰时段静音'), warnIfMissed: false);
    await tester.pump();
    expect(store.saves, 1);
    gate.complete();
    await tester.pumpAndSettle();
    expect(_value(tester, '仅 Wi-Fi'), isFalse);
    expect(_value(tester, '校园免打扰时段静音'), isTrue);
  }, failLoad: true);
}

class _Management extends FakeAnimeWorkspace
    implements AnimeWebDavPort, AnimeDetailPort, AnimeDownloadsPort, AnimeExtensionsPort, AnimeImagePort {
  final changes = StreamController<void>.broadcast();
  bool missing = false;
  bool pending = false;
  int scans = 0;
  int queries = 0;
  int removed = 0;
  bool blocked = false;
  bool cancelled = false;
  int cleared = 0;
  bool resetting = false;
  int staleReads = 0;
  int bytes = 5 << 30;
  bool queueUnavailable = false;

  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() async => const [];

  @override
  Future<List<AnimeExtensionItem>> installedSources() async => const [];

  @override
  Future<List<AnimePluginRepo>> listPluginRepos() async => const [];

  @override
  Future<AnimeWebDavProfile> readWebDavProfile() async => const AnimeWebDavProfile();

  @override
  bool get browseAllowed => true;

  @override
  Future<List<AnimePendingRule>> listPendingRestoredRules({int offset = 0, int limit = 100}) async => [
    if (pending) AnimePendingRule(ruleId: 'test', name: '合成番源', kind: 'kazumiJson', updatedAt: DateTime.utc(2026)),
  ];

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async {
    final time = DateTime.utc(2026);
    return [
      AnimeFollowRecord(
        subjectId: 'bgm:42',
        updatedAt: time,
        status: AnimeFollowStatus.watching,
        subject: AnimeSubject(subjectId: 'bgm:42', title: missing ? 'bgm:42' : '合成星空', updatedAt: time),
      ),
    ];
  }

  @override
  Future<AnimeSubjectHydration> hydrateMissingSubjects({
    String after = '',
    int limit = 24,
    Future<void>? cancel,
  }) async {
    queries++;
    if (blocked) {
      await cancel;
      cancelled = true;
      throw StateError('已停止');
    }
    missing = false;
    return (updated: 1, failed: <String>[], nextCursor: null, failure: null);
  }

  @override
  Future<void> downloadsReady({bool retry = false}) async {
    if (queueUnavailable && !retry) throw StateError('离线目录不可读');
  }

  @override
  Stream<void> get downloadChanges => changes.stream;

  @override
  List<AnimeDownloadItem> get downloadTasks => const [];

  @override
  int get downloadUsedBytes {
    if (resetting) {
      staleReads++;
      throw StateError('旧队列已关闭');
    }
    return bytes;
  }

  @override
  Future<List<AnimeCorruptArtifact>> listCorruptArtifacts() async {
    scans++;
    return [if (removed == 0) (taskKey: 'orphan', bytes: 10 << 20)];
  }

  @override
  Future<int> cleanCorruptArtifacts({Set<String>? taskKeys}) async {
    expect(taskKeys, {'orphan'});
    return ++removed;
  }

  @override
  Future<void> clearAll() async {
    cleared++;
    resetting = true;
    changes.add(null);
    await Future<void>.value();
    resetting = false;
    bytes = 0;
  }

  @override
  Future<void> close() async => changes.close();
}

class _StorageService extends AnimeService {
  _StorageService(_Management workspace) : super(workspace: workspace);

  int covers = 6 << 20;
  bool coversUnavailable = false;

  @override
  Future<int> coverCacheBytes() async {
    if (coversUnavailable) throw StateError('封面目录不可读');
    return covers;
  }

  @override
  Future<bool> clearCoverCache() async {
    covers = 0;
    return true;
  }
}

void _managementTests() {
  testWidgets('恢复向导只查询本机，停止后保留占位，补齐后自动收起', (tester) async {
    final local = _Management()
      ..missing = true
      ..blocked = true;
    final service = AnimeService(workspace: local);
    try {
      expect(await service.load(), isTrue);
      await animePump(tester, AnimeSyncPage(service: service), width: 320);
      expect(local.queries, 0);
      await tester.tap(find.text('补全资料'));
      await tester.pump();
      expect(local.queries, 1);
      await tester.tap(find.text('停止补全'));
      await tester.pumpAndSettle();
      expect(local.cancelled, isTrue);
      expect(local.missing, isTrue);
      local.blocked = false;
      await _tap(tester, '补全资料');
      expect(local.queries, 2);
      expect(service.follows.single.subject!.displayTitle, '合成星空');
      expect(find.byTooltip('关闭恢复向导'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  testWidgets('待确认番源直达规则页，向导关闭不删除待办，重开同一工作区仍收起', (tester) async {
    final local = _Management()..pending = true;
    final service = AnimeService(workspace: local);
    try {
      await animePump(tester, Scaffold(body: AnimeRestoreGuide(service: service)));
      await tester.tap(find.textContaining('查看待确认番源'));
      await tester.pumpAndSettle();
      expect(tester.widget<AnimeExtensionsPage>(find.byType(AnimeExtensionsPage)).initialTab, AnimeExtensionsTab.rules);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭恢复向导'));
      await tester.pumpAndSettle();
      await animePump(tester, AnimeSyncPage(service: service));
      expect(find.textContaining('查看待确认番源'), findsNothing);
      expect(local.pending, isTrue);
      expect(local.queries, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  testWidgets('存储页订阅配额，手动检查并按审计结果清理残留，图片缓存独立清除', (tester) async {
    final local = _Management();
    final service = _StorageService(local);
    try {
      await animePump(tester, AnimeStoragePage(service: service), width: 320);
      expect(find.text('5 GB / 8 GB'), findsOneWidget);
      expect(find.text('5 GB'), findsOneWidget);
      expect(find.text('6 MB'), findsOneWidget);
      final row = find.ancestor(of: find.text('图片缓存'), matching: find.byType(CampusSettingRow));
      final clear = find.byTooltip('清理图片缓存');
      expect(tester.getRect(row).right - tester.getRect(clear).right, 16);
      expect(local.scans, 0);
      local.bytes = 8 << 30;
      local.changes.add(null);
      await tester.pumpAndSettle();
      expect(find.text('调整上限'), findsOneWidget);
      expect(find.text('8 GB'), findsOneWidget);
      await _tap(tester, '检查离线文件');
      expect(local.scans, 1);
      expect(find.textContaining('可回收 10 MB'), findsOneWidget);
      await _tap(tester, '清理残留');
      expect(local.removed, 0);
      await _tap(tester, '清理');
      expect(local.removed, 1);
      expect(find.text('0 B'), findsOneWidget);
      await _tap(tester, '图片缓存');
      expect(find.text('清理图片缓存？'), findsOneWidget);
      expect(service.covers, 6 << 20);
      await _tap(tester, '清理');
      expect(service.covers, 0);
      expect(local.cleared, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(local.changes.hasListener, isFalse);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  testWidgets('存储页显示读取失败，点击各行独立重新统计', (tester) async {
    final local = _Management()..queueUnavailable = true;
    final service = _StorageService(local)..coversUnavailable = true;
    try {
      await animePump(tester, AnimeStoragePage(service: service), width: 320);
      expect(find.text('读不到离线目录'), findsOneWidget);
      expect(find.text('统计失败'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      await _tap(tester, '离线视频');
      expect(find.text('5 GB'), findsOneWidget);
      expect(find.text('统计失败'), findsOneWidget);
      service.coversUnavailable = false;
      await _tap(tester, '图片缓存');
      expect(find.text('6 MB'), findsOneWidget);
      expect(find.text('清理图片缓存？'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  testWidgets('存储页清除全部一次确认涵盖凭据，清除期间旧下载事件不读取已关闭的队列', (tester) async {
    final local = _Management();
    final service = AnimeService(workspace: local);
    try {
      await animePump(tester, AnimeStoragePage(service: service));
      await _tap(tester, '清除全部动漫数据');
      expect(find.textContaining('离线文件'), findsWidgets);
      expect(find.text('继续'), findsNothing);
      expect(find.textContaining('同步凭据'), findsOneWidget);
      expect(local.cleared, 0);
      await _tap(tester, '确认清除');
      expect(local.cleared, 1);
      expect(local.staleReads, 0);
      expect(find.text('0 B / 8 GB'), findsOneWidget);
      expect(find.text('已清除动漫数据'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  testWidgets('管理页与检索页在手机、横屏和平板下适配深浅色及大字号', (tester) async {
    await loadCampusFonts(tester);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final local = _Management()..pending = true;
    final service = AnimeService(workspace: local);
    try {
      await service.load();
      final pages = [
        AnimeSearchPage(service: service, onOpen: (_, _) {}),
        AnimeImageSearchPage(service: service, onOpen: (_, _) {}),
        AnimeExtensionsPage(service: service),
        AnimeDownloadsPage(service: service),
        AnimeStoragePage(service: service),
        AnimeSyncPage(service: service, initialTab: AnimeSyncTab.webDav),
        AnimeSettingsPage(service: service),
      ];
      for (final width in [320, 360, 390, 411, 600, 720, 800, 900]) {
        for (final scale in [1.0, 1.3, if (width == 360) 2.0]) {
          for (final palette in [CampusPalette.values.first, CampusPalette.darkValues.first]) {
            final theme = campusTheme(palette: palette);
            tester.view.physicalSize = Size(width.toDouble(), width == 800 ? 360 : 800);
            for (final page in pages) {
              final label = '${page.runtimeType} $width × $scale ${palette.brightness}';
              await tester.pumpWidget(
                MaterialApp(
                  key: ValueKey(label),
                  theme: theme,
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      textScaler: TextScaler.linear(scale),
                      boldText: scale == 2,
                      highContrast: scale == 2,
                      disableAnimations: true,
                    ),
                    child: child!,
                  ),
                  home: page,
                ),
              );
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull, reason: label);
              final clips = scanTexts(tester).where((row) => row.kind.contains('clip'));
              expect(clips, isEmpty, reason: label);
            }
          }
        }
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });
}
