import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/schedule_edit.dart' show weekdayLabel;
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

typedef _Season = ({int year, int quarter});
typedef _Week = Map<int, List<AnimeSubject>>;

enum _Sort {
  original('默认', CampusIcons.dailySchedule),
  popularity('热度', CampusIcons.trophy),
  score('评分', CampusIcons.favorite);

  const _Sort(this.label, this.icon);
  final String label;
  final IconData icon;
}

enum _Filter {
  watched('隐藏看过', CampusIcons.success),
  dropped('隐藏抛弃', CampusIcons.stop),
  watching('仅看在看', CampusIcons.resume);

  const _Filter(this.label, this.icon);
  final String label;
  final IconData icon;
}

class AnimeTimelineView extends StatefulWidget {
  const AnimeTimelineView({super.key, required this.service, required this.onShowWatching, this.now});

  final AnimeService service;
  final VoidCallback onShowWatching;
  final DateTime? now;

  @override
  State<AnimeTimelineView> createState() => _AnimeTimelineViewState();
}

class _AnimeTimelineViewState extends State<AnimeTimelineView> {
  DateTime get _today => campusInstant(widget.now);
  AnimeBrowsePort? get _browse => widget.service.ports.browse;

  late int _day = _today.weekday;
  _Sort _sort = _Sort.original;
  final _filters = <_Filter>{};
  _Season? _season;
  _Week? _calendar;
  bool _loading = false;
  bool _failed = false;
  bool _manualImages = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    if (_browse?.autoBrowseAllowed == true) unawaited(_load(manual: false));
  }

  Future<void> _load({bool refresh = false, bool manual = true}) async {
    final ticket = ++_request;
    final season = _season;
    final browse = _browse;
    if (browse == null) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final calendar = await browse.calendar(year: season?.year, quarter: season?.quarter, refresh: refresh);
      if (!mounted || ticket != _request) return;
      setState(() {
        _calendar = calendar;
        _loading = false;
        _manualImages = manual;
      });
    } catch (error, stack) {
      if (!mounted || ticket != _request) return;
      campusLog('[Anime] action=calendar errorType=${error.runtimeType}\n$stack');
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  Future<void> _pickSeason() async {
    final date = _today;
    final current = (year: date.year, quarter: (date.month - 1) ~/ 3 + 1);
    final next = await showCampusSheet<_Season>(
      context: context,
      builder: (context) => _SeasonPicker(current: current, selected: _season ?? current),
    );
    if (mounted && next != null && next != _season) await _changeSeason(next);
  }

  Future<void> _changeSeason(_Season? next) async {
    setState(() {
      _season = next;
      _calendar = null;
      if (next == null) _day = _today.weekday;
    });
    if (_browse != null) await _load();
  }

  Future<void> _pickSort(BuildContext anchor) async {
    final sort = await showCampusMenu(
      anchor,
      selected: _sort,
      items: [for (final value in _Sort.values) CampusMenuItem(value: value, label: value.label, icon: value.icon)],
    );
    if (mounted && sort != null) setState(() => _sort = sort);
  }

  List<AnimeSubject> _visible(List<AnimeSubject> items, Map<String, AnimeFollowStatus> statuses) {
    final filtered = items.where((subject) {
      final status = statuses[subject.subjectId];
      if (_filters.contains(_Filter.watching)) return status == AnimeFollowStatus.watching;
      if (_filters.contains(_Filter.watched) && status == AnimeFollowStatus.watched) return false;
      if (_filters.contains(_Filter.dropped) && status == AnimeFollowStatus.dropped) return false;
      return true;
    }).toList();
    if (_sort != _Sort.original) {
      // 同热度、同评分不按本机追番时间重排。
      filtered.sort((a, b) {
        final order = _sort == _Sort.score ? b.ratingScore.compareTo(a.ratingScore) : b.votes.compareTo(a.votes);
        if (order != 0) return order;
        final idOrder = (a.bangumiId ?? 0).compareTo(b.bangumiId ?? 0);
        return idOrder == 0 ? a.subjectId.compareTo(b.subjectId) : idOrder;
      });
    }
    return filtered;
  }

  Widget _controls() {
    final season = _season;
    return Wrap(
      spacing: CampusGap.small,
      runSpacing: CampusGap.tight,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Tooltip(
          message: '选择季度',
          child: FilledButton.icon(
            onPressed: _pickSeason,
            icon: const CampusIcon(CampusIcons.today),
            label: Text(season == null ? '本周放送' : '${season.year} 年 ${season.quarter * 3 - 2} 月'),
          ),
        ),
        if (season != null)
          TextButton.icon(
            onPressed: () => _changeSeason(null),
            icon: const CampusIcon(CampusIcons.jumpToday),
            label: const Text('本周'),
          ),
        Builder(
          builder: (anchor) => Tooltip(
            message: '放送排序',
            child: TextButton.icon(
              onPressed: () => _pickSort(anchor),
              icon: const CampusIcon(CampusIcons.arrange),
              label: Text(_sort.label),
            ),
          ),
        ),
        if (widget.service.watching.isNotEmpty)
          TextButton.icon(
            onPressed: widget.onShowWatching,
            icon: const CampusIcon(CampusIcons.bookmark),
            label: const Text('查看在看'),
          ),
      ],
    );
  }

  Widget _weekdays(_Week week, Map<String, AnimeFollowStatus> statuses) => CampusSurface(
    padding: const EdgeInsets.all(CampusGap.tight),
    child: MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Row(
        children: [
          for (var day = 1; day <= 7; day++)
            Expanded(
              child: _Weekday(
                key: ValueKey('anime-day-$day'),
                day: day,
                selected: _day == day,
                count: week[day]?.length ?? 0,
                watching: week[day]?.any((s) => statuses[s.subjectId] == AnimeFollowStatus.watching) ?? false,
                onTap: () => setState(() => _day = day),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _filterBar() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
    child: Row(
      spacing: CampusGap.small,
      children: [
        for (final filter in _Filter.values)
          CampusGlassChip(
            label: filter.label,
            leading: CampusIcon(filter.icon, size: 16),
            selected: _filters.contains(filter),
            onSelected: (value) => setState(() {
              if (value) {
                _filters.add(filter);
              } else {
                _filters.remove(filter);
              }
            }),
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    // 本机预览只按已知首播日归季，缺失日期的条目不能推断季度。
    final week = _calendar ?? <int, List<AnimeSubject>>{};
    final local = _calendar == null && !_loading;
    if (local) {
      final season = _season;
      for (final record in widget.service.watching) {
        final subject = record.subject;
        if (subject == null) continue;
        final airDate = subject.airDate == null ? null : campusInstant(subject.airDate);
        if (season != null &&
            (airDate == null || season.year != airDate.year || season.quarter != (airDate.month - 1) ~/ 3 + 1)) {
          continue;
        }
        final day = subject.airWeekday > 0 ? subject.airWeekday : airDate?.weekday ?? 0;
        if (day >= 1 && day <= 7) (week[day] ??= []).add(subject);
      }
    }
    return AnimeFollowBadges(
      service: widget.service,
      subjects: week.values.expand((items) => items),
      builder: (context, statuses) {
        final all = week[_day] ?? const [];
        final visible = _visible(all, statuses);
        final caption = [
          '周${weekdayLabel(_day)}',
          if (local) '本机在看 ${all.length} 部' else if (_calendar != null) '${all.length} 部放送',
          if (_filters.isNotEmpty) '显示 ${visible.length} 部',
        ];
        return CampusScrollFade(
          bottom: MediaQuery.paddingOf(context).bottom,
          child: CustomScrollView(
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            slivers: [
              if (_browse != null) CampusRefreshControl(onRefresh: () => _load(refresh: true)),
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
                      child: _controls(),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                      child: _weekdays(week, statuses),
                    ),
                    const SizedBox(height: CampusGap.small),
                    _filterBar(),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.medium),
                      child: Wrap(
                        spacing: CampusGap.small,
                        runSpacing: CampusGap.tight,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (_loading)
                            const CampusProgressRing(size: 28, child: CampusIcon(CampusIcons.today))
                          else
                            DotSeparatedText(caption.join(' · '), style: Theme.of(context).textTheme.titleMedium),
                          if (_failed || (local && _browse != null))
                            OutlinedButton.icon(
                              onPressed: _load,
                              icon: const CampusIcon(CampusIcons.sync),
                              label: Text(_failed ? '重新加载放送' : '加载本周放送'),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (visible.isNotEmpty)
                AnimePosterGrid(
                  service: widget.service,
                  subjects: visible,
                  statuses: statuses,
                  allowImages: !local || _browse?.autoBrowseAllowed == true,
                  manualFrom: !local && _manualImages ? 0 : null,
                  onOpen: (subject) => openCollectionSubject(context, widget.service, subject),
                )
              else if (!_loading)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(CampusGap.large),
                    child: Text(
                      all.isNotEmpty
                          ? '没有符合条件的番剧'
                          : _failed
                          ? '未能读取放送时间'
                          : '暂无放送时间',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: CampusPalette.of(context).onSurfaceVariant),
                    ),
                  ),
                ),
              const CampusScrollTail(),
            ],
          ),
        );
      },
    );
  }
}

class _Weekday extends StatelessWidget {
  const _Weekday({
    super.key,
    required this.day,
    required this.selected,
    required this.count,
    required this.watching,
    required this.onTap,
  });

  final int day;
  final bool selected;
  final int count;
  final bool watching;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final label = weekdayLabel(day);
    final color = selected ? palette.primary : palette.onSurface;
    return Semantics(
      label: '星期$label，放送 $count 部${watching ? '，有在看' : ''}',
      button: true,
      selected: selected,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: selected ? palette.selectedFill : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CampusGap.large),
          side: selected ? palette.selectedEdge().copyWith(strokeAlign: BorderSide.strokeAlignInside) : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(CampusGap.large),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: CampusGap.small),
            child: Column(
              spacing: CampusGap.hairline,
              children: [
                Text(label, style: text.titleMedium?.copyWith(color: color)),
                Text('$count', style: text.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                CampusIcon(
                  watching
                      ? CampusIcons.eye
                      : selected
                      ? CampusIcons.check
                      : CampusIcons.today,
                  size: 16,
                  color: watching
                      ? palette.attentionText
                      : selected
                      ? color
                      : palette.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SeasonPicker extends StatefulWidget {
  const _SeasonPicker({required this.current, required this.selected});

  final _Season current;
  final _Season selected;

  @override
  State<_SeasonPicker> createState() => _SeasonPickerState();
}

class _SeasonPickerState extends State<_SeasonPicker> {
  late int _year = widget.selected.year;
  final _initial = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final selected = _initial.currentContext;
      if (selected != null) Scrollable.ensureVisible(selected, alignment: .5);
    });
  }

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(child: Text('选择季度', style: Theme.of(context).textTheme.titleLarge)),
              IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.pop(context),
                icon: const CampusIcon(CampusIcons.close),
              ),
            ],
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: CampusGap.large),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: CampusGap.medium,
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      spacing: CampusGap.small,
                      children: [
                        for (var year = widget.current.year; year > widget.current.year - 20; year--)
                          CampusGlassChip(
                            key: year == widget.selected.year ? _initial : null,
                            label: '$year 年',
                            selected: year == _year,
                            leading: const CampusIcon(CampusIcons.today, size: 16),
                            onSelected: (_) => setState(() => _year = year),
                          ),
                      ],
                    ),
                  ),
                  Wrap(
                    spacing: CampusGap.small,
                    runSpacing: CampusGap.small,
                    children: [
                      for (var quarter = 1; quarter <= 4; quarter++)
                        CampusGlassChip(
                          label: '${quarter * 3 - 2} 月',
                          leading: const CampusIcon(CampusIcons.weekGrid, size: 16),
                          selected: widget.selected == (year: _year, quarter: quarter),
                          unavailable: _year == widget.current.year && quarter > widget.current.quarter,
                          onSelected: (_) => Navigator.pop(context, (year: _year, quarter: quarter)),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
