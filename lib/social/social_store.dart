import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'package:superxd/domain/compact_storage.dart';
import 'package:superxd/domain/share_card.dart';

// 私信本机库（每个应用账号一份，文件见 social_spaces.dart；切换教务账号保留）：资料、好友、消息、邀请。
// 面对面私信（蓝牙）用同一套表，另开一个库 social/nearby.db（人工决策见 nearby_service.dart），好友多一列归属 owner 并按范围读，见 scopeTo。
// 时间一律存 UTC ISO 字符串；私钥不在这里，在系统安全存储（identity_vault.dart）。
// 上限：好友 500；每个好友保留最近 200 条消息；邀请保留 31 天（覆盖信箱 30 天保留期内迟到的问候）。

const friendLimit = 500;
const conversationLimit = 200;
const inviteRetention = Duration(days: 31);

class SocialFriend {
  const SocialFriend({
    required this.deviceId,
    required this.nickname,
    required this.signPublicKey,
    required this.boxPublicKey,
    required this.since,
    required this.lastActivity,
    this.remark,
    this.removed = false,
    this.lastPreview = '',
    this.unread = 0,
    this.owner,
  });
  final String deviceId;
  final String nickname;
  final String? remark;
  final String signPublicKey;
  final String boxPublicKey;
  final String since;
  final String lastActivity;
  // 对方已解除好友（发送被拒 NOT_FRIEND 或好友列表里已没有对方）；保留会话，不能再发送。
  final bool removed;
  final String lastPreview;
  final int unread;
  // 面对面好友的归属：空是这台手机自己的，账号号是并进了那个应用账号的；线上私信一律为空。
  final String? owner;
  String get displayName => remark?.isNotEmpty == true ? remark! : nickname;

  static SocialFriend fromRow(Map<String, Object?> row) => SocialFriend(
    deviceId: row['device_id'] as String,
    nickname: row['nickname'] as String,
    remark: row['remark'] as String?,
    signPublicKey: row['sign_public_key'] as String,
    boxPublicKey: row['box_public_key'] as String,
    since: row['since'] as String,
    lastActivity: row['last_activity'] as String,
    removed: row['removed'] == 1,
    lastPreview: row['last_preview'] as String,
    unread: row['unread'] as int,
    owner: row['owner'] as String?,
  );
}

enum MessageState { sending, sent, failed, received }

// 一条私信：分享卡片或系统提示（如“已成为好友”）。
class SocialMessage {
  const SocialMessage({required this.id, required this.friendId, required this.outgoing, required this.state, required this.createTime, this.card, this.system, this.error});
  final String id;
  final String friendId;
  final bool outgoing;
  final MessageState state;
  final String createTime;
  final ShareCard? card;
  // 系统提示的类型：friend_added（已成为好友）、friend_moved（对方换了设备）。
  final String? system;
  // 发送失败的错误码。
  final String? error;

  static ShareCard _decodeCard(Object rawBody) {
    try {
      return decodeShareCard(jsonDecode(decodeCompactText(rawBody)));
    } on Object {
      // 入库前已校验；库被改坏时按未知卡片显示，不让整页崩溃。
      return const UnknownShare(type: 'corrupted', version: 0);
    }
  }

  static SocialMessage fromRow(Map<String, Object?> row) {
    final rawBody = row['body'];
    return SocialMessage(
      id: row['id'] as String,
      friendId: row['friend_id'] as String,
      outgoing: row['outgoing'] == 1,
      state: MessageState.values.byName(row['state'] as String),
      createTime: row['create_time'] as String,
      card: rawBody == null ? null : _decodeCard(rawBody),
      system: row['system'] as String?,
      error: row['error'] as String?,
    );
  }
}

// bound：这台私信设备已挂到应用账号下（服务端 account_social）。旧版的库只有 registered（注册过设备），升级上来是 false，打开时补挂一次。
class SocialProfile {
  const SocialProfile({required this.nickname, required this.bound});
  final String nickname;
  final bool bound;
}

// 新手机从服务器拿到、还没收到对方资料的好友，先用这个名字（对方上线后自动发来昵称）。
String placeholderNickname(String deviceId) => '好友 ${deviceId.substring(0, 4)}';

