import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_panel.dart';

import 'anime_player_flow.dart' show FlowEngine;
import 'form_layout_support.dart' show loadCampusFonts;
import 'text_fit_support.dart' show scanTexts;

void main() {
  testWidgets('横屏抽屉沿用配色和字体，始终用深色，外层仍保持浅色', (tester) async {
    expect(playerDrawerWidth(800), 336);
    expect(playerDrawerWidth(360), 320);
    expect(playerDrawerWidth(1200), 420);
    for (final palette in CampusPalette.values) {
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(palette.id),
        theme: campusTheme(palette: palette, fontFamily: '测试字体'),
        home: const PlayerDrawerTheme(child: Text('抽屉')),
      ));
      final outside = tester.element(find.byType(PlayerDrawerTheme));
      final inside = tester.element(find.text('抽屉'));
      expect(CampusPalette.of(outside).isDark, isFalse);
      expect(CampusPalette.of(inside).id, palette.id);
      expect(CampusPalette.of(inside).isDark, isTrue);
      expect(Theme.of(inside).brightness, Brightness.dark);
      expect(Theme.of(inside).textTheme.bodyMedium?.fontFamily, '测试字体');
    }
  });

  testWidgets('抽屉左右切口互换后所有选项坐标完全相同', (tester) async {
    await loadCampusFonts(tester);
    for (final width in [800.0, 360.0]) {
      List<Rect>? positions;
      for (final left in [true, false]) {
        final size = Size(width, 360);
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              padding: EdgeInsets.only(left: left ? 44 : 0, right: left ? 0 : 44),
              textScaler: const TextScaler.linear(1.3),
            ),
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox.fromSize(
                size: size,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    width: playerDrawerWidth(width),
                    child: PlayerDrawerTheme(
                      child: SafeArea(
                        left: false,
                        child: PlayerSpeedFit(
                          speed: 1,
                          fit: CinemaFit.automatic,
                          onRate: (_) {},
                          onFit: (_) {},
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ));
        final buttons = find.byType(TextButton);
        expect(buttons.hitTestable(), findsNWidgets(12));
        final areas = [for (var i = 0; i < 12; i++) tester.getRect(buttons.at(i))];
        expect(areas.every((r) => r.left >= 44 && r.right <= width - 44), isTrue);
        positions ??= areas;
        expect(areas, positions);
      }
    }
  });

  testWidgets('倍速与画面在矮抽屉不用滚动，窄屏和大字全部选项均可点', (tester) async {
    await loadCampusFonts(tester);
    for (final width in [336.0, 280.0, 264.0]) {
      for (final scale in [1.0, 1.3, 2.0]) {
        final selected = <Object>[];
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Center(
              child: SizedBox(
                width: width,
                height: 272,
                child: PlayerDrawerTheme(
                  child: SingleChildScrollView(
                    child: PlayerSpeedFit(
                      speed: 1.25,
                      fit: CinemaFit.ratio16x9,
                      onRate: selected.add,
                      onFit: selected.add,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ));
        final scene = '宽 $width，字号 $scale';
        final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
        expect(scroll.position.maxScrollExtent, 0, reason: scene);
        expect(scanTexts(tester), isEmpty, reason: scene);
        final areas = <Rect>[];
        final labels = [...cinemaSpeeds.map(cinemaSpeedLabel), ...CinemaFit.values.map((e) => e.label)];
        for (final label in labels) {
          final button = find.widgetWithText(TextButton, label);
          expect(button.hitTestable(), findsOneWidget, reason: '$scene，$label');
          final area = tester.getRect(button);
          expect(area.width, greaterThanOrEqualTo(48));
          expect(area.height, greaterThanOrEqualTo(48));
          expect(areas.any(area.overlaps), isFalse);
          areas.add(area);
          await tester.tap(button);
        }
        expect(selected, [...cinemaSpeeds, ...CinemaFit.values]);
        final firstRow = areas.where((area) => area.top == areas.first.top);
        expect(firstRow.length, width == 264 && scale >= 1.3 ? 3 : 4, reason: scene);
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('底栏时刻按实际宽度保留当前时刻，长片可按累计分钟显示', (tester) async {
    await loadCampusFonts(tester);
    final engine = FlowEngine(CinemaEngineKind.mpv)
      ..duration = const Duration(hours: 2, minutes: 13)
      ..move(const Duration(hours: 1, minutes: 2, seconds: 3));
    addTearDown(engine.dispose);
    for (final (width, expected) in [(224.0, '1:02:03 / 2:13:00'), (90.0, '1:02:03'), (64.0, '62:03')]) {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Material(
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(width: width, child: PlayerTime(player: engine)),
                  PlayerSpeedButton(speed: 1.25, onPressed: () {}),
                ],
              ),
            ),
          ),
        ),
      ));
      expect(find.text(expected), findsOneWidget);
      expect(tester.getSize(find.byTooltip('倍速')), const Size(72, 48));
      expect(scanTexts(tester), isEmpty);
      expect(tester.takeException(), isNull);
    }
    engine.move(const Duration(minutes: 3));
    await tester.pump();
    expect(find.text('03:00'), findsOneWidget);
  });
}
