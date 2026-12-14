import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/application/auto_sync.dart';
import 'package:superxd/application/campus_sync.dart';
import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/edu/edu_adapters.dart';
import 'package:superxd/edu/kingo_adapter.dart';
import 'package:superxd/edu/kingo_client.dart';
import 'package:superxd/edu/login_rules.dart';
import 'package:superxd/edu/parse_terms.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/credential_store.dart';

class _Credentials implements CredentialStore {
  RememberedCredential? saved;
  bool fail = false;
  @override
  Future<RememberedCredential?> read(String accountKey) async => saved;
  @override
  Future<void> delete(String accountKey) async {
    saved = null;
  }

  @override
  Future<void> write(String accountKey, RememberedCredential credential) async {
    if (fail) throw StateError('synthetic');
    saved = credential;
  }
}

const _challenge = PasswordChangeView(forced: true, prompt: '修改密码', policy: PasswordPolicy.casDefault);

class _Client extends KingoClient {
  _Client(this.force);
  final bool force;
  bool closed = false;
  @override
  void dispose() {
    closed = true;
    super.dispose();
  }

  @override
  Future<KingoLoginResult> login(String username, String password, {String captcha = ''}) async =>
      force ? const KingoLoginResult(ok: true, needsCaptcha: false, passwordChange: _challenge) : success;
  static const success = KingoLoginResult(
    ok: true,
    needsCaptcha: false,
    loginId: 'A',
    userCode: 'SYNTH_USER_CODE',
    currentXn: '2026',
    currentXq: '0',
  );
  @override
  Future<KingoLoginResult> completeForcedPasswordChange(String newPassword) async {
    if (newPassword == 'rejected') {
      throw KingoCallException(const LoginFailure(code: GatewayCode.passwordPolicyInvalid, message: '不符合规则'));
    }
    return success;
  }

  @override
  Future<({List<ParsedTerm> terms, ({String xn, String xq})? published})> listTerms() async =>
      throw KingoCallException(const LoginFailure(code: GatewayCode.sessionExpired, message: "已过期"));
  @override
  Future<KingoProfile> fetchProfile() async =>
      throw KingoCallException(const LoginFailure(code: GatewayCode.sessionExpired, message: '已过期'));
  @override
  Future<PasswordChangeView?> changePassword({
    required String account,
    required String oldPassword,
    required String newPassword,
  }) async {
    if (oldPassword == 'wrong') throw KingoCallException(const LoginFailure(code: GatewayCode.passwordWrong, message: '原密码错误'));
    return const PasswordChangeView(
      forced: false,
      prompt: '验证码',
      policy: PasswordPolicy.casDefault,
      captcha: CaptchaView(prompt: '', hint: '', contentType: 'image/png', imageBase64: 'AA=='),
    );
  }

  Completer<void>? gate;
  @override
  Future<PasswordChangeView?> submitPasswordChangeCaptcha(String code) async {
    await gate?.future;
    return null;
  }
  @override
  Future<CaptchaView> refreshPasswordChangeCaptcha() async =>
      const CaptchaView(prompt: '', hint: '', contentType: 'image/png', imageBase64: 'AQ==');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  late AccountGateway gateway;
  late _Credentials credentials;
  late List<_Client> clients;
  var force = false;
  const other = SchoolProfile(id: 'other', name: '合成学校', adapterId: 'builtin.other', origin: kingoBase);
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('edu-password-');
    clients = [];
    force = false;
    credentials = _Credentials();
    KingoAdapter make(SchoolProfile school) {
      final c = _Client(force);
      clients.add(c);
      return KingoAdapter(client: c, school: school);
    }