// 面对面好友的读取范围：account 为空是没登录应用账号（只看这台手机自己的），否则另看并进这个账号的；merged 为真时新加的好友也归这个账号。
class FriendScope {
  const FriendScope({required this.account, required this.merged});
  final String? account;
  final bool merged;
}

class SocialStore {
  SocialStore._(this._database);
  static const _cardCacheLimit = 512;
  final Database _database;
  FriendScope? _scope;
  final _cardCache = <String, ({Object raw, ShareCard card})>{};

  static bool _sameRaw(Object a, Object b) {
    if (identical(a, b) || a == b) return true;
    if (a is List<int> && b is List<int>) {
      if (a.length != b.length) return false;
      for (var index = 0; index < a.length; index++) {
        if (a[index] != b[index]) return false;
      }
      return true;
    }
    return false;
  }

  SocialMessage _fromRow(Map<String, Object?> row) {
    final id = row['id'] as String;
    final rawBody = row['body'];
    ShareCard? card;
    if (rawBody != null) {
      final cached = _cardCache.remove(id);
      if (cached != null && _sameRaw(cached.raw, rawBody)) {
        _cardCache[id] = cached;
        card = cached.card;
      } else {
        card = SocialMessage._decodeCard(rawBody);
        if (_cardCache.length >= _cardCacheLimit) _cardCache.remove(_cardCache.keys.first);
        _cardCache[id] = (raw: rawBody, card: card);
      }
    }
    return SocialMessage(
      id: id,
      friendId: row['friend_id'] as String,
      outgoing: row['outgoing'] == 1,
      state: MessageState.values.byName(row['state'] as String),
      createTime: row['create_time'] as String,
      card: card,
      system: row['system'] as String?,
      error: row['error'] as String?,
    );
  }

  // 只有面对面的库设范围（线上私信每个应用账号一个库，不用）：之后读好友、未读与加好友都按它。
  void scopeTo(FriendScope scope) => _scope = scope;

  (String, List<Object?>) get _visible => switch (_scope) {
    null => ('1 = 1', const []),
    FriendScope(account: null) => ('owner IS NULL', const []),
    FriendScope(:final account) => ('(owner IS NULL OR owner = ?)', [account]),
  };

  // 单实例并回滚遗留的事务：退出再进入时接回旧引擎留下的连接（人工决策见 local/account_store.dart 的 open）。
  // 第 2 版（11-14 私信跟着应用账号）：profile 加 bound。第 3 版（11-18 面对面私信）：friend 加归属 owner、加并进账号的选择 owner_choice，线上私信的库用不到、留空。
  static Future<SocialStore> open(String path) async => SocialStore._(await databaseFactory.openDatabase(path, options: OpenDatabaseOptions(version: 4, rollbackActiveTransactionOnOpen: true, onConfigure: (database) async {
    if (path != inMemoryDatabasePath && !path.startsWith(':memory:')) {
      await configureCompactSqlite(path: path, query: database.rawQuery, execute: database.execute);
    }
  }, onUpgrade: (database, from, _) async {
    if (from < 2) await database.execute('ALTER TABLE profile ADD COLUMN bound INTEGER NOT NULL DEFAULT 0');
    if (from < 3) await _addOwners(database);
    if (from < 4) await _compressMessages(database);
  }, onOpen: (database) async {
    if (path != inMemoryDatabasePath && !path.startsWith(':memory:')) {
      await reclaimCompactSqlite(path: path, query: database.rawQuery, execute: database.execute);
    }
  }, onCreate: (database, _) async {
    await database.execute('CREATE TABLE profile (id INTEGER PRIMARY KEY CHECK(id=1), nickname TEXT NOT NULL, registered INTEGER NOT NULL, bound INTEGER NOT NULL DEFAULT 0)');
    await database.execute(
      'CREATE TABLE friend (device_id TEXT PRIMARY KEY, nickname TEXT NOT NULL, remark TEXT, sign_public_key TEXT NOT NULL, box_public_key TEXT NOT NULL, '
      'since TEXT NOT NULL, last_activity TEXT NOT NULL, removed INTEGER NOT NULL DEFAULT 0, last_preview TEXT NOT NULL DEFAULT \'\', unread INTEGER NOT NULL DEFAULT 0)',
    );
    await database.execute('CREATE INDEX friend_activity ON friend (last_activity DESC, device_id)');
    await database.execute(
      'CREATE TABLE message (id TEXT PRIMARY KEY, friend_id TEXT NOT NULL, outgoing INTEGER NOT NULL, state TEXT NOT NULL, body TEXT, system TEXT, error TEXT, create_time TEXT NOT NULL)',
    );
    await database.execute('CREATE INDEX message_conversation ON message (friend_id, create_time DESC, id DESC)');
    await database.execute('CREATE TABLE invite (invite_id TEXT PRIMARY KEY, public_key TEXT NOT NULL, create_time TEXT NOT NULL)');
    await database.execute('CREATE INDEX invite_time ON invite (create_time)');
    await _addOwners(database);
  })));

