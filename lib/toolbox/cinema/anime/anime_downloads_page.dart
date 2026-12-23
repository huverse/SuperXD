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

String _size(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final (shift, unit) = bytes >= 1 << 30 ? (30, 'GiB') : bytes >= 1 << 20 ? (20, 'MiB') : (10, 'KiB');
  final number = (bytes / (1 << shift)).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
  return '$number $unit';
}

class _Quota extends StatelessWidget {
  const _Quota({required this.service, required this.used});

  final AnimeService service;
  final int? used;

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
                    DotSeparatedText(
                      '已用 ${_size(bytes)} · ${bytes >= quota ? '配额已满' : '剩余 ${_size(quota - bytes)}'}',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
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

enum _Menu { priority, export, delete }

class _QueueState extends State<_Queue> {
  final _tasks = <String, AnimeDownloadItem>{};
  final _busy = <String, _Menu?>{};
  final _deleting = <String>{};
  StreamSubscription<void>? _subscription;
  int? _used;
  bool _failed = false;
  bool _opening = false;

  AnimeDownloadsPort get _port => widget.port!;

  @override
  void initState() {
    super.initState();
    if (widget.port != null) _listen();
  }

  void _listen() {
    try {
      _failed = false;
      _subscription = _port.downloadChanges.listen(
        (_) => _refresh(),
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
    unawaited(_subscription?.cancel().catchError(_log));
    super.dispose();
  }

  void _log(Object error, StackTrace stack) {
    campusLog('[Anime] action=downloads errorType=${error.runtimeType}\n$stack');
  }

  void _readFailed(Object error, StackTrace stack) {
    _log(error, stack);
    if (!mounted) return;
    unawaited(_subscription?.cancel().catchError(_log));
    setState(() => _failed = true);
  }

  void _refresh() {
    if (!mounted || _failed) return;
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
              await showAnimeSourceSheet(context, service: widget.service, subject: item.subject);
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
        if (index == 0) return _Quota(service: widget.service, used: _used);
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
    final total = item.totalBytes;
    final progress = total == null || total <= 0 ? null : (item.receivedBytes / total).clamp(0.0, 1.0);
    final selectSource = item.needsSource && (state == AnimeDownloadState.paused || state == AnimeDownloadState.failed);
    final info = [
      status,
      if (state == AnimeDownloadState.failed && _failure != null) _failure!,
      if (selectSource) '需重新选择原线路和分集',
      if (item.receivedBytes > 0 && !complete) _size(item.receivedBytes),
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
