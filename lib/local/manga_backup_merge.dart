// 依 Mihon e4329370 (Apache-2.0) 的恢复规则独立实现。
// 预检只读。写入方传入影子库事务，逐本消费，并在同一事务内刷新书架摘要。
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';
import 'package:superxd/local/manga_backup_export.dart' as output;
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_local_store.dart';
import 'package:superxd/local/manga_rows.dart';
import 'package:superxd/local/manga_tachibk_codec.dart';

typedef _Row = Map<String, Object?>;

// Protobuf 中 memo 是不透明字节。合并要再次编码 JSON，须单独限制嵌套并拒绝无穷值。
void _checkMemo(Object? value, int depth) {
  if (depth > const BackupLimits().maxDepth || (value is num && !value.isFinite)) {
    throw const FormatException('漫画备忘数据无效');
  }
  if (value is Map<String, Object?>) {
    for (final child in value.values) {
      _checkMemo(child, depth + 1);
    }
  } else if (value is List<Object?>) {
    for (final child in value) {
      _checkMemo(child, depth + 1);
    }
  }
}

Map<String, Object?> _memo(List<int>? bytes) {
  if (bytes == null || (bytes.length == 2 && bytes.first == 123 && bytes.last == 125)) {
    return const {};
  }
  try {
    final value = jsonDecode(utf8.decode(bytes));
    if (value is Map<String, Object?>) {
      _checkMemo(value, 0);
      return value;
    }
  } on FormatException {
    // 原始错误可能含私密内容。
  }
  throw const FormatException('漫画备忘数据无效');
}

Uint8List _mergeMemo(List<int> incoming, _Row current) {
  final merged = {..._memo(incoming), ..._memo(current['memo'] as Uint8List?)};
  return utf8.encode(jsonEncode(merged));
}

// 语言会从源或漫画继承到每个章节，避免极长的伪语言标签随章节数放大。
String? _language(String? language) {
  if (language == null || language.isEmpty) return null;
  if (language.length > 64 || language.contains('\x00')) throw const FormatException('漫画语言标识无效');
  return language.toLowerCase();
}

void _validate(BackupManga book) {
  // 行映射会校验数据库桥接行大小与数值，预检即告知坏数据。
  mangaRow(book);
  _language(book.language);
  _memo(book.memo);
  for (final group in book.excludedScanlators) {
    checkMangaRow({'scanlator': group});
  }
  for (final chapter in book.chapters) {
    chapterRow(chapter);
    _memo(chapter.memo);
    _language(chapter.language);
  }
  for (final track in book.tracking) {
    trackRow(track);
  }
  for (final history in book.history) {
    // 历史会转为 DateTime 并按校园日界分组，预留一天时区偏移量。
    if (history.lastRead > 99999999 * Duration.millisecondsPerDay) {
      throw const FormatException('阅读时间超出范围');
    }
    checkMangaRow({'remote_url': history.url});
  }
}

// 同包可能多次出现同一本书。预检只保存新增的追踪身份，不保存完整书目或用户资料。
// 鸿蒙的临时表在新建表的事务内不能可靠读回，使用有界二元组数组。
const _trackerLimit = 1200000;

final class _PlannedTracks {
  final _books = <String, Int64List>{};
  int _size = 0;

  String key(BackupManga book) => sha256.convert(utf8.encode(jsonEncode([book.source.decimal, book.url]))).toString();

  Map<int, int> read(String key) {
    final saved = _books[key];
    if (saved == null) return {};
    return {for (var i = 0; i < saved.length; i += 2) saved[i]: saved[i + 1]};
  }

  void store(String key, Map<int, int> ids) {
    final increase = ids.length - ((_books[key]?.length ?? 0) ~/ 2);
    if (increase <= 0) return;
    _size += increase;
    if (_size > _trackerLimit) throw const FormatException('追踪记录过多');
    final values = Int64List(ids.length * 2);
    var i = 0;
    for (final entry in ids.entries) {
      values[i++] = entry.key;
      values[i++] = entry.value;
    }
    _books[key] = values;
  }
}

