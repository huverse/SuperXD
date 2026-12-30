import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_options.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_shader_assets.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

void main() => registerOptionsTests();

class _OptionsEngine extends Fake implements CinemaMpvEngine {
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
  CinemaEngineState get state => const CinemaEngineState(
    width: 1920,
    height: 1080,
    duration: Duration(minutes: 24),
    position: Duration(seconds: 30),
    buffer: Duration(milliseconds: 32500),
  );
  @override
  int? get inputRate => kind == CinemaEngineKind.mpv ? 1536 : null;
  @override
  String get currentUri => 'https://media.example.org/file?key=secret';
  @override
  Future<String> describe() async =>
      'engine=mpv hwdec=mediacodec-copy title=示例番剧 source=示例番源 path=/private/local.mp4 Authorization=token Cookie=session url=$currentUri';
  final video = <String?>[];
  final audio = <String>[];
  final captures = <Uint8List>[];
  final saves = <Uint8List>[];
  final engines = <CinemaEngineKind>[];
  final timers = <Duration?>[];
  final presets = <AnimeShaderPreset>[];
  int external = 0, reads = 0;
  Completer<List<CinemaTrack>>? reading;
  Completer<void>? selecting, capturing;

  @override
  Future<List<CinemaTrack>> videoTracks() async {
    reads++;
    if (reading case final pending?) return pending.future;
    return [
      CinemaTrack(id: 'high', label: '1080p', selected: video.lastOrNull == 'high'),
      CinemaTrack(id: 'low', label: '480p', selected: video.lastOrNull == 'low'),
    ];
  }
  @override
  Future<List<CinemaTrack>> audioTracks() async => [
    CinemaTrack(id: 'a', label: '音轨甲', selected: audio.lastOrNull != 'b'),
    CinemaTrack(id: 'b', label: '音轨乙', selected: audio.lastOrNull == 'b'),
  ];
  @override
  Future<void> selectVideoTrack(String? id) async {
    if (selecting case final pending?) return pending.future;
    video.add(id);
  }
  @override
  Future<void> selectAudioTrack(String id) async => audio.add(id);
  @override
  Future<Uint8List?> capturePng() async {
    await capturing?.future;
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    captures.add(bytes);
    return bytes;
  }
}

Future<_OptionsEngine> _open(
  WidgetTester tester, {
  CinemaEngineKind kind = CinemaEngineKind.mpv,
  Future<bool>? shaderResult,
  _OptionsEngine? player,
  bool Function()? isCurrent,
  Future<bool> Function(bool)? onAutoNext,
  ValueNotifier<AnimeShaderPreset>? activePreset,
  DateTime? sleepUntil,
  VoidCallback? onSleepAtEnd,
  ({String stage, String host, int? status})? Function()? lastRequest,
}) async {
  final engine = player ?? _OptionsEngine(kind);
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAnimePlayerOptions(
              context,
              player: engine,
              preset: AnimeShaderPreset.off,
              activePreset: activePreset,
              sleepUntil: sleepUntil,
              onSleepAtEnd: onSleepAtEnd,
              isCurrent: isCurrent,
              autoNext: false,
              onAutoNext: onAutoNext,
              sourceNumber: 1,
              lastRequest: lastRequest,
              onSleep: engine.timers.add,
              onEngine: engine.engines.add,
              onPreset: (preset) async {
                engine.presets.add(preset);
                final ok = await shaderResult ?? true;
                if (ok) activePreset?.value = preset;
                return ok;
              },
              onExternal: () async {
                engine.external++;
              },
              savePng: (bytes) async {
                engine.saves.add(bytes);
                return true;
              },
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  if (engine.reading == null) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }
  return engine;
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pump();
}

CampusGlassChip _chip(WidgetTester tester, String label) =>
    tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, label));

bool _selected(WidgetTester tester, String label) => _chip(tester, label).selected;

