import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_catalog.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_plugin_icon.dart';
import 'package:superxd/toolbox/manga/manga_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/plugin_hub_sheet.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

// [人工决策-2026-12-24 17:20:00] 插件中心只固定这一个目录与公钥，其他仓库不继承信任。
final _hubUrl = Uri.parse(kOfficialPluginHubMangaCatalogUrl);
final _hubKey = MangaRepoSigningKey(
  keyId: kOfficialPluginHubKeyId,
  publicKey: kOfficialPluginHubPublicKey,
);

class MangaExtensionsPage extends StatefulWidget {
  const MangaExtensionsPage({
    super.key,
    required this.runtime,
    required this.service,
    required this.controller,
    this.active = true,
    this.incognito = false,
    required this.detailBuilder,
    required this.onSources,
    required this.onSelectionChanged,
    this.onRouteChanged,
    this.host,
  });

  const MangaExtensionsPage.repositories({
    required this.detailBuilder,
    super.key,
    required this.runtime,
    required this.service,
    required this.controller,
  }) : active = true, incognito = false, onSources = null, onSelectionChanged = null, onRouteChanged = null, host = null;

  final MangaDetailBuilder detailBuilder;
  final ToolboxRuntime runtime;
  final MangaService service;
  final ScrollController controller;
  final bool active;
  final bool incognito;
  final VoidCallback? onSources;
  // 多选状态、已选数或回读期间的操作可用性变化时通知顶栏。
  final VoidCallback? onSelectionChanged;
  final ValueChanged<String>? onRouteChanged;
  final MangaShellHost? host;

  @override
  State<MangaExtensionsPage> createState() => MangaExtensionsPageState();
}

typedef _Offer = ({MangaExtensionRepoSummary repo, MangaCatalogPlugin plugin, bool compatible});

extension on MangaExtensionRepoSummary {
  String get label => url == _hubUrl && signingKey == _hubKey ? '插件中心' : name ?? url.host;
  String? get signerSuffix => (signingKey ?? verifiedSigner)?.fingerprint.substring(60);

  // 同一地址重新固定其他公钥后，旧安装仍属原来的签名者。
  bool owns(MangaInstalledPluginSummary installed) =>
      id == installed.repoId && repoIdentityKey == installed.repoIdentityKey;
}

extension on _Offer {
  bool sameTarget(_Offer? other) => other != null && repo.id == other.repo.id &&
      repo.repoIdentityKey == other.repo.repoIdentityKey && plugin.id == other.plugin.id &&
      plugin.version == other.plugin.version && plugin.sha256 == other.plugin.sha256;

  bool matchesPending(MangaInstalledPluginSummary installed) =>
      plugin.version == installed.pendingUpgrade?.version && plugin.sha256 == installed.pendingSha256;
}

Widget _installedIcon(MangaInstalledPluginSummary plugin) => plugin.corrupted
    ? const SizedBox.square(dimension: 40, child: Center(child: CampusIcon(CampusIcons.warning)))
    : MangaPluginIcon(iconPath: plugin.pendingIconPath ?? plugin.iconPath);

Widget _availableIcon(MangaService service, _Offer offer, {bool active = true}) => MangaPluginIcon.catalog(
  workspace: service.workspace,
  repoId: offer.repo.id,
  plugin: offer.plugin,
  active: active,
);

typedef _Entry<T> = ({T item, String search, Set<String> languages});
typedef _Catalog = ({
  List<_Entry<MangaInstalledPluginSummary>> installed,
  List<_Entry<MangaInstalledPluginSummary>> pending,
  Map<String, MangaInstalledPluginSummary> byId,
  Map<String, MangaExtensionRepoSummary> origins,
  Set<String> collisions,
  Map<String, _Offer> offers,
  List<_Entry<_Offer>> available,
  List<String> languages,
  List<MangaExtensionRepoSummary> repos,
});

extension on _Catalog {
  String provenance(MangaPluginVersion version, String id, MangaExtensionRepoSummary? repo) => [
    'v$version',
    if (repos.length > 1) ...[
      repo?.label ?? '原仓库已移除',
      if (collisions.contains(id)) ?repo?.signerSuffix,
    ],
  ].join(' · ');

  _Offer? upgrade(MangaInstalledPluginSummary installed) {
    final offer = offers[installed.id];
    return offer != null && offer.plugin.version.compareTo(installed.manifest.version) > 0 ? offer : null;
  }
}

enum _BatchAction { enable, disable, select }

class MangaExtensionsPageState extends State<MangaExtensionsPage> {
  late Future<_Catalog> _catalog = _load();
  final _search = TextEditingController();
  String _query = '';
  String _language = '';
  MangaExtensionRepoSummary? _changingRepo;
  bool _addingHub = false;
  (int, int) _catalogRevision = (-1, -1);
  (int, int) get _currentCatalog => (widget.service.restoreRevision, widget.service.extensionRevision);
  // 五栏中正在提交的启用或停用操作。回读结束前保留底栏并消费返回。
  _BatchAction? _submitting;
  int _selectionRevision = 0;
  bool _selecting = false;
  bool get selecting => _selecting;
  final _selected = <String>{};
  // 正在显示的快照。顶栏计数和批量按钮都按它筛选，重读期间保持一致。
  _Catalog? _shown;
  bool _catalogLoading = true;

  String _languageOf(_Catalog data) =>
      data.languages.length > 1 && data.languages.contains(_language) ? _language : '';

  List<T> _matching<T>(_Catalog data, List<_Entry<T>> rows) {
    final language = _languageOf(data);
    return [
      for (final row in rows)
        if ((language.isEmpty || row.languages.contains(language)) && row.search.contains(_query)) row.item,
    ];
  }

  List<MangaInstalledPluginSummary> get _visiblePlugins {
    final data = _shown;
    if (data == null) return const [];
    return [
      for (final plugin in [..._matching(data, data.pending), ..._matching(data, data.installed)])
        if (_operable(plugin)) plugin,
    ];
  }

  Set<String> get _visibleIds => {for (final plugin in _visiblePlugins) plugin.id};

  // 浏览与迁移共用同一份筛选快照。反选清空后仍显示「已选 0 项」。
  AppBar selectionBar(BuildContext context, {required VoidCallback onBack}) {
    final ids = _visibleIds;
    final count = ids.where(_selected.contains).length;
    return mangaAppBar(
      context,
      '已选 $count 项',
      compactTitle: '$count 项',
      closing: true,
      onBack: onBack,
      incognito: widget.incognito,
      showIncognitoIcon: widget.host == null,
      actions: mangaSelectionActions(
        allSelected: ids.isNotEmpty && ids.every(_selected.contains),
        enabled: _canChangeSelection && ids.isNotEmpty,
        onToggleAll: _toggleAll,
        onInvert: _invertSelection,
      ),
    );
  }

  bool get _changing =>
      _addingHub ||
      _changingRepo != null ||
      widget.service.checkingExtensions.value ||
      widget.service.extensionUpdates.value != null ||
      widget.service.extensionToggles.value != null;

  // 顶栏不在正文的 CampusReloadGuard 内。旧回调也要复核，回读时仍可关闭多选。
  bool get _canChangeSelection => mounted && widget.active && !_changing && !_catalogLoading &&
      _submitting == null && _shown != null && _catalogRevision == _currentCatalog;

  bool closeSelection() {
    if (!_selecting) return false;
    _exitSelection();
    return true;
  }

  @override
  void initState() {
    super.initState();
    _search.addListener(_searchChanged);
    widget.service.addListener(_refreshCatalog);
  }

