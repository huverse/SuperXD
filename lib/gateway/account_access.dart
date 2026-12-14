import 'package:flutter/foundation.dart';

import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/domain/sync_record.dart';

// 账号生命周期属于应用层；页面不感知 SQLite 路径、教务客户端或 cookie。
abstract class AccountAccess extends ChangeNotifier implements CampusGateway {
  bool get canChangePassword => false;
  PasswordPolicy get passwordChangePolicy => PasswordPolicy.kingoDefault;
  Future<GatewayResult<T>> _unsupported<T>() async => GatewayResult<T>(
    ok: false, source: 'local', fetchedAt: '',
    error: const GatewayError(code: GatewayCode.adapterUnsupported, message: '当前教务适配不支持修改密码'),
  );
  Future<GatewayResult<LoginView>> submitLoginPasswordChange(String newPassword) => _unsupported();
  Future<GatewayResult<PasswordChangeView?>> changeEduPassword({
    required String oldPassword, required String newPassword, required int expectedGeneration,
  }) => _unsupported();
  Future<GatewayResult<PasswordChangeView?>> submitPasswordChangeCaptcha(String code) => _unsupported();
  Future<GatewayResult<CaptchaView>> refreshPasswordChangeCaptcha() => _unsupported();
  Future<void> cancelPasswordChange() async {}
  int get generation;
  SessionView? get activeSession;
  AccountIdentity? get activeIdentity;
  AccountAdapterBinding? get activeAdapterBinding => null;
  SchoolProfile? get activeSchool => null;
  @override
  Future<GatewayResult<LoginView>> login(String account, String password, {String? schoolId});
  // 学期、课表、作息、开学日或提醒设置在本机写入成功后通知；课前提醒据此重新对账。
  Listenable get scheduleChanges => const _NoChanges();
  // 同步记录的默认实现（不接本机库的替身用）：记了不存、读出来没有；AccountGateway 转给当前账号的库。
  @override
  Future<GatewayResult<SyncRecord>> recordSync(SyncRecord record) async => GatewayResult(ok: true, data: record, source: 'local', fetchedAt: DateTime.now().toUtc().toIso8601String());
  @override
  Future<GatewayResult<List<SyncRecord>>> readSyncRecords() async => GatewayResult(ok: true, data: const [], source: 'local', fetchedAt: DateTime.now().toUtc().toIso8601String());
  Future<GatewayResult<LoginView>> loginRemembered(String account, String password, {required bool remember, String? schoolId}) => login(account, password, schoolId: schoolId);
  Future<GatewayResult<LoginView>> changeAdapter(String schoolId,String password,{required int expectedGeneration}) async =>
      const GatewayResult(ok:false,source:'local',fetchedAt:'',error:GatewayError(code:GatewayCode.adapterUnavailable,message:'此账号的教务适配不可用'));
  Future<bool> isRemembered() async => false;
  bool? peekRemembered() => null;
  // 已登录时用密码核对一次（要验证码时经 submitLoginCaptcha 接着交）后开启记住账号，不切换当前会话。
  Future<GatewayResult<LoginView>> rememberWithPassword(String password) async => const GatewayResult(
    ok: false,
    source: 'local',
    fetchedAt: '',
    error: GatewayError(code: GatewayCode.operationFailed, message: '这里不能开启记住账号'),
  );
  Future<void> forgetCredential() async {}
  Future<void> expireSession() => logout();
  String? takeAccountNotice() => null;
  Future<void> cancelLogin();
  Future<void> logout();
  Future<LegacyImportState> legacyImportState();
  Future<void> deferLegacyImport();
  Future<GatewayResult<LegacyImportReport>> importLegacy();
  Future<void> close();
}

class _NoChanges implements Listenable {
  const _NoChanges();
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}
