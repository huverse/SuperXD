import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_downloads_page.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/manga_upcoming_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

part 'package:superxd/toolbox/manga/manga_update_rows.dart';

class MangaUpdatesPage extends StatefulWidget {
  const MangaUpdatesPage({
    super.key,
    required this.runtime,
    required this.service,
    this.controller,
    this.host,
    this.active = true,
    this.onBack,
    this.onSelectionChanged,
    this.onBrowse,
    this.onLibrary,
    this.incognito = false,
    this.lastCheckedAt = 0,
  });

  final ToolboxRuntime runtime;
  final MangaService service;
  final ScrollController? controller;
  final MangaShellHost? host;
  final bool active;
  final VoidCallback? onBack;
  final VoidCallback? onSelectionChanged;
  final VoidCallback? onBrowse;
  final VoidCallback? onLibrary;
  final bool incognito;
  final int lastCheckedAt;

  @override
  State<MangaUpdatesPage> createState() => MangaUpdatesPageState();
}

enum _Action { download, read, unread, bookmark, delete }

enum _Menu { calendar, queue, scope }

typedef _Group = ({DateTime day, int mangaId});
typedef _Members = ({Set<int> ids, int unread});
typedef _Cursor = ({int beforeMs, MangaUpdateCursor? after});

_Group _groupOf(MangaUpdateEntry entry) {
  final date = campusInstant(DateTime.fromMillisecondsSinceEpoch(entry.fetchedAt, isUtc: true));
  return (day: DateTime.utc(date.year, date.month, date.day), mangaId: entry.mangaId);
}

_Members _membersOf(List<MangaUpdateEntry> entries) => (
  ids: {for (final entry in entries) entry.chapterId},
  unread: entries.where((entry) => !entry.read).length,
);

