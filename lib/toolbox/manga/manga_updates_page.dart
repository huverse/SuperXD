import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaUpdatesPage extends StatefulWidget {
  const MangaUpdatesPage({super.key, required this.runtime, required this.service});

  final ToolboxRuntime runtime;
  final MangaService service;

  @override
  State<MangaUpdatesPage> createState() => _MangaUpdatesPageState();
}

typedef _Calendar = ({List<MangaCategory> categories, List<MangaUpcomingEntry> entries});

class _MangaUpdatesPageState extends State<MangaUpdatesPage> {
  late Future<_Calendar> _calendar = _load();
  late MangaUpdatePreferences _settings;
  bool _saving = false;
  Completer<void>? _cancel;
  MangaLibraryUpdateProgress? _progress;
  MangaLibraryUpdateResult? _result;

  bool get _busy => _saving || _cancel != null;

  Future<_Calendar> _load() => readMangaData(() async {
    final workspace = widget.service.workspace;
    _settings = await workspace.updatePreferences();
    return (categories: await workspace.categories(), entries: await workspace.upcomingCalendar());
  });

  void _reload() => setState(() {
    _calendar = _load();
  });

  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _stop);
  }

  void _stop() {
    if (_cancel?.isCompleted == false) _cancel!.complete();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _stop();
    super.dispose();
  }

  Future<void> _save(MangaUpdatePreferences settings) async {
    if (_busy) return;
    setState(() => _saving = true);
    try {
      await widget.service.workspace.saveUpdatePreferences(settings);
      _settings = settings;
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '无法保存更新设置');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _run({required bool due}) async {
    if (_busy) return;
    final service = widget.service;
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _progress = null;
      _result = null;
    });
    try {
      final run = due ? service.workspace.updateDueLibrary : service.workspace.updateLibrary;
      _result = await run(
        cancel: cancel.future,
        onProgress: (value) {
          if (mounted) setState(() => _progress = value);
        },
      );
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '更新失败'));
    } finally {
      service.refresh();
      _cancel = null;
      if (mounted) _reload();
    }
  }

  Widget _actions() {
    final result = _result;
    final cancel = _cancel;
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (cancel != null) ...[
            if (_progress case final progress? when progress.total > 0) ...[
              Text('已处理 ${progress.completed} / ${progress.total} 本'),
              LinearProgressIndicator(value: progress.completed / progress.total),
            ] else
              const CampusLoading(label: '正在更新', inline: true),
            TextButton.icon(
              onPressed: cancel.isCompleted ? null : () => setState(_stop),
              icon: const CampusIcon(CampusIcons.stop),
              label: Text(cancel.isCompleted ? '正在取消' : '取消更新'),
            ),
          ] else ...[
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                mangaAction('更新全部', CampusIcons.sync, _busy ? null : () => _run(due: false), primary: true),
                mangaAction('更新到期', CampusIcons.today, _busy ? null : () => _run(due: true)),
              ],
            ),
            if (result != null) ...[
              const SizedBox(height: CampusGap.small),
              Text('${result.cancelled ? "已取消，" : ""}更新 ${result.updated} 本，跳过 ${result.skipped} 本，失败 ${result.failed} 本'),
            ],
          ],
        ],
      ),
    );
  }

  Widget _switch(String label, bool value, MangaUpdatePreferences Function(bool) change) =>
      CampusSwitchTile(contentPadding: EdgeInsets.zero, title: Text(label), value: value, onChanged: (v) => _save(change(v)));

  Widget _preferences(List<MangaCategory> categories) {
    final settings = _settings;
    final excluded = settings.excludedCategoryIds;
    return CampusSurface(
      margin: const EdgeInsets.symmetric(vertical: CampusGap.medium),
      child: IgnorePointer(
        ignoring: _busy,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_saving) const CampusLoading(label: '保存中', inline: true),
            _switch('智能更新', settings.smartUpdate, (v) => settings.copyWith(smartUpdate: v)),
            _switch('跳过已完结', settings.skipCompleted, (v) => settings.copyWith(skipCompleted: v)),
            _switch('跳过未读', settings.skipUnread, (v) => settings.copyWith(skipUnread: v)),
            mangaRatingField(context, settings.maxContentRating, (v) => _save(settings.copyWith(maxContentRating: v))),
            if (categories.isNotEmpty) ...[
              const SizedBox(height: CampusGap.large),
              const Text('排除分类'),
              const SizedBox(height: CampusGap.small),
              Wrap(
                spacing: CampusGap.small,
                runSpacing: CampusGap.tight,
                children: [
                  for (final category in categories)
                    CampusGlassChip(
                      label: category.isDefault ? '默认分类' : category.name,
                      leading: const CampusIcon(CampusIcons.tag, size: 16),
                      selected: excluded.contains(category.id),
                      onSelected: (value) => _save(
                        settings.copyWith(
                          excludedCategoryIds: value ? {...excluded, category.id} : ({...excluded}..remove(category.id)),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _open(int id) async {
    await Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(service: widget.service, runtime: widget.runtime, mangaId: id),
      ),
    );
    if (mounted) _reload();
  }

  Widget _content(_Calendar data) {
    final today = campusInstant();
    final tomorrow = formatCampusDate(DateTime.utc(today.year, today.month, today.day + 1));
    final entries = data.entries;
    return ListView.builder(
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      itemCount: entries.length + 3,
      itemBuilder: (context, index) {
        if (index == 0) return _actions();
        if (index == 1) return _preferences(data.categories);
        if (index == 2) {
          return Text(entries.isEmpty ? '未来 30 天暂无预计更新' : '未来 30 天预计更新', style: Theme.of(context).textTheme.titleMedium);
        }
        final entry = entries[index - 3];
        final date = formatCampusDate(entry.day);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (index == 3 || formatCampusDate(entries[index - 4].day) != date)
              Padding(
                padding: const EdgeInsets.only(top: CampusGap.large),
                child: Text(
                  date == formatCampusDate(today)
                      ? '今天'
                      : date == tomorrow
                      ? '明天'
                      : date.substring(5),
                ),
              ),
            CampusSurface(
              margin: const EdgeInsets.only(top: CampusGap.small),
              onTap: _busy ? null : () => _open(entry.mangaId),
              child: Row(
                children: [
                  const CampusIcon(CampusIcons.manga),
                  const SizedBox(width: CampusGap.medium),
                  Expanded(child: Text(entry.title)),
                  const CampusIcon(CampusIcons.next),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) =>
      MangaToolPage(title: '更新与日历', future: _calendar, retry: _reload, saving: _saving, content: _content);
}
