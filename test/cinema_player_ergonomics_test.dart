import 'dart:math' as math;
import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart' show debugCampusOhosOverride;
import 'package:superxd/toolbox/cinema/anime/player/anime_oped_bar.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_controls.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_chrome.dart';
import 'package:superxd/toolbox/cinema/cinema_player_controls.dart' show CinemaPlayerControls;

import 'anime_player_flow.dart' show FlowEngine;
import 'form_layout_support.dart' show loadCampusFonts;

const _wide = Size(800, 360);
const _portrait = Size(360, 800);
const _split = Size(360, 395);
const _blank = Offset(220, 128);
const _fade = Duration(milliseconds: 250);
const _hold = Duration(milliseconds: 600);
final _rail = find.byKey(const ValueKey('player-progress'));
final _center = find.byKey(const ValueKey('player-center-play'));

class _Engine extends FlowEngine {
  _Engine() : super(CinemaEngineKind.system);

  final volumes = <double>[];
  final actions = <String>[];

  @override
  Future<void> setVolume(double volume) {
    volumes.add(volume);
    return super.setVolume(volume);
  }
}

Future<_Engine> _mount(
  WidgetTester tester, {
  required bool anime,
  _Engine? existing,
  Size window = _wide,
  double scale = 1,
  EdgeInsets padding = EdgeInsets.zero,
  EdgeInsets system = EdgeInsets.zero,
  bool playing = false,
  bool accessible = false,
  bool push = false,
  String? error,
  Duration duration = const Duration(minutes: 24),
}) async {
  final player = existing ?? _Engine();
  if (existing == null) {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(player.dispose);
    player.duration = duration;
    player.move(const Duration(minutes: 3));
    player.reportPlaying(playing);
    await player.setRate(1.25);
    await player.setVolume(50);
    player.rates.clear();
    player.volumes.clear();
  }
  tester.view.physicalSize = window;
  final full = window.width > window.height || window == _split;
  final height = full ? window.height : math.max(192.0, window.width * 9 / 16);
  const title = '合成样片与非常长的系列片名';
  const subtitle = '第 12 集 星海列车继续前行';
  void action() => player.actions.add('打开面板');
  void next() => player.actions.add('下一集');
  void reload() => player.actions.add('重试');
  final controls = anime
      ? AnimePlayerControls(
          player: player,
          fullscreen: full,
          title: title,
          subtitle: subtitle,
          fit: CinemaFit.automatic,
          busy: false,
          error: error,
          onFit: (_) {},
          onBack: action,
          onFullscreen: action,
          onPlayPause: player.playOrPause,
          onSeek: player.seek,
          onTemporaryRate: player.setRate,
          onRate: player.setRate,
          onNext: next,
          onReload: reload,
          onEpisodes: action,
          onSettings: action,
          onSource: action,
          onComments: action,
          onToggleDanmaku: action,
          onDanmaku: action,
          onOpEd: action,
          onSubtitle: action,
          onSyncplay: action,
          sleepLabel: '15 分钟',
          incognito: true,
          followButton: IconButton(tooltip: '追番', onPressed: action, icon: const CampusIcon(CampusIcons.follow)),
          opEdBar: Builder(builder: (context) {
            final slot = context.dependOnInheritedWidgetOfExactType<AnimeOpEdSlot>();
            return slot?.inline == true
                ? IconButton(tooltip: '跳过片头', onPressed: action, icon: const CampusIcon(CampusIcons.skipIntro))
                : const SizedBox.shrink();
          }),
        )
      : CinemaPlayerControls(
          player: player,
          fullscreen: full,
          title: title,
          subtitle: subtitle,
          fit: CinemaFit.automatic,
          busy: false,
          error: error,
          onFit: (_) {},
          onBack: action,
          onFullscreen: action,
          onReload: reload,
          onNext: next,
          episodes: const ['第一集', '第二集'],
          onEpisode: (_) => action(),
        );
  final page = MediaQuery(
    data: MediaQueryData(
      size: window,
      textScaler: TextScaler.linear(scale),
      padding: padding,
      viewPadding: padding,
      systemGestureInsets: system,
      accessibleNavigation: accessible,
    ),
    child: Material(
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: window.width, height: height, child: controls),
      ),
    ),
  );
  final navigator = push ? GlobalKey<NavigatorState>() : null;
  await tester.pumpWidget(MaterialApp(
    theme: campusTheme(),
    navigatorKey: navigator,
    home: push ? const SizedBox.expand() : page,
  ));
  if (navigator != null) {
    navigator.currentState!.push(CampusPageRoute<void>(builder: (_) => page));
    await tester.pumpAndSettle();
  }
  await tester.pump();
  return player;
}

