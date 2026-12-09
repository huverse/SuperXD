// Clean-room Markdown 与 LaTeX 数学公式预处理（独立原创实现，不引用或复制任何上游代码）：
// 将常见的 Markdown 标记与 LaTeX 公式（$...$、$$...$$、\(...\)、\[...]、\frac、\sqrt、^/_、希腊字母与运算符）
// 转为 Panache 服务端可排版的手写文本格式（^(...)、_(...)、a/b、√(...)、Unicode 数学符号），
// 同时原样保留 Panache 原生指令（--- 分页、>>> 右对齐、\begin{circuitikz}、![...](data:image/...) 与 ⟦...⟧）。

const _latexSymbols = <String, String>{
  // 希腊字母（小写）
  'alpha': 'α',
  'beta': 'β',
  'gamma': 'γ',
  'delta': 'δ',
  'epsilon': 'ε',
  'varepsilon': 'ε',
  'zeta': 'ζ',
  'eta': 'η',
  'theta': 'θ',
  'vartheta': 'θ',
  'iota': 'ι',
  'kappa': 'κ',
  'lambda': 'λ',
  'mu': 'μ',
  'nu': 'ν',
  'xi': 'ξ',
  'pi': 'π',
  'varpi': 'π',
  'rho': 'ρ',
  'varrho': 'ρ',
  'sigma': 'σ',
  'varsigma': 'ς',
  'tau': 'τ',
  'upsilon': 'υ',
  'phi': 'φ',
  'varphi': 'φ',
  'chi': 'χ',
  'psi': 'ψ',
  'omega': 'ω',
  // 希腊字母（大写）
  'Gamma': 'Γ',
  'Delta': 'Δ',
  'Theta': 'Θ',
  'Lambda': 'Λ',
  'Xi': 'Ξ',
  'Pi': 'Π',
  'Sigma': 'Σ',
  'Upsilon': 'Υ',
  'Phi': 'Φ',
  'Psi': 'Ψ',
  'Omega': 'Ω',
  // 算符、关系与集合符号
  'times': '×',
  'cdot': '·',
  'div': '÷',
  'pm': '±',
  'mp': '∓',
  'neq': '≠',
  'ne': '≠',
  'leq': '≤',
  'le': '≤',
  'geq': '≥',
  'ge': '≥',
  'approx': '≈',
  'equiv': '≡',
  'cong': '≅',
  'sim': '∼',
  'simeq': '≃',
  'propto': '∝',
  'infty': '∞',
  'partial': '∂',
  'nabla': '∇',
  'forall': '∀',
  'exists': '∃',
  'neg': '¬',
  'lnot': '¬',
  'land': '∧',
  'wedge': '∧',
  'lor': '∨',
  'vee': '∨',
  'oplus': '⊕',
  'otimes': '⊗',
  'in': '∈',
  'notin': '∉',
  'ni': '∋',
  'subset': '⊂',
  'subseteq': '⊆',
  'supset': '⊃',
  'supseteq': '⊇',
  'cup': '∪',
  'cap': '∩',
  'emptyset': '∅',
  'varnothing': '∅',
  'therefore': '∴',
  'because': '∵',
  'angle': '∠',
  'triangle': '△',
  'perp': '⊥',
  'parallel': '∥',
  'degree': '°',
  'circ': '°',
  'prime': '′',
  'star': '★',
  'ast': '*',
  'bullet': '•',
  'mid': '|',
  // 大算符与微积分
  'sum': '∑',
  'prod': '∏',
  'coprod': '∐',
  'int': '∫',
  'iint': '∬',
  'iiint': '∭',
  'oint': '∮',
  // 箭头与省略号
  'to': '→',
  'rightarrow': '→',
  'longrightarrow': '→',
  'leftarrow': '←',
  'longleftarrow': '←',
  'leftrightarrow': '↔',
  'longleftrightarrow': '↔',
  'uparrow': '↑',
  'downarrow': '↓',
  'Rightarrow': '⇒',
  'implies': '⇒',
  'Longrightarrow': '⇒',
  'Leftarrow': '⇐',
  'Longleftarrow': '⇐',
  'Leftrightarrow': '⇔',
  'iff': '⇔',
  'Longleftrightarrow': '⇔',
  'mapsto': '↦',
  'ldots': '…',
  'cdots': '⋯',
  'dots': '…',
  'vdots': '⋮',
  'ddots': '⋱',
  // 常见函数名
  'sin': 'sin',
  'cos': 'cos',
  'tan': 'tan',
  'cot': 'cot',
  'sec': 'sec',
  'csc': 'csc',
  'arcsin': 'arcsin',
  'arccos': 'arccos',
  'arctan': 'arctan',
  'sinh': 'sinh',
  'cosh': 'cosh',
  'tanh': 'tanh',
  'ln': 'ln',
  'log': 'log',
  'lg': 'lg',
  'exp': 'exp',
  'lim': 'lim',
  'max': 'max',
  'min': 'min',
  'sup': 'sup',
  'inf': 'inf',
  'det': 'det',
  'gcd': 'gcd',
  'deg': 'deg',
  'dim': 'dim',
  'arg': 'arg',
  'mod': 'mod',
  'quad': '  ',
  'qquad': '    ',
};

