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
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart' show AnimeFollowBadges;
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

enum _Batch { selectAll, invert, follow, delete, clear }

class _AnimeHistoryViewState extends State<AnimeHistoryView> implements AnimeSectionHandle {
  AnimeService get service => widget.service;
  final _scroll = ScrollController();
  final _query = TextEditingController();
  final _focus = FocusNode();
  final _selected = <_EpisodeKey, AnimeWatchProgress>{};
  AnimeHistoryScope _scope = AnimeHistoryScope.all;
  AnimeShelf<AnimeWatchProgress> get _shelf => service.historyShelf(_scope);
  AnimeOfflineIndex? _offline;
  Set<String>? _sources;
  Timer? _debounce;
  String _input = '';
  String _keyword = '';
  bool _searching = false;
  bool _selecting = false;
  _Batch? _working;
  AnimeShelfFailure? _searchFailure;
  bool _readingSearch = false;
  Future<AnimeOfflineIndex>? _readingIndex;
  late bool _onlyDownloaded;
  late int _historyRevision;
  late int _searchRevision;
  StreamSubscription<void>? _downloads;
  Timer? _downloadRefresh;
  bool _shelfDirty = false;
  List<AnimeWatchProgress> _previousResults = const [];
  bool _firstLoad = true;
  _EpisodeKey? _opening;
  int _metadataTicket = 0;
  int _queryTicket = 0;

  bool get _busy => !widget.active || service.busy || _working != null || _opening != null;
  bool get _searchResults => _searching && _keyword.isNotEmpty;
  // 当前分段没命中时仍要保留返回「全部」的入口，不能只看筛选后的货架。
  bool get _emptyHistory =>
      !_searchResults && _shelf.items.isEmpty && !_hasMore && animePlaybackHistory(service).isEmpty;
  bool get _needsIndex => service.onlyDownloaded || _scope != AnimeHistoryScope.all;
  bool get _loading => _readingSearch || (_searchResults ? service.loadingHistory : _firstLoad || _shelf.loading);
  bool get _reading => _loading || _readingIndex != null || _debounce?.isActive == true;
  bool get _allSelected => _selected.isNotEmpty && !_hasMore && _selected.length == _rows.length;
  bool get _hasMore => _searchResults
      ? service.hasMoreHistory && !(service.onlyDownloaded && _scope == AnimeHistoryScope.online)
      : _shelf.hasMore;
  AnimeShelfFailure? get _failure => _searchResults ? _searchFailure : _shelf.failure;
  bool get _failed => _failure != null;
  bool get _failedAppend => _failure == AnimeShelfFailure.append;

