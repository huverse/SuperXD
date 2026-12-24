import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/local/anime_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory root;
  late AnimeWorkspace workspace;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('anime-tombstones-');
    addTearDown(() => root.delete(recursive: true));
    workspace = await openAnimeWorkspace(root);
    addTearDown(() => workspace.close());
  });

  final old = DateTime.utc(2020);
  Future<Database> audit() async {
    final db = await databaseFactory.openDatabase(
      p.join(root.path, 'toolbox', 'anime', 'anime.db'),
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(db.close);
    return db;
  }

  AnimeFollowRecord follow(String id, {DateTime? updatedAt}) => AnimeFollowRecord(
    subjectId: id,
    subject: AnimeSubject(
      subjectId: id,
      title: '合成星河',
      updatedAt: updatedAt ?? old,
      bangumiId: id.startsWith('bgm:') ? int.parse(id.substring(4)) : null,
    ),
    status: AnimeFollowStatus.watching,
    updatedAt: updatedAt ?? old,
  );
  AnimeWatchProgress progress(String id, String episode, {DateTime? updatedAt}) => AnimeWatchProgress(
    subjectId: id,
    episodeId: episode,
    positionMs: 1000,
    durationMs: 2000,
    updatedAt: updatedAt ?? old,
  );

  test('本机取消追番、单删历史后重开，与旧快照合并只剩未删除的番和集', () async {
    await workspace.saveFollow(follow('bgm:42'));
    await workspace.saveFollow(follow('local:1'));
    await workspace.saveFollow(follow('local:2'));
    await workspace.saveProgress(progress('bgm:42', 'ep:1'));
    await workspace.saveProgress(progress('bgm:42', 'ep:2'));
    await workspace.saveProgress(progress('local:1', 'ep:1'));
    final before = await workspace.readSyncState();
    await workspace.saveFollow(follow('bgm:42').copyWith(status: AnimeFollowStatus.none));
    await workspace.deleteFollow('local:1');
    await workspace.deleteHistory('bgm:42', 'ep:1');
    await expectLater(workspace.commitSyncState(before, before.snapshot, null), throwsStateError);
    await workspace.close();
    workspace = await openAnimeWorkspace(root);
    final local = (await workspace.readSyncState()).snapshot;
    final merged = local.merge(before.snapshot);
    expect(merged.collections, isEmpty);
    expect(merged.localFollows.map((r) => r.subjectId), ['local:2']);
    expect(merged.progress.map((r) => (r.subjectId, r.episodeId)), [('bgm:42', 'ep:2'), ('local:1', 'ep:1')]);
    expect(merged.toJson(), before.snapshot.merge(local).toJson());
  });

  test('迟到写入不能覆盖删除，更新后的追番和同一集只移走各自的墓碑', () async {
    await workspace.saveFollow(follow('local:1'));
    await workspace.saveProgress(progress('local:1', 'ep:1'));
    await workspace.deleteFollow('local:1');
    await workspace.deleteHistory('local:1', 'ep:1');
    final deleted = (await workspace.readSyncState()).snapshot;
    final unfollowed = deleted.tombstones.first.updatedAt;
    final removed = deleted.tombstones.last.updatedAt;
    await expectLater(workspace.saveFollow(follow('local:1', updatedAt: unfollowed)), throwsStateError);
    await workspace.saveProgress(progress('local:1', 'ep:1', updatedAt: removed));
    expect(await workspace.loadSubject('local:1'), isNull);
    expect(await workspace.loadProgress('local:1', 'ep:1'), isNull);
    await workspace.saveFollow(follow('local:1', updatedAt: unfollowed.add(const Duration(microseconds: 1))));
    expect((await workspace.readSyncState()).snapshot.tombstones.single.kind, 'history');
    await workspace.saveProgress(progress('local:1', 'ep:1', updatedAt: removed.add(const Duration(microseconds: 1))));
    final latest = (await workspace.readSyncState()).snapshot;
    expect(latest.tombstones, isEmpty);
    expect(latest.toJson(), latest.merge(deleted).toJson());
  });

  test('全清水位压缩旧单删，时钟回拨只特殊处理未来记录，重建工作区后水位归零', () async {
    final future = DateTime.now().toUtc().add(const Duration(days: 2));
    await workspace.saveProgress(progress('bgm:42', 'ep:1'));
    await workspace.saveProgress(progress('bgm:42', 'ep:2', updatedAt: future));
    await workspace.saveProgress(progress('bgm:42', 'ep:3'));
    final previous = (await workspace.readSyncState()).snapshot;
    await workspace.deleteHistory('bgm:42', 'ep:1');
    await workspace.clearHistory();
    final cleared = (await workspace.readSyncState()).snapshot;
    expect(cleared.tombstones.map((r) => r.episodeId), ['ep:2', '']);
    expect(cleared.historyClearedAt!.isBefore(future), isTrue);
    expect(cleared.merge(previous).progress, isEmpty);
    await workspace.saveProgress(progress('bgm:42', 'ep:1', updatedAt: cleared.historyClearedAt));
    await workspace.saveProgress(progress('bgm:42', 'ep:2', updatedAt: future));
    await workspace.saveProgress(progress('bgm:42', 'ep:3', updatedAt: future.subtract(const Duration(days: 1))));
    expect((await workspace.readSyncState()).snapshot.progress.single.episodeId, 'ep:3');
    await workspace.clearAll();
    expect((await workspace.readSyncState()).snapshot.tombstones, isEmpty);
    await workspace.saveProgress(progress('bgm:42', 'ep:1'));
    expect(await workspace.loadProgress('bgm:42', 'ep:1'), isNotNull);
  });

  test('单删和全清拒绝迟到的已看拉取回写旧位置，单删只允许真正播放后恢复', () async {
    await workspace.saveProgress(progress('bgm:42', 'ep:1'));
    await workspace.deleteHistory('bgm:42', 'ep:1');
    final synced = DateTime.now().toUtc().add(const Duration(days: 1));
    AnimeWatchProgress pulled({DateTime? played}) => AnimeWatchProgress(
      subjectId: 'bgm:42',
      episodeId: 'ep:1',
      completed: true,
      positionMs: played == null ? 0 : 1000,
      durationMs: 2000,
      updatedAt: synced,
      syncedAt: synced,
      lastPlayedAt: played,
    );
    await workspace.saveProgress(pulled(played: old));
    expect(await workspace.listHistory(), isEmpty);
    await workspace.saveProgress(pulled());
    expect((await workspace.readSyncState()).snapshot.tombstones.single.kind, AnimeSyncTombstone.history);
    await workspace.clearHistory();
    await workspace.saveProgress(pulled(played: old));
    expect(await workspace.listHistory(), isEmpty);
    await workspace.saveProgress(pulled());
    expect((await workspace.readSyncState()).snapshot.progress.single.lastPlayedAt, isNull);
    expect(await workspace.listHistory(), isEmpty);
  });

  test('重复取消不产生新墓碑，重新导入番单按新时间恢复', () async {
    final card = AnimeWatchListShare(
      items: const [
        AnimeWatchListItem(title: '合成星河'),
        AnimeWatchListItem(title: '合成山海', bangumiId: 42),
      ],
    );
    expect(await workspace.importWatchList(card), 2);
    final ids = (await workspace.listFollows()).map((r) => r.subjectId).toList();
    await workspace.batchDeleteFollows([...ids, 'local:missing', ...ids]);
    final deleted = (await workspace.readSyncState()).snapshot;
    expect(deleted.tombstones, hasLength(2));
    await workspace.deleteHistory('bgm:42', '不存在');
    await workspace.batchDeleteFollows(ids);
    expect((await workspace.readSyncState()).snapshot.toJson(), deleted.toJson());
    expect(await workspace.importWatchList(card), 2);
    final reimported = (await workspace.readSyncState()).snapshot;
    expect(reimported.tombstones, isEmpty);
    expect(reimported.merge(deleted).toJson(), reimported.toJson());
  });

  test('跨页同一时刻的未来分集保留单删记录，多次清空不回拨已有远端水位', () async {
    final future = DateTime.now().toUtc().add(const Duration(days: 2));
    final watermark = future.subtract(const Duration(hours: 1));
    final seed = AnimeSyncSnapshot(
      tombstones: [AnimeSyncTombstone(kind: AnimeSyncTombstone.clearHistory, updatedAt: watermark)],
      progress: [
        for (var i = 0; i < 270; i++)
          AnimeSyncProgress(
            subjectId: 'bgm:${1 + i ~/ 99}',
            episodeId: 'ep:${i % 99}',
            positionMs: 1,
            durationMs: 2,
            updatedAt: future.add(Duration(seconds: i ~/ 210)),
          ),
      ],
    );
    await workspace.commitSyncState(await workspace.readSyncState(), seed, null);
    await workspace.clearHistory();
    await workspace.clearHistory();
    final cleared = (await workspace.readSyncState()).snapshot;
    expect(cleared.historyClearedAt, watermark);
    expect(cleared.tombstones.length, seed.progress.length + 1);
    expect(cleared.merge(seed).progress, isEmpty);
  });

  test('批删第二批写墓碑失败，第一批追番、手填元数据和全部墓碑同时回滚', () async {
    final seed = AnimeSyncSnapshot(
      localFollows: [
        for (var i = 0; i < 145; i++)
          AnimeSyncLocalFollow(subjectId: 'local:$i', title: '合成$i', status: AnimeSyncStatus.wish, updatedAt: old),
      ],
    );
    await workspace.commitSyncState(await workspace.readSyncState(), seed, null);
    final db = await audit();
    await db.execute('''CREATE TRIGGER stop_batch BEFORE INSERT ON anime_sync_tombstone
      WHEN NEW.subject_id='local:144' BEGIN SELECT RAISE(ABORT, 'fixture'); END''');
    final ids = [for (var i = 0; i < 145; i++) 'local:$i'];
    await expectLater(workspace.batchDeleteFollows(ids), throwsA(isA<DatabaseException>()));
    expect((await workspace.readSyncState()).snapshot.toJson(), seed.toJson());
    await db.execute('DROP TRIGGER stop_batch');
    await workspace.batchDeleteFollows(ids);
    final after = (await workspace.readSyncState()).snapshot;
    expect(after.tombstones.map((r) => r.subjectId), unorderedEquals(ids));
    expect(after.merge(seed).localFollows, isEmpty);
  });

  test('墓碑数量受限，保留全清水位和最近删除，旧库非可移植编号不进入快照', () async {
    await workspace.clearHistory();
    final clearedAt = (await workspace.readSyncState()).snapshot.historyClearedAt;
    final db = await audit();
    await db.execute(
      '''WITH RECURSIVE ids(n) AS (
      SELECT 1 UNION ALL SELECT n+1 FROM ids WHERE n<?
    ) INSERT INTO anime_sync_tombstone(kind,subject_id,episode_id,updated_at)
      SELECT 'follow', 'local:'||n, '', n FROM ids''',
      [AnimeSyncTombstone.limit],
    );
    await workspace.saveFollow(follow('bgm:42'));
    await workspace.deleteFollow('bgm:42');
    const invalid = 'local:old/unsafe';
    await workspace.saveFollow(follow(invalid));
    await workspace.deleteFollow(invalid);
    final snapshot = (await workspace.readSyncState()).snapshot;
    final ids = snapshot.tombstones.map((r) => r.subjectId).toSet();
    expect(ids, hasLength(AnimeSyncTombstone.limit + 1));
    expect(ids, contains('bgm:42'));
    expect(ids, isNot(contains('local:1')));
    expect(ids, isNot(contains(invalid)));
    expect(snapshot.historyClearedAt, clearedAt);
  });
}
