// 只替换系统选目录、远端 HTTP 和凭据库。使用真实文件、SQLite、下载队列和原生解码。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_tachibk_codec.dart';
import 'package:superxd/local/manga_workspace.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

import 'toolbox_test_support.dart';

File _fixture(String name) => File('test/fixtures/manga_native/$name').absolute;

// 目录枚举仍走真实文件系统，只记录交给解码器的文件，防止扫描时整库物化。
final class _ReadLog extends Fake implements MangaExternalStoragePort {
  _ReadLog(this.storage);
  final MangaExternalStoragePort storage;
  final files = <String>[];

  @override
  Future<MangaStorageLocation> currentLocation() => storage.currentLocation();

  @override
  Future<bool> exists(List<String> relativePath) => storage.exists(relativePath);

  @override
  Future<List<MangaExternalEntry>> listEntries(List<String> relativeDir, {int maxDepth = 3}) =>
      storage.listEntries(relativeDir, maxDepth: maxDepth);

  @override
  Future<File> materializeFile(
    List<String> relativePath,
    Directory cacheDir, {
    int? expectedSize,
    int? expectedModifiedMs,
  }) {
    files.add(relativePath.last);
    return storage.materializeFile(
      relativePath,
      cacheDir,
      expectedSize: expectedSize,
      expectedModifiedMs: expectedModifiedMs,
    );
  }
}

int _bytes(Directory directory) => directory
    .listSync(recursive: true, followLinks: false)
    .whereType<File>()
    .fold(0, (sum, file) => sum + file.lengthSync());

Future<void> _decode(MangaWorkspacePort workspace, int id) async {
  final session = await workspace.openChapter(id);
  try {
    await _decodePage(workspace, id, 0);
  } finally {
    await session.onClose?.call();
  }
}

Future<void> _decodePage(MangaWorkspacePort workspace, int id, int index) async {
  final request = mangaLocalRequest(MangaPurpose.read);
  final page = await workspace.openReaderPage(id, index, request);
  try {
    const spec = MangaReaderTileSpec(source: (x: 0, y: 0, width: 32, height: 24));
    expect((await page.decodeTile(spec, request)).pixels, hasLength(32 * 24 * 4));
  } finally {
    await page.close();
  }
}

Future<http.Response> _komga(http.Request request, List<String> bookIds, List<int> pageCounts) async {
  http.Response json(Object body) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json'});
  final entries = pageCounts.length > bookIds.length
      ? [for (final (i, count) in pageCounts.indexed) ('b${i + 1}', count)]
      : [for (final (i, id) in bookIds.indexed) (id, i < pageCounts.length ? pageCounts[i] : 1)];
  final books = {for (final (id, count) in entries) id: count};
  return switch (request.url.pathSegments) {
    ['api', 'v1', 'series'] => json({
      'content': [
        {'id': 's1', 'name': '星海'},
      ],
      'last': true,
    }),
    ['api', 'v1', 'series', 's1', 'books'] => json({
      'content': [
        for (final (i, (id, count)) in entries.indexed)
          {
            'id': id,
            'name': '第${i + 1}话',
            'number': i + 1,
            'media': {'pagesCount': count},
          },
      ],
      'last': true,
    }),
    ['api', 'v1', 'books', final id, 'pages'] when books.containsKey(id) => json([
      for (var n = 1; n <= books[id]!; n++) {'number': n},
    ]),
    ['api', 'v1', 'books', final id, 'pages', final page]
        when books.containsKey(id) && int.parse(page) >= 1 && int.parse(page) <= books[id]! => http.Response.bytes(
      await _fixture('page.png').readAsBytes(),
      200,
      headers: {'content-type': 'image/png'},
    ),
    _ => throw StateError('意外的测试请求'),
  };
}

Future<MangaChapterRecord> _download(MangaWorkspacePort workspace, {bool cbz = true}) async =>
    (await _downloadBook(workspace, cbz: cbz)).single;

Future<List<MangaChapterRecord>> _downloadChapters(MangaWorkspacePort workspace, {required bool cbz}) =>
    _downloadBook(workspace, cbz: cbz);

