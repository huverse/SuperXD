import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_add_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_filter_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_group_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_restore_guide.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_share_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

enum _Menu { select, add, bangumi, webDav, share }

enum _Batch { selectAll, invert, status, watched, group, remove }

final _states = <AnimeFollowStatus?>[null, ...animeFollowIcons.keys];

class AnimeFollowView extends StatefulWidget {
  const AnimeFollowView({super.key, required this.service, this.host, this.target, this.active = true});

  final AnimeService service;
  final AnimeSectionHost? host;
  final bool active;
  final ValueListenable<AnimeFollowStatus?>? target;

  @override
  State<AnimeFollowView> createState() => _AnimeFollowViewState();
}

class _AnimeFollowViewState extends State<AnimeFollowView>
    with SingleTickerProviderStateMixin
    implements AnimeSectionHandle {
  late final _layoutFade = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 120),
    reverseDuration: const Duration(milliseconds: 80),
  );
  AnimeService get service => widget.service;
  late int _index = _states.indexOf(widget.target?.value);
  int? _animatingTo;
  late final _pages = PageController(initialPage: _index);
  final _scrolls = List.generate(_states.length, (_) => ScrollController());
  final _searchScroll = ScrollController();
  final _search = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  bool _searching = false;
  bool _querying = false;
  String _input = '';
  String _keyword = '';
  AnimeShelfFailure? _searchFailure;
  int _searchRevision = 0;
  late int _followRevision;
  int? _queryGeneration;
  (int, String)? _pendingMatch;
  AnimeOfflineIndex? _offline;
  List<AnimeFollowRecord> _results = const [];
  bool _selecting = false;
  _Batch? _working;
  final _selected = <String, AnimeFollowRecord>{};
  final _statusAnchor = GlobalKey();
  final _contentKeys = List.generate(_states.length + 1, (_) => GlobalKey());
  final _loaded = <int>{};
  late AnimeFollowFilter _filter;
  late bool _onlyDownloaded;
  int? _matchCount;

  AnimeFollowLayout get _layout => service.settings.followLayout;
  AnimeShelf<AnimeFollowRecord> get _shelf => service.followShelf(_states[_index]);
  ScrollController get _scroll => _searching ? _searchScroll : _scrolls[_index];
  List<AnimeFollowRecord> get _rows => _searching ? _results : _shelf.items;
  bool get _hasMore => _searching ? service.hasMoreFollows : _shelf.hasMore;
  bool get _loading => _searching ? _querying || service.loadingFollows : _shelf.loading;
  bool get _failed => _searching ? _searchFailure != null : _shelf.failed;
  bool get _failedAppend => _searching ? _searchFailure == AnimeShelfFailure.append : _shelf.failedAppend;
  bool get _canRead =>
      widget.active && !service.busy && _working == null && !_loading && _debounce?.isActive != true;
  bool get _allSelected => _selected.isNotEmpty && !_hasMore && _selected.length == _rows.length;
  bool get _canAct => _selecting && _selected.isNotEmpty && _canRead;
  List<String> get _filters => [
    ...animeFollowFilterLabels(service.followFilter),
    if (service.onlyDownloaded && !service.followFilter.offlineOnly) '已下载',
  ];

  @override
  void initState() {
    super.initState();
    _onlyDownloaded = service.onlyDownloaded;
    _filter = service.followFilter;
    _followRevision = service.followRevision;
    for (final scroll in [..._scrolls, _searchScroll]) {
      scroll.addListener(() => _maybeMore(scroll));
    }
    service.addListener(_serviceChanged);
    _search.addListener(_changedSearch);
    widget.target?.addListener(_targetChanged);
    _readPage(_index);
  }

  @override
  void didUpdateWidget(AnimeFollowView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _resumeMatch();
    if (oldWidget.target != widget.target) {
      oldWidget.target?.removeListener(_targetChanged);
      widget.target?.addListener(_targetChanged);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    service.removeListener(_serviceChanged);
    widget.target?.removeListener(_targetChanged);
    _search.dispose();
    _focus.dispose();
    _layoutFade.dispose();
    _pages.dispose();
    for (final scroll in [..._scrolls, _searchScroll]) {
      scroll.dispose();
    }
    super.dispose();
  }

  @override
  bool handleBack() {
    if (_selecting) {
      _leaveSelection();
      return true;
    }
    if (_searching) {
      _exitSearch();
      return true;
    }
    return false;
  }

  @override
  void scrollToTop() => animeScrollToTop(_scroll);

  // 首批可能在隐藏栏读完，也可能在批量移出后变空。锁未释放时保留本次查询，等通知再试。
  void _resumeMatch() {
    final pending = _pendingMatch;
    if (pending == null || !_canRead || _selecting) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pendingMatch != pending || !_canRead || _selecting) return;
      _pendingMatch = null;
      if (_searching && pending == (_searchRevision, _keyword) && _input == _keyword &&
          service.followKeyword == _keyword && _queryGeneration == service.dataGeneration &&
          _results.isEmpty && _hasMore && !_failed && !service.failedAppendFollows) {
        unawaited(_append());
      }
    });
  }

  void _updateResults() {
    _results = _searchRows();
    _searchFailure = null;
    _pendingMatch = _results.isEmpty && _hasMore ? (_searchRevision, _keyword) : null;
  }

  void _serviceChanged() {
    if (_followRevision != service.followRevision) {
      _followRevision = service.followRevision;
      if (_searching && !_querying && _input == _keyword && _queryGeneration == service.dataGeneration &&
          service.followKeyword == _keyword && !service.loadingFollows && !service.failedAppendFollows) {
        setState(() {
          _updateResults();
          _matchCount = null;
        });
      }
    }
    _resumeMatch();
    final changed = service.onlyDownloaded != _onlyDownloaded;
    if (!changed && _filter == service.followFilter) return;
    _onlyDownloaded = service.onlyDownloaded;
    _filter = service.followFilter;
    if (_selecting) {
      // 模式条在多选期间仍可关闭。旧范围中的选择不能随筛选变化继续执行。
      _selection(() {
        _selecting = false;
        _selected.clear();
        if (_working == _Batch.selectAll || _working == _Batch.invert) _working = null;
      });
    }
    if (_searching && changed) {
      // 可能从其他栏切换了会话开关。新索引准备好前，不展示上一次的未筛选结果。
      _results = const [];
      _matchCount = null;
      unawaited(_query(_search.text));
    }
  }

  bool get _emptyLibrary =>
      service.stats.followCount == 0 && service.follows.isEmpty && service.followCounts[null] == 0;

  void _readPage(int index) {
    if (_emptyLibrary) {
      _loaded.add(index);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || index != _index || _searching) return;
      _loaded.add(index);
      final shelf = _shelf;
      // 多页内容由工作区写入后整批回读。切回时不能丢弃已翻过的页与定位。
      if (!shelf.loading && !shelf.failed && shelf.items.length <= AnimeShelf.pageSize) {
        unawaited(shelf.reload());
      }
    });
  }

  void _targetChanged() {
    if (_selecting) return;
    final index = _states.indexOf(widget.target?.value);
    if (_searching) {
      _exitSearch(target: index);
    } else if (_pages.hasClients) {
      _pages.jumpToPage(index);
    }
  }

  void _go(AnimeFollowStatus? value) {
    if (!widget.active || _selecting || !_pages.hasClients) return;
    final next = _states.indexOf(value);
    if (next == _index) return;
    if (!CampusMotion.allowed(context)) {
      _animatingTo = null;
      _pages.jumpToPage(next);
    } else {
      final delta = next - _index;
      _animatingTo = next;
      if (delta.abs() > 2) _pages.jumpToPage(next - delta.sign);
      unawaited(
        _pages
            .animateToPage(next, duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic)
            .whenComplete(() {
              if (mounted && _animatingTo == next) _animatingTo = null;
            }),
      );
    }
  }

  void _enterSearch() {
    setState(() {
      _searching = true;
      _results = const [];
    });
    unawaited(_query(''));
  }

  void _exitSearch({int? target}) {
    if (!_searching) return;
    _searching = false;
    _pendingMatch = null;
    _searchRevision++;
    _debounce?.cancel();
    _focus.unfocus();
    _search.clear();
    if (service.followKeyword.isNotEmpty) unawaited(service.searchFollows(''));
    setState(() {
      _results = const [];
      _searchFailure = null;
      _input = _keyword = '';
      _querying = false;
      _offline = null;
      if (target != null) _index = target;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pages.hasClients) _pages.jumpToPage(_index);
    });
    if (target != null) _readPage(target);
  }

  void _changedSearch() {
    if (!_searching || _selecting) return;
    final query = _search.text.trim();
    if (query == _input) return;
    // 防抖期间也作废上一次的下载索引与计数，避免改回上一个词时误用旧回执。
    _searchRevision++;
    _pendingMatch = null;
    _input = query;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _query(query));
  }

  void _maybeMore(ScrollController scroll) {
    if (scroll != _scroll || !_canRead || _failed || !_hasMore || _animatingTo != null) return;
    if (animeShouldAppend(context, scroll)) unawaited(_append());
  }

  Future<void> _append() async {
    if (!_canRead || !_hasMore) return;
    final pending = _searching ? _query(_search.text, append: true) : _shelf.more();
    if (_selecting) _selection(() {});
    await pending;
    if (mounted && _selecting) _selection(() {});
  }

  Future<void> _query(String input, {bool append = false}) async {
    if (!_searching || (append ? !_canRead : _selecting)) return;
    _debounce?.cancel();
    // 先挡住 jumpTo 和下载索引回读引发的滚动事件。追加沿用首批的成品索引和计数代次。
    setState(() {
      _querying = true;
      _pendingMatch = null;
      _searchFailure = null;
      if (!append) {
        _searchRevision++;
        _matchCount = null;
        if (input.trim() != _keyword) _results = const [];
        _input = _keyword = input.trim();
        _queryGeneration = service.dataGeneration;
      }
    });
    if (!append && _searchScroll.hasClients && _searchScroll.offset != 0) _searchScroll.jumpTo(0);
    final ticket = _searchRevision;
    final generation = service.dataGeneration;
    bool current() => mounted && ticket == _searchRevision && generation == service.dataGeneration;
    var ok = false;
    var appending = append;
    try {
      if (!append) {
        final offline = service.onlyDownloaded ? await animeOfflineIndex(service) : null;
        if (!current()) return;
        _offline = offline;
      }
      ok = append ? await service.loadMoreFollows() : await service.searchFollows(_keyword);
      if (!current()) return;
      // 离线过滤可能整页无命中。按原始偏移跳过空页，首个命中即停止。
      final offline = _offline;
      if (offline != null && (!append || _results.isEmpty)) {
        var checked = 0;
        while (ok && service.hasMoreFollows && widget.active && !service.busy && _debounce?.isActive != true) {
          final page = service.follows;
          if (page.skip(checked).any((row) => offline.hasSubject(row.subjectId))) break;
          checked = page.length;
          appending = true;
          ok = await service.loadMoreFollows();
          if (!current()) return;
        }
      }
    } catch (error, stack) {
      ok = false;
      campusLog('[Anime] action=follow_offline errorType=${error.runtimeType}\n$stack');
    }
    if (!current()) return;
    setState(() {
      _querying = false;
      if (ok) {
        _updateResults();
      } else if (appending && service.failedAppendFollows) {
        _searchFailure = AnimeShelfFailure.append;
      } else {
        _searchFailure = _results.isEmpty ? AnimeShelfFailure.initial : AnimeShelfFailure.refresh;
      }
    });
    _resumeMatch();
    if (ok && !append && service.hasMoreFollows) await _countSearch(ticket);
  }

  Future<void> _countSearch(int ticket) async {
    // 现有聚合只支持按状态计数。关键词检索分批只计余下命中数，不把整库塞入页面。
    final keyword = _keyword;
    final generation = service.dataGeneration;
    final revision = service.followRevision;
    if (keyword.isEmpty && _offline == null) {
      setState(() => _matchCount = service.stats.followCount);
      return;
    }
    var count = _results.length;
    final offline = _offline;
    const batch = 128;
    try {
      for (var offset = service.follows.length; offset < service.stats.followCount; offset += batch) {
        final rows = await service.workspace.listFollows(
          AnimeFollowQuery(keyword: keyword, offset: offset, limit: batch, sort: service.settings.followSort),
        );
        if (!mounted ||
            ticket != _searchRevision ||
            service.dataGeneration != generation ||
            revision != service.followRevision ||
            !service.hasMoreFollows) {
          return;
        }
        count += offline == null ? rows.length : rows.where((row) => offline.hasSubject(row.subjectId)).length;
        if (rows.length < batch) break;
      }
      setState(() => _matchCount = count);
    } catch (error, stack) {
      campusLog('[Anime] action=count_follow_matches errorType=${error.runtimeType}\n$stack');
    }
  }

  List<AnimeFollowRecord> _searchRows() => [
    for (final row in service.follows)
      if (!service.onlyDownloaded || _offline?.hasSubject(row.subjectId) == true) row,
  ];

  void _selection(VoidCallback change) {
    final wasSelecting = _selecting;
    setState(change);
    if (widget.active || wasSelecting) widget.host?.setReplacement(_selecting ? _batchBar() : null);
  }

  void _startSelection([AnimeFollowRecord? row]) {
    if (!_canRead || _failed && !_failedAppend) return;
    if (!_searching && (!_loaded.contains(_index) || _animatingTo != null)) return;
    if (!_searching && _pages.hasClients && _pages.position.isScrollingNotifier.value) return;
    _focus.unfocus();
    _debounce?.cancel();
    _selection(() {
      _selecting = true;
      if (row != null) _selected[row.subjectId] = row;
    });
  }

  void _toggle(AnimeFollowRecord row) {
    if (!_selecting || !_canRead) return;
    _selection(() {
      if (_selected.remove(row.subjectId) == null) {
        _selected[row.subjectId] = row;
      }
    });
  }

  void _leaveSelection() {
    if (_working != null || !_selecting) return;
    _selection(() {
      _selecting = false;
      _selected.clear();
    });
    if (_searching) _changedSearch();
    _resumeMatch();
  }

  Future<void> _selectAll({bool invert = false}) async {
    if (!_selecting || !_canRead || _failed) return;
    if (!invert && _allSelected) {
      _selection(_selected.clear);
      return;
    }
    final revision = _searchRevision;
    final generation = service.dataGeneration;
    final follows = service.followRevision;
    final action = invert ? _Batch.invert : _Batch.selectAll;
    _selection(() => _working = action);
    // 只在所有页均成功且查询仍有效时替换选择。中断后保留原选区，失败页交给页尾重试。
    while (_hasMore) {
      final ok = _searching ? await service.loadMoreFollows() : await _shelf.more();
      if (!mounted || !_selecting || _working != action) return;
      if (revision != _searchRevision ||
          generation != service.dataGeneration ||
          follows != service.followRevision ||
          !widget.active) {
        _selection(() => _working = null);
        return;
      }
      if (!ok) {
        _selection(() {
          _working = null;
          if (_searching) {
            _results = _searchRows();
            _searchFailure = AnimeShelfFailure.append;
          }
        });
        showCampusToast(context, '读取追番失败，未更改选择');
        return;
      }
    }
    _selection(() {
      _working = null;
      if (_searching) _results = _searchRows();
      final next = {
        for (final row in _rows)
          if (!invert || !_selected.containsKey(row.subjectId)) row.subjectId: row,
      };
      _selected
        ..clear()
        ..addAll(next);
    });
  }

  Future<void> _chooseStatus() async {
    if (!_canAct) return;
    final single = _selected.values.singleOrNull;
    final choice = await showCampusMenu<Object>(
      _statusAnchor.currentContext!,
      selected: single?.status,
      items: [
        for (final status in animeFollowIcons.keys)
          CampusMenuItem(value: status, label: status.label, icon: status.icon),
        if (single != null && single.subjectId.startsWith('local:'))
          const CampusMenuItem(value: 'rename', label: '修改番名', icon: CampusIcons.edit),
      ],
    );
    if (!mounted || !_canAct || choice == null) return;
    if (choice == 'rename') {
      final saved = await AnimeFollowAddSheet.show(context, service, existing: single);
      if (saved && mounted) {
        if (_searching) _results = _searchRows();
        _leaveSelection();
      }
    } else if (choice is AnimeFollowStatus) {
      await _apply(_Batch.status, status: choice);
    }
  }

  Future<void> _chooseGroup() async {
    if (!_canAct) return;
    final group = await AnimeFollowGroupSheet.pick(context, service);
    if (mounted && group != null) await _apply(_Batch.group, group: group);
  }

  Future<void> _remove() async {
    if (!_canAct) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '移出追番？',
      message: '移出 ${_selected.length} 部，观看记录会保留。个人评价和标签会一并移除。',
      action: '移除',
      destructive: true,
    );
    if (confirmed && mounted) await _apply(_Batch.remove);
  }

  Future<void> _apply(_Batch action, {AnimeFollowStatus? status, String? group}) async {
    if (!_canAct) return;
    _selection(() => _working = status == AnimeFollowStatus.watched ? _Batch.watched : action);
    final ids = _selected.keys.toSet();
    final removing = action == _Batch.remove;
    final result = removing
        ? await service.removeFollows(ids)
        : await service.updateFollows(ids, (row) => row.copyWith(status: status, customGroup: group));
    if (!mounted) return;
    // 批量端口只有数量。混合结果只复核刚才选中的编号，保留未生效条目供重试。
    if (result.failed > 0 && result.done > 0) {
      try {
        if (group != null) {
          // 成功移出当前分组后，条目不在本页，不能用旧的搜索结果推断是否写入。
          for (final id in ids) {
            final current = await service.workspace.loadFollow(id);
            if (!mounted) return;
            if (current?.customGroup == group) _selected.remove(id);
          }
        } else {
          final current = await service.workspace.loadFollowStatuses(ids);
          if (!mounted) return;
          _selected.removeWhere((id, _) => removing ? !current.containsKey(id) : current[id] == status);
        }
      } catch (error, stack) {
        campusLog('[Anime] action=verify_follow_batch errorType=${error.runtimeType}\n$stack');
      }
    }
    if (!mounted) return;
    final done = removing ? '已移出' : '已更新';
    final failed = result.failed > 0 ? '，${result.failed} 部失败' : '';
    showCampusToast(context, '$done ${result.done} 部$failed');
    _working = null;
    if (result.failed == 0 || _selected.isEmpty) {
      _leaveSelection();
    } else {
      _selection(() {});
    }
  }

  // [人工决策-2026-12-30 23:25:11] 追番固定五格，历史两格。看过只改追番状态，保留实际播放位置。
  CampusBatchBar _batchBar() => CampusBatchBar(
    count: _selected.length,
    actions: [
      CampusBatchButton(
        key: _statusAnchor,
        icon: CampusIcons.arrange,
        label: '状态',
        busy: _working == _Batch.status,
        onTap: _canAct ? _chooseStatus : null,
      ),
      CampusBatchButton(
        icon: CampusIcons.check,
        label: '看过',
        busy: _working == _Batch.watched,
        onTap: _canAct && _selected.values.any((row) => row.status != AnimeFollowStatus.watched)
            ? () => _apply(_Batch.status, status: AnimeFollowStatus.watched)
            : null,
      ),
      CampusBatchButton(
        icon: CampusIcons.folder,
        label: '分组',
        busy: _working == _Batch.group,
        onTap: _canAct ? _chooseGroup : null,
      ),
      CampusBatchButton(
        icon: CampusIcons.share,
        label: '分享',
        onTap: _canAct && _selected.values.any((row) => (row.subject?.bangumiId ?? 0) > 0)
            ? () => showAnimeWatchListSheet(context, service, selected: _selected.values)
            : null,
      ),
      CampusBatchButton(
        icon: CampusIcons.delete,
        label: '移出追番',
        compact: '移出',
        destructive: true,
        busy: _working == _Batch.remove,
        onTap: _canAct ? _remove : null,
      ),
    ],
  );

  Future<void> _add() async {
    final saved = await AnimeFollowAddSheet.show(context, service);
    if (saved && mounted) _go(null);
  }

  Future<void> _menu(BuildContext anchor) async {
    final action = await showCampusMenu(
      anchor,
      items: const [
        CampusMenuItem(value: _Menu.select, label: '选择多部', icon: CampusIcons.selectMultiple),
        CampusMenuItem(value: _Menu.add, label: '手动添加', icon: CampusIcons.add),
        CampusMenuItem(value: _Menu.bangumi, label: '同步 Bangumi', icon: CampusIcons.sync),
        CampusMenuItem(value: _Menu.webDav, label: 'WebDAV 同步', icon: CampusIcons.download),
        CampusMenuItem(value: _Menu.share, label: '分享番单', icon: CampusIcons.share),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _Menu.select:
        _startSelection();
      case _Menu.add:
        await _add();
      case _Menu.bangumi:
        await AnimeRoutes.sync(context, service);
      case _Menu.webDav:
        await AnimeRoutes.sync(context, service, tab: AnimeSyncTab.webDav);
      case _Menu.share:
        await showAnimeWatchListSheet(context, service);
    }
  }

  Future<void> _clearFilters() async {
    if (service.onlyDownloaded) {
      if (widget.host case final host?) {
        host.setOnlyDownloaded(false);
      } else {
        service.setOnlyDownloaded(false);
      }
    }
    if (!await service.setFollowFilter(kEmptyAnimeFollowFilter) && mounted) {
      showCampusToast(context, '清除筛选失败');
    }
  }

  CampusModuleBar _bar(BuildContext context) {
    if (_selecting) {
      return CampusModuleBar(
        closing: true,
        title: Text(
          '已选 ${_selected.length} 部',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
        ),
        onBack: _leaveSelection,
        actions: [
          CampusGlassCircleButton(
            size: 44,
            label: _allSelected ? '取消全选' : '全选',
            active: _allSelected,
            busy: _working == _Batch.selectAll,
            onPressed: _canRead && !_failed ? _selectAll : null,
            icon: const CampusIcon(CampusIcons.success),
          ),
          CampusGlassCircleButton(
            size: 44,
            label: '反选',
            busy: _working == _Batch.invert,
            onPressed: _canRead && !_failed ? () => _selectAll(invert: true) : null,
            icon: const CampusIcon(CampusIcons.invertSelection),
          ),
        ],
      );
    }
    return CampusModuleBar(
      title: AnimeSectionTitle(host: widget.host),
      incognito: service.settings.incognito,
      search: _searching
          ? CampusBarSearch(
              controller: _search,
              focusNode: _focus,
              hint: '搜索追番',
              onSubmitted: _query,
              onExit: handleBack,
            )
          : null,
      actions: [
        CampusGlassCircleButton(
          label: '搜索追番',
          size: 44,
          icon: const CampusIcon(CampusIcons.search),
          onPressed: _enterSearch,
        ),
        CampusGlassCircleButton(
          label: '排序与分组',
          size: 44,
          icon: const CampusIcon(CampusIcons.filter),
          active: _filters.isNotEmpty,
          onPressed: () => AnimeFollowFilterSheet.show(context, service, records: _rows),
        ),
        CampusMenuButton(label: '更多操作', onOpen: _menu),
      ],
    );
  }

  Future<void> _layoutMenu(BuildContext anchor) async {
    final layout = await showCampusMenu(
      anchor,
      selected: _layout,
      items: const [
        CampusMenuItem(value: AnimeFollowLayout.grid, label: '网格', icon: CampusIcons.gridView),
        CampusMenuItem(value: AnimeFollowLayout.list, label: '列表', icon: CampusIcons.dailySchedule),
        CampusMenuItem(value: AnimeFollowLayout.cover, label: '纯封面', icon: CampusIcons.coverView),
      ],
    );
    if (mounted && layout != null && layout != _layout) {
      await _switchLayout(layout);
    }
  }

  Future<void> _switchLayout(AnimeFollowLayout next) async {
    if (service.busy || _layoutFade.isAnimating) return;
    final animate = CampusMotion.allowed(context);
    if (animate) {
      try {
        await _layoutFade.reverse().orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (!mounted) return;
    final scroll = _scroll;
    final first = _visibleItem();
    final saved = await service.setFollowLayout(next);
    if (!mounted) return;
    if (animate) _layoutFade.forward();
    if (!saved) {
      showCampusToast(context, '切换布局失败，重试');
      return;
    }
    setState(() {});
    if (first <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll == _scroll && scroll.hasClients) {
        _restoreItem(first);
      }
    });
  }

  RenderSliverMultiBoxAdaptor? _itemsSliver() {
    RenderSliverMultiBoxAdaptor? found;
    void visit(RenderObject object) {
      if (object is RenderSliverMultiBoxAdaptor) {
        found = object;
      } else if (found == null) {
        object.visitChildren(visit);
      }
    }

    final root = _contentKeys[_searching ? _states.length : _index].currentContext?.findRenderObject();
    if (root != null) visit(root);
    return found;
  }

  int _visibleItem() {
    final sliver = _itemsSliver();
    if (sliver == null || !_scroll.hasClients || _scroll.offset <= 0) return 0;
    var child = sliver.firstChild;
    while (child != null) {
      if (sliver.childMainAxisPosition(child) + child.size.height > 0) {
        return sliver.indexOf(child);
      }
      child = sliver.childAfter(child);
    }
    return 0;
  }

  void _restoreItem(int index, [int attempts = 3]) {
    final sliver = _itemsSliver();
    if (sliver == null || !_scroll.hasClients || sliver.firstChild == null) {
      return;
    }
    var child = sliver.firstChild;
    while (child != null && sliver.indexOf(child) < index) {
      child = sliver.childAfter(child);
    }
    final present = child != null && sliver.indexOf(child) == index;
    final position = _scroll.position;
    final target = present
        ? position.pixels + sliver.childMainAxisPosition(child)
        : sliver.constraints.precedingScrollExtent + (sliver.geometry!.scrollExtent * index / _rows.length);
    _scroll.jumpTo(target.clamp(0.0, position.maxScrollExtent));
    if (!present && attempts > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && index < _rows.length) _restoreItem(index, attempts - 1);
      });
    }
  }

  Widget _statusBar(BuildContext context, AnimeFollowStatus? status) {
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(
      color: CampusPalette.of(context).onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final icon = switch (_layout) {
      AnimeFollowLayout.grid => CampusIcons.gridView,
      AnimeFollowLayout.list => CampusIcons.dailySchedule,
      AnimeFollowLayout.cover => CampusIcons.coverView,
    };
    final filters = _filters;
    final count = service.followCounts[status] ?? 0;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: CampusGap.large, end: CampusGap.small),
      child: Row(
        children: [
          Expanded(
            child: _searching
                ? Text(
                    service.hasMoreFollows && _matchCount == null
                        ? '在全部追番中找到至少 ${_results.length} 部'
                        : '在全部追番中找到 ${service.hasMoreFollows ? _matchCount : _results.length} 部',
                    style: style,
                  )
                : LayoutBuilder(
                    builder: (context, bounds) {
                      final summary = filters.isEmpty
                          ? animeFollowSortLabel(service.settings.followSort)
                          : filters.join('、');
                      final full = '$count 部 · $summary';
                      final compact =
                          filters.isNotEmpty && campusTextWidth(context, full, style: style) > bounds.maxWidth;
                      return Semantics(
                        excludeSemantics: true,
                        label: full,
                        child: DotSeparatedText(compact ? '$count 部 · 已筛 ${filters.length} 项' : full, style: style),
                      );
                    },
                  ),
          ),
          if (!_searching && filters.isNotEmpty)
            TextButton.icon(
              onPressed: _selecting ? null : _clearFilters,
              icon: const CampusIcon(CampusIcons.close, size: 16),
              label: const Text('清除'),
            ),
          Builder(
            builder: (anchor) => IconButton(
              tooltip: '追番布局',
              icon: CampusIcon(icon, size: 20),
              onPressed: _selecting ? null : () => _layoutMenu(anchor),
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty(AnimeFollowStatus? status) {
    if (_searching && _keyword.isNotEmpty) {
      return CampusActivityEmpty(
        icon: CampusIcons.search,
        title: '没找到「$_keyword」',
        subtitle: '换个名字或别名试试',
        action: TextButton.icon(
          onPressed: () => AnimeRoutes.search(context, service, query: _keyword),
          icon: const CampusIcon(CampusIcons.search),
          label: const Text('去番剧库搜索'),
        ),
      );
    }
    if (_searching ? service.onlyDownloaded : _filters.isNotEmpty) {
      return const CampusActivityEmpty(icon: CampusIcons.filter, title: '没有符合条件的番');
    }
    if (status != null) {
      return CampusActivityEmpty(icon: status.icon, title: '没有「${status.label}」的番');
    }
    return CampusIllustratedEmpty(
      icon: CampusIcons.follow,
      title: '还没有追番',
      subtitle: '看到喜欢的番，点一下就能收进来',
      action: service.ports.tracking == null
          ? null
          : TextButton.icon(
              onPressed: () => AnimeRoutes.sync(context, service),
              icon: const CampusIcon(CampusIcons.sync),
              label: const Text('同步 Bangumi'),
            ),
    );
  }

  void _open(AnimeFollowRecord row) {
    final subject = row.subject;
    if (subject == null) {
      showCampusToast(context, '暂无番剧资料');
    } else {
      unawaited(AnimeRoutes.detail(context, service, subject));
    }
  }

  Widget _content(List<AnimeFollowRecord> rows, int? page) {
    final key = _contentKeys[page ?? _states.length];
    final progress = <String, AnimeWatchProgress>{
      for (final row in animePlaybackHistory(service).reversed) row.subjectId: row,
      for (final row in service.recentHistory) row.subjectId: row,
    };
    if (_layout == AnimeFollowLayout.list) {
      return SliverPadding(
        key: key,
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
        sliver: CampusAnimatedSliverList<AnimeFollowRecord>(
          items: rows,
          keyOf: (row) => ValueKey(row.subjectId),
          itemBuilder: (context, row, index, count) => _FollowRow(
            row: row,
            service: service,
            progress: progress[row.subjectId],
            selected: _selecting ? _selected.containsKey(row.subjectId) : null,
            onTap: () => _selecting ? _toggle(row) : _open(row),
            onLongPress: () => _selecting ? _toggle(row) : _startSelection(row),
          ),
        ),
      );
    }
    final records = {for (final row in rows) row.subjectId: row};
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final density = _layout == AnimeFollowLayout.cover ? AnimePosterDensity.cover : AnimePosterDensity.grid;
        final grid = density.gridDelegate(context, constraints.crossAxisExtent);
        final itemWidth =
            (constraints.crossAxisExtent - CampusGap.large * 2 - grid.crossAxisSpacing * (grid.crossAxisCount - 1)) /
            grid.crossAxisCount;
        final style = Theme.of(context).textTheme.bodyMedium;
        String progressOf(AnimeSubject subject) {
          final row = records[subject.subjectId]!;
          if (!AnimeSyncLocalFollow.canExport(row)) return '待修复';
          if (row.status == AnimeFollowStatus.watched) return '看完';
          final watched = progress[subject.subjectId];
          if (watched == null || watched.episodeNumber <= 0) return row.status.label;
          final number = _episode(watched);
          final total = subject.totalEpisodes;
          for (final label in [
            if (total > 0) ...['看到 $number/$total', '$number/$total 集', '$number/$total'],
            '第 $number 集',
            '$number 集',
          ]) {
            if (campusTextWidth(context, label, style: style).ceil() <= itemWidth) return label;
          }
          return row.status.label;
        }

        return AnimePosterGrid(
          key: key,
          service: service,
          subjects: [
            for (final row in rows)
              row.subject ?? AnimeSubject(subjectId: row.subjectId, title: '未知番剧', updatedAt: row.updatedAt),
          ],
          statuses: {for (final row in rows) row.subjectId: row.status},
          density: density,
          selection: _selecting ? _selected.keys.toSet() : null,
          onOpen: (subject) => _open(records[subject.subjectId]!),
          onToggle: (subject) => _toggle(records[subject.subjectId]!),
          onLongPress: (subject) {
            final row = records[subject.subjectId]!;
            _selecting ? _toggle(row) : _startSelection(row);
          },
          progressOf: progressOf,
        );
      },
    );
  }

  Widget _list(
    BuildContext context, {
    required List<AnimeFollowRecord> rows,
    required bool loading,
    required bool failed,
    required bool failedAppend,
    required bool hasMore,
    required Future<void> Function() reload,
    int? page,
  }) {
    final status = page == null ? null : _states[page];
    final scroll = page == null ? _searchScroll : _scrolls[page];
    final width = _layout == AnimeFollowLayout.list ? AnimeWidth.list : AnimeWidth.grid;
    return AnimeContent(
      width: width,
      child: CampusScrollFade(
        bottom: MediaQuery.paddingOf(context).bottom,
        child: CustomScrollView(
          key: PageStorageKey(('follow', page)),
          controller: scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          slivers: [
            if (!_selecting && !failedAppend)
              CampusRefreshControl(onRefresh: () async {
                if (_canRead) await reload();
              }),
            if (failed && !failedAppend)
              SliverToBoxAdapter(
                child: CampusLoadError(message: '读取追番失败', onRetry: reload),
              ),
            if (rows.isNotEmpty)
              SliverFadeTransition(opacity: _layoutFade, sliver: _content(rows, page))
            else if (!failed && !loading && !hasMore)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(padding: campusScrollPadding(context, EdgeInsets.zero), child: _empty(status)),
              ),
            if (loading || failedAppend)
              SliverToBoxAdapter(
                child: AnimePageFooter(
                  loading: loading,
                  failedAppend: failedAppend,
                  onRetry: _canRead ? _append : null,
                ),
              ),
            if (rows.isNotEmpty || failed || hasMore) const CampusScrollTail(),
          ],
        ),
      ),
    );
  }

  Widget _page(BuildContext context, int index) {
    final shelf = service.followShelf(_states[index]);
    return _RetainedPage(
      child: ListenableBuilder(
        listenable: shelf,
        builder: (context, _) {
          final loading = shelf.items.isEmpty && (shelf.loading || (!_loaded.contains(index) && !_emptyLibrary));
          final child = _list(
            context,
            rows: shelf.items,
            loading: shelf.loading,
            failed: shelf.failed,
            failedAppend: shelf.failedAppend,
            hasMore: shelf.hasMore,
            reload: shelf.reload,
            page: index,
          );
          return _layout == AnimeFollowLayout.list
              ? AnimeSkeleton.rows(label: '正在加载追番', height: 108, loading: loading, child: child)
              : AnimeSkeleton.posters(
                  label: '正在加载追番',
                  density: _layout == AnimeFollowLayout.cover ? AnimePosterDensity.cover : AnimePosterDensity.grid,
                  count: 9,
                  loading: loading,
                  child: child,
                );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = Scaffold(
      appBar: _bar(context),
      bottomNavigationBar: widget.host == null && _selecting
          ? SafeArea(top: false, child: CampusToastAnchor(child: _batchBar()))
          : null,
      body: SafeArea(
        bottom: false,
        child: AnimeModeStrip(
          service: service,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!_searching)
                CampusReloadGuard(
                  loading: _selecting,
                  child: Column(
                    children: [
                      AnimeContent(
                        width: AnimeWidth.grid,
                        child: AnimeTabs<AnimeFollowStatus?>(
                          values: _states,
                          controller: _pages,
                          selected: _states[_index],
                          label: (status) => status?.label ?? '全部',
                          count: (status) => service.followCounts[status],
                          onSelected: _go,
                        ),
                      ),
                      AnimeRestoreGuide(service: service),
                    ],
                  ),
                ),
              AnimeContent(
                width: _layout == AnimeFollowLayout.list ? AnimeWidth.list : AnimeWidth.grid,
                child: _statusBar(context, _states[_index]),
              ),
              Expanded(
                child: _searching
                    ? _list(
                        context,
                        rows: _results,
                        loading: _loading,
                        failed: _failed,
                        failedAppend: _failedAppend,
                        hasMore: service.hasMoreFollows,
                        reload: () => _query(_search.text),
                      )
                    : CampusSlideScope(
                        listenable: _pages,
                        child: PageView.builder(
                          controller: _pages,
                          itemCount: _states.length,
                          physics: _selecting ? const NeverScrollableScrollPhysics() : null,
                          onPageChanged: (index) {
                            if (_animatingTo != null && index != _animatingTo) return;
                            setState(() => _index = index);
                            _readPage(index);
                          },
                          itemBuilder: _page,
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
    if (widget.host != null) return page;
    return PopScope<Object?>(
      canPop: !_selecting,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _selecting) _leaveSelection();
      },
      child: page,
    );
  }
}

class _RetainedPage extends StatefulWidget {
  const _RetainedPage({required this.child});
  final Widget child;

  @override
  State<_RetainedPage> createState() => _RetainedPageState();
}

class _RetainedPageState extends State<_RetainedPage> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

String _episode(AnimeWatchProgress row) {
  final value = row.episodeNumber;
  return value == value.truncate() ? value.toInt().toString() : value.toString();
}

class _FollowRow extends StatelessWidget {
  const _FollowRow({
    required this.service,
    required this.row,
    required this.progress,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final AnimeService service;
  final AnimeFollowRecord row;
  final AnimeWatchProgress? progress;
  final bool? selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final subject = row.subject;
    final watching = progress;
    final total = subject?.totalEpisodes ?? 0;
    final palette = CampusPalette.of(context);
    final secondary = Theme.of(context).textTheme.bodyMedium
        ?.copyWith(color: palette.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()]);
    final meta = [
      if ((subject?.ratingScore ?? 0) > 0) '${subject!.ratingScore.toStringAsFixed(1)} 分',
      if (total > 0) '共 $total 集',
      if (row.score > 0) '我评 ${row.score} 分',
    ];
    final position = [
      row.status.label,
      if (watching != null && watching.episodeNumber > 0) '看到第 ${_episode(watching)} 集',
    ];
    return Semantics(
      selected: selected,
      child: CampusSurface(
        margin: const EdgeInsets.only(bottom: CampusGap.medium),
        selected: selected == true,
        onTap: onTap,
        onLongPress: onLongPress,
        padding: const EdgeInsets.all(CampusGap.medium),
        child: Row(
          spacing: CampusGap.medium,
          children: [
            AnimeCollectionCover(subject: subject, width: 56),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: CampusGap.tight,
                children: [
                  AnimeCollectionTitle(subject?.displayTitle ?? '未知番剧'),
                  DotSeparatedText(position.join(' · '), style: secondary),
                  if (meta.isNotEmpty) DotSeparatedText(meta.join(' · '), style: secondary),
                  if (!AnimeSyncLocalFollow.canExport(row))
                    Text('待修复，备份会跳过', style: secondary?.copyWith(color: palette.attentionText)),
                  if (watching != null && total > 0 && watching.episodeNumber > 0)
                    AnimeProgressLine(
                      value: watching.episodeNumber / total,
                      label: '看到第 ${_episode(watching)} 集，共 $total 集',
                    )
                  else if (watching != null && watching.durationMs > 0)
                    AnimeProgressLine(value: watching.positionMs / watching.durationMs, label: '本集进度'),
                ],
              ),
            ),
            if (selected != null)
              Checkbox(value: selected, onChanged: (_) => onTap())
            else if (subject != null)
              AnimeQuickPlayButton(service: service, subject: subject, progress: watching),
          ],
        ),
      ),
    );
  }
}
