import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_categories_page.dart';
import 'package:superxd/toolbox/manga/manga_downloads_page.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_library_view.dart';
import 'package:superxd/toolbox/manga/manga_maintenance_page.dart';
import 'package:superxd/toolbox/manga/manga_remote_sources_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_share_sheet.dart';
import 'package:superxd/toolbox/manga/manga_stats_page.dart';
import 'package:superxd/toolbox/manga/manga_sync_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';
import 'package:superxd/toolbox/manga/manga_updates_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaPage extends StatefulWidget {
  const MangaPage({
    super.key,
    required this.runtime,
    this.resumeReading = false,
  });
  final bool resumeReading;

  final ToolboxRuntime runtime;

  @override
  State<MangaPage> createState() => _MangaPageState();
}

enum _Section {
  library('书架'),
  history('历史'),
  manage('管理');

  const _Section(this.label);
  final String label;
}

enum _Action { sources, downloads, categories, backup, clearHistory }

class _MangaPageState extends State<MangaPage> {
  late Future<MangaService> _ready = _open();
  _Section _section = _Section.library;
  final _visited = {_Section.library};
  bool _searching = false;

  Future<MangaService> _open() async {
    final runtime = widget.runtime;
    try {
      await runtime.initialize();
      final service = await runtime.service<MangaService>(
        MangaService.serviceId,
      );
      if (mounted && widget.resumeReading && widget.runtime == runtime) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => unawaited(_resume(service)),
        );
      }
      return service;
    } catch (error, stack) {
      campusLog('[Manga] action=open errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  Future<void> _resume(MangaService service) async {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    try {
      final row = (await service.workspace.history(limit: 1)).firstOrNull;
      if (!mounted ||
          row == null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      await Navigator.push(
        context,
        CampusPageRoute<void>(
          builder: (_) => MangaReaderPage(
            runtime: widget.runtime,
            service: service,
            chapterId: row.chapterId,
          ),
        ),
      );
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '请从历史记录继续阅读');
    }
  }

  @override
  void didUpdateWidget(MangaPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.runtime != oldWidget.runtime) _ready = _open();
  }

  void _select(_Section section) {
    if (_section == section) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _section = section;
      _visited.add(section);
      _searching = false;
    });
  }

  void _import() => _select(_Section.manage);

  void _sources(MangaService service) => Navigator.push(
    context,
    CampusPageRoute<void>(
      builder: (_) =>
          MangaRemoteSourcesPage(runtime: widget.runtime, service: service),
    ),
  );

  void _downloads(MangaService service) => Navigator.push(
    context,
    CampusPageRoute<void>(
      builder: (_) =>
          MangaDownloadsPage(runtime: widget.runtime, service: service),
    ),
  );

  Future<void> _discover(MangaService service, MangaDiscovery target) async {
    final runtime = widget.runtime;
    final Widget page = switch (target) {
      MangaDiscovery.search => MangaGlobalSearchPage(
        runtime: runtime,
        service: service,
      ),
      MangaDiscovery.extensions => MangaExtensionsPage(
        runtime: runtime,
        service: service,
      ),
      MangaDiscovery.updates => MangaUpdatesPage(
        runtime: runtime,
        service: service,
      ),
      MangaDiscovery.trackers => MangaTrackersPage(
        runtime: runtime,
        service: service,
      ),
      MangaDiscovery.stats => MangaStatsPage(service: service),
      MangaDiscovery.maintenance => MangaMaintenancePage(service: service),
      MangaDiscovery.sync => MangaSyncPage(runtime: runtime, service: service),
      MangaDiscovery.shareList => MangaShareListSheet(
        runtime: runtime,
        service: service,
      ),
    };
    if (target == MangaDiscovery.shareList) {
      await showCampusSheet<void>(context: context, builder: (_) => page);
    } else if (target == MangaDiscovery.sync) {
      try {
        await pushMangaPrivate<void>(context, runtime.displayOrientation, page);
      } catch (error, stack) {
        if (mounted) {
          showMangaError(context, error, stack, message: '同步页隐私保护异常');
        }
      }
    } else {
      await Navigator.push(
        context,
        CampusPageRoute<void>(builder: (_) => page),
      );
    }
  }

  void _toggleSearch() {
    if (_searching) FocusScope.of(context).unfocus();
    setState(() => _searching = !_searching);
  }

  void _back() {
    if (_searching) {
      _toggleSearch();
    } else if (Navigator.canPop(context)) {
      Navigator.pop(context);
    } else {
      GoRouter.maybeOf(context)?.go('/toolbox');
    }
  }

  Future<void> _more(BuildContext anchor, MangaService service) async {
    final action = await showCampusMenu<Enum>(
      anchor,
      items: [
        const CampusMenuItem(
          value: _Action.sources,
          icon: CampusIcons.web,
          label: '远端图源',
        ),
        const CampusMenuItem(
          value: _Action.downloads,
          icon: CampusIcons.download,
          label: '离线下载',
        ),
        const CampusMenuItem(
          value: _Action.categories,
          icon: CampusIcons.tags,
          label: '分类管理',
        ),
        const CampusMenuItem(
          value: _Action.backup,
          icon: CampusIcons.exportLogs,
          label: '备份与恢复',
        ),
        for (final item in MangaDiscovery.values)
          CampusMenuItem(value: item, icon: item.icon, label: item.label),
        if (_section == _Section.history)
          const CampusMenuItem(
            value: _Action.clearHistory,
            icon: CampusIcons.delete,
            label: '清空历史',
            destructive: true,
          ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _Action.sources:
        _sources(service);
      case _Action.downloads:
        _downloads(service);
      case _Action.categories:
        await Navigator.push(
          context,
          CampusPageRoute<void>(
            builder: (_) => MangaCategoriesPage(service: service),
          ),
        );
      case _Action.backup:
        _select(_Section.manage);
      case MangaDiscovery():
        await _discover(service, action);
      case _Action.clearHistory:
        await clearMangaHistory(context, service);
    }
  }

  Widget _panel(MangaService service, _Section section) {
    if (!_visited.contains(section)) return const SizedBox.shrink();
    final active = _section == section;
    return TickerMode(
      enabled: active,
      child: switch (section) {
        _Section.library => MangaLibraryView(
          runtime: widget.runtime,
          service: service,
          searching: active && _searching,
          onImport: _import,
        ),
        _Section.history => MangaHistoryView(
          runtime: widget.runtime,
          service: service,
          searching: active && _searching,
        ),
        _Section.manage => MangaBackupPage(
          runtime: widget.runtime,
          service: service,
          active: active,
          onSources: () => _sources(service),
          onDownloads: () => _downloads(service),
          onDiscover: (target) => _discover(service, target),
        ),
      },
    );
  }

  Widget _content(MangaService service) => SafeArea(
    bottom: false,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: CampusGap.large,
                vertical: CampusGap.small,
              ),
              child: CampusSegmented<_Section>(
                values: _Section.values,
                label: (section) => section.label,
                selected: _section,
                onSelected: _select,
              ),
            ),
            // 各分段首次访问才加载，切换时保留滚动位置和导入进度。
            Expanded(
              child: IndexedStack(
                index: _section.index,
                sizing: StackFit.expand,
                children: [
                  for (final section in _Section.values)
                    _panel(service, section),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<MangaService>(
    future: _ready,
    builder: (context, snapshot) {
      final service = snapshot.connectionState == ConnectionState.done
          ? snapshot.data
          : null;
      final available =
          MediaQuery.sizeOf(context).width -
          MediaQuery.paddingOf(context).horizontal -
          kToolbarHeight -
          CampusGap.small -
          campusTextWidth(
            context,
            '漫画',
            style: Theme.of(context).textTheme.titleLarge,
          );
      return PopScope(
        canPop: !_searching,
        onPopInvokedWithResult: (popped, result) {
          if (!popped && _searching) _toggleSearch();
        },
        child: Scaffold(
          appBar: AppBar(
            leading: IconButton(
              tooltip: '返回',
              onPressed: _back,
              icon: const CampusIcon(CampusIcons.back),
            ),
            title: const Text('漫画'),
            actions: [
              if (service != null && _section != _Section.manage) ...[
                CampusGlassCircleButton(
                  label: _searching ? '收起搜索' : '搜索',
                  size: 44,
                  onPressed: _toggleSearch,
                  icon: CampusIcon(
                    _searching ? CampusIcons.close : CampusIcons.search,
                  ),
                ),
                CampusGlassCircleButton(
                  label: '导入',
                  size: 44,
                  onPressed: _import,
                  icon: const CampusIcon(CampusIcons.installFile),
                ),
                if (available >= 5 * kMinInteractiveDimension)
                  CampusGlassCircleButton(
                    label: '远端图源',
                    size: 44,
                    onPressed: () => _sources(service),
                    icon: const CampusIcon(CampusIcons.web),
                  ),
                if (available >= 4 * kMinInteractiveDimension)
                  CampusGlassCircleButton(
                    label: '离线下载',
                    size: 44,
                    onPressed: () => _downloads(service),
                    icon: const CampusIcon(CampusIcons.download),
                  ),
                Padding(
                  padding: const EdgeInsets.only(right: CampusGap.small),
                  child: Builder(
                    builder: (anchor) => CampusGlassCircleButton(
                      label: '更多',
                      size: 44,
                      onPressed: () => _more(anchor, service),
                      icon: const CampusIcon(CampusIcons.manage),
                    ),
                  ),
                ),
              ],
            ],
          ),
          body: service != null
              ? _content(service)
              : snapshot.hasError
              ? CampusLoadError(
                  message: '无法打开漫画库',
                  onRetry: () => setState(() {
                    _ready = _open();
                  }),
                )
              : const CampusLoading(label: '正在打开漫画库'),
        ),
      );
    },
  );
}
