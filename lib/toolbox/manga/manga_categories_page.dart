import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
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
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

class MangaCategoriesPage extends StatefulWidget {
  const MangaCategoriesPage({super.key, required this.service});

  final MangaService service;

  @override
  State<MangaCategoriesPage> createState() => _MangaCategoriesPageState();
}

enum _CategoryAction { rename, up, down, delete }

class _MangaCategoriesPageState extends State<MangaCategoriesPage> {
  Future<List<MangaCategory>>? _rows;
  int? _saving;

  Future<List<MangaCategory>> _read() async {
    try {
      return await widget.service.workspace.categories();
    } catch (error, stack) {
      campusLog(
        '[Manga] action=categories errorType=${error.runtimeType}\n$stack',
      );
      rethrow;
    }
  }

  Future<void> _write(int id, Future<void> Function() save) async {
    if (_saving != null) return;
    final service = widget.service;
    setState(() => _saving = id);
    try {
      await save();
      service.refresh();
      _rows = null;
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '分类未保存，请重试');
    } finally {
      if (mounted) setState(() => _saving = null);
    }
  }

  Future<void> _edit(
    List<MangaCategory> rows, [
    MangaCategory? category,
  ]) async {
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
                if (rows.any(
                  (row) => row.id != category?.id && row.name == value,
                )) {
                  return '这个分类已存在';
                }
                return null;
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(onPressed: save, child: const Text('保存')),
          ],
        );
      },
    );
    if (!mounted || name == null || name == category?.name) return;
    await _write(category?.id ?? 0, () async {
      if (category == null) {
        await widget.service.workspace.createCategory(name);
      } else {
        await widget.service.workspace.renameCategory(category.id, name);
      }
    });
  }

  Future<void> _menu(
    BuildContext anchor,
    List<MangaCategory> rows,
    int index,
  ) async {
    final category = rows[index];
    if (category.isDefault) return;
    final action = await showCampusMenu<_CategoryAction>(
      anchor,
      items: [
        const CampusMenuItem(
          value: _CategoryAction.rename,
          label: '重命名',
          icon: CampusIcons.edit,
        ),
        if (index > 0 && !rows[index - 1].isDefault)
          const CampusMenuItem(
            value: _CategoryAction.up,
            label: '上移',
            icon: CampusIcons.arrowUp,
          ),
        if (index + 1 < rows.length && !rows[index + 1].isDefault)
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
    if (!mounted || action == null) return;
    final workspace = widget.service.workspace;
    switch (action) {
      case _CategoryAction.rename:
        await _edit(rows, category);
      case _CategoryAction.up:
      case _CategoryAction.down:
        final delta = action == _CategoryAction.up ? -1 : 1;
        await _write(
          category.id,
          () => workspace.moveCategory(category.id, delta),
        );
      case _CategoryAction.delete:
        final agreed = await showCampusConfirm(
          context,
          title: '删除分类？',
          message: '删除「${category.name}」后，漫画和阅读记录都会保留。',
          action: '删除',
          destructive: true,
        );
        if (agreed && mounted) {
          await _write(
            category.id,
            () => workspace.deleteCategory(category.id),
          );
        }
    }
  }

  Widget _row(List<MangaCategory> rows, int index) {
    final category = rows[index];
    final editable = _saving == null && !category.isDefault;
    final muted = CampusPalette.of(context).onSurfaceVariant;
    return CampusSurface(
      key: ValueKey(category.id),
      margin: const EdgeInsets.only(bottom: CampusGap.small),
      padding: const EdgeInsets.fromLTRB(
        CampusGap.large,
        CampusGap.tight,
        CampusGap.tight,
        CampusGap.tight,
      ),
      onTap: editable ? () => _edit(rows, category) : null,
      child: Row(
        children: [
          CampusIcon(CampusIcons.tag, color: muted),
          const SizedBox(width: CampusGap.medium),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: CampusGap.small),
              child: BalancedText(category.name, style: Theme.of(context).textTheme.bodyLarge),
            ),
          ),
          if (category.isDefault)
            Padding(
              padding: const EdgeInsets.all(CampusGap.medium),
              child: Tooltip(
                message: '系统默认分类',
                child: CampusIcon(CampusIcons.lock, color: muted),
              ),
            )
          else
            Builder(
              builder: (anchor) => IconButton(
                tooltip: '分类操作',
                onPressed: editable ? () => _menu(anchor, rows, index) : null,
                icon: _saving == category.id
                    ? const CampusLoader(size: 24)
                    : const CampusIcon(CampusIcons.manage),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<MangaCategory>>(
    future: _rows ??= _read(),
    builder: (context, snapshot) {
      final rows = snapshot.data;
      final loading = snapshot.connectionState != ConnectionState.done;
      return Scaffold(
        appBar: AppBar(
          title: const Text('分类管理'),
          leading: IconButton(
            tooltip: '返回',
            onPressed: () => Navigator.pop(context),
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
                  onPressed: _saving == null && rows != null ? () => _edit(rows) : null,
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
                : rows == null
                ? const CampusLoading(label: '读取分类')
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: CampusReloadGuard(
                        loading: loading,
                        child: ListView.builder(
                          padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                          itemCount: rows.length,
                          itemBuilder: (context, index) => _row(rows, index),
                        ),
                      ),
                    ),
                  ),
          ),
        ),
      );
    },
  );
}
