import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_query.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_category_picker.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_library_settings.dart';
import 'package:superxd/toolbox/manga/manga_library_tiles.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaLibraryView extends StatefulWidget {
  const MangaLibraryView({
    super.key,
    required this.service,
    required this.runtime,
    required this.controller,
    required this.active,
    required this.searching,
    required this.onBack,
    required this.onSearch,
    required this.onImport,
    required this.onBrowse,
    required this.onMore,
    required this.incognito,
    required this.overview,
    required this.batch,
  });

  final MangaService service;
  final ToolboxRuntime runtime;
  final ScrollController controller;
  final bool active;
  final bool searching;
  final VoidCallback onBack;
  final VoidCallback onSearch;
  final VoidCallback onImport;
  final VoidCallback onBrowse;
  final VoidCallback onMore;
  final bool incognito;
  final MangaModuleOverview overview;
  final MangaLibraryBatch batch;

  @override
  State<MangaLibraryView> createState() => _MangaLibraryViewState();
}

enum _Action { scan, random, select, layout }

class _MangaLibraryViewState extends State<MangaLibraryView> {
  MangaLibraryPreferences? _preferences;
  MangaModuleSettings _moduleSettings = const MangaModuleSettings();
  List<MangaCategory> _categories = const [];
  List<MangaLibraryEntry> _visibleItems = const [];
  int? _category;
  int? _resuming;
  String _query = '';
  bool _favorite = true;
  int _revision = 0;
  int _restoreRevision = 0;
  late int _filterRevision = widget.service.libraryFilterRevision;
  bool _failed = false;
  bool _busy = false;
  final _progress = ValueNotifier<double>(0);
  Completer<void>? _cancel;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_refresh);
    _refresh();
  }

  @override
  void didUpdateWidget(MangaLibraryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) _stop();
  }

  void _stop() {
    if (_cancel?.isCompleted == false) _cancel!.complete();
  }

  @override
  void dispose() {
    _stop();
    _progress.dispose();
    widget.service.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    final service = widget.service;
    if (_filterRevision != service.libraryFilterRevision) {
      // 重置包含临时选择的「未收藏」、分类及搜索词，不重建其他分支。
      _filterRevision = service.libraryFilterRevision;
      _favorite = true;
      _query = '';
      _category = null;
    }
    if (_restoreRevision != service.restoreRevision) {
      _stop();
      _restoreRevision = service.restoreRevision;
      widget.batch.close();
      _category = null;
    }
    unawaited(_readSettings());
  }

  Future<void> _readSettings() async {
    final revision = ++_revision;
    final workspace = widget.service.workspace;
    final before = (_preferences, _moduleSettings);
    try {
      final (preferences, categories, settings) = await (
        workspace.preferences(), workspace.categories(), workspace.moduleSettings(),
      ).wait;
      if (!mounted || revision != _revision) return;
      setState(() {
        _failed = false;
        // 刷新期间若弹层刚保存了新值，旧的查询结果不得覆盖它。
        if (_preferences == before.$1) _preferences = preferences;
        _categories = categories;
        if (_moduleSettings == before.$2) _moduleSettings = settings;
        if (!_tabs.any((c) => c.id == _category)) _category = null;
      });
    } catch (error, stack) {
      campusLog('[Manga] action=librarySettings errorType=${error.runtimeType}\n$stack');
      if (mounted && revision == _revision) setState(() => _failed = true);
    }
  }

  Future<bool> _save(MangaLibraryPreferences updated, bool favorite) async {
    if (_busy || !mounted) return false;
    setState(() => _busy = true);
    try {
      if (updated != _preferences) await widget.service.workspace.savePreferences(updated);
      if (!mounted) return false;
      setState(() {
        if (_favorite != favorite) _category = null;
        _preferences = updated;
        _favorite = favorite;
      });
      return true;
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '书架设置未保存');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _saveModuleSettings(MangaModuleSettings settings) async {
    if (_busy || !mounted) return false;
    setState(() => _busy = true);
    try {
      await widget.service.workspace.saveModuleSettings(settings);
      if (!mounted) return false;
      setState(() => _moduleSettings = settings);
      return true;
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '书架显示设置未保存');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _settings() {
    FocusScope.of(context).unfocus();
    showCampusSheet<void>(
      context: context,
      builder: (_) => MangaLibrarySettings(
        initial: _preferences!,
        favorite: _favorite,
        onChanged: _save,
        moduleSettings: _moduleSettings,
        onModuleSettingsChanged: _saveModuleSettings,
      ),
    );
  }

  Future<void> _menu(BuildContext anchor) async {
    FocusScope.of(context).unfocus();
    final action = await showCampusMenu<_Action>(
      anchor,
      items: const [
        CampusMenuItem(value: _Action.scan, icon: CampusIcons.sync, label: '刷新书架'),
        CampusMenuItem(value: _Action.random, icon: CampusIcons.shuffle, label: '随机来一本'),
        CampusMenuItem(value: _Action.select, icon: CampusIcons.logicgrid, label: '批量选择'),
        CampusMenuItem(value: _Action.layout, icon: CampusIcons.nonogram, label: '封面布局'),
      ],
    );
    if (!mounted || !anchor.mounted || _busy || action == null) return;
    switch (action) {
      case _Action.scan:
        await _refreshShelf();
      case _Action.random:
        await _randomBook();
      case _Action.select:
        _select();
      case _Action.layout:
        final mode = await showCampusMenu<MangaViewMode>(
          anchor,
          selected: _preferences!.view,
          items: mangaLibraryLayouts,
        );
        if (!mounted || mode == null || mode == _preferences?.view) return;
        await _save(_preferences!.copyWith(view: mode), _favorite);
    }
  }

  Future<void> _randomBook() async {
    setState(() => _busy = true);
    final revision = widget.service.restoreRevision;
    final preferences = _preferences!;
    final category = _category;
    final query = _query;
    try {
      // 复用书架随机排序和筛选条件，只取一本，不改变书架排序或滚动位置。
      final books = await widget.service.workspace.library(
        preferences: preferences.copyWith(sort: MangaSort.random, randomSeed: Random().nextInt(1 << 31)),
        categoryId: category,
        favorite: _favorite,
        downloadedOnly: preferences.downloadedOnly,
        query: query,
        limit: 1,
      );
      if (!mounted || !_canNavigate(revision) || category != _category || query != _query) return;
      if (books.isEmpty) {
        showCampusToast(context, '当前书架没有可选漫画');
      } else {
        _open(books.first);
      }
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '随机选书失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _canNavigate(int revision) =>
      widget.active && !widget.batch.active && revision == widget.service.restoreRevision &&
      ModalRoute.isCurrentOf(context) == true;

  Future<void> _resume(MangaLibraryEntry entry) async {
    if (_resuming != null || _busy || widget.batch.active) return;
    setState(() => _resuming = entry.id);
    final service = widget.service;
    final revision = service.restoreRevision;
    try {
      final book = await service.workspace.manga(entry.id);
      if (!mounted || !_canNavigate(revision)) return;
      final resume = book?.resume;
      if (resume == null) {
        showCampusToast(context, book?.downloadedOnly == true ? '暂无可读的离线章节' : '暂无可阅读章节');
        return;
      }
      Navigator.push(
        context,
        CampusPageRoute<void>(
          builder: (_) => MangaReaderPage(
            runtime: widget.runtime, service: service, chapterId: resume.chapterId, restart: resume.restart,
          ),
        ),
      );
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '打开章节失败');
    } finally {
      if (mounted) setState(() => _resuming = null);
    }
  }

  Future<void> _refreshShelf({bool pull = false}) async {
    if (!widget.active || _busy || widget.batch.active) return;
    final service = widget.service;
    final revision = service.restoreRevision;
    final network = widget.runtime.network;
    // 书架下拉可能涉及多个图源。仅本机和仅限已下载时，与菜单重扫一样只读本地目录。
    bool localOnly() => _preferences!.downloadedOnly || network?.allows(NetworkService.mangaAuto) == false;
    void checkPolicy() {
      if (localOnly()) _stop();
    }
    final cancel = pull && !localOnly() ? Completer<void>() : null;
    _progress.value = 0;
    setState(() {
      _busy = true;
      _cancel = cancel;
    });
    // 读图源分组期间也可能退到后台。离开后即便立即回来，本次下拉也不能继续发请求。
    final lifecycle = cancel == null ? null : AppLifecycleListener(onHide: _stop);
    final changes = cancel != null && network is Listenable ? network as Listenable : null;
    changes?.addListener(checkPolicy);
    try {
      final sources = cancel == null ? const <MangaSourceGroup>[] : await service.workspace.librarySources();
      if (!mounted || !_canNavigate(revision) || cancel?.isCompleted == true) return;
      final String summary;
      if (cancel != null && !localOnly() && sources.any((source) => !source.sourceId.isLocal)) {
        if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
        final result = await service.workspace.updateLibrary(
          cancel: cancel.future,
          onProgress: (progress) {
            if (mounted && progress.total > 0) _progress.value = progress.completed / progress.total;
          },
        );
        summary = mangaUpdateSummary(result);
        service.refresh();
      } else {
        if (cancel != null) setState(() => _cancel = null);
        summary = mangaScanSummary(await service.scanLocal());
      }
      if (mounted && _canNavigate(revision)) showCampusToast(context, summary);
    } catch (error, stack) {
      if (mounted && _canNavigate(revision)) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '刷新书架失败'));
      } else {
        campusLog('[Manga] action=refreshShelf errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      changes?.removeListener(checkPolicy);
      lifecycle?.dispose();
      if (mounted) {
        setState(() {
          _busy = false;
          _cancel = null;
        });
      }
    }
  }

  void _select([MangaLibraryEntry? entry]) {
    FocusScope.of(context).unfocus();
    widget.batch.select(_favorite, entry);
  }

  void _open(MangaLibraryEntry entry) {
    if (widget.batch.active) return _select(entry);
    Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(
          service: widget.service, runtime: widget.runtime, mangaId: entry.id, initialEntry: entry,
        ),
      ),
    );
  }

  // 只有默认分类下确实有藏书时才计入。系统默认分类始终由数据库推导。
  List<MangaCategory> get _tabs {
    if (!_favorite || !_moduleSettings.showCategoryTabs) return const [];
    final nonempty = (widget.overview.categoryCounts[0] ?? 0) > 0;
    final tabs = _categories.where((c) => !c.isDefault || nonempty).toList();
    return tabs.length >= 2 ? tabs : const [];
  }

  bool get _filtered {
    final preferences = _preferences;
    if (preferences == null) return false;
    return !_favorite || [
      preferences.unread,
      preferences.started,
      preferences.downloaded,
      preferences.bookmarked,
      preferences.completed,
    ].any((f) => f != MangaFilter.any);
  }

  Future<void> _clear() async {
    if (_busy) return;
    widget.batch.close();
    if (widget.searching) widget.onSearch();
    if (_category != null) setState(() => _category = null);
    if (_filtered) await _save(clearMangaFilters(_preferences!), true);
  }

  Widget? _searchSources(String query) {
    if (!widget.searching || widget.batch.active || query.isEmpty || query.length > 512) return null;
    // 书架筛选表达式只在本机使用，普通关键词由用户点按后交给全局搜源。
    final groups = MangaQuery.parse(query).groups;
    if (groups.length != 1 || groups.single.any((term) => term.negated || term.field != MangaQueryField.any)) return null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      child: Center(
        child: FilledButton.tonalIcon(
          onPressed: () {
            FocusScope.of(context).unfocus();
            Navigator.push(
              context,
              CampusPageRoute<void>(
                builder: (_) => MangaGlobalSearchPage(
                  service: widget.service, runtime: widget.runtime, initialQuery: query,
                ),
              ),
            );
          },
          icon: const CampusIcon(CampusIcons.search),
          label: Text('在图源中搜索「$query」', maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }

  Widget _empty(BuildContext context, String query) {
    final downloadedOnly = _preferences!.downloadedOnly;
    final filtered = _filtered || query.isNotEmpty || _tabs.any((tab) => tab.id == _category);
    if (!filtered && !downloadedOnly) {
      return MangaLibraryEmpty(
        onImport: () {
          widget.batch.close();
          widget.onImport();
        },
        onBrowse: () {
          widget.batch.close();
          widget.onBrowse();
        },
      );
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: CampusGap.medium,
        children: [
          Text('没有符合条件的漫画', style: Theme.of(context).textTheme.titleLarge),
          ?_searchSources(query),
          if (filtered)
            OutlinedButton.icon(
              onPressed: _clear,
              icon: const CampusIcon(CampusIcons.restore),
              label: const Text('清除筛选'),
            )
          else
            OutlinedButton.icon(
              onPressed: () {
                widget.batch.close();
                widget.onMore();
              },
              icon: const CampusIcon(CampusIcons.manage),
              label: const Text('前往更多'),
            ),
        ],
      ),
    );
  }

  Widget _shelf(MangaLibraryPreferences preferences) {
    final tabs = _tabs;
    final selected = tabs.indexWhere((c) => c.id == _category) + 1;
    final categoryId = selected == 0 ? null : _category;
    final batch = widget.batch;
    final palette = CampusPalette.of(context);
    return MangaPagedList<MangaLibraryEntry>(
      service: widget.service,
      controller: widget.controller,
      active: widget.active,
      searching: widget.searching,
      searchEnabled: !batch.active,
      refreshControl: batch.active ? null : CampusRefreshControl(onRefresh: () => _refreshShelf(pull: true)),
      hint: '搜索书名、章节或表达式，如 unread:>0',
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (preferences.downloadedOnly)
            Container(
              color: palette.selectedFill,
              padding: const EdgeInsets.symmetric(vertical: CampusGap.tight),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: CampusGap.tight,
                children: [
                  CampusIcon(CampusIcons.download, size: 16, color: palette.accentText),
                  Text('仅限已下载', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: palette.onSurface)),
                ],
              ),
            ),
          if (tabs.isNotEmpty)
            MangaTabs(
              labels: ['全部', for (final tab in tabs) tab.name],
              selected: selected,
              onSelected: (index) => setState(() => _category = index == 0 ? null : tabs[index - 1].id),
            ),
        ],
      ),
      // 只有列表需要查章节进度，切换时保留现有条目和滚动位置。
      projection: preferences.view == MangaViewMode.list,
      filter: (
        preferences.sort, preferences.descending, preferences.randomSeed, preferences.unread, preferences.started,
        preferences.downloaded, preferences.downloadedOnly, preferences.bookmarked, preferences.completed,
        categoryId, _favorite, _filterRevision,
      ),
      load: (query, offset, limit) {
        _query = query;
        return widget.service.workspace.library(
          preferences: preferences,
          categoryId: categoryId,
          favorite: _favorite,
          downloadedOnly: preferences.downloadedOnly,
          query: query,
          offset: offset,
          limit: limit,
        );
      },
      sliverBuilder: (context, items) {
        _visibleItems = items;
        final tiles = mangaLibraryTiles(
          context,
          items: items,
          mode: preferences.view,
          settings: _moduleSettings,
          onResume: _resume,
          resuming: _resuming,
          selected: batch.active ? batch._selected.keys.toSet() : null,
          onTap: _busy || batch._busy ? null : _open,
          onLongPress: _busy || batch._busy ? null : _select,
        );
        final search = _searchSources(_query);
        if (search == null) return tiles;
        return SliverMainAxisGroup(slivers: [
          SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.only(bottom: CampusGap.small), child: search)),
          tiles,
        ]);
      },
      emptyBuilder: _empty,
    );
  }

  @override
  Widget build(BuildContext context) {
    final batch = widget.batch;
    final ready = _preferences != null && !_failed && !_busy;
    return Scaffold(
      appBar: mangaAppBar(
        context,
        batch.active ? '已选 ${batch._selected.length} 本' : '书架',
        count: batch.active || _preferences == null || !_moduleSettings.showLibraryCount ? 0 : widget.overview.totalCount,
        onBack: widget.onBack,
        closing: batch.active,
        incognito: widget.incognito,
        actions: batch.active ? [
          CampusGlassCircleButton(
            label: '全选',
            size: 44,
            onPressed: ready && !batch._busy ? () => batch.selectAll(_visibleItems) : null,
            icon: const CampusIcon(CampusIcons.success),
          ),
          CampusGlassCircleButton(
            label: '反选',
            size: 44,
            onPressed: ready && !batch._busy ? () => batch.invertSelection(_visibleItems) : null,
            icon: const CampusIcon(CampusIcons.arrange),
          ),
        ] : [
          CampusGlassCircleButton(
            label: widget.searching ? '收起搜索' : '搜索',
            size: 44,
            onPressed: widget.onSearch,
            icon: CampusIcon(widget.searching ? CampusIcons.close : CampusIcons.search),
          ),
          Stack(
            children: [
              CampusGlassCircleButton(
                label: '筛选与排序',
                size: 44,
                onPressed: ready ? _settings : null,
                icon: const CampusIcon(CampusIcons.filter),
              ),
              if (_filtered)
                Positioned(
                  top: CampusGap.small + CampusGap.hairline,
                  right: CampusGap.small + CampusGap.hairline,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: CampusPalette.of(context).attentionText, shape: BoxShape.circle),
                      child: const SizedBox.square(dimension: CampusGap.small),
                    ),
                  ),
                ),
            ],
          ),
          if (_cancel case final cancel?)
            CampusGlassCircleButton(
              label: '停止',
              size: 44,
              onPressed: cancel.isCompleted ? null : () => setState(_stop),
              icon: ValueListenableBuilder(
                valueListenable: _progress,
                builder: (_, progress, _) => MangaProgressRing(
                  progress: progress, child: const CampusIcon(CampusIcons.stop, size: 18),
                ),
              ),
            )
          else
            Builder(
              builder: (anchor) => CampusGlassCircleButton(
                label: '书架操作',
                size: 44,
                onPressed: ready ? () => _menu(anchor) : null,
                icon: _busy ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.manage),
              ),
            ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: _failed || _preferences == null
                ? mangaScrollPlaceholder(
                    controller: widget.controller,
                    child: _failed
                        ? CampusLoadError(message: '书架加载失败', onRetry: _refresh)
                        : const CampusLoading(label: '正在打开书架'),
                  )
                : _shelf(_preferences!),
          ),
        ),
      ),
    );
  }
}

