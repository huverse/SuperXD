part of 'package:superxd/local/manga_database.dart';

// 仅合并当前获准使用的实例。具体书、章仍须另有本机同步生成的 remote_binding。
const _boundSources = '''(
  SELECT source_id,instance_id FROM remote_source
  UNION ALL SELECT source_id,instance_id FROM manga_plugin_source WHERE enabled=1 AND revoked=0
)''';

// v12 最多 50 个仓库，每仓 200 项。另留历史水位空间，满后明确拒绝，禁止淘汰。
const mangaPluginWatermarkLimit = 16384;

const _repoColumns = ['name TEXT', 'signing_key_id TEXT', 'signing_public_key TEXT'];

final _extensionSchema = [
  '''CREATE TABLE IF NOT EXISTS manga_search_overflow(
    ref TEXT NOT NULL, part INTEGER NOT NULL, value BLOB NOT NULL, PRIMARY KEY(ref,part)
  )''',
  'CREATE INDEX IF NOT EXISTS manga_detected_cover ON manga(cover_path) WHERE cover_path IS NOT NULL',
  'CREATE INDEX IF NOT EXISTS manga_custom_cover ON manga(custom_cover_path) WHERE custom_cover_path IS NOT NULL',
  '''CREATE TABLE IF NOT EXISTS manga_plugin_repo(
    id TEXT PRIMARY KEY NOT NULL, url TEXT NOT NULL UNIQUE, version INTEGER NOT NULL, expires_at TEXT,
    ${_repoColumns.join(',')}
  )''',
  '''CREATE TABLE IF NOT EXISTS manga_plugin_source(
    instance_id TEXT PRIMARY KEY NOT NULL, source_id TEXT UNIQUE NOT NULL CHECK(source_id<>'0'),
    plugin_id TEXT NOT NULL, repo_id TEXT NOT NULL, enabled INTEGER NOT NULL, revoked INTEGER NOT NULL,
    sha256 TEXT NOT NULL, previous_sha256 TEXT, pending_sha256 TEXT
  )''',
  'CREATE INDEX IF NOT EXISTS plugin_lookup ON manga_plugin_source(plugin_id)',
  '''CREATE TABLE IF NOT EXISTS manga_plugin_pref(
    instance_id TEXT PRIMARY KEY NOT NULL, prefs TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS manga_update_pref(
    id INTEGER PRIMARY KEY CHECK(id=1), max_content_rating INTEGER NOT NULL DEFAULT 1,
    smart_update INTEGER NOT NULL DEFAULT 1, skip_completed INTEGER NOT NULL DEFAULT 1,
    skip_unread INTEGER NOT NULL DEFAULT 0, excluded_categories TEXT NOT NULL DEFAULT '[]',
    ${_updateColumns.join(',')},
    ${_shelfColumns['manga_update_pref']!.join(',')}
  )''',
  '''CREATE TABLE IF NOT EXISTS manga_migration_log(
    id INTEGER PRIMARY KEY AUTOINCREMENT, original_id INTEGER NOT NULL, target_id INTEGER NOT NULL,
    snapshot TEXT NOT NULL, previous_cover TEXT, ${_shelfColumns['manga_migration_log']!.join(',')}
  )''',
  '''CREATE TABLE IF NOT EXISTS manga_migration_chapter(
    migration_id INTEGER NOT NULL, chapter_id INTEGER NOT NULL,
    old_read INTEGER NOT NULL, old_bookmark INTEGER NOT NULL, old_page INTEGER NOT NULL,
    new_read INTEGER NOT NULL, new_bookmark INTEGER NOT NULL, new_page INTEGER NOT NULL,
    page_index INTEGER, x REAL, y REAL, half TEXT, revision TEXT, sequence INTEGER,
    PRIMARY KEY(migration_id,chapter_id)
  )''',
  'CREATE INDEX IF NOT EXISTS manga_chapter_cursor ON chapter(manga_id,id)',
  'CREATE INDEX IF NOT EXISTS manga_upcoming ON manga(favorite,next_update,id)',
];

Future<int> _upgradeMangaIndexes(DatabaseExecutor db) async {
  var books = 0;
  // 摘要和原始文本不变。按主键读取，旧库有较长的笔记，单批限制书目数。
  for (final source in [false, true]) {
    final table = source ? 'source' : 'manga';
    var cursor = 0;
    while (true) {
      final rows = await db.rawQuery('SELECT rowid AS cursor_id,* FROM $table WHERE rowid>? ORDER BY rowid LIMIT 16', [
        cursor,
      ]);
      if (rows.isEmpty) break;
      if (!source) books += rows.length;
      final batch = db.batch();
      for (final row in rows) {
        cursor = row['cursor_id'] as int;
        final update = source
            ? {
                'search_name': mangaSearchIndexText([row['name'] as String]),
              }
            : {
                'search_title': mangaSearchTitle(row['title'] as String, mangaRowStrings(row['alt_titles'])),
                'search_author': mangaSearchIndexText([row['author'] as String? ?? '']),
                'search_artist': mangaSearchIndexText([row['artist'] as String? ?? '']),
                'search_genre': mangaSearchIndexText(mangaRowStrings(row['genre'])),
                'search_notes': mangaSearchIndexText([row['notes'] as String]),
              };
        try {
          checkMangaRow({...row, ...update}, book: !source);
        } on FormatException {
          if (source) rethrow;
          // v3 的合法长文加入紧凑串与拼音后可能越过单行上限。升级和重建均分片，不截断原文。
          // 归一化结果不可能以换行开头。内容寻址使迁源与撤销可复用同一份不可变索引。
          for (final entry in update.entries.toList()) {
            if (entry.value.length < 256) continue;
            final bytes = utf8.encode(entry.value);
            final ref = '\n${sha256.convert(bytes)}';
            for (var i = 0; i < bytes.length; i += mangaRowByteLimit ~/ 2) {
              batch.insert('manga_search_overflow', {
                'ref': ref,
                'part': i,
                'value': bytes.sublist(i, min(i + mangaRowByteLimit ~/ 2, bytes.length)),
              }, conflictAlgorithm: ConflictAlgorithm.replace);
            }
            update[entry.key] = ref;
          }
          checkMangaRow({...row, ...update}, book: true);
        }
        batch.update(table, update, where: 'rowid=?', whereArgs: [cursor]);
      }
      await batch.commit(noResult: true);
      if (rows.length < 16) break;
    }
  }
  return books;
}

typedef MangaSavedPluginSource = ({
  String pluginId,
  String instanceId,
  String repoId,
  String? repoIdentityKey,
  bool signedByPluginHub,
  bool enabled,
  bool revoked,
  String sha256,
  String? previousSha256,
  String? pendingSha256,
});

// 安装待办只保存待清理的实例标识，无偏好值和凭据。
typedef MangaPluginRegistration = ({
  bool pending,
  Set<String> plain,
  Set<String> secret,
});

typedef MangaUpdateCandidate = ({
  int id,
  String instanceId,
  MangaStatus status,
  UpdateStrategy strategy,
  int nextUpdate,
  int unread,
  bool started,
  Set<int> categories,
});

MangaStatus _status(Object? code) =>
    code is int && code >= 0 && code < MangaStatus.values.length ? MangaStatus.values[code] : MangaStatus.unknown;
UpdateStrategy _strategy(Object? code) =>
    code == UpdateStrategy.onlyFetchOnce.index ? UpdateStrategy.onlyFetchOnce : UpdateStrategy.alwaysUpdate;

const _uploadDayLimit = 12;

DateTime _campusDay(DateTime instant) {
  final local = campusInstant(instant);
  return DateTime.utc(local.year, local.month, local.day);
}

int _dayStartMs(DateTime day) => campusMoment(formatCampusDate(day), 0).millisecondsSinceEpoch;

