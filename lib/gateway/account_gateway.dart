import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart' show DatabaseException;
import 'package:synchronized/synchronized.dart';

import 'package:superxd/gateway/edu_auth.dart';
import 'package:superxd/gateway/edu_errors.dart';
import 'package:superxd/edu/kingo_client.dart';
import 'package:superxd/gateway/account_access.dart';
import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/gateway/edu_campus_gateway.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/app_database.dart';
import 'package:superxd/local/credential_store.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/domain/sync_record.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/edu/edu_adapters.dart';
import 'package:superxd/edu/kingo_adapter.dart';
import 'package:superxd/edu/script_adapter.dart';
import 'package:superxd/domain/edu_plugin.dart';

// 门面只选择固定账号上下文；协议、缓存和课表业务仍由原网关负责。
class AccountGateway extends AccountAccess implements EduSyncLease, WarmCampusGateway, EvaluationPort {
  AccountGateway({required this.store, this.clientFactory, this.credentials, DateTime Function()? now, this.adapters, this.adaptersFactory, this.schoolBindingGuard})
      : _now = now ?? DateTime.now;

  final AccountStore store;
  final CredentialStore? credentials;
  final EduAdapters? adapters;
  final EduAdapters Function()? adaptersFactory;
  final SchoolBindingGuard? schoolBindingGuard;
  String? _accountNotice;
  int _recoveryEpoch = 0;
  EduAdapter? _recoveryClient;

  @override
  String? takeAccountNotice() { final notice = _accountNotice; _accountNotice = null; return notice; }

  @override
  bool? peekRemembered() => _active?.remembered;

  @override
  Future<bool> isRemembered() async {
    final active = _active;
    if (active == null) return false;
    if (active.remembered case final cached?) return cached;
    final remembered = await credentials?.read(store.keyOf(active.identity)) != null;
    if (identical(_active, active)) active.remembered = remembered;
    return remembered;
  }

  void _cancelRecovery() {
    _recoveryEpoch++;
    final client = _recoveryClient;
    if (identical(client, _active?.gateway.adapter)) {
      client?.cancelRequests();
    } else {
      client?.dispose();
    }
    _recoveryClient = null;
  }

  @override
  Future<void> forgetCredential() => _transition.synchronized(() async {
    final active = _active;
    final identity = active?.identity;
    _cancelRecovery();
    if (identity != null) {
      active?.remembered = null;
      await credentials?.delete(store.keyOf(identity));
      if (identical(_active, active)) active?.remembered = false;
    }
  });
  final KingoClient Function()? clientFactory;
  final DateTime Function() _now;
  final Lock _transition = Lock();
  _AccountContext? _active;
  _PendingLogin? _pending;
  int _generation = 0;
  int _attemptEpoch = 0;
  int _syncCancelEpoch = 0;
  bool _changing = false;
  bool _closed = false;

  @override
  int get generation => _generation;
  @override
  SessionView? get activeSession => _active?.session;
  @override
  AccountIdentity? get activeIdentity => _active?.identity;
  @override
  SchoolProfile? get activeSchool => _active?.gateway.adapter.school;
  @override
  AccountAdapterBinding? get activeAdapterBinding {
    final adapter = _active?.gateway.adapter;
    return adapter == null ? null : AccountAdapterBinding(schoolId: adapter.school.id, adapterId: adapter.school.adapterId, adapterVersion: adapter.version);
  }

  void cancelActiveRequests() {
    _active?.gateway.adapter.cancelRequests();
    _pending?.auth.adapter.cancelRequests();
    _passwordChange?.adapter.cancelRequests();
    _recoveryClient?.cancelRequests();
  }

  // 仅中断非隔离的常规教务同步请求（用于后台自动同步转交前台时收到系统叫停/超时），不误伤同账号独立运行的前台评教操作及其触发的会话恢复（R1-12）。
  void cancelSyncRequests() {
    _syncCancelEpoch++;
    final adapter = _active?.gateway.adapter;
    if (adapter is KingoAdapter) {
      adapter.cancelSyncRequests();
    } else {
      adapter?.cancelRequests();
    }
    _pending?.auth.adapter.cancelRequests();
    _passwordChange?.adapter.cancelRequests();
    final recovery = _recoveryClient;
    if (recovery != null && (_active?.evaluationInflight ?? 0) == 0) {
      if (recovery is KingoAdapter) {
        recovery.cancelSyncRequests();
      } else {
        recovery.cancelRequests();
      }
    }
  }

  void cancelScriptRequests() {
    final adapter=_active?.gateway.adapter;
    if(adapter is ScriptAdapter)adapter.cancelRequests();
    final pending=_pending?.auth.adapter;
    if(pending is ScriptAdapter)pending.cancelRequests();
    final recovery=_recoveryClient;if(recovery is ScriptAdapter)recovery.cancelRequests();
  }

  EduAdapter _newClient({String? source, String? schoolId, AccountAdapterBinding? binding}) => clientFactory != null
      ? KingoAdapter(client: clientFactory!())
      : (adaptersFactory?.call() ?? adapters ?? const EduAdapters()).create(source: source, schoolId: schoolId, binding: binding);

  // [人工决策-2026-11-14 11:07:58] 启动不等教务（用户选「先进应用、后台重登」，大厂的离线优先做法；查明 11-14 事故另有原因后用户仍选保留）：
  // 原来本机会话行没了时，启动卡在「正在恢复账号」联网自动登录（串行九个请求、每个 25 秒，教务慢时最长近 4 分钟、不能跳过，中途退出重进从头再来），
  // 网络失败还清掉当前账号踢回登录页、本机课表也看不到。现在：会话行没了但记住了账号，直接用本机数据进应用（姓名从账号索引补），
  // 启动这一步不访问教务；第一次同步照「同步中会话失效」自动重登一次再重放（_dispatch），教务连不上只报错、不转登录（_recoverOnce）。
  // 没记住账号的照旧进登录页。
  @override
  Future<GatewayResult<SessionView>> restoreSession() async {
    final result = await _restoreLocal();
    if (result.ok || _active != null || credentials == null) return result;
    final identity = await store.currentIdentity();
    if (identity == null) return result;
    final epoch = _recoveryEpoch;
    try {
      final saved = await credentials!.read(store.keyOf(identity));
      if (saved == null || _closed || epoch != _recoveryEpoch) return result;
    } catch (error, stack) {
      campusLog('[AccountGateway] action=auto_restore errorType=${error.runtimeType}\n$stack');
      _accountNotice = '保存的鉴权数据不可用，请手动登录。';
      return result;
    }
    return _restoreLocal(remembered: identity, epoch: epoch);
  }