void registerOptionsTests() {
  group('动漫播放设置', () {
    testWidgets('网关诊断展示最近的阶段、真实上游状态和主机，过滤伪造的地址与响应正文', (tester) async {
      var current = (stage: '分片', host: 'cdn.example.test', status: 403);
      final engine = await _open(tester, lastRequest: () => current);
      expect(find.text('分片'), findsOneWidget);
      expect(find.text('cdn.example.test'), findsOneWidget);
      expect(find.text('403'), findsOneWidget);
      expect(AnimePlayerDiagnostics.failure(current), contains('分片 · cdn.example.test · HTTP 403'));
      current = (stage: 'auth=demo', host: engine.currentUri, status: 999);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('403'), findsNothing);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('auth='), findsNothing);
      expect(AnimePlayerDiagnostics.capture(engine, request: current).text, isNot(contains('999')));
    });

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
      await _press(tester, '质量');
      expect(_chip(tester, '效率').onSelected, isNull);
      await _press(tester, '效率');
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

    testWidgets('T18 鸿蒙隐藏 mpv 和 Anime4K，不展示缺失的功能与指标', (tester) async {
      final original = debugCampusOsOverride;
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = original);
      await _open(tester, kind: CinemaEngineKind.system);
      expect(find.textContaining('mpv'), findsNothing);
      expect(find.text('Anime4K'), findsNothing);
      expect(find.text('1920 × 1080'), findsOneWidget);
      expect(find.textContaining('片长'), findsNothing);
      for (final label in ['下载速率', '硬解', '投屏 / 外播', '一起看', '画面镜像', '播完本集', '自动播放下一集']) {
        expect(find.text(label), findsNothing);
      }
    });

    testWidgets('T16 复制诊断只输出番源序号、内核与测量值，屏蔽地址、域名、配置、请求头、番名和路径', (tester) async {
      final engine = await _open(tester);
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map<Object?, Object?>)['text'] as String;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await _tap(tester, '复制诊断');
      expect(copied, '番源 1\n分辨率 1920 × 1080\n内核 mpv\n硬解 是\n缓冲 2.5 秒\n下载速率 1.5 KiB/s');
      expect(find.text('已复制诊断'), findsOneWidget);
      expect(AnimePlayerDiagnostics.hardwareDecoding('engine=mpv hwdec=mediacodec.host.example'), isNull);
      expect(AnimePlayerDiagnostics.hardwareDecoding('engine=mpv hwdec=no'), isFalse);
      expect(AnimePlayerDiagnostics.capture(engine).text, isNot(contains('番源')));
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

    testWidgets('设置先播控和清晰度再内核与诊断，倍速比例使用独立入口', (tester) async {
      await _open(tester, onAutoNext: (_) async => true);
      double top(String label) => tester.getTopLeft(find.text(label)).dy;
      const order = ['自动播放下一集', '定时关闭', '清晰度', '播放内核', 'Anime4K', '外部播放', '视频信息'];
      for (var i = 1; i < order.length; i++) {
        expect(top(order[i]), greaterThan(top(order[i - 1])));
      }
      expect(find.text('倍速'), findsNothing);
      expect(find.text('画面比例'), findsNothing);
    });

    testWidgets('轨道读取超时可手动回读，迟到结果不替换新轨道', (tester) async {
      final stale = Completer<List<CinemaTrack>>();
      final player = _OptionsEngine(CinemaEngineKind.mpv)..reading = stale;
      await _open(tester, player: player);
      expect(_chip(tester, '音轨乙').onSelected, isNotNull);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(player.reads, 1);
      player.reading = null;
      await _tap(tester, '重新读取');
      expect(player.reads, 2);
      stale.complete(const []);
      await tester.pumpAndSettle();
      expect(find.text('480p'), findsOneWidget);
    });

    testWidgets('选择画质期间只禁用画质，超时后按内核回读恢复选中态', (tester) async {
      final player = await _open(tester);
      final stale = player.selecting = Completer<void>();
      await _press(tester, '480p');
      expect(_chip(tester, '480p').onSelected, isNull);
      expect(_chip(tester, '1080p').onSelected, isNull);
      await _press(tester, '音轨乙');
      expect(player.audio, ['b']);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(player.reads, 2);
      expect(_selected(tester, '自动'), isTrue);
      expect(_chip(tester, '480p').onSelected, isNotNull);
      player.selecting = null;
      await _tap(tester, '1080p');
      stale.complete();
      await tester.pumpAndSettle();
      expect(player.video, ['high']);
      expect(_selected(tester, '1080p'), isTrue);
      expect(player.reads, 3);
    });

    testWidgets('截图超时不冻结连播开关，迟到截图不弹出预览', (tester) async {
      final saved = Completer<bool>();
      final player = await _open(tester, onAutoNext: (_) => saved.future);
      final stale = player.capturing = Completer<void>();
      await _press(tester, '截图');
      expect(_chip(tester, '截图').onSelected, isNull);
      await _press(tester, '自动播放下一集');
      expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
      saved.complete(true);
      await tester.pump();
      final tile = find.widgetWithText(CampusSwitchTile, '自动播放下一集');
      expect(tester.widget<CampusSwitchTile>(tile).value, isTrue);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(_chip(tester, '截图').onSelected, isNotNull);
      stale.complete();
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('自定义定时在旧会话失效后不向新会话提交', (tester) async {
      var current = true;
      final player = await _open(tester, isCurrent: () => current);
      await _tap(tester, '自定义分钟');
      await tester.enterText(find.byType(TextField), '12');
      current = false;
      await _tap(tester, '开始定时');
      expect(player.timers, isEmpty);
      await _tap(tester, '取消');
      expect(player.timers, isEmpty);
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

    testWidgets('播完本集走独立动作，收起设置弹层', (tester) async {
      var selected = 0;
      final engine = await _open(tester, onSleepAtEnd: () => selected++);
      await _tap(tester, '播完本集');
      expect(engine.timers, isEmpty);
      expect(selected, 1);
      expect(find.text('定时关闭'), findsNothing);
    });

    testWidgets('自定义分钟拒绝无效时长，不会误关设置弹层', (tester) async {
      final engine = await _open(tester);
      await _tap(tester, '自定义分钟');
      await tester.enterText(find.byType(TextField), '0');
      await _tap(tester, '开始定时');
      expect(find.text('输入 1 到 1440 分钟'), findsOneWidget);
      expect(engine.timers, isEmpty);
      await tester.enterText(find.byType(TextField), '23');
      await _tap(tester, '开始定时');
      expect(engine.timers.single, const Duration(minutes: 23));
      expect(find.text('定时关闭'), findsNothing);
    });

    testWidgets('窄抽屉改定时与内核不退出页面，连播写入失败保留原值', (tester) async {
      final engine = _OptionsEngine(CinemaEngineKind.mpv);
      var saved = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
              child: SizedBox(
                width: 320,
                height: 360,
                child: AnimePlayerOptionsPanel(
                  player: engine,
                  preset: AnimeShaderPreset.off,
                  onPreset: (_) async => true,
                  onEngine: engine.engines.add,
                  onSleep: engine.timers.add,
                  sleepUntil: null,
                  autoNext: false,
                  onAutoNext: (_) async => saved,
                  filterHlsAds: false,
                  onFilterHlsAds: (_) async => saved,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, '15 分钟');
      expect(engine.timers.single, const Duration(minutes: 15));
      await _tap(tester, CinemaEngineKind.system.label);
      expect(engine.engines.single, CinemaEngineKind.system);
      await _tap(tester, '自动播放下一集');
      final autoNext = find.widgetWithText(CampusSwitchTile, '自动播放下一集');
      expect(tester.widget<CampusSwitchTile>(autoNext).value, isFalse);
      saved = true;
      await _tap(tester, '自动播放下一集');
      expect(tester.widget<CampusSwitchTile>(autoNext).value, isTrue);
      await _tap(tester, '过滤 HLS 插播广告');
      final filter = find.widgetWithText(CampusSwitchTile, '过滤 HLS 插播广告');
      expect(tester.widget<CampusSwitchTile>(filter).value, isTrue);
      expect(find.text('下次载入时生效'), findsOneWidget);
      expect(find.byType(AnimePlayerOptionsPanel), findsOneWidget);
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