enum _Batch {
  categories('分类', '分配分类', CampusIcons.tags),
  read('已读', '标记已读', CampusIcons.eye),
  unread('未读', '标记未读', CampusIcons.eyeClosed),
  download('下载未读', '下载未读', CampusIcons.download),
  remove('移出', '移出书架', CampusIcons.unfavorite),
  add('加入', '加入书架', CampusIcons.favorite);

  const _Batch(this.label, this.action, this.icon);
  final String label;
  final String action;
  final IconData icon;
}

/// 书架持有选中的书和分类快照，外壳用同一份状态在底栏原位切换操作。
class MangaLibraryBatch extends ChangeNotifier {
  bool _active = false;
  bool get active => _active;
  bool _favorite = true;
  _Batch? _action;
  bool get _busy => _action != null;
  final _selected = <int, Set<int>>{};

  void select(bool favorite, [MangaLibraryEntry? entry]) {
    if (_busy) return;
    if (!active) unawaited(HapticFeedback.selectionClick());
    _active = true;
    _favorite = favorite;
    if (entry != null && _selected.remove(entry.id) == null) _selected[entry.id] = entry.categoryIds;
    notifyListeners();
  }

  // 只操作当前已加载的一组，其他分类或分页中已经选中的漫画保持不变。
  void selectAll(List<MangaLibraryEntry> items) {
    if (!active || _busy) return;
    for (final entry in items) {
      _selected[entry.id] = entry.categoryIds;
    }
    notifyListeners();
  }

