import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

Future<bool> confirmMangaRemoveDownload(BuildContext context, {required bool published}) => showCampusConfirm(
  context,
  title: published ? '删除离线章节？' : '取消下载？',
  message: published ? '删除本章离线副本（包括外部目录中的下载），保留阅读记录。' : '已下载的临时页会一并删除。',
  action: published ? '删除' : '取消下载',
  destructive: true,
);

/// 详情与书架共用，按选择顺序、书内话号填满本轮可用队列。
Future<bool> downloadUnreadManga(BuildContext context, MangaWorkspacePort workspace, Iterable<int> mangaIds) async {
  try {
    final (:ids, :limited) = await workspace.unreadDownloads(mangaIds.toSet());
    if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return false;
    if (ids.isEmpty) {
      showCampusToast(context, limited ? '队列已满，请先清空已结束的下载' : '没有待下载的未读章节');
      return false;
    }
    final ok = await showCampusConfirm(
      context,
      title: '下载未读章节？',
      message: limited ? '队列空间有限，本次仅下载 ${ids.length} 章。' : '按话号顺序下载 ${ids.length} 章。',
      action: '下载',
    );
    if (!context.mounted || !ok) return false;
    await workspace.enqueueDownloads(ids);
    if (context.mounted) showCampusToast(context, '已加入下载队列');
    return true;
  } catch (error, stack) {
    if (context.mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '加入下载队列失败'));
    return false;
  }
}

typedef _Progress = (MangaDownloadStatus, int, int);

/// 每个列表只有一个订阅。只给视口中的按钮分配通知器，页进度变化不重建列表。
class MangaChapterDownloads extends StatefulWidget {
  const MangaChapterDownloads({super.key, required this.service, required this.child, this.mangaId, this.onOfflineChanged});

  final MangaService service;
  final Widget child;
  final int? mangaId;
  final VoidCallback? onOfflineChanged;

  @override
  State<MangaChapterDownloads> createState() => _DownloadsState();
}

class _DownloadsState extends State<MangaChapterDownloads> {
  StreamSubscription<List<MangaDownloadTask>>? _subscription;
  final _buttons = <_DownloadButtonState>{};
  final _tasks = <int, _Progress>{};
  Set<int> _published = const {};

  void _watch() {
    _subscription ??= widget.service.watchDownloads().listen(_receive, onError: _error);
  }

  void attach(_DownloadButtonState button) {
    _buttons.add(button);
    button.progress.value = _tasks[button.widget.chapterId];
    _watch();
  }

  void _error(Object error, StackTrace stack) {
    campusLog('[Manga] action=watchDownloads errorType=${error.runtimeType}\n$stack');
    if (mounted && ModalRoute.isCurrentOf(context) == true) showCampusToast(context, '下载状态更新失败');
  }

  void _receive(List<MangaDownloadTask> tasks) {
    if (!mounted) return;
    final published = <int>{};
    _tasks.clear();
    for (final task in tasks) {
      if (task.status == MangaDownloadStatus.cancelled) continue;
      if (task.mangaId == widget.mangaId && task.status == MangaDownloadStatus.published) published.add(task.chapterId);
      _tasks[task.chapterId] = (task.status, task.completedPages, task.totalPages);
    }
    for (final button in _buttons) {
      button.progress.value = _tasks[button.widget.chapterId];
    }
    if (!setEquals(published, _published)) {
      _published = published;
      widget.onOfflineChanged?.call();
    }
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel().catchError(_error));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 详情的当前筛选可能隐藏正在下载的章节，仍需在发布时更新续读。
    if (widget.mangaId != null) _watch();
    return widget.child;
  }
}

class MangaChapterDownloadButton extends StatefulWidget {
  const MangaChapterDownloadButton({super.key, required this.chapterId, required this.offline, this.enabled = true});

  final int chapterId;
  final bool offline;
  final bool enabled;

  @override
  State<MangaChapterDownloadButton> createState() => _DownloadButtonState();
}

