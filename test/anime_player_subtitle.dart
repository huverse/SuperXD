import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/danmaku/anime_danmaku_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_subtitle_sheet.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

const _srt = '1\n00:00:01,000 --> 00:00:02,000\n合成字幕\n';

void main() => registerSubtitleTests();

class _SubtitleEngine extends Fake implements CinemaEngine, CinemaEngineExtras {
  final captions = StreamController<String>.broadcast(sync: true);
  final selections = <String?>[];
  Duration? delay;
  int audioCount = 0;
  String audio = '0';

  @override
  CinemaEngineKind get kind => CinemaEngineKind.mpv;

  @override
  CinemaEngineCapabilities get capabilities =>
      CinemaEngineCapabilities(subtitleTracks: true, subtitleText: true, audioTracks: audioCount > 0);

  @override
  Future<List<CinemaTrack>> audioTracks() async => [
    for (var i = 0; i < audioCount; i++) CinemaTrack(id: '$i', label: '音轨 $i', selected: audio == '$i'),
  ];

  @override
  Future<void> selectAudioTrack(String id) async => audio = id;

  @override
  Stream<String> takeSubtitleText() => captions.stream;

  @override
  Future<List<CinemaTrack>> subtitleTracks() async => [
    CinemaTrack(id: '1', label: '轨道甲', selected: selections.lastOrNull == '1'),
  ];

  @override
  Future<void> selectSubtitleTrack(String? id) async => selections.add(id);

  @override
  Future<void> setSubtitleDelay(Duration delay) async => this.delay = delay;
}

class _NoSubtitleEngine extends Fake implements CinemaEngine, CinemaEngineExtras {
  @override
  CinemaEngineKind get kind => CinemaEngineKind.system;

  @override
  CinemaEngineCapabilities get capabilities => const CinemaEngineCapabilities();
}

Future<(_SubtitleEngine, AnimeMediaClock, AnimeSubtitleController)> _mount(
  WidgetTester tester, {
  AnimePlayerSidecar? sidecar,
}) async {
  final origin = tester.binding.clock.now();
  final clock = AnimeMediaClock(now: () => tester.binding.clock.now().difference(origin));
  final engine = _SubtitleEngine();
  final subtitles = AnimeSubtitleController(clock: clock, engine: engine, sidecar: () => sidecar);
  addTearDown(() async {
    subtitles.dispose();
    clock.dispose();
    await engine.captions.close();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      home: Scaffold(
        body: Stack(fit: StackFit.expand, children: [subtitles.overlay()]),
      ),
    ),
  );
  return (engine, clock, subtitles);
}

