import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/app_anime_player.dart';
import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/anime/anime_syncplay_client.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/anime_offline_store.dart';
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/local/anime_tracker_vault.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/playground/playground_store.dart';
import 'package:superxd/router.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_discover_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_row.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_shell_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_page.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_service.dart';
import 'package:superxd/toolbox/cinema/cinema_shell.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'anime_app_ports.dart';
import 'anime_player_flow.dart' show FlowEngine;
import 'anime_shortcut_cases.dart' show AnimeTestGate;
import 'cinema_test.dart' show packageBytes;
import 'fixture_campus_gateway.dart';
import 'manga_ui_support.dart' show MangaWidgetTest;
import 'page_fixture_support.dart';
import 'toolbox_test_support.dart' show ToolboxFixture;

class _Policy extends ChangeNotifier implements NetworkPolicy {
  final blocked = <NetworkService>{};
  bool get listening => hasListeners;

  @override
  bool allows(NetworkService service) => !blocked.contains(service);

  void block(NetworkService service) {
    blocked.add(service);
    notifyListeners();
  }
}

// 仅允许测试内核请求工作区签发的真实回环租约，所有上游传输均由合成样本响应。
class _Loopback extends HttpOverrides {}

Future<http.Response> _readMedia(String uri) async {
  final url = Uri.parse(uri);
  expect(url.scheme, 'http');
  expect(url.host, '127.0.0.1');
  final client = IOClient(
    HttpOverrides.runWithHttpOverrides<HttpClient>(HttpClient.new, _Loopback())..findProxy = (_) => 'DIRECT',
  );
  try {
    final request = http.Request('GET', url)..followRedirects = false;
    return await client.send(request).then(http.Response.fromStream).timeout(const Duration(seconds: 5));
  } finally {
    client.close();
  }
}

Finder get _firstEpisode => find.byKey(const ValueKey((0, 0)));

class _App {
  _App(this.tester);

  final WidgetTester tester;
  final tools = ToolboxFixture();
  final policy = _Policy();
  final gate = AnimeTestGate(enabled: true);
  final credentials = MemoryAnimeSyncCredentialVault();
  final keys = MemoryAnimeSyncKeyVault();
  final paths = <String>[];
  final engines = <FlowEngine>[];
  final awake = <bool>[];
  final handles = <AnimeGatewayWorkspace>[];
  final write = Completer<http.Response>();
  final tracker = MemoryAnimeTrackerVault();

  http.Client createClient() => MockClient((request) async {
    paths.add(request.url.path);
    if (request.method == 'PUT' && request.url.path == '/v0/users/-/collections/-/episodes/4217') {
      return write.future;
    }
    return animeAppResponse(request);
  });

  int rules = 0;
  int bindings = 0;

  late final runtime = ToolboxRuntime.testing(
    catalog: toolboxCatalog,
    store: tools.store,
    downloads: tools.manager,
    base: Directory('${tools.directory.path}/toolbox'),
    features: gate,
    network: policy,
    cinemaRules: () async {
      rules++;
      return Uint8List.fromList(packageBytes());
    },
    openMangaWorkspace: (directory, {cacheDirectory}) => openMangaGatewayWorkspace(
      directory,
      cacheDirectory: cacheDirectory,
      vault: MemoryMangaRemoteVault(),
      network: null,
    ),
    openAnimeGatewayWorkspace: () async {
      final workspace = await openAnimeGatewayWorkspace(
        tools.directory,
        network: policy,
        trackerVault: tracker,
        syncCredentialVault: credentials,
        syncKeyVault: keys,
        createClient: createClient,
      );
      handles.add(workspace);
      return workspace;
    },
    bindAnimeUi: (workspace) {
      bindings++;
      return bindAnimeGatewayUi(workspace);
    },
    openAnimePlayer: (context, service, request) => openAnimePlayer(
      context,
      service,
      request,
      createEngine: (kind) {
        final engine = FlowEngine(kind);
        engines.add(engine);
        return engine;
      },
      setAwake: (on) async => awake.add(on),
    ),
  );

  AnimeService get service =>
      tester.widget<AnimeDiscoverView>(find.byType(AnimeDiscoverView, skipOffstage: false)).service;

