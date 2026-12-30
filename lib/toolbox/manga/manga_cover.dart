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
const _badgeHeight = 21.0;
const _checkSize = 24.0;
const _badgeGap = 3.0;
const _badgePadding = 5.5;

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
  const MangaBookSeal({super.key, required this.title, this.padding = EdgeInsets.zero});
  final String title;
  final EdgeInsets padding;

  static final _words = RegExp(r'[\p{L}\p{N}][\p{L}\p{N}\p{M}]*', unicode: true);
  static final _latin = RegExp(r'^\p{Script=Latin}', unicode: true);

  static (String, double) _mark(String title, double width) {
    final words = _words.allMatches(title).map((m) => m[0]!);
    final small = width < kMinInteractiveDimension;
    final large = width >= 96;
    final pairSize = small ? CampusFontSize.body : CampusFontSize.title;
    if (!large && _latin.hasMatch(words.firstOrNull ?? '')) {
      return (words.take(2).map((word) => word.characters.first).join().toUpperCase(), pairSize);
    }
    final letters = words.expand((word) => word.characters).take(4).toList();
    if (large) {
      return switch (letters) {
        [final a, final b, final c, final d] => ('$a$b\n$c$d', 24.0),
        [_, _, _] || [_, _] => (letters.join('\n'), 28.0),
        _ => (letters.firstOrNull ?? '漫', 40.0),
      };
    }
    final size = small ? CampusFontSize.secondary : CampusFontSize.body;
    return switch (letters) {
      [final a, final b, final c, final d] => ('$a$b\n$c$d', size),
      [_, _, _] => (letters.join('\n'), size),
      [_, _] => (letters.join('\n'), pairSize),
      _ => (letters.firstOrNull ?? '漫', small ? CampusFontSize.dialogTitle : CampusFontSize.headline),
    };
  }

  static BoxDecoration _decoration(CampusPalette palette, String title) {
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
          decoration: _decoration(palette, title),
          child: LayoutBuilder(builder: (context, bounds) {
            final (mark, size) = _mark(title, bounds.maxWidth);
            final compact = bounds.maxWidth >= 96 && padding.bottom > 0;
            return Padding(
              padding: padding,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: RichText(
                    textAlign: TextAlign.center,
                    textDirection: TextDirection.ltr,
                    text: TextSpan(
                      text: mark,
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

/// 网格、章节缩略图和详情共用同一套本机封面读取与边框。仅紧凑模式把书名放在图内。
class MangaCoverTile extends StatelessWidget {
  const MangaCoverTile({
    super.key,
    required this.path,
    this.preview,
    this.title,
    this.titleInset = 0,
    this.sealTitle,
    this.useSeal,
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

  /// 传入独立的印章书名后，紧凑网格的 title 仍显示在遮罩上。
  final String? sealTitle;

  /// 旧缩略图默认显示藏书印。纯封面可选 false 并用 fallbackTitle 显示书名。
  final bool? useSeal;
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
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 2 / 3,
    child: title != null && sealTitle != null && useSeal != false
        ? LayoutBuilder(builder: (context, bounds) => _tile(context, bounds))
        : _tile(context, null),
  );

  Widget _tile(BuildContext context, BoxConstraints? compact) {
    final palette = CampusPalette.of(context);
    final border = BorderRadius.circular(thumbnail ? CampusGap.small : CampusGap.medium);
    final checked = selected == true || partialSelected;
    final selecting = selected != null || partialSelected;
    final smallSeal = thumbnail && !plainPlaceholder;
    final showSeal = useSeal ?? (sealTitle != null || smallSeal);
    final overlayTitle = showSeal && sealTitle == null ? null : title;
    final highContrast = MediaQuery.highContrastOf(context);
    final text = Theme.of(context).textTheme.bodyMedium!.copyWith(color: Colors.white, fontWeight: FontWeight.w600);
    final hasBadge = unread > 0 || offline > 0 || local || language.isNotEmpty;
    final badgeStyle = text.copyWith(
      fontSize: CampusFontSize.secondary, fontWeight: FontWeight.w700, height: 1.2,
      fontFeatures: const [ui.FontFeature.tabularFigures()],
    );
    final badgeHeight = hasBadge ? _badgeHeight : 0.0;
    final top = hasBadge || selecting && !smallSeal ? _inset + _checkSize : 0.0;
    var fade = highContrast ? CampusGap.small : _TitleShade.maxFade;
    var bottom = CampusGap.small;
    var sealBottom = 0.0;
    if (compact != null) {
      final painter = campusTextPainter(
        context, overlayTitle!, style: text, maxLines: 2,
        maxWidth: math.max(0, compact.maxWidth - 2 * CampusGap.small - titleInset),
      );
      final height = painter.height;
      painter.dispose();
      // 图片解码失败也会回退到字印。预留同样的空间，避免首帧切换时遮罩跳动。
      if (compact.maxWidth >= 96) {
        final (mark, size) = MangaBookSeal._mark(sealTitle!, compact.maxWidth);
        final spare = compact.maxHeight - top - height - size * mark.split('\n').length;
        bottom = spare.clamp(CampusGap.tight, bottom);
        fade = (spare - bottom).clamp(0, fade);
      }
      sealBottom = math.max(titleInset, height + bottom + fade);
    }
    final titlePadding = EdgeInsetsDirectional.fromSTEB(CampusGap.small, fade, CampusGap.small + titleInset, bottom);
    Widget? fallback() {
      if (showSeal) {
        return MangaBookSeal(
          title: sealTitle ?? fallbackTitle ?? title ?? '',
          padding: EdgeInsets.only(top: top, bottom: sealBottom),
        );
      }
      final name = fallbackTitle;
      if (name == null && sealTitle == null) return plainPlaceholder ? const SizedBox.shrink() : null;
      // 纯封面网格没有图外标题，须留出角标与续读触区，继续展示完整书名。
      return Container(
        decoration: MangaBookSeal._decoration(palette, sealTitle ?? name!),
        padding: EdgeInsets.fromLTRB(
          CampusGap.tight, _inset + (selecting ? _checkSize : badgeHeight), CampusGap.tight, titleInset + CampusGap.tight,
        ),
        child: name == null ? null : LayoutBuilder(builder: (context, bounds) {
          final lineHeight = campusTextHeight(context, '字', style: text);
          return Center(
            child: Text(
              name,
              maxLines: math.max(1, (bounds.maxHeight / lineHeight).floor()),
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
        if (overlayTitle case final name?)
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: CustomPaint(
              painter: _TitleShade(highContrast, fade),
              child: Padding(
                padding: titlePadding,
                child: Text(name, style: text, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
            ),
          ),
        if (hasBadge)
          PositionedDirectional(
            start: _inset,
            end: selecting ? _inset + _checkSize + CampusGap.tight : _inset,
            top: _inset,
            child: ExcludeSemantics(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: _badge(context, badgeStyle),
              ),
            ),
          ),
        // [人工决策-2026-12-29 21:46:00] 更新折叠组整组选取，封面右上角用减号区分半选。
        if (selecting)
          PositionedDirectional(
            end: smallSeal ? CampusGap.hairline : _inset,
            top: smallSeal ? CampusGap.hairline : _inset,
            child: Container(
              width: _checkSize,
              height: _checkSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                // 55% 向上取整到 8 位，避免白底取整到 #737373 后仅有 4.74:1。
                color: checked ? palette.accent : Colors.black.withAlpha((255 * .55).ceil()),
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
              border: checked && !smallSeal
                  ? Border.all(color: palette.accentText, width: 2.5)
                  : Border.all(color: palette.onSurface.withValues(alpha: .12)),
            ),
          ),
        ),
      ],
    );
    final content = ClipRRect(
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
    );
    if (semanticLabel == null && !hasBadge) return content;
    final label = [
      ?semanticLabel,
      if (unread > 0) '未读 $unread',
      if (offline > 0) '已离线 $offline',
      if (local) '本地',
      if (language.isNotEmpty) mangaLanguageLabel(language),
    ].join('，');
    if (semanticLabel == null) return Semantics(label: label, child: content);
    return Semantics(
      button: onTap != null,
      selected: selected,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      onLongPress: onLongPress,
      child: content,
    );
  }

  Widget _badge(BuildContext context, TextStyle style) {
    final palette = CampusPalette.of(context);
    final dark = Colors.black.withValues(alpha: .68);
    final count = unread > 999 ? '999+' : '$unread';
    final label = mangaShortLanguageLabel(language);
    return LayoutBuilder(
      builder: (context, box) {
        final entries = <Widget>[];
        var remaining = box.maxWidth;
        // 角标固定高度，按同一字号测量和绘制。首枚放不下后，后续角标一并省略。
        void pill(Color fill, {String? text, IconData? icon}) {
          if (remaining <= 0) return;
          final width = math.max(22.0, 2 * _badgePadding + (text == null
              ? _badgeIcon
              : campusTextWidth(context, text, style: style, textScaler: TextScaler.noScaling)));
          remaining -= width;
          if (remaining < 0) return;
          remaining -= _badgeGap;
          entries.add(Container(
            width: width,
            height: _badgeHeight,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: fill, borderRadius: BorderRadius.circular(6)),
            child: text == null
                ? CampusIcon(icon!, size: _badgeIcon, color: Colors.white)
                : Text(text, style: style, maxLines: 1, textScaler: TextScaler.noScaling),
          ));
        }
        // [人工决策-2026-12-30 21:04:24] 封面只保留未读、离线、本地与语言，连载状态通过书架筛选查看。
        if (unread > 0) pill(palette.accent, text: count);
        if (offline > 0) pill(Colors.black.withValues(alpha: .72), icon: CampusIcons.download);
        if (local) pill(dark, icon: CampusIcons.folder);
        if (label.isNotEmpty) pill(dark, text: label);
        return Row(mainAxisSize: MainAxisSize.min, spacing: _badgeGap, children: entries);
      },
    );
  }
}

/// 从书名第一行上方开始渐变，最多多铺 28dp。
class _TitleShade extends CustomPainter {
  const _TitleShade(this.highContrast, this.fade);
  final bool highContrast;
  final double fade;
  static const maxFade = 28.0;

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
  bool shouldRepaint(_TitleShade oldDelegate) => highContrast != oldDelegate.highContrast || fade != oldDelegate.fade;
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
