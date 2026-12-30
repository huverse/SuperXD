import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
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

// 行上的异步操作还要核对发起时的列表。即使新组已读完，也不能再打开旧章。
bool Function() mangaListGuard(BuildContext context) {
  final list = context.findAncestorStateOfType<_MangaPagedListState<Object?>>();
  final generation = list?._generation;
  return () => context.mounted && (list == null ||
      (list.mounted && list.widget.active && !list._blocked && list._generation == generation));
}

// 当前窗口尾日可能还没加载完成，日期头此时省略计数。
bool mangaListHasMore(BuildContext context) =>
    context.findAncestorStateOfType<_MangaPagedListState<Object?>>()?._more ?? false;

bool mangaListHasPrevious(BuildContext context) =>
    context.findAncestorStateOfType<_MangaPagedListState<Object?>>()?._shown.previous != null;

// 详情单选时还有「标记此前已读」或离线刷新，书架与更新则给无痕图标留位。
String mangaSelectionTitle(BuildContext context, int count, String unit, {bool extraAction = false}) {
  final title = '已选 $count $unit';
  final media = MediaQuery.of(context);
  final actionsWidth = extraAction
      ? 3 * kMinInteractiveDimension + CampusGap.medium + 2 * CampusGap.tight
      : 2 * kMinInteractiveDimension + CampusGap.large + CampusGap.section;
  final width = media.size.width - media.padding.horizontal - kMinInteractiveDimension - actionsWidth;
  final needed = campusTextWidth(context, title, style: Theme.of(context).textTheme.titleLarge,
      textScaler: media.textScaler.clamp(maxScaleFactor: 1.34));
  return needed <= width ? title : '$count $unit';
}

/// 游标由调用页解释，可同时携带本轮固定的查询上界。firstCursor 用于回填首窗。
class MangaPagedCursorPage<T> {
  const MangaPagedCursorPage({required this.items, required this.hasMore, this.nextCursor, this.firstCursor});

  final List<T> items;
  final bool hasMore;
  final Object? nextCursor;
  final Object? firstCursor;
}

/// 每个分类独占。页面淘汰后只保留窗口边界和位置，不引用已加载的条目。
class MangaPagedMemory {
  Object? _scope;
  _Window? _window;

  void clear() {
    _scope = null;
    _window = null;
  }
}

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
    this.loadCursor,
    this.idOf,
    this.appendPaused = false,
    this.canChangeWindow,
    this.showSearchField = true,
    this.externalQuery,
    this.incognito = false,
    this.onItemsChanged,
    this.onReload,
    this.header,
    this.refreshControl,
    this.filter,
    this.projection,
    this.controller,
    this.memory,
    this.active = true,
    this.searchEnabled = true,
    this.shrinkWrap = false,
  });

  final MangaService service;
  final bool searching;
  final String hint;
  final Future<List<T>> Function(String query, int offset, int limit) load;
  // 有游标时优先按游标读整页；旧接口仍多取一行以判定末页。
  final Future<MangaPagedCursorPage<T>> Function(Object? after, int limit)? loadCursor;
  final Object Function(T)? idOf;
  final bool appendPaused;
  final bool Function()? canChangeWindow;
  final bool showSearchField;
  final String? externalQuery;
  final bool incognito;
  final Widget Function(BuildContext context, List<T> items) sliverBuilder;
  final Widget Function(BuildContext context, String query) emptyBuilder;
  // 顶栏批量操作跟随已加载范围。换组期间保留旧画面，但不能选中上组条目。
  final ValueChanged<List<T>>? onItemsChanged;
  // 书架刷新要等整组回读完才报完成。空结果也算成功，过期和失败的回读除外。
  final ValueChanged<Future<bool>>? onReload;
  final Widget? header;
  final Widget? refreshControl;
  final Object? filter;
  // 查询范围不变，仅需补取显示字段时原地刷新。
  final Object? projection;
  final ScrollController? controller;
  final MangaPagedMemory? memory;
  final bool active;
  final bool searchEnabled;
  final bool shrinkWrap;

  @override
  State<MangaPagedList<T>> createState() => _MangaPagedListState<T>();
}

enum _PageRequest { append, reload, change, restore }

// 每窗只留边界与滚动锚点，回退后释放后面的窗口。consumed 按去重前的原始行数计。
class _Window {
  _Window({this.previous, this.offset = 0, this.start});

  final _Window? previous;
  final int offset;
  Object? start;
  Object? end;
  int consumed = 0;
  double tailGap = 0;
  double pixels = 0;
}

