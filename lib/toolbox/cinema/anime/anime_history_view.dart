import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_row.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

class AnimeHistoryView extends StatefulWidget {
  const AnimeHistoryView({super.key, required this.service, this.host, this.active = true});

  final AnimeService service;
  final AnimeSectionHost? host;
  final bool active;

  @override
  State<AnimeHistoryView> createState() => _AnimeHistoryViewState();
}

typedef _EpisodeKey = (String, String);

_EpisodeKey _key(AnimeWatchProgress row) => (row.subjectId, row.episodeId);

enum _Batch { selectAll, delete, clear }

class _AnimeHistoryViewState extends State<AnimeHistoryView> implements AnimeSectionHandle {
  AnimeService get service => widget.service;
  final _scroll = ScrollController();
  final _query = TextEditingController();
  final _focus = FocusNode();
  final _more = GlobalKey();
  final _selected = <_EpisodeKey, AnimeWatchProgress>{};
  AnimeHistoryScope _scope = AnimeHistoryScope.all;
  AnimeShelf<AnimeWatchProgress> get _shelf => service.historyShelf(_scope);
  AnimeOfflineIndex? _offline;
  Map<String, String>? _sources;
  Timer? _debounce;
  String _input = '';
  String _keyword = '';
  bool _searching = false;
  bool _selecting = false;
  _Batch? _working;
  bool _searchFailed = false;
  List<AnimeWatchProgress> _previousResults = const [];
  bool _firstLoad = true;
  _EpisodeKey? _opening;
  int _metadataTicket = 0;
  int _queryTicket = 0;

  bool get _busy => service.busy || _working != null || _opening != null;
  bool get _searchResults => _searching && _keyword.isNotEmpty;
  bool get _needsIndex => service.onlyDownloaded || _scope != AnimeHistoryScope.all;
  bool get _loading => _searchResults ? service.loadingHistory : _firstLoad || _shelf.loading;
  bool get _hasMore => _searchResults
      ? service.hasMoreHistory && !(service.onlyDownloaded && _scope == AnimeHistoryScope.online)
      : _shelf.hasMore;
  bool get _failed => _searchResults ? _searchFailed : _shelf.failed;

  List<AnimeWatchProgress> get _rows {
    if (!_searchResults) return _shelf.items;
    final results = _searchFailed || service.loadingHistory && service.history.isEmpty
        ? _previousResults
        : service.history;
    if (!_needsIndex) return results;
    final offline = _offline;
    if (offline == null || service.onlyDownloaded && _scope == AnimeHistoryScope.online) return const [];
    return [
      for (final row in results)
        if (offline.hasEpisode(row) != (_scope == AnimeHistoryScope.online)) row,
    ];
  }

  @override
  void initState() {
    super.initState();
    _query.addListener(_changed);
    _scroll.addListener(_page);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
  }

  @override
  void didUpdateWidget(AnimeHistoryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.active) return;
        unawaited(_metadata());
        if (_needsIndex && !_shelf.loading && _shelf.items.length <= AnimeShelf.pageSize) {
          unawaited(_shelf.reload());
        }
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  bool handleBack() {
    if (_selecting) {
      _leaveSelection();
      return true;
    }
    if (!_searching) return false;
    _exitSearch();
    return true;
  }

  @override
  void scrollToTop() => animeScrollToTop(_scroll);