void registerSubtitleTests() {
  group('动漫播放器字幕', () {
    testWidgets('自动请求被拒时可以手动取线路字幕，换源时不继承旧租约字幕', (tester) async {
      final requests = <bool>[];
      final (_, clock, subtitles) = await _mount(
        tester,
        sidecar: (stop, {required automatic}) async {
          requests.add(automatic);
          return automatic ? null : utf8.encode(_srt);
        },
      );
      await subtitles.loadSidecar(automatic: true);
      expect(subtitles.hasExternalTrack, isFalse);
      final closed = subtitles.show(tester.element(find.byType(Scaffold)));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('读取线路字幕'));
      await tester.tap(find.text('读取线路字幕'));
      await tester.pumpAndSettle();
      expect(requests, [true, false]);
      expect(subtitles.hasExternalTrack, isTrue);
      expect(find.text('读取线路字幕'), findsNothing);
      expect(find.text('线路附带'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭面板'));
      await tester.pumpAndSettle();
      await closed;
      clock.update(position: const Duration(seconds: 1));
      await tester.pump();
      expect(find.text('合成字幕'), findsWidgets);
      final (_, _, next) = await _mount(tester);
      await next.restoreFrom(subtitles);
      expect(next.hasExternalTrack, isFalse);
    });

    testWidgets('多音轨排在字幕上方，切换后按原生结果高亮，单音轨不占位', (tester) async {
      final (player, _, subtitles) = await _mount(tester);
      final host = tester.element(find.byType(Scaffold));
      player.audioCount = 2;
      final opened = subtitles.show(host);
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(find.text('音轨 1')).dy, lessThan(tester.getTopLeft(find.text('关闭字幕')).dy));
      await tester.tap(find.text('音轨 1'));
      await tester.pumpAndSettle();
      expect(player.audio, '1');
      expect(tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, '音轨 1')).selected, isTrue);
      await tester.tap(find.byTooltip('关闭面板'));
      await tester.pumpAndSettle();
      await opened;
      player.audioCount = 1;
      final reopened = subtitles.show(host);
      await tester.pumpAndSettle();
      expect(find.text('音轨'), findsNothing);
      expect(find.text('音轨 0'), findsNothing);
      await tester.tap(find.byTooltip('关闭面板'));
      await tester.pumpAndSettle();
      await reopened;
    });

    testWidgets('窄抽屉切换内封、线路附带和本机文件，不重复读取线路字幕', (tester) async {
      var requests = 0;
      final (engine, clock, subtitles) = await _mount(
        tester,
        sidecar: (stop, {required automatic}) async {
          requests++;
          return utf8.encode(_srt);
        },
      );
      await subtitles.loadSidecar();
      await subtitles.loadText(_srt.replaceFirst('合成字幕', '本机字幕'));
      clock.update(position: const Duration(seconds: 1));
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: Row(
              children: [
                Expanded(child: subtitles.overlay()),
                SizedBox(
                  width: 320,
                  height: 280,
                  child: MediaQuery(
                    data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
                    child: subtitles.panel(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('本机字幕'), findsWidgets);
      expect(find.text('内封'), findsOneWidget);
      expect(find.byTooltip('关闭面板'), findsNothing);
      Future<void> choose(String title) async {
        final item = find.text(title);
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      await choose('线路附带');
      expect(find.text('合成字幕'), findsWidgets);
      await choose('轨道甲');
      engine.captions.add('内封字幕');
      await tester.pump();
      expect(find.text('内封字幕'), findsWidgets);
      await choose('本机文件');
      expect(find.text('本机字幕'), findsWidgets);
      expect(requests, 1);
      final slider = find.byType(CampusSlider).last;
      await tester.ensureVisible(slider);
      await tester.pumpAndSettle();
      final previous = subtitles.avoidBottomFraction.value;
      await tester.tap(slider);
      await tester.pumpAndSettle();
      expect(find.text('背景 50%'), findsOneWidget);
      expect(subtitles.avoidBottomFraction.value, greaterThan(previous));
      final (_, newClock, next) = await _mount(tester);
      await next.restoreFrom(subtitles);
      newClock.update(position: const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('本机字幕'), findsWidgets);
      final closed = next.show(tester.element(find.byType(Scaffold)));
      await tester.pumpAndSettle();
      expect(find.text('线路附带'), findsNothing);
      expect(find.text('背景 50%'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭面板'));
      await tester.pumpAndSettle();
      await closed;
    });

    testWidgets('内核没有字幕端口时不显示伪造的内封和线路开关', (tester) async {
      final origin = tester.binding.clock.now();
      final clock = AnimeMediaClock(now: () => tester.binding.clock.now().difference(origin));
      final subtitles = AnimeSubtitleController(clock: clock, engine: _NoSubtitleEngine());
      addTearDown(() {
        subtitles.dispose();
        clock.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(body: SizedBox(width: 320, height: 280, child: subtitles.panel())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('内封'), findsNothing);
      expect(find.text('线路附带'), findsNothing);
      expect(find.text('关闭字幕'), findsNothing);
      expect(find.text('字幕样式'), findsNothing);
      expect(find.text('导入字幕'), findsOneWidget);
      await subtitles.loadText(_srt);
      await tester.pumpAndSettle();
      expect(find.text('本机文件'), findsOneWidget);
      expect(find.text('字幕样式'), findsOneWidget);
      expect(find.text('关闭字幕'), findsOneWidget);
    });

    testWidgets('切回内嵌轨会取消在途片源字幕，迟到的内容不覆盖用户选择', (tester) async {
      final response = Completer<Uint8List>();
      var cancelled = false;
      final (engine, _, subtitles) = await _mount(
        tester,
        sidecar: (stop, {required automatic}) async {
          unawaited(stop.then((_) => cancelled = true));
          return response.future;
        },
      );
      final pending = subtitles.loadSidecar(automatic: true);
      await subtitles.selectEmbedded('1');
      expect(cancelled, isTrue);
      response.complete(utf8.encode(_srt));
      await pending;
      expect(subtitles.hasExternalTrack, isFalse);
      expect(engine.selections, ['1']);
    });

    testWidgets('暂停前后拖动按左闭右开显示 SRT，空档释放弹幕底部', (tester) async {
      final (_, clock, subtitles) = await _mount(tester);
      await subtitles.loadText(_srt);
      for (final ms in [999, 1000, 2000, 1999, 0]) {
        clock.update(position: Duration(milliseconds: ms), seek: true);
        await tester.pump();
        final active = ms >= 1000 && ms < 2000;
        expect(find.text('合成字幕'), active ? findsWidgets : findsNothing);
        expect(subtitles.avoidBottomFraction.value, active ? greaterThan(0) : equals(0));
      }
      expect(clock.playing, isFalse);
    });

    testWidgets('WebVTT 在两次位置回报之间跟随倍速和缓冲', (tester) async {
      final (_, clock, subtitles) = await _mount(tester);
      await subtitles.loadText('WEBVTT\n\n00:00.100 --> 00:00.300\n<b>短句</b>\n');
      clock.update(playing: true, playbackRate: 2);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('短句'), findsWidgets);
      clock.update(buffering: true);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('短句'), findsWidgets);
      clock.update(buffering: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('短句'), findsNothing);
      clock.update(playing: false);
    });

    testWidgets('ASS 取消样式标签、保留换行，正负毫秒偏移立即重算', (tester) async {
      final (_, clock, subtitles) = await _mount(tester);
      await subtitles.loadText(r'''[Events]
Format: Start, End, Text
Dialogue: 0:00:01.00,0:00:02.00,{\an2}上行\N下行''');
      clock.update(position: const Duration(milliseconds: 1001));
      await subtitles.setOffsetMs(1);
      await tester.pump();
      expect(find.text('上行\n下行'), findsWidgets);
      await subtitles.setOffsetMs(2);
      await tester.pump();
      expect(find.text('上行\n下行'), findsNothing);
      await subtitles.setOffsetMs(-998);
      await tester.pump();
      expect(find.text('上行\n下行'), findsWidgets);
      await subtitles.setOffsetMs(-999);
      await tester.pump();
      expect(find.text('上行\n下行'), findsNothing);
    });

    testWidgets('字幕偏移受解析器上限约束，重叠双语按原顺序显示', (tester) async {
      final (_, clock, subtitles) = await _mount(tester);
      await subtitles.loadText('$_srt\n2\n00:00:01,000 --> 00:00:02,500\nSecond\n');
      await subtitles.setOffsetMs(40001);
      expect(subtitles.offsetMs, 30000);
      clock.update(position: const Duration(seconds: 31));
      await tester.pump();
      expect(find.text('合成字幕\nSecond'), findsWidgets);
      clock.update(position: const Duration(seconds: 32));
      await tester.pump();
      expect(find.text('Second'), findsWidgets);
      await subtitles.setOffsetMs(-40001);
      expect(subtitles.offsetMs, -30000);
    });

    testWidgets('离线缓存文件可直接导入，后续坏字幕不覆盖可用轨道', (tester) async {
      final (_, clock, subtitles) = await _mount(tester);
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('anime_subtitles_');
        try {
          final file = await File('${dir.path}/subtitle.srt').writeAsString(_srt);
          await subtitles.loadFile(file.path);
        } finally {
          await dir.delete(recursive: true);
        }
      });
      await expectLater(subtitles.loadText('无效字幕'), throwsFormatException);
      clock.update(position: const Duration(seconds: 1));
      await tester.pump();
      expect(find.text('合成字幕'), findsWidgets);
    });

    testWidgets('面板选中内嵌字幕，毫秒偏移交给内核，关闭后不再显示', (tester) async {
      final (engine, _, subtitles) = await _mount(tester);
      final context = tester.element(find.byType(Scaffold));
      final closed = subtitles.show(context);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('轨道甲'));
      await tester.pump();
      await tester.tap(find.text('轨道甲'));
      await tester.pumpAndSettle();
      expect(engine.selections.last, '1');
      await tester.ensureVisible(find.byType(TextField));
      await tester.enterText(find.byType(TextField), '137');
      await tester.pump();
      await tester.tap(find.byTooltip('应用偏移'));
      await tester.pumpAndSettle();
      expect(engine.delay, const Duration(milliseconds: 137));
      await tester.ensureVisible(find.byTooltip('关闭面板'));
      await tester.pump();
      await tester.tap(find.byTooltip('关闭面板'));
      await tester.pumpAndSettle();
      await closed;
      engine.captions.add('内嵌');
      await tester.pump();
      expect(find.text('内嵌'), findsWidgets);
      expect(subtitles.avoidBottomFraction.value, greaterThan(0));
      await subtitles.selectEmbedded(null);
      await tester.pump();
      expect(engine.selections.last, isNull);
      expect(find.text('内嵌'), findsNothing);
      expect(subtitles.avoidBottomFraction.value, 0);
    });

    testWidgets('切到外挂时停用内嵌，旧轨晚到的文本不能覆盖外挂', (tester) async {
      final (engine, clock, subtitles) = await _mount(tester);
      await subtitles.selectEmbedded('1');
      engine.captions.add('内嵌字幕');
      await tester.pump();
      expect(find.text('内嵌字幕'), findsWidgets);
      await subtitles.loadText(_srt);
      expect(engine.selections.last, isNull);
      engine.captions.add('晚到字幕');
      clock.update(position: const Duration(seconds: 1));
      await tester.pump();
      expect(find.text('合成字幕'), findsWidgets);
      expect(find.text('晚到字幕'), findsNothing);
      expect(find.text('内嵌字幕'), findsNothing);
      await subtitles.selectEmbedded('1');
      await tester.pump();
      expect(find.text('晚到字幕'), findsNothing);
      expect(find.text('合成字幕'), findsNothing);
      engine.captions.add('新轨道');
      await tester.pump();
      expect(find.text('新轨道'), findsWidgets);
    });

    testWidgets('调整字号、描边和底距后，弹幕避让跟随字幕位置', (tester) async {
      final (_, clock, subtitles) = await _mount(tester);
      await subtitles.loadText(_srt);
      clock.update(position: const Duration(seconds: 1));
      subtitles.setStyle(fontSize: 18, stroke: 0, bottom: .05);
      await tester.pump();
      final cue = find.text('合成字幕');
      expect(cue, findsOneWidget);
      final bottom = tester.getBottomLeft(cue).dy;
      final reserved = subtitles.avoidBottomFraction.value;
      subtitles.setStyle(fontSize: 30, stroke: 3, bottom: .35);
      await tester.pump();
      expect(tester.getBottomLeft(cue.first).dy, lessThan(bottom));
      expect(tester.widget<Text>(cue.last).style?.fontSize, 30);
      expect(cue, findsNWidgets(2));
      expect(subtitles.avoidBottomFraction.value, greaterThan(reserved));
    });

    testWidgets('同集换源沿用外挂、偏移和样式，旧画面移除后仍可显示', (tester) async {
      final (_, _, old) = await _mount(tester);
      await old.loadText(_srt);
      await old.setOffsetMs(-123);
      old.setStyle(fontSize: 31, stroke: 0);
      final (engine, clock, subtitles) = await _mount(tester);
      await subtitles.restoreFrom(old);
      expect(subtitles.hasExternalTrack, isTrue);
      expect(engine.selections, [null]);
      expect(subtitles.offsetMs, -123);
      clock.update(position: const Duration(milliseconds: 876));
      await tester.pump();
      expect(find.text('合成字幕'), findsNothing);
      clock.update(position: const Duration(milliseconds: 877));
      await tester.pump();
      expect(tester.widget<Text>(find.text('合成字幕')).style?.fontSize, 31);
    });

    testWidgets('换内核保留外挂和用户关闭的选择，避免离线字幕再次打开', (tester) async {
      final (_, _, old) = await _mount(tester);
      await old.loadText(_srt);
      await old.selectEmbedded(null);
      final (engine, clock, subtitles) = await _mount(tester);
      await subtitles.restoreFrom(old);
      expect(subtitles.hasExternalTrack, isTrue);
      expect(engine.selections, [null]);
      engine.captions.add('新源默认内嵌');
      clock.update(position: const Duration(seconds: 1));
      await tester.pump();
      expect(find.text('合成字幕'), findsNothing);
      expect(find.text('新源默认内嵌'), findsNothing);
    });

    testWidgets('内嵌轨编号不跨源复用，只继承偏移', (tester) async {
      final (_, _, old) = await _mount(tester);
      await old.selectEmbedded('1');
      await old.setOffsetMs(45);
      final (engine, _, subtitles) = await _mount(tester);
      await subtitles.restoreFrom(old);
      expect(subtitles.hasExternalTrack, isFalse);
      expect(engine.delay, const Duration(milliseconds: 45));
      expect(engine.selections, isEmpty);
    });
  });
}
