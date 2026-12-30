import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_section_header.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart' show AnimeWidth, CampusActivityEmpty;
import 'package:superxd/toolbox/toolbox_image.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

class AnimeRelatedSliver extends StatelessWidget {
  const AnimeRelatedSliver({
    super.key,
    required this.service,
    required this.subject,
    required this.series,
    required this.onOpen,
  });

  final AnimeService service;
  final AnimeSubject subject;
  final AnimeSeries series;
  final ValueChanged<AnimeSubject> onOpen;

  Widget _sequence(List<AnimeSubject> order) => AnimeFollowBadges(
    service: service,
    subjects: order,
    builder: (context, statuses) {
      final text = Theme.of(context).textTheme;
      final palette = CampusPalette.of(context);
      final label = text.bodyMedium?.copyWith(
        color: palette.onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      return CampusSliverCard(
        sliver: SliverList.builder(
          itemCount: order.length,
          itemBuilder: (context, index) {
            final item = order[index];
            final here = item.subjectId == subject.subjectId;
            final watched = statuses[item.subjectId] == AnimeFollowStatus.watched;
            return CampusCardRow(
              first: index == 0,
              last: index == order.length - 1,
              child: InkWell(
                onTap: here ? null : () => onOpen(item),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.small),
                  child: Row(
                    spacing: CampusGap.small,
                    children: [
                      Text('${index + 1}', style: label),
                      AnimeCollectionCover(subject: item, width: 40),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.displayTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: text.titleMedium,
                            ),
                            Wrap(
                              spacing: CampusGap.small,
                              runSpacing: CampusGap.tight,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (item.airDate case final date?) Text('${campusInstant(date).year}', style: label),
                                if (watched)
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    spacing: CampusGap.tight,
                                    children: [
                                      CampusIcon(
                                        CampusIcons.success,
                                        size: 16,
                                        color: AnimeFollowStatus.watched.colorOf(palette),
                                      ),
                                      Text('看过', style: label),
                                    ],
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (here)
                        Text('当前', style: label)
                      else
                        CampusIcon(CampusIcons.next, size: 20, color: palette.primary),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
    },
  );

  Widget _group(BuildContext context, String title, List<(AnimeSubject, String)> items) {
    final text = Theme.of(context).textTheme;
    final label = text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant);
    final titleHeight = campusTextHeight(context, '字', style: text.titleMedium).ceilToDouble();
    final labelHeight = items.first.$2.isEmpty ? 0 : campusTextHeight(context, '字', style: label).ceilToDouble();
    final width = math.max(100.0, campusTextWidth(context, '番外', style: label).ceilToDouble());
    return SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CampusSectionHeader(title: title),
          SizedBox(
            height: width * 1.5 + CampusGap.small + 2 * titleHeight + labelHeight,
            child: ListView.separated(
              key: PageStorageKey(title),
              scrollDirection: Axis.horizontal,
              clipBehavior: MediaQuery.sizeOf(context).width > AnimeWidth.list ? Clip.hardEdge : Clip.none,
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: CampusGap.medium),
              itemBuilder: (context, index) {
                final (item, relation) = items[index];
                return Semantics(
                  button: true,
                  child: ToolboxImageButton(
                    onTap: () => onOpen(item),
                    child: SizedBox(
                      width: width,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AnimeCollectionCover(subject: item, width: width),
                          const SizedBox(height: CampusGap.small),
                          if (relation.isNotEmpty) Text(relation, style: label),
                          Expanded(
                            child: Text(
                              item.displayTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: text.titleMedium,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _copy(BuildContext context, String title) async {
    try {
      await Clipboard.setData(ClipboardData(text: title));
      if (context.mounted) showCampusToast(context, '已复制书名');
    } catch (error, stack) {
      campusLog('[Anime] action=copy_book errorType=${error.runtimeType}\n$stack');
      if (context.mounted) showCampusToast(context, '复制失败');
    }
  }

  Future<void> _openManga(BuildContext context, GoRouter router, MangaBookTarget target) async {
    try {
      if (!service.mangaAvailable) {
        showCampusToast(context, '漫画入口暂不可用，请复制书名搜索');
        return;
      }
      // 漫画工作区先解锁、按书籍编号匹配，未命中由全局搜源承接书名。
      await router.push<void>('/toolbox/manga', extra: target.toJson());
    } catch (error, stack) {
      campusLog('[Anime] action=manga_link errorType=${error.runtimeType}\n$stack');
      if (context.mounted) showCampusToast(context, '无法打开漫画，请复制书名搜索');
    }
  }

  Widget _book(BuildContext context, AnimeRelatedBook item) {
    final target = MangaBookTarget(initialQuery: item.title, bangumiBookId: item.bangumiId);
    final router = item.kind == AnimeBookKind.manga && service.mangaAvailable && target.valid
        ? GoRouter.maybeOf(context)
        : null;
    final text = Theme.of(context).textTheme;
    final original = item.relation == '原作';
    final kind = switch (item.kind) {
      AnimeBookKind.manga => original ? '原作漫画' : '关联漫画',
      AnimeBookKind.novel => original ? '原作轻小说' : '关联轻小说',
      AnimeBookKind.unknown => original ? '' : item.relation,
    };
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.small,
        children: [
          Row(
            spacing: CampusGap.medium,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(CampusGap.medium),
                child: SizedBox(
                  width: 64,
                  height: 96,
                  child: AnimePosterImage(url: item.image, title: item.title),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: CampusGap.tight,
                  children: [
                    BalancedText(item.title, style: text.titleMedium),
                    if (kind.isNotEmpty)
                      Text(kind, style: text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant)),
                  ],
                ),
              ),
            ],
          ),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            children: [
              if (router != null)
                FilledButton.tonalIcon(
                  onPressed: () => _openManga(context, router, target),
                  icon: const CampusIcon(CampusIcons.manga),
                  label: const Text('打开漫画'),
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
    );
  }

  @override
  Widget build(BuildContext context) {
    // 共享前传的平行分支可能也在拓扑序里。只展示目录已确认与当前条目有前后关系的链。
    final sequence = [
      for (final item in series.prequels) (item, '前传'),
      for (final item in series.sequels) (item, '续集'),
    ];
    final ids = {for (final (item, _) in sequence) item.subjectId};
    final orderIds = <String>{};
    final order = [
      for (final item in series.watchOrder)
        if ((item.subjectId == subject.subjectId || ids.contains(item.subjectId)) && orderIds.add(item.subjectId))
          item.subjectId == subject.subjectId ? subject : item,
    ];
    // 单条观看建议不单独成区，不能据此隐藏前后传。后续组按展示顺序去重。
    final shown = order.length > 1 ? orderIds : <String>{};
    sequence.removeWhere((entry) => !shown.add(entry.$1.subjectId));
    final specials = [
      for (final item in series.moviesOva)
        if (shown.add(item.subjectId)) (item, ''),
    ];
    final others = [
      for (final item in series.sideStories)
        if (shown.add(item.subjectId)) (item, '番外'),
      for (final item in series.otherAnime)
        if (shown.add(item.subjectId)) (item, '其他'),
    ];
    final originals = series.books.where((item) => item.relation == '原作').toList();
    final related = series.books.where((item) => item.relation != '原作').toList();
    return SliverMainAxisGroup(
      slivers: [
        if (order.length > 1) ...[
          const SliverToBoxAdapter(child: CampusSectionHeader(title: '观看顺序')),
          _sequence(order),
        ],
        if (series.truncated) const SliverToBoxAdapter(child: Text('系列较长，只显示一部分')),
        if (sequence.isNotEmpty) _group(context, '前传与续集', sequence),
        if (specials.isNotEmpty) _group(context, '剧场版与 OVA', specials),
        if (others.isNotEmpty) _group(context, '番外与其他', others),
        for (final (heading, books) in [('原作', originals), ('关联书籍', related)])
          if (books.isNotEmpty) ...[
            SliverToBoxAdapter(child: CampusSectionHeader(title: heading)),
            SliverList.separated(
              itemCount: books.length,
              separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
              itemBuilder: (context, index) => _book(context, books[index]),
            ),
          ],
        if (!series.truncated && series.books.isEmpty && shown.isEmpty)
          const SliverToBoxAdapter(
            child: CampusActivityEmpty(title: '暂无关联作品', icon: CampusIcons.library),
          ),
      ],
    );
  }
}
