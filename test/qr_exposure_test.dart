import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/page/qr_exposure.dart';

void main() {
  final start = DateTime.utc(2026, 11, 30);
  DateTime at(int ms) => start.add(Duration(milliseconds: ms));
  QrExposure controller() => QrExposure(min: -3, max: 0, step: .5, start: start);

  test('偏心目标亮度独立于黑背景，裁切后仍统计目标；灰度和 BGRA 一致', () {
    for (final stride in [1, 4]) {
      const width = 200, height = 100;
      final row = width * stride + 8;
      final bytes = Uint8List(row * height)..fillRange(0, row * height, 10);
      for (var y = 30; y < 50; y++) {
        for (var x = 135; x < 155; x++) {
          for (var c = 0; c < stride; c++) { bytes[y * row + x * stride + c] = 255; }
        }
      }
      QrLight measure(Rect? target) => measureQrLight(bytes, width: width, height: height, rowStride: row, pixelStride: stride, focus: .5, target: target);
      final wide = measure(null), local = measure(const Rect.fromLTWH(.675, .3, .1, .2));
      expect(wide.focusClipped, 0);
      expect(local.focusClipped, 1);
      expect(local.focusDark, 255);
      expect(local.mean, lessThan(20));
      expect(controller().observe(local, at(900), torch: false), -.5);
    }
  });

  test('小亮屏占中央框不到百分之五，局部高光仍可先温和压暗；零星亮点不触发', () {
    final bytes = Uint8List(600 * 600)..fillRange(0, 600 * 600, 10);
    for (var y = 270; y < 330; y++) {
      bytes.fillRange(y * 600 + 270, y * 600 + 330, 255);
    }
    QrLight measure() => measureQrLight(bytes, width: 600, height: 600, rowStride: 600, pixelStride: 1, focus: 1);
    final light = measure();
    expect(light.focusClipped, lessThan(.05));
    expect(light.localClipped, greaterThanOrEqualTo(.2));
    final exposure = controller();
    expect(exposure.observe(light, at(900), torch: false), -.5);
    for (var y = 270; y < 330; y++) {
      bytes.fillRange(y * 600 + 270, y * 600 + 330, 240);
    }
    expect(exposure.observe(measure(), at(1600), torch: false), isNull);
    expect(exposure.observe(measure(), at(2400), torch: false), isNull, reason: '小屏已不再过曝，不能被黑背景拉回原曝光而振荡');
    bytes.fillRange(0, bytes.length, 10);
    bytes[300 * 600 + 300] = 255;
    expect(controller().observe(measure(), at(900), torch: false), isNull);
  });

  test('码的白底饱和但黑白对比清楚时不继续压黑；黑格也发白才压暗', () {
    final exposure = controller();
    const sharp = QrLight(mean: 30, focusBright: 255, focusClipped: .6, focusDark: 30, targeted: true);
    const washed = QrLight(mean: 30, focusBright: 255, focusClipped: .6, focusDark: 180, targeted: true);
    expect(exposure.observe(sharp, at(900), torch: false), isNull);
    expect(exposure.observe(washed, at(1600), torch: false), -.5);
    expect(exposure.observe(sharp, at(2300), torch: false), isNull);
    expect(exposure.offset, -.5);
  });

  test('白端止于235的低对比码也能调整，正常有纹理的235白底不调整', () {
    const flat = QrLight(mean: 20, focusBright: 235, focusClipped: 0, focusDark: 190, targeted: true);
    const good = QrLight(mean: 20, focusBright: 235, focusClipped: 0, focusDark: 25, targeted: true);
    expect(controller().observe(flat, at(900), torch: false), -.5);
    expect(controller().observe(good, at(900), torch: false), isNull);
  });

  test('变焦与实际曝光应用后等待收敛，忽略短暗帧，持续暗才逐步恢复', () {
    final exposure = controller();
    const bright = QrLight(mean: 30, focusBright: 255, focusClipped: .3);
    const dim = QrLight(mean: 20, focusBright: 140, focusClipped: 0);
    expect(exposure.observe(bright, at(900), torch: false), -2);
    exposure.applied(-1.5, at(2000));
    expect(exposure.offset, -1.5);
    expect(exposure.observe(bright, at(2500), torch: false), isNull);
    exposure.settle(at(2500));
    expect(exposure.observe(bright, at(3000), torch: false), isNull);
    expect(exposure.observe(dim, at(3200), torch: false), isNull);
    expect(exposure.observe(const QrLight(mean: 40, focusBright: 220, focusClipped: 0), at(3400), torch: false), isNull);
    expect(exposure.observe(dim, at(3600), torch: false), isNull);
    expect(exposure.observe(dim, at(4000), torch: false), -1);
  });
}
