import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/gateway/manga/manga_remote_connector.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_local_metadata.dart';
import 'package:superxd/local/manga_local_source.dart';
import 'package:superxd/local/manga_native_adapter.dart';
// 和本地 EPUB 复用已锁定的 XML 事件解析器。
// ignore: depend_on_referenced_packages
import 'package:xml/xml.dart' show XmlException;
// ignore: depend_on_referenced_packages
import 'package:xml/xml_events.dart';

const _invalid = MangaRemoteException('OPDS 目录格式异常', code: MangaErrorCode.corrupt);
const _expired = MangaRemoteException('请重新浏览此 OPDS 目录', code: MangaErrorCode.sourceMissing);
const _tooMany = MangaRemoteException('OPDS 目录内容过多', code: MangaErrorCode.budgetExceeded);
const _unsupported = MangaRemoteException('缺少支持的图片或归档', code: MangaErrorCode.unsupported);
const _maxUrl = 4096;
const _maxItems = 4096;
const _atom = 'application/atom+xml';
const _opds = 'application/opds+json';
const _searchDescription = 'application/opensearchdescription+xml';

String _key(String text) => sha256.convert(utf8.encode(text)).toString();

// 每实例复用一个安全槽。槽的读取代次同时绑定回执、授权和书号，进程中断不会积累孤儿键。
final class OpdsMigrationLink {
  OpdsMigrationLink(this.id, this.key, this.cacheId, this.receipt);

  final String id, key, cacheId, receipt;
  static final _slot = _key('opds-migration-stage');
  String get _generation => _key(jsonEncode([receipt, cacheId, key]));
  static const pending = MangaRemoteException('OPDS 目录入口待恢复', code: MangaErrorCode.writeUnknown);

  Future<void> _save(MangaRemoteLinkVaultPort vault, String name, String generation, Uri uri) async {
    try {
      await vault.saveLink(id, name, uri, cacheId: generation);
    } catch (error, stack) {
      campusLog('[Manga] action=verifyOpdsLink errorType=${error.runtimeType}\n$stack');
    }
    if (await vault.readLink(id, name, cacheId: generation) != uri) throw pending;
  }

  Future<void> stage(MangaRemoteLinkVaultPort vault, Uri uri) => _save(vault, _slot, _generation, uri);

  Future<void> publish(MangaRemoteLinkVaultPort vault) async {
    final uri = await vault.readLink(id, _slot, cacheId: _generation);
    if (uri == null) throw pending;
    if (await vault.readLink(id, key, cacheId: cacheId) != uri) await _save(vault, key, cacheId, uri);
  }
}

// 原始 URL（包括 OpenSearch 查询和签名参数）只留在内存或图源凭据库。
// 只保存用户明确同步过的目录入口，重开后重读该目录，获取最新的下载地址。
final class OpdsConnector extends MangaRemoteConnector {
  OpdsConnector(this._http, this._config, {Directory? cacheDirectory, MangaRemoteVaultPort? vault})
    : _cache = cacheDirectory,
      _links = vault is MangaRemoteLinkVaultPort ? vault as MangaRemoteLinkVaultPort : null;

  final MangaRemoteHttp _http;
  final MangaRemoteServerConfig _config;
  final MangaRemoteLinkVaultPort? _links;
  final Directory? _cache;
  final _cursors = <String, Uri>{};
  final _archives = <_ArchiveLease>{};
  // 从子目录返回上一层时也能入架。只保留近期出现过的书号与目录引用。
  final _pending = <String, Uri>{};
  _Feed? _recent;
  bool _closed = false;

  @override
  bool canRepeatDownload({required bool image}) => true;

  MangaRemoteCoverRef? recentCover(String key) => _recent?.books[key]?.cover;

  String _cursor(Uri uri, String kind) {
    final id = '$kind${_key(uri.toString())}';
    _cursors.remove(id);
    _cursors[id] = uri;
    if (_cursors.length > 2 * _maxItems) _cursors.remove(_cursors.keys.first);
    return id;
  }

