import 'dart:async';
import 'dart:math';

import 'package:camera/camera.dart' show CameraController, CameraException, CameraImage;
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/page/qr_camera.dart';
import 'package:superxd/page/qr_decode.dart';
import 'package:superxd/page/qr_exposure.dart';
import 'package:superxd/page/qr_scan_page.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';

import 'button_action_support.dart';

// 扫码页（人工决策见 qr_scan_page.dart 与 qr_camera.dart 文件头）。页面测试里没有相机时取景组件报相机打不开，识别结果直接调它的 onCode 喂进去；
// 取景组件本身用假相机平台（_FakeCamera）吐合成的帧，核对测光、曝光调节、环境暗、点按对焦与切后台。
Future<GlobalKey<NavigatorState>> _open(WidgetTester tester, QrScanPage page, {void Function(String? raw)? onPop}) async {
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(MaterialApp(theme: campusTheme(), navigatorKey: navigator, home: const SizedBox.expand(child: Text('上一页'))));
  unawaited(navigator.currentState!.push(CampusPageRoute<String>(builder: (_) => page)).then((raw) => onPop?.call(raw)));
  await tester.pumpAndSettle();
  return navigator;
}

QrCameraView _view(WidgetTester tester) => tester.widget<QrCameraView>(find.byType(QrCameraView));

void _scan(WidgetTester tester, String text) => _view(tester).onCode(text);

// 合成的一帧亮度平面：背景一个亮度，正中边长为短边 part 的方块另一个亮度；每行末尾补 8 个字节（同相机的行对齐）。
// iOS 的帧另带光圈、快门时间（纳秒）与感光度（exif）。
CameraImageData _frame({int width = 192, int height = 108, required int background, required int center, double part = .5, Offset spot = const Offset(.5, .5), (double, int, double)? exif}) {
  final rowStride = width + 8;
  final bytes = Uint8List(rowStride * height)..fillRange(0, rowStride * height, background);
  final side = (min(width, height) * part).round();
  final left = (width * spot.dx - side / 2).round(), top = (height * spot.dy - side / 2).round();
  for (var y = top; y < top + side; y++) {
    bytes.fillRange(y * rowStride + left, y * rowStride + left + side, center);
  }
  return CameraImageData(
    format: const CameraImageFormat(ImageFormatGroup.yuv420, raw: 35),
    planes: [CameraImagePlane(bytes: bytes, bytesPerRow: rowStride, bytesPerPixel: 1)],
    width: width,
    height: height,
    lensAperture: exif?.$1,
    sensorExposureTime: exif?.$2,
    sensorSensitivity: exif?.$3,
  );
}

// 安卓的环境光传感器通道：返回往里发照度的口子与「还在听」。
(StreamSink<double>, bool Function()) _ambientLight(WidgetTester tester) {
  final lux = StreamController<double>.broadcast();
  var listening = false;
  MockStreamHandlerEventSink? events;
  lux.stream.listen((value) => events?.success(value));
  tester.binding.defaultBinaryMessenger.setMockStreamHandler(const EventChannel('superxd/ambient_light'), MockStreamHandler.inline(
    onListen: (arguments, sink) {
      listening = true;
      events = sink;
    },
    onCancel: (arguments) => listening = false,
  ));
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(const EventChannel('superxd/ambient_light'), null);
    unawaited(lux.close());
  });
  return (lux.sink, () => listening);
}

class _FakeCamera extends CameraPlatform {
  double minOffset = -2, maxOffset = 2, step = 1 / 6, maxZoom = 1;
  final zooms = <double>[];
  Completer<void>? zoomGate, focusGate, exposureGate;
  var meterWaitsForFocus = false, focusing = false;
  // 定焦相机与模拟器：设测光点、对焦点都报错（每次照样记下来）。
  var pointsFail = false;
  final exposurePoints = <Point<double>?>[];
  final focusPoints = <Point<double>?>[];
  final offsets = <double>[];
  final flashModes = <FlashMode>[];
  var created = 0, disposed = 0;
  StreamController<CameraImageData>? frames;
  final _initialized = StreamController<CameraInitializedEvent>.broadcast();

