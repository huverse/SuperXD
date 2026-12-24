import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart';

final class AnimeXPathBudgetException implements Exception {
  const AnimeXPathBudgetException(this.limit);

  final String limit;

  @override
  String toString() => 'AnimeXPathBudgetException($limit)';
}

final class AnimeXPathSyntaxException extends FormatException {
  const AnimeXPathSyntaxException(super.message);
}

/// HTML DOM 的属性本来是 Map 项。用快照提供父指针和节点值，不插入子树。
final class AnimeXPathAttribute extends Text {
  AnimeXPathAttribute._(Node owner, this.name, String value, this._ordinal)
    : super(value) {
    parentNode = owner;
  }

  final String name;
  final int _ordinal;

  @override
  int get nodeType => Node.ATTRIBUTE_NODE;
}

// html 的 tokenizer 对标签名、文档类型逐字符拼接，须在构树前拦截。
final _oversizedToken = RegExp(
  r'</?[a-z][^ \t\n\r\f/>]{1024}|<!doctype[^>]{4096}|&#x?[a-f0-9]{32}',
  caseSensitive: false,
);

/// 不可信响应统一从这里进入。按 UTF-8 字节数检查，避免先编码超大输入。
Document parseAnimeHtml(String html) {
  if (html.length > AnimeXPath.maxHtmlBytes ||
      utf8.encode(html).length > AnimeXPath.maxHtmlBytes) {
    throw const AnimeXPathBudgetException('maxHtmlBytes');
  }
  if (_oversizedToken.hasMatch(html)) {
    throw const AnimeXPathBudgetException('htmlToken');
  }
  try {
    return _BoundedParser(html).parse();
  } on FormatException {
    throw const AnimeXPathSyntaxException('HTML 字符实体无效');
  }
}

final class _BoundedParser extends HtmlParser {
  _BoundedParser(String super.input) : super(parseMeta: false);

  int _tokens = 0;
  int _work = 0;
  int _errors = 0;
  int _copies = 0;

  // HtmlParser 主循环每次处理或重新分派非错误令牌都先经过此处。
  // 在 DOM 分配期间限制嵌套和格式元素重建工作量，不等整棵树建完。
  @override
  bool inForeignContent(token, int type) {
    final depth = tree.openElements.length;
    final formatting = tree.activeFormattingElements;
    _work += depth + formatting.length + 1;
    // 错嵌表格的节点会被移到表格前，每次可能线性查找插入点。
    const tableContexts = {'table', 'tbody', 'tfoot', 'thead', 'tr'};
    if (tableContexts.contains(tree.openElements.lastOrNull?.localName)) {
      for (final element in tree.openElements.reversed) {
        if (element.localName == 'table') {
          _work += element.parentNode?.nodes.length ?? 0;
          break;
        }
      }
    }
    // 格式节点被提前闭合后，解析器可能重建整段并复制属性表。
    if (formatting.lastOrNull case final last?) {
      if (!tree.openElements.contains(last)) {
        for (final element in formatting.reversed) {
          if (element == null) break;
          _copies += 1 + element.attributes.length;
        }
      }
    }
    if (depth > 512 ||
        formatting.length > 512 ||
        _copies > 2 * AnimeXPath.maxVisitedNodes ||
        ++_tokens > 4 * AnimeXPath.maxVisitedNodes ||
        _work > 128 * AnimeXPath.maxVisitedNodes) {
      throw const AnimeXPathBudgetException('htmlTree');
    }
    return super.inForeignContent(token, type);
  }

  @override
  void parseError(
    span,
    String errorcode, [
    Map<String, Object?>? datavars = const {},
  ]) {
    // 沿用 HTML5 容错，舍弃可能含有原文的诊断。
    if (++_errors > AnimeXPath.maxVisitedNodes) {
      throw const AnimeXPathBudgetException('htmlErrors');
    }
  }
}

List<Node> queryNodes(Node root, String expr) =>
    AnimeXPath().queryNodes(root, expr);

List<String> queryStrings(Node root, String expr) =>
    AnimeXPath().queryStrings(root, expr);

String queryAttr(Node root, String expr, String attrName) =>
    AnimeXPath().queryAttr(root, expr, attrName);

String queryText(Node root, String expr) => AnimeXPath().queryText(root, expr);

void validateAnimeXPath(String expr) {
  _compile(expr);
}

int get animeXPathCacheSize => _cache.length;

