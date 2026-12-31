import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_empty.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_category_picker.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_library_settings.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_share_sheet.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaDetailPage extends StatefulWidget {
  const MangaDetailPage({super.key, required this.runtime, required this.service, required this.mangaId, this.initialEntry});

  final ToolboxRuntime runtime;
  final MangaService service;
  final int mangaId;
  final MangaLibraryEntry? initialEntry;

  @override
  State<MangaDetailPage> createState() => _MangaDetailPageState();
}

enum _BookAction { refresh, browser, migrate, notes, cover, writeback, resetCover, deleteOffline }

enum _DuplicateAction { keepBoth, migrate, view }

enum _SingleAction { previous, info }

enum _ChapterAction { read, bookmark }

enum _BatchAction {
  download('下载', CampusIcons.download),
  read('标已读', CampusIcons.check),
  unread('标未读', CampusIcons.eyeClosed),
  bookmark('书签', CampusIcons.bookmark),
  deleteOffline('删除离线', CampusIcons.delete);

  const _BatchAction(this.label, this.icon);
  final String label;
  final IconData icon;
}

typedef _Chapters = ({int gap, List<MangaChapterRecord> items, bool more});

class _MangaDetailPageState extends State<MangaDetailPage> {
  static const _pageSize = 50;
  static const _retainedPages = 4;
  final _scroll = ScrollController();
  final _chapterScroll = ScrollController();
  final _headerKey = GlobalKey();
  final _titleKey = GlobalKey();
  final _titleOpacity = ValueNotifier<double>(0);
  double _titleBottom = double.infinity;
  final _heroExtent = ValueNotifier<double>(0);
  final _heroVisible = ValueNotifier<bool>(true);
  static const _readingOrder = MangaChapterFilter(sort: MangaChapterSort.number);
  MangaWorkspacePort get _workspace => widget.service.workspace;
  MangaService? _loadedService;
  int? _loadedRestore;
  int? _loadedMangaId;
  int _snapshotGeneration = 0;
  MangaRecord? _book;
  // 章节只保留视口附近的有限页，滑回已释放的页时再按偏移取数。
  final _pages = <int, _Chapters>{};
  int _count = 0;
  Object? _loadingPage;
  int? _failedPage;
  bool _hasNext = false;
  int _loadSeq = 0;
  bool _busy = false;
  bool _mutating = false;
  bool _openingReader = false;
  bool _failed = false;
  bool _expanded = false;
  String? _knockText;
  bool _refreshing = false;
  bool _batch = false;
  bool _selecting = false;
  _BatchAction? _operation;
  // 保留排序位置以便跨页选择区间，释放页时不持有完整记录。
  final _selected = <int, ({int index, bool bookmark})>{};
  int? _downloadBookId;
  Set<int> _offline = {};
  // 预览是独立路由，收到通知时再读当前详情的离线状态，不另存已下载集合。
  final _previewRevision = ValueNotifier<int>(0);
  bool _checkingPublication = false;
  int _offlineRevision = 0;
  int _committedOfflineRevision = 0;
  int _minValidOfflineRevision = 0;
  int _deleteOpSeq = 0;
  bool _deletingOffline = false;
  bool _reloadingAfterDelete = false;
  bool _pendingOfflineRefresh = false;
  bool _pendingDeleteInvalidation = false;
  int _pendingOfflineRequiredRevision = 0;
  int _lastFollowUpRevision = 0;
  bool _offlineUncertain = false;
  Set<int>? _unreconciledDeleteTargets;
  final Set<int> _pendingSingleDeletes = {};
  bool get _connected => _book?.remoteInstanceId?.isNotEmpty == true;
  MangaChapterFilter _filter = _readingOrder;
  // 写入成功到新首窗提交之间，旧列表仍按 _filter 展示。后发回读继承待生效的整组条件。
  ({MangaChapterFilter filter, Set<String> excluded})? _pendingFilter;
  bool _filterReadFailed = false;
  bool _staleCategories = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_checkBackdrop);
    widget.service.addListener(_checkSnapshot);
    _checkSnapshot();
  }

  @override
  void didUpdateWidget(MangaDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.service != oldWidget.service) {
      oldWidget.service.removeListener(_checkSnapshot);
      widget.service.addListener(_checkSnapshot);
    }
    _checkSnapshot();
  }

  void _checkSnapshot() {
    final service = widget.service;
    if (_loadedService == service && _loadedRestore == service.restoreRevision && _loadedMangaId == widget.mangaId) return;
    // 恢复可能复用书目和章节编号。先绑定新代次，首次加载期间的普通刷新也不会重复开读。
    _snapshotGeneration++;
    _loadedService = service;
    _loadedRestore = service.restoreRevision;
    _loadedMangaId = widget.mangaId;
    _loadSeq++;
    _offlineRevision++;
    _deleteOpSeq++;
    _book = null;
    _knockText = null;
    _pages.clear();
    _loadingPage = null;
    _failedPage = null;
    _count = 0;
    _hasNext = false;
    _filter = _readingOrder;
    _pendingFilter = null;
    _filterReadFailed = false;
    _staleCategories = false;
    _expanded = false;
    _downloadBookId = null;
    _offline = {};
    _clearSelection();
    _operation = null;
    _busy = false;
    _mutating = false;
    _refreshing = false;
    _batch = false;
    _deletingOffline = false;
    _reloadingAfterDelete = false;
    _pendingOfflineRefresh = false;
    _pendingDeleteInvalidation = false;
    _pendingOfflineRequiredRevision = 0;
    _minValidOfflineRevision = 0;
    _offlineUncertain = false;
    _checkingPublication = false;
    _pendingSingleDeletes.clear();
    if (_snapshotGeneration > 1) {
      // didUpdateWidget 也会切换书目，等当前帧结束后再让旧弹层失效。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _previewRevision.value++;
      });
    }
    unawaited(_load());
  }

  bool _currentSnapshot(MangaService service, int restore, int id) =>
      mounted && widget.service == service && service.restoreRevision == restore && widget.mangaId == id &&
      _loadedService == service && _loadedRestore == restore && _loadedMangaId == id && _book?.id == id;

  bool _canShowNotice(MangaService service, int restore) =>
      mounted && widget.service == service && mangaCanAct(context, service, restore);

  // 其他写入、弹窗和区间查询也可能在恢复后才返回，不能再操作新书目的选择和忙态。
  bool Function() _snapshotGuard() {
    final service = widget.service;
    final restore = service.restoreRevision;
    final id = widget.mangaId;
    final generation = _snapshotGeneration;
    return () => generation == _snapshotGeneration && _currentSnapshot(service, restore, id);
  }

  bool Function() _interactionGuard() {
    final snapshot = _snapshotGuard();
    final service = widget.service;
    final restore = service.restoreRevision;
    final lock = service.lockRevision;
    return () => snapshot() && mangaCanAct(context, service, restore, lockRevision: lock);
  }

  @override
  void dispose() {
    widget.service.removeListener(_checkSnapshot);
    _titleOpacity.dispose();
    _heroVisible.dispose();
    _heroExtent.dispose();
    _previewRevision.dispose();
    _scroll.dispose();
    _chapterScroll.dispose();
    super.dispose();
  }

  void _checkBackdrop() {
    final offset = _scroll.hasClients ? _scroll.offset : 0.0;
    _heroVisible.value = offset < _heroExtent.value;
    _titleOpacity.value = ((offset - _titleBottom) / 40 + 1).clamp(0, 1);
  }

  // 前后各多查一条，返回已释放的分页时仍能显示跨页缺章，不需要连带加载前一页。
  Future<_Chapters> _query(int start, MangaChapterFilter filter) async {
    final skip = start == 0 ? 0 : 1;
    final rows = await _workspace.chapters(
      widget.mangaId,
      offset: start - skip,
      limit: _pageSize + skip + 1,
      filter: filter,
    );
    return (
      gap: skip > 0 && rows.length > 1 ? mangaMissingChapters(rows.first, rows[1]) : 0,
      items: rows.skip(skip).take(_pageSize).toList(),
      more: rows.length > _pageSize + skip,
    );
  }

  Future<void> _load({
    bool reset = false,
    bool silent = false,
    String? saved,
    bool reportError = true,
  }) async {
    if (_busy) return;
    final seq = ++_loadSeq;
    final pending = _pendingFilter;
    if (_filterReadFailed) setState(() => _filterReadFailed = false);
    final deleteOp = _deleteOpSeq;
    final service = widget.service;
    final restore = service.restoreRevision;
    final id = widget.mangaId;
    bool current() => mounted && seq == _loadSeq && widget.mangaId == id &&
        widget.service == service && service.restoreRevision == restore;
    final revision = ++_offlineRevision;
    // 已有详情时保留整页交互，阅读器退场后不要先把续读按钮切成禁用态。
    if (!silent || _book == null) {
      setState(() {
        _busy = true;
        _failed = false;
      });
    }
    try {
      final book = await service.workspace.manga(id);
      if (!current()) return;
      if (book == null) {
        setState(() {
          _book = null;
          _pendingFilter = null;
          _staleCategories = false;
          _downloadBookId = null;
          _clearSelection();
          _offline = {};
          _previewRevision.value++;
          _pages.clear();
          _busy = false;
        });
        return;
      }
      // 首窗跟随本书的显式偏好。阅读器退场和离线通知引发的静默回读保持当前列表顺序。
      final selected = pending?.filter ?? (_book == null ? book.savedChapterFilter ?? _readingOrder : _filter);
      String? knockText;
      if (campusIsOhos) {
        try {
          knockText = (await _workspace.buildPublicReadingList([book.id])).toPublicShareText();
        } catch (error, stack) {
          campusLog('[Manga] action=preparePublicBook errorType=${error.runtimeType}\n$stack');
        }
        if (!current()) return;
      }
      // 读后删除只随当次通知发送。首次读索引前先让本书的下载订阅挂载，分页期间沿用同一订阅。
      final downloadBookId = book.remoteInstanceId == null ? null : book.id;
      if (_downloadBookId != downloadBookId) {
        setState(() => _downloadBookId = downloadBookId);
        await WidgetsBinding.instance.endOfFrame;
        if (!current()) return;
      }
      final offline = book.remoteInstanceId == null ? <int>{} : {...await _workspace.offlineChapterIds(book.id)};
      if (!current()) return;
      final pages = <int, _Chapters>{};
      var count = 0;
      var more = false;
      // 读完、改标记后，跨章进度与已读筛选可能改变。只重查首页和驻留页。
      final starts = <int>{0, if (!reset && pending == null) ..._pages.keys}.toList()..sort();
      for (final start in starts) {
        final page = await _query(start, selected);
        if (!current()) return;
        if (page.items.isEmpty && start > 0) break;
        pages[start] = page;
        count = start + page.items.length;
        more = page.more;
        if (!more) break;
      }
      setState(() {
        _busy = false;
        _knockText = knockText;
        _loadingPage = null;
        // 分页期间发起但失败的读取不能挡住本次有效快照，但早于单章删除失效点的旧快照不能解除不确定态。
        if (_book == null && revision < _pendingOfflineRequiredRevision) {
          // 首次分页期间收到变化，先封锁旧索引和续读，交由收尾统一补读。
          _book = book;
          _invalidateOffline();
        } else if (revision > _committedOfflineRevision && revision >= _minValidOfflineRevision) {
          _book = book;
          _commitOffline(offline, revision);
        } else if (!book.downloadedOnly) {
          _book = book;
        }
        _filter = selected;
        _pendingFilter = null;
        if (identical(_book, book)) _staleCategories = false;
        _pages
          ..clear()
          ..addAll(pages);
        if (_pages.length > _retainedPages) _pages.remove(0);
        _failedPage = null;
        _hasNext = more;
        _count = count;
      });
      // 等新章节状态上屏再提示成功，避免用户根据提示重新打开旧的章节操作。
      if (saved != null && mounted && _canShowNotice(service, restore)) showCampusToast(context, saved);
    } catch (error, stack) {
      campusLog('[Manga] action=detail errorType=${error.runtimeType}\n$stack');
      if (current() && pending != null) setState(() => _filterReadFailed = true);
      if (mounted && current() && silent && _book != null && reportError && _canShowNotice(service, restore)) {
        if (pending == null) {
          showCampusToast(context, '更新漫画详情失败');
        } else {
          final canRetry = _interactionGuard();
          showCampusToast(context, '更新漫画详情失败', action: '重试', onAction: () {
            if (canRetry() && current() && !_mutating) unawaited(_load(silent: true));
          });
        }
      }
    } finally {
      // 首次加载失败或遇到工作区恢复时，也要解除本次加载的忙态。
      if (mounted && seq == _loadSeq && _busy) {
        setState(() {
          _busy = false;
          _failed = true;
          _downloadBookId = null;
        });
      }
      // 对同一批未被快照覆盖的通知最多补读一次，失败仍保留通知，等下次正常回读。
      if (deleteOp == _deleteOpSeq && _currentSnapshot(service, restore, id) &&
          _pendingOfflineRefresh && _lastFollowUpRevision < _pendingOfflineRequiredRevision) {
        _lastFollowUpRevision = _pendingOfflineRequiredRevision;
        await _refreshOffline(reportError: false, fromDelete: _pendingDeleteInvalidation);
      }
    }
  }

  bool? _chapterOffline(int id) => _offlineUncertain || _checkingPublication ? null : _offline.contains(id);

  void _invalidateOffline() {
    _offlineUncertain = true;
    _previewRevision.value++;
  }

  void _commitOffline(Set<int> ids, int revision) {
    _committedOfflineRevision = revision;
    _offline = ids;
    if (revision >= _pendingOfflineRequiredRevision) {
      _pendingOfflineRefresh = false;
      _checkingPublication = false;
    }
    if (revision >= _minValidOfflineRevision && revision >= _pendingOfflineRequiredRevision) {
      _offlineUncertain = false;
      _pendingDeleteInvalidation = false;
      _pendingSingleDeletes.clear();
    }
    _previewRevision.value++;
    final targets = _unreconciledDeleteTargets;
    if (targets == null) return;
    _selected.removeWhere((id, _) => targets.contains(id) && !ids.contains(id));
    _unreconciledDeleteTargets = null;
    _selecting = _selected.isNotEmpty;
  }

  Future<void> _onOfflineChanged({Set<int> deletedIds = const {}}) async {
    if (!mounted || _downloadBookId == null) return;
    final fromDelete = deletedIds.isNotEmpty;
    _pendingOfflineRefresh = true;
    _pendingOfflineRequiredRevision = _offlineRevision + 1;
    if (_book == null) return;
    if (fromDelete) {
      _pendingDeleteInvalidation = true;
      _pendingSingleDeletes.addAll(deletedIds);
      _minValidOfflineRevision = math.max(_minValidOfflineRevision, _pendingOfflineRequiredRevision);
      // 单章删除回读在途或与批量删除交错时立即封锁相关目标，直到权威快照提交。
      if (_deletingOffline) {
        _invalidateOffline();
      } else {
        setState(_invalidateOffline);
      }
    } else if (!_deletingOffline && !_reloadingAfterDelete) {
      // 发布任务先于权威索引回读到达。删除收尾仍按既有规则保留已核对的有效快照。
      setState(() {
        _checkingPublication = true;
        _previewRevision.value++;
      });
    }
    if (!_deletingOffline) {
      await _refreshOffline(reportError: fromDelete || !_reloadingAfterDelete, fromDelete: fromDelete);
    }
  }

  // 仅离线集合改变时更新按钮，进度通知不重查目录，也不打断滚动和多选。
  Future<void> _refreshOffline({bool reportError = true, bool fromDelete = false}) async {
    final current = _book;
    if (!mounted || current == null) return;
    final service = widget.service;
    final restore = service.restoreRevision;
    final deleteOp = _deleteOpSeq;
    final revision = ++_offlineRevision;
    bool valid() => deleteOp == _deleteOpSeq && revision > _committedOfflineRevision &&
        revision >= _minValidOfflineRevision && _currentSnapshot(service, restore, current.id);
    try {
      final ids = {...await service.workspace.offlineChapterIds(current.id)};
      if (!valid()) return;
      final book = current.downloadedOnly ? await service.workspace.manga(current.id) : null;
      if (!valid()) return;
      setState(() {
        _commitOffline(ids, revision);
        if (book != null) _book = book;
      });
    } catch (error, stack) {
      // 普通通知与单章删除由按钮列表统一记录和提示，避免回读错误覆盖删除结果。
      // 单章删除触发的失效与错误提示解耦：静默回读失败也要保持待核对，防止开放已删除章节续读。
      final invalidate = reportError || fromDelete || _pendingDeleteInvalidation || _offlineUncertain;
      if (invalidate && revision > _committedOfflineRevision &&
          deleteOp == _deleteOpSeq && _currentSnapshot(service, restore, current.id)) {
        _minValidOfflineRevision = math.max(_minValidOfflineRevision, revision + 1);
        setState(_invalidateOffline);
        if (reportError && _canShowNotice(service, restore)) rethrow;
      }
      campusLog('[Manga] action=refreshOffline errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _page(int start) async {
    if (_busy || _pendingFilter != null || _loadingPage != null || _pages.containsKey(start) || start > _count) return;
    final request = _loadingPage = Object();
    try {
      final page = await _query(start, _filter);
      if (!mounted || _loadingPage != request) return;
      setState(() {
        _failedPage = null;
        _pages[start] = page;
        if (_pages.length > _retainedPages) {
          final farthest = _pages.keys.reduce((a, b) => (a - start).abs() > (b - start).abs() ? a : b);
          _pages.remove(farthest);
        }
        if (start == _count || !page.more) {
          _count = start + page.items.length;
          _hasNext = page.more;
        }
      });
    } catch (error, stack) {
      campusLog('[Manga] action=chapterPage errorType=${error.runtimeType}\n$stack');
      if (mounted && _loadingPage == request) setState(() => _failedPage = start);
    } finally {
      if (_loadingPage == request) _loadingPage = null;
    }
  }

  Future<void> _save(
    Future<void> Function() write,
    String message, {
    bool blocking = false,
    bool resetPage = false,
  }) async {
    if (_busy || _mutating) return;
    final current = _snapshotGuard();
    if (!current()) return;
    // 写入前废弃旧快照。短时本机写入只防重入，远端和文件操作才显示忙态。
    _loadSeq++;
    _mutating = true;
    if (blocking) setState(() => _busy = true);
    final service = widget.service;
    try {
      await write();
      if (!mounted || current()) service.refresh();
    } catch (error, stack) {
      if (!current()) {
        campusLog('[Manga] action=saveDetail errorType=${error.runtimeType}\n$stack');
        return;
      }
      // 写入前已作废上一轮回读。即使本次写入失败，已保存的筛选仍需留下只读重试入口。
      if (_pendingFilter != null) setState(() => _filterReadFailed = true);
      if (error case MangaRemoteException(challenge: final request?)) {
        service.setNeedsVerification(request.sourceId, true);
      }
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '操作失败，请重试'));
      return;
    } finally {
      if (current()) {
        _mutating = false;
        if (blocking) setState(() => _busy = false);
      }
    }
    if (!current()) return;
    await _load(reset: resetPage, silent: true, saved: message);
  }

  Future<void> _refresh(MangaRecord book) async {
    if (_busy || _batch || _mutating || _refreshing || _selecting || !_connected || _book != book ||
        !mangaCanAct(context, widget.service, _loadedRestore!)) {
      return;
    }
    final service = widget.service;
    final current = _snapshotGuard();
    setState(() => _refreshing = true);
    try {
      await _save(
        () async {
          await mangaManualRead(
            context, MangaInteraction(() => widget.service, book.remoteInstanceId!, matches: current),
            widget.runtime.displayOrientation, () => service.workspace.refreshRemoteManga(book.id),
          );
          service.setNeedsVerification(book.remoteInstanceId!, false);
        },
        '章节已刷新',
        blocking: true,
        resetPage: true,
      );
    } finally {
      if (current()) setState(() => _refreshing = false);
    }
  }

  // [人工决策-2026-12-30 21:15:58] D6 按未读候选取前 5、10、25 话直接入队，全部未读仍需确认。
  Future<void> _downloadUnread(BuildContext anchor) async {
    final current = _interactionGuard();
    bool ready() => current() && !_busy && !_batch && !_selecting && _connected && !_offlineUncertain && !_checkingPublication;
    if (!ready()) return;
    final limit = await showCampusMenu<int>(
      anchor,
      items: [
        for (final count in mangaUnreadDownloadLimits)
          CampusMenuItem(value: count, label: '接下来 $count 话', icon: CampusIcons.download),
        const CampusMenuItem(value: 0, label: '全部未读', icon: CampusIcons.download),
      ],
    );
    if (!mounted || limit == null || !ready()) return;
    setState(() => _batch = true);
    final snapshot = _snapshotGuard();
    try {
      await downloadUnreadManga(context, widget.service, [widget.mangaId],
          isCurrent: snapshot, limit: limit == 0 ? null : limit);
    } finally {
      if (snapshot()) setState(() => _batch = false);
    }
  }

  Future<Set<int>?> _reconcileOffline(MangaWorkspacePort workspace, int id) async {
    try {
      return {...await workspace.offlineChapterIds(id)};
    } catch (error, stack) {
      campusLog('[Manga] action=reconcileOffline errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  bool get _selectionUncertain {
    if (_checkingPublication) return true;
    final targets = _unreconciledDeleteTargets;
    if (targets == null) return _offlineUncertain;
    return _selected.keys.any((id) => targets.contains(id) || _pendingSingleDeletes.contains(id));
  }

  bool get _canDeleteSelection => !_selectionUncertain && _selected.keys.any(_offline.contains);

  void _retryDetail() {
    if (!_busy && !_mutating) unawaited(_load(silent: true));
  }

  Widget _offlineRetryButton() => CampusRefreshButton(
    label: '刷新离线状态',
    onPressed: _busy ? null : _retryDetail,
  );

  Future<void> _deleteOffline({bool selection = false}) async {
    final book = _book;
    if (!mounted || book == null || _busy || _mutating) return;
    final service = widget.service;
    final restore = service.restoreRevision;
    final lock = service.lockRevision;
    final previousOp = _deleteOpSeq;
    if (!_currentSnapshot(service, restore, book.id) || !_canShowNotice(service, restore)) return;
    if (selection ? _selectionUncertain : _offlineUncertain) {
      _retryDetail();
      return;
    }
    final workspace = service.workspace;
    // 固定完整选区和其中已离线的交集。未离线章保留原有顺序、区间锚点与书签。
    final selected = selection ? _selected.keys.toSet() : const <int>{};
    final targets = selected.where(_offline.contains).toSet();
    final count = targets.length;
    if (selection && count == 0) return;
    final ok = selection
        ? await showCampusConfirm(
            context,
            title: '删除离线章节？',
            // 长文案：删除前明确实际影响范围、外部目录与阅读记录的保留规则。
            message: '删除所选中 $count 章的离线副本，其余 ${selected.length - count} 章不受影响。'
                '包括外部目录中的下载，保留阅读记录。',
            action: '删除',
            destructive: true,
          )
        : await confirmMangaDeleteOfflineBook(context);
    if (!ok || previousOp != _deleteOpSeq || !_currentSnapshot(service, restore, book.id) ||
        service.lockRevision != lock || !_canShowNotice(service, restore) ||
        _busy || _mutating || _selecting != selection) {
      return;
    }
    if (selection && (_selectionUncertain || selected.length != _selected.length ||
        !selected.containsAll(_selected.keys) || selected.any((id) => targets.contains(id) != _offline.contains(id)))) {
      return;
    }
    final opSeq = ++_deleteOpSeq;
    bool current() => opSeq == _deleteOpSeq && _currentSnapshot(service, restore, book.id);
    _loadSeq++;
    _offlineRevision++;
    setState(() {
      _busy = true;
      _mutating = true;
      _deletingOffline = true;
      _checkingPublication = false;
      if (selection) _operation = _BatchAction.deleteOffline;
    });
    var refresh = false;
    var beforeReload = _offlineRevision;
    int? confirmedRemoved;
    String? failure;
    service.beginOfflineDelete();
    try {
      try {
        if (selection) {
          for (final id in targets) {
            if (!current()) break;
            await workspace.deleteOfflineChapter(id);
            refresh = true;
            if (current()) {
              _selected.remove(id);
              _offline.remove(id);
            }
          }
        } else {
          // 菜单打开后仍可能有下载发布或读后删除，确认后再取核对范围。
          final indexed = await workspace.offlineChapterIds(book.id);
          if (!current()) return;
          // 等待索引期间重锁后只收尾回读，不能沿用旧确认删除或提示成功。
          if (service.lockRevision == lock && _canShowNotice(service, restore)) {
            targets.addAll(indexed);
            if (targets.isNotEmpty) await workspace.deleteOfflineManga(book.id);
            refresh = true;
            if (current()) _offline = {};
          }
        }
      } catch (error, stack) {
        campusLog('[Manga] action=deleteOffline errorType=${error.runtimeType}\n$stack');
        failure = mangaRemoteError(error, selection ? '操作失败，请重试' : '删除离线副本失败，请重试');
        if (targets.isNotEmpty && opSeq == _deleteOpSeq && service.restoreRevision == restore) {
          // 私有文件清理前索引可能已经提交。只核对原目标，不把其他章的变化计入结果。
          final revision = ++_offlineRevision;
          final after = await _reconcileOffline(workspace, book.id);
          if (after == null) {
            refresh = true;
            if (current()) {
              _minValidOfflineRevision = math.max(_minValidOfflineRevision, revision + 1);
              _invalidateOffline();
              if (selection) (_unreconciledDeleteTargets ??= <int>{}).addAll(targets);
            }
          } else {
            confirmedRemoved = targets.difference(after).length;
            if (confirmedRemoved > 0) refresh = true;
            if (current()) {
              // 此次仅核对索引，删除期间的通知还要等收尾回读续读目标。
              if (_pendingOfflineRefresh) _pendingOfflineRequiredRevision = revision + 1;
              _commitOffline(after, revision);
              if (selection) _selected.removeWhere((id, _) => targets.contains(id) && !after.contains(id));
            }
          }
        }
      } finally {
        if (current()) {
          setState(() {
            _busy = false;
            _mutating = false;
            _deletingOffline = false;
            _reloadingAfterDelete = true;
            _operation = null;
            _selecting = _selected.isNotEmpty;
          });
        }
      }
      if (!current()) return;
      // 解除忙态后统一回读续读目标和驻留页，覆盖删除期间合并的离线通知。
      beforeReload = _offlineRevision;
      await _load(silent: true, reportError: false);
      if (mounted && current()) _reloadingAfterDelete = false;
    } finally {
      await service.endOfflineDelete(
        shouldRefresh: () => refresh && service.restoreRevision == restore,
      );
    }
    if (!mounted || !current()) return;
    if (service.lockRevision != lock || !_canShowNotice(service, restore)) return;
    if (failure != null && !_offlineUncertain) {
      final removed = confirmedRemoved ?? targets.difference(_offline).length;
      if (removed > 0) {
        failure = removed == targets.length
            ? '离线记录已移除，文件清理可能未完成'
            : '已移除 $removed 章离线记录，其余章节请核对后重试';
      }
    }
    if (_offlineUncertain || _committedOfflineRevision <= beforeReload) {
      final message = _offlineUncertain
          ? '删除结果暂时无法核对，请刷新后再操作'
          : failure ?? (targets.isEmpty ? '更新漫画详情失败' : '已删除离线副本，请刷新详情');
      showCampusToast(context, message, action: '刷新', onAction: () {
        if (current() && _canShowNotice(service, restore)) _retryDetail();
      });
    } else if (failure != null) {
      showCampusToast(context, failure);
    } else if (targets.isNotEmpty) {
      showCampusToast(context, '已删除离线副本');
    }
  }

  Future<void> _menu(BuildContext anchor, MangaRecord book) async {
    final service = widget.service;
    final current = _interactionGuard();
    if (!current() || _book != book || _busy || _batch || _selecting) return;
    final revision = ++_offlineRevision;
    var hasOffline = _offline.isNotEmpty;
    final pick = widget.runtime.pickImage;
    MangaRemoteKind? enhanced;
    // 只在展开操作菜单时查询连接器类型，读取授权失败不阻止本机操作。
    if (book.remoteInstanceId != null) {
      try {
        hasOffline = (await service.workspace.offlineChapterIds(book.id)).isNotEmpty;
        if (!current() || revision != _offlineRevision) return;
        final servers = await service.workspace.remoteServers();
        enhanced = servers.where((s) => s.instanceId == book.remoteInstanceId && s.kind != MangaRemoteKind.opds).firstOrNull?.kind;
      } catch (error, stack) {
        campusLog('[Manga] action=enhancedAvailability errorType=${error.runtimeType}\n$stack');
      }
      if (!mounted || !anchor.mounted || _busy || _selecting || _book != book) return;
      if (!current() || revision != _offlineRevision) return;
    }
    final action = await showCampusMenu<_BookAction>(
      anchor,
      items: [
        if (_connected)
          const CampusMenuItem(value: _BookAction.refresh, label: '刷新章节', icon: CampusIcons.sync),
        if (!book.data.source.isLocal && isPublicMangaUrl(book.data.url))
          const CampusMenuItem(value: _BookAction.browser, label: '网页打开', icon: CampusIcons.open),
        if (book.favorite)
          const CampusMenuItem(value: _BookAction.migrate, label: '迁移到其他图源', icon: CampusIcons.swapDevice),
        const CampusMenuItem(value: _BookAction.notes, label: '编辑笔记', icon: CampusIcons.edit),
        if (pick != null)
          const CampusMenuItem(value: _BookAction.cover, label: '自定义封面', icon: CampusIcons.image),
        if (enhanced != null)
          const CampusMenuItem(value: _BookAction.writeback, label: '回写进度', icon: CampusIcons.send),
        if (book.customCover)
          const CampusMenuItem(value: _BookAction.resetCover, label: '重置封面', icon: CampusIcons.restore, destructive: true),
        if (hasOffline)
          const CampusMenuItem(value: _BookAction.deleteOffline, label: '删除全书离线', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (action == null || !current() || _book != book || _busy || _batch || _selecting) return;
    await _bookAction(book, action, enhanced: enhanced);
  }

  Future<void> _coverPreview(MangaRecord book) async {
    final current = _snapshotGuard();
    final actionStyle = FilledButton.styleFrom(
      backgroundColor: Colors.white.withValues(alpha: .16),
      foregroundColor: Colors.white,
      iconColor: Colors.white,
      side: BorderSide(color: Colors.white.withValues(alpha: .24)),
    );
    final action = await Navigator.of(context, rootNavigator: false).push<_BookAction>(
      _MangaCoverPreviewRoute<_BookAction>(
        barrierColor: Colors.black.withValues(alpha: .95),
        barrierDismissible: true,
        barrierLabel: '关闭封面大图',
        transitionDuration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
        transitionBuilder: (context, animation, secondary, child) {
          final eased = animation.drive(CurveTween(curve: Curves.easeOutCubic));
          return FadeTransition(
            opacity: eased,
            child: ScaleTransition(scale: eased.drive(Tween(begin: .94, end: 1.0)), child: child),
          );
        },
        pageBuilder: (context, animation, secondary) => Material(
          type: MaterialType.transparency,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: () => Navigator.pop(context),
            child: SafeArea(
              minimum: const EdgeInsets.all(CampusGap.small),
              child: Column(
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: IconButton(
                      tooltip: '关闭封面大图',
                      style: ButtonStyle(backgroundColor: WidgetStatePropertyAll(Colors.white.withValues(alpha: .14))),
                      icon: const CampusIcon(CampusIcons.close, color: Colors.white),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
                  Expanded(
                    child: InteractiveViewer(
                      minScale: 1,
                      maxScale: 4,
                      child: MangaCover(path: book.coverPath, fit: BoxFit.contain),
                    ),
                  ),
                  if (widget.runtime.pickImage != null || book.customCover)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: CampusGap.medium),
                      child: Wrap(
                        alignment: WrapAlignment.center,
                        spacing: CampusGap.small,
                        runSpacing: CampusGap.small,
                        children: [
                          if (widget.runtime.pickImage != null)
                            FilledButton.tonalIcon(
                              style: actionStyle,
                              onPressed: () => Navigator.pop(context, _BookAction.cover),
                              icon: const CampusIcon(CampusIcons.image),
                              label: const Text('自定义封面'),
                            ),
                          if (book.customCover)
                            FilledButton.tonalIcon(
                              style: actionStyle,
                              onPressed: () => Navigator.pop(context, _BookAction.resetCover),
                              icon: const CampusIcon(CampusIcons.restore),
                              label: const Text('重置封面'),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (current() && action != null) await _bookAction(book, action);
  }

  Future<void> _bookAction(MangaRecord book, _BookAction action, {MangaRemoteKind? enhanced}) async {
    final current = _snapshotGuard();
    if (!current() || book.id != widget.mangaId) return;
    switch (action) {
      case _BookAction.refresh:
        await _refresh(book);
      case _BookAction.browser:
        if (book.data.source.isLocal || !isPublicMangaUrl(book.data.url)) return;
        final canAct = _interactionGuard();
        try {
          final opened = await launchUrl(Uri.parse(book.data.url), mode: LaunchMode.externalApplication);
          if (mounted && canAct() && !opened) showCampusToast(context, '无法打开浏览器');
        } catch (error, stack) {
          campusLog('[Manga] action=openBrowser errorType=${error.runtimeType}\n$stack');
          if (mounted && canAct()) showCampusToast(context, '无法打开浏览器');
        }
      case _BookAction.migrate:
        await _migrate(book);
      case _BookAction.notes:
        await _notes(book);
      case _BookAction.writeback:
        final ok = await showCampusConfirm(
          context,
          title: '回写 ${enhanced?.label} 进度？',
          message: '将最近阅读的章节与页码发送到已连接的书库，可能覆盖远端进度。',
          action: '确认回写',
        );
        if (current() && ok) await _save(() => _workspace.syncEnhancedRemoteProgress(book.id), '已回写阅读进度', blocking: true);
      case _BookAction.deleteOffline:
        await _deleteOffline();
      case _BookAction.cover:
        final pick = widget.runtime.pickImage;
        if (pick == null) return;
        try {
          final image = await pick(source: ImageSource.gallery, maxSide: 1600, quality: 92);
          if (image == null) return;
          try {
            if (current()) await _save(() => _workspace.setCover(book.id, File(image.path)), '封面已更新', blocking: true);
          } finally {
            await image.discard();
          }
        } catch (error, stack) {
          if (mounted) showMangaError(context, error, stack, message: '选图或清理临时图片失败');
        }
      case _BookAction.resetCover:
        final ok = await showCampusConfirm(context, title: '重置封面', message: '删除自定义封面，恢复原封面？', action: '重置', destructive: true);
        if (current() && ok) await _save(() => _workspace.setCover(book.id, null), '已恢复原封面', blocking: true);
    }
  }

  Future<void> _favorite(MangaRecord book) async {
    if (_busy || _mutating) return;
    if (book.favorite) {
      final current = _snapshotGuard();
      final ok = await showCampusConfirm(context, title: '移出书架', message: '保留本地文件、笔记和阅读记录。', action: '移出', destructive: true);
      if (current() && ok) await _save(() => _workspace.setFavorite({book.id}, false), '已移出书架');
      return;
    }
    await _changeLibrary(book);
  }

  MangaDetailPage _detail(int id) => MangaDetailPage(runtime: widget.runtime, service: widget.service, mangaId: id);

  Future<void> _migrate(MangaRecord book) async {
    final current = _snapshotGuard();
    if (!book.favorite || !current()) return;
    await Navigator.push(context, CampusPageRoute<void>(
      builder: (_) => MangaMigrationPage(
        runtime: widget.runtime,
        service: widget.service,
        book: book,
        incognito: widget.service.confirmedIncognito,
        detailBuilder: MangaDetailPage.new,
      ),
    ));
    if (current()) await _load(silent: true);
  }

  Future<_DuplicateAction?> _duplicateChoice(MangaRecord book) => showCampusSheet<_DuplicateAction>(
    context: context,
    builder: (sheet) => MangaSheet(
      title: '已有同名收藏',
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.small,
          children: [
            BalancedText('书架中已有《${book.title}》，仍要加入吗？'),
            FilledButton.icon(
              onPressed: () => Navigator.pop(sheet, _DuplicateAction.keepBoth),
              icon: const CampusIcon(CampusIcons.add),
              label: const Text('仍要加入'),
            ),
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(sheet, _DuplicateAction.migrate),
              icon: const CampusIcon(CampusIcons.swapDevice),
              label: const Text('迁移'),
            ),
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(sheet, _DuplicateAction.view),
              icon: const CampusIcon(CampusIcons.open),
              label: const Text('查看已有'),
            ),
          ],
        ),
      ),
    ),
  );

  Future<bool> _confirmFavorite(MangaRecord book) async {
    final current = _interactionGuard();
    try {
      final id = await _workspace.findExactFavoriteByTitle(book.title, excludeMangaId: book.id);
      if (!mounted || !current()) return false;
      if (id == null) return true;
      final choice = await _duplicateChoice(book);
      if (!current() || choice == null) return false;
      if (choice == _DuplicateAction.keepBoth) return true;
      final existing = await _workspace.manga(id);
      if (!mounted || !current()) return false;
      if (existing == null || existing.id != id || id == book.id || !existing.favorite || existing.title != book.title) {
        showCampusToast(context, '同名收藏已变更，请重新操作');
      } else if (choice == _DuplicateAction.migrate) {
        // 原书是已有收藏。迁移页按原书图源排除同源候选，返回时不继续发起收藏。
        await _migrate(existing);
      } else {
        await Navigator.push(context, CampusPageRoute<void>(builder: (_) => _detail(id)));
        if (current()) await _load(silent: true);
      }
    } catch (error, stack) {
      if (mounted && current()) {
        showMangaError(context, error, stack, message: '核对同名收藏失败，请重试');
      } else {
        campusLog('[Manga] action=checkDuplicate errorType=${error.runtimeType}\n$stack');
      }
    }
    return false;
  }

  Future<void> _changeLibrary(MangaRecord book, {bool categories = false}) async {
    if (_busy || _mutating) return;
    final snapshot = _snapshotGuard();
    final current = _interactionGuard();
    if (!current()) return;
    _mutating = true;
    try {
      // 管理页删分类后即使取消草稿也要作废旧编号。若上次回读失败，先重查再允许入架。
      if (_staleCategories) {
        await _load(silent: true);
        if (!mounted || !current() || _staleCategories) return;
        book = _book!;
      }
      if (!book.favorite && !await _confirmFavorite(book)) return;
      if (!mounted || !current()) return;
      void deleted(int id) {
        if (!snapshot() || !book.categoryIds.contains(id)) return;
        _loadSeq++;
        _staleCategories = true;
      }

      final saved = categories
          ? await pickMangaCategories(
              context, widget.service, {book.id: book.categoryIds},
              addToLibrary: !book.favorite,
              isCurrent: snapshot,
              onCategoryDeleted: deleted,
            )
          : await addMangaToLibrary(context, widget.service, book, isCurrent: snapshot, onCategoryDeleted: deleted);
      if (snapshot() && (saved || _staleCategories)) await _load(silent: true);
    } finally {
      if (snapshot()) _mutating = false;
    }
  }

  Future<void> _track(MangaRecord book) async {
    await Navigator.push(
      context,
      CampusPageRoute<void>(builder: (_) => MangaBookTrackPage(service: widget.service, runtime: widget.runtime, book: book)),
    );
    if (mounted) await _load(silent: true);
  }

  Future<void> _notes(MangaRecord book) async {
    var value = book.notes;
    var saving = false;
    var confirming = false;
    var drag = 0.0;
    final service = widget.service;
    final current = _snapshotGuard();
    final restore = service.restoreRevision;
    final saved = await showCampusSheet<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, update) => PopScope(
          canPop: !saving && value == book.notes,
          onPopInvokedWithResult: (popped, _) async {
            if (popped || saving || confirming || !mangaCanAct(context, service, service.restoreRevision)) return;
            final lock = service.lockRevision;
            confirming = true;
            final discard = await showCampusConfirm(
              context,
              title: '放弃未保存的笔记更改？',
              message: '离开后本次修改将丢失。',
              cancel: '继续编辑',
              action: '放弃',
              destructive: true,
            );
            confirming = false;
            if (context.mounted && discard && mangaCanAct(context, service, service.restoreRevision, lockRevision: lock)) {
              Navigator.pop(context, false);
            }
          },
          // 系统弹层下拉会直接 pop。编辑中改经 maybePop，手柄和内容滚动仍由子组件处理。
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: (_) => drag = 0,
            onVerticalDragUpdate: (details) => drag += details.primaryDelta ?? 0,
            onVerticalDragEnd: (details) {
              if (drag > 96 || (details.primaryVelocity ?? 0) > 700) unawaited(Navigator.maybePop(context));
            },
            child: MangaSheet(
              title: '编辑笔记',
              child: Padding(
                padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Flexible(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.only(top: campusFieldGap(context)),
                        child: TextFormField(
                          initialValue: book.notes,
                          enabled: !saving,
                          autofocus: true,
                          minLines: 3,
                          maxLines: 8,
                          decoration: const InputDecoration(labelText: '笔记'),
                          onChanged: (text) {
                            final changed = (value == book.notes) != (text == book.notes);
                            value = text;
                            if (changed) update(() {});
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: CampusGap.medium),
                    CampusToastAnchor(
                      child: FilledButton(
                        style: campusProminent,
                        onPressed: saving
                            ? null
                            : () async {
                                if (!current()) {
                                  showCampusToast(context, '书库已变更，请复制笔记后重新打开');
                                  return;
                                }
                                if (!mangaCanAct(context, service, restore)) return;
                                if (value == book.notes) {
                                  Navigator.pop(context, false);
                                  return;
                                }
                                update(() => saving = true);
                                try {
                                  await service.workspace.setNotes(book.id, value);
                                  if (!context.mounted) return;
                                  update(() => saving = false);
                                  if (!current()) return;
                                  service.refresh();
                                  if (mangaCanAct(context, service, restore)) Navigator.pop(context, true);
                                } catch (error, stack) {
                                  if (!context.mounted) return;
                                  update(() => saving = false);
                                  showMangaError(context, error, stack, message: '笔记保存失败，请重试');
                                }
                              },
                        child: CampusBusyContent(
                          busy: saving,
                          icon: const CampusIcon(CampusIcons.check),
                          label: '保存',
                          busyLabel: '保存中',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (mounted && saved == true && current()) {
      showCampusToast(context, '笔记已保存');
      await _load(silent: true);
    }
  }

  Future<void> _filterChapters(MangaRecord book) async {
    final current = _interactionGuard();
    final pending = _pendingFilter;
    final result = await showCampusSheet<(MangaChapterFilter?, Set<String>)>(
      context: context,
      builder: (_) => _ChapterFilterSheet(
        book: book,
        filter: pending?.filter ?? _filter,
        excluded: pending?.excluded ?? book.excludedScanlators.toSet(),
      ),
    );
    if (!current() || result == null) return;
    final (filter, excluded) = result;
    await _applyFilter(_book!, filter, excluded);
  }

  Future<void> _applyFilter(MangaRecord book, MangaChapterFilter? filter, Set<String> excluded) async {
    final current = _snapshotGuard();
    final previous = _pendingFilter?.excluded ?? book.excludedScanlators;
    final changed = excluded.length != previous.length || !excluded.containsAll(previous);
    // 排除组变更才重算摘要和续读。重置以 null 写入，首窗立即恢复话号正序。
    await _save(() async {
      await _workspace.saveMangaChapterFilter(book.id, filter, excludedScanlators: changed ? excluded : null);
      if (!current()) return;
      _pendingFilter = (filter: filter ?? _readingOrder, excluded: excluded);
      _loadingPage = null;
    }, changed ? '汉化组已更新' : '章节设置已更新', blocking: true);
  }

  Future<void> _read(int chapterId, {bool restart = false, bool resume = false}) async {
    if (_busy || _openingReader || !mangaCanAct(context, widget.service, _loadedRestore!)) return;
    if (_book?.downloadedOnly == true && _offlineUncertain) {
      _retryDetail();
      return;
    }
    if (_book?.downloadedOnly == true && _checkingPublication) {
      showCampusToast(context, '正在核对离线状态');
      return;
    }
    if (!resume && _book?.downloadedOnly == true && _book?.remoteInstanceId != null && !_offline.contains(chapterId)) {
      showCampusToast(context, '本章尚未下载');
      return;
    }
    final route = CampusPageRoute<void>(
      builder: (_) => MangaReaderPage(
        runtime: widget.runtime,
        service: widget.service,
        chapterId: chapterId,
        restart: restart,
        filter: resume ? _readingOrder : _filter,
        // 系统返回时进度写入可能晚于转场，等控制器收尾再回读当前分页。
        onClosed: () async {
          if (mounted) await _load(silent: true);
        },
      ),
    );
    _openingReader = true;
    try {
      await Navigator.push(context, route);
    } finally {
      _openingReader = false;
    }
  }

  // [人工决策-2026-12-30 21:29:04] D1 长按章节进入多选，单选时从菜单标记此前已读或查看只读信息。
  Future<void> _singleMenu(BuildContext anchor) async {
    if (_busy || _batch || _selected.length != 1) return;
    final current = _interactionGuard();
    final id = _selected.keys.single;
    final index = _selected[id]!.index;
    bool selected() => current() && !_busy && !_batch && _selected.length == 1 && _selected[id]?.index == index;
    if (!selected()) return;
    final action = await showCampusMenu<_SingleAction>(
      anchor,
      items: const [
        CampusMenuItem(value: _SingleAction.previous, label: '标记此前已读', icon: CampusIcons.history),
        CampusMenuItem(value: _SingleAction.info, label: '章节信息', icon: CampusIcons.info),
      ],
    );
    if (action == null || !selected()) return;
    if (action == _SingleAction.previous) {
      await _markPrevious(id);
      return;
    }
    try {
      // 离开驻留窗口后只补读原位置的一条。刷新可能改变排序，必须同时核对书目与章节身份。
      final chapter = _at(index) ?? (await _workspace.chapters(
        widget.mangaId, offset: index, limit: 1, filter: _filter,
      )).firstOrNull;
      if (!mounted || !selected()) return;
      if (chapter == null || chapter.mangaId != widget.mangaId || chapter.id != id) {
        showCampusToast(context, '章节已变更，请重新选择');
        return;
      }
      await _preview(chapter);
    } catch (error, stack) {
      if (mounted && selected()) {
        showMangaError(context, error, stack, message: '读取章节信息失败');
      } else {
        campusLog('[Manga] action=chapterInfo errorType=${error.runtimeType}\n$stack');
      }
    }
  }

  Future<void> _preview(MangaChapterRecord chapter) async {
    final current = _snapshotGuard();
    await showCampusSheet<void>(
      context: context,
      builder: (_) => ListenableBuilder(
        listenable: _previewRevision,
        builder: (_, _) => current()
            ? _ChapterPreview(
                chapter: chapter,
                offline: _chapterOffline(chapter.id),
                remote: !_book!.data.source.isLocal,
              )
            : const MangaSheet(title: '章节已变更', child: SizedBox.shrink()),
      ),
    );
  }

  Future<void> _chapterAction(MangaChapterRecord chapter, _ChapterAction action) async {
    if (_busy || _batch || _selecting || ModalRoute.isCurrentOf(context) != true) return;
    switch (action) {
      case _ChapterAction.read:
        if (chapter.read && chapter.data.lastPageRead > 0) {
          final current = _snapshotGuard();
          final confirmed = await showCampusConfirm(
            context,
            title: '标记未读？',
            message: '将重置本章阅读页码，保留历史和书签。',
            action: '标记未读',
          );
          if (!current() || !confirmed) return;
        }
        await _save(
          () => _workspace.setChapter(chapter.id, read: !chapter.read),
          chapter.read ? '已标记未读' : '已标记已读',
        );
      case _ChapterAction.bookmark:
        await _save(
          () => _workspace.setChapter(chapter.id, bookmark: !chapter.bookmark),
          chapter.bookmark ? '已取消书签' : '已添加书签',
        );
    }
  }

  Future<void> _markPrevious(int id) async {
    final current = _interactionGuard();
    final ok = await showCampusConfirm(context, title: '标记此前已读', message: '按话号和图源顺序标记此前章节，跳过已排除的汉化组。', action: '标记已读');
    if (!current() || !ok || _selected.length != 1 || !_selected.containsKey(id)) return;
    await _save(() async {
      await _workspace.markPreviousRead(id);
      if (current() && _selecting) _clearSelection();
    }, '已标记此前章节', blocking: true);
  }

  void _toggle(MangaChapterRecord chapter, int index) => setState(() {
    if (_selected.remove(chapter.id) == null) _selected[chapter.id] = (index: index, bookmark: chapter.bookmark);
    _selecting = _selected.isNotEmpty;
    if (!_selecting) _unreconciledDeleteTargets = null;
  });

  Future<void> _selectRange(MangaChapterRecord target, int index) async {
    final anchor = _selected.values.lastOrNull?.index ?? index;
    final first = math.min(anchor, index);
    final last = math.max(anchor, index);
    final range = <int, ({int index, bool bookmark})>{};
    final seq = ++_loadSeq;
    setState(() => _busy = true);
    try {
      for (var start = first ~/ _pageSize * _pageSize; start <= last; start += _pageSize) {
        final page = _pages[start] ?? await _query(start, _filter);
        if (!mounted || seq != _loadSeq) return;
        for (var i = math.max(first, start); i <= last && i < start + _pageSize; i++) {
          final chapter = page.items[i - start];
          range[chapter.id] = (index: i, bookmark: chapter.bookmark);
        }
      }
      // 长按终点成为下次的起点，反向选择和已选章节也一样。
      _selected.addAll(range);
      _selected.remove(target.id);
      _selected[target.id] = (index: index, bookmark: target.bookmark);
    } catch (error, stack) {
      if (mounted && seq == _loadSeq) showMangaError(context, error, stack, message: '选取章节失败，请重试');
    } finally {
      if (mounted && seq == _loadSeq) setState(() => _busy = false);
    }
  }

  bool get _allLoadedSelected => _pages.values.any((page) => page.items.isNotEmpty) &&
      _pages.values.every((page) => page.items.every((chapter) => _selected.containsKey(chapter.id)));

  void _selectLoaded({bool invert = false}) {
    final clear = !invert && _allLoadedSelected;
    setState(() {
      for (final start in _pages.keys.toList()..sort()) {
        for (final (i, chapter) in _pages[start]!.items.indexed) {
          if ((invert || clear) && _selected.remove(chapter.id) != null) continue;
          _selected[chapter.id] = (index: start + i, bookmark: chapter.bookmark);
        }
      }
      _selecting = _selected.isNotEmpty;
      if (!_selecting) _unreconciledDeleteTargets = null;
    });
    if (_hasNext || _count > _retainedPages * _pageSize) {
      final action = invert ? '反选' : clear ? '取消全选' : '全选';
      showCampusToast(context, '已对当前加载的章节$action');
    }
  }

  void _clearSelection() {
    _selected.clear();
    _selecting = false;
    _unreconciledDeleteTargets = null;
  }

  void _closeSelection() {
    if (!_busy) setState(_clearSelection);
  }

  Future<void> _applySelection(_BatchAction action) async {
    if (!mounted || _busy || _mutating || _selected.isEmpty) return;
    final current = _snapshotGuard();
    final service = widget.service;
    final restore = service.restoreRevision;
    if (!current() || !_canShowNotice(service, restore)) return;
    if ((action == _BatchAction.download || action == _BatchAction.deleteOffline) && _selectionUncertain) return;
    if (action == _BatchAction.download && (!_connected || _selected.keys.every(_offline.contains))) return;
    if (action == _BatchAction.deleteOffline) {
      if (!_canDeleteSelection) return;
      await _deleteOffline(selection: true);
      return;
    }
    final canAct = _interactionGuard();
    final count = _selected.length;
    final bookmark = action == _BatchAction.bookmark ? !_selected.values.every((value) => value.bookmark) : null;
    final read = switch (action) {
      _BatchAction.read => true,
      _BatchAction.unread => false,
      _ => null,
    };
    if (read == false || bookmark == false) {
      final ok = await showCampusConfirm(
        context,
        title: read == false ? '标记未读？' : '取消书签？',
        message: read == false ? '将重置所选 $count 章的阅读页码，保留历史和书签。' : '将取消所选 $count 章的书签。',
        action: read == false ? '标记未读' : '取消书签',
        destructive: bookmark == false,
      );
      if (!ok || !canAct() || _selected.length != count) return;
    }
    _loadSeq++;
    setState(() {
      _operation = action;
      _busy = true;
    });
    try {
      String? notice;
      if (action == _BatchAction.download) {
        notice = await enqueueMangaDownloadsNotice(_workspace, _selected.keys.toSet());
      } else {
        // 只提交选中的章节。分批写入时移除已落库的部分，失败后可以继续。
        await _workspace.setChapters(
          _selected.keys.toSet(),
          read: read,
          bookmark: bookmark,
          onApplied: (ids) {
            if (!current()) return;
            for (final id in ids) {
              _selected.remove(id);
            }
          },
        );
      }
      if (!current()) return;
      _clearSelection();
      if (mounted && canAct()) {
        showCampusToast(context, switch (read) {
          true => '已标记已读',
          false => '已标记未读',
          null when bookmark != null => bookmark ? '已添加书签' : '已取消书签',
          null => notice!,
        });
      }
    } catch (error, stack) {
      if (mounted && canAct()) {
        final message = _selected.length == count
            ? mangaRemoteError(error, '操作失败，请重试')
            : '已更新 ${count - _selected.length} 章，其余章节可重试';
        showMangaError(context, error, stack, message: message);
      } else {
        campusLog('[Manga] action=applySelection errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (current()) {
        setState(() {
          _busy = false;
          _operation = null;
          _selecting = _selected.isNotEmpty;
        });
      }
      if (current() && _selected.length < count && action != _BatchAction.download) {
        service.refresh();
        if (current()) await _load(silent: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) => MangaStableInsets(
    child: PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _selecting) _closeSelection();
      },
      child: Builder(builder: _scaffold),
    ),
  );

  Widget _scaffold(BuildContext context) {
    final book = _failed ? null : _book;
    final text = _knockText;
    return CampusKnockShareScope(
      enabled: text != null && !_busy && book != null && !_selecting,
      payloadKey: text,
      onActivate: () => CampusOhosShare.setKnockText(title: '漫画书单', text: text!),
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: _selecting ? mangaAppBar(
          context,
          _selected.isEmpty ? '选择章节' : '已选 ${_selected.length} 章',
          compactTitle: _selected.isEmpty ? null : '${_selected.length} 章',
          closing: true,
          incognito: widget.service.confirmedIncognito,
          onBack: _closeSelection,
          actions: [
            if (_offlineUncertain) _offlineRetryButton(),
            if (_selected.length == 1)
              CampusMenuButton(label: '章节操作', onOpen: _busy ? null : _singleMenu),
            ...mangaSelectionActions(
              allSelected: _allLoadedSelected,
              enabled: !_busy && _count > 0,
              onToggleAll: _selectLoaded,
              onInvert: () => _selectLoaded(invert: true),
            ),
          ],
        ) : AppBar(
          title: book == null ? null : ValueListenableBuilder<double>(
            valueListenable: _titleOpacity,
            builder: (context, opacity, _) => opacity == 0 ? const SizedBox.shrink() : Opacity(
              opacity: MediaQuery.disableAnimationsOf(context) ? 1 : opacity,
              child: Text(book.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
          leading: IconButton(
            tooltip: '返回',
            constraints: const BoxConstraints.tightFor(width: kMinInteractiveDimension, height: kMinInteractiveDimension),
            icon: const CampusIcon(CampusIcons.back),
            onPressed: () => Navigator.pop(context),
          ),
          actions: [
            if (widget.service.confirmedIncognito)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: CampusGap.small),
                child: CampusIcon(CampusIcons.hatGlasses, size: 18, color: CampusPalette.of(context).attentionText,
                    semanticLabel: '无痕模式已开启'),
              ),
            if (book != null && _offlineUncertain)
              _offlineRetryButton()
            else if (book != null && _filterReadFailed)
              CampusRefreshButton(label: '重新读取章节', onPressed: _busy ? null : _retryDetail),
            if (book != null)
              CampusGlassCircleButton(
                label: '筛选与排序',
                size: 44,
                active: _filtered,
                icon: const CampusIcon(CampusIcons.filter),
                onPressed: _busy || _batch ? null : () => _filterChapters(book),
              ),
            if (book != null)
              CampusMenuButton(
                busy: _busy,
                label: _refreshing ? '刷新中' : _busy ? '处理中' : '漫画操作',
                onOpen: _busy || _batch ? null : (anchor) => _menu(anchor, book),
              ),
            const SizedBox(width: CampusGap.small),
          ],
        ),
        body: MangaChapterDownloads(
          runtime: widget.runtime,
          service: widget.service,
          mangaId: _downloadBookId,
          onOfflineChanged: _onOfflineChanged,
          child: book != null || (_snapshotGeneration == 1 && !_failed && _busy && widget.initialEntry != null)
              ? _content(context, book)
              : Center(
                  child: _failed
                      ? CampusLoadError(message: '加载漫画失败', onRetry: _load)
                      : _busy
                      ? const CampusLoading(label: '加载漫画')
                      : CampusActivityEmpty(title: '漫画不存在', icon: CampusIcons.manga, action: _returnToLibrary()),
                ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, MangaRecord? book) {
    final padding = MediaQuery.paddingOf(context);
    final top = padding.top + kToolbarHeight;
    final width = MediaQuery.sizeOf(context).width - padding.horizontal;
    // [人工决策-2026-12-30 21:15:58] D9 先按安全区可用宽度分栏，再限制各栏宽度。
    const leftWidth = 344.0;
    const gap = CampusGap.section;
    const rightLimit = 640.0;
    final wide = width >= 840;
    final actionsWidth = wide ? math.min(rightLimit, width - leftWidth - gap) : width;
    final buttonHeight = _selecting
        ? CampusNavigationBar.heightOf(context)
        : _primaryHeight(context, book, math.min(420, actionsWidth - 2 * CampusGap.large));
    final bottom = padding.bottom + CampusGap.medium;
    final path = book == null ? widget.initialEntry?.coverPath : book.coverPath;
    final hero = path != null && path.isNotEmpty && !MediaQuery.highContrastOf(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final header = _headerKey.currentContext?.findRenderObject() as RenderBox?;
      final title = _titleKey.currentContext?.findRenderObject() as RenderBox?;
      if (header != null && title != null) {
        _heroExtent.value = top + header.size.height;
        _titleBottom = title.localToGlobal(Offset(0, title.size.height), ancestor: header).dy;
      }
      _checkBackdrop();
    });

    Widget pane({required bool header, required bool chapters}) {
      final avoid = bottom + (chapters ? buttonHeight : 0);
      final canRefresh = book != null && _connected && !_selecting;
      final scroll = CustomScrollView(
        controller: header ? _scroll : _chapterScroll,
        physics: canRefresh ? const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()) : null,
        slivers: [
          if (canRefresh) CampusRefreshControl(onRefresh: () => _refresh(book)),
          if (header)
            SliverToBoxAdapter(
              child: Column(
                children: [
                  // 作者和快捷操作的按压反馈都画在头图之上。
                  Material(type: MaterialType.transparency, child: _header(book, wide: wide)),
                  if (book != null) _description(book),
                ],
              ),
            ),
          if (chapters)
            if (book == null)
              const SliverToBoxAdapter(child: Center(child: CampusLoader(size: 20)))
            else ...[
              SliverToBoxAdapter(child: _chapterTools(book)),
              if (_count > 0)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                  sliver: CampusSliverCard(sliver: _chapters()),
                )
              else
                SliverToBoxAdapter(child: _emptyChapters(book)),
            ],
          SliverToBoxAdapter(child: SizedBox(height: avoid + CampusGap.medium)),
        ],
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          if (header && hero)
            Positioned(
              left: 0, right: 0, top: 0,
              child: ValueListenableBuilder<double>(
                valueListenable: _heroExtent,
                builder: (context, extent, _) => extent == 0
                    ? const SizedBox.shrink()
                    : AnimatedBuilder(
                        animation: _scroll,
                        child: SizedBox(height: extent, child: MangaHeroBackdrop(path: path)),
                        builder: (context, child) => Transform.translate(
                          offset: Offset(0, _scroll.hasClients ? -math.max(0.0, _scroll.offset) : 0),
                          child: child,
                        ),
                      ),
              ),
            ),
          Padding(
            padding: EdgeInsets.only(top: top),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ValueListenableBuilder<bool>(
                  valueListenable: _heroVisible,
                  builder: (context, visible, child) => CampusScrollFade(
                    fogVeil: !header || !hero || !visible,
                    bottom: avoid,
                    child: child!,
                  ),
                  child: scroll,
                ),
              ),
            ),
          ),
          if (book != null && chapters)
            Positioned(
              left: CampusGap.large,
              right: CampusGap.large,
              bottom: bottom,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: CampusToastAnchor(child: _selecting ? _selectionBar(book) : _primaryAction(book, buttonHeight)),
                ),
              ),
            ),
        ],
      );
    }

    return SafeArea(
      top: false,
      bottom: false,
      child: wide
          ? Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: leftWidth + gap + rightLimit),
                child: Row(
                  spacing: gap,
                  children: [
                    SizedBox(width: leftWidth, child: pane(header: true, chapters: false)),
                    Expanded(child: pane(header: false, chapters: true)),
                  ],
                ),
              ),
            )
          : pane(header: true, chapters: true),
    );
  }

  bool get _filtered =>
      _filter.unread != MangaFilter.any || _filter.bookmarked != MangaFilter.any || _book!.excludedScanlators.isNotEmpty;

  Widget _emptyChapters(MangaRecord book) {
    final filtered = _filtered;
    return CampusActivityEmpty(
      title: filtered ? '没有符合条件的章节' : '暂无章节',
      icon: filtered ? CampusIcons.filter : CampusIcons.manga,
      action: filtered
          ? OutlinedButton.icon(
              onPressed: _busy ? null : () => _applyFilter(book,
                  MangaChapterFilter(sort: _filter.sort, descending: _filter.descending), const {}),
              icon: const CampusIcon(CampusIcons.restore),
              label: const Text('清除筛选'),
            )
          : _connected
          ? OutlinedButton.icon(
              onPressed: _busy ? null : () => _refresh(book),
              icon: const CampusIcon(CampusIcons.sync),
              label: const Text('刷新章节'),
            )
          : _returnToLibrary(),
    );
  }

  Widget _returnToLibrary() => OutlinedButton.icon(
    onPressed: () => Navigator.maybePop(context),
    icon: const CampusIcon(CampusIcons.back),
    label: const Text('返回书架'),
  );

  Widget _selectionBar(MangaRecord book) {
    final local = book.data.source.isLocal;
    final marked = _selected.isNotEmpty && _selected.values.every((value) => value.bookmark);
    bool enabled(_BatchAction action) => !_busy && _selected.isNotEmpty && switch (action) {
      _BatchAction.download => _connected && !_selectionUncertain && !_selected.keys.every(_offline.contains),
      _BatchAction.deleteOffline => _canDeleteSelection,
      _ => true,
    };
    return CampusOverlayGlass(
      radius: CampusGap.section,
      floating: true,
      child: CampusBatchBar(
        count: _selected.length,
        actions: [
          for (final action in _BatchAction.values)
            if (!local || (action != _BatchAction.download && action != _BatchAction.deleteOffline))
              CampusBatchButton(
                action: switch (action) {
                  _BatchAction.read => '标记已读',
                  _BatchAction.unread => '标记未读',
                  _BatchAction.bookmark => marked ? '取消书签' : '添加书签',
                  _ => action.label,
                },
                label: action.label,
                compact: switch (action) {
                  _BatchAction.read => '已读',
                  _BatchAction.unread => '未读',
                  _BatchAction.deleteOffline => '删除',
                  _ => null,
                },
                icon: action.icon,
                destructive: action == _BatchAction.deleteOffline,
                busy: _operation == action,
                onTap: enabled(action) ? () => _applySelection(action) : null,
              ),
        ],
      ),
    );
  }

  MangaResume? _resumeTarget(MangaRecord book) {
    // 静默回读尚未完成或失败时，不再开放已从索引移除的续读章节。
    if (book.downloadedOnly && book.remoteInstanceId != null && !_offline.contains(book.resume?.chapterId)) return null;
    return book.resume;
  }

  String _noTarget(MangaRecord book) => book.downloadedOnly ? '暂无可读的离线章节' : '暂无可阅读章节';

  double _primaryHeight(BuildContext context, MangaRecord? book, double width) {
    final theme = Theme.of(context);
    final height = 52.0 + math.max(0.0, campusLineGrowth(context, style: theme.textTheme.bodyLarge));
    if (book == null || _resumeTarget(book) != null || (book.downloadedOnly && _offlineUncertain)) return height;
    // 离线空态在小屏大字号下可折行，列表尾部与渐隐区同量增高。
    final style = theme.filledButtonTheme.style;
    final padding = style?.padding?.resolve({}) ?? EdgeInsets.zero;
    final painter = campusTextPainter(
      context, _noTarget(book),
      style: style?.textStyle?.resolve({}),
      maxWidth: math.max(1, width - padding.horizontal - 20 - CampusGap.small),
    );
    final needed = painter.height.ceilToDouble() + padding.vertical;
    painter.dispose();
    return math.max(height, needed);
  }

  Widget _primaryAction(MangaRecord book, double height) {
    if (book.downloadedOnly && _offlineUncertain) {
      return SizedBox(
        height: height,
        width: double.infinity,
        child: FilledButton.icon(
          style: campusProminent,
          onPressed: _busy ? null : _retryDetail,
          icon: const CampusIcon(CampusIcons.sync),
          label: const Text('刷新离线状态'),
        ),
      );
    }
    final target = _resumeTarget(book);
    final verb = switch (target) {
      null => _noTarget(book),
      MangaResume(restart: true) => '重读',
      MangaResume(started: true) => '继续阅读',
      _ => '开始阅读',
    };
    final number = target?.chapterNumber;
    final name = target?.chapterName;
    final chapter = name?.isNotEmpty == true
        ? name
        : number != null && number.isFinite && number > 0
        ? '第 ${number.toString().replaceFirst(RegExp(r'\.0$'), '')} 章'
        : null;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: FilledButton(
        style: campusProminent,
        onPressed: target == null || _busy ? null : () => _read(target.chapterId, restart: target.restart, resume: true),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: CampusGap.small,
          children: [
            const CampusIcon(CampusIcons.resume, size: 20),
            if (target == null) Flexible(child: BalancedText(verb, textAlign: TextAlign.center)) else Text(verb),
            if (target != null && !target.restart && target.started && chapter != null)
              Flexible(child: Text(chapter, maxLines: 1, overflow: TextOverflow.ellipsis)),
          ],
        ),
      ),
    );
  }

  Future<void> _copyTitle(String title) async {
    try {
      await Clipboard.setData(ClipboardData(text: title));
      if (mounted) showCampusToast(context, '已复制书名');
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '复制书名失败');
    }
  }

  Future<void> _search(String query) async {
    await Navigator.push(context, CampusPageRoute<void>(
      builder: (_) => MangaGlobalSearchPage(
        runtime: widget.runtime, service: widget.service, initialQuery: query, detailBuilder: MangaDetailPage.new,
      ),
    ));
    if (mounted) await _load(silent: true);
  }

  Widget _header(MangaRecord? book, {required bool wide}) {
    // 书架已持有书名与封面，首帧沿用同一布局，完整详情回读前不开放操作。
    final entry = book == null ? widget.initialEntry : null;
    final title = book?.title ?? entry!.title;
    final path = book?.coverPath ?? entry?.coverPath;
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final coverWidth = wide ? 180.0 : 120.0;
    final code = book?.data.status ?? entry!.status;
    final status = code < 0 ? null : MangaStatus.values.elementAtOrNull(code);
    final language = book?.data.language ?? entry?.language;
    final creators = {
      ?book?.data.author ?? entry?.author,
      ?book?.data.artist ?? entry?.artist,
    }..remove('');
    Widget action(String label, IconData icon, VoidCallback onTap, {bool selected = false}) {
      final color = selected ? palette.primary : palette.onSurface;
      final radius = BorderRadius.circular(CampusGap.section - CampusGap.tight);
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          child: Ink(
            decoration: BoxDecoration(color: selected ? palette.selectedFill : null, borderRadius: radius),
            child: InkWell(
              borderRadius: radius,
              onTap: _busy || _selecting ? null : onTap,
              child: Container(
                constraints: const BoxConstraints(minHeight: 64),
                padding: const EdgeInsets.symmetric(vertical: CampusGap.tight),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: CampusGap.tight,
                  children: [
                    CampusIcon(icon, size: 22, color: selected ? palette.primary : palette.accentText),
                    BalancedText(
                      label,
                      textAlign: TextAlign.center,
                      style: text.bodyMedium?.copyWith(color: color, fontWeight: selected ? FontWeight.w600 : null),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final cover = Container(
      width: coverWidth,
      height: coverWidth * 1.5,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(CampusGap.medium),
        boxShadow: [
          if (!MediaQuery.highContrastOf(context))
            BoxShadow(color: palette.onSurface.withValues(alpha: .12), blurRadius: 16, offset: const Offset(0, 6)),
        ],
      ),
      child: MangaCoverTile(
        path: path,
        sealTitle: title,
        semanticLabel: path == null ? null : '查看封面大图',
        onTap: path == null || _busy || _selecting || book == null ? null : () => _coverPreview(book),
      ),
    );
    Widget creatorLink(String creator) => InkWell(
      borderRadius: BorderRadius.circular(CampusGap.small),
      onTap: _busy || _selecting ? null : () => _search(creator),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: kMinInteractiveDimension, minHeight: kMinInteractiveDimension),
        child: Row(mainAxisSize: MainAxisSize.min, spacing: CampusGap.tight, children: [
          CampusIcon(CampusIcons.search, size: 16, color: palette.onSurfaceVariant),
          Flexible(child: BalancedText(creator, style: text.bodyMedium?.copyWith(color: palette.onSurface))),
        ]),
      ),
    );

    final short = MediaQuery.sizeOf(context).height <= 760;
    final details = LayoutBuilder(
      builder: (context, bounds) {
        // 矮屏双作者换行时，优先用两个等宽触区均衡折行，保留章节首行。
        const chrome = 16 + CampusGap.tight;
        final pairWidth = (bounds.maxWidth - CampusGap.small) / 2;
        bool compactPair() {
          if (!short || wide || creators.length != 2 || pairWidth < kMinInteractiveDimension) return false;
          final needed = creators.fold<double>(CampusGap.small, (sum, name) =>
              sum + math.max(kMinInteractiveDimension, chrome + campusTextWidth(context, name, style: text.bodyMedium)));
          if (needed <= bounds.maxWidth) return false;
          return creators.every((name) {
            final painter = campusTextPainter(context, name, style: text.bodyMedium, maxWidth: pairWidth - chrome, maxLines: 2);
            final fits = !painter.didExceedMaxLines;
            painter.dispose();
            return fits;
          });
        }
        final compact = compactPair();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CampusGap.tight,
          children: [
            Semantics(
              key: _titleKey,
              onLongPressHint: '复制书名',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onLongPress: _selecting ? null : () => _copyTitle(title),
                child: Container(
                  constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
                  alignment: AlignmentDirectional.centerStart,
                  child: MangaBookTitle(title, style: text.titleLarge, maxLines: compact ? 2 : 3),
                ),
              ),
            ),
            if (compact)
              Row(spacing: CampusGap.small, children: [for (final creator in creators) Expanded(child: creatorLink(creator))])
            else if (creators.isNotEmpty)
              Wrap(
                spacing: CampusGap.small,
                runSpacing: 0,
                children: [for (final creator in creators) creatorLink(creator)],
              ),
            DotSeparatedText(
              [
                if (status != null && status != MangaStatus.unknown) mangaStatusLabel(status),
                book?.sourceName ?? entry!.sourceName,
                if (language?.isNotEmpty ?? false) mangaLanguageLabel(language!),
              ].join(' · '),
              style: text.bodyMedium,
            ),
          ],
        );
      },
    );
    final gap = short ? CampusGap.tight : CampusGap.medium;
    return Padding(
      key: _headerKey,
      padding: EdgeInsets.fromLTRB(CampusGap.large, gap, CampusGap.large, 0),
      child: Column(
        spacing: gap,
        children: [
          if (wide) ...[cover, details] else Row(spacing: CampusGap.large, children: [cover, Expanded(child: details)]),
          if (book != null)
            CampusSurface(
              padding: const EdgeInsets.all(CampusGap.tight),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: CampusGap.tight,
                  children: [
                    action(book.favorite ? '已入架' : '加入书架', CampusIcons.favorite, () => _favorite(book), selected: book.favorite),
                    action('分类', CampusIcons.tags, () => _changeLibrary(book, categories: true), selected: book.categoryIds.isNotEmpty),
                    action('追踪', CampusIcons.bookmark, () => _track(book), selected: book.tracks.isNotEmpty),
                    action('分享', CampusIcons.share, () => showCampusSheet<void>(
                      context: context,
                      builder: (_) => MangaShareListSheet(service: widget.service, runtime: widget.runtime, mangaId: book.id),
                    )),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  // [人工决策-2026-12-30 21:29:04] D4 简介整块展开，标签随之换行。空笔记仅在顶栏菜单中编辑。
  Widget _description(MangaRecord book) {
    final description = book.data.description?.trim() ?? '';
    final genres = book.data.genre;
    final text = Theme.of(context).textTheme.bodyMedium;
    final palette = CampusPalette.of(context);
    final enabled = !_busy && !_selecting;
    if (description.isEmpty && genres.isEmpty && book.notes.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.large, 0),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final tags = <Widget>[
            for (final genre in genres)
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: bounds.maxWidth),
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: enabled ? () => _search(genre) : null,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: kMinInteractiveDimension, minWidth: kMinInteractiveDimension),
                      alignment: Alignment.center,
                      width: math.min(bounds.maxWidth, campusTextWidth(context, genre, style: text).ceilToDouble() +
                          2 * CampusGap.medium + 16 + CampusGap.tight),
                      child: Ink(
                        decoration: ShapeDecoration(shape: const StadiumBorder(), color: palette.surfaceSelected),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 32),
                          padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
                          child: Row(spacing: CampusGap.tight, children: [
                            CampusIcon(CampusIcons.search, size: 16, color: palette.accentText),
                            Flexible(child: BalancedText(genre, style: text)),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (description.isNotEmpty)
                Material(
                  type: MaterialType.transparency,
                  child: Semantics(
                    button: true,
                    expanded: _expanded,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(CampusGap.small),
                      onTap: enabled ? () => setState(() => _expanded = !_expanded) : null,
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              description,
                              style: text?.copyWith(color: palette.onSurface),
                              maxLines: _expanded ? null : 3,
                              overflow: _expanded ? null : TextOverflow.ellipsis,
                            ),
                          ),
                          SizedBox.square(
                            dimension: kMinInteractiveDimension,
                            child: Center(
                              child: CampusIcon(_expanded ? CampusIcons.collapse : CampusIcons.expand,
                                  size: 20, color: palette.onSurfaceVariant),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (tags.isNotEmpty)
                if (_expanded)
                  Wrap(spacing: CampusGap.small, runSpacing: CampusGap.small, children: tags)
                else
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(spacing: CampusGap.small, children: tags),
                  ),
              if (book.notes.isNotEmpty)
                Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(CampusGap.medium),
                    onTap: enabled ? () => _notes(book) : null,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
                      child: Row(
                        spacing: CampusGap.small,
                        children: [
                          CampusIcon(CampusIcons.edit, size: 18, color: palette.primary),
                          Expanded(child: Text(book.notes, style: text, maxLines: 1, overflow: TextOverflow.ellipsis)),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _chapterTools(MangaRecord book) => Padding(
    padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.tight),
    child: LayoutBuilder(
      builder: (context, bounds) {
        final theme = Theme.of(context);
        final title = '章节 ${book.totalCount}';
        final heading = Semantics(header: true, child: Text(title, style: theme.textTheme.titleMedium));
        final titleWidth = campusTextWidth(context, title, style: theme.textTheme.titleMedium);
        final labelWidth = campusTextWidth(context, '批量选择', style: theme.textButtonTheme.style?.textStyle?.resolve({}));
        final iconsWidth = _connected ? kMinInteractiveDimension : 0.0;
        final inline = titleWidth + iconsWidth + kMinInteractiveDimension <= bounds.maxWidth;
        final actionWidth = iconsWidth + labelWidth + 18 + CampusGap.small + CampusGap.medium * 2;
        final disabled = _busy || _batch || _selecting;
        final select = disabled || _pendingFilter != null || _count == 0 ? null : () => setState(() => _selecting = true);
        const target = BoxConstraints.tightFor(width: kMinInteractiveDimension, height: kMinInteractiveDimension);
        final tools = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if ((inline ? titleWidth : 0) + actionWidth <= bounds.maxWidth)
              Tooltip(
                message: '批量管理章节',
                child: TextButton.icon(
                  onPressed: select,
                  icon: const CampusIcon(CampusIcons.logicgrid, size: 18),
                  label: const Text('批量选择'),
                ),
              )
            else
              IconButton(
                tooltip: '批量管理章节', constraints: target,
                onPressed: select, icon: const CampusIcon(CampusIcons.logicgrid),
              ),
            if (_connected)
              Builder(
                builder: (anchor) => IconButton(
                  tooltip: '下载未读章节', constraints: target,
                  onPressed: disabled || _offlineUncertain || _checkingPublication ? null : () => _downloadUnread(anchor),
                  icon: _batch ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.download),
                ),
              ),
          ],
        );
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
          child: inline || _selecting
              ? Row(children: [Expanded(child: heading), if (!_selecting) tools])
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [heading, Align(alignment: AlignmentDirectional.centerEnd, child: tools)],
                ),
        );
      },
    ),
  );

  MangaChapterRecord? _at(int index) => index < 0 ? null : _pages[index ~/ _pageSize * _pageSize]?.items.elementAtOrNull(index % _pageSize);

  Widget _chapters() {
    if (!_hasNext && _count <= _pageSize) {
      return CampusAnimatedSliverList<MangaChapterRecord>(
        items: _pages[0]!.items,
        keyOf: (chapter) => ValueKey(chapter.id),
        itemBuilder: (context, chapter, index, count) => _chapterRow(chapter, index, count),
      );
    }
    // 还有下一页时，卡片在加载行结束，已加载的最后一章仍是中间行。
    final itemCount = _count + (_hasNext ? 1 : 0);
    return SliverList.builder(
      itemCount: itemCount,
      itemBuilder: (context, index) {
        final chapter = _at(index);
        if (chapter != null) return _chapterRow(chapter, index, itemCount);
        final start = index ~/ _pageSize * _pageSize;
        final failed = _pendingFilter == null && start == _failedPage;
        if (_pendingFilter == null && !failed && _loadingPage == null && !_busy) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _failedPage != start) unawaited(_page(start));
          });
        }
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Center(
            child: failed || _filterReadFailed
                ? OutlinedButton.icon(
                    onPressed: _busy || _mutating ? null : () => _filterReadFailed ? _load(silent: true) : _page(start),
                    icon: const CampusIcon(CampusIcons.sync),
                    label: const Text('重试'),
                  )
                : const CampusLoader(size: 20),
          ),
        );
      },
    );
  }

  Widget _chapterRow(MangaChapterRecord chapter, int index, int count) {
    final selected = _selected.containsKey(chapter.id);
    final offline = _chapterOffline(chapter.id);
    final hasDownload = !_selecting && (_connected || _offline.contains(chapter.id));
    final previous = _at(index - 1);
    final gap = _filtered || _filter.sort != MangaChapterSort.number
        ? 0
        : previous == null
        ? _pages[index]?.gap ?? 0
        : mangaMissingChapters(previous, chapter);
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final title = text.bodyLarge!.copyWith(
      color: chapter.read ? palette.onSurfaceVariant : palette.onSurface,
      fontWeight: chapter.read ? FontWeight.w400 : FontWeight.w600,
    );
    final secondary = text.bodyMedium!;
    final height = 64.0 + math.max(0.0, campusLineGrowth(context, style: title) + campusLineGrowth(context, style: secondary));
    final info = _chapterInfo(chapter, secondary);

    // 下载独占尾槽。多选和本地书仍预留相同宽度，按压和选中则铺满整行。
    final body = Semantics(
      button: true,
      checked: _selecting ? selected : null,
      onLongPressHint: _selecting ? '连续选择章节' : '多选章节',
      label: chapter.read ? '已读' : '未读',
      child: InkWell(
        enableFeedback: false,
        onTap: _busy ? null : _selecting ? () => _toggle(chapter, index) : () => _read(chapter.id),
        // 新筛选首窗提交前旧索引只能用于当前章，不能成为新目录的区间起点。
        onLongPress: _busy || _batch || _pendingFilter != null
            ? null
            : _selecting ? () => _selectRange(chapter, index) : () => _toggle(chapter, index),
        child: Container(
          color: selected ? palette.selectedFill : null,
          constraints: BoxConstraints(minHeight: height),
          padding: EdgeInsets.only(top: CampusGap.small, bottom: CampusGap.small, right: hasDownload ? 0 : CampusGap.small),
          child: Row(
            children: [
              SizedBox(
                width: CampusGap.section,
                child: Center(
                  child: AnimatedOpacity(
                    opacity: chapter.read ? 0 : 1,
                    duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 180),
                    // [人工决策-2026-12-30 21:17:30] D5 详情整书未读时保留强调色圆点，例外于内容行的 unreadMark。
                    child: Container(
                      width: CampusGap.small, height: CampusGap.small,
                      decoration: BoxDecoration(color: palette.accentText, shape: BoxShape.circle),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: CampusGap.tight,
                  children: [
                    Row(
                      spacing: CampusGap.tight,
                      children: [
                        Flexible(child: MangaBookTitle(chapter.name, style: title, maxLines: 2)),
                        if (chapter.bookmark)
                          CampusIcon(CampusIcons.bookmark, size: 14, color: palette.accentText, semanticLabel: '已加书签'),
                      ],
                    ),
                    ?info,
                  ],
                ),
              ),
              if (!hasDownload)
                SizedBox.square(
                  dimension: kMinInteractiveDimension,
                  child: !_selecting ? null : Center(
                    child: Container(
                      width: 22, height: 22,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: selected ? palette.accent : null,
                        border: selected ? null : Border.all(color: palette.onSurfaceVariant, width: 1.5),
                      ),
                      child: selected ? const CampusIcon(CampusIcons.check, size: 16, color: Colors.white) : null,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return CampusCardRow(
      first: index == 0,
      last: index == count - 1,
      child: Column(
        children: [
          if (gap > 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: CampusGap.tight, horizontal: CampusGap.medium),
              child: Text('可能缺少 $gap 话', style: secondary, textAlign: TextAlign.center),
            ),
          _ChapterSwipe(
            key: ValueKey(chapter.id),
            chapter: chapter,
            enabled: !_busy && !_batch && !_selecting,
            onAction: (action) => _chapterAction(chapter, action),
            child: Row(
              children: [
                Expanded(child: body),
                if (hasDownload) ...[
                  Visibility(
                    visible: offline != null,
                    // 单章删除还在等待核对时保留按钮的 State，收尾仍由发起者处理。
                    maintainState: true,
                    child: MangaChapterDownloadButton(
                      key: ValueKey(chapter.id),
                      chapterId: chapter.id,
                      // 删除收尾保留已核对的快照，后到的发布任务不能越过索引替换展示。
                      authoritativeOffline: true,
                      offline: offline == true,
                      enabled: !_busy && offline != null,
                    ),
                  ),
                  if (offline == null)
                    SizedBox.square(
                      dimension: kMinInteractiveDimension,
                      child: Tooltip(
                        message: '离线状态待核对',
                        child: CampusIcon(CampusIcons.warning, size: 20, color: palette.onSurfaceVariant),
                      ),
                    ),
                  const SizedBox(width: CampusGap.small),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget? _chapterInfo(MangaChapterRecord chapter, TextStyle style) {
    final data = chapter.data;
    final when = data.dateUpload > 0 ? data.dateUpload : data.dateFetch;
    final total = chapter.pageCount;
    final group = chapter.scanlatorLabel;
    final detail = [
      if (when > 0 && when < 8640000000000000)
        formatCampusRelative(DateTime.fromMillisecondsSinceEpoch(when, isUtc: true).toIso8601String()).split(' ').first,
      if (data.lastPageRead > 0)
        total != null && total > 0 ? '第${data.lastPageRead + 1}/$total页' : '第${data.lastPageRead + 1}页',
    ].join(' · ');
    if (detail.isEmpty) return group.isEmpty ? null : BalancedText(group, style: style);
    if (group.isEmpty) return DotSeparatedText(detail, style: style);
    return LayoutBuilder(
      builder: (context, bounds) {
        final free = bounds.maxWidth - campusTextWidth(context, '$detail · ', style: style);
        if (free < campusTextWidth(context, '汉汉汉汉汉', style: style)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [DotSeparatedText(detail, style: style), BalancedText(group, style: style)],
          );
        }
        return DotSeparatedText('$detail · $group', style: style);
      },
    );
  }
}

/// 边缘起手不参加手势竞争，把整次触摸留给系统返回。
class _ChapterDrag extends HorizontalDragGestureRecognizer {
  late double left;
  late double right;
  double? _startY;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      event.position.dx > left && event.position.dx < right && super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _startY = event.position.dy;
    super.addAllowedPointer(event);
  }

  // 低帧率下首个移动事件可能同时越过两个轴的阈值。偏纵向时让列表获胜。
  @override
  bool hasSufficientGlobalDistanceToAccept(PointerDeviceKind kind, double? slop) =>
      super.hasSufficientGlobalDistanceToAccept(kind, slop) &&
      (_startY == null || globalDistanceMoved.abs() > (lastPosition.global.dy - _startY!).abs());
}

class _ChapterSwipe extends StatefulWidget {
  const _ChapterSwipe({super.key, required this.chapter, required this.enabled, required this.onAction, required this.child});

  final MangaChapterRecord chapter;
  final bool enabled;
  final ValueChanged<_ChapterAction> onAction;
  final Widget child;

  @override
  State<_ChapterSwipe> createState() => _ChapterSwipeState();
}

class _ChapterSwipeState extends State<_ChapterSwipe> with SingleTickerProviderStateMixin {
  static const _threshold = 56.0;
  static const _travel = 84.0;
  late final _offset = AnimationController(vsync: this, lowerBound: -_travel, upperBound: _travel, value: 0);
  bool _ticked = false;
  double _distance = 0;

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  void _update(DragUpdateDetails details) {
    _distance += details.primaryDelta!;
    _offset.value = _distance.clamp(-_travel, _travel);
    if (!_ticked && _distance.abs() >= _threshold) {
      _ticked = true;
      unawaited(HapticFeedback.selectionClick().catchError((Object error, StackTrace stack) {
        campusLog('[Manga] action=chapterHaptic errorType=${error.runtimeType}\n$stack');
      }));
    }
  }

  void _finish({bool cancelled = false}) {
    if (!mounted || _offset.value == 0) return;
    final dx = _distance;
    if (MediaQuery.disableAnimationsOf(context)) {
      _offset.value = 0;
    } else {
      _offset.animateTo(0, duration: const Duration(milliseconds: 180), curve: campusSpringCurve);
    }
    if (!cancelled && widget.enabled && dx.abs() >= _threshold) {
      widget.onAction(dx > 0 ? _ChapterAction.read : _ChapterAction.bookmark);
    }
  }

  Widget _reveal(double dx) {
    final chapter = widget.chapter;
    final palette = CampusPalette.of(context);
    final ready = dx.abs() >= _threshold;
    final label = dx > 0 ? (chapter.read ? '未读' : '已读') : (chapter.bookmark ? '取消' : '书签');
    final icon = dx < 0 ? CampusIcons.bookmark : chapter.read ? CampusIcons.eyeClosed : CampusIcons.check;
    return Positioned(
      left: dx > 0 ? 0 : null,
      right: dx < 0 ? 0 : null,
      top: 0,
      bottom: 0,
      width: dx.abs(),
      child: ExcludeSemantics(
        child: ColoredBox(
          color: ready ? palette.accent : palette.selectedFill,
          child: ClipRect(
            child: OverflowBox(
              minWidth: _threshold, maxWidth: _travel,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CampusIcon(icon, size: 20, color: ready ? Colors.white : palette.accentText),
                  Flexible(
                    child: Text(
                      label, maxLines: 1,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: ready ? Colors.white : palette.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final edges = MediaQuery.systemGestureInsetsOf(context);
    final width = MediaQuery.sizeOf(context).width;
    return RawGestureDetector(
      excludeFromSemantics: true,
      gestures: {
        if (widget.enabled)
          _ChapterDrag: GestureRecognizerFactoryWithHandlers<_ChapterDrag>(
            _ChapterDrag.new,
            (drag) => drag
              ..left = math.max(28, edges.left)
              ..right = width - math.max(28, edges.right)
              ..dragStartBehavior = DragStartBehavior.down
              ..onStart = (_) {
                _offset.value = 0;
                _distance = 0;
                _ticked = false;
              }
              ..onUpdate = _update
              ..onCancel = (() => _finish(cancelled: true))
              ..onEnd = (_) => _finish(),
          ),
      },
      child: AnimatedBuilder(
        animation: _offset,
        child: widget.child,
        builder: (context, child) {
          final dx = _offset.value;
          return ClipRect(child: Stack(children: [
            Transform.translate(offset: Offset(dx, 0), child: child),
            if (dx != 0) _reveal(dx),
          ]));
        },
      ),
    );
  }
}

class _ChapterPreview extends StatelessWidget {
  const _ChapterPreview({required this.chapter, required this.offline, required this.remote});

  final MangaChapterRecord chapter;
  final bool? offline;
  final bool remote;

  @override
  Widget build(BuildContext context) {
    final data = chapter.data;
    final group = chapter.scanlatorLabel;
    final pages = chapter.pageCount;
    final archive = mangaArchiveExtensions.any(data.url.toLowerCase().endsWith);
    final firstImage = chapter.pageNames.firstOrNull;
    final n = chapter.chapterNumber;
    final number = (data.number?.isNotEmpty ?? false)
        ? data.number
        : n.isFinite && n > 0
        ? n.toString().replaceFirst(RegExp(r'\.0$'), '')
        : null;
    return MangaSheet(
      title: '章节信息',
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        children: [
          Text(chapter.name, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: CampusGap.tight),
          DotSeparatedText(
            [
              if (data.volume?.isNotEmpty ?? false) '第 ${data.volume} 卷',
              if (number != null) '第 $number 话',
              chapter.read ? '已读' : '未读',
              if (chapter.bookmark) '已加书签',
              if (pages != null) '共 $pages 页',
              if (offline == null) '离线状态待核对'
              else if (offline == true) '已离线'
              else if (remote) '未下载'
              else if (chapter.pageNames.isNotEmpty)
                archive ? '本地归档' : '本地图片'
              else if (pages == null) '无本地页清单',
            ].join(' · '),
          ),
          if (group.isNotEmpty) Text('汉化组 $group'),
          // 散图保留简短首图文件名，归档条目和目录路径不出现在预览中。
          if (!remote && !archive && firstImage != null && firstImage.length <= 24 && !firstImage.contains(RegExp(r'[/\\:\x00-\x1f]')))
            Text(firstImage, maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

class _ChapterFilterSheet extends StatefulWidget {
  const _ChapterFilterSheet({required this.book, required this.filter, required this.excluded});

  final MangaRecord book;
  final MangaChapterFilter filter;
  final Set<String> excluded;

  @override
  State<_ChapterFilterSheet> createState() => _ChapterFilterSheetState();
}

class _ChapterFilterSheetState extends State<_ChapterFilterSheet> {
  late MangaChapterSort _sort = widget.filter.sort;
  late bool _descending = widget.filter.descending;
  late MangaFilter _unread = widget.filter.unread;
  late MangaFilter _bookmarked = widget.filter.bookmarked;
  late final _groups = {...widget.book.scanlators, ...widget.excluded}.toList()..sort();
  late final _excluded = widget.excluded.toSet();

  bool _resetRequested = false;

  void _apply() {
    final filter = MangaChapterFilter(sort: _sort, descending: _descending, unread: _unread, bookmarked: _bookmarked);
    final reset = _resetRequested && _sort == MangaChapterSort.number && !_descending &&
        _unread == MangaFilter.any && _bookmarked == MangaFilter.any;
    Navigator.pop(context, (reset ? null : filter, _excluded));
  }

  int _tab = 0;
  static const _sorts = {
    MangaChapterSort.number: '话号',
    MangaChapterSort.sourceOrder: '图源顺序',
    MangaChapterSort.uploadDate: '上传时间',
    MangaChapterSort.fetchDate: '获取时间',
  };

  void _reset() => setState(() {
    _resetRequested = true;
    _sort = MangaChapterSort.number;
    _descending = false;
    _unread = _bookmarked = MangaFilter.any;
    _excluded.clear();
  });

  Widget _filters() => ListView.builder(
    key: const ValueKey('chapter-filters'),
    padding: EdgeInsets.zero,
    shrinkWrap: true,
    itemCount: _groups.length + 1,
    itemBuilder: (context, i) {
      if (i == 0) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MangaFilterRow(
              title: '未读', value: _unread, any: '不限', include: '仅未读', exclude: '仅已读',
              onChanged: (value) => setState(() => _unread = value),
            ),
            MangaFilterRow(
              title: '书签', value: _bookmarked, any: '不限', include: '有书签', exclude: '无书签',
              onChanged: (value) => setState(() => _bookmarked = value),
            ),
            if (_groups.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(CampusGap.small, CampusGap.medium, CampusGap.small, 0),
                child: Text('排除汉化组', style: Theme.of(context).textTheme.titleMedium),
              ),
          ],
        );
      }
      final name = _groups[i - 1];
      return CampusSwitchTile(
        title: Text(name.isEmpty ? '未署名' : name),
        contentPadding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
        value: _excluded.contains(name),
        onChanged: (selected) => setState(() {
          if (selected) {
            _excluded.add(name);
          } else {
            _excluded.remove(name);
          }
        }),
      );
    },
  );

  Widget _sorting() => ListView(
    key: const ValueKey('chapter-sorting'),
    shrinkWrap: true,
    padding: EdgeInsets.zero,
    children: [
      for (final entry in _sorts.entries)
        MangaSortRow(
          title: entry.value,
          selected: _sort == entry.key,
          descending: _descending,
          onTap: () => setState(() {
            if (_sort == entry.key) _descending = !_descending;
            _sort = entry.key;
          }),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) => MangaFilterPanel(
    labels: const ['筛选', '排序'],
    selected: _tab,
    onSelected: (tab) => setState(() => _tab = tab),
    onReset: _reset,
    footer: CampusToastAnchor(
      child: FilledButton.icon(
        style: campusProminent,
        onPressed: _apply,
        icon: const CampusIcon(CampusIcons.check),
        label: const Text('应用'),
      ),
    ),
    child: _tab == 0 ? _filters() : _sorting(),
  );
}

class _MangaCoverPreviewRoute<T> extends RawDialogRoute<T> with CampusOverlayDepthRoute<T> {
  _MangaCoverPreviewRoute({
    required super.pageBuilder,
    required super.barrierDismissible,
    required super.barrierLabel,
    required super.barrierColor,
    required super.transitionDuration,
    required super.transitionBuilder,
  });
}