  // remembered：记住了这个账号，本机会话行没了也用本机数据进应用（人工决策见 restoreSession）；读凭据期间退出或换了账号就不进。
  Future<GatewayResult<SessionView>> _restoreLocal({AccountIdentity? remembered, int? epoch}) => _guard(() => _transition.synchronized(() async {
    if (_closed || (epoch != null && epoch != _recoveryEpoch)) return _loginRequired();
    final active = _active;
    if (active != null) return _ok(active.session);
    final identity = await store.currentIdentity();
    if (identity == null || (remembered != null && store.keyOf(identity) != store.keyOf(remembered))) return _loginRequired();
    final binding = await store.bindingOf(identity);
    final database = await store.openAccount(identity);
    final client = _newClient(source: identity.source, binding: binding);
    var retained = false;
    try {
      if (store.keyOf(AccountIdentity(source: client.school.origin, loginId: identity.loginId)) != store.keyOf(identity)) {
        return _fail(GatewayCode.accountSourceChanged, '教务来源已变化，请重新登录');
      }
      final majorChanged = client is ScriptAdapter &&
          binding != null &&
          binding.adapterVersion != client.version &&
          EduPluginVersion.parse(binding.adapterVersion).major != client.plugin.manifest.version.major;
      if (majorChanged) {
        final saved = await database.readSession();
        client.clearSession();
        client.requiresLogin = true;
        if (saved != null) {
          await database.writeSession(SavedSession(loginId: saved.loginId, displayName: saved.displayName, className: saved.className, cookieJson: client.exportSession(), savedAt: saved.savedAt));
        }
      }
      final gateway = EduCampusGateway(database: database, adapter: client, now: _now);
      var restored = await gateway.restoreSession();
      if (remembered != null && restored.error?.code == GatewayCode.sessionExpired) {
        campusLog('[AccountGateway] action=restore_offline');
        restored = _ok(SessionView(loginId: identity.loginId, name: await store.displayNameOf(identity), className: ''));
      }
      if (!restored.ok || restored.data == null || restored.data!.loginId != identity.loginId) {
        return _loginRequired();
      }
      if (client is ScriptAdapter && binding != null && binding.adapterVersion != client.version) {
        await store.saveBinding(identity, AccountAdapterBinding(schoolId: client.school.id, adapterId: client.school.adapterId, adapterVersion: client.version));
      }
      await gateway.warmPrimary();
      _active = _AccountContext(identity: identity, session: restored.data!, gateway: gateway, remembered: remembered != null ? true : null);
      retained = true;
      _generation++;
      notifyListeners();
      return restored;
    } finally {
      if (!retained) {
        client.dispose();
        await database.close();
      }
    }
  }));

  @override
  Future<GatewayResult<LoginView>> login(String account, String password, {String? schoolId}) => _login(account, password, schoolId: schoolId);

  @override
  Future<GatewayResult<LoginView>> loginRemembered(String account, String password, {required bool remember, String? schoolId}) => _login(account, password, remember: remember, schoolId: schoolId);

  // [人工决策-2026-12-04 19:57:41] 换一个适配登录成功时，当前账号已开启记住账号的同步更新保存的密码；未开启的不写。
  @override
  Future<GatewayResult<LoginView>> changeAdapter(String schoolId, String password, {required int expectedGeneration}) {
    final active = _active;
    if (active == null || generation != expectedGeneration) return Future.value(_changed());
    return _login(active.identity.loginId, password, schoolId: schoolId, expected: active);
  }

  Future<GatewayResult<LoginView>> _login(
    String account,
    String password, {
    bool? remember,
    String? schoolId,
    _AccountContext? expected,
  }) {
    _cancelRecovery();
    return _guard(() async {
      final pending = await _transition.synchronized(() {
        if (_closed) return null;
        _cancelPending();
        if (expected != null && !identical(expected, _active)) return null;
        final adapter = _newClient(schoolId: schoolId);
        if (expected != null &&
            (adapter.school.origin != expected.identity.source ||
                adapter.school.adapterId == expected.gateway.adapter.school.adapterId)) {
          adapter.dispose();
          return null;
        }
        final candidate = _PendingLogin(
          epoch: _attemptEpoch,
          auth: EduAuth(adapter: adapter, now: _now),
          expected: expected?.identity,
          remember: remember,
          credential: remember == true || expected != null
              ? RememberedCredential(account: account, password: password)
              : null,
        );
        _pending = candidate;
        return candidate;
      });
      if (pending == null) return expected == null ? _loginRequired() : _changed();
      return _finishLogin(pending, await pending.auth.login(account, password));
    });
  }

  // [人工决策-2026-10-14 16:45:55] 关闭后可在账号页重新开启记住账号（用户选定原地开启）：只输密码，后台以当前学号登录一次教务核对
  // （要验证码时接着交），认证成功才写入安全存储（守住 credential_store.dart 的保存条件）；只核对不切换——不换会话与客户端、
  // 不加代次，账号页和其他页面都不动。
  @override
  Future<GatewayResult<LoginView>> rememberWithPassword(String password) => _guard(() async {
    if (credentials == null) return _fail(GatewayCode.localStorageFailed, '系统安全存储不可用，不能记住账号');
    final pending = await _transition.synchronized(() {
      final active = _active;
      if (_closed || active == null) return null;
      _cancelPending();
      final candidate = _PendingLogin(
        epoch: _attemptEpoch,
        auth: EduAuth(adapter: _newClient(source: active.identity.source, binding: AccountAdapterBinding(schoolId: active.gateway.adapter.school.id, adapterId: active.gateway.adapter.school.adapterId, adapterVersion: active.gateway.adapter.version)), now: _now),
        remember: true,
        credential: RememberedCredential(account: active.identity.loginId, password: password),
        expected: active.identity,
        verifyOnly: true,
      );
      _pending = candidate;
      return candidate;
    });
    if (pending == null) return _loginRequired();
    return _finishLogin(pending, await pending.auth.login(pending.expected!.loginId, password));
  });

  @override
  Future<GatewayResult<LoginView>> submitLoginCaptcha(String code) => _guard(() async {
    final pending = _pending;
    if (pending == null || _closed) return _fail(GatewayCode.loginFailed, '请重新登录');
    return _finishLogin(pending, await pending.auth.submitLoginCaptcha(code));
  });

  @override
  Future<GatewayResult<CaptchaView>> refreshLoginCaptcha() => _guard(() async {
    final pending = _pending;
    if (pending == null || _closed) return _fail(GatewayCode.loginFailed, '请重新登录');
    final result = await pending.auth.refreshLoginCaptcha();
    return _transition.synchronized(() {
      if (!_isPending(pending)) return _changed<CaptchaView>();
      if (!result.ok && result.error?.code != GatewayCode.loginBusy) _cancelPending();
      return result;
    });
  });

  @override
  bool get canChangePassword => _active?.gateway.adapter is EduPasswordAdapter;
  @override
  PasswordPolicy get passwordChangePolicy => switch (_active?.gateway.adapter) {
    final EduPasswordAdapter p => p.defaultPasswordPolicy,
    _ => PasswordPolicy.kingoDefault,
  };

  @override
  Future<GatewayResult<LoginView>> submitLoginPasswordChange(String newPassword) => _guard(() async {
    final pending = _pending;
    if (pending == null || _closed) return _fail(GatewayCode.loginFailed, '请重新登录');
    final result = await pending.auth.submitLoginPasswordChange(newPassword);
    if (!_isPending(pending)) return _changed();
    if (result.error?.code == GatewayCode.passwordPolicyInvalid) return result;
    final credential = pending.credential;
    if (result.ok && credential != null) {
      pending.credential = RememberedCredential(account: credential.account, password: newPassword);
    }
    return _finishLogin(pending, result);
  });

  _PendingPasswordChange? _passwordChange;

  void _discardChange() {
    final pending = _passwordChange;
    _passwordChange = null;
    if (pending == null) return;
    pending.newPassword = '';
    pending.passwords.cancelPasswordChange();
    pending.adapter.dispose();
  }

  @override
  Future<void> cancelPasswordChange() => _transition.synchronized(_discardChange);