  @override
  void dispose() {
    _flash?.cancel();
    final host = widget.host;
    if (_selecting && host != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => host.clearReplacement(this));
    }
    _search.removeListener(_searchChanged);
    widget.service.removeListener(_refreshCatalog);
    _search.dispose();
    super.dispose();
  }

  // 下载队列等普通通知也会触发首页刷新，只在恢复或扩展修订变化时重新读取和验签。
  bool get _needsCatalog => widget.active && !_changing && _catalogRevision != _currentCatalog;

  void _refreshCatalog() {
    if (_needsCatalog) {
      if (_catalogRevision.$1 != widget.service.restoreRevision && _selecting) _exitSelection();
      _reload();
    }
  }

  @override
  void didUpdateWidget(MangaExtensionsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_selecting && (!widget.active || oldWidget.service != widget.service || oldWidget.host != widget.host)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        oldWidget.host?.clearReplacement(this);
        if (mounted && _selecting) _notifySelection();
      });
    }
    // 离开扩展栏期间，用户可能从更多页添加或移除了仓库。
    if (!widget.active || widget.service != oldWidget.service) {
      _selecting = false;
      _submitting = null;
      _selected.clear();
    }
    if (widget.service != oldWidget.service) {
      oldWidget.service.removeListener(_refreshCatalog);
      widget.service.addListener(_refreshCatalog);
      _catalog = _load();
    } else if (_needsCatalog) {
      _catalog = _load();
    }
  }

  Future<_Catalog> _load() => readMangaData(() async {
    _catalogLoading = true;
    _catalogRevision = _currentCatalog;
    final workspace = widget.service.workspace;
    final plugins = widget.onSources == null ? const <MangaInstalledPluginSummary>[] : await widget.service.installedExtensions();
    final repos = await workspace.extensionRepos();
    final byId = {for (final p in plugins) p.id: p};
    final repoById = {for (final repo in repos) repo.id: repo};
    final origins = <String, MangaExtensionRepoSummary>{};
    final offers = <String, _Offer>{};
    final seenIds = <String>{}, collisions = <String>{};
    final available = <_Entry<_Offer>>[];
    final languages = <String>{};
    // 每份目录只建立一次搜索索引，输入和切换语言时不再读取或验签。
    _Entry<T> entry<T>(T item, List<String> names, Iterable<String> tags) {
      final codes = tags.map(mangaLanguageCode).toSet();
      languages.addAll(codes);
      return (item: item, search: mangaSearchIndexText(names), languages: codes);
    }
    final installed = <_Entry<MangaInstalledPluginSummary>>[];
    final pending = <_Entry<MangaInstalledPluginSummary>>[];
    for (final plugin in plugins) {
      final repo = repoById[plugin.repoId];
      if (repo != null && repo.owns(plugin)) origins[plugin.id] = repo;
      final manifest = plugin.manifest;
      final row = entry(plugin, [plugin.id, manifest.name, for (final s in manifest.sources) s.name],
          manifest.sources.map((s) => s.language));
      (plugin.pendingUpgrade == null ? installed : pending).add(row);
    }
    for (final repo in widget.onSources == null ? const <MangaExtensionRepoSummary>[] : repos) {
      for (final item in repo.plugins) {
        if (item.withdrawn) continue;
        if (!seenIds.add(item.id)) collisions.add(item.id);
        final plugin = byId[item.id];
        final offer = (repo: repo, plugin: item, compatible: repo.isCompatible(item));
        if (plugin == null || !repo.owns(plugin)) {
          if (plugin != null) collisions.add(item.id);
          available.add(entry(offer, [item.id, item.name], item.languages));
        } else if (!plugin.corrupted) {
          // 同版本也须核对摘要、兼容性与更新说明，批末还要核对是否已撤回。
          offers[item.id] = offer;
        }
      }
    }
    return (
      installed: installed,
      pending: pending,
      byId: byId,
      origins: origins,
      collisions: collisions,
      offers: offers,
      available: available,
      languages: languages.toList()..sort(),
      repos: repos,
    );
  });

  void _reload() => _changeSelection(() {
    _catalog = _load();
  });

  static bool _operable(MangaInstalledPluginSummary plugin) => !plugin.corrupted && !plugin.revoked;

  // [人工决策-2026-12-22 17:36:37] 搜索和语言切换清空已选扩展，批量操作只提交当前匹配项。
  void _searchChanged() {
    final query = normalizeMangaSearchText(_search.text);
    if (query == _query) return;
    _changeSelection(() {
      _query = query;
      _selected.clear();
    });
  }

  void _filterLanguage(String value) {
    if (value == _language) return;
    _changeSelection(() {
      _language = value;
      _selected.clear();
    });
  }

  void _notifySelection() {
    _selectionRevision++;
    final host = widget.host;
    if (host != null) {
      if (_selecting) {
        if (!host.setReplacement(this, _selectionButtons(_visiblePlugins, busy: !_canChangeSelection))) {
          _selecting = false;
          _submitting = null;
          _selected.clear();
        }
      } else {
        host.clearReplacement(this);
      }
    }
    widget.onSelectionChanged?.call();
  }

  void _changeSelection(VoidCallback change) {
    setState(change);
    if (_selecting) _notifySelection();
  }

  void _enterSelection([String? initialId]) {
    if (!_canChangeSelection) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _selecting = true;
      if (initialId != null) _selected.add(initialId);
    });
    _notifySelection();
  }

  void _exitSelection() {
    if (_changing || _submitting != null) return;
    setState(() {
      _selecting = false;
      _selected.clear();
    });
    _notifySelection();
  }

  void _toggleSelected(String id) {
    if (!_selecting || !_canChangeSelection) return;
    _changeSelection(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  void _toggleAll() {
    if (!_selecting || !_canChangeSelection) return;
    final ids = _visibleIds;
    final clear = ids.every(_selected.contains);
    _changeSelection(() {
      if (clear) {
        _selected.removeAll(ids);
      } else {
        _selected.addAll(ids);
      }
    });
  }

  void _invertSelection() {
    if (!_selecting || !_canChangeSelection) return;
    final ids = _visibleIds;
    _changeSelection(() {
      for (final id in ids) {
        if (!_selected.remove(id)) _selected.add(id);
      }
    });
  }

  bool _foreground(MangaService service) => widget.active && widget.service == service &&
      ModalRoute.isCurrentOf(context) != false && mangaRouteForeground(service);

  // 锁屏遮罩不改变当前路由，菜单返回时还需核对锁和目录修订。
  (int, int, int) get _batchRevision => (widget.service.lockRevision, widget.service.restoreRevision, widget.service.extensionRevision);

  Future<void> _toggleBatch(List<MangaInstalledPluginSummary> targets, {required bool enabled}) async {
    if (targets.isEmpty || !_canChangeSelection || !_foreground(widget.service)) return;
    FocusScope.of(context).unfocus();
    final service = widget.service;
    final embedded = _selecting && widget.host != null;
    final action = enabled ? _BatchAction.enable : _BatchAction.disable;
    if (embedded) {
      if (!widget.host!.ownsReplacement(this)) return;
      _changeSelection(() => _submitting = action);
    } else if (_selecting) {
      _exitSelection();
    }
    try {
      await _applyBatch(service, targets, enabled);
    } finally {
      if (embedded && mounted && widget.service == service && _submitting == action) {
        _submitting = null;
        _exitSelection();
      }
    }
  }

  Future<void> _applyBatch(MangaService service, List<MangaInstalledPluginSummary> targets, bool enabled) async {
    final revision = (service.lockRevision, service.restoreRevision);
    bool current() => _foreground(service) && revision == (service.lockRevision, service.restoreRevision);
    final unchecked = await service.setExtensionsEnabled(targets, enabled: enabled);
    if (!mounted || !current()) return;
    final _Catalog data;
    try {
      data = await _catalog;
    } catch (_) {
      if (mounted && current()) {
        showCampusToast(context, unchecked.isEmpty ? '无法核对操作结果，请重新读取' : '停用或验证会话清理失败，请重新核对');
      }
      return;
    }
    if (!mounted || !current()) return;
    final ids = {for (final plugin in targets) plugin.id};
    var applied = 0;
    var cleanupFailures = 0;
    for (final row in [...data.installed, ...data.pending]) {
      final plugin = row.item;
      if (!ids.contains(plugin.id) || plugin.corrupted || plugin.enabled != enabled) continue;
      if (!enabled && unchecked.contains(plugin.id)) cleanupFailures++;
      if (!plugin.revoked) applied++;
    }
    final failed = targets.length - applied;
    final verb = enabled ? '启用' : '停用';
    showCampusToast(context, [
      '已$verb $applied 个扩展',
      if (failed > 0) '$failed 个$verb失败',
      if (cleanupFailures > 0) '$cleanupFailures 个扩展的验证会话清理失败',
    ].join('，'));
  }

  Future<void> _batchMenu(BuildContext anchor, List<MangaInstalledPluginSummary> operable) async {
    if (_changing) return;
    final service = widget.service;
    final revision = _batchRevision;
    final disabled = [for (final plugin in operable) if (!plugin.enabled) plugin];
    final enabled = [for (final plugin in operable) if (plugin.enabled) plugin];
    final action = await showCampusMenu<_BatchAction>(
      anchor,
      items: [
        if (disabled.isNotEmpty)
          CampusMenuItem(value: _BatchAction.enable, label: '全部启用 (${disabled.length})', icon: CampusIcons.success),
        if (enabled.isNotEmpty)
          CampusMenuItem(value: _BatchAction.disable, label: '全部停用 (${enabled.length})', icon: CampusIcons.stop),
        const CampusMenuItem(value: _BatchAction.select, label: '批量选择', icon: CampusIcons.selectMultiple),
      ],
    );
    // 菜单打开期间锁过屏或目录已变时，菜单里的数量和名单都已过期。
    if (action == null || !mounted || !_foreground(service) || revision != _batchRevision) return;
    switch (action) {
      case _BatchAction.enable:
        await _toggleBatch(disabled, enabled: true);
      case _BatchAction.disable:
        await _toggleBatch(enabled, enabled: false);
      case _BatchAction.select:
        _enterSelection();
    }
  }

  List<_Offer> _upgrades(_Catalog data) => [
    for (final installed in [..._matching(data, data.pending), ..._matching(data, data.installed)])
      if (data.upgrade(installed) case final offer? when _operable(installed) && offer.compatible &&
          !offer.matchesPending(installed) && widget.service.canBatchUpdate(offer.repo))
        offer,
  ];

  Future<void> _updateAll(List<_Offer> requested) async {
    // [人工决策-2026-12-24 17:20:00] 可信仓库直接更新当前匹配项，扩大的权限在详情里单独批准。
    if (!_canChangeSelection || _selecting || !_foreground(widget.service)) return;
    final targets = {for (final offer in requested) offer.plugin.id: offer};
    final offers = _upgrades(_shown!).where((offer) => offer.sameTarget(targets[offer.plugin.id])).toList();
    if (offers.isEmpty) return;
    FocusScope.of(context).unfocus();
    final service = widget.service;
    final revision = (service.lockRevision, service.restoreRevision);
    bool active() => mounted && _foreground(service) && revision == (service.lockRevision, service.restoreRevision);
    await service.updateExtensions([for (final offer in offers) (repoId: offer.repo.id, plugin: offer.plugin)]);
    if (!active()) return;
    // 批末已触发本页重读。复用同一快照核对安装及权限审查结果。
    final _Catalog data;
    try {
      data = await _catalog;
    } catch (_) {
      // readMangaData 已记录错误，页面提供重试。
      if (mounted && active()) showCampusToast(context, '无法核对更新结果，请重新读取');
      return;
    }
    if (!mounted || !active()) return;
    var applied = 0;
    var pending = 0;
    final retry = <_Offer>[];
    for (final offer in offers) {
      final id = offer.plugin.id;
      final plugin = data.byId[id];
      final current = data.offers[id];
      if (plugin == null || !_operable(plugin) || !offer.repo.owns(plugin) ||
          current == null || !current.compatible || !offer.sameTarget(current)) {
        continue;
      }
      if (plugin.manifest.version == offer.plugin.version && plugin.sha256 == offer.plugin.sha256) {
        applied++;
      } else if (offer.matchesPending(plugin)) {
        pending++;
      } else if (data.upgrade(plugin) != null && service.canBatchUpdate(current.repo)) {
        retry.add(current);
      }
    }
    final failed = offers.length - applied - pending;
    final batch = _batchRevision;
    showCampusToast(context, '已更新 $applied · 待审 $pending · 失败 $failed',
      action: retry.isEmpty ? null : '重试失败项',
      onAction: () {
        if (active() && batch == _batchRevision) _updateAll(retry);
      },
    );
  }

  Future<void> _checkUpdates() async {
    final service = widget.service;
    if (_changing || !_foreground(service)) return;
    try {
      final result = await service.checkExtensionUpdates();
      if (result == null || !mounted || !_foreground(service)) return;
      if (result.failed > 0) {
        showCampusToast(context, '已检查 ${result.total} 个仓库，${result.failed} 个失败');
      } else {
        showCampusToast(context, result.changed ? '扩展目录已更新' : '扩展目录已是最新');
      }
    } catch (error, stack) {
      if (mounted && _foreground(service)) {
        showMangaError(context, error, stack, message: _repoError(error, '检查扩展更新失败'));
      }
    }
  }

  Future<void> _addHub() async {
    final service = widget.service;
    if (_changing || !_foreground(service)) return;
    setState(() => _addingHub = true);
    try {
      await service.changeExtension(() => service.workspace.addExtensionRepo(_hubUrl, consent: true, pinnedKey: _hubKey));
      if (mounted && _foreground(service)) showCampusToast(context, '已添加 SuperXD 插件中心');
    } catch (error, stack) {
      if (mounted && _foreground(service)) {
        showMangaError(context, error, stack, message: _repoError(error, '添加插件中心失败'));
      }
    } finally {
      _addingHub = false;
      if (mounted) _reload();
    }
  }

  Future<void> _repoDetails(MangaExtensionRepoSummary repo) async {
    if (!mounted || _changing || _catalogLoading || _shown?.repos.contains(repo) != true || !_foreground(widget.service)) return;
    final service = widget.service, workspace = service.workspace;
    var revision = _batchRevision;
    bool stale() => !mounted || !widget.active || widget.service != service || revision != _batchRevision;
    bool active() => !stale() && mangaRouteForeground(service);
    // PIN 遮罩不改变当前路由。只撤销本次打开的两层，解锁后须从重读的仓库重新进入。
    final changes = Listenable.merge([service.lockChanges, service]);
    Future<T?> showRepoSheet<T>(BuildContext owner, WidgetBuilder builder) => showCampusSheet<T>(
      context: owner,
      builder: (sheet) => ListenableBuilder(
        listenable: changes,
        child: Builder(builder: builder),
        builder: (_, child) {
          if (stale()) {
            final route = ModalRoute.of(sheet)!;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (route.isActive && stale()) route.navigator?.removeRoute(route);
            });
          }
          return child!;
        },
      ),
    );
    final hub = repo.url == _hubUrl && repo.signingKey == _hubKey;
    PluginCatalogInfo info(MangaExtensionRepoSummary r) {
      final key = r.signingKey ?? r.verifiedSigner;
      return (
        version: r.version, count: r.verifiedSigner == null || r.verifiedSigner != key ? null : r.plugins.length,
        fingerprint: key?.formattedFingerprint, keyId: key?.keyId,
      );
    }
    final remove = await showRepoSheet<bool>(
      context,
      (_) => PluginRepoSheet(
        repoId: repo.id, url: repo.url, name: hub ? 'SuperXD 插件中心' : repo.name ?? repo.url.host,
        trust: hub ? '已固定公钥' : repo.official ? '官方签名' : '第三方 · 已固定公钥',
        initial: info(repo),
        service: service.lockChanges, active: active,
        routes: hub && workspace is EndpointRouteProvider ? (workspace as EndpointRouteProvider).endpointRoutes : null,
        probe: workspace is PluginCatalogProbe ? workspace as PluginCatalogProbe : null,
        pushSheet: showRepoSheet<void>,
        classifyFailure: (error) => switch (error) {
          MangaPluginDigestMismatch() || MangaRepoErrors.keyConflict || MangaRepoErrors.expired ||
              MangaRemoteException(code: MangaErrorCode.corrupt) =>
              EndpointFailureClass.signatureOrHashInvalid,
          MangaRemoteException(code: MangaErrorCode.timeout) => EndpointFailureClass.timeout,
          MangaRemoteException(code: MangaErrorCode.rateLimited) => EndpointFailureClass.rateLimited,
          MangaRemoteException(code: MangaErrorCode.restricted) => EndpointFailureClass.policyDenied,
          _ => EndpointFailureClass.transportError,
        },
        refresh: (current) async {
          if (!current() || _changing) throw StateError('仓库已变化');
          try {
            await service.changeExtension(() => workspace.refreshExtensionRepo(repo.id));
          } finally {
            revision = (revision.$1, revision.$2, revision.$3 + 1);
          }
          if (!current()) throw StateError('仓库已变化');
          final saved = (await _catalog).repos.singleWhere((r) =>
              r.id == repo.id && r.url == repo.url && r.signingKey == repo.signingKey);
          return info(saved);
        },
        remove: (sheet) async {
          final ok = await showCampusConfirm(
            sheet, title: '移除仓库？',
            message: '${repo.url.host}\n移除后不再接收此仓库更新，已安装扩展仍保留并可随时卸载。',
            action: '移除', destructive: true,
          );
          if (ok && active() && sheet.mounted && ModalRoute.isCurrentOf(sheet) == true) Navigator.pop(sheet, true);
        },
      ),
    );
    if (!mounted || widget.service != service) return;
    if (service.lockRevision != revision.$1) _reload();
    if (remove == true && active() && _foreground(service)) await _changeRepo(repo, _RepoAction.remove);
  }

  Future<void> _changeRepo(MangaExtensionRepoSummary repo, _RepoAction action) async {
    if (_changing || !_foreground(widget.service)) return;
    final service = widget.service;
    final remove = action == _RepoAction.remove;
    setState(() => _changingRepo = repo);
    try {
      await service.changeExtension(() => remove
          ? service.workspace.removeExtensionRepo(repo.id)
          : service.workspace.refreshExtensionRepo(repo.id));
      if (mounted && widget.active) showCampusToast(context, remove ? '已移除仓库' : '仓库已刷新');
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: _repoError(error, remove ? '移除仓库失败' : '刷新仓库失败'));
    } finally {
      _changingRepo = null;
      if (mounted) _reload();
    }
  }

  Future<void> _details({MangaInstalledPluginSummary? installed, _Offer? offer}) async {
    if (_changing || _catalogLoading || _catalogRevision != _currentCatalog || !_foreground(widget.service)) return;
    if (installed != null && _shown?.byId[installed.id] != installed) return;
    FocusScope.of(context).unfocus();
    final service = widget.service;
    final runtime = widget.runtime;
    final onRouteChanged = widget.onRouteChanged;
    // 在推入前固定详情所依据的修订，添加仓库表单不依赖目录快照。
    final revision = installed == null && offer == null ? null : service.extensionRevision;
    final result = await showCampusSheet<MangaPluginSourceDef>(
      context: context,
      builder: (_) => _ExtensionSheet(
        service: service,
        runtime: runtime,
        revision: revision,
        installed: installed,
        repo: installed == null ? offer?.repo : _shown?.origins[installed.id],
        offer: installed == null ? offer : _shown?.upgrade(installed),
        onRouteChanged: onRouteChanged,
        onChanged: () {
          if (mounted) _reload();
        },
      ),
    );
    if (!mounted || result == null || revision != service.extensionRevision || !_foreground(service)) return;
    await openMangaCatalog(
      context, service, runtime, result.instanceId, result.name,
      detailBuilder: widget.detailBuilder,
      source: result,
      onRouteChanged: () => onRouteChanged?.call(result.instanceId),
      remember: !widget.incognito,
      verify: service.needsVerification(result.instanceId),
    );
    if (mounted) setState(() {});
  }

  String? _highlight;
  Timer? _flash;
  final _target = GlobalKey();

  // 列表按需构建。回到开头后逐屏定位，避免假设每个扩展标题等高。
  Future<void> revealPlugin(String id) async {
    final revision = _batchRevision;
    final service = widget.service;
    bool active() => mounted && _foreground(service) && _batchRevision == revision && _highlight == id;
    _flash?.cancel();
    _search.clear();
    _filterLanguage('');
    setState(() => _highlight = id);
    try {
      await _catalog;
    } catch (_) {
      // readMangaData 已记录失败，保留页面的重试入口。
      if (mounted && _highlight == id) setState(() => _highlight = null);
      return;
    }
    if (!mounted) return;
    final scroll = widget.controller;
    if (active() && scroll.hasClients) scroll.jumpTo(0);
    while (active()) {
      await WidgetsBinding.instance.endOfFrame;
      if (!active() || !scroll.hasClients) break;
      if (_target.currentContext case final target? when target.mounted) {
        await scroll.position.ensureVisible(target.findRenderObject()!, alignment: .35);
        if (active()) {
          _flash = Timer(const Duration(milliseconds: 550), () => setState(() => _highlight = null));
          return;
        }
        break;
      }
      final position = scroll.position;
      if (position.extentAfter <= 0 || position.viewportDimension <= 0) break;
      scroll.jumpTo(math.min(position.maxScrollExtent, position.pixels + position.viewportDimension));
    }
    if (mounted && _highlight == id) setState(() => _highlight = null);
  }

  Widget _plugin(_Catalog data, MangaInstalledPluginSummary plugin, {required bool busy}) {
    final offer = data.upgrade(plugin);
    final pending = plugin.pendingUpgrade;
    final version = plugin.revoked ? plugin.manifest.version : pending?.version ?? plugin.manifest.version;
    final verification = plugin.enabled && plugin.manifest.sources.any((s) => widget.service.needsVerification(s.instanceId));
    final state = switch (plugin) {
      MangaInstalledPluginSummary(corrupted: true) => '扩展损坏',
      MangaInstalledPluginSummary(revoked: true) => pending == null ? '已吊销' : '当前版已吊销，${pending.version} 待审',
      MangaInstalledPluginSummary(pendingUpgrade: != null) => '新增权限',
      _ when verification => '需要网页验证',
      _ when offer?.compatible == true => '可更新',
      _ => plugin.enabled ? '已启用' : '已停用',
    };
    final operable = _operable(plugin);
    final selected = _selecting && operable && _selected.contains(plugin.id);
    final row = _row(
      plugin.corrupted ? plugin.id : plugin.manifest.name,
      plugin.corrupted ? '' : data.provenance(version, plugin.id, data.origins[plugin.id]),
      state,
      _selecting
          ? (operable && !busy ? () => _toggleSelected(plugin.id) : null)
          : () => _details(installed: plugin),
      onLongPress: !_selecting && operable && !busy ? () => _enterSelection(plugin.id) : null,
      icon: _installedIcon(plugin),
      summary: offer?.compatible == false ? '升级需更新应用' : '',
      attention: pending != null || plugin.revoked || verification,
      selecting: _selecting,
      selected: selected,
    );
    return plugin.id == _highlight
        ? ColoredBox(key: _target, color: CampusPalette.of(context).selectedFill, child: row) : row;
  }

  Widget _available(_Catalog data, _Offer offer) {
    final plugin = offer.plugin;
    final installed = data.byId[plugin.id];
    final origin = data.origins[plugin.id]?.label ?? '其他仓库';
    return _row(
      plugin.name, data.provenance(plugin.version, plugin.id, offer.repo),
      installed != null ? '已从$origin安装' : offer.compatible ? '可安装' : '需更新应用',
      installed == null ? () => _details(offer: offer) : () => _details(installed: installed),
      icon: _availableIcon(widget.service, offer, active: widget.active),
      summary: plugin.summary,
    );
  }

  static final _titleNote = RegExp(r'^(.+?)（([^（）]+)）$');

  // 名称末尾的全角括号另起一行，避免窄屏折出孤字。读屏、搜索和详情仍用完整原名。
  Widget _row(String title, String version, String state, VoidCallback? action, {
    required Widget icon,
    VoidCallback? onLongPress,
    bool attention = false,
    String summary = '',
    bool selecting = false,
    bool selected = false,
  }) {
    final palette = CampusPalette.of(context);
    final split = _titleNote.firstMatch(title);
    final row = InkWell(
      onTap: action,
      onLongPress: onLongPress,
      child: Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.medium),
        child: Row(
          children: [
            icon,
            const SizedBox(width: CampusGap.medium),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (split == null)
                    BalancedText(title, style: Theme.of(context).textTheme.titleMedium)
                  else ...[
                    Semantics(
                      label: title,
                      excludeSemantics: true,
                      child: BalancedText(split[1]!, style: Theme.of(context).textTheme.titleMedium),
                    ),
                    ExcludeSemantics(child: BalancedText(split[2]!, style: TextStyle(color: palette.onSurfaceVariant))),
                  ],
                  if (summary.isNotEmpty)
                    Text(summary, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: palette.onSurfaceVariant)),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    spacing: CampusGap.small,
                    runSpacing: CampusGap.tight,
                    children: [
                      if (version.isNotEmpty)
                        DotSeparatedText(version, style: TextStyle(color: palette.onSurfaceVariant)),
                      BalancedText(state, style: TextStyle(color: attention ? palette.attentionText : palette.onSurfaceVariant)),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: CampusGap.tight),
            if (selecting)
              ExcludeSemantics(
                child: Checkbox(
                  value: selected,
                  onChanged: action == null ? null : (_) => action(),
                ),
              )
            else
              CampusIcon(CampusIcons.next, size: 20, color: palette.onSurfaceVariant),
          ],
        ),
      ),
    );
    if (!selecting) return row;
    return Semantics(
      checked: action == null ? null : selected,
      child: ColoredBox(
        color: selected ? palette.selectedFill : Colors.transparent,
        child: row,
      ),
    );
  }

  Widget _languageBar(List<String> languages, String selected) => SingleChildScrollView(
    key: const PageStorageKey('manga-extension-languages'),
    scrollDirection: Axis.horizontal,
    child: Row(
      spacing: CampusGap.small,
      children: [
        for (final language in ['', ...languages])
          Builder(
            builder: (chip) => CampusGlassChip(
              label: language.isEmpty ? '全部' : mangaLanguageLabel(language),
              selected: language == selected,
              onSelected: (_) {
                // 只带动这一行，不牵连外层列表和分栏。
                Scrollable.maybeOf(chip)?.position.ensureVisible(
                  chip.findRenderObject()!,
                  alignment: .5,
                  duration: MediaQuery.disableAnimationsOf(chip) ? Duration.zero : const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                );
                _filterLanguage(language);
              },
            ),
          ),
      ],
    ),
  );

  Widget _selectionButtons(List<MangaInstalledPluginSummary> operable, {required bool busy}) {
    final selected = [for (final plugin in operable) if (_selected.contains(plugin.id)) plugin];
    final disabled = [for (final plugin in selected) if (!plugin.enabled) plugin];
    final enabled = [for (final plugin in selected) if (plugin.enabled) plugin];
    final enableLabel = '启用 (${disabled.length})';
    final disableLabel = '停用 (${enabled.length})';
    // 独立扩展管理仍在正文显示两颗按钮。五栏内只保留一份操作，回读期间维持选择与忙态。
    if (widget.host != null) {
      final revision = _selectionRevision;
      CampusBatchButton button(List<MangaInstalledPluginSummary> targets, bool activate, String label) =>
          CampusBatchButton(
            label: label,
            compact: activate ? '启用' : '停用',
            icon: activate ? CampusIcons.success : CampusIcons.stop,
            destructive: !activate,
            busy: _submitting == (activate ? _BatchAction.enable : _BatchAction.disable),
            onTap: busy || targets.isEmpty ? null : () {
              if (mounted && _selecting && revision == _selectionRevision) _toggleBatch(targets, enabled: activate);
            },
          );
      return CampusBatchBar(
        count: selected.length,
        actions: [button(disabled, true, enableLabel), button(enabled, false, disableLabel)],
      );
    }
    final danger = CampusPalette.of(context).danger;
    final enable = mangaAction(
      enableLabel,
      CampusIcons.success,
      busy || disabled.isEmpty ? null : () => _toggleBatch(disabled, enabled: true),
      primary: disabled.isNotEmpty,
    );
    final disable = OutlinedButton.icon(
      style: busy || enabled.isEmpty ? null : OutlinedButton.styleFrom(foregroundColor: danger, iconColor: danger),
      onPressed: busy || enabled.isEmpty ? null : () => _toggleBatch(enabled, enabled: false),
      icon: const CampusIcon(CampusIcons.stop),
      label: Text(disableLabel),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final style = Theme.of(context).textTheme.bodyLarge;
        final label = math.max(
          campusTextWidth(context, enableLabel, style: style),
          campusTextWidth(context, disableLabel, style: style),
        );
        // 图标、图标间距和左右内边距与按钮主题一致。
        final needed = label + CampusGap.section + CampusGap.small + CampusGap.medium * 2;
        if (needed > (box.maxWidth - CampusGap.small) / 2) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [enable, disable]);
        }
        return Row(spacing: CampusGap.small, children: [Expanded(child: enable), Expanded(child: disable)]);
      },
    );
  }

  /// 常态只占一行：左侧是语言，没有语言可选时放全部更新或数量，右侧是批量菜单。
  /// 有语言时，更新、进度和独立页的多选操作另占一行。
  List<Widget> _toolRows(
    _Catalog data, {
    required int total,
    required List<MangaInstalledPluginSummary> operable,
    required List<_Offer> upgrades,
    required ({int done, int total})? updating,
    required ({bool enabled, int done, int total})? toggling,
    required bool busy,
  }) {
    final palette = CampusPalette.of(context);
    final chips = data.languages.length > 1;
    final menu = !_selecting && (operable.length >= 2 || operable.singleOrNull?.pendingUpgrade != null);
    final check = !_selecting && widget.service.canCheckExtensions && data.repos.isNotEmpty;
    final Widget? action;
    if (updating != null) {
      action = _BatchProgress('更新中', CampusIcons.download, done: updating.done, total: updating.total);
    } else if (_selecting) {
      action = widget.host == null ? _selectionButtons(operable, busy: busy) : null;
    } else if (upgrades.isNotEmpty) {
      action = Align(
        alignment: AlignmentDirectional.centerStart,
        child: mangaAction(
          '全部更新 (${upgrades.length})', CampusIcons.download, busy ? null : () => _updateAll(upgrades),
        ),
      );
    } else {
      action = null;
    }
    final Widget? leading;
    if (toggling != null) {
      leading = _BatchProgress(
        toggling.enabled ? '启用中' : '停用中', CampusIcons.puzzle, done: toggling.done, total: toggling.total,
      );
    } else if (chips) {
      leading = _languageBar(data.languages, _languageOf(data));
    } else {
      leading = action ?? (menu || check ? Text('$total 个扩展', style: Theme.of(context).textTheme.bodyMedium) : null);
    }
    return [
      if (leading != null)
        Row(
          children: [
            Expanded(child: leading),
            if (check)
              IconButton(
                tooltip: '检查扩展更新',
                onPressed: busy || widget.service.checkingExtensions.value ? null : _checkUpdates,
                icon: widget.service.checkingExtensions.value
                    ? const CampusLoader(size: 20)
                    : const CampusIcon(CampusIcons.sync, size: 20),
              ),
            if (menu)
              SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: Builder(
                  builder: (anchor) => IconButton(
                    tooltip: '批量操作',
                    padding: EdgeInsets.zero,
                    onPressed: busy ? null : () => _batchMenu(anchor, operable),
                    icon: CampusIcon(CampusIcons.manage, size: 20, color: busy ? null : palette.onSurfaceVariant),
                  ),
                ),
              ),
          ],
        ),
      if (chips && action != null) action,
    ];
  }

  Widget _content(_Catalog data) {
    // [人工决策-2026-12-26 19:55:00] 已移除内置参考源（替代 2026-12-22 17:36:37 决定）；无已安装、待审及可安装扩展时展示首次引导。
    final firstUse = widget.onSources != null && data.repos.every((repo) => repo.official) &&
        !data.available.any((row) => row.item.compatible) &&
        data.installed.isEmpty && data.pending.isEmpty;
    final searchable = widget.onSources != null &&
        (data.installed.isNotEmpty || data.pending.isNotEmpty || data.available.isNotEmpty);
    final pending = _matching(data, data.pending);
    final installed = _matching(data, data.installed);
    final available = _matching(data, data.available);
    final upgrades = _upgrades(data);
    final operable = [
      for (final plugin in [...pending, ...installed])
        if (_operable(plugin)) plugin,
    ];
    final showHub = !data.repos.any((repo) => repo.url == _hubUrl);
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.service.extensionUpdates, widget.service.extensionToggles, widget.service.checkingExtensions,
      ]),
      builder: (_, _) {
        final updateProgress = widget.service.extensionUpdates.value;
        final toggleProgress = widget.service.extensionToggles.value;
        final busy = _changing;
        final noMatches = _selecting
            ? pending.isEmpty && installed.isEmpty
            : pending.isEmpty && installed.isEmpty && available.isEmpty;
        return CustomScrollView(
          key: const PageStorageKey('manga-extensions'),
          controller: widget.controller,
          physics: const AlwaysScrollableScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            if (searchable)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: CampusGap.small,
                    children: [
                      CampusSearchField(
                        controller: _search, hint: '搜索扩展', enableIMEPersonalizedLearning: !widget.incognito,
                      ),
                      ..._toolRows(
                        data,
                        total: pending.length + installed.length + available.length,
                        operable: operable,
                        upgrades: upgrades,
                        updating: updateProgress,
                        toggling: toggleProgress,
                        busy: busy,
                      ),
                      if (noMatches) ...[
                        Center(child: Text(_selecting ? '没有匹配的已安装扩展' : '没有匹配的扩展')),
                        Center(
                          child: mangaAction('重置筛选', CampusIcons.restore, () {
                            _search.clear();
                            _filterLanguage('');
                          }),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            if (!searchable && data.repos.isNotEmpty && widget.service.canCheckExtensions)
              SliverToBoxAdapter(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                    child: mangaAction(
                      '检查扩展更新', CampusIcons.sync, busy ? null : _checkUpdates,
                      busy: widget.service.checkingExtensions.value,
                    ),
                  ),
                ),
              ),
            for (final (title, plugins) in [('待审更新', pending), ('已安装', installed)])
              MangaBrowseSection<MangaInstalledPluginSummary>(
                key: ValueKey(title),
                title: title,
                items: plugins,
                keyOf: (plugin) => ValueKey(plugin.id),
                row: (plugin) => _plugin(data, plugin, busy: busy),
              ),
            if (!_selecting) ...[
              if (firstUse || showHub)
                MangaBrowseSection<(String, IconData, VoidCallback?)>(
                  items: [
                    if (showHub) ('一键添加 SuperXD 插件中心', CampusIcons.puzzle, _addHub),
                    if (firstUse) ...[
                      ('安装签名扩展', CampusIcons.download, _details),
                      ('添加自托管服务', CampusIcons.web, widget.onSources),
                    ],
                  ],
                  keyOf: (item) => ValueKey(item.$1),
                  row: (item) => MangaSettingRow(
                    label: item.$1, icon: item.$2, onTap: busy ? null : item.$3,
                    trailing: _addingHub && item.$3 == _addHub ? const CampusLoader(size: 20) : null,
                  ),
                ),
              for (final compatible in [true, false, null])
                MangaBrowseSection<_Offer>(
                  key: ValueKey(compatible),
                  title: compatible == null ? '其他仓库' : compatible ? '可安装' : '暂不可安装',
                  items: [
                    for (final offer in available)
                      if (data.byId.containsKey(offer.plugin.id) ? compatible == null : offer.compatible == compatible) offer,
                  ],
                  keyOf: (offer) => ValueKey((offer.repo.id, offer.plugin.id)),
                  row: (offer) => _available(data, offer),
                ),
              MangaBrowseSection<MangaExtensionRepoSummary?>(
                title: '签名仓库',
                items: [...data.repos, if (!firstUse) null],
                keyOf: (repo) => ValueKey(repo?.id),
                row: (repo) => repo == null
                    ? MangaSettingRow(label: '添加签名仓库', icon: CampusIcons.add, onTap: _details)
                    : MangaSettingRow(
                        label: repo.name ?? repo.url.host,
                        icon: repo.official ? CampusIcons.privacy : CampusIcons.lock,
                        subtitle: [
                          if (repo.url == _hubUrl && repo.signingKey == _hubKey) '插件中心 · 已固定公钥'
                          else if (repo.official) '官方签名'
                          else '第三方 · 已固定公钥',
                          'v${repo.version}',
                          if (repo.signingKey?.fingerprint case final fp?) '指纹 ${fp.substring(0, 4)}…${fp.substring(60)}',
                        ].join(' · '),
                        onTap: () => _repoDetails(repo),
                        trailing: IconButton(
                          tooltip: '刷新仓库',
                          onPressed: () => _changeRepo(repo, _RepoAction.refresh),
                          icon: _changingRepo == repo ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.sync),
                        ),
                      ),
              ),
            ],
            const CampusScrollTail(),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Catalog>(
    future: _catalog,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final loading = snapshot.connectionState != ConnectionState.done;
      if (data != _shown || loading != _catalogLoading) {
        _shown = data;
        _catalogLoading = loading;
        // 顶栏先于正文构建，回读结束后再同步计数和按钮状态。
        if (_selecting) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _selecting) _notifySelection();
          });
        }
      }
      if (data == null) {
        return mangaScrollPlaceholder(
          controller: widget.controller,
          child: !loading && snapshot.hasError
              ? CampusLoadError(message: '读取扩展失败', onRetry: _reload)
              : const CampusLoading(label: '读取中'),
        );
      }
      // 重读权限期间保留位置，旧快照中的审批入口不可用。
      return CampusReloadGuard(
        loading: _changingRepo != null || _submitting != null || loading,
        child: _content(data),
      );
    },
  );
}

