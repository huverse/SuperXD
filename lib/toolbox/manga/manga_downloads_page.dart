import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

String mangaDownloadLabel(MangaDownloadStatus status) => switch (status) {
  MangaDownloadStatus.queued => '排队中',
  MangaDownloadStatus.resolving => '解析中',
  MangaDownloadStatus.downloading => '下载中',
  MangaDownloadStatus.verifying => '校验中',
  MangaDownloadStatus.archiving => '打包中',
  MangaDownloadStatus.published => '已离线',
  MangaDownloadStatus.paused => '已暂停',
  MangaDownloadStatus.authRequired => '需登录',
  MangaDownloadStatus.failed => '失败',
  MangaDownloadStatus.cancelled => '已取消',
};

class MangaDownloadsPage extends StatefulWidget {
  const MangaDownloadsPage({super.key, required this.service, required this.runtime, this.onLibrary});

  final MangaService service;
  final ToolboxRuntime runtime;
  final VoidCallback? onLibrary;

  @override
  State<MangaDownloadsPage> createState() => _MangaDownloadsPageState();
}

enum _TaskAction { detail, top, up, down, bottom, bookTop, bookBottom, retry, cancel, cancelBook, delete }
enum _QueueAction { settings, cleanup, pause, resume, retry, clear }

enum _Issue {
  verify('需验证', CampusIcons.shieldAlert, '进行验证'),
  login('需登录', CampusIcons.login, '更新登录'),
  limited('限流', CampusIcons.history, '重试'),
  space('空间不足', CampusIcons.boxes, '调高配额'),
  storage('目录失效', CampusIcons.folder, '检查目录'),
  failed('失败', CampusIcons.warning, '重试');

  const _Issue(this.label, this.icon, this.action);
  final String label;
  final IconData icon;
  final String action;

  static _Issue? of(MangaDownloadTask task) {
    if (!task.needsAttention) return null;
    return switch (task.failureReason) {
      MangaDownloadFailureReason.challengeRequired => verify,
      MangaDownloadFailureReason.unauthorized => login,
      MangaDownloadFailureReason.rateLimited => limited,
      MangaDownloadFailureReason.noSpace => space,
      MangaDownloadFailureReason.externalStorageUnavailable ||
      MangaDownloadFailureReason.conflict ||
      MangaDownloadFailureReason.writeUnknown => storage,
      _ => failed,
    };
  }
}