  Future<_Feed> _load(Uri url, MangaPurpose purpose, Future<void>? cancel, {bool description = false}) async {
    if (_closed) throw _expired;
    final response = await _http.send(
      _config,
      url,
      purpose: purpose,
      cancel: cancel,
      // 描述、搜索、下一页和重开已入架的目录都可能携带检索词。逐跳限制在已授权实例。
      sameOriginOnly: true,
      headers: {'accept': description ? _searchDescription : '$_opds, $_atom'},
    );
    if (_closed) throw _expired;
    final feed = await _parse(response.bytes, response.uri, description);
    if (_closed) throw _expired;
    return feed;
  }

  @override
  Future<MangaRemoteCatalogPage> browse({
    String query = '',
    String? cursor,
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  }) async {
    final uri = cursor == null ? _config.origin : _cursors[cursor] ?? (throw _expired);
    var feed = await _load(uri, purpose, cancel);
    final term = query.trim();
    var filter = cursor?.startsWith('f') == true ? term.toLowerCase() : '';
    if (term.length > 512) throw _tooMany;
    if (term.isNotEmpty && (cursor == null || cursor.startsWith('d'))) {
      final search = feed.search;
      if (search == null) {
        filter = term.toLowerCase();
      } else {
        final base = search.type == _searchDescription
            ? await _load(search.uri, purpose, cancel, description: true)
            : feed;
        final template = base.search ?? (throw _invalid);
        feed = await _load(template.expandSearch(term), purpose, cancel);
      }
    }
    _recent = feed;
    final items = <MangaRemoteMangaItem>[];
    for (final entry in feed.books.values) {
      final title = mangaRemoteLabel(_config, entry.title);
      if (!title.toLowerCase().contains(filter)) continue;
      final directory = entry.navigation;
      if (directory == null) {
        _pending.remove(entry.key);
        _pending[entry.key] = feed.uri;
        if (_pending.length > 2 * _maxItems) _pending.remove(_pending.keys.first);
      }
      items.add(
        MangaRemoteMangaItem(
          id: entry.key,
          title: title,
          chapterCount: directory == null ? 1 : null,
          cover: entry.cover,
          navigationCursor: directory == null ? null : _cursor(directory, 'd'),
        ),
      );
    }
    final next = feed.next;
    return MangaRemoteCatalogPage(
      items: items,
      nextCursor: next == null || next == feed.uri ? null : _cursor(next, filter.isEmpty ? 'p' : 'f'),
    );
  }

  Future<_Entry> _resolve(String key, MangaPurpose purpose, Future<void>? cancel, {
    bool refresh = false,
    void Function(Uri)? deferLink,
  }) async {
    if (_closed) throw _expired;
    final source = purpose == MangaPurpose.browse ? _pending[key] : null;
    var feed = _recent;
    if (feed == null || !feed.books.containsKey(key) || refresh && source != feed.uri) {
      final saved = source ?? await _links?.readLink(_config.instanceId, key, cacheId: _config.cacheId);
      feed = await _load(saved ?? _config.origin, purpose, cancel);
    }
    final entry = feed.books[key];
    if (entry == null || entry.navigation != null || _closed) throw _expired;
    if (deferLink != null) {
      deferLink(feed.uri);
    } else if (refresh && source != null) {
      await _links?.saveLink(_config.instanceId, key, feed.uri, cacheId: _config.cacheId);
      if (_pending[key] == source) _pending.remove(key);
    }
    _recent = feed;
    return entry;
  }

  @override
  Future<List<MangaRemoteChapterItem>> chapters(
    String mangaKey, {
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
    void Function(Uri)? deferLink,
  }) async {
    final entry = await _resolve(mangaKey, purpose, cancel, refresh: true, deferLink: deferLink);
    return [
      MangaRemoteChapterItem(
        id: mangaKey,
        name: mangaRemoteLabel(_config, entry.title),
        number: 1,
        pageCount: entry.count,
      ),
    ];
  }