/// 批次开始后不能取消，进度只读，不画成按钮。
class _BatchProgress extends StatelessWidget {
  const _BatchProgress(this.verb, this.icon, {required this.done, required this.total});

  final String verb;
  final IconData icon;
  final int done;
  final int total;

  @override
  Widget build(BuildContext context) {
    final label = '$verb $done/$total';
    return Semantics(
      container: true,
      liveRegion: true,
      label: label,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        child: Row(
          spacing: CampusGap.small,
          children: [
            MangaProgressRing(progress: total == 0 ? 0 : done / total, child: CampusIcon(icon, size: 16)),
            Expanded(child: Text(label, style: Theme.of(context).textTheme.bodyMedium)),
          ],
        ),
      ),
    );
  }
}

String _repoError(Object error, String fallback) {
  if (error is MangaRemoteException && MangaRepoErrors.all.contains(error)) return error.message;
  return mangaRemoteError(error, fallback);
}

/// 手输和深链都核对签名。只有新第三方仓库需要一次指纹确认，链接里的指纹不代表信任。
Future<bool> promptAddMangaExtensionRepo(
  BuildContext context,
  MangaService service,
  Uri url, {
  String? expectedFingerprint,
  bool Function()? canContinue,
}) async {
  // 漫画已解锁时从应用根导航器接收深链，它本身不属于任何页面路由。
  bool current() => (ModalRoute.isCurrentOf(context) ?? context.widget is Navigator) &&
      canContinue?.call() != false;
  if (!current()) return false;
  var adding = false;
  try {
    final preview = await showCampusWaiting(
      context,
      label: '正在检查仓库',
      operation: () => service.workspace.inspectExtensionRepo(url, expectedFingerprint: expectedFingerprint),
    );
    if (!context.mounted || !current()) return false;
    if (url == _hubUrl && preview.signingKey != _hubKey) throw MangaRepoErrors.fingerprintMismatch;
    if (!preview.official && !preview.alreadyTrusted && url != _hubUrl && !await _confirmRepoTrust(context, preview)) {
      return false;
    }
    if (!context.mounted || !current()) return false;
    adding = true;
    final existing = preview.trustedRepoId;
    await showCampusWaiting(
      context,
      label: existing == null ? '正在添加仓库' : '正在刷新仓库',
      operation: () => service.changeExtension(() => service.workspace.addExtensionRepo(
        url, consent: true, pinnedKey: preview.official ? null : preview.signingKey, preview: preview,
      )),
    );
    if (context.mounted && canContinue?.call() != false) {
      showCampusToast(context, existing == null ? '已添加扩展仓库' : '仓库已刷新');
    }
    return true;
  } catch (error, stack) {
    if (context.mounted && canContinue?.call() != false) {
      showMangaError(context, error, stack, message: _repoError(error, adding ? '添加仓库失败' : '检查仓库失败'));
    }
    return false;
  }
}

