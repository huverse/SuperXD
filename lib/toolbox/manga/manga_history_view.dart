import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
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
) => _openActivityChapter(context, service, runtime, row.mangaId);

/// 更新指定一章，历史按当前进度续读。仅限已下载时以点击后读到的离线索引为准，
/// 不能依据更新行的旧角标，也不能把历史里上次读过的章节当成续读目标。
Future<void> _openActivityChapter(
  BuildContext context,
  MangaService service,
  ToolboxRuntime runtime,
  int mangaId, {
  int? chapterId,
  bool local = false,
  bool Function()? canRead,
}) async {
  if (!context.mounted) return;
  final currentList = mangaListGuard(context);
  final revision = service.restoreRevision;
  bool current() => currentList() && mangaCanAct(context, service, revision) &&
      (canRead?.call() ?? context.findAncestorWidgetOfExactType<MangaHistoryView>()?.active ?? true);
  if (!current()) return;
  try {
    final workspace = service.workspace;
    final int target;
    final bool restart;
    final bool checkOffline;
    if (chapterId == null) {
      final book = await workspace.manga(mangaId);
      if (!context.mounted || !current()) return;
      final resume = book?.resume;
      if (book == null || resume == null) {
        showCampusToast(context, book?.downloadedOnly == true ? '暂无可读的离线章节' : '暂无可读章节');
        return;
      }
      target = resume.chapterId;
      restart = resume.restart;
      checkOffline = book.downloadedOnly && (book.remoteInstanceId != null || !book.data.source.isLocal);
    } else {
      target = chapterId;
      restart = false;
      checkOffline = !local && (await workspace.preferences()).downloadedOnly;
      if (!context.mounted || !current()) return;
    }
    final ids = checkOffline ? await workspace.offlineChapterIds(mangaId) : null;
    if (!context.mounted || !current()) return;
    if (ids != null && !ids.contains(target)) {
      showCampusToast(context, chapterId == null ? '暂无可读的离线章节' : '本章尚未下载');
      return;
    }
    await Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaReaderPage(
          runtime: runtime,
          service: service,
          chapterId: target,
          restart: restart,
        ),
      ),
    );
  } catch (error, stack) {
    if (context.mounted && current()) {
      showMangaError(context, error, stack, message: chapterId == null ? '无法继续阅读，请重试' : '无法核对章节下载状态');
    } else {
      campusLog('[Manga] action=openActivityChapter errorType=${error.runtimeType}\n$stack');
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

  Future<void> _delete(BuildContext context, MangaHistoryRecord row) async {
    final currentList = mangaListGuard(context);
    if (!currentList()) return;
    var wholeBook = true;
    final selected = await showCampusDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, update) => CampusGlassDialog(
          title: const Text('删除这条历史？'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              BalancedText(
                wholeBook
                    ? '将从阅读历史移除「${row.title}」的全部记录，已读状态和阅读时长不变。'
                    : '仅从阅读历史移除「${row.chapterName}」，已读状态和阅读时长不变。',
              ),
              const SizedBox(height: CampusGap.small),
              Material(
                type: MaterialType.transparency,
                child: CheckboxListTile(
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('删除本书全部历史'),
                  value: wholeBook,
                  onChanged: (value) => update(() => wholeBook = value ?? true),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              style: campusDestructive,
              onPressed: () => Navigator.pop(dialog, wholeBook),
              child: const Text('删除'),
            ),
          ],
        ),
      ),
    );
    if (selected == null || !context.mounted || !currentList()) return;
    try {
      await showCampusWaiting<void>(
        context,
        label: '删除历史',
        operation: () => selected
            ? service.workspace.resetHistory(mangaId: row.mangaId)
            : service.workspace.resetHistory(chapterId: row.chapterId),
      );
      service.refresh();
      if (context.mounted) {
        showCampusToast(context, selected ? '已删除本书阅读历史' : '已删除本章阅读历史');
      }
    } catch (error, stack) {
      if (context.mounted) showMangaError(context, error, stack);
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
      onLongPress: () => _delete(context, row),
      subtitle: LayoutBuilder(
        builder: (context, box) {
          final page = row.lastPageRead > 0 ? '第 ${row.lastPageRead + 1} 页 · ' : '';
          final position = '$page${formatCampusClock(time)}';
          final chapter = Text(row.chapterName);
          final suffix = ' · $position';
          if (box.maxWidth < campusTextWidth(context, row.chapterName) + campusTextWidth(context, suffix)) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.hairline,
              children: [chapter, DotSeparatedText(position)],
            );
          }
          return Row(children: [Flexible(child: chapter), Text(suffix)]);
        },
      ),
      trailing: SizedBox.square(
        dimension: kMinInteractiveDimension,
        child: IconButton(
          tooltip: '删除历史',
          onPressed: () => _delete(context, row),
          icon: CampusIcon(CampusIcons.delete, color: palette.onSurfaceVariant),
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
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
              child: MangaDateHeader(dateLabel(entries.first)),
            ),
          ),
          CampusSliverCard(
            key: ValueKey(day),
            sliver: CampusAnimatedSliverList<T>(
              items: entries,
              keyOf: (row) => ValueKey(id(row)),
              itemBuilder: (context, row, index, count) => CampusCardRow(
                first: index == 0,
                last: index == count - 1,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (index > 0)
                      Divider(
                        height: 1,
                        indent: _activityTitleInset,
                        endIndent: CampusGap.medium,
                        color: CampusPalette.of(context).outlineSubtle,
                      ),
                    builder(context, row),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

const _activityTitleInset = CampusGap.medium + kMinInteractiveDimension + CampusGap.medium;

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
    this.actionsWidth = kMinInteractiveDimension,
    this.canRead,
    this.local = false,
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
  final double actionsWidth;
  final bool Function()? canRead;
  final bool local;
  final bool history;
  final bool read;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  Future<void> _resume(BuildContext context) => _openActivityChapter(
    context,
    service,
    runtime,
    mangaId,
    chapterId: chapterId,
    local: local,
    canRead: canRead,
  );

  Widget _cover(BuildContext context) {
    final select = history ? null : onTap;
    return Semantics(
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
    );
  }

  Widget _description(BuildContext context) {
    final palette = CampusPalette.of(context);
    final theme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.tight,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!history && !read) ...[
              Container(
                margin: EdgeInsets.only(top: campusLineInset(context, CampusGap.small, style: theme.titleMedium)),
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
              ),
            ),
          ],
        ),
        DefaultTextStyle.merge(
          style: theme.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
          child: subtitle,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final open = onTap ?? () => _resume(context);
    final actions = history
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: IconButton(
                  tooltip: '继续阅读',
                  onPressed: open,
                  style: ButtonStyle(backgroundColor: WidgetStatePropertyAll(CampusPalette.of(context).selectedFill)),
                  icon: CampusIcon(CampusIcons.resume, color: CampusPalette.of(context).primary),
                ),
              ),
              ?trailing,
            ],
          )
        : trailing;
    return Semantics(
      button: true,
      label: history ? '继续阅读' : read ? '已读' : '未读',
      child: InkWell(
        onTap: open,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(CampusGap.medium, CampusGap.medium, CampusGap.small, CampusGap.medium),
          child: LayoutBuilder(
            builder: (context, box) {
              // 先给书名留出一段可读宽度。操作区不足时整体下移，保留 48dp 触区。
              final minimum = campusTextWidth(context, '漫画标题宽度', style: Theme.of(context).textTheme.titleMedium);
              final buttons = (history ? kMinInteractiveDimension : 0) + (trailing == null ? 0 : actionsWidth);
              final stacked = actions != null && box.maxWidth < kMinInteractiveDimension + CampusGap.medium +
                  minimum + CampusGap.small + buttons;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                spacing: CampusGap.tight,
                children: [
                  Row(
                    crossAxisAlignment: stacked ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                    children: [
                      _cover(context),
                      const SizedBox(width: CampusGap.medium),
                      Expanded(child: _description(context)),
                      if (!stacked && actions != null) ...[
                        const SizedBox(width: CampusGap.small),
                        actions,
                      ],
                    ],
                  ),
                  if (stacked) actions,
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