  static Future<void> _addOwners(Database database) async {
    await database.execute('ALTER TABLE friend ADD COLUMN owner TEXT');
    await database.execute('CREATE TABLE owner_choice (account_id TEXT PRIMARY KEY, merged INTEGER NOT NULL)');
  }

  static Future<void> _compressMessages(Database database) async {
    while (true) {
      final rows = await database.rawQuery("SELECT id, body FROM message WHERE typeof(body) = 'text' AND length(body) >= $compactTextMinBytes LIMIT 200");
      if (rows.isEmpty) break;
      final batch = database.batch();
      var changed = false;
      for (final row in rows) {
        final packed = encodeCompactText(row['body'] as String);
        if (packed is! String) {
          batch.update('message', {'body': packed}, where: 'id = ?', whereArgs: [row['id']]);
          changed = true;
        }
      }
      if (!changed) break;
      await batch.commit(noResult: true);
    }
  }

  Future<void> close() {
    _cardCache.clear();
    return _database.close();
  }

  Future<SocialProfile?> profile() async {
    final row = (await _database.query('profile', where: 'id = 1')).firstOrNull;
    return row == null ? null : SocialProfile(nickname: row['nickname'] as String, bound: row['bound'] == 1);
  }

  // registered 是旧版的列，跟着 bound 写（挂账号时顺带登记了设备）。
  Future<void> saveProfile(SocialProfile profile) => _database.insert('profile', {'id': 1, 'nickname': profile.nickname, 'registered': profile.bound ? 1 : 0, 'bound': profile.bound ? 1 : 0}, conflictAlgorithm: ConflictAlgorithm.replace);

  // 关闭私信：清空本机全部私信数据。
  Future<void> clear() async {
    _cardCache.clear();
    await _database.transaction((transaction) async {
      for (final table in ['profile', 'friend', 'message', 'invite', 'owner_choice']) {
        await transaction.delete(table);
      }
    });
  }

  // 按最近活动倒序；好友最多 500 个，结果有界。
  Future<List<SocialFriend>> friends() async {
    final (where, args) = _visible;
    return [for (final row in await _database.query('friend', where: where, whereArgs: args, orderBy: 'last_activity DESC, device_id', limit: friendLimit)) SocialFriend.fromRow(row)];
  }

  // 范围外的好友（面对面里并进了别的应用账号的）当作不是好友：收不下它的信、也发不过去。
  Future<SocialFriend?> friend(String deviceId) async {
    final (where, args) = _visible;
    final row = (await _database.query('friend', where: 'device_id = ? AND $where', whereArgs: [deviceId, ...args])).firstOrNull;
    return row == null ? null : SocialFriend.fromRow(row);
  }

  Future<int> friendCount() async => Sqflite.firstIntValue(await _database.rawQuery('SELECT COUNT(*) FROM friend'))!;

  // 加好友并写一条“已成为好友”提示；已是好友时只更新公钥与昵称并恢复为有效（重新扫码即重新加回）。
  Future<void> upsertFriend({required String deviceId, required String nickname, required String signPublicKey, required String boxPublicKey, required String now, required String systemId}) =>
      _database.transaction((transaction) async {
        final existing = (await transaction.query('friend', columns: ['removed'], where: 'device_id = ?', whereArgs: [deviceId])).firstOrNull;
        // 面对面：新加（或重新扫码加回）的好友归这次的范围，见 scopeTo。
        final owner = switch (_scope) {
          FriendScope(merged: true, :final account) => account,
          _ => null,
        };
        if (existing == null) {
          await transaction.insert('friend', {'device_id': deviceId, 'nickname': nickname, 'sign_public_key': signPublicKey, 'box_public_key': boxPublicKey, 'since': now, 'last_activity': now, 'last_preview': '已成为好友', 'owner': owner});
        } else {
          await transaction.update('friend', {'nickname': nickname, 'sign_public_key': signPublicKey, 'box_public_key': boxPublicKey, 'removed': 0, 'last_activity': now, 'last_preview': '已成为好友', 'owner': owner}, where: 'device_id = ?', whereArgs: [deviceId]);
          if (existing['removed'] == 0) return;
        }
        await transaction.insert('message', {'id': systemId, 'friend_id': deviceId, 'outgoing': 0, 'state': MessageState.received.name, 'system': 'friend_added', 'create_time': now}, conflictAlgorithm: ConflictAlgorithm.ignore);
      });

