import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';

// 从读屏树执行点击，不让指针命中子控件掩盖外层语义缺失。
void tapThroughSemantics(WidgetTester tester, Pattern label) {
  final button = find.semantics.byLabel(label);
  expect(button.evaluate().single.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
  tester.semantics.tap(button);
}

void expectNoSemanticTap(Pattern label) {
  final button = find.semantics.byLabel(label);
  expect(button.evaluate().single.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
}

// 在整个按钮内检查，避免只查到 CampusBusyContent 而漏掉 .icon 的独立图标。
void _expectButtonIndicator(WidgetTester tester, String label, {required bool busy}) {
  final button = find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton));
  expect(button, findsOneWidget);
  expect(tester.widget<ButtonStyleButton>(button).enabled, !busy);
  expect(find.descendant(of: button, matching: find.byType(CampusIcon)), busy ? findsNothing : findsOneWidget);
  expect(find.descendant(of: button, matching: find.byType(CampusLoader)), busy ? findsOneWidget : findsNothing);
  final spinner = find.byWidgetPredicate((widget) => widget is CustomPaint && widget.painter is CurveLoaderPainter);
  expect(find.descendant(of: button, matching: spinner), busy ? findsOneWidget : findsNothing);
}

Future<void> tapBusyButton(WidgetTester tester, {String label = '加载更多', String busyLabel = '读取中'}) async {
  _expectButtonIndicator(tester, label, busy: false);
  await tester.tap(find.text(label));
  await tester.pump();
  final content = find.widgetWithText(CampusBusyContent, busyLabel);
  final loader = find.descendant(of: content, matching: find.byType(CampusLoader));
  await tester.pump(tester.widget<CampusLoader>(loader).delay);
  _expectButtonIndicator(tester, busyLabel, busy: true);
}
