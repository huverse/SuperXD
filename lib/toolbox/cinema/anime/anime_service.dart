import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/anime_bangumi_routes.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';
import 'package:superxd/toolbox/cinema/anime/anime_shelf.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_ports.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/toolbox_image.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

export 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';
export 'package:superxd/toolbox/cinema/anime/anime_shelf.dart';
export 'package:superxd/toolbox/cinema/anime/anime_ui_ports.dart';

typedef AnimePlayerLauncher = Future<void> Function(
  BuildContext context,
  AnimeService service,
  AnimePlayLaunchRequest request,
);

/// 同一电影院页面的五个分支共享筛选、进度和设置。退出时由持有者调用 close。
class AnimeService extends ChangeNotifier {
  AnimeService({
    required this._workspace,
    this._modePrefStore,
    this._bindUi,
    this.onOpenPlayer,
    this._launcher,
    this.pickImage,
    this.shareCard,
    this.invitation,
    this._mangaAvailable = false,
    this._mangaEnabled,
  });

  final AnimeUiBinding? _bindUi;
  AnimeUiPorts? _ports;
  AnimeUiPorts get ports => _ports ??= _bindPorts();
  AnimeUiPorts _bindPorts() => switch (_workspace) {
    final AnimeGatewayPort gateway when _bindUi != null => _bindUi(gateway),
    _ => AnimeUiPorts.fromWorkspace(_workspace),
  };
  AnimeWorkspacePort get workspace => _workspace;
  bool get danDanConfigured => _workspace is AnimeGatewayPort && _workspace.danDanConfigured;
  final AnimeOpenPlayer? onOpenPlayer;
  final AnimePlayerLauncher? _launcher;
  final ToolboxImagePick? pickImage;
  final Future<void> Function(BuildContext context, ShareCard card)? shareCard;
  // 仅从私信打开的这次选择有效，不写工作区，也不影响其他动漫入口。
  final AnimeSyncPlayShare? invitation;
  final bool _mangaAvailable;
  final bool Function()? _mangaEnabled;
  bool get mangaAvailable => _mangaAvailable && (_mangaEnabled?.call() ?? true);
  int _dataGeneration = 0;
  int get dataGeneration => _dataGeneration;
  Future<void>? _playing;
  Completer<void>? _preparing;
  bool get preparationCancelled => _preparing?.isCompleted == true;
  Future<void>? get cancelPlayback => _preparing?.future;
  void cancelPreparation() {
    final pending = _preparing;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  // 漫画等声明式页面可以覆盖动漫详情，按句柄登记才能撤掉被覆盖的命令式路由。
  final _pages = <Route<Object?>>{};
  void trackRoute(Route<Object?> route) {
    if (_pages.add(route)) unawaited(route.popped.then((_) => _pages.remove(route)));
  }

  Future<T?> pushPage<T>(BuildContext context, Route<T> route) {
    trackRoute(route);
    return Navigator.of(context, rootNavigator: route is CampusSheetRoute<T>).push(route);
  }

  // 与 showCampusSheet 共用弹层路由，在首帧前就登记，灰度收回不用等 builder 执行。
  Future<T?> pushSheet<T>(BuildContext context, WidgetBuilder builder) {
    final navigator = Navigator.of(context, rootNavigator: true);
    final labels = MaterialLocalizations.of(context);
    return pushPage(context, CampusSheetRoute<T>(
      builder: builder,
      capturedThemes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierLabel: labels.scrimLabel,
      barrierOnTapHint: labels.scrimOnTapHint(labels.bottomSheetLabel),
      sheetAnimationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : campusOverlay,
    ));
  }

  bool coverRelayPrompted = false;

  Future<bool> confirmCoverRelay(BuildContext context, {bool prompt = false}) async {
    if (_closing != null || settings.bangumiHostMode == AnimeBangumiHostMode.official) return false;
    if (!prompt && settings.coverRelayConsentGiven) return true;
    final generation = dataGeneration;
    final agreed = await showCoverRelayConsentSheet(context, pushSheet: pushSheet<bool>);
    return agreed && _closing == null && generation == dataGeneration &&
        settings.bangumiHostMode != AnimeBangumiHostMode.official;
  }

  // 清除工作区时只撤回播放器的弹层，保留正在发起清除的设置页。
  final _playerOverlays = <VoidCallback>{};

  VoidCallback watchPlayerReset(VoidCallback dismiss) {
    _playerOverlays.add(dismiss);
    return () => _playerOverlays.remove(dismiss);
  }

  void _dismissPlayers() {
    for (final dismiss in _playerOverlays.toList()) {
      dismiss();
    }
    _playerOverlays.clear();
  }

  void dismissPages() {
    cancelPreparation();
    _dismissPlayers();
    for (final route in _pages.toList().reversed) {
      if (route.isActive) route.navigator?.removeRoute(route);
    }
    _pages.clear();
  }

  int _followRevision = 0;
  int get followRevision => _followRevision;
  int _historyRevision = 0;
  int get historyRevision => _historyRevision;

  // 手动标记不改变播放排序，但可能使同线路的待看下一集失效。
  void progressSaved(int generation) {
    if (_closing != null || generation != dataGeneration) return;
    _historyRevision++;
    notifyListeners();
  }

  List<AnimeWatchProgress> _recentHistory = const [];
  List<AnimeWatchProgress> get recentHistory => _recentHistory;

  Future<void> resume(BuildContext context, AnimeWatchProgress progress) => openPlayer(
    context,
    AnimePlayLaunchRequest(
      subject: progress.subject ?? AnimeSubject(
        subjectId: progress.subjectId,
        title: progress.subjectId,
        updatedAt: progress.updatedAt,
      ),
      sourceId: progress.sourceId,
      progress: progress,
    ),
  );

  Future<void> openPlayer(BuildContext context, AnimePlayLaunchRequest request) async {
    if (_playing != null || _closing != null) return;
    if (invitation case final card? when !card.matchesEpisode(request.subject, request.episode)) {
      showCampusToast(context, '请选择邀请中的《${card.title}》${card.episodeLabel}');
      return;
    }
    final done = Completer<void>();
    _playing = done.future;
    final pending = _preparing = Completer<void>();
    try {
      final open = onOpenPlayer;
      final launch = _launcher;
      if (open != null) {
        await open(request);
      } else if (launch != null) {
        await launch(context, this, request);
      } else {
        await showCampusNotice(context, '当前版本尚未接入动漫播放器。', title: '暂时无法播放');
        return;
      }
      if (_closing == null) _refreshSettings();
      if (_closing == null && !settings.incognito) {
        // _run 入队时同步通知分集独立回读。即使历史列表失败也不能沿用起播前的快照。
        _historyRevision++;
        await _run('refresh_progress', () => _reloadHistory(advanceRevision: false), write: false);
      }
    } catch (error, stack) {
      campusLog('[Anime] action=play errorType=${error.runtimeType}\n$stack');
      if (context.mounted) showCampusToast(context, '播放失败，请重新选择片源');
    } finally {
      if (identical(_playing, done.future)) _playing = null;
      if (identical(_preparing, pending)) _preparing = null;
      if (!pending.isCompleted) pending.complete();
      done.complete();
    }
  }

  Future<Map<String, AnimeFollowStatus>> followStatuses(Iterable<String> subjectIds) async {
    final generation = dataGeneration;
    final ids = subjectIds.toSet();
    if (_closing != null || ids.isEmpty) return const {};
    // 已加载的完整追番列表直接覆盖角标。其余只批量读取新增条目的编号和状态。
    if (_followRevision > 0 && followKeyword.isEmpty && followStatus == null && !_follows.loading &&
        follows.length == stats.followCount) {
      return {for (final row in follows) if (ids.contains(row.subjectId)) row.subjectId: row.status};
    }
    final statuses = await _workspace.loadFollowStatuses(ids);
    return generation == dataGeneration ? statuses : const {};
  }

  Future<Map<AnimeFollowStatus?, int>> countFollowsByStatus() => _workspace.countFollowsByStatus();

  final _followShelves = <AnimeFollowStatus?, AnimeShelf<AnimeFollowRecord>>{};
  final _historyShelves = <AnimeHistoryScope, AnimeShelf<AnimeWatchProgress>>{};
  AnimeFollowFilter _followFilter = kEmptyAnimeFollowFilter;
  AnimeFollowFilter get followFilter => _followFilter;
  Map<AnimeFollowStatus?, int> _followCounts = Map.unmodifiable(_emptyCounts());
  Map<AnimeFollowStatus?, int> get followCounts => _followCounts;
  List<({String name, int count})> _followGroups = const [];
  List<({String name, int count})> get followGroups => _followGroups;
  bool _onlyDownloaded = false;
  bool get onlyDownloaded => _onlyDownloaded;
  AnimePosterDensity get discoverDensity => AnimePosterDensity.values[settings.readDefault(AnimeDefault.discoverDensity)];

  Future<bool> setDiscoverDensity(AnimePosterDensity density) =>
      _run('discover_density', () => _save((s) => s.withDefault(AnimeDefault.discoverDensity, density.index)));

  void setOnlyDownloaded(bool value) {
    if (_closing != null || _onlyDownloaded == value) return;
    _onlyDownloaded = value;
    unawaited(_run('only_downloaded', () async {
      if (value != onlyDownloaded) return;
      try {
        await _refreshFollowShelves(keepPages: false);
      } finally {
        await _refreshHistoryShelves(keepPages: false);
      }
    }, write: false));
  }

  Future<bool> setFollowLayout(AnimeFollowLayout layout) =>
      updateSettings((settings) => settings.copyWith(followLayout: layout));

  Future<bool> setFollowFilter(AnimeFollowFilter filter) {
    final next = (
      group: filter.group?.trim(),
      tags: Set<String>.unmodifiable(filter.tags),
      unwatchedOnly: filter.unwatchedOnly,
      offlineOnly: filter.offlineOnly,
    );
    return _run('filter_follows', () async {
      _followFilter = next;
      await _refreshFollowShelves(keepPages: false);
    }, write: false).then((ok) => ok && !_followShelves.values.any((shelf) => shelf.failed));
  }

  Future<bool> _runShelf(Future<void> Function() task) => _run('shelf', task, write: false);

  AnimeShelf<AnimeFollowRecord> followShelf(AnimeFollowStatus? status) => _followShelves.putIfAbsent(
    status,
    () => AnimeShelf(
      run: _runShelf,
      read: (offset, limit) async {
        final filter = followFilter;
        final offline = filter.offlineOnly || onlyDownloaded ? await _downloaded() : null;
        return readAnimeShelfPage(
          (start, size) => _workspace.listFollows(AnimeFollowQuery(
            status: status,
            customGroup: filter.group,
            sort: settings.followSort,
            offset: start,
            limit: size,
          )),
          offset,
          limit,
          matches: offline != null || filter.unwatchedOnly || filter.tags.isNotEmpty
              ? (row) => _matchesFollow(row, filter, offline)
              : null,
        );
      },
    ),
  );

  AnimeShelf<AnimeWatchProgress> historyShelf(AnimeHistoryScope scope) => _historyShelves.putIfAbsent(
    scope,
    () => AnimeShelf(
      run: _runShelf,
      read: (offset, limit) async {
        final onlyLocal = onlyDownloaded;
        if (onlyLocal && scope == AnimeHistoryScope.online) {
          return (items: const <AnimeWatchProgress>[], nextOffset: 0, hasMore: false);
        }
        final offline = onlyLocal || scope != AnimeHistoryScope.all ? await _downloaded() : null;
        return readAnimeShelfPage(
          (start, size) => _workspace.listHistory(offset: start, limit: size),
          offset,
          limit,
          matches: offline == null ? null : (row) => offline.hasEpisode(row) != (scope == AnimeHistoryScope.online),
        );
      },
    ),
  );

  // 下载任务可能已从完成列表清除。真实工作区按成品索引判断，旧适配器按已完成任务判断。
  Future<AnimeOfflineIndex> _downloaded() async {
    final downloads = ports.downloads;
    await downloads?.downloadsReady();
    return currentOfflineIndex();
  }

  AnimeOfflineIndex currentOfflineIndex() {
    final downloads = ports.downloads;
    if (downloads case final AnimeOfflineIndexPort port) return port.offlineIndex;
    final episodes = {
      for (final item in downloads?.downloadTasks ?? const <AnimeDownloadItem>[])
        if (item.state == AnimeDownloadState.completed)
          (item.subject.subjectId, item.episodeId, item.sourceId, item.roadKey, item.sourceDigest),
    };
    final subjects = episodes.map((item) => item.$1).toSet();
    return (
      hasSubject: subjects.contains,
      hasEpisode: (AnimeWatchProgress row) => episodes.contains((row.subjectId, row.episodeId, row.sourceId, row.roadKey, row.sourceDigest)),
    );
  }

  static bool _matchesFollow(AnimeFollowRecord row, AnimeFollowFilter filter, AnimeOfflineIndex? offline) =>
      (filter.group == null || row.customGroup == filter.group) &&
      (!filter.unwatchedOnly || row.status != AnimeFollowStatus.watched) &&
      (offline == null || offline.hasSubject(row.subjectId)) &&
      filter.tags.every((tag) => row.tags.contains(tag) || row.subject?.tags.contains(tag) == true);

  static Map<AnimeFollowStatus?, int> _emptyCounts() => {
    null: 0,
    for (final status in AnimeFollowStatus.values) if (status != AnimeFollowStatus.none) status: 0,
  };

  Future<void> _refreshFollowShelves({bool keepPages = true}) async {
    try {
      await _refreshCounts();
    } finally {
      for (final shelf in _followShelves.values.toList()) {
        await shelf.refreshInQueue(keepPages: keepPages);
      }
    }
  }

  Future<void> _refreshCounts() async {
    final filter = followFilter;
    final offline = filter.offlineOnly || onlyDownloaded ? await _downloaded() : null;
    final counts = _emptyCounts();
    final groups = <String, int>{};
    final unfiltered = filter.group == null && filter.tags.isEmpty && !filter.unwatchedOnly && offline == null;
    final complete = followStatus == null && followKeyword.isEmpty && !hasMoreFollows && !loadingFollows &&
        follows.length >= stats.followCount;
    void collect(Iterable<AnimeFollowRecord> rows, {bool count = true}) {
      for (final row in rows) {
        if (row.customGroup.isNotEmpty) groups.update(row.customGroup, (n) => n + 1, ifAbsent: () => 1);
        if (count && _matchesFollow(row, filter, offline)) {
          counts[null] = counts[null]! + 1;
          counts[row.status] = (counts[row.status] ?? 0) + 1;
        }
      }
    }

    if (complete) {
      collect(follows);
    } else if (stats.followCount > 0) {
      // 无筛选时仅需一次 GROUP BY。旧端口只列出组名，有组或二次筛选时按页汇总。
      if (unfiltered) counts.addAll(await _workspace.countFollowsByStatus());
      if (!unfiltered || (await _workspace.listCustomGroups()).isNotEmpty) {
        const size = 128;
        for (var start = 0; start < stats.followCount; start += size) {
          final rows = await _workspace.listFollows(AnimeFollowQuery(offset: start, limit: size));
          collect(rows, count: !unfiltered);
          if (rows.length < size) break;
        }
      }
    }
    _followCounts = Map.unmodifiable(counts);
    _followGroups = List.unmodifiable([
      for (final key in groups.keys.toList()..sort()) (name: key, count: groups[key]!),
    ]);
  }

  Future<void> recheckHistory(AnimeHistoryScope scope) async {
    final shelf = historyShelf(scope);
    await _runShelf(() async {
      await shelf.refreshInQueue();
    });
  }

  Future<void> _refreshHistoryShelves({bool keepPages = true}) async {
    for (final shelf in _historyShelves.values.toList()) {
      await shelf.refreshInQueue(keepPages: keepPages);
    }
  }

  final _hiddenEpisodes = <(String, String)>{};
  List<AnimeWatchProgress> _candidates = const [];
  Map<String, AnimeFollowStatus> _candidateStatuses = const {};
  List<AnimeWatchProgress> get continueWatching => settings.incognito ? const [] : List.unmodifiable(
    _candidates.where((row) {
      final status = _candidateStatuses[row.subjectId];
      return status != AnimeFollowStatus.watched && status != AnimeFollowStatus.dropped &&
          !_hiddenEpisodes.contains((row.subjectId, row.episodeId));
    }).take(10),
  );

  void hideFromContinueWatching(String subjectId, String episodeId) {
    if (_closing != null || !_hiddenEpisodes.add((subjectId, episodeId))) return;
    notifyListeners();
  }

  Future<void> _refreshCandidateStatuses() async {
    if (_candidates.isNotEmpty) {
      _candidateStatuses = await followStatuses(_candidates.map((row) => row.subjectId));
    }
  }

  Future<void> _reloadFollows() async {
    await _follows.read(_readFollows, keepPages: true);
    await _refreshOverview();
  }

  Future<void> _reloadHistory({bool advanceRevision = true}) async {
    await _history.read(_readHistory, keepPages: true);
    await _refreshRecent(advanceRevision: advanceRevision);
    _stats = await _workspace.stats();
  }

  Future<bool> setFollowCustomGroup(String subjectId, String? group) => _run('group_follow', () async {
    await _workspace.setFollowCustomGroup(subjectId, group);
    await _reloadFollows();
  });

  Future<bool> renameFollowGroup(String from, String to) => _changeGroup(from.trim(), to.trim());

  Future<bool> deleteFollowGroup(String name) => _changeGroup(name.trim(), null);

  Future<bool> _changeGroup(String from, String? to) => _run('group_follow', () async {
    if (from.isEmpty || to == '') throw const FormatException('分组名为空');
    if (to == null) {
      await _workspace.deleteCustomGroup(from);
    } else {
      await _workspace.renameCustomGroup(from, to);
    }
    final filter = followFilter;
    if (filter.group == from) {
      _followFilter = (
        group: to, tags: filter.tags, unwatchedOnly: filter.unwatchedOnly, offlineOnly: filter.offlineOnly,
      );
    }
    await _reloadFollows();
  });

  // 状态与分组复用批量端口，保留工作区私有字段和分层更新时间。评价按变换后的完整记录保存。
  Future<AnimeBatchResult> updateFollows(
    Set<String> ids,
    AnimeFollowRecord Function(AnimeFollowRecord) change,
  ) async {
    final selected = Set.of(ids);
    if (selected.isEmpty) return (done: 0, failed: 0);
    var done = 0;
    await _run('update_follows', () async {
      final grouped = <(AnimeFollowStatus?, String?), List<String>>{};
      for (final id in selected) {
        try {
          final before = await _workspace.loadFollow(id);
          if (before == null) continue;
          final next = change(before);
          if (next.subjectId != id) continue;
          final status = before.status == next.status ? null : next.status;
          final group = before.customGroup == next.customGroup ? null : next.customGroup;
          if (status == AnimeFollowStatus.none ||
              before.copyWith(status: status, customGroup: group, updatedAt: next.updatedAt).sameRevision(next)) {
            if (status == null && group == null) {
              done++;
            } else {
              (grouped[(status, group)] ??= []).add(id);
            }
          } else {
            final now = DateTime.now().toUtc();
            final edited = now.isAfter(before.updatedAt) ? now : before.updatedAt.add(const Duration(microseconds: 1));
            await _workspace.saveFollow(next.updatedAt.isAfter(before.updatedAt) ? next : next.copyWith(updatedAt: edited));
            done++;
          }
        } catch (error, stack) {
          campusLog('[Anime] action=update_follow errorType=${error.runtimeType}\n$stack');
        }
      }
      for (final entry in grouped.entries) {
        try {
          await _workspace.batchUpdateFollows(entry.value, status: entry.key.$1, customGroup: entry.key.$2);
          done += entry.value.length;
        } catch (error, stack) {
          campusLog('[Anime] action=update_group errorType=${error.runtimeType}\n$stack');
        }
      }
      await _reloadFollows();
    });
    return (done: done, failed: selected.length - done);
  }

  Future<AnimeBatchResult> removeFollows(Set<String> ids) async {
    if (ids.isEmpty) return (done: 0, failed: 0);
    final selected = Set.of(ids);
    var done = 0;
    await _run('remove_follows', () async {
      final existing = await _workspace.loadFollowStatuses(selected);
      final removing = selected.where(existing.containsKey).toList();
      await _workspace.batchDeleteFollows(removing);
      _removedFollows = removing.toSet();
      done = removing.length;
      await _reloadFollows();
    });
    return (done: done, failed: selected.length - done);
  }

  /// 按番计数，保留多集快照交给工作区在同一事务内核对。回读失败不能把已提交的新增报成未写入。
  Future<AnimeHistoryFollowResult> addHistoryFollows(Iterable<AnimeWatchProgress> rows) async {
    final selected = List.of(rows);
    final count = selected.map((row) => row.subjectId).toSet().length;
    if (count == 0) return (added: 0, skipped: 0, failed: 0);
    final generation = dataGeneration;
    final requestedAt = DateTime.now().toUtc();
    var added = 0;
    var skipped = 0;
    await _run('add_history_follows', () async {
      if (generation != dataGeneration) {
        skipped = count;
        return;
      }
      added = await _workspace.addHistoryFollows(selected, requestedAt: requestedAt);
      skipped = count - added;
      // 事务也可能发现别处刚加入的追番，一并刷新角标。
      await _reloadFollows();
    });
    return (added: added, skipped: skipped, failed: count - added - skipped);
  }

  // 旧请求不能跨越清库或清空历史。每次只接受上次成功移除的同一批编号。
  Set<String> _removedFollows = const {};
  final _removedHistory = <(String, String), DateTime>{};

  Future<AnimeBatchResult> removeHistory(List<AnimeWatchProgress> rows) async {
    final selected = {for (final row in rows) (row.subjectId, row.episodeId): row};
    if (selected.isEmpty) return (done: 0, failed: 0);
    var done = 0;
    await _run('remove_history', () async {
      _removedHistory.clear();
      for (final entry in selected.entries) {
        final key = entry.key;
        try {
          final current = await _workspace.loadProgress(key.$1, key.$2);
          if (current == null || current.updatedAt != entry.value.updatedAt || current.lastPlayedAt == null) continue;
          await _workspace.deleteHistory(key.$1, key.$2);
          _removedHistory[key] = current.updatedAt;
          done++;
        } catch (error, stack) {
          campusLog('[Anime] action=remove_history_item errorType=${error.runtimeType}\n$stack');
        }
      }
      await _reloadHistory();
    });
    return (done: done, failed: selected.length - done);
  }

  Future<bool> restoreFollow(AnimeFollowRecord record) => _run('restore_follow', () async {
    final id = record.subjectId;
    if (record.status == AnimeFollowStatus.none || !_removedFollows.contains(id) ||
        await _workspace.loadFollow(id) != null) {
      throw StateError('追番记录已变更');
    }
    if (_workspace case final AnimeUndoPort undo) {
      await undo.restoreDeletedFollow(record);
    } else {
      await _workspace.saveFollow(record);
    }
    if (!record.sameRevision(await _workspace.loadFollow(id))) throw StateError('未恢复原追番记录');
    _removedFollows.remove(id);
    await _reloadFollows();
  });

  Future<bool> restoreHistory(List<AnimeWatchProgress> rows) {
    final restoring = List.of(rows);
    return _run('restore_history', () async {
      try {
        for (final row in restoring) {
          final key = (row.subjectId, row.episodeId);
          if (_removedHistory[key] != row.updatedAt || await _workspace.loadProgress(key.$1, key.$2) != null) {
            throw StateError('播放记录已变更');
          }
          if (_workspace case final AnimeUndoPort undo) {
            await undo.restoreDeletedHistory(row);
          } else {
            await _workspace.saveProgress(row);
          }
          // 无痕与删除水位都会让保存被忽略，实际回读后才能提示已撤销。
          final saved = await _workspace.loadProgress(key.$1, key.$2);
          if (saved == null || saved.updatedAt != row.updatedAt || saved.lastPlayedAt != row.lastPlayedAt ||
              saved.positionMs != row.positionMs) {
            throw StateError('未恢复原播放记录');
          }
          _removedHistory.remove(key);
        }
      } finally {
        await _reloadHistory();
      }
    });
  }

  Future<List<AnimeFollowRecord>> listWatchingForTimeline() async {
    final generation = dataGeneration;
    if (_closing != null) return const [];
    // 小库在看摘要已经覆盖全部，不必在切栏时再次读盘。
    if (_followRevision > 0 && watching.length == stats.watchingCount) return watching;
    final records = await _workspace.listWatchingForTimeline();
    return generation == dataGeneration ? records : const [];
  }

  /// 时间表独立于历史页的搜索和已展开页数。无痕模式不读取续播目标。
  Future<Map<String, AnimeTimelineProgress>> loadTimelineProgress(Iterable<String> subjectIds) async {
    final generation = dataGeneration;
    final revision = historyRevision;
    if (_closing != null || settings.incognito) return const {};
    final ids = subjectIds.toSet();
    if (ids.isEmpty) return const {};
    final result = await _workspace.loadTimelineProgress(ids);
    if (generation != dataGeneration || revision != historyRevision || settings.incognito) return const {};
    return result;
  }

  // 未绑定在线目录时，沿用工作区已经索引的片名、别名和标签，按两份原始列表的偏移分页。
  Future<AnimeSubjectsPage> searchLocal(String query, {required int offset}) async {
    const limit = 20;
    final keyword = query.startsWith('tag:') ? query.substring(4).trim() : query;
    if (keyword.isEmpty) throw const FormatException();
    final (followed, watched) = await (
      _workspace.listFollows(AnimeFollowQuery(keyword: keyword, offset: offset, limit: limit + 1)),
      settings.incognito
          ? Future.value(const <AnimeWatchProgress>[])
          : _workspace.listHistory(keyword: keyword, offset: offset, limit: limit + 1),
    ).wait;
    return AnimeSubjectsPage(
      items: [
        for (final item in followed.take(limit)) ?item.subject,
        for (final item in watched.take(limit)) ?item.subject,
      ],
      hasMore: followed.length > limit || watched.length > limit,
      nextOffset: offset + limit,
    );
  }

  // 结果与权限都以实际轮到写入时为准，清空前发出的请求不写入新一代历史。
  Future<bool> rememberSearch(String query, int generation) => _run('remember_search', () async {
    if (generation != dataGeneration || settings.incognito) return;
    await _workspace.saveSearchHistory(AnimeSearchHistoryItem(keyword: query, updatedAt: DateTime.now().toUtc()));
  });

  Future<bool> deleteSearchHistory(String keyword) =>
      _run('delete_search', () => _workspace.deleteSearchHistory(keyword));

  Future<bool> clearSearchHistory() => _run('clear_search', _workspace.clearSearchHistory);

  /// 长按推荐或搜索结果时，工作区在插入想看前复核并发产生的追番。
  Future<({bool saved, AnimeFollowStatus? previous})> addWishIfMissing(AnimeSubject subject) async {
    final generation = dataGeneration;
    final requestedAt = DateTime.now().toUtc();
    AnimeFollowStatus? previous;
    var saved = false;
    await _run('add_follow', () async {
      if (generation != dataGeneration) return;
      previous = await _workspace.addWishIfMissing(subject, requestedAt: requestedAt);
      saved = true;
      await _reloadFollows();
    });
    return (saved: saved, previous: previous);
  }

  Future<bool> saveFollow(AnimeFollowRecord record) {
    if (record.status == AnimeFollowStatus.none) return deleteFollow(record.subjectId);
    return _run('save_follow', () async {
      await _workspace.saveFollow(record);
      final visible = followStatus == null || followStatus == record.status;
      if (follows.any((row) => row.subjectId == record.subjectId)) {
        _follows.replace((row) => row.subjectId == record.subjectId, visible ? record : null);
      } else if (visible) {
        await _follows.read(_readFollows);
      }
      await _refreshOverview();
    });
  }

  Future<bool> updateSettings(AnimeSettings Function(AnimeSettings) change) =>
      _run('settings', () => _save(change));

  Future<bool> updateMaintenance(Future<void> Function() task) => _run('update_maintenance', task);

  Future<bool> saveDefault<T extends Object>(AnimeDefault<T> key, T value, {bool Function()? canSave}) {
    final generation = dataGeneration;
    return _run('save_default', () async {
      if (generation != dataGeneration || canSave?.call() == false) throw StateError('动漫工作区已切换');
      await ports.defaults!.saveDefault(key, value);
      _refreshSettings();
    });
  }

  StreamSubscription<void>? _routeChanges;

  void _refreshSettings() {
    if (_workspace case final AnimeSettingsUpdater updater) {
      _settings = _modePrefStore == null
          ? updater.currentSettings
          : updater.currentSettings.copyWith(startupMode: settings.startupMode);
    }
  }

  final AnimeWorkspacePort _workspace;
  final CinemaModePrefStore? _modePrefStore;
  final _follows = _Page<AnimeFollowRecord>();
  final _history = _Page<AnimeWatchProgress>();

  AnimeSettings _settings = const AnimeSettings();
  AnimeSettings get settings => _settings;
  AnimeWorkspaceStats _stats = const AnimeWorkspaceStats();
  AnimeWorkspaceStats get stats => _stats;
  List<AnimeFollowRecord> _watching = const [];
  List<AnimeFollowRecord> get watching => _watching;

  AnimeFollowStatus? _followStatus;
  AnimeFollowStatus? get followStatus => _followStatus;
  List<AnimeFollowRecord> get follows => _follows.items;
  String get followKeyword => _follows.keyword;
  bool get hasMoreFollows => _follows.hasMore;
  bool get loadingFollows => _follows.loading;
  bool get failedAppendFollows => _follows.failedAppend;
  int get followSearchRevision => _follows.searchRevision;

  List<AnimeWatchProgress> get history => _history.items;
  String get historyKeyword => _history.keyword;
  bool get hasMoreHistory => _history.hasMore;
  bool get loadingHistory => _history.loading;
  bool get failedAppendHistory => _history.failedAppend;
  int get historySearchRevision => _history.searchRevision;

  Future<void> _pending = Future.value();
  Future<void>? _closing;
  int _writes = 0;
  bool get busy => _writes != 0;

  Future<bool> _publishWidget() async {
    try {
      await ports.publishAnimeWidget?.call();
      return true;
    } catch (error, stack) {
      campusLog('[AnimeWidget] action=publish errorType=${error.runtimeType}\n$stack');
      return false;
    }
  }

  // 清空与关库须等本页发起的读写全部结束。过期查询在轮到执行前、结果返回后各检查一次。
  Future<bool> _run(String action, Future<void> Function() task, {bool write = true}) {
    if (_closing != null) return Future.value(false);
    if (write) _writes++;
    final result = _pending.then((_) async {
      try {
        await task();
        return true;
      } catch (error, stack) {
        campusLog('[Anime] action=$action errorType=${error.runtimeType}\n$stack');
        return false;
      } finally {
        // 回读持久化状态。清空全部数据另走 onCleared，退出页面也会撤下旧快照。
        if (_ports != null && const {
          'load', 'refresh_progress', 'save_follow', 'add_follow', 'rename_follow', 'delete_follow',
          'delete_history', 'clear_history', 'settings', 'hydrate', 'group_follow', 'update_follows',
          'remove_follows', 'restore_follow', 'remove_history', 'restore_history', 'add_history_follows',
        }.contains(action)) {
          await _publishWidget();
        }
        if (write) _writes--;
        if (_closing == null) notifyListeners();
      }
    });
    _pending = result.then<void>((_) {});
    notifyListeners();
    return result;
  }

  Future<bool> load() => _run('load', () async {
    // 在启动错误边界内绑定。若组合根无法打开所需适配器，可归还句柄并从页面重试。
    _ports ??= _bindPorts();
    final saved = await _workspace.loadSettings();
    final mode = await _modePrefStore?.loadStartupMode();
    _settings = mode == null ? saved : saved.copyWith(startupMode: mode);
    if (_workspace case final AnimeRouteSettingsChanges changes when _closing == null) {
      _routeChanges ??= changes.externalRouteSettings.listen((_) {
        if (_closing != null) return;
        _refreshSettings();
        notifyListeners();
      });
      _refreshSettings();
    }
    await _follows.read(_readFollows);
    await _refreshOverview();
    await _history.read(_readHistory);
    await _refreshRecent();
  });

  Future<void> _refreshRecent({bool advanceRevision = true}) async {
    if (advanceRevision) _historyRevision++;
    final rows = await _workspace.listContinueWatching(AnimeShelf.pageSize);
    _recentHistory = List.unmodifiable(rows.take(10));
    final seen = <String>{};
    _candidates = [
      for (final row in rows)
        if (row.lastPlayedAt != null && !row.playbackCompleted && row.positionMs >= 30000 && seen.add(row.subjectId))
          row,
    ];
    await _refreshCandidateStatuses();
    await _refreshHistoryShelves();
  }

  /// 占位元数据会参与排序、搜索和后续翻页。回填后按当前筛选重读已展开的页。
  Future<bool> refreshHydratedSubjects(int generation, {String? subjectId}) {
    if (generation != dataGeneration || _closing != null) return Future.value(false);
    if (subjectId != null) {
      bool placeholder(AnimeSubject? item) => item?.subjectId == subjectId && item?.displayTitle == subjectId;
      if (!follows.any((row) => placeholder(row.subject)) && !watching.any((row) => placeholder(row.subject)) &&
          !history.any((row) => placeholder(row.subject)) && !recentHistory.any((row) => placeholder(row.subject)) &&
          !_candidates.any((row) => placeholder(row.subject)) &&
          !_followShelves.values.any((shelf) => shelf.items.any((row) => placeholder(row.subject))) &&
          !_historyShelves.values.any((shelf) => shelf.items.any((row) => placeholder(row.subject)))) {
        return Future.value(true);
      }
    }
    return _run('hydrate', () async {
      if (generation != dataGeneration) return;
      await _follows.read(_readFollows, keepPages: true);
      await _refreshOverview();
      await _history.read(_readHistory, keepPages: true);
      await _refreshRecent();
    }, write: false);
  }

  Future<AnimeSubjectHydration> hydrateMissingSubjects({
    String after = '',
    int limit = 24,
    Future<void>? cancel,
  }) async {
    final generation = dataGeneration;
    final detail = ports.detail;
    if (detail == null || _closing != null) throw StateError('番剧目录不可用');
    final AnimeSubjectHydration result;
    try {
      result = await detail.hydrateMissingSubjects(after: after, limit: limit, cancel: cancel);
    } catch (_) {
      // 前一批可能已提交，后续取消或撤权后仍需回读本机。调用方继续收到原始失败分类。
      await refreshHydratedSubjects(generation);
      rethrow;
    }
    if (result.updated > 0 && !await refreshHydratedSubjects(generation)) throw StateError('本机列表刷新失败');
    return result;
  }

  Future<void> _refreshOverview() async {
    _followRevision++;
    _watching = List.unmodifiable(await _workspace.listFollows(
      const AnimeFollowQuery(status: AnimeFollowStatus.watching, limit: 8),
    ));
    _stats = await _workspace.stats();
    await _refreshFollowShelves();
    await _refreshCandidateStatuses();
  }

  Future<List<AnimeFollowRecord>> _readFollows(int offset, int limit) =>
      _workspace.listFollows(AnimeFollowQuery(
        status: _followStatus,
        keyword: followKeyword,
        sort: settings.followSort,
        offset: offset,
        limit: limit,
      ));

  Future<List<AnimeWatchProgress>> _readHistory(int offset, int limit) =>
      _workspace.listHistory(keyword: historyKeyword, offset: offset, limit: limit);

  Future<bool> _query<T>(_Page<T> page, _ReadPage<T> read, {bool append = false}) {
    // 自动追加与补齐全选共用游标。拒绝重复读取，避免全选循环把在途请求当作已完成。
    if (_closing != null || append && (page.loading || !page.hasMore)) return Future.value(false);
    final ticket = ++page.generation;
    page.loading = true;
    page.failedAppend = false;
    if (!append) page.clear();
    return _run('query', () async {
      if (ticket != page.generation) return;
      try {
        await page.read(read, append: append);
      } catch (_) {
        if (ticket == page.generation) page.failedAppend = append;
        rethrow;
      } finally {
        if (ticket == page.generation) page.loading = false;
      }
    }, write: false).then((ok) => ok && ticket == page.generation);
  }

  Future<bool> searchFollows(String keyword) {
    _follows.keyword = keyword;
    return _query(_follows, _readFollows);
  }

  Future<bool> filterFollows(AnimeFollowStatus? status) {
    _followStatus = status;
    return _query(_follows, _readFollows);
  }

  Future<bool> showWatching() {
    _follows.resetSearch();
    return filterFollows(AnimeFollowStatus.watching);
  }

  Future<bool> loadMoreFollows() => _query(_follows, _readFollows, append: true);

  Future<bool> addLocalFollow(String title) {
    final name = title.trim();
    if (!AnimeSyncLocalFollow.isPortableTitle(name)) return Future.value(false);
    final now = DateTime.now().toUtc();
    final id = 'local:${const Uuid().v4()}';
    return _run('add_follow', () async {
      // 番剧与追番状态一次写入，成功后再撤掉之前的筛选。
      await _workspace.saveFollow(AnimeFollowRecord(
        subjectId: id,
        subject: AnimeSubject(subjectId: id, title: name, updatedAt: now),
        status: AnimeFollowStatus.watching,
        updatedAt: now,
      ));
      _followStatus = null;
      _follows.resetSearch();
      if (settings.followSort != AnimeFollowSort.recent) _follows.keyword = name;
      await _follows.read(_readFollows);
      await _refreshOverview();
    });
  }

  Future<bool> renameLocalFollow(String subjectId, String title) {
    final name = title.trim();
    if (!subjectId.startsWith('local:') || !AnimeSyncLocalFollow.isPortableTitle(name)) return Future.value(false);
    return _run('rename_follow', () async {
      await _workspace.renameLocalFollow(subjectId, name);
      await _follows.read(_readFollows);
      await _refreshOverview();
      await _history.read(_readHistory);
      await _refreshRecent();
    });
  }

  // 只变更状态时保留已经加载的页与条目位置，重新查询才按新的更新时间排序。
  Future<bool> changeFollowStatus(AnimeFollowRecord record, AnimeFollowStatus status) =>
      saveFollow(record.copyWith(status: status, updatedAt: DateTime.now().toUtc()));

  Future<bool> deleteFollow(String subjectId) => _run('delete_follow', () async {
    await _workspace.deleteFollow(subjectId);
    _removedFollows = {subjectId};
    _follows.replace((row) => row.subjectId == subjectId, null);
    await _refreshOverview();
  });

  Future<bool> searchHistory(String keyword) {
    _history.keyword = keyword;
    return _query(_history, _readHistory);
  }

  Future<bool> loadMoreHistory() => _query(_history, _readHistory, append: true);

  Future<bool> deleteHistory(AnimeWatchProgress record) => _run('delete_history', () async {
    await _workspace.deleteHistory(record.subjectId, record.episodeId);
    _removedHistory
      ..clear()
      ..[(record.subjectId, record.episodeId)] = record.updatedAt;
    _history.replace((row) => row.subjectId == record.subjectId && row.episodeId == record.episodeId, null);
    await _refreshRecent();
    _stats = await _workspace.stats();
  });

  void _resetHistory() {
    _historyRevision++;
    _history.resetSearch();
    _removedHistory.clear();
    _recentHistory = _candidates = const [];
    _candidateStatuses = const {};
    _hiddenEpisodes.clear();
    for (final shelf in _historyShelves.values) {
      shelf.reset();
    }
  }

  Future<bool> clearHistory() => _run('clear_history', () async {
    await _workspace.clearHistory();
    _resetHistory();
    notifyListeners();
    _stats = await _workspace.stats();
  });

  Future<void> _save(AnimeSettings Function(AnimeSettings) change) async {
    final AnimeSettings next;
    if (_workspace case final AnimeSettingsUpdater updater) {
      await updater.updateSettings(change);
      next = updater.currentSettings;
    } else {
      next = change(settings);
      await _workspace.saveSettings(next);
    }
    // 启动分流以轻量偏好为准。改其他项时不覆盖另一入口保存的启动方式。
    _settings = _modePrefStore == null ? next : next.copyWith(startupMode: settings.startupMode);
  }

  Future<bool> setStartupMode(CinemaStartupMode mode) => _run('startup', () async {
    // 清空数据后仍在当前动漫页，此时选择「记住上次」也应记下本页。
    if (mode == CinemaStartupMode.rememberLast) {
      await _modePrefStore?.saveLastMode(CinemaMode.anime);
    }
    await _save((s) => s.copyWith(startupMode: mode));
    await _modePrefStore?.saveStartupMode(mode);
    _settings = settings.copyWith(startupMode: mode);
  });

  // 返回值只表示偏好是否已保存。桌面撤卡失败时无痕仍生效，单独通知本次操作的界面。
  Future<bool> setIncognito(bool value, {VoidCallback? onWidgetClearFailed}) async {
    var clearFailed = false;
    final saved = await _run('incognito', () async {
      await _save((s) => s.copyWith(incognito: value));
      final published = await _publishWidget();
      clearFailed = value && !published;
    });
    if (clearFailed) onWidgetClearFailed?.call();
    return saved;
  }

  Future<bool> sortFollows(AnimeFollowSort sort) => _run('sort', () async {
    await _save((s) => s.copyWith(followSort: sort));
    await _follows.read(_readFollows);
    await _refreshFollowShelves(keepPages: false);
  });

  Future<bool> toggleFollowLayout() => _run('layout', () {
    return _save((s) => s.copyWith(
      followLayout: s.followLayout == AnimeFollowLayout.grid ? AnimeFollowLayout.list : AnimeFollowLayout.grid,
    ));
  });

  // 封面在百宝箱的临时目录，与动漫工作区的下载配额和目录缓存分开统计。
  Future<int> coverCacheBytes() => ToolboxRemoteImage.diskCacheBytes('Anime');

  Future<bool> clearCoverCache() =>
      _run('clear_covers', () => ToolboxRemoteImage.clearDiskCacheOrThrow('Anime'));

  Future<bool> clearAll() => _run('clear_all', () async {
    _dataGeneration++;
    _dismissPlayers();
    final onCleared = ports.onCleared;
    try {
      await Future.wait([
        _workspace.clearAll(),
        ToolboxRemoteImage.clearDiskCacheOrThrow('Anime'),
        if (_modePrefStore case final store?) ...[
          store.saveStartupMode(CinemaStartupMode.normal),
          store.saveLastMode(CinemaMode.normal),
        ],
      ]);
    } finally {
      // 凭据或偏好清除失败时，本机库可能已清空。撤回旧数据和等待期间排队的检索，仍由 _run 报告失败。
      _follows.resetSearch();
      _resetHistory();
      _followStatus = null;
      _removedFollows = const {};
      _followFilter = kEmptyAnimeFollowFilter;
      _followCounts = Map.unmodifiable(_emptyCounts());
      _followGroups = const [];
      _onlyDownloaded = false;
      for (final shelf in _followShelves.values) {
        shelf.reset();
      }
      _watching = const [];
      _followRevision++;
      _stats = const AnimeWorkspaceStats();
      _settings = const AnimeSettings();
      // 清除会替换整个离线队列和授权会话。重绑失败时仍可操作本机数据。
      _ports = const AnimeUiPorts();
      try {
        await onCleared?.call();
      } finally {
        if (_closing == null) _ports = _bindPorts();
      }
    }
  });

  Future<void> close() {
    dispose();
    return _closing!;
  }

  @override
  void dispose() {
    if (_closing != null) return;
    _dataGeneration++;
    _dismissPlayers();
    cancelPreparation();
    _onlyDownloaded = false;
    _removedFollows = const {};
    _removedHistory.clear();
    _hiddenEpisodes.clear();
    for (final shelf in [..._followShelves.values, ..._historyShelves.values]) {
      shelf.dispose();
    }
    _closing = _release();
    super.dispose();
  }

  Future<void> _release() async {
    await _routeChanges?.cancel();
    await _pending;
    // 播放页与工作区共用句柄。路由撤回时先让播放器提交末次进度，再关闭本机库。
    if (_launcher != null) await _playing;
    try {
      await _workspace.close();
    } catch (error, stack) {
      campusLog('[Anime] action=close errorType=${error.runtimeType}\n$stack');
    }
  }
}

typedef _ReadPage<T> = Future<List<T>> Function(int offset, int limit);

class _Page<T> {
  static const size = AnimeShelf.pageSize;
  var _rows = <T>[];
  List<T> get items => UnmodifiableListView<T>(_rows);
  String keyword = '';
  bool loading = false;
  bool hasMore = false;
  bool failedAppend = false;
  int generation = 0;
  int searchRevision = 0;

  void clear() {
    _rows = <T>[];
    hasMore = false;
    failedAppend = false;
  }

  void replace(bool Function(T) match, T? item) {
    final index = _rows.indexWhere(match);
    if (index < 0) return;
    // 已经交给 Sliver 的列表在下一帧前仍可能按原长度构建。
    if (item == null) {
      _rows = List.of(_rows)..removeAt(index);
    } else {
      _rows[index] = item;
    }
  }

  // 外部操作重置文本框时，视图同时撤回尚未触发的防抖搜索。
  void resetSearch() {
    clear();
    generation++;
    searchRevision++;
    keyword = '';
    loading = false;
  }

  Future<void> read(_ReadPage<T> fetch, {bool append = false, bool keepPages = false}) async {
    final ticket = generation;
    final limit = keepPages && _rows.length > size ? _rows.length : size;
    final result = await fetch(append ? _rows.length : 0, limit + 1);
    if (ticket != generation) return;
    if (!append) clear();
    _rows.addAll(result.take(limit));
    hasMore = result.length > limit;
  }
}