  Future<void> show([CinemaMode mode = CinemaMode.anime]) => tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      home: CinemaShell(runtime: runtime, initialMode: mode),
    ),
  );

  Future<void> tab(String name) =>
      tester.tapWhenReady(find.descendant(of: find.byType(CampusNavigationBar), matching: find.text(name)));

  Future<void> selectEpisode() async {
    await show();
    await tester.see(find.text('合成新番'));
    expect(find.byType(AnimeShellPage), findsOneWidget);
    expect(bindings, 1);
    expect(rules, 0);
    await tester.resolve(installAnimeAppSource(service.ports));
    await tester.tapWhenReady(find.byKey(const ValueKey('bgm:42')));
    await tester.see(find.byType(AnimeDetailPage));
    await tester.see(find.text('合成简介'));
    // 详情的本机续播、离线和可用源读取独立于目录请求，主按钮就绪后再点按。
    await tester.see(find.byWidgetPredicate((widget) => widget is AnimeDetailPrimary && !widget.busy));
    await tester.tapWhenReady(find.text('搜源观看'));
    await selectSource();
    expect(paths, containsAllInOrder(['/p1/trending/subjects', '/p1/subjects/42', '/search', '/show/42']));
  }

  Future<void> selectSource() async {
    await tester.see(find.text('1项匹配'));
    await tester.tapWhenReady(find.text('合成新番').hitTestable().last);
    await tester.see(_firstEpisode);
    await tester.until(
      () => _firstEpisode.evaluate().isNotEmpty && tester.widget<Semantics>(_firstEpisode).properties.enabled == true,
      '等待首集分集归属就绪',
    );
    expect(tester.widget<Semantics>(_firstEpisode).properties.label, contains('第1集'));
    expect(find.descendant(of: _firstEpisode, matching: find.text('1')), findsOneWidget);
    expect(find.descendant(of: _firstEpisode, matching: find.byTooltip('第1集')), findsOneWidget);
  }

  Future<void> backToDiscover() async {
    await tester.tapWhenReady(find.byTooltip('关闭选源'));
    await tester.see(find.byType(AnimeDetailPage));
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.see(find.byType(AnimeDiscoverView));
  }

  Future<FlowEngine> play(Finder button) async {
    final index = engines.length;
    await tester.tapWhenReady(button);
    await tester.see(find.byType(AnimePlayerPage));
    await tester.until(() => engines.length > index && engines[index].currentUri != null, '等待工作区交付媒体');
    await tester.pump();
    expect(awake.last, isTrue);
    expect(engines[index].state.playing, isTrue);
    return engines[index];
  }

  Future<void> leavePlayer(FlowEngine engine) async {
    await tester.binding.handlePopRoute();
    await tester.until(() => engine.disposed && !awake.last, '等待内核和常亮释放');
    expect(find.byType(AnimePlayerPage), findsNothing);
  }

  Future<void> verifyClosed() async {
    await tester.until(() => !policy.listening, '等待页面主动释放最后一个工作区句柄');
    expect(handles, isNotEmpty);
    for (final handle in handles) {
      expect(() => handle.bangumi, throwsStateError);
      await tester.resolve(handle.close());
    }
    expect(engines.every((engine) => engine.disposed), isTrue);
    expect(awake.lastOrNull, isNot(true));
    expect(tester.takeException(), isNull);
  }
}

