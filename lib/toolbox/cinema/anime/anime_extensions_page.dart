import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_paste_button.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_repo.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_review.dart';
import 'package:superxd/toolbox/cinema/anime/anime_kazumi_shop.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_editor_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/plugin_hub_sheet.dart';

class AnimeExtensionsPage extends StatefulWidget {
  const AnimeExtensionsPage({
    super.key,
    required this.service,
    this.initialLink,
    this.initialKazumi,
    this.canContinue,
    this.initialTab = AnimeExtensionsTab.installed,
  });
  final AnimeService service;
  final AnimeExtensionsTab initialTab;
  final AnimeAddRepoLink? initialLink;
  final String? initialKazumi;
  final bool Function()? canContinue;

  @override
  State<AnimeExtensionsPage> createState() => _AnimeExtensionsPageState();
}

enum _Action { permissions, edit, copy, rollback, uninstall, pin, moveUp, moveDown, sort, test }

enum _Batch { select, all, enable, disable, done, enableAll, sort }

typedef _Update = ({String repoId, AnimeExtensionOffer offer});

// 按仓库和目录条目保留读取任务。换版或离屏即取消，失败时只画首字。
class _VerifiedIcon extends StatefulWidget {
  const _VerifiedIcon({super.key, required this.port, required this.request, required this.fallback});
  final AnimePluginIconPort port;
  final _Update request;
  final Widget fallback;

  @override
  State<_VerifiedIcon> createState() => _VerifiedIconState();
}

class _VerifiedIconState extends State<_VerifiedIcon> {
  final _cancel = Completer<void>();
  late final _future = _load();