  @override
  Future<GatewayResult<PasswordChangeView?>> changeEduPassword({
    required String oldPassword, required String newPassword, required int expectedGeneration,
  }) => _guard(() async {
    final pending = await _transition.synchronized(() {
      final active = _active;
      if (_closed || active == null || generation != expectedGeneration || !active.accepting) return null;
      if (_passwordChange != null || !canChangePassword) return null;
      final adapter = _newClient(source: active.identity.source, binding: activeAdapterBinding);
      if (adapter is! EduPasswordAdapter || adapter.school.origin != active.identity.source) {
        adapter.dispose();
        return null;
      }
      try {
        if (adapter is KingoAdapter && adapter.client.casLoginUrl == null) {
          adapter.restoreSession(active.gateway.adapter.exportSession());
        }
        return _passwordChange = _PendingPasswordChange(active, generation, adapter, newPassword);
      } catch (_) {
        adapter.dispose();
        rethrow;
      }
    });
    if (pending == null) {
      if (_closed || generation != expectedGeneration || _active == null) return _changed();
      if (_passwordChange != null) return _fail(GatewayCode.loginBusy, '正在修改密码，请稍候');
      return _fail(GatewayCode.adapterUnsupported, '当前教务适配不支持修改密码');
    }
    return _passwordStep(pending, (p) => p.startPasswordChange(
      account: pending.context.identity.loginId, oldPassword: oldPassword, newPassword: newPassword,
    ));
  });

  @override
  Future<GatewayResult<PasswordChangeView?>> submitPasswordChangeCaptcha(String code) =>
      _passwordStep(_passwordChange, (p) => p.submitPasswordChangeCaptcha(code));

  @override
  Future<GatewayResult<CaptchaView>> refreshPasswordChangeCaptcha() =>
      _passwordStep(_passwordChange, (p) => p.refreshPasswordChangeCaptcha());

  // 网络等待不占切换锁。仅当原账号、代次和本次改密操作都还有效时才写凭据。
  Future<GatewayResult<T>> _passwordStep<T>(_PendingPasswordChange? pending, Future<T> Function(EduPasswordAdapter) action) => _guard(() async {
    if (_closed || pending == null || pending != _passwordChange ||
        pending.context != _active || pending.generation != generation) {
      return _changed();
    }
    if (pending.busy) return _fail(GatewayCode.loginBusy, '正在修改密码，请稍候');
    pending.busy = true;
    try {
      final value = await action(pending.passwords);
      return await _transition.synchronized(() async {
        final context = pending.context;
        if (_closed || pending != _passwordChange || context != _active || generation != pending.generation) return _changed<T>();
        if (value == null) {
          _cancelRecovery();
          context.recoveryBlocked = false;
          context.passwordRequired = false;
          final key = store.keyOf(context.identity);
          try {
            if (await credentials?.read(key) != null) {
              await credentials!.write(key, RememberedCredential(account: context.identity.loginId, password: pending.newPassword));
            }
          } catch (error, stack) {
            campusLog('[AccountGateway] action=update_credential errorType=${error.runtimeType}\n$stack');
            _accountNotice = '教务密码已修改，但记住账号凭据未能更新，请重新开启';
            context.recoveryBlocked = true;
          } finally {
            _discardChange();
          }
        }
        return GatewayResult<T>(ok: true, source: 'edu', fetchedAt: _stamp(), data: value,
            needsInput: value is PasswordChangeView ? 'captcha' : null);
      });
    } catch (error, stack) {
      if (pending != _passwordChange) return _changed();
      _discardChange();
      campusLog('[AccountGateway] action=change_password errorType=${error.runtimeType}\n$stack');
      if (error is EduAdapterException) {
        return _fail(error.failure == EduFailure.failed ? GatewayCode.operationFailed : eduGatewayCode(error.failure), error.message);
      }
      if (error is TimeoutException) return _fail(GatewayCode.networkTimeout, eduTimeoutMessage);
      if (error is FormatException) return _fail(GatewayCode.upstreamFormat, '教务返回的数据格式异常');
      return _fail(GatewayCode.operationFailed, '修改密码未完成，请重试');
    } finally {
      pending.busy = false;
    }
  });

  bool _isPending(_PendingLogin pending) => !_closed && identical(_pending, pending) && pending.epoch == _attemptEpoch;

  Future<GatewayResult<LoginView>> _finishLogin(_PendingLogin pending, GatewayResult<LoginView> result) {
    // 认证成功且即将切换账号/重登前，在进入切换锁队列前先同步撤销旧账号评教派发资格（R1-02）；若后续取消或回滚在 finally 恢复。
    final prePaused = result.ok &&
        result.needsInput == null &&
        !pending.verifyOnly &&
        pending.auth.session != null &&
        _isPending(pending)
        ? _active
        : null;
    final prePauseToken = prePaused?.pauseEvaluation();
    return _transition.synchronized(() async {
      var switched = false;
      try {
        if (!_isPending(pending)) return _changed();
        if (result.needsInput != null || result.error?.code == GatewayCode.loginBusy) return result;
        final authenticated = pending.auth.session;
        if (!result.ok || authenticated == null) {
          _cancelPending();
          return result;
        }
        final identity = AccountIdentity(source: pending.auth.adapter.school.origin, loginId: authenticated.loginId);
        if (pending.expected != null && store.keyOf(identity) != store.keyOf(pending.expected!)) { _cancelPending(); return _fail(GatewayCode.accountMismatch, '自动登录身份不一致，已停止'); }
        if (pending.verifyOnly) {
          try {
            final active = _active;
            if (active == null || store.keyOf(active.identity) != store.keyOf(identity)) return _changed();
            await credentials!.write(store.keyOf(identity), pending.credential!);
            active.remembered = true;
            active.passwordRequired = false;
            active.recoveryBlocked = false;
            return result;
          } catch (error, stack) {
            campusLog('[AccountGateway] action=remember_verified errorType=${error.runtimeType}\n$stack');
            return _fail(GatewayCode.localStorageFailed, '记住账号未能保存，不会降级为明文保存');
          } finally {
            _cancelPending();
          }
        }
        final guard = schoolBindingGuard;
        if (guard == null) {
          final activated = await _activateLogin(pending, result, identity);
          switched = activated.ok;
          return activated;
        }
        try {
          return await guard(pending.auth.adapter.school, () async {
            // 等学校锁时取消了登录，既不写入也不让旧结果清掉新的尝试。
            if (!_isPending(pending)) return _changed<LoginView>();
            final activated = await _activateLogin(pending, result, identity);
            switched = activated.ok;
            return activated;
          });
        } on EduAdapterException catch (error, stack) {
          campusLog('[AccountGateway] action=bind_school errorType=${error.runtimeType}\n$stack');
          if (!_isPending(pending)) return _changed();
          _cancelPending();
          return _fail(GatewayCode.adapterUnavailable, error.message);
        }
      } finally {
        if (!switched && prePaused != null && identical(_active, prePaused)) {
          prePaused.resume(prePauseToken);
        }
      }
    });
  }

