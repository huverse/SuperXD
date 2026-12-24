import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';

enum AnimeTimelineSort {
  airing('放送时间'),
  popularity('热度'),
  score('评分');

  const AnimeTimelineSort(this.label);
  final String label;
}

enum AnimeTimelineFilter {
  watching('只看在追的番', '只看在追'),
  hideDropped('隐藏已抛弃的番', '隐藏抛弃'),
  rated('只看有评分的番', '有评分');

  const AnimeTimelineFilter(this.label, this.shortLabel);
  final String label;
  final String shortLabel;
}

/// 页面和弹层共用同一条筛选规则。计数时不必为整周排序。
class AnimeTimelineOptions {
  const AnimeTimelineOptions({this.sort = AnimeTimelineSort.popularity, this.filters = const {}, this.grid = false});

  final AnimeTimelineSort sort;
  final Set<AnimeTimelineFilter> filters;
  final bool grid;

  bool matches(AnimeSubject subject, AnimeFollowStatus? status) =>
      (!filters.contains(AnimeTimelineFilter.watching) || status == AnimeFollowStatus.watching) &&
      (!filters.contains(AnimeTimelineFilter.hideDropped) || status != AnimeFollowStatus.dropped) &&
      (!filters.contains(AnimeTimelineFilter.rated) || subject.ratingScore > 0);

  int compare(AnimeSubject a, AnimeSubject b) {
    final order = switch (sort) {
      AnimeTimelineSort.airing => (clockMinutes(a.airTime ?? '') ?? 1440).compareTo(
        clockMinutes(b.airTime ?? '') ?? 1440,
      ),
      AnimeTimelineSort.popularity => b.votes.compareTo(a.votes),
      AnimeTimelineSort.score => b.ratingScore.compareTo(a.ratingScore),
    };
    if (order != 0) return order;
    final idOrder = (a.bangumiId ?? 0).compareTo(b.bangumiId ?? 0);
    return idOrder == 0 ? a.subjectId.compareTo(b.subjectId) : idOrder;
  }
}

class AnimeTimelineFilterSheet extends StatefulWidget {
  const AnimeTimelineFilterSheet({super.key, required this.options, required this.hasTime, required this.count});

  final AnimeTimelineOptions options;
  final bool hasTime;
  final int Function(AnimeTimelineOptions) count;

  @override
  State<AnimeTimelineFilterSheet> createState() => _AnimeTimelineFilterSheetState();
}

class _AnimeTimelineFilterSheetState extends State<AnimeTimelineFilterSheet> {
  late var _sort = widget.options.sort;
  late var _grid = widget.options.grid;
  late final _filters = {...widget.options.filters};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final draft = AnimeTimelineOptions(sort: _sort, filters: _filters, grid: _grid);
    return CampusSheetPanel(
      initialMaxFraction: .76,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.small,
          children: [
            Row(
              children: [
                Expanded(child: BalancedText('排序与筛选', style: theme.titleLarge)),
                TextButton.icon(
                  onPressed: () => setState(_filters.clear),
                  icon: const CampusIcon(CampusIcons.close),
                  label: const Text('清除'),
                ),
              ],
            ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: CampusGap.small,
                  children: [
                    Text('排序', style: theme.titleMedium),
                    if (widget.hasTime)
                      MediaQuery.withClampedTextScaling(
                        maxScaleFactor: 1.3,
                        child: CampusSegmented<AnimeTimelineSort>(
                          values: AnimeTimelineSort.values,
                          label: (sort) => sort.label,
                          selected: _sort,
                          onSelected: (sort) => setState(() => _sort = sort),
                        ),
                      )
                    else ...[
                      // CampusSegmented 只能整组禁用，缺少钟点时单独标出不可用的一项。
                      Wrap(
                        spacing: CampusGap.small,
                        runSpacing: CampusGap.tight,
                        children: [
                          for (final sort in AnimeTimelineSort.values)
                            CampusGlassChip(
                              label: sort.label,
                              selected: sort == _sort,
                              unavailable: sort == AnimeTimelineSort.airing,
                              onSelected: (_) => setState(() => _sort = sort),
                            ),
                        ],
                      ),
                      BalancedText(
                        '当前数据没有放送时间',
                        style: theme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
                      ),
                    ],
                    const SizedBox(height: CampusGap.tight),
                    Text('显示', style: theme.titleMedium),
                    for (final filter in AnimeTimelineFilter.values)
                      CampusSwitchTile(
                        title: Text(filter.label),
                        value: _filters.contains(filter),
                        contentPadding: EdgeInsets.zero,
                        onChanged: (checked) => setState(() {
                          if (checked) {
                            _filters.add(filter);
                          } else {
                            _filters.remove(filter);
                          }
                        }),
                      ),
                    Text('版式', style: theme.titleMedium),
                    CampusSegmented<bool>(
                      values: const [false, true],
                      label: (grid) => grid ? '网格' : '卡片',
                      selected: _grid,
                      onSelected: (grid) => setState(() => _grid = grid),
                    ),
                  ],
                ),
              ),
            ),
            CampusToastAnchor(
              child: FilledButton.icon(
                style: campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(48, 52))),
                onPressed: () => Navigator.pop(context, draft),
                icon: const CampusIcon(CampusIcons.check),
                label: Text(
                  '查看 ${widget.count(draft)} 部',
                  style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
