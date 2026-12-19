import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_remote_vault.dart';

const _instance = 'opds-test';
const _origin = 'books.example.org';
const _secret = 'synthetic-reader-token';

MangaRemoteServerConfig _config({
  String name = '图册',
  String host = _origin,
  String secret = _secret,
  bool useRest = false,
}) => MangaRemoteServerConfig(
  instanceId: _instance,
  displayName: name,
  origin: Uri.https(host, '/feed'),
  kind: MangaRemoteKind.opds,
  authKind: MangaRemoteAuthKind.bearer,
  secret: secret,
  useRest: useRest,
);

class _Policy extends ChangeNotifier implements NetworkPolicy {
  NetworkMode _mode = NetworkMode.local;

  set mode(NetworkMode mode) {
    _mode = mode;
    notifyListeners();
  }

  @override
  bool allows(NetworkService service) => networkModeAllows(_mode, service);
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late MangaWorkspacePort workspace;
  late MemoryMangaRemoteVault vault;
  late Directory root;
  late List<http.Request> requests;
  late bool archive;
  late Future<void> Function()? beforeResponse;

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    await beforeResponse?.call();
    final url = request.url;
    if (url.path == '/feed') {
      return http.Response.bytes(
        utf8.encode(
          '<feed xmlns="http://www.w3.org/2005/Atom">'
          '<entry><id>urn:example:book</id><title>图册</title>'
          '<link rel="http://opds-spec.org/acquisition" '
          'type="${archive ? "application/vnd.comicbook+zip" : "image/png"}" '
          'href="/book?signature=synthetic" /></entry></feed>',
        ),
        200,
        headers: {'content-type': 'application/atom+xml'},
      );
    }
    if (url.path != '/book') return http.Response('', 404);
    return http.Response.bytes(
      await File('test/fixtures/manga_native/page.${archive ? "zip" : "png"}').readAsBytes(),
      200,
      headers: {'content-type': archive ? 'application/vnd.comicbook+zip' : 'image/png'},
    );
  }

  Future<void> open() async {
    workspace = await openMangaGatewayWorkspace(root, network: _Policy(), client: MockClient(handle), vault: vault);
    addTearDown(workspace.close);
  }

  setUp(() async {
    requests = [];
    beforeResponse = null;
    archive = false;
    root = await Directory.systemTemp.createTemp('manga-gateway-workspace-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    vault = MemoryMangaRemoteVault();
    await open();
  });

  Future<({int chapter, int manga, String key})> seed() async {
    await workspace.saveRemoteServer(_config());
    final item = (await workspace.browseRemote(_instance)).items.single;
    final manga = await workspace.syncRemoteManga(_instance, item);
    return (chapter: (await workspace.chapters(manga)).single.id, manga: manga, key: item.id);
  }

  Future<void> readPage(int id) async {
    final handle = await workspace.openReaderPage(id, 0, mangaLocalRequest(MangaPurpose.read));
    try {
      expect(handle.probe.width, greaterThan(0));
    } finally {
      await handle.close();
    }
  }

  Future<List<File>> transient() async => root
      .list(recursive: true, followLinks: false)
      .where((entry) => entry is File && !path.basename(entry.path).startsWith('manga.db'))
      .cast<File>()
      .toList();

  group('到期书架更新', () {
    late _Policy policy;
    late bool wifi;
    late bool foreground;
    late Set<String> booksWithNewChapters;
    late List<String> updated;
    late int imageRequests;
    Future<void> Function()? onImage;

    Future<http.Response> komga(http.Request request) async {
      final segments = request.url.pathSegments;
      if (segments.last == 'books') {
        final book = segments[3];
        updated.add(book);
        await beforeResponse?.call();
        return http.Response(
          jsonEncode({
            'content': [
              {'id': '${book}a', 'name': 'old', 'number': 1},
              if (booksWithNewChapters.contains(book)) {'id': '${book}b', 'name': 'new', 'number': 2},
            ],
            'last': true,
          }),
          200,
        );
      }
      if (segments.last == 'pages') return http.Response('[{"number":1}]', 200);
      imageRequests++;
      await onImage?.call();
      return http.Response.bytes(
        await File('test/fixtures/manga_native/page.png').readAsBytes(),
        200,
        headers: {'content-type': 'image/png'},
      );
    }

    Future<void> prepare(int books) async {
      await workspace.close();
      policy = _Policy()..mode = NetworkMode.online;
      wifi = true;
      foreground = true;
      onImage = null;
      booksWithNewChapters = {};
      imageRequests = 0;
      updated = [];
      workspace = await openMangaGatewayWorkspace(
        root,
        network: policy,
        client: MockClient(komga),
        vault: vault,
        wifiConnected: () async => wifi,
        isForeground: () => foreground,
      );
      addTearDown(workspace.close);
      await workspace.saveRemoteServer(
        MangaRemoteServerConfig(
          instanceId: 'books',
          displayName: '图册',
          origin: Uri.https(_origin),
          kind: MangaRemoteKind.komga,
          authKind: MangaRemoteAuthKind.apiKey,
          secret: _secret,
        ),
      );
      for (var i = 1; i <= books; i++) {
        await workspace.syncRemoteManga('books', MangaRemoteMangaItem(id: 'b$i', title: '图册$i'));
      }
      await workspace.saveMaintenancePreferences(
        const MangaMaintenancePreferences(autoUpdate: true, autoDownloadNewChapters: true),
      );
      updated.clear();
    }

    test('Wi-Fi 不可用跳过，按游标轮转 20 本，只有新章入队并在预算内发布', () async {
      await prepare(21);
      wifi = false;
      booksWithNewChapters.add('b1');
      expect((await workspace.runMaintenanceNow()).lastUpdateAt, isNull);
      expect(updated, isEmpty);
      wifi = true;
      await workspace
          .runMaintenanceNow(deadline: DateTime.now().add(const Duration(seconds: 18)))
          .timeout(const Duration(seconds: 10));
      expect(updated, [for (var i = 1; i <= 20; i++) 'b$i']);
      expect(imageRequests, 1);
      final task = (await workspace.downloads()).single;
      expect(task.chapterName, 'new');
      expect(task.status, MangaDownloadStatus.published);
      updated.clear();
      await workspace.runMaintenanceNow();
      expect(updated, ['b21']);
      expect(imageRequests, 1);
    });

    test('排除分类仍收录新章，同轮未排除的书正常自动下载', () async {
      await prepare(2);
      final entries = await workspace.library();
      final excluded = entries.singleWhere((book) => book.title == '图册1');
      final included = entries.singleWhere((book) => book.title == '图册2');
      final category = await workspace.createCategory('免下载');
      await workspace.assignCategories({excluded.id}, add: {category});
      await workspace.saveModuleSettings(MangaModuleSettings(autoDownloadExcludedCategories: {category}));
      booksWithNewChapters.addAll(['b1', 'b2']);
      await workspace.runMaintenanceNow(deadline: DateTime.now().add(const Duration(seconds: 18)));
      expect(updated, ['b1', 'b2']);
      expect(await workspace.chapters(excluded.id), hasLength(2));
      expect(await workspace.offlineChapterIds(excluded.id), isEmpty);
      final task = (await workspace.downloads()).single;
      expect(task.mangaId, included.id);
      expect(task.status, MangaDownloadStatus.published);
      expect(imageRequests, 1);
    });

    test('iOS 前台接到维护后在书架响应前转后台，更新书架但不入队', () async {
      await prepare(1);
      final previous = debugCampusOsOverride;
      debugCampusOsOverride = CampusOs.ios;
      addTearDown(() => debugCampusOsOverride = previous);
      beforeResponse = () async {
        foreground = false;
      };
      booksWithNewChapters.add('b1');
      await workspace.runMaintenanceNow(deadline: DateTime.now().add(const Duration(seconds: 22)));
      expect(updated, ['b1']);
      expect(await workspace.chapters((await workspace.library()).single.id), hasLength(2));
      expect(await workspace.downloads(), isEmpty);
      expect(imageRequests, 0);
    });

    test('切到仅本机时中止自动下载，不影响本地备份，迟到响应不能发布', () async {
      await prepare(1);
      await workspace.saveMaintenancePreferences(
        const MangaMaintenancePreferences(autoUpdate: true, autoDownloadNewChapters: true, autoBackup: true),
      );
      final started = Completer<void>();
      final late = Completer<void>();
      onImage = () {
        started.complete();
        return late.future;
      };
      booksWithNewChapters.add('b1');
      final pending = workspace.runMaintenanceNow(deadline: DateTime.now().add(const Duration(minutes: 2)));
      await started.future.timeout(const Duration(seconds: 5));
      policy.mode = NetworkMode.local;
      final result = await pending.timeout(const Duration(seconds: 3));
      expect(result.lastBackupAt, isNotNull);
      expect((await workspace.downloads()).single.status, MangaDownloadStatus.paused);
      late.complete();
      expect(await workspace.offlineChapterIds((await workspace.library()).single.id), isEmpty);
    });

    test('中途索回打断网络，迟到章节不入库，后续仅本机禁止自动维护联网', () async {
      await prepare(2);
      final started = Completer<void>();
      final late = Completer<void>();
      beforeResponse = () {
        started.complete();
        return late.future;
      };
      booksWithNewChapters.add('b1');
      final pending = workspace.runMaintenanceNow(deadline: DateTime.now().add(const Duration(minutes: 2)));
      await started.future.timeout(const Duration(seconds: 5));
      workspace.cancelMaintenance();
      expect((await pending.timeout(const Duration(seconds: 2))).lastUpdateAt, isNull);
      late.complete();
      policy.mode = NetworkMode.local;
      await workspace.runMaintenanceNow();
      expect(updated, ['b1']);
      expect(await workspace.downloads(), isEmpty);
      for (final book in await workspace.library()) {
        expect(await workspace.chapters(book.id), hasLength(1));
      }
    });
  });

  test('测试连接不留授权，任一存储单独存在都不能授权访问', () async {
    await workspace.testRemoteServer(_config());
    expect(requests, hasLength(1));
    expect(await vault.list(), isEmpty);
    expect(await workspace.remoteServers(), isEmpty);
    await vault.save(_config());
    await expectLater(workspace.browseRemote(_instance), throwsA(isA<MangaRemoteException>()));
    await workspace.saveRemoteServer(_config());
    await vault.remove(_instance);
    await expectLater(workspace.browseRemote(_instance), throwsA(isA<MangaRemoteException>()));
    await expectLater(
      workspace.saveRemoteServer(_config(host: 'other.example.org')),
      throwsA(isA<MangaRemoteException>()),
    );
    expect(requests, hasLength(1));
  });

  test('同实例不可换地址或接口，改名保留目录和缓存，换凭据丢弃旧授权会话', () async {
    final book = await seed();
    final initial = (await workspace.editRemoteServer(_instance))!;
    await expectLater(
      workspace.saveRemoteServer(_config(host: 'other.example.org')),
      throwsA(isA<MangaRemoteException>()),
    );
    await expectLater(workspace.saveRemoteServer(_config(useRest: true)), throwsA(isA<MangaRemoteException>()));
    expect((await vault.read(_instance))?.origin, initial.origin);
    final session = await workspace.openChapter(book.chapter);
    await readPage(book.chapter);
    final count = requests.length;
    await workspace.saveRemoteServer(_config(name: '新名称'));
    expect((await workspace.remoteServers()).single.displayName, '新名称');
    expect((await vault.read(_instance))?.cacheId, initial.cacheId);
    expect(await vault.readLink(_instance, book.key, cacheId: initial.cacheId), initial.origin);
    await readPage(book.chapter);
    expect(requests, hasLength(count));
    await workspace.saveRemoteServer(_config(secret: 'replacement-token'));
    final replacement = (await vault.read(_instance))!;
    expect(replacement.cacheId, isNot(initial.cacheId));
    expect(await vault.readLink(_instance, book.key, cacheId: replacement.cacheId), isNull);
    await expectLater(readPage(book.chapter), throwsA(isA<MangaRemoteException>()));
    await session.onClose!();
    await readPage(book.chapter);
    expect(requests.last.headers['authorization'], 'Bearer replacement-token');
    expect(requests.last.url.path, '/book');
  });

  test('自动刷新和预取受仅本机约束，手动刷新成功，删除后解绑且无法复用旧编号', () async {
    final book = await seed();
    final blocked = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.restricted));
    final count = requests.length;
    await expectLater(workspace.browseRemote(_instance, query: '书' * 513), throwsA(isA<MangaRemoteException>()));
    await expectLater(workspace.refreshRemoteManga(book.manga, automatic: true), blocked);
    await expectLater(workspace.openReaderPage(book.chapter, 0, mangaLocalRequest(MangaPurpose.prefetch)), blocked);
    expect(requests, hasLength(count));
    await workspace.refreshRemoteManga(book.manga);
    expect(requests.length, greaterThan(count));
    await workspace.removeRemoteServer(_instance);
    expect(await vault.list(), isEmpty);
    expect(await workspace.remoteServers(), isEmpty);
    expect(await workspace.chapters(book.manga), hasLength(1));
    await expectLater(workspace.saveRemoteServer(_config()), throwsStateError);
    expect(await vault.list(), isEmpty);
  });

  test('删除图源并重开后，离线章保留在线页序与修订号，阅读不访问私服', () async {
    final book = await seed();
    final online = await workspace.openChapter(book.chapter);
    await online.onClose!();
    await workspace.enqueueDownloads([book.chapter]);
    await workspace
        .watchDownloads()
        .firstWhere((tasks) => tasks.singleOrNull?.status == MangaDownloadStatus.published)
        .timeout(const Duration(seconds: 10));
    await workspace.removeRemoteServer(_instance);
    await workspace.close();
    requests.clear();
    await open();
    final offline = await workspace.openChapter(book.chapter);
    expect(offline.revision, online.revision);
    expect(offline.pages, hasLength(online.pages.length));
    await readPage(book.chapter);
    await offline.onClose!();
    expect(requests, isEmpty);
    expect(await vault.list(), isEmpty);
  });

  test('清除漫画数据时取消请求并拒绝迟到的目录', () async {
    await workspace.saveRemoteServer(_config());
    final inFlight = Completer<void>();
    final lateResponse = Completer<void>();
    beforeResponse = () {
      inFlight.complete();
      return lateResponse.future;
    };
    final pending = expectLater(workspace.browseRemote(_instance), throwsA(isA<MangaRemoteException>()));
    await inFlight.future;
    final clearing = workspace.clearData();
    await Future<void>.delayed(Duration.zero);
    lateResponse.complete();
    await clearing;
    await pending;
    expect(await vault.list(), isEmpty);
    expect(await root.exists(), isFalse);
  });

  test('OPDS 归档直接开页、越界、隐身会话逐次归还临时副本，重开可按授权目录继续读', () async {
    archive = true;
    final book = await seed();
    await workspace.close();
    await open();
    final handle = await workspace.openReaderPage(
      book.chapter,
      0,
      mangaLocalRequest(MangaPurpose.read, incognito: true),
    );
    await handle.close();
    expect(await transient(), isEmpty);
    await expectLater(
      workspace.openReaderPage(book.chapter, 100, mangaLocalRequest(MangaPurpose.read)),
      throwsRangeError,
    );
    expect(await transient(), isEmpty);
    final session = await workspace.openChapter(book.chapter, incognito: true);
    expect(await transient(), isNotEmpty);
    await readPage(book.chapter);
    await session.onClose!();
    expect(await transient(), isEmpty);
  });
}
