import 'dart:convert';

import 'package:crypto/crypto.dart';

enum AnimeDanmakuMode { scroll, top, bottom }

enum AnimeDanmakuSource { danDan, bilibili, gamer, local, room }

final class AnimeDanmakuItem {
  const AnimeDanmakuItem({
    required this.timeSec,
    required this.text,
    this.mode = AnimeDanmakuMode.scroll,
    this.colorArgb = 0xffffffff,
    this.source = AnimeDanmakuSource.local,
    this.selfSend = false,
  }) : _sources = null;

  AnimeDanmakuItem._merged(
    AnimeDanmakuItem first,
    this.text,
    this.selfSend,
    Set<AnimeDanmakuSource> sources,
  ) : timeSec = first.timeSec,
      mode = first.mode,
      colorArgb = first.colorArgb,
      source = first.source,
      _sources = Set.unmodifiable(sources);

  final double timeSec;
  final String text;
  final AnimeDanmakuMode mode;
  final int colorArgb;
  final AnimeDanmakuSource source;
  final bool selfSend;

  // 普通单条共用只读集合，逐帧按来源过滤时无需分配。
  static final _singletons = [
    for (final source in AnimeDanmakuSource.values)
      Set<AnimeDanmakuSource>.unmodifiable({source}),
  ];
  final Set<AnimeDanmakuSource>? _sources;
  Set<AnimeDanmakuSource> get sources => _sources ?? _singletons[source.index];

  // 微秒时间轴取安全整数范围，防止极大有限秒数乘倍率后溢出。
  static bool _validTime(num value) =>
      value >= 0 && value <= 0x1fffffffffffff ~/ Duration.microsecondsPerSecond;

  /// 复制并校验调用方提供的时间轴，同一时间保留输入顺序。
  static List<AnimeDanmakuItem> ordered(Iterable<AnimeDanmakuItem> items) {
    final copy = items.take(AnimeDanmakuParser.maxItems + 1).toList();
    if (copy.length > AnimeDanmakuParser.maxItems) {
      throw const FormatException('弹幕条数超限');
    }
    copy.removeWhere(
      (item) =>
          !_validTime(item.timeSec) ||
          item.text.length > AnimeDanmakuParser._maxDisplayLength ||
          item.text.trim().isEmpty,
    );
    return _ordered(copy);
  }

  Map<String, Object?> toJson() => {
    'timeSec': timeSec,
    'text': text,
    'mode': mode.name,
    'colorArgb': colorArgb,
    'source': source.name,
    'selfSend': selfSend,
    if (sources.length > 1) 'sources': [for (final s in sources) s.name],
  };
}

/// 输入按 UTF-8 字节计。整包超限或结构错误时拒收，坏行单独跳过。
abstract final class AnimeDanmakuParser {
  static const maxBytes = 16 * 1024 * 1024;
  static const maxItems = 100000;
  static const maxTextLength = 1024;
  // 合并后允许附加「 ×100000」。
  static const _maxDisplayLength = maxTextLength + 8;

  static void _checkSize(String input) {
    if (input.length > maxBytes) throw const FormatException('弹幕文件超过大小限制');
    if (input.length <= maxBytes ~/ 3) return;
    // 大文件不再为测长生成整份 UTF-8 副本。
    var bytes = 0;
    for (final rune in input.runes) {
      bytes += switch (rune) {
        <= 0x7f => 1,
        <= 0x7ff => 2,
        <= 0xffff => 3,
        _ => 4,
      };
      if (bytes > maxBytes) throw const FormatException('弹幕文件超过大小限制');
    }
  }

  static Object? _decode(String body) {
    _checkSize(body);
    // 解码前挡住深嵌套和海量空对象，避免小字节输入放大为庞大的对象图。
    var insideString = false;
    var depth = 0;
    var containers = 0;
    var separators = 0;
    for (var i = 0; i < body.length; i++) {
      final ch = body.codeUnitAt(i);
      if (ch == 34) {
        insideString = !insideString;
      } else if (insideString) {
        if (ch == 92) i++;
      } else if (ch == 91 || ch == 123) {
        if (++depth > 16 || ++containers > maxItems * 2 + 2) {
          throw const FormatException('弹幕结构过于复杂');
        }
      } else if (ch == 93 || ch == 125) {
        depth--;
      } else if (ch == 44 && ++separators > maxItems * 16) {
        throw const FormatException('弹幕字段过多');
      }
    }
    try {
      return jsonDecode(body.startsWith('\ufeff') ? body.substring(1) : body);
    } on FormatException {
      throw const FormatException('弹幕 JSON 格式错误');
    }
  }

