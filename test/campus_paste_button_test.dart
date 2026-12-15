import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_paste_button.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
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
    campusOverlayDepth.value = 0;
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
    expect(settledSync['id'], firstId);
    expect((settledSync['y']! as num).toDouble(), lessThan(firstY));

    // 推入新页面（含第二个 CampusPasteButton）时交接所有权，返回后归还给首页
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
    final secondSync = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
    expect(secondSync['id'], isNot(firstId));

    pasteCalls.clear();
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    final restoredSync = (pasteCalls.lastWhere((c) => c.method == 'sync').arguments as Map).cast<String, Object?>();
    expect(restoredSync['id'], firstId);
  });
}
