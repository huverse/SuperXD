import 'dart:convert';

enum AnimeMediaKind { playlist, key, stream }

const _uriKinds = {
  '#EXT-X-MEDIA': AnimeMediaKind.playlist,
  '#EXT-X-I-FRAME-STREAM-INF': AnimeMediaKind.playlist,
  '#EXT-X-IMAGE-STREAM-INF': AnimeMediaKind.playlist,
  '#EXT-X-RENDITION-REPORT': AnimeMediaKind.playlist,
  '#EXT-X-KEY': AnimeMediaKind.key,
  '#EXT-X-SESSION-KEY': AnimeMediaKind.key,
  '#EXT-X-SESSION-DATA': AnimeMediaKind.stream,
  '#EXT-X-MAP': AnimeMediaKind.stream,
  '#EXT-X-PART': AnimeMediaKind.stream,
  '#EXT-X-PRELOAD-HINT': AnimeMediaKind.stream,
};

// 逐项读取，避免误把引号内的逗号或 URI 字样当成属性边界。
final _attribute = RegExp(
  r'[ \t]*([A-Z0-9-]+)[ \t]*=[ \t]*(?:"([^"]*)"|([^, "\t]+))[ \t]*(?=,|$)',
);
final _externalAttribute = RegExp(
  r'(?:URI|URL|X-ASSET-LIST)\s*=',
  caseSensitive: false,
);
final _control = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\u2028\u2029]');

String _rewriteAttributes(
  String tag,
  String attributes,
  String Function(String) rewrite,
) {
  // 站点常把 JSON 转义后的斜线直接拼进清单。改写前统一路径分隔符，
  // 避免播放器把引号前的反斜线视为转义而改变属性边界。
  attributes = _slashes(attributes);
  String? address;
  var start = 0, end = 0;
  var clearKey = false;
  for (var offset = 0; offset <= attributes.length;) {
    final match = _attribute.matchAsPrefix(attributes, offset);
    if (match == null) throw const FormatException('HLS 属性格式错误');
    final name = match[1]!;
    if (name == 'URI') {
      if (address != null || match[2] == null) {
        throw const FormatException('HLS 地址属性重复或缺少引号');
      }
      address = match[2];
      start = match.start;
      end = match.end;
    } else if (name == 'METHOD') {
      clearKey = match[3] == 'NONE';
    } else if (name.endsWith('URI') || name.endsWith('URL')) {
      throw const FormatException('HLS 含未知外部引用');
    }
    offset = match.end + 1;
  }
  if (address == null) {
    if (tag == '#EXT-X-MEDIA' ||
        tag == '#EXT-X-SESSION-DATA' ||
        tag == '#EXT-X-KEY' && clearKey) {
      return attributes;
    }
    throw const FormatException('HLS 缺少地址属性');
  }
  return attributes.replaceRange(start, end, 'URI="${rewrite(address)}"');
}