const _latexAccents = <String, String>{
  'vec': '\u{20d7}',
  'bar': '\u{0304}',
  'overline': '\u{0304}',
  'hat': '\u{0302}',
  'widehat': '\u{0302}',
  'tilde': '\u{0303}',
  'widetilde': '\u{0303}',
  'dot': '\u{0307}',
  'ddot': '\u{0308}',
  'underline': '\u{0332}',
};

const _blackboardChars = <String, String>{
  'N': 'ℕ',
  'Z': 'ℤ',
  'Q': 'ℚ',
  'R': 'ℝ',
  'C': 'ℂ',
  'H': 'ℍ',
  'P': 'ℙ',
  'E': '𝔼',
};

final _circuitBlockPattern = RegExp(r'\\begin\{circuitikz\}[\s\S]*?\\end\{circuitikz\}');
final _dataImagePattern = RegExp(r'!\[[^\]]*\]\(data:image/[^)]+\)');
final _structuredNodePattern = RegExp(r'⟦[^⟧]*⟧');
final _displayMathPattern = RegExp(r'\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]');
final _inlineParenMathPattern = RegExp(r'\\\((.+?)\\\)');
final _tableSeparatorLine = RegExp(r'^\s*\|?(?:\s*:?-{3,}:?\s*\|)+\s*:?-{3,}:?\s*\|?\s*$');
final _headingPrefix = RegExp(r'^\s{0,3}#{1,6}\s+');
final _trailingHashes = RegExp(r'\s+#+\s*$');
final _blockquotePrefix = RegExp(r'^\s{0,3}>\s?');
final _bulletPrefix = RegExp(r'^(\s*)[-*+]\s+');
final _markdownLink = RegExp(r'(?<!!)\[([^\]]+)\]\(([^)\s]+)\)');
final _boldDoubleStar = RegExp(r'\*\*([^*\n]+?)\*\*');
final _boldDoubleUnderscore = RegExp(r'(?<!\w)__([^_\n]+?)__(?!\w)');
final _strikePattern = RegExp(r'~~([^~\n]+?)~~');
final _inlineCodePattern = RegExp(r'`([^`\n]+?)`');
final _simpleOperandPattern = RegExp(r'^[A-Za-z0-9α-ωΑ-Ωπ°.%]+$');