  Future<Uint8List?> _load() async {
    final offer = widget.request.offer;
    try {
      return await widget.port.resolvePluginIcon(widget.request.repoId, offer.id, offer.sha256, cancel: _cancel.future);
    } catch (error, stack) {
      if (!_cancel.isCompleted) campusLog('[AnimeExtensions] action=icon errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  @override
  void dispose() {
    _cancel.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _future,
    builder: (_, snapshot) => snapshot.data == null ? widget.fallback :
        Image.memory(snapshot.data!, fit: BoxFit.contain, cacheWidth: 96, errorBuilder: (_, _, _) => widget.fallback),
  );
}

class _AnimeExtensionsPageState extends State<AnimeExtensionsPage> {
  late AnimeExtensionsTab _tab = widget.initialTab;
  int? _animatingTo;
  AnimeKazumiRule? _incomingRule;
  late final PageController _pages;
  final _search = TextEditingController();
  Completer<void>? _probing;
  final _measurements = <String, String>{};
  final _selection = <String>{};
  final _expanded = <String>{};
  final _catalogs = <String, List<AnimeExtensionOffer>>{};
  final _unavailable = <String>{};
  List<AnimePluginRepo> _repos = const [];
  Map<String, AnimeExtensionItem> _installed = const {};
  String? _operation;
  String _query = '';
  bool _selecting = false;
  bool _sorting = false;
  bool _hasRestored = false;
  bool _repoFailed = false;
  bool _firstRead = true;
  bool _failed = false;
  bool _loaded = false;
  int _done = 0, _total = 0;
  late final int _generation;

  bool get _busy => _operation != null;
  bool _isCurrent() => mounted && widget.service.dataGeneration == _generation;
  bool get _available => widget.service.ports.extensions != null;
  AnimeExtensionsPort get _port => widget.service.ports.extensions!;
  bool get _hasShop => widget.service.ports.extensions is AnimeKazumiShopPort;

  @override
  void initState() {
    super.initState();
    _generation = widget.service.dataGeneration;
    _search.addListener(_filter);
    if (_available) {
      if (widget.initialKazumi != null) _tab = AnimeExtensionsTab.rules;
      final link = widget.initialLink;
      if (link != null) _tab = AnimeExtensionsTab.repositories;
      unawaited(_initialize(link));
    } else {
      if (_tab == AnimeExtensionsTab.installed) _tab = AnimeExtensionsTab.rules;
      if (widget.service.ports.webDav != null) unawaited(_readRestored());
    }
    _pages = PageController(initialPage: _tab.index);
  }

  Future<void> _initialize(AnimeAddRepoLink? link) async {
    await _reload();
    if (!mounted || !_isCurrent() || _failed) return;
    if (widget.initialKazumi case final input? when link == null) {
      try {
        // 系统链接只提供待导入的规则，网页唤起不能自行安装或覆盖本机版本。
        final rule = await animeRuleDraft(input);
        if (rule == null) throw const FormatException();
        if (_isCurrent()) setState(() => _incomingRule = rule);
      } catch (error, stack) {
        _log('incomingRule', error, stack);
        if (mounted && _isCurrent()) showCampusToast(context, '规则链接无效');
      }
      return;
    }
    if (link == null || _repoFailed) return;
    await waitForCampusRouteSettle(context);
    if (!mounted ||
        _busy ||
        _tab != AnimeExtensionsTab.repositories ||
        ModalRoute.isCurrentOf(context) != true ||
        !_canAdd()) {
      return;
    }
    await _addRepo(link: link);
  }

  @override
  void dispose() {
    _pages.dispose();
    if (_probing case final pending? when !pending.isCompleted) pending.complete();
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

  void _goTo(AnimeExtensionsTab tab) {
    if (_busy || tab == _tab || _sorting || _selecting) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _animatingTo = null;
      _pages.jumpToPage(tab.index);
    } else {
      final delta = (tab.index - _tab.index).abs();
      _animatingTo = tab.index;
      unawaited(
        _pages
            .animateToPage(
              tab.index,
              duration: Duration(milliseconds: delta > 1 ? 260 : 200),
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              if (mounted && _animatingTo == tab.index) _animatingTo = null;
            }),
      );
    }
  }

  void _selectTab(AnimeExtensionsTab tab) {
    if (_animatingTo != null && tab.index != _animatingTo) return;
    if (tab == _tab) return;
    FocusScope.of(context).unfocus();
    _search.clear();
    setState(() {
      _finishSelection();
      _tab = tab;
    });
    if (_available && !_busy && tab == AnimeExtensionsTab.repositories && !_loaded) unawaited(_reload());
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

  Future<void> _readRepositories({required bool catalogs}) async {
    try {
      _repos = (await widget.service.workspace.listPluginRepos()).toList()
        ..sort((a, b) => a.repoId.compareTo(b.repoId));
      _repoFailed = false;
      if (!catalogs) return;
      _catalogs.clear();
      _unavailable.clear();
      // 只读本机已验签的目录。显式点刷新才访问仓库。
      for (final repo in _repos) {
        if (!_isCurrent()) return;
        if (repo.trust != AnimeExtensionTrust.userImported) await _readCatalog(repo.repoId);
      }
      _loaded = true;
    } catch (error, stack) {
      _repoFailed = true;
      _loaded = false;
      _log('repositories', error, stack);
    }
  }

  Future<void> _readRestored() async {
    final port = widget.service.ports.webDav;
    if (port == null) return;
    try {
      final any = (await port.listPendingRestoredRules(limit: 1)).isNotEmpty;
      if (_isCurrent() && any != _hasRestored) setState(() => _hasRestored = any);
    } catch (error, stack) {
      _log('restored', error, stack);
    }
  }

  Future<void> _reviewRestored() async {
    if (_busy || !_isCurrent()) return;
    setState(() => _operation = 'restored');
    try {
      final result = await reviewAnimeRestoredRules(context, widget.service);
      if (!mounted || !_isCurrent()) return;
      if (result != null) showCampusToast(context, result);
      await _readRestored();
    } catch (error, stack) {
      _log('reviewRestored', error, stack);
      if (mounted && _isCurrent()) showCampusToast(context, '待确认番源读取失败');
    } finally {
      if (mounted) setState(() => _operation = null);
    }
  }

  Future<void> _reload({bool refreshCatalogs = false}) async {
    if (!_isCurrent()) return;
    if (!_busy) setState(() => _operation = 'read');
    try {
      final sources = await _port.installedSources();
      if (!_isCurrent()) return;
      final catalogs = refreshCatalogs || _tab == AnimeExtensionsTab.repositories && !_loaded;
      if (_firstRead || catalogs || _repoFailed) await _readRepositories(catalogs: catalogs);
      if (_firstRead && _isCurrent()) await _readRestored();
      if (!_isCurrent()) return;
      _firstRead = false;
      final installed = {for (final source in sources) source.id: source};
      _measurements.removeWhere((id, _) {
        final fresh = installed[id];
        return fresh == null || !fresh.canProbe || fresh.current?.sha256 != _installed[id]?.current?.sha256;
      });
      _installed = installed;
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
    var applied = false;
    try {
      if (expected != null) expected.verify(await _port.installedSources());
      if (!_isCurrent()) return;
      await write();
      applied = true;
    } on AnimeSourceChanged {
      result = '内容已变化，重新确认';
    } catch (error, stack) {
      _log('change', error, stack);
      result = failure;
    }
    if (!_isCurrent()) {
      if (mounted) setState(() => _operation = null);
      return;
    }
    await _reload(refreshCatalogs: refreshCatalogs);
    if (mounted && _isCurrent()) {
      if (applied && completion != null) result = completion();
      showCampusToast(context, result);
    }
  }

  bool _canToggle(AnimeExtensionItem row) => row.enabled || row.canEnable && (row.isKazumi || row.current != null);

  List<AnimeExtensionItem> _matching(AnimeExtensionsTab tab) => [
    for (final item in _installed.values)
      if ((tab != AnimeExtensionsTab.rules || item.isKazumi) &&
          [item.id, item.name, ?item.repoId].any((text) => text.toLowerCase().contains(_query)))
        item,
  ];

  Future<void> _batch(BuildContext anchor) async {
    final targets = _matching(_tab).where(_canToggle).toList();
    final all = targets.isNotEmpty && targets.every((e) => _selection.contains(e.id));
    final selected = targets.where((e) => _selection.contains(e.id)).toList();
    final action = await showCampusMenu<_Batch>(
      anchor,
      items: [
        if (!_selecting) ...[
          if (targets.isNotEmpty)
            const CampusMenuItem(value: _Batch.select, label: '批量管理', icon: CampusIcons.selectMultiple),
          if (_query.isEmpty && targets.any((item) => !item.enabled))
            const CampusMenuItem(value: _Batch.enableAll, label: '全部启用', icon: CampusIcons.resume),
          if (_tab == AnimeExtensionsTab.installed && _installed.length > 1)
            const CampusMenuItem(value: _Batch.sort, label: '排序', icon: CampusIcons.arrange),
        ] else ...[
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
      case _Batch.sort:
        _startSort();
      case _Batch.enableAll:
        await _toggle(targets.where((row) => !row.enabled).toList(), true, batch: true);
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
    // [人工决策-2026-12-24 17:20:00] 逐源和批量开关立即生效，写入前仍复核所选版本。
    await _change(
      batch ? 'batch' : 'toggle:${rows.single.id}',
      () => _port.setEnabledAll(rows.map((row) => row.id), enabled, expected: expected),
      expected: expected,
      success: '已$verb ${rows.length} 个番源',
      failure: '$verb未全部完成，核对列表后再试',
    );
  }

  bool _matchesPending(AnimeExtensionOffer offer, AnimeExtensionItem item) =>
      offer.id == item.id &&
      offer.compatible &&
      offer.version == item.pending?.version &&
      offer.sha256 == item.pending?.sha256;

  Future<bool> _pendingCurrent(AnimeExtensionItem item) async {
    final repo = item.repoId;
    if (repo == null) return false;
    await _readCatalog(repo, reportFailure: true);
    return _catalogs[repo]!.any((offer) => _matchesPending(offer, item));
  }

  Future<void> _review(AnimeExtensionItem item) async {
    if (_busy || item.current == null || item.pending == null || !_isCurrent()) return;
    final expected = AnimeSourceExpectation.items([item]);
    setState(() => _operation = 'approve:${item.id}');
    try {
      if (!await _pendingCurrent(item)) {
        if (!mounted || !_isCurrent()) return;
        showCampusToast(context, '内容已变化，重新确认');
        if (item.repoId case final id?) _expanded.add(id);
        return;
      }
    } catch (error, stack) {
      _log('review', error, stack);
      if (mounted && _isCurrent()) showCampusToast(context, '目录不可用，刷新仓库后再试');
      return;
    } finally {
      if (mounted) setState(() => _operation = null);
    }
    if (!mounted || !_isCurrent()) return;
    final allow = await widget.service.pushSheet<bool>(
      context,
      (_) => AnimeExtensionDetailSheet(item: item, review: true),
    );
    if (allow != true || !_isCurrent()) return;
    await _change(
      'approve:${item.id}',
      () async {
        if (!await _pendingCurrent(item)) throw const AnimeSourceChanged();
        if (!_isCurrent()) return;
        await _port.approvePending(item.id, expectedSha256: item.pending!.sha256, expected: expected);
      },
      expected: expected,
      success: '已允许并更新',
      failure: '未能更新，重新核对待审版本',
    );
  }

  void _startSort() {
    FocusScope.of(context).unfocus();
    _search.clear();
    setState(() => _sorting = true);
  }

  Future<void> _move(int from, int to) async {
    if (from == to || _busy) return;
    final ids = _installed.keys.toList();
    if (_installed[ids[from]]!.pinned != _installed[ids[to]]!.pinned) {
      showCampusToast(context, '置顶番源只能在置顶区内排序');
      return;
    }
    final id = ids.removeAt(from);
    ids.insert(to, id);
    await _change('manage:$id', () => _port.setSourceOrder(ids), success: '已调整顺序', failure: '调整失败，核对列表后再试');
  }

  Future<void> _probe(AnimeExtensionItem item) async {
    final source = widget.service.ports.sources;
    if (_busy || source == null || !item.canProbe || !_isCurrent()) return;
    final cancel = _probing = Completer<void>();
    setState(() => _operation = 'probe:${item.id}');
    try {
      final results = await source.probeSource(item.id, cancel: cancel.future);
      if (!_isCurrent() || cancel.isCompleted) return;
      final ok = results.where((row) => row.health == AnimeRouteHealth.ok);
      final times = ok.map((row) => row.rttMs).nonNulls.toList()..sort();
      _measurements[item.id] = results.isEmpty
          ? '没有可测线路'
          : ['${ok.length}/${results.length} 线路可用', if (times.isNotEmpty) '最快 ${times.first} ms'].join(' · ');
    } catch (error, stack) {
      if (cancel.isCompleted) return;
      _log('probe', error, stack);
      if (_isCurrent()) _measurements[item.id] = '线路测试失败';
    } finally {
      _probing = null;
      if (mounted) setState(() => _operation = null);
    }
  }

  Future<void> _details(AnimeExtensionItem item) =>
      widget.service.pushSheet<void>(context, (_) => AnimeExtensionDetailSheet(item: item));

  Future<void> _actions(BuildContext anchor, AnimeExtensionItem item) async {
    final ids = _installed.keys.toList();
    final index = ids.indexOf(item.id);
    bool canMove(int to) =>
        _tab == AnimeExtensionsTab.installed &&
        _query.isEmpty &&
        to >= 0 &&
        to < ids.length &&
        _installed[ids[to]]!.pinned == item.pinned;
    final action = await showCampusMenu<_Action>(
      anchor,
      items: [
        const CampusMenuItem(value: _Action.permissions, label: '查看权限', icon: CampusIcons.privacy),
        if (item.isKazumi) ...[
          const CampusMenuItem(value: _Action.edit, label: '编辑规则', icon: CampusIcons.edit),
          const CampusMenuItem(value: _Action.copy, label: '复制规则', icon: CampusIcons.copy),
          if (widget.service.ports.ruleTest != null)
            const CampusMenuItem(value: _Action.test, label: '测试规则', icon: CampusIcons.speed),
        ] else if (item.canProbe && widget.service.ports.sources != null) ...[
          const CampusMenuItem(value: _Action.test, label: '测试线路', icon: CampusIcons.speed),
        ],
        if (item.canRollback) const CampusMenuItem(value: _Action.rollback, label: '回退上版', icon: CampusIcons.restore),
        CampusMenuItem(
          value: _Action.pin,
          label: item.pinned ? '取消置顶' : '置顶番源',
          icon: item.pinned ? CampusIcons.unpin : CampusIcons.pin,
        ),
        if (_tab == AnimeExtensionsTab.installed && _installed.length > 1)
          const CampusMenuItem(value: _Action.sort, label: '排序', icon: CampusIcons.arrange),
        if (canMove(index - 1)) const CampusMenuItem(value: _Action.moveUp, label: '上移', icon: CampusIcons.collapse),
        if (canMove(index + 1)) const CampusMenuItem(value: _Action.moveDown, label: '下移', icon: CampusIcons.expand),
        const CampusMenuItem(value: _Action.uninstall, label: '卸载番源', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (action == null || _busy || !mounted) return;
    switch (action) {
      case _Action.pin:
        await _change(
          'manage:${item.id}',
          () => _port.pinSource(item.id, !item.pinned),
          success: item.pinned ? '已取消置顶' : '已置顶番源',
          failure: '置顶设置失败，请核对列表',
        );
      case _Action.moveUp:
      case _Action.moveDown:
        await _move(index, action == _Action.moveUp ? index - 1 : index + 1);
      case _Action.sort:
        _startSort();
      case _Action.test:
        if (item.isKazumi) {
          await _edit(item.rule, true);
        } else {
          await _probe(item);
        }
      case _Action.permissions:
        await _details(item);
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
          title: remove ? '卸载番源？' : '回退上版？',
          message: remove ? '将删除本机的「${item.name}」、版本和授权。' : '「${item.name}」将切换到上个版本，丢弃待审更新。权限扩大时自动停用。',
          action: remove ? '卸载' : '回退',
          destructive: true,
        );
        if (!confirmed || !mounted) return;
        await _change(
          'manage:${item.id}',
          () => remove ? _port.uninstall(item.id, expected: expected) : _port.rollback(item.id, expected: expected),
          expected: expected,
          success: remove ? '已卸载番源' : '已回退上版',
          failure: remove ? '删除失败，请核对列表' : '没有可回退的版本',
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
      final expected = await prepareAnimeImport(raw, _installed.values);
      if (!_canAdd() || !owner.mounted) return false;
      saving = true;
      expected.verify(await _port.installedSources());
      if (!_canAdd() || !owner.mounted) return false;
      final ids = await _port.importKazumi(raw, expected: expected);
      if (!_isCurrent()) return false;
      applied = true;
      if (owner.mounted && !editing) showCampusToast(owner, '已导入 ${ids.length} 条规则');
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

  Future<void> _edit([AnimeKazumiRule? rule, bool diagnostics = false]) async {
    await widget.service.pushPage(
      context,
      CampusPageRoute<bool>(
        builder: (_) => AnimeRuleEditorPage(
          service: widget.service,
          initialRule: rule,
          initialDiagnostics: diagnostics,
          exportOnly: !_available,
          onSave: _available
              ? (owner, draft) => _import(owner, input: jsonEncode(draft.toJson()), editing: true)
              : copyAnimeRule,
        ),
      ),
    );
  }

  bool _canAdd() => _isCurrent() && (widget.canContinue?.call() ?? true);

  Future<void> _addRepo({AnimeAddRepoLink? link, Uri? center}) async {
    if (_busy || !_canAdd()) return;
    if (center != null) {
      final existing = _repos.where((repo) => repo.url == center).firstOrNull;
      if (existing != null) {
        _expanded.add(existing.repoId);
        _goTo(AnimeExtensionsTab.repositories);
        return;
      }
    }
    final selected = center == null ? await showAnimeAddRepoSheet(context, widget.service, link: link) : null;
    if (selected == null && center == null || !mounted || _busy || !_canAdd()) return;
    if (selected != null && _repos.any((row) => row.repoId == selected.repo.repoId || row.url == selected.repo.url)) {
      showCampusToast(context, '仓库已存在');
      return;
    }
    var added = false;
    await _change(
      center != null ? 'center' : 'add',
      () async {
        final preview = selected ?? await inspectAnimeRepository(widget.service, AnimeAddRepoLink(url: center!));
        if (!_canAdd()) throw const AnimeSourceChanged();
        final repo = preview.repo;
        if (center != null && _repos.any((old) => old.repoId == repo.repoId)) {
          throw const AnimeSourceChanged();
        }
        await _port.fetchRepository(repo, keyId: preview.keyId, adding: true, isCurrent: _canAdd);
        if (!_canAdd()) return;
        added = true;
        _expanded.add(repo.repoId);
      },
      success: '已添加签名仓库',
      failure: '添加失败，请核对仓库签名、地址和网络',
      refreshCatalogs: true,
    );
    if (_canAdd() && added) _goTo(AnimeExtensionsTab.repositories);
  }

  // [人工决策-2026-12-24 17:20:00] 已信任的仓库可直接刷新、检查更新与安装，保留撤回和权限扩大的复核。
  Future<void> _repoDetails(AnimePluginRepo repo) async {
    if (!_canAdd() || _busy) return;
    final service = widget.service, workspace = service.workspace;
    final id = repo.repoId, key = repo.pinnedPublicKey;
    final fingerprint = key == null ? null : animeRepoFingerprint(key);
    Future<PluginCatalogInfo> info() async {
      final count = _catalogs[id]?.length;
      final version = count != null && workspace is PluginCatalogVersion
          ? await (workspace as PluginCatalogVersion).verifiedCatalogVersion(id) : null;
      return (version: version, count: count, fingerprint: fingerprint, keyId: null);
    }
    PluginCatalogInfo initial;
    try {
      initial = await info();
    } catch (error, stack) {
      _log('catalogVersion', error, stack);
      initial = (version: null, count: null, fingerprint: fingerprint, keyId: null);
    }
    if (!mounted || !_canAdd() || _busy || !_repos.contains(repo) || ModalRoute.isCurrentOf(context) != true) return;
    // catalog() 成功才证明本机注册表的 keyId、固定公钥与签名域也已核对。
    final hub = _center(repo);
    final remove = await service.pushSheet<bool>(context, (_) => PluginRepoSheet(
      repoId: id, url: repo.url, name: hub ? 'SuperXD 插件中心' : repo.name, initial: initial,
      trust: hub ? '已固定公钥' : key != null ? '第三方 · 已固定公钥' : '官方签名',
      classifyFailure: (error) => switch (error) {
        FormatException() || AnimePluginDigestMismatch() => EndpointFailureClass.signatureOrHashInvalid,
        AnimeCatalogFailure(code: AnimeGatewayError.timeout) => EndpointFailureClass.timeout,
        AnimeCatalogFailure(code: AnimeGatewayError.rateLimited) => EndpointFailureClass.rateLimited,
        AnimeCatalogFailure(code: AnimeGatewayError.denied) => EndpointFailureClass.policyDenied,
        _ => EndpointFailureClass.transportError,
      },
      active: _canAdd, service: service, pushSheet: service.pushSheet<void>,
      routes: hub ? service.ports.endpointRoutes : null,
      probe: workspace is PluginCatalogProbe ? workspace as PluginCatalogProbe : null,
      remove: key == null ? null : (sheet) => Navigator.pop(sheet, true),
      refresh: (current) async {
        if (_busy || !current()) throw const AnimeSourceChanged();
        setState(() => _operation = 'repo:$id');
        try {
          await _port.fetchRepository(repo, isCurrent: current);
          if (!current()) throw const AnimeSourceChanged();
          await _readCatalog(id, reportFailure: true);
          return await info();
        } finally {
          if (_isCurrent()) await _reload();
        }
      },
    ));
    if (mounted && remove == true && _canAdd() && ModalRoute.isCurrentOf(context) == true) await _removeRepo(repo);
  }

  Future<void> _repoActions(BuildContext anchor) async {
    final removable = _repos.where((repo) => repo.trust != AnimeExtensionTrust.officialSigned).toList();
    final repo = await showCampusMenu<AnimePluginRepo>(
      anchor,
      items: [
        for (final repo in removable)
          CampusMenuItem(value: repo, label: '移除${repo.name}', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (repo != null && mounted && !_busy) await _removeRepo(repo);
  }

  Future<void> _removeRepo(AnimePluginRepo repo) async {
    final affected = _installed.values.where((item) => item.repoId == repo.repoId).toList();
    final uninstall = await confirmAnimeRepoRemoval(
      context,
      widget.service,
      repo,
      affected.map(animeExtensionName).toList(),
    );
    if (!mounted || uninstall == null || !_isCurrent()) return;
    await _change(
      'repos',
      () async {
        final current = (await _port.installedSources()).where((row) => row.repoId == repo.repoId).toList();
        if (current.length != affected.length) throw const AnimeSourceChanged();
        AnimeSourceExpectation.items(affected).verify(current);
        if (!_isCurrent()) return;
        await _port.removePluginRepo(repo.repoId, expected: repo);
        if (!uninstall || !_isCurrent()) return;
        // 分离后启用位和待审版本会变化。逐一核对仍是用户选择的版本，不能误删后来重装的包。
        final detached = {for (final row in await _port.installedSources()) row.id: row};
        for (final original in affected) {
          if (!_isCurrent()) return;
          final row = detached[original.id];
          if (row == null) continue;
          if (row.repoId != repo.repoId ||
              row.current?.sha256 != original.current?.sha256 ||
              row.name != original.name ||
              row.enabled ||
              row.pending != null) {
            throw const AnimeSourceChanged();
          }
          await _port.uninstall(row.id, expected: AnimeSourceExpectation.items([row]));
        }
      },
      success: uninstall ? '已移除仓库并卸载相关番源' : '已移除仓库',
      failure: uninstall ? '未全部完成，核对仓库和番源列表' : '移除失败，核对仓库列表',
      refreshCatalogs: true,
    );
  }

  List<_Update> get _updates => [
    for (final entry in _catalogs.entries)
      for (final offer in entry.value)
        if (_upgradable(entry.key, offer) && _installed[offer.id]!.pending == null) (repoId: entry.key, offer: offer),
  ];

  Future<void> _checkUpdates() async {
    if (_busy || !_isCurrent()) return;
    if (_repoFailed) {
      await _reload(refreshCatalogs: true);
      if (!mounted || !_isCurrent() || _repoFailed) return;
    }
    final active = _repos.where((repo) => repo.enabled && repo.trust != AnimeExtensionTrust.userImported).toList();
    if (active.isEmpty) {
      showCampusToast(context, '没有启用的签名仓库');
      return;
    }
    final checked = <String>{};
    await _change(
      'check',
      () async {
        final result = await _port.refreshAllRepos(isCurrent: _isCurrent, expected: active);
        checked.addAll(
          active.where((repo) => result[repo.repoId] == AnimeRepoRefreshStatus.refreshed).map((repo) => repo.repoId),
        );
      },
      success: '检查完成',
      completion: () {
        if (_repoFailed || _failed) return '读取扩展失败';
        checked.retainAll(_catalogs.keys);
        final failed = active.length - checked.length;
        final available = _updates.where((update) => checked.contains(update.repoId)).length;
        final pending = _installed.values.where((item) => item.pending != null).length;
        return [
          if (failed > 0) '$failed 个仓库没连上',
          if (available > 0) '$available 个可更新',
          if (pending > 0) '$pending 个需重审',
          if (failed + available + pending == 0) '都是最新',
        ].join(' · ');
      },
      failure: '未能检查更新，核对签名和网络',
      refreshCatalogs: true,
    );
  }

  bool _upgradable(String repoId, AnimeExtensionOffer offer) {
    final old = _installed[offer.id];
    return old != null &&
        old.repoId == repoId &&
        offer.compatible &&
        old.current != null &&
        offer.version > (old.pending ?? old.current!).version;
  }

  Future<void> _install(List<_Update> items, {bool batch = false}) async {
    final expected = {
      for (final row in items) row.offer.id: AnimeSourceExpectation.install(row.offer.id, _installed[row.offer.id]),
    };
    final fresh = !batch && !_installed.containsKey(items.single.offer.id);
    final verb = fresh ? '安装' : '更新';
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
      success: fresh ? '已安装并启用' : '已更新',
      completion: fresh
          ? null
          : () => items.any((row) => _installed[row.offer.id]?.pending != null) ? '已下载更新，新增权限需要确认' : '已更新',
      failure: '$verb未完成，请核对版本和网络',
    );
  }

  Widget _icon(String operation, IconData icon) => _operation == operation
      ? CampusProgressRing(size: 24, progress: _total == 0 ? null : _done / _total, child: CampusIcon(icon, size: 16))
      : CampusIcon(icon, size: 20);

  Future<void> _pending(List<AnimeExtensionItem> rows) async {
    if (_busy) return;
    if (rows.length == 1) return _review(rows.single);
    final item = await widget.service.pushSheet<AnimeExtensionItem>(
      context,
      (sheet) => CampusSheetPanel(
        child: AnimeContent(
          width: AnimeWidth.list,
          child: ListView.builder(
            padding: const EdgeInsets.all(CampusGap.large),
            shrinkWrap: true,
            itemCount: rows.length,
            itemBuilder: (_, i) => CampusSettingRow(
              title: animeExtensionName(rows[i]),
              icon: CampusIcons.shieldAlert,
              status: 'v${rows[i].pending!.version}',
              onTap: () => Navigator.pop(sheet, rows[i]),
            ),
          ),
        ),
      ),
    );
    if (_isCurrent() && item != null) await _review(item);
  }

  Widget _attention(List<AnimeExtensionItem> pending) {
    final palette = CampusPalette.of(context);
    return CampusSurface(
      onTap: _busy ? null : () => _pending(pending),
      child: Row(
        spacing: CampusGap.medium,
        children: [
          CampusIcon(CampusIcons.shieldAlert, color: palette.attentionText),
          Expanded(
            child: Text(
              '${pending.length} 个更新需要确认新权限',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(color: palette.attentionText),
            ),
          ),
          CampusIcon(CampusIcons.next, color: palette.attentionText, size: 20),
        ],
      ),
    );
  }

  Widget _avatar(String name, [AnimeExtensionItem? item, _Update? request]) {
    final palette = CampusPalette.of(context);
    final color = palette.tagColors[name.hashCode % palette.tagColors.length];
    final fallback = DecoratedBox(
      decoration: BoxDecoration(color: color.withValues(alpha: .14)),
      child: Center(child: Text(name.characters.first, style: Theme.of(context).textTheme.titleMedium)),
    );
    final bytes = item?.icon;
    final port = widget.service.ports.pluginIcons;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: 40,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(CampusGap.medium),
          child: request != null && port != null && (bytes != null || request.offer.iconUrl != null)
              ? _VerifiedIcon(
                  key: ValueKey((port, _catalogs[request.repoId], request, item?.current?.sha256)),
                  port: port, request: request, fallback: fallback,
                )
              : bytes == null
              ? fallback
              : Image.memory(bytes, fit: BoxFit.cover, cacheWidth: 96, errorBuilder: (_, _, _) => fallback),
        ),
      ),
    );
  }

  Widget _item(AnimeExtensionItem item, {int? sortIndex}) {
    final colors = CampusPalette.of(context);
    final name = animeExtensionName(item);
    final selected = _selection.contains(item.id);
    final version = item.current?.version.toString() ?? item.rule?.version ?? '';
    final status = item.revoked
        ? '已撤回或损坏'
        : !item.canEnable
        ? '版本不兼容'
        : !_canToggle(item)
        ? '权限不可用'
        : item.enabled
        ? '可用'
        : '已停用';
    final canSelect = _canToggle(item);
    final canReview = item.pending != null && item.current != null;
    final probing = _operation == 'probe:${item.id}';
    final title = Theme.of(context).textTheme.titleMedium;
    final detail = Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: item.revoked
          ? colors.danger
          : canReview
          ? colors.attentionText
          : colors.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    void toggle() => setState(() => selected ? _selection.remove(item.id) : _selection.add(item.id));
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.tight,
      children: [
        Text(name, style: title),
        DotSeparatedText(
          [
            if (version.isNotEmpty) 'v$version',
            status,
            if (item.pinned) '置顶',
            if (canReview) '需重审',
            ?_measurements[item.id],
          ].join(' · '),
          style: detail,
        ),
      ],
    );
    final controls = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_selecting)
          IconButton(
            tooltip: '${selected ? '取消选择' : '选择'}$name',
            onPressed: canSelect && !_busy ? toggle : null,
            icon: CampusIcon(selected ? CampusIcons.success : CampusIcons.selectMultiple),
          )
        else if (sortIndex != null) ...[
          IconButton(
            tooltip: '上移$name',
            onPressed: _busy || !_canMove(sortIndex, -1) ? null : () => _move(sortIndex, sortIndex - 1),
            icon: const CampusIcon(CampusIcons.arrowUp),
          ),
          IconButton(
            tooltip: '下移$name',
            onPressed: _busy || !_canMove(sortIndex, 1) ? null : () => _move(sortIndex, sortIndex + 1),
            icon: const CampusIcon(CampusIcons.arrowDown),
          ),
          ReorderableDragStartListener(
            index: sortIndex,
            enabled: !_busy,
            child: Tooltip(
              message: '拖动排序$name',
              child: const SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: Center(child: CampusIcon(CampusIcons.dragHandle)),
              ),
            ),
          ),
        ] else if (probing)
          IconButton(
            tooltip: '停止测试',
            onPressed: () {
              if (_probing case final pending? when !pending.isCompleted) pending.complete();
            },
            icon: _icon('probe:${item.id}', CampusIcons.stop),
          )
        else ...[
          if (_operation == 'toggle:${item.id}')
            SizedBox.square(
              dimension: kMinInteractiveDimension,
              child: Center(child: _icon('toggle:${item.id}', CampusIcons.sync)),
            )
          else if (canSelect)
            Tooltip(
              message: '${item.enabled ? '停用' : '启用'}$name',
              child: Semantics(
                label: name,
                child: Switch.adaptive(
                  value: item.enabled,
                  activeTrackColor: colors.accent,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  onChanged: _busy ? null : (value) => _toggle([item], value),
                ),
              ),
            ),
          Builder(
            builder: (anchor) => IconButton(
              tooltip: '管理$name',
              onPressed: _busy ? null : () => _actions(anchor, item),
              icon: _icon('manage:${item.id}', CampusIcons.manage),
            ),
          ),
        ],
      ],
    );
    return CampusSurface(
      key: ValueKey(item.id),
      selected: _selecting && selected,
      padding: const EdgeInsets.all(CampusGap.medium),
      onTap: _busy || _sorting
          ? null
          : _selecting
          ? canSelect
                ? toggle
                : null
          : () => _details(item),
      child: LayoutBuilder(
        builder: (context, box) {
          final rowWidth = box.maxWidth - 40 - CampusGap.medium - CampusGap.tight;
          final stack = rowWidth < (sortIndex == null ? 116 : 144) + campusTextWidth(context, '字字字字', style: title);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            spacing: CampusGap.tight,
            children: [
              Row(
                children: [
                  _avatar(name, item),
                  const SizedBox(width: CampusGap.medium),
                  Expanded(child: details),
                  if (!stack) ...[const SizedBox(width: CampusGap.tight), controls],
                ],
              ),
              if (stack && (!canReview || _selecting || _sorting)) controls,
              if (!_selecting && !_sorting && canReview)
                Wrap(
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.small,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _busy ? null : () => _review(item),
                      icon: _icon('approve:${item.id}', CampusIcons.shieldAlert),
                      label: const Text('审阅权限'),
                    ),
                    if (stack) controls,
                  ],
                ),
            ],
          );
        },
      ),
    );
  }

  bool _canMove(int index, int offset) {
    final target = index + offset;
    return target >= 0 &&
        target < _installed.length &&
        _installed.values.elementAt(target).pinned == _installed.values.elementAt(index).pinned;
  }

  Future<void> _openShop() async {
    if (_busy || !_isCurrent()) return;
    await widget.service.pushPage<void>(
      context,
      CampusPageRoute<void>(builder: (_) => AnimeKazumiShop(service: widget.service)),
    );
    if (_isCurrent()) await _reload();
  }

  Widget _welcome() => CampusIllustratedEmpty(
    icon: CampusIcons.puzzle,
    title: '先添加一个番源',
    subtitle: '从在线目录安装，或导入自己的规则',
    action: CampusActionCard(
      actions: [
        if (widget.service.ports.officialCenter case final center?)
          CampusEmptyAction(
            icon: CampusIcons.compass,
            label: _operation == 'center' ? '正在获取插件目录' : 'SuperXD 插件中心',
            onTap: () => _addRepo(center: center),
          ),
        if (_hasShop) CampusEmptyAction(icon: CampusIcons.puzzle, label: 'Kazumi 在线规则', onTap: _openShop),
        CampusEmptyAction(
          icon: CampusIcons.installFile,
          label: '导入 Kazumi 规则',
          onTap: () => _goTo(AnimeExtensionsTab.rules),
        ),
        CampusEmptyAction(
          icon: CampusIcons.key,
          label: '添加签名仓库',
          onTap: () async {
            if (_busy || !_isCurrent()) return;
            if (_repoFailed) await _reload(refreshCatalogs: true);
            if (_isCurrent() && !_repoFailed && !_busy) await _addRepo();
          },
        ),
      ],
    ),
  );

  List<WidgetBuilder> _sourceRows(AnimeExtensionsTab tab) {
    final matching = _matching(tab);
    final pending = _installed.values.where((item) => item.current != null && item.pending != null).toList();
    return [
      if (tab == AnimeExtensionsTab.rules) ...[
        if (_incomingRule case final rule?)
          (_) => CampusSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.small,
              children: [
                Text(rule.name, style: Theme.of(context).textTheme.titleMedium),
                Text(animeKazumiPermissions(rule)),
                if (AnimeSourceExpectation.rules([rule.name], _installed.values).replacing > 0) const Text('将覆盖本机同名规则'),
                Wrap(
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.small,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () async {
                              if (!_canAdd()) return;
                              final saved = await _import(context, input: jsonEncode(rule.toJson()));
                              if (saved && mounted) setState(() => _incomingRule = null);
                            },
                      icon: _icon('import', CampusIcons.installFile),
                      label: const Text('导入规则'),
                    ),
                    TextButton.icon(
                      onPressed: _busy ? null : () => setState(() => _incomingRule = null),
                      icon: const CampusIcon(CampusIcons.close),
                      label: const Text('取消'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        if (_hasRestored)
          (_) => CampusSettingGroup(
            rows: [
              CampusSettingRow(
                icon: CampusIcons.restore,
                title: '查看待确认番源',
                subtitle: '恢复的规则需要重新安装',
                busy: _operation == 'restored',
                onTap: _busy ? null : _reviewRestored,
              ),
            ],
          ),
        (_) => Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_hasShop)
              FilledButton.icon(
                onPressed: _busy ? null : _openShop,
                icon: const CampusIcon(CampusIcons.compass),
                label: const Text('Kazumi 在线规则'),
              ),
            FilledButton.tonalIcon(
              onPressed: _busy ? null : _edit,
              icon: const CampusIcon(CampusIcons.add),
              label: const Text('新建规则'),
            ),
            FilledButton.tonalIcon(
              onPressed: _busy ? null : () => _import(context),
              icon: _icon('import', CampusIcons.installFile),
              label: const Text('从文件导入'),
            ),
            CampusPasteButton(
              enabled: !_busy,
              onPasted: (input) => _import(context, input: input),
            ),
          ],
        ),
      ] else if (pending.isNotEmpty && !_selecting)
        (_) => _attention(pending),
      if (_available && _installed.isNotEmpty) (_) => CampusSearchField(controller: _search, hint: '搜索名称或番源编号'),
      if (!_available)
        (_) => _empty('仅可编辑、测试和复制草稿')
      else if (matching.isEmpty)
        (_) => _empty(_query.isNotEmpty ? '没有匹配的番源' : '暂无 Kazumi 规则')
      else
        for (final item in matching) (_) => _item(item),
    ];
  }

  Widget _empty(String message) => CampusActivityEmpty(icon: CampusIcons.puzzle, title: message);

  bool _center(AnimePluginRepo repo) => repo.url.toString() == kOfficialPluginHubAnimeCatalogUrl &&
      repo.repoId == kOfficialPluginHubAnimeRepoId && repo.pinnedPublicKey == kOfficialPluginHubPublicKey;

  Widget _repository(AnimePluginRepo repo, int count) {
    final id = repo.repoId;
    final expanded = _expanded.contains(id);
    final trust = switch (repo.trust) {
      AnimeExtensionTrust.officialSigned => '官方签名',
      AnimeExtensionTrust.thirdPartyPinned => _center(repo) && _catalogs.containsKey(id) ? '插件中心 · 已固定公钥' : '第三方 · 已固定公钥',
      AnimeExtensionTrust.userImported => '用户导入',
    };
    return CampusSurface(
      key: ValueKey(id),
      onTap: _busy || repo.trust == AnimeExtensionTrust.userImported ? null : () => _repoDetails(repo),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.small,
        children: [
          Row(spacing: 8, children: [
            Expanded(child: Text(repo.name, style: Theme.of(context).textTheme.titleMedium)),
            if (repo.trust != AnimeExtensionTrust.userImported) const CampusIcon(CampusIcons.next),
          ]),
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            EndpointTag(trust),
            Text(_unavailable.contains(id) ? '目录不可用，请刷新' : '$count 个扩展'),
          ]),
          if (count > 0)
            FilledButton.tonalIcon(
              onPressed: () => setState(() => expanded ? _expanded.remove(id) : _expanded.add(id)),
              icon: CampusIcon(expanded ? CampusIcons.collapse : CampusIcons.expand),
              label: Text(expanded ? '收起目录' : '浏览目录'),
            ),
        ],
      ),
    );
  }