  void invertSelection(List<MangaLibraryEntry> items) {
    if (!active || _busy) return;
    for (final entry in items) {
      if (_selected.remove(entry.id) == null) _selected[entry.id] = entry.categoryIds;
    }
    notifyListeners();
  }

  void close() {
    if (!active || _busy) return;
    _selected.clear();
    _active = false;
    notifyListeners();
  }

  Future<void> _run(BuildContext context, MangaService service, _Batch action) async {
    if (!active || _selected.isEmpty || _busy) return;
    _action = action;
    notifyListeners();
    try {
      if (action == _Batch.categories) {
        if (!await pickMangaCategories(context, service, _selected)) return;
      } else if (action == _Batch.download) {
        if (!await downloadUnreadManga(context, service.workspace, _selected.keys)) return;
      } else {
        final favorite = action == _Batch.add || action == _Batch.remove;
        final confirmed = await showCampusConfirm(
          context,
          title: '将所选 ${_selected.length} 本漫画${action.action}？',
          message: favorite
              ? '会保留本地文件、阅读进度和笔记。'
              : action == _Batch.read
              ? '所选漫画的可见章节都会标记为已读。'
              : '所选漫画的可见章节都会重置页码并标记为未读。',
          action: action.action,
          destructive: action == _Batch.unread || action == _Batch.remove,
        );
        if (!context.mounted || !active || !confirmed) return;
        final ids = _selected.keys.toSet();
        if (favorite) {
          await service.workspace.setFavorite(ids, action == _Batch.add);
        } else {
          await service.workspace.markAllRead(ids, action == _Batch.read);
        }
        service.refresh();
        if (context.mounted) showCampusToast(context, '已更新 ${ids.length} 本漫画');
      }
      _selected.clear();
      _active = false;
    } catch (error, stack) {
      if (context.mounted) showMangaError(context, error, stack);
    } finally {
      _action = null;
      if (context.mounted) notifyListeners();
    }
  }
}