  @override
  Future<List<CameraDescription>> availableCameras() async => const [CameraDescription(name: 'back', lensDirection: CameraLensDirection.back, sensorOrientation: 90)];
  @override
  Future<int> createCameraWithSettings(CameraDescription cameraDescription, MediaSettings? mediaSettings) async => ++created;
  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) => _initialized.stream.where((event) => event.cameraId == cameraId);
  @override
  Future<void> initializeCamera(int cameraId, {ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown}) async =>
      _initialized.add(CameraInitializedEvent(cameraId, 1920, 1080, ExposureMode.auto, true, FocusMode.auto, true));
  // 相机等第一个错误事件：给一个不会结束的流，空流会让 first 报错。
  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) => StreamController<CameraErrorEvent>().stream;
  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() => const Stream.empty();
  @override
  bool supportsImageStreaming() => true;
  // 停流时相机等取消完成：给一个本测试时钟里的 Future，不然取消返回的现成 Future 在假时钟之外，后面的 pump 会一直等。
  @override
  Stream<CameraImageData> onStreamedFrameAvailable(int cameraId, {CameraImageStreamOptions? options}) =>
      (frames = StreamController(onCancel: () => Future<void>.value())).stream;
  @override
  Future<double> getMinExposureOffset(int cameraId) async => minOffset;
  @override
  Future<double> getMaxExposureOffset(int cameraId) async => maxOffset;
  @override
  Future<double> getExposureOffsetStepSize(int cameraId) async => step;
  @override
  Future<double> setExposureOffset(int cameraId, double offset) async {
    offsets.add(offset);
    await exposureGate?.future;
    return offset;
  }

  @override
  Future<void> setExposurePoint(int cameraId, Point<double>? point) async {
    exposurePoints.add(point);
    if (meterWaitsForFocus && focusing) await focusGate?.future;
    if (pointsFail) throw PlatformException(code: 'meteringUnsupported');
  }

  @override
  Future<void> setFocusPoint(int cameraId, Point<double>? point) async {
    focusPoints.add(point);
    focusing = point != null;
    if (point != null) await focusGate?.future;
    if (pointsFail) throw PlatformException(code: 'meteringUnsupported');
  }
  @override
  Future<void> setFlashMode(int cameraId, FlashMode mode) async => flashModes.add(mode);
  @override
  Future<double> getMinZoomLevel(int cameraId) async => 1;
  @override
  Future<double> getMaxZoomLevel(int cameraId) async => maxZoom;
  @override
  Future<void> setZoomLevel(int cameraId, double zoom) async { zooms.add(zoom); await zoomGate?.future; }
  @override
  Widget buildPreview(int cameraId) => const ColoredBox(color: Colors.grey);
  @override
  Future<void> dispose(int cameraId) async => disposed++;
}

_FakeCamera _fakeCamera() {
  final previous = CameraPlatform.instance;
  final fake = _FakeCamera();
  CameraPlatform.instance = fake;
  addTearDown(() => CameraPlatform.instance = previous);
  return fake;
}

// 一台竖屏手机的大小：画面 1920×1080 竖着按 cover 铺开是 474.75×844，取景框边长取画面短边的一半。
const _phone = Size(390, 844);
const _focusSide = 474.75 / 2;

class _Clock {
  var time = DateTime.utc(2026, 11, 29, 21);
  DateTime now() => time;
}

class _ViewProbe {
  final cameras = <CameraController?>[];
  final darks = <bool>[];
  final codes = <String>[];
}

Future<(_FakeCamera, _Clock, _ViewProbe, GlobalKey<QrCameraViewState>)> _openView(WidgetTester tester, {bool torch = false, double minOffset = -2, double maxOffset = 2, bool pointsFail = false, QrFallback Function()? fallback, double maxZoom = 1}) async {
  tester.view.physicalSize = _phone * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final fake = _fakeCamera()
    ..minOffset = minOffset
    ..maxOffset = maxOffset
    ..pointsFail = pointsFail
    ..maxZoom = maxZoom;
  final (clock, probe, key) = (_Clock(), _ViewProbe(), GlobalKey<QrCameraViewState>());
  await tester.pumpWidget(_viewApp(key, clock, probe, torch: torch, fallback: fallback));
  await tester.pump();
  return (fake, clock, probe, key);
}

Widget _viewApp(GlobalKey<QrCameraViewState> key, _Clock clock, _ViewProbe probe, {required bool torch, QrFallback Function()? fallback}) => MaterialApp(
  home: QrCameraView(
    key: key,
    focusSide: _focusSide,
    torch: torch,
    onCamera: (camera, error, stack) => probe.cameras.add(camera),
    onCode: probe.codes.add,
    onDark: probe.darks.add,
    decode: (image) async => null,
    fallback: fallback,
    now: clock.now,
  ),
);