  /// 本机文件导入与导出使用相同的格式识别。
  static List<AnimeDanmakuItem> parseFile(List<int> bytes) {
    final text = utf8.decode(bytes).trimLeft();
    if (text.startsWith('<')) return parseBilibiliXml(text);
    if (text.startsWith('{') && text.contains('"comments"')) {
      try {
        return parseDanDanPlay(text);
      } on FormatException {
        // 缓存也可能包含名为 comments 的文本或附加字段。
      }
    }
    return parseCache(text);
  }

  static List<AnimeDanmakuItem> parseDanDanPlay(String body) {
    final json = _decode(body);
    if (json is! Map<String, dynamic>) throw const FormatException('弹幕响应缺少对象');
    return _rows(json['comments'], cache: false);
  }

  /// 兼容旧数组和带 danmakus 的缓存，以及 [AnimeDanmakuItem.toJson]。
  static List<AnimeDanmakuItem> parseCache(String body) {
    final json = _decode(body);
    return _rows(
      json is Map<String, dynamic> ? json['danmakus'] : json,
      cache: true,
    );
  }

  static List<AnimeDanmakuItem> _rows(Object? data, {required bool cache}) {
    if (data is! List<dynamic>) throw const FormatException('弹幕列表格式错误');
    if (data.length > maxItems) throw const FormatException('弹幕条数超限');
    final items = <AnimeDanmakuItem>[];
    for (final row in data) {
      if (row is! Map<String, dynamic>) continue;
      final item = cache && row.containsKey('timeSec')
          ? _cached(row)
          : _comment(row['m'], row['p']);
      if (item != null) items.add(item);
    }
    return _ordered(items);
  }

  static final _modes = AnimeDanmakuMode.values.asNameMap();
  static final _sources = AnimeDanmakuSource.values.asNameMap();

  static AnimeDanmakuItem? _cached(Map<String, dynamic> row) {
    final time = row['timeSec'];
    final text = row['text'];
    final mode = _modes[row['mode'] ?? 'scroll'];
    final source = _sources[row['source'] ?? 'local'];
    final color = row['colorArgb'] ?? 0xffffffff;
    final self = row['selfSend'] ?? false;
    if (time is! num ||
        !AnimeDanmakuItem._validTime(time) ||
        text is! String ||
        text.length > _maxDisplayLength ||
        text.trim().isEmpty ||
        mode == null ||
        source == null ||
        color is! int ||
        color < 0 ||
        color > 0xffffffff ||
        self is! bool) {
      return null;
    }
    final item = AnimeDanmakuItem(
      timeSec: time.toDouble(),
      text: text,
      mode: mode,
      colorArgb: color,
      source: source,
      selfSend: self,
    );
    final tags = row['sources'];
    if (tags == null) return item;
    if (tags is! List<dynamic> || tags.length > _sources.length) return null;
    final sources = {source};
    for (final tag in tags) {
      final value = _sources[tag];
      if (value == null) return null;
      sources.add(value);
    }
    return AnimeDanmakuItem._merged(item, text, self, sources);
  }

  static AnimeDanmakuItem? _comment(
    Object? text,
    Object? attributes, {
    bool xml = false,
  }) {
    if (text is! String ||
        text.length > maxTextLength ||
        text.trim().isEmpty ||
        attributes is! String ||
        attributes.length > 1024) {
      return null;
    }
    final fields = attributes.split(',');
    // XML 在类型与 RGB 之间另有一个字号字段。
    if (fields.length < (xml ? 4 : 3)) return null;
    final time = double.tryParse(fields[0]);
    final type = int.tryParse(fields[1]);
    final color = int.tryParse(fields[xml ? 3 : 2]);
    if (time == null ||
        !AnimeDanmakuItem._validTime(time) ||
        type == null ||
        color == null ||
        color < 0 ||
        color > 0xffffff) {
      return null;
    }
    final origin = fields.length > 3 ? fields[3].toLowerCase() : '';
    return AnimeDanmakuItem(
      timeSec: time,
      text: text,
      mode: switch (type) {
        4 => AnimeDanmakuMode.bottom,
        5 => AnimeDanmakuMode.top,
        _ => AnimeDanmakuMode.scroll,
      },
      colorArgb: 0xff000000 | color,
      source: xml || origin.contains('bilibili')
          ? AnimeDanmakuSource.bilibili
          : origin.contains('gamer')
          ? AnimeDanmakuSource.gamer
          : AnimeDanmakuSource.danDan,
    );
  }