class _MangaDownloadsPageState extends State<MangaDownloadsPage> {
  late MangaService _loadedService;
  late int _loadedRestore;
  int _generation = 0;
  int _loadSeq = 0;
  StreamSubscription<List<MangaDownloadTask>>? _watch;
  List<MangaDownloadTask>? _tasks;
  // [人工决策-2026-12-31 22:31:56] 仅折叠本次进入时已结束的任务，之后新完成的留在原位。
  Set<int>? _initialFinished;
  bool _expanded = false;
  ({MangaDownloadTask task, int index, int lock})? _dragging;
  MangaDownloadQuotaUsage? _usage;
  bool _failed = false;
  _QueueAction? _operation;
  bool get _changingQueue => _operation != null;
  final _busy = <int>{};
  final _checking = <int>{};
  bool _readingQuota = false;
  bool _quotaChanged = false;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_checkRestore);
    SemanticsBinding.instance.addSemanticsEnabledListener(_semanticsChanged);
    _bind(initial: true);
  }

  @override
  void didUpdateWidget(MangaDownloadsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_checkRestore);
      widget.service.addListener(_checkRestore);
    }
    _checkRestore(initial: true);
  }

  void _semanticsChanged() {
    if (mounted) setState(() {});
  }

  void _checkRestore({bool initial = false}) {
    if (_loadedService != widget.service || _loadedRestore != widget.service.restoreRevision) _bind(initial: initial);
  }

  void _bind({bool initial = false}) {
    // 恢复书库后可能复用章节 id。即使切回同一服务，旧菜单和在途操作也不能接管新队列。
    _generation++;
    _loadedService = widget.service;
    _loadedRestore = _loadedService.restoreRevision;
    _busy.clear();
    _checking.clear();
    _operation = null;
    _dragging = null;
    _expanded = false;
    _initialFinished = null;
    _load(notify: !initial);
  }

  @override
  void dispose() {
    widget.service.removeListener(_checkRestore);
    SemanticsBinding.instance.removeSemanticsEnabledListener(_semanticsChanged);
    unawaited(_watch?.cancel().catchError(_logError));
    super.dispose();
  }

  bool _current(MangaService service, int restore) =>
      mounted && widget.service == service && service.restoreRevision == restore;

  bool _ownsQueue(int generation) => generation == _generation && _current(_loadedService, _loadedRestore);

  bool _hasTasks(int generation) => _tasks != null && !_failed && _ownsQueue(generation);

  bool _canAct(int generation, [int? lock]) =>
      _hasTasks(generation) && mangaCanAct(context, _loadedService, _loadedRestore, lockRevision: lock);

  MangaDownloadTask? _latest(int chapterId) => _tasks?.where((task) => task.chapterId == chapterId).firstOrNull;

  bool _currentLoad(int seq) => seq == _loadSeq && _current(_loadedService, _loadedRestore);

  void _logError(Object error, StackTrace stack) {
    campusLog('[Manga] action=downloads errorType=${error.runtimeType}\n$stack');
  }

  void _loadError(int seq, Object error, StackTrace stack) {
    _logError(error, stack);
    if (_currentLoad(seq)) setState(() => _failed = true);
  }

  void _notice(int generation, String message) {
    if (_canAct(generation)) {
      showCampusToast(context, message);
    }
  }

  void _operationError(int generation, Object error, StackTrace stack, String fallback) {
    _logError(error, stack);
    _notice(generation, mangaRemoteError(error, fallback));
  }

  void _load({bool notify = true}) {
    // 读取失败后重试只替换订阅和快照，保留当前工作区仍在执行的操作。
    final seq = ++_loadSeq;
    final service = _loadedService;
    final previous = _watch;
    _watch = null;
    void clear() {
      _tasks = null;
      _usage = null;
      _readingQuota = false;
      _quotaChanged = false;
      _failed = false;
    }
    if (notify) {
      setState(clear);
    } else {
      clear();
    }
    unawaited(previous?.cancel().catchError(_logError));
    try {
      _watch = service.watchDownloads().listen((tasks) {
        if (!_currentLoad(seq)) return;
        // 首个空快照也冻结。已取消章节重新入队后不再属于初始分区。
        final finished = {for (final task in tasks) if (task.isFinished) task.chapterId};
        setState(() {
          if (_initialFinished == null) {
            _initialFinished = finished;
          } else {
            _initialFinished!.retainAll(finished);
          }
          _tasks = tasks;
        });
        unawaited(_refreshQuota(seq));
      }, onError: (Object error, StackTrace stack) => _loadError(seq, error, stack));
    } catch (error, stack) {
      _loadError(seq, error, stack);
    }
  }

  Future<void> _refreshQuota(int seq) async {
    if (_readingQuota) {
      _quotaChanged = true;
      return;
    }
    _readingQuota = true;
    try {
      do {
        _quotaChanged = false;
        final usage = await _loadedService.workspace.downloadQuota();
        if (!_currentLoad(seq)) return;
        setState(() => _usage = usage);
      } while (_quotaChanged);
    } catch (error, stack) {
      _loadError(seq, error, stack);
    } finally {
      if (_currentLoad(seq)) _readingQuota = false;
    }
  }

  Future<void> _open(int generation, Widget page) async {
    if (!_canAct(generation)) return;
    await Navigator.push<void>(context, CampusPageRoute<void>(builder: (_) => page));
    if (_hasTasks(generation)) await _refreshQuota(_loadSeq);
  }

  Future<void> _settings(int generation, {bool quota = false, bool storage = false}) => _open(
    generation,
    storage
        ? MangaStorageSettingsPage(runtime: widget.runtime, service: _loadedService, focusLocation: true)
        : MangaDownloadSettingsPage(runtime: widget.runtime, service: _loadedService, focusQuota: quota),
  );

  Future<void> _clean(int generation) {
    final service = _loadedService;
    return _open(generation, _OfflineBooksPage(
      service: service,
      // 清理页可跨锁停留，每次删除再捕获操作发起时的授权。
      current: () => _ownsQueue(generation),
    ));
  }

  Future<void> _menu(BuildContext anchor, int generation) async {
    if (!_canAct(generation)) return;
    final lock = _loadedService.lockRevision;
    final tasks = _tasks!;
    final action = await showCampusMenu<_QueueAction>(
      anchor,
      items: [
        const CampusMenuItem(value: _QueueAction.settings, label: '下载设置', icon: CampusIcons.settings),
        const CampusMenuItem(value: _QueueAction.cleanup, label: '清理离线', icon: CampusIcons.folder),
        if (tasks.any((t) => t.running))
          const CampusMenuItem(value: _QueueAction.pause, label: '全部暂停', icon: CampusIcons.pause),
        if (tasks.any((t) => t.status == MangaDownloadStatus.paused))
          const CampusMenuItem(value: _QueueAction.resume, label: '继续队列', icon: CampusIcons.resume),
        if (tasks.any((t) => t.isFinished))
          const CampusMenuItem(value: _QueueAction.clear, label: '清空已结束', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (action != null && _canAct(generation, lock)) await _queueAction(generation, action);
  }

  Future<void> _queueAction(int generation, _QueueAction action) async {
    if (!_canAct(generation) || _changingQueue || _busy.isNotEmpty) return;
    final service = _loadedService;
    if (action == _QueueAction.settings) return _settings(generation);
    if (action == _QueueAction.cleanup) return _clean(generation);
    if (action == _QueueAction.clear) {
      final lock = service.lockRevision;
      final ok = await showCampusConfirm(
        context,
        title: '清空已结束的下载记录？',
        message: '清除已离线和已取消的记录，保留离线文件。',
        action: '清空',
        destructive: true,
      );
      if (!ok || !_canAct(generation, lock)) return;
    }
    setState(() => _operation = action);
    try {
      final workspace = service.workspace;
      switch (action) {
        case _QueueAction.clear:
          await workspace.clearFinishedDownloads();
          _notice(generation, '已清空结束的记录');
        case _QueueAction.retry:
          await workspace.retryFailedDownloads();
        case _QueueAction.pause:
          await workspace.pauseAllDownloads();
        case _QueueAction.resume:
          await workspace.resumeAllDownloads();
        case _QueueAction.cleanup || _QueueAction.settings:
          break;
      }
    } catch (error, stack) {
      _operationError(generation, error, stack, '队列操作失败，请重试');
    } finally {
      if (_ownsQueue(generation)) setState(() => _operation = null);
    }
  }

  Future<void> _run(int generation, int id, Future<void> Function(MangaWorkspacePort workspace) action) async {
    if (!_canAct(generation) || _changingQueue || _busy.contains(id)) return;
    setState(() => _busy.add(id));
    try {
      await action(_loadedService.workspace);
    } catch (error, stack) {
      _operationError(generation, error, stack, '操作失败，请重试');
    } finally {
      if (_ownsQueue(generation)) setState(() => _busy.remove(id));
    }
  }

  Future<void> _retry(int generation, MangaDownloadTask task) async {
    final id = task.chapterId;
    final service = _loadedService;
    final extension = service.extensionRevision;
    var lock = service.lockRevision;
    bool current() => _canAct(generation, lock) && extension == service.extensionRevision &&
        task.sameTargetAs(_latest(id));
    // 核对图源时等待层会延后显示。一个任务只允许挂起一次确认。
    if (!current() || _changingQueue || _busy.contains(id) || !_checking.add(id)) return;
    try {
      final confirmed = await confirmMangaDownloadRetry(
        context, service: service, serviceOf: () => widget.service, runtime: widget.runtime,
        task: task, current: current,
        onUnlocked: () => lock = service.lockRevision,
        onBusy: (value) {
          if (_ownsQueue(generation)) setState(() => value ? _busy.add(id) : _busy.remove(id));
        },
      );
      if (!confirmed || !current()) return;
      await _run(generation, id, (w) => w.retryDownload(id, expected: task));
    } catch (error, stack) {
      _logError(error, stack);
      if (current()) _notice(generation, mangaRemoteError(error, '无法重试下载'));
    } finally {
      if (_ownsQueue(generation)) _checking.remove(id);
    }
  }

  Future<void> _reorder(int generation, int id, {int delta = 0, bool? bookToTop}) async {
    if (!_canAct(generation)) return;
    final tasks = _tasks!;
    final task = _latest(id);
    if (task == null || task.isFinished) return;
    final order = bookToTop == null
        ? moveMangaDownloadOrder(tasks, id, delta)
        : groupMangaDownloadOrder(tasks, task.mangaId, toTop: bookToTop);
    if (identical(order, tasks)) return;
    await _run(generation, id, (workspace) async {
      // 松手时就把行留在目标位置，失败时只回滚尚未被队列新快照取代的顺序。
      setState(() => _tasks = order);
      try {
        if (bookToTop == null) {
          await workspace.moveDownload(id, delta);
        } else {
          await workspace.moveMangaDownloads(task.mangaId, toTop: bookToTop);
        }
      } catch (_) {
        if (_ownsQueue(generation) && identical(_tasks, order)) setState(() => _tasks = tasks);
        rethrow;
      }
    });
  }

  void _drop(int generation, List<MangaDownloadTask> visible, int from, int to, int lock) {
    final drag = _dragging;
    _dragging = null;
    if (!_canAct(generation, drag?.lock ?? lock) || from == to || from < 0 || to < 0 ||
        from >= visible.length || to >= visible.length) {
      return;
    }
    final task = visible[from];
    if (!task.sameUnfinishedAs(_latest(task.chapterId)) || drag != null && !drag.task.sameUnfinishedAs(task)) return;
    // 系统读屏动作直接调用 onReorderItem，没有指针起拖事件。
    if (drag == null) {
      unawaited(_reorder(generation, task.chapterId, delta: to - from));
      return;
    }
    // 拖动期间的发布也会留在可见列表。只计实际越过的未结束任务数。
    final step = to > from ? 1 : -1;
    var delta = 0;
    for (var index = from + step; index != to + step; index += step) {
      if (!visible[index].isFinished) delta += step;
    }
    if (delta != 0) unawaited(_reorder(generation, task.chapterId, delta: delta));
  }

  Future<void> _actions(BuildContext anchor, int generation, MangaDownloadTask task) async {
    final id = task.chapterId;
    final book = task.mangaId;
    final service = _loadedService;
    final restore = _loadedRestore;
    final lock = service.lockRevision;
    bool current({bool unfinished = false}) => _canAct(generation, lock) &&
        (unfinished ? task.sameUnfinishedAs(_latest(id)) : task.sameTargetAs(_latest(id)));
    // 按书操作锁定书和图源。等待确认时发起章刚好发布，其他未结束章节仍须受理。
    int? activeChapter() {
      if (!_canAct(generation, lock)) return null;
      return _tasks!.where((t) => !t.isFinished && t.mangaId == book && t.instanceId == task.instanceId)
          .firstOrNull?.chapterId;
    }
    if (!current()) return;
    final active = _tasks!.where((t) => !t.isFinished).toList();
    final index = active.indexWhere((t) => t.chapterId == id);
    final accessible = MediaQuery.accessibleNavigationOf(context);
    final issue = _Issue.of(task);
    final action = await showCampusMenu<_TaskAction>(
      anchor,
      items: [
        const CampusMenuItem(value: _TaskAction.detail, label: '查看漫画', icon: CampusIcons.manga),
        if (task.status == MangaDownloadStatus.published)
          const CampusMenuItem(value: _TaskAction.delete, label: '删除离线', icon: CampusIcons.delete, destructive: true),
        if (!task.isFinished) ...[
          if (issue == _Issue.space || issue == _Issue.storage)
            const CampusMenuItem(value: _TaskAction.retry, label: '重试下载', icon: CampusIcons.sync),
          if (index > 0) ...[
            const CampusMenuItem(value: _TaskAction.top, label: '置顶', icon: CampusIcons.collapse),
            if (accessible) const CampusMenuItem(value: _TaskAction.up, label: '上移', icon: CampusIcons.arrowUp),
          ],
          if (index + 1 < active.length) ...[
            if (accessible) const CampusMenuItem(value: _TaskAction.down, label: '下移', icon: CampusIcons.arrowDown),
            const CampusMenuItem(value: _TaskAction.bottom, label: '置底', icon: CampusIcons.expand),
          ],
          if (active.skipWhile((t) => t.mangaId == book).any((t) => t.mangaId == book))
            const CampusMenuItem(value: _TaskAction.bookTop, label: '本书置顶', icon: CampusIcons.arrowUp),
          if (active.reversed.skipWhile((t) => t.mangaId == book).any((t) => t.mangaId == book))
            const CampusMenuItem(value: _TaskAction.bookBottom, label: '本书置底', icon: CampusIcons.arrowDown),
          const CampusMenuItem(value: _TaskAction.cancel, label: '取消下载', icon: CampusIcons.close, destructive: true),
          const CampusMenuItem(value: _TaskAction.cancelBook, label: '取消本书全部', icon: CampusIcons.delete, destructive: true),
        ],
      ],
    );
    if (action == null || !mounted) return;
    final byBook = action == _TaskAction.bookTop || action == _TaskAction.bookBottom || action == _TaskAction.cancelBook;
    final unfinished = switch (action) {
      _TaskAction.cancel || _TaskAction.top || _TaskAction.bottom || _TaskAction.up || _TaskAction.down => true,
      _ => false,
    };
    final targetId = byBook ? activeChapter() : current(unfinished: unfinished) ? id : null;
    if (targetId == null) return;
    switch (action) {
      case _TaskAction.detail:
        await _open(generation, MangaDetailPage(runtime: widget.runtime, service: service, mangaId: book));
      case _TaskAction.retry:
        await _retry(generation, task);
      case _TaskAction.top || _TaskAction.bottom:
        final end = MangaDownloadPreferences.maxTasks;
        await _reorder(generation, id, delta: action == _TaskAction.top ? -end : end);
      case _TaskAction.up || _TaskAction.down:
        await _reorder(generation, id, delta: action == _TaskAction.up ? -1 : 1);
      case _TaskAction.bookTop || _TaskAction.bookBottom:
        await _reorder(generation, targetId, bookToTop: action == _TaskAction.bookTop);
      case _TaskAction.cancelBook:
        final ok = await showCampusConfirm(
          context,
          title: '取消本书全部下载？',
          message: '取消「${task.title}」未结束的下载并移除临时页，保留已离线章节。',
          action: '取消下载',
          destructive: true,
        );
        final activeId = activeChapter();
        if (ok && activeId != null) await _run(generation, activeId, (w) => w.cancelMangaDownloads(book));
      case _TaskAction.cancel || _TaskAction.delete:
        final published = action == _TaskAction.delete;
        final ok = await confirmMangaRemoveDownload(context, published: published);
        if (!ok || !current(unfinished: !published)) return;
        await _run(generation, id, (workspace) async {
          if (published) {
            service.beginOfflineDelete();
            try {
              await workspace.deleteOfflineChapter(id);
            } finally {
              await service.endOfflineDelete(
                shouldRefresh: () => service.restoreRevision == restore && generation == _generation,
              );
            }
          } else {
            await workspace.cancelDownload(id);
          }
        });
    }
  }

  Widget _progress(double value, {bool warning = false}) {
    final palette = CampusPalette.of(context);
    return LinearProgressIndicator(
      value: value.clamp(0, 1),
      minHeight: CampusGap.tight,
      borderRadius: BorderRadius.circular(CampusGap.tight),
      color: warning ? palette.attentionText : palette.accentText,
      // 轨道先与实色卡底合成，避免半透明卡片下的壁纸改变对比度。
      backgroundColor: Color.alphaBlend(palette.outlineSubtle.withValues(alpha: .4), palette.surface),
      stopIndicatorRadius: 0,
      trackGap: 0,
    );
  }

  Widget _quota(List<MangaDownloadTask> tasks, MangaDownloadQuotaUsage usage) {
    final generation = _generation;
    final bytes = usage.usedBytes + usage.stagingBytes;
    final warning = bytes * 10 >= usage.quotaBytes * 9;
    final pause = tasks.where((t) => t.running).length;
    final resume = tasks.where((t) => t.status == MangaDownloadStatus.paused).length;
    final attention = tasks.where((t) => t.needsAttention).length;
    final retry = tasks.where((t) => t.canBatchRetry).length;
    final space = tasks.any((t) => _Issue.of(t) == _Issue.space);
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final summaryStyle = text.bodyMedium!.copyWith(
      color: attention > 0 ? palette.attentionText : palette.onSurfaceVariant,
    );
    final label = switch (attention) {
      > 0 => '$attention章需要处理',
      _ when pause > 0 => '$pause章下载中',
      _ when resume > 0 => '$resume章已暂停',
      _ => '${tasks.length}章已结束',
    };
    final blocked = _busy.isNotEmpty || _changingQueue;
    final toggle = pause > 0 ? _QueueAction.pause : _QueueAction.resume;
    Widget control(String label, IconData icon, VoidCallback tap, {_QueueAction? action}) => FilledButton.icon(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
        textStyle: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
      ),
      onPressed: blocked ? null : tap,
      icon: action != null && _operation == action ? const CampusLoader(size: 18) : CampusIcon(icon, size: 18),
      label: Text(label),
    );
    Widget pauseButton() => control(
      pause > 0 ? '全部暂停' : '继续队列', pause > 0 ? CampusIcons.pause : CampusIcons.resume,
      () => _queueAction(generation, toggle), action: toggle,
    );
    final quota = mangaByteSize(usage.quotaBytes);
    return LayoutBuilder(builder: (context, box) {
      // 控件按最长文案与实际字号分栏。预警和失败提示替换同一组槽位，不推移任务。
      final width = box.maxWidth - 2 * CampusGap.large;
      final actionWidth = campusTextWidth(context, '调高配额', style: text.bodyMedium) + 48;
      final narrow = width < actionWidth * 2 + CampusGap.small;
      final budget = campusTextWidth(context, '已用 999.9 MiB / $quota', style: text.titleMedium);
      final titleHeight = campusTextHeight(context, '已用', style: text.titleMedium) * (budget > width ? 2 : 1);
      final buttonHeight = math.max(kMinInteractiveDimension, campusTextHeight(context, '调高配额', style: text.bodyMedium) + 12);
      final countWidth = campusTextWidth(context, '1000章需要处理', style: summaryStyle);
      final stacked = box.maxWidth - actionWidth - CampusGap.small < countWidth;
      final summaryHeight = math.max(buttonHeight, campusTextHeight(context, '章', style: summaryStyle) * 2);
      Widget pair(Widget first, Widget? second, bool stack) => stack
          ? Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [first, ?second],
            )
          : Row(
              spacing: CampusGap.small,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [Flexible(child: first), ?second],
            );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CampusSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: titleHeight,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: BalancedText(
                      '已用 ${mangaByteSize(bytes)} / $quota',
                      style: text.titleMedium?.copyWith(color: warning ? palette.attentionText : palette.onSurface),
                    ),
                  ),
                ),
                const SizedBox(height: CampusGap.small),
                _progress(bytes / usage.quotaBytes, warning: warning),
                if (warning || space || tasks.isNotEmpty) ...[
                  const SizedBox(height: CampusGap.small),
                  SizedBox(
                    height: buttonHeight * (narrow ? 2 : 1),
                    child: warning || space
                        ? pair(
                            control('调高配额', CampusIcons.boxes, () => _settings(generation, quota: true)),
                            control('清理离线', CampusIcons.folder, () => _clean(generation)),
                            narrow,
                          )
                        : pair(
                            Text('共 ${tasks.length} 章', style: text.bodyMedium),
                            retry > 0 && pause + resume > 0
                                ? pauseButton()
                                : control('下载设置', CampusIcons.settings, () => _settings(generation)),
                            narrow,
                          ),
                  ),
                ],
              ],
            ),
          ),
          if (tasks.isNotEmpty)
            SizedBox(
              height: summaryHeight + (stacked ? buttonHeight : 0) + CampusGap.small,
              child: pair(
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: summaryStyle),
                    if (retry > 0 && retry != attention) Text('$retry章可批量重试', style: text.bodyMedium),
                  ],
                ),
                retry > 0
                    ? control('全部重试', CampusIcons.sync, () => _queueAction(generation, _QueueAction.retry), action: _QueueAction.retry)
                    : pause + resume > 0 ? pauseButton() : null,
                stacked,
              ),
            )
          else
            const SizedBox(height: CampusGap.large),
        ],
      );
    });
  }

  Widget _button(int generation, MangaDownloadTask task, _Issue? issue) {
    final id = task.chapterId;
    Widget action(String label, IconData icon, VoidCallback run) => IconButton(
      tooltip: label, constraints: mangaIconTarget, onPressed: _changingQueue ? null : run,
      icon: CampusIcon(icon), color: CampusPalette.of(context).primary,
    );
    if (_busy.contains(id)) return const Center(child: CampusLoader(size: 20));
    if (issue != null) {
      final icon = issue == _Issue.limited || issue == _Issue.failed ? CampusIcons.sync : issue.icon;
      return action(issue.action, icon, () {
        if (!_canAct(generation) || !task.sameTargetAs(_latest(id))) return;
        switch (issue) {
          case _Issue.space:
            unawaited(_settings(generation, quota: true));
          case _Issue.storage:
            unawaited(_settings(generation, storage: true));
          default:
            unawaited(_retry(generation, task));
        }
      });
    }
    return switch (task.status) {
      MangaDownloadStatus.queued ||
      MangaDownloadStatus.resolving ||
      MangaDownloadStatus.downloading => action('暂停', CampusIcons.pause, () => _run(generation, id, (w) => w.pauseDownload(id))),
      MangaDownloadStatus.paused => action('继续', CampusIcons.resume, () => _run(generation, id, (w) => w.resumeDownload(id))),
      MangaDownloadStatus.published => action('打开', CampusIcons.course, () {
        if (!task.sameTargetAs(_latest(id))) return;
        unawaited(_open(generation, MangaReaderPage(runtime: widget.runtime, service: _loadedService, chapterId: id)));
      }),
      _ => const SizedBox.shrink(),
    };
  }

  Widget _title(String title, TextStyle? style) => LayoutBuilder(builder: (context, box) {
    // 两行内能完整展示时均衡分行。长标题保持原有列宽，到第二行末尾才省略。
    if (campusTextWidth(context, title, style: style) > box.maxWidth) {
      final probe = campusTextPainter(context, title, style: style, maxLines: 2, maxWidth: box.maxWidth);
      final fits = !probe.didExceedMaxLines;
      probe.dispose();
      if (fits) return BalancedText(title, style: style, expandWhenWrapped: true);
    }
    return Text(title, style: style, maxLines: 2, overflow: TextOverflow.ellipsis);
  });

  Widget _task(int generation, MangaDownloadTask task, int index, bool draggable) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final busy = _busy.contains(task.chapterId);
    final total = task.totalPages;
    final count = task.completedPages;
    final issue = _Issue.of(task);
    final (tone, icon) = switch (issue) {
      _Issue.verify || _Issue.login || _Issue.limited => (palette.attentionText, issue!.icon),
      _Issue.space || _Issue.storage || _Issue.failed => (palette.danger, issue!.icon),
      null => (palette.onSurfaceVariant, switch (task.status) {
        MangaDownloadStatus.published => CampusIcons.success,
        MangaDownloadStatus.paused => CampusIcons.pause,
        MangaDownloadStatus.cancelled => CampusIcons.close,
        _ => CampusIcons.download,
      }),
    };
    final label = switch (task.failureReason) {
      MangaDownloadFailureReason.conflict => '目录冲突',
      MangaDownloadFailureReason.writeUnknown => '待核对',
      _ => issue?.label ?? mangaDownloadLabel(task.status),
    };
    final pill = EndpointStatusPill(label, tone: tone, icon: icon);
    final action = SizedBox.square(dimension: kMinInteractiveDimension, child: _button(generation, task, issue));
    final pages = total == 0 ? null : Text(
      total == 1 ? '$count/$total 页' : '$count / $total 页',
      style: text.bodyMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
    );
    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth;
      final scaled = MediaQuery.textScalerOf(context).scale(CampusFontSize.secondary);
      final separateAction = width < 320 && scaled > CampusFontSize.secondary;
      final large = scaled > CampusFontSize.secondary * 1.4 && width < 400;
      final statusHeight = campusTextHeight(context, '空间不足', style: text.bodyMedium) + CampusGap.small;
      final wrapPages = width - 72 < campusTextWidth(context, '空间不足', style: text.bodyMedium)
          + 38 + campusTextWidth(context, '1024 / 1024 页', style: text.bodyMedium);
      final hasProgress = total > 0 && (task.running || task.status == MangaDownloadStatus.paused);
      final showBelow = separateAction && issue != null;
      final lineHeight = math.max(separateAction ? kMinInteractiveDimension : 0.0, statusHeight);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight, vertical: CampusGap.small),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                SizedBox.square(
                  dimension: kMinInteractiveDimension,
                  child: !draggable ? null : ReorderableDragStartListener(
                    index: index,
                    enabled: !_changingQueue && _busy.isEmpty,
                    child: Semantics(
                      label: '按住拖动排序',
                      child: ColoredBox(
                        color: Colors.transparent,
                        child: Center(child: CampusIcon(CampusIcons.dragHandle, size: 20, color: palette.onSurfaceVariant)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: CampusGap.small),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _title(task.title, text.titleMedium),
                      Text(task.chapterName, style: text.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
                SizedBox.square(dimension: kMinInteractiveDimension, child: showBelow ? null : action),
                SizedBox.square(
                  dimension: kMinInteractiveDimension,
                  child: Builder(
                    builder: (anchor) => IconButton(
                      tooltip: '任务操作',
                      onPressed: busy || _changingQueue ? null : () => _actions(anchor, generation, task),
                      icon: const CampusIcon(CampusIcons.manage),
                    ),
                  ),
                ),
              ],
            ),
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: large ? CampusGap.medium : kMinInteractiveDimension + CampusGap.small,
                end: CampusGap.medium,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: lineHeight,
                    child: Row(
                      spacing: CampusGap.small,
                      children: [
                        pill,
                        if (!wrapPages && pages != null) Expanded(child: pages),
                        if (showBelow) ...[const Spacer(), action],
                      ],
                    ),
                  ),
                  if (wrapPages) SizedBox(
                    height: campusTextHeight(context, '页', style: text.bodyMedium),
                    child: pages,
                  ),
                  const SizedBox(height: CampusGap.tight),
                  SizedBox(
                    height: CampusGap.tight,
                    child: hasProgress ? _progress(count / total) : null,
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _list(List<MangaDownloadTask> tasks, {required bool reorderable}) {
    final generation = _generation;
    final lock = _loadedService.lockRevision;
    final movable = <int, int>{};
    for (final task in tasks) {
      if (!task.isFinished) movable[task.chapterId] = movable.length;
    }
    // SDK 会给每一行添加移动动作。混有常驻终态时，读屏列表只给未结束章提供相邻动作。
    final accessible = MediaQuery.accessibleNavigationOf(context) || SemanticsBinding.instance.semanticsEnabled;
    final mixed = reorderable && movable.length != tasks.length && accessible;
    final drag = reorderable && !mixed && movable.length > 1;
    Widget row(BuildContext context, int index) {
      final task = tasks[index];
      final card = CampusCardRow(
        key: ValueKey(task.chapterId),
        first: index == 0,
        last: index + 1 == tasks.length,
        child: Column(
          children: [
            if (index > 0) Divider(indent: CampusGap.large, height: 1, color: CampusPalette.of(context).outlineSubtle),
            _task(generation, task, index, !task.isFinished && drag),
          ],
        ),
      );
      if (!mixed || task.isFinished) return card;
      final position = movable[task.chapterId]!;
      final labels = WidgetsLocalizations.of(context);
      VoidCallback move(int delta) => () {
        if (_canAct(generation, lock) && task.sameUnfinishedAs(_latest(task.chapterId))) {
          unawaited(_reorder(generation, task.chapterId, delta: delta));
        }
      };
      return Semantics(
        container: true,
        customSemanticsActions: {
          if (position > 0) ...{
            CustomSemanticsAction(label: labels.reorderItemToStart): move(-movable.length),
            CustomSemanticsAction(label: labels.reorderItemUp): move(-1),
          },
          if (position + 1 < movable.length) ...{
            CustomSemanticsAction(label: labels.reorderItemDown): move(1),
            CustomSemanticsAction(label: labels.reorderItemToEnd): move(movable.length),
          },
        },
        child: card,
      );
    }
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      sliver: CampusSliverCard(
        sliver: drag
            ? SliverReorderableList(
                key: ValueKey('downloads-$generation'),
                itemCount: tasks.length,
                onReorderStart: (from) => _dragging = (task: tasks[from], index: from, lock: _loadedService.lockRevision),
                onReorderEnd: (slot) {
                  // 原位松手时 SDK 不会再发 onReorderItem，不能把下一次读屏操作误判为拖动。
                  final from = _dragging?.index;
                  if (from != null && (slot == from || slot == from + 1)) _dragging = null;
                },
                onReorderItem: (from, to) => _drop(generation, tasks, from, to, lock),
                proxyDecorator: (child, _, _) => Material(
                  color: CampusPalette.of(context).surface,
                  borderRadius: BorderRadius.circular(CampusGap.section),
                  clipBehavior: Clip.antiAlias,
                  child: child,
                ),
                itemBuilder: row,
              )
            : SliverList.builder(itemCount: tasks.length, itemBuilder: row),
      ),
    );
  }

  Widget _body() {
    if (_failed) return CampusLoadError(message: '加载下载队列失败', onRetry: _load);
    final generation = _generation;
    final tasks = _tasks;
    final usage = _usage;
    if (tasks == null || usage == null) return const CampusLoading(label: '加载下载队列');
    final finished = <MangaDownloadTask>[];
    final visible = <MangaDownloadTask>[];
    for (final task in tasks) {
      (_initialFinished!.contains(task.chapterId) ? finished : visible).add(task);
    }
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.large, 0),
          sliver: SliverToBoxAdapter(child: _quota(tasks, usage)),
        ),
        if (tasks.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
              child: mangaActivityEmpty(
                context,
                CampusIcons.download,
                '暂无下载任务',
                action: FilledButton.icon(
                  onPressed: () {
                    if (!_canAct(generation)) return;
                    final onLibrary = widget.onLibrary;
                    Navigator.pop(context);
                    onLibrary?.call();
                  },
                  icon: const CampusIcon(CampusIcons.library),
                  label: const Text('去书架'),
                ),
              ),
            ),
          ),
        if (visible.isNotEmpty) _list(visible, reorderable: true),
        if (finished.isNotEmpty) ...[
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
            sliver: SliverToBoxAdapter(
              child: Semantics(
                button: true,
                expanded: _expanded,
                child: InkWell(
                  onTap: () => setState(() => _expanded = !_expanded),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      const Expanded(child: MangaDateHeader('已结束')),
                      Padding(
                        padding: const EdgeInsets.only(bottom: CampusGap.small),
                        child: Text('${finished.length} 章'),
                      ),
                      SizedBox.square(
                        dimension: kMinInteractiveDimension,
                        child: Center(child: CampusIcon(_expanded ? CampusIcons.collapse : CampusIcons.expand)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_expanded) _list(finished, reorderable: false),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: CampusGap.large)),
        const CampusScrollTail(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('下载队列'),
      leading: IconButton(tooltip: '返回', icon: const CampusIcon(CampusIcons.back), onPressed: () => Navigator.pop(context)),
      actions: [
        Builder(
          builder: (anchor) {
            final generation = _generation;
            return CampusGlassCircleButton(
              size: kMinInteractiveDimension,
              label: '下载操作',
              busy: _operation == _QueueAction.clear,
              icon: const CampusIcon(CampusIcons.manage),
              onPressed: _changingQueue || _busy.isNotEmpty || !_hasTasks(generation) ? null : () => _menu(anchor, generation),
            );
          },
        ),
        const SizedBox(width: CampusGap.small),
      ],
    ),
    body: CampusScrollFade(
      child: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListenableBuilder(listenable: widget.service.lockChanges, builder: (_, _) => _body()),
          ),
        ),
      ),
    ),
  );
}

