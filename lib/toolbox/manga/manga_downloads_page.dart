import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

String mangaDownloadLabel(MangaDownloadStatus status) => switch (status) {
  MangaDownloadStatus.queued => '排队中',
  MangaDownloadStatus.resolving => '获取页清单',
  MangaDownloadStatus.downloading => '下载中',
  MangaDownloadStatus.verifying => '校验中',
  MangaDownloadStatus.archiving => '打包中',
  MangaDownloadStatus.published => '已离线',
  MangaDownloadStatus.paused => '已暂停',
  MangaDownloadStatus.authRequired => '请重新授权图源',
  MangaDownloadStatus.failed => '下载失败',
  MangaDownloadStatus.cancelled => '已取消',
};

class MangaDownloadsPage extends StatefulWidget {
  const MangaDownloadsPage({super.key, required this.service, required this.runtime});

  final MangaService service;
  final ToolboxRuntime runtime;

  @override
  State<MangaDownloadsPage> createState() => _MangaDownloadsPageState();
}

enum _TaskAction { top, up, down, bottom, cancel, delete }

class _MangaDownloadsPageState extends State<MangaDownloadsPage> {
  late MangaService _loadedService;
  late int _loadedRestore;
  int _generation = 0;
  int _loadSeq = 0;
  StreamSubscription<List<MangaDownloadTask>>? _watch;
  List<MangaDownloadTask>? _tasks;
  MangaDownloadPreferences? _preferences;
  MangaDownloadQuotaUsage? _usage;
  bool _failed = false;
  bool _clearing = false;
  bool _changingQueue = false;
  final _busy = <int>{};
  bool _readingQuota = false;
  bool _quotaChanged = false;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_checkRestore);
    _bind(initial: true);
  }

  @override
  void didUpdateWidget(MangaDownloadsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_checkRestore);
      widget.service.addListener(_checkRestore);
    }
    _checkRestore(initial: true);
  }

  void _checkRestore({bool initial = false}) {
    if (_loadedService != widget.service || _loadedRestore != widget.service.restoreRevision) _bind(initial: initial);
  }

  void _bind({bool initial = false}) {
    // 影子库可以复用章节 id。即使切回同一服务，旧菜单和在途操作也不能接管新队列。
    _generation++;
    _loadedService = widget.service;
    _loadedRestore = _loadedService.restoreRevision;
    _busy.clear();
    _changingQueue = false;
    _clearing = false;
    unawaited(_load(notify: !initial));
  }

  @override
  void dispose() {
    widget.service.removeListener(_checkRestore);
    unawaited(_watch?.cancel().catchError(_logError));
    super.dispose();
  }

  bool _current(MangaService service, int restore) =>
      mounted && widget.service == service && service.restoreRevision == restore;

  bool _canShowNotice(MangaService service, int restore) =>
      _current(service, restore) && (!service.mangaPinEnabled || service.mangaUnlocked) &&
      ModalRoute.isCurrentOf(context) != false;

  bool _ownsQueue(int generation) => generation == _generation && _current(_loadedService, _loadedRestore);

  bool _hasTasks(int generation) => _tasks != null && !_failed && _ownsQueue(generation);

  bool _currentLoad(int seq) => seq == _loadSeq && _current(_loadedService, _loadedRestore);

  void _logError(Object error, StackTrace stack) {
    campusLog('[Manga] action=downloads errorType=${error.runtimeType}\n$stack');
  }

  void _loadError(int seq, Object error, StackTrace stack) {
    _logError(error, stack);
    if (_currentLoad(seq)) setState(() => _failed = true);
  }

  void _notice(int generation, String message) {
    if (generation == _generation && _canShowNotice(_loadedService, _loadedRestore)) {
      showCampusToast(context, message);
    }
  }

  void _operationError(int generation, Object error, StackTrace stack, String fallback) {
    _logError(error, stack);
    _notice(generation, mangaRemoteError(error, fallback));
  }

  Future<void> _load({bool notify = true}) async {
    // 读取失败后重试只替换订阅和快照，保留当前工作区仍在执行的操作。
    final seq = ++_loadSeq;
    final service = _loadedService;
    final previous = _watch;
    _watch = null;
    void clear() {
      _tasks = null;
      _preferences = null;
      _usage = null;
      _readingQuota = false;
      _quotaChanged = false;
      _failed = false;
    }
    if (notify) {
      setState(clear);
    } else {
      clear();
    }
    unawaited(previous?.cancel().catchError(_logError));
    try {
      final preferences = await service.workspace.downloadPreferences();
      if (!_currentLoad(seq)) return;
      _preferences = preferences;
      _watch = service.watchDownloads().listen((tasks) {
        if (!_currentLoad(seq)) return;
        setState(() => _tasks = tasks);
        unawaited(_refreshQuota(seq));
      }, onError: (Object error, StackTrace stack) => _loadError(seq, error, stack));
    } catch (error, stack) {
      _loadError(seq, error, stack);
    }
  }

  Future<void> _refreshQuota(int seq) async {
    if (_readingQuota) {
      _quotaChanged = true;
      return;
    }
    _readingQuota = true;
    try {
      do {
        _quotaChanged = false;
        final usage = await _loadedService.workspace.downloadQuota();
        if (!_currentLoad(seq)) return;
        setState(() => _usage = usage);
      } while (_quotaChanged);
    } catch (error, stack) {
      _loadError(seq, error, stack);
    } finally {
      if (_currentLoad(seq)) _readingQuota = false;
    }
  }

  Future<void> _menu(BuildContext anchor, int generation) async {
    if (!_hasTasks(generation)) return;
    final service = _loadedService;
    final action = await showCampusMenu<bool>(
      anchor,
      items: const [
        CampusMenuItem(value: false, label: '下载设置', icon: CampusIcons.settings),
        CampusMenuItem(value: true, label: '清空已结束', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (action == null || !mounted || !_hasTasks(generation)) return;
    if (!action) {
      final initial = _preferences!;
      final restore = _loadedRestore;
      await showCampusSheet<void>(
        context: context,
        builder: (sheetContext) => _DownloadSettings(
          initial: initial,
          save: (prefs) async {
            if (!_hasTasks(generation)) return false;
            try {
              await service.workspace.saveDownloadPreferences(prefs);
              if (!_ownsQueue(generation)) return false;
              setState(() => _preferences = prefs);
              return true;
            } catch (error, stack) {
              _logError(error, stack);
              if (generation == _generation && _current(service, restore) &&
                  (!service.mangaPinEnabled || service.mangaUnlocked) &&
                  sheetContext.mounted && ModalRoute.isCurrentOf(sheetContext) != false) {
                showCampusToast(sheetContext, mangaRemoteError(error, '下载设置未保存'));
              }
              return false;
            }
          },
        ),
      );
      return;
    }
    final ok = await showCampusConfirm(
      context,
      title: '清空已结束的下载记录？',
      message: '清除已离线和已取消的记录，保留离线文件。',
      action: '清空',
      destructive: true,
    );
    if (!ok || !_hasTasks(generation)) return;
    setState(() => _clearing = true);
    try {
      await service.workspace.clearFinishedDownloads();
      _notice(generation, '已清空结束的记录');
    } catch (error, stack) {
      _operationError(generation, error, stack, '操作失败，请重试');
    } finally {
      if (_ownsQueue(generation)) setState(() => _clearing = false);
    }
  }

  Future<void> _run(int generation, int id, Future<void> Function(MangaWorkspacePort workspace) action) async {
    if (!_hasTasks(generation) || _changingQueue || _busy.contains(id)) return;
    setState(() => _busy.add(id));
    try {
      await action(_loadedService.workspace);
    } catch (error, stack) {
      _operationError(generation, error, stack, '操作失败，请重试');
    } finally {
      if (_ownsQueue(generation)) setState(() => _busy.remove(id));
    }
  }

  Future<void> _toggleQueue(int generation, bool pause) async {
    if (!_hasTasks(generation) || _changingQueue || _busy.isNotEmpty) return;
    final workspace = _loadedService.workspace;
    setState(() => _changingQueue = true);
    try {
      if (pause) {
        await workspace.pauseAllDownloads();
      } else {
        await workspace.resumeAllDownloads();
      }
    } catch (error, stack) {
      _operationError(generation, error, stack, '队列操作失败，请重试');
    } finally {
      if (_ownsQueue(generation)) setState(() => _changingQueue = false);
    }
  }

  Future<void> _reorder(int generation, int id, int to) async {
    if (!_hasTasks(generation)) return;
    final tasks = _tasks!;
    final from = tasks.indexWhere((task) => task.chapterId == id);
    if (from < 0 || from == to || to < 0 || to >= tasks.length) return;
    final task = tasks[from];
    if (task.status == MangaDownloadStatus.published || task.status == MangaDownloadStatus.cancelled) return;
    await _run(generation, id, (workspace) async {
      // 松手时就把行留在目标位置，失败时只回滚尚未被队列新快照取代的顺序。
      final order = tasks.toList();
      order.insert(to, order.removeAt(from));
      setState(() => _tasks = order);
      try {
        await workspace.moveDownload(id, to - from);
      } catch (_) {
        if (_ownsQueue(generation) && identical(_tasks, order)) setState(() => _tasks = tasks);
        rethrow;
      }
    });
  }

  Future<void> _actions(BuildContext anchor, int generation, MangaDownloadTask task, int index) async {
    if (!_hasTasks(generation)) return;
    final published = task.status == MangaDownloadStatus.published;
    final service = _loadedService;
    final restore = _loadedRestore;
    final action = await showCampusMenu<_TaskAction>(
      anchor,
      items: [
        if (published)
          const CampusMenuItem(value: _TaskAction.delete, label: '删除离线', icon: CampusIcons.delete, destructive: true)
        else ...[
          if (index > 0) ...[
            const CampusMenuItem(value: _TaskAction.top, label: '置顶', icon: CampusIcons.collapse),
            const CampusMenuItem(value: _TaskAction.up, label: '上移', icon: CampusIcons.arrowUp),
          ],
          if (index + 1 < _tasks!.length) ...[
            const CampusMenuItem(value: _TaskAction.down, label: '下移', icon: CampusIcons.arrowDown),
            const CampusMenuItem(value: _TaskAction.bottom, label: '置底', icon: CampusIcons.expand),
          ],
          const CampusMenuItem(value: _TaskAction.cancel, label: '取消下载', icon: CampusIcons.close, destructive: true),
        ],
      ],
    );
    if (action == null || !mounted || !_hasTasks(generation)) return;
    final id = task.chapterId;
    switch (action) {
      case _TaskAction.top || _TaskAction.bottom:
        await _reorder(generation, id, action == _TaskAction.top ? 0 : _tasks!.length - 1);
      case _TaskAction.up || _TaskAction.down:
        await _run(generation, id, (workspace) => workspace.moveDownload(id, action == _TaskAction.up ? -1 : 1));
      case _TaskAction.cancel || _TaskAction.delete:
        final ok = await confirmMangaRemoveDownload(context, published: published);
        if (!ok || !_hasTasks(generation) || !_canShowNotice(service, restore)) return;
        await _run(generation, id, (workspace) async {
          if (published) {
            service.beginOfflineDelete();
            try {
              await workspace.deleteOfflineChapter(id);
            } finally {
              await service.endOfflineDelete(
                shouldRefresh: () => service.restoreRevision == restore && generation == _generation,
              );
            }
          } else {
            await workspace.cancelDownload(id);
          }
        });
    }
  }

  Widget _quota(MangaDownloadPreferences prefs, MangaDownloadQuotaUsage usage) {
    final generation = _generation;
    final bytes = usage.usedBytes + usage.stagingBytes;
    final pause = _tasks!.any((task) => task.running);
    final resume = _tasks!.any((task) => task.status == MangaDownloadStatus.paused);
    String size(int bytes) => (bytes / (1 << 20)).toStringAsFixed(1);
    return CampusSurface(
      margin: const EdgeInsets.only(bottom: CampusGap.large),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('已用 ${size(bytes)} / ${prefs.quotaBytes >> 20} MiB', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: CampusGap.small),
          LinearProgressIndicator(
            value: (bytes / prefs.quotaBytes).clamp(0, 1),
            borderRadius: BorderRadius.circular(CampusGap.tight),
          ),
          const SizedBox(height: CampusGap.small),
          DotSeparatedText(
            [
              if (usage.stagingBytes > 0) '暂存 ${size(usage.stagingBytes)} MiB',
              if (usage.reservedBytes > 0) '下载预留 ${size(usage.reservedBytes)} MiB',
              '保留余量 ${MangaDownloadPreferences.headroomBytes >> 20} MiB',
            ].join(' · '),
            style: TextStyle(color: CampusPalette.of(context).onSurfaceVariant),
          ),
          if (pause || resume || _changingQueue) ...[
            const SizedBox(height: CampusGap.medium),
            FilledButton.icon(
              style: campusProminent,
              onPressed: _changingQueue || _busy.isNotEmpty ? null : () => _toggleQueue(generation, pause),
              icon: _changingQueue ? const CampusLoader(size: 20) : CampusIcon(pause ? CampusIcons.pause : CampusIcons.resume),
              label: Text(_changingQueue ? '正在处理' : pause ? '全部暂停' : '继续队列'),
            ),
          ],
        ],
      ),
    );
  }

  Widget? _button(int generation, MangaDownloadTask task) {
    final id = task.chapterId;
    Widget action(String label, IconData icon, VoidCallback run) =>
        FilledButton.icon(onPressed: _changingQueue ? null : run, icon: CampusIcon(icon), label: Text(label));
    return switch (task.status) {
      MangaDownloadStatus.queued ||
      MangaDownloadStatus.resolving ||
      MangaDownloadStatus.downloading => action('暂停', CampusIcons.pause, () => _run(generation, id, (w) => w.pauseDownload(id))),
      MangaDownloadStatus.paused => action('继续', CampusIcons.resume, () => _run(generation, id, (w) => w.resumeDownload(id))),
      MangaDownloadStatus.authRequired ||
      MangaDownloadStatus.failed => action('重试', CampusIcons.sync, () => _run(generation, id, (w) => w.retryDownload(id))),
      MangaDownloadStatus.published => action('打开', CampusIcons.course, () {
        if (!_hasTasks(generation) || !mangaCanAct(context, _loadedService, _loadedRestore)) return;
        final service = _loadedService;
        final runtime = widget.runtime;
        unawaited(Navigator.push<void>(
          context,
          CampusPageRoute<void>(
            builder: (_) => MangaReaderPage(runtime: runtime, service: service, chapterId: id),
          ),
        ));
      }),
      _ => null,
    };
  }

  Widget _task(int generation, List<MangaDownloadTask> tasks, int index) {
    final task = tasks[index];
    final palette = CampusPalette.of(context);
    final busy = _busy.contains(task.chapterId);
    final total = task.totalPages;
    final count = task.completedPages;
    final active = task.status != MangaDownloadStatus.cancelled;
    final draggable = active && task.status != MangaDownloadStatus.published && tasks.length > 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(CampusGap.tight, CampusGap.small, CampusGap.tight, CampusGap.small),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (draggable)
                ReorderableDragStartListener(
                  index: index,
                  enabled: !_changingQueue && _busy.isEmpty,
                  child: Semantics(
                    label: '按住拖动排序',
                    child: SizedBox.square(
                      dimension: kMinInteractiveDimension,
                      child: ColoredBox(
                        color: Colors.transparent,
                        child: Center(child: CampusIcon(CampusIcons.dragHandle, size: 20, color: palette.onSurfaceVariant)),
                      ),
                    ),
                  ),
                )
              else
                const SizedBox(width: CampusGap.medium),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(task.title, style: Theme.of(context).textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text(task.chapterName, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              const SizedBox(width: CampusGap.small),
              if (busy) const CampusLoader(size: 20) else ?_button(generation, task),
              if (active)
                Builder(
                  builder: (anchor) => IconButton(
                    tooltip: '任务操作',
                    onPressed: busy || _changingQueue ? null : () => _actions(anchor, generation, task, index),
                    icon: const CampusIcon(CampusIcons.manage),
                  ),
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.tight),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DotSeparatedText(
                  [mangaDownloadLabel(task.status), if (total > 0) total == 1 ? '$count/$total 页' : '$count / $total 页'].join(' · '),
                  style: TextStyle(
                    fontSize: CampusFontSize.secondary,
                    color: palette.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (total > 0 && (task.running || task.status == MangaDownloadStatus.paused))
                  Padding(
                    padding: const EdgeInsets.only(top: CampusGap.tight),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: (count / total).clamp(0, 1)),
                      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      builder: (_, value, _) => LinearProgressIndicator(
                        value: value,
                        borderRadius: BorderRadius.circular(CampusGap.tight),
                      ),
                    ),
                  ),
                if (task.error case final error?) Text(error, style: TextStyle(color: palette.danger)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_failed) return CampusLoadError(message: '加载下载队列失败', onRetry: _load);
    final generation = _generation;
    final tasks = _tasks;
    final prefs = _preferences;
    final usage = _usage;
    if (tasks == null || prefs == null || usage == null) return const CampusLoading(label: '加载下载队列');
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.large, 0),
          sliver: SliverToBoxAdapter(child: _quota(prefs, usage)),
        ),
        if (tasks.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
              child: mangaActivityEmpty(
                context,
                CampusIcons.download,
                '暂无下载任务',
                subtitle: '在远端或扩展漫画详情页可离线缓存章节',
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
            sliver: CampusSliverCard(
              sliver: SliverReorderableList(
                key: ValueKey(generation),
                itemCount: tasks.length,
                onReorderItem: (from, to) {
                  if (from >= 0 && from < tasks.length) unawaited(_reorder(generation, tasks[from].chapterId, to));
                },
                proxyDecorator: (child, _, _) => CampusSurface(padding: EdgeInsets.zero, child: child),
                itemBuilder: (context, index) => CampusCardRow(
                  key: ValueKey(tasks[index].chapterId),
                  first: index == 0,
                  last: index + 1 == tasks.length,
                  child: Column(
                    children: [
                      if (index > 0) Divider(indent: CampusGap.large, height: 1, color: CampusPalette.of(context).outlineSubtle),
                      _task(generation, tasks, index),
                    ],
                  ),
                ),
              ),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: CampusGap.large)),
        const CampusScrollTail(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('下载队列'),
      leading: IconButton(tooltip: '返回', icon: const CampusIcon(CampusIcons.back), onPressed: () => Navigator.pop(context)),
      actions: [
        Builder(
          builder: (anchor) {
            final generation = _generation;
            return CampusGlassCircleButton(
              size: 44,
              label: '下载操作',
              busy: _clearing,
              icon: const CampusIcon(CampusIcons.manage),
              onPressed: _clearing || !_hasTasks(generation) ? null : () => _menu(anchor, generation),
            );
          },
        ),
        const SizedBox(width: CampusGap.small),
      ],
    ),
    body: CampusScrollFade(
      child: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 720), child: _body()),
        ),
      ),
    ),
  );
}

