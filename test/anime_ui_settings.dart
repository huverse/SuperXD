import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_shield.dart';

import 'anime_ui_settings_shield.dart' show shieldTests;
import 'text_fit_support.dart';

class _Store extends Fake implements AnimeGatewayPort, CinemaModePrefStore, AnimeDefaultsPort {
  @override
  bool danDanConfigured = false;

  final defaults = <AnimeDefault<Object>, Object>{};

  @override
  String? normalizeBangumiMirror(String raw) => raw.isEmpty || raw == 'https://catalog.example.org' ? raw : null;

  @override
  T currentDefault<T extends Object>(AnimeDefault<T> key) => (defaults[key] as T?) ?? key.initial;

  @override
  Future<void> saveDefault<T extends Object>(AnimeDefault<T> key, T value) async => defaults[key] = value;

  late final service = AnimeService(workspace: this, modePrefStore: this);
  AnimeSettings saved = const AnimeSettings();
  CinemaStartupMode startup = CinemaStartupMode.normal;
  CinemaMode last = CinemaMode.normal;
  Completer<void>? pending;
  bool reject = false;
  int writes = 0;
  int clears = 0;
  AnimeFollowSort? sorted;

  @override
  Future<void> saveStartupMode(CinemaStartupMode mode) async => startup = mode;

  @override
  Future<void> saveLastMode(CinemaMode mode) async => last = mode;

  @override
  Future<void> saveSettings(AnimeSettings settings) async {
    writes++;
    await pending?.future;
    if (reject) throw StateError('本机写入失败');
    saved = AnimeSettings.fromJson(settings.toJson());
  }

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async {
    sorted = query.sort;
    return [];
  }

  @override
  Future<List<AnimeShieldRule>> listShieldRules() async => [];

  @override
  Future<void> clearAll() async {
    clears++;
    defaults.clear();
    saved = const AnimeSettings();
  }

  @override
  Future<void> close() async {}
}

class _CoverService extends AnimeService {
  _CoverService({required super.workspace});
  int clears = 0;

  @override
  Future<int> coverCacheBytes() async => 1536 << 10;

  @override
  Future<bool> clearCoverCache() async {
    clears++;
    return true;
  }
}

Future<_Store> _open(WidgetTester tester, {bool dark = false}) async {
  final store = _Store();
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 720);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: campusTheme(palette: dark ? CampusPalette.darkValues.last : CampusPalette.values.first),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
      child: child!,
    ),
    home: AnimeSettingsPage(service: store.service),
  ));
  await tester.pumpAndSettle();
  return store;
}

Future<void> _select(WidgetTester tester, String label, [String? option]) async {
  final field = find.text(label);
  await tester.scrollUntilVisible(field, 180, scrollable: find.byType(Scrollable).first);
  await tester.pumpAndSettle();
  await tester.tap(field);
  await tester.pumpAndSettle();
  if (option != null) {
    final item = find.text(option).last;
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
  }
  expect(tester.takeException(), isNull);
  expect(scanTexts(tester).where((issue) => issue.kind.startsWith('clip-') || issue.kind == 'parent-clip'), isEmpty);
}

void _settingsTest(String name, Future<void> Function(WidgetTester tester, _Store store) exercise, {bool dark = false}) {
  testWidgets(name, (tester) async {
    final store = await _open(tester, dark: dark);
    try {
      await exercise(tester, store);
    } finally {
      if (store.pending case final pending? when !pending.isCompleted) pending.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await store.service.close();
    }
  });
}

void main() => settingsTests();

