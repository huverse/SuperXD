import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:superxd/domain/manga_chapter_recognition.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/gateway/manga/manga_opds.dart';
import 'package:superxd/gateway/manga/manga_remote_connector.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';

export 'package:superxd/gateway/manga/manga_remote_connector.dart';

MangaRemoteConnector createMangaRemoteConnector(
  MangaRemoteHttp http,
  MangaRemoteServerConfig config, {
  Directory? cacheDirectory,
  MangaRemoteVaultPort? vault,
}) {
  config.validate();
  return switch (config.kind) {
    MangaRemoteKind.suwayomi => _Suwayomi(http, config),
    MangaRemoteKind.komga => _Komga(http, config),
    MangaRemoteKind.kavita => _Kavita(http, config),
    MangaRemoteKind.opds => OpdsConnector(http, config, cacheDirectory: cacheDirectory, vault: vault),
  };
}

typedef _Json = Map<String, Object?>;
const _invalid = MangaRemoteException('图源返回的数据格式异常', code: MangaErrorCode.corrupt);
const _tooMany = MangaRemoteException('图源返回的数据过多', code: MangaErrorCode.budgetExceeded);
const _cancelled = MangaRemoteException('请求已取消', code: MangaErrorCode.cancelled);
const _pageSize = 50;
const _maxEntries = 10000;

Future<Object?> _decode(Uint8List bytes) async {
  if (bytes.length > 32768) return Isolate.run(() => _parse(bytes));
  return _parse(bytes);
}

Object? _parse(Uint8List bytes) {
  try {
    return decodeMangaRemoteJson(utf8.decode(bytes));
  } on FormatException {
    // JSON 解析异常会附带原始输入片段，不能传到调用方。
    throw _invalid;
  }
}

_Json _object(Object? value) => value is _Json ? value : throw _invalid;
_Json _optionalObject(Object? value) => value == null ? const {} : _object(value);
List<Object?> _array(Object? value) {
  if (value is! List<Object?>) throw _invalid;
  if (value.length > _maxEntries) throw _tooMany;
  return value;
}

Iterable<_Json> _objects(Object? value) => _array(value).map(_object);

int _integer(Object? value) {
  final n = value is int
      ? value
      : value is String
      ? int.tryParse(value, radix: 10)
      : null;
  if (n == null || n < 0 || n > 0x7fffffff) throw _invalid;
  return n;
}

double _number(Object? value, Object? name) {
  // 只有缺号才从章名推断。图源明确给出的负数代表不可配对。
  if (value == null && name is String) return recognizeChapter(name).chapterNumber;
  final n = value is num
      ? value.toDouble()
      : value is String
      ? double.tryParse(value)
      : null;
  return n != null && n.isFinite ? n : -1;
}

int? _count(Object? value) {
  if (value == null || value == -1 || value == '-1' || value == 0 || value == '0') return null;
  return _integer(value);
}

int _pageCount(Object? value) {
  final count = _count(value);
  if (count == null) throw _invalid;
  if (count > _maxEntries) throw _tooMany;
  return count;
}

// 每页只提取入库字段。终止重复页和无界分页，不保留全部原始 JSON。
Future<List<MangaRemoteChapterItem>> _collectChapters(
  Future<({Iterable<MangaRemoteChapterItem> items, bool more})> Function(int index, int offset) fetch,
) async {
  final chapters = <MangaRemoteChapterItem>[];
  final ids = <String>{};
  for (var index = 0; index < 100; index++) {
    final batch = await fetch(index, chapters.length);
    final before = chapters.length;
    for (final item in batch.items) {
      if (!ids.add(item.id)) throw _invalid;
      if (chapters.length >= _maxEntries) throw _tooMany;
      chapters.add(item);
    }
    if (!batch.more) return chapters;
    if (chapters.length == before) throw _invalid;
  }
  throw _tooMany;
}

abstract class _JsonConnector extends MangaRemoteConnector {
  _JsonConnector(this.http, this.config);

  final MangaRemoteHttp http;
  final MangaRemoteServerConfig config;
  bool closed = false;
  late final Uri base = Uri.parse('${config.origin}/');

  @override
  bool canRepeatDownload({required bool image}) => true;

  Uri uri(String path, [Map<String, String>? query]) => base.resolve(path).replace(queryParameters: query);

  String label(Object? value) {
    if (value is! String) throw _invalid;
    return mangaRemoteLabel(config, value);
  }

