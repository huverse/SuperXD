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
  // HLS 引号内没有反斜线转义。部分播放器做转义会改变下一项 URI 的边界。
  if (attributes.contains(r'\')) throw const FormatException('HLS 属性含转义符');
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

/// [人工决策-2026-12-23 19:05:06] 所有分片依原顺序保留，引用统一经租约校验。
/// [base] 是最终响应地址。直播分片清单随播放变化，不能复用旧快照。
({String text, bool cacheable}) rewriteAnimeMediaPlaylist(
  String text,
  Uri base,
  Uri Function(Uri target, AnimeMediaKind kind) localize,
) {
  if (_control.hasMatch(text)) throw const FormatException('HLS 含控制字符');
  var references = 0;
  String local(String address, AnimeMediaKind? kind) {
    // 重复地址也占用改写后的正文空间，超限时整份拒绝，不截断时间轴。
    if (++references > 16384) throw const FormatException('HLS 引用过多');
    if (address.trim().isEmpty || address.contains(r'{$')) {
      throw const FormatException('HLS 地址为空或包含变量');
    }
    final target = base.resolve(address);
    // 缺少 STREAM-INF 的裸行也可能是子清单，已有 EXTINF 的分片按原语义处理。
    kind ??= target.path.toLowerCase().endsWith('.m3u8')
        ? AnimeMediaKind.playlist
        : AnimeMediaKind.stream;
    return localize(target, kind).toString();
  }

  final output = StringBuffer();
  AnimeMediaKind? next;
  var cacheable = false;
  for (final line in LineSplitter.split(text)) {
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
      // 动态改写主机、变量展开和外部插播列表均可能让播放器绕开网关。
      if (tag == '#EXT-X-CONTENT-STEERING' ||
          tag == '#EXT-X-DEFINE' ||
          tag == '#EXTVLCOPT' ||
          tag == '#KODIPROP' ||
          tag == '#EXTHTTP' ||
          tag.startsWith('#EXT-X-') && _externalAttribute.hasMatch(value)) {
        throw const FormatException('不支持动态 HLS 地址');
      }
      output.writeln(value);
    }
  }
  if (output.isEmpty || next != null) throw const FormatException('HLS 清单不完整');
  return (text: output.toString(), cacheable: cacheable);
}
