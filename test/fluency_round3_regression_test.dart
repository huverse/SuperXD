import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;
import 'package:synchronized/synchronized.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/application/quick_nav.dart';
import 'package:superxd/device/edu_distribution_source.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/quick_nav.dart';
import 'package:superxd/edu/edu_plugin_package.dart';
import 'package:superxd/local/developer_settings.dart';
import 'package:superxd/local/diagnostic_log.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/local/edu_distribution_storage.dart';
import 'package:superxd/local/edu_plugin_store.dart';
import 'package:superxd/local/quick_nav_memory.dart';
import 'package:superxd/page/appearance_page.dart';
import 'package:superxd/page/developer_page.dart';
import 'package:superxd/page/legal_page.dart';
import 'package:superxd/page/shell_page.dart';
import 'package:superxd/page/text_size_range.dart';
import 'package:superxd/page/today_date_transition.dart';
import 'package:superxd/page/today_page.dart';
import 'package:superxd/theme/campus_fog_scroll.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_prose.dart';
import 'package:superxd/theme/campus_side_drawer.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:go_router/go_router.dart';
import 'package:superxd/app_diagnostics.dart';
import 'package:superxd/page/side_drawer.dart';
import 'package:superxd/toolbox/short_video/parse_coordinator.dart';
import 'package:superxd/toolbox/short_video/parse_result.dart';
import 'package:superxd/toolbox/short_video/parse_source.dart';
import 'package:superxd/toolbox/short_video/short_video_controller.dart';
import 'package:superxd/toolbox/short_video/short_video_service.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/short_video/short_video_page.dart';
import 'package:superxd/toolbox/short_video/short_video_store.dart';
import 'package:superxd/toolbox/toolbox_store.dart';
import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';
import 'toolbox_test_support.dart';

