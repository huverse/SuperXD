import 'dart:isolate';

import 'package:media_kit/media_kit.dart' show Media;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

// [人工决策-2026-12-23 19:05:06] 只在支持 mpv 的设备启用 MIT Anime4K。
// 随包的是 Restore 网络，不改变视频尺寸。先记高光再恢复细节，限制锐化后的亮边。
// 选片元着色器，避免把计算着色器支持当成移动设备的前提。
enum AnimeShaderPreset {
  off('关闭', []),
  sharpen('仅锐化', ['Anime4K_Restore_CNN_S.glsl']),
  efficiency('效率', ['Anime4K_Clamp_Highlights.glsl', 'Anime4K_Restore_CNN_M.glsl']),
  quality('质量', ['Anime4K_Clamp_Highlights.glsl', 'Anime4K_Restore_CNN_VL.glsl']);

  const AnimeShaderPreset(this.label, this.files);
  final String label;
  final List<String> files;
}

class AnimeShaderAssets {
  const AnimeShaderAssets({this.load = _paths});

  final Future<List<String>> Function(AnimeShaderPreset preset) load;

  // libmpv 需要文件路径。复用 media_kit 的安卓解包、iOS 包内定位，不在绘制线程同步读写文件。
  // 只保留成功的路径，进程内重选或换集不重复解包。
  static final _resolved = <AnimeShaderPreset, List<String>>{};

  static Future<List<String>> _paths(AnimeShaderPreset preset) async {
    if (_resolved[preset] case final cached?) return cached;
    final paths = await Isolate.run(
      () => [for (final file in preset.files) Media.normalizeURI('asset:///assets/shaders/anime4k/$file')],
    );
    return _resolved[preset] = paths;
  }

  /// 成功才切换选中项，失败时清除旧预设，让调用方恢复关闭状态并提示。
  Future<bool> apply(CinemaEngine engine, AnimeShaderPreset preset) async {
    final off = preset == AnimeShaderPreset.off;
    if (!cinemaSupportsMpv || engine.kind != CinemaEngineKind.mpv || !engine.capabilities.shaders) return off;
    try {
      final paths = off ? const <String>[] : await load(preset);
      if (!off && paths.isEmpty) throw StateError('Anime4K 资源不可用');
      await engine.setShaders(paths);
      return true;
    } catch (error, stack) {
      campusLog('[AnimeShader] action=apply preset=${preset.name} errorType=${error.runtimeType}\n$stack');
      if (!off) {
        try {
          await engine.setShaders(const []);
        } catch (error, stack) {
          campusLog('[AnimeShader] action=clear errorType=${error.runtimeType}\n$stack');
        }
      }
      return false;
    }
  }
}
