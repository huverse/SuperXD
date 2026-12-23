import 'dart:async';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

enum _Action { edit, toggle, delete }

class AnimeShieldPage extends StatefulWidget {
  const AnimeShieldPage({super.key, required this.workspace});

  final AnimeWorkspacePort workspace;

  @override
  State<AnimeShieldPage> createState() => _AnimeShieldPageState();
}

class _AnimeShieldPageState extends State<AnimeShieldPage> {
  List<AnimeShieldRule>? _rules;
  bool _loading = true;
  String? _pending;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!_loading) setState(() => _loading = true);
    try {
      final all = await widget.workspace.listShieldRules();
      // 新规则用时间有序的 UUID。更改屏蔽词或启停时不按更新时间重排。
      _rules = all.toList()..sort((a, b) => b.ruleId.compareTo(a.ruleId));
    } catch (error, stack) {
      _rules = null;
      campusLog('[Anime] action=read_shields errorType=${error.runtimeType}\n$stack');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _write(AnimeShieldRule item, {bool delete = false}) async {
    if (_pending != null) return;
    final rows = _rules!;
    final index = rows.indexWhere((other) => other.ruleId == item.ruleId);
    setState(() => _pending = item.ruleId);
    try {
      if (delete) {
        await widget.workspace.deleteShieldRule(item.ruleId);
      } else {
        await widget.workspace.saveShieldRule(item);
      }
      if (!mounted) return;
      final next = rows.toList();
      if (delete) {
        next.removeAt(index);
      } else if (index < 0) {
        next.insert(0, item);
      } else {
        next[index] = item;
      }
      _rules = next;
      if (index < 0) showCampusToast(context, '已添加屏蔽词');
    } catch (error, stack) {
      campusLog('[Anime] action=write_shield errorType=${error.runtimeType}\n$stack');
      if (!mounted) return;
      showCampusToast(context, '修改可能未完成，请核对屏蔽词');
      await _load();
    } finally {
      if (mounted) setState(() => _pending = null);
    }
  }

  static String _display(AnimeShieldRule item) => item.regex ? '/${item.pattern}/' : item.pattern;

  static bool _isRegex(String text) => text.length >= 2 && text.startsWith('/') && text.endsWith('/');

  Future<void> _edit([AnimeShieldRule? previous]) async {
    if (_pending != null || _rules == null) return;
    if (previous == null && _rules!.length >= AnimeDanmakuShield.maxRules) {
      showCampusToast(context, '最多添加 ${AnimeDanmakuShield.maxRules} 条屏蔽词');
      return;
    }
    final field = GlobalKey<FormFieldState<String>>();
    final value = await showCampusDialog<String>(
      context: context,
      builder: (dialog) {
        void submit() {
          if (ModalRoute.isCurrentOf(dialog) != true || !field.currentState!.validate()) return;
          Navigator.pop(dialog, field.currentState!.value!.trim());
        }

        return CampusGlassDialog(
          scrollable: true,
          title: Text(previous == null ? '添加屏蔽词' : '编辑屏蔽词'),
          content: Padding(
            padding: EdgeInsets.only(top: campusFieldGap(dialog)),
            child: TextFormField(
              key: field,
              initialValue: previous == null ? null : _display(previous),
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '屏蔽词',
                hintText: '关键词或 /正则/',
                errorMaxLines: 3,
              ),
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => submit(),
              validator: (input) {
                final text = input?.trim() ?? '';
                if (text.isEmpty) return '请输入屏蔽词';
                final length = text.length - (_isRegex(text) ? 2 : 0);
                if (length == 0 || length > AnimeDanmakuShield.maxLength) {
                  return '请填写 1 至 ${AnimeDanmakuShield.maxLength} 个字符';
                }
                final error = AnimeDanmakuShield([text]).errors.firstOrNull;
                if (error != null) return error;
                if (_rules!.any((r) => r.ruleId != previous?.ruleId && _display(r) == text)) {
                  return '已有此屏蔽词';
                }
                return null;
              },
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
            FilledButton(onPressed: submit, child: const Text('保存')),
          ],
        );
      },
    );
    if (value == null || !mounted) return;
    final regex = _isRegex(value);
    await _write(AnimeShieldRule(
      ruleId: previous?.ruleId ?? const Uuid().v7(),
      pattern: regex ? value.substring(1, value.length - 1) : value,
      regex: regex,
      enabled: previous?.enabled ?? true,
      updatedAt: DateTime.now().toUtc(),
    ));
  }

  Future<void> _manage(BuildContext anchor, AnimeShieldRule item) async {
    final action = await showCampusMenu(
      anchor,
      items: [
        CampusMenuItem(
          value: _Action.toggle,
          label: item.enabled ? '停用' : '启用',
          icon: item.enabled ? CampusIcons.pause : CampusIcons.resume,
        ),
        const CampusMenuItem(value: _Action.edit, label: '编辑', icon: CampusIcons.edit),
        const CampusMenuItem(value: _Action.delete, label: '删除', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (!mounted || action == null || _pending != null) return;
    switch (action) {
      case _Action.edit:
        await _edit(item);
      case _Action.toggle:
        if (!item.enabled && _rules!.where((r) => r.enabled).length >= AnimeDanmakuShield.maxRules) {
          showCampusToast(context, '最多启用 ${AnimeDanmakuShield.maxRules} 条屏蔽词');
          return;
        }
        await _write(AnimeShieldRule(
          ruleId: item.ruleId,
          pattern: item.pattern,
          regex: item.regex,
          enabled: !item.enabled,
          updatedAt: DateTime.now().toUtc(),
        ));
      case _Action.delete:
        final confirmed = await showCampusConfirm(
          context,
          title: '删除屏蔽词？',
          message: '将移除「${_display(item)}」。',
          action: '删除',
          destructive: true,
        );
        if (confirmed && mounted) await _write(item, delete: true);
    }
  }

  Widget _row(AnimeShieldRule item) {
    final style = Theme.of(context).textTheme;
    return CampusSurface(
      key: ValueKey(item.ruleId),
      padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.small, CampusGap.medium),
      child: Row(
        spacing: CampusGap.medium,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.tight,
              children: [
                Text(_display(item), style: style.titleMedium),
                Text(
                  item.enabled ? (item.regex ? '正则匹配' : '关键词匹配') : '已停用',
                  style: style.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
                ),
              ],
            ),
          ),
          Builder(
            builder: (anchor) => IconButton.filledTonal(
              tooltip: '管理屏蔽词',
              icon: _pending == item.ruleId
                  ? const CampusProgressRing(size: 30, child: CampusIcon(CampusIcons.manage))
                  : const CampusIcon(CampusIcons.manage),
              onPressed: _pending == null ? () => _manage(anchor, item) : null,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rules;
    return PopScope(
      canPop: _pending == null,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('弹幕屏蔽词'),
          actions: [
            CampusGlassCircleButton(
              size: 44,
              label: '添加屏蔽词',
              icon: const CampusIcon(CampusIcons.add),
              busy: _pending != null && rows != null && !rows.any((r) => r.ruleId == _pending),
              onPressed: !_loading && rows != null && _pending == null ? _edit : null,
            ),
          ],
        ),
        body: SafeArea(
          bottom: false,
          child: _loading
              ? const CampusLoading(label: '正在读取屏蔽词')
              : rows == null
              ? CampusLoadError(message: '无法读取屏蔽词', onRetry: _load)
              : rows.isEmpty
              ? const Center(child: Text('还没有屏蔽词'))
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: CampusScrollFade(
                      child: ListView.separated(
                        padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                        itemCount: rows.length,
                        itemBuilder: (_, index) => _row(rows[index]),
                        separatorBuilder: (_, _) => const SizedBox(height: CampusGap.small),
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