  Future<void> setRemark(String deviceId, String? remark) => _database.update('friend', {'remark': remark}, where: 'device_id = ?', whereArgs: [deviceId]);

  // 对方发来的资料（换设备后补昵称）。
  Future<void> setNickname(String deviceId, String nickname) => _database.update('friend', {'nickname': nickname}, where: 'device_id = ?', whereArgs: [deviceId]);

  // 好友换了设备：旧设备号的好友连同会话改挂到新设备号与新公钥，写一条「对方换了设备」。本机已经有新设备号的好友（两边都加过）时并进那一个。
  Future<void> relinkFriend({required String from, required String to, required String signPublicKey, required String boxPublicKey, required String now, required String systemId}) =>
      _database.transaction((transaction) async {
        final merged = (await transaction.query('friend', columns: ['device_id'], where: 'device_id = ?', whereArgs: [to])).isNotEmpty;
        await transaction.update('message', {'friend_id': to}, where: 'friend_id = ?', whereArgs: [from]);
        if (merged) {
          await transaction.delete('friend', where: 'device_id = ?', whereArgs: [from]);
        } else {
          await transaction.update('friend', {'device_id': to}, where: 'device_id = ?', whereArgs: [from]);
        }
        await transaction.update('friend', {'sign_public_key': signPublicKey, 'box_public_key': boxPublicKey, 'removed': 0, 'last_activity': now, 'last_preview': '对方换了设备'}, where: 'device_id = ?', whereArgs: [to]);
        await transaction.insert('message', {'id': systemId, 'friend_id': to, 'outgoing': 0, 'state': MessageState.received.name, 'system': 'friend_moved', 'create_time': now}, conflictAlgorithm: ConflictAlgorithm.ignore);
      });

  // 新手机接管后从服务器拿到的好友：本机没有才加，名字先用占位（对方上线后发来昵称），不写系统提示。好友有上限，满了不加。
  Future<void> importFriend({required String deviceId, required String signPublicKey, required String boxPublicKey, required String now}) => _database.insert(
    'friend',
    {'device_id': deviceId, 'nickname': placeholderNickname(deviceId), 'sign_public_key': signPublicKey, 'box_public_key': boxPublicKey, 'since': now, 'last_activity': now},
    conflictAlgorithm: ConflictAlgorithm.ignore,
  );

  Future<void> markRemoved(String deviceId) => _database.update('friend', {'removed': 1}, where: 'device_id = ?', whereArgs: [deviceId]);

  Future<void> markRead(String deviceId) => _database.update('friend', {'unread': 0}, where: 'device_id = ? AND unread > 0', whereArgs: [deviceId]);

  // 删除好友连同会话。
  Future<void> deleteFriend(String deviceId) async {
    _cardCache.clear();
    await _database.transaction((transaction) async {
      await transaction.delete('message', where: 'friend_id = ?', whereArgs: [deviceId]);
      await transaction.delete('friend', where: 'device_id = ?', whereArgs: [deviceId]);
    });
  }