  List<AnimeWatchProgress> get _rows {
    final List<AnimeWatchProgress> results;
    if (_searchResults) {
      final stale = _failed || service.historyKeyword != _keyword || service.loadingHistory && service.history.isEmpty;
      results = stale ? _previousResults : service.history;
    } else {
      if (!_shelfDirty) return _shelf.items;
      results = _shelf.items;
    }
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
    _onlyDownloaded = service.onlyDownloaded;
    _historyRevision = service.historyRevision;
    _searchRevision = service.historySearchRevision;
    _listenDownloads();
    service.addListener(_serviceChanged);
    _query.addListener(_changed);
    _scroll.addListener(_page);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active) unawaited(_refresh());
    });
  }

  @override
  void didUpdateWidget(AnimeHistoryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_serviceChanged);
      service.addListener(_serviceChanged);
      _listenDownloads();
      _serviceChanged();
    }
    if (widget.active && !oldWidget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.active) return;
        if (_firstLoad) {
          unawaited(_refresh());
          return;
        }
        if (_selecting) {
          widget.host?.setReplacement(_batchBar());
          return;
        }
        unawaited(_recheckDownloads());
      });
    }
  }

  void _downloadError(Object error, StackTrace stack) =>
      campusLog('[Anime] action=history_downloads errorType=${error.runtimeType}\n$stack');

  void _listenDownloads() {
    unawaited(_downloads?.cancel().catchError(_downloadError));
    _downloadRefresh?.cancel();
    try {
      _downloads = service.ports.downloads?.downloadChanges.listen((_) {
        // 分片通知合并到一次复核，隐藏栏在返回时直接读最新索引。
        if (_needsIndex) _shelfDirty = true;
        _downloadRefresh?.cancel();
        if (mounted && widget.active) {
          _downloadRefresh = Timer(const Duration(milliseconds: 300), () => unawaited(_recheckDownloads()));
        }
      }, onError: _downloadError);
    } catch (error, stack) {
      _downloadError(error, stack);
    }
  }

  Future<void> _recheckDownloads() async {
    if (!mounted || !widget.active || _selecting) return;
    _downloadRefresh?.cancel();
    await _metadata();
    if (!mounted || !widget.active || _selecting || !_needsIndex) return;
    // 搜索与普通货架使用不同游标。复核时保留已展开的页数，不因搜索失败跳过普通货架。
    final shelf = _shelf;
    if (!shelf.failedAppend) {
      await service.recheckHistory(_scope);
      if (!mounted || !widget.active || _selecting || shelf != _shelf) return;
      if (!shelf.failed && _downloadRefresh?.isActive != true) _shelfDirty = false;
    }
    if (_searchResults && !_reading && !_failed && _rows.isEmpty && _hasMore) await _next();
  }

  @override
  void dispose() {
    _downloadRefresh?.cancel();
    unawaited(_downloads?.cancel().catchError(_downloadError));
    _debounce?.cancel();
    service.removeListener(_serviceChanged);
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

  void _serviceChanged() {
    if (_searchRevision != service.historySearchRevision) {
      _searchRevision = service.historySearchRevision;
      if (_selecting) _leaveSelection();
      _exitSearch();
    }
    if (_historyRevision != service.historyRevision) {
      _historyRevision = service.historyRevision;
      // 续播或删除已按原词回读整批时，以这份新快照替换旧的失败页。
      if (_searchResults && service.historyKeyword == _keyword && !service.failedAppendHistory) {
        _searchFailure = null;
        _previousResults = service.history;
      }
    }
    if (service.onlyDownloaded == _onlyDownloaded) return;
    _onlyDownloaded = service.onlyDownloaded;
    if (_selecting) _leaveSelection();
    if (_searching) {
      _previousResults = const [];
      if (_needsIndex) _offline = null;
      unawaited(_search(_input));
    }
  }

  // 成品可能已经清掉下载任务。按工作区成品索引标记，旧端口则按同一集、番源和线路匹配。
  Future<void> _metadata() async {
    final ticket = ++_metadataTicket;
    final loading = _readingIndex ??= animeOfflineIndex(service);
    final generation = service.dataGeneration;
    bool current() => mounted && ticket == _metadataTicket && generation == service.dataGeneration;
    try {
      final index = await loading;
      if (!current()) return;
      setState(() => _offline = index);
    } catch (error, stack) {
      _downloadError(error, stack);
    } finally {
      if (mounted && ticket == _metadataTicket) {
        setState(() {
          _readingIndex = null;
        });
      }
    }
    if (!current()) return;
    final extensions = service.ports.extensions;
    if (extensions == null) return;
    try {
      final sources = await extensions.installedSources();
      if (current()) setState(() => _sources = {for (final source in sources) source.id});
    } catch (error, stack) {
      campusLog('[Anime] action=history_sources errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _refresh() async {
    // 从更多页切入时无痕设置可能仍在写入，首读必须进入服务队列，或跟随已开始的货架读取。
    if (_firstLoad) {
      setState(() => _firstLoad = false);
    } else if (_selecting || _busy || _reading || _failedAppend) {
      return;
    }
    unawaited(_metadata());
    if (_searchResults) {
      await _search(_keyword);
    } else if (!_shelf.loading) {
      await _shelf.reload();
    }
  }

  void _page() {
    if (_busy || _reading || _failed || !_hasMore) return;
    if (animeShouldAppend(context, _scroll)) unawaited(_next());
  }

  Future<bool> _next() async {
    if (_reading || !_hasMore || !widget.active) return false;
    final pending = _searchResults ? _search(_keyword, append: true) : _shelf.more();
    if (_selecting && _working == null) _updateSelection(() {});
    final ok = await pending;
    if (mounted && _selecting && _working == null) _updateSelection(() {});
    return ok;
  }

  void _changed() {
    if (!_searching || _input == _query.text) return;
    _input = _query.text;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _search(_input.trim()));
  }

  Future<bool> _search(String value, {bool append = false}) async {
    if (!append) _debounce?.cancel();
    if (!_searching || _selecting && !append) return false;
    final ticket = ++_queryTicket;
    final generation = service.dataGeneration;
    final revision = service.historySearchRevision;
    final query = value.trim();
    final needMatch = !append || _rows.isEmpty;
    var checked = append ? service.history.length : 0;
    bool current() => mounted && ticket == _queryTicket && generation == service.dataGeneration &&
        revision == service.historySearchRevision;
    // 先作废旧游标，回顶产生的滚动通知不能抢先触发追加。
    setState(() {
      _readingSearch = true;
      if (query != _keyword) _previousResults = const [];
      _keyword = query;
      _searchFailure = null;
    });
    if (!append && _scroll.hasClients && _scroll.offset != 0) _scroll.jumpTo(0);
    var ok = false;
    var appending = append;
    try {
      if (_needsIndex && _searchResults && _offline == null) {
        final index = await (_readingIndex ?? animeOfflineIndex(service));
        if (!current()) return false;
        _offline = index;
      }
      ok = append ? await service.loadMoreHistory() : await service.searchHistory(query);
      if (!current()) return false;
      // 首批全落在另一范围时按原始偏移继续，避免把尚未检查的历史报成空态。
      if (needMatch && _needsIndex && _searchResults) {
        final offline = _offline!;
        while (ok && _hasMore && widget.active && _debounce?.isActive != true) {
          final rows = service.history;
          if (rows.skip(checked).any((row) => offline.hasEpisode(row) != (_scope == AnimeHistoryScope.online))) break;
          checked = rows.length;
          appending = true;
          ok = await service.loadMoreHistory();
          if (!current()) return false;
        }
      }
      return ok;
    } catch (error, stack) {
      campusLog('[Anime] action=history_filter errorType=${error.runtimeType}\n$stack');
      return false;
    } finally {
      if (mounted && ticket == _queryTicket) {
        setState(() {
          _readingSearch = false;
          if (!current()) return;
          if (ok) {
            _previousResults = service.history;
          } else if (appending && service.failedAppendHistory) {
            _searchFailure = AnimeShelfFailure.append;
            _previousResults = service.history;
          } else {
            _searchFailure = _previousResults.isEmpty ? AnimeShelfFailure.initial : AnimeShelfFailure.refresh;
          }
        });
      }
    }
  }

  void _exitSearch() {
    if (!_searching) return;
    _queryTicket++;
    _debounce?.cancel();
    _focus.unfocus();
    setState(() {
      _searching = false;
      _readingSearch = false;
      _input = _keyword = '';
      _previousResults = const [];
      _searchFailure = null;
      _query.clear();
    });
    if (service.historyKeyword.isNotEmpty) unawaited(service.searchHistory(''));
    if (_shelfDirty && _downloadRefresh?.isActive == true) unawaited(_recheckDownloads());
  }

  void _selectScope(AnimeHistoryScope scope) {
    if (scope == _scope || _selecting || _busy) return;
    setState(() => _scope = scope);
    if (_needsIndex) {
      unawaited(service.recheckHistory(scope));
    } else if (!_shelf.loading && !_shelf.failed && _shelf.items.length <= AnimeShelf.pageSize) {
      unawaited(_shelf.reload());
    }
  }

  void _updateSelection(VoidCallback change) {
    final wasSelecting = _selecting;
    setState(change);
    if (wasSelecting && !_selecting || widget.active && _selecting) {
      widget.host?.setReplacement(_selecting ? _batchBar() : null);
    }
  }

  void _leaveSelection() => _updateSelection(() {
    _selecting = false;
    _selected.clear();
  });

  void _toggle([AnimeWatchProgress? row]) {
    if (_busy || _reading || _failed && !_failedAppend) return;
    _debounce?.cancel();
    _focus.unfocus();
    _updateSelection(() {
      _selecting = true;
      if (row != null && _selected.remove(_key(row)) == null) _selected[_key(row)] = row;
    });
  }

  Future<void> _selectAll({bool invert = false}) async {
    if (!_selecting || _busy || _reading || _failed) return;
    if (!invert && _allSelected) {
      _updateSelection(_selected.clear);
      return;
    }
    // 全选和反选独占游标。只有整个查询范围补齐，才一次替换组合键集合。
    final generation = service.dataGeneration;
    final revision = service.historyRevision;
    final onlyDownloaded = service.onlyDownloaded;
    bool current() => mounted && _selecting && widget.active && generation == service.dataGeneration &&
        revision == service.historyRevision && onlyDownloaded == service.onlyDownloaded;
    _updateSelection(() => _working = invert ? _Batch.invert : _Batch.selectAll);
    var complete = true;
    while (current() && _hasMore) {
      if (!await _next()) {
        complete = false;
        break;
      }
    }
    if (!mounted) return;
    _updateSelection(() {
      _working = null;
      if (!complete || !current() || _reading || _failed) return;
      final next = {
        for (final row in _rows)
          if (!invert || !_selected.containsKey(_key(row))) _key(row): row,
      };
      _selected
        ..clear()
        ..addAll(next);
    });
    if (!complete && current()) showCampusToast(context, '读取历史失败，已保留原选择');
  }

  Future<void> _follow(Iterable<AnimeWatchProgress> rows) async {
    if (_busy || _reading || rows.isEmpty) return;
    final generation = service.dataGeneration;
    _updateSelection(() => _working = _Batch.follow);
    final result = await service.addHistoryFollows(rows);
    if (!mounted) return;
    _updateSelection(() {
      _working = null;
      if (result.failed == 0 && generation == service.dataGeneration) {
        _selected.clear();
        _selecting = false;
      }
    });
    if (generation != service.dataGeneration) return;
    showCampusToast(context, [
      if (result.added > 0) '已加入追番 ${result.added} 部',
      if (result.skipped > 0) '跳过 ${result.skipped} 部',
      if (result.failed > 0) '加入追番失败 ${result.failed} 部',
    ].join('，'));
  }

  CampusBatchBar _batchBar() => CampusBatchBar(
    count: _selected.length,
    actions: [
      CampusBatchButton(
        icon: CampusIcons.follow,
        busy: _working == _Batch.follow,
        label: '加入追番',
        onTap: _selected.isEmpty || _busy || _reading ? null : () => _follow(_selected.values),
      ),
      CampusBatchButton(
        icon: CampusIcons.delete,
        busy: _working == _Batch.delete,
        label: '删除记录',
        onTap: _selected.isEmpty || _busy || _reading ? null : () => _remove(_selected.values.toList()),
        destructive: true,
      ),
    ],
  );

  Future<void> _menu(BuildContext anchor) async {
    if (_busy || _emptyHistory) return;
    final generation = service.dataGeneration;
    final action = await showCampusMenu<_Batch>(
      anchor,
      items: [
        if (_rows.isNotEmpty)
          const CampusMenuItem(value: _Batch.selectAll, label: '批量选择', icon: CampusIcons.selectMultiple),
        const CampusMenuItem(value: _Batch.clear, label: '清空历史', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (!mounted || _busy || generation != service.dataGeneration || _emptyHistory) return;
    if (action == _Batch.selectAll) {
      _toggle();
    } else if (action == _Batch.clear) {
      await _clear();
    }
  }

  Future<void> _clear() async {
    if (_busy || _emptyHistory) return;
    final generation = service.dataGeneration;
    final confirmed = await showCampusConfirm(
      context,
      title: '清空全部观看历史？',
      message: '将删除所有动漫的观看进度，追番状态保留。',
      action: '清空',
      destructive: true,
    );
    if (!confirmed || !mounted || _busy || generation != service.dataGeneration) return;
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
    if (_busy || _selecting && _reading || rows.isEmpty) return;
    final generation = service.dataGeneration;
    final onlyDownloaded = service.onlyDownloaded;
    final confirmed = await showCampusConfirm(
      context,
      title: title == null ? '删除 ${rows.length} 条历史？' : '删除这部番的全部记录？',
      message: title == null ? '将删除所选分集的观看进度，追番状态保留。' : '将删除「$title」的 ${rows.length} 条观看记录，追番状态保留。',
      action: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted || _busy || _reading || generation != service.dataGeneration ||
        onlyDownloaded != service.onlyDownloaded || title == null && !_selecting) {
      return;
    }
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

  Future<void> _resume(AnimeWatchProgress row, {required bool wasDownloaded}) async {
    if (_busy || _reading || _selecting) return;
    _focus.unfocus();
    final bool downloaded;
    try {
      downloaded = service.currentOfflineIndex().hasEpisode(row);
    } catch (error, stack) {
      _downloadError(error, stack);
      showCampusToast(context, '无法核对离线成品');
      return;
    }
    if (!downloaded && (_scope == AnimeHistoryScope.offline || service.onlyDownloaded || wasDownloaded)) {
      showCampusToast(context, '离线成品已移除');
      await _recheckDownloads();
      return;
    }
    if (row.subject != null && !downloaded && _sources?.contains(row.sourceId) == false) {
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

  Widget _row(BuildContext context, AnimeWatchProgress row, AnimeFollowStatus? status) {
    final subject = row.subject;
    // 追加时同时关掉点按和长按，否则长按可能落到续播，回读会冲掉失败游标。
    final enabled = !_busy && !_reading && (service.historyKeyword == _keyword || !_searchResults);
    final downloaded = _offline?.hasEpisode(row) == true;
    final removed = row.sourceId.isNotEmpty && _sources?.contains(row.sourceId) == false;
    return AnimeHistoryRow(
      progress: row,
      source: downloaded ? '已下载' : removed ? '番源已移除' : '',
      opening: _opening == _key(row),
      selected: _selecting ? _selected.containsKey(_key(row)) : null,
      onTap: !enabled
          ? null
          : _selecting
          ? () => _toggle(row)
          : () => _resume(row, wasDownloaded: downloaded),
      onSelect: enabled ? () => _toggle(row) : null,
      onDetail: enabled && subject != null ? () => AnimeRoutes.detail(context, service, subject) : null,
      onSources: enabled && subject != null ? () => _sourcesFor(row) : null,
      onFollow: enabled && subject != null && status == AnimeFollowStatus.none ? () => _follow([row]) : null,
      onDelete: enabled ? () => deleteAnimeHistoryRow(context, service, row) : null,
      onDeleteSeries: enabled ? () => _removeSeries(row) : null,
    );
  }

  Widget _days(BuildContext context, List<AnimeWatchProgress> rows, Map<String, AnimeFollowStatus> statuses) {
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
                          _row(context, row, statuses[row.subjectId]),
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
    if (_emptyHistory) {
      return const CampusIllustratedEmpty(
        icon: CampusIcons.history,
        title: '还没有观看记录',
        subtitle: '看过的番会按日期排在这里',
      );
    }
    return CampusActivityEmpty(
      icon: CampusIcons.history,
      title: _searchResults
          ? '没有匹配的历史'
          : _scope == AnimeHistoryScope.online
          ? '没有在线观看记录'
          : '没有离线观看记录',
    );
  }

  Widget _list(BuildContext context, List<AnimeWatchProgress> rows) => AnimeSkeleton.rows(
    label: '正在加载观看历史',
    height: 96,
    loading: _loading && rows.isEmpty,
    child: CampusScrollFade(
      bottom: MediaQuery.paddingOf(context).bottom,
      child: CustomScrollView(
        key: PageStorageKey(('anime-history', _scope, _searching, _searchRevision)),
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          if (!_selecting && !_failedAppend) CampusRefreshControl(onRefresh: _refresh),
          if (_failed && !_failedAppend)
            SliverToBoxAdapter(
              child: CampusLoadError(message: '读取历史失败', onRetry: _refresh),
            )
          else if (rows.isEmpty && !_hasMore)
            SliverPadding(
              padding: campusScrollPadding(context, EdgeInsets.zero),
              sliver: SliverFillRemaining(hasScrollBody: false, child: _empty()),
            ),
          if (rows.isNotEmpty)
            AnimeFollowBadges(
              service: service,
              subjects: rows.map((row) => row.subject).whereType<AnimeSubject>(),
              builder: (context, statuses) => _days(context, rows, statuses),
            ),
          if (_hasMore || _failedAppend)
            SliverToBoxAdapter(
              child: AnimePageFooter(
                loading: _loading,
                failedAppend: _failedAppend,
                onRetry: _busy || _reading ? null : _next,
              ),
            ),
          if (rows.isNotEmpty || _failed) const CampusScrollTail(),
        ],
      ),
    ),
  );

  PreferredSizeWidget _bar(bool empty) {
    if (_selecting) {
      final disabled = _busy || _reading || _failed;
      return CampusModuleBar(
        closing: true,
        title: Text('已选 ${_selected.length} 集', maxLines: 1, overflow: TextOverflow.ellipsis),
        onBack: _leaveSelection,
        actions: [
          CampusGlassCircleButton(
            label: _allSelected ? '取消全选' : '全选',
            size: 44,
            busy: _working == _Batch.selectAll,
            icon: const CampusIcon(CampusIcons.success),
            onPressed: disabled ? null : _selectAll,
          ),
          CampusGlassCircleButton(
            label: '反选',
            size: 44,
            busy: _working == _Batch.invert,
            icon: const CampusIcon(CampusIcons.invertSelection),
            onPressed: disabled ? null : () => _selectAll(invert: true),
          ),
        ],
      );
    }
    return CampusModuleBar(
      title: AnimeSectionTitle(host: widget.host),
      incognito: service.settings.incognito,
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
        if (!empty)
          CampusGlassCircleButton(
            label: '搜索历史',
            size: 44,
            onPressed: _busy ? null : () => setState(() => _searching = true),
            icon: const CampusIcon(CampusIcons.search),
          ),
        CampusMenuButton(
          label: '历史操作',
          busy: _working == _Batch.clear,
          onOpen: _busy || empty || _reading ? null : _menu,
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
          appBar: _bar(_emptyHistory),
          bottomNavigationBar: _selecting && widget.host == null
              ? CampusToastAnchor(child: SafeArea(child: _batchBar()))
              : null,
          body: SafeArea(
            bottom: false,
            child: AnimeModeStrip(
              service: service,
              child: AnimeContent(
                width: AnimeWidth.list,
                child: Column(
                  children: [
                    if (!_searching && !_emptyHistory)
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
                          onSelected: _busy || _selecting ? null : _selectScope,
                        ),
                      ),
                    Expanded(child: _list(context, rows)),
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
