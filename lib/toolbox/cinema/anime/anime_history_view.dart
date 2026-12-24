import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart';

class AnimeHistoryView extends StatefulWidget {
  const AnimeHistoryView({super.key, required this.service});

  final AnimeService service;

  @override
  State<AnimeHistoryView> createState() => _AnimeHistoryViewState();
}

class _AnimeHistoryViewState extends State<AnimeHistoryView> {
  AnimeService get service => widget.service;
  (String, String)? _opening;
  bool get _busy => service.busy || _opening != null;

  Future<void> _resume(AnimeWatchProgress row) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() => _opening = (row.subjectId, row.episodeId));
    try {
      await service.resume(context, row);
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  Future<void> _clear(BuildContext context, BuildContext anchor) async {
    final clear = await showCampusMenu<bool>(
      anchor,
      items: const [
        CampusMenuItem(value: true, label: '清空历史', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (clear != true || !context.mounted || _busy) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '清空全部观看历史？',
      message: '将删除所有动漫的观看进度，追番状态保留。',
      action: '清空',
      destructive: true,
    );
    if (!confirmed || !context.mounted || _busy) return;
    final ok = await service.clearHistory();
    if (context.mounted) showCampusToast(context, ok ? '已清空观看历史' : '清空失败，请重试');
  }

  Future<void> _delete(BuildContext context, AnimeWatchProgress row) async {
    final confirmed = await showCampusConfirm(
      context,
      title: '删除这条历史？',
      message: '将删除「${_title(row)}」的「${_episode(row)}」观看进度。',
      action: '删除',
      destructive: true,
    );
    if (!confirmed || !context.mounted || _busy) return;
    final ok = await service.deleteHistory(row);
    if (!ok && context.mounted) showCampusToast(context, '删除失败，请重试');
  }

  static String _title(AnimeWatchProgress row) => row.subject?.displayTitle ?? row.subjectId;

  static String _episode(AnimeWatchProgress row) {
    if (row.episodeTitle.isNotEmpty) return row.episodeTitle;
    final number = row.episodeNumber;
    if (number <= 0) return '未命名分集';
    return '第 ${number == number.truncate() ? number.toInt() : number} 集';
  }

  static String _progress(AnimeWatchProgress row) {
    if (row.playbackCompleted) return '已看完';
    String time(int ms) => formatCinemaDuration(Duration(milliseconds: ms));
    final position = time(row.positionMs);
    return row.durationMs > 0 ? '$position / ${time(row.durationMs)}' : position;
  }

  Widget _history(BuildContext context) {
    final rows = service.history;
    final text = Theme.of(context).textTheme;
    final secondary = text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant);
    final now = DateTime.now().toUtc();
    // 仅对可见记录比较前一集的校园日期，续页第一集与前页同日时无需重复标题。
    String day(int index) => formatCampusDate(campusInstant(rows[index].lastPlayedAt!));
    return SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (_, index) {
        final row = rows[index];
        final first = index == 0 || day(index - 1) != day(index);
        final play = CampusIcon(row.playbackCompleted ? CampusIcons.restore : CampusIcons.resume);
        return Column(
          key: ValueKey((row.subjectId, row.episodeId)),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (first)
              Padding(
                padding: const EdgeInsets.all(CampusGap.small),
                child: Text(
                  formatCampusRelative(row.lastPlayedAt!.toUtc().toIso8601String(), now: now).split(' ').first,
                  style: text.titleMedium,
                ),
              ),
            CampusSurface(
              onTap: _busy ? null : () => openCollectionSubject(context, service, row.subject),
              padding: const EdgeInsets.all(CampusGap.small),
              margin: const EdgeInsets.only(bottom: CampusGap.small),
              child: Row(
                spacing: CampusGap.small,
                children: [
                  AnimeCollectionCover(
                    subject: row.subject,
                    allowImages: service.ports.browse?.autoBrowseAllowed == true,
                    width: 64,
                    progress: row.playbackCompleted ? 1 : row.durationMs > 0 ? row.positionMs / row.durationMs : null,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: CampusGap.tight,
                      children: [
                        Text(_title(row), maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleMedium),
                        Text(_episode(row), maxLines: 2, overflow: TextOverflow.ellipsis, style: secondary),
                        DotSeparatedText('${formatCampusClock(row.lastPlayedAt!)} · ${_progress(row)}', style: secondary),
                      ],
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton.filledTonal(
                        tooltip: row.playbackCompleted ? '重新播放' : '继续播放',
                        onPressed: _busy ? null : () => _resume(row),
                        icon: _opening == (row.subjectId, row.episodeId)
                            ? CampusProgressRing(size: 28, child: play)
                            : play,
                      ),
                      IconButton(
                        tooltip: '删除历史',
                        icon: const CampusIcon(CampusIcons.delete),
                        onPressed: _busy ? null : () => _delete(context, row),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => AnimeCollection(
    key: ValueKey(service.historySearchRevision),
    hint: '搜索历史',
    keyword: service.historyKeyword,
    search: service.searchHistory,
    actions: [
      Builder(
        builder: (anchor) => IconButton(
          tooltip: '历史管理',
          onPressed: _busy || service.history.isEmpty ? null : () => _clear(context, anchor),
          icon: const CampusIcon(CampusIcons.manage),
        ),
      ),
    ],
    header: service.settings.incognito
        ? const CampusSurface(
            padding: EdgeInsets.all(CampusGap.medium),
            child: Row(
              spacing: CampusGap.small,
              children: [
                CampusIcon(CampusIcons.hatGlasses),
                Expanded(child: Text('无痕模式已开启，不记录新的观看进度')),
              ],
            ),
          )
        : null,
    empty: service.historyKeyword.isEmpty ? '还没有观看历史' : '没有匹配的历史',
    loading: service.loadingHistory,
    hasMore: service.hasMoreHistory,
    loadMore: service.loadMoreHistory,
    sliver: service.history.isEmpty ? null : _history(context),
  );
}
