import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/compact_storage.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/local/app_database.dart';

class AccountStore {
  AccountStore._(this._index, this._directory, this._reclaim);

  final Database _index;
  final String _directory;
  final bool _reclaim;

  // [人工决策-2026-11-14 11:50:24] 前台接管旧引擎遗留的连接（用户选「接管旧连接」）：11-14 用户真机上恢复会话与登录都打不开账号库
  // （SQLITE_BUSY，同一进程里跨了几个引擎，换了进程才好）。安卓上退出再进入会新建 Flutter 引擎而进程还在，sqflite 的原生连接放在进程级的表里、
  // 引擎销毁时不关；旧引擎停在写事务中间被销毁，这条连接就一直锁着库直到进程结束（模拟器上已确定复现）。reclaim 为真时账号索引与账号库用单实例打开：
  // 新引擎接回旧引擎留下的那条连接，停在事务中间的先回滚（sqflite 默认只在调试包回滚，这里显式打开），连接也不再越积越多。
  // 只给前台（main.dart）用；后台自动同步那份引擎可能和前台同时在跑，仍用独立连接，免得两份引擎共用一条连接、一方的回滚或关闭打断另一方。
  static Future<AccountStore> open({String? directory, bool reclaim = false}) async {
    final root = path.normalize(path.absolute(directory ?? await getDatabasesPath()));
    await Directory(root).create(recursive: true);
    final indexPath = path.join(root, 'account_index.db');
    final index = await databaseFactory.openDatabase(indexPath, options: OpenDatabaseOptions(version: 4, singleInstance: reclaim, rollbackActiveTransactionOnOpen: reclaim,
      onConfigure: (db) => configureCompactSqlite(path: indexPath, query: db.rawQuery, execute: db.execute),
      onOpen: (db) => reclaimCompactSqlite(path: indexPath, query: db.rawQuery, execute: db.execute),
      onCreate: (db, version) async {
        await db.execute('''
CREATE TABLE account (
  account_key TEXT PRIMARY KEY,
  source TEXT NOT NULL,
  login_id TEXT NOT NULL,
  display_name TEXT NOT NULL DEFAULT '',
  legacy_deferred INTEGER NOT NULL DEFAULT 0,
  school_id TEXT,
  adapter_id TEXT,
  adapter_version TEXT
)''');
        await db.execute('''
CREATE TABLE active_account (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  account_key TEXT NOT NULL
)''');
        await db.execute('''
CREATE TABLE legacy_claim (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  legacy_key TEXT NOT NULL,
  account_key TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('claimed', 'done'))
)''');
        await db.execute('CREATE INDEX account_school_binding ON account (school_id)');
        await db.execute('CREATE INDEX account_adapter_binding ON account (adapter_id)');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          final columns = (await db.rawQuery('PRAGMA table_info(account)')).map((row) => row['name']).toSet();
          for (final column in ['school_id', 'adapter_id', 'adapter_version']) {
            if (!columns.contains(column)) await db.execute('ALTER TABLE account ADD COLUMN $column TEXT');
          }
        }
        if (oldVersion < 3) await db.execute('CREATE INDEX IF NOT EXISTS account_school_binding ON account (school_id)');
        if (oldVersion < 4) await db.execute('CREATE INDEX IF NOT EXISTS account_adapter_binding ON account (adapter_id)');
      },
    ));
    return AccountStore._(index, root, reclaim);
  }

  // URL 保留校园部署的 base path；端口、大小写和末尾斜线的等价写法共用账号库。
  AccountIdentity _normalize(AccountIdentity identity) {
    return normalizeAccountIdentity(identity);
  }

  String keyOf(AccountIdentity identity) {
    final normalized = _normalize(identity);
    return sha256.convert(utf8.encode(jsonEncode([normalized.source, normalized.loginId]))).toString();
  }

  String get _legacyPath => path.join(_directory, 'superxd.db');
  String get _legacyKey => 'superxd.db';

  Future<AccountIdentity?> currentIdentity() async {
    final rows = await _index.rawQuery('''
SELECT account.source, account.login_id FROM active_account
JOIN account ON account.account_key = active_account.account_key
WHERE active_account.id = 1 LIMIT 1
''');
    if (rows.isEmpty) return null;
    return AccountIdentity(source: rows.single['source'] as String, loginId: rows.single['login_id'] as String);
  }

  // 显示名是教务姓名，只有同步课表时才知道；登录时不知道（传空）就保留已知的。会话失效时整行会话被清，
  // 姓名靠这里在重新登录后补回。
  Future<void> activate(AccountIdentity identity, {String displayName = '', AccountAdapterBinding? binding}) async {
    final normalized = _normalize(identity);
    final key = keyOf(normalized);
    await _index.transaction((transaction) async {
      await transaction.rawInsert('''
INSERT INTO account (account_key, source, login_id, display_name) VALUES (?, ?, ?, ?)
ON CONFLICT(account_key) DO UPDATE SET display_name = CASE WHEN excluded.display_name = '' THEN account.display_name ELSE excluded.display_name END
''', [key, normalized.source, normalized.loginId, displayName]);
      if (binding != null) {
        await transaction.update('account', _bindingColumns(binding), where: 'account_key = ?', whereArgs: [key]);
      }
      await transaction.insert('active_account', {'id': 1, 'account_key': key}, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  // 旧行没有绑定时沿用内置默认学校，身份键与业务库文件名不受绑定影响。
  Future<AccountAdapterBinding?> bindingOf(AccountIdentity identity) async {
    final rows = await _index.query('account', columns: ['school_id', 'adapter_id', 'adapter_version'], where: 'account_key = ?', whereArgs: [keyOf(identity)], limit: 1);
    if (rows.isEmpty) return null;
    final row = rows.single;
    if (row['school_id'] == null && row['adapter_id'] == null && row['adapter_version'] == null) return null;
    if (row['school_id'] is! String || row['adapter_id'] is! String || row['adapter_version'] is! String) {
      throw const FormatException('教务适配绑定不完整');
    }
    return AccountAdapterBinding(schoolId: row['school_id'] as String, adapterId: row['adapter_id'] as String, adapterVersion: row['adapter_version'] as String);
  }

  Future<Set<String>> boundCatalogSchools() async {
    final rows=await _index.rawQuery("SELECT DISTINCT school_id FROM account WHERE school_id LIKE 'catalog:%'");
    return {for(final row in rows) row['school_id'] as String};
  }

  Future<int> bindingCountForAdapter(String adapterId) async {
    final rows = await _index.rawQuery('SELECT COUNT(*) AS count FROM account WHERE adapter_id = ?', [adapterId]);
    return rows.single['count'] as int;
  }

  Future<int> bindingCountForSchool(String schoolId) async {
    final rows = await _index.rawQuery('SELECT COUNT(*) AS count FROM account WHERE school_id = ?', [schoolId]);
    return (rows.single['count'] as int?) ?? 0;
  }

  Future<void> saveBinding(AccountIdentity identity, AccountAdapterBinding? binding) async {
    final updated = await _index.update('account', binding == null ? {'school_id': null, 'adapter_id': null, 'adapter_version': null} : _bindingColumns(binding), where: 'account_key = ?', whereArgs: [keyOf(identity)]);
    if (updated != 1) throw StateError('账号不存在，不能保存教务适配绑定');
  }

  Map<String, Object?> _bindingColumns(AccountAdapterBinding binding) {
    if (binding.schoolId.isEmpty || binding.adapterId.isEmpty || binding.adapterVersion.isEmpty) throw ArgumentError('教务适配绑定不能为空');
    return {'school_id': binding.schoolId, 'adapter_id': binding.adapterId, 'adapter_version': binding.adapterVersion};
  }

  Future<void> clearCurrent() async {
    await _index.delete('active_account', where: 'id = 1');
  }

  Future<String> displayNameOf(AccountIdentity identity) async {
    final rows = await _index.query('account', columns: ['display_name'], where: 'account_key = ?', whereArgs: [keyOf(identity)], limit: 1);
    return rows.isEmpty ? '' : rows.single['display_name'] as String;
  }

  Future<void> saveDisplayName(AccountIdentity identity, String displayName) async {
    await _index.update('account', {'display_name': displayName}, where: 'account_key = ?', whereArgs: [keyOf(identity)]);
  }

  // [人工决策-2026-09-24 21:10:42] 来源与教务确认账号共同归属独立库；切换保留数据，不认领无owner旧库。
  Future<AppDatabase> openAccount(AccountIdentity identity) async {
    final normalized = _normalize(identity);
    final directory = path.join(_directory, 'accounts');
    await Directory(directory).create(recursive: true);
    final database = await AppDatabase.openForAccount(databasePath: path.join(directory, '${keyOf(normalized)}.db'), identity: normalized, reclaim: _reclaim);
    if (!_reclaim) _opened.add(database);
    return database;
  }

  // 独立连接打开过的账号库（只有后台那份引擎这样开，一轮里一两个），release 时一并收回。
  final _opened = <AppDatabase>[];

  // [人工决策-2026-11-14 12:54:12] 后台引擎被系统叫停时立即收回连接（用户让两项遗留风险按最佳实践处理）：独立连接接不回来，
  // 引擎停在写事务中间被销毁，这条连接会锁住账号库直到进程结束。关连接时 sqflite 立即把它标成已关闭：进行中的事务下一句就报已关闭、
  // 整个事务回滚（账号库的事务里只有库操作，毫秒级），之后才真正关掉，所以引擎交还时一条连接、一个事务都不留，库里只有提交过的数据；
  // 这份引擎之后再碰库报的已关闭，由叫停流程当作正常停下（app_background_sync.dart 的 onTaskStopped）。重复关闭不报错。
  Future<void> release() async {
    for (final database in _opened) {
      await database.close();
    }
    _opened.clear();
    await _index.close();
  }

  Future<LegacyImportState> legacyState(AccountIdentity identity) async {
    final key = keyOf(identity);
    final claim = await _index.query('legacy_claim', where: 'id = 1', limit: 1);
    if (claim.isNotEmpty) {
      if (claim.single['account_key'] != key || claim.single['status'] == 'done') return const LegacyImportState(available: false);
      return const LegacyImportState(available: true, resumable: true);
    }
    final account = await _index.query('account', columns: ['legacy_deferred'], where: 'account_key = ?', whereArgs: [key], limit: 1);
    return LegacyImportState(available: await File(_legacyPath).exists(), deferred: account.firstOrNull?['legacy_deferred'] == 1);
  }

  Future<void> deferLegacy(AccountIdentity identity) async {
    final normalized = _normalize(identity);
    await _index.rawInsert('''
INSERT INTO account (account_key, source, login_id, legacy_deferred) VALUES (?, ?, ?, 1)
ON CONFLICT(account_key) DO UPDATE SET legacy_deferred = 1
''', [keyOf(normalized), normalized.source, normalized.loginId]);
  }

  Future<LegacyImportReport> importLegacy(AccountIdentity identity, AppDatabase target) async {
    final normalized = _normalize(identity);
    final key = keyOf(normalized);
    if (path.normalize(target.databasePath) != path.join(_directory, 'accounts', '$key.db')) throw StateError('导入目标不是该账号的数据库');
    await target.verifyOwner(normalized);
    // [人工决策-2026-09-24 21:10:42] 用户确认旧数据属于当前账号后仅认领一次；不导入旧session，不覆盖目标数据。
    // 认领先提交，目标数据及完成标记一起提交，最后更新索引完成状态。
    await _index.transaction((transaction) async {
      final claim = await transaction.query('legacy_claim', where: 'id = 1', limit: 1);
      if (claim.isNotEmpty) {
        if (claim.single['account_key'] != key || claim.single['legacy_key'] != _legacyKey) throw StateError('旧数据库已由其他账号认领');
        return;
      }
      if (!await File(_legacyPath).exists()) throw StateError('旧数据库不存在');
      await transaction.insert('legacy_claim', {'id': 1, 'legacy_key': _legacyKey, 'account_key': key, 'status': 'claimed'});
    });
    final existing = await target.legacyImportReport(_legacyKey);
    final LegacyImportReport report;
    if (existing == null) {
      if (!await File(_legacyPath).exists()) throw StateError('已认领的旧数据库不存在，无法继续导入');
      final legacy = await openReadOnlyDatabase(_legacyPath, singleInstance: false);
      try {
        report = await legacy.transaction((snapshot) => target.importLegacyRows(snapshot, legacyKey: _legacyKey, identity: normalized), exclusive: false);
      } finally {
        await legacy.close();
      }
    } else {
      report = existing;
    }
    await _index.update('legacy_claim', {'status': 'done'}, where: 'id = 1 AND account_key = ? AND legacy_key = ?', whereArgs: [key, _legacyKey]);
    return report;
  }

  // 账号库句柄由账号生命周期门面持有并关闭；索引不代持业务数据库连接。
  Future<void> close() => _index.close();
}
