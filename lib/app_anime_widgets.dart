import 'dart:async';

import 'package:superxd/application/app_accounts.dart';
import 'package:superxd/application/rollouts.dart';
import 'package:superxd/device/anime_widget_publisher.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/feature_flags.dart';

/// 应用外壳持有。账号与点名到期都可能在灰度配置不变时撤销动漫入口。
/// 同一设备的各工作区共用发布代次，撤卡后旧查询即使赶上重新开放也不能提交。
final class AnimeWidgetLifecycle {
  AnimeWidgetLifecycle({this.features, this.accounts, this.onChange});

  final FeatureGate? features;
  final AppAccounts? accounts;
  final void Function()? onChange;
  static const _publisher = AnimeWidgetPublisher();
  StreamSubscription<void>? _changes;
  Timer? _expiry;
  String? _accountId;
  bool _reviewed = false;
  bool _disposed = false;
  bool _pendingClear = false;
  int _revision = 0;
  int _delivery = 0;

  bool get enabled =>
      !_disposed &&
      accounts?.loaded != false &&
      (features?.isOn(animeFlag) ?? animeFlag.fallback);

  void start() {
    accounts?.addListener(_accountChanged);
    _changes = features?.changes.listen((_) => _review());
    _review(notify: false);
  }

  void _accountChanged() {
    if (!_reviewed || _accountId != accounts?.accountId) _review();
  }

  void resume() => _review(resumed: true);

  void _review({bool notify = true, bool resumed = false}) {
    // 未接入灰度服务的宿主没有可核对的开关，也不应主动改写桌面。
    if (_disposed || features == null) return;
    if (accounts?.loaded != false) {
      _expiry?.cancel();
      if (features case final Rollouts rollouts) {
        final delay = rollouts.nextReview(animeFlag);
        if (delay != null) _expiry = Timer(delay, _review);
      }
      final firstReview = !_reviewed;
      final leftAccount = _accountId != null && _accountId != accounts?.accountId;
      _reviewed = true;
      _accountId = accounts?.accountId;
      if (campusIsOhos) {
        // 账号满天数时，实时判定可能先于定时核对放行发布。退号或失权不能依赖上次的开关值。
        if (leftAccount || !enabled || resumed && _pendingClear) {
          unawaited(_withdraw());
        } else if (firstReview || resumed) {
          // 上一进程可能在 FormKit 更新前退出。只补发原生持久标记仍在的空快照。
          unawaited(_withdraw(recover: true));
        }
      }
    }
    if (notify) onChange?.call();
  }

  Future<void> _withdraw({bool recover = false}) async {
    try {
      if (recover) {
        await _publisher.retryPendingClear();
      } else {
        await clear();
      }
    } catch (error, stack) {
      campusLog(
        '[AnimeWidget] action=clear errorType=${error.runtimeType}\n$stack',
      );
    }
  }

  bool Function() beginPublication() {
    final revision = ++_revision;
    return () => !_disposed && revision == _revision;
  }

  Future<void> clear() async {
    ++_revision;
    final delivery = ++_delivery;
    // 连原生存储都不可用时，仍在本进程保留待撤状态，直到最近一次交付确认。
    _pendingClear = true;
    await _publisher.clear();
    if (delivery == _delivery) _pendingClear = false;
  }

  Future<void> publish(
    AnimeWatchProgress? recent,
    Iterable<AnimeWidgetSchedule> schedule,
  ) async {
    if (_disposed || accounts?.loaded == false) return;
    // 先取截止时刻再核对权限，防止两次读取之间点名过期却发出无期限快照。
    final targetUntil = switch (features) {
      final Rollouts rollouts => rollouts.targetUntil(animeFlag),
      _ => null,
    };
    if (features != null && !enabled) return clear();
    final delivery = ++_delivery;
    // 用户已退出无痕并提交新快照时，恢复前台只交原生队列复核待撤标记。
    // 不能在新快照后面再排一次无条件清空。
    final pending = _pendingClear;
    _pendingClear = false;
    try {
      await _publisher.publish(
        recent: recent,
        schedule: schedule,
        targetUntil: targetUntil,
      );
    } catch (_) {
      if (delivery == _delivery) _pendingClear = pending;
      rethrow;
    }
  }

  void dispose() {
    _disposed = true;
    _expiry?.cancel();
    accounts?.removeListener(_accountChanged);
    unawaited(_changes?.cancel());
  }
}