Future<bool> _confirmRepoTrust(BuildContext context, MangaExtensionRepoPreview preview) async =>
    await showCampusDialog<bool>(
      context: context,
      builder: (dialog) => CampusGlassDialog(
        title: const Text('信任第三方扩展仓库？'),
        scrollable: true,
        content: _RepoIdentity(preview),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('信任并添加'),
          ),
        ],
      ),
    ) == true;

class _RepoIdentity extends StatelessWidget {
  const _RepoIdentity(this.preview);
  final MangaExtensionRepoPreview preview;

  @override
  Widget build(BuildContext context) {
    final status = CampusPalette.of(context).attentionText;
    final text = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.small,
      children: [
        Wrap(spacing: 8, runSpacing: 4, children: [
          Text('第三方仓库', style: TextStyle(color: status)),
          Text('非官方审核', style: TextStyle(color: status)),
        ]),
        Text(preview.name ?? preview.url.host, style: text.titleMedium),
        SelectableText(preview.url.toString(), textDirection: TextDirection.ltr, style: text.bodyMedium),
        Wrap(spacing: 12, runSpacing: 4, children: [
          Text('目录版本 v${preview.version}'),
          Text('包含 ${preview.pluginCount} 个扩展'),
        ]),
        Text('密钥 ID  ${preview.signingKey.keyId}'),
        const Divider(height: CampusGap.medium),
        Text('Ed25519 公钥指纹（SHA-256）', style: text.titleSmall),
        SelectableText(preview.signingKey.formattedFingerprint, textDirection: TextDirection.ltr,
            style: const TextStyle(fontFamily: 'monospace', fontSize: CampusFontSize.body)),
        const BalancedText('请通过其他渠道向维护者核对指纹。添加后将固定此公钥。'),
        const BalancedText('已吊销的扩展会停用，未完成的下载会取消。'),
      ],
    );
  }
}

