import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_paste_button.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_repo.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_review.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_editor_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

class AnimeExtensionsPage extends StatefulWidget {
  const AnimeExtensionsPage({
    super.key,
    required this.service,
    this.initialLink,
    this.canContinue,
    this.initialTab = AnimeExtensionsTab.installed,
  });
  final AnimeService service;
  final AnimeExtensionsTab initialTab;
  final AnimeAddRepoLink? initialLink;
  final bool Function()? canContinue;

  @override
  State<AnimeExtensionsPage> createState() => _AnimeExtensionsPageState();
}

enum _Action { permissions, edit, copy, rollback, uninstall, pin, moveUp, moveDown }
enum _Batch { select, all, enable, disable, done }
typedef _Update = ({String repoId, AnimeExtensionOffer offer});

class _AnimeExtensionsPageState extends State<AnimeExtensionsPage> {
  late AnimeExtensionsTab _tab = widget.initialTab;
  final _search = TextEditingController();
  final _selection = <String>{};
  final _expanded = <String>{};
  final _catalogs = <String, List<AnimeExtensionOffer>>{};
  final _unavailable = <String>{};
  List<AnimePluginRepo> _repos = const [];
  Map<String, AnimeExtensionItem> _installed = const {};
  String? _operation;
  String _query = '';
  bool _selecting = false;
  bool _failed = false;
  bool _loaded = false;
  int _done = 0, _total = 0;
  late final int _generation;

  bool get _busy => _operation != null;
  bool _isCurrent() => mounted && widget.service.dataGeneration == _generation;
  bool get _available => widget.service.ports.extensions != null;
  AnimeExtensionsPort get _port => widget.service.ports.extensions!;

  @override
  void initState() {
    super.initState();
    _generation = widget.service.dataGeneration;
    _search.addListener(_filter);
    if (_available) {
      final link = widget.initialLink;
      if (link != null) _tab = AnimeExtensionsTab.repositories;
      unawaited(_initialize(link));
    } else if (_tab == AnimeExtensionsTab.installed) {
      _tab = AnimeExtensionsTab.rules;
    }
  }

