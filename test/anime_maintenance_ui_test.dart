import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_more_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_port.dart';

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
  late final service = AnimeService(workspace: this, bindUi: (_) => AnimeUiPorts(
    maintenance: maintenance,
    publishAnimeWidget: () async {
      publishes++;
      if (failWidget) throw StateError('桌面更新未确认');
    },
    openAnimeFormManager: () async {
      opens++;
      return true;
    },
  ));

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

Future<_Workspace> _open(WidgetTester tester, {bool failLoad = false}) async {
  final store = _Workspace()..failLoad = failLoad;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 720);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: campusTheme(palette: CampusPalette.values.first),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
      child: child!,
    ),
    home: AnimeSettingsPage(service: store.service),
  ));
  await tester.scrollUntilVisible(find.text('追番更新提醒'), 180, scrollable: find.byType(Scrollable).first);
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

bool _value(WidgetTester tester, String label) => tester.widget<CampusSwitchTile>(
  find.ancestor(of: find.text(label), matching: find.byType(CampusSwitchTile)),
).value;

void _case(String name, Future<void> Function(WidgetTester, _Workspace) body, {bool failLoad = false}) {
  testWidgets(name, (tester) async {
    final store = await _open(tester, failLoad: failLoad);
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
  testWidgets('桌面快照未更新时不打开卡片管理，恢复后可以重试', (tester) async {
    debugCampusOsOverride = CampusOs.ohos;
    addTearDown(() => debugCampusOsOverride = null);
    final store = _Workspace()..failWidget = true;
    try {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(palette: CampusPalette.values.first),
        home: Scaffold(body: AnimeMoreView(service: store.service)),
      ));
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
    await tester.scrollUntilVisible(find.text('无痕模式'), 180, scrollable: find.byType(Scrollable).first);
    await _tap(tester, '无痕模式');
    expect(store.settings.incognito, isTrue);
    expect(_value(tester, '无痕模式'), isTrue);
    expect(store.publishes, 1);
    expect(find.textContaining('桌面卡片撤下未确认，回到前台时重试'), findsOneWidget);
    expect(find.text('设置未保存，请重试'), findsNothing);
  });

  _case('无痕设置写入失败，保留原值且不误报桌面撤卡', (tester, store) async {
    store.failSettings = true;
    await tester.scrollUntilVisible(find.text('无痕模式'), 180, scrollable: find.byType(Scrollable).first);
    await _tap(tester, '无痕模式');
    expect(store.settings.incognito, isFalse);
    expect(_value(tester, '无痕模式'), isFalse);
    expect(store.publishes, 0);
    expect(find.text('设置未保存，请重试'), findsOneWidget);
    expect(find.textContaining('桌面卡片撤下未确认'), findsNothing);
  });

  _case('追番更新提醒默认关闭，启用须确认自动联网，关闭直接撤回', (tester, store) async {
    expect(_value(tester, '新集播出时提醒'), isFalse);
    expect(_value(tester, '仅 Wi-Fi'), isTrue);
    expect(_value(tester, '校园免打扰时段静音'), isTrue);
    expect(find.text('每 12 小时'), findsOneWidget);
    await _tap(tester, '新集播出时提醒');
    expect(find.textContaining('Bangumi'), findsOneWidget);
    await _tap(tester, '取消');
    expect(store.saves, 0);
    await _tap(tester, '新集播出时提醒');
    await _tap(tester, '允许');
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
    await _tap(tester, '允许');
    expect(find.textContaining('未获得通知权限'), findsOneWidget);
    expect(_value(tester, '新集播出时提醒'), isFalse);
    store.denied = false;
    store.failSchedule = true;
    await _tap(tester, '新集播出时提醒');
    await _tap(tester, '允许');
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
