import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_catalog.dart';
import 'package:superxd/toolbox/manga/manga_plugin_icon.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

class MangaGlobalSearchPage extends MangaCatalogView {
  const MangaGlobalSearchPage({
    super.key,
    required super.runtime,
    required super.service,
    this.initialQuery,
    this.searchOnOpen = true,
  });
  final String? initialQuery;
  final bool searchOnOpen;

  @override
  State<MangaGlobalSearchPage> createState() => _MangaGlobalSearchPageState();
}

class _MangaGlobalSearchPageState extends MangaCatalogState<MangaGlobalSearchPage> {
  final _field = TextEditingController();
  final _selected = <String>{};
  final _groups = <String, MangaAggregateSearchHit?>{};
  late Future<List<MangaSourceDescriptor>> _sources = _load();
  Completer<void>? _request;
  bool _pauseCovers = false;
  String _query = '';
  MangaSourceDescriptor? _single;
  Map<String, String> _filters = const {};

  Future<void> _filter(MangaSourceDescriptor source) async {
    if (syncing) return;
    FocusScope.of(context).unfocus();
    final filters = source.dynamicFilters ? await loadFilters(source.instanceId) : source.filters;
    if (!mounted || filters == null || ModalRoute.isCurrentOf(context) != true) return;
    if (filters.isEmpty) {
      showCampusToast(context, '暂无筛选项');
      if (_filters.isEmpty) return;
      _filters = const {};
    } else {
      final values = await showMangaSourceForm(context, '筛选', mangaFilterFields(filters), _filters,
          filters: true, incognito: widget.service.confirmedIncognito);
      if (values == null || !mounted) return;
      _filters = values;
    }
    if (_filters.isEmpty && _field.text.trim().isEmpty) {
      setState(_resetSearch);
      return;
    }
    await _search();
  }

