// 只替换网络传输和系统凭据库。SQLite、章节队列、原生 CBZ 与阅读器均走实际实现。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_widget.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_local_metadata.dart';
import 'package:superxd/local/manga_offline_store.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

const _native = MangaNativeBridge();
const _wait = Duration(seconds: 10);
const _secret = 'synthetic-komga-key';
const _host = 'shelf.example.org';
final _png = File('test/fixtures/manga_native/page.png').readAsBytesSync();
final _jpg = File('test/fixtures/manga_native/page.jpg').readAsBytesSync();

final class _UnconfirmedStorage extends Fake implements MangaExternalStoragePort {
  _UnconfirmedStorage(this.failure, {this.failRollback = false, this.release});
  final Exception failure;
  final bool failRollback;
  final Completer<void>? release;
  final entered = Completer<void>();
  final publishedPaths = <String>{};
  int writes = 0;
  int removals = 0;
  int size = 0;

  @override
  Future<MangaStorageLocation> currentLocation() async =>
      const MangaStorageLocation(mode: MangaStorageMode.external, bindingId: 'test');

  @override
  Future<bool> exists(List<String> relativePath) async => publishedPaths.contains(relativePath.join('/'));

  @override
  Future<void> writeFile(List<String> relativePath, File sourceFile) async {
    writes++;
    publishedPaths.add(relativePath.join('/'));
    size = await sourceFile.length();
    if (!entered.isCompleted) entered.complete();
    await release?.future.timeout(_wait);
    if (failure is! FormatException && !failRollback) throw failure;
  }

  // 写入本身已返回成功，随后读取已发布文件的元数据却失败。
  @override
  Future<List<MangaExternalEntry>> listEntries(List<String> relativeDir, {int maxDepth = 3}) async {
    if (!failRollback) throw failure;
    const name = '第1话.cbz';
    return [MangaExternalEntry(relativePath: [...relativeDir, name], name: name, isDirectory: false, size: size)];
  }

  @override
  Future<void> deleteEntry(List<String> relativePath) async {
    removals++;
    throw failure;
  }
}

MangaRequest _read({bool incognito = false, bool forceRefresh = false, int authorization = 1}) => MangaRequest(
  requestId: 'read',
  sessionGeneration: 1,
  authorizationGeneration: authorization,
  userInitiated: true,
  purpose: MangaPurpose.read,
  incognito: incognito,
  forceRefresh: forceRefresh,
  timeout: _wait,
  cancel: Completer<void>().future,
);

http.Response _json(Object value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), 200, headers: {'content-type': 'application/json'});

http.Response _image(int number) => number == 1
    ? http.Response.bytes(_png, 200, headers: {'content-type': 'image/png'})
    : http.Response.bytes(_jpg, 200, headers: {'content-type': 'image/jpeg'});

final class _Komga {
  int books = 1;
  int pages = 2;
  bool disconnected = false;
  int requests = 0;
  String secret = _secret;
  final requestedPages = <int>[];
  Future<http.Response> Function(http.Request request, int number)? onImage;

  Future<http.Response> send(http.Request request) async {
    requests++;
    if (disconnected) throw const SocketException('模拟断网');
    if (request.headers['X-API-Key'] != secret) return http.Response('', 401);
    return switch (request.url.pathSegments) {
      ['api', 'v1', 'series'] => _json({
        'content': [
          {'id': 's1', 'name': '星海'},
        ],
        'last': true,
      }),
      ['api', 'v1', 'series', 's1', 'books'] => _json({
        'content': [
          for (var i = 1; i <= books; i++)
            {
              'id': 'b$i',
              'name': '第$i话',
              'number': i,
              'media': {'pagesCount': pages},
            },
        ],
        'last': true,
      }),
      ['api', 'v1', 'books', _, 'pages'] => _json([
        for (var i = 1; i <= pages; i++) {'number': i},
      ]),
      ['api', 'v1', 'books', _, 'pages', final number] => _page(request, int.parse(number)),
      _ => throw StateError('意外的测试请求'),
    };
  }

  Future<http.Response> _page(http.Request request, int number) async {
    requestedPages.add(number);
    return await onImage?.call(request, number) ?? _image(number);
  }
}

void _expectPublic(String text) {
  for (final fragment in [_host, _secret, 'https://', 'X-API-Key']) {
    expect(text.contains(fragment), isFalse, reason: '不得持久化服务地址或密钥');
  }
}

Future<List<File>> _files(Directory dir) async {
  if (!await dir.exists()) return [];
  return dir.list(recursive: true, followLinks: false).where((e) => e is File).cast<File>().toList();
}

Uint8List _sameLengthJpeg() {
  // 插入合法的 JPEG 注释段，生成与已知 WebP 提示图等长的合成页面。
  final size = 35264 - _jpg.length - 2;
  final image = Uint8List.fromList([
    ..._jpg.take(2), 255, 254, size >> 8, size & 255, ...Uint8List(size - 2), ..._jpg.skip(2),
  ]);
  return image;
}

void _checkSyntheticPage(int length, String digest) {
  if (digest == sha256.convert(_sameLengthJpeg()).toString()) {
    checkMangaImageDigest(length, 'b39b317830a84c66321467c184b967d39907815255bb6282730c3d7cc3aee2d4');
  }
}

