import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';

const _account = [
  CampusMenuItem(value: 0, label: '切换账号', icon: CampusIcons.account),
  CampusMenuItem(value: 1, label: '管理课程'),
  CampusMenuItem(value: 2, label: '签到设置'),
  CampusMenuItem(value: 3, label: '代签'),
  CampusMenuItem(value: 4, label: '使用说明'),
  CampusMenuItem(value: 5, label: '退出登录', destructive: true),
  CampusMenuItem(value: 6, label: '删除该账号', icon: CampusIcons.delete, destructive: true),
];
const _anchor = Key('anchor');
final _panel = find.byType(CampusOverlayGlass);

Widget _host(Widget child, {bool contrast = false, bool reduce = false, double scale = 1, double keyboard = 0}) => MaterialApp(
  theme: campusTheme(),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      highContrast: contrast,
      disableAnimations: reduce,
      textScaler: TextScaler.linear(scale),
      viewInsets: EdgeInsets.only(bottom: keyboard),
    ),
    child: child!,
  ),
  home: Scaffold(resizeToAvoidBottomInset: false, body: child),
);

Future<void> _open(WidgetTester tester, List<CampusMenuItem<int>> items, {int? selected, double top = 36, double right = 48, bool contrast = false, double scale = 1, double keyboard = 0}) async {
  await tester.pumpWidget(_host(
    Stack(children: [Positioned(top: top, right: right, child: const SizedBox.square(key: _anchor, dimension: 48))]),
    contrast: contrast, scale: scale, keyboard: keyboard,
  ));
  unawaited(showCampusMenu<int>(tester.element(find.byKey(_anchor)), items: items, selected: selected));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('学习通七项菜单贴着按钮展开，仅在普通与危险操作之间分隔', (tester) async {
    tester.view.physicalSize = const Size(390, 844) * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);
    await _open(tester, _account, selected: 0);
    final anchor = tester.getRect(find.byKey(_anchor));
    final menu = tester.getRect(_panel);
    expect(menu.top, closeTo(anchor.bottom + 4, .1));
    expect(menu.right, closeTo(anchor.right, .1));
    final divider = find.byType(Divider);
    expect(divider, findsOneWidget);
    expect(tester.getCenter(divider).dy, inExclusiveRange(tester.getBottomLeft(find.text('使用说明')).dy, tester.getTopLeft(find.text('退出登录')).dy));
    expect(tester.widget<Divider>(divider).indent, 12);
    final palette = CampusPalette.of(tester.element(_panel));
    expect(tester.widget<Text>(find.text('删除该账号')).style?.color, palette.danger);
    final icon = find.byWidgetPredicate((widget) => widget is CampusIcon && widget.icon == CampusIcons.delete);
    expect(tester.widget<CampusIcon>(icon).color, palette.danger);
    expect(tester.widget<Text>(find.text('切换账号')).style?.color, palette.primary);
    final ink = find.ancestor(of: find.text('切换账号'), matching: find.byType(Ink));
    expect((tester.widget<Ink>(ink).decoration as BoxDecoration).color, palette.selectedFill);
    expect(find.byIcon(CampusIcons.check), findsNothing);
  });

  testWidgets('单条删除不分隔，高对比度补充选中对号', (tester) async {
    await _open(tester, [_account.last], selected: 6, contrast: true);
    expect(find.byType(Divider), findsNothing);
    expect(find.byIcon(CampusIcons.check), findsOneWidget);
  });

  testWidgets('长列表封顶并居中当前项，仍可滚到末尾', (tester) async {
    final items = [for (var i = 1; i <= 20; i++) CampusMenuItem(value: i, label: '第$i集')];
    await _open(tester, items, selected: 14);
    final menu = tester.getRect(_panel);
    expect(menu.height, closeTo(tester.getSize(find.byType(Scaffold)).height * .56, .1));
    expect(tester.getCenter(find.text('第14集')).dy, closeTo(menu.center.dy, 1));
    expect(find.text('第14集').hitTestable(), findsOneWidget);
    expect(find.text('第20集').hitTestable(), findsNothing);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('第20集').hitTestable(), findsOneWidget);
  });

  testWidgets('大字号遇键盘向上展开并留出屏幕右边距', (tester) async {
    tester.view.physicalSize = const Size(320, 700) * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);
    await _open(tester, _account, top: 360, right: 0, scale: 2, keyboard: 260, selected: 6);
    final menu = tester.getRect(_panel);
    expect(menu.bottom, closeTo(356, .1));
    expect(menu.top, greaterThanOrEqualTo(12));
    expect(menu.right, closeTo(308, .1));
    expect(find.text('删除该账号').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('下拉框激活、箭头旋转与复位，选同值不回调，禁用和减少动画生效', (tester) async {
    final changes = <int>[];
    final field = find.byType(CampusMenuField<int>);
    AnimatedRotation arrow() => tester.widget(find.descendant(of: field, matching: find.byType(AnimatedRotation)));
    Widget page({bool enabled = true, bool reduce = false}) => _host(Center(child: SizedBox(
      width: 240,
      child: CampusMenuField(label: '账号操作', value: 0, items: _account.take(2).toList(), onChanged: enabled ? changes.add : null),
    )), reduce: reduce);
    await tester.pumpWidget(page());
    expect(tester.getSemantics(field), isSemantics(label: '账号操作', value: '切换账号', isButton: true, hasTapAction: true, hasExpandedState: true, isExpanded: false));
    expect(arrow().turns, 0);
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(arrow().turns, .5);
    expect(arrow().duration, isNot(Duration.zero));
    final decorator = tester.widget<InputDecorator>(find.byType(InputDecorator));
    expect(decorator.isFocused, isTrue);
    final fill = tester.widget<Material>(find.descendant(of: field, matching: find.byType(Material)));
    final palette = CampusPalette.of(tester.element(field));
    expect(fill.color, Color.alphaBlend(palette.selectedFill, palette.surface));
    await tester.tap(find.text('切换账号').last);
    await tester.pumpAndSettle();
    expect(arrow().turns, 0);
    expect(changes, isEmpty);
    await tester.pumpWidget(page(reduce: true));
    expect(arrow().duration, Duration.zero);
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.tap(find.text('管理课程'));
    await tester.pumpAndSettle();
    expect(changes, [1]);
    await tester.pumpWidget(page(enabled: false));
    await tester.tap(field, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(_panel, findsNothing);
    expect(tester.getSemantics(field), isSemantics(isEnabled: false, hasTapAction: false));
  });
}
