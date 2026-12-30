import 'dart:math';

import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';

// 仅限已下载由设备模式控制，覆盖期间不把「已离线」算作生效的书架筛选。
bool hasMangaFilters(MangaLibraryPreferences value) =>
    value.unread != MangaFilter.any ||
    value.started != MangaFilter.any ||
    (!value.downloadedOnly && value.downloaded != MangaFilter.any) ||
    value.bookmarked != MangaFilter.any ||
    value.completed != MangaFilter.any;

MangaLibraryPreferences clearMangaFilters(MangaLibraryPreferences current, {bool resetSorting = false}) =>
    MangaLibraryPreferences(
      view: current.view,
      downloadedOnly: current.downloadedOnly,
      sort: resetSorting ? MangaSort.alphabetical : current.sort,
      descending: !resetSorting && current.descending,
      randomSeed: resetSorting ? 0 : current.randomSeed,
    );

const mangaLibraryLayouts = [
  CampusMenuItem(value: MangaViewMode.compactGrid, label: '紧凑网格', icon: CampusIcons.nonogram),
  CampusMenuItem(value: MangaViewMode.comfortableGrid, label: '宽松网格', icon: CampusIcons.services),
  CampusMenuItem(value: MangaViewMode.coverOnly, label: '纯封面', icon: CampusIcons.image),
  CampusMenuItem(value: MangaViewMode.list, label: '列表', icon: CampusIcons.dailySchedule),
];

/// 书架即时写入，切栏时只滚动内容区。章节在底部确认后一次应用。
class MangaFilterPanel extends StatelessWidget {
  const MangaFilterPanel({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
    required this.onReset,
    required this.child,
    this.resetLabel = '重置',
    this.showReset = true,
    this.saving = false,
    this.fixedHeight = false,
    this.footer,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;
  final VoidCallback? onReset;
  final Widget child;
  final String resetLabel;
  final bool showReset;
  final bool saving;
  final bool fixedHeight;
  final Widget? footer;

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    initialMaxFraction: fixedHeight ? .62 : .76,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: BalancedText('筛选与排序', style: Theme.of(context).textTheme.titleLarge)),
              Visibility(
                visible: showReset,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: TextButton.icon(
                  style: fixedHeight ? TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
                    textStyle: Theme.of(context).textTheme.bodyMedium,
                  ) : null,
                  onPressed: onReset,
                  icon: showReset && saving ? const CampusLoader(size: 18) : const CampusIcon(CampusIcons.restore, size: 18),
                  label: Text(resetLabel),
                ),
              ),
            ],
          ),
          MangaTabs(labels: labels, selected: selected, equal: true, onSelected: onSelected),
          Flexible(
            fit: fixedHeight ? FlexFit.tight : FlexFit.loose,
            child: CampusGlassScope(
              mode: CampusGlassMode.off,
              capped: false,
              child: CampusScrollFade(
                child: fixedHeight || MediaQuery.disableAnimationsOf(context) ? child : AnimatedSize(
                  alignment: Alignment.topCenter,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: child,
                ),
              ),
            ),
          ),
          if (footer != null) const SizedBox(height: CampusGap.medium),
          ?footer,
        ],
      ),
    ),
  );
}

class MangaFilterRow extends StatelessWidget {
  const MangaFilterRow({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.include = '包含',
    this.exclude = '排除',
    this.any = '',
  });

