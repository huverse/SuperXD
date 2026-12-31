import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode, setEquals;
import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_server_editor.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

/// 调用方另核对所属栏目、服务实例和书目。弹层操作传弹层自己的路由。
bool mangaCanAct(BuildContext context, MangaService service, int revision, {int? lockRevision}) {
  final binding = WidgetsBinding.instance;
  final state = binding.lifecycleState;
  // 无宿主的组件测试可能从未收到生命周期事件。正式包只接受明确的前台状态。
  final foreground = state == AppLifecycleState.resumed || (kDebugMode && state == null && binding.framesEnabled);
  return foreground && context.mounted && !service.applyingPrivacy && service.restoreRevision == revision &&
      (lockRevision == null || service.lockRevision == lockRevision) &&
      (!service.mangaPinEnabled || service.mangaUnlocked) && ModalRoute.isCurrentOf(context) == true;
}

Future<bool> confirmMangaRemoveDownload(BuildContext context, {required bool published}) => showCampusConfirm(
  context,
  title: published ? '删除离线章节？' : '取消下载？',
  message: published ? '删除本章离线副本（包括外部目录中的下载），保留阅读记录。' : '已下载的临时页会一并删除。',
  action: published ? '删除' : '取消下载',
  destructive: true,
);

Future<bool> confirmMangaDeleteOfflineBook(BuildContext context, {String? title, int? chapters}) {
  final book = title == null ? '这本漫画' : '《$title》';
  final count = chapters == null ? '' : '当前 $chapters 章，';
  return showCampusConfirm(
    context,
    title: '删除全书离线？',
    // 长文案：确认删除整书时说明外部下载和阅读记录的处理范围。
    message: '删除$book的所有离线副本（$count包括外部目录中的下载），保留阅读记录。',
    action: '删除',
    destructive: true,
  );
}

/// 只有队列锁内的回执能归因于这次提交。旧工作区成功时不推断新增数量。
Future<void> enqueueMangaDownloads(
  MangaRemoteWorkspacePort workspace,
  Iterable<int> ids, {
  required void Function(Set<int>) onAdded,
}) => workspace is MangaDownloadReceiptPort
    ? workspace.enqueueDownloads(ids, onAdded: onAdded)
    : workspace.enqueueDownloads(ids);

/// 单章、选中章节与下载未读共用同一份入队回执，调度失败不重发。
Future<String> enqueueMangaDownloadsNotice(MangaRemoteWorkspacePort workspace, Iterable<int> ids) async {
  Set<int>? added;
  try {
    await enqueueMangaDownloads(workspace, ids, onAdded: (value) => added = value);
  } catch (error, stack) {
    // 调度发生在落库之后。即使抛错，也不能把已提交的章节当成未提交重试。
    final receipt = added;
    if (receipt == null) rethrow;
    campusLog('[Manga] action=scheduleDownloads errorType=${error.runtimeType}\n$stack');
    return receipt.isEmpty ? '没有新增下载任务' : '新增 ${receipt.length} 章，调度异常请查看下载队列';
  }
  final receipt = added;
  if (receipt == null) return '已提交，新增数量请查看下载队列';
  if (receipt.isEmpty) return '没有新增下载任务';
  return receipt.length == 1 ? '已加入下载队列' : '已将 ${receipt.length} 章加入下载队列';
}

const mangaUnreadDownloadLimits = [5, 10, 25];

