import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

// 读取中、失败和空态也占满滚动区。小屏或大字号下，内容可高于视口并滚到底栏上方。
Widget _fill(Widget child) => SliverFillRemaining(
  hasScrollBody: false,
  child: SafeArea(top: false, left: false, right: false, child: child),
);

Widget mangaScrollPlaceholder({required ScrollController controller, required Widget child}) => CustomScrollView(
  controller: controller,
  physics: const AlwaysScrollableScrollPhysics(),
  slivers: [_fill(child)],
);

/// 书架、历史与更新共享按需加载。每次只取下一页，单次驻留有上限。
class MangaPagedList<T> extends StatefulWidget {
  const MangaPagedList({
    super.key,
    required this.service,
    required this.searching,
    required this.hint,
    required this.load,
    required this.sliverBuilder,
    required this.emptyBuilder,
    this.onItemsChanged,
    this.header,
    this.refreshControl,
    this.filter,
    this.projection,
    this.controller,
    this.active = true,
    this.searchEnabled = true,
    this.shrinkWrap = false,
  });

  final MangaService service;
  final bool searching;
  final String hint;
  final Future<List<T>> Function(String query, int offset, int limit) load;
  final Widget Function(BuildContext context, List<T> items) sliverBuilder;
  final Widget Function(BuildContext context, String query) emptyBuilder;
  // 顶栏批量操作跟随已加载范围。换组期间保留旧画面，但不能选中上组条目。
  final ValueChanged<List<T>>? onItemsChanged;
  final Widget? header;
  final Widget? refreshControl;
  final Object? filter;
  // 查询范围不变，仅需补取显示字段时原地刷新。
  final Object? projection;
  final ScrollController? controller;
  final bool active;
  final bool searchEnabled;
  final bool shrinkWrap;

  @override
  State<MangaPagedList<T>> createState() => _MangaPagedListState<T>();
}

