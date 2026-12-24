import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

class AnimeRelatedSliver extends StatelessWidget {
  const AnimeRelatedSliver({
    super.key,
    required this.subject,
    required this.series,
    required this.canOpenManga,
    required this.onOpen,
  });

  final AnimeSubject subject;
  final AnimeSeries series;
  final bool Function() canOpenManga;
  final ValueChanged<AnimeSubject> onOpen;

  Widget _sequence(BuildContext context, List<AnimeSubject> order, {String? group}) {
    final labels = {
      if (group == null) ...{
        for (final item in series.prequels) item.subjectId: '前传',
        for (final item in series.sequels) item.subjectId: '续集',
      },
    };
    final palette = CampusPalette.of(context);
    final titleStyle = Theme.of(context).textTheme.titleMedium!;
    final labelStyle = Theme.of(context).textTheme.bodyMedium!.copyWith(color: palette.onSurfaceVariant);
    final lines = campusTextHeight(context, '字', style: titleStyle).ceilToDouble() * 2;
    final label = campusTextHeight(context, '字', style: labelStyle).ceilToDouble();
    const width = 100.0;
    return SizedBox(
      height: width * 1.5 + lines + label + 2 * CampusGap.small + 2 * CampusGap.medium,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: order.length,
        separatorBuilder: (_, index) {
          final next = series.successors[order[index].bangumiId]?.contains(order[index + 1].bangumiId);
          return group == null && next == true
              ? CampusIcon(CampusIcons.next, color: palette.onSurfaceVariant, size: 18)
              : const SizedBox(width: CampusGap.medium);
        },
        itemBuilder: (context, index) {
          final here = order[index].subjectId == subject.subjectId;
          final item = here ? subject : order[index];
          final description = here ? '本篇' : group ?? labels[item.subjectId] ?? '关联作品';
          return CampusSurface(
            key: ValueKey(item.subjectId),
            selected: here,
            padding: const EdgeInsets.all(CampusGap.medium),
            onTap: here ? null : () => onOpen(item),
            child: SizedBox(
              width: width,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: CampusGap.small,
                children: [
                  Row(
                    spacing: CampusGap.tight,
                    children: [
                      CampusIcon(here ? CampusIcons.cinema : CampusIcons.open, size: 16, color: palette.primary),
                      Expanded(child: Text(description, style: labelStyle, maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                  AnimeCollectionCover(subject: item, width: width),
                  Expanded(child: Text(item.displayTitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: titleStyle)),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _copy(BuildContext context, String title) async {
    try {
      await Clipboard.setData(ClipboardData(text: title));
      if (context.mounted) showCampusToast(context, '已复制书名，可粘贴搜索');
    } catch (error, stack) {
      campusLog('[Anime] action=copy_book errorType=${error.runtimeType}\n$stack');
      if (context.mounted) showCampusToast(context, '复制失败');
    }
  }

  Future<void> _openManga(BuildContext context, GoRouter router, AnimeRelatedBook book) async {
    try {
      if (!canOpenManga()) {
        showCampusToast(context, '漫画入口暂不可用，请复制书名搜索');
        return;
      }
      final target = MangaBookTarget(initialQuery: book.title, bangumiBookId: book.bangumiId);
      if (!target.valid) {
        showCampusToast(context, '关联书目信息无效，请复制书名搜索');
        return;
      }
      await router.push<void>('/toolbox/manga', extra: target.toJson());
    } catch (error, stack) {
      campusLog('[Anime] action=manga_link errorType=${error.runtimeType}\n$stack');
      if (context.mounted) showCampusToast(context, '无法打开漫画，请复制书名搜索');
    }
  }

  Widget _book(BuildContext context, AnimeRelatedBook item) {
    final router = canOpenManga() && item.kind != AnimeBookKind.novel ? GoRouter.maybeOf(context) : null;
    final text = Theme.of(context).textTheme;
    final original = item.relation == '原作';
    final kind = switch (item.kind) {
      AnimeBookKind.manga => original ? '原作漫画' : '关联漫画',
      AnimeBookKind.novel => original ? '原作轻小说' : '关联轻小说',
      AnimeBookKind.unknown => original ? '原作书籍' : '关联书籍',
    };
    return CampusSurface(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.medium,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(CampusGap.medium),
            child: SizedBox(
              width: 72,
              height: 108,
              child: item.image.isEmpty
                  ? ColoredBox(
                      color: CampusPalette.of(context).surfaceSelected,
                      child: const Center(child: CampusIcon(CampusIcons.course)),
                    )
                  : AnimePosterImage(url: item.image),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.tight,
              children: [
                Text(kind, style: text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant)),
                Text(item.title, style: text.titleMedium),
                Wrap(
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.tight,
                  children: [
                    if (router != null)
                      FilledButton.icon(
                        onPressed: () => _openManga(context, router, item),
                        icon: const CampusIcon(CampusIcons.manga),
                        label: const Text('前往漫画'),
                      ),
                    OutlinedButton.icon(
                      onPressed: () => _copy(context, item.title),
                      icon: const CampusIcon(CampusIcons.copy),
                      label: const Text('复制书名'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SliverMainAxisGroup(
    slivers: [
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.medium,
          children: [
            Text('系列观看顺序', style: Theme.of(context).textTheme.titleMedium),
            if (series.watchOrder.length > 1) _sequence(context, series.watchOrder) else const Text('暂无观看顺序'),
            if (series.moviesOva.isNotEmpty) _sequence(context, series.moviesOva, group: '电影与 OVA'),
            if (series.sideStories.isNotEmpty) _sequence(context, series.sideStories, group: '番外'),
            if (series.otherAnime.isNotEmpty) _sequence(context, series.otherAnime, group: '其他关联'),
            if (series.truncated) const Text('仅展示已取得的关联'),
            if (series.books.isNotEmpty)
              Text('漫画与轻小说', style: Theme.of(context).textTheme.titleMedium),
          ],
        ),
      ),
      SliverList.builder(
        itemCount: series.books.length,
        itemBuilder: (context, i) => Padding(
          padding: const EdgeInsets.only(top: CampusGap.medium),
          child: _book(context, series.books[i]),
        ),
      ),
    ],
  );
}
