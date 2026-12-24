import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/cinema_page.dart';

final animeFollowIcons = Map<AnimeFollowStatus, IconData>.unmodifiable({
  for (final status in const [
    AnimeFollowStatus.watching,
    AnimeFollowStatus.wish,
    AnimeFollowStatus.watched,
    AnimeFollowStatus.onHold,
    AnimeFollowStatus.dropped,
  ])
    status: status.icon,
});

/// CinemaModeTitle 内部已经扣除了箭头、间隔和按钮内边距，按实际剩余宽度选标题。
class AnimeSectionTitle extends StatelessWidget {
  const AnimeSectionTitle({super.key, required this.host});
  final AnimeSectionHost? host;

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.3,
    child: LayoutBuilder(
      builder: (context, bounds) {
        final theme = Theme.of(context);
        final style = theme.textTheme.titleLarge!;
        // 320dp 下追番的三个圆钮和无痕点同时出现，先把空隙让给两字短标题。
        const arrowAndGap = 18 + CampusGap.small;
        final spare = bounds.maxWidth - arrowAndGap - campusTextWidth(context, '动漫', style: style).ceil();
        final inset = (spare / 2).clamp(CampusGap.tight, CampusGap.medium);
        return TextButtonTheme(
          data: TextButtonThemeData(
            style: (theme.textButtonTheme.style ?? const ButtonStyle()).copyWith(
              minimumSize: const WidgetStatePropertyAll(Size(48, 44)),
              padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: inset)),
              tapTargetSize: MaterialTapTargetSize.padded,
            ),
          ),
          child: CinemaModeTitle(
            mode: CinemaMode.anime,
            onSwitch: host?.switchToNormal,
            child: LayoutBuilder(
              builder: (context, box) {
                bool fits(String title, TextStyle font) =>
                    campusTextWidth(context, title, style: font).ceil() <= box.maxWidth;
                return Text(
                  fits('动漫模式', style) ? '动漫模式' : '动漫',
                  style: fits('动漫', style) ? style : theme.textTheme.titleMedium,
                  maxLines: 1,
                  semanticsLabel: '动漫模式，切换',
                );
              },
            ),
          ),
        );
      },
    ),
  );
}

void animeScrollToTop(ScrollController controller) {
  if (!controller.hasClients) return;
  final position = controller.position;
  final top = position.minScrollExtent;
  if (position.pixels <= top) return;
  if (!CampusMotion.allowed(position.context.storageContext)) {
    controller.jumpTo(top);
    return;
  }
  unawaited(controller.animateTo(top, duration: const Duration(milliseconds: 320), curve: Curves.easeOutCubic));
}

/// 片名能在两行内显示时均衡换行，超出时保留两行和省略号。
class AnimeCollectionTitle extends StatelessWidget {
  const AnimeCollectionTitle(this.title, {super.key});
  final String title;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final style = Theme.of(context).textTheme.titleMedium;
      final painter = campusTextPainter(context, title, style: style, maxWidth: bounds.maxWidth, maxLines: 2);
      final overflow = painter.didExceedMaxLines;
      painter.dispose();
      return overflow
          ? Text(title, style: style, maxLines: 2, overflow: TextOverflow.ellipsis)
          : BalancedText(title, style: style);
    },
  );
}

/// 历史搜索会替换 service.history 的内容。其他栏应继续使用未检索的记录。
List<AnimeWatchProgress> animePlaybackHistory(AnimeService service) {
  if (service.historyKeyword.isEmpty && !service.loadingHistory) return service.history;
  final rows = service.historyShelf(AnimeHistoryScope.all).items;
  return rows.isEmpty || service.onlyDownloaded ? service.recentHistory : rows;
}

/// 只有主动续播缺少摘要或整部删除才按编号查库，检索结果必须再按完整编号匹配。
Future<List<AnimeWatchProgress>> animeSubjectHistory(
  AnimeService service,
  String subjectId, {
  required bool Function() current,
  bool latestOnly = false,
}) async {
  final rows = <AnimeWatchProgress>[];
  final limit = latestOnly ? AnimeShelf.pageSize : 128;
  for (var offset = 0; current(); offset += limit) {
    final page = await service.workspace.listHistory(keyword: subjectId, offset: offset, limit: limit);
    if (!current()) return const [];
    for (final row in page) {
      if (row.subjectId != subjectId || row.lastPlayedAt == null) continue;
      rows.add(row);
      if (latestOnly) return rows;
    }
    if (page.length < limit) break;
  }
  return rows;
}

