import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/manga_upcoming_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaUpdatesPage extends StatefulWidget {
  const MangaUpdatesPage({
    super.key,
    required this.runtime,
    required this.service,
    this.controller,
    this.active = true,
    this.onBack,
    this.onSelectionChanged,
    this.onBrowse,
    this.incognito = false,
    this.lastCheckedAt = 0,
  });

  final ToolboxRuntime runtime;
  final MangaService service;
  final ScrollController? controller;
  final bool active;
  final VoidCallback? onBack;
  final VoidCallback? onSelectionChanged;
  final VoidCallback? onBrowse;
  final bool incognito;
  final int lastCheckedAt;

  @override
  State<MangaUpdatesPage> createState() => MangaUpdatesPageState();
}

enum _Action { read, bookmark, download }

typedef _UpdateRow = ({MangaUpdateEntry entry, int extra, bool expanded});

class MangaUpdatesPageState extends State<MangaUpdatesPage> {
  final _progress = ValueNotifier<MangaLibraryUpdateProgress?>(null);
  late final AppLifecycleListener _lifecycle;
  Completer<void>? _cancel;
  MangaLibraryUpdateResult? _result;
  final _selected = <int, bool>{}; // 章节 id 对应是否可下载。
  final _expanded = <int>{};
  List<MangaUpdateEntry> _loaded = const [];
  List<_UpdateRow> _visible = const [];
  _Action? _applying;
  bool _scanning = false;
  late int _restoreRevision;
  int _localOnly = 0;
  late Future<int> _sources;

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
    if (!widget.active || oldWidget.service != widget.service) {
      _stop();
      _result = null;
      _selected.clear();
    }
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_refreshSources);
      widget.service.addListener(_refreshSources);
      _expanded.clear();
      _localOnly = 0;
    }
    if (widget.active && (!oldWidget.active || oldWidget.service != widget.service)) _refreshSources();
  }

  void _refreshSources() {
    if (!widget.active) return;
    if (_restoreRevision != widget.service.restoreRevision) {
      _restoreRevision = widget.service.restoreRevision;
      _expanded.clear();
      if (selecting) _changeSelection(_selected.clear);
    }
    final request = _sources = _readSources();
    unawaited(request.then((count) {
      if (mounted && widget.active && request == _sources && count != _localOnly) {
        setState(() => _localOnly = count);
      }
    }));
  }

  Future<int> _readSources() async {
    try {
      final groups = await widget.service.workspace.librarySources();
      return groups.length == 1 && groups.single.sourceId.isLocal ? groups.single.count : 0;
    } catch (error, stack) {
      campusLog('[Manga] action=updateSources errorType=${error.runtimeType}\n$stack');
      return 0;
    }
  }

  void _stop() {
    if (_cancel?.isCompleted == false) _cancel!.complete();
  }

  bool _canShowNotice(MangaService service, int revision) =>
      mounted && widget.active && widget.service == service && mangaCanAct(context, service, revision);

  @override
  void dispose() {
    widget.service.removeListener(_refreshSources);
    _lifecycle.dispose();
    _stop();
    _progress.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    if (!widget.active || _cancel != null || _scanning || _applying != null || _selected.isNotEmpty) return;
    final service = widget.service;
    final revision = service.restoreRevision;
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _progress.value = null;
      _result = null;
    });
    try {
      final local = await _sources;
      if (cancel.isCompleted || !mounted || !_canShowNotice(service, revision)) return;
      if (local > 0) {
        showCampusToast(context, '没有需要检查更新的远端漫画');
        return;
      }
      final result = await service.workspace.updateLibrary(
        cancel: cancel.future,
        onProgress: (value) {
          if (mounted) _progress.value = value;
        },
      );
      if (_canShowNotice(service, revision)) _result = result;
    } catch (error, stack) {
      if (mounted && _canShowNotice(service, revision)) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '更新失败'));
      } else {
        campusLog('[Manga] action=updateLibrary errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _cancel = null);
      service.refresh();
    }
  }

  Future<void> _scan() async {
    if (_scanning || !_canShowNotice(widget.service, _restoreRevision)) return;
    final service = widget.service;
    final revision = service.restoreRevision;
    setState(() => _scanning = true);
    try {
      final result = await service.scanLocal();
      // 提示条会新插入根浮层，锁屏前清理过的旧提示不能保护迟到的扫描结果。
      if (mounted && _canShowNotice(service, revision)) showMangaScanResult(context, result);
    } catch (error, stack) {
      if (mounted && _canShowNotice(service, revision)) {
        showMangaError(context, error, stack, message: '重扫本地文件失败');
      } else {
        campusLog('[Manga] action=scanUpdates errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  bool get selecting => _selected.isNotEmpty;

  void _changeSelection(VoidCallback change) {
    final wasSelecting = selecting;
    setState(change);
    if (wasSelecting != selecting) widget.onSelectionChanged?.call();
  }

  bool closeSelection() {
    if (!selecting) return false;
    if (_applying == null) _changeSelection(_selected.clear);
    return true;
  }

  bool get _canSelect => widget.active && _applying == null && _cancel == null && !_scanning && _visible.isNotEmpty;
  bool get _allSelected => _visible.isNotEmpty && _visible.every((row) => _selected.containsKey(row.entry.chapterId));

  void _selectEntry(MangaUpdateEntry entry, {required bool toggle}) {
    if (toggle && _selected.remove(entry.chapterId) != null) return;
    _selected[entry.chapterId] = !entry.local && !entry.offline;
  }

  void _toggle(MangaUpdateEntry entry) {
    if (!_canSelect) return;
    if (_selected.isEmpty) unawaited(HapticFeedback.selectionClick());
    _changeSelection(() => _selectEntry(entry, toggle: true));
  }

  // 折叠隐藏的章节和其他分页不参与切换，仍保留用户此前的选择。
  void _selectVisible({bool invert = false}) {
    if (!_canSelect || _selected.isEmpty) return;
    final toggle = invert || _allSelected;
    _changeSelection(() {
      for (final row in _visible) {
        _selectEntry(row.entry, toggle: toggle);
      }
    });
  }

  // 首个事件就是有界快照。超时覆盖 first 的退订等待，收到事件时不能提前撤掉时限。
  Future<Set<int>> _queued(MangaService service, Set<int> ids) async => {
    for (final task in await service.watchDownloads().first.timeout(const Duration(seconds: 3)))
      if (task.status != MangaDownloadStatus.cancelled && ids.contains(task.chapterId)) task.chapterId,
  };

  // 回读只证明哪些章节已有任务，不能区分并发提交者。
  Future<Set<int>?> _verifyQueued(MangaService service, Set<int> pending) async {
    try {
      return await _queued(service, pending);
    } catch (error, stack) {
      campusLog('[Manga] action=verifyUpdateDownloads errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  Future<String?> _enqueue(MangaService service, int revision, Set<int> ids) async {
    final queuedBefore = await _queued(service, ids);
    if (!_canShowNotice(service, revision) || _visible.isEmpty) return null;
    // 等待快照时可能刚好回读了列表，只提交仍有资格的章节。
    ids.removeWhere((id) => _selected[id] != true);
    final pending = ids.difference(queuedBefore);
    if (pending.isEmpty) return '没有新增下载任务';
    final workspace = service.workspace;
    Set<int>? added;
    try {
      if (workspace case MangaDownloadReceiptPort queue) {
        await queue.enqueueDownloads(pending, onAdded: (ids) => added = ids);
      } else {
        await workspace.enqueueDownloads(pending);
      }
    } catch (error, stack) {
      // 有回执时整批已经落库或去重。无回执时只剔除已核实的任务，保留失败或未知的选择。
      final committed = added;
      if (committed == null) {
        final queued = await _verifyQueued(service, pending);
        if (!mounted || widget.service != service || service.restoreRevision != revision) rethrow;
        final remaining = queued == null ? pending : pending.difference(queued);
        if (remaining.isNotEmpty) {
          _selected.removeWhere((id, _) => ids.contains(id) && !remaining.contains(id));
          if (queued != null) rethrow;
          campusLog('[Manga] action=enqueueUpdates errorType=${error.runtimeType}\n$stack');
          if (_canShowNotice(service, revision)) showCampusToast(context, '提交结果未知，请查看下载队列');
          return null;
        }
      }
      campusLog('[Manga] action=enqueueUpdates errorType=${error.runtimeType}\n$stack');
      return committed == null || committed.isEmpty
          ? '所选章节已有任务，请查看下载队列'
          : '新增 ${committed.length} 章，调度异常请查看下载队列';
    }
    final committed = added;
    if (committed == null) return '已提交，新增数量请查看下载队列';
    if (committed.isEmpty) return '没有新增下载任务';
    final queued = await _verifyQueued(service, committed);
    if (queued == null || !queued.containsAll(committed)) return '已提交，新增数量请查看下载队列';
    return '已将 ${committed.length} 章加入下载队列';
  }

  Future<void> _apply(_Action action) async {
    if (_selected.isEmpty || !_canSelect || !_canShowNotice(widget.service, _restoreRevision)) return;
    final download = action == _Action.download;
    String? downloadNotice;
    final ids = {for (final e in _selected.entries) if (!download || e.value) e.key};
    if (ids.isEmpty) return;
    setState(() => _applying = action);
    final service = widget.service;
    final revision = service.restoreRevision;
    // 最后一批落库后还可能等待续读卡发布，收尾前保留选择态以消费返回。
    final applied = <int>{};
    var succeeded = false;
    try {
      if (download) {
        downloadNotice = await _enqueue(service, revision, ids);
        if (downloadNotice == null) return;
        if (!mounted || widget.service != service || service.restoreRevision != revision) return;
        // 列表回读可能晚于入队，不能用旧离线标记清掉未提交项。新快照到达时再同步下载资格。
        if (_selected.keys.any((id) => !ids.contains(id))) {
          _changeSelection(() => _selected.removeWhere((id, _) => ids.contains(id)));
          if (_canShowNotice(service, revision)) showCampusToast(context, downloadNotice);
          return;
        }
      } else {
        await service.workspace.setChapters(
          ids,
          read: action == _Action.read ? true : null,
          bookmark: action == _Action.bookmark ? true : null,
          onApplied: applied.addAll,
        );
      }
      if (!mounted || widget.service != service || service.restoreRevision != revision) return;
      succeeded = true;
      if (widget.active) {
        if (!_canShowNotice(service, revision)) return;
        showCampusToast(context, switch (action) {
          _Action.read => '已标记已读',
          _Action.bookmark => '已添加书签',
          _Action.download => downloadNotice!,
        });
      }
    } catch (error, stack) {
      if (!_canShowNotice(service, revision)) {
        campusLog('[Manga] action=applyUpdates errorType=${error.runtimeType}\n$stack');
        return;
      }
      if (mounted && widget.service == service && service.restoreRevision == revision) {
        final message = switch (applied.length) {
          0 => mangaRemoteError(error, '操作失败，请重试'),
          final count when count == ids.length => '已更新 $count 章，后续处理失败',
          final count => '已更新 $count 章，其余章节可重试',
        };
        showMangaError(context, error, stack, message: message);
      }
    } finally {
      if (mounted) {
        _changeSelection(() {
          _applying = null;
          if (widget.service != service || service.restoreRevision != revision) return;
          if (succeeded) {
            _selected.clear();
          } else {
            for (final id in applied) {
              _selected.remove(id);
            }
          }
        });
      }
      if (applied.isNotEmpty) service.refresh();
    }
  }

  Widget _selectionBar() {
    Widget button(_Action action, String label, IconData icon) => mangaAction(
      label, icon, _canSelect ? () => _apply(action) : null, busy: _applying == action,
    );
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: CampusGap.small,
      runSpacing: CampusGap.tight,
      children: [
        button(_Action.read, '标已读', CampusIcons.success),
        button(_Action.bookmark, '书签', CampusIcons.bookmark),
        if (_selected.containsValue(true)) button(_Action.download, '下载', CampusIcons.download),
      ],
    );
  }

  void _calendar() => Navigator.push(
    context,
    CampusPageRoute<void>(
      builder: (_) => MangaUpcomingPage(service: widget.service, runtime: widget.runtime),
    ),
  );

  void _scope() {
    final service = widget.service;
    final revision = service.restoreRevision;
    if (!_canShowNotice(service, revision)) return;
    showCampusSheet<void>(
      context: context,
      builder: (_) => _UpdateScope(
        service: service,
        canAct: (sheet) => mounted && widget.active && widget.service == service && mangaCanAct(sheet, service, revision),
      ),
    );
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
    final checked = widget.lastCheckedAt;
    if (_localOnly > 0) {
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
              _scanning ? null : _scan,
              primary: true,
              busy: _scanning,
            ),
            if (widget.onBrowse != null) mangaAction('浏览图源', CampusIcons.compass, widget.onBrowse),
          ],
        ),
      );
    }
    final checkedText = checked == 0
        ? '下拉或点检查更新，获取书架新章节'
        : '上次检查 ${formatCampusRelative(DateTime.fromMillisecondsSinceEpoch(checked, isUtc: true).toIso8601String())}';
    return mangaActivityEmpty(
      context,
      CampusIcons.reminder,
      '最近没有更新',
      subtitle: checkedText,
      action: Wrap(
        alignment: WrapAlignment.center,
        spacing: CampusGap.small,
        runSpacing: CampusGap.small,
        children: [
          mangaAction('检查更新', CampusIcons.sync, _cancel == null && !_scanning ? _run : null, primary: true),
          mangaAction('预计日历', CampusIcons.today, _calendar),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cancel = _cancel;
    return PopScope(
      canPop: !selecting,
      child: Scaffold(
        appBar: mangaAppBar(
          context,
          selecting ? mangaSelectionTitle(context, _selected.length, '章') : '更新',
          closing: selecting,
          onBack: widget.onBack ?? (selecting ? closeSelection : () => Navigator.maybePop(context)),
          incognito: widget.incognito,
          actions: selecting ? mangaSelectionActions(
            allSelected: _allSelected,
            enabled: _canSelect,
            onToggleAll: _selectVisible,
            onInvert: () => _selectVisible(invert: true),
          ) : [
            ValueListenableBuilder(
              valueListenable: _progress,
              builder: (_, progress, _) => CampusGlassCircleButton(
                label: cancel == null ? '检查更新' : '停止',
                size: 44,
                busy: cancel != null || _scanning,
                progress: cancel != null && progress != null && progress.total > 0 ? progress.completed / progress.total : null,
                onPressed: _scanning ? null : cancel == null ? _run : cancel.isCompleted ? null : () => setState(_stop),
                icon: CampusIcon(cancel == null ? CampusIcons.sync : CampusIcons.stop, size: cancel == null ? null : 16),
              ),
            ),
            CampusGlassCircleButton(
              label: '预计日历',
              size: 44,
              onPressed: _calendar,
              icon: const CampusIcon(CampusIcons.today),
            ),
            CampusGlassCircleButton(
              label: '更新范围',
              size: 44,
              onPressed: cancel == null ? _scope : null,
              icon: const CampusIcon(CampusIcons.filter),
            ),
          ],
        ),
        body: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: MangaPagedList<MangaUpdateEntry>(
                service: widget.service,
                controller: widget.controller,
                active: widget.active,
                searching: false,
                hint: '',
                header: selecting ? _selectionBar() : _status(),
                refreshControl: selecting ? null : CampusRefreshControl(onRefresh: _run),
                load: (_, offset, limit) => widget.service.workspace.recentUpdates(offset: offset, limit: limit),
                onItemsChanged: (rows) => setState(() {
                  _loaded = rows;
                  // 回读覆盖本窗内所有选中项（含折叠组），不丢弃其他分页的选择。
                  for (final entry in rows) {
                    if (_selected.containsKey(entry.chapterId)) _selectEntry(entry, toggle: false);
                  }
                  // 替换等待时旧组仍在屏上，保留展开位置，只清空顶栏可选范围。
                  _visible = rows.isEmpty ? const [] : _compact(rows);
                }),
                sliverBuilder: (context, rows) {
                  final feed = MangaChapterDownloads(
                    service: widget.service,
                    active: widget.active,
                    child: mangaActivityDays(
                      // 切换分页时列表暂时保留旧行，等新一组到齐再允许批量操作。
                      _visible.isEmpty ? _compact(rows) : _visible,
                      instant: (row) => row.entry.fetchedAt,
                      id: (row) => row.entry.chapterId,
                      builder: _row,
                    ),
                  );
                  if (_cancel != null || _result != null || widget.lastCheckedAt == 0) return feed;
                  return SliverMainAxisGroup(
                    slivers: [
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large + CampusGap.medium),
                          child: Text(
                            '上次检查 ${formatCampusRelative(DateTime.fromMillisecondsSinceEpoch(widget.lastCheckedAt, isUtc: true).toIso8601String())}',
                            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
                          ),
                        ),
                      ),
                      feed,
                    ],
                  );
                },
                emptyBuilder: (context, _) => _empty(context),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // 只合并连续的同书同日章节。展开后仍保留懒构建，长目录不会一次实例化所有下载按钮。
  List<_UpdateRow> _compact(List<MangaUpdateEntry> entries) {
    final result = <_UpdateRow>[];
    final current = <int>{};
    DateTime day(MangaUpdateEntry row) => campusInstant(
      DateTime.fromMillisecondsSinceEpoch(row.fetchedAt, isUtc: true),
    );
    for (var i = 0; i < entries.length;) {
      final entry = entries[i];
      var end = i + 1;
      final date = day(entry);
      while (end < entries.length &&
          entries[end].mangaId == entry.mangaId &&
          DateUtils.isSameDay(date, day(entries[end]))) {
        end++;
      }
      if (end > i + 1) current.add(entry.chapterId);
      final expanded = _expanded.contains(entry.chapterId);
      result.add((entry: entry, extra: end - i - 1, expanded: expanded));
      if (expanded) {
        for (var j = i + 1; j < end; j++) {
          result.add((entry: entries[j], extra: 0, expanded: false));
        }
      }
      i = end;
    }
    _expanded.retainAll(current);
    return result;
  }

  void _toggleGroup(_UpdateRow row) {
    if (_visible.isEmpty) return;
    setState(() {
      if (row.expanded) {
        _expanded.remove(row.entry.chapterId);
      } else {
        _expanded.add(row.entry.chapterId);
      }
      _visible = _compact(_loaded);
    });
  }

  Widget _row(BuildContext context, _UpdateRow row) {
    final service = widget.service;
    final entry = row.entry;
    final selecting = _selected.isNotEmpty;
    final selected = _selected.containsKey(entry.chapterId);
    void toggle() => _toggle(entry);
    // 依据实际字号给章节名与操作留位。组操作在窄屏移到下一行，文字仍可换行。
    final controls = <Widget>[];
    var actionsWidth = selecting || !entry.local ? kMinInteractiveDimension : 0.0;
    if (row.extra > 0) {
      final label = row.expanded ? '收起' : '另有 ${row.extra} 章';
      final style = Theme.of(context).textTheme.bodyMedium;
      const iconSize = 16.0;
      const padding = CampusGap.small;
      const gap = CampusGap.tight;
      final natural = campusTextWidth(context, label, style: style).ceilToDouble() + padding * 2 + gap + iconSize;
      final width = natural.clamp(kMinInteractiveDimension, 220.0 - actionsWidth);
      controls.add(SizedBox(
        width: width,
        child: Semantics(
          expanded: row.expanded,
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: padding, vertical: CampusGap.tight),
              visualDensity: VisualDensity.standard,
              textStyle: style,
            ),
            onPressed: _visible.isEmpty ? null : () => _toggleGroup(row),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: gap,
              children: [
                Flexible(child: Text(label, textAlign: TextAlign.center)),
                CampusIcon(row.expanded ? CampusIcons.collapse : CampusIcons.expand, size: iconSize),
              ],
            ),
          ),
        ),
      ));
      actionsWidth += width;
    }
    if (selecting) {
      controls.add(SizedBox.square(
        dimension: kMinInteractiveDimension,
        child: ExcludeSemantics(child: Checkbox(value: selected, onChanged: _canSelect ? (_) => toggle() : null)),
      ));
    } else if (!entry.local) {
      controls.add(MangaChapterDownloadButton(
        chapterId: entry.chapterId,
        offline: entry.offline,
        enabled: widget.active && _visible.isNotEmpty,
      ));
    }
    final activity = MangaActivityRow(
      onLongPress: toggle,
      onTap: selecting ? toggle : null,
      canRead: () => mounted && widget.active && widget.service == service && _selected.isEmpty && _visible.isNotEmpty,
      service: service,
      local: entry.local,
      runtime: widget.runtime,
      mangaId: entry.mangaId,
      chapterId: entry.chapterId,
      title: entry.title,
      coverPath: entry.coverPath,
      read: entry.read,
      subtitle: Text(entry.chapterName),
      actionsWidth: actionsWidth,
      trailing: controls.isEmpty ? null : Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: CampusGap.tight,
        children: controls,
      ),
    );
    return Semantics(
      checked: selecting ? selected : null,
      child: ColoredBox(
        color: selected ? CampusPalette.of(context).selectedFill : Colors.transparent,
        child: activity,
      ),
    );
  }
}

