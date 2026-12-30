import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_controls.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_controls.dart';

import 'form_layout_support.dart' show loadCampusFonts;
import 'text_fit_support.dart' show scanTexts;

class _ControlEngine extends Fake implements CinemaEngine {
  final completed = StreamController<bool>.broadcast(sync: true);
  final playing = StreamController<bool>.broadcast(sync: true);
  final seeks = <Duration>[];
  final rates = <double>[];
  final savedRates = <double>[];
  final volumes = <double>[];
  final actions = <String>[];
  var fit = CinemaFit.automatic;
  var active = false;
  var position = const Duration(minutes: 3);
  var duration = const Duration(minutes: 24);

  @override
  final ValueNotifier<List<(Duration, Duration)>?> seekable = ValueNotifier(null);

  @override
  late final stream = CinemaEngineStreams(
    position: const Stream.empty(),
    duration: const Stream.empty(),
    playing: playing.stream,
    buffering: const Stream.empty(),
    completed: completed.stream,
    error: const Stream.empty(),
    width: const Stream.empty(),
    height: const Stream.empty(),
  );

  @override
  CinemaEngineState get state => CinemaEngineState(
    position: position,
    duration: duration,
    rate: rates.lastOrNull ?? 1.25,
    volume: volumes.lastOrNull ?? 50,
    playing: active,
  );

  @override
  Future<void> setVolume(double volume) async => volumes.add(volume);

  @override
  Future<void> dispose() async {
    await playing.close();
    await completed.close();
    seekable.dispose();
  }
}