  static final _opening = RegExp(r'<d(?=[\s/>])');
  static final _attribute = RegExp(
    r'''\s+([^\s"'<>/=]+)\s*=\s*(?:"([^"<]*)"|'([^'<]*)')''',
  );
  static final _entity = RegExp(
    r'&(?:amp|lt|gt|apos|quot|#(?:\d{1,7}|x[\da-fA-F]{1,6}));',
  );

  static String _unescape(String input) =>
      input.replaceAllMapped(_entity, (match) {
        final entity = match[0]!;
        switch (entity) {
          case '&amp;':
            return '&';
          case '&lt;':
            return '<';
          case '&gt;':
            return '>';
          case '&quot;':
            return '"';
          case '&apos;':
            return "'";
        }
        final hex = entity[2] == 'x';
        final rune = int.parse(
          entity.substring(hex ? 3 : 2, entity.length - 1),
          radix: hex ? 16 : 10,
        );
        if (rune == 0 || rune > 0x10ffff || rune >= 0xd800 && rune <= 0xdfff) {
          return '\ufffd';
        }
        return String.fromCharCode(rune);
      });

  static int _tagEnd(String body, int offset) {
    var quote = 0;
    for (var i = offset; i < body.length; i++) {
      final ch = body.codeUnitAt(i);
      if (ch == 60) break;
      if (quote != 0) {
        if (ch == quote) quote = 0;
      } else if (ch == 34 || ch == 39) {
        quote = ch;
      } else if (ch == 62) {
        return i;
      }
    }
    throw const FormatException('弹幕 XML 标签不完整');
  }

  static String? _params(String body, int offset, int end) {
    // 按属性读取，防止把其他属性值里的 p= 片段误当作参数。
    if (body[end - 1] == '/') return null;
    while (offset < end) {
      final match = _attribute.matchAsPrefix(body, offset);
      if (match == null) break;
      if (match[1] == 'p') return match[2] ?? match[3];
      offset = match.end;
    }
    return null;
  }

  /// 只读 d 元素及其文本，跳过注释和处理指令，禁止 DTD 与外部实体。
  static List<AnimeDanmakuItem> parseBilibiliXml(String body) {
    _checkSize(body);
    final items = <AnimeDanmakuItem>[];
    var count = 0;
    var offset = 0;
    String? params;
    final message = StringBuffer();
    var oversized = false;
    void append(int start, int end, {bool literal = false}) {
      if (params == null || oversized || start >= end) return;
      // 最长的数字实体占十个码元。超长行直接跳过，不展开整段文本。
      if (end - start > maxTextLength * (literal ? 1 : 10)) {
        oversized = true;
        return;
      }
      final part = body.substring(start, end);
      message.write(literal ? part : _unescape(part));
      oversized = message.length > maxTextLength;
    }

    while (offset < body.length) {
      final start = body.indexOf('<', offset);
      if (start < 0) break;
      append(offset, start);
      final comment = body.startsWith('<!--', start);
      final cdata = body.startsWith('<![CDATA[', start);
      final instruction = body.startsWith('<?', start);
      if (comment || cdata || instruction) {
        final delimiter = cdata
            ? ']]>'
            : comment
            ? '-->'
            : '?>';
        final from =
            start +
            (cdata
                ? 9
                : comment
                ? 4
                : 2);
        final end = body.indexOf(delimiter, from);
        if (end < 0) throw const FormatException('弹幕 XML 未结束');
        if (cdata) append(from, end, literal: true);
        offset = end + delimiter.length;
        continue;
      }
      if (body.startsWith('<!', start)) {
        throw const FormatException('弹幕 XML 声明不受支持');
      }
      final end = _tagEnd(body, start + 1);
      offset = end + 1;
      if (_opening.matchAsPrefix(body, start) != null) {
        if (++count > maxItems) throw const FormatException('弹幕条数超限');
        message.clear();
        oversized = false;
        params = _params(body, start + 2, end);
      } else if (params != null &&
          body.substring(start, end).trimRight() == '</d') {
        final item = oversized
            ? null
            : _comment(message.toString(), params, xml: true);
        if (item != null) items.add(item);
        params = null;
      }
    }
    if (offset == 0 || params != null) {
      throw const FormatException('弹幕 XML 格式错误');
    }
    return _ordered(items);
  }
}

