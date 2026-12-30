import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/week.dart';

enum MangaSidecarKeyMode { passphrase, recoveryKey }

final class MangaSidecarInspectReport {
  const MangaSidecarInspectReport({
    required this.meta,
    required this.backupSha256Matches,
    required this.bookSettingCount,
    required this.anchorCount,
    required this.readingDayCount,
    required this.keyMode,
    this.scheduleFailed = false,
  });

  final MangaSidecarMeta meta;
  final bool backupSha256Matches;
  final int bookSettingCount;
  final int anchorCount;
  final int readingDayCount;
  final MangaSidecarKeyMode keyMode;

  /// 仅恢复已提交但后台排程未能更新时设置，预检不触发排程。
  final bool scheduleFailed;

  MangaSidecarInspectReport withScheduleFailure() => MangaSidecarInspectReport(
    meta: meta,
    backupSha256Matches: backupSha256Matches,
    bookSettingCount: bookSettingCount,
    anchorCount: anchorCount,
    readingDayCount: readingDayCount,
    keyMode: keyMode,
    scheduleFailed: true,
  );
}

// 沿用阅读热力图的毫秒精度，level 在本机按合并后的数据重新计算。
typedef MangaReadingDay = MangaDailyReading;

/// 维护偏好只携带非授权字段。自动追踪间隔由客户端固定，读取时不改变本机策略。
final class MangaSafeMaintenancePreferences {
  const MangaSafeMaintenancePreferences({
    required this.wifiOnly,
    required this.backupRetention,
    required this.backupIntervalHours,
    required this.updateIntervalHours,
    required this.autoTrackIntervalHours,
  });

  final bool wifiOnly;
  final int backupRetention;
  final int backupIntervalHours;
  final int updateIntervalHours;
  final int autoTrackIntervalHours;

  factory MangaSafeMaintenancePreferences.fromPreferences(MangaMaintenancePreferences pref) =>
      MangaSafeMaintenancePreferences(
        wifiOnly: pref.wifiOnly,
        backupRetention: pref.backupKeepCount,
        backupIntervalHours: pref.backupIntervalHours,
        updateIntervalHours: pref.updateIntervalHours,
        autoTrackIntervalHours: MangaMaintenancePreferences.trackInterval.inHours,
      );

  Map<String, Object> toJson() => {
    'wifiOnly': wifiOnly,
    'backupRetention': backupRetention,
    'backupIntervalHours': backupIntervalHours,
    'updateIntervalHours': updateIntervalHours,
    'autoTrackIntervalHours': autoTrackIntervalHours,
  };
}

final class MangaSidecarPayload {
  const MangaSidecarPayload({
    this.libraryPref,
    this.readerPref,
    this.bookReaderSettings = const {},
    this.chapterFilterOverrides = const {},
    this.chapterAnchors = const {},
    this.readingDaily = const [],
    this.safeMaintenancePref,
  });

  final MangaLibraryPreferences? libraryPref;
  final MangaReaderPreferences? readerPref;
  final Map<String, MangaBookReaderSettings> bookReaderSettings;

  /// 独立于阅读器设置。缺少书键时保留本机偏好，null 表示明确复位，整数包括显式零。
  final Map<String, int?> chapterFilterOverrides;
  final Map<String, MangaChapterAnchor> chapterAnchors;
  final List<MangaReadingDay> readingDaily;
  final MangaSafeMaintenancePreferences? safeMaintenancePref;

  Map<String, Object> toJson() => {
    if (libraryPref case final pref?) 'libraryPref': pref.toJson(),
    if (readerPref case final pref?) 'readerPref': pref.toJson(),
    'bookReaderSettings': {
      for (final entry in bookReaderSettings.entries)
        entry.key: {
          'viewerFlags': entry.value.viewerFlags,
          'doublePageShift': entry.value.doublePageShift,
          'autoScrollSeconds': entry.value.autoScrollSeconds,
        },
    },
    // 没有筛选改动时保持旧版同步摘要。
    if (chapterFilterOverrides.isNotEmpty) 'chapterFilterOverride': chapterFilterOverrides,
    'chapterAnchors': {
      for (final entry in chapterAnchors.entries)
        entry.key: {
          'pageIndex': entry.value.pageIndex,
          'revision': entry.value.revision,
          'sequence': entry.value.sequence,
          'x': entry.value.x,
          'y': entry.value.y,
          'half': entry.value.half?.name,
        },
    },
    'readingDaily': [
      for (final day in readingDaily)
        {
          'day': day.day,
          'durationMs': day.durationMs,
          'pagesRead': day.pagesRead,
          'chaptersCompleted': day.chaptersCompleted,
          'sessions': day.sessions,
        },
    ],
    if (safeMaintenancePref case final pref?) 'safeMaintenancePref': pref.toJson(),
  };

