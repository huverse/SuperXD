import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/page/today_compass.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/native_glass.dart';

void main() {
  test('罗盘和读数水平移动不超安全区', () {
    const safe = EdgeInsets.symmetric(horizontal: 25);
    final layout = computeCompassLayout(overlaySize: const Size(360, 780), safePadding: safe, anchorRect: Rect.zero);
    expect(layout.biased(-1, safe).hudRect.left, greaterThan(safe.left));
    expect(layout.biased(1, safe).hudRect.right, lessThan(360 - safe.right));
    expect(layout.biased(0, safe).dialCenter.dx, 180);
  });

  testWidgets('鸿蒙罗盘跟随单手，双手居中，拨动中圆心固定，关闭释放', (tester) async {
    debugCampusOhosOverride = true;
    final messenger = tester.binding.defaultBinaryMessenger;
    const events = MethodChannel('superxd/smart_reach_events');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(events, (call) async {
      calls.add(call.method);
      return null;
    });
    final controller = TodayCompassController();
    addTearDown(() {
      controller.dispose();
      CampusSmartReach.resetForTest();
      debugCampusOhosOverride = null;
      messenger.setMockMethodCallHandler(events, null);
    });
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold()));
    int? week;
    controller.openInteractive(
      context: tester.element(find.byType(Scaffold)),
      anchorRect: const Rect.fromLTWH(90, 20, 210, 56),
      currentWeek: 5,
      todayWeek: 5,
      weekCount: 19,
      termStartDate: '2026-09-07',
      currentMode: TodayViewMode.daily,
      onCommitWeek: (value) => week = value,
      onCommitMode: (_) {},
    );
    final dial = find.byKey(const ValueKey('today-compass-dial'));
    await tester.pumpAndSettle();
    expect(calls, ['listen']);
    expect(tester.getCenter(dial).dx, 195);
    for (final hand in [SmartReachHand.left, SmartReachHand.both, SmartReachHand.right]) {
      CampusSmartReach.hand.value = hand;
      await tester.pumpAndSettle();
      final center = tester.getCenter(dial);
      expect(center.dx, switch (hand) {
        SmartReachHand.left => lessThan(195),
        SmartReachHand.right => greaterThan(195),
        _ => equals(195),
      });
      expect(tester.getCenter(find.byKey(const ValueKey('today-compass-hud'))).dx, center.dx);
    }
    final before = tester.getCenter(dial);
    final gesture = await tester.startGesture(before.translate(0, -75));
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump();
    CampusSmartReach.hand.value = SmartReachHand.left;
    await tester.pumpAndSettle();
    expect(tester.getCenter(dial), before);
    await gesture.moveTo(before.translate(0, -110));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(week, 10);
    expect(controller.isOpen, isFalse);
    expect(calls, ['listen', 'cancel']);
  });
}
