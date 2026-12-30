import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tabs.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_episodes.dart';
import 'package:superxd/toolbox/cinema/anime/danmaku/anime_danmaku_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_page.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_shader_assets.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_chrome.dart';

import 'anime_player_controls.dart';
import 'anime_player_danmaku.dart';
import 'anime_player_engine.dart';
import 'anime_player_flow.dart';
import 'anime_player_lifecycle.dart';
import 'anime_player_media.dart';
import 'anime_player_oped.dart';
import 'anime_player_options.dart';
import 'anime_player_shader.dart';
import 'anime_player_source.dart';
import 'anime_player_subtitle.dart';
import 'anime_player_syncplay.dart';
import 'anime_ui_support.dart';

void main() {
  _layoutTests();
  _livePlayerTests();
  _handoverTests();
  registerEngineTests();
  registerFlowTests();
  registerLifecycleTests();
  registerMediaTests();
  registerControlsTests();
  registerDanmakuTests();
  registerSubtitleTests();
  registerOpEdTests();
  registerSourceTests();
  registerSyncplayTests();
  registerShaderTests();
  registerOptionsTests();
}

class _Mpv extends FlowEngine {
  _Mpv() : super(CinemaEngineKind.mpv);
  final errors = StreamController<void>.broadcast();
  final text = StreamController<String>.broadcast();
  @override
  Stream<void> get shaderErrors => errors.stream;
  @override
  Stream<String> takeSubtitleText() => text.stream;
  @override
  CinemaEngineCapabilities get capabilities =>
      const CinemaEngineCapabilities(shaders: true, subtitleText: true, subtitleTracks: true);
  @override
  Future<void> dispose() async {
    await Future.wait([errors.close(), text.close(), super.dispose()]);
  }
}

