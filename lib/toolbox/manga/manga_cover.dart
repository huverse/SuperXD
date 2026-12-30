import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/wallpaper_tone.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

const _inset = CampusGap.tight + CampusGap.hairline;
const _badgeIcon = 14.0;
const _checkSize = 24.0;
const _badgeGap = 3.0;
const _badgePadding = EdgeInsets.symmetric(horizontal: 5.5, vertical: 2);

/// 并排放封面和书名时平衡折行，超出行数上限仍按整列宽度截断。
class MangaBookTitle extends StatelessWidget {
  const MangaBookTitle(this.title, {super.key, this.style, this.maxLines = 3});
  final int maxLines;
  final String title;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final painter = campusTextPainter(context, title, style: style, maxWidth: bounds.maxWidth, maxLines: maxLines);
      final overflow = painter.didExceedMaxLines;
      painter.dispose();
      return overflow
          ? Text(title, style: style, maxLines: maxLines, overflow: TextOverflow.ellipsis)
          : BalancedText(title, style: style);
    },
  );
}

/// 藏书印是封面图形，书名由外层整行朗读。按字素取字，保留组合字和生僻字。
class MangaBookSeal extends StatelessWidget {
  const MangaBookSeal({super.key, required this.title});
  final String title;

  static final _words = RegExp(r'[\p{L}\p{N}][\p{L}\p{N}\p{M}]*', unicode: true);
  static final _latin = RegExp(r'^\p{Script=Latin}', unicode: true);

  (String, double) _mark(bool small) {
    final words = _words.allMatches(title).map((m) => m[0]!);
    final pairSize = small ? CampusFontSize.body : CampusFontSize.title;
    if (_latin.hasMatch(words.firstOrNull ?? '')) {
      return (words.take(2).map((word) => word.characters.first).join().toUpperCase(), pairSize);
    }
    final letters = words.expand((word) => word.characters).take(4).toList();
    final size = small ? CampusFontSize.secondary : CampusFontSize.body;
    return switch (letters) {
      [final a, final b, final c, final d] => ('$a$b\n$c$d', size),
      [_, _, _] => (letters.join('\n'), size),
      [_, _] => (letters.join('\n'), pairSize),
      _ => (letters.firstOrNull ?? '漫', small ? CampusFontSize.dialogTitle : CampusFontSize.headline),
    };
  }

