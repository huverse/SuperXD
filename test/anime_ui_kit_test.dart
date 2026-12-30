import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/anime/anime_webdav_sync.dart';
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart' show AnimeModeStrip;
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_storage_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/toolbox_cover_seal.dart';

import 'anime_ui_support.dart';

class _ShelfDownloads extends Fake implements AnimeDownloadsPort {
  @override
  final downloadTasks = <AnimeDownloadItem>[];
  @override
  Future<void> downloadsReady({bool retry = false}) async {}
  @override
  Stream<void> get downloadChanges => const Stream.empty();
}

void animeServiceTests() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('动漫工作区货架', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    late AnimeGatewayWorkspace workspace;
    late AnimeService service;
    late _ShelfDownloads downloads;
    late Directory root;
    late int publications;
    Future<AnimeService> open() async {
      workspace = await openAnimeGatewayWorkspace(root, network: const OnlineNetworkPolicy());
      final current = AnimeService(
        workspace: workspace,
        bindUi: (_) => AnimeUiPorts(
          downloads: downloads,
          publishAnimeWidget: () async {
            publications++;
          },
        ),
      );
      addTearDown(current.close);
      return current;
    }

    setUp(() async {
      root = await Directory.systemTemp.createTemp('anime-shelves-');
      addTearDown(() => root.delete(recursive: true));
      publications = 0;
      downloads = _ShelfDownloads();
      service = await open();
    });

    final time = DateTime.utc(2025, 1, 1);
    AnimeSubject subject(int id) =>
        AnimeSubject(subjectId: 'bgm:$id', bangumiId: id, title: '合成番剧$id', updatedAt: time);
    AnimeFollowRecord follow(int id, [AnimeFollowStatus status = AnimeFollowStatus.watching]) => AnimeFollowRecord(
      subjectId: 'bgm:$id',
      subject: subject(id),
      status: status,
      updatedAt: time.add(Duration(minutes: id)),
    );
    AnimeWatchProgress progress(int id, {int episode = 1, int position = 30000, bool completed = false}) {
      final played = time.add(Duration(minutes: id, seconds: episode));
      return AnimeWatchProgress(
        subjectId: 'bgm:$id',
        subject: subject(id),
        episodeId: 'ep:$episode',
        episodeTitle: '合成分集$episode',
        sourceId: 'sample',
        roadKey: 'main',
        positionMs: position,
        durationMs: 1440000,
        completed: completed,
        lastPlayedAt: played,
        updatedAt: played.add(const Duration(seconds: 1)),
      );
    }

    test('T19 纯封面布局按网格写出，重开保留纯封面与推荐密度，仅看已下载随会话结束', () async {
      expect(await service.load(), isTrue);
      expect(await service.setFollowLayout(AnimeFollowLayout.cover), isTrue);
      expect(await service.setDiscoverDensity(AnimePosterDensity.comfortable), isTrue);
      expect(service.discoverDensity, AnimePosterDensity.comfortable);
      service.setOnlyDownloaded(true);
      expect(service.onlyDownloaded, isTrue);
      const path = '/SuperXD/anime/snapshot.sxdw';
      final key = AnimeSyncKey.generate();
      final local = (await workspace.readSyncState()).snapshot;
      final bytes = await AnimeWebDavCodec.encode(local, key: key, remotePath: path);
      final remote = await AnimeWebDavCodec.decode(bytes, key: key, remotePath: path);
      expect(remote.preferences.singleWhere((p) => p.name == 'followLayout').value, 'grid');
      await workspace.commitSyncState(await workspace.readSyncState(), local.merge(remote));
      expect((await workspace.loadSettings()).followLayout, AnimeFollowLayout.cover);
      final wire = local.toJson();
      final prefs = (wire['preferences']! as List<Object?>).cast<Map<String, Object?>>();
      final layout = prefs.singleWhere((p) => p['name'] == 'followLayout');
      expect(layout['value'], 'grid');
      layout['value'] = 'cover';
      expect(() => AnimeSyncSnapshot.fromJson(wire), throwsFormatException);
      await service.close();
      service = await open();
      expect(await service.load(), isTrue);
      expect(service.settings.followLayout, AnimeFollowLayout.cover);
      expect(service.discoverDensity, AnimePosterDensity.comfortable);
      expect(service.onlyDownloaded, isFalse);
    });

    test('分页和状态互不挤占，组与标签交集先于分页，切换筛选重算计数', () async {
      const tags = ['原创', '日常'];
      await workspace.saveFollow(follow(1).copyWith(customGroup: '春季', tags: tags));
      await workspace.saveFollow(follow(2, AnimeFollowStatus.watched).copyWith(customGroup: '春季', tags: tags));
      await workspace.saveFollow(follow(3, AnimeFollowStatus.wish).copyWith(customGroup: '春季', tags: ['原创']));
      await workspace.saveFollow(follow(4).copyWith(tags: tags));
      for (var id = 5; id <= 85; id++) {
        await workspace.saveFollow(follow(id));
      }
      expect(await service.load(), isTrue);
      final all = service.followShelf(null);
      final wish = service.followShelf(AnimeFollowStatus.wish);
      expect(service.followShelf(null), same(all));
      expect(await all.reload(), isTrue);
      expect(await wish.reload(), isTrue);
      expect(wish.items.single.subjectId, 'bgm:3');
      expect(all.hasMore, isTrue);
      while (all.hasMore) {
        final before = all.items.length;
        expect(await all.more(), isTrue);
        expect(all.items.length, greaterThan(before));
        expect(all.items.length, lessThanOrEqualTo(85));
      }
      expect(all.items.map((r) => r.subjectId), [for (var id = 85; id >= 1; id--) 'bgm:$id']);
      expect(service.followCounts[null], 85);
      expect(service.followCounts[AnimeFollowStatus.watching], 83);
      expect(service.followGroups, [(name: '春季', count: 3)]);
      expect(
        await service.setFollowFilter((group: '春季', tags: tags.toSet(), unwatchedOnly: true, offlineOnly: false)),
        isTrue,
      );
      expect(service.followFilter.group, '春季');
      expect(all.items.single.subjectId, 'bgm:1');
      expect(wish.items, isEmpty);
      expect(service.followCounts[null], 1);
      expect(service.followCounts[AnimeFollowStatus.watching], 1);
      expect(await service.setFollowFilter(kEmptyAnimeFollowFilter), isTrue);
      expect(service.followCounts[null], 85);
      expect(wish.items.single.subjectId, 'bgm:3');
    });

    test('历史按番批加想看只回读和发布一次，排队的重复请求复核现存追番', () async {
      for (final row in [progress(1), progress(1, episode: 2), progress(2), progress(3)]) {
        await workspace.saveProgress(row);
      }
      final existing = follow(2).copyWith(score: 9, customGroup: '夏季', tags: ['原创']);
      await workspace.saveFollow(existing);
      expect(await service.load(), isTrue);
      final selected = service.history;
      expect(selected, hasLength(4));
      final revision = service.followRevision;
      final previous = publications;
      expect(await service.addHistoryFollows(selected), (added: 2, skipped: 1, failed: 0));
      expect(service.followRevision, revision + 1);
      expect(publications, previous + 1);
      expect(service.followCounts[AnimeFollowStatus.wish], 2);
      final repeated = await Future.wait([service.addHistoryFollows(selected), service.addHistoryFollows(selected)]);
      expect(repeated, everyElement((added: 0, skipped: 3, failed: 0)));
      expect(publications, previous + 3);
      expect(existing.sameRevision(await workspace.loadFollow('bgm:2')), isTrue);
      expect(service.follows.map((row) => row.subjectId), unorderedEquals(['bgm:1', 'bgm:2', 'bgm:3']));
    });

    test('批量改状态复用原同步可见性，仅改组时不推进收藏修改时刻', () async {
      await workspace.commitSyncState(
        await workspace.readSyncState(),
        AnimeSyncSnapshot(
          collections: [
            AnimeSyncCollection(subjectId: 1, updatedAt: time, status: AnimeSyncStatus.wish, isPrivate: true),
          ],
        ),
      );
      expect(await service.load(), isTrue);
      const ids = {'bgm:1'};
      expect(await service.updateFollows(ids, (row) => row.copyWith(customGroup: '本季')), (done: 1, failed: 0));
      expect((await workspace.loadFollow('bgm:1'))!.updatedAt, time);
      expect(await service.updateFollows(ids, (row) => row.copyWith(status: AnimeFollowStatus.watching)), (
        done: 1,
        failed: 0,
      ));
      final entry = (await workspace.readSyncState()).snapshot.collections.single;
      expect(entry.status, AnimeSyncStatus.watching);
      expect(entry.isPrivate, isTrue);
      expect(entry.updatedAt.isAfter(time), isTrue);
      expect(service.followGroups, [(name: '本季', count: 1)]);
    });

    test('自定义组移动、合并、拆除后追番保留，批改和撤销同步更新各栏与对应墓碑', () async {
      await workspace.saveFollow(follow(1).copyWith(customGroup: '春季', score: 8, tags: ['原创']));
      await workspace.saveFollow(follow(2));
      expect(await service.load(), isTrue);
      final watching = service.followShelf(AnimeFollowStatus.watching);
      expect(await watching.reload(), isTrue);
      await service.setFollowCustomGroup('bgm:2', '周末');
      expect(service.followGroups, unorderedEquals([(name: '春季', count: 1), (name: '周末', count: 1)]));
      await service.renameFollowGroup('周末', '春季');
      expect(service.followGroups, [(name: '春季', count: 2)]);
      await service.deleteFollowGroup('春季');
      expect(service.followGroups, isEmpty);
      expect(watching.items, hasLength(2));
      final changed = await service.updateFollows({
        'bgm:1',
        'bgm:2',
        'bgm:99',
      }, (row) => row.copyWith(status: AnimeFollowStatus.wish, comment: '合成短评', customGroup: '夏季'));
      expect(changed, (done: 2, failed: 1));
      expect(watching.items, isEmpty);
      expect(service.followCounts[AnimeFollowStatus.wish], 2);
      final original = (await workspace.loadFollow('bgm:1'))!;
      expect(original.comment, '合成短评');
      expect(original.customGroup, '夏季');
      expect(await service.removeFollows({'bgm:1', 'bgm:2'}), (done: 2, failed: 0));
      expect(service.followCounts[null], 0);
      expect((await workspace.readSyncState()).snapshot.tombstones, hasLength(2));
      expect(await service.restoreFollow(original), isTrue);
      expect((await workspace.loadFollow('bgm:1'))?.toJson(), original.toJson());
      expect(service.followCounts[AnimeFollowStatus.wish], 1);
      expect(service.followGroups, [(name: '夏季', count: 1)]);
      expect((await workspace.readSyncState()).snapshot.tombstones.single.subjectId, 'bgm:2');
    });

    test('仅完成下载的番集进入离线历史，按番筛追番、按集筛历史，不改已有记录', () async {
      for (var id = 1; id <= 2; id++) {
        await workspace.saveFollow(follow(id));
        await workspace.saveProgress(progress(id));
        downloads.downloadTasks.add(
          AnimeDownloadItem(
            taskKey: 'task$id',
            subject: subject(id),
            episodeId: 'ep:1',
            episodeTitle: '合成分集1',
            sourceId: 'sample',
            roadKey: 'main',
            state: id == 1 ? AnimeDownloadState.completed : AnimeDownloadState.running,
          ),
        );
      }
      await workspace.saveProgress(progress(1, episode: 2));
      expect(await service.load(), isTrue);
      final all = service.historyShelf(AnimeHistoryScope.all);
      final online = service.historyShelf(AnimeHistoryScope.online);
      final offline = service.historyShelf(AnimeHistoryScope.offline);
      final follows = service.followShelf(null);
      expect(service.historyShelf(AnimeHistoryScope.offline), same(offline));
      for (final shelf in [all, online, offline]) {
        expect(await shelf.reload(), isTrue);
      }
      expect(all.items, hasLength(3));
      expect(online.items.map((e) => (e.subjectId, e.episodeId)), [('bgm:2', 'ep:1'), ('bgm:1', 'ep:2')]);
      expect(offline.items.single.subjectId, 'bgm:1');
      expect(offline.items.single.episodeId, 'ep:1');
      expect(await follows.reload(), isTrue);
      expect(
        await service.setFollowFilter((group: null, tags: <String>{}, unwatchedOnly: false, offlineOnly: true)),
        isTrue,
      );
      expect(follows.items.single.subjectId, 'bgm:1');
      expect(service.followCounts[null], 1);
      expect(await service.setFollowFilter(kEmptyAnimeFollowFilter), isTrue);
      service.setOnlyDownloaded(true);
      expect(await all.reload(), isTrue);
      expect(await follows.reload(), isTrue);
      expect(all.items.single.episodeId, 'ep:1');
      expect(online.items, isEmpty);
      expect(follows.items.single.subjectId, 'bgm:1');
      expect(await workspace.listHistory(), hasLength(3));
      service.setOnlyDownloaded(false);
      expect(await all.reload(), isTrue);
      expect(all.items, hasLength(3));
    });

    test('撤销一集历史保留原播放时刻、更新时间、线路与进度，另一集仍为删除状态', () async {
      await workspace.saveProgress(progress(1));
      await workspace.saveProgress(progress(1, episode: 2, position: 58000));
      expect(await service.load(), isTrue);
      final shelf = service.historyShelf(AnimeHistoryScope.all);
      expect(await shelf.reload(), isTrue);
      final removed = shelf.items.toList();
      expect(await service.removeHistory(removed), (done: 2, failed: 0));
      expect(shelf.items, isEmpty);
      expect(service.continueWatching, isEmpty);
      expect((await workspace.readSyncState()).snapshot.tombstones, hasLength(2));
      expect(await service.restoreHistory([removed.first]), isTrue);
      expect(shelf.items.single.toJson(), removed.first.toJson());
      expect((await workspace.listHistory()).single.toJson(), removed.first.toJson());
      expect(service.continueWatching.single.positionMs, 58000);
      expect((await workspace.readSyncState()).snapshot.tombstones.single.episodeId, 'ep:1');
    });

    test('继续观看按番去重，过滤短进度、完播、看过和抛弃，隐藏仅作用于指定集', () async {
      await workspace.saveFollow(follow(1, AnimeFollowStatus.watched));
      await workspace.saveFollow(follow(2, AnimeFollowStatus.dropped));
      for (final id in [1, 2, 3, 4]) {
        await workspace.saveProgress(progress(id));
      }
      await workspace.saveProgress(progress(4, episode: 2));
      await workspace.saveProgress(progress(5, position: 29999));
      await workspace.saveProgress(progress(6, position: 1440000, completed: true));
      expect(await service.load(), isTrue);
      expect(service.continueWatching.map((r) => r.subjectId), ['bgm:4', 'bgm:3']);
      expect(service.continueWatching.first.episodeId, 'ep:2');
      service.hideFromContinueWatching('bgm:4', 'ep:2');
      expect(service.continueWatching.single.subjectId, 'bgm:3');
      expect((await workspace.loadProgress('bgm:4', 'ep:2'))?.positionMs, 30000);
      await workspace.saveProgress(progress(4, episode: 3));
      expect(await service.load(), isTrue);
      expect(service.continueWatching.first.episodeId, 'ep:3');
      for (var id = 7; id <= 18; id++) {
        await workspace.saveProgress(progress(id));
      }
      expect(await service.load(), isTrue);
      expect(service.continueWatching.map((r) => r.subjectId), [for (var id = 18; id >= 9; id--) 'bgm:$id']);
    });

    test('清空历史后撤销旧删除无效，过期选择不删除已经续播的进度', () async {
      final original = progress(1);
      final newer = AnimeWatchProgress.fromJson({
        ...original.toJson(),
        'positionMs': 98000,
        'updatedAt': time.add(const Duration(hours: 2)).toIso8601String(),
        'lastPlayedAt': time.add(const Duration(hours: 2)).toIso8601String(),
      }, subject: original.subject);
      await workspace.saveProgress(newer);
      expect(await service.load(), isTrue);
      expect(await service.removeHistory([original]), (done: 0, failed: 1));
      expect((await workspace.loadProgress(original.subjectId, original.episodeId))!.positionMs, 98000);
      final shelf = service.historyShelf(AnimeHistoryScope.all);
      expect(await shelf.reload(), isTrue);
      expect(await service.removeHistory([newer, newer]), (done: 1, failed: 0));
      final clear = service.clearHistory();
      final stale = service.restoreHistory([newer]);
      expect(await clear, isTrue);
      expect(await stale, isFalse);
      expect(shelf.items, isEmpty);
      expect(await workspace.listHistory(), isEmpty);
    });

    test('工作区读取失败时保留已展示的追番和历史，并结束加载', () async {
      await workspace.saveFollow(follow(1));
      await workspace.saveProgress(progress(1));
      expect(await service.load(), isTrue);
      final follows = service.followShelf(null);
      final history = service.historyShelf(AnimeHistoryScope.all);
      expect(await follows.reload(), isTrue);
      expect(await history.reload(), isTrue);
      await workspace.close();
      expect(await follows.reload(), isFalse);
      expect(await history.reload(), isFalse);
      expect(follows.failed && history.failed, isTrue);
      expect(follows.failure, AnimeShelfFailure.refresh);
      expect(history.failure, AnimeShelfFailure.refresh);
      expect(follows.failedAppend || history.failedAppend, isFalse);
      expect(follows.loading || history.loading, isFalse);
      expect(follows.items.single.subjectId, 'bgm:1');
      expect(history.items.single.episodeId, 'ep:1');
    });
  });
}