Future<_Mpv> _mount(WidgetTester tester, FlowFixture flow) async {
  final start = tester.binding.clock.now();
  final player = _Mpv();
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      home: AnimePlayerPage(
        args: flow.args(),
        workspace: flow.workspace,
        now: () => tester.binding.clock.now().difference(start),
        createEngine: (_) => player,
        initialEngine: CinemaEngineKind.mpv,
        setAwake: flow.setAwake,
        shaders: AnimeShaderAssets(load: (preset) async => preset.files),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return player;
}

void _livePlayerTests() {
  testWidgets('来源明确禁止连播时只接受手选下一集', (tester) async {
    final flow = FlowFixture();
    await flow.mount(tester);
    flow.engine.completed.add(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect(flow.resolved, ['a/ep1']);
    await tester.tap(find.byTooltip('下一集'));
    await tester.pumpAndSettle();
    expect(flow.resolved, ['a/ep1', 'a/ep2']);
    await flow.close(tester);
  });

  testWidgets('等待无法立即取消的解析时退出，不留下播放器超时定时器', (tester) async {
    final flow = FlowFixture()..waitForSource = Completer<void>();
    await flow.mount(tester);
    await flow.close(tester);
    expect(flow.cancelled, ['a/ep1']);
    expect(flow.engine.disposed, isTrue);
    expect(flow.awake.last, isFalse);
  });

  testWidgets('暂停后切集解析失败，原集仍保持暂停并显示旧画面', (tester) async {
    final flow = FlowFixture();
    await flow.mount(tester);
    final old = flow.engine;
    await tester.tap(find.byTooltip('暂停'));
    await tester.pump();
    flow.reject = true;
    await tester.tap(find.byTooltip('下一集'));
    await tester.pumpAndSettle();
    expect(flow.resolved, ['a/ep1', 'a/ep2']);
    expect(old.disposed, isFalse);
    expect(old.state.playing, isFalse);
    expect(flow.awake.last, isFalse);
    await flow.close(tester);
  });

  testWidgets('内核事件校正弹幕时钟，120Hz 帧间运动、字幕避让与缓冲冻结在同一画面生效', (tester) async {
    final flow = FlowFixture();
    flow.workspace.settings = const AnimeSettings(danmakuEnabled: true, danmakuArea: 1);
    flow.workspace.comments = const [AnimeDanmakuItem(timeSec: 0, text: '繁星')];
    final player = await _mount(tester, flow);
    expect(flow.workspace.fetches, [314]);
    final comments = tester.widget<AnimeDanmakuOverlay>(find.byType(AnimeDanmakuOverlay)).controller;
    const frame = Duration(microseconds: 8333);
    final x = comments.snapshot.single.bounds.left;
    await tester.pump(frame);
    expect(comments.snapshot.single.bounds.left, lessThan(x));
    player.text.add('合成双语字幕');
    await tester.pump(frame);
    await tester.pump(frame);
    expect(find.text('合成双语字幕'), findsWidgets);
    expect(comments.config.avoidBottomFraction, greaterThan(0));
    player.buffering.add(true);
    await tester.pump();
    final stopped = comments.clock.position;
    await tester.pump(const Duration(milliseconds: 250));
    expect(comments.clock.position, stopped);
    player.buffering.add(false);
    player.text.add('');
    player.move(const Duration(milliseconds: 2537));
    await tester.pump();
    await tester.pump();
    expect(comments.config.avoidBottomFraction, 0);
    expect(comments.clock.position.inMilliseconds, 2537);
    await tester.pump(frame);
    expect(comments.clock.position.inMicroseconds, 2537000 + 8333);
    await flow.close(tester);
  });

  testWidgets('视频输出迟报着色器编译失败只回退一次，面板仍能重新启用', (tester) async {
    final flow = FlowFixture();
    final player = await _mount(tester, flow);
    await tester.tap(find.byTooltip('播放设置'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('质量'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('质量'));
    await tester.pumpAndSettle();
    expect(player.shaders.single, AnimeShaderPreset.quality.files);
    player.errors
      ..add(null)
      ..add(null);
    await tester.pumpAndSettle();
    expect(player.shaders, [AnimeShaderPreset.quality.files, <String>[]]);
    expect(find.textContaining('Anime4K 加载失败'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('质量'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('质量'));
    await tester.pumpAndSettle();
    expect(player.shaders.last, AnimeShaderPreset.quality.files);
    await flow.close(tester);
  });

  testWidgets('原生缓冲不撤但时钟连续推进时收起加载并恢复弹幕，真正停住后再次冻结', (tester) async {
    final flow = FlowFixture();
    flow.workspace.settings = const AnimeSettings(danmakuEnabled: true);
    final player = await _mount(tester, flow);
    final clock = tester.widget<AnimeDanmakuOverlay>(find.byType(AnimeDanmakuOverlay)).controller.clock;
    final spinner = find.descendant(of: find.byType(PlayerChrome), matching: find.byType(CampusLoader));
    // 内核事件异步派发，下一帧才按新时钟状态重建控件。缓冲圈持续排帧，不能等全局静止。
    Future<void> flushEvent() async {
      await tester.pump();
      await tester.pump();
    }

    player.buffering.add(true);
    await flushEvent();
    expect(clock.advancing, isFalse);
    expect(spinner, findsOneWidget);
    player.move(const Duration(milliseconds: 200));
    await flushEvent();
    expect(clock.advancing, isFalse);
    player.move(const Duration(milliseconds: 400));
    await flushEvent();
    expect(clock.advancing, isTrue);
    expect(spinner, findsNothing);
    final playing = clock.position;
    await tester.pump(const Duration(milliseconds: 16));
    expect(clock.position, greaterThan(playing));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(clock.advancing, isFalse);
    expect(spinner, findsOneWidget);
    await flow.close(tester);
  });
}

class _DelayedHistory extends FlowWorkspace {
  final allow = Completer<void>();

  @override
  Future<void> saveProgress(AnimeWatchProgress progress) async {
    await allow.future;
    await super.saveProgress(progress);
  }
}

class _DelayedTrack extends _Mpv {
  final restore = Completer<void>();
  bool restoring = false;

  @override
  Future<void> selectSubtitleTrack(String? id) {
    restoring = true;
    return restore.future;
  }
}

class _DanmakuWorkspace extends FlowWorkspace {
  Completer<void>? saving;

  @override
  Future<void> saveSettings(AnimeSettings next) async {
    await saving?.future;
    await super.saveSettings(next);
  }
}

void _handoverTests() {
  for (final (delayed, mapped) in [(false, true), (true, true), (false, false)]) {
    testWidgets('下一集慢解析中关闭弹幕，映射=$mapped、保存中=$delayed 时不匹配或拉取', (tester) async {
      final flow = FlowFixture();
      final workspace = _DanmakuWorkspace()..settings = const AnimeSettings(danmakuEnabled: true);
      final original = flow.args().current!;
      final matches = <String>[], sidecars = <String>[];
      final source = AnimePlayerSource(
        sourceId: original.sourceId, roadKey: original.roadKey, name: original.name,
        roadName: original.roadName, episodes: original.episodes,
        resolve: (episode, cancel) async {
          final media = await original.resolve(episode, cancel);
          return AnimePlayerMedia(
            url: media.url, release: media.release,
            readDanmaku: (_, {required automatic}) async {
              sidecars.add(episode.episodeId);
              return null;
            },
          );
        },
      );
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: AnimePlayerPage(
          args: AnimePlayerArgs.online(subject: flowSubject, episode: flowEpisode, current: source, sources: [source]),
          workspace: workspace, createEngine: flow.createEngine, setAwake: flow.setAwake,
          matchDanDan: (episode, allowed) async {
            matches.add(episode.episodeId);
            return null;
          },
        ),
      ));
      await tester.pumpAndSettle();
      expect(workspace.fetches, [314]);
      workspace.fetches.clear();
      if (mapped) {
        workspace.mapping = AnimeDanmakuMap(
          subjectId: 'series', episodeId: 'ep2', danmakuId: '315', updatedAt: DateTime.utc(2026),
        );
      }
      final pending = flow.waitForSource = Completer<void>();
      await tester.tap(find.byTooltip('下一集'));
      await tester.pump();
      expect(flow.resolved, ['a/ep1', 'a/ep2']);
      if (delayed) workspace.saving = Completer<void>();
      await tester.tap(find.byTooltip('关闭弹幕'));
      await tester.pump();
      expect(workspace.settings.danmakuEnabled, delayed);
      pending.complete();
      await tester.pumpAndSettle();
      expect(flow.engine.currentUri, endsWith('/ep2'));
      expect(find.byTooltip('开启弹幕'), findsOneWidget);
      workspace.saving?.complete();
      await tester.pumpAndSettle();
      expect(workspace.settings.danmakuEnabled, isFalse);
      expect(matches, isEmpty);
      expect(workspace.fetches, isEmpty);
      expect(sidecars, isEmpty);
      await flow.close(tester);
    });
  }

  for (final replay in [true, false]) {
    testWidgets('倒数后自动连播慢解析期间${replay ? '重看' : '回拖'}，撤销候选并保留旧集', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester, args: flow.args(canAutoNext: true));
      final old = flow.engine;
      final pending = flow.waitForSource = Completer<void>();
      old.move(old.duration);
      old.reportPlaying(false);
      old.completed.add(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 8));
      await tester.pump();
      expect(flow.resolved, ['a/ep1', 'a/ep2']);
      if (replay) {
        await tester.tap(find.byTooltip('重看'));
      } else {
        final rail = tester.getRect(find.byKey(const ValueKey('player-progress')));
        await tester.dragFrom(rail.center, const Offset(-100, 0));
      }
      await tester.pump();
      expect(flow.cancelled, ['a/ep2']);
      expect(old.seeks.single, replay ? Duration.zero : lessThan(old.duration));
      if (replay) expect(old.state.playing, isTrue);
      final advanced = old.seeks.single + const Duration(seconds: 2);
      old.move(advanced);
      await tester.pump();
      pending.complete();
      await tester.pumpAndSettle();
      expect(old.disposed, isFalse);
      expect(old.state.position, advanced);
      if (replay) expect(old.state.playing, isTrue);
      expect(flow.released, ['a/ep2']);
      expect(flow.confirmed, ['a']);
      expect(flow.playback, [('a', true)]);
      await flow.close(tester);
    });
  }

  test('未指定剪辑时同片长异线路隔离，含中文或分隔符的编号也可作为同步键', () {
    const length = Duration(minutes: 24);
    final key = animePlayerCutKey('甲源', '主:线', length);
    expect(key, matches(RegExp(r'^cut:[a-f0-9]{64}$')));
    expect(animePlayerCutKey('甲源:主', '线', length), isNot(key));
    expect(animePlayerCutKey('甲源', '主:线', length), key);
  });

  testWidgets('入口等待退出转场与最后一笔进度，返回即可刷新历史', (tester) async {
    final flow = FlowFixture();
    final workspace = _DelayedHistory();
    final page = AnimePlayerPage(
      args: flow.args(),
      workspace: workspace,
      createEngine: flow.createEngine,
      setAwake: flow.setAwake,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: const Scaffold(body: Text('入口')),
      ),
    );
    var returned = false;
    final done = page.push(tester.element(find.text('入口'))).then((_) => returned = true);
    await tester.pumpAndSettle();
    flow.engine.move(const Duration(milliseconds: 45678));
    await tester.pump();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(returned, isFalse);
    expect(workspace.history, isEmpty);
    workspace.allow.complete();
    await tester.pump();
    await done;
    expect(workspace.history.single.positionMs, 45678);
    expect(flow.awake.last, isFalse);
    expect(flow.engine.disposed, isTrue);
  });

  for (final revoked in [false, true]) {
    final failure = revoked ? '来源撤权' : '解码失败';
    testWidgets('恢复字幕期间候选$failure，停掉候选并恢复原路', (tester) async {
      final flow = FlowFixture();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final first = _Mpv(), second = _DelayedTrack();
      var initial = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: AnimePlayerPage(
            args: flow.args(),
            workspace: flow.workspace,
            setAwake: flow.setAwake,
            initialEngine: CinemaEngineKind.mpv,
            createEngine: (_) {
              if (!initial) return second;
              initial = false;
              return first;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('字幕'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭字幕'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭抽屉'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('换源'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('乙源'));
      await tester.tap(find.text('乙源'));
      await tester.pump();
      expect(second.currentUri, endsWith('b/ep1'));
      expect(second.restoring, isTrue);
      expect(first.disposed, isFalse);
      expect(flow.confirmed, ['a']);
      if (revoked) {
        flow.revoked.add('b/ep1');
        second.restore.complete();
      } else {
        second.fail();
      }
      await tester.pumpAndSettle();
      expect(second.disposed, isTrue);
      expect(first.state.playing, isTrue);
      expect(flow.released, ['b/ep1']);
      if (!revoked) second.restore.complete();
      await tester.pump();
      expect(flow.confirmed, ['a']);
      expect(flow.playback, [('a', true), if (!revoked) ('b', false)]);
      if (revoked) expect(flow.workspace.routeStats.containsKey(('b', 'road-b')), isFalse);
      await flow.close(tester);
    });
  }

  testWidgets('片长更正后按新剪辑重新读取，旧自动跳过点不会误用', (tester) async {
    final flow = FlowFixture();
    final source = AnimePlayerSource(
      sourceId: 'a',
      roadKey: 'road-a',
      sourceDigest: '版本甲',
      roadName: '线路',
      name: '甲源',
      episodes: const [flowEpisode],
      resolve: flow.args().current!.resolve,
    );
    flow.workspace.settings = const AnimeSettings(skipMode: AnimeSkipMode.automatic);
    flow.workspace.segment = AnimeOpEdSegment(
      subjectId: 'series',
      seasonId: 'season',
      cutKey: animePlayerCutKey('a', 'road-a', const Duration(minutes: 24), sourceDigest: '版本甲'),
      updatedAt: DateTime.utc(2026),
      opStartMs: 60000,
      opEndMs: 90000,
    );
    await flow.mount(
      tester,
      args: AnimePlayerArgs.online(subject: flowSubject, episode: flowEpisode, current: source, sources: [source]),
    );
    flow.engine.correctDuration(const Duration(minutes: 18));
    await tester.pump();
    flow.engine.move(const Duration(seconds: 65));
    await tester.pump();
    expect(flow.engine.seeks, isEmpty);
    flow.engine.correctDuration(const Duration(minutes: 24));
    await tester.pump();
    expect(flow.engine.seeks, [const Duration(seconds: 90)]);
    await flow.close(tester);
  });
}

class _PlaybackLibrary extends FakeAnimeWorkspace {
  _PlaybackLibrary(this.flow);
  final FlowFixture flow;

  @override
  Future<List<AnimeWatchProgress>> listContinueWatching(int limit) async => [?flow.workspace.saved];
}

void _layoutTests() {
  const play = ValueKey('player-center-play');

  testWidgets('全屏锁定时首次返回唤醒解锁键，超时重新计时，连续返回恢复竖屏操作', (tester) async {
    final flow = FlowFixture();
    await flow.mount(tester, size: const Size(360, 800));
    final engine = flow.engine;
    await tester.tap(find.byTooltip('暂停'));
    await tester.pump();
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    final lock = find.byTooltip('锁定');
    final unlock = find.byTooltip('解锁');
    final original = tester.getRect(lock);
    await tester.tap(lock);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 250));
    expect(unlock, findsNothing);
    expect(find.byType(PageView), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('再按一次退出全屏'), findsOneWidget);
    expect(tester.getRect(unlock.hitTestable()), original);
    await tester.pump(const Duration(seconds: 2));
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(unlock.hitTestable(), findsOneWidget);
    expect(find.byType(PageView), findsNothing);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(PageView), findsOneWidget);
    expect(find.byType(AnimePlayerDrawer), findsNothing);
    expect(unlock, findsNothing);
    expect(lock, findsNothing);
    expect(engine.state.playing, isFalse);
    await tester.tap(find.byTooltip('播放').hitTestable());
    await tester.pumpAndSettle();
    expect(engine.state.playing, isTrue);
    expect(flow.engines.single, same(engine));
    await flow.close(tester);
  });

  testWidgets('倍速与画面同栏，矮屏大字下各档一次可点，选择后保留媒体会话', (tester) async {
    final flow = FlowFixture();
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await flow.mount(tester, size: const Size(800, 360));
    for (final scale in [1.0, 1.3]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(scale == 1 ? '倍速' : '画面比例'));
      await tester.pumpAndSettle();
      final drawer = find.byType(AnimePlayerDrawer);
      expect(tester.widget<AnimePlayerDrawer>(drawer).selected.label, '倍速与画面');
      final content = find.descendant(of: drawer, matching: find.byType(PlayerSpeedFit));
      expect(tester.getTopLeft(content).dy, 48);
      expect(tester.getBottomLeft(content).dy, lessThanOrEqualTo(360));
      Finder option(String label) => find.descendant(of: content, matching: find.text(label));
      for (final label in [...cinemaSpeeds.map(cinemaSpeedLabel), ...CinemaFit.values.map((fit) => fit.label)]) {
        expect(option(label).hitTestable(), findsOneWidget, reason: '字号 $scale，选项 $label');
      }
      await tester.tap(option(scale == 1 ? '1.25×' : CinemaFit.crop.label));
      await tester.pumpAndSettle();
      expect(flow.engine.state.rate, 1.25);
      final options = tester.widget<PlayerSpeedFit>(content);
      expect(options.speed, 1.25);
      if (scale == 1.3) expect(options.fit, CinemaFit.crop);
      await tester.tap(find.byTooltip('关闭抽屉'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    expect(flow.engines, hasLength(1));
    await flow.close(tester);
  });

  testWidgets('弹幕一键切换与设置分开，横屏键盘打开后输入和发送均在画面内', (tester) async {
    final flow = FlowFixture();
    flow.workspace.comments = const [];
    await flow.mount(tester, size: const Size(800, 360));
    addTearDown(tester.view.resetViewInsets);
    expect(flow.workspace.fetches, isEmpty);
    await tester.tap(find.byTooltip('开启弹幕'));
    await tester.pumpAndSettle();
    expect(flow.workspace.settings.danmakuEnabled, isTrue);
    expect(flow.workspace.fetches, [314]);
    expect(find.byType(AnimePlayerDrawer), findsNothing);
    expect(find.byTooltip('关闭弹幕'), findsOneWidget);
    await tester.tap(find.byTooltip('弹幕设置'));
    await tester.pumpAndSettle();
    final more = find.text('更多弹幕设置');
    await tester.ensureVisible(more);
    await tester.tap(more);
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate((widget) => widget is TextField && widget.decoration?.hintText == '写点什么');
    final send = find.byTooltip('本机弹幕');
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, '流星');
    for (final keyboard in [160.0, 180.0, 220.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(AnimePlayerStage)), const Size(800, 360));
      for (final control in [field, send]) {
        final rect = tester.getRect(control.hitTestable());
        expect(rect.top, greaterThanOrEqualTo(48));
        expect(rect.bottom, lessThanOrEqualTo(360 - keyboard));
      }
    }
    await tester.tap(send);
    await tester.pump();
    expect(find.text('已加入本机弹幕'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await flow.close(tester);
  });

  testWidgets('窄分屏保留下一集，选集可经更多操作打开，抽屉不露出被盖住的播放键', (tester) async {
    final flow = FlowFixture();
    await flow.mount(tester, size: const Size(360, 395));
    expect(find.byTooltip('下一集').hitTestable(), findsOneWidget);
    expect(find.byTooltip('选集'), findsNothing);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选集'));
    await tester.pumpAndSettle();
    expect(find.byType(AnimePlayerEpisodesPanel), findsOneWidget);
    expect(find.byKey(play), findsNothing);
    expect(find.byTooltip('暂停'), findsNothing);
    await tester.tapAt(const Offset(20, 197));
    await tester.pumpAndSettle();
    expect(find.byType(AnimePlayerDrawer), findsNothing);
    expect(flow.engine.state.playing, isTrue);
    await flow.close(tester);
  });

  testWidgets('分屏与抽屉共用面板，换栏不暂停、不缩画面', (tester) async {
    final flow = FlowFixture();
    await flow.mount(tester, size: const Size(360, 800));
    final stage = find.byType(AnimePlayerStage);
    final element = tester.element(stage);
    expect(tester.getSize(stage), const Size(360, 202.5));
    expect(find.byType(AnimePlayerEpisodesPanel), findsOneWidget);
    expect(find.byType(PageView), findsOneWidget);
    for (final label in ['选集', '简介', '评论', '换源']) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('评论'));
    await tester.pumpAndSettle();
    expect(find.text('这一集没有对应的讨论'), findsOneWidget);
    tester.view.physicalSize = const Size(800, 360);
    await tester.pumpAndSettle();
    expect(tester.element(stage), same(element));
    expect(find.byType(PageView), findsNothing);
    final engine = flow.engine;
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    final drawer = find.byType(AnimePlayerDrawer);
    final original = tester.element(drawer);
    expect(find.byType(AnimePlayerEpisodesPanel), findsOneWidget);
    expect(tester.getSize(stage), const Size(800, 360));
    final overlay = find.descendant(of: drawer, matching: find.byType(CampusOverlayGlass));
    expect(tester.getSize(overlay), const Size(336, 360));
    expect(CampusPalette.of(tester.element(overlay)).isDark, isTrue);
    expect(CampusPalette.of(tester.element(overlay)).id, CampusPalette.of(tester.element(stage)).id);
    expect(tester.getSize(find.byType(CampusTabs<AnimePlayerTab>)).height, 48);
    final scope = tester.widget<CampusGlassScope>(
      find.ancestor(of: overlay, matching: find.byType(CampusGlassScope)).first,
    );
    expect(scope.mode, CampusGlassMode.reduced);
    expect(scope.capped, isTrue);
    for (final label in ['换源', '评论', '弹幕', '字幕', '倍速与画面', '设置', '简介', '选集']) {
      final target = find.descendant(of: find.byType(CampusTabs<AnimePlayerTab>), matching: find.text(label));
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(tester.element(drawer), same(original));
      expect(tester.widget<AnimePlayerDrawer>(drawer).selected.label, label);
      expect(tester.getSize(stage), const Size(800, 360));
      expect(flow.engines.single, same(engine));
      expect(engine.toggles, 0);
      expect(engine.state.playing, isTrue);
      expect(tester.takeException(), isNull);
    }
    for (final tip in ['返回', '锁定', '暂停', '下一集', '前进10秒', '后退10秒']) {
      expect(find.byTooltip(tip), findsNothing);
    }
    final center = find.byKey(play).hitTestable();
    expect(tester.getRect(center), const Rect.fromLTWH(368, 148, 64, 64));
    for (final expected in [false, true]) {
      await tester.tap(center);
      await tester.pumpAndSettle();
      expect(engine.state.playing, expected);
      expect(tester.element(drawer), same(original));
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    expect(engine.disposed, isFalse);
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpAndSettle();
    expect(find.text('这一集没有对应的讨论'), findsOneWidget);
    expect(tester.element(stage), same(element));
    await flow.close(tester);
  });

  testWidgets('T18 竖屏各档字号和窄分屏不溢出，缺失端口和离线换源不留假入口', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final flow = FlowFixture();
    final page = AnimePlayerPage(
      args: AnimePlayerArgs.offline(
        subject: flowSubject,
        episode: flowEpisode,
        download: const AnimePlayerDownload(taskKey: 'task', path: '/sample/video.mp4', sourceId: 'a', roadKey: 'a1'),
      ),
      workspace: flow.workspace,
      createEngine: flow.createEngine,
      setAwake: flow.setAwake,
    );
    for (final dark in [false, true]) {
      for (final scale in [1.0, 1.3, 2.0]) {
        for (final width in [320.0, 360.0, 390.0, 411.0, 600.0, 720.0, 900.0]) {
          if (scale == 2.0 && width != 360) continue;
          tester.view.physicalSize = Size(width, width >= 600 ? 1120 : 740);
          await tester.pumpWidget(
            MaterialApp(
              theme: campusTheme(palette: dark ? CampusPalette.darkValues.first : CampusPalette.values.first),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale), boldText: scale == 2, highContrast: scale == 2),
                child: child!,
              ),
              home: page,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '屏宽 $width 字号 $scale');
          expect(find.byType(AnimePlayerEpisodesPanel), findsOneWidget);
          expect(find.text('换源'), findsNothing);
          expect(find.byTooltip('一起看'), findsNothing);
          expect(find.byTooltip('画中画'), findsNothing);
          expect(find.byType(AnimeFollowPill), findsNothing);
          expect(find.byTooltip('批量缓存'), findsNothing);
        }
      }
    }
    tester.view.physicalSize = const Size(360, 395);
    await tester.pumpAndSettle();
    expect(find.byType(PageView), findsNothing);
    expect(tester.getSize(find.byType(AnimePlayerStage)), const Size(360, 395));
    // 离线单集没有下一集，选集可直接排进底栏。
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    final panel = find.descendant(of: find.byType(AnimePlayerDrawer), matching: find.byType(CampusOverlayGlass));
    expect(tester.widget<CampusOverlayGlass>(panel).solid, isTrue);
    expect(tester.getSize(panel).width, 320);
    expect(find.byKey(play), findsNothing);
    expect(flow.engines, hasLength(1));
    await flow.close(tester);
  });

  testWidgets('简介回番剧详情先归还播放会话，能立即续播而不重复打开详情', (tester) async {
    final flow = FlowFixture();
    final service = AnimeService(
      workspace: _PlaybackLibrary(flow),
      launcher: (context, service, request) => AnimePlayerPage(
        service: service,
        workspace: flow.workspace,
        args: flow.args(),
        createEngine: flow.createEngine,
        setAwake: flow.setAwake,
      ).push(context, trackRoute: service.trackRoute),
    );
    addTearDown(service.dispose);
    await animePump(tester, const Scaffold(body: Text('合成入口')), scale: 1);
    unawaited(
      service.openPlayer(
        tester.element(find.text('合成入口')),
        AnimePlayLaunchRequest(subject: flowSubject, sourceId: 'a', episodeId: flowEpisode.episodeId),
      ),
    );
    await tester.pumpAndSettle();
    for (var i = 1; i <= 2; i++) {
      expect(flow.engines, hasLength(i));
      final current = flow.engine;
      current.move(const Duration(seconds: 63));
      await tester.pump();
      await tester.tap(find.text('简介'));
      await tester.pumpAndSettle();
      expect(find.text('加入追番'), findsOneWidget);
      await tester.tap(find.text('打开番剧详情'));
      await tester.pumpAndSettle();
      expect(current.disposed, isTrue);
      expect(find.byType(AnimePlayerPage, skipOffstage: false), findsNothing);
      expect(find.byType(AnimeDetailPage, skipOffstage: false), findsOneWidget);
      if (i == 1) {
        await tester.tap(find.textContaining('续播'));
        await tester.pumpAndSettle();
      }
    }
    await flow.close(tester);
  });

  testWidgets('T14 首次打开缓慢可立即换源，失败后再次切换仍可取消', (tester) async {
    final flow = FlowFixture();
    final wait = flow.waitForSource = Completer<void>();
    await flow.mount(tester);
    await tester.pump(const Duration(seconds: 9));
    await tester.tap(find.byTooltip('换番源'));
    await tester.pumpAndSettle();
    expect(flow.cancelled, ['a/ep1']);
    expect(flow.playback, isEmpty);
    await tester.ensureVisible(find.text('乙源'));
    await tester.tap(find.text('乙源'));
    await tester.pump();
    await tester.ensureVisible(find.text('取消'));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(flow.cancelled, ['a/ep1', 'b/ep1']);
    wait.complete();
    await tester.pumpAndSettle();
    expect(flow.released, unorderedEquals(['a/ep1', 'b/ep1']));
    expect(flow.playback, isEmpty);
    expect(flow.confirmed, isEmpty);
    await flow.close(tester);
  });
}
