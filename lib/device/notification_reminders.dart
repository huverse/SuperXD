import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import 'package:superxd/device/campus_notifications.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/course_reminder.dart';

// 课前提醒的系统实现：flutter_local_notifications 定时通知，开机后由插件的接收器重新排定。
// 只管理自己 id 段内的提醒，不调用 cancelAll，避免撤掉下载进度等其他通知。
// 开了状态栏胶囊时改由原生侧 CourseLive.kt 发实时更新（插件不支持），两条路同一时刻只走一条。
class NotificationReminders implements CourseReminderPort {
  NotificationReminders({FlutterLocalNotificationsPlugin? plugin}) : _plugin = plugin ?? FlutterLocalNotificationsPlugin();
  final FlutterLocalNotificationsPlugin _plugin;
  static const _live = MethodChannel('superxd/course_live');
  static const _ohosReminder = MethodChannel('superxd/course_reminder');
  static const _idBase = 610000;
  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'course_reminder',
      '课前提醒',
      channelDescription: '上课前按设置的提前时间提醒',
      importance: Importance.high,
      priority: Priority.high,
      category: AndroidNotificationCategory.reminder,
      icon: 'ic_stat_reminder',
    ),
    // [人工决策-2026-10-26 23:16:31] iOS 的课前提醒是「时间敏感」级别（用户选定）：专注模式与定时推送摘要里照样立即显示、锁屏上停留更久。
    // 要签名描述文件带 time-sensitive 权限（用户的证书带）；没有这项权限时系统按普通级别发，用户也可以在系统设置里给本应用关掉。
    iOS: DarwinNotificationDetails(interruptionLevel: InterruptionLevel.timeSensitive),
  );
  // iOS 每个应用最多挂 64 条待发的本地通知，多排的系统直接丢掉（安排时就按 capability 的 limit 只排这么多）。
  static const _iosPendingLimit = 64;
  // 和同步结果通知共用一份初始化（插件只认最后一次的点按回调，见 campus_notifications.dart）；iOS 启动时不弹通知权限。
  Future<void> _initialize() => initializeCampusNotifications(_plugin);

  AndroidFlutterLocalNotificationsPlugin? get _android => _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  IOSFlutterLocalNotificationsPlugin? get _ios => _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();

  @override
  Future<ReminderCapability> capability() async {
    if (campusIsOhos) {
      final raw = await _ohosReminder.invokeMapMethod<String, Object?>('capability');
      Map<String, Object?>? live;
      try {
        live = await _live.invokeMapMethod<String, Object?>('capability');
      } catch (error, stack) {
        campusLog('[Reminder] action=live_capability errorType=${error.runtimeType}\n$stack');
      }
      return ReminderCapability(
        notifications: raw?['notifications'] == true,
        exact: raw?['exact'] != false,
        live: live?['live'] == true,
        liveAllowed: live?['allowed'] == true,
        liveUnentitled: live?['supported'] == true && live?['entitled'] == false,
        limit: raw?['limit'] is int ? raw!['limit']! as int : 28,
      );
    }
    await _initialize();
    final android = _android, ios = _ios;
    if (android == null && ios == null) return const ReminderCapability(notifications: false, exact: false);
    final live = (await _live.invokeMapMethod<String, bool>('capability'))!;
    return ReminderCapability(
      // iOS 的本地通知本来就准时，没有精确闹钟权限这一说。
      notifications: android != null ? await android.areNotificationsEnabled() ?? false : (await ios!.checkPermissions())?.isEnabled ?? false,
      exact: android != null ? await android.canScheduleExactNotifications() ?? false : true,
      live: live['live']!,
      liveAllowed: live['allowed']!,
      limit: ios != null ? _iosPendingLimit : reminderLimit,
    );
  }

  @override
  Future<bool> requestNotifications() async {
    if (campusIsOhos) return await _ohosReminder.invokeMethod<bool>('requestNotifications') ?? false;
    await _initialize();
    return await (_android?.requestNotificationsPermission() ?? _ios?.requestPermissions(alert: true, sound: true)) ?? false;
  }

  @override
  Future<void> requestExact() async {
    if (campusIsOhos) return;
    await _initialize();
    await _android?.requestExactAlarmsPermission();
  }

  @override
  Future<void> requestLive() => _live.invokeMethod<void>('openSettings');

  // HarmonyOS reminderAgentManager.ReminderRequestCalendar.dateTime 使用设备本地时区：
  // 必须将绝对触发时刻（fireAt UTC）转换为设备本地时间（toLocal()）并同步传绝对时间戳 fireAtMs，
  // 签名一并纳入设备本地时区偏移，确保切换时区后自动重排。
  @visibleForTesting
  static List<Map<String, Object>> buildOhosReminderItems(
    List<PlannedReminder> reminders, {
    DateTime? now,
    int limit = 28,
    DateTime Function(DateTime utc)? toDeviceLocal,
  }) {
    final reference = (now ?? DateTime.now()).toUtc();
    final convert = toDeviceLocal ?? (DateTime dt) => dt.toLocal();
    final desired = reminders.where((reminder) => reminder.fireAt.toUtc().isAfter(reference)).take(limit);
    return [
      for (final reminder in desired)
        () {
          final local = convert(reminder.fireAt.toUtc());
          return <String, Object>{
            'title': reminder.title,
            'body': reminder.body,
            'fireAtMs': reminder.fireAt.toUtc().millisecondsSinceEpoch,
            'year': local.year,
            'month': local.month,
            'day': local.day,
            'hour': local.hour,
            'minute': local.minute,
          };
        }(),
    ];
  }

  @visibleForTesting
  static String buildOhosReminderSignature(List<Map<String, Object>> items, {Duration? localOffset}) => jsonEncode({
    'tzOffsetMin': (localOffset ?? DateTime.now().timeZoneOffset).inMinutes,
    'items': items,
  });

  @override
  Future<void> replace(List<PlannedReminder> reminders, {required bool exact, required bool live}) async {
    if (campusIsOhos) {
      final encoded = buildOhosReminderItems(reminders);
      final signature = buildOhosReminderSignature(encoded);
      try {
        await _ohosReminder.invokeMethod<void>('replace', {'items': encoded, 'signature': signature});
      } on PlatformException catch (error) {
        final count = error.details;
        if (error.code != 'REMINDER_LIMIT' || count is! int || count < 0 || count > encoded.length) rethrow;
        throw ReminderQuotaExceeded(count);
      }
      try {
        await _live.invokeMethod<void>('replace', {
          'items': jsonEncode([
            if (live)
              for (final reminder in reminders.take(28))
                {
                  'key': reminder.occurrence.key,
                  'fireAt': reminder.fireAt.millisecondsSinceEpoch,
                  'start': reminder.occurrence.start.millisecondsSinceEpoch,
                  'end': reminder.occurrence.end.millisecondsSinceEpoch,
                  'title': reminder.title,
                  'before': reminder.body,
                  'during': ['上课中 · 至${formatCampusClock(reminder.occurrence.end)}', if (reminder.occurrence.meeting.place.isNotEmpty) reminder.occurrence.meeting.place].join(' · '),
                },
          ]),
        });
      } catch (_) {
      }
      return;
    }
    await _initialize();
    final now = DateTime.now();
    final desired = live && _ios == null
        ? const <PlannedReminder>[]
        : reminders.where((reminder) => reminder.fireAt.isAfter(now)).take(reminderLimit).toList();
    String stampOf(PlannedReminder reminder) => '${reminder.fireAt.millisecondsSinceEpoch}|${exact ? 1 : 0}';
    final pending = [
      for (final item in await _plugin.pendingNotificationRequests())
        if (item.id >= _idBase && item.id < _idBase + reminderLimit) item,
    ];
    var unchanged = pending.length == desired.length;
    if (unchanged) {
      final byId = {for (final item in pending) item.id: item};
      for (var index = 0; index < desired.length; index++) {
        final existing = byId[_idBase + index], expected = desired[index];
        if (existing == null || existing.title != expected.title || existing.body != expected.body || existing.payload != stampOf(expected)) {
          unchanged = false;
          break;
        }
      }
    }
    if (!unchanged) {
      for (final item in pending) {
        await _plugin.cancel(id: item.id);
      }
    }
    // 钟点在这里按校园时区写好，原生侧不算时区；上课中的正文换成下课时刻，人已在教室也留着地点方便核对。
    await _live.invokeMethod<void>('replace', {
      'items': jsonEncode([
        if (live)
          for (final reminder in reminders.take(reminderLimit))
            {
              'key': reminder.occurrence.key,
              'fireAt': reminder.fireAt.millisecondsSinceEpoch,
              'start': reminder.occurrence.start.millisecondsSinceEpoch,
              'end': reminder.occurrence.end.millisecondsSinceEpoch,
              'title': reminder.title,
              'before': reminder.body,
              'during': ['上课中 · 至${formatCampusClock(reminder.occurrence.end)}', if (reminder.occurrence.meeting.place.isNotEmpty) reminder.occurrence.meeting.place].join(' · '),
            },
      ]),
    });
    // iOS 的实时活动只在打开应用时出现（[人工决策] 见 ios/Runner/CourseBridge.swift），开着胶囊也照常发课前通知；已过提醒时刻、还没下课的那节只进实时活动。
    if (unchanged || live && _ios == null) return;
    final campus = tz.getLocation(campusTimeZone);
    for (final (index, reminder) in desired.indexed) {
      await _plugin.zonedSchedule(
        id: _idBase + index,
        title: reminder.title,
        body: reminder.body,
        scheduledDate: tz.TZDateTime.from(reminder.fireAt, campus),
        notificationDetails: _details,
        payload: stampOf(reminder),
        androidScheduleMode: exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle,
      );
    }
  }
}
