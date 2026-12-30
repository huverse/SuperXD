import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_categories_page.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

// 发起页负责核对书目或批次。弹层接管当前路由后，仍沿用打开前的工作区代次。
class _CategoryAccess {
  _CategoryAccess(this.service, this._isCurrent) : _restore = service.restoreRevision;

  final MangaService service;
  final int _restore;
  final bool Function() _isCurrent;

  bool allowed(BuildContext context, {int? lockRevision}) =>
      _isCurrent() && mangaCanAct(context, service, _restore, lockRevision: lockRevision);

  void failed(BuildContext? context, Object error, StackTrace stack, {
    String message = '操作失败，请重试',
    int? lockRevision,
  }) {
    if (context != null && allowed(context, lockRevision: lockRevision)) {
      showMangaError(context, error, stack, message: message);
    } else {
      campusLog('[Manga] action=categoryPicker errorType=${error.runtimeType}\n$stack');
    }
  }
}

/// 详情与图源共用。选择分类前不改收藏，取消弹层时保持原样。
Future<bool> addMangaToLibrary(
  BuildContext context,
  MangaService service,
  MangaRecord book, {
  bool Function()? isCurrent,
  ValueChanged<int>? onCategoryDeleted,
}) async {
  final access = _CategoryAccess(service, isCurrent ?? () => context.mounted);
  final lock = service.lockRevision;
  if (!access.allowed(context, lockRevision: lock)) return false;
  if (book.favorite) {
    showCampusToast(context, '已加入书架');
    return true;
  }
  try {
    final workspace = service.workspace;
    final target = (await workspace.moduleSettings()).defaultCategoryId;
    if (!context.mounted || !access.allowed(context, lockRevision: lock)) return false;
    final categories = target == 0 ? const <MangaCategory>[] : await workspace.categories();
    if (!context.mounted || !access.allowed(context, lockRevision: lock)) return false;
    final editable = categories.where((category) => !category.isDefault).toList();
    // 指定分类已删除时按「每次询问」处理，避免写入无效分类。
    final selected = editable.where((category) => category.id == target).firstOrNull;
    if (editable.isNotEmpty && selected == null) {
      return await showCampusSheet<bool>(
            context: context,
            builder: (_) => _CategoryPicker(
              access: access,
              mangaIds: {book.id},
              categories: categories,
              counts: {for (final id in book.categoryIds) id: 1},
              onCategoryDeleted: onCategoryDeleted,
              addToLibrary: true,
            ),
          ) ??
          false;
    }
    // 移出书架和批量分配后可能已有分类，自动入架仅为尚未分类的书补默认值。
    await workspace.setFavorite({book.id}, true, categoryIds: book.categoryIds.isEmpty ? {if (selected != null) selected.id} : null);
    service.refresh();
    if (context.mounted && access.allowed(context, lockRevision: lock)) showCampusToast(context, '已加入书架');
    return true;
  } catch (error, stack) {
    access.failed(context.mounted ? context : null, error, stack, message: '加入书架失败', lockRevision: lock);
    return false;
  }
}

/// 默认分类由数据库推导。部分选中的分类保持原样，除非用户明确全选或全不选。
Future<bool> pickMangaCategories(
  BuildContext context,
  MangaService service,
  Map<int, Set<int>> categoriesByManga, {
  bool addToLibrary = false,
  bool Function()? isCurrent,
  ValueChanged<int>? onCategoryDeleted,
}) async {
  final access = _CategoryAccess(service, isCurrent ?? () => context.mounted);
  final lock = service.lockRevision;
  if (categoriesByManga.isEmpty || !access.allowed(context, lockRevision: lock)) return false;
  try {
    final categories = await service.workspace.categories();
    if (!context.mounted || !access.allowed(context, lockRevision: lock)) return false;
    final counts = <int, int>{};
    for (final ids in categoriesByManga.values) {
      for (final id in ids) {
        counts[id] = (counts[id] ?? 0) + 1;
      }
    }
    final selected = categoriesByManga.keys.toSet();
    return await showCampusSheet<bool>(
          context: context,
          builder: (_) => _CategoryPicker(
            access: access,
            mangaIds: selected,
            categories: categories,
            counts: counts,
            onCategoryDeleted: onCategoryDeleted,
            addToLibrary: addToLibrary,
          ),
        ) ??
        false;
  } catch (error, stack) {
    access.failed(context.mounted ? context : null, error, stack, lockRevision: lock);
    return false;
  }
}