/// [人工决策-2026-12-24 17:20:00] HLS 变量在网关内展开，只有显式开启过滤才移除插播。
/// 清单、密钥和分片统一经租约校验，不把上游地址和变量交给播放器。
/// [base] 是最终响应地址。直播分片清单随播放变化，不能复用旧快照。
({String text, bool cacheable}) rewriteAnimeMediaPlaylist(
  String text,
  Uri base,
  Uri Function(Uri target, AnimeMediaKind kind) localize, {
  bool filterAds = false,
  Map<String, String> imports = const {},
  Map<String, String>? exports,
}) {
  if (_control.hasMatch(text)) throw const FormatException('HLS 含控制字符');
  final variables = _Variables(base, imports);
  var references = 0;
  String local(String address, AnimeMediaKind? kind) {
    // 重复地址也占用改写后的正文空间，超限时整份拒绝，不截断时间轴。
    if (++references > 16384) throw const FormatException('HLS 引用过多');
    final expanded = _slashes(variables.expand(address)).trim();
    if (expanded.isEmpty || _control.hasMatch(expanded)) {
      throw const FormatException('HLS 地址为空或含控制字符');
    }
    final target = base.resolve(expanded);
    // 缺少 STREAM-INF 的裸行也可能是子清单，已有 EXTINF 的分片按原语义处理。
    kind ??= target.path.toLowerCase().endsWith('.m3u8')
        ? AnimeMediaKind.playlist
        : AnimeMediaKind.stream;
    return localize(target, kind).toString();
  }

  final output = StringBuffer();
  AnimeMediaKind? next;
  var cacheable = false;
  final lines = LineSplitter.split(text);
  for (final line in filterAds ? _filterAds(lines) : lines) {
    final value = line.trim();
    if (value.isEmpty) continue;
    if (output.isEmpty && value != '#EXTM3U') {
      throw const FormatException('缺少 HLS 清单头');
    }
    if (!value.startsWith('#')) {
      output.writeln(local(value, next));
      next = null;
      continue;
    }

    final colon = value.indexOf(':');
    final tag = (colon < 0 ? value : value.substring(0, colon)).toUpperCase();
    if (tag == '#EXT-X-DEFINE') {
      if (colon >= 0) variables.define(value.substring(colon + 1));
      continue;
    }
    if (tag == '#EXT-X-STREAM-INF' || tag == '#EXTINF') {
      if (next != null) throw const FormatException('缺少 HLS 资源');
      next = tag == '#EXTINF' ? AnimeMediaKind.stream : AnimeMediaKind.playlist;
      if (next == AnimeMediaKind.playlist) cacheable = true;
    } else if (tag == '#EXT-X-ENDLIST' ||
        tag == '#EXT-X-I-FRAME-STREAM-INF' ||
        tag == '#EXT-X-IMAGE-STREAM-INF') {
      cacheable = true;
    }
    final kind = _uriKinds[tag];
    if (kind != null) {
      final attributes = _rewriteAttributes(
        tag,
        value.substring(colon + 1),
        (address) => local(address, kind),
      );
      output.writeln('$tag:$attributes');
    } else {
      // 忽略外部调度、播放器指令和带外部引用的未知标签，保留普通自定义标签。
      if (tag == '#EXT-X-CONTENT-STEERING' ||
          tag == '#EXTVLCOPT' ||
          tag == '#KODIPROP' ||
          tag == '#EXTHTTP' ||
          tag != '#EXTINF' &&
              (_externalAttribute.hasMatch(value) || value.contains('://'))) {
        continue;
      }
      output.writeln(value);
    }
  }
  if (output.isEmpty || next != null) throw const FormatException('HLS 清单不完整');
  exports?.addAll(variables.definitions);
  return (text: output.toString(), cacheable: cacheable);
}

