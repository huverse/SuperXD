import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/limited_splash.dart';
import 'package:superxd/domain/painting.dart';
import 'package:superxd/local/painting_library.dart';
import 'package:superxd/main.dart' show SplashBootstrap;
import 'package:superxd/page/dynamic_splash.dart';
import 'package:superxd/page/paintings_page.dart';
import 'package:superxd/page/roman_christmas_splash.dart';
import 'package:superxd/page/splash_signature.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/glass_panel.dart';

// 导出关键帧（平时跳过）：SUPERXD_SPLASH_FRAMES=/tmp/roman flutter test test/roman_christmas_splash_test.dart --name 关键帧
// 默认按 411×914、三倍像素导出六张；看别的屏幕另给 SUPERXD_SPLASH_SCREEN，如 1280x800@2。
final _framesDirectory = Platform.environment['SUPERXD_SPLASH_FRAMES'];
final _framesScreen = Platform.environment['SUPERXD_SPLASH_SCREEN'] ?? '411x914@3';

const _phone = Size(411, 914);

// 已经解码好的底片：监听时同步交出，不受测试假时钟影响。
class _DecodedPlate extends ImageProvider<_DecodedPlate> {
  _DecodedPlate(this.image);
  final ui.Image image;

  @override
  Future<_DecodedPlate> obtainKey(ImageConfiguration configuration) => SynchronousFuture<_DecodedPlate>(this);

  @override
  ImageStreamCompleter loadImage(_DecodedPlate key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(SynchronousFuture<ImageInfo>(ImageInfo(image: image.clone())));
}

Future<_DecodedPlate> _loadPlate(WidgetTester tester) async {
  final image = await tester.runAsync(() async {
    final codec = await ui.instantiateImageCodec(await File(roman2026ChristmasSplash.posterAsset).readAsBytes());
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  });
  return _DecodedPlate(image!);
}

class _ChildProbe extends StatefulWidget {
  const _ChildProbe();
  static var created = 0;

  @override
  State<_ChildProbe> createState() => _ChildProbeState();
}

class _ChildProbeState extends State<_ChildProbe> {
  @override
  void initState() {
    super.initState();
    _ChildProbe.created++;
  }

