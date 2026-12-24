import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

typedef AnimeTimelineSeason = ({int year, int quarter});

const _firstYear = 1990;
const _names = ['冬', '春', '夏', '秋'];

extension AnimeTimelineQuarter on AnimeTimelineSeason {
  AnimeTimelineSeason shift(int offset) {
    final index = year * 4 + quarter - 1 + offset;
    return (year: index ~/ 4, quarter: index % 4 + 1);
  }

  String get shortLabel => '${(year % 100).toString().padLeft(2, '0')} ${_names[quarter - 1]}';
  String get label => '$year 年${_names[quarter - 1]}季';
}

class AnimeSeasonButton extends StatelessWidget {
  const AnimeSeasonButton({
    super.key,
    required this.service,
    required this.current,
    required this.selected,
    required this.onSelected,
  });

  final AnimeService service;
  final AnimeTimelineSeason current;
  final AnimeTimelineSeason? selected;
  final ValueChanged<AnimeTimelineSeason?> onSelected;

  Future<void> _choose(BuildContext context) async {
    const week = -1;
    const picker = 5;
    final choices = [
      const CampusMenuItem(value: week, label: '本周'),
      const CampusMenuItem(value: 0, label: '当季'),
      for (var i = 1; i <= 4; i++) CampusMenuItem(value: i, label: current.shift(-i).label),
    ];
    final value = await showCampusMenu<int>(
      context,
      items: [
        ...choices,
        const CampusMenuItem(value: picker, label: '选择年份…', icon: CampusIcons.arrange),
      ],
      selected: selected == null
          ? week
          : choices.skip(1).where((item) => current.shift(-item.value) == selected).firstOrNull?.value,
    );
    if (value == null || !context.mounted) return;
    if (value != picker) {
      onSelected(value == week ? null : current.shift(-value));
      return;
    }
    final result = await service.pushSheet<AnimeTimelineSeason>(
      context,
      (_) => AnimeSeasonPicker(current: current, selected: selected ?? current),
    );
    if (context.mounted && result != null) onSelected(result);
  }

  @override
  Widget build(BuildContext context) => CampusChrome(
    child: Tooltip(
      message: '选择季度',
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
            minimumSize: const Size(88, 44),
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
          ),
          onPressed: () => _choose(context),
          iconAlignment: IconAlignment.end,
          icon: const CampusIcon(CampusIcons.expand, size: 16),
          label: Text(
            selected?.shortLabel ?? '本周',
            semanticsLabel: selected?.label,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        ),
      ),
    ),
  );
}

class AnimeSeasonPicker extends StatefulWidget {
  const AnimeSeasonPicker({super.key, required this.current, required this.selected});

  final AnimeTimelineSeason current;
  final AnimeTimelineSeason selected;

  @override
  State<AnimeSeasonPicker> createState() => _AnimeSeasonPickerState();
}

class _AnimeSeasonPickerState extends State<AnimeSeasonPicker> {
  late final _latest = widget.current.shift(1);
  late var _year = widget.selected.year;
  late var _quarter = widget.selected.quarter;
  final _selectedYear = GlobalKey();

  int get _lastQuarter => _year == _latest.year ? _latest.quarter : 4;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final year = _selectedYear.currentContext;
      if (year != null) Scrollable.ensureVisible(year, alignment: .5);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final theme = Theme.of(context).textTheme;
    final choice = (year: _year, quarter: _quarter);
    return CampusSheetPanel(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.small,
          children: [
            Row(
              children: [
                Expanded(child: Text('选择年份', style: theme.titleLarge)),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(context),
                  icon: const CampusIcon(CampusIcons.close),
                ),
              ],
            ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    for (var year = _latest.year; year >= _firstYear; year--)
                      ListTile(
                        key: year == widget.selected.year ? _selectedYear : null,
                        selected: year == _year,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(CampusGap.medium)),
                        selectedTileColor: palette.selectedFill,
                        title: Text(
                          '$year 年',
                          style: theme.bodyLarge?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                        ),
                        trailing: year == _year ? const CampusIcon(CampusIcons.check) : null,
                        onTap: () => setState(() {
                          _year = year;
                          _quarter = _quarter.clamp(1, _lastQuarter);
                        }),
                      ),
                  ],
                ),
              ),
            ),
            CampusSegmented<int>(
              values: [for (var q = 1; q <= _lastQuarter; q++) q],
              label: (q) => _names[q - 1],
              selected: _quarter,
              onSelected: (q) => setState(() => _quarter = q),
            ),
            CampusToastAnchor(
              child: FilledButton.icon(
                style: campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(48, 52))),
                icon: const CampusIcon(CampusIcons.check),
                label: Text('查看 ${choice.label}'),
                onPressed: () => Navigator.pop(context, choice),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