final class MangaBackupMerge {
  const MangaBackupMerge(this._db, {this.preferRemote = false});
  final DatabaseExecutor _db;
  // 仅用于用户确认「使用远端」的 WebDAV 冲突。普通导入与合并都保留本机较远进度。
  final bool preferRemote;

  Future<Backup> exportMetadata(MangaExportOptions options, {void Function()? checkActive}) =>
      output.exportMetadata(_db, options, checkActive: checkActive);
  Stream<BackupManga> exportManga(MangaExportOptions options, {void Function()? checkActive}) =>
      output.exportManga(_db, options, checkActive: checkActive);

  Future<int> plan(Stream<List<int>> input, MangaTachibkCodec codec) async {
    var conflicts = 0;
    final preview = _PlannedTracks();
    final checked = await codec.decode(
      input,
      onManga: (book) async {
        _validate(book);
        conflicts += await _tracking(book, preview: preview);
      },
    );
    for (final source in checked.metadata.backupSources) {
      if (source.name.isNotEmpty) checkMangaName(source.name);
      _language(source.language);
    }
    for (final category in checked.metadata.backupCategories) {
      if (category.idInFile != 0 && category.name.trim().isNotEmpty) checkMangaName(category.name);
    }
    return conflicts;
  }

  Future<MangaRestoreSummary> restore(
    Stream<List<int>> input,
    MangaTachibkCodec codec,
    BackupInspectReport report,
  ) async {
    final categories = await _categories(report.metadata.backupCategories);
    final languages = await _sources(report);
    await _quarantine(report.metadata);
    final affected = <int>{};
    final recategorized = <int>{};
    var chapters = 0;
    var history = 0;
    var skipped = 0;
    var tracks = 0;
    var conflicts = 0;
    final checked = await codec.decode(
      input,
      onManga: (book) async {
        final language = _language(book.language ?? languages[book.source]);
        final id = await _book(book, language);
        await _links(id, book, categories, recategorized);
        chapters += await _chapters(id, book.chapters, language);
        final merged = await _history(id, book.history);
        history += merged.count;
        skipped += merged.skipped;
        tracks += book.tracking.map((track) => track.syncId).toSet().length;
        conflicts += await _tracking(book, mangaId: id);
        affected.add(id);
      },
    );
    if (recategorized.isNotEmpty) await invalidateMigratedCategories(_db, books: recategorized);
    await MangaDatabase.recomputeAll(_db, affected);
    return MangaRestoreSummary(
      mangaCount: checked.mangaCount,
      chapterCount: chapters,
      historyCount: history,
      skippedHistory: skipped,
      trackingCount: tracks,
      conflicts: conflicts,
      reviewCount: checked.pendingStoreCount + checked.pendingPreferenceCount,
    );
  }

  Future<Map<MihonSourceId, String>> _sources(BackupInspectReport report) async {
    final stubs = {for (final s in report.metadata.backupSources) s.sourceId: s};
    final languages = <MihonSourceId, String>{};
    for (final ids in mangaChunks({...report.sourceIds, ...stubs.keys}.where((id) => !id.isLocal))) {
      final batch = _db.batch();
      for (final id in ids) {
        final source = stubs[id];
        final name = source?.name ?? '';
        // 缺源时只建占位记录。后续备份可补空字段，不能覆盖已有来源。
        batch.execute(
          '''
          INSERT INTO source(id,name,search_name,language) VALUES(?,?,?,?)
          ON CONFLICT(id) DO UPDATE SET
            name=CASE WHEN name='' THEN excluded.name ELSE name END,
            search_name=CASE WHEN name='' THEN excluded.search_name ELSE search_name END,
            language=CASE WHEN language='' THEN excluded.language ELSE language END''',
          [id.decimal, name, mangaSearchIndexText([name]), _language(source?.language) ?? ''],
        );
      }
      await batch.commit(noResult: true);
      final rows = await _db.query(
        'source',
        columns: ['id', 'language'],
        where: 'id IN (${mangaSlots(ids.length)})',
        whereArgs: [for (final id in ids) id.decimal],
      );
      for (final row in rows) {
        languages[MihonSourceId.parse(row['id'] as String)] = row['language'] as String;
      }
    }
    return languages;
  }

