import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/gateway/manga/manga_remote_connector.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_offline_store.dart';
import 'package:superxd/local/manga_workspace.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';
import 'package:synchronized/synchronized.dart';

/// 每个工作区独占一份章节队列。启动只对账，进程退出时在途任务转暂停，须由用户继续。
/// 网络和归档不持有数据库锁。每次状态变更先持久化，成功后再向订阅者发布。
final class MangaDownloadQueue {
  MangaDownloadQueue({
    required MangaDatabase database,
    required this._gate,
    required this._store,
    required this._connector,
    required this._serverGeneration,
    required this._beforeResume,
    required this._host,
    required this._isReading,
    required this._wifi,
    required this._clock,
    this._onOfflineChanged,
  }) : _db = database;

  static const _capacityError = MangaRemoteException('队列已满，请先清空已结束的任务', code: MangaErrorCode.budgetExceeded);
  static final _noSpace = MangaRemoteException(MangaDownloadFailureReason.noSpace.message, code: MangaErrorCode.noSpace);
  // [人工决策-2026-12-24 17:20:00] 每章至多四路并行取图，按原页序核验、暂存和报告进度。
  static const _pageWorkers = 4;
  final MangaDatabase _db;
  // 下载表、离线索引和偏好不参与 .tachibk。仍经 gate 与影子替换串行，但不使预检失效。
  final MangaStorageGate _gate;
  final MangaOfflineStore _store;
  final Future<MangaRemoteConnector> Function(String) _connector;
  final String? Function(String) _serverGeneration;
  final Future<void> Function() _beforeResume;
  final Future<String> Function(String) _host;
  final bool Function(int) _isReading;
  final Future<bool> Function() _wifi;
  final DateTime Function() _clock;
  final Future<void> Function(Set<int>)? _onOfflineChanged;

  Future<void> _offlineChanged(Set<int> books) async {
    try {
      await _onOfflineChanged?.call(books);
    } catch (error, stack) {
      // 发布和删除已提交，桌面刷新失败不能让队列回退。
      _logError('offline_changed', error, stack);
    }
  }

  final _tasks = <int, MangaDownloadTask>{};
  final _active = <int, _Run>{};
  // 自动入队的章节逐跳检查 mangaAuto。暂停后由用户手动继续，恢复手动下载权限。
  final _automatic = <int>{};
  // 只记提交前仍在运行的任务及原有联网用途。核对期间手动继续也不能跨授权代次。
  final _held = <String, Map<int, bool>>{};
  static const _changingServer = MangaRemoteException('图源配置正在核对', code: MangaErrorCode.conflict);
  final _events = StreamController<List<MangaDownloadTask>>.broadcast();
  late MangaDownloadPreferences _preferences;
  late MangaModuleSettings _settings;
  Timer? _cleanup;
  Future<void>? _closing;
  int _reserved = 0;
  int _pagesInFlight = 0;
  int _heldArchiveBytes = 0;
  int _committing = 0;
  Completer<void>? _capacityChanged;

  void _wakeWaiters() {
    _capacityChanged?.complete();
    _capacityChanged = null;
  }

  // 同时串行用户指令与多个工作协程的状态写回，防止调序、取消被晚到的页进度覆盖。
  final _serial = Lock();

  Future<void>? _startup;

  Future<void> start({bool deferExternalCleanup = false}) => _startup ??= _initialize(deferExternalCleanup);

  bool _deferredCleanup = false;

  Future<void> resumeReadCleanup() => _serial.synchronized(() async {
    if (!_deferredCleanup || _closing != null) return;
    _deferredCleanup = false;
    await _cleanDueChapters();
  });

  Future<bool> canPublish() => _store.canPublish();

  Future<void> _initialize(bool deferExternalCleanup) async {
    _settings = await _gate(_db.moduleSettings);
    await _store.setPageCacheLimit(_settings.pageCacheLimitBytes);
    _preferences = await _gate(_db.downloadPreferences);
    final downloads = await _gate(_db.downloads);
    final published = await _gate(() => _db.offlineChapters());
    final valid = await _store.initialize(
      keepStaging: {
        for (final task in downloads)
          if (task.running || task.status == MangaDownloadStatus.paused) task.chapterId,
      },
      published: published,
    );
    final missing = {
      for (final item in published)
        if (!valid.contains(item.chapterId)) item.chapterId,
    };
    final changes = <MangaDownloadTask>[];
    for (final task in downloads) {
      if (task.status == MangaDownloadStatus.published && !valid.contains(task.chapterId)) {
        missing.add(task.chapterId);
        continue;
      }
      _tasks[task.chapterId] = task;
      if (task.running) {
        changes.add(task.copyWith(status: MangaDownloadStatus.paused, updatedAt: DateTime.now().toUtc()));
      }
    }
    if (missing.isNotEmpty) await _gate(() => _db.deleteOfflineChapters(missing));
    await _save(changes);
    // 百宝箱直接清除数据会先打开工作区。此时不能执行到期的外部读后删除。
    _deferredCleanup = deferExternalCleanup && published.any((item) => item.externalPath != null);
    if (!_deferredCleanup) await _cleanDueChapters();
    campusLog('[MangaQueue] action=start tasks=${_tasks.length} chapters=${valid.length}');
  }

