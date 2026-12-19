import 'dart:math';

import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';

MangaLibraryPreferences clearMangaFilters(MangaLibraryPreferences current) =>
    MangaLibraryPreferences(view: current.view, downloadedOnly: current.downloadedOnly);

class MangaLibrarySettings extends StatefulWidget {
  const MangaLibrarySettings({
    super.key,
    required this.initial,
    required this.favorite,
    required this.onChanged,
  });

  final MangaLibraryPreferences initial;
  final bool favorite;
  final Future<bool> Function(MangaLibraryPreferences value, bool favorite) onChanged;

  @override
  State<MangaLibrarySettings> createState() => _MangaLibrarySettingsState();
}

class _MangaLibrarySettingsState extends State<MangaLibrarySettings> {
  late MangaLibraryPreferences _value = widget.initial;
  late bool _favorite = widget.favorite;
  bool _saving = false;
  bool _pending = false;

  Future<void> _update(MangaLibraryPreferences value, {bool? favorite}) async {
    var committed = (_value, _favorite);
    setState(() {
      _value = value;
      _favorite = favorite ?? _favorite;
    });
    if (_saving) {
      _pending = true;
      return;
    }
    _saving = true;
    // 快速点选时合并等待写入的筛选，弹层关闭后仍完成最后一次点选。
    final save = widget.onChanged;
    do {
      _pending = false;
      final next = (_value, _favorite);
      if (await save(next.$1, next.$2)) committed = next;
    } while (_pending);
    if (mounted) {
      setState(() {
        _value = committed.$1;
        _favorite = committed.$2;
        _saving = false;
      });
    }
  }

  // 种子随偏好保存，翻页或重开书架时沿用同一排列。
  void _sort(MangaSort sort) {
    _update(_value.copyWith(sort: sort, randomSeed: sort == MangaSort.random ? Random().nextInt(0x7fffffff) + 1 : null));
  }

  Widget _filters() => LayoutBuilder(
    builder: (context, constraints) {
      final style = Theme.of(context).textTheme.bodyLarge;
      final labelWidth = campusTextWidth(context, '有书签', style: style) + CampusGap.medium;
      final segmentWidth = campusTextWidth(context, '不限', style: style) + CampusGap.section;
      final stacked = constraints.maxWidth < labelWidth + segmentWidth * MangaFilter.values.length;
      Widget row(String label, Widget control) {
        final title = Text(label, style: style);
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

      Widget filter(String label, MangaFilter value, ValueChanged<MangaFilter>? onChanged) => row(
        label,
        CampusSegmented<MangaFilter>(
          values: MangaFilter.values,
          label: (filter) => switch (filter) {
            MangaFilter.any => '不限',
            MangaFilter.include => '包含',
            MangaFilter.exclude => '排除',
          },
          selected: value,
          onSelected: onChanged,
        ),
      );
      final locked = _value.downloadedOnly;
      return Column(
        spacing: CampusGap.tight,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row(
            '范围',
            CampusSegmented<bool>(
              values: const [true, false],
              label: (favorite) => favorite ? '书架' : '未收藏',
              selected: _favorite,
              onSelected: (v) => _update(_value, favorite: v),
            ),
          ),
          filter('未读', _value.unread, (v) => _update(_value.copyWith(unread: v))),
          filter('已开始', _value.started, (v) => _update(_value.copyWith(started: v))),
          filter(
            '已离线',
            locked ? MangaFilter.include : _value.downloaded,
            locked ? null : (v) => _update(_value.copyWith(downloaded: v)),
          ),
          if (locked) Text('由更多页控制', style: Theme.of(context).textTheme.bodyMedium, textAlign: TextAlign.end),
          filter('有书签', _value.bookmarked, (v) => _update(_value.copyWith(bookmarked: v))),
          filter('已完结', _value.completed, (v) => _update(_value.copyWith(completed: v))),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: BalancedText('筛选与排序', style: Theme.of(context).textTheme.titleLarge)),
              OutlinedButton.icon(
                onPressed: _saving ? null : () => _update(clearMangaFilters(_value), favorite: true),
                icon: _saving ? const CampusLoader(size: 18) : const CampusIcon(CampusIcons.restore),
                label: const Text('重置'),
              ),
            ],
          ),
          const SizedBox(height: CampusGap.medium),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _filters(),
                  SizedBox(height: campusFieldGap(context)),
                  CampusMenuField<MangaSort>(
                    label: '排序',
                    value: _value.sort,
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
                  if (_value.sort == MangaSort.random)
                    OutlinedButton.icon(
                      onPressed: () => _sort(MangaSort.random),
                      icon: const CampusIcon(CampusIcons.shuffle),
                      label: const Text('换一批'),
                    )
                  else
                    CampusSegmented<bool>(
                      values: const [false, true],
                      label: (descending) => descending ? '降序' : '升序',
                      selected: _value.descending,
                      onSelected: (v) => _update(_value.copyWith(descending: v)),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
