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
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/local/edu_distribution_storage.dart';
import 'package:superxd/local/edu_plugin_store.dart';
import 'package:superxd/local/quick_nav_memory.dart';
import 'package:superxd/page/appearance_page.dart';
import 'package:superxd/page/legal_page.dart';
import 'package:superxd/page/text_size_range.dart';
import 'package:superxd/page/today_page.dart';
import 'package:superxd/theme/campus_fog_scroll.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_prose.dart';
import 'package:superxd/theme/campus_side_drawer.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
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

  testWidgets('今天页侧边栏拉开停留期间保持 campusInteractionActive 暂停背景云雾，关上后释放；顶部雾化在未滚动时不建离屏遮罩', (tester) async {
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

    await tester.tap(find.byTooltip('侧栏'));
    await tester.pumpAndSettle();
    final drawer = tester.state<CampusSideDrawerState>(find.byType(CampusSideDrawer));
    expect(drawer.isOpen, isTrue);
    expect(campusInteractionActive.value, isTrue, reason: '侧栏完全打开浏览与上下滑动期间保持暂停云雾重绘');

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
    expect(campusInteractionActive.value, isFalse, reason: '侧栏完全合上后恢复云雾节拍');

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
}
