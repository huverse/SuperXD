import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_export.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

class AnimeDownloadsPage extends StatelessWidget {
  const AnimeDownloadsPage({super.key, required this.service});

  final AnimeService service;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: service,
    builder: (_, _) => _Queue(
      key: ValueKey((service, service.dataGeneration, service.ports.downloads)),
      service: service,
      port: service.ports.downloads,
    ),
  );
}

void _downloadSettings(BuildContext context, AnimeService service) =>
    unawaited(AnimeRoutes.settings(context, service, section: AnimeSettingsSection.downloads));

class AnimeDownloadUsage extends StatelessWidget {
  const AnimeDownloadUsage({super.key, required this.service, required this.used, this.tasks = const []});

  final AnimeService service;
  final int used;
  final Iterable<AnimeDownloadItem> tasks;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final quota = service.settings.offlineQuotaBytes;
    final full = used * 10 >= quota * 9;
    final running = tasks.where((task) => task.state == AnimeDownloadState.running).length;
    final queued = tasks.where((task) => task.state == AnimeDownloadState.queued).length;
    final pending = tasks.where((task) => task.sidecarStatus.containsValue(AnimeSidecarStatus.pending)).length;
    final summary = [
      if (running > 0) '正在下载 $running 集',
      if (queued > 0) '$queued 集排队中',
      if (pending > 0) '$pending 集正在下载附件',
    ];
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.small,
        children: [
          Row(
            spacing: CampusGap.small,
            children: [
              CampusIcon(
                full ? CampusIcons.warning : CampusIcons.folder,
                size: 20,
                color: full ? palette.attentionText : palette.onSurfaceVariant,
              ),
              Expanded(
                child: Text(
                  '${animeBytes(used)} / ${animeBytes(quota)}',
                  style: text.titleMedium?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: full ? palette.attentionText : null,
                  ),
                ),
              ),
            ],
          ),
          LinearProgressIndicator(
            semanticsLabel: '离线空间用量',
            value: (used / quota).clamp(0.0, 1.0),
            borderRadius: BorderRadius.circular(CampusGap.small),
            minHeight: CampusGap.small,
            color: full ? palette.attention : palette.accent,
            backgroundColor: palette.outlineSubtle,
            trackGap: 0,
            stopIndicatorRadius: 0,
          ),
          if (full)
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                Text(used >= quota ? '配额已满' : '配额即将用完', style: text.bodyMedium?.copyWith(color: palette.attentionText)),
                FilledButton.tonalIcon(
                  onPressed: () => _downloadSettings(context, service),
                  icon: const CampusIcon(CampusIcons.settings),
                  label: const Text('调整上限'),
                ),
              ],
            ),
          if (summary.isNotEmpty)
            DotSeparatedText(
              summary.join(' · '),
              style: text.bodyMedium?.copyWith(
                color: palette.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
        ],
      ),
    );
  }
}

/// 核验只在用户打开弹层后开始。底层没有中断接口，取消后丢弃结果，不执行清理。
class AnimeDownloadAuditSheet extends StatefulWidget {
  const AnimeDownloadAuditSheet({super.key, required this.service, this.onScanned});

  final AnimeService service;
  final ValueChanged<int>? onScanned;

  static Future<void> show(BuildContext context, AnimeService service, {ValueChanged<int>? onScanned}) async {
    final item = await service.pushSheet<AnimeDownloadItem>(
      context,
      (_) => AnimeDownloadAuditSheet(service: service, onScanned: onScanned),
    );
    if (item == null || !context.mounted || ModalRoute.isCurrentOf(context) == false) return;
    await AnimeRoutes.sources(context, service, item.subject, target: item.episode);
  }

  @override
  State<AnimeDownloadAuditSheet> createState() => _DownloadAuditState();
}

class _DownloadAuditState extends State<AnimeDownloadAuditSheet> {
  late final _port = widget.service.ports.downloads!;
  List<AnimeCorruptArtifact>? _artifacts;
  Map<String, AnimeDownloadItem> _known = const {};
  bool _failed = false;
  bool _cleaning = false;

  bool get _current => ModalRoute.isCurrentOf(context) != false && identical(widget.service.ports.downloads, _port);

  @override
  void initState() {
    super.initState();
    unawaited(_scan());
  }