  List<MangaDownloadTask> _snapshot() => List.unmodifiable(_tasks.values);

  Future<List<MangaDownloadTask>> downloads() async => _snapshot();

  Stream<List<MangaDownloadTask>> watchDownloads() => Stream.multi((sink) {
    final subscription = _events.stream.listen(sink.add, onError: sink.addError, onDone: sink.close);
    sink.onCancel = subscription.cancel;
    sink.add(_snapshot());
  });

  void _notify() {
    if (_events.hasListener) _events.add(_snapshot());
  }

  Future<bool> _save(
    List<MangaDownloadTask> changes, {
    bool reorder = false,
    Future<bool> Function()? allowAutomatic,
  }) async {
    if (changes.isEmpty) return true;
    final updates = reorder
        ? changes.where((task) => task.position != _tasks[task.chapterId]!.position).toList()
        : changes;
    // 队列等待和读取章节期间仍可移出书架，最后一次复核与落库共用串行区。
    final saved = await _gate(() async {
      if (allowAutomatic != null && !await allowAutomatic()) return false;
      await _db.saveDownloadTasks(updates);
      return true;
    });
    if (!saved) return false;
    if (reorder) _tasks.clear();
    for (final task in changes) {
      _tasks[task.chapterId] = task;
      if (!task.running) _automatic.remove(task.chapterId);
    }
    _notify();
    return true;
  }

  Future<MangaDownloadPreferences> downloadPreferences() async => _preferences;

  Future<void> applySettings(MangaModuleSettings settings) => _serial.synchronized(() async {
    if (_startup == null) return;
    await _startup;
    final increase = settings.downloadConcurrency > _settings.downloadConcurrency;
    _settings = settings;
    if (increase) await _schedule();
  });

  Future<void> saveDownloadPreferences(MangaDownloadPreferences preferences) => _serial.synchronized(() async {
    await _gate(() => _db.saveDownloadPreferences(preferences));
    _preferences = preferences;
    _wakeWaiters();
    if (!preferences.deleteAfterRead) _cleanup?.cancel();
    _notify();
  });

  Future<MangaDownloadQuotaUsage> downloadQuota() async => MangaDownloadQuotaUsage(
    quotaBytes: _preferences.quotaBytes,
    usedBytes: _store.usedBytes,
    reservedBytes: _reserved,
    stagingBytes: _store.stagingBytes,
    cacheBytes: _store.cacheBytes,
  );

  Future<void> enqueueDownloads(
    Iterable<int> chapterIds, {
    Future<bool> Function()? allowAutomatic,
    void Function(Set<int>)? onAdded,
  }) {
    final ids = <int>{};
    for (final id in chapterIds) {
      ids.add(id);
      if (ids.length > MangaDownloadPreferences.maxTasks) {
        return Future.error(_capacityError);
      }
    }
    return _serial.synchronized(() async {
      ids.removeWhere((id) => _tasks[id] != null && _tasks[id]!.status != MangaDownloadStatus.cancelled);
      if (ids.isEmpty) {
        onAdded?.call(const <int>{});
        return;
      }
      final chapters = await _gate(() async {
        ids.removeAll(await _db.existingOfflineChapterIds(ids));
        return _db.remoteChapters(ids);
      });
      if (ids.length != chapters.length) {
        throw const MangaRemoteException('部分章节不可下载，请先刷新图源', code: MangaErrorCode.sourceMissing);
      }
      if (chapters.values.any((chapter) => _held.containsKey(chapter.instanceId))) throw _changingServer;
      if (_tasks.length + ids.where((id) => !_tasks.containsKey(id)).length > MangaDownloadPreferences.maxTasks) {
        throw _capacityError;
      }
      var position = _tasks.isEmpty ? 0 : _tasks.values.last.position + 1;
      final now = DateTime.now().toUtc();
      final saved = await _save([
        for (final id in ids)
          MangaDownloadTask(
            chapterId: id,
            mangaId: chapters[id]!.mangaId,
            title: chapters[id]!.mangaTitle,
            chapterName: chapters[id]!.chapterName,
            instanceId: chapters[id]!.instanceId,
            position: _tasks[id]?.position ?? position++,
            updatedAt: now,
          ),
      ], allowAutomatic: allowAutomatic);
      if (!saved) {
        onAdded?.call(const <int>{});
        return;
      }
      if (allowAutomatic != null) _automatic.addAll(ids);
      // 不能从前后两份快照推断归属。此处已排除其他提交和离线索引，且写入已完成。
      onAdded?.call(Set<int>.unmodifiable(ids));
      await _schedule();
    });
  }

  Future<void> pauseAutomatic() => _stop((task) {
    final held = _held[task.instanceId];
    if (held?[task.chapterId] == true) held!.remove(task.chapterId);
    return _automatic.contains(task.chapterId);
  });