// 每个节点只保存一次前序区间，反向轴按轴序过滤后再按起点排文档序。
final class _Interval {
  _Interval(this.start, this.sibling);
  final int start;
  final int sibling;
  late final int end;
}

/// 一份响应复用同一实例，所有查询共享访问和字符串预算。使用期间不修改 DOM。
/// [人工决策-2026-12-23 19:05:06] 只执行受限 XPath，超限整次失败。
final class AnimeXPath {
  static const maxHtmlBytes = 4 * 1024 * 1024;
  static const maxExprLength = 512;
  static const maxAstDepth = 32;
  static const maxVisitedNodes = 50000;
  // [人工决策-2026-12-24 17:20:00] 每次查询最多一万项。分集页常需跨线路
  // 反复遍历同一批节点，单独放宽全页索引和访问量，解析和字符串仍共用原预算。
  static const maxResults = 10000;

  AnimeXPath() : _indexLimit = maxVisitedNodes, _visitLimit = maxVisitedNodes;

  AnimeXPath.chapters()
    : _indexLimit = 2 * maxVisitedNodes,
      _visitLimit = 100 * maxResults;

  final int _indexLimit, _visitLimit;

  int _visits = 0;
  int _characters = 0;
  final _nodes = <Node>[];
  final _index = Map<Node, _Interval>.identity();
  final _attributes = <(Node, String), AnimeXPathAttribute>{};

  void _visit() {
    if (++_visits > _visitLimit) {
      throw const AnimeXPathBudgetException('maxVisitedNodes');
    }
  }

  String _read(String text) {
    // 反复选取含同一大段文本的祖先时，限制提取结果和谓词的累积膨胀。
    _characters += text.length;
    if (_characters > 4 * maxHtmlBytes) {
      throw const AnimeXPathBudgetException('stringValues');
    }
    return text;
  }

  void _ensureIndex(Node node) {
    if (node is AnimeXPathAttribute) {
      _attributes[(node.parentNode!, node.name)] = node;
      node = node.parentNode!;
    }
    if (_index.containsKey(node)) return;
    while (node.parentNode != null) {
      _visit();
      node = node.parentNode!;
    }
    // 在已有 DOM 上也限制索引。迭代遍历避免深层 HTML 引发栈溢出。
    var sibling = 0;
    while (true) {
      if (_nodes.length >= _indexLimit || _index.containsKey(node)) {
        throw const AnimeXPathBudgetException('maxVisitedNodes');
      }
      _index[node] = _Interval(_nodes.length, sibling);
      _nodes.add(node);
      if (node.nodes.isNotEmpty) {
        node = node.nodes.first;
        sibling = 0;
        continue;
      }
      while (true) {
        final entry = _index[node]!;
        entry.end = _nodes.length;
        final parent = node.parentNode;
        if (parent == null) return;
        sibling = entry.sibling + 1;
        if (sibling < parent.nodes.length) {
          node = parent.nodes[sibling];
          break;
        }
        node = parent;
      }
    }
  }

  int _compare(Node a, Node b) {
    final left = a is AnimeXPathAttribute ? a.parentNode! : a;
    final right = b is AnimeXPathAttribute ? b.parentNode! : b;
    final order = _index[left]!.start.compareTo(_index[right]!.start);
    if (order != 0) return order;
    final x = a is AnimeXPathAttribute ? a._ordinal : -1;
    final y = b is AnimeXPathAttribute ? b._ordinal : -1;
    return x.compareTo(y);
  }

  List<Node> queryNodes(Node root, String expr) {
    final paths = _compile(expr);
    _ensureIndex(root);
    _visit();
    final results = <Node>{};
    for (final path in paths) {
      var current = {root};
      for (final step in path) {
        final next = <Node>{};
        for (final node in current) {
          if (!step.deep) {
            _select(node, step, next);
          } else {
            // X//Y 相当于 X/descendant-or-self::node()/Y。
            // 每个父节点单独应用 [1] 等位置条件。
            for (final parent in _subtree(node, self: true)) {
              if (step.axis == 'child') {
                if (parent.nodes.isEmpty) continue;
              } else {
                _visit();
              }
              _select(parent, step, next);
            }
          }
        }
        current = next;
        if (current.isEmpty) break;
      }
      for (final node in current) {
        if (results.add(node) && results.length > maxResults) {
          throw const AnimeXPathBudgetException('maxResults');
        }
      }
    }
    return results.toList()..sort(_compare);
  }

  List<String> queryStrings(Node root, String expr) =>
      queryNodes(root, expr).map(_value).toList();

