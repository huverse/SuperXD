import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_chapter_recognition.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_rows.dart';

typedef MangaScannedChapter = ({BackupChapter data, int pageCount, List<String> pageNames});

/// 无组也有一条可匹配的记录。批量联表，避免多次传送同一章节 URL。
void queueChapterScanlators(Batch batch, int mangaId, BackupChapter chapter) {
  final groups = chapterScanlators(chapter);
  if (groups.isEmpty) groups.add('');
  const pageSize = 400;
  for (var start = 0; start < groups.length; start += pageSize) {
    final page = groups.sublist(start, min(start + pageSize, groups.length));
    final values = List.filled(page.length, '(?)').join(',');
    batch.rawInsert(
      '''
      INSERT INTO chapter_scanlator(chapter_id, scanlator)
      WITH groups_to_add(label) AS (VALUES $values)
      SELECT id, label FROM chapter CROSS JOIN groups_to_add
      WHERE manga_id=? AND remote_url=?''',
      [...page, mangaId, chapter.url],
    );
  }
}

/// 每本书单独提交。缺失章节可能是本次扫描受限，保留旧章节及其历史。
/// 返回本次可清理的探测封面候选，调用方还须在事务后核对引用。
Future<String?> saveLocalManga(
  MangaDatabase database, {
  required BackupManga manga,
  required String? coverPath,
  required List<MangaScannedChapter> chapters,
  required bool imported,
}) => database.raw.transaction((tx) async {
  final previous = (await tx.query(
    'manga',
    where: 'source_id=? AND remote_url=?',
    whereArgs: [manga.source.decimal, manga.url],
  )).firstOrNull;
  final now = DateTime.now().toUtc().millisecondsSinceEpoch;
  final oldCover = previous?['cover_path'] as String?;
  final newCover = imported && oldCover != null ? oldCover : coverPath ?? oldCover;
  final row = mangaRow(manga);
  final int mangaId;
  final update = <String, Object?>{};
  if (previous == null) {
    final values = {...row, 'last_updated': now, 'cover_path': coverPath};
    checkMangaRow(values, book: true);
    mangaId = await tx.insert('manga', values);
  } else {
    mangaId = previous['id'] as int;
    // 只覆盖扫描可提供的字段，保留笔记、阅读设置、自定义封面及收藏状态。
    update.addAll({
      'initialized': 1,
      'cover_path': newCover,
      if (manga.title != manga.url || previous['title'] == '') ...{
        'title': manga.title,
        'search_title': mangaSearchTitle(manga.title, mangaRowStrings(previous['alt_titles'])),
      },
      if (manga.artist != null) ...{'artist': manga.artist, 'search_artist': row['search_artist']},
      if (manga.author != null) ...{'author': manga.author, 'search_author': row['search_author']},
      if (manga.genre.isNotEmpty) ...{'genre': row['genre'], 'search_genre': row['search_genre']},
      if (manga.statusInFile != null) 'status': manga.status,
      if (manga.description != null) 'description': manga.description,
      if (manga.language != null) 'language': manga.language,
      if (manga.readingMode != null) 'reading_mode': manga.readingMode,
      if (imported && previous['favorite'] == 0) ...{
        'favorite': 1,
        'favorite_at': now,
        'favorite_modified_at': now ~/ 1000,
      },
    });
    update.removeWhere((key, value) => previous[key] == value);
    if (update.isNotEmpty) checkMangaRow({...previous, ...update}, book: true);
  }
  final positions = imported && previous != null
      ? await _insertPositions(tx, mangaId, chapters)
      : const <String, int>{};
  const pageSize = 32;
  var chaptersChanged = false;
  for (var start = 0; start < chapters.length; start += pageSize) {
    final page = chapters.sublist(start, min(start + pageSize, chapters.length));
    final changed = await _writeChapters(
      tx, mangaId, page, newBook: previous == null, imported: imported, positions: positions,
    );
    if (changed) chaptersChanged = true;
  }
  // 原样重扫不改变书架的更新时间。只修改书目信息时摘要中的章节统计也不变。
  if (previous != null && (update.isNotEmpty || chaptersChanged)) {
    update['last_updated'] = now;
    await tx.update('manga', update, where: 'id=?', whereArgs: [mangaId]);
  }
  if (previous == null || chaptersChanged) await MangaDatabase.recompute(tx, mangaId);
  if (coverPath == null || coverPath == oldCover) return null;
  return newCover == oldCover ? coverPath : oldCover;
});

