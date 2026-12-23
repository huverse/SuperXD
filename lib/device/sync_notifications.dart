import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'package:superxd/device/campus_notifications.dart';
import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/sync_record.dart';

// 自动同步发现变化时的系统通知（实现 domain 的 SyncNotices，人工决策见 domain/sync_record.dart）：单独一个通知渠道「同步结果」，
// 固定一个编号，新的盖掉旧的、不堆一串；点开进学业页的同步记录（payload syncRecordsPayload，组合根接）。
// 没有通知权限时什么也不做（权限在打开自动同步时申请）；后台同步那份引擎里也能发（插件在后台引擎里同样注册）。
const syncRecordsPayload = 'sync_records';
const animeUpdatesPayload = 'anime_updates';

class SyncNotifications implements SyncNotices {
  SyncNotifications([FlutterLocalNotificationsPlugin? plugin]) : _plugin = plugin ?? FlutterLocalNotificationsPlugin();
  final FlutterLocalNotificationsPlugin _plugin;
  static const _ohosReminder = MethodChannel('superxd/course_reminder');
  // 课前提醒用 610000 起的一段，这里另取一个。
  static const _id = 620000;
  static const _details = NotificationDetails(
    android: AndroidNotificationDetails('sync_result', '同步结果', channelDescription: '自动同步发现课表、成绩有变化时提醒', icon: 'ic_stat_reminder'),
    iOS: DarwinNotificationDetails(),
  );
  static const _animeId = 620001;
  static const _animeDetails = NotificationDetails(
    android: AndroidNotificationDetails('anime_updates', '追番更新', icon: 'ic_stat_reminder'),
    iOS: DarwinNotificationDetails(),
  );

  AndroidFlutterLocalNotificationsPlugin? get _android => _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  IOSFlutterLocalNotificationsPlugin? get _ios => _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();

  @override
  Future<void> show(SyncRecord record) async {
    final notice = syncRecordNotice(record);
    if (notice == null) return;
    if (campusIsOhos) {
      try {
        final shown = await _ohosReminder.invokeMethod<bool>('showSyncNotice', {
          'title': notice.title,
          'body': notice.body,
          'payload': syncRecordsPayload,
        });
        campusLog(shown == true ? '[SyncNotices] action=show changes=${record.changes.length}' : '[SyncNotices] action=show skipped=permission');
      } catch (error, stack) {
        campusLog('[SyncNotices] action=show errorType=${error.runtimeType}\n$stack');
      }
      return;
    }
    if (!await _allowed()) {
      campusLog('[SyncNotices] action=show skipped=permission');
      return;
    }
    await _plugin.show(id: _id, title: notice.title, body: notice.body, notificationDetails: _details, payload: syncRecordsPayload);
    campusLog('[SyncNotices] action=show changes=${record.changes.length}');
  }

  // 只接收本轮有新集的番剧数。系统通知与点击参数均不携带番剧、账号或播放信息。
  Future<AnimeNoticeResult> showAnime(int count, {bool Function()? keepGoing}) async {
    if (count <= 0 || keepGoing?.call() == false) return AnimeNoticeResult.notSent;
    // 分别限时，避免权限检查超时后迟到的回包继续发通知。
    const timeout = Duration(seconds: 1);
    try {
      if (!await _allowed().timeout(timeout)) return AnimeNoticeResult.notSent;
    } catch (error, stack) {
      campusLog('[SyncNotices] action=anime_permission errorType=${error.runtimeType}\n$stack');
      return AnimeNoticeResult.notSent;
    }
    if (keepGoing?.call() == false) return AnimeNoticeResult.notSent;
    try {
      if (campusIsOhos) {
        final shown = await _ohosReminder.invokeMethod<bool>('showAnimeNotice', {'count': count}).timeout(timeout);
        return switch (shown) {
          true => AnimeNoticeResult.sent,
          false => AnimeNoticeResult.notSent,
          null => AnimeNoticeResult.unknown,
        };
      }
      await _plugin.show(
        id: _animeId,
        title: '追番更新',
        body: '有 $count 部在追番剧更新了',
        notificationDetails: _animeDetails,
        payload: animeUpdatesPayload,
      ).timeout(timeout);
      return AnimeNoticeResult.sent;
    } catch (error, stack) {
      campusLog('[SyncNotices] action=show_anime errorType=${error.runtimeType}\n$stack');
      return error is MissingPluginException ? AnimeNoticeResult.notSent : AnimeNoticeResult.unknown;
    }
  }

  Future<bool> _allowed() async {
    if (campusIsOhos) {
      final status = await _ohosReminder.invokeMapMethod<String, Object?>('capability');
      return status?['notifications'] == true;
    }
    await initializeCampusNotifications(_plugin);
    return switch ((_android, _ios)) {
      (final android?, _) => await android.areNotificationsEnabled() ?? false,
      (_, final ios?) => (await ios.checkPermissions())?.isEnabled ?? false,
      _ => false,
    };
  }

  // 打开自动同步时顺带申请通知权限（同课前提醒，只在用户打开时问）；给了返回真。
  @override
  Future<bool> request() async {
    if (campusIsOhos) {
      return await _ohosReminder.invokeMethod<bool>('requestNotifications') ?? false;
    }
    await initializeCampusNotifications(_plugin);
    return await (_android?.requestNotificationsPermission() ?? _ios?.requestPermissions(alert: true, sound: true)) ?? false;
  }
}
