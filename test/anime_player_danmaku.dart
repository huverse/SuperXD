import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/danmaku/anime_danmaku_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_danmaku_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';

const _episode = AnimeEpisode(
  subjectId: 'sky',
  seasonId: 's1',
  episodeId: 'e1',
);

class _DanmakuWorkspace extends Fake implements AnimeGatewayPort {
  @override
  bool danDanConfigured = true;
  var settings = const AnimeSettings(danmakuEnabled: true, danmakuArea: 1);
  AnimeDanmakuMap? mapping = AnimeDanmakuMap(
    subjectId: _episode.subjectId,
    episodeId: _episode.episodeId,
    provider: 'danDan',
    danmakuId: '17',
    updatedAt: DateTime.utc(2026),
  );
  final rules = <AnimeShieldRule>[];
  final requests = <int>[];
  final started = Completer<void>();
  bool failMapRead = false;
  Completer<void>? delayMapRead;
  Completer<List<AnimeDanmakuItem>>? pending;
  List<AnimeDanmakuItem> comments = const [
    AnimeDanmakuItem(timeSec: 0, text: '开场', source: AnimeDanmakuSource.danDan),
  ];

  @override
  Future<AnimeSettings> loadSettings() async => settings;
  @override
  Future<void> saveSettings(AnimeSettings value) async => settings = value;
  @override
  Future<List<AnimeShieldRule>> listShieldRules() async => rules;
  @override
  Future<void> saveShieldRule(AnimeShieldRule rule) async => rules.add(rule);
  @override
  Future<void> deleteShieldRule(String ruleId) async => rules.removeWhere((rule) => rule.ruleId == ruleId);
  @override
  Future<AnimeDanmakuMap?> loadDanmakuMap(
    String subjectId,
    String episodeId,
  ) async {
    if (failMapRead) throw StateError('读取失败');
    if (delayMapRead case final delay?) await delay.future;
    return mapping?.subjectId == subjectId && mapping?.episodeId == episodeId ? mapping : null;
  }

  @override
  Future<void> saveDanmakuMap(AnimeDanmakuMap value) async => mapping = value;
  @override
  Future<List<AnimeDanmakuItem>> fetchDanmaku(int episodeId) {
    requests.add(episodeId);
    if (!started.isCompleted) started.complete();
    return pending?.future ?? Future.value(comments);
  }
}

AnimeDanmakuSession _session(
  _DanmakuWorkspace workspace, {
  WidgetTester? tester,
  bool offline = false,
  AnimeEpisode episode = _episode,
  String? cachePath,
  AnimePlayerSidecar? sidecar,
  ValueNotifier<double>? avoid,
  Future<void> Function(String)? sendChat,
  AnimeDanDanSearch? searchDanDan,
  AnimeDanDanMatch? matchDanDan,
  bool Function()? danmakuAutoAllowed,
}) {
  final start = tester?.binding.clock.now();
  final clock = AnimeMediaClock(
    now: tester == null
        ? null
        : () => tester.binding.clock.now().difference(start!),
  );
  final bottom = avoid ?? ValueNotifier<double>(0);
  final session = AnimeDanmakuSession(
    workspace: workspace,
    clock: clock,
    episode: episode,
    offline: offline,
    settings: workspace.settings,
    cachePath: cachePath,
    sidecar: () => sidecar,
    avoidBottomFraction: bottom,
    sendChat: sendChat,
    searchDanDan: searchDanDan,
    matchDanDan: matchDanDan,
    danmakuAutoAllowed: danmakuAutoAllowed,
  );
  addTearDown(() {
    session.dispose();
    clock.dispose();
    bottom.dispose();
  });
  return session;
}

Future<void> _play(WidgetTester tester, AnimeDanmakuSession session) async {
  session.clock.update(playing: true);
  await tester.pumpWidget(
    Directionality(textDirection: TextDirection.ltr, child: session.overlay()),
  );
  await tester.pump();
}

void main() => registerDanmakuTests();