Future<bool> _writeChapters(
  Transaction tx,
  int mangaId,
  List<MangaScannedChapter> page, {
  required bool newBook,
  required Map<String, int> positions,
  required bool imported,
}) async {
  final existing = <String, Map<String, Object?>>{};
  if (!newBook) {
    final slots = List.filled(page.length, '?').join(',');
    final rows = await tx.query(
      'chapter',
      where: 'manga_id=? AND remote_url IN ($slots)',
      whereArgs: [mangaId, for (final item in page) item.data.url],
    );
    for (final row in rows) {
      existing[row['remote_url'] as String] = row;
    }
  }
  final batch = tx.batch();
  for (final item in page) {
    final chapter = item.data;
    final previous = existing[chapter.url];
    final row = chapterRow(chapter);
    final pages = {'page_count': item.pageCount, 'page_names': jsonEncode(item.pageNames)};
    if (previous == null) {
      if (imported && !newBook) row['source_order'] = positions[chapter.url]!;
      final values = {...row, ...pages, 'manga_id': mangaId};
      checkMangaRow(values);
      batch.insert('chapter', values);
      queueChapterScanlators(batch, mangaId, chapter);
    } else {
      final args = [previous['id']];
      final groupsChanged = row['scanlators'] != '[]' && row['scanlators'] != previous['scanlators'];
      final update = <String, Object?>{
        // 外部归档尚未按需展开。重扫同一文件时保留开章补全的页数和预览。
        if (item.pageCount != 0 || previous['page_count'] == null || chapter.dateUpload != previous['date_upload'])
          ...pages,
        'name': chapter.name,
        if (!imported) 'source_order': chapter.sourceOrder,
        if (chapter.dateUpload > 0) 'date_upload': chapter.dateUpload,
        if (chapter.chapterNumber >= 0) 'chapter_number': chapter.chapterNumber,
        if (chapter.number != null) 'number': chapter.number,
        if (chapter.volume != null) 'volume': chapter.volume,
        if (chapter.language != null) 'language': chapter.language,
        if (groupsChanged) ...{'scanlator': chapter.scanlator, 'scanlators': row['scanlators']},
      };
      // 重扫时只写有变化的列，尤其避免让未改动的章反复更新排序索引。
      update.removeWhere((key, value) => previous[key] == value);
      if (update.isEmpty) continue;
      checkMangaRow({...previous, ...update});
      batch.update('chapter', update, where: 'id=?', whereArgs: args);
      if (groupsChanged) {
        batch.delete('chapter_scanlator', where: 'chapter_id=?', whereArgs: args);
        queueChapterScanlators(batch, mangaId, chapter);
      }
    }
  }
  if (batch.length == 0) return false;
  await batch.commit(noResult: true);
  return true;
}

// 按书归并一次，不能逐章找插入位置。同一批尚未提交的尾章互不可见，会拿到重复序号。
Future<Map<String, int>> _insertPositions(
  Transaction tx,
  int mangaId,
  List<MangaScannedChapter> chapters,
) async {
  // 从备份恢复后补入本地文件的章节已有位置，保留其 ID 与相对次序。
  final pending = {for (final item in chapters) item.data.url: item.data};
  for (final page in mangaChunks(chapters)) {
    final known = await tx.query(
      'chapter',
      columns: ['remote_url'],
      where: 'manga_id=? AND remote_url IN (${mangaSlots(page.length)})',
      whereArgs: [mangaId, for (final item in page) item.data.url],
    );
    for (final row in known) {
      pending.remove(row['remote_url']);
    }
  }
  if (pending.isEmpty) return const {};

  // 仅快照本书的旧章 ID。按原排序分页写回时，游标不能跟着 source_order 移动。
  // 顺序从零重排，避免对备份中的任意 Long 做加法。
  // sqflite_ohos 的 DDL 不传绑定参数，数据写入单独执行。
  await tx.execute('CREATE TEMP TABLE local_chapter_order (id INTEGER NOT NULL)');
  try {
    await tx.execute('''
      INSERT INTO local_chapter_order(id)
      SELECT id FROM chapter WHERE manga_id=? ORDER BY source_order,id
    ''', [mangaId]);
    const pageSize = 100;
    final positions = <String, int>{};
    final incoming = pending.values.iterator;
    var more = incoming.moveNext();
    var cursor = 0;
    var order = 0;
    while (true) {
      final rows = await tx.rawQuery('''
        SELECT p.rowid AS cursor,c.id,c.source_order,c.name,c.remote_url
        FROM local_chapter_order p JOIN chapter c ON c.id=p.id
        WHERE p.rowid>? ORDER BY p.rowid LIMIT ?
      ''', [cursor, pageSize]);
      final batch = tx.batch();
      for (final row in rows) {
        cursor = row['cursor'] as int;
        while (more) {
          final chapter = incoming.current;
          final byName = compareNatural(chapter.name, row['name'] as String);
          if (byName < 0 || (byName == 0 && compareNatural(chapter.url, row['remote_url'] as String) <= 0)) break;
          positions[chapter.url] = order++;
          more = incoming.moveNext();
        }
        if (row['source_order'] != order) {
          batch.update('chapter', {'source_order': order}, where: 'id=?', whereArgs: [row['id']]);
        }
        order++;
      }
      if (batch.length > 0) await batch.commit(noResult: true);
      if (rows.length < pageSize) break;
    }
    while (more) {
      positions[incoming.current.url] = order++;
      more = incoming.moveNext();
    }
    return positions;
  } finally {
    await tx.execute('DROP TABLE local_chapter_order');
  }
}
