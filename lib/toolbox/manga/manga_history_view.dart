import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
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

/// 历史与桌面卡片展示上次阅读位置，进入时按当前离线设置和阅读进度重新选择。
Future<void> resumeMangaHistory(
  BuildContext context,
  MangaService service,
  ToolboxRuntime runtime,
  MangaHistoryRecord row,
) async {
  if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return;
  final revision = service.restoreRevision;
  try {
    final book = await service.workspace.manga(row.mangaId);
    if (!context.mounted || service.restoreRevision != revision || ModalRoute.isCurrentOf(context) != true) return;
    if (context.findAncestorWidgetOfExactType<MangaHistoryView>()?.active == false) return;
    final target = book?.resume;
    if (target == null) {
      showCampusToast(context, book?.downloadedOnly == true ? '暂无可读的离线章节' : '暂无可读章节');
      return;
    }
    await Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaReaderPage(
          runtime: runtime,
          service: service,
          chapterId: target.chapterId,
          restart: target.restart,
        ),
      ),
    );
  } catch (error, stack) {
    if (context.mounted && service.restoreRevision == revision && ModalRoute.isCurrentOf(context) == true) {
      showMangaError(context, error, stack, message: '无法继续阅读，请重试');
    }
  }
}

class MangaHistoryView extends StatelessWidget {
  const MangaHistoryView({
    super.key,
    required this.service,
    required this.runtime,
    this.searching = false,
    this.controller,
    this.onBack,
    this.onSearch,
    this.onLibrary,
    this.onBrowse,
    this.incognito = false,
    this.active = true,
    this.bookCount = 0,
  });

  final MangaService service;
  final ToolboxRuntime runtime;
  final bool searching;
  final ScrollController? controller;
  final VoidCallback? onBack;
  final VoidCallback? onSearch;
  final VoidCallback? onLibrary;
  final VoidCallback? onBrowse;
  final bool incognito;
  final bool active;
  final int bookCount;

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

