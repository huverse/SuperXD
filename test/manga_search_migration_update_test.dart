import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_source_vault.dart';

import 'manga_test_plugin_support.dart';

class _Links extends Fake implements MangaRemoteVaultPort, MangaRemoteLinkVaultPort {
  final memory = MemoryMangaRemoteVault();
  int writes = 0;
  bool rejectStage = false, rejectPublish = false, dropReceipt = false;
  Completer<void>? hold;
  final entered = Completer<void>();

  @override
  Future<MangaServerWrite?> pendingWrite() => memory.pendingWrite();
  @override
  Future<void> prepareWrite(MangaServerWrite write) => memory.prepareWrite(write);
  @override
  Future<void> finishWrite() => memory.finishWrite();
  @override
  Future<void> save(MangaRemoteServerConfig config) => memory.save(config);
  @override
  Future<MangaRemoteServerConfig?> read(String instanceId) async {
    if (hold != null) {
      if (!entered.isCompleted) entered.complete();
      await hold!.future;
    }
    return memory.read(instanceId);
  }
  @override
  Future<Uri?> readLink(String instanceId, String key, {String cacheId = ''}) =>
      memory.readLink(instanceId, key, cacheId: cacheId);
  @override
  Future<void> saveLink(String instanceId, String key, Uri uri, {String cacheId = ''}) async {
    writes++;
    final publishing = (await memory.read(instanceId))!.cacheId == cacheId;
    if (publishing ? rejectPublish : rejectStage) throw StateError('拒绝写入');
    await memory.saveLink(instanceId, key, uri, cacheId: cacheId);
    if (dropReceipt) throw TimeoutException('写后丢失回执');
  }
}

class _Policy implements NetworkPolicy {
  NetworkMode mode = NetworkMode.online;
  NetworkService? denied;

  @override
  bool allows(NetworkService service) => service != denied && networkModeAllows(mode, service);
}

const _host = 'raw.githubusercontent.com';
const _path = 'example/fixture/main';
final _png = File('test/fixtures/manga_native/page.png').absolute;

http.Response _json(Object value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), 200, headers: {'content-type': 'application/json'});