  Set<String> tags(Object? values) => {
    if (values is List<Object?>)
      for (final value in values.take(64).whereType<String>())
        if (config.safeLabel(value)) value,
  };

  MangaStatus? status(Object? value) => switch (value) {
    'ONGOING' => MangaStatus.ongoing,
    'ENDED' || 'COMPLETED' => MangaStatus.completed,
    'ABANDONED' || 'CANCELLED' => MangaStatus.cancelled,
    'HIATUS' || 'ON_HIATUS' => MangaStatus.onHiatus,
    'PUBLISHING_FINISHED' => MangaStatus.publishingFinished,
    _ => null,
  };

  Future<T> authorized<T>(MangaPurpose purpose, Future<void>? cancel, Future<T> Function(Map<String, String>) action) {
    if (closed) throw _cancelled;
    return action(const {});
  }

  Future<Object?> loadJson(
    Uri url,
    MangaPurpose purpose,
    Future<void>? cancel, {
    _Json? post,
    bool followRedirects = true,
  }) async {
    final response = await authorized(
      purpose,
      cancel,
      (headers) => http.send(
        config,
        url,
        sameOriginOnly: true,
        followRedirects: followRedirects,
        purpose: purpose,
        cancel: cancel,
        headers: {'accept': 'application/json', if (post != null) 'content-type': 'application/json', ...headers},
        method: post == null ? 'GET' : 'POST',
        body: post == null ? null : jsonEncode(post),
      ),
    );
    final decoded = await _decode(response.bytes);
    if (closed) throw _cancelled;
    return decoded;
  }

  @override
  Future<Uint8List> page(
    MangaRemotePageItem page, {
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
  }) async => authorized(
    purpose,
    cancel,
    (headers) => http.page(config, page.uri, headers: headers, purpose: purpose, cancel: cancel),
  );

  @override
  Future<void> close() async {
    closed = true;
  }
}

final class _Komga extends _JsonConnector {
  _Komga(super.http, super.config);

  static final _opaque = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  String _key(Object? value) {
    if (value is! String || !_opaque.hasMatch(value) || !config.safeLabel(value)) throw _invalid;
    return value;
  }

  bool _more(_Json result, int index) {
    if (result['last'] case final bool last) return !last;
    return result['totalPages'] != null && index + 1 < _integer(result['totalPages']);
  }

  MangaRemoteMangaItem _item(_Json book) {
    final metadata = _optionalObject(book['metadata']);
    final id = _key(book['id']);
    return MangaRemoteMangaItem(
      id: id,
      title: label(metadata['title'] ?? book['name']),
      chapterCount: _count(book['booksCount']),
      cover: MangaRemoteCoverRef(uri: uri('api/v1/series/$id/thumbnail')),
      status: status(metadata['status']),
      tags: tags(metadata['tags']),
    );
  }

  @override
  Future<MangaRemoteCatalogPage> browse({
    String query = '',
    String? cursor,
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  }) async {
    final index = _integer(cursor ?? 0);
    final url = uri('api/v1/series', {'page': '$index', 'size': '$_pageSize', if (query.isNotEmpty) 'search': query});
    final result = _object(await loadJson(url, purpose, cancel));
    return MangaRemoteCatalogPage(
      items: _objects(result['content']).map(_item).toList(),
      nextCursor: _more(result, index) ? '${index + 1}' : null,
    );
  }

  MangaRemoteChapterItem _chapter(_Json book) {
    final meta = _optionalObject(book['metadata']);
    return MangaRemoteChapterItem(
      id: _key(book['id']),
      name: label(meta['title'] ?? book['name']),
      number: _number(meta['numberSort'] ?? meta['number'] ?? book['number'], meta['title'] ?? book['name']),
      pageCount: _count(_optionalObject(book['media'])['pagesCount']),
    );
  }

  @override
  Future<List<MangaRemoteChapterItem>> chapters(
    String mangaKey, {
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  }) => _collectChapters((index, _) async {
    final url = uri('api/v1/series/${_key(mangaKey)}/books', {'page': '$index', 'size': '100'});
    final result = _object(await loadJson(url, purpose, cancel));
    return (items: _objects(result['content']).map(_chapter), more: _more(result, index));
  });

