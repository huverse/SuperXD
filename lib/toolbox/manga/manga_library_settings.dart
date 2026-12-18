import 'dart:math';

import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

Future<MangaLibraryPreferences?> showMangaLibrarySettings(BuildContext context, MangaLibraryPreferences preferences) =>
    showCampusSheet<MangaLibraryPreferences>(
      context: context,
      builder: (_) => _LibrarySettings(initial: preferences),
    );

class _LibrarySettings extends StatefulWidget {
  const _LibrarySettings({required this.initial});

  final MangaLibraryPreferences initial;

  @override
  State<_LibrarySettings> createState() => _LibrarySettingsState();
}

class _LibrarySettingsState extends State<_LibrarySettings> {
  late MangaLibraryPreferences _draft = widget.initial;

  void _update(MangaLibraryPreferences value) => setState(() => _draft = value);

  // 种子随偏好保存，翻页或重开书架时沿用同一排列。
  void _sort(MangaSort sort) {
    _update(
      _draft.copyWith(sort: sort, randomSeed: sort == MangaSort.random ? Random().nextInt(0x7fffffff) + 1 : null),
    );
  }

  Widget _view(MangaViewMode mode) {
    final (label, icon) = switch (mode) {
      MangaViewMode.compactGrid => ('紧凑网格', CampusIcons.nonogram),
      MangaViewMode.comfortableGrid => ('舒适网格', CampusIcons.services),
      MangaViewMode.list => ('列表', CampusIcons.dailySchedule),
      MangaViewMode.coverOnly => ('仅封面', CampusIcons.image),
    };
    return CampusGlassChip(
      label: label,
      leading: CampusIcon(icon, size: 18),
      selected: _draft.view == mode,
      onSelected: (_) => _update(_draft.copyWith(view: mode)),
    );
  }

  Widget _filters() => LayoutBuilder(
    builder: (context, constraints) {
      final style = Theme.of(context).textTheme.bodyLarge;
      final labelWidth = campusTextWidth(context, '已加书签', style: style) + CampusGap.medium;
      final segmentWidth = campusTextWidth(context, '不限', style: style) + CampusGap.section;
      final stacked = constraints.maxWidth < labelWidth + segmentWidth * MangaFilter.values.length;

      Widget row(String label, MangaFilter value, ValueChanged<MangaFilter> onChanged) {
        final title = Text(label, style: style);
        final control = CampusSegmented<MangaFilter>(
          values: MangaFilter.values,
          label: (filter) => switch (filter) {
            MangaFilter.any => '不限',
            MangaFilter.include => '包含',
            MangaFilter.exclude => '排除',
          },
          selected: value,
          onSelected: onChanged,
        );
        return Semantics(
          container: true,
          child: stacked
              ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [title, control])
              : Row(
                  children: [
                    SizedBox(width: labelWidth, child: title),
                    Expanded(child: control),
                  ],
                ),
        );
      }

      return Column(
        spacing: CampusGap.tight,
        children: [
          row('未读', _draft.unread, (v) => _update(_draft.copyWith(unread: v))),
          row('已开始', _draft.started, (v) => _update(_draft.copyWith(started: v))),
          row('已加书签', _draft.bookmarked, (v) => _update(_draft.copyWith(bookmarked: v))),
          row('已完结', _draft.completed, (v) => _update(_draft.copyWith(completed: v))),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => MangaSheet(
    title: '书架设置',
    child: Padding(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: CampusGap.small,
                    runSpacing: CampusGap.small,
                    children: [for (final mode in MangaViewMode.values) _view(mode)],
                  ),
                  SizedBox(height: campusFieldGap(context)),
                  CampusMenuField<MangaSort>(
                    label: '排序',
                    value: _draft.sort,
                    onChanged: _sort,
                    items: const [
                      CampusMenuItem(value: MangaSort.alphabetical, label: '书名', icon: CampusIcons.manga),
                      CampusMenuItem(value: MangaSort.lastRead, label: '最近阅读', icon: CampusIcons.history),
                      CampusMenuItem(value: MangaSort.lastUpdated, label: '最近更新', icon: CampusIcons.sync),
                      CampusMenuItem(value: MangaSort.unreadCount, label: '未读章数', icon: CampusIcons.eyeClosed),
                      CampusMenuItem(value: MangaSort.totalChapters, label: '总章数', icon: CampusIcons.course),
                      CampusMenuItem(value: MangaSort.latestChapter, label: '最新章节', icon: CampusIcons.today),
                      CampusMenuItem(value: MangaSort.chapterFetchDate, label: '章节获取时间', icon: CampusIcons.download),
                      CampusMenuItem(value: MangaSort.dateAdded, label: '加入书架时间', icon: CampusIcons.add),
                      CampusMenuItem(value: MangaSort.trackerMean, label: '追踪平均分', icon: CampusIcons.favorite),
                      CampusMenuItem(value: MangaSort.random, label: '随机', icon: CampusIcons.shuffle),
                    ],
                  ),
                  const SizedBox(height: CampusGap.small),
                  if (_draft.sort == MangaSort.random)
                    OutlinedButton.icon(
                      onPressed: () {
                        _sort(MangaSort.random);
                        showCampusToast(context, '已换一批，应用后生效');
                      },
                      icon: const CampusIcon(CampusIcons.shuffle),
                      label: const Text('换一批'),
                    )
                  else
                    CampusSegmented<bool>(
                      values: const [false, true],
                      label: (descending) => descending ? '降序' : '升序',
                      selected: _draft.descending,
                      onSelected: (v) => _update(_draft.copyWith(descending: v)),
                    ),
                  const SizedBox(height: CampusGap.medium),
                  _filters(),
                ],
              ),
            ),
          ),
          const SizedBox(height: CampusGap.small),
          CampusToastAnchor(
            child: Row(
              spacing: CampusGap.medium,
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _update(const MangaLibraryPreferences()),
                    icon: const CampusIcon(CampusIcons.restore),
                    label: const Text('重置'),
                  ),
                ),
                Expanded(
                  child: FilledButton.icon(
                    style: campusProminent,
                    onPressed: () => Navigator.pop(context, _draft),
                    icon: const CampusIcon(CampusIcons.check),
                    label: const Text('应用'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
