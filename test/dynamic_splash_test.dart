import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:video_player/video_player.dart';

import 'package:superxd/domain/limited_splash.dart';
import 'package:superxd/domain/painting.dart';
import 'package:superxd/local/painting_library.dart';
import 'package:superxd/main.dart' show SplashBootstrap;
import 'package:superxd/page/dynamic_splash.dart';
import 'package:superxd/page/painting_splash.dart';
import 'package:superxd/page/paintings_page.dart';
import 'package:superxd/page/splash_signature.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/glass_panel.dart';

final _posterBytes = Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 9)..clear(img.ColorRgb8(28, 48, 76))));

const _samplePainting = Painting(
  id: 'a',
  title: '合成画作',
  note: '测试说明',
  asset: 'assets/paintings/misty_sunrise.jpg',
  width: 16,
  height: 9,
  focus: .5,
  horizon: [0xFF8899AA, 0xFF99AABB],
  sky: 0xFFCCCCDD,
);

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

class _TickCounter extends StatefulWidget {
  const _TickCounter({required this.onTick});
  final VoidCallback onTick;

  @override
  State<_TickCounter> createState() => _TickCounterState();
}

class _TickCounterState extends State<_TickCounter> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(seconds: 1))
      ..addListener(widget.onTick)
      ..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const MaterialApp(home: Scaffold(body: Text('主应用内容')));
}

VideoPlayerController _throwingVideo(String _) => throw UnsupportedError('test video fallback');

