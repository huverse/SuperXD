import 'dart:convert';

import 'package:superxd/domain/anime_export.dart';

const _invalid = FormatException('离线播放清单无效');
final _segment = RegExp(r'^seg_\d{1,5}\.ts$');
final _duration = RegExp(r'^#EXTINF:(\d+(?:\.\d*)?)(?:,|$)');
final _tag = RegExp(
  r'^#EXT-X-(?:DISCONTINUITY|INDEPENDENT-SEGMENTS|GAP|PLAYLIST-TYPE:(?:VOD|EVENT)|'
  r'(?:VERSION|TARGETDURATION|MEDIA-SEQUENCE|DISCONTINUITY-SEQUENCE):\d+|'
  r'BYTERANGE:\d+(?:@\d+)?|PROGRAM-DATE-TIME:[\dTZ:.+-]+)$',
);

// 同名属性在不同标签上含义不同。只接受本机生成的文件名，任何 URI 规范化前先核对原文。
final _mediaUri = RegExp(r'^"seg_\d{1,5}\.ts"$');
final _byteRange = RegExp(r'^"\d+(?:@\d+)?"$');
final _flag = RegExp(r'^(?:YES|NO)$');
final _attributes = {
  '#EXT-X-MAP': {'URI': _mediaUri, 'BYTERANGE': _byteRange},
  '#EXT-X-PART': {
    'URI': _mediaUri,
    'BYTERANGE': _byteRange,
    'DURATION': RegExp(r'^\d+(?:\.\d*)?$'),
    'INDEPENDENT': _flag,
    'GAP': _flag,
  },
  '#EXT-X-START': {'TIME-OFFSET': RegExp(r'^-?\d+(?:\.\d*)?$'), 'PRECISE': _flag},
  '#EXT-X-KEY': {
    'URI': RegExp(r'^"key_\d{1,5}\.key"$'),
    'METHOD': RegExp(r'^AES-128$'),
    'IV': RegExp(r'^0[xX][0-9A-Fa-f]{1,32}$'),
    'KEYFORMAT': RegExp(r'^"identity"$'),
    'KEYFORMATVERSIONS': RegExp(r'^"[\d/]+"$'),
  },
};

/// 离线回环和 ZIP 用同一份白名单。遇到未知属性整份拒绝，不把上游原行交给外部应用。
({String text, Set<String> resources}) sanitizeAnimeOfflinePlaylist(String text, {required bool forExport}) {
  final cleaned = StringBuffer();
  final resources = <String>{};
  var references = 0;
  void add(String name) {
    if (++references > 16384) throw _invalid;
    resources.add(name);
  }

  var media = false, ended = false, expectingSegment = false;
  for (final raw in LineSplitter.split(text)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (ended) throw _invalid;
    if (cleaned.isEmpty) {
      if (line != '#EXTM3U') throw _invalid;
    } else if (line == '#EXT-X-ENDLIST') {
      ended = true;
    } else if (line.startsWith('#EXTINF:')) {
      final duration = _duration.firstMatch(line)?[1];
      if (duration == null || expectingSegment) throw _invalid;
      expectingSegment = true;
      cleaned.writeln('#EXTINF:$duration,');
      continue;
    } else if (_segment.hasMatch(line)) {
      media = true;
      expectingSegment = false;
      add(line);
    } else if (line == '#EXT-X-KEY:METHOD=NONE') {
      if (forExport) continue;
    } else if (forExport && line.startsWith('#') && !line.toUpperCase().startsWith('#EXT')) {
      continue;
    } else if (line.length > 1024) {
      throw _invalid;
    } else if (!_tag.hasMatch(line)) {
      cleaned.writeln(_cleanAttributes(line, forExport, add));
      continue;
    }
    cleaned.writeln(line);
  }
  if (!ended || !media || expectingSegment) throw _invalid;
  return (text: cleaned.toString(), resources: resources);
}

String _cleanAttributes(String line, bool forExport, void Function(String) add) {
  final colon = line.indexOf(':');
  if (colon < 0) throw _invalid;
  final tag = line.substring(0, colon);
  if (forExport && (tag == '#EXT-X-KEY' || tag == '#EXT-X-SESSION-KEY')) throw const AnimeProtectedMedia();
  final allowed = _attributes[tag];
  if (allowed == null) throw _invalid;
  // 白名单中的值均不能含逗号，带引号的嵌套属性和重复键也必须拒绝。
  final fields = <String, String>{};
  for (final raw in line.substring(colon + 1).split(',')) {
    final field = raw.trim();
    final split = field.indexOf('=');
    if (split < 1) throw _invalid;
    final name = field.substring(0, split);
    final value = field.substring(split + 1);
    if (allowed[name]?.hasMatch(value) != true || fields.containsKey(name)) throw _invalid;
    fields[name] = value;
  }
  if (tag == '#EXT-X-KEY' && !fields.containsKey('METHOD')) throw _invalid;
  if (tag != '#EXT-X-START') {
    final uri = fields['URI'] ?? (throw _invalid);
    add(uri.substring(1, uri.length - 1));
  }
  return '$tag:${fields.entries.map((field) => '${field.key}=${field.value}').join(',')}';
}