typedef _ScopeData = ({MangaUpdatePreferences settings, List<MangaCategory> categories});

class _UpdateScope extends StatefulWidget {
  const _UpdateScope({required this.service, required this.canAct});
  final MangaService service;
  final bool Function(BuildContext) canAct;

  @override
  State<_UpdateScope> createState() => _UpdateScopeState();
}

class _UpdateScopeState extends State<_UpdateScope> {
  late Future<_ScopeData> _data = _load();
  MangaUpdatePreferences? _current;
  bool _saving = false;

  Future<_ScopeData> _load() => readMangaData(() async {
    final workspace = widget.service.workspace;
    return (settings: await workspace.updatePreferences(), categories: await workspace.categories());
  });

  Future<void> _save(MangaUpdatePreferences settings) async {
    if (_saving || !widget.canAct(context)) return;
    setState(() => _saving = true);
    try {
      await widget.service.workspace.saveUpdatePreferences(settings);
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

  Widget _switch(String label, bool value, MangaUpdatePreferences Function(bool) change) =>
      CampusSwitchTile(contentPadding: EdgeInsets.zero, title: Text(label), value: value, onChanged: (v) => _save(change(v)));

  Widget _preferences(_ScopeData data) {
    final settings = _current ?? data.settings;
    final excluded = settings.excludedCategoryIds;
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
              _switch('智能更新', settings.smartUpdate, (v) => settings.copyWith(smartUpdate: v)),
              _switch('跳过已完结', settings.skipCompleted, (v) => settings.copyWith(skipCompleted: v)),
              _switch('跳过未读', settings.skipUnread, (v) => settings.copyWith(skipUnread: v)),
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
                        selected: excluded.contains(category.id),
                        onSelected: (value) => _save(settings.copyWith(
                          excludedCategoryIds: value ? {...excluded, category.id} : ({...excluded}..remove(category.id)),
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
    child: MangaSheet(
      title: '更新范围',
      child: FutureBuilder<_ScopeData>(
        future: _data,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) return const CampusLoading(label: '读取中');
          if (snapshot.hasError) {
            return CampusLoadError(
              message: '无法读取更新设置',
              onRetry: () => setState(() {
                _data = _load();
              }),
            );
          }
          return _preferences(snapshot.data!);
        },
      ),
    ),
  );
}
