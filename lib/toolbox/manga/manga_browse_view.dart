import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_brand_icons.dart';
import 'package:superxd/toolbox/manga/manga_catalog.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_view.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_plugin_icon.dart';
import 'package:superxd/toolbox/manga/manga_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_server_editor.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaBrowseView extends StatefulWidget {
  const MangaBrowseView({
    super.key,
    required this.runtime,
    required this.service,
    required this.active,
    required this.controller,
    required this.incognito,
    required this.onBack,
    this.onSelectionChanged,
  });

  final ToolboxRuntime runtime;
  final MangaService service;
  final bool active;
  final ScrollController controller;
  final bool incognito;
  final VoidCallback onBack;
  final VoidCallback? onSelectionChanged;

  @override
  MangaBrowseViewState createState() => MangaBrowseViewState();
}

class _Source {
  const _Source({this.server, this.plugin, this.source, this.hasRoutes = false});

  final MangaRemoteServerSummary? server;
  final MangaInstalledPluginSummary? plugin;
  final MangaPluginSourceDef? source;
  final bool hasRoutes;
  String get id => source?.instanceId ?? server?.instanceId ?? 'local';
  String get name => source?.name ?? server?.displayName ?? '本地图源';
  bool get enabled => plugin?.enabled ?? true;
  String get subtitle {
    if (source case final extension?) {
      return enabled ? '扩展 · ${mangaLanguageLabel(extension.language)}' : '扩展已停用';
    }
    return server?.kind.label ?? '导入归档、文件夹或图片';
  }
}

enum _Action { routes, edit, remove, clear, retry, verify, disable }

typedef _Sources = ({
  List<_Source> items,
  MangaModuleOverview overview,
  MangaUpdatePreferences prefs,
  Set<String> languages,
});

class MangaBrowseViewState extends State<MangaBrowseView> {
  final _pages = PageController(keepPage: false);
  final _extensions = ScrollController();
  final _extensionsPage = GlobalKey<MangaExtensionsPageState>();
  final _migration = ScrollController();
  int _tab = 0;
  // null 跟随设置，空串为本次浏览临时放开全部语言。
  String? _language;
  bool _disabled = false;
  String? _busy;
  late int _extensionRevision;
  late Future<_Sources> _sources = _load();
  final _sessions = <String, Future<bool>>{};
  // 只保留最近一次体检，逐项完成时只刷新可见行的徽标。
  final _health = <String, MangaSourceHealthSummary>{};
  final _healthRevision = ValueNotifier(0);
  Completer<void>? _checking;
  MangaService get _service => widget.service;

  ScrollController get activeController => switch (_tab) {
    1 => _extensions,
    2 => _migration,
    _ => widget.controller,
  };

  bool get _extensionsSelecting {
    final page = _extensionsPage.currentState;
    return widget.active && _tab == 1 && page != null && page.widget.service == _service && page.selecting;
  }

  bool get selecting => _extensionsSelecting;
  bool closeSelection() => _tab == 1 && (_extensionsPage.currentState?.closeSelection() ?? false);

  void _selectionChanged() {
    setState(() {});
    widget.onSelectionChanged?.call();
  }

  @override
  void initState() {
    super.initState();
    _listenToExtensions();
  }

  void _listenToExtensions() {
    _extensionRevision = _service.extensionRevision;
    _service.addListener(_extensionsChanged);
  }

  void _extensionsChanged() {
    if (_extensionRevision == _service.extensionRevision) return;
    _extensionRevision = _service.extensionRevision;
    // 迁移页也能切换扩展。先阻止旧探测回填，再丢弃脚本源结果，保留自托管体检。
    _stopHealth();
    _clearScriptHealth();
    // 正在操作或离栏时，收尾或重回图源栏会统一读最新快照。
    if (_busy == null && widget.active && _tab == 0) _reload();
  }

  @override
  void dispose() {
    _service.removeListener(_extensionsChanged);
    _stopHealth();
    _healthRevision.dispose();
    _pages.dispose();
    _extensions.dispose();
    _migration.dispose();
    super.dispose();
  }