  Color _fog(CampusPalette palette) {
    // 和课表配色一样用固定散列，避免跨进程的 hashCode 改变书封颜色。
    var hash = 0x811c9dc5;
    for (final unit in title.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return [palette.fogSage, palette.fogChampagne, palette.fogPearl][hash % 3];
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final style = Theme.of(context).textTheme.bodyMedium!;
    return ExcludeSemantics(
      child: MediaQuery.withNoTextScaling(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              // 将 2:3 封面的两个对角投影到 135° 渐变轴，保持横纵分量相等。
              begin: const Alignment(-1.25, -5 / 6),
              end: const Alignment(1.25, 5 / 6),
              colors: [_fog(palette), palette.surfaceSelected],
            ),
            border: Border(left: BorderSide(color: palette.onSurface.withValues(alpha: .1), width: 3)),
          ),
          child: LayoutBuilder(builder: (context, bounds) {
            final (mark, size) = _mark(bounds.maxWidth < kMinInteractiveDimension);
            return Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: RichText(
                  textAlign: TextAlign.center,
                  textDirection: TextDirection.ltr,
                  text: TextSpan(
                    text: mark,
                    style: style.copyWith(
                      color: palette.onSurface, fontWeight: FontWeight.w600, fontSize: size, height: 1.25,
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

/// 网格、章节缩略图和详情共用同一套本机封面读取与边框。仅紧凑模式把书名放在图内。
class MangaCoverTile extends StatelessWidget {
  const MangaCoverTile({
    super.key,
    required this.path,
    this.preview,
    this.title,
    this.titleInset = 0,
    this.fallbackTitle,
    this.plainPlaceholder = false,
    this.unread = 0,
    this.offline = 0,
    this.local = false,
    this.language = '',
    this.selected,
    this.partialSelected = false,
    this.thumbnail = false,
    this.onTap,
    this.onLongPress,
    this.semanticLabel,
  });

  final String? path;
  final Uint8List? preview;
  final String? title;
  final double titleInset;
  final String? fallbackTitle;
  final bool plainPlaceholder;
  final int unread;
  final int offline;
  final bool local;
  final String language;
  final bool? selected;
  final bool partialSelected;
  final bool thumbnail;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final border = BorderRadius.circular(thumbnail ? CampusGap.small : CampusGap.medium);
    final checked = selected == true || partialSelected;
    final selecting = selected != null || partialSelected;
    final useSeal = thumbnail && !plainPlaceholder;
    final highContrast = MediaQuery.highContrastOf(context);
    final text = Theme.of(context).textTheme.bodyMedium!.copyWith(color: Colors.white, fontWeight: FontWeight.w600);
    final hasBadge = unread > 0 || offline > 0 || local || language.isNotEmpty;
    final badgeStyle = text.copyWith(
      fontSize: CampusFontSize.secondary, fontWeight: FontWeight.w700, height: 1.2,
      fontFeatures: const [ui.FontFeature.tabularFigures()],
    );
    final badgeHeight = hasBadge ? math.max(20.0, campusTextHeight(context, '字', style: badgeStyle) + _badgePadding.vertical) : 0.0;
    Widget? fallback() {
      if (useSeal) return MangaBookSeal(title: fallbackTitle ?? title ?? '');
      final name = fallbackTitle;
      if (name == null) return plainPlaceholder ? const SizedBox.shrink() : null;
      // 纯封面网格没有图外标题，须留出角标与续读触区，继续展示完整书名。
      return Padding(
        padding: EdgeInsets.fromLTRB(
          CampusGap.tight, badgeHeight + _inset, CampusGap.tight, titleInset + CampusGap.tight,
        ),
        child: LayoutBuilder(builder: (context, bounds) {
          final lineHeight = campusTextHeight(context, '字', style: text);
          return Center(
            child: Text(
              name,
              maxLines: (bounds.maxHeight / lineHeight).floor().clamp(1, 3),
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: text.copyWith(color: palette.onSurface),
            ),
          );
        }),
      );
    }

    final overlay = Stack(
      fit: StackFit.expand,
      children: [
        if (title case final name? when !useSeal)
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: CustomPaint(
              painter: _TitleShade(highContrast),
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  CampusGap.small, highContrast ? CampusGap.small : _TitleShade.fade,
                  CampusGap.small + titleInset, CampusGap.small,
                ),
                child: Text(name, style: text, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
            ),
          ),
        if (hasBadge)
          PositionedDirectional(
            start: _inset,
            end: selecting ? _inset + _checkSize + CampusGap.tight : _inset,
            top: _inset,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: _badge(context, badgeStyle, badgeHeight),
            ),
          ),
        // [人工决策-2026-12-29 21:46:00] 更新折叠组整组选取，封面右上角用减号区分半选。
        if (selecting)
          PositionedDirectional(
            end: useSeal ? CampusGap.hairline : _inset,
            top: useSeal ? CampusGap.hairline : _inset,
            child: Container(
              width: _checkSize,
              height: _checkSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: checked ? palette.accent : Colors.black.withValues(alpha: useSeal ? .55 : .35),
                border: checked ? null : Border.all(color: Colors.white, width: 1.5),
              ),
              child: checked ? CampusIcon(
                partialSelected ? CampusIcons.operatorSubtract : CampusIcons.check,
                color: Colors.white, size: 18,
              ) : null,
            ),
          ),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: border,
              border: checked && !useSeal
                  ? Border.all(color: palette.accentText, width: 2.5)
                  : Border.all(color: palette.onSurface.withValues(alpha: .12)),
            ),
          ),
        ),
      ],
    );
    final content = AspectRatio(
      aspectRatio: 2 / 3,
      child: ClipRRect(
        borderRadius: border,
        child: Stack(
          fit: StackFit.expand,
          children: [
            MangaCover(path: path, preview: preview, fallback: fallback()),
            if (onTap != null || onLongPress != null)
              Material(
                type: MaterialType.transparency,
                child: InkWell(enableFeedback: false, onTap: onTap, onLongPress: onLongPress, child: overlay),
              )
            else
              overlay,
          ],
        ),
      ),
    );
    return semanticLabel == null ? content : Semantics(
      button: onTap != null,
      selected: selected,
      label: semanticLabel,
      excludeSemantics: true,
      onTap: onTap,
      onLongPress: onLongPress,
      child: content,
    );
  }

  Widget _badge(BuildContext context, TextStyle style, double height) {
    final palette = CampusPalette.of(context);
    final dark = Colors.black.withValues(alpha: .68);
    final count = unread > 999 ? '999+' : '$unread';
    Widget pill(Color fill, Widget child) => Container(
      constraints: BoxConstraints(minWidth: 22, minHeight: height),
      padding: _badgePadding,
      decoration: BoxDecoration(color: fill, borderRadius: BorderRadius.circular(6)),
      child: Center(widthFactor: 1, heightFactor: 1, child: child),
    );
    final entries = [
      // 浅深色均用主题强调色与深底本地/离线徽标拉开层次，同时保持白字高对比度。
      if (unread > 0) pill(palette.accent, Text(count, style: style, maxLines: 1)),
      if (offline > 0) pill(Colors.black.withValues(alpha: .72), const CampusIcon(CampusIcons.download, size: _badgeIcon, color: Colors.white)),
      if (local) pill(dark, const CampusIcon(CampusIcons.folder, size: _badgeIcon, color: Colors.white)),
      if (language.isNotEmpty) pill(dark, Text(language, style: style, maxLines: 1)),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth <= 0) return const SizedBox.shrink();
        // 密集列数下只滚动角标，不换行遮住无封面书名或续读按钮。
        double width(String label) => math.max(22.0, campusTextWidth(context, label, style: style) + _badgePadding.horizontal);
        final needed = (unread > 0 ? width(count) : 0) + (language.isNotEmpty ? width(language) : 0) +
            ((offline > 0 ? 1 : 0) + (local ? 1 : 0)) * (_badgeIcon + _badgePadding.horizontal) + (entries.length - 1) * _badgeGap;
        final row = Row(mainAxisSize: MainAxisSize.min, spacing: _badgeGap, children: entries);
        return needed > box.maxWidth ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: row) : row;
      },
    );
  }
}