  // 成品可能已经清掉下载任务。按工作区成品索引标记，旧端口则按同一集、番源和线路匹配。
  Future<void> _metadata() async {
    final ticket = ++_metadataTicket;
    final generation = service.dataGeneration;
    bool current() => mounted && ticket == _metadataTicket && generation == service.dataGeneration;
    try {
      final index = await animeOfflineIndex(service);
      if (!current()) return;
      setState(() => _offline = index);
    } catch (error, stack) {
      campusLog('[Anime] action=history_downloads errorType=${error.runtimeType}\n$stack');
    }
    if (!current()) return;
    final extensions = service.ports.extensions;
    if (extensions == null) return;
    try {
      final sources = await extensions.installedSources();
      if (current()) setState(() => _sources = {for (final source in sources) source.id: source.name});
    } catch (error, stack) {
      campusLog('[Anime] action=history_sources errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _refresh() async {
    if (_selecting) return;
    unawaited(_metadata());
    if (_searchResults) {
      await _search(_keyword);
    } else {
      await _shelf.reload();
      if (mounted && _firstLoad) setState(() => _firstLoad = false);
    }
  }

  void _page() {
    if (!_hasMore || _loading || _failed || !_scroll.hasClients || _busy || _debounce?.isActive == true) return;
    final position = _scroll.position;
    if (position.extentAfter < position.viewportDimension) unawaited(_next());
  }

  Future<void> _next() async {
    if (_searchResults) {
      await _search(_keyword, append: true);
    } else {
      await _shelf.more();
    }
  }

  void _changed() {
    if (!_searching || _input == _query.text) return;
    _input = _query.text;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _search(_input.trim()));
  }

  Future<void> _search(String value, {bool append = false}) async {
    if (!append) _debounce?.cancel();
    if (!_searching || _selecting && !append) return;
    final ticket = ++_queryTicket;
    if (!append) {
      if (_scroll.hasClients && _scroll.offset != 0) _scroll.jumpTo(0);
      if (!_searchFailed && _searchResults && !service.loadingHistory) _previousResults = service.history;
    }
    setState(() {
      _keyword = value.trim();
      _searchFailed = false;
    });
    var ok = append ? await service.loadMoreHistory() : await service.searchHistory(_keyword);
    if (!mounted || ticket != _queryTicket) return;
    // 关键词在整个本机库检索，筛选后首批全落在另一范围时继续取，避免误报空态。
    if (_needsIndex && _searchResults && _hasMore) {
      try {
        final offline = _offline ?? await animeOfflineIndex(service);
        if (!mounted || ticket != _queryTicket) return;
        _offline = offline;
        var checked = 0;
        while (ok && _hasMore) {
          final rows = service.history;
          if (rows.skip(checked).any((row) => offline.hasEpisode(row) != (_scope == AnimeHistoryScope.online))) {
            break;
          }
          checked = rows.length;
          ok = await service.loadMoreHistory();
          if (!mounted || ticket != _queryTicket) return;
        }
      } catch (error, stack) {
        campusLog('[Anime] action=history_filter errorType=${error.runtimeType}\n$stack');
        if (!mounted || ticket != _queryTicket) return;
        ok = false;
      }
    }
    setState(() {
      _searchFailed = !ok;
      if (ok || append) _previousResults = service.history;
    });
  }

  void _exitSearch() {
    if (!_searching) return;
    _queryTicket++;
    _debounce?.cancel();
    _focus.unfocus();
    setState(() {
      _searching = false;
      _input = _keyword = '';
      _previousResults = const [];
      _searchFailed = false;
      _query.clear();
    });
    if (service.historyKeyword.isNotEmpty) unawaited(service.searchHistory(''));
  }

  void _selectScope(AnimeHistoryScope scope) {
    if (scope == _scope || _selecting) return;
    setState(() => _scope = scope);
    unawaited(_shelf.reload());
  }

  void _updateSelection(VoidCallback change) {
    final wasSelecting = _selecting;
    setState(change);
    if (widget.active && (wasSelecting || _selecting)) {
      widget.host?.setReplacement(_selecting ? _batchBar() : null);
    }
  }

  void _leaveSelection() => _updateSelection(() {
    _selecting = false;
    _selected.clear();
  });

  void _toggle([AnimeWatchProgress? row]) {
    if (_busy) return;
    _debounce?.cancel();
    _focus.unfocus();
    _updateSelection(() {
      _selecting = true;
      if (row != null && _selected.remove(_key(row)) == null) _selected[_key(row)] = row;
    });
  }

  Future<void> _selectAll() async {
    if (!_selecting || _busy || _loading) return;
    if (!_hasMore && _selected.length == _rows.length) {
      _updateSelection(_selected.clear);
      return;
    }
    // 只有明确点了「全选」才取完当前范围。读取中断时不拿部分结果冒充全选。
    _updateSelection(() => _working = _Batch.selectAll);
    while (mounted && _selecting && _hasMore && !_loading && !_failed) {
      await _next();
    }
    if (!mounted) return;
    _updateSelection(() {
      _working = null;
      if (!_selecting || _failed || _loading) return;
      for (final row in _rows) {
        _selected[_key(row)] = row;
      }
    });
    if (_failed) showCampusToast(context, '读取历史失败，未能全选');
  }

  CampusBatchBar _batchBar() => CampusBatchBar(
    count: _selected.length,
    actions: [
      CampusBatchButton(
        icon: CampusIcons.selectMultiple,
        busy: _working == _Batch.selectAll,
        label: _selected.isNotEmpty && !_hasMore && _selected.length == _rows.length ? '取消全选' : '全选',
        onTap: _busy ? null : _selectAll,
      ),
      CampusBatchButton(
        icon: CampusIcons.delete,
        busy: _working == _Batch.delete,
        label: '删除',
        onTap: _selected.isEmpty || _busy ? null : () => _remove(_selected.values.toList()),
        destructive: true,
      ),
      CampusBatchButton(
        key: _more,
        icon: CampusIcons.manage,
        label: '更多',
        busy: _working == _Batch.clear,
        onTap: _busy ? null : _clear,
      ),
    ],
  );

  Future<void> _clear() async {
    if (_busy || !_selecting) return;
    final clear = await showCampusMenu<bool>(
      _more.currentContext!,
      items: const [CampusMenuItem(value: true, label: '清空历史', icon: CampusIcons.delete, destructive: true)],
    );
    if (clear != true || !mounted || _busy) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '清空全部观看历史？',
      message: '将删除所有动漫的观看进度，追番状态保留。',
      action: '清空',
      destructive: true,
    );
    if (!confirmed || !mounted || _busy) return;
    _updateSelection(() => _working = _Batch.clear);
    final ok = await service.clearHistory();
    if (!mounted) return;
    _working = null;
    if (ok) {
      _leaveSelection();
      _exitSearch();
    } else {
      _updateSelection(() {});
    }
    showCampusToast(context, ok ? '已清空观看历史' : '清空失败，重新读取历史后核对');
  }

