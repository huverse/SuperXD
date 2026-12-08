import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/application/quick_nav.dart';
import 'package:superxd/domain/quick_nav.dart';
import 'package:superxd/local/quick_nav_memory.dart';
import 'package:superxd/theme/campus_background.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/short_video/short_video_page.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';
import 'toolbox_test_support.dart';

Future<Uint8List> _captureRgba(WidgetTester tester, GlobalKey boundaryKey) async {
  final boundary = boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 1));
  final data = await tester.runAsync(() => image!.toByteData(format: ui.ImageByteFormat.rawRgba));
  image!.dispose();
  return data!.buffer.asUint8List();
}

int _maxChannelDiff(Uint8List a, Uint8List b) {
  assert(a.length == b.length);
  var worst = 0;
  for (var i = 0; i < a.length; i++) {
    final diff = (a[i] - b[i]).abs();
    if (diff > worst) worst = diff;
  }
  return worst;
}

void main() {
  testWidgets('云雾背景下 CampusScrollFade 改用屏坐标窄带云雾面纱，零整屏 ShaderMaskLayer 且与 dstIn 像素等价（含横移态与底栏态）', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    Widget buildScene({
      required GlobalKey key,
      required bool useFogVeil,
      required double bottom,
      required double shiftFraction,
    }) {
      Widget body = ListView.builder(
        itemCount: 16,
        itemBuilder: (context, index) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: CampusSurface(
            child: SizedBox(height: 52, child: Align(alignment: Alignment.centerLeft, child: Text('课程卡片 $index'))),
          ),
        ),
      );
      body = useFogVeil
          ? CampusScrollFade(bottom: bottom, child: body)
          : ScrollEdgeFade(top: 0, bottom: bottom, tail: bottom > 0 ? 0 : 24, child: body);
      final slide = shiftFraction == 0
          ? body
          : FractionalTranslation(translation: Offset(shiftFraction, 0), child: body);
      return RepaintBoundary(
        key: key,
        child: MaterialApp(
          theme: campusTheme(palette: CampusPalette.values.first),
          builder: (context, child) => CampusAtmosphere(phase: .18, child: child!),
          home: Scaffold(body: slide),
        ),
      );
    }

    for (final (label, bottom, shift) in [
      ('settled_tail', 0.0, 0.0),
      ('settled_bottom_bar', 84.0, 0.0),
      ('mid_slide_tail', 0.0, 0.45),
    ]) {
      final refKey = GlobalKey();
      await tester.pumpWidget(buildScene(key: refKey, useFogVeil: false, bottom: bottom, shiftFraction: shift));
      await tester.pump();
      await tester.pump();
      final refPixels = await _captureRgba(tester, refKey);

      final veilKey = GlobalKey();
      await tester.pumpWidget(buildScene(key: veilKey, useFogVeil: true, bottom: bottom, shiftFraction: shift));
      await tester.pump();
      await tester.pump();
      expect(
        tester.layers.whereType<ShaderMaskLayer>(),
        isEmpty,
        reason: '$label: 云雾背景下 CampusScrollFade 不得再建 14MB 整屏 ShaderMaskLayer',
      );
      final veilPixels = await _captureRgba(tester, veilKey);
      final diff = _maxChannelDiff(refPixels, veilPixels);
      expect(
        diff,
        lessThanOrEqualTo(6),
        reason: '$label: 窄带云雾面纱与整屏 dstIn 遮罩应逐像素等价（最大通道差=$diff）',
      );
    }
  });

  testWidgets('内容区按钮静息态零 AnimatedScale/AnimatedContainer 控制器分配，按压时仍平滑缩放与变色', (tester) async {
    var pressed = false;
    late StateSetter setHostState;
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            final states = pressed ? {WidgetState.pressed} : <WidgetState>{};
            return Scaffold(
              body: Column(
                children: [
                  CampusTonalSurface(states: states, child: const Text('次要按钮')),
                  CampusProminentSurface(states: states, color: CampusPalette.values.first.accent, child: const Text('主按钮')),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(AnimatedScale), findsNothing, reason: '静息内容按钮不得挂载 AnimatedScale');
    expect(find.byType(AnimatedContainer), findsNothing, reason: '静息内容按钮不得挂载 AnimatedContainer');
    expect(tester.binding.transientCallbackCount, 0, reason: '静息按钮不得有活跃帧回调');

    setHostState(() => pressed = true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final transforms = tester.widgetList<Transform>(
      find.descendant(of: find.byType(CampusTonalSurface), matching: find.byType(Transform)),
    );
    expect(transforms, isNotEmpty, reason: '按下过渡期间应平滑触发缩放变换');
    final scale = transforms.first.transform.storage[0];
    expect(scale, lessThan(1.0));
    expect(scale, greaterThanOrEqualTo(0.97));
    await tester.pumpAndSettle();

    setHostState(() => pressed = false);
    await tester.pump();
    await tester.pumpAndSettle();
    final settledTransformFinder = find.descendant(of: find.byType(CampusTonalSurface), matching: find.byType(Transform)).first;
    final settledTransform = tester.widget<Transform>(settledTransformFinder);
    expect(
      settledTransform.transform.isIdentity(),
      isTrue,
      reason: '松手归位后 Transform 传单位阵，保持子树身份恒定且由 RenderTransform 自动旁路 TransformLayer',
    );
    expect(
      tester.renderObject<RenderTransform>(settledTransformFinder).debugLayer,
      isNull,
      reason: '静息态 RenderTransform 不得推入 TransformLayer',
    );
  });

  testWidgets('CampusTopBar 重建保持稳定 BackdropKey 且与跨分支底栏隔离', (tester) async {
    final prevReady = campusGlassReady.value;
    campusGlassReady.value = true;
    addTearDown(() => campusGlassReady.value = prevReady);

    var tick = 0;
    late StateSetter rebuild;
    await tester.pumpWidget(
      CampusGlassScope(
        mode: CampusGlassMode.full,
        capped: false,
        child: MaterialApp(
          theme: campusTheme(),
          home: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return Scaffold(
                body: CampusTopBar(
                  child: Row(
                    children: [
                      CampusGlassCircleButton(
                        icon: const Icon(Icons.menu),
                        label: 'a-$tick',
                        onPressed: () {},
                      ),
                      CampusGlassCircleButton(
                        icon: const Icon(Icons.refresh),
                        label: 'b-$tick',
                        onPressed: () {},
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final topLayers1 = tester.layers.whereType<BackdropFilterLayer>().toList();
    expect(topLayers1.length, 2);
    expect(topLayers1[0].backdropKey, isNotNull);
    expect(identical(topLayers1[0].backdropKey, topLayers1[1].backdropKey), isTrue);
    final firstKey = topLayers1[0].backdropKey;

    // 父级触发重建后，CampusTopBar 必须复用同一份 BackdropKey（旧 StatelessWidget 每次分配新 Key 失效缓存）。
    rebuild(() => tick++);
    await tester.pump();
    final topLayers2 = tester.layers.whereType<BackdropFilterLayer>().toList();
    expect(topLayers2.length, 2);
    expect(identical(topLayers2[0].backdropKey, firstKey), isTrue, reason: '重建顶栏后 BackdropKey 必须复用同一实例');
    expect(identical(topLayers2[1].backdropKey, firstKey), isTrue);

    // 壳页中今天页顶栏与悬浮底栏位于 AnimatedBranches 内外且模糊半径不同，不得共享同一 BackdropKey。
    final fixtures = pageFixtures();
    final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true));
    await session.restore();
    final nav = QuickNav(memory: FileQuickNavMemory.memory(const QuickNavPrefs()));

    await tester.pumpWidget(
      CampusGlassScope(
        mode: CampusGlassMode.full,
        capped: false,
        child: SuperXdApp(
          session: session,
          backgroundPhase: .18,
          services: AppServices(quickNav: nav),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final shellLayers = tester.layers.whereType<BackdropFilterLayer>().toList();
    expect(shellLayers.length, greaterThanOrEqualTo(3));
    final nonNullKeys = shellLayers.map((l) => l.backdropKey).whereType<BackdropKey>().toSet();
    expect(nonNullKeys.length, 1, reason: '今天页顶栏双钮应共享同一个稳定 BackdropKey');
    expect(shellLayers.last.backdropKey, isNull, reason: '悬浮底栏位于 AnimatedBranches 之外，不得与分支内顶栏共用 BackdropKey');

    await tester.pumpWidget(const SizedBox());
    session.dispose();
  });

  testWidgets('BalancedText 跨实例命中全局有界 LRU 缓存，二次挂载零二分 dryLayout', (tester) async {
    debugResetBalancedTextCache();
    const sample = '把一叠大小不一的圆盘按规则全部挪到目标柱子上';

    Future<void> mountOnce() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: const Scaffold(
            body: SizedBox(width: 180, child: BalancedText(sample, style: TextStyle(fontSize: 14))),
          ),
        ),
      );
      await tester.pump();
    }

    await mountOnce();
    final firstSolves = debugBalancedTextBinarySolves;
    expect(firstSolves, greaterThan(0), reason: '首次折行应计算均衡宽度');

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();

    await mountOnce();
    expect(
      debugBalancedTextBinarySolves,
      firstSolves,
      reason: '同文本同宽二次挂载必须直接命中全局 LRU 缓存，零重复二分塑形',
    );
  });

  testWidgets('视频解析页在云雾背景下零整屏 ShaderMaskLayer、零重型 ListTile、零静息按钮动画控制器', (tester) async {
    tester.view.physicalSize = const Size(1320, 2848);
    tester.view.devicePixelRatio = 3.38;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final fixture = ToolboxFixture();
    await tester.runAsync(() async {
      await fixture.initialize();
      for (var i = 0; i < 5; i++) {
        await fixture.shortVideo.store.addHistory(
          id: 'sv$i',
          sourceUrl: Uri.parse('https://v.example.com/$i'),
          providerId: 'bugpk',
          title: '合成短视频标题第$i条用于模拟真实五条历史记录撑满屏幕',
          kind: 'video',
        );
      }
    });
    addTearDown(() => tester.runAsync(fixture.close));

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => CampusAtmosphere(phase: .18, child: child!),
        home: ShortVideoPage(runtime: fixture.runtime),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
    expect(find.byType(ListTile), findsNothing);
    expect(find.byType(AnimatedScale), findsNothing);
    expect(find.byType(AnimatedContainer), findsNothing);
    expect(math.max(1, find.textContaining('合成短视频标题').evaluate().length), greaterThanOrEqualTo(3));
  });
}
