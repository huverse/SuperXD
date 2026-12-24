import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

enum _Action { rename, delete }

class AnimeFollowGroupSheet extends StatelessWidget {
  const AnimeFollowGroupSheet._(this.service, {required this.picking});

  final AnimeService service;
  final bool picking;

  /// 空串表示移出分组。取消时不改动任何条目。
  static Future<String?> pick(BuildContext context, AnimeService service) =>
      service.pushSheet<String>(context, (_) => AnimeFollowGroupSheet._(service, picking: true));

  static Future<void> manage(BuildContext context, AnimeService service) =>
      service.pushSheet<void>(context, (_) => AnimeFollowGroupSheet._(service, picking: false));

  Future<void> _edit(BuildContext context, [String? from]) async {
    final result = await service.pushSheet<String>(context, (_) => _GroupEditor(service, from: from, picking: picking));
    if (result == null || !context.mounted || ModalRoute.isCurrentOf(context) != true) return;
    if (picking) {
      Navigator.pop(context, result);
    } else if (from != result) {
      showCampusToast(context, from == null ? '已新建分组' : '已更新分组');
    }
  }

  Future<void> _menu(BuildContext context, BuildContext anchor, String name) async {
    final action = await showCampusMenu(
      anchor,
      items: const [
        CampusMenuItem(value: _Action.rename, label: '改名', icon: CampusIcons.edit),
        CampusMenuItem(value: _Action.delete, label: '删除分组', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (!context.mounted || action == null) return;
    if (action == _Action.rename) return _edit(context, name);
    final confirmed = await showCampusConfirm(
      context,
      title: '删除分组？',
      message: '「$name」里的番剧会移到未分组，追番和观看记录都会保留。',
      action: '删除',
      destructive: true,
    );
    if (!confirmed || !context.mounted || ModalRoute.isCurrentOf(context) != true) return;
    final ok = await service.deleteFollowGroup(name);
    if (context.mounted) showCampusToast(context, ok ? '已删除分组' : '删除可能未完成，核对分组后再试');
  }

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    child: ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final groups = service.followGroups;
        return Padding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: Text(picking ? '移到分组' : '管理分组', style: Theme.of(context).textTheme.titleLarge)),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.maybePop(context),
                    icon: const CampusIcon(CampusIcons.close),
                  ),
                ],
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: groups.length + (picking ? 1 : 0),
                  itemBuilder: (_, index) {
                    if (picking && index == 0) {
                      return CampusSettingRow(
                        title: '未分组',
                        icon: CampusIcons.folder,
                        onTap: () => Navigator.pop(context, ''),
                      );
                    }
                    final group = groups[index - (picking ? 1 : 0)];
                    return CampusSettingRow(
                      key: ValueKey(group.name),
                      title: group.name,
                      icon: CampusIcons.folder,
                      status: '${group.count} 部',
                      onTap: picking ? () => Navigator.pop(context, group.name) : null,
                      trailing: picking
                          ? null
                          : Builder(
                              builder: (anchor) => IconButton(
                                tooltip: '管理分组「${group.name}」',
                                onPressed: service.busy ? null : () => _menu(context, anchor, group.name),
                                icon: const CampusIcon(CampusIcons.manage),
                              ),
                            ),
                    );
                  },
                ),
              ),
              CampusToastAnchor(
                child: FilledButton.icon(
                  style: campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(48, 52))),
                  onPressed: service.busy ? null : () => _edit(context),
                  icon: const CampusIcon(CampusIcons.add),
                  label: const Text('新建分组'),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// 分组名保存在追番条目上。单独新建时选一部追番，批量入口直接沿用已有选择。
class _GroupEditor extends StatefulWidget {
  const _GroupEditor(this.service, {required this.from, required this.picking});

  final AnimeService service;
  final String? from;
  final bool picking;

  @override
  State<_GroupEditor> createState() => _GroupEditorState();
}

class _GroupEditorState extends State<_GroupEditor> {
  final _name = GlobalKey<FormFieldState<String>>();
  final _items = <AnimeFollowRecord>[];
  bool _more = true, _loading = false, _failed = false, _saving = false;
  String? _subjectId;

  AnimeService get service => widget.service;
  bool get _chooseSubject => !widget.picking && widget.from == null;
  late final int _generation;

  @override
  void initState() {
    super.initState();
    _generation = service.dataGeneration;
    if (_chooseSubject) _load();
  }