  Future<void> waitAutomatic(Future<void> cancel) async {
    if (_automatic.isEmpty) return;
    final subscription = _events.stream.listen(null);
    final done = Completer<void>();
    subscription.onData((_) {
      if (_automatic.isEmpty && !done.isCompleted) done.complete();
    });
    try {
      await Future.any([done.future, cancel]);
    } finally {
      await subscription.cancel();
    }
  }

  Future<void> moveDownload(int chapterId, int delta) => _serial.synchronized(() async {
    final tasks = _tasks.values.toList();
    final ordered = moveMangaDownloadOrder(tasks, chapterId, delta);
    if (!identical(tasks, ordered)) await _save(ordered, reorder: true);
  });

  Future<void> moveMangaDownloads(int mangaId, {required bool toTop}) => _serial.synchronized(() async {
    final tasks = _tasks.values.toList();
    final ordered = groupMangaDownloadOrder(tasks, mangaId, toTop: toTop);
    if (!identical(tasks, ordered)) await _save(ordered, reorder: true);
  });

  Future<void> clearFinishedDownloads() => _serial.synchronized(() async {
    await _gate(_db.clearFinishedDownloads);
    _tasks.removeWhere((_, task) => task.isFinished);
    _notify();
  });

  Future<void> pauseAll() => _stop((task) {
    _held[task.instanceId]?.remove(task.chapterId);
    return true;
  });
  Future<void> resumeAll() => _resume(null, (task) => task.status == MangaDownloadStatus.paused);
  Future<void> resumeDownload(int chapterId) => _resume(chapterId, (task) => task.status == MangaDownloadStatus.paused);

  Future<void> retryDownload(int chapterId, {MangaDownloadTask? expected}) {
    final requested = expected ?? _tasks[chapterId];
    return _resume(chapterId, (task) => task.needsAttention && task.sameTargetAs(requested));
  }

  Future<void> retryFailedDownloads() => _resume(null, (task) => task.canBatchRetry);

  Future<void> _resume(int? chapterId, bool Function(MangaDownloadTask) allowed) => _serial.synchronized(() async {
    final tasks = chapterId == null ? _tasks.values : [?_tasks[chapterId]];
    if (!tasks.any(allowed)) return;
    // 冷启动首次重试时，待核对的凭据写入可能尚未加载，不能先清掉旧任务错误。
    await _beforeResume();
    if (chapterId != null && _held.containsKey(_tasks[chapterId]?.instanceId)) throw _changingServer;
    final now = DateTime.now().toUtc();
    final changes = [
      for (final task in tasks)
        if (allowed(task) && !_held.containsKey(task.instanceId))
          task.copyWith(status: MangaDownloadStatus.queued, updatedAt: now, clearError: true),
    ];
    if (changes.isEmpty) return;
    await _save(changes);
    await _schedule();
  });

  Future<void> pauseDownload(int chapterId) => _stop((task) {
    if (task.chapterId != chapterId) return false;
    _held[task.instanceId]?.remove(chapterId);
    return true;
  });
  Future<void> cancelDownload(int chapterId) => _stop((t) => t.chapterId == chapterId, cancel: true);

  // 一次持锁圈定本书并中断在途请求。锁外等待各工作协程独立提交终态，已发布文件不受影响。
  Future<void> cancelMangaDownloads(int mangaId) => _stop((t) => t.mangaId == mangaId, cancel: true);

  void blockServer(String instanceId) => _held.putIfAbsent(instanceId, () => <int, bool>{});

  Future<void> holdServer(String instanceId) {
    final held = _held[instanceId] = <int, bool>{};
    return _stop((task) {
      if (task.instanceId != instanceId || !task.running) return false;
      held[task.chapterId] = _automatic.contains(task.chapterId);
      return true;
    });
  }

  Future<void> releaseServer(String instanceId, {required bool restore}) => _serial.synchronized(() async {
    final held = _held.remove(instanceId);
    if (held == null || _closing != null) return;
    // 只改显示名时不会暂停在途章，但冻结期间空出的槽位可能已跳过排队章。
    if (!restore) return _schedule();
    final now = DateTime.now().toUtc();
    final changes = [
      for (final id in held.keys)
        if (_tasks[id] case final task? when task.status == MangaDownloadStatus.paused)
          task.copyWith(status: MangaDownloadStatus.queued, updatedAt: now, clearError: true),
    ];
    await _save(changes);
    _automatic.addAll(changes.map((task) => task.chapterId).where((id) => held[id]!));
    await _schedule();
  });

  Future<void> cancelServer(String instanceId, {bool keepFailures = false}) => _stop(
    (t) => t.instanceId == instanceId && (!keepFailures || t.running || t.status == MangaDownloadStatus.paused),
    cancel: true,
  );

  // 撤回目录提交后在存储锁内同步停掉整批下载，不能等队列锁或单个任务收尾。
  // 任务状态、暂存及尚未启动的队列由 cancelServerPersisted 在锁外逐源处理。
  void interruptServers(Set<String> instances) {
    for (final job in _active.values) {
      if (instances.contains(job.instance)) job.stop(cancel: true);
    }
    _wakeWaiters();
  }