class MangaUpdatesPageState extends State<MangaUpdatesPage> {
  static const _days = 30;
  final _progress = ValueNotifier<MangaLibraryUpdateProgress?>(null);
  late final AppLifecycleListener _lifecycle;
  Completer<void>? _cancel;
  MangaLibraryUpdateResult? _result;
  final _selected = <int, MangaUpdateEntry>{};
  final _expanded = <_Group>{};
  // 仅为选中的组按需核对。空值表示读取中或失败，不能据片段判定已经全选。
  var _members = <_Group, _Members?>{};
  List<MangaUpdateEntry> _loaded = const [];
  MangaUpdateFilter _filter = const MangaUpdateFilter();
  int? _beforeMs;
  int _listEpoch = 0;
  int _cursorRequest = 0;
  _Action? _applying;
  int _choiceRevision = 0;
  bool _choosing = false;
  bool _scanning = false;
  late int _restoreRevision;
  int? _localOnly;
  bool _sourceError = false;
  int _sourceRequest = 0;
  bool _readingSources = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _stop);
    _restoreRevision = widget.service.restoreRevision;
    widget.service.addListener(_refreshSources);
    _refreshSources();
  }

  @override
  void didUpdateWidget(MangaUpdatesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = oldWidget.service != widget.service;
    if (changed || (!widget.active && oldWidget.active)) {
      _stop();
      _sourceRequest++;
      _result = null;
      _clearSelection();
      oldWidget.host?.clearReplacement(this);
    }
    if (changed) {
      oldWidget.service.removeListener(_refreshSources);
      widget.service.addListener(_refreshSources);
      _reset();
    }
    if (widget.active && (!oldWidget.active || changed)) _refreshSources();
  }

  void _reset() {
    _stop();
    _cancel = null;
    _result = null;
    _applying = null;
    _scanning = false;
    _restoreRevision = widget.service.restoreRevision;
    _filter = const MangaUpdateFilter();
    _sourceError = false;
    _expanded.clear();
    _clearSelection();
    _loaded = const [];
    _localOnly = null;
    _beforeMs = null;
    _cursorRequest++;
    _offsets.clear();
    _listEpoch++;
  }

  void _refreshSources() {
    if (!widget.active) return;
    _members = {};
    if (_restoreRevision != widget.service.restoreRevision) _changeSelection(_reset);
    unawaited(_readSources());
  }

  Future<void> _readSources() async {
    final request = ++_sourceRequest;
    _readingSources = true;
    int? local;
    try {
      final groups = await widget.service.workspace.librarySources();
      local = groups.length == 1 && groups.single.sourceId.isLocal ? groups.single.count : 0;
    } catch (error, stack) {
      campusLog('[Manga] action=updateSources errorType=${error.runtimeType}\n$stack');
    }
    if (!mounted || !widget.active || request != _sourceRequest) return;
    setState(() {
      _readingSources = false;
      _localOnly = local;
      _sourceError = local == null;
    });
  }

  void _stop() {
    if (_cancel?.isCompleted == false) _cancel!.complete();
  }

  bool _current(MangaService service, int revision) =>
      mounted && widget.service == service && service.restoreRevision == revision;

  bool _canShowNotice(MangaService service, int revision, int lock) =>
      _current(service, revision) && widget.active && mangaCanAct(context, service, revision, lockRevision: lock);

  @override
  void dispose() {
    widget.service.removeListener(_refreshSources);
    if (selecting) widget.host?.clearReplacement(this);
    _lifecycle.dispose();
    _stop();
    _progress.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final service = widget.service;
    final revision = service.restoreRevision;
    final lock = service.lockRevision;
    if (_cancel != null || _scanning || selecting || !_canShowNotice(service, revision, lock)) return;
    if (_readingSources) return;
    if (_sourceError) {
      setState(() => _sourceError = false);
      return _readSources();
    }
    if (_localOnly == null) return;
    if (_localOnly! > 0) return _scan();
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _progress.value = null;
      _result = null;
    });
    try {
      final result = await service.workspace.updateLibrary(
        cancel: cancel.future,
        onProgress: (value) {
          if (mounted && _cancel == cancel) _progress.value = value;
        },
      );
      // 预计日历或下载队列在上方时仍保存本次结果，返回后可查看。
      if (_current(service, revision) && widget.active && _cancel == cancel) _result = result;
    } catch (error, stack) {
      if (mounted && _canShowNotice(service, revision, lock)) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '更新失败'));
      } else {
        campusLog('[Manga] action=updateLibrary errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted && _cancel == cancel) setState(() => _cancel = null);
      if (service.restoreRevision == revision) service.refresh();
    }
  }

  Future<void> _scan() async {
    final service = widget.service;
    final revision = service.restoreRevision;
    final lock = service.lockRevision;
    setState(() {
      _scanning = true;
      _result = null;
    });
    try {
      final result = await service.scanLocal();
      if (mounted && _canShowNotice(service, revision, lock)) showMangaScanResult(context, result);
    } catch (error, stack) {
      if (mounted && _canShowNotice(service, revision, lock)) {
        showMangaError(context, error, stack, message: '重扫本地文件失败');
      } else {
        campusLog('[Manga] action=scanUpdates errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (_current(service, revision)) setState(() => _scanning = false);
    }
  }

  Future<MangaPagedCursorPage<MangaUpdateEntry>> _cursorPage(Object? position, int limit) async {
    final cursor = position as _Cursor?;
    final activity = widget.service.workspace as MangaActivityWorkspacePort;
    final request = ++_cursorRequest;
    final page = await activity.recentUpdatesPage(
      days: _days, limit: limit, filter: _filter, beforeMs: cursor?.beforeMs, after: cursor?.after,
    );
    if (mounted && request == _cursorRequest && _beforeMs != page.beforeMs) {
      _members = {};
      _beforeMs = page.beforeMs;
    }
    return MangaPagedCursorPage<MangaUpdateEntry>(
      items: page.items,
      firstCursor: (beforeMs: page.beforeMs, after: null),
      nextCursor: page.hasMore ? (beforeMs: page.beforeMs, after: page.nextCursor) : null,
      hasMore: page.hasMore,
    );
  }

  void _itemsChanged(List<MangaUpdateEntry> rows) {
    _changeSelection(() {
      if (rows.isEmpty) _listEpoch++;
      _loaded = rows;
      if (_offsets.isNotEmpty && rows.isNotEmpty) {
        final keep = {..._selected.keys, for (final row in rows) row.chapterId};
        _offsets.removeWhere((id, _) => !keep.contains(id));
      }
      // 换窗和回读只更新命中项，其他窗口、折叠组和未提交项继续保留。
      for (final entry in rows) {
        if (_selected.containsKey(entry.chapterId)) _selected[entry.chapterId] = entry;
      }
    });
  }

  bool get selecting => _choosing || _applying != null || _selected.isNotEmpty;

  bool get _canSelect => widget.active && _applying == null && !_choosing &&
      _cancel == null && !_scanning && _loaded.isNotEmpty;

  bool get _allSelected => _loaded.isNotEmpty && _loaded.every((row) => _selected.containsKey(row.chapterId));
  bool get _allBookmarked => _selected.isNotEmpty && _selected.values.every((entry) => entry.bookmarked);
  bool _downloadable(MangaUpdateEntry entry) => entry.downloadable && !entry.local && !entry.offline;
  bool _deletable(MangaUpdateEntry entry) => !entry.local && entry.offline;

  void _changeSelection(VoidCallback change) {
    final wasSelecting = selecting;
    setState(change);
    if (!selecting) {
      _members = {};
    } else if (_members.isNotEmpty) {
      final groups = _selected.values.map(_groupOf).toSet();
      _members.removeWhere((key, _) => !groups.contains(key));
    }
    if (selecting) {
      if (widget.host?.setReplacement(this, _selectionBar()) == false) {
        _clearSelection();
        _applying = null;
      }
    } else if (wasSelecting) {
      widget.host?.clearReplacement(this);
    }
    if (wasSelecting != selecting) widget.onSelectionChanged?.call();
  }

  void _clearSelection() {
    _choiceRevision++;
    _choosing = false;
    _selected.clear();
    _members = {};
  }

  bool closeSelection() {
    if (!selecting) return false;
    if (_applying == null) _changeSelection(_clearSelection);
    return true;
  }

  void _toggle(MangaUpdateEntry entry) {
    if (!_canSelect) return;
    if (!selecting) unawaited(HapticFeedback.selectionClick());
    _changeSelection(() {
      if (_selected.remove(entry.chapterId) == null) _selected[entry.chapterId] = entry;
    });
  }

  void _expand(_Group key) {
    if (_loaded.isEmpty || _applying != null || _choosing) return;
    setState(() {
      if (!_expanded.remove(key)) _expanded.add(key);
    });
  }

  Future<List<MangaUpdateEntry>> _bookDay(MangaActivityWorkspacePort port, _Group group) =>
      port.updatesForBookDay(group.day, group.mangaId, days: _days, filter: _filter, beforeMs: _beforeMs);

  // 逐章和窗口全选只查实际渲染的组首，避免一次全选为所有书排队查库。
  void _requestMembers(_Group group) {
    final snapshot = _members;
    final Object port = widget.service.workspace;
    if (port is! MangaActivityWorkspacePort || snapshot.containsKey(group)) return;
    snapshot[group] = null;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || snapshot != _members || !widget.active || !snapshot.containsKey(group)) return;
      if (_loaded.isEmpty) {
        snapshot.remove(group);
        return;
      }
      try {
        final rows = await _bookDay(port, group);
        if (!mounted || snapshot != _members || !snapshot.containsKey(group) || snapshot[group] != null) return;
        if (rows.isNotEmpty) setState(() => snapshot[group] = _membersOf(rows));
      } catch (error, stack) {
        campusLog('[Manga] action=readUpdateGroup errorType=${error.runtimeType}\n$stack');
      }
    });
  }

  // [人工决策-2026-12-29 21:46:00] 长按折叠组选择同书同日全部章节，沿用首屏时间和本地筛选，跨窗按章节主键选择。
  Future<void> _toggleGroup(List<MangaUpdateEntry> entries) async {
    if (!_canSelect) return;
    final service = widget.service;
    final revision = service.restoreRevision;
    final lock = service.lockRevision;
    final epoch = _listEpoch;
    final request = ++_choiceRevision;
    bool current() => request == _choiceRevision && _canShowNotice(service, revision, lock) && epoch == _listEpoch;
    if (!current()) return;
    if (!selecting) unawaited(HapticFeedback.selectionClick());
    final group = _groupOf(entries.first);
    _changeSelection(() => _choosing = true);
    try {
      final members = switch (service.workspace) {
        MangaActivityWorkspacePort port => await _bookDay(port, group),
        _ => entries,
      };
      if (!current() || members.isEmpty) return;
      final remove = members.every((row) => _selected.containsKey(row.chapterId));
      if (service.workspace is MangaActivityWorkspacePort) _members[group] = _membersOf(members);
      for (final member in members) {
        if (remove) {
          _selected.remove(member.chapterId);
        } else {
          _selected[member.chapterId] = member;
        }
      }
    } catch (error, stack) {
      if (mounted && current()) {
        showMangaError(context, error, stack, message: '无法读取整组章节');
      } else {
        campusLog('[Manga] action=selectUpdateGroup errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (_current(service, revision) && request == _choiceRevision) {
        _changeSelection(() => _choosing = false);
      }
    }
  }

  // [人工决策-2026-12-29 21:46:00] 全选和反选作用于当前已加载范围，取消全部选择直接清空所有窗口。
  void _selectLoaded({bool invert = false}) {
    if (!_canSelect || !selecting) return;
    _changeSelection(() {
      if (!invert && _allSelected) return _clearSelection();
      for (final entry in _loaded) {
        if (invert && _selected.remove(entry.chapterId) != null) continue;
        _selected[entry.chapterId] = entry;
      }
    });
  }

  // 旧工作区没有整组查询，按已选章节所在页分批回读。只留当前窗口与选中项的位置。
  final _offsets = <int, int>{};

  Future<List<MangaUpdateEntry>> _legacyPage(String query, int offset, int limit) async {
    final service = widget.service;
    final revision = service.restoreRevision;
    final rows = await service.workspace.recentUpdates(offset: offset, limit: limit);
    if (_current(service, revision)) {
      for (final row in rows) {
        _offsets[row.chapterId] = offset;
      }
    }
    return rows;
  }

  // 写入前按书和校园日重新核对。范围随用户选择，不能仅查当前展开或当前窗口的章节。
  Future<bool> _verifySelection(MangaWorkspacePort workspace, bool Function() current) async {
    final fresh = <int, MangaUpdateEntry>{};
    void merge(List<MangaUpdateEntry> rows) {
      for (final row in rows) {
        if (_selected.containsKey(row.chapterId)) fresh[row.chapterId] = row;
      }
    }
    if (workspace case MangaActivityWorkspacePort activity) {
      for (final group in _selected.values.map(_groupOf).toSet()) {
        final members = await _bookDay(activity, group);
        if (!current()) return false;
        _members[group] = _membersOf(members);
        merge(members);
      }
    } else {
      for (final offset in {for (final id in _selected.keys) _offsets[id] ?? 0}) {
        merge(await workspace.recentUpdates(offset: offset));
        if (!current()) return false;
      }
    }
    _selected.updateAll((id, previous) => fresh[id] ?? previous);
    if (fresh.length == _selected.length) return true;
    _selected.removeWhere((id, _) => !fresh.containsKey(id));
    if (mounted) showCampusToast(context, '章节范围已变化，请重新核对');
    widget.service.refresh();
    return false;
  }

  // 首帧就是有界快照。三秒时限覆盖 first 的退订等待，迟到退订不能再发起写入。
  Future<Set<int>> _queued(MangaService service, Set<int> ids) async => {
    for (final task in await service.watchDownloads().first.timeout(const Duration(seconds: 3)))
      if (task.status != MangaDownloadStatus.cancelled && ids.contains(task.chapterId)) task.chapterId,
  };

  Future<Set<int>?> _verifyQueued(MangaService service, Set<int> pending) async {
    try {
      return await _queued(service, pending);
    } catch (error, stack) {
      campusLog('[Manga] action=verifyUpdateDownloads errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  Future<String> _enqueue(MangaService service, Set<int> ids, Set<int> queuedBefore, Set<int> applied) async {
    final pending = ids.difference(queuedBefore);
    applied.addAll(queuedBefore.intersection(ids));
    if (pending.isEmpty) return '没有新增下载任务';
    Set<int>? added;
    try {
      await enqueueMangaDownloads(service.workspace, pending, onAdded: (ids) => added = ids);
    } catch (error, stack) {
      // 回执后整批已经落库或去重。无回执时只能核实任务是否存在，不冒领其他提交者的新增。
      final committed = added;
      if (committed == null) {
        final queued = await _verifyQueued(service, pending);
        if (queued == null) {
          campusLog('[Manga] action=enqueueUpdates errorType=${error.runtimeType}\n$stack');
          return '提交结果未知，请查看下载队列';
        }
        applied.addAll(queued);
        if (!queued.containsAll(pending)) rethrow;
      } else {
        applied.addAll(pending);
      }
      campusLog('[Manga] action=enqueueUpdates errorType=${error.runtimeType}\n$stack');
      return committed == null || committed.isEmpty
          ? '所选章节已有任务，请查看下载队列'
          : '新增 ${committed.length} 章，调度异常请查看下载队列';
    }
    applied.addAll(pending);
    final committed = added;
    if (committed == null) return '已提交，新增数量请查看下载队列';
    if (committed.isEmpty) return '没有新增下载任务';
    final queued = await _verifyQueued(service, committed);
    if (queued == null || !queued.containsAll(committed)) return '已提交，新增数量请查看下载队列';
    return '已将 ${committed.length} 章加入下载队列';
  }

  Future<String?> _deleteOffline(
    MangaService service, int revision, Set<int> targets, Set<int> applied, bool Function() current,
  ) async {
    final workspace = service.workspace;
    final books = <int, Set<int>>{};
    for (final id in targets) {
      final entry = _selected[id]!;
      if (_deletable(entry)) (books[entry.mangaId] ??= {}).add(id);
    }
    var attempted = false;
    service.beginOfflineDelete();
    try {
      for (final MapEntry(key: book, value: ids) in books.entries) {
        final before = await workspace.offlineChapterIds(book);
        for (final id in ids.intersection(before)) {
          if (!current()) return null;
          attempted = true;
          try {
            await workspace.deleteOfflineChapter(id);
            applied.add(id);
          } catch (error, stack) {
            campusLog('[Manga] action=deleteUpdateOffline errorType=${error.runtimeType}\n$stack');
            if (!_current(service, revision)) return null;
            try {
              // 外部文件清理抛错前，离线索引可能已提交。只移除已核实项，不重放删除。
              final remaining = await workspace.offlineChapterIds(book);
              applied.addAll(ids.difference(remaining));
            } catch (error, stack) {
              campusLog('[Manga] action=verifyUpdateOffline errorType=${error.runtimeType}\n$stack');
              return '删除结果暂时无法核对，请刷新后再操作';
            }
            if (applied.isEmpty) return '删除离线副本失败，请重试';
            return applied.length == targets.length
                ? '离线记录已移除，文件清理可能未完成'
                : '已移除 ${applied.length} 章离线记录，其余章节请核对后重试';
          }
        }
      }
      return applied.isEmpty ? '所选章节已无离线副本' : '已删除离线副本';
    } finally {
      await service.endOfflineDelete(shouldRefresh: () => attempted && service.restoreRevision == revision);
    }
  }

  Future<void> _apply(_Action action) async {
    if (_selected.isEmpty || !_canSelect) return;
    final service = widget.service;
    final revision = service.restoreRevision;
    final lock = service.lockRevision;
    final epoch = _listEpoch;
    bool current() => _canShowNotice(service, revision, lock) && epoch == _listEpoch &&
        _loaded.isNotEmpty && (widget.host?.ownsReplacement(this) ?? true);
    if (!current()) return;
    final workspace = service.workspace;
    final count = _selected.length;
    final unmark = action == _Action.bookmark && _allBookmarked;
    final deleting = action == _Action.delete;
    final download = action == _Action.download;
    final targets = {
      for (final row in _selected.values)
        if (deleting ? _deletable(row) : !download || _downloadable(row)) row.chapterId,
    };
    if (targets.isEmpty) return;
    if (deleting || action == _Action.unread || unmark) {
      final ok = await showCampusConfirm(
        context,
        title: deleting ? '删除离线章节？' : unmark ? '取消书签？' : '标记未读？',
        message: deleting
            ? '删除所选 ${targets.length} 章的离线副本（包括外部目录中的下载），保留阅读记录。'
            : unmark ? '将取消所选 $count 章的书签。' : '将重置所选 $count 章的阅读页码，保留历史和书签。',
        action: deleting ? '删除' : unmark ? '取消书签' : '标记未读',
        destructive: deleting || unmark,
      );
      if (!ok || !current() || !_canSelect || _selected.length != count || !targets.every(_selected.containsKey)) return;
    }
    final applied = <int>{};
    _changeSelection(() => _applying = action);
    try {
      final queued = download ? await _queued(service, targets) : const <int>{};
      if (!current() || !await _verifySelection(workspace, current) || !current()) return;
      String? notice;
      if (deleting) {
        notice = await _deleteOffline(service, revision, targets, applied, current);
      } else if (download) {
        targets.removeWhere((id) => !_downloadable(_selected[id]!));
        notice = targets.isEmpty ? '没有可下载的章节' : await _enqueue(service, targets, queued, applied);
      } else {
        if (action == _Action.bookmark && unmark != _allBookmarked) {
          if (mounted) showCampusToast(context, '书签已变化，请重新核对');
          service.refresh();
          return;
        }
        final read = switch (action) {
          _Action.read => true,
          _Action.unread => false,
          _ => null,
        };
        await workspace.setChapters(
          targets, read: read, bookmark: action == _Action.bookmark ? !unmark : null, onApplied: applied.addAll,
        );
        applied.addAll(targets);
        notice = switch (read) {
          true => '已标记已读',
          false => '已标记未读',
          null => unmark ? '已取消书签' : '已添加书签',
        };
      }
      if (notice != null && mounted && _canShowNotice(service, revision, lock)) showCampusToast(context, notice);
    } catch (error, stack) {
      if (mounted && _canShowNotice(service, revision, lock)) {
        final message = switch (applied.length) {
          _ when download || deleting || applied.isEmpty => mangaRemoteError(error, '操作失败，请重试'),
          final count when count == targets.length => '已更新 $count 章，后续处理失败',
          final count => '已更新 $count 章，其余章节可重试',
        };
        showMangaError(context, error, stack, message: message);
      } else {
        campusLog('[Manga] action=applyUpdates errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (_current(service, revision)) {
        // 收尾结束前始终占有底栏和返回事件。只移除已提交项，保留跨窗或读后删除的未提交项。
        _changeSelection(() {
          _applying = null;
          _selected.removeWhere((id, _) => applied.contains(id));
        });
      }
      if (!download && !deleting && applied.isNotEmpty && service.restoreRevision == revision) service.refresh();
    }
  }

  // [人工决策-2026-12-29 21:46:00] 五格顺序固定，禁用项保留位置，下载与删除离线分居两端。
  Widget _selectionBar() {
    final unmark = _allBookmarked;
    CampusBatchButton button(_Action action, String label, String compact, IconData icon, bool enabled) => CampusBatchButton(
      icon: icon, label: label, action: label, compact: compact, busy: _applying == action,
      destructive: action == _Action.delete, onTap: _canSelect && enabled ? () => _apply(action) : null,
    );
    return CampusBatchBar(
      count: _selected.length,
      actions: [
        button(_Action.download, '下载', '下载', CampusIcons.download, _selected.values.any(_downloadable)),
        button(_Action.read, '标已读', '已读', CampusIcons.success, _selected.values.any((entry) => !entry.read)),
        button(_Action.unread, '标未读', '未读', CampusIcons.eyeClosed,
            _selected.values.any((entry) => entry.read || entry.lastPageRead > 0)),
        button(_Action.bookmark, unmark ? '取消书签' : '书签', unmark ? '取消' : '书签', CampusIcons.bookmark, true),
        button(_Action.delete, '删除离线', '删除', CampusIcons.delete, _selected.values.any(_deletable)),
      ],
    );
  }

  void _calendar() => Navigator.push(
    context,
    CampusPageRoute<void>(
      builder: (_) => MangaUpcomingPage(
        service: widget.service, runtime: widget.runtime, incognito: widget.incognito, onCheck: _run,
      ),
    ),
  );

  Future<void> _menu(BuildContext anchor) async {
    final service = widget.service;
    final revision = service.restoreRevision;
    final lock = service.lockRevision;
    if (!_canShowNotice(service, revision, lock)) return;
    final action = await showCampusMenu<_Menu>(
      anchor,
      items: const [
        CampusMenuItem(value: _Menu.calendar, label: '预计日历', icon: CampusIcons.today),
        CampusMenuItem(value: _Menu.queue, label: '下载队列', icon: CampusIcons.download),
        CampusMenuItem(value: _Menu.scope, label: '检查范围', icon: CampusIcons.settings),
      ],
    );
    if (!mounted || !_canShowNotice(service, revision, lock) || selecting) return;
    switch (action) {
      case _Menu.calendar:
        _calendar();
      case _Menu.queue:
        await Navigator.push(context, CampusPageRoute<void>(
          builder: (_) => MangaDownloadsPage(service: service, runtime: widget.runtime, onLibrary: widget.onLibrary),
        ));
      case _Menu.scope:
        await showCampusSheet<void>(
          context: context,
          builder: (_) => _UpdateScope(
            service: service,
            canAct: (sheet) => _current(service, revision) && widget.active &&
                mangaCanAct(sheet, service, revision, lockRevision: lock),
          ),
        );
      case null:
        break;
    }
  }

  Future<void> _filters() async {
    final service = widget.service;
    final revision = service.restoreRevision;
    final lock = service.lockRevision;
    if (!_canShowNotice(service, revision, lock) || selecting) return;
    final next = await showCampusSheet<MangaUpdateFilter>(
      context: context,
      builder: (_) => _UpdateFilterSheet(
        initial: _filter,
        service: service,
        canAct: (sheet) => _current(service, revision) && widget.active &&
            mangaCanAct(sheet, service, revision, lockRevision: lock),
      ),
    );
    if (next == null || next == _filter || !_canShowNotice(service, revision, lock)) return;
    setState(() {
      _filter = next;
      _expanded.clear();
      _members = {};
    });
  }
  Widget? _status() {
    final result = _result;
    final style = Theme.of(context).textTheme.bodyMedium;
    if (_cancel != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.large, CampusGap.small),
        child: CampusSurface(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.medium),
          child: ValueListenableBuilder(
            valueListenable: _progress,
            builder: (context, progress, _) {
              if (progress == null || progress.total == 0) {
                return const CampusLoading(label: '正在检查更新', inline: true);
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('已处理 ${progress.completed} / ${progress.total} 本', style: style),
                  const SizedBox(height: CampusGap.small),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(CampusGap.hairline),
                    child: LinearProgressIndicator(value: progress.completed / progress.total, minHeight: 4),
                  ),
                ],
              );
            },
          ),
        ),
      );
    }
    if (result != null) {
      final palette = CampusPalette.of(context);
      final icon = result.failed > 0 ? CampusIcons.warning : result.cancelled ? CampusIcons.info : CampusIcons.success;
      return Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.large, CampusGap.small),
        child: CampusSurface(
          padding: const EdgeInsets.all(CampusGap.medium),
          child: Row(
            spacing: CampusGap.small,
            children: [
              CampusIcon(icon, size: 18, color: result.failed > 0 ? palette.attentionText : palette.onSurfaceVariant),
              Expanded(child: Text(mangaUpdateSummary(result), style: style)),
            ],
          ),
        ),
      );
    }
    return null;
  }

  Widget _empty(BuildContext context) {
    if (_sourceError) return CampusLoadError(message: '无法读取书架图源', onRetry: _run);
    if (_localOnly == null) return const CampusLoading(label: '正在读取书架图源');
    if (!_filter.isEmpty) {
      return mangaActivityEmpty(
        context, CampusIcons.filter, '没有匹配的更新',
        action: mangaAction('调整筛选', CampusIcons.filter, _filters),
      );
    }
    if (_localOnly! > 0) {
      return mangaActivityEmpty(
        context,
        CampusIcons.folder,
        '暂无远端更新',
        subtitle: '书架里当前仅有 $_localOnly 本本地漫画',
        action: Wrap(
          alignment: WrapAlignment.center,
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            mangaAction(
              _scanning ? '正在重扫' : '重扫本地文件',
              CampusIcons.sync,
              _scanning ? null : _run,
              primary: true,
              busy: _scanning,
            ),
            if (widget.onBrowse != null) mangaAction('浏览图源', CampusIcons.compass, widget.onBrowse),
          ],
        ),
      );
    }
    final checked = widget.lastCheckedAt;
    return mangaActivityEmpty(
      context,
      CampusIcons.reminder,
      '最近没有更新',
      subtitle: checked == 0
          ? '下拉或点检查更新，获取书架新章节'
          : '检查于 ${formatCampusClock(DateTime.fromMillisecondsSinceEpoch(checked, isUtc: true))}',
      action: Wrap(
        alignment: WrapAlignment.center,
        spacing: CampusGap.small,
        runSpacing: CampusGap.small,
        children: [
          mangaAction('检查更新', CampusIcons.sync, _cancel == null ? _run : null, primary: true),
          mangaAction('预计日历', CampusIcons.today, _calendar),
        ],
      ),
    );
  }

  List<Widget> _actions() {
    if (selecting) {
      return [
        CampusGlassCircleButton(
          label: _allSelected ? '取消全部选择' : '全选',
          size: 44,
          active: _allSelected,
          busy: _choosing,
          onPressed: _canSelect ? _selectLoaded : null,
          icon: const CampusIcon(CampusIcons.success),
        ),
        CampusGlassCircleButton(
          label: '反选',
          size: 44,
          onPressed: _canSelect ? () => _selectLoaded(invert: true) : null,
          icon: const CampusIcon(CampusIcons.invertSelection),
        ),
      ];
    }
    final cancel = _cancel;
    final waiting = _localOnly == null && !_sourceError;
    return [
      ValueListenableBuilder(
        valueListenable: _progress,
        builder: (_, progress, _) => CampusGlassCircleButton(
          label: cancel != null ? '停止' : _sourceError ? '重试读取图源' :
              waiting ? '正在读取书架图源' : _localOnly! > 0 ? '重扫本地文件' : '检查更新',
          size: 44,
          busy: cancel != null || _scanning || waiting,
          progress: cancel != null && progress != null && progress.total > 0 ? progress.completed / progress.total : null,
          onPressed: _scanning || waiting ? null : cancel == null ? _run : cancel.isCompleted ? null : () => setState(_stop),
          icon: CampusIcon(cancel == null ? CampusIcons.sync : CampusIcons.stop, size: cancel == null ? null : 16),
        ),
      ),
      CampusGlassCircleButton(
        label: '筛选',
        size: 44,
        active: !_filter.isEmpty,
        onPressed: _filters,
        icon: const CampusIcon(CampusIcons.filter),
      ),
      CampusMenuButton(label: '更新操作', onOpen: _menu),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final standalone = widget.host == null;
    final workspace = widget.service.workspace;
    final page = Scaffold(
      appBar: mangaAppBar(
        context,
        selecting ? '已选 ${_selected.length} 章' : '更新',
        compactTitle: selecting ? '${_selected.length} 章' : null,
        closing: selecting,
        onBack: widget.onBack ?? (selecting ? closeSelection : () => Navigator.maybePop(context)),
        incognito: widget.incognito,
        showIncognitoIcon: false,
        actions: _actions(),
      ),
      body: MangaModeStrip(
        host: widget.host,
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: MangaPagedList<MangaUpdateEntry>(
                service: widget.service,
                controller: widget.controller,
                active: widget.active,
                searching: false,
                incognito: widget.incognito,
                hint: '',
                header: selecting ? null : _sourceError && _loaded.isNotEmpty
                    ? CampusLoadError(message: '无法读取书架图源', onRetry: _run)
                    : _status(),
                refreshControl: selecting ? null : CampusRefreshControl(onRefresh: _run),
                load: _legacyPage,
                loadCursor: workspace is MangaActivityWorkspacePort ? _cursorPage : null,
                filter: _filter,
                idOf: (entry) => entry.chapterId,
                appendPaused: _cancel != null || _scanning,
                canChangeWindow: () => _applying == null,
                onItemsChanged: _itemsChanged,
                sliverBuilder: (context, rows) => MangaChapterDownloads(
                  service: widget.service,
                  runtime: widget.runtime,
                  active: widget.active,
                  child: _feed(context, rows),
                ),
                emptyBuilder: (context, _) => _empty(context),
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: standalone && selecting
          ? CampusToastAnchor(child: SafeArea(top: false, child: _selectionBar()))
          : null,
    );
    if (!standalone) return page;
    return PopScope(
      canPop: !selecting,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) closeSelection();
      },
      child: page,
    );
  }
}