/// 直接按文本排版高度取渐变停点，单行和双行都从第一行顶部往上多铺 28dp。
class _TitleShade extends CustomPainter {
  const _TitleShade(this.highContrast);
  final bool highContrast;
  static const fade = 28.0;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint();
    if (highContrast) {
      paint.color = Colors.black.withValues(alpha: .88);
    } else {
      paint.shader = ui.Gradient.linear(
        Offset.zero,
        rect.bottomLeft,
        [Colors.transparent, Colors.black.withValues(alpha: .60), Colors.black.withValues(alpha: .78)],
        [0, fade / size.height, 1],
      );
    }
    canvas.drawRect(rect, paint);
  }

  @override
  bool shouldRepaint(_TitleShade oldDelegate) => highContrast != oldDelegate.highContrast;
}

/// 整张头图视作壁纸的一格。通道取整仍可能让临界色掉到 4.8 以下，按上传后的实际颜色再核对。
double mangaHeroVeil(Color extreme, CampusPalette palette) {
  final rgb = Uint8List.fromList([(extreme.r * 255).round(), (extreme.g * 255).round(), (extreme.b * 255).round()]);
  final tone = WallpaperTone(width: 1, height: 1, columns: 1, rows: 1, darkest: rgb, brightest: rgb);
  final floor = wallpaperVeilAlphas(tone, palette).single;
  final ink = [palette.onSurface, palette.onSurfaceVariant, palette.primary].map((c) => c.computeLuminance() + .05).toList();
  for (var level = (floor * 255).ceil(); level < 255; level++) {
    final veil = palette.backgroundTop.withValues(alpha: level / 255);
    final bg = Color(Color.alphaBlend(veil, extreme).toARGB32()).computeLuminance() + .05;
    if (ink.every((text) => math.max(text, bg) / math.min(text, bg) >= 4.8)) return level / 255;
  }
  return 1;
}

class MangaHeroBackdrop extends StatelessWidget {
  const MangaHeroBackdrop({super.key, required this.path});
  final String? path;

  @override
  Widget build(BuildContext context) {
    final file = path;
    if (file == null || MediaQuery.highContrastOf(context)) return const SizedBox.shrink();
    // 系统深浅色切换会逐帧插值。每种配色只生成一次，不把过渡中间色留作最终头图。
    final current = CampusPalette.of(context);
    final palette = CampusPalette.byId(current.id, brightness: current.brightness);
    return LayoutBuilder(builder: (context, box) {
      final key = (file, palette.id, palette.brightness, box.maxHeight.round());
      return _HeroImage(key: ValueKey(key), path: file, palette: palette, height: box.maxHeight);
    });
  }
}