  /// 即使队列尚未启动（例如后台维护首次开库），也按数据库持久取消该实例全部未完成任务并清理暂存目录，
  /// 严格保留已发布的离线章节记录与文件。
  Future<void> cancelServerPersisted(String instanceId) async {
    await cancelServer(instanceId);
    await _serial.synchronized(() async {
      final persisted = await _gate(_db.downloads);
      final changes = <MangaDownloadTask>[];
      for (final task in persisted) {
        if (task.instanceId != instanceId || task.isFinished) continue;
        await _store.clearStaging(task.chapterId);
        changes.add(_stoppedTask(task, true));
      }
      if (changes.isEmpty) return;
      await _gate(() => _db.saveDownloadTasks(changes));
      if (_startup != null) {
        for (final task in changes) {
          _tasks[task.chapterId] = task;
          _automatic.remove(task.chapterId);
        }
        _notify();
      }
    });
  }

  Future<void> _stop(bool Function(MangaDownloadTask) matches, {bool cancel = false}) async {
    final active = <Future<void>>[];
    try {
      await _serial.synchronized(() async {
        final changes = <MangaDownloadTask>[];
        for (final task in _tasks.values) {
          if (!matches(task) || task.isFinished || !cancel && !task.running) {
            continue;
          }
          final job = _active[task.chapterId];
          if (job != null) {
            job.stop(cancel: cancel);
            _wakeWaiters();
            active.add(job.done.future);
          } else {
            changes.add(_stoppedTask(task, cancel));
          }
        }
        if (cancel) {
          for (final task in changes) {
            if (_store.stagedBytes(task.chapterId) > 0) await _store.clearStaging(task.chapterId);
          }
        }
        await _save(changes);
      });
    } finally {
      // 即使排队项状态写错，也要先释放指令锁并等待所有在途工作协程收尾。
      await Future.wait(active);
    }
  }

  static MangaDownloadTask _stoppedTask(MangaDownloadTask task, bool cancel) => task.copyWith(
    status: cancel ? MangaDownloadStatus.cancelled : MangaDownloadStatus.paused,
    completedPages: cancel ? 0 : task.completedPages,
    bytes: cancel ? 0 : task.bytes,
    updatedAt: DateTime.now().toUtc(),
    clearError: true,
  );

  // 调度时先按实例、原始主机选章，避免同主机的多个实例占完所有工作槽。
  // 逐跳限流与在读请求优先级由共享的 MangaRemoteHttp 按实际目标检查。
  Future<void> _schedule() async {
    final limit = _settings.downloadConcurrency.clamp(1, MangaModuleSettings.maxConcurrency);
    if (_closing != null || _active.length >= limit) {
      return;
    }
    final hosts = <String, String>{};
    final unavailable = <String, Object>{};
    final failed = <MangaDownloadTask>[];
    for (final task in _tasks.values.toList()) {
      final id = task.chapterId;
      if (_closing != null || _active.length >= limit) {
        break;
      }
      if (task.status != MangaDownloadStatus.queued || _active.containsKey(id)) {
        continue;
      }
      final instance = task.instanceId;
      if (_held.containsKey(instance)) continue;
      final jobs = _active.values;
      if (jobs.where((j) => j.instance == instance).length >= MangaRemoteHttp.perSourceLimit) {
        continue;
      }
      if (unavailable[instance] case final error?) {
        failed.add(_failed(task, error));
        continue;
      }
      String host;
      try {
        host = hosts[instance] ??= await _host(instance);
      } catch (error, stack) {
        if (_held.containsKey(instance)) continue;
        _logError('host', error, stack);
        unavailable[instance] = error;
        failed.add(_failed(task, error));
        continue;
      }
      if (jobs.where((j) => j.host == host).length >= MangaRemoteHttp.perSourceLimit) {
        continue;
      }
      final job = _Run(id, instance, host);
      _active[id] = job;
      unawaited(_work(job));
    }
    try {
      await _save(failed);
    } catch (_) {
      for (final task in failed) {
        _markUnsaved(task);
      }
      _notify();
      rethrow;
    }
  }

  // 发生磁盘写错时仍结束工作协程。禁止因保留旧 queued 而静默重试，重开时以数据库对账为准。
  void _markUnsaved(MangaDownloadTask task) {
    _automatic.remove(task.chapterId);
    _tasks[task.chapterId] = task.unsavedFailure();
  }