  @override
  Future<List<MangaRemotePageItem>> pages(
    String mangaKey,
    String chapterKey, {
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
  }) async {
    final path = 'api/v1/books/${_key(chapterKey)}/pages';
    final pages = _objects(await loadJson(uri(path), purpose, cancel));
    final result = <MangaRemotePageItem>[];
    for (final page in pages) {
      final number = _integer(page['number']);
      if (number != result.length + 1) throw _invalid;
      result.add(MangaRemotePageItem(uri: uri('$path/$number')));
    }
    if (result.isEmpty) throw _invalid;
    return result;
  }
}

final class _Suwayomi extends _JsonConnector {
  _Suwayomi(super.http, super.config);

  Future<_Json> _graphql(String query, _Json variables, MangaPurpose purpose, Future<void>? cancel) async {
    final response = _object(
      await loadJson(
        uri('api/graphql'),
        purpose,
        cancel,
        post: {'query': query, 'variables': variables},
        followRedirects: !query.startsWith('mutation '),
      ),
    );
    // GraphQL 可在 HTTP 200 下给出部分数据，不能把它当完整章节清单。
    if (response['errors'] != null && _array(response['errors']).isNotEmpty) {
      throw const MangaRemoteException('Suwayomi 未能完成请求');
    }
    return _object(response['data']);
  }

  bool _more(_Json result) => _optionalObject(result['pageInfo'])['hasNextPage'] == true;

  static final _unsafeThumbnail = RegExp(r'[\s\\\x00-\x1f\x7f]|%(?![\da-fA-F]{2})');

  MangaRemoteCoverRef? _thumbnail(Object? value) {
    if (value is! String || value.isEmpty || value.length > 8192 || _unsafeThumbnail.hasMatch(value)) return null;
    try {
      final url = _pageUri(value);
      if (url.scheme != base.scheme || url.host != base.host || url.port != base.port ||
          url.authority.contains('@') || url.hasFragment) {
        return null;
      }
      return MangaRemoteCoverRef(uri: url);
    } on MangaRemoteException {
      return null;
    } on FormatException {
      // 非法端口等损坏的缩略图地址不影响目录其余内容。
      return null;
    }
  }

  MangaRemoteMangaItem _item(_Json book) => MangaRemoteMangaItem(
    id: _integer(book['id']).toString(),
    title: label(book['title']),
    chapterCount: _count(book['chapterCount']),
    status: status(book['status']),
    author: book['author'] == null ? null : label(book['author']),
    cover: _thumbnail(book['thumbnailUrl']),
    tags: tags(book['genre']),
  );

  // 旧版按分类列书，每次只访问一个分类，搜索同样按分类逐页筛选。
  Future<MangaRemoteCatalogPage> _category(
    String query,
    String? cursor,
    MangaPurpose purpose,
    Future<void>? cancel,
  ) async {
    final ids = cursor == null
        ? _objects(await loadJson(uri('api/v1/category'), purpose, cancel)).map((row) => _integer(row['id'])).toSet()
        : cursor.split(',').map(_integer).toSet();
    if (ids.isEmpty) return const MangaRemoteCatalogPage(items: []);
    final id = ids.first;
    ids.remove(id);
    final books = _objects(await loadJson(uri('api/v1/category/$id'), purpose, cancel));
    final needle = query.toLowerCase();
    return MangaRemoteCatalogPage(
      items: books.map(_item).where((book) => book.title.toLowerCase().contains(needle)).toList(),
      nextCursor: ids.isEmpty ? null : ids.join(','),
    );
  }

  @override
  Future<MangaRemoteCatalogPage> browse({
    String query = '',
    String? cursor,
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  }) async {
    if (config.useRest) return _category(query, cursor, purpose, cancel);
    final offset = _integer(cursor ?? 0);
    final data = await _graphql(
      r'''query Library($offset: Int!, $query: String!) {
        mangas(first: 50, offset: $offset, condition: {inLibrary: true}, filter: {title: {includesInsensitive: $query}}, order: [{by: ID}]) {
          nodes { id title status genre thumbnailUrl } pageInfo { hasNextPage }
        }
      }''',
      {'offset': offset, 'query': query},
      purpose,
      cancel,
    );
    final result = _object(data['mangas']);
    final items = _objects(result['nodes']).map(_item).toList();
    if (_more(result) && items.isEmpty) throw _invalid;
    return MangaRemoteCatalogPage(items: items, nextCursor: _more(result) ? '${offset + items.length}' : null);
  }