class _HeroImage extends StatefulWidget {
  const _HeroImage({super.key, required this.path, required this.palette, required this.height});
  final String path;
  final CampusPalette palette;
  final double height;

  @override
  State<_HeroImage> createState() => _HeroImageState();
}

class _HeroImageState extends State<_HeroImage> with SingleTickerProviderStateMixin {
  late final _fade = AnimationController(vsync: this, duration: const Duration(milliseconds: 200));
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final image = await _heroImage(widget.path, widget.palette, widget.height);
      if (!mounted) {
        image.dispose();
        return;
      }
      setState(() => _image = image);
      if (MediaQuery.disableAnimationsOf(context)) {
        _fade.value = 1;
      } else {
        _fade.forward();
      }
    } catch (error, stack) {
      campusLog('[MangaCover] action=backdrop errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  void dispose() {
    _fade.dispose();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RawImage(
    image: _image,
    opacity: _fade,
    fit: BoxFit.fill,
    filterQuality: FilterQuality.low,
  );
}

const _width = 48, _height = 72;

Future<ui.Image> _heroImage(String path, CampusPalette palette, double height) async {
  final buffer = await ui.ImmutableBuffer.fromFilePath(path);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? source;
  late Uint8List pixels;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (MangaReaderPageProbe(width: descriptor.width, height: descriptor.height).giant) {
      throw const FormatException('请重新生成漫画封面');
    }
    codec = await descriptor.instantiateCodec(targetWidth: _width, targetHeight: _height);
    source = (await codec.getNextFrame()).image;
    final data = (await source.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    pixels = Uint8List.sublistView(data);
  } finally {
    source?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }

  final base = palette.backgroundTop;
  final channels = [base.r * 255, base.g * 255, base.b * 255];
  for (var i = 0; i < pixels.length; i += 4) {
    final gray = .2126 * pixels[i] + .7152 * pixels[i + 1] + .0722 * pixels[i + 2];
    final uncovered = 1 - pixels[i + 3] / 255;
    for (var c = 0; c < 3; c++) {
      pixels[i + c] = (.7 * pixels[i + c] + .3 * gray + uncovered * channels[c]).round();
    }
  }

  final scratch = Uint8List(pixels.length);
  for (var pass = 0; pass < 3; pass++) {
    _blur(pixels, scratch, _width, _height);
    _blur(scratch, pixels, _height, _width);
  }

  final extreme = List.filled(3, palette.isDark ? 0 : 255);
  for (var i = 0; i < pixels.length; i += 4) {
    for (var c = 0; c < 3; c++) {
      final value = pixels[i + c];
      if (palette.isDark ? value > extreme[c] : value < extreme[c]) extreme[c] = value;
    }
  }
  final veil = mangaHeroVeil(Color.fromARGB(255, extreme[0], extreme[1], extreme[2]), palette);

  // rgba8888 使用预乘色。末段退到完全透明，让真实云雾透出来。
  for (var y = 0; y < _height; y++) {
    final t = ((1 - y / (_height - 1)) * height / 96).clamp(0.0, 1.0);
    final alpha = (t * t * (3 - 2 * t) * 255).round();
    for (var x = 0; x < _width; x++) {
      final i = (y * _width + x) * 4;
      for (var c = 0; c < 3; c++) {
        pixels[i + c] = ((channels[c] * veil + pixels[i + c] * (1 - veil)) * alpha / 255).round();
      }
      pixels[i + 3] = alpha;
    }
  }
  final result = Completer<ui.Image>();
  ui.decodeImageFromPixels(pixels, _width, _height, ui.PixelFormat.rgba8888, result.complete);
  return result.future;
}

/// 沿行滑动求和，写出时顺带转置，两遍即一次二维盒式模糊。
void _blur(Uint8List input, Uint8List output, int columns, int rows) {
  const radius = 4, length = radius * 2 + 1;
  for (var y = 0; y < rows; y++) {
    for (var c = 0; c < 3; c++) {
      final row = y * columns * 4 + c;
      var sum = input[row] * (radius + 1);
      for (var x = 1; x <= radius; x++) {
        sum += input[row + x * 4];
      }
      for (var x = 0; x < columns; x++) {
        output[(x * rows + y) * 4 + c] = (sum + radius) ~/ length;
        sum += input[row + math.min(columns - 1, x + radius + 1) * 4] - input[row + math.max(0, x - radius) * 4];
      }
    }
  }
}
