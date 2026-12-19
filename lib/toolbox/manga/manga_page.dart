import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/theme/animated_branches.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/manga_browse_view.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_library_view.dart';
import 'package:superxd/toolbox/manga/manga_more_view.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/manga_updates_page.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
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

class _MangaPageState extends State<MangaPage> {
  late Future<MangaService> _ready = _open();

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

  @override
  Widget build(BuildContext context) => FutureBuilder<MangaService>(
    future: _ready,
    builder: (context, snapshot) {
      final service = snapshot.connectionState == ConnectionState.done ? snapshot.data : null;
      if (service != null) return _MangaHome(key: ObjectKey(service), runtime: widget.runtime, service: service);
      return Scaffold(
        appBar: mangaAppBar(context, '书架', onBack: () => _leave(context), incognito: false),
        body: snapshot.hasError
            ? CampusLoadError(
                message: '无法打开漫画库',
                onRetry: () => setState(() {
                  _ready = _open();
                }),
              )
            : const CampusLoading(label: '正在打开漫画库'),
      );
    },
  );
}

void _leave(BuildContext context) {
  final router = GoRouter.maybeOf(context);
  if (!Navigator.canPop(context)) {
    router?.go('/toolbox');
    return;
  }
  // 从桌面续读或搜索直达时，上一页可能是首页。左上按钮仍退到百宝箱，系统返回沿用原路由栈。
  final stack = router?.routerDelegate.currentConfiguration.matches;
  if (router != null && stack != null && stack.length > 1 && stack[stack.length - 2].matchedLocation != '/toolbox') {
    unawaited(router.pushReplacement<void>('/toolbox'));
    return;
  }
  Navigator.pop(context);
}

enum _Section { library, updates, history, browse, more }

class _MangaHome extends StatefulWidget {
  const _MangaHome({super.key, required this.runtime, required this.service});

  final ToolboxRuntime runtime;
  final MangaService service;

  @override
  State<_MangaHome> createState() => _MangaHomeState();
}

class _MangaHomeState extends State<_MangaHome> {
  _Section _section = _Section.library;
  final _visited = {_Section.library};
  final _scroll = [for (final _ in _Section.values) ScrollController(keepScrollOffset: false)];
  final _batch = MangaLibraryBatch();
  bool _searching = false;
  bool _clearing = false;
  bool _incognito = false;
  double _swipe = 0;
  int _revision = 0;
  var _overview = const MangaModuleOverview();
  StreamSubscription<List<MangaDownloadTask>>? _downloads;

  @override
  void initState() {
    super.initState();
    _batch.addListener(_selectionChanged);
    widget.service.addListener(_refresh);
    _refresh();
    _observeDownloads();
  }

  @override
  void dispose() {
    widget.service.removeListener(_refresh);
    unawaited(_downloads?.cancel().catchError(_downloadError));
    for (final controller in _scroll) {
      controller.dispose();
    }
    _batch.dispose();
    super.dispose();
  }

  void _selectionChanged() => setState(() {});

  // 只在新章节发布后刷新各栏，下载中的页进度由对应行自己订阅。
  void _observeDownloads() {
    Set<int>? previous;
    try {
      _downloads = widget.service.watchDownloads().listen((tasks) {
        final published = {
          for (final task in tasks)
            if (task.status == MangaDownloadStatus.published) task.chapterId,
        };
        final old = previous;
        previous = published;
        if (mounted && !_clearing && old != null && !old.containsAll(published)) widget.service.refresh();
      }, onError: _downloadError);
    } catch (error, stack) {
      // 仅接入本地工作区时仍可正常打开书架。
      _downloadError(error, stack);
    }
  }

  void _downloadError(Object error, StackTrace stack) {
    campusLog('[Manga] action=watchDownloads errorType=${error.runtimeType}\n$stack');
  }

  void _refresh() async {
    if (_clearing) return;
    final revision = ++_revision;
    final workspace = widget.service.workspace;
    try {
      final (reader, overview) = await (workspace.readerPreferences(), workspace.overview()).wait;
      if (!mounted || _clearing || revision != _revision) return;
      setState(() {
        _incognito = reader.incognito;
        _overview = overview;
      });
    } catch (error, stack) {
      campusLog('[Manga] action=overview errorType=${error.runtimeType}\n$stack');
      if (mounted && !_clearing && revision == _revision) showCampusToast(context, '漫画概览读取失败');
    }
  }

