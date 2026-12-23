import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_options.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_shader_assets.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

class _OptionsEngine extends Fake implements CinemaEngine, CinemaEngineExtras {
  _OptionsEngine(this.kind);
  @override
  final CinemaEngineKind kind;
  @override
  CinemaEngineCapabilities get capabilities => CinemaEngineCapabilities(
    audioTracks: true,
    videoTracks: true,
    capture: kind == CinemaEngineKind.mpv,
    shaders: kind == CinemaEngineKind.mpv,
  );
  @override
  CinemaEngineState get state => const CinemaEngineState(width: 1920, height: 1080, duration: Duration(minutes: 24));
  final video = <String?>[];
  final audio = <String>[];
  final captures = <Uint8List>[];
  final saves = <Uint8List>[];
  final engines = <CinemaEngineKind>[];
  final timers = <Duration?>[];
  final presets = <AnimeShaderPreset>[];
  int external = 0;

  @override
  Future<List<CinemaTrack>> videoTracks() async => [
    CinemaTrack(id: 'high', label: '1080p', selected: video.lastOrNull == 'high'),
    CinemaTrack(id: 'low', label: '480p', selected: video.lastOrNull == 'low'),
  ];
  @override
  Future<List<CinemaTrack>> audioTracks() async => [
    CinemaTrack(id: 'a', label: '音轨甲', selected: audio.lastOrNull != 'b'),
    CinemaTrack(id: 'b', label: '音轨乙', selected: audio.lastOrNull == 'b'),
  ];
  @override
  Future<void> selectVideoTrack(String? id) async => video.add(id);
  @override
  Future<void> selectAudioTrack(String id) async => audio.add(id);
  @override
  Future<Uint8List?> capturePng() async {
    final bytes = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
    captures.add(bytes);
    return bytes;
  }
}

Future<_OptionsEngine> _open(
  WidgetTester tester, {
  CinemaEngineKind kind = CinemaEngineKind.mpv,
  Future<bool>? shaderResult,
  ValueNotifier<AnimeShaderPreset>? activePreset,
  DateTime? sleepUntil,
}) async {
  final engine = _OptionsEngine(kind);
  await tester.pumpWidget(MaterialApp(
    theme: campusTheme(),
    home: Scaffold(
      body: Builder(builder: (context) => TextButton(
        onPressed: () => showAnimePlayerOptions(
          context,
          player: engine,
          preset: AnimeShaderPreset.off,
          activePreset: activePreset,
          sleepUntil: sleepUntil,
          onSleep: engine.timers.add,
          onEngine: engine.engines.add,
          onPreset: (preset) async {
            engine.presets.add(preset);
            final ok = await shaderResult ?? true;
            if (ok) activePreset?.value = preset;
            return ok;
          },
          onExternal: () async { engine.external++; },
          savePng: (bytes) async {
            engine.saves.add(bytes);
            return true;
          },
        ),
        child: const Text('打开'),
      )),
    ),
  ));
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
  return engine;
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

bool _selected(WidgetTester tester, String label) =>
    tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, label)).selected;

void registerOptionsTests() {
  group('动漫播放设置', () {
    testWidgets('mpv 有四档，切档和关闭交给同一回调', (tester) async {
      final engine = await _open(tester);
      for (final preset in AnimeShaderPreset.values) {
        expect(find.text(preset.label), findsOneWidget);
      }
      await _tap(tester, '仅锐化');
      expect(_selected(tester, '仅锐化'), isTrue);
      await _tap(tester, '关闭');
      expect(_selected(tester, '关闭'), isTrue);
      expect(engine.presets, [AnimeShaderPreset.sharpen, AnimeShaderPreset.off]);
    });

    testWidgets('预设挂载时禁用重复选择，失败选回关闭', (tester) async {
      final pending = Completer<bool>();
      final engine = await _open(tester, shaderResult: pending.future);
      await tester.tap(find.text('质量'));
      await tester.pump();
      await tester.tap(find.text('效率'));
      pending.complete(false);
      await tester.pumpAndSettle();
      expect(engine.presets, [AnimeShaderPreset.quality]);
      expect(_selected(tester, '关闭'), isTrue);
    });

    testWidgets('挂载成功后异步编译失败，未收起的面板跟随实际预设回退', (tester) async {
      final active = ValueNotifier(AnimeShaderPreset.sharpen);
      addTearDown(active.dispose);
      final engine = await _open(tester, activePreset: active);
      expect(_selected(tester, '仅锐化'), isTrue);
      await _tap(tester, '质量');
      expect(_selected(tester, '质量'), isTrue);
      active.value = AnimeShaderPreset.off;
      await tester.pumpAndSettle();
      expect(_selected(tester, '质量'), isFalse);
      expect(_selected(tester, '关闭'), isTrue);
      expect(engine.presets, [AnimeShaderPreset.quality]);
    });

    testWidgets('非 mpv 通过提示切换内核且收起设置面板', (tester) async {
      final engine = await _open(tester, kind: CinemaEngineKind.system);
      expect(find.text('质量'), findsNothing);
      expect(find.text('截图'), findsNothing);
      await _tap(tester, '切至 mpv 启用超分');
      expect(engine.engines, [CinemaEngineKind.mpv]);
      expect(find.text('播放内核'), findsNothing);
    });

    testWidgets('鸿蒙隐藏 mpv 和 Anime4K，仍展示视频详情', (tester) async {
      final original = debugCampusOsOverride;
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = original);
      await _open(tester, kind: CinemaEngineKind.system);
      expect(find.textContaining('mpv'), findsNothing);
      expect(find.text('Anime4K'), findsNothing);
      expect(find.text('1920 × 1080'), findsOneWidget);
      expect(find.text('片长 24:00'), findsOneWidget);
    });

    testWidgets('切换画质与音轨使用内核轨道编号，可改回自动', (tester) async {
      final engine = await _open(tester);
      await _tap(tester, '480p');
      expect(_selected(tester, '480p'), isTrue);
      await _tap(tester, '自动');
      await _tap(tester, '音轨乙');
      expect(engine.audio, ['b']);
      expect(engine.video, ['low', null]);
      expect(_selected(tester, '音轨乙'), isTrue);
    });

    testWidgets('定时关闭按选定分钟交付，面板收起', (tester) async {
      final engine = await _open(tester);
      await _tap(tester, '30 分钟');
      expect(engine.timers.single, const Duration(minutes: 30));
      expect(find.text('定时关闭'), findsNothing);
    });

    testWidgets('已定时可取消', (tester) async {
      final engine = await _open(tester, sleepUntil: DateTime.now().toUtc().add(const Duration(minutes: 1)));
      await _tap(tester, '取消定时');
      expect(engine.timers.single, isNull);
    });

    testWidgets('外部播放仅在点击后调用', (tester) async {
      final engine = await _open(tester);
      expect(engine.external, 0);
      await _tap(tester, '外部播放');
      expect(engine.external, 1);
    });

    testWidgets('截图确认前仅预览，保存只导出该帧一次', (tester) async {
      final engine = await _open(tester);
      await _tap(tester, '截图');
      expect(find.byType(Image), findsOneWidget);
      expect(engine.saves, isEmpty);
      await _tap(tester, '保存截图');
      final saved = tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, '已保存'));
      expect(saved.selected, isTrue);
      expect(saved.onSelected, isNull);
      expect(engine.saves.single, same(engine.captures.single));
      await _tap(tester, '返回设置');
      expect(find.byType(Image), findsNothing);
    });
  });
}
