import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_module_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + .05) / (math.min(x, y) + .05);
}

void main() {
  testWidgets('八套配色普通行和选中行的未读点均达到 3:1', (tester) async {
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      final reason = '${palette.label} ${palette.brightness.name}';
      expect(palette.unreadMark, palette.isDark ? const Color(0xFFF87171) : palette.danger);
      expect(palette.dangerFill, palette.isDark ? const Color(0xFFC63A31) : palette.danger);
      await tester.pumpWidget(Theme(
        data: campusTheme(palette: palette),
        child: const MediaQuery(data: MediaQueryData(), child: SizedBox.shrink(key: ValueKey('card'))),
      ));
      final context = tester.element(find.byKey(const ValueKey('card')));
      for (final surface in [
        palette.surface,
        for (final base in [palette.backgroundTop, palette.backgroundBottom, palette.fogSage, palette.fogChampagne, palette.fogPearl])
          Color.alphaBlend(campusSurfaceFill(context), base),
      ]) {
        expect(_contrast(palette.unreadMark, surface), greaterThanOrEqualTo(3), reason: reason);
        final selected = Color.alphaBlend(palette.selectedFill, surface);
        expect(_contrast(palette.unreadMark, selected), greaterThanOrEqualTo(3), reason: reason);
      }
      expect(_contrast(palette.unreadMark, palette.surfaceSelected), greaterThanOrEqualTo(3), reason: reason);
    }
  });

  test('八套配色选中日的数量胶囊用深色半透明底，白字达到 4.5:1', () {
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      final fill = Color.alphaBlend(Colors.black.withValues(alpha: .22), palette.accent);
      expect(_contrast(Colors.white, fill), greaterThanOrEqualTo(4.5), reason: '${palette.label} ${palette.brightness.name}');
    }
  });

  testWidgets('顶栏搜索默认允许输入法学习，切换偏好重建输入连接并保留查询', (tester) async {
    final query = TextEditingController();
    final focus = FocusNode();
    addTearDown(query.dispose);
    addTearDown(focus.dispose);
    expect(CampusSearchField(controller: query, hint: '搜索').enableIMEPersonalizedLearning, isTrue);
    Widget app(bool learning) => MaterialApp(
      theme: campusTheme(),
      home: Scaffold(
        appBar: CampusModuleBar(
          title: const Text('历史'),
          search: CampusBarSearch(
            controller: query,
            focusNode: focus,
            hint: '搜索',
            onExit: () {},
            enableIMEPersonalizedLearning: learning,
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    await tester.pumpWidget(app(true));
    await tester.pumpAndSettle();
    var expected = '第６话';
    await tester.enterText(field, expected);
    await tester.pump();
    expect(tester.testTextInput.setClientArgs?['enableIMEPersonalizedLearning'], isTrue);
    for (final learning in [false, true]) {
      final previous = tester.element(field);
      await tester.pumpWidget(app(learning));
      await tester.pumpAndSettle();
      expect(tester.element(field), isNot(same(previous)));
      expect(tester.widget<TextField>(field).key, ValueKey(learning));
      expect(tester.widget<CampusSearchField>(find.byType(CampusSearchField)).enableIMEPersonalizedLearning, learning);
      expect(query.text, expected);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      expect(tester.testTextInput.setClientArgs?['enableIMEPersonalizedLearning'], learning);
      expected += learning ? '篇' : '番外';
      tester.testTextInput.enterText(expected);
      await tester.pump();
      expect(query.text, expected);
      final current = tester.element(field);
      await tester.pumpWidget(app(learning));
      expect(tester.element(field), same(current));
    }
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(query.text, isEmpty);
  });

  testWidgets('搜索框自管焦点时切换学习偏好可续输，失焦后切换不会抢回输入', (tester) async {
    final query = TextEditingController();
    addTearDown(query.dispose);
    Widget app(bool learning) => MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: Column(children: [
        CampusSearchField(controller: query, hint: '搜索', enableIMEPersonalizedLearning: learning),
        const TextField(),
      ])),
    );
    await tester.pumpWidget(app(true));
    await tester.enterText(find.byType(TextField).first, '甲');
    await tester.pumpWidget(app(false));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.hasAnyClients, isTrue);
    expect(tester.testTextInput.setClientArgs?['enableIMEPersonalizedLearning'], isFalse);
    tester.testTextInput.enterText('甲乙');
    await tester.pump();
    expect(query.text, '甲乙');
    await tester.enterText(find.byType(TextField).last, '丙');
    await tester.pumpWidget(app(true));
    await tester.pumpAndSettle();
    tester.testTextInput.enterText('丙丁');
    await tester.pump();
    expect(find.text('丙丁'), findsOneWidget);
    expect(query.text, '甲乙');
  });

  testWidgets('外壳接管返回时顶栏不拦截、不清空，关闭按钮仍退出一次', (tester) async {
    final query = TextEditingController(text: '书名');
    final focus = FocusNode();
    addTearDown(query.dispose);
    addTearDown(focus.dispose);
    var back = 0, exits = 0;
    Widget app(bool intercept) => MaterialApp(
      theme: campusTheme(),
      home: PopScope<Object?>(
        canPop: !intercept,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) back++;
        },
        child: Scaffold(
          appBar: CampusModuleBar(
            title: const Text('历史'),
            search: CampusBarSearch(
              controller: query,
              focusNode: focus,
              hint: '搜索',
              onExit: () => exits++,
              handleBack: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(app(false));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).enableIMEPersonalizedLearning, isTrue);
    expect(ModalRoute.of(tester.element(field))!.popDisposition, isNot(RoutePopDisposition.doNotPop));
    await tester.pumpWidget(app(true));
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect((back, exits, query.text), (1, 0, '书名'));
    await tester.tap(find.byTooltip('退出搜索'));
    await tester.pump();
    expect((back, exits, query.text), (1, 1, ''));
    expect(focus.hasFocus, isFalse);
  });
}