Future<List<MangaChapterRecord>> _downloadBook(MangaWorkspacePort workspace, {required bool cbz}) async {
  await workspace.saveDownloadPreferences(MangaDownloadPreferences(saveAsCbz: cbz));
  await workspace.saveRemoteServer(
    MangaRemoteServerConfig(
      instanceId: 'sample',
      kind: MangaRemoteKind.komga,
      displayName: '样本书库',
      origin: Uri.https('shelf.example.org'),
      authKind: MangaRemoteAuthKind.apiKey,
      secret: 'synthetic',
      consentVersion: 1,
    ),
  );
  final catalog = await workspace.browseRemote('sample');
  final id = await workspace.syncRemoteManga('sample', catalog.items.single);
  const order = MangaChapterFilter(sort: MangaChapterSort.number);
  final chapters = await workspace.chapters(id, filter: order);
  await workspace.enqueueDownloads(chapters.map((chapter) => chapter.id));
  final tasks = await workspace
      .watchDownloads()
      .firstWhere((items) => items.length == chapters.length && items.every((item) => !item.running))
      .timeout(const Duration(seconds: 15));
  expect(
    tasks.map((task) => task.chapterId),
    unorderedEquals(chapters.map((chapter) => chapter.id)),
  );
  for (final task in tasks) {
    expect(task.status, MangaDownloadStatus.published, reason: task.error);
  }
  return workspace.chapters(id, filter: order);
}

