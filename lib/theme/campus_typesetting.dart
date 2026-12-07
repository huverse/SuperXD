import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

const _textMeasureCacheLimit = 256;
final _singleLineMeasureCache = <Object, (double, double)>{};
bool _listeningSystemFonts = false;

void _ensureFontInvalidation() {
  if (_listeningSystemFonts) return;
  _listeningSystemFonts = true;
  PaintingBinding.instance.systemFonts.addListener(_singleLineMeasureCache.clear);
}

(double, double) _measureSingleLine(BuildContext context, String text, {TextStyle? style, TextScaler? textScaler}) {
  _ensureFontInvalidation();
  final defaults = DefaultTextStyle.of(context);
  var effective = defaults.style.merge(style);
  if (MediaQuery.boldTextOf(context)) effective = effective.merge(const TextStyle(fontWeight: FontWeight.bold));
  final direction = Directionality.of(context);
  final locale = Localizations.maybeLocaleOf(context);
  final scaler = textScaler ?? MediaQuery.textScalerOf(context);
  final scaledFont = scaler.scale(effective.fontSize ?? 14);
  final scaledUnit = scaler.scale(100);
  final heightBehavior = defaults.textHeightBehavior;
  final key = (text, effective, direction, locale, scaledFont, scaledUnit, heightBehavior);
  final cached = _singleLineMeasureCache.remove(key);
  if (cached != null) {
    _singleLineMeasureCache[key] = cached;
    return cached;
  }
  final painter = TextPainter(
    text: TextSpan(text: text, style: effective),
    textDirection: direction,
    locale: locale,
    textScaler: scaler,
    textHeightBehavior: heightBehavior,
    maxLines: 1,
  )..layout();
  final metrics = (painter.width, painter.height);
  painter.dispose();
  if (_singleLineMeasureCache.length >= _textMeasureCacheLimit) {
    _singleLineMeasureCache.remove(_singleLineMeasureCache.keys.first);
  }
  _singleLineMeasureCache[key] = metrics;
  return metrics;
}

// 按 Text 实际排版的口径量文字：合并 DefaultTextStyle（主题给正文带了字距）、系统「粗体文本」时同样加粗（Text 自己会加粗），
// 带上字号缩放、语言与方向。少了任何一项，量出来就比画出来的窄，按它定宽的格子会把末字裁掉（10-27 iPhone 系统字体下「09:40」缺半个 0）。
// 凡按文字尺寸决定布局的都用它，不自己 new TextPainter；用完调用方 dispose。textScaler 给了就按它量（界面页算别的字号下排不排得开），默认是当前字号。
TextPainter campusTextPainter(BuildContext context, String text, {TextStyle? style, int? maxLines, double maxWidth = double.infinity, TextScaler? textScaler}) {
  var effective = DefaultTextStyle.of(context).style.merge(style);
  if (MediaQuery.boldTextOf(context)) effective = effective.merge(const TextStyle(fontWeight: FontWeight.bold));
  return TextPainter(
    text: TextSpan(text: text, style: effective),
    textDirection: Directionality.of(context),
    locale: Localizations.maybeLocaleOf(context),
    textScaler: textScaler ?? MediaQuery.textScalerOf(context),
    textHeightBehavior: DefaultTextStyle.of(context).textHeightBehavior,
    maxLines: maxLines,
  )..layout(maxWidth: maxWidth);
}

double campusTextWidth(BuildContext context, String text, {TextStyle? style, TextScaler? textScaler}) =>
    _measureSingleLine(context, text, style: style, textScaler: textScaler).$1;

double campusTextHeight(BuildContext context, String text, {TextStyle? style, TextScaler? textScaler}) =>
    _measureSingleLine(context, text, style: style, textScaler: textScaler).$2;

// 小图标与一段文字的第一行垂直居中时，图标顶上要留的距离：按这段文字在当前字号、字体与粗体文本下的单行实际高度量，
// 不写死行高倍数（以前写 14×字号×1.43，Maple、宋体与系统字体的行高各不相同，换了字体就对不齐）。
double campusLineInset(BuildContext context, double iconSize, {TextStyle? style}) =>
    math.max(0.0, (_measureSingleLine(context, '字', style: style).$2 - iconSize) / 2);

// 一行字在当前字号下比标准字号（100%）高出多少（比标准小时为负）：外框按「标准字号下的设计高度 + 这一行多出来的」长高。
// 底栏、分段控件这类外框里图标、内边距与触区不随字号变，只有文字那一行跟着长；以前写成「设计高度 × 字号倍数」，
// 图标与留白一起放大，大字号下底栏高出一截、选中胶囊又高又空（11-25 用户截图）。textScaler 给了就按它量（底栏的字有放大上限）。
double campusLineGrowth(BuildContext context, {TextStyle? style, TextScaler? textScaler}) {
  final scaled = _measureSingleLine(context, '字', style: style, textScaler: textScaler).$2;
  final standard = _measureSingleLine(context, '字', style: style, textScaler: TextScaler.noScaling).$2;
  return scaled - standard;
}