  Future<void> _work(_Run job) async {
    Object? failure;
    try {
      await _transfer(job);
    } catch (error, stack) {
      if (error is MangaExternalWriteUnconfirmed || !job.stopped && error is! _WifiUnavailable) {
        _logError('transfer', error, stack);
      }
      failure = error;
    }
    try {
      await _serial.synchronized(() async {
        final id = job.id;
        final task = _tasks[id];
        var result = task;
        try {
          if (task != null && failure != null) {
            if (!job.stopped && failure is _WifiUnavailable) {
              // 无网时一次暂停余下队列，避免每个排队章节都等待系统网络检测。
              await _save([
                for (final item in _tasks.values)
                  if (item.chapterId == id ||
                      item.status == MangaDownloadStatus.queued && !_active.containsKey(item.chapterId))
                    _stoppedTask(item, false).copyWith(error: '请连接 Wi-Fi 后继续下载'),
              ]);
            } else {
              // 暂停或取消不能证明已交给目录提供方的写入未生效。保留核对入口，避免继续队列再次发布。
              final stopped = job.stopped && failure is! MangaExternalWriteUnconfirmed;
              result = stopped ? _stoppedTask(task, job.cancelled) : _failed(task, failure);
              if (job.cancelled || !stopped) await _store.clearStaging(id);
              await _save([result]);
            }
          }
          job.done.complete();
        } catch (error, stack) {
          _logError('finish', error, stack);
          if (result != null) _markUnsaved(result);
          _notify();
          job.done.completeError(error, stack);
        } finally {
          _store.releaseStaging(id);
          _active.remove(id);
        }
        await _schedule();
      });
    } catch (error, stack) {
      _logError('schedule', error, stack);
    }
  }

  static void _logError(String action, Object error, StackTrace stack) {
    campusLog('[MangaQueue] action=$action errorType=${error.runtimeType}\n$stack');
  }

  // 任务错误会入库，只从错误码重建固定文案，不持久化异常正文或服务器响应。
  static MangaDownloadTask _failed(MangaDownloadTask task, Object error) {
    final code = switch (error) {
      MangaRemoteException() => error.code,
      MangaExternalWriteUnconfirmed() => MangaErrorCode.writeUnknown,
      SocketException() => MangaErrorCode.network,
      TimeoutException() => MangaErrorCode.timeout,
      FormatException() || MangaNativeException(status: MangaNativeStatus.corrupt) => MangaErrorCode.corrupt,
      FileSystemException(osError: OSError(errorCode: 28)) => MangaErrorCode.noSpace, // ENOSPC
      _ => null,
    };
    final retry = error is MangaRemoteException && code == MangaErrorCode.rateLimited ? error.retryAt : null;
    final reason = MangaDownloadFailureReason.fromCode(code);
    final unknown = reason == MangaDownloadFailureReason.other;
    return task.copyWith(
      status: code == MangaErrorCode.unauthorized ? MangaDownloadStatus.authRequired : MangaDownloadStatus.failed,
      failureReason: reason,
      error: unknown ? '下载未完成，请检查图源和存储状态' : retry == null ? null : mangaRetryMessage(retry),
      bytes: 0,
      completedPages: 0,
      updatedAt: DateTime.now().toUtc(),
    );
  }

  Future<void> _progress(_Run job, MangaDownloadStatus status, {int? completed, int? total}) =>
      _serial.synchronized(() async {
        job.check();
        final task = _tasks[job.id]!;
        await _save([
          task.copyWith(
            status: status,
            bytes: _store.stagedBytes(job.id),
            completedPages: completed,
            totalPages: total,
            updatedAt: DateTime.now().toUtc(),
          ),
        ]);
        if (campusDiagnostics && task.status != status) {
          campusLog('[MangaQueue] action=${status.name}');
        }
      });

  // 同一 isolate 内同步预扣，任何 await 之前其他章都能看到本次预留。
  // 读图 LRU 有独立上限。私有配额同时覆盖已发布、暂存、写入中的副本和保护余量。
  bool _hasRoom(int bytes) =>
      _store.usedBytes + _store.stagingBytes + _reserved + bytes + MangaDownloadPreferences.headroomBytes <=
      _preferences.quotaBytes;

  // 取清单、取图和发布都可能暂占额度。发布落库后还要清理暂存，不能提前判定其他章空间不足。
  bool get _canRelease => _reserved > 0 || _committing > 0;
  Future<void> get _capacity => (_capacityChanged ??= Completer<void>()).future;

  Future<void> _claim(_Run job, int bytes, {bool manifest = false}) async {
    // 可能持有 OPDS 归档时，下一份清单给解压至少留一页。没有在途任务时仍能在小配额下读普通清单。
    final required = manifest ? bytes + _singlePage : bytes;
    while (_canRelease && !_hasRoom(required)) {
      await _capacity;
      job.check();
    }
    if (!_hasRoom(bytes)) throw _noSpace;
    _reserved += bytes;
  }

  void _release(int bytes) {
    _reserved -= bytes;
    _wakeWaiters();
  }

  static const _singlePage = MangaRemoteHttp.pageLimit + 2048;

