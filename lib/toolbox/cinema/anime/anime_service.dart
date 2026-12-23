import 'dart:collection';

import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_ports.dart';
import 'package:superxd/toolbox/toolbox_image.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

export 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';
export 'package:superxd/toolbox/cinema/anime/anime_ui_ports.dart';

/// 同一电影院页面的五个分支共享筛选、进度和设置。退出时由持有者调用 close。
class AnimeService extends ChangeNotifier {
  AnimeService({
    required this._workspace,
    this._modePrefStore,
    this._bindUi,
    this.onOpenPlayer,
    this.pickImage,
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
  final AnimeOpenPlayer? onOpenPlayer;
  final ToolboxImagePick? pickImage;
  final bool _mangaAvailable;
  final bool Function()? _mangaEnabled;
  bool get mangaAvailable => _mangaAvailable && (_mangaEnabled?.call() ?? true);
  int _dataGeneration = 0;
  int get dataGeneration => _dataGeneration;
  bool _openingPlayer = false;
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
    if (_openingPlayer || _closing != null) return;
    _openingPlayer = true;
    try {
      final open = onOpenPlayer;
      if (open == null) {
        await showCampusNotice(context, '当前版本尚未接入动漫播放器。', title: '暂时无法播放');
        return;
      }
      await open(request);
      if (_closing == null && !settings.incognito) {
        await _run('refresh_progress', () async {
          final recent = await _workspace.listHistory(limit: _Page.size);
          _setRecent(recent);
          // 续播只更新已显示记录。新集进入列表时从第一页刷新，避免翻页偏移重复。
          bool matches(AnimeWatchProgress row) =>
              row.subjectId == request.subject.subjectId && row.episodeId == request.episodeId;
          final current = recent.where(matches).firstOrNull;
          if (current != null && history.any(matches)) {
            _history.replace(matches, current);
          } else {
            await _history.read(_readHistory);
          }
          _stats = await _workspace.stats();
        }, write: false);
      }
    } catch (error, stack) {
      campusLog('[Anime] action=play errorType=${error.runtimeType}\n$stack');
      if (context.mounted) showCampusToast(context, '播放失败，请重新选择片源');
    } finally {
      _openingPlayer = false;
    }
  }

  Future<Map<String, AnimeFollowStatus>> followStatuses(Iterable<String> subjectIds) async {
    final generation = dataGeneration;
    final ids = subjectIds.toSet();
    if (_closing != null || ids.isEmpty) return const {};
    final statuses = <String, AnimeFollowStatus>{};
    // 已加载的完整追番列表直接覆盖角标。季度条目较多时，小库只需补读一次。
    if (_followRevision > 0 && followKeyword.isEmpty && followStatus == null && !_follows.loading &&
        follows.length == stats.followCount) {
      return {for (final row in follows) if (ids.contains(row.subjectId)) row.subjectId: row.status};
    }
    if (_followRevision > 0 && ids.length > _Page.size && stats.followCount <= ids.length) {
      final rows = await _workspace.listFollows(AnimeFollowQuery(limit: ids.length));
      return {for (final row in rows) if (ids.contains(row.subjectId)) row.subjectId: row.status};
    }
    for (final id in ids) {
      if (generation != dataGeneration) return const {};
      final record = await _workspace.loadFollow(id);
      if (record != null) statuses[id] = record.status;
    }
    return statuses;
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
    return (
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
      _run('settings', () => _save(change(settings)));

  Future<bool> saveDefault<T extends Object>(AnimeDefault<T> key, T value) =>
      _run('save_default', () => ports.defaults!.saveDefault(key, value));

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
    final rows = historyKeyword.isEmpty ? history : await _workspace.listHistory(limit: _Page.size);
    _setRecent(rows);
  }

  void _setRecent(List<AnimeWatchProgress> rows) {
    final seen = <String>{};
    _recentHistory = List.unmodifiable(rows.where((row) => seen.add(row.subjectId)).take(10));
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
    _dataGeneration++;
    try {
      await Future.wait([
        _workspace.clearAll(),
        ToolboxRemoteImage.clearDiskCache('Anime'),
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
      if (_closing == null) _ports = _bindPorts();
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
