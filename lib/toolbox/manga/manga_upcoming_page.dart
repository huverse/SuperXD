import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart' show mangaActivityEmpty;
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaUpcomingPage extends StatefulWidget {
  const MangaUpcomingPage({super.key, required this.service, required this.runtime});

  final MangaService service;
  final ToolboxRuntime runtime;

  @override
  State<MangaUpcomingPage> createState() => _MangaUpcomingPageState();
}

class _MangaUpcomingPageState extends State<MangaUpcomingPage> {
  static const _days = 14;
  late Future<Map<String, List<MangaUpcomingEntry>>> _calendar = _load();
  int _selected = 0;

  Future<Map<String, List<MangaUpcomingEntry>>> _load() => readMangaData(() async {
    final groups = <String, List<MangaUpcomingEntry>>{};
    for (final entry in await widget.service.workspace.upcomingCalendar(days: _days)) {
      (groups[formatCampusDate(entry.day)] ??= []).add(entry);
    }
    return groups;
  });

  void _reload() => setState(() {
    _calendar = _load();
  });

  Future<void> _open(int id) async {
    await Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(service: widget.service, runtime: widget.runtime, mangaId: id),
      ),
    );
    if (mounted) _reload();
  }

  Widget _day(int index, DateTime date, int count) {
    final palette = CampusPalette.of(context);
    final selected = index == _selected;
    final label = switch (index) {
      0 => '今天',
      1 => '明天',
      _ => '周${'一二三四五六日'[date.weekday - 1]}',
    };
    return Semantics(
      selected: selected,
      label: count == 0 ? '暂无预计更新' : '预计更新 $count 本',
      child: CampusSurface(
        onTap: () => setState(() => _selected = index),
        radius: CampusGap.large,
        margin: const EdgeInsets.only(right: CampusGap.small),
        selected: selected,
        padding: const EdgeInsets.all(CampusGap.small),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: kMinInteractiveDimension - 2 * CampusGap.small),
          child: Column(
            children: [
              Text(label, style: Theme.of(context).textTheme.bodyMedium),
              Text('${date.month}/${date.day}', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: CampusGap.tight),
              Container(
                width: CampusGap.small,
                height: CampusGap.small,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: count == 0 ? null : palette.attentionText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _content(Map<String, List<MangaUpcomingEntry>> groups) {
    final today = campusInstant();
    DateTime day(int i) => DateTime.utc(today.year, today.month, today.day + i);
    final entries = groups[formatCampusDate(day(_selected))] ?? const [];
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.small, CampusGap.section),
            child: Row(
              children: [
                for (var i = 0; i < _days; i++)
                  _day(i, day(i), groups[formatCampusDate(day(i))]?.length ?? 0),
              ],
            ),
          ),
        ),
        if (entries.isEmpty)
          SliverToBoxAdapter(child: mangaActivityEmpty(context, CampusIcons.today, '当天暂无预计更新'))
        else
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
            sliver: CampusSliverCard(
              sliver: SliverList.builder(
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  return CampusCardRow(
                    first: index == 0,
                    last: index == entries.length - 1,
                    child: ListTile(
                      onTap: () => _open(entry.mangaId),
                      leading: const CampusIcon(CampusIcons.manga),
                      title: BalancedText(entry.title),
                      trailing: const CampusIcon(CampusIcons.next),
                    ),
                  );
                },
              ),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: CampusGap.large)),
        const CampusScrollTail(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) =>
      MangaToolPage(title: '预计日历', future: _calendar, retry: _reload, content: _content);
}