  MangaRemoteChapterItem _chapter(_Json entry) => MangaRemoteChapterItem(
    id: _integer(config.useRest ? entry['index'] : entry['id']).toString(),
    name: label(entry['name']),
    number: _number(entry['chapterNumber'], entry['name']),
    pageCount: _count(entry['pageCount']),
  );

  @override
  Future<List<MangaRemoteChapterItem>> chapters(
    String mangaKey, {
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  }) {
    final id = _integer(mangaKey);
    return _collectChapters((_, offset) async {
      if (config.useRest) {
        final rows = _objects(await loadJson(uri('api/v1/manga/$id/chapters'), purpose, cancel));
        return (items: rows.map(_chapter), more: false);
      }
      final data = await _graphql(
        r'''query Chapters($id: Int!, $offset: Int!) {
          chapters(first: 100, offset: $offset, condition: {mangaId: $id}, order: [{by: SOURCE_ORDER}]) {
            nodes { id name chapterNumber pageCount } pageInfo { hasNextPage }
          }
        }''',
        {'id': id, 'offset': offset},
        purpose,
        cancel,
      );
      final result = _object(data['chapters']);
      return (items: _objects(result['nodes']).map(_chapter), more: _more(result));
    });
  }

  Uri _pageUri(Object? value) {
    if (value is! String || value.isEmpty || value.length > 8192) throw _invalid;
    // 反代的挂载路径不一定出现在服务端返回的 /api/v1/... 中。
    final path = value.startsWith('/api/') ? value.substring(1) : value;
    final parsed = Uri.tryParse(path);
    if (parsed == null) throw _invalid;
    return base.resolveUri(parsed);
  }

  @override
  Future<List<MangaRemotePageItem>> pages(
    String mangaKey,
    String chapterKey, {
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
  }) async {
    final id = _integer(chapterKey);
    if (config.useRest) {
      final path = 'api/v1/manga/${_integer(mangaKey)}/chapter/$id';
      final chapter = _object(await loadJson(uri(path), purpose, cancel));
      final count = _pageCount(chapter['pageCount']);
      return List.generate(count, (i) => MangaRemotePageItem(uri: uri('$path/page/$i')));
    }
    final data = await _graphql(
      r'''mutation Pages($id: Int!) { fetchChapterPages(input: {chapterId: $id}) { pages } }''',
      {'id': id},
      purpose,
      cancel,
    );
    final pages = _array(_object(data['fetchChapterPages'])['pages']);
    if (pages.isEmpty) throw _invalid;
    return [for (final path in pages) MangaRemotePageItem(uri: _pageUri(path))];
  }
}

final class _Kavita extends _JsonConnector {
  _Kavita(super.http, super.config);

  Completer<void>? _stop;
  int _waiting = 0;
  Future<String>? _authenticating;
  String? _token;
  int _refreshAt = 0;

  // exp 仅用于安排下一次请求前的换票，身份与读库权限始终由私服校验。
  static int _expires(String token) {
    final parts = token.split('.');
    if (parts.length == 3) {
      try {
        final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
        if (payload case {'exp': final int expiry}) {
          return expiry;
        }
      } on FormatException {
        // 一些反向代理返回没有 JWT 载荷的临时凭据，仍由服务器鉴权。
      }
    }
    return _now + 900;
  }

  static int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  @override
  bool canRepeatDownload({required bool image}) =>
      config.authKind != MangaRemoteAuthKind.apiKey || _token != null && _now < _refreshAt;

  Future<String> _authenticate(MangaPurpose purpose, Completer<void> stop) async {
    try {
      final response = await http.send(
        config,
        uri('api/Plugin/authenticate', {'apiKey': config.secret, 'pluginName': 'SuperXD'}),
        method: 'POST',
        purpose: purpose,
        authenticate: false,
        cancel: stop.future,
      );
      final token = _object(await _decode(response.bytes))['token'];
      if (closed || stop.isCompleted) throw _cancelled;
      if (token is! String || token.isEmpty || token.length > 16384 || token.contains(RegExp(r'[^!-~]'))) {
        throw const MangaRemoteException('Kavita 未返回有效的授权', code: MangaErrorCode.unauthorized);
      }
      _refreshAt = _expires(token) - 30;
      _token = token;
      return token;
    } finally {
      _stop = null;
      _authenticating = null;
    }
  }

