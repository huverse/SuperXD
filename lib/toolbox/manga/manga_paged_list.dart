import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

/// 书架与历史共享按需加载和搜索。每次只取下一页，单次驻留有上限。
class MangaPagedList<T> extends StatefulWidget {
  const MangaPagedList({
    super.key,
    required this.service,
    required this.searching,
    required this.hint,
    required this.load,
    required this.sliverBuilder,
    required this.emptyBuilder,
    this.header,
    this.filter,
    this.searchEnabled = true,
  });

  final MangaService service;
  final bool searching;
  final String hint;
  final Future<List<T>> Function(String query, int offset, int limit) load;
  final Widget Function(BuildContext context, List<T> items) sliverBuilder;
  final Widget Function(BuildContext context, String query) emptyBuilder;
  final Widget? header;
  final Object? filter;
  final bool searchEnabled;

  @override
  State<MangaPagedList<T>> createState() => _MangaPagedListState<T>();
}

class _MangaPagedListState<T> extends State<MangaPagedList<T>> {
  static const _page = 60;
  static const _window = 10 * _page;
  final _items = <T>[];
  final _search = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController(keepScrollOffset: false);
  Timer? _debounce;
  String _query = '';
  int _start = 0;
  int _generation = 0;
  bool _more = true;
  bool _failed = false;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_reload);
    _search.addListener(_changed);
    _scroll.addListener(_nearEnd);
    if (widget.searching) _focus.requestFocus();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(MangaPagedList<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.service != oldWidget.service) {
      oldWidget.service.removeListener(_reload);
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
    if (widget.service != oldWidget.service || widget.filter != oldWidget.filter || (!widget.searching && _query.isNotEmpty)) {
      _refresh();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.service.removeListener(_reload);
    _search.dispose();
    _scroll.dispose();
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
    if (_query != _search.text.trim()) return _refresh();
    _generation++;
    unawaited(_load(replace: true));
  }

  void _refresh() => _goTo(0);

  void _goTo(int start) {
    _debounce?.cancel();
    _query = _search.text.trim();
    _start = start;
    _generation++;
    _loading = false;
    _items.clear();
    unawaited(_load());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  void _nearEnd() {
    if (!_loading && _more && !_failed && _items.length < _window && _scroll.position.extentAfter < 300) {
      unawaited(_load());
    }
  }

  Future<void> _load({bool replace = false}) async {
    final generation = _generation;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      // 多取一项判断末页，避免刚好满一窗时出现空的下一窗。
      final offset = replace ? 0 : _items.length;
      final target = replace && _items.isNotEmpty ? _items.length : _page;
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
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _nearEnd();
      });
    } catch (error, stack) {
      campusLog('[Manga] action=loadPage errorType=${error.runtimeType}\n$stack');
      if (!mounted || generation != _generation) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  Widget _jump(int target, String label, IconData icon) => SliverToBoxAdapter(
    child: Center(
      child: FilledButton.icon(onPressed: _loading ? null : () => _goTo(target), icon: CampusIcon(icon), label: Text(label)),
    ),
  );

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (widget.searching)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.tight),
          child: CampusSearchField(
            controller: _search,
            focusNode: _focus,
            hint: widget.hint,
            enabled: widget.searchEnabled,
            onSubmitted: (_) => _refresh(),
          ),
        ),
      ?widget.header,
      Expanded(
        child: CampusScrollFade(
          child: CustomScrollView(
            controller: _scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              if (_start > 0) _jump(_start - _window, '上一组', CampusIcons.previous),
              if (_items.isNotEmpty) widget.sliverBuilder(context, _items),
              if (_failed)
                SliverToBoxAdapter(
                  child: CampusLoadError(message: '读取失败', onRetry: _reload),
                )
              else if (_loading)
                const SliverToBoxAdapter(child: CampusLoading(label: '加载中'))
              else if (_items.isEmpty)
                SliverToBoxAdapter(child: widget.emptyBuilder(context, _query))
              else if (_more && _items.length >= _window)
                _jump(_start + _window, '下一组', CampusIcons.next),
              const SliverToBoxAdapter(child: SizedBox(height: CampusGap.large)),
              const CampusScrollTail(),
            ],
          ),
        ),
      ),
    ],
  );
}