class _MangaPagedListState<T> extends State<MangaPagedList<T>> {
  static const _page = 60;
  static const _window = 10 * _page;
  final _items = <T>[];
  final _search = TextEditingController();
  final _focus = FocusNode();
  late ScrollController _scroll;
  Timer? _debounce;
  String _query = '';
  int _start = 0;
  int _generation = 0;
  late int _restoreRevision;
  bool _more = true;
  bool _failed = false;
  bool _loading = false;
  bool _replacing = false;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _restoreRevision = widget.service.restoreRevision;
    widget.service.addListener(_reload);
    _search.addListener(_changed);
    _attach();
    if (widget.searching) _focus.requestFocus();
    unawaited(_load());
  }

  void _attach() {
    _scroll = widget.controller ?? ScrollController(keepScrollOffset: false);
    _scroll.addListener(_nearEnd);
  }

  void _detach(ScrollController? controller) {
    _scroll.removeListener(_nearEnd);
    if (controller == null) _scroll.dispose();
  }

  @override
  void didUpdateWidget(MangaPagedList<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      _detach(oldWidget.controller);
      _attach();
    }
    if (widget.service != oldWidget.service) {
      oldWidget.service.removeListener(_reload);
      _restoreRevision = widget.service.restoreRevision;
      widget.service.addListener(_reload);
    }
    if (widget.searching != oldWidget.searching) {
      if (widget.searching) {
        _focus.requestFocus();
      } else {
        _search.clear();
        _debounce?.cancel();
      }
    }
    if (widget.service != oldWidget.service) {
      _goTo(0, clear: true);
    } else if (widget.filter != oldWidget.filter || (!widget.searching && _query.isNotEmpty)) {
      _refresh();
    } else if (widget.projection != oldWidget.projection || (_dirty && widget.active)) {
      _reload();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.service.removeListener(_reload);
    _search.dispose();
    _detach(widget.controller);
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    _debounce?.cancel();
    if (_search.text.trim() == _query) return;
    _debounce = Timer(const Duration(milliseconds: 250), _refresh);
  }

  // 书签和笔记等原地更新不改变搜索范围。旧列表保留到新数据到齐，避免滚动位置
  // 因列表一度为空被框架重置。读回范围限于当前已经加载的这一组。
  void _reload() {
    // 切栏保留滚动位置。下载连续完成等多次刷新合并到再次进入该栏时。
    _dirty = !widget.active;
    if (_dirty) return;
    // 影子库恢复可以复用旧 id，不让用户继续点击上一代的书或章节。
    if (_restoreRevision != widget.service.restoreRevision) {
      _restoreRevision = widget.service.restoreRevision;
      return _goTo(0, clear: true);
    }
    if (_query != _search.text.trim()) return _refresh();
    _generation++;
    unawaited(_load(replace: true));
  }

  void _refresh() => _goTo(0);

  void _itemsChanged(List<T> items) {
    if (widget.onItemsChanged == null) return;
    final generation = _generation;
    // 切换分类可由 didUpdateWidget 触发，避开父级构建阶段。
    scheduleMicrotask(() {
      if (mounted && generation == _generation) widget.onItemsChanged?.call(List.unmodifiable(items));
    });
  }

  void _goTo(int start, {bool clear = false}) {
    _dirty = !widget.active;
    _debounce?.cancel();
    _query = _search.text.trim();
    _start = start;
    _generation++;
    _itemsChanged(<T>[]);
    _loading = false;
    if (clear || _dirty) {
      _items.clear();
      _replacing = false;
    }
    if (_dirty) return;
    _restoreRevision = widget.service.restoreRevision;
    // 保留旧列表直到新页就绪，消除排序/筛选/切页时的空白帧与弹层高度抖动。
    unawaited(_load(replace: true, freshPage: true, scrollTop: true));
  }

  void _nearEnd() {
    if (widget.active && !_loading && _more && !_failed && _items.length < _window && _scroll.position.extentAfter < 300) {
      unawaited(_load());
    }
  }

  Future<void> _load({bool replace = false, bool freshPage = false, bool scrollTop = false}) async {
    final generation = _generation;
    setState(() {
      _loading = true;
      _replacing = replace && _items.isNotEmpty;
      _failed = false;
    });
    try {
      // 多取一项判断末页，避免刚好满一窗时出现空的下一窗。
      final offset = replace ? 0 : _items.length;
      final target = !freshPage && replace && _items.isNotEmpty ? _items.length : _page;
      final next = <T>[];
      var more = false;
      do {
        final rows = await widget.load(_query, _start + offset + next.length, _page + 1);
        if (!mounted || generation != _generation) return;
        next.addAll(rows.take(_page));
        more = rows.length > _page;
      } while (more && next.length < target);
      if (replace && next.isEmpty && _start > 0) return _refresh();
      setState(() {
        if (replace) _items.clear();
        _items.addAll(next);
        _more = more;
        _loading = false;
        _replacing = false;
      });
      _itemsChanged(_items);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        if (scrollTop) _scroll.jumpTo(0);
        _nearEnd();
      });
    } catch (error, stack) {
      campusLog('[Manga] action=loadPage errorType=${error.runtimeType}\n$stack');
      if (!mounted || generation != _generation) return;
      setState(() {
        _failed = true;
        _loading = false;
        _replacing = false;
      });
    }
  }

  Widget _jump(int target, String label, IconData icon) => SliverToBoxAdapter(
    child: Center(
      child: FilledButton.icon(onPressed: _loading ? null : () => _goTo(target), icon: CampusIcon(icon), label: Text(label)),
    ),
  );

  Widget _placeholder(BuildContext context) {
    final child = _failed
        ? CampusLoadError(message: '读取失败', onRetry: _reload)
        : _loading
        ? const CampusLoading(label: '加载中')
        : widget.emptyBuilder(context, _query);
    if (!widget.shrinkWrap) return _fill(child);
    return SliverToBoxAdapter(
      child: Padding(padding: const EdgeInsets.symmetric(vertical: CampusGap.section), child: child),
    );
  }

  Widget _searchBar(BuildContext context) {
    final child = widget.searching
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.tight),
            child: CampusSearchField(
              controller: _search,
              focusNode: _focus,
              hint: widget.hint,
              enabled: widget.searchEnabled,
              onSubmitted: (_) => _refresh(),
            ),
          )
        : const SizedBox.shrink();
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: widget.shrinkWrap ? MainAxisSize.min : MainAxisSize.max,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _searchBar(context),
      ?widget.header,
      Flexible(
        fit: widget.shrinkWrap ? FlexFit.loose : FlexFit.tight,
        child: CampusScrollFade(
          bottom: widget.shrinkWrap ? 0 : MediaQuery.paddingOf(context).bottom,
          child: CustomScrollView(
            controller: _scroll,
            physics: widget.refreshControl == null
                ? const AlwaysScrollableScrollPhysics()
                : const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            shrinkWrap: widget.shrinkWrap,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              ?widget.refreshControl,
              if (_start > 0) _jump(_start - _window, '上一组', CampusIcons.previous),
              if (_items.isEmpty)
                _placeholder(context)
              else ...[
                widget.sliverBuilder(context, _items),
                if (_failed)
                  SliverToBoxAdapter(child: CampusLoadError(message: '读取失败', onRetry: _reload))
                else if (_loading && !_replacing)
                  const SliverToBoxAdapter(child: CampusLoading(label: '加载中'))
                else if (_more && _items.length >= _window)
                  _jump(_start + _window, '下一组', CampusIcons.next),
              ],
              // 悬浮弹层自身已避让系统栏。
              if (widget.shrinkWrap)
                const SliverToBoxAdapter(child: SizedBox(height: CampusGap.small))
              else if (_items.isNotEmpty)
                const CampusScrollTail(),
            ],
          ),
        ),
      ),
    ],
  );
}
