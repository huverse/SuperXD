import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/app_background_sync.dart';
import 'package:superxd/device/anime_cast.dart';
import 'package:superxd/device/anime_external_export.dart';
import 'package:superxd/device/anime_ohos_media.dart';
import 'package:superxd/device/manga_oauth_callback.dart';
import 'package:superxd/domain/anime_cast_port.dart';
import 'package:superxd/domain/anime_export.dart';
import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/anime/anime_media_gateway.dart';
import 'package:superxd/gateway/anime/anime_syncplay_client.dart';
import 'package:superxd/local/anime_maintenance_store.dart';
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/local/anime_tracker_vault.dart';
import 'package:superxd/page/legal_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_port.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_ohos_media_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

class _System implements BackgroundSyncScheduler {
  Duration? interval;

  @override
  Future<void> schedule(Duration interval, {required Duration delay}) async {
    this.interval = interval;
  }

  @override
  Future<void> cancel() async => interval = null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late Directory downloads;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('anime-native-');
    downloads = Directory(p.join(root.path, 'toolbox', 'anime', 'downloads'));
    addTearDown(() => root.delete(recursive: true));
    addTearDown(() => debugCampusOsOverride = null);
  });

  Future<AnimeGatewayWorkspace> open() async {
    final credentials = MemoryAnimeSyncCredentialVault();
    final keys = MemoryAnimeSyncKeyVault();
    addTearDown(credentials.dispose);
    addTearDown(keys.dispose);
    final workspace = await openAnimeGatewayWorkspace(
      root,
      network: const OnlineNetworkPolicy(),
      trackerVault: MemoryAnimeTrackerVault(),
      syncCredentialVault: credentials,
      syncKeyVault: keys,
    );
    addTearDown(workspace.close);
    return workspace;
  }

  test('动漫模式默认隐藏并保留协议修订，鸿蒙普通影院仍使用系统内核', () async {
    debugCampusOsOverride = CampusOs.ohos;
    expect(animeFlag.fallback, isFalse);
    expect(legalRevision, 27);
    expect(cinemaSupportsMpv, isFalse);
    final normal = createCinemaEngine(cinemaDefaultEngine);
    expect(normal, isA<CinemaSystemEngine>());
    await normal.dispose();
  });

  test('同一网关的真实租约交给鸿蒙内核和投屏，原地址、请求头和敏感标题不会传出', () async {
    debugCampusOsOverride = CampusOs.ohos;
    final gateway = AnimeMediaGateway();
    addTearDown(gateway.close);
    final lease = await gateway.registerStream(
      Uri.parse('https://media.example.org/sample.mp4?token=sample'),
      allowedHosts: {'media.example.org'},
      generation: 1,
    );
    final url = lease.url.toString();
    const media = MethodChannel('superxd/anime_ohos_media');
    const events = EventChannel('superxd/anime_ohos_media/events');
    const picker = MethodChannel('superxd/anime_cast');
    final sent = <MethodCall>[];
    messenger.setMockStreamHandler(events, MockStreamHandler.inline(onListen: (_, sink) {}));
    messenger.setMockMethodCallHandler(media, (call) async {
      sent.add(call);
      if (call.method != 'create') return null;
      final args = call.arguments as Map<Object?, Object?>;
      expect(args['url'], url);
      return {'id': args['id'], 'textureId': 37, 'superResolutionSupported': true};
    });
    messenger.setMockMethodCallHandler(picker, (call) async {
      sent.add(call);
      return 'ok';
    });
    addTearDown(() {
      messenger.setMockStreamHandler(events, null);
      messenger.setMockMethodCallHandler(media, null);
      messenger.setMockMethodCallHandler(picker, null);
    });
    final player = AnimeOhosMediaEngine(DeviceAnimeOhosMedia(offlineRoot: downloads));
    final cast = DeviceAnimeCast(offlineRoot: downloads);
    addTearDown(player.dispose);
    addTearDown(cast.dispose);
    await player.open(url, const {});
    expect(player.capabilities.systemSuperResolution, isTrue);
    await player.setSuperResolution(false);
    final state = AnimeCastMedia(
      assetId: 'b' * 64,
      title: 'Cookie: sample',
      subtitle: 'https://private.example.org',
      url: player.currentUri!,
      duration: const Duration(minutes: 20),
      position: player.state.position,
      rate: player.state.rate,
      playing: player.state.playing,
    );
    await cast.updatePlayback(state);
    expect(await cast.open(state), AnimeCastResult.opened);
    await cast.dispose();
    await player.dispose();
    expect(sent.map((call) => call.method), [
      'create',
      'play',
      'setSuperResolution',
      'updatePlayback',
      'openCastPicker',
      'dispose',
      'dispose',
    ]);
    expect(sent.map((call) => call.arguments).join(), isNot(matches(RegExp('sample|example.org|Cookie|token'))));
  });

  test('公开番单导入不复制对方观看记录，无编号条目仍可构造一起看身份并分享', () async {
    final workspace = await open();
    final list = AnimeWatchListShare(
      items: const [AnimeWatchListItem(title: '繁星', watchedEpisodes: 2, totalEpisodes: 4)],
    );
    final decoded = decodeShareCard(encodeShareCard(list)) as AnimeWatchListShare;
    expect(await workspace.importWatchList(decoded), 1);
    expect(await workspace.importWatchList(decoded), 0);
    expect(await workspace.listHistory(), isEmpty);
    final follow = (await workspace.listFollows()).single;
    final identity = SyncPlayIdentity(subjectId: follow.subjectId, episodeId: 'ep:main:1', cutDurationMs: 120000);
    expect(SyncPlayIdentity.fromFile(identity.file)!.subjectId, follow.subjectId);
    final invite = AnimeSyncPlayShare(
      host: 'sync.example.org',
      port: 8999,
      room: '夜空',
      title: follow.subject!.title,
      episodeLabel: '第一集',
      episodeId: identity.episodeId,
    );
    final wire = encodeShareCard(invite);
    expect((decodeShareCard(wire) as AnimeSyncPlayShare).endpoint.scheme, 'tls');
    expect(
      () => decodeShareCard({
        ...wire,
        'body': {...invite.toBody(), 'token': 'sample'},
      }),
      throwsA(isA<ShareCardException>()),
    );
  });

  test('设置排程与追番卡片共用工作区，清空后立即离开仍撤卡和排程', () async {
    // 为此例单独分配 RDB，避免与其他使用鸿蒙平台替身的测试共用系统临时目录。
    final previous = await databaseFactory.getDatabasesPath();
    await databaseFactory.setDatabasesPath(p.join(root.path, 'rdb'));
    addTearDown(() => databaseFactory.setDatabasesPath(previous));
    debugCampusOsOverride = CampusOs.ohos;
    const channel = MethodChannel('superxd/course_widget');
    final snapshots = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      snapshots.add((call.arguments as Map<Object?, Object?>)['snapshot']! as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final workspace = await open();
    final store = AnimeMaintenanceStore(root);
    final system = _System();
    final scheduler = BackgroundTaskScheduler(system);
    final service = AnimeService(
      workspace: workspace,
      bindUi: (port) => bindAnimeGatewayUi(
        port,
        maintenance: AnimeMaintenancePort(
          load: store.read,
          save: (preferences) async => scheduler.updateAnime(await store.save(preferences)),
        ),
        onCleared: () => scheduler.updateAnime(const AnimeMaintenancePreferences()),
      ),
    );
    addTearDown(service.close);
    expect(await service.load(), isTrue);
    final maintenance = service.ports.maintenance!;
    expect((await maintenance.load()).enabled, isFalse);
    expect(
      await service.updateMaintenance(() => maintenance.save(const AnimeMaintenancePreferences(enabled: true))),
      isTrue,
    );
    expect(system.interval, const Duration(hours: 12));
    final date = DateTime.utc(2026, 12, 23);
    const title = '繁星剧场';
    expect(
      await service.saveFollow(
        AnimeFollowRecord(
          subjectId: 'bgm:88',
          status: AnimeFollowStatus.watching,
          updatedAt: date,
          subject: AnimeSubject(subjectId: 'bgm:88', title: title, airWeekday: 3, updatedAt: date),
        ),
      ),
      isTrue,
    );
    expect(snapshots.last, contains(title));
    final clear = service.clearAll();
    final close = service.close();
    expect(await clear, isTrue);
    await close;
    expect(system.interval, isNull);
    expect((await store.read()).enabled, isFalse);
    expect(jsonDecode(snapshots.last)['items'], isEmpty);
    expect(snapshots.last, isNot(contains(title)));
  });

  test('插件中心同一个原生通道仅将漫画链接改写为已有漫画入口', () async {
    const channel = MethodChannel('superxd/manga_oauth');
    const callback = DeviceMangaOAuthCallback();
    String? link;
    messenger.setMockMethodCallHandler(channel, (call) async => link);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final repo = Uri.https('catalog.example.org', '/list.json');
    for (final module in ['anime', 'manga']) {
      link = Uri(
        scheme: 'superxd-plugins',
        host: 'add-repo',
        queryParameters: {'module': module, 'url': repo.toString(), 'fingerprint': 'a' * 64},
      ).toString();
      final uri = (await callback.takePendingCallback())!;
      final parsed = module == 'anime' ? parseAnimeAddRepoLink(uri) : parseMangaAddRepoLink(uri);
      expect(parsed!.url, repo);
      link = '$link&module=manga';
      expect(await callback.takePendingCallback(), isNull);
    }
    link = 'superxd-anime://oauth/other/../bangumi?code=sample&state=test';
    expect(await callback.takePendingCallback(), isNull);
  });

  test('共享同一离线成品校验边界，符号链接不能交给导出或投屏', () async {
    final key = 'a' * 64;
    final episode = await Directory(p.join(downloads.path, key)).create(recursive: true);
    final file = await File(p.join(episode.path, 'video.mp4')).writeAsString('sample');
    expect(await isAnimePlaybackSource(file.path, downloads), isTrue);
    final other = await file.rename(p.join(root.path, 'outside.mp4'));
    await Link(file.path).create(other.path);
    expect(await isAnimePlaybackSource(file.path, downloads), isFalse);
    await expectLater(
      AnimeExternalExport(downloads.parent).episode(key, AnimeExportKind.mp4, file, current: () => true),
      throwsFormatException,
    );
  });
}
