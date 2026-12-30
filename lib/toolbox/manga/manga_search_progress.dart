import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';

/// 搜源和迁移共用。进度线叠在底沿，停止和继续占用同一触区。
class MangaSearchProgress extends StatelessWidget {
  const MangaSearchProgress({
    super.key,
    required this.completed,
    required this.total,
    required this.withResults,
    this.onStop,
    this.onResume,
    this.doneLabel,
  }) : assert(onStop == null || onResume == null);

  final int completed, total, withResults;
  final VoidCallback? onStop, onResume;
  final String? doneLabel;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final running = onStop != null;
    final label = running ? '已完成 $completed/$total' : onResume != null ? '已停止 · 完成 $completed/$total'
        : doneLabel ?? '$total个图源 · $withResults个有结果';
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(
      color: palette.onSurface, fontWeight: FontWeight.w500, fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Stack(alignment: Alignment.bottomCenter, children: [
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        child: Row(spacing: CampusGap.small, children: [
          Expanded(child: Text(label, style: style)),
          if (running || onResume != null)
            FilledButton.tonalIcon(
              onPressed: onStop ?? onResume,
              icon: CampusIcon(running ? CampusIcons.stop : CampusIcons.resume, size: 16),
              label: Text(running ? '停止' : '继续'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(48, 36), tapTargetSize: MaterialTapTargetSize.padded,
                textStyle: style, padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
              ),
            ),
        ]),
      ),
      if (running)
        IgnorePointer(child: LinearProgressIndicator(
          minHeight: 3, value: total == 0 ? 0 : completed / total, color: palette.accentText,
          backgroundColor: palette.selectedFill,
        )),
    ]);
  }
}
