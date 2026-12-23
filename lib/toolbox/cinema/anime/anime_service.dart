import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';

/// 同一电影院页面的五个分支共享筛选、进度和设置。退出时由持有者调用 close。
class AnimeService extends ChangeNotifier {
  AnimeService({required this._workspace, this._modePrefStore});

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
        if (write) _writes--;
        if (_closing == null) notifyListeners();
      }
    });
    _pending = result.then<void>((_) {});
    notifyListeners();
    return result;
  }

  Future<bool> load() => _run('load', () async {
    final saved = await _workspace.loadSettings();
    final mode = await _modePrefStore?.loadStartupMode();
    _settings = mode == null ? saved : saved.copyWith(startupMode: mode);
    await _follows.read(_readFollows);
    await _refreshOverview();
    await _history.read(_readHistory);
  });

  Future<void> _refreshOverview() async {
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
    if (name.isEmpty) return Future.value(false);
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

  // 只变更状态时保留已经加载的页与条目位置，重新查询才按新的更新时间排序。
  Future<bool> changeFollowStatus(AnimeFollowRecord record, AnimeFollowStatus status) {
    if (status == AnimeFollowStatus.none) return deleteFollow(record.subjectId);
    return _run('change_status', () async {
      final updated = record.copyWith(status: status, updatedAt: DateTime.now().toUtc());
      await _workspace.saveFollow(updated);
      final visible = followStatus == null || followStatus == status;
      _follows.replace((row) => row.subjectId == record.subjectId, visible ? updated : null);
      await _refreshOverview();
    });
  }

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
    _stats = await _workspace.stats();
  });

  Future<bool> clearHistory() => _run('clear_history', () async {
    await _workspace.clearHistory();
    try {
      _stats = await _workspace.stats();
    } finally {
      _history.resetSearch();
    }
  });

  Future<void> _save(AnimeSettings next) async {
    await _workspace.saveSettings(next);
    // 轻量偏好是启动分流的依据。写失败时不把数据库里的副本显示成已生效。
    if (next.startupMode != settings.startupMode) {
      await _modePrefStore?.saveStartupMode(next.startupMode);
    }
    _settings = next;
  }

  Future<bool> setStartupMode(CinemaStartupMode mode) => _run('startup', () async {
    // 清空数据后仍在当前动漫页，此时选择「记住上次」也应记下本页。
    if (mode == CinemaStartupMode.rememberLast) {
      await _modePrefStore?.saveLastMode(CinemaMode.anime);
    }
    await _save(settings.copyWith(startupMode: mode));
  });

  Future<bool> setIncognito(bool value) =>
      _run('incognito', () => _save(settings.copyWith(incognito: value)));

  Future<bool> sortFollows(AnimeFollowSort sort) => _run('sort', () async {
    await _save(settings.copyWith(followSort: sort));
    await _follows.read(_readFollows);
  });

  Future<bool> toggleFollowLayout() => _run('layout', () {
    final grid = settings.followLayout == AnimeFollowLayout.grid;
    return _save(settings.copyWith(followLayout: grid ? AnimeFollowLayout.list : AnimeFollowLayout.grid));
  });

  Future<bool> clearAll() => _run('clear_all', () async {
    try {
      await Future.wait([
        _workspace.clearAll(),
        if (_modePrefStore case final store?) ...[
          store.saveStartupMode(CinemaStartupMode.normal),
          store.saveLastMode(CinemaMode.normal),
        ],
      ]);
    } finally {
      // 凭据或偏好清除失败时，本机库可能已清空。撤回旧数据和等待期间排队的检索，仍由 _run 报告失败。
      _follows.resetSearch();
      _history.resetSearch();
      _followStatus = null;
      _watching = const [];
      _stats = const AnimeWorkspaceStats();
      _settings = const AnimeSettings();
    }
  });

  Future<void> close() {
    dispose();
    return _closing!;
  }

  @override
  void dispose() {
    if (_closing != null) return;
    _closing = _release();
    super.dispose();
  }

  Future<void> _release() async {
    await _pending;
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

  Future<void> read(_ReadPage<T> fetch, {bool append = false}) async {
    final ticket = generation;
    final result = await fetch(append ? _rows.length : 0, size + 1);
    if (ticket != generation) return;
    if (!append) clear();
    _rows.addAll(result.take(size));
    hasMore = result.length > size;
  }
}