void settingsTests() {
  shieldTests();

  _settingsTest('公共目录按设备选择访问方式，无效镜像不写入', (tester, store) async {
    await _select(tester, '访问方式', 'API 优先');
    expect(store.saved.bangumiHostMode, AnimeBangumiHostMode.apiFirst);
    await _select(tester, '公共目录镜像');
    await tester.enterText(find.byType(TextFormField), 'http://example.org');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('仅填写公网 HTTPS 域名及可选端口'), findsOneWidget);
    expect(store.saved.bangumiMirror, isEmpty);
    await tester.enterText(find.byType(TextFormField), 'https://catalog.example.org');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.saved.bangumiMirror, 'https://catalog.example.org');
  });

  _settingsTest('动漫设置在 360dp 大字号下同步启动偏好及三个跳过策略', (tester, store) async {
    await _select(tester, '记住上次');
    expect((store.saved.startupMode, store.startup, store.last),
        (CinemaStartupMode.rememberLast, CinemaStartupMode.rememberLast, CinemaMode.anime));
    for (final (label, mode) in [('询问', AnimeSkipMode.ask), ('自动', AnimeSkipMode.automatic), ('关闭', AnimeSkipMode.off)]) {
      await _select(tester, label);
      expect(store.saved.skipMode, mode);
      expect(store.saved.startupMode, CinemaStartupMode.rememberLast);
    }
  });

  _settingsTest('默认倍速与自动连播独立于普通影院，下载并发分开调节', (tester, store) async {
    await _select(tester, '默认倍速', '1.5×');
    await _select(tester, '自动连播');
    await _select(tester, '同时下载', '4 集');
    await _select(tester, '分片并发', '6 路');
    expect(store.currentDefault(AnimeDefault.playbackSpeed), 1.5);
    expect(store.currentDefault(AnimeDefault.autoNext), isFalse);
    expect(store.currentDefault(AnimeDefault.episodeConcurrency), 4);
    expect(store.currentDefault(AnimeDefault.segmentConcurrency), 6);
  });

  _settingsTest('弹幕高级设置覆盖位置、避让、播放与密度、分来源过滤', (tester, store) async {
    await _select(tester, '弹幕高级设置');
    expect(store.service.danDanConfigured, isFalse);
    await _select(tester, '底部弹幕');
    await _select(tester, '底部避让', '20%');
    await _select(tester, '合并重复弹幕');
    await _select(tester, '同屏上限', '75 条');
    await _select(tester, '本地导入');
    expect(find.text('弹弹play 未配置'), findsOneWidget);
    expect(find.text('弹弹play'), findsNothing);
    expect(store.currentDefault(AnimeDefault.bottom), isTrue);
    expect(store.currentDefault(AnimeDefault.avoidBottomFraction), .2);
    expect(store.currentDefault(AnimeDefault.deduplication), isTrue);
    expect(store.currentDefault(AnimeDefault.maxOnScreen), 75);
    expect(store.currentDefault(AnimeDefault.local), isFalse);
  }, dark: true);

  _settingsTest('已配置的构建可在高级设置开关弹弹play', (tester, store) async {
    store.danDanConfigured = true;
    await _select(tester, '弹幕高级设置');
    expect(store.service.danDanConfigured, isTrue);
    await _select(tester, '弹弹play');
    expect(store.currentDefault(AnimeDefault.danDan), isFalse);
  });

  _settingsTest('默认弹幕、透明度、速度、字号和区域逐项保存，屏蔽词入口可达', (tester, store) async {
    await _select(tester, '默认开启弹幕');
    await _select(tester, '不透明度', '70%');
    await _select(tester, '滚动速度', '1.25×');
    await _select(tester, '弹幕字号', '22 px');
    await _select(tester, '显示区域', '75%');
    final settings = store.saved;
    expect(settings.danmakuEnabled, isTrue);
    expect((settings.danmakuOpacity, settings.danmakuSpeed, settings.danmakuFontSize, settings.danmakuArea),
        (.7, 1.25, 22.0, .75));
    await _select(tester, '屏蔽词管理');
    expect(find.byType(AnimeShieldPage), findsOneWidget);
  }, dark: true);

  _settingsTest('下载配额与设置共用写入，外观和隐私切换保留已选配额', (tester, store) async {
    await _select(tester, '离线配额', '16 GiB');
    expect(store.saved.offlineQuotaBytes, 16 << 30);
    expect(find.text('16 GiB'), findsOneWidget);
    await _select(tester, '列表');
    await _select(tester, '追番排序', '评分');
    await _select(tester, '无痕模式');
    expect(store.saved.incognito, isTrue);
    expect(store.saved.followLayout, AnimeFollowLayout.list);
    expect(store.sorted, AnimeFollowSort.rating);
    expect(store.saved.offlineQuotaBytes, 16 << 30);
  });

  _settingsTest('设置写入期间保留原值、原地指示，失败后可以重试', (tester, store) async {
    final pending = store.pending = Completer<void>();
    store.reject = true;
    await tester.tap(find.text('自动'));
    await tester.pump();
    expect(find.byType(CampusProgressRing), findsOneWidget);
    expect(store.saved.skipMode, AnimeSkipMode.off);
    await tester.tap(find.text('询问'));
    await tester.pump();
    expect(store.writes, 1);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('设置未保存，请重试'), findsOneWidget);
    expect(find.byType(CampusProgressRing), findsNothing);
    expect(store.service.settings.skipMode, AnimeSkipMode.off);
    store.reject = false;
    await _select(tester, '自动');
    expect(store.saved.skipMode, AnimeSkipMode.automatic);
    expect(store.writes, 2);
  });

  _settingsTest('动漫封面按需单独统计，空缓存不触发全库清理', (tester, store) async {
    await tester.tap(find.byTooltip('数据管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除封面缓存'));
    await tester.pumpAndSettle();
    expect(find.text('暂无封面缓存'), findsOneWidget);
    expect(store.clears, 0);
  });

  testWidgets('清除封面提示实际容量，取消保留，确认只清缓存', (tester) async {
    final store = _Store();
    final service = _CoverService(workspace: store);
    try {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(palette: CampusPalette.values.first),
        home: Scaffold(body: Center(child: AnimeDataMenu(service: service))),
      ));
      for (final label in ['取消', '清除']) {
        await tester.tap(find.byTooltip('数据管理'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('清除封面缓存'));
        await tester.pumpAndSettle();
        expect(find.textContaining('1.5 MiB'), findsOneWidget);
        expect(service.clears, 0);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      expect(find.text('已清除封面缓存'), findsOneWidget);
      expect(service.clears, 1);
      expect(store.clears, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  _settingsTest('动漫设置清除数据须二次确认，取消后保留原设置', (tester, store) async {
    await _select(tester, '动漫');
    for (final action in ['取消', '确认清除']) {
      await tester.tap(find.byTooltip('数据管理'));
      await tester.pumpAndSettle();
      for (final label in ['清除动漫数据', '继续', action]) {
        expect(store.clears, 0);
        expect(store.saved.startupMode, CinemaStartupMode.anime);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
    }
    expect(store.clears, 1);
    expect(store.saved.startupMode, CinemaStartupMode.normal);
    expect(store.startup, CinemaStartupMode.normal);
    expect(store.last, CinemaMode.normal);
  });
}