Widget _kitFrame(Widget child, {double width = 360, double scale = 1, bool reduced = false}) => MaterialApp(
  theme: campusTheme(),
  builder: (context, page) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduced, textScaler: TextScaler.linear(scale)),
    child: page!,
  ),
  home: Scaffold(
    body: Center(
      child: SizedBox(width: width, child: child),
    ),
  ),
);

void animeComponentTests() {
  testWidgets('番剧库错误按分类提供操作，未知异常不显示原文', (tester) async {
    var retries = 0;
    const cases = [
      (AnimeCatalogFailure(AnimeGatewayError.network), '连不上番剧库', '重试'),
      (AnimeCatalogFailure(AnimeGatewayError.http, statusCode: 403), '连不上番剧库', '重试'),
      (AnimeCatalogFailure(AnimeGatewayError.timeout), '番剧库响应太慢', '重试'),
      (AnimeCatalogFailure(AnimeGatewayError.http, statusCode: 503), '番剧库暂时不可用', '重试'),
      (AnimeCatalogFailure(AnimeGatewayError.quotaExceeded), '请求太频繁', '重试'),
      (AnimeCatalogFailure(AnimeGatewayError.denied), '联网设置已关闭动漫浏览', '重试'),
      (AnimeCatalogFailure(AnimeGatewayError.invalidResponse), '番剧库返回了异常数据', '重试'),
      (AnimeCatalogFailure(AnimeGatewayError.tooLarge), '番剧库返回了异常数据', '重试'),
      (AnimeCatalogFailure(AnimeGatewayError.invalidInput), '筛选条件无效', '修改条件'),
    ];
    for (final (error, title, action) in cases) {
      await tester.pumpWidget(_kitFrame(AnimeErrorCard(error: error, onRetry: () => retries++)));
      expect(find.text(title), findsOneWidget);
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }
    expect(retries, cases.length);
    await tester.pumpWidget(_kitFrame(AnimeErrorCard(error: StateError('诊断详情'), onRetry: () {})));
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.textContaining('诊断详情'), findsNothing);
    await tester.pumpWidget(_kitFrame(AnimeErrorCard(error: UnsupportedError('诊断详情'), onRetry: () {})));
    expect(find.text('当前版本尚未接入'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    await tester.pumpWidget(
      _kitFrame(AnimeErrorCard(error: const AnimeCatalogFailure(AnimeGatewayError.cancelled), onRetry: () {})),
    );
    expect(find.text('重试'), findsNothing);
    expect(find.text('加载失败'), findsNothing);
  });

  testWidgets('限流倒计时只解锁重试，窄屏分流操作独立可用', (tester) async {
    var retries = 0, redirects = 0;
    await tester.pumpWidget(
      _kitFrame(
        AnimeErrorCard(
          error: const AnimeCatalogFailure(AnimeGatewayError.rateLimited, retryAfter: Duration(seconds: 2)),
          onRetry: () => retries++,
          divert: [
            (
              label: '去搜索',
              icon: CampusIcons.search,
              onPressed: () {
                redirects++;
              },
            ),
            (label: '本季新番', icon: CampusIcons.today, onPressed: () {}),
          ],
        ),
        width: 320,
        scale: 1.3,
      ),
    );
    expect(find.text('请求太频繁'), findsOneWidget);
    expect(find.text('2 秒后可以重试'), findsOneWidget);
    await tester.tap(find.text('重试'), warnIfMissed: false);
    await tester.tap(find.text('去搜索'));
    expect(redirects, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('1 秒后可以重试'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('秒后可以重试'), findsNothing);
    expect(retries, 0);
    await tester.tap(find.text('重试'));
    expect(retries, 1);
  });

  testWidgets('刷新失败保留旧列表并显示校园时刻，重试由用户触发', (tester) async {
    var retries = 0;
    await tester.pumpWidget(
      _kitFrame(
        Column(
          children: [
            AnimeStaleBar(loadedAt: DateTime.utc(2026, 1, 1, 2, 24), onRetry: () => retries++),
            const Text('已加载番剧'),
          ],
        ),
      ),
    );
    final notice = find.byType(AnimeNoticeBar);
    final bar = tester.getRect(notice);
    expect(bar.height, 48);
    final background = find
        .descendant(
          of: notice,
          matching: find.byWidgetPredicate((widget) => widget is DecoratedBox && widget.decoration is BoxDecoration),
        )
        .first;
    expect(tester.getRect(background), Rect.fromLTRB(bar.left + 16, bar.top, bar.right - 16, bar.bottom));
    expect((tester.widget<DecoratedBox>(background).decoration as BoxDecoration).borderRadius, isNotNull);
    expect(find.textContaining('10:24'), findsOneWidget);
    expect(find.textContaining('刷新失败'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(retries, 1);
    expect(find.text('已加载番剧'), findsOneWidget);
  });

  testWidgets('海报三档按内容列宽分列，纯封面 1.3 倍字号在 380 以下降列', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 800);
    addTearDown(tester.view.reset);
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    addTearDown(service.dispose);
    final item = AnimeSubject(subjectId: 's', title: '星图', updatedAt: DateTime.utc(2026));
    for (final (width, scale, columns) in const [
      (335.0, 1.0, [3, 2, 3]),
      (336.0, 1.0, [3, 2, 4]),
      (379.0, 1.3, [3, 2, 3]),
      (380.0, 1.3, [3, 2, 4]),
      (599.0, 1.0, [3, 2, 4]),
      (600.0, 1.0, [5, 4, 6]),
      (839.0, 1.0, [5, 4, 6]),
      (840.0, 1.0, [6, 5, 8]),
    ]) {
      for (final density in AnimePosterDensity.values) {
        await tester.pumpWidget(
          _kitFrame(
            CustomScrollView(
              slivers: [
                AnimePosterGrid(
                  service: service,
                  subjects: [item],
                  statuses: const {},
                  density: density,
                  progressOf: (_) => '看到 3',
                  onOpen: (_) {},
                ),
              ],
            ),
            width: width,
            scale: scale,
          ),
        );
        final delegate = tester.widget<SliverGrid>(find.byType(SliverGrid)).gridDelegate;
        expect(
          (delegate as SliverGridDelegateWithFixedCrossAxisCount).crossAxisCount,
          columns[density.index],
          reason: '宽 $width，字号 $scale，密度 ${density.name}',
        );
        final size = tester.getSize(find.byType(AnimePosterImage));
        expect(size.height, closeTo(size.width * 1.5, .01));
        final cover = find.byType(AnimePosterImage);
        final inCover = find.descendant(of: cover, matching: find.text(item.title));
        expect(find.text(item.title), findsOneWidget);
        if (density == AnimePosterDensity.cover) {
          expect(inCover, findsOneWidget);
          expect(find.byType(ToolboxCoverSeal), findsNothing);
          final text = tester.widget<Text>(inCover);
          expect((text.style!.fontSize, text.style!.fontWeight), (14, FontWeight.w600));
          expect(text.maxLines, inInclusiveRange(1, 3));
        } else {
          expect(inCover, findsNothing);
          expect(find.byType(ToolboxCoverSeal), findsOneWidget);
        }
        if (density == AnimePosterDensity.grid) expect(find.text('看到 3'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('纯封面读出名次、片名、评分与追番，长按和点选不误开详情', (tester) async {
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    addTearDown(service.dispose);
    final subjects = [
      for (var i = 1; i <= 4; i++)
        AnimeSubject(subjectId: 's$i', title: '星图$i', ratingScore: 9.1, updatedAt: DateTime.utc(2026)),
    ];
    AnimeSubject? held, toggled, opened;
    Future<void> show([Set<String>? selection]) => tester.pumpWidget(
      _kitFrame(
        CustomScrollView(
          slivers: [
            AnimePosterGrid(
              service: service,
              subjects: subjects,
              statuses: const {'s1': AnimeFollowStatus.watching},
              density: AnimePosterDensity.cover,
              rankFrom: 1,
              selection: selection,
              onOpen: (s) => opened = s,
              onToggle: (s) => toggled = s,
              onLongPress: (s) => held = s,
            ),
          ],
        ),
      ),
    );
    await show();
    final first = find.bySemanticsLabel('星图1，9.1 分，在看，第 1 名');
    expect(first, findsOneWidget);
    final palette = CampusPalette.of(tester.element(first));
    for (final (rank, fill, ink) in [
      (1, palette.medalGold, palette.medalGoldForeground),
      (2, palette.medalSilver, palette.medalSilverForeground),
      (3, palette.medalBronze, palette.medalBronzeForeground),
    ]) {
      final marker = find.text('#$rank');
      expect(tester.widget<Text>(marker).style?.color, ink);
      final boxes = tester.widgetList<DecoratedBox>(find.ancestor(of: marker, matching: find.byType(DecoratedBox)));
      expect(boxes.map((box) => box.decoration).whereType<BoxDecoration>().map((box) => box.color), contains(fill));
    }
    expect(find.text('#4'), findsOneWidget);
    await tester.longPress(first);
    expect(held, subjects.first);
    await show({});
    await tester.pumpAndSettle();
    expect(tester.getSemantics(first), isSemantics(isSelected: false, hasTapAction: true));
    await tester.tap(first);
    expect(toggled, subjects.first);
    expect(opened, isNull);
    await show({'s1'});
    await tester.pumpAndSettle();
    expect(tester.getSemantics(first), isSemantics(isSelected: true));
  });

  testWidgets('纯封面缺图长片名避开排名、角标、评分与多选圆环', (tester) async {
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    addTearDown(service.dispose);
    final item = AnimeSubject(
      subjectId: 's', title: '星图港口吹来的风与合成的长片名', ratingScore: 8.6, updatedAt: DateTime.utc(2026),
    );
    for (final (width, scale) in [(320.0, 1.3), (336.0, 1.0), (360.0, 1.3), (380.0, 1.3)]) {
      await tester.pumpWidget(_kitFrame(
        CustomScrollView(slivers: [
          AnimePosterGrid(
            service: service,
            subjects: [item],
            density: AnimePosterDensity.cover,
            statuses: const {'s': AnimeFollowStatus.watching},
            selection: const {},
            rankFrom: 1,
            onOpen: (_) {},
          ),
        ]),
        width: width, scale: scale,
      ));
      await tester.pumpAndSettle();
      final title = tester.getRect(find.text(item.title));
      final ring = find.descendant(
        of: find.byType(AnimePosterGrid),
        matching: find.byWidgetPredicate((widget) =>
            widget is DecoratedBox && widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).shape == BoxShape.circle &&
            (widget.decoration as BoxDecoration).border != null),
      );
      expect(ring, findsOneWidget);
      expect(tester.getSize(ring), const Size.square(24));
      final circle = tester.widget<DecoratedBox>(ring).decoration as BoxDecoration;
      expect(circle.color!.a, closeTo(.55, 1 / 255));
      expect((circle.border! as Border).top.color, Colors.white);
      expect(title.top, greaterThanOrEqualTo(tester.getBottomLeft(find.text('#1')).dy));
      expect(title.top, greaterThanOrEqualTo(tester.getBottomLeft(find.byIcon(CampusIcons.resume)).dy));
      expect(title.bottom, lessThanOrEqualTo(tester.getTopLeft(find.byType(AnimePosterScore)).dy));
      expect(title.bottom, lessThanOrEqualTo(tester.getTopLeft(ring).dy));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('海报副行优先追番进度，宽松版保留放送日，纯封面无图外副行', (tester) async {
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    addTearDown(service.dispose);
    final item = AnimeSubject(
      subjectId: 's', title: '星图', airDate: DateTime.utc(2026, 1, 1), updatedAt: DateTime.utc(2026),
    );
    for (final density in AnimePosterDensity.values) {
      await tester.pumpWidget(_kitFrame(CustomScrollView(slivers: [
        AnimePosterGrid(
          service: service,
          subjects: [item],
          density: density,
          statuses: const {},
          progressOf: (_) => '看到 3',
          subtitleOf: (_) => '周三',
          onOpen: (_) {},
        ),
      ])));
      expect(find.text('2026'), findsNothing);
      expect(find.text('周三'), density == AnimePosterDensity.comfortable ? findsOneWidget : findsNothing);
      expect(find.text('看到 3'), density == AnimePosterDensity.grid ? findsOneWidget : findsNothing);
    }
  });

  testWidgets('T20 骨架延后 150ms 显示，至少保留 300ms，减少动画时静止且只读一次', (tester) async {
    Future<void> show(bool loading) => tester.pumpWidget(
      _kitFrame(AnimeSkeleton.rows(count: 2, loading: loading, child: const Text('加载完成')), reduced: true),
    );
    final boxes = find.byType(CampusSkeletonBox);
    await show(true);
    await tester.pump(const Duration(milliseconds: 149));
    expect(boxes, findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(boxes, findsWidgets);
    expect(find.bySemanticsLabel('正在加载列表'), findsOneWidget);
    final pulse = find.descendant(of: find.byType(CampusSkeletonGroup), matching: find.byType(FadeTransition));
    expect(tester.widget<FadeTransition>(pulse).opacity.value, 1);
    await show(false);
    await tester.pump(const Duration(milliseconds: 299));
    expect(tester.widget<FadeTransition>(pulse).opacity.value, 1);
    expect(find.text('加载完成'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(boxes, findsNothing);
    expect(find.text('加载完成'), findsOneWidget);
  });

  testWidgets('各版式骨架适应窄屏大字号', (tester) async {
    for (final skeleton in [
      for (final density in AnimePosterDensity.values) AnimeSkeleton.posters(density: density, count: 4),
      AnimeSkeleton.airing(count: 2),
      AnimeSkeleton.detail(),
      AnimeSkeleton.episodes(count: 2),
    ]) {
      await tester.pumpWidget(_kitFrame(SingleChildScrollView(child: skeleton), width: 320, scale: 1.3, reduced: true));
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(CampusSkeletonGroup), findsOneWidget);
      expect(find.byType(CampusSkeletonBox), findsWidgets);
      expect(tester.takeException(), isNull);
    }
  });

  test('容量、分集、播放轴与本地标签的写法', () {
    AnimeWatchProgress episode([double number = 0, String title = '']) => AnimeWatchProgress(
      subjectId: 's',
      episodeId: 'e',
      updatedAt: DateTime.utc(2026),
      episodeNumber: number,
      episodeTitle: title,
    );
    expect(animeBytes(0), '0 B');
    expect(animeBytes(860 << 20), '860 MB');
    expect(animeBytes(1229 << 20), '1.2 GB');
    expect(animeEpisodeLabel(episode(12, '原集名')), '第 12 集');
    expect(animeEpisodeLabel(episode(0, '原集名')), '原集名');
    expect(animeEpisodeLabel(episode()), '正片');
    expect(animePositionLabel(const Duration(minutes: 8, seconds: 14), const Duration(minutes: 24)), '08:14 / 24:00');
    expect(kAnimeSuggestedTags, isNotEmpty);
    expect(kAnimeSuggestedTags.toSet(), hasLength(kAnimeSuggestedTags.length));
  });

  testWidgets('宽屏横滚与内容列对齐，首项自行留白', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 600);
    addTearDown(tester.view.reset);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _kitFrame(
        Column(
          children: [
            const AnimeContent(
              width: AnimeWidth.grid,
              child: SizedBox(width: double.infinity, height: 1, key: Key('正文')),
            ),
            AnimeEdgeStrip(
              controller: controller,
              height: 48,
              itemCount: 20,
              itemBuilder: (_, i) => SizedBox(width: 80, child: Text('标签$i')),
            ),
          ],
        ),
        width: 1024,
      ),
    );
    final bounds = tester.getRect(find.byKey(const Key('正文')));
    expect(bounds.width, 900);
    expect(bounds.center.dx, 512);
    expect(tester.getTopLeft(find.text('标签0')).dx, bounds.left + 16);
    expect(tester.widget<ListView>(find.byType(ListView)).clipBehavior, Clip.none);
    controller.jumpTo(48);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('标签0')).dx, bounds.left + 16 - 48);
  });

  testWidgets('追番状态、线路反馈、评分和进度共用主题，读屏可获取进度', (tester) async {
    const labels = {
      AnimeSourceStatus.ok: '可用',
      AnimeSourceStatus.timeout: '超时',
      AnimeSourceStatus.needVerify: '需验证',
      AnimeSourceStatus.rateLimited: '限流',
      AnimeSourceStatus.failed: '不可达',
      AnimeSourceStatus.noMatch: '没有这部番',
      AnimeSourceStatus.denied: '联网受限',
      AnimeSourceStatus.cancelled: '已停止',
      AnimeSourceStatus.coolingDown: '冷却中',
      AnimeSourceStatus.reselect: '需重选',
    };
    await tester.pumpWidget(
      _kitFrame(
        Column(
          children: [
            for (final state in labels.keys) AnimeSourceStateBadge(state: state),
            const AnimeScorePill(score: 0),
            const AnimeScorePill(score: 8.5),
            const AnimeProgressLine(value: .5, label: '看到 12 分钟，共 24 分钟'),
          ],
        ),
      ),
    );
    for (final label in labels.values) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.byType(EndpointStatusPill), findsNWidgets(labels.length - 2));
    expect(find.byType(EndpointTag), findsNWidgets(2));
    expect(find.byType(EndpointHealthPill), findsNothing);
    expect(find.textContaining(RegExp(r'\d+\s*ms')), findsNothing);
    expect(find.text('8.5'), findsOneWidget);
    expect(find.text('0.0'), findsNothing);
    expect(find.bySemanticsLabel('看到 12 分钟，共 24 分钟'), findsOneWidget);
    expect(tester.getSize(find.byType(AnimeProgressLine)).height, 3);
    final p = CampusPalette.of(tester.element(find.byType(AnimeProgressLine)));
    for (final (status, icon, color) in [
      (AnimeFollowStatus.watching, CampusIcons.resume, p.navAccent),
      (AnimeFollowStatus.wish, CampusIcons.bookmark, p.tagColors[1]),
      (AnimeFollowStatus.watched, CampusIcons.success, p.tagColors[2]),
      (AnimeFollowStatus.onHold, CampusIcons.pause, p.onSurfaceVariant),
      (AnimeFollowStatus.dropped, CampusIcons.stop, p.outline),
    ]) {
      expect((status.icon, status.colorOf(p)), (icon, color));
    }
  });

  testWidgets('模式条双开各可关闭，正文不卸载', (tester) async {
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    addTearDown(service.dispose);
    await service.setIncognito(true);
    service.setOnlyDownloaded(true);
    await tester.pumpWidget(_kitFrame(
      AnimeModeStrip(service: service, child: const Text('正文')),
      width: 320,
      scale: 1.3,
    ));
    await tester.pumpAndSettle();
    final page = tester.element(find.text('正文'));
    final hidden = find.byKey(const ValueKey('anime-mode-无痕模式'));
    final downloaded = find.byKey(const ValueKey('anime-mode-仅限已下载'));
    expect(tester.getSize(hidden).height, 32);
    expect(tester.getSize(downloaded).height, 32);
    final close = find.byWidgetPredicate((widget) => widget is IconButton && widget.tooltip == '关闭无痕模式');
    expect(tester.getSize(close), const Size.square(48));
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(service.settings.incognito, isFalse);
    expect(service.onlyDownloaded, isTrue);
    expect(hidden, findsNothing);
    expect(downloaded, findsOneWidget);
    await tester.tap(find.byTooltip('关闭仅限已下载'));
    await tester.pumpAndSettle();
    expect(service.onlyDownloaded, isFalse);
    expect(downloaded, findsNothing);
    expect(tester.element(find.text('正文')), same(page));
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏目录错误保留当前线路与入口，陈旧内容可独立重试或切线', (tester) async {
    var routes = 0, retries = 0;
    await tester.pumpWidget(_kitFrame(
      AnimeErrorCard(
        error: const AnimeCatalogFailure(AnimeGatewayError.network),
        routeStatus: const Text('当前目录线路'),
        onRoutes: () => routes++,
        onRetry: () => retries++,
      ),
      width: 320,
      scale: 1.3,
    ));
    expect(find.byType(CampusActivityEmpty), findsOneWidget);
    expect(find.text('当前目录线路'), findsOneWidget);
    await tester.tap(find.text('线路与测速'));
    expect((routes, retries), (1, 0));
    await tester.pumpWidget(_kitFrame(
      AnimeStaleBar(loadedAt: DateTime.utc(2026), onRetry: () => retries++, onRoutes: () => routes++),
      width: 320,
      scale: 1.3,
    ));
    await tester.tap(find.text('切线'));
    expect((routes, retries), (2, 0));
    await tester.tap(find.text('重试'));
    expect((routes, retries), (2, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('页尾仅在追加失败时提供重试，正常状态无占位和操作', (tester) async {
    var retries = 0;
    Future<void> show(bool loading, bool failed) => tester.pumpWidget(_kitFrame(
      AnimePageFooter(loading: loading, failedAppend: failed, onRetry: () => retries++),
    ));
    await show(false, false);
    expect(tester.getSize(find.byType(AnimePageFooter)).height, 0);
    expect(find.byType(TextButton), findsNothing);
    await show(true, true);
    expect(find.bySemanticsLabel('正在加载'), findsOneWidget);
    expect(find.textContaining('点按重试'), findsNothing);
    await show(false, true);
    await tester.tap(find.text('加载失败，点按重试'));
    expect(retries, 1);
  });
}

class _RouteWorkspace extends FakeAnimeWorkspace {
  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() async => [];

  @override
  Future<void> saveSearchHistory(AnimeSearchHistoryItem item) async {}
}

void main() {
  animeServiceTests();
  animeComponentTests();

  test('货架区分首读和追加失败，追加占锁且重试从原偏移继续', () async {
    final offsets = <int>[];
    final gate = Completer<void>();
    final shelf = AnimeShelf<int>(
      read: (offset, limit) async {
        offsets.add(offset);
        if (offsets.length == 1) throw StateError('首次读取失败');
        if (offsets.length == 3) {
          await gate.future;
          throw StateError('翻页失败');
        }
        return (items: [offset], nextOffset: offset + 72, hasMore: offset == 0);
      },
      run: (read) async {
        await read();
        return true;
      },
    );
    addTearDown(shelf.dispose);
    expect(await shelf.reload(), isFalse);
    expect(shelf.failure, AnimeShelfFailure.initial);
    expect(await shelf.reload(), isTrue);
    final pending = shelf.more();
    expect(shelf.loading, isTrue);
    expect(await shelf.more(), isFalse);
    gate.complete();
    expect(await pending, isFalse);
    expect(shelf.failedAppend, isTrue);
    expect(shelf.items, [0]);
    expect(shelf.hasMore, isTrue);
    expect(await shelf.more(), isTrue);
    expect(shelf.failure, isNull);
    expect(shelf.items, [0, 72]);
    expect(shelf.hasMore, isFalse);
    expect(offsets, [0, 0, 72, 72]);
  });

  test('离线筛选跳过整批空结果并保留首个未消费的原始偏移', () async {
    final offsets = <int>[];
    Future<List<int>> read(int offset, int limit) async {
      offsets.add(offset);
      return [for (var i = offset; i < offset + limit && i < 170; i++) i];
    }
    final first = await readAnimeShelfPage(read, 0, 2, matches: (row) => row >= 128 && row.isEven);
    expect(first.items, [128, 130]);
    expect((first.nextOffset, first.hasMore), (132, true));
    final next = await readAnimeShelfPage(read, first.nextOffset, 2, matches: (row) => row.isEven);
    expect(next.items, [132, 134]);
    expect(offsets, [0, 128, 132]);
  });

  test('首屏刷新失败保留内容，恢复后不拿旧游标拼接新筛选', () async {
    final offsets = <int>[];
    var failed = false;
    final shelf = AnimeShelf<int>(
      read: (offset, limit) async {
        offsets.add(offset);
        if (failed) throw StateError('合成失败');
        return (items: [offsets.length], nextOffset: 50, hasMore: true);
      },
      run: (read) async {
        await read();
        return true;
      },
    );
    addTearDown(shelf.dispose);
    expect(await shelf.reload(), isTrue);
    failed = true;
    expect(await shelf.refreshInQueue(keepPages: false), isFalse);
    expect(shelf.items, [1]);
    failed = false;
    expect(await shelf.more(), isTrue);
    expect(offsets, [0, 0, 0]);
    expect(shelf.items, [3]);
    expect(await shelf.more(), isTrue);
    expect(offsets.last, 50);
    expect(shelf.items, [3, 4]);
  });

  testWidgets('动漫路由传递初始参数，只撤回同一工作区的页面与弹层', (tester) async {
    final service = AnimeService(workspace: _RouteWorkspace());
    addTearDown(service.dispose);
    final subject = AnimeSubject(subjectId: 'local:1', title: '合成番剧', updatedAt: DateTime.utc(2026));
    const episode = AnimeEpisode(subjectId: 'local:1', seasonId: 'season', episodeId: 'ep:1', episodeNumber: 1);
    await animePump(tester, const Scaffold(body: Text('保留的页面')));
    final context = tester.element(find.text('保留的页面'));
    Future<void> check(Future<void> route, Type page, [void Function()? inspect]) async {
      await tester.pumpAndSettle();
      expect(find.byType(page), findsOneWidget);
      inspect?.call();
      service.dismissPages();
      await tester.pumpAndSettle();
      await route;
      expect(find.byType(page), findsNothing);
      expect(find.text('保留的页面'), findsOneWidget);
    }

    await check(AnimeRoutes.detail(context, service, subject, tab: AnimeDetailTab.episodes), AnimeDetailPage, () {
      expect(tester.widget<AnimeDetailPage>(find.byType(AnimeDetailPage)).initialTab, AnimeDetailTab.episodes);
    });
    await check(AnimeRoutes.search(context, service, query: '合成', literalTag: '原创'), AnimeSearchPage, () {
      final search = tester.widget<AnimeSearchPage>(find.byType(AnimeSearchPage));
      expect((search.initialQuery, search.literalTag), ('合成', '原创'));
    });
    await check(AnimeRoutes.imageSearch(context, service), AnimeImageSearchPage);
    await check(AnimeRoutes.sources(context, service, subject, target: episode), AnimeSourceSheet, () {
      expect(tester.widget<AnimeSourceSheet>(find.byType(AnimeSourceSheet)).target, same(episode));
    });
    await check(AnimeRoutes.settings(context, service, section: AnimeSettingsSection.network), AnimeSettingsPage, () {
      final page = tester.widget<AnimeSettingsPage>(find.byType(AnimeSettingsPage));
      expect(page.initialSection, AnimeSettingsSection.network);
    });
    await check(AnimeRoutes.downloads(context, service), AnimeDownloadsPage);
    await check(AnimeRoutes.extensions(context, service, tab: AnimeExtensionsTab.rules), AnimeExtensionsPage, () {
      expect(tester.widget<AnimeExtensionsPage>(find.byType(AnimeExtensionsPage)).initialTab, AnimeExtensionsTab.rules);
    });
    await check(AnimeRoutes.sync(context, service, tab: AnimeSyncTab.webDav), AnimeSyncPage, () {
      expect(tester.widget<AnimeSyncPage>(find.byType(AnimeSyncPage)).initialTab, AnimeSyncTab.webDav);
    });
    final storage = AnimeRoutes.storage(context, service);
    await tester.pumpAndSettle();
    final edit = AnimeRoutes.editFollow(tester.element(find.byType(AnimeStoragePage)), service, subject);
    await tester.pumpAndSettle();
    expect(find.text(subject.title), findsOneWidget);
    service.dismissPages();
    await tester.pumpAndSettle();
    await storage;
    expect(await edit, isFalse);
    expect(find.byType(AnimeStoragePage), findsNothing);
    expect(find.text('保留的页面'), findsOneWidget);
  });
}
