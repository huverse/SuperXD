import 'package:flutter/material.dart';

import 'package:superxd/domain/schedule_edit.dart' show weekdayLabel;
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/toolbox/cinema/anime/anime_discover_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

class AnimeTimelineView extends StatelessWidget {
  const AnimeTimelineView({super.key, required this.service, required this.onShowWatching});

  final AnimeService service;
  final VoidCallback onShowWatching;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final groups = <int, List<String>>{};
    for (final item in service.watching) {
      final subject = item.subject;
      final day = subject?.airWeekday ?? 0;
      final key = day >= DateTime.monday && day <= DateTime.sunday ? day : 0;
      (groups[key] ??= []).add(subject?.displayTitle ?? item.subjectId);
    }
    return AnimeWatchingPanel(
      icon: CampusIcons.today,
      empty: '暂无放送时间',
      onShowWatching: onShowWatching,
      children: [
        for (final day in const [1, 2, 3, 4, 5, 6, 7, 0])
          if (groups[day] case final titles?)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.tight,
              children: [
                Text(day == 0 ? '时间待定' : '周${weekdayLabel(day)}', style: text.bodyMedium),
                for (final title in titles)
                  Text(title, style: text.bodyLarge, maxLines: 2, overflow: TextOverflow.ellipsis),
              ],
            ),
      ],
    );
  }
}