typedef _OfflineBook = ({int mangaId, String title, int chapters});

class _OfflineBooksPage extends StatefulWidget {
  const _OfflineBooksPage({required this.service, required this.current});

  final MangaService service;
  final bool Function() current;

  @override
  State<_OfflineBooksPage> createState() => _OfflineBooksState();
}

class _OfflineBooksState extends State<_OfflineBooksPage> {
  int? _deleting;

  Future<MangaPagedCursorPage<_OfflineBook>> _page(Object? after, int limit) async {
    if (!widget.current()) return const MangaPagedCursorPage(items: [], hasMore: false);
    final rows = await widget.service.workspace.offlineBooks(afterMangaId: after as int? ?? 0, limit: limit + 1);
    if (!mounted || !widget.current()) return const MangaPagedCursorPage(items: [], hasMore: false);
    final more = rows.length > limit;
    return MangaPagedCursorPage(
      items: more ? rows.sublist(0, limit) : rows,
      hasMore: more,
      nextCursor: more ? rows[limit - 1].mangaId : null,
    );
  }

  Future<void> _delete(BuildContext row, _OfflineBook book) async {
    final service = widget.service;
    final restore = service.restoreRevision;
    final lock = service.lockRevision;
    bool current() => mounted && widget.current() && mangaCanAct(context, service, restore, lockRevision: lock);
    if (_deleting != null || !current()) return;
    final validRow = mangaListGuard(row);
    final confirmed = await confirmMangaDeleteOfflineBook(context, title: book.title, chapters: book.chapters);
    if (!confirmed || _deleting != null || !current() || !validRow()) return;
    final workspace = service.workspace;
    final id = book.mangaId;
    setState(() => _deleting = id);
    service.beginOfflineDelete();
    var notice = '已删除离线副本';
    try {
      final targets = await workspace.offlineChapterIds(id);
      if (!current() || !validRow()) return;
      if (targets.isEmpty) {
        notice = '这本漫画已无离线副本';
      } else {
        try {
          await workspace.deleteOfflineManga(id);
        } catch (error, stack) {
          campusLog('[Manga] action=deleteOfflineBook errorType=${error.runtimeType}\n$stack');
          if (!current()) return;
          // 外部目录失效可能只删去部分章节，私有文件也可能在索引提交后才清理失败。
          final after = await workspace.offlineChapterIds(id);
          final removed = targets.difference(after).length;
          notice = removed == 0
              ? mangaRemoteError(error, '删除离线副本失败，请重试')
              : removed == targets.length
              ? '离线记录已移除，文件清理可能未完成'
              : '已移除 $removed 章离线记录，其余章节请核对后重试';
        }
      }
    } catch (error, stack) {
      campusLog('[Manga] action=checkOfflineBook errorType=${error.runtimeType}\n$stack');
      notice = '暂时无法核对离线记录，请重新查看';
    } finally {
      // 刷新由 MangaPagedList 消费一次，清空队列终态后也能更新。
      await service.endOfflineDelete(shouldRefresh: () => service.restoreRevision == restore);
      if (mounted) setState(() => _deleting = null);
    }
    if (mounted && current()) showCampusToast(context, notice);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('清理离线'),
      leading: IconButton(tooltip: '返回', icon: const CampusIcon(CampusIcons.back), onPressed: () => Navigator.pop(context)),
    ),
    body: SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: MangaPagedList<_OfflineBook>(
            service: widget.service,
            searching: false,
            hint: '',
            showSearchField: false,
            appendPaused: _deleting != null,
            canChangeWindow: () => _deleting == null,
            idOf: (book) => book.mangaId,
            load: (_, _, limit) async => (await _page(null, limit)).items,
            loadCursor: _page,
            emptyBuilder: (context, _) => mangaActivityEmpty(
              context, CampusIcons.download, widget.current() ? '暂无离线漫画' : '书库已变化，请重新打开',
              action: FilledButton.icon(
                onPressed: () => Navigator.pop(context),
                icon: const CampusIcon(CampusIcons.back),
                label: const Text('返回队列'),
              ),
            ),
            sliverBuilder: (context, items) => SliverPadding(
              padding: const EdgeInsets.all(CampusGap.large),
              sliver: CampusSettingGroup.sliver(
                itemCount: items.length,
                itemBuilder: (row, index) {
                  final book = items[index];
                  return CampusSettingRow(
                    key: ValueKey(book.mangaId),
                    icon: CampusIcons.manga,
                    title: book.title,
                    status: '${book.chapters} 章',
                    trailing: SizedBox.square(
                      dimension: kMinInteractiveDimension,
                      child: _deleting == book.mangaId
                          ? const Center(child: CampusLoader(size: 20))
                          : IconButton(
                              tooltip: '删除全书离线',
                              icon: const CampusIcon(CampusIcons.delete),
                              color: CampusPalette.of(context).danger,
                              onPressed: _deleting == null ? () => _delete(row, book) : null,
                            ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