  String queryText(Node root, String expr) {
    final first = queryNodes(root, expr).firstOrNull;
    return first == null ? '' : _value(first);
  }

  String queryAttr(Node root, String expr, String attrName) {
    final first = queryNodes(root, expr).firstOrNull;
    final name = attrName.toLowerCase();
    if (first is AnimeXPathAttribute && first.name == name) {
      return _read(first.text);
    }
    return _read(first?.attributes[name] ?? '');
  }

  String _value(Node node) {
    if (node is Text || node is Comment) return _read(node.text ?? '');
    final text = StringBuffer();
    for (final child in _subtree(node)) {
      _visit();
      if (child is Text) text.write(_read(child.text));
    }
    return text.toString();
  }

  Iterable<Node> _subtree(Node node, {bool self = false}) {
    if (node is AnimeXPathAttribute) return self ? [node] : const [];
    final range = _index[node]!;
    return _nodes.getRange(range.start + (self ? 0 : 1), range.end);
  }

  Iterable<Node> _axis(Node node, _Step step) sync* {
    switch (step.axis) {
      case 'self':
        yield node;
      case 'parent':
        if (node.parentNode case final parent?) yield parent;
      case 'ancestor':
        for (var p = node.parentNode; p != null; p = p.parentNode) {
          yield p;
        }
      case 'child':
        yield* node.nodes;
      case 'descendant':
      case 'descendant-or-self':
        yield* _subtree(node, self: step.axis == 'descendant-or-self');
      case 'following-sibling':
      case 'preceding-sibling':
        if (node.parentNode == null || node is AnimeXPathAttribute) return;
        final siblings = node.parentNode!.nodes;
        final delta = step.axis == 'following-sibling' ? 1 : -1;
        var i = _index[node]!.sibling + delta;
        for (; i >= 0 && i < siblings.length; i += delta) {
          yield siblings[i];
        }
      case 'attribute':
        var ordinal = 0;
        for (final attr in node.attributes.entries) {
          _visit();
          final name = attr.key.toString();
          if (step.test == name || step.test == '*') {
            yield _attributes.putIfAbsent((
              node,
              name,
            ), () => AnimeXPathAttribute._(node, name, attr.value, ordinal));
            if (step.test != '*') return;
          }
          ordinal++;
        }
    }
  }

  void _select(Node node, _Step step, Set<Node> output) {
    final predicates = step.predicates;
    var matched = <Node>[];
    for (final item in _axis(node, step)) {
      _visit();
      final matches = switch (step.test) {
        'node()' => item is! DocumentType,
        'text()' => item.nodeType == Node.TEXT_NODE,
        '*' => item is Element || step.axis == 'attribute',
        _ =>
          step.axis == 'attribute' ||
              (item is Element && item.localName == step.test),
      };
      if (!matches) continue;
      if (predicates.isEmpty) {
        output.add(item);
      } else {
        matched.add(item);
      }
    }
    if (matched.isEmpty) return;
    for (final predicate in predicates) {
      final kept = <Node>[];
      for (var i = 0; i < matched.length; i++) {
        final value = predicate((this, matched[i], i + 1, matched.length));
        if (value is num ? value == i + 1 : _truth(value)) {
          kept.add(matched[i]);
        }
      }
      matched = kept;
    }
    output.addAll(matched);
  }
}

// 布尔值、数值、字符串和节点集（以字符串值列表表示）分开，空属性
// 在存在性判断中仍为真。text() 的比较可命中任意一个直接文本节点。
bool _truth(Object value) => switch (value) {
  bool b => b,
  num n => n != 0 && !n.isNaN,
  List<String> values => values.isNotEmpty,
  _ => value != '',
};

String _string(Object value) =>
    value is List<String> ? value.firstOrNull ?? '' : value.toString();

num _number(Object value) => switch (value) {
  bool b => b ? 1 : 0,
  num n => n,
  _ => double.tryParse(_string(value)) ?? double.nan,
};

bool _compareValues(AnimeXPath engine, String op, Object a, Object b) {
  if (op == '=' || op == '!=') {
    if (a is bool || b is bool) return (_truth(a) == _truth(b)) == (op == '=');
  }
  if (a is List<String>) {
    return a.any((item) => _compareValues(engine, op, item, b));
  }
  if (b is List<String>) {
    return b.any((item) => _compareValues(engine, op, a, item));
  }
  engine._visit();
  if (a is String) engine._read(a);
  if (b is String) engine._read(b);
  if (op == '*=') return _contains(a, b);
  if (op == '=' || op == '!=') {
    final equal = a is num || b is num ? _number(a) == _number(b) : a == b;
    return equal == (op == '=');
  }
  final x = _number(a);
  final y = _number(b);
  return switch (op) {
    '<' => x < y,
    '<=' => x <= y,
    '>' => x > y,
    '>=' => x >= y,
    _ => throw const AnimeXPathSyntaxException('未知比较符'),
  };
}

