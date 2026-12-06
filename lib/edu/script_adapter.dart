import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/edu/script_data.dart';
import 'package:superxd/edu/script_http.dart';
import 'package:superxd/edu/script_runtime.dart';

class ScriptAdapter implements EduAdapter {
  ScriptAdapter({
    required this.school,
    required this.plugin,
    http.Client? client,
    this.enabled,
    this.requiresConsent,
    this.deterministicSamples = false,
    this.onLog,
    this.onMeasured,
  }) {
    _http = ScriptHttp(
      manifest: plugin.manifest,
      school: school,
      cookies: _cookies,
      client: client,
    );
  }
  @override
  final SchoolProfile school;
  final EduPluginPackage plugin;
  final bool Function()? enabled;
  final bool Function(bool login)? requiresConsent;
  final bool deterministicSamples;
  final void Function(String level, String message)? onLog;
  final void Function(String method, ScriptRunResult result)? onMeasured;
  final _cookies = ScriptCookies();
  final _session = <String, String>{};
  final _terms = <String, EduTerm>{};
  final _runtime = ScriptRuntime();
  late final ScriptHttp _http;
  void Function()? onDispose;
  var _disposed = false;
  bool requiresLogin = false;
  bool automaticLogin = false;
  var _captcha = false;
  int _epoch = 0;
  DateTime? deadline;
  @override
  String get version => plugin.manifest.version.toString();
  @override
  Set<EduCapability> get capabilities => plugin.manifest.capabilities;
  @override
  bool get canRefreshCaptcha => _captcha;
  @override
  void cancelRequests() {
    _epoch++;
    _http.cancel();
    _runtime.cancel();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    onDispose?.call();
    cancelRequests();
    _http.close();
    _runtime.close();
    clearSession();
  }

  @override
  void clearSession() {
    _cookies.clear();
    _session.clear();
    _terms.clear();
    _captcha = false;
  }

  @override
  String exportSession() => jsonEncode({
    'requiresLogin': requiresLogin,
    'cookies': _cookies.snapshot(),
    'session': _session,
    'terms': _terms.values
        .map(
          (term) => {'id': term.id, 'name': term.name, 'year': term.storage.xn},
        )
        .toList(),
  });
  @override
  void restoreSession(String snapshot) {
    final map = jsonDecode(snapshot) as Map<String, dynamic>;
    requiresLogin = map['requiresLogin'] == true;
    final session = map['session'];
    if (session is! Map<String, dynamic> ||
        session.values.any((value) => value is! String)) {
      throw const FormatException('script session');
    }
    if (session.entries.any(
          (entry) => entry.key.runes.isEmpty || entry.key.runes.length > 64,
        ) ||
        session.entries.fold<int>(
              0,
              (sum, entry) =>
                  sum +
                  utf8.encode(entry.key).length +
                  utf8.encode(entry.value as String).length,
            ) >
            65536) {
      throw const FormatException('script session limit');
    }
    clearSession();
    _cookies.restore(map['cookies']);
    _session.addAll(session.cast<String, String>());
    for (final raw in scriptList(map['terms'] ?? [], 'session.terms', 100)) {
      final term = scriptTerm(raw);
      _terms[term.id] = term;
    }
  }

  @override
  EduTerm term(TermRef stored) =>
      _terms[stored.key] ??
      EduTerm(id: stored.key, name: stored.label, storage: stored);
  @override
  bool matchesGradeTerm(String label, EduTerm requested) =>
      label == requested.id;
  Map<String, Object?> _term(EduTerm term) => {
    'term': {'id': term.id, 'name': term.name, 'year': term.storage.xn},
  };
  Future<Object?> _call(String method, Map<String, Object?> input) async {
    if (_disposed || (enabled != null && !enabled!())) {
      throw const EduAdapterException(EduFailure.unavailable, '此账号的教务适配不可用');
    }
    if (requiresConsent?.call(!automaticLogin && (method == 'login' || method == 'refreshCaptcha')) == true) {
      if (automaticLogin || (method != 'login' && method != 'refreshCaptcha')) {
        throw const EduAdapterException(EduFailure.unavailable, '此版本尚未获得授权');
      }
      throw const EduAdapterException(EduFailure.consentRequired, '请先确认教务插件的授权说明');
    }
    // [人工决策-2026-12-04 19:57:41] 跨主版本升级或回滚按会话失效处理：记住账号的自动重登一次，未记住或重登失败转登录页。
    if (requiresLogin &&
        method != 'login' &&
        method != 'refreshCaptcha' &&
        method != 'check') {
      throw const EduAdapterException(EduFailure.sessionExpired, '教务插件已更新，请重新登录');
    }
    final epoch = _epoch;
    var wall = const Duration(seconds: 60);
    final until = deadline;
    if (until != null && until.difference(DateTime.now().toUtc()) < wall) {
      wall = until.difference(DateTime.now().toUtc());
    }
    if (wall <= Duration.zero) scriptResourceLimit();
    try {
      final run = await _runtime.run(
        manifest: plugin.manifest,
        school: school,
        source: plugin.script,
        method: method,
        input: input,
        session: Map.from(_session),
        http: _http,
        cookies: _cookies,
        wallLimit: wall,
        deterministicSamples: deterministicSamples,
        log: onLog,
      );
      if (enabled != null && !enabled!()) {
        throw const EduAdapterException(EduFailure.unavailable, '此账号的教务适配不可用');
      }
      if (epoch != _epoch) scriptInvalidCall();
      onMeasured?.call(method, run);
      final output = run.output;
      if (output['invalidResult'] == true) invalidScriptData('result');
      if (output['ok'] != true) {
        if (output['failure'] case final Map<Object?, Object?> failure) {
          final code = failure['code'];
          final kind = _failures[code];
          if (kind == null) scriptInvalidCall();
          final supplied = failure['message'];
          final message =
              supplied is String &&
                  supplied.runes.isNotEmpty &&
                  supplied.runes.length <= 60 &&
                  !supplied.contains(RegExp(r'[\r\n]|https?://|<[^>]+>')) &&
                  ![
                    ..._cookies.allValues,
                    for (final value in [
                      ..._session.values,
                      ...run.session.values,
                    ])
                      if (value.runes.length >= 8) value,
                    input['password'] as String? ?? '',
                  ].any(
                    (secret) => secret.isNotEmpty && supplied.contains(secret),
                  )
              ? supplied
              : _messages[kind]!;
          throw EduAdapterException(kind, message);
        }
        scriptInvalidCall();
      }
      _session
        ..clear()
        ..addAll(run.session);
      return output['value'];
    } catch (error, stack) {
      campusLog(
        '[ScriptAdapter] action=$method errorType=${error is EduAdapterException ? error.cause ?? error.failure.name : 'SCRIPT_ERROR'}\n$stack',
      );
      if (error is EduAdapterException) rethrow;
      throw const EduAdapterException(
        EduFailure.failed,
        '教务插件运行失败',
        cause: 'SCRIPT_ERROR',
      );
    }
  }

