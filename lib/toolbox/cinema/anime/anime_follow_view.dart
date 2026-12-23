import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

const _statuses = {
  AnimeFollowStatus.watching: CampusIcons.resume,
  AnimeFollowStatus.wish: CampusIcons.bookmark,
  AnimeFollowStatus.watched: CampusIcons.success,
  AnimeFollowStatus.onHold: CampusIcons.pause,
  AnimeFollowStatus.dropped: CampusIcons.stop,
};

class AnimeFollowView extends StatelessWidget {
  const AnimeFollowView({super.key, required this.service, this.searchFocusNode});

  final AnimeService service;
  final FocusNode? searchFocusNode;

  Future<void> _add(BuildContext context) async {
    if (service.busy) return;
    FocusScope.of(context).unfocus();
    final field = GlobalKey<FormFieldState<String>>();
    final name = await showCampusDialog<String>(
      context: context,
      builder: (dialog) {
        void submit() {
          if (ModalRoute.of<String>(dialog)?.isCurrent != true || !field.currentState!.validate()) return;
          Navigator.pop(dialog, field.currentState!.value!.trim());
        }

        return CampusGlassDialog(
          title: const Text('手动添加追番'),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: campusFieldGap(dialog),
            children: [
              const Text('仅保存在本机，默认加入在看'),
              TextFormField(
                key: field,
                autofocus: true,
                maxLength: 120,
                decoration: const InputDecoration(labelText: '番剧名称'),
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => submit(),
                validator: (input) => (input?.trim() ?? '').isEmpty ? '请输入番剧名称' : null,
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
            FilledButton(onPressed: submit, child: const Text('添加')),
          ],
        );
      },
    );
    if (name == null || !context.mounted || service.busy) return;
    final ok = await showCampusWaiting(
      context,
      label: '添加追番',
      operation: () => service.addLocalFollow(name),
    );
    if (context.mounted) showCampusToast(context, ok ? '已加入在看' : '添加可能未完成，请核对追番列表');
  }

  Future<void> _sort(BuildContext anchor) async {
    final next = await showCampusMenu(
      anchor,
      selected: service.settings.followSort,
      items: const [
        CampusMenuItem(value: AnimeFollowSort.recent, label: '最近更新', icon: CampusIcons.history),
        CampusMenuItem(value: AnimeFollowSort.title, label: '番剧名称', icon: CampusIcons.tag),
        CampusMenuItem(value: AnimeFollowSort.rating, label: '评分', icon: CampusIcons.favorite),
        CampusMenuItem(value: AnimeFollowSort.airDate, label: '放送日期', icon: CampusIcons.today),
      ],
    );
    if (next == null || !anchor.mounted || next == service.settings.followSort) return;
    if (!await service.sortFollows(next) && anchor.mounted) showCampusToast(anchor, '排序失败，请重试');
  }

  Future<void> _manage(BuildContext page, BuildContext anchor, AnimeFollowRecord record) async {
    final next = await showCampusMenu(
      anchor,
      selected: record.status,
      items: [
        for (final entry in _statuses.entries)
          CampusMenuItem(value: entry.key, label: entry.key.label, icon: entry.value),
        const CampusMenuItem(
          value: AnimeFollowStatus.none,
          label: '取消追番',
          icon: CampusIcons.delete,
          destructive: true,
        ),
      ],
    );
    if (next == null || next == record.status || !page.mounted || !anchor.mounted) return;
    if (next == AnimeFollowStatus.none) {
      final confirmed = await showCampusConfirm(
        page,
        title: '取消追番？',
        message: '将从追番中移除「${_title(record)}」，保留观看历史。',
        action: '删除',
        destructive: true,
      );
      if (!confirmed || !page.mounted || !anchor.mounted) return;
    }
    final ok = next == AnimeFollowStatus.none
        ? await service.deleteFollow(record.subjectId)
        : await service.changeFollowStatus(record, next);
    if (!ok && page.mounted) showCampusToast(page, '更新追番失败，请重试');
  }

  static String _title(AnimeFollowRecord record) => record.subject?.displayTitle ?? record.subjectId;

  Widget _filters(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      spacing: CampusGap.small,
      children: [
        for (final status in <AnimeFollowStatus?>[null, ..._statuses.keys])
          CampusGlassChip(
            label: status?.label ?? '全部',
            selected: service.followStatus == status,
            leading: CampusIcon(_statuses[status] ?? CampusIcons.library, size: 16),
            onSelected: (selected) async {
              if (!selected && service.follows.isNotEmpty) return;
              if (!await service.filterFollows(status) && context.mounted) {
                showCampusToast(context, '筛选失败，请重试');
              }
            },
          ),
      ],
    ),
  );

