import 'dart:math' as math;
import 'dart:typed_data';

// 扫码取景的亮度统计与曝光调节（纯 Dart）：qr_camera.dart 每解一帧前调一次，人工决策见 qr_camera.dart 文件头。

// 一帧的亮度：整帧均值用来判断环境暗不暗；取景框那一块的亮端与过曝比例用来判断码有没有被曝成一片白。
class QrLight {
  const QrLight({required this.mean, required this.focusBright, required this.focusClipped});
  // 整帧平均亮度（0–255）。
  final double mean;
  // 框内亮度的第 98 百分位：框里有没有发亮的东西（屏幕上的码、被灯照着的贴纸）。
  final int focusBright;
  // 框内亮到 250 以上（已经曝成白）的像素比例。
  final double focusClipped;
}

// 稀疏取样：整帧约 64×36 个点、框内约 96×96 个点，一帧不到一毫秒，在主线程算。
// bytes 是帧的第一个平面：安卓 YUV420 是亮度平面（pixelStride 1），iOS 是交错的 BGRA（pixelStride 4，按 BT.601 近似算亮度）。
// focus 是取景框边长占画面短边的比例，框在画面正中。
QrLight measureQrLight(Uint8List bytes, {required int width, required int height, required int rowStride, required int pixelStride, required double focus}) {
  final bgra = pixelStride == 4;
  // 帧来自相机插件：行尾可能没有补齐，越界的点按黑算。
  int luma(int x, int y) {
    final index = y * rowStride + x * pixelStride;
    if (index + (bgra ? 2 : 0) >= bytes.length) return 0;
    return bgra ? (bytes[index] * 29 + bytes[index + 1] * 150 + bytes[index + 2] * 77) >> 8 : bytes[index];
  }

  final frameStep = math.max(1, math.max(width, height) ~/ 64);
  var sum = 0, count = 0;
  for (var y = frameStep ~/ 2; y < height; y += frameStep) {
    for (var x = frameStep ~/ 2; x < width; x += frameStep) {
      sum += luma(x, y);
      count++;
    }
  }
  final side = (math.min(width, height) * focus.clamp(.1, 1)).round();
  final left = (width - side) ~/ 2, top = (height - side) ~/ 2;
  final focusStep = math.max(1, side ~/ 96);
  final histogram = Int32List(256);
  var samples = 0;
  for (var y = top + focusStep ~/ 2; y < top + side; y += focusStep) {
    for (var x = left + focusStep ~/ 2; x < left + side; x += focusStep) {
      histogram[luma(x, y)]++;
      samples++;
    }
  }
  var clipped = 0;
  for (var value = 250; value < 256; value++) {
    clipped += histogram[value];
  }
  // 从亮端往下数，数满 2% 的样本停下，就是第 98 百分位。
  final tail = samples * .02;
  var bright = 255, seen = 0;
  while (bright > 0 && seen + histogram[bright] <= tail) {
    seen += histogram[bright];
    bright--;
  }
  return QrLight(mean: count == 0 ? 0 : sum / count, focusBright: bright, focusClipped: samples == 0 ? 0 : clipped / samples);
}

// 曝光调节与环境暗不暗（人工决策见 qr_camera.dart 文件头）：
// 相机默认按整帧测光，夜里大片黑背景会把曝光拉高，框里发亮的码就曝成一片白。框内过曝超过 5% 就把曝光补偿压低一档（超过 20% 压两档），
// 压低过的、框里亮端回到 170 以下时调回一档，回到 0 为止；每次调完等 600ms 让相机收敛再看。
// 只往下压、不往上调：11-29 离线评测（tool/qr_night_sim.py，按相机成像合成夜里的帧，同一个识别引擎，每种 200 帧）里暗处贴纸调高一档
// 认出率不变（76.5% 对 77%），夜里曝光时间已到上限，调高只加增益和噪点；夜里屏幕码压两档从 70% 到 96%，压三档一样。
// 范围是这台相机支持的与 [-3, 0] 档的交集，相机不支持曝光补偿时不调。
// 环境暗：有照度时（安卓的环境光传感器、iOS 每帧的曝光参数）最近 4 次平均不到 45 勒克斯算暗（同 ZXing 安卓版的 TOO_DARK_LUX），
// 到 100 以上才算不暗；没有照度时按整帧平均亮度，低于 60 算暗、高于 80 才算不暗。画面亮度只是兜底：相机会加增益把暗处拉亮，
// 同一份离线评测里 3–20 勒克斯的走廊 200 帧只有 8 帧整帧平均亮度低于 60，而这些地方开灯认出率从 76.5% 到 83.5%。
// 框里有自己发光的东西时不算暗（对着屏幕扫，开手电筒只会反光）：按框里过曝超过 5% 或已经为它压低过曝光认，不按亮度认——
// 暗处相机会把白底贴纸也拉到 200 以上，按亮度认就把最该提示的贴纸压掉了。手电筒开着时不判断，保持开灯前的结论，关灯后重新数。
class QrExposure {
  QrExposure({required double min, required double max, required this.step, required DateTime start})
    : _lowest = math.min(0, math.max(min, -3)),
      _highest = 0,
      _holdUntil = start.add(_warmUp);