String preparePanacheText(String input) {
  if (input.isEmpty) return input;
  final normalized = input.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final protected = <String>[];
  String stash(String value) {
    final token = '\u{E000}P${protected.length}\u{E001}';
    protected.add(value);
    return token;
  }

  // 1. 先保护 Panache 原生指令块、内嵌图与结构化节点，避免被 Markdown/LaTeX 规则误改。
  var working = normalized
      .replaceAllMapped(_circuitBlockPattern, (m) => stash(m.group(0)!))
      .replaceAllMapped(_dataImagePattern, (m) => stash(m.group(0)!))
      .replaceAllMapped(_structuredNodePattern, (m) => stash(m.group(0)!));

  // 2. 保护围栏代码块（去掉围栏行，内部原样保留，不触碰 ^/_ 或 Markdown 符号）。
  final lines = working.split('\n');
  final outLines = <String>[];
  var inFence = false;
  final fenceBuffer = <String>[];
  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.startsWith('```')) {
      if (inFence) {
        outLines.add(stash(fenceBuffer.join('\n')));
        fenceBuffer.clear();
        inFence = false;
      } else {
        inFence = true;
      }
      continue;
    }
    if (inFence) {
      fenceBuffer.add(line);
      continue;
    }
    outLines.add(line);
  }
  if (inFence && fenceBuffer.isNotEmpty) {
    outLines.add(stash(fenceBuffer.join('\n')));
  }
  working = outLines.join('\n');

  // 3. 转换块级公式（$$...$$、\[...\]）并暂存结果，避免后续 Markdown 清理破坏公式里的 * 或 _。
  working = working.replaceAllMapped(_displayMathPattern, (m) {
    final expr = (m.group(1) ?? m.group(2) ?? '').trim();
    if (expr.isEmpty) return '';
    return stash(convertLatexMath(expr));
  });

  // 4. 逐行清理 Markdown 语法并转换行内公式（$...$、\(...\)）。
  final processedLines = <String>[];
  for (final rawLine in working.split('\n')) {
    final trimmed = rawLine.trim();
    // 保留 Panache 分页符 `---`（不少于 3 个短横且不含其他字符）。
    if (trimmed.length >= 3 && trimmed.split('').every((ch) => ch == '-')) {
      processedLines.add(trimmed);
      continue;
    }
    // 跳过 Markdown 表格分隔行（如 | --- | :---: |）。
    if (_tableSeparatorLine.hasMatch(rawLine)) {
      continue;
    }
    var prefix = '';
    var line = rawLine;
    // 保留 Panache 右对齐标记 `>>>`。
    final rightAlign = RegExp(r'^(\s*>>>\s?)').firstMatch(line);
    if (rightAlign != null) {
      prefix = '>>> ';
      line = line.substring(rightAlign.end);
    } else if (_isPipeTableRow(line)) {
      line = _formatPipeTableRow(line);
    } else {
      line = line.replaceFirst(_blockquotePrefix, '');
      if (_headingPrefix.hasMatch(line)) {
        line = line.replaceFirst(_headingPrefix, '').replaceFirst(_trailingHashes, '');
      } else {
        line = line.replaceFirstMapped(_bulletPrefix, (m) => '${m.group(1)}• ');
      }
    }

    // 先把行内公式与行内代码抽出并暂存，防止下划线/星号被误伤。
    line = line.replaceAllMapped(_inlineCodePattern, (m) => stash(m.group(1)!));
    line = line.replaceAllMapped(_inlineParenMathPattern, (m) => stash(convertLatexMath(m.group(1)!)));
    line = _replaceInlineDollarMath(line, stash);

    // 清理行内 Markdown 强调与链接标记。
    line = line
        .replaceAllMapped(_markdownLink, (m) => m.group(1)!)
        .replaceAllMapped(_boldDoubleStar, (m) => m.group(1)!)
        .replaceAllMapped(_boldDoubleUnderscore, (m) => m.group(1)!)
        .replaceAllMapped(_strikePattern, (m) => m.group(1)!);

    processedLines.add('$prefix$line');
  }

  // 5. 还原所有暂存片段（嵌套还原最多两轮，处理公式/代码内部的暂存）。
  var result = processedLines.join('\n');
  final placeholder = RegExp(r'\u{E000}P(\d+)\u{E001}', unicode: true);
  for (var round = 0; round < 3; round++) {
    if (!result.contains('\u{E000}')) break;
    result = result.replaceAllMapped(placeholder, (m) {
      final index = int.parse(m.group(1)!);
      return index < protected.length ? protected[index] : m.group(0)!;
    });
  }
  return result;
}

bool _isPipeTableRow(String line) {
  final trimmed = line.trim();
  if (!trimmed.contains('|')) return false;
  return trimmed.startsWith('|') && trimmed.endsWith('|') && trimmed.length >= 3;
}

String _formatPipeTableRow(String line) {
  final trimmed = line.trim();
  final inner = trimmed.substring(1, trimmed.length - 1);
  final cells = inner.split('|').map((cell) => cell.trim()).toList();
  return cells.join('    ');
}

