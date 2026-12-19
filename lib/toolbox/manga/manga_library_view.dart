import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/manga/manga_category_picker.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_library_settings.dart';
import 'package:superxd/toolbox/manga/manga_library_tiles.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaLibraryView extends StatefulWidget {
  const MangaLibraryView({
    super.key,
    required this.service,
    required this.runtime,
    required this.searching,
    required this.onImport,
  });

  final MangaService service;
  final ToolboxRuntime runtime;
  final bool searching;
  final VoidCallback onImport;

  @override
  State<MangaLibraryView> createState() => _MangaLibraryViewState();
}

enum _Batch {
  categories('分配分类'),
  read('标记已读'),
  unread('标记未读'),
  remove('移出书架'),
  add('加入书架');

  const _Batch(this.label);
  final String label;
}

class _MangaLibraryViewState extends State<MangaLibraryView> {
  MangaLibraryPreferences? _preferences;
  List<MangaCategory> _categories = const [];
  int? _category;
  bool _favorite = true;
  int _revision = 0;
  int _restoreRevision = 0;
  bool _failed = false;
  bool _busy = false;
  Map<int, Set<int>>? _selection;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_refresh);
    _refresh();
  }

  @override
  void didUpdateWidget(MangaLibraryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.service != oldWidget.service) {
      oldWidget.service.removeListener(_refresh);
      widget.service.addListener(_refresh);
      _preferences = null;
      _category = null;
      _favorite = true;
      _refresh();
    } else if (widget.searching != oldWidget.searching) {
      _selection = null;
    }
  }

  @override
  void dispose() {
    widget.service.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    setState(() {
      _selection = null;
      _failed = false;
    });
    unawaited(_readSettings());
  }

  Future<void> _readSettings() async {
    final revision = ++_revision;
    final workspace = widget.service.workspace;
    try {
      // 侧车和远端合并可带回书架偏好。普通刷新仍复用原筛选对象，保留当前滚动位置。
      final restore = widget.service.restoreRevision;
      final preferences = restore == _restoreRevision && _preferences != null ? _preferences! : await workspace.preferences();
      final categories = await workspace.categories();
      if (!mounted || revision != _revision) return;
      setState(() {
        _restoreRevision = restore;
        _preferences = preferences;
        _categories = categories;
        if (!categories.any((c) => c.id == _category)) _category = null;
      });
    } catch (error, stack) {
      campusLog('[Manga] action=librarySettings errorType=${error.runtimeType}\n$stack');
      if (mounted && revision == _revision) setState(() => _failed = true);
    }
  }

  Future<void> _settings() async {
    FocusScope.of(context).unfocus();
    final updated = await showMangaLibrarySettings(context, _preferences!);
    if (!mounted || updated == null) return;
    setState(() => _busy = true);
    try {
      await widget.service.workspace.savePreferences(updated);
      if (mounted) setState(() => _preferences = updated);
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '书架设置未保存');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggle(MangaLibraryEntry entry) {
    FocusScope.of(context).unfocus();
    setState(() {
      final selection = _selection ??= {};
      if (selection.remove(entry.id) == null) selection[entry.id] = entry.categoryIds;
    });
  }

  void _open(MangaLibraryEntry entry) {
    if (_selection != null) {
      _toggle(entry);
      return;
    }
    Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(service: widget.service, runtime: widget.runtime, mangaId: entry.id),
      ),
    );
  }

  Future<void> _batch(BuildContext anchor) async {
    final selected = _selection;
    if (selected == null || selected.isEmpty || _busy) return;
    final action = await showCampusMenu<_Batch>(
      anchor,
      items: [
        CampusMenuItem(value: _Batch.categories, label: _Batch.categories.label, icon: CampusIcons.tags),
        CampusMenuItem(value: _Batch.read, label: _Batch.read.label, icon: CampusIcons.eye),
        CampusMenuItem(value: _Batch.unread, label: _Batch.unread.label, icon: CampusIcons.eyeClosed, destructive: true),
        if (_favorite)
          CampusMenuItem(value: _Batch.remove, label: _Batch.remove.label, icon: CampusIcons.unfavorite, destructive: true)
        else
          CampusMenuItem(value: _Batch.add, label: _Batch.add.label, icon: CampusIcons.favorite),
      ],
    );
    if (!mounted || selected != _selection || action == null) return;
    final service = widget.service;
    if (action == _Batch.categories) {
      await pickMangaCategories(context, service, selected);
      return;
    }
    final favorite = action == _Batch.add || action == _Batch.remove;
    final confirmed = await showCampusConfirm(
      context,
      title: '将所选 ${selected.length} 本漫画${action.label}？',
      message: favorite
          ? '会保留本地文件、阅读进度和笔记。'
          : action == _Batch.read
          ? '所选漫画的可见章节都会标记为已读。'
          : '所选漫画的可见章节都会重置页码并标记为未读。',
      action: action.label,
      destructive: action == _Batch.unread || action == _Batch.remove,
    );
    if (!mounted || selected != _selection || !confirmed) return;
    setState(() => _busy = true);
    try {
      final ids = selected.keys.toSet();
      if (favorite) {
        await service.workspace.setFavorite(ids, action == _Batch.add);
      } else {
        await service.workspace.markAllRead(ids, action == _Batch.read);
      }
      service.refresh();
      if (mounted) showCampusToast(context, '已更新 ${ids.length} 本漫画');
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _chip(BuildContext context, int index) {
    final category = index > 1 ? _categories[index - 2] : null;
    final favorite = index != 1;
    final name = category?.name ?? (favorite ? '全部' : '未收藏');
    final visible = name.characters.take(13);
    final icon = switch (category) {
      null => favorite ? CampusIcons.manga : CampusIcons.unfavorite,
      MangaCategory(isDefault: true) => CampusIcons.tags,
      _ => CampusIcons.tag,
    };
    return CampusGlassChip(
      label: visible.length > 12 ? '${visible.take(12)}…' : name,
      selected: favorite == _favorite && category?.id == _category,
      leading: CampusIcon(icon, size: 16),
      onSelected: (_) => setState(() {
        _favorite = favorite;
        _category = category?.id;
      }),
    );
  }

  Widget _header(BuildContext context) {
    final selected = _selection;
    final palette = CampusPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.small, CampusGap.small),
      child: Row(
        children: selected == null
            ? [
                Expanded(
                  child: SizedBox(
                    height:
                        kMinInteractiveDimension +
                        campusLineGrowth(context, style: Theme.of(context).textTheme.bodyMedium).clamp(0, double.infinity),
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: 2 + _categories.length,
                      separatorBuilder: (_, _) => const SizedBox(width: CampusGap.tight),
                      itemBuilder: _chip,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '书架设置',
                  onPressed: _busy ? null : _settings,
                  icon: _busy
                      ? const CampusLoader(size: 20)
                      : Badge(
                          isLabelVisible: _filtered,
                          backgroundColor: palette.attention,
                          child: const CampusIcon(CampusIcons.filter),
                        ),
                ),
                IconButton(
                  tooltip: '多选',
                  onPressed: _busy ? null : () => setState(() => _selection = {}),
                  icon: const CampusIcon(CampusIcons.logicgrid),
                ),
              ]
            : [
                Expanded(child: Text('已选 ${selected.length} 本')),
                Builder(
                  builder: (anchor) => IconButton(
                    tooltip: '批量操作',
                    onPressed: _busy || selected.isEmpty ? null : () => _batch(anchor),
                    icon: _busy ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.manage),
                  ),
                ),
                IconButton(
                  tooltip: '取消多选',
                  onPressed: _busy ? null : () => setState(() => _selection = null),
                  icon: const CampusIcon(CampusIcons.close),
                ),
              ],
      ),
    );
  }

  bool get _filtered {
    final preferences = _preferences!;
    return [
      preferences.unread,
      preferences.started,
      preferences.bookmarked,
      preferences.completed,
    ].any((f) => f != MangaFilter.any);
  }

  Widget _empty(BuildContext context, String query) {
    final filtered = _filtered || query.isNotEmpty || _category != null || !_favorite;
    return Padding(
      padding: const EdgeInsets.all(CampusGap.section),
      child: Column(
        children: [
          Text(filtered ? '没有符合条件的漫画' : '书架还是空的'),
          if (!filtered) ...[
            const SizedBox(height: CampusGap.medium),
            FilledButton.icon(
              style: campusProminent,
              onPressed: widget.onImport,
              icon: const CampusIcon(CampusIcons.installFile),
              label: const Text('导入漫画'),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return CampusLoadError(message: '书架加载失败', onRetry: _refresh);
    final preferences = _preferences;
    if (preferences == null) return const CampusLoading(label: '正在打开书架');
    return MangaPagedList<MangaLibraryEntry>(
      service: widget.service,
      searching: widget.searching,
      searchEnabled: _selection == null,
      hint: '搜索书名或表达式，如 unread:>0',
      header: _header(context),
      filter: (preferences, _category, _favorite),
      load: (query, offset, limit) => widget.service.workspace.library(
        preferences: preferences,
        categoryId: _category,
        favorite: _favorite,
        query: query,
        offset: offset,
        limit: limit,
      ),
      sliverBuilder: (context, items) => mangaLibraryTiles(
        context,
        items: items,
        mode: preferences.view,
        selected: _selection?.keys.toSet(),
        onTap: _busy ? null : _open,
        onLongPress: _busy ? null : _toggle,
      ),
      emptyBuilder: _empty,
    );
  }
}
