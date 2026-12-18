// 图片 EPUB 只解析归档内的资源关系，不执行脚本、不渲染网页、不访问外部链接。
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_local_metadata.dart';
import 'package:superxd/local/manga_native_adapter.dart';
// 和 ComicInfo 共用项目已锁定的 XML 解析器。
// ignore: depend_on_referenced_packages
import 'package:xml/xml.dart' show XmlException;
// ignore: depend_on_referenced_packages
import 'package:xml/xml_events.dart';

const mangaEpubContainer = 'META-INF/container.xml';
const _maxXmlBytes = 8 << 20;
const _maxReference = 4096;
const _tooLarge = FormatException('图片 EPUB 内容过多');
final _escape = RegExp(r'(?:%[0-9a-fA-F]{2})+');
final _unsafe = RegExp(r'[/\\:\x00-\x1f\uD800-\uDFFF]', unicode: true);
const _invalidPath = FormatException('图片 EPUB 资源路径无效');

/// OPF 和 XHTML 的引用均相对于所在文件，container 的 full-path 相对于归档根。
/// 允许同一归档内的 ../。解码后逐段检查，只能通过索引找到已验证过的条目。
String _resolve(String document, String href) {
  if (href.length > _maxReference) throw _invalidPath;
  final path = href.split('#').first.split('?').first;
  final parts = document.isEmpty ? <String>[] : (document.split('/')..removeLast());
  for (final raw in path.split('/')) {
    // 部分生成器只编码空格，保留中文原文。
    final part = raw.replaceAllMapped(_escape, (match) => Uri.decodeComponent(match[0]!));
    if (part.isEmpty || _unsafe.hasMatch(part)) throw _invalidPath;
    if (part == '.') continue;
    if (part == '..') {
      if (parts.isEmpty) throw _invalidPath;
      parts.removeLast();
    } else {
      parts.add(part);
    }
  }
  if (parts.isEmpty) throw _invalidPath;
  return parts.join('/');
}

typedef _Document = ({Map<String, String> resources, List<String> refs});

/// 按事件读取，限制标签、属性和嵌套深度，不构造整棵 DOM。
_Document _parse(Uint8List bytes, String root) {
  final xml = utf8.decode(bytes);
  if (xml.contains('<!DOCTYPE') || RegExp(r'[<=]').allMatches(xml).skip(65536).isNotEmpty) {
    throw const FormatException('图片 EPUB XML 不受支持');
  }
  final resources = <String, String>{};
  final refs = <String>[];
  var depth = 0;
  try {
    final events = parseEvents(
      xml,
      entityMapping: mangaXmlEntities,
      validateDocument: true,
      validateNesting: true,
      withParent: true,
    );
    for (final event in events) {
      if (event is XmlEndElementEvent) depth--;
      if (event is! XmlStartElementEvent) continue;
      if (!event.isSelfClosing) depth++;
      if (depth > 64 || event.attributes.length > 256) throw _tooLarge;
      if (event.parent == null && event.localName != root) throw const FormatException('图片 EPUB XML 根节点无效');
      String? attr(String name) => event.attributes.where((a) => a.localName == name).firstOrNull?.value;
      final parent = event.parent?.localName;
      switch ((root, parent, event.localName)) {
        case ('container', 'rootfiles', 'rootfile'):
          if (attr('full-path') case final String path) refs.add(path);
        case ('package', 'manifest', 'item'):
          final id = attr('id');
          final href = attr('href');
          if (id == null || id.isEmpty || href == null || resources.containsKey(id)) {
            throw const FormatException('图片 EPUB 资源清单无效');
          }
          resources[id] = href;
        case ('package', 'spine', 'itemref'):
          if (attr('idref') case final String id) refs.add(id);
        case ('html', _, 'img'):
          if (attr('src') case final String src) refs.add(src);
        case ('html' || 'svg', _, 'image'):
          if (attr('href') case final String href) refs.add(href);
      }
      if (resources.length > mangaLocalEntries || refs.length > mangaLocalEntries) throw _tooLarge;
    }
  } on XmlException {
    throw const FormatException('图片 EPUB XML 格式错误');
  }
  return (resources: resources, refs: refs);
}

Future<_Document> _parseLarge(Uint8List bytes, String root) => Isolate.run(() => _parse(bytes, root));

/// 调用方已按自然顺序过滤隐藏条目，无可用的 spine 图片时沿用该顺序。
Future<List<MangaArchiveEntry>> mangaEpubPages(
  MangaNativeArchiveAdapter adapter,
  MangaRequest request,
  String archive,
  List<MangaArchiveEntry> entries,
) async {
  final byName = {for (final item in entries) item.displayName: item};
  if (byName.length != entries.length) throw const FormatException('图片 EPUB 资源重名');
  var remaining = _maxXmlBytes;
  Future<_Document> read(String path, String root) async {
    final entry = byName[path];
    if (entry == null) throw const FormatException('缺少图片 EPUB 文档');
    final limit = remaining.clamp(0, MangaLocalMetadata.maxBytes);
    if (limit == 0 || (entry.size ?? 0) > limit) throw _tooLarge;
    final bytes = await adapter.readEntry(request, archive, entry.entryId, maxBytes: limit);
    remaining -= bytes.length;
    if (bytes.length > 32768) return _parseLarge(bytes, root);
    return _parse(bytes, root);
  }

  final container = await read(mangaEpubContainer, 'container');
  if (container.refs.isEmpty) throw const FormatException('缺少图片 EPUB 资源清单');
  final opf = _resolve('', container.refs.first);
  final package = await read(opf, 'package');
  final paths = package.resources.map((id, href) => MapEntry(id, _resolve(opf, href)));
  final pages = <MangaArchiveEntry>[];
  final documents = <String, List<MangaArchiveEntry>>{};
  for (final id in package.refs) {
    final path = paths[id];
    if (path == null || !byName.containsKey(path)) continue;
    if (isLocalImage(path)) {
      pages.add(byName[path]!);
    } else if (const {'.html', '.xhtml', '.svg'}.contains(p.posix.extension(path).toLowerCase())) {
      if (!documents.containsKey(path)) {
        final doc = await read(path, path.toLowerCase().endsWith('.svg') ? 'svg' : 'html');
        final images = <MangaArchiveEntry>[];
        for (final href in doc.refs) {
          if (href.startsWith('#')) continue;
          final target = _resolve(path, href);
          if (isLocalImage(target) && byName.containsKey(target)) images.add(byName[target]!);
        }
        documents[path] = images;
      }
      pages.addAll(documents[path]!);
    }
    if (pages.length > mangaLocalEntries) throw _tooLarge;
  }
  if (pages.isNotEmpty) return pages;
  return entries.where((item) => isLocalImage(item.displayName)).toList();
}