  // 写入一条卡片消息并更新会话摘要、未读数，再裁剪到每个好友 200 条。收到的消息按 id 幂等（中转至少投递一次）。
  // 未知卡片原样保留类型与版本，升级应用后仍显示为未知（内容未保存），提示对方重发。
  Future<bool> addCard({required String id, required String friendId, required bool outgoing, required MessageState state, required ShareCard card, required String now}) =>
      _database.transaction((transaction) async {
        final inserted = await transaction.insert('message', {
          'id': id,
          'friend_id': friendId,
          'outgoing': outgoing ? 1 : 0,
          'state': state.name,
          'body': encodeCompactText(jsonEncode(card is UnknownShare ? {'type': card.type, 'version': card.version, 'body': const <String, Object?>{}} : encodeShareCard(card))),
          'create_time': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        if (inserted == 0) return false;
        await transaction.rawUpdate(
          'UPDATE friend SET last_activity = ?, last_preview = ?, unread = unread + ? WHERE device_id = ?',
          [now, shareCardSummary(card), outgoing ? 0 : 1, friendId],
        );
        // 只删最旧的超出部分：按会话索引取第 200 条之后的 id。
        await transaction.rawDelete(
          'DELETE FROM message WHERE id IN (SELECT id FROM message WHERE friend_id = ? ORDER BY create_time DESC, id DESC LIMIT -1 OFFSET ?)',
          [friendId, conversationLimit],
        );
        return true;
      });

  Future<void> setState(String id, MessageState state, {String? error}) => _database.update('message', {'state': state.name, 'error': error}, where: 'id = ?', whereArgs: [id]);

  Future<SocialMessage?> message(String id) async {
    final row = (await _database.query('message', where: 'id = ?', whereArgs: [id])).firstOrNull;
    return row == null ? null : _fromRow(row);
  }

  // 会话按时间倒序分页（走 message_conversation 索引）；会话最多 200 条，一页取完。
  Future<List<SocialMessage>> conversation(String friendId) async => [
    for (final row in await _database.query('message', where: 'friend_id = ?', whereArgs: [friendId], orderBy: 'create_time DESC, id DESC', limit: conversationLimit)) _fromRow(row),
  ];

  Future<void> deleteMessage(String id) {
    _cardCache.remove(id);
    return _database.delete('message', where: 'id = ?', whereArgs: [id]);
  }

  // 应用被杀时停在“发送中”的消息，启动时改为失败，由用户点重发。
  Future<void> failInterrupted() => _database.update('message', {'state': MessageState.failed.name, 'error': 'INTERRUPTED'}, where: 'state = ?', whereArgs: [MessageState.sending.name]);

  Future<void> saveInvite(String inviteId, String publicKey, String now) =>
      _database.insert('invite', {'invite_id': inviteId, 'public_key': publicKey, 'create_time': now}, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<String?> invitePublicKey(String inviteId) async =>
      (await _database.query('invite', columns: ['public_key'], where: 'invite_id = ?', whereArgs: [inviteId])).firstOrNull?['public_key'] as String?;

  Future<void> pruneInvites(String before) => _database.delete('invite', where: 'create_time < ?', whereArgs: [before]);

  Future<int> unreadTotal() async {
    final (where, args) = _visible;
    return Sqflite.firstIntValue(await _database.rawQuery('SELECT COALESCE(SUM(unread), 0) FROM friend WHERE $where', args))!;
  }

  // ---------- 面对面好友并进应用账号（人工决策见 nearby_service.dart） ----------

  // 这个应用账号选过没有：并进为真、不并为假、还没问为空。
  Future<bool?> ownerChoice(String account) async {
    final row = (await _database.query('owner_choice', where: 'account_id = ?', whereArgs: [account])).firstOrNull;
    return row == null ? null : row['merged'] == 1;
  }

  // 这台手机自己的（还没并进任何账号的）好友有几个。
  Future<int> unownedCount() async => Sqflite.firstIntValue(await _database.rawQuery('SELECT COUNT(*) FROM friend WHERE owner IS NULL'))!;

  // 记下选择；并进时把这台手机自己的好友都归到这个账号下。
  Future<void> chooseOwner(String account, {required bool merge}) => _database.transaction((transaction) async {
    if (merge) await transaction.update('friend', {'owner': account}, where: 'owner IS NULL');
    await transaction.insert('owner_choice', {'account_id': account, 'merged': merge ? 1 : 0}, conflictAlgorithm: ConflictAlgorithm.replace);
  });

  // 应用账号注销了：删掉并进它的好友连同会话与它的选择。
  Future<void> forgetOwner(String account) async {
    _cardCache.clear();
    await _database.transaction((transaction) async {
      await transaction.rawDelete('DELETE FROM message WHERE friend_id IN (SELECT device_id FROM friend WHERE owner = ?)', [account]);
      await transaction.delete('friend', where: 'owner = ?', whereArgs: [account]);
      await transaction.delete('owner_choice', where: 'account_id = ?', whereArgs: [account]);
    });
  }
}