  @override
  Future<List<MangaRemotePageItem>> pages(
    String mangaKey,
    String chapterKey, {
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
  }) async {
    if (chapterKey != mangaKey) throw _expired;
    final entry = await _resolve(mangaKey, purpose, cancel);
    if (entry.stream case final stream?) {
      final count = stream.count!;
      if (count > mangaLocalEntries || count * stream.href.length > mangaScanTextLimit) throw _tooMany;
      return [
        for (var i = 0; i < count; i++)
          MangaRemotePageItem(
            uri: stream.resolve(stream.href.replaceAll('{pageNumber}', '$i').replaceAll('{maxWidth}', '4096')),
          ),
      ];
    }
    if (entry.images.isNotEmpty) {
      return [for (final link in entry.images) MangaRemotePageItem(uri: link.uri)];
    }
    final url = entry.archive?.uri ?? (throw _unsupported);
    final cache = _cache ?? (throw _expired);
    final bytes = await _http.page(_config, url, purpose: purpose, cancel: cancel, archive: true);
    if (_closed) throw _expired;
    await checkLocalDirectory(cache);
    final tmp = await cache.createTemp('opds-');
    try {
      final file = await File(p.join(tmp.path, 'book')).writeAsBytes(bytes, flush: true);
      final request = mangaLocalRequest(purpose, cancel: cancel);
      final archive = await openMangaLocalArchive(file, url.path, tmp, request);
      if (archive.pages.isEmpty) throw _unsupported;
      final digest = await _digest(file);
      if (_closed) throw _expired;
      final lease = _ArchiveLease(tmp, archive, _archives);
      _archives.add(lease);
      return [
        for (final (index, entry) in archive.pages.indexed)
          MangaRemotePageItem(
            uri: Uri(scheme: 'opds', path: '$digest/$index'),
            archive: true,
            archiveEntryId: entry.entryId,
            archiveHandle: lease,
            releaseArchive: lease.release,
          ),
      ];
    } catch (_) {
      await tmp.delete(recursive: true);
      rethrow;
    }
  }

  // 断点身份绑定整包内容与页序，不依赖每次新建的临时路径或短期签名。
  static Future<String> _digest(File file) =>
      Isolate.run(() async => (await sha256.bind(file.openRead()).first).toString());

  @override
  Future<Uint8List> page(
    MangaRemotePageItem page, {
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
  }) async {
    if (_closed) throw _expired;
    if (!page.archive) return _http.page(_config, page.uri, purpose: purpose, cancel: cancel);
    final lease = page.archiveHandle;
    if (lease is! _ArchiveLease || !_archives.contains(lease)) throw _expired;
    return lease.read(page.archiveEntryId ?? (throw _expired), mangaLocalRequest(purpose, cancel: cancel));
  }

  @override
  Future<void> close() async {
    _closed = true;
    _recent = null;
    _cursors.clear();
    _pending.clear();
    await Future.wait([for (final lease in _archives.toList()) lease.release()]);
  }
}

// 结束阅读、下载取消和关闭图源均会收回同一个临时归档。提取中的页面先归还原生租约。
final class _ArchiveLease {
  _ArchiveLease(this.directory, this.archive, this.owner);
  final Directory directory;
  final MangaLocalArchive archive;
  final Set<_ArchiveLease> owner;
  final _active = <Completer<void>>{};
  Future<void>? _closing;

  Future<Uint8List> read(String entryId, MangaRequest request) async {
    if (_closing != null) throw _expired;
    final done = Completer<void>();
    _active.add(done);
    try {
      return await archive.adapter.readEntry(
        request,
        mangaLocalArchiveHandle,
        entryId,
        maxBytes: MangaRemoteHttp.pageLimit,
      );
    } finally {
      _active.remove(done);
      done.complete();
    }
  }

