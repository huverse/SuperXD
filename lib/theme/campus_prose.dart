import 'package:flutter/widgets.dart';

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
  static final _labelled = RegExp(r'^([^：。，；\n]{1,20})：(.+)$');
  static final _heading = RegExp(r'^[^：。，；]+：$');
  static final _cache = <String, List<CampusProseLine>>{};

  static List<CampusProseLine> parse(String text) {
    if (_cache[text] case final cached?) return cached;
    if (_cache.length >= 64) _cache.remove(_cache.keys.first);
    final lines = <CampusProseLine>[];
    for (final line in text.split('\n')) {
      if (line.isEmpty) {
        lines.add(const CampusProseSpacer());
        continue;
      }
      if (_numbered.firstMatch(line) case final match?) {
        final content = match[2]!;
        final labelled = _labelled.firstMatch(content);
        lines.add(CampusProseNumbered(
          number: match[1]!,
          label: labelled?[1],
          body: labelled == null ? content : labelled[2]!,
        ));
      } else if (_heading.hasMatch(line)) {
        lines.add(CampusProseHeading(line));
      } else if (_labelled.firstMatch(line) case final match?) {
        lines.add(CampusProseParagraph(label: match[1], body: match[2]!));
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
  }) => switch (line) {
    CampusProseSpacer() => SizedBox(height: spacerHeight),
    CampusProseHeading(:final text) => Padding(
      padding: EdgeInsets.only(bottom: bottomGap),
      child: Text(text, style: strong),
    ),
    CampusProseParagraph(:final label, :final body) => Padding(
      padding: EdgeInsets.only(bottom: bottomGap),
      child: _inline(label, body, base, strong),
    ),
    CampusProseNumbered(:final number, :final label, :final body) => Padding(
      padding: EdgeInsets.only(bottom: bottomGap),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$number. ', style: base),
          Expanded(child: _inline(label, body, base, strong)),
        ],
      ),
    ),
  };

  static Widget _inline(String? label, String body, TextStyle base, TextStyle strong) => label == null
      ? Text(body, style: base)
      : Text.rich(
          TextSpan(children: [TextSpan(text: '$label：', style: strong), TextSpan(text: body)]),
          style: base,
        );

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
