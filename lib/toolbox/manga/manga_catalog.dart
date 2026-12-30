import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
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
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

Future<void> openMangaCatalog(
  BuildContext context,
  MangaService service,
  ToolboxRuntime runtime,
  String instanceId,
  String title, {
  MangaPluginSourceDef? source,
  bool? hasRoutes,
  VoidCallback? onRouteChanged,
  bool latest = false,
  bool verify = false,
  bool remember = true,
}) async {
  final page = Navigator.push(
    context,
    CampusPageRoute<void>(
      builder: (_) => _Catalog(
        service: service, runtime: runtime, instanceId: instanceId, title: title,
        source: source, hasRoutes: hasRoutes, onRouteChanged: onRouteChanged, latest: latest, verify: verify,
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
  final agreed = await showCampusConfirm(
    context,
    title: '清除验证会话？',
    message: '清除后，访问这个图源时可能需要重新验证。',
    action: '清除',
    destructive: true,
  );
  if (!agreed || !context.mounted) return;
  try {
    await service.workspace.clearSourceSession(instanceId);
    service.refresh();
    if (context.mounted) showCampusToast(context, '验证会话已清除');
  } catch (error, stack) {
    if (context.mounted) showMangaError(context, error, stack, message: '验证会话清除失败');
  }
}

/// 自托管目录、扩展与全局搜源共享下钻、入架与详情。
abstract class MangaCatalogView extends StatefulWidget {
  const MangaCatalogView({super.key, required this.service, required this.runtime, this.depth = 0});

  final MangaService service;
  final ToolboxRuntime runtime;
  final int depth;
}

enum _Open { details, add }

abstract class MangaCatalogState<T extends MangaCatalogView> extends State<T> {
  (MangaRemoteMangaItem, _Open)? _syncing;
  Completer<void>? _filterRequest;
  bool get loadingFilters => _filterRequest != null;
  bool get syncing => _syncing != null || loadingFilters;

  @override
  void dispose() {
    _filterRequest?.complete();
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

  Future<void> _sync(String instanceId, MangaRemoteMangaItem item, _Open action) async {
    if (syncing) return;
    FocusScope.of(context).unfocus();
    setState(() => _syncing = (item, action));
    try {
      final service = widget.service;
      final workspace = service.workspace;
      final direct = action == _Open.add && (await workspace.moduleSettings()).defaultCategoryId == 0;
      if (!mounted || !identical(widget.service, service) || ModalRoute.of(context)?.isCurrent != true) return;
      final id = await mangaManualRead(
        context, MangaInteraction(() => widget.service, instanceId), widget.runtime.displayOrientation,
        () => service.syncSourceManga(instanceId, item, favorite: direct),
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      widget.service.setNeedsVerification(instanceId, false);
      final key = (instanceId, item.id);
      if (action == _Open.add) {
        if (direct) {
          final previous = _addedIds[key];
          _addedIds[key] = (favorite: true, cover: previous == null ? item.coverPath : previous.cover);
          showCampusToast(context, '已加入书架');
        } else {
          final book = await workspace.manga(id);
          if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
          if (book == null) {
            showCampusToast(context, '找不到这本漫画');
          } else if (await addMangaToLibrary(context, widget.service, book)) {
            _addedIds[key] = (favorite: true, cover: book.coverPath);
          }
        }
        return;
      }
      await Navigator.push(
        context,
        CampusPageRoute<void>(
          builder: (_) => MangaDetailPage(service: widget.service, runtime: widget.runtime, mangaId: id),
        ),
      );
      if (!mounted) return;
      final book = await workspace.manga(id);
      if (book != null) _addedIds[key] = (favorite: book.favorite, cover: book.coverPath);
    } catch (error, stack) {
      if (mounted && error is MangaRemoteException && error.code == MangaErrorCode.challengeRequired) {
        widget.service.setNeedsVerification(instanceId, true);
      }
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '无法同步章节'));
    } finally {
      if (mounted) setState(() => _syncing = null);
    }
  }

  Future<void> _openDirectory(String instanceId, MangaRemoteMangaItem item) async {
    if (widget.depth >= 16) {
      showCampusToast(context, '目录层级过深');
      return;
    }
    await Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => _Catalog(
          service: widget.service,
          runtime: widget.runtime,
          instanceId: instanceId,
          title: item.title,
          directory: item,
          depth: widget.depth + 1,
        ),
      ),
    );
  }

  Widget catalogSearch(TextEditingController controller, VoidCallback? search, {VoidCallback? cancel, bool enabled = true}) {
    const hint = '搜索漫画';
    const searchLabel = '搜索';
    const cancelLabel = '取消';
    const padding = EdgeInsets.symmetric(horizontal: CampusGap.large);
    final field = CampusSearchField(
      controller: controller,
      hint: hint,
      enabled: enabled && !syncing,
      onSubmitted: (_) => search?.call(),
    );
    final action = Tooltip(
      message: cancel == null ? searchLabel : '取消搜索',
      child: FilledButton.tonal(
        style: FilledButton.styleFrom(padding: padding),
        onPressed: cancel ?? search,
        child: Text(cancel == null ? searchLabel : cancelLabel),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final theme = Theme.of(context);
        // CampusSearchField 前缀连间距占 48，空框末端还要计入 Material 3 描边的 gapPadding。
        final hintStyle = theme.textTheme.bodyLarge!.merge(theme.inputDecorationTheme.hintStyle);
        final fieldWidth = campusTextWidth(context, hint, style: hintStyle) +
            kMinInteractiveDimension + CampusGap.large + const OutlineInputBorder().gapPadding;
        // 按钮内的 Material 自设文字样式，不继承外层字距。切换为取消时保持原排布。
        final buttonStyle = FilledButtonTheme.of(context).style?.textStyle?.resolve(const {})?.copyWith(inherit: false) ??
            theme.textTheme.labelLarge;
        final buttonWidth = math.max(
          campusTextWidth(context, searchLabel, style: buttonStyle),
          campusTextWidth(context, cancelLabel, style: buttonStyle),
        ) + padding.horizontal;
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
      unawaited(directory ? _openDirectory(instanceId, item) : _sync(instanceId, item, action));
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
      builder: (path, preview) => grid
          ? MangaCoverTile(
              path: path,
              preview: preview,
              title: item.title,
              plainPlaceholder: directory,
              semanticLabel: [if (directory) '目录', item.title, if (inLibrary) _LibraryBadge.label].join('，'),
              onTap: open,
            )
          : directory && path == null && preview == null
          ? DecoratedBox(
              decoration: BoxDecoration(color: palette.surfaceSelected, borderRadius: BorderRadius.circular(CampusGap.small)),
              child: Center(child: CampusIcon(CampusIcons.folder, color: palette.onSurfaceVariant)),
            )
          : MangaCoverTile(path: path, preview: preview, thumbnail: true, fallbackTitle: item.title),
    );
    if (grid) {
      return Stack(
        key: ObjectKey(item),
        fit: StackFit.expand,
        children: [
          cover,
          if (directory)
            IgnorePointer(child: Center(child: CampusIcon(CampusIcons.folder, color: palette.accentText, size: 32))),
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
          SizedBox(width: 44, height: 66, child: cover),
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

class _Catalog extends MangaCatalogView {
  const _Catalog({
    required super.service,
    required super.runtime,
    required this.instanceId,
    required this.title,
    this.source,
    this.hasRoutes,
    this.onRouteChanged,
    this.directory,
    this.latest = false,
    this.verify = false,
    super.depth,
  });

  final String instanceId;
  final String title;
  final MangaPluginSourceDef? source;
  final bool? hasRoutes;
  final VoidCallback? onRouteChanged;
  final MangaRemoteMangaItem? directory;
  final bool latest;
  final bool verify;

  @override
  State<_Catalog> createState() => _CatalogState();
}

class _CatalogState extends MangaCatalogState<_Catalog> {
  final _search = TextEditingController();
  final _back = <String?>[];
  late bool _latest = widget.latest;
  bool get _hasLatest => widget.latest || widget.source?.capabilities.contains(MangaPluginCapability.latest) == true;
  MangaCatalogFilter _filter = const MangaCatalogFilter();
  String _query = '';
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

  @override
  void initState() {
    super.initState();
    final source = widget.source;
    if (widget.hasRoutes == false || source == null && !widget.instanceId.startsWith('js_')) return;
    // 从扩展详情进入时只有图源定义，旧包还需核对清单授权。
    if (!_hasRoutes) {
      if (source != null && !source.preferences.any((p) => !p.sensitive && p.type == MangaPluginPreferenceType.choice)) return;
      _findingRoutes = _findRoutes();
    }
    _lifecycle = AppLifecycleListener(onStateChange: (state) {
      if (state != AppLifecycleState.resumed) _cancelFailover();
    });
  }

  Future<void> _findRoutes() async {
    try {
      final routes = await widget.service.workspace.sourceRoutes(widget.instanceId);
      if (mounted && routes.groups.isNotEmpty) setState(() => _hasRoutes = true);
    } catch (error, stack) {
      campusLog('[Manga] action=sourceRoutes errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) != true || !TickerMode.valuesOf(context).enabled) _cancelFailover();
  }

  @override
  void dispose() {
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
    if (syncing || _probing || ModalRoute.isCurrentOf(context) != true) return;
    _cancelFailover();
    FocusScope.of(context).unfocus();
    await showMangaRouteSheet(
      context, widget.service, widget.instanceId, widget.title,
      source: widget.source, display: widget.runtime.displayOrientation, onRouteChanged: _routeChanged,
    );
  }

  void _routeChanged() {
    if (!mounted) return;
    widget.onRouteChanged?.call();
    if (!mangaRouteForeground(widget.service)) return;
    setState(() {
      _page = _load(allowFailover: false)..ignore();
    });
  }

  late bool _grid = _local;
  bool get _local => widget.instanceId == 'local';

  Map<String, String> _sourceFilters = const {};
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
    FocusScope.of(context).unfocus();
    final source = widget.source;
    final filters = source?.capabilities.contains(MangaPluginCapability.filters) == true
        ? await loadFilters(widget.instanceId)
        : source?.filters ?? const <MangaPluginFilterDef>[];
    if (!mounted || filters == null || ModalRoute.isCurrentOf(context) != true) return;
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
    final result = await showCampusSheet<(MangaCatalogFilter, Map<String, String>)>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (sheet, update) {
          final gap = SizedBox(height: campusFieldGap(sheet));
          void apply() {
            const maxTags = MangaCatalogFilter.maxTags;
            const maxCharacters = MangaCatalogFilter.maxTagCharacters;
            if (tags.length > maxCharacters) {
              showCampusToast(sheet, '标签最多 $maxCharacters 个字符');
              return;
            }
            final terms = tags.split(RegExp(r'[,，、]')).map((s) => s.trim()).where((s) => s.isNotEmpty).toSet();
            if (terms.length > maxTags) {
              showCampusToast(sheet, '最多 $maxTags 个标签');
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
                  for (final field in fields)
                    mangaSourceInput(sheet, field, selected, update, filters: true),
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
                    label: fields.isEmpty ? '排序' : '本页排序',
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
                    onChanged: (value) => tags = value,
                    onFieldSubmitted: (_) => apply(),
                    decoration: InputDecoration(
                      labelText: '标签关键词',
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
    if (!mounted || result == null) return;
    final filter = result.$1;
    final sourceChanged = !mapEquals(result.$2, _sourceFilters);
    if (!sourceChanged && filter.status == _filter.status && filter.sort == _filter.sort && setEquals(filter.tags, _filter.tags)) return;
    final reload = _local || sourceChanged;
    setState(() {
      _filter = filter;
      _sourceFilters = result.$2;
    });
    if (reload) _browse();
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
      widget.onRouteChanged?.call();
      showMangaRouteSwitchToast(context, service, report, onRouteChanged: _routeChanged);
      return true;
    } catch (error, stack) {
      // 探测没有切换线路时仍向用户展示最初的目录错误。
      if (!stop.isCompleted) campusLog('[Manga] action=failover errorType=${error.runtimeType}\n$stack');
      return false;
    } finally {
      if (mounted && _failover == stop && _probing) setState(() => _probing = false);
    }
  }

  Future<MangaRemoteCatalogPage> _load({bool verify = false, bool allowFailover = true}) async {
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
      cancel: reading.future,
    );
    try {
      MangaRemoteCatalogPage page;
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
        page = await read();
      }
      if (!reading.isCompleted) service.setNeedsVerification(id, false);
      return page;
    } catch (error, stack) {
      if (!reading.isCompleted && error is MangaRemoteException && error.code == MangaErrorCode.challengeRequired) {
        service.setNeedsVerification(id, true);
      }
      campusLog('[Manga] action=browse errorType=${error.runtimeType}\n$stack');
      rethrow;
    } finally {
      if (_reading == reading) {
        _reading = null;
        _failover = null;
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
      await importLocalManga(context, service);
    } finally {
      service.removeListener(refreshLocal);
    }
  }

  Widget _tiles(List<MangaRemoteMangaItem> items) {
    final displayed = _displayed?.request;
    bool isCurrent() => identical(displayed, _page);
    Widget tile(BuildContext context, int index) =>
        catalogTile(widget.instanceId, items[index], grid: _grid, isCurrent: isCurrent);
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

  Widget _footer(AsyncSnapshot<MangaRemoteCatalogPage> snapshot, bool enabled, bool empty) {
    void retry() => setState(() {
      _page = _load()..ignore();
    });
    return Column(
      children: [
        if (snapshot.error case MangaRemoteException(challenge: final request?) when widget.service.challengeBridge != null)
          OutlinedButton.icon(
            onPressed: !enabled ? null : () async {
              final current = _page;
              final instance = widget.instanceId;
              final access = MangaInteraction(
                () => widget.service, instance, matches: () => widget.instanceId == instance && current == _page,
              );
              final done = await confirmMangaInteraction(context, access, widget.runtime.displayOrientation, request);
              if (done && mounted && access.current(context)) {
                setState(() {
                  _page = request.retry(_load)..ignore();
                });
              }
            },
            icon: const CampusIcon(CampusIcons.web),
            label: const Text('进行验证'),
          ),
        if (snapshot.hasError && !_hasRoutes)
          CampusLoadError(message: mangaRemoteError(snapshot.error, '无法读取目录'), onRetry: retry)
        else if (snapshot.hasError)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: CampusGap.medium),
            child: Text(
              mangaRemoteError(snapshot.error, '无法读取目录'),
              textAlign: TextAlign.center,
              style: TextStyle(color: CampusPalette.of(context).danger),
            ),
          )
        else if (empty)
          Text(_filtered ? '未找到符合条件的漫画' : '暂无漫画'),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            if (snapshot.hasError && _hasRoutes) ...[
              mangaAction('重试', CampusIcons.sync, enabled ? retry : null),
              mangaAction('线路与测速', CampusIcons.speed, enabled ? _openRoutes : null),
            ],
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
      final busy = snapshot.connectionState != ConnectionState.done;
      final enabled = !busy && !syncing;
      // 同页只保留最后一次成功上屏的目录。失败时旧行只读，重试仍能看到原来的入架和封面。
      if (!busy && snapshot.hasData && !identical(_displayed?.request, _page)) {
        clearCatalogChanges();
        _displayed = (request: _page, page: snapshot.requireData);
      }
      final page = _displayed?.page;
      final failed = !busy && snapshot.hasError;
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
            if (_hasRoutes) ...[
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
        body: CampusScrollFade(
          child: SafeArea(
            bottom: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: CampusReloadGuard(
                  loading: busy && page != null,
                  child: CustomScrollView(
                    slivers: [
                      SliverPadding(
                        padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                        sliver: SliverMainAxisGroup(
                          slivers: [
                            SliverToBoxAdapter(child: _header(enabled)),
                            if (failed) SliverToBoxAdapter(child: _footer(snapshot, enabled, items.isEmpty)),
                            if (items.isNotEmpty) _tiles(items),
                            if (busy && page == null)
                              SliverToBoxAdapter(
                                child: _probing
                                    ? Center(child: mangaAction('停止测速', CampusIcons.stop, _cancelFailover, busy: true))
                                    : const CampusLoading(label: '正在读取目录', network: true, remote: '图源'),
                              )
                            else if (!snapshot.hasError)
                              SliverToBoxAdapter(child: _footer(snapshot, enabled, items.isEmpty)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
