import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_catalog.dart' show AnimeGatewayError;
import 'package:superxd/domain/anime_models.dart';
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
  int _followRevision = -1;
  DateTime? _loadedAt;
  AnimeCatalogCalendar<AnimeSubject>? get _calendar => switch (_week) {
    final AnimeCatalogCalendar<AnimeSubject> calendar => calendar,
    _ => null,
  };
  bool get _partial => _calendar?.partial == true;
  Completer<void>? _pending;
  bool get _loading => _pending != null;
  Object? _error;
  bool _manual = false;
  bool _manualImages = false;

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
    if (!widget.active || !allowed && !_manual) _cancel();
    if (!widget.active || _loading) return;
    if (_week == null) {
      if (allowed && _error == null) unawaited(_load(manual: false));
    } else if (_followRevision != widget.service.followRevision) {
      if (_browse == null) {
        unawaited(_load(manual: false));
      } else {
        unawaited(_refreshStatuses(_week!));
      }
    }
  }

  void _cancel() {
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

  // 仅未接入番剧库的构建保留本机在看预览。目录访问失败和仅本机模式各有独立入口。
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

  Future<Map<String, AnimeFollowStatus>> _readStatuses(_Week week) async {
    final ids = week.values.expand((rows) => rows).map((item) => item.subjectId);
    if (_browse == null) return {for (final id in ids) id: AnimeFollowStatus.watching};
    return widget.service.followStatuses(ids);
  }

  Future<void> _refreshStatuses(_Week week) async {
    final revision = _followRevision = widget.service.followRevision;
    try {
      final statuses = await _readStatuses(week);
      if (!mounted || revision != _followRevision || week != _week) return;
      setState(() {
        _statuses = statuses;
        _filter();
      });
    } catch (error, stack) {
      campusLog('[Anime] action=timeline_status errorType=${error.runtimeType}\n$stack');
      if (mounted && week == _week) showCampusToast(context, '读取追番标记失败');
    }
  }

  Future<void> _load({bool refresh = false, bool manual = true}) async {
    if (!widget.active || _loading) return;
    final browse = _browse;
    final pending = Completer<void>();
    setState(() {
      _pending = pending;
      _manual = manual;
      _error = null;
    });
    try {
      // 季度由同一端口转到按首播日期检索的服务，与本周日历互为失败分流。
      final _Week data = browse == null
          ? await _localWeek(_season)
          : await browse.calendar(
              year: _season?.year,
              quarter: _season?.quarter,
              refresh: refresh,
              userInitiated: manual,
              cancel: pending.future,
            );
      if (!mounted || pending.isCompleted) return;
      final revision = widget.service.followRevision;
      final statuses = await _readStatuses(data);
      if (!mounted || pending.isCompleted) return;
      setState(() {
        _pending = null;
        _week = data;
        _loadedAt = DateTime.now().toUtc();
        _statuses = statuses;
        _followRevision = revision;
        _manualImages = manual && browse != null;
        _hasTime = data.values.any((items) => items.any((s) => s.airTime?.isNotEmpty == true));
        if (!_hasTime && _options.sort == AnimeTimelineSort.airing) {
          _options = AnimeTimelineOptions(filters: _options.filters, grid: _options.grid);
        }
        _filter();
      });
      if (revision != widget.service.followRevision) _syncAccess();
    } catch (error, stack) {
      if (!mounted || pending.isCompleted) return;
      campusLog('[Anime] action=calendar errorType=${error.runtimeType}\n$stack');
      setState(() {
        _pending = null;
        _error = error;
      });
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
    final loading = week == null && _loading;
    final incognito = widget.service.settings.incognito;
    final progress = <String, AnimeWatchProgress>{};
    for (final row in animePlaybackHistory(widget.service)) {
      if (row.lastPlayedAt != null) progress.putIfAbsent(row.subjectId, () => row);
    }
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
      body: AnimeContent(
        width: AnimeWidth.list,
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
                  PageView.builder(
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
                            child: AnimeSkeleton.airing(loading: loading, child: _list(context, index + 1, progress)),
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
      ),
    );
  }

  Widget _list(BuildContext context, int day, Map<String, AnimeWatchProgress> progress) {
    final items = _visible[day] ?? const [];
    final service = widget.service;
    final local = _browse == null;
    final partial = _partial && _error == null;
    return CustomScrollView(
      key: PageStorageKey(('anime-timeline', _season, day)),
      controller: _scroll[day - 1],
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      slivers: [
        CampusRefreshControl(onRefresh: () => _load(refresh: true)),
        if (service.settings.incognito) SliverToBoxAdapter(child: AnimeIncognitoBar(service: service)),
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
              child: AnimeStaleBar(loadedAt: _loadedAt!, onRetry: () => _load(refresh: true)),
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
              manualFrom: _manualImages ? 0 : null,
              onOpen: (subject) => AnimeRoutes.detail(context, service, subject),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
              sliver: SliverList.separated(
                itemCount: items.length,
                itemBuilder: (_, index) {
                  final item = items[index];
                  return AnimeAiringCard(
                    key: ValueKey(item.subjectId),
                    service: service,
                    subject: item,
                    status: _statuses[item.subjectId],
                    progress: progress[item.subjectId],
                    allowImages: !local,
                    manualImages: _manualImages,
                  );
                },
                separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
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
                        AnimeErrorCard(error: failure, onRetry: () => _load(refresh: true))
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
    final today = _today.weekday;
    return CampusActivityEmpty(
      icon: filtered ? CampusIcons.filter : CampusIcons.video,
      title: filtered ? '没有符合条件的番' : '这天没有放送',
      action: filtered
          ? TextButton.icon(onPressed: _clear, icon: const CampusIcon(CampusIcons.close), label: const Text('清除筛选'))
          : day == today
          ? null
          : TextButton.icon(
              onPressed: () => _select(today),
              icon: const CampusIcon(CampusIcons.undo),
              label: const Text('回到今天'),
            ),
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
