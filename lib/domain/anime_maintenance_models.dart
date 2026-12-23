import 'package:superxd/domain/background_task.dart';

/// 只有明确未投递才保留待提醒水位。投递已发起但回执丢失时避免重复推送。
enum AnimeNoticeResult { notSent, unknown, sent }

/// 仅在用户打开提醒时申请权限，未授权时保留原设置。
final class AnimeNotificationDenied implements Exception {
  const AnimeNotificationDenied();
}

/// 偏好已经保存，系统排程未确认。
final class AnimeScheduleException implements Exception {
  const AnimeScheduleException([this.cause]);
  final Object? cause;
}

final class AnimeMaintenancePreferences {
  const AnimeMaintenancePreferences({
    this.enabled = false,
    int intervalHours = 12,
    this.wifiOnly = true,
    this.respectQuietHours = true,
    this.lastCheckedAt,
  }) : intervalHours = intervalHours == 6 || intervalHours == 24 ? intervalHours : 12;

  static const intervals = [6, 12, 24];

  final bool enabled;
  final int intervalHours;
  final bool wifiOnly;
  final bool respectQuietHours;
  final DateTime? lastCheckedAt;

  Duration get _interval => Duration(hours: intervalHours);

  Duration _delay(DateTime now) {
    final last = lastCheckedAt;
    if (last == null || last.isAfter(now)) return Duration.zero;
    final remaining = _interval - now.difference(last);
    return remaining.isNegative ? Duration.zero : remaining;
  }

  // 系统周期任务按分钟取整，略早唤醒也执行，避免漏过整个周期。
  bool due(DateTime now) => enabled && _delay(now) <= const Duration(minutes: 1);

  BackgroundDemand? toBackgroundDemand({required DateTime now}) => enabled
      ? BackgroundDemand(
          consumer: BackgroundConsumerId.animeMaintenance,
          enabled: true,
          interval: _interval,
          delay: _delay(now),
          requiresNetwork: true,
        )
      : null;

  AnimeMaintenancePreferences copyWith({
    bool? enabled,
    int? intervalHours,
    bool? wifiOnly,
    bool? respectQuietHours,
    DateTime? lastCheckedAt,
  }) => AnimeMaintenancePreferences(
    enabled: enabled ?? this.enabled,
    intervalHours: intervalHours ?? this.intervalHours,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    respectQuietHours: respectQuietHours ?? this.respectQuietHours,
    lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
  );

  Map<String, Object> toJson() => {
    'enabled': enabled,
    'intervalHours': intervalHours,
    'wifiOnly': wifiOnly,
    'respectQuietHours': respectQuietHours,
    if (lastCheckedAt case final last?) 'lastCheckedAt': last.toUtc().toIso8601String(),
  };

  factory AnimeMaintenancePreferences.fromJson(Map<String, Object?> json) {
    final checked = json['lastCheckedAt'];
    final last = checked is String ? DateTime.tryParse(checked) : null;
    final hours = json['intervalHours'] ?? 12;
    if (hours is! int || !intervals.contains(hours) || checked != null && last?.isUtc != true) {
      throw const FormatException('追番检查时间无效');
    }
    bool preference(String key, bool fallback) => switch (json[key]) {
      final bool value => value,
      null => fallback,
      _ => throw const FormatException('追番提醒设置无效'),
    };
    return AnimeMaintenancePreferences(
      enabled: preference('enabled', false),
      intervalHours: hours,
      wifiOnly: preference('wifiOnly', true),
      respectQuietHours: preference('respectQuietHours', true),
      lastCheckedAt: last,
    );
  }
}
