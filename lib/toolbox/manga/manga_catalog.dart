import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_category_picker.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_server_editor.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

// 目录和迁移都可以回到详情。由入口提供构造函数，沿目录下钻透传，避免反向引用详情页。
typedef MangaDetailBuilder = Widget Function({
  required ToolboxRuntime runtime,
  required MangaService service,
  required int mangaId,
});

Future<void> openMangaCatalog(
  BuildContext context,
  MangaService service,
  ToolboxRuntime runtime,
  String instanceId,
  String title, {
  required MangaDetailBuilder detailBuilder,
  MangaPluginSourceDef? source,
  MangaRemoteServerSummary? server,
  bool? hasRoutes,
  VoidCallback? onRouteChanged,
  bool latest = false,
  bool verify = false,
  bool remember = true,
  String initialQuery = '',
  Map<String, String> initialFilters = const {},
  List<MangaPluginFilterDef> initialDefinitions = const [],
  bool dynamicFilters = false,
}) async {
  final page = Navigator.push(
    context,
    CampusPageRoute<void>(
      builder: (_) => MangaCatalogPage(
        detailBuilder: detailBuilder,
        service: service, runtime: runtime, instanceId: instanceId, title: title,
        initialQuery: initialQuery, initialFilters: initialFilters, initialDefinitions: initialDefinitions, dynamicFilters: dynamicFilters,
        source: source, server: server, hasRoutes: hasRoutes, onRouteChanged: onRouteChanged, latest: latest, verify: verify,
      ),
    ),
  );
  if (remember) {
    try {
      await service.workspace.touchSource(instanceId);
    } catch (error, stack) {
      campusLog('[Manga] action=rememberSource errorType=${error.runtimeType}\n$stack');
    }
  }
  await page;
}

Future<void> clearMangaSession(BuildContext context, MangaService service, String instanceId) async {
  final lock = service.lockRevision, restore = service.restoreRevision, extension = service.extensionRevision;
  bool current() => context.mounted && ModalRoute.isCurrentOf(context) == true &&
      mangaRouteForeground(service) && lock == service.lockRevision &&
      restore == service.restoreRevision && extension == service.extensionRevision;
  final agreed = await showCampusConfirm(
    context,
    title: '清除验证会话？',
    message: '清除后，访问这个图源时可能需要重新验证。',
    action: '清除',
    destructive: true,
  );
  if (!agreed || !current()) return;
  try {
    await service.workspace.clearSourceSession(instanceId);
    service.refresh();
    if (context.mounted && current()) showCampusToast(context, '验证会话已清除');
  } catch (error, stack) {
    if (context.mounted && current()) showMangaError(context, error, stack, message: '验证会话清除失败');
  }
}

class MangaRefreshBanner extends StatelessWidget {
  const MangaRefreshBanner({
    super.key, required this.reason, required this.onRetry, required this.busy,
    this.onRoutes, this.onRevert, this.onVerify,
  });

  final String reason;
  final bool busy;
  final VoidCallback? onRetry, onRoutes, onRevert, onVerify;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final style = Theme.of(context).textTheme.bodyMedium!;
    Widget action(String label, IconData icon, VoidCallback? tap) => FilledButton.tonalIcon(
      onPressed: tap, icon: CampusIcon(icon, size: 18), label: Text(label),
      style: FilledButton.styleFrom(
        minimumSize: const Size.square(kMinInteractiveDimension),
        textStyle: style.copyWith(fontWeight: FontWeight.w600),
        padding: const EdgeInsets.symmetric(horizontal: 10),
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Color.alphaBlend(palette.danger.withValues(alpha: .08), palette.surface),
        border: Border.all(color: palette.surfaceBorder), borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Row(spacing: CampusGap.small, children: [
            CampusIcon(CampusIcons.failed, size: 18, color: palette.danger),
            Expanded(child: Text('刷新失败，仍显示上次结果',
                style: style.copyWith(color: palette.onSurface, fontWeight: FontWeight.w600))),
          ]),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 26),
            child: Text(reason, style: style.copyWith(color: palette.onSurfaceVariant, fontWeight: FontWeight.w500)),
          ),
          Wrap(spacing: CampusGap.small, runSpacing: CampusGap.tight, children: [
            action(busy ? '停止' : '重试', busy ? CampusIcons.stop : CampusIcons.sync, onRetry),
            if (onRoutes != null) action('切线', CampusIcons.speed, busy ? null : onRoutes),
            if (onRevert != null) action('切回', CampusIcons.restore, busy ? null : onRevert),
            if (onVerify != null) action('进行验证', CampusIcons.web, busy ? null : onVerify),
          ]),
        ]),
      ),
    );
  }
}

/// 自托管目录、扩展与全局搜源共享下钻、入架与详情。
abstract class MangaCatalogView extends StatefulWidget {
  const MangaCatalogView({super.key, required this.service, required this.runtime, required this.detailBuilder, this.depth = 0});

  final MangaDetailBuilder detailBuilder;
  final MangaService service;
  final ToolboxRuntime runtime;
  final int depth;
}

enum _Open { details, add }

abstract class MangaCatalogState<T extends MangaCatalogView> extends State<T> {
  (MangaRemoteMangaItem, _Open)? _syncing;
  Completer<void>? _filterRequest;
  Completer<void>? _resumeDirectory;
  bool get loadingFilters => _filterRequest != null;
  bool get syncing => _syncing != null || loadingFilters;

  @override
  void dispose() {
    _filterRequest?.complete();
    final resume = _resumeDirectory;
    if (resume != null && !resume.isCompleted) resume.complete();
    super.dispose();
  }