  @override
  Widget build(BuildContext context) => const MaterialApp(home: Scaffold(body: Text('主应用内容')));
}

final _signature = find.byWidgetPredicate((widget) => widget is CustomPaint && widget.painter is SplashSignaturePainter);

double _written(WidgetTester tester) => (tester.widget<CustomPaint>(_signature).painter! as SplashSignaturePainter).progress;

void _useScreen(WidgetTester tester, Size size, double ratio) {
  tester.view
    ..physicalSize = size * ratio
    ..devicePixelRatio = ratio;
  addTearDown(tester.view.reset);
}

Widget _splash(
  ImageProvider plate, {
  Key? key,
  Future<void>? ready,
  VoidCallback? onGone,
  ValueChanged<double>? onRevealProgress,
  RomanShaderLoader? shaderLoader,
}) => RomanChristmasSplash(
  key: key,
  splash: roman2026ChristmasSplash,
  plate: plate,
  ready: ready ?? Future<void>.value(),
  shown: Future<void>.value(),
  waitForReadyOnTap: true,
  onGone: onGone,
  onRevealProgress: onRevealProgress,
  shaderLoader: shaderLoader,
  child: const _ChildProbe(),
);

Future<ui.Image> _capture(WidgetTester tester, GlobalKey key, double ratio) async {
  final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  return (await tester.runAsync(() => boundary.toImage(pixelRatio: ratio)))!;
}

Future<Uint8List> _pixels(WidgetTester tester, GlobalKey key) async {
  final image = await _capture(tester, key, 1);
  final data = await tester.runAsync(() => image.toByteData(format: ui.ImageByteFormat.rawRgba));
  image.dispose();
  return data!.buffer.asUint8List();
}

// 以 center 为中心、边长 2×reach+1 的方块平均亮度（0–255）。
double _luma(Uint8List pixels, Size size, Offset center, int reach) {
  var total = 0.0, count = 0;
  for (var y = center.dy.round() - reach; y <= center.dy.round() + reach; y++) {
    for (var x = center.dx.round() - reach; x <= center.dx.round() + reach; x++) {
      final offset = (y * size.width.toInt() + x) * 4;
      total += pixels[offset] * .2126 + pixels[offset + 1] * .7152 + pixels[offset + 2] * .0722;
      count++;
    }
  }
  return total / count;
}

void main() {
  tearDown(() {
    debugLimitedSplashNowOverride = null;
    campusOverlayDepth.value = 0;
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
  });

  test('档期为北京时间 12-24 至次年 1-04 共 11 天，边界精确', () {
    final splash = roman2026ChristmasSplash;
    final start = DateTime.utc(2026, 12, 23, 16), end = DateTime.utc(2027, 1, 3, 16);
    const second = Duration(seconds: 1);
    expect(splash.totalDays, 11);
    expect(activeLimitedSplash(start.subtract(second)), isNull);
    expect(activeLimitedSplash(start), splash);
    expect(splash.remainingDaysAt(start), 11);
    expect(activeLimitedSplash(end.subtract(second)), splash);
    expect(splash.remainingDaysAt(end.subtract(second)), 1);
    expect(activeLimitedSplash(end), isNull);
    expect(splash.mode, LimitedSplashMode.shader);
    expect(splash.videoAsset, isEmpty);
  });

  test('问候按校园时区的当天取，跨过平安夜就不再写平安夜快乐', () {
    String message(DateTime instant) => romanSplashGreetingAt(instant).message;
    expect(message(DateTime.utc(2026, 12, 23, 16)), '向深空凝望 · 平安夜快乐');
    expect(message(DateTime.utc(2026, 12, 24, 15, 59)), '向深空凝望 · 平安夜快乐');
    expect(message(DateTime.utc(2026, 12, 24, 16)), '向深空凝望 · 圣诞快乐');
    expect(message(DateTime.utc(2026, 12, 25, 16)), '向深空凝望 · 岁末安好');
    expect(message(DateTime.utc(2026, 12, 31, 16)), '向深空凝望 · 新年快乐');
    expect(romanSplashGreetingAt(DateTime.utc(2026, 12, 24)).label, 'FIRST LIGHT · CHRISTMAS EVE');
  });

  test('底片随包、体积受控，着色器登记在 pubspec，uniform 与 Dart 端个数一致', () {
    final plate = File(roman2026ChristmasSplash.posterAsset);
    expect(plate.existsSync(), isTrue);
    expect(plate.lengthSync(), inInclusiveRange(50 * 1024, 400 * 1024));
    expect(File('pubspec.yaml').readAsStringSync(), contains('- $romanShaderAsset'));

    const sizes = {'float': 1, 'vec2': 2, 'vec3': 3, 'vec4': 4};
    var floats = 0, samplers = 0;
    for (final match in RegExp(r'^uniform (\w+) \w+;', multiLine: true).allMatches(File(romanShaderAsset).readAsStringSync())) {
      if (match[1] == 'sampler2D') {
        samplers++;
      } else {
        floats += sizes[match[1]]!;
      }
    }
    expect(floats, romanShaderFloatCount);
    expect(samplers, 1);
  });

  test('WFI 线框是 18 片、左右对称、外侧错开成拱形，且都落在刻度环以内的屏幕上', () {
    expect(romanDetectors, hasLength(18));
    for (var index = 0; index < 9; index++) {
      final (leftX, leftY) = romanDetectors[index];
      final (rightX, rightY) = romanDetectors[index + 9];
      expect(leftX, -rightX);
      expect(leftY, rightY);
    }
    expect(romanDetectors[0].$2, lessThan(romanDetectors[3].$2));
    expect(romanDetectors[3].$2, lessThan(romanDetectors[6].$2));

    for (final screen in const [Size(360, 780), _phone, Size(700, 780), Size(1280, 800), Size(914, 411)]) {
      final layout = RomanSplashLayout.of(screen, EdgeInsets.zero, roman2026ChristmasSplash.aspect);
      final visible = Offset.zero & screen;
      for (var index = 0; index < romanDetectors.length; index++) {
        final rect = layout.detectorAt(index);
        expect(visible.contains(rect.topLeft) && visible.contains(rect.bottomRight), isTrue, reason: '$screen 第 ${index + 1} 片');
      }
      expect(visible.contains(layout.star), isTrue, reason: '$screen 冬星');
      expect(layout.signature.bottom + 78, lessThanOrEqualTo(screen.height), reason: '$screen 签名与两行小字');
      expect(layout.plate.width, greaterThanOrEqualTo(screen.width), reason: '$screen 底片铺满屏宽');
    }
  });

  test('时间轴：开头全暗、退场前签名与问候都已写完，曝光与推近到位', () {
    const start = RomanSplashScore(t: 0, seconds: 0);
    expect([start.abyss, start.trace, start.ring, start.iris, start.exposure, start.star, start.snow, start.write, start.dither], everyElement(0));
    expect(start.zoom, 1);

    const leaving = RomanSplashScore(t: 4.4 / 5.6, seconds: 4.4);
    expect(leaving.write, 1);
    expect(leaving.label, 1);
    expect(leaving.message, 1);
    expect(leaving.exposure, closeTo(1, .001));
    expect(leaving.detectors, 0);
    const finished = RomanSplashScore(t: 1, seconds: 5.6);
    expect(finished.zoom, closeTo(1.085, .0001));
    const gone = RomanSplashScore(t: 1, seconds: 5.6, leave: 1);
    expect(gone.zoom, closeTo(1.14, .0001));
  });

  test('笔尖随书写进度前进，收笔时停在签名范围内', () {
    final bounds = SplashSignature.shared.bounds;
    final early = splashPenTip(.1)!, last = splashPenTip(1)!;
    expect(splashPenTip(0), isNull);
    expect(bounds.contains(early), isTrue);
    expect(bounds.contains(last), isTrue);
    expect(last.dx, greaterThan(early.dx));
  });

  testWidgets('着色器能编译；首帧与系统启动窗同色，显影后焦平面中心远亮于边角', (tester) async {
    expect(await tester.runAsync(() => ui.FragmentProgram.fromAsset(romanShaderAsset)), isNotNull);
    _useScreen(tester, _phone, 1);
    final plate = await _loadPlate(tester);
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: _splash(plate)));
    await tester.pump();

    final first = await _pixels(tester, key);
    for (final point in const [Offset(4, 4), Offset(205, 393), Offset(400, 900)]) {
      final offset = (point.dy.toInt() * 411 + point.dx.toInt()) * 4;
      expect(first[offset], closeTo(0x14, 1), reason: '$point');
      expect(first[offset + 1], closeTo(0x1A, 1), reason: '$point');
      expect(first[offset + 2], closeTo(0x22, 1), reason: '$point');
    }

    await tester.pump(const Duration(milliseconds: 3900));
    final lit = await _pixels(tester, key);
    final core = _luma(lit, _phone, const Offset(205, 393), 8), corner = _luma(lit, _phone, const Offset(14, 900), 8);
    expect(core, greaterThan(140));
    expect(corner, lessThan(45));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('自然播完：读数闪过、签名写完、4.4 秒起用 760ms 溶解，主应用不重建', (tester) async {
    _ChildProbe.created = 0;
    debugLimitedSplashNowOverride = DateTime.utc(2026, 12, 24, 4);
    _useScreen(tester, _phone, 1);
    final plate = await _loadPlate(tester);
    final reveals = <double>[];
    var gone = false;
    await tester.pumpWidget(_splash(plate, onGone: () => gone = true, onRevealProgress: reveals.add));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('ROMAN WFI · L2 · M42 ORION'), findsOneWidget);
    expect(_written(tester), 0);

    await tester.pump(const Duration(milliseconds: 2300));
    expect(find.text('ROMAN WFI · L2 · M42 ORION'), findsNothing);
    expect(_written(tester), inExclusiveRange(0, 1));

    await tester.pump(const Duration(milliseconds: 1300));
    expect(_written(tester), 1);
    expect(find.text('向深空凝望 · 平安夜快乐'), findsOneWidget);
    expect(find.text('主应用内容'), findsNothing, reason: '4.3 秒仍不透明');

    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('主应用内容'), findsOneWidget, reason: '先放出主应用画一帧');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 380));
    expect(gone, isFalse);
    expect(reveals.where((value) => value > 0 && value < 1), isNotEmpty);
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
    expect(gone, isTrue);
    expect(reveals.last, 1);
    expect(_signature, findsNothing);
    expect(_ChildProbe.created, 1);
  });

  testWidgets('未就绪时点跳过先等着，就绪后立刻 480ms 溶解；一直不就绪时给出提示', (tester) async {
    _useScreen(tester, _phone, 1);
    final plate = await _loadPlate(tester);
    final ready = Completer<void>();
    var gone = false;
    await tester.pumpWidget(_splash(plate, ready: ready.future, onGone: () => gone = true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.tap(find.text('跳过'));
    await tester.pump(const Duration(seconds: 1));
    expect(gone, isFalse);
    expect(find.text('主应用内容'), findsNothing);
    await tester.pump(RomanChristmasSplash.longest);
    await tester.pump();
    expect(find.text('正在准备…'), findsOneWidget);

    ready.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('主应用内容'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 560));
    await tester.pump();
    expect(gone, isTrue);
  });

  testWidgets('着色器不可用时画静态版照常播完，不抛错', (tester) async {
    _useScreen(tester, _phone, 1);
    final plate = await _loadPlate(tester);
    final key = GlobalKey();
    var gone = false;
    await tester.pumpWidget(RepaintBoundary(key: key, child: _splash(plate, shaderLoader: () async => null, onGone: () => gone = true)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 3900));
    final pixels = await _pixels(tester, key);
    expect(_luma(pixels, _phone, const Offset(205, 393), 8), greaterThan(110));
    expect(_luma(pixels, _phone, const Offset(14, 900), 8), lessThan(45));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();
    expect(gone, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动画：直接是写好签名的静态画面，没有仪器读数，1.8 秒后淡出', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    debugLimitedSplashNowOverride = DateTime.utc(2026, 12, 25, 4);
    _useScreen(tester, _phone, 1);
    final plate = await _loadPlate(tester);
    var gone = false;
    await tester.pumpWidget(_splash(plate, onGone: () => gone = true));
    await tester.pump();
    expect(_written(tester), 1);
    expect(find.text('向深空凝望 · 圣诞快乐'), findsOneWidget);
    expect(find.text('ROMAN WFI · L2 · M42 ORION'), findsNothing);
    await tester.pump(RomanChristmasSplash.reducedDuration);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(gone, isTrue);
    expect(find.text('主应用内容'), findsOneWidget);
  });

  testWidgets('启动壳按画面来源分发：罗曼档期挂 RomanChristmasSplash，轻点直接进应用', (tester) async {
    _useScreen(tester, _phone, 1);
    final plate = await _loadPlate(tester);
    var gone = false;
    await tester.pumpWidget(SplashBootstrap(
      limitedSplash: roman2026ChristmasSplash,
      image: plate,
      appReady: Future<Widget>.value(const MaterialApp(home: Scaffold(body: Text('已进入首页')))),
      shown: Future<void>.value(),
      onGone: () => gone = true,
    ));
    await tester.pump();
    expect(find.byType(DynamicSplash), findsOneWidget);
    expect(find.byType(RomanChristmasSplash), findsOneWidget);
    await tester.tap(find.byType(RomanChristmasSplash));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 560));
    await tester.pump();
    expect(gone, isTrue);
    expect(find.text('已进入首页'), findsOneWidget);
  });

  testWidgets('关于 › 开屏画作：卡片写明 11 天档期与来源署名，可关闭冷启动播放，点重温全屏播放', (tester) async {
    debugLimitedSplashNowOverride = DateTime.utc(2026, 12, 24, 2);
    _useScreen(tester, const Size(400, 1400), 1);
    final gallery = PaintingLibrary.memory(const [
      Painting(id: 'a', title: '合成画作', note: '测试说明', asset: 'assets/paintings/misty_sunrise.jpg', width: 16, height: 9, focus: .5, horizon: [0xFF8899AA], sky: 0xFFCCCCDD),
    ]);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: PaintingsPage(gallery: gallery)));
    await tester.pumpAndSettle();
    expect(find.text('《初光》'), findsOneWidget);
    expect(find.text('限时 11 天 · 剩余 11 天'), findsOneWidget);
    expect(find.byWidgetPredicate((widget) => widget is DotSeparatedText && widget.text == roman2026ChristmasSplash.credit), findsOneWidget);

    await tester.tap(find.text('冷启动时播放'));
    await tester.pumpAndSettle();
    expect(gallery.limitedSplashEnabled, isFalse);

    await tester.tap(find.text('重温'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 520));
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.byType(RomanChristmasSplash), findsOneWidget);
    expect(tester.widget<RomanChristmasSplash>(find.byType(RomanChristmasSplash)).replayMode, isTrue);
    expect(campusOverlayDepth.value, 1);
    await tester.tap(find.text('关闭'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 560));
    await tester.pumpAndSettle();
    expect(find.byType(RomanChristmasSplash), findsNothing);
    expect(campusOverlayDepth.value, 0);
  });

  testWidgets('导出关键帧', skip: _framesDirectory == null, (tester) async {
    final parts = RegExp(r'^(\d+)x(\d+)@(\d+(?:\.\d+)?)$').firstMatch(_framesScreen)!;
    final size = Size(double.parse(parts[1]!), double.parse(parts[2]!)), ratio = double.parse(parts[3]!);
    debugLimitedSplashNowOverride = DateTime.utc(2026, 12, 24, 4);
    _useScreen(tester, size, ratio);
    await tester.runAsync(() async {
      await (FontLoader('Maple Mono NF CN')..addFont(rootBundle.load('assets/fonts/maple_mono_nf_cn_regular.ttf'))).load();
      await Directory(_framesDirectory!).create(recursive: true);
    });
    final plate = await _loadPlate(tester);
    final key = GlobalKey();
    await tester.pumpWidget(DefaultTextStyle(
      style: const TextStyle(fontFamily: 'Maple Mono NF CN'),
      child: RepaintBoundary(key: key, child: _splash(plate)),
    ));
    await tester.pump();
    var elapsed = 0;
    // 校准、光圈旋开、显影、书写、收笔化星轨、退场前最亮的一帧。
    for (final (index, moment) in const [650, 1250, 2150, 3050, 3950, 4350].indexed) {
      await tester.pump(Duration(milliseconds: moment - elapsed));
      elapsed = moment;
      final image = await _capture(tester, key, ratio);
      await tester.runAsync(() async {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$_framesDirectory/roman_$_framesScreen-${index + 1}_${moment}ms.png').writeAsBytes(png!.buffer.asUint8List());
      });
      image.dispose();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