  Widget _card(BuildContext context, AnimeFollowRecord record, {required bool grid}) {
    final subject = record.subject;
    final meta = <String>[
      if (subject != null && subject.ratingScore > 0) '${subject.ratingScore.toStringAsFixed(1)} 分',
      if (subject != null && subject.totalEpisodes > 0) '共 ${subject.totalEpisodes} 集',
    ];
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final title = Text(_title(record), style: text.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis);
    final description = Text(
      [record.status.label, ...meta].join(' · '),
      style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final more = Builder(
      builder: (anchor) => IconButton(
        tooltip: '管理追番',
        icon: const CampusIcon(CampusIcons.manage),
        onPressed: service.busy ? null : () => _manage(context, anchor, record),
      ),
    );
    final mark = CampusIcon(_statuses[record.status] ?? CampusIcons.bookmark, color: palette.primary);
    return Builder(
      key: ValueKey(record.subjectId),
      builder: (anchor) => CampusSurface(
        onLongPress: service.busy ? null : () => _manage(context, anchor, record),
        padding: const EdgeInsets.all(CampusGap.medium),
        child: grid
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [mark, const Spacer(), more]),
                  Expanded(child: title),
                  description,
                ],
              )
            : Row(
                spacing: CampusGap.medium,
                children: [
                  mark,
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: CampusGap.tight,
                      children: [title, description],
                    ),
                  ),
                  more,
                ],
              ),
      ),
    );
  }

  Widget _grid(BuildContext context, List<AnimeFollowRecord> rows) {
    final text = Theme.of(context).textTheme;
    final minimum = math.max(
      140.0,
      campusTextWidth(context, '标题约六个字', style: text.titleMedium) + CampusGap.medium * 2,
    );
    final height = CampusGap.medium * 2 + kMinInteractiveDimension + CampusGap.small +
        campusTextHeight(context, '字', style: text.titleMedium) * 2 +
        campusTextHeight(context, '字', style: text.bodyMedium);
    return SliverLayoutBuilder(
      builder: (context, constraints) => SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: math.max(1, ((constraints.crossAxisExtent + CampusGap.medium) / (minimum + CampusGap.medium)).floor()),
          mainAxisExtent: height,
          crossAxisSpacing: CampusGap.medium,
          mainAxisSpacing: CampusGap.medium,
        ),
        itemCount: rows.length,
        itemBuilder: (_, index) => _card(context, rows[index], grid: true),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final grid = service.settings.followLayout == AnimeFollowLayout.grid;
    final rows = service.follows;
    return AnimeCollection(
      key: ValueKey(service.followSearchRevision),
      focusNode: searchFocusNode,
      hint: '搜索追番',
      keyword: service.followKeyword,
      search: service.searchFollows,
      actions: [
        Builder(
          builder: (anchor) => IconButton(
            tooltip: '追番排序',
            icon: const CampusIcon(CampusIcons.arrange),
            onPressed: service.busy ? null : () => _sort(anchor),
          ),
        ),
        IconButton(
          tooltip: grid ? '切换到列表' : '切换到网格',
          icon: CampusIcon(grid ? CampusIcons.dailySchedule : CampusIcons.services),
          onPressed: service.busy ? null : () async {
            if (!await service.toggleFollowLayout() && context.mounted) showCampusToast(context, '切换布局失败，请重试');
          },
        ),
      ],
      header: Row(
        spacing: CampusGap.small,
        children: [
          Expanded(child: _filters(context)),
          IconButton.filledTonal(
            tooltip: '添加追番',
            icon: const CampusIcon(CampusIcons.add),
            onPressed: service.busy ? null : () => _add(context),
          ),
        ],
      ),
      empty: service.followKeyword.isNotEmpty ? '没有匹配的追番' : service.followStatus == null ? '还没有追番' : '该分组暂无番剧',
      loading: service.loadingFollows,
      hasMore: service.hasMoreFollows,
      loadMore: service.loadMoreFollows,
      sliver: rows.isEmpty
          ? null
          : grid
          ? _grid(context, rows)
          : SliverList.separated(
              itemCount: rows.length,
              itemBuilder: (_, index) => _card(context, rows[index], grid: false),
              separatorBuilder: (_, _) => const SizedBox(height: CampusGap.small),
            ),
    );
  }
}