  // 调用方已持有账号切换锁；有学校注册表时，同时持有学校变更锁直至提交或回滚完成。
  Future<GatewayResult<LoginView>> _activateLogin(_PendingLogin pending, GatewayResult<LoginView> result, AccountIdentity identity) async {
    _discardChange();
    final old = _active;
    final sameAccount = old != null && store.keyOf(old.identity) == store.keyOf(identity);
    AppDatabase? database;
    SavedSession? previousSession;
    AccountIdentity? previousIdentity;
    AccountAdapterBinding? previousBinding;
    var sessionWritten = false;
    var indexWritten = false;
    RememberedCredential? previousCredential;
    var credentialWritten = false;
    var committed = false;
    void checkAttempt() {
      if (!_isPending(pending)) throw const _CancelledAccountSwitch();
    }
    _changing = true;
    final activatePauseToken = old?.pauseEvaluation();
    try {
      // 所有旧任务固定绑定旧库；同账号也要 drain，避免旧失效响应清除新会话。
      await _pause(old);
      checkAttempt();
      database = sameAccount ? old.gateway.database : await store.openAccount(identity);
      checkAttempt();
      previousSession = await database.readSession();
      previousIdentity = await store.currentIdentity();
      previousBinding = await store.bindingOf(identity);
      checkAttempt();
      sessionWritten = true;
      await pending.auth.persistSession(database);
      checkAttempt();
      // 登录不给姓名（会话行按空写入）：取账号索引记着的（同步课表时记下），并写回会话。
      final persisted = pending.auth.session!;
      final name = persisted.displayName.isNotEmpty ? persisted.displayName : await store.displayNameOf(identity);
      if (name != persisted.displayName) await database.updateSessionNames(name, persisted.className);
      checkAttempt();
      await store.activate(identity, displayName: name, binding: AccountAdapterBinding(schoolId: pending.auth.adapter.school.id, adapterId: pending.auth.adapter.school.adapterId, adapterVersion: pending.auth.adapter.version));
      indexWritten = true;
      checkAttempt();
      if (pending.remember != null || (pending.expected != null && credentials != null)) {
        try {
          if (credentials == null && pending.remember == true) throw StateError('安全存储不可用');
          previousCredential = await credentials?.read(store.keyOf(identity));
          checkAttempt();
          if (pending.remember == true) {
            credentialWritten = true;
            await credentials!.write(store.keyOf(identity), pending.credential!);
          } else if (pending.remember == false) {
            credentialWritten = credentials != null;
            await credentials?.delete(store.keyOf(identity));
          } else if (previousCredential != null && pending.credential != null) {
            credentialWritten = true;
            await credentials!.write(store.keyOf(identity), pending.credential!);
          }
        } on _CancelledAccountSwitch {
          rethrow;
        } catch (error, stack) {
          campusLog('[AccountGateway] action=remember errorType=${error.runtimeType}\n$stack');
          _accountNotice = '已登录，但记住账号设置未能保存；不会降级为明文保存。';
        }
        pending.credential = null;
      }
      checkAttempt();
      final gateway = EduCampusGateway(database: database, adapter: pending.auth.adapter, now: _now);
      await gateway.warmPrimary();
      final rememberedState = switch (pending.remember) {
        final explicit? => explicit,
        null => credentialWritten ? true : null,
      };
      _active = _AccountContext(identity: identity, session: SessionView(loginId: persisted.loginId, name: name, className: persisted.className), gateway: gateway, remembered: rememberedState);
      _pending = null;
      _generation++;
      committed = true;
      if (old != null) {
        if (sameAccount && old.gateway.adapter is KingoAdapter && pending.auth.adapter is KingoAdapter) {
          (pending.auth.adapter as KingoAdapter).importDataSlotOffsets(
            (old.gateway.adapter as KingoAdapter).exportDataSlotOffsets(),
          );
        }
        old.gateway.adapter.dispose();
        if (!sameAccount) await old.gateway.database.close();
      }
      return result;
    } catch (error, stack) {
      campusLog('[AccountGateway] action=activate errorType=${error.runtimeType}${_sqliteCode(error)}\n$stack');
      if (!committed) {
        if (identical(_pending, pending)) _cancelPending();
        if (credentialWritten) {
          final savedCredential = previousCredential;
          if (savedCredential == null) {
            await credentials!.delete(store.keyOf(identity));
          } else {
            await credentials!.write(store.keyOf(identity), savedCredential);
          }
        }
        if (sessionWritten && database != null) {
          final saved = previousSession;
          if (saved == null) {
            await database.clearSession();
          } else {
            await database.writeSession(saved);
          }
        }
        if (indexWritten) {
          await store.saveBinding(identity, previousBinding);
          final restoredIdentity = previousIdentity;
          if (restoredIdentity == null) {
            await store.clearCurrent();
          } else {
            await store.activate(restoredIdentity);
          }
        }
        if (database != null && !sameAccount) await database.close();
      }
      return error is _CancelledAccountSwitch ? _changed() : _fail(GatewayCode.localStorageFailed, '账号切换未完成，请重试');
    } finally {
      // 无论回滚过程是否再次抛错，未提交且旧上下文仍活动时必须归还自身暂停令牌，防令牌泄漏永久冻结旧账号（R1-02）。
      if (!committed && old != null && identical(_active, old)) {
        old.resume(activatePauseToken);
      }
      _changing = false;
      if (committed) notifyListeners();
    }
  }

  void _cancelPending() {
    _attemptEpoch++;
    final pending = _pending;
    _pending = null;
    if (pending == null) return;
    pending.credential = null;
    pending.auth.cancel();
    pending.auth.adapter.dispose();
  }

  @override
  Future<void> cancelLogin() {
    // 取消必须立即使attempt失效，不能排在正在等待旧任务的切换锁后面。
    _cancelPending();
    return Future.value();
  }

  Future<void> _pause(_AccountContext? context) async {
    if (context == null) return;
    context.accepting = false;
    context.contextCancel.cancel();
    context.gateway.adapter.cancelRequests();
    await context.drain();
  }

  @override
  Future<void> logout() { _cancelRecovery(); return _logout(forget: true); }

  @override
  Future<void> expireSession() { _cancelRecovery(); return _logout(forget: false); }

  Future<void> _logout({required bool forget}) {
    // 进入切换锁队列前同步获取独立暂停令牌撤销当前账号评教派发资格，消除锁等待窗口及重叠退出回滚误恢复（R1-02）。
    final prePaused = _closed ? null : _active;
    final prePauseToken = prePaused?.pauseEvaluation();
    return _transition.synchronized(() async {
      if (_closed) return;
      _cancelPending();
      _discardChange();
      _changing = true;
      final old = _active;
      final lockPauseToken = identical(old, prePaused) ? null : old?.pauseEvaluation();
      try {
        await _pause(old);
        if (forget && old != null) await credentials?.delete(store.keyOf(old.identity));
        await old?.gateway.database.clearSession();
        await store.clearCurrent();
        _active = null;
        _generation++;
        if (old != null) {
          old.gateway.adapter.dispose();
          await old.gateway.database.close();
        }
      } finally {
        _changing = false;
        if (prePaused != null && identical(_active, prePaused)) prePaused.resume(prePauseToken);
        if (lockPauseToken != null && old != null && identical(_active, old)) old.resume(lockPauseToken);
        if (_active == null) notifyListeners();
      }
    });
  }

  @override
  Future<LegacyImportState> legacyImportState() => _transition.synchronized(() async {
    final active = _active;
    if (_closed || active == null) return const LegacyImportState(available: false);
    return store.legacyState(active.identity);
  });

  @override
  Future<void> deferLegacyImport() => _transition.synchronized(() async {
    final active = _active;
    if (!_closed && active != null) await store.deferLegacy(active.identity);
  });