  void _select(_Section section) {
    if (_section == section || _clearing || _batch.active) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _section = section;
      _visited.add(section);
      _searching = false;
    });
  }

  void _reselect(int index) {
    final controller = _scroll[index];
    if (!controller.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      controller.jumpTo(0);
    } else {
      unawaited(controller.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic));
    }
  }

  void _toggleSearch() {
    if (_searching) FocusScope.of(context).unfocus();
    setState(() => _searching = !_searching);
  }

  bool get _editing => _searching || _batch.active;

  // [人工决策-2026-12-19 18:53:32] 先退出多选或搜索。左上返回及 iOS 侧滑直接离开，系统返回先回书架。
  void _back() {
    if (_batch.active) {
      _batch.close();
    } else if (_searching) {
      _toggleSearch();
    } else {
      _leave(context);
    }
  }

  // 编辑态由本页消费一次返回，普通浏览始终让 CampusPageRoute 自己处理跟手转场。
  void _endSwipe(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final direction = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    final width = MediaQuery.sizeOf(context).width;
    final back = velocity.abs() >= width ? velocity * direction > 0 : _swipe * direction > width / 2;
    if (back && _editing && !_clearing) _back();
  }

  void _import() => unawaited(importLocalManga(context, widget.service));

  void _browse() => _select(_Section.browse);

  Widget _panel(_Section section) {
    if (!_visited.contains(section)) return const SizedBox.shrink();
    final active = section == _section;
    final controller = _scroll[section.index];
    final runtime = widget.runtime;
    final service = widget.service;
    return switch (section) {
      _Section.library => MangaLibraryView(
        runtime: runtime,
        service: service,
        controller: controller,
        active: active,
        onBack: _back,
        searching: active && _searching,
        onSearch: _toggleSearch,
        incognito: _incognito,
        onImport: _import,
        onBrowse: _browse,
        onMore: () => _select(_Section.more),
        overview: _overview,
        batch: _batch,
      ),
      _Section.updates => MangaUpdatesPage(
        runtime: runtime,
        service: service,
        controller: controller,
        active: active,
        onBack: _back,
        incognito: _incognito,
        lastCheckedAt: _overview.lastCheckedAt,
      ),
      _Section.history => MangaHistoryView(
        runtime: runtime,
        service: service,
        controller: controller,
        active: active,
        onBack: _back,
        searching: active && _searching,
        onSearch: _toggleSearch,
        incognito: _incognito,
        onLibrary: () => _select(_Section.library),
        onBrowse: _browse,
        bookCount: _overview.totalCount,
      ),
      _Section.browse => MangaBrowseView(
        runtime: runtime,
        service: service,
        controller: controller,
        active: active,
        onBack: _back,
        incognito: _incognito,
      ),
      _Section.more => MangaMoreView(
        runtime: runtime,
        service: service,
        controller: controller,
        active: active,
        onBack: _back,
        incognito: _incognito,
        overview: _overview,
        onClearing: (value) => setState(() => _clearing = value),
      ),
    };
  }

  Widget _navigation(BuildContext context) => CampusNavigationBar(
    items: [
      const CampusNavItem(label: '书架', icon: CampusIcons.library),
      CampusNavItem(
        label: '更新',
        icon: CampusIcons.reminder,
        badge: _overview.unreadUpdates,
        semanticHint: _overview.unreadUpdates > 0 ? '${_overview.unreadUpdates} 章未读' : null,
      ),
      const CampusNavItem(label: '历史', icon: CampusIcons.history),
      const CampusNavItem(label: '浏览', icon: CampusIcons.compass),
      CampusNavItem(
        label: '更多',
        icon: CampusIcons.manage,
        dot: _incognito,
        dotColor: CampusPalette.of(context).attentionText,
        semanticHint: _incognito ? '无痕模式已开启' : null,
      ),
    ],
    selected: _section.index,
    onSelected: (index) => _select(_Section.values[index]),
    onReselected: _reselect,
    replacement: MangaBatchBar(batch: _batch, service: widget.service),
    showReplacement: _batch.active,
  );

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom > 0;
    final handleSwipe = campusIos && _editing;
    final bottom = media.padding.bottom + CampusGap.medium;
    final reserved = CampusNavigationBar.heightOf(context) + CampusGap.small + bottom + CampusGap.medium;
    final body = media.copyWith(
      padding: media.padding.copyWith(bottom: reserved),
      viewPadding: media.viewPadding.copyWith(bottom: reserved),
    );
    return PopScope(
      canPop: !_clearing && !_editing && (campusIos || _section == _Section.library),
      onPopInvokedWithResult: (popped, _) {
        if (popped || _clearing) return;
        if (_editing) {
          _back();
        } else {
          _select(_Section.library);
        }
      },
      child: IgnorePointer(
        ignoring: _clearing,
        child: Stack(
          children: [
            Positioned.fill(
              child: MediaQuery(
                data: keyboard ? media : body,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  excludeFromSemantics: true,
                  onHorizontalDragStart: handleSwipe ? (_) => _swipe = 0 : null,
                  onHorizontalDragUpdate: handleSwipe ? (details) => _swipe += details.primaryDelta! : null,
                  onHorizontalDragEnd: handleSwipe ? _endSwipe : null,
                  child: AnimatedBranches(
                    index: _section.index,
                    children: [for (final section in _Section.values) _panel(section)],
                  ),
                ),
              ),
            ),
            Positioned(
              left: CampusGap.large,
              right: CampusGap.large,
              bottom: bottom,
              child: Offstage(
                offstage: keyboard,
                child: TickerMode(
                  enabled: !keyboard,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 620),
                      child: CampusToastAnchor(
                        enabled: !keyboard,
                        child: Material(type: MaterialType.transparency, child: _navigation(context)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