  Widget _offer(String repoId, AnimeExtensionOffer offer) {
    final prior = _installed[offer.id];
    final sameRepo = prior != null && prior.repoId == repoId;
    final canDownload = prior == null && offer.compatible;
    final update = _upgradable(repoId, offer);
    final name = offer.name.isNotEmpty
        ? offer.name
        : sameRepo
        ? animeExtensionName(prior)
        : offer.id;
    final waiting = sameRepo && prior.pending != null;
    return CampusSurface(
      key: ValueKey('$repoId/${offer.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.small,
        children: [
          Row(
            spacing: CampusGap.medium,
            children: [
              _avatar(name, sameRepo ? prior : null, (repoId: repoId, offer: offer)),
              Expanded(child: Text(name, style: Theme.of(context).textTheme.titleMedium)),
            ],
          ),
          DotSeparatedText(
            [
              'v${offer.version}',
              if (offer.lang.isNotEmpty) offer.lang,
              if (offer.maxContentRating.isNotEmpty) animeContentRating(offer.maxContentRating),
            ].join(' · '),
          ),
          if (offer.summary.isNotEmpty) Text(offer.summary),
          if (offer.changelog.isNotEmpty)
            ExpansionTile(
              key: PageStorageKey('changelog/$repoId/${offer.id}/${offer.version}'),
              tilePadding: EdgeInsets.zero,
              expandedAlignment: Alignment.centerLeft,
              title: const Text('更新说明'),
              children: [Text(offer.changelog)],
            ),
          if (canDownload || update) ...[
            FilledButton.tonalIcon(
              onPressed: _busy ? null : () => _install([(repoId: repoId, offer: offer)]),
              icon: _icon('offer:${offer.id}', CampusIcons.download),
              label: Text(
                canDownload
                    ? '安装'
                    : waiting
                    ? '替换待审版本'
                    : '更新',
              ),
            ),
          ] else if (!offer.compatible)
            const Text('需要更新应用')
          else if (!sameRepo)
            const Text('其他仓库已安装')
          else if (waiting && prior.current != null && _matchesPending(offer, prior))
            FilledButton.tonalIcon(
              onPressed: _busy ? null : () => _review(prior),
              icon: _icon('approve:${prior.id}', CampusIcons.shieldAlert),
              label: const Text('审阅权限'),
            )
          else if (waiting)
            const Text('待审版本与目录不符')
          else
            const Text('已安装'),
          if (sameRepo && prior.current != null)
            TextButton.icon(
              onPressed: _busy ? null : () => _details(prior),
              icon: const CampusIcon(CampusIcons.privacy),
              label: const Text('查看当前权限'),
            ),
        ],
      ),
    );
  }