void main() {
  tearDown(() {
    debugLimitedSplashNowOverride = null;
    campusOverlayDepth.value = 0;
  });

  test('限时动态开屏素材齐全、体积受控，7 天北京时间档期边界精确', () {
    final video = File(spring2026LimitedSplash.videoAsset);
    final poster = File(spring2026LimitedSplash.posterAsset);
    expect(video.existsSync(), isTrue);
    expect(poster.existsSync(), isTrue);
    expect(video.lengthSync(), inInclusiveRange(100 * 1024, 2 * 1024 * 1024));
    expect(poster.lengthSync(), greaterThan(10 * 1024));

    // 北京时间 2026-12-15 23:59:59：尚未开始
    final before = DateTime.utc(2026, 12, 15, 15, 59, 59);
    expect(spring2026LimitedSplash.isActiveAt(before), isFalse);
    expect(spring2026LimitedSplash.remainingDaysAt(before), 0);
    expect(activeLimitedSplash(before), isNull);

    // 北京时间 2026-12-16 00:00:00：档期首秒，剩余 7 天
    final start = DateTime.utc(2026, 12, 15, 16, 0, 0);
    expect(spring2026LimitedSplash.isActiveAt(start), isTrue);
    expect(spring2026LimitedSplash.remainingDaysAt(start), 7);
    expect(activeLimitedSplash(start), spring2026LimitedSplash);

    // 北京时间 2026-12-22 12:00:00：最后一天，剩余 1 天
    final lastDay = DateTime.utc(2026, 12, 22, 4, 0, 0);
    expect(spring2026LimitedSplash.isActiveAt(lastDay), isTrue);
    expect(spring2026LimitedSplash.remainingDaysAt(lastDay), 1);

    // 北京时间 2026-12-23 00:00:00：期满自动退出
    final end = DateTime.utc(2026, 12, 22, 16, 0, 0);
    expect(spring2026LimitedSplash.isActiveAt(end), isFalse);
    expect(spring2026LimitedSplash.remainingDaysAt(end), 0);
    expect(activeLimitedSplash(end), isNull);
  });

  testWidgets('DynamicSplash：解码异常无感回退静态关键帧，不透明期隔离下层，轻点跳过联动底栏并零重建主应用', (tester) async {
    _ChildProbe.created = 0;
    final reveals = <double>[];
    var gone = false;
    final ready = Completer<void>();

    await tester.pumpWidget(
      DynamicSplash(
        splash: spring2026LimitedSplash,
        poster: MemoryImage(_posterBytes),
        ready: ready.future,
        shown: Future<void>.value(),
        waitForReadyOnTap: true,
        videoBuilder: _throwingVideo,
        onRevealProgress: reveals.add,
        onGone: () => gone = true,
        child: const _ChildProbe(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 520));
    await tester.pump(const Duration(milliseconds: 200));

    final signature = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is SplashSignaturePainter);
    expect(signature, findsOneWidget);
    expect(find.text('跳过'), findsOneWidget);
    expect(find.text('主应用内容'), findsNothing, reason: '不透明期下层 Offstage 不绘');

    // ready 尚未完成时点跳过：保持覆盖等待，不露空白
    await tester.tap(find.text('跳过'));
    await tester.pump();
    expect(gone, isFalse);
    expect(find.text('主应用内容'), findsNothing);

    // ready 完成后立刻放出主应用并平滑溶解（点跳过走 480ms easeInOutCubic）
    ready.complete();
    await tester.pump();
    expect(find.text('主应用内容'), findsOneWidget);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    expect(gone, isFalse);
    expect(reveals.where((v) => v > 0 && v < 1), isNotEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    expect(gone, isTrue);
    expect(reveals.last, 1.0);
    expect(signature, findsNothing);
    expect(find.text('主应用内容'), findsOneWidget);
    expect(_ChildProbe.created, 1);
  });

  testWidgets('DynamicSplash：不透明期阻断下层动画并完整播完后自动溶解', (tester) async {
    var ticks = 0;
    var gone = false;
    final shortSplash = LimitedSplash(
      id: spring2026LimitedSplash.id,
      title: spring2026LimitedSplash.title,
      note: spring2026LimitedSplash.note,
      badgeLabel: spring2026LimitedSplash.badgeLabel,
      videoAsset: spring2026LimitedSplash.videoAsset,
      posterAsset: spring2026LimitedSplash.posterAsset,
      width: spring2026LimitedSplash.width,
      height: spring2026LimitedSplash.height,
      duration: const Duration(milliseconds: 2200),
      startsAt: spring2026LimitedSplash.startsAt,
      endsAt: spring2026LimitedSplash.endsAt,
      topHorizon: spring2026LimitedSplash.topHorizon,
      bottomHorizon: spring2026LimitedSplash.bottomHorizon,
      skyTop: spring2026LimitedSplash.skyTop,
      abyssBottom: spring2026LimitedSplash.abyssBottom,
      inkStart: spring2026LimitedSplash.inkStart,
      inkEnd: spring2026LimitedSplash.inkEnd,
    );

    await tester.pumpWidget(
      DynamicSplash(
        splash: shortSplash,
        poster: MemoryImage(_posterBytes),
        ready: Future<void>.value(),
        shown: Future<void>.value(),
        videoBuilder: _throwingVideo,
        onGone: () => gone = true,
        child: _TickCounter(onTick: () => ticks++),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(ticks, 0, reason: '不透明期关闭下层 TickerMode');

    // 等签名写完（120ms + 1600ms）后浮现 SPRING 副标，再在末尾自然溶解退场（760ms easeInOutCubic）
    await tester.pump(const Duration(milliseconds: 1400));
    expect(find.text('SPRING'), findsOneWidget);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(gone, isFalse, reason: '自然退场 760ms 中途保持平滑过渡，不硬切');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
    expect(gone, isTrue);
    expect(ticks, greaterThan(0));
    await tester.pump(DynamicSplash.longest);
  });

  testWidgets('DynamicSplash：长视频提前 1.2s 在画面仍明亮时启动 760ms 跨层溶解并轻盈浮现主应用', (tester) async {
    _ChildProbe.created = 0;
    final reveals = <double>[];
    var gone = false;

    await tester.pumpWidget(
      DynamicSplash(
        splash: spring2026LimitedSplash,
        poster: MemoryImage(_posterBytes),
        ready: Future<void>.value(),
        shown: Future<void>.value(),
        videoBuilder: _throwingVideo,
        onRevealProgress: reveals.add,
        onGone: () => gone = true,
        child: const _ChildProbe(),
      ),
    );
    await tester.pump();
    // 5.2s 时仍处于正常播放期，不提前退场
    await tester.pump(const Duration(milliseconds: 5200));
    expect(gone, isFalse);
    expect(find.text('主应用内容'), findsNothing);

    // 约 5.67s（6867ms - 1200ms）提前启动 760ms 跨层溶解，让明亮画面与主应用平滑融合
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('主应用内容'), findsOneWidget, reason: '先放主应用出来画一帧');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 380));
    expect(gone, isFalse, reason: '760ms 溶解中途仍平滑交叉过渡');
    expect(reveals.where((v) => v > 0 && v < 1), isNotEmpty);

    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
    expect(gone, isTrue);
    expect(reveals.last, 1.0);
    expect(_ChildProbe.created, 1);
    await tester.pump(DynamicSplash.longest);
  });

  testWidgets('SplashBootstrap 接入 limitedSplash 时自动挂载 DynamicSplash', (tester) async {
    var gone = false;
    await tester.pumpWidget(
      SplashBootstrap(
        limitedSplash: spring2026LimitedSplash,
        image: MemoryImage(_posterBytes),
        appReady: Future<Widget>.value(const MaterialApp(home: Scaffold(body: Text('已进入首页')))),
        shown: Future<void>.value(),
        onGone: () => gone = true,
      ),
    );
    await tester.pump();
    expect(find.byType(DynamicSplash), findsOneWidget);
    expect(find.byType(PaintingSplash), findsNothing);
    // 轻点跳过直接进入主应用（480ms 平滑溶解）
    await tester.tap(find.byType(DynamicSplash));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 560));
    await tester.pump();
    expect(gone, isTrue);
    expect(find.text('已进入首页'), findsOneWidget);
    await tester.pump(DynamicSplash.longest);
  });

  testWidgets('关于 › 开屏画作与播放顺序：7 天档期内展示限时卡片、重温浮层及冷启动开关，期满自动隐藏', (tester) async {
    const secondPainting = Painting(
      id: 'b',
      title: '合成第二幅',
      note: '测试说明',
      asset: 'assets/paintings/riverside_tree.jpg',
      width: 16,
      height: 16,
      focus: .5,
      horizon: [0xFF8899AA],
      sky: 0xFFCCCCDD,
    );
    final gallery = PaintingLibrary.memory([_samplePainting, secondPainting]);
    await tester.binding.setSurfaceSize(const Size(400, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 档期内展示限时卡片、冷启动开关与重温按钮
    debugLimitedSplashNowOverride = DateTime.utc(2026, 12, 16, 2, 0, 0);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: PaintingsPage(gallery: gallery)));
    await tester.pumpAndSettle();

    expect(find.text('《她所眷爱的世界》'), findsOneWidget);
    expect(find.text('限时 7 天 · 剩余 7 天'), findsOneWidget);
    expect(find.text('冷启动时播放'), findsOneWidget);
    expect(find.text('重温'), findsOneWidget);
    expect(gallery.limitedSplashEnabled, isTrue);

    // 关闭「冷启动时播放」：持久化并立即显示关闭提示
    await tester.tap(find.text('冷启动时播放'));
    await tester.pumpAndSettle();
    expect(gallery.limitedSplashEnabled, isFalse);
    expect(find.text('已关闭，冷启动按下方静态画作轮换'), findsOneWidget);

    // 进「播放顺序」同样能看到限时动态开屏开关并重新打开
    await tester.tap(find.byTooltip('播放顺序'));
    await tester.pumpAndSettle();
    expect(find.byType(PaintingOrderPage), findsOneWidget);
    expect(find.text('《她所眷爱的世界》'), findsOneWidget);
    await tester.tap(find.text('《她所眷爱的世界》'));
    await tester.pumpAndSettle();
    expect(gallery.limitedSplashEnabled, isTrue);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('档期内优先展示，关闭后恢复下方画作轮换'), findsOneWidget);

    await tester.tap(find.text('重温'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 520));
    await tester.pump(const Duration(milliseconds: 200));
    expect(campusOverlayDepth.value, 1);
    expect(find.text('关闭'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 560));
    await tester.pumpAndSettle();
    expect(campusOverlayDepth.value, 0);

    // 档期结束后自动隐藏限时卡片与排序页顶部开关
    debugLimitedSplashNowOverride = DateTime.utc(2026, 12, 23, 0, 0, 0);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: PaintingsPage(gallery: gallery)));
    await tester.pumpAndSettle();
    expect(find.text('《她所眷爱的世界》'), findsNothing);
    expect(find.text('冷启动时播放'), findsNothing);
    expect(find.text('重温'), findsNothing);
  });

  test('SuperXD Spring 应用名、正式版 Release 规则与非 GPL 声明三端一致', () {
    expect(File('android/app/src/alpha/res/values/strings.xml').readAsStringSync(), contains('>SuperXD Spring<'));
    expect(File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync(), isNot(contains('SuperXD Alpha')));
    expect(File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync(), contains('APP_DISPLAY_NAME = "SuperXD Spring";'));
    for (final path in [
      'ohos/AppScope/resources/base/element/string.json',
      'ohos/entry/src/main/resources/base/element/string.json',
      'ohos/entry/src/main/resources/zh_CN/element/string.json',
      'ohos/entry/src/main/resources/en_US/element/string.json',
    ]) {
      expect(File(path).readAsStringSync(), contains('"SuperXD Spring"'), reason: path);
    }
    final releaseWorkflow = File('.github/workflows/release.yml').readAsStringSync();
    expect(releaseWorkflow, contains(r'[[ "$VERSION" =~ -(alpha|beta|rc)(\.|$) ]]'));
    expect(releaseWorkflow, contains('release_title="SuperXD Spring \$VERSION"'));
    expect(File('tool/release_body.md').readAsStringSync(), startsWith('# SuperXD Spring {{version}}'));
    expect(File('assets/third_party_notices.txt').readAsStringSync(), contains('spring_2026_world.mp4'));
    expect(File('README.md').readAsStringSync(), contains('spring_2026_world.mp4'));
  });
}