  // 每章共享重试预算，只重取网络中断或临时不可用的清单和图片。认证、限流、验证及写盘失败均不自动重试。
  Future<T> _fetch<T>(_Run job, MangaRemoteConnector source, Future<T> Function() read, {bool image = false}) async {
    while (true) {
      job.check();
      if (_settings.downloadWifiOnly) {
        bool connected;
        try {
          connected = await _wifi().timeout(const Duration(seconds: 2));
        } catch (error, stack) {
          _logError('wifi', error, stack);
          connected = false;
        }
        job.check();
        if (!connected && _settings.downloadWifiOnly) throw const _WifiUnavailable();
      }
      try {
        return await read();
      } on MangaRemoteException catch (error, stack) {
        final transient = error.code == MangaErrorCode.timeout ||
            error.code == MangaErrorCode.network && const {null, 408, 500, 502, 503, 504}.contains(error.statusCode);
        if (!transient || job.signal.isCompleted || job.retries >= _settings.downloadRetries ||
            !source.canRepeatDownload(image: image)) {
          rethrow;
        }
        _logError('retry', error, stack);
        final delay = Duration(milliseconds: 500 << job.retries++);
        await job.signal.future.timeout(delay, onTimeout: () {});
        if (job.retries > _settings.downloadRetries) rethrow;
      }
    }
  }

  Future<void> _downloadPages(
    _Run job,
    MangaRemoteConnector source,
    MangaImageResolver? resolver,
    MangaPurpose purpose,
    List<MangaRemotePageItem> pages,
    int completed,
  ) async {
    final reserve = _singlePage + (resolver == null ? 0 : MangaOfflineStore.maxStagedLayoutBytes);
    final cancel = job.signal.future;
    var next = completed;
    var pending = 0;
    var tail = Future<void>.value();
    (Object, StackTrace)? failure;
    Future<void> worker() async {
      while (next < pages.length && !job.signal.isCompleted) {
        // 额外并发给其他活跃章留出单页额度。已返回但等待按序落盘的图片仍计入全局并发。
        if (pending > 0 && !_hasRoom(reserve * _active.length)) return;
        // 归档只能在本章全部取完后释放。持有归档的工作协程不可互等其他归档。
        final held = pages.first.releaseArchive == null ? 0 : _heldArchiveBytes;
        final canRelease = _reserved > held || _committing > 0;
        if (_pagesInFlight >= MangaRemoteHttp.globalLimit || canRelease && !_hasRoom(reserve)) {
          await _capacity;
          continue;
        }
        _pagesInFlight++;
        pending++;
        final index = next++;
        final previous = tail;
        final staged = Completer<void>();
        tail = staged.future;
        try {
          if (!_hasRoom(reserve)) throw _noSpace;
          _reserved += reserve;
          try {
            final page = resolver == null ? pages[index] : await _fetch(
              job,
              source,
              () => resolver.resolvePage(pages[index], purpose: purpose, cancel: cancel),
              image: true,
            );
            final bytes = await _fetch(
              job,
              source,
              () => resolver == null
                  ? source.page(page, purpose: purpose, cancel: cancel)
                  : resolver.resolvedImage(page, purpose: purpose, cancel: cancel),
              image: true,
            );
            await previous;
            job.check();
            await _store.stagePage(job.id, index, bytes,
                descramble: page.descramble, persistLayout: resolver != null, cancel: cancel);
          } finally {
            _release(reserve);
          }
          await _progress(job, MangaDownloadStatus.downloading, completed: index + 1);
        } catch (error, stack) {
          // 保留原始失败，唤醒等待重试的同章请求。全部退出后才能清理暂存或释放 OPDS 归档。
          failure ??= (error, stack);
          job.abort();
        } finally {
          _pagesInFlight--;
          _wakeWaiters();
          pending--;
          staged.complete();
        }
      }
    }

    await Future.wait([for (var i = 0; i < _pageWorkers && next < pages.length; i++) worker()]);
    if (failure case (final error, final stack)) Error.throwWithStackTrace(error, stack);
    job.check();
  }