/// 详情的「接下来」取工作区未读候选的前几话，与续读锚点和当前章节筛选无关。
/// 不限数量时按选书顺序、书内话号填满本轮可用队列，提交前仍须确认。
Future<bool> downloadUnreadManga(
  BuildContext context,
  MangaService service,
  Iterable<int> mangaIds, {
  required bool Function() isCurrent,
  int? limit,
}) async {
  if (limit != null && !mangaUnreadDownloadLimits.contains(limit)) {
    throw ArgumentError.value(limit, 'limit');
  }
  final revision = service.restoreRevision;
  final lockRevision = service.lockRevision;
  bool canAct() => isCurrent() && mangaCanAct(context, service, revision, lockRevision: lockRevision);
  if (!canAct()) return false;
  try {
    final workspace = service.workspace;
    final (:ids, :limited) = await workspace.unreadDownloads(mangaIds.toSet());
    if (!context.mounted || !canAct()) return false;
    if (ids.isEmpty) {
      showCampusToast(context, limited ? '队列已满，请先清空已结束的下载' : '没有待下载的未读章节');
      return false;
    }
    if (limit == null) {
      final ok = await showCampusConfirm(
        context,
        title: '下载未读章节？',
        message: limited ? '队列空间有限，本次仅下载 ${ids.length} 章。' : '按话号顺序下载 ${ids.length} 章。',
        action: '下载',
      );
      if (!ok || !canAct()) return false;
    }
    final notice = await enqueueMangaDownloadsNotice(workspace, limit == null ? ids : ids.take(limit));
    if (context.mounted && canAct()) showCampusToast(context, notice);
    return true;
  } catch (error, stack) {
    if (context.mounted && canAct()) {
      showMangaError(context, error, stack, message: mangaRemoteError(error, '加入下载队列失败'));
    } else {
      campusLog('[Manga] action=downloadUnread errorType=${error.runtimeType}\n$stack');
    }
    return false;
  }
}

enum _AuthAction { authenticate, retry }

/// 详情、更新和队列共用。调用方用 [current] 复核所属服务、列表与任务身份，确认后才可重试。
Future<bool> confirmMangaDownloadRetry(
  BuildContext context, {
  required MangaService service,
  required MangaService Function() serviceOf,
  required ToolboxRuntime? runtime,
  required MangaDownloadTask task,
  required bool Function() current,
  required VoidCallback onUnlocked,
  required ValueChanged<bool> onBusy,
}) async {
  final restore = service.restoreRevision;
  final revision = service.extensionRevision;
  var lock = service.lockRevision;
  bool valid() => context.mounted && identical(service, serviceOf()) && revision == service.extensionRevision &&
      mangaCanAct(context, service, restore, lockRevision: lock) && current();
  if (!task.needsAttention || !valid()) return false;
  Future<bool> confirm(String title, String message, String action) async {
    final ok = await showCampusConfirm(context, title: title, message: message, action: action);
    return ok && valid();
  }

  final reason = task.failureReason ?? MangaDownloadFailureReason.other;
  final verify = reason == MangaDownloadFailureReason.challengeRequired;
  if (!verify && reason != MangaDownloadFailureReason.unauthorized) {
    // 限流提示包含队列保存的冷却截止时间。其它原因只用领域枚举的固定文案。
    final message = reason == MangaDownloadFailureReason.rateLimited ? task.error : null;
    final title = reason == MangaDownloadFailureReason.other ? '重试前请先核对外部目录' : '下载失败';
    return confirm(title, message ?? reason.message, '重试下载');
  }
  final workspace = service.workspace;
  final instance = task.instanceId;
  if (runtime == null || verify && service.challengeBridge == null) {
    if (verify) service.setNeedsVerification(instance, true);
    return confirm(reason.message, verify ? '请先到「浏览」完成图源验证。' : '请先到「浏览」更新图源登录信息。', '已处理，重试');
  }
  final sources = await showCampusWaiting(context, label: '核对图源', operation: workspace.allSources);
  if (!context.mounted || !valid()) return false;
  final source = sources.where((s) => s.instanceId == instance && s.enabled && !s.sourceId.isLocal).firstOrNull;
  if (source == null) {
    showCampusToast(context, '图源不可用，请检查图源配置或迁移漫画');
    return false;
  }
  if (verify) service.setNeedsVerification(instance, true);
  final edit = !verify && source.kind == MangaRuntimeKind.https;
  if (!verify && !edit) {
    return confirm('图源需要重新登录', '请先在「浏览」的扩展中更新「${source.name}」的登录信息。', '已处理，重试');
  }
  // 保存认证会刷新列表，不能从旧行接着提交。重新打开入口后可直接重试当前实例的任务。
  final action = await showCampusSheet<_AuthAction>(
    context: context,
    builder: (sheet) => MangaSheet(
      title: verify ? '图源要求验证' : '图源需要重新登录',
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(CampusGap.large),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.small,
          children: [
            Text(edit ? '请更新「${source.name}」的认证信息。' : '打开「${source.name}」的目录进行验证。'),
            mangaAction(
              edit ? '更新认证' : '进行验证',
              edit ? CampusIcons.login : CampusIcons.shieldAlert,
              () => Navigator.pop(sheet, _AuthAction.authenticate),
            ),
            mangaAction('已处理，重试', CampusIcons.sync, () => Navigator.pop(sheet, _AuthAction.retry)),
          ],
        ),
      ),
    ),
  );
  if (action == null || !context.mounted || !valid()) return false;
  if (action == _AuthAction.retry) return true;
  if (edit) {
    final config = await showCampusWaiting(
      context, label: '读取图源配置', operation: () => workspace.editRemoteServer(instance),
    );
    if (!context.mounted || !valid()) return false;
    if (config == null || config.instanceId != instance) {
      showCampusToast(context, '图源配置不可用');
      return false;
    }
    final saved = await pushMangaPrivate<bool>(
      context, runtime.displayOrientation, MangaServerEditor(service: service, runtime: runtime, existing: config),
    );
    if (saved != true) return false;
  } else {
    // 任务不持久化验证地址。由用户前台打开对应实例的目录获取最新验证请求。
    onBusy(true);
    try {
      await mangaManualRead(
        context,
        MangaInteraction(serviceOf, instance, source: source, matches: valid),
        runtime.displayOrientation,
        () async {
          if (!valid()) throw const MangaException(MangaErrorCode.cancelled, '操作已取消');
          await workspace.browseSource(instance);
        },
        onUnlocked: () {
          // 仅原验证结果可以重新授权，后续下载仍须另行确认。
          lock = service.lockRevision;
          onUnlocked();
        },
      );
    } finally {
      if (context.mounted) onBusy(false);
    }
    if (!valid()) return false;
    service.setNeedsVerification(instance, false);
  }
  if (!valid()) return false;
  return confirm('重试下载？', '重新下载本章。', '重试下载');
}