typedef _ScopeData = ({MangaUpdatePreferences settings, List<MangaCategory> categories});
typedef _FilterData = ({List<MangaCategory> categories, List<MangaSourceGroup> sources});

/// 两个面板独立读取。重试期间撤下错误入口，切换工作区或重新上锁后不再发起请求。
class _UpdateSheet<T> extends StatefulWidget {
  const _UpdateSheet({
    required this.title,
    required this.error,
    required this.canAct,
    required this.read,
    required this.builder,
  });

  final String title;
  final String error;
  final bool Function(BuildContext) canAct;
  final Future<T> Function() read;
  final Widget Function(T) builder;

  @override
  State<_UpdateSheet<T>> createState() => _UpdateSheetState<T>();
}

class _UpdateSheetState<T> extends State<_UpdateSheet<T>> {
  late Future<T> _data = readMangaData(widget.read);

  @override
  Widget build(BuildContext context) => MangaSheet(
    title: widget.title,
    child: FutureBuilder<T>(
      future: _data,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) return const CampusLoading(label: '读取中');
        if (snapshot.hasError) {
          return CampusLoadError(
            message: widget.error,
            onRetry: () {
              if (!widget.canAct(context)) return;
              setState(() {
                // 重试若立即失败，重建 FutureBuilder 前也要有错误接收者。
                _data = readMangaData(widget.read)..ignore();
              });
            },
          );
        }
        return widget.builder(snapshot.requireData);
      },
    ),
  );
}

