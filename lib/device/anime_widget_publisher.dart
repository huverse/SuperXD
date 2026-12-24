import 'dart:convert';

import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/share_card.dart' show isPublicAnimeLabel;

typedef AnimeWidgetSchedule = ({String title, int weekday, String? time});

/// 桌面只接收显示字段和可选的点名截止时刻。片源、标识和原始分集名称都不发给 FormKit。
final class AnimeWidgetPublisher {
  const AnimeWidgetPublisher();

  static const _channel = MethodChannel('superxd/course_widget');
  static const _timeout = Duration(seconds: 3);
  static const _perDay = 3;

  String _episode(AnimeWatchProgress row) {
    final number = row.episodeNumber;
    if (!number.isFinite || number <= 0 || number > 999999) return '继续观看';
    return '第 ${number == number.truncate() ? number.toInt() : number} 集';
  }

  String _progress(AnimeWatchProgress row) {
    if (row.playbackCompleted) return '已看完';
    if (row.durationMs <= 0) return '观看中';
    final percent =
        (row.positionMs.clamp(0, row.durationMs) / row.durationMs * 100)
            .round();
    return '已看 $percent%';
  }

  Future<void> publish({
    AnimeWatchProgress? recent,
    Iterable<AnimeWidgetSchedule> schedule = const [],
    DateTime? targetUntil,
  }) async {
    if (!campusIsOhos) return;
    final days = List.generate(7, (_) => <Map<String, Object>>[]);
    for (final item in schedule) {
      if (item.weekday < 1 || item.weekday > 7) continue;
      final rows = days[item.weekday - 1];
      final title = item.title.trim();
      if (rows.length >= _perDay || !isPublicAnimeLabel(title, maxLength: 80)) {
        continue;
      }
      final time = item.time ?? '';
      rows.add({
        'weekday': item.weekday,
        'title': title,
        'time': clockMinutes(time) == null ? '待定' : time.padLeft(5, '0'),
      });
    }
    final title = recent?.subject?.displayTitle.trim() ?? '';
    final snapshot = {
      'timeZone': campusTimeZone,
      'targetUntilMs': ?targetUntil?.millisecondsSinceEpoch,
      if (recent != null && isPublicAnimeLabel(title, maxLength: 80)) ...{
        'title': title,
        'episodeLabel': _episode(recent),
        'progressLabel': _progress(recent),
      },
      'items': days.expand((day) => day).toList(),
    };
    try {
      await _channel
          .invokeMethod<void>('publishAnime', {
            'snapshot': jsonEncode(snapshot),
          })
          .timeout(_timeout);
    } on MissingPluginException {
      // 不含 FormKit 的宿主不发布桌面卡片。
    }
  }

  Future<void> clear() => publish();

  /// 冷启动时由原生在发布队列里复核待撤标记，不能覆盖后续已更新的快照。
  Future<void> retryPendingClear() async {
    if (!campusIsOhos) return;
    try {
      await _channel.invokeMethod<void>('retryAnimeClear').timeout(_timeout);
    } on MissingPluginException {
      // 不含 FormKit 的宿主没有需要恢复的快照。
    }
  }

  Future<bool> openFormManager() async {
    if (!campusIsOhos) return false;
    try {
      return await _channel
              .invokeMethod<bool>('openAnimeFormManager')
              .timeout(_timeout) ??
          false;
    } on MissingPluginException {
      return false;
    } catch (error, stack) {
      campusLog(
        '[AnimeWidget] action=open errorType=${error.runtimeType}\n$stack',
      );
      return false;
    }
  }
}