  Future<List<MangaPluginFilterDef>?> loadFilters(String instanceId) async {
    if (syncing) return null;
    final request = Completer<void>();
    setState(() => _filterRequest = request);
    try {
      return await widget.service.workspace.sourceFilters(instanceId, cancel: request.future);
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '无法读取筛选项'));
      return null;
    } finally {
      if (mounted) setState(() => _filterRequest = null);
    }
  }

  // 只覆盖当前结果中入架或在详情改过的书，不为回显状态重新请求图源。
  final _addedIds = <(String, String), ({bool favorite, String? cover})>{};

  void clearCatalogChanges([String? instanceId]) =>
      _addedIds.removeWhere((key, _) => instanceId == null || key.$1 == instanceId);

  Future<void> _sync(String instanceId, MangaRemoteMangaItem item, _Open action, bool Function()? isCurrent) async {
    if (syncing) return;
    FocusScope.of(context).unfocus();
    setState(() => _syncing = (item, action));
    try {
      final service = widget.service;
      final workspace = service.workspace;
      bool current() => mounted && identical(widget.service, service) && (isCurrent?.call() ?? true);
      final direct = action == _Open.add && (await workspace.moduleSettings()).defaultCategoryId == 0;
      if (!mounted || !current() || ModalRoute.of(context)?.isCurrent != true) return;
      final id = await mangaManualRead(
        context, MangaInteraction(() => widget.service, instanceId, matches: current), widget.runtime.displayOrientation,
        () => service.syncSourceManga(instanceId, item, favorite: direct),
      );
      if (!mounted || !current() || ModalRoute.of(context)?.isCurrent != true) return;
      widget.service.setNeedsVerification(instanceId, false);
      final key = (instanceId, item.id);
      if (action == _Open.add) {
        if (direct) {
          final previous = _addedIds[key];
          _addedIds[key] = (favorite: true, cover: previous == null ? item.coverPath : previous.cover);
          showCampusToast(context, '已加入书架');
        } else {
          final book = await workspace.manga(id);
          if (!mounted || !current() || ModalRoute.of(context)?.isCurrent != true) return;
          if (book == null) {
            showCampusToast(context, '找不到这本漫画');
          } else if (await addMangaToLibrary(context, widget.service, book, isCurrent: current) && current()) {
            _addedIds[key] = (favorite: true, cover: book.coverPath);
          }
        }
        return;
      }
      await Navigator.push(
        context,
        CampusPageRoute<void>(
          builder: (_) => widget.detailBuilder(service: widget.service, runtime: widget.runtime, mangaId: id),
        ),
      );
      if (!current()) return;
      final book = await workspace.manga(id);
      if (current() && book != null) _addedIds[key] = (favorite: book.favorite, cover: book.coverPath);
    } catch (error, stack) {
      if (mounted && error is MangaRemoteException && error.code == MangaErrorCode.challengeRequired) {
        widget.service.setNeedsVerification(instanceId, true);
      }
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '无法同步章节'));
    } finally {
      if (mounted) setState(() => _syncing = null);
    }
  }

  void resetDirectory(MangaRemoteServerSummary server);

  // 编辑成功回执可能晚于锁屏。先撤掉旧目录，再等前台解锁，期间不发新请求。
  Future<bool> directoryAccess() async {
    final service = widget.service;
    final restore = service.restoreRevision;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      final resume = _resumeDirectory = Completer<void>();
      final listener = AppLifecycleListener(onResume: () {
        if (!resume.isCompleted) resume.complete();
      });
      try {
        await resume.future;
      } finally {
        listener.dispose();
        _resumeDirectory = null;
      }
    }
    if (mounted && service.mangaPinEnabled && !service.mangaUnlocked) await service.waitForChallengeUnlock();
    return mounted && identical(widget.service, service) && restore == service.restoreRevision &&
        mangaRouteForeground(service) && !service.applyingPrivacy && ModalRoute.isCurrentOf(context) == true;
  }

  Future<void> _openDirectory(String instanceId, MangaRemoteMangaItem item) async {
    if (widget.depth >= 16) {
      showCampusToast(context, '目录层级过深');
      return;
    }
    final reset = await Navigator.push(
      context,
      CampusPageRoute<MangaRemoteServerSummary>(
        builder: (_) => MangaCatalogPage(
          detailBuilder: widget.detailBuilder,
          service: widget.service,
          runtime: widget.runtime,
          instanceId: instanceId,
          title: item.title,
          directory: item,
          server: switch (widget) {MangaCatalogPage current => current.server, _ => null},
          depth: widget.depth + 1,
        ),
      ),
    );
    if (reset != null && reset.instanceId == instanceId && mounted && ModalRoute.isCurrentOf(context) == true) {
      resetDirectory(reset);
    }
  }

  Widget catalogSearch(TextEditingController controller, VoidCallback? search, {bool enabled = true}) {
    const hint = '搜索漫画';
    const searchLabel = '搜索';
    const padding = EdgeInsets.symmetric(horizontal: CampusGap.large);
    final field = CampusSearchField(
      controller: controller,
      enableIMEPersonalizedLearning: !widget.service.confirmedIncognito,
      hint: hint,
      enabled: enabled && !syncing,
      onSubmitted: (_) => search?.call(),
    );
    final action = Tooltip(
      message: searchLabel,
      child: FilledButton.tonal(
        style: FilledButton.styleFrom(padding: padding),
        onPressed: search,
        child: const Text(searchLabel),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final theme = Theme.of(context);
        // CampusSearchField 前缀连间距占 48，空框末端还要计入 Material 3 描边的 gapPadding。
        final hintStyle = theme.textTheme.bodyLarge!.merge(theme.inputDecorationTheme.hintStyle);
        final fieldWidth = campusTextWidth(context, hint, style: hintStyle) +
            kMinInteractiveDimension + CampusGap.large + const OutlineInputBorder().gapPadding;
        // 按钮内的 Material 自设文字样式，不继承外层字距。
        final buttonStyle = FilledButtonTheme.of(context).style?.textStyle?.resolve(const {})?.copyWith(inherit: false) ??
            theme.textTheme.labelLarge;
        final buttonWidth = campusTextWidth(context, searchLabel, style: buttonStyle) + padding.horizontal;
        if (box.maxWidth < fieldWidth + CampusGap.small + buttonWidth) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: CampusGap.small, children: [field, action]);
        }
        return Row(spacing: CampusGap.small, children: [Expanded(child: field), action]);
      },
    );
  }

  Widget catalogTile(
    String instanceId,
    MangaRemoteMangaItem item, {
    bool grid = false,
    bool pauseCovers = false,
    bool Function()? isCurrent,
    ValueChanged<bool>? onRelayCandidateChanged,
    int coverRevision = 0,
  }) {
    final directory = item.navigationCursor != null;
    final changed = _addedIds[(instanceId, item.id)];
    final inLibrary = changed?.favorite ?? item.inLibrary;
    final palette = CampusPalette.of(context);
    final opening = _syncing == (item, _Open.details);
    final adding = _syncing == (item, _Open.add);
    bool canAct() => mounted && !syncing && (isCurrent?.call() ?? true);
    void choose(_Open action) {
      // 另一根手指可能在按下和松开之间发起回读。
      if (!canAct()) return;
      unawaited(directory ? _openDirectory(instanceId, item) : _sync(instanceId, item, action, isCurrent));
    }
    final enabled = canAct();
    final open = enabled ? () => choose(_Open.details) : null;
    final add = enabled ? () => choose(_Open.add) : null;
    final cover = MangaRemoteCover(
      service: widget.service,
      instanceId: instanceId,
      localPath: changed?.cover ?? item.coverPath,
      remote: item.cover,
      cacheScope: this,
      paused: pauseCovers,
      onRelayCandidateChanged: onRelayCandidateChanged,
      revision: coverRevision,
      builder: (path, preview) {
        final tile = grid
          ? MangaCoverTile(
              path: path,
              preview: preview,
              title: item.title,
              plainPlaceholder: directory,
              semanticLabel: [if (directory) '目录', item.title, if (inLibrary) _LibraryBadge.label].join('，'),
              onTap: open,
            )
          : MangaCoverTile(path: path, preview: preview, thumbnail: true,
              plainPlaceholder: directory, fallbackTitle: directory ? null : item.title);
        if (!directory) return tile;
        final artwork = path != null || preview != null;
        return Stack(fit: StackFit.expand, children: [
          tile,
          IgnorePointer(child: Center(child: Container(
            width: 56, height: 56, alignment: Alignment.center,
            decoration: artwork ? BoxDecoration(color: Colors.black.withValues(alpha: .68), shape: BoxShape.circle) : null,
            child: CampusIcon(CampusIcons.folder, color: artwork ? Colors.white : palette.onSurfaceVariant, size: 28),
          ))),
        ]);
      },
    );
    if (grid) {
      return Stack(
        key: ObjectKey(item),
        fit: StackFit.expand,
        children: [
          cover,
          if (inLibrary) ...[
            IgnorePointer(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(CampusGap.medium),
                child: ColoredBox(color: Colors.black.withValues(alpha: .18)),
              ),
            ),
            PositionedDirectional(
              start: _LibraryBadge.inset,
              top: _LibraryBadge.inset,
              end: _LibraryBadge.inset,
              child: IgnorePointer(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ExcludeSemantics(child: _LibraryBadge(busy: opening)),
                ),
              ),
            ),
          ],
          if (!directory && !inLibrary)
            PositionedDirectional(
              end: CampusGap.tight, top: CampusGap.tight,
              child: Material(
                shape: const CircleBorder(),
                color: Colors.black.withValues(alpha: .68),
                child: IconButton(
                  tooltip: '加入书架',
                  onPressed: add,
                  icon: adding || opening ? const CampusLoader(size: 20, color: Colors.white) : const CampusIcon(CampusIcons.add, color: Colors.white),
                ),
              ),
            ),
        ],
      );
    }
    final text = Theme.of(context).textTheme;
    final title = MangaBookTitle(item.title, style: text.titleMedium);
    final action = directory
        ? const CampusIcon(CampusIcons.next)
        : inLibrary
        ? _LibraryBadge(busy: opening)
        : OutlinedButton.icon(
            onPressed: add,
            style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium)),
            icon: adding || opening ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.add, size: 20),
            label: const Text('加入书架'),
          );
    return CampusSurface(
      key: ObjectKey(item),
      margin: const EdgeInsets.only(bottom: CampusGap.small),
      onTap: open,
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.small),
      child: Row(
        spacing: CampusGap.medium,
        children: [
          SizedBox(width: directory ? 56 : 44, height: directory ? 84 : 66, child: cover),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final minimum = campusTextWidth(context, '漫画书名', style: text.titleMedium) +
                    campusTextWidth(context, '加入书架', style: text.labelLarge) + 20 + CampusGap.medium * 3 + CampusGap.small;
                if (!directory && box.maxWidth < minimum) {
                  return Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: CampusGap.tight, children: [title, action]);
                }
                return Row(spacing: CampusGap.medium, children: [Expanded(child: title), action]);
              },
            ),
          ),
        ],
      ),
    );
  }
}