  Future<void> _scan() async {
    setState(() {
      _artifacts = null;
      _failed = false;
    });
    try {
      final result = await _port.listCorruptArtifacts();
      if (!mounted || !_current) return;
      final keys = {for (final item in result) item.taskKey};
      final known = {
        for (final task in _port.downloadTasks)
          if (keys.contains(task.taskKey) && task.state == AnimeDownloadState.completed) task.taskKey: task,
      };
      _update(result, known);
    } catch (error, stack) {
      campusLog('[Anime] action=scan_offline errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _failed = true);
    }
  }

  void _update(List<AnimeCorruptArtifact> artifacts, Map<String, AnimeDownloadItem> known) {
    setState(() {
      _artifacts = artifacts;
      _known = known;
    });
    widget.onScanned?.call(artifacts.fold<int>(0, (sum, artifact) => sum + artifact.bytes));
  }

  Future<void> _clean({AnimeDownloadItem? retry}) async {
    if (_cleaning || _artifacts == null) return;
    final affected = _artifacts!.where((row) => retry == null || retry.taskKey == row.taskKey).toList();
    final keys = {for (final row in affected) row.taskKey};
    final size = affected.fold<int>(0, (sum, row) => sum + row.bytes);
    final confirm = await showCampusConfirm(
      context,
      title: retry == null ? '清理残留？' : '清理后重新下载？',
      message: retry == null
          ? '将复核 ${keys.length} 份文件，只删除仍损坏的部分，最多可释放 ${animeBytes(size)}。'
          : '将删除「${retry.episodeTitle}」的损坏文件，重新选择番源和分集。',
      action: retry == null ? '清理' : '清理并选源',
      destructive: true,
    );
    if (!confirm || !mounted || !_current) return;
    setState(() => _cleaning = true);
    try {
      final removed = await _port.cleanCorruptArtifacts(taskKeys: keys);
      if (!mounted || !_current) return;
      if (removed != keys.length) {
        showCampusToast(context, '已清理 $removed 份，正在重新检查');
        await _scan();
        return;
      }
      _update(
        _artifacts!.where((row) => !keys.contains(row.taskKey)).toList(),
        Map.of(_known)..removeWhere((key, _) => keys.contains(key)),
      );
      Navigator.pop(context, retry);
      if (retry == null) showCampusToast(context, '已清理 $removed 份残留文件');
    } catch (error, stack) {
      campusLog('[Anime] action=clean_offline errorType=${error.runtimeType}\n$stack');
      if (mounted && _current) {
        showCampusToast(context, '清理未完成，正在重新检查');
        await _scan();
      }
    } finally {
      if (mounted) setState(() => _cleaning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _artifacts;
    final text = Theme.of(context).textTheme;
    final palette = CampusPalette.of(context);
    final ports = widget.service.ports;
    final canSearch = ports.sources != null && ports.extensions != null;
    return PopScope<AnimeDownloadItem>(
      canPop: !_cleaning,
      child: CampusSheetPanel(
        child: Align(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: AnimeWidth.list),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(CampusGap.large),
              children: [
                Text('检查离线文件', style: text.titleLarge),
                const SizedBox(height: CampusGap.medium),
                if (_failed)
                  CampusLoadError(message: '读不到离线目录', onRetry: _scan)
                else if (rows == null)
                  const CampusLoading(label: '正在检查离线文件')
                else if (rows.isEmpty)
                  const Text('未发现损坏文件')
                else ...[
                  DotSeparatedText(
                    [
                      if (_known.isNotEmpty) '${_known.length} 集不完整',
                      if (rows.length > _known.length) '${rows.length - _known.length} 份残留文件',
                      '可回收 ${animeBytes(rows.fold<int>(0, (sum, item) => sum + item.bytes))}',
                    ].join(' · '),
                    style: text.bodyLarge?.copyWith(color: palette.attentionText),
                  ),
                  const SizedBox(height: CampusGap.medium),
                  FilledButton.icon(
                    style: campusDestructive,
                    onPressed: _cleaning ? null : () => _clean(),
                    icon: _cleaning ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.delete),
                    label: const Text('清理残留'),
                  ),
                  for (final row in rows)
                    if (_known[row.taskKey] case final task?)
                      Padding(
                        padding: const EdgeInsets.only(top: CampusGap.medium),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(task.subject.displayTitle, style: text.titleMedium),
                            DotSeparatedText('${task.episodeTitle} · ${animeBytes(row.bytes)}'),
                            if (canSearch)
                              TextButton.icon(
                                onPressed: _cleaning ? null : () => _clean(retry: task),
                                icon: const CampusIcon(CampusIcons.download),
                                label: const Text('重新下载'),
                              ),
                          ],
                        ),
                      ),
                ],
                TextButton.icon(
                  onPressed: _cleaning ? null : () => Navigator.maybePop(context),
                  icon: const CampusIcon(CampusIcons.close),
                  label: Text(rows == null && !_failed ? '取消' : '关闭'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Queue extends StatefulWidget {
  const _Queue({super.key, required this.service, required this.port});

  final AnimeService service;
  final AnimeDownloadsPort? port;

  @override
  State<_Queue> createState() => _QueueState();
}

enum _Menu { priority, export, retryDanmaku, retrySubtitle, delete }

enum _Batch {
  select,
  pause,
  resume,
  completed,
  restore,
  failed,
  inspect,
  watched,
  settings,
  pauseSelected,
  resumeSelected,
  delete,
}

class _QueueState extends State<_Queue> with WidgetsBindingObserver {
  final _tasks = <String, AnimeDownloadItem>{};
  final _busy = <String, _Menu?>{};
  final _deleting = <String>{};
  final _collapsed = <String>{};
  final _selected = <String>{};
  bool _selecting = false;
  StreamSubscription<void>? _subscription;
  int? _used;
  bool _failed = false;
  bool _opening = false;
  _Batch? _batch;
  int? _refreshFrame;

  AnimeDownloadsPort get _port => widget.port!;
  final _recoveries = <Completer<void>>{};

  Completer<void> _startRecovery() {
    final cancel = Completer<void>();
    _recoveries.add(cancel);
    return cancel;
  }

  void _finishRecovery(Completer<void> cancel) => _recoveries.remove(cancel);

  void _cancelRecovery() {
    for (final cancel in _recoveries) {
      cancel.complete();
    }
    _recoveries.clear();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // [人工决策-2026-12-24 17:20:00] 弹层和分屏短暂失焦不打断网页取流。
    if (state != AppLifecycleState.resumed && state != AppLifecycleState.inactive) _cancelRecovery();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.port != null) unawaited(_listen());
  }

  Future<void> _listen() async {
    try {
      final retry = _failed;
      if (retry) {
        setState(() {
          _failed = false;
          _used = null;
        });
      }
      await _port.downloadsReady(retry: retry);
      if (!mounted) return;
      _subscription = _port.downloadChanges.listen(
        (_) => _scheduleRefresh(),
        onError: _readFailed,
        cancelOnError: true,
      );
      _refresh();
    } catch (error, stack) {
      _readFailed(error, stack);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelRecovery();
    _cancelRefresh();
    unawaited(_subscription?.cancel().catchError(_log));
    super.dispose();
  }

  void _log(Object error, StackTrace stack) {
    campusLog('[Anime] action=downloads errorType=${error.runtimeType}\n$stack');
  }

  void _readFailed(Object error, StackTrace stack) {
    _log(error, stack);
    if (!mounted) return;
    _cancelRecovery();
    _cancelRefresh();
    unawaited(_subscription?.cancel().catchError(_log));
    setState(() {
      _failed = true;
      _clearSelection();
    });
  }

  // 批量指令逐集发回事件。页面每帧只重建一次快照，避免满队列产生平方级拷贝。
  void _scheduleRefresh() {
    if (!mounted || _failed) return;
    _refreshFrame ??= WidgetsBinding.instance.scheduleFrameCallback((_) {
      _refreshFrame = null;
      _refresh();
    });
  }

  void _cancelRefresh() {
    if (_refreshFrame case final id?) WidgetsBinding.instance.cancelFrameCallbackWithId(id);
    _refreshFrame = null;
  }

  void _refresh() {
    if (!mounted || _failed) return;
    _cancelRefresh();
    try {
      final tasks = {for (final item in _port.downloadTasks) item.taskKey: item};
      final used = _port.downloadUsedBytes;
      setState(() {
        // 保留首次展示的顺序。优先操作只调整调度顺序，不让后续分集在手指下移位。
        _tasks.removeWhere((key, _) => !tasks.containsKey(key));
        _tasks.addAll(tasks);
        _selected.retainAll(tasks.keys);
        _collapsed.retainAll(tasks.values.map((item) => item.subject.subjectId));
        if (tasks.isEmpty) _clearSelection();
        _used = used;
      });
    } catch (error, stack) {
      _readFailed(error, stack);
    }
  }

  bool get _canBatch => !_failed && _batch == null && _busy.isEmpty && _deleting.isEmpty;

  Future<void> _batchMenu(BuildContext anchor) async {
    final action = await showCampusMenu<_Batch>(
      anchor,
      items: [
        if (_tasks.isNotEmpty)
          const CampusMenuItem(value: _Batch.select, label: '选择', icon: CampusIcons.selectMultiple),
        const CampusMenuItem(value: _Batch.inspect, label: '检查离线文件', icon: CampusIcons.search),
        if (_tasks.values.any(
          (item) =>
              item.state == AnimeDownloadState.completed &&
              item.sidecarStatus.values.every((status) => status == AnimeSidecarStatus.completed),
        ))
          const CampusMenuItem(value: _Batch.completed, label: '清理完成记录', icon: CampusIcons.history),
        if (_tasks.values.any((item) => item.state == AnimeDownloadState.completed))
          const CampusMenuItem(value: _Batch.watched, label: '删除已看完', icon: CampusIcons.delete, destructive: true),
        if (_tasks.values.any((item) => item.state == AnimeDownloadState.failed))
          const CampusMenuItem(value: _Batch.failed, label: '清除失败任务', icon: CampusIcons.delete, destructive: true),
        const CampusMenuItem(value: _Batch.restore, label: '恢复离线记录', icon: CampusIcons.restore),
        const CampusMenuItem(value: _Batch.settings, label: '下载设置', icon: CampusIcons.settings),
      ],
    );
    if (action != null && mounted && _canBatch) await _apply(action);
  }

  Future<void> _apply(_Batch action) async {
    if (!_canBatch) return;
    setState(() => _batch = action);
    try {
      switch (action) {
        case _Batch.pause:
          await _port.pauseAll();
        case _Batch.resume:
          final cancel = _startRecovery();
          try {
            await _port.resumeAll(cancel: cancel.future);
          } finally {
            _finishRecovery(cancel);
          }
          if (mounted &&
              !cancel.isCompleted &&
              _port.downloadTasks.any((item) => item.state == AnimeDownloadState.paused && item.needsSource)) {
            showCampusToast(context, '部分任务需重新选源');
          }
        case _Batch.completed:
        case _Batch.failed:
          final completed = action == _Batch.completed;
          final confirm = await showCampusConfirm(
            context,
            title: completed ? '清理完成记录？' : '清除失败任务？',
            message: completed ? '只移除队列记录，离线视频仍占用空间，可在菜单恢复。' : '将删除失败任务和对应的暂存文件。',
            action: completed ? '清理' : '清除',
            destructive: true,
          );
          if (!confirm || !mounted || _failed) return;
          await (completed ? _port.clearCompleted() : _port.clearFailed());
          if (mounted && completed) showCampusToast(context, '已清理记录，离线视频已保留');
        case _Batch.restore:
          final count = _tasks.length;
          await _port.restoreCompleted();
          if (mounted && _port.downloadTasks.length == count) showCampusToast(context, '没有可恢复的空位或记录');
        case _Batch.inspect:
          await AnimeDownloadAuditSheet.show(context, widget.service);
        case _Batch.settings:
          _downloadSettings(context, widget.service);
        case _Batch.select:
          _selecting = _tasks.isNotEmpty;
        case _Batch.watched:
          final watched = await _watched();
          if (!mounted || _failed || ModalRoute.isCurrentOf(context) == false) return;
          if (watched.isEmpty) {
            showCampusToast(context, '没有已看完的离线分集');
            return;
          }
          await _applySelected(_Batch.delete, watched, watchedOnly: true);
        case _Batch.delete:
        case _Batch.pauseSelected:
        case _Batch.resumeSelected:
          await _applySelected(action, _selected.map((key) => _tasks[key]).nonNulls.toList());
      }
    } catch (error, stack) {
      _log(error, stack);
      if (mounted) showCampusToast(context, '队列操作未完成，请重试');
    } finally {
      _batch = null;
      _refresh();
    }
  }

  // 只对当前队列按番读一次分集进度。远端「已看」不代表本机已播完，换版也不能代删。
  Future<List<AnimeDownloadItem>> _watched() async {
    final groups = <String, List<AnimeDownloadItem>>{};
    for (final task in _tasks.values) {
      if (task.state == AnimeDownloadState.completed && !task.sidecarStatus.containsValue(AnimeSidecarStatus.pending)) {
        (groups[task.subject.subjectId] ??= []).add(task);
      }
    }
    final watched = <AnimeDownloadItem>[];
    for (final entry in groups.entries) {
      if (!mounted || _failed) return [];
      final progress = await widget.service.workspace.loadTrackingProgress(entry.key, {
        for (final task in entry.value) task.episodeId,
      });
      for (final task in entry.value) {
        final row = progress[task.episodeId];
        if (row == null ||
            !row.playbackCompleted ||
            row.lastPlayedAt == null ||
            row.sourceDigest != task.sourceDigest ||
            row.sourceId.isEmpty ||
            row.sourceId != task.sourceId ||
            row.roadKey.isEmpty ||
            row.roadKey != task.roadKey) {
          continue;
        }
        watched.add(task);
      }
    }
    return watched;
  }

  Future<void> _applySelected(_Batch action, List<AnimeDownloadItem> selected, {bool watchedOnly = false}) async {
    if (action == _Batch.delete) {
      final confirmed = await showCampusConfirm(
        context,
        title: watchedOnly ? '删除已看完的分集？' : '删除所选下载？',
        message: [
          '将删除 ${selected.length} 集的任务和离线文件，${_sizeLabel(selected)}。',
          for (final item in selected)
            [
              item.subject.displayTitle,
              item.episodeTitle,
              _sizeLabel([item]),
              item.sourceName,
              item.roadName,
            ].where((label) => label.isNotEmpty).join(' · '),
        ].join('\n'),
        action: '删除',
        destructive: true,
      );
      if (!confirmed || !mounted || _failed) return;
      // 若确认和事件同帧返回，先拉取最新快照，不能删掉确认后已变化的任务。
      _refresh();
      if (_failed) return;
    }
    var failed = 0;
    var skipped = 0;
    final cancel = _startRecovery();
    try {
      for (final item in selected) {
        if (!mounted || _failed || cancel.isCompleted) break;
        final key = item.taskKey;
        final task = _tasks[key];
        if (task == null ||
            task.state != item.state ||
            task.sourceDigest != item.sourceDigest ||
            task.sourceId != item.sourceId ||
            task.roadKey != item.roadKey ||
            task.subject.subjectId != item.subject.subjectId ||
            task.episodeId != item.episodeId) {
          skipped++;
          continue;
        }
        try {
          if (action == _Batch.delete) {
            if (watchedOnly && task.sidecarStatus.containsValue(AnimeSidecarStatus.pending)) {
              skipped++;
              continue;
            }
            await _port.deleteDownload(key);
          } else if (action == _Batch.pauseSelected && _active(task)) {
            await _port.pauseDownload(key);
          } else if (action == _Batch.resumeSelected && _resumable(task)) {
            if (task.needsSource) {
              if (task.sourceDigest == null || !await _port.recoverDownload(key, cancel: cancel.future)) {
                failed++;
              }
            } else if (task.state == AnimeDownloadState.paused) {
              await _port.resumeDownload(key);
            } else {
              await _port.retryDownload(key);
            }
          }
        } catch (error, stack) {
          _log(error, stack);
          failed++;
        }
      }
    } finally {
      _finishRecovery(cancel);
    }
    if (!mounted || _failed) return;
    if (cancel.isCompleted) {
      showCampusToast(context, '已停止批量操作');
    } else if (failed > 0 || skipped > 0) {
      showCampusToast(
        context,
        [if (skipped > 0) '$skipped 集已变化，已跳过', if (failed > 0) '$failed 集操作未完成，可单独重试'].join(' · '),
      );
    } else {
      _clearSelection();
    }
  }

  void _clearSelection() {
    _selected.clear();
    _selecting = false;
  }

  void _toggle(String taskKey) {
    if (!_canBatch) return;
    setState(() {
      _selecting = true;
      if (!_selected.add(taskKey)) _selected.remove(taskKey);
    });
  }

  Future<void> _deleteGroup(BuildContext anchor, AnimeSubject subject) async {
    final id = subject.subjectId;
    final delete = await showCampusMenu<bool>(
      anchor,
      items: const [CampusMenuItem(value: true, label: '删除整部', icon: CampusIcons.delete, destructive: true)],
    );
    if (delete != true || !mounted || _locked(id)) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '删除整部下载？',
      message: '将停止「${subject.displayTitle}」的下载并删除所有离线分集。',
      action: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted || _locked(id)) return;
    setState(() => _deleting.add(id));
    try {
      await _port.deleteSubjectDownloads(id);
    } catch (error, stack) {
      _log(error, stack);
      if (mounted) showCampusToast(context, '删除失败，请重试');
    } finally {
      _deleting.remove(id);
      _refresh();
    }
  }

  bool _locked(String id) =>
      _failed ||
      _deleting.contains(id) ||
      !_tasks.values.any((item) => item.subject.subjectId == id) ||
      _busy.keys.any((key) => _tasks[key]?.subject.subjectId == id);

  Future<void> _menu(BuildContext anchor, AnimeDownloadItem item) async {
    final action = await showCampusMenu<_Menu>(
      anchor,
      items: [
        if (item.state == AnimeDownloadState.queued)
          const CampusMenuItem(value: _Menu.priority, label: '优先下载', icon: CampusIcons.arrowUp),
        if (item.state == AnimeDownloadState.completed && !item.sidecarStatus.containsValue(AnimeSidecarStatus.pending))
          for (final kind in AnimeSidecarKind.values)
            if (item.sidecarStatus[kind] == AnimeSidecarStatus.failed)
              CampusMenuItem(
                value: kind == AnimeSidecarKind.danmaku ? _Menu.retryDanmaku : _Menu.retrySubtitle,
                label: kind == AnimeSidecarKind.danmaku ? '重试弹幕' : '重试字幕',
                icon: CampusIcons.sync,
              ),
        if (item.state == AnimeDownloadState.completed && _port is AnimeExportPort)
          const CampusMenuItem(value: _Menu.export, label: '导出到本地文件', icon: CampusIcons.download),
        const CampusMenuItem(value: _Menu.delete, label: '删除本集', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (action == null || !mounted) return;
    if (action == _Menu.delete) {
      final confirmed = await showCampusConfirm(
        context,
        title: '删除本集下载？',
        message: '将移除「${item.episodeTitle}」的任务和离线文件。',
        action: '删除',
        destructive: true,
      );
      if (!confirmed || !mounted) return;
    }
    if (anchor.mounted) await _run(item, menu: action, anchor: anchor);
  }

  Future<void> _export(BuildContext anchor, String key) async {
    final exporter = _port as AnimeExportPort;
    final choices = await exporter.exportChoices(key);
    bool current() => mounted && _canPlay(key);
    if (!current() || !anchor.mounted) return;
    if (choices.isEmpty) throw const AnimeProtectedMedia();
    final selected = await showCampusMenu<AnimeExportKind>(
      anchor,
      items: [
        for (final choice in choices)
          CampusMenuItem(
            value: choice,
            label: switch (choice) {
              AnimeExportKind.mp4 => '视频 MP4',
              AnimeExportKind.hls => '视频 HLS 压缩包',
              AnimeExportKind.danmakuJson => '弹幕 JSON',
              AnimeExportKind.danmakuXml => '弹幕 XML',
              AnimeExportKind.subtitle => '字幕',
            },
            icon: switch (choice) {
              AnimeExportKind.mp4 || AnimeExportKind.hls => CampusIcons.video,
              AnimeExportKind.danmakuJson || AnimeExportKind.danmakuXml => CampusIcons.messages,
              AnimeExportKind.subtitle => CampusIcons.terms,
            },
          ),
      ],
    );
    if (selected == null || !current()) return;
    final bool saved;
    try {
      saved = await exporter.exportEpisode(key, selected, current: current);
    } on AnimeExportRenameFailed {
      if (mounted && _canPlay(key)) showCampusToast(context, '文件已导出，未能确认文件名');
      return;
    }
    if (!mounted || !_canPlay(key)) return;
    showCampusToast(context, saved ? '已导出到本地文件' : '已取消导出');
  }

  Future<void> _play(AnimeDownloadItem item) async {
    final path = await _port.offlinePath(item.taskKey);
    if (!mounted || !_canPlay(item.taskKey)) return;
    if (path == null || path.isEmpty) {
      showCampusToast(context, '离线文件不可用，请重新下载');
      return;
    }
    final progress = widget.service.settings.incognito
        ? null
        : await widget.service.workspace.loadProgress(item.subject.subjectId, item.episodeId);
    if (!mounted || !_canPlay(item.taskKey)) return;
    await widget.service.openPlayer(
      context,
      AnimePlayLaunchRequest(
        subject: item.subject,
        offlinePath: path,
        offlineEpisode: item.episode,
        episodeId: item.episodeId,
        sourceId: item.sourceId,
        roadKey: item.roadKey,
        progress: progress,
      ),
    );
  }

  // 校验大文件时可能切页或删除任务。返回动画结束前 mounted 仍为真。
  bool _canPlay(String key) =>
      !_failed && _tasks[key]?.state == AnimeDownloadState.completed && ModalRoute.isCurrentOf(context) != false;

  Future<void> _recover(AnimeDownloadItem item, {AnimeSidecarKind? sidecar}) async {
    if (item.sourceDigest != null) {
      final cancel = _startRecovery();
      try {
        if (await _port.recoverDownload(item.taskKey, cancel: cancel.future, sidecar: sidecar)) return;
        if (!mounted ||
            cancel.isCompleted ||
            _tasks[item.taskKey]?.state != item.state ||
            ModalRoute.isCurrentOf(context) == false) {
          return;
        }
        showCampusToast(context, '未能恢复原线路，请重新选源');
      } finally {
        _finishRecovery(cancel);
      }
    }
    if (mounted) await AnimeRoutes.sources(context, widget.service, item.subject, target: item.episode);
  }

  Future<void> _run(AnimeDownloadItem item, {_Menu? menu, BuildContext? anchor}) async {
    final key = item.taskKey;
    if (_failed || _busy.containsKey(key) || _deleting.contains(item.subject.subjectId) || !_tasks.containsKey(key)) {
      return;
    }
    if (menu == _Menu.priority && _tasks[key]?.state != AnimeDownloadState.queued) return;
    final opening = menu == null && item.state == AnimeDownloadState.completed;
    if (opening && _opening) return;
    setState(() {
      if (opening) _opening = true;
      _busy[key] = menu;
    });
    try {
      if (menu == _Menu.delete) {
        await _port.deleteDownload(key);
      } else if (menu == _Menu.export) {
        await _export(anchor!, key);
      } else if (menu == _Menu.priority) {
        await _port.prioritizeDownload(key);
        if (mounted) showCampusToast(context, '已优先下载本集');
      } else if (menu == _Menu.retryDanmaku || menu == _Menu.retrySubtitle) {
        final kind = menu == _Menu.retryDanmaku ? AnimeSidecarKind.danmaku : AnimeSidecarKind.subtitle;
        final current = _tasks[key];
        if (current == null || current.sidecarStatus[kind] != AnimeSidecarStatus.failed) return;
        if (current.needsSource) {
          await _recover(current, sidecar: kind);
        } else {
          await _port.retrySidecars(key, kind: kind);
        }
      } else {
        switch (item.state) {
          case AnimeDownloadState.running:
          case AnimeDownloadState.queued:
            await _port.pauseDownload(key);
          case AnimeDownloadState.completed:
            await _play(item);
          case AnimeDownloadState.failed:
          case AnimeDownloadState.paused:
            if (item.needsSource) {
              await _recover(item);
            } else if (item.state == AnimeDownloadState.paused) {
              await _port.resumeDownload(key);
            } else {
              await _port.retryDownload(key);
            }
        }
      }
    } on AnimeProtectedMedia {
      if (mounted) showCampusToast(context, '受保护的分片仅限应用内播放');
    } catch (error, stack) {
      _log(error, stack);
      if (mounted) showCampusToast(context, menu == _Menu.export ? '导出未完成，请检查文件和存储空间' : '操作失败，请重试');
    } finally {
      if (opening) _opening = false;
      _busy.remove(key);
      _refresh();
    }
  }

  CampusModuleBar _bar() {
    if (_selecting) {
      final allSelected = _selected.length == _tasks.length;
      return CampusModuleBar(
        title: Text('已选 ${_selected.length} 集'),
        closing: true,
        onBack: _leaveSelection,
        actions: [
          CampusGlassCircleButton(
            icon: const CampusIcon(CampusIcons.selectMultiple),
            size: 44,
            active: allSelected,
            label: allSelected ? '取消全选' : '全选',
            onPressed: !_canBatch
                ? null
                : () => setState(() {
                    if (allSelected) {
                      _selected.clear();
                    } else {
                      _selected.addAll(_tasks.keys);
                    }
                  }),
          ),
        ],
      );
    }
    final running = _batch == _Batch.pause || _batch != _Batch.resume && _tasks.values.any(_active);
    final canControl = running || _tasks.values.any((item) => item.state == AnimeDownloadState.paused);
    final controlling = _batch == _Batch.pause || _batch == _Batch.resume;
    return CampusModuleBar(
      title: const Text('离线下载'),
      actions: [
        if (!_failed && _used != null) ...[
          if (_tasks.isNotEmpty || controlling)
            CampusGlassCircleButton(
              size: 44,
              icon: CampusIcon(running ? CampusIcons.pause : CampusIcons.resume),
              label: running ? '全部暂停' : '全部继续',
              busy: controlling,
              onPressed: _canBatch && canControl ? () => _apply(running ? _Batch.pause : _Batch.resume) : null,
            ),
          Builder(
            builder: (anchor) => CampusGlassCircleButton(
              size: 44,
              label: '队列操作',
              busy: _batch != null && !controlling && _batch != _Batch.inspect,
              icon: const CampusIcon(CampusIcons.manage),
              onPressed: _canBatch ? () => _batchMenu(anchor) : null,
            ),
          ),
        ],
      ],
    );
  }

  void _leaveSelection() {
    if (_batch != null) {
      _cancelRecovery();
    } else {
      setState(_clearSelection);
    }
  }

  Widget _batchBar() {
    final selected = _selected.map((key) => _tasks[key]).nonNulls;
    CampusBatchButton button(String label, IconData icon, _Batch action, bool enabled) => CampusBatchButton(
      icon: icon,
      label: label,
      destructive: action == _Batch.delete,
      busy: _batch == action,
      onTap: _canBatch && enabled ? () => _apply(action) : null,
    );
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.small),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: AnimeWidth.form),
          child: CampusToastAnchor(
            child: CampusOverlayGlass(
              floating: true,
              radius: CampusGap.section,
              child: CampusBatchBar(
                count: _selected.length,
                actions: [
                  button('暂停', CampusIcons.pause, _Batch.pauseSelected, selected.any(_active)),
                  button('继续', CampusIcons.resume, _Batch.resumeSelected, selected.any(_resumable)),
                  button('删除', CampusIcons.delete, _Batch.delete, selected.isNotEmpty),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: !_selecting,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && _selecting) _leaveSelection();
    },
    child: Scaffold(
      appBar: _bar(),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: AnimePosterScope(
            detail: widget.service.ports.detail,
            automatic: widget.service.ports.browse,
            active: widget.service.ports.browse?.autoBrowseAllowed == true,
            child: AnimeContent(width: AnimeWidth.list, child: _body()),
          ),
        ),
      ),
      bottomNavigationBar: _selecting ? _batchBar() : null,
    ),
  );

  Widget _body() {
    if (_failed) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(CampusGap.large),
        child: CampusSurface(
          child: CampusLoadError(message: '读不到离线目录', onRetry: _listen),
        ),
      );
    }
    if (widget.port == null) {
      return const CampusIllustratedEmpty(icon: CampusIcons.download, title: '当前工作区不支持离线下载');
    }
    return AnimeSkeleton.episodes(loading: _used == null, child: _used == null ? const SizedBox.shrink() : _list());
  }

  Widget _list() {
    final groups = <String, List<AnimeDownloadItem>>{};
    for (final item in _tasks.values) {
      (groups[item.subject.subjectId] ??= []).add(item);
    }
    // 所有分组共用一份惰性列表，长番不会一次构建几百行，也不提前创建屏外组头。
    final rows = <({List<AnimeDownloadItem> group, int index})>[];
    for (final group in groups.values) {
      rows.add((group: group, index: -1));
      if (_collapsed.contains(group.first.subject.subjectId)) continue;
      group.sort(_episodeOrder);
      for (var i = 0; i < group.length; i++) {
        rows.add((group: group, index: i));
      }
    }
    return ListView.builder(
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      itemCount: rows.isEmpty ? 2 : rows.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return AnimeDownloadUsage(service: widget.service, used: _used!, tasks: _tasks.values);
        if (rows.isEmpty) {
          return CampusIllustratedEmpty(
            icon: CampusIcons.download,
            title: '还没有离线番剧',
            subtitle: '选好番源后可以把剧集存到本机',
            action: FilledButton.tonalIcon(
              onPressed: () => AnimeRoutes.search(context, widget.service),
              icon: const CampusIcon(CampusIcons.search),
              label: const Text('去找番'),
            ),
          );
        }
        final row = rows[index - 1];
        final group = row.group;
        final subject = group.first.subject;
        final id = subject.subjectId;
        if (row.index < 0) {
          return AnimeDownloadGroup(
            key: ValueKey('group:$id'),
            items: group,
            expanded: !_collapsed.contains(id),
            busy: _deleting.contains(id),
            selecting: _selecting,
            onToggle: () => setState(() {
              if (!_collapsed.add(id)) _collapsed.remove(id);
            }),
            onMenu: _batch != null || _locked(id) ? null : (anchor) => _deleteGroup(anchor, subject),
          );
        }
        final item = group[row.index];
        final key = item.taskKey;
        final busy = _busy.containsKey(key);
        final disabled = busy || _deleting.contains(id) || _batch != null;
        final canOpen = !_opening || item.state != AnimeDownloadState.completed;
        return _Episode(
          key: ValueKey(key),
          item: item,
          last: row.index + 1 == group.length,
          busy: busy,
          menuBusy: _busy[key] != null,
          retrying: switch (_busy[key]) {
            _Menu.retryDanmaku => AnimeSidecarKind.danmaku,
            _Menu.retrySubtitle => AnimeSidecarKind.subtitle,
            _ => null,
          },
          localOnly: widget.service.ports.browse?.autoBrowseAllowed == false,
          selected: _selecting ? _selected.contains(key) : null,
          onToggle: () => _toggle(key),
          onPressed: disabled || !canOpen ? null : () => _run(item),
          onMenu: disabled ? null : (anchor) => _menu(anchor, item),
          onRetry: disabled || item.sidecarStatus.containsValue(AnimeSidecarStatus.pending)
              ? null
              : (kind) => _run(item, menu: kind == AnimeSidecarKind.danmaku ? _Menu.retryDanmaku : _Menu.retrySubtitle),
          onSettings: () => _downloadSettings(context, widget.service),
        );
      },
    );
  }
}

bool _active(AnimeDownloadItem item) =>
    item.state == AnimeDownloadState.running ||
    item.state == AnimeDownloadState.queued ||
    item.sidecarStatus.containsValue(AnimeSidecarStatus.pending);

bool _resumable(AnimeDownloadItem item) =>
    item.state == AnimeDownloadState.paused || item.state == AnimeDownloadState.failed;

int _episodeOrder(AnimeDownloadItem a, AnimeDownloadItem b) {
  final number = (a.episode?.episodeNumber ?? double.infinity).compareTo(b.episode?.episodeNumber ?? double.infinity);
  if (number != 0) return number;
  final order = (a.episode?.sortOrder ?? 0).compareTo(b.episode?.sortOrder ?? 0);
  if (order != 0) return order;
  return a.taskKey.compareTo(b.taskKey);
}

// 工作区重开后任务元数据可能没有文件大小，不用 0 B 代表整集视频。
String _sizeLabel(List<AnimeDownloadItem> items) {
  final known = items.fold<int>(0, (sum, item) => sum + item.receivedBytes);
  final unknown = items.any((item) => item.state == AnimeDownloadState.completed && item.receivedBytes == 0);
  if (!unknown) return animeBytes(known);
  return known > 0 ? '至少 ${animeBytes(known)}' : '大小未知';
}

/// 可收起的番剧组头。展开时分集由同一列表按需创建，首尾共同构成一张卡片。
class AnimeDownloadGroup extends StatelessWidget {
  const AnimeDownloadGroup({
    super.key,
    required this.items,
    required this.expanded,
    required this.busy,
    required this.selecting,
    required this.onToggle,
    this.onMenu,
  });

  final List<AnimeDownloadItem> items;
  final bool expanded;
  final bool busy;
  final bool selecting;
  final VoidCallback onToggle;
  final ValueChanged<BuildContext>? onMenu;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final subject = items.first.subject;
    return Padding(
      padding: const EdgeInsets.only(top: CampusGap.medium),
      child: CampusCardRow(
        first: true,
        last: !expanded,
        child: Material(
          color: campusSurfaceFill(context),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  button: true,
                  expanded: expanded,
                  child: InkWell(
                    onTap: onToggle,
                    child: Padding(
                      padding: const EdgeInsets.all(CampusGap.medium),
                      child: Row(
                        spacing: CampusGap.small,
                        children: [
                          if (subject.coverUrl.isNotEmpty ||
                              subject.coverMediumUrl.isNotEmpty ||
                              subject.coverLargeUrl.isNotEmpty)
                            ClipRRect(
                              borderRadius: BorderRadius.circular(CampusGap.small),
                              child: SizedBox(width: 40, height: 60, child: AnimePosterImage.cover(subject)),
                            ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  subject.displayTitle,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.titleMedium,
                                ),
                                DotSeparatedText(
                                  '${items.length} 集 · ${_sizeLabel(items)}',
                                  style: text.bodyMedium?.copyWith(
                                    color: palette.onSurfaceVariant,
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          CampusIcon(
                            expanded ? CampusIcons.collapse : CampusIcons.expand,
                            size: 20,
                            color: palette.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (!selecting)
                Builder(
                  builder: (anchor) => IconButton(
                    tooltip: '番剧操作',
                    onPressed: onMenu == null ? null : () => onMenu!(anchor),
                    icon: busy ? const CampusLoader(size: 22) : const CampusIcon(CampusIcons.manage),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Episode extends StatelessWidget {
  const _Episode({
    super.key,
    required this.item,
    required this.busy,
    required this.menuBusy,
    required this.retrying,
    required this.localOnly,
    required this.last,
    required this.selected,
    required this.onToggle,
    required this.onSettings,
    this.onPressed,
    this.onMenu,
    this.onRetry,
  });

  final AnimeDownloadItem item;
  final bool busy;
  final bool menuBusy;
  final AnimeSidecarKind? retrying;
  final bool localOnly;
  final bool last;
  final bool? selected;
  final VoidCallback onToggle;
  final VoidCallback onSettings;
  final VoidCallback? onPressed;
  final ValueChanged<BuildContext>? onMenu;
  final ValueChanged<AnimeSidecarKind>? onRetry;

  String? get _failure => switch (item.failure) {
    AnimeDownloadFailure.restricted => '未获下载授权',
    AnimeDownloadFailure.quota => '离线配额已满',
    AnimeDownloadFailure.network => localOnly ? '等待联网' : '网络异常',
    AnimeDownloadFailure.timeout => '请求超时',
    AnimeDownloadFailure.http => '来源响应异常',
    AnimeDownloadFailure.invalidMedia => '视频无效',
    AnimeDownloadFailure.storage => '检查存储空间',
    null => null,
  };

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final muted = text.bodyMedium?.copyWith(
      color: colors.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final state = item.state;
    final complete = state == AnimeDownloadState.completed;
    final (status, action, icon) = switch (state) {
      AnimeDownloadState.queued => ('排队中', '暂停下载', CampusIcons.pause),
      AnimeDownloadState.running => ('下载中', '暂停下载', CampusIcons.pause),
      AnimeDownloadState.paused => (localOnly ? '等待联网' : '已暂停', '继续下载', CampusIcons.download),
      AnimeDownloadState.failed => ('下载失败', '重试下载', CampusIcons.sync),
      AnimeDownloadState.completed => ('可播放', '离线播放', CampusIcons.resume),
    };
    final bytesKnown = (item.totalBytes ?? 0) > 0;
    final segmentsKnown = !bytesKnown && (item.totalSegments ?? 0) > 0;
    final total = bytesKnown ? item.totalBytes : item.totalSegments;
    final completed = bytesKnown ? item.receivedBytes : item.completedSegments;
    final progress = total == null || total <= 0 ? null : (completed / total).clamp(0.0, 1.0);
    final selectSource = item.needsSource && item.sourceDigest == null && _resumable(item);
    final info = [
      status,
      if (state == AnimeDownloadState.failed && _failure != null) _failure!,
      if (selectSource) '需重新选择原线路和分集',
      if (item.receivedBytes > 0 || state == AnimeDownloadState.running && progress == null)
        animeBytes(item.receivedBytes),
      if (segmentsKnown && !complete) '${item.completedSegments}/$total 片',
      if (total != null && total > 0 && !complete) '${(completed * 100 ~/ total).clamp(0, 100)}%',
    ];
    final glyph = CampusIcon(selectSource ? CampusIcons.search : icon, size: 20);
    return CampusCardRow(
      first: false,
      last: last,
      child: Material(
        color: campusSurfaceFill(context, selected: selected == true),
        child: InkWell(
          // 保持菜单锚点挂载，以便导出选项跨帧返回后仍从原按钮弹出。
          onTap: selected != null
              ? onToggle
              : complete
              ? onPressed
              : null,
          onLongPress: selected == null ? onToggle : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Divider(height: 1, indent: CampusGap.medium, endIndent: CampusGap.medium, color: colors.outlineSubtle),
              Padding(
                padding: const EdgeInsets.all(CampusGap.medium),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: CampusGap.tight,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: CampusGap.tight,
                            children: [
                              Text(item.episodeTitle, style: text.bodyLarge),
                              if (item.sourceName.isNotEmpty || item.roadName.isNotEmpty)
                                DotSeparatedText(
                                  [item.sourceName, item.roadName].where((s) => s.isNotEmpty).join(' · '),
                                  style: muted,
                                ),
                            ],
                          ),
                        ),
                        if (selected != null)
                          Checkbox(
                            semanticLabel: '选择${item.episodeTitle}',
                            value: selected,
                            onChanged: (_) => onToggle(),
                          )
                        else ...[
                          IconButton.filledTonal(
                            tooltip: selectSource ? '重新选源' : action,
                            onPressed: onPressed,
                            icon: busy && !menuBusy ? CampusProgressRing(size: 28, child: glyph) : glyph,
                          ),
                          Builder(
                            builder: (anchor) => IconButton(
                              tooltip: '分集操作',
                              icon: menuBusy && retrying == null
                                  ? const CampusLoader(size: 22)
                                  : const CampusIcon(CampusIcons.manage),
                              onPressed: onMenu == null ? null : () => onMenu!(anchor),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (state == AnimeDownloadState.running || progress != null && !complete)
                      LinearProgressIndicator(
                        semanticsLabel: '本集下载进度',
                        value: progress,
                        borderRadius: BorderRadius.circular(CampusGap.small),
                        color: colors.accent,
                        trackGap: 0,
                        stopIndicatorRadius: 0,
                      ),
                    DotSeparatedText(
                      info.join(' · '),
                      style: state == AnimeDownloadState.failed ? muted?.copyWith(color: colors.danger) : muted,
                    ),
                    if (item.failure == AnimeDownloadFailure.quota && selected == null)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: onSettings,
                          icon: const CampusIcon(CampusIcons.settings),
                          label: const Text('调整上限'),
                        ),
                      ),
                    if (complete)
                      for (final entry in item.sidecarStatus.entries)
                        if (entry.value != AnimeSidecarStatus.completed) _sidecar(context, entry.key, entry.value),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sidecar(BuildContext context, AnimeSidecarKind kind, AnimeSidecarStatus state) {
    final label = kind == AnimeSidecarKind.danmaku ? '弹幕' : '字幕';
    final failed = state == AnimeSidecarStatus.failed;
    final palette = CampusPalette.of(context);
    return Wrap(
      spacing: CampusGap.small,
      runSpacing: CampusGap.tight,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          failed ? '$label失败' : '$label下载中',
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: failed ? palette.attentionText : palette.onSurfaceVariant),
        ),
        if (failed && selected == null)
          TextButton.icon(
            onPressed: onRetry == null ? null : () => onRetry!(kind),
            icon: retrying == kind ? const CampusLoader(size: 18) : const CampusIcon(CampusIcons.sync, size: 18),
            label: const Text('重试'),
          ),
      ],
    );
  }
}