  Future<void> _transfer(_Run job) async {
    final id = job.id;
    await _progress(job, MangaDownloadStatus.resolving);
    final chapter = await _gate(() => _db.remoteChapter(id));
    if (chapter.instanceId != job.instance) {
      throw const MangaRemoteException('图源授权已变化', code: MangaErrorCode.restricted);
    }
    final source = await _connector(job.instance);
    final generation = _serverGeneration(job.instance);
    final purpose = _automatic.contains(id) ? MangaPurpose.maintenance : MangaPurpose.download;
    job.check();
    // OPDS 可能一次取回整本临时归档，直到释放其租约才归还预留。
    var archiveBytes = MangaRemoteHttp.pageLimit;
    await _claim(job, archiveBytes, manifest: true);
    List<MangaRemotePageItem> pages = const [];
    final MangaPageLayouts? initial;
    final MangaPageLayouts? layouts;
    try {
      pages = await _fetch(
        job,
        source,
        () => source.pages(chapter.mangaKey, chapter.chapterKey, purpose: purpose, cancel: job.signal.future),
      );
      if (pages.firstOrNull?.releaseArchive == null) {
        _release(archiveBytes);
        archiveBytes = 0;
      } else {
        _heldArchiveBytes += archiveBytes;
      }
      job.check();
      if (pages.isEmpty || pages.length >= mangaLocalEntries) {
        throw const MangaRemoteException('章节页数异常', code: MangaErrorCode.corrupt);
      }
      // 旧暂存没有记录最终跳转地址，无法证明未串书。只隔离受影响的续传，不改阅读锚点。
      final resolver = switch (source) {
        MangaImageResolver resolver when resolver.resolvesImages => resolver,
        _ => null,
      };
      initial = MangaPageLayouts.fromPages(pages);
      final addressHash = await sha256.bind(Stream.fromIterable(pages.map((page) =>
          utf8.encode('${page.headers.isEmpty && page.decrypt == null ? page.uri : page.cacheKey(job.instance)}\n')))).single;
      final revision = '$addressHash${initial == null ? '' : ':${initial.digest}'}${resolver == null ? '' : ':resolve'}';
      final guard = pages.where((page) => page.guarded).firstOrNull;
      // 即使换凭据提交后进程在清理暂存前中断，同 URL 的页面也不能跨账号拼接。
      final authorization = generation == null || generation.isEmpty ? '' : ':server:$generation';
      final count = await _store.resumePages(id, revision + (guard?.guardRevision ?? '') + authorization,
          cancel: job.signal.future);
      if (count > pages.length) throw const FormatException('续传页数异常');
      await _progress(job, MangaDownloadStatus.downloading, completed: count, total: pages.length);
      await _downloadPages(job, source, resolver, purpose, pages, count);
      // 只恢复已验页的布局，不重新执行 resolveImage，也不保留临时请求头和跳转地址。
      layouts = resolver == null ? initial : MangaPageLayouts.fromPages([
        for (final (index, page) in pages.indexed)
          MangaRemotePageItem(uri: page.uri, descramble: _store.stagedLayout(id, index)),
      ]);
    } finally {
      try {
        await pages.firstOrNull?.releaseArchive?.call();
      } finally {
        if (pages.firstOrNull?.releaseArchive != null) _heldArchiveBytes -= archiveBytes;
        if (archiveBytes > 0) _release(archiveBytes);
      }
    }
    await _progress(job, MangaDownloadStatus.verifying);
    final asCbz = _preferences.saveAsCbz;
    if (asCbz) await _progress(job, MangaDownloadStatus.archiving);
    job.check();
    final estimate = _store.stagedBytes(id) + (pages.length + 1) * 1024 + 16384 +
        (layouts == null ? 0 : layouts.bytes.length + 1024);
    await _claim(job, estimate);
    final MangaOfflineChapter offline;
    try {
      job.check();
      offline = await _store.publish(
        chapterId: id,
        mangaId: chapter.mangaId,
        sourceName: chapter.sourceName,
        mangaTitle: chapter.mangaTitle,
        chapterName: chapter.chapterName,
        pageCount: pages.length,
        asCbz: asCbz,
        layouts: layouts,
        revision: mangaRemoteRevision(job.instance, chapter.mangaKey, chapter.chapterKey, pages, layouts: initial),
        resolvedLayouts: initial?.digest != layouts?.digest,
        keepStaging: true,
        cancel: job.signal.future,
      );
    } finally {
      _release(estimate);
    }
    _committing++;
    try {
      await _commit(job, offline);
    } finally {
      _committing--;
      _wakeWaiters();
    }
  }

  Future<void> _commit(_Run job, MangaOfflineChapter offline) => _serial.synchronized(() async {
    final id = job.id;
    final task = _tasks[id]!.copyWith(
      status: MangaDownloadStatus.published,
      bytes: offline.bytes,
      updatedAt: DateTime.now().toUtc(),
    );
    try {
      job.check();
      if (_store.usedBytes + _store.stagingBytes + MangaDownloadPreferences.headroomBytes > _preferences.quotaBytes) {
        throw _noSpace;
      }
      await _gate(() {
        // 等待存储锁期间可能已有目录提交撤回。确认取消后走下方未发布文件清理。
        job.check();
        return _db.publishOfflineChapter(offline, task);
      });
    } catch (error, stack) {
      // SQLite 返回写错时先核实事务结果，确认未生效才清除刚才发布的文件。
      final MangaOfflineChapter? current;
      try {
        current = await _gate(() => _db.offlineChapter(id));
        if (current == null) await _store.deletePublished(offline);
      } catch (_, checkStack) {
        // 外部文件已写出，回读或补偿失败都不能当作图片损坏重新发布。
        if (offline.externalPath == null) rethrow;
        _logError('publish', error, stack);
        Error.throwWithStackTrace(const MangaExternalWriteUnconfirmed(), checkStack);
      }
      if (current == null) rethrow;
      _logError('publish_confirmed', error, stack);
    }
    // 改名后、提交前的暂停仍保有已核验分片。事务确认以后只清理暂存，失败交给下次启动回收。
    try {
      await _store.clearStaging(id);
    } catch (error, stack) {
      _logError('cleanup', error, stack);
    }
    _tasks[id] = task;
    _automatic.remove(id);
    if (_onOfflineChanged != null) await _offlineChanged({task.mangaId});
    _notify();
    campusLog('[MangaQueue] action=published pages=${offline.pageCount} bytes=${offline.bytes}');
  });