  Future<void> _initialize(AnimeAddRepoLink? link) async {
    await _reload();
    if (link == null || !mounted || _failed) return;
    await waitForCampusRouteSettle(context);
    if (!mounted || _busy || _tab != AnimeExtensionsTab.repositories ||
        ModalRoute.isCurrentOf(context) != true || !_canAdd()) {
      return;
    }
    await _addRepo(link: link);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _filter() {
    final query = _search.text.trim().toLowerCase();
    if (_query == query) return;
    setState(() {
      _query = query;
      _selection.clear();
    });
  }

  void _finishSelection() {
    _selection.clear();
    _selecting = false;
  }

  void _selectTab(AnimeExtensionsTab tab) {
    if (_busy || tab == _tab) return;
    FocusScope.of(context).unfocus();
    _search.clear();
    setState(() {
      _finishSelection();
      _tab = tab;
    });
    if (_available && tab == AnimeExtensionsTab.repositories && !_loaded) unawaited(_reload());
  }

  void _log(String action, Object error, StackTrace stack) =>
      campusLog('[AnimeExtensions] action=$action errorType=${error.runtimeType}\n$stack');

  Future<void> _readCatalog(String id, {bool reportFailure = false}) async {
    try {
      final offers = (await _port.catalog(id)).toList()..sort((a, b) => a.id.compareTo(b.id));
      _catalogs[id] = offers;
      _unavailable.remove(id);
    } catch (error, stack) {
      _catalogs.remove(id);
      _unavailable.add(id);
      if (reportFailure) rethrow;
      _log('catalog', error, stack);
    }
  }

  Future<void> _reload({bool refreshCatalogs = false}) async {
    if (!_isCurrent()) return;
    if (!_busy) setState(() => _operation = 'read');
    try {
      final sources = await _port.installedSources();
      if (!_isCurrent()) return;
      if (_tab == AnimeExtensionsTab.repositories && (!_loaded || refreshCatalogs)) {
        _repos = (await widget.service.workspace.listPluginRepos()).toList()
          ..sort((a, b) => a.repoId.compareTo(b.repoId));
        _catalogs.clear();
        _unavailable.clear();
        // 只读本机已验签的目录。显式点刷新才访问仓库。
        for (final repo in _repos) {
          if (!_isCurrent()) return;
          await _readCatalog(repo.repoId);
        }
        _loaded = true;
      }
      _installed = {for (final source in sources) source.id: source};
      _failed = false;
    } catch (error, stack) {
      _log('read', error, stack);
      _failed = true;
    } finally {
      if (mounted) {
        setState(() {
          _operation = null;
          _finishSelection();
          _total = _done = 0;
        });
      }
    }
  }

  // 即使写入只成功了一部分，也从工作区重读后再放开下一次操作。
  Future<void> _change(
    String key,
    Future<void> Function() write, {
    required String success,
    required String failure,
    String Function()? completion,
    bool refreshCatalogs = false,
    AnimeSourceExpectation? expected,
  }) async {
    if (_busy || !_isCurrent()) return;
    setState(() => _operation = key);
    var result = success;
    try {
      if (expected != null) expected.verify(await _port.installedSources());
      if (!_isCurrent()) return;
      await write();
      if (completion != null) result = completion();
    } on AnimeSourceChanged {
      result = '来源已变化，请重新核对';
    } catch (error, stack) {
      _log('change', error, stack);
      result = failure;
    }
    if (!_isCurrent()) {
      if (mounted) setState(() => _operation = null);
      return;
    }
    await _reload(refreshCatalogs: refreshCatalogs);
    if (mounted && _isCurrent()) showCampusToast(context, result);
  }

  List<AnimeExtensionItem> get _matching => [
    for (final item in _installed.values)
      if ((_tab != AnimeExtensionsTab.rules || item.isKazumi) &&
          [item.id, item.name, ?item.repoId].any((text) => text.toLowerCase().contains(_query)))
        item,
  ];

  Future<void> _batch(BuildContext anchor) async {
    final targets = _matching.where((e) => e.canEnable || e.enabled).toList();
    final all = targets.isNotEmpty && targets.every((e) => _selection.contains(e.id));
    final selected = targets.where((e) => _selection.contains(e.id)).toList();
    final action = await showCampusMenu<_Batch>(
      anchor,
      items: [
        if (!_selecting)
          const CampusMenuItem(value: _Batch.select, label: '批量管理', icon: CampusIcons.selectMultiple)
        else ...[
          if (targets.isNotEmpty)
            CampusMenuItem(value: _Batch.all, label: all ? '取消全选' : '全选', icon: CampusIcons.selectMultiple),
          if (selected.any((e) => !e.enabled))
            const CampusMenuItem(value: _Batch.enable, label: '批量启用', icon: CampusIcons.resume),
          if (selected.any((e) => e.enabled))
            const CampusMenuItem(value: _Batch.disable, label: '批量停用', icon: CampusIcons.pause),
          const CampusMenuItem(value: _Batch.done, label: '退出多选', icon: CampusIcons.close),
        ],
      ],
    );
    if (!mounted || _busy || action == null) return;
    switch (action) {
      case _Batch.select:
        setState(() => _selecting = true);
      case _Batch.done:
        setState(_finishSelection);
      case _Batch.all:
        setState(() {
          _selection.clear();
          if (!all) _selection.addAll(targets.map((item) => item.id));
        });
      case _Batch.enable:
      case _Batch.disable:
        final enable = action == _Batch.enable;
        await _toggle(selected.where((row) => row.enabled != enable).toList(), enable, batch: true);
    }
  }

  Future<void> _toggle(List<AnimeExtensionItem> rows, bool enabled, {bool batch = false}) async {
    if (_busy || rows.isEmpty) return;
    final expected = AnimeSourceExpectation.items(rows);
    final verb = enabled ? '启用' : '停用';
    final proceed = await showCampusConfirm(
      context,
      title: batch ? '$verb ${rows.length} 个来源？' : '确认$verb来源？',
      message: [
        if (enabled) '搜索词会发往所选来源。' else '该来源正在进行的请求会中断。',
        for (final row in rows)
          if (enabled) '${row.name}\n${animeExtensionPermissions(row)}' else row.name,
      ].join('\n\n'),
      action: '确认$verb',
    );
    if (!mounted || !proceed) return;
    await _change(
      batch ? 'batch' : 'toggle:${rows.single.id}',
      () => _port.setEnabledAll(rows.map((row) => row.id), enabled, expected: expected),
      expected: expected,
      success: '已$verb ${rows.length} 个来源',
      failure: '$verb未全部完成，请核对列表',
    );
  }

  Future<void> _review(AnimeExtensionItem item) async {
    final expected = AnimeSourceExpectation.items([item]);
    if (!await confirmAnimeUpgrade(context, item) || !mounted) return;
    await _change(
      'approve:${item.id}',
      () => _port.approvePending(item.id, expectedSha256: item.pending!.sha256, expected: expected),
      expected: expected,
      success: '已批准更新',
      failure: '批准失败，请核对待审版本',
    );
  }

  Future<void> _actions(BuildContext anchor, AnimeExtensionItem item) async {
    final ids = _installed.keys.toList();
    final index = ids.indexOf(item.id);
    bool canMove(int to) => _tab == AnimeExtensionsTab.installed && _query.isEmpty &&
        to >= 0 && to < ids.length && _installed[ids[to]]!.pinned == item.pinned;
    final action = await showCampusMenu<_Action>(
      anchor,
      items: [
        const CampusMenuItem(value: _Action.permissions, label: '查看权限', icon: CampusIcons.privacy),
        if (item.isKazumi) ...[
          const CampusMenuItem(value: _Action.edit, label: '编辑规则', icon: CampusIcons.edit),
          const CampusMenuItem(value: _Action.copy, label: '分享规则', icon: CampusIcons.share),
        ],
        if (item.canRollback)
          const CampusMenuItem(value: _Action.rollback, label: '回滚上版', icon: CampusIcons.restore),
        CampusMenuItem(
          value: _Action.pin,
          label: item.pinned ? '取消置顶' : '置顶来源',
          icon: item.pinned ? CampusIcons.unpin : CampusIcons.pin,
        ),
        if (canMove(index - 1))
          const CampusMenuItem(value: _Action.moveUp, label: '上移来源', icon: CampusIcons.collapse),
        if (canMove(index + 1))
          const CampusMenuItem(value: _Action.moveDown, label: '下移来源', icon: CampusIcons.expand),
        const CampusMenuItem(value: _Action.uninstall, label: '删除来源', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (action == null || _busy || !mounted) return;
    switch (action) {
      case _Action.pin:
        await _change(
          'manage:${item.id}',
          () => _port.pinSource(item.id, !item.pinned),
          success: item.pinned ? '已取消置顶' : '已置顶来源',
          failure: '置顶设置失败，请核对列表',
        );
      case _Action.moveUp:
      case _Action.moveDown:
        ids.removeAt(index);
        ids.insert(action == _Action.moveUp ? index - 1 : index + 1, item.id);
        await _change(
          'manage:${item.id}',
          () => _port.setSourceOrder(ids),
          success: '已调整顺序',
          failure: '调整失败，请核对列表',
        );
      case _Action.permissions:
        await showCampusNotice(context, '${item.name}\n${animeExtensionPermissions(item)}', title: '来源权限');
      case _Action.edit:
        await _edit(item.rule);
      case _Action.copy:
        try {
          if (await copyAnimeRule(context, item.rule!) && mounted) {
            showCampusToast(context, '已复制脱敏的 kazumi:// 链接');
          }
        } catch (error, stack) {
          _log('copy', error, stack);
          if (mounted) showCampusToast(context, '未能复制规则');
        }
      case _Action.uninstall:
      case _Action.rollback:
        final remove = action == _Action.uninstall;
        final expected = AnimeSourceExpectation.items([item]);
        final confirmed = await showCampusConfirm(
          context,
          title: remove ? '删除来源？' : '回滚上版？',
          message: remove
              ? '将删除本机的「${item.name}」、版本和授权。'
              : '「${item.name}」将切换到上个版本，丢弃待审更新。权限扩大时自动停用。',
          action: remove ? '删除' : '回滚',
          destructive: true,
        );
        if (!confirmed || !mounted) return;
        await _change(
          'manage:${item.id}',
          () => remove ? _port.uninstall(item.id, expected: expected) : _port.rollback(item.id, expected: expected),
          expected: expected,
          success: remove ? '已删除来源' : '已回滚上版',
          failure: remove ? '删除失败，请核对列表' : '没有可回滚的版本',
        );
    }
  }

  Future<bool> _import(BuildContext owner, {String? input, bool editing = false}) async {
    if (_busy) return false;
    setState(() => _operation = 'import');
    var applied = false;
    var saving = false;
    try {
      final raw = input ?? await pickAnimeRuleFile();
      if (!mounted || !owner.mounted || raw == null) return false;
      // 仅具备本机端口时仍可检查单条草稿并导出，不把规则元数据当作可运行的扩展。
      if (!_available) {
        final draft = await animeRuleDraft(raw);
        if (!mounted) return false;
        if (draft == null) {
          showCampusToast(context, '草稿模式每次只能打开一条规则');
        } else {
          await _edit(draft);
        }
        return false;
      }
      final expected = await confirmAnimeImport(owner, raw, _installed.values, editing: editing);
      if (!_isCurrent() || !owner.mounted || expected == null) return false;
      saving = true;
      expected.verify(await _port.installedSources());
      if (!_isCurrent() || !owner.mounted) return false;
      final ids = await _port.importKazumi(raw, expected: expected);
      if (!_isCurrent()) return false;
      applied = true;
      if (owner.mounted && !editing) showCampusToast(owner, '已导入 ${ids.length} 条规则，默认停用');
    } on AnimeSourceChanged {
      if (owner.mounted) showCampusToast(owner, '同名规则已变化，请重新核对');
    } catch (error, stack) {
      _log('import', error, stack);
      if (owner.mounted) {
        showCampusToast(owner, saving ? '保存失败，请核对规则和容量' : '请检查规则格式，文件上限为 2 MiB');
      }
    } finally {
      if (mounted) {
        if (saving) {
          await _reload();
        } else {
          setState(() => _operation = null);
        }
      }
    }
    return applied;
  }

  Future<void> _edit([AnimeKazumiRule? rule]) async {
    await widget.service.pushPage(context, CampusPageRoute<bool>(
      builder: (_) => AnimeRuleEditorPage(
        service: widget.service,
        initialRule: rule,
        exportOnly: !_available,
        onSave: _available
            ? (owner, draft) => _import(owner, input: jsonEncode(draft.toJson()), editing: true)
            : copyAnimeRule,
      ),
    ));
  }

  bool _canAdd() => _isCurrent() && (widget.canContinue?.call() ?? true);

  Future<void> _addRepo({AnimeAddRepoLink? link}) async {
    final submission = await showAnimeAddRepoSheet(context, link: link);
    if (submission == null || !mounted || _busy || !_canAdd()) return;
    final repo = submission.repo;
    if (_repos.any((old) => old.repoId == repo.repoId)) {
      showCampusToast(context, '已存在同名仓库，请核对仓库 ID');
      return;
    }
    await _change(
      'add',
      () async {
        await _port.fetchRepository(
          repo,
          keyId: submission.keyId.isEmpty ? null : submission.keyId,
          adding: true,
          isCurrent: _canAdd,
        );
        if (_canAdd()) _expanded.add(repo.repoId);
      },
      success: '已添加签名仓库',
      failure: '添加失败，请核对仓库签名、地址和网络',
      refreshCatalogs: true,
    );
  }

  Future<void> _refresh(AnimePluginRepo repo) async {
    final confirmed = await showCampusConfirm(
      context,
      title: '刷新签名仓库？',
      message: '将访问 ${repo.url.host}，核对签名并停用已撤回的版本。',
      action: '刷新',
    );
    if (!confirmed || !mounted) return;
    await _change(
      'repo:${repo.repoId}',
      () async {
        await _port.fetchRepository(repo, isCurrent: _isCurrent);
        if (!_isCurrent()) return;
        await _readCatalog(repo.repoId, reportFailure: true);
        _expanded.add(repo.repoId);
      },
      success: '目录已刷新',
      failure: '刷新失败，请核对签名和网络',
    );
  }

  Future<void> _repoActions(BuildContext anchor) async {
    final active = _repos.where((repo) => repo.enabled && repo.trust != AnimeExtensionTrust.userImported);
    final choice = await showCampusMenu<String>(
      anchor,
      items: [
        if (active.isNotEmpty)
          const CampusMenuItem(value: '', label: '刷新全部仓库', icon: CampusIcons.sync),
        for (final repo in _repos)
          CampusMenuItem(value: repo.repoId, label: '移除${repo.name}', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (!mounted || _busy || choice == null) return;
    if (choice.isNotEmpty) {
      final repo = _repos.where((item) => item.repoId == choice).firstOrNull;
      if (repo == null) return;
      final confirmed = await showCampusConfirm(
        context,
        title: '移除${repo.name}？',
        message: '保留已安装的扩展，停用相关来源并清除待审版本。',
        action: '移除',
        destructive: true,
      );
      if (!confirmed) return;
      await _change(
        'repos',
        () => _port.removePluginRepo(choice, expected: repo),
        success: '已移除仓库',
        failure: '移除失败，请核对仓库列表',
        refreshCatalogs: true,
      );
      return;
    }
    final confirmed = await showCampusConfirm(
      context,
      title: '刷新全部仓库？',
      message: '将访问已启用的仓库并停用撤回版本。\n${active.map((repo) => repo.url.host).join('\n')}',
      action: '刷新',
    );
    if (!confirmed) return;
    var refreshed = 0;
    await _change(
      'repos',
      () async {
        final result = await _port.refreshAllRepos(isCurrent: _isCurrent, expected: active);
        refreshed = result.values.where((s) => s == AnimeRepoRefreshStatus.refreshed).length;
      },
      success: '仓库已刷新',
      completion: () => '已刷新 $refreshed / ${active.length} 个仓库',
      failure: '刷新失败，请核对签名和网络',
      refreshCatalogs: true,
    );
  }

  bool _upgradable(String repoId, AnimeExtensionOffer offer) {
    final old = _installed[offer.id];
    return old?.repoId == repoId && offer.compatible &&
        offer.version > (old?.pending?.version ?? old?.current?.version ?? 0);
  }

  Future<void> _install(List<_Update> items, {bool batch = false}) async {
    final expected = {
      for (final row in items) row.offer.id: AnimeSourceExpectation.install(row.offer.id, _installed[row.offer.id]),
    };
    final fresh = !batch && !_installed.containsKey(items.single.offer.id);
    final verb = fresh ? '安装' : '更新';
    final confirmed = await showCampusConfirm(
      context,
      title: batch ? '更新 ${items.length} 个扩展？' : '确认$verb扩展？',
      message: [
        if (fresh) '安装后默认停用，需单独授权。' else '权限扩大的更新需另外批准。',
        for (final row in items) '${row.offer.id} v${row.offer.version}\n${row.offer.url.host}',
      ].join('\n\n'),
      action: '确认$verb',
    );
    if (!mounted || !confirmed) return;
    await _change(
      batch ? 'all' : 'offer:${items.single.offer.id}',
      () async {
        final current = await _port.installedSources();
        for (final target in expected.values) {
          target.verify(current);
        }
        if (!_isCurrent()) return;
        if (batch) setState(() => _total = items.length);
        for (final row in items) {
          if (!_isCurrent()) return;
          await _port.install(row.repoId, row.offer, expected: expected[row.offer.id]!);
          if (batch && mounted) setState(() => _done++);
        }
      },
      success: fresh ? '已安装，请在「已安装」中授权' : '更新已下载，请核对待审权限',
      failure: '$verb未完成，请核对版本和网络',
    );
  }

  Widget _icon(String operation, IconData icon) => _operation == operation
      ? CampusProgressRing(
          size: 24,
          progress: _total == 0 ? null : _done / _total,
          child: CampusIcon(icon, size: 16),
        )
      : CampusIcon(icon, size: 20);

  Widget _item(AnimeExtensionItem item) {
    final colors = CampusPalette.of(context);
    final selected = _selection.contains(item.id);
    final version = item.current?.version.toString() ?? item.rule?.version ?? '';
    final fallback = CampusIcon(item.isKazumi ? CampusIcons.sourceCode : CampusIcons.puzzle, color: colors.primary);
    final status = item.revoked ? '已撤回或损坏' : !item.canEnable ? '版本不兼容' : item.enabled ? '已启用' : '已停用';
    final icon = item.icon;
    final canSelect = item.canEnable || item.enabled;
    void toggle() => setState(() => selected ? _selection.remove(item.id) : _selection.add(item.id));
    return CampusSurface(
      key: ValueKey(item.id),
      selected: _selecting && selected,
      onTap: _selecting && canSelect && !_busy ? toggle : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            spacing: CampusGap.medium,
            children: [
              if (icon == null) fallback else ClipRRect(
                borderRadius: BorderRadius.circular(CampusGap.small),
                child: Image.memory(icon, width: 36, height: 36, cacheWidth: 96, errorBuilder: (_, _, _) => fallback),
              ),
              Expanded(child: Text(item.name, style: Theme.of(context).textTheme.titleMedium)),
              if (_selecting)
                IconButton(
                  tooltip: '${selected ? '取消选择' : '选择'}${item.name}',
                  onPressed: canSelect && !_busy ? toggle : null,
                  icon: CampusIcon(selected ? CampusIcons.success : CampusIcons.selectMultiple),
                )
              else Builder(
                builder: (anchor) => IconButton(
                  tooltip: '管理${item.name}',
                  onPressed: _busy ? null : () => _actions(anchor, item),
                  icon: _icon('manage:${item.id}', CampusIcons.manage),
                ),
              ),
            ],
          ),
          DotSeparatedText(
            [
              if (item.pinned) '已置顶',
              item.isKazumi ? 'Kazumi' : item.repoId ?? '签名扩展',
              if (version.isNotEmpty) 'v$version',
              status,
            ].join(' · '),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
          ),
          if (!_selecting && (canSelect || item.pending != null))
            Padding(
              padding: const EdgeInsets.only(top: CampusGap.small),
              child: Wrap(
                spacing: CampusGap.small,
                runSpacing: CampusGap.small,
                children: [
                  if (canSelect)
                    FilledButton.tonalIcon(
                      onPressed: _busy ? null : () => _toggle([item], !item.enabled),
                      icon: _icon('toggle:${item.id}', item.enabled ? CampusIcons.pause : CampusIcons.resume),
                      label: Text(item.enabled ? '停用' : '启用'),
                    ),
                  if (item.pending != null)
                    FilledButton.icon(
                      onPressed: _busy ? null : () => _review(item),
                      icon: _icon('approve:${item.id}', CampusIcons.shieldAlert),
                      label: const Text('待审权限'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  List<WidgetBuilder> _sourceRows() {
    final matching = _matching;
    return [
      if (_tab == AnimeExtensionsTab.rules)
        (_) => Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: _busy ? null : _edit,
              icon: const CampusIcon(CampusIcons.add),
              label: const Text('新建规则'),
            ),
            FilledButton.tonalIcon(
              onPressed: _busy ? null : () => _import(context),
              icon: _icon('import', CampusIcons.installFile),
              label: const Text('从文件导入'),
            ),
            CampusPasteButton(enabled: !_busy, onPasted: (input) => _import(context, input: input)),
          ],
        ),
      if (_available) (_) => CampusSearchField(controller: _search, hint: '搜索名称或来源 ID'),
      if (!_available)
        (_) => _empty('可编辑、测试和复制草稿。当前工作区不支持安装。')
      else if (matching.isEmpty)
        (_) => _empty(_query.isNotEmpty ? '没有匹配的来源' : _tab == AnimeExtensionsTab.rules ? '暂无 Kazumi 规则' : '尚未安装来源')
      else
        for (final item in matching) (_) => _item(item),
    ];
  }

  Widget _empty(String message) => Padding(
    padding: const EdgeInsets.symmetric(vertical: CampusGap.section),
    child: Center(child: Text(message, style: TextStyle(color: CampusPalette.of(context).onSurfaceVariant))),
  );

  Widget _repository(AnimePluginRepo repo, int count) {
    final id = repo.repoId;
    final key = repo.pinnedPublicKey;
    final expanded = _expanded.contains(id);
    return CampusSurface(
      key: ValueKey(id),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.small,
        children: [
          Row(
            children: [
              Expanded(child: Text(repo.name, style: Theme.of(context).textTheme.titleMedium)),
              IconButton(
                tooltip: '刷新${repo.name}',
                onPressed: _busy ? null : () => _refresh(repo),
                icon: _icon('repo:$id', CampusIcons.sync),
              ),
            ],
          ),
          Text(repo.url.host),
          DotSeparatedText('${key == null ? '官方签名' : '第三方固定公钥'} · $count 个扩展'),
          if (_unavailable.contains(id)) const Text('目录不可用，请刷新'),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              if (key != null)
                TextButton.icon(
                  onPressed: () => showCampusNotice(context, animeRepoFingerprint(key), title: 'SHA-256 公钥指纹'),
                  icon: const CampusIcon(CampusIcons.key),
                  label: const Text('查看指纹'),
                ),
              if (count > 0)
                FilledButton.tonalIcon(
                  onPressed: () => setState(() => expanded ? _expanded.remove(id) : _expanded.add(id)),
                  icon: CampusIcon(expanded ? CampusIcons.collapse : CampusIcons.expand),
                  label: Text(expanded ? '收起目录' : '浏览目录'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _offer(String repoId, AnimeExtensionOffer offer) {
    final prior = _installed[offer.id];
    final canInstall = prior == null && offer.compatible;
    final update = _upgradable(repoId, offer);
    return CampusSurface(
      key: ValueKey('$repoId/${offer.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.small,
        children: [
          Text(offer.id, style: Theme.of(context).textTheme.titleMedium),
          DotSeparatedText('v${offer.version} · ${offer.url.host}'),
          if (canInstall || update)
            FilledButton.tonalIcon(
              onPressed: _busy ? null : () => _install([(repoId: repoId, offer: offer)]),
              icon: _icon('offer:${offer.id}', CampusIcons.download),
              label: Text(canInstall ? '安装' : '更新'),
            )
          else if (!offer.compatible) const Text('需要更新应用')
          else if (prior?.repoId != repoId) const Text('其他仓库已安装')
          else if (prior?.pending != null) const Text('待审权限')
          else const Text('已安装此版本'),
        ],
      ),
    );
  }

  List<WidgetBuilder> _repoRows() {
    final updates = [
      for (final entry in _catalogs.entries)
        for (final offer in entry.value)
          if (_upgradable(entry.key, offer)) (repoId: entry.key, offer: offer),
    ];
    return [
      (_) => Wrap(
        spacing: CampusGap.small,
        runSpacing: CampusGap.small,
        children: [
          FilledButton.icon(
            onPressed: _busy ? null : _addRepo,
            icon: _icon('add', CampusIcons.add),
            label: const Text('添加仓库'),
          ),
          if (updates.isNotEmpty)
            FilledButton.tonalIcon(
              onPressed: _busy ? null : () => _install(updates, batch: true),
              icon: _icon('all', CampusIcons.download),
              label: Text(_total > 0 ? '更新 $_done / $_total' : '一键更新'),
            ),
        ],
      ),
      if (_repos.isEmpty) (_) => _empty('暂无签名仓库'),
      for (final repo in _repos) ...[
        (_) => _repository(repo, _catalogs[repo.repoId]?.length ?? 0),
        if (_expanded.contains(repo.repoId))
          for (final offer in _catalogs[repo.repoId] ?? const <AnimeExtensionOffer>[])
            (_) => _offer(repo.repoId, offer),
      ],
    ];
  }

  Widget _body() {
    if (!_isCurrent()) return _empty('动漫工作区已变更，请重新进入');
    if (!_available && _tab != AnimeExtensionsTab.rules) return _empty('当前工作区未接入扩展管理');
    if (_operation == 'read' && _installed.isEmpty && _repos.isEmpty) return const CampusLoading(label: '正在读取来源');
    if (_failed) return CampusLoadError(message: '读取扩展失败', onRetry: () => _reload(refreshCatalogs: true));
    final rows = _tab == AnimeExtensionsTab.repositories ? _repoRows() : _sourceRows();
    return ListView.separated(
      key: PageStorageKey(_tab),
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      itemBuilder: (context, index) => rows[index](context),
      separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
      itemCount: rows.length,
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _operation != 'add' || !_isCurrent(),
    child: Scaffold(
      appBar: AppBar(
        title: Text(_selecting ? '已选 ${_selection.length} 项' : '动漫扩展'),
        actions: [
          if (_tab == AnimeExtensionsTab.repositories && _repos.isNotEmpty)
            CampusMenuButton(label: '仓库管理', onOpen: _busy ? null : _repoActions, busy: _operation == 'repos'),
          if (_selecting || _tab != AnimeExtensionsTab.repositories && _matching.any((item) => item.enabled || item.canEnable))
            CampusMenuButton(label: '来源管理', onOpen: _busy ? null : _batch, busy: _operation == 'batch'),
          if (_available)
            CampusRefreshButton(
              label: '重读本机列表',
              onPressed: _busy ? null : () => _reload(refreshCatalogs: true),
              busy: _operation == 'read',
            ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
                  child: CampusSegmented<AnimeExtensionsTab>(
                    values: AnimeExtensionsTab.values,
                    label: (tab) => switch (tab) {
                      AnimeExtensionsTab.installed => '已安装',
                      AnimeExtensionsTab.repositories => '签名仓库',
                      AnimeExtensionsTab.rules => 'Kazumi 规则',
                    },
                    selected: _tab,
                    onSelected: _busy ? null : _selectTab,
                  ),
                ),
                Expanded(child: CampusScrollFade(child: _body())),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