  List<WidgetBuilder> _repoRows() {
    final updates = _updates;
    final center = widget.service.ports.officialCenter;
    final offerCenter = center != null && !_repos.any((repo) => repo.url == center);
    return [
      (_) => Wrap(
        spacing: CampusGap.small,
        runSpacing: CampusGap.small,
        children: [
          if (offerCenter)
            FilledButton.icon(
              onPressed: _busy ? null : () => _addRepo(center: center),
              icon: _icon('center', CampusIcons.compass),
              label: const Text('SuperXD 插件中心'),
            ),
          FilledButton.tonalIcon(
            onPressed: _busy ? null : _addRepo,
            icon: _icon('add', CampusIcons.add),
            label: const Text('添加仓库'),
          ),
          if (updates.isNotEmpty)
            FilledButton.tonalIcon(
              onPressed: _busy ? null : () => _install(updates, batch: true),
              icon: _icon('all', CampusIcons.download),
              label: Text(_total > 0 ? '更新 $_done / $_total' : '全部更新'),
            ),
        ],
      ),
      if (_repos.isEmpty && !offerCenter) (_) => _empty('暂无签名仓库'),
      for (final repo in _repos) ...[
        (_) => _repository(repo, _catalogs[repo.repoId]?.length ?? 0),
        if (_expanded.contains(repo.repoId))
          for (final offer in _catalogs[repo.repoId] ?? const <AnimeExtensionOffer>[])
            (_) => _offer(repo.repoId, offer),
      ],
    ];
  }

