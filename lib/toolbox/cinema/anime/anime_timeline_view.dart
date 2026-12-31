import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_catalog.dart' show AnimeGatewayError;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_airing_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_bangumi_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_season_picker.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_timeline_filter_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/anime_week_strip.dart';

typedef _Week = Map<int, List<AnimeSubject>>;
typedef _Revision = ({int generation, int follows, int history, bool incognito});

class AnimeTimelineView extends StatefulWidget {
  const AnimeTimelineView({
    super.key,
    required this.service,
    required this.onShowWatching,
    this.host,
    this.now,
    this.active = true,
  });

  final bool active;
  final AnimeService service;
  final VoidCallback onShowWatching;
  final AnimeSectionHost? host;
  final DateTime? now;

  @override
  State<AnimeTimelineView> createState() => _AnimeTimelineViewState();
}

class _AnimeTimelineViewState extends State<AnimeTimelineView> implements AnimeSectionHandle {
  DateTime get _today => campusInstant(widget.now);
  AnimeTimelineSeason get _current => (year: _today.year, quarter: (_today.month - 1) ~/ 3 + 1);
  AnimeBrowsePort? get _browse => widget.service.ports.browse;
  late int _day = _today.weekday;
  late final _pages = PageController(initialPage: _day - 1);
  final _scroll = List.generate(7, (_) => ScrollController());

