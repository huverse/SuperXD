import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/local/anime_database.dart';
import 'package:superxd/local/anime_maintenance_store.dart';

part 'package:superxd/local/anime_sync_store.dart';
part 'package:superxd/local/anime_tombstones.dart';

final _stores = <String, _Store>{};

/// root 是应用支持目录。普通入口和快捷入口可能同时持有同一设备的工作区。
Future<AnimeWorkspace> openAnimeWorkspace(Directory root) async {
  Directory directory(String parent) => Directory(p.normalize(p.join(parent, 'toolbox', 'anime')));
  final base = directory(root.absolute.path);
  // sqflite_ohos 的 customDir 相对 RDB 根解析，清理也必须使用物理路径。
  final storage = campusIsOhos ? directory(await getDatabasesPath()) : base;
  final store = _stores.putIfAbsent(storage.path, () => _Store(base, storage));
  store.references++;
  final workspace = AnimeWorkspace._(store);
  try {
    await store.lock.synchronized(store.open);
    return workspace;
  } catch (_) {
    await workspace.close();
    rethrow;
  }
}

final class _Store {
  _Store(this.base, this.storage);

  final Directory base;
  final Directory storage;
  final lock = Lock();
  int references = 0;
  // 同库所有入口在此锁内交接。跨平台连接池可能切换物理连接，不能依赖 total_changes。
  Object syncRevision = Object();
  Object followRevision = Object();
  late final database = AnimeDatabase(p.join(storage.path, 'anime.db'));
  bool _ready = false;

  Iterable<Directory> get directories => [base, if (storage.path != base.path) storage];

  Future<void> _checkDirectory(Directory dir) async {
    if (await FileSystemEntity.isLink(dir.parent.path) || await FileSystemEntity.isLink(dir.path)) {
      throw const FileSystemException('动漫目录不能是符号链接');
    }
  }

  Future<void> open() async {
    if (_ready) return;
    for (final dir in directories) {
      await _checkDirectory(dir);
      await dir.create(recursive: true);
    }
    if (await FileSystemEntity.isLink(database.dbPath)) {
      throw const FileSystemException('动漫库不能是符号链接');
    }
    await database.open();
    _ready = true;
  }

  Future<void> clear() async {
    syncRevision = Object();
    await database.close();
    _ready = false;
    // 下一次读写再建库，清除之后可以直接离开，或者继续使用当前工作区。
    await Future.wait(
      directories.map((dir) async {
        await _checkDirectory(dir);
        if (!await dir.exists()) return;
        if (campusIsIos) {
          // 目录本身带有 iOS 的备份排除属性，同一进程重建目录会丢掉标记。
          await for (final entry in dir.list(followLinks: false)) {
            await entry.delete(recursive: true);
          }
        } else {
          await dir.delete(recursive: true);
        }
      }),
    );
  }

  Future<void> release() async {
    if (--references > 0) return;
    try {
      await database.close();
      _ready = false;
    } finally {
      // 关库期间可能已有新入口排队。它仍复用这把锁，接着重新开库。
      if (references == 0) _stores.remove(storage.path);
    }
  }

  Future<int> cacheBytes() async {
    try {
      final cache = Directory(p.join(base.path, 'cache'));
      if (await FileSystemEntity.isLink(cache.path) || !await cache.exists()) return 0;
      var bytes = 0;
      await for (final entry in cache.list(recursive: true, followLinks: false)) {
        if (entry is File) bytes += await entry.length();
      }
      return bytes;
    } on FileSystemException catch (error, stack) {
      // 缓存可随时被回收，统计失败不影响追番和历史操作。
      campusLog('[Anime] action=cache_size errorType=${error.runtimeType}\n$stack');
      return 0;
    }
  }
}

typedef _Row = Map<String, Object?>;
typedef _Json = Map<String, dynamic>;

_Json _decode(Object? value) => jsonDecode(value as String) as _Json;

String _search(Iterable<String> fields) => fields.join('\n').toLowerCase();

/// 每个词都须命中，允许分别命中番名、别名、标签和用户自己的注释。按字面匹配 % 和 _。
List<String> _matches(String keyword, List<Object?> args) {
  final words = keyword.trim().toLowerCase().split(RegExp(r'\s+')).toSet()..remove('');
  if (words.length > 128) throw const FormatException('检索词过多');
  args.addAll(words);
  return [for (final _ in words) "instr(coalesce(s.search, '') || char(10) || r.search, ?) > 0"];
}

String _where(List<String> terms) => terms.isEmpty ? '' : 'WHERE ${terms.join(' AND ')}';

AnimeSubject? _subject(_Row row) => row['subject'] == null ? null : AnimeSubject.fromJson(_decode(row['subject']));

AnimeFollowRecord _follow(_Row row) => AnimeFollowRecord.fromJson(_decode(row['data']), subject: _subject(row));

_Row _followColumns(AnimeFollowRecord record, {bool? syncPrivate}) => {
  'subject_id': record.subjectId,
  'status': record.status.name,
  'custom_group': record.customGroup,
  'updated_at': record.updatedAt.microsecondsSinceEpoch,
  'search': _search([record.subjectId, ...record.tags, record.customGroup, record.comment]),
  // 旧快照的可见性只用于往返，不能用于授权。
  'data': jsonEncode({...record.toJson(), 'syncPrivate': ?syncPrivate}),
};

DateTime _editedAfter(DateTime previous, DateTime now) =>
    now.isAfter(previous) ? now : previous.add(const Duration(microseconds: 1));

AnimeWatchProgress _progress(_Row row) => AnimeWatchProgress.fromJson(_decode(row['data']), subject: _subject(row));

const _followRows = '''
  SELECT r.data, s.data AS subject FROM anime_follow r
  LEFT JOIN anime_subject s ON s.subject_id=r.subject_id''';

const _progressRows = '''
  SELECT r.data, s.data AS subject FROM anime_progress r
  LEFT JOIN anime_subject s ON s.subject_id=r.subject_id''';

// 取消看过仍保留同步行。只有真实播放或已看状态才排除原线路确认的下一集。
const _nextEpisodeSeen = '(n.last_played_at IS NOT NULL OR n.completed=1)';

// 只回收本次移除最后一个引用的手填番剧，联查均走以 subject_id 开头的主键。
const _localWithoutOtherLinks = '''
  subject_id GLOB 'local:*'
  AND NOT EXISTS (SELECT 1 FROM anime_follow WHERE subject_id=anime_subject.subject_id)
  AND NOT EXISTS (SELECT 1 FROM anime_season WHERE subject_id=anime_subject.subject_id)
  AND NOT EXISTS (SELECT 1 FROM anime_episode WHERE subject_id=anime_subject.subject_id)
  AND NOT EXISTS (SELECT 1 FROM anime_segment WHERE subject_id=anime_subject.subject_id)
  AND NOT EXISTS (SELECT 1 FROM anime_source_binding WHERE subject_id=anime_subject.subject_id)
  AND NOT EXISTS (SELECT 1 FROM anime_danmaku_map WHERE subject_id=anime_subject.subject_id)''';

Future<Map<(String, String), AnimeEpisode>> _readEpisodeBatch(DatabaseExecutor db, List<(String, String)> part) async {
  final rows = await db.rawQuery(
    '''
        WITH wanted(subject_id, episode_id) AS (VALUES ${List.filled(part.length, '(?,?)').join(',')})
        SELECT e.data FROM wanted w
        JOIN anime_episode e ON e.subject_id=w.subject_id AND e.episode_id=w.episode_id''',
    [
      for (final (subject, episode) in part) ...[subject, episode],
    ],
  );
  final episodes = <(String, String), AnimeEpisode>{};
  for (final row in rows) {
    final episode = AnimeEpisode.fromJson(_decode(row['data']));
    episodes[(episode.subjectId, episode.episodeId)] = episode;
  }
  return episodes;
}