Future<void> _withApp(WidgetTester tester, Future<void> Function(_App) body) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(430, 920);
  addTearDown(tester.view.reset);
  const brightness = MethodChannel('github.com/aaassseee/screen_brightness');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    brightness,
    (call) async => call.method == 'getApplicationScreenBrightness' ? .5 : null,
  );
  addTearDown(() => messenger.setMockMethodCallHandler(brightness, null));
  final app = _App(tester);
  await tester.runAsync(app.tools.initialize);
  try {
    await body(app);
    await tester.pumpWidget(const SizedBox.shrink());
    await app.verifyClosed();
  } finally {
    if (!app.write.isCompleted) app.write.complete(http.Response('', 204));
    await tester.pumpWidget(const SizedBox.shrink());
    for (final handle in app.handles) {
      await tester.resolve(handle.close());
    }
    final manga = app.runtime.peekService<MangaService>(MangaService.serviceId);
    if (manga != null) await tester.resolve(manga.close());
    final normal = app.runtime.peekService<CinemaService>(CinemaService.serviceId);
    if (normal != null) await tester.resolve(normal.close());
    await app.gate.close();
    app.credentials.dispose();
    app.keys.dispose();
    app.policy.dispose();
    await tester.runAsync(app.tools.close);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  registerAnimeAppPortsTests();

  testWidgets('推荐进详情搜源选集，回环播放后写入历史，推荐和历史均能按原集续播', (tester) async {
    await _withApp(tester, (app) async {
      await app.selectEpisode();
      final selectedKind = CinemaEngineKind.values.firstWhere((kind) => kind != cinemaDefaultEngine);
      expect(await tester.resolve(app.service.saveDefault(AnimeDefault.playbackEngine, selectedKind.index)), isTrue);
      final first = await app.play(_firstEpisode);
      expect(tester.widget<AnimePlayerPage>(find.byType(AnimePlayerPage)).initialEngine, selectedKind);
      expect(first.kind, selectedKind);
      final lease = first.currentUri!;
      final response = await tester.resolve(_readMedia(lease));
      expect(response.statusCode, 200);
      expect(response.bodyBytes, isNotEmpty);
      expect(app.paths.last, '/movie.mp4');
      const position = Duration(minutes: 3, milliseconds: 123);
      first.move(position);
      await tester.pump();
      await app.leavePlayer(first);
      expect((await tester.resolve(_readMedia(lease))).statusCode, 404);
      await app.backToDiscover();
      await tester.see(find.text('继续观看'));
      final progress = app.service.history.single;
      expect(progress.subjectId, 'bgm:42');
      expect(progress.episodeId, 'ep:main:1');
      expect(progress.positionMs, position.inMilliseconds);
      expect(progress.completed, isFalse);
      expect(app.handles.single.router.playbackScore(progress.sourceId), isPositive);
      final selected = await tester.resolve(app.handles.single.listSourceBindings(progress.subjectId));
      expect(selected.single.sourceSubjectId, progress.sourceDigest);
      final resumed = await app.play(find.byKey(const ValueKey(('continue', 'bgm:42'))));
      expect(resumed.start, position);
      await app.leavePlayer(resumed);
      await app.tab('历史');
      final fromHistory = await app.play(find.byType(AnimeHistoryRow));
      expect(fromHistory.start, position);
      fromHistory.move(fromHistory.duration);
      await tester.pump();
      await app.leavePlayer(fromHistory);
      await tester.see(find.textContaining(RegExp(r'^看完 · \d{2}:\d{2}$')));
      final saved = await tester.resolve(app.handles.single.listHistory());
      expect(saved.single.completed, isTrue);
      expect(app.bindings, 1);
    });
  });

  testWidgets('登录并手动开启后，完播按真实分集号推送，远端尚未回执时本机已能查看历史', (tester) async {
    await _withApp(tester, (app) async {
      await app.selectEpisode();
      final tracking = app.service.ports.tracking! as AnimeAutoTrackingPort;
      await tester.resolve(tracking.connectPat('synthetic-pat'));
      final account = await tester.resolve(tracking.trackingAccount());
      expect(tracking.autoPushEnabled, isFalse);
      await tester.resolve(tracking.setAutoPush(true, username: account!.username));
      final engine = await app.play(_firstEpisode);
      engine.move(engine.duration);
      await tester.pump();
      await app.leavePlayer(engine);
      await app.backToDiscover();
      await tester.until(() => app.paths.contains('/v0/users/-/collections/-/episodes/4217'), '等待真实分集编号回写');
      await app.tab('历史');
      await tester.see(find.textContaining(RegExp(r'^看完 · \d{2}:\d{2}$')));
      expect(app.write.isCompleted, isFalse);
      app.write.complete(http.Response('', 204));
      await tester.pump();
      expect((await tester.resolve(tracking.trackingAccount()))!.pending, isNull);
    });
  });

  testWidgets('同步来的历史没有本机来源时引导选源，重新选择后可从头播放', (tester) async {
    await _withApp(tester, (app) async {
      await app.show();
      await tester.see(find.text('合成新番'));
      final service = app.service;
      await tester.resolve(installAnimeAppSource(service.ports));
      final subject = await tester.resolve(service.ports.detail!.fetchSubjectDetail(42));
      await tester.resolve(
        service.workspace.saveProgress(
          AnimeWatchProgress(
            subjectId: subject.subjectId,
            subject: subject,
            episodeId: 'ep:main:1',
            episodeNumber: 1,
            completed: true,
            updatedAt: DateTime.utc(2026),
          ),
        ),
      );
      expect(await tester.resolve(service.load()), isTrue);
      expect(service.history.single.sourceId, isEmpty);
      expect(service.history.single.roadKey, isEmpty);
      await app.tab('历史');
      await tester.tapWhenReady(find.byType(AnimeHistoryRow));
      await app.selectSource();
      final engine = await app.play(_firstEpisode);
      expect(engine.start, Duration.zero);
      expect(Uri.parse(engine.currentUri!).host, '127.0.0.1');
    });
  });

  testWidgets('普通影院仅保留找片，往返动漫页不重开工作区或丢失片名', (tester) async {
    await _withApp(tester, (app) async {
      await app.show(CinemaMode.normal);
      await tester.see(find.text('片名'));
      expect(app.handles, isEmpty);
      expect(find.text('解析'), findsNothing);
      await tester.enterText(find.byType(TextField), '合成电影');
      for (var i = 0; i < 2; i++) {
        await tester.tapWhenReady(find.byTooltip('切换模式'));
        await tester.tapWhenReady(find.text('动漫模式（番剧追更与弹幕）'));
        await tester.see(find.text('合成新番'));
        await tester.tapWhenReady(find.byTooltip('切换模式'));
        await tester.tapWhenReady(find.text('普通模式（影视找片）'));
        await tester.see(find.text('合成电影'));
      }
      expect(app.bindings, 1);
      expect(app.rules, 1);
      expect(app.policy.listening, isTrue);
    });
  });

  for (final direct in [false, true]) {
    testWidgets('原作漫画通过正式路由直达追踪或预填搜源，关闭动漫后仍可返回普通影院（直达 $direct）', (tester) async {
      await _withApp(tester, (app) async {
        const paths = MethodChannel('plugins.flutter.io/path_provider');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(paths, (_) async => app.tools.directory.path);
        addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
        final fixtures = pageFixtures();
        final accounts = FixtureAccounts(
          FixtureCampusGateway(readText: (name) async => fixtures[name]!),
          signedIn: false,
        );
        addTearDown(accounts.dispose);
        final session = AppSession(accounts);
        addTearDown(session.dispose);
        await session.restore();
        final playground = PlaygroundStore.memory();
        addTearDown(playground.dispose);
        final router = buildRouter(
          session: session,
          services: AppServices(features: app.gate),
          toolbox: app.runtime,
          playground: playground,
        );
        addTearDown(router.dispose);
        if (direct) {
          await tester.resolve(() async {
            final base = await Directory('${app.tools.directory.path}/toolbox/manga').create(recursive: true);
            final db = MangaDatabase('${base.path}/manga.db');
            await db.open();
            try {
              final id = await db.raw.insert('manga', {'source_id': '0', 'remote_url': 'local', 'title': '书架译名'});
              await db.upsertTrackerEntry(MangaTrackerEntryView(
                mangaId: id, provider: MangaTrackerProvider.bangumi, mediaId: 19, title: '原作甲',
              ));
            } finally {
              await db.close();
            }
          }());
        }
        router.go(direct ? '/toolbox/cinema/anime' : '/toolbox/cinema');
        await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: router));
        if (!direct) {
          await tester.tapWhenReady(find.byTooltip('切换模式'));
          await tester.tapWhenReady(find.text('动漫模式（番剧追更与弹幕）'));
        }
        await tester.tapWhenReady(find.byKey(const ValueKey('bgm:42')));
        await tester.see(find.text('合成简介'));
        await tester.tapWhenReady(find.text('关联'));
        await tester.see(find.text('原作漫画'));
        await tester.tapWhenReady(find.text('打开漫画'));
        if (direct) {
          await tester.see(find.byType(MangaDetailPage));
          await tester.see(find.text('书架译名'));
        } else {
          await tester.see(find.byType(MangaGlobalSearchPage));
          await tester.see(find.text('原作甲'));
        }
        expect(find.text('书架还是空的'), findsNothing);
        expect(find.byType(MangaPage), findsOneWidget);
        app.gate.enable(false);
        await tester.pumpAndSettle();
        expect(find.byType(MangaPage), findsOneWidget);
        await app.verifyClosed();
        router.pop();
        await tester.see(find.text('片名'));
        expect(find.byType(AnimeDetailPage, skipOffstage: false), findsNothing);
        expect(find.byType(AnimeShellPage, skipOffstage: false), findsNothing);
      });
    });
  }

  testWidgets('关闭后台自动联网不影响前台推荐、时间表和详情', (tester) async {
    await _withApp(tester, (app) async {
      app.policy.block(NetworkService.animeAuto);
      await app.show();
      await tester.see(find.text('合成新番'));
      expect(app.paths, contains('/p1/trending/subjects'));
      await app.tab('时间表');
      await tester.until(() => app.paths.contains('/p1/calendar'), '等待前台放送表');
      await app.tab('推荐');
      await tester.tapWhenReady(find.byKey(const ValueKey('bgm:42')));
      await tester.see(find.text('合成简介'));
      expect(app.paths, contains('/p1/subjects/42'));
    });
  });

  testWidgets('禁止动漫浏览时不发请求且重试不会越权', (tester) async {
    await _withApp(tester, (app) async {
      app.policy.block(NetworkService.animeBrowse);
      await app.show();
      await tester.tapWhenReady(find.text('重试'));
      await tester.see(find.text('联网设置已关闭动漫浏览'));
      expect(app.paths, isEmpty);
      expect(app.engines, isEmpty);
    });
  });

  testWidgets('选完分集后关闭浏览权限，点击播放原地提示且未创建内核', (tester) async {
    await _withApp(tester, (app) async {
      await app.selectEpisode();
      final requests = app.paths.length;
      app.policy.block(NetworkService.animeBrowse);
      await tester.tapWhenReady(_firstEpisode);
      await tester.see(find.text('当前联网设置不允许在线播放'));
      expect(app.paths, hasLength(requests));
      expect(app.engines, isEmpty);
    });
  });

  testWidgets('播放中收回网络会阻断下一次取流，关闭动漫开关连同选源和播放器一起释放', (tester) async {
    await _withApp(tester, (app) async {
      await app.selectEpisode();
      final engine = await app.play(_firstEpisode);
      final player = tester.widget<AnimePlayerPage>(find.byType(AnimePlayerPage));
      expect(player.loadSources, isNotNull);
      expect(player.searchDanDan, isNull);
      final openRoom = player.openSyncplay!;
      final identity = (
        subjectId: player.args.episode.subjectId,
        episodeId: player.args.episode.episodeId,
        cutDurationMs: engine.duration.inMilliseconds,
      );
      await expectLater(
        openRoom(endpoint: Uri.parse('tcp://192.168.0.2'), username: 'viewer', room: 'sample', identity: identity),
        throwsArgumentError,
      );
      app.policy.block(NetworkService.animeSync);
      final room = await openRoom(
        endpoint: Uri.parse('tls://room.example.test'),
        username: 'viewer',
        room: 'sample',
        identity: identity,
      );
      await expectLater(
        room.connect(),
        throwsA(isA<SyncPlayException>().having((error) => error.failure, '未获授权', SyncPlayFailure.rejected)),
      );
      await room.close();
      final requests = app.paths.length;
      app.policy.block(NetworkService.animeBrowse);
      final denied = await tester.resolve(_readMedia(engine.currentUri!));
      expect(denied.statusCode, 404);
      expect(app.paths, hasLength(requests));
      engine.fail();
      await tester.see(find.text('这条线路打不开'));
      app.gate.enable(false);
      await tester.see(find.text('片名'));
      expect(find.byType(AnimePlayerPage, skipOffstage: false), findsNothing);
      expect(find.byType(AnimeDetailPage, skipOffstage: false), findsNothing);
      expect(find.byType(AnimeShellPage, skipOffstage: false), findsNothing);
      await app.verifyClosed();
    });
  });

  testWidgets('重叠入口清除动漫库后，旧播放器释放且退场不会在新库重建历史', (tester) async {
    await _withApp(tester, (app) async {
      await app.selectEpisode();
      final engine = await app.play(_firstEpisode);
      engine.move(const Duration(seconds: 45));
      await tester.pump();
      final other = await tester.resolve(
        openAnimeGatewayWorkspace(app.tools.directory, network: app.policy, createClient: app.createClient),
      );
      try {
        await tester.resolve(other.clearAll());
        await tester.until(() => app.bindings == 2 && engine.disposed, '等待旧播放器释放并重新绑定工作区');
        await tester.see(find.text('合成新番'));
        expect(find.byType(AnimePlayerPage, skipOffstage: false), findsNothing);
        expect(find.byType(AnimeDetailPage, skipOffstage: false), findsNothing);
        expect(app.service.history, isEmpty);
        expect(await tester.resolve(other.listHistory()), isEmpty);
        expect(await tester.resolve(other.extensions.installed()), isEmpty);
      } finally {
        await tester.resolve(other.close());
      }
    });
  });

  testWidgets('动漫设置清除中仍可构建默认项，清除完成后保持设置页可用', (tester) async {
    await _withApp(tester, (app) async {
      await app.show();
      await tester.see(find.text('合成新番'));
      await app.tab('更多');
      await tester.tapWhenReady(find.byTooltip('设置'));
      await tester.tapWhenReady(find.text('隐私与数据'));
      await tester.tapWhenReady(find.text('清除全部动漫数据'));
      await tester.tapWhenReady(find.text('确认清除'));
      await tester.see(find.text('已清除动漫数据'));
      expect(app.bindings, 2);
      expect(app.service.settings.incognito, isFalse);
    });
  });

  testWidgets('真实队列下载后禁网，离线页与历史均播放本机成品，退出释放播放器', (tester) async {
    await _withApp(tester, (app) async {
      await app.selectEpisode();
      await tester.tapWhenReady(find.text('批量下载'));
      await tester.tapWhenReady(_firstEpisode);
      await tester.tapWhenReady(find.text('加入下载（1）'));
      await tester.see(find.text('已加入 1 集'));
      await app.backToDiscover();
      await app.tab('更多');
      await tester.tapWhenReady(find.text('离线下载'));
      await tester.see(find.byTooltip('离线播放'));
      final requests = app.paths.length;
      for (final service in NetworkService.values) {
        app.policy.block(service);
      }
      final engine = await app.play(find.byTooltip('离线播放'));
      final player = tester.widget<AnimePlayerPage>(find.byType(AnimePlayerPage));
      expect(player.loadSources, isNull);
      expect(player.searchDanDan, isNull);
      expect(player.autoNextAllowed!(), isTrue);
      expect(engine.localPath, endsWith('video.mp4'));
      expect(Uri.parse(engine.currentUri!).scheme, 'file');
      const position = Duration(seconds: 75);
      engine.move(position);
      await tester.pump();
      await app.leavePlayer(engine);
      // 另一个入口完成同版第二集，即便清掉队列显示记录，历史续播也应在本机连播。
      final workspace = app.handles.single;
      final first = workspace.downloads.tasks.single.id;
      final next = AnimeOfflineId(
        subjectId: first.subjectId,
        episodeId: 'ep:main:2',
        sourceId: first.sourceId,
        sourceDigest: first.sourceDigest,
        roadKey: first.roadKey,
      );
      final store = workspace.offlineStore;
      await tester.resolve(store.stage(next));
      await tester.resolve(store.write(next.taskKey, 'video.mp4', [1, 2, 3]));
      await tester.resolve(store.commit(next.taskKey));
      await tester.resolve(workspace.downloads.clearCompleted());
      expect(workspace.downloads.tasks, isEmpty);
      await tester.tapWhenReady(find.byTooltip('返回'));
      await app.tab('历史');
      final resumed = await app.play(find.byType(AnimeHistoryRow));
      expect(resumed.localPath, engine.localPath);
      expect(resumed.start, position);
      resumed.completed.add(true);
      await tester.pump();
      expect(find.text('8 秒后播放下一集'), findsOneWidget);
      await tester.pump(const Duration(seconds: 8));
      await tester.until(() => resumed.disposed && app.engines.last.localPath != null, '等待离线切集');
      expect(app.engines.last.localPath, endsWith('/${next.taskKey}/video.mp4'));
      expect(app.paths, hasLength(requests));
    });
  });
}
