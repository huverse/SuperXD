import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AnimeGatewayWorkspace workspace;
  final time = DateTime.utc(2026, 1, 1);
  setUp(() async {
    final root = await Directory.systemTemp.createTemp('anime-follow-groups-');
    addTearDown(() => root.delete(recursive: true));
    workspace = await openAnimeGatewayWorkspace(root, network: const OnlineNetworkPolicy());
    addTearDown(workspace.close);
  });

  test('手填番原位改名保留编号、分组、分集进度和评价，拒绝无效名及非本机编号', () async {
    final service = AnimeService(workspace: workspace);
    addTearDown(service.close);
    expect(await service.addLocalFollow('合成番.mp4'), isFalse);
    expect(await workspace.listFollows(), isEmpty);
    expect(await service.addLocalFollow('合成星河'), isTrue);
    final old = service.follows.single;
    final id = old.subjectId;
    await workspace.saveFollow(
      old.copyWith(status: AnimeFollowStatus.onHold, customGroup: '春季', score: 9, comment: '合成短评', tags: ['日常']),
    );
    await workspace.saveProgress(
      AnimeWatchProgress(subjectId: id, episodeId: 'ep:main:2', positionMs: 120, updatedAt: time),
    );
    expect(await service.renameLocalFollow(id, 'https://example.test'), isFalse);
    expect(await service.renameLocalFollow(id, '  合成新番  '), isTrue);
    final renamed = service.follows.single;
    expect(renamed.subjectId, id);
    expect(renamed.updatedAt.isAfter(old.updatedAt), isTrue);
    expect(renamed.subject?.displayTitle, '合成新番');
    expect(renamed.status, AnimeFollowStatus.onHold);
    expect(renamed.customGroup, '春季');
    expect(renamed.score, 9);
    expect(renamed.comment, '合成短评');
    expect(renamed.tags, ['日常']);
    expect(service.history.single.subject?.displayTitle, '合成新番');
    expect(service.history.single.positionMs, 120);
    expect(await workspace.listFollows(const AnimeFollowQuery(keyword: '星河')), isEmpty);
    expect((await workspace.readSyncState()).snapshot.localFollows.single.title, '合成新番');
    await workspace.saveFollow(
      AnimeFollowRecord(
        subjectId: 'bgm:1',
        subject: AnimeSubject(subjectId: 'bgm:1', title: '合成', bangumiId: 1, updatedAt: time),
        status: AnimeFollowStatus.watching,
        updatedAt: time,
      ),
    );
    await expectLater(workspace.renameLocalFollow('bgm:1', '合成新番'), throwsStateError);
    await expectLater(workspace.renameLocalFollow('local:missing', '合成新番'), throwsStateError);
  });

  test('分组移动、合并、删除不影响状态时间或评价，恢复保留本机组，精确筛选先于分页', () async {
    final seed = AnimeSyncSnapshot(
      collections: [
        for (var n = 1; n <= 3; n++)
          AnimeSyncCollection(
            subjectId: n,
            updatedAt: time,
            status: AnimeSyncStatus.wish,
            rate: 7,
            comment: '合成短评',
            tags: ['原创'],
            isPrivate: true,
          ),
      ],
    );
    await workspace.commitSyncState(await workspace.readSyncState(), seed);
    await workspace.setFollowCustomGroup('bgm:1', ' 假日 ');
    await workspace.setFollowCustomGroup('bgm:2', '假日长篇');
    expect(await workspace.listCustomGroups(), ['假日', '假日长篇']);
    expect((await workspace.listFollows(const AnimeFollowQuery(customGroup: ''))).single.subjectId, 'bgm:3');
    expect((await workspace.listFollows(const AnimeFollowQuery(customGroup: '假日'))).single.subjectId, 'bgm:1');
    expect(await workspace.listFollows(const AnimeFollowQuery(keyword: '假日')), hasLength(2));
    await workspace.renameCustomGroup('假日长篇', '假日');
    expect(await workspace.listCustomGroups(), ['假日']);
    const query = AnimeFollowQuery(customGroup: '假日', keyword: '原创', offset: 1, limit: 1);
    expect((await workspace.listFollows(query)).single.subjectId, 'bgm:2');
    final state = await workspace.readSyncState();
    expect(state.snapshot.toJson(), seed.toJson());
    await workspace.commitSyncState(state, seed);
    expect((await workspace.listFollows(query)).single.customGroup, '假日');
    await workspace.setFollowCustomGroup('bgm:2', null);
    await workspace.deleteCustomGroup('假日');
    expect(await workspace.listCustomGroups(), isEmpty);
    expect(await workspace.listFollows(const AnimeFollowQuery(keyword: '假日')), isEmpty);
    expect((await workspace.readSyncState()).snapshot.toJson(), seed.toJson());
    await expectLater(workspace.deleteCustomGroup(''), throwsFormatException);
  });

  test('旧数据隔离不改变同键本机行，跨批次替换正常记录，确认后有改动则整批拒绝', () async {
    final seed = AnimeSyncSnapshot(
      localFollows: [
        for (var i = 0; i < 258; i++)
          AnimeSyncLocalFollow(subjectId: 'local:$i', title: '合成$i', updatedAt: time, status: AnimeSyncStatus.wish),
      ],
    );
    await workspace.commitSyncState(await workspace.readSyncState(), seed);
    final bad = (await workspace.loadFollow('local:1'))!.copyWith(tags: ['合成.mp4'], customGroup: '待整理');
    await workspace.saveFollow(bad);
    final before = await workspace.readSyncState();
    expect(before.skippedFollows, {'local:1'});
    expect(before.snapshot.localFollows, hasLength(257));
    expect(AnimeSyncLocalFollow.canExport(bad), isFalse);
    await workspace.setFollowCustomGroup('local:1', '已整理');
    await expectLater(workspace.commitSyncState(before, seed), throwsStateError);
    final next = AnimeSyncSnapshot(localFollows: seed.localFollows.take(2).toList());
    await workspace.commitSyncState(await workspace.readSyncState(), next);
    final retained = await workspace.loadFollow('local:1');
    expect(retained?.customGroup, '已整理');
    expect(retained?.tags, ['合成.mp4']);
    expect((await workspace.readSyncState()).snapshot.localFollows.single.subjectId, 'local:0');
    expect(await workspace.listFollows(), hasLength(2));
  });

  test('批量改组、改状态和取消追番超过 SQLite 单次参数上限，去重并跳过不存在的条目', () async {
    final seed = AnimeSyncSnapshot(
      localFollows: [
        for (var i = 0; i < 1001; i++)
          AnimeSyncLocalFollow(subjectId: 'local:$i', title: '合成$i', updatedAt: time, status: AnimeSyncStatus.wish),
      ],
    );
    await workspace.commitSyncState(await workspace.readSyncState(), seed);
    final ids = ['local:0', 'local:missing', for (final row in seed.localFollows) row.subjectId];
    await workspace.batchUpdateFollows(ids, status: AnimeFollowStatus.watching, customGroup: '周末');
    await workspace.renameCustomGroup('周末', '夏季');
    final rows = await workspace.listFollows(
      const AnimeFollowQuery(customGroup: '夏季', status: AnimeFollowStatus.watching, limit: 1100),
    );
    expect(rows, hasLength(1001));
    expect(rows.every((row) => row.updatedAt.isAfter(time)), isTrue);
    await workspace.deleteCustomGroup('夏季');
    expect(await workspace.listCustomGroups(), isEmpty);
    await workspace.saveProgress(
      AnimeWatchProgress(subjectId: 'local:0', episodeId: 'ep:main:1', updatedAt: time, positionMs: 30),
    );
    await workspace.batchUpdateFollows(['local:1'], status: AnimeFollowStatus.none);
    expect(await workspace.loadFollow('local:1'), isNull);
    await workspace.batchDeleteFollows(ids);
    expect(await workspace.listFollows(), isEmpty);
    expect((await workspace.loadSubject('local:0'))?.title, '合成0');
    expect(await workspace.loadSubject('local:2'), isNull);
    expect((await workspace.listHistory()).single.positionMs, 30);
  });
}