  @override
  Future<GatewayResult<LegacyImportReport>> importLegacy() {
    final context = _active;
    final expectedGeneration = generation;
    return _guard(() => _transition.synchronized(() async {
      if (_closed || context == null) return _loginRequired();
      if (!identical(context, _active) || expectedGeneration != generation) return _changed();
      _discardChange();
      var imported = false;
      _changing = true;
      final importPauseToken = context.pauseEvaluation();
      try {
        await _pause(context);
        final report = await store.importLegacy(context.identity, context.gateway.database);
        _active = _AccountContext(
          identity: context.identity,
          session: context.session,
          gateway: EduCampusGateway(database: context.gateway.database, adapter: context.gateway.adapter, now: _now),
        );
        _generation++;
        imported = true;
        return _ok(report);
      } catch (error, stack) {
        campusLog('[AccountGateway] action=import_legacy errorType=${error.runtimeType}\n$stack');
        return _fail(GatewayCode.legacyImportFailed, '旧数据导入未完成，可重试；已有数据未被覆盖');
      } finally {
        if (!imported) context.resume(importPauseToken);
        _changing = false;
        if (imported) notifyListeners();
      }
    }));
  }

  @override
  Future<void> close() {
    _active?.pauseEvaluation();
    return _transition.synchronized(() async {
      if (_closed) return;
      _closed = true;
      _cancelRecovery();
      _cancelPending();
      _discardChange();
      final old = _active;
      await _pause(old);
      _active = null;
      if (old != null) {
        old.gateway.adapter.dispose();
        await old.gateway.database.close();
      }
      await store.close();
      super.dispose();
    });
  }

  final _scheduleChanges = _Pulse();
  @override
  Listenable get scheduleChanges => _scheduleChanges;

  // 写入成功后通知 scheduleChanges，失败不通知。
  Future<GatewayResult<T>> _notifyWrite<T>(Future<GatewayResult<T>> pending) async {
    final result = await pending;
    if (result.ok) _scheduleChanges.pulse();
    return result;
  }

  @override
  Future<GatewayResult<RevisionView>> commitScheduleMerge(TermRef term, List<CourseRecord> courses, List<CourseRecord> merged, String summary, {required String? expectedRevisionId}) =>
      _notifyWrite(_dispatch((gateway) => gateway.commitScheduleMerge(term, courses, merged, summary, expectedRevisionId: expectedRevisionId)));
  @override
  Future<GatewayResult<bool>> holdScheduleSync(TermRef term, List<CourseRecord> courses, {required bool dismissed}) => _dispatch((gateway) => gateway.holdScheduleSync(term, courses, dismissed: dismissed));
  @override
  Future<GatewayResult<List<HeldScheduleSync>>> readHeldScheduleSyncs() => _dispatch((gateway) => gateway.readHeldScheduleSyncs());
  @override
  Future<GatewayResult<AutoSyncView>> readAutoSync() => _dispatch((gateway) => gateway.readAutoSync());
  @override
  Future<GatewayResult<AutoSyncSetting>> saveAutoSyncSetting(AutoSyncSetting setting) => _dispatch((gateway) => gateway.saveAutoSyncSetting(setting));
  @override
  Future<GatewayResult<AutoSyncStatus>> recordAutoSync(AutoSyncStatus status) => _dispatch((gateway) => gateway.recordAutoSync(status));
  @override
  Future<GatewayResult<SyncRecord>> recordSync(SyncRecord record) => _dispatch((gateway) => gateway.recordSync(record));
  @override
  Future<GatewayResult<List<SyncRecord>>> readSyncRecords() => _dispatch((gateway) => gateway.readSyncRecords());
  @override
  Future<GatewayResult<SyncRecord?>> readLatestSyncRecord() => _dispatch((gateway) => gateway.readLatestSyncRecord());

  @override
  List<TermRef>? peekTerms() => _active?.accepting == true ? _active!.gateway.peekTerms() : null;
  @override
  ScheduleView? peekSchedule(ScheduleScope scope) => _active?.accepting == true ? _active!.gateway.peekSchedule(scope) : null;
  @override
  BellsView? peekBells(TermRef term) => _active?.accepting == true ? _active!.gateway.peekBells(term) : null;
  @override
  ({GradesView view, String fetchedAt})? peekGrades(TermRef term) => _active?.accepting == true ? _active!.gateway.peekGrades(term) : null;
  @override
  List<GradeTermOverview>? peekGradeYear(String year) => _active?.accepting == true ? _active!.gateway.peekGradeYear(year) : null;
  @override
  (bool, SyncRecord?) peekLatestSyncRecord() => _active?.accepting == true ? _active!.gateway.peekLatestSyncRecord() : (false, null);

  // 在切换锁里写回，和退出、切换账号互斥：期间账号变了（用户退出、换了账号、页面转了登录）就不动，退出就是退出。
  // 另一份引擎（后台任务跑着时用户打开了应用）可能已经退出了这个账号：账号索引里的当前账号不再是它也不写回，不让退出的会话复活。
  // 这期间自动重登没成（断网、要验证码）只算这一轮：恢复进来时的「不再自动重登」标记，用户之后手动同步仍按原规则自动重登一次。
  @override
  Future<T> keepSessionDuring<T>(Future<T> Function() body) async {
    final context = _active;
    if (context == null) return body();
    final saved = await context.gateway.database.readSession();
    final blocked = context.recoveryBlocked;
    try {
      return await body();
    } finally {
      await _transition.synchronized(() async {
        if (_closed || !identical(context, _active) || !context.accepting) return;
        if (!context.passwordRequired) context.recoveryBlocked = blocked;
        final current = await store.currentIdentity();
        if (current == null || store.keyOf(current) != store.keyOf(context.identity)) return;
        await context.gateway.restoreSessionIfCleared(saved);
      });
    }
  }

  // 后台自动同步用（组合根的 app_background_sync.dart）：只用本机会话恢复，恢复不了就算了——不拿记住的账号自动登录、
  // 不清活动账号指针、不发「请重新登录」的提示（[人工决策] 见 domain/auto_sync.dart：登录过期时不打断、只暂停）。
  Future<GatewayResult<SessionView>> restoreLocalSession() => _restoreLocal();

  @override
  Future<GatewayResult<ReminderSetting>> readReminderSetting(TermRef term) => _dispatch((gateway) => gateway.readReminderSetting(term));
  @override
  Future<GatewayResult<ReminderSetting>> saveReminderSetting(TermRef term, ReminderSetting setting) => _notifyWrite(_dispatch((gateway) => gateway.saveReminderSetting(term, setting)));

  final _leaseZone = Object();
  @override
  Future<T> withSyncAdapter<T>(Future<T> Function() run) async {
    final context = _active;
    if (context == null) return run();
    final result = context.gateway.adapter.school.adapterId.startsWith('builtin.')
        ? _ok(true) : await _refreshScript(context);
    context.syncLeases++;
    try {
      return await runZoned(run, zoneValues: {_leaseZone: (context, result.error)});
    } finally {
      context.syncLeases--;
    }
  }

