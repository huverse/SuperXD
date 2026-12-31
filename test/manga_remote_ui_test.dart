import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/device/manga_challenge_bridge.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_source_vault.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/download/toolbox_download_manager.dart';
import 'package:superxd/toolbox/manga/manga_browse_view.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/manga_share_sheet.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_viewport.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_resource_manager.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';
import 'package:superxd/toolbox/toolbox_store.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

const _name = '合成书库';
const _title = '远端星图';
const _origin = 'https://books.example.org';
const _key = 'synthetic-key';
const _thumbnail = '/api/v1/series/s1/thumbnail';

Finder _sourceActions(String id) => find.descendant(of: find.byKey(ValueKey(id)), matching: find.byTooltip('图源操作'));

class _Sessions extends MapView<String, String> {
  _Sessions() : super({});

  final writes = <String>[];
  final deletes = <String>[];

  @override
  String? remove(Object? key) {
    if (key is String && key.startsWith('session.')) deletes.add(key);
    return super.remove(key);
  }

  @override
  void operator []=(String key, String value) {
    if (key.startsWith('session.')) writes.add(key);
    super[key] = value;
  }
}

class _Network implements NetworkPolicy {
  NetworkMode mode = NetworkMode.online;

  @override
  bool allows(NetworkService service) => networkModeAllows(mode, service);
}

http.Response _json(Object value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), 200, headers: {'content-type': 'application/json'});

// 只有服务端和平台凭据库用替身。页面经过真实工作区、SQLite、调度器及原生解码。
class _Komga {
  final page = File('test/fixtures/manga_native/page.png').readAsBytesSync();
  final requests = <http.Request>[];
  String chapterName = '第一话 起航';
  int chapters = 1;
  bool failPage = false;
  bool paged = false, failDetail = false;
  String? verifyPath;
  Completer<void>? holdPage;
  Completer<void>? holdCatalog;
  int images = 0;

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    if (request.method != 'GET' || request.headers['X-API-Key'] != _key) return http.Response('', 401);
    if (request.url.path == verifyPath) return http.Response('', 403, headers: {'cf-mitigated': 'challenge'});
    switch (request.url.path) {
      case '/api/v1/series':
        await holdCatalog?.future;
        final next = paged && request.url.queryParameters['page'] == '1';
        return _json({
          'content': [
            {'id': 's1', 'name': next ? '续页星图' : _title},
          ],
          'last': !paged || next,
        });
      case '/api/v1/series/s1':
        if (failDetail) return http.Response('', 500);
        return _json({'id': 's1', 'name': _title});
      case _thumbnail:
        return http.Response.bytes(page, 200, headers: {'content-type': 'image/png'});
      case '/api/v1/series/s1/books':
        return _json({
          'content': [
            for (var index = 1; index <= chapters; index++)
              {
                'id': 'b$index',
                'name': index == 1 ? chapterName : '第$index话',
                'number': index,
                'media': {'pagesCount': 1},
              },
          ],
          'last': true,
        });
      case '/api/v1/books/b1/pages':
      case '/api/v1/books/b2/pages':
        return _json([
          {'number': 1},
        ]);
      case '/api/v1/books/b1/pages/1':
      case '/api/v1/books/b2/pages/1':
        images++;
        await holdPage?.future;
        if (failPage) return http.Response('', 503);
        return http.Response.bytes(page, 200, headers: {'content-type': 'image/png'});
      default:
        return http.Response('', 404);
    }
  }

  void release() {
    holdPage?.complete();
    holdPage = null;
    holdCatalog?.complete();
    holdCatalog = null;
  }
}

extension on WidgetTester {
  bool selected(String label) =>
      widget<CampusSwitchTile>(find.ancestor(of: find.text(label), matching: find.byType(CampusSwitchTile))).value;

  bool settingEnabled(String label) => widget<Switch>(find.descendant(
    of: find.widgetWithText(CampusSettingRow, label), matching: find.byType(Switch),
  )).value;