  AnimeTimelineSeason? _season;
  AnimeTimelineOptions _options = const AnimeTimelineOptions();
  bool _hasTime = false;
  _Week? _week;
  _Week _visible = const {};
  Map<String, AnimeFollowStatus> _statuses = const {};
  Map<String, AnimeTimelineProgress> _progress = const {};
  _Revision? _loadedRevision;
  _Revision? _reading;
  int _statusTicket = 0;
  _Revision get _revision => (
    generation: widget.service.dataGeneration,
    follows: widget.service.followRevision,
    history: widget.service.historyRevision,
    incognito: widget.service.settings.incognito,
  );
  DateTime? _loadedAt;
  AnimeCatalogCalendar<AnimeSubject>? get _calendar => switch (_week) {
    final AnimeCatalogCalendar<AnimeSubject> calendar => calendar,
    _ => null,
  };
  bool get _partial => _calendar?.partial == true;
  Completer<void>? _pending;
  bool get _loading => _pending != null;
  Object? _error;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_syncAccess);
    _syncAccess();
  }

  @override
  void didUpdateWidget(AnimeTimelineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_syncAccess);
      widget.service.addListener(_syncAccess);
      _cancel();
      _week = null;
      _visible = const {};
      _error = null;
    }
    _syncAccess();
  }

  void _syncAccess() {
    final allowed = _browse?.autoBrowseAllowed ?? true;
    if (!widget.active || (!allowed && _loading)) _cancel();
    if (!widget.active || _loading) return;
    if (_week == null) {
      if (allowed && _error == null) unawaited(_load(userInitiated: false));
    } else if (_loadedRevision != _revision && _reading != _revision) {
      if (_browse == null) {
        unawaited(_load(userInitiated: false));
      } else {
        unawaited(_refreshStatuses(_week!));
      }
    }
  }

  void _cancel() {
    _reading = null;
    _pending?.complete();
    _pending = null;
  }

  @override
  void dispose() {
    _cancel();
    widget.service.removeListener(_syncAccess);
    _pages.dispose();
    for (final controller in _scroll) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  bool handleBack() => false;

  @override
  void scrollToTop() => animeScrollToTop(_scroll[_day - 1]);

  void _select(int day) {
    if (_day == day) return;
    final target = day - 1;
    if (!CampusMotion.allowed(context)) {
      _pages.jumpToPage(target);
    } else {
      if ((_day - day).abs() > 2) _pages.jumpToPage(target + (_day - day).sign);
      unawaited(_pages.animateToPage(target, duration: const Duration(milliseconds: 320), curve: campusSpringCurve));
    }
  }

  void _changeSeason(AnimeTimelineSeason? season) {
    if (season == _season) return;
    if (season == null) _select(_today.weekday);
    _cancel();
    _season = season;
    _week = null;
    _visible = const {};
    unawaited(_load());
  }

  // 仅未接入番剧库的构建保留本机在看预览。
  Future<_Week> _localWeek(AnimeTimelineSeason? season) async {
    final week = <int, List<AnimeSubject>>{};
    for (final row in await widget.service.listWatchingForTimeline()) {
      final item = row.subject;
      if (item == null) continue;
      final date = item.airDate == null ? null : campusInstant(item.airDate);
      if (season != null && (date == null || season.year != date.year || season.quarter != (date.month - 1) ~/ 3 + 1)) {
        continue;
      }
      final day = item.airWeekday > 0 ? item.airWeekday : date?.weekday ?? 0;
      if (day >= 1 && day <= 7) (week[day] ??= []).add(item);
    }
    return week;
  }

  Future<(Map<String, AnimeFollowStatus>, Map<String, AnimeTimelineProgress>)> _readStatuses(_Week week) {
    final service = widget.service;
    final ids = {for (final items in week.values) for (final item in items) item.subjectId};
    final statuses = _browse == null
        ? Future.value({for (final id in ids) id: AnimeFollowStatus.watching})
        : service.followStatuses(ids);
    return (statuses, service.loadTimelineProgress(ids)).wait;
  }

  Future<void> _refreshStatuses(_Week week) async {
    final ticket = ++_statusTicket;
    final revision = _revision;
    _reading = revision;
    bool current() => mounted && ticket == _statusTicket && _reading == revision && _revision == revision && week == _week;
    try {
      final (statuses, progress) = await _readStatuses(week);
      if (!current()) return;
      setState(() {
        _loadedRevision = revision;
        _statuses = statuses;
        _progress = progress;
        _filter();
      });
    } catch (error, stack) {
      campusLog('[Anime] action=timeline_status errorType=${error.runtimeType}\n$stack');
      if (current()) showCampusToast(context, '读取追番和进度失败');
    } finally {
      if (mounted && ticket == _statusTicket) _reading = null;
    }
  }

  Future<void> _load({bool refresh = false, bool userInitiated = true}) async {
    final browse = _browse;
    if (!widget.active || _loading || browse?.autoBrowseAllowed == false) return;
    final pending = Completer<void>();
    setState(() {
      _reading = null;
      _pending = pending;
      _error = null;
    });
    try {
      // 季度由同一端口转到按首播日期检索的服务，与本周日历互为失败分流。
      final calendar = await browse?.calendar(
        year: _season?.year,
        quarter: _season?.quarter,
        refresh: refresh,
        userInitiated: userInitiated,
        cancel: pending.future,
      );
      if (!mounted || pending.isCompleted) return;
      // 读取期间若播放、追番或无痕模式变化，仅重新取本机快照，不再请求目录。
      late _Week data;
      late _Revision revision;
      late Map<String, AnimeFollowStatus> statuses;
      late Map<String, AnimeTimelineProgress> progress;
      do {
        revision = _revision;
        data = calendar ?? await _localWeek(_season);
        if (!mounted || pending.isCompleted) return;
        (statuses, progress) = await _readStatuses(data);
        if (!mounted || pending.isCompleted) return;
      } while (_revision != revision);
      setState(() {
        _pending = null;
        _week = data;
        _loadedAt = DateTime.now().toUtc();
        _statuses = statuses;
        _progress = progress;
        _loadedRevision = revision;
        _hasTime = data.values.any((items) => items.any((s) => s.airTime?.isNotEmpty == true));
        if (!_hasTime && _options.sort == AnimeTimelineSort.airing) {
          _options = AnimeTimelineOptions(filters: _options.filters, grid: _options.grid);
        }
        _filter();
      });
    } catch (error, stack) {
      if (!mounted || pending.isCompleted) return;
      campusLog('[Anime] action=calendar errorType=${error.runtimeType}\n$stack');
      setState(() {
        _pending = null;
        _error = error;
      });
      if (_week != null && _loadedRevision != _revision) await _refreshStatuses(_week!);
    }
  }

  void _filter() {
    // 星期数量、光点和每天的列表都从这份结果读取。滑动切天不重排、不重读本机库。
    _visible = {
      for (final entry in _week!.entries)
        entry.key: entry.value.where((item) => _options.matches(item, _statuses[item.subjectId])).toList()
          ..sort(_options.compare),
    };
  }

  void _apply(AnimeTimelineOptions options) {
    if (options.sort == _options.sort &&
        options.grid == _options.grid &&
        setEquals(options.filters, _options.filters)) {
      return;
    }
    setState(() {
      _options = options;
      _filter();
    });
    for (final controller in _scroll) {
      if (controller.hasClients && controller.offset > 0) controller.jumpTo(0);
    }
  }

  void _clear() => _apply(AnimeTimelineOptions(sort: _options.sort, grid: _options.grid));

  Future<void> _showFilter() async {
    final week = _week!;
    final result = await widget.service.pushSheet<AnimeTimelineOptions>(
      context,
      (_) => AnimeTimelineFilterSheet(
        options: _options,
        hasTime: _hasTime,
        count: (draft) =>
            week.values.expand((rows) => rows).where((item) => draft.matches(item, _statuses[item.subjectId])).length,
      ),
    );
    if (mounted && result != null && _week != null) _apply(result);
  }

  Widget _summary(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: CampusPalette.of(context).onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final filters = _options.filters;
    final summary = '已筛 ${filters.length} 项 · ${filters.map((filter) => filter.shortLabel).join('、')}';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      child: Row(
        children: [
          Expanded(child: DotSeparatedText(summary, style: style)),
          TextButton.icon(
            style: TextButton.styleFrom(
              minimumSize: const Size(48, 40),
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
            ),
            onPressed: _clear,
            icon: const CampusIcon(CampusIcons.close, size: 16),
            label: const Text('清除'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected = _options.filters.length;
    final week = _week;
    final incognito = widget.service.settings.incognito;
    return Scaffold(
      appBar: CampusModuleBar(
        title: AnimeSectionTitle(host: widget.host),
        incognito: incognito,
        actions: [
          AnimeSeasonButton(service: widget.service, current: _current, selected: _season, onSelected: _changeSeason),
          CampusGlassCircleButton(
            label: selected == 0 ? '排序与筛选' : '排序与筛选，已选 $selected 项',
            size: 44,
            active: selected > 0,
            icon: const CampusIcon(CampusIcons.filter),
            onPressed: week == null ? null : _showFilter,
          ),
        ],
      ),
      body: AnimeModeStrip(
        service: widget.service,
        child: SafeArea(
          top: false,
          bottom: false,
          child: LayoutBuilder(builder: (context, bounds) => _days(context, bounds.maxWidth)),
        ),
      ),
    );
  }

  Widget _days(BuildContext context, double width) {
    final selected = _options.filters.length;
    final week = _week;
    final loading = week == null && _loading;
    return AnimeContent(
      width: AnimeWidth.grid,
      child: Column(
        children: [
          AnimeWeekStrip(
            controller: _pages,
            day: _day,
            today: _today,
            currentWeek: _season == null,
            counts: week == null || _partial ? null : [for (var day = 1; day <= 7; day++) _visible[day]?.length ?? 0],
            loading: loading || _partial && _loading,
            watching: {
              for (final entry in _visible.entries)
                if (entry.value.any((item) => _statuses[item.subjectId] == AnimeFollowStatus.watching)) entry.key,
            },
            onSelected: _select,
          ),
          if (selected > 0 && week != null) _summary(context),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                CampusSlideScope(
                  listenable: _pages,
                  child: PageView.builder(
                    controller: _pages,
                    physics: const BouncingScrollPhysics(),
                    itemCount: 7,
                    onPageChanged: (index) => setState(() => _day = index + 1),
                    itemBuilder: (_, index) => _TimelineDay(
                      child: TickerMode(
                        enabled: widget.active && index == _day - 1,
                        child: CampusScrollFade(
                          bottom: MediaQuery.paddingOf(context).bottom,
                          child: Padding(
                            // 摘要视觉高 40，清除钮的 48 触区复用卡片前 8dp 留白。
                            padding: selected > 0 && week != null
                                ? EdgeInsets.zero
                                : const EdgeInsets.only(top: CampusGap.small),
                            child: AnimeSkeleton.airing(loading: loading, child: _list(context, index + 1, width)),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // 左缘手势交给 CampusPageRoute，内侧由横向 PageView 接管。
                if (Theme.of(context).platform == TargetPlatform.iOS)
                  const PositionedDirectional(
                    start: 0,
                    top: 0,
                    bottom: 0,
                    width: CampusGap.large,
                    child: AbsorbPointer(child: SizedBox.expand()),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _list(BuildContext context, int day, double width) {
    final items = _visible[day] ?? const [];
    final service = widget.service;
    final local = _browse == null;
    final partial = _partial && _error == null;
    final showProgress = !service.settings.incognito &&
        _loadedRevision?.generation == service.dataGeneration &&
        _loadedRevision?.history == service.historyRevision;
    return CustomScrollView(
      key: PageStorageKey(('anime-timeline', _season, day)),
      controller: _scroll[day - 1],
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      slivers: [
        CampusRefreshControl(onRefresh: () => _load(refresh: true)),
        if (_week == null)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
              child: _emptyCalendar(),
            ),
          )
        else ...[
          if (local)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                child: Row(
                  children: [
                    const Expanded(child: Text('本机在看')),
                    TextButton.icon(
                      icon: const CampusIcon(CampusIcons.follow),
                      label: const Text('查看在看'),
                      onPressed: widget.onShowWatching,
                    ),
                  ],
                ),
              ),
            ),
          if (_error != null)
            SliverToBoxAdapter(
              child: AnimeStaleBar(
                loadedAt: _loadedAt!,
                onRetry: () => _load(refresh: true),
                onRoutes: local ? null : _showRoutes,
              ),
            ),
          if (items.isEmpty && !partial)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(padding: campusScrollPadding(context, EdgeInsets.zero), child: _emptyDay(day)),
            )
          else if (_options.grid)
            AnimePosterGrid(
              service: service,
              subjects: items,
              statuses: _statuses,
              allowImages: !local,
              onOpen: (subject) => AnimeRoutes.detail(context, service, subject),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
              sliver: SliverGrid.builder(
                gridDelegate: animeAiringGrid(context, width),
                itemCount: items.length,
                itemBuilder: (_, index) {
                  final item = items[index];
                  final progress = showProgress ? _progress[item.subjectId] : null;
                  return AnimeAiringCard(
                    key: ValueKey(item.subjectId),
                    service: service,
                    subject: item,
                    status: _statuses[item.subjectId],
                    progress: progress?.latest,
                    resume: progress?.resume,
                    allowImages: !local,
                  );
                },
              ),
            ),
          if (partial)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(CampusGap.large),
                child: Column(
                  children: [
                    Text(_loading ? '还在取其余番剧' : '只取到部分放送'),
                    if (!_loading)
                      if (_calendar?.failure case final failure?)
                        AnimeErrorCard(
                          error: failure,
                          onRetry: () => _load(refresh: true),
                          routeStatus: AnimeCatalogRouteStatus(service: service),
                          onRoutes: _showRoutes,
                        )
                      else
                        TextButton.icon(
                          onPressed: () => _load(refresh: true),
                          icon: const CampusIcon(CampusIcons.sync),
                          label: const Text('重试'),
                        ),
                  ],
                ),
              ),
            ),
          if (items.isNotEmpty || partial) const CampusScrollTail(),
        ],
      ],
    );
  }

  void _showRoutes() => unawaited(showAnimeBangumiRoutes(context, widget.service));

  Widget _emptyCalendar() {
    if (_browse == null) {
      return CampusActivityEmpty(
        icon: CampusIcons.warning,
        title: '读取在看失败',
        action: TextButton.icon(
          onPressed: () => _load(refresh: true),
          icon: const CampusIcon(CampusIcons.sync),
          label: const Text('重试'),
        ),
      );
    }
    final error = _error ?? const AnimeCatalogFailure(AnimeGatewayError.denied);
    final denied = error is AnimeCatalogFailure && error.code == AnimeGatewayError.denied;
    return AnimeErrorCard(
      error: error,
      onRetry: () => _load(refresh: !denied),
      routeStatus: AnimeCatalogRouteStatus(service: widget.service),
      onRoutes: _showRoutes,
      divert: [
        if (denied)
          (
            label: '联网设置',
            icon: CampusIcons.settings,
            onPressed: () => AnimeRoutes.settings(context, widget.service, section: AnimeSettingsSection.network),
          )
        else if (_season == null)
          (label: '看当季番剧', icon: CampusIcons.video, onPressed: () => _changeSeason(_current))
        else
          (label: '看本周', icon: CampusIcons.dailySchedule, onPressed: () => _changeSeason(null)),
      ],
    );
  }

  Widget _emptyDay(int day) {
    final filtered = (_week![day]?.isNotEmpty ?? false) && _options.filters.isNotEmpty;
    return CampusActivityEmpty(
      icon: filtered ? CampusIcons.filter : CampusIcons.video,
      title: filtered ? '没有符合条件的番' : '这天没有放送',
      action: filtered
          ? TextButton.icon(onPressed: _clear, icon: const CampusIcon(CampusIcons.close), label: const Text('清除筛选'))
          : null,
    );
  }
}

class _TimelineDay extends StatefulWidget {
  const _TimelineDay({required this.child});
  final Widget child;

  @override
  State<_TimelineDay> createState() => _TimelineDayState();
}

class _TimelineDayState extends State<_TimelineDay> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
