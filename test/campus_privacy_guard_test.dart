import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const methods = MethodChannel('superxd/anti_peep');
  const events = MethodChannel('superxd/anti_peep_events');
  final calls = <String>[];

  Future<void> emit(String event) async {
    await messenger.handlePlatformMessage(events.name, const StandardMethodCodec().encodeSuccessEnvelope(event), (_) {});
  }

  Future<void> send(WidgetTester tester, String event) async {
    await emit(event);
    await tester.pump();
  }

  Widget page(Widget child) => MaterialApp(theme: campusTheme(), home: Scaffold(body: child));

  setUp(() {
    debugCampusOhosOverride = true;
    calls.clear();
    for (final channel in [methods, events]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return true;
      });
    }
  });

  tearDown(() {
    debugCampusOhosOverride = null;
    for (final channel in [methods, events]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    expect(campusPrivacyMaskDepth.value, 0);
  });

  testWidgets('防窥只切换遮罩，原有元素与输入保留，指针、读屏和焦点随遮罩隔离后恢复', (tester) async {
    final semantics = tester.ensureSemantics();
    final focus = FocusNode();
    addTearDown(focus.dispose);
    var taps = 0;
    Widget tree(bool enabled) => page(CampusPrivacyGuard(
      enabled: enabled,
      child: Column(
        children: [
          TextField(focusNode: focus),
          TextButton(onPressed: () => taps++, child: const Text('私密操作')),
        ],
      ),
    ));

    await tester.pumpWidget(tree(false));
    await tester.enterText(find.byType(TextField), '合成内容');
    await tester.pump();
    final field = tester.element(find.byType(TextField));
    final state = tester.state(find.byType(TextField));
    expect(calls, isEmpty);
    await tester.pumpWidget(tree(true));
    expect(focus.hasFocus, isTrue);
    expect(find.semantics.byLabel('私密操作'), findsOneWidget);
    await send(tester, 'hide');
    expect(tester.element(find.byType(TextField)), same(field));
    expect(focus.hasFocus, isFalse);
    expect(focus.canRequestFocus, isFalse);
    expect(find.semantics.byLabel('私密操作'), findsNothing);
    expect(find.semantics.byLabel('继续查看'), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.text('私密操作')));
    expect(taps, 0);
    await send(tester, 'pass');
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    expect(find.text('合成内容'), findsOneWidget);
    expect(find.semantics.byLabel('私密操作'), findsOneWidget);
    await tester.tap(find.text('私密操作'));
    expect(taps, 1);
    await send(tester, 'hide');
    await tester.pumpWidget(tree(false));
    expect(tester.element(find.byType(TextField)), same(field));
    expect(tester.state(find.byType(TextField)), same(state));
    expect(find.text('已开启防窥遮罩'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    semantics.dispose();
  });

  for (final beforeHide in [true, false]) {
    testWidgets('防窥信号${beforeHide ? '之前' : '之后至上屏前'}按住解锁，解除遮罩后须重新点击', (tester) async {
      var unlocks = 0;
      await tester.pumpWidget(page(CampusPrivacyGuard(
        child: Center(child: FilledButton(onPressed: () => unlocks++, child: const Text('解锁'))),
      )));
      final unlock = find.text('解锁');
      if (!beforeHide) await emit('hide');
      final gesture = await tester.startGesture(tester.getCenter(unlock));
      if (beforeHide) await emit('hide');
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(unlocks, 0);
      expect(campusPrivacyMaskDepth.value, 1);
      await send(tester, 'pass');
      expect(campusPrivacyMaskDepth.value, 0);
      await tester.tap(unlock);
      expect(unlocks, 1);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('嵌套守卫共用一份订阅和窗口租约，迟入守卫继承遮罩，退出不影响外层', (tester) async {
    Widget tree({bool inner = false}) => page(CampusPrivacyGuard(
      child: inner ? const CampusPrivacyGuard(child: SizedBox.expand()) : const SizedBox.expand(),
    ));

    await tester.pumpWidget(tree());
    await send(tester, 'hide');
    expect(campusPrivacyMaskDepth.value, 1);
    await tester.pumpWidget(tree(inner: true));
    expect(calls, ['pushPrivacy', 'listen']);
    expect(campusPrivacyMaskDepth.value, 2);
    expect(find.text('继续查看').hitTestable(), findsOneWidget);
    await tester.tap(find.text('继续查看').hitTestable());
    await tester.pump();
    expect(find.text('继续查看'), findsNothing);
    expect(campusPrivacyMaskDepth.value, 0);
    final previous = CampusPrivacyGuard.hideRevision;
    await send(tester, 'hide');
    await send(tester, 'hide');
    expect(CampusPrivacyGuard.hideRevision, previous + 2);
    expect(campusPrivacyMaskDepth.value, 2);
    await tester.pumpWidget(tree());
    expect(campusPrivacyMaskDepth.value, 1);
    expect(calls, ['pushPrivacy', 'listen', 'passAntiPeep']);
    await send(tester, 'pass');
    expect(campusPrivacyMaskDepth.value, 0);
    await send(tester, 'hide');
    expect(campusPrivacyMaskDepth.value, 1);
    await tester.pumpWidget(const SizedBox());
    expect(calls, ['pushPrivacy', 'listen', 'passAntiPeep', 'cancel', 'popPrivacy']);
    await tester.pumpWidget(tree());
    expect(find.text('继续查看'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首次窗口申请失败后新守卫重新申请，复用原订阅并且只在最后退出时释放', (tester) async {
    var attempts = 0;
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call.method);
      if (call.method == 'pushPrivacy' && attempts++ == 0) throw PlatformException(code: 'NO_WINDOW');
      return true;
    });
    await tester.pumpWidget(page(const CampusPrivacyGuard(child: SizedBox.expand())));
    await tester.pumpWidget(page(const CampusPrivacyGuard(
      child: CampusPrivacyGuard(child: CampusPrivacyGuard(child: SizedBox.expand())),
    )));
    await send(tester, 'hide');
    expect(campusPrivacyMaskDepth.value, 3);
    await tester.pumpWidget(const SizedBox());
    expect(calls, ['pushPrivacy', 'listen', 'pushPrivacy', 'cancel', 'popPrivacy']);
  });

  testWidgets('继续查看的迟到结果不能解除新遮罩，移除的输入框不再恢复焦点', (tester) async {
    final pass = Completer<bool>();
    messenger.setMockMethodCallHandler(methods, (call) async => call.method == 'passAntiPeep' ? pass.future : true);
    final focus = FocusNode();
    addTearDown(focus.dispose);
    Widget tree(Widget child) => page(CampusPrivacyGuard(child: SizedBox.expand(child: child)));
    await tester.pumpWidget(tree(TextField(focusNode: focus)));
    focus.requestFocus();
    await tester.pump();
    await send(tester, 'hide');
    await tester.tap(find.text('继续查看'));
    await send(tester, 'hide');
    pass.complete(true);
    await tester.pump();
    expect(campusPrivacyMaskDepth.value, 1);
    await tester.pumpWidget(tree(const SizedBox()));
    await send(tester, 'pass');
    expect(focus.hasFocus, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('非鸿蒙开关不调用防窥通道', (tester) async {
    debugCampusOhosOverride = false;
    for (final enabled in [false, true, false]) {
      await tester.pumpWidget(page(CampusPrivacyGuard(enabled: enabled, child: const SizedBox.expand())));
    }
    await tester.pumpWidget(const SizedBox());
    expect(calls, isEmpty);
  });
}
