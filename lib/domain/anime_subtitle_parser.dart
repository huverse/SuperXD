import 'dart:convert';
import 'dart:math' as math;

enum AnimeSubtitleFormat { srt, webVtt, ass, ssa }

final class AnimeSubtitleCue {
  const AnimeSubtitleCue._({
    required this.startMs,
    required this.endMs,
    required this.text,
    this.settings = const {},
    this.tags = const [],
  });

  final int startMs;
  final int endMs;
  final String text;
  Duration get start => Duration(milliseconds: startMs);
  Duration get end => Duration(milliseconds: endMs);

  /// WebVTT 位置、方向等设置，保留百分比和锚点。
  final Map<String, String> settings;

  /// ASS / SSA 的覆盖块，去掉花括号，按出现顺序保留。
  final List<String> tags;
}

final class AnimeSubtitleTrack {
  AnimeSubtitleTrack._(this.format, this.cues, int offset)
    : _latestEnd = List.filled(cues.length, 0),
      _offsetMs = offset.clamp(-30000, 30000) {
    _index(0, cues.length);
  }

  final AnimeSubtitleFormat format;
  final List<AnimeSubtitleCue> cues;

  // 按起点二分，每个中点记录整段最晚结束时间。长字幕跨过大量短字幕时，
  // 仍可整段跳过已经过期的短字幕，反向拖动也不依赖上次扫描的游标。
  final List<int> _latestEnd;

  int _index(int lo, int hi) {
    if (lo == hi) return 0;
    final mid = (lo + hi) ~/ 2;
    final children = math.max(_index(lo, mid), _index(mid + 1, hi));
    return _latestEnd[mid] = math.max(cues[mid].endMs, children);
  }

  late int _offsetMs;

  /// 正值延后字幕，负值提前。缓存和索引都按字幕时间保存。
  int get offsetMs => _offsetMs;
  set offsetMs(int value) {
    final next = value.clamp(-30000, 30000);
    if (_offsetMs == next) return;
    _offsetMs = next;
    _active = const [];
    _cachedFrom = 0;
    _nextChange = 0;
  }

  List<AnimeSubtitleCue> _active = const [];
  int _cachedFrom = 0;
  int? _nextChange = 0;

  List<AnimeSubtitleCue> activeAt(Duration position) =>
      activeAtMs(position.inMilliseconds);

  /// 时间段左闭右开。同起点保持原始顺序，连续帧在字幕变更前复用结果。
  List<AnimeSubtitleCue> activeAtMs(int positionMs) {
    final time = positionMs - _offsetMs;
    if (time < 0 || cues.isEmpty) return const [];
    if (time >= _cachedFrom && (_nextChange == null || time < _nextChange!)) {
      return _active;
    }
    var lo = 0;
    var hi = cues.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (cues[mid].startMs <= time) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    _cachedFrom = time;
    _nextChange = lo == cues.length ? null : cues[lo].startMs;
    final active = <AnimeSubtitleCue>[];
    _collect(0, cues.length, lo, time, active);
    return _active = List.unmodifiable(active);
  }

  void _collect(
    int lo,
    int hi,
    int limit,
    int time,
    List<AnimeSubtitleCue> active,
  ) {
    if (lo >= limit || lo == hi) return;
    final mid = (lo + hi) ~/ 2;
    if (_latestEnd[mid] <= time) return;
    _collect(lo, mid, limit, time, active);
    if (mid >= limit) return;
    final cue = cues[mid];
    if (cue.endMs > time) {
      active.add(cue);
      if (_nextChange == null || cue.endMs < _nextChange!) {
        _nextChange = cue.endMs;
      }
    }
    _collect(mid + 1, hi, limit, time, active);
  }
}

abstract final class AnimeSubtitleParser {
  // [人工决策-2026-12-23 19:05:06] 按 UTF-8 字节和字幕条数设限，超限整轨拒收。
  static const maxBytes = 4 * 1024 * 1024;
  static const maxCues = 50000;

