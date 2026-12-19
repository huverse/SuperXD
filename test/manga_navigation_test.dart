import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';

void main() {
  test('八套配色在黑、白及彩色头图上三种文字实绘对比度均达 4.8', () {
    const palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
    expect(palettes, hasLength(8));
    for (final palette in palettes) {
      for (final cover in const [
        Colors.white, Colors.black, Color(0xFF0074CE), Color(0xFFE96014),
        Color(0xFF814586), Color(0xFF29A36F), Color(0xFFFF00FF),
        // 雾蓝的两个临界色，先求浮点遮盖量再量化会跌破目标。
        Color(0xFFACB054), Color(0xFF505041),
      ]) {
        final alpha = mangaHeroVeil(cover, palette);
        expect(alpha, inInclusiveRange(0.0, .95));
        final blended = Color.alphaBlend(palette.backgroundTop.withValues(alpha: alpha), cover);
        // 包含上传到 8 位纹理后的通道量化误差。
        final background = Color(blended.toARGB32()).computeLuminance();
        for (final ink in [palette.onSurface, palette.onSurfaceVariant, palette.primary]) {
          final text = ink.computeLuminance();
          final contrast = (math.max(text, background) + .05) / (math.min(text, background) + .05);
          expect(contrast, greaterThanOrEqualTo(4.8), reason: '${palette.label} ${palette.brightness} $cover $ink');
        }
      }
    }
  });

  testWidgets('五栏窄屏大字可拖到末项，松手只提交一次，读屏有未读总数和无痕状态', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 730);
    addTearDown(tester.view.reset);
    final changes = <int>[], reselections = <int>[];
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(
        body: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: StatefulBuilder(builder: (context, setState) => Align(
              alignment: Alignment.bottomCenter,
              child: CampusNavigationBar(
                selected: changes.lastOrNull ?? 0,
                onSelected: (index) => setState(() => changes.add(index)),
                onReselected: reselections.add,
                items: const [
                  CampusNavItem(label: '书架', icon: CampusIcons.library),
                  CampusNavItem(label: '更新', icon: CampusIcons.reminder, badge: 123, semanticHint: '123 章未读'),
                  CampusNavItem(label: '历史', icon: CampusIcons.history),
                  CampusNavItem(label: '浏览', icon: CampusIcons.compass),
                  CampusNavItem(label: '更多', icon: CampusIcons.manage, dot: true, semanticHint: '无痕模式已开启'),
                ],
              ),
            )),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('99+'), findsOneWidget);
    expect(find.bySemanticsLabel('更新，123 章未读'), findsOneWidget);
    expect(find.bySemanticsLabel('更多，无痕模式已开启'), findsOneWidget);
    final gesture = await tester.startGesture(tester.getCenter(find.text('书架')));
    for (final label in ['更新', '历史', '浏览', '更多']) {
      await gesture.moveTo(tester.getCenter(find.text(label)));
      await tester.pump(const Duration(milliseconds: 40));
      expect(changes, isEmpty);
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(changes, [4]);
    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    expect(reselections, [4]);
    expect(changes, [4]);
    final reverse = await tester.startGesture(tester.getCenter(find.text('更多')));
    await reverse.moveTo(tester.getCenter(find.text('书架')));
    await reverse.cancel();
    await tester.pumpAndSettle();
    expect(changes, [4]);
  });
}