  Widget _body(AnimeExtensionsTab tab) {
    if (!_isCurrent()) return _empty('动漫工作区已变更，重新进入后再试');
    if (!_available && tab != AnimeExtensionsTab.rules) return _empty('当前工作区未接入扩展管理');
    if (_available && _firstRead && _operation == 'read') return AnimeSkeleton.rows();
    if (_failed || _repoFailed && tab == AnimeExtensionsTab.repositories) {
      return CampusLoadError(message: '读取扩展失败', onRetry: () => _reload(refreshCatalogs: true));
    }
    if (tab == AnimeExtensionsTab.installed) {
      if (_installed.isEmpty) return _welcome();
      if (_sorting) {
        final items = _installed.values.toList();
        return ReorderableListView.builder(
          buildDefaultDragHandles: false,
          onReorderItem: _move,
          itemCount: items.length,
          padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
          itemBuilder: (_, index) => Padding(
            key: ValueKey(items[index].id),
            padding: const EdgeInsets.only(bottom: CampusGap.small),
            child: _item(items[index], sortIndex: index),
          ),
        );
      }
    }
    if (tab == AnimeExtensionsTab.repositories && !_loaded && _busy) return AnimeSkeleton.rows();
    final rows = tab == AnimeExtensionsTab.repositories ? _repoRows() : _sourceRows(tab);
    return ListView.separated(
      key: PageStorageKey(tab),
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      itemBuilder: (context, index) => rows[index](context),
      separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
      itemCount: rows.length,
    );
  }

