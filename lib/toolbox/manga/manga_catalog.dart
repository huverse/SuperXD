import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';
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
  bool latest = false,
  bool verify = false,
  bool remember = true,
}) async {
  final page = Navigator.push(
    context,
    CampusPageRoute<void>(
      builder: (_) => _Catalog(
        service: service, runtime: runtime, instanceId: instanceId, title: title,
        source: source, latest: latest, verify: verify,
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
    if (_syncing != null) return;
    FocusScope.of(context).unfocus();
    setState(() => _syncing = (item, action));
    try {
      final workspace = widget.service.workspace;
      final direct = action == _Open.add && (await workspace.moduleSettings()).defaultCategoryId == 0;
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final id = await mangaManualRead(
        context, widget.service.challengeBridge, widget.runtime.displayOrientation,
        () => widget.service.syncSourceManga(instanceId, item, favorite: direct),
        saveSession: workspace.saveSourceSession,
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

  Widget catalogSearch(TextEditingController controller, VoidCallback? search, {VoidCallback? cancel, bool enabled = true}) => Row(
    spacing: CampusGap.small,
    children: [
      Expanded(
        child: CampusSearchField(
          controller: controller,
          hint: '搜索漫画',
          enabled: enabled && !syncing,
          onSubmitted: (_) => search?.call(),
        ),
      ),
      Tooltip(
        message: cancel == null ? '搜索' : '取消搜索',
        child: FilledButton.tonal(
          style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: CampusGap.large)),
          onPressed: cancel ?? search,
          child: Text(cancel == null ? '搜索' : '取消'),
        ),
      ),
    ],
  );

  Widget _status({required bool grid, bool busy = false}) {
    final palette = CampusPalette.of(context);
    final color = grid ? Colors.white : palette.accentText;
    final text = Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: color,
      fontSize: grid ? 11.5 : null,
      fontWeight: grid ? FontWeight.w700 : FontWeight.w600,
      height: grid ? 1.2 : null,
    );
    return Container(
      decoration: grid
          ? BoxDecoration(color: palette.accent, borderRadius: BorderRadius.circular(6))
          : ShapeDecoration(color: palette.selectedFill, shape: const StadiumBorder()),
      padding: grid
          ? const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5)
          : const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: CampusGap.hairline,
        children: [
          if (busy)
            CampusLoader(size: grid ? 13 : 16, color: color)
          else
            CampusIcon(CampusIcons.check, size: grid ? 13 : 16, color: color),
          Flexible(child: Text('已在书架', style: text, maxLines: 1, overflow: TextOverflow.ellipsis)),
        ],
      ),
    );
  }

  Widget catalogTile(String instanceId, MangaRemoteMangaItem item, {bool grid = false, bool pauseCovers = false}) {
    final directory = item.navigationCursor != null;
    final changed = _addedIds[(instanceId, item.id)];
    final inLibrary = changed?.favorite ?? item.inLibrary;
    final palette = CampusPalette.of(context);
    final opening = _syncing == (item, _Open.details);
    final adding = _syncing == (item, _Open.add);
    final open = syncing ? null : directory ? () => _openDirectory(instanceId, item) : () => _sync(instanceId, item, _Open.details);
    final add = syncing ? null : () => _sync(instanceId, item, _Open.add);
    final cover = MangaRemoteCover(
      service: widget.service,
      instanceId: instanceId,
      localPath: changed?.cover ?? item.coverPath,
      remote: item.cover,
      cacheScope: this,
      paused: pauseCovers,
      builder: (path) => grid
          ? MangaCoverTile(
              path: path,
              title: item.title,
              plainPlaceholder: directory,
              semanticLabel: [if (directory) '目录', item.title, if (inLibrary) '已在书架'].join('，'),
              onTap: open,
            )
          : directory && path == null
          ? DecoratedBox(
              decoration: BoxDecoration(color: palette.surfaceSelected, borderRadius: BorderRadius.circular(CampusGap.small)),
              child: Center(child: CampusIcon(CampusIcons.folder, color: palette.onSurfaceVariant)),
            )
          : MangaCoverTile(path: path, thumbnail: true),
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
              start: CampusGap.tight + CampusGap.hairline,
              top: CampusGap.tight + CampusGap.hairline,
              end: CampusGap.tight + CampusGap.hairline,
              child: IgnorePointer(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ExcludeSemantics(child: _status(grid: true, busy: opening)),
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
        ? _status(grid: false, busy: opening)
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

class _Catalog extends MangaCatalogView {
  const _Catalog({
    required super.service,
    required super.runtime,
    required this.instanceId,
    required this.title,
    this.source,
    this.directory,
    this.latest = false,
    this.verify = false,
    super.depth,
  });

  final String instanceId;
  final String title;
  final MangaPluginSourceDef? source;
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
  late String? _cursor = widget.directory?.navigationCursor;
  final _stop = Completer<void>();
  late Future<MangaRemoteCatalogPage> _page = _load(verify: widget.verify);

  @override
  void dispose() {
    _stop.complete();
    _search.dispose();
    super.dispose();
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
    final reload = _local || !mapEquals(result.$2, _sourceFilters);
    setState(() {
      _filter = result.$1;
      _sourceFilters = result.$2;
    });
    if (reload) _browse(submit: false);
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
              _browse(submit: false);
            },
          ),
          const SizedBox(height: CampusGap.small),
        ],
        catalogSearch(_search, enabled ? _browse : null, enabled: enabled),
      ],
    ),
  );

  Future<MangaRemoteCatalogPage> _load({bool verify = false}) async {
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
      cancel: _stop.future,
    );
    try {
      final page = verify
          ? await mangaManualRead(context, service.challengeBridge, widget.runtime.displayOrientation,
              read, saveSession: service.workspace.saveSourceSession)
          : await read();
      service.setNeedsVerification(id, false);
      return page;
    } catch (error, stack) {
      if (error is MangaRemoteException && error.code == MangaErrorCode.challengeRequired) {
        service.setNeedsVerification(id, true);
      }
      campusLog('[Manga] action=browse errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  void _browse({String? next, bool previous = false, bool submit = true}) {
    FocusScope.of(context).unfocus();
    setState(() {
      clearCatalogChanges();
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
        // 换榜和筛选只沿用已提交的搜索，不把输入中的文字发给图源。
        if (submit) _query = _search.text.trim();
      }
      if (submit) _search.text = _query;
      _page = _load();
    });
  }

  Future<void> _import() async {
    final service = widget.service;
    // 写入完成时与书架同步刷新，让本地目录在确认面板退场期间加载新书。
    void refreshLocal() {
      if (!mounted || !_local) return;
      setState(() {
        clearCatalogChanges();
        _page = _load();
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
    Widget tile(BuildContext context, int index) => catalogTile(widget.instanceId, items[index], grid: _grid);
    if (!_grid) return SliverList.builder(itemCount: items.length, itemBuilder: tile);
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        const gap = CampusGap.small;
        final style = Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600);
        final width = campusTextWidth(context, '已在书架', style: style) + 16 + CampusGap.hairline + gap * 3;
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
    return Column(
      children: [
        if (snapshot.error case MangaRemoteException(challenge: final request?) when widget.service.challengeBridge != null)
          OutlinedButton.icon(
            onPressed: !enabled ? null : () async {
              final current = _page;
              final done = await confirmMangaInteraction(
                context, widget.service.challengeBridge, widget.runtime.displayOrientation, request,
                saveSession: widget.service.workspace.saveSourceSession,
              );
              if (done && mounted && current == _page) {
                setState(() {
                  _page = request.retry(_load);
                });
              }
            },
            icon: const CampusIcon(CampusIcons.web),
            label: const Text('进行验证'),
          ),
        if (snapshot.hasError)
          CampusLoadError(
            message: mangaRemoteError(snapshot.error, '无法读取目录'),
            onRetry: () => setState(() {
              _page = _load();
            }),
          )
        else if (empty)
          Text(_filtered ? '未找到符合条件的漫画' : '暂无漫画'),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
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
    future: _page,
    builder: (context, snapshot) {
      final busy = snapshot.connectionState != ConnectionState.done;
      final enabled = !busy && !syncing;
      final page = busy ? null : snapshot.data;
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
              onPressed: () => setState(() => _grid = !_grid),
              icon: CampusIcon(_grid ? CampusIcons.dailySchedule : CampusIcons.services),
            ),
            const SizedBox(width: CampusGap.small),
            CampusGlassCircleButton(
              label: '筛选',
              size: 44,
              onPressed: enabled ? () => _openFilter(page) : null,
              icon: loadingFilters
                  ? const CampusLoader(size: 20)
                  : _filtered
                  ? const Badge(child: CampusIcon(CampusIcons.filter))
                  : const CampusIcon(CampusIcons.filter),
            ),
            const SizedBox(width: CampusGap.small),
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
                child: CustomScrollView(
                  key: ObjectKey(_page),
                  slivers: [
                    SliverPadding(
                      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                      sliver: SliverMainAxisGroup(
                        slivers: [
                          SliverToBoxAdapter(child: _header(enabled)),
                          if (items.isNotEmpty) _tiles(items),
                          SliverToBoxAdapter(
                            child: busy
                                ? const CampusLoading(label: '正在读取目录', network: true, remote: '图源')
                                : _footer(snapshot, enabled, items.isEmpty),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