final class AnimeWorkspace implements AnimeWorkspacePort, AnimeWatchListPort, AnimeUndoPort {
  AnimeWorkspace._(this._store);

  static const searchHistoryLimit = 100;
  final _Store _store;
  Future<void>? _closing;

  Future<T> _locked<T>(Future<T> Function() operation) {
    if (_closing != null) return Future.error(StateError('动漫工作区已关闭'));
    return _store.lock.synchronized(operation);
  }

  Future<T> _run<T>(Future<T> Function(Database db) operation) => _locked(() async {
    await _store.open();
    return operation(_store.database.raw);
  });

  @override
  Future<void> close() => _closing ??= _store.lock.synchronized(_store.release);

  @override
  Future<void> clearAll() => _locked(() {
    _store.followRevision = Object();
    return AnimeMaintenanceStore.duringClear(_store.clear);
  });

  Future<T> _write<T>(Future<T> Function(Database db) operation, {bool changesFollows = false}) => _run((db) async {
    // 先撤销其他入口正在检查的分页，避免等待 SQLite 期间仍用旧列表发请求或通知。
    if (changesFollows) _store.followRevision = Object();
    // 写入结果未知时也撤销先前的覆盖许可。
    try {
      return await operation(db);
    } finally {
      _store.syncRevision = Object();
    }
  });

  Future<void> _put(String table, _Row columns, Object value) => _write((db) async {
    await db.insert(table, {...columns, 'data': jsonEncode(value)}, conflictAlgorithm: ConflictAlgorithm.replace);
  });

  Future<T?> _get<T>(String table, T Function(_Json) read, String where, List<Object?> args) => _run((db) async {
    final rows = await db.query(table, columns: ['data'], where: where, whereArgs: args, limit: 1);
    return rows.isEmpty ? null : read(_decode(rows.single['data']));
  });

  Future<List<T>> _list<T>(String table, T Function(_Json) read, String order, {String? where, List<Object?>? args}) =>
      _run((db) async {
        final rows = await db.query(table, columns: ['data'], where: where, whereArgs: args, orderBy: order);
        return rows.map((row) => read(_decode(row['data']))).toList();
      });

  Future<void> _delete(String table, [String? where, List<Object?>? args]) => _write((db) async {
    await db.delete(table, where: where, whereArgs: args);
  });

  Future<AnimeSettings> _settings(DatabaseExecutor db) async {
    final rows = await db.query('anime_setting', columns: ['data'], where: 'id=1');
    return rows.isEmpty ? const AnimeSettings() : AnimeSettings.fromJson(_decode(rows.single['data']));
  }

  @override
  Future<AnimeSettings> loadSettings() => _run(_settings);

  @override
  Future<void> saveSettings(AnimeSettings settings) => _write((db) => _savePreferences(db, settings));

  Future<AnimeSyncState> readSyncState({List<AnimePendingRule> installed = const []}) =>
      _run((db) => _readSyncState(db, _store.syncRevision, installed));

  /// WebDAV 合并写入远端之前，先检查本机留存的分集映射与同步代次。
  Future<void> validateSyncSnapshot(AnimeSyncState previous, AnimeSyncSnapshot snapshot) => _run((db) async {
    if (!identical(previous._revision, _store.syncRevision)) throw StateError('同步期间本机数据已变化');
    await _restoreProgress(db, previous, snapshot.progress, validateOnly: true);
  });