enum _RepoAction { refresh, remove }

enum _Review { update, rollback }

class _ExtensionSheet extends StatefulWidget {
  const _ExtensionSheet({
    required this.service,
    required this.runtime,
    required this.revision,
    required this.onChanged,
    required this.onRouteChanged,
    required this.repo,
    this.installed,
    this.offer,
  });

  final VoidCallback onChanged;
  final ValueChanged<String>? onRouteChanged;

  final MangaService service;
  final ToolboxRuntime runtime;
  final int? revision;
  final MangaExtensionRepoSummary? repo;
  final MangaInstalledPluginSummary? installed;
  final _Offer? offer;

  @override
  State<_ExtensionSheet> createState() => _ExtensionSheetState();
}

class _ExtensionSheetState extends State<_ExtensionSheet> {
  Object? _busy;
  bool get _ready => _busy == null;
  _Review? _review;
  bool _expanded = false;
  bool _unchanged = false;
  String _address = '';
  String _fingerprint = '';
  final _sessions = <String, Future<bool>>{};
  late final _identity = (widget.service.lockRevision, widget.service.restoreRevision);
  bool get _stale => widget.revision != null && (widget.revision != widget.service.extensionRevision ||
      _identity != (widget.service.lockRevision, widget.service.restoreRevision));