  Widget _row(BuildContext context, MangaHistoryRecord row) {
    final time = DateTime.fromMillisecondsSinceEpoch(row.readAt, isUtc: true);
    final palette = CampusPalette.of(context);
    return MangaActivityRow(
      service: service,
      runtime: runtime,
      mangaId: row.mangaId,
      chapterId: row.chapterId,
      title: row.title,
      coverPath: row.coverPath,
      history: true,
      onTap: () => resumeMangaHistory(context, service, runtime, row),
      subtitle: LayoutBuilder(
        builder: (context, box) {
          final page = row.lastPageRead > 0 ? '第 ${row.lastPageRead + 1} 页 · ' : '';
          final position = '$page${formatCampusClock(time)}';
          final chapter = Text(row.chapterName, maxLines: 1, overflow: TextOverflow.ellipsis);
          if (box.maxWidth < campusTextWidth(context, '第66话 · $position')) {
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [chapter, Text(position)]);
          }
          return Row(children: [Flexible(child: chapter), Text(' · $position', maxLines: 1)]);
        },
      ),
      trailing: Builder(
        builder: (anchor) => IconButton(
          tooltip: '历史操作',
          onPressed: () => _reset(anchor, row),
          icon: CampusIcon(CampusIcons.manage, color: palette.onSurfaceVariant),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: mangaAppBar(
      context,
      '历史',
      onBack: onBack ?? () => Navigator.maybePop(context),
      incognito: incognito,
      actions: [
        CampusGlassCircleButton(
          label: searching ? '收起搜索' : '搜索历史',
          size: 44,
          active: searching,
          onPressed: onSearch,
          icon: CampusIcon(searching ? CampusIcons.close : CampusIcons.search),
        ),
        CampusGlassCircleButton(
          label: '清空历史',
          size: 44,
          onPressed: () => clearMangaHistory(context, service),
          icon: const CampusIcon(CampusIcons.delete),
        ),
      ],
    ),
    body: SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: MangaPagedList<MangaHistoryRecord>(
            service: service,
            controller: controller,
            active: active,
            searching: searching,
            hint: '搜索漫画名或章节名',
            load: (query, offset, limit) =>
                service.workspace.history(query: query, offset: offset, limit: limit),
            sliverBuilder: (context, rows) => mangaActivityDays(
              rows,
              instant: (row) => row.readAt,
              id: (row) => row.mangaId,
              builder: _row,
            ),
            emptyBuilder: (context, query) => mangaActivityEmpty(
              context,
              CampusIcons.history,
              query.isEmpty ? '还没有阅读历史' : '没有匹配的历史',
              subtitle: query.isEmpty ? '开始阅读后，这里会记录你的最近进度' : '试试换个书名或章节关键词',
              action: query.isNotEmpty ? null : Wrap(
                alignment: WrapAlignment.center,
                spacing: CampusGap.small,
                runSpacing: CampusGap.small,
                children: [
                  if (bookCount > 0) mangaAction('去书架', CampusIcons.library, onLibrary, primary: true),
                  mangaAction('导入本地漫画', CampusIcons.folder, () => importLocalManga(context, service)),
                  mangaAction('接入图源', CampusIcons.compass, onBrowse),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Widget mangaActivityEmpty(
  BuildContext context,
  IconData icon,
  String title, {
  String? subtitle,
  Widget? action,
}) {
  final palette = CampusPalette.of(context);
  final text = Theme.of(context).textTheme;
  return Align(
    alignment: const Alignment(0, -0.16),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.section, vertical: CampusGap.large),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: palette.primary.withValues(alpha: 0.10),
                border: Border.all(color: palette.outlineSubtle),
              ),
              child: Center(child: CampusIcon(icon, size: 28, color: palette.primary)),
            ),
            const SizedBox(height: CampusGap.large),
            Text(title, style: text.titleLarge, textAlign: TextAlign.center),
            if (subtitle != null && subtitle.isNotEmpty) ...[
              const SizedBox(height: CampusGap.small),
              BalancedText(
                subtitle,
                style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: CampusGap.section),
              action,
            ],
          ],
        ),
      ),
    ),
  );
}

/// 更新与历史均以 UTC 毫秒倒序分页。合并当前窗口后划分校园日期，避免页缝重复日期头。
Widget mangaActivityDays<T>(
  List<T> rows, {
  required int Function(T row) instant,
  required int Function(T row) id,
  required Widget Function(BuildContext context, T row) builder,
}) {
  final days = <DateTime, List<T>>{};
  for (final row in rows) {
    final local = campusInstant(DateTime.fromMillisecondsSinceEpoch(instant(row), isUtc: true));
    final day = DateTime.utc(local.year, local.month, local.day);
    (days[day] ??= []).add(row);
  }
  final now = DateTime.now().toUtc();
  String dateLabel(T first) => formatCampusRelative(
    DateTime.fromMillisecondsSinceEpoch(instant(first), isUtc: true).toIso8601String(),
    now: now,
  ).split(' ').first;
  return SliverPadding(
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
    sliver: SliverMainAxisGroup(
      slivers: [
        for (final MapEntry(key: day, value: entries) in days.entries) ...[
          SliverToBoxAdapter(child: MangaDateHeader(dateLabel(entries.first))),
          CampusSliverCard(
            key: ValueKey(day),
            sliver: CampusAnimatedSliverList<T>(
              items: entries,
              keyOf: (row) => ValueKey(id(row)),
              itemBuilder: (context, row, index, count) => CampusCardRow(
                first: index == 0,
                last: index == count - 1,
                child: builder(context, row),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

/// 行与封面是两个独立的读屏按钮。更新缩略图宽 40，水平补足 48 的点击范围。
class MangaActivityRow extends StatelessWidget {
  const MangaActivityRow({
    super.key,
    required this.service,
    required this.runtime,
    required this.mangaId,
    required this.chapterId,
    required this.title,
    required this.coverPath,
    required this.subtitle,
    this.trailing,
    this.history = false,
    this.read = false,
    this.onTap,
    this.onLongPress,
  });

  final MangaService service;
  final ToolboxRuntime runtime;
  final int mangaId;
  final int chapterId;
  final String title;
  final String? coverPath;
  final Widget subtitle;
  final Widget? trailing;
  final bool history;
  final bool read;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  void _resume(BuildContext context) => Navigator.push(
    context,
    CampusPageRoute<void>(
      builder: (_) => MangaReaderPage(runtime: runtime, service: service, chapterId: chapterId),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final theme = Theme.of(context).textTheme;
    final select = history ? null : onTap;
    return Semantics(
      button: true,
      label: history ? '继续阅读' : read ? '已读' : '未读',
      child: InkWell(
        onTap: onTap ?? () => _resume(context),
        onLongPress: onLongPress,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            history ? CampusGap.large : CampusGap.medium,
            CampusGap.small,
            CampusGap.small,
            CampusGap.small,
          ),
          child: Row(
            children: [
              Semantics(
                button: true,
                label: select == null ? '查看$title详情' : '切换选择$title',
                container: true,
                child: SizedBox(
                  width: kMinInteractiveDimension,
                  child: Stack(
                    children: [
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: history ? 0 : CampusGap.tight),
                        child: ExcludeSemantics(child: MangaCoverTile(path: coverPath, thumbnail: true)),
                      ),
                      // 封面不透明，按压层要在图上，并覆盖整个触区。
                      Positioned.fill(
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(CampusGap.small),
                            onLongPress: onLongPress,
                            onTap: select ?? () => Navigator.push(
                              context,
                              CampusPageRoute<void>(
                                builder: (_) => MangaDetailPage(service: service, runtime: runtime, mangaId: mangaId),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(width: history ? CampusGap.medium : CampusGap.small),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (!history && !read) ...[
                          Container(
                            width: CampusGap.small,
                            height: CampusGap.small,
                            decoration: BoxDecoration(shape: BoxShape.circle, color: palette.dangerFill),
                          ),
                          const SizedBox(width: CampusGap.small),
                        ],
                        Expanded(
                          child: Text(
                            title,
                            style: theme.titleMedium?.copyWith(color: read ? palette.onSurfaceVariant : palette.onSurface),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: CampusGap.tight),
                    DefaultTextStyle.merge(
                      style: theme.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
                      child: subtitle,
                    ),
                  ],
                ),
              ),
              if (history)
                IconButton(
                  tooltip: '继续阅读',
                  onPressed: onTap ?? () => _resume(context),
                  icon: CampusIcon(CampusIcons.resume, color: palette.primary),
                ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }
}