  @override
  String label(Object? value) {
    if (value is String && _token != null && value.contains(_token!)) return '未命名';
    return super.label(value);
  }

  @override
  Future<T> authorized<T>(
    MangaPurpose purpose,
    Future<void>? cancel,
    Future<T> Function(Map<String, String>) action,
  ) async {
    if (closed) throw _cancelled;
    if (config.authKind != MangaRemoteAuthKind.apiKey) return action(const {});
    var token = _token;
    if (token == null || _now >= _refreshAt) {
      // 只有最后一位等待者取消，才能中断共用的换票请求。
      final pending = _authenticating ??= _authenticate(purpose, _stop = Completer<void>());
      _waiting++;
      try {
        token = cancel == null
            ? await pending
            : await Future.any([pending, cancel.then<String>((_) => throw _cancelled)]);
      } finally {
        _waiting--;
        if (_waiting == 0 && _stop != null && !_stop!.isCompleted) {
          _stop!.complete();
          await _drain();
        }
      }
    }
    if (closed) throw _cancelled;
    try {
      return await action({'authorization': 'Bearer $token'});
    } on MangaRemoteException catch (error) {
      // 旧请求的迟到失败只清自己的凭据，交给用户发起下一次访问。
      if (error.code == MangaErrorCode.unauthorized && _token == token) _token = null;
      rethrow;
    }
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    _token = null;
    if (_stop != null && !_stop!.isCompleted) _stop!.complete();
    await _drain();
  }

  Future<void> _drain() async {
    try {
      await _authenticating;
    } on MangaRemoteException {
      // 换票错误仍由等待该次换票的调用者处理。
    }
  }

  MangaRemoteMangaItem _item(_Json book) {
    final id = _integer(book['seriesId'] ?? book['id']).toString();
    return MangaRemoteMangaItem(
      id: id,
      title: label(book['name'] ?? book['originalName']),
      chapterCount: _count(book['chapterCount']),
      cover: MangaRemoteCoverRef(uri: uri('api/image/series-cover', {'seriesId': id})),
    );
  }

  @override
  Future<MangaRemoteCatalogPage> browse({
    String query = '',
    String? cursor,
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  }) async {
    final index = _integer(cursor ?? 1);
    final List<Object?> rows;
    if (query.isNotEmpty) {
      final url = uri('api/Search/search', {'queryString': query, 'includeChapterAndFiles': 'false'});
      final result = _object(await loadJson(url, purpose, cancel));
      rows = _array(result['series']);
    } else {
      final url = uri('api/Series/all-v2', {'PageNumber': '$index', 'PageSize': '$_pageSize'});
      rows = _array(
        await loadJson(
          url,
          purpose,
          cancel,
          post: const {
            'statements': <Object>[],
            'combination': 1,
            'sortOptions': {'sortField': 0, 'isAscending': true},
          },
        ),
      );
    }
    return MangaRemoteCatalogPage(
      items: rows.map(_object).map(_item).toList(),
      nextCursor: query.isEmpty && rows.length == _pageSize ? '${index + 1}' : null,
    );
  }

  @override
  Future<List<MangaRemoteChapterItem>> chapters(
    String mangaKey, {
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  }) async {
    final url = uri('api/Series/volumes', {'seriesId': _integer(mangaKey).toString()});
    final volumes = _objects(await loadJson(url, purpose, cancel));
    final chapters = <MangaRemoteChapterItem>[];
    for (final volume in volumes) {
      for (final chapter in _objects(volume['chapters'])) {
        if (chapters.length >= _maxEntries) throw _tooMany;
        final title = chapter['titleName'] ?? chapter['title'];
        final number = chapter['number'] ?? chapter['range'] ?? volume['number'];
        if (number != null && number is! String && number is! num) throw _invalid;
        chapters.add(
          MangaRemoteChapterItem(
            id: _integer(chapter['id']).toString(),
            name: label(title is String && title.trim().isNotEmpty ? title : '第 ${number ?? chapters.length + 1} 话'),
            number: _number(number, title),
            pageCount: _count(chapter['pages']),
          ),
        );
      }
    }
    return chapters;
  }

