part of 'package:superxd/local/anime_workspace.dart';

const _deletions = 'anime_sync_tombstone';

// 与快照使用相同的稳定顺序。全清水位单独保存，不被大量单删挤出。
Future<void> _trimDeletions(Transaction tx) => tx.execute(
  '''
  DELETE FROM $_deletions WHERE rowid IN (
    SELECT rowid FROM $_deletions WHERE kind<>?
    ORDER BY updated_at DESC, kind, subject_id, episode_id LIMIT -1 OFFSET ?
  )''',
  [AnimeSyncTombstone.clearHistory, AnimeSyncTombstone.limit],
);

void _removeUnlinked(Batch batch, List<String> ids) {
  batch.delete(
    'anime_subject',
    where: '''subject_id IN (${List.filled(ids.length, '?').join(',')}) AND $_localWithoutOtherLinks
      AND NOT EXISTS (SELECT 1 FROM anime_progress WHERE subject_id=anime_subject.subject_id)''',
    whereArgs: ids,
  );
}

Future<void> _deleteFollows(Transaction tx, List<String> ids) async {
  final now = DateTime.now().microsecondsSinceEpoch;
  var changed = false;
  for (var i = 0; i < ids.length; i += 128) {
    final part = ids.skip(i).take(128).toList();
    final rows = await tx.query(
      'anime_follow',
      columns: ['subject_id', 'updated_at'],
      where: 'subject_id IN (${List.filled(part.length, '?').join(',')})',
      whereArgs: part,
    );
    if (rows.isEmpty) continue;
    changed = true;
    final removed = [for (final row in rows) row['subject_id'] as String];
    final batch = tx.batch();
    _markDeleted(batch, rows, now);
    batch.delete(
      'anime_follow',
      where: 'subject_id IN (${List.filled(removed.length, '?').join(',')})',
      whereArgs: removed,
    );
    _removeUnlinked(batch, removed);
    await batch.commit(noResult: true);
  }
  if (changed) await _trimDeletions(tx);
}

// 只记录实际移除的业务编号。旧库无法进入快照的编号不保留，时间回拨时也必须能删除当前版本。
void _markDeleted(Batch batch, List<_Row> rows, int now) {
  final values = <Object>[];
  for (final row in rows) {
    final subject = row['subject_id'] as String;
    final episode = row['episode_id'] as String?;
    if (!AnimeSyncTombstone.isPortableId(subject) || episode != null && !AnimeSyncTombstone.isPortableId(episode)) {
      continue;
    }
    final previous = row['updated_at'] as int;
    values.addAll([
      episode == null ? AnimeSyncTombstone.follow : AnimeSyncTombstone.history,
      subject,
      episode ?? '',
      previous > now ? previous : now,
    ]);
  }
  if (values.isEmpty) return;
  batch.rawInsert('''INSERT OR REPLACE INTO $_deletions(kind, subject_id, episode_id, updated_at)
    VALUES ${List.filled(values.length ~/ 4, '(?,?,?,?)').join(',')}''', values);
}

Future<void> _deleteHistory(Transaction tx, String subjectId, String episodeId) async {
  const where = 'subject_id=? AND episode_id=?';
  final args = [subjectId, episodeId];
  final rows = await tx.query(
    'anime_progress',
    columns: ['subject_id', 'episode_id', 'updated_at'],
    where: where,
    whereArgs: args,
  );
  if (rows.isEmpty) return;
  final batch = tx.batch();
  _markDeleted(batch, rows, DateTime.now().microsecondsSinceEpoch);
  batch.delete('anime_progress', where: where, whereArgs: args);
  _removeUnlinked(batch, [subjectId]);
  await batch.commit(noResult: true);
  await _trimDeletions(tx);
}

// 单删后迟到的进度回调不能复活旧历史。确实更新时只移走对应的单删标记。
Future<bool> _allowAfterDeletion(
  Transaction tx,
  String subjectId,
  DateTime updatedAt, {
  String? episodeId,
  DateTime? lastPlayedAt,
}) async {
  final kind = episodeId == null ? AnimeSyncTombstone.follow : AnimeSyncTombstone.history;
  const exact = 'kind=? AND subject_id=? AND episode_id=?';
  final args = [kind, subjectId, episodeId ?? ''];
  final rows = await tx.query(
    _deletions,
    columns: ['kind', 'updated_at'],
    where: episodeId == null ? exact : "($exact) OR (kind=? AND subject_id='' AND episode_id='')",
    whereArgs: [...args, if (episodeId != null) AnimeSyncTombstone.clearHistory],
  );
  // 单删只允许新的真实播放恢复。全清后仍可同步纯已看状态，不能回填旧播放位置。
  final edited = lastPlayedAt ?? updatedAt;
  if (rows.any((row) => (row['updated_at'] as int) >= edited.microsecondsSinceEpoch)) return false;
  if (rows.any((row) => row['kind'] == kind)) {
    if (episodeId != null && lastPlayedAt == null) return false;
    await tx.delete(_deletions, where: exact, whereArgs: args);
  }
  return true;
}

