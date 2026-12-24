import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

class _Workspace extends Fake implements AnimeWorkspacePort {
  final pending = Completer<void>();
  final started = Completer<void>();
  final queries = <AnimeFollowQuery>[];
  final saved = <AnimeFollowRecord>[];
  final badgeRequests = <Set<String>>[];

  @override
  Future<Map<String, AnimeFollowStatus>> loadFollowStatuses(Set<String> subjectIds) async {
    badgeRequests.add(subjectIds);
    return {'12': AnimeFollowStatus.watched};
  }
  var settings = const AnimeSettings();
  var failCredentialClear = false;
  int closeCalls = 0;

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async {
    queries.add(query);
    if (query.keyword == '旧') {
      started.complete();
      await pending.future;
    }
    final length = query.offset == 0 ? query.limit : 1;
    return List.generate(length, (i) => AnimeFollowRecord(
      subjectId: '${query.keyword}${query.offset + i}',
      updatedAt: DateTime.utc(2026),
      status: AnimeFollowStatus.watching,
    ));
  }

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async => [
    AnimeWatchProgress(subjectId: '样本', episodeId: '1', updatedAt: DateTime.utc(2026)),
  ];

  @override
  Future<void> saveSettings(AnimeSettings value) async {
    settings = value;
  }

  @override
  Future<void> saveFollow(AnimeFollowRecord record) async {
    saved.add(record);
  }

  @override
  Future<void> deleteFollow(String subjectId) async {}

  @override
  Future<AnimeWorkspaceStats> stats() async => const AnimeWorkspaceStats();

  @override
  Future<void> clearAll() async {
    settings = const AnimeSettings();
    saved.clear();
    if (failCredentialClear) throw StateError('动漫同步凭据清除失败');
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }
}

class _ModeStore extends Fake implements CinemaModePrefStore {
  var startup = CinemaStartupMode.anime;
  var last = CinemaMode.anime;

  @override
  Future<void> saveStartupMode(CinemaStartupMode mode) async {
    startup = mode;
  }

  @override
  Future<void> saveLastMode(CinemaMode mode) async {
    last = mode;
  }
}

