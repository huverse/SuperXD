import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/local/anime_tracker_vault.dart';
import 'package:superxd/local/anime_workspace.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late MemoryAnimeTrackerVault tracker;
  late MemoryAnimeSyncCredentialVault credentials;
  late MemoryAnimeSyncKeyVault keys;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('anime-defaults-');
    addTearDown(() => root.delete(recursive: true));
    tracker = MemoryAnimeTrackerVault();
    credentials = MemoryAnimeSyncCredentialVault();
    keys = MemoryAnimeSyncKeyVault();
    addTearDown(credentials.dispose);
    addTearDown(keys.dispose);
  });

  Future<AnimeGatewayWorkspace> open() async {
    final workspace = await openAnimeGatewayWorkspace(
      root,
      network: const OnlineNetworkPolicy(),
      trackerVault: tracker,
      syncCredentialVault: credentials,
      syncKeyVault: keys,
    );
    addTearDown(workspace.close);
    return workspace;
  }

  test('本机内容分级立即生效，和规则仓库、广告过滤均保留在设备内', () async {
    const repository = 'https://rules.example.org/anime/';
    Future<AnimeGatewayWorkspace> connect() => openAnimeGatewayWorkspace(
      root, network: const OnlineNetworkPolicy(), trackerVault: tracker,
      syncCredentialVault: credentials, syncKeyVault: keys,
      createClient: () => MockClient((request) async {
        expect(request.url.path, '/p1/calendar');
        return http.Response('{"1":[{"id":7,"type":2,"name":"demo","nsfw":true}]}', 200);
      }),
    );
    final workspace = await connect();
    addTearDown(workspace.close);
    final browse = bindAnimeGatewayUi(workspace).browse!;
    expect((await browse.calendar())[1], isEmpty);
    await workspace.updateSettings((s) => s.copyWith(
      showNsfw: true, filterHlsAds: true, kazumiRepository: repository,
    ));
    expect((await browse.calendar())[1]!.single.bangumiId, 7);
    final snapshot = (await workspace.readSyncState()).snapshot.toJson().toString();
    for (final value in ['showNsfw', 'filterHlsAds', 'kazumiRepository', 'rules.example.org']) {
      expect(snapshot, isNot(contains(value)));
    }
    await workspace.close();
    final next = await connect();
    addTearDown(next.close);
    final settings = next.currentSettings;
    expect((settings.showNsfw, settings.filterHlsAds, settings.kazumiRepository), (true, true, repository));
    final after = bindAnimeGatewayUi(next).browse!;
    expect((await after.calendar())[1]!.single.bangumiId, 7);
    await next.updateSettings((s) => s.copyWith(showNsfw: false));
    expect((await after.calendar())[1], isEmpty);
  });

  test('公共目录镜像按设备保存，切模式失效旧缓存，官方路径不受镜像影响', () async {
    final hosts = <String>[];
    http.Client client() => MockClient((request) async {
      hosts.add(request.url.host);
      expect(request.headers.containsKey('Authorization'), isFalse);
      return http.Response(request.url.path == '/calendar' ? '[]' : '{"1":[]}', 200);
    });
    Future<AnimeGatewayWorkspace> connect() => openAnimeGatewayWorkspace(
      root, network: const OnlineNetworkPolicy(), createClient: client,
      trackerVault: tracker, syncCredentialVault: credentials, syncKeyVault: keys,
    );
    final workspace = await connect();
    addTearDown(workspace.close);
    final ui = bindAnimeGatewayUi(workspace);
    final normalize = ui.defaults!.normalizeBangumiMirror;
    expect(normalize('https://catalog.example.org/'), 'https://catalog.example.org');
    expect(normalize('https://catalog.example.org/?token=sample'), isNull);
    expect(normalize('https://127.0.0.1'), isNull);
    expect(normalize(''), '');
    await ui.browse!.calendar();
    await expectLater(
      workspace.updateSettings((s) => s.copyWith(bangumiMirror: 'http://catalog.example.org')),
      throwsA(isA<AnimeGatewayException>()),
    );
    expect((await workspace.loadSettings()).bangumiMirror, isEmpty);
    await workspace.updateSettings((s) => s.copyWith(
      bangumiHostMode: AnimeBangumiHostMode.apiFirst, bangumiMirror: 'https://catalog.example.org/',
    ));
    await ui.browse!.calendar();
    expect((await workspace.readSyncState()).snapshot.toJson().toString(), isNot(contains('catalog.example.org')));
    await workspace.close();
    final next = await connect();
    addTearDown(next.close);
    expect(next.currentSettings.bangumiHostMode, AnimeBangumiHostMode.apiFirst);
    expect(next.currentSettings.bangumiMirror, 'https://catalog.example.org');
    await next.bangumi.fetchCurrentCalendar();
    await next.updateSettings((s) => s.copyWith(bangumiHostMode: AnimeBangumiHostMode.official));
    await next.bangumi.fetchCurrentCalendar();
    expect(hosts, ['next.bgm.tv', 'catalog.example.org', 'catalog.example.org', 'next.bgm.tv']);
  });

  test('线路手选重开保留，镜像改址与恢复自动按组清空，不连带撤销中继同意', () async {
    final workspace = await open();
    await workspace.updateSettings((s) => s.copyWith(
      bangumiHostMode: AnimeBangumiHostMode.mainlandFirst,
      bangumiMirror: 'https://first.example.org/',
      bangumiPinnedApiCandidate: BangumiCandidate.custom,
      bangumiPinnedCoverCandidate: BangumiCandidate.wsrv,
      coverRelayEnabled: true,
      coverRelayConsentGiven: true,
    ));
    await workspace.close();
    final reopened = await open();
    final initial = reopened.currentSettings;
    expect(initial.bangumiHostMode, AnimeBangumiHostMode.mainlandFirst);
    expect(initial.bangumiMirror, 'https://first.example.org');
    expect(initial.bangumiPinnedApiCandidate, BangumiCandidate.custom);
    expect(initial.bangumiPinnedCoverCandidate, BangumiCandidate.wsrv);
    expect(initial.allowCoverRelay, isTrue);
    await reopened.updateSettings((s) => s.copyWith(bangumiMirror: 'https://second.example.org'));
    expect(reopened.currentSettings.bangumiPinnedApiCandidate, isEmpty);
    expect(reopened.currentSettings.bangumiPinnedCoverCandidate, BangumiCandidate.wsrv);
    await reopened.updateSettings((s) => s.copyWith(
      bangumiPinnedApiCandidate: BangumiCandidate.api, bangumiPinnedCoverCandidate: '',
    ));
    expect(reopened.currentSettings.bangumiPinnedApiCandidate, BangumiCandidate.api);
    expect(reopened.currentSettings.bangumiPinnedCoverCandidate, isEmpty);
    await reopened.updateSettings((s) => s.copyWith(bangumiPinnedApiCandidate: '', coverRelayEnabled: false));
    await reopened.close();
    final finalSettings = (await open()).currentSettings;
    expect((finalSettings.bangumiPinnedApiCandidate, finalSettings.bangumiPinnedCoverCandidate), ('', ''));
    expect((finalSettings.coverRelayEnabled, finalSettings.coverRelayConsentGiven), (false, true));
  });

  test('本机写入失败时不应用手选和授权，后续目录仍沿用原配置', () async {
    final hosts = <String>[];
    final workspace = await openAnimeGatewayWorkspace(
      root, network: const OnlineNetworkPolicy(), trackerVault: tracker,
      syncCredentialVault: credentials, syncKeyVault: keys,
      createClient: () => MockClient((request) async {
        hosts.add(request.url.host);
        return http.Response(request.url.path == '/calendar' ? '[]' : '{"1":[]}', 200);
      }),
    );
    addTearDown(workspace.close);
    await workspace.updateSettings((s) => s.copyWith(bangumiHostMode: AnimeBangumiHostMode.official));
    final previous = workspace.currentSettings.toJson();
    final db = await databaseFactory.openDatabase(
      path.join(root.path, 'toolbox', 'anime', 'anime.db'), options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      await db.execute('''CREATE TRIGGER fail_setting BEFORE INSERT ON anime_setting
          BEGIN SELECT RAISE(ABORT, 'fixture'); END''');
    } finally {
      await db.close();
    }
    await expectLater(workspace.updateSettings((s) => s.copyWith(
      bangumiHostMode: AnimeBangumiHostMode.apiFirst, bangumiPinnedApiCandidate: BangumiCandidate.api,
      coverRelayEnabled: true, coverRelayConsentGiven: true,
    )), throwsA(isA<DatabaseException>()));
    expect(workspace.currentSettings.toJson(), previous);
    await workspace.bangumi.fetchCurrentCalendar();
    expect(hosts, ['next.bgm.tv']);
    expect((await workspace.loadSettings()).toJson(), previous);
  });

  test('旧版本手选的编译期镜像已移除时回落自动，不阻断其他偏好写入', () async {
    final local = await openAnimeWorkspace(root);
    try {
      await local.saveSettings(const AnimeSettings(bangumiPinnedApiCandidate: BangumiCandidate.edge));
    } finally {
      await local.close();
    }
    final workspace = await open();
    expect(workspace.bangumiGroups.first.currentCandidateId, BangumiCandidate.next);
    await workspace.updateSettings((s) => s.copyWith(incognito: true));
    final saved = await workspace.loadSettings();
    expect(saved.incognito, isTrue);
    expect(saved.bangumiPinnedApiCandidate, isEmpty);
    await expectLater(
      workspace.updateSettings((s) => s.copyWith(bangumiPinnedApiCandidate: BangumiCandidate.edge)),
      throwsA(isA<AnimeGatewayException>()),
    );
    expect(workspace.currentSettings.bangumiPinnedApiCandidate, isEmpty);
  }, skip: const String.fromEnvironment('SUPERXD_ANIME_BANGUMI_MIRROR').isNotEmpty);

  test('播放器、弹幕与下载偏好逐项持久化，关库重开后新队列沿用并发设置', () async {
    final workspace = await open();
    final defaults = bindAnimeGatewayUi(workspace).defaults!;
    final samples = <AnimeDefault<Object>, Object>{
      for (final key in AnimeDefault.values.whereType<AnimeDefault<bool>>()) key: !key.initial,
      AnimeDefault.discoverDensity: 2,
      AnimeDefault.playbackEngine: 1,
      AnimeDefault.videoFit: 4,
      AnimeDefault.shaderPreset: 3,
      AnimeDefault.holdSpeed: 1.5,
      AnimeDefault.playbackSpeed: 1.5,
      AnimeDefault.episodeConcurrency: 4,
      AnimeDefault.segmentConcurrency: 6,
      AnimeDefault.lineHeight: 1.8,
      AnimeDefault.strokeWidth: 0.0,
      AnimeDefault.avoidBottomFraction: .2,
      AnimeDefault.offsetSec: -5,
      AnimeDefault.maxOnScreen: 75,
      AnimeDefault.maxPerSecond: 20,
      AnimeDefault.chConvert: 2,
    };
    expect(samples.keys, unorderedEquals(AnimeDefault.values));
    for (final MapEntry(:key, :value) in samples.entries) {
      expect(defaults.currentDefault(key), key.initial, reason: key.name);
      await defaults.saveDefault(key, value);
      expect(defaults.currentDefault(key), value, reason: key.name);
    }
    expect((workspace.downloads.episodeConcurrency, workspace.downloads.segmentConcurrency), (4, 6));
    await workspace.close();

    final reopened = await open();
    final restored = bindAnimeGatewayUi(reopened).defaults!;
    for (final MapEntry(:key, :value) in samples.entries) {
      expect(restored.currentDefault(key), value, reason: key.name);
    }
    expect((reopened.downloads.episodeConcurrency, reopened.downloads.segmentConcurrency), (4, 6));
  });

  test('硬件偏好不进入同步快照，恢复其他设备的偏好时保留本机内核和超分', () async {
    final workspace = await open();
    await workspace.updateSettings((s) => s
        .withDefault(AnimeDefault.playbackEngine, 1)
        .withDefault(AnimeDefault.shaderPreset, 3)
        .withDefault(AnimeDefault.systemSuperResolution, true)
        .copyWith(followSort: AnimeFollowSort.rating));
    final state = await workspace.readSyncState();
    expect(state.snapshot.preferences.map((item) => item.name), ['followSort']);
    await workspace.commitSyncState(state, AnimeSyncSnapshot(preferences: [
      AnimeSyncPreference(name: 'followSort', value: 'title', updatedAt: DateTime.utc(2026)),
    ]));
    final restored = await workspace.loadSettings();
    expect(restored.followSort, AnimeFollowSort.title);
    expect(restored.readDefault(AnimeDefault.playbackEngine), 1);
    expect(restored.readDefault(AnimeDefault.shaderPreset), 3);
    expect(restored.readDefault(AnimeDefault.systemSuperResolution), isTrue);
  });

  test('设置页交替保存基础项和高级项不丢值，清空后另一入口也恢复初始值', () async {
    final workspace = await open();
    final other = await open();
    final shared = bindAnimeGatewayUi(other).defaults!;
    final service = AnimeService(
      workspace: workspace,
      bindUi: bindAnimeGatewayUi,
    );
    addTearDown(service.close);
    expect(await service.load(), isTrue);
    expect(await service.setIncognito(true), isTrue);
    expect(await service.saveDefault(AnimeDefault.playbackSpeed, 1.5), isTrue);
    // 另一入口调并发后再改配额，不能拿设置页上一次加载的整份快照覆盖。
    await shared.saveDefault(AnimeDefault.episodeConcurrency, 5);
    await other.updateSettings((s) => s.copyWith(startupMode: CinemaStartupMode.anime));
    expect(await service.updateSettings((s) => s.copyWith(offlineQuotaBytes: 16 << 30)), isTrue);
    expect(await service.saveDefault(AnimeDefault.autoNext, false), isTrue);
    final saved = await other.loadSettings();
    expect(saved.incognito, isTrue);
    expect(saved.startupMode, CinemaStartupMode.anime);
    expect(saved.readDefault(AnimeDefault.playbackSpeed), 1.5);
    expect(shared.currentDefault(AnimeDefault.autoNext), isFalse);
    expect(other.downloads.episodeConcurrency, 5);
    expect(other.offlineStore.quotaBytes, 16 << 30);

    expect(await service.clearAll(), isTrue);
    expect(service.ports.defaults!.currentDefault(AnimeDefault.autoNext), isTrue);
    expect(shared.currentDefault(AnimeDefault.playbackSpeed), AnimeDefault.playbackSpeed.initial);
    expect(other.downloads.episodeConcurrency, AnimeDefault.episodeConcurrency.initial);
    expect(other.offlineStore.quotaBytes, AnimeSettings.defaultOfflineQuotaBytes);
    expect((await other.loadSettings()).incognito, isFalse);
  });

  test('清除前排队的偏好不能带入重建后的工作区', () async {
    final workspace = await open();
    final service = AnimeService(workspace: workspace, bindUi: bindAnimeGatewayUi);
    addTearDown(service.close);
    expect(await service.load(), isTrue);
    final clearing = service.clearAll();
    final stale = service.saveDefault(AnimeDefault.videoFit, 4);
    expect(await clearing, isTrue);
    expect(await stale, isFalse);
    expect(service.ports.defaults!.currentDefault(AnimeDefault.videoFit), 0);
  });

  test('两个入口同时保存不同偏好互不覆盖，无效并发值不写入也不影响调度', () async {
    final workspace = await open();
    final one = bindAnimeGatewayUi(workspace).defaults!;
    final two = bindAnimeGatewayUi(await open()).defaults!;
    await Future.wait([
      one.saveDefault(AnimeDefault.segmentConcurrency, 8),
      two.saveDefault(AnimeDefault.episodeConcurrency, 1),
      one.saveDefault(AnimeDefault.bottom, true),
    ]);
    await expectLater(() => two.saveDefault(AnimeDefault.segmentConcurrency, 9), throwsArgumentError);
    await expectLater(() => one.saveDefault(AnimeDefault.episodeConcurrency, 0), throwsArgumentError);
    expect((workspace.downloads.episodeConcurrency, workspace.downloads.segmentConcurrency), (1, 8));
    expect(two.currentDefault(AnimeDefault.bottom), isTrue);
    final saved = await workspace.loadSettings();
    expect(saved.readDefault(AnimeDefault.episodeConcurrency), 1);
    expect(saved.readDefault(AnimeDefault.segmentConcurrency), 8);
    expect(saved.readDefault(AnimeDefault.bottom), isTrue);
  });

  test('损坏的高级项逐项回退，保留合法倍速、弹幕和无痕设置', () {
    final settings = AnimeSettings.fromJson({
      'incognito': true,
      'defaults': {
        'playbackSpeed': 2,
        'bottom': true,
        'discoverDensity': 3,
        'playbackEngine': 2,
        'videoFit': 5,
        'shaderPreset': -1,
        'holdSpeed': 1.25,
        'systemSuperResolution': 1,
        'episodeConcurrency': 0,
        'segmentConcurrency': 3.5,
        'offsetSec': '1',
        'color': 0,
        'unknown': 12,
      },
    });
    expect(settings.incognito, isTrue);
    expect(settings.readDefault(AnimeDefault.playbackSpeed), 2.0);
    expect(settings.readDefault(AnimeDefault.bottom), isTrue);
    for (final key in [
      AnimeDefault.episodeConcurrency,
      AnimeDefault.segmentConcurrency,
      AnimeDefault.offsetSec,
      AnimeDefault.color,
    ]) {
      expect(settings.readDefault(key), key.initial, reason: key.name);
    }
    expect(settings.toJson()['defaults'], {'playbackSpeed': 2.0, 'bottom': true});
  });
}
