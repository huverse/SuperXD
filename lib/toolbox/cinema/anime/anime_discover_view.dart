import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_catalog.dart' show AnimeGatewayError;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/schedule_edit.dart' show weekdayLabel;
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_bangumi_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_continue_strip.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart' show animeDensityOffset, showAnimePosterActions;
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

enum _Feed {
  trending('热门趋势'),
  season('本季新番'),
  ranking('排行榜'),
  classics('历年经典');

  const _Feed(this.label);
  final String label;
}

class AnimeDiscoverView extends StatefulWidget {
  const AnimeDiscoverView({
    super.key,
    required this.service,
    required this.onShowWatching,
    this.host,
    this.onShowHistory,
    this.active = true,
    this.now,
  });

  final bool active;
  final AnimeService service;
  final AnimeSectionHost? host;
  final VoidCallback onShowWatching;
  final VoidCallback? onShowHistory;
  final DateTime? now;

  @override
  State<AnimeDiscoverView> createState() => _AnimeDiscoverViewState();
}

class _AnimeDiscoverViewState extends State<AnimeDiscoverView>
    with SingleTickerProviderStateMixin
    implements AnimeSectionHandle {
  late final _layoutFade = AnimationController(
    vsync: this,
    value: 1,
    // 等待本机写入时仍保留旧海报，避免存储繁忙时整栏空白。
    lowerBound: .6,
    duration: const Duration(milliseconds: 120),
    reverseDuration: const Duration(milliseconds: 80),
  );
  final _grids = {for (final feed in _Feed.values) feed: GlobalKey()};
  final _pages = PageController();
  final _scroll = {for (final feed in _Feed.values) feed: ScrollController()};
  _Feed _selected = _Feed.trending;
  int? _animatingTo;
  bool _savingDensity = false;

  @override
  void dispose() {
    _layoutFade.dispose();
    _pages.dispose();
    for (final scroll in _scroll.values) {
      scroll.dispose();
    }
    super.dispose();
  }

  @override
  bool handleBack() => false;

  @override
  void scrollToTop() => animeScrollToTop(_scroll[_selected]!);

  void _select(_Feed feed) {
    if (feed == _selected) return;
    if (!CampusMotion.allowed(context)) {
      _animatingTo = null;
      _pages.jumpToPage(feed.index);
    } else {
      final delta = feed.index - _selected.index;
      _animatingTo = feed.index;
      if (delta.abs() > 2) _pages.jumpToPage(feed.index - delta.sign);
      unawaited(
        _pages
            .animateToPage(feed.index, duration: const Duration(milliseconds: 300), curve: campusSpringCurve)
            .whenComplete(() {
              if (mounted && _animatingTo == feed.index) _animatingTo = null;
            }),
      );
    }
  }

  Future<void> _density(BuildContext anchor) async {
    final service = widget.service;
    final generation = service.dataGeneration;
    final density = await showCampusMenu(anchor, selected: service.discoverDensity, items: kAnimeDensityItems);
    if (!mounted || service != widget.service || density == null || density == service.discoverDensity) return;
    if (generation != service.dataGeneration || _savingDensity || _layoutFade.isAnimating) return;
    setState(() => _savingDensity = true);
    final animate = CampusMotion.allowed(context);
    if (animate) {
      try {
        await _layoutFade.reverse().orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (!mounted) return;
    if (service != widget.service || generation != service.dataGeneration) {
      setState(() => _savingDensity = false);
      _layoutFade.value = 1;
      return;
    }
    final feed = _selected;
    final controller = _scroll[feed]!;
    final target = animeDensityOffset(context, _grids[feed]!, service.discoverDensity, density);
    final saved = await service.setDiscoverDensity(density);
    if (!mounted) return;
    setState(() => _savingDensity = false);
    if (animate) _layoutFade.forward();
    if (service != widget.service || generation != service.dataGeneration) return;
    if (!saved) {
      showCampusToast(context, '保存海报版式失败');
    } else if (target case final offset?) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && feed == _selected && controller.hasClients) {
          controller.jumpTo(offset.clamp(0.0, controller.position.maxScrollExtent));
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    final browse = service.ports.browse;
    final host = widget.host;
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) => Scaffold(
        appBar: CampusModuleBar(
          title: AnimeSectionTitle(host: widget.host),
          incognito: service.settings.incognito,
          actions: [
            CampusGlassCircleButton(
              label: '搜索番剧',
              size: 44,
              icon: const CampusIcon(CampusIcons.search),
              onPressed: () => AnimeRoutes.search(context, service),
            ),
            if (browse != null)
              Builder(
                builder: (anchor) => CampusGlassCircleButton(
                  label: '海报版式',
                  size: 44,
                  icon: CampusIcon(animeDensityIcon(service.discoverDensity)),
                  busy: _savingDensity,
                  onPressed: _savingDensity ? null : () => _density(anchor),
                ),
              ),
          ],
        ),
        body: AnimeModeStrip(
          service: service,
          child: SafeArea(
            bottom: false,
            child: AnimeContent(
              width: AnimeWidth.grid,
              child: Column(
                children: [
                  if (browse != null)
                    AnimeTabs<_Feed>(
                      values: _Feed.values,
                      label: (feed) => feed.label,
                      selected: _selected,
                      controller: _pages,
                      onSelected: _select,
                    ),
                  Expanded(
                    child: CampusSlideScope(
                      listenable: _pages,
                      child: PageView.builder(
                        controller: _pages,
                        itemCount: browse == null ? 1 : _Feed.values.length,
                        onPageChanged: (index) {
                          if (_animatingTo != null && index != _animatingTo) return;
                          setState(() => _selected = _Feed.values[index]);
                        },
                        itemBuilder: (_, index) {
                          final feed = _Feed.values[index];
                          final active = widget.active && _selected == feed;
                          return TickerMode(
                            enabled: active,
                            child: _FeedPage(
                              feed: feed,
                              gridKey: _grids[feed]!,
                              opacity: _layoutFade,
                              service: service,
                              active: active,
                              controller: _scroll[feed]!,
                              onShowWatching: widget.onShowWatching,
                              onShowHistory: widget.onShowHistory ??
                                  (host == null ? null : () => host.select(AnimeSection.history)),
                              now: widget.now,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 分栏各自保留已加载的页、筛选、游标与横纵滚动位置。切走即取消在途请求。
class _FeedPage extends StatefulWidget {
  const _FeedPage({
    required this.feed,
    required this.gridKey,
    required this.opacity,
    required this.service,
    required this.active,
    required this.controller,
    required this.onShowHistory,
    required this.onShowWatching,
    required this.now,
  });

  final _Feed feed;
  final Key gridKey;
  final Animation<double> opacity;
  final AnimeService service;
  final bool active;
  final ScrollController controller;
  final VoidCallback onShowWatching;
  final VoidCallback? onShowHistory;
  final DateTime? now;

  @override
  State<_FeedPage> createState() => _FeedPageState();
}

class _FeedPageState extends State<_FeedPage> with AutomaticKeepAliveClientMixin {
  final _tags = ScrollController(keepScrollOffset: false);
  AnimeBrowsePort? get _browse => widget.service.ports.browse;
  String? _tag;
  final _items = <AnimeSubject>[];
  final _ids = <String>{};
  DateTime? _loadedAt;
  int? _next;
  AnimeCatalogSource? _source;
  DateTime? _queryDate;
  Completer<void>? _pending;
  Object? _error;
  bool _failedAppend = false;
  bool _waitForDrag = false;
  bool _preview = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_prefetch);
    _syncAccess();
  }

  @override
  void didUpdateWidget(_FeedPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAccess();
  }

  void _syncAccess() {
    final allowed = _browse?.autoBrowseAllowed == true;
    if (!widget.active || !allowed) _cancel();
    // 激活后沿用已经露出的占位，直到首批数据或错误返回。
    if (!widget.active && allowed && _loadedAt == null) _preview = true;
    if (widget.active && allowed && _loadedAt == null && _pending == null && _error == null) {
      unawaited(_fetch(userInitiated: false));
    }
  }

  void _cancel() {
    _pending?.complete();
    _pending = null;
  }

  @override
  void dispose() {
    _cancel();
    widget.controller.removeListener(_prefetch);
    _tags.dispose();
    super.dispose();
  }

  void _prefetch() {
    if (!mounted ||
        !widget.active ||
        _pending != null ||
        _error != null ||
        _next == null ||
        _waitForDrag ||
        _browse?.autoBrowseAllowed != true ||
        !animeShouldAppend(context, widget.controller)) {
      return;
    }
    unawaited(_fetch(append: true, userInitiated: false));
  }

  AnimeBangumiSearchQuery? _query(DateTime today) {
    final tags = [?_tag];
    switch (widget.feed) {
      case _Feed.season:
        return AnimeBangumiSearchQuery.season(today.year, (today.month + 2) ~/ 3).withAdditionalTags(tags);
      case _Feed.classics:
        // [人工决策-2026-12-24 14:59:03] 历年经典取首播满十年的番剧，按番剧库排名。闰日向前钳到月末。
        final end = DateTime.utc(today.year - 10, today.month + 1, 0);
        final cutoff = DateTime.utc(end.year, end.month, today.day.clamp(1, end.day));
        return AnimeBangumiSearchQuery.structured(
          date: '0001-01-01..${formatCampusDate(cutoff)}',
          sort: 'rank',
          rank: '1..',
          tags: tags,
        );
      case _Feed.trending:
      case _Feed.ranking:
        return null;
    }
  }

  Future<void> _fetch({bool append = false, bool refresh = false, bool userInitiated = true}) async {
    final browse = _browse;
    if (!widget.active || browse == null || !browse.autoBrowseAllowed) return;
    if (append && (_pending != null || _next == null)) return;
    _cancel();
    final pending = Completer<void>();
    final offset = append ? _next! : 0;
    setState(() {
      _pending = pending;
      _error = null;
      _failedAppend = false;
    });
    try {
      // 整批翻页沿用第一页的日期边界，跨日后主动刷新再换季度或十年截止日。
      final date = append ? _queryDate! : campusInstant(widget.now);
      final query = _query(date);
      final page = query != null
          ? await browse.searchSubjects(
              '', structured: query, offset: offset, refresh: refresh, cancel: pending.future,
            )
          : await browse.discover(
              tag: _tag,
              offset: offset,
              refresh: refresh,
              ranked: widget.feed == _Feed.ranking,
              source: append ? _source : null,
              userInitiated: userInitiated,
              cancel: pending.future,
            );
      if (!mounted || pending.isCompleted) return;
      if (!browse.autoBrowseAllowed) {
        setState(() => _pending = null);
        return;
      }
      setState(() {
        if (!append) {
          _ids.clear();
          _items.clear();
          _preview = false;
          _loadedAt = DateTime.now().toUtc();
          _source = page.source;
          _queryDate = date;
        }
        final previous = _items.length;
        _items.addAll(page.items.where((item) => _ids.add(item.subjectId)));
        // 回弹也会触发滚动监听。整页被过滤或已经拖到尽头时，下一次上拖才继续。
        _waitForDrag = append && (_items.length == previous ||
            widget.controller.hasClients && widget.controller.position.extentAfter == 0);
        // 一页可能被完整滤除；仍须按上游原始偏移提供下一页。
        _next = page.hasMore && page.nextOffset > offset ? page.nextOffset : null;
        _pending = null;
      });
      // 平板首屏可能不足一屏。最多主动补一页，避免全被滤掉时连续翻空页。
      if (!append && _next != null) WidgetsBinding.instance.addPostFrameCallback((_) => _prefetch());
    } catch (error, stack) {
      if (!mounted || pending.isCompleted) return;
      if (!browse.autoBrowseAllowed) {
        setState(() => _pending = null);
        return;
      }
      campusLog('[Anime] action=discover feed=${widget.feed.name} errorType=${error.runtimeType}\n$stack');
      setState(() {
        _pending = null;
        _preview = false;
        _error = error;
        _failedAppend = append;
      });
    }
  }

  void _choose(String? tag, [BuildContext? anchor]) {
    if (tag == _tag) return;
    if (_tags.hasClients) {
      final duration = CampusMotion.allowed(context) ? const Duration(milliseconds: 200) : Duration.zero;
      if (tag != null && anchor != null) {
        unawaited(
          _tags.position.ensureVisible(
            anchor.findRenderObject()!,
            alignment: .5,
            duration: duration,
            curve: Curves.easeOutCubic,
          ),
        );
      } else if (duration == Duration.zero) {
        _tags.jumpTo(0);
      } else {
        unawaited(_tags.animateTo(0, duration: duration, curve: Curves.easeOutCubic));
      }
    }
    _tag = tag;
    _items.clear();
    _ids.clear();
    _next = null;
    _loadedAt = null;
    _queryDate = null;
    _waitForDrag = false;
    if (widget.controller.hasClients) widget.controller.jumpTo(0);
    unawaited(_fetch());
  }

  Widget _filters() => AnimeEdgeStrip(
    controller: _tags,
    height:
        kMinInteractiveDimension +
        campusLineGrowth(context, style: Theme.of(context).textTheme.bodyMedium).clamp(0.0, double.infinity),
    itemCount: kAnimeSuggestedTags.length + 2,
    itemBuilder: (_, index) {
      final more = index == kAnimeSuggestedTags.length + 1;
      final tag = index == 0 || more ? null : kAnimeSuggestedTags[index - 1];
      return Builder(
        builder: (anchor) => Center(
          child: CampusGlassChip(
            label: more ? '更多标签' : tag ?? '全部',
            selected: !more && tag == _tag,
            onSelected: (selected) {
              if (more) {
                unawaited(AnimeRoutes.search(context, widget.service));
              } else {
                _choose(selected ? tag : null, anchor);
              }
            },
          ),
        ),
      );
    },
  );

  String? get _caption {
    if (widget.feed == _Feed.classics) return '首播满 10 年，按番剧库排名';
    if (widget.feed != _Feed.season) return null;
    final date = _queryDate ?? campusInstant(widget.now);
    final first = (date.month - 1) ~/ 3 * 3 + 1;
    return '${date.year} 年 $first 月新番';
  }

  void _routes() => unawaited(showAnimeBangumiRoutes(context, widget.service));

  Widget _failure(Object error) => AnimeErrorCard(
    error: error,
    onRetry: () => _fetch(refresh: true),
    routeStatus: AnimeCatalogRouteStatus(service: widget.service),
    onRoutes: _routes,
  );

  String _subtitle(AnimeSubject item) {
    if (widget.feed != _Feed.season) return item.airDate == null ? '' : campusInstant(item.airDate).year.toString();
    final day = item.airWeekday;
    return day >= 1 && day <= 7 ? '周${weekdayLabel(day)}' : '';
  }

  Widget _empty() {
    if (_browse == null) {
      return CampusActivityEmpty(
        icon: CampusIcons.compass,
        title: '暂无推荐',
        subtitle: '当前版本尚未接入番剧库',
        action: widget.service.watching.isEmpty
            ? null
            : FilledButton.icon(
                onPressed: widget.onShowWatching,
                icon: const CampusIcon(CampusIcons.resume),
                label: const Text('查看在看'),
              ),
      );
    }
    if (_error case final error?) return _failure(error);
    if (_loadedAt == null) return _failure(const AnimeCatalogFailure(AnimeGatewayError.denied));
    return CampusActivityEmpty(
      icon: CampusIcons.compass,
      title: _tag == null ? '暂无推荐' : '没有「$_tag」相关的番',
      action: _tag == null
          ? null
          : TextButton.icon(
              onPressed: () => _choose(null),
              icon: const CampusIcon(CampusIcons.gridView),
              label: const Text('看全部'),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final service = widget.service;
    final density = service.discoverDensity;
    final resume = widget.feed == _Feed.trending && service.continueWatching.isNotEmpty;
    final stale = _loadedAt != null && _error != null && !_failedAppend;
    final empty = _items.isEmpty && _pending == null && _next == null;
    final loading = _browse?.autoBrowseAllowed == true && _loadedAt == null && _error == null;
    return NotificationListener<ScrollStartNotification>(
      onNotification: (event) {
        if (event.depth == 0 && event.dragDetails != null) _waitForDrag = false;
        return false;
      },
      child: CampusScrollFade(
        bottom: MediaQuery.paddingOf(context).bottom,
        child: CustomScrollView(
          key: PageStorageKey(widget.feed),
          controller: widget.controller,
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          slivers: [
            if (_browse != null) CampusRefreshControl(onRefresh: () => _fetch(refresh: true)),
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_browse != null) _filters(),
                  if (_caption case final caption?)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
                      child: BalancedText(
                        caption,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: CampusPalette.of(context).onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  if (resume)
                    AnimeContinueStrip(service: service, onShowHistory: widget.onShowHistory)
                  else
                    const SizedBox(height: CampusGap.small),
                  if (stale && !empty)
                    AnimeStaleBar(loadedAt: _loadedAt!, onRetry: () => _fetch(refresh: true), onRoutes: _routes),
                ],
              ),
            ),
            SliverLayoutBuilder(
              builder: (context, bounds) {
                final grid = density.gridDelegate(context, bounds.crossAxisExtent);
                final rowHeight = grid.mainAxisExtent! + grid.mainAxisSpacing;
                final visible = (bounds.remainingPaintExtent / rowHeight).ceil();
                return SliverToBoxAdapter(
                  child: AnimeSkeleton.posters(
                    label: '正在加载${widget.feed.label}',
                    density: density,
                    count: (visible + 1) * grid.crossAxisCount,
                    loading: loading,
                    preview: _preview,
                  ),
                );
              },
            ),
            if (_items.isNotEmpty)
              SliverFadeTransition(
                key: widget.gridKey,
                opacity: widget.opacity,
                sliver: AnimePosterGrid(
                  service: service,
                  subjects: _items,
                  density: density,
                  rankFrom: widget.feed == _Feed.ranking ? 1 : null,
                  subtitleOf: _subtitle,
                  allowImages: _browse?.autoBrowseAllowed == true,
                  onLongPress: (subject) => showAnimePosterActions(context, service, subject),
                  onOpen: (subject) => AnimeRoutes.detail(context, service, subject),
                ),
              )
            else if (empty && !loading)
              SliverPadding(
                padding: campusScrollPadding(context, EdgeInsets.zero),
                sliver: SliverFillRemaining(hasScrollBody: false, child: _empty()),
              ),
            if (_next != null && !stale)
              SliverToBoxAdapter(
                child: AnimePageFooter(
                  loading: _pending != null,
                  failedAppend: _failedAppend,
                  onRetry: () => _fetch(append: true, refresh: true),
                ),
              ),
            if (!empty) ...[const SliverToBoxAdapter(child: SizedBox(height: CampusGap.large)), const CampusScrollTail()],
          ],
        ),
      ),
    );
  }
}