void main() {
  test('目录段保留中文与表情，按 UTF-8 字节截断并避开系统保留名', () {
    final clean = MangaExternalPaths.sanitizeSegment;
    expect(clean(' .星/海\\🪐:*?"<>|\u0000\u001f\u007f. '), '星海🪐');
    expect(clean('星🪐河', maxBytes: 7), '星🪐');
    expect(clean('星🪐河', maxBytes: 6), '星');
    expect(clean('星' * 200), '星' * 32);
    expect(clean(' .. ', fallback: '备用'), '备用');
    for (final name in ['', '.', '..', 'CON', 'prn', 'Aux.cbz', 'NUL', 'CoM9', 'lPt1.png']) {
      expect(clean(name), 'untitled', reason: name);
    }
    for (final cbz in [true, false]) {
      final extension = cbz ? '.cbz' : '';
      expect(
        MangaExternalPaths.downloadPath(
          sourceName: '图/源',
          mangaTitle: ' 星海.',
          chapterName: '第1话',
          chapterId: 12,
          asCbz: cbz,
        ),
        ['downloads', '图源', '星海', '第1话$extension'],
      );
      expect(
        MangaExternalPaths.downloadPathDisambiguated(
          sourceName: '图/源',
          mangaTitle: ' 星海.',
          chapterName: '第1话',
          chapterId: 12,
          asCbz: cbz,
        ),
        ['downloads', '图源', '星海', '第1话 [12]$extension'],
      );
    }
  });

  test('拒绝越界根、空段、路径分隔符和控制字符', () {
    for (final segments in <List<String>>[
      [],
      ['plugins'],
      ['manga.db'],
      for (final name in ['', '.', '..', '一/二', r'一\二', '一\n二', '\u0000', '\u007f', '\ud800']) ['local', name],
    ]) {
      expect(
        () => MangaExternalPaths.validateRelativePath(segments, allowedRoots: MangaExternalPaths.roots),
        throwsArgumentError,
      );
    }
  });

  group('桌面真实目录', () {
    late Directory root;
    late Directory base;
    late Directory external;
    late String? selection;
    late DeviceMangaExternalStorage storage;
    late MangaWorkspacePort workspace;
    late MemoryMangaRemoteVault vault;
    late List<String> bookIds;
    late int requests;
    late List<int> pageCounts;

    late DateTime now;
    Future<void> open() async {
      storage = DeviceMangaExternalStorage(
        baseDirectory: base,
        os: CampusOs.other,
        directoryPicker: () async => selection,
      );
      workspace = await openMangaGatewayWorkspace(
        base,
        externalStorage: storage,
        network: null,
        vault: vault,
        now: () => now,
        client: MockClient((request) {
          requests++;
          return _komga(request, bookIds, pageCounts);
        }),
      );
      addTearDown(workspace.close);
    }

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    setUp(() async {
      root = await Directory.systemTemp.createTemp('manga-external-');
      addTearDown(() => root.delete(recursive: true));
      base = Directory('${root.path}/manga');
      external = await Directory('${root.path}/公共目录').create();
      selection = external.path;
      vault = MemoryMangaRemoteVault();
      bookIds = const ['b1'];
      requests = 0;
      pageCounts = const [1];
      now = DateTime.now().toUtc();
      await open();
    });

    test('绑定持久化，取消不改授权，恢复默认和清除工具均不删除外部文件', () async {
      expect((await workspace.storageLocation()).mode, MangaStorageMode.private);
      final location = (await workspace.pickExternalStorage())!;
      expect((location.mode, location.available, location.displayPath), (MangaStorageMode.external, true, selection));
      expect(
        external.listSync().map((entry) => p.basename(entry.path)),
        unorderedEquals(['local', 'downloads', 'autobackup']),
      );
      final config = File('${base.path}/external_storage.json');
      expect(await config.exists(), isTrue);
      final originals = <File>[];
      for (final path in ['local/星海/1.cbz', 'downloads/源/星海/2.cbz', 'autobackup/用户.tachibk']) {
        final file = await File('${external.path}/$path').create(recursive: true);
        originals.add(await file.writeAsString('用户文件'));
      }
      await workspace.close();
      await open();
      selection = null;
      expect(await workspace.pickExternalStorage(), isNull);
      expect((await workspace.storageLocation()).displayPath, external.path);
      await workspace.resetStorageLocation();
      expect((await workspace.storageLocation()).mode, MangaStorageMode.private);
      expect(await config.exists(), isFalse);
      for (final file in originals) {
        expect(await file.readAsString(), '用户文件');
      }
      selection = external.path;
      await workspace.pickExternalStorage();
      await workspace.clearData();
      expect(await base.exists(), isFalse);
      expect((await storage.currentLocation()).mode, MangaStorageMode.private);
      for (final file in originals) {
        expect(await file.readAsString(), '用户文件');
      }
    });

    test('禁止删除根、local 和管理子目录本身，不能借父目录链接越权读写', () async {
      await workspace.pickExternalStorage();
      const local = ['local', '星海', '第1话.cbz'];
      await storage.writeFile(local, _fixture('page.zip'));
      for (final segments in <List<String>>[
        [],
        ['local'],
        local,
        ['downloads'],
        ['autobackup'],
        ['downloads', '..', ...local],
      ]) {
        await expectLater(() => storage.deleteEntry(segments), throwsArgumentError);
      }
      final link = Link('${external.path}/downloads/跳转');
      await link.create('${external.path}/local/星海');
      const escape = ['downloads', '跳转', '第1话.cbz'];
      final rejected = throwsA(anyOf(isA<FileSystemException>(), isA<FormatException>(), isA<ArgumentError>()));
      await expectLater(() => storage.materializeFile(escape, base), rejected);
      await expectLater(() => storage.writeFile(escape, _fixture('multi.zip')), rejected);
      await expectLater(() => storage.deleteEntry(escape), rejected);
      expect(await storage.measureBytes(['downloads']), 0);
      expect(await File('${external.path}/${local.join('/')}').readAsBytes(), await _fixture('page.zip').readAsBytes());
    });

    test('选择工作区、父目录或符号链接都被拒绝，旧授权仍可用', () async {
      await workspace.pickExternalStorage();
      final link = await Link('${root.path}/别名').create(external.path);
      for (final invalid in [base.path, '${base.path}/local', root.path, link.path]) {
        selection = invalid;
        await expectLater(workspace.pickExternalStorage(), throwsA(isA<FileSystemException>()));
        expect((await workspace.storageLocation()).displayPath, external.path);
      }
      expect(await Directory('${base.path}/downloads').exists(), isFalse);
    });

    test('Mihon 目录含封面、元数据、图片和归档两章，读首帧与导出都保留相对身份', () async {
      await workspace.pickExternalStorage();
      final book = await Directory('${external.path}/local/测试漫画').create();
      final pages = await Directory('${book.path}/第01话').create();
      final png = await _fixture('page.png').copy('${pages.path}/001.png');
      await _fixture('page.jpg').copy('${pages.path}/10.jpg');
      await _fixture('page.png').copy('${pages.path}/2.png');
      await _fixture('page.zip').copy('${book.path}/第02话.cbz');
      await _fixture('page.jpg').copy('${book.path}/cover.jpg');
      await File('${book.path}/details.json').writeAsString('{"title":"星海","author":"笔名甲"}');
      final scanned = await workspace.scanLocal();
      expect((scanned.mangaCount, scanned.chapterCount, scanned.skipped), (1, 2, 0));
      final entry = (await workspace.library()).single;
      expect((entry.source, entry.url, entry.title), (MihonSourceId.local, '测试漫画', '星海'));
      expect((await workspace.manga(entry.id))!.data.author, '笔名甲');
      expect(p.isWithin('${base.path}/covers', entry.coverPath!), isTrue);
      expect(await File(entry.coverPath!).readAsBytes(), await _fixture('page.jpg').readAsBytes());
      final chapters = await workspace.chapters(entry.id);
      const urls = ['测试漫画/第01话', '测试漫画/第02话.cbz'];
      expect(chapters.map((c) => c.data.url), unorderedEquals(urls));
      expect(chapters.singleWhere((c) => c.data.url == urls.first).pageNames, ['001.png', '2.png', '10.jpg']);
      for (final chapter in chapters) {
        await _decode(workspace, chapter.id);
      }
      final usage = await workspace.storageBreakdown();
      expect(usage.localBytes, _bytes(book));
      expect(usage.totalBytes, usage.localBytes + usage.coverCacheBytes + usage.pageCacheBytes + usage.databaseBytes);
      final output = await workspace.exportBackup(const MangaExportOptions());
      final records = <BackupManga>[];
      await const MangaTachibkCodec().decode(output.openRead(), onManga: records.add);
      expect(records.single.url, '测试漫画');
      expect(records.single.chapters.map((c) => c.url), unorderedEquals(urls));
      final mirror = Directory('${external.path}/autobackup')
          .listSync()
          .whereType<File>()
          .singleWhere((file) => file.path.endsWith('.tachibk'));
      expect(await mirror.readAsBytes(), await output.readAsBytes());
      await output.delete();
      await workspace.clearPageCache();
      await workspace.clearCoverCache();
      await workspace.pruneCaches();
      expect(await png.readAsBytes(), await _fixture('page.png').readAsBytes());
      expect(await mirror.readAsBytes(), isNotEmpty);
    });

    test('外部本地源支持漫画归档、图片 EPUB 和 ComicInfo 书目', () async {
      await workspace.pickExternalStorage();
      final book = await Directory('${external.path}/local/星海').create();
      await File('${book.path}/ComicInfo.xml').writeAsString('<ComicInfo><Series>星海篇</Series></ComicInfo>');
      const files = {
        '1.zip': 'page.zip',
        '2.cbz': 'page.zip',
        '3.rar': 'page.rar',
        '4.cbr': 'legacy.rar',
        '5.7z': 'page.7z',
        '6.cb7': 'page.7z',
        '7.tar': 'page.tar',
        '8.cbt': 'page.tar',
      };
      for (final file in files.entries) {
        await _fixture(file.value).copy('${book.path}/${file.key}');
      }
      const container = '<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>';
      const opf =
          '<package><manifest><item id="i" href="page.png"/></manifest>'
          '<spine><itemref idref="i"/></spine></package>';
      const MangaNativeBridge().writeCbz('${book.path}/9.epub', [
        (name: 'mimetype', data: utf8.encode('application/epub+zip')),
        (name: 'META-INF/container.xml', data: utf8.encode(container)),
        (name: 'book.opf', data: utf8.encode(opf)),
        (name: 'page.png', data: await _fixture('page.png').readAsBytes()),
      ]);
      expect((await workspace.scanLocal()).chapterCount, files.length + 1);
      final item = (await workspace.library()).single;
      expect(item.title, '星海篇');
      for (final chapter in await workspace.chapters(item.id)) {
        await _decode(workspace, chapter.id);
      }
    });

    test('扫描不打开归档，图片目录只物化实际阅读页', () async {
      await workspace.pickExternalStorage();
      await workspace.close();
      final reads = _ReadLog(storage);
      workspace = await openLocalMangaWorkspace(base, externalStorage: reads);
      addTearDown(workspace.close);
      final pages = await Directory('${external.path}/local/星海/第1话').create(recursive: true);
      final book = pages.parent;
      await _fixture('page.jpg').copy('${book.path}/cover.jpg');
      await _fixture('page.zip').copy('${book.path}/第2话.cbz');
      for (var i = 1; i <= 20; i++) {
        await _fixture('page.png').copy('${pages.path}/$i.png');
      }
      expect((await workspace.scanLocal()).chapterCount, 2);
      final chapters = await workspace.chapters((await workspace.library()).single.id);
      final id = chapters.singleWhere((c) => c.chapterNumber == 1).id;
      final session = await workspace.openChapter(id);
      try {
        expect(session.pages, hasLength(20));
        expect(reads.files, ['cover.jpg']);
        final handle = await workspace.openReaderPage(id, 9, mangaLocalRequest(MangaPurpose.read));
        await handle.close();
        expect(reads.files, ['cover.jpg', '10.png']);
      } finally {
        await session.onClose?.call();
      }
      await _decode(workspace, chapters.singleWhere((c) => c.chapterNumber == 2).id);
      expect(reads.files.toSet(), {'cover.jpg', '10.png', '第2话.cbz'});
    });

    test('同名书优先外部，未覆盖的私有章节仍可读，解除后恢复私有页', () async {
      await workspace.importArchive(_fixture('page.zip'), title: '星海', fileName: '第1话.cbz');
      await workspace.importArchive(_fixture('page.zip'), title: '星海', fileName: '第2话.cbz');
      await workspace.pickExternalStorage();
      final book = await Directory('${external.path}/local/星海').create();
      await _fixture('multi.zip').copy('${book.path}/第1话.cbz');
      await File('${book.path}/details.json').writeAsString('{"title":"外部星海"}');
      // 尚未入库的私有章也必须参加本轮合并。
      await _fixture('page.zip').copy('${base.path}/local/星海/第3话.cbz');
      final scanned = await workspace.scanLocal();
      expect((scanned.mangaCount, scanned.chapterCount), (1, 3));
      final entry = (await workspace.library()).single;
      expect(entry.title, '外部星海');
      final chapters = await workspace.chapters(entry.id);
      final first = chapters.singleWhere((chapter) => chapter.chapterNumber == 1);
      await _decode(workspace, chapters.singleWhere((chapter) => chapter.chapterNumber == 2).id);
      await _decode(workspace, chapters.singleWhere((chapter) => chapter.chapterNumber == 3).id);
      final session = await workspace.openChapter(first.id);
      expect(session.pages, hasLength(2));
      await session.onClose?.call();
      await external.rename('${root.path}/暂不可用');
      await _decode(workspace, first.id);
      await expectLater(
        workspace.importArchive(_fixture('page.zip'), title: '星海', fileName: '第4话.cbz'),
        throwsA(isA<MangaException>().having((e) => e.code, '错误码', MangaErrorCode.externalStorageUnavailable)),
      );
      expect(await File('${base.path}/local/星海/第4话.cbz').exists(), isFalse);
      await workspace.resetStorageLocation();
      final private = await workspace.openChapter(first.id);
      expect(private.pages, hasLength(1));
      await private.onClose?.call();
    });

    test('归档、批量归档、图片和文件夹导入只发布到外部，不覆盖同名章节', () async {
      await workspace.pickExternalStorage();
      await workspace.importArchive(_fixture('page.zip'), title: '星海', fileName: '第1话.cbz');
      final batch = await workspace.importArchives([
        (file: _fixture('multi.zip'), fileName: '第1话.cbz'),
        (file: _fixture('multi.zip'), fileName: '第2话.cbz'),
      ], title: '星海');
      expect((batch.chapterCount, batch.skipped), (1, 1));
      await workspace.importImages([_fixture('page.png')], title: '星海', chapterName: '第3话');
      final folder = await Directory('${root.path}/输入目录').create();
      await _fixture('page.zip').copy('${folder.path}/第4话.zip');
      await workspace.importDirectory(folder, title: '星海');
      final book = Directory('${external.path}/local/星海');
      expect(await File('${book.path}/第1话.cbz').readAsBytes(), await _fixture('page.zip').readAsBytes());
      expect(await File('${book.path}/第2话.cbz').readAsBytes(), await _fixture('multi.zip').readAsBytes());
      expect(await File('${book.path}/第3话/0001.png').readAsBytes(), await _fixture('page.png').readAsBytes());
      expect(await File('${book.path}/第4话.zip').readAsBytes(), await _fixture('page.zip').readAsBytes());
      expect(_bytes(Directory('${base.path}/local')), 0);
      expect(_bytes(Directory('${base.path}/local_import')), 0);
      expect((await workspace.scanLocal()).chapterCount, 4);
      expect((await workspace.library()).single.totalCount, 4);
    });

    test('默认在线模式预读实际来自下载目录，未预热页或整章消失时均不能接管或回落在线', () async {
      pageCounts = const [1, 2];
      await workspace.pickExternalStorage();
      final [first, second] = await _downloadBook(workspace, cbz: false);
      expect((await workspace.preferences()).downloadedOnly, isFalse);
      final before = requests;
      final current = await workspace.openChapter(first.id);
      addTearDown(current.onClose!);
      final next = await workspace.openChapter(current.next!.id, prefetch: true);
      expect(next.chapter.id, second.id);
      await _decodePage(workspace, second.id, 0);
      final directory = Directory('${external.path}/downloads/样本书库/星海/第2话');
      await File('${directory.path}/0002.png').delete();
      expect(await workspace.canReuseReaderPrefetch(next), isFalse);
      await next.onClose!();
      for (final wholeChapter in [false, true]) {
        if (wholeChapter) await directory.rename('${directory.path}-移走');
        await expectLater(
          workspace.openChapter(second.id, requireDownload: true),
          throwsA(isA<MangaException>().having((e) => e.code, '缺页', MangaErrorCode.conflict)),
        );
        await _decodePage(workspace, first.id, 0);
        expect(requests, before);
      }
    });

    test('默认在线模式下整章移走，未预读时连续点下一章均保留原章，放回后可读', () async {
      pageCounts = const [1, 2];
      await workspace.pickExternalStorage();
      final [first, second] = await _downloadBook(workspace, cbz: false);
      expect((await workspace.preferences()).downloadedOnly, isFalse);
      final before = requests;
      final service = MangaService(workspace: workspace, publisher: FakePublisher());
      addTearDown(service.close);
      final errors = <String>[];
      final reader = MangaReaderController(service: service, chapterId: first.id, onError: errors.add);
      addTearDown(reader.close);
      await reader.load();
      final current = reader.session!;
      expect(current.next?.id, second.id);
      expect(current.next!.offline, isFalse);
      final folder = Directory('${external.path}/downloads/样本书库/星海/第2话');
      final moved = await folder.rename('${folder.path}-移走');
      for (var i = 1; i <= 2; i++) {
        await reader.changeChapter(true);
        expect(errors, List.filled(i, '本章文件已变更，请核对离线文件'));
        expect(reader.session, same(current));
        expect(await workspace.offlineChapterIds(first.mangaId), contains(second.id));
        await _decodePage(workspace, first.id, 0);
        expect(requests, before);
      }
      await moved.rename(folder.path);
      await reader.changeChapter(true);
      expect(reader.session?.chapter.id, second.id);
      await _decodePage(workspace, second.id, 1);
      expect(requests, before);
    });

    for (final cbz in [true, false]) {
      test('仅限已下载从第 1 话目录打开第 3 话，${cbz ? "CBZ 长度变化" : "图片目录缺页"}仍能读原章且不联网', () async {
        pageCounts = const [2, 1, 2];
        await workspace.pickExternalStorage();
        final [first, second, third] = await _downloadBook(workspace, cbz: cbz);
        expect(third.offline, isTrue);
        await workspace.savePreferences((await workspace.preferences()).copyWith(downloadedOnly: true));
        final before = requests;
        final service = MangaService(workspace: workspace, publisher: FakePublisher());
        addTearDown(service.close);
        final errors = <String>[];
        final reader = MangaReaderController(service: service, chapterId: first.id, onError: errors.add);
        addTearDown(reader.close);
        await reader.load();
        final session = reader.session!;
        expect(session.next?.id, second.id);
        reader.jumpToPage(1);
        await _decodePage(workspace, first.id, 1);

        // 目录快照仍有离线标记，真正打开时才发现外部副本被改动。
        final prefix = '${external.path}/downloads/样本书库/星海/第3话';
        final target = File(cbz ? '$prefix.cbz' : '$prefix/0002.png');
        final original = await target.readAsBytes();
        if (cbz) {
          await target.writeAsBytes([0], mode: FileMode.append);
        } else {
          await target.delete();
        }
        await reader.openDirectoryChapter(third);
        expect(errors, ['本章文件已变更，请核对离线文件']);
        expect(reader.failed, isFalse);
        expect(reader.session, same(session));
        expect(reader.pageIndex, 1);
        await _decodePage(workspace, first.id, 1);

        await target.writeAsBytes(original);
        await reader.openDirectoryChapter(third);
        expect(reader.session?.chapter.id, third.id);
        await _decodePage(workspace, third.id, 1);
        expect(requests, before);
      });

      test('${cbz ? 'CBZ' : '图片目录'}下载发布，授权失效重开保留索引，恢复后断网读回并删除', () async {
        await workspace.pickExternalStorage();
        final original = await _fixture('page.zip').copy('${external.path}/local/原件.cbz');
        final chapter = await _download(workspace, cbz: cbz);
        final prefix = '${external.path}/downloads/样本书库/星海/第1话';
        if (cbz) {
          final entries = const MangaNativeBridge().listFile('$prefix.cbz');
          expect(entries.map((e) => e.name), containsAll(['0001.png', 'ComicInfo.xml']));
        } else {
          expect(await File('$prefix/0001.png').readAsBytes(), await _fixture('page.png').readAsBytes());
        }
        expect(_bytes(Directory('${base.path}/offline')), 0);
        expect(_bytes(Directory('${base.path}/staging')), 0);
        expect((await workspace.storageBreakdown()).offlineBytes, _bytes(Directory('${external.path}/downloads')));
        await workspace.close();
        final moved = await external.rename('${root.path}/未挂载');
        await open();
        final location = await workspace.storageLocation();
        expect((location.mode, location.available), (MangaStorageMode.external, false));
        expect(location.error, isNotEmpty);
        expect(await workspace.offlineChapterIds(chapter.mangaId), {chapter.id});
        final before = requests;
        await expectLater(
          workspace.openChapter(chapter.id),
          throwsA(isA<MangaRemoteException>().having((e) => e.message, '提示', contains('外部'))),
        );
        await moved.rename(external.path);
        await workspace.pickExternalStorage();
        await _decode(workspace, chapter.id);
        expect(requests, before);
        await workspace.deleteOfflineChapter(chapter.id);
        expect(await workspace.offlineChapterIds(chapter.mangaId), isEmpty);
        expect(_bytes(Directory('${external.path}/downloads')), 0);
        expect(await original.readAsBytes(), await _fixture('page.zip').readAsBytes());
      });
    }

    test('下载与已有同名文件冲突时消歧，删除时保留用户原件', () async {
      await workspace.pickExternalStorage();
      final dir = await Directory('${external.path}/downloads/样本书库/星海').create(recursive: true);
      final original = await _fixture('multi.zip').copy('${dir.path}/第1话.cbz');
      final chapter = await _download(workspace);
      final copy = File('${dir.path}/第1话 [${chapter.id}].cbz');
      expect(await copy.exists(), isTrue);
      await workspace.deleteOfflineChapter(chapter.id);
      expect(await copy.exists(), isFalse);
      expect(await original.readAsBytes(), await _fixture('multi.zip').readAsBytes());
    });

    test('更换目录后不能误删另一目录同路径同内容的文件，切回原目录可再次读取', () async {
      await workspace.pickExternalStorage();
      final chapter = await _download(workspace);
      const path = 'downloads/样本书库/星海/第1话.cbz';
      final original = File('${external.path}/$path');
      final other = await Directory('${root.path}/另一目录').create();
      final duplicate = File('${other.path}/$path');
      await duplicate.parent.create(recursive: true);
      await original.copy(duplicate.path);
      selection = other.path;
      await workspace.pickExternalStorage();
      await expectLater(workspace.deleteOfflineChapter(chapter.id), throwsA(isA<MangaRemoteException>()));
      expect(await workspace.offlineChapterIds(chapter.mangaId), {chapter.id});
      expect(await duplicate.readAsBytes(), await original.readAsBytes());
      selection = external.path;
      await workspace.pickExternalStorage();
      await _decode(workspace, chapter.id);
      await workspace.deleteOfflineChapter(chapter.id);
      expect(await original.exists(), isFalse);
      expect(await duplicate.exists(), isTrue);
    });

    test('读后删除外部章节会等待所有阅读租约归还', () async {
      await workspace.pickExternalStorage();
      final chapter = await _download(workspace);
      await workspace.saveDownloadPreferences(const MangaDownloadPreferences(deleteAfterRead: true));
      final cbz = File('${external.path}/downloads/样本书库/星海/第1话.cbz');
      final first = await workspace.openChapter(chapter.id);
      final second = await workspace.openChapter(chapter.id);
      final commit = MangaReaderProgressCommit(
        chapterId: chapter.id,
        anchor: MangaChapterAnchor(pageIndex: 0, revision: second.revision, sequence: 1),
        completed: true,
        readAt: 12000,
        readDuration: 1000,
      );
      expect(await workspace.commitReadingProgress(commit), MangaWriteOutcome.applied);
      await second.onClose!();
      expect(await cbz.exists(), isTrue);
      await first.onClose!();
      expect(await cbz.exists(), isFalse);
      expect(await workspace.offlineChapterIds(chapter.mangaId), isEmpty);
    });

    for (final clear in [true, false]) {
      test(clear ? '直接清除漫画数据不触发已到期的外部读后删除' : '正常重进漫画会补做过期的外部读后删除', () async {
        await workspace.pickExternalStorage();
        final chapter = await _download(workspace);
        await workspace.saveModuleSettings(const MangaModuleSettings(deleteReadDelayHours: 1));
        await workspace.saveDownloadPreferences(const MangaDownloadPreferences(deleteAfterRead: true));
        final file = File('${external.path}/downloads/样本书库/星海/第1话.cbz');
        final session = await workspace.openChapter(chapter.id);
        await workspace.commitReadingProgress(
          MangaReaderProgressCommit(
            chapterId: chapter.id,
            anchor: MangaChapterAnchor(pageIndex: 0, revision: session.revision, sequence: 1),
            completed: true,
            readAt: 12000,
            readDuration: 1000,
          ),
        );
        await session.onClose!();
        await workspace.close();
        now = now.add(const Duration(hours: 2));
        await open();
        expect(await file.exists(), isTrue);
        if (clear) {
          await workspace.clearData();
        } else {
          await workspace.moduleSettings();
        }
        expect(await file.exists(), clear);
      });
    }

    test('用户替换同名同长度的归档后不会连带删除，保留原索引供核对', () async {
      await workspace.pickExternalStorage();
      final chapter = await _download(workspace);
      final cbz = File('${external.path}/downloads/样本书库/星海/第1话.cbz');
      final replaced = List.filled(await cbz.length(), 42);
      await cbz.writeAsBytes(replaced);
      await cbz.setLastModified(DateTime.utc(2001));
      await expectLater(workspace.deleteOfflineChapter(chapter.id), throwsA(isA<Exception>()));
      expect(await cbz.readAsBytes(), replaced);
      expect(await workspace.offlineChapterIds(chapter.mangaId), {chapter.id});
    });

    test('P15 清空终态任务后第二章被替换，整书删除只移除第一章文件和索引', () async {
      bookIds = const ['b1', 'b2'];
      await workspace.pickExternalStorage();
      final chapters = await _downloadChapters(workspace, cbz: true);
      final first = chapters.singleWhere((chapter) => chapter.name == '第1话');
      final second = chapters.singleWhere((chapter) => chapter.name == '第2话');
      final mangaId = first.mangaId;
      expect(first.id, lessThan(second.id), reason: '整书按章节 ID 升序删除');
      await workspace.clearFinishedDownloads();
      expect(await workspace.downloads(), isEmpty);
      expect(await workspace.offlineChapterIds(mangaId), {first.id, second.id});

      final directory = '${external.path}/downloads/样本书库/星海';
      final firstFile = File('$directory/第1话.cbz');
      final secondFile = File('$directory/第2话.cbz');
      expect(await firstFile.exists(), isTrue);
      final replaced = List.filled(await secondFile.length(), 42);
      await secondFile.writeAsBytes(replaced);
      await secondFile.setLastModified(DateTime.utc(2001));
      await expectLater(
        workspace.deleteOfflineManga(mangaId),
        throwsA(isA<MangaException>().having((e) => e.code, '错误码', MangaErrorCode.conflict)),
      );
      expect(await firstFile.exists(), isFalse);
      expect(await secondFile.readAsBytes(), replaced);
      expect(await workspace.offlineChapterIds(mangaId), {second.id});
      expect(await workspace.downloads(), isEmpty);
    });

    test('到期备份和立即备份共同轮转，保留用户放入的同格式文件', () async {
      await workspace.pickExternalStorage();
      await workspace.importArchive(_fixture('page.zip'), title: '星海', fileName: '第1话.cbz');
      final directory = Directory('${external.path}/autobackup');
      final original = await File('${directory.path}/auto_1_deadbeef.tachibk').writeAsString('用户文件');
      await workspace.saveMaintenancePreferences(
        const MangaMaintenancePreferences(autoBackup: true, backupKeepCount: 2),
      );
      await workspace.runMaintenanceNow(deadline: DateTime.now().toUtc().add(const Duration(minutes: 1)));
      final first = (await workspace.autoBackups()).single;
      expect(await File('${directory.path}/${first.fileName}').exists(), isTrue);
      final second = await workspace.createAutoBackupNow();
      final third = await workspace.createAutoBackupNow();
      expect(
        directory.listSync().map((file) => p.basename(file.path)),
        unorderedEquals([p.basename(original.path), second.fileName, third.fileName]),
      );
      for (final backup in [second, third]) {
        final private = File('${base.path}/autobackup/${backup.fileName}');
        expect(await File('${directory.path}/${backup.fileName}').readAsBytes(), await private.readAsBytes());
      }
      expect(await original.readAsString(), '用户文件');
      final usage = await workspace.storageBreakdown();
      expect(usage.backupBytes, _bytes(directory) + _bytes(Directory('${base.path}/autobackup')));
    });
  });
}
