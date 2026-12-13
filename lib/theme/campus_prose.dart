import 'package:flutter/widgets.dart';

import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';

// 预解析后的单行说明结构，供长文档（协议、隐私政策）按段虚拟化按需构建与弹窗复用，避免每次构建反复切分字符串与跑正则。
sealed class CampusProseLine {
  const CampusProseLine();
}

final class CampusProseSpacer extends CampusProseLine {
  const CampusProseSpacer();
}

final class CampusProseHeading extends CampusProseLine {
  const CampusProseHeading(this.text);
  final String text;
}

final class CampusProseParagraph extends CampusProseLine {
  const CampusProseParagraph({this.label, required this.body});
  final String? label;
  final String body;
}

final class CampusProseNumbered extends CampusProseLine {
  const CampusProseNumbered({required this.number, this.label, required this.body});
  final String number;
  final String? label;
  final String body;
}

// 按行排版的长说明（协议、隐私政策、同意说明）：正文里用换行分好的几种行各有写法，扫读时一眼找得到：
// 「1. 正文」编号与正文两列，折行后与正文左缘对齐（悬挂缩进）；「登录：正文」冒号前的段内小标题半粗；
// 只有「本机：」这种以冒号结尾、没有别的标点的整行是小节标题，也半粗；空行是段落间距。文字本身原样显示。
class CampusProse extends StatelessWidget {
  const CampusProse(this.text, {super.key, this.style, this.gap = 8});
  final String text;
  final TextStyle? style;
  // 行与行之间的间距，空行再多空一份。
  final double gap;

  static final _numbered = RegExp(r'^(\d+)\.\s*(.+)$');
  static final _cache = <String, List<CampusProseLine>>{};

  static bool _hasPunctuationBefore(String text, int end) {
    for (var i = 0; i < end; i++) {
      switch (text.codeUnitAt(i)) {
        case 0xFF1A || 0x3002 || 0xFF0C || 0xFF1B: // ： 。 ， ；
          return true;
      }
    }
    return false;
  }

  static (String, String)? _splitLabelled(String text) {
    final colon = text.indexOf('：');
    if (colon < 1 || colon > 20 || colon >= text.length - 1) return null;
    if (_hasPunctuationBefore(text, colon)) return null;
    return (text.substring(0, colon), text.substring(colon + 1));
  }

  static bool _isHeading(String text) =>
      text.length >= 2 && text.endsWith('：') && !_hasPunctuationBefore(text, text.length - 1);

  static List<CampusProseLine> parse(String text) {
    if (_cache[text] case final cached?) return cached;
    if (_cache.length >= 64) _cache.remove(_cache.keys.first);
    final lines = <CampusProseLine>[];
    for (final line in text.split('\n')) {
      if (line.isEmpty) {
        lines.add(const CampusProseSpacer());
        continue;
      }
      final firstUnit = line.codeUnitAt(0);
      final numbered = firstUnit >= 0x30 && firstUnit <= 0x39 ? _numbered.firstMatch(line) : null;
      if (numbered != null) {
        final content = numbered[2]!;
        final labelled = _splitLabelled(content);
        lines.add(CampusProseNumbered(
          number: numbered[1]!,
          label: labelled?.$1,
          body: labelled == null ? content : labelled.$2,
        ));
      } else if (_isHeading(line)) {
        lines.add(CampusProseHeading(line));
      } else if (_splitLabelled(line) case (final label, final body)) {
        lines.add(CampusProseParagraph(label: label, body: body));
      } else {
        lines.add(CampusProseParagraph(body: line));
      }
    }
    return _cache[text] = List<CampusProseLine>.unmodifiable(lines);
  }

  static Widget buildLine(
    CampusProseLine line, {
    required TextStyle base,
    required TextStyle strong,
    required double bottomGap,
    required double spacerHeight,
    bool splitForSlide = false,
  }) => switch (line) {
    CampusProseSpacer() => SizedBox(height: spacerHeight),
    CampusProseHeading(:final text) => Padding(
      padding: EdgeInsets.only(bottom: bottomGap),
      child: Text(text, style: strong),
    ),
    CampusProseParagraph(:final label, :final body) => Padding(
      padding: EdgeInsets.only(bottom: bottomGap),
      child: _inline(label, body, base, strong, splitForSlide),
    ),
    CampusProseNumbered(:final number, :final label, :final body) => Padding(
      padding: EdgeInsets.only(bottom: bottomGap),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$number. ', style: base),
          Expanded(child: _inline(label, body, base, strong, splitForSlide)),
        ],
      ),
    ),
  };

  // 只在懒建条目时读取进场状态，不在落定时重排首屏，后续滚动加载的正文仍用整段。
  static bool splitOnEntry(BuildContext context) {
    if (!campusOhos || MediaQuery.disableAnimationsOf(context)) return false;
    final route = peekCampusModalRoute(context);
    return route != null && (route.offstage || route.animation?.status == AnimationStatus.forward);
  }

  static Text _inline(String? label, String body, TextStyle base, TextStyle strong, bool splitForSlide) =>
      paragraph(body, style: base, prefix: label == null ? null : TextSpan(text: '$label：', style: strong), splitForSlide: splitForSlide);

  static Text paragraph(String body, {
    required TextStyle style,
    TextSpan? prefix,
    bool splitForSlide = false,
    int runLength = 4,
  }) {
    assert(runLength > 0);
    final split = splitForSlide && body.length > 12;
    if (!split && prefix == null) return Text(body, style: style);
    final parts = <TextSpan>[?prefix];
    if (split) {
      // 鸿蒙 Impeller 会为一整段绘制指令收集字形。显式空样式让引擎按短片段剔除还在屏外的文字，
      // 仍由一个段落负责换行和读屏。先取一个完整字符再扩展，末组不足时也要保留。
      final cursor = body.characters.iterator;
      while (cursor.moveNext()) {
        cursor.expandNext(runLength - 1);
        parts.add(TextSpan(text: cursor.current, style: const TextStyle()));
      }
    } else {
      parts.add(TextSpan(text: body));
    }
    return Text.rich(TextSpan(children: parts), style: style);
  }

  @override
  Widget build(BuildContext context) {
    final base = DefaultTextStyle.of(context).style.merge(style);
    final strong = base.copyWith(fontWeight: FontWeight.w600);
    final parsed = parse(text);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final line in parsed)
          buildLine(line, base: base, strong: strong, bottomGap: gap, spacerHeight: gap),
      ],
    );
  }
}
