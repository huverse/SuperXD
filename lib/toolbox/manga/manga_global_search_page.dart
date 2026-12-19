import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_remote_sources_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

class MangaGlobalSearchPage extends MangaCatalogView {
  const MangaGlobalSearchPage({super.key, required super.runtime, required super.service, this.initialQuery});
  final String? initialQuery;

  @override
  State<MangaGlobalSearchPage> createState() => _MangaGlobalSearchPageState();
}

class _MangaGlobalSearchPageState extends MangaCatalogState<MangaGlobalSearchPage> {
  final _field = TextEditingController();
  final _selected = <String>{};
  final _groups = <String, MangaAggregateSearchHit?>{};
  late Future<List<MangaSourceDescriptor>> _sources = _load();
  Completer<void>? _request;
  String _query = '';
  MangaSourceDescriptor? _single;
  Map<String, String> _filters = const {};
  bool _latest = false;

  Future<void> _filter(MangaSourceDescriptor source) async {
    final fields = [
      for (final f in source.filters)
        MangaPluginPreferenceDef(
          id: f.id,
          label: f.label,
          options: f.options,
          type: switch (f.type) {
            MangaPluginFilterType.text => MangaPluginPreferenceType.text,
            MangaPluginFilterType.toggle => MangaPluginPreferenceType.toggle,
            _ => MangaPluginPreferenceType.choice,
          },
        ),
    ];
    final values = await showMangaSourceForm(context, '筛选', fields, _filters, filters: true);
    if (values == null || !mounted) return;
    _filters = values;
    await _search();
  }

  Future<List<MangaSourceDescriptor>> _load() => readMangaData(() async {
    final workspace = widget.service.workspace;
    final sources = await workspace.allSources();
    _selected.addAll(sources.map((s) => s.instanceId));
    if (sources.length == 1) _single = sources.first;
    if (widget.initialQuery case final query? when mounted) {
      _field.text = query;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) unawaited(_submit());
      });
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

  Future<void> _submit() {
    _latest = false;
    return _search();
  }

  Future<void> _search([String? retry]) async {
    if (syncing) return;
    FocusScope.of(context).unfocus();
    final ids = retry == null ? {..._selected} : {retry};
    if (ids.isEmpty) return;
    final request = Completer<void>();
    setState(() {
      _cancel();
      _request = request;
      if (retry == null) {
        _query = _field.text.trim();
        _groups.clear();
      }
      for (final id in ids) {
        _groups[id] = null;
      }
    });
    void report(MangaAggregateSearchHit hit) {
      if (mounted && _request == request && ids.contains(hit.source.instanceId)) {
        setState(() => _groups[hit.source.instanceId] = hit);
      }
    }

    try {
      final workspace = widget.service.workspace;
      if (_single case final source? when _filters.isNotEmpty || _latest) {
        final page = await workspace.browseSource(
          source.instanceId,
          query: _query,
          filters: _filters,
          latest: _latest,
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
      Row(
        children: [
          Expanded(
            child: CampusSearchField(controller: _field, hint: '搜索漫画', enabled: !syncing, onSubmitted: (_) => _submit()),
          ),
          if (_request != null)
            IconButton(tooltip: '取消搜索', onPressed: () => setState(_cancel), icon: const CampusIcon(CampusIcons.stop))
          else
            IconButton(
              tooltip: '搜索',
              onPressed: syncing || _selected.isEmpty ? null : _submit,
              icon: const CampusIcon(CampusIcons.search),
            ),
        ],
      ),
      const SizedBox(height: CampusGap.small),
      Wrap(
        spacing: CampusGap.small,
        runSpacing: CampusGap.tight,
        children: [
          for (final source in sources)
            CampusGlassChip(
              label: source.name,
              leading: CampusIcon(source.kind == MangaRuntimeKind.local ? CampusIcons.manga : CampusIcons.web, size: 16),
              selected: _selected.contains(source.instanceId),
              onSelected: syncing
                  ? null
                  : (value) => setState(() {
                      _cancel();
                      _groups.clear();
                      if (value) {
                        _selected.add(source.instanceId);
                      } else {
                        _selected.remove(source.instanceId);
                      }
                      _single = _selected.length == 1 ? sources.firstWhere((s) => s.instanceId == _selected.single) : null;
                      _filters = const {};
                      _latest = false;
                    }),
            ),
          if (_single case final source? when source.kind == MangaRuntimeKind.javascript) ...[
            if (source.filters.isNotEmpty)
              mangaAction(
                _filters.isNotEmpty ? '已筛选' : '筛选',
                CampusIcons.filter,
                !syncing && _request == null ? () => _filter(source) : null,
              ),
            mangaAction(
              '最新',
              CampusIcons.today,
              !syncing && _request == null
                  ? () {
                      _field.clear();
                      _latest = true;
                      unawaited(_search());
                    }
                  : null,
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
        Text(source.name, style: Theme.of(context).textTheme.titleMedium),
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
                    final done = await confirmMangaInteraction(
                      context, widget.service.challengeBridge, widget.runtime.displayOrientation, request,
                      saveSession: widget.service.workspace.saveSourceSession,
                    );
                    if (done && mounted && _groups[source.instanceId] == hit) {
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
                  return index == 0 ? _header(source, hit) : catalogTile(source.instanceId, hit!.items[index - 1]);
                },
              ),
            ),
        const CampusScrollTail(),
      ],
    ),
  );
}