String _slashes(String raw) => raw.replaceAll(r'\/', '/').replaceAll(r'\', '/');

final _variable = RegExp(r'\{\$([a-zA-Z0-9_-]{1,128})\}');

final class _Variables {
  _Variables(this.base, this.imports);
  final Uri base;
  final Map<String, String> imports;
  final definitions = <String, String>{};
  int _remaining = 8 << 20;

  void define(String line) {
    final attributes = <String, String>{};
    for (var offset = 0; offset < line.length;) {
      final match = _attribute.matchAsPrefix(line, offset);
      if (match == null) return;
      attributes[match[1]!] = match[2] ?? match[3]!;
      offset = match.end + 1;
    }
    final name =
        attributes['NAME'] ?? attributes['IMPORT'] ?? attributes['QUERYPARAM'];
    if (name == null || name.length > 128) return;
    // 保留原始查询值的百分号编码，签名串中的 +、%2F 不能二次编码。
    final value = attributes.containsKey('IMPORT')
        ? imports[name]
        : attributes.containsKey('QUERYPARAM')
        ? base.query
              .split('&')
              .where((pair) => pair.startsWith('$name='))
              .firstOrNull
              ?.substring(name.length + 1)
        : attributes['VALUE'];
    if (value == null || value.length > 8192) return;
    if (definitions.length >= 128) throw const FormatException('HLS 变量过多');
    definitions[name] = value;
  }

  String expand(String input) {
    if (input.length > 8192) throw const FormatException('HLS 地址过长');
    if (!input.contains(r'{$')) return input;
    var length = input.length;
    final result = input.replaceAllMapped(_variable, (m) {
      final value = definitions[m[1]];
      if (value == null) throw const FormatException('HLS 变量未定义');
      length += value.length - m[0]!.length;
      _remaining -= value.length;
      if (length > 8192 || _remaining < 0) {
        throw const FormatException('HLS 变量展开超限');
      }
      return value;
    });
    if (result.contains(r'{$')) throw const FormatException('HLS 变量嵌套');
    return result;
  }
}

// 仅在普通点播里按不连续标记与 CUE 边界分组。直播、加密、分片字节范围与
// 初始化段依赖原始序号、偏移或上下文，不改动这些清单，避免误删或错解密。
Iterable<String> _filterAds(Iterable<String> input) {
  final groups = <_SegmentGroup>[];
  var group = _SegmentGroup();
  final lines = <String>[];
  var ended = false;
  var cue = false;
  var waiting = false;
  var longest = 0.0;
  var count = 0;
  for (final raw in input) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (++count > 65536) return input;
    final colon = line.indexOf(':');
    final tag = line.startsWith('#')
        ? (colon < 0 ? line : line.substring(0, colon)).toUpperCase()
        : '';
    switch (tag) {
      case '#EXT-X-KEY':
      case '#EXT-X-SESSION-KEY':
      case '#EXT-X-MAP':
      case '#EXT-X-PART':
      case '#EXT-X-BYTERANGE':
      case '#EXT-X-STREAM-INF':
        return input;
      case '#EXT-X-ENDLIST':
        ended = true;
      case '#EXT-X-DISCONTINUITY':
      case '#EXT-X-CUE-OUT':
      case '#EXT-X-CUE-IN':
        if (waiting) return input;
        if (group.duration > 0) {
          groups.add(group);
          group = _SegmentGroup();
        }
        if (tag == '#EXT-X-CUE-OUT') cue = true;
        if (tag == '#EXT-X-CUE-IN') cue = false;
        group.cue = cue;
        continue;
      case '#EXT-X-CUE-OUT-CONT':
        continue;
      case '#EXTINF':
        if (waiting || ended || colon < 0) return input;
        final duration = double.tryParse(
          line.substring(tag.length + 1).split(',').first,
        );
        if (duration == null || !duration.isFinite || duration <= 0) {
          return input;
        }
        group.duration += duration;
        if (group.duration > longest) longest = group.duration;
        waiting = true;
    }
    if (!line.startsWith('#')) {
      if (!waiting) return input;
      waiting = false;
    }
    if (tag == '#EXTINF' ||
        waiting ||
        tag == '#EXT-X-PROGRAM-DATE-TIME' ||
        tag == '#EXT-X-GAP' ||
        !line.startsWith('#')) {
      group.lines.add(line);
    } else {
      lines.add(line);
    }
  }
  if (waiting || cue || !ended || groups.isEmpty) return input;
  if (group.duration > 0) groups.add(group);
  // 明示 CUE 插播优先，否则移除相对正片明显较短的独立片段，保留所有并列最长组。
  final explicit = groups.any((g) => g.cue);
  final keep = groups
      .where(
        (g) => explicit
            ? !g.cue
            : g.duration == longest ||
                  g.duration >= 10 &&
                      g.duration >= longest * 0.3 &&
                      (g.duration >= 30 ||
                          g != groups.first && g != groups.last),
      )
      .toList();
  if (keep.isEmpty || keep.length == groups.length) return input;
  return [
    for (final line in lines)
      if (line.toUpperCase() != '#EXT-X-ENDLIST') line,
    for (final g in keep) ...[
      if (g != keep.first) '#EXT-X-DISCONTINUITY',
      ...g.lines,
    ],
    '#EXT-X-ENDLIST',
  ];
}

final class _SegmentGroup {
  final lines = <String>[];
  double duration = 0;
  bool cue = false;
}