// 过一会儿再来一帧：时钟往前走 after，帧交出去后等它解完（解码之间停 150ms）。
Future<void> _feed(WidgetTester tester, _FakeCamera fake, _Clock clock, CameraImageData frame, {Duration after = const Duration(milliseconds: 700)}) async {
  clock.time = clock.time.add(after);
  fake.frames!.add(frame);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

class _TrackingReader implements QrFallbackReader {
  @override
  List<Rect> candidates = const [Rect.fromLTWH(.4, .5, .08, .12)];
  Completer<String?>? gate;
  int? rotation;
  @override
  Future<String?> read(QrPixels pixels) async {
    rotation = pixels.rotation;
    return gate == null ? null : await gate!.future;
  }
  @override
  Future<void> dispose() async {}
}

void main() {
  group('扫码页', () {
    testWidgets('读屏点击倍率后相机切到对应档位', (tester) async {
      final camera = _fakeCamera()..maxZoom = 4;
      await _open(tester, QrScanPage(accept: (_) => null));
      tapThroughSemantics(tester, '拉近到 2 倍');
      await tester.pump();
      expect(camera.zooms.last, 2);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('相机开启八秒仍没认出时原地提示；业务拒绝提示优先，切后台与重开重计时', (tester) async {
      _fakeCamera();
      await _open(tester, QrScanPage(accept: (_) => '不是设备码'));
      await tester.pump(const Duration(seconds: 7));
      expect(find.text('还没识别到，试试拉近或换个角度'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('还没识别到，试试拉近或换个角度'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text('还没识别到，试试拉近或换个角度'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      _scan(tester, 'other');
      await tester.pump(const Duration(seconds: 9));
      expect(find.text('不是设备码'), findsOneWidget);
      expect(find.text('还没识别到，试试拉近或换个角度'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('相机打不开时原地说明（没给权限另说），可从相册识别；没有手电筒与缩放档位', (tester) async {
      await _open(tester, QrScanPage(accept: (_) => null));
      _view(tester).onCamera(null, CameraException('CameraAccessDenied', '用户拒绝'), StackTrace.current);
      await tester.pump();
      expect(find.text('没有相机权限，可在系统设置中开启，或从相册选择二维码截图'), findsOneWidget);
      _view(tester).onCamera(null, CameraException('cameraNotFound', '没有相机'), StackTrace.current);
      await tester.pump();
      expect(find.text('相机暂不可用，可从相册选择二维码截图'), findsOneWidget);
      expect(find.byTooltip('从相册识别'), findsOneWidget);
      expect(find.byTooltip('打开手电筒'), findsNothing);
      expect(find.textContaining('×'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('单次扫码：不认的原地提示接着扫，认下的关页把原文交回', (tester) async {
      String? popped;
      var closed = false;
      final navigator = await _open(tester, QrScanPage(accept: (raw) => raw.startsWith('https://') ? null : '不是签到二维码'), onPop: (raw) {
        popped = raw;
        closed = true;
      });
      _scan(tester, 'hello');
      await tester.pump();
      expect(find.text('不是签到二维码'), findsOneWidget);
      expect(closed, isFalse);
      _scan(tester, 'https://example.com/sign?id=1');
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(popped, 'https://example.com/sign?id=1');
      expect(navigator.currentState!.canPop(), isFalse);
    });

    // 取景组件认出后过一会儿会再报同一个码；连签时同一个码只签一次，换了新码（课堂码定时刷新）才再交出去。
    testWidgets('连续扫码：同一个码只交给 onCode 一次，换了码再交', (tester) async {
      final codes = <String>[];
      await _open(tester, QrScanPage(accept: (_) => null, onCode: codes.add));
      for (final text in ['https://example.com/a', 'https://example.com/a', 'https://example.com/a', 'https://example.com/b', 'https://example.com/b']) {
        _scan(tester, text);
        await tester.pump();
      }
      expect(codes, ['https://example.com/a', 'https://example.com/b']);
      expect(find.byType(QrScanPage), findsOneWidget);
    });

    // 两指一落下就算缩放：不然 iOS 的页面任意位置右滑返回会抢走横向分开的那根手指，整页滑走。
    // 一指按住不动、另一指往右拉开（常见的拉法）：右滑返回先走够距离，缩放的张开量还没到门槛。
    testWidgets('iOS 上两指缩放不触发右滑返回，一指横滑照常返回', (tester) async {
      final navigator = await _open(tester, QrScanPage(accept: (_) => null));
      final center = tester.getCenter(find.byType(QrScanPage));
      final first = await tester.startGesture(center - const Offset(20, 0), pointer: 1);
      final second = await tester.startGesture(center + const Offset(20, 0), pointer: 2);
      for (var step = 0; step < 8; step++) {
        await second.moveBy(const Offset(10, 0));
        await tester.pump();
      }
      expect(navigator.currentState!.userGestureInProgress, isFalse);
      expect(tester.getTopLeft(find.byType(QrScanPage)).dx, 0);
      await first.up();
      await second.up();
      await tester.pumpAndSettle();
      final width = tester.getSize(find.byType(MaterialApp)).width;
      await tester.timedDragFrom(Offset(width / 2, 300), Offset(width * .7, 0), const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byType(QrScanPage), findsNothing);
      expect(find.text('上一页'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('环境暗时取景框正下方出「轻触照亮」（不压码，在提示上方），点了开手电筒变「轻触关闭」，关灯前一直在；点画面对焦', (tester) async {
      tester.view.physicalSize = _phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final fake = _fakeCamera();
      await _open(tester, QrScanPage(accept: (_) => null));
      expect(fake.created, 1);
      expect(find.text('轻触照亮'), findsNothing);
      _view(tester).onDark(true);
      await tester.pump();
      // 取景框边长是屏幕短边的 0.68，在屏幕正中
      final boxBottom = (_phone.height + _phone.width * .68) / 2;
      final button = tester.getRect(find.ancestor(of: find.text('轻触照亮'), matching: find.byType(TextButton)));
      expect(button.top, greaterThan(boxBottom));
      expect(button.bottom, lessThan(tester.getRect(find.text('把二维码放入框内')).top));
      expect(button.center.dx, closeTo(_phone.width / 2, 1));
      await tester.tap(find.text('轻触照亮'));
      await tester.pump();
      expect(fake.flashModes, [FlashMode.torch]);
      _view(tester).onDark(false);
      await tester.pump();
      await tester.tap(find.text('轻触关闭'));
      await tester.pump();
      expect(fake.flashModes, [FlashMode.torch, FlashMode.off]);
      expect(find.text('轻触照亮'), findsNothing);
      expect(find.text('轻触关闭'), findsNothing);
      await tester.tapAt(tester.getCenter(find.byType(QrScanPage)) - const Offset(0, 40));
      await tester.pump();
      expect(fake.focusPoints, hasLength(1));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
      expect(fake.disposed, 1);
    });
  });

  group('亮度统计', () {
    test('亮度平面：整帧均值、框内亮端与过曝比例，跳过行尾补齐的字节', () {
      final frame = _frame(width: 200, height: 100, background: 10, center: 255);
      final plane = frame.planes.first;
      final light = measureQrLight(plane.bytes, width: 200, height: 100, rowStride: plane.bytesPerRow, pixelStride: 1, focus: .5);
      expect(light.focusClipped, 1);
      expect(light.focusBright, 255);
      // 框占整帧的八分之一：(255 + 7 × 10) / 8 ≈ 40.6，按取样点算差一点。
      expect(light.mean, inInclusiveRange(35, 46));
    });

    test('BGRA（iOS）按 BT.601 近似算亮度', () {
      final bytes = Uint8List(16 * 4 * 8);
      for (var index = 0; index < bytes.length; index += 4) {
        bytes[index + 1] = 255;
      }
      final light = measureQrLight(bytes, width: 16, height: 8, rowStride: 16 * 4, pixelStride: 4, focus: 1);
      expect(light.focusBright, 149);
      expect(light.mean, 149);
      expect(light.focusClipped, 0);
    });

    test('亮端取第 98 百分位：框里不到 2% 的亮点不算', () {
      final bytes = Uint8List(100 * 100)..fillRange(0, 100 * 100, 100);
      bytes.fillRange(0, 100, 255);
      expect(measureQrLight(bytes, width: 100, height: 100, rowStride: 100, pixelStride: 1, focus: 1).focusBright, 100);
      bytes.fillRange(0, 500, 255);
      expect(measureQrLight(bytes, width: 100, height: 100, rowStride: 100, pixelStride: 1, focus: 1).focusBright, 255);
    });
  });

  group('曝光调节', () {
    final start = DateTime.utc(2026, 11, 29, 21);
    DateTime at(int milliseconds) => start.add(Duration(milliseconds: milliseconds));
    const blown = QrLight(mean: 30, focusBright: 255, focusClipped: .25);
    const glare = QrLight(mean: 30, focusBright: 255, focusClipped: .1);
    const clear = QrLight(mean: 90, focusBright: 220, focusClipped: 0);
    const dimmed = QrLight(mean: 70, focusBright: 160, focusClipped: 0);
    const dimCode = QrLight(mean: 30, focusBright: 90, focusClipped: 0);

    test('过曝压低（大片过曝一次两档），等相机收敛再看，到这台相机的下限为止', () {
      final exposure = QrExposure(min: -2, max: 2, step: 1 / 6, start: start);
      expect(exposure.observe(blown, at(500), torch: false), isNull, reason: '刚开相机时曝光还在收敛');
      expect(exposure.observe(glare, at(900), torch: false), closeTo(-1, 1e-9));
      expect(exposure.observe(glare, at(1200), torch: false), isNull, reason: '调完 600ms 内不看');
      expect(exposure.observe(blown, at(1600), torch: false), closeTo(-2, 1e-9), reason: '-1 再压两档到 -3，这台只到 -2');
      expect(exposure.observe(blown, at(2400), torch: false), isNull);
    });

    test('压低过的看清了调回去，回到 0 为止；暗处不往上调（夜里只会多出噪点）', () {
      final exposure = QrExposure(min: -3, max: 3, step: 0, start: start);
      expect(exposure.observe(dimCode, at(900), torch: false), isNull);
      expect(exposure.observe(blown, at(1000), torch: false), -2);
      expect(exposure.observe(clear, at(1700), torch: false), isNull, reason: '亮端还在 170 以上，调亮会再过曝');
      expect(exposure.observe(dimmed, at(2400), torch: false), isNull, reason: '单次暗帧先保持');
      expect(exposure.observe(dimmed, at(2800), torch: false), -1.5);
      for (final time in [3500, 4600, 5700]) {
        expect(exposure.observe(dimmed, at(time), torch: false), isNull);
        exposure.observe(dimmed, at(time + 400), torch: false);
      }
      expect(exposure.offset, 0);
      expect(exposure.observe(dimCode, at(6800), torch: false), isNull);
    });

    test('相机不支持曝光补偿时不调；相机拒绝后停在当前值', () {
      final unsupported = QrExposure(min: 0, max: 0, step: -1, start: start);
      expect(unsupported.observe(blown, at(900), torch: false), isNull);
      final rejected = QrExposure(min: -2, max: 2, step: .5, start: start);
      expect(rejected.observe(glare, at(900), torch: false), -1);
      rejected.stopAdjusting();
      expect(rejected.observe(glare, at(1600), torch: false), isNull);
      expect(rejected.observe(dimmed, at(2300), torch: false), isNull);
    });

    test('iOS 按光圈、快门与感光度算照度，压低的曝光补偿折回去', () {
      // f/1.78、1/30 秒、ISO 520：约 45 勒克斯（昏暗的走廊）；压低两档拍出同样的参数，场景其实只有四分之一亮。
      expect(qrSceneLux(aperture: 1.78, exposureNanoseconds: 33333333, iso: 520, offset: 0), closeTo(45.7, 1));
      expect(qrSceneLux(aperture: 1.78, exposureNanoseconds: 33333333, iso: 520, offset: -2), closeTo(45.7 / 4, .3));
      expect(qrSceneLux(aperture: 1.78, exposureNanoseconds: 33333333, iso: 50, offset: 0), greaterThan(400));
    });

    test('有照度时按照度：4 次平均不到 45 勒克斯算暗，到 100 以上才取消；画面再亮也不算数，框里过曝时照样不算暗', () {
      final exposure = QrExposure(min: 0, max: 0, step: 0, start: start);
      const bright = QrLight(mean: 120, focusBright: 180, focusClipped: 0);
      for (final time in [900, 1300, 1700, 2100]) {
        exposure.observe(bright, at(time), torch: false, lux: 20);
      }
      expect(exposure.dark, isTrue, reason: '相机加了增益画面不暗，照度只有 20 勒克斯');
      exposure.observe(bright, at(2500), torch: false, lux: 90);
      expect(exposure.dark, isTrue, reason: '45 到 100 之间保持原样');
      for (final time in [2900, 3300, 3700]) {
        exposure.observe(bright, at(time), torch: false, lux: 300);
      }
      expect(exposure.dark, isFalse);
      for (final time in [4100, 4500, 4900, 5300]) {
        exposure.observe(const QrLight(mean: 40, focusBright: 255, focusClipped: .1), at(time), torch: false, lux: 5);
      }
      expect(exposure.dark, isFalse, reason: '对着发亮的屏幕：开灯只会反光');
      final lowered = QrExposure(min: -3, max: 0, step: 0, start: start);
      expect(lowered.observe(const QrLight(mean: 40, focusBright: 255, focusClipped: .1), at(900), torch: false, lux: 5), -1);
      for (final time in [1600, 2000, 2400, 2800]) {
        lowered.observe(const QrLight(mean: 30, focusBright: 220, focusClipped: 0), at(time), torch: false, lux: 5);
      }
      expect(lowered.dark, isFalse, reason: '为屏幕压低过曝光，过曝没了也还是屏幕');
    });

    test('环境暗：最近 4 次整帧都暗才算，框里发亮时不算，亮回 80 以上才取消；手电筒开着时不判断', () {
      final exposure = QrExposure(min: 0, max: 0, step: 0, start: start);
      for (final time in [900, 1300, 1700]) {
        exposure.observe(dimCode, at(time), torch: false);
        expect(exposure.dark, isFalse);
      }
      exposure.observe(dimCode, at(2100), torch: false);
      expect(exposure.dark, isTrue);
      exposure.observe(const QrLight(mean: 70, focusBright: 90, focusClipped: 0), at(2500), torch: false);
      expect(exposure.dark, isTrue, reason: '60 到 80 之间保持原样');
      exposure.observe(const QrLight(mean: 30, focusBright: 230, focusClipped: 0), at(2900), torch: false);
      expect(exposure.dark, isTrue, reason: '暗处相机把白底贴纸拉亮了，不是发光的屏幕');
      exposure.observe(const QrLight(mean: 30, focusBright: 255, focusClipped: .1), at(3000), torch: false);
      expect(exposure.dark, isFalse, reason: '框里曝成白：对着发亮的屏幕，开灯只会反光');
      for (final time in [3300, 3700, 4100, 4500]) {
        exposure.observe(dimCode, at(time), torch: false);
      }
      expect(exposure.dark, isTrue);
      for (final time in [4900, 5300, 5700, 6100]) {
        exposure.observe(clear, at(time), torch: true);
      }
      expect(exposure.dark, isTrue, reason: '开着手电筒画面当然亮，不据此取消');
      exposure.observe(dimCode, at(6500), torch: false);
      expect(exposure.dark, isTrue, reason: '关灯后重新数 4 次');
    });
  });

  group('取景', () {
    testWidgets('真实取景接线：中央小候选首次出现转为预览焦点并拉近；手动倍率优先、在途缩放只保留最新值', (tester) async {
      final reader = _TrackingReader();
      late QrFallback fallback;
      final (fake, clock, _, key) = await _openView(tester, maxZoom: 8, fallback: () => fallback);
      fallback = QrFallback(open: () async => reader, now: clock.now);
      final frame = _frame(background: 100, center: 160);
      await _feed(tester, fake, clock, frame);
      expect(fake.zooms, [2]);
      expect(reader.rotation, 90, reason: '传感器横置帧按设备方向转正后定位');
      expect(fake.focusPoints.single!.x, closeTo(.38, .001));
      expect(fake.focusPoints.single!.y, closeTo(.38, .001));
      fake.zoomGate = Completer<void>();
      final zoom = key.currentState!.setZoom(3);
      unawaited(key.currentState!.setZoom(3.5));
      unawaited(key.currentState!.setZoom(4));
      expect(fake.zooms, [2, 3]);
      fake.zoomGate!.complete();
      await tester.pump();
      await zoom;
      expect(fake.zooms, [2, 3, 4]);
      for (var i = 0; i < 10; i++) { await _feed(tester, fake, clock, frame); }
      expect(fake.zooms, [2, 3, 4]);
    });

    testWidgets('连续变焦不等旧对焦；先撤旧焦点再测光，新倍率的焦点立即跟上', (tester) async {
      final reader = _TrackingReader();
      late QrFallback fallback;
      final (fake, clock, _, _) = await _openView(tester, maxZoom: 8, fallback: () => fallback);
      fallback = QrFallback(open: () async => reader, now: clock.now);
      fake.focusGate = Completer<void>();
      fake.meterWaitsForFocus = true;
      await _feed(tester, fake, clock, _frame(background: 100, center: 160));
      expect(fake.zooms, [2], reason: '相机一直等合焦时，变焦也已发出');
      expect(fake.focusPoints.single!.x, closeTo(.38, .001));
      expect(fake.focusPoints.single!.y, closeTo(.38, .001));
      reader.candidates = const [Rect.fromLTWH(.38, .50, .12, .18)];
      await _feed(tester, fake, clock, _frame(background: 100, center: 160), after: const Duration(milliseconds: 700));
      expect(fake.zooms, [2, 4], reason: '在途对焦不挡住下一步变焦');
      expect(fake.focusPoints, hasLength(3), reason: '旧 AF 撤销后发出最新 AF，AE 不再等旧 AF');
      expect(fake.focusPoints[1], isNull);
      expect(fake.focusPoints.last!.x, closeTo(.32, .001));
      expect(fake.exposurePoints.last, fake.focusPoints.last);
      fake.focusGate!.complete();
      await tester.pump();
    });

    testWidgets('目标消失时仍在等对焦：恢复倍率并撤掉焦点，不等旧对焦完成', (tester) async {
      final reader = _TrackingReader();
      late QrFallback fallback;
      final (fake, clock, _, _) = await _openView(tester, maxZoom: 8, fallback: () => fallback);
      fallback = QrFallback(open: () async => reader, now: clock.now);
      fake.focusGate = Completer<void>();
      final frame = _frame(background: 100, center: 160);
      await _feed(tester, fake, clock, frame);
      await _feed(tester, fake, clock, frame);
      reader.candidates = [];
      await _feed(tester, fake, clock, frame, after: const Duration(seconds: 3));
      expect(fake.zooms, [2, 4]);
      await _feed(tester, fake, clock, frame, after: const Duration(seconds: 2));
      expect(fake.zooms, [2, 4, 1]);
      expect(fake.focusPoints, hasLength(4));
      expect(fake.focusPoints.last, isNull);
      fake.focusGate!.complete();
      await tester.pump();
    });

    testWidgets('被新目标替代的旧对焦失败，不停用新目标追焦', (tester) async {
      final reader = _TrackingReader();
      late QrFallback fallback;
      final (fake, clock, _, _) = await _openView(tester, maxZoom: 8, fallback: () => fallback);
      fallback = QrFallback(open: () async => reader, now: clock.now);
      final pending = fake.focusGate = Completer<void>();
      final frame = _frame(background: 100, center: 160);
      await _feed(tester, fake, clock, frame);
      fake.focusGate = null;
      await _feed(tester, fake, clock, frame);
      pending.completeError(PlatformException(code: 'OperationCanceledException'));
      await tester.pump();
      final count = fake.focusPoints.length;
      await _feed(tester, fake, clock, frame, after: const Duration(seconds: 3));
      expect(fake.focusPoints.length, greaterThan(count));
      expect(fake.focusPoints.last, isNotNull);
      expect(fake.zooms, [2, 4, 8]);
    });

    testWidgets('iOS 变焦后直接更新连续对焦目标，不先回中央扫焦', (tester) async {
      final reader = _TrackingReader();
      late QrFallback fallback;
      final (fake, clock, _, _) = await _openView(tester, maxZoom: 8, fallback: () => fallback);
      fallback = QrFallback(open: () async => reader, now: clock.now);
      final frame = _frame(background: 100, center: 160);
      await _feed(tester, fake, clock, frame);
      await _feed(tester, fake, clock, frame);
      expect(fake.zooms, [2, 4]);
      expect(fake.focusPoints, hasLength(2));
      expect(fake.focusPoints.every((point) => point != null), isTrue);
      expect(fake.focusPoints.last, fake.exposurePoints.last);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('模型结果迟到：手动点按或关闭后不抢焦点、不变焦', (tester) async {
      final reader = _TrackingReader();
      late QrFallback fallback;
      final (fake, clock, _, key) = await _openView(tester, maxZoom: 8, fallback: () => fallback);
      fallback = QrFallback(open: () async => reader, now: clock.now);
      await _feed(tester, fake, clock, _frame(background: 100, center: 160));
      reader.gate = Completer<String?>();
      clock.time = clock.time.add(const Duration(seconds: 1));
      fake.frames!.add(_frame(background: 100, center: 160));
      await tester.pump();
      await key.currentState!.focusAt(const Offset(100, 200));
      final manual = fake.focusPoints.last;
      final prior = fake.focusPoints.first;
      reader.gate!.complete(null);
      await tester.pump(const Duration(seconds: 1));
      expect(fake.focusPoints, [prior, null, manual]);
      expect(fake.zooms, [2]);
      reader.gate = Completer<String?>();
      clock.time = clock.time.add(const Duration(seconds: 6));
      fake.frames!.add(_frame(background: 100, center: 160));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      reader.gate!.complete(null);
      await tester.pump(const Duration(seconds: 1));
      expect(fake.focusPoints, [prior, null, manual]);
      expect(fake.zooms, [2]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
    });

    testWidgets('夜里对着发亮的码：测光先对准框中间，过曝就压低曝光补偿，看清了往回调', (tester) async {
      final (fake, clock, probe, _) = await _openView(tester);
      expect(probe.cameras.single, isNotNull);
      expect(fake.exposurePoints, [const Point(.5, .5)]);
      await _feed(tester, fake, clock, _frame(background: 10, center: 255), after: Duration.zero);
      expect(fake.offsets, isEmpty, reason: '刚开相机时不调');
      await _feed(tester, fake, clock, _frame(background: 10, center: 255), after: const Duration(milliseconds: 900));
      expect(fake.offsets.single, closeTo(-2, 1e-9));
      await _feed(tester, fake, clock, _frame(background: 10, center: 255), after: const Duration(milliseconds: 300));
      expect(fake.offsets, hasLength(1), reason: '调完等相机收敛');
      await _feed(tester, fake, clock, _frame(background: 5, center: 200));
      expect(fake.offsets, hasLength(1));
      await _feed(tester, fake, clock, _frame(background: 5, center: 150));
      expect(fake.offsets, hasLength(1), reason: '一帧变暗不马上调亮');
      await _feed(tester, fake, clock, _frame(background: 5, center: 150));
      expect(fake.offsets.last, closeTo(-1.5, 1e-9));
      expect(probe.darks, isEmpty, reason: '框里有发亮的码，不提示开灯');
    });

    testWidgets('亮度统计跟随偏心小码；背景暗不掩盖目标的一片白', (tester) async {
      final reader = _TrackingReader()..candidates = const [Rect.fromLTWH(.64, .50, .08, .12)];
      late QrFallback fallback;
      final (fake, clock, _, _) = await _openView(tester, fallback: () => fallback);
      fallback = QrFallback(open: () async => reader, now: clock.now);
      final frame = _frame(background: 10, center: 255, part: .15, spot: const Offset(.68, .56));
      await _feed(tester, fake, clock, frame);
      await _feed(tester, fake, clock, frame);
      expect(fake.offsets, [-.5], reason: '使用二维码局部亮度，并小步压高光');
    });

    testWidgets('曝光请求在途不叠加，收敛等待从实际完成时起算', (tester) async {
      final (fake, clock, _, _) = await _openView(tester, minOffset: -3);
      fake.exposureGate = Completer<void>();
      final frame = _frame(background: 10, center: 255);
      await _feed(tester, fake, clock, frame, after: const Duration(seconds: 1));
      await _feed(tester, fake, clock, frame, after: const Duration(seconds: 2));
      expect(fake.offsets, [-2]);
      fake.exposureGate!.complete();
      await tester.pump();
      await _feed(tester, fake, clock, frame, after: const Duration(milliseconds: 300));
      expect(fake.offsets, [-2]);
      await _feed(tester, fake, clock, frame, after: const Duration(milliseconds: 400));
      expect(fake.offsets, [-2, -3]);
    });

    testWidgets('安卓按环境光传感器判断暗不暗（画面被相机拉亮了也算暗），关相机时停止听传感器', (tester) async {
      final (lux, listening) = _ambientLight(tester);
      final (fake, clock, probe, _) = await _openView(tester, minOffset: 0, maxOffset: 0);
      expect(listening(), isTrue);
      lux.add(12);
      await tester.pump();
      for (var frame = 0; frame < 5; frame++) {
        await _feed(tester, fake, clock, _frame(background: 110, center: 150));
      }
      expect(probe.darks, [true]);
      lux.add(400);
      await tester.pump();
      for (var frame = 0; frame < 4; frame++) {
        await _feed(tester, fake, clock, _frame(background: 110, center: 150));
      }
      expect(probe.darks, [true, false]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(listening(), isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(listening(), isTrue);
    });

    testWidgets('iOS 按每帧的曝光参数判断暗不暗', (tester) async {
      final (fake, clock, probe, _) = await _openView(tester, minOffset: 0, maxOffset: 0);
      for (var frame = 0; frame < 5; frame++) {
        await _feed(tester, fake, clock, _frame(background: 110, center: 150, exif: (1.78, 66666666, 2500.0)));
      }
      expect(probe.darks, [true]);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('环境暗时报一次 onDark，亮回来再报；切后台关相机，回来重开', (tester) async {
      final (fake, clock, probe, _) = await _openView(tester, minOffset: 0, maxOffset: 0);
      for (var frame = 0; frame < 5; frame++) {
        await _feed(tester, fake, clock, _frame(background: 15, center: 40));
      }
      expect(probe.darks, [true]);
      for (var frame = 0; frame < 4; frame++) {
        await _feed(tester, fake, clock, _frame(background: 120, center: 160));
      }
      expect(probe.darks, [true, false]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(probe.cameras.last, isNull);
      expect(fake.disposed, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(fake.created, 2);
      expect(probe.cameras.last, isNotNull);
    });

    testWidgets('点画面：先测光再对焦到点的位置，5 秒后撤掉对焦点、测光回到中间；安卓每 4 秒补设中间测光', (tester) async {
      final (fake, _, _, key) = await _openView(tester);
      await tester.pump(const Duration(seconds: 4));
      expect(fake.exposurePoints, [const Point(.5, .5), const Point(.5, .5)]);
      await key.currentState!.focusAt(Offset(_phone.width / 2, _phone.height / 2 + 100));
      final tapped = fake.exposurePoints.last!;
      expect(tapped.x, closeTo(.5, 1e-9));
      expect(tapped.y, closeTo((_phone.height / 2 + 100) / _phone.height, 1e-9));
      expect(fake.focusPoints, [tapped]);
      await tester.pump(const Duration(seconds: 4));
      expect(fake.exposurePoints.last, tapped, reason: '点按的 5 秒里不改回中间');
      await tester.pump(const Duration(seconds: 1));
      expect(fake.focusPoints, [tapped, null]);
      expect(fake.exposurePoints.last, const Point(.5, .5));
    });

    testWidgets('不支持测光点与对焦点的相机（定焦、模拟器）：各试一次，之后不再设，点画面也不再试', (tester) async {
      final (fake, _, _, key) = await _openView(tester, pointsFail: true);
      expect(fake.exposurePoints, [const Point(.5, .5)]);
      await key.currentState!.focusAt(const Offset(100, 300));
      expect(fake.focusPoints, hasLength(1));
      await key.currentState!.focusAt(const Offset(200, 400));
      await tester.pump(const Duration(seconds: 9));
      expect(fake.exposurePoints, hasLength(1));
      expect(fake.focusPoints, hasLength(1));
    });

    testWidgets('iOS：中间测光设一次就一直有效，不再补设', (tester) async {
      final (fake, _, _, _) = await _openView(tester);
      await tester.pump(const Duration(seconds: 9));
      expect(fake.exposurePoints, [const Point(.5, .5)]);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('解出的码交给 onCode；解码出错只记一次，接着解下一帧', (tester) async {
      final fake = _fakeCamera();
      final (clock, probe, key) = (_Clock(), _ViewProbe(), GlobalKey<QrCameraViewState>());
      var calls = 0;
      await tester.pumpWidget(MaterialApp(
        home: QrCameraView(
          key: key,
          focusSide: 200,
          torch: false,
          onCamera: (camera, error, stack) => probe.cameras.add(camera),
          onCode: probe.codes.add,
          onDark: probe.darks.add,
          decode: (CameraImage image) async => ++calls == 1 ? throw StateError('解码线程没起来') : 'https://example.com/a',
          now: clock.now,
        ),
      ));
      await tester.pump();
      await _feed(tester, fake, clock, _frame(background: 100, center: 200));
      expect(probe.codes, isEmpty);
      await _feed(tester, fake, clock, _frame(background: 100, center: 200));
      expect(probe.codes, ['https://example.com/a']);
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
