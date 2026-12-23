import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/local/anime_database.dart';
import 'package:superxd/local/anime_workspace.dart';
import 'package:superxd/local/cinema_mode_store.dart';

final _date = DateTime.utc(2026, 12, 23);

class _Network implements NetworkPolicy {
  NetworkMode mode = NetworkMode.local;

  @override
  bool allows(NetworkService service) => networkModeAllows(mode, service);
}

AnimeWatchProgress _progress(String episode, int seconds, {String subject = 'a', bool completed = false}) =>
    AnimeWatchProgress(
      subjectId: subject,
      episodeId: episode,
      episodeTitle: '序章 $episode',
      updatedAt: _date.add(Duration(seconds: seconds)),
      positionMs: seconds * 1000,
      durationMs: 100000,
      completed: completed,
    );

void animeStorageTests() {
  test('追番与 Bangumi 五态按外部编号映射，独立于枚举顺序', () {
    const order = [
      AnimeFollowStatus.none,
      AnimeFollowStatus.wish,
      AnimeFollowStatus.watched,
      AnimeFollowStatus.watching,
      AnimeFollowStatus.onHold,
      AnimeFollowStatus.dropped,
    ];
    for (var i = 0; i < order.length; i++) {
      expect(order[i].bangumiId, i);
      expect(AnimeFollowStatus.fromBangumiId(i), order[i]);
    }
    expect(() => AnimeFollowStatus.fromBangumiId(6), throwsFormatException);
  });

  test('完播按 5% 与三分钟的较短值判断，未知片长不判完播', () {
    bool finished(int duration, int position) =>
        AnimeWatchProgress.isCompleted(durationMs: duration, positionMs: position);
    expect(finished(0, 0), isFalse);
    expect(finished(100000, 94999), isFalse);
    expect(finished(100000, 95000), isTrue);
    expect(finished(7200000, 7019999), isFalse);
    expect(finished(7200000, 7020000), isTrue);
  });

  group('本机偏好和 anime.db', () {
    late Directory root;
    late String dbPath;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('anime-workspace-');
      dbPath = path.join(root.path, 'toolbox', 'anime', 'anime.db');
      addTearDown(() => root.delete(recursive: true));
    });

    Future<AnimeWorkspace> open() async {
      final workspace = await openAnimeWorkspace(root);
      addTearDown(workspace.close);
      return workspace;
    }

    test('独立偏好跨实例合并写入，两库损坏仍可分流，偏好损坏回普通模式', () async {
      final first = FileCinemaModePrefStore(root);
      expect(await first.loadStartupMode(), CinemaStartupMode.normal);
      expect(await first.loadLastMode(), CinemaMode.normal);
      for (final name in ['cinema', 'anime']) {
        final file = File(path.join(root.path, 'toolbox', name, '$name.db'));
        await file.parent.create(recursive: true);
        await file.writeAsString('invalid');
      }
      await Future.wait([
        first.saveStartupMode(CinemaStartupMode.rememberLast),
        FileCinemaModePrefStore(root).saveLastMode(CinemaMode.anime),
      ]);
      final next = FileCinemaModePrefStore(root);
      expect(await next.loadStartupMode(), CinemaStartupMode.rememberLast);
      expect(await next.loadLastMode(), CinemaMode.anime);
      final pref = File(path.join(root.path, 'toolbox', 'cinema', 'mode_pref.json'));
      expect(await pref.exists(), isTrue);
      for (final bad in ['{', '[]', '{"startupMode":"unknown","lastMode":7}']) {
        await pref.writeAsString(bad);
        expect(await next.loadStartupMode(), CinemaStartupMode.normal);
        expect(await next.loadLastMode(), CinemaMode.normal);
      }
      await pref.writeAsBytes([0xff]);
      await next.saveStartupMode(CinemaStartupMode.anime);
      expect(await first.loadStartupMode(), CinemaStartupMode.anime);
      expect(await first.loadLastMode(), CinemaMode.normal);
    });

    test('动漫网关按当前联网策略、主动性和目标地址核对用途', () async {
      final network = _Network();
      final workspace = await openAnimeGatewayWorkspace(root, network: network);
      addTearDown(workspace.close);
      bool allowed(NetworkService service, {bool user = true, String url = 'https://example.org/'}) =>
          workspace.allowsRequest(service, Uri.parse(url), userInitiated: user);
      for (final service in [NetworkService.animeBrowse, NetworkService.animeDownload, NetworkService.animeDanmaku]) {
        expect(allowed(service), isTrue);
        expect(allowed(service, user: false), isFalse);
        expect(allowed(service, url: 'http://example.org/'), isFalse);
        expect(allowed(service, url: 'https://192.168.0.1/'), isFalse);
        expect(allowed(service, url: 'https://[::1]/'), isFalse);
      }
      expect(allowed(NetworkService.cinema), isFalse);
      expect(allowed(NetworkService.animeTracker), isFalse);
      network.mode = NetworkMode.online;
      expect(allowed(NetworkService.animeTracker), isTrue);
      expect(allowed(NetworkService.animeWebResolve, user: false), isFalse);
      expect(allowed(NetworkService.cinema), isFalse);
    });

    test('首版动漫库迁移保留历史、设备偏好并补齐同步基线', () async {
      final old = await open();
      await old.saveProgress(_progress('ep1', 11));
      await old.saveSettings(const AnimeSettings(incognito: true));
      await old.close();
      final db = await databaseFactory.openDatabase(dbPath);
      try {
        await db.execute('DROP TABLE anime_sync_state');
        await db.execute('DROP TABLE anime_sync_pending');
        await db.setVersion(1);
      } finally {
        await db.close();
      }
      final current = await open();
      final state = await current.readSyncState();
      expect(state.snapshot.progress.single.positionMs, 11000);
      expect(state.checkpoint, isNull);
      expect((await current.loadSettings()).incognito, isTrue);
      await current.commitSyncState(state, state.snapshot, {'version': 1});
      expect((await current.readSyncState()).checkpoint, {'version': 1});
      await expectLater(current.commitSyncState(state, state.snapshot, null), throwsStateError);
    });

    test('跨批次恢复只写快照字段，保留本机线路并拒绝另一入口修改前的旧确认', () async {
      final workspace = await open();
      final other = await open();
      final before = await workspace.readSyncState();
      expect(before.snapshot.preferences, isEmpty);
      await other.saveProgress(AnimeWatchProgress(
        subjectId: 'bgm:42', episodeId: 'ep:main:257', sourceId: 'existing',
        roadKey: 'road:2', episodeNumber: 257, updatedAt: _date,
      ));
      await expectLater(workspace.commitSyncState(before, before.snapshot, null), throwsStateError);
      final backup = AnimeSyncSnapshot(
        progress: [
          for (var i = 1; i <= 257; i++)
            AnimeSyncProgress(
              subjectId: 'bgm:42', episodeId: 'ep:main:$i', bangumiEpisodeId: 1000 + i,
              updatedAt: _date, positionMs: 7000, durationMs: 10000,
            ),
        ],
        collections: [
          AnimeSyncCollection(subjectId: 43, updatedAt: _date, status: AnimeSyncStatus.wish, isPrivate: true),
        ],
        pendingRules: [
          AnimePendingRule(ruleId: 'demo', kind: 'sxdAnime', name: '合成扩展', updatedAt: _date),
        ],
      );
      await workspace.commitSyncState(await workspace.readSyncState(), backup, null);
      expect((await workspace.loadSubject('bgm:42'))?.bangumiId, 42);
      final previous = await workspace.loadProgress('bgm:42', 'ep:main:257');
      expect((previous?.sourceId, previous?.roadKey), ('existing', 'road:2'));
      expect((await workspace.loadProgress('bgm:42', 'ep:main:200'))?.episodeNumber, 200);
      expect(await workspace.listInstalledRules(), isEmpty);
      expect((await workspace.readSyncState()).snapshot.toJson(), backup.toJson());
    });

    test('动漫库独立建表，追番写入失败同时回滚条目', () async {
      await File(dbPath).parent.create(recursive: true);
      final db = AnimeDatabase(dbPath);
      await db.open();
      try {
        expect(await db.raw.getVersion(), 2);
        final tables = await db.raw.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
        expect(tables.map((row) => row['name']), containsAll([
          'anime_subject', 'anime_season', 'anime_episode', 'anime_follow',
          'anime_progress', 'anime_segment', 'anime_source_binding', 'anime_route_stat',
          'anime_danmaku_map', 'anime_shield_rule', 'anime_search_history',
          'anime_plugin_repo', 'anime_rule', 'anime_setting', 'anime_sync_state', 'anime_sync_pending',
        ]));
        await db.raw.execute('''CREATE TRIGGER fail_follow BEFORE INSERT ON anime_follow
            BEGIN SELECT RAISE(ABORT, 'fixture'); END''');
      } finally {
        await db.close();
      }
      final workspace = await open();
      await expectLater(
        workspace.saveFollow(AnimeFollowRecord(
          subjectId: 'a',
          subject: AnimeSubject(subjectId: 'a', title: '样本', updatedAt: _date),
          status: AnimeFollowStatus.wish,
          updatedAt: _date,
        )),
        throwsA(isA<DatabaseException>()),
      );
      expect(await workspace.loadSubject('a'), isNull);
      expect(await workspace.listFollows(), isEmpty);
    });

    test('五态追番筛选与多字段分词先于分页，四种排序平局稳定', () async {
      final workspace = await open();
      const entries = [
        ('e', AnimeFollowStatus.dropped, 'C', 7.0, 2024, 1),
        ('d', AnimeFollowStatus.onHold, 'C', 7.0, 2024, 1),
        ('c', AnimeFollowStatus.watched, 'A', 8.0, 2025, 2),
        ('b', AnimeFollowStatus.wish, 'B', 9.0, 2023, 3),
        ('a', AnimeFollowStatus.watching, 'D', 6.0, 2026, 4),
      ];
      for (final (id, status, title, score, year, day) in entries) {
        final subject = AnimeSubject(
          subjectId: id,
          title: title,
          aliases: ['星空 $id'],
          tags: [year.toString()],
          ratingScore: score,
          airDate: DateTime.utc(year),
          updatedAt: _date,
        );
        await workspace.saveFollow(AnimeFollowRecord(
          subjectId: id, status: status, subject: subject,
          updatedAt: _date.add(Duration(days: day)),
          comment: id == 'd' ? '下次再看 100%' : '',
        ));
      }
      for (final (id, status, _, _, _, _) in entries) {
        final filtered = await workspace.listFollows(AnimeFollowQuery(status: status));
        expect(filtered.single.subjectId, id);
      }
      Future<String> ids(AnimeFollowSort sort) async =>
          (await workspace.listFollows(AnimeFollowQuery(sort: sort))).map((it) => it.subjectId).join();
      expect(await ids(AnimeFollowSort.recent), 'abcde');
      expect(await ids(AnimeFollowSort.title), 'cbdea');
      expect(await ids(AnimeFollowSort.rating), 'bcdea');
      expect(await ids(AnimeFollowSort.airDate), 'acdeb');
      final matches = await workspace.listFollows(const AnimeFollowQuery(keyword: ' 星空   2024  下次 ', limit: 1));
      expect(matches.single.subjectId, 'd');
      expect((await workspace.listFollows(const AnimeFollowQuery(keyword: '%'))).single.subjectId, 'd');
      expect((await workspace.listFollows(const AnimeFollowQuery(offset: 4, limit: 1))).single.subjectId, 'e');
      final stats = await workspace.stats();
      expect((stats.watchingCount, stats.followCount), (1, 5));
      final old = (await workspace.loadFollow('d'))!;
      await workspace.upsertSubject(AnimeSubject(
        subjectId: 'd', title: '新番名', updatedAt: _date.add(const Duration(days: 1)),
      ));
      await workspace.saveFollow(old.copyWith(status: AnimeFollowStatus.watching));
      expect((await workspace.loadFollow('d'))?.subject?.title, '新番名');
      expect((await workspace.stats()).watchingCount, 2);
      await workspace.saveProgress(_progress('e1', 1));
      await workspace.saveFollow(AnimeFollowRecord(subjectId: 'a', status: AnimeFollowStatus.none, updatedAt: _date));
      await workspace.deleteFollow('b');
      expect(await workspace.loadFollow('a'), isNull);
      expect(await workspace.loadFollow('b'), isNull);
      expect(await workspace.loadProgress('a', 'e1'), isNotNull);
      expect((await workspace.stats()).followCount, 3);
    });

    String manual(int index) => 'local:00000000-0000-4000-8000-${index.toString().padLeft(12, '0')}';

    AnimeFollowRecord following(String id) => AnimeFollowRecord(
      subjectId: id,
      subject: AnimeSubject(subjectId: id, title: '样本', updatedAt: _date),
      status: AnimeFollowStatus.watching,
      updatedAt: _date,
    );

    test('取消追番、单删最后一集和清空历史只回收失去最后关联的手工条目', () async {
      final workspace = await open();
      const online = 'bangumi:12';
      for (final id in [manual(1), manual(2), manual(3), manual(4), online]) {
        await workspace.saveFollow(following(id));
        expect(await workspace.loadSubject(id), isNotNull);
      }
      await workspace.deleteFollow(manual(1));
      expect(await workspace.loadSubject(manual(1)), isNull);
      await workspace.deleteFollow(online);
      expect(await workspace.loadSubject(online), isNotNull);

      await workspace.saveProgress(_progress('e1', 12, subject: manual(2)));
      await workspace.saveProgress(_progress('e2', 13, subject: manual(2)));
      await workspace.deleteFollow(manual(2));
      expect(await workspace.loadSubject(manual(2)), isNotNull);
      await workspace.deleteHistory(manual(2), 'e1');
      expect(await workspace.loadSubject(manual(2)), isNotNull);
      await workspace.deleteHistory(manual(2), 'e2');
      expect(await workspace.loadSubject(manual(2)), isNull);

      for (final id in [manual(3), manual(4), online]) {
        await workspace.saveProgress(_progress('e1', 12, subject: id));
      }
      await workspace.upsertSubject(AnimeSubject(subjectId: manual(5), title: '未观看', updatedAt: _date));
      await workspace.deleteFollow(manual(3));
      await workspace.clearHistory();
      expect(await workspace.listHistory(), isEmpty);
      expect(await workspace.loadSubject(manual(3)), isNull);
      expect((await workspace.loadFollow(manual(4)))?.subject?.title, '样本');
      expect((await workspace.loadSubject(manual(5)))?.title, '未观看');
      expect(await workspace.loadSubject(online), isNotNull);
    });

    test('季、集、校准、源绑定和弹幕映射分别能保留对应的手工条目', () async {
      final workspace = await open();
      final ids = List.generate(5, manual);
      for (final id in ids) {
        await workspace.saveFollow(following(id));
      }
      await workspace.upsertSeason(AnimeSeason(subjectId: ids[0], seasonId: 's'));
      await workspace.upsertEpisode(AnimeEpisode(subjectId: ids[1], seasonId: 's', episodeId: 'e'));
      await workspace.saveSegment(AnimeOpEdSegment(
        subjectId: ids[2], seasonId: 's', cutKey: 'original', updatedAt: _date,
      ));
      await workspace.saveSourceBinding(AnimeSourceBinding(
        subjectId: ids[3], sourceId: 'demo', sourceSubjectId: '12', updatedAt: _date,
      ));
      await workspace.saveDanmakuMap(AnimeDanmakuMap(
        subjectId: ids[4], episodeId: 'e', danmakuId: 'd', updatedAt: _date,
      ));
      for (final id in ids) {
        await workspace.deleteFollow(id);
        expect(await workspace.loadSubject(id), isNotNull, reason: id);
        await workspace.saveProgress(_progress('e', 12, subject: id));
      }
      await workspace.clearHistory();
      for (final id in ids) {
        expect(await workspace.loadSubject(id), isNotNull, reason: id);
      }
    });

    test('保存进度只更新目标一行，迟到的旧进度不回退，单删按番与集区分', () async {
      final workspace = await open();
      await workspace.saveProgress(_progress('e1', 20));
      await workspace.saveProgress(_progress('e2', 30));
      await workspace.saveProgress(_progress('e1', 40, subject: 'b'));
      // 用另一个连接记录每次写入，区分单行更新与内容相同的整表重建。
      final audit = await databaseFactory.openDatabase(dbPath, options: OpenDatabaseOptions(singleInstance: false));
      try {
        final lookup = await audit.rawQuery(
          'EXPLAIN QUERY PLAN SELECT data FROM anime_progress WHERE subject_id=? AND episode_id=?',
          ['a', 'e1'],
        );
        expect(lookup.single['detail'], contains('SEARCH anime_progress USING INDEX'));
        final recent = await audit.rawQuery(
          'EXPLAIN QUERY PLAN SELECT data FROM anime_progress ORDER BY updated_at DESC, subject_id, episode_id LIMIT 50',
        );
        expect(recent.single['detail'], contains('anime_progress_recent'));
        await audit.execute('CREATE TABLE writes (action TEXT, subject TEXT, episode TEXT)');
        for (final verb in ['INSERT', 'UPDATE', 'DELETE']) {
          final row = verb == 'DELETE' ? 'OLD' : 'NEW';
          await audit.execute('''CREATE TRIGGER audit_$verb AFTER $verb ON anime_progress BEGIN
              INSERT INTO writes VALUES ('$verb', $row.subject_id, $row.episode_id); END''');
        }
        await workspace.saveProgress(_progress('e1', 97, completed: true));
        await workspace.saveProgress(_progress('e1', 19));
        expect(await audit.query('writes'), [
          {'action': 'UPDATE', 'subject': 'a', 'episode': 'e1'},
        ]);
      } finally {
        await audit.close();
      }
      final latest = (await workspace.listHistory(limit: 1)).single;
      expect((latest.subjectId, latest.episodeId, latest.positionMs), ('a', 'e1', 97000));
      expect((await workspace.listHistory(keyword: '序章 e2')).single.episodeId, 'e2');
      expect((await workspace.stats()).watchedEpisodes, 1);
      await workspace.deleteHistory('a', 'e1');
      expect(await workspace.loadProgress('a', 'e1'), isNull);
      expect((await workspace.loadProgress('b', 'e1'))?.positionMs, 40000);
      await workspace.clearHistory();
      expect(await workspace.listHistory(), isEmpty);
      expect((await workspace.stats()).watchedEpisodes, 0);
    });

    test('重开保留设置，无痕下暂停写入播放与搜索历史，原记录仍在', () async {
      expect(() => AnimeSettings.fromJson({'incognito': 'true'}), throwsFormatException);
      final first = await openAnimeWorkspace(root);
      const preferences = AnimeSettings(
        startupMode: CinemaStartupMode.rememberLast,
        followLayout: AnimeFollowLayout.list,
        followSort: AnimeFollowSort.title,
        incognito: true,
        skipMode: AnimeSkipMode.ask,
        danmakuEnabled: true,
        danmakuOpacity: 0.6,
        danmakuArea: 0.75,
        offlineQuotaBytes: 2 << 30,
      );
      try {
        final defaults = await first.loadSettings();
        expect(defaults.offlineQuotaBytes, 8 * 1024 * 1024 * 1024);
        expect(defaults.incognito, isFalse);
        await first.saveProgress(_progress('e1', 10));
        await first.saveSearchHistory(AnimeSearchHistoryItem(keyword: '海风', updatedAt: _date));
        await first.saveSettings(preferences);
      } finally {
        await first.close();
      }
      final workspace = await open();
      final prefs = await workspace.loadSettings();
      expect(prefs.toJson(), preferences.toJson());
      await workspace.saveProgress(_progress('e1', 15));
      await workspace.saveProgress(_progress('e2', 30));
      await workspace.saveSearchHistory(AnimeSearchHistoryItem(keyword: '星空', updatedAt: _date));
      expect((await workspace.listHistory()).single.positionMs, 10000);
      expect((await workspace.listSearchHistory()).single.keyword, '海风');
      await workspace.saveSettings(prefs.copyWith(incognito: false));
      await workspace.saveProgress(_progress('e1', 16));
      expect((await workspace.listHistory()).single.positionMs, 16000);
      await workspace.saveSearchHistory(AnimeSearchHistoryItem(keyword: '星空', updatedAt: _date));
      await workspace.deleteSearchHistory('海风');
      expect((await workspace.listSearchHistory()).single.keyword, '星空');
      await workspace.clearSearchHistory();
      expect(await workspace.listSearchHistory(), isEmpty);
    });

    test('季与分集按稳定标识更新，片头片尾校准按季和剪辑隔离', () async {
      final workspace = await open();
      await workspace.upsertSubject(AnimeSubject(subjectId: 'a', title: '海风', bangumiId: 12, updatedAt: _date));
      for (final season in [2, 1]) {
        await workspace.upsertSeason(AnimeSeason(subjectId: 'a', seasonId: 's$season', seasonNumber: season));
      }
      for (final (id, season, n) in [('e3', 's2', 3), ('e2', 's1', 2), ('e1', 's1', 1)]) {
        await workspace.upsertEpisode(AnimeEpisode(subjectId: 'a', episodeId: id, seasonId: season, sortOrder: n));
      }
      await workspace.upsertEpisode(const AnimeEpisode(
        subjectId: 'a', episodeId: 'e2', seasonId: 's1',
        sortOrder: 2, kind: AnimeEpisodeKind.sp, episodeNumber: 1.5,
      ));
      expect((await workspace.loadSubject('a'))?.bangumiId, 12);
      expect((await workspace.listSeasons('a')).map((it) => it.seasonId), ['s1', 's2']);
      final episodes = await workspace.listEpisodes('a', seasonId: 's1');
      expect(episodes.map((it) => it.episodeId), ['e1', 'e2']);
      expect((episodes.last.kind, episodes.last.episodeNumber), (AnimeEpisodeKind.sp, 1.5));
      for (final cut in ['original', 'short']) {
        await workspace.saveSegment(AnimeOpEdSegment(
          subjectId: 'a', seasonId: 's1', cutKey: cut, updatedAt: _date,
          userCalibrated: cut == 'short',
          opStartMs: 2000, opEndMs: cut == 'short' ? 30000 : 57000,
          edStartMs: 980000, edEndMs: 1030000,
        ));
      }
      final segment = (await workspace.loadSegment('a', 's1', 'short'))!;
      expect((segment.opStartMs, segment.opEndMs, segment.userCalibrated), (2000, 30000, true));
      expect((segment.edStartMs, segment.edEndMs), (980000, 1030000));
      expect((await workspace.loadSegment('a', 's1', 'original'))?.opEndMs, 57000);
      expect(await workspace.loadSegment('a', 's2', 'short'), isNull);
    });

    test('源绑定、线路统计、弹幕偏移和屏蔽词按各自身份保存', () async {
      final workspace = await open();
      await workspace.saveSourceBinding(AnimeSourceBinding(
        subjectId: 'a', sourceId: 'demo', sourceSubjectId: '12', roadKey: 'main', updatedAt: _date,
      ));
      await workspace.saveRouteStat(AnimeRouteStat(
        sourceId: 'demo', roadKey: 'main', successes: 4, failures: 1, firstFrameMs: 370, updatedAt: _date,
      ));
      await workspace.saveDanmakuMap(AnimeDanmakuMap(
        subjectId: 'a', episodeId: 'e1', danmakuId: 'd1', offsetMs: -1400, updatedAt: _date,
      ));
      await workspace.saveShieldRule(AnimeShieldRule(ruleId: 's', pattern: '剧透', updatedAt: _date));
      final source = (await workspace.listSourceBindings('a')).single;
      expect((source.sourceSubjectId, source.roadKey), ('12', 'main'));
      final stat = (await workspace.listRouteStats('demo')).single;
      expect((stat.successes, stat.failures, stat.firstFrameMs), (4, 1, 370));
      expect(await workspace.listRouteStats('other'), isEmpty);
      expect((await workspace.loadDanmakuMap('a', 'e1'))?.offsetMs, -1400);
      expect(await workspace.loadDanmakuMap('b', 'e1'), isNull);
      expect((await workspace.listShieldRules()).single.pattern, '剧透');
      await workspace.deleteShieldRule('s');
      expect(await workspace.listShieldRules(), isEmpty);
    });

    test('规则仓和两轨已装规则读取时保留信任来源与权限', () async {
      final workspace = await open();
      final repo = AnimePluginRepo(
        repoId: 'local', name: '测试仓', url: Uri.https('example.org', '/catalog.json'),
        trust: AnimeExtensionTrust.thirdPartyPinned, pinnedPublicKey: 'A' * 43, updatedAt: _date,
      );
      final signed = AnimeInstalledRule(
        ruleId: 's', name: '测试扩展', kind: AnimeRuleKind.sxdAnime,
        repoId: repo.repoId, trust: AnimeExtensionTrust.thirdPartyPinned, updatedAt: _date,
        permissions: const AnimePermissionScope(origins: {'https://example.org'}, allowPost: true),
      );
      final imported = AnimeInstalledRule(
        ruleId: 'i', name: '本机规则', kind: AnimeRuleKind.kazumiJson, updatedAt: _date,
      );
      expect(() => AnimePluginRepo.fromJson({...repo.toJson(), 'pinnedPublicKey': null}), throwsFormatException);
      for (final origin in ['https://127.0.0.1', 'https://user@example.org']) {
        expect(() => AnimePluginRepo.fromJson({...repo.toJson(), 'url': origin}), throwsFormatException);
        expect(
          () => AnimePermissionScope.fromJson({...signed.permissions.toJson(), 'origins': [origin]}),
          throwsFormatException,
        );
      }
      await workspace.savePluginRepo(repo);
      await workspace.saveInstalledRule(signed);
      await workspace.saveInstalledRule(imported);
      expect((await workspace.listPluginRepos()).single.toJson(), repo.toJson());
      expect((await workspace.listInstalledRules()).map((r) => r.toJson()),
          unorderedEquals([signed.toJson(), imported.toJson()]));
      expect((await workspace.stats()).ruleCount, 2);
      await workspace.deleteInstalledRule('s');
      await workspace.deletePluginRepo('local');
      expect(await workspace.listPluginRepos(), isEmpty);
      expect((await workspace.listInstalledRules()).single.trust, AnimeExtensionTrust.userImported);
    });

    test('多实例共享连接，清除后不遗留缓存、旧库与旧设置，普通影院保持原样', () async {
      final workspace = await open();
      final other = await openAnimeWorkspace(root);
      try {
        await other.saveProgress(_progress('e1', 12));
        expect((await workspace.listHistory()).single.episodeId, 'e1');
      } finally {
        await other.close();
      }
      await workspace.saveSettings((await workspace.loadSettings()).copyWith(incognito: true));
      final cinema = File(path.join(root.path, 'toolbox', 'cinema', 'cinema.db'));
      await cinema.parent.create();
      await cinema.writeAsString('keep');
      final cache = File(path.join(root.path, 'toolbox', 'anime', 'cache', 'demo', 'sample'));
      await cache.parent.create(recursive: true);
      await cache.writeAsBytes([1, 2, 3]);
      expect((await workspace.stats()).cacheBytes, 3);
      expect(await File(dbPath).exists(), isTrue);
      await workspace.clearAll();
      expect(await File(dbPath).parent.exists(), isFalse);
      expect(await cinema.readAsString(), 'keep');
      expect((await workspace.loadSettings()).incognito, isFalse);
      expect(await workspace.listHistory(), isEmpty);
      expect((await workspace.stats()).cacheBytes, 0);
      await workspace.saveProgress(_progress('e2', 15));
      expect((await workspace.listHistory()).single.episodeId, 'e2');
    });

    test('iOS 分支清空内容后保留已排除备份的动漫目录', () async {
      final os = debugCampusOsOverride;
      addTearDown(() => debugCampusOsOverride = os);
      debugCampusOsOverride = CampusOs.ios;
      final workspace = await open();
      await workspace.saveProgress(_progress('e1', 23));
      final base = File(dbPath).parent;
      final cache = await Directory(path.join(base.path, 'cache')).create();
      await File(path.join(cache.path, 'sample')).writeAsString('fixture');
      await workspace.clearAll();
      expect(await base.exists(), isTrue);
      expect(await base.list().toList(), isEmpty);
      expect(await workspace.listHistory(), isEmpty);
    });

    test('鸿蒙分支把物理库放入 RDB，清除时同时回收两处动漫目录', () async {
      final previous = await databaseFactory.getDatabasesPath();
      final os = debugCampusOsOverride;
      addTearDown(() async {
        debugCampusOsOverride = os;
        await databaseFactory.setDatabasesPath(previous);
      });
      debugCampusOsOverride = CampusOs.ohos;
      final rdb = path.join(root.path, 'rdb');
      await databaseFactory.setDatabasesPath(rdb);
      final physical = File(path.join(rdb, 'toolbox', 'anime', 'anime.db'));
      final support = File(dbPath).parent;
      final workspace = await open();
      await workspace.saveProgress(_progress('e1', 23));
      expect(await physical.exists(), isTrue);
      expect(await File(dbPath).exists(), isFalse);
      await support.create(recursive: true);
      await File(path.join(support.path, 'sample')).writeAsString('fixture');
      await workspace.clearAll();
      expect(await physical.parent.exists(), isFalse);
      expect(await support.exists(), isFalse);
    });
  });
}