  Future<void> release() => _closing ??= _release();

  Future<void> _release() async {
    await Future.wait([for (final done in _active) done.future]);
    await directory.delete(recursive: true);
    owner.remove(this);
  }
}

final class _Link {
  _Link(this.base, this.href, String type, {this.count}) : type = type.split(';').first.trim().toLowerCase() {
    if (href.isEmpty || href.length > _maxUrl) throw _invalid;
  }

  final Uri base;
  final String href;
  final String type;
  final int? count;

  Uri resolve(String value) {
    final target = Uri.tryParse(value);
    if (target == null) throw _invalid;
    final uri = base.resolveUri(target);
    if (!const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.authority.contains('@') ||
        uri.hasFragment ||
        uri.toString().length > _maxUrl) {
      throw _invalid;
    }
    return uri;
  }

  Uri get uri => resolve(href);
  bool get feed => type == _atom || type == _opds;

  static final _parameter = RegExp(r'\{([^{}]{1,256})\}');
  Uri expandSearch(String term) {
    var expanded = false;
    final encoded = Uri.encodeComponent(term);
    final url = href.replaceAllMapped(_parameter, (m) {
      final parameter = m[1]!;
      if (parameter == 'query' || parameter == 'searchTerms' || parameter == 'searchTerms?') {
        expanded = true;
        return encoded;
      }
      if (parameter.startsWith('?') || parameter.startsWith('&')) {
        final names = parameter.substring(1).split(',');
        if (names.contains('query')) {
          expanded = true;
          return '${parameter[0]}query=$encoded';
        }
      }
      return '';
    });
    if (!expanded || url.contains('{') || url.contains('}')) throw _invalid;
    return resolve(url);
  }
}

const _archiveTypes = {
  'application/zip',
  'application/epub+zip',
  'application/vnd.comicbook+zip',
  'application/vnd.comicbook-rar',
  'application/x-cbz',
  'application/x-cbr',
  'application/x-zip-compressed',
  'application/x-rar-compressed',
  'application/x-7z-compressed',
  'application/x-tar',
  'application/vnd.rar',
  'application/x-cb7',
  'application/x-cbt',
};
const _acquisitions = {
  'http://opds-spec.org/acquisition',
  'http://opds-spec.org/acquisition/open-access',
  'https://opds-spec.org/acquisition',
  'https://opds-spec.org/acquisition/open-access',
  'http://opds-spec.org/acquisition/download',
  'download',
  'acquisition',
  'http://opds-spec.org/acquisition/stream',
};

final class _Entry {
  String title = '';
  String id = '';
  late final String key;
  final images = <_Link>[];
  MangaRemoteCoverRef? cover;
  _Link? stream;
  _Link? archive;
  _Link? directory;
  int? get count => stream?.count ?? (images.isEmpty ? null : images.length);
  Uri? get navigation => count == null && archive == null ? directory?.uri : null;

  // Atom 的 image、OPDS 2 的 images 都是封面，不能混入阅读页序列。
  void coverLink(_Link link, {bool thumbnail = false}) {
    if (cover != null && !thumbnail || link.type.isNotEmpty && !link.type.startsWith('image/')) return;
    try {
      cover = MangaRemoteCoverRef(uri: link.uri);
    } on MangaRemoteException {
      // 坏封面不能使整本书从目录消失。
    } on FormatException {
      // Uri 可能到取 authority 时才解析端口。
    }
  }