class _MangaPagedListState<T> extends State<MangaPagedList<T>> {
  static const _page = 60;
  static const _window = 10 * _page;
  final _items = <T>[];
  final _pressed = <int>{};
  final _search = TextEditingController();
  final _focus = FocusNode();
  late ScrollController _scroll;
  Timer? _debounce;
  String _query = '';
  String get _input => (widget.externalQuery ?? _search.text).trim();
  _Window _shown = _Window();
  late _Window _target = _shown;
  int _generation = 0;
  late int _restoreRevision;
  bool _more = true;
  bool _failed = false;
  bool _loading = false;
  _PageRequest _request = _PageRequest.append;
  bool _dirty = false;

  bool get _blocked => _request != _PageRequest.append && _items.isNotEmpty;

  // 外观变化只补读显示字段，不影响分类的位置。服务和恢复代次必须同时匹配。
  Object get _scope => (widget.service, _restoreRevision, widget.filter, _query, widget.loadCursor != null);

  bool _restoreWindow() {
    final memory = widget.memory;
    if (memory == null) return false;
    if (memory._scope != _scope) memory.clear();
    final saved = memory._window;
    if (saved == null) return false;
    _target = saved;
    _request = _PageRequest.restore;
    return true;
  }

  @override
  void initState() {
    super.initState();
    _restoreRevision = widget.service.restoreRevision;
    widget.service.addListener(_reload);
    _search.addListener(_changed);
    _attach();
    _query = _input;
    _restoreWindow();
    if (widget.searching && widget.showSearchField) _focus.requestFocus();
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
    if ((widget.searching && widget.showSearchField) != (oldWidget.searching && oldWidget.showSearchField)) {
      if (widget.searching && widget.showSearchField) {
        _focus.requestFocus();
      } else {
        _search.clear();
      }
    }
    if (widget.service != oldWidget.service) {
      _goTo(_Window(), clear: true);
    } else if (widget.memory != oldWidget.memory) {
      _query = _input;
      if (_restoreWindow()) {
        _items.clear();
        _shown = _Window();
        _dirty = false;
        _beginReplacement(_PageRequest.restore);
        _loadReplacement();
      } else {
        _goTo(_Window(), clear: true);
      }
    } else if (widget.filter != oldWidget.filter || (widget.loadCursor == null) != (oldWidget.loadCursor == null)) {
      _refresh();
    } else if (_input != _query) {
      _goTo(_Window(), debounce: widget.searching);
    } else if (widget.projection != oldWidget.projection || (_dirty && widget.active)) {
      _reload();
    } else if ((oldWidget.appendPaused && !widget.appendPaused) || (!oldWidget.active && widget.active)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _nearEnd();
      });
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
    if (!widget.searching || !widget.showSearchField || _input == _query) return;
    // 防抖只推迟查库，输入变化当下就让旧响应、旧行与全选失效。
    _goTo(_Window(), debounce: true);
  }

  // 书签和笔记等原地更新不改变搜索范围。旧列表保留到新数据到齐，避免滚动位置
  // 因列表一度为空被框架重置。读回范围限于当前已经加载的这一组。
  void _reload() {
    if (!widget.active && widget.memory == null) {
      _dirty = true;
      return;
    }
    // 影子库恢复可以复用旧 id。邻页也必须立即作废，否则迟到的查询会写回旧快照。
    if (_restoreRevision != widget.service.restoreRevision) {
      _restoreRevision = widget.service.restoreRevision;
      return _goTo(_Window(), clear: true);
    }
    // 切栏保留滚动位置。下载连续完成等多次刷新合并到再次进入该栏时。
    _dirty = !widget.active;
    if (_dirty) {
      // 书架保活页仍持有上次批量范围。先撤下并作废在途请求，切回时再补读原窗口。
      _beginReplacement(_request == _PageRequest.append ? _PageRequest.reload : _request);
      setState(() {
        _loading = false;
        _failed = false;
      });
      return;
    }
    if (_query != _input) return _refresh();
    if (_request == _PageRequest.change) return _goTo(_target);
    _beginReplacement(_request == _PageRequest.restore ? _PageRequest.restore : _PageRequest.reload);
    _loadReplacement();
  }

  void _refresh() => _goTo(_Window());

  void _itemsChanged(List<T> items) {
    if (widget.onItemsChanged == null) return;
    final generation = _generation;
    void notify() {
      if (mounted && generation == _generation) widget.onItemsChanged?.call(List.unmodifiable(items));
    }
    // 父级构建触发的换组需要等本次构建结束，其他入口同步撤下旧范围。
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      scheduleMicrotask(notify);
    } else {
      notify();
    }
  }

  void _beginReplacement(_PageRequest request) {
    _debounce?.cancel();
    _generation++;
    _request = request;
    _itemsChanged(<T>[]);
    // IgnorePointer 只能拦截新的命中。换组前已按下的按钮也不能在松开时激活。
    if (_pressed.isNotEmpty && _scroll.hasClients && !_scroll.position.isScrollingNotifier.value) {
      for (final pointer in _pressed) {
        WidgetsBinding.instance.cancelPointer(pointer);
      }
      _pressed.clear();
    }
  }

  void _goTo(_Window target, {bool clear = false, bool debounce = false}) {
    _dirty = !widget.active;
    _query = _input;
    // 只在全新查询时清除，退回第一窗仍须保留上一窗的锚点。
    if (target.previous == null && target != _shown.previous) widget.memory?.clear();
    _target = target;
    _beginReplacement(_PageRequest.change);
    if (clear || _dirty) {
      setState(() {
        _items.clear();
        _shown = _Window();
        _loading = !_dirty;
        _failed = false;
      });
    }
    if (_dirty) return;
    _restoreRevision = widget.service.restoreRevision;
    // 保留旧列表直到新页就绪，消除排序/筛选/切页时的空白帧与弹层高度抖动。
    if (debounce) {
      setState(() {
        _loading = true;
        _failed = false;
      });
      _debounce = Timer(const Duration(milliseconds: 250), _loadReplacement);
    } else {
      _loadReplacement();
    }
  }

  void _loadReplacement() {
    final generation = _generation;
    final pending = _load();
    widget.onReload?.call(pending.then((_) => mounted && generation == _generation && !_failed));
  }

  void _nearEnd() {
    if (widget.memory?._window == _shown && _items.isNotEmpty) {
      _shown.pixels = _scroll.offset;
    }
    if (widget.active && !widget.appendPaused && !_loading && _more && !_failed &&
        _shown.consumed < _window && _scroll.position.extentAfter < 300) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final generation = _generation;
    final replace = _request != _PageRequest.append;
    final freshPage = _request == _PageRequest.change;
    final restoring = _request == _PageRequest.restore;
    final target = _target;
    final pixels = target.pixels;
    final backwards = freshPage && target == _shown.previous;
    final appending = !replace && _items.isNotEmpty;
    if (appending && widget.appendPaused) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      // 首窗主动刷新时取消旧上界，回窗则用上次保存的上界，避免新数据把末尾挤走。
      final reloading = _request == _PageRequest.reload;
      var start = reloading && target.previous == null ? null : target.start;
      var cursor = appending ? target.end : start;
      var consumed = appending ? target.consumed : 0;
      final goal = backwards ? _window : reloading || restoring ? target.consumed : consumed + 1;
      final next = <T>[];
      final idOf = widget.idOf;
      final seen = <Object>{if (appending && idOf != null) ..._items.map(idOf)};
      final loadCursor = widget.loadCursor;
      var more = false;
      do {
        final List<T> rows;
        if (loadCursor == null) {
          final result = await widget.load(_query, target.offset + consumed, _page + 1);
          if (!mounted || generation != _generation) return;
          rows = result.length > _page ? result.sublist(0, _page) : result;
          more = result.length > _page;
        } else {
          final limit = (_window - consumed).clamp(1, _page);
          final page = await loadCursor(cursor, limit);
          if (!mounted || generation != _generation) return;
          rows = page.items;
          more = page.hasMore;
          if (rows.length > limit || (more && (rows.isEmpty || page.nextCursor == null || page.nextCursor == cursor))) {
            throw StateError('漫画列表分页游标未推进或超出页长');
          }
          if (consumed == 0) start ??= page.firstCursor;
          cursor = page.nextCursor;
        }
        if (appending && widget.appendPaused) {
          setState(() => _loading = false);
          return;
        }
        consumed += rows.length;
        next.addAll(idOf == null ? rows : rows.where((row) => seen.add(idOf(row))));
      } while (more && consumed < goal);
      if (replace && next.isEmpty && target.previous != null) return _refresh();
      setState(() {
        if (replace) _items.clear();
        _items.addAll(next);
        _shown = target
          ..start = start
          ..end = cursor
          ..consumed = consumed;
        final memory = widget.memory;
        if (memory != null) {
          memory._scope = _scope;
          memory._window = _shown;
        }
        _more = more;
        _loading = false;
        _request = _PageRequest.append;
      });
      _itemsChanged(_items);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _generation || !_scroll.hasClients) return;
        if (restoring || backwards) {
          _restorePosition(target, generation, pixels: restoring ? pixels : null);
        } else if (freshPage) {
          _scroll.jumpTo(0);
        }
        _nearEnd();
      });
    } catch (error, stack) {
      campusLog('[Manga] action=loadPage errorType=${error.runtimeType}\n$stack');
      if (!mounted || generation != _generation) return;
      setState(() {
        // 替换失败保留锁和目标页，追加失败仍能使用原页并从断点继续。
        _failed = true;
        _loading = false;
      });
    }
  }

  // 切分类按滚动位置，上一组按尾部锚点。不等高的行首次布局只有估算高度，跳转后再校准。
  void _restorePosition(_Window target, int generation, {double? pixels, bool correct = true}) {
    final position = _scroll.position;
    final offset = (pixels ?? position.maxScrollExtent - target.tailGap)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (position.pixels == offset || position.isScrollingNotifier.value) return;
    _scroll.jumpTo(offset.toDouble());
    if (correct) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && generation == _generation && _scroll.hasClients) {
          _restorePosition(target, generation, pixels: pixels, correct: false);
        }
      });
    }
  }

  bool _canJump(bool previous) =>
      (previous || !widget.appendPaused) && (widget.canChangeWindow?.call() ?? true);

  Widget _jump({required bool previous}) => SliverToBoxAdapter(
    child: Center(
      child: FilledButton.icon(
        onPressed: _loading || _blocked || !_canJump(previous) ? null : () {
          if (!_canJump(previous)) return;
          if (previous) {
            _goTo(_shown.previous!);
          } else {
            _shown.tailGap = _scroll.position.extentAfter;
            _goTo(_Window(previous: _shown, offset: _shown.offset + _shown.consumed, start: _shown.end));
          }
        },
        icon: CampusIcon(previous ? CampusIcons.previous : CampusIcons.next),
        label: Text(previous ? '上一组' : '下一组'),
      ),
    ),
  );

  Widget _placeholder(BuildContext context) {
    if (_dirty && widget.memory != null) return const SliverToBoxAdapter();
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

  // 替换错误固定在可见区，长列表无需滚到页尾重试。浮层不挤压旧列表。
  Widget _retryBar(BuildContext context) => Center(
    child: Material(
      color: campusSurfaceFill(context, solid: true),
      borderRadius: BorderRadius.circular(CampusGap.section),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: CampusGap.large),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: CampusGap.small,
          children: [
            const Flexible(child: Text('读取失败')),
            TextButton.icon(onPressed: _reload, icon: const CampusIcon(CampusIcons.sync), label: const Text('重试')),
          ],
        ),
      ),
    ),
  );

  Widget _searchBar(BuildContext context) {
    final child = widget.searching
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.tight),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
              child: CampusSearchField(
                controller: _search,
                focusNode: _focus,
                hint: widget.hint,
                enabled: widget.searchEnabled,
                enableIMEPersonalizedLearning: !widget.incognito,
                onSubmitted: (_) => _refresh(),
              ),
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
  Widget build(BuildContext context) {
    final blocked = _blocked;
    final list = CampusScrollFade(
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
          if (_shown.previous != null) _jump(previous: true),
          if (_items.isEmpty)
            _placeholder(context)
          else ...[
            ExcludeFocus(
              excluding: blocked,
              child: SliverIgnorePointer(
                ignoring: blocked,
                sliver: Builder(
                  key: ObjectKey(_shown),
                  builder: (context) => widget.sliverBuilder(context, _items),
                ),
              ),
            ),
            if (_failed && !blocked && !widget.appendPaused)
              SliverToBoxAdapter(child: CampusLoadError(message: '读取失败', onRetry: _load))
            else if (_loading && !blocked)
              const SliverToBoxAdapter(child: CampusLoading(label: '加载中'))
            else if (_more && _shown.consumed >= _window)
              _jump(previous: false),
          ],
          // 悬浮弹层自身已避让系统栏。
          if (widget.shrinkWrap)
            const SliverToBoxAdapter(child: SizedBox(height: CampusGap.small))
          else if (_items.isNotEmpty)
            const CampusScrollTail(),
        ],
      ),
    );
    return Column(
      mainAxisSize: widget.shrinkWrap ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showSearchField) _searchBar(context),
        ?widget.header,
        Flexible(
          fit: widget.shrinkWrap ? FlexFit.loose : FlexFit.tight,
          child: Stack(
            fit: StackFit.passthrough,
            alignment: Alignment.topCenter,
            children: [
              Listener(
                onPointerDown: (event) => _pressed.add(event.pointer),
                onPointerUp: (event) => _pressed.remove(event.pointer),
                onPointerCancel: (event) => _pressed.remove(event.pointer),
                child: list,
              ),
              if (blocked && _loading && _debounce?.isActive != true)
                Positioned(
                  top: CampusGap.small,
                  child: IgnorePointer(child: CampusLoader(key: ValueKey(_generation), size: 28)),
                ),
              if (blocked && _failed) Positioned(top: 0, left: 0, right: 0, child: _retryBar(context)),
            ],
          ),
        ),
      ],
    );
  }
}