// 大部分缓存已经有序。仅乱序输入额外分配索引以保留同一时间的发送顺序。
List<AnimeDanmakuItem> _ordered(List<AnimeDanmakuItem> items) {
  for (var i = 1; i < items.length; i++) {
    if (items[i - 1].timeSec <= items[i].timeSec) continue;
    final indexed = items.indexed.toList()
      ..sort((a, b) {
        final time = a.$2.timeSec.compareTo(b.$2.timeSec);
        return time == 0 ? a.$1.compareTo(b.$1) : time;
      });
    for (var j = 0; j < items.length; j++) {
      items[j] = indexed[j].$2;
    }
    break;
  }
  return items;
}

final _separators = RegExp(r'[\s\p{P}\u200b-\u200d\ufeff]+', unicode: true);

// 保留原文展示。纯标点弹幕要按自身匹配，不能都变成同一个空串。
String _normalize(String text, {bool compress = false}) {
  final buffer = StringBuffer();
  for (final ch in text.runes) {
    buffer.writeCharCode(ch >= 0xff01 && ch <= 0xff5e ? ch - 0xfee0 : ch);
  }
  final folded = buffer.toString().trim().toLowerCase();
  final compact = folded.replaceAll(_separators, '');
  final key = compact.isEmpty ? folded : compact;
  if (!compress) return key;
  buffer.clear();
  var last = -1;
  var repeats = 0;
  for (final ch in key.runes) {
    repeats = ch == last ? repeats + 1 : 1;
    if (repeats <= 3) buffer.writeCharCode(ch);
    last = ch;
  }
  return buffer.toString();
}

/// [人工决策-2026-12-23 19:05:06] D7 屏蔽规则仅在配置变化时校验并编译。
final class AnimeDanmakuShield {
  static const maxRules = 200;
  static const maxLength = 64;

  final List<String> errors;
  final List<String> _keywords;
  final List<RegExp> _expressions;

  AnimeDanmakuShield._(this._keywords, this._expressions, List<String> errors)
    : errors = List.unmodifiable(errors);

  factory AnimeDanmakuShield(Iterable<String> rules) {
    final errors = <String>[];
    final words = <String>{};
    final expressions = <RegExp>[];
    var index = 0;
    for (final input in rules) {
      if (++index > maxRules) {
        errors.add('屏蔽规则超过 $maxRules 条');
        break;
      }
      final rule = input.trim();
      final regex =
          rule.length >= 2 && rule.startsWith('/') && rule.endsWith('/');
      final pattern = regex ? rule.substring(1, rule.length - 1) : rule;
      if (pattern.isEmpty || pattern.length > maxLength) {
        errors.add('第 $index 条屏蔽规则长度无效');
      } else if (!regex) {
        words.add(_normalize(pattern));
      } else if (!_withinBudget(pattern)) {
        errors.add('第 $index 条正则表达式过于复杂');
      } else {
        try {
          expressions.add(RegExp(pattern, unicode: true));
        } on FormatException {
          errors.add('第 $index 条正则表达式无效');
        }
      }
    }
    return AnimeDanmakuShield._(words.toList(), expressions, errors);
  }

  // Dart 正则不能设超时。只允许单个大范围量词，禁止重复分组、
  // 反向引用和环视，限制可选分支总数，以免短表达式造成灾难性回溯。
  static final _tokens = RegExp(
    r'\\.|\[(?:\\.|[^\]\\])*\]|\(\?:|\(\?|\{(\d+)(?:,(\d*))?\}|[?*+|)]|.',
    dotAll: true,
  );