  void _finishMode() => setState(() {
    _sorting = false;
    _finishSelection();
  });

  @override
  Widget build(BuildContext context) {
    final mode = _selecting || _sorting;
    final locked = _busy || mode;
    return PopScope(
      canPop: !mode && (!const {'add', 'repos', 'center'}.contains(_operation) || !_isCurrent()),
      onPopInvokedWithResult: (popped, _) {
        if (!popped && mode) _finishMode();
      },
      child: Scaffold(
        appBar: CampusModuleBar(
          title: Text(
            _selecting
                ? '已选 ${_selection.length} 项'
                : _sorting
                ? '番源排序'
                : '扩展管理',
          ),
          onBack: mode ? _finishMode : null,
          closing: mode,
          actions: [
            if (_available && !mode)
              CampusRefreshButton(
                label: '检查全部更新',
                onPressed: _busy
                    ? null
                    : _tab == AnimeExtensionsTab.rules && _hasShop
                    ? _openShop
                    : _checkUpdates,
                busy: _operation == 'check',
              ),
            if (_tab == AnimeExtensionsTab.repositories &&
                _repos.any((r) => r.trust != AnimeExtensionTrust.officialSigned))
              CampusMenuButton(label: '仓库管理', onOpen: _busy ? null : _repoActions, busy: _operation == 'repos'),
            if (_selecting ||
                !_sorting &&
                    _tab != AnimeExtensionsTab.repositories &&
                    (_matching(_tab).any(_canToggle) || _tab == AnimeExtensionsTab.installed && _installed.length > 1))
              CampusMenuButton(label: '番源管理', onOpen: _busy ? null : _batch, busy: _operation == 'batch'),
            if (_sorting)
              CampusGlassCircleButton(
                label: '完成排序',
                icon: const CampusIcon(CampusIcons.check),
                size: 44,
                busy: _busy,
                onPressed: _busy ? null : _finishMode,
              ),
          ],
        ),
        body: SafeArea(
          bottom: false,
          child: AnimeContent(
            width: AnimeWidth.list,
            child: Column(
              children: [
                IgnorePointer(
                  ignoring: locked,
                  child: CampusTabs<AnimeExtensionsTab>(
                    values: AnimeExtensionsTab.values,
                    label: (tab) => switch (tab) {
                      AnimeExtensionsTab.installed => '已安装',
                      AnimeExtensionsTab.repositories => '仓库',
                      AnimeExtensionsTab.rules => '规则',
                    },
                    count: (tab) => switch (tab) {
                      AnimeExtensionsTab.installed => _installed.length,
                      AnimeExtensionsTab.repositories => _repos.length,
                      AnimeExtensionsTab.rules => _installed.values.where((row) => row.isKazumi).length,
                    },
                    controller: _pages,
                    selected: _tab,
                    onSelected: _goTo,
                  ),
                ),
                Expanded(
                  child: CampusSlideScope(
                    listenable: _pages,
                    child: PageView.builder(
                      controller: _pages,
                      itemCount: AnimeExtensionsTab.values.length,
                      physics: locked ? const NeverScrollableScrollPhysics() : null,
                      onPageChanged: (index) => _selectTab(AnimeExtensionsTab.values[index]),
                      itemBuilder: (_, index) => CampusScrollFade(child: _body(AnimeExtensionsTab.values[index])),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
