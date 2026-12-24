import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/toolbox/chaoxing/chaoxing_accounts.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_client.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_credential_pack.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_http.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_models.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_store.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_vault.dart';

import 'chaoxing_fake_server.dart';

http.Response _json(Map<String, Object?> body) => http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

Matcher _failure(ChaoxingFailureCode code, Object message) =>
    throwsA(isA<ChaoxingFailure>().having((e) => e.code, 'code', code).having((e) => e.message, 'message', message));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test('登录失败优先展示 errorMsg，敏感或无效内容回退到 msg2', () async {
    Object? reason;
    final client = ChaoxingClient(
      phoneNumber: '账号甲',
      encryptedPassword: 'cipher',
      deviceCode: 'device',
      http: ChaoxingHttp(client: MockClient((_) async => _json({'status': false, 'msg2': '登录被拒绝', 'errorMsg': reason}))),
    );
    addTearDown(client.close);
    reason = '  账号 10000000000 的密码已修改  ';
    await expectLater(client.login(), _failure(ChaoxingFailureCode.login, '账号 100****0000 的密码已修改'));
    for (reason in <Object?>[
      null,
      '  ',
      {'password': 'synthetic'},
      'token=synthetic',
      '<a>链接</a>',
      '过' * 161,
    ]) {
      await expectLater(client.login(), _failure(ChaoxingFailureCode.login, '登录被拒绝'));
    }
  });

  test('用户信息缺失和 uid 无效时保留过期分类及具体原因', () async {
    Object? info;
    final client = ChaoxingClient(
      phoneNumber: '账号甲',
      encryptedPassword: 'cipher',
      deviceCode: 'device',
      http: ChaoxingHttp(client: MockClient((_) async => _json({'msg': info, 'errorMsg': '会话已在别处退出'}))),
    );
    addTearDown(client.close);
    await expectLater(client.loadAccount(), _failure(ChaoxingFailureCode.sessionExpired, '会话已在别处退出'));
    info = {'uid': 0};
    await expectLater(client.loadAccount(), _failure(ChaoxingFailureCode.sessionExpired, '会话已在别处退出'));
  });

  test('账号接口的 HTTP 错误透传安全提示但不误判登录过期', () async {
    var body = jsonEncode({'errorMsg': '请求过于频繁，请稍后再试'});
    final client = ChaoxingClient(
      phoneNumber: '账号甲',
      encryptedPassword: 'cipher',
      deviceCode: 'device',
      http: ChaoxingHttp(client: MockClient((_) async => http.Response.bytes(utf8.encode(body), 429))),
    );
    addTearDown(client.close);
    await expectLater(client.reLogin(), _failure(ChaoxingFailureCode.server, '请求过于频繁，请稍后再试'));
    await expectLater(client.loadAccount(), _failure(ChaoxingFailureCode.server, '请求过于频繁，请稍后再试'));
    for (body in ['<html></html>', jsonEncode({'errorMsg': 'cookie=private'})]) {
      await expectLater(client.login(), _failure(ChaoxingFailureCode.server, '学习通返回错误码 429'));
    }
  });

  test('用户信息刷新未下发 clientId 时，重开账号不再带旧值', () async {
    final store = await ChaoxingStore.open(inMemoryDatabasePath);
    addTearDown(store.close);
    final fake = await FakeChaoxing.create();
    fake.clientId = 'synthetic-device';
    final accounts = ChaoxingAccounts(
      store: store,
      vault: MemoryChaoxingVault(),
      transport: (cookies) => ChaoxingHttp(client: fake.client(), cookies: cookies),
    );
    final user = await accounts.signIn(phoneNumber: '13800138000', password: 'myPassword123');
    final client = (await accounts.clientFor(user.phoneNumber))!;
    addTearDown(client.close);
    expect(client.account!.clientId, fake.clientId);
    fake.clientId = null;
    await accounts.refreshAccount(client);
    expect(client.account!.clientId, isNull);
    final reopened = (await accounts.clientFor(user.phoneNumber))!;
    addTearDown(reopened.close);
    expect(reopened.account!.clientId, isNull);
  });

  test('重登拒绝只尝试一次，优先展示新原因，仍标记本机登录失效', () async {
    final store = await ChaoxingStore.open(inMemoryDatabasePath);
    addTearDown(store.close);
    var logins = 0;
    var expired = false;
    String? reason;
    final accounts = ChaoxingAccounts(
      store: store,
      vault: MemoryChaoxingVault(),
      transport: (cookies) => ChaoxingHttp(
        cookies: cookies,
        client: MockClient((request) async {
          if (request.url.toString() == chaoxingLoginUri) {
            logins++;
            return _json({'status': !expired, 'errorMsg': reason});
          }
          if (expired) return _json({'errorMsg': '原会话已失效'});
          return _json({
            'msg': {'uid': 12},
          });
        }),
      ),
    );
    await accounts.signIn(phoneNumber: '账号乙', password: 'test-only');
    final client = (await accounts.clientFor('账号乙'))!;
    addTearDown(client.close);
    expired = true;
    reason = '请使用新密码登录';
    await expectLater(accounts.refreshAccount(client), _failure(ChaoxingFailureCode.sessionExpired, '请使用新密码登录'));
    expect(logins, 2);
    expect((await accounts.record(client.phoneNumber))!.sessionExpired, isTrue);
    reason = null;
    await expectLater(accounts.refreshAccount(client), _failure(ChaoxingFailureCode.sessionExpired, '原会话已失效'));
    expect(logins, 3);
    reason = '请使用新密码登录';
    const pack = ChaoxingCredentialPack(phoneNumber: '账号丙', encryptedPassword: 'cipher', name: '同学丙', deviceCode: 'device');
    await expectLater(accounts.importOther(pack), _failure(ChaoxingFailureCode.login, '请使用新密码登录。请让对方重新生成代签码'));
  });
}
