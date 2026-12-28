import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_paste_button.dart';
import 'package:superxd/theme/campus_side_drawer.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';

const _pasteChannel = MethodChannel('superxd/paste_button');
const _codec = StandardMethodCodec();

void main() {
  final pasteCalls = <MethodCall>[];
  String? clipboardText;

  setUp(() {
    pasteCalls.clear();
    clipboardText = null;
    campusOverlayDepth.value = 0;
    campusOverlayMountedDepth.value = 0;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_pasteChannel, (call) async {
      pasteCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        return clipboardText == null ? null : <String, Object?>{'text': clipboardText};
      }
      return null;
    });
  });

  tearDown(() {
    debugCampusOhosOverride = null;
    CampusPasteButton.debugResetOhosLabel();
    campusOverlayDepth.value = 0;
    campusOverlayMountedDepth.value = 0;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_pasteChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> dispatchNativePaste(Map<String, Object?> payload) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    await messenger.handlePlatformMessage(
      _pasteChannel.name,
      _codec.encodeMethodCall(MethodCall('pasted', payload)),
      (_) {},
    );
  }

  testWidgets('非鸿蒙平台走标准 Clipboard.getData 并在空剪贴板弹出轻提示', (tester) async {
    debugCampusOhosOverride = false;
    final pasted = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: Center(child: CampusPasteButton(onPasted: pasted.add)),
        ),
      ),
    );
    await tester.pump();
    expect(pasteCalls, isEmpty);

    await tester.tap(find.text('粘贴'));
    await tester.pump();
    expect(pasted, isEmpty);
    expect(find.text('剪贴板里没有文字'), findsOneWidget);

    clipboardText = 'https://v.douyin.com/demo/';
    await tester.tap(find.text('粘贴'));
    await tester.pump();
    expect(pasted, ['https://v.douyin.com/demo/']);
    expect(pasteCalls, isEmpty);
  });

  testWidgets('鸿蒙平台同步视觉胶囊坐标与不透明底色，并正确处理粘贴、浮层遮挡、禁用与离开视口', (tester) async {
    debugCampusOhosOverride = true;
    final pasted = <String>[];
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var enabled = true;
    late StateSetter setHostState;

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          appBar: AppBar(title: const Text('视频解析')),
          body: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return ListView(
                controller: controller,
                children: [
                  const SizedBox(height: 80),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 20),
                      child: CampusPasteButton(
                        enabled: enabled,
                        onPasted: pasted.add,
                      ),
                    ),
                  ),
                  const SizedBox(height: 1200),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final syncs = pasteCalls.where((c) => c.method == 'sync').toList();
    expect(syncs, hasLength(1));
    final args = (syncs.last.arguments as Map).cast<String, Object?>();
    final id = args['id']! as String;
    expect(args['visible'], isTrue);
    expect((args['width']! as num) >= 48, isTrue);
    expect((args['height']! as num) >= 32, isTrue);
    expect(args['fontSize'], CampusFontSize.body);
    expect(((args['fontColor']! as int) >> 24) & 0xFF, 0xFF);
    expect(((args['bgColor']! as int) >> 24) & 0xFF, 0xFF);

    // 原生回传匹配 id 的剪贴板内容时直达 onPasted；不匹配 id 忽略
    await dispatchNativePaste({'id': 'other_id', 'text': 'ignored'});
    await dispatchNativePaste({'id': id, 'text': 'https://b23.tv/demo'});
    await tester.pump();
    expect(pasted, ['https://b23.tv/demo']);

    // 空文本与系统拒权各自弹出明确轻提示
    await dispatchNativePaste({'id': id, 'text': ''});
    await tester.pump();
    expect(find.text('剪贴板里没有文字'), findsOneWidget);

    await dispatchNativePaste({'id': id, 'error': 'AUTH_FAILED'});
    await tester.pump();
    expect(find.text('无法读取剪贴板，请长按输入框或使用输入法粘贴'), findsOneWidget);

    // 浮层盖上来时撤下原生叠加，浮层消失后恢复
    pasteCalls.clear();
    campusOverlayDepth.value = 1;
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);

    pasteCalls.clear();
    campusOverlayDepth.value = 0;
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['sync']);

    // 禁用时撤下，重新启用时恢复
    pasteCalls.clear();
    setHostState(() => enabled = false);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);

    pasteCalls.clear();
    setHostState(() => enabled = true);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['sync']);

    // 滚出顶栏安全区后自动撤下，滚回后恢复
    pasteCalls.clear();
    controller.jumpTo(400);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);

    pasteCalls.clear();
    controller.jumpTo(0);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['sync']);

    // 页面卸载时发送 hide
    pasteCalls.clear();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);
  });

  testWidgets('鸿蒙滚动期间暂撤叠加、停稳后按新坐标恢复，且多页栈式所有权正常切换与归还', (tester) async {
    debugCampusOhosOverride = true;
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        theme: campusTheme(),
        home: Scaffold(
          appBar: AppBar(title: const Text('首页')),
          body: ListView(
            children: [
              const SizedBox(height: 160),
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 24),
                  child: CampusPasteButton(onPasted: (_) {}),
                ),
              ),
              const SizedBox(height: 1200),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final initialSync = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
    final firstId = initialSync['id']! as String;
    final firstY = (initialSync['y']! as num).toDouble();

    // 手指拖动滚动中立即撤下原生叠加，松手停稳后按新坐标重新挂载
    pasteCalls.clear();
    final gesture = await tester.startGesture(const Offset(300, 400));
    await gesture.moveBy(const Offset(0, -60));
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), contains('hide'));

    pasteCalls.clear();
    await gesture.up();
    await tester.pumpAndSettle();
    final settledSync = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
    final settledId = settledSync['id']! as String;
    expect(settledId, isNot(firstId));
    expect((settledSync['y']! as num).toDouble(), lessThan(firstY));

    // 推入新页面（含第二个 CampusPasteButton）时交接所有权，返回后归还给首页并轮换新令牌
    pasteCalls.clear();
    navigatorKey.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('次页')),
          body: Padding(
            padding: const EdgeInsets.only(top: 80, left: 24),
            child: CampusPasteButton(onPasted: (_) {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      pasteCalls.any((c) => c.method == 'hide' && ((c.arguments as Map)['id'] == settledId)),
      isTrue,
      reason: '次页接管所有权时须立即撤下首页旧粘贴按钮',
    );
    final secondSync = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
    final secondId = secondSync['id']! as String;
    expect(secondId, isNot(settledId));

    pasteCalls.clear();
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    final restoredSync = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
    expect(restoredSync['id'], isNot(secondId));
    expect(restoredSync['id'], isNot(settledId));
  });

  testWidgets('鸿蒙弹层、弹窗与菜单关闭动画期间保持撤下不提前闪白，彻底退场后才恢复原生叠加', (tester) async {
    debugCampusOhosOverride = true;
    final navigatorKey = GlobalKey<NavigatorState>();
    late BuildContext pageContext;
    final menuKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        theme: campusTheme(),
        home: Scaffold(
          appBar: AppBar(title: const Text('视频解析')),
          body: Builder(
            builder: (context) {
              pageContext = context;
              return Padding(
                padding: const EdgeInsets.fromLTRB(20, 80, 20, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CampusPasteButton(onPasted: (_) {}),
                    const SizedBox(height: 16),
                    OutlinedButton(
                      key: menuKey,
                      onPressed: () {},
                      child: const Text('锚点'),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(pasteCalls.where((c) => c.method == 'sync'), hasLength(1));

    // 1) 真实底部弹层（showCampusSheet）：打开撤下；关闭第 0 帧 campusOverlayDepth 已归 0，
    //    但退场动画与暗色遮罩尚未消失（campusOverlayMountedDepth == 1），期间绝不可提前 sync 闪白！
    pasteCalls.clear();
    final sheetFuture = showCampusSheet<void>(
      context: pageContext,
      builder: (_) => const CampusSheetPanel(child: SizedBox(height: 200, child: Text('解析设置'))),
    );
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);
    await tester.pumpAndSettle();
    expect(campusOverlayDepth.value, 1);
    expect(campusOverlayMountedDepth.value, 1);

    pasteCalls.clear();
    navigatorKey.currentState!.pop();
    await tester.pump();
    // didPop 立即归零 campusOverlayDepth（供玻璃栏恢复），但退场期间 mountedDepth 仍为 1。
    expect(campusOverlayDepth.value, 0);
    expect(campusOverlayMountedDepth.value, 1);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(pasteCalls.where((c) => c.method == 'sync'), isEmpty, reason: '弹层退场动画与暗色遮罩仍在屏时禁止提前挂载原生粘贴按钮');

    await tester.pumpAndSettle();
    await sheetFuture;
    expect(campusOverlayMountedDepth.value, 0);
    expect(pasteCalls.map((c) => c.method), ['sync']);

    // 2) 真实弹窗（CampusDialogRoute）：同样在退场动画完成后才恢复原生叠加。
    pasteCalls.clear();
    final dialogFuture = navigatorKey.currentState!.push<void>(
      CampusDialogRoute<void>(
        context: pageContext,
        builder: (_) => const AlertDialog(content: Text('确认弹窗')),
      ),
    );
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);
    await tester.pumpAndSettle();

    pasteCalls.clear();
    navigatorKey.currentState!.pop();
    await tester.pump(const Duration(milliseconds: 80));
    expect(campusOverlayDepth.value, 0);
    expect(campusOverlayMountedDepth.value, 1);
    expect(pasteCalls.where((c) => c.method == 'sync'), isEmpty);

    await tester.pumpAndSettle();
    await dialogFuture;
    expect(campusOverlayMountedDepth.value, 0);
    expect(pasteCalls.map((c) => c.method), ['sync']);

    // 3) 真实下拉菜单（showCampusMenu）：关闭动画期间不提前穿模，结束后恢复。
    pasteCalls.clear();
    final menuFuture = showCampusMenu<int>(
      menuKey.currentContext!,
      items: const [CampusMenuItem(value: 1, label: '自动')],
    );
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);
    await tester.pumpAndSettle();

    pasteCalls.clear();
    navigatorKey.currentState!.pop();
    await tester.pump(const Duration(milliseconds: 80));
    expect(campusOverlayDepth.value, 0);
    expect(campusOverlayMountedDepth.value, 1);
    expect(pasteCalls.where((c) => c.method == 'sync'), isEmpty);

    await tester.pumpAndSettle();
    await menuFuture;
    expect(campusOverlayMountedDepth.value, 0);
    expect(pasteCalls.map((c) => c.method), ['sync']);

    // 4) 嵌套浮层（弹层内开弹窗）：关弹窗后仍受外层弹层保护，两层都退场完毕才恢复。
    pasteCalls.clear();
    final outerSheet = showCampusSheet<void>(
      context: pageContext,
      builder: (_) => const CampusSheetPanel(child: SizedBox(height: 180, child: Text('外层弹层'))),
    );
    await tester.pumpAndSettle();
    final innerDialog = navigatorKey.currentState!.push<void>(
      CampusDialogRoute<void>(
        context: pageContext,
        builder: (_) => const AlertDialog(content: Text('内层弹窗')),
      ),
    );
    await tester.pumpAndSettle();
    expect(campusOverlayMountedDepth.value, 2);

    pasteCalls.clear();
    navigatorKey.currentState!.pop(); // 关内层弹窗
    await tester.pumpAndSettle();
    await innerDialog;
    expect(campusOverlayMountedDepth.value, 1);
    expect(pasteCalls.where((c) => c.method == 'sync'), isEmpty);

    navigatorKey.currentState!.pop(); // 关外层弹层
    await tester.pump(const Duration(milliseconds: 100));
    expect(pasteCalls.where((c) => c.method == 'sync'), isEmpty);
    await tester.pumpAndSettle();
    await outerSheet;
    expect(campusOverlayMountedDepth.value, 0);
    expect(pasteCalls.map((c) => c.method), ['sync']);
  });

  testWidgets('鸿蒙占位按钮对齐原生线性粘贴图标与实底色，非鸿蒙保持标准图标不变', (tester) async {
    debugCampusOhosOverride = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          appBar: AppBar(title: const Text('视频解析')),
          body: Padding(
            padding: const EdgeInsets.only(top: 80, left: 20),
            child: CampusPasteButton(onPasted: (_) {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(OhosPasteGlyph), findsOneWidget);
    expect(find.byType(CampusIcon), findsNothing);
    final syncArgs = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
    final box = tester.widget<DecoratedBox>(
      find.descendant(of: find.byType(CampusPasteButton), matching: find.byType(DecoratedBox)).first,
    );
    final shape = box.decoration as ShapeDecoration;
    expect(shape.color?.toARGB32(), syncArgs['bgColor']);

    // 非鸿蒙平台保持原 Lucide CampusIcon(CampusIcons.paste)，不使用鸿蒙占位图标。
    debugCampusOhosOverride = false;
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: campusTheme(),
        home: Scaffold(
          body: Center(child: CampusPasteButton(onPasted: (_) {})),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(OhosPasteGlyph), findsNothing);
    expect(find.byType(CampusIcon), findsOneWidget);
  });

  testWidgets('鸿蒙 Offstage / SliverOffstage / Opacity / IndexedStack / TickerMode 离屏绝不残留幽灵按钮', (tester) async {
    debugCampusOhosOverride = true;
    var sliverHidden = true;
    var offstageHidden = false;
    var opacity = 1.0;
    var stackIndex = 0;
    var tickerOn = true;
    late StateSetter setHostState;
    // 故意复用缓存子树，验证父级仅切换 SliverOffstage/Offstage 而不重建 CampusPasteButton 时也能 0 帧延迟撤下与恢复。
    final cachedSliverButton = Padding(
      padding: const EdgeInsets.fromLTRB(20, 80, 20, 0),
      child: CampusPasteButton(onPasted: (_) {}),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          appBar: AppBar(title: const Text('电影院')),
          body: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return CustomScrollView(
                slivers: [
                  SliverOffstage(
                    offstage: sliverHidden,
                    sliver: SliverToBoxAdapter(
                      child: Offstage(
                        offstage: offstageHidden,
                        child: Opacity(
                          opacity: opacity,
                          child: TickerMode(
                            enabled: tickerOn,
                            child: IndexedStack(
                              index: stackIndex,
                              children: [
                                cachedSliverButton,
                                const SizedBox(height: 80),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 初始 SliverOffstage(offstage: true) 绝不触发 sync（复现真机影院找片页幽灵 PasteButton）。
    expect(pasteCalls.where((c) => c.method == 'sync'), isEmpty);

    // 切到解析段：立即 sync
    setHostState(() => sliverHidden = false);
    await tester.pump();
    expect(pasteCalls.where((c) => c.method == 'sync'), hasLength(1));

    // 切回找片段（仅 SliverOffstage 变 true，按钮自身未重建）：立即 hide
    pasteCalls.clear();
    setHostState(() => sliverHidden = true);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);

    // 恢复可见后测试 Offstage、Opacity、IndexedStack、TickerMode
    pasteCalls.clear();
    setHostState(() => sliverHidden = false);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['sync']);

    pasteCalls.clear();
    setHostState(() => offstageHidden = true);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);

    pasteCalls.clear();
    setHostState(() => offstageHidden = false);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['sync']);

    pasteCalls.clear();
    setHostState(() => opacity = 0.5);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);

    pasteCalls.clear();
    setHostState(() => opacity = 1.0);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['sync']);

    pasteCalls.clear();
    setHostState(() => stackIndex = 1);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);

    pasteCalls.clear();
    setHostState(() => stackIndex = 0);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['sync']);

    pasteCalls.clear();
    setHostState(() => tickerOn = false);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);

    pasteCalls.clear();
    setHostState(() => tickerOn = true);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['sync']);
  });

  testWidgets('鸿蒙嵌套 Scrollable（外层横滑 PageView + 内层竖滑 ListView）不浮盖顶部标签栏且横滑即撤下', (tester) async {
    debugCampusOhosOverride = true;
    final pageController = PageController(initialPage: 1);
    final listController = ScrollController();
    addTearDown(() {
      pageController.dispose();
      listController.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          appBar: AppBar(title: const Text('扩展管理')),
          body: Column(
            children: [
              // 模拟顶部 48dp CampusTabs 栏
              const SizedBox(height: 48, child: Center(child: Text('规则标签栏'))),
              Expanded(
                child: PageView(
                  controller: pageController,
                  children: [
                    const Center(child: Text('已安装')),
                    ListView(
                      controller: listController,
                      children: [
                        const SizedBox(height: 40),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 20),
                            child: CampusPasteButton(onPasted: (_) {}),
                          ),
                        ),
                        const SizedBox(height: 1200),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(pasteCalls.where((c) => c.method == 'sync'), hasLength(1));

    // 竖向上滚 50dp：按钮尚未出 AppBar，但已越过 ListView 视口顶沿（贴近/进入 48dp 标签栏区域），必须立即撤下！
    pasteCalls.clear();
    listController.jumpTo(50);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);

    // 滚回列表视口内后恢复
    pasteCalls.clear();
    listController.jumpTo(0);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['sync']);

    // 外层 PageView 横向拖滑期间立即隐藏，拖过半屏（测试视口宽 800dp）落到相邻页（第 0 页）后继续保持隐藏
    pasteCalls.clear();
    final gesture = await tester.startGesture(const Offset(100, 320));
    await gesture.moveBy(const Offset(120, 0));
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), contains('hide'));

    pasteCalls.clear();
    await gesture.moveBy(const Offset(420, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(pageController.page, closeTo(0, 0.01));
    expect(pasteCalls.where((c) => c.method == 'sync'), isEmpty);

    // 切回第 1 页并停稳后自动恢复 sync
    pasteCalls.clear();
    pageController.jumpToPage(1);
    await tester.pumpAndSettle();
    expect(pasteCalls.where((c) => c.method == 'sync'), hasLength(1));
  });

  testWidgets('鸿蒙动态布局位移 0 帧延迟跟位不重影，且空闲时零帧调度', (tester) async {
    debugCampusOhosOverride = true;
    var extraBannerHeight = 0.0;
    late StateSetter setHostState;

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          appBar: AppBar(title: const Text('解析')),
          body: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return Padding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(height: extraBannerHeight),
                    CampusPasteButton(onPasted: (_) {}),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse, reason: '空闲态绝不能持续调度帧');
    final y0 = ((pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map)['y']! as num).toDouble();

    // 上方横幅突然增高 64dp（模拟多行输入框撑开或提示条出现）：单帧即同步新 y，无须手触或滚动
    pasteCalls.clear();
    setHostState(() => extraBannerHeight = 64.0);
    await tester.pump();
    final y1 = ((pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map)['y']! as num).toDouble();
    expect(y1 - y0, closeTo(64.0, 0.5));
    expect(tester.binding.hasScheduledFrame, isFalse, reason: '同步完新坐标后应立即回到零帧空闲');
  });

  testWidgets('鸿蒙智能所有权仲裁：离屏或禁用按钮不得抢占在屏按钮，切换后平滑交接', (tester) async {
    debugCampusOhosOverride = true;
    final pastedA = <String>[];
    final pastedB = <String>[];
    var bOffstage = true;
    var bEnabled = true;
    late StateSetter setHostState;

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          appBar: AppBar(title: const Text('仲裁测试')),
          body: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return Padding(
                padding: const EdgeInsets.fromLTRB(20, 40, 20, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CampusPasteButton(onPasted: pastedA.add),
                    const SizedBox(height: 16),
                    Offstage(
                      offstage: bOffstage,
                      child: CampusPasteButton(enabled: bEnabled, onPasted: pastedB.add),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final idA = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map)['id']! as String;
    await dispatchNativePaste({'id': idA, 'text': 'hello-A'});
    expect(pastedA, ['hello-A']);

    // 即使 B 在屏但被禁用，依然不得抢走 A 的所有权
    pasteCalls.clear();
    setHostState(() {
      bOffstage = false;
      bEnabled = false;
    });
    await tester.pump();
    expect(pasteCalls, isEmpty);

    // B 启用后接管所有权（先撤 A 再 sync B）
    pasteCalls.clear();
    setHostState(() => bEnabled = true);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide', 'sync']);
    expect((pasteCalls.first.arguments as Map)['id'], idA);
    final idB = (pasteCalls.last.arguments as Map)['id']! as String;
    expect(idB, isNot(idA));

    // B 回到离屏后，A 收回所有权并轮换新令牌，避免 A→B→A 期间在途旧回传误投递
    pasteCalls.clear();
    setHostState(() => bOffstage = true);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide', 'sync']);
    expect((pasteCalls.first.arguments as Map)['id'], idB);
    final idA2 = (pasteCalls.last.arguments as Map)['id']! as String;
    expect(idA2, isNot(idB));
    expect(idA2, isNot(idA));

    await dispatchNativePaste({'id': idA, 'text': 'stale-A'});
    await dispatchNativePaste({'id': idB, 'text': 'stale-B'});
    expect(pastedA, ['hello-A']);
    expect(pastedB, isEmpty);

    await dispatchNativePaste({'id': idA2, 'text': 'fresh-A'});
    expect(pastedA, ['hello-A', 'fresh-A']);
  });

  testWidgets('鸿蒙退后台立即同步撤下、切回前台恢复，侧栏滑出隐藏，并按 1.3x 封顶传递缩放字号', (tester) async {
    debugCampusOhosOverride = true;
    final drawerKey = GlobalKey<CampusSideDrawerState>();
    var scale = 1.2;
    late StateSetter setHostState;

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          setHostState = setState;
          return MaterialApp(
            theme: campusTheme(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: CampusSideDrawer(
              key: drawerKey,
              drawer: const SizedBox(width: 240),
              child: Scaffold(
                appBar: AppBar(title: const Text('测试')),
                body: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 40, 20, 0),
                  child: CampusPasteButton(onPasted: (_) {}),
                ),
              ),
            ),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    // CampusFontSize.body = 16，1.2x = 19.2 → 0.1vp 精度对齐 Flutter 渲染字号
    expect((pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map)['fontSize'], closeTo(19.2, 0.01));

    // 2.0x 超大字号封顶 1.3x（16 * 1.3 = 20.8 → 0.1vp 精度对齐 Flutter 渲染字号），与占位按钮 MediaQuery.withClampedTextScaling 一致
    pasteCalls.clear();
    setHostState(() => scale = 2.0);
    await tester.pump();
    expect((pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map)['fontSize'], closeTo(20.8, 0.01));

    // 侧栏展开时自动隐藏，合拢后恢复
    pasteCalls.clear();
    drawerKey.currentState!.open();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(pasteCalls.map((c) => c.method), contains('hide'));
    await tester.pumpAndSettle();

    pasteCalls.clear();
    drawerKey.currentState!.close();
    await tester.pumpAndSettle();
    expect(pasteCalls.map((c) => c.method), ['sync']);

    // 应用切后台不等待下一帧即同步撤下，后台迟到粘贴事件被拒绝；回前台后轮换新令牌恢复正常
    final beforeBgId = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map)['id']! as String;
    pasteCalls.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(pasteCalls.map((c) => c.method), ['hide']);
    await dispatchNativePaste({'id': beforeBgId, 'text': 'bg-stale'});

    pasteCalls.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['sync']);
    final afterBgId = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map)['id']! as String;
    expect(afterBgId, isNot(beforeBgId));
  });

  testWidgets('鸿蒙 PageView 切换 physics 替换 ScrollPosition 后仍监听横滑隐藏，且防窥遮罩隐藏粘贴按钮', (tester) async {
    debugCampusOhosOverride = true;
    final pasted = <String>[];
    final controller = PageController(initialPage: 1);
    var locked = true;
    late StateSetter setHostState;
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          appBar: AppBar(title: const Text('扩展')),
          body: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return PageView(
                controller: controller,
                physics: locked ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
                children: [
                  const Center(child: Text('规则')),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 40, 20, 0),
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: CampusPasteButton(onPasted: pasted.add),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final firstId = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map)['id']! as String;

    // 切换 physics（模拟 AnimeExtensionsPage 刷新结束后解锁横滑），Flutter 替换 ScrollPosition。
    setHostState(() => locked = false);
    await tester.pump();

    // 紧接着横滑 PageView：必须立即识别新 ScrollPosition 的滚动并撤下原生按钮。
    pasteCalls.clear();
    final drag = await tester.startGesture(const Offset(100, 320));
    await drag.moveBy(const Offset(120, 0));
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), contains('hide'));
    await drag.moveBy(const Offset(-120, 0));
    await drag.up();
    await tester.pumpAndSettle();

    // A→隐藏→A 后轮换令牌，旧令牌在途回调丢弃、新令牌生效。
    final secondId = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map)['id']! as String;
    expect(secondId, isNot(firstId));
    await dispatchNativePaste({'id': firstId, 'text': 'stale-after-scroll'});
    expect(pasted, isEmpty);
    await dispatchNativePaste({'id': secondId, 'text': 'fresh-after-scroll'});
    expect(pasted, ['fresh-after-scroll']);

    // 防窥遮罩开启时立即撤下，关闭后恢复。
    pasteCalls.clear();
    campusPrivacyMaskDepth.value = 1;
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['hide']);
    pasteCalls.clear();
    campusPrivacyMaskDepth.value = 0;
    await tester.pump();
    expect(pasteCalls.map((c) => c.method), ['sync']);
  });

  testWidgets('鸿蒙同步当前应用字体键（maple/serif/system）并在切换字体时重发 sync，占位按钮按自然行高居中', (tester) async {
    debugCampusOhosOverride = true;
    String? activeFont = 'Maple Mono NF CN';
    late StateSetter setHostState;

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          setHostState = setState;
          return MaterialApp(
            theme: campusTheme(fontFamily: activeFont),
            home: Scaffold(
              appBar: AppBar(title: const Text('视频解析')),
              body: Padding(
                padding: const EdgeInsets.fromLTRB(20, 40, 20, 0),
                child: CampusPasteButton(onPasted: (_) {}),
              ),
            ),
          );
        },
      ),
    );
    await tester.pumpAndSettle();

    // 1) 默认 Maple Mono NF CN：同步 fontFamily='maple'，占位文字清除 outlinedButtonTheme 的 height: 1.25
    final mapleArgs = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
    expect(mapleArgs['fontFamily'], 'maple');
    final pasteText = tester.widget<Text>(
      find.descendant(of: find.byType(CampusPasteButton), matching: find.text('粘贴')),
    );
    expect(pasteText.style?.fontFamily, 'Maple Mono NF CN');
    expect(pasteText.style?.height, isNull);
    final outlined = tester.widget<OutlinedButton>(
      find.descendant(of: find.byType(CampusPasteButton), matching: find.byType(OutlinedButton)),
    );
    expect(outlined.style?.textStyle?.resolve(const <WidgetState>{})?.height, isNull);

    // 2) 切换为 Noto Serif SC：MaterialApp AnimatedTheme 落定后签名变化自动重发 sync(fontFamily='serif')
    pasteCalls.clear();
    setHostState(() => activeFont = 'Noto Serif SC');
    await tester.pumpAndSettle();
    final serifSyncs = pasteCalls.where((c) => c.method == 'sync').toList();
    expect(serifSyncs, hasLength(1));
    expect((serifSyncs.last.arguments as Map)['fontFamily'], 'serif');

    // 3) 切换为系统字体：重发 sync(fontFamily='system')
    pasteCalls.clear();
    setHostState(() => activeFont = null);
    await tester.pumpAndSettle();
    final sysSyncs = pasteCalls.where((c) => c.method == 'sync').toList();
    expect(sysSyncs, hasLength(1));
    expect((sysSyncs.last.arguments as Map)['fontFamily'], 'system');
  });

  testWidgets('鸿蒙按原生本地化文案（中/英/法）与真实字体 1.0×/1.3× 量宽对齐，弹层开合与退栈重入尺寸零漂移', (tester) async {
    debugCampusOhosOverride = true;
    final mapleLoader = FontLoader('Maple Mono NF CN')
      ..addFont(Future.value(ByteData.sublistView(File('assets/fonts/maple_mono_nf_cn_medium.ttf').readAsBytesSync())));
    final serifLoader = FontLoader('Noto Serif SC')
      ..addFont(Future.value(ByteData.sublistView(File('font_packs/noto_serif_sc_medium-02c86556249e.ttf').readAsBytesSync())));
    await mapleLoader.load();
    await serifLoader.load();

    String nativeLabel = '粘贴';
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_pasteChannel, (call) async {
      pasteCalls.add(call);
      if (call.method == 'sync') return nativeLabel;
      return null;
    });

    final cases = <(String label, String? fontFamily, String fontKey, double scale)>[
      for (final label in ['粘贴', 'Paste', 'Coller'])
        for (final font in <(String?, String)>[
          ('Maple Mono NF CN', 'maple'),
          ('Noto Serif SC', 'serif'),
          (null, 'system'),
        ])
          for (final scale in [1.0, 1.3])
            (label, font.$1, font.$2, scale),
    ];

    for (final (label, fontFamily, fontKey, scale) in cases) {
      CampusPasteButton.debugResetOhosLabel();
      nativeLabel = label;
      pasteCalls.clear();
      final pasted = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('$label-$fontKey-$scale'),
          theme: campusTheme(fontFamily: fontFamily),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            appBar: AppBar(title: const Text('视频解析')),
            body: Padding(
              padding: const EdgeInsets.fromLTRB(20.34, 40.66, 20, 0),
              child: Wrap(
                spacing: 8,
                children: [CampusPasteButton(onPasted: pasted.add)],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Flutter 占位按钮已切换到与原生一致的文案，且按 0.1 精度上报坐标与宽度。
      expect(find.descendant(of: find.byType(CampusPasteButton), matching: find.text(label)), findsOneWidget);
      final settled = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
      expect(settled['label'], label);
      expect(settled['fontFamily'], fontKey);
      expect(settled['x'], closeTo(20.3, 0.05));
      expect(settled['fontSize'], closeTo(((CampusFontSize.body * scale) * 10).round() / 10, 0.05));

      // 用真实字体测量单行文字宽度，确保 ArkUI PasteButton 可用文字区（width - 38vp）留足余量、绝不截断或换行。
      final painter = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(fontFamily: fontFamily, fontSize: CampusFontSize.body, fontWeight: FontWeight.w500),
        ),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.linear(scale),
        maxLines: 1,
      )..layout();
      final syncedWidth = (settled['width']! as num).toDouble();
      final nativeAvailableTextWidth = syncedWidth - 38.0;
      expect(
        nativeAvailableTextWidth,
        greaterThanOrEqualTo(painter.width + 7.5),
        reason: 'label=$label font=$fontKey scale=$scale syncedWidth=$syncedWidth textWidth=${painter.width}',
      );
      painter.dispose();

      // 弹层开合（原生撤下/重挂）前后胶囊位置、尺寸、字号、字体与文案完全不变。
      pasteCalls.clear();
      campusOverlayDepth.value = 1;
      campusOverlayMountedDepth.value = 1;
      await tester.pump();
      expect(pasteCalls.map((c) => c.method), ['hide']);

      pasteCalls.clear();
      campusOverlayDepth.value = 0;
      campusOverlayMountedDepth.value = 0;
      await tester.pump();
      final afterSheet = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
      for (final field in ['x', 'y', 'width', 'height', 'fontSize', 'fontFamily', 'label']) {
        expect(afterSheet[field], settled[field], reason: 'sheet toggle drift on $field ($label/$fontKey/$scale)');
      }

      // 推入/退栈新路由后重新露出，胶囊几何与文案依然完全一致且授权粘贴生效。
      pasteCalls.clear();
      final nav = Navigator.of(tester.element(find.byType(CampusPasteButton)));
      nav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('二级页'))));
      await tester.pumpAndSettle();
      expect(pasteCalls.any((c) => c.method == 'hide'), isTrue);

      pasteCalls.clear();
      nav.pop();
      await tester.pumpAndSettle();
      final afterPop = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
      for (final field in ['x', 'y', 'width', 'height', 'fontSize', 'fontFamily', 'label']) {
        expect(afterPop[field], settled[field], reason: 'route pop drift on $field ($label/$fontKey/$scale)');
      }
      await dispatchNativePaste({'id': afterPop['id']! as String, 'text': 'ok-$label-$fontKey'});
      expect(pasted, ['ok-$label-$fontKey']);
    }

    // 运行中系统语言切换（didChangeLocales）：法语 -> 英语立即重测并同步新文案与新宽度。
    await tester.binding.setLocale('fr', 'FR');
    addTearDown(() => tester.binding.setLocale('en', 'US'));
    CampusPasteButton.debugResetOhosLabel();
    nativeLabel = 'Coller';
    pasteCalls.clear();
    await tester.pumpWidget(
      MaterialApp(
        key: const ValueKey('locale-switch'),
        theme: campusTheme(fontFamily: 'Maple Mono NF CN'),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: Scaffold(
          appBar: AppBar(title: const Text('视频解析')),
          body: Padding(
            padding: const EdgeInsets.fromLTRB(20, 40, 20, 0),
            child: Wrap(children: [CampusPasteButton(onPasted: (_) {})]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final frenchWidth = ((pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map)['width']! as num).toDouble();

    nativeLabel = 'Paste';
    pasteCalls.clear();
    await tester.binding.setLocale('en', 'US');
    await tester.pumpAndSettle();
    final englishSync = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
    expect(englishSync['label'], 'Paste');
    expect((englishSync['width']! as num).toDouble(), lessThan(frenchWidth));
    expect(find.descendant(of: find.byType(CampusPasteButton), matching: find.text('Paste')), findsOneWidget);
  });
}
