import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/page/qr_tracking.dart';

void main() {
  test('只有中央像素近似方形的小候选停止精查：边上误框和大框继续找', () {
    const size = Size(1920, 1080);
    expect(qrCentralSmallTarget(const Rect.fromLTWH(.49, .48, .02, .04), size), isTrue);
    expect(qrCentralSmallTarget(const Rect.fromLTWH(.1, .4, .1, .1), size), isFalse);
    expect(qrCentralSmallTarget(const Rect.fromLTWH(.4, .4, .2, .2), size), isFalse);
    expect(qrCentralSmallTarget(const Rect.fromLTWH(.4, .49, .2, .01), size), isFalse);
    expect(qrCentralSmallTarget(const Rect.fromLTWH(-.01, .48, .02, .04), size), isFalse);
    expect(qrCentralSmallTarget(const Rect.fromLTWH(.49, .48, double.nan, .04), size), isFalse);
  });
  const small = Rect.fromLTWH(.45, .45, .1, .1);
  const size = Size(1920, 1080);
  final start = DateTime.utc(2026, 11, 30);
  test('先稳定定位再对焦拉近；限步长、冷却与硬件上限，大码不继续放大', () {
    final tracking = QrTracking();
    expect(tracking.observe([small], start, zoom: 1, maxZoom: 8, imageSize: size), isNull);
    final first = tracking.observe([small], start.add(const Duration(milliseconds: 500)), zoom: 1, maxZoom: 8, imageSize: size)!;
    expect(first.focus, const Offset(.5, .5));
    expect(first.zoom, 1.5);
    expect(tracking.observe([small], start.add(const Duration(seconds: 1)), zoom: 1.5, maxZoom: 8, imageSize: size), isNull);
    final limited = tracking.observe([small], start.add(const Duration(milliseconds: 1800)), zoom: 1.5, maxZoom: 1.7, imageSize: size)!;
    expect(limited.zoom, 1.7);
    final large = Rect.fromCenter(center: small.center, width: .5, height: .5);
    tracking.observe([large], start.add(const Duration(seconds: 3)), zoom: 4, maxZoom: 8, imageSize: size);
    expect(tracking.observe([large], start.add(const Duration(seconds: 4)), zoom: 4, maxZoom: 8, imageSize: size)?.zoom, isNull);
  });
  test('空白、整帧假候选与跳动目标不放大；多码选择中间，偏心码保留边缘', () {
    final tracking = QrTracking();
    for (var i = 0; i < 3; i++) {
      expect(tracking.observe([const Rect.fromLTWH(0, 0, 1, 1)], start.add(Duration(seconds: i)), zoom: 1, maxZoom: 8, imageSize: size), isNull);
    }
    const edge = Rect.fromLTWH(.72, .45, .1, .1);
    tracking.observe([edge], start.add(const Duration(seconds: 3)), zoom: 1, maxZoom: 8, imageSize: size);
    expect(tracking.observe([small], start.add(const Duration(milliseconds: 3500)), zoom: 1, maxZoom: 8, imageSize: size), isNull);
    final action = tracking.observe([edge, small], start.add(const Duration(seconds: 4)), zoom: 1, maxZoom: 8, imageSize: size)!;
    expect(action.focus, const Offset(.5, .5));
    final offCenter = QrTracking();
    offCenter.observe([edge], start, zoom: 1, maxZoom: 8, imageSize: size);
    expect(offCenter.observe([edge], start.add(const Duration(milliseconds: 500)), zoom: 1, maxZoom: 8, imageSize: size)!.zoom, lessThan(1.5));
  });
  test('丢目标两秒复位一次；手动缩放本次不再自动改倍率，点按五秒内不抢焦点', () {
    final tracking = QrTracking();
    tracking.observe([small], start, zoom: 1, maxZoom: 8, imageSize: size);
    tracking.observe([small], start.add(const Duration(milliseconds: 500)), zoom: 1, maxZoom: 8, imageSize: size);
    expect(tracking.observe([], start.add(const Duration(seconds: 2)), zoom: 1.5, maxZoom: 8, imageSize: size), isNull);
    expect(tracking.observe([], start.add(const Duration(seconds: 3)), zoom: 1.5, maxZoom: 8, imageSize: size), (focus: null, zoom: 1.0, reset: true));
    expect(tracking.observe([], start.add(const Duration(seconds: 4)), zoom: 1, maxZoom: 8, imageSize: size), isNull);
    tracking.manual(start.add(const Duration(seconds: 4)), zoom: true);
    expect(tracking.observe([small], start.add(const Duration(seconds: 8)), zoom: 2, maxZoom: 8, imageSize: size), isNull);
    tracking.observe([small], start.add(const Duration(seconds: 9)), zoom: 2, maxZoom: 8, imageSize: size);
    final action = tracking.observe([small], start.add(const Duration(milliseconds: 9500)), zoom: 2, maxZoom: 8, imageSize: size)!;
    expect(action.focus, isNotNull);
    expect(action.zoom, isNull);
  });
  test('连续扫码认出后保持当前倍率，随后移开目标仍恢复广角', () {
    final tracking = QrTracking();
    tracking.observe([small], start, zoom: 1, maxZoom: 8, imageSize: size);
    tracking.observe([small], start.add(const Duration(milliseconds: 500)), zoom: 1, maxZoom: 8, imageSize: size);
    tracking.decoded(start.add(const Duration(seconds: 1)));
    expect(tracking.observe([], start.add(const Duration(seconds: 2)), zoom: 1.5, maxZoom: 8, imageSize: size), isNull);
    expect(tracking.observe([], start.add(const Duration(seconds: 3)), zoom: 1.5, maxZoom: 8, imageSize: size), (focus: null, zoom: 1.0, reset: true));
  });
  test('原始帧到预览的点按坐标：旋转四向，中心不漂移', () {
    const point = Offset(.2, .3);
    expect(qrRotatePoint(point, 90), const Offset(.7, .2));
    expect(qrRotatePoint(point, 180), const Offset(.8, .7));
    expect(qrRotatePoint(point, 270), const Offset(.3, .8));
    expect(qrRotatePoint(point, 0), point);
    for (final angle in [0, 90, 180, 270]) {
      expect(qrRotatePoint(const Offset(.5, .5), angle), const Offset(.5, .5));
    }
  });
}