void animeServiceTests() {
  test('追番角标按去重后的可见编号一次查询，不走单条读取', () async {
    final workspace = _Workspace();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.close);
    expect(await service.followStatuses([]), isEmpty);
    final ids = List.generate(24, (i) => '$i');
    expect(await service.followStatuses([...ids, '12']), {'12': AnimeFollowStatus.watched});
    expect(workspace.badgeRequests.single, ids.toSet());
  });

  test('晚回的搜索不闪回旧结果，排队时已失效的搜索不查库', () async {
    final workspace = _Workspace();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.close);
    final firstIds = <String>[];
    service.addListener(() {
      if (service.follows.isNotEmpty) firstIds.add(service.follows.first.subjectId);
    });
    final old = service.searchFollows('旧');
    await workspace.started.future;
    final skipped = service.searchFollows('中');
    final latest = service.searchFollows('新');
    workspace.pending.complete();
    await Future.wait([old, skipped, latest]);
    expect(workspace.queries.map((q) => q.keyword), ['旧', '新']);
    expect(firstIds, isNotEmpty);
    expect(firstIds, everyElement('新0'));
    expect(service.loadingFollows, isFalse);
    await service.showWatching();
    expect(service.followKeyword, isEmpty);
    expect(service.followSearchRevision, 1);
    expect(workspace.queries.last.status, AnimeFollowStatus.watching);
  });

  test('加载更多沿用筛选词，偏移量跳过已展示的记录，连续点击只读一页', () async {
    final workspace = _Workspace();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.close);
    expect(await service.searchFollows('样本'), isTrue);
    final shown = service.follows.length;
    expect(service.hasMoreFollows, isTrue);
    await Future.wait([service.loadMoreFollows(), service.loadMoreFollows()]);
    expect(workspace.queries, hasLength(2));
    expect(workspace.queries.last.offset, shown);
    expect(service.follows.last.subjectId, '样本$shown');
    expect(service.follows.length, shown + 1);
    expect(service.hasMoreFollows, isFalse);
  });

  test('关库等待已受理的读写，连续修改不丢设置，关闭后拒绝新写入', () async {
    final workspace = _Workspace();
    final service = AnimeService(workspace: workspace);
    final read = service.searchFollows('旧');
    await workspace.started.future;
    final incognito = service.setIncognito(true);
    final startup = service.setStartupMode(CinemaStartupMode.rememberLast);
    final closing = service.close();
    expect(workspace.closeCalls, 0);
    expect(await service.setIncognito(false), isFalse);
    workspace.pending.complete();
    expect(await Future.wait([read, incognito, startup]), everyElement(isTrue));
    await closing;
    await service.close();
    expect(workspace.closeCalls, 1);
    expect(workspace.settings.incognito, isTrue);
    expect(workspace.settings.startupMode, CinemaStartupMode.rememberLast);
  });

  test('跨页更新保留浏览位置，删除不会缩短交给旧帧的列表', () async {
    final workspace = _Workspace();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.close);
    await service.searchFollows('样本');
    await service.loadMoreFollows();
    final length = service.follows.length;
    final target = service.follows.last;
    expect(await service.changeFollowStatus(target, AnimeFollowStatus.onHold), isTrue);
    expect(service.follows.length, length);
    expect(service.follows.last.status, AnimeFollowStatus.onHold);
    final old = service.follows;
    expect(await service.deleteFollow(target.subjectId), isTrue);
    expect(service.follows.length, length - 1);
    expect(old.last.subjectId, target.subjectId);
    await service.showWatching();
    final first = service.follows.first;
    expect(await service.changeFollowStatus(first, AnimeFollowStatus.wish), isTrue);
    expect(service.follows.map((record) => record.subjectId), isNot(contains(first.subjectId)));
  });

  test('手动添加自填条目与状态一次保存，保留排序并清除旧筛选', () async {
    final workspace = _Workspace();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.close);
    await service.sortFollows(AnimeFollowSort.title);
    await service.filterFollows(AnimeFollowStatus.onHold);
    expect(await service.addLocalFollow('  '), isFalse);
    for (final title in ['合成番.mp4', 'https://example.test', 'C:/作品', '新' * 257]) {
      expect(await service.addLocalFollow(title), isFalse);
    }
    expect(workspace.saved, isEmpty);
    expect(await service.addLocalFollow('  合成星图  '), isTrue);
    final added = workspace.saved.single;
    expect(added.subjectId, startsWith('local:'));
    expect(added.subject?.title, '合成星图');
    expect(added.subject?.subjectId, added.subjectId);
    expect(added.status, AnimeFollowStatus.watching);
    expect(service.followKeyword, '合成星图');
    expect(service.followStatus, isNull);
    expect(service.settings.followSort, AnimeFollowSort.title);
  });

  test('清库后凭据清除失败，仍撤下追番与历史并报告失败', () async {
    final workspace = _Workspace()..failCredentialClear = true;
    final prefs = _ModeStore();
    final service = AnimeService(workspace: workspace, modePrefStore: prefs);
    addTearDown(service.close);
    expect(await service.addLocalFollow('样本'), isTrue);
    expect(await service.searchHistory('样本'), isTrue);
    expect(service.follows, isNotEmpty);
    expect(service.watching, isNotEmpty);
    expect(service.history, isNotEmpty);
    expect(await service.clearAll(), isFalse);
    expect(service.follows, isEmpty);
    expect(service.watching, isEmpty);
    expect(service.history, isEmpty);
    expect(service.historyKeyword, isEmpty);
    expect(service.busy, isFalse);
    expect((prefs.startup, prefs.last), (CinemaStartupMode.normal, CinemaMode.normal));
    workspace.failCredentialClear = false;
    expect(await service.clearAll(), isTrue);
  });

  test('清除后撤销检索，停留在动漫页再选记住上次以当前模式为准', () async {
    final prefs = _ModeStore();
    final service = AnimeService(workspace: _Workspace(), modePrefStore: prefs);
    addTearDown(service.close);
    await service.searchFollows('样本');
    await service.setIncognito(true);
    final clearing = service.clearAll();
    final queued = service.searchFollows('尚未提交');
    expect(await clearing, isTrue);
    await queued;
    expect(service.followKeyword, isEmpty);
    expect(service.follows, isEmpty);
    expect(service.settings.incognito, isFalse);
    expect((prefs.startup, prefs.last), (CinemaStartupMode.normal, CinemaMode.normal));
    expect(await service.setStartupMode(CinemaStartupMode.rememberLast), isTrue);
    expect((prefs.startup, prefs.last), (CinemaStartupMode.rememberLast, CinemaMode.anime));
  });
}
