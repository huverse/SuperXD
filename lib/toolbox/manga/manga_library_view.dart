import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_category_picker.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_library_settings.dart';
import 'package:superxd/toolbox/manga/manga_library_tiles.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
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

enum _Action { scan, select, layout }

class _MangaLibraryViewState extends State<MangaLibraryView> {
  MangaLibraryPreferences? _preferences;
  List<MangaCategory> _categories = const [];
  int? _category;
  bool _favorite = true;
  int _revision = 0;
  int _restoreRevision = 0;
  bool _failed = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_refresh);
    _refresh();
  }

  @override
  void dispose() {
    widget.service.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (_restoreRevision != widget.service.restoreRevision) {
      _restoreRevision = widget.service.restoreRevision;
      widget.batch.close();
      _category = null;
    }
    unawaited(_readSettings());
  }

  Future<void> _readSettings() async {
    final revision = ++_revision;
    final workspace = widget.service.workspace;
    try {
      final (preferences, categories) = await (workspace.preferences(), workspace.categories()).wait;
      if (!mounted || revision != _revision) return;
      setState(() {
        _failed = false;
        // 普通刷新保留书架的排序对象与滚动位置，侧车恢复或设备开关变化时重新查询。
        final old = _preferences;
        if (old == null || old.downloadedOnly != preferences.downloadedOnly || !mapEquals(old.toJson(), preferences.toJson())) {
          _preferences = preferences;
        }
        _categories = categories;
        if (!categories.any((c) => c.id == _category)) _category = null;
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

  void _settings() {
    FocusScope.of(context).unfocus();
    showCampusSheet<void>(
      context: context,
      builder: (_) => MangaLibrarySettings(initial: _preferences!, favorite: _favorite, onChanged: _save),
    );
  }

  Future<void> _menu(BuildContext anchor) async {
    FocusScope.of(context).unfocus();
    final action = await showCampusMenu<_Action>(
      anchor,
      items: const [
        CampusMenuItem(value: _Action.scan, icon: CampusIcons.sync, label: '刷新书架'),
        CampusMenuItem(value: _Action.select, icon: CampusIcons.logicgrid, label: '批量选择'),
        CampusMenuItem(value: _Action.layout, icon: CampusIcons.nonogram, label: '封面布局'),
      ],
    );
    if (!mounted || !anchor.mounted || _busy || action == null) return;
    switch (action) {
      case _Action.scan:
        await _scan();
      case _Action.select:
        _select();
      case _Action.layout:
        final mode = await showCampusMenu<MangaViewMode>(
          anchor,
          selected: _preferences!.view,
          items: const [
            CampusMenuItem(value: MangaViewMode.compactGrid, label: '紧凑网格', icon: CampusIcons.nonogram),
            CampusMenuItem(value: MangaViewMode.comfortableGrid, label: '舒适网格', icon: CampusIcons.services),
            CampusMenuItem(value: MangaViewMode.list, label: '列表', icon: CampusIcons.dailySchedule),
            CampusMenuItem(value: MangaViewMode.coverOnly, label: '纯封面', icon: CampusIcons.image),
          ],
        );
        if (!mounted || mode == null || mode == _preferences?.view) return;
        await _save(_preferences!.copyWith(view: mode), _favorite);
    }
  }

  Future<void> _scan() async {
    setState(() => _busy = true);
    final service = widget.service;
    try {
      final result = await service.workspace.scanLocal();
      service.refresh();
      if (!mounted) return;
      final skipped = result.skipped == 0 ? '' : '，跳过 ${result.skipped} 项';
      showCampusToast(context, '共 ${result.mangaCount} 本，${result.chapterCount} 章$skipped');
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '刷新书架失败');
    } finally {
      if (mounted) setState(() => _busy = false);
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
        builder: (_) => MangaDetailPage(service: widget.service, runtime: widget.runtime, mangaId: entry.id),
      ),
    );
  }

  // 只有默认分类下确实有藏书时才计入。系统默认分类始终由数据库推导。
  List<MangaCategory> get _tabs {
    if (!_favorite) return const [];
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
    return MangaPagedList<MangaLibraryEntry>(
      service: widget.service,
      controller: widget.controller,
      active: widget.active,
      searching: widget.searching,
      searchEnabled: !batch.active,
      hint: '搜索书名或表达式，如 unread:>0',
      header: tabs.isEmpty
          ? null
          : MangaTabs(
              labels: ['全部', for (final tab in tabs) tab.name],
              selected: selected,
              onSelected: (index) => setState(() => _category = index == 0 ? null : tabs[index - 1].id),
            ),
      filter: (preferences, categoryId, _favorite),
      load: (query, offset, limit) => widget.service.workspace.library(
        preferences: preferences,
        categoryId: categoryId,
        favorite: _favorite,
        downloadedOnly: preferences.downloadedOnly,
        query: query,
        offset: offset,
        limit: limit,
      ),
      sliverBuilder: (context, items) => mangaLibraryTiles(
        context,
        items: items,
        mode: preferences.view,
        selected: batch.active ? batch._selected.keys.toSet() : null,
        onTap: _busy || batch._busy ? null : _open,
        onLongPress: _busy || batch._busy ? null : _select,
      ),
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
        count: batch.active ? 0 : widget.overview.totalCount,
        onBack: widget.onBack,
        closing: batch.active,
        incognito: widget.incognito,
        actions: batch.active ? const [] : [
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
              if (_filtered || _preferences?.downloadedOnly == true)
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
            child: _failed
                ? CampusLoadError(message: '书架加载失败', onRetry: _refresh)
                : _preferences == null
                ? const CampusLoading(label: '正在打开书架')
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
        for (final action in [_Batch.categories, _Batch.read, _Batch.unread, batch._favorite ? _Batch.remove : _Batch.add])
          Expanded(
            child: Semantics(
              button: true,
              enabled: enabled,
              child: InkWell(
                enableFeedback: false,
                borderRadius: BorderRadius.circular(CampusGap.section),
                onTap: enabled ? () => batch._run(context, service, action) : null,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: CampusGap.hairline,
                  children: [
                    if (batch._action == action)
                      const CampusLoader(size: 24)
                    else
                      CampusIcon(action.icon, color: enabled ? palette.primary : palette.onSurfaceVariant),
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