class _CategoryPicker extends StatefulWidget {
  const _CategoryPicker({
    required this.access,
    required this.mangaIds,
    required this.categories,
    required this.counts,
    this.onCategoryDeleted,
    this.addToLibrary = false,
  });

  final _CategoryAccess access;
  final Set<int> mangaIds;
  final List<MangaCategory> categories;
  final Map<int, int> counts;
  final ValueChanged<int>? onCategoryDeleted;
  final bool addToLibrary;

  @override
  State<_CategoryPicker> createState() => _CategoryPickerState();
}

class _CategoryPickerState extends State<_CategoryPicker> {
  late final _categories = widget.categories.where((c) => !c.isDefault).toList();
  late final _counts = Map.of(widget.counts);
  late final _draftNames = {for (final row in _categories) row.id: row.name};
  final _changes = <int, bool>{};
  final _name = GlobalKey<FormFieldState<String>>();
  bool _creating = false;
  bool _saving = false;
  bool _reloading = false;
  bool _loadFailed = false;

  bool get _blocked => _saving || _reloading || _loadFailed;

  // 拖动保持编号和名称。只有本次管理页确认改名时，才允许新名称沿用草稿。
  void _edited(MangaCategory category, String? name) {
    if (!mounted || !_draftNames.containsKey(category.id)) return;
    if (name == null || _draftNames[category.id] != category.name) {
      _draftNames.remove(category.id);
      // 取消弹层不会撤销管理页已完成的删除，也要作废调用方保留的跨窗分类快照。
      final access = widget.access;
      if (access._isCurrent() && access._restore == access.service.restoreRevision) {
        widget.onCategoryDeleted?.call(category.id);
      }
    } else {
      _draftNames[category.id] = name;
    }
  }