  Future<void> enter(String label, String value) async {
    final field = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && (widget.decoration?.labelText == label || widget.decoration?.hintText == label),
    );
    await see(field);
    await ensureVisible(field);
    await enterText(field, value);
    await pump();
  }
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late Directory root;
  late Directory manga;
  late ToolboxRuntime runtime;
  late MemoryMangaRemoteVault vault;
  late _Sessions sessions;
  late _Komga server;
  late _Network network;
  late FakeTransfer transfer;
  late MangaWorkspacePort workspace;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-remote-ui-');
    addTearDown(() => root.delete(recursive: true));
    final cache = await Directory(p.join(root.path, 'cache')).create();
    messenger.setMockMethodCallHandler(paths, (_) async => cache.path);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final base = await Directory(p.join(root.path, 'toolbox')).create();
    manga = Directory(p.join(base.path, 'manga'));
    final store = await ToolboxStore.open(p.join(base.path, 'toolbox.db'));
    transfer = FakeTransfer();
    final downloads = ToolboxDownloadManager(
      store: store,
      transfer: transfer,
      publisher: FakePublisher(),
      directory: Directory(p.join(base.path, 'downloads')),
      resources: ToolboxResourceManager(
        directory: Directory(p.join(base.path, 'resources')),
        store: store,
        specifications: const {},
      ),
    );
    await downloads.initialize();
    sessions = _Sessions();
    server = _Komga();
    network = _Network();
    vault = MemoryMangaRemoteVault();
    runtime = ToolboxRuntime.testing(
      catalog: toolboxCatalog,
      store: store,
      downloads: downloads,
      base: base,
      mangaChallengeBridge: DeviceMangaChallengeBridge(network: network),
      openMangaWorkspace: (base, {cacheDirectory}) => openMangaGatewayWorkspace(
        base,
        cacheDirectory: cacheDirectory,
        vault: vault,
        sourceVault: MemoryMangaSourceVault(sessions),
        client: MockClient(server.handle),
        network: network,
      ),
    );
    workspace = (await runtime.service<MangaService>('manga')).workspace;
  });

  void checkPage(String description, WidgetTesterCallback check) {
    testWidgets(description, (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      try {
        await check(tester);
      } finally {
        server.release();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.resolve(runtime.close());
      }
    });
  }

  Future<void> open(WidgetTester tester, {bool largeText = false}) => tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(largeText ? 1.3 : 1)),
        child: child!,
      ),
      home: Builder(builder: runtime.module('manga')!.builder!),
    ),
  );

  Future<void> addSource(WidgetTester tester) async {
    await tester.tapWhenReady(find.text('浏览'));
    await tester.tapWhenReady(find.text('添加自托管服务'));
    await tester.see(find.text('Suwayomi'));
    await tester.tapWhenReady(find.text('Komga'));
    await tester.enter('显示名称', _name);
    await tester.enter('服务地址', _origin);
    await tester.tapWhenReady(find.text('无需认证'));
    await tester.tapWhenReady(find.text('API Key'));
    await tester.enter('API Key', _key);
  }

  Future<String> savedSource(WidgetTester tester) async {
    // 编辑器退出前显示名称仍在输入框中，等浏览列表读到新行再取实例编号。
    await tester.see(find.descendant(of: find.byType(MangaBrowseView), matching: find.text(_name)));
    final id = (await tester.resolve(vault.list())).single.instanceId;
    await tester.see(_sourceActions(id));
    return id;
  }

  Future<void> importBook(WidgetTester tester) async {
    await tester.resolve(workspace.importImages(
      [File('test/fixtures/manga_native/page.png')], title: '本机星海', chapterName: '第一话',
    ));
  }

  checkPage('本地图源默认三列，切换列表和全局搜源都沿用真实封面与收藏状态', (tester) async {
    await importBook(tester);
    final book = (await tester.resolve(workspace.library())).single;
    expect(book.coverPath, isNotNull);
    await open(tester);
    await tester.tapWhenReady(find.text('浏览'));
    await tester.tapWhenReady(find.text('本地图源'));
    final cover = find.byType(MangaCoverTile);
    await tester.see(find.text('已在书架'));
    expect(tester.widget<MangaCoverTile>(cover).path, book.coverPath);
    expect(tester.widget<MangaCoverTile>(cover).title, book.title);
    expect(find.bySemanticsLabel('${book.title}，已在书架'), findsOneWidget);
    expect(tester.getSize(cover).aspectRatio, closeTo(2 / 3, .001));
    final delegate = tester.widget<SliverGrid>(find.byType(SliverGrid)).gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(delegate.crossAxisCount, 3);
    expect(find.byIcon(CampusIcons.search), findsOneWidget);
    expect(find.text('加入书架'), findsNothing);
    await tester.tapWhenReady(find.byTooltip('切换列表'));
    await tester.see(find.text(book.title));
    expect(tester.getSize(cover), const Size(44, 66));
    expect(tester.widget<MangaCoverTile>(cover).path, book.coverPath);
    expect(find.text('已在书架'), findsOneWidget);
    await tester.tapWhenReady(find.byTooltip('切换网格'));
    await tester.see(find.byType(SliverGrid));
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.tapWhenReady(find.byTooltip('全局搜源'));
    await tester.enter('搜索漫画', book.title);
    await tester.tapWhenReady(find.byTooltip('搜索'));
    await tester.see(find.text('已在书架'));
    expect(tester.getSize(cover), const Size(44, 66));
    expect(tester.widget<MangaCoverTile>(cover).path, book.coverPath);
    expect(server.requests, isEmpty);
  });

  checkPage('历史行点正文直接续读最近章节，尾槽仅有更多菜单', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    await importBook(tester);
    final id = (await tester.resolve(workspace.library())).single.id;
    final chapter = (await tester.resolve(workspace.chapters(id))).single;
    final session = await tester.resolve(workspace.openChapter(chapter.id));
    await tester.resolve(workspace.commitReadingProgress(MangaReaderProgressCommit(
      chapterId: chapter.id,
      anchor: MangaChapterAnchor(pageIndex: 0, revision: session.revision, sequence: 1),
      readAt: DateTime.now().toUtc().millisecondsSinceEpoch,
      readDuration: 1200,
    )));
    if (session.onClose case final close?) await tester.resolve(close());
    await tester.resolve(workspace.saveReaderPreferences(const MangaReaderPreferences(keepScreenOn: false)));
    await open(tester, largeText: true);
    await tester.tapWhenReady(find.text('历史'));
    await tester.see(find.byTooltip('历史记录操作'));
    expect(find.byIcon(CampusIcons.resume), findsNothing);
    expect(find.byIcon(CampusIcons.delete), findsNothing);
    await tester.tapWhenReady(find.text('本机星海'));
    final viewport = find.byType(MangaReaderViewport);
    await tester.see(viewport);
    expect(tester.widget<MangaReaderViewport>(viewport).controller.session?.chapter.id, chapter.id);
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.see(find.byTooltip('历史记录操作'));
  });

  checkPage('书架只有一本时分享面板按内容收紧', (tester) async {
    await importBook(tester);
    await open(tester);
    await tester.tapWhenReady(find.text('更多'));
    await tester.tapWhenReady(find.text('公开书单分享'));
    await tester.see(find.text('本机星海'));
    expect(tester.getSize(find.byType(MangaShareListSheet)).height, lessThan(360));
    await tester.tapWhenReady(find.text('本机星海'));
    await tester.see(find.textContaining('已选 1 / 20'));
    expect(tester.getSize(find.byType(MangaShareListSheet)).height, lessThan(360));
  });

  checkPage('填写图源时不外发，点击连接并保存后可搜索、加入书架并同步章节', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await open(tester);
    await addSource(tester);
    expect(server.requests, isEmpty);
    expect(await tester.resolve(vault.list()), isEmpty);
    await tester.tapWhenReady(find.text('连接并保存'));
    final instanceId = await savedSource(tester);
    final config = (await tester.resolve(vault.read(instanceId)))!;
    expect(config.allowPrivateNetwork, isFalse);
    expect(config.secret, _key);
    expect(find.textContaining(_origin), findsNothing);
    expect(find.textContaining(_key), findsNothing);
    await tester.tapWhenReady(find.text(_name));
    await tester.see(find.text(_title));
    await tester.enter('搜索漫画', '星图');
    await tester.tapWhenReady(find.byTooltip('搜索'));
    await tester.until(() => server.requests.any((r) => r.url.queryParameters['search'] == '星图'), '目录按关键词请求');
    await tester.tapWhenReady(find.text('加入书架'));
    await tester.see(find.text('已加入书架'));
    expect(find.text('已在书架'), findsOneWidget);
    expect(find.text('加入书架'), findsNothing);
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.tapWhenReady(find.text(_name));
    await tester.see(find.text('已在书架'));
    await tester.tapWhenReady(find.byTooltip('切换网格'));
    await tester.see(find.text('已在书架'));
    expect(find.byTooltip('加入书架'), findsNothing);
    final book = (await tester.resolve(workspace.library())).single;
    expect(book.title, _title);
    expect(File(book.coverPath!).existsSync(), isTrue);
    expect(tester.widget<MangaRemoteCover>(find.byType(MangaRemoteCover)).localPath, book.coverPath);
    expect((await tester.resolve(workspace.chapters(book.id))).single.name, server.chapterName);
    expect(server.images, 0);
  });

  checkPage('窄屏大字直接开启局域网 HTTP 并保存，编辑保留凭据，删除须确认', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.physicalSize = const Size(360, 730);
    await open(tester, largeText: true);
    await addSource(tester);
    await tester.enter('服务地址', 'http://192.168.1.20:25600');
    expect(tester.widget<TextField>(find.byType(TextField).last).controller!.text, isEmpty);
    expect(find.text('地址已更改，请重新填写'), findsOneWidget);
    await tester.enter('API Key', _key);
    final allowPrivate = find.text('允许局域网访问');
    expect(find.textContaining('HTTP 会明文传输'), findsOneWidget);
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.see(allowPrivate);
    expect(tester.selected('允许局域网访问'), isFalse);
    expect(find.text('同意连接'), findsNothing);
    expect(server.requests, isEmpty);
    await tester.tapWhenReady(allowPrivate);
    expect(tester.selected('允许局域网访问'), isTrue);
    expect(server.requests, isEmpty);
    await tester.tapWhenReady(find.text('连接并保存'));
    final id = await savedSource(tester);
    expect(server.requests.single.url.origin, 'http://192.168.1.20:25600');
    expect((await tester.resolve(vault.read(id)))!.allowPrivateNetwork, isTrue);
    await tester.tapWhenReady(_sourceActions(id));
    await tester.tapWhenReady(find.text('编辑图源'));
    await tester.enter('显示名称', '私有书库');
    expect(tester.widget<TextField>(find.byType(TextField).last).obscureText, isTrue);
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.see(find.descendant(of: find.byKey(ValueKey(id)), matching: find.text('私有书库')));
    await tester.see(_sourceActions(id));
    expect((await tester.resolve(vault.read(id)))!.secret, _key);
    await tester.tapWhenReady(_sourceActions(id));
    await tester.tapWhenReady(find.text('删除图源'));
    await tester.tapWhenReady(find.text('取消'));
    expect(await tester.resolve(vault.read(id)), isNotNull);
    await tester.tapWhenReady(_sourceActions(id));
    await tester.tapWhenReady(find.text('删除图源'));
    await tester.tapWhenReady(find.text('删除'));
    await tester.until(() => find.text('私有书库').evaluate().isEmpty, '等待图源删除');
    expect(await tester.resolve(vault.read(id)), isNull);
    expect(await tester.resolve(workspace.remoteServers()), isEmpty);
  });

  Future<void> register() async {
    const instance = 'synthetic-komga';
    await workspace.saveRemoteServer(
      MangaRemoteServerConfig(
        instanceId: instance,
        kind: MangaRemoteKind.komga,
        displayName: _name,
        origin: Uri.parse(_origin),
        authKind: MangaRemoteAuthKind.apiKey,
        secret: _key,
      ),
    );
  }

  Future<int> seed() async {
    await register();
    final instance = (await workspace.remoteServers()).single.instanceId;
    final catalog = await workspace.browseRemote(instance);
    return workspace.syncRemoteManga(instance, catalog.items.single);
  }

  Future<void> downloadChapter(WidgetTester tester, int id) async {
    final published = workspace.watchDownloads().firstWhere(
      (tasks) => tasks.any((task) => task.chapterId == id && task.status == MangaDownloadStatus.published),
    );
    await tester.resolve(workspace.enqueueDownloads([id]));
    await tester.resolve(published);
  }

  Future<String> renderedCover(WidgetTester tester) async {
    final cover = find.byType(MangaRemoteCover);
    final image = find.descendant(of: cover, matching: find.byType(RawImage));
    await tester.until(() => tester.widgetList<RawImage>(image).any((i) => i.image != null), '远端缩略图已解码上屏');
    final path = tester.widget<MangaCover>(find.descendant(of: cover, matching: find.byType(MangaCover))).path!;
    expect(File(path).existsSync(), isTrue);
    return path;
  }

  checkPage('远端目录列表、网格和全局搜源显示同一张已认证的封面', (tester) async {
    await tester.resolve(register());
    await open(tester);
    await tester.tapWhenReady(find.text('浏览'));
    await tester.tapWhenReady(find.text(_name));
    final path = await renderedCover(tester);
    await tester.tapWhenReady(find.byTooltip('切换网格'));
    await tester.see(find.byType(SliverGrid));
    expect(await renderedCover(tester), path);
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.tapWhenReady(find.byTooltip('全局搜源'));
    await tester.enter('搜索漫画', '星图');
    await tester.tapWhenReady(find.byTooltip('搜索'));
    await tester.see(find.text(_title));
    expect(await renderedCover(tester), path);
    final request = server.requests.singleWhere((r) => r.url.path == _thumbnail);
    expect(request.headers['X-API-Key'], _key);
  });

  checkPage('仅本机手动浏览仍可取封面，无痕缩略图上屏且不写缓存', (tester) async {
    await tester.resolve(register());
    network.mode = NetworkMode.local;
    await tester.resolve(workspace.saveReaderPreferences(const MangaReaderPreferences(incognito: true)));
    await open(tester);
    await tester.tapWhenReady(find.text('浏览'));
    await tester.tapWhenReady(find.text(_name));
    await tester.see(find.text(_title));
    final cover = find.byType(MangaRemoteCover);
    final image = find.descendant(of: cover, matching: find.byType(RawImage));
    await tester.until(() => tester.widgetList<RawImage>(image).any((i) => i.image != null), '无痕封面已解码上屏');
    expect(tester.widget<MangaCover>(find.descendant(of: cover, matching: find.byType(MangaCover))).path, isNull);
    expect((await tester.resolve(workspace.storageBreakdown())).coverCacheBytes, 0);
    expect(server.requests.where((r) => r.url.path == _thumbnail), hasLength(1));
  });

  checkPage('仅限已下载时不联网取封面，恢复后可重新加载', (tester) async {
    await tester.resolve(register());
    final prefs = await tester.resolve(workspace.preferences());
    await tester.resolve(workspace.savePreferences(prefs.copyWith(downloadedOnly: true)));
    await open(tester);
    await tester.tapWhenReady(find.text('浏览'));
    await tester.tapWhenReady(find.text(_name));
    await tester.see(find.text(_title));
    final cover = tester.widget<MangaRemoteCover>(find.byType(MangaRemoteCover));
    expect(await tester.resolve(workspace.resolveRemoteCover(cover.instanceId!, cover.remote!)), isNull);
    expect(server.requests.where((r) => r.url.path == _thumbnail), isEmpty);
    await tester.resolve(workspace.savePreferences(prefs));
    await tester.tapWhenReady(find.byTooltip('搜索'));
    await renderedCover(tester);
    expect(server.requests.where((r) => r.url.path == _thumbnail), hasLength(1));
  });

  checkPage('仅限已下载时，桌面和历史续读均不请求未下载章及相邻页', (tester) async {
    server.chapters = 2;
    final book = await tester.resolve(seed());
    final chapters = await tester.resolve(workspace.chapters(book));
    final first = chapters.singleWhere((c) => c.name == server.chapterName);
    final second = chapters.singleWhere((c) => c.name == '第2话');
    final session = await tester.resolve(workspace.openChapter(second.id));
    await tester.resolve(workspace.commitReadingProgress(MangaReaderProgressCommit(
      chapterId: second.id,
      anchor: MangaChapterAnchor(pageIndex: 0, revision: session.revision, sequence: 1),
      readAt: DateTime.now().toUtc().millisecondsSinceEpoch,
      readDuration: 1200,
    )));
    if (session.onClose case final close?) await tester.resolve(close());
    await downloadChapter(tester, first.id);
    await tester.resolve(workspace.saveReaderPreferences(const MangaReaderPreferences(keepScreenOn: false)));
    final prefs = await tester.resolve(workspace.preferences());
    await tester.resolve(workspace.savePreferences(prefs.copyWith(downloadedOnly: true)));
    server.requests.clear();
    expect((await tester.resolve(workspace.history())).single.chapterId, second.id);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaPage(runtime: runtime, resumeReading: true),
    ));
    final viewport = find.byType(MangaReaderViewport);
    await tester.see(viewport);
    final reader = tester.widget<MangaReaderViewport>(viewport).controller;
    expect(reader.session?.chapter.id, first.id);
    expect(reader.session?.next, isNull);
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.until(() => reader.session == null, '退出阅读后释放离线副本');
    await tester.tapWhenReady(find.text('历史'));
    await tester.see(find.byTooltip('历史记录操作'));
    await tester.resolve(workspace.deleteOfflineChapter(first.id));
    await tester.tapWhenReady(find.text(_title));
    await tester.see(find.text('暂无可读的离线章节'));
    expect(viewport, findsNothing);
    expect(server.requests, isEmpty);
  });

  checkPage('远端窄屏大字网格可从详情移出，再原地入架', (tester) async {
    tester.view.physicalSize = const Size(360, 730);
    await tester.resolve(seed());
    await open(tester, largeText: true);
    await tester.tapWhenReady(find.text('浏览'));
    await tester.tapWhenReady(find.text(_name));
    await tester.see(find.text('已在书架'));
    await tester.tapWhenReady(find.byTooltip('切换网格'));
    await tester.tapWhenReady(find.text(_title));
    await tester.tapWhenReady(find.text('已入架'));
    await tester.tapWhenReady(find.text('移出'));
    await tester.see(find.text('加入书架'));
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.see(find.byTooltip('加入书架'));
    expect(find.text('已在书架'), findsNothing);
    expect(find.bySemanticsLabel('$_title，已在书架'), findsNothing);
    await tester.tapWhenReady(find.byTooltip('加入书架'));
    await tester.see(find.text('已在书架'));
    expect(find.bySemanticsLabel('$_title，已在书架'), findsOneWidget);
    await tester.tapWhenReady(find.byTooltip('切换列表'));
    await tester.see(find.text('已在书架'));
    expect((await tester.resolve(workspace.library())).single.title, _title);
  });

  checkPage('详情下拉刷新保留章节身份，下载自动更新标识，确认前后核对离线文件', (tester) async {
    final book = await tester.resolve(seed());
    final id = (await tester.resolve(workspace.chapters(book))).single.id;
    await open(tester);
    await tester.tapWhenReady(find.byType(MangaCoverTile));
    await tester.see(find.text(server.chapterName));
    server.chapterName = '第一话 归航';
    await tester.dragFrom(const Offset(145, 192), const Offset(0, 345));
    await tester.see(find.text(server.chapterName));
    expect((await tester.resolve(workspace.chapters(book))).single.id, id);
    await tester.tapWhenReady(find.byTooltip('下载'));
    await tester.see(find.byTooltip('已离线'));
    expect(await tester.resolve(workspace.offlineChapterIds(book)), {id});
    expect(transfer.enqueueCount, 0);
    expect(server.images, 1);
    final cbz = Directory(p.join(manga.path, 'offline')).listSync(recursive: true).whereType<File>().single;
    expect(cbz.path, endsWith('.cbz'));
    await tester.tapWhenReady(find.byTooltip('已离线'));
    await tester.tapWhenReady(find.text('删除离线'));
    await tester.tapWhenReady(find.text('取消'));
    expect(cbz.existsSync(), isTrue);
    await tester.tapWhenReady(find.byTooltip('已离线'));
    await tester.tapWhenReady(find.text('删除离线'));
    await tester.tapWhenReady(find.text('删除'));
    await tester.see(find.byTooltip('下载'));
    expect(await tester.resolve(workspace.offlineChapterIds(book)), isEmpty);
    expect(cbz.existsSync(), isFalse);
    expect((await tester.resolve(workspace.chapters(book))).single.id, id);
  });

  checkPage('图源移除后详情禁止刷新与下载，混选仅删除已离线章，保留另一章的选择和书签', (tester) async {
    server.chapters = 2;
    final book = await tester.resolve(seed());
    final chapters = await tester.resolve(workspace.chapters(book));
    final first = chapters.singleWhere((c) => c.name == server.chapterName);
    final second = chapters.singleWhere((c) => c.name == '第2话');
    await tester.resolve(workspace.setChapter(second.id, bookmark: true));
    await downloadChapter(tester, first.id);
    await tester.resolve(workspace.removeRemoteServer('synthetic-komga'));
    expect((await tester.resolve(workspace.manga(book)))!.remoteInstanceId, '');
    expect(await tester.resolve(workspace.offlineChapterIds(book)), {first.id});
    server.requests.clear();
    await open(tester);
    await tester.tapWhenReady(find.byType(MangaCoverTile));
    await tester.see(find.text(first.name));
    await tester.dragFrom(const Offset(145, 192), const Offset(0, 345));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tapWhenReady(find.byTooltip('漫画操作'));
    await tester.see(find.text('删除全书离线'));
    expect(find.text('刷新章节'), findsNothing);
    expect(find.text('网页打开'), findsNothing, reason: '服务内部书键不能当公开网址');
    await tester.binding.handlePopRoute();
    await tester.until(() => find.text('删除全书离线').evaluate().isEmpty, '关闭断源漫画操作菜单');
    await tester.longPress(find.text(first.name));
    await tester.see(find.byType(CampusBatchBar));
    await tester.tapWhenReady(find.text(second.name));
    CampusBatchBar bar() => tester.widget<CampusBatchBar>(find.byType(CampusBatchBar));
    expect(bar().count, 2);
    expect(bar().actions.map((item) => item.label), ['下载', '标已读', '标未读', '书签', '删除离线']);
    expect(bar().actions.first.onTap, isNull);
    expect(bar().actions.last.onTap, isNotNull);
    await tester.tapWhenReady(find.byTooltip('删除离线'));
    await tester.see(find.textContaining('删除所选中 1 章的离线副本，其余 1 章不受影响'));
    await tester.tapWhenReady(find.text('删除'));
    await tester.see(find.text('已删除离线副本'));
    expect(await tester.resolve(workspace.offlineChapterIds(book)), isEmpty);
    expect(bar().count, 1);
    expect(bar().actions[3].action, '取消书签');
    expect(bar().actions.first.onTap, isNull);
    expect(bar().actions.last.onTap, isNull);
    final remaining = await tester.resolve(workspace.chapters(book));
    expect(remaining.map((c) => c.id), chapters.map((c) => c.id));
    expect(remaining.singleWhere((c) => c.id == second.id).bookmark, isTrue);
    expect(server.requests, isEmpty);
  });

  checkPage('下载页暂停、继续、手动重试与清空已结束，离线文件仍可打开', (tester) async {
    final book = await tester.resolve(seed());
    await tester.resolve(workspace.saveModuleSettings(const MangaModuleSettings(downloadRetries: 0)));
    final id = (await tester.resolve(workspace.chapters(book))).single.id;
    await open(tester);
    await tester.tapWhenReady(find.text('更多'));
    await tester.tapWhenReady(find.text('下载队列'));
    await tester.see(find.text('暂无下载任务'));
    expect(find.text('去书架'), findsOneWidget);
    server.holdPage = Completer<void>();
    await tester.resolve(workspace.enqueueDownloads([id]));
    await tester.until(() => server.images == 1, '开始下载页图');
    await tester.see(find.text('0/1 页'));
    expect(find.text('下载中'), findsOneWidget);
    await tester.tapWhenReady(find.byTooltip('暂停'));
    await tester.see(find.byTooltip('继续'));
    expect((await tester.resolve(workspace.downloads())).single.status, MangaDownloadStatus.paused);
    server.release();
    server.failPage = true;
    await tester.tapWhenReady(find.byTooltip('继续'));
    await tester.see(find.byTooltip('重试'));
    expect(find.text('全部重试'), findsOneWidget);
    expect(server.images, 2);
    expect(await tester.resolve(workspace.offlineChapterIds(book)), isEmpty);
    server.failPage = false;
    await tester.tapWhenReady(find.byTooltip('重试'));
    await tester.tapWhenReady(find.text('重试下载'));
    await tester.see(find.text('已离线'));
    expect(find.text('1/1 页'), findsOneWidget);
    expect(find.text('已结束'), findsNothing, reason: '首次空快照后完成的章节保留原位');
    expect(server.images, 3);
    await tester.tapWhenReady(find.byTooltip('任务操作'));
    await tester.tapWhenReady(find.text('查看漫画'));
    await tester.see(find.byType(MangaDetailPage));
    expect(tester.widget<MangaDetailPage>(find.byType(MangaDetailPage)).mangaId, book);
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.see(find.text('已离线'));
    expect(find.text('已结束'), findsNothing);
    await tester.tapWhenReady(find.byTooltip('下载操作'));
    await tester.tapWhenReady(find.text('清空已结束'));
    await tester.tapWhenReady(find.text('清空'));
    await tester.see(find.text('暂无下载任务'));
    expect(await tester.resolve(workspace.downloads()), isEmpty);
    expect(await tester.resolve(workspace.offlineChapterIds(book)), {id});
    final chapter = await tester.resolve(workspace.openChapter(id));
    expect(chapter.pages, hasLength(1));
    if (chapter.onClose case final close?) await tester.resolve(close());
    expect(server.images, 3);
    await tester.tapWhenReady(find.text('去书架'));
    await tester.see(find.byType(MangaCoverTile));
  });

  checkPage('批量下载排除已读章节，任务能调序和取消', (tester) async {
    server.chapters = 3;
    final book = await tester.resolve(seed());
    final chapters = await tester.resolve(workspace.chapters(book));
    await tester.resolve(workspace.setChapter(chapters.singleWhere((c) => c.name == '第3话').id, read: true));
    server.failPage = true;
    await open(tester);
    await tester.tapWhenReady(find.byType(MangaCoverTile));
    await tester.tapWhenReady(find.byTooltip('下载未读章节'));
    await tester.tapWhenReady(find.text('全部未读'));
    await tester.see(find.textContaining('下载 2 章'));
    expect(await tester.resolve(workspace.downloads()), isEmpty);
    await tester.tapWhenReady(find.text('下载'));
    await tester.until(() => find.byTooltip('重试下载').evaluate().length == 2, '两章下载失败后等待手动重试');
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.tapWhenReady(find.text('更多'));
    await tester.tapWhenReady(find.text('下载队列'));
    await tester.see(find.text('第2话'));
    expect(find.text('第3话'), findsNothing);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(accessibleNavigation: true);
    await tester.pump();
    await tester.tapWhenReady(find.byTooltip('任务操作').first);
    expect(find.text('上移'), findsNothing);
    await tester.tapWhenReady(find.text('下移'));
    await tester.until(
      () => tester.getTopLeft(find.text('第2话')).dy < tester.getTopLeft(find.text(server.chapterName)).dy,
      '等待队列顺序改变',
    );
    await tester.tapWhenReady(find.byTooltip('任务操作').first);
    await tester.tapWhenReady(find.text('取消下载'));
    await tester.see(find.text('取消下载？'));
    await tester.tapWhenReady(find.text('取消下载'));
    await tester.see(find.text('已取消'));
    final tasks = await tester.resolve(workspace.downloads());
    expect(tasks, hasLength(2));
    expect(tasks.singleWhere((task) => task.status == MangaDownloadStatus.cancelled).chapterName, '第2话');
    expect(server.images, 4, reason: '两章各请求一次，503 各触发一次默认重试');
    expect(transfer.enqueueCount, 0);
  });

  checkPage('更多页进入下载设置，调整配额和 CBZ，读后删除仅在确认后开启', (tester) async {
    await open(tester);
    await tester.tapWhenReady(find.text('更多'));
    await tester.tapWhenReady(find.text('下载队列'));
    await tester.tapWhenReady(find.byTooltip('下载操作'));
    await tester.tapWhenReady(find.text('下载设置'));
    await tester.see(find.byType(MangaDownloadSettingsPage));
    await tester.see(find.text('配额上限'));
    await tester.tapWhenReady(find.text('2 GiB'));
    await tester.see(find.text('512 MiB'));
    for (final label in ['512 MiB', '1 GiB', '4 GiB', '8 GiB', '16 GiB']) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tapWhenReady(find.text('512 MiB'));
    await tester.until(() => find.text('2 GiB').evaluate().isEmpty, '等待配额写入完成');
    expect(tester.settingEnabled('保存为 CBZ'), isTrue);
    expect(tester.settingEnabled('读后删除'), isFalse);
    await tester.tapWhenReady(find.text('保存为 CBZ'));
    await tester.until(() => !tester.settingEnabled('保存为 CBZ'), '保存方式已更新');
    await tester.tapWhenReady(find.text('读后删除'));
    await tester.tapWhenReady(find.text('取消'));
    final prefs = await tester.resolve(workspace.downloadPreferences());
    expect(prefs.quotaBytes, 512 << 20);
    expect(prefs.saveAsCbz, isFalse);
    expect(prefs.deleteAfterRead, isFalse);
    await tester.tapWhenReady(find.text('读后删除'));
    await tester.tapWhenReady(find.text('开启'));
    await tester.until(() => tester.settingEnabled('读后删除'), '用户确认后才开启读后删除');
    expect((await tester.resolve(workspace.downloadPreferences())).deleteAfterRead, isTrue);
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.see(find.text('已用 0 B / 512 MiB'));
    expect(server.requests, isEmpty);
  });

  checkPage('新建自托管图源验证仅写入本次草稿编号，验证后完成连接和保存', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const channel = MethodChannel('superxd/manga_challenge');
    messenger.setMockMethodCallHandler(channel, (call) async {
      server.verifyPath = null;
      return {'completed': true, 'cookies': {'books.example.org': 'token=sample'}};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await open(tester);
    await addSource(tester);
    server.verifyPath = '/api/v1/series';
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.see(find.text('服务要求网页验证'));
    expect(sessions.writes, isEmpty);
    await tester.tapWhenReady(find.text('进行验证'));
    final id = await savedSource(tester);
    expect(sessions.writes, ['session.$id']);
    expect(server.requests, hasLength(2));
    expect(server.requests.last.headers['cookie'], 'token=sample');
  });

  Future<void> migration(WidgetTester tester) async {
    await tester.tapWhenReady(find.text('迁移'));
    await tester.tapWhenReady(find.text('本地'));
    await tester.tapWhenReady(find.text('本机星海'));
    await tester.see(find.text('按书名搜索'));
  }

  for (final expired in [false, true]) {
    checkPage('迁移预览验证后失败、重选、返回、锁定均不写入或清理${expired ? "过期" : "多域"}会话', (tester) async {
      const id = 'synthetic-komga';
      const channel = MethodChannel('superxd/manga_challenge');
      const chapters = '/api/v1/series/s1/books';
      await importBook(tester);
      await tester.resolve(register());
      final old = MangaChallengeSession.sanitize(
        rawCookies: {'books.example.org': 'account=old', 'images.example.org': 'image=other'},
        allowedHosts: {'books.example.org', 'images.example.org'},
        now: expired ? DateTime.now().subtract(const Duration(days: 2)) : null,
      )!;
      await tester.resolve(workspace.saveSourceSession(id, old));
      final original = sessions['session.$id'];
      sessions.writes.clear();
      sessions.deletes.clear();
      messenger.setMockMethodCallHandler(channel, (call) async {
        server.verifyPath = null;
        return {'completed': true, 'cookies': {'books.example.org': 'account=temporary'}};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await open(tester);
      await tester.tapWhenReady(find.text('浏览'));
      await migration(tester);
      await tester.tapWhenReady(find.text('按书名搜索'));
      await tester.see(find.text(_title));
      final requests = server.requests.where((r) => r.url.path == chapters);
      for (final fail in [true, false]) {
        server.verifyPath = chapters;
        server.failDetail = fail;
        await tester.tapWhenReady(find.text(_title));
        await tester.until(() => requests.length == (fail ? 2 : 4), '验证后使用临时会话');
        expect(requests.elementAt(fail ? 0 : 2).headers['cookie'], expired ? isNull : 'account=old');
        expect(requests.last.headers['cookie'], 'account=temporary');
        if (fail) {
          await tester.until(() => server.requests.any((r) => r.url.path == '/api/v1/series/s1'), '详情失败');
          await tester.pump(const Duration(seconds: 1));
        } else {
          await tester.tapWhenReady(find.text('重选').hitTestable());
          await tester.until(() => find.text('重选').evaluate().isEmpty, '回到候选列表');
        }
      }
      await tester.tapWhenReady(find.text(_title));
      await tester.see(find.text('迁移到此书'));
      expect(requests, hasLength(5));
      expect(requests.last.headers['cookie'], expired ? isNull : 'account=old');
      final service = await tester.resolve(runtime.service<MangaService>('manga'));
      service.mangaPinEnabled = true;
      service.reportAccess(workspace, unlocked: false);
      service.reportAccess(workspace, unlocked: null);
      await tester.see(find.text('按书名搜索'));
      await tester.tapWhenReady(find.byTooltip('返回'));
      expect(sessions.writes, isEmpty);
      expect(sessions.deletes, isEmpty);
      expect(sessions['session.$id'], original);
    });
  }

  for (final entry in ['目录', '全局搜源', '阅读器', '编辑图源', '迁移搜索', '迁移续页', '迁移预览']) {
    final migrating = entry.startsWith('迁移');
    for (final scenario in ['正常解锁', '恢复备份', '移除实例', '扩展变更', if (migrating) ...['取消', '再次锁定']]) {
      checkPage('$entry 验证在暂停时完成，PIN 超时后$scenario', (tester) async {
        const id = 'synthetic-komga';
        const channel = MethodChannel('superxd/manga_challenge');
        final change = tester.binding.handleAppLifecycleStateChanged;
        change(AppLifecycleState.resumed);
        final result = Completer<Object>();
        var opens = 0;
        messenger.setMockMethodCallHandler(channel, (call) {
          opens++;
          return result.future;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        if (migrating) await importBook(tester);
        await tester.resolve(register());
        await tester.resolve(workspace.saveReaderPreferences(const MangaReaderPreferences(keepScreenOn: false)));
        await open(tester);
        await tester.tapWhenReady(find.text('浏览'));
        final service = await tester.resolve(runtime.service<MangaService>('manga'));
        await tester.resolve(workspace.setMangaPin('2468'));
        service.mangaPinEnabled = true;
        if (migrating) {
          await migration(tester);
          if (entry != '迁移搜索') {
            server.paged = entry == '迁移续页';
            await tester.tapWhenReady(find.text('按书名搜索'));
            await tester.see(find.text(_title));
            server.requests.clear();
          }
        } else if (entry == '全局搜源') {
          await tester.tapWhenReady(find.byTooltip('全局搜源'));
          await tester.enter('搜索漫画', '星图');
        } else if (entry == '阅读器') {
          await tester.tapWhenReady(find.text(_name));
          await tester.tapWhenReady(find.text(_title));
        } else if (entry == '编辑图源') {
          await tester.tapWhenReady(_sourceActions(id));
          await tester.tapWhenReady(find.text('编辑图源'));
        }
        final path = switch (entry) {
          '阅读器' => '/api/v1/books/b1/pages',
          '迁移预览' => '/api/v1/series/s1/books',
          _ => '/api/v1/series',
        };
        final requests = server.requests.where((r) => r.url.path == path);
        server.verifyPath = path;
        await tester.tapWhenReady(switch (entry) {
          '迁移搜索' => find.text('按书名搜索'),
          '迁移续页' => find.text('继续查找 · $_name'),
          '迁移预览' => find.text(_title),
          '全局搜源' => find.byTooltip('搜索'),
          '阅读器' => find.text('开始阅读'),
          '编辑图源' => find.text('连接并保存'),
          _ => find.text(_name),
        });
        if (entry != '迁移预览' && entry != '迁移续页') await tester.tapWhenReady(find.text('进行验证'));
        await tester.until(() => opens == 1, '原生验证窗口已打开');

        void expectPending() {
          expect(sessions.writes, isEmpty);
          expect(requests, hasLength(1));
        }

        change(AppLifecycleState.inactive);
        change(AppLifecycleState.hidden);
        change(AppLifecycleState.paused);
        if (scenario == '再次锁定') {
          // 在验证回调等到首个解锁信号之前注册，确定性地抢在回前台重放之前再次锁定。
          unawaited(service.waitForChallengeUnlock().then((_) {
            service.reportAccess(workspace, unlocked: false);
            service.reportAccess(workspace, unlocked: null);
          }));
        }
        try {
          await tester.pump(const Duration(minutes: 2));
          server.verifyPath = null;
          result.complete({'completed': scenario != '取消', 'cookies': {'books.example.org': 'token=sample'}});
          await tester.pump();
          expectPending();
        } finally {
          change(AppLifecycleState.hidden);
          change(AppLifecycleState.inactive);
          change(AppLifecycleState.resumed);
        }
        await tester.see(find.text('漫画已锁定'));
        expect(service.mangaUnlocked, isFalse);
        expectPending();
        if (scenario == '恢复备份') service.refresh(restored: true);
        if (scenario == '移除实例') await tester.resolve(workspace.removeRemoteServer(id));
        if (scenario == '扩展变更') service.refreshExtensions();
        for (final digit in '2468'.split('')) {
          await tester.tap(find.text(digit));
          await tester.pump();
        }
        await tester.tapWhenReady(find.text('解锁'));
        await tester.until(() => service.mangaUnlocked, '通过 PIN');
        if (scenario == '正常解锁') {
          await tester.until(() => requests.length == 2, '重放验证前的请求');
          expect(requests.last.headers['cookie'], 'token=sample');
          expect(sessions.writes, entry == '迁移预览' ? isEmpty : ['session.$id']);
          if (entry == '迁移预览') await tester.see(find.text('迁移到此书'));
          if (entry == '迁移搜索') await tester.see(find.text(_title));
          if (entry == '迁移续页') await tester.see(find.text('续页星图'));
          expect(requests, hasLength(2));
          if (entry == '编辑图源') await tester.see(_sourceActions(id));
          if (entry == '阅读器') await tester.see(find.byType(MangaReaderViewport));
          if (entry == '目录' || entry == '全局搜源') await renderedCover(tester);
        } else {
          await tester.resolve(workspace.allSources());
          await tester.pump(const Duration(seconds: 1));
          expectPending();
        }
        expect(opens, 1);
      });
    }
  }

  checkPage('全局搜源可在验证窗口取消，完成后只重放要求验证的图源', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const channel = MethodChannel('superxd/manga_challenge');
    var opens = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (++opens == 1) return false;
      server.verifyPath = null;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.resolve(register());
    await open(tester);
    await tester.tapWhenReady(find.text('浏览'));
    await tester.tapWhenReady(find.byTooltip('全局搜源'));
    await tester.enter('搜索漫画', '星图');
    server.verifyPath = '/api/v1/series';
    await tester.tapWhenReady(find.byTooltip('搜索'));
    await tester.tapWhenReady(find.text('进行验证'));
    await tester.until(() => opens == 1, '验证窗口可取消');
    expect(find.text('图源需要验证'), findsNothing);
    expect(server.requests, hasLength(1));
    await tester.tapWhenReady(find.text('进行验证'));
    await tester.see(find.text(_title));
    expect(opens, 2);
    await renderedCover(tester);
    expect(server.requests.map((r) => r.url.path), ['/api/v1/series', '/api/v1/series', _thumbnail]);
    expect(server.requests[1].url, server.requests.first.url);
    expect(find.text('未找到漫画'), findsOneWidget);
    expect(await tester.resolve(workspace.library()), isEmpty);
  });

  checkPage('详情刷新直接打开失败地址，完成后重放并仅向允许的主机发送会话', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const channel = MethodChannel('superxd/manga_challenge');
    var opens = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      opens++;
      expect(call.arguments, {'targetUrl': server.requests.single.url.toString(), 'allowedHosts': ['books.example.org']});
      server.verifyPath = null;
      return {
        'completed': true,
        'cookies': {'books.example.org': 'token=sample', 'other.invalid': 'token=ignored'},
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.resolve(seed());
    await open(tester);
    await tester.tapWhenReady(find.byType(MangaCoverTile));
    await tester.tapWhenReady(find.byTooltip('漫画操作'));
    await tester.see(find.text('刷新章节'));
    expect(find.text('网页打开'), findsNothing, reason: 'Komga 书键不是公开的绝对地址');
    server.requests.clear();
    server.verifyPath = '/api/v1/series/s1/books';
    server.chapterName = '第一话 云间';
    await tester.tapWhenReady(find.text('刷新章节'));
    await tester.see(find.text(server.chapterName));
    expect(find.text('图源需要验证'), findsNothing);
    expect(opens, 1);
    expect(await tester.resolve(workspace.hasSourceSession('synthetic-komga')), isTrue);
    // 验证后只重放一次章节请求，随后在同一私服查缺失的封面。
    expect(server.requests.map((r) => r.url.path), [
      '/api/v1/series/s1/books', '/api/v1/series/s1/books', '/api/v1/series/s1', _thumbnail,
    ]);
    expect(server.requests.first.headers['cookie'], isNull);
    for (final request in server.requests.skip(1)) {
      expect(request.url.host, 'books.example.org');
      expect(request.headers['cookie'], 'token=sample');
    }
  });

  checkPage('图源验证会话可见，取消保留，确认仅清理本图源', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.resolve(register());
    const id = 'synthetic-komga';
    final session = MangaChallengeSession.sanitize(
      allowedHosts: {'books.example.org'},
      rawCookies: {'books.example.org': 'token=synthetic'},
    )!;
    await tester.resolve(workspace.saveSourceSession(id, session));
    await open(tester);
    await tester.tapWhenReady(find.text('浏览'));
    final saved = find.descendant(of: find.byKey(const ValueKey(id)), matching: find.bySemanticsLabel('已保存会话'));
    await tester.see(saved);
    await tester.tapWhenReady(_sourceActions(id));
    await tester.tapWhenReady(find.text('清除验证会话'));
    await tester.tapWhenReady(find.text('取消'));
    expect(await tester.resolve(workspace.hasSourceSession(id)), isTrue);
    await tester.see(saved);
    await tester.tapWhenReady(_sourceActions(id));
    await tester.tapWhenReady(find.text('清除验证会话'));
    await tester.tapWhenReady(find.text('清除'));
    await tester.see(find.text('验证会话已清除'));
    await tester.until(() => saved.evaluate().isEmpty, '清除后重读图源会话');
    expect(await tester.resolve(workspace.hasSourceSession(id)), isFalse);
    expect(await tester.resolve(vault.read(id)), isNotNull);
    expect(server.requests, isEmpty);
  });

  checkPage('目录、章节和可见页均需本人确认，回到前台后只重试原请求', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const channel = MethodChannel('superxd/manga_challenge');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final failure = server.requests.lastWhere((r) => r.url.path == server.verifyPath);
      expect(call.arguments, {'targetUrl': failure.url.toString(), 'allowedHosts': ['books.example.org']});
      calls.add(server.verifyPath!);
      server.verifyPath = null;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      Timer(const Duration(milliseconds: 100), () => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.resolve(register());
    await tester.resolve(workspace.saveReaderPreferences(const MangaReaderPreferences(keepScreenOn: false)));
    await open(tester);
    await tester.tapWhenReady(find.text('浏览'));
    Future<void> verify(String path) async {
      expect(calls, isNot(contains(path)));
      await tester.tapWhenReady(find.text('进行验证'));
      await tester.until(() => calls.contains(path), '本人确认图源');
      await tester.pump(const Duration(milliseconds: 500));
    }

    server.verifyPath = '/api/v1/series';
    await tester.tapWhenReady(find.text(_name));
    await verify('/api/v1/series');
    await tester.tapWhenReady(find.text(_title));
    server.verifyPath = '/api/v1/books/b1/pages';
    await tester.tapWhenReady(find.text('开始阅读'));
    await verify('/api/v1/books/b1/pages');
    final viewport = find.byType(MangaReaderViewport);
    await tester.see(viewport);
    const tile = MangaReaderTileSpec(source: (x: 0, y: 0, width: 32, height: 24));
    await tester.until(() => tester.widget<MangaReaderViewport>(viewport).controller.image(0, tile) != null, '验证后完整读完单页章节');
    expect(calls, hasLength(2));
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.see(find.text('重读'));
    await tester.resolve(workspace.saveReaderPreferences(const MangaReaderPreferences(keepScreenOn: false, incognito: true)));
    server.verifyPath = '/api/v1/books/b1/pages/1';
    await tester.tapWhenReady(find.text('重读'));
    await verify('/api/v1/books/b1/pages/1');
    await tester.until(() => tester.widget<MangaReaderViewport>(viewport).controller.image(0, tile) != null, '重试后生成可见纹理');
    expect(calls, hasLength(3));
    expect(server.requests.every((r) => !r.headers.containsKey('cookie')), isTrue);
  });

  checkPage('不入架直接在线阅读，清除数据同时清凭据、离线库、暂存和读图缓存', (tester) async {
    await tester.resolve(register());
    await tester.resolve(workspace.saveReaderPreferences(const MangaReaderPreferences(keepScreenOn: false)));
    await open(tester);
    await tester.tapWhenReady(find.text('浏览'));
    await tester.tapWhenReady(find.text(_name));
    final thumbnail = File(await renderedCover(tester));
    await tester.tapWhenReady(find.text(_title));
    await tester.tapWhenReady(find.text('开始阅读'));
    final viewport = find.byType(MangaReaderViewport);
    const tile = MangaReaderTileSpec(source: (x: 0, y: 0, width: 32, height: 24));
    await tester.until(
      () =>
          viewport.evaluate().isNotEmpty &&
          tester.widget<MangaReaderViewport>(viewport).controller.image(0, tile) != null,
      '在线页生成纹理',
    );
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.see(find.text('重读'));
    expect(await tester.resolve(workspace.library()), isEmpty);
    final pages = Directory(p.join(manga.path, 'cache', 'pages'));
    expect(pages.listSync(recursive: true).whereType<File>(), isNotEmpty);
    final book = (await tester.resolve(workspace.library(favorite: false))).single;
    final chapter = (await tester.resolve(workspace.chapters(book.id))).single;
    await tester.resolve(workspace.enqueueDownloads([chapter.id]));
    final offline = Directory(p.join(manga.path, 'offline'));
    await tester.until(
      () => offline.existsSync() && offline.listSync(recursive: true).any((f) => f.path.endsWith('.cbz')),
      '离线 CBZ 发布',
    );
    final publication = await tester.resolve(
      workspace.watchDownloads().firstWhere(
        (tasks) => tasks.any((task) => task.chapterId == chapter.id && task.status == MangaDownloadStatus.published),
      ),
    );
    expect(publication.single.bytes, greaterThan(0));
    final staging = File(p.join(manga.path, 'staging', 'interrupted.part'));
    staging.createSync(recursive: true);
    expect(await tester.resolve(vault.list()), hasLength(1));
    // 安全存储中可能有尚未绑定书目的签名链接，逐个删除实例并不能保证清空。
    final linkId = 'a' * 64;
    final link = Uri.parse('$_origin/opds?key=$_key');
    await tester.resolve(vault.saveLink('pending', linkId, link));
    expect(await tester.resolve(vault.readLink('pending', linkId)), link);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.resolve(runtime.clearData('manga'));
    expect(await tester.resolve(vault.list()), isEmpty);
    expect(await tester.resolve(vault.readLink('pending', linkId)), isNull);
    expect(manga.existsSync(), isFalse);
    expect(thumbnail.existsSync(), isFalse);
    expect(pages.existsSync(), isFalse);
    expect(offline.existsSync(), isFalse);
    expect(staging.existsSync(), isFalse);
    final reopened = (await tester.resolve(runtime.service<MangaService>('manga'))).workspace;
    expect(await tester.resolve(reopened.remoteServers()), isEmpty);
    expect(await tester.resolve(reopened.downloads()), isEmpty);
    expect(await tester.resolve(reopened.library(favorite: false)), isEmpty);
  });

  checkPage('自托管连接阶段可停止，草稿保留且未保存凭据', (tester) async {
    await open(tester);
    await addSource(tester);
    server.holdCatalog = Completer<void>();
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.see(find.text('停止'));
    expect(find.text('正在连接'), findsOneWidget);
    await tester.tapWhenReady(find.text('停止'));
    await tester.see(find.text('连接并保存'));
    expect(await tester.resolve(vault.list()), isEmpty);
    expect(find.text(_name), findsOneWidget);
  });

  checkPage('已有实例的验证会话只给临时探测，停止后保留原会话', (tester) async {
    await tester.resolve(register());
    const id = 'synthetic-komga';
    final session = MangaChallengeSession.sanitize(
      rawCookies: const {'books.example.org': 'token=initial'}, allowedHosts: const {'books.example.org'},
    )!;
    await tester.resolve(workspace.saveSourceSession(id, session));
    sessions.writes.clear();
    const channel = MethodChannel('superxd/manga_challenge');
    messenger.setMockMethodCallHandler(channel, (call) async {
      server.verifyPath = null;
      server.holdCatalog = Completer<void>();
      return {'completed': true, 'cookies': {'books.example.org': 'token=staged'}};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await open(tester);
    await tester.tapWhenReady(find.text('浏览'));
    await tester.tapWhenReady(_sourceActions(id));
    await tester.tapWhenReady(find.text('编辑图源'));
    server.verifyPath = '/api/v1/series';
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.tapWhenReady(find.text('进行验证'));
    await tester.until(() => server.requests.length == 2, '等待带临时会话的探测');
    expect(server.requests.last.headers['cookie'], 'token=staged');
    await tester.tapWhenReady(find.text('停止'));
    server.release();
    await tester.resolve(workspace.browseRemote(id));
    expect(server.requests.last.headers['cookie'], 'token=initial');
    expect(sessions.writes, isEmpty);
  });
}