  Future<Set<int>> offlineChapterIds(int mangaId) => _gate(() => _db.offlineChapterIds(mangaId));

  Future<void> deleteOfflineChapter(int chapterId) => _delete(chapterId: chapterId);
  Future<void> deleteOfflineManga(int mangaId) => _delete(mangaId: mangaId);
  Future<void> deleteAfterRead(int chapterId) => _serial.synchronized(() async {
    if (!_preferences.deleteAfterRead || _closing != null) return;
    final due = _clock().toUtc().add(Duration(hours: _settings.deleteReadDelayHours));
    await _gate(() => _db.scheduleReadDeletion(chapterId, due));
    await _cleanDueChapters();
  });

  // 只保留最近一项定时器，离线库重开后补做过期批次。新的阅读、书签和固定状态均在实际清理时复核。
  Future<void> _cleanDueChapters() async {
    _cleanup?.cancel();
    if (!_preferences.deleteAfterRead || _closing != null) return;
    final removed = await _gate(() => _db.takeReadDeletions(
      _clock().toUtc(), _isReading, deleteExternal: _deleteExternalAfterRead,
    ));
    try {
      await _deleteFiles(removed, afterRead: true);
    } finally {
      final next = await _gate(_db.nextReadDeletion);
      if (next != null && _closing == null) {
        _cleanup = Timer(next.difference(_clock()), () async {
          try {
            await _serial.synchronized(_cleanDueChapters);
          } catch (error, stack) {
            _logError('delete_read', error, stack);
          }
        });
      }
    }
  }

  Future<bool> _deleteExternalAfterRead(MangaOfflineChapter chapter) async {
    try {
      await _store.deletePublished(chapter);
      return true;
    } catch (error, stack) {
      _logError('delete_external', error, stack);
      return false;
    }
  }

  Future<void> _delete({int? chapterId, int? mangaId}) => _serial.synchronized(() async {
    (Object, StackTrace)? failure;
    final removed = await _gate(() async {
      final chapters = chapterId == null
          ? await _db.offlineChapters(mangaId: mangaId)
          : [?await _db.offlineChapter(chapterId)];
      if (chapters.isEmpty) return chapters;
      if (chapters.any((chapter) => _isReading(chapter.chapterId))) {
        throw const MangaRemoteException('请退出阅读后再删除离线章节', code: MangaErrorCode.conflict);
      }
      // 外部文件先删成功才移除索引。整本删除中途失去授权时只提交已完成的部分。
      final deleted = <MangaOfflineChapter>[];
      for (final chapter in chapters) {
        if (chapter.externalPath == null) continue;
        try {
          await _store.deletePublished(chapter);
          deleted.add(chapter);
        } catch (error, stack) {
          failure = (error, stack);
          break;
        }
      }
      if (failure == null) deleted.addAll(chapters.where((chapter) => chapter.externalPath == null));
      // 在同一次 gate 内核对在读租约并移除索引。随后新读者不会再取得待删除的文件。
      if (deleted.isNotEmpty) await _db.deleteOfflineChapters(deleted.map((chapter) => chapter.chapterId));
      return deleted;
    });
    await _deleteFiles(removed);
    if (failure case (final error, final stack)) Error.throwWithStackTrace(error, stack);
  });

  Future<void> _deleteFiles(List<MangaOfflineChapter> removed, {bool afterRead = false}) async {
    if (removed.isEmpty) return;
    for (final chapter in removed) {
      _tasks.remove(chapter.chapterId);
    }
    try {
      for (final chapter in removed) {
        if (chapter.externalPath == null) await _store.deletePublished(chapter);
      }
    } finally {
      if (_onOfflineChanged != null) await _offlineChanged({for (final chapter in removed) chapter.mangaId});
      if (afterRead && _events.hasListener) {
        final removedByBook = <int, Set<int>>{};
        for (final chapter in removed) {
          (removedByBook[chapter.mangaId] ??= {}).add(chapter.chapterId);
        }
        _events.add(MangaDownloadSnapshot(_tasks.values, removedByBook: removedByBook));
      } else {
        _notify();
      }
    }
  }

  Future<void> close() => _closing ??= _shutdown();

  Future<void> _shutdown() async {
    _cleanup?.cancel();
    try {
      await pauseAll();
    } finally {
      await _events.close();
    }
  }
}

final class _WifiUnavailable implements Exception {
  const _WifiUnavailable();
}

final class _Run {
  _Run(this.id, this.instance, this.host) {
    // 启动的是独立工作协程；仅暂停、取消和停机时才有外部等待者。
    done.future.ignore();
  }

  final int id;
  final String instance;
  final String host;
  final signal = Completer<void>();
  final done = Completer<void>();
  int retries = 0;
  bool cancelled = false;
  bool stopped = false;

  void stop({required bool cancel}) {
    stopped = true;
    cancelled |= cancel;
    abort();
  }

  void abort() {
    if (!signal.isCompleted) signal.complete();
  }

  void check() {
    if (signal.isCompleted) {
      throw const MangaRemoteException('下载已中断', code: MangaErrorCode.cancelled);
    }
  }
}
