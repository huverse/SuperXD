import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/font_pack.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_more_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

import 'anime_ui_support.dart';
import 'form_layout_support.dart';
import 'text_fit_support.dart';

void typographyTests() {
  testWidgets('两套实装字体在窄屏和双栏大字号的详情与更多页可完整阅读', (tester) async {
    await loadCampusFonts(tester);
    await tester.runAsync(() async {
      final icons = FontLoader('packages/lucide_icons_flutter/Lucide');
      icons.addFont(rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'));
      await icons.load();
    });
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    final subject = AnimeSubject(
      subjectId: 'local:sample',
      title: '银河渡口 第二季',
      titleCn: '银河渡口',
      airDate: DateTime.utc(2026, 4, 18),
      ratingScore: 9.1,
      totalEpisodes: 12,
      rank: 27,
      tags: const ['校园', '日常', '治愈'],
      summary: '星空下的末班渡船穿过山谷，驶向校园另一头的天文台。',
      votesCount: const {'6': 3, '7': 8, '8': 14, '9': 37, '10': 23},
      updatedAt: DateTime.utc(2026),
    );
    try {
      for (final (font, palette) in [
        ('Maple Mono NF CN', CampusPalette.values.first),
        (fontPacks['serif']!.family, CampusPalette.darkValues.last),
      ]) {
        for (final width in [320.0, 360.0, 840.0]) {
          tester.view.physicalSize = Size(width, 780);
          for (final (name, page) in [
            ('detail', AnimeDetailPage(service: service, subject: subject)),
            ('more', Scaffold(body: SafeArea(child: AnimeMoreView(service: service)))),
          ]) {
            await tester.pumpWidget(MaterialApp(
              key: ValueKey((name, font, width)),
              theme: campusTheme(fontFamily: font, palette: palette),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
                child: child!,
              ),
              home: ColoredBox(color: palette.backgroundTop, child: page),
            ));
            await tester.pumpAndSettle();
            if (name == 'detail') {
              final heading = tester.widget<Text>(find.text(subject.displayTitle));
              expect(heading.style?.fontSize, 18);
              expect(heading.style?.fontWeight, FontWeight.w600);
              expect(heading.maxLines, 3);
              expect(tester.widget<Text>(find.text(subject.title)).maxLines, 1);
              expect(find.byTooltip('番源'), findsOneWidget);
            }
            expect(tester.takeException(), isNull);
            expect(scanTexts(tester).where((row) => row.kind.contains('clip')), isEmpty, reason: '$font $name $width');
          }
        }
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });
}