  @override
  void initState() {
    super.initState();
    if (widget.revision != null) {
      widget.service.addListener(_checkRevision);
      widget.service.lockChanges.addListener(_checkRevision);
    }
  }

  void _checkRevision() {
    if (!_stale) return;
    widget.service.removeListener(_checkRevision);
    widget.service.lockChanges.removeListener(_checkRevision);
    setState(() {});
  }

  @override
  void dispose() {
    widget.service.removeListener(_checkRevision);
    widget.service.lockChanges.removeListener(_checkRevision);
    super.dispose();
  }

  Future<void> _run(Object target, Future<void> Function() action, {String? success}) async {
    // 所有写入先复核前台和目录版本，不能依赖弹层是否已重建。
    if (!_ready || _stale || ModalRoute.isCurrentOf(context) == false || !mangaRouteForeground(widget.service)) return;
    final service = widget.service;
    setState(() => _busy = target);
    try {
      await service.changeExtension(action);
      if (!mounted || ModalRoute.isCurrentOf(context) != true || !mangaRouteForeground(service)) return;
      Navigator.pop(context);
      if (success != null) showCampusToast(context, success);
    } catch (error, stack) {
      if (mounted && mangaRouteForeground(service)) {
        showMangaError(context, error, stack, message: _repoError(error, '扩展操作失败'));
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _addRepo() async {
    if (!_ready) return;
    FocusScope.of(context).unfocus();
    final address = _address.trim();
    final Uri url;
    try {
      mangaHttpsOrigin(address);
      url = parsePluginCatalogUrl(address);
    } on FormatException {
      showCampusToast(context, '请核对插件中心地址');
      return;
    } on MangaRemoteException {
      showCampusToast(context, '请填写不含凭据或查询参数的公网 HTTPS 地址');
      return;
    }
    final expected = _fingerprint.trim();
    setState(() => _busy = 'inspect');
    try {
      final service = widget.service;
      final lock = service.lockRevision;
      final added = await promptAddMangaExtensionRepo(
        context, service, url, expectedFingerprint: expected.isEmpty ? null : expected,
        canContinue: () => service.lockRevision == lock && mangaRouteForeground(service),
      );
      if (added && mounted && ModalRoute.isCurrentOf(context) == true) Navigator.pop(context);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  // [人工决策-2026-12-24 17:20:00] 安装即启用，升级与启停不叠加确认。卸载仍先确认数据清除范围。
  Future<void> _install(_Offer offer, bool installed) => _run(
    offer.plugin,
    () => widget.service.installCatalogPlugin(offer.repo.id, offer.plugin),
    success: installed ? '已下载更新' : '已安装并启用扩展',
  );

  Future<void> _toggle(MangaInstalledPluginSummary plugin, bool enabled) => _run(
    plugin.manifest,
    () => enabled
        ? widget.service.workspace.setPluginEnabled(plugin.id, true, expectedVersion: plugin.manifest.version)
        : widget.service.disableExtension(plugin),
    success: enabled ? '已启用扩展' : '已停用扩展',
  );

  Future<void> _uninstall(MangaInstalledPluginSummary plugin) async {
    final ok = await showCampusConfirm(
      context,
      title: '卸载「${plugin.corrupted ? plugin.id : plugin.manifest.name}」？',
      message: '清除扩展及其偏好和凭据，取消未完成的下载。书架和离线章节保留。',
      action: '卸载',
      destructive: true,
    );
    if (!mounted || !ok) return;
    final service = widget.service;
    await _run('uninstall', () async {
      await service.workspace.uninstallPlugin(plugin.id);
      service.clearExtensionVerification(plugin);
    });
  }

  Future<void> _edit(MangaPluginSourceDef source, MangaPluginVersion version) async {
    if (!_ready) return;
    final workspace = widget.service.workspace;
    final onRouteChanged = widget.onRouteChanged;
    final display = widget.runtime.displayOrientation;
    final owner = Object();
    setState(() => _busy = source);
    try {
      final prefs = await workspace.sourcePreferences(source.instanceId);
      final current = (await workspace.installedPlugins()).where((p) => p.id == source.pluginId).firstOrNull;
      if (!mounted || _stale || ModalRoute.isCurrentOf(context) != true) return;
      if (current == null || current.revoked || current.corrupted || current.manifest.version != version) {
        showCampusToast(context, '扩展已变化，请重新核对偏好');
        widget.onChanged();
        Navigator.pop(context);
        return;
      }
      await display?.setPrivacyCaptureSuppressed(owner, true);
      try {
        if (!mounted || _stale || ModalRoute.of(context)?.isCurrent != true) return;
        final result = await showMangaSourceForm(context, source.name, source.preferences, prefs,
            incognito: widget.service.confirmedIncognito);
        if (result == null || !mounted || _stale || ModalRoute.of(context)?.isCurrent != true) return;
        final changes = Map.of(result)..removeWhere((key, value) => prefs[key] == value);
        if (changes.isEmpty) return;
        await workspace.saveSourcePreferences(source.instanceId, changes, expectedVersion: version);
        onRouteChanged?.call(source.instanceId);
        if (mounted) showCampusToast(context, '图源偏好已保存');
      } finally {
        await display?.setPrivacyCaptureSuppressed(owner, false);
      }
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '图源偏好不可用'));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  void _showReview(_Review? review) {
    if (!_ready || _stale || !mangaRouteForeground(widget.service)) return;
    setState(() {
      _review = review;
      _expanded = false;
      _unchanged = false;
    });
  }

  Future<void> _clear(String id) async {
    if (!_ready) return;
    setState(() => _busy = id);
    try {
      await clearMangaSession(context, widget.service, id);
    } finally {
      if (mounted) {
        setState(() {
          _sessions.remove(id);
          _busy = null;
        });
      }
    }
  }

  Widget _source(MangaPluginSourceDef source, MangaInstalledPluginSummary plugin) {
    final id = source.instanceId;
    final service = widget.service;
    final verify = plugin.enabled && service.challengeBridge != null && service.needsVerification(id);
    final palette = CampusPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: CampusGap.medium, color: palette.outlineSubtle),
        Row(
          children: [
            Expanded(child: Text('${source.name}（${mangaRatingLabel(source.rating)}）')),
            if (source.preferences.isNotEmpty)
              IconButton(
                tooltip: '图源偏好',
                onPressed: () => _edit(source, plugin.manifest.version),
                icon: _busy == source ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.settings),
              ),
          ],
        ),
        if (verify)
          mangaAction('进行验证', CampusIcons.shieldAlert, () => Navigator.pop(context, source)),
        FutureBuilder<bool>(
          future: _sessions.putIfAbsent(id, () => readMangaData(() => service.workspace.hasSourceSession(id))),
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) return const CampusLoading(label: '读取验证会话', inline: true);
            if (snapshot.hasError) {
              return CampusLoadError(
                message: '读取验证会话失败',
                onRetry: () => setState(() {
                  _sessions.remove(id);
                }),
              );
            }
            if (snapshot.data != true) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('已保存验证会话', style: TextStyle(color: palette.onSurfaceVariant)),
                mangaAction('清除验证会话', CampusIcons.erase, () => _clear(id), busy: _busy == id),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _changelog(String changes) => LayoutBuilder(
    builder: (context, bounds) {
      final style = Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant);
      final painter = campusTextPainter(context, changes, style: style, maxLines: 3, maxWidth: bounds.maxWidth);
      final overflow = painter.didExceedMaxLines;
      painter.dispose();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: CampusGap.small),
          Text(changes, style: style, maxLines: _expanded ? null : 3, overflow: _expanded ? null : TextOverflow.ellipsis),
          if (overflow)
            TextButton.icon(
              onPressed: () => setState(() => _expanded = !_expanded),
              icon: CampusIcon(_expanded ? CampusIcons.collapse : CampusIcons.expand),
              label: Text(_expanded ? '收起' : '展开更新说明'),
            ),
        ],
      );
    },
  );

