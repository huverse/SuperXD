import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/manga_upcoming_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaUpdatesPage extends StatefulWidget {
  const MangaUpdatesPage({
    super.key,
    required this.runtime,
    required this.service,
    this.controller,
    this.active = true,
    this.onBack,
    this.incognito = false,
    this.lastCheckedAt = 0,
  });

  final ToolboxRuntime runtime;
  final MangaService service;
  final ScrollController? controller;
  final bool active;
  final VoidCallback? onBack;
  final bool incognito;
  final int lastCheckedAt;

  @override
  State<MangaUpdatesPage> createState() => _MangaUpdatesPageState();
}

class _MangaUpdatesPageState extends State<MangaUpdatesPage> {
  final _progress = ValueNotifier<MangaLibraryUpdateProgress?>(null);
  late final AppLifecycleListener _lifecycle;
  Completer<void>? _cancel;
  MangaLibraryUpdateResult? _result;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _stop);
  }

  @override
  void didUpdateWidget(MangaUpdatesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active || oldWidget.service != widget.service) {
      _stop();
      _result = null;
    }
  }

  void _stop() {
    if (_cancel?.isCompleted == false) _cancel!.complete();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _stop();
    _progress.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    if (_cancel != null) return;
    final service = widget.service;
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _progress.value = null;
      _result = null;
    });
    try {
      final result = await service.workspace.updateLibrary(
        cancel: cancel.future,
        onProgress: (value) {
          if (mounted) _progress.value = value;
        },
      );
      if (mounted && widget.active && widget.service == service) _result = result;
    } catch (error, stack) {
      if (mounted && widget.active) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '更新失败'));
      }
    } finally {
      if (mounted) setState(() => _cancel = null);
      service.refresh();
    }
  }

  void _calendar() => Navigator.push(
    context,
    CampusPageRoute<void>(
      builder: (_) => MangaUpcomingPage(service: widget.service, runtime: widget.runtime),
    ),
  );

  void _scope() => showCampusSheet<void>(
    context: context,
    builder: (_) => _UpdateScope(service: widget.service),
  );

  Widget _status() {
    final result = _result;
    final checked = widget.lastCheckedAt;
    final style = Theme.of(context).textTheme.bodyMedium;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 36),
        child: Align(
          alignment: Alignment.centerLeft,
          child: _cancel != null
              ? ValueListenableBuilder(
                  valueListenable: _progress,
                  builder: (context, progress, _) {
                    if (progress == null || progress.total == 0) {
                      return const CampusLoading(label: '正在检查', inline: true);
                    }
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('已处理 ${progress.completed} / ${progress.total} 本', style: style),
                        const SizedBox(height: CampusGap.tight),
                        LinearProgressIndicator(value: progress.completed / progress.total, minHeight: CampusGap.hairline),
                      ],
                    );
                  },
                )
              : Text(
                  result != null
                      ? '${result.cancelled ? "已取消，" : ""}更新 ${result.updated} 本，跳过 ${result.skipped} 本，失败 ${result.failed} 本'
                      : checked == 0
                      ? '尚未检查更新'
                      : '上次检查 ${formatCampusRelative(DateTime.fromMillisecondsSinceEpoch(checked, isUtc: true).toIso8601String())}',
                  style: style,
                ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cancel = _cancel;
    return Scaffold(
      appBar: mangaAppBar(
        context,
        '更新',
        onBack: widget.onBack ?? () => Navigator.maybePop(context),
        incognito: widget.incognito,
        actions: [
          CampusGlassCircleButton(
            label: cancel == null ? '检查更新' : '停止',
            size: 44,
            onPressed: cancel == null ? _run : cancel.isCompleted ? null : () => setState(_stop),
            icon: CampusIcon(cancel == null ? CampusIcons.sync : CampusIcons.stop),
          ),
          CampusGlassCircleButton(
            label: '预计日历',
            size: 44,
            onPressed: _calendar,
            icon: const CampusIcon(CampusIcons.today),
          ),
          CampusGlassCircleButton(
            label: '更新范围',
            size: 44,
            onPressed: cancel == null ? _scope : null,
            icon: const CampusIcon(CampusIcons.filter),
          ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: MangaPagedList<MangaUpdateEntry>(
              service: widget.service,
              controller: widget.controller,
              active: widget.active,
              searching: false,
              hint: '',
              header: _status(),
              load: (_, offset, limit) => widget.service.workspace.recentUpdates(offset: offset, limit: limit),
              sliverBuilder: (context, rows) {
                return MangaChapterDownloads(
                  service: widget.service,
                  child: _UpdateFeed(runtime: widget.runtime, service: widget.service, rows: rows),
                );
              },
              emptyBuilder: (context, _) => mangaActivityEmpty(
                context,
                CampusIcons.reminder,
                '最近没有更新',
                action: mangaAction('看预计日历', CampusIcons.today, _calendar),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

typedef _UpdateRow = ({MangaUpdateEntry entry, int extra, bool expanded});

class _UpdateFeed extends StatefulWidget {
  const _UpdateFeed({required this.runtime, required this.service, required this.rows});

  final ToolboxRuntime runtime;
  final MangaService service;
  final List<MangaUpdateEntry> rows;

  @override
  State<_UpdateFeed> createState() => _UpdateFeedState();
}

class _UpdateFeedState extends State<_UpdateFeed> {
  final _expanded = <int>{};

  // 只合并连续的同书同日章节。展开后仍保留懒构建，长目录不会一次实例化所有下载按钮。
  List<_UpdateRow> _compact() {
    final entries = widget.rows;
    final result = <_UpdateRow>[];
    final current = <int>{};
    DateTime day(MangaUpdateEntry row) => campusInstant(
      DateTime.fromMillisecondsSinceEpoch(row.fetchedAt, isUtc: true),
    );
    for (var i = 0; i < entries.length;) {
      final entry = entries[i];
      var end = i + 1;
      final date = day(entry);
      while (end < entries.length &&
          entries[end].mangaId == entry.mangaId &&
          DateUtils.isSameDay(date, day(entries[end]))) {
        end++;
      }
      if (end > i + 1) current.add(entry.chapterId);
      final expanded = _expanded.contains(entry.chapterId);
      result.add((entry: entry, extra: end - i - 1, expanded: expanded));
      if (expanded) {
        for (var j = i + 1; j < end; j++) {
          result.add((entry: entries[j], extra: 0, expanded: false));
        }
      }
      i = end;
    }
    _expanded.retainAll(current);
    return result;
  }

  Widget _row(BuildContext context, _UpdateRow row) {
    final entry = row.entry;
    return MangaActivityRow(
      service: widget.service,
      runtime: widget.runtime,
      mangaId: entry.mangaId,
      chapterId: entry.chapterId,
      title: entry.title,
      coverPath: entry.coverPath,
      read: entry.read,
      subtitle: Text(entry.chapterName, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (row.extra > 0)
            Semantics(
              button: true,
              expanded: row.expanded,
              child: InkWell(
                onTap: () => setState(() {
                  if (row.expanded) {
                    _expanded.remove(entry.chapterId);
                  } else {
                    _expanded.add(entry.chapterId);
                  }
                }),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: kMinInteractiveDimension,
                    minHeight: kMinInteractiveDimension,
                    maxWidth: (MediaQuery.sizeOf(context).width * .36).clamp(kMinInteractiveDimension, 180),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text(
                          row.expanded ? '收起' : '另有 ${row.extra} 章',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                      CampusIcon(
                        row.expanded ? CampusIcons.collapse : CampusIcons.expand,
                        size: 16,
                        color: CampusPalette.of(context).primary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (!entry.local)
            MangaChapterDownloadButton(chapterId: entry.chapterId, offline: entry.offline),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => mangaActivityDays(
    _compact(),
    instant: (row) => row.entry.fetchedAt,
    id: (row) => row.entry.chapterId,
    builder: _row,
  );
}

typedef _ScopeData = ({MangaUpdatePreferences settings, List<MangaCategory> categories});

class _UpdateScope extends StatefulWidget {
  const _UpdateScope({required this.service});
  final MangaService service;

  @override
  State<_UpdateScope> createState() => _UpdateScopeState();
}

class _UpdateScopeState extends State<_UpdateScope> {
  late Future<_ScopeData> _data = _load();
  MangaUpdatePreferences? _current;
  bool _saving = false;

  Future<_ScopeData> _load() => readMangaData(() async {
    final workspace = widget.service.workspace;
    return (settings: await workspace.updatePreferences(), categories: await workspace.categories());
  });

  Future<void> _save(MangaUpdatePreferences settings) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.service.workspace.saveUpdatePreferences(settings);
      _current = settings;
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '无法保存更新设置');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _switch(String label, bool value, MangaUpdatePreferences Function(bool) change) =>
      CampusSwitchTile(contentPadding: EdgeInsets.zero, title: Text(label), value: value, onChanged: (v) => _save(change(v)));

  Widget _preferences(_ScopeData data) {
    final settings = _current ?? data.settings;
    final excluded = settings.excludedCategoryIds;
    return IgnorePointer(
      ignoring: _saving,
      child: CampusScrollFade(
        fogVeil: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_saving) const CampusLoading(label: '保存中', inline: true),
              _switch('智能更新', settings.smartUpdate, (v) => settings.copyWith(smartUpdate: v)),
              _switch('跳过已完结', settings.skipCompleted, (v) => settings.copyWith(skipCompleted: v)),
              _switch('跳过未读', settings.skipUnread, (v) => settings.copyWith(skipUnread: v)),
              if (data.categories.isNotEmpty) ...[
                const SizedBox(height: CampusGap.large),
                Text('排除分类', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: CampusGap.small),
                Wrap(
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.tight,
                  children: [
                    for (final category in data.categories)
                      CampusGlassChip(
                        label: category.isDefault ? '默认分类' : category.name,
                        leading: const CampusIcon(CampusIcons.tag, size: 16),
                        selected: excluded.contains(category.id),
                        onSelected: (value) => _save(settings.copyWith(
                          excludedCategoryIds: value ? {...excluded, category.id} : ({...excluded}..remove(category.id)),
                        )),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: MangaSheet(
      title: '更新范围',
      child: FutureBuilder<_ScopeData>(
        future: _data,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return CampusLoadError(
              message: '无法读取更新设置',
              onRetry: () => setState(() {
                _data = _load();
              }),
            );
          }
          final data = snapshot.data;
          return data == null ? const CampusLoading(label: '读取中') : _preferences(data);
        },
      ),
    ),
  );
}