/// 仅撤销单条删除留下的墓碑；若之后发生过全清历史则拒绝恢复旧记录。
Future<void> _revokeSingleDeletion(
  Transaction tx, {
  required String subjectId,
  required DateTime editedAt,
  String? episodeId,
}) async {
  final kind = episodeId == null ? AnimeSyncTombstone.follow : AnimeSyncTombstone.history;
  const exact = 'kind=? AND subject_id=? AND episode_id=?';
  final args = [kind, subjectId, episodeId ?? ''];
  final rows = await tx.query(
    _deletions,
    columns: ['kind', 'updated_at'],
    where: episodeId == null ? exact : "($exact) OR (kind=? AND subject_id='' AND episode_id='')",
    whereArgs: [...args, if (episodeId != null) AnimeSyncTombstone.clearHistory],
  );
  int? singleAt;
  int? clearAt;
  for (final row in rows) {
    final ts = row['updated_at'] as int;
    if (row['kind'] == kind) {
      singleAt = ts;
    } else if (row['kind'] == AnimeSyncTombstone.clearHistory) {
      clearAt = ts;
    }
  }
  if (clearAt != null) {
    final pivot = singleAt ?? editedAt.microsecondsSinceEpoch;
    if (clearAt >= pivot) throw StateError('历史已清空，无法撤销');
  }
  if (singleAt != null) {
    await tx.delete(_deletions, where: exact, whereArgs: args);
  }
}

// 番单由用户确认重新导入，按本次操作更新。整张卡片不超过 AnimeWatchListShare.maxItems。
Future<Map<String, DateTime>> _reimportFollows(Transaction tx, List<String> ids) async {
  final where = "kind=? AND episode_id='' AND subject_id IN (${List.filled(ids.length, '?').join(',')})";
  final args = [AnimeSyncTombstone.follow, ...ids];
  final rows = await tx.query(_deletions, columns: ['subject_id', 'updated_at'], where: where, whereArgs: args);
  if (rows.isEmpty) return const {};
  await tx.delete(_deletions, where: where, whereArgs: args);
  return {
    for (final row in rows)
      row['subject_id'] as String: DateTime.fromMicrosecondsSinceEpoch(row['updated_at'] as int, isUtc: true),
  };
}

// 空库也要记下主动清空。时钟回拨时保留原水位，未来时间的本机记录按单集删除，
// 避免用一条异常记录抬高整库水位，误删另一端新看的剧集。
Future<void> _markHistoryCleared(Transaction tx) async {
  final now = DateTime.now().microsecondsSinceEpoch;
  final previous = await tx.query(
    _deletions,
    columns: ['updated_at'],
    where: 'kind=?',
    whereArgs: [AnimeSyncTombstone.clearHistory],
  );
  final last = previous.isEmpty ? now : previous.single['updated_at'] as int;
  final watermark = last > now ? last : now;
  await tx.insert(_deletions, {
    'kind': AnimeSyncTombstone.clearHistory,
    'subject_id': '',
    'episode_id': '',
    'updated_at': watermark,
  }, conflictAlgorithm: ConflictAlgorithm.replace);
  await tx.delete(_deletions, where: 'kind=? AND updated_at<=?', whereArgs: [AnimeSyncTombstone.history, watermark]);
  // 正常清空时按 anime_progress_recent 范围查找，避免为时钟回拨额外扫描整张进度表。
  _Row? cursor;
  while (true) {
    final next = cursor == null ? '' : 'AND updated_at<=? AND (updated_at<? OR (subject_id,episode_id)>(?,?))';
    final rows = await tx.rawQuery(
      '''
      SELECT subject_id, episode_id, updated_at FROM anime_progress
      WHERE updated_at>? $next ORDER BY updated_at DESC, subject_id, episode_id LIMIT 128''',
      [
        watermark,
        if (cursor != null) ...[cursor['updated_at'], cursor['updated_at'], cursor['subject_id'], cursor['episode_id']],
      ],
    );
    if (rows.isEmpty) break;
    final batch = tx.batch();
    _markDeleted(batch, rows, watermark);
    if (batch.length > 0) await batch.commit(noResult: true);
    cursor = rows.last;
    if (rows.length < 128) break;
  }
  if (cursor != null) await _trimDeletions(tx);
}
