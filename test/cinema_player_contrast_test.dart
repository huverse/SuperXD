import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_chrome.dart';

import 'anime_player_flow.dart' show FlowEngine;

// 2× 同时保留 202.5dp 画面边界和细笔画中的实色像素。
class _Frame {
  _Frame(this.bytes, this.width);

  final ByteData bytes;
  final int width;

  static Future<_Frame> capture(WidgetTester tester, GlobalKey key) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
    return (await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        return _Frame(data!, image.width);
      } finally {
        image.dispose();
      }
    }))!;
  }

  Color pixel(double x, double y) {
    final index = ((y * 2).floor() * width + (x * 2).floor()) * 4;
    return Color.fromARGB(bytes.getUint8(index + 3), bytes.getUint8(index), bytes.getUint8(index + 1), bytes.getUint8(index + 2));
  }

  // 对有实色笔画的每一行，比较字形和同高的邻近背景，避开边缘抗锯齿混色。
  void checkWhite(Rect bounds, double backgroundX, double minimum, String scene) {
    var rows = 0;
    for (var y = (bounds.top * 2).ceil(); y < (bounds.bottom * 2).floor(); y++) {
      for (var x = (bounds.left * 2).ceil(); x < (bounds.right * 2).floor(); x++) {
        final ink = pixel(x / 2, y / 2);
        if (ink != Colors.white) continue;
        final background = pixel(backgroundX, y / 2);
        expect(_contrast(ink, background), greaterThanOrEqualTo(minimum), reason: '$scene y=${y / 2} 背景 $background');
        rows++;
        break;
      }
    }
    expect(rows, greaterThan(3), reason: '$scene 缺少实心白色笔画');
  }
}

double _contrast(Color ink, Color background) => (ink.computeLuminance() + .05) / (background.computeLuminance() + .05);

void main() {
  testWidgets('共用播放控件在黑白帧、深浅主题与各配色下的实际文字、图标和进度对比度', (tester) async {
    await tester.runAsync(() async {
      await (FontLoader('Maple Mono NF CN')..addFont(rootBundle.load('assets/fonts/maple_mono_nf_cn_medium.ttf'))).load();
      await (FontLoader('packages/lucide_icons_flutter/Lucide')
        ..addFont(rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'))).load();
      await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    });
    final player = FlowEngine(CinemaEngineKind.system)..move(const Duration(minutes: 12));
    addTearDown(player.dispose);
    final key = GlobalKey();
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      final accent = CampusPalette.byId(palette.id, brightness: Brightness.dark).navAccent;
      for (final fullscreen in [false, true]) {
        final size = fullscreen ? const Size(800, 360) : const Size(360, 202.5);
        for (final video in [Colors.white, Colors.black]) {
          final scene = '${palette.label} ${palette.brightness.name} $size $video';
          await tester.pumpWidget(MaterialApp(
            theme: campusTheme(palette: palette),
            themeAnimationDuration: Duration.zero,
            home: Material(
              child: Align(
                alignment: Alignment.topLeft,
                child: RepaintBoundary(
                  key: key,
                  child: SizedBox.fromSize(
                    size: size,
                    child: ColoredBox(
                      color: video,
                      child: PlayerChrome(
                        player: player,
                        playing: false,
                        fullscreen: fullscreen,
                        top: const Center(child: Text('合成样片')),
                        bottom: Row(
                          children: [
                            Expanded(child: PlayerTime(player: player)),
                            PlayerSpeedButton(speed: 1.25, onPressed: () {}),
                          ],
                        ),
                        onPlayPause: () {},
                        onSeek: player.seek,
                        onTemporaryRate: (_) {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ));
          await tester.pumpAndSettle();
          final frame = await _Frame.capture(tester, key);
          frame.checkWhite(tester.getRect(find.text('合成样片')), 1, 4.5, '$scene 标题');
          final time = find.descendant(of: find.byType(PlayerTime), matching: find.byType(RichText));
          frame.checkWhite(tester.getRect(time.first), 1, 4.5, '$scene 时刻');
          frame.checkWhite(tester.getRect(find.text('1.25×')), 1, 4.5, '$scene 倍速');

          for (final button in [
            find.byKey(const ValueKey('player-center-play')),
            find.byTooltip('后退10秒'),
            find.byTooltip('前进10秒'),
            if (fullscreen) find.byTooltip('锁定'),
          ]) {
            final center = tester.getCenter(button);
            final icon = Rect.fromCenter(center: center, width: 24, height: 24);
            frame.checkWhite(icon, center.dx - 19, 3, '$scene $button');
          }

          // 取已播段内部，比较轨道和 10dp 衬底上下两侧，避免把整帧颜色当衬底。
          final rail = tester.getRect(find.byKey(const ValueKey('player-progress')));
          final x = rail.left + rail.width / 4;
          final played = frame.pixel(x, rail.center.dy);
          for (final shift in [0, 8, 16]) {
            final channel = (played.toARGB32() >> shift) & 255;
            expect(channel, closeTo((accent.toARGB32() >> shift) & 255, 1), reason: '$scene 进度未用深色 navAccent');
          }
          for (final dy in [-3.5, 3.5]) {
            final backing = frame.pixel(x, rail.center.dy + dy);
            expect(_contrast(played, backing), greaterThanOrEqualTo(3), reason: '$scene 进度 $played 衬底 $backing');
          }
          expect(frame.pixel(x, rail.center.dy + 1.5), played);
          expect(frame.pixel(x, rail.center.dy + 2.5), isNot(played));
          expect(frame.pixel(rail.center.dx + 6, rail.center.dy), Colors.white);
          expect(frame.pixel(rail.center.dx + 7.5, rail.center.dy), isNot(Colors.white));

          // 在控件安全区之外直接验遮罩两端和转折，不允许挖孔一侧出现亮边。
          for (final x in [1.0, size.width - 1]) {
            for (final (y, opacity) in [
              (0.0, .64),
              (fullscreen ? 44.0 : 36.0, .56),
              (fullscreen ? 96.0 : 72.0, .0),
              (size.height - (fullscreen ? 120 : 112), .0),
              (size.height - (fullscreen ? 44 : 40), .56),
              (size.height - .5, .64),
            ]) {
              expect(frame.pixel(x, y).r, closeTo(video.r * (1 - opacity), .015), reason: '$scene 遮罩 ($x, $y)');
            }
          }

          // 拖动浮标不取主题色。按下即预览，在胶囊内侧取背景，取消后不会跳转。
          if (palette == CampusPalette.values.first) {
            final touch = await tester.startGesture(rail.center);
            await tester.pumpAndSettle();
            final preview = await _Frame.capture(tester, key);
            expect(preview.pixel(x, rail.center.dy + 2.5), played);
            expect(preview.pixel(x, rail.center.dy + 3.5), isNot(played));
            expect(preview.pixel(rail.center.dx + 9, rail.center.dy), Colors.white);
            expect(preview.pixel(rail.center.dx + 10.5, rail.center.dy), isNot(Colors.white));
            final target = tester.getRect(find.text('12:00'));
            final delta = tester.getRect(find.text('+00:00'));
            preview.checkWhite(target, target.left - 6, 4.5, '$scene 跳转时刻');
            preview.checkWhite(delta, delta.right + 6, 4.5, '$scene 跳转时间差');
            expect(target.center.dy, closeTo(fullscreen ? 88 : (size.height - 48) / 2, 1));
            await touch.cancel();
            await tester.pumpAndSettle();
            expect(player.seeks, isEmpty);
          }
        }
      }
    }
  });
}
