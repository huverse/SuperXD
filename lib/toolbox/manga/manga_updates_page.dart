import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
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
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _progress.value = null;
      _result = null;
    });
    try {
      final local = await _sources;
      if (cancel.isCompleted) return;
      if (local > 0) {
        if (mounted) showCampusToast(context, '没有需要检查更新的远端漫画');
        return;
      }
      final result = await service.workspace.updateLibrary(
        cancel: cancel.future,
        onProgress: (value) {
          if (mounted) _progress.value = value;
        },
      );
      if (mounted && widget.active && widget.service == service) _result = result;
    } catch (error, stack) {
      if (mounted && widget.active) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '更新失败'));
      }
    } finally {
      if (mounted) setState(() => _cancel = null);
      service.refresh();
    }
  }

  Future<void> _scan() async {
    if (_scanning) return;
    final service = widget.service;
    setState(() => _scanning = true);
    try {
      final result = await service.scanLocal();
      if (mounted && widget.active) showMangaScanResult(context, result);
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '重扫本地文件失败');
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

  Future<void> _apply(_Action action) async {
    if (_selected.isEmpty || _applying != null) return;
    final download = action == _Action.download;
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
        await service.workspace.enqueueDownloads(ids);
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
        showCampusToast(context, switch (action) {
          _Action.read => '已标记已读',
          _Action.bookmark => '已添加书签',
          _Action.download => '已将 ${ids.length} 章加入下载队列',
        });
      }
    } catch (error, stack) {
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
      label, icon, _applying == null ? () => _apply(action) : null, busy: _applying == action,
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

  void _scope() => showCampusSheet<void>(
    context: context,
    builder: (_) => _UpdateScope(service: widget.service),
  );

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
      return Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.large, CampusGap.small),
        child: CampusSurface(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
          child: Row(
            spacing: CampusGap.small,
            children: [
              CampusIcon(CampusIcons.success, size: 18, color: CampusPalette.of(context).primary),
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
          selecting ? '已选 ${_selected.length} 章' : '更新',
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
                  _visible = _compact(rows);
                }),
                sliverBuilder: (context, rows) {
                  final feed = MangaChapterDownloads(
                    service: widget.service,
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
                          padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.large, 0),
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

  Widget _row(BuildContext context, _UpdateRow row) {
    final entry = row.entry;
    final selecting = _selected.isNotEmpty;
    final selected = _selected.containsKey(entry.chapterId);
    void toggle() => _toggle(entry);
    final activity = MangaActivityRow(
      onLongPress: toggle,
      onTap: selecting ? toggle : null,
      service: widget.service,
      runtime: widget.runtime,
      mangaId: entry.mangaId,
      chapterId: entry.chapterId,
      title: entry.title,
      coverPath: entry.coverPath,
      read: entry.read,
      subtitle: Text(entry.chapterName, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (row.extra > 0)
            Semantics(
              button: true,
              expanded: row.expanded,
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: _visible.isEmpty ? null : () => setState(() {
                  if (row.expanded) {
                    _expanded.remove(entry.chapterId);
                  } else {
                    _expanded.add(entry.chapterId);
                  }
                  _visible = _compact(_loaded);
                }),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: kMinInteractiveDimension,
                    minHeight: kMinInteractiveDimension,
                    maxWidth: (MediaQuery.sizeOf(context).width * .36).clamp(kMinInteractiveDimension, 180),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text(
                          row.expanded ? '收起' : '另有 ${row.extra} 章',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                      CampusIcon(
                        row.expanded ? CampusIcons.collapse : CampusIcons.expand,
                        size: 16,
                        color: CampusPalette.of(context).primary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (selecting)
            ExcludeSemantics(child: Checkbox(value: selected, onChanged: (_) => toggle()))
          else if (!entry.local)
            MangaChapterDownloadButton(chapterId: entry.chapterId, offline: entry.offline),
        ],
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
  const _UpdateScope({required this.service});
  final MangaService service;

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
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.service.workspace.saveUpdatePreferences(settings);
      _current = settings;
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '无法保存更新设置');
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
          if (snapshot.hasError) {
            return CampusLoadError(
              message: '无法读取更新设置',
              onRetry: () => setState(() {
                _data = _load();
              }),
            );
          }
          final data = snapshot.data;
          return data == null ? const CampusLoading(label: '读取中') : _preferences(data);
        },
      ),
    ),
  );
}