  Future<GatewayResult<bool>> _refreshScript(_AccountContext context) => _guard(
    () => _transition.synchronized(() async {
      if (!identical(context, _active) || _closed) return _changed();
      if (context.syncLeases > 0 || context.inflight > 0) return _ok(true);
      final binding = await store.bindingOf(context.identity);
      if (binding == null || binding.adapterId.startsWith('builtin.')) return _ok(true);
      final candidate = _newClient(source: context.identity.source, binding: binding);
      if (candidate is! ScriptAdapter) {
        candidate.dispose();
        return _ok(true);
      }
      final current = context.gateway.adapter;
      if (current is ScriptAdapter && current.plugin.digest == candidate.plugin.digest) {
        candidate.dispose();
        return _ok(true);
      }
      if (context.inflight > 0 || context.syncLeases > 0) {
        candidate.dispose();
        return _ok(true);
      }
      var swapped = false;
      final refreshPauseToken = context.pauseEvaluation();
      try {
        final database = context.gateway.database;
        final saved = await database.readSession();
        final majorChanged = binding.adapterVersion != candidate.version &&
            EduPluginVersion.parse(binding.adapterVersion).major != candidate.plugin.manifest.version.major;
        final next = EduCampusGateway(database: database, adapter: candidate, now: _now);
        if (majorChanged) {
          candidate.clearSession();
          candidate.requiresLogin = true;
        } else {
          final restored = await next.restoreSession();
          if (!restored.ok && restored.error?.code != GatewayCode.sessionExpired) {
            candidate.dispose();
            return _fail(restored.error!.code, restored.error!.message);
          }
        }
        if (majorChanged && saved != null) {
          await database.writeSession(SavedSession(loginId: saved.loginId, displayName: saved.displayName, className: saved.className, cookieJson: candidate.exportSession(), savedAt: saved.savedAt));
        }
        if (binding.adapterVersion != candidate.version) {
          await store.saveBinding(context.identity, AccountAdapterBinding(schoolId: candidate.school.id, adapterId: candidate.school.adapterId, adapterVersion: candidate.version));
        }
        context.gateway = next;
        context.recoveryBlocked = false;
        current.dispose();
        swapped = true;
        return _ok(true);
      } finally {
        context.resume(refreshPauseToken);
        if (swapped) notifyListeners();
      }
    }),
  );

  Future<GatewayResult<T>> _dispatch<T>(
    Future<GatewayResult<T>> Function(EduCampusGateway gateway) operation, {
    bool recover = false,
    bool isEvaluation = false,
    GatewayResult<T>? Function(GatewayResult<T> result)? onAccountChanged,
  }) async {
    final context = _active;
    final expectedGeneration = generation;
    final syncEpoch = _syncCancelEpoch;
    bool syncCancelled() => !isEvaluation && _syncCancelEpoch != syncEpoch;
    if (Zone.current[_leaseZone] case (final _AccountContext owner, final GatewayError? error)) {
      if (!identical(owner, context)) return _changed();
      if (recover && error != null) return _fail(error.code, error.message);
    }
    if (_changing || (context != null && !context.accepting)) return _changed();
    if (_closed || context == null) return _loginRequired();
    if(recover && !context.gateway.adapter.school.adapterId.startsWith('builtin.')) {
      final refreshed=await _refreshScript(context);
      if(!refreshed.ok)return _fail(refreshed.error!.code,refreshed.error!.message);
    }
    if (recover && context.recovery != null) {
      final restored = await context.recovery!;
      if (syncCancelled()) return _fail(GatewayCode.networkFailed, '同步已取消');
      if (!restored.ok) return _fail(restored.error!.code, restored.error!.message);
    }
    if (syncCancelled()) return _fail(GatewayCode.networkFailed, '同步已取消');
    if (!identical(context, _active) || expectedGeneration != generation || !context.accepting) return _changed();
    final revision = context.sessionRevision;
    context.inflight++;
    late GatewayResult<T> result;
    try { result = await _guard(() => operation(context.gateway)); }
    finally { context.release(); }
    if (!identical(context, _active) || expectedGeneration != generation || !context.accepting) {
      return onAccountChanged?.call(result) ?? _changed();
    }
    if (!recover || result.error?.code != GatewayCode.sessionExpired || credentials == null) return result;
    if (syncCancelled()) return _fail(GatewayCode.networkFailed, '同步已取消');
    final restored = revision != context.sessionRevision ? _ok(true) : await _recover(context);
    if (syncCancelled()) return _fail(GatewayCode.networkFailed, '同步已取消');
    if (!restored.ok) return _fail(restored.error!.code, restored.error!.message);
    if (!identical(context, _active) || expectedGeneration != generation || !context.accepting) return _changed();
    context.inflight++;
    try {
      final replayed = await _guard(() => operation(context.gateway));
      if (!identical(context, _active) || expectedGeneration != generation || !context.accepting) {
        return onAccountChanged?.call(replayed) ?? _changed();
      }
      if (replayed.error?.code == GatewayCode.sessionExpired) context.recoveryBlocked = true;
      return replayed;
    } finally { context.release(); }
  }

  Future<GatewayResult<bool>> _recover(_AccountContext context) {
    if (context.recovery != null) return context.recovery!;
    if (context.passwordRequired) return Future.value(_fail(GatewayCode.passwordChangeRequired, '教务要求先修改密码，请重新登录修改'));
    if (context.recoveryBlocked) return Future.value(_fail(GatewayCode.sessionExpired, '自动登录未完成，请手动登录'));
    final future = Future<GatewayResult<bool>>.microtask(() => _recoverOnce(context));
    context.recovery = future;
    future.whenComplete(() { if (identical(context.recovery, future)) context.recovery = null; });
    return future;
  }

  Future<GatewayResult<bool>> _recoverOnce(_AccountContext context) async {
    final epoch = _recoveryEpoch;
    bool active() => !_closed && identical(context, _active) && context.accepting && epoch == _recoveryEpoch;
    EduAdapter? client;
    ScriptAdapter? reusedScript;
    try {
      final saved = await credentials!.read(store.keyOf(context.identity));
      if (!active()) return _changed();
      if (saved == null) return _fail(GatewayCode.sessionExpired, '会话已失效，请登录或开启记住账号');
      await context.drain();
      if (!active()) return _changed();
      // 会话恢复属于当前请求及其同步轮次。复用脚本适配保留本轮包与配额，不能从新目录另选版本。
      final current = context.gateway.adapter;
      reusedScript = current is ScriptAdapter ? current : null;
      client = reusedScript ?? _newClient(source: context.identity.source, binding: await store.bindingOf(context.identity));
      if(client is ScriptAdapter){
        if(client.requiresConsent?.call(false)==true)return _fail(GatewayCode.adapterUnavailable,'此版本尚未获得授权');
        client.automaticLogin=true;
      }
      _recoveryClient = client;
      final auth = EduAuth(adapter: client, now: _now);
      final login = await auth.login(saved.account, saved.password);
      if (!active()) return _changed();
      // 教务连不上不算登录失效（人工决策见 restoreSession）：报原错误、页面不转登录，也不挡用户下次同步再自动重登。
      final code = login.error?.code;
      if (login.needsInput == 'passwordChange') {
        context.recoveryBlocked = true;
        context.passwordRequired = true;
        return _fail(GatewayCode.passwordChangeRequired, '教务要求先修改密码，请重新登录修改');
      }
      if (login.needsInput == null && _unreachable.contains(code)) return _fail(code!, login.error!.message);
      if (!login.ok || login.needsInput != null) {
        context.recoveryBlocked = true;
        if (code == GatewayCode.passwordWrong || code == GatewayCode.passwordWrongCount || code == GatewayCode.accountLocked) {
          context.remembered = false;
          await credentials!.delete(store.keyOf(context.identity));
        }
        return _fail(GatewayCode.sessionExpired, login.needsInput == 'captcha' ? '自动登录需要验证码，请手动登录完成验证' : '自动登录未完成：${login.error?.message ?? '需要人工验证'}');
      }
      if (auth.session?.loginId != context.identity.loginId) { context.recoveryBlocked = true; return _fail(GatewayCode.sessionExpired, '自动登录身份不一致，已停止'); }
      return await _transition.synchronized(() async {
        if (!active()) return _changed();
        final previous = await context.gateway.database.readSession();
        await auth.persistSession(context.gateway.database);
        // 会话失效时整行会话已被清掉，重登落库后把当前会话已知的姓名与班级写回。
        final known = context.session;
        if (known.name.isNotEmpty && auth.session!.displayName.isEmpty) await context.gateway.database.updateSessionNames(known.name, known.className);
        if (!active()) {
          if (previous == null) { await context.gateway.database.clearSession(); } else { await context.gateway.database.writeSession(previous); }
          return _changed();
        }
        if (!identical(context.gateway.adapter, client)) {
          if (context.gateway.adapter is KingoAdapter && client is KingoAdapter) {
            (client as KingoAdapter).importDataSlotOffsets((context.gateway.adapter as KingoAdapter).exportDataSlotOffsets());
          }
          context.gateway.adapter.dispose();
        }
        context.gateway = EduCampusGateway(database: context.gateway.database, adapter: client!, now: _now);
        context.sessionRevision++;
        _recoveryClient = null;
        client = null;
        return _ok(true);
      });
    } catch (error, stack) {
      campusLog('[AccountGateway] action=recover errorType=${error.runtimeType}\n$stack');
      context.recoveryBlocked = true;
      return _fail(GatewayCode.sessionExpired, '无法自动恢复登录，请手动登录');
    } finally {
      reusedScript?.automaticLogin = false;
      if (!identical(client, reusedScript)) client?.dispose();
      if (identical(client, _recoveryClient)) _recoveryClient = null;
    }
  }

