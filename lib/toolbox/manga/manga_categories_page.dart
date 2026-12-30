import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_empty.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

class MangaCategoriesPage extends StatefulWidget {
  const MangaCategoriesPage({super.key, required this.service, this.onEdited});

  final MangaService service;

  // 选择器要区分改名与删除后复用编号。删除以 null 通知，即使随后重建同名分类也不继承草稿。
  final void Function(MangaCategory category, String? newName)? onEdited;

  @override
  State<MangaCategoriesPage> createState() => _MangaCategoriesPageState();
}

enum _CategoryAction { rename, up, down, delete }

typedef _Categories = ({
  MangaCategory? standard,
  List<MangaCategory> users,
  Map<int, int> counts,
  MangaService service,
  int restore,
  int generation,
});

class _MangaCategoriesPageState extends State<MangaCategoriesPage> {
  Future<_Categories>? _rows;
  List<MangaCategory>? _proposed;
  int? _saving;
  int _generation = 0;
  int? _dragPointer;
  ({int from, int lock})? _drag;
  bool _menuOpen = false;

  bool get _idle => _saving == null && _drag == null && !_menuOpen;

  bool _canEdit(_Categories data, {int? lock}) =>
      mounted && _idle && data.generation == _generation && identical(widget.service, data.service) &&
      mangaCanAct(context, data.service, data.restore, lockRevision: lock);