  Future<Map<int, int>> _categories(List<BackupCategory> incoming) async {
    // 旧包可能没有 #3。仅显式 id=0 或空名的记录不可导入。
    final categories = incoming.where((c) => c.idInFile != 0 && c.name.trim().isNotEmpty).toList();
    if (categories.isEmpty) return {};
    // 同顺位按文件先后取最后一条，不能依赖排序算法是否稳定。
    final byOrder = {for (final c in categories) c.order: c.name};
    categories.sort((a, b) => a.order.compareTo(b.order));
    var next = Sqflite.firstIntValue(await _db.rawQuery('SELECT MAX(sort_order) FROM category'))!;
    final names = <String, int>{};
    final fresh = <String, BackupCategory>{};
    for (final c in categories) {
      fresh.putIfAbsent(c.name, () => c);
    }
    for (final keys in mangaChunks(fresh.keys)) {
      Future<void> load() async {
        final rows = await _db.query(
          'category',
          columns: ['id', 'name'],
          where: 'name IN (${mangaSlots(keys.length)})',
          whereArgs: keys,
        );
        for (final row in rows) {
          names[row['name'] as String] = row['id'] as int;
        }
      }

      await load();
      final batch = _db.batch();
      for (final name in keys.where((k) => !names.containsKey(k))) {
        batch.insert('category', {'name': name, 'flags': fresh[name]!.flags, 'sort_order': ++next});
      }
      if (batch.length > 0) {
        await batch.commit(noResult: true);
        await load();
      }
    }
    return byOrder.map((order, name) => MapEntry(order, names[name]!));
  }

  Future<int> _book(BackupManga book, String? language) async {
    final rows = await _db.query(
      'manga',
      where: 'source_id=? AND remote_url=?',
      whereArgs: [book.source.decimal, book.url],
      limit: 1,
    );
    final values = mangaRow(book)..['language'] = language;
    if (rows.isEmpty) {
      // 只有首次建书才从标准位推断偏好。旧书补齐资料时，未设置或已复位也以本机为准。
      if (MangaChapterFilterCodec.fromMihon(book.chapterFlagsInFile) case final filter?) {
        values['chapter_filter_override'] = MangaChapterFilterCodec.encode(filter);
      }
      checkMangaRow(values, book: true);
      return _db.insert('manga', values);
    }
    final old = rows.single;
    final id = old['id'] as int;
    final previous = old['favorite_at'] as int?;
    final incoming = effectiveFavoriteAt(book);
    final earliest = previous == null || previous == 0 || (incoming != null && incoming > 0 && incoming < previous)
        ? incoming ?? previous
        : previous;
    // 不用替换语义，主键、阅读和章节标志、笔记、自定义封面及本地页记录保持不变。
    final update = <String, Object?>{};
    if (old['initialized'] == 0 && book.initialized) {
      update.addAll(values);
      for (final key in [
        'viewer', 'viewer_flags', 'chapter_flags', 'chapter_filter_override',
        'notes', 'search_notes', 'favorite_modified_at',
      ]) {
        update.remove(key);
      }
    }
    // 先扫描再恢复时，本地图书可能还没有阅读设置。显式选择「跟随默认」也会写入 0，应保留。
    if (book.source.isLocal && old['viewer_flags'] == null && old['viewer'] == 0) {
      update.addAll({'viewer': book.viewer, 'viewer_flags': book.viewerFlags});
    }
    update.addAll({
      'favorite': earliest == null ? 0 : 1,
      'favorite_at': earliest,
      'memo': _mergeMemo(book.memo, old),
      'next_update': old['next_update'] == 0 ? book.nextUpdate : old['next_update'],
    });
    if (preferRemote) {
      for (final key in ['favorite', 'favorite_at', 'favorite_modified_at', 'notes', 'search_notes']) {
        update[key] = values[key];
      }
    }
    checkMangaRow({...old, ...update}, book: true);
    await _db.update('manga', update, where: 'id=?', whereArgs: [id]);
    return id;
  }