void main() {
  late MangaTestFeedPlugin feed;
  late String jsId;
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    feed = await MangaTestFeedPlugin.create();
    jsId = feed.sourceId;
  });

  late Directory root;
  late MangaWorkspacePort workspace;
  late _Policy policy;
  late DateTime predicted;
  late int count;
  late _Links links;
  List<Map<String, Object>>? komgaChapters;
  late bool duplicateNumber;
  late String status;
  late String seriesId;
  late Map<String, Object> metadata;
  late List<Uri> calls;
  late int code;
  late Future<void> Function(Uri)? onRequest;
  http.Response? Function(Uri)? distribution;
  final retryAt = campusMoment(campusToday(), 0).add(const Duration(days: 2, seconds: 37));

  Future<http.Response> send(http.Request request) async {
    if (distribution?.call(request.url) case final response?) return response;
    if (feed.handle(request) case final response?) return response;
    final url = request.url;
    calls.add(url);
    await onRequest?.call(url);
    if (url.host == 'opds.example.org') {
      if (url.path == '/results') {
        return http.Response.bytes(utf8.encode('''<feed xmlns="http://www.w3.org/2005/Atom" xmlns:pse="http://vaemendis.net/opds-pse/ns">
          <entry><id>urn:example:1</id><title>星河</title>
          <link rel="http://vaemendis.net/opds-pse/stream" type="image/png"
            href="/tiles/{pageNumber}.png" pse:count="2"/></entry></feed>'''), 200,
            headers: {'content-type': 'application/atom+xml'});
      }
      return _json({
        'links': [
          {'rel': 'search', 'href': '/results{?query}', 'type': 'application/atom+xml', 'templated': true},
        ],
        'publications': <Object>[],
      });
    }
    if (url.host == 'broken.example.org') return http.Response('', 500);
    if (url.host == 'limited.example.org') {
      return http.Response('', 429, headers: {'retry-after': HttpDate.format(retryAt)});
    }
    if (url.host == 'check.example.org') return http.Response('', 403, headers: {'cf-mitigated': 'challenge'});
    if (url.host == 'books.example.org' || url.host == 'books-alt.example.org') {
      if (url.path == '/api/v1/series') {
        final paged = url.queryParameters['search'] == '分组翻页';
        final second = paged && url.queryParameters['page'] == '1';
        return _json({
          'content': [
            if (second) {'id': 'next', 'name': '远方星图'} else {'id': 'k', 'name': '极地星图'},
          ],
          'last': !paged || second,
        });
      }
      if (url.path == '/api/v1/series/k') {
        return _json({
          'id': seriesId,
          'metadata': {
            'title': '修订星图',
            'status': 'ONGOING',
            'tags': ['科幻'],
          },
        });
      }
      if (url.path == '/api/v1/series/k/thumbnail') {
        return http.Response.bytes(await _png.readAsBytes(), 200, headers: {'content-type': 'image/png'});
      }
      if (url.path.endsWith('/books')) {
        return _json({
          'content': komgaChapters ?? [
            {'id': 'c1', 'name': '第一话', 'number': 1},
          ],
          'last': true,
        });
      }
    }
    if (url.host == _host) {
      if (code != 200) return http.Response('', code);
      if (url.path == '/$_path/catalog.json') {
        final query = url.queryParameters['q'];
        final matches = query == null ||
            query.isEmpty ||
            mangaSearchIndexText([
              metadata['title'] as String,
              metadata['author'] as String? ?? '',
            ]).contains(normalizeMangaSearchText(query));
        return _json({
          'items': [
            if (matches)
              {
                'key': 'book',
                ...metadata,
                'status': status,
                'chapters': [
                  for (var i = 1; i <= count; i++)
                    {
                      'key': 'ch$i',
                      'title': '第$i话',
                      'number': duplicateNumber ? '1.0' : '$i.0',
                      if (duplicateNumber) 'scanlator': i == 1 ? '甲组' : '乙组',
                      'uploadDate': predicted.subtract(Duration(days: 7 * (3 - i))).millisecondsSinceEpoch,
                      'pages': [for (var j = 1; j <= 2; j++) 'https://$_host/$_path/$j.png'],
                    },
                ],
              },
          ],
        });
      }
      if (url.path.endsWith('.png')) {
        return http.Response.bytes(await _png.readAsBytes(), 200, headers: {'content-type': 'image/png'});
      }
    }
    throw StateError('未声明的模拟请求');
  }

  Future<void> open({bool useLinks = false}) async {
    workspace = await openMangaGatewayWorkspace(
      root,
      network: policy,
      vault: useLinks ? links : MemoryMangaRemoteVault(),
      sourceVault: MemoryMangaSourceVault(),
      envelopeVerifier: feed.verifier,
      client: MockClient(send),
    );
    addTearDown(workspace.close);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-search-');
    addTearDown(() => root.delete(recursive: true));
    policy = _Policy();
    count = 2;
    links = _Links();
    komgaChapters = null;
    duplicateNumber = false;
    code = 200;
    status = 'ongoing';
    seriesId = 'k';
    metadata = {'title': '龙珠'};
    calls = [];
    onRequest = null;
    distribution = null;
    predicted = campusMoment(campusToday(), 0).add(const Duration(days: 1));
    await open();
    expect((await workspace.allSources()).single.kind, MangaRuntimeKind.local);
    expect(await workspace.installedPlugins(), isEmpty);
    await feed.installInto(workspace, basePath: _path);
    expect(calls, isEmpty);
  });

  Future<void> komga(String id, {String host = 'books.example.org'}) => workspace.saveRemoteServer(
    MangaRemoteServerConfig(
      instanceId: id,
      kind: MangaRemoteKind.komga,
      displayName: '书库$id',
      origin: Uri.https(host, ''),
    ),
  );

  Future<MangaChapterRecord> local() async {
    final dir = await Directory(p.join(root.path, 'local', '龍珠', '第1话')).create(recursive: true);
    for (var i = 1; i <= 2; i++) {
      await _png.copy(p.join(dir.path, '$i.png'));
    }
    await workspace.scanLocal();
    final entry = (await workspace.library()).single;
    return (await workspace.chapters(entry.id)).single;
  }

  Future<int> addBook() async {
    final item = (await workspace.browseSource(jsId)).items.single;
    return workspace.syncSourceManga(jsId, item);
  }

  // 独立连接的 data_version 能捕捉工作区的任何提交，包括未收藏书目和已有行的修改。
  Future<Database> observeLibrary() async {
    final db = await openDatabase(p.join(root.path, 'manga.db'), singleInstance: false);
    addTearDown(db.close);
    return db;
  }

  Future<void> expectLocalOnly(Database db, int id) async {
    expect((await db.query('manga', columns: ['id'])).single['id'], id);
    expect((await db.query('chapter', columns: ['manga_id'])).single['manga_id'], id);
    expect(await db.query('remote_binding'), isEmpty);
    expect(await db.query('manga_migration_log'), isEmpty);
    expect(await db.query('manga_migration_chapter'), isEmpty);
  }

  final blocked = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.restricted));
  final stale = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.conflict));

  test('扩展批更拒绝检查失败仓库与过期条目，回退核对待审槽后才恢复权限', () async {
    final review = workspace as MangaExtensionReviewPort;
    final checks = workspace as MangaExtensionUpdatePort;
    Future<MangaInstalledPluginSummary> installed() async => (await workspace.installedPlugins()).single;
    Future<MangaExtensionRepoSummary> repo() async => (await workspace.extensionRepos()).single;
    final origin = await repo();
    final original = await installed();
    expect(original.repoIdentityKey, isNotNull);
    expect(original.repoIdentityKey, origin.repoIdentityKey);
    expect(original.sha256, origin.plugins.single.sha256);
    var downloads = 0;
    var fail = false;
    Future<void> publish(int version, {required bool wider}) async {
      final manifest = {
        ...MangaTestFeedPlugin.manifestJson, 'version': '$version.0.0',
        if (!wider) 'pacing': {'requests': 10, 'windowMs': 1000},
      };
      final bytes = ZipEncoder().encode(Archive()
        ..add(ArchiveFile.string('manifest.json', jsonEncode(manifest)))
        ..add(ArchiveFile.string('index.js', feed.package.script))
        ..add(ArchiveFile.string('LICENSE', 'MIT')));
      final signed = await feed.keys.seal({
        'format': 1, 'version': version, 'publishedAt': '2025-01-01T00:00:00Z',
        'plugins': [{
          'id': original.id, 'version': '$version.0.0', 'url': MangaTestFeedPlugin.packageUri.toString(),
          'sha256': sha256.convert(bytes).toString(), 'size': bytes.length,
        }],
      }, SignedContent.mangaPlugin, [feed.keys.offline]);
      distribution = (url) {
        if (url == MangaTestFeedPlugin.repoUri) return fail ? http.Response('', 500) : _json(signed);
        if (url != MangaTestFeedPlugin.packageUri) return null;
        downloads++;
        return http.Response.bytes(bytes, 200);
      };
      await workspace.refreshExtensionRepo(origin.id);
    }
    await publish(2, wider: false);
    final page = await repo();
    await expectLater(review.installCatalogPlugin(origin.id, origin.plugins.single, batch: true), stale);
    fail = true;
    expect((await checks.checkExtensionUpdates()).failed, 1);
    expect((await repo()).batchEligible, isFalse);
    await expectLater(review.installCatalogPlugin(page.id, page.plugins.single, batch: true), stale);
    expect(downloads, 0);
    fail = false;
    expect((await checks.checkExtensionUpdates()).failed, 0);
    final valid = await repo();
    expect(valid.batchEligible, isTrue);
    await review.installCatalogPlugin(valid.id, valid.plugins.single, batch: true);
    final before = await installed();
    expect(before.previousSha256, original.sha256);
    expect(before.previousManifest!.scope.difference(before.manifest.scope).isNotEmpty, isTrue);
    await publish(3, wider: true);
    final next = await repo();
    await review.installCatalogPlugin(next.id, next.plugins.single, batch: true);
    final pending = await installed();
    expect(pending.pendingSha256, next.plugins.single.sha256);
    await expectLater(review.reviewPlugin(before, rollback: true), stale);
    expect((await installed()).sha256, before.sha256);
    await review.reviewPlugin(pending, rollback: true);
    expect((await installed()).sha256, original.sha256);
    expect((await installed()).pendingUpgrade, isNull);
    expect(downloads, 2);
  });

  test('聚合搜索按图源保留翻页游标，续查同一条件仅读取下一页', () async {
    await komga('books');
    final delivered = <MangaAggregateSearchHit>[];
    final hits = await workspace.aggregateSearch('分组翻页', instanceIds: {'local', 'books'}, onResult: delivered.add);
    expect(hits.first.hasMore, isFalse);
    final first = hits.last;
    expect(first.items.single.id, 'k');
    expect(first.hasMore, isTrue);
    expect(first.nextCursor, '1');
    expect(delivered.singleWhere((hit) => hit.source.instanceId == 'books').nextCursor, first.nextCursor);
    expect(calls.single.queryParameters['page'], '0');
    final rest = await workspace.browseSource(first.source.instanceId, query: '分组翻页', cursor: first.nextCursor);
    expect(rest.items.single.id, 'next');
    expect(rest.nextCursor, isNull);
    expect(calls.map((url) => url.queryParameters['page']), ['0', '1']);
  });

  test('只有漫本纯拉丁数字长查询采用前三词，链接及混合文字原样保留', () {
    const plugin = 'community.zh.manben', long = '  Star   Map 23  Part One ';
    expect(effectiveMangaSearchQuery(plugin, long), 'Star Map 23');
    expect(effectiveMangaSearchQuery('org.example.manben', long), long);
    for (final query in ['Star Map 23', 'Star Map 中文 23', 'Star Map: Part 1', 'https://example.org/Star/Map/Part/1']) {
      expect(effectiveMangaSearchQuery(plugin, query), query);
    }
  });

  test('本地检索支持简繁、首字母与全角，JS 图源按搜索词检索，HTTPS 失败独立回报，分级收紧撤销在用连接器', () async {
    final chapter = await local();
    await komga('books');
    await komga('broken', host: 'broken.example.org');
    final events = <MangaAggregateSearchHit>[];
    expect((await workspace.allSources()).first.pinned, isFalse);
    await workspace.setSourcePinned('local', true);
    await workspace.touchSource(jsId);
    expect((await workspace.overview()).recentSourceIds, [jsId]);
    final hits = await workspace.aggregateSearch('ＬＺ', onResult: events.add);
    expect(events, unorderedEquals(hits));
    expect(hits.map((hit) => hit.source.instanceId), ['local', 'books', 'broken', jsId]);
    expect(hits.first.source.pinned, isTrue);
    expect(hits.first.items.single.title, '龍珠');
    expect(hits[1].items.single.title, '极地星图');
    expect(hits[2].error, isNotNull);
    expect(hits.last.items.single.title, '龙珠');
    expect(await workspace.syncSourceManga('local', hits.first.items.single, favorite: false), chapter.mangaId);
    expect((await workspace.manga(chapter.mangaId))!.favorite, isTrue);
    expect((await workspace.aggregateSearch('龍珠', instanceIds: {jsId})).single.items.single.id, 'book');
    expect((await workspace.browseSource(jsId, filters: {'status': 'completed'})).items, isEmpty);
    await expectLater(workspace.browseSource(jsId, filters: {'invalid': 'x'}), throwsA(isA<MangaRemoteException>()));
    final seen = calls.length;
    await workspace.saveUpdatePreferences(const MangaUpdatePreferences(maxContentRating: ContentRating.everyone));
    expect((await workspace.aggregateSearch('龙珠', instanceIds: {jsId})), isEmpty);
    await expectLater(workspace.browseSource(jsId), blocked);
    expect(calls, hasLength(seen));
  });

  test('本地目录对 OR 两边都应用连载状态与全部标签', () async {
    for (final (title, state, genres) in const [
      ('星图初章', MangaStatus.ongoing, ['冒险', '科幻']),
      ('星图续篇', MangaStatus.completed, ['冒险']),
      ('潮汐初章', MangaStatus.completed, ['科幻']),
      ('潮汐终章', MangaStatus.completed, ['冒险', '科幻']),
      ('群岛', MangaStatus.completed, ['冒险', '科幻']),
    ]) {
      final chapter = await Directory(p.join(root.path, 'local', title, '第1话')).create(recursive: true);
      await _png.copy(p.join(chapter.path, '1.png'));
      await File(p.join(chapter.parent.path, 'details.json')).writeAsString(
        jsonEncode({'title': title, 'status': state.index, 'genre': genres}),
      );
    }
    await workspace.scanLocal();
    for (final query in ['星图 OR 潮汐', '潮汐 OR 星图']) {
      expect((await workspace.browseSource('local', query: query)).items, hasLength(4));
      final results = await workspace.browseSource(
        'local',
        query: query,
        filters: const {'status': 'completed', 'tags': '冒险,科幻'},
      );
      expect(results.items.single.title, '潮汐终章');
    }
    expect(calls, isEmpty);
  });

  test('搜源并发设为一时串行派发，按图源顺序返回', () async {
    final ids = {'book1', 'book2', 'book3'};
    for (final id in ids) {
      await komga(id);
    }
    await workspace.saveModuleSettings(const MangaModuleSettings(globalSearchConcurrency: 1));
    var running = 0, peak = 0;
    onRequest = (_) async {
      running++;
      if (running > peak) peak = running;
      await Future<void>.delayed(const Duration(milliseconds: 15));
      running--;
    };
    final hits = await workspace.aggregateSearch('星图', instanceIds: ids);
    expect(hits.map((hit) => hit.source.instanceId), ids.toList());
    expect(hits.every((hit) => hit.error == null), isTrue);
    expect(peak, 1);
  });

  test('聚合搜索最多并发八个图源，跨两台主机派发且保留顺序', () async {
    final ids = {for (var i = 0; i < 9; i++) 'book$i'};
    for (final (i, id) in ids.indexed) {
      await komga(id, host: i.isEven ? 'books.example.org' : 'books-alt.example.org');
    }
    await workspace.saveModuleSettings(const MangaModuleSettings(globalSearchConcurrency: 8));
    final ready = Completer<void>(), release = Completer<void>();
    var active = 0, peak = 0;
    onRequest = (_) async {
      active++;
      if (active > peak) peak = active;
      if (active == 8 && !ready.isCompleted) ready.complete();
      await release.future;
      active--;
    };
    final pending = workspace.aggregateSearch('星图', instanceIds: ids);
    try {
      await ready.future.timeout(const Duration(seconds: 5));
    } finally {
      release.complete();
    }
    final hits = await pending;
    expect(peak, 8);
    expect(hits.map((hit) => hit.source.instanceId), ids.toList());
    expect(hits.every((hit) => hit.error == null), isTrue);
  });

  test('未读过的书跳过更新，开始后按开关刷新书名、标签和检索索引', () async {
    await komga('books');
    final id = await workspace.syncSourceManga('books', const MangaRemoteMangaItem(id: 'k', title: '初版'));
    const settings = MangaUpdatePreferences(skipUnstarted: true);
    await workspace.saveUpdatePreferences(settings);
    calls.clear();
    expect((await workspace.updateLibrary()).skipped, 1);
    expect(calls, isEmpty);
    await workspace.setChapter((await workspace.chapters(id)).single.id, read: true);
    expect((await workspace.updateLibrary()).updated, 1);
    expect(calls.single.path, '/api/v1/series/k/books');
    expect((await workspace.manga(id))!.title, '初版');
    await workspace.saveUpdatePreferences(settings.copyWith(refreshMetadata: true));
    seriesId = 'other';
    expect((await workspace.updateLibrary()).failed, 1);
    expect((await workspace.library()).single.title, '初版');
    seriesId = 'k';
    expect((await workspace.updateLibrary()).updated, 1);
    expect(calls.last.path, '/api/v1/series/k');
    final book = (await workspace.library(query: '修订星图')).single;
    expect(book.genre, ['科幻']);
    expect(book.readCount, 1);
  });

  for (final due in [false, true]) {
    test('${due ? '到期' : '手动'}更新取到候选后移出书架，跳过请求并推进进度，详情页仍可刷新', () async {
      await komga('books');
      final id = await workspace.syncSourceManga('books', const MangaRemoteMangaItem(id: 'k', title: '候选书'));
      calls.clear();
      Future<void>? removed;
      final progress = <MangaLibraryUpdateProgress>[];
      void remove(MangaLibraryUpdateProgress item) {
        progress.add(item);
        // 候选已读出，按同一工作区的串行顺序在抓取前排入移出操作。
        removed ??= workspace.setFavorite({id}, false);
      }
      final result = due
          ? await workspace.updateDueLibrary(onProgress: remove)
          : await workspace.updateLibrary(onProgress: remove);
      await removed;
      expect((result.updated, result.failed, result.skipped), (0, 0, 1));
      expect(progress.map((item) => (item.completed, item.total)), [(0, 1), (1, 1)]);
      expect(calls, isEmpty);
      await workspace.refreshRemoteManga(id);
      const series = '/api/v1/series/k';
      expect(calls.map((u) => u.path), ['$series/books', series, '$series/thumbnail']);
      final repaired = (await workspace.manga(id))!;
      expect(repaired.favorite, isFalse);
      expect(repaired.title, '候选书');
      expect(repaired.coverPath, isNotNull);
      calls.clear();
      await workspace.refreshRemoteManga(id);
      expect(calls.single.path, '$series/books');
    });

    test('${due ? '到期' : '手动'}更新在途移出单书，取消请求并保留同源其他书的进度', () async {
      await komga('books');
      final id = await workspace.syncSourceManga('books', const MangaRemoteMangaItem(id: 'k', title: '移出'));
      await workspace.syncSourceManga('books', const MangaRemoteMangaItem(id: 'next', title: '保留'));
      calls.clear();
      final started = Completer<void>(), release = Completer<void>();
      onRequest = (url) async {
        if (url.path != '/api/v1/series/k/books') return;
        started.complete();
        await release.future;
      };
      final progress = <MangaLibraryUpdateProgress>[];
      final pending = due
          ? workspace.updateDueLibrary(onProgress: progress.add)
          : workspace.updateLibrary(onProgress: progress.add);
      try {
        await started.future.timeout(const Duration(seconds: 5));
        await workspace.setFavorite({id}, false);
        final result = await pending.timeout(const Duration(seconds: 5));
        expect((result.updated, result.failed, result.skipped, result.cancelled), (1, 0, 1, false));
        expect(progress.map((item) => (item.completed, item.total)), [(0, 2), (1, 2), (2, 2)]);
        expect(calls.map((uri) => uri.path), unorderedEquals(['/api/v1/series/k/books', '/api/v1/series/next/books']));
      } finally {
        release.complete();
        await pending;
      }
    });
  }

  test('脚本源默认只刷新章节与连载状态，开启后同步书名、作者和标签', () async {
    metadata = {
      'title': '星云',
      'author': '合成作者',
      'tags': ['科幻'],
    };
    await addBook();
    metadata = {
      'title': '星云外传',
      'author': '合成工作室',
      'tags': ['冒险'],
    };
    count++;
    status = 'completed';
    expect((await workspace.updateLibrary()).updated, 1);
    final original = (await workspace.library()).single;
    expect(original.totalCount, count);
    expect(original.status, MangaStatus.completed.index);
    expect(original.title, '星云');
    expect(original.author, '合成作者');
    expect(original.genre, ['科幻']);
    await workspace.saveUpdatePreferences(const MangaUpdatePreferences(skipCompleted: false, refreshMetadata: true));
    expect((await workspace.updateLibrary()).updated, 1);
    final refreshed = (await workspace.library(query: '星云外传')).single;
    expect(refreshed.id, original.id);
    expect(refreshed.author, '合成工作室');
    expect(refreshed.genre, ['冒险']);
    expect(await workspace.library(query: '科幻'), isEmpty);
  });

  test('请求独立取消，四个搜索协程封顶，后续源不会继续派发', () async {
    final ids = <String>{};
    for (var i = 0; i < 8; i++) {
      final id = 'books$i';
      ids.add(id);
      await komga(id);
    }
    final entered = Completer<void>();
    final release = Completer<void>();
    final cancel = Completer<void>();
    onRequest = (_) {
      if (calls.length == 2) entered.complete();
      return release.future;
    };
    final pending = workspace.aggregateSearch('星图', instanceIds: ids, cancel: cancel.future);
    await entered.future.timeout(const Duration(seconds: 5));
    cancel.complete();
    release.complete();
    expect(await pending, isEmpty);
    expect(calls.length, inInclusiveRange(2, 4));
  });

  test('迁源区分目标失效、搜索失败和正常空结果，部分失败仍保留其它图源的候选', () async {
    final id = (await local()).mangaId;
    await komga('broken', host: 'broken.example.org');
    await expectLater(
      workspace.findMigrationCandidates(id, instanceId: 'removed'),
      throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.sourceMissing)),
    );
    final failed = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.network));
    await expectLater(workspace.findMigrationCandidates(id, instanceId: 'broken'), failed);
    expect(calls.map((uri) => uri.host), ['broken.example.org']);
    final candidates = await workspace.findMigrationCandidates(id);
    expect(candidates.single.source.instanceId, jsId);

    metadata = {'title': '极地星图'};
    expect(await workspace.findMigrationCandidates(id, instanceId: jsId), isEmpty);
    await expectLater(workspace.findMigrationCandidates(id), failed);
  });

  test('指定目标要求验证时保留错误码和验证请求，不自动重试', () async {
    final id = (await local()).mangaId;
    await komga('check', host: 'check.example.org');
    await expectLater(
      workspace.findMigrationCandidates(id, instanceId: 'check'),
      throwsA(isA<MangaRemoteException>()
          .having((e) => e.code, 'code', MangaErrorCode.challengeRequired)
          .having((e) => e.challenge?.sourceId, 'sourceId', 'check')),
    );
    expect(calls.map((uri) => uri.host), ['check.example.org']);
  });

  test('指定迁移目标限流时透传原始冷却时刻，冷却内再查不发请求', () async {
    final id = (await local()).mangaId;
    await komga('limited', host: 'limited.example.org');
    final limited = throwsA(isA<MangaRemoteException>()
        .having((e) => e.code, 'code', MangaErrorCode.rateLimited)
        .having((e) => e.retryAt, 'retryAt', retryAt));
    await expectLater(workspace.findMigrationCandidates(id, instanceId: 'limited'), limited);
    await expectLater(workspace.findMigrationCandidates(id, instanceId: 'limited'), limited);
    expect(calls.map((uri) => uri.host), ['limited.example.org']);
  });

  test('迁移改词逐源交付，成功候选与并行失败都可见', () async {
    final id = (await local()).mangaId;
    await komga('broken', host: 'broken.example.org');
    metadata = {'title': '远海星图'};
    final events = <MangaAggregateSearchHit>[];
    final snapshots = <List<MangaMigrationCandidate>>[];
    final candidates = await (workspace as MangaMigrationSessionPort).searchMigration(
      id,
      query: '远海',
      onResult: (hit, candidates) {
        events.add(hit);
        snapshots.add(candidates);
      },
    );
    expect(events.map((hit) => hit.source.instanceId), unorderedEquals(['broken', jsId]));
    expect(events.singleWhere((hit) => hit.source.instanceId == 'broken').error, MangaErrorCode.network);
    expect(snapshots.last.single.item.title, '远海星图');
    expect(candidates.single.item.title, '远海星图');
    expect(calls.singleWhere((uri) => uri.host == _host).queryParameters['q'], '远海');
  });

  test('预览读取脚本详情和实际章节，取消或停用图源不留下书、章、绑定及撤销记录', () async {
    final id = (await local()).mangaId;
    final candidate = (await workspace.findMigrationCandidates(id)).single;
    expect(candidate.item.title, '龙珠');
    const coverUrl = 'https://$_host/$_path/new.png';
    metadata = {'title': '详情星图', 'author': '示例工作室', 'cover': coverUrl};
    count = 3;
    calls.clear();
    final db = await observeLibrary();
    final before = await db.rawQuery('PRAGMA data_version');
    final diff = await workspace.previewMigration(id, candidate);
    expect((diff.verifiedTitle, diff.targetTitle), ('详情星图', '详情星图'));
    expect((diff.author, diff.coverUrl), ('示例工作室', coverUrl));
    expect((diff.originalChapterCount, diff.chapterCount, diff.matchedCount), (1, 3, 1));
    expect((diff.matches.single.originalName, diff.matches.single.targetName), ('第1话', '第1话'));
    expect(diff.previewSnapshotRevision, isNotEmpty);
    expect(diff.targetId, 0);
    // 详情和章节请求同一地址，共用单书快照，预览不下载封面。
    expect(calls.single.path, '/$_path/catalog.json');
    expect(await db.rawQuery('PRAGMA data_version'), before);
    await expectLocalOnly(db, id);
    await workspace.setPluginEnabled(feed.manifest.id, false);
    await expectLater(workspace.executeMigration(diff, const MangaMigrationOptions()), throwsA(isA<MangaRemoteException>()));
    await expectLocalOnly(db, id);
  });

  test('预览中途停止，不再读取自托管详情或写入书库', () async {
    final id = (await local()).mangaId;
    await komga('books');
    final candidate = (await workspace.findMigrationCandidates(id, instanceId: 'books')).single;
    final db = await observeLibrary();
    final before = await db.rawQuery('PRAGMA data_version');
    final entered = Completer<void>(), release = Completer<void>(), cancel = Completer<void>();
    calls.clear();
    onRequest = (_) {
      if (!entered.isCompleted) entered.complete();
      return release.future;
    };
    final pending = (workspace as MangaMigrationSessionPort).previewMigration(id, candidate, cancel: cancel.future);
    final cancelled = expectLater(
      pending,
      throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.cancelled)),
    );
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      cancel.complete();
      await cancelled.timeout(const Duration(seconds: 5));
    } finally {
      release.complete();
    }
    expect(calls, hasLength(1));
    expect(await db.rawQuery('PRAGMA data_version'), before);
    await expectLocalOnly(db, id);
  });

  test('私服详情书号与候选不符时拒绝预览，目标不入库', () async {
    final id = (await local()).mangaId;
    await komga('books');
    final candidate = (await workspace.findMigrationCandidates(id, instanceId: 'books')).single;
    seriesId = 'other';
    final db = await observeLibrary();
    final before = await db.rawQuery('PRAGMA data_version');
    await expectLater(workspace.previewMigration(id, candidate), throwsA(isA<MangaRemoteException>()));
    expect(await db.rawQuery('PRAGMA data_version'), before);
    await expectLocalOnly(db, id);
  });

  for (final previous in [false, true]) {
    test('整书未读后${previous ? "此前已读" : "整书已读"}和同值笔记重写跨重开保留，撤回未动书签', () async {
      final chapter = await local();
      await workspace.setChapter(chapter.id, read: true, bookmark: true);
      await workspace.setNotes(chapter.mangaId, '合成笔记');
      final candidate = (await workspace.findMigrationCandidates(chapter.mangaId)).single;
      final diff = await workspace.previewMigration(chapter.mangaId, candidate);
      final result = await workspace.executeMigration(diff, const MangaMigrationOptions());
      final target = result.targetId;
      await workspace.markAllRead({target}, false);
      if (previous) {
        final second = (await workspace.chapters(target)).singleWhere((c) => c.chapterNumber == 2);
        await workspace.markPreviousRead(second.id);
      } else {
        await workspace.markAllRead({target}, true);
      }
      await workspace.setNotes(target, '合成笔记');
      await workspace.close();
      await open();
      await workspace.rollbackMigration(result.migrationId);
      final chapters = await workspace.chapters(target);
      final first = chapters.singleWhere((c) => c.chapterNumber == 1);
      expect((first.read, first.bookmark, first.data.lastPageRead), (true, false, 0));
      expect(chapters.singleWhere((c) => c.chapterNumber == 2).read, !previous);
      expect((await workspace.manga(target))!.notes, '合成笔记');
    });
  }

  test('增量后的旧键、双译本、负号试看不配对，缺号可识别，小数与唯一话正常迁移', () async {
    final chapter = await local();
    final db = await observeLibrary();
    for (final n in [62, 63, 64, 65.5, 66]) {
      await db.insert('chapter', {
        'manga_id': chapter.mangaId, 'remote_url': 'src$n', 'name': '第$n话', 'chapter_number': n,
        'is_read': 1, 'bookmark': 1, 'last_page_read': 3,
      });
    }
    await komga('books');
    final candidate = (await workspace.findMigrationCandidates(chapter.mangaId, instanceId: 'books')).single;
    komgaChapters = [{'id': 'old62', 'name': '第62话 甲', 'number': 62}];
    final target = await workspace.syncRemoteManga('books', candidate.item);
    komgaChapters = [
      {'id': 'new62', 'name': '第62话 乙', 'number': 62},
      {'id': 'a63', 'name': '第63话 甲', 'number': 63},
      {'id': 'b63', 'name': '第63话 乙', 'number': 63},
      {'id': 'preview', 'name': '第64话试看', 'number': -1},
      {'id': 'decimal', 'name': '第65.5话', 'number': 65.5},
      {'id': 'missing', 'name': '第66话'},
      {'id': 'unique', 'name': '第1话', 'number': 1},
    ];
    final diff = await workspace.previewMigration(chapter.mangaId, candidate);
    expect(diff.chapterCount, 8);
    expect(diff.duplicateNumberCount, 2);
    expect(diff.matches.map((m) => m.number), unorderedEquals([1, 65.5, 66]));
    await workspace.executeMigration(diff, const MangaMigrationOptions());
    for (final c in await workspace.chapters(target)) {
      final migrated = c.chapterNumber == 65.5 || c.chapterNumber == 66;
      expect((c.read, c.bookmark, c.data.lastPageRead), (migrated, migrated, migrated ? 3 : 0), reason: c.name);
    }
  });

  for (final stage in ['写前失败', '写后丢回执', '提交后中断', '核对收尾']) {
    test('OPDS 仅搜索返回的书目 $stage，撤掉原书后重开可读且仅提交一次', () async {
      final id = (await local()).mangaId;
      await workspace.close();
      await open(useLinks: true);
      await workspace.saveRemoteServer(MangaRemoteServerConfig(
        instanceId: 'opds', displayName: '目录', kind: MangaRemoteKind.opds,
        origin: Uri.https('opds.example.org', '/feed'),
      ));
      final candidate = (await workspace.findMigrationCandidates(id, instanceId: 'opds')).single;
      final db = await observeLibrary();
      final session = workspace as MangaMigrationSessionPort;
      final cancel = Completer<void>();
      await session.previewMigration(id, candidate, cancel: cancel.future);
      cancel.complete();
      expect(links.writes, 0);
      await expectLocalOnly(db, id);
      var diff = await session.previewMigration(id, candidate);
      const options = MangaMigrationOptions(keepOriginal: false);
      if (stage == '写前失败') {
        links.rejectStage = true;
        await expectLater(workspace.executeMigration(diff, options), throwsA(isA<MangaRemoteException>()));
        expect(await session.checkMigrationResult(diff), isNull);
        await expectLocalOnly(db, id);
        expect((await workspace.manga(id))!.favorite, isTrue);
        links.rejectStage = false;
        diff = await session.previewMigration(id, candidate);
      }
      links.dropReceipt = stage == '写后丢回执';
      links.rejectPublish = stage == '提交后中断' || stage == '核对收尾';
      if (links.rejectPublish) {
        await expectLater(workspace.executeMigration(diff, options), throwsA(isA<MangaRemoteException>()));
        expect(await db.query('manga_pending_link'), hasLength(1));
        await expectLater(session.checkMigrationResult(diff), throwsA(isA<MangaRemoteException>()));
        links.rejectPublish = false;
      } else {
        await workspace.executeMigration(diff, options);
      }
      if (stage != '提交后中断') expect(await session.checkMigrationResult(diff), isNotNull);
      await workspace.close();
      await open(useLinks: true);
      expect(await db.query('manga_pending_link'), isEmpty);
      final logs = await db.query('manga_migration_log');
      expect(logs, hasLength(1));
      expect(logs.single['snapshot'].toString(), isNot(contains('https://')));
      final target = logs.single['target_id'] as int;
      calls.clear();
      final chapter = (await workspace.chapters(target)).single;
      final reader = await workspace.openChapter(chapter.id);
      expect(calls.first.path, '/results');
      expect(calls.first.queryParameters['query'], isNotEmpty);
      await reader.onClose?.call();
      expect((await workspace.manga(id))!.favorite, isFalse);
    });
  }

  for (final barrier in ['工作区队列', '事务复核', '提交前']) {
    test('确认后在$barrier期间锁定再解锁，未提交的迁移完全撤回且旧预览不可复用', () async {
      final id = (await local()).mangaId;
      await workspace.close();
      await open(useLinks: true);
      final db = await observeLibrary();
      final candidate = (await workspace.findMigrationCandidates(id)).single;
      var generation = 0, checks = 0;
      final entered = Completer<void>();
      var saving = false;
      final diff = await (workspace as MangaMigrationSessionPort).previewMigration(id, candidate, authorized: () {
        if (saving && ++checks == (barrier == '事务复核' ? 2 : 4)) entered.complete();
        return generation == 0;
      });
      final before = await db.rawQuery('PRAGMA data_version');
      Future<Object?>? queued;
      if (barrier == '工作区队列') {
        links.hold = Completer<void>();
        queued = workspace.editRemoteServer('probe');
        await links.entered.future;
      }
      saving = true;
      const options = MangaMigrationOptions(keepOriginal: false);
      final pending = expectLater(workspace.executeMigration(diff, options), stale);
      if (queued == null) await entered.future.timeout(const Duration(seconds: 3));
      generation++;
      links.hold?.complete();
      await queued;
      await pending;
      expect(await db.rawQuery('PRAGMA data_version'), before);
      await expectLocalOnly(db, id);
      await expectLater(workspace.executeMigration(diff, options), stale);
    });
  }

  test('双汉化组重号不猜测配对，也不转写原书的阅读进度', () async {
    final chapter = await local();
    await workspace.setChapter(chapter.id, read: true, bookmark: true);
    duplicateNumber = true;
    final candidate = (await workspace.findMigrationCandidates(chapter.mangaId)).single;
    final diff = await workspace.previewMigration(chapter.mangaId, candidate);
    expect(diff.duplicateNumberCount, isPositive);
    expect((diff.chapterCount, diff.matchedCount, diff.progressCount), (2, 0, 0));
    final result = await workspace.executeMigration(diff, const MangaMigrationOptions());
    final chapters = await workspace.chapters(result.targetId);
    expect(chapters, hasLength(2));
    expect(chapters.every((chapter) => !chapter.read && !chapter.bookmark), isTrue);
  });

  test('迁移日志写入失败时，建书、加章、绑定与原书收藏一起回滚，核对不重提', () async {
    final id = (await local()).mangaId;
    final db = await observeLibrary();
    await db.execute('''CREATE TRIGGER reject_migration BEFORE INSERT ON manga_migration_log
      BEGIN SELECT RAISE(ABORT, 'reject_migration'); END''');
    final candidate = (await workspace.findMigrationCandidates(id)).single;
    final diff = await workspace.previewMigration(id, candidate);
    calls.clear();
    await expectLater(
      workspace.executeMigration(diff, const MangaMigrationOptions(keepOriginal: false)),
      throwsA(anyOf(isA<DatabaseException>(), isA<MangaRemoteException>())),
    );
    expect(await (workspace as MangaMigrationSessionPort).checkMigrationResult(diff), isNull);
    expect(calls, isEmpty);
    expect((await workspace.manga(id))!.favorite, isTrue);
    await expectLocalOnly(db, id);
  });

  test('迁往本地书按实际章节核对，撤销保留迁移后的新书签', () async {
    final target = await local();
    final id = await addBook();
    final chapter = (await workspace.chapters(id)).singleWhere((c) => c.chapterNumber == 1);
    await workspace.setChapter(chapter.id, read: true);
    calls.clear();
    final candidate = (await workspace.findMigrationCandidates(id, instanceId: 'local')).single;
    final preview = await workspace.previewMigration(id, candidate);
    expect((preview.targetId, preview.targetTitle), (target.mangaId, '龍珠'));
    expect((preview.originalChapterCount, preview.matchedCount, preview.unmatchedCount), (2, 1, 1));
    expect(preview.matches.single.targetChapterId, target.id);
    final result = await workspace.executeMigration(preview, const MangaMigrationOptions());
    expect((await workspace.chapters(target.mangaId)).single.read, isTrue);
    await workspace.setChapter(target.id, bookmark: true);
    await workspace.rollbackMigration(result.migrationId);
    final after = (await workspace.chapters(target.mangaId)).single;
    expect((after.read, after.bookmark), (false, true));
    expect(calls, isEmpty);
  });

  test('已有目标预览零写入，更新目标后旧预览失效，未选覆盖时保留笔记和封面', () async {
    final id = (await local()).mangaId;
    final candidate = (await workspace.findMigrationCandidates(id)).single;
    final target = await addBook();
    await workspace.setNotes(id, '原书笔记');
    await workspace.setNotes(target, '目标的笔记');
    await workspace.setCover(id, _png);
    await workspace.setCover(target, File('test/fixtures/manga_native/page.jpg').absolute);
    final saved = (await workspace.manga(target))!;
    metadata = {'title': '实际详情标题'};
    count = 4;
    final db = await observeLibrary();
    final before = await db.rawQuery('PRAGMA data_version');
    final first = await workspace.previewMigration(id, candidate);
    expect((first.targetId, first.targetTitle, first.chapterCount), (target, '实际详情标题', 4));
    expect((first.hasExistingNotes, first.hasExistingCustomCover), (true, true));
    expect((first.hasOriginalNotes, first.hasOriginalCustomCover), (true, true));
    expect(first.coverPath, saved.coverPath);
    expect(await db.rawQuery('PRAGMA data_version'), before);
    expect((await workspace.manga(target))!.title, saved.title);
    expect(await workspace.chapters(target), hasLength(2));
    await workspace.setNotes(target, '新编辑');
    const options = MangaMigrationOptions(notes: false, cover: false);
    await expectLater(workspace.executeMigration(first, options), stale);
    final next = await workspace.previewMigration(id, candidate);
    expect(next.previewSnapshotRevision, isNot(first.previewSnapshotRevision));
    final result = await workspace.executeMigration(next, options);
    expect(result.targetId, target);
    final migrated = (await workspace.manga(target))!;
    expect((migrated.title, migrated.notes, migrated.coverPath), (next.targetTitle, '新编辑', saved.coverPath));
    expect(await workspace.chapters(target), hasLength(4));
  });

  test('撤销仅撤回本次新增且未动过的分类与追踪，保留用户后来改写的笔记和重加的分类', () async {
    final id = (await local()).mangaId;
    final candidate = (await workspace.findMigrationCandidates(id)).single;
    final target = await addBook();
    final retained = await workspace.createCategory('后来重加');
    final unchanged = await workspace.createCategory('迁移新增');
    await workspace.assignCategories({id}, add: {retained, unchanged});
    await workspace.setNotes(id, '待迁入');
    final db = await observeLibrary();
    for (final (book, tracker, library) in [(id, 1, '10'), (id, 2, '20'), (id, 4, '40'), (target, 1, '11')]) {
      await db.insert('manga_track', {'manga_id': book, 'tracker_id': tracker, 'library_id': library});
    }
    final diff = await workspace.previewMigration(id, candidate);
    expect((diff.newCategoryCount, diff.newTrackerCount, diff.retainedTrackerCount), (2, 2, 1));
    final result = await workspace.executeMigration(diff, const MangaMigrationOptions());
    final migrated = (await workspace.manga(target))!;
    expect(migrated.categoryIds, {retained, unchanged});
    expect(migrated.notes, '待迁入');
    expect(migrated.tracks.map((t) => t.data.libraryId), unorderedEquals([11, 20, 40]));
    await workspace.setNotes(target, '迁移后改写');
    await workspace.assignCategories({target}, remove: {retained});
    await workspace.assignCategories({target}, add: {retained});
    await db.update('manga_track', {'score': 9}, where: 'manga_id=? AND tracker_id=2', whereArgs: [target]);
    await workspace.close();
    await open();
    expect(await workspace.rollbackMigration(result.migrationId), 1);
    final kept = (await workspace.manga(target))!;
    expect(kept.notes, '迁移后改写');
    expect(kept.categoryIds, {retained});
    expect(kept.tracks.map((t) => t.data.libraryId), unorderedEquals([11, 20]));
    expect(kept.tracks.singleWhere((t) => t.trackerId == 2).data.score, 9);
  });

  test('候选按相似度排名，低置信只提示，过期预览拒绝，迁移并撤回进度、收藏、分类、笔记和封面', () async {
    final chapter = await local();
    final id = chapter.mangaId;
    await komga('books');
    final category = await workspace.createCategory('星空');
    await workspace.assignCategories({id}, add: {category});
    await workspace.setNotes(id, '读到这里');
    await workspace.setCover(id, _png);
    await workspace.setChapter(chapter.id, bookmark: true);
    final session = await workspace.openChapter(chapter.id);
    expect(
      await workspace.commitReadingProgress(
        MangaReaderProgressCommit(
          chapterId: chapter.id,
          anchor: MangaChapterAnchor(
            pageIndex: 1,
            x: 0,
            y: 0,
            half: PageHalf.right,
            revision: session.revision,
            sequence: 1,
          ),
          readAt: 30000,
          readDuration: 500,
          completed: true,
          incognito: false,
        ),
      ),
      MangaWriteOutcome.applied,
    );
    final candidates = await workspace.findMigrationCandidates(id);
    expect(candidates.map((c) => c.confidence), [MangaMigrationConfidence.high, MangaMigrationConfidence.low]);
    final warning = await workspace.previewMigration(id, candidates.last);
    expect(warning.lowConfidenceWarning, isTrue);
    expect(candidates.last.item.title, '极地星图');
    expect(warning.verifiedTitle, '修订星图');
    expect(warning.coverUrl, 'https://books.example.org/api/v1/series/k/thumbnail');
    expect(warning.targetId, 0);
    final outdated = await workspace.previewMigration(id, candidates.first);
    await workspace.setNotes(id, '新笔记');
    const options = MangaMigrationOptions(keepOriginal: false);
    await expectLater(workspace.executeMigration(outdated, options), stale);
    expect((await workspace.manga(id))!.favorite, isTrue);
    final diff = await workspace.previewMigration(id, candidates.first);
    expect(diff.confidence, MangaMigrationConfidence.high);
    expect((diff.titleSimilarity, diff.chapterCountDelta, diff.originalLatest, diff.targetLatest), (1, 1, 1, 2));
    expect(diff.matches.single.number, 1);
    expect((diff.progressCount, diff.newCategoryCount, diff.duplicateNumberCount), (1, 1, 0));
    expect((diff.hasExistingNotes, diff.hasExistingCustomCover), (false, false));
    expect(diff.reasons, isNotEmpty);
    final result = await workspace.executeMigration(diff, options);
    await expectLater(workspace.executeMigration(diff, options), stale);
    final receipt = await (workspace as MangaMigrationSessionPort).checkMigrationResult(diff);
    expect((receipt?.migrationId, receipt?.targetId), (result.migrationId, result.targetId));
    expect((await workspace.migrationHistory()).single.migrationId, result.migrationId);
    final target = (await workspace.manga(result.targetId))!;
    expect((target.favorite, target.notes, target.customCover), (true, '新笔记', true));
    expect(target.categoryIds, {category});
    expect((await workspace.manga(id))!.favorite, isFalse);
    Future<(bool, bool, int)> state(int id) async {
      final entry = (await workspace.chapters(id)).singleWhere((c) => c.chapterNumber == 1);
      return (entry.read, entry.bookmark, entry.data.lastPageRead);
    }

    expect(await state(target.id), (true, true, 1));
    await workspace.close();
    await open();
    await workspace.rollbackMigration(result.migrationId);
    final restored = (await workspace.manga(id))!;
    expect((restored.favorite, restored.notes, restored.customCover), (true, '新笔记', true));
    expect(restored.categoryIds, {category});
    expect(await state(id), (true, true, 1));
    expect(await state(target.id), (false, false, 0));
    final reverted = (await workspace.manga(target.id))!;
    expect((reverted.favorite, reverted.notes, reverted.customCover), (false, '', false));
    expect(reverted.categoryIds, isEmpty);
    await expectLater(workspace.rollbackMigration(result.migrationId), throwsStateError);
  });

  test('按最近间隔中位数预测，极端间隔限幅，终态和仅拉一次没有预测', () {
    final now = DateTime.utc(2026, 12, 1);
    const day = Duration.millisecondsPerDay;
    final ms = now.millisecondsSinceEpoch;
    int next(
      List<int> offsets, {
      MangaStatus status = MangaStatus.ongoing,
      UpdateStrategy strategy = UpdateStrategy.alwaysUpdate,
    }) => computeSmartNextUpdate(
      [for (final offset in offsets) ms - offset],
      status: status,
      strategy: strategy,
      now: now,
    );
    expect(next([14 * day, 0, 7 * day, 160 * day]), ms + 7 * day);
    expect(next([0, 100]), 0);
    expect(next([0, 150 * day]), ms + 90 * day);
    expect(next([0]), 0);
    expect(next([0, day], strategy: UpdateStrategy.onlyFetchOnce), 0);
    for (final status in [MangaStatus.completed, MangaStatus.cancelled, MangaStatus.dropped]) {
      expect(next([0, day], status: status), 0);
    }
  });

  test('上海零点日界、到期跳过、手动更新与取消、分类排除、自动更新限制和意外空章保留', () async {
    final id = await addBook();
    final book = (await workspace.manga(id))!;
    expect(book.data.nextUpdate, predicted.millisecondsSinceEpoch);
    final entry = (await workspace.upcomingCalendar()).single;
    expect(entry.nextUpdate, predicted);
    expect(entry.intervalDays, 7);
    final activity = workspace as MangaActivityWorkspacePort;
    final summaries = await activity.upcomingDaySummaries();
    expect(summaries.singleWhere((s) => s.count > 0).day, entry.day);
    expect((await activity.upcomingBooksForDay(entry.day)).items.single.mangaId, id);
    expect(predicted.hour, 16);
    expect(formatCampusDate(entry.day), formatCampusDate(campusInstant(predicted)));
    expect(await workspace.upcomingCalendar(days: 1), isEmpty);
    final before = calls.length;
    expect((await workspace.overview()).lastCheckedAt, 0);
    expect((await workspace.updateDueLibrary()).skipped, 1);
    expect((await workspace.overview()).lastCheckedAt, isPositive);
    expect((await workspace.updateLibrary(cancel: Future<void>.value())).cancelled, isTrue);
    policy.denied = NetworkService.mangaAuto;
    await expectLater(workspace.updateDueLibrary(), blocked);
    await expectLater(workspace.refreshRemoteManga(id, automatic: true), blocked);
    await workspace.saveUpdatePreferences(const MangaUpdatePreferences(skipUnread: true));
    expect((await workspace.updateLibrary()).skipped, 1);
    await workspace.saveUpdatePreferences(const MangaUpdatePreferences(excludedCategoryIds: {0}));
    expect((await workspace.updateLibrary()).skipped, 1);
    expect(calls, hasLength(before));
    await workspace.saveUpdatePreferences(const MangaUpdatePreferences());
    final chapter = (await workspace.chapters(id)).first;
    await workspace.setChapter(chapter.id, read: true, bookmark: true);
    final progress = <MangaLibraryUpdateProgress>[];
    count = 1;
    expect((await workspace.updateLibrary(onProgress: progress.add)).updated, 1);
    expect((progress.last.completed, progress.last.total), (1, 1));
    count = 0;
    expect((await workspace.updateLibrary()).failed, 1);
    code = 503;
    expect((await workspace.updateLibrary()).failed, 1);
    final rows = await workspace.chapters(id);
    expect(rows, hasLength(2));
    final saved = rows.singleWhere((c) => c.id == chapter.id);
    expect((saved.read, saved.bookmark), (true, true));
    expect((await workspace.manga(id))!.favorite, isTrue);
    code = 200;
    count = 2;
    status = 'completed';
    expect((await workspace.updateLibrary()).updated, 1);
    expect((await workspace.updateLibrary()).skipped, 1);
    expect(await workspace.upcomingCalendar(), isEmpty);
  });

  test('分级下调中止在途图片和未完成章节，迟到的图片不能发布', () async {
    final id = await addBook();
    final chapter = (await workspace.chapters(id)).first.id;
    final entered = Completer<void>();
    final release = Completer<void>();
    onRequest = (url) async {
      if (url.path.endsWith('.png')) {
        if (!entered.isCompleted) entered.complete();
        await release.future;
      }
    };
    await workspace.enqueueDownloads([chapter]);
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      await workspace
          .saveUpdatePreferences(const MangaUpdatePreferences(maxContentRating: ContentRating.everyone))
          .timeout(const Duration(seconds: 5));
    } finally {
      release.complete();
    }
    expect((await workspace.downloads()).single.status, MangaDownloadStatus.cancelled);
    expect(await workspace.offlineChapterIds(id), isEmpty);
    await expectLater(workspace.browseSource(jsId), blocked);
  });

  test('脚本章节在线解码、CBZ 发布，停用图源并重开后只读离线章', () async {
    policy.mode = NetworkMode.local;
    final manga = await addBook();
    final chapter = (await workspace.chapters(manga)).first.id;
    final online = await workspace.openChapter(chapter);
    expect(online.pages, hasLength(2));
    Future<int> read() async {
      final handle = await workspace.openReaderPage(chapter, 0, mangaLocalRequest(MangaPurpose.read));
      try {
        return handle.probe.width;
      } finally {
        await handle.close();
      }
    }

    final width = await read();
    expect(width, greaterThan(0));
    await online.onClose!();
    await workspace.enqueueDownloads([chapter]);
    final tasks = await workspace
        .watchDownloads()
        .firstWhere(
          (items) =>
              items.singleOrNull?.status == MangaDownloadStatus.published ||
              items.singleOrNull?.status == MangaDownloadStatus.failed,
        )
        .timeout(const Duration(seconds: 10));
    expect(tasks.single.status, MangaDownloadStatus.published, reason: tasks.single.error);
    expect(await File(p.join(root.path, 'offline', '$chapter.cbz')).exists(), isTrue);
    await workspace.setPluginEnabled(feed.manifest.id, false);
    await workspace.close();
    calls.clear();
    await open();
    final offline = await workspace.openChapter(chapter);
    expect(offline.revision, online.revision);
    expect(await read(), width);
    await offline.onClose!();
    expect(calls, isEmpty);
  });
}
