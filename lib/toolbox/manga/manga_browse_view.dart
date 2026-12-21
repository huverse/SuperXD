import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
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
import 'package:superxd/toolbox/manga/manga_catalog.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_view.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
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
  });

  final ToolboxRuntime runtime;
  final MangaService service;
  final bool active;
  final ScrollController controller;
  final bool incognito;
  final VoidCallback onBack;

  @override
  MangaBrowseViewState createState() => MangaBrowseViewState();
}

class _Source {
  const _Source({this.server, this.plugin, this.source});

  final MangaRemoteServerSummary? server;
  final MangaInstalledPluginSummary? plugin;
  final MangaPluginSourceDef? source;
  String get id => source?.instanceId ?? server?.instanceId ?? 'local';
  String get name => source?.name ?? server?.displayName ?? '本地图源';
  bool get enabled => plugin?.enabled ?? true;
  IconData get icon => source != null ? CampusIcons.puzzle : server != null ? CampusIcons.web : CampusIcons.folder;
  String get subtitle {
    if (source case final extension?) {
      return enabled ? '扩展 · ${mangaLanguageLabel(extension.language)}' : '扩展已停用';
    }
    return server?.kind.label ?? '导入归档、文件夹或图片';
  }
}

enum _Action { edit, remove, clear, retry, verify, disable }

typedef _Sources = ({
  List<_Source> items,
  MangaModuleOverview overview,
  MangaUpdatePreferences prefs,
  Set<String> languages,
});

class MangaBrowseViewState extends State<MangaBrowseView> {
  final _pages = PageController(keepPage: false);
  final _extensions = ScrollController();
  final _migration = ScrollController();
  int _tab = 0;
  // null 跟随设置，空串为本次浏览临时放开全部语言。
  String? _language;
  bool _disabled = false;
  String? _busy;
  late Future<_Sources> _sources = _load();
  final _sessions = <String, Future<bool>>{};
  MangaService get _service => widget.service;

  ScrollController get activeController => switch (_tab) {
    1 => _extensions,
    2 => _migration,
    _ => widget.controller,
  };

  @override
  void dispose() {
    _pages.dispose();
    _extensions.dispose();
    _migration.dispose();
    super.dispose();
  }

  Future<_Sources> _load() => readMangaData(() async {
    final workspace = _service.workspace;
    final servers = await workspace.remoteServers();
    final plugins = await workspace.installedPlugins();
    return (
      items: [
        const _Source(),
        for (final server in servers) _Source(server: server),
        for (final plugin in plugins)
          if (!plugin.revoked && !plugin.corrupted)
            for (final source in plugin.manifest.sources) _Source(source: source, plugin: plugin),
      ],
      overview: await workspace.overview(),
      prefs: await workspace.updatePreferences(),
      languages: (await workspace.moduleSettings()).defaultSourceLanguages.map(mangaLanguageCode).toSet(),
    );
  });

  void _reload() => setState(() {
    _sessions.clear();
    _sources = _load();
  });

  @override
  void didUpdateWidget(MangaBrowseView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _language = null;
      if (_tab == 0) _reload();
    }
  }

  void _select(int index) {
    if (_busy != null || !_pages.hasClients || !_pages.position.hasContentDimensions || _pages.page == index) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _pages.jumpToPage(index);
    } else {
      unawaited(_pages.animateToPage(index, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic));
    }
  }

  void _pageChanged(int index) {
    FocusScope.of(context).unfocus();
    setState(() => _tab = index);
    if (widget.active && index == 0) _reload();
  }

  Future<void> _search() async {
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
      if (!mounted || !widget.active || ModalRoute.isCurrentOf(context) != true) return;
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
      _busy = null;
      if (mounted) _reload();
    }
  }

  Future<void> _edit([MangaRemoteServerSummary? row]) => _run(row?.instanceId ?? '', () async {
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
    if (changed == true && mounted) showCampusToast(context, '图源已保存');
  });

  Future<void> _runAction(_Source item, _Action action) async {
    final service = _service;
    switch (action) {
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
        if (!agreed || !mounted) return;
        await _run(item.id, () async {
          if (plugin != null) {
            await service.workspace.setPluginEnabled(plugin.id, false, expectedVersion: plugin.manifest.version);
          } else {
            await service.workspace.removeRemoteServer(item.id);
          }
          service.setNeedsVerification(item.id, false);
          service.refresh();
          if (mounted) showCampusToast(context, plugin != null ? '扩展已停用' : '图源已删除');
        });
    }
  }

  Future<void> _menu(BuildContext anchor, _Source item, bool session) async {
    final result = await showCampusMenu<_Action>(
      anchor,
      items: [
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
    await openMangaCatalog(
      context, _service, widget.runtime, item.id, item.name,
      source: item.source, latest: latest, verify: verify, remember: !widget.incognito,
    );
    if (mounted) _reload();
  }

  Future<void> _open(_Source item) async {
    if (_busy != null) return;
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
    final palette = CampusPalette.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: palette.surfaceSelected,
        borderRadius: BorderRadius.circular(CampusGap.medium),
      ),
      child: CampusIcon(item.icon, color: palette.primary),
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

  Widget _row(_Source item, bool pinned, bool session) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final challenge = item.enabled && _service.needsVerification(item.id);
    final latest = item.enabled && item.source?.capabilities.contains(MangaPluginCapability.latest) == true;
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
                ],
              ),
            ),
            if (_busy == item.id)
              const Padding(padding: EdgeInsets.all(CampusGap.medium), child: CampusLoader(size: 20))
            else ...[
              if (latest && !challenge)
                TextButton.icon(
                  onPressed: _busy != null ? null : () => _catalog(item, latest: true),
                  icon: const CampusIcon(CampusIcons.today, size: 16),
                  label: const Text('最新'),
                ),
              IconButton(
                tooltip: pinned ? '取消置顶' : '置顶',
                onPressed: _busy != null ? null : () => _run(
                  item.id, () => _service.workspace.setSourcePinned(item.id, !pinned),
                ),
                icon: CampusIcon(pinned ? CampusIcons.unpin : CampusIcons.pin, color: palette.onSurfaceVariant),
              ),
              if (item.server != null || session)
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
    physics: _busy != null ? const NeverScrollableScrollPhysics() : null,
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
        runtime: widget.runtime, service: _service, controller: _extensions, active: widget.active && _tab == 1,
        incognito: widget.incognito, onSources: () => _select(0),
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
      onBack: widget.onBack,
      incognito: widget.incognito,
      actions: [
        CampusGlassCircleButton(
          label: '全局搜源', size: 44, onPressed: _search, icon: const CampusIcon(CampusIcons.search),
        ),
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
                loading: _busy != null,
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