void main() {
  late Directory root;
  late Directory base;
  late Directory offline;
  late Directory staging;
  late Directory pages;
  late MemoryMangaRemoteVault vault;
  late _Komga remote;
  late MangaWorkspacePort workspace;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-queue-');
    addTearDown(() => root.delete(recursive: true));
    base = Directory(p.join(root.path, 'manga'));
    offline = Directory(p.join(base.path, 'offline'));
    staging = Directory(p.join(base.path, 'staging'));
    pages = Directory(p.join(base.path, 'cache', 'pages'));
    vault = MemoryMangaRemoteVault();
    remote = _Komga();
  });

  for (final old in [1, 2]) {
    test('v$old 原位升级，保留分类与旧偏好，重放不重复建表', () async {
      final db = MangaDatabase(p.join(root.path, 'manga.db'));
      addTearDown(db.close);
      await db.open();
      final id = await db.createCategory('归档');
      const tables = [
        'download_task',
        'offline_chapter',
        'remote_binding',
        'remote_source',
        'manga_download_pref',
      ];
      if (old == 2) {
        await db.saveReaderPreferences(const MangaReaderPreferences(incognito: true));
      } else {
        for (final table in ['manga_reader_pref', 'manga_book_reader_pref', 'chapter_anchor']) {
          await db.raw.execute('DROP TABLE $table');
        }
      }
      for (final table in tables) {
        await db.raw.execute('DROP TABLE $table');
      }

      Future<void> upgrade(int from) async {
        await db.raw.setVersion(from);
        await db.close();
        await db.open(mustExist: true);
        expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
        expect((await db.categories()).singleWhere((c) => c.id == id).name, '归档');
        expect((await db.readerPreferences()).incognito, old == 2);
        for (final table in tables) {
          expect(await db.raw.query(table), isEmpty);
        }
      }

      await upgrade(old);
      // 已有部分 v3 对象时仍应能从 v2 升级。
      await db.raw.execute('DROP TABLE download_task');
      await upgrade(2);
    });
  }

  Future<void> open({
    DateTime Function()? now,
    MangaExternalStoragePort? externalStorage,
    Future<bool> Function()? wifiConnected,
    Future<http.Response> Function(http.Request)? handler,
    Future<void> Function(MangaWidgetSnapshot)? onWidgetChanged,
  }) async {
    workspace = await openMangaGatewayWorkspace(
      base,
      network: const OnlineNetworkPolicy(),
      client: MockClient(handler ?? remote.send),
      vault: vault,
      externalStorage: externalStorage,
      onWidgetChanged: onWidgetChanged,
      now: now,
      wifiConnected: wifiConnected,
    );
    addTearDown(workspace.close);
  }

  Future<void> save({String instance = 'sample', String host = _host}) => workspace.saveRemoteServer(
    MangaRemoteServerConfig(
      instanceId: instance,
      kind: MangaRemoteKind.komga,
      displayName: '样本书库 $instance',
      origin: Uri.https(host),
      authKind: MangaRemoteAuthKind.apiKey,
      secret: remote.secret,
      consentVersion: 1,
    ),
  );

  Future<List<MangaChapterRecord>> seed({String instance = 'sample', String host = _host}) async {
    await save(instance: instance, host: host);
    final catalog = await workspace.browseRemote(instance);
    final id = await workspace.syncRemoteManga(instance, catalog.items.single);
    final chapters = await workspace.chapters(id);
    expect(chapters, hasLength(remote.books));
    return chapters;
  }

  // 在两次工作区会话之间注入旧版记录或写入故障，启动仍走正式对账。
  Future<void> reopenWith(Future<void> Function(MangaDatabase) change, {MangaExternalStoragePort? externalStorage}) async {
    await workspace.close();
    final db = MangaDatabase(p.join(base.path, 'manga.db'));
    await db.open(mustExist: true);
    try {
      await change(db);
    } finally {
      await db.close();
    }
    await open(externalStorage: externalStorage);
  }

  MangaDownloadTask storedTask(
    MangaChapterRecord chapter,
    int position, {
    String instance = 'sample',
    MangaDownloadStatus status = MangaDownloadStatus.failed,
    String? error,
  }) => MangaDownloadTask(
    chapterId: chapter.id,
    mangaId: chapter.mangaId,
    instanceId: instance,
    title: '星海',
    chapterName: chapter.name,
    position: position,
    status: status,
    error: error,
    updatedAt: DateTime.utc(2026),
  );

  // 先订阅再发起，跟随真实进度而非用延时猜测写盘时间。
  Future<void> run(
    List<int> ids, {
    MangaDownloadStatus target = MangaDownloadStatus.published,
    Future<void> Function()? action,
  }) async {
    final done = Completer<void>();
    final subscription = workspace.watchDownloads().listen((tasks) {
      final finished = tasks.where((t) => t.status == target).map((t) => t.chapterId).toSet();
      if (finished.containsAll(ids) && !done.isCompleted) done.complete();
    });
    try {
      await (action?.call() ?? workspace.enqueueDownloads(ids));
      await done.future.timeout(
        _wait,
        onTimeout: () async {
          final states = (await workspace.downloads()).map((t) => (t.chapterId, t.status, t.error));
          fail('等待 $target 超时，当前 $states');
        },
      );
    } finally {
      await subscription.cancel();
    }
  }

  Future<void> readPage(int chapter, int page, {bool incognito = false, bool forceRefresh = false}) async {
    final request = _read(incognito: incognito, forceRefresh: forceRefresh);
    final handle = await workspace.openReaderPage(chapter, page, request);
    try {
      const spec = MangaReaderTileSpec(source: (x: 0, y: 0, width: 1, height: 1));
      final tile = await handle.decodeTile(spec, request);
      expect(tile.pixels, hasLength(4));
    } finally {
      await handle.close();
    }
  }

  test('仅限已下载时，发布与删除离线章节同步更新桌面卡，清空任务记录不改变续读位置', () async {
    final cards = <MangaWidgetSnapshot>[];
    await open(onWidgetChanged: (card) async => cards.add(card));
    final chapter = (await seed()).single;
    final session = await workspace.openChapter(chapter.id);
    await workspace.commitReadingProgress(MangaReaderProgressCommit(
      chapterId: chapter.id,
      anchor: MangaChapterAnchor(pageIndex: 1, revision: session.revision, sequence: 1),
      readAt: 12000, readDuration: 500,
    ));
    await session.onClose!();
    await workspace.savePreferences(const MangaLibraryPreferences(downloadedOnly: true));
    expect(cards.last.hasReading, isFalse);
    cards.clear();
    await run([chapter.id]);
    expect(cards.single.pageLabel, '第 2 页');
    await workspace.clearFinishedDownloads();
    expect(cards.single.hasReading, isTrue);
    await workspace.deleteOfflineChapter(chapter.id);
    expect(cards.last.hasReading, isFalse);
    expect(cards.last.emptyHint, '暂无可读的离线章节');
  });

  test('并发单章与批次只回执各自新增的章节，清空终态后仍按离线索引去重', () async {
    await open();
    remote.books = 2;
    final ids = (await seed()).map((chapter) => chapter.id).toList();
    final queue = workspace as MangaDownloadReceiptPort;
    final receipts = <Set<int>>[];
    await run(ids, action: () async {
      await Future.wait([
        queue.enqueueDownloads([ids.first], onAdded: receipts.add),
        queue.enqueueDownloads(ids, onAdded: receipts.add),
        queue.enqueueDownloads(ids, onAdded: receipts.add),
      ]);
    });
    expect(receipts, [{ids.first}, {ids.last}, <int>{}]);
    await workspace.clearFinishedDownloads();
    await queue.enqueueDownloads(ids, onAdded: receipts.add);
    expect(receipts, [{ids.first}, {ids.last}, <int>{}, <int>{}]);
    expect(await workspace.downloads(), isEmpty);
  });

  test('离线清理按书号分页，清空已结束、移出书架和撤销图源后仍列出实际副本', () async {
    await open();
    remote.books = 2;
    final first = await seed(instance: 'first');
    remote.books = 1;
    final second = (await seed(instance: 'second')).single;
    final mangaId = first.first.mangaId;
    expect(await workspace.offlineBooks(), isEmpty);
    await run([for (final chapter in first) chapter.id, second.id]);
    await workspace.clearFinishedDownloads();
    await workspace.setFavorite({mangaId}, false);
    await workspace.removeRemoteServer('first');
    expect(await workspace.downloads(), isEmpty);
    final page = await workspace.offlineBooks(limit: 1);
    expect(page, [(mangaId: mangaId, title: '星海', chapters: 2)]);
    await workspace.deleteOfflineManga(mangaId);
    final next = await workspace.offlineBooks(afterMangaId: page.last.mangaId, limit: 1);
    expect(next, [(mangaId: second.mangaId, title: '星海', chapters: 1)]);
    expect(await workspace.offlineBooks(afterMangaId: next.last.mangaId), isEmpty);
    expect(await workspace.offlineBooks(), next);
  });

  test('清空终态任务后读后删除仍广播本批移除的索引，普通快照不重放', () async {
    var clock = DateTime.utc(2026, 12, 19, 23, 30);
    await open(now: () => clock);
    remote.books = 2;
    final chapters = await seed();
    final chapter = chapters.first;
    final ids = chapters.map((item) => item.id).toList();
    await run(ids);
    await workspace.clearFinishedDownloads();
    await workspace.saveModuleSettings(const MangaModuleSettings(deleteReadDelayHours: 1));
    await workspace.saveDownloadPreferences(const MangaDownloadPreferences(deleteAfterRead: true));
    Future<void> finish(int id) async {
      final session = await workspace.openChapter(id);
      final commit = MangaReaderProgressCommit(
        chapterId: id,
        anchor: MangaChapterAnchor(pageIndex: 1, revision: session.revision, sequence: 1),
        completed: true,
        readAt: clock.millisecondsSinceEpoch,
        readDuration: 1234,
      );
      expect(await workspace.commitReadingProgress(commit), MangaWriteOutcome.applied);
      await session.onClose!();
    }
    await finish(chapter.id);
    expect(await workspace.offlineChapterIds(chapter.mangaId), ids.toSet());
    final notice = workspace.watchDownloads().firstWhere((tasks) => tasks is MangaDownloadSnapshot);
    // 直接推进队列时钟。第二章释放租约时触发与定时器共用的到期清理。
    clock = clock.add(const Duration(hours: 1));
    await finish(ids.last);
    final removed = await notice.timeout(_wait) as MangaDownloadSnapshot;
    expect(removed, isEmpty);
    expect(removed.removedByBook, {chapter.mangaId: {chapter.id}});
    expect(await workspace.offlineChapterIds(chapter.mangaId), {ids.last});
    expect(await workspace.watchDownloads().first, isNot(isA<MangaDownloadSnapshot>()));
  });

  test('仅限已下载时邻章预取和离线文件缺失都不允许回退到服务器', () async {
    await open();
    remote.books = 2;
    final chapters = await seed();
    final id = chapters.last.id;
    await run([id]);
    await workspace.savePreferences(const MangaLibraryPreferences(downloadedOnly: true));
    final before = remote.requests;
    final book = await workspace.manga(chapters.first.mangaId);
    expect(book!.resume!.chapterId, id);
    final session = await workspace.openChapter(id);
    expect((session.previous, session.next), (null, null));
    await session.onClose!();
    await expectLater(workspace.openChapter(chapters.first.id, prefetch: true), throwsA(isA<MangaException>()));
    await (await _files(offline)).single.delete();
    await expectLater(workspace.openChapter(id), throwsA(isA<MangaException>()));
    expect(remote.requests, before);
  });

  test('发布的 CBZ 原生可读，章节原序、元数据脱敏，重开后断网仍能解码与导出', () async {
    await open();
    final chapter = (await seed()).single;
    final id = chapter.id;
    final preferences = await workspace.downloadPreferences();
    expect((preferences.quotaBytes, preferences.saveAsCbz, preferences.deleteAfterRead), (2 << 30, true, false));

    await run([id, id]);
    expect(remote.requestedPages, [1, 2]);
    final task = (await workspace.downloads()).single;
    expect((task.chapterId, task.completedPages, task.totalPages), (id, 2, 2));
    expect(await workspace.offlineChapterIds(chapter.mangaId), {id});
    expect(await _files(staging), isEmpty);
    final cbz = (await _files(offline)).single;
    expect(p.extension(cbz.path), '.cbz');
    final entries = _native.listFile(cbz.path);
    final metadata = entries.singleWhere((e) => e.name == 'ComicInfo.xml');
    final text = utf8.decode(_native.extractEntryToMemory(cbz.path, metadata.index));
    _expectPublic(text);
    expect(MangaLocalMetadata.comicInfo(utf8.encode(text)).title, isNull);
    expect(text, contains('<PageCount>2</PageCount>'));
    expect(text, isNot(contains('<Web>')));
    final images = entries.where((e) => e != metadata);
    expect(images.map((e) => p.extension(e.name)), ['.png', '.jpg']);
    expect(_native.extractEntryToMemory(cbz.path, images.first.index), _png);
    expect(_native.extractEntryToMemory(cbz.path, images.last.index), _jpg);

    await workspace.clearFinishedDownloads();
    expect(await workspace.downloads(), isEmpty);
    await workspace.close();
    remote.disconnected = true;
    final before = remote.requests;
    await open();
    final session = await workspace.openChapter(id);
    expect(session.pages, hasLength(2));
    await readPage(id, 0);
    await readPage(id, 1);
    final copy = await workspace.stageReaderPageForExport(id, 1);
    expect(await copy.readAsBytes(), _jpg);
    await copy.delete();
    expect(remote.requests, before);
    await session.onClose!();
    await workspace.deleteOfflineChapter(id);
    expect(await workspace.offlineChapterIds(chapter.mangaId), isEmpty);
    expect(await _files(offline), isEmpty);
  });

  test('关闭 CBZ 时只发布私有图片目录，整本删除保留书架记录', () async {
    await open();
    remote.books = 2;
    final chapters = await seed();
    final manga = chapters.first.mangaId;
    await workspace.saveDownloadPreferences(const MangaDownloadPreferences(saveAsCbz: false));
    await run(chapters.map((c) => c.id).toList());
    expect((await _files(offline)).any((file) => file.path.endsWith('.cbz')), isFalse);
    remote.disconnected = true;
    final session = await workspace.openChapter(chapters.last.id);
    expect(session.pages, hasLength(2));
    await readPage(chapters.last.id, 1);
    await expectLater(workspace.deleteOfflineManga(manga), throwsA(isA<MangaRemoteException>()));
    expect(await workspace.offlineChapterIds(manga), chapters.map((c) => c.id).toSet());
    await session.onClose!();
    await workspace.deleteOfflineManga(manga);
    expect(await workspace.offlineChapterIds(manga), isEmpty);
    expect(await _files(offline), isEmpty);
    expect(await workspace.chapters(manga), hasLength(2));
  });

  for (final cbz in [true, false]) {
    test('在线切换到离线${cbz ? '归档' : '图片目录'}保留长图原图锚点，单页租约阻止删除', () async {
      await open();
      final chapter = (await seed()).single;
      final online = await workspace.openChapter(chapter.id);
      final commit = MangaReaderProgressCommit(
        chapterId: chapter.id,
        anchor: MangaChapterAnchor(pageIndex: 1, revision: online.revision, sequence: 1, y: .625),
        readAt: 12000,
        readDuration: 1000,
      );
      expect(await workspace.commitReadingProgress(commit), MangaWriteOutcome.applied);
      await online.onClose!();
      await workspace.saveDownloadPreferences(MangaDownloadPreferences(saveAsCbz: cbz));
      await run([chapter.id]);
      await workspace.close();
      remote.disconnected = true;
      await open();
      final local = await workspace.openChapter(chapter.id);
      expect(local.anchor?.y, .625);
      await local.onClose!();
      final handle = await workspace.openReaderPage(chapter.id, 1, _read());
      await expectLater(workspace.deleteOfflineChapter(chapter.id), throwsA(isA<MangaRemoteException>()));
      await handle.close();
      await workspace.deleteOfflineChapter(chapter.id);
      expect(await _files(offline), isEmpty);
    });
  }

  test('预检后下载不改书架合并结果，恢复保留最新队列设置与发布记录', () async {
    await open();
    final chapter = (await seed()).single;
    final backup = await workspace.exportBackup(const MangaExportOptions());
    final plan = await workspace.inspectBackup(backup);
    await workspace.saveModuleSettings(const MangaModuleSettings(downloadConcurrency: 3));
    await run([chapter.id]);
    await workspace.restoreBackup(plan);
    await workspace.close();
    remote.disconnected = true;
    await open();
    expect((await workspace.moduleSettings()).downloadConcurrency, 3);
    expect(await workspace.offlineChapterIds(chapter.mangaId), {chapter.id});
    await readPage(chapter.id, 0);
  });

  test('缓存目录异常时仍能访问本机书架，清除同时删除凭据和私有目录', () async {
    await open();
    final chapter = (await seed()).single;
    await workspace.close();
    await pages.delete(recursive: true);
    await File(pages.path).writeAsString('损坏的目录');
    await open();
    expect((await workspace.manga(chapter.mangaId))?.id, chapter.mangaId);
    await expectLater(() async => workspace.downloads(), throwsA(isA<FileSystemException>()));
    expect(await vault.list(), isNotEmpty);
    await workspace.clearData();
    expect(await vault.list(), isEmpty);
    expect(await base.exists(), isFalse);
  });

  test('重复同步保留书签，SQLite 与解压后的备份不含私服地址或密钥，恢复保留离线章', () async {
    await open();
    final chapter = (await seed()).single;
    await workspace.setChapter(chapter.id, bookmark: true);
    await workspace.refreshRemoteManga(chapter.mangaId);
    final refreshed = (await workspace.chapters(chapter.mangaId)).single;
    expect((refreshed.id, refreshed.bookmark), (chapter.id, true));
    await run([chapter.id]);
    final backup = await workspace.exportBackup(const MangaExportOptions());
    final raw = latin1.decode(gzip.decode(await backup.readAsBytes()));
    _expectPublic(raw);
    expect(raw, isNot(contains('offline_chapter')));
    expect(raw, isNot(contains('sample')));
    expect(raw, isNot(contains('.cbz')));
    final plan = await workspace.inspectBackup(backup);
    try {
      await workspace.restoreBackup(plan);
    } finally {
      await workspace.discardBackup(plan);
    }
    expect(await workspace.offlineChapterIds(chapter.mangaId), {chapter.id});
    expect(await workspace.remoteServers(), hasLength(1));
    await workspace.close();
    _expectPublic(latin1.decode(await File(p.join(base.path, 'manga.db')).readAsBytes()));
  });

  test('新错误码与旧库固定文案还原相同原因，改序保留实例，重试清除原因', () {
    final task = MangaDownloadTask(
      chapterId: 1, mangaId: 2, instanceId: 'shelf-1', title: '星海', chapterName: '第一话', updatedAt: DateTime.utc(2026),
    );
    expect(task.failureReason, isNull);
    const cases = [
      (MangaErrorCode.unauthorized, MangaDownloadFailureReason.unauthorized, '请更新图源认证信息后重试'),
      (MangaErrorCode.challengeRequired, MangaDownloadFailureReason.challengeRequired, '图源要求验证'),
      (MangaErrorCode.noSpace, MangaDownloadFailureReason.noSpace, '离线空间不足，请清理或调高配额'),
      (MangaErrorCode.rateLimited, MangaDownloadFailureReason.rateLimited, '图源限流，请稍后重试'),
      (MangaErrorCode.timeout, MangaDownloadFailureReason.timeout, '下载超时'),
      (MangaErrorCode.restricted, MangaDownloadFailureReason.restricted, '图源访问受限'),
      (MangaErrorCode.corrupt, MangaDownloadFailureReason.corrupt, '下载内容不完整或格式异常'),
      (MangaErrorCode.externalStorageUnavailable, MangaDownloadFailureReason.externalStorageUnavailable, '外部存储目录不可用，请检查授权'),
      (MangaErrorCode.conflict, MangaDownloadFailureReason.conflict, '外部目录已有同名章节'),
      (MangaErrorCode.network, MangaDownloadFailureReason.network, '网络连接失败，请检查网络后重试'),
    ];
    for (final (code, reason, message) in cases) {
      final status = code == MangaErrorCode.unauthorized ? MangaDownloadStatus.authRequired : MangaDownloadStatus.failed;
      final current = task.copyWith(status: status, failureReason: MangaDownloadFailureReason.fromCode(code));
      final legacy = task.copyWith(status: status, error: message);
      for (final sample in [current, legacy]) {
        final moved = sample.copyWith(position: 3);
        expect((moved.failureReason, moved.error, moved.instanceId), (reason, message, 'shelf-1'));
        final retried = moved.copyWith(status: MangaDownloadStatus.queued, clearError: true);
        expect((retried.failureReason, retried.error), (null, null));
      }
    }
    final unknown = task.copyWith(status: MangaDownloadStatus.failed, error: '旧版未知错误');
    expect(unknown.failureReason, MangaDownloadFailureReason.other);
    expect(unknown.canBatchRetry, isFalse);
  });

  test('从旧库恢复后只批量重试普通失败，一次清空对应错误，跳过验证、登录、冷却、授权与存储异常', () async {
    await open();
    final retry = [
      MangaDownloadFailureReason.timeout.message,
      MangaDownloadFailureReason.corrupt.message,
      MangaDownloadFailureReason.network.message,
    ];
    final skip = [
      MangaDownloadFailureReason.other.message,
      MangaDownloadFailureReason.unauthorized.message,
      MangaDownloadFailureReason.challengeRequired.message,
      MangaDownloadFailureReason.noSpace.message,
      MangaDownloadFailureReason.externalStorageUnavailable.message,
      MangaDownloadFailureReason.conflict.message,
      MangaDownloadFailureReason.writeUnknown.message,
      MangaDownloadFailureReason.rateLimited.message,
      MangaDownloadFailureReason.restricted.message,
      '图源限流，请在2026-12-30 00:00:59 后重试',
      '旧版未知错误',
      '无法保存任务状态，请检查存储空间',
      null,
    ];
    final errors = [...retry, ...skip];
    remote
      ..books = errors.length + 3
      ..pages = 1;
    final chapters = await seed();
    final records = [
      for (final (i, error) in errors.indexed) storedTask(chapters[i], i, error: error),
      for (final (i, status) in [
        MangaDownloadStatus.authRequired, MangaDownloadStatus.paused, MangaDownloadStatus.cancelled,
      ].indexed)
        storedTask(chapters[errors.length + i], errors.length + i, status: status, error: retry.first),
    ];
    await reopenWith((db) => db.saveDownloadTasks(records));
    final ids = records.take(retry.length).map((task) => task.chapterId).toList();
    final loaded = await workspace.downloads();
    expect(loaded.where((task) => task.canBatchRetry).map((task) => task.chapterId), ids);
    expect(loaded.where((task) => task.needsAttention), hasLength(errors.length + 1));
    final queued = workspace.watchDownloads().firstWhere((tasks) => tasks.first.status == MangaDownloadStatus.queued);
    await run(ids, action: workspace.retryFailedDownloads);
    final snapshot = await queued.timeout(_wait);
    expect(snapshot.take(ids.length).map((task) => task.status), everyElement(MangaDownloadStatus.queued));
    expect(snapshot.take(ids.length).map((task) => task.error), everyElement(isNull));
    await workspace.retryFailedDownloads();
    expect(remote.requestedPages, hasLength(ids.length));
    final retained = (await workspace.downloads()).skip(ids.length);
    expect(
      retained.map((task) => (task.chapterId, task.status, task.error)),
      records.skip(ids.length).map((task) => (task.chapterId, task.status, task.error)),
    );
  });

  test('重试按最新失败核对来源，拒绝旧原因与同一原因的新一轮失败，调序不使确认失效', () async {
    await open();
    final chapter = (await seed()).single;
    final current = storedTask(chapter, 1, error: MangaDownloadFailureReason.challengeRequired.message);
    await reopenWith((db) => db.saveDownloadTasks([current]));
    final before = remote.requests;
    for (final stale in [
      current.copyWith(error: MangaDownloadFailureReason.timeout.message),
      current.copyWith(updatedAt: current.updatedAt.subtract(const Duration(seconds: 1))),
      storedTask(chapter, 1, instance: 'other', error: current.error),
    ]) {
      await workspace.retryDownload(chapter.id, expected: stale);
      expect((await workspace.downloads()).single.failureReason, MangaDownloadFailureReason.challengeRequired);
      expect(remote.requests, before);
    }
    await run([chapter.id], action: () => workspace.retryDownload(chapter.id, expected: current.copyWith(position: 3)));
  });

  for (final failure in [
    const MangaExternalWriteUnconfirmed(), TimeoutException('未收到目录回执'), const FormatException('未能核对元数据'),
  ]) {
    test('外部发布遇到 ${failure.runtimeType}，重开仍不允许批量重试', () async {
      final storage = _UnconfirmedStorage(failure);
      await open(externalStorage: storage);
      final chapter = (await seed()).single;
      await run([chapter.id], target: MangaDownloadStatus.failed);
      Future<void> verify() async {
        final task = (await workspace.downloads()).single;
        expect(task.failureReason, MangaDownloadFailureReason.writeUnknown);
        expect(task.canBatchRetry, isFalse);
        await workspace.retryFailedDownloads();
        expect((await workspace.downloads()).single.status, MangaDownloadStatus.failed);
        expect(storage.writes, 1);
      }
      await verify();
      await workspace.close();
      await open(externalStorage: storage);
      await verify();
    });
  }

  test('旧版外部改名后丢失回执，升级后 other 只能单项核对，批量重试不再写入', () async {
    final storage = _UnconfirmedStorage(const MangaExternalWriteUnconfirmed());
    await open(externalStorage: storage);
    final chapter = (await seed()).single;
    await run([chapter.id], target: MangaDownloadStatus.failed);
    expect(storage.writes, 1);
    // 旧版将丢失回执与断网写成同一提示，提供方仍保留原文件。
    await reopenWith((db) => db.saveDownloadTasks([
      storedTask(chapter, 0, error: '下载失败，请检查图源和剩余空间'),
    ]), externalStorage: storage);
    final task = (await workspace.downloads()).single;
    expect(task.needsAttention, isTrue);
    expect(task.failureReason, MangaDownloadFailureReason.other);
    expect(task.canBatchRetry, isFalse);
    await workspace.retryFailedDownloads();
    expect((await workspace.downloads()).single.sameTargetAs(task), isTrue);
    expect(storage.writes, 1);
  });

  test('批量重试跳过凭据写入待核对的实例，撤销时不复活已取消任务', () async {
    await open();
    final held = (await seed(instance: 'held')).single;
    final ready = (await seed()).single;
    final config = (await vault.read('held'))!;
    await vault.prepareWrite((old: config, next: config));
    final error = MangaDownloadFailureReason.timeout.message;
    await reopenWith((db) => db.saveDownloadTasks([
      storedTask(held, 0, instance: 'held', error: error),
      storedTask(ready, 1, error: error),
    ]));
    // 冷启后先点批量重试，尚未通过浏览加载待核对槽。
    await run([ready.id], action: workspace.retryFailedDownloads);
    final pending = (await workspace.downloads()).first;
    expect((pending.chapterId, pending.status, pending.error), (held.id, MangaDownloadStatus.failed, error));
    await workspace.remoteServers();
    await workspace.removeRemoteServer('held');
    await workspace.retryFailedDownloads();
    expect((await workspace.downloads()).first.status, MangaDownloadStatus.cancelled);
    expect(remote.requestedPages, [1, 2]);
  });

  for (final cancel in [false, true]) {
    test('外部写入在途时${cancel ? '按书取消' : '暂停整队'}，回执未知仍需核对且继续队列不重发', () async {
      final release = Completer<void>();
      final storage = _UnconfirmedStorage(const MangaExternalWriteUnconfirmed(), release: release);
      await open(externalStorage: storage);
      final chapter = (await seed()).single;
      await workspace.enqueueDownloads([chapter.id]);
      await storage.entered.future.timeout(_wait);
      final stop = cancel ? workspace.cancelMangaDownloads(chapter.mangaId) : workspace.pauseAllDownloads();
      try {
        // 排到停止指令之后，确保其已圈定这份在途任务并释放队列锁。
        await workspace.moveDownload(chapter.id, 1).timeout(_wait);
      } finally {
        release.complete();
      }
      await stop.timeout(_wait);
      await workspace.clearFinishedDownloads();
      await workspace.resumeAllDownloads();
      await workspace.retryFailedDownloads();
      final task = (await workspace.downloads()).single;
      expect(task.status, MangaDownloadStatus.failed);
      expect(task.failureReason, MangaDownloadFailureReason.writeUnknown);
      expect(storage.writes, 1);
    });
  }

  test('外部副本落库失败且补偿删除结果未知，保留核对提示并排除批量重试', () async {
    final storage = _UnconfirmedStorage(const FormatException('目录回执损坏'), failRollback: true);
    await open(externalStorage: storage);
    final chapter = (await seed()).single;
    await reopenWith((db) => db.raw.execute('''CREATE TRIGGER fail_publish BEFORE INSERT ON download_task
      WHEN NEW.status='published' BEGIN SELECT RAISE(ABORT,'publish'); END'''), externalStorage: storage);
    await run([chapter.id], target: MangaDownloadStatus.failed);
    final task = (await workspace.downloads()).single;
    expect(task.failureReason, MangaDownloadFailureReason.writeUnknown);
    expect(task.canBatchRetry, isFalse);
    await workspace.retryFailedDownloads();
    expect((await workspace.downloads()).single.status, MangaDownloadStatus.failed);
    expect((storage.writes, storage.removals), (1, 1));
  });

  test('限流截止随失败原因持久化，重新开库按任务实例恢复，不创建验证请求', () async {
    final now = DateTime.utc(2026, 12, 29, 15, 59, 59);
    await open(now: () => now);
    remote.pages = 1;
    final id = (await seed(instance: 'shelf-1')).single.id;
    remote.onImage = (_, _) async => http.Response(_secret, 429, headers: {'retry-after': '60'});
    await run([id], target: MangaDownloadStatus.failed);
    Future<void> verify() async {
      final task = (await workspace.downloads()).single;
      expect(task.failureReason, MangaDownloadFailureReason.rateLimited);
      expect(task.instanceId, 'shelf-1');
      expect(task.error, '图源限流，请在2026-12-30 00:00:59 后重试');
    }
    await verify();
    await workspace.close();
    final before = remote.requests;
    await open();
    await verify();
    expect(remote.requests, before);
  });

  for (final html in [true, false]) {
    test('${html ? '伪装为图片的 HTML' : '带 PNG 文件头的截断图片'} 不发布残章，须手动重试', () async {
      await open();
      final chapter = (await seed()).single;
      remote.onImage = (_, number) async {
        if (number == 1) return _image(number);
        final bytes = html ? utf8.encode('<html>challenge</html>') : _png.sublist(0, 48);
        return http.Response.bytes(bytes, 200, headers: {'content-type': 'image/png'});
      };
      await run([chapter.id], target: MangaDownloadStatus.failed);
      final failed = (await workspace.downloads()).single;
      expect(failed.failureReason, html ? MangaDownloadFailureReason.challengeRequired : MangaDownloadFailureReason.corrupt);
      expect(failed.canBatchRetry, !html);
      expect(failed.instanceId, 'sample');
      expect(remote.requestedPages, [1, 2]);
      expect(await workspace.offlineChapterIds(chapter.mangaId), isEmpty);
      expect(await _files(offline), isEmpty);
      expect(await _files(staging), isEmpty);
      remote.onImage = null;
      await run([chapter.id], action: () => workspace.retryDownload(chapter.id));
      expect((await workspace.downloads()).single.failureReason, isNull);
      expect(remote.requestedPages.where((n) => n == 2), hasLength(2));
      expect(await workspace.offlineChapterIds(chapter.mangaId), {chapter.id});
    });
  }

  test('每章最多四路，乱序响应仍按原序发布并回收预留', () async {
    await open();
    remote.pages = 9;
    final id = (await seed()).single.id;
    final firstFour = Completer<void>();
    final release = Completer<void>();
    var inflight = 0;
    var peak = 0;
    remote.onImage = (_, number) async {
      inflight++;
      if (inflight > peak) peak = inflight;
      if (inflight == 4 && !firstFour.isCompleted) firstFour.complete();
      try {
        await firstFour.future.timeout(_wait);
        if (number == 1) await release.future;
        return _image(number);
      } finally {
        inflight--;
      }
    };
    try {
      await workspace.enqueueDownloads([id]);
      await firstFour.future.timeout(_wait);
      final progress = (await workspace.downloads()).single;
      expect(progress.completedPages, 0);
      expect(remote.requestedPages, [1, 2, 3, 4]);
      expect((await workspace.downloadQuota()).reservedBytes, greaterThanOrEqualTo(4 * (32 << 20)));
      await run([id], action: () async => release.complete());
    } finally {
      if (!release.isCompleted) release.complete();
    }
    expect(peak, 4);
    expect(remote.requestedPages, List.generate(remote.pages, (i) => i + 1));
    final cbz = (await _files(offline)).single;
    final entries = _native.listFile(cbz.path).where((e) => e.name != 'ComicInfo.xml');
    expect(entries, hasLength(remote.pages));
    for (final (index, entry) in entries.indexed) {
      expect(_native.extractEntryToMemory(cbz.path, entry.index), index == 0 ? _png : _jpg);
    }
    final usage = await workspace.downloadQuota();
    expect((usage.reservedBytes, usage.stagingBytes), (0, 0));
  });

  test('等待前页落盘的图片合计不超过全局上限，等待名额时也能取消', () async {
    await open();
    await workspace.saveModuleSettings(const MangaModuleSettings(downloadConcurrency: 8));
    remote.pages = 4;
    final ids = [
      for (var i = 0; i < 8; i++)
        (await seed(instance: 'server$i', host: 'server$i.example.org')).single.id,
    ];
    final release = Completer<void>();
    final full = Completer<void>();
    final loading = <String>{};
    remote.onImage = (request, number) async {
      loading.add(request.url.host);
      if (remote.requestedPages.length == 16) full.complete();
      if (number == 1) await release.future;
      return _image(number);
    };
    try {
      await workspace.enqueueDownloads(ids);
      await full.future.timeout(_wait);
      await workspace.watchDownloads().firstWhere((tasks) =>
          tasks.every((task) => task.status == MangaDownloadStatus.downloading)).timeout(_wait);
      expect(remote.requestedPages, hasLength(16));
      final waiting = ids.asMap().keys.firstWhere((i) => !loading.contains('server$i.example.org'));
      await workspace.cancelDownload(ids[waiting]).timeout(_wait);
      expect((await workspace.downloads())[waiting].status, MangaDownloadStatus.cancelled);
      await workspace.pauseAllDownloads().timeout(_wait);
      expect((await workspace.downloadQuota()).reservedBytes, 0);
      expect(await _files(staging), isEmpty);
    } finally {
      release.complete();
    }
  });

  test('后页先失败时中断同章阻塞请求，不再取新页或留下预留', () async {
    await open();
    remote.pages = 9;
    final id = (await seed()).single.id;
    final release = Completer<void>();
    remote.onImage = (_, number) async {
      if (number == 4) return http.Response('', 401);
      await release.future;
      return _image(number);
    };
    try {
      await run([id], target: MangaDownloadStatus.authRequired);
      expect(remote.requestedPages, [1, 2, 3, 4]);
      expect(await _files(offline), isEmpty);
      expect(await _files(staging), isEmpty);
      final usage = await workspace.downloadQuota();
      expect((usage.usedBytes, usage.reservedBytes, usage.stagingBytes), (0, 0, 0));
    } finally {
      release.complete();
    }
  });

  test('只够一页的预留时按剩余额度缩减并发，不误报空间不足', () async {
    await open();
    remote.pages = 5;
    final id = (await seed()).single.id;
    await workspace.saveDownloadPreferences(const MangaDownloadPreferences(quotaBytes: 300 << 20));
    await run([id]);
    expect(remote.requestedPages, [1, 2, 3, 4, 5]);
    final usage = await workspace.downloadQuota();
    expect((usage.reservedBytes, usage.stagingBytes), (0, 0));
  });

  test('余量够两页时并发两章各能预留一页', () async {
    await open();
    remote
      ..books = 2
      ..pages = 3;
    final ids = (await seed()).map((chapter) => chapter.id).toList();
    await workspace.saveDownloadPreferences(const MangaDownloadPreferences(quotaBytes: 340 << 20));
    final started = <String>{};
    final bothStarted = Completer<void>();
    remote.onImage = (request, number) async {
      started.add(request.url.pathSegments[3]);
      if (started.length == 2 && !bothStarted.isCompleted) bothStarted.complete();
      await bothStarted.future.timeout(_wait);
      return _image(number);
    };
    await run(ids);
    expect(started, {'b1', 'b2'});
    expect(remote.requestedPages, unorderedEquals([1, 2, 3, 1, 2, 3]));
    expect((await workspace.downloadQuota()).reservedBytes, 0);
  });

  test('只够一页时新章等待清单额度，暂停不被其他章的在途请求卡住', () async {
    await open();
    remote
      ..books = 2
      ..pages = 1;
    final ids = (await seed()).map((chapter) => chapter.id).toList();
    await workspace.saveDownloadPreferences(const MangaDownloadPreferences(quotaBytes: 300 << 20));
    final entered = Completer<void>();
    final release = Completer<void>();
    remote.onImage = (_, number) async {
      if (!entered.isCompleted) entered.complete();
      await release.future;
      return _image(number);
    };
    try {
      await workspace.enqueueDownloads([ids.first]);
      await entered.future.timeout(_wait);
      for (final pause in [true, false]) {
        if (pause) {
          await workspace.enqueueDownloads([ids.last]);
        } else {
          await workspace.resumeDownload(ids.last);
        }
        await workspace.watchDownloads().firstWhere((tasks) =>
            tasks.last.status == MangaDownloadStatus.resolving).timeout(_wait);
        await workspace.moduleSettings();
        if (pause) {
          await workspace.pauseDownload(ids.last).timeout(_wait);
          expect((await workspace.downloads()).last.status, MangaDownloadStatus.paused);
        }
      }
      await run(ids, action: () async => release.complete());
      expect(remote.requestedPages, [1, 1]);
      expect((await workspace.downloadQuota()).reservedBytes, 0);
    } finally {
      if (!release.isCompleted) release.complete();
    }
  });

  test('等待其他章释放页预留再打包，配额收紧不丢失已验页', () async {
    await open();
    remote
      ..books = 2
      ..pages = 1;
    final ids = (await seed()).map((chapter) => chapter.id).toList();
    final entered = Completer<void>();
    final first = Completer<void>();
    final second = Completer<void>();
    remote.onImage = (_, number) async {
      final release = remote.requestedPages.length == 1 ? first : second;
      if (release == second) entered.complete();
      await release.future;
      return _image(number);
    };
    try {
      await workspace.enqueueDownloads(ids);
      await entered.future.timeout(_wait);
      // 另一章仍占用单页预留，余下 6 KiB 不够支付打包开销。
      const tight = MangaDownloadPreferences(quotaBytes: (288 << 20) + 8192);
      await workspace.saveDownloadPreferences(tight);
      first.complete();
      await workspace.watchDownloads().firstWhere((tasks) =>
          tasks.any((task) => task.status == MangaDownloadStatus.archiving)).timeout(_wait);
      expect((await _files(staging)).where((file) => file.path.endsWith('.part')), hasLength(1));
      await run(ids, action: () async => second.complete());
      expect(remote.requestedPages, [1, 1]);
      final usage = await workspace.downloadQuota();
      expect((usage.reservedBytes, usage.stagingBytes), (0, 0));
    } finally {
      if (!first.isCompleted) first.complete();
      if (!second.isCompleted) second.complete();
    }
  });

  test('OPDS 两章只够一份临时归档与一页时依次完成，不互等租约', () async {
    final zip = await File('test/fixtures/manga_native/page.zip').readAsBytes();
    await open(handler: (request) async {
      if (request.url.path == '/feed') {
        return http.Response.bytes(
          utf8.encode('<feed xmlns="http://www.w3.org/2005/Atom">'
              '<entry><id>urn:example:book</id><title>图册</title>'
              '<link rel="http://opds-spec.org/acquisition" type="application/vnd.comicbook+zip" '
              'href="/book.cbz" /></entry></feed>'),
          200,
          headers: {'content-type': 'application/atom+xml'},
        );
      }
      return http.Response.bytes(zip, 200, headers: {'content-type': 'application/vnd.comicbook+zip'});
    });
    final ids = <int>[];
    for (final instance in ['opds-a', 'opds-b']) {
      await workspace.saveRemoteServer(MangaRemoteServerConfig(
        instanceId: instance,
        kind: MangaRemoteKind.opds,
        displayName: '样本书库 $instance',
        origin: Uri.https('$instance.example.org', '/feed'),
      ));
      final item = (await workspace.browseRemote(instance)).items.single;
      final manga = await workspace.syncRemoteManga(instance, item);
      ids.add((await workspace.chapters(manga)).single.id);
    }
    await workspace.saveDownloadPreferences(const MangaDownloadPreferences(quotaBytes: 340 << 20));
    await run(ids);
    expect((await workspace.downloadQuota()).reservedBytes, 0);
    expect((await _files(base)).where((file) => p.basename(file.path) == 'book'), isEmpty);
  });

  test('保留空间不足拒绝任务，调高配额后可重试，删除后归还空间', () async {
    await open();
    final chapter = (await seed()).single;
    const low = MangaDownloadPreferences(quotaBytes: 256 << 20);
    await workspace.saveDownloadPreferences(low);
    await run([chapter.id], target: MangaDownloadStatus.failed);
    expect((await workspace.downloads()).single.failureReason, MangaDownloadFailureReason.noSpace);
    expect(await workspace.offlineChapterIds(chapter.mangaId), isEmpty);
    expect(await _files(offline), isEmpty);
    expect(await _files(staging), isEmpty);
    await workspace.saveDownloadPreferences(const MangaDownloadPreferences());
    await run([chapter.id], action: () => workspace.retryDownload(chapter.id));
    final cbz = (await _files(offline)).single;
    expect((await workspace.downloadQuota()).usedBytes, await cbz.length());
    await workspace.deleteOfflineChapter(chapter.id);
    expect((await workspace.downloadQuota()).usedBytes, 0);
  });

  test('密钥失效后等待重新授权，更新密钥不自动重试且允许手动重试', () async {
    await open();
    final id = (await seed()).single.id;
    remote.onImage = (_, _) async => http.Response('', 401);
    await run([id], target: MangaDownloadStatus.authRequired);
    expect((await workspace.downloads()).single.failureReason, MangaDownloadFailureReason.unauthorized);
    expect(remote.requestedPages, [1, 2]);
    expect(await _files(offline), isEmpty);
    remote.onImage = null;
    remote.secret = 'updated-synthetic-key';
    final before = remote.requests;
    await save();
    expect(remote.requests, before);
    expect((await workspace.downloads()).single.status, MangaDownloadStatus.authRequired);
    await run([id], action: () => workspace.retryDownload(id));
    expect(remote.requestedPages, [1, 2, 1, 2]);
  });

  Future<void> interrupt(MangaChapterRecord chapter, {bool cancel = false}) async {
    final entered = Completer<void>();
    final release = Completer<void>();
    remote.onImage = (_, number) async {
      if (number == 2) {
        entered.complete();
        await release.future;
      }
      return _image(number);
    };
    try {
      await workspace.enqueueDownloads([chapter.id]);
      await entered.future.timeout(_wait);
      await workspace.watchDownloads().firstWhere((tasks) => tasks.single.completedPages == 1).timeout(_wait);
      expect(await workspace.offlineChapterIds(chapter.mangaId), isEmpty);
      expect(await _files(offline), isEmpty);
      final stop = cancel ? workspace.cancelDownload : workspace.pauseDownload;
      await stop(chapter.id).timeout(_wait);
    } finally {
      remote.onImage = null;
      release.complete();
    }
    expect(await _files(offline), isEmpty);
    expect(remote.requestedPages, [1, 2]);
  }

  test('取消正在传输的第二页，废弃迟到响应并回收暂存与预留', () async {
    await open();
    final chapter = (await seed()).single;
    await interrupt(chapter, cancel: true);
    expect((await workspace.downloads()).single.status, MangaDownloadStatus.cancelled);
    expect(await _files(staging), isEmpty);
    final usage = await workspace.downloadQuota();
    expect((usage.usedBytes, usage.reservedBytes, usage.stagingBytes), (0, 0, 0));
    await workspace.clearFinishedDownloads();
    expect(await workspace.downloads(), isEmpty);
    expect(await workspace.offlineChapterIds(chapter.mangaId), isEmpty);
  });

  for (final damage in [false, true]) {
    test('暂停后重开，${damage ? '文件损坏时重新获取' : '复用已核验的第一张'}，启动清除孤立文件', () async {
      await open();
      final chapter = (await seed()).single;
      await interrupt(chapter);
      final task = (await workspace.downloads()).single;
      expect((task.status, task.completedPages), (MangaDownloadStatus.paused, 1));
      await workspace.close();
      final files = await _files(staging);
      final part = files.singleWhere((file) => file.path.endsWith('.part'));
      expect(await part.readAsBytes(), _png);
      if (damage) await part.writeAsBytes(_png.sublist(0, 48));
      final orphan = File(p.join(staging.path, '888', '0001.part'));
      await orphan.parent.create(recursive: true);
      await orphan.writeAsBytes(_png);
      final temp = File(p.join(offline.path, '998.cbz.tmp'));
      await temp.writeAsBytes(_png);

      final before = remote.requests;
      await open();
      expect(remote.requests, before);
      expect(await orphan.exists(), isFalse);
      expect(await temp.exists(), isFalse);
      expect((await workspace.downloads()).single.status, MangaDownloadStatus.paused);
      await run([chapter.id], action: () => workspace.resumeDownload(chapter.id));
      expect(remote.requestedPages, [1, 2, if (damage) 1, 2]);
      expect(await _files(staging), isEmpty);
    });
  }

  test('全部暂停同时拦住在途与排队章节，继续队列按新顺序续传且不重试待授权项', () async {
    await open();
    remote.books = 4;
    final chapters = await seed();
    await workspace.saveModuleSettings(const MangaModuleSettings(downloadConcurrency: 1));
    final blocked = chapters.first.id;
    remote.onImage = (_, _) async => http.Response('', 401);
    await run([blocked], target: MangaDownloadStatus.authRequired);
    final ids = chapters.skip(1).map((chapter) => chapter.id).toList();
    final entered = Completer<void>();
    final release = Completer<void>();
    remote.onImage = (_, page) async {
      if (page == 2) {
        entered.complete();
        await release.future;
      }
      return _image(page);
    };
    try {
      await workspace.enqueueDownloads(ids);
      await entered.future.timeout(_wait);
      await workspace.watchDownloads().firstWhere((tasks) => tasks[1].completedPages == 1).timeout(_wait);
      await workspace.pauseAllDownloads().timeout(_wait);
    } finally {
      remote.onImage = null;
      release.complete();
    }
    final paused = await workspace.downloads();
    expect(paused.skip(1).map((task) => task.status), everyElement(MangaDownloadStatus.paused));
    expect(paused.skip(1).map((task) => task.completedPages), [1, 0, 0]);
    expect(remote.requestedPages, [1, 2, 1, 2]);
    await workspace.moveDownload(ids.first, ids.length);
    await run(ids, action: workspace.resumeAllDownloads);
    expect(remote.requestedPages, [1, 2, 1, 2, 1, 2, 1, 2, 2]);
    final done = await workspace.downloads();
    expect(done.first.status, MangaDownloadStatus.authRequired);
    expect(done.map((task) => task.chapterId), [blocked, ...ids.skip(1), ids.first]);
  });

  test('跨多个终态按未结束序号移动，整书置顶置底保持两组相对顺序及稀疏槽位，重开一致', () async {
    await open();
    remote.books = 3;
    final [a, done, b] = await seed();
    final [c, cancelled, d] = await seed(instance: 'other');
    await run([done.id]);
    final published = (await workspace.downloads()).single;
    await reopenWith((db) => db.saveDownloadTasks([
      storedTask(a, 10, status: MangaDownloadStatus.paused),
      storedTask(cancelled, 20, instance: 'other', status: MangaDownloadStatus.cancelled),
      published.copyWith(position: 30),
      storedTask(c, 40, instance: 'other', status: MangaDownloadStatus.authRequired),
      storedTask(b, 50, error: MangaDownloadFailureReason.timeout.message),
      storedTask(d, 60, instance: 'other', status: MangaDownloadStatus.paused),
    ]));
    Future<void> check(List<MangaChapterRecord> active) async {
      final tasks = await workspace.downloads();
      expect(tasks.map((task) => task.position), [10, 20, 30, 40, 50, 60]);
      expect(tasks[1].chapterId, cancelled.id);
      expect(tasks[2].chapterId, done.id);
      expect(tasks.where((task) => !task.isFinished).map((task) => task.chapterId), active.map((item) => item.id));
    }
    await workspace.moveDownload(a.id, -1);
    await workspace.moveDownload(d.id, 1);
    await workspace.moveDownload(done.id, -1);
    await workspace.moveDownload(cancelled.id, 1);
    await check([a, c, b, d]);
    await workspace.moveDownload(a.id, 1);
    await check([c, a, b, d]);
    await workspace.moveDownload(d.id, -2);
    await check([c, d, a, b]);
    await workspace.moveDownload(b.id, -2);
    await check([c, b, d, a]);
    await workspace.moveMangaDownloads(a.mangaId, toTop: true);
    await check([b, a, c, d]);
    await workspace.moveMangaDownloads(a.mangaId, toTop: false);
    await check([c, d, b, a]);
    await workspace.close();
    await open();
    await check([c, d, b, a]);
    await workspace.cancelMangaDownloads(a.mangaId);
    await workspace.cancelDownload(c.id);
    await workspace.moveDownload(d.id, 1);
    await workspace.moveDownload(d.id, -1);
    await workspace.moveMangaDownloads(d.mangaId, toTop: true);
    await check([d]);
    expect(await workspace.offlineChapterIds(a.mangaId), {done.id});
  });

  test('整书取消撞上发布收尾，保留已提交副本，收回在途与排队章且不影响另一本', () async {
    final publishing = Completer<void>();
    final finish = Completer<void>();
    final blocked = Completer<void>();
    var watching = false;
    await open(onWidgetChanged: (_) async {
      // 离线索引和终态已提交，队列仍在锁内刷新续读卡。
      if (watching && !publishing.isCompleted) {
        publishing.complete();
        await finish.future.timeout(_wait);
      }
    });
    remote
      ..books = 3
      ..pages = 1;
    final chapters = await seed();
    final other = (await seed(instance: 'other', host: 'other.example.org')).first;
    final book = chapters.first.mangaId;
    final first = chapters.first.id;
    final session = await workspace.openChapter(first);
    await workspace.commitReadingProgress(MangaReaderProgressCommit(
      chapterId: first,
      anchor: MangaChapterAnchor(pageIndex: 0, revision: session.revision, sequence: 1),
      readAt: 12000, readDuration: 500,
    ));
    await session.onClose!();
    await workspace.savePreferences(const MangaLibraryPreferences(downloadedOnly: true));
    await workspace.saveModuleSettings(const MangaModuleSettings(downloadConcurrency: 2));
    var firstImage = true;
    remote.onImage = (request, number) async {
      if (firstImage) {
        firstImage = false;
        await blocked.future.timeout(_wait);
      }
      return _image(number);
    };
    try {
      watching = true;
      await workspace.enqueueDownloads([for (final chapter in chapters) chapter.id, other.id]);
      await publishing.future.timeout(_wait);
      final cancel = workspace.cancelMangaDownloads(book);
      finish.complete();
      await cancel.timeout(_wait);
      await workspace.watchDownloads()
          .firstWhere((tasks) => tasks.last.status == MangaDownloadStatus.published)
          .timeout(_wait);
    } finally {
      if (!finish.isCompleted) finish.complete();
      blocked.complete();
    }
    final tasks = (await workspace.downloads()).where((task) => task.mangaId == book);
    expect(tasks.where((task) => task.status == MangaDownloadStatus.cancelled), hasLength(2));
    final completed = tasks.singleWhere((task) => task.status == MangaDownloadStatus.published);
    expect(await workspace.offlineChapterIds(book), {completed.chapterId});
    expect(await workspace.offlineChapterIds(other.mangaId), {other.id});
    expect(remote.requestedPages, hasLength(3));
    expect(await _files(staging), isEmpty);
    expect((await workspace.downloadQuota()).reservedBytes, 0);
  });

  test('仅 Wi-Fi 时断网暂停整队，恢复途中切换网络只保留已校验的页', () async {
    var wifi = false;
    await open(wifiConnected: () async => wifi);
    remote
      ..books = 3
      ..pages = 5;
    final chapters = await seed();
    final ids = chapters.map((chapter) => chapter.id).toList();
    await workspace.saveModuleSettings(const MangaModuleSettings(downloadWifiOnly: true, downloadConcurrency: 1));
    final before = remote.requests;
    await run(ids, target: MangaDownloadStatus.paused);
    expect(remote.requests, before);
    expect((await workspace.downloads()).map((t) => t.error), everyElement(contains('Wi-Fi')));
    expect((await workspace.downloads()).map((t) => t.failureReason), everyElement(isNull));
    wifi = true;
    final release = Completer<void>();
    remote.onImage = (_, number) async {
      wifi = false;
      if (number != 1) await release.future;
      return _image(number);
    };
    try {
      await workspace.resumeDownload(ids.first);
      await workspace.watchDownloads().firstWhere((tasks) {
        final first = tasks.singleWhere((task) => task.chapterId == ids.first);
        return first.status == MangaDownloadStatus.paused && first.completedPages == 1;
      }).timeout(_wait);
    } finally {
      release.complete();
    }
    expect(remote.requestedPages, [1, 2, 3, 4]);
    remote.onImage = null;
    await workspace.saveModuleSettings(const MangaModuleSettings(downloadConcurrency: 1));
    await run([ids.first], action: () => workspace.resumeDownload(ids.first));
    expect(remote.requestedPages, [1, 2, 3, 4, 2, 3, 4, 5]);
    expect(await workspace.offlineChapterIds(chapters.first.mangaId), {ids.first});
  });

  test('临时故障按章节共用重试次数，调至零立即停止重试', () async {
    await open();
    final id = (await seed()).single.id;
    remote.onImage = (_, number) async => number == 1 ? http.Response('', 502) : _image(number);
    await run([id], target: MangaDownloadStatus.failed);
    expect(remote.requestedPages, [1, 2, 1]);
    await workspace.saveModuleSettings(const MangaModuleSettings(downloadRetries: 0));
    await workspace.retryDownload(id);
    await workspace.watchDownloads()
        .firstWhere((tasks) => tasks.single.status == MangaDownloadStatus.failed)
        .timeout(_wait);
    expect(remote.requestedPages.skip(3), [1, 2]);
    expect(await _files(offline), isEmpty);
    await workspace.saveModuleSettings(const MangaModuleSettings(downloadRetries: 2));
    final failures = <int>{};
    remote.onImage = (_, number) async => failures.add(number) ? http.Response('', 502) : _image(number);
    await run([id], action: () => workspace.retryDownload(id));
    expect(remote.requestedPages.skip(5), unorderedEquals([1, 1, 2, 2]));
  });

  test('并发设为一时章节严格串行，运行中调高上限可立即启动排队章节', () async {
    await open();
    remote
      ..books = 2
      ..pages = 1;
    final ids = (await seed()).map((chapter) => chapter.id).toList();
    await workspace.saveModuleSettings(const MangaModuleSettings(downloadConcurrency: 1));
    final first = Completer<void>();
    final second = Completer<void>();
    final release = Completer<void>();
    remote.onImage = (_, number) async {
      if (number == 1) (first.isCompleted ? second : first).complete();
      await release.future;
      return _image(number);
    };
    try {
      await workspace.enqueueDownloads(ids);
      await first.future.timeout(_wait);
      expect((await workspace.downloads()).last.status, MangaDownloadStatus.queued);
      await workspace.saveModuleSettings(const MangaModuleSettings(downloadConcurrency: 2));
      await second.future.timeout(_wait);
      expect(remote.requestedPages, [1, 1]);
      await run(ids, action: () async => release.complete());
    } finally {
      if (!release.isCompleted) release.complete();
    }
  });

  test('四个实例共用三个主机，最多八章并发，每台主机至多六章', () async {
    await open();
    await workspace.saveModuleSettings(const MangaModuleSettings(downloadConcurrency: 8));
    remote
      ..books = 3
      ..pages = 1;
    final sets = [
      await seed(instance: 'a'),
      await seed(instance: 'b'),
      await seed(instance: 'c', host: 'another.example.org'),
      await seed(instance: 'd', host: 'third.example.org'),
    ];
    final chapters = sets.expand((s) => s).toList();
    final active = <String, int>{};
    final peak = <String, int>{};
    final release = Completer<void>();
    var maxTotal = 0;
    remote.onImage = (request, number) async {
      final host = request.url.host;
      final current = active[host] = (active[host] ?? 0) + 1;
      if (current > (peak[host] ?? 0)) peak[host] = current;
      final total = active.values.reduce((a, b) => a + b);
      if (total > maxTotal) maxTotal = total;
      if (total == 8 && !release.isCompleted) release.complete();
      try {
        await release.future.timeout(_wait);
        return _image(number);
      } finally {
        active[host] = active[host]! - 1;
      }
    };
    try {
      await run(chapters.map((c) => c.id).toList());
    } finally {
      if (!release.isCompleted) release.complete();
    }
    expect(maxTotal, 8);
    expect(peak.keys, unorderedEquals([_host, 'another.example.org', 'third.example.org']));
    expect(peak[_host], 6);
    expect(peak.values, everyElement(lessThanOrEqualTo(6)));
    expect(remote.requestedPages, hasLength(12));
  });

  test('隐身请求和隐身偏好均绕过持久读图缓存，普通阅读复用页面', () async {
    await open();
    final id = (await seed()).single.id;
    final hidden = await workspace.openChapter(id);
    await readPage(id, 0, incognito: true);
    await hidden.onClose!();
    expect(await _files(pages), isEmpty);
    final hiddenChapter = await workspace.openChapter(id, incognito: true);
    await readPage(id, 0);
    await hiddenChapter.onClose!();
    expect(await _files(pages), isEmpty);
    await workspace.saveReaderPreferences(const MangaReaderPreferences(incognito: true));
    final byPreference = await workspace.openChapter(id);
    await readPage(id, 1);
    await byPreference.onClose!();
    expect(await _files(pages), isEmpty);
    await workspace.saveReaderPreferences(const MangaReaderPreferences());
    final normal = await workspace.openChapter(id);
    await readPage(id, 0);
    expect(await _files(pages), isNotEmpty);
    await readPage(id, 0);
    await normal.onClose!();
    expect(remote.requestedPages, [1, 1, 2, 1]);
  });

  for (final hidden in [false, true]) {
    test('在线页已打开时导出复用当前原图，断网也无需第二次请求，隐身=$hidden', () async {
      await open();
      final id = (await seed()).single.id;
      final session = await workspace.openChapter(id, incognito: hidden);
      addTearDown(session.onClose!);
      // 阅读器与导出都使用当前工作区的授权代次。
      final handle = await workspace.openReaderPage(id, 0, _read(incognito: hidden, authorization: 0));
      try {
        remote.disconnected = true;
        final copy = await workspace.stageReaderPageForExport(id, 0);
        expect(await copy.readAsBytes(), _png);
        await copy.delete();
        expect(remote.requestedPages, [1]);
        if (hidden) expect(await _files(pages), isEmpty);
      } finally {
        await handle.close();
      }
      expect(await _files(staging), isEmpty);
    });
  }

  test('缓存损坏后仅手动重试重新取该页，校验成功后断网仍可读', () async {
    await open();
    final id = (await seed()).single.id;
    final session = await workspace.openChapter(id);
    addTearDown(session.onClose!);
    await readPage(id, 0);
    final damaged = (await _files(pages)).single;
    await readPage(id, 1);
    await damaged.writeAsBytes(_png.take(8).toList());
    await expectLater(readPage(id, 0), throwsA(isA<MangaNativeException>()));
    expect(remote.requestedPages, [1, 2]);
    await readPage(id, 0, forceRefresh: true);
    expect(await damaged.readAsBytes(), _png);
    remote.disconnected = true;
    await readPage(id, 0);
    await readPage(id, 1);
    expect(remote.requestedPages, [1, 2, 1]);
    expect(await _files(staging), isEmpty);
  });

  test('单页重试不覆盖仍在使用的文件，校验失败和旧重试迟到均不污染已更新的页', () async {
    await base.create();
    final store = MangaOfflineStore(base);
    await store.initialize(keepStaging: {}, published: []);
    final held = await store.acquirePage('one', () async => _png, incognito: false);
    final fresh = await store.acquirePage('one', () async => _jpg, incognito: false, forceRefresh: true);
    expect(await held.file.readAsBytes(), _png);
    expect(await fresh.file.readAsBytes(), _jpg);
    await held.release();
    await fresh.release();
    expect(store.cacheBytes, 0);
    expect(await _files(staging), isEmpty);

    final blocked = Completer<void>();
    final old = store.acquirePage('one', () async {
      await blocked.future.timeout(_wait);
      return _png;
    }, incognito: false, forceRefresh: true);
    final latest = await store.acquirePage('one', () async => _jpg, incognito: false, forceRefresh: true);
    await latest.release();
    blocked.complete();
    await (await old).release();
    await expectLater(
      store.acquirePage('one', () async => _png.sublist(0, 8), incognito: false, forceRefresh: true),
      throwsA(isA<MangaNativeException>()),
    );
    final hit = await store.acquirePage('one', () => fail('不应再向图源取图'), incognito: false);
    expect(await hit.file.readAsBytes(), _jpg);
    await hit.release();
    expect(store.cacheBytes, _jpg.length);
    expect(await _files(staging), isEmpty);
  });

  for (final asCbz in [true, false]) {
    test('动态重组声明随断点恢复，${asCbz ? 'CBZ' : '目录'}分开保存原图与脱敏布局', () async {
      await base.create();
      final store = MangaOfflineStore(base);
      await store.initialize(keepStaging: {}, published: []);
      const seed = 'sample-private-seed';
      final layout = MangaImageDescrambleSpec.fromJson({
        'mode': 'stripHorizontal',
        'seedShuffle': {'algorithm': 'md5Strip', 'seed': seed, 'sliceCount': 3},
      });
      await store.resumePages(1, 'r1');
      await store.stagePage(1, 0, _png, descramble: layout, persistLayout: true);
      store.releaseStaging(1);
      final staged = await (await _files(staging)).single.readAsBytes();
      expect(staged.length, greaterThan(_png.length));
      expect(latin1.decode(staged), isNot(contains(seed)));

      final resumed = MangaOfflineStore(base);
      await resumed.initialize(keepStaging: {1}, published: []);
      expect(await resumed.resumePages(1, 'r1'), 1);
      expect(resumed.stagingBytes, staged.length);
      final restored = resumed.stagedLayout(1, 0);
      expect(restored?.toJson(), layout.toJson(forStorage: true));
      await resumed.stagePage(1, 1, _jpg, persistLayout: true);
      final manifest = [
        MangaRemotePageItem(uri: Uri.https('cdn.example.com', '/1'), descramble: restored),
        MangaRemotePageItem(uri: Uri.https('cdn.example.com', '/2')),
      ];
      final layouts = MangaPageLayouts.fromPages(manifest)!;
      final online = mangaRemoteRevision('sample', 'book', 'chapter', [
        for (final page in manifest) MangaRemotePageItem(uri: page.uri),
      ]);
      final chapter = await resumed.publish(
        chapterId: 1, mangaId: 1, pageCount: 2, asCbz: asCbz, layouts: layouts,
        revision: online, resolvedLayouts: true,
      );
      expect(resumed.stagingBytes, 0);
      expect(await resumed.hasPublished(chapter), isTrue);
      final result = await resumed.readerPages(chapter);
      expect(result.first.revision, online);
      expect(chapter.revision, endsWith(':${layouts.digest}'));
      expect(result.first.descramble?.toJson(), layout.toJson(forStorage: true));
      expect(result.last.descramble, isNull);
      final file = result.first.file;
      final original = asCbz
          ? _native.extractEntryToMemory(file.path, _native.listFile(file.path).first.index)
          : await file.readAsBytes();
      expect(original, _png);
    });
  }

  test('私服旧缓存和续传无最终跳转证明时复核图像摘要，不追溯已发布章节', () async {
    await base.create();
    final page = MangaRemotePageItem(uri: Uri.https('shelf.example.org', '/api/v1/chapter/demo/page/1'));
    expect(page.owner, isNull);
    expect(page.guardRevision, isEmpty);
    final anchor = mangaRemoteRevision('private', 'demo', 'c', [page]);
    final key = 'private:$anchor:0:${page.uri}';
    final image = _sameLengthJpeg();
    expect(image.length, 35264);
    final old = MangaOfflineStore(base);
    await old.initialize(keepStaging: {}, published: []);
    await (await old.acquirePage(key, () async => image, incognito: false)).release();
    for (final chapter in [1, 2]) {
      await old.resumePages(chapter, anchor);
      await old.stagePage(chapter, 0, image);
    }
    final published = await old.publish(chapterId: 1, mangaId: 1, pageCount: 1, asCbz: false, revision: anchor);
    old.releaseStaging(2);

    // 旧版只存私服地址。用合成页的完整摘要模拟升级后识别到的已知占位图。
    final store = MangaOfflineStore(base, checkImageDigest: _checkSyntheticPage);
    await store.initialize(keepStaging: {2}, published: [published]);
    final corrupt = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.corrupt));
    await expectLater(store.acquirePage(key, () => fail('不应重新请求'), incognito: false), corrupt);
    await expectLater(store.resumePages(2, anchor), corrupt);
    expect((await store.readerPages(published)).single.revision, anchor);
    expect(mangaRemoteRevision('private', 'demo', 'c', [page]), anchor);
  });

  test('包子二维码核对完整明文摘要，同长度真图隔离旧缓存并保留续传和阅读锚点', () async {
    const digest = 'b39b317830a84c66321467c184b967d39907815255bb6282730c3d7cc3aee2d4';
    expect(() => checkMangaImageDigest(35264, digest),
        throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.corrupt)));
    checkMangaImageDigest(39714, digest);
    checkMangaImageDigest(35264, '${digest.substring(0, 63)}0');
    final image = _sameLengthJpeg();
    expect(image.length, 35264);
    final page = MangaRemotePageItem(uri: Uri.https('s1.baozicdn.com', '/scomic/demo/0/1/1.jpg'));
    checkMangaImageBytes(image, page.uri);
    final normal = MangaRemotePageItem(uri: page.uri.replace(host: 'baozicdn.com.example.org'));
    expect(normal.guardRevision, isEmpty);
    final anchor = mangaRemoteRevision('sample', 'demo', '0_0', [normal]);
    expect(mangaRemoteRevision('sample', 'demo', '0_0', [page]), anchor);
    await base.create();
    final store = MangaOfflineStore(base);
    await store.initialize(keepStaging: {}, published: []);
    await (await store.acquirePage(anchor, () async => _png, incognito: false)).release();
    final key = '$anchor${page.guardRevision}';
    final fresh = await store.acquirePage(key, () async => image, incognito: false);
    expect(await fresh.file.readAsBytes(), image);
    await fresh.release();
    await store.resumePages(1, 'revision');
    await store.stagePage(1, 0, image);
    store.releaseStaging(1);
    final revision = 'revision${page.guardRevision}';
    expect(await store.resumePages(1, revision), 0);
    await store.stagePage(1, 0, image);
    store.releaseStaging(1);
    expect(await store.resumePages(1, revision), 1);
    await store.stagePage(1, 1, image);
    expect(store.stagedBytes(1), 2 * image.length);
  });

  test('暂存布局损坏时只复用之前连续核验通过的原图', () async {
    await base.create();
    final store = MangaOfflineStore(base);
    await store.initialize(keepStaging: {}, published: []);
    final layout = MangaImageDescrambleSpec.fromJson({
      'mode': 'grid', 'rows': 1, 'cols': 2, 'order': [1, 0],
    });
    await store.resumePages(1, 'r1');
    await store.stagePage(1, 0, _png);
    await store.stagePage(1, 1, _jpg, descramble: layout, persistLayout: true);
    await store.stagePage(1, 2, _png);
    store.releaseStaging(1);
    final second = (await _files(staging)).singleWhere((f) => p.basename(f.path).startsWith('0002.'));
    final bytes = await second.readAsBytes();
    expect(bytes.length, greaterThan(_jpg.length));
    bytes.last ^= 1;
    await second.writeAsBytes(bytes);
    expect(await store.resumePages(1, 'r1'), 1);
    expect(store.stagingBytes, _png.length);
    expect(await _files(staging), hasLength(1));
  });

  test('超过原生打包内存阈值时流式写入的 CBZ 也能按原序解包，页面哈希不符拒绝发布', () async {
    await base.create();
    final store = MangaOfflineStore(base, nativeCbzBytes: 0);
    await store.initialize(keepStaging: {}, published: []);
    await store.resumePages(1, 'r1');
    await store.stagePage(1, 0, _png);
    await store.stagePage(1, 1, _jpg);
    expect(store.stagingBytes, _png.length + _jpg.length);
    final chapter = await store.publish(chapterId: 1, mangaId: 1, pageCount: 2, asCbz: true);
    expect(store.stagingBytes, 0);
    expect(store.usedBytes, chapter.bytes);
    final cbz = (await _files(offline)).single;
    final entries = _native.listFile(cbz.path);
    expect(_native.extractEntryToMemory(cbz.path, entries.first.index), _png);
    expect(_native.extractEntryToMemory(cbz.path, entries[1].index), _jpg);
    await store.deletePublished(chapter);
    expect(store.usedBytes, 0);

    await store.resumePages(2, 'r2');
    await store.stagePage(2, 0, _png);
    final part = (await _files(staging)).single;
    await part.writeAsBytes([..._png.take(_png.length - 1), _png.last ^ 1]);
    await expectLater(
      store.publish(chapterId: 2, mangaId: 1, pageCount: 1, asCbz: true),
      throwsA(isA<FormatException>()),
    );
    expect(await _files(offline), isEmpty);
  });

  test('缓存按字节淘汰最近未使用页，持有租约时不回收，隐身结束释放临时页', () async {
    await base.create();
    expect(MangaOfflineStore.pageCacheLimit, 128 << 20);
    expect(MangaOfflineStore.maxPageCacheLimit, 512 << 20);
    final store = MangaOfflineStore(base, cacheLimit: 2 * _png.length);
    await store.initialize(keepStaging: {}, published: []);
    var calls = 0;
    Future<File> load(String key) async {
      final page = await store.acquirePage(key, () async {
        calls++;
        return _png;
      }, incognito: false);
      await page.release();
      return page.file;
    }

    final first = await load('one');
    final old = await load('two');
    expect((await load('one')).path, first.path);
    expect(calls, 2);
    final latest = await load('three');
    expect(await old.exists(), isFalse);
    expect(await first.exists(), isTrue);

    final lease = await store.acquirePage('one', () async => _png, incognito: false);
    await load('four');
    await load('five');
    expect(await latest.exists(), isFalse);
    expect(await first.exists(), isTrue);
    await lease.release();
    expect(store.cacheBytes, 2 * _png.length);
    final hidden = await store.acquirePage('hidden', () async => _png, incognito: true);
    expect(await hidden.file.readAsBytes(), _png);
    await hidden.release();
    expect(await hidden.file.exists(), isFalse);
    expect(store.cacheBytes, 2 * _png.length);
    expect(await _files(pages), hasLength(2));
  });

  test('落库事务在改名后失败，回收成品并回滚离线索引，解除故障后手动重试', () async {
    await open();
    final chapter = (await seed()).single;
    await workspace.close();
    final db = MangaDatabase(p.join(base.path, 'manga.db'));
    addTearDown(db.close);
    await db.open(mustExist: true);
    await db.raw.execute('''CREATE TRIGGER fail_publish BEFORE INSERT ON download_task
      WHEN NEW.status='published' BEGIN SELECT RAISE(ABORT,'publish'); END''');
    await db.close();
    await open();
    await run([chapter.id], target: MangaDownloadStatus.failed);
    expect(await workspace.offlineChapterIds(chapter.mangaId), isEmpty);
    expect(await _files(offline), isEmpty);
    expect(await _files(staging), isEmpty);
    final usage = await workspace.downloadQuota();
    expect((usage.usedBytes, usage.reservedBytes, usage.stagingBytes), (0, 0, 0));
    await workspace.close();

    await db.open(mustExist: true);
    await db.raw.execute('DROP TRIGGER fail_publish');
    await db.close();
    await open();
    expect((await workspace.downloads()).single.status, MangaDownloadStatus.failed);
    await run([chapter.id], action: () => workspace.retryDownload(chapter.id));
    expect(await workspace.offlineChapterIds(chapter.mangaId), {chapter.id});
  });

  test('启动核对缺失成品和遗留在途任务，保留在途任务为暂停且不联网', () async {
    await open();
    remote.books = 2;
    final chapters = await seed();
    await run(chapters.map((c) => c.id).toList());
    await workspace.close();
    final db = MangaDatabase(p.join(base.path, 'manga.db'));
    addTearDown(db.close);
    await db.open(mustExist: true);
    final id = chapters.last.id;
    await db.raw.update('download_task', {'status': 'downloading'}, where: 'chapter_id=?', whereArgs: [id]);
    await db.raw.delete('offline_chapter', where: 'chapter_id=?', whereArgs: [id]);
    await db.close();
    await File(p.join(offline.path, '${chapters.first.id}.cbz')).delete();

    final before = remote.requests;
    await open();
    final task = (await workspace.downloads()).single;
    expect((task.chapterId, task.status), (id, MangaDownloadStatus.paused));
    expect(await workspace.offlineChapterIds(chapters.first.mangaId), isEmpty);
    expect(await _files(offline), isEmpty);
    expect(remote.requests, before);
    await run([id], action: () => workspace.resumeDownload(id));
    expect(await workspace.offlineChapterIds(chapters.first.mangaId), {id});
  });

  test('读后删除须等最后一个租约释放，保留书签和固定章', () async {
    await open();
    remote.books = 3;
    final chapters = await seed();
    await workspace.saveDownloadPreferences(const MangaDownloadPreferences(deleteAfterRead: true));
    await workspace.setChapter(chapters[1].id, bookmark: true);
    await run(chapters.map((c) => c.id).toList());
    await workspace.close();
    final db = MangaDatabase(p.join(base.path, 'manga.db'));
    addTearDown(db.close);
    await db.open(mustExist: true);
    await db.raw.update('offline_chapter', {'pinned': 1}, where: 'chapter_id=?', whereArgs: [chapters[2].id]);
    await db.close();

    await open();
    for (final chapter in chapters) {
      final first = await workspace.openChapter(chapter.id);
      final next = await workspace.openChapter(chapter.id);
      final commit = MangaReaderProgressCommit(
        chapterId: chapter.id,
        anchor: MangaChapterAnchor(pageIndex: 1, revision: next.revision, sequence: 1),
        completed: true,
        readAt: 12000,
        readDuration: 1234,
      );
      expect(await workspace.commitReadingProgress(commit), MangaWriteOutcome.applied);
      await next.onClose!();
      expect(await workspace.offlineChapterIds(chapter.mangaId), contains(chapter.id));
      await expectLater(workspace.deleteOfflineChapter(chapter.id), throwsA(isA<MangaRemoteException>()));
      await first.onClose!();
    }
    expect(await workspace.offlineChapterIds(chapters.first.mangaId), {chapters[1].id, chapters[2].id});
  });

  for (final (hours, disable) in [(1, false), (24, false), (1, true)]) {
    final result = disable ? '关闭后重新启用不沿用旧计划' : '到期重开删除，但保留后来标记书签的章节';
    test('读后延迟 $hours 小时删除，$result', () async {
      var clock = DateTime.utc(2026, 12, 19, 23, 30);
      DateTime now() => clock;
      await open(now: now);
      remote.books = 2;
      final chapters = await seed();
      final ids = chapters.map((chapter) => chapter.id).toList();
      final mangaId = chapters.first.mangaId;
      await run(ids);
      await workspace.saveModuleSettings(MangaModuleSettings(deleteReadDelayHours: hours));
      const enabled = MangaDownloadPreferences(deleteAfterRead: true);
      await workspace.saveDownloadPreferences(enabled);
      for (final id in ids) {
        final session = await workspace.openChapter(id);
        final commit = MangaReaderProgressCommit(
          chapterId: id,
          anchor: MangaChapterAnchor(pageIndex: 1, revision: session.revision, sequence: 1),
          completed: true,
          readAt: clock.millisecondsSinceEpoch,
          readDuration: 1000,
        );
        expect(await workspace.commitReadingProgress(commit), MangaWriteOutcome.applied);
        await session.onClose!();
      }
      expect(await workspace.offlineChapterIds(mangaId), ids.toSet());
      await workspace.close();
      clock = clock.add(Duration(hours: hours, minutes: -1));
      await open(now: now);
      expect(await workspace.offlineChapterIds(mangaId), ids.toSet());
      if (disable) {
        await workspace.saveDownloadPreferences(const MangaDownloadPreferences());
        await workspace.saveDownloadPreferences(enabled);
      } else {
        await workspace.setChapter(ids.last, bookmark: true);
      }
      await workspace.close();
      clock = clock.add(const Duration(minutes: 1));
      await open(now: now);
      final kept = {if (disable) ids.first, ids.last};
      expect(await workspace.offlineChapterIds(mangaId), kept);
      expect((await workspace.downloads()).map((task) => task.chapterId), unorderedEquals(kept));
      expect(await _files(offline), hasLength(kept.length));
    });
  }

  test('特殊格式即使探测到有效尺寸，图像数据截断也不保留为已校验页', () async {
    await base.create();
    final store = MangaOfflineStore(base);
    await store.initialize(keepStaging: {}, published: []);
    for (final (format, length) in [('jxl', 20), ('avif', 497), ('j2k', 263)]) {
      final image = await File('test/fixtures/manga_native/page.$format').readAsBytes();
      final truncated = image.sublist(0, length);
      // 这些合成样本的截断位置在尺寸信息之后，单靠探图无法识别。
      expect(_native.probeMemory(truncated).width, greaterThan(0), reason: format);
      await store.resumePages(1, format);
      await expectLater(
        store.stagePage(1, 0, truncated),
        throwsA(isA<MangaNativeException>().having((e) => e.status, 'status', MangaNativeStatus.corrupt)),
        reason: format,
      );
      expect(store.stagingBytes, 0);
      expect(await _files(staging), isEmpty);
      await store.stagePage(1, 0, image);
      expect(store.stagingBytes, image.length);
      await store.clearStaging(1);
    }
  });

  test('批量重试中途写错整批回滚，不广播或调度已写入的第一章', () async {
    await open();
    remote.books = 2;
    final chapters = await seed();
    await reopenWith((db) async {
      await db.saveDownloadTasks([
        for (final (i, chapter) in chapters.indexed)
          storedTask(chapter, i, error: MangaDownloadFailureReason.timeout.message),
      ]);
      await db.raw.execute('''CREATE TRIGGER reject_retry BEFORE INSERT ON download_task
        WHEN NEW.status='queued' AND NEW.chapter_id=${chapters.last.id}
        BEGIN SELECT RAISE(ABORT,'write'); END''');
    });
    final before = remote.requests;
    final snapshots = workspace.watchDownloads().toList();
    await expectLater(workspace.retryFailedDownloads(), throwsA(isA<DatabaseException>()));
    Future<void> verify() async {
      final tasks = await workspace.downloads();
      expect(tasks.map((task) => task.status), [MangaDownloadStatus.failed, MangaDownloadStatus.failed]);
      expect(tasks.map((task) => task.failureReason), everyElement(MangaDownloadFailureReason.timeout));
      expect(remote.requests, before);
    }
    await verify();
    await workspace.close();
    expect(await snapshots.timeout(_wait), hasLength(1), reason: '仅订阅时的初始快照');
    await open();
    await verify();
  });

  for (final challenge in [false, true]) {
    test('${challenge ? '交互验证' : '授权失效'}遇到状态写错时保留引导原因，普通批量重试不发请求', () async {
      await open();
      remote.pages = 1;
      final chapter = (await seed()).single;
      await reopenWith((db) => db.raw.execute('''CREATE TRIGGER reject_failure BEFORE INSERT ON download_task
        WHEN NEW.status IN ('authRequired','failed') BEGIN SELECT RAISE(ABORT,'write'); END'''));
      remote.onImage = (_, _) async => challenge
          ? http.Response('<html>challenge</html>', 200, headers: {'content-type': 'image/png'})
          : http.Response('', 401);
      final status = challenge ? MangaDownloadStatus.failed : MangaDownloadStatus.authRequired;
      await run([chapter.id], target: status);
      final task = (await workspace.downloads()).single;
      expect(task.failureReason, challenge
          ? MangaDownloadFailureReason.challengeRequired
          : MangaDownloadFailureReason.unauthorized);
      expect(task.needsAttention, isTrue);
      expect(task.canBatchRetry, isFalse);
      expect(task.error, contains('无法保存'));
      final before = remote.requests;
      await workspace.retryFailedDownloads();
      expect((await workspace.downloads()).single.status, status);
      expect(remote.requests, before);
    });
  }

  test('写入进度与失败状态均异常时不重试，不阻塞后续章节', () async {
    await open();
    remote.books = 3;
    final chapters = await seed();
    final first = chapters.first.id;
    await workspace.close();
    final db = MangaDatabase(p.join(base.path, 'manga.db'));
    addTearDown(db.close);
    await db.open(mustExist: true);
    await db.raw.execute('''CREATE TRIGGER fail_queue BEFORE INSERT ON download_task
      WHEN NEW.status IN ('resolving','failed') AND NEW.chapter_id=$first
      BEGIN SELECT RAISE(ABORT,'write'); END''');
    await db.close();
    await open();
    final ids = chapters.map((chapter) => chapter.id).toList();
    await run(ids.skip(1).toList(), action: () => workspace.enqueueDownloads(ids));
    final task = (await workspace.downloads()).first;
    expect((task.chapterId, task.status), (first, MangaDownloadStatus.failed));
    expect(task.error, contains('无法保存'));
    expect(task.failureReason, MangaDownloadFailureReason.other);
    expect(task.canBatchRetry, isFalse);
    await workspace.retryFailedDownloads();
    expect((await workspace.downloads()).first.status, MangaDownloadStatus.failed);
    expect(remote.requestedPages, hasLength(4));
    expect(await workspace.offlineChapterIds(chapters.first.mangaId), ids.skip(1).toSet());
    await workspace.close();
    final before = remote.requests;
    await open();
    expect((await workspace.downloads()).first.status, MangaDownloadStatus.paused);
    expect(remote.requests, before);
  });
}
