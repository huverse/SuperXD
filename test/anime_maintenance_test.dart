import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/background_task.dart';
import 'package:superxd/domain/course_occurrence.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/gateway/anime/anime_background_runner.dart';
import 'package:superxd/local/anime_maintenance_store.dart';
import 'package:superxd/local/anime_workspace.dart';

class _Scope implements BackgroundOwnershipCoordinator {
  BackgroundResourceOwner? resource;
  @override
  bool released = false;
  @override
  Future<T?> openResource<T extends BackgroundResourceOwner>(Future<T> Function() open) async {
    final owner = await open();
    resource = owner;
    return owner;
  }

  @override
  Future<void> release() async {
    released = true;
    resource?.cancel();
    await resource?.release();
  }
}

class _Network implements NetworkPolicy {
  NetworkService? denied;
  @override
  bool allows(NetworkService service) => service != denied;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  const enabled = AnimeMaintenancePreferences(enabled: true);
  late Directory root;
  late AnimeMaintenanceStore store;
  late AnimeWorkspace workspace;
  late _Network network;
  late DateTime now;
  late bool gate, wifi;
  late CampusTimetable timetable;
  late int calendars;
  late String? airTime;
  final notices = <int>[];
  final requests = <String>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('anime-maintenance-');
    addTearDown(() => root.delete(recursive: true));
    store = AnimeMaintenanceStore(root);
    workspace = await openAnimeWorkspace(root);
    addTearDown(workspace.close);
    network = _Network();
    gate = wifi = true;
    calendars = 0;
    airTime = '00:00';
    notices.clear();
    requests.clear();
    timetable = const CampusTimetable([]);
    now = DateTime.utc(2026, 12, 23, 4);
    for (final key in ['bgm:1', 'bgm:2', 'local:3', 'bgm:4']) {
      await workspace.saveFollow(
        AnimeFollowRecord(
          subjectId: key,
          updatedAt: now,
          status: key == 'bgm:4' ? AnimeFollowStatus.none : AnimeFollowStatus.watching,
        ),
      );
    }
  });

  Future<void> run({
    Future<void> Function()? during,
    List<Uri>? destinations,
    Future<AnimeNoticeResult> Function(bool Function() current)? deliver,
    int seconds = 30,
  }) async {
    final scope = _Scope();
    final runner = AnimeBackgroundRunner(
      support: root,
      network: network,
      now: () => now,
      enabled: () => gate,
      timetable: () async => timetable,
      onWifi: () async => wifi,
      notify: (count, {keepGoing}) async {
        expect(keepGoing!(), isTrue);
        if (deliver != null) return deliver(keepGoing);
        notices.add(count);
        return AnimeNoticeResult.sent;
      },
      client: MockClient((request) async {
        destinations?.add(request.url);
        if (request.url.path == '/p1/calendar') {
          calendars++;
          return http.Response(
            jsonEncode({
              for (final weekday in [3, 4])
                '$weekday': [
                  for (final id in [1, 2])
                    {
                      'subject': {'id': id},
                      'air_time': airTime,
                    },
                ],
            }),
            200,
          );
        }
        expect(request.url.path, '/v0/episodes');
        expect(request.headers.containsKey('authorization'), isFalse);
        final id = request.url.queryParameters['subject_id']!;
        requests.add(id);
        await during?.call();
        return http.Response(
          jsonEncode({
            'data': [
              {'id': 1, 'type': 0, 'airdate': '2026-12-23'},
              {'id': 2, 'type': 0, 'airdate': '2026-12-24'},
              {'id': 3, 'type': 0, 'airdate': '2026-02-30'},
              {'id': 4, 'type': 1, 'airdate': '2026-12-25'},
            ],
          }),
          200,
        );
      }),
    );
    try {
      await runner.runIfDue(
        deadline: now.add(Duration(seconds: seconds)),
        keepGoing: () => true,
        ownership: scope,
      );
    } finally {
      await scope.release();
    }
  }

  test('后台在分集与日历之间复核手选，同模式清空 pin 也立即停止旧轮', () async {
    await store.save(enabled);
    await workspace.saveSettings(const AnimeSettings(
      bangumiHostMode: AnimeBangumiHostMode.mainlandFirst,
      bangumiPinnedApiCandidate: BangumiCandidate.custom,
      bangumiMirror: 'https://example.org',
    ));
    final destinations = <Uri>[];
    await run(destinations: destinations, during: () async {
      final settings = await workspace.loadSettings();
      await workspace.saveSettings(settings.copyWith(bangumiPinnedApiCandidate: ''));
    });
    expect(destinations.single.host, 'example.org');
    expect(calendars, 0);
    expect((await store.read()).lastCheckedAt, isNull);
  });

  test('仅官方后台即使保留镜像和中继手选也只访问官方分集与日历', () async {
    await store.save(enabled);
    await workspace.saveSettings(const AnimeSettings(
      bangumiHostMode: AnimeBangumiHostMode.official,
      bangumiMirror: 'https://example.org',
      bangumiPinnedApiCandidate: BangumiCandidate.custom,
      bangumiPinnedCoverCandidate: BangumiCandidate.wsrv,
      coverRelayEnabled: true, coverRelayConsentGiven: true,
    ));
    final destinations = <Uri>[];
    await run(destinations: destinations);
    expect(destinations.map((uri) => uri.host), ['api.bgm.tv', 'next.bgm.tv', 'api.bgm.tv']);
  });

  test('旧设置把中继当作镜像时，后台丢弃失效地址并保留仅官方模式', () async {
    await store.save(enabled);
    await workspace.saveSettings(const AnimeSettings(
      bangumiHostMode: AnimeBangumiHostMode.official,
      bangumiMirror: 'https://wsrv.nl',
      bangumiPinnedApiCandidate: BangumiCandidate.custom,
    ));
    final destinations = <Uri>[];
    await run(destinations: destinations);
    expect(destinations.map((uri) => uri.host), ['api.bgm.tv', 'next.bgm.tv', 'api.bgm.tv']);
  });

  test('只查在追正片，首次建基线，校园日界后汇总且不重复', () async {
    await store.save(enabled);
    await run();
    expect(notices, isEmpty);
    expect(requests, ['1', '2']);
    await run();
    expect(requests, hasLength(2));
    now = now.add(const Duration(hours: 12));
    await run();
    expect(notices, [2]);
    await store.save(enabled.copyWith(intervalHours: 6));
    expect((await store.read()).lastCheckedAt, now);
    now = now.add(const Duration(days: 1));
    await run();
    expect(notices, [2]);
  });

  test('同日播出时刻前不推进，播后才汇总，一轮最多一次放送表', () async {
    await store.save(enabled.copyWith(intervalHours: 6));
    await run();
    airTime = '23:00';
    now = DateTime.utc(2026, 12, 24, 9);
    await run();
    expect(notices, isEmpty);
    expect(calendars, 2);
    now = now.add(const Duration(hours: 6));
    await run();
    expect(notices, [2]);
    expect(calendars, 3);
  });

  test('缺少明确时刻的当日分集留到校园次日才提醒', () async {
    await store.save(enabled);
    await run();
    airTime = null;
    now = now.add(const Duration(hours: 12));
    await run();
    expect(notices, isEmpty);
    now = now.add(const Duration(days: 1));
    await run();
    expect(notices, [2]);
  });

  test('默认关闭、时间不足、联网策略、灰度、无线和课间安静期都不访问上游', () async {
    await run();
    await store.save(enabled);
    await run(seconds: 1);
    for (final service in [NetworkService.animeAuto, NetworkService.animeBrowse]) {
      network.denied = service;
      await run();
    }
    network.denied = null;
    gate = false;
    await run();
    gate = true;
    wifi = false;
    await run();
    wifi = true;
    timetable = CampusTimetable([
      CourseOccurrence(
        date: '2026-12-23',
        start: now.add(const Duration(minutes: 5)),
        end: now.add(const Duration(hours: 1)),
        course: CourseRecord(
          courseCode: '',
          courseName: '',
          sectionId: '',
          credit: null,
          teacherName: '',
          meetings: [],
        ),
        meeting: CourseMeeting(weekday: 3, periodStart: 1, periodEnd: 2, place: '', weeks: [1]),
      ),
    ]);
    await run();
    expect(requests, isEmpty);
    expect((await store.read()).lastCheckedAt, isNull);
    await store.save(enabled.copyWith(respectQuietHours: false));
    await run();
    expect(requests, hasLength(2));
  });

  test('慢请求保留收尾时间并提交已完成项，下一轮从未完成项接续', () async {
    await store.save(enabled);
    final delayed = Completer<void>();
    await run(
      seconds: 5,
      during: () async {
        if (requests.length == 1) {
          now = now.add(const Duration(milliseconds: 2800));
        } else {
          await delayed.future;
        }
      },
    );
    delayed.complete();
    final saved = await store.snapshot();
    expect(saved.cursor, 'bgm:1');
    expect(saved.aired.keys, ['bgm:1']);
    now = now.add(const Duration(hours: 12));
    await run();
    expect(requests, ['1', '2', '2']);
    expect((await store.snapshot()).cursor, isEmpty);
  });

  test('检查中清空动漫数据不得复活或继续请求', () async {
    await store.save(enabled);
    await run(during: workspace.clearAll);
    expect((await store.read()).enabled, isFalse);
    expect(requests, ['1']);
    expect(notices, isEmpty);
  });

  test('检查首部时另一入口退追次部，旧页停止查放送表、后续番剧与提醒', () async {
    await store.save(enabled);
    await run();
    final old = await store.snapshot();
    now = now.add(const Duration(hours: 12));
    requests.clear();
    await run(during: () => workspace.deleteFollow('bgm:2'));
    expect(requests, ['1']);
    expect(calendars, 1);
    expect(notices, isEmpty);
    expect((await store.snapshot()).revision, old.revision);
    await run();
    expect(requests, ['1', '1']);
    expect(notices, [1]);
  });

  test('改追番状态、导入番单与同步恢复使旧分页失效，普通偏好写入不影响', () async {
    final other = await openAnimeWorkspace(root);
    addTearDown(other.close);
    final before = await workspace.watchingBangumiPage('', 12);
    await other.saveSettings(const AnimeSettings());
    expect(before.current(), isTrue);
    await other.saveFollow(AnimeFollowRecord(subjectId: 'bgm:1', status: AnimeFollowStatus.watched, updatedAt: now));
    expect(before.current(), isFalse);
    final changed = await workspace.watchingBangumiPage('', 12);
    expect(changed.keys, ['bgm:2']);
    await other.importWatchList(AnimeWatchListShare(items: const [AnimeWatchListItem(title: '合成番', bangumiId: 3)]));
    expect(changed.current(), isFalse);
    final imported = await workspace.watchingBangumiPage('', 12);
    expect(imported.keys, ['bgm:2', 'bgm:3']);
    await other.commitSyncState(await other.readSyncState(), AnimeSyncSnapshot(), null);
    expect(imported.current(), isFalse);
    expect((await workspace.watchingBangumiPage('', 12)).keys, isEmpty);
  });

  test('等通知权限时退追，旧页不投递、不提交，下一轮只提醒在看条目', () async {
    await store.save(enabled);
    await run();
    final old = await store.snapshot();
    now = now.add(const Duration(hours: 12));
    await run(
      deliver: (current) async {
        await workspace.deleteFollow('bgm:1');
        expect(current(), isFalse);
        return AnimeNoticeResult.notSent;
      },
    );
    expect((await store.snapshot()).revision, old.revision);
    await run();
    expect(notices, [1]);
  });

  test('通知权限检查被抢占时不推进水位和检查时间，下次补发一次', () async {
    await store.save(enabled);
    await run();
    final old = await store.snapshot();
    now = now.add(const Duration(hours: 12));
    await run(
      deliver: (current) async {
        gate = false;
        expect(current(), isFalse);
        return AnimeNoticeResult.notSent;
      },
    );
    final stopped = await store.snapshot();
    expect(stopped.aired, old.aired);
    expect(stopped.preferences.lastCheckedAt, old.preferences.lastCheckedAt);
    expect(stopped.revision, old.revision);
    gate = true;
    await run();
    now = now.add(const Duration(hours: 12));
    await run();
    expect(notices, [2]);
  });

  test('通知已发起后任务被叫停且回执未知，保留水位避免重发', () async {
    await store.save(enabled);
    await run();
    final old = await store.snapshot();
    now = now.add(const Duration(hours: 12));
    await run(
      deliver: (current) async {
        gate = false;
        return AnimeNoticeResult.unknown;
      },
    );
    final saved = await store.snapshot();
    expect(saved.aired['bgm:1'], greaterThan(old.aired['bgm:1']!));
    expect(saved.preferences.lastCheckedAt, now);
    gate = true;
    now = now.add(const Duration(hours: 12));
    await run();
    expect(notices, isEmpty);
  });

  test('在途撤权不提交水位，恢复后仍可检查', () async {
    await store.save(enabled);
    await run(
      during: () async {
        gate = false;
      },
    );
    expect((await store.read()).lastCheckedAt, isNull);
    gate = true;
    await run();
    expect((await store.read()).lastCheckedAt, now);
  });

  test('自选镜像分集响应在途时切回仅官方，丢弃旧结果不写水位也不提醒', () async {
    await workspace.saveSettings(
      const AnimeSettings(bangumiHostMode: AnimeBangumiHostMode.apiFirst, bangumiMirror: 'https://mirror.example.org'),
    );
    await store.save(enabled);
    final old = await store.snapshot();
    final mirrorHosts = <Uri>[];
    await run(
      destinations: mirrorHosts,
      during: () async {
        if (requests.length == 1) {
          await workspace.saveSettings(const AnimeSettings(bangumiHostMode: AnimeBangumiHostMode.official));
        }
      },
    );
    expect(mirrorHosts.first.host, 'mirror.example.org');
    final afterSwitch = await store.snapshot();
    expect(afterSwitch.aired, old.aired);
    expect(afterSwitch.revision, old.revision);
    expect(notices, isEmpty);

    // 未再切换配置时，官方线路正常提交一次。
    requests.clear();
    mirrorHosts.clear();
    await run(destinations: mirrorHosts);
    expect(mirrorHosts.every((uri) => uri.host == 'api.bgm.tv' || uri.host == 'next.bgm.tv'), isTrue);
    final committed = await store.snapshot();
    expect(committed.aired['bgm:1'], isNotNull);
    expect(committed.revision, isNot(old.revision));
  });
}