  @override
  Future<GatewayResult<List<TermRef>>> listTerms() => _dispatch((gateway) => gateway.listTerms());
  @override
  Future<GatewayResult<List<TermRef>>> syncTerms() => _notifyWrite(_dispatch((gateway) => gateway.syncTerms(), recover: true));
  @override
  Future<GatewayResult<ScheduleView>> syncSchedule(TermRef term) async {
    final context = _active;
    final result = await _notifyWrite(_dispatch((gateway) => gateway.syncSchedule(term), recover: true));
    await _learnStudent(context, result.data?.student);
    return result;
  }

  // 姓名与班级只有同步课表时教务才给（已写进账号库）：记进账号索引（会话被清后靠它补回），
  // 同一账号的活动会话跟着更新并通知，我的页不用等重启。
  // 在切换锁里写，和退出、关闭互斥（关闭后账号索引已关）。
  Future<void> _learnStudent(_AccountContext? context, SessionView? student) async {
    if (context == null || student == null || student.name.isEmpty) return;
    await _transition.synchronized(() async {
      final current = context.session;
      if (_closed || !identical(context, _active) || student.loginId != current.loginId) return;
      await store.saveDisplayName(context.identity, student.name);
      if (student.name == current.name && student.className == current.className) return;
      context.session = student;
      notifyListeners();
    });
  }
  @override
  Future<GatewayResult<ScheduleView>> readSchedule(ScheduleScope scope) => _dispatch((gateway) => gateway.readSchedule(scope));
  @override
  Future<GatewayResult<GradesView>> syncGrades(TermRef term) => _dispatch((gateway) => gateway.syncGrades(term), recover: true);
  @override
  Future<GatewayResult<GradesView>> readGrades(TermRef term) => _dispatch((gateway) => gateway.readGrades(term));
  @override
  Future<GatewayResult<List<GradeTermOverview>>> readGradeYear(String year) => _dispatch((gateway) => gateway.readGradeYear(year));
  @override
  Future<GatewayResult<BellsView>> syncBells(TermRef term) => _notifyWrite(_dispatch((gateway) => gateway.syncBells(term), recover: true));
  @override
  Future<GatewayResult<BellsView>> readBells(TermRef term) => _dispatch((gateway) => gateway.readBells(term));
  @override
  Future<GatewayResult<TermRef?>> readBellsSource(TermRef term) => _dispatch((gateway) => gateway.readBellsSource(term));
  @override
  Future<GatewayResult<TermRef>> useBellsSource(TermRef target, TermRef source) => _notifyWrite(_dispatch((gateway) => gateway.useBellsSource(target, source)));
  @override
  Future<GatewayResult<TermRef>> setTermStart(TermRef term, String date) => _notifyWrite(_dispatch((gateway) => gateway.setTermStart(term, date)));
  @override
  Future<GatewayResult<RevisionView>> saveScheduleRevision(TermRef term, List<CourseRecord> courses, String summary, {required String? expectedRevisionId}) => _notifyWrite(_dispatch((gateway) => gateway.saveScheduleRevision(term, courses, summary, expectedRevisionId: expectedRevisionId)));
  @override
  Future<GatewayResult<SyncPlan>> planScheduleSync(TermRef term, List<CourseRecord> courses) => _dispatch((gateway) => gateway.planScheduleSync(term, courses));
  @override
  Future<GatewayResult<RevisionView>> commitScheduleSync(TermRef term, List<CourseRecord> courses, {required bool confirm, String? expectedRevisionId}) => _notifyWrite(_dispatch((gateway) => gateway.commitScheduleSync(term, courses, confirm: confirm, expectedRevisionId: expectedRevisionId)));
  @override
  Future<GatewayResult<List<RevisionView>>> listScheduleRevisions(TermRef term, {int? beforeSequence, int limit = 20}) => _dispatch((gateway) => gateway.listScheduleRevisions(term, beforeSequence: beforeSequence, limit: limit));
  @override
  Future<GatewayResult<ScheduleRevision>> readScheduleRevision(TermRef term, String id) => _dispatch((gateway) => gateway.readScheduleRevision(term, id));
  @override
  Future<GatewayResult<RevisionView>> restoreScheduleRevision(TermRef term, String id, {required String? expectedRevisionId}) => _notifyWrite(_dispatch((gateway) => gateway.restoreScheduleRevision(term, id, expectedRevisionId: expectedRevisionId)));

  @override
  bool get canEvaluate => _active?.gateway.canEvaluate ?? false;

  @override
  bool get evaluationBusy {
    final active = _active;
    return active != null && (active.evaluationInflight > 0 || active.gateway.evaluationBusy);
  }

  Future<GatewayResult<T>> _dispatchEvaluation<T>(
    Future<GatewayResult<T>> Function(EduCampusGateway gateway, EduCancelToken effectiveCancel) operation, {
    required bool recover,
    EduCancelToken? cancel,
    GatewayResult<T>? Function(GatewayResult<T> result)? onAccountChanged,
  }) async {
    final active = _active;
    if (_closed || active == null) return _loginRequired();
    if (_changing || !active.accepting) return _changed();
    final effectiveCancel = EduCancelToken.link(active.contextCancel, cancel);
    active.evaluationInflight++;
    try {
      return await _dispatch(
        (gateway) => operation(gateway, effectiveCancel),
        recover: recover,
        isEvaluation: true,
        onAccountChanged: onAccountChanged,
      );
    } finally {
      active.evaluationInflight--;
      effectiveCancel.dispose();
    }
  }

  @override
  Future<GatewayResult<List<EvaluationRound>>> listEvaluationRounds({EduCancelToken? cancel}) =>
      _dispatchEvaluation((gateway, effective) => gateway.listEvaluationRounds(cancel: effective), recover: true, cancel: cancel);

