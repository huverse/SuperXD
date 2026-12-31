import 'package:superxd/domain/background_task.dart';

/// 仅用于设置已提交、后续排程未确认的无返回值操作。调用方须回读当前设置。
final class MangaScheduleException implements Exception {
  const MangaScheduleException(this.cause);

  final Object cause;

  static Future<void> afterCommit(Future<void> Function() publish) async {
    try {
      await publish();
    } catch (error, stack) {
      Error.throwWithStackTrace(MangaScheduleException(error), stack);
    }
  }
}

final class MangaMaintenancePreferences {
  const MangaMaintenancePreferences({
    this.autoUpdate = false,
    this._updateIntervalHours = 12,
    this.autoDownloadNewChapters = false,
    this.autoBackup = false,
    this._backupIntervalHours = 24,
    this._backupKeepCount = 4,
    this.autoTrack = false,
    this.autoSyncEnabled = false,
    this.lastSyncedAt,
    this.wifiOnly = true,
    this.lastUpdateAt,
    this.lastBackupAt,
    this.lastTrackAt,
    this.lastSummary = '',
  });

  // 与鸿蒙周期延迟任务的两小时下限对齐。
  static const trackInterval = Duration(hours: 2);
  static const updateIntervals = [6, 12, 24, 48];
  static const backupIntervals = [12, 24, 72];

  final bool autoUpdate;
  final int _updateIntervalHours;
  final bool autoDownloadNewChapters;
  final bool autoBackup;
  final int _backupIntervalHours;
  final int _backupKeepCount;
  final bool autoTrack;
  // 仅用于排程快照。执行前仍须核对同步表和安全存储的授权。
  final bool autoSyncEnabled;
  final DateTime? lastSyncedAt;
  final bool wifiOnly;
  final DateTime? lastUpdateAt;
  final DateTime? lastBackupAt;
  final DateTime? lastTrackAt;
  final String lastSummary;

  int get updateIntervalHours => updateIntervals.contains(_updateIntervalHours) ? _updateIntervalHours : 12;
  int get backupIntervalHours => backupIntervals.contains(_backupIntervalHours) ? _backupIntervalHours : 24;
  int get backupKeepCount => _backupKeepCount.clamp(1, 10);

  // 下载只处理本轮更新发现的新章，不能单独唤醒系统。
  bool get enabled => autoUpdate || autoTrack || autoBackup || autoSyncEnabled;
  Duration get _updateInterval => Duration(hours: updateIntervalHours);
  Duration get _backupInterval => Duration(hours: backupIntervalHours);

  static Duration _delay(DateTime now, DateTime? last, Duration interval) {
    if (last == null || last.isAfter(now)) return Duration.zero;
    final remaining = interval - now.difference(last);
    return remaining.isNegative ? Duration.zero : remaining;
  }

  bool updateDue(DateTime now) => autoUpdate && _delay(now, lastUpdateAt, _updateInterval) == Duration.zero;
  bool backupDue(DateTime now) => autoBackup && _delay(now, lastBackupAt, _backupInterval) == Duration.zero;
  bool trackDue(DateTime now) => autoTrack && _delay(now, lastTrackAt, trackInterval) == Duration.zero;
  bool syncDue(DateTime now) => autoSyncEnabled && _delay(now, lastSyncedAt, trackInterval) == Duration.zero;

  BackgroundDemand? toBackgroundDemand({required DateTime now}) {
    BackgroundDemand demand(DateTime? last, Duration interval, {bool network = true}) => BackgroundDemand(
      consumer: BackgroundConsumerId.mangaMaintenance,
      enabled: true,
      interval: interval,
      delay: _delay(now, last, interval),
      requiresNetwork: network,
    );

    final plan = BackgroundSchedulePlan.merge([
      if (autoUpdate) demand(lastUpdateAt, _updateInterval),
      if (autoTrack) demand(lastTrackAt, trackInterval),
      if (autoSyncEnabled) demand(lastSyncedAt, trackInterval),
      if (autoBackup) demand(lastBackupAt, _backupInterval, network: false),
    ]);
    return plan == null
        ? null
        : BackgroundDemand(
            consumer: BackgroundConsumerId.mangaMaintenance,
            enabled: true,
            interval: plan.interval,
            delay: plan.delay,
            requiresNetwork: plan.requiresNetwork,
          );
  }

  MangaMaintenancePreferences copyWith({
    bool? autoUpdate,
    int? updateIntervalHours,
    bool? autoDownloadNewChapters,
    bool? autoBackup,
    int? backupIntervalHours,
    int? backupKeepCount,
    bool? autoTrack,
    bool? wifiOnly,
    DateTime? lastUpdateAt,
    DateTime? lastBackupAt,
    DateTime? lastTrackAt,
    String? lastSummary,
  }) => MangaMaintenancePreferences(
    autoUpdate: autoUpdate ?? this.autoUpdate,
    updateIntervalHours: updateIntervalHours ?? this.updateIntervalHours,
    autoDownloadNewChapters: autoDownloadNewChapters ?? this.autoDownloadNewChapters,
    autoBackup: autoBackup ?? this.autoBackup,
    backupIntervalHours: backupIntervalHours ?? this.backupIntervalHours,
    backupKeepCount: backupKeepCount ?? this.backupKeepCount,
    autoTrack: autoTrack ?? this.autoTrack,
    autoSyncEnabled: autoSyncEnabled,
    lastSyncedAt: lastSyncedAt,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    lastUpdateAt: lastUpdateAt ?? this.lastUpdateAt,
    lastBackupAt: lastBackupAt ?? this.lastBackupAt,
    lastTrackAt: lastTrackAt ?? this.lastTrackAt,
    lastSummary: lastSummary ?? this.lastSummary,
  );