String _replaceInlineDollarMath(String line, String Function(String) stash) {
  if (!line.contains(r'$')) return line;
  final out = StringBuffer();
  var i = 0;
  while (i < line.length) {
    if (line[i] == r'\' && i + 1 < line.length && line[i + 1] == r'$') {
      out.write(r'$');
      i += 2;
      continue;
    }
    if (line[i] == r'$') {
      // 跳过孤立的 `$ `（如货币或占位符）和 `$$`。
      if (i + 1 >= line.length || line[i + 1] == r'$' || line[i + 1] == ' ' || line[i + 1] == '\t') {
        out.write(r'$');
        i++;
        continue;
      }
      var close = -1;
      for (var j = i + 1; j < line.length; j++) {
        if (line[j] == r'\' && j + 1 < line.length) {
          j++;
          continue;
        }
        if (line[j] == r'$') {
          if (j > i + 1 && line[j - 1] != ' ' && line[j - 1] != '\t') {
            close = j;
          }
          break;
        }
      }
      if (close != -1) {
        final rawExpr = line.substring(i + 1, close);
        out.write(stash(convertLatexMath(rawExpr)));
        i = close + 1;
        continue;
      }
    }
    out.write(line[i]);
    i++;
  }
  return out.toString();
}

// 将单段 LaTeX 数学表达式转为 Panache 手写引擎可直接排版的行内语法。
String convertLatexMath(String expr, {int depth = 0}) {
  if (depth > 12 || expr.isEmpty) return expr;
  final out = StringBuffer();
  var i = 0;
  while (i < expr.length) {
    final ch = expr[i];
    if (ch == r'\') {
      final parsed = _consumeCommand(expr, i, depth);
      out.write(parsed.text);
      i = parsed.next;
      continue;
    }
    if (ch == '^' || ch == '_') {
      final script = _consumeScript(expr, i, depth);
      out.write(script.text);
      i = script.next;
      continue;
    }
    if (ch == '{') {
      final group = _readBraced(expr, i);
      if (group != null) {
        out.write(convertLatexMath(group.content, depth: depth + 1));
        i = group.next;
        continue;
      }
    }
    if (ch == '}') {
      i++;
      continue;
    }
    if (ch == '\n' || ch == '\t') {
      out.write(' ');
      i++;
      continue;
    }
    out.write(ch);
    i++;
  }
  return out.toString().replaceAll(RegExp(r' {2,}'), ' ').trim();
}

({String text, int next}) _consumeCommand(String expr, int start, int depth) {
  if (start + 1 >= expr.length) return (text: '', next: start + 1);
  final nextChar = expr[start + 1];
  // 单符号转义命令：\, \; \: \! \{ \} \% \_ \& \\
  if (!_isAsciiLetter(nextChar)) {
    final replacement = switch (nextChar) {
      ',' || ';' || ':' || ' ' => ' ',
      '!' => '',
      r'\' => '\n',
      '{' || '}' || '%' || '_' || '&' || '#' || r'$' => nextChar,
      _ => nextChar,
    };
    return (text: replacement, next: start + 2);
  }
  var end = start + 1;
  while (end < expr.length && _isAsciiLetter(expr[end])) {
    end++;
  }
  final name = expr.substring(start + 1, end);

  if (name == 'left' || name == 'right' || name == 'big' || name == 'Big' || name == 'bigg' || name == 'Bigg' || name == 'displaystyle') {
    var cursor = _skipSpaces(expr, end);
    if (cursor < expr.length && expr[cursor] == '.') cursor++;
    return (text: '', next: cursor);
  }

  if (name == 'frac' || name == 'dfrac' || name == 'tfrac' || name == 'cfrac') {
    final first = _readLatexArgument(expr, end);
    if (first != null) {
      final second = _readLatexArgument(expr, first.next);
      if (second != null) {
        final num = convertLatexMath(first.content, depth: depth + 1);
        final den = convertLatexMath(second.content, depth: depth + 1);
        final numPart = _wrapFractionOperand(num);
        final denPart = _wrapFractionOperand(den);
        return (text: '$numPart/$denPart', next: second.next);
      }
    }
  }

  if (name == 'sqrt') {
    var cursor = _skipSpaces(expr, end);
    String? index;
    if (cursor < expr.length && expr[cursor] == '[') {
      final bracket = _readBracketed(expr, cursor);
      if (bracket != null) {
        index = convertLatexMath(bracket.content, depth: depth + 1);
        cursor = bracket.next;
      }
    }
    final arg = _readLatexArgument(expr, cursor);
    if (arg != null) {
      final body = convertLatexMath(arg.content, depth: depth + 1);
      if (index != null && index.isNotEmpty) {
        return (text: '\\sqrt[$index]{$body}', next: arg.next);
      }
      return (text: '√($body)', next: arg.next);
    }
    return (text: '√', next: end);
  }

  if (name == 'mathbb') {
    final arg = _readLatexArgument(expr, end);
    if (arg != null) {
      final mapped = arg.content.split('').map((c) => _blackboardChars[c] ?? c).join();
      return (text: mapped, next: arg.next);
    }
  }

  if (name == 'text' ||
      name == 'mathrm' ||
      name == 'mathbf' ||
      name == 'mathit' ||
      name == 'mathsf' ||
      name == 'mathtt' ||
      name == 'mathcal' ||
      name == 'operatorname' ||
      name == 'boldsymbol' ||
      name == 'bm' ||
      name == 'rm' ||
      name == 'bf') {
    final arg = _readLatexArgument(expr, end);
    if (arg != null) {
      final body = name == 'text' ? arg.content : convertLatexMath(arg.content, depth: depth + 1);
      return (text: body, next: arg.next);
    }
  }

  if (_latexAccents.containsKey(name)) {
    final combining = _latexAccents[name]!;
    final arg = _readLatexArgument(expr, end);
    if (arg != null) {
      final body = convertLatexMath(arg.content, depth: depth + 1);
      if (body.runes.length == 1) {
        return (text: '$body$combining', next: arg.next);
      }
      if (body.isNotEmpty) {
        return (text: '($body)$combining', next: arg.next);
      }
    }
  }

  if (_latexSymbols.containsKey(name)) {
    return (text: _latexSymbols[name]!, next: end);
  }

  // 未知命令去掉反斜杠，保持可读性而非原样输出反斜杠。
  return (text: name, next: end);
}

