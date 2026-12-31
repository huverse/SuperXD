import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';

/// 藏书印是封面图形，书名由外层整行朗读。按字素取字，保留组合字和生僻字。
class ToolboxCoverSeal extends StatelessWidget {
  const ToolboxCoverSeal({
    super.key,
    required this.title,
    required this.fallbackGlyph,
    required this.largeMinWidth,
    this.padding = EdgeInsets.zero,
  });

  final String fallbackGlyph;
  final double largeMinWidth;
  final String title;
  final EdgeInsets padding;

  static final _words = RegExp(r'[\p{L}\p{N}][\p{L}\p{N}\p{M}]*', unicode: true);
  static final _latin = RegExp(r'^\p{Script=Latin}', unicode: true);

  static (String, double) mark(
    String title,
    double width, {
    required String fallbackGlyph,
    required double largeMinWidth,
  }) {
    final words = _words.allMatches(title).map((m) => m[0]!);
    final small = width < kMinInteractiveDimension;
    final large = width >= largeMinWidth;
    final pairSize = small ? CampusFontSize.body : CampusFontSize.title;
    if (!large && _latin.hasMatch(words.firstOrNull ?? '')) {
      return (words.take(2).map((word) => word.characters.first).join().toUpperCase(), pairSize);
    }
    final letters = words.expand((word) => word.characters).take(4).toList();
    if (large) {
      return switch (letters) {
        [final a, final b, final c, final d] => ('$a$b\n$c$d', 24.0),
        [_, _, _] || [_, _] => (letters.join('\n'), 28.0),
        _ => (letters.firstOrNull ?? fallbackGlyph, 40.0),
      };
    }
    final size = small ? CampusFontSize.secondary : CampusFontSize.body;
    return switch (letters) {
      [final a, final b, final c, final d] => ('$a$b\n$c$d', size),
      [_, _, _] => (letters.join('\n'), size),
      [_, _] => (letters.join('\n'), pairSize),
      _ => (letters.firstOrNull ?? fallbackGlyph, small ? CampusFontSize.dialogTitle : CampusFontSize.headline),
    };
  }

  static BoxDecoration decoration(CampusPalette palette, String title) {
    // 和课表配色一样用固定散列，避免跨进程的 hashCode 改变书封颜色。
    var hash = 0x811c9dc5;
    for (final unit in title.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    final fog = [palette.fogSage, palette.fogChampagne, palette.fogPearl][hash % 3];
    return BoxDecoration(
      gradient: LinearGradient(
        // 将 2:3 封面的两个对角投影到 135° 渐变轴，保持横纵分量相等。
        begin: const Alignment(-1.25, -5 / 6),
        end: const Alignment(1.25, 5 / 6),
        colors: [fog, palette.surfaceSelected],
      ),
      border: Border(left: BorderSide(color: palette.onSurface.withValues(alpha: .1), width: 3)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final style = Theme.of(context).textTheme.bodyMedium!;
    return ExcludeSemantics(
      child: MediaQuery.withNoTextScaling(
        child: DecoratedBox(
          decoration: decoration(palette, title),
          child: LayoutBuilder(builder: (context, bounds) {
            final (glyphs, size) = mark(
              title, bounds.maxWidth, fallbackGlyph: fallbackGlyph, largeMinWidth: largeMinWidth,
            );
            final compact = bounds.maxWidth >= largeMinWidth && padding.bottom > 0;
            return Padding(
              padding: padding,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: RichText(
                    textAlign: TextAlign.center,
                    textDirection: TextDirection.ltr,
                    text: TextSpan(
                      text: glyphs,
                      style: style.copyWith(
                        color: palette.onSurface, fontWeight: FontWeight.w600, fontSize: size, height: compact ? 1 : 1.25,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}
