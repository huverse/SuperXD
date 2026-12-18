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
  const pageSize = 32;
  var chaptersChanged = false;
  for (var start = 0; start < chapters.length; start += pageSize) {
    final page = chapters.sublist(start, min(start + pageSize, chapters.length));
    final changed = await _writeChapters(tx, mangaId, page, newBook: previous == null, imported: imported);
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
      if (imported && !newBook) row['source_order'] = await _insertPosition(tx, mangaId, chapter);
      final values = {...row, ...pages, 'manga_id': mangaId};
      checkMangaRow(values);
      batch.insert('chapter', values);
      queueChapterScanlators(batch, mangaId, chapter);
    } else {
      final args = [previous['id']];
      final groupsChanged = row['scanlators'] != '[]' && row['scanlators'] != previous['scanlators'];
      final update = <String, Object?>{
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

// 单章导入不重读既有归档，按源顺序分页，找到插入位置即停止。
Future<int> _insertPosition(Transaction tx, int mangaId, BackupChapter chapter) async {
  // 恢复的 source_order 来自外部 Long。保留最大值，避免 SQL 溢出转浮点。
  const last = 0x7fffffffffffffff;
  const pageSize = 100;
  int? order;
  int? id;
  while (true) {
    final rows = await tx.query(
      'chapter',
      columns: ['id', 'source_order', 'name', 'remote_url'],
      where: order == null ? 'manga_id=?' : 'manga_id=? AND (source_order,id) > (?,?)',
      whereArgs: [
        mangaId,
        if (order != null) ...[order, id],
      ],
      orderBy: 'source_order,id',
      limit: pageSize,
    );
    for (final row in rows) {
      order = row['source_order'] as int;
      id = row['id'] as int;
      final byName = compareNatural(chapter.name, row['name'] as String);
      if (byName > 0 || (byName == 0 && compareNatural(chapter.url, row['remote_url'] as String) > 0)) {
        await tx.rawUpdate(
          '''
          UPDATE chapter SET source_order=source_order+1
          WHERE manga_id=? AND (source_order,id)>=(?,?) AND source_order<?''',
          [mangaId, order, id, last],
        );
        return order;
      }
    }
    if (rows.length < pageSize) return order == last ? last : (order ?? -1) + 1;
  }
}