  void link(_Link link, Iterable<String> relations, {bool ordered = false}) {
    const image = 'http://opds-spec.org/image';
    const secureImage = 'https://opds-spec.org/image';
    final thumbnail = relations.contains('$image/thumbnail') || relations.contains('$secureImage/thumbnail');
    if (thumbnail || relations.contains(image) || relations.contains(secureImage)) {
      coverLink(link, thumbnail: thumbnail);
    }
    if (relations.contains('http://vaemendis.net/opds-pse/stream')) {
      if ((link.count ?? 0) > 0 && link.href.contains('{pageNumber}')) stream ??= link;
    } else if (ordered || relations.any(_acquisitions.contains)) {
      if (link.type.startsWith('image/') || isLocalImage(link.uri.path)) {
        images.add(link);
        if (images.length > mangaLocalEntries) throw _tooMany;
      } else if (_archiveTypes.contains(link.type) || isLocalArchive(link.uri.path)) {
        archive ??= link;
      } else if (ordered) {
        throw _unsupported;
      }
    } else if (link.feed || relations.contains('subsection') || link.type == 'application/opds-publication+json') {
      directory ??= link;
    }
  }
}

final class _Feed {
  _Feed(this.uri);
  final Uri uri;
  final books = <String, _Entry>{};
  _Link? search;
  Uri? next;

  void link(_Link link, Iterable<String> relations) {
    if (relations.contains('next')) next ??= link.uri;
    if (relations.contains('search')) search ??= link;
  }

  void add(_Entry entry) {
    final first = entry.stream ?? entry.images.firstOrNull ?? entry.archive ?? entry.directory;
    if (first == null) return;
    if (books.length >= _maxItems) throw _tooMany;
    entry.key = _key(entry.id.trim().isEmpty ? first.uri.toString() : entry.id.trim());
    books.putIfAbsent(entry.key, () => entry);
  }
}

Future<_Feed> _parse(Uint8List bytes, Uri uri, bool description) async {
  if (bytes.length > 32768) return Isolate.run(() => _decode(bytes, uri, description));
  return _decode(bytes, uri, description);
}

_Feed _decode(Uint8List bytes, Uri uri, bool description) {
  final feed = _Feed(uri);
  try {
    final text = utf8.decode(bytes).trimLeft();
    if (text.startsWith('{') && !description) {
      _json(feed, _object(decodeMangaRemoteJson(text)));
    } else {
      _xml(feed, text, description);
    }
    return feed;
  } on FormatException {
    throw _invalid;
  } on XmlException {
    throw _invalid;
  } on ArgumentError {
    throw _invalid;
  }
}

// Atom 目录和 OpenSearch 描述都按事件读取。先拒绝任何 DTD，避免在解析器内处理实体定义。
void _xml(_Feed feed, String text, bool description) {
  if (text.contains('<!DOCTYPE') || text.contains('<!ENTITY')) throw _invalid;
  if (RegExp(r'[<=]').allMatches(text).skip(131072).isNotEmpty) throw _tooMany;
  final events = parseEvents(
    text,
    entityMapping: mangaXmlEntities,
    validateDocument: true,
    validateNesting: true,
    withParent: true,
  );
  final bases = <Uri>[];
  _Entry? entry;
  final field = StringBuffer();
  for (final event in events) {
    // 结束事件的 parent 是对应的开始事件。
    final parent = event is XmlEndElementEvent ? event.parent?.parent?.localName : event.parent?.localName;
    if (event is XmlEndElementEvent) {
      bases.removeLast();
      if (entry == null) continue;
      if (parent == 'entry' && event.localName == 'title') entry.title = field.toString();
      if (parent == 'entry' && event.localName == 'id') entry.id = field.toString();
      if (event.localName == 'entry' && (bases.isEmpty || parent == 'feed')) {
        feed.add(entry);
        entry = null;
      }
      continue;
    }
    if (event is! XmlStartElementEvent) {
      if (parent == 'title' || parent == 'id') {
        if (event is XmlTextEvent) field.write(event.value);
        if (event is XmlCDATAEvent) field.write(event.value);
        if (field.length > _maxUrl) throw _tooMany;
      }
      continue;
    }
    if (bases.length >= 64 || event.attributes.length > 128) throw _tooMany;
    if (bases.isEmpty) {
      if (description
          ? event.localName != 'OpenSearchDescription'
          : !const {'feed', 'entry'}.contains(event.localName)) {
        throw _invalid;
      }
    }
    String? attr(String name) => event.attributes.where((a) => a.localName == name).firstOrNull?.value;
    var base = bases.lastOrNull ?? feed.uri;
    final relative = event.attributes.where((a) => a.name == 'xml:base').firstOrNull?.value;
    if (relative != null) base = _Link(base, relative, '').uri;
    if (!event.isSelfClosing) bases.add(base);
    switch ((parent, event.localName)) {
      case ('OpenSearchDescription', 'Url'):
        final template = attr('template');
        if (template != null && (attr('method') ?? 'GET').toUpperCase() == 'GET') {
          final link = _Link(base, template, attr('type') ?? '');
          if (link.feed && template.contains('{searchTerms')) feed.search ??= link;
        }
      case (null || 'feed', 'entry'):
        if (!event.isSelfClosing) entry = _Entry();
      case (_, 'title' || 'id'):
        field.clear();
      case ('feed' || 'entry', 'link'):
        final href = attr('href');
        if (href == null) continue;
        final link = _Link(base, href, attr('type') ?? '', count: int.tryParse(attr('count') ?? ''));
        final relations = (attr('rel') ?? '').split(' ');
        if (parent == 'entry') {
          entry?.link(link, relations);
        } else {
          feed.link(link, relations);
        }
    }
  }
}

