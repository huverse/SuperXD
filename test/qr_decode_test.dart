import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';
import 'package:superxd/domain/campus_log.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:superxd/page/qr_decode.dart';
import 'package:superxd/page/qr_tracking.dart';

class _Reader implements QrFallbackReader {
  var calls = 0, disposed = 0;
  @override
  List<Rect> candidates = const [];
  Future<String?> Function()? decode;
  @override
  Future<String?> read(QrPixels pixels) async {
    calls++;
    return decode == null ? 'synthetic' : decode!();
  }
  @override
  Future<void> dispose() async => disposed++;
}

QrPixels _pixels() => QrPixels(Uint8List(16), 4, 4, rowStride: 4);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('相机亮度平面与 BGRA 行尾有填充，最后一行没有填满也能打包', () {
    final gray = QrPixels(Uint8List.fromList([1, 2, 99, 3, 4]), 2, 2, rowStride: 3);
    expect(gray.packed(), [1, 2, 3, 4]);
    final bgra = QrPixels(Uint8List.fromList([1, 2, 3, 4, 99, 5, 6, 7, 8]), 1, 2, format: QrPixelFormat.bgra, rowStride: 5);
    expect(bgra.packed(), [1, 2, 3, 4, 5, 6, 7, 8]);
    expect(() => QrPixels(Uint8List(4), 2, 2, rowStride: 3).packed(), throwsFormatException);
  });

  test('中央裁切保留正确像素：灰度与 BGRA 行尾填充、奇数宽高', () {
    final pixels = QrPixels(Uint8List.fromList([1,2,3,99,4,5,6,99,7,8,9]), 3, 3, rowStride: 4);
    expect(pixels.crop(1, 1, 2, 2).packed(), [5,6,8,9]);
    final rgba = QrPixels(Uint8List.fromList([1,2,3,4,5,6,7,8,99,9,10,11,12,13,14,15,16]), 2, 2, format: QrPixelFormat.bgra, rowStride: 9);
    expect(rgba.crop(1, 0, 1, 2).packed(), [5,6,7,8,13,14,15,16]);
    expect(() => pixels.crop(2, 2, 2, 2), throwsFormatException);
  });

  test('1080p 中央小码整帧漏检后精查定位，位置回到原帧而非裁切坐标', () async {
    final image = img.decodePng(File('test/fixtures/qr_small_candidate.png').readAsBytesSync())!;
    final fallback = QrFallback();
    List<Rect>? candidates;
    try {
      expect(await fallback.read(QrPixels(image.convert(numChannels: 1).getBytes(), image.width, image.height, rowStride: image.width), onCandidates: (v) => candidates = v), isNull);
      expect(candidates, isNotEmpty);
      final box = candidates!.single;
      expect(box.center.dx, closeTo(.5, .02));
      expect(box.center.dy, closeTo(.5, .02));
      expect(box.width * image.width, inInclusiveRange(40, 110));
      expect(box.height * image.height, inInclusiveRange(40, 110));
    } finally {
      await fallback.dispose();
    }
  });

  test('更远的小码：四分之一幅精查，Android 原始横置帧先转正，候选回到原帧', () async {
    final upright = img.decodePng(File('test/fixtures/qr_tiny_candidate.png').readAsBytesSync())!;
    for (final rotation in [0, 90, 270]) {
      final frame = img.copyRotate(upright, angle: -rotation).convert(numChannels: 1);
      final fallback = QrFallback();
      List<Rect>? candidates;
      try {
        expect(await fallback.read(QrPixels(frame.getBytes(), frame.width, frame.height, rowStride: frame.width, rotation: rotation), onCandidates: (v) => candidates = v), isNull);
        expect(candidates, isNotEmpty, reason: 'rotation=$rotation');
        final target = candidates!.where((box) => (qrRotatePoint(box.center, rotation) - const Offset(580 / 1080, 900 / 1920)).distance < .015).toList();
        expect(target, isNotEmpty, reason: '实际二维码的位置在原帧中必须正确');
        final box = target.first;
        expect(box.width * frame.width, inInclusiveRange(20, 65));
        expect(box.height * frame.height, inInclusiveRange(20, 65));
      } finally {
        await fallback.dispose();
      }
    }
  });

  test('补认懒加载、最多每半秒一次，忙时丢帧不排队', () async {
    var now = DateTime.utc(2026, 11, 29), opens = 0;
    final reader = _Reader();
    final fallback = QrFallback(open: () async { opens++; return reader; }, now: () => now);
    expect(opens, 0);
    expect(await fallback.read(_pixels()), 'synthetic');
    now = now.add(const Duration(milliseconds: 499));
    expect(await fallback.read(_pixels()), isNull);
    expect(reader.calls, 1);
    now = now.add(const Duration(milliseconds: 1));
    final gate = Completer<String?>();
    reader.decode = () => gate.future;
    final pending = fallback.read(_pixels());
    await Future<void>.delayed(Duration.zero);
    now = now.add(const Duration(seconds: 1));
    expect(await fallback.read(_pixels()), isNull);
    expect(reader.calls, 2);
    gate.complete('later');
    expect(await pending, 'later');
    expect(opens, 1);
    await fallback.dispose();
    expect(reader.disposed, 1);
  });

  test('补认还没建好就离开：不开始解码，建好后释放一次', () async {
    final gate = Completer<QrFallbackReader>(), reader = _Reader();
    final fallback = QrFallback(open: () => gate.future);
    final pending = fallback.read(_pixels());
    final closing = fallback.dispose();
    expect(await fallback.read(_pixels()), isNull);
    gate.complete(reader);
    expect(await pending, isNull);
    await closing;
    await fallback.dispose();
    expect(reader.calls, 0);
    expect(reader.disposed, 1);
  });

  test('在途识别结束后才释放，迟到结果不再交给页面', () async {
    final gate = Completer<String?>(), reader = _Reader();
    reader.decode = () => gate.future;
    final fallback = QrFallback(open: () async => reader);
    final pending = fallback.read(_pixels());
    await Future<void>.delayed(Duration.zero);
    expect(reader.calls, 1);
    final closing = fallback.dispose();
    expect(reader.disposed, 0);
    gate.complete('late');
    expect(await pending, isNull);
    await closing;
    expect(reader.disposed, 1);
  });

  test('补认建失败或解码失败都停用这一份，之后能正常释放', () async {
    for (final failOpen in [false, true]) {
      final reader = _Reader()..decode = () => throw StateError('synthetic');
      var opens = 0;
      final fallback = QrFallback(open: () async {
        opens++;
        if (failOpen) throw StateError('synthetic');
        return reader;
      });
      expect(await fallback.read(_pixels()), isNull);
      expect(await fallback.read(_pixels()), isNull);
      await fallback.dispose();
      expect(opens, 1);
      expect(reader.disposed, failOpen ? 0 : 1);
    }
  });

  test('小而模糊的二维码尚不能解码时，真实模型返回局部位置；空白图不返回整帧候选', () async {
    final logs = <String>[];
    final previousLog = campusLog;
    campusLog = logs.add;
    addTearDown(() => campusLog = previousLog);
    final image = img.decodePng(File('test/fixtures/qr_distant_blurred.png').readAsBytesSync())!;
    var now = DateTime.utc(2026, 11, 30);
    final fallback = QrFallback(now: () => now);
    List<Rect>? candidates;
    try {
      expect(await fallback.read(QrPixels(image.convert(numChannels: 1).getBytes(), image.width, image.height, rowStride: image.width), onCandidates: (value) => candidates = value), isNull);
      expect(candidates, hasLength(1));
      expect(candidates!.single.center.dx, closeTo(.5, .03));
      expect(candidates!.single.center.dy, closeTo(.5, .03));
      expect(candidates!.single.width, inInclusiveRange(.05, .2));
      now = now.add(const Duration(seconds: 1));
      final blank = Uint8List(image.width * image.height)..fillRange(0, image.width * image.height, 160);
      expect(await fallback.read(QrPixels(blank, image.width, image.height, rowStride: image.width), onCandidates: (value) => candidates = value), isNull);
      expect(candidates, isEmpty);
      expect(logs.where((line) => line.contains('errorType=')), isEmpty, reason: '模型未加载时不能以退回普通解码冒充定位成功');
    } finally {
      await fallback.dispose();
    }
  });

  // 合成二维码（example.com），上方紧贴深色条，复现用户电脑照片里的定位干扰；不包含真实设备编号或用户截图。
  // 相同输入已用 App 的 zxing-cpp 3.1.1 与 3.2.0 解码均失败；此处实际调用 wxscan 原生库，不是假解码器。
  test('微信补认真实解码：紧贴深色边框的合成码，灰度、相册 RGBA 与 iOS BGRA 都能识别', () async {
    final image = img.decodePng(File('test/fixtures/qr_tight_edge.png').readAsBytesSync())!;
    for (final format in QrPixelFormat.values) {
      final gray = format == QrPixelFormat.gray;
      final bytes = gray ? image.convert(numChannels: 1).getBytes() : image.getBytes(order: format == QrPixelFormat.bgra ? img.ChannelOrder.bgra : img.ChannelOrder.rgba);
      final fallback = QrFallback();
      try {
        expect(await fallback.read(QrPixels(bytes, image.width, image.height, format: format, rowStride: image.width * (gray ? 1 : 4))), 'https://example.com/qr/device?code=synthetic-0001');
      } finally {
        await fallback.dispose();
      }
    }
  });
}