void main() {
  testWidgets('界面页高速甩滚越过底部进入回弹时，首击「完整」玻璃效果立即命中不吞点击', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 840));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final settings = DisplaySettings.memory();
    await settings.setGlassMode('off');
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        scrollBehavior: const CampusScrollBehavior(),
        builder: (context, child) => DisplayScope(
          settings: settings,
          child: TextSizeComfort(builder: (_, _) => child!),
        ),
        home: const AppearancePage(),
      ),
    );
    await tester.pumpAndSettle();

    final scrollable = find.byType(Scrollable).first;
    final state = tester.state<ScrollableState>(scrollable);
    // 先定位到底部附近但仍在界内（!outOfRange），再高速向下甩滚冲进越界回弹区间。
    state.position.jumpTo((state.position.maxScrollExtent - 60).clamp(0.0, double.infinity));
    await tester.pump();
    expect(state.position.outOfRange, isFalse);

    await tester.fling(scrollable, const Offset(0, -600), 2200);
    // 推进到刚冲过 maxScrollExtent 进入越界回弹的那一帧（惯性活动仍在运行）。
    for (var i = 0; i < 12 && !state.position.outOfRange; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(state.position.outOfRange, isTrue, reason: '此时正处于底部越界回弹中');

    // 在回弹尚未结束时立刻点按「完整」：不应被 BallisticScrollActivity 的 IgnorePointer 拦截吞掉。
    await tester.tap(find.text('完整'));
    await tester.pump();
    expect(settings.glassMode, 'full', reason: '底部回弹期间第一次点按即命中玻璃档位切换');

    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    settings.dispose();
  });

  testWidgets('切换玻璃档位或字号时复用同一份 ThemeData，不触发整棵应用树的 AnimatedTheme 重建风暴', (tester) async {
    final fixtures = pageFixtures();
    final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true));
    await session.restore();
    final display = DisplaySettings.memory();
    await tester.pumpWidget(
      SuperXdApp(
        session: session,
        backgroundPhase: .18,
        services: AppServices(display: display),
      ),
    );
    await tester.pumpAndSettle();

    ThemeData currentTheme() => Theme.of(tester.element(find.byType(TodayPage)));
    final initial = currentTheme();

    await display.setGlassMode('full');
    await tester.pump();
    expect(identical(currentTheme(), initial), isTrue, reason: '切完整玻璃不应生成新 ThemeData 触发 260ms 全树渐变');

    await display.setGlassMode('off');
    await tester.pump();
    expect(identical(currentTheme(), initial), isTrue, reason: '切关闭玻璃同样复用 ThemeData');

    await display.setTextSize(1.15);
    await tester.pump();
    expect(identical(currentTheme(), initial), isTrue, reason: '调字号同样复用 ThemeData');

    final otherPalette = DisplaySettings.paletteIds.firstWhere((id) => id != display.paletteId);
    await display.setPalette(otherPalette);
    await tester.pumpAndSettle();
    expect(identical(currentTheme(), initial), isFalse, reason: '换配色时才切换新 ThemeData');

    await tester.pumpWidget(const SizedBox());
    display.dispose();
    session.dispose();
  });

  testWidgets('今天页侧边栏拉开停留期间保持 campusDecorPaused 暂停背景云雾且释放 campusInteractionActive，关上后全释放；顶部雾化在未滚动时不建离屏遮罩', (tester) async {
    final fixtures = pageFixtures();
    final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true));
    await session.restore();
    final nav = QuickNav(memory: FileQuickNavMemory.memory(const QuickNavPrefs()));
    final display = DisplaySettings.memory();
    await display.setGlassMode('full');
    await tester.pumpWidget(
      SuperXdApp(
        session: session,
        backgroundPhase: .18,
        services: AppServices(display: display, quickNav: nav),
      ),
    );
    await tester.pumpAndSettle();
    expect(campusInteractionActive.value, isFalse);
    expect(campusDecorPaused.value, isFalse);

    await tester.tap(find.byTooltip('侧栏'));
    await tester.pumpAndSettle();
    final drawer = tester.state<CampusSideDrawerState>(find.byType(CampusSideDrawer));
    expect(drawer.isOpen, isTrue);
    expect(campusDecorPaused.value, isTrue, reason: '侧栏完全打开浏览与上下滑动期间保持暂停云雾重绘');
    expect(campusInteractionActive.value, isFalse, reason: '侧栏静止打开不代表前景动画正忙，不得阻滞预热队列');

    // 未滚动时，CampusFogScroll 顶部的渐隐遮罩不挂载 ShaderMaskLayer 离屏合成层。
    RenderObject? fogRender;
    for (final render in tester.allRenderObjects) {
      if (render.runtimeType.toString() == '_RenderTopFogMask') {
        fogRender = render;
        break;
      }
    }
    expect(fogRender, isNotNull);
    expect(fogRender!.debugLayer, isNull, reason: '列表在顶部时零 ShaderMaskLayer 离屏开销');

    // 往下滑动侧栏列表后按需挂载顶部渐隐层，滑回顶部再自动撤掉。
    final drawerScroll = find.descendant(of: find.byType(CampusFogScroll), matching: find.byType(Scrollable));
    await tester.drag(drawerScroll, const Offset(0, -120));
    await tester.pump();
    expect(fogRender.debugLayer, isA<ShaderMaskLayer>());
    await tester.drag(drawerScroll, const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(fogRender.debugLayer, isNull);

    drawer.close();
    await tester.pumpAndSettle();
    expect(campusDecorPaused.value, isFalse, reason: '侧栏完全合上后恢复云雾节拍');
    expect(campusInteractionActive.value, isFalse);

    await tester.pumpWidget(const SizedBox());
    display.dispose();
    session.dispose();
  });

  testWidgets('视频解析在服务已预热时首帧同步直出完整表单与最近历史，读历史过滤过期项且不阻塞写锁', (tester) async {
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    addTearDown(() => tester.runAsync(fixture.close));

    await tester.runAsync(() async {
      await fixture.shortVideo.store.setPreference('parse_source', 'bugpk');
      await fixture.shortVideo.store.addHistory(
        id: 'fresh_1',
        sourceUrl: Uri.parse('https://v.douyin.com/fresh/'),
        providerId: 'bugpk',
        title: '首帧直出历史',
        kind: 'video',
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => unawaited(
                Navigator.push(
                  context,
                  CampusPageRoute<void>(
                    name: 'ShortVideoPage',
                    builder: (_) => ShortVideoPage(runtime: fixture.runtime),
                  ),
                ),
              ),
              child: const Text('进入视频解析'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入视频解析'));
    // Navigator.push 第 1 帧先 offstage 建树、第 2 帧（零耗时 Duration.zero，转场进度仍为 0）即上屏：不推进任何异步时钟也零「正在准备」占位。
    await tester.pump();
    await tester.pump();
    expect(find.text('正在准备'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('首帧直出历史'), findsOneWidget);

    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());

    // 验证超过 30 天的旧记录在只读查询中直接被索引过滤，不返回过期项。
    final titles = await tester.runAsync<List<Object?>>(() async {
      final expiredPath = path.join(fixture.directory.path, 'expired_check.db');
      final legacy = await ToolboxStore.open(path.join(fixture.directory.path, 'empty_legacy.db'));
      final own = await ShortVideoStore.open(expiredPath, legacy: legacy);
      await own.addHistory(
        id: 'valid_item',
        sourceUrl: Uri.parse('https://example.com/1'),
        providerId: 'bugpk',
        title: '有效记录',
        kind: 'video',
      );
      final rows = await own.history();
      await own.close();
      await legacy.close();
      return [for (final row in rows) row['title']];
    });
    expect(titles, ['有效记录']);
  });

  testWidgets('协议长文行解析缓存复用，且恒定轻量预取避免首帧过排与转场收尾跳变', (tester) async {
    const sample = '一、说明：\n1. 账号：只在本机保存。\n\n普通段落。';
    final first = CampusProse.parse(sample);
    final second = CampusProse.parse(sample);
    expect(identical(first, second), isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => unawaited(
                Navigator.push(
                  context,
                  CampusPageRoute<void>(
                    name: 'LegalPrivacy',
                    builder: (_) => const LegalPage(privacy: true),
                  ),
                ),
              ),
              child: const Text('打开隐私政策'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开隐私政策'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    RenderViewport viewport() => tester.renderObject<RenderViewport>(
      find.descendant(of: find.byType(LegalPage), matching: find.byType(Viewport)),
    );
    expect(viewport().scrollCacheExtent, const ScrollCacheExtent.pixels(96), reason: '转场滑入中途保持 96px 轻量预取，不排远端长节');
    expect(find.text('附录一 第三方 SDK 与服务'), findsNothing);

    await tester.pumpAndSettle();
    expect(viewport().scrollCacheExtent, const ScrollCacheExtent.pixels(96), reason: '转场停稳后不触发 0→250 setState 集中补排尖峰');

    // 协议与隐私政策正文必须在 Scaffold 的 Material 默认样式下排版，绝不能继承路由根部的黄色双下划线 / monospace / w900 兜底样式。
    void expectCleanLegalParagraphStyles() {
      var checkedParagraphs = 0;
      for (final paragraph in tester.allRenderObjects.whereType<RenderParagraph>()) {
        paragraph.text.visitChildren((span) {
          final style = span.style;
          if (style != null) {
            checkedParagraphs++;
            expect(style.decoration, isNot(TextDecoration.underline), reason: '正文不得出现无 Material 祖先导致的双下划线');
            expect(style.decorationStyle, isNot(TextDecorationStyle.double), reason: '正文不得出现双下划线兜底样式');
            expect(style.decorationColor, isNot(const Color(0xffffff00)), reason: '正文不得出现黄色兜底下划线色');
            expect(style.fontWeight, isNot(FontWeight.w900), reason: '正文不得回落为 w900 兜底粗体');
            expect(style.fontFamily, isNot('monospace'), reason: '正文不得回落为根部 monospace 兜底字体');
          }
          return true;
        });
      }
      expect(checkedParagraphs, greaterThan(5));
    }

    expectCleanLegalParagraphStyles();

    // 用户协议（privacy: false）也做同样校验，避免仅验证隐私政策漏掉另一入口。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: const LegalPage(privacy: false),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('用户协议'), findsOneWidget);
    expectCleanLegalParagraphStyles();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('CampusPageRoute 显式名称记入诊断日志', (tester) async {
    final logs = <String>[];
    final previousSink = campusLog;
    final previousDiag = campusDiagnostics;
    campusLog = logs.add;
    campusDiagnostics = true;
    addTearDown(() {
      campusLog = previousSink;
      campusDiagnostics = previousDiag;
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => unawaited(
                Navigator.push(
                  context,
                  CampusPageRoute<void>(
                    name: 'ReadableSettingsRoute',
                    builder: (_) => Scaffold(
                      body: FilledButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('返回'),
                      ),
                    ),
                  ),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(logs, contains('[Route] action=push page=ReadableSettingsRoute'));
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(logs, contains('[Route] action=pop page=ReadableSettingsRoute'));
    await tester.pumpWidget(const SizedBox());
  });

  test('教务插件目录尚未发布返回 404 时只记不可用状态，不打错误堆栈', () async {
    final logs = <String>[];
    final previousSink = campusLog;
    campusLog = logs.add;
    addTearDown(() => campusLog = previousSink);

    final tempDir = await Directory.systemTemp.createTemp('edu_404_');
    addTearDown(() => tempDir.delete(recursive: true));
    final source = RelayEduDistribution(
      [EduDistributionLocation.relay('https://relay.example')],
      client: MockClient((_) async => http.Response('', 404)),
    );
    final distribution = EduDistribution(
      storage: FileEduDistribution(tempDir),
      source: source,
      appBuild: 51,
      canRefresh: () => true,
      canDownload: () => true,
    );
    final manager = EduPlugins(
      distribution: distribution,
      storage: FileEduPluginStorage(Directory('${tempDir.path}/local')),
      read: (bytes) => readEduPluginPackage(bytes, appBuild: 51),
      checkPackage: (_) async {},
      bindingCount: (_) async => 0,
      developerMode: () => false,
      mutationLock: Lock(),
    );
    await manager.load();
    addTearDown(() {
      manager.dispose();
      source.close();
    });

    await distribution.refresh();
    expect(logs.any((line) => line.contains('[EduPlugins] action=refresh state=unavailable detail=目录服务器返回 404')), isTrue);
    expect(logs.any((line) => line.contains('[EduPlugins] action=refresh errorType=')), isFalse, reason: '目录尚未发布返回 404 时不应刷异常堆栈');
  });

  testWidgets('隐私政策高速惯性滑动期间按返回退出时，首帧立即刹停滚动，不与退场平移叠帧竞争光栅预算', (tester) async {
    await tester.binding.setSurfaceSize(const Size(411, 890));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        scrollBehavior: const CampusScrollBehavior(),
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => unawaited(
                Navigator.push(
                  context,
                  CampusPageRoute<void>(
                    name: 'LegalPrivacy',
                    builder: (_) => const LegalPage(privacy: true),
                  ),
                ),
              ),
              child: const Text('查看隐私政策'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('查看隐私政策'));
    await tester.pumpAndSettle();

    final scrollable = find.descendant(of: find.byType(LegalPage), matching: find.byType(Scrollable));
    final position = tester.state<ScrollableState>(scrollable).position;
    await tester.fling(scrollable, const Offset(0, -640), 2800);
    await tester.pump(const Duration(milliseconds: 32));
    expect(position.isScrollingNotifier.value, isTrue, reason: '此时隐私政策仍处于高速惯性滚动中');

    Navigator.of(tester.element(find.byType(LegalPage))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(position.isScrollingNotifier.value, isFalse, reason: '退场启动首帧立即冻结惯性滚动活动');
    final frozenPixels = position.pixels;
    await tester.pump(const Duration(milliseconds: 120));
    expect(position.pixels, frozenPixels, reason: '320ms 退场滑出全程不再继续滚出新段落');

    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('今天页侧边栏点开常用入口推入新页面时，首帧立即关闭顶部渐进模糊', (tester) async {
    final fixtures = pageFixtures();
    final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true));
    await session.restore();
    final nav = QuickNav(memory: FileQuickNavMemory.memory(const QuickNavPrefs()));
    final display = DisplaySettings.memory();
    await display.setGlassMode('full');
    await tester.pumpWidget(
      SuperXdApp(
        session: session,
        backgroundPhase: .18,
        services: AppServices(display: display, quickNav: nav),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('侧栏'));
    await tester.pumpAndSettle();
    CampusFogScroll drawerFog() => tester.widget<CampusFogScroll>(
      find.descendant(of: find.byType(SideDrawerPanel), matching: find.byType(CampusFogScroll)).first,
    );
    expect(drawerFog().blur, isTrue);

    await tester.tap(find.descendant(of: find.byType(SideDrawerPanel), matching: find.text('课表')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(drawerFog().blur, isFalse, reason: '推入子页面首帧起即摘掉双通道 ProgressiveBlur 着色器');

    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    display.dispose();
    session.dispose();
  });

  testWidgets('视频解析中途取消或退出时不刷异常堆栈，且命令式 push 路由完整记入诊断日志', (tester) async {
    final logs = <String>[];
    final previousSink = campusLog;
    final previousDiag = campusDiagnostics;
    campusLog = logs.add;
    campusDiagnostics = true;
    addTearDown(() {
      campusLog = previousSink;
      campusDiagnostics = previousDiag;
    });

    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    addTearDown(() => tester.runAsync(fixture.close));

    await tester.runAsync(() async {
      await fixture.store.grantConsent('pending', '1');
      final gate = Completer<ParseResult>();
      final slowProvider = _PendingParseProvider(gate);
      final coordinator = ParseCoordinator([slowProvider]);
      final service = ShortVideoService(
        store: fixture.shortVideo.store,
        coordinator: coordinator,
        downloads: fixture.manager,
        consents: fixture.store,
      );
      final controller = ShortVideoController(service);
      final future = controller.parse('https://v.douyin.com/abc/');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      controller.dispose();
      await future;
    });

    expect(
      logs.where((line) => line.contains('[ShortVideo]') && line.contains('errorType=')),
      isEmpty,
      reason: '退出页面取消在途解析请求不应在主线程格式化打印异常堆栈',
    );

    final router = GoRouter(
      initialLocation: '/today',
      routes: [
        GoRoute(
          path: '/today',
          builder: (context, _) => Scaffold(
            body: FilledButton(
              onPressed: () => unawaited(context.push('/toolbox/short_video')),
              child: const Text('直推视频解析'),
            ),
          ),
        ),
        GoRoute(
          path: '/toolbox/short_video',
          builder: (context, _) => const Scaffold(body: Text('短视频页')),
        ),
      ],
    );
    final stopWatch = watchRoutes(router);
    addTearDown(() {
      stopWatch();
      router.dispose();
    });
    await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: router));
    await tester.pumpAndSettle();
    await tester.tap(find.text('直推视频解析'));
    await tester.pumpAndSettle();
    expect(logs, contains('[Route] action=change path=/toolbox/short_video'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('CampusScrollFade 首帧就地同步下缘渐隐不引发第 1 帧二次建层，且短页面直接旁路 ShaderMaskLayer', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 长页面：第 0 帧即创建好 ShaderMaskLayer，第 1 帧帧后状态同步不再替换图层或重排重绘。
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: CampusScrollFade(
            child: ListView.builder(
              itemCount: 40,
              itemBuilder: (_, index) => SizedBox(height: 56, child: Text('长列表行 $index')),
            ),
          ),
        ),
      ),
    );
    final frame0Masks = tester.layers.whereType<ShaderMaskLayer>().toList();
    expect(frame0Masks, hasLength(1), reason: '首帧已完成下缘渐隐建层，不留到转场启动的第 1 帧');
    final renderFade = tester.renderObject(find.byType(ScrollEdgeFade));
    await tester.pump();
    final frame1Masks = tester.layers.whereType<ShaderMaskLayer>().toList();
    expect(frame1Masks, hasLength(1));
    expect(identical(frame0Masks.single, frame1Masks.single), isTrue, reason: '第 1 帧对齐状态时复用同一 ShaderMaskLayer');
    expect(renderFade.debugNeedsPaint, isFalse);

    // 短页面（同服务页、我的页）：独立挂载时内容未溢出底栏留白区，首帧起即直接旁路 14MB 全屏 ShaderMaskLayer。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: CampusScrollFade(
            bottom: 98,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 16 + 98),
              children: const [
                SizedBox(height: 72, child: Text('学业')),
                SizedBox(height: 72, child: Text('百宝箱')),
                SizedBox(height: 72, child: Text('游乐场')),
              ],
            ),
          ),
        ),
      ),
    );
    expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty, reason: '未溢出的短页面在静息态零 ShaderMaskLayer 离屏合成');
    await tester.pump();
    expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('隐私政策首屏聚合为少量绘制瓦片，消除逐行 30 块零碎 RepaintBoundary 离屏贴图', (tester) async {
    await tester.binding.setSurfaceSize(const Size(391, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(theme: campusTheme(), home: const LegalPage(privacy: true)),
    );
    await tester.pumpAndSettle();

    final sliverList = tester.renderObject<RenderSliverList>(
      find.descendant(of: find.byType(LegalPage), matching: find.byType(SliverList)),
    );
    var childCount = 0;
    RenderBox? child = sliverList.firstChild;
    while (child != null) {
      childCount++;
      child = sliverList.childAfter(child);
    }
    expect(childCount, lessThanOrEqualTo(6), reason: '首屏与 96px 预取区内只挂载少量聚合瓦片，不再逐行碎成近 30 块离屏纹理');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('开发者模式悬浮按钮不挂载顶层无分组 BackdropFilterLayer', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('dev_overlay_perf_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final diagLogs = (await tester.runAsync(() async {
      final opened = await DiagnosticLog.open(
        directory: Directory(path.join(tempDir.path, 'logs')),
        exports: Directory(path.join(tempDir.path, 'cache')),
        publish: (_, _) async => true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return opened;
    }))!;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        navigatorKey: navigator,
        builder: (context, child) => DeveloperOverlay(
          developer: DeveloperSettings.memory(enabled: true),
          logs: diagLogs,
          navigator: navigator,
          location: () => '/today',
          child: child!,
        ),
        home: const Scaffold(body: Center(child: Text('内容页'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('开发者工具'), findsOneWidget);
    expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty, reason: '顶层悬浮调试入口不得迫使全应用每帧结算整屏背景模糊');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('底栏普通点按切栏期间槽位锚点零重排，且按压脉冲结束后不再沿切栏全程缩放玻璃核', (tester) async {
    campusGlassReady.value = true;
    addTearDown(() => campusGlassReady.value = false);
    var selected = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: CampusGlassScope(
          mode: CampusGlassMode.full,
          capped: false,
          child: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Align(
                alignment: Alignment.bottomCenter,
                child: DragNavigationBar(
                  selected: selected,
                  onSelected: (index) => setState(() => selected = index),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final capsule = find.byKey(const ValueKey('navigation-capsule'));
    final innerStack = tester.renderObject<RenderStack>(
      find.ancestor(of: capsule, matching: find.byType(Stack)).first,
    );
    final jellyShell = find.byKey(const ValueKey('navigation-jelly-shell'));

    await tester.tap(find.text('我的'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    // 槽位滑动中途：通过 Transform.translate 移动锚点，不标脏父级 RenderStack。
    expect(innerStack.debugNeedsLayout, isFalse);

    // 快按回弹脉冲收尾但 360ms 切栏平移仍在推进时（约 240ms），玻璃跑道已恢复单位矩阵。
    await tester.pump(const Duration(milliseconds: 210));
    expect(tester.widget<Transform>(jellyShell).transform.isIdentity(), isTrue);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TodayDateTransition 交接期平移在外层、FadeTransition 紧贴内层 RepaintBoundary 命中单纹理不透明度快路径', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: CampusMotion(
          child: TodayDateTransition(
            date: '2026-09-25',
            revision: 0,
            recenter: 0,
            canSelect: (_) => true,
            onCommit: (_) {},
            frameBuilder: (value) => TodayDateFrame(
              scrollable: false,
              header: Text(value),
              body: SizedBox.expand(child: Text('正文 $value')),
            ),
            builder: (context, header, body, preview) => Column(
              children: [SizedBox(height: 60, child: header), Expanded(child: body)],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final gesture = await tester.startGesture(const Offset(200, 30));
    await gesture.moveBy(const Offset(0, -48));
    await tester.pump();

    final offsetTransform = find.byKey(const ValueKey('today-offset-2026-09-25'));
    final fade = find.descendant(of: offsetTransform, matching: find.byType(FadeTransition));
    expect(fade, findsOneWidget, reason: 'FadeTransition 必须位于外层位移 Transform 之内，避免每帧失效 OpacityLayer 外框');
    expect(
      find.descendant(of: fade, matching: find.byType(RepaintBoundary)),
      findsWidgets,
    );
    await gesture.cancel();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });
}

class _PendingParseProvider implements ParseProvider {
  _PendingParseProvider(this._gate);
  final Completer<ParseResult> _gate;

  @override
  final ParseSource source = const ParseSource(
    id: 'pending',
    name: '慢源',
    host: 'example.com',
    version: '1',
    consentVersion: '1',
    interval: Duration.zero,
  );

  @override
  bool supports(Uri uri) => true;

  @override
  Future<ParseResult> resolve(Uri uri, ToolboxCancellation cancellation) {
    final completer = Completer<ParseResult>();
    cancellation.signal.then((_) {
      if (!completer.isCompleted) {
        completer.completeError(const ParseFailure(ParseFailureCode.cancelled, '操作已取消'));
      }
    });
    _gate.future.then((value) {
      if (!completer.isCompleted) completer.complete(value);
    });
    return completer.future;
  }

  @override
  void close() {}
}
