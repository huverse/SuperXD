import 'dart:async';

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
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_category_picker.dart';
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
  bool get syncing => _syncing != null;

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
      if (action == _Open.add) {
        if (direct) {
          showCampusToast(context, '已加入书架');
        } else {
          final book = await workspace.manga(id);
          if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
          if (book == null) {
            showCampusToast(context, '找不到这本漫画');
          } else {
            await addMangaToLibrary(context, widget.service, book);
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

  Widget catalogTile(String instanceId, MangaRemoteMangaItem item) {
    final directory = item.navigationCursor != null;
    return CampusSurface(
      key: ObjectKey(item),
      margin: const EdgeInsets.only(bottom: CampusGap.small),
      onTap: syncing ? null : directory ? () => _openDirectory(instanceId, item) : () => _sync(instanceId, item, _Open.details),
      padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.small, CampusGap.tight),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: [
            CampusIcon(directory ? CampusIcons.folder : CampusIcons.manga),
            const SizedBox(width: CampusGap.medium),
            Expanded(
              child: Text(
                item.title,
                style: Theme.of(context).textTheme.titleMedium,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_syncing == (item, _Open.details))
              const CampusLoader(size: 20)
            else if (directory)
              const CampusIcon(CampusIcons.next)
            else
              OutlinedButton.icon(
                onPressed: syncing ? null : () => _sync(instanceId, item, _Open.add),
                icon: _syncing == (item, _Open.add) ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.add),
                label: const Text('加入书架'),
              ),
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

  bool get _local => widget.instanceId == 'local';

  // 只向扩展下推清单声明且可接受的状态，其他条件按这一页的元数据处理。
  (String, String)? _statusFilter(MangaStatus? status) {
    if (status == null || widget.source == null) return null;
    for (final field in widget.source!.filters) {
      if (field.id != 'status' && field.id != 'state') continue;
      for (final value in [
        status.name,
        mangaStatusLabel(status),
        if (status == MangaStatus.completed) '完结',
        if (status == MangaStatus.ongoing) '连载',
      ]) {
        if (field.accepts(value)) return (field.id, value);
      }
    }
    return null;
  }

  bool get _filtered => _filter.status != null || _filter.sort.isNotEmpty || _filter.tags.isNotEmpty;

  List<MangaRemoteMangaItem> _visible(MangaRemoteCatalogPage page) {
    if (!_filtered || _local) return page.items;
    final terms = _filter.tags.map(normalizeMangaSearchText).toList();
    final serverStatus = _statusFilter(_filter.status) != null;
    final items = page.items.where((item) {
      if (_filter.status != null && item.status != _filter.status && (!serverStatus || item.status != null)) return false;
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
    final statuses = _local || page?.items.any((item) => item.status != null) == true
        ? MangaStatus.values
        : MangaStatus.values.where((status) => status == _filter.status || _statusFilter(status) != null);
    var status = _filter.status;
    var sort = _filter.sort;
    var tags = _filter.tags.join('、');
    FocusScope.of(context).unfocus();
    final result = await showCampusSheet<MangaCatalogFilter>(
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
            Navigator.pop(sheet, MangaCatalogFilter(status: status, sort: sort, tags: terms));
          }

          return MangaSheet(
            title: '筛选',
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (statuses.isNotEmpty) ...[
                    gap,
                    CampusMenuField<int>(
                      label: '状态',
                      value: status?.index ?? -1,
                      items: [
                        const CampusMenuItem(value: -1, label: '全部状态'),
                        for (final value in statuses)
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
                      mangaAction('重置', CampusIcons.restore, () => Navigator.pop(sheet, const MangaCatalogFilter())),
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
    final reload = _local || _statusFilter(result.status) != _statusFilter(_filter.status);
    setState(() => _filter = result);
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
        Row(
          children: [
            Expanded(
              child: CampusSearchField(
                controller: _search,
                hint: '搜索漫画',
                enabled: enabled,
                onSubmitted: (_) => _browse(),
              ),
            ),
            IconButton(
              tooltip: '搜索',
              onPressed: enabled ? _browse : null,
              icon: const CampusIcon(CampusIcons.search),
            ),
          ],
        ),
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
        } else if (_statusFilter(_filter.status) case final entry?) entry.$1: entry.$2,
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
    final summary = await importLocalManga(context, widget.service);
    if (summary == null || !mounted) return;
    setState(() {
      _page = _load();
    });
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
              label: '筛选',
              size: 44,
              onPressed: enabled ? () => _openFilter(page) : null,
              icon: _filtered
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
                child: ListView.builder(
                  key: ObjectKey(_page),
                  padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                  itemCount: items.length + 2,
                  itemBuilder: (context, index) {
                    if (index == 0) return _header(enabled);
                    if (index <= items.length) return catalogTile(widget.instanceId, items[index - 1]);
                    if (busy) return const CampusLoading(label: '正在读取目录', network: true, remote: '图源');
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
                        else if (items.isEmpty)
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
                            if (page?.nextCursor case final next? when next != _cursor)
                              OutlinedButton.icon(
                                onPressed: enabled ? () => _browse(next: next) : null,
                                icon: const CampusIcon(CampusIcons.next),
                                label: const Text('下一页'),
                              ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