// 输入已经按上传时刻倒序排列。每个校园日只留最新一章，保证连发不改变周期和锚点。
Map<DateTime, int> _latestByDay(Iterable<int> newestFirst) {
  final dates = <DateTime, int>{};
  for (final ms in newestFirst) {
    final day = _campusDay(DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true));
    dates.putIfAbsent(day, () => ms);
    if (dates.length == _uploadDayLimit) break;
  }
  return dates;
}

/// 先按校园日期算相隔天数。偶数个间隔的中位数四舍五入到整天。
int? computeSmartIntervalDays(List<int> chapterUploadDatesMs, {required DateTime now}) =>
    _smartCadence(chapterUploadDatesMs, now)?.interval;

({int latest, int interval})? _smartCadence(List<int> chapterUploadDatesMs, DateTime now) {
  final dates = chapterUploadDatesMs.where((ms) => ms > 0 && ms <= now.millisecondsSinceEpoch).toList()
    ..sort((a, b) => b.compareTo(a));
  final days = _latestByDay(dates).keys.toList();
  if (days.length < 2) return null;
  final gaps = [for (var i = 1; i < days.length; i++) days[i - 1].difference(days[i]).inDays]..sort();
  final median = (gaps[(gaps.length - 1) ~/ 2] + gaps[gaps.length ~/ 2] + 1) ~/ 2;
  return (latest: dates.first, interval: median.clamp(1, 90));
}

/// 过期后保留到期状态，不因每次刷新而向后平移。
int computeSmartNextUpdate(
  List<int> chapterUploadDatesMs, {
  required MangaStatus status,
  required UpdateStrategy strategy,
  required DateTime now,
}) {
  if (strategy == UpdateStrategy.onlyFetchOnce ||
      const {MangaStatus.completed, MangaStatus.cancelled, MangaStatus.dropped}.contains(status)) {
    return 0;
  }
  final cadence = _smartCadence(chapterUploadDatesMs, now);
  if (cadence == null) return 0;
  return cadence.latest + Duration(days: cadence.interval).inMilliseconds;
}

const _upcomingFilter = '''m.favorite=1 AND m.status=? AND m.update_strategy=?
    AND m.next_update>=? AND m.next_update<?''';

List<int> _upcomingArgs(DateTime start, DateTime end, {MangaUpcomingCursor? after}) => [
  MangaStatus.ongoing.index,
  UpdateStrategy.alwaysUpdate.index,
  max(_dayStartMs(start), after?.nextUpdate ?? 0),
  _dayStartMs(end),
];

// 只有两列都空才沿用官方验签。固定公钥损坏时禁止降级。
MangaRepoSigningKey? _repoKey(Map<String, Object?> row) =>
    switch ((row['signing_key_id'], row['signing_public_key'])) {
      (null, null) => null,
      (String id, String key) => MangaRepoSigningKey(keyId: id, publicKey: key),
      _ => throw const FormatException('扩展仓库签名公钥损坏'),
    };

// 远端目标留在内存中。只有确认后的事务才把远端章键解析为本机主键。
typedef MangaMigrationTarget = ({
  String instanceId,
  MihonSourceId sourceId,
  MangaRemoteMangaItem book,
  List<MangaRemoteChapterItem> chapters,
  List<int> dates,
  UpdateStrategy? strategy,
});

typedef MangaMigrationBook = ({MangaRecord book, List<MangaChapterRecord> chapters, String revision});
typedef MangaMigrationPair = ({MangaMigrationBook original, MangaMigrationBook? target, String revision});

const _migrationChanged = MangaRemoteException('书目已变化', code: MangaErrorCode.conflict);

Future<void> invalidateMigratedNotes(Transaction tx, int mangaId) async {
  final logs = await tx.query('manga_migration_log', where: 'target_id=?', whereArgs: [mangaId]);
  final batch = tx.batch();
  for (final log in logs) {
    final undo = jsonDecode(log['snapshot'] as String) as Map<String, Object?>;
    final target = undo['target'] as Map<String, Object?>?;
    final fields = undo['targetFields'] as Map<String, Object?>?;
    // 仅对按字段组撤销的新日志单独失效笔记，避免破坏旧版整组摘要。
    if (target == null || fields == null || !target.containsKey('notes')) continue;
    target
      ..remove('notes')
      ..remove('search_notes');
    fields
      ..remove('notes')
      ..remove('search_notes');
    batch.update('manga_migration_log', {'snapshot': jsonEncode(undo)}, where: 'id=?', whereArgs: [log['id']]);
  }
  if (batch.length > 0) await batch.commit(noResult: true);
}

// 与追踪绑定相同，用户主动解除再加回属于新关联。只检查保留的十条撤销日志。
Future<void> invalidateMigratedCategories(DatabaseExecutor db, {Set<int>? books, Set<int>? categories}) async {
  final logs = await db.query('manga_migration_log', columns: ['id', 'target_id', 'snapshot']);
  final batch = db.batch();
  for (final log in logs) {
    if (books != null && !books.contains(log['target_id'])) continue;
    final undo = jsonDecode(log['snapshot'] as String) as Map<String, Object?>;
    final added = undo['addedCategories'] as List<Object?>?;
    if (added == null || added.isEmpty) continue;
    final count = added.length;
    added.removeWhere((id) => categories == null || categories.contains(id));
    if (count == added.length) continue;
    batch.update('manga_migration_log', {'snapshot': jsonEncode(undo)}, where: 'id=?', whereArgs: [log['id']]);
  }
  if (batch.length > 0) await batch.commit(noResult: true);
}

extension MangaExtensionDatabase on MangaDatabase {
  Future<List<MangaExtensionRepoSummary>> pluginRepos() async => [
    for (final row in await raw.query('manga_plugin_repo', orderBy: 'rowid'))
      MangaExtensionRepoSummary(
        id: row['id'] as String,
        url: parsePluginCatalogUrl(row['url'] as String),
        repoIdentityKey: row['repo_identity_key'] as String?,
        name: row['name'] as String?,
        signingKey: _repoKey(row),
        version: row['version'] as int,
        expiresAt: row['expires_at'] == null ? null : DateTime.parse(row['expires_at'] as String).toUtc(),
      ),
  ];

  // 固定钥按授权的签名者隔离。内置验签组没有外部 pin，另存实际验过的签名者。
  static String _urlHash(Uri url) => sha256.convert(utf8.encode((url.path.isEmpty ? url.replace(path: '/') : url).toString())).toString();

  static String pluginRepoIdentity(MangaExtensionRepoSummary repo, String domain) =>
      sha256.convert(utf8.encode(jsonEncode([_urlHash(repo.url), domain, repo.signingKey?.keyId, repo.signingKey?.fingerprint]))).toString();

  Future<Set<String>> unboundPluginRepos() async => {
    for (final row in await raw.query('manga_plugin_repo', columns: ['id'], where: 'repo_identity_key IS NULL'))
      row['id'] as String,
  };

  Future<bool> pluginBelongsToRepo(String pluginId, String repoId) async => (await raw.rawQuery('''
      SELECT 1 FROM manga_plugin_source s JOIN manga_plugin_repo r USING(repo_identity_key)
      WHERE s.plugin_id=? AND r.id=? LIMIT 1''', [pluginId, repoId])).isNotEmpty;

  Future<bool> hasPluginDigest(String id) async => (await raw.rawQuery('''
      SELECT 1 FROM manga_plugin_repo JOIN manga_repo_watermark USING(repo_identity_key)
      WHERE id=? AND envelope_sha256 IS NOT NULL''', [id])).isNotEmpty;

  Future<bool> hasPendingCatalog(String id) async => (await raw.rawQuery(
      "SELECT 1 FROM manga_plugin_journal WHERE op_id=? AND op_kind='catalog'", [id])).isNotEmpty;

