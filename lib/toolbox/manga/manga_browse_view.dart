import 'dart:async';
import 'dart:math' as math;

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
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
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
    this.host,
  });

  final ToolboxRuntime runtime;
  final MangaService service;
  final bool active;
  final ScrollController controller;
  final bool incognito;
  final VoidCallback onBack;
  final VoidCallback? onSelectionChanged;
  final MangaShellHost? host;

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
      return enabled ? mangaLanguageLabel(extension.language) : '扩展已停用';
    }
    return server?.kind.label ?? '导入归档、文件夹或图片';
  }
}

enum _Action { pin, latest, session, routes, edit, remove, clear, retry, verify, disable }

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
  Future<_Sources>? _sessionSnapshot;
  final _sessions = <String, Future<bool>>{};
  // 仅在回读期间沿用上次确认有会话的图源。
  final _saved = <String>{};
  // 上轮结果仅供重测期间占位，统计与停止后保留的结果都只取本轮。
  var _health = <String, MangaSourceHealthSummary>{};
  Map<String, MangaSourceHealthSummary>? _previousHealth;
  final _healthRevision = ValueNotifier(0);
  Completer<void>? _checking;
  StreamSubscription<MangaSourceHealthSummary>? _healthSub;
  AppLifecycleListener? _healthLifecycle;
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

  Object? get selectionOwner => _extensionsSelecting ? _extensionsPage.currentState : null;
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
    _stopHealth(rebuild: false);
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
    _sources = _load();
  }

  @override
  void didUpdateWidget(MangaBrowseView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = oldWidget.service != widget.service;
    if (!widget.active || changed) _stopHealth(rebuild: false);
    if (changed) {
      oldWidget.service.removeListener(_extensionsChanged);
      _listenToExtensions();
      _health.clear();
      _sessionSnapshot = null;
      _sessions.clear();
      _saved.clear();
    }
    if (widget.active && (!oldWidget.active || changed)) {
      _language = null;
      _readSources();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) != true) _stopHealth(rebuild: false);
  }

  void _clearScriptHealth() {
    _health.removeWhere((id, _) => id.startsWith('js_'));
    _healthRevision.value++;
  }

  void _stopHealth({bool rebuild = true}) {
    final cancel = _checking;
    if (cancel == null) return;
    _checking = null;
    _previousHealth = null;
    if (!cancel.isCompleted) cancel.complete();
    final sub = _healthSub;
    _healthSub = null;
    if (sub != null) unawaited(sub.cancel());
    _healthLifecycle?.dispose();
    _healthLifecycle = null;
    // 原生菜单和应用退后台不会立即重建图源行，也不能等在途探测返回。
    _healthRevision.value++;
    if (rebuild && mounted) setState(() {});
  }

  void _checkSources() {
    if (_busy != null || _checking != null || !widget.active || _tab != 0 ||
        ModalRoute.isCurrentOf(context) != true || !mangaRouteForeground(_service)) {
      return;
    }
    final cancel = Completer<void>();
    final lifecycle = AppLifecycleListener(onInactive: _stopHealth, onHide: _stopHealth);
    setState(() {
      _checking = cancel;
      _previousHealth = _health;
      _health = {};
      _healthLifecycle = lifecycle;
    });
    void finish() {
      if (_checking != cancel) return;
      _checking = null;
      _previousHealth = null;
      _healthSub = null;
      _healthLifecycle?.dispose();
      _healthLifecycle = null;
      _healthRevision.value++;
      if (mounted) setState(() {});
    }
    try {
      _healthSub = _service.workspace.probeEnabledSources(cancel: cancel.future).listen(
        (result) {
          if (!mounted || _checking != cancel || cancel.isCompleted) return;
          _health[result.instanceId] = result;
          _healthRevision.value++;
        },
        onError: (Object error, StackTrace stack) {
          final active = _checking == cancel && !cancel.isCompleted;
          finish();
          if (active && mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '图源体检失败'));
        },
        onDone: () {
          final active = _checking == cancel && !cancel.isCompleted;
          finish();
          if (!active || !mounted) return;
          if (_health.isEmpty) {
            showCampusToast(context, '没有已启用的远端图源');
          } else if (_health.values.every((row) => row.health == MangaRouteHealth.blocked)) {
            showCampusToast(context, MangaRouteHealth.blocked.label);
          } else {
            final available = _health.values.where((row) => row.health == MangaRouteHealth.available).length;
            final unfinished = _health.values.where((row) => row.health == MangaRouteHealth.unfinished).length;
            final completed = _health.length - unfinished;
            final summary = [
              if (completed > 0) '图源可用 $available/$completed',
              if (unfinished > 0) '$unfinished 个未测完',
            ];
            showCampusToast(context, summary.join('，'));
          }
        },
        cancelOnError: true,
      );
    } catch (error, stack) {
      finish();
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '图源体检失败'));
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

  void _routeChanged(String id) {
    if (!mounted) return;
    setState(() {
      _health.remove(id);
      _previousHealth?.remove(id);
    });
  }

  Future<void> _routes(_Source item) async {
    if (_busy != null || !item.hasRoutes || !widget.active || _tab != 0) return;
    _stopHealth();
    await showMangaRouteSheet(
      context, _service, item.id, item.name, source: item.source,
      display: widget.runtime.displayOrientation, onRouteChanged: () => _routeChanged(item.id),
    );
  }

  Future<void> _runAction(_Source item, _Action action, {bool pinned = false}) async {
    final service = _service;
    switch (action) {
      case _Action.pin:
        await _run(item.id, () => service.workspace.setSourcePinned(item.id, !pinned));
      case _Action.latest:
        if (_busy == null) await _catalog(item, latest: true);
      case _Action.session:
        setState(() {
          _sessions.remove(item.id);
        });
      case _Action.routes:
        await _routes(item);
      case _Action.edit:
        await _edit(item.server);
      case _Action.clear:
        await _run(item.id, () => clearMangaSession(context, service, item.id));
      case _Action.retry:
      case _Action.verify:
        await _catalog(item, verify: action == _Action.verify);
      case _Action.disable:
        // [人工决策-2026-12-24 17:20:00] 停用当前扩展直接生效，删除服务仍确认清除配置与凭据。
        await _run(item.id, () async {
          await service.changeExtension(() => service.disableExtension(item.plugin!));
          if (mounted) showCampusToast(context, '扩展已停用');
        });
      case _Action.remove:
        final agreed = await showCampusConfirm(
          context,
          title: '删除图源？',
          message: '将删除「${item.name}」的配置和凭据，取消未完成的下载。书架和离线章节保留。',
          action: '删除',
          destructive: true,
        );
        if (!agreed || !mounted || _service != service) return;
        await _run(item.id, () async {
          await service.workspace.removeRemoteServer(item.id);
          _health.remove(item.id);
          service.setNeedsVerification(item.id, false);
          service.refresh();
          if (mounted) showCampusToast(context, '图源已删除');
        });
    }
  }

  Future<void> _menu(
    BuildContext anchor,
    _Source item, {
    required bool pinned,
    required bool session,
    required bool sessionFailed,
    required bool latest,
  }) async {
    _stopHealth();
    final service = _service;
    final lockRevision = service.lockRevision;
    final extensionRevision = service.extensionRevision;
    final result = await showCampusMenu<_Action>(
      anchor,
      items: [
        CampusMenuItem(
          value: _Action.pin,
          label: pinned ? '取消置顶' : '置顶',
          icon: pinned ? CampusIcons.unpin : CampusIcons.pin,
        ),
        if (latest)
          const CampusMenuItem(value: _Action.latest, label: '最新', icon: CampusIcons.today),
        if (sessionFailed)
          const CampusMenuItem(value: _Action.session, label: '重新读取会话', icon: CampusIcons.sync),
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
    // 原生菜单可能跨过锁屏和解锁，也可能在批量更新完成后才返回。
    if (result == null || !mounted || _service != service || !widget.active || _tab != 0 ||
        ModalRoute.isCurrentOf(context) == false || !mangaRouteForeground(service) ||
        service.lockRevision != lockRevision || service.extensionRevision != extensionRevision) {
      return;
    }
    await _runAction(item, result, pinned: pinned);
  }

  Future<void> _catalog(_Source item, {bool latest = false, bool verify = false}) async {
    _stopHealth();
    await openMangaCatalog(
      context, _service, widget.runtime, item.id, item.name,
      source: item.source, latest: latest, verify: verify, remember: !widget.incognito,
      hasRoutes: item.hasRoutes, onRouteChanged: () => _routeChanged(item.id),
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
    // [人工决策-2026-12-24 17:20:00] 旧版保存的自托管服务也直接进入目录。
    if (!_service.needsVerification(item.id)) return _catalog(item);
    final service = _service;
    final revision = (service.lockRevision, service.extensionRevision);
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
    if (action == null || !mounted || _service != service || !widget.active || _tab != 0 ||
        ModalRoute.isCurrentOf(context) == false || !mangaRouteForeground(service) ||
        revision != (service.lockRevision, service.extensionRevision)) {
      return;
    }
    await _runAction(item, action);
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

  // 安全库按可见行读取，仅缓存布尔值，不让凭据进入界面。
  Future<bool> _session(String id) {
    if (_sessions[id] case final current?) return current;
    final workspace = _service.workspace;
    late final Future<bool> read;
    read = readMangaData(() => workspace.hasSourceSession(id)).then((saved) {
      // 重读已经开始时，先前较慢的结果不能覆盖新值。
      if (identical(_sessions[id], read)) {
        if (saved) {
          _saved.add(id);
        } else {
          _saved.remove(id);
        }
      }
      return saved;
    }, onError: (Object error, StackTrace stack) {
      if (identical(_sessions[id], read)) _saved.remove(id);
      Error.throwWithStackTrace(error, stack);
    });
    return _sessions[id] = read;
  }

  Color _healthTone(CampusPalette palette, MangaSourceHealthSummary result) => switch (result.health) {
    MangaRouteHealth.available => switch (result.bestRttMs ?? 0) {
      > 900 => palette.danger,
      >= 300 => palette.attentionText,
      _ => palette.tagColors[2],
    },
    MangaRouteHealth.challengeRequired || MangaRouteHealth.rateLimited => palette.attentionText,
    MangaRouteHealth.blocked || MangaRouteHealth.unfinished => palette.onSurfaceVariant,
    _ => palette.danger,
  };

  /// 需要验证时始终完整显示。放不下时先舍去语言，其余状态折行。
  /// 体检结果排在最后，陆续返回时不推动前面的文字。
  Widget _status(
    _Source item,
    double width, {
    required bool challenge,
    required bool session,
    required bool sessionFailed,
  }) => ListenableBuilder(
    listenable: _healthRevision,
    builder: (context, _) {
      const verify = '需要网页验证';
      const shield = 16.0;
      const dot = CampusGap.small;
      final palette = CampusPalette.of(context);
      final style = Theme.of(context).textTheme.bodyMedium!;
      final health = item.enabled ? (_health[item.id] ?? _previousHealth?[item.id]) : null;
      final rtt = health?.health == MangaRouteHealth.available ? health?.bestRttMs : null;
      final latency = rtt == null ? health?.health.label : '$rtt ms';
      final states = [if (sessionFailed) '会话读取失败' else if (session) '已保存会话'];

      double measure(String value) => campusTextWidth(context, value, style: style);
      final marked = [
        if (challenge) shield + CampusGap.tight + measure(verify),
        if (latency != null) dot + CampusGap.tight + measure(latency),
      ];
      final full = [...states, item.subtitle].join(' · ');
      final occupied = marked.fold(0.0, (sum, run) => sum + run + CampusGap.small);
      final keepLabel = !item.enabled || (marked.isEmpty && states.isEmpty) || occupied + measure(full) <= width;
      final plain = keepLabel ? full : states.join(' · ');

      Widget run(Widget mark, double size, String value, TextStyle style) => Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.tight,
        children: [
          Padding(padding: EdgeInsets.only(top: campusLineInset(context, size, style: style)), child: mark),
          Flexible(child: BalancedText(value, style: style)),
        ],
      );
      return Wrap(
        spacing: CampusGap.small,
        children: [
          if (challenge)
            run(
              CampusIcon(CampusIcons.shieldAlert, size: shield, color: palette.attentionText),
              shield, verify, style.copyWith(color: palette.attentionText),
            ),
          if (plain.isNotEmpty) DotSeparatedText(plain, style: style),
          if (health != null && latency != null)
            // [人工决策-2026-12-22 19:02:21] 行内延迟只读，测速统一从菜单的「线路与测速」进入。
            // 只截住读数上的轻点，避免冒给整行打开目录。滚动和读屏仍然可用。
            Semantics(
              container: true,
              child: GestureDetector(
                excludeFromSemantics: true,
                behavior: HitTestBehavior.opaque,
                onTap: () {},
                child: run(
                  DecoratedBox(
                    decoration: BoxDecoration(color: _healthTone(palette, health), shape: BoxShape.circle),
                    child: const SizedBox.square(dimension: dot),
                  ),
                  dot, latency, style,
                ),
              ),
            ),
        ],
      );
    },
  );

  /// 每行固定保留操作槽，忙碌、会话回读和体检都不改变列宽。
  Widget _row(_Source item, {required bool pinned, bool session = false, bool sessionFailed = false, bool readingSession = false}) {
    const glyph = 40.0;
    const slot = kMinInteractiveDimension;
    const latestLabel = '最新';
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final busy = readingSession || _busy != null;
    final challenge = item.enabled && _service.needsVerification(item.id);
    final latest = item.enabled && !challenge && item.source?.capabilities.contains(MangaPluginCapability.latest) == true;
    final latestColor = busy ? palette.onSurfaceVariant : palette.primary;
    final latestStyle = text.bodyMedium?.copyWith(color: latestColor);
    return InkWell(
      onTap: busy ? null : () => _open(item),
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.tight, CampusGap.small),
        child: LayoutBuilder(
          builder: (context, box) {
            final latestWidth = math.max(
              slot,
              16 + CampusGap.tight + campusTextWidth(context, latestLabel, style: latestStyle) + CampusGap.small * 2,
            );
            final available = box.maxWidth - glyph - CampusGap.medium - slot;
            // 标题至少留出五个汉字，否则「最新」收进菜单。
            final inline = latest &&
                available - latestWidth >= campusTextWidth(context, '图源标题字', style: text.titleMedium);
            final titleWidth = math.max(0.0, inline ? available - latestWidth : available);
            return Row(
              children: [
                _glyph(item),
                const SizedBox(width: CampusGap.medium),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      BalancedText(item.name, style: text.titleMedium),
                      _status(
                        item, titleWidth, challenge: challenge, session: session, sessionFailed: sessionFailed,
                      ),
                    ],
                  ),
                ),
                // [人工决策-2026-12-22 19:02:21] 行尾「最新」用图标加文字的轻量按钮，不画胶囊。
                if (inline)
                  Semantics(
                    container: true,
                    button: true,
                    enabled: !busy,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(CampusGap.medium),
                      onTap: busy ? null : () => _catalog(item, latest: true),
                      child: SizedBox(
                        width: latestWidth,
                        height: math.max(slot, campusTextHeight(context, latestLabel, style: latestStyle)),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: CampusGap.tight,
                          children: [
                            CampusIcon(CampusIcons.today, size: 16, color: latestColor),
                            Text(latestLabel, maxLines: 1, style: latestStyle),
                          ],
                        ),
                      ),
                    ),
                  ),
                SizedBox.square(
                  dimension: slot,
                  child: Builder(
                    builder: (anchor) => IconButton(
                      tooltip: '图源操作',
                      padding: EdgeInsets.zero,
                      onPressed: busy ? null : () => _menu(
                        anchor, item,
                        pinned: pinned, session: session, sessionFailed: sessionFailed, latest: latest && !inline,
                      ),
                      icon: readingSession || _busy == item.id
                          ? const CampusLoader(size: 20)
                          : CampusIcon(CampusIcons.manage, size: 20, color: palette.onSurfaceVariant),
                    ),
                  ),
                ),
              ],
            );
          },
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
    Widget tile(_Source item, bool pinned) {
      // 分组列表会重建正在收起的旧行，不能为已移除的图源重新读取会话。
      if (item.id == 'local' || !visible.containsKey(item.id)) return _row(item, pinned: pinned);
      return FutureBuilder<bool>(
        future: _session(item.id),
        builder: (_, status) {
          final loading = status.connectionState != ConnectionState.done;
          final saved = loading ? _saved.contains(item.id) : status.data == true;
          return CampusReloadGuard(
            loading: loading,
            child: _row(
              item,
              pinned: pinned,
              session: saved,
              readingSession: loading && !saved && !status.hasData,
              sessionFailed: !loading && status.hasError,
            ),
          );
        },
      );
    }

    final recent = [
      for (final id in data.overview.recentSourceIds.take(5))
        if (visible[id] case final item? when item.enabled) item,
    ];
    return CustomScrollView(
      key: const PageStorageKey('manga-sources'),
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (visible.length >= 4 && recent.isNotEmpty) _recent(recent),
        MangaBrowseSection<_Source>(
          title: '已置顶',
          items: [for (final item in visible.values) if (pins.contains(item.id)) item],
          keyOf: (item) => ValueKey(item.id),
          row: (item) => tile(item, true),
        ),
        MangaBrowseSection<_Source?>(
          title: '本地与自托管',
          items: [for (final item in visible.values) if (!pins.contains(item.id) && item.source == null) item, null],
          keyOf: (item) => item == null ? const ValueKey<String?>(null) : ValueKey(item.id),
          row: (item) => item == null
              ? MangaSettingRow(
                  label: '添加自托管服务',
                  icon: CampusIcons.add,
                  onTap: _busy == null ? _edit : null,
                  trailing: _busy == '' ? const CampusLoader(size: 20) : null,
                )
              : tile(item, false),
        ),
        MangaBrowseSection<_Source>(
          title: '扩展图源',
          items: [for (final item in visible.values) if (!pins.contains(item.id) && item.source != null) item],
          keyOf: (item) => ValueKey(item.id),
          row: (item) => tile(item, false),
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
          final loading = snapshot.connectionState != ConnectionState.done;
          final data = snapshot.data;
          if (data == null) {
            return mangaScrollPlaceholder(
              controller: widget.controller,
              child: !loading && snapshot.hasError
                  ? CampusLoadError(message: '无法读取图源', onRetry: _reload)
                  : const CampusLoading(label: '读取图源'),
            );
          }
          // FutureBuilder 等待时仍会用旧列表构建一帧。只在最新快照上屏时重读会话、淘汰已移除项。
          if (!loading && _sessionSnapshot != _sources) {
            _sessionSnapshot = _sources;
            _sessions.clear();
            _saved.retainAll(data.items.map((item) => item.id));
          }
          return CampusReloadGuard(loading: loading, child: _content(data));
        },
      )),
      _BrowsePanel(child: MangaExtensionsPage(
        key: _extensionsPage,
        host: widget.host,
        runtime: widget.runtime, service: _service, controller: _extensions, active: widget.active && _tab == 1,
        incognito: widget.incognito, onSources: () => _select(0),
        onSelectionChanged: _selectionChanged,
        onRouteChanged: _routeChanged,
      )),
      _BrowsePanel(child: MangaMigrationView(
        runtime: widget.runtime, service: _service, controller: _migration, active: widget.active && _tab == 2,
        incognito: widget.incognito, onRouteChanged: _routeChanged,
      )),
    ],
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: _extensionsSelecting ? _extensionsPage.currentState!.selectionBar(context, onBack: widget.onBack) : mangaAppBar(
      context,
      '浏览',
      onBack: () {
        _stopHealth();
        widget.onBack();
      },
      incognito: widget.incognito,
      showIncognitoIcon: widget.host == null,
      actions: [
        CampusGlassCircleButton(
          label: '全局搜源', size: 44, onPressed: _search, icon: const CampusIcon(CampusIcons.search),
        ),
        if (_tab == 0)
          CampusGlassCircleButton(
            label: _checking == null ? '图源体检' : '停止体检',
            size: 44,
            busy: _checking != null,
            onPressed: _checking == null ? (_busy == null ? _checkSources : null) : _stopHealth,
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
    body: MangaModeStrip(
      host: widget.host,
      child: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                CampusReloadGuard(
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