// [人工决策-2026-12-22 17:43:19] 目录和搜源共用主色实底标签，对勾表示已收藏，压在封面上也要保持可读。
class _LibraryBadge extends StatelessWidget {
  const _LibraryBadge({required this.busy});

  final bool busy;
  static const label = '已在书架';
  static const inset = CampusGap.tight + CampusGap.hairline;
  static const _padding = EdgeInsets.symmetric(horizontal: inset, vertical: CampusGap.hairline);
  static const _iconSize = 14.0;
  static const _spacing = CampusGap.hairline;

  static TextStyle _style(BuildContext context) => Theme.of(context).textTheme.bodyMedium!.copyWith(
    color: CampusPalette.of(context).primary,
    fontSize: CampusFontSize.secondary,
    fontWeight: FontWeight.w600,
    height: 1.2,
  );

  static double gridWidth(BuildContext context) =>
      campusTextWidth(context, label, style: _style(context)) + _iconSize + _spacing + _padding.horizontal + inset * 2;

  @override
  Widget build(BuildContext context) {
    final style = _style(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: campusSurfaceFill(context, selected: true, solid: true),
        borderRadius: BorderRadius.circular(inset),
      ),
      child: Padding(
        padding: _padding,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: _spacing,
          children: [
            if (busy)
              CampusLoader(size: _iconSize, color: style.color)
            else
              CampusIcon(CampusIcons.check, size: _iconSize, color: style.color),
            Flexible(child: Text(label, style: style)),
          ],
        ),
      ),
    );
  }
}

class MangaCatalogPage extends MangaCatalogView {
  const MangaCatalogPage({
    required super.service,
    required super.runtime,
    required super.detailBuilder,
    required this.instanceId,
    required this.title,
    this.source,
    this.server,
    this.hasRoutes,
    this.onRouteChanged,
    this.directory,
    this.latest = false,
    this.verify = false,
    this.initialQuery = '',
    this.initialFilters = const {},
    this.initialDefinitions = const [],
    this.dynamicFilters = false,
    super.key,
    super.depth,
  });

  final String instanceId;
  final String title;
  final MangaPluginSourceDef? source;
  final MangaRemoteServerSummary? server;
  final bool? hasRoutes;
  final VoidCallback? onRouteChanged;
  final MangaRemoteMangaItem? directory;
  final bool latest;
  final bool verify;
  final String initialQuery;
  final Map<String, String> initialFilters;
  final List<MangaPluginFilterDef> initialDefinitions;
  final bool dynamicFilters;

  @override
  State<MangaCatalogPage> createState() => _CatalogState();
}

class _CatalogState extends MangaCatalogState<MangaCatalogPage> {
  late final _search = TextEditingController(text: widget.initialQuery);
  final _back = <String?>[];
  late bool _latest = widget.latest;
  bool get _hasLatest => widget.latest || widget.source?.capabilities.contains(MangaPluginCapability.latest) == true;
  MangaCatalogFilter _filter = const MangaCatalogFilter();
  late String _query = widget.initialQuery;
  int _browseRevision = 0;
  late String? _cursor = widget.directory?.navigationCursor;
  Completer<void>? _reading;
  Completer<void>? _failover;
  AppLifecycleListener? _lifecycle;
  bool _probing = false;
  late bool _hasRoutes = widget.hasRoutes ?? (widget.source?.routes.isNotEmpty == true);
  Future<void>? _findingRoutes;
  late Future<MangaRemoteCatalogPage> _page = _load(verify: widget.verify)..ignore();
  ({Future<MangaRemoteCatalogPage> request, MangaRemoteCatalogPage page})? _displayed;
  StreamSubscription<EndpointSelectionEvent>? _selections;
  late List<MangaPluginRouteGroupDef> _groups = widget.source?.routes ?? const [];
  MangaSourceRouteProbeReport? _switched;
  int _siteRevision = -1, _coverRevision = 0, _coverSelection = -1;
  late int _relayRevision;
  bool _pendingReload = false, _pendingCovers = false;
  int _requestSiteRevision = -1;
  bool _inRoutes = false;
  Object? _failure;
  ({bool post, bool safe, String? group})? _proof;
  bool _staleRoute = false;
  final _failedCovers = <MangaRemoteMangaItem>{};
  bool _prompted = false;