void registerDanmakuTests() {
  group('播放器弹幕会话', () {
    testWidgets('T18 未配置时明确禁用弹弹play，抽屉保留本机文件与核心样式', (tester) async {
      final workspace = _DanmakuWorkspace()..danDanConfigured = false;
      final session = _session(workspace, tester: tester);
      await session.initialize();
      await session.importFile(
        utf8.encode('{"comments":[{"m":"合成","p":"0,1,255"}]}'),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
              child: SizedBox(width: 320, height: 270, child: session.panel()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('本机文件 1 条'), findsOneWidget);
      expect(find.text('可导入本机弹幕'), findsOneWidget);
      expect(find.text('手动选择剧集'), findsNothing);
      expect(find.byType(CampusSlider), findsNWidgets(4));
      expect(find.byType(CampusGlassChip), findsNothing);
      final unavailable = tester.widget<CampusSwitchTile>(
        find.widgetWithText(CampusSwitchTile, '弹弹play 未配置'),
      );
      expect(unavailable.value, isFalse);
      expect(
        tester
            .widget<CampusReloadGuard>(
              find.ancestor(
                of: find.text('弹弹play 未配置'),
                matching: find.byType(CampusReloadGuard),
              ),
            )
            .loading,
        isTrue,
      );
      await tester.tap(find.text('弹弹play 未配置'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(workspace.requests, isEmpty);
      final more = find.text('更多弹幕设置');
      await tester.ensureVisible(more);
      await tester.pumpAndSettle();
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(find.text('弹弹play'), findsNothing);
      expect(find.text('哔哩哔哩'), findsNothing);
      expect(find.text('巴哈姆特'), findsNothing);
      expect(find.text('本机'), findsOneWidget);
      expect(find.text('房间弹幕'), findsNothing);
      expect(find.text('房间聊天'), findsNothing);
      expect(workspace.requests, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('弹幕映射未知时不写偏移或匹配，重试恢复原有分集', (tester) async {
      final workspace = _DanmakuWorkspace()..failMapRead = true;
      final original = workspace.mapping;
      final session = _session(
        workspace,
        tester: tester,
        danmakuAutoAllowed: () => true,
        matchDanDan: (_, _) async => 999,
      );
      await session.initialize();
      await session.setOffset(500);
      await session.mapEpisode(789);
      expect(workspace.mapping, same(original));
      expect(workspace.requests, isEmpty);
      await tester.pumpWidget(
        MaterialApp(theme: campusTheme(), home: Scaffold(body: session.panel())),
      );
      expect(find.text('弹幕映射读取失败'), findsOneWidget);
      expect(find.byTooltip('偏移归零'), findsNothing);
      expect(find.text('手动选择剧集'), findsNothing);
      workspace.failMapRead = false;
      await tester.tap(find.text('重试读取设置'));
      await tester.pumpAndSettle();
      expect(find.text('弹幕映射读取失败'), findsNothing);
      expect(find.byTooltip('偏移归零'), findsOneWidget);
      expect(workspace.requests, [17]);
      await session.setOffset(1500);
      expect(workspace.mapping?.provider, 'danDan');
      expect(workspace.mapping?.danDanEpisodeId, 17);
      expect(workspace.mapping?.offsetMs, 1500);
    });

    testWidgets('映射重读成功替换临时线路弹幕，仍使用原分集', (tester) async {
      final workspace = _DanmakuWorkspace()..failMapRead = true;
      final session = _session(
        workspace,
        tester: tester,
        danmakuAutoAllowed: () => true,
        sidecar: (_, {required automatic}) async => utf8.encode('<i><d p="0,5,18,255">线路</d></i>'),
      );
      await session.initialize();
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Scaffold(body: session.panel())));
      expect(find.text('线路附带 1 条'), findsOneWidget);
      workspace.failMapRead = false;
      await tester.tap(find.text('重试读取设置'));
      await tester.pumpAndSettle();
      expect(workspace.requests, [17]);
      expect(find.text('弹弹play 1 条'), findsOneWidget);
      expect(find.text('线路附带 1 条'), findsNothing);
    });

    test('工作区切换时丢弃排队的映射、偏移和屏蔽词，收尾等到队列清空', () async {
      final delay = Completer<void>();
      final workspace = _DanmakuWorkspace()..delayMapRead = delay;
      final original = workspace.mapping;
      var active = true, flushed = false;
      final session = _session(workspace)..canSave = () => active;
      final ready = session.initialize();
      final writes = [
        session.mapEpisode(88),
        session.setOffset(500),
        session.addShield('过滤'),
        session.flushSettings().then<void>((_) => flushed = true),
      ];
      await Future<void>.delayed(Duration.zero);
      expect(flushed, isFalse);
      active = false;
      delay.complete();
      await Future.wait([ready, ...writes]);
      expect(flushed, isTrue);
      expect(workspace.mapping, same(original));
      expect(workspace.rules, isEmpty);
      expect(workspace.requests, isEmpty);
    });

    testWidgets('屏蔽词删除确认期间切换工作区，旧弹层不能修改新工作区', (tester) async {
      final workspace = _DanmakuWorkspace();
      var active = true;
      final session = _session(workspace, tester: tester)..canSave = () => active;
      await session.initialize();
      await session.addShield('过滤');
      await tester.pumpWidget(
        MaterialApp(theme: campusTheme(), home: Scaffold(body: session.panel())),
      );
      for (final target in [find.text('更多弹幕设置'), find.text('屏蔽词（1）'), find.byTooltip('管理屏蔽词')]) {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.text('删除屏蔽词？'), findsOneWidget);
      active = false;
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(workspace.rules.single.pattern, '过滤');
    });

    testWidgets('字幕占满画面时展示提示，恢复时给最小区域一条轨道', (tester) async {
      final workspace = _DanmakuWorkspace()
        ..settings = const AnimeSettings(danmakuEnabled: true, danmakuArea: .125);
      final bottom = ValueNotifier<double>(0);
      final session = _session(workspace, tester: tester, avoid: bottom);
      await session.initialize();
      session.clock.update(playing: true);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: Column(
              children: [
                SizedBox(width: 360, height: 202.5, child: session.overlay()),
                Expanded(child: SizedBox(width: 320, child: session.panel())),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(session.controller.snapshot.single.lane, 0);
      final label = find.text('字号 20');
      final slider = find.byType(CampusSlider).first;
      expect(tester.getCenter(label).dy, closeTo(tester.getCenter(slider).dy, .1));
      expect(tester.getSize(slider).height, 48);
      final hint = find.text('字幕占满画面，暂时无法显示弹幕');
      bottom.value = 1;
      await tester.pump();
      expect(session.controller.snapshot, isEmpty);
      expect(hint, findsOneWidget);
      bottom.value = 0;
      await tester.pump();
      expect(hint, findsNothing);
      expect(session.controller.snapshot.single.lane, 0);
    });

    testWidgets('面板微调与大步偏移即时同步，归零不触发额外请求', (tester) async {
      final workspace = _DanmakuWorkspace();
      final session = _session(workspace, tester: tester);
      await session.initialize();
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(body: session.panel()),
        ),
      );
      for (final (control, expected) in [
        (find.text('−5'), -5000),
        (find.text('+0.5'), -4500),
        (find.text('+5'), 500),
        (find.text('−0.5'), 0),
        (find.text('−0.5'), -500),
        (find.byTooltip('偏移归零'), 0),
      ]) {
        await tester.ensureVisible(control);
        await tester.pumpAndSettle();
        await tester.tap(control);
        await tester.pumpAndSettle();
        expect(workspace.mapping?.offsetMs, expected);
        expect(session.controller.config.offsetSec, expected / 1000);
      }
      expect(workspace.requests, [17]);
    });

    testWidgets('切换会话后弃用旧手选结果，仅展示新分集匹配状态', (tester) async {
      final workspace = _DanmakuWorkspace()..mapping = null;
      final pending = Completer<List<AnimeDanDanShow>>();
      final first = _session(
        workspace,
        tester: tester,
        searchDanDan: (_) => pending.future,
      );
      final next = _session(
        workspace,
        tester: tester,
        episode: const AnimeEpisode(
          subjectId: 'sky',
          seasonId: 's1',
          episodeId: 'e2',
        ),
        matchDanDan: (_, _) async => null,
        danmakuAutoAllowed: () => true,
      );
      Widget mount(AnimeDanmakuSession s) => MaterialApp(
        theme: campusTheme(),
        home: Scaffold(body: s.panel()),
      );
      await first.initialize();
      await tester.pumpWidget(mount(first));
      await tester.tap(find.text('手动选择剧集'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '合成星轨');
      await tester.tap(find.byTooltip('搜索弹弹play'));
      await tester.pump();
      await next.initialize();
      await tester.pumpWidget(mount(next));
      pending.complete([
        (
          title: '旧分集',
          description: '',
          episodes: () async => const <AnimeDanDanChoice>[],
        ),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('没有匹配到弹幕'), findsOneWidget);
      expect(find.text('旧分集'), findsNothing);
      expect(find.text('合成星轨'), findsNothing);
      expect(workspace.requests, isEmpty);
    });

    testWidgets('未配置弹弹play 时片源弹幕支持手动拉取，换源后不带上旧版时间轴', (tester) async {
      final workspace = _DanmakuWorkspace()..danDanConfigured = false;
      final requests = <bool>[];
      final session = _session(
        workspace,
        tester: tester,
        danmakuAutoAllowed: () => false,
        sidecar: (stop, {required automatic}) async {
          requests.add(automatic);
          return utf8.encode('<i><d p="0,5,18,255">片源弹幕</d></i>');
        },
      );
      await session.initialize();
      expect(requests, isEmpty);
      await tester.pumpWidget(
        MaterialApp(theme: campusTheme(), home: const Scaffold()),
      );
      final sheet = session.show(tester.element(find.byType(Scaffold)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加载线路弹幕'));
      await tester.pumpAndSettle();
      expect(session.count, 1);
      expect(requests, [false]);
      expect(find.text('线路附带 1 条'), findsOneWidget);
      expect(workspace.requests, isEmpty);
      Navigator.of(tester.element(find.text('显示弹幕'))).pop();
      await tester.pumpAndSettle();
      await sheet;
      final next = _session(workspace, tester: tester)..inheritFrom(session);
      await next.initialize();
      expect(next.count, 0);
    });

    test('弹幕优先使用已映射分集，失败回退到扩展弹幕且关闭可中断在途读取', () async {
      final workspace = _DanmakuWorkspace();
      final started = Completer<void>();
      final res = _session(
        workspace,
        sidecar: (stop, {required automatic}) async {
          started.complete();
          await stop;
          return utf8.encode('[]');
        },
      );
      workspace.pending = Completer<List<AnimeDanmakuItem>>();
      final loading = res.initialize();
      await workspace.started.future;
      expect(started.isCompleted, isFalse);
      workspace.pending!.completeError(TimeoutException('合成超时'));
      await started.future;
      await res.setEnabled(false);
      await loading.timeout(const Duration(seconds: 2));
      expect(res.count, 0);
      expect(res.error, isNull);
    });

    test('高级项应用于新弹幕会话，字幕避让与分集偏移优先', () async {
      final workspace = _DanmakuWorkspace()..mapping = null;
      workspace.settings = workspace.settings
          .withDefault(AnimeDefault.top, false)
          .withDefault(AnimeDefault.bottom, true)
          .withDefault(AnimeDefault.offsetSec, -3)
          .withDefault(AnimeDefault.gamer, false)
          .withDefault(AnimeDefault.chConvert, 2)
          .withDefault(AnimeDefault.avoidBottomFraction, .15)
          .withDefault(AnimeDefault.maxOnScreen, 75);
      final avoid = ValueNotifier<double>(0);
      final session = _session(workspace, avoid: avoid);
      await session.initialize();
      final style = session.controller.config;
      expect(
        (
          style.top,
          style.bottom,
          style.offsetSec,
          style.chConvert,
          style.maxOnScreen,
        ),
        (false, true, -3, 2, 75),
      );
      expect(style.sources, isNot(contains(AnimeDanmakuSource.gamer)));
      expect(style.avoidBottomFraction, .15);
      avoid.value = .25;
      await session.setOffset(500);
      expect(session.controller.config.avoidBottomFraction, .25);
      expect(session.controller.config.offsetSec, .5);
    });

    testWidgets('自动联网关闭时不预取弹幕，仍可手动加载映射分集', (tester) async {
      final workspace = _DanmakuWorkspace();
      final session = _session(
        workspace,
        tester: tester,
        danmakuAutoAllowed: () => false,
      );
      await session.initialize();
      expect(workspace.requests, isEmpty);
      await tester.pumpWidget(
        MaterialApp(theme: campusTheme(), home: const Scaffold()),
      );
      final sheet = session.show(tester.element(find.byType(Scaffold)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('弹弹play 分集 17'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加载本集弹幕'));
      await tester.pumpAndSettle();
      expect(workspace.requests, [17]);
      Navigator.of(tester.element(find.text('显示弹幕'))).pop();
      await tester.pumpAndSettle();
      await sheet;
    });

    test('只保留本机来源时不自动加载已映射的弹弹play 分集', () async {
      final workspace = _DanmakuWorkspace();
      workspace.settings = workspace.settings
          .withDefault(AnimeDefault.danDan, false)
          .withDefault(AnimeDefault.bilibili, false)
          .withDefault(AnimeDefault.gamer, false);
      final session = _session(workspace);
      await session.initialize();
      expect(workspace.requests, isEmpty);
    });

    test('只在自动请求获准且没有映射时匹配，保留本机偏移并复用映射', () async {
      final workspace = _DanmakuWorkspace()..mapping = null;
      var matches = 0;
      Future<int?> match(AnimeEpisode episode, bool Function() allowed) async {
        expect(episode, same(_episode));
        expect(allowed(), isTrue);
        matches++;
        return 32;
      }

      final first = _session(
        workspace,
        matchDanDan: match,
        danmakuAutoAllowed: () => true,
      );
      await first.setOffset(1500);
      await first.initialize();
      expect(first.mappedId, 32);
      expect(workspace.mapping?.offsetMs, 1500);
      expect(first.count, 1);
      final next = _session(
        workspace,
        matchDanDan: match,
        danmakuAutoAllowed: () => true,
      );
      await next.initialize();
      expect(next.mappedId, 32);
      expect(matches, 1);
      expect(workspace.requests, [32, 32]);
    });

    test('离线、自动联网受限、未配置或关闭弹弹play 时不发起自动匹配', () async {
      final workspace = _DanmakuWorkspace()..mapping = null;
      var matches = 0;
      Future<int?> match(AnimeEpisode episode, bool Function() allowed) async =>
          ++matches;
      await _session(
        workspace,
        matchDanDan: match,
        danmakuAutoAllowed: () => false,
      ).initialize();
      await _session(
        workspace,
        matchDanDan: match,
        danmakuAutoAllowed: () => false,
      ).initialize(automatic: false);
      await _session(
        workspace,
        offline: true,
        matchDanDan: match,
        danmakuAutoAllowed: () => true,
      ).initialize();
      workspace.danDanConfigured = false;
      await _session(
        workspace,
        matchDanDan: match,
        danmakuAutoAllowed: () => true,
      ).initialize();
      workspace.danDanConfigured = true;
      workspace.settings = workspace.settings.withDefault(
        AnimeDefault.danDan,
        false,
      );
      await _session(
        workspace,
        matchDanDan: match,
        danmakuAutoAllowed: () => true,
      ).initialize();
      expect(matches, 0);
      expect(workspace.mapping, isNull);
      expect(workspace.requests, isEmpty);
    });

    test('无痕自动匹配仅本次可用，调偏移不会连带保存自动分集', () async {
      final workspace = _DanmakuWorkspace()
        ..mapping = null
        ..settings = const AnimeSettings(incognito: true, danmakuEnabled: true);
      final session = _session(
        workspace,
        matchDanDan: (_, _) async => 57,
        danmakuAutoAllowed: () => true,
      );
      await session.initialize();
      expect(workspace.requests, [57]);
      expect(workspace.mapping, isNull);
      expect(session.mappedId, 57);
      await session.setOffset(1500);
      expect(workspace.mapping?.danDanEpisodeId, isNull);
      expect(workspace.mapping?.offsetMs, 1500);
      expect(session.mappedId, 57);
    });

    test('自动匹配迟到不覆盖手选分集，撤回联网授权也不写映射', () async {
      for (final manual in [true, false]) {
        final workspace = _DanmakuWorkspace()..mapping = null;
        final started = Completer<void>(), finish = Completer<int?>();
        var allowed = true;
        final session = _session(
          workspace,
          danmakuAutoAllowed: () => allowed,
          matchDanDan: (_, _) {
            started.complete();
            return finish.future;
          },
        );
        final ready = session.initialize();
        await started.future;
        if (manual) {
          await session.mapEpisode(88);
        } else {
          allowed = false;
        }
        finish.complete(42);
        await ready;
        expect(workspace.requests, [if (manual) 88]);
        expect(workspace.mapping?.danDanEpisodeId, manual ? 88 : null);
      }
    });

    testWidgets('默认关闭时已有映射也不联网，面板打开后才请求并保存开关', (tester) async {
      final workspace = _DanmakuWorkspace()..settings = const AnimeSettings();
      final session = _session(workspace, tester: tester);
      await session.initialize();
      await tester.pumpWidget(
        MaterialApp(theme: campusTheme(), home: const Scaffold()),
      );
      final sheet = session.show(tester.element(find.byType(Scaffold)));
      await tester.pumpAndSettle();
      expect(find.text('导入 XML / JSON'), findsOneWidget);
      expect(workspace.requests, isEmpty);
      expect(session.controller.visible, isFalse);
      workspace.settings = workspace.settings.copyWith(incognito: true);
      await tester.tap(find.text('显示弹幕'));
      await tester.pumpAndSettle();
      expect(workspace.requests, [17]);
      expect(workspace.settings.danmakuEnabled, isTrue);
      expect(workspace.settings.incognito, isTrue);
      expect(session.controller.visible, isTrue);
      expect(find.text('弹弹play 1 条'), findsOneWidget);
      Navigator.of(tester.element(find.text('显示弹幕'))).pop();
      await tester.pumpAndSettle();
      await sheet;
    });

    testWidgets('来源过滤与样式直接联动画布，不会重复请求或覆盖其他偏好', (tester) async {
      final workspace = _DanmakuWorkspace();
      final session = _session(workspace, tester: tester);
      await session.initialize();
      await tester.pumpWidget(
        MaterialApp(theme: campusTheme(), home: const Scaffold()),
      );
      final sheet = session.show(tester.element(find.byType(Scaffold)));
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap('更多弹幕设置');
      await tap('哔哩哔哩');
      expect(
        session.controller.config.sources,
        isNot(contains(AnimeDanmakuSource.bilibili)),
      );
      expect(
        session.controller.config.sources,
        contains(AnimeDanmakuSource.danDan),
      );
      await tap('跟随倍速');
      expect(session.controller.config.followSpeed, isFalse);
      final size = find.byType(Slider).first;
      await tester.ensureVisible(size);
      await tester.pumpAndSettle();
      workspace.settings = workspace.settings.copyWith(
        skipMode: AnimeSkipMode.ask,
        danmakuOpacity: .45,
      );
      await tester.tap(size);
      await tester.pumpAndSettle();
      expect(session.controller.config.fontSize, isNot(20));
      expect(
        workspace.settings.danmakuFontSize,
        session.controller.config.fontSize,
      );
      expect(workspace.settings.skipMode, AnimeSkipMode.ask);
      expect(workspace.settings.danmakuOpacity, .45);
      final reopened = _session(workspace).controller.config;
      expect(reopened.sources, isNot(contains(AnimeDanmakuSource.bilibili)));
      expect(reopened.followSpeed, isFalse);
      expect(workspace.requests, [17]);
      Navigator.of(tester.element(find.text('显示弹幕'))).pop();
      await tester.pumpAndSettle();
      await sheet;
    });

    testWidgets('来源、样式和密度写回默认值，收起时合并未松手的滑杆', (tester) async {
      final workspace = _DanmakuWorkspace();
      final session = _session(
        workspace,
        tester: tester,
        sendChat: (_) async {},
      );
      await session.initialize();
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(body: session.panel()),
        ),
      );
      for (final label in [
        '更多弹幕设置',
        '哔哩哔哩',
        '巴哈姆特',
        '本机',
        '房间弹幕',
        '滚动',
        '顶部',
        '底部',
        '彩色',
        '粗体',
        '允许重叠',
        '合并重复',
        '跟随倍速',
        '弹弹play',
      ]) {
        final item = find.text(label);
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }
      final sliders = tester
          .widgetList<CampusSlider>(find.byType(CampusSlider))
          .toList();
      expect(sliders, hasLength(7));
      for (final slider in sliders) {
        slider.onChanged!(slider.label.startsWith('显示区域') ? 0 : 1);
      }
      expect(session.controller.config.maxOnScreen, 500);
      expect(workspace.settings.readDefault(AnimeDefault.maxOnScreen), 100);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();

      workspace.settings = AnimeSettings.fromJson(workspace.settings.toJson());
      final reopened = _session(workspace);
      await reopened.initialize();
      expect(workspace.requests, [17]);
      final style = reopened.controller.config;
      expect(style.sources, isEmpty);
      expect(style.scroll, isFalse);
      expect(style.top, isFalse);
      expect(style.bottom, isTrue);
      expect(style.color, isFalse);
      expect(style.fontWeight, FontWeight.w700);
      expect(style.massive, isTrue);
      expect(style.deduplication, isTrue);
      expect(style.followSpeed, isFalse);
      expect(style.fontSize, 48);
      expect(style.opacity, 1);
      expect(style.area, .125);
      expect(style.durationSec, 2);
      expect(style.strokeWidth, 3);
      expect(style.maxOnScreen, 500);
      expect(style.maxPerSecond, 100);
    });

    testWidgets('切集提前提交滑杆末次预览，切换工作区不串写', (tester) async {
      final first = _DanmakuWorkspace();
      final second = _DanmakuWorkspace();
      final session = _session(first, tester: tester);
      Widget mount(AnimeDanmakuSession active) => MaterialApp(
        theme: campusTheme(),
        home: Scaffold(body: active.panel()),
      );
      await tester.pumpWidget(mount(session));
      final change = tester
          .widget<CampusSlider>(find.byType(CampusSlider).first)
          .onChanged!;
      change(0);
      change(1);
      expect(first.settings.danmakuFontSize, 20);
      await session.flushSettings();
      expect(first.settings.danmakuFontSize, 48);
      await tester.pumpWidget(mount(_session(second, tester: tester)));
      first.settings = first.settings.copyWith(danmakuFontSize: 25);
      await tester.pump(const Duration(seconds: 1));
      expect(first.settings.danmakuFontSize, 25);
      expect(second.settings.danmakuFontSize, 20);
    });

    testWidgets('清空工作区后，旧面板待提交的预览与排队写入均作废', (tester) async {
      final workspace = _DanmakuWorkspace();
      var current = true;
      final session = _session(workspace, tester: tester)
        ..canSave = () => current;
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(body: session.panel()),
        ),
      );
      tester.widget<CampusSlider>(find.byType(CampusSlider).first).onChanged!(1);
      final toggle = session.setEnabled(false);
      current = false;
      await session.flushSettings();
      await toggle;
      expect(workspace.settings.danmakuFontSize, 20);
      expect(workspace.settings.danmakuEnabled, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('网络失败只允许手动重试，成功后清除失败提示', (tester) async {
      final workspace = _DanmakuWorkspace()
        ..pending = Completer<List<AnimeDanmakuItem>>();
      final session = _session(workspace, tester: tester);
      final loading = session.initialize();
      await workspace.started.future;
      workspace.pending!.completeError(TimeoutException('合成超时'));
      await loading;
      workspace.pending = null;
      await tester.pumpWidget(
        MaterialApp(theme: campusTheme(), home: const Scaffold()),
      );
      final sheet = session.show(tester.element(find.byType(Scaffold)));
      await tester.pumpAndSettle();
      expect(workspace.requests, [17]);
      expect(find.text('弹幕加载失败'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(workspace.requests, [17, 17]);
      expect(find.text('弹幕加载失败'), findsNothing);
      expect(session.count, 1);
      Navigator.of(tester.element(find.text('显示弹幕'))).pop();
      await tester.pumpAndSettle();
      await sheet;
    });

    test('未配置弹弹play 时无请求且可继续导入本机 JSON', () async {
      final workspace = _DanmakuWorkspace()..danDanConfigured = false;
      final session = _session(workspace);
      await session.initialize();
      expect(session.error, isNull);
      expect(session.count, 0);
      await session.importFile(
        utf8.encode('{"comments":[{"m":"合成","p":"0,1,255"}]}'),
      );
      expect(session.count, 1);
      expect(workspace.requests, isEmpty);
    });

    test('离线播放只读取同集 danmaku.json，有映射也不请求', () async {
      final directory = await Directory.systemTemp.createTemp('anime_danmaku_');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/danmaku.json');
      await file.writeAsString(
        '{"danmakus":[{"timeSec":1,"text":"甲"},{"timeSec":2,"text":"乙"}]}',
      );
      final workspace = _DanmakuWorkspace();
      final session = _session(workspace, offline: true, cachePath: file.path);
      await session.initialize();
      expect(session.count, 2);
      expect(session.error, isNull);
      expect(workspace.requests, isEmpty);
    });

    test('离线无副本时禁止回源及房间发送', () async {
      final workspace = _DanmakuWorkspace();
      final room = <String>[];
      final session = _session(
        workspace,
        offline: true,
        sendChat: (text) async => room.add(text),
      );
      await session.initialize();
      await expectLater(session.send('不能上传', room: true), throwsStateError);
      expect(room, isEmpty);
      expect(workspace.requests, isEmpty);
      expect(session.count, 0);
    });

    testWidgets('搜索弹弹play 并点选分集，按返回的真实编号获取并保存映射', (tester) async {
      final workspace = _DanmakuWorkspace()..mapping = null;
      final queries = <String>[];
      var details = 0;
      final session = _session(
        workspace,
        tester: tester,
        searchDanDan: (keyword) async {
          queries.add(keyword);
          return [
            (
              title: '合成星轨',
              description: '动画',
              episodes: () async {
                details++;
                return [(title: '序章', id: 2401), (title: '黎明', id: 8742)];
              },
            ),
          ];
        },
      );
      await session.initialize();
      await tester.pumpWidget(
        MaterialApp(theme: campusTheme(), home: const Scaffold()),
      );
      final sheet = session.show(tester.element(find.byType(Scaffold)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('手动选择剧集'));
      await tester.pumpAndSettle();
      expect(queries, isEmpty);
      final input = find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.hintText == '番剧名称',
      );
      await tester.enterText(input, '合成星轨');
      await tester.pump();
      await tester.tap(find.byTooltip('搜索弹弹play'));
      await tester.pumpAndSettle();
      expect(queries, ['合成星轨']);
      expect(workspace.requests, isEmpty);
      expect(details, 0);
      expect(find.text('黎明'), findsNothing);
      await tester.ensureVisible(find.text('动画'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('动画'));
      await tester.pumpAndSettle();
      expect(details, 1);
      expect(workspace.requests, isEmpty);
      await tester.ensureVisible(find.text('黎明'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('黎明'));
      await tester.pumpAndSettle();
      expect(workspace.requests, [8742]);
      expect(workspace.mapping?.danmakuId, '8742');
      expect(workspace.mapping?.episodeId, _episode.episodeId);
      expect(session.mappedId, 8742);
      expect(find.text('弹弹play 分集 8742'), findsOneWidget);
      Navigator.of(tester.element(find.text('显示弹幕'))).pop();
      await tester.pumpAndSettle();
      await sheet;
    });

    test('手选真实分集编号并微调偏移，重进同集恢复且调整不重新取弹幕', () async {
      final workspace = _DanmakuWorkspace()..mapping = null;
      final first = _session(workspace);
      await first.initialize();
      expect(workspace.requests, isEmpty);
      await first.mapEpisode(1251);
      await first.setOffset(-321);
      expect(workspace.mapping?.subjectId, 'sky');
      expect(workspace.mapping?.episodeId, 'e1');
      expect(workspace.mapping?.provider, 'danDan');
      expect(workspace.mapping?.danmakuId, '1251');
      expect(workspace.mapping?.offsetMs, -321);
      expect(workspace.requests, [1251]);
      final next = _session(workspace);
      await next.initialize();
      expect(next.mappedId, 1251);
      expect(next.controller.config.offsetSec, -.321);
      expect(workspace.requests, [1251, 1251]);
    });

    test('关闭弹幕后旧请求晚到也不替换时间轴', () async {
      final workspace = _DanmakuWorkspace()
        ..pending = Completer<List<AnimeDanmakuItem>>();
      final session = _session(workspace);
      final loading = session.initialize();
      await workspace.started.future;
      await session.setEnabled(false);
      workspace.pending!.complete(workspace.comments);
      await loading;
      expect(session.count, 0);
      expect(session.controller.visible, isFalse);
      expect(workspace.settings.danmakuEnabled, isFalse);
    });

    testWidgets('导入本地 XML 直接展示并阻止拉取已映射的在线弹幕', (tester) async {
      final workspace = _DanmakuWorkspace()..settings = const AnimeSettings();
      final session = _session(workspace, tester: tester);
      await session.initialize();
      await session.importFile(
        utf8.encode('<i><d p="0,5,18,255">夜 &amp; 星</d></i>'),
      );
      await _play(tester, session);
      final item = session.controller.snapshot.single.item;
      expect(item.text, '夜 & 星');
      expect(item.source, AnimeDanmakuSource.bilibili);
      expect(item.mode, AnimeDanmakuMode.top);
      expect(session.controller.visible, isTrue);
      expect(workspace.settings.danmakuEnabled, isFalse);
      expect(workspace.requests, isEmpty);
    });

    testWidgets('换源沿用本集导入弹幕和本机消息，不带入下一集', (tester) async {
      final workspace = _DanmakuWorkspace()..settings = const AnimeSettings();
      final initial = _session(workspace, tester: tester);
      await initial.importFile(utf8.encode('<i><d p="0,5,18,255">保留</d></i>'));
      await initial.send('本机消息', room: false);
      final switched = _session(workspace, tester: tester)
        ..inheritFrom(initial);
      await switched.initialize();
      await _play(tester, switched);
      expect(switched.enabled, isTrue);
      expect(switched.count, 2);
      expect(switched.controller.snapshot.single.item.text, '保留');
      await tester.pump(const Duration(milliseconds: 200));
      expect(switched.controller.snapshot.last.item.text, '本机消息');
      final next = _session(
        workspace,
        tester: tester,
        episode: const AnimeEpisode(
          subjectId: 'sky',
          seasonId: 's1',
          episodeId: 'e2',
        ),
      )..inheritFrom(switched);
      await next.initialize();
      expect(next.count, 0);
      expect(next.enabled, isFalse);
      expect(workspace.requests, isEmpty);
    });

    test('本地导入损坏时保留原时间轴且不发起额外请求', () async {
      final workspace = _DanmakuWorkspace();
      final session = _session(workspace);
      await session.initialize();
      await expectLater(
        session.importFile(utf8.encode('{"danmakus":[')),
        throwsFormatException,
      );
      expect(session.count, 1);
      expect(workspace.requests, [17]);
    });

    testWidgets('房间聊天独立发送，本机消息只在本机画布出现', (tester) async {
      final workspace = _DanmakuWorkspace()..mapping = null;
      final room = <String>[];
      final session = _session(
        workspace,
        tester: tester,
        sendChat: (text) async => room.add(text),
      );
      await session.initialize();
      await _play(tester, session);
      await session.send('发给房间', room: true);
      expect(session.count, 0);
      await session.send('本机可见', room: false);
      await tester.pump(const Duration(milliseconds: 250));
      expect(room, ['发给房间']);
      final item = session.controller.snapshot.single.item;
      expect(item.text, '本机可见');
      expect(item.source, AnimeDanmakuSource.local);
      expect(item.selfSend, isTrue);
      expect(workspace.requests, isEmpty);
    });

    testWidgets('120Hz 两次校时间按帧移动，暂停保持当前轨道', (tester) async {
      final workspace = _DanmakuWorkspace();
      final session = _session(workspace, tester: tester);
      await session.initialize();
      await _play(tester, session);
      var left = session.controller.snapshot.single.bounds.left;
      for (var frame = 0; frame < 12; frame++) {
        await tester.pump(const Duration(microseconds: 8333));
        final current = session.controller.snapshot.single.bounds.left;
        expect(current, lessThan(left));
        left = current;
      }
      session.clock.update(playing: false);
      await tester.pump(const Duration(milliseconds: 250));
      expect(session.controller.snapshot.single.bounds.left, left);
      expect(session.controller.isTickerActive, isFalse);
      expect(workspace.requests, [17]);
    });

    testWidgets('屏蔽词和正则保存后立即过滤，非法表达式不覆盖有效规则', (tester) async {
      final workspace = _DanmakuWorkspace()
        ..comments = const [
          AnimeDanmakuItem(timeSec: 0, text: '有剧透'),
          AnimeDanmakuItem(timeSec: 0, text: '广告42'),
          AnimeDanmakuItem(timeSec: 0, text: '保留'),
        ];
      final session = _session(workspace, tester: tester);
      await session.initialize();
      await _play(tester, session);
      expect(session.controller.activeCount, 3);
      await session.addShield('剧透');
      await session.addShield(r'/^广告\d+$/');
      await expectLater(session.addShield('/(a+)+/'), throwsFormatException);
      expect(workspace.rules.map((rule) => rule.regex), [false, true]);
      expect(session.controller.snapshot.single.item.text, '保留');
    });

    testWidgets('字幕活跃时底部避让比例立即生效，消失后恢复', (tester) async {
      final workspace = _DanmakuWorkspace()
        ..comments = [
          for (var i = 0; i < 25; i++)
            AnimeDanmakuItem(timeSec: 0, text: '滚动$i'),
        ];
      final bottom = ValueNotifier<double>(0);
      final session = _session(workspace, tester: tester, avoid: bottom);
      await session.initialize();
      await _play(tester, session);
      final half = tester.getSize(find.byType(AnimeDanmakuOverlay)).height / 2;
      expect(session.controller.snapshot.last.bounds.bottom, greaterThan(half));
      bottom.value = .5;
      await tester.pump();
      expect(session.controller.snapshot, isNotEmpty);
      for (final line in session.controller.snapshot) {
        expect(line.bounds.bottom, lessThanOrEqualTo(half));
      }
      bottom.value = 0;
      session.clock.update(position: Duration.zero, seek: true);
      await tester.pump();
      expect(session.controller.snapshot.last.bounds.bottom, greaterThan(half));
    });
  });
}
