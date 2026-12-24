import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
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
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_share_sheet.dart';

class AnimeFollowView extends StatelessWidget {
  const AnimeFollowView({super.key, required this.service, this.searchFocusNode});

  final AnimeService service;
  final FocusNode? searchFocusNode;

  Future<void> _editName(BuildContext context, [AnimeFollowRecord? existing]) async {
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
          title: Text(existing == null ? '手动添加追番' : '修改番名'),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (existing == null) const Text('默认加入在看，主动备份或同步时会包含番名'),
              Padding(
                padding: EdgeInsets.only(top: campusFieldGap(dialog)),
                child: TextFormField(
                  key: field,
                  initialValue: existing == null ? null : _title(existing),
                  autofocus: true,
                  maxLength: existing == null ? 120 : 256,
                  decoration: const InputDecoration(labelText: '番剧名称', errorMaxLines: 3),
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => submit(),
                  validator: (input) {
                    final title = input?.trim() ?? '';
                    if (title.isEmpty) return '请输入番剧名称';
                    if (title.runes.length > 256) return '番名最多 256 字';
                    return AnimeSyncLocalFollow.isPortableTitle(title) ? null : '请移除链接、路径、媒体文件名或敏感信息';
                  },
                ),
              ),
            ],
          ),
          actions: [
            TextButton.icon(
              onPressed: () => Navigator.pop(dialog),
              icon: const CampusIcon(CampusIcons.close),
              label: const Text('取消'),
            ),
            FilledButton.icon(
              onPressed: submit,
              icon: CampusIcon(existing == null ? CampusIcons.add : CampusIcons.check),
              label: Text(existing == null ? '添加' : '保存'),
            ),
          ],
        );
      },
    );
    if (name == null || !context.mounted || service.busy) return;
    final ok = await showCampusWaiting(
      context,
      label: existing == null ? '添加追番' : '修改番名',
      operation: () => existing == null ? service.addLocalFollow(name) : service.renameLocalFollow(existing.subjectId, name),
    );
    if (context.mounted) {
      final done = existing == null ? '已加入在看' : '已修改番名';
      showCampusToast(context, ok ? done : '保存可能未完成，请核对追番列表');
    }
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
    final next = await showCampusMenu<Object>(
      anchor,
      selected: record.status,
      items: [
        for (final entry in animeFollowIcons.entries)
          CampusMenuItem(value: entry.key, label: entry.key.label, icon: entry.value),
        if (record.subjectId.startsWith('local:'))
          const CampusMenuItem(value: 'rename', label: '修改番名', icon: CampusIcons.edit),
        const CampusMenuItem(
          value: AnimeFollowStatus.none,
          label: '取消追番',
          icon: CampusIcons.delete,
          destructive: true,
        ),
      ],
    );
    if (next == null || next == record.status || !page.mounted || !anchor.mounted) return;
    if (next == 'rename') return _editName(page, record);
    if (next is! AnimeFollowStatus) return;
    if (next == AnimeFollowStatus.none) {
      final confirmed = await showCampusConfirm(
        page,
        title: '取消追番？',
        message: '「${_title(record)}」的个人评价和标签也会移除，保留观看历史。',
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
        for (final status in <AnimeFollowStatus?>[null, ...animeFollowIcons.keys])
          CampusGlassChip(
            label: status?.label ?? '全部',
            selected: service.followStatus == status,
            leading: CampusIcon(animeFollowIcons[status] ?? CampusIcons.library, size: 16),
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

  Widget _card(BuildContext context, AnimeFollowRecord record, {double? coverWidth}) {
    final subject = record.subject;
    final allowImages = service.ports.browse?.autoBrowseAllowed == true;
    final meta = <String>[
      if (subject != null && subject.ratingScore > 0) '${subject.ratingScore.toStringAsFixed(1)} 分',
      if (subject != null && subject.totalEpisodes > 0) '共 ${subject.totalEpisodes} 集',
      if (record.score > 0) '我评 ${record.score} 分',
    ];
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final title = Text(_title(record), style: text.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis);
    final secondary = text.bodyMedium?.copyWith(color: palette.onSurfaceVariant);
    final more = Builder(
      builder: (anchor) => IconButton(
        tooltip: '管理追番',
        icon: const CampusIcon(CampusIcons.manage),
        onPressed: service.busy ? null : () => _manage(context, anchor, record),
      ),
    );
    final mark = AnimeSyncLocalFollow.canExport(record)
        ? CampusIcon(animeFollowIcons[record.status] ?? CampusIcons.bookmark, color: palette.onSurfaceVariant, size: 16)
        : Tooltip(
            message: '待修复，备份会跳过此条追番。请修改番名或评价。',
            child: CampusIcon(CampusIcons.shieldAlert, color: palette.attentionText, size: 16),
          );
    return Builder(
      key: ValueKey(record.subjectId),
      builder: (anchor) => CampusSurface(
        onTap: service.busy ? null : () => openCollectionSubject(context, service, subject),
        onLongPress: service.busy ? null : () => _manage(context, anchor, record),
        padding: const EdgeInsets.all(CampusGap.small),
        child: coverWidth != null
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AnimeCollectionCover(subject: subject, width: coverWidth, showScore: true, allowImages: allowImages),
                  const SizedBox(height: CampusGap.small),
                  Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight), child: title)),
                  Row(
                    spacing: CampusGap.tight,
                    children: [
                      mark,
                      Expanded(child: Text(record.status.label, style: secondary, maxLines: 1, overflow: TextOverflow.ellipsis)),
                      more,
                    ],
                  ),
                ],
              )
            : Row(
                spacing: CampusGap.medium,
                children: [
                  AnimeCollectionCover(subject: subject, width: 60, allowImages: allowImages),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: CampusGap.tight,
                      children: [
                        title,
                        Row(
                          spacing: CampusGap.tight,
                          children: [mark, Flexible(child: Text(record.status.label, style: secondary))],
                        ),
                        if (meta.isNotEmpty) DotSeparatedText(meta.join(' · '), style: secondary),
                      ],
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
      campusTextWidth(context, '在看', style: text.bodyMedium) + kMinInteractiveDimension +
          16 + CampusGap.tight * 2 + CampusGap.small * 2,
    );
    final caption = CampusGap.small * 3 + campusTextHeight(context, '字', style: text.titleMedium) * 2 +
        math.max(kMinInteractiveDimension, campusTextHeight(context, '字', style: text.bodyMedium));
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.crossAxisExtent + CampusGap.medium;
        final count = math.max(1, (width / (minimum + CampusGap.medium)).floor());
        final cover = width / count - CampusGap.medium - CampusGap.small * 2;
        return SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: count,
            mainAxisExtent: cover * 1.5 + caption,
            crossAxisSpacing: CampusGap.medium,
            mainAxisSpacing: CampusGap.medium,
          ),
          itemCount: rows.length,
          itemBuilder: (_, index) => _card(context, rows[index], coverWidth: cover),
        );
      },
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
          IconButton(
            tooltip: '分享我的番单',
            icon: const CampusIcon(CampusIcons.share),
            onPressed: service.busy || rows.isEmpty ? null : () => showAnimeWatchListSheet(context, service),
          ),
          IconButton.filledTonal(
            tooltip: '添加追番',
            icon: const CampusIcon(CampusIcons.add),
            onPressed: service.busy ? null : () => _editName(context),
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
              itemBuilder: (_, index) => _card(context, rows[index]),
              separatorBuilder: (_, _) => const SizedBox(height: CampusGap.small),
            ),
    );
  }
}
