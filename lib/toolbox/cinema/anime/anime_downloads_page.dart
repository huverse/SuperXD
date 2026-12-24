import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_export.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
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
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';

class AnimeDownloadsPage extends StatelessWidget {
  const AnimeDownloadsPage({super.key, required this.service});

  final AnimeService service;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '返回',
          icon: const CampusIcon(CampusIcons.back),
          onPressed: () => Navigator.maybePop(context),
        ),
        title: const Text('离线下载'),
      ),
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: CampusScrollFade(
              child: _Queue(
                key: ObjectKey(service),
                service: service,
                port: service.ports.downloads,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Quota extends StatelessWidget {
  const _Quota({required this.service, required this.used, required this.busy, this.onMenu});

  final AnimeService service;
  final int? used;
  final bool busy;
  final ValueChanged<BuildContext>? onMenu;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: service,
    child: AnimeQuotaControl(service: service),
    builder: (context, control) {
      final palette = CampusPalette.of(context);
      final quota = service.settings.offlineQuotaBytes;
      return CampusSurface(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            control!,
            if (used case final bytes?)
              Padding(
                padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: CampusGap.small,
                  children: [
                    LinearProgressIndicator(
                      semanticsLabel: '离线空间用量',
                      value: (bytes / quota).clamp(0.0, 1.0),
                      borderRadius: BorderRadius.circular(CampusGap.small),
                      minHeight: CampusGap.small,
                      color: bytes >= quota ? palette.attentionText : null,
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: DotSeparatedText(
                            '已用 ${animeStorageSize(bytes)} · ${bytes >= quota ? '配额已满' : '剩余 ${animeStorageSize(quota - bytes)}'}',
                            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
                          ),
                        ),
                        Builder(
                          builder: (anchor) => IconButton(
                            tooltip: '队列操作',
                            icon: busy ? const CampusLoader(size: 22) : const CampusIcon(CampusIcons.manage),
                            onPressed: onMenu == null ? null : () => onMenu!(anchor),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      );
    },
  );
}

class _Queue extends StatefulWidget {
  const _Queue({super.key, required this.service, required this.port});

  final AnimeService service;
  final AnimeDownloadsPort? port;

  @override
  State<_Queue> createState() => _QueueState();
}

enum _Menu { priority, export, retryDanmaku, retrySubtitle, delete }

enum _Batch { pause, resume, completed, restore, failed, inspect }

class _QueueState extends State<_Queue> with WidgetsBindingObserver {
  final _tasks = <String, AnimeDownloadItem>{};
  final _busy = <String, _Menu?>{};
  final _deleting = <String>{};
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
    if (state != AppLifecycleState.resumed) _cancelRecovery();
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
    setState(() => _failed = true);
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
        _used = used;
      });
    } catch (error, stack) {
      _readFailed(error, stack);
    }
  }

  Future<void> _batchMenu(BuildContext anchor) async {
    final states = _tasks.values.map((item) => item.state).toSet();
    final action = await showCampusMenu<_Batch>(
      anchor,
      items: [
        if (states.contains(AnimeDownloadState.running) || states.contains(AnimeDownloadState.queued))
          const CampusMenuItem(value: _Batch.pause, label: '全部暂停', icon: CampusIcons.pause),
        if (states.contains(AnimeDownloadState.paused))
          const CampusMenuItem(value: _Batch.resume, label: '全部继续', icon: CampusIcons.resume),
        if (_tasks.values.any((item) =>
            item.state == AnimeDownloadState.completed &&
            item.sidecarStatus.values.every((status) => status == AnimeSidecarStatus.completed)))
          const CampusMenuItem(value: _Batch.completed, label: '清除已完成记录', icon: CampusIcons.delete, destructive: true),
        if (states.contains(AnimeDownloadState.failed))
          const CampusMenuItem(value: _Batch.failed, label: '清除失败任务', icon: CampusIcons.delete, destructive: true),
        const CampusMenuItem(value: _Batch.restore, label: '恢复离线记录', icon: CampusIcons.sync),
        const CampusMenuItem(value: _Batch.inspect, label: '检查损坏文件', icon: CampusIcons.search),
      ],
    );
    if (action == null || !mounted || _batch != null || _failed || _busy.isNotEmpty || _deleting.isNotEmpty) return;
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
          if (mounted && !cancel.isCompleted &&
              _port.downloadTasks.any((item) => item.state == AnimeDownloadState.paused && item.needsSource)) {
            showCampusToast(context, '部分任务需重新选源');
          }
        case _Batch.completed:
        case _Batch.failed:
          final completed = action == _Batch.completed;
          final confirm = await showCampusConfirm(
            context,
            title: completed ? '清除已完成记录？' : '清除失败任务？',
            message: completed ? '保留离线文件，可在队列菜单恢复记录。' : '将删除失败任务和对应的暂存文件。',
            action: '清除',
            destructive: true,
          );
          if (!confirm || !mounted || _failed) return;
          await (completed ? _port.clearCompleted() : _port.clearFailed());
        case _Batch.restore:
          final count = _tasks.length;
          await _port.restoreCompleted();
          if (mounted && _port.downloadTasks.length == count) showCampusToast(context, '没有可恢复的空位或记录');
        case _Batch.inspect:
          await _inspect();
      }
    } catch (error, stack) {
      _log(error, stack);
      if (mounted) showCampusToast(context, '队列操作未完成，请重试');
    } finally {
      _batch = null;
      _refresh();
    }
  }

  Future<void> _inspect() async {
    final artifacts = await _port.listCorruptArtifacts();
    if (!mounted || _failed || ModalRoute.isCurrentOf(context) == false) return;
    if (artifacts.isEmpty) {
      showCampusToast(context, '未发现损坏文件');
      return;
    }
    final size = artifacts.fold<int>(0, (sum, artifact) => sum + artifact.bytes);
    final confirm = await showCampusConfirm(
      context,
      title: '清理损坏文件？',
      message: '发现 ${artifacts.length} 份损坏的离线文件，占用 ${animeStorageSize(size)}。将删除仍损坏的文件。',
      action: '清理',
      destructive: true,
    );
    if (!confirm || !mounted || _failed) return;
    final removed = await _port.cleanCorruptArtifacts(taskKeys: {for (final item in artifacts) item.taskKey});
    if (mounted) showCampusToast(context, '已清理 $removed 份损坏文件');
  }

  Future<void> _deleteGroup(BuildContext anchor, AnimeSubject subject) async {
    final id = subject.subjectId;
    final delete = await showCampusMenu<bool>(
      anchor,
      items: const [
        CampusMenuItem(value: true, label: '删除整部', icon: CampusIcons.delete, destructive: true),
      ],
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
        if (item.state == AnimeDownloadState.completed &&
            !item.sidecarStatus.containsValue(AnimeSidecarStatus.pending))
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
    final saved = await exporter.exportEpisode(key, selected, current: current);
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
        if (!mounted || cancel.isCompleted || _tasks[item.taskKey]?.state != item.state ||
            ModalRoute.isCurrentOf(context) == false) {
          return;
        }
        final confirm = await showCampusConfirm(
          context,
          title: '需要重新选源',
          message: '未能恢复原线路。要手动选择来源和分集吗？',
          action: '重新选源',
        );
        if (!confirm || cancel.isCompleted || _tasks[item.taskKey]?.state != item.state) return;
      } finally {
        _finishRecovery(cancel);
      }
    }
    if (mounted) await showAnimeSourceSheet(context, service: widget.service, subject: item.subject);
  }

  Future<void> _run(AnimeDownloadItem item, {_Menu? menu, BuildContext? anchor}) async {
    final key = item.taskKey;
    if (_failed || _busy.containsKey(key) || _deleting.contains(item.subject.subjectId) || !_tasks.containsKey(key)) return;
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

  Widget _heading(AnimeSubject subject, int count) {
    final id = subject.subjectId;
    return Padding(
      padding: const EdgeInsets.only(top: CampusGap.medium, left: CampusGap.small),
      child: Row(
        spacing: CampusGap.small,
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                subject.displayTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          Text('$count 集', style: Theme.of(context).textTheme.bodyMedium),
          Builder(
            builder: (anchor) => IconButton(
              tooltip: '番剧操作',
              onPressed: _locked(id) ? null : () => _deleteGroup(anchor, subject),
              icon: _deleting.contains(id) ? const CampusLoader(size: 22) : const CampusIcon(CampusIcons.manage),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return CampusLoadError(message: '读取下载任务失败', onRetry: _listen);
    if (widget.port != null && _used == null) return const CampusLoading(label: '正在核对离线文件');
    final groups = <String, List<AnimeDownloadItem>>{};
    for (final item in _tasks.values) {
      (groups[item.subject.subjectId] ??= []).add(item);
    }
    // 合并到一个惰性列表，避免为每部番剧一次构造一个分组及其首行。
    final rows = [
      for (final group in groups.values)
        for (final (index, item) in group.indexed) (item, index == 0 ? group.length : 0),
    ];
    return ListView.builder(
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      itemCount: rows.isEmpty ? 2 : rows.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return _Quota(
            service: widget.service,
            used: _used,
            busy: _batch != null,
            onMenu: _batch == null && _busy.isEmpty && _deleting.isEmpty ? _batchMenu : null,
          );
        }
        if (rows.isEmpty) {
          final palette = CampusPalette.of(context);
          return Padding(
            padding: const EdgeInsets.only(top: CampusGap.section),
            child: Column(
              spacing: CampusGap.medium,
              children: [
                CampusIcon(CampusIcons.download, color: palette.onSurfaceVariant, size: 36),
                Text(widget.port == null ? '当前工作区不支持离线下载' : '还没有离线任务'),
              ],
            ),
          );
        }
        final (item, count) = rows[index - 1];
        final subject = item.subject;
        final busy = _busy.containsKey(item.taskKey);
        final disabled = busy || _deleting.contains(subject.subjectId);
        final canOpen = !_opening || item.state != AnimeDownloadState.completed;
        return Column(
          key: ValueKey(item.taskKey),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (count > 0) _heading(subject, count),
            _Episode(
              item: item,
              busy: busy,
              menuBusy: _busy[item.taskKey] != null,
              onPressed: disabled || !canOpen ? null : () => _run(item),
              onMenu: disabled ? null : (anchor) => _menu(anchor, item),
            ),
          ],
        );
      },
    );
  }
}

class _Episode extends StatelessWidget {
  const _Episode({required this.item, required this.busy, required this.menuBusy, this.onPressed, this.onMenu});

  final AnimeDownloadItem item;
  final bool busy;
  final bool menuBusy;
  final VoidCallback? onPressed;
  final ValueChanged<BuildContext>? onMenu;

  String? get _failure => switch (item.failure) {
    AnimeDownloadFailure.restricted => '未获下载授权',
    AnimeDownloadFailure.quota => '离线配额已满',
    AnimeDownloadFailure.network => '网络异常',
    AnimeDownloadFailure.timeout => '请求超时',
    AnimeDownloadFailure.http => '来源响应异常',
    AnimeDownloadFailure.invalidMedia => '媒体格式异常',
    AnimeDownloadFailure.storage => '存储异常',
    null => null,
  };

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final state = item.state;
    final complete = state == AnimeDownloadState.completed;
    final (status, action, icon) = switch (state) {
      AnimeDownloadState.queued => ('排队中', '暂停下载', CampusIcons.pause),
      AnimeDownloadState.running => ('下载中', '暂停下载', CampusIcons.pause),
      AnimeDownloadState.paused => ('已暂停', '继续下载', CampusIcons.download),
      AnimeDownloadState.failed => ('下载失败', '重试下载', CampusIcons.sync),
      AnimeDownloadState.completed => ('已完成', '离线播放', CampusIcons.resume),
    };
    final segments = item.totalSegments;
    final total = segments ?? item.totalBytes;
    final completed = segments == null ? item.receivedBytes : item.completedSegments;
    final progress = total == null || total <= 0 ? null : (completed / total).clamp(0.0, 1.0);
    final selectSource = item.needsSource && item.sourceDigest == null &&
        (state == AnimeDownloadState.paused || state == AnimeDownloadState.failed);
    final info = [
      status,
      if (state == AnimeDownloadState.failed && _failure != null) _failure!,
      if (selectSource) '需重新选择原线路和分集',
      if (complete)
        for (final entry in item.sidecarStatus.entries)
          switch (entry.value) {
            AnimeSidecarStatus.pending => entry.key == AnimeSidecarKind.danmaku ? '弹幕下载中' : '字幕下载中',
            AnimeSidecarStatus.failed => entry.key == AnimeSidecarKind.danmaku ? '弹幕失败' : '字幕失败',
            AnimeSidecarStatus.completed => entry.key == AnimeSidecarKind.danmaku ? '已有弹幕' : '已有字幕',
          },
      if (item.receivedBytes > 0 && !complete) animeStorageSize(item.receivedBytes),
      if (segments != null && !complete) '${item.completedSegments}/$segments 片',
      if (progress != null && !complete) '${(progress * 100).floor()}%',
    ];
    final glyph = CampusIcon(selectSource ? CampusIcons.search : icon, size: 20);
    return CampusSurface(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.small),
      margin: const EdgeInsets.only(bottom: CampusGap.small),
      // 异步读取导出选项时，保留已完成行的 InkWell 和菜单锚点。忙碌时 onPressed 为空。
      onTap: complete ? () => onPressed?.call() : null,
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
                    Text(item.episodeTitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.bodyLarge),
                    if (item.sourceName.isNotEmpty || item.roadName.isNotEmpty)
                      Text(
                        [item.sourceName, item.roadName].where((s) => s.isNotEmpty).join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                      ),
                  ],
                ),
              ),
              IconButton.filledTonal(
                tooltip: selectSource ? '重新选源' : action,
                onPressed: onPressed,
                icon: busy && !menuBusy ? CampusProgressRing(size: 28, child: glyph) : glyph,
              ),
              Builder(
                builder: (anchor) => IconButton(
                  tooltip: '分集操作',
                  icon: menuBusy ? const CampusLoader(size: 22) : const CampusIcon(CampusIcons.manage),
                  onPressed: onMenu == null ? null : () => onMenu!(anchor),
                ),
              ),
            ],
          ),
          if (state == AnimeDownloadState.running || progress != null && !complete)
            LinearProgressIndicator(
              semanticsLabel: '本集下载进度',
              value: progress,
              borderRadius: BorderRadius.circular(CampusGap.small),
            ),
          DotSeparatedText(
            info.join(' · '),
            style: text.bodyMedium?.copyWith(
              color: state == AnimeDownloadState.failed ? colors.attentionText : colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
