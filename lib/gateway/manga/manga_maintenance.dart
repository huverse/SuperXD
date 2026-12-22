part of 'package:superxd/gateway/manga/manga_gateway_workspace.dart';

/// 只检查有地址的活动无线接口，无法保证系统随后不切换默认路由。不识别则跳过联网。
Future<bool> _wifiConnected() async {
  final interfaces = await NetworkInterface.list();
  return interfaces.any(
    (i) => i.addresses.isNotEmpty && (campusIsIos ? i.name == 'en0' : RegExp(r'^(wlan|wifi)\d+$').hasMatch(i.name)),
  );
}

mixin _Maintenance on _SearchMigration, _TrackerService {
  MangaAutoBackupStore get _backups;
  Future<void> Function(MangaMaintenancePreferences)? get _onMaintenanceChanged;
  Future<bool> Function() get _wifi;
  bool get _background;
  bool Function()? get _isForeground;
  Completer<void>? _maintenanceStop;
  Completer<void>? _maintenanceDone;
  Completer<void>? _networkStop;
  Future<void>? _pausingAutomatic;
  void _cancelWebDav();
  Future<MangaSyncOutcome> _runAutomaticWebDav(bool Function() active);

  void _networkChanged() {
    if (!_http.network.allows(NetworkService.mangaSync)) _cancelWebDav();
    if (!_http.network.allows(NetworkService.mangaAuto)) _stopAutomaticRequests();
  }

  void cancelMaintenance() {
    final stop = _maintenanceStop;
    if (stop != null && !stop.isCompleted) stop.complete();
    _stopAutomaticRequests();
  }

  Future<void> _pauseDownloads() async {
    try {
      await _queue.pauseAutomatic();
    } catch (error, stack) {
      campusLog('[Manga] action=pause_automatic errorType=${error.runtimeType}\n$stack');
    } finally {
      _pausingAutomatic = null;
    }
  }

  void _stopAutomaticRequests() {
    final signal = _networkStop;
    if (signal != null && !signal.isCompleted) signal.complete();
    if (!_closed) _pausingAutomatic ??= _pauseDownloads();
    for (final call in _calls) {
      if (call.automatic != null) call.cancel();
    }
  }

  Future<MangaMaintenancePreferences> runMaintenanceNow({DateTime? deadline, bool Function()? keepGoing}) async {
    if (_closed || _maintenanceDone != null) throw _changed;
    final done = _maintenanceDone = Completer<void>();
    final stop = _maintenanceStop = Completer<void>();
    final network = _networkStop = Completer<void>();
    final timer = deadline == null ? null : Timer(deadline.difference(_clock()), cancelMaintenance);
    bool active() =>
        !_closed &&
        !stop.isCompleted &&
        (keepGoing?.call() ?? true) &&
        (deadline == null || _clock().isBefore(deadline));
    bool canStart() => active() && (deadline == null || deadline.difference(_clock()) >= const Duration(seconds: 6));
    final summary = <String>[];
    Future<bool> attempt(String label, Future<String> Function() action) async {
      try {
        summary.add(await action());
        return true;
      } catch (error, stack) {
        if (active()) {
          campusLog('[Manga] action=maintenance task=$label errorType=${error.runtimeType}\n$stack');
          summary.add('$label失败');
        }
        return false;
      }
    }

    try {
      if (!canStart()) throw _cancelled;
      final prefs = await _gate(_db.maintenancePreferences);
      final now = _clock().toUtc();
      final manual = deadline == null;
      final update = manual ? prefs.autoUpdate : prefs.updateDue(now);
      final track = manual ? prefs.autoTrack : prefs.trackDue(now);
      final backup = manual ? prefs.autoBackup : prefs.backupDue(now);
      final sync = manual ? prefs.autoSyncEnabled : prefs.syncDue(now);
      DateTime? lastUpdate, lastTrack, lastBackup;
      int? cursor;
      bool canUpdate() =>
          !network.isCompleted &&
          _http.network.allows(NetworkService.mangaAuto) &&
          _http.network.allows(NetworkService.mangaRemote);
      var wifi = true;
      bool canSync() =>
          !network.isCompleted &&
          _http.network.allows(NetworkService.mangaAuto) &&
          _http.network.allows(NetworkService.mangaSync);
      if (canStart() && prefs.wifiOnly && (update && canUpdate() || track && _canTrack || sync && canSync())) {
        try {
          wifi = await _wifi().timeout(const Duration(seconds: 2));
        } catch (error, stack) {
          campusLog('[Manga] action=wifi errorType=${error.runtimeType}\n$stack');
          wifi = false;
        }
      }
      if (canStart() && update && canUpdate() && wifi) {
        final ok = await attempt('书架更新', () async {
          bool canDownload() =>
              prefs.autoDownloadNewChapters && (!campusIsIos || !_background && (_isForeground?.call() ?? true));
          final before = canDownload() && await _queue.canPublish() ? await _gate(_db.highestChapterId) : null;
          var remaining = 20;
          Future<void> enqueue(int mangaId) async {
            if (before == null || !canDownload() || remaining == 0 || !canStart() || !canUpdate()) return;
            final ids = await _gate(() => _db.newChapterIds(mangaId, before, limit: remaining));
            if (ids.isEmpty || !canStart() || !canUpdate()) return;
            await _queue.start();
            final quota = await _queue.downloadQuota();
            if (quota.usedBytes +
                    quota.stagingBytes +
                    quota.reservedBytes +
                    MangaDownloadPreferences.headroomBytes +
                    MangaRemoteHttp.pageLimit >
                quota.quotaBytes) {
              return;
            }
            if (!canDownload() || !canStart() || !canUpdate()) return;
            await _queue.enqueueDownloads(ids, automatic: true);
            remaining -= ids.length;
          }

          final result = await _update(
            true,
            null,
            network.future,
            proceed: () => canStart() && canUpdate(),
            onCursor: (id) => cursor = id,
            onUpdated: enqueue,
          );
          return '更新 ${result.updated} 本，失败 ${result.failed} 本';
        });
        if (ok && active() && !network.isCompleted) lastUpdate = _clock().toUtc();
      } else if (update) {
        summary.add('书架更新已跳过');
      }
      if (canStart() && !network.isCompleted && track && _canTrack && wifi) {
        final ok = await attempt('追踪', () async => '已同步 ${await _flush(canStart)} 项追踪');
        if (ok && active() && !network.isCompleted) lastTrack = _clock().toUtc();
      } else if (track) {
        summary.add('追踪已跳过');
      }
      if (canStart() && backup) {
        final ok = await attempt('备份', () async {
          final entry = await _gate(() async {
            final current = await _db.maintenancePreferences();
            if (!current.autoBackup || !canStart()) throw _cancelled;
            return _backups.createVerifiedBackup(_db, keepCount: current.backupKeepCount, keepGoing: active);
          });
          return entry.registrationSummary('已验证私有备份');
        });
        if (ok && active()) lastBackup = _clock().toUtc();
      } else if (backup) {
        summary.add('备份已跳过');
      }
      if (canStart() && sync && canSync() && wifi) {
        await attempt('加密同步', () async {
          final result = await _runAutomaticWebDav(() => active() && canSync());
          if (result.syncedAt != null && result.message.isNotEmpty) return result.message;
          return switch (result.status) {
            MangaSyncStatus.uploaded => '已上传加密快照',
            MangaSyncStatus.upToDate => '加密快照已是最新',
            MangaSyncStatus.conflict => '加密快照冲突，等待处理',
            MangaSyncStatus.idle || MangaSyncStatus.blockedLocalMode => '加密同步已跳过',
            _ => '加密同步失败',
          };
        });
      } else if (sync) {
        summary.add('加密同步已跳过');
      }
      if (!active() || summary.isEmpty) return prefs;
      MangaMaintenancePreferences? saved;
      try {
        await _gate(() async {
          if (!active()) return;
          final result = await _db.recordMaintenanceRun(
            lastUpdateAt: lastUpdate,
            lastTrackAt: lastTrack,
            lastBackupAt: lastBackup,
            updateCursor: cursor,
            lastSummary: summary.join('，'),
          );
          saved = result;
          await _backups.writeSchedule(result);
        });
        if (active() && saved != null) await _onMaintenanceChanged?.call(saved!);
      } catch (error, stack) {
        // 各任务独立提交，排程更新失败也要保留本轮结果并等自动下载收尾。
        final action = saved == null ? 'record' : 'schedule';
        campusLog('[Manga] action=maintenance_$action errorType=${error.runtimeType}\n$stack');
        summary.add(saved == null ? '维护记录和排程未确认' : '排程更新失败');
        var latest = saved ?? prefs;
        try {
          latest = await _gate(_db.maintenancePreferences);
        } catch (readError, readStack) {
          campusLog('[Manga] action=maintenance_readback errorType=${readError.runtimeType}\n$readStack');
        }
        saved = latest.copyWith(lastSummary: summary.join('，'));
      }
      if (active() && deadline != null) await _queue.waitAutomatic(network.future);
      return saved ?? prefs;
    } finally {
      timer?.cancel();
      try {
        if (!active() || network.isCompleted) await _pausingAutomatic;
      } finally {
        _maintenanceDone = null;
        _maintenanceStop = null;
        _networkStop = null;
        done.complete();
      }
    }
  }
}
