import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

/// 详情与图源共用。选择分类前不改收藏，取消弹层时保持原样。
Future<bool> addMangaToLibrary(BuildContext context, MangaService service, MangaRecord book) async {
  if (book.favorite) {
    showCampusToast(context, '已加入书架');
    return true;
  }
  try {
    final workspace = service.workspace;
    final target = (await workspace.moduleSettings()).defaultCategoryId;
    final categories = target == 0 ? const <MangaCategory>[] : await workspace.categories();
    if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return false;
    final editable = categories.where((category) => !category.isDefault).toList();
    // 指定分类已删除时按「每次询问」处理，避免写入无效分类。
    final selected = editable.where((category) => category.id == target).firstOrNull;
    if (editable.isNotEmpty && selected == null) {
      return await showCampusSheet<bool>(
            context: context,
            builder: (_) => _CategoryPicker(
              service: service,
              mangaIds: {book.id},
              categories: editable,
              counts: {for (final id in book.categoryIds) id: 1},
              addToLibrary: true,
            ),
          ) ??
          false;
    }
    await workspace.setFavorite({book.id}, true, categoryIds: {if (selected != null) selected.id});
    service.refresh();
    if (context.mounted) showCampusToast(context, '已加入书架');
    return true;
  } catch (error, stack) {
    if (context.mounted) showMangaError(context, error, stack, message: '加入书架失败');
    return false;
  }
}

/// 默认分类由数据库推导。部分选中的分类保持原样，除非用户明确全选或全不选。
Future<bool> pickMangaCategories(BuildContext context, MangaService service, Map<int, Set<int>> categoriesByManga) async {
  if (categoriesByManga.isEmpty) return false;
  try {
    final categories = await service.workspace.categories();
    if (!context.mounted) return false;
    final editable = categories.where((c) => !c.isDefault).toList();
    if (editable.isEmpty) {
      await showCampusNotice(context, '还没有分类，请先在分类管理里新建');
      return false;
    }
    final counts = <int, int>{};
    for (final ids in categoriesByManga.values) {
      for (final id in ids) {
        counts[id] = (counts[id] ?? 0) + 1;
      }
    }
    final selected = categoriesByManga.keys.toSet();
    return await showCampusSheet<bool>(
          context: context,
          builder: (_) => _CategoryPicker(service: service, mangaIds: selected, categories: editable, counts: counts),
        ) ??
        false;
  } catch (error, stack) {
    if (context.mounted) showMangaError(context, error, stack);
    return false;
  }
}

class _CategoryPicker extends StatefulWidget {
  const _CategoryPicker({
    required this.service,
    required this.mangaIds,
    required this.categories,
    required this.counts,
    this.addToLibrary = false,
  });

  final MangaService service;
  final Set<int> mangaIds;
  final List<MangaCategory> categories;
  final Map<int, int> counts;
  final bool addToLibrary;

  @override
  State<_CategoryPicker> createState() => _CategoryPickerState();
}

class _CategoryPickerState extends State<_CategoryPicker> {
  final _changes = <int, bool>{};
  bool _saving = false;

  bool? _initial(int id) {
    final count = widget.counts[id] ?? 0;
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
    if (_saving) return;
    setState(() => _saving = true);
    final service = widget.service;
    try {
      if (widget.addToLibrary) {
        await service.workspace.setFavorite(widget.mangaIds, true, categoryIds: {
          for (final category in widget.categories)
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
      showCampusToast(context, widget.addToLibrary ? '已加入书架' : '分类已保存');
      Navigator.pop(context, true);
    } catch (error, stack) {
      if (!mounted) return;
      setState(() => _saving = false);
      showMangaError(context, error, stack);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: MangaSheet(
      title: '分配分类',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: widget.categories.length,
                itemBuilder: (context, index) {
                  final category = widget.categories[index];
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
                      onChanged: _saving ? null : (_) => _toggle(id),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: CampusGap.small),
            CampusToastAnchor(
              child: FilledButton(
                style: campusProminent,
                onPressed: _saving || (!widget.addToLibrary && _changes.isEmpty) ? null : _save,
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
}
