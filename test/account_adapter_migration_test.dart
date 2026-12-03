import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/app_database.dart';

const _identity = AccountIdentity(source: 'https://campus.example.edu/base', loginId: 'student-a');
const _first = AccountAdapterBinding(schoolId: 'synthetic.school', adapterId: 'synthetic.adapter', adapterVersion: '1.0.0');
const _next = AccountAdapterBinding(schoolId: 'synthetic.school', adapterId: 'synthetic.other', adapterVersion: '2.0.0');

void main() {
  setUpAll(() { sqfliteFfiInit(); databaseFactory = databaseFactoryFfi; });

  test('真实 v1 索引升级保留身份、活动指针、库文件和旧数据，重复升级不丢绑定', () async {
    final directory = await Directory.systemTemp.createTemp('edu-binding-migration-');
    addTearDown(() => directory.delete(recursive: true));
    final key = sha256.convert(utf8.encode(jsonEncode([_identity.source, _identity.loginId]))).toString();
    final indexPath = path.join(directory.path, 'account_index.db');
    final accountPath = path.join(directory.path, 'accounts', '$key.db');
    await Directory(path.dirname(accountPath)).create();
    final business = await AppDatabase.openForAccount(databasePath: accountPath, identity: _identity);
    await business.writeSession(const SavedSession(loginId: 'student-a', displayName: '合成甲', className: '合成班', cookieJson: '{"synthetic":true}', savedAt: '2026-12-02T00:00:00Z'));
    await business.writeGrades('2026', '0', '2026-12-02T00:00:00Z', '{"synthetic":true}');
    await business.close();
    final old = await openDatabase(indexPath, version: 1, singleInstance: false, onCreate: (db, _) async {
      await db.execute("CREATE TABLE account (account_key TEXT PRIMARY KEY, source TEXT NOT NULL, login_id TEXT NOT NULL, display_name TEXT NOT NULL DEFAULT '', legacy_deferred INTEGER NOT NULL DEFAULT 0)");
      await db.execute('CREATE TABLE active_account (id INTEGER PRIMARY KEY CHECK (id = 1), account_key TEXT NOT NULL)');
      await db.execute("CREATE TABLE legacy_claim (id INTEGER PRIMARY KEY CHECK (id = 1), legacy_key TEXT NOT NULL, account_key TEXT NOT NULL, status TEXT NOT NULL CHECK (status IN ('claimed', 'done')))");
      await db.insert('account', {'account_key':key,'source':_identity.source,'login_id':_identity.loginId,'display_name':'合成甲','legacy_deferred':1});
      await db.insert('active_account', {'id':1,'account_key':key});
      await db.insert('legacy_claim', {'id':1,'legacy_key':'superxd.db','account_key':key,'status':'done'});
    });
    await old.close();
    var store = await AccountStore.open(directory: directory.path);
    expect(store.keyOf(_identity), key);
    expect((await store.currentIdentity())?.source, _identity.source);
    expect((await store.currentIdentity())?.loginId, _identity.loginId);
    expect(await store.displayNameOf(_identity), '合成甲');
    expect(await store.bindingOf(_identity), isNull);
    final opened = await store.openAccount(_identity);
    expect(opened.databasePath, accountPath);
    expect((await opened.readSession())?.cookieJson, '{"synthetic":true}');
    expect(await opened.gradesPayload('2026','0'), '{"synthetic":true}');
    await opened.close();
    await store.saveBinding(_identity, _first);
    await store.close();
    // 模拟迁移已加列但版本标记仍旧：重放只补缺列，不覆盖已有绑定。
    final replay = await openDatabase(indexPath, singleInstance: false);
    await replay.setVersion(1);
    await replay.close();
    store = await AccountStore.open(directory: directory.path);
    expect((await store.bindingOf(_identity))?.adapterId, _first.adapterId);
    expect((await store.currentIdentity())?.loginId, 'student-a');
    await store.close();
    final checked = await openReadOnlyDatabase(indexPath, singleInstance: false);
    expect(await checked.getVersion(), 4);
    expect((await checked.rawQuery("PRAGMA index_list(account)")).map((row)=>row['name']), contains('account_adapter_binding'));
    expect((await checked.query('account')).single['legacy_deferred'], 1);
    expect((await checked.query('legacy_claim')).single['status'], 'done');
    await checked.close();
  });

  test('绑定按账号保存，激活不传绑定保留，变更绑定不换身份与业务库', () async {
    final directory = await Directory.systemTemp.createTemp('edu-binding-');
    addTearDown(() => directory.delete(recursive: true));
    final store = await AccountStore.open(directory: directory.path);
    addTearDown(store.close);
    const other = AccountIdentity(source:'https://campus.example.edu/base',loginId:'student-b');
    await expectLater(store.saveBinding(_identity,_first),throwsStateError);
    await store.activate(_identity,binding:_first);
    final key = store.keyOf(_identity);
    await store.activate(other);
    expect(await store.bindingOf(other), isNull);
    await store.activate(_identity);
    expect((await store.bindingOf(_identity))?.adapterVersion, '1.0.0');
    await store.saveBinding(_identity,_next);
    expect(store.keyOf(_identity),key);
    expect((await store.bindingOf(_identity))?.adapterId,_next.adapterId);
    expect((await store.currentIdentity())?.loginId,_identity.loginId);
    await store.saveBinding(_identity,null);
    expect(await store.bindingOf(_identity),isNull);
    await store.saveBinding(_identity,_next);
    await store.clearCurrent();
    expect((await store.bindingOf(_identity))?.adapterId,_next.adapterId);
  });
}