  @override
  Future<List<MangaRemotePageItem>> pages(
    String mangaKey,
    String chapterKey, {
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
  }) async {
    final params = {'chapterId': _integer(chapterKey).toString()};
    final chapter = _object(await loadJson(uri('api/Reader/chapter-info', params), purpose, cancel));
    if (chapter['seriesId'] != null && _integer(chapter['seriesId']) != _integer(mangaKey)) throw _invalid;
    return List.generate(
      _pageCount(chapter['pages']),
      (i) => MangaRemotePageItem(uri: uri('api/Reader/image', {...params, 'page': '$i'})),
    );
  }
}

/// 按已绑定的书号读取当前书目。OPDS 的章节清单本身就是最新目录项，复用结果。
extension MangaRemoteMetadata on MangaRemoteConnector {
  Future<MangaRemoteMangaItem> readMetadata(
    String key,
    List<MangaRemoteChapterItem> chapters,
    MangaPurpose purpose,
    Future<void> cancel,
  ) async {
    final connector = this;
    switch (connector) {
      case OpdsConnector():
        return MangaRemoteMangaItem(id: key, title: chapters.single.name, cover: connector.recentCover(key));
      case _Komga():
        final url = connector.uri('api/v1/series/${connector._key(key)}');
        return connector._item(_object(await connector.loadJson(url, purpose, cancel)));
      case _Kavita():
        final url = connector.uri('api/Series/${_integer(key)}');
        return connector._item(_object(await connector.loadJson(url, purpose, cancel)));
      case _Suwayomi():
        final id = _integer(key);
        if (connector.config.useRest) {
          final url = connector.uri('api/v1/manga/$id');
          return connector._item(_object(await connector.loadJson(url, purpose, cancel)));
        }
        final data = await connector._graphql(
          r'query Metadata($id: Int!) { manga(id: $id) { id title author status genre thumbnailUrl } }',
          {'id': id},
          purpose,
          cancel,
        );
        return connector._item(_object(data['manga']));
      default:
        throw _invalid;
    }
  }
}

/// 只给已建立的连接器提供进度操作。Kavita 的换票、并发与撤销语义和读图相同。
extension MangaRemoteProgress on MangaRemoteConnector {
  Future<void> writeProgress({
    required String mangaKey,
    required String chapterKey,
    required int pageIndex,
    required bool read,
    required MangaPurpose purpose,
    required Future<void> cancel,
  }) async {
    if (pageIndex < 0 || pageIndex >= 0x7fffffff) throw _invalid;
    final connector = this;
    if (connector is! _JsonConnector) throw _invalid;
    late final String path;
    late final _Json body;
    switch (connector) {
      case _Komga():
        path = 'api/v1/books/${connector._key(chapterKey)}/read-progress';
        body = {'page': pageIndex + 1, 'completed': read};
      case _Kavita():
        path = 'api/Reader/progress';
        body = {'seriesId': _integer(mangaKey), 'chapterId': _integer(chapterKey), 'pageNum': pageIndex};
      case _Suwayomi():
        var id = _integer(chapterKey);
        if (connector.config.useRest) {
          // 旧版 REST 目录的 index 不能直接作为 GraphQL 的章节主键。
          final url = connector.uri('api/v1/manga/${_integer(mangaKey)}/chapter/$id');
          final chapter = _object(await connector.loadJson(url, purpose, cancel));
          id = _integer(chapter['id']);
        }
        final data = await connector._graphql(
          r'''mutation UpdateChapter($id: Int!, $read: Boolean!, $page: Int!) {
            updateChapter(input: {id: $id, patch: {isRead: $read, lastPageRead: $page}}) { chapter { id } }
          }''',
          {'id': id, 'read': read, 'page': pageIndex},
          purpose,
          cancel,
        );
        final result = _object(data['updateChapter']);
        if (_integer(_object(result['chapter'])['id']) != id) throw _invalid;
        return;
      default:
        throw _invalid;
    }
    final response = await connector.authorized(
      purpose,
      cancel,
      (headers) => connector.http.send(
        connector.config,
        connector.uri(path),
        method: connector is _Komga ? 'PATCH' : 'POST',
        purpose: purpose,
        cancel: cancel,
        sameOriginOnly: true,
        followRedirects: false,
        headers: {'content-type': 'application/json', ...headers},
        body: jsonEncode(body),
      ),
    );
    if (response.bytes.isNotEmpty) {
      final result = await _decode(response.bytes);
      if (result == false || result is _Json && (result['error'] != null || result['success'] == false)) {
        throw _invalid;
      }
    }
  }
}
