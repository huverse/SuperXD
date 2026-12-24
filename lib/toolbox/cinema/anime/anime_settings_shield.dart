import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

enum _Action { select, paste, copy }

enum _Work { add, edit, toggle, remove, paste, copy }

class AnimeShieldPage extends StatefulWidget {
  const AnimeShieldPage({super.key, required this.workspace});

  final AnimeWorkspacePort workspace;

  @override
  State<AnimeShieldPage> createState() => _AnimeShieldPageState();
}

class _AnimeShieldPageState extends State<AnimeShieldPage> {
  final _search = TextEditingController();
  final _selected = <String>{};
  // 仅在页面存活时保存失败的输入。新增用 null，编辑按原编号隔离。
  final _edits = <String?, String>{};
  List<AnimeShieldRule> _unfinished = const [];
  List<AnimeShieldRule>? _rules;
  bool _loading = true;
  bool _selecting = false;
  _Work? _work;
  String? _toggleId;
  double? _progress;

  bool get _busy => _work != null;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  // 同一毫秒内生成的 UUID 仍有随机部分。导入与重新进入时使用相同的固定顺序。
  static int _byId(AnimeShieldRule a, AnimeShieldRule b) => b.ruleId.compareTo(a.ruleId);

  Future<void> _load() async {
    if (!_loading) setState(() => _loading = true);
    try {
      final all = await widget.workspace.listShieldRules();
      _rules = all.toList()..sort(_byId);
    } catch (error, stack) {
      _rules = null;
      campusLog('[Anime] action=read_shields errorType=${error.runtimeType}\n$stack');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _closeSelection() {
    _selecting = false;
    _selected.clear();
  }

  Future<void> _write(_Work work, List<AnimeShieldRule> changes) async {
    if (_busy || changes.isEmpty) return;
    final rows = _rules!;
    final delete = work == _Work.remove;
    setState(() {
      _work = work;
      if (work == _Work.toggle) _toggleId = changes.single.ruleId;
    });
    var done = 0;
    try {
      // 工作区逐条写入。删除必须走同一端口，以保留每个编号的删除标记。
      for (final item in changes) {
        if (delete) {
          await widget.workspace.deleteShieldRule(item.ruleId);
        } else {
          await widget.workspace.saveShieldRule(item);
        }
        if (!mounted) return;
        done++;
        if (done < changes.length) setState(() => _progress = done / changes.length);
      }
      if (delete) {
        for (final item in changes) {
          _edits.remove(item.ruleId);
        }
        rows.removeWhere((item) => _selected.contains(item.ruleId));
        showCampusToast(context, '已删除 $done 条屏蔽词');
        if (rows.isEmpty) _search.clear();
      } else if (work == _Work.add || work == _Work.paste) {
        rows
          ..addAll(changes)
          ..sort(_byId);
        _search.clear();
        showCampusToast(context, work == _Work.paste ? '已导入 $done 条屏蔽词' : '已添加屏蔽词');
      } else {
        rows[rows.indexWhere((item) => item.ruleId == changes.single.ruleId)] = changes.single;
      }
    } catch (error, stack) {
      campusLog(
        '[Anime] action=write_shield done=$done total=${changes.length} errorType=${error.runtimeType}\n$stack',
      );
      if (!mounted) return;
      if (work == _Work.paste) {
        _unfinished = changes.skip(done).toList();
      } else if (work == _Work.add || work == _Work.edit) {
        _edits[work == _Work.add ? null : changes.single.ruleId] = _display(changes.single);
      }
      await _load();
      if (!mounted) return;
      showCampusToast(context, done == 0 ? '修改可能未完成，核对屏蔽词' : '已完成 $done 条，核对剩余屏蔽词');
    } finally {
      if (mounted) {
        setState(() {
          _work = null;
          _toggleId = null;
          _progress = null;
          _closeSelection();
        });
      }
    }
  }

  static String _display(AnimeShieldRule item) => item.regex ? '/${item.pattern}/' : item.pattern;

  static bool _isRegex(String text) => text.length >= 2 && text.startsWith('/') && text.endsWith('/');

  static AnimeShieldRule _rule(String text, {String? id, bool enabled = true}) {
    final regex = _isRegex(text);
    return AnimeShieldRule(
      ruleId: id ?? const Uuid().v7(),
      pattern: regex ? text.substring(1, text.length - 1) : text,
      regex: regex,
      enabled: enabled,
      updatedAt: DateTime.now().toUtc(),
    );
  }

  static String? _invalid(AnimeShieldRule rule) {
    // 正则可匹配纯空格，但工作区反序列化要求 pattern 去除空白后非空。
    if (rule.pattern.trim().isEmpty) return '正则内容不能为空';
    if (rule.pattern.length > AnimeDanmakuShield.maxLength) {
      return '填写 1 至 ${AnimeDanmakuShield.maxLength} 个字符';
    }
    // 快照也会写入停用项。沿用同步领域对链接、凭据及正则的校验，避免一条记录阻断整个备份。
    try {
      AnimeSyncShield(
        ruleId: rule.ruleId,
        pattern: rule.pattern,
        regex: rule.regex,
        enabled: rule.enabled,
        updatedAt: rule.updatedAt,
      );
    } on FormatException {
      final error = AnimeDanmakuShield([_display(rule)]).errors.firstOrNull;
      return error?.replaceFirst('第 1 条', '') ?? '含链接或不支持同步的内容';
    }
    return null;
  }

  Future<String?> _input({
    required String title,
    required FormFieldValidator<String> validate,
    String? initial,
    bool multiline = false,
  }) {
    final field = GlobalKey<FormFieldState<String>>();
    return showCampusDialog<String>(
      context: context,
      builder: (dialog) {
        void submit() {
          if (ModalRoute.isCurrentOf(dialog) != true || !field.currentState!.validate()) return;
          Navigator.pop(dialog, field.currentState!.value!.trim());
        }

        return CampusGlassDialog(
          scrollable: true,
          title: Text(title),
          content: Padding(
            padding: EdgeInsets.only(top: campusFieldGap(dialog)),
            child: TextFormField(
              key: field,
              initialValue: initial,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              minLines: multiline ? 4 : 1,
              maxLines: multiline ? 8 : 1,
              decoration: InputDecoration(
                labelText: '屏蔽词',
                hintText: multiline ? '每行一个词或 /正则/' : '关键词或 /正则/',
                hintMaxLines: 2,
                errorMaxLines: 4,
                helperText: multiline ? '跳过已有的屏蔽词' : null,
                helperMaxLines: 2,
              ),
              textInputAction: multiline ? TextInputAction.newline : TextInputAction.done,
              onFieldSubmitted: multiline ? null : (_) => submit(),
              validator: validate,
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
            FilledButton(onPressed: submit, child: Text(multiline ? '导入' : '保存')),
          ],
        );
      },
    );
  }

  Future<void> _edit([AnimeShieldRule? previous]) async {
    if (_busy || _rules == null) return;
    if (previous == null && _rules!.length >= AnimeDanmakuShield.maxRules) {
      showCampusToast(context, '最多添加 ${AnimeDanmakuShield.maxRules} 条屏蔽词');
      return;
    }
    final draft = _edits.remove(previous?.ruleId);
    final saved = draft != null && _rules!.any((r) => _display(r) == draft);
    late AnimeShieldRule candidate;
    final value = await _input(
      title: previous == null ? '添加屏蔽词' : '编辑屏蔽词',
      initial: draft != null && !saved
          ? draft
          : previous == null
          ? null
          : _display(previous),
      validate: (input) {
        final text = input?.trim() ?? '';
        if (text.isEmpty) return '请输入屏蔽词';
        candidate = _rule(text, id: previous?.ruleId, enabled: previous?.enabled ?? true);
        final error = _invalid(candidate);
        if (error != null) return error;
        if (_rules!.any((r) => r.ruleId != previous?.ruleId && _display(r) == text)) {
          return '已有此屏蔽词';
        }
        return null;
      },
    );
    if (value == null || !mounted || (previous != null && _display(previous) == value)) return;
    await _write(previous == null ? _Work.add : _Work.edit, [candidate]);
  }

  // 文本交换只含启停和用户可见的规则，不信任外部编号、时间或删除状态。
  static const _on = '[启用] ';
  static const _off = '[停用] ';

  Future<void> _import() async {
    final existing = _rules!.map(_display).toSet();
    // 最后一笔报错时可能已经落库。回读核对后再展示未完成项，不自动重放。
    final pending = _unfinished.where((item) => !existing.contains(_display(item)));
    final initial = pending
        .map((item) {
          final text = _display(item);
          if (!item.enabled) return '$_off$text';
          return text.startsWith(_off) || text.startsWith(_on) ? '$_on$text' : text;
        })
        .join('\n');
    _unfinished = const [];
    final incoming = <String, AnimeShieldRule>{};
    final value = await _input(
      title: '导入屏蔽词',
      initial: initial,
      multiline: true,
      validate: (input) {
        incoming.clear();
        const limit = AnimeDanmakuShield.maxRules;
        // 为状态、正则分隔符和 CRLF 留出空间，拒绝超长输入，避免静默截断正则。
        if ((input?.length ?? 0) > limit * (AnimeDanmakuShield.maxLength + 10)) return '内容过长，分批导入';
        for (final (index, raw) in const LineSplitter().convert(input ?? '').indexed) {
          var text = raw.trim();
          if (text.isEmpty) continue;
          final enabled = !text.startsWith(_off);
          if (!enabled || text.startsWith(_on)) text = text.substring((enabled ? _on : _off).length).trim();
          if (existing.contains(text) || incoming.containsKey(text)) continue;
          if (incoming.length + _rules!.length >= limit) return '第 ${index + 1} 行超限，最多添加 $limit 条屏蔽词';
          // 空行和重复的行不写入，但校验错误仍定位到原文。
          final item = _rule(text, enabled: enabled);
          final error = _invalid(item);
          if (error != null) return '第 ${index + 1} 行$error';
          incoming[text] = item;
        }
        if (incoming.isEmpty) return input == null || input.trim().isEmpty ? '请输入屏蔽词' : '没有新的屏蔽词';
        return null;
      },
    );
    if (value == null || !mounted) return;
    await _write(_Work.paste, incoming.values.toList());
  }

  Future<void> _export() async {
    setState(() => _work = _Work.copy);
    try {
      final text = _rules!.map((item) => '${item.enabled ? _on : _off}${_display(item)}').join('\n');
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) showCampusToast(context, '已复制 ${_rules!.length} 条屏蔽词');
    } catch (error, stack) {
      campusLog('[Anime] action=export_shields errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '复制失败，再试一次');
    } finally {
      if (mounted) setState(() => _work = null);
    }
  }

  Future<void> _menu(BuildContext anchor) async {
    final action = await showCampusMenu(
      anchor,
      items: [
        if (_filtered(_rules!).isNotEmpty)
          const CampusMenuItem(value: _Action.select, label: '批量管理', icon: CampusIcons.selectMultiple),
        const CampusMenuItem(value: _Action.paste, label: '导入屏蔽词', icon: CampusIcons.paste),
        if (_rules!.isNotEmpty) const CampusMenuItem(value: _Action.copy, label: '导出到剪贴板', icon: CampusIcons.copy),
      ],
    );
    if (!mounted || action == null || _busy) return;
    switch (action) {
      case _Action.select:
        FocusManager.instance.primaryFocus?.unfocus();
        setState(() => _selecting = true);
      case _Action.paste:
        await _import();
      case _Action.copy:
        await _export();
    }
  }

  Future<void> _delete() async {
    if (_busy || _selected.isEmpty) return;
    final targets = _rules!.where((item) => _selected.contains(item.ruleId)).toList();
    final confirmed = await showCampusConfirm(
      context,
      title: '删除屏蔽词？',
      message: targets.length == 1 ? '将移除「${_display(targets.single)}」。' : '将移除选中的 ${targets.length} 条屏蔽词。',
      action: '删除',
      destructive: true,
    );
    if (confirmed && mounted) await _write(_Work.remove, targets);
  }

  void _toggle(AnimeShieldRule item) {
    if (_busy) return;
    if (!item.enabled && _rules!.where((r) => r.enabled).length >= AnimeDanmakuShield.maxRules) {
      showCampusToast(context, '最多启用 ${AnimeDanmakuShield.maxRules} 条屏蔽词');
      return;
    }
    final error = _invalid(item);
    if (error != null) {
      showCampusToast(context, error);
      return;
    }
    unawaited(
      _write(_Work.toggle, [
        AnimeShieldRule(
          ruleId: item.ruleId,
          pattern: item.pattern,
          regex: item.regex,
          enabled: !item.enabled,
          updatedAt: DateTime.now().toUtc(),
        ),
      ]),
    );
  }

  Widget _row(AnimeShieldRule item) {
    final style = Theme.of(context).textTheme;
    final selected = _selected.contains(item.ruleId);
    final title = BalancedText(_display(item), style: style.titleMedium);
    final subtitle = Text(
      item.enabled ? (item.regex ? '正则匹配' : '关键词匹配') : '已停用',
      style: style.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
    );
    return CampusSurface(
      key: ValueKey(item.ruleId),
      selected: selected,
      padding: EdgeInsets.zero,
      child: _selecting
          ? CheckboxListTile(
              title: title,
              subtitle: subtitle,
              value: selected,
              onChanged: _busy
                  ? null
                  : (value) => setState(() {
                      if (value == true) {
                        _selected.add(item.ruleId);
                      } else {
                        _selected.remove(item.ruleId);
                      }
                    }),
            )
          : CampusReloadGuard(
              loading: _busy,
              child: CampusSwitchTile(
                title: title,
                subtitle: subtitle,
                leading: _toggleId == item.ruleId
                    ? const CampusProgressRing(size: 24, child: SizedBox.shrink())
                    : CampusIcon(item.regex ? CampusIcons.sourceCode : CampusIcons.tag, size: 24),
                value: item.enabled,
                onChanged: (_) => _toggle(item),
              ),
            ),
    );
  }

  List<AnimeShieldRule> _filtered(List<AnimeShieldRule> rows) {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return rows;
    return rows.where((item) => _display(item).toLowerCase().contains(query)).toList();
  }

  Widget _body(List<AnimeShieldRule>? rows) {
    if (rows == null) return CampusLoadError(message: '无法读取屏蔽词', onRetry: _load);
    if (rows.isEmpty) {
      return const CampusIllustratedEmpty(icon: CampusIcons.shieldAlert, title: '还没有屏蔽词');
    }
    final visible = _filtered(rows);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(CampusGap.large),
          child: _selecting
              ? CheckboxListTile(
                  title: Text(_search.text.trim().isEmpty ? '全选' : '全选搜索结果'),
                  value: visible.isNotEmpty && visible.length == _selected.length,
                  onChanged: _busy || visible.isEmpty
                      ? null
                      : (all) => setState(() {
                          _selected.clear();
                          if (all == true) _selected.addAll(visible.map((item) => item.ruleId));
                        }),
                )
              : CampusSearchField(controller: _search, hint: '搜索屏蔽词', enabled: !_busy),
        ),
        Expanded(
          child: visible.isEmpty
              ? const CampusActivityEmpty(icon: CampusIcons.search, title: '没找到屏蔽词')
              : CampusScrollFade(
                  child: ListView.separated(
                    physics: const AlwaysScrollableScrollPhysics(),
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: campusScrollPadding(
                      context,
                      const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
                    ),
                    itemCount: visible.length,
                    itemBuilder: (_, index) => _row(visible[index]),
                    separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
                  ),
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rules;
    final ready = !_loading && rows != null && !_busy;
    return PopScope(
      canPop: !_busy && !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy && _selecting) setState(_closeSelection);
      },
      child: Scaffold(
        appBar: CampusModuleBar(
          title: Text(_selecting ? '已选 ${_selected.length} 条' : '弹幕屏蔽词'),
          closing: _selecting,
          actions: _selecting
              ? [
                  CampusGlassCircleButton(
                    size: 44,
                    label: '编辑屏蔽词',
                    icon: const CampusIcon(CampusIcons.edit),
                    busy: _work == _Work.edit,
                    onPressed: !ready || _selected.length != 1
                        ? null
                        : () => _edit(rows.firstWhere((item) => _selected.contains(item.ruleId))),
                  ),
                  CampusGlassCircleButton(
                    size: 44,
                    label: '删除选中项',
                    icon: CampusIcon(CampusIcons.delete, color: CampusPalette.of(context).danger),
                    busy: _work == _Work.remove,
                    progress: _progress,
                    onPressed: ready && _selected.isNotEmpty ? _delete : null,
                  ),
                ]
              : [
                  CampusGlassCircleButton(
                    size: 44,
                    label: '添加屏蔽词',
                    icon: const CampusIcon(CampusIcons.add),
                    busy: _work == _Work.add,
                    onPressed: ready ? _edit : null,
                  ),
                  if (_work == _Work.paste)
                    CampusGlassCircleButton(
                      size: 44,
                      label: '正在导入屏蔽词',
                      icon: const CampusIcon(CampusIcons.paste),
                      onPressed: null,
                      busy: true,
                      progress: _progress,
                    )
                  else
                    CampusMenuButton(label: '管理屏蔽词', busy: _work == _Work.copy, onOpen: ready ? _menu : null),
                ],
        ),
        body: SafeArea(
          bottom: false,
          child: AnimeContent(
            width: AnimeWidth.form,
            child: CampusGlassScope(
              mode: CampusGlassMode.off,
              capped: false,
              child: AnimeSkeleton.rows(
                loading: _loading,
                child: ListenableBuilder(listenable: _search, builder: (_, _) => _body(rows)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