/// 只限定本地更新流，不改手动检查范围或自动更新偏好。
class _UpdateFilterSheet extends StatefulWidget {
  const _UpdateFilterSheet({required this.service, required this.canAct, required this.initial});
  final MangaService service;
  final bool Function(BuildContext) canAct;
  final MangaUpdateFilter initial;

  @override
  State<_UpdateFilterSheet> createState() => _UpdateFilterSheetState();
}

class _UpdateFilterSheetState extends State<_UpdateFilterSheet> {
  late MangaUpdateFilter _draft = widget.initial;

  void _change(MangaUpdateFilter value) {
    if (widget.canAct(context)) setState(() => _draft = value);
  }

  Widget _options(_FilterData data) {
    final heading = Theme.of(context).textTheme.titleMedium;
    Widget chip(String label, IconData icon, bool selected, MangaUpdateFilter Function(bool) change) =>
        CampusGlassChip(
          label: label,
          leading: CampusIcon(icon, size: 16),
          selected: selected,
          onSelected: (value) => _change(change(value)),
        );
    Widget choices(List<Widget> items) => Wrap(
      spacing: CampusGap.small,
      runSpacing: CampusGap.tight,
      children: items,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: CampusScrollFade(
            fogVeil: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: CampusGap.small,
                children: [
                  choices([
                    chip('未读', CampusIcons.eyeClosed, _draft.unread, (v) => _draft.copyWith(unread: v)),
                    chip('已开始', CampusIcons.history, _draft.started, (v) => _draft.copyWith(started: v)),
                    chip('已下载', CampusIcons.download, _draft.downloaded, (v) => _draft.copyWith(downloaded: v)),
                    chip('有书签', CampusIcons.bookmark, _draft.bookmarked, (v) => _draft.copyWith(bookmarked: v)),
                  ]),
                  Text('分类', style: heading),
                  choices([
                    chip('全部分类', CampusIcons.tags, _draft.categoryId == null, (_) => _draft.copyWith(categoryId: null)),
                    for (final category in data.categories)
                      chip(
                        category.isDefault ? '默认分类' : category.name,
                        CampusIcons.tag,
                        _draft.categoryId == category.id,
                        (v) => _draft.copyWith(categoryId: v ? category.id : null),
                      ),
                  ]),
                  Text('图源', style: heading),
                  choices([
                    chip('全部图源', CampusIcons.compass, _draft.sourceId == null, (_) => _draft.copyWith(sourceId: null)),
                    for (final source in data.sources)
                      chip(
                        source.name,
                        source.sourceId.isLocal ? CampusIcons.folder : CampusIcons.web,
                        _draft.sourceId == source.sourceId.decimal,
                        (v) => _draft.copyWith(sourceId: v ? source.sourceId.decimal : null),
                      ),
                  ]),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, CampusGap.large),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            children: [
              mangaAction('重置', CampusIcons.restore, () => _change(const MangaUpdateFilter())),
              mangaAction('应用', CampusIcons.check, () {
                if (widget.canAct(context)) Navigator.pop(context, _draft);
              }, primary: true),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => _UpdateSheet<_FilterData>(
    title: '筛选',
    error: '无法读取筛选条件',
    canAct: widget.canAct,
    read: () async {
      final workspace = widget.service.workspace;
      final (categories, sources) = await (workspace.categories(), workspace.librarySources()).wait;
      return (categories: categories, sources: sources);
    },
    builder: _options,
  );
}

class _UpdateScope extends StatefulWidget {
  const _UpdateScope({required this.service, required this.canAct});
  final MangaService service;
  final bool Function(BuildContext) canAct;

  @override
  State<_UpdateScope> createState() => _UpdateScopeState();
}

class _UpdateScopeState extends State<_UpdateScope> {
  MangaUpdatePreferences? _current;
  bool _saving = false;

  Future<void> _save(MangaUpdatePreferences Function(MangaUpdatePreferences) change) async {
    if (_saving || !widget.canAct(context)) return;
    setState(() => _saving = true);
    try {
      final workspace = widget.service.workspace;
      final settings = change(await workspace.updatePreferences());
      if (!mounted || !widget.canAct(context)) return;
      await workspace.saveUpdatePreferences(settings);
      _current = settings;
    } catch (error, stack) {
      if (mounted && widget.canAct(context)) {
        showMangaError(context, error, stack, message: '无法保存更新设置');
      } else {
        campusLog('[Manga] action=saveUpdatePreferences errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _switch(
    String label,
    bool value,
    MangaUpdatePreferences Function(MangaUpdatePreferences, bool) change, {
    String? subtitle,
  }) => CampusSwitchTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    subtitle: subtitle == null ? null : Text(subtitle),
    value: value,
    onChanged: (v) => _save((current) => change(current, v)),
  );

  Widget _preferences(_ScopeData data) {
    final settings = _current ?? data.settings;
    return IgnorePointer(
      ignoring: _saving,
      child: CampusScrollFade(
        fogVeil: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_saving) const CampusLoading(label: '保存中', inline: true),
              _switch('智能更新', settings.smartUpdate, (p, v) => p.copyWith(smartUpdate: v), subtitle: '仅用于自动检查'),
              _switch('跳过已完结', settings.skipCompleted, (p, v) => p.copyWith(skipCompleted: v)),
              _switch('跳过未读', settings.skipUnread, (p, v) => p.copyWith(skipUnread: v)),
              _switch('跳过未开始', settings.skipUnstarted, (p, v) => p.copyWith(skipUnstarted: v)),
              _switch('同步刷新元数据', settings.refreshMetadata, (p, v) => p.copyWith(refreshMetadata: v)),
              if (data.categories.isNotEmpty) ...[
                const SizedBox(height: CampusGap.large),
                Text('排除分类', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: CampusGap.small),
                Wrap(
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.tight,
                  children: [
                    for (final category in data.categories)
                      CampusGlassChip(
                        label: category.isDefault ? '默认分类' : category.name,
                        leading: const CampusIcon(CampusIcons.tag, size: 16),
                        selected: settings.excludedCategoryIds.contains(category.id),
                        onSelected: (value) => _save((p) => p.copyWith(
                          excludedCategoryIds: value
                              ? {...p.excludedCategoryIds, category.id}
                              : ({...p.excludedCategoryIds}..remove(category.id)),
                        )),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: _UpdateSheet<_ScopeData>(
      title: '检查范围',
      error: '无法读取更新设置',
      canAct: widget.canAct,
      read: () async {
        final workspace = widget.service.workspace;
        return (settings: await workspace.updatePreferences(), categories: await workspace.categories());
      },
      builder: _preferences,
    ),
  );
}