/// 每个列表只有一个订阅。只给视口中的按钮分配通知器，页进度变化不重建列表。
class MangaChapterDownloads extends StatefulWidget {
  const MangaChapterDownloads({
    super.key,
    required this.service,
    required this.child,
    this.mangaId,
    this.runtime,
    this.active = true,
    this.onOfflineChanged,
  });

  final MangaService service;
  final Widget child;
  final int? mangaId;
  final ToolboxRuntime? runtime;
  final bool active;
  final FutureOr<void> Function({Set<int> deletedIds})? onOfflineChanged;

  @override
  State<MangaChapterDownloads> createState() => _DownloadsState();
}

class _DownloadsState extends State<MangaChapterDownloads> {
  StreamSubscription<List<MangaDownloadTask>>? _subscription;
  final _buttons = <_DownloadButtonState>{};
  final _tasks = <int, MangaDownloadTask>{};
  Set<int> _published = const {};
  late int _loadedRestore;
  int _generation = 0;
  int _offlineSignalEpoch = 0;
  Future<bool>? _offlineRefresh;
  int _noticeEpoch = 0;
  final _deletes = <int>{};
  final _awaitingRemoval = <int>{};

  @override
  void initState() {
    super.initState();
    _loadedRestore = widget.service.restoreRevision;
    widget.service.addListener(_onServiceChanged);
  }