  @override
  Future<GatewayResult<List<EvaluationCourse>>> listEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel}) =>
      _dispatchEvaluation((gateway, effective) => gateway.listEvaluationCourses(round, cancel: effective), recover: true, cancel: cancel);

  @override
  Future<GatewayResult<EvaluationForm>> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel}) {
    final boundGeneration = generation;
    return _dispatchEvaluation((gateway, effective) async {
      final result = await gateway.fetchEvaluationForm(round, course, cancel: effective);
      if (!result.ok || result.data == null) return result;
      final active = _active;
      if (active == null || boundGeneration != generation) return _changed();
      return GatewayResult(
        ok: true,
        source: result.source,
        fetchedAt: result.fetchedAt,
        data: result.data!.bindContext(accountGeneration: boundGeneration, sessionRevision: active.sessionRevision),
      );
    }, recover: true, cancel: cancel);
  }

  // 非幂等评教写入严禁 recover 自动重放（Stage 01 P0-1/P0-2 + R1-02）：
  // 拒绝无绑定表单；把操作绑定到账号上下文取消令牌（_pause 同步失效）；校验代次、会话修订与恢复状态；
  // 发送后若账号变化保留 uncertain/confirmed 语义（不误报明确未生效）。
  @override
  Future<GatewayResult<EvaluationWriteOutcome>> submitEvaluation(
    EvaluationForm form,
    EvaluationDraft draft, {
    bool tempSave = false,
    EduCancelToken? cancel,
  }) {
    final active = _active;
    if (_closed || active == null) return Future.value(_loginRequired());
    if (_changing || !active.accepting) return Future.value(_changed());
    if (form.accountGeneration == null || form.sessionRevision == null) {
      return Future.value(_fail(GatewayCode.operationFailed, '评价表缺少会话绑定，请重新读取'));
    }
    if (form.accountGeneration != generation) return Future.value(_changed());
    if (active.recovery != null) return Future.value(_fail(GatewayCode.syncBusy, '会话正在恢复，请稍后再试'));
    if (form.sessionRevision != active.sessionRevision) {
      return Future.value(_ok(EvaluationWriteOutcome(
        status: EvaluationWriteStatus.rejected,
        message: '登录会话已更新，请重新读取评价表',
        tempSave: tempSave,
        retryable: false,
      )));
    }
    return _dispatchEvaluation(
      (gateway, effective) {
        final current = _active;
        if (current == null || !identical(current, active) || !current.accepting) return Future.value(_changed());
        if (form.accountGeneration != generation) return Future.value(_changed());
        if (current.recovery != null) return Future.value(_fail(GatewayCode.syncBusy, '会话正在恢复，请稍后再试'));
        if (form.sessionRevision != current.sessionRevision) {
          return Future.value(_ok(EvaluationWriteOutcome(
            status: EvaluationWriteStatus.rejected,
            message: '登录会话已更新，请重新读取评价表',
            tempSave: tempSave,
            retryable: false,
          )));
        }
        return gateway.submitEvaluation(form, draft, tempSave: tempSave, cancel: effective);
      },
      recover: false,
      cancel: cancel,
      onAccountChanged: (result) {
        final outcome = result.data;
        if (!result.ok || outcome == null) return null;
        if (outcome.uncertain) {
          return GatewayResult(
            ok: true,
            source: result.source,
            fetchedAt: result.fetchedAt,
            data: EvaluationWriteOutcome(
              status: EvaluationWriteStatus.uncertain,
              message: tempSave ? '账号会话已变化，暂存结果未确认，请核对' : '账号会话已变化，提交结果未确认，请核对',
              gatewayCode: GatewayCode.accountChanged,
              tempSave: tempSave,
            ),
          );
        }
        if (outcome.confirmed) {
          return GatewayResult(
            ok: true,
            source: result.source,
            fetchedAt: result.fetchedAt,
            data: EvaluationWriteOutcome(
              status: EvaluationWriteStatus.confirmed,
              message: outcome.message,
              gatewayCode: GatewayCode.accountChanged,
              tempSave: tempSave,
            ),
          );
        }
        return null;
      },
    );
  }

  String _stamp() => _now().toUtc().toIso8601String();
  GatewayResult<T> _ok<T>(T data) => GatewayResult(ok: true, source: 'local', fetchedAt: _stamp(), data: data);
  GatewayResult<T> _fail<T>(String code, String message) => GatewayResult(ok: false, source: 'local', fetchedAt: _stamp(), error: GatewayError(code: code, message: message));
  GatewayResult<T> _changed<T>() => _fail(GatewayCode.accountChanged, '账号已变化，请在当前账号重试');
  GatewayResult<T> _loginRequired<T>() => _fail(GatewayCode.sessionExpired, '请先登录教务账号');

  Future<GatewayResult<T>> _guard<T>(Future<GatewayResult<T>> Function() operation) async {
    try {
      return await operation();
    } catch (error, stack) {
      campusLog('[AccountGateway] action=operation errorType=${error.runtimeType}${_sqliteCode(error)}\n$stack');
      return _fail(GatewayCode.operationFailed, '操作未完成，请重试');
    }
  }
}

// 本机库出错时带上 SQLite 结果码（5 是被别的连接锁住、11 是文件损坏），分得清是哪一类（11-14 事故只记了异常类型）。
String _sqliteCode(Object error) => error is DatabaseException ? ' sqliteCode=${error.getResultCode()}' : '';

// 自动重登遇到这些是教务连不上或不稳，不是账号要人工处理（人工决策见 AccountGateway.restoreSession）。
const _unreachable = {GatewayCode.networkTimeout, GatewayCode.networkFailed, GatewayCode.rateLimited, GatewayCode.serverUnavailable, GatewayCode.upstreamHttp};

class _CancelledAccountSwitch implements Exception {
  const _CancelledAccountSwitch();
}

class _PendingPasswordChange {
  _PendingPasswordChange(this.context, this.generation, this.adapter, this.newPassword);
  final _AccountContext context;
  final int generation;
  final EduAdapter adapter;
  EduPasswordAdapter get passwords => adapter as EduPasswordAdapter;
  String newPassword;
  bool busy = false;
}

class _PendingLogin {
  _PendingLogin({required this.epoch, required this.auth, this.remember, this.credential, this.expected, this.verifyOnly = false});
  final int epoch;
  final EduAuth auth;
  final bool? remember;
  RememberedCredential? credential;
  final AccountIdentity? expected;
  // 只核对密码以开启记住账号：成功只写凭据，不换会话、不加代次。
  final bool verifyOnly;
}

class _AccountContext {
  _AccountContext({required this.identity, required this.session, required this.gateway, this.remembered});
  final AccountIdentity identity;
  int syncLeases=0;
  SessionView session;
  EduCampusGateway gateway;
  bool? remembered;
  Future<GatewayResult<bool>>? recovery;
  bool recoveryBlocked = false;
  bool passwordRequired = false;
  int sessionRevision = 0;
  int inflight = 0;
  int evaluationInflight = 0;
  bool accepting = true;
  EduCancelToken contextCancel = EduCancelToken();
  final Set<Object> _pauseTokens = {};
  Completer<void>? _drained;

  Object pauseEvaluation() {
    final token = Object();
    _pauseTokens.add(token);
    accepting = false;
    contextCancel.cancel();
    return token;
  }

  void resume([Object? token]) {
    if (token != null) _pauseTokens.remove(token);
    if (_pauseTokens.isNotEmpty) return;
    accepting = true;
    contextCancel = EduCancelToken();
  }

  Future<void> drain() => inflight == 0 ? Future.value() : (_drained ??= Completer<void>()).future;

  void release() {
    inflight--;
    if (inflight == 0) {
      _drained?.complete();
      _drained = null;
    }
  }
}

class _Pulse extends ChangeNotifier {
  void pulse() => notifyListeners();
}
