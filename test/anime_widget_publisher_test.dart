import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/device/anime_widget_publisher.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const publisher = AnimeWidgetPublisher();
  const channel = MethodChannel('superxd/course_widget');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Map<String, Object?> snapshot() => jsonDecode(
    (calls.last.arguments as Map<Object?, Object?>)['snapshot'] as String,
  ) as Map<String, Object?>;
  final empty = {'items': <Object>[], 'timeZone': campusTimeZone};
  final date = DateTime.utc(2026);
  final subject = AnimeSubject(
    subjectId: 'bgm:2',
    bangumiId: 2,
    title: '星空',
    updatedAt: date,
    airWeekday: 3,
  );
  final progress = AnimeWatchProgress(
    subjectId: subject.subjectId,
    subject: subject,
    episodeId: 'ep:1',
    episodeNumber: 1,
    sourceId: 'cookie',
    episodeTitle: 'https://example.test/private',
    roadKey: 'token',
    positionMs: 3000,
    durationMs: 6000,
    updatedAt: date,
  );

  setUp(() {
    debugCampusOsOverride = CampusOs.ohos;
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'openAnimeFormManager' ? true : null;
    });
  });
  tearDown(() {
    debugCampusOsOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('桌面只发送脱敏显示文案，每天最多三条且不猜测未知放送时刻', () async {
    await publisher.publish(
      recent: progress,
      schedule: [
        for (final title in [
          'Cookie: x',
          'TOKEN=x',
          'https://example.test',
          '甲',
          '乙',
          '丙',
          '丁',
        ])
          (title: title, weekday: 3, time: '25:00'),
      ],
    );
    expect(snapshot(), {
      'timeZone': campusTimeZone,
      'title': '星空',
      'episodeLabel': '第 1 集',
      'progressLabel': '已看 50%',
      'items': [
        for (final title in ['甲', '乙', '丙'])
          {'title': title, 'weekday': 3, 'time': '待定'},
      ],
    });
    await publisher.clear();
    expect(snapshot(), empty);
    expect(await publisher.openFormManager(), isTrue);
    expect(calls.map((call) => call.method), [
      'publishAnime',
      'publishAnime',
      'openAnimeFormManager',
    ]);
  });

  test('非鸿蒙与缺失 FormKit 不影响观看', () async {
    for (final platform in [CampusOs.android, CampusOs.ios, CampusOs.other]) {
      debugCampusOsOverride = platform;
      await publisher.publish(recent: progress);
      expect(await publisher.openFormManager(), isFalse);
    }
    expect(calls, isEmpty);
    debugCampusOsOverride = CampusOs.ohos;
    messenger.setMockMethodCallHandler(channel, null);
    await publisher.clear();
    expect(await publisher.openFormManager(), isFalse);
  });

  test('真实工作区追番、排期和历史触发发布，无痕和撤权不泄露快照', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root = await Directory.systemTemp.createTemp('anime-card-');
    addTearDown(() => root.delete(recursive: true));
    final previous = await databaseFactory.getDatabasesPath();
    await databaseFactory.setDatabasesPath('${root.path}/rdb');
    addTearDown(() => databaseFactory.setDatabasesPath(previous));
    final workspace = await openAnimeGatewayWorkspace(
      root,
      network: const OnlineNetworkPolicy(),
      createClient: () => MockClient((request) async {
        expect(request.url.path, '/p1/calendar');
        return http.Response(
          '{"1":[{"subject":{"id":2},"airtime":{"time":"8:30"}}]}',
          200,
        );
      }),
    );
    var enabled = true;
    final service = AnimeService(
      workspace: workspace,
      bindUi: (port) => bindAnimeGatewayUi(port, animeEnabled: () => enabled),
    );
    addTearDown(service.close);
    await workspace.saveProgress(progress);
    expect(await service.load(), isTrue);
    expect(snapshot()['title'], '星空');
    await service.saveFollow(
      AnimeFollowRecord(
        subjectId: subject.subjectId,
        subject: subject,
        status: AnimeFollowStatus.watching,
        updatedAt: date,
      ),
    );
    expect(snapshot()['items'], [
      {'weekday': 3, 'title': '星空', 'time': '待定'},
    ]);
    final updated = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (!updated.isCompleted) updated.complete();
      return null;
    });
    await service.ports.browse!.calendar();
    await updated.future.timeout(const Duration(seconds: 2));
    expect(snapshot()['items'], [
      {'weekday': 1, 'title': '星空', 'time': '08:30'},
    ]);
    await service.deleteHistory(progress);
    expect(snapshot().containsKey('title'), isFalse);
    await service.setIncognito(true);
    expect(snapshot(), empty);
    enabled = false;
    final count = calls.length;
    await service.setIncognito(false);
    expect(await service.ports.openAnimeFormManager!(), isFalse);
    expect(calls.length, count);
  });
}