  Widget _scopeRow(String item, {required bool added, required CampusPalette palette, required TextStyle? style}) =>
      Padding(
        padding: const EdgeInsets.only(top: CampusGap.tight),
        child: Semantics(
          label: '${added ? '新增' : '移除'} $item',
          excludeSemantics: true,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: CampusGap.small,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: CampusIcon(
                  added ? CampusIcons.add : CampusIcons.operatorSubtract,
                  size: 16,
                  color: added ? palette.attentionText : palette.onSurfaceVariant,
                ),
              ),
              Expanded(child: Text(item, style: style)),
            ],
          ),
        ),
      );

  ({Widget content, Widget actions}) _permissionDiff(MangaInstalledPluginSummary plugin, _Review mode) {
    final rollback = mode == _Review.rollback;
    final current = plugin.manifest;
    final target = rollback ? plugin.previousManifest! : plugin.pendingUpgrade!;
    final pendingVersion = plugin.pendingUpgrade?.version ?? plugin.pendingVersion;
    final offer = widget.offer;
    final repo = widget.repo;
    final stale = !rollback && offer?.matchesPending(plugin) != true;
    final incompatible = rollback ? !plugin.previousCompatible : offer?.compatible == false;
    final added = target.scope.difference(current.scope).entries;
    final removed = current.scope.difference(target.scope).entries;
    final unchanged = target.scope.entries.intersection(current.scope.entries);
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final body = text.bodyMedium?.copyWith(color: palette.onSurface);
    final label = rollback ? (added.isEmpty ? '回退' : '允许并回退') : stale ? '重新获取' : '允许并更新';
    final cancel = rollback ? '取消' : '暂不更新';
    void submit() {
      if (_review != mode || incompatible) return;
      if (stale) {
        if (offer != null) {
          _install(offer, true);
        } else if (repo != null) {
          _run(mode, () => widget.service.workspace.refreshExtensionRepo(repo.id), success: '仓库已刷新');
        }
        return;
      }
      _run(mode, () => widget.service.reviewPlugin(plugin, rollback: rollback),
          success: rollback ? '已回退扩展' : '已批准升级');
    }
    final confirm = mangaAction(
      label, stale ? CampusIcons.sync : CampusIcons.privacy,
      incompatible || (stale && repo == null) ? null : submit,
      primary: true, busy: !_ready,
    );
    final dismiss = mangaAction(cancel, CampusIcons.close, () => _showReview(null));
    return (
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BalancedText('${current.name}  v${current.version} → v${target.version}', style: text.bodyLarge),
          if (rollback && pendingVersion != null)
            Text('将放弃待审的 v$pendingVersion', style: body),
          if (stale)
            Text(offer == null
                ? '待审版本已失效，请重新获取目录'
                : offer.plugin.version == target.version
                    ? '同版本内容已变化，请重新核对'
                    : '仓库已有 v${offer.plugin.version}，请重新核对', style: body),
          if (incompatible) Text('此版本需更新应用', style: body),
          const SizedBox(height: CampusGap.large),
          Row(
            spacing: CampusGap.small,
            children: [
              CampusIcon(CampusIcons.shieldAlert, size: 20, color: palette.attentionText),
              Expanded(child: Text('新增 ${added.length}项', style: text.titleMedium)),
            ],
          ),
          for (final item in added) _scopeRow(item, added: true, palette: palette, style: body),
          const SizedBox(height: CampusGap.medium),
          Text('移除 ${removed.length}项', style: text.titleMedium),
          for (final item in removed) _scopeRow(item, added: false, palette: palette, style: body),
          InkWell(
            onTap: unchanged.isEmpty ? null : () => setState(() => _unchanged = !_unchanged),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
              child: Row(
                children: [
                  Expanded(child: Text('未变 ${unchanged.length}项', style: text.titleMedium)),
                  if (unchanged.isNotEmpty)
                    CampusIcon(_unchanged ? CampusIcons.collapse : CampusIcons.expand, size: 20),
                ],
              ),
            ),
          ),
          if (_unchanged) for (final item in unchanged) Text(item, style: body),
          if (!rollback && !stale && offer != null && offer.plugin.changelog.isNotEmpty)
            _changelog(offer.plugin.changelog),
        ],
      ),
      actions: LayoutBuilder(
        builder: (context, box) {
          final minWidth = campusTextWidth(context, label, style: text.bodyLarge) +
              campusTextWidth(context, cancel, style: text.bodyLarge) + 120;
          if (box.maxWidth < minWidth) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: CampusGap.small,
              children: [confirm, dismiss],
            );
          }
          return Row(spacing: CampusGap.small, children: [dismiss, Expanded(child: confirm)]);
        },
      ),
    );
  }

  List<Widget> _plugin(MangaInstalledPluginSummary plugin) {
    final manifest = plugin.manifest;
    final offer = widget.offer;
    return [
      if (plugin.corrupted)
        const Text('扩展损坏，请卸载后重装')
      else ...[
        Text('${manifest.version}  ${manifest.license}'),
        if (plugin.revoked)
          const Text('已吊销，无法启用')
        else ...[
          CampusSwitchTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('启用扩展'),
            leading: _busy == manifest ? const CampusLoader(size: 20) : null,
            value: plugin.enabled,
            onChanged: (value) => _toggle(plugin, value),
          ),
          for (final source in manifest.sources) _source(source, plugin),
        ],
        if (plugin.pendingUpgrade case final pending?) ...[
          if (offer?.compatible == false) const Text('此版本需更新应用'),
          mangaAction('核对 v${pending.version} 新权限', CampusIcons.privacy,
              () => _showReview(_Review.update), primary: true),
        ],
        if (plugin.previousManifest case final previous?)
          mangaAction('回退至 ${previous.version}', CampusIcons.restore, () => _showReview(_Review.rollback)),
      ],
      TextButton.icon(
        style: TextButton.styleFrom(
          foregroundColor: CampusPalette.of(context).danger,
          iconColor: CampusPalette.of(context).danger,
        ),
        onPressed: () => _uninstall(plugin),
        icon: _busy == 'uninstall' ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.delete),
        label: const Text('卸载扩展'),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final plugin = widget.installed;
    final offer = widget.offer;
    final review = _review;
    final repo = widget.repo;
    final title = plugin?.corrupted == true
        ? plugin!.id
        : plugin?.manifest.name ?? offer?.plugin.name ?? '添加签名仓库';
    // 自己写入成功也会推进修订，弹层退场时保留原画面。
    if (_stale && _ready && ModalRoute.of(context)?.isActive == true) {
      return MangaSheet(
        title: title,
        child: const Padding(
          padding: EdgeInsets.all(CampusGap.large),
          child: Text('扩展已变化，请关闭后重新核对'),
        ),
      );
    }
    final diff = review == null ? null : _permissionDiff(plugin!, review);
    return PopScope<MangaPluginSourceDef>(
      canPop: _ready,
      child: MangaSheet(
        title: review == null ? title : '确认新权限',
        leading: review != null ? null : plugin != null ? _installedIcon(plugin) : offer != null ? _availableIcon(widget.service, offer) : null,
        child: diff != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      key: ValueKey(review),
                      padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.medium),
                      child: IgnorePointer(ignoring: !_ready, child: diff.content),
                    ),
                  ),
                  Divider(height: 1, thickness: 1, color: CampusPalette.of(context).outline),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.large, CampusGap.large),
                    child: IgnorePointer(ignoring: !_ready, child: diff.actions),
                  ),
                ],
              )
            : SingleChildScrollView(
                key: ValueKey(review),
                padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
                child: IgnorePointer(
                  ignoring: !_ready,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                if (plugin == null && offer == null) ...[
                  SizedBox(height: campusFieldGap(context)),
                  TextField(
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: '仓库地址', hintText: 'https://example.com/catalog.json'),
                    onChanged: (value) => _address = value,
                  ),
                  SizedBox(height: campusFieldGap(context)),
                  TextField(
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(labelText: '公钥指纹（可选）', hintText: '64 位 SHA-256 十六进制'),
                    onChanged: (value) => _fingerprint = value,
                    onSubmitted: (_) => _addRepo(),
                  ),
                  const SizedBox(height: CampusGap.medium),
                  const Text('检查时会直接访问仓库地址并验证签名。'),
                  const SizedBox(height: CampusGap.small),
                  mangaAction(
                    '检查仓库',
                    CampusIcons.privacy,
                    _addRepo,
                    primary: true,
                    busy: !_ready,
                  ),
                ],
                if (plugin?.corrupted != true && (plugin != null || offer != null))
                  DotSeparatedText([
                    plugin?.id ?? offer!.plugin.id,
                    repo?.label ?? '原仓库已移除',
                    ?repo?.signerSuffix,
                  ].join(' · '), style: Theme.of(context).textTheme.bodyMedium),
                if (offer != null && plugin?.pendingUpgrade == null) ...[
                  Text('${offer.plugin.version}  ${offer.plugin.url.host}'),
                  if (plugin == null && offer.plugin.summary.isNotEmpty) Text(offer.plugin.summary),
                  if (plugin != null && offer.plugin.changelog.isNotEmpty) _changelog(offer.plugin.changelog),
                  if (!offer.compatible) const Text('此版本需更新应用'),
                  mangaAction(
                    plugin == null ? '安装' : '更新',
                    CampusIcons.download,
                    offer.compatible ? () => _install(offer, plugin != null) : null,
                    primary: true,
                    busy: _busy == offer.plugin,
                  ),
                ],
                if (plugin != null) ..._plugin(plugin),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