  factory MangaSidecarPayload.fromJson(Map<String, Object?> json) {
    const invalid = FormatException('漫画侧车内容损坏');
    try {
      int count(Object? value, {int max = 0x1fffffffffffff}) {
        if (value is! int || value < 0 || value > max) throw invalid;
        return value;
      }

      double position(Object? value) {
        if (value is! num || !(value >= 0 && value <= 1)) throw invalid;
        return value.toDouble();
      }

      Map<String, T> entries<T>(String name, T Function(Map<String, Object?>) parse) {
        final data = json[name] as Map<String, Object?>;
        return data.map((key, item) {
          if (key.contains('\u0000') || !key.contains('::')) throw invalid;
          return MapEntry(key, parse(item as Map<String, Object?>));
        });
      }

      Map<String, int?> chapterFilters() {
        if (!json.containsKey('chapterFilterOverride')) return const {};
        final data = json['chapterFilterOverride'] as Map<String, Object?>;
        return data.map((key, item) {
          final separator = key.indexOf('::');
          if (separator < 1 || key.contains('\u0000') || key.contains('::', separator + 2)) throw invalid;
          MihonSourceId.parse(key.substring(0, separator));
          final value = item as int?;
          if (value != null) MangaChapterFilterCodec.decode(value);
          return MapEntry(key, value);
        });
      }

      final daily = json['readingDaily'] as List<Object?>;
      if (daily.length > 366) throw invalid;
      final safe = json['safeMaintenancePref'] as Map<String, Object?>?;
      return MangaSidecarPayload(
        libraryPref: json['libraryPref'] == null
            ? null
            : MangaLibraryPreferences.fromJson(json['libraryPref'] as Map<String, Object?>),
        readerPref: json['readerPref'] == null
            ? null
            : MangaReaderPreferences.fromJson(json['readerPref'] as Map<String, Object?>),
        bookReaderSettings: entries('bookReaderSettings', (item) {
          final seconds = item['autoScrollSeconds'] as int?;
          if (seconds != null && (seconds < 1 || seconds > 120)) throw invalid;
          return MangaBookReaderSettings(
            viewerFlags: item['viewerFlags'] as int,
            doublePageShift: item['doublePageShift'] as bool,
            autoScrollSeconds: seconds,
          );
        }),
        chapterFilterOverrides: chapterFilters(),
        chapterAnchors: entries('chapterAnchors', (item) {
          final revision = item['revision'] as String;
          if (revision.isEmpty || revision.length > 4096 || revision.contains('\u0000')) throw invalid;
          return MangaChapterAnchor(
            pageIndex: count(item['pageIndex'], max: 0x7fffffff),
            revision: revision,
            sequence: count(item['sequence']),
            x: position(item['x']),
            y: position(item['y']),
            half: item['half'] == null ? null : PageHalf.values.byName(item['half'] as String),
          );
        }),
        readingDaily: daily.map((raw) {
          final item = raw as Map<String, Object?>;
          final day = item['day'] as String;
          parseIsoDate(day);
          return MangaDailyReading(
            day: day,
            durationMs: count(item['durationMs']),
            pagesRead: count(item['pagesRead']),
            chaptersCompleted: count(item['chaptersCompleted']),
            sessions: count(item['sessions']),
          );
        }).toList(),
        safeMaintenancePref: safe == null
            ? null
            : MangaSafeMaintenancePreferences(
                wifiOnly: safe['wifiOnly'] as bool,
                backupRetention: count(safe['backupRetention']),
                backupIntervalHours: count(safe['backupIntervalHours']),
                updateIntervalHours: count(safe['updateIntervalHours']),
                autoTrackIntervalHours: count(safe['autoTrackIntervalHours']),
              ),
      );
    } catch (_) {
      throw invalid;
    }
  }
}
