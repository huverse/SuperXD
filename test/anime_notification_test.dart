import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/device/sync_notifications.dart';
import 'package:superxd/domain/campus_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('鸿蒙追番通知只传更新数，投递失败反馈给调用方', () async {
    debugCampusOsOverride = CampusOs.ohos;
    const reminder = MethodChannel('superxd/course_reminder');
    final calls = <MethodCall>[];
    var shown = true;
    messenger.setMockMethodCallHandler(reminder, (call) async {
      calls.add(call);
      return shown;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(reminder, null);
      debugCampusOsOverride = null;
    });
    final notices = SyncNotifications();
    await notices.showAnime(0);
    await notices.showAnime(1, keepGoing: () => false);
    expect(calls, isEmpty);
    await notices.showAnime(2);
    expect(calls.single.method, 'showAnimeNotice');
    expect(calls.single.arguments, {'count': 2});
    shown = false;
    await expectLater(notices.showAnime(3), throwsStateError);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    test('${platform.name} 追番通知有独立编号，权限检查期间被抢占不再投递', () async {
      debugDefaultTargetPlatformOverride = platform;
      if (platform == TargetPlatform.android) {
        AndroidFlutterLocalNotificationsPlugin.registerWith();
      } else {
        IOSFlutterLocalNotificationsPlugin.registerWith();
      }
      const channel = MethodChannel('dexterous.com/flutter/local_notifications');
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
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
      });
      final notices = SyncNotifications();
      await notices.showAnime(1, keepGoing: () => !checked);
      expect(shown, isEmpty);
      await notices.showAnime(3);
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
      await expectLater(notices.showAnime(4), throwsStateError);
      expect(shown, hasLength(1));
    });
  }
}