  @override
  void initState() {
    super.initState();
    _relayRevision = widget.service.coverRelayRevision;
    widget.service.addListener(_relayChanged);
    widget.service.lockChanges.addListener(_cancelFailover);
    final source = widget.source;
    if (widget.hasRoutes == false || source == null && !widget.instanceId.startsWith('js_')) return;
    // 从扩展详情进入时只有图源定义，旧包还需核对清单授权。
    if (_groups.isEmpty || source?.preferences.any((p) => p.type == MangaPluginPreferenceType.choice &&
        !_groups.any((group) => group.prefId == p.id)) == true) {
      if (source != null && !source.preferences.any((p) => !p.sensitive && p.type == MangaPluginPreferenceType.choice)) return;
      _findingRoutes = _findRoutes();
    }
    if (widget.service.workspace case EndpointRouteProvider provider) {
      _selections = provider.endpointRoutes?.selections.listen(_selected);
    }
    _lifecycle = AppLifecycleListener(onStateChange: (state) {
      if (state != AppLifecycleState.resumed) _cancelFailover();
      if (state == AppLifecycleState.resumed) _resumeRoutes();
    });
  }

  Future<void> _findRoutes() async {
    try {
      final routes = await widget.service.workspace.sourceRoutes(widget.instanceId);
      if (mounted && routes.groups.isNotEmpty) {
        setState(() {
          _groups = routes.groups;
          _hasRoutes = true;
        });
      }
    } catch (error, stack) {
      campusLog('[Manga] action=sourceRoutes errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) != true || !TickerMode.valuesOf(context).enabled) {
      _cancelFailover();
    } else if (_pendingReload || _pendingCovers) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _resumeRoutes());
    }
  }

  @override
  void dispose() {
    unawaited(_selections?.cancel());
    widget.service.removeListener(_relayChanged);
    widget.service.lockChanges.removeListener(_cancelFailover);
    _lifecycle?.dispose();
    _cancelFailover();
    _reading?.complete();
    _search.dispose();
    super.dispose();
  }

  void _cancelFailover() {
    final stop = _failover;
    if (stop != null && !stop.isCompleted) stop.complete();
  }

  Future<void> _openRoutes() async {
    if (syncing || _probing || _inRoutes || ModalRoute.isCurrentOf(context) != true || !mangaRouteForeground(widget.service)) return;
    _cancelFailover();
    FocusScope.of(context).unfocus();
    _inRoutes = true;
    try {
      await showMangaRouteSheet(
        context, widget.service, widget.instanceId, widget.title,
        source: widget.source, server: widget.server, display: widget.runtime.displayOrientation,
        onEdit: widget.server != null || widget.source == null && !widget.instanceId.startsWith('js_') ? _editServer : null,
        onVerify: widget.service.challengeBridge == null ? null : () => _retry(verify: true),
        onRouteChanged: _routeChanged, onGroupChanged: _routeChanged, onSwitchReport: _rememberSwitch,
      );
    } finally {
      _inRoutes = false;
    }
  }

  Future<void> _editServer() async {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    final access = MangaInteraction(() => widget.service, widget.instanceId);
    try {
      final config = await access.service.workspace.editRemoteServer(access.instanceId);
      if (config == null || !mounted || !access.current(context)) return;
      MangaRemoteServerSummary? reset;
      final restore = access.service.restoreRevision;
      try {
        final changed = await pushMangaPrivate<bool>(context, widget.runtime.displayOrientation,
            MangaServerEditor(service: access.service, runtime: widget.runtime, existing: config,
                onAuthorizationChanged: (server) => reset = server));
        if (reset == null && changed == true && mounted && access.current(context)) _browse();
      } finally {
        final server = reset;
        if (server != null && mounted && identical(widget.service, access.service) && restore == access.service.restoreRevision &&
            server.instanceId == widget.instanceId && ModalRoute.isCurrentOf(context) == true) {
          resetDirectory(server);
        }
      }
    } catch (error, stack) {
      if (mounted && access.current(context)) showMangaError(context, error, stack, message: '无法编辑图源');
    }
  }

  @override
  void resetDirectory(MangaRemoteServerSummary server) {
    // OPDS 游标只属于原连接器。逐层退到本实例根页，不能把旧查询转给新账号。
    if (widget.directory != null) {
      Navigator.pop(context, server);
      return;
    }
    clearCatalogChanges(server.instanceId);
    _search.clear();
    _query = '';
    _filter = const MangaCatalogFilter();
    _browse();
  }

  void _relayChanged() {
    if (_relayRevision == widget.service.coverRelayRevision) return;
    setState(() {
      _relayRevision = widget.service.coverRelayRevision;
      _failedCovers.clear();
    });
  }

  void _rememberSwitch(MangaSourceRouteProbeReport? report) {
    if (mounted) setState(() => _switched = report);
  }

  void _selected(EndpointSelectionEvent event) {
    if (!mounted || event.scope != EndpointScope.mangaSource || event.serviceId != widget.instanceId) return;
    final group = _groups.where((g) => g.prefId == event.groupId).firstOrNull;
    final revision = event.selectionRevision;
    if (group == null) return;
    if (event.origin != EndpointSelectionOrigin.autoSwitched) _switched = null;
    // 恢复自动仍会通知选择模式的变化，实际候选没变时不重读。
    if (event.previousCandidateId == event.candidateId) return;
    if (group.isCover) {
      if (revision <= _coverSelection) return;
      _coverSelection = revision;
      _routeChanged(MangaPluginRouteKind.image);
      return;
    }
    if (group.kind == MangaPluginRouteKind.reader || group.kind == MangaPluginRouteKind.image || revision <= _siteRevision) return;
    final automatic = event.origin == EndpointSelectionOrigin.autoSwitched;
    if (automatic && _proof?.group != null && event.groupId != _proof!.group) return;
    _siteRevision = revision;
    // 故障重读由原请求独占，通知可能先于探测结果返回。
    if (automatic && _probing) return;
    _reloadSelection(automatic: automatic);
  }

  void _routeChanged([MangaPluginRouteKind kind = MangaPluginRouteKind.site]) {
    if (!mounted) return;
    if (kind == MangaPluginRouteKind.reader) return;
    if (kind != MangaPluginRouteKind.image) {
      _reloadSelection(automatic: _switched != null);
      return;
    }
    if (!_canRefresh) {
      _pendingCovers = true;
      return;
    }
    _pendingCovers = false;
    setState(() {
      _coverRevision++;
      _failedCovers.clear();
    });
  }

  bool get _canRefresh => mangaRouteForeground(widget.service) && !widget.service.applyingPrivacy &&
      (_inRoutes || ModalRoute.isCurrentOf(context) == true && TickerMode.valuesOf(context).enabled);

  void _reloadSelection({required bool automatic}) {
    if (_selections == null) widget.onRouteChanged?.call();
    // 旧调用尚未结束时连是否发过 POST 都未知。只合并选线通知，等本次调用交回凭证。
    if (_reading != null) {
      _pendingReload = true;
      _cancelFailover();
      return;
    }
    // 读取已完成、FutureBuilder 尚未绘制时也以最近一次真实请求为准。
    if (_proof?.post != false || automatic && _proof?.safe != true) {
      _pendingReload = false;
      setState(() => _staleRoute = true);
      return;
    }
    if (!_canRefresh) {
      _pendingReload = true;
      return;
    }
    _pendingReload = false;
    setState(() {
      _page = _load(allowFailover: false, readOnlyReplay: true)..ignore();
    });
  }

  void _resumeRoutes() {
    if (!mounted || !_canRefresh) return;
    if (_pendingCovers) _routeChanged(MangaPluginRouteKind.image);
    if (_pendingReload && _reading == null) _reloadSelection(automatic: false);
  }

  late bool _grid = _local;
  bool get _local => widget.instanceId == 'local';

  late Map<String, String> _sourceFilters = widget.initialFilters;
  late List<MangaPluginFilterDef> _definitions = widget.initialDefinitions;
  bool get _pageFiltered => _filter.status != null || _filter.sort.isNotEmpty || _filter.tags.isNotEmpty;
  bool get _filtered => _pageFiltered || _sourceFilters.isNotEmpty;

  List<MangaRemoteMangaItem> _visible(MangaRemoteCatalogPage page) {
    if (!_pageFiltered || _local) return page.items;
    final terms = _filter.tags.map(normalizeMangaSearchText).toList();
    final items = page.items.where((item) {
      if (_filter.status != null && item.status != _filter.status) return false;
      if (terms.isEmpty) return true;
      final index = mangaSearchIndexText([item.title, ...item.tags]);
      return terms.every(index.contains);
    }).toList();
    if (_filter.sort == 'title') {
      items.sort((a, b) {
        final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
        return byTitle != 0 ? byTitle : a.id.compareTo(b.id);
      });
    }
    return items;
  }

  Future<void> _openFilter(MangaRemoteCatalogPage? page) async {
    if (syncing) return;
    final lock = widget.service.lockRevision;
    bool current() => mounted && widget.service.lockRevision == lock && mangaRouteForeground(widget.service) &&
        ModalRoute.isCurrentOf(context) == true;
    FocusScope.of(context).unfocus();
    final source = widget.source;
    final filters = widget.dynamicFilters || source?.capabilities.contains(MangaPluginCapability.filters) == true
        ? await loadFilters(widget.instanceId)
        : source?.filters ?? widget.initialDefinitions;
    if (!mounted || filters == null || !current()) return;
    final fields = mangaFilterFields(filters);
    final selected = <String, String>{
      for (final field in filters)
        if (_sourceFilters[field.id] case final value? when field.accepts(value)) field.id: value,
    };
    // 状态由图源声明时直接下推原始值，未声明才按本页元数据筛。
    final pageStatus = !filters.any((f) => f.id == 'status' || f.id == 'state');
    final showStatus = _local ||
        pageStatus && (_filter.status != null || page?.items.any((item) => item.status != null) == true);
    var status = showStatus ? _filter.status : null;
    var sort = _filter.sort;
    var tags = _filter.tags.join('、');
    String? tagError;
    final result = await showCampusSheet<(MangaCatalogFilter, Map<String, String>)>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (sheet, update) {
          final gap = SizedBox(height: campusFieldGap(sheet));
          void apply() {
            const maxTags = MangaCatalogFilter.maxTags;
            const maxCharacters = MangaCatalogFilter.maxTagCharacters;
            if (tags.length > maxCharacters) {
              update(() => tagError = '标签最多 $maxCharacters 个字符');
              return;
            }
            final terms = tags.split(RegExp(r'[,，、]')).map((s) => s.trim()).where((s) => s.isNotEmpty).toSet();
            if (terms.length > maxTags) {
              update(() => tagError = '最多 $maxTags 个标签');
              return;
            }
            if (filters.any((f) => selected.containsKey(f.id) && !f.accepts(selected[f.id]!))) {
              showCampusToast(sheet, '请检查填写的内容');
              return;
            }
            Navigator.pop(sheet, (MangaCatalogFilter(status: status, sort: sort, tags: terms), selected));
          }

          return MangaSheet(
            title: '筛选',
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (fields.isNotEmpty) ...[
                    Text('图源筛选', style: Theme.of(sheet).textTheme.titleMedium),
                    const Text('重新向图源查询'),
                    for (final field in fields)
                      mangaSourceInput(sheet, field, selected, update,
                          filters: true, incognito: widget.service.confirmedIncognito),
                    const SizedBox(height: CampusGap.large),
                  ],
                  if (!_local) ...[
                    Text('本页筛选', style: Theme.of(sheet).textTheme.titleMedium),
                    const Text('只筛当前这一页'),
                  ],
                  if (showStatus) ...[
                    gap,
                    CampusMenuField<int>(
                      label: '状态',
                      value: status?.index ?? -1,
                      items: [
                        const CampusMenuItem(value: -1, label: '全部状态'),
                        for (final value in MangaStatus.values)
                          CampusMenuItem(value: value.index, label: mangaStatusLabel(value)),
                      ],
                      onChanged: (value) => update(() => status = value == -1 ? null : MangaStatus.values[value]),
                    ),
                  ],
                  gap,
                  CampusMenuField<String>(
                    label: '排序',
                    value: sort,
                    items: [
                      const CampusMenuItem(value: '', label: '默认排序'),
                      if (_local) const CampusMenuItem(value: 'latest', label: '最近更新'),
                      if (!_local) const CampusMenuItem(value: 'title', label: '标题'),
                    ],
                    onChanged: (value) => update(() => sort = value),
                  ),
                  gap,
                  TextFormField(
                    initialValue: tags,
                    enableIMEPersonalizedLearning: !widget.service.confirmedIncognito,
                    onChanged: (value) {
                      tags = value;
                      if (tagError != null) update(() => tagError = null);
                    },
                    onFieldSubmitted: (_) => apply(),
                    decoration: InputDecoration(
                      labelText: '标签关键词',
                      errorText: tagError,
                      hintText: _local ? '多个标签用逗号分隔' : '匹配本页书名或标签，用逗号分隔',
                    ),
                  ),
                  const SizedBox(height: CampusGap.large),
                  Wrap(
                    spacing: CampusGap.small,
                    runSpacing: CampusGap.small,
                    alignment: WrapAlignment.end,
                    children: [
                      mangaAction('重置', CampusIcons.restore, () {
                        Navigator.pop(sheet, const (MangaCatalogFilter(), <String, String>{}));
                      }),
                      mangaAction('应用筛选', CampusIcons.check, apply, primary: true),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (!current() || result == null) return;
    _definitions = filters;
    _applyFilters(result.$1, result.$2);
  }

  void _applyFilters(MangaCatalogFilter filter, Map<String, String> values) {
    final sourceChanged = !mapEquals(values, _sourceFilters);
    if (!sourceChanged && filter.status == _filter.status && filter.sort == _filter.sort && setEquals(filter.tags, _filter.tags)) return;
    final reload = _local || sourceChanged;
    setState(() {
      _filter = filter;
      _sourceFilters = values;
    });
    if (reload) _browse();
  }

  void _resetFilters() => _applyFilters(const MangaCatalogFilter(), const {});

  Widget _activeFilters(bool enabled) {
    final prefix = _local ? '' : '本页 · ';
    Widget chip(String text, MangaCatalogFilter filter, [Map<String, String>? values]) => FilledButton.tonalIcon(
      iconAlignment: IconAlignment.end, icon: const CampusIcon(CampusIcons.close, size: 16),
      label: Text(text), onPressed: enabled ? () => _applyFilters(filter, values ?? _sourceFilters) : null,
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(spacing: CampusGap.small, children: [
        for (final field in _definitions)
          if (_sourceFilters[field.id] case final value?)
            chip('图源 · ${switch (value) {'true' => '${field.label}开', 'false' => '${field.label}关', _ => field.labelOf(value)}}',
                _filter, {..._sourceFilters}..remove(field.id)),
        if (_filter.status case final status?) chip('$prefix${mangaStatusLabel(status)}', _filter.copyWith(status: null)),
        if (_filter.sort.isNotEmpty)
          chip('$prefix${_filter.sort == 'latest' ? '最近更新' : '标题排序'}', _filter.copyWith(sort: '')),
        for (final tag in _filter.tags) chip('$prefix$tag', _filter.copyWith(tags: {..._filter.tags}..remove(tag))),
        mangaAction('全部清除', CampusIcons.restore, enabled ? _resetFilters : null),
      ]),
    );
  }

  Widget _header(bool enabled) => Padding(
    padding: const EdgeInsets.only(bottom: CampusGap.medium),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_hasLatest && _query.isEmpty) ...[
          CampusSegmented<bool>(
            values: const [false, true],
            selected: _latest,
            label: (latest) => latest ? '最新' : '热门',
            onSelected: !enabled ? null : (value) {
              if (value == _latest) return;
              _latest = value;
              _filter = _filter.copyWith(sort: '');
              _browse();
            },
          ),
          const SizedBox(height: CampusGap.small),
        ],
        catalogSearch(_search, enabled ? () => _browse(submit: true) : null, enabled: enabled),
        if (_filtered) _activeFilters(enabled),
      ],
    ),
  );

  Future<bool> _tryFailover(Completer<void> stop, MangaRemoteException failure) async {
    bool active() => mounted && !stop.isCompleted && _failover == stop &&
        mangaRouteForeground(widget.service) &&
        widget.runtime.network?.allows(NetworkService.mangaBrowse) != false &&
        ModalRoute.isCurrentOf(context) == true && TickerMode.valuesOf(context).enabled;
    try {
      if (!active()) return false;
      await _findingRoutes;
      if (!_hasRoutes || !active()) return false;
      final service = widget.service;
      if (!(await service.workspace.moduleSettings()).autoSwitchFastestRoute || !active()) return false;
      setState(() => _probing = true);
      final report = await service.workspace.tryAutoFailoverRoute(widget.instanceId, failure: failure, cancel: stop.future);
      if (report == null || !report.autoSwitched || !mounted || !active()) return false;
      _siteRevision = math.max(_siteRevision, report.selectionRevision ?? -1);
      _switched = report;
      if (_selections == null) widget.onRouteChanged?.call();
      showMangaRouteSwitchToast(context, service, report, onGroupChanged: _routeChanged, onSwitchReport: _rememberSwitch);
      return true;
    } catch (error, stack) {
      // 探测没有切换线路时仍向用户展示最初的目录错误。
      if (!stop.isCompleted) campusLog('[Manga] action=failover errorType=${error.runtimeType}\n$stack');
      return false;
    } finally {
      if (mounted && _failover == stop && _probing) setState(() => _probing = false);
    }
  }

  Future<MangaRemoteCatalogPage> _load({
    bool verify = false, bool allowFailover = true, bool readOnlyReplay = false,
  }) async {
    _pendingReload = false;
    _requestSiteRevision = _siteRevision;
    _proof = null;
    _cancelFailover();
    _reading?.complete();
    final reading = _reading = Completer<void>();
    final stop = _failover = allowFailover && _lifecycle != null ? Completer<void>() : null;
    _probing = false;
    final service = widget.service;
    final id = widget.instanceId;
    Future<MangaRemoteCatalogPage> read() => service.workspace.browseSource(
      id,
      query: _query,
      filters: {
        if (_local) ...{
          if (_filter.status case final status?) 'status': status.name,
          if (_filter.tags.isNotEmpty) 'tags': _filter.tags.join(','),
        } else ..._sourceFilters,
      },
      cursor: _cursor,
      latest: _local ? _filter.sort == 'latest' : _latest && _query.isEmpty,
      readOnlyReplay: readOnlyReplay,
      cancel: reading.future,
    );
    try {
      MangaRemoteCatalogPage page;
      if (widget.server?.kind == MangaRemoteKind.opds && !mangaRouteForeground(service) &&
          (!await directoryAccess() || !mounted || reading.isCompleted)) {
        throw const MangaRemoteException('操作已取消', code: MangaErrorCode.cancelled);
      }
      try {
        page = verify
            ? await mangaManualRead(
                context,
                MangaInteraction(() => widget.service, id, matches: () => widget.instanceId == id && !reading.isCompleted),
                widget.runtime.displayOrientation, read,
              )
            : await read();
      } on MangaRemoteException catch (error) {
        if (stop == null || !error.canFailoverRoute || !await _tryFailover(stop, error) || stop.isCompleted) rethrow;
        // 只重放这次浏览。切回或手动换线的回调也禁止再次故障转移。
        readOnlyReplay = true;
        _requestSiteRevision = _siteRevision;
        page = await read();
      }
      if (!reading.isCompleted) {
        _proof = (post: page.hasPost, safe: page.replayEligible, group: page.provenance?.uniqueRouteGroup);
        _staleRoute = _pendingReload && !page.replayEligible;
        if (!_pendingReload) service.setNeedsVerification(id, false);
      }
      return page;
    } catch (error, stack) {
      if (!reading.isCompleted && error is MangaRemoteException) {
        _proof = (post: error.hasPost, safe: error.replayEligible, group: error.provenance?.uniqueRouteGroup);
        _staleRoute = readOnlyReplay && error.hasPost;
        if (!_pendingReload && error.code == MangaErrorCode.challengeRequired) service.setNeedsVerification(id, true);
      }
      campusLog('[Manga] action=browse errorType=${error.runtimeType}\n$stack');
      rethrow;
    } finally {
      if (_reading == reading) {
        _reading = null;
        _failover = null;
        if (_pendingReload && mounted && !reading.isCompleted) {
          // 只重读最新一次选择。待确认的旧请求即使成功，也不能替换已显示的目录。
          _pendingReload = _proof?.safe == true;
          _staleRoute = !_pendingReload;
          _resumeRoutes();
        }
      }
    }
  }

  void _browse({String? next, bool previous = false, bool submit = false}) {
    FocusScope.of(context).unfocus();
    setState(() {
      // 翻页、切榜和更改查询要撤下旧结果。原词刷新、换线或导入后回读同一页则保留滚动位置。
      final keyword = submit ? _search.text.trim() : _query;
      if (!submit || _back.isNotEmpty || keyword != _query) {
        _browseRevision++;
        _displayed = null;
        _failure = null;
        _staleRoute = false;
        _prompted = false;
        _switched = null;
        clearCatalogChanges();
      }
      if (previous) {
        _cursor = _back.removeLast();
      } else if (next != null) {
        // 仅留少量回退游标，当前页之外不保留目录条目和远端链接。
        if (_back.length >= 64) _back.removeAt(1);
        _back.add(_cursor);
        _cursor = next;
      } else {
        _back.clear();
        _cursor = widget.directory?.navigationCursor;
        // 翻页、换榜和筛选沿用已提交的查询，只有主动搜索才读取并整理草稿。
        if (submit) {
          _query = keyword;
          _search.text = _query;
        }
      }
      _page = _load()..ignore();
    });
  }

  Future<void> _import() async {
    final service = widget.service;
    // 写入完成时与书架同步刷新，让本地目录在确认面板退场期间加载新书。
    void refreshLocal() {
      if (!mounted || !_local) return;
      setState(() {
        _page = _load()..ignore();
      });
    }
    service.addListener(refreshLocal);
    try {
      await importLocalManga(context, service, serviceOf: () => widget.service);
    } finally {
      service.removeListener(refreshLocal);
    }
  }

  Widget _tiles(List<MangaRemoteMangaItem> items) {
    final displayed = _displayed?.request;
    bool isCurrent() => !_pendingReload && !_staleRoute && identical(displayed, _page);
    final expected = _displayed!.page.items.where((item) => item.cover != null && item.coverPath == null).length;
    Widget tile(BuildContext context, int index) => catalogTile(
      widget.instanceId, items[index], grid: _grid, isCurrent: isCurrent, coverRevision: _coverRevision,
      onRelayCandidateChanged: (failed) {
        if (_local || !isCurrent()) return;
        if (!failed) {
          _failedCovers.remove(items[index]);
        } else if (_failedCovers.add(items[index]) && _failedCovers.length == expected && !_prompted) {
          unawaited(_offerRelay(expected));
        }
      },
    );
    if (!_grid) return SliverList.builder(itemCount: items.length, itemBuilder: tile);
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        const gap = CampusGap.small;
        final width = _LibraryBadge.gridWidth(context);
        final columns = ((constraints.crossAxisExtent + gap) / (width + gap)).floor().clamp(1, 3);
        return SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            childAspectRatio: 2 / 3,
            crossAxisSpacing: gap,
            mainAxisSpacing: gap,
          ),
          itemCount: items.length,
          itemBuilder: tile,
        );
      },
    );
  }

  // [人工决策-2026-12-30 16:10:46] 同页原生封面全失败才提示一次，未开启时不向中继发请求。
  Future<void> _offerRelay(int expected) async {
    final page = _page;
    final service = widget.service;
    final lock = service.lockRevision, revision = _coverRevision, relay = _relayRevision;
    final extension = service.extensionRevision;
    bool current() => mounted && page == _page && _failedCovers.length == expected &&
        revision == _coverRevision && relay == _relayRevision && extension == service.extensionRevision &&
        lock == service.lockRevision && mangaRouteForeground(service) && ModalRoute.isCurrentOf(context) == true &&
        !service.confirmedIncognito && !service.applyingPrivacy &&
        widget.runtime.network?.allows(NetworkService.mangaBrowse) != false &&
        widget.runtime.network?.allows(NetworkService.mangaRemote) != false;
    if (!current()) return;
    try {
      if ((await service.workspace.moduleSettings()).coverRelayEnabled ||
          (await service.workspace.preferences()).downloadedOnly || !mounted || !current() || _prompted) {
        return;
      }
      _prompted = true;
      showCampusToast(context, '封面图床连不上', action: '开启中继', onAction: () {
        if (current()) unawaited(toggleMangaCoverRelay(context, service, true, prompt: true));
      });
    } catch (error, stack) {
      campusLog('[Manga] action=coverPrompt errorType=${error.runtimeType}\n$stack');
    }
  }

  void _retry({bool verify = false, bool allowFailover = true}) {
    if (!mounted || _reading != null || !mangaRouteForeground(widget.service) || ModalRoute.isCurrentOf(context) != true) return;
    setState(() {
      _page = _load(verify: verify, allowFailover: !verify && allowFailover)..ignore();
    });
  }

  void _stopRetry() {
    _cancelFailover();
    _pendingReload = false;
    _reading?.complete();
    _reading = null;
    _failover = null;
    setState(() {
      _probing = false;
      _page = Future<MangaRemoteCatalogPage>.error(_failure ?? const MangaRemoteException('操作已取消',
          code: MangaErrorCode.cancelled))..ignore();
    });
  }

  Future<void> _revert() async {
    final report = _switched;
    if (report == null || !mangaRouteForeground(widget.service) || ModalRoute.isCurrentOf(context) != true) return;
    _rememberSwitch(null);
    await revertMangaRoutes(context, widget.service, report, onGroupChanged: _routeChanged);
  }

  VoidCallback? _verify(Object? error) {
    bool sameRoute() => !_staleRoute && !_pendingReload && _requestSiteRevision == _siteRevision;
    if (!sameRoute() || error is! MangaRemoteException || widget.service.challengeBridge == null) return null;
    final request = error.challenge;
    if (request == null) return null;
    final current = _page;
    final access = MangaInteraction(() => widget.service, widget.instanceId, matches: () => current == _page && sameRoute());
    return () async {
      final done = await confirmMangaInteraction(context, access, widget.runtime.displayOrientation, request);
      if (done && mounted && access.current(context)) request.retry(() => _retry(allowFailover: false));
    };
  }

  String _errorText(Object? error) => _staleRoute ? '线路已更改，请手动刷新' : mangaRemoteError(error, '无法读取目录');

  Widget _footer(AsyncSnapshot<MangaRemoteCatalogPage> snapshot, bool enabled, bool empty) {
    return Column(
      children: [
        if (_verify(snapshot.error) case final verify?) mangaAction('进行验证', CampusIcons.web, enabled ? verify : null),
        if (snapshot.hasError && _local)
          CampusLoadError(message: mangaRemoteError(snapshot.error, '无法读取目录'), onRetry: _retry)
        else if (snapshot.hasError || _staleRoute && _displayed == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: CampusGap.medium),
            child: Text(
              _errorText(snapshot.error),
              textAlign: TextAlign.center,
              style: TextStyle(color: CampusPalette.of(context).danger),
            ),
          )
        else if (empty)
          Text(!_local && _pageFiltered && _sourceFilters.isEmpty && snapshot.data?.nextCursor != null
              ? '本页没有符合的漫画' : _filtered ? '未找到符合条件的漫画' : '暂无漫画'),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            if (!_local && (snapshot.hasError || _staleRoute && _displayed == null)) ...[
              mangaAction('重试', CampusIcons.sync, enabled ? _retry : null),
              mangaAction('线路与测速', CampusIcons.speed, enabled ? _openRoutes : null),
            ],
            if (!snapshot.hasError && empty && _filtered)
              mangaAction('清除筛选', CampusIcons.restore, enabled ? _resetFilters : null),
            if (!snapshot.hasError && empty && _query.isNotEmpty)
              mangaAction(_local ? '清除搜索' : '返回热门', CampusIcons.restore, !enabled ? null : () {
                _search.clear();
                _latest = false;
                _browse(submit: true);
              }),
            if (_back.isNotEmpty)
              OutlinedButton.icon(
                onPressed: enabled ? () => _browse(previous: true) : null,
                icon: const CampusIcon(CampusIcons.previous),
                label: const Text('上一页'),
              ),
            if (snapshot.data?.nextCursor case final next? when next != _cursor)
              OutlinedButton.icon(
                onPressed: enabled ? () => _browse(next: next) : null,
                icon: const CampusIcon(CampusIcons.next),
                label: const Text('下一页'),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<MangaRemoteCatalogPage>(
    key: ValueKey(_browseRevision),
    future: _page,
    builder: (context, snapshot) {
      final busy = snapshot.connectionState != ConnectionState.done || _pendingReload;
      final enabled = !busy && !syncing;
      // 同页只保留最后一次成功上屏的目录。失败时旧行只读，重试仍能看到原来的入架和封面。
      if (!busy && !_staleRoute && _requestSiteRevision == _siteRevision &&
          snapshot.hasData && !identical(_displayed?.request, _page)) {
        clearCatalogChanges();
        _displayed = (request: _page, page: snapshot.requireData);
        _failedCovers.clear();
      }
      final page = _displayed?.page;
      if (!busy) _failure = snapshot.error;
      final failed = _failure != null || _staleRoute;
      // 原地回读时整个目录都不可点，保留滚动位置，把停止测速留在顶栏。
      final stopInBar = _probing && page != null;
      final items = page == null ? const <MangaRemoteMangaItem>[] : _visible(page);
      return Scaffold(
        appBar: AppBar(
          title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          leading: IconButton(
            tooltip: '返回',
            onPressed: () => Navigator.pop(context),
            icon: const CampusIcon(CampusIcons.back),
          ),
          actions: [
            CampusGlassCircleButton(
              label: _grid ? '切换列表' : '切换网格',
              size: 44,
              onPressed: busy ? null : () => setState(() => _grid = !_grid),
              icon: CampusIcon(_grid ? CampusIcons.dailySchedule : CampusIcons.services),
            ),
            const SizedBox(width: CampusGap.small),
            CampusGlassCircleButton(
              label: '筛选',
              size: 44,
              active: _filtered,
              busy: loadingFilters,
              onPressed: enabled ? () => _openFilter(page) : null,
              icon: const CampusIcon(CampusIcons.filter),
            ),
            const SizedBox(width: CampusGap.small),
            if (!_local) ...[
              CampusGlassCircleButton(
                label: stopInBar ? '停止测速' : '线路与测速',
                size: 44,
                busy: _probing,
                onPressed: stopInBar ? _cancelFailover : enabled ? _openRoutes : null,
                icon: CampusIcon(stopInBar ? CampusIcons.stop : CampusIcons.speed),
              ),
              const SizedBox(width: CampusGap.small),
            ],
            if (_local) ...[
              CampusGlassCircleButton(
                label: '导入',
                size: 44,
                onPressed: enabled ? _import : null,
                icon: const CampusIcon(CampusIcons.installFile),
              ),
              const SizedBox(width: CampusGap.small),
            ],
          ],
        ),
        body: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Stack(children: [
                CampusScrollFade(
                  child: CampusReloadGuard(
                    loading: busy && page != null,
                    child: CustomScrollView(
                      slivers: [
                        SliverPadding(
                          padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                          sliver: SliverMainAxisGroup(
                            slivers: [
                              SliverToBoxAdapter(child: _header(enabled)),
                              if (items.isNotEmpty) _tiles(items),
                              if (busy && page == null)
                                SliverToBoxAdapter(
                                  child: _probing
                                      ? Center(child: mangaAction('停止测速', CampusIcons.stop, _cancelFailover, busy: true))
                                      : const CampusLoading(label: '正在读取目录', network: true, remote: '图源'),
                                )
                              else
                                SliverToBoxAdapter(child: _footer(
                                  page == null ? snapshot : AsyncSnapshot.withData(ConnectionState.done, page),
                                  enabled && (page == null || !failed), items.isEmpty,
                                )),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: CampusGap.large, right: CampusGap.large, top: CampusGap.small,
                  child: IgnorePointer(
                    ignoring: !failed,
                    child: AnimatedSwitcher(
                      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
                      child: !failed || page == null ? null : MangaRefreshBanner(
                        reason: _errorText(_failure),
                        busy: busy,
                        onRetry: busy ? _stopRetry : _retry,
                        onRoutes: _hasRoutes ? _openRoutes : null,
                        onRevert: _switched == null ? null : _revert,
                        onVerify: _verify(_failure),
                      ),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
      );
    },
  );
}
