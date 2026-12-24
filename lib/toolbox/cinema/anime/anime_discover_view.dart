import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliver;

import 'package:superxd/domain/anime_catalog.dart' show AnimeGatewayError;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_continue_strip.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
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
    this.active = true,
    this.now,
  });

  final bool active;
  final AnimeService service;
  final AnimeSectionHost? host;
  final VoidCallback onShowWatching;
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
    final sliver = _grids[feed]!.currentContext?.findRenderObject();
    double? target;
    if (sliver is RenderSliver && sliver.geometry != null && sliver.constraints.scrollOffset > 0) {
      // 两种密度的行高与列数都可能不同。按同一网格委托换算首个可见条目的新位置。
      final bounds = sliver.constraints;
      final old = service.discoverDensity.gridDelegate(context, bounds.crossAxisExtent);
      final next = density.gridDelegate(context, bounds.crossAxisExtent);
      final row = (bounds.scrollOffset / (old.mainAxisExtent! + old.mainAxisSpacing)).floor();
      final targetRow = row * old.crossAxisCount ~/ next.crossAxisCount;
      target = bounds.precedingScrollExtent + targetRow * (next.mainAxisExtent! + next.mainAxisSpacing);
    }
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
    return Scaffold(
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
                icon: const CampusIcon(CampusIcons.gridView),
                busy: _savingDensity,
                onPressed: _savingDensity ? null : () => _density(anchor),
              ),
            ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: AnimeContent(
          width: AnimeWidth.grid,
          child: ListenableBuilder(
            listenable: service,
            builder: (context, _) => Column(
              children: [
                if (browse != null)
                  CampusTabs<_Feed>(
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
                            onSelect: _select,
                            onShowWatching: widget.onShowWatching,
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
    required this.onSelect,
    required this.onShowWatching,
    required this.now,
  });

  final _Feed feed;
  final Key gridKey;
  final Animation<double> opacity;
  final AnimeService service;
  final bool active;
  final ScrollController controller;
  final ValueChanged<_Feed> onSelect;
  final VoidCallback onShowWatching;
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
  bool _retryRefresh = false;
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
        _browse?.autoBrowseAllowed != true ||
        !widget.controller.hasClients) {
      return;
    }
    final position = widget.controller.position;
    if (position.hasContentDimensions &&
        position.pixels >= 0 &&
        position.extentAfter <= position.viewportDimension * 1.5) {
      unawaited(_fetch(append: true, userInitiated: false));
    }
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
    });
    try {
      // 整批翻页沿用第一页的日期边界，跨日后主动刷新再换季度或十年截止日。
      final date = append ? _queryDate! : campusInstant(widget.now);
      final query = _query(date);
      final page = query != null
          ? await browse.searchSubjects('', structured: query, offset: offset, cancel: pending.future)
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
      setState(() {
        if (!append) {
          _ids.clear();
          _items.clear();
          _preview = false;
          _loadedAt = DateTime.now().toUtc();
          _source = page.source;
          _queryDate = date;
        }
        _items.addAll(page.items.where((item) => _ids.add(item.subjectId)));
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
        _retryRefresh = refresh;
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
    _retryRefresh = false;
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
            label: more ? '更多' : tag ?? '全部',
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

  Future<void> _posterMenu(AnimeSubject subject) async {
    final open = await widget.service.pushSheet<bool>(
      context,
      (sheet) => CampusSheetPanel(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(CampusGap.large),
          child: Column(
            spacing: CampusGap.medium,
            children: [
              BalancedText(subject.displayTitle, style: Theme.of(sheet).textTheme.titleMedium),
              FilledButton.icon(
                onPressed: () => Navigator.pop(sheet, true),
                icon: const CampusIcon(CampusIcons.cinema),
                label: const Text('番剧详情'),
              ),
            ],
          ),
        ),
      ),
    );
    if (open == true && mounted) await AnimeRoutes.detail(context, widget.service, subject);
  }

  Widget _failure(Object error) => Padding(
    padding: const EdgeInsets.all(CampusGap.large),
    child: AnimeErrorCard(
      error: error,
      onRetry: () => _fetch(refresh: _retryRefresh),
      divert: [
        if (error is! AnimeCatalogFailure || error.code != AnimeGatewayError.denied)
          if (widget.feed == _Feed.trending) ...[
            (label: '看本季新番', icon: CampusIcons.today, onPressed: () => widget.onSelect(_Feed.season)),
            (label: '看排行榜', icon: CampusIcons.trophy, onPressed: () => widget.onSelect(_Feed.ranking)),
          ] else
            (label: '看热门趋势', icon: CampusIcons.compass, onPressed: () => widget.onSelect(_Feed.trending)),
      ],
    ),
  );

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

  Widget _footer() => Center(
    child: _pending != null
        ? const CampusLoading(label: '正在加载', inline: true)
        : TextButton.icon(
            onPressed: () => _fetch(append: true),
            icon: CampusIcon(_error != null ? CampusIcons.sync : CampusIcons.expand),
            label: Text(_error != null ? '加载失败，点按重试' : '加载更多'),
          ),
  );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final service = widget.service;
    final density = service.discoverDensity;
    final resume = widget.feed == _Feed.trending && service.continueWatching.isNotEmpty;
    final stale = _items.isNotEmpty && _error != null && _retryRefresh;
    final empty = _items.isEmpty && _pending == null && _next == null;
    final loading = _browse?.autoBrowseAllowed == true && _loadedAt == null && _error == null;
    return CampusScrollFade(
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
                AnimeIncognitoBar(service: service),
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
                if (resume) AnimeContinueStrip(service: service) else const SizedBox(height: CampusGap.small),
                if (stale) AnimeStaleBar(loadedAt: _loadedAt!, onRetry: () => _fetch(refresh: true)),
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
                onLongPress: density == AnimePosterDensity.cover ? _posterMenu : null,
                onOpen: (subject) => AnimeRoutes.detail(context, service, subject),
              ),
            )
          else if (empty && !loading)
            SliverPadding(
              padding: campusScrollPadding(context, EdgeInsets.zero),
              sliver: SliverFillRemaining(hasScrollBody: false, child: _empty()),
            ),
          if (_next != null && !stale) SliverToBoxAdapter(child: _footer()),
          if (!empty) ...[const SliverToBoxAdapter(child: SizedBox(height: CampusGap.large)), const CampusScrollTail()],
        ],
      ),
    );
  }
}