// 短句换行均衡（同 CSS text-wrap: balance）：一行放不下时，在不增加行数的前提下把各行排得尽量一样长，
// 末行不剩一两个字（「马克思主义基本原 / 理」排成「马克思主义 / 基本原理」）。只管四行以内的短句（课名、教室、提示），
// 更长的段落照常排。量的是子组件自己的排版，支持外层 IntrinsicHeight；居中对齐时收窄后的文字仍居中。
// expandWhenWrapped：折了行时仍占满给的宽度（Wrap 里的一项：收窄后不让下一项挤到它右边，见 dot_separated_text.dart）。
class BalancedText extends StatelessWidget {
  const BalancedText(this.text, {super.key, this.style, this.textAlign, this.expandWhenWrapped = false});
  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final bool expandWhenWrapped;

  @override
  Widget build(BuildContext context) => _Balanced(centered: textAlign == TextAlign.center, expand: expandWhenWrapped, child: Text(text, style: style, textAlign: textAlign));
}

class _Balanced extends SingleChildRenderObjectWidget {
  const _Balanced({required this.centered, required this.expand, required super.child});
  final bool centered;
  final bool expand;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderBalanced(centered, expand);

  @override
  void updateRenderObject(BuildContext context, _RenderBalanced renderObject) => renderObject
    ..centered = centered
    ..expand = expand;
}

class _RenderBalanced extends RenderShiftedBox {
  _RenderBalanced(this._centered, this._expand) : super(null);
  bool _centered;
  set centered(bool value) {
    if (value == _centered) return;
    _centered = value;
    markNeedsLayout();
  }

  bool _expand;
  set expand(bool value) {
    if (value == _expand) return;
    _expand = value;
    markNeedsLayout();
  }

  double? _cachedIntrinsicWidth;
  double? _cachedMaxWidth;
  double? _cachedBalancedWidth;
  bool _cachedWrapped = false;

  @override
  void markNeedsLayout() {
    _cachedIntrinsicWidth = null;
    _cachedMaxWidth = null;
    _cachedBalancedWidth = null;
    _cachedWrapped = false;
    super.markNeedsLayout();
  }

  double _intrinsicWidth(RenderBox child) =>
      _cachedIntrinsicWidth ??= child.getMaxIntrinsicWidth(double.infinity);

  // 折了行（一行放不下）且要占满时，自己的宽度取给的最大宽度；复用 _balancedWidth 已量过的固有宽度避免二次排版。
  Size _sizeFor(RenderBox child, Size childSize, BoxConstraints constraints) {
    final wrapped = _expand && constraints.maxWidth.isFinite && (_cachedMaxWidth == constraints.maxWidth ? _cachedWrapped : _intrinsicWidth(child) > constraints.maxWidth);
    return constraints.constrain(wrapped ? Size(constraints.maxWidth, childSize.height) : childSize);
  }

  // 行数不变的最窄宽度；一行放得下（直接走固有最大宽快路径，省下二分查找排版）或超过四行时就是给的最大宽度。
  double _balancedWidth(RenderBox child, double maxWidth) {
    if (!maxWidth.isFinite) return maxWidth;
    if (_cachedMaxWidth == maxWidth && _cachedBalancedWidth != null) return _cachedBalancedWidth!;
    final intrinsic = _intrinsicWidth(child);
    _cachedWrapped = intrinsic > maxWidth;
    if (!_cachedWrapped) {
      _cachedMaxWidth = maxWidth;
      return _cachedBalancedWidth = maxWidth;
    }
    final height = child.getDryLayout(BoxConstraints(maxWidth: maxWidth)).height;
    final line = child.getDryLayout(const BoxConstraints()).height;
    if (line <= 0 || height < line * 1.5 || height > line * 4.5) {
      _cachedMaxWidth = maxWidth;
      return _cachedBalancedWidth = maxWidth;
    }
    var low = maxWidth * line / height / 2, high = maxWidth;
    for (var step = 0; step < 10 && high - low > .5; step++) {
      final middle = (low + high) / 2;
      if (child.getDryLayout(BoxConstraints(maxWidth: middle)).height <= height + .5) {
        high = middle;
      } else {
        low = middle;
      }
    }
    _cachedMaxWidth = maxWidth;
    return _cachedBalancedWidth = high.ceilToDouble();
  }

  BoxConstraints _childConstraints(RenderBox child, BoxConstraints constraints) {
    final width = math.min(constraints.maxWidth, _balancedWidth(child, constraints.maxWidth));
    return BoxConstraints(maxWidth: width, minHeight: constraints.minHeight, maxHeight: constraints.maxHeight);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return constraints.smallest;
    return _sizeFor(child, child.getDryLayout(_childConstraints(child, constraints)), constraints);
  }

  @override
  void performLayout() {
    final child = this.child!;
    child.layout(_childConstraints(child, constraints), parentUsesSize: true);
    size = _sizeFor(child, child.size, constraints);
    (child.parentData! as BoxParentData).offset = Offset(_centered ? (size.width - child.size.width) / 2 : 0, 0);
  }

  @override
  double computeMinIntrinsicHeight(double width) => child?.getMinIntrinsicHeight(width) ?? 0;
  @override
  double computeMaxIntrinsicHeight(double width) => child?.getMaxIntrinsicHeight(width) ?? 0;
  @override
  double computeMinIntrinsicWidth(double height) => child?.getMinIntrinsicWidth(height) ?? 0;
  @override
  double computeMaxIntrinsicWidth(double height) => child?.getMaxIntrinsicWidth(height) ?? 0;
}
