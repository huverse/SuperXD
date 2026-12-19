import 'dart:io';

import 'package:superxd/domain/background_task.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/local/manga_auto_backup.dart';

/// 同一轮的开库、打断与关库归系统任务的 ownership 管理。前台借用时只取消本轮。
final class MangaBackgroundRunner implements BackgroundTaskRunner {
  MangaBackgroundRunner({
    required Directory baseDirectory,
    required this.openWorkspace,
    this.ownsWorkspace = true,
    DateTime Function()? now,
    NetworkPolicy? network,
  }) : _store = MangaAutoBackupStore(baseDirectory),
       _now = now ?? DateTime.now,
       network = network ?? const OnlineNetworkPolicy();

  final MangaAutoBackupStore _store;
  final Future<MangaWorkspacePort> Function() openWorkspace;
  final bool ownsWorkspace;
  final DateTime Function() _now;
  final NetworkPolicy network;
  _MangaWorkspaceOwner? _active;
  bool _running = false;
  int _generation = 0;

  @override
  BackgroundConsumerId get consumer => BackgroundConsumerId.mangaMaintenance;
  @override
  Duration get minimumBudget => const Duration(seconds: 6);

  @override
  void cancel() {
    _generation++;
    _active?.cancel();
  }

  @override
  Future<void> runIfDue({
    required DateTime deadline,
    required bool Function() keepGoing,
    required BackgroundOwnershipCoordinator ownership,
  }) async {
    final generation = _generation;
    bool proceed() => generation == _generation && !ownership.released && keepGoing() && _now().isBefore(deadline);
    bool canStart() => proceed() && deadline.difference(_now()) >= minimumBudget;
    if (_running || !canStart()) return;
    _running = true;
    try {
      // 清单只决定是否值得开库。库内再读一次权威设置，防止沿用已经撤回的授权。
      final prefs = await _store.readSchedule();
      final now = _now();
      final networkDue =
          network.allows(NetworkService.mangaAuto) &&
          (network.allows(NetworkService.mangaRemote) && prefs.updateDue(now) ||
              network.allows(NetworkService.mangaSync) && prefs.syncDue(now) ||
              network.allows(NetworkService.mangaTracker) && prefs.trackDue(now));
      if ((!networkDue && !prefs.backupDue(now)) || !canStart()) return;
      final owner = await ownership.openResource(
        () async => _MangaWorkspaceOwner(await openWorkspace(), ownsWorkspace),
      );
      if (owner == null || !canStart()) return;
      _active = owner;
      owner.running = true;
      try {
        await owner.workspace.runMaintenanceNow(deadline: deadline, keepGoing: proceed);
      } finally {
        owner.running = false;
      }
    } finally {
      _active = null;
      _running = false;
    }
  }
}

final class _MangaWorkspaceOwner implements BackgroundResourceOwner {
  _MangaWorkspaceOwner(this.workspace, this.ownsWorkspace);
  final MangaWorkspacePort workspace;
  final bool ownsWorkspace;

  bool running = false;

  @override
  void cancel() {
    if (!running) return;
    running = false;
    workspace.cancelMaintenance();
  }

  @override
  Future<void> release() async {
    if (ownsWorkspace) await workspace.close();
  }
}