({String text, int next}) _consumeScript(String expr, int start, int depth) {
  final marker = expr[start];
  final arg = _readLatexArgument(expr, start + 1);
  if (arg == null) return (text: marker, next: start + 1);
  final raw = arg.content.trim();
  // `^\circ` 或 `^{\circ}` 直接转为角度符号 `°`。
  if (marker == '^' && (raw == r'\circ' || raw == '°')) {
    return (text: '°', next: arg.next);
  }
  final converted = convertLatexMath(raw, depth: depth + 1);
  if (converted.isEmpty) return (text: '', next: arg.next);
  return (text: '$marker($converted)', next: arg.next);
}

String _wrapFractionOperand(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return '()';
  if (_simpleOperandPattern.hasMatch(trimmed)) return trimmed;
  return '($trimmed)';
}

({String content, int next})? _readLatexArgument(String expr, int start) {
  final cursor = _skipSpaces(expr, start);
  if (cursor >= expr.length) return null;
  if (expr[cursor] == '{') return _readBraced(expr, cursor);
  if (expr[cursor] == r'\') {
    var end = cursor + 1;
    if (end < expr.length && _isAsciiLetter(expr[end])) {
      while (end < expr.length && _isAsciiLetter(expr[end])) {
        end++;
      }
    } else if (end < expr.length) {
      end++;
    }
    return (content: expr.substring(cursor, end), next: end);
  }
  return (content: expr[cursor], next: cursor + 1);
}

({String content, int next})? _readBraced(String expr, int openIndex) {
  if (openIndex >= expr.length || expr[openIndex] != '{') return null;
  var depth = 0;
  for (var i = openIndex; i < expr.length; i++) {
    if (expr[i] == r'\' && i + 1 < expr.length) {
      i++;
      continue;
    }
    if (expr[i] == '{') {
      depth++;
    } else if (expr[i] == '}') {
      depth--;
      if (depth == 0) {
        return (content: expr.substring(openIndex + 1, i), next: i + 1);
      }
    }
  }
  return null;
}

({String content, int next})? _readBracketed(String expr, int openIndex) {
  if (openIndex >= expr.length || expr[openIndex] != '[') return null;
  var depth = 0;
  for (var i = openIndex; i < expr.length; i++) {
    if (expr[i] == '[') {
      depth++;
    } else if (expr[i] == ']') {
      depth--;
      if (depth == 0) {
        return (content: expr.substring(openIndex + 1, i), next: i + 1);
      }
    }
  }
  return null;
}

int _skipSpaces(String expr, int index) {
  var cursor = index;
  while (cursor < expr.length && (expr[cursor] == ' ' || expr[cursor] == '\t')) {
    cursor++;
  }
  return cursor;
}

bool _isAsciiLetter(String ch) {
  final code = ch.codeUnitAt(0);
  return (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
}
