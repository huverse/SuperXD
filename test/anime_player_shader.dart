import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_shader_assets.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

class _ShaderEngine extends Fake implements CinemaEngine, CinemaEngineExtras {
  _ShaderEngine({this.kind = CinemaEngineKind.mpv, this.reject = false});

  @override
  final CinemaEngineKind kind;
  final bool reject;
  final calls = <List<String>>[];

  @override
  CinemaEngineCapabilities get capabilities => const CinemaEngineCapabilities(shaders: true);

  @override
  Future<void> setShaders(List<String> paths) async {
    calls.add(paths);
    if (reject && paths.isNotEmpty) throw const CinemaEngineException('模拟挂载失败');
  }
}

void registerShaderTests() {
  group('Anime4K', () {
    late List<String> logs;
    setUp(() {
      final original = campusLog;
      logs = [];
      campusLog = logs.add;
      addTearDown(() => campusLog = original);
    });

    test('十份 MIT 着色器及许可均已随包分发', () async {
      const base = 'assets/shaders/anime4k/';
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final files = manifest.listAssets().where((s) => s.startsWith(base) && s.endsWith('.glsl'));
      expect(files, hasLength(10));
      expect(await rootBundle.loadString('${base}LICENSE'), contains('Copyright (c) 2019 bloc97'));
      expect(await rootBundle.loadString('assets/third_party_notices.txt'), contains('Anime4K'));
      for (final file in files) {
        expect(await rootBundle.loadString(file), contains('//!HOOK MAIN'));
      }
      for (final preset in AnimeShaderPreset.values) {
        for (final file in preset.files) {
          expect(files, contains('$base$file'));
        }
      }
    });

    test('四档顺序明确，挂载路径保持预设顺序，关闭直接清空', () async {
      final engine = _ShaderEngine();
      final assets = AnimeShaderAssets(load: (preset) async {
        expect(preset, isNot(AnimeShaderPreset.off));
        return preset.files;
      });
      expect(AnimeShaderPreset.values.map((p) => p.label), ['关闭', '仅锐化', '效率', '质量']);
      for (final preset in AnimeShaderPreset.values) {
        expect(await assets.apply(engine, preset), isTrue);
      }
      expect(engine.calls, [
        <String>[],
        ['Anime4K_Restore_CNN_S.glsl'],
        ['Anime4K_Clamp_Highlights.glsl', 'Anime4K_Restore_CNN_M.glsl'],
        ['Anime4K_Clamp_Highlights.glsl', 'Anime4K_Restore_CNN_VL.glsl'],
      ]);
    });

    test('系统内核不会解包或尝试挂载', () async {
      final engine = _ShaderEngine(kind: CinemaEngineKind.system);
      const assets = AnimeShaderAssets();
      expect(await assets.apply(engine, AnimeShaderPreset.sharpen), isFalse);
      expect(await assets.apply(engine, AnimeShaderPreset.off), isTrue);
      expect(engine.calls, isEmpty);
      expect(logs, isEmpty);
    });

    test('鸿蒙即使注入支持着色器的 mpv 也不挂载', () async {
      final original = debugCampusOsOverride;
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = original);
      final engine = _ShaderEngine();
      expect(await const AnimeShaderAssets().apply(engine, AnimeShaderPreset.quality), isFalse);
      expect(engine.calls, isEmpty);
      expect(logs, isEmpty);
    });

    test('挂载失败清空并报告失败，不记录文件路径', () async {
      final engine = _ShaderEngine(reject: true);
      final assets = AnimeShaderAssets(load: (_) async => ['/private/example.glsl']);
      expect(await assets.apply(engine, AnimeShaderPreset.efficiency), isFalse);
      expect(engine.calls, [
        ['/private/example.glsl'],
        <String>[],
      ]);
      expect(logs.single, isNot(contains('/private/example.glsl')));
    });

    test('解包异常也撤下旧预设', () async {
      final engine = _ShaderEngine();
      final assets = AnimeShaderAssets(load: (_) async => throw StateError('解包失败'));
      expect(await assets.apply(engine, AnimeShaderPreset.quality), isFalse);
      expect(engine.calls.single, isEmpty);
      expect(logs.single, contains('errorType=StateError'));
    });
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  registerShaderTests();
}