  final String title;
  final MangaFilter value;
  final ValueChanged<MangaFilter>? onChanged;
  final String include;
  final String exclude;
  final String any;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final active = value != MangaFilter.any;
    final excluded = value == MangaFilter.exclude;
    final status = active ? (excluded ? exclude : include) : any;
    final color = excluded ? palette.danger : palette.primary;
    final disabled = onChanged == null;
    final next = MangaFilter.values[(value.index + 1) % MangaFilter.values.length];
    return Semantics(
      button: true,
      enabled: !disabled,
      value: status.isEmpty ? '不限' : null,
      child: InkWell(
        borderRadius: BorderRadius.circular(CampusGap.medium),
        onTap: disabled ? null : () => onChanged!(next),
        child: Container(
          constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
          child: Row(
            spacing: CampusGap.medium,
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  color: disabled ? palette.onSurfaceVariant : active ? color : null,
                  border: active ? null : Border.all(color: palette.onSurfaceVariant, width: 1.5),
                ),
                child: active ? CampusIcon(
                  excluded ? CampusIcons.close : CampusIcons.check,
                  size: 18, color: palette.isDark ? Colors.black : Colors.white,
                ) : null,
              ),
              Expanded(child: Text(title, style: text.bodyLarge)),
              if (status.isNotEmpty)
                Container(
                  decoration: BoxDecoration(
                    color: active && !disabled ? color.withValues(alpha: .12) : null,
                    borderRadius: BorderRadius.circular(CampusGap.medium),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.hairline),
                  child: Text(status, style: text.bodyMedium?.copyWith(color: active && !disabled ? color : palette.onSurfaceVariant)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class MangaSortRow extends StatelessWidget {
  const MangaSortRow({
    super.key,
    required this.title,
    required this.selected,
    required this.descending,
    required this.onTap,
    this.random = false,
  });

  final String title;
  final bool selected;
  final bool descending;
  final VoidCallback onTap;
  final bool random;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final radius = BorderRadius.circular(CampusGap.medium);
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? palette.selectedFill : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.tight),
            child: Row(
              spacing: CampusGap.tight,
              children: [
                Expanded(child: Text(title, style: selected ? text.titleMedium : text.bodyLarge)),
                if (selected) ...[
                  CampusIcon(random ? CampusIcons.shuffle : descending ? CampusIcons.arrowDown : CampusIcons.arrowUp,
                      size: 18, color: palette.primary),
                  Text(random ? '换一批' : descending ? '降序' : '升序', style: text.bodyMedium?.copyWith(color: palette.primary)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class MangaLibrarySettings extends StatefulWidget {
  const MangaLibrarySettings({
    super.key,
    required this.initial,
    required this.favorite,
    required this.onChanged,
    required this.moduleSettings,
    required this.onModuleSettingsChanged,
  });

  final MangaLibraryPreferences initial;
  final bool favorite;
  final Future<bool> Function(MangaLibraryPreferences value, bool favorite) onChanged;
  final MangaModuleSettings moduleSettings;
  final Future<bool> Function(MangaModuleSettings settings) onModuleSettingsChanged;

  @override
  State<MangaLibrarySettings> createState() => _MangaLibrarySettingsState();
}

class _MangaLibrarySettingsState extends State<MangaLibrarySettings> {
  late MangaLibraryPreferences _value = widget.initial;
  late bool _favorite = widget.favorite;
  late MangaModuleSettings _settings = widget.moduleSettings;
  int _tab = 0;
  bool _saving = false;

  // 快速跨栏操作合并到最新值。两个存储各自记住最后成功的选择，关掉弹层后仍写完。
  Future<void> _update(MangaLibraryPreferences value, {bool? favorite, MangaModuleSettings? settings}) async {
    var saved = (_value, _favorite);
    var savedSettings = _settings;
    setState(() {
      _value = value;
      _favorite = favorite ?? _favorite;
      _settings = settings ?? _settings;
    });
    if (_saving) return;
    _saving = true;
    final save = widget.onChanged;
    final saveSettings = widget.onModuleSettingsChanged;
    var previous = saved;
    var previousSettings = savedSettings;
    while (previous != (_value, _favorite) || previousSettings != _settings) {
      if (previous != (_value, _favorite)) {
        previous = (_value, _favorite);
        if (await save(previous.$1, previous.$2)) saved = previous;
      }
      if (previousSettings != _settings) {
        previousSettings = _settings;
        if (await saveSettings(previousSettings)) savedSettings = previousSettings;
      }
    }
    if (mounted) {
      setState(() {
        _value = saved.$1;
        _favorite = saved.$2;
        _settings = savedSettings;
        _saving = false;
      });
    }
  }

  // 种子随偏好保存，翻页或重开书架时沿用同一排列。
  void _sort(MangaSort sort) {
    _update(_value.copyWith(
      sort: sort,
      descending: sort == _value.sort && sort != MangaSort.random ? !_value.descending : null,
      randomSeed: sort == MangaSort.random ? Random().nextInt(0x7fffffff) + 1 : null,
    ));
  }

  Widget _filters() {
    final locked = _value.downloadedOnly;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CampusSegmented<bool>(
          values: const [true, false],
          label: (favorite) => favorite ? '书架' : '未收藏',
          selected: _favorite,
          onSelected: (v) => _update(_value, favorite: v),
        ),
        const SizedBox(height: CampusGap.small),
        MangaFilterRow(title: '未读', value: _value.unread, onChanged: (v) => _update(_value.copyWith(unread: v))),
        MangaFilterRow(title: '已开始', value: _value.started, onChanged: (v) => _update(_value.copyWith(started: v))),
        MangaFilterRow(
          title: '已离线',
          value: locked ? MangaFilter.include : _value.downloaded,
          include: locked ? '由更多页控制' : '包含',
          onChanged: locked ? null : (v) => _update(_value.copyWith(downloaded: v)),
        ),
        MangaFilterRow(title: '有书签', value: _value.bookmarked, onChanged: (v) => _update(_value.copyWith(bookmarked: v))),
        MangaFilterRow(title: '已完结', value: _value.completed, onChanged: (v) => _update(_value.copyWith(completed: v))),
      ],
    );
  }

  Widget _sorting() => Column(
    children: [
      for (final sort in MangaSort.values)
        MangaSortRow(
          title: switch (sort) {
            MangaSort.alphabetical => '书名',
            MangaSort.lastRead => '最近阅读',
            MangaSort.lastUpdated => '最近更新',
            MangaSort.unreadCount => '未读章数',
            MangaSort.totalChapters => '总章数',
            MangaSort.latestChapter => '最新章节',
            MangaSort.chapterFetchDate => '章节获取时间',
            MangaSort.dateAdded => '加入书架时间',
            MangaSort.trackerMean => '追踪平均分',
            MangaSort.random => '随机',
          },
          selected: sort == _value.sort,
          descending: _value.descending,
          random: sort == MangaSort.random,
          onTap: () => _sort(sort),
        ),
    ],
  );

  Widget _display() {
    final s = _settings;
    final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    final choices = landscape ? const [0, 3, 4, 5, 6, 7] : const [0, 2, 3, 4, 5, 6];
    final count = landscape ? s.landscapeColumns : s.portraitColumns;
    final index = choices.indexOf(count);
    void change(MangaModuleSettings settings) => _update(_value, settings: settings);
    void step(int delta) {
      final columns = choices[index + delta];
      change(landscape ? s.copyWith(landscapeColumns: columns) : s.copyWith(portraitColumns: columns));
    }
    Widget toggle(String label, bool value, ValueChanged<bool> onChanged) => CampusSwitchTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
      title: Text(label),
      value: value,
      onChanged: onChanged,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const MangaDateHeader('布局模式'),
        for (var i = 0; i < mangaLibraryLayouts.length; i += 2) ...[
          FilledButtonTheme(
            // 窄屏两列给四字布局名留整行，触区沿用主题的 padded。
            data: FilledButtonThemeData(
              style: FilledButtonTheme.of(context).style?.copyWith(
                padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(
                  horizontal: CampusGap.small, vertical: CampusGap.tight,
                )),
              ),
            ),
            child: Row(
              spacing: CampusGap.small,
              children: [
                for (final item in mangaLibraryLayouts.skip(i).take(2))
                  Expanded(
                    child: CampusGlassChip(
                      label: item.label,
                      leading: CampusIcon(item.icon!, size: 16),
                      selected: item.value == _value.view,
                      onSelected: (_) {
                        if (item.value != _value.view) _update(_value.copyWith(view: item.value));
                      },
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: CampusGap.small),
        ],
        if (_value.view != MangaViewMode.list)
          Row(
            children: [
              const SizedBox(width: CampusGap.small),
              Expanded(child: Text(landscape ? '横屏列数' : '竖屏列数', style: Theme.of(context).textTheme.bodyLarge)),
              IconButton(
                tooltip: '减少列数',
                icon: const CampusIcon(CampusIcons.operatorSubtract),
                onPressed: index > 0 ? () => step(-1) : null,
              ),
              SizedBox(
                width: max(kMinInteractiveDimension, campusTextWidth(context, '自动', style: Theme.of(context).textTheme.bodyLarge)),
                child: Text(count == 0 ? '自动' : '$count', textAlign: TextAlign.center),
              ),
              IconButton(
                tooltip: '增加列数',
                icon: const CampusIcon(CampusIcons.add),
                onPressed: index < choices.length - 1 ? () => step(1) : null,
              ),
            ],
          ),
        const MangaDateHeader('角标与快捷操作'),
        toggle('未读角标', s.showUnreadBadge, (v) => change(s.copyWith(showUnreadBadge: v))),
        toggle('已离线角标', s.showDownloadedBadge, (v) => change(s.copyWith(showDownloadedBadge: v))),
        toggle('本地角标', s.showLocalBadge, (v) => change(s.copyWith(showLocalBadge: v))),
        toggle('语言角标', s.showLanguageBadge, (v) => change(s.copyWith(showLanguageBadge: v))),
        toggle('快捷续读按钮', s.showContinueButton, (v) => change(s.copyWith(showContinueButton: v))),
        const MangaDateHeader('分类栏'),
        toggle('分类标签栏', s.showCategoryTabs, (v) => change(s.copyWith(showCategoryTabs: v))),
        toggle('数量', s.showLibraryCount, (v) => change(s.copyWith(showLibraryCount: v))),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => MangaFilterPanel(
    fixedHeight: true,
    labels: const ['筛选', '排序', '显示'],
    selected: _tab,
    onSelected: (tab) => setState(() => _tab = tab),
    saving: _saving,
    resetLabel: '清除筛选',
    showReset: _tab == 0,
    onReset: _tab == 0 && !_saving && (!_favorite || hasMangaFilters(_value))
        ? () => _update(clearMangaFilters(_value), favorite: true)
        : null,
    child: SingleChildScrollView(
      key: ValueKey(_tab),
      child: switch (_tab) { 0 => _filters(), 1 => _sorting(), _ => _display() },
    ),
  );
}