  Future<void> _links(int id, BackupManga book, Map<int, int> categories, Set<int> recategorized) async {
    final resolved = book.categories.map((order) => categories[order]).whereType<int>().toSet();
    if (resolved.isNotEmpty) {
      recategorized.add(id);
      await _db.delete('manga_category', where: 'manga_id=?', whereArgs: [id]);
      for (final ids in mangaChunks(resolved)) {
        final batch = _db.batch();
        for (final category in ids) {
          batch.insert('manga_category', {'manga_id': id, 'category_id': category});
        }
        await batch.commit(noResult: true);
      }
    }
    for (final names in mangaChunks(book.excludedScanlators)) {
      final batch = _db.batch();
      for (final name in names) {
        batch.insert('excluded_scanlator', {
          'manga_id': id,
          'scanlator': name,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await batch.commit(noResult: true);
    }
  }

  Future<int> _chapters(int id, List<BackupChapter> chapters, String? language) async {
    // 先在包内按 URL 折叠，只用第一份的远端元数据。
    final grouped = <String, _ChapterProgress>{};
    for (final chapter in chapters) {
      grouped.putIfAbsent(chapter.url, () => _ChapterProgress(chapter)).merge(chapter);
    }
    for (final urls in mangaChunks(grouped.keys)) {
      final rows = await _db.query(
        'chapter',
        where: 'manga_id=? AND remote_url IN (${mangaSlots(urls.length)})',
        whereArgs: [id, ...urls],
      );
      final local = {for (final row in rows) row['remote_url'] as String: row};
      final batch = _db.batch();
      for (final url in urls) {
        final progress = grouped[url]!;
        final chapter = progress.first;
        final old = local[url];
        if (old == null) {
          final row = {
            ...chapterRow(chapter),
            'manga_id': id,
            'language': _language(chapter.language) ?? language,
            ...progress.values,
          };
          checkMangaRow(row);
          batch.insert('chapter', row);
          queueChapterScanlators(batch, id, chapter);
        } else {
          // 只合并用户状态，保留本地日期、顺序、汉化组和章节信息。
          final update = <String, Object?>{
            'is_read': progress.read || old['is_read'] == 1 ? 1 : 0,
            'bookmark': progress.bookmark || old['bookmark'] == 1 ? 1 : 0,
            'last_page_read': max(progress.page, old['last_page_read'] as int),
            'memo': _mergeMemo(chapter.memo, old),
          };
          if (preferRemote) update.addAll(progress.values);
          checkMangaRow({...old, ...update});
          // 标准包只有页码。远端页码更靠后时，本机原图锚点已不对应合并结果。
          if (preferRemote || progress.page > (old['last_page_read'] as int)) {
            batch.delete('chapter_anchor', where: 'chapter_id=?', whereArgs: [old['id']]);
          }
          batch.update('chapter', update, where: 'id=?', whereArgs: [old['id']]);
        }
      }
      await batch.commit(noResult: true);
    }
    return grouped.length;
  }

  Future<({int count, int skipped})> _history(int id, List<BackupHistory> histories) async {
    // 同包的旧重复章先合并时长。与本机比较取最大，重放同一包不会再累加。
    final byUrl = <String, ({int readAt, int duration})>{};
    for (final h in histories) {
      final old = byUrl[h.url];
      final duration = max(0, h.readDuration) + (old?.duration ?? 0);
      if (duration < 0) throw const FormatException('阅读时长超限');
      byUrl[h.url] = (readAt: max(old?.readAt ?? 0, h.lastRead), duration: duration);
    }
    var count = 0;
    for (final urls in mangaChunks(byUrl.keys)) {
      final rows = await _db.query(
        'chapter',
        columns: ['remote_url', 'id'],
        where: 'manga_id=? AND remote_url IN (${mangaSlots(urls.length)})',
        whereArgs: [id, ...urls],
      );
      count += rows.length;
      final batch = _db.batch();
      for (final row in rows) {
        final h = byUrl[row['remote_url']]!;
        batch.execute(
          '''
          INSERT INTO history(chapter_id,read_at,read_duration) VALUES (?,?,?)
          ON CONFLICT(chapter_id) DO UPDATE SET
            read_at=MAX(read_at,excluded.read_at),
            read_duration=MAX(read_duration,excluded.read_duration)''',
          [row['id'], h.readAt, h.duration],
        );
      }
      if (batch.length > 0) await batch.commit(noResult: true);
    }
    return (count: count, skipped: byUrl.length - count);
  }

  // 同一个冲突判定同时用于只读计划和影子合并。
  Future<int> _tracking(BackupManga book, {int? mangaId, _PlannedTracks? preview}) async {
    if (book.tracking.isEmpty) return 0;
    final key = preview?.key(book);
    final projected = key == null ? <int, int>{} : preview!.read(key);
    final rows = await _db.rawQuery(
      '''
      SELECT t.tracker_id,
        COALESCE(NULLIF(CAST(t.media_id_int AS TEXT),'0'),t.media_id,'0') AS remote_id
      FROM manga m JOIN manga_track t ON t.manga_id=m.id WHERE m.source_id=? AND m.remote_url=?''',
      [book.source.decimal, book.url],
    );
    final ids = <int, int>{
      ...projected,
      for (final row in rows) row['tracker_id'] as int: int.parse(row['remote_id'] as String),
    };
    final conflicts = <int>{};
    for (final group in mangaChunks(book.tracking)) {
      final batch = _db.batch();
      for (final track in group) {
        final remoteId = ids[track.syncId];
        if (remoteId != null && remoteId != track.effectiveMediaId) conflicts.add(track.syncId);
        ids[track.syncId] = remoteId ?? track.effectiveMediaId;
        if (key != null) {
          if (remoteId == null) projected[track.syncId] = track.effectiveMediaId;
          continue;
        }
        final values = {...trackRow(track), 'manga_id': mangaId};
        batch.execute('''
          INSERT INTO manga_track(${values.keys.join(',')}) VALUES (${mangaSlots(values.length)})
          ON CONFLICT(manga_id,tracker_id) DO UPDATE SET
            last_chapter_read=MAX(last_chapter_read,excluded.last_chapter_read)''', values.values.toList());
      }
      if (batch.length > 0) await batch.commit(noResult: true);
    }
    if (key != null) preview!.store(key, projected);
    return conflicts.length;
  }

  Future<void> _quarantine(Backup metadata) async {
    for (final items in mangaChunks(_reviewRows(metadata))) {
      final batch = _db.batch();
      for (final item in items) {
        batch.insert('backup_review_item', item, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await batch.commit(noResult: true);
    }
  }
}

final class _ChapterProgress {
  _ChapterProgress(this.first);
  final BackupChapter first;
  bool read = false;
  bool bookmark = false;
  int page = 0;

  void merge(BackupChapter next) {
    read |= next.read;
    bookmark |= next.bookmark;
    page = max(page, next.lastPageRead.clamp(0, 0x7fffffff));
  }

  _Row get values => {'is_read': read ? 1 : 0, 'bookmark': bookmark ? 1 : 0, 'last_page_read': page};
}

// 只保留身份摘要和安全标签，不存偏好值、签名键或可点击 URL，不参与导出。
Iterable<_Row> _reviewRows(Backup metadata) sync* {
  _Row review(MangaReviewKind kind, List<String> identity, String label, {bool sensitive = false}) {
    final digest = sha256.convert(utf8.encode(jsonEncode([kind.name, ...identity]))).toString();
    return {
      'digest': digest,
      'kind': kind.name,
      'label': MangaBackupReviewItem.safeLabel(label, sensitive: sensitive),
      'sensitive': sensitive ? 1 : 0,
    };
  }

  for (final item in metadata.backupExtensionStores) {
    yield review(MangaReviewKind.store, [item.indexUrl, item.signingKey], item.name);
  }
  for (final item in metadata.backupPreferences) {
    yield review(MangaReviewKind.preference, [item.key], item.key, sensitive: item.review == BackupReview.sensitive);
  }
  for (final group in metadata.backupSourcePreferences) {
    final source = sha256.convert(utf8.encode(group.sourceKey)).toString();
    for (final item in group.prefs) {
      yield review(
        MangaReviewKind.sourcePreference,
        [source, item.key],
        item.key,
        sensitive: item.review == BackupReview.sensitive,
      );
    }
  }
}