    gateway = AccountGateway(
      store: await AccountStore.open(directory: dir.path),
      credentials: credentials,
      adapters: EduAdapters(
        schools: const [builtinKingoSchool, other],
        factories: {'builtin.kingo': make, 'builtin.other': make},
      ),
    );
    addTearDown(() async {
      await gateway.close();
      await dir.delete(recursive: true);
    });
  });
  Future<GatewayResult<LoginView>> login({bool remember = true}) =>
      gateway.loginRemembered('A', 'OldPass123', remember: remember);
  Future<GatewayResult<PasswordChangeView?>> start({String old = 'OldPass123', int? generation}) => gateway.changeEduPassword(
    oldPassword: old,
    newPassword: 'NewPass456',
    expectedGeneration: generation ?? gateway.generation,
  );
  for (final flow in ['login', 'remember', 'adapter']) {
    test('强制改密 $flow 允许重试且只保存新密码', () async {
      if (flow != 'login') await login(remember: flow != 'remember');
      force = true;
      final result = await switch (flow) {
        'remember' => gateway.rememberWithPassword('OldPass123'),
        'adapter' => gateway.changeAdapter('other', 'OldPass123', expectedGeneration: gateway.generation),
        _ => login(),
      };
      expect(result.needsInput, 'passwordChange');
      expect((await gateway.submitLoginPasswordChange('rejected')).error?.code, GatewayCode.passwordPolicyInvalid);
      expect((await gateway.submitLoginPasswordChange('NewPass456')).ok, true);
      expect(credentials.saved!.password, 'NewPass456');
    });
  }
  test('静默恢复遇到改密，自动暂停，手动立即停止，保留本机学期与凭据', () async {
    await login();
    force = true;
    await gateway.saveAutoSyncSetting(const AutoSyncSetting(enabled: true, years: {'2026'}, contents: {SyncContent.schedule}));
    await AutoSync(gateway: gateway, clock: () => DateTime.utc(2026, 12, 1)).runIfDue();
    final status = (await gateway.readAutoSync()).data!.status;
    expect(status.state, AutoSyncState.paused);
    expect(status.message, contains('修改密码'));
    final report = await CampusSync(gateway).run(
      contents: SyncContent.values.toSet(),
      resolveSchedule: (_, _, _) async => const TakeEdu(),
      chooseBells: (_, _) async => BellsChoice.cancel,
      isActive: () => true,
    );
    expect(report.passwordChangeRequired, true);
    expect(clients, hasLength(2));
    expect(credentials.saved!.password, 'OldPass123');
    expect((await gateway.listTerms()).data, isNotEmpty);
    await start();
    await gateway.submitPasswordChangeCaptcha('1234');
    await gateway.syncTerms();
    expect(clients, hasLength(4));
  });
  test('主动改密隔离、取消、代次、失败与完成', () async {
    await login();
    final active = clients.single;
    expect(gateway.canChangePassword, true);
    expect((await start(generation: -1)).error?.code, GatewayCode.accountChanged);
    expect((await start(old: 'wrong')).error?.code, GatewayCode.passwordWrong);
    expect((await start()).needsInput, 'captcha');
    expect((await gateway.refreshPasswordChangeCaptcha()).data!.imageBase64, 'AQ==');
    await gateway.cancelPasswordChange();
    expect(clients.last.closed, true);
    expect((await gateway.submitPasswordChangeCaptcha('1234')).ok, false);
    expect(credentials.saved!.password, 'OldPass123');
    await start();
    expect((await gateway.submitPasswordChangeCaptcha('1234')).ok, true);
    expect(credentials.saved!.password, 'NewPass456');
    expect(clients.last.closed, true);
    expect(active.closed, false);
  });
  test('凭据写入前取消、替换账号与迟到的改密结果隔离', () async {
    await login();
    await start();
    final gate = Completer<void>();
    clients.last.gate = gate;
    final delayed = gateway.submitPasswordChangeCaptcha('1234');
    expect((await gateway.submitPasswordChangeCaptcha('5678')).error?.code, GatewayCode.loginBusy);
    final previous = gateway.generation;
    await login();
    expect(gateway.generation, greaterThan(previous));
    gate.complete();
    expect((await delayed).error?.code, GatewayCode.accountChanged);
    expect(credentials.saved?.password, 'OldPass123');
  });
  test('未开启记住账号时不新增凭据，退出丢弃验证码', () async {
    await login(remember: false);
    await start();
    await gateway.submitPasswordChangeCaptcha('1234');
    expect(credentials.saved, isNull);
    await start();
    await gateway.logout();
    expect(clients.last.closed, true);
    expect((await gateway.submitPasswordChangeCaptcha('1234')).ok, false);
  });
  test('改密成功但安全存储不可写时仍成功并提示', () async {
    await login();
    credentials.fail = true;
    await start();
    expect((await gateway.submitPasswordChangeCaptcha('1234')).ok, true);
    expect(gateway.takeAccountNotice(), contains('未能更新'));
  });
}