  /// 跳过单条时间非法、倒置或无正文的字幕，字节和条数超限抛 FormatException。
  static AnimeSubtitleTrack parse(
    String input, {
    AnimeSubtitleFormat? format,
    int offsetMs = 0,
  }) {
    if (input.length > maxBytes ||
        (input.length > maxBytes ~/ 3 &&
            utf8.encode(input).length > maxBytes)) {
      throw const FormatException('字幕超过 4 MiB');
    }
    final lines = LineSplitter.split(input, input.startsWith('\uFEFF') ? 1 : 0);
    final kind = format ?? _detect(lines);
    final parsed = switch (kind) {
      AnimeSubtitleFormat.ass || AnimeSubtitleFormat.ssa => _ass(lines),
      _ => _timed(lines, webVtt: kind == AnimeSubtitleFormat.webVtt),
    };
    final cues = <AnimeSubtitleCue>[];
    var ordered = true;
    for (final cue in parsed) {
      if (cues.length >= maxCues) {
        throw const FormatException('字幕超过 50000 条');
      }
      if (cues.isNotEmpty && cues.last.startMs > cue.startMs) ordered = false;
      cues.add(cue);
    }
    if (ordered) {
      return AnimeSubtitleTrack._(kind, List.unmodifiable(cues), offsetMs);
    }
    // List.sort 对相同键不保证稳定，双语字幕需用原始序号打破平局。
    final order = List.generate(cues.length, (i) => i)
      ..sort((a, b) {
        final byStart = cues[a].startMs.compareTo(cues[b].startMs);
        return byStart != 0 ? byStart : a.compareTo(b);
      });
    return AnimeSubtitleTrack._(
      kind,
      List.unmodifiable(order.map((i) => cues[i])),
      offsetMs,
    );
  }
}

AnimeSubtitleFormat _detect(Iterable<String> lines) {
  for (final line in lines) {
    final head = line.trim();
    if (head.startsWith('WEBVTT')) return AnimeSubtitleFormat.webVtt;
    if (head.contains('-->') && !head.startsWith(';')) break;
    if (head.toLowerCase() == '[events]') return AnimeSubtitleFormat.ass;
    if (_ssaHeader.hasMatch(head)) return AnimeSubtitleFormat.ssa;
  }
  return AnimeSubtitleFormat.srt;
}

final _ssaHeader = RegExp(r'^ScriptType:\s*v4\.00$', caseSensitive: false);
final _stamp = RegExp(r'^(?:(\d{1,6}):)?([0-5]\d):([0-5]\d)[,.](\d{1,3})$');

int? _milliseconds(String value) {
  final match = _stamp.firstMatch(value.trim());
  if (match == null) return null;
  final hours = int.parse(match[1] ?? '0');
  final seconds =
      (hours * 60 + int.parse(match[2]!)) * 60 + int.parse(match[3]!);
  return seconds * 1000 + int.parse(match[4]!.padRight(3, '0'));
}

final _space = RegExp(r'[ \t]');
final _metadata = RegExp(r'^(?:NOTE|STYLE|REGION)(?:[ \t]|$)');
final _setting = RegExp(
  r'(?:^|[ \t])(vertical|line|position|size|align|region):(\S+)',
);

Iterable<AnimeSubtitleCue> _timed(
  Iterable<String> lines, {
  required bool webVtt,
}) sync* {
  final it = lines.iterator;
  var pendingTime = false;
  while (pendingTime || it.moveNext()) {
    pendingTime = false;
    final line = it.current.trim();
    if (webVtt && _metadata.hasMatch(line)) {
      while (it.moveNext() && it.current.trim().isNotEmpty) {
        // 整块略过，注释中的时间轴不能生成字幕。
      }
      continue;
    }
    final arrow = line.indexOf('-->');
    if (arrow == -1) continue; // 序号、标识符和文件头。
    final start = _milliseconds(line.substring(0, arrow));
    final tail = line.substring(arrow + 3).trimLeft();
    final split = tail.indexOf(_space);
    final end = _milliseconds(split < 0 ? tail : tail.substring(0, split));
    final body = StringBuffer();
    while (it.moveNext() && it.current.trim().isNotEmpty) {
      // 部分导出器省略了条目间空行，下一条时间行也应结束当前条目并重新计数。
      final next = it.current.indexOf('-->');
      if (next > 0 && _milliseconds(it.current.substring(0, next)) != null) {
        pendingTime = true;
        break;
      }
      body.writeln(it.current);
    }
    if (start == null || end == null || start >= end) continue;
    final text = body.toString().replaceAllMapped(_markup, _plainText).trim();
    if (text.isEmpty) continue;
    yield AnimeSubtitleCue._(
      startMs: start,
      endMs: end,
      text: text,
      settings: webVtt && split >= 0
          ? Map.unmodifiable({
              for (final m in _setting.allMatches(tail, split)) m[1]!: m[2]!,
            })
          : const {},
    );
  }
}