class MangaBatchBar extends StatelessWidget {
  const MangaBatchBar({super.key, required this.batch, required this.service});

  final MangaLibraryBatch batch;
  final MangaService service;

  @override
  Widget build(BuildContext context) {
    final enabled = !batch._busy && batch._selected.isNotEmpty;
    final palette = CampusPalette.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final action in [
          _Batch.categories, _Batch.read, _Batch.unread, _Batch.download, batch._favorite ? _Batch.remove : _Batch.add,
        ])
          Expanded(
            flex: action == _Batch.download ? 3 : 2,
            child: Semantics(
              button: true,
              enabled: enabled,
              child: InkWell(
                enableFeedback: false,
                borderRadius: BorderRadius.circular(CampusGap.section),
                onTap: enabled ? () => batch._run(context, service, action) : null,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: CampusNavigationBar.iconLabelGap,
                  children: [
                    if (batch._action == action)
                      const CampusLoader(size: CampusNavigationBar.iconSize)
                    else
                      CampusIcon(
                        action.icon,
                        size: CampusNavigationBar.iconSize,
                        color: enabled ? palette.primary : palette.onSurfaceVariant,
                      ),
                    Text(
                      action.label,
                      maxLines: 1,
                      style: CampusNavigationBar.labelStyle.copyWith(
                        color: enabled ? palette.onSurface : palette.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