/// 搜索独立于货架。与货架一致，优先按成品索引判断，旧下载端口才回退到任务身份。
Future<AnimeOfflineIndex> animeOfflineIndex(AnimeService service) async {
  final downloads = service.ports.downloads;
  await downloads?.downloadsReady();
  if (downloads case final AnimeOfflineIndexPort port) return port.offlineIndex;
  final episodes = {
    for (final task in downloads?.downloadTasks ?? const <AnimeDownloadItem>[])
      if (task.state == AnimeDownloadState.completed)
        (task.subject.subjectId, task.episodeId, task.sourceId, task.roadKey, task.sourceDigest),
  };
  final subjects = episodes.map((key) => key.$1).toSet();
  return (
    hasSubject: subjects.contains,
    hasEpisode: (AnimeWatchProgress row) =>
        episodes.contains((row.subjectId, row.episodeId, row.sourceId, row.roadKey, row.sourceDigest)),
  );
}

// [人工决策-2026-12-24 14:57:35] 推荐和历史的单条删除共用撤销，批量删除与清空仍须确认。
Future<void> deleteAnimeHistoryRow(BuildContext context, AnimeService service, AnimeWatchProgress row) async {
  // 删除后最后一张卡片可能已销毁，提示和撤销跟随所在页面。
  final page = Scaffold.of(context).context;
  final result = await service.removeHistory([row]);
  if (!page.mounted) return;
  if (result.done == 0) {
    showCampusToast(page, '记录已变更或删除失败');
    return;
  }
  showCampusToast(
    page,
    '已删除 1 条记录',
    action: '撤销',
    onAction: () async {
      if (!page.mounted) return;
      // 本机工作区在无痕时禁止恢复写入，不能静默更改用户的隐私设置。
      if (service.settings.incognito) {
        final close = await showCampusConfirm(
          page,
          title: '关闭无痕并撤销删除？',
          message: '恢复记录需要关闭无痕。之后的观看和搜索会保存在本机。',
          action: '关闭并撤销',
        );
        if (!page.mounted || !close) return;
        if (!await service.setIncognito(false)) {
          if (page.mounted) showCampusToast(page, '未能关闭无痕，记录未恢复');
          return;
        }
      }
      final restored = await service.restoreHistory([row]);
      if (page.mounted) showCampusToast(page, restored ? '已恢复记录' : '未能恢复，记录可能已变更');
    },
  );
}

/// 列表和网格共用封面比例，历史记录在海报下缘标出本集进度。
class AnimeCollectionCover extends StatelessWidget {
  const AnimeCollectionCover({
    super.key,
    required this.subject,
    required this.width,
    this.progress,
    this.showScore = false,
    this.allowImages = true,
    this.large = false,
  });

  final AnimeSubject? subject;
  final double width;
  final double? progress;
  final bool showScore;
  final bool allowImages;
  final bool large;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(CampusGap.medium),
    child: SizedBox(
      width: width,
      height: width * 1.5,
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimePosterImage.cover(allowImages ? subject : null, large: large),
          if (showScore && (subject?.ratingScore ?? 0) > 0)
            Positioned(
              left: CampusGap.tight,
              right: CampusGap.tight,
              bottom: CampusGap.tight,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: AnimePosterScore(score: subject!.ratingScore.toStringAsFixed(1)),
              ),
            ),
          if (progress case final value?)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: LinearProgressIndicator(
                value: value.clamp(0.0, 1.0),
                semanticsLabel: '本集进度',
                minHeight: CampusGap.small,
              ),
            ),
        ],
      ),
    ),
  );
}

class AnimeQuickPlayButton extends StatefulWidget {
  const AnimeQuickPlayButton({super.key, required this.service, required this.subject, this.progress});
  final AnimeService service;
  final AnimeSubject subject;
  final AnimeWatchProgress? progress;

  @override
  State<AnimeQuickPlayButton> createState() => _AnimeQuickPlayButtonState();
}

class _AnimeQuickPlayButtonState extends State<AnimeQuickPlayButton> {
  bool _opening = false;

  Future<void> _play() async {
    setState(() => _opening = true);
    final service = widget.service;
    final id = widget.subject.subjectId;
    final generation = service.dataGeneration;
    bool current() =>
        mounted &&
        widget.subject.subjectId == id &&
        generation == service.dataGeneration &&
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    try {
      var row = widget.progress;
      if (row == null && (service.hasMoreHistory || service.historyKeyword.isNotEmpty || service.loadingHistory)) {
        try {
          final rows = await animeSubjectHistory(service, id, current: current, latestOnly: true);
          if (!mounted || !current()) return;
          row = rows.firstOrNull;
        } catch (error, stack) {
          campusLog('[Anime] action=resume_history errorType=${error.runtimeType}\n$stack');
          if (mounted && current()) showCampusToast(context, '读取观看进度失败');
          return;
        }
      }
      if (row != null) {
        await service.resume(context, row);
      } else {
        await AnimeRoutes.sources(context, service, widget.subject);
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) => IconButton.filledTonal(
    tooltip: widget.progress == null ? '播放' : '继续观看',
    onPressed: _opening ? null : _play,
    style: const ButtonStyle(
      fixedSize: WidgetStatePropertyAll(Size.square(44)),
      tapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      shape: WidgetStatePropertyAll(CircleBorder()),
    ),
    icon: _opening ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.resume, size: 20),
  );
}