  @override
  void didUpdateWidget(MangaChapterDownloads oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_onServiceChanged);
      widget.service.addListener(_onServiceChanged);
    }
    if (oldWidget.service != widget.service || oldWidget.mangaId != widget.mangaId) _reset();
  }

  void _onServiceChanged() {
    if (mounted && _loadedRestore != widget.service.restoreRevision) _reset();
  }

  void _reset() {
    _generation++;
    _noticeEpoch++;
    _offlineRefresh = null;
    _loadedRestore = widget.service.restoreRevision;
    _cancel();
    _tasks.clear();
    _published = const {};
    _deletes.clear();
    _awaitingRemoval.clear();
    for (final button in _buttons) {
      button._reset();
    }
    if (widget.mangaId != null || _buttons.isNotEmpty) _watch();
  }

  bool _current(MangaService service, int restore) =>
      mounted && widget.service == service && _loadedRestore == restore && service.restoreRevision == restore;

  bool _canShowNotice(MangaService service, int restore) =>
      _current(service, restore) && widget.active && mangaCanAct(context, service, restore);

  void _cancel() {
    unawaited(_subscription?.cancel().catchError(_error));
    _subscription = null;
  }

  void _watch() {
    if (_subscription != null) return;
    final generation = _generation;
    final service = widget.service;
    final restore = _loadedRestore;
    try {
      _subscription = service.watchDownloads().listen((tasks) {
        if (generation == _generation && _current(service, restore)) _receive(tasks);
      }, onError: (Object error, StackTrace stack) {
        _error(error, stack);
        if (mounted && generation == _generation && _canShowNotice(service, restore)) {
          showCampusToast(context, '下载状态更新失败');
        }
      });
    } catch (error, stack) {
      _error(error, stack);
    }
  }

  void attach(_DownloadButtonState button) {
    _buttons.add(button);
    button.progress.value = _tasks[button.widget.chapterId];
    _watch();
  }

  void _error(Object error, StackTrace stack) {
    campusLog('[Manga] action=watchDownloads errorType=${error.runtimeType}\n$stack');
  }

  void _receive(List<MangaDownloadTask> tasks) {
    final published = <int>{};
    _tasks.clear();
    for (final task in tasks) {
      if (task.status == MangaDownloadStatus.cancelled) continue;
      if (widget.mangaId != null && task.mangaId != widget.mangaId) continue;
      if (widget.mangaId != null && task.status == MangaDownloadStatus.published) published.add(task.chapterId);
      _tasks[task.chapterId] = task;
    }
    for (final button in _buttons) {
      final old = button.progress.value;
      final next = _tasks[button.widget.chapterId];
      if (identical(old, next)) continue;
      if (old == null || !old.sameTargetAs(next) || old.completedPages != next?.completedPages ||
          old.totalPages != next?.totalPages || old.error != next?.error) {
        button.progress.value = next;
      }
    }
    final expired = tasks is MangaDownloadSnapshot ? tasks.removedByBook[widget.mangaId] : null;
    if (expired != null || !setEquals(published, _published)) {
      _awaitingRemoval.removeWhere((id) => _published.contains(id) && !published.contains(id));
      _published = published;
      // 其他章节先发布时，索引可能还没删。合并到目标移除通知或删除收尾再读。
      if (_awaitingRemoval.isNotEmpty) {
        // 读后删除已生效，不可等另一条手动删除完成，也不可替它消耗收尾核对。
        if (expired != null) unawaited(_notifyOffline(deletedIds: expired));
        return;
      }
      _offlineSignalEpoch++;
      _offlineRefresh = _notifyOffline(deletedIds: expired == null ? null : {..._deletes, ...expired});
    }
  }

  Future<bool> _notifyOffline({Set<int>? deletedIds}) async {
    final notice = ++_noticeEpoch;
    final deleted = deletedIds ?? Set<int>.of(_deletes);
    final report = _deletes.isEmpty;
    final service = widget.service;
    final restore = _loadedRestore;
    try {
      await widget.onOfflineChanged?.call(deletedIds: deleted);
      return true;
    } catch (error, stack) {
      campusLog('[Manga] action=refreshOffline errorType=${error.runtimeType}\n$stack');
      // 删除由发起按钮在回读结束后统一提示，旧通知不能再覆盖结果。
      if (mounted && report && notice == _noticeEpoch && _canShowNotice(service, restore)) {
        showCampusToast(context, '离线状态更新失败');
      }
      return false;
    }
  }

  int _beginDelete(int id) {
    _noticeEpoch++;
    _deletes.add(id);
    _awaitingRemoval.add(id);
    return _offlineSignalEpoch;
  }

  Future<bool> _finishDelete(int id, int generation, int startEpoch) async {
    // 队列先异步广播，watchDownloads 再经 Stream.multi 转交。先收完已发出的通知。
    if (_published.contains(id)) await Future<void>.delayed(Duration.zero);
    if (!mounted || generation != _generation) return false;
    _awaitingRemoval.remove(id);
    try {
      // 清空终态后可能没有任务通知，文件清理抛错时索引也可能已经移除。
      return await (_offlineSignalEpoch == startEpoch ? _notifyOffline(deletedIds: {id}) : _offlineRefresh!);
    } finally {
      if (generation == _generation) _deletes.remove(id);
    }
  }

  @override
  void dispose() {
    widget.service.removeListener(_onServiceChanged);
    _cancel();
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
  const MangaChapterDownloadButton({
    super.key,
    required this.chapterId,
    required this.offline,
    this.authoritativeOffline = false,
    this.downloadable = true,
    this.enabled = true,
  });

  final int chapterId;
  final bool offline;
  final bool authoritativeOffline;
  // 资格只限制新建任务。已有任务仍可暂停、取消或处理失败。
  final bool downloadable;
  final bool enabled;

  @override
  State<MangaChapterDownloadButton> createState() => _DownloadButtonState();
}