  Future<void> commitSyncState(AnimeSyncState previous, AnimeSyncSnapshot snapshot, Map<String, Object?>? checkpoint) =>
      _write(
        (db) => db.transaction((tx) async {
          if (!identical(previous._revision, _store.syncRevision)) {
            throw StateError('同步期间本机数据已变化');
          }
          if (!identical(previous.snapshot, snapshot)) await _restoreSnapshot(tx, previous, snapshot);
          await tx.insert('anime_sync_state', {
            'id': 1,
            'data': jsonEncode(checkpoint),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }),
        changesFollows: !identical(previous.snapshot, snapshot),
      );

  _Row _subjectColumns(AnimeSubject subject) => {
    'subject_id': subject.subjectId,
    'title': subject.displayTitle,
    'rating': subject.ratingScore,
    'air_date': subject.airDate?.microsecondsSinceEpoch,
    'updated_at': subject.updatedAt.microsecondsSinceEpoch,
    'search': _search([subject.subjectId, subject.title, subject.titleCn, ...subject.tags, ...subject.aliases]),
    'data': jsonEncode(subject),
  };

  /// 追番或历史携带的快照可能较旧，不能把另一个入口刚更新的番名和评分覆盖掉。
  Future<void> _saveSubject(DatabaseExecutor db, AnimeSubject subject) async {
    await db.rawInsert(
      '''
      INSERT INTO anime_subject(subject_id, title, rating, air_date, updated_at, search, data)
      VALUES (?,?,?,?,?,?,?)
      ON CONFLICT(subject_id) DO UPDATE SET title=excluded.title, rating=excluded.rating,
        air_date=excluded.air_date, updated_at=excluded.updated_at, search=excluded.search, data=excluded.data
      WHERE excluded.updated_at >= anime_subject.updated_at AND excluded.data <> anime_subject.data''',
      _subjectColumns(subject).values.toList(),
    );
  }

  @override
  Future<void> upsertSubject(AnimeSubject subject) => _write((db) => _saveSubject(db, subject));

  static const _placeholder = '''
    title=subject_id AND (
      EXISTS (SELECT 1 FROM anime_follow f WHERE f.subject_id=anime_subject.subject_id)
      OR EXISTS (SELECT 1 FROM anime_progress p WHERE p.subject_id=anime_subject.subject_id)
    )''';

  Future<List<String>> missingSubjectIds(String after, int limit) => _run((db) async {
    if (limit < 1 || limit > 101) throw ArgumentError.value(limit, 'limit');
    final rows = await db.query(
      'anime_subject',
      columns: ['subject_id'],
      where: "subject_id > ? AND subject_id GLOB 'bgm:[1-9]*' AND $_placeholder",
      whereArgs: [after],
      orderBy: 'subject_id',
      limit: limit,
    );
    return [for (final row in rows) row['subject_id'] as String];
  });

  /// 同一批回填时再次检查占位和引用，不能重建已清除的条目或覆盖后来取得的真实资料。
  Future<int> hydrateSubjects(List<AnimeSubject> items) => _run((db) async {
    if (items.isEmpty) return 0;
    if (items.length > 100) throw ArgumentError('回填批次过大');
    final batch = db.batch();
    for (final item in items) {
      if (item.bangumiId == null || item.subjectId != 'bgm:${item.bangumiId}') throw const FormatException('番剧编号无效');
      if (item.displayTitle.isEmpty || item.displayTitle == item.subjectId) continue;
      batch.update(
        'anime_subject',
        _subjectColumns(item),
        where: 'subject_id=? AND $_placeholder',
        whereArgs: [item.subjectId],
      );
    }
    return (await batch.commit()).cast<int>().fold<int>(0, (sum, count) => sum + count);
  });

  @override
  Future<AnimeSubject?> loadSubject(String subjectId) =>
      _get('anime_subject', AnimeSubject.fromJson, 'subject_id=?', [subjectId]);

  @override
  Future<void> upsertSeason(AnimeSeason season) => _put('anime_season', {
    'subject_id': season.subjectId,
    'season_id': season.seasonId,
    'season_number': season.seasonNumber,
  }, season);

  @override
  Future<List<AnimeSeason>> listSeasons(String subjectId) =>
      _list('anime_season', AnimeSeason.fromJson, 'season_number, season_id', where: 'subject_id=?', args: [subjectId]);

  @override
  Future<void> upsertEpisode(AnimeEpisode episode) => _put('anime_episode', {
    'subject_id': episode.subjectId,
    'episode_id': episode.episodeId,
    'bangumi_episode_id': episode.bangumiEpisodeId,
    'season_id': episode.seasonId,
    'sort_order': episode.sortOrder,
  }, episode);

  /// 只投影当前目录页的季键。真实分集映射优先，未绑定时才沿用本机同集的季。
  Future<Map<int, String>> episodeSeasons(String subjectId, Map<int, String> localKeys) => _run((db) async {
    final entries = localKeys.entries.toList();
    final result = <int, String>{};
    // 每分集两个参数，兼容 Android 11 的变量上限。
    for (var start = 0; start < entries.length; start += 400) {
      final batch = entries.skip(start).take(400).toList();
      final rows = await db.rawQuery(
        '''WITH wanted(real_id, local_id) AS (VALUES ${List.filled(batch.length, '(?,?)').join(',')})
           SELECT w.real_id, COALESCE(r.season_id, e.season_id) AS season_id
           FROM wanted w
           LEFT JOIN anime_episode r ON r.subject_id=? AND r.bangumi_episode_id=w.real_id
           LEFT JOIN anime_episode e ON e.subject_id=? AND e.episode_id=w.local_id
             AND e.bangumi_episode_id IS NULL''',
        [for (final entry in batch) ...[entry.key, entry.value], subjectId, subjectId],
      );
      for (final row in rows) {
        if (row['season_id'] case final String season) {
          final id = row['real_id'] as int;
          if (result.containsKey(id) && result[id] != season) throw const FormatException('分集季归属冲突');
          result[id] = season;
        }
      }
    }
    return result;
  });

  /// 只有完整目录的唯一集号才能关联到播放键。已绑定的真实编号和本机自定义季均保留。
  Future<void> hydrateEpisodeSeasons(
    String subjectId,
    List<AnimeSeason> seasons,
    List<AnimeEpisode> episodes,
  ) => _run((db) async {
    if (seasons.isEmpty && episodes.isEmpty) return;
    await db.transaction((tx) async {
      if ((await _settings(tx)).incognito) return;
      final referenced = await tx.rawQuery(
        '''SELECT 1 WHERE EXISTS (SELECT 1 FROM anime_follow WHERE subject_id=?)
           OR EXISTS (SELECT 1 FROM anime_progress WHERE subject_id=?)''',
        [subjectId, subjectId],
      );
      if (referenced.isEmpty) return;
      final batch = tx.batch();
      for (final season in seasons) {
        if (season.subjectId != subjectId) throw const FormatException('季编号不符');
        batch.insert('anime_season', {
          'subject_id': subjectId,
          'season_id': season.seasonId,
          'season_number': season.seasonNumber,
          'data': jsonEncode(season),
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      if (batch.length > 0) await batch.commit(noResult: true);
      for (var start = 0; start < episodes.length; start += 128) {
        final page = tx.batch();
        for (final episode in episodes.skip(start).take(128)) {
          if (episode.subjectId != subjectId || episode.bangumiEpisodeId == null) {
            throw const FormatException('分集编号不符');
          }
          page.rawInsert(
            '''INSERT OR IGNORE INTO anime_episode
               (subject_id, episode_id, season_id, sort_order, bangumi_episode_id, data)
               SELECT ?,?,?,?,?,? WHERE NOT EXISTS
               (SELECT 1 FROM anime_episode WHERE subject_id=? AND bangumi_episode_id=?)''',
            [
              subjectId, episode.episodeId, episode.seasonId, episode.sortOrder, episode.bangumiEpisodeId,
              jsonEncode(episode), subjectId, episode.bangumiEpisodeId,
            ],
          );
        }
        await page.commit(noResult: true);
      }
      if (episodes.isNotEmpty) _store.syncRevision = Object();
    });
  });

  @override
  Future<List<AnimeEpisode>> listEpisodes(String subjectId, {String? seasonId}) => _list(
    'anime_episode',
    AnimeEpisode.fromJson,
    'sort_order, episode_id',
    where: seasonId == null ? 'subject_id=?' : 'subject_id=? AND season_id=?',
    args: [subjectId, ?seasonId],
  );

  @override
  Future<Map<String, AnimeEpisode>> loadEpisodeIdentities(String subjectId, Set<String> episodeIds) => _run((db) async {
    final keys = [for (final id in episodeIds) (subjectId, id)];
    final result = <String, AnimeEpisode>{};
    for (var start = 0; start < keys.length; start += 128) {
      final rows = await _readEpisodeBatch(db, keys.skip(start).take(128).toList());
      for (final entry in rows.entries) {
        if (entry.key.$1 == subjectId && episodeIds.contains(entry.key.$2)) result[entry.key.$2] = entry.value;
      }
    }
    return result;
  });

  /// 离线恢复只查询本次队列的番和集。番剧简介按番读取一次，避免整季重复传输。
  Future<Map<(String, String), ({AnimeSubject? subject, AnimeEpisode? episode})>> loadDownloadMetadata(
    Set<(String, String)> ids,
  ) => _run((db) async {
    final subjects = <String, AnimeSubject>{};
    final episodes = <(String, String), AnimeEpisode>{};
    final names = ids.map((id) => id.$1).toSet().toList();
    final keys = ids.toList();
    // 兼容旧版 SQLite 的参数上限。
    const size = 128;
    for (var i = 0; i < names.length; i += size) {
      final part = names.skip(i).take(size).toList();
      final rows = await db.query(
        'anime_subject',
        columns: ['data'],
        where: 'subject_id IN (${List.filled(part.length, '?').join(',')})',
        whereArgs: part,
      );
      for (final row in rows) {
        final subject = AnimeSubject.fromJson(_decode(row['data']));
        subjects[subject.subjectId] = subject;
      }
    }
    for (var i = 0; i < keys.length; i += size) {
      final part = keys.skip(i).take(size).toList();
      episodes.addAll(await _readEpisodeBatch(db, part));
    }
    return {for (final id in ids) id: (subject: subjects[id.$1], episode: episodes[id])};
  });

  // 好友的状态、进度和参考页只供预览。无 Bangumi 编号时用标题生成稳定的本机编号，重收不重复追番。
  @override
  Future<int> importWatchList(AnimeWatchListShare card) => _write(
    (db) => db.transaction((tx) async {
      final pending = <String, AnimeWatchListItem>{};
      for (final item in card.items) {
        final id = item.bangumiId == null
            ? 'local:shared:${sha256.convert(utf8.encode(item.title.trim().toLowerCase())).toString().substring(0, 48)}'
            : 'bgm:${item.bangumiId}';
        pending.putIfAbsent(id, () => item);
      }
      final existing = await tx.query(
        'anime_follow',
        columns: ['subject_id'],
        where: 'subject_id IN (${List.filled(pending.length, '?').join(',')})',
        whereArgs: pending.keys.toList(),
      );
      for (final row in existing) {
        pending.remove(row['subject_id']);
      }
      if (pending.isEmpty) return 0;
      // 下方按编号保留旧条目。先核对实际会用于同步的旧番名，避免重新追番后阻断整份备份。
      final localIds = pending.keys.where((id) => id.startsWith('local:')).toList();
      if (localIds.isNotEmpty) {
        final subjects = await tx.query(
          'anime_subject',
          columns: ['data'],
          where: 'subject_id IN (${List.filled(localIds.length, '?').join(',')})',
          whereArgs: localIds,
        );
        for (final row in subjects) {
          final subject = AnimeSubject.fromJson(_decode(row['data']));
          if (!AnimeSyncLocalFollow.isPortableTitle(subject.displayTitle)) {
            throw AnimeSyncTitleException(subject.subjectId);
          }
        }
      }
      final batch = tx.batch();
      final now = DateTime.now().toUtc();
      final deleted = await _reimportFollows(tx, pending.keys.toList());
      for (final MapEntry(key: id, value: item) in pending.entries) {
        final importedAt = deleted[id] == null ? now : _editedAfter(deleted[id]!, now);
        final subject = AnimeSubject(
          subjectId: id,
          bangumiId: item.bangumiId,
          title: item.title,
          totalEpisodes: item.totalEpisodes,
          updatedAt: importedAt,
        );
        batch.insert('anime_subject', {
          'subject_id': id,
          'title': subject.title,
          'rating': 0,
          'updated_at': importedAt.microsecondsSinceEpoch,
          'search': _search([id, subject.title]),
          'data': jsonEncode(subject),
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        final record = AnimeFollowRecord(subjectId: id, status: AnimeFollowStatus.watching, updatedAt: importedAt);
        batch.insert('anime_follow', _followColumns(record));
      }
      await batch.commit(noResult: true);
      return pending.length;
    }),
    changesFollows: true,
  );

  @override
  Future<AnimeFollowStatus?> addWishIfMissing(AnimeSubject subject, {required DateTime requestedAt}) => _write(
    (db) => db.transaction((tx) async {
      final previous = await tx.query(
        'anime_follow', columns: ['status'], where: 'subject_id=?', whereArgs: [subject.subjectId],
      );
      if (previous.isNotEmpty) return AnimeFollowStatus.values.byName(previous.single['status'] as String);
      await _putFollow(
        tx,
        AnimeFollowRecord(
          subjectId: subject.subjectId,
          subject: subject,
          status: AnimeFollowStatus.wish,
          updatedAt: requestedAt.toUtc(),
        ),
        insertOnly: true,
      );
      return null;
    }),
    changesFollows: true,
  );

  @override
  Future<int> addHistoryFollows(Iterable<AnimeWatchProgress> history, {required DateTime requestedAt}) {
    final pending = <String, AnimeWatchProgress>{};
    for (final row in history) {
      final subject = row.subject;
      if (row.lastPlayedAt == null || subject == null || subject.subjectId != row.subjectId) continue;
      final title = subject.displayTitle.trim();
      if (title.isEmpty || title == subject.subjectId) continue;
      if (row.subjectId.startsWith('local:') && !AnimeSyncLocalFollow.isPortableTitle(title)) continue;
      pending.putIfAbsent(row.subjectId, () => row);
    }
    if (pending.isEmpty) return Future.value(0);
    final rows = pending.values.toList(growable: false);
    final requested = requestedAt.toUtc();
    return _write(
      (db) => db.transaction((tx) async {
        var added = 0;
        // 按本机编号复用现有摘要。核对历史和摘要版本，排队期间的删除及并发追番优先。
        for (var start = 0; start < rows.length; start += 128) {
          final part = rows.skip(start).take(128).toList();
          final candidates = await tx.rawQuery(
            '''WITH wanted(subject_id, episode_id, edited, played, subject_at) AS (
                 VALUES ${List.filled(part.length, '(?,?,?,?,?)').join(',')}
               )
               SELECT w.subject_id, p.data, s.data AS subject, d.updated_at AS deleted FROM wanted w
               JOIN anime_progress p ON p.subject_id=w.subject_id AND p.episode_id=w.episode_id
                 AND p.updated_at=w.edited AND p.last_played_at=w.played
               JOIN anime_subject s ON s.subject_id=w.subject_id AND s.updated_at=w.subject_at
               LEFT JOIN anime_follow f ON f.subject_id=w.subject_id
               LEFT JOIN $_deletions d ON d.kind=? AND d.subject_id=w.subject_id AND d.episode_id=''
               WHERE f.subject_id IS NULL AND (d.updated_at IS NULL OR d.updated_at<?)''',
            [
              for (final row in part) ...[
                row.subjectId,
                row.episodeId,
                row.updatedAt.microsecondsSinceEpoch,
                row.lastPlayedAt!.microsecondsSinceEpoch,
                row.subject!.updatedAt.microsecondsSinceEpoch,
              ],
              AnimeSyncTombstone.follow,
              requested.microsecondsSinceEpoch,
            ],
          );
          // 同刻也允许换源、更新进度和回填摘要。旧库缺省字段先按读取规则补齐，再核对选中时的内容。
          final missing = candidates.where((row) {
            final before = pending[row['subject_id']]!;
            final current = _progress(row);
            return jsonEncode(current) == jsonEncode(before) &&
                jsonEncode(current.subject) == jsonEncode(before.subject);
          }).toList(growable: false);
          if (missing.isEmpty) continue;
          final batch = tx.batch();
          final deleted = [for (final row in missing) if (row['deleted'] != null) row['subject_id']];
          if (deleted.isNotEmpty) {
            batch.delete(
              _deletions,
              where: "kind=? AND episode_id='' AND subject_id IN (${List.filled(deleted.length, '?').join(',')})",
              whereArgs: [AnimeSyncTombstone.follow, ...deleted],
            );
          }
          for (final row in missing) {
            final record = AnimeFollowRecord(
              subjectId: row['subject_id'] as String,
              status: AnimeFollowStatus.wish,
              updatedAt: requested,
            );
            batch.insert('anime_follow', _followColumns(record), conflictAlgorithm: ConflictAlgorithm.abort);
          }
          await batch.commit(noResult: true);
          added += missing.length;
        }
        return added;
      }),
      changesFollows: true,
    );
  }

  @override
  Future<void> saveFollow(AnimeFollowRecord record) {
    if (record.status == AnimeFollowStatus.none) return deleteFollow(record.subjectId);
    return _write((db) => db.transaction((tx) => _putFollow(tx, record)), changesFollows: true);
  }

  @override
  Future<void> restoreDeletedFollow(AnimeFollowRecord record) {
    if (record.status == AnimeFollowStatus.none) throw const FormatException('追番状态无效');
    return _write(
      (db) => db.transaction((tx) async {
        final existing = await tx.query('anime_follow', columns: ['subject_id'], where: 'subject_id=?', whereArgs: [record.subjectId]);
        if (existing.isNotEmpty) throw StateError('追番记录已变更');
        await _revokeSingleDeletion(tx, subjectId: record.subjectId, editedAt: record.updatedAt);
        if (record.subject case final subject?) {
          if (subject.subjectId != record.subjectId) throw const FormatException('追番编号不符');
          await _saveSubject(tx, subject);
        }
        await tx.insert('anime_follow', _followColumns(record), conflictAlgorithm: ConflictAlgorithm.abort);
      }),
      changesFollows: true,
    );
  }

  Future<void> _putFollow(Transaction tx, AnimeFollowRecord record, {bool insertOnly = false}) async {
    if (!await _allowAfterDeletion(tx, record.subjectId, record.updatedAt)) {
      throw StateError('追番已删除，请刷新后重试');
    }
    if (record.subject case final subject?) {
      if (subject.subjectId != record.subjectId) throw const FormatException('追番编号不符');
      await _saveSubject(tx, subject);
    }
    await tx.insert(
      'anime_follow',
      _followColumns(record),
      conflictAlgorithm: insertOnly ? ConflictAlgorithm.abort : ConflictAlgorithm.replace,
    );
  }

  @override
  Future<void> commitTrackingFollow(
    AnimeFollowRecord record, {
    required AnimeFollowRecord? expected,
    required DateTime previewedAt,
    required bool Function() sessionCurrent,
  }) => _write(
    (db) => db.transaction((tx) async {
      final rows = await tx.rawQuery('$_followRows WHERE r.subject_id=?', [record.subjectId]);
      final current = rows.isEmpty ? null : _follow(rows.single);
      if (expected == null ? current != null : !expected.sameRevision(current)) throw StateError('本机追番已变化');
      if (record.subject?.bangumiId == null || record.status == AnimeFollowStatus.none) {
        throw const FormatException('追番编号或状态无效');
      }
      var target = record;
      if (current == null) {
        // 用户重新预览后才可主动恢复已删收藏。预览期间发生的删除优先。
        final deleted = (await _reimportFollows(tx, [record.subjectId]))[record.subjectId];
        if (deleted != null) {
          if (!previewedAt.isAfter(deleted)) throw StateError('追番已删除，请重新预览');
          target = record.copyWith(updatedAt: previewedAt);
        }
      } else if (!record.updatedAt.isAfter(current.updatedAt)) {
        // 仅推进本机版本，避免同刻按内容仲裁丢掉这次拉取。另一层不采用远端更新时间。
        target = record.copyWith(updatedAt: _editedAfter(current.updatedAt, record.updatedAt));
      }
      if (!sessionCurrent()) throw StateError('追踪授权已变化');
      await _putFollow(tx, target);
      if (!sessionCurrent()) throw StateError('追踪授权已变化');
    }),
    changesFollows: true,
  );

  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) => _run((db) async {
    final rows = await db.rawQuery('$_followRows WHERE r.subject_id=?', [subjectId]);
    return rows.isEmpty ? null : _follow(rows.single);
  });

  @override
  Future<void> renameLocalFollow(String subjectId, String title) => _write(
    (db) => db.transaction((tx) async {
      final name = title.trim();
      if (!AnimeSyncLocalFollow.isPortableTitle(name)) throw AnimeSyncTitleException(subjectId);
      final rows = await tx.rawQuery('$_followRows WHERE r.subject_id=?', [subjectId]);
      final record = rows.isEmpty ? null : _follow(rows.single);
      final subject = record?.subject;
      if (!subjectId.startsWith('local:') || record == null || subject == null || subject.bangumiId != null) {
        throw StateError('只能修改已追番的本机番名');
      }
      if (subject.title == name && subject.titleCn.isEmpty) return;
      final last = subject.updatedAt.isAfter(record.updatedAt) ? subject.updatedAt : record.updatedAt;
      final now = _editedAfter(last, DateTime.now().toUtc());
      final renamed = AnimeSubject.fromJson({
        ...subject.toJson(),
        'title': name,
        'titleCn': '',
        'updatedAt': now.toIso8601String(),
      });
      await _saveSubject(tx, renamed);
      await tx.update(
        'anime_follow',
        _followColumns(record.copyWith(updatedAt: now)),
        where: 'subject_id=?',
        whereArgs: [subjectId],
      );
    }),
    changesFollows: true,
  );

  @override
  Future<List<String>> listCustomGroups() => _run((db) async {
    final groups = <String>[];
    while (true) {
      final rows = await db.rawQuery(
        'SELECT DISTINCT custom_group FROM anime_follow WHERE custom_group>? ORDER BY custom_group LIMIT 128',
        [groups.isEmpty ? '' : groups.last],
      );
      groups.addAll(rows.map((row) => row['custom_group'] as String));
      if (rows.length < 128) return groups;
    }
  });

  @override
  Future<void> setFollowCustomGroup(String subjectId, String? group) =>
      batchUpdateFollows([subjectId], customGroup: group ?? '');

  @override
  Future<void> batchUpdateFollows(Iterable<String> subjectIds, {AnimeFollowStatus? status, String? customGroup}) {
    if (status == AnimeFollowStatus.none) return batchDeleteFollows(subjectIds);
    if (status == null && customGroup == null) return Future.value();
    final ids = subjectIds.toSet().toList(growable: false);
    if (ids.isEmpty) return Future.value();
    final group = customGroup?.trim();
    return _write(
      (db) => db.transaction((tx) async {
        final now = DateTime.now().toUtc();
        for (var i = 0; i < ids.length; i += 128) {
          final part = ids.skip(i).take(128).toList();
          final rows = await tx.query(
            'anime_follow',
            columns: ['data'],
            where: 'subject_id IN (${List.filled(part.length, '?').join(',')})',
            whereArgs: part,
          );
          await _updateFollows(tx, rows, now, status: status, group: group);
        }
      }),
      changesFollows: true,
    );
  }

  // 分组只属本机，单独移动分组不应推进跨端状态或评价的修改时间。
  Future<void> _updateFollows(
    Transaction tx,
    List<_Row> rows,
    DateTime now, {
    AnimeFollowStatus? status,
    String? group,
  }) async {
    final batch = tx.batch();
    for (final row in rows) {
      final data = _decode(row['data']);
      final old = AnimeFollowRecord.fromJson(data);
      final changed = status != null && status != old.status;
      if (!changed && (group == null || group == old.customGroup)) continue;
      final next = old.copyWith(
        status: status,
        customGroup: group,
        updatedAt: changed ? _editedAfter(old.updatedAt, now) : null,
      );
      batch.update(
        'anime_follow',
        _followColumns(next, syncPrivate: data['syncPrivate'] as bool?),
        where: 'subject_id=?',
        whereArgs: [old.subjectId],
      );
    }
    if (batch.length > 0) await batch.commit(noResult: true);
  }

  @override
  Future<void> renameCustomGroup(String group, String newGroup) => _write(
    (db) => db.transaction((tx) async {
      final from = group.trim();
      final to = newGroup.trim();
      if (from.isEmpty) throw const FormatException('未分组不能改名');
      if (from == to) return;
      final now = DateTime.now().toUtc();
      var cursor = '';
      while (true) {
        final rows = await tx.query(
          'anime_follow',
          columns: ['subject_id', 'data'],
          where: 'custom_group=? AND subject_id>?',
          whereArgs: [from, cursor],
          orderBy: 'subject_id',
          limit: 128,
        );
        await _updateFollows(tx, rows, now, group: to);
        if (rows.length < 128) return;
        cursor = rows.last['subject_id'] as String;
      }
    }),
    changesFollows: true,
  );

  @override
  Future<void> deleteCustomGroup(String group) => renameCustomGroup(group, '');

  @override
  Future<void> deleteFollow(String subjectId) => batchDeleteFollows([subjectId]);

  @override
  Future<void> batchDeleteFollows(Iterable<String> subjectIds) {
    final ids = subjectIds.toSet().toList();
    return _write((db) => db.transaction((tx) => _deleteFollows(tx, ids)), changesFollows: true);
  }

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) => _run((db) async {
    final args = <Object?>[];
    final terms = _matches(query.keyword, args);
    if (query.customGroup case final group?) {
      terms.add('r.custom_group=?');
      args.add(group);
    }
    if (query.status case final status?) {
      terms.add('r.status=?');
      args.add(status.name);
    }
    final order = switch (query.sort) {
      AnimeFollowSort.recent => 'r.updated_at DESC',
      AnimeFollowSort.title => 's.title COLLATE NOCASE',
      AnimeFollowSort.rating => 's.rating DESC',
      AnimeFollowSort.airDate => 's.air_date DESC',
    };
    final rows = await db.rawQuery('$_followRows ${_where(terms)} ORDER BY $order, r.subject_id LIMIT ? OFFSET ?', [
      ...args,
      RangeError.checkNotNegative(query.limit),
      RangeError.checkNotNegative(query.offset),
    ]);
    return rows.map(_follow).toList();
  });

  @override
  Future<Map<String, AnimeFollowStatus>> loadFollowStatuses(Set<String> subjectIds) {
    final ids = subjectIds.toList(growable: false);
    return _run((db) async {
      final result = <String, AnimeFollowStatus>{};
      // 一季度最多 800 条，整季一次完成，超过 SQLite 旧版的变量上限前切批。
      const batch = 900;
      for (var offset = 0; offset < ids.length; offset += batch) {
        final part = ids.skip(offset).take(batch).toList();
        final rows = await db.query(
          'anime_follow',
          columns: ['subject_id', 'status'],
          where: 'subject_id IN (${List.filled(part.length, '?').join(',')})',
          whereArgs: part,
        );
        for (final row in rows) {
          result[row['subject_id'] as String] = AnimeFollowStatus.values.byName(row['status'] as String);
        }
      }
      return result;
    });
  }

  @override
  Future<Map<AnimeFollowStatus?, int>> countFollowsByStatus() => _run((db) async {
    final rows = await db.rawQuery('SELECT status, COUNT(*) AS n FROM anime_follow GROUP BY status');
    final counts = <AnimeFollowStatus?, int>{
      for (final status in AnimeFollowStatus.values) if (status != AnimeFollowStatus.none) status: 0,
    };
    for (final row in rows) {
      counts[AnimeFollowStatus.values.byName(row['status'] as String)] = row['n'] as int;
    }
    counts[null] = counts.values.fold(0, (total, n) => total + n);
    return counts;
  });

  @override
  Future<List<AnimeFollowRecord>> listWatchingForTimeline() => _run((db) async {
    final result = <AnimeFollowRecord>[];
    const batch = 128;
    int? lastTime;
    while (true) {
      final cursor = lastTime == null ? '' : 'AND (r.updated_at < ? OR (r.updated_at = ? AND r.subject_id > ?))';
      final rows = await db.rawQuery(
        '''$_followRows WHERE r.status=? $cursor
           ORDER BY r.updated_at DESC, r.subject_id LIMIT ?''',
        [AnimeFollowStatus.watching.name, if (lastTime != null) ...[lastTime, lastTime, result.last.subjectId], batch],
      );
      result.addAll(rows.map(_follow));
      if (rows.length < batch) return result;
      lastTime = result.last.updatedAt.microsecondsSinceEpoch;
    }
  });

  /// 维护只取 Bangumi 编号。按主键接续，避免每轮读取全部追番元数据。
  Future<({List<String> keys, bool Function() current})> watchingBangumiPage(String cursor, int limit) => _run((db) async {
    final rows = await db.rawQuery(
      '''SELECT subject_id FROM anime_follow
         WHERE subject_id > ? AND subject_id GLOB 'bgm:[1-9]*'
           AND status=? AND length(subject_id)<=14 AND substr(subject_id,5) NOT GLOB '*[^0-9]*'
         ORDER BY subject_id LIMIT ?''',
      [cursor, AnimeFollowStatus.watching.name, RangeError.checkValueInInterval(limit, 1, 64)],
    );
    final revision = _store.followRevision;
    return (
      keys: [for (final row in rows) row['subject_id'] as String],
      current: () => _closing == null && identical(revision, _store.followRevision),
    );
  });

  @override
  Future<void> saveProgress(AnimeWatchProgress progress) => _write(
    (db) => db.transaction((tx) async {
      if ((await _settings(tx)).incognito) return;
      // 拉取的已看状态来自先前的预览。核对与写入必须在同一事务，否则可能冲掉刚保存的播放。
      if (progress.syncedAt != null) {
        final previous = await tx.query(
          'anime_progress',
          columns: ['last_played_at'],
          where: 'subject_id=? AND episode_id=?',
          whereArgs: [progress.subjectId, progress.episodeId],
        );
        if (previous.isNotEmpty && previous.single['last_played_at'] != progress.lastPlayedAt?.microsecondsSinceEpoch) {
          throw StateError('本机播放进度已变化，请重新预览');
        }
      }
      if (!await _allowAfterDeletion(
        tx,
        progress.subjectId,
        progress.updatedAt,
        episodeId: progress.episodeId,
        lastPlayedAt: progress.lastPlayedAt,
      )) {
        return;
      }
      if (progress.subject case final subject?) {
        if (subject.subjectId != progress.subjectId) throw const FormatException('历史编号不符');
        await _saveSubject(tx, subject);
      }
      // 同一集换源后仍是一条进度。按复合主键就地更新，迟到的旧进度不回拨。
      await tx.rawInsert(
        '''
      INSERT INTO anime_progress(subject_id, episode_id, updated_at, last_played_at, next_episode_id,
                                 completed, playback_completed, search, data)
      VALUES (?,?,?,?,?,?,?,?,?)
      ON CONFLICT(subject_id, episode_id) DO UPDATE SET updated_at=excluded.updated_at,
        last_played_at=excluded.last_played_at, next_episode_id=excluded.next_episode_id,
        completed=excluded.completed, playback_completed=excluded.playback_completed, search=excluded.search, data=excluded.data
      WHERE excluded.updated_at >= anime_progress.updated_at''',
        [
          progress.subjectId,
          progress.episodeId,
          progress.updatedAt.microsecondsSinceEpoch,
          progress.lastPlayedAt?.microsecondsSinceEpoch,
          progress.nextEpisode?.episodeId,
          progress.completed ? 1 : 0,
          progress.playbackCompleted ? 1 : 0,
          _search([progress.subjectId, progress.episodeTitle, progress.episodeNumber.toString()]),
          jsonEncode(progress),
        ],
      );
    }),
  );

  @override
  Future<Map<String, int>> countCompletedEpisodes(Set<String> subjectIds) {
    RangeError.checkValueInInterval(subjectIds.length, 0, AnimeWatchListShare.maxItems);
    if (subjectIds.isEmpty) return Future.value(const {});
    final ids = subjectIds.toList(growable: false);
    return _run((db) async {
      final rows = await db.rawQuery(
        '''SELECT subject_id, COUNT(*) AS watched FROM anime_progress
           WHERE subject_id IN (${List.filled(ids.length, '?').join(',')}) AND completed=1 GROUP BY subject_id''',
        ids,
      );
      return {for (final row in rows) row['subject_id'] as String: row['watched'] as int};
    });
  }

  @override
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId) => _run((db) async {
    final rows = await db.rawQuery('$_progressRows WHERE r.subject_id=? AND r.episode_id=?', [subjectId, episodeId]);
    return rows.isEmpty ? null : _progress(rows.single);
  });

  @override
  Future<Map<String, AnimeWatchProgress?>> loadTrackingProgress(String subjectId, Set<String> episodeIds) {
    final ids = episodeIds.toList(growable: false);
    return _run((db) async {
      final result = <String, AnimeWatchProgress?>{};
      for (var start = 0; start < ids.length; start += 128) {
        final part = ids.skip(start).take(128).toList();
        final keys = List.filled(part.length, '?').join(',');
        final rows = await db.rawQuery('''
          SELECT episode_id, data FROM anime_progress WHERE subject_id=? AND episode_id IN ($keys)
          UNION ALL
          SELECT episode_id, NULL AS data FROM $_deletions
          WHERE kind=? AND subject_id=? AND episode_id IN ($keys)
        ''', [subjectId, ...part, AnimeSyncTombstone.history, subjectId, ...part]);
        for (final row in rows) {
          result[row['episode_id'] as String] = row['data'] == null ? null : _progress(row);
        }
      }
      return result;
    });
  }

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) =>
      _run((db) async {
        final args = <Object?>[];
        final terms = _matches(keyword, args)..add('r.last_played_at IS NOT NULL');
        final rows = await db.rawQuery(
          '$_progressRows ${_where(terms)} ORDER BY r.last_played_at DESC, r.subject_id, r.episode_id LIMIT ? OFFSET ?',
          [...args, RangeError.checkNotNegative(limit), RangeError.checkNotNegative(offset)],
        );
        return rows.map(_progress).toList();
      });

  @override
  Future<List<AnimeWatchProgress>> listContinueWatching(int limit) => _run((db) async {
    // 按真实播放时间向后扫描，在每部番的复合索引上选一行。没有未完播记录时，
    // 只认最近完播集在原线路确认过的下一集，已同步看完的下一集也排除。
    final rows = await db.rawQuery(
      '''$_progressRows WHERE r.last_played_at IS NOT NULL
         AND (r.playback_completed=0 OR r.next_episode_id IS NOT NULL)
         AND r.episode_id = (
           SELECT p.episode_id FROM anime_progress p
           WHERE p.subject_id=r.subject_id AND p.last_played_at IS NOT NULL
           ORDER BY p.playback_completed, p.last_played_at DESC, p.episode_id LIMIT 1
         )
         AND (r.playback_completed=0 OR NOT EXISTS (
           SELECT 1 FROM anime_progress n WHERE n.subject_id=r.subject_id AND n.episode_id=r.next_episode_id
             AND $_nextEpisodeSeen
         ))
         ORDER BY r.last_played_at DESC, r.subject_id, r.episode_id LIMIT ?''',
      [RangeError.checkNotNegative(limit)],
    );
    return rows.map((row) => _resumeTarget(_progress(row))).toList();
  });

  static AnimeWatchProgress _resumeTarget(AnimeWatchProgress progress) {
    if (!progress.playbackCompleted) return progress;
    final episode = progress.nextEpisode!;
    return AnimeWatchProgress(
      subjectId: progress.subjectId,
      subject: progress.subject,
      episodeId: episode.episodeId,
      seasonId: episode.seasonId,
      episodeNumber: episode.episodeNumber,
      episodeTitle: episode.titleCn.isEmpty ? episode.title : episode.titleCn,
      sourceId: progress.sourceId,
      sourceDigest: progress.sourceDigest,
      sourceRef: progress.sourceRef,
      roadKey: progress.roadKey,
      updatedAt: progress.lastPlayedAt!,
    );
  }

  @override
  Future<Map<String, AnimeTimelineProgress>> loadTimelineProgress(Set<String> subjectIds) {
    final ids = subjectIds.toList(growable: false);
    // 复合索引先按完播与否分区，每区只读一条。比较两区首行即得最近播放，无需排序全部分集。
    String latest(int completed) => '''SELECT rowid FROM anime_progress
      WHERE subject_id=w.subject_id AND playback_completed=$completed AND last_played_at IS NOT NULL
      ORDER BY last_played_at DESC, episode_id LIMIT 1''';
    return _run((db) async {
      final result = <String, AnimeTimelineProgress>{};
      for (var start = 0; start < ids.length; start += 128) {
        final part = ids.skip(start).take(128).toList();
        final rows = await db.rawQuery(
          '''WITH wanted(subject_id) AS (VALUES ${List.filled(part.length, '(?)').join(',')})
             SELECT s.data AS subject, u.data AS unfinished,
               CASE WHEN u.rowid IS NULL OR c.last_played_at > u.last_played_at
                 OR (c.last_played_at=u.last_played_at AND c.episode_id<u.episode_id)
                 THEN c.data END AS finished,
               c.next_episode_id IS NOT NULL AND n.episode_id IS NULL AS can_continue
             FROM wanted w
             LEFT JOIN anime_progress u ON u.rowid=(${latest(0)})
             LEFT JOIN anime_progress c ON c.rowid=(${latest(1)})
             LEFT JOIN anime_progress n ON n.subject_id=w.subject_id AND n.episode_id=c.next_episode_id
               AND $_nextEpisodeSeen
             LEFT JOIN anime_subject s ON s.subject_id=w.subject_id
             WHERE u.rowid IS NOT NULL OR c.rowid IS NOT NULL''',
          part,
        );
        for (final row in rows) {
          final subject = _subject(row);
          AnimeWatchProgress? read(String key) =>
              row[key] == null ? null : AnimeWatchProgress.fromJson(_decode(row[key]), subject: subject);
          final unfinished = read('unfinished');
          final played = read('finished') ?? unfinished!;
          final next = played.nextEpisode;
          var resume = unfinished;
          if (resume == null && row['can_continue'] == 1 && next != null &&
              next.subjectId == played.subjectId && next.seasonId == played.seasonId) {
            resume = _resumeTarget(played);
          }
          result[played.subjectId] = (latest: played, resume: resume);
        }
      }
      return result;
    });
  }

  @override
  Future<void> deleteHistory(String subjectId, String episodeId) =>
      _write((db) => db.transaction((tx) => _deleteHistory(tx, subjectId, episodeId)));

  @override
  Future<void> restoreDeletedHistory(AnimeWatchProgress progress) => _write(
    (db) => db.transaction((tx) async {
      if ((await _settings(tx)).incognito) throw StateError('无痕模式不恢复播放记录');
      final existing = await tx.query(
        'anime_progress',
        columns: ['updated_at'],
        where: 'subject_id=? AND episode_id=?',
        whereArgs: [progress.subjectId, progress.episodeId],
      );
      if (existing.isNotEmpty) throw StateError('播放记录已变更');
      await _revokeSingleDeletion(
        tx,
        subjectId: progress.subjectId,
        episodeId: progress.episodeId,
        editedAt: progress.lastPlayedAt ?? progress.updatedAt,
      );
      if (progress.subject case final subject?) {
        if (subject.subjectId != progress.subjectId) throw const FormatException('历史编号不符');
        await _saveSubject(tx, subject);
      }
      await tx.rawInsert(
        '''
      INSERT INTO anime_progress(subject_id, episode_id, updated_at, last_played_at, next_episode_id,
                                 completed, playback_completed, search, data)
      VALUES (?,?,?,?,?,?,?,?,?)''',
        [
          progress.subjectId,
          progress.episodeId,
          progress.updatedAt.microsecondsSinceEpoch,
          progress.lastPlayedAt?.microsecondsSinceEpoch,
          progress.nextEpisode?.episodeId,
          progress.completed ? 1 : 0,
          progress.playbackCompleted ? 1 : 0,
          _search([progress.subjectId, progress.episodeTitle, progress.episodeNumber.toString()]),
          jsonEncode(progress),
        ],
      );
    }),
  );

  @override
  Future<void> clearHistory() => _write(
    (db) => db.transaction((tx) async {
      await _markHistoryCleared(tx);
      // 清空前先用进度确定本次涉及的番剧，保留本就没有历史的其他记录。
      await tx.delete(
        'anime_subject',
        where: '''$_localWithoutOtherLinks
          AND EXISTS (SELECT 1 FROM anime_progress WHERE subject_id=anime_subject.subject_id)''',
      );
      await tx.delete('anime_progress');
    }),
  );

  @override
  Future<void> saveSegment(AnimeOpEdSegment segment) => _put('anime_segment', {
    'subject_id': segment.subjectId,
    'season_id': segment.seasonId,
    'cut_key': segment.cutKey,
  }, segment);

  @override
  Future<AnimeOpEdSegment?> loadSegment(String subjectId, String seasonId, String cutKey) => _get(
    'anime_segment',
    AnimeOpEdSegment.fromJson,
    'subject_id=? AND season_id=? AND cut_key=?',
    [subjectId, seasonId, cutKey],
  );

  AnimeSourceBinding _checkedBinding(AnimeSourceBinding binding) {
    if (binding.searchAlias.isNotEmpty && !AnimeSyncLocalFollow.isPortableTitle(binding.searchAlias)) {
      throw const FormatException('片源检索词无效');
    }
    return binding;
  }

  @override
  Future<void> saveSourceBinding(AnimeSourceBinding binding) =>
      _put('anime_source_binding', {'subject_id': binding.subjectId, 'source_id': binding.sourceId}, _checkedBinding(binding));

  @override
  Future<List<AnimeSourceBinding>> listSourceBindings(String subjectId) =>
      _list('anime_source_binding', (row) => _checkedBinding(AnimeSourceBinding.fromJson(row)), 'source_id',
          where: 'subject_id=?', args: [subjectId]);

  /// 恢复下载只需原来源的别名。按任务数分批读取，不按番剧逐个查库。
  Future<Map<(String, String), AnimeSourceBinding>> loadDownloadBindings(Set<(String, String)> targets) =>
      _run((db) async {
        final result = <(String, String), AnimeSourceBinding>{};
        final keys = targets.toList();
        for (var i = 0; i < keys.length; i += 128) {
          final part = keys.skip(i).take(128).toList();
          final rows = await db.rawQuery(
            '''
            WITH wanted(subject_id, source_id) AS (VALUES ${List.filled(part.length, '(?,?)').join(',')})
            SELECT b.data FROM wanted w JOIN anime_source_binding b
            ON b.subject_id=w.subject_id AND b.source_id=w.source_id''',
            [for (final key in part) ...[key.$1, key.$2]],
          );
          for (final row in rows) {
            final value = _checkedBinding(AnimeSourceBinding.fromJson(_decode(row['data'])));
            result[(value.subjectId, value.sourceId)] = value;
          }
        }
        return result;
      });

  @override
  Future<void> saveRouteStat(AnimeRouteStat stat) =>
      _put('anime_route_stat', {'source_id': stat.sourceId, 'road_key': stat.roadKey}, stat);

  @override
  Future<List<AnimeRouteStat>> listRouteStats(String sourceId) =>
      _list('anime_route_stat', AnimeRouteStat.fromJson, 'road_key', where: 'source_id=?', args: [sourceId]);

  @override
  Future<void> saveSearchHistory(AnimeSearchHistoryItem item) => _run(
    (db) => db.transaction((tx) async {
      if ((await _settings(tx)).incognito || item.keyword.trim().isEmpty) return;
      await tx.insert('anime_search_history', {
        'keyword': item.keyword,
        'updated_at': item.updatedAt.microsecondsSinceEpoch,
        'data': jsonEncode(item),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await tx.delete(
        'anime_search_history',
        where: '''
      keyword IN (SELECT keyword FROM anime_search_history ORDER BY updated_at DESC, keyword LIMIT -1 OFFSET ?)
    ''',
        whereArgs: [searchHistoryLimit],
      );
    }),
  );

  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() =>
      _list('anime_search_history', AnimeSearchHistoryItem.fromJson, 'updated_at DESC, keyword');

  @override
  Future<void> deleteSearchHistory(String keyword) => _delete('anime_search_history', 'keyword=?', [keyword]);

  @override
  Future<void> clearSearchHistory() => _delete('anime_search_history');

  @override
  Future<void> saveDanmakuMap(AnimeDanmakuMap mapping) =>
      _put('anime_danmaku_map', {'subject_id': mapping.subjectId, 'episode_id': mapping.episodeId}, mapping);

  @override
  Future<AnimeDanmakuMap?> loadDanmakuMap(String subjectId, String episodeId) =>
      _get('anime_danmaku_map', AnimeDanmakuMap.fromJson, 'subject_id=? AND episode_id=?', [subjectId, episodeId]);

  @override
  Future<void> saveShieldRule(AnimeShieldRule rule) => _put('anime_shield_rule', {'rule_id': rule.ruleId}, rule);

  @override
  Future<List<AnimeShieldRule>> listShieldRules() => _list('anime_shield_rule', AnimeShieldRule.fromJson, 'rule_id');

  @override
  Future<void> deleteShieldRule(String ruleId) => _write(
    (db) => db.transaction((tx) async {
      if (await tx.delete('anime_shield_rule', where: 'rule_id=?', whereArgs: [ruleId]) == 0) return;
      // 删除标记不含原词；限制最近一千条，避免反复编辑无限积累。
      await tx.insert('anime_sync_pending', {
        'kind': 'shield',
        'id': ruleId,
        'data': jsonEncode(AnimeSyncShield(ruleId: ruleId, updatedAt: DateTime.now().toUtc(), deleted: true)),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await tx.execute('''DELETE FROM anime_sync_pending WHERE rowid IN (
      SELECT rowid FROM anime_sync_pending WHERE kind='shield' ORDER BY rowid DESC LIMIT -1 OFFSET 1000
    )''');
    }),
  );

  @override
  Future<void> savePluginRepo(AnimePluginRepo repo) => _put('anime_plugin_repo', {'repo_id': repo.repoId}, repo);

  Future<AnimePluginRepo?> loadPluginRepo(String repoId) =>
      _get('anime_plugin_repo', AnimePluginRepo.fromJson, 'repo_id=?', [repoId]);

  @override
  Future<List<AnimePluginRepo>> listPluginRepos() => _list('anime_plugin_repo', AnimePluginRepo.fromJson, 'repo_id');

  @override
  Future<void> deletePluginRepo(String repoId) => _delete('anime_plugin_repo', 'repo_id=?', [repoId]);

  @override
  Future<void> saveInstalledRule(AnimeInstalledRule rule) => _put('anime_rule', {'rule_id': rule.ruleId}, rule);

  @override
  Future<List<AnimeInstalledRule>> listInstalledRules() => _list('anime_rule', AnimeInstalledRule.fromJson, 'rule_id');

  @override
  Future<void> deleteInstalledRule(String ruleId) => _delete('anime_rule', 'rule_id=?', [ruleId]);

  @override
  Future<List<AnimePendingRule>> listPendingRestoredRules({int offset = 0, int limit = 100}) => _run((db) async {
    if (offset < 0 || limit < 1 || limit > 200) throw ArgumentError('待审规则分页范围无效');
    final rows = await db.query(
      'anime_sync_pending',
      columns: ['data'],
      where: "kind IN ('kazumiJson', 'sxdAnime')",
      orderBy: 'kind, id',
      offset: offset,
      limit: limit,
    );
    return [for (final row in rows) _restoredRule(_decode(row['data']))];
  });

  @override
  Future<void> dismissPendingRestoredRule(AnimePendingRule rule) => _write((db) async {
    // 同名不同轨、屏蔽词删除标记和后来恢复的新版本都不能被旧确认移除。
    final changed = await db.delete(
      'anime_sync_pending',
      where: 'kind=? AND id=? AND data=?',
      whereArgs: [rule.kind, rule.ruleId, jsonEncode(rule)],
    );
    if (changed == 0) throw StateError('待审规则已变化，请刷新');
  });

  @override
  Future<AnimeWorkspaceStats> stats() => _run((db) async {
    final row = (await db.rawQuery(
      '''
      SELECT (SELECT COUNT(*) FROM anime_follow WHERE status=?) AS watching,
        (SELECT COUNT(*) FROM anime_follow) AS followed,
        (SELECT COUNT(*) FROM anime_progress WHERE completed=1) AS watched,
        (SELECT COUNT(*) FROM anime_rule) AS rules''',
      [AnimeFollowStatus.watching.name],
    )).single;
    return AnimeWorkspaceStats(
      watchingCount: row['watching'] as int,
      followCount: row['followed'] as int,
      watchedEpisodes: row['watched'] as int,
      ruleCount: row['rules'] as int,
      cacheBytes: await _store.cacheBytes(),
    );
  });
}