  Future<void> check() async {
    await _call('check', {});
  }

  @override
  Future<EduLogin> login(
    String account,
    String password, {
    String captcha = '',
  }) async {
    requireEduCapability(this, EduCapability.password);
    final map = scriptObject(
      await _call('login', {
        'account': account,
        'password': password,
        'captcha': captcha,
      }),
      'login',
      {'status', 'loginId', 'name', 'terms', 'currentTermId', 'captcha'},
    );
    if (map['status'] == 'captcha') {
      _captcha = true;
      return EduLogin(captcha: scriptCaptcha(map['captcha']));
    }
    if (map['status'] != 'ok') invalidScriptData('login.status');
    final id = scriptText(map['loginId'], 'login.loginId', min: 1);
    scriptText(map['name'], 'login.name');
    final terms = scriptTerms({
      'terms': map['terms'] ?? [],
      'currentTermId': map['currentTermId'],
    });
    for (final term in terms.terms) {
      _terms[term.id] = term;
    }
    _captcha = false;
    requiresLogin = false;
    return EduLogin(loginId: id, terms: terms.terms, current: terms.current);
  }

  @override
  Future<CaptchaView> refreshCaptcha() async {
    requireEduCapability(this, EduCapability.captcha);
    return scriptCaptcha(await _call('refreshCaptcha', {}));
  }

  @override
  Future<EduProfile> fetchProfile() async {
    requireEduCapability(this, EduCapability.profile);
    final map = scriptObject(await _call('profile', {}), 'profile', {
      'loginId',
      'name',
      'currentTermId',
    });
    scriptText(map['name'], 'profile.name');
    final current = scriptText(
      map['currentTermId'],
      'profile.currentTermId',
      max: 33,
    );
    return EduProfile(
      loginId: scriptText(map['loginId'], 'profile.loginId', min: 1),
      current: _terms[current],
    );
  }

  @override
  Future<EduTerms> listTerms() async {
    requireEduCapability(this, EduCapability.terms);
    final terms = scriptTerms(await _call('terms', {}));
    for (final term in terms.terms) {
      _terms[term.id] = term;
    }
    return terms;
  }

  @override
  Future<EduSchedule> fetchSchedule(EduTerm term) async {
    requireEduCapability(this, EduCapability.schedule);
    return scriptSchedule(await _call('schedule', _term(term)));
  }

  @override
  Future<EduGrades> fetchGrades(EduTerm term) async {
    requireEduCapability(this, EduCapability.grades);
    return scriptGrades(await _call('grades', _term(term)));
  }

  @override
  Future<EduBells> fetchBells(EduTerm term) async {
    requireEduCapability(this, EduCapability.bells);
    return scriptBells(await _call('bells', _term(term)));
  }
}

const _failures = {
  'INVALID_CREDENTIALS': EduFailure.invalidCredentials,
  'ACCOUNT_LOCKED': EduFailure.accountLocked,
  'CAPTCHA_REQUIRED': EduFailure.captchaRequired,
  'CAPTCHA_WRONG': EduFailure.captchaWrong,
  'SESSION_EXPIRED': EduFailure.sessionExpired,
  'RATE_LIMITED': EduFailure.rateLimited,
  'PAGE_CHANGED': EduFailure.pageChanged,
  'NOT_AVAILABLE': EduFailure.notAvailable,
  'UNSUPPORTED': EduFailure.unsupported,
};
const _messages = {
  EduFailure.invalidCredentials: '账号或密码不正确',
  EduFailure.accountLocked: '教务账号已锁定',
  EduFailure.captchaRequired: '需要填写验证码',
  EduFailure.captchaWrong: '验证码不正确',
  EduFailure.sessionExpired: '教务登录已失效，需要重新登录',
  EduFailure.rateLimited: '教务请求过于频繁，请稍后再试',
  EduFailure.pageChanged: '教务返回的数据格式不符合规范',
  EduFailure.notAvailable: '教务暂不可用',
  EduFailure.unsupported: '此教务适配不支持这项功能',
};