  static bool _withinBudget(String pattern) {
    var wide = 0;
    var paths = 1;
    var afterGroup = false;
    for (final match in _tokens.allMatches(pattern)) {
      final token = match[0]!;
      if (token == '(?' ||
          token.startsWith(r'\k') ||
          token.length == 2 &&
              token.startsWith(r'\') &&
              int.tryParse(token[1]) != null) {
        return false;
      }
      if (token == '|' || token == '?') {
        if (token == '?' && afterGroup) return false;
        paths *= 2;
      } else if (token == '+' || token == '*') {
        if (afterGroup) return false;
        wide++;
      } else if (match[1] != null) {
        if (afterGroup) return false;
        final min = int.tryParse(match[1]!);
        final max = int.tryParse(match[2] ?? match[1]!);
        if (min == null || min > AnimeDanmakuParser.maxTextLength) return false;
        if (match[2] == '') {
          wide++;
        } else if (max == null ||
            max > AnimeDanmakuParser.maxTextLength ||
            min > max) {
          return false;
        } else if (max - min > 8) {
          wide++;
        } else {
          paths *= max - min + 1;
        }
      }
      if (wide > 1 || paths > 32) return false;
      afterGroup = token == ')';
    }
    return true;
  }

  bool blocks(String text) {
    if (text.length > AnimeDanmakuParser._maxDisplayLength) return true;
    if (_keywords.isNotEmpty) {
      final normalized = _normalize(text);
      for (final word in _keywords) {
        if (normalized.contains(word)) return true;
      }
    }
    for (final regex in _expressions) {
      if (regex.hasMatch(text)) return true;
    }
    return false;
  }
}

/// 同模式相邻五秒内连续合并，首条决定播放时刻、轨道、颜色和展示原文。
abstract final class AnimeDanmakuDedup {
  static const windowSec = 5;

  static List<AnimeDanmakuItem> merge(Iterable<AnimeDanmakuItem> items) {
    final groups = <_Group>[];
    final latest = <(AnimeDanmakuMode, String), _Group>{};
    for (final item in AnimeDanmakuItem.ordered(items)) {
      final key = (item.mode, _normalize(item.text, compress: true));
      final group = latest[key];
      if (group == null || item.timeSec - group.lastSec > windowSec) {
        final next = _Group(item);
        latest[key] = next;
        groups.add(next);
      } else {
        group.add(item);
      }
    }
    // 只在最终输出时构造一次带计数的文案和来源集合。
    return [for (final group in groups) group.merged];
  }
}

final class _Group {
  final AnimeDanmakuItem first;
  double lastSec;
  bool selfSend;
  int count = 1;
  Set<AnimeDanmakuSource>? _sources;

  _Group(this.first) : lastSec = first.timeSec, selfSend = first.selfSend;

  void add(AnimeDanmakuItem item) {
    lastSec = item.timeSec;
    selfSend |= item.selfSend;
    count++;
    (_sources ??= {...first.sources}).addAll(item.sources);
  }

  AnimeDanmakuItem get merged => count == 1
      ? first
      : AnimeDanmakuItem._merged(
          first,
          '${first.text} ×$count',
          selfSend,
          _sources!,
        );
}

/// [人工决策-2026-12-23 19:05:06] D7 凭据只由调用方注入，未配置时关闭此来源。
final class AnimeDanDanSigner {
  const AnimeDanDanSigner({this._appId = '', this._appSecret = ''});

  final String _appId;
  final String _appSecret;

  bool get enabled =>
      _appId.trim().isNotEmpty &&
      _appSecret.trim().isNotEmpty &&
      !_appId.contains('\r') &&
      !_appId.contains('\n');

  /// [timestamp] 取 UTC Unix 秒。只签实际请求路径，查询参数和片段不参与。
  Map<String, String> headers(String path, {required int timestamp}) {
    if (!enabled) return const {};
    final target = Uri.parse(path).path;
    final bytes = utf8.encode('$_appId$timestamp$target$_appSecret');
    return {
      'X-Auth': '1',
      'X-AppId': _appId,
      'X-Timestamp': timestamp.toString(),
      'X-Signature': base64Encode(sha256.convert(bytes).bytes),
    };
  }
}