Future<_ControlEngine> _mount(
  WidgetTester tester, {
  _ControlEngine? existing,
  bool playing = false,
  bool Function()? autoNextAllowed,
  bool fullscreen = true,
  Size size = const Size(800, 450),
  double textScale = 1,
  String? error,
  bool drawer = false,
  bool accessible = false,
  bool disableAnimations = false,
  bool busy = false,
  bool opening = false,
  bool Function()? canSeek,
  Future<bool> Function(Duration)? onQuickSeek,
  String? sleep,
  bool incognito = false,
  bool withOptional = false,
  EdgeInsets padding = EdgeInsets.zero,
}) async {
  final engine = existing ?? (_ControlEngine()..active = playing);
  if (existing == null) addTearDown(engine.dispose);
  void action(String name) => engine.actions.add(name);

  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          accessibleNavigation: accessible,
          disableAnimations: disableAnimations,
          padding: padding,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: SizedBox.fromSize(
          size: size,
          child: AnimePlayerControls(
            player: engine,
            title: '合成番剧',
            subtitle: '第 1 集',
            fullscreen: fullscreen,
            busy: busy,
            opening: opening,
            sourceName: '甲源',
            drawerOpen: drawer,
            canSeek: canSeek,
            onQuickSeek: onQuickSeek,
            sleepLabel: sleep,
            incognito: incognito,
            followButton: withOptional ? const SizedBox.square(dimension: 48) : null,
            onExpandStage: withOptional && !fullscreen ? () => action('放大') : null,
            onComments: withOptional ? () => action('评论') : null,
            onDetail: withOptional ? () => action('返回详情') : null,
            error: error,
            fit: engine.fit,
            onFit: (fit) => engine.fit = fit,
            onRate: (rate) {
              engine.rates.add(rate);
              engine.savedRates.add(rate);
            },
            onTemporaryRate: engine.rates.add,
            onSeek: engine.seeks.add,
            onPlayPause: () => action('切换播放'),
            onBack: () => action('返回'),
            onFullscreen: () => action('全屏'),
            onReload: () => action('重新载入'),
            onNext: () => action('下一集'),
            autoNextAllowed: autoNextAllowed,
            onEpisodes: () => action('选集'),
            onSource: () => action('换源'),
            onToggleDanmaku: () => action('开启弹幕'),
            onDanmaku: () => action('弹幕设置'),
            onSubtitle: () => action('字幕'),
            onOpEd: () => action('片头片尾'),
            onSyncplay: () => action('一起看'),
            onSettings: () => action('播放设置'),
            opEdBar: withOptional ? const SizedBox.square(dimension: 48) : const SizedBox.shrink(),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return engine;
}

void main() => registerControlsTests();

void registerControlsTests() {
  group('动漫播放控件', () {
    // 避开中部三键、上下栏和左侧锁键。
    const point = Offset(220, 210);
    const progress = ValueKey('player-progress');

    testWidgets('暂停中拖动进度条，松手只跳一次且不恢复播放', (tester) async {
      final engine = await _mount(tester);
      final slider = tester.getRect(find.byKey(progress));
      final drag = await tester.startGesture(slider.center);
      await drag.moveBy(Offset(slider.width / 5, 0));
      await tester.pump();
      expect(engine.seeks, isEmpty);
      await drag.up();
      await tester.pump();
      expect(engine.seeks.single, greaterThan(engine.state.position));
      expect(engine.actions, isEmpty);
    });

    testWidgets('转屏中断拖动不提交旧目标，唤回在播控件仍按时收起', (tester) async {
      final engine = await _mount(tester, playing: true);
      final gesture = await tester.startGesture(tester.getCenter(find.byKey(progress)));
      await tester.pump();
      expect(find.textContaining('+09:00'), findsOneWidget);
      await _mount(tester, size: const Size(360, 202.5), fullscreen: false, existing: engine);
      await gesture.up();
      await tester.pump();
      expect(find.textContaining('+09:00'), findsNothing);
      expect(engine.seeks, isEmpty);
      await tester.pump(cinemaControlsHide);
      expect(find.byTooltip('暂停').hitTestable(), findsNothing);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byTooltip('暂停'), findsNothing);
    });

    testWidgets('终集展示重看和返回详情，有详情入口时不误退到上一页', (tester) async {
      final engine = await _mount(tester, withOptional: true, autoNextAllowed: () => false);
      engine.completed.add(true);
      await tester.pump();
      expect(find.text('已看完'), findsOneWidget);
      await tester.tap(find.byTooltip('返回详情'));
      await tester.tap(find.byTooltip('重看'));
      await tester.pump();
      expect(engine.actions, ['返回详情', '切换播放']);
      expect(engine.seeks, [Duration.zero]);
    });

    testWidgets('画面横拖被系统打断时取消，正常松手后只跳一次并保留暂停', (tester) async {
      final engine = await _mount(tester);
      Future<TestGesture> drag() async {
        final gesture = await tester.startGesture(point);
        await gesture.moveBy(const Offset(30, 0));
        await gesture.moveBy(const Offset(100, 0));
        await tester.pump();
        expect(engine.seeks, isEmpty);
        return gesture;
      }

      final interrupted = await drag();
      await interrupted.cancel();
      await tester.pump();
      expect(engine.seeks, isEmpty);
      final completed = await drag();
      await completed.up();
      // 双击识别器为每次按下保留短暂的间隔计时。
      await tester.pump(const Duration(milliseconds: 100));
      expect(engine.seeks.single, greaterThan(engine.state.position));
      expect(engine.actions, isEmpty);
    });

    testWidgets('锁定时屏蔽双击和横拖，解锁后双击可切换播放', (tester) async {
      final engine = await _mount(tester);
      Future<void> doubleTap() async {
        await tester.tapAt(point);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tapAt(point);
        await tester.pump(const Duration(milliseconds: 350));
      }

      await tester.tap(find.byTooltip('锁定'));
      await tester.pumpAndSettle();
      await doubleTap();
      await tester.dragFrom(point, const Offset(100, 0));
      expect(engine.seeks, isEmpty);
      expect(engine.actions, isEmpty);
      await tester.tap(find.byTooltip('解锁'));
      await tester.pumpAndSettle();
      await doubleTap();
      expect(engine.actions, ['切换播放']);
    });

    testWidgets('播放时长按加速，松手恢复选定的倍速', (tester) async {
      final engine = await _mount(tester, playing: true);
      final finger = await tester.startGesture(point);
      await tester.pump(const Duration(milliseconds: 600));
      expect(engine.rates, [cinemaLongPressSpeed]);
      await finger.up();
      await tester.pump();
      expect(engine.rates, [cinemaLongPressSpeed, 1.25]);
      expect(engine.savedRates, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('上下栏和锁键用 200ms 同步淡入淡出，收起即交还画面手势', (tester) async {
      final engine = await _mount(tester, playing: true);
      final button = find.byTooltip('开启弹幕').hitTestable();
      const half = Duration(milliseconds: 100);
      void expectHalfOpacity() {
        for (final tip in ['返回', '锁定', '开启弹幕']) {
          final opacity = find.ancestor(of: find.byTooltip(tip), matching: find.byType(Opacity));
          expect(tester.widget<Opacity>(opacity.first).opacity, closeTo(.5, .01), reason: tip);
        }
      }

      expect(button, findsOneWidget);
      await tester.pump(cinemaControlsHide);
      expect(button, findsNothing);
      await tester.pump(half);
      expectHalfOpacity();
      await tester.pump(half);
      expect(find.byKey(progress, skipOffstage: false), findsNothing);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(half);
      expectHalfOpacity();
      await tester.pump(half);
      await tester.tap(button);
      expect(engine.actions, ['开启弹幕']);
    });

    testWidgets('系统减少动画时控件直接收起，唤回后保留顶栏状态', (tester) async {
      await _mount(tester, playing: true, disableAnimations: true);
      final back = find.byTooltip('返回');
      final original = tester.element(back);
      await tester.pump(cinemaControlsHide);
      expect(back, findsNothing);
      expect(find.byKey(progress, skipOffstage: false), findsNothing);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.element(back.hitTestable()), same(original));
    });

    testWidgets('右侧向上滑动调高音量，限制在内核音量范围', (tester) async {
      final engine = await _mount(tester);
      final finger = await tester.startGesture(const Offset(600, 240));
      await finger.moveBy(const Offset(0, -30));
      await finger.moveBy(const Offset(0, -90));
      await finger.up();
      await tester.pump(const Duration(seconds: 1));
      expect(engine.volumes.last, inExclusiveRange(50, 100));
      expect(engine.seeks, isEmpty);
    });

    testWidgets('左侧纵滑只改本应用亮度，离开时恢复', (tester) async {
      const channel = MethodChannel('github.com/aaassseee/screen_brightness');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method == 'getApplicationScreenBrightness' ? 0.6 : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final engine = await _mount(tester);
      final finger = await tester.startGesture(point);
      await finger.moveBy(const Offset(0, 30));
      await finger.moveBy(const Offset(0, 70));
      await finger.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls, contains('setApplicationScreenBrightness'));
      expect(calls, isNot(contains('setSystemScreenBrightness')));
      expect(engine.volumes, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(calls.last, 'resetApplicationScreenBrightness');
    });

    testWidgets('竖屏倍速和画幅共用整页底部弹层，选项与普通影院一致', (tester) async {
      final engine = await _mount(tester, size: const Size(360, 202.5), fullscreen: false);
      final sheet = find.byType(CampusSheetPanel);
      Future<void> choose(String menu, String label) async {
        if (menu == '画面比例') {
          await tester.tap(find.byTooltip('更多操作'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(menu));
        } else {
          await tester.tap(find.byTooltip(menu));
        }
        await tester.pumpAndSettle();
        expect(tester.getBottomLeft(sheet).dy, greaterThan(202.5));
        for (final option in [...cinemaSpeeds.map(cinemaSpeedLabel), ...CinemaFit.values.map((fit) => fit.label)]) {
          expect(find.descendant(of: sheet, matching: find.text(option)).hitTestable(), findsOneWidget, reason: option);
        }
        await tester.tap(find.descendant(of: sheet, matching: find.text(label)));
        await tester.pumpAndSettle();
        expect(sheet, findsNothing);
      }

      await choose('倍速', cinemaSpeedLabel(1.5));
      expect(engine.rates, [1.5]);
      expect(engine.savedRates, [1.5]);
      await choose('画面比例', CinemaFit.crop.label);
      expect(engine.fit, CinemaFit.crop);
    });

    testWidgets('小屏竖版可以切换全屏，重试按钮只触发重载', (tester) async {
      final engine = await _mount(tester, size: const Size(320, 180), fullscreen: false, error: '播放出错');
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('重新载入'));
      await tester.tap(find.byTooltip('全屏'));
      expect(engine.actions, ['重新载入', '全屏']);
    });

    testWidgets('竖屏大字保留集名、快进和弹幕开关，设置和展开画面收进更多操作', (tester) async {
      final engine = await _mount(tester, size: const Size(320, 200), fullscreen: false, textScale: 2, withOptional: true);
      expect(find.byTooltip('选集'), findsNothing);
      expect(find.byTooltip('换源'), findsNothing);
      expect(find.text('第 1 集'), findsOneWidget);
      for (final tip in ['开启弹幕', '下一集', '播放']) {
        await tester.tap(find.byTooltip(tip));
      }
      for (final label in ['弹幕设置', '字幕', '一起看', '片头片尾', '播放设置', '展开画面']) {
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }
      expect(engine.actions, ['开启弹幕', '下一集', '切换播放', '弹幕设置', '字幕', '一起看', '片头片尾', '播放设置', '放大']);
      await tester.tap(find.text('+80'));
      await tester.pump();
      expect(engine.seeks.single, const Duration(minutes: 4, seconds: 20));
      expect(tester.takeException(), isNull);
    });

    testWidgets('全屏大字可打开选集、换源、评论与字幕，不显示未接入的画中画和电量', (tester) async {
      final engine = await _mount(
        tester,
        size: const Size(800, 360),
        textScale: 1.3,
        withOptional: true,
        padding: const EdgeInsets.only(left: 36, right: 16),
        incognito: true,
        sleep: '15 分钟',
      );
      expect(tester.getTopLeft(find.byTooltip('返回')).dx, 36);
      expect(tester.getTopRight(find.byTooltip('播放设置')).dx, 764);
      expect(tester.getRect(find.byKey(progress)), const Rect.fromLTWH(36, 260, 728, 48));
      expect(find.byTooltip('画中画'), findsNothing);
      expect(find.textContaining('%'), findsNothing);
      expect(find.text('15 分钟'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^\d{2}:\d{2}$')), findsWidgets);
      Widget glyph(String tip) => tester
          .widget<IconButton>(find.byWidgetPredicate((widget) => widget is IconButton && widget.tooltip == tip))
          .icon;
      expect(glyph('开启弹幕'), isA<CustomPaint>());
      expect((glyph('评论') as CampusIcon).icon, CampusIcons.messagesSelected);
      expect((glyph('字幕') as CampusIcon).icon, CampusIcons.captions);
      const tips = ['选集', '换源', '评论', '开启弹幕', '弹幕设置', '字幕', '一起看', '播放设置', '下一集'];
      for (final tip in tips) {
        await tester.tap(find.byTooltip(tip).hitTestable());
      }
      expect(engine.actions, tips);
      expect(tester.takeException(), isNull);
    });

    testWidgets('不同屏宽与大字的计时、无痕、追番、OP 和快进不会挤出屏幕', (tester) async {
      for (final width in [320.0, 336.0, 360.0, 390.0, 411.0, 600.0]) {
        await _mount(
          tester,
          size: Size(width, 200),
          fullscreen: false,
          textScale: 2,
          sleep: '播完本集',
          incognito: true,
          withOptional: true,
        );
        expect(find.text('+80').hitTestable(), findsOneWidget);
        expect(tester.getSize(find.byKey(progress)), Size(width - 48, 48));
        expect(tester.takeException(), isNull);
        await _mount(tester, size: Size(width, 360), textScale: 2, sleep: '59:59', incognito: true, withOptional: true);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('长片三位分钟与非整倍速在窄竖屏、紧凑全屏均完整可见', (tester) async {
      await loadCampusFonts(tester);
      final engine = _ControlEngine()
        ..duration = const Duration(hours: 2, minutes: 13)
        ..position = const Duration(minutes: 100);
      addTearDown(engine.dispose);
      for (final width in [320.0, 384.0, 390.0, 392.0]) {
        final full = width > 320;
        await _mount(
          tester,
          existing: engine,
          size: Size(width, full ? 360 : 192),
          fullscreen: full,
          textScale: 1.3,
          withOptional: true,
        );
        if (!full) expect(find.text('100:00'), findsOneWidget);
        expect(find.text('1.25×').hitTestable(), findsOneWidget);
        expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty, reason: '宽度 $width');
      }
    });

    testWidgets('快进 80 秒只改进度，撤销还原到毫秒，片尾保留一秒', (tester) async {
      final engine = await _mount(tester, size: const Size(360, 202.5), fullscreen: false);
      engine.position = const Duration(milliseconds: 180321);
      await tester.tap(find.text('+80'));
      await tester.pump();
      final undo = find.text('已跳到 04:20 · 撤销');
      expect(engine.seeks.single, const Duration(milliseconds: 260321));
      expect(undo, findsOneWidget);
      await tester.tap(undo);
      await tester.pump();
      expect(undo, findsNothing);
      expect(engine.seeks.last, engine.position);
      engine.position = const Duration(minutes: 23);
      await tester.tap(find.text('+80'));
      await tester.pump();
      expect(engine.seeks.last, const Duration(minutes: 23, seconds: 59));
      await tester.pump(const Duration(milliseconds: 1999));
      expect(find.textContaining('已跳到'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.textContaining('已跳到'), findsNothing);
      expect(engine.actions, isEmpty);
    });

    testWidgets('跟随者不提交跳转，失败的快进不弹撤销', (tester) async {
      var allowed = false;
      var calls = 0;
      await _mount(
        tester,
        canSeek: () => allowed,
        onQuickSeek: (value) async {
          calls++;
          return false;
        },
      );
      await tester.tap(find.text('+80'));
      await tester.pumpAndSettle();
      expect(find.text('只有房主可以拖动进度'), findsOneWidget);
      expect(calls, 0);
      await tester.pump(const Duration(seconds: 5));
      allowed = true;
      await tester.tap(find.text('+80'));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.textContaining('已跳到'), findsNothing);
    });

    testWidgets('横屏在舞台内向上偏移 80 即进入四分之一速，回到原高度正常拖动，取消不跳转', (tester) async {
      final engine = await _mount(tester, size: const Size(800, 360));
      final slider = tester.getRect(find.byKey(progress));
      // 时钟也可能刚好走到目标时刻，按浮标目标的 18 号字定位。
      Finder target(String value) => find.byWidgetPredicate(
        (widget) => widget is Text && widget.data == value && widget.style?.fontSize == 18,
      );
      final drag = await tester.startGesture(slider.center);
      await tester.pump();
      expect(target('12:00'), findsOneWidget);
      expect(find.text('+09:00'), findsOneWidget);
      final dx = slider.width / 6;
      await drag.moveBy(const Offset(0, -80));
      await drag.moveBy(Offset(dx, 0));
      await tester.pump();
      expect(target('13:00'), findsOneWidget);
      expect(find.text('+10:00'), findsOneWidget);
      expect(find.text('¼ 细调'), findsOneWidget);
      await drag.moveBy(const Offset(0, 80));
      await drag.moveBy(Offset(dx, 0));
      await tester.pump();
      expect(target('17:00'), findsOneWidget);
      expect(find.text('+14:00'), findsOneWidget);
      expect(find.text('¼ 细调'), findsNothing);
      expect(engine.seeks, isEmpty);
      await drag.up();
      await tester.pump();
      expect(engine.seeks.single.inMilliseconds, closeTo(1020000, 1));
      final cancelled = await tester.startGesture(slider.center);
      await cancelled.cancel();
      await tester.pump();
      expect(engine.seeks.length, 1);
    });

    testWidgets('抽屉打开时交还命中且右侧纵滑不改音量，读屏时控件保持可见', (tester) async {
      for (final drawer in [true, false]) {
        final engine = await _mount(tester, playing: true, drawer: drawer, accessible: !drawer);
        await tester.pump(const Duration(seconds: 5));
        expect(find.byTooltip('暂停').hitTestable(), drawer ? findsNothing : findsOneWidget);
        if (drawer) {
          await tester.dragFrom(const Offset(650, 225), const Offset(0, -80));
          await tester.pump();
          expect(engine.volumes, isEmpty);
        }
      }
    });

    testWidgets('首开候选失败前后均不可锁定，有当前画面时即使缓冲也能锁定和解锁', (tester) async {
      final engine = await _mount(tester, busy: true, opening: true);
      final lock = find.byTooltip('锁定');
      expect(lock, findsNothing);
      for (final tip in ['弹幕设置', '开启弹幕', '字幕', '播放设置', '一起看', '定时关闭']) {
        final button = find.ancestor(of: find.byTooltip(tip), matching: find.byType(IconButton));
        expect(tester.widget<IconButton>(button).onPressed, isNull, reason: tip);
      }
      await _mount(tester, existing: engine, error: '打开失败');
      expect(lock, findsNothing);
      expect(find.byTooltip('重新载入').hitTestable(), findsOneWidget);
      await _mount(tester, existing: engine, busy: true);
      await tester.tap(lock);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.byTooltip('解锁'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(lock.hitTestable(), findsOneWidget);
    });

    testWidgets('打开八秒和缓冲十五秒分别给出换番源入口', (tester) async {
      for (final opening in [true, false]) {
        await _mount(tester, busy: true, opening: opening);
        if (opening) expect(find.text('正在打开 甲源'), findsOneWidget);
        await tester.pump(Duration(seconds: opening ? 7 : 14));
        expect(find.byTooltip('换番源'), findsNothing);
        await tester.pump(const Duration(seconds: 1));
        if (!opening) expect(find.text('缓冲较慢'), findsOneWidget);
        expect(find.byTooltip('换番源'), findsOneWidget);
      }
    });

    testWidgets('连播倒数中关闭自动联网立即取消，仍可手选下一集', (tester) async {
      var allowed = true;
      final engine = await _mount(tester, autoNextAllowed: () => allowed);
      engine.completed.add(true);
      await tester.pump();
      expect(find.text('8 秒后播放下一集'), findsOneWidget);
      allowed = false;
      await tester.pump(const Duration(seconds: 9));
      expect(engine.actions, isEmpty);
      expect(find.textContaining('秒后播放下一集'), findsNothing);
      await tester.tap(find.byTooltip('下一集'));
      expect(engine.actions, ['下一集']);
    });

    testWidgets('切换来源立即取消旧倒数，面板快速返回也不会自动开下一集', (tester) async {
      final engine = await _mount(tester);
      engine.completed.add(true);
      await tester.pump();
      expect(find.text('8 秒后播放下一集'), findsOneWidget);
      await tester.tap(find.byTooltip('换源'));
      await tester.pump();
      expect(find.textContaining('秒后播放下一集'), findsNothing);
      await tester.pump(const Duration(seconds: 9));
      expect(engine.actions, ['换源']);
    });

    testWidgets('拖动或打开竖屏弹层后才完播，结束操作后不追补连播', (tester) async {
      final engine = await _mount(tester, size: const Size(360, 202.5), fullscreen: false);
      final countdown = find.textContaining('秒后播放下一集');
      for (final tip in [null, '更多操作']) {
        TestGesture? drag;
        if (tip == null) {
          drag = await tester.startGesture(tester.getCenter(find.byKey(progress)));
          await tester.pump();
        } else {
          await tester.tap(find.byTooltip(tip));
          await tester.pumpAndSettle();
          expect(find.byType(CampusSheetPanel), findsOneWidget);
        }
        engine.completed.add(true);
        await tester.pump();
        expect(countdown, findsNothing);
        if (drag == null) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        } else {
          await drag.cancel();
        }
        await tester.pump(const Duration(seconds: 9));
        expect(countdown, findsNothing);
        expect(engine.actions, isEmpty);
        expect(engine.seeks, isEmpty);
        engine.completed.add(false);
        await tester.pump();
      }
    });

    testWidgets('切到后台取消连播，返回后不恢复旧倒数', (tester) async {
      final engine = await _mount(tester);
      engine.completed.add(true);
      await tester.pump();
      expect(find.text('8 秒后播放下一集'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 9));
      expect(engine.actions, isEmpty);
      expect(find.textContaining('秒后播放下一集'), findsNothing);
    });

    testWidgets('连播倒数可取消，跳转或播放状态变化后旧倒数失效', (tester) async {
      final engine = await _mount(tester);
      final countdown = find.textContaining('秒后播放下一集');
      Future<void> finish() async {
        engine.active = false;
        engine.playing.add(false);
        engine.completed.add(true);
        await tester.pump();
        expect(find.text('8 秒后播放下一集'), findsOneWidget);
      }

      await finish();
      engine.completed.add(false);
      await tester.pump();
      expect(countdown, findsNothing);
      await finish();
      engine.active = true;
      engine.playing.add(true);
      await tester.pump();
      expect(countdown, findsNothing);
      await finish();
      await tester.tap(find.byKey(progress));
      await tester.pump();
      expect(countdown, findsNothing);
      await finish();
      await tester.tap(find.text('取消'));
      await tester.pump(const Duration(seconds: 9));
      expect(engine.actions, isEmpty);
      await finish();
      await tester.pump(const Duration(seconds: 7));
      expect(engine.actions, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(engine.actions, ['下一集']);
    });
  });
}