typedef _Json = Map<String, Object?>;
_Json _object(Object? value) => value is _Json ? value : throw _invalid;
Iterable<_Json> _items(Object? value) {
  if (value == null) return const [];
  if (value is! List<Object?>) throw _invalid;
  if (value.length > mangaLocalEntries) throw _tooMany;
  return value.map(_object);
}

String _string(Object? value) => value is String ? value : '';
String _title(Object? value) => value is _Json ? value.values.whereType<String>().firstOrNull ?? '' : _string(value);

void _json(_Feed feed, _Json root) {
  _Link link(_Json item) => _Link(feed.uri, _string(item['href']), _string(item['type']));
  Iterable<String> relations(_Json item) => switch (item['rel']) {
    List<Object?> values => values.whereType<String>(),
    final String rel => [rel],
    _ => const [],
  };
  void publication(_Json item) {
    final metadata = _object(item['metadata']);
    final entry = _Entry()
      ..id = _string(metadata['identifier'])
      ..title = _title(metadata['title']);
    // 可选封面的坏条目逐个跳过，阅读顺序和下载链接仍按原来的严格规则检查。
    if (item['images'] case final List<Object?> images) {
      for (final image in images.take(mangaLocalEntries).whereType<_Json>()) {
        final href = _string(image['href']);
        if (href.length > _maxUrl || href.trim().isEmpty) continue;
        entry.coverLink(link(image));
        if (entry.cover != null) break;
      }
    }
    for (final page in _items(item['readingOrder'])) {
      entry.link(link(page), const [], ordered: true);
    }
    for (final raw in _items(item['links'])) {
      if (entry.images.isEmpty || item['readingOrder'] == null) entry.link(link(raw), relations(raw));
    }
    feed.add(entry);
  }

  for (final raw in _items(root['links'])) {
    feed.link(link(raw), relations(raw));
  }
  if (!root.containsKey('publications') && !root.containsKey('navigation') && !root.containsKey('groups')) {
    if (!root.containsKey('metadata') || (!root.containsKey('readingOrder') && !root.containsKey('links'))) {
      throw _invalid;
    }
    publication(root);
    return;
  }
  for (final group in [root, ..._items(root['groups'])]) {
    for (final item in _items(group['navigation'])) {
      feed.add(
        _Entry()
          ..title = _title(item['title'])
          ..directory = link(item),
      );
    }
    _items(group['publications']).forEach(publication);
  }
}
