// [人工决策-2026-12-18 17:20:23] 7C 教务与漫画共用一个系统周期任务和交接入口，各自判定是否启用和到期。
// [人工决策-2026-12-23 19:05:06] D8 为动漫维护预留同一调度入口，教务仍最先执行。
enum BackgroundConsumerId { eduAutoSync, mangaMaintenance, animeMaintenance }

class BackgroundDemand {
  const BackgroundDemand({
    required this.consumer,
    required this.enabled,
    required this.interval,
    required this.delay,
    required this.requiresNetwork,
  });

  final BackgroundConsumerId consumer;
  final bool enabled;
  final Duration interval;
  final Duration delay;
  final bool requiresNetwork;
}

class BackgroundSchedulePlan {
  const BackgroundSchedulePlan._(this.interval, this.delay, this.requiresNetwork);

  final Duration interval;
  final Duration delay;
  // 有本地任务可做时，联网的消费者自行判断网络可用性。
  final bool requiresNetwork;

  static BackgroundSchedulePlan? merge(Iterable<BackgroundDemand> demands) {
    BackgroundSchedulePlan? plan;
    for (final demand in demands) {
      if (!demand.enabled) continue;
      if (demand.interval <= Duration.zero) throw ArgumentError.value(demand.interval, 'interval');
      final delay = demand.delay.isNegative ? Duration.zero : demand.delay;
      plan = BackgroundSchedulePlan._(
        plan == null || demand.interval < plan.interval ? demand.interval : plan.interval,
        plan == null || delay < plan.delay ? delay : plan.delay,
        demand.requiresNetwork && (plan?.requiresNetwork ?? true),
      );
    }
    return plan;
  }
}

// 一轮任务持有的连接或句柄。cancel 立即打断在途操作，release 等待落盘和关库，失败交给协调器。
abstract interface class BackgroundResourceOwner {
  void cancel();
  Future<void> release();
}

abstract interface class BackgroundOwnershipCoordinator {
  bool get released;

  // 先登记再打开。索回后不再开新连接，打开到一半的连接仍由协调器收回。
  Future<T?> openResource<T extends BackgroundResourceOwner>(Future<T> Function() open);
  Future<void> release();
}

// runIfDue 自行检查启用状态、到期时间和授权。每次提交前都要核对 keepGoing，不能把上轮能力带进下一轮。
abstract interface class BackgroundTaskRunner {
  BackgroundConsumerId get consumer;
  Duration get minimumBudget;
  Future<void> runIfDue({
    required DateTime deadline,
    required bool Function() keepGoing,
    required BackgroundOwnershipCoordinator ownership,
  });
  void cancel();
}

/// 支持本机任务的系统适配器按合并结果决定是否要求网络。
abstract interface class BackgroundPlanScheduler {
  Future<void> schedulePlan(BackgroundSchedulePlan plan);
}