class _DownloadButtonState extends State<MangaChapterDownloadButton> {
  final progress = ValueNotifier<MangaDownloadTask?>(null);
  late final _DownloadsState _owner;
  bool _hasSnapshot = true;
  bool _busy = false;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _owner = context.findAncestorStateOfType<_DownloadsState>()!..attach(this);
  }

  @override
  void didUpdateWidget(MangaChapterDownloadButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    _hasSnapshot = true;
    if (oldWidget.chapterId != widget.chapterId) {
      _busy = false;
      _checking = false;
      _owner.attach(this);
    }
  }

  void _reset() {
    progress.value = null;
    setState(() {
      _hasSnapshot = false;
      _busy = false;
      _checking = false;
    });
  }

  @override
  void dispose() {
    _owner._buttons.remove(this);
    progress.dispose();
    super.dispose();
  }

  MangaDownloadStatus? _status(MangaDownloadTask? task) {
    final status = task?.status;
    final offline = _hasSnapshot && widget.offline;
    if (widget.authoritativeOffline) {
      // 删除收尾时沿用已核对的索引，预览和行内按钮都等同一份新快照。
      if (offline) return MangaDownloadStatus.published;
      return status == MangaDownloadStatus.published ? null : status;
    }
    return status ?? (offline ? MangaDownloadStatus.published : null);
  }

  bool _waitingForIndex(MangaDownloadTask? task) => widget.authoritativeOffline &&
      task?.status == MangaDownloadStatus.published && (!_hasSnapshot || !widget.offline);

  Future<void> _act(
    MangaDownloadStatus? status, MangaDownloadTask? task, MangaService service, int restore, int generation, int id,
  ) async {
    if (!mounted || _checking || _busy) return;
    var currentList = mangaListGuard(context);
    var lock = service.lockRevision;
    bool current() => mounted && _owner._generation == generation && widget.chapterId == id && _owner._current(service, restore);
    bool canShowResult() => current() && lock == service.lockRevision && _owner._canShowNotice(service, restore);
    bool canAct() => currentList() && canShowResult() && widget.enabled && !_owner._deletes.contains(id) &&
        !_waitingForIndex(progress.value) && _status(progress.value) == status &&
        (task == null ? progress.value == null : task.sameTargetAs(progress.value)) &&
        (status != null || widget.downloadable);
    if (!canAct()) return;
    final workspace = service.workspace;
    final delete = status == MangaDownloadStatus.published;
    if (delete) {
      final remove = await showCampusMenu<bool>(
        context,
        items: const [
          CampusMenuItem(value: true, label: '删除离线', icon: CampusIcons.delete, destructive: true),
        ],
      );
      if (!mounted || remove != true || !canAct()) return;
    }
    if (delete || status == MangaDownloadStatus.queued || status == MangaDownloadStatus.resolving) {
      final confirmed = await confirmMangaRemoveDownload(context, published: delete);
      if (!mounted || !confirmed || !canAct()) return;
    }
    try {
      if (status == MangaDownloadStatus.failed || status == MangaDownloadStatus.authRequired) {
        _checking = true;
        final revision = service.extensionRevision;
        final confirmed = await confirmMangaDownloadRetry(
          context,
          service: service,
          serviceOf: () => _owner.widget.service,
          runtime: _owner.widget.runtime,
          task: task!,
          current: canAct,
          onUnlocked: () {
            if (!current()) return;
            // 其他章节发布可刷新在屏列表。验证后重取当前行的门禁，再按任务和实例复核。
            lock = service.lockRevision;
            currentList = mangaListGuard(context);
          },
          onBusy: (value) {
            if (current()) setState(() => _busy = value);
          },
        );
        if (!confirmed || !mounted || !canAct() || revision != service.extensionRevision) {
          return;
        }
      }
      setState(() => _busy = true);
      switch (status) {
        case null || MangaDownloadStatus.cancelled:
          final notice = await enqueueMangaDownloadsNotice(workspace, [id]);
          if (mounted && canShowResult()) showCampusToast(context, notice);
        case MangaDownloadStatus.queued || MangaDownloadStatus.resolving:
          await workspace.cancelDownload(id);
        case MangaDownloadStatus.downloading:
          await workspace.pauseDownload(id);
        case MangaDownloadStatus.paused:
          await workspace.resumeDownload(id);
        case MangaDownloadStatus.failed || MangaDownloadStatus.authRequired:
          await workspace.retryDownload(id, expected: task!);
        case MangaDownloadStatus.published:
          final startEpoch = _owner._beginDelete(id);
          var refreshed = false;
          var yielded = false;
          service.beginOfflineDelete();
          try {
            await workspace.deleteOfflineChapter(id);
          } finally {
            // 切入多选或滚出视口会销毁按钮，仍由列表核对索引，离页后也要通知原书库。
            if (_owner._current(service, restore) && _owner._generation == generation) {
              yielded = _owner._published.contains(id);
              refreshed = await _owner._finishDelete(id, generation, startEpoch);
            }
            await service.endOfflineDelete(
              yieldEvent: !yielded,
              shouldRefresh: () => service.restoreRevision == restore && _owner._generation == generation,
            );
          }
          if (mounted && canShowResult()) {
            showCampusToast(context, refreshed ? '已删除离线副本' : '已删除离线副本，离线状态更新失败');
          }
        case MangaDownloadStatus.verifying || MangaDownloadStatus.archiving:
          break;
      }
    } catch (error, stack) {
      if (mounted && canShowResult()) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '下载操作失败'));
      } else {
        campusLog('[Manga] action=chapterDownload errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (current()) {
        _checking = false;
        if (_busy) setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<MangaDownloadTask?>(
    valueListenable: progress,
    builder: (context, task, _) {
      final palette = CampusPalette.of(context);
      // 回调只可操作生成本按钮时的工作区和章节，恢复后可能复用同一章号。
      final service = _owner.widget.service;
      final restore = _owner._loadedRestore;
      final generation = _owner._generation;
      final id = widget.chapterId;
      final status = _status(task);
      final (label, icon) = switch (status) {
        null || MangaDownloadStatus.cancelled =>
          (widget.downloadable ? '下载' : '本章不可下载', const CampusIcon(CampusIcons.download, size: 20)),
        MangaDownloadStatus.queued || MangaDownloadStatus.resolving =>
          ('取消下载', const CampusIcon(CampusIcons.timer, size: 20)),
        MangaDownloadStatus.downloading => (
          '暂停下载',
          MangaProgressRing(
            progress: task != null && task.totalPages > 0 ? (task.completedPages / task.totalPages).clamp(0, 1) : 0,
            child: const CampusIcon(CampusIcons.pause, size: 20),
          ),
        ),
        MangaDownloadStatus.paused => ('继续下载', const CampusIcon(CampusIcons.resume, size: 20)),
        MangaDownloadStatus.verifying || MangaDownloadStatus.archiving =>
          (status == MangaDownloadStatus.verifying ? '校验中' : '打包中', const CampusLoader(size: 20)),
        MangaDownloadStatus.failed || MangaDownloadStatus.authRequired => switch (task?.failureReason) {
          MangaDownloadFailureReason.unauthorized => ('重新登录图源', CampusIcon(CampusIcons.login, size: 20, color: palette.attentionText)),
          MangaDownloadFailureReason.challengeRequired => ('验证图源', CampusIcon(CampusIcons.shieldAlert, size: 20, color: palette.attentionText)),
          _ => ('重试下载', CampusIcon(CampusIcons.sync, size: 20, color: palette.danger)),
        },
        MangaDownloadStatus.published => ('已离线', CampusIcon(CampusIcons.success, size: 20, color: palette.onSurfaceVariant)),
      };
      final blocked = !widget.enabled || _busy || _waitingForIndex(task) ||
          (status == null && !widget.downloadable) || (!_hasSnapshot && widget.offline && task == null) ||
          status == MangaDownloadStatus.verifying || status == MangaDownloadStatus.archiving;
      return SizedBox.square(
        dimension: kMinInteractiveDimension,
        child: IconButton(
          tooltip: label,
          onPressed: blocked ? null : () => _act(status, task, service, restore, generation, id),
          icon: _busy ? const CampusLoader(size: 20) : icon,
        ),
      );
    },
  );
}