  // 相机刚开时曝光还在收敛，这段时间的帧不看。
  static const _warmUp = Duration(milliseconds: 800);
  static const _settle = Duration(milliseconds: 600);

  double _lowest, _highest;
  // 相机的曝光补偿步长（EV）；0 表示可取任意值（iOS）。
  final double step;
  double offset = 0;
  bool dark = false;
  DateTime _holdUntil;
  // 最近几次的照度或整帧亮度（看 _byLux），换了来源从头数。
  final _samples = <double>[];
  bool _byLux = false;

  // 看一帧：返回要改成的曝光补偿，不用改时返回空；dark 跟着更新。lux 是环境照度，拿不到时为空。
  double? observe(QrLight light, DateTime now, {required bool torch, double? lux}) {
    if (now.isBefore(_holdUntil)) return null;
    if (torch) {
      _samples.clear();
    } else {
      if ((lux != null) != _byLux) {
        _samples.clear();
        _byLux = lux != null;
      }
      _samples.add(lux ?? light.mean);
      if (_samples.length > 4) _samples.removeAt(0);
      final lit = light.focusClipped >= .05 || offset < 0;
      final (enter, leave) = _byLux ? (45.0, 100.0) : (60.0, 80.0);
      if (_samples.length == 4) {
        final average = _samples.reduce((sum, sample) => sum + sample) / 4;
        if (!dark && average < enter && !lit) {
          dark = true;
        } else if (dark && (average > leave || lit)) {
          dark = false;
        }
      }
    }
    final change = switch (light) {
      QrLight(focusClipped: >= .2) => -2.0,
      QrLight(focusClipped: >= .05) => -1.0,
      // 压低过的往回调：亮端低于 170 时调亮一档不会再过曝（一档约亮 1.37 倍），换去扫别的码时回到正常曝光。
      QrLight(focusBright: < 170) when offset < 0 => 1.0,
      _ => 0.0,
    };
    if (change == 0) return null;
    final raw = (offset + change).clamp(_lowest, _highest);
    final target = step > 0 ? ((raw / step).round() * step).clamp(_lowest, _highest) : raw;
    if ((target - offset).abs() < 1e-6) return null;
    offset = target;
    _holdUntil = now.add(_settle);
    // 曝光变了，之前的整帧亮度不再作数（照度与曝光补偿无关，留着）。
    if (!_byLux) _samples.clear();
    return target;
  }

  // 相机拒绝改曝光补偿时停在当前值，不再调。
  void stopAdjusting() => _lowest = _highest = offset;
}

// iOS 每一帧带的光圈、快门时间与感光度算出的环境照度（勒克斯）：EV100 = log2(N²/t) − log2(ISO/100)，照度约 2.5 × 2^EV100（入射式测光的常用标定）。
// 曝光补偿压低了几档，相机就按亮几档的场景定的参数，算出来要按 offset 折回去。
double qrSceneLux({required double aperture, required int exposureNanoseconds, required double iso, required double offset}) {
  final ev100 = math.log(aperture * aperture / (exposureNanoseconds / 1e9)) / math.ln2 - math.log(iso / 100) / math.ln2;
  return 2.5 * math.pow(2, ev100 + offset);
}
