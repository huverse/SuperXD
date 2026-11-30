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
  test('中央小码首次定位就拉近，两次间歇候选也不会从头等确认', () {
    final tracking = QrTracking();
    expect(tracking.observe([small], start, zoom: 1, maxZoom: 4, imageSize: size)?.zoom, 2);
    expect(tracking.observe([], start.add(const Duration(seconds: 2)), zoom: 2, maxZoom: 4, imageSize: size), isNull);
    expect(tracking.observe([small], start.add(const Duration(seconds: 3)), zoom: 2, maxZoom: 4, imageSize: size)?.zoom, 4);
  });
  test('未解码时短暂漏检三秒保持倍率，五秒才回广角且不连续复位', () {
    final tracking = QrTracking();
    tracking.observe([small], start, zoom: 1, maxZoom: 4, imageSize: size);
    tracking.observe([small], start.add(const Duration(milliseconds: 700)), zoom: 2, maxZoom: 4, imageSize: size);
    expect(tracking.observe([], start.add(const Duration(seconds: 4)), zoom: 4, maxZoom: 4, imageSize: size), isNull);
    expect(tracking.observe([], start.add(const Duration(seconds: 6)), zoom: 4, maxZoom: 4, imageSize: size), (focus: null, zoom: 1.0, reset: true));
    expect(tracking.observe([], start.add(const Duration(seconds: 7)), zoom: 1, maxZoom: 4, imageSize: size), isNull);
  });
  test('中央远处小码随倍率长大，连续拉近到自动上限且服从硬件上限', () {
    final tracking = QrTracking();
    final frame = Size(1920, 1080);
    var time = start;
    var zoom = 1.0;
    for (var step = 0; step < 4; step++) {
      final side = .02 * zoom;
      final code = Rect.fromCenter(center: const Offset(.5, .5), width: side, height: side);
      final action = tracking.observe([code], time, zoom: zoom, maxZoom: 16, imageSize: frame);
      if (action?.zoom case final next?) zoom = next;
      time = time.add(const Duration(milliseconds: 700));
    }
    expect(zoom, 8);

    final capped = QrTracking();
    final action = capped.observe([small], start, zoom: 3, maxZoom: 4.5, imageSize: frame);
    expect(action?.zoom, 4.5);
  });
  test('立即拉近仍有冷却和硬件上限，大码不继续放大', () {
    final tracking = QrTracking();
    final first = tracking.observe([small], start, zoom: 1, maxZoom: 8, imageSize: size)!;
    expect(first.focus, const Offset(.5, .5));
    expect(first.zoom, 2);
    expect(tracking.observe([small], start.add(const Duration(milliseconds: 599)), zoom: 2, maxZoom: 8, imageSize: size), isNull);
    final limited = tracking.observe([small], start.add(const Duration(milliseconds: 600)), zoom: 2, maxZoom: 2.5, imageSize: size)!;
    expect(limited.zoom, 2.5);
    final large = Rect.fromCenter(center: small.center, width: .5, height: .5);
    tracking.observe([large], start.add(const Duration(seconds: 3)), zoom: 4, maxZoom: 8, imageSize: size);
    expect(tracking.observe([large], start.add(const Duration(seconds: 4)), zoom: 4, maxZoom: 8, imageSize: size)?.zoom, isNull);
  });
  test('空白、整帧假框和细长框不放大；中央小码优先于大框，偏心码保留边缘', () {
    final tracking = QrTracking();
    for (var i = 0; i < 3; i++) {
      expect(tracking.observe([const Rect.fromLTWH(0, 0, 1, 1), const Rect.fromLTWH(.4, .49, .2, .01)], start.add(Duration(seconds: i)), zoom: 1, maxZoom: 8, imageSize: size), isNull);
    }
    final action = tracking.observe([const Rect.fromLTWH(.3, .3, .4, .4), small], start.add(const Duration(seconds: 3)), zoom: 1, maxZoom: 8, imageSize: size)!;
    expect(action.zoom, 2);
    const edge = Rect.fromLTWH(.78, .45, .1, .1);
    final offCenter = QrTracking();
    expect(offCenter.observe([edge], start, zoom: 1, maxZoom: 8, imageSize: size), isNull);
    final next = offCenter.observe([edge], start.add(const Duration(milliseconds: 700)), zoom: 1, maxZoom: 8, imageSize: size)!;
    expect(next.zoom, inInclusiveRange(1.08, 1.5));
  });
  test('手动缩放本次不再自动改倍率，点按五秒内不抢焦点', () {
    final tracking = QrTracking();
    tracking.observe([small], start, zoom: 1, maxZoom: 8, imageSize: size);
    tracking.manual(start, zoom: true);
    expect(tracking.observe([small], start.add(const Duration(seconds: 4)), zoom: 2, maxZoom: 8, imageSize: size), isNull);
    final action = tracking.observe([small], start.add(const Duration(seconds: 5)), zoom: 2, maxZoom: 8, imageSize: size)!;
    expect(action.focus, isNotNull);
    expect(action.zoom, isNull);
    expect(tracking.observe([], start.add(const Duration(seconds: 11)), zoom: 2, maxZoom: 8, imageSize: size), (focus: null, zoom: null, reset: true));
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