bool _contains(Object haystack, Object needle) {
  // 限制来自 DOM 的动态模式，避免超长的重复前缀导致二次复杂度。
  final pattern = _string(needle);
  if (pattern.length > AnimeXPath.maxExprLength) {
    throw const AnimeXPathBudgetException('containsPattern');
  }
  return _string(haystack).contains(pattern);
}

typedef _Context = (AnimeXPath engine, Node node, int position, int last);
typedef _Eval = Object Function(_Context);
typedef _Expr = ({int depth, _Eval eval});
typedef _Step = ({bool deep, String axis, String test, List<_Eval> predicates});
typedef _Paths = List<List<_Step>>;

// 只缓存闭包和路径结构，不捕获文档、执行实例或查询结果。
final _cache = <String, _Paths>{};

_Paths _compile(String source) {
  if (source.length > AnimeXPath.maxExprLength) {
    throw const AnimeXPathBudgetException('maxExprLength');
  }
  final paths = _cache.remove(source) ?? _Parser(source).parse();
  if (_cache.length >= 128) _cache.remove(_cache.keys.first);
  return _cache[source] = paths;
}

final class _Parser {
  _Parser(String source) {
    var offset = 0;
    while (offset < source.length) {
      final token = _token.matchAsPrefix(source, offset);
      if (token == null) _invalid();
      final value = token[0]!;
      if (value.trim().isNotEmpty) _tokens.add(value);
      offset = token.end;
    }
  }

  static final _token = RegExp(
    r'''\s+|//|::|\.\.|!=|>=|<=|\*=|'[^']*'|"[^"]*"|[a-zA-Z_][\w.-]*|\d+(?:\.\d+)?|[<>@.*=()\[\]/|,+-]''',
  );
  static final _name = RegExp(r'^[a-zA-Z_]');
  static final _space = RegExp(r'[ \t\r\n]+');
  static const _axes = {
    'child',
    'self',
    'parent',
    'ancestor',
    'descendant',
    'descendant-or-self',
    'following-sibling',
    'preceding-sibling',
  };
  static const _priority = {
    'or': 1,
    'and': 2,
    '=': 3,
    '!=': 3,
    '*=': 3,
    '<': 4,
    '>': 4,
    '<=': 4,
    '>=': 4,
    '+': 5,
    '-': 5,
  };

  final _tokens = <String>[];
  int _offset = 0;
  String get _current => _offset < _tokens.length ? _tokens[_offset] : '';

  Never _invalid() =>
      throw AnimeXPathSyntaxException('XPath 在第 ${_offset + 1} 个记号处无效');

  bool _take(String token) {
    if (_current != token) return false;
    _offset++;
    return true;
  }

  void _expect(String token) {
    if (!_take(token)) _invalid();
  }

  String _identifier() {
    if (!_name.hasMatch(_current)) _invalid();
    return _tokens[_offset++];
  }

  void _checkDepth(int depth) {
    if (depth > AnimeXPath.maxAstDepth) {
      throw const AnimeXPathBudgetException('maxAstDepth');
    }
  }

  _Paths parse() {
    // 历史规则用单独的 // 表示整页一条线路。
    if (_tokens.length == 1 && _current == '//') return [[]];
    final paths = <List<_Step>>[];
    do {
      var deep = _take('//');
      if (!deep) _take('/');
      final steps = <_Step>[];
      while (true) {
        _checkDepth(steps.length + 1);
        steps.add(_step(deep));
        deep = _take('//');
        if (!deep && !_take('/')) break;
      }
      paths.add(steps);
    } while (_take('|'));
    if (_current.isNotEmpty) _invalid();
    return paths;
  }