// 底栏内外不靠文字是否存在判断可用性。逐个检查中心落点，再比较完整触区。
Map<String, Rect> _targets(WidgetTester tester) {
  final bounds = tester.getRect(find.byType(PlayerChrome));
  final targets = <String, Rect>{};
  void record(String name, Finder target) {
    expect(target.hitTestable(), findsOneWidget, reason: name);
    final rect = tester.getRect(target);
    // 用布局尺寸验触区，避免两端全局小数坐标相减产生尾差。
    expect(tester.getSize(target).shortestSide, greaterThanOrEqualTo(48), reason: '$name $rect');
    expect(bounds.intersect(rect), rect, reason: '$name 被画面裁切');
    for (final other in targets.entries) {
      expect(other.value.overlaps(rect), isFalse, reason: '$name $rect 与 ${other.key} ${other.value} 重叠');
    }
    targets[name] = rect;
  }

  record('进度', _rail);
  record('中央播放', _center);
  final tips = find.byTooltip(RegExp('.+'));
  for (final (index, element) in tips.evaluate().indexed) {
    final tip = element.widget;
    final label = tip is RawTooltip ? tip.semanticsTooltip : (tip as Tooltip).message;
    record('$label #$index', tips.at(index));
  }
  return targets;
}

void main() {
  var loaded = false;
  for (final anime in [false, true]) {
    group(anime ? '动漫控件' : '影院控件', () {
      testWidgets('五种窗口和两档字号，按钮完整可点、互不重叠，进度独占 48dp', (tester) async {
        if (!loaded) {
          await loadCampusFonts(tester);
          loaded = true;
        }
        for (final window in [_portrait, _wide, const Size(320, 740), const Size(568, 320), _split]) {
          final full = window.width > window.height || window == _split;
          final wide = window == _wide;
          for (final scale in [1.0, 1.3]) {
            final scene = '$window $scale×';
            await _mount(
              tester,
              anime: anime,
              window: window,
              scale: scale,
              duration: const Duration(hours: 2, minutes: 13),
            );
            expect(tester.takeException(), isNull, reason: scene);
            expect(find.byType(CampusSmartReachAnchor), findsNothing);
            expect(find.byType(Scrollable), findsNothing, reason: scene);
            for (final tip in [
              '后退10秒', '前进10秒', '播放', '下一集', '倍速',
              if (full) ...['锁定', '退出全屏'] else '全屏',
              if (anime) ...[
                '开启弹幕',
                if (!full || wide) '快进 80 秒',
                if (wide) ...['换源', '评论', '一起看', '弹幕设置', '字幕', '画面比例', '选集']
                else '更多操作',
              ] else ...[
                '画面比例',
                if (full) '选集',
              ],
            ]) {
              expect(find.byTooltip(tip), findsWidgets, reason: '$scene $tip');
            }
            if (!anime) expect(find.text('+80'), findsNothing);
            final rects = _targets(tester);
            final rail = rects['进度']!;
            expect(rail.width, window.width - 48, reason: scene);
            expect(rail.height, 48);
            expect(rail.left, 24);
            final center = rects['中央播放']!;
            expect(center.center.dx, window.width / 2);
            expect(center.size, Size.square(full ? 64 : 48));
            final prev = tester.getRect(find.byTooltip('后退10秒'));
            final next = tester.getRect(find.byTooltip('前进10秒'));
            expect(prev.size, const Size.square(48));
            expect(next.size, prev.size);
            expect(center.left - prev.right, next.left - center.right);
            if (window != _split) expect(center.left - prev.right, full ? 40 : 32);
            if (window == _portrait) {
              expect(rail.top, 106.5);
              expect(center.left, 156);
              expect(center.top, closeTo(53, .5));
            }
            if (wide) {
              expect(rail.top, 260);
              expect(center.top, 148);
              expect(tester.getRect(find.byTooltip('锁定')), const Rect.fromLTWH(24, 156, 48, 48));
            }
            await tester.pumpWidget(const SizedBox());
          }
        }
      });

      testWidgets('左右挖孔互换所有控件零位移，握姿不产生订阅且锁键始终固定', (tester) async {
        final calls = <String>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        debugCampusOhosOverride = true;
        addTearDown(() {
          CampusSmartReach.resetForTest();
          debugCampusOhosOverride = null;
        });
        for (final name in ['superxd/smart_reach', 'superxd/smart_reach_events']) {
          final channel = MethodChannel(name);
          messenger.setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            return null;
          });
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        }
        final player = await _mount(tester, anime: anime, scale: 1.3, padding: const EdgeInsets.only(left: 36, right: 16));
        final first = _targets(tester);
        expect(first['进度'], const Rect.fromLTWH(36, 260, 728, 48));
        await _mount(tester, anime: anime, existing: player, scale: 1.3, padding: const EdgeInsets.only(left: 16, right: 36));
        expect(_targets(tester), first);
        const fixed = Rect.fromLTWH(36, 156, 48, 48);
        for (final tip in ['锁定', '解锁']) {
          for (final hand in [...SmartReachHand.values, SmartReachHand.unknown]) {
            CampusSmartReach.hand.value = hand;
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 70));
            expect(tester.getRect(find.byTooltip(tip)), fixed);
          }
          await tester.tap(find.byTooltip(tip));
          await tester.pumpAndSettle();
        }
        expect(calls, isEmpty);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('中央前后十秒可抵消，进度支持读屏增减和当前时刻、总片长', (tester) async {
        final player = await _mount(tester, anime: anime);
        await tester.tap(find.byTooltip('后退10秒'));
        await tester.pump();
        await tester.tap(find.byTooltip('前进10秒'));
        await tester.pump();
        expect(player.seeks, [const Duration(seconds: 170), const Duration(seconds: 180)]);
        final slider = find.bySemanticsLabel('播放进度');
        final node = tester.getSemantics(slider);
        expect(node, isSemantics(isSlider: true, hasIncreaseAction: true, hasDecreaseAction: true));
        expect(node.value, allOf(contains('03:00'), contains('24:00')));
        node.owner!.performAction(node.id, SemanticsAction.increase);
        await tester.pump();
        expect(player.seeks.last, greaterThan(const Duration(minutes: 3)));
        final updated = tester.getSemantics(slider);
        updated.owner!.performAction(updated.id, SemanticsAction.decrease);
        await tester.pump();
        expect(player.seeks.last, const Duration(minutes: 3));
        await tester.tap(_center);
        await tester.pump();
        expect(player.toggles, 1);
        await tester.pumpWidget(const SizedBox());
      });

      for (final rail in [false, true]) {
        testWidgets('iOS ${rail ? '进度轨' : '画面'}横拖和快甩各跳一次，边缘返回不跳转', (tester) async {
          final player = await _mount(
            tester, anime: anime, push: true, window: _portrait,
            system: const EdgeInsets.symmetric(horizontal: 40),
          );
          final y = rail ? tester.getCenter(_rail).dy : 65.0;
          final start = Offset(64, y);
          await tester.timedDragFrom(start, const Offset(216, 0), const Duration(seconds: 1));
          await tester.pumpAndSettle();
          expect(find.byType(PlayerChrome), findsOneWidget);
          expect(player.seeks, hasLength(1));
          await tester.flingFrom(start, const Offset(80, 0), 1000);
          await tester.pumpAndSettle();
          expect(find.byType(PlayerChrome), findsOneWidget);
          expect(player.seeks, hasLength(2));
          await tester.timedDragFrom(Offset(30, y), const Offset(216, 0), const Duration(seconds: 1));
          await tester.pumpAndSettle();
          expect(find.byType(PlayerChrome), findsNothing);
          expect(player.seeks, hasLength(2));
        }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
      }

      testWidgets('左右及系统边缘禁止拖动，位于同一点的轻触和双击有效', (tester) async {
        final brightness = <String>[];
        const channel = MethodChannel('github.com/aaassseee/screen_brightness');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          brightness.add(call.method);
          return call.method == 'getApplicationScreenBrightness' ? .5 : null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final player = await _mount(tester, anime: anime);
        for (final p in [const Offset(23, 130), const Offset(777, 130)]) {
          await tester.dragFrom(p, Offset(p.dx < 400 ? 100 : -100, 0));
          await tester.dragFrom(p, const Offset(0, 100));
        }
        expect(player.seeks, isEmpty);
        expect(player.volumes, isEmpty);
        expect(brightness, isNot(contains('setApplicationScreenBrightness')));
        const left = Offset(12, 135);
        await tester.tapAt(left);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(_fade);
        expect(_rail, findsNothing);
        await _mount(tester, anime: anime, existing: player, system: const EdgeInsets.symmetric(horizontal: 80));
        for (final p in [const Offset(39, 135), const Offset(761, 135), const Offset(160, 23), const Offset(600, 337)]) {
          await tester.dragFrom(p, Offset(0, p.dy < 180 ? 100 : -100));
        }
        expect(player.volumes, isEmpty);
        expect(brightness, isNot(contains('setApplicationScreenBrightness')));
        await tester.dragFrom(const Offset(759, 135), const Offset(0, 100));
        await tester.pump();
        expect(player.volumes.last, lessThan(50), reason: '系统避让上限是 40dp');
        await tester.tapAt(left);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tapAt(left);
        await tester.pump(const Duration(milliseconds: 350));
        expect(player.toggles, 1);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('拖动锁定方向，额外手指不产生调节或跳转，取消也不提交预览', (tester) async {
        final player = await _mount(tester, anime: anime);
        final primary = await tester.startGesture(_blank);
        final second = await tester.startGesture(const Offset(675, 126));
        await second.moveBy(const Offset(0, 90));
        await second.moveBy(const Offset(100, 0));
        await second.up();
        await primary.cancel();
        await tester.pump();
        expect(player.volumes, isEmpty);
        expect(player.seeks, isEmpty);
        final drag = await tester.startGesture(const Offset(660, 126));
        await drag.moveBy(const Offset(-36, 0));
        await drag.moveBy(const Offset(-100, 0));
        await drag.moveBy(const Offset(0, 104));
        await tester.pump();
        expect(player.volumes, isEmpty);
        expect(player.seeks, isEmpty);
        expect(find.textContaining(RegExp('[−-]00:')), findsOneWidget);
        await drag.cancel();
        // 双击识别器在 pointer down 时保留短间隔计时，取消后让该计时走完。
        await tester.pump(const Duration(milliseconds: 100));
        expect(player.seeks, isEmpty);
        expect(find.textContaining(RegExp('[−-]00:')), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('系统返回区宽于轨道留白时，进度边缘只接受点按，不收拖动', (tester) async {
        final player = await _mount(tester, anime: anime, system: const EdgeInsets.symmetric(horizontal: 40));
        final y = tester.getCenter(_rail).dy;
        for (final x in [30.0, 770.0]) {
          await tester.dragFrom(Offset(x, y), Offset(x < 400 ? 120 : -120, 0));
          await tester.pump();
          expect(player.seeks, isEmpty);
        }
        await tester.tapAt(Offset(30, y));
        await tester.pump();
        expect(player.seeks.single.inSeconds, closeTo(11, 1));
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('竖屏调节满程不低于 240dp，音量浮标在松手后保留 600ms', (tester) async {
        final player = await _mount(tester, anime: anime, window: _portrait);
        final touch = await tester.startGesture(const Offset(320, 90));
        await touch.moveBy(const Offset(0, -60));
        await tester.pump();
        expect(player.volumes.last, closeTo(75, .01));
        expect(_center, findsNothing);
        final bar = find.byType(LinearProgressIndicator);
        expect(tester.getSize(bar), const Size(120, 4));
        expect(tester.widget<LinearProgressIndicator>(bar).color, Colors.white);
        await touch.up();
        await tester.pump(const Duration(milliseconds: 599));
        expect(find.text('75%'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump(_fade);
        expect(bar, findsNothing);
        expect(_center.hitTestable(), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('退后台先还原按住的倍率、清除进度预览，回前台迟到抬指不提交', (tester) async {
        final player = await _mount(tester, anime: anime, playing: true);
        addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
        for (final speed in [true, false]) {
          final touch = await tester.startGesture(speed ? _blank : tester.getCenter(_rail));
          await tester.pump(_hold);
          expect(find.textContaining(speed ? '倍速播放中' : '+09:00'), findsOneWidget);
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          await tester.pump();
          expect(player.rates, [2.0, 1.25]);
          expect(find.textContaining(speed ? '倍速播放中' : '+09:00'), findsNothing);
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump();
          await touch.up();
          await tester.pump();
          expect(player.seeks, isEmpty);
          expect(player.rates, [2.0, 1.25]);
        }
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('进度向内和向下均能在屏内四分之一细调，超时不隐藏，取消不提交', (tester) async {
        final player = await _mount(tester, anime: anime, playing: true);
        final rail = tester.getRect(_rail);
        // 从轨道触区靠上位置出发，向下 80dp 后仍未超出 360dp 窗口。
        final origin = Offset(rail.center.dx, rail.top + 8);
        for (final dy in [80.0, -80.0]) {
          final drag = await tester.startGesture(origin);
          await drag.moveBy(Offset(0, dy));
          await drag.moveBy(Offset(rail.width / 4, 0));
          await tester.pump(const Duration(seconds: 4));
          expect(_rail, findsOneWidget);
          expect(find.text('¼ 细调'), findsOneWidget);
          expect(player.seeks, isEmpty);
          if (dy > 0) {
            await drag.cancel();
          } else {
            await drag.up();
          }
          await tester.pump();
          expect(find.text('¼ 细调'), findsNothing);
        }
        // 24 分钟正中起手，再走四分之一屏，细调只多跳 90 秒。
        expect(player.seeks.single.inSeconds, closeTo(810, 1));
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('真实长按跨过自动收起时限，取消、旋转和退出都只恢复一次基础倍率', (tester) async {
        final player = await _mount(tester, anime: anime, playing: true);
        for (final action in ['取消', '旋转', '退出']) {
          player.rates.clear();
          final hold = await tester.startGesture(_blank);
          await tester.pump(_hold);
          expect(player.rates, [2.0]);
          final message = find.textContaining('倍速播放中');
          expect(tester.getCenter(message).dy, closeTo(88, 1));
          await tester.pump(const Duration(seconds: 4));
          expect(_rail, findsOneWidget);
          if (action == '旋转') {
            await _mount(tester, anime: anime, existing: player, window: _portrait);
          } else if (action == '退出') {
            await tester.pumpWidget(const SizedBox());
          }
          await hold.cancel();
          await tester.pump();
          expect(player.rates, [2.0, 1.25], reason: action);
          expect(message, findsNothing);
          if (action == '旋转') {
            await _mount(tester, anime: anime, existing: player);
          }
        }
      });

      testWidgets('仍按住播放时用另一指锁定，迟到抬指不执行旧按钮', (tester) async {
        final player = await _mount(tester, anime: anime);
        final down = await tester.startGesture(tester.getCenter(_center));
        await tester.pump();
        await tester.tap(find.byTooltip('锁定'));
        await tester.pumpAndSettle();
        await down.up();
        await tester.pump();
        expect(find.byTooltip('解锁').hitTestable(), findsOneWidget);
        expect(player.toggles, 0);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('锁定挡住手势、错误与连播操作，暂停后仍在三秒淡出且可再唤醒', (tester) async {
        final player = await _mount(tester, anime: anime, playing: true);
        final lock = tester.getRect(find.byTooltip('锁定'));
        await tester.tapAt(lock.center);
        await tester.pumpAndSettle();
        expect(_rail, findsNothing);
        await tester.tapAt(_blank);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tapAt(_blank);
        await tester.dragFrom(_blank, const Offset(220, 0));
        await tester.dragFrom(const Offset(600, 125), const Offset(0, 100));
        final hold = await tester.startGesture(_blank);
        await tester.pump(_hold);
        await hold.cancel();
        await tester.pump();
        expect(player.rates, isEmpty);
        expect(player.seeks, isEmpty);
        expect(player.volumes, isEmpty);
        expect(player.toggles, 0);
        player.reportPlaying(false);
        player.completed.add(true);
        await tester.pump();
        await tester.pump(const Duration(seconds: 9));
        await tester.pump(_fade);
        expect(find.byTooltip('解锁'), findsNothing);
        expect(player.actions, isEmpty);
        await tester.tapAt(_blank);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(_fade);
        final unlock = find.byTooltip('解锁');
        expect(tester.getRect(unlock), lock);
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(_fade);
        expect(unlock, findsNothing);
        await _mount(tester, anime: anime, existing: player, error: '合成错误');
        await tester.tapAt(_wide.center(Offset.zero));
        await tester.pumpAndSettle();
        final reload = anime ? find.byTooltip('重新载入') : find.text('重新载入');
        expect(reload.hitTestable(), findsNothing);
        expect(player.actions, isEmpty);
        await tester.tap(unlock);
        await tester.pumpAndSettle();
        expect(reload.hitTestable(), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('读屏保持控件可用，普通模式恢复自动隐藏', (tester) async {
        final player = await _mount(tester, anime: anime, playing: true, accessible: true);
        await tester.pump(const Duration(seconds: 5));
        expect(_rail.hitTestable(), findsOneWidget);
        await _mount(tester, anime: anime, existing: player);
        await tester.pump(const Duration(seconds: 4));
        await tester.pump(_fade);
        expect(_rail, findsNothing);
        expect(_center, findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    });
  }

  testWidgets('影院横屏抽屉内始终用当前深色，外侧播放键容得下才显示，点击有响应', (tester) async {
    for (final size in [_wide, _split]) {
      final player = await _mount(tester, anime: false, window: size, scale: 1.3);
      final palette = CampusPalette.of(tester.element(_center));
      expect(palette.isDark, isFalse);
      await tester.tap(find.byTooltip('倍速'));
      await tester.pumpAndSettle();
      final panel = find.byType(PlayerSpeedFit);
      final dark = CampusPalette.of(tester.element(panel));
      expect(dark.id, palette.id);
      expect(dark.isDark, isTrue);
      expect(tester.getRect(panel).top, 48);
      for (final label in [...cinemaSpeeds.map(cinemaSpeedLabel), ...CinemaFit.values.map((item) => item.label)]) {
        final choice = find.descendant(of: panel, matching: find.text(label));
        expect(choice.hitTestable(), findsOneWidget, reason: '$size $label');
      }
      expect(find.byTooltip('锁定'), findsNothing);
      expect(find.byTooltip('前进10秒'), findsNothing);
      expect(_rail, findsNothing);
      if (size == _wide) {
        await tester.tap(_center.hitTestable());
        await tester.pumpAndSettle();
        expect(player.toggles, 1);
        expect(panel, findsOneWidget);
      } else {
        expect(_center, findsNothing);
      }
      await tester.tapAt(const Offset(16, 116));
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(_center.hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('影院竖屏在舞台外打开应用主题底部弹层，选择倍速后收起', (tester) async {
    final player = await _mount(tester, anime: false, window: _portrait);
    final stage = tester.getRect(find.byType(PlayerChrome));
    await tester.tap(find.byTooltip('倍速'));
    await tester.pumpAndSettle();
    final sheet = find.byType(CampusSheetPanel);
    expect(tester.getRect(sheet).bottom, greaterThan(stage.bottom));
    expect(CampusPalette.of(tester.element(sheet)).isDark, isFalse);
    await tester.tap(find.text('1.5×').hitTestable());
    await tester.pumpAndSettle();
    expect(player.rates, [1.5]);
    expect(sheet, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
