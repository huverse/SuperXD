import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/gateway/edu_errors.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/local/app_database.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/gateway_code.dart';

// 登录暂态只属于本次认证，不读取或清理正在使用的账号数据库。
// 教务连不上时的提示（登录与同步共用）：学校对部分校外网络不回应或断开（11-16 用户诊断包：移动网络下首个请求 25 秒无响应、随后连接被断开，
// 同一时刻从别的网络访问正常），应用这边放不行，只能请用户换网络。
const eduTimeoutMessage = '学校教务系统没有响应，可能是当前网络连不上学校，换个网络（如校园网）再试';
const eduUnreachableMessage = '连不上学校教务系统，换个网络（如校园网）再试';

class EduAuth {
  EduAuth({required this.adapter, DateTime Function()? now}) : _now = now ?? DateTime.now;

  final EduAdapter adapter;
  final DateTime Function() _now;
  String? _account;
  String? _password;
  SavedSession? _session;
  EduLogin? _authenticated;
  int _epoch = 0;
  bool _busy = false;

  SavedSession? get session => _session;

  void cancel() {
    _epoch++;
    _account = null;
    _password = null;
    _session = null;
    _authenticated = null;
    _busy = false;
    adapter.cancelRequests();
    adapter.clearSession();
  }

  Future<GatewayResult<LoginView>> login(String account, String password) {
    cancel();
    _account = account;
    _password = password;
    return _attempt(() { requireEduCapability(adapter, EduCapability.password); return adapter.login(account, password); });
  }

  Future<GatewayResult<LoginView>> submitLoginCaptcha(String code) {
    if (_busy) return Future.value(_fail(GatewayCode.loginBusy, '登录处理中，请稍候'));
    final account = _account;
    final password = _password;
    if (account == null || password == null) return Future.value(_fail(GatewayCode.loginFailed, '请重新登录'));
    return _attempt(() { requireEduCapability(adapter, EduCapability.captcha); return adapter.login(account, password, captcha: code); });
  }

  Future<GatewayResult<CaptchaView>> refreshLoginCaptcha() {
    if (_busy) return Future.value(_fail(GatewayCode.loginBusy, '登录处理中，请稍候'));
    if (_account == null || _password == null || !adapter.canRefreshCaptcha) {
      return Future.value(_fail(GatewayCode.loginFailed, '请重新登录'));
    }
    return _run(() async { requireEduCapability(adapter, EduCapability.captcha); return GatewayResult(ok: true, source: 'edu', fetchedAt: _stamp(), data: await adapter.refreshCaptcha()); });
  }

  Future<GatewayResult<LoginView>> submitLoginPasswordChange(String newPassword) {
    if (_busy) return Future.value(_fail(GatewayCode.loginBusy, '登录处理中，请稍候'));
    if (adapter is! EduPasswordAdapter) return Future.value(_fail(GatewayCode.adapterUnsupported, '当前教务适配不支持修改密码'));
    if (_account == null || _password == null) return Future.value(_fail(GatewayCode.loginFailed, '请重新登录'));
    return _attempt(() => (adapter as EduPasswordAdapter).submitForcedPasswordChange(newPassword), keepOnPolicyError: true);
  }

  Future<GatewayResult<LoginView>> _attempt(Future<EduLogin> Function() request, {bool keepOnPolicyError = false}) {
    final epoch = _epoch;
    return _run(() async {
      final result = await request();
      if (epoch != _epoch) return _fail(GatewayCode.accountChanged, '登录操作已取消或被替换');
      if (result.passwordChange != null) {
        return GatewayResult(ok: true, needsInput: 'passwordChange', source: 'edu', fetchedAt: _stamp(), data: LoginView(passwordChange: result.passwordChange));
      }
      if (result.captcha != null) {
        return GatewayResult(ok: true, needsInput: 'captcha', source: 'edu', fetchedAt: _stamp(), data: LoginView(captcha: result.captcha!));
      }
      _account = null;
      _password = null;
      final loginId = result.loginId?.trim() ?? '';
      if (loginId.isEmpty) {
        return _fail(GatewayCode.upstreamFormat, '教务未返回有效账号身份，未切换账号');
      }
      _authenticated = result;
      _session = SavedSession(
        loginId: loginId,
        displayName: '',
        className: '',
        cookieJson: adapter.exportSession(),
        savedAt: _stamp(),
      );
      return GatewayResult(ok: true, source: 'edu', fetchedAt: _session!.savedAt, data: LoginView(session: SessionView(loginId: loginId, name: '', className: '')));
    }, keepOnPolicyError: keepOnPolicyError);
  }

  // 固定账号网关和账号切换门面共用同一份会话、学期落库规则。
  Future<void> persistSession(AppDatabase database) async {
    final saved = _session;
    final result = _authenticated;
    if (saved == null || result == null) throw StateError('尚未完成认证');
    await database.writeSession(saved);
    final terms = result.terms.map((term) => term.storage).toList();
    if (terms.isEmpty && result.current != null) terms.add(result.current!.storage);
    if (terms.isNotEmpty) await database.saveTerms(terms, currentXn: result.current?.storage.xn, currentXq: result.current?.storage.xq);
  }

  Future<GatewayResult<T>> _run<T>(Future<GatewayResult<T>> Function() request, {bool keepOnPolicyError = false}) async {
    final epoch = _epoch;
    _busy = true;
    GatewayResult<T> result;
    try {
      result = await request();
    } on EduAdapterException catch (error, stack) {
      _log(error.cause ?? error, stack, eduGatewayCode(error.failure));
      result = _fail(eduGatewayCode(error.failure), error.message);
    } on TimeoutException catch (error, stack) {
      _log(error, stack, GatewayCode.networkTimeout);
      result = _fail(GatewayCode.networkTimeout, eduTimeoutMessage);
    } on FormatException catch (error, stack) {
      _log(error, stack, GatewayCode.upstreamFormat);
      result = _fail(GatewayCode.upstreamFormat, '教务返回的数据格式异常');
    } on SocketException catch (error, stack) {
      _log(error, stack, GatewayCode.networkFailed);
      result = _fail(GatewayCode.networkFailed, eduUnreachableMessage);
    } on http.ClientException catch (error, stack) {
      _log(error, stack, GatewayCode.networkFailed);
      result = _fail(GatewayCode.networkFailed, eduUnreachableMessage);
    } catch (error, stack) {
      _log(error, stack, GatewayCode.loginFailed);
      result = _fail(GatewayCode.loginFailed, '登录未完成，请重试');
    }
    if (epoch != _epoch) return _fail(GatewayCode.accountChanged, '登录操作已取消或被替换');
    _busy = false;
    if (!result.ok && !(keepOnPolicyError && result.error?.code == GatewayCode.passwordPolicyInvalid)) cancel();
    return result;
  }


  void _log(Object error, StackTrace stack, String code) => campusLog('[KingoAuth] code=$code errorType=${error.runtimeType}\n$stack');

  String _stamp() => _now().toUtc().toIso8601String();

  GatewayResult<T> _fail<T>(String code, String message) => GatewayResult(ok: false, source: 'edu', fetchedAt: _stamp(), error: GatewayError(code: code, message: message));
}
