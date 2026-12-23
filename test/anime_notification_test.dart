import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/device/sync_notifications.dart';
import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/campus_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('鸿蒙追番通知只传更新数，投递失败反馈给调用方', () async {
    debugCampusOsOverride = CampusOs.ohos;
    const reminder = MethodChannel('superxd/course_reminder');
    final calls = <MethodCall>[];
    var allowed = false;
    bool? shown = true;
    messenger.setMockMethodCallHandler(reminder, (call) async {
      calls.add(call);
      if (call.method == 'capability') return {'notifications': allowed};
      if (call.arguments['count'] == 5) throw PlatformException(code: 'ANIME_NOTICE_UNCONFIRMED');
      return shown;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(reminder, null);
      debugCampusOsOverride = null;
    });
    final notices = SyncNotifications();
    expect(await notices.showAnime(0), AnimeNoticeResult.notSent);
    expect(await notices.showAnime(1, keepGoing: () => false), AnimeNoticeResult.notSent);
    expect(calls, isEmpty);
    expect(await notices.showAnime(1), AnimeNoticeResult.notSent);
    expect(calls.single.method, 'capability');
    allowed = true;
    expect(await notices.showAnime(1, keepGoing: () => calls.length == 1), AnimeNoticeResult.notSent);
    expect(calls.map((call) => call.method), ['capability', 'capability']);
    expect(await notices.showAnime(2), AnimeNoticeResult.sent);
    expect(calls.last.method, 'showAnimeNotice');
    expect(calls.last.arguments, {'count': 2});
    shown = false;
    expect(await notices.showAnime(3), AnimeNoticeResult.notSent);
    shown = null;
    expect(await notices.showAnime(4), AnimeNoticeResult.unknown);
    expect(await notices.showAnime(5), AnimeNoticeResult.unknown);
  });

  testWidgets('鸿蒙权限超时后迟到的许可不再投递，投递回执超时只记结果未知', (tester) async {
    debugCampusOsOverride = CampusOs.ohos;
    const reminder = MethodChannel('superxd/course_reminder');
    final permission = Completer<bool>(), receipt = Completer<bool>();
    var attempts = 0;
    messenger.setMockMethodCallHandler(reminder, (call) async {
      if (call.method == 'capability') return {'notifications': await permission.future};
      attempts++;
      return receipt.future;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(reminder, null);
      debugCampusOsOverride = null;
    });
    final notices = SyncNotifications();
    final waiting = notices.showAnime(1);
    await tester.pump(const Duration(seconds: 2));
    expect(await waiting, AnimeNoticeResult.notSent);
    permission.complete(true);
    await tester.pump();
    expect(attempts, 0);
    final submitted = notices.showAnime(2);
    await tester.pump();
    expect(attempts, 1);
    await tester.pump(const Duration(seconds: 2));
    expect(await submitted, AnimeNoticeResult.unknown);
    receipt.complete(true);
    await tester.pump();
    expect(attempts, 1);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    void register() {
      debugDefaultTargetPlatformOverride = platform;
      if (platform == TargetPlatform.android) {
        AndroidFlutterLocalNotificationsPlugin.registerWith();
      } else {
        IOSFlutterLocalNotificationsPlugin.registerWith();
      }
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
      });
    }

    test('${platform.name} 追番通知有独立编号，权限检查期间被抢占不再投递', () async {
      register();
      final shown = <MethodCall>[];
      var enabled = true, checked = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'initialize') return true;
        if (call.method == 'show') {
          shown.add(call);
          return null;
        }
        checked = true;
        return switch (call.method) {
          'areNotificationsEnabled' => enabled,
          'checkPermissions' => {'isEnabled': enabled},
          _ => fail('出现意外的通知操作 ${call.method}'),
        };
      });
      final notices = SyncNotifications();
      expect(await notices.showAnime(1, keepGoing: () => !checked), AnimeNoticeResult.notSent);
      expect(shown, isEmpty);
      expect(await notices.showAnime(3), AnimeNoticeResult.sent);
      final args = shown.single.arguments as Map;
      expect(args['id'], 620001);
      expect(args['title'], '追番更新');
      expect(args['body'], '有 3 部在追番剧更新了');
      expect(args['payload'], animeUpdatesPayload);
      expect(args['payload'], isNot(syncRecordsPayload));
      if (platform == TargetPlatform.android) {
        expect(args['platformSpecifics']['channelId'], 'anime_updates');
      }
      enabled = false;
      expect(await notices.showAnime(4), AnimeNoticeResult.notSent);
      expect(shown, hasLength(1));
    });

    test('${platform.name} 权限查询异常属未发送，投递调用异常属结果未知', () async {
      register();
      var failCheck = true, attempts = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'initialize') return true;
        if (call.method == 'show') {
          attempts++;
          throw PlatformException(code: 'NO_RECEIPT');
        }
        if (failCheck) throw PlatformException(code: 'NO_STATUS');
        return call.method == 'checkPermissions' ? {'isEnabled': true} : true;
      });
      final notices = SyncNotifications();
      expect(await notices.showAnime(1), AnimeNoticeResult.notSent);
      expect(attempts, 0);
      failCheck = false;
      expect(await notices.showAnime(1), AnimeNoticeResult.unknown);
      expect(attempts, 1);
    });
  }
}
