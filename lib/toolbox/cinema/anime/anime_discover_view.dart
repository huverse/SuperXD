import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

class AnimeDiscoverView extends StatelessWidget {
  const AnimeDiscoverView({super.key, required this.service, required this.onShowWatching});

  final AnimeService service;
  final VoidCallback onShowWatching;

  @override
  Widget build(BuildContext context) => AnimeWatchingPanel(
    icon: CampusIcons.compass,
    empty: '暂无推荐',
    onShowWatching: onShowWatching,
    children: [
      for (final item in service.watching)
        Text(
          item.subject?.displayTitle ?? item.subjectId,
          style: Theme.of(context).textTheme.bodyLarge,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
    ],
  );
}

/// 推荐与时间表只预览最近的本机在看记录。查看完整列表时交给追番页分页读取。
class AnimeWatchingPanel extends StatelessWidget {
  const AnimeWatchingPanel({
    super.key,
    required this.icon,
    required this.empty,
    required this.onShowWatching,
    required this.children,
  });

  final IconData icon;
  final String empty;
  final VoidCallback onShowWatching;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    return CampusScrollFade(
      bottom: MediaQuery.paddingOf(context).bottom,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
            children: [
              if (children.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: CampusGap.section),
                  child: Column(
                    spacing: CampusGap.medium,
                    children: [
                      CampusIcon(icon, color: colors.onSurfaceVariant, size: 36),
                      Text(empty, style: text.bodyLarge?.copyWith(color: colors.onSurfaceVariant)),
                    ],
                  ),
                )
              else
                CampusSurface(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: CampusGap.medium,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: CampusGap.small,
                        runSpacing: CampusGap.small,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: CampusGap.small,
                            children: [
                              CampusIcon(icon, color: colors.primary),
                              Flexible(child: Text('最近在看', style: text.titleMedium)),
                            ],
                          ),
                          FilledButton.icon(
                            onPressed: onShowWatching,
                            icon: const CampusIcon(CampusIcons.bookmark),
                            label: const Text('查看在看'),
                          ),
                        ],
                      ),
                      ...children,
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