  Future<_Sources> _load() => readMangaData(() async {
    final service = _service;
    final workspace = service.workspace;
    final servers = await workspace.remoteServers();
    final plugins = await service.installedExtensions();
    return (
      items: [
        const _Source(),
        for (final server in servers) _Source(server: server),
        for (final plugin in plugins)
          if (!plugin.revoked && !plugin.corrupted)
            for (final source in plugin.manifest.sources)
              _Source(
                source: source, plugin: plugin,
                hasRoutes: plugin.enabled && mangaSourceRouteChoices(plugin.manifest, source).isNotEmpty,
              ),
      ],
      overview: await workspace.overview(),
      prefs: await workspace.updatePreferences(),
      languages: (await workspace.moduleSettings()).defaultSourceLanguages.map(mangaLanguageCode).toSet(),
    );
  });

  void _reload() => setState(_readSources);

  // 重新进入图源栏还需更新最近使用和会话，与等待中的扩展变更共用一次读取。
  void _readSources() {
    if (!widget.active || _tab != 0 || _busy != null) return;
    _sessions.clear();
    _sources = _load();
  }

  @override
  void didUpdateWidget(MangaBrowseView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = oldWidget.service != widget.service;
    if (!widget.active || changed) _stopHealth();
    if (changed) {
      oldWidget.service.removeListener(_extensionsChanged);
      _listenToExtensions();
      _health.clear();
    }
    if (widget.active && (!oldWidget.active || changed)) {
      _language = null;
      _readSources();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) != true) {
      _stopHealth();
      // 扩展详情可直接改偏好、升级和重装，旧线路的结果不能沿用。
      if (_tab == 1) _clearScriptHealth();
    }
  }

  void _clearScriptHealth() => _health.removeWhere((id, _) => id.startsWith('js_'));

  void _stopHealth() {
    final cancel = _checking;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  Future<void> _checkSources() async {
    if (_busy != null || _checking != null || !widget.active || _tab != 0 ||
        ModalRoute.isCurrentOf(context) != true || !mangaRouteForeground(_service)) {
      return;
    }
    final cancel = Completer<void>();
    final lifecycle = AppLifecycleListener(onInactive: _stopHealth, onHide: _stopHealth);
    setState(() {
      _checking = cancel;
      _health.clear();
    });
    try {
      await for (final result in _service.workspace.probeEnabledSources(cancel: cancel.future)) {
        if (!mounted || cancel.isCompleted) break;
        _health[result.instanceId] = result;
        _healthRevision.value++;
      }
      if (!mounted || cancel.isCompleted) return;
      if (_health.isEmpty) {
        showCampusToast(context, '没有已启用的远端图源');
      } else if (_health.values.every((row) => row.health == MangaRouteHealth.blocked)) {
        showCampusToast(context, MangaRouteHealth.blocked.label);
      } else {
        final available = _health.values.where((row) => row.health == MangaRouteHealth.available).length;
        showCampusToast(context, '图源可用 $available/${_health.length}');
      }
    } catch (error, stack) {
      if (mounted && !cancel.isCompleted) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '图源体检失败'));
      }
    } finally {
      lifecycle.dispose();
      if (mounted) setState(() => _checking = null);
    }
  }

  void _select(int index) {
    if (_busy != null || _extensionsSelecting || !_pages.hasClients ||
        !_pages.position.hasContentDimensions || _pages.page == index) {
      return;
    }
    _stopHealth();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pages.jumpToPage(index);
    } else {
      unawaited(_pages.animateToPage(index, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic));
    }
  }

  void _pageChanged(int index) {
    if (index != 0) _stopHealth();
    FocusScope.of(context).unfocus();
    setState(() {
      _tab = index;
      if (index == 0) _readSources();
    });
  }

  Future<void> _search() async {
    _stopHealth();
    await Navigator.push(
      context,
      CampusPageRoute<void>(builder: (_) => MangaGlobalSearchPage(service: _service, runtime: widget.runtime)),
    );
    if (!mounted) return;
    if (_tab == 0) {
      _reload();
    } else {
      setState(() {});
    }
  }

  Future<void> _filter() async {
    _stopHealth();
    try {
      final workspace = _service.workspace;
      final plugins = await workspace.installedPlugins();
      var rating = (await workspace.updatePreferences()).maxContentRating;
      final defaults = (await workspace.moduleSettings()).defaultSourceLanguages.map(mangaLanguageCode).toSet();
      final languages = {
        for (final plugin in plugins)
          if (!plugin.corrupted && !plugin.revoked)
            for (final source in plugin.manifest.sources) mangaLanguageCode(source.language),
      }.toList()..sort();
      if (!mounted || !widget.active || _tab != 0 || _service.workspace != workspace ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      var saving = false;
      await showCampusSheet<void>(
        context: context,
        builder: (_) => StatefulBuilder(
          builder: (sheet, update) {
            Future<void> save(ContentRating value) async {
              if (saving || !sheet.mounted) return;
              update(() => saving = true);
              try {
                final latest = await workspace.updatePreferences();
                await workspace.saveUpdatePreferences(latest.copyWith(maxContentRating: value));
                rating = value;
                if (mounted) {
                  _service.refresh();
                  if (_tab == 0) _reload();
                }
              } catch (error, stack) {
                if (sheet.mounted) showMangaError(sheet, error, stack, message: '无法保存内容分级上限');
              } finally {
                if (sheet.mounted) update(() => saving = false);
              }
            }

            return MangaSheet(
              title: '图源筛选',
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
                child: Column(
                  children: [
                    SizedBox(height: campusFieldGap(sheet)),
                    CampusMenuField<String>(
                      label: '语言',
                      value: _language ?? (defaults.isEmpty ? '' : '*'),
                      items: [
                        if (defaults.isNotEmpty)
                          CampusMenuItem(value: '*', label: '默认（${defaults.map(mangaLanguageLabel).join('、')}）'),
                        const CampusMenuItem(value: '', label: '全部语言'),
                        for (final language in languages)
                          CampusMenuItem(value: language, label: mangaLanguageLabel(language)),
                      ],
                      onChanged: (value) {
                        update(() => _language = value == '*' || (defaults.isEmpty && value.isEmpty) ? null : value);
                        if (mounted) setState(() {});
                      },
                    ),
                    CampusSwitchTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('显示停用项'),
                      value: _disabled,
                      onChanged: (value) {
                        update(() => _disabled = value);
                        if (mounted) setState(() {});
                      },
                    ),
                    mangaRatingField(sheet, rating, saving ? null : save),
                    if (saving) const CampusLoading(label: '保存中', inline: true),
                  ],
                ),
              ),
            );
          },
        ),
      );
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '无法读取筛选条件');
    }
  }

  Future<void> _run(String id, Future<void> Function() action) async {
    if (_busy != null) return;
    setState(() => _busy = id);
    try {
      await action();
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '图源操作失败'));
    } finally {
      if (mounted) {
        setState(() {
          _busy = null;
          _readSources();
        });
      }
    }
  }

  Future<void> _edit([MangaRemoteServerSummary? row]) => _run(row?.instanceId ?? '', () async {
    _stopHealth();
    final existing = row == null ? null : await _service.workspace.editRemoteServer(row.instanceId);
    if (!mounted || !widget.active || ModalRoute.isCurrentOf(context) != true) return;
    if (row != null && existing == null) {
      showCampusToast(context, '图源配置不可用');
      return;
    }
    final changed = await pushMangaPrivate<bool>(
      context,
      widget.runtime.displayOrientation,
      MangaServerEditor(service: _service, runtime: widget.runtime, existing: existing),
    );
    if (changed == true && mounted) {
      if (row != null) _health.remove(row.instanceId);
      showCampusToast(context, '图源已保存');
    }
  });

  void _routeChanged(_Source item) {
    if (!mounted) return;
    setState(() {
      _health.remove(item.id);
    });
  }

  Future<void> _routes(_Source item) async {
    if (_busy != null || !item.hasRoutes || !widget.active || _tab != 0) return;
    _stopHealth();
    await showMangaRouteSheet(
      context, _service, item.id, item.name, source: item.source,
      display: widget.runtime.displayOrientation, onRouteChanged: () => _routeChanged(item),
    );
  }

  Future<void> _runAction(_Source item, _Action action) async {
    final service = _service;
    switch (action) {
      case _Action.routes:
        await _routes(item);
      case _Action.edit:
        await _edit(item.server);
      case _Action.clear:
        await _run(item.id, () => clearMangaSession(context, service, item.id));
      case _Action.retry:
      case _Action.verify:
        await _catalog(item, verify: action == _Action.verify);
      case _Action.remove:
      case _Action.disable:
        final plugin = item.plugin;
        final agreed = await showCampusConfirm(
          context,
          title: plugin != null ? '停用「${plugin.manifest.name}」？' : '删除图源？',
          message: plugin != null
              ? '该扩展未完成的下载会取消。'
              : '将删除「${item.name}」的配置和凭据，取消未完成的下载。书架和离线章节保留。',
          action: plugin != null ? '停用' : '删除',
          destructive: true,
        );
        if (!agreed || !mounted || _service != service) return;
        await _run(item.id, () async {
          if (plugin != null) {
            await service.changeExtension(() => service.disableExtension(plugin));
          } else {
            await service.workspace.removeRemoteServer(item.id);
            _health.remove(item.id);
            service.setNeedsVerification(item.id, false);
            service.refresh();
          }
          if (mounted) showCampusToast(context, plugin != null ? '扩展已停用' : '图源已删除');
        });
    }
  }

  Future<void> _menu(BuildContext anchor, _Source item, bool session) async {
    _stopHealth();
    final result = await showCampusMenu<_Action>(
      anchor,
      items: [
        if (item.hasRoutes)
          const CampusMenuItem(value: _Action.routes, label: '线路与测速', icon: CampusIcons.speed),
        if (item.server != null)
          const CampusMenuItem(value: _Action.edit, label: '编辑图源', icon: CampusIcons.edit),
        if (session)
          const CampusMenuItem(value: _Action.clear, label: '清除验证会话', icon: CampusIcons.erase, destructive: true),
        if (item.server != null)
          const CampusMenuItem(value: _Action.remove, label: '删除图源', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (mounted && result != null) await _runAction(item, result);
  }

  Future<void> _catalog(_Source item, {bool latest = false, bool verify = false}) async {
    _stopHealth();
    await openMangaCatalog(
      context, _service, widget.runtime, item.id, item.name,
      source: item.source, latest: latest, verify: verify, remember: !widget.incognito,
      hasRoutes: item.hasRoutes, onRouteChanged: () => _routeChanged(item),
    );
    if (mounted) _reload();
  }

  Future<void> _open(_Source item) async {
    if (_busy != null) return;
    _stopHealth();
    if (!item.enabled) {
      _select(1);
      return;
    }
    final server = item.server;
    if (server != null && server.consentVersion != mangaRemoteConsentVersion) return _edit(server);
    if (!_service.needsVerification(item.id)) return _catalog(item);
    final action = await showCampusSheet<_Action>(
      context: context,
      builder: (sheet) => MangaSheet(
        title: item.name,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(CampusGap.large),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (item.hasRoutes)
                mangaAction('线路与测速', CampusIcons.speed, () => Navigator.pop(sheet, _Action.routes)),
              if (_service.challengeBridge != null)
                mangaAction('进行验证', CampusIcons.shieldAlert, () => Navigator.pop(sheet, _Action.verify)),
              mangaAction('重试', CampusIcons.sync, () => Navigator.pop(sheet, _Action.retry)),
              if (item.plugin != null)
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: CampusPalette.of(context).danger),
                  onPressed: () => Navigator.pop(sheet, _Action.disable),
                  icon: const CampusIcon(CampusIcons.stop),
                  label: const Text('停用扩展'),
                ),
            ],
          ),
        ),
      ),
    );
    if (mounted && action != null) await _runAction(item, action);
  }

  Widget _glyph(_Source item, {double size = 40}) {
    if (item.plugin case final plugin?) return MangaPluginIcon(iconPath: plugin.iconPath, size: size);
    if (item.server case final server?) return MangaServerBrandIcon(server.kind, size: size);
    final palette = CampusPalette.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: palette.surfaceSelected,
        borderRadius: BorderRadius.circular(CampusGap.medium),
      ),
      child: CampusIcon(CampusIcons.folder, color: palette.primary),
    );
  }

  Widget _tile(_Source item, bool pinned) {
    // 安全库按可见行读取，仅缓存本次快照的布尔值，不让凭据进入界面。
    if (item.id == 'local') return _row(item, pinned, false);
    return FutureBuilder<bool>(
      future: _sessions.putIfAbsent(item.id, () => readMangaData(() => _service.workspace.hasSourceSession(item.id))),
      builder: (_, status) => Column(
        children: [
          _row(item, pinned, status.data ?? false),
          if (status.hasError)
            CampusLoadError(
              message: '读取验证会话失败',
              onRetry: () => setState(() {
                _sessions.remove(item.id);
              }),
            ),
        ],
      ),
    );
  }

  Widget _healthBadge(_Source item) => ListenableBuilder(
    listenable: _healthRevision,
    builder: (_, _) {
      final result = _health[item.id];
      if (result == null) return const SizedBox.shrink();
      final badge = MangaRouteHealthBadge(health: result.health, rttMs: result.bestRttMs);
      if (!item.hasRoutes) return badge;
      return Semantics(
        label: '线路与测速',
        button: true,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: _busy == null ? () => _routes(item) : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
            child: Align(alignment: Alignment.centerLeft, widthFactor: 1, child: badge),
          ),
        ),
      );
    },
  );

  Widget _row(_Source item, bool pinned, bool session) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final challenge = item.enabled && _service.needsVerification(item.id);
    final menu = item.hasRoutes || item.server != null || session;
    final latest = item.enabled && !challenge && item.source?.capabilities.contains(MangaPluginCapability.latest) == true;
    final check = item.enabled && item.id != 'local' && (_checking != null || _health.containsKey(item.id));
    final showBelow = latest && (check || menu);
    Widget latestButton() => TextButton.icon(
      onPressed: _busy != null ? null : () => _catalog(item, latest: true),
      icon: const CampusIcon(CampusIcons.today, size: 16),
      label: const Text('最新'),
    );
    return InkWell(
      onTap: _busy != null ? null : () => _open(item),
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.tight, CampusGap.small),
        child: Row(
          children: [
            _glyph(item),
            const SizedBox(width: CampusGap.medium),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleMedium),
                  if (challenge)
                    Row(
                      children: [
                        CampusIcon(CampusIcons.shieldAlert, size: 16, color: palette.attentionText),
                        const SizedBox(width: CampusGap.tight),
                        Expanded(
                          child: Text('需要网页验证', style: text.bodyMedium?.copyWith(color: palette.attentionText)),
                        ),
                      ],
                    )
                  else
                    Text(item.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium),
                  if (session) Text('已保存验证会话', style: text.bodyMedium),
                  if (check || showBelow)
                    Wrap(
                      spacing: CampusGap.tight,
                      runSpacing: CampusGap.tight,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (check) _healthBadge(item),
                        if (showBelow) latestButton(),
                      ],
                    ),
                ],
              ),
            ),
            if (_busy == item.id)
              const Padding(padding: EdgeInsets.all(CampusGap.medium), child: CampusLoader(size: 20))
            else ...[
              if (latest && !showBelow) latestButton(),
              IconButton(
                tooltip: pinned ? '取消置顶' : '置顶',
                onPressed: _busy != null ? null : () => _run(
                  item.id, () => _service.workspace.setSourcePinned(item.id, !pinned),
                ),
                icon: CampusIcon(pinned ? CampusIcons.unpin : CampusIcons.pin, color: palette.onSurfaceVariant),
              ),
              if (menu)
                Builder(
                  builder: (anchor) => IconButton(
                    tooltip: '图源操作',
                    onPressed: _busy == null ? () => _menu(anchor, item, session) : null,
                    icon: CampusIcon(CampusIcons.manage, color: palette.onSurfaceVariant),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _recent(List<_Source> items) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.large, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('最近使用', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: CampusGap.small),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Material(
              type: MaterialType.transparency,
              child: Row(
                spacing: CampusGap.small,
                children: [
                  for (final item in items)
                    InkWell(
                      onTap: () => _open(item),
                      borderRadius: BorderRadius.circular(CampusGap.medium),
                      child: SizedBox(
                        width: 72,
                        child: Column(
                          children: [
                            _glyph(item, size: 48),
                            const SizedBox(height: CampusGap.tight),
                            Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyMedium),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _content(_Sources data) {
    final languages = switch (_language) {
      null => data.languages,
      '' => const <String>{},
      final language => {language},
    };
    final visible = {
      for (final item in data.items)
        if (item.source == null ||
            ((_disabled || item.enabled) &&
                item.source!.rating.index <= data.prefs.maxContentRating.index &&
                (languages.isEmpty || languages.contains(mangaLanguageCode(item.source!.language)))))
          item.id: item,
    };
    final pins = data.overview.pinnedSourceIds;
    final recent = [
      for (final id in data.overview.recentSourceIds.take(5))
        if (visible[id] case final item? when item.enabled) item,
    ];
    return CustomScrollView(
      key: const PageStorageKey('manga-sources'),
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (_checking != null)
          SliverToBoxAdapter(
            child: ListenableBuilder(
              listenable: _healthRevision,
              builder: (_, _) => CampusLoading(
                label: _health.isEmpty ? '图源体检中' : '已体检 ${_health.length} 个图源', inline: true,
              ),
            ),
          ),
        if (visible.length >= 4 && recent.isNotEmpty) _recent(recent),
        MangaBrowseSection<_Source>(
          title: '已置顶',
          items: [for (final item in visible.values) if (pins.contains(item.id)) item],
          keyOf: (item) => ValueKey(item.id),
          row: (item) => _tile(item, true),
        ),
        MangaBrowseSection<_Source?>(
          title: '本地与自托管',
          items: [for (final item in visible.values) if (!pins.contains(item.id) && item.source == null) item, null],
          keyOf: (item) => ValueKey(item?.id),
          row: (item) => item == null
              ? MangaSettingRow(
                  label: '添加自托管服务',
                  icon: CampusIcons.add,
                  onTap: _busy == null ? _edit : null,
                  trailing: _busy == '' ? const CampusLoader(size: 20) : null,
                )
              : _tile(item, false),
        ),
        MangaBrowseSection<_Source>(
          title: '扩展图源',
          items: [for (final item in visible.values) if (!pins.contains(item.id) && item.source != null) item],
          keyOf: (item) => ValueKey(item.id),
          row: (item) => _tile(item, false),
        ),
        const CampusScrollTail(),
      ],
    );
  }

  Widget _panel() => PageView(
    controller: _pages,
    physics: _busy != null || _extensionsSelecting ? const NeverScrollableScrollPhysics() : null,
    onPageChanged: _pageChanged,
    children: [
      _BrowsePanel(child: FutureBuilder<_Sources>(
        future: _sources,
        builder: (_, snapshot) {
          final data = snapshot.data;
          if (data == null) {
            return mangaScrollPlaceholder(
              controller: widget.controller,
              child: snapshot.hasError
                  ? CampusLoadError(message: '无法读取图源', onRetry: _reload)
                  : const CampusLoading(label: '读取图源'),
            );
          }
          return mangaReloadGuard(loading: snapshot.connectionState != ConnectionState.done, child: _content(data));
        },
      )),
      _BrowsePanel(child: MangaExtensionsPage(
        key: _extensionsPage,
        runtime: widget.runtime, service: _service, controller: _extensions, active: widget.active && _tab == 1,
        incognito: widget.incognito, onSources: () => _select(0),
        onSelectionChanged: _selectionChanged,
      )),
      _BrowsePanel(child: MangaMigrationView(
        runtime: widget.runtime, service: _service, controller: _migration, active: widget.active && _tab == 2,
        incognito: widget.incognito,
      )),
    ],
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: mangaAppBar(
      context,
      '浏览',
      onBack: () {
        _stopHealth();
        widget.onBack();
      },
      incognito: widget.incognito,
      actions: [
        CampusGlassCircleButton(
          label: '全局搜源', size: 44, onPressed: _search, icon: const CampusIcon(CampusIcons.search),
        ),
        if (_tab == 0)
          CampusGlassCircleButton(
            label: _checking == null ? '图源体检' : '停止体检',
            size: 44,
            busy: _checking != null,
            onPressed: _checking == null ? (_busy == null ? _checkSources : null)
                : _checking!.isCompleted ? null : () => setState(_stopHealth),
            icon: CampusIcon(_checking == null ? CampusIcons.speed : CampusIcons.stop, size: _checking == null ? null : 16),
          ),
        if (_tab == 0)
          CampusGlassCircleButton(
            label: '图源筛选',
            size: 44,
            active: _language != null || _disabled,
            onPressed: _filter,
            icon: const CampusIcon(CampusIcons.filter),
          ),
      ],
    ),
    body: SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              mangaReloadGuard(
                loading: _busy != null || _extensionsSelecting,
                child: MangaTabs(
                  labels: const ['图源', '扩展', '迁移'],
                  selected: _tab,
                  equal: true,
                  progress: _pages,
                  onSelected: _select,
                ),
              ),
              Expanded(child: _panel()),
            ],
          ),
        ),
      ),
    ),
  );
}

// 各页首次滑入才挂载。保留搜索条件和纵向位置，渐隐只跟随本页的滚动。
class _BrowsePanel extends StatefulWidget {
  const _BrowsePanel({required this.child});
  final Widget child;

  @override
  State<_BrowsePanel> createState() => _BrowsePanelState();
}

class _BrowsePanelState extends State<_BrowsePanel> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return CampusScrollFade(bottom: MediaQuery.paddingOf(context).bottom, child: widget.child);
  }
}