class _DownloadButtonState extends State<MangaChapterDownloadButton> {
  final progress = ValueNotifier<_Progress?>(null);
  late final _DownloadsState _owner;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _owner = context.findAncestorStateOfType<_DownloadsState>()!..attach(this);
  }

  @override
  void didUpdateWidget(MangaChapterDownloadButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chapterId != widget.chapterId) _owner.attach(this);
  }

  @override
  void dispose() {
    _owner._buttons.remove(this);
    progress.dispose();
    super.dispose();
  }

  Future<void> _act(MangaDownloadStatus? status) async {
    if (_busy) return;
    final service = _owner.widget.service;
    final workspace = service.workspace;
    final id = widget.chapterId;
    final delete = status == MangaDownloadStatus.published;
    if (delete) {
      final remove = await showCampusMenu<bool>(
        context,
        items: const [
          CampusMenuItem(value: true, label: '删除离线', icon: CampusIcons.delete, destructive: true),
        ],
      );
      if (!mounted || remove != true) return;
    }
    if (delete || status == MangaDownloadStatus.queued || status == MangaDownloadStatus.resolving) {
      final confirmed = await confirmMangaRemoveDownload(context, published: delete);
      if (!mounted || !confirmed || widget.chapterId != id) return;
    }
    setState(() => _busy = true);
    try {
      switch (status) {
        case null || MangaDownloadStatus.cancelled:
          await workspace.enqueueDownloads([id]);
          if (mounted) showCampusToast(context, '已加入下载队列');
        case MangaDownloadStatus.queued || MangaDownloadStatus.resolving:
          await workspace.cancelDownload(id);
        case MangaDownloadStatus.downloading:
          await workspace.pauseDownload(id);
        case MangaDownloadStatus.paused:
          await workspace.resumeDownload(id);
        case MangaDownloadStatus.failed || MangaDownloadStatus.authRequired:
          await workspace.retryDownload(id);
        case MangaDownloadStatus.published:
          final tracked = _owner._published.contains(id);
          await workspace.deleteOfflineChapter(id);
          // 清空终态后，离线章已没有下载任务可通知。
          if (_owner.mounted && !tracked) _owner.widget.onOfflineChanged?.call();
          service.refresh();
          if (mounted) showCampusToast(context, '已删除离线副本');
        case MangaDownloadStatus.verifying || MangaDownloadStatus.archiving:
          break;
      }
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '下载操作失败'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<_Progress?>(
    valueListenable: progress,
    builder: (context, task, _) {
      final palette = CampusPalette.of(context);
      final status = task?.$1 ?? (widget.offline ? MangaDownloadStatus.published : null);
      final (label, icon) = switch (status) {
        null || MangaDownloadStatus.cancelled => ('下载', const CampusIcon(CampusIcons.download, size: 20)),
        MangaDownloadStatus.queued || MangaDownloadStatus.resolving =>
          ('取消下载', const CampusIcon(CampusIcons.timer, size: 20)),
        MangaDownloadStatus.downloading => (
          '暂停下载',
          MangaProgressRing(
            progress: task != null && task.$3 > 0 ? (task.$2 / task.$3).clamp(0, 1) : 0,
            child: const CampusIcon(CampusIcons.pause, size: 20),
          ),
        ),
        MangaDownloadStatus.paused => ('继续下载', const CampusIcon(CampusIcons.resume, size: 20)),
        MangaDownloadStatus.verifying || MangaDownloadStatus.archiving =>
          (status == MangaDownloadStatus.verifying ? '校验中' : '打包中', const CampusLoader(size: 20)),
        MangaDownloadStatus.failed || MangaDownloadStatus.authRequired =>
          ('重试下载', CampusIcon(CampusIcons.sync, size: 20, color: palette.danger)),
        MangaDownloadStatus.published => ('已离线', CampusIcon(CampusIcons.success, size: 20, color: palette.onSurfaceVariant)),
      };
      final blocked = !widget.enabled || _busy || status == MangaDownloadStatus.verifying || status == MangaDownloadStatus.archiving;
      return SizedBox.square(
        dimension: kMinInteractiveDimension,
        child: IconButton(
          tooltip: label,
          onPressed: blocked ? null : () => _act(status),
          icon: _busy ? const CampusLoader(size: 20) : icon,
        ),
      );
    },
  );
}
