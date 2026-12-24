import 'dart:async';
import 'dart:collection';

import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_ports.dart';
import 'package:superxd/toolbox/toolbox_image.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

export 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';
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

  Future<T?> pushPage<T>(BuildContext context, CampusPageRoute<T> route) {
    trackRoute(route);
    return Navigator.of(context).push(route);
  }

  void dismissPages() {
    cancelPreparation();
    for (final route in _pages.toList().reversed) {
      if (route.isActive) route.navigator?.removeRoute(route);
    }
    _pages.clear();
  }
  int _followRevision = 0;
  int get followRevision => _followRevision;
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
      _playing = null;
      if (_closing == null) _refreshSettings();
      if (_closing == null && !settings.incognito) {
        await _run('refresh_progress', () async {
          // 切集、连播或跨日续播都可能改变原有键的排序。保留已展开的页数，重算下一页边界。
          await _history.read(_readHistory, keepPages: true);
          await _refreshRecent();
          _stats = await _workspace.stats();
        }, write: false);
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

  Future<List<AnimeFollowRecord>> listWatchingForTimeline() async {
    final generation = dataGeneration;
    if (_closing != null) return const [];
    // 小库在看摘要已经覆盖全部，不必在切栏时再次读盘。
    if (_followRevision > 0 && watching.length == stats.watchingCount) return watching;
    final records = await _workspace.listWatchingForTimeline();
    return generation == dataGeneration ? records : const [];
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

  Future<bool> saveDefault<T extends Object>(AnimeDefault<T> key, T value) =>
      _run('save_default', () async {
        await ports.defaults!.saveDefault(key, value);
        _refreshSettings();
      });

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
  int get followSearchRevision => _follows.searchRevision;

  List<AnimeWatchProgress> get history => _history.items;
  String get historyKeyword => _history.keyword;
  bool get hasMoreHistory => _history.hasMore;
  bool get loadingHistory => _history.loading;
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
          'delete_history', 'clear_history', 'settings', 'hydrate',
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
    await _follows.read(_readFollows);
    await _refreshOverview();
    await _history.read(_readHistory);
    await _refreshRecent();
  });

  Future<void> _refreshRecent() async {
    _recentHistory = List.unmodifiable(await _workspace.listContinueWatching(10));
  }

  /// 占位元数据会参与排序、搜索和后续翻页。回填后按当前筛选重读已展开的页。
  Future<bool> refreshHydratedSubjects(int generation, {String? subjectId}) {
    if (generation != dataGeneration || _closing != null) return Future.value(false);
    if (subjectId != null) {
      bool placeholder(AnimeSubject? item) => item?.subjectId == subjectId && item?.displayTitle == subjectId;
      if (!follows.any((row) => placeholder(row.subject)) && !watching.any((row) => placeholder(row.subject)) &&
          !history.any((row) => placeholder(row.subject)) && !recentHistory.any((row) => placeholder(row.subject))) {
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
    if (append && (page.loading || !page.hasMore)) return Future.value(true);
    final ticket = ++page.generation;
    page.loading = true;
    if (!append) page.clear();
    return _run('query', () async {
      if (ticket != page.generation) return;
      try {
        await page.read(read, append: append);
      } finally {
        if (ticket == page.generation) page.loading = false;
      }
    }, write: false);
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
    _history.replace((row) => row.subjectId == record.subjectId && row.episodeId == record.episodeId, null);
    await _refreshRecent();
    _stats = await _workspace.stats();
  });

  Future<bool> clearHistory() => _run('clear_history', () async {
    await _workspace.clearHistory();
    try {
      _stats = await _workspace.stats();
    } finally {
      _history.resetSearch();
      _recentHistory = const [];
    }
  });

  Future<void> _save(AnimeSettings Function(AnimeSettings) change) async {
    late final AnimeSettings next;
    if (_workspace case final AnimeSettingsUpdater updater) {
      await updater.updateSettings((latest) => next = change(latest));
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
      _history.resetSearch();
      _recentHistory = const [];
      _followStatus = null;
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
    cancelPreparation();
    _closing = _release();
    super.dispose();
  }

  Future<void> _release() async {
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
  static const size = 40;
  var _rows = <T>[];
  List<T> get items => UnmodifiableListView<T>(_rows);
  String keyword = '';
  bool loading = false;
  bool hasMore = false;
  int generation = 0;
  int searchRevision = 0;

  void clear() {
    _rows = <T>[];
    hasMore = false;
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