  Future<void> _manage() async {
    final access = widget.access;
    if (_blocked || !access.allowed(context)) return;
    await Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaCategoriesPage(service: access.service, onEdited: _edited),
      ),
    );
    if (mounted) await _reload();
  }

  Future<void> _reload() async {
    final access = widget.access;
    final lock = access.service.lockRevision;
    if (_saving || _reloading) return;
    if (!access.allowed(context, lockRevision: lock)) {
      setState(() => _loadFailed = true);
      return;
    }
    setState(() {
      _reloading = true;
      _loadFailed = false;
    });
    try {
      final rows = await access.service.workspace.categories();
      if (!mounted) return;
      if (!access.allowed(context, lockRevision: lock)) {
        _loadFailed = true;
        return;
      }
      final retained = {for (final row in rows) if (!row.isDefault && _draftNames[row.id] == row.name) row.id};
      _changes.removeWhere((id, _) => !retained.contains(id));
      _counts.removeWhere((id, _) => !retained.contains(id));
      _categories
        ..clear()
        ..addAll(rows.where((row) => !row.isDefault));
      _draftNames
        ..clear()
        ..addEntries(_categories.map((row) => MapEntry(row.id, row.name)));
    } catch (error, stack) {
      _loadFailed = true;
      campusLog('[Manga] action=reloadCategories errorType=${error.runtimeType}\n$stack');
    } finally {
      if (mounted) setState(() => _reloading = false);
    }
  }

  Future<void> _create() async {
    final field = _name.currentState;
    final access = widget.access;
    if (_blocked || field == null || !access.allowed(context) || !field.validate()) return;
    final name = field.value!.trim();
    setState(() => _saving = true);
    final service = access.service;
    try {
      final id = await service.workspace.createCategory(name);
      service.refresh();
      if (!mounted) return;
      setState(() {
        _counts.remove(id);
        _draftNames[id] = name;
        _categories.insert(0, MangaCategory(id: id, name: name, order: _categories.length + 1));
        _changes[id] = true;
        _creating = false;
        _saving = false;
      });
    } catch (error, stack) {
      if (mounted) setState(() => _saving = false);
      access.failed(mounted ? context : null, error, stack, message: '分类未创建，请重试');
    }
  }

  bool? _initial(int id) {
    final count = _counts[id] ?? 0;
    if (count == 0) return false;
    return count == widget.mangaIds.length ? true : null;
  }

  void _toggle(int id) {
    final initial = _initial(id);
    final current = _changes[id] ?? initial;
    final next = switch (current) {
      null => true,
      true => false,
      false => initial == null ? null : true,
    };
    setState(() {
      if (next == null || next == initial) {
        _changes.remove(id);
      } else {
        _changes[id] = next;
      }
    });
  }

  Future<void> _save() async {
    final access = widget.access;
    final service = access.service;
    final lock = service.lockRevision;
    if (_blocked || !access.allowed(context, lockRevision: lock)) return;
    setState(() => _saving = true);
    try {
      if (widget.addToLibrary) {
        await service.workspace.setFavorite(widget.mangaIds, true, categoryIds: {
          for (final category in _categories)
            if (_changes[category.id] ?? _initial(category.id) ?? false) category.id,
        });
      } else {
        await service.workspace.assignCategories(
          widget.mangaIds,
          add: {for (final entry in _changes.entries) if (entry.value) entry.key},
          remove: {for (final entry in _changes.entries) if (!entry.value) entry.key},
        );
      }
      service.refresh();
      if (!mounted) return;
      if (access.allowed(context, lockRevision: lock)) {
        showCampusToast(context, widget.addToLibrary ? '已加入书架' : '分类已保存');
      }
      // 已生效的分类不能重复提交。若又打开其他页面，只收起本次分类弹层。
      final route = ModalRoute.of<bool>(context);
      if (route != null && route.isCurrent) {
        Navigator.pop(context, true);
      } else if (route != null && route.isActive) {
        Navigator.of(context).removeRoute(route, true);
      }
    } catch (error, stack) {
      if (mounted) setState(() => _saving = false);
      access.failed(mounted ? context : null, error, stack);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: MangaSheet(
      title: _creating ? '新建分类' : widget.addToLibrary ? '加入书架' : '分配分类',
      child: _creating ? _editor() : Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 312),
                child: Row(
                  spacing: CampusGap.small,
                  children: [
                    Expanded(child: mangaAction('新建', CampusIcons.add, _blocked ? null : () => setState(() => _creating = true))),
                    Expanded(child: mangaAction('管理', CampusIcons.tags, _blocked ? null : _manage, busy: _reloading)),
                  ],
                ),
              ),
            ),
            Flexible(
              child: _loadFailed
                  ? CampusLoadError(message: '无法读取分类', onRetry: _reload)
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: _categories.length,
                      itemBuilder: (context, index) {
                        final category = _categories[index];
                        final id = category.id;
                        final value = _changes[id] ?? _initial(id);
                        return Material(
                          type: MaterialType.transparency,
                          child: CheckboxListTile(
                            controlAffinity: ListTileControlAffinity.leading,
                            contentPadding: EdgeInsets.zero,
                            title: Text(category.name),
                            subtitle: value == null ? const Text('部分已选，保持原样') : null,
                            tristate: true,
                            value: value,
                            onChanged: _blocked ? null : (_) => _toggle(id),
                          ),
                        );
                      },
                    ),
            ),
            const SizedBox(height: CampusGap.small),
            CampusToastAnchor(
              child: FilledButton(
                style: campusProminent,
                onPressed: _blocked || (!widget.addToLibrary && _changes.isEmpty) ? null : _save,
                child: CampusBusyContent(
                  busy: _saving,
                  icon: const CampusIcon(CampusIcons.check),
                  label: widget.addToLibrary ? '加入书架' : '保存',
                  busyLabel: '保存中',
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _editor() => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(CampusGap.large, campusFieldGap(context), CampusGap.large, CampusGap.large),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.medium,
      children: [
        TextFormField(
          key: _name,
          enabled: !_saving,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) => _create(),
          decoration: const InputDecoration(labelText: '分类名称'),
          validator: (input) {
            final value = input?.trim() ?? '';
            if (value.isEmpty) return '请输入分类名称';
            if (_categories.any((c) => c.name == value) || widget.categories.any((c) => c.isDefault && c.name == value)) {
              return '这个分类已存在';
            }
            return null;
          },
        ),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            mangaAction('取消', CampusIcons.close, _saving ? null : () => setState(() => _creating = false)),
            mangaAction('创建', CampusIcons.check, _saving ? null : _create, primary: true, busy: _saving),
          ],
        ),
      ],
    ),
  );
}