  Future<void> _remove(List<AnimeWatchProgress> rows, {String? title}) async {
    if (_busy || rows.isEmpty) return;
    final confirmed = await showCampusConfirm(
      context,
      title: title == null ? '删除 ${rows.length} 条历史？' : '删除这部番的全部记录？',
      message: title == null ? '将删除所选分集的观看进度，追番状态保留。' : '将删除「$title」的 ${rows.length} 条观看记录，追番状态保留。',
      action: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted || _busy) return;
    _updateSelection(() => _working = _Batch.delete);
    final result = await service.removeHistory(rows);
    if (!mounted) return;
    _updateSelection(() {
      _working = null;
      if (result.failed == 0) {
        _selected.clear();
        _selecting = false;
      } else {
        final current = _rows.map(_key).toSet();
        _selected.removeWhere((id, _) => !current.contains(id));
      }
    });
    showCampusToast(
      context,
      result.failed == 0 ? '已删除 ${result.done} 条记录' : '已删除 ${result.done} 条记录，${result.failed} 条失败',
    );
  }

  Future<void> _removeSeries(AnimeWatchProgress row) async {
    if (_busy) return;
    final generation = service.dataGeneration;
    late final List<AnimeWatchProgress> matches;
    setState(() => _opening = _key(row));
    bool current() => mounted && generation == service.dataGeneration && widget.active;
    try {
      matches = await animeSubjectHistory(service, row.subjectId, current: current);
      if (!mounted || !current()) return;
    } catch (error, stack) {
      campusLog('[Anime] action=history_series errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '读取历史失败');
      return;
    } finally {
      if (mounted) setState(() => _opening = null);
    }
    if (matches.isEmpty) {
      showCampusToast(context, '记录已变更，刷新后再试');
      return;
    }
    await _remove(matches, title: AnimeHistoryRow.titleOf(row));
  }

  void _sourcesFor(AnimeWatchProgress row) {
    final subject = row.subject;
    if (subject == null) return;
    final target = AnimePlayLaunchRequest(subject: subject, sourceId: row.sourceId, progress: row).episode;
    unawaited(AnimeRoutes.sources(context, service, subject, target: target));
  }

  bool _downloaded(AnimeWatchProgress row) =>
      _scope == AnimeHistoryScope.offline || service.onlyDownloaded || _offline?.hasEpisode(row) == true;

  Future<void> _resume(AnimeWatchProgress row) async {
    if (_busy || _selecting) return;
    _focus.unfocus();
    if (row.subject != null && !_downloaded(row) && _sources?.containsKey(row.sourceId) == false) {
      _sourcesFor(row);
      return;
    }
    setState(() => _opening = _key(row));
    try {
      await service.resume(context, row);
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  String _sourceLabel(AnimeWatchProgress row) {
    if (_downloaded(row)) return '已下载';
    final name = _sources?[row.sourceId];
    final index = row.roadKey.startsWith('road:') ? int.tryParse(row.roadKey.substring(5)) : null;
    return [
      name ?? (row.sourceId.isNotEmpty && _sources != null ? '番源已移除' : '未知番源'),
      if (index != null && index >= 0) '线路 ${index + 1}',
    ].join(' · ');
  }

  Widget _row(BuildContext context, AnimeWatchProgress row) {
    final subject = row.subject;
    final enabled = !_busy;
    return AnimeHistoryRow(
      progress: row,
      allowImages: service.ports.browse?.autoBrowseAllowed == true,
      source: _sourceLabel(row),
      opening: _opening == _key(row),
      selected: _selecting ? _selected.containsKey(_key(row)) : null,
      onTap: !enabled
          ? null
          : _selecting
          ? () => _toggle(row)
          : () => _resume(row),
      onSelect: enabled && !_loading ? () => _toggle(row) : null,
      onDetail: enabled && subject != null ? () => AnimeRoutes.detail(context, service, subject) : null,
      onSources: enabled && subject != null ? () => _sourcesFor(row) : null,
      onDelete: enabled ? () => deleteAnimeHistoryRow(context, service, row) : null,
      onDeleteSeries: enabled ? () => _removeSeries(row) : null,
    );
  }

  Widget _days(BuildContext context, List<AnimeWatchProgress> rows) {
    // 工作区按真实播放时刻倒序返回。同一校园日期跨页时合并成一张卡。
    final days = <String, List<AnimeWatchProgress>>{};
    for (final row in rows) {
      final day = formatCampusDate(campusInstant(row.lastPlayedAt!));
      (days[day] ??= []).add(row);
    }
    final now = DateTime.now().toUtc();
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: CampusPalette.of(context).onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      sliver: CampusAnimatedSliverList<MapEntry<String, List<AnimeWatchProgress>>>(
        items: days.entries.toList(),
        keyOf: (day) => ValueKey(day.key),
        itemBuilder: (context, day, _, _) {
          final entries = day.value;
          final date = formatCampusRelative(entries.first.lastPlayedAt!.toUtc().toIso8601String(), now: now);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CampusSectionHeader(
                title: date.split(' ').first,
                trailing: Text('${entries.length} 集', style: style),
              ),
              CampusSurface(
                padding: EdgeInsets.zero,
                child: CampusAnimatedColumn(
                  children: [
                    for (final (index, row) in entries.indexed)
                      Column(
                        key: ValueKey(_key(row)),
                        children: [
                          if (index > 0)
                            const Divider(height: 1, indent: AnimeHistoryRow.titleInset, endIndent: CampusGap.medium),
                          _row(context, row),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _empty() {
    final host = widget.host;
    if (!_searchResults && !_needsIndex) {
      return CampusIllustratedEmpty(
        icon: CampusIcons.history,
        title: '还没有观看记录',
        subtitle: '看过的番会按日期排在这里',
        action: host == null
            ? null
            : CampusActionCard(
                actions: [
                  CampusEmptyAction(
                    icon: CampusIcons.compass,
                    label: '去发现新番',
                    onTap: () => host.select(AnimeSection.discover),
                  ),
                ],
              ),
      );
    }
    return CampusActivityEmpty(
      icon: CampusIcons.history,
      title: _searchResults
          ? '没有匹配的历史'
          : _scope == AnimeHistoryScope.online
          ? '没有在线观看记录'
          : '没有离线观看记录',
      action: TextButton.icon(
        onPressed: () {
          _exitSearch();
          _selectScope(AnimeHistoryScope.all);
          if (service.onlyDownloaded) {
            if (host == null) {
              service.setOnlyDownloaded(false);
            } else {
              host.setOnlyDownloaded(false);
            }
          }
        },
        icon: const CampusIcon(CampusIcons.history),
        label: const Text('看全部'),
      ),
    );
  }

  Widget _list(BuildContext context, List<AnimeWatchProgress> rows) => AnimeSkeleton.rows(
    height: 88,
    loading: _loading && rows.isEmpty,
    child: CampusScrollFade(
      bottom: MediaQuery.paddingOf(context).bottom,
      child: CustomScrollView(
        key: PageStorageKey(('anime-history', _scope, _searching)),
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          if (!_selecting) CampusRefreshControl(onRefresh: _refresh),
          if (_failed)
            SliverToBoxAdapter(
              child: CampusLoadError(message: '读取历史失败', onRetry: _refresh),
            )
          else if (rows.isEmpty && !_hasMore)
            SliverPadding(
              padding: campusScrollPadding(context, EdgeInsets.zero),
              sliver: SliverFillRemaining(hasScrollBody: false, child: _empty()),
            ),
          if (rows.isNotEmpty) _days(context, rows),
          if (_hasMore && !_failed)
            SliverToBoxAdapter(
              child: Center(
                child: _loading
                    ? const CampusLoading(label: '正在加载', inline: true)
                    : TextButton.icon(
                        onPressed: _next,
                        icon: const CampusIcon(CampusIcons.expand),
                        label: const Text('加载更多'),
                      ),
              ),
            ),
          if (rows.isNotEmpty || _failed) const CampusScrollTail(),
        ],
      ),
    ),
  );

  PreferredSizeWidget _bar(bool empty) {
    if (_selecting) {
      return CampusModuleBar(closing: true, title: Text('已选 ${_selected.length} 集'), onBack: _leaveSelection);
    }
    return CampusModuleBar(
      title: AnimeSectionTitle(host: widget.host),
      search: _searching
          ? CampusBarSearch(
              controller: _query,
              focusNode: _focus,
              hint: '搜索历史',
              onExit: handleBack,
              onSubmitted: _search,
            )
          : null,
      actions: [
        CampusGlassCircleButton(
          label: '搜索历史',
          size: 44,
          onPressed: _busy ? null : () => setState(() => _searching = true),
          icon: const CampusIcon(CampusIcons.search),
        ),
        CampusGlassCircleButton(
          label: '选择',
          size: 44,
          onPressed: empty || _busy || _loading ? null : _toggle,
          icon: const CampusIcon(CampusIcons.selectMultiple),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([service, _shelf]),
    builder: (context, _) {
      final rows = _rows;
      return PopScope<Object?>(
        canPop: widget.host != null || !_selecting,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && widget.host == null && _selecting) _leaveSelection();
        },
        child: Scaffold(
          appBar: _bar(rows.isEmpty),
          bottomNavigationBar: _selecting && widget.host == null
              ? CampusToastAnchor(child: SafeArea(child: _batchBar()))
              : null,
          body: SafeArea(
            bottom: false,
            child: AnimeContent(
              width: AnimeWidth.list,
              child: Column(
                children: [
                  if (service.settings.incognito) AnimeIncognitoBar(service: service),
                  if (!_searching && !_selecting)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                      child: CampusSegmented<AnimeHistoryScope>(
                        key: ValueKey(TickerMode.valuesOf(context).enabled ? null : _scope),
                        values: AnimeHistoryScope.values,
                        label: (scope) => switch (scope) {
                          AnimeHistoryScope.all => '全部',
                          AnimeHistoryScope.online => '在线',
                          AnimeHistoryScope.offline => '离线',
                        },
                        selected: _scope,
                        onSelected: _busy ? null : _selectScope,
                      ),
                    ),
                  Expanded(child: _list(context, rows)),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
