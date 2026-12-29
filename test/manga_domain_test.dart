import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/background_task.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_tracker_models.dart';

void main() {
  test('历史、更新和日历兼容旧构造，不推测下载资格、封面或周期', () {
    const history = MangaHistoryRecord(
      chapterId: 1, mangaId: 2, title: '样本', chapterName: '第一话', readAt: 1, readDuration: 0,
    );
    expect((history.read, history.favorite, history.offlineReadable), (false, false, false));
    const update = MangaUpdateEntry(mangaId: 2, chapterId: 1, title: '样本', chapterName: '第一话', fetchedAt: 1);
    expect((update.bookmarked, update.lastPageRead, update.downloadable), (false, 0, false));
    expect((update.chapterNumber, update.sourceId, update.sourceName), (-1, '', ''));
    final day = DateTime.utc(2026, 12, 29);
    final entry = MangaUpcomingEntry(mangaId: 2, title: '样本', day: day, nextUpdate: day);
    expect((entry.intervalDays, entry.coverPath, entry.sourceName), (null, null, ''));
  });

  test('更新条件和游标按值判等，分类零和本地源可单独保留或清空', () {
    const empty = MangaUpdateFilter();
    final both = empty.copyWith(categoryId: 0, sourceId: '0');
    expect(empty.isEmpty, isTrue);
    expect(both.copyWith(categoryId: null), const MangaUpdateFilter(sourceId: '0'));
    expect(both.copyWith(sourceId: null), const MangaUpdateFilter(categoryId: 0));
    expect(both.copyWith(categoryId: null, sourceId: null), empty);
    final filters = {
      empty.copyWith(unread: true), empty.copyWith(started: true), empty.copyWith(bookmarked: true),
      empty.copyWith(downloaded: true), empty.copyWith(categoryId: 0), empty.copyWith(sourceId: '0'),
    };
    expect(filters, hasLength(6));
    for (final filter in filters) {
      expect(filter.isEmpty, isFalse);
      expect(filters.contains(filter.copyWith()), isTrue);
    }
    MangaUpdateCursor cursor([int id = 3]) =>
        MangaUpdateCursor(fetchedAt: 1, mangaId: 2, chapterNumber: 4.5, chapterId: id);
    expect({cursor(), cursor(), cursor(4)}, hasLength(2));
  });

  final source = MangaSourceKey(
    runtimeKind: MangaRuntimeKind.https,
    issuerOrInstance: 'synthetic',
    packageId: 'demo',
    stableKey: 'tachidesk',
  );
  test('Mihon 默认源编号与十进制字符串精确往返', () {
    final id = MihonSourceId.computeDefaultId('tachidesk', 'en', 1);
    expect(id.value, 3100117499901280806);
    expect(MihonSourceId.parse(id.decimal), id);
    expect(MihonSourceId.parse('9223372036854775807').decimal, '9223372036854775807');
    expect(MihonSourceId.local.isLocal, isTrue);
    expect(() => MihonSourceId.remote(0), throwsFormatException);
  });
  test('原页和锚点保留章节与版本，拒绝无效坐标和页序', () {
    final chapter = (book: (source: source, bookId: 'book'), chapterId: 'chapter');
    final page = PageRef(chapter: chapter, pageIndex: 2, revision: 'r1');
    final anchor = ReadingAnchor(page: page, x: .4, y: .9, half: PageHalf.right, sequence: 3);
    expect((anchor.pageIndex, anchor.revision, anchor.half), (2, 'r1', PageHalf.right));
    expect(() => ReadingAnchor(page: page, x: 2, y: 0, sequence: 0), throwsFormatException);
    expect(() => PageRef(chapter: chapter, pageIndex: -1, revision: 'r1'), throwsRangeError);
  });
  test('定时解锁缺失时间或访问码未知按锁定处理', () {
    expect(ChapterAccessState.fromCode(0), ChapterAccessState.open);
    expect(ChapterAccessState.fromCode(1), ChapterAccessState.unlocked);
    expect(ChapterAccessState.fromCode(3), ChapterAccessState.locked);
    expect(ChapterAccessState.fromCode(3, unlockAt: DateTime.utc(2027)), ChapterAccessState.scheduled);
    expect(ChapterAccessState.fromCode(99), ChapterAccessState.locked);
  });
  test('功能开关默认开启，Mihon 枚举顺序与冻结基线一致', () {
    expect(featureFlags.singleWhere((item) => item.id == 'toolbox.manga'), same(mangaFlag));
    expect(mangaFlag.fallback, true);
    expect(MangaReadingMode.values.map((mode) => mode.name), [
      'followDefault',
      'ltr',
      'rtl',
      'vertical',
      'webtoon',
      'continuousVertical',
    ]);
    expect(MangaStatus.values.map((status) => status.name), [
      'unknown',
      'ongoing',
      'completed',
      'licensed',
      'publishingFinished',
      'cancelled',
      'onHiatus',
      'dropped',
      'upcoming',
    ]);
    expect(ContentRating.values, [
      ContentRating.everyone,
      ContentRating.teen,
      ContentRating.mature,
      ContentRating.adults,
    ]);
    expect(UpdateStrategy.values, [UpdateStrategy.alwaysUpdate, UpdateStrategy.onlyFetchOnce]);
  });

  test('追踪服务以 syncId 识别，状态码、授权与增强写回能力各自准确', () {
    const names = [
      'MyAnimeList',
      'AniList',
      'Kitsu',
      'Shikimori',
      'Bangumi',
      'Komga',
      'MangaUpdates',
      'Kavita',
      'Suwayomi',
      'Hikka',
      'MangaBaka',
      'Comick',
    ];
    for (final (i, name) in names.indexed) {
      final provider = MangaTrackerProvider.fromSyncId(i + 1)!;
      final id = provider.syncId;
      final direct = const {1, 2, 4, 5, 7, 11}.contains(id);
      final enhanced = const {6, 8, 9}.contains(id);
      expect(provider.displayName, name);
      expect([provider.supportsAuth, provider.supportsSearch, provider.supportsPersonalToken], everyElement(direct));
      expect(provider.supportsOAuthPkce, direct && id != 7);
      expect(provider.supportsEnhancedRemoteSync, enhanced);
      expect(provider.supportsSync, direct || enhanced);
      expect(provider.preservedOnly, const {3, 10, 12}.contains(id));
      expect(provider.unavailableReason.isNotEmpty, provider.preservedOnly);
      expect(provider.supportsPrivate, const {2, 5, 7, 11}.contains(id));
      expect(provider.supportsDates, const {1, 2, 11}.contains(id));
      expect(provider.supportsDecimalChapter, const {2, 7, 11}.contains(id));
      expect(provider.supportsDeleteRemote, isFalse);
      for (final code in provider.statuses.keys) {
        expect(provider.statusCode(provider.statusLabel(code)), code);
      }
    }
    expect(MangaTrackerProvider.fromSyncId(13), isNull);
    expect(MangaTrackerProvider.bangumi.statuses, {1: '想读', 2: '读过', 3: '在读', 4: '搁置', 5: '抛弃'});
    expect(MangaTrackerProvider.mangaBaka.statuses, {1: '在读', 2: '已完成', 3: '暂停', 4: '抛弃', 5: '计划', 6: '重读', 7: '考虑中'});
    expect(MangaTrackerProvider.hikka.statusLabel(0), '在读');
    expect(MangaTrackerProvider.myAnimeList.statusLabel(7), '重读');
    expect(MangaTrackerProvider.komga.statusLabel(1), '未读');
  });

  test('自动维护默认不调度，按最早到期唤醒，有本机备份时放宽网络约束', () {
    const defaults = MangaMaintenancePreferences();
    final now = DateTime.utc(2026, 1, 2, 12);
    expect(defaults.toBackgroundDemand(now: now), isNull);
    expect(defaults.copyWith(autoDownloadNewChapters: true).enabled, isFalse);
    expect(defaults.autoDownloadNewChapters, isFalse);
    expect(defaults.wifiOnly, isTrue);
    expect(defaults.backupKeepCount, 4);
    expect(defaults.copyWith(backupKeepCount: 0).backupKeepCount, 1);
    expect(defaults.copyWith(backupKeepCount: 21).backupKeepCount, 10);
    final online = defaults.copyWith(autoTrack: true, autoUpdate: true, lastTrackAt: now, lastUpdateAt: now);
    expect(online.toBackgroundDemand(now: now)!.requiresNetwork, isTrue);
    final combined = online.copyWith(
      autoBackup: true,
      lastBackupAt: now.subtract(const Duration(hours: 23, minutes: 45)),
      lastSummary: '本机摘要',
    );
    final schedule = combined.toJson(includeSummary: false);
    expect(schedule, isNot(contains('lastSummary')));
    final prefs = MangaMaintenancePreferences.fromJson(schedule);
    final demand = prefs.toBackgroundDemand(now: now)!;
    expect(demand.consumer, BackgroundConsumerId.mangaMaintenance);
    expect(demand.requiresNetwork, isFalse);
    expect(demand.interval, MangaMaintenancePreferences.trackInterval);
    expect(demand.delay, const Duration(minutes: 15));
    expect(prefs.backupDue(now), isFalse);
    expect(prefs.backupDue(now.add(demand.delay)), isTrue);
    expect(prefs.toBackgroundDemand(now: now.add(const Duration(days: 2)))!.delay, Duration.zero);
    expect(() => MangaMaintenancePreferences.fromJson({'lastTrackAt': '2026-01-02T12:00'}), throwsFormatException);
  });

  test('保留负值、零与 64 位极值，JSON 不隐式变成浮点数', () {
    expect(MihonSourceId.computeDefaultId('TachiDesk', 'en', 1).decimal, '3100117499901280806');
    for (final text in ['-9223372036854775808', '9223372036854775807', '-2', '0', '9007199254740993']) {
      final parsed = MihonSourceId.parse(text);
      expect(parsed.toString(), text);
      expect(jsonDecode(jsonEncode(parsed)), text);
      expect(parsed.isLocal, text == '0');
    }
    for (final text in ['-9223372036854775809', '9223372036854775808', '1.0', '+1', ' 1', '0x01', '']) {
      expect(() => MihonSourceId.parse(text), throwsFormatException);
    }
  });

  test('来源按实例隔离，分页结果冻结', () {
    MangaSourceKey key(String instance) => MangaSourceKey(
      runtimeKind: MangaRuntimeKind.https,
      issuerOrInstance: instance,
      packageId: 'demo',
      stableKey: 'tachidesk',
    );
    expect({source, key('synthetic'), key('other')}, hasLength(2));
    expect(() => key('  '), throwsFormatException);
    final list = [source];
    final batch = MangaBatch(items: list, revision: 'r', complete: false, nextCursor: 'n');
    list.clear();
    expect(batch.items, [source]);
    expect(batch.items.clear, throwsUnsupportedError);
    expect((batch.complete, batch.nextCursor), (false, 'n'));
  });

  test('页面租约并发归还只执行一次，等待同一结果并传播错误', () async {
    final pending = Completer<void>();
    var calls = 0;
    final lease = PageLease(
      opaqueHandle: 'token',
      mime: 'image/jpeg',
      length: 42,
      digest: 'digest',
      generation: 1,
      release: () {
        calls++;
        return pending.future;
      },
    );
    final first = lease.close();
    expect(identical(first, lease.close()), isTrue);
    expect(calls, 1);
    final check = expectLater(first, throwsStateError);
    pending.completeError(StateError('synthetic'));
    await check;
    await expectLater(lease.close(), throwsStateError);
    expect(calls, 1);
  });

  test('脚本计划冻结请求头，续跑状态必须是受限的 JSON', () {
    final headers = {'accept': 'text/plain'};
    final plan = MangaHttpPlan(method: 'GET', uri: Uri.https('synthetic.example', '/'), headers: headers);
    headers.clear();
    expect(plan.headers['accept'], 'text/plain');
    expect(plan.headers.clear, throwsUnsupportedError);
    expect(() => MangaHttpPlan(method: 'GET', uri: Uri.http('synthetic.example', '/')), throwsFormatException);
    expect(NeedHttp(plan, '{}').continuation, '{}');
    expect(() => NeedHttp(plan, 'broken'), throwsFormatException);
    expect(() => NeedHttp(plan, jsonEncode('例' * 22000)), throwsFormatException);
    final request = MangaRequest(
      requestId: 'id',
      sessionGeneration: 1,
      authorizationGeneration: 2,
      purpose: MangaPurpose.browse,
      userInitiated: true,
      timeout: Duration.zero,
      cancel: Future.value(),
    );
    expect(request.remaining, Duration.zero);
  });
}
