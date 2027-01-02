import 'dart:io';

import 'package:path/path.dart' as path;

import 'package:superxd/toolbox/leave/leave_client.dart';
import 'package:superxd/toolbox/leave/leave_models.dart';
import 'package:superxd/toolbox/leave/leave_store.dart';
import 'package:superxd/toolbox/leave/leave_vault.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_module.dart';

// 百宝箱「学习通请假」服务：
// 独立管理超星 OA 登录 Cookie（安全存储命名空间 superxd_leave）与本机默认表单/提交记录（toolbox/leave_state.json）。
// 不依赖学习通签到模块（同层隔离），不读取教务账号凭据。
class LeaveService implements ToolboxService {
  LeaveService({
    required this.vault,
    required this.store,
    LeaveClient? client,
  }) : client = client ?? LeaveClient();

  static const serviceId = 'chaoxing_leave';

  final LeaveVault vault;
  final LeaveStore store;
  final LeaveClient client;

  static Future<LeaveService> open(ToolboxServiceContext context) async => LeaveService(
    vault: SecureLeaveVault(),
    store: FileLeaveStore(File(path.join(context.base.path, 'leave_state.json'))),
  );

  Future<LeaveStateData> loadState() => store.load();

  Future<void> saveSettings(LeaveSettings settings) async {
    final current = await store.load();
    await store.save(current.copyWith(settings: settings));
  }

  Future<List<LeaveHistoryRecord>> appendHistory(LeaveHistoryRecord record) async {
    final current = await store.load();
    final updated = [record, ...current.history].take(leaveHistoryLimit).toList();
    await store.save(current.copyWith(history: updated));
    return updated;
  }

  Future<void> clearHistory() async {
    final current = await store.load();
    await store.save(current.copyWith(history: const []));
  }

  Future<void> saveCachedProfile(LeaveSimulationProfile profile) async {
    final current = await store.load();
    await store.save(current.copyWith(cachedProfile: profile));
  }

  @override
  Future<void> close() async {
    client.close();
  }

  @override
  Future<void> clearData() async {
    await vault.deleteAll();
    await store.destroy();
  }
}
