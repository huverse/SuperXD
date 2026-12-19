import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

/// 清空还会删除已经重置、仅保留阅读时长的记录。
Future<void> clearMangaHistory(
  BuildContext context,
  MangaService service,
) async {
  final agreed = await showCampusConfirm(
    context,
    title: '清空全部阅读历史？',
    message: '所有漫画的阅读历史、时长和热力图都会清空，已读状态不变。',
    action: '清空',
    destructive: true,
  );
  if (!agreed || !context.mounted) return;
  try {
    await showCampusWaiting<void>(
      context,
      label: '清空历史',
      operation: service.workspace.clearHistory,
    );
    service.refresh();
    if (context.mounted) showCampusToast(context, '已清空阅读历史');
  } catch (error, stack) {
    if (context.mounted) showMangaError(context, error, stack);
  }
}

class MangaHistoryView extends StatelessWidget {
  const MangaHistoryView({
    super.key,
    required this.service,
    required this.runtime,
    this.searching = false,
  });

  final MangaService service;
  final ToolboxRuntime runtime;
  final bool searching;

  Future<void> _reset(BuildContext anchor, MangaHistoryRecord row) async {
    final wholeBook = await showCampusMenu<bool>(
      anchor,
      items: const [
        CampusMenuItem(
          value: false,
          label: '重置本章历史',
          icon: CampusIcons.restore,
          destructive: true,
        ),
        CampusMenuItem(
          value: true,
          label: '重置本书历史',
          icon: CampusIcons.history,
          destructive: true,
        ),
      ],
    );
    if (wholeBook == null || !anchor.mounted) return;
    final agreed = await showCampusConfirm(
      anchor,
      title: wholeBook ? '重置本书历史？' : '重置本章历史？',
      message: wholeBook ? '本书所有章节的阅读时间都会重置，保留阅读时长。' : '仅重置本章的阅读时间，保留阅读时长。',
      action: '重置',
      destructive: true,
    );
    if (!agreed || !anchor.mounted) return;
    try {
      await showCampusWaiting<void>(
        anchor,
        label: '重置历史',
        operation: () => wholeBook
            ? service.workspace.resetHistory(mangaId: row.mangaId)
            : service.workspace.resetHistory(chapterId: row.chapterId),
      );
      service.refresh();
    } catch (error, stack) {
      if (anchor.mounted) showMangaError(anchor, error, stack);
    }
  }

  Widget _card(BuildContext context, MangaHistoryRecord row, DateTime instant) {
    final text = Theme.of(context).textTheme;
    final secondary = text.bodyMedium?.copyWith(
      color: CampusPalette.of(context).onSurfaceVariant,
    );
    return CampusSurface(
      margin: const EdgeInsets.only(bottom: CampusGap.small),
      padding: const EdgeInsets.fromLTRB(
        CampusGap.medium,
        CampusGap.medium,
        CampusGap.tight,
        CampusGap.medium,
      ),
      onTap: () => Navigator.push(
        context,
        CampusPageRoute<void>(
          builder: (_) => MangaDetailPage(
            service: service,
            runtime: runtime,
            mangaId: row.mangaId,
          ),
        ),
      ),
      child: Row(
        children: [
          SizedBox.fromSize(
            size: const Size(56, 80),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(CampusGap.small),
              child: MangaCover(path: row.coverPath),
            ),
          ),
          const SizedBox(width: CampusGap.medium),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleMedium,
                ),
                const SizedBox(height: CampusGap.tight),
                Text(
                  row.chapterName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: secondary,
                ),
                Text(formatCampusClock(instant), style: secondary),
                TextButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    CampusPageRoute<void>(
                      builder: (_) => MangaReaderPage(
                        runtime: runtime,
                        service: service,
                        chapterId: row.chapterId,
                      ),
                    ),
                  ),
                  icon: const CampusIcon(CampusIcons.course),
                  label: const Text('继续阅读'),
                ),
              ],
            ),
          ),
          Builder(
            builder: (anchor) => IconButton(
              tooltip: '历史操作',
              onPressed: () => _reset(anchor, row),
              icon: const CampusIcon(CampusIcons.manage),
            ),
          ),
        ],
      ),
    );
  }

  Widget _history(BuildContext context, List<MangaHistoryRecord> rows) {
    final now = DateTime.now().toUtc();
    DateTime instant(int index) =>
        DateTime.fromMillisecondsSinceEpoch(rows[index].readAt, isUtc: true);
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      sliver: SliverList.builder(
        itemCount: rows.length,
        itemBuilder: (context, index) {
          final time = instant(index);
          final firstOfDay =
              index == 0 ||
              !DateUtils.isSameDay(
                campusInstant(time),
                campusInstant(instant(index - 1)),
              );
          return Column(
            key: ValueKey(rows[index].mangaId),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (firstOfDay)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: CampusGap.small,
                    horizontal: CampusGap.tight,
                  ),
                  child: Text(
                    formatCampusRelative(
                      time.toIso8601String(),
                      now: now,
                    ).split(' ').first,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              _card(context, rows[index], time),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MangaPagedList<MangaHistoryRecord>(
    service: service,
    searching: searching,
    hint: '搜索漫画名或章节名',
    load: (query, offset, limit) =>
        service.workspace.history(query: query, offset: offset, limit: limit),
    sliverBuilder: _history,
    emptyBuilder: (context, query) => Padding(
      padding: const EdgeInsets.all(CampusGap.section),
      child: Center(child: Text(query.isEmpty ? '还没有阅读历史' : '没有匹配的历史')),
    ),
  );
}