  Future<_Categories> _read() async {
    final service = widget.service;
    final restore = service.restoreRevision;
    final generation = ++_generation;
    try {
      final rows = await service.workspace.categories();
      final overview = await service.workspace.overview();
      if (generation == _generation) _proposed = null;
      return (
        standard: rows.where((category) => category.isDefault).firstOrNull,
        users: rows.where((category) => !category.isDefault).toList(),
        counts: overview.categoryCounts,
        service: service,
        restore: restore,
        generation: generation,
      );
    } catch (error, stack) {
      campusLog('[Manga] action=categories errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  @override
  void didUpdateWidget(MangaCategoriesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.service != oldWidget.service) {
      _rows = null;
      _proposed = null;
      _drag = null;
      _dragPointer = null;
    }
  }

  Future<void> _write(_Categories data, int id, Future<void> Function() save, {List<MangaCategory>? proposed}) async {
    if (!_canEdit(data)) return;
    final service = data.service;
    final lock = service.lockRevision;
    setState(() {
      _saving = id;
      _proposed = proposed;
    });
    try {
      await save();
      service.refresh();
    } catch (error, stack) {
      _proposed = null;
      if (mounted && service == widget.service && mangaCanAct(context, service, data.restore, lockRevision: lock)) {
        showMangaError(context, error, stack, message: '分类未保存，请重试');
      } else {
        campusLog('[Manga] action=saveCategory errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      // 失败时立即退回原顺序，再读取可能已由其他入口改动的权威顺序。
      if (mounted) {
        setState(() {
          _saving = null;
          _rows = null;
        });
      }
    }
  }

  Future<void> _edit(_Categories data, [MangaCategory? category]) async {
    if (!_canEdit(data)) return;
    final lock = data.service.lockRevision;
    final field = GlobalKey<FormFieldState<String>>();
    final name = await showCampusDialog<String>(
      context: context,
      builder: (dialog) {
        void save() {
          if (field.currentState!.validate()) {
            Navigator.pop(dialog, field.currentState!.value!.trim());
          }
        }

        return CampusGlassDialog(
          title: Text(category == null ? '新建分类' : '重命名分类'),
          scrollable: true,
          content: Padding(
            padding: EdgeInsets.only(top: campusFieldGap(dialog)),
            child: TextFormField(
              key: field,
              initialValue: category?.name,
              autofocus: true,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => save(),
              decoration: const InputDecoration(labelText: '分类名称'),
              validator: (input) {
                final value = input?.trim() ?? '';
                if (value.isEmpty) return '请输入分类名称';
                if (data.standard?.name == value || data.users.any((row) => row.id != category?.id && row.name == value)) {
                  return '这个分类已存在';
                }
                return null;
              },
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
            FilledButton(onPressed: save, child: const Text('保存')),
          ],
        );
      },
    );
    if (name == null || name == category?.name || !_canEdit(data, lock: lock)) return;
    final edited = widget.onEdited;
    await _write(data, category?.id ?? 0, () async {
      if (category == null) {
        await data.service.workspace.createCategory(name);
      } else {
        await data.service.workspace.renameCategory(category.id, name);
        edited?.call(category, name);
      }
    });
  }

  // [人工决策-2026-12-30 21:16:01] D7 只拖左把手，默认分类固定。读屏菜单仍可上移和下移。
  Future<void> _reorder(_Categories data, int from, int to) async {
    final drag = _drag;
    if (drag != null && drag.from != from) return;
    if (drag != null) setState(() => _drag = null);
    if (!_canEdit(data, lock: drag?.lock) || from == to) return;
    final rows = data.users;
    final proposed = List.of(rows);
    proposed.insert(to, proposed.removeAt(from));
    await _write(
      data,
      rows[from].id,
      () => data.service.workspace.reorderCategories(
        [for (final row in rows) (id: row.id, name: row.name)],
        [for (final row in proposed) row.id],
      ),
      proposed: proposed,
    );
  }

  Future<void> _menu(BuildContext anchor, _Categories data, int index) async {
    if (!_canEdit(data)) return;
    final lock = data.service.lockRevision;
    final category = data.users[index];
    setState(() => _menuOpen = true);
    final action = await showCampusMenu<_CategoryAction>(
      anchor,
      items: [
        const CampusMenuItem(
          value: _CategoryAction.rename,
          label: '重命名',
          icon: CampusIcons.edit,
        ),
        if (index > 0)
          const CampusMenuItem(
            value: _CategoryAction.up,
            label: '上移',
            icon: CampusIcons.arrowUp,
          ),
        if (index + 1 < data.users.length)
          const CampusMenuItem(
            value: _CategoryAction.down,
            label: '下移',
            icon: CampusIcons.arrowDown,
          ),
        const CampusMenuItem(
          value: _CategoryAction.delete,
          label: '删除分类',
          icon: CampusIcons.delete,
          destructive: true,
        ),
      ],
    );
    if (!mounted) return;
    setState(() => _menuOpen = false);
    if (action == null || !_canEdit(data, lock: lock)) return;
    switch (action) {
      case _CategoryAction.rename:
        await _edit(data, category);
      case _CategoryAction.up:
      case _CategoryAction.down:
        await _reorder(data, index, index + (action == _CategoryAction.up ? -1 : 1));
      case _CategoryAction.delete:
        final agreed = await showCampusConfirm(
          context,
          title: '删除分类？',
          message: '删除「${category.name}」后，漫画和阅读记录都会保留。',
          action: '删除',
          destructive: true,
        );
        if (agreed && _canEdit(data, lock: lock)) {
          final edited = widget.onEdited;
          await _write(data, category.id, () async {
            await data.service.workspace.deleteCategory(category.id);
            edited?.call(category, null);
          });
        }
    }
  }

  Widget _label(MangaCategory category, int total) => LayoutBuilder(
    builder: (context, constraints) {
      final theme = Theme.of(context).textTheme;
      final name = BalancedText(category.name, style: theme.bodyLarge);
      final count = Text('$total本', style: theme.bodySmall);
      final minimum = campusTextWidth(context, '分类名称', style: theme.bodyLarge) +
          CampusGap.small + campusTextWidth(context, '$total本', style: theme.bodySmall);
      if (constraints.maxWidth < minimum) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [name, count],
        );
      }
      return Row(spacing: CampusGap.small, children: [Expanded(child: name), count]);
    },
  );

  Widget _row(_Categories data, MangaCategory category, {int? index}) {
    final editable = _idle && !category.isDefault;
    final muted = CampusPalette.of(context).onSurfaceVariant;
    return Padding(
      key: ValueKey(category.id),
      padding: const EdgeInsets.only(bottom: CampusGap.small),
      child: CampusSurface(
        padding: const EdgeInsets.all(CampusGap.tight),
        child: Row(
          children: [
            if (index == null)
              SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: Center(child: CampusIcon(CampusIcons.tag, color: muted)),
              )
            else
              Listener(
                onPointerDown: editable ? (event) => _dragPointer = event.pointer : null,
                child: ReorderableDragStartListener(
                  index: index,
                  enabled: editable && data.users.length > 1,
                  child: Semantics(
                    label: '按住拖动排序',
                    child: SizedBox.square(
                      dimension: kMinInteractiveDimension,
                      child: ColoredBox(
                        color: Colors.transparent,
                        child: Center(child: CampusIcon(CampusIcons.dragHandle, color: muted)),
                      ),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: InkWell(
                onTap: editable ? () => _edit(data, category) : null,
                borderRadius: BorderRadius.circular(CampusGap.medium),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
                  child: _label(category, data.counts[category.id] ?? 0),
                ),
              ),
            ),
            if (index == null)
              SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: Tooltip(
                  message: '系统默认分类',
                  child: Center(child: CampusIcon(CampusIcons.lock, color: muted)),
                ),
              )
            else
              Builder(
                builder: (anchor) => IconButton(
                  tooltip: '分类操作',
                  constraints: const BoxConstraints.tightFor(width: kMinInteractiveDimension, height: kMinInteractiveDimension),
                  onPressed: editable ? () => _menu(anchor, data, index) : null,
                  icon: _saving == category.id ? const CampusLoader(size: 24) : const CampusIcon(CampusIcons.manage),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _list(_Categories data, bool loading) {
    final rows = _saving != null || loading ? _proposed ?? data.users : data.users;
    return Listener(
      // 手势被系统取消时不会触发 onReorderEnd。
      onPointerCancel: (event) {
        if (_dragPointer == event.pointer && _drag != null) setState(() => _drag = null);
      },
      child: ReorderableListView.builder(
        key: ValueKey((data.service, data.restore)),
        padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
        header: data.standard == null ? null : _row(data, data.standard!),
        footer: rows.isEmpty
            ? CampusActivityEmpty(
                icon: CampusIcons.tags,
                title: '还没有自建分类',
                action: mangaAction('新建分类', CampusIcons.add, _idle ? () => _edit(data) : null),
              )
            : null,
        buildDefaultDragHandles: false,
        itemCount: rows.length,
        itemBuilder: (_, index) => _row(data, rows[index], index: index),
        onReorderStart: (from) => setState(() => _drag = (from: from, lock: data.service.lockRevision)),
        onReorderEnd: (slot) {
          // Flutter 此处给出的是移除前的插槽，原地松手没有后续 onReorderItem。
          final from = _drag?.from;
          if (from != null && (slot == from || slot == from + 1)) setState(() => _drag = null);
        },
        onReorderItem: (from, to) => _reorder(data, from, to),
        proxyDecorator: (child, _, _) => IgnorePointer(
          child: Stack(
            children: [
              Positioned.fill(
                bottom: CampusGap.small,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: campusSurfaceFill(context, solid: true), borderRadius: BorderRadius.circular(24)),
                ),
              ),
              child,
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Categories>(
    future: _rows ??= _read(),
    builder: (context, snapshot) {
      final data = snapshot.data;
      final loading = snapshot.connectionState != ConnectionState.done;
      return PopScope(
        canPop: _saving == null,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('分类管理'),
            leading: IconButton(
              tooltip: '返回',
              constraints: const BoxConstraints.tightFor(width: kMinInteractiveDimension, height: kMinInteractiveDimension),
              onPressed: _saving == null ? () => Navigator.maybePop(context) : null,
              icon: const CampusIcon(CampusIcons.back),
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: CampusGap.small),
                child: CampusReloadGuard(
                  loading: loading,
                  child: CampusGlassCircleButton(
                    label: '新建分类',
                    size: 44,
                    onPressed: _idle && data != null ? () => _edit(data) : null,
                    busy: _saving == 0,
                    icon: const CampusIcon(CampusIcons.add),
                  ),
                ),
              ),
            ],
          ),
          body: CampusScrollFade(
            child: SafeArea(
              bottom: false,
              child: !loading && snapshot.hasError
                  ? CampusLoadError(
                      message: '无法读取分类',
                      onRetry: () => setState(() {
                        _rows = null;
                      }),
                    )
                  : data == null
                  ? const CampusLoading(label: '读取分类')
                  : Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 720),
                        child: CampusReloadGuard(loading: loading, child: _list(data, loading)),
                      ),
                    ),
            ),
          ),
        ),
      );
    },
  );
}