  Future<void> _load() async {
    if (_loading || !_more) return;
    setState(() => _loading = true);
    try {
      final page = await readAnimeShelfPage(
        (offset, limit) =>
            service.workspace.listFollows(AnimeFollowQuery(offset: offset, limit: limit, sort: AnimeFollowSort.title)),
        _items.length,
        AnimeShelf.pageSize,
      );
      if (!mounted || _generation != service.dataGeneration) return;
      _items.addAll(page.items);
      _more = page.hasMore;
      _failed = false;
    } catch (error, stack) {
      campusLog('[Anime] action=group_candidates errorType=${error.runtimeType}\n$stack');
      _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _submit() async {
    if (_saving || _generation != service.dataGeneration || ModalRoute.isCurrentOf(context) != true) return;
    if (!_name.currentState!.validate()) return;
    if (_chooseSubject && _subjectId == null) {
      showCampusToast(context, '选择一部追番加入新分组');
      return;
    }
    FocusScope.of(context).unfocus();
    final name = _name.currentState!.value!.trim();
    final from = widget.from;
    if (widget.picking || name == from) {
      Navigator.pop(context, name);
      return;
    }
    if (from != null && service.followGroups.any((group) => group.name == name)) {
      final merge = await showCampusConfirm(context, title: '合并分组？', message: '「$from」里的番剧会全部移到「$name」。', action: '合并');
      if (!merge || !mounted || ModalRoute.isCurrentOf(context) != true) return;
    }
    setState(() => _saving = true);
    final ok = from == null
        ? (await service.updateFollows({_subjectId!}, (row) => row.copyWith(customGroup: name))).done == 1
        : await service.renameFollowGroup(from, name);
    if (!mounted) return;
    setState(() => _saving = false);
    if (!ok) {
      showCampusToast(context, '保存可能未完成，核对分组后再试');
    } else if (ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, name);
    }
  }

  Widget _subjects() => SliverList.builder(
    itemCount: _items.length + (_more || _items.isEmpty ? 1 : 0),
    itemBuilder: (context, index) {
      if (index == _items.length) {
        if (_loading) return const CampusLoading(label: '读取追番', inline: true);
        if (!_more) return const BalancedText('先添加追番，再创建分组');
        return TextButton.icon(
          onPressed: _load,
          icon: const CampusIcon(CampusIcons.sync),
          label: Text(_failed ? '读取追番失败，重试' : '加载更多'),
        );
      }
      final row = _items[index];
      final selected = row.subjectId == _subjectId;
      return Semantics(
        selected: selected,
        child: ListTile(
          selected: selected,
          selectedTileColor: CampusPalette.of(context).selectedFill,
          leading: CampusIcon(selected ? CampusIcons.folder : CampusIcons.follow),
          title: Text(row.subject?.displayTitle ?? '未知番剧', maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: BalancedText(row.customGroup.isEmpty ? '未分组' : row.customGroup),
          onTap: _saving ? null : () => setState(() => _subjectId = row.subjectId),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: CampusSheetPanel(
      initialMaxFraction: .78,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(widget.from == null ? '新建分组' : '分组改名', style: Theme.of(context).textTheme.titleLarge),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: _saving ? null : () => Navigator.maybePop(context),
                  icon: const CampusIcon(CampusIcons.close),
                ),
              ],
            ),
            Flexible(
              child: CustomScrollView(
                shrinkWrap: true,
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.only(top: campusFieldGap(context), bottom: CampusGap.medium),
                      child: TextFormField(
                        key: _name,
                        readOnly: _saving,
                        autofocus: true,
                        initialValue: widget.from,
                        decoration: const InputDecoration(labelText: '分组名称', errorMaxLines: 2),
                        textInputAction: TextInputAction.done,
                        onFieldSubmitted: (_) => _submit(),
                        validator: (input) {
                          final name = input?.trim() ?? '';
                          if (name.isEmpty) return '输入分组名称';
                          if (widget.from == null && service.followGroups.any((group) => group.name == name)) {
                            return '分组已存在';
                          }
                          return null;
                        },
                      ),
                    ),
                  ),
                  if (_chooseSubject) ...[const SliverToBoxAdapter(child: BalancedText('选择一部追番加入新分组')), _subjects()],
                ],
              ),
            ),
            CampusToastAnchor(
              child: FilledButton(
                style: campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(48, 52))),
                onPressed: _saving ? null : _submit,
                child: CampusBusyContent(
                  busy: _saving,
                  label: widget.from == null ? '新建' : '保存',
                  busyLabel: '保存中',
                  icon: const CampusIcon(CampusIcons.check),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