  _Step _step(bool deep) {
    var axis = 'child';
    String test;
    if (_take('.') || _take('..')) {
      axis = _tokens[_offset - 1] == '.' ? 'self' : 'parent';
      test = 'node()';
    } else if (_take('@')) {
      axis = 'attribute';
      test = _take('*') ? '*' : _identifier().toLowerCase();
    } else {
      if (_offset + 1 < _tokens.length && _tokens[_offset + 1] == '::') {
        axis = _identifier();
        if (!_axes.contains(axis)) _invalid();
        _expect('::');
      }
      test = _take('*') ? '*' : _identifier();
      if (_take('(')) {
        if (test != 'node' && test != 'text') _invalid();
        _expect(')');
        test = '$test()';
      } else {
        test = test.toLowerCase();
      }
    }
    final predicates = <_Eval>[];
    while (_take('[')) {
      predicates.add(_predicate(1).eval);
      _expect(']');
    }
    if (deep && axis == 'child' && predicates.isEmpty) {
      // 无位置筛选时可直接走前序区间，不为每个父节点创建迭代器。
      axis = 'descendant';
      deep = false;
    }
    return (deep: deep, axis: axis, test: test, predicates: predicates);
  }

  _Expr _predicate(int depth, [int minPriority = 1]) {
    _checkDepth(depth);
    var left = _primary(depth);
    while ((_priority[_current] ?? 0) >= minPriority) {
      final op = _tokens[_offset++];
      final right = _predicate(depth + 1, _priority[op]! + 1);
      final height = (left.depth > right.depth ? left.depth : right.depth) + 1;
      _checkDepth(height);
      left = (depth: height, eval: _binary(op, left.eval, right.eval));
    }
    return left;
  }

  _Eval _binary(String op, _Eval a, _Eval b) => switch (op) {
    'or' => (c) => _truth(a(c)) || _truth(b(c)),
    'and' => (c) => _truth(a(c)) && _truth(b(c)),
    '-' => (c) => _number(a(c)) - _number(b(c)),
    '+' => (c) => _number(a(c)) + _number(b(c)),
    _ => (c) => _compareValues(c.$1, op, a(c), b(c)),
  };

  _Expr _primary(int depth) {
    if (_take('(')) {
      final inner = _predicate(depth + 1);
      _expect(')');
      return inner;
    }
    if (_take('.')) return (depth: 1, eval: (c) => [c.$1._value(c.$2)]);
    if (_take('@')) {
      final name = _identifier().toLowerCase();
      return (
        depth: 1,
        eval: (c) => <String>[
          if (c.$2.attributes[name] case final value?) c.$1._read(value),
        ],
      );
    }
    final token = _current;
    if (token.startsWith("'") || token.startsWith('"')) {
      _offset++;
      final literal = token.substring(1, token.length - 1);
      return (depth: 1, eval: (_) => literal);
    }
    if (token.isNotEmpty &&
        token.codeUnitAt(0) >= 48 &&
        token.codeUnitAt(0) <= 57) {
      _offset++;
      final value = num.tryParse(token);
      if (value == null || !value.isFinite) _invalid();
      return (depth: 1, eval: (_) => value);
    }
    final name = _identifier();
    _expect('(');
    final args = <_Eval>[];
    var height = 1;
    if (!_take(')')) {
      do {
        final arg = _predicate(depth + 1);
        if (arg.depth >= height) height = arg.depth + 1;
        args.add(arg.eval);
      } while (_take(','));
      _expect(')');
    }
    _checkDepth(height);
    return (depth: height, eval: _function(name, args));
  }

  _Eval _function(String name, List<_Eval> args) => switch ((name, args)) {
    ('position', []) => (c) => c.$3,
    ('last', []) => (c) => c.$4,
    ('text', []) => (c) {
      final values = <String>[];
      for (final child in c.$2.nodes) {
        c.$1._visit();
        if (child is Text) values.add(c.$1._read(child.text));
      }
      return values;
    },
    ('not', [final value]) => (c) => !_truth(value(c)),
    ('contains', [final a, final b]) => (c) => _contains(a(c), b(c)),
    ('starts-with', [final a, final b]) => (c) => _string(
      a(c),
    ).startsWith(_string(b(c))),
    ('normalize-space', []) => (c) => _normalize(c, c.$1._value(c.$2)),
    ('normalize-space', [final arg]) => (c) => _normalize(c, _string(arg(c))),
    _ => _invalid(),
  };

  static String _normalize(_Context context, String value) {
    final s = context.$1._read(value).replaceAll(_space, ' ');
    if (s == ' ') return '';
    // XPath 只处理四种 XML 空白，保留不换行空格等其他字符。
    return s.substring(
      s.startsWith(' ') ? 1 : 0,
      s.endsWith(' ') ? s.length - 1 : null,
    );
  }
}