  // 完整信封编码后可能超过安卓单行窗口。只对未完成的提交分片回读，重放后删除。
  Future<({String id, String envelope})?> pendingPluginCatalog() async {
    final ops = await raw.rawQuery('''
      SELECT j.op_id,j.op_kind,length(j.payload_json) AS n,r.repo_identity_key AS matched
      FROM manga_plugin_journal j LEFT JOIN manga_plugin_repo r
      ON r.id=j.op_id AND r.repo_identity_key=j.repo_identity_key LIMIT 2''');
    if (ops.isEmpty) return null;
    final op = ops.single;
    final length = op['n'] as int;
    if (op['op_kind'] != 'catalog' || op['matched'] == null || length > 3 << 20) throw const FormatException('扩展待办损坏');
    final payload = StringBuffer();
    const step = 256 << 10;
    for (var i = 1; i <= length; i += step) {
      final chunk = await raw.rawQuery('SELECT substr(payload_json,?,?) AS part FROM manga_plugin_journal', [i, step]);
      payload.write(chunk.single['part']);
    }
    return (id: op['op_id'] as String, envelope: jsonDecode(payload.toString()) as String);
  }

  // 返回 false 仅表示可信旧目录，可继续查同一身份的其他镜像。其余完整性错误绝不重试。
  Future<bool> acceptPluginCatalog(
    MangaExtensionRepoSummary repo, String domain, MangaRepoSigningKey? signer, MangaExtensionCatalog? catalog,
    List<int>? envelope, {
    bool commit = false, bool cached = false, bool replay = false,
    List<({String id, MangaPluginVersion version, String digest, bool withdrawn})>? legacy,
    void Function()? authorized,
  }) => raw.transaction((tx) async {
    const conflict = MangaRemoteException('目录或扩展低于可信版本，或同版本内容已改变', code: MangaErrorCode.conflict);
    const capacity = MangaRemoteException('可信仓库或扩展记录已达上限', code: MangaErrorCode.budgetExceeded);
    final identity = pluginRepoIdentity(repo, domain);
    final previous = (await tx.query('manga_repo_watermark', where: 'repo_identity_key=?', whereArgs: [identity])).firstOrNull;
    final version = catalog?.version ?? repo.version;
    final digest = envelope == null ? null : sha256.convert(envelope).toString();
    final trusted = previous?['max_catalog_version'] as int? ?? 0;
    final priorDigest = previous?['envelope_sha256'];
    if (cached && trusted != version) throw conflict;
    if (previous != null && previous['key_id'] != '' &&
        (signer?.keyId != previous['key_id'] || signer?.fingerprint != previous['public_key_hex'])) {
      throw MangaRepoErrors.keyConflict;
    }
    if (version < max(trusted, repo.version)) return false;
    if (version == trusted && priorDigest != digest) {
      if (priorDigest != null) throw const MangaPluginDigestMismatch();
      if (cached) throw conflict;
    }

    // 老库可能已有高于最后目录的安装包。重放只完成撤回，不能据此启用低版本。
    if (replay && cached) return true;
    final ids = {...?catalog?.plugins.map((p) => p.id), ...?legacy?.map((p) => p.id)};
    final old = <String, Map<String, Object?>>{
      if (ids.isNotEmpty)
        for (final row in await tx.query('manga_plugin_watermark',
            where: 'repo_identity_key=? AND plugin_id IN (${mangaSlots(ids.length)})', whereArgs: [identity, ...ids]))
          row['plugin_id'] as String: row,
    };
    final now = DateTime.now().toUtc().toIso8601String();
    final writes = <String, Map<String, Object?>>{};
    void advance(String id, MangaPluginVersion version, String digest, bool withdrawn) {
      final last = writes[id] ?? old[id];
      final high = last == null ? null : MangaPluginVersion.parse(last['max_semver']);
      final order = high == null ? 1 : version.compareTo(high);
      final prior = last?['withdrawn_version'];
      final revoked = prior == null ? null : MangaPluginVersion.parse(prior);
      if (legacy == null && !withdrawn) {
        if (order < 0 || revoked != null && version.compareTo(revoked) <= 0) throw conflict;
        if (order == 0 && last!['package_sha256'] != digest) throw const MangaPluginDigestMismatch();
      }
      // 撤回行只撤销相同优先级的版本，不能用它替换曾登记的包摘要。
      final nextRevoked = withdrawn && (revoked == null || version.compareTo(revoked) > 0) ? version : revoked;
      final next = order > 0 ? version : high!;
      writes[id] = {
        'repo_identity_key': identity, 'plugin_id': id, 'max_semver': next.toString(),
        'package_sha256': order > 0 ? digest : last!['package_sha256'],
        'withdrawn': nextRevoked?.compareTo(next) == 0 ? 1 : 0, 'withdrawn_version': nextRevoked?.toString(),
        'updated_at': now,
      };
    }
    if (legacy != null) {
      for (final item in legacy) {
        advance(item.id, item.version, item.digest, item.withdrawn);
      }
    }
    if (catalog != null) {
      for (final item in catalog.plugins.where((p) => p.withdrawn)) {
        advance(item.id, item.version, item.sha256, true);
      }
      for (final item in catalog.current.values) {
        advance(item.id, item.version, item.sha256, false);
      }
    }
    if (!commit) return true;

    if (legacy == null && (await tx.rawQuery('''
        SELECT 1 FROM manga_plugin_source s JOIN manga_repo_watermark w USING(repo_identity_key)
        WHERE w.canonical_url_hash=? AND s.repo_identity_key<>? LIMIT 1''', [_urlHash(repo.url), identity])).isNotEmpty) {
      throw const MangaRemoteException('该地址仍有关联其他签名者的扩展', code: MangaErrorCode.conflict);
    }
    Future<int> count(String table) async => Sqflite.firstIntValue(await tx.rawQuery('SELECT COUNT(*) FROM $table'))!;
    if (previous == null && await count('manga_repo_watermark') >= 512 ||
        ids.length > old.length && await count('manga_plugin_watermark') + ids.length - old.length > mangaPluginWatermarkLimit) {
      throw capacity;
    }
    authorized?.call();
    await _savePluginRepo(tx, repo, identity);
    final batch = tx.batch();
    batch.insert('manga_repo_watermark', {
      'repo_identity_key': identity, 'canonical_url_hash': _urlHash(repo.url), 'signature_domain': domain,
      'key_id': signer?.keyId ?? '', 'public_key_hex': signer?.fingerprint ?? '',
      'max_catalog_version': version, 'envelope_sha256': digest, 'updated_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    for (final item in writes.values) {
      batch.insert('manga_plugin_watermark', item, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    // 移除后同一签名身份重加可能更换原始地址的尾斜杠，仓库 ID 随新地址一起更新。
    batch.update('manga_plugin_source', {'repo_id': repo.id},
        where: 'repo_identity_key=? AND repo_id<>?', whereArgs: [identity, repo.id]);
    if (legacy != null) {
      for (final item in legacy) {
        batch.update('manga_plugin_source', {'repo_identity_key': identity, 'repo_id': repo.id},
            where: 'plugin_id=? AND sha256=? AND repo_identity_key IS NULL', whereArgs: [item.id, item.digest]);
      }
    }
    if (envelope != null) {
      // 水位和注册同事务提交。最多一个未完成操作，撤回及磁盘替换成功后才移除重放依据。
      batch.insert('manga_plugin_journal', {
        'op_id': repo.id, 'repo_identity_key': identity, 'op_kind': 'catalog',
        'payload_json': jsonEncode(base64Encode(envelope)), 'created_at': now,
      });
    }
    await batch.commit(noResult: true);
    authorized?.call();
    return true;
  });

  Future<void> savePluginRepo(MangaExtensionRepoSummary repo) => raw.transaction((tx) => _savePluginRepo(tx, repo, null));

  Future<void> _savePluginRepo(Transaction tx, MangaExtensionRepoSummary repo, String? identity) async {
    final rows = await tx.query('manga_plugin_repo', columns: ['id', 'url', 'version', 'signing_key_id', 'signing_public_key']);
    final old = rows.where((r) => r['id'] == repo.id).firstOrNull;
    if (repo.url.scheme != 'https' ||
        repo.url.host.isEmpty ||
        repo.url.userInfo.isNotEmpty ||
        repo.url.hasFragment ||
        repo.url.toString().length > 4096 ||
        repo.version < 0) {
      throw const FormatException('扩展仓库信息无效');
    }
    if (old == null && rows.length >= mangaRepositoryLimit) throw StateError('扩展仓库数量已满');
    if (old != null && (old['url'] != repo.url.toString() || (old['version'] as int) > repo.version)) {
      throw StateError('扩展仓库地址或版本冲突');
    }
    if (old != null && _repoKey(old) != repo.signingKey) throw StateError('扩展仓库签名公钥冲突');
    await tx.execute(
      '''
      INSERT INTO manga_plugin_repo(id,url,version,expires_at,name,signing_key_id,signing_public_key,repo_identity_key)
      VALUES(?,?,?,?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET version=excluded.version,expires_at=excluded.expires_at,name=excluded.name,
      repo_identity_key=COALESCE(excluded.repo_identity_key,repo_identity_key)''',
      [
        repo.id, repo.url.toString(), repo.version, repo.expiresAt?.toUtc().toIso8601String(),
        repo.name, repo.signingKey?.keyId, repo.signingKey?.publicKey, identity,
      ],
    );
  }

  Future<void> removePluginRepo(String id) async {
    await raw.delete('manga_plugin_repo', where: 'id=?', whereArgs: [id]);
  }

  MangaSavedPluginSource _pluginSource(Map<String, Object?> row) => (
    pluginId: row['plugin_id'] as String,
    repoId: row['repo_id'] as String,
    repoIdentityKey: row['repo_identity_key'] as String?,
    signedByPluginHub: row['key_id'] == kOfficialPluginHubKeyId && row['public_key_hex'] == kOfficialPluginHubPinnedKeyHex,
    instanceId: row['instance_id'] as String,
    enabled: row['enabled'] == 1,
    revoked: row['revoked'] == 1,
    sha256: row['sha256'] as String,
    previousSha256: row['previous_sha256'] as String?,
    pendingSha256: row['pending_sha256'] as String?,
  );

  // 只取绑定到本次安装的验签水位。仓库被移除后已安装包仍可用，未认领的旧包不继承同址新仓的公钥。
  Future<List<MangaSavedPluginSource>> pluginSources({String? instanceId}) async => [
    for (final row in await raw.rawQuery('''
      SELECT s.*, w.key_id, w.public_key_hex FROM manga_plugin_source s
      LEFT JOIN manga_repo_watermark w ON w.repo_identity_key=s.repo_identity_key
        AND w.canonical_url_hash=s.repo_id AND w.envelope_sha256 IS NOT NULL
      ${instanceId == null ? 'ORDER BY s.plugin_id,s.instance_id' : 'WHERE s.instance_id=?'}''', [?instanceId]))
      _pluginSource(row),
  ];

  Future<({MangaSavedPluginSource row, MangaPluginRegistration cleanup})?> pendingPluginRegistration() async {
    final ops = await raw.rawQuery('''
      SELECT j.payload_json, s.*
      FROM manga_plugin_journal j LEFT JOIN manga_plugin_source s
        ON s.plugin_id=j.plugin_id AND COALESCE(s.repo_identity_key,'')=j.repo_identity_key
      WHERE j.op_kind='install' AND j.op_id='install' LIMIT 1''');
    if (ops.isEmpty) return null;
    const invalid = FormatException('扩展安装待办损坏');
    final op = ops.single;
    final payload = jsonDecode(op['payload_json'] as String) as Map<String, Object?>;
    final pending = payload['pending'] as bool;
    final digest = payload['digest'];
    if (digest is! String || digest != op[pending ? 'pending_sha256' : 'sha256']) throw invalid;
    Set<String> ids(String key) {
      final values = (payload[key] as List<Object?>).cast<String>();
      if (values.length > 20 || !values.every(validMangaInstanceId)) throw invalid;
      return values.toSet();
    }
    return (row: _pluginSource(op), cleanup: (pending: pending, plain: ids('plain'), secret: ids('secret')));
  }

  Future<void> finishPluginRegistration() async {
    await raw.delete('manga_plugin_journal', where: "op_id='install' AND op_kind='install'");
  }

  Future<void> savePluginSources(
    MangaPluginManifest manifest, {
    required String repoId,
    required bool enabled,
    required bool revoked,
    String sha256 = '',
    String? previousSha256,
    String? pendingSha256,
    MangaPluginRegistration? registration,
    void Function()? authorized,
  }) => raw.transaction((tx) async {
    final id = manifest.id;
    final previous = await tx.query('manga_plugin_source', where: 'plugin_id=?', whereArgs: [id]);
    if (previous.any((r) => r['repo_id'] != repoId)) throw StateError('图源已关联其他仓库');
    final identity = previous.isNotEmpty ? previous.first['repo_identity_key'] :
        (await tx.query('manga_plugin_repo', columns: ['repo_identity_key'], where: 'id=?', whereArgs: [repoId])).firstOrNull?['repo_identity_key'];
    final ids = [for (final source in manifest.sources) source.sourceId.decimal];
    if ((await tx.query(
      'remote_source',
      where: 'source_id IN (${mangaSlots(ids.length)}) OR instance_id IN (${mangaSlots(ids.length)})',
      whereArgs: [...ids, ...manifest.sources.map((s) => s.instanceId)],
      limit: 1,
    )).isNotEmpty) {
      throw StateError('图源标识冲突');
    }
    await _detachSources(tx, id, keep: ids);
    final batch = tx.batch();
    for (final source in manifest.sources) {
      checkMangaName(source.name);
      final key = source.sourceId.decimal;
      batch.insert('manga_plugin_source', {
        'plugin_id': id,
        'instance_id': source.instanceId,
        'source_id': key,
        'repo_id': repoId, 'repo_identity_key': identity,
        'enabled': enabled && !revoked ? 1 : 0,
        'revoked': revoked ? 1 : 0,
        'sha256': sha256,
        'previous_sha256': previousSha256,
        'pending_sha256': pendingSha256,
      });
      batch.execute(
        '''
        INSERT INTO source(id,name,search_name,language) VALUES(?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET name=excluded.name,search_name=excluded.search_name,language=excluded.language''',
        [
          key,
          source.name,
          mangaSearchIndexText([source.name]),
          source.language,
        ],
      );
    }
    if (registration != null) {
      batch.insert('manga_plugin_journal', {
        'op_id': 'install', 'op_kind': 'install', 'repo_identity_key': identity ?? '', 'plugin_id': id,
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'payload_json': jsonEncode({
          'digest': registration.pending ? pendingSha256! : sha256,
          'pending': registration.pending,
          'plain': registration.plain.toList(),
          'secret': registration.secret.toList(),
        }),
      });
    }
    await batch.commit(noResult: true);
    // batch 返回后仍在注册事务内，此时撤权会连图源、旧偏好和待办一起回滚。
    authorized?.call();
  });

  Future<void> _detachSources(Transaction tx, String pluginId, {List<String> keep = const []}) async {
    // 兼容已使用按图源计数的 v13，在清除首个安装前保留旧序号上界。
    await _ensureRouteSequence(tx);
    final where = 'plugin_id=?${keep.isEmpty ? '' : ' AND source_id NOT IN (${mangaSlots(keep.length)})'}';
    final args = [pluginId, ...keep];
    for (final table in ['manga_plugin_pref', 'manga_source_state']) {
      await tx.delete(
        table,
        where: 'instance_id IN (SELECT instance_id FROM manga_plugin_source WHERE $where)',
        whereArgs: args,
      );
    }
    await tx.execute('''
      DELETE FROM source WHERE id IN (SELECT source_id FROM manga_plugin_source WHERE $where)
      AND NOT EXISTS (SELECT 1 FROM manga WHERE source_id=source.id)''', args);
    await tx.execute(
      '''
      UPDATE source SET name=?,search_name=?,language='' WHERE id IN
      (SELECT source_id FROM manga_plugin_source WHERE $where)''',
      [
        '已移除图源',
        mangaSearchIndexText(['已移除图源']),
        ...args,
      ],
    );
    await tx.delete('manga_plugin_source', where: 'plugin_id=?', whereArgs: [pluginId]);
  }

  Future<void> quarantinePlugin(String pluginId) async {
    await raw.update(
      'manga_plugin_source',
      {'enabled': 0, 'revoked': 1, 'previous_sha256': null, 'pending_sha256': null},
      where: 'plugin_id=?',
      whereArgs: [pluginId],
    );
  }

  Future<void> removePluginSources(String pluginId) => raw.transaction((tx) => _detachSources(tx, pluginId));

  Future<Map<String, String>> pluginPreferences(String instanceId) async =>
      (await pluginPreferenceSnapshot(instanceId)).values;

  Future<({Map<String, String> values, int revision})> pluginPreferenceSnapshot(String instanceId) async {
    final rows = await raw.query('manga_plugin_pref', where: 'instance_id=?', whereArgs: [instanceId]);
    if (rows.isEmpty) return (values: <String, String>{}, revision: 0);
    try {
      return (values: Map<String, String>.from(jsonDecode(rows.single['prefs'] as String) as Map<String, Object?>),
          revision: rows.single['selection_revision'] as int);
    } catch (_) {
      throw const MangaRemoteException('漫画图源偏好损坏', code: MangaErrorCode.corrupt);
    }
  }

  // 扩展图源编号只能是 js_ 加数字。保留行不关联安装，卸载后也不复用曾发布的选线修订。
  static const _routeSequence = '@route_sequence';

  Future<void> _ensureRouteSequence(Transaction tx) => tx.execute('''
    INSERT INTO manga_plugin_pref(instance_id,prefs,selection_revision)
    SELECT ?, '{}', COALESCE((SELECT MAX(selection_revision) FROM manga_plugin_pref),0)
    WHERE NOT EXISTS (SELECT 1 FROM manga_plugin_pref WHERE instance_id=?)''', [_routeSequence, _routeSequence]);

  Future<int> savePluginPreferences(String instanceId, Map<String, String> values, {
    bool routeSelection = false, void Function()? check,
  }) async {
    if (instanceId == _routeSequence) throw ArgumentError.value(instanceId);
    final row = {'instance_id': instanceId, 'prefs': jsonEncode(values)};
    checkMangaRow(row);
    return raw.transaction((tx) async {
      if (routeSelection) {
        await _ensureRouteSequence(tx);
        await tx.execute('UPDATE manga_plugin_pref SET selection_revision=selection_revision+1 WHERE instance_id=?',
            [_routeSequence]);
      }
      final rows = await tx.query('manga_plugin_pref', columns: ['selection_revision'],
          where: 'instance_id=?', whereArgs: [routeSelection ? _routeSequence : instanceId]);
      final revision = rows.firstOrNull?['selection_revision'] as int? ?? 0;
      await tx.insert('manga_plugin_pref', {...row, 'selection_revision': revision},
          conflictAlgorithm: ConflictAlgorithm.replace);
      check?.call();
      return revision;
    });
  }

  Future<int> syncPluginManga(
    String instanceId,
    MangaRemoteMangaItem manga,
    List<MangaRemoteChapterItem> chapters, {
    bool favorite = true,
    List<int> uploadDates = const [],
    MangaStatus? status,
    UpdateStrategy? strategy,
  }) => _syncBoundManga(
    instanceId,
    manga,
    chapters,
    plugin: true,
    favorite: favorite,
    uploadDates: uploadDates,
    status: status,
    strategy: strategy,
  );

  Future<MangaUpdatePreferences> updatePreferences() async {
    final rows = await raw.query('manga_update_pref', where: 'id=1');
    if (rows.isEmpty) return const MangaUpdatePreferences();
    final row = rows.single;
    return MangaUpdatePreferences(
      maxContentRating: ContentRating.values[row['max_content_rating'] as int],
      smartUpdate: row['smart_update'] == 1,
      skipCompleted: row['skip_completed'] == 1,
      skipUnread: row['skip_unread'] == 1,
      skipUnstarted: row['skip_unstarted'] == 1,
      refreshMetadata: row['refresh_metadata'] == 1,
      excludedCategoryIds: (jsonDecode(row['excluded_categories'] as String) as List<Object?>).cast<int>().toSet(),
    );
  }

  Future<void> saveUpdatePreferences(MangaUpdatePreferences value) async {
    final row = {
      'id': 1,
      'max_content_rating': value.maxContentRating.index,
      'smart_update': value.smartUpdate ? 1 : 0,
      'skip_completed': value.skipCompleted ? 1 : 0,
      'skip_unread': value.skipUnread ? 1 : 0,
      'skip_unstarted': value.skipUnstarted ? 1 : 0,
      'refresh_metadata': value.refreshMetadata ? 1 : 0,
      'excluded_categories': jsonEncode(value.excludedCategoryIds.toList()..sort()),
    };
    checkMangaRow(row);
    // 只修改筛选字段，保留独立维护的上次检查和手动备份时刻。
    final assignments = row.keys.where((name) => name != 'id').map((name) => '$name=excluded.$name');
    await raw.execute(
      'INSERT INTO manga_update_pref(${row.keys.join(',')}) VALUES(${mangaSlots(row.length)}) '
      'ON CONFLICT(id) DO UPDATE SET ${assignments.join(',')}',
      row.values.toList(),
    );
  }

  Future<List<MangaUpdateCandidate>> updateCandidates({int afterId = 0, int limit = 100}) async {
    RangeError.checkValueInInterval(limit, 1, 500);
    final rows = await raw.rawQuery(
      '''
      SELECT m.id,r.instance_id,m.status,m.update_strategy,m.next_update,
        s.unread_count,s.read_count,s.last_read,s.categories_csv
      FROM manga m NOT INDEXED
      JOIN remote_binding b ON b.manga_id=m.id AND b.chapter_id=0
      JOIN $_boundSources r ON r.source_id=m.source_id
      JOIN manga_library_summary s ON s.manga_id=m.id
      WHERE m.id>? AND m.favorite=1 ORDER BY m.id LIMIT ?''',
      [afterId, limit],
    );
    return [
      for (final row in rows)
        (
          id: row['id'] as int,
          instanceId: row['instance_id'] as String,
          nextUpdate: row['next_update'] as int,
          status: _status(row['status']),
          strategy: _strategy(row['update_strategy']),
          unread: row['unread_count'] as int,
          started: (row['read_count'] as int) > 0 || (row['last_read'] as int) > 0,
          categories: (row['categories_csv'] as String).split(',').map(int.parse).toSet(),
        ),
    ];
  }

  Future<List<MangaUpcomingDaySummary>> upcomingDaySummaries(DateTime now, {int days = 14}) async {
    RangeError.checkValueInInterval(days, 1, 365, 'days');
    final start = _campusDay(now);
    DateTime day(int offset) => start.add(Duration(days: offset));
    // 每天在索引内单独计数，整段一次提交，不读取书目或沿用旧日历的条数上限。
    final batch = raw.batch();
    for (var i = 0; i < days; i++) {
      batch.rawQuery(
        'SELECT COUNT(*) AS count FROM manga m INDEXED BY manga_upcoming WHERE $_upcomingFilter',
        _upcomingArgs(day(i), day(i + 1)),
      );
    }
    final result = await batch.commit();
    return [
      for (final (i, rows) in result.indexed)
        MangaUpcomingDaySummary(day: day(i), count: (rows as List<Map<String, Object?>>).single['count'] as int),
    ];
  }

  Future<MangaUpcomingDayPage> upcomingBooksForDay(
    DateTime day, {
    MangaUpcomingCursor? after,
    int limit = 60,
  }) async {
    _checkPage(0, limit);
    final start = DateTime.utc(day.year, day.month, day.day);
    final rows = await _upcomingRows(start, start.add(const Duration(days: 1)), limit + 1, after: after);
    final more = rows.length > limit;
    final items = await _upcomingEntries(rows.take(limit), DateTime.now().toUtc());
    return MangaUpcomingDayPage(
      day: start,
      items: items,
      hasMore: more,
      nextCursor: more
          ? MangaUpcomingCursor(nextUpdate: items.last.nextUpdate.millisecondsSinceEpoch, mangaId: items.last.mangaId)
          : null,
    );
  }

  Future<List<MangaUpcomingEntry>> upcomingBooks(DateTime now, {int days = 30}) async {
    RangeError.checkValueInInterval(days, 1, 365, 'days');
    final start = _campusDay(now);
    final rows = await _upcomingRows(start, start.add(Duration(days: days)), 1000);
    return _upcomingEntries(rows, now);
  }

  Future<List<Map<String, Object?>>> _upcomingRows(
    DateTime start,
    DateTime end,
    int limit, {
    MangaUpcomingCursor? after,
  }) => raw.rawQuery('''
    SELECT m.id,m.title,m.next_update,m.cover_path,m.custom_cover_path,COALESCE(NULLIF(s.name,''),m.source_id) AS source_name
    FROM manga m INDEXED BY manga_upcoming LEFT JOIN source s ON s.id=m.source_id
    WHERE $_upcomingFilter
    ${after == null ? '' : 'AND (m.next_update>? OR (m.next_update=? AND m.id>?))'}
    ORDER BY m.next_update,m.id LIMIT ?''', [
      ..._upcomingArgs(start, end, after: after),
      if (after != null) ...[after.nextUpdate, after.nextUpdate, after.mangaId],
      limit,
    ]);

  Future<List<MangaUpcomingEntry>> _upcomingEntries(Iterable<Map<String, Object?>> rows, DateTime now) async {
    final result = <MangaUpcomingEntry>[];
    for (final books in mangaChunks(rows)) {
      final dates = await _sampleUploadDates(raw, [for (final row in books) row['id'] as int], now.millisecondsSinceEpoch);
      result.addAll(await Future.wait(books.map((row) async {
        final id = row['id'] as int;
        final instant = DateTime.fromMillisecondsSinceEpoch(row['next_update'] as int, isUtc: true);
        return MangaUpcomingEntry(
          mangaId: id,
          title: row['title'] as String,
          nextUpdate: instant,
          day: _campusDay(instant),
          sourceName: row['source_name'] as String,
          coverPath: await mangaCoverPath(baseDirectory, row),
          intervalDays: computeSmartIntervalDays(dates[id]!, now: now),
        );
      })));
    }
    return result;
  }

  // 预览与写事务读同一份投影。标题、所属源、收藏、笔记、封面、分类、追踪和可见章节均参与修订。
  Future<MangaMigrationBook?> _migrationBook(DatabaseExecutor db, int id, {required bool preview}) async {
    final row = (await db.query('manga', where: 'id=?', whereArgs: [id])).firstOrNull;
    if (row == null) return null;
    final batch = db.batch();
    batch.query('manga_category', columns: ['category_id'], where: 'manga_id=?', whereArgs: [id], orderBy: 'category_id');
    batch.query('manga_track', where: 'manga_id=?', whereArgs: [id], orderBy: 'tracker_id');
    batch.query('excluded_scanlator', where: 'manga_id=?', whereArgs: [id], orderBy: 'scanlator');
    final related = await batch.commit();
    final categories = related[0] as List<Map<String, Object?>>;
    final tracks = related[1] as List<Map<String, Object?>>;
    final excluded = related[2] as List<Map<String, Object?>>;
    final chapters = <MangaChapterRecord>[];
    final pages = <String>[];
    var cursor = 0, count = 0;
    while (true) {
      final page = await migrationChapters(id, cursor, executor: db);
      count += page.length;
      if (count > 50000) throw const MangaRemoteException('迁源章节过多', code: MangaErrorCode.budgetExceeded);
      if (preview) chapters.addAll(page);
      pages.add(_digest([
        for (final c in page) [c.id, c.data.url, c.name, c.chapterNumber, c.read, c.bookmark, c.data.lastPageRead],
      ]));
      if (page.length < 500) break;
      cursor = page.last.id;
    }
    final revision = _digest([row, categories, tracks, excluded, pages]);
    return (
      revision: revision,
      chapters: chapters,
      book: MangaRecord(
        id: id,
        chapterFilterOverride: row['chapter_filter_override'] as int?,
        data: mangaFromRow(row, excludedScanlators: excluded.map((e) => e['scanlator'] as String)),
        coverPath: preview ? await mangaCoverPath(baseDirectory, row) : null,
        customCover: row['custom_cover_path'] != null,
        categoryIds: {for (final r in categories) r['category_id'] as int},
        tracks: [for (final r in tracks) MangaTrackRecord(mangaId: id, data: trackFromRow(r))],
      ),
    );
  }

  Future<MangaMigrationPair> migrationPair(int originalId, int targetId, MangaMigrationTarget? remote,
      {Transaction? transaction}) async {
    final db = transaction ?? raw;
    final original = await _migrationBook(db, originalId, preview: transaction == null);
    if (original == null) throw _migrationChanged;
    if (remote != null) {
      final row = (await db.query('manga', columns: ['id'], where: 'source_id=? AND remote_url=?',
          whereArgs: [remote.sourceId.decimal, remote.book.id])).firstOrNull;
      targetId = row?['id'] as int? ?? 0;
    }
    final target = targetId == 0 ? null : await _migrationBook(db, targetId, preview: transaction == null);
    if (remote == null && target?.book.data.source.isLocal != true ||
        original.book.data.source == (remote?.sourceId ?? target?.book.data.source)) {
      throw _migrationChanged;
    }
    return (
      original: original,
      target: target,
      revision: _digest([original.revision, target?.revision, remote?.sourceId.decimal, remote?.book.id, remote?.book.title]),
    );
  }

  Future<List<({String id, String key, String cacheId, String receipt})>> pendingMigrationLinks([String? id]) async {
    final rows = await raw.query('manga_pending_link',
        where: id == null ? null : 'instance_id=?', whereArgs: id == null ? null : [id]);
    return [
      for (final row in rows) (
        id: row['instance_id'] as String, key: row['book_key'] as String,
        cacheId: row['cache_id'] as String, receipt: row['receipt'] as String,
      ),
    ];
  }

  Future<void> finishMigrationLink(String id, String receipt) async {
    await raw.delete('manga_pending_link', where: 'instance_id=? AND receipt=?', whereArgs: [id, receipt]);
  }

  Future<MangaMigrationResult?> migrationReceipt(String receipt) async {
    final rows = await raw.query('manga_migration_log', orderBy: 'id DESC', limit: 10);
    for (final row in rows) {
      final snapshot = jsonDecode(row['snapshot'] as String) as Map<String, Object?>;
      if (snapshot['receipt'] == receipt) {
        return MangaMigrationResult(migrationId: row['id'] as int, originalId: row['original_id'] as int,
            targetId: row['target_id'] as int);
      }
    }
    return null;
  }

  /// 迁源只取章号、名称、身份和阅读状态，跳过页清单及不参与匹配的备忘等大字段。
  Future<List<MangaChapterRecord>> migrationChapters(int mangaId, int afterId, {DatabaseExecutor? executor}) async {
    final rows = await (executor ?? raw).rawQuery('''
      SELECT id,remote_url,name,chapter_number,is_read,bookmark,last_page_read
      FROM chapter WHERE manga_id=? AND id>? AND $_visible ORDER BY id LIMIT 500''', [mangaId, afterId]);
    return [
      for (final row in rows)
        MangaChapterRecord(
          id: row['id'] as int,
          mangaId: mangaId,
          data: BackupChapter(
            url: row['remote_url'] as String,
            name: row['name'] as String,
            chapterNumber: (row['chapter_number'] as num).toDouble(),
            read: row['is_read'] == 1,
            bookmark: row['bookmark'] == 1,
            lastPageRead: row['last_page_read'] as int,
          ),
        ),
    ];
  }

  /// 只快照此次实际改动的值。源书除收藏状态外原样保留；目标已有进度和同站追踪优先。
  Future<MangaMigrationResult> executeMigrationTransaction(
    MangaMigrationDiff diff,
    MangaMigrationOptions options, {
    MangaMigrationTarget? remote,
    String? receipt,
    String? opdsCacheId,
    void Function()? authorized,
  }) async {
    final release = <String>[];
    final result = await raw.transaction((tx) async {
      authorized?.call();
      final from = diff.originalId;
      var to = diff.targetId;
      if (receipt != null) {
        final fresh = await migrationPair(from, to, remote, transaction: tx);
        if (fresh.revision != diff.previewSnapshotRevision) throw _migrationChanged;
        authorized!();
      }
      if (remote != null) {
        to = await _syncBoundMangaIn(
          tx, remote.instanceId, remote.book, remote.chapters,
          favorite: false, plugin: remote.strategy != null, uploadDates: remote.dates,
          status: remote.book.status, strategy: remote.strategy,
          migrationReceipt: receipt, authorized: authorized,
        );
        if (diff.targetId != 0 && diff.targetId != to) throw _migrationChanged;
        if (opdsCacheId != null) {
          await tx.insert('manga_pending_link', {
            'instance_id': remote.instanceId, 'cache_id': opdsCacheId, 'book_key': remote.book.id, 'receipt': receipt!,
          });
        }
      }
      final books = await tx.query('manga', where: 'id IN (?,?)', whereArgs: [from, to]);
      if (books.length != 2) throw StateError('迁源书目无效');
      final original = books.singleWhere((r) => r['id'] == from);
      final target = books.singleWhere((r) => r['id'] == to);
      if (receipt != null && (target['title'] != diff.verifiedTitle ||
          remote != null && target['source_id'] != remote.sourceId.decimal)) {
        throw _migrationChanged;
      }
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      final undo = <String, Object?>{'receipt': ?receipt};

      Future<void> change(String key, Map<String, Object?> row, Map<String, Object?> update) async {
        if (update.isEmpty) return;
        checkMangaRow({...row, ...update}, book: true);
        undo[key] = {for (final field in update.keys) field: row[field]};
        undo['${key}Digest'] = _digest(update);
        if (receipt != null) {
          undo['${key}Fields'] = {for (final e in update.entries) e.key: _digest([e.value])};
        }
        authorized?.call();
        await tx.update('manga', update, where: 'id=?', whereArgs: [row['id']]);
      }

      if (!options.keepOriginal && original['favorite'] == 1) {
        await change('original', original, {'favorite': 0, 'favorite_at': null, 'favorite_modified_at': now ~/ 1000});
      }
      await change('target', target, {
        if (target['favorite'] != 1) ...{'favorite': 1, 'favorite_at': now, 'favorite_modified_at': now ~/ 1000},
        if (options.notes && original['notes'] != '') ...{
          'notes': original['notes'],
          'search_notes': original['search_notes'],
        },
        if (options.cover && original['custom_cover_path'] != null) 'custom_cover_path': original['custom_cover_path'],
      });

      // 分类取并集，同一个追踪器已有记录时不覆盖。撤销只撤新建的关联。
      for (final (table, field) in [
        if (options.categories) ('manga_category', 'category_id'),
        if (options.trackers) ('manga_track', 'tracker_id'),
      ]) {
        final added = await tx.rawQuery(
          '''
        SELECT * FROM $table a WHERE a.manga_id=? AND NOT EXISTS
        (SELECT 1 FROM $table b WHERE b.manga_id=? AND b.$field=a.$field)''',
          [from, to],
        );
        if (table == 'manga_track') {
          undo['trackDigests'] = {
            for (final row in added) '${row[field]}': _digest({...row, 'manga_id': to}),
          };
        } else {
          undo['addedCategories'] = [for (final row in added) row[field]];
        }
        authorized?.call();
        for (final group in mangaChunks(added)) {
          final batch = tx.batch();
          for (final row in group) {
            batch.insert(table, {...row, 'manga_id': to});
          }
          await batch.commit(noResult: true);
        }
      }
      final snapshot = jsonEncode(undo);
      checkMangaRow({'snapshot': snapshot}, book: true);
      authorized?.call();
      final id = await tx.insert('manga_migration_log', {
        'original_id': from,
        'target_id': to,
        'migrated_at': now,
        'snapshot': snapshot,
        if (options.cover && original['custom_cover_path'] != null) 'previous_cover': target['custom_cover_path'],
      });
      if (options.progress) {
        for (final matches in mangaChunks(diff.matches)) {
          // 用远端稳定键回查本批新建章，不把临时编号或列表位置直接写进撤销日志。
          final keys = {
            for (final match in matches)
              if (match.targetChapterId < 0) match.targetChapterId: remote!.chapters[-match.targetChapterId - 1].id,
          };
          final resolved = <String, int>{};
          if (keys.isNotEmpty) {
            final rows = await tx.query('chapter', columns: ['id', 'remote_url'],
                where: 'manga_id=? AND remote_url IN (${mangaSlots(keys.length)})',
                whereArgs: [to, ...keys.values]);
            for (final row in rows) {
              resolved[row['remote_url'] as String] = row['id'] as int;
            }
            if (keys.length != resolved.length) throw _migrationChanged;
          }
          // 按预览确认的配对一次快照整批，联接复核书章归属，空缺时回滚整个事务。
          final values = List.filled(matches.length, '(?,?)').join(',');
          await tx.execute(
            '''
            WITH pairs(src,dst) AS (VALUES $values)
            INSERT INTO manga_migration_chapter
            SELECT ?,d.id,d.is_read,d.bookmark,d.last_page_read,
              MAX(s.is_read,d.is_read),MAX(s.bookmark,d.bookmark),MAX(s.last_page_read,d.last_page_read),
              a.page_index,a.x,a.y,a.half,a.revision,a.sequence
            FROM pairs JOIN chapter s ON s.id=src AND s.manga_id=?
            JOIN chapter d ON d.id=dst AND d.manga_id=?
            LEFT JOIN chapter_anchor a ON a.chapter_id=d.id AND s.last_page_read>d.last_page_read''',
            [
              for (final match in matches) ...[
                match.originalChapterId, resolved[keys[match.targetChapterId]] ?? match.targetChapterId,
              ],
              id,
              from,
              to,
            ],
          );
        }
        final count = await tx.rawQuery('SELECT COUNT(*) FROM manga_migration_chapter WHERE migration_id=?', [id]);
        if (count.single.values.single != diff.matches.length) throw StateError('迁源章节已变化');
        await tx.execute(
          '''
          DELETE FROM chapter_anchor WHERE chapter_id IN
          (SELECT chapter_id FROM manga_migration_chapter WHERE migration_id=? AND page_index IS NOT NULL)''',
          [id],
        );
        await tx.execute(
          '''DELETE FROM manga_migration_chapter WHERE migration_id=?
          AND old_read=new_read AND old_bookmark=new_bookmark AND old_page=new_page''',
          [id],
        );
        await _applyChapterState(tx, id, 'new_read,new_bookmark,new_page');
      }
      await MangaDatabase.recompute(tx, to);
      const expired = 'SELECT id FROM manga_migration_log ORDER BY id DESC LIMIT -1 OFFSET 10';
      final covers = await tx.rawQuery('SELECT previous_cover FROM manga_migration_log WHERE id IN ($expired)');
      release.addAll(covers.map((r) => r['previous_cover']).whereType<String>());
      await tx.execute('DELETE FROM manga_migration_log WHERE id IN ($expired)');
      await tx.execute(
        'DELETE FROM manga_migration_chapter WHERE migration_id<(SELECT MIN(id) FROM manga_migration_log)',
      );
      authorized?.call();
      return MangaMigrationResult(migrationId: id, originalId: from, targetId: to);
    });

    for (final cover in release) {
      await discardUnreferencedCover(cover);
    }
    return result;
  }

  Future<void> _applyChapterState(Transaction tx, int id, String columns) => tx.execute(
    '''
    UPDATE chapter SET (is_read,bookmark,last_page_read)=(
      SELECT $columns FROM manga_migration_chapter WHERE migration_id=? AND chapter_id=chapter.id
    ) WHERE id IN (SELECT chapter_id FROM manga_migration_chapter WHERE migration_id=?)''',
    [id, id],
  );

  String _digest(Object values) => sha256.convert(utf8.encode(jsonEncode(values))).toString();

  // 旧快照只保存追踪器编号，不能证明当前绑定仍是迁入的那条。
  Future<int> _undoTrackers(Transaction tx, int to, Map<String, Object?> undo) async {
    final digests = undo['trackDigests'] as Map<String, Object?>?;
    final ids = digests?.keys.map(int.parse) ?? (undo['manga_track'] as List<Object?>?)?.cast<int>() ?? const <int>[];
    var kept = 0;
    for (final group in mangaChunks(ids)) {
      final rows = await tx.query(
        'manga_track',
        where: 'manga_id=? AND tracker_id IN (${mangaSlots(group.length)})',
        whereArgs: [to, ...group],
      );
      final unchanged = [
        for (final row in rows)
          if (digests?['${row['tracker_id']}'] == _digest(row)) row['tracker_id'],
      ];
      kept += rows.length;
      if (unchanged.isEmpty) continue;
      // 读完或推送后可能只产生了同步意向。解绑触发器会清除意向，一并保留这些绑定。
      kept -= await tx.delete(
        'manga_track',
        where: '''manga_id=? AND tracker_id IN (${mangaSlots(unchanged.length)})
          AND NOT EXISTS (SELECT 1 FROM manga_track_intent i
            WHERE i.manga_id=manga_track.manga_id AND i.tracker_id=manga_track.tracker_id)''',
        whereArgs: [to, ...unchanged],
      );
    }
    return kept;
  }

  Future<int> rollbackMigrationTransaction(int migrationId) async {
    final release = <String>{};
    final kept = await raw.transaction((tx) async {
      final rows = await tx.query('manga_migration_log', where: 'id=?', whereArgs: [migrationId]);
      if (rows.isEmpty) throw StateError('迁源记录不存在或已撤销');
      final log = rows.single;
      if (log['previous_cover'] case final String path) release.add(path);
      final from = log['original_id'] as int;
      final to = log['target_id'] as int;
      final newer = await tx.query(
        'manga_migration_log',
        where: 'id>? AND (original_id IN (?,?) OR target_id IN (?,?))',
        whereArgs: [migrationId, from, to, from, to],
        limit: 1,
      );
      if (newer.isNotEmpty) throw const MangaRemoteException('请先撤销后续迁源', code: MangaErrorCode.conflict);
      final undo = jsonDecode(log['snapshot'] as String) as Map<String, Object?>;
      if (undo['receipt'] case final String receipt) {
        await tx.delete('remote_binding', where: 'manga_id=? AND migration_receipt=?', whereArgs: [to, receipt]);
        await tx.delete('manga_pending_link', where: 'receipt=?', whereArgs: [receipt]);
      }
      for (final (key, id) in [('original', from), ('target', to)]) {
        final fields = undo[key] as Map<String, Object?>?;
        if (fields == null) continue;
        final book = (await tx.query('manga', where: 'id=?', whereArgs: [id])).single;
        if (undo['${key}Fields'] case final Map<String, Object?> digests) {
          // 收藏和时间、笔记和检索文本分别按组恢复。改过一组不影响其余项目。
          for (final group in const [
            ['favorite', 'favorite_at', 'favorite_modified_at'],
            ['notes', 'search_notes'],
            ['custom_cover_path'],
          ]) {
            if (group.any((name) => fields.containsKey(name) && digests[name] != _digest([book[name]]))) {
              for (final name in group) {
                fields.remove(name);
              }
            }
          }
          if (fields.isEmpty) continue;
        } else if (_digest({for (final field in fields.keys) field: book[field]}) != undo['${key}Digest']) {
          throw StateError('迁源后书目信息已更改，请保留当前记录');
        }
        if (fields.containsKey('custom_cover_path') && book['custom_cover_path'] is String) {
          release.add(book['custom_cover_path'] as String);
        }
        checkMangaRow({...book, ...fields}, book: true);
        await tx.update('manga', fields, where: 'id=?', whereArgs: [id]);
      }
      // 旧日志只有分类编号，无法证明重建后仍属于这笔迁移。
      if (undo['addedCategories'] case final List<Object?> added) {
        for (final ids in mangaChunks(added)) {
          await tx.delete(
            'manga_category',
            where: 'manga_id=? AND category_id IN (${mangaSlots(ids.length)})',
            whereArgs: [to, ...ids],
          );
        }
      }
      final kept = await _undoTrackers(tx, to, undo);

      // 迁源之后另行阅读或更改书签的字段不回拨。
      await tx.execute(
        '''
        INSERT OR IGNORE INTO chapter_anchor(chapter_id,page_index,x,y,half,revision,sequence)
        SELECT chapter_id,page_index,x,y,half,revision,sequence FROM manga_migration_chapter
        JOIN chapter c ON c.id=chapter_id WHERE migration_id=? AND page_index IS NOT NULL
        AND c.last_page_read=new_page''',
        [migrationId],
      );
      await _applyChapterState(tx, migrationId, '''
        CASE WHEN is_read=new_read THEN old_read ELSE is_read END,
        CASE WHEN bookmark=new_bookmark THEN old_bookmark ELSE bookmark END,
        CASE WHEN last_page_read=new_page THEN old_page ELSE last_page_read END''');
      await MangaDatabase.recompute(tx, to);
      await tx.delete('manga_migration_chapter', where: 'migration_id=?', whereArgs: [migrationId]);
      await tx.delete('manga_migration_log', where: 'id=?', whereArgs: [migrationId]);
      return kept;
    });

    for (final path in release) {
      await discardUnreferencedCover(path);
    }
    return kept;
  }

  /// 迁源后多书可指向同一份自定义封面，另有撤销记录临时保留旧图。
  Future<Set<String>> referencedCovers(List<String> paths) async {
    final slots = mangaSlots(paths.length);
    final rows = await raw.rawQuery('''
      SELECT cover_path AS path FROM manga WHERE cover_path IN ($slots)
      UNION SELECT custom_cover_path FROM manga WHERE custom_cover_path IN ($slots)
      UNION SELECT previous_cover FROM manga_migration_log WHERE previous_cover IN ($slots)''',
      [...paths, ...paths, ...paths],
    );
    return {for (final row in rows) row['path'] as String};
  }

  Future<void> discardUnreferencedCover(String relativePath) async {
    try {
      final path = await mangaCoverPath(baseDirectory, {'cover_path': relativePath});
      if (path == null) return;
      if ((await referencedCovers([relativePath])).isEmpty) await File(path).delete();
    } catch (error, stack) {
      campusLog('[MangaCover] action=discard errorType=${error.runtimeType}\n$stack');
    }
  }
}