  Future<List<MangaSourceDescriptor>> _load() => readMangaData(() async {
    final workspace = widget.service.workspace;
    final sources = await workspace.allSources();
    final languages = (await workspace.moduleSettings()).defaultSourceLanguages.map(mangaLanguageCode).toSet();
    final active = sources.where((source) => source.kind != MangaRuntimeKind.javascript ||
        languages.isEmpty || languages.contains(mangaLanguageCode(source.language)));
    _selected
      ..clear()
      ..addAll(active.map((s) => s.instanceId));
    _single = _selected.length == 1 ? active.single : null;
    if (widget.initialQuery case final query? when mounted) {
      _field.text = query;
      if (widget.searchOnOpen) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && ModalRoute.of(context)?.isCurrent == true) unawaited(_search());
        });
      }
    }
    return sources;
  });

  @override
  void dispose() {
    _request?.complete();
    _field.dispose();
    super.dispose();
  }

  void _cancel() {
    _request?.complete();
    _request = null;
    _groups.removeWhere((_, value) => value == null);
  }

  void _resetSearch() {
    _cancel();
    _pauseCovers = false;
    _groups.clear();
    clearCatalogChanges();
    _query = '';
    _filters = const {};
  }

  @override
  void resetDirectory(MangaRemoteServerSummary server) {
    final id = server.instanceId;
    setState(() {
      _groups.remove(id);
      clearCatalogChanges(id);
    });
    unawaited(_openRoot(server));
  }

  Future<void> _openRoot(MangaRemoteServerSummary server) async {
    if (!await directoryAccess() || !mounted) return;
    await openMangaCatalog(context, widget.service, widget.runtime, server.instanceId, server.displayName,
        server: server, remember: false);
  }

  Future<void> _search([String? retry]) async {
    if (syncing) return;
    FocusScope.of(context).unfocus();
    final ids = retry == null ? {..._selected} : {retry};
    if (ids.isEmpty) return;
    final request = Completer<void>();
    setState(() {
      _cancel();
      _pauseCovers = false;
      _request = request;
      clearCatalogChanges(retry);
      if (retry == null) {
        _query = _field.text.trim();
        _groups.clear();
      }
      for (final id in ids) {
        _groups[id] = null;
      }
    });
    void report(MangaAggregateSearchHit hit) {
      if (mounted && _request == request && ids.contains(hit.source.instanceId) && _groups.containsKey(hit.source.instanceId)) {
        if (hit.error == null || hit.error == MangaErrorCode.challengeRequired) {
          widget.service.setNeedsVerification(hit.source.instanceId, hit.error != null);
        }
        setState(() => _groups[hit.source.instanceId] = hit);
      }
    }

    try {
      final workspace = widget.service.workspace;
      if (_single case final source? when _filters.isNotEmpty) {
        final page = await workspace.browseSource(
          source.instanceId,
          query: _query,
          filters: _filters,
          cancel: request.future,
        );
        report(MangaAggregateSearchHit(source: source, items: page.items));
        return;
      }
      final hits = await workspace.aggregateSearch(_query, instanceIds: ids, cancel: request.future, onResult: report);
      if (!mounted || _request != request) return;
      for (final hit in hits) {
        if (_groups[hit.source.instanceId] == null) report(hit);
      }
    } catch (error, stack) {
      if (_single != null && error is MangaRemoteException) {
        report(MangaAggregateSearchHit(source: _single!, error: error.code, challenge: error.challenge));
      } else if (mounted && _request == request) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '搜索失败'));
      }
    } finally {
      if (mounted && _request == request) setState(() => _request = null);
    }
  }

  Widget _controls(List<MangaSourceDescriptor> sources) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      catalogSearch(
        _field, syncing || _selected.isEmpty ? null : _search,
        cancel: _request == null ? null : () => setState(() {
          _cancel();
          _pauseCovers = true;
        }),
      ),
      const SizedBox(height: CampusGap.small),
      Wrap(
        spacing: CampusGap.small,
        runSpacing: CampusGap.tight,
        children: [
          for (final source in sources)
            CampusGlassChip(
              label: source.name,
              leading: mangaSourceIcon(source, size: 18),
              selected: _selected.contains(source.instanceId),
              onSelected: syncing
                  ? null
                  : (value) => setState(() {
                      _resetSearch();
                      if (value) {
                        _selected.add(source.instanceId);
                      } else {
                        _selected.remove(source.instanceId);
                      }
                      _single = _selected.length == 1 ? sources.firstWhere((s) => s.instanceId == _selected.single) : null;
                    }),
            ),
          if (_single case final source? when source.kind == MangaRuntimeKind.javascript) ...[
            if (source.dynamicFilters || source.filters.isNotEmpty)
              mangaAction(
                _filters.isNotEmpty ? '已筛选' : '筛选',
                CampusIcons.filter,
                !syncing && _request == null ? () => _filter(source) : null,
                busy: loadingFilters,
              ),
          ],
        ],
      ),
    ],
  );

  Widget _header(MangaSourceDescriptor source, MangaAggregateSearchHit? hit) => Padding(
    padding: const EdgeInsets.only(top: CampusGap.large),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          spacing: CampusGap.small,
          children: [
            mangaSourceIcon(source),
            Expanded(child: Text(source.name, style: Theme.of(context).textTheme.titleMedium)),
          ],
        ),
        if (hit == null && _request != null)
          const CampusLoading(label: '正在搜索', inline: true, network: true, remote: '图源')
        else if (hit == null || hit.error != null)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            children: [
              Text(mangaSourceError(hit?.error ?? MangaErrorCode.network, '搜索失败')),
              if (hit?.challenge case final request? when widget.service.challengeBridge != null)
                TextButton.icon(
                  onPressed: _request != null || syncing ? null : () async {
                    final access = MangaInteraction(
                      () => widget.service, source.instanceId, source: source, matches: () => _groups[source.instanceId] == hit,
                    );
                    final done = await confirmMangaInteraction(context, access, widget.runtime.displayOrientation, request);
                    if (done && mounted && access.current(context)) {
                      await request.retry(() => _search(source.instanceId));
                    }
                  },
                  icon: const CampusIcon(CampusIcons.web),
                  label: const Text('进行验证'),
                ),
              TextButton.icon(
                onPressed: _request == null && !syncing ? () => _search(source.instanceId) : null,
                icon: const CampusIcon(CampusIcons.sync),
                label: const Text('重试'),
              ),
            ],
          )
        else if (hit.items.isEmpty)
          const Text('未找到漫画'),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => MangaToolPage(
    title: '全局搜源',
    future: _sources,
    retry: () => setState(() {
      _sources = _load();
    }),
    content: (sources) => CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.all(CampusGap.large),
          sliver: SliverToBoxAdapter(child: _controls(sources)),
        ),
        for (final source in sources)
          if (_groups.containsKey(source.instanceId))
            SliverPadding(
              key: ValueKey(source.instanceId),
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
              sliver: SliverList.builder(
                itemCount: 1 + (_groups[source.instanceId]?.items.length ?? 0),
                itemBuilder: (_, index) {
                  final hit = _groups[source.instanceId];
                  if (index == 0) return _header(source, hit);
                  return catalogTile(source.instanceId, hit!.items[index - 1], pauseCovers: _pauseCovers);
                },
              ),
            ),
        const CampusScrollTail(),
      ],
    ),
  );
}