final mangaQuotaOptions = Map<int, String>.unmodifiable({
  512 << 20: '512 MiB',
  for (final gib in const [1, 2, 4, 8, 16]) gib << 30: '$gib GiB',
});

Future<bool> confirmMangaDeleteAfterRead(BuildContext context) => showCampusConfirm(
  context,
  title: '开启读后删除？',
  message: '读完后自动删除离线副本（含外部下载），保留有书签、已固定和正在阅读的章节。',
  action: '开启',
  destructive: true,
);

class _DownloadSettings extends StatefulWidget {
  const _DownloadSettings({required this.initial, required this.save});

  final MangaDownloadPreferences initial;
  final Future<bool> Function(MangaDownloadPreferences prefs) save;

  @override
  State<_DownloadSettings> createState() => _DownloadSettingsState();
}

class _DownloadSettingsState extends State<_DownloadSettings> {
  late MangaDownloadPreferences _preferences = widget.initial;
  bool _saving = false;

  Future<void> _save(MangaDownloadPreferences next) async {
    if (_saving) return;
    if (next.deleteAfterRead && !_preferences.deleteAfterRead) {
      final agreed = await confirmMangaDeleteAfterRead(context);
      if (!mounted || !agreed) return;
    }
    setState(() => _saving = true);
    try {
      final saved = await widget.save(next);
      if (mounted && saved) setState(() => _preferences = next);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = _preferences;
    return PopScope(
      canPop: !_saving,
      child: MangaSheet(
        title: '下载设置',
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          children: [
            SizedBox(height: campusFieldGap(context)),
            CampusMenuField<int>(
              label: '离线配额',
              value: prefs.quotaBytes,
              items: [
                for (final entry in mangaQuotaOptions.entries)
                  CampusMenuItem(value: entry.key, label: entry.value, icon: CampusIcons.download),
              ],
              onChanged: _saving ? null : (value) => _save(prefs.copyWith(quotaBytes: value)),
            ),
            CampusSwitchTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('保存为 CBZ'),
              value: prefs.saveAsCbz,
              onChanged: (value) => _save(prefs.copyWith(saveAsCbz: value)),
            ),
            CampusSwitchTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('读后删除'),
              value: prefs.deleteAfterRead,
              onChanged: (value) => _save(prefs.copyWith(deleteAfterRead: value)),
            ),
            if (_saving) const CampusLoading(label: '保存中', inline: true),
          ],
        ),
      ),
    );
  }
}