  Map<String, Object> toJson({bool includeSummary = true}) => {
    'autoUpdate': autoUpdate,
    'updateIntervalHours': updateIntervalHours,
    'autoDownloadNewChapters': autoDownloadNewChapters,
    'autoBackup': autoBackup,
    'backupIntervalHours': backupIntervalHours,
    'backupKeepCount': backupKeepCount,
    'autoTrack': autoTrack,
    if (!includeSummary && autoSyncEnabled) 'autoSyncEnabled': true,
    if (!includeSummary && lastSyncedAt != null) 'lastSyncedAt': lastSyncedAt!.toUtc().toIso8601String(),
    'wifiOnly': wifiOnly,
    if (lastUpdateAt != null) 'lastUpdateAt': lastUpdateAt!.toUtc().toIso8601String(),
    if (lastBackupAt != null) 'lastBackupAt': lastBackupAt!.toUtc().toIso8601String(),
    if (lastTrackAt != null) 'lastTrackAt': lastTrackAt!.toUtc().toIso8601String(),
    if (includeSummary) 'lastSummary': lastSummary,
  };

  factory MangaMaintenancePreferences.fromJson(Map<String, Object?> json) {
    DateTime? timestamp(Object? raw) {
      if (raw == null) return null;
      if (raw is String) {
        final instant = DateTime.tryParse(raw);
        if (instant != null && instant.isUtc) return instant;
      }
      throw const FormatException('漫画维护时刻无效');
    }

    return MangaMaintenancePreferences(
      autoUpdate: json['autoUpdate'] as bool? ?? false,
      updateIntervalHours: json['updateIntervalHours'] as int? ?? 12,
      autoDownloadNewChapters: json['autoDownloadNewChapters'] as bool? ?? false,
      autoBackup: json['autoBackup'] as bool? ?? false,
      backupIntervalHours: json['backupIntervalHours'] as int? ?? 24,
      backupKeepCount: json['backupKeepCount'] as int? ?? 4,
      autoTrack: json['autoTrack'] as bool? ?? false,
      autoSyncEnabled: json['autoSyncEnabled'] as bool? ?? false,
      lastSyncedAt: timestamp(json['lastSyncedAt']),
      wifiOnly: json['wifiOnly'] as bool? ?? true,
      lastUpdateAt: timestamp(json['lastUpdateAt']),
      lastBackupAt: timestamp(json['lastBackupAt']),
      lastTrackAt: timestamp(json['lastTrackAt']),
      lastSummary: json['lastSummary'] as String? ?? '',
    );
  }
}

enum MangaBackupWarning { record, schedule }

final class MangaAutoBackupEntry {
  const MangaAutoBackupEntry({
    required this.fileName,
    required this.sha256,
    required this.createdAt,
    required this.bytes,
    required this.mangaCount,
    required this.chapterCount,
    this.warning,
    this.mirrorRegistrationFailed = false,
  });

  final String fileName;
  final String sha256;
  final DateTime createdAt;
  final int bytes;
  final int mangaCount;
  final int chapterCount;

  /// 本次提交后的维护警告，不写入私有备份清单。
  final MangaBackupWarning? warning;

  // 外部登记和维护记录可同时失败。回读列表时，仅仍有待登记绑定的条目保留此标志。
  final bool mirrorRegistrationFailed;

  String registrationSummary(String message) =>
      mirrorRegistrationFailed ? '$message，外部副本登记失败，请核对旧目录后再选回原目录' : message;

  MangaAutoBackupEntry copyWith({MangaBackupWarning? warning, bool? mirrorRegistrationFailed}) => MangaAutoBackupEntry(
    fileName: fileName,
    sha256: sha256,
    createdAt: createdAt,
    bytes: bytes,
    mangaCount: mangaCount,
    chapterCount: chapterCount,
    warning: warning ?? this.warning,
    mirrorRegistrationFailed: mirrorRegistrationFailed ?? this.mirrorRegistrationFailed,
  );
}

final class MangaDailyReading {
  const MangaDailyReading({
    required this.day,
    this.durationMs = 0,
    this.pagesRead = 0,
    this.chaptersCompleted = 0,
    this.sessions = 0,
    this.level = 0,
  });

  final String day;
  final int durationMs;
  final int pagesRead;
  final int chaptersCompleted;
  final int sessions;
  final int level;
}

/// [人工决策-2026-12-31 22:16:33] D8 阅读统计同时展示在架书籍和可见章节汇总。
final class MangaStatsSummary {
  const MangaStatsSummary({
    required this.books,
    required this.finished,
    required this.chapters,
    required this.readChapters,
  });

  final int books;

  /// 至少一章可见且全部可见章节已读，与作品连载状态无关。
  final int finished;
  final int chapters;
  final int readChapters;
}

final class MangaReadingHeatmap {
  const MangaReadingHeatmap({
    required this.days,
    required this.totalDurationMs,
    required this.totalPagesRead,
    required this.totalChaptersCompleted,
    required this.activeDays,
    required this.currentStreak,
    required this.longestStreak,
    required this.generatedDay,
  });

  /// 按校园日历递增，首尾之间的无阅读日期也有一格。
  final List<MangaDailyReading> days;
  final int totalDurationMs;
  final int totalPagesRead;
  final int totalChaptersCompleted;
  final int activeDays;
  final int currentStreak;
  final int longestStreak;
  final String generatedDay;
}