// 单次替换，避免实体解码后的字面量再被当成标签。标签体不跨越下一个 '<'。
final _markup = RegExp(
  r'</?([a-z][\w-]*)(?:[.\s][^<>]*)?/?>|<(?:\d+:)?\d\d:\d\d\.\d{3}>'
  r'|&([a-z]{2,6}|#\d{1,7}|#x[\da-f]{1,6});',
  caseSensitive: false,
);

String _plainText(Match match) {
  final name = match[2];
  if (name == null) return match[1]?.toLowerCase() == 'br' ? '\n' : '';
  if (name.startsWith('#')) {
    final hex = name[1].toLowerCase() == 'x';
    final code = int.parse(name.substring(hex ? 2 : 1), radix: hex ? 16 : 10);
    if (code > 0 && code <= 0x10ffff && (code < 0xd800 || code > 0xdfff)) {
      return String.fromCharCode(code);
    }
    return '\uFFFD';
  }
  return switch (name) {
    'amp' => '&',
    'lt' => '<',
    'gt' => '>',
    'nbsp' => '\u00A0',
    'lrm' => '\u200E',
    'rlm' => '\u200F',
    'quot' => '"',
    'apos' => "'",
    _ => match[0]!,
  };
}

typedef _Columns = ({int count, int start, int end, int text});

_Columns? _columns(String format) {
  var count = 0;
  var start = -1;
  var end = -1;
  var text = -1;
  var offset = 0;
  while (true) {
    final comma = format.indexOf(',', offset);
    final name = format
        .substring(offset, comma < 0 ? null : comma)
        .trim()
        .toLowerCase();
    switch (name) {
      case 'start':
        start = count;
      case 'end':
        end = count;
      case 'text':
        text = count;
    }
    count++;
    if (comma < 0) break;
    offset = comma + 1;
  }
  if (start < 0 || end < 0 || text < 0) return null;
  return (count: count, start: start, end: end, text: text);
}

Iterable<AnimeSubtitleCue> _ass(Iterable<String> lines) sync* {
  var events = false;
  _Columns? columns;
  for (final raw in lines) {
    final line = raw.trim();
    if (line.startsWith('[') && line.endsWith(']')) {
      events = line.toLowerCase() == '[events]';
      // 没有 Format 行时，ASS Layer 和 SSA Marked 的时间与正文位置相同。
      columns = (count: 10, start: 1, end: 2, text: 9);
      continue;
    }
    if (!events) continue;
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    switch (line.substring(0, colon).trim().toLowerCase()) {
      case 'format':
        columns = _columns(line.substring(colon + 1));
      case 'dialogue':
        if (columns == null) continue;
        final cue = _dialogue(line.substring(colon + 1), columns);
        if (cue != null) yield cue;
    }
  }
}

final _override = RegExp(r'\{([^{}]*)\}|\\([Nnh])');

AnimeSubtitleCue? _dialogue(String row, _Columns columns) {
  int? start;
  int? end;
  void read(int i, int from, int to) {
    if (i == columns.start) start = _milliseconds(row.substring(from, to));
    if (i == columns.end) end = _milliseconds(row.substring(from, to));
  }

  // 从两侧向 Text 列收拢，正文内部的逗号（包含定位指令）不参与分列。
  var left = 0;
  var right = row.length;
  for (var i = 0; i < columns.text; i++) {
    final comma = row.indexOf(',', left);
    if (comma < 0) return null;
    read(i, left, comma);
    left = comma + 1;
  }
  for (var i = columns.count - 1; i > columns.text; i--) {
    if (right <= left) return null;
    final comma = row.lastIndexOf(',', right - 1);
    if (comma < left) return null;
    read(i, comma + 1, right);
    right = comma;
  }
  if (start == null || end == null || start! >= end!) return null;
  final tags = <String>[];
  final text = row.substring(left, right).replaceAllMapped(_override, (m) {
    final tag = m[1]?.trim();
    if (tag == null) return m[2] == 'h' ? '\u00A0' : '\n';
    if (tag.startsWith(r'\')) tags.add(tag);
    return '';
  }).trim();
  if (text.isEmpty) return null;
  return AnimeSubtitleCue._(
    startMs: start!,
    endMs: end!,
    text: text,
    tags: List.unmodifiable(tags),
  );
}
