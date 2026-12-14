part of 'package:superxd/edu/kingo_client.dart';

Map<String, String> _inputs(Element root) => {
  for (final input in root.querySelectorAll('input'))
    if ((input.attributes['name'] ?? input.id).isNotEmpty) input.attributes['name'] ?? input.id: input.attributes['value'] ?? '',
};

String _message(Document doc) {
  for (final node in doc.querySelectorAll('script, style, noscript')) {
    node.remove();
  }
  final text = (doc.querySelector('#msg, .errors, .error, .alert-danger, [role=alert]') ?? doc.body)?.text ?? '';
  return text.trim().replaceAll(RegExp(r'\s+'), ' ');
}

Never _reject(String code, String message) => throw KingoCallException(LoginFailure(code: code, message: message));

void _validate(PasswordPolicy policy, String oldPassword, String newPassword) {
  final reason = policy.validate(newPassword, oldPassword: oldPassword);
  if (reason != null) _reject(GatewayCode.passwordPolicyInvalid, reason);
}

PasswordPolicy _policy(Map<String, String> fields) {
  int read(String key, int fallback) {
    final n = int.tryParse(fields[key] ?? '');
    return n != null && n >= 0 ? n : fallback;
  }

  const p = PasswordPolicy.casDefault;
  return PasswordPolicy(
    minLength: read('minLength', p.minLength),
    maxLength: read('maxLength', p.maxLength),
    minDigits: read('numLength', p.minDigits),
    minLetters: read('lettersLength', p.minLetters),
    minSpecialChars: read('specialCharLength', p.minSpecialChars),
    asciiSafeOnly: true,
  );
}

class _CasForm {
  _CasForm(this.action, this.fields, this.key, this.image);
  final Uri action;
  final Map<String, String> fields;
  final RegExpMatch? key;
  final Uri? image;
  bool get login => key != null && (fields['lt'] ?? '').isNotEmpty;
  bool get forced => (fields['myid'] ?? '').isNotEmpty && (fields.containsKey('password1') || fields.containsKey('minLength'));
}

class _ForcedChange {
  _ForcedChange(this.oldPassword, this.policy, {this.cas, this.kingo});
  final String oldPassword;
  final PasswordPolicy policy;
  _CasForm? cas;
  final Map<String, String>? kingo;
}

class _SafeChange {
  _SafeChange(this.code, this.policy, this.oldPassword, this.newPassword);
  final String code, oldPassword, newPassword;
  final PasswordPolicy policy;
}

extension _KingoPassword on KingoClient {
  String _casCookieHeader(Uri uri) {
    final keys =
        _casCookies.keys
            .where((k) => uri.path == k.path || uri.path.startsWith(k.path.endsWith('/') ? k.path : '${k.path}/'))
            .toList()
          ..sort((a, b) => b.path.length.compareTo(a.path.length));
    return keys.map((k) => '${k.name}=${_casCookies[k]}').join('; ');
  }

  // 含凭据的表单和验证码只能留在配置的 HTTPS 站点；跨站只跟随不带正文的票据跳转。
  Uri _casUri(Uri uri) {
    if (uri.scheme != 'https' || uri.origin != casOrigin || uri.origin == baseOrigin || uri.userInfo.isNotEmpty) {
      throw const FormatException('教务返回了非同源地址');
    }
    return uri;
  }

  _CasForm? _form(Document doc, String body, Uri from) {
    final form = doc.querySelector('form#fm1');
    if (form == null) return null;
    final fields = _inputs(form);
    if ((fields['execution'] ?? '').isEmpty) return null;
    final key = RegExp(r'''new\s+RSAKeyPair\(\s*['"]([\da-fA-F]+)['"]\s*,\s*['"]['"]\s*,\s*['"]([\da-fA-F]+)['"]''')
        .firstMatch(body);
    final image = doc
        .querySelectorAll('img[src]')
        .where(
          (img) => RegExp('captcha|validatecode|verifycode', caseSensitive: false).hasMatch('${img.id} ${img.attributes["src"]}'),
        )
        .firstOrNull;
    final src = image?.attributes['src'];
    return _CasForm(_casUri(from.resolve(form.attributes['action'] ?? '')), fields, key, src == null ? null : from.resolve(src));
  }

  Future<KingoResponse> _casPost(Uri action, Map<String, String> fields) =>
      _send('POST', _casUri(action).toString(), Uri(queryParameters: fields).query, accept: 'text/html', redirects: true);

  Future<({Uri action, KingoResponse response})?> _authenticate(
    String service,
    String account,
    String password,
    String captcha,
  ) async {
    var form = _captchaForm;
    if (form == null) {
      final url = _casUri(Uri.parse(casLoginUrl!).replace(queryParameters: {'service': service}));
      final page = await _get(url.toString(), accept: 'text/html');
      form = _form(html.parse(page.body), page.body, url);
    }
    if (form == null || !form.login) return null;
    final key = form.key!;
    final response = await _casPost(form.action, {
      'username': account,
      'password': lyuapRsaEncrypt(password, key[1]!, key[2]!),
      'captcha': captcha,
      'warn': 'true',
      'lt': form.fields['lt']!,
      'execution': form.fields['execution']!,
      '_eventId': 'submit',
    });
    _captchaForm = null;
    return (action: form.action, response: response);
  }

  Future<({Uri uri, KingoResponse response})> _followResponse(Uri from, KingoResponse response, {bool safe = false}) async {
    var uri = from;
    for (var hops = 0; response.status >= 300; hops++) {
      final location = response.headers['location'];
      if (hops >= 6 || location == null || location.isEmpty) throw const FormatException('统一认证跳转异常');
      uri = uri.resolve(location);
      if (safe) _casUri(uri);
      if ((uri.scheme != 'https' && uri.scheme != 'http') || uri.userInfo.isNotEmpty) throw const FormatException('教务返回了非同源地址');
      response = await _send('GET', uri.toString(), null, accept: 'text/html', redirects: true);
    }
    if (uri.origin != (safe ? casOrigin : baseOrigin)) throw const FormatException('统一认证未完成');
    return (uri: uri, response: response);
  }

  Future<Uri> _follow(Uri from, KingoResponse response, {bool safe = false}) async =>
      (await _followResponse(from, response, safe: safe)).uri;

  Future<KingoLoginResult> _ticket(Uri action, KingoResponse response, String password) async {
    final home = await _follow(action, response);
    _casCookies.clear();
    return _finishKingo(home.replace(query: '', path: home.path.split(';').first).toString(), password);
  }

  Future<CaptchaViewData> _casImage(_CasForm form) async {
    final image = await _getBytes(_casUri(form.image!).toString(), accept: 'image/*');
    return CaptchaViewData(
      prompt: '请输入图中的验证码',
      hint: '请输入图中的验证码',
      contentType: (image.headers['content-type'] ?? 'image/jpeg').split(';').first.trim(),
      imageBase64: base64Encode(image.bodyBytes),
    );
  }

  bool _offline(Object e) =>
      e is! http.RequestAbortedException &&
      (e is IOException ||
          e is http.ClientException ||
          e is TimeoutException ||
          e is KingoCallException && e.failure.code == GatewayCode.upstreamHttp && (e.status ?? 0) >= 500);

  Future<KingoLoginResult?> _loginCas(String account, String password, String captcha) async {
    final epoch = _requestEpoch;
    final ({Uri action, KingoResponse response})? attempt;
    try {
      attempt = await _authenticate('$base/caslogin', account, password, captcha);
    } catch (e) {
      if (captcha.isNotEmpty || epoch != _requestEpoch || !_offline(e)) rethrow;
      return null;
    }
    if (attempt == null) return null;
    final (:action, :response) = attempt;
    if (response.status >= 300) return _ticket(action, response, password);
    final doc = html.parse(response.body);
    final form = _form(doc, response.body, action);
    if (form != null && form.forced) return _challenge(_ForcedChange(password, _policy(form.fields), cas: form));
    final error = _loginError(_message(doc));
    if (error.code == GatewayCode.captchaRequired &&
        form != null &&
        form.login &&
        form.image?.scheme == 'https' &&
        form.image?.origin == casOrigin) {
      _captchaForm = form;
      return KingoLoginResult(ok: false, needsCaptcha: true, captcha: await _casImage(form));
    }
    if (error.code == GatewayCode.passwordWrong) {
      clearSession();
      try {
        final direct = await _loginDirect(account, password, captcha: '');
        if (direct.failure?.code != GatewayCode.serverUnavailable) return direct;
      } catch (e) {
        if (!_offline(e) && e is! StateError) rethrow;
      }
    }
    return KingoLoginResult(ok: false, needsCaptcha: false, failure: error);
  }

  LoginFailure _loginError(String msg) {
    if (msg.contains('锁定')) return const LoginFailure(code: GatewayCode.accountLocked, message: '教务账号已锁定');
    if (msg.contains('验证码')) return const LoginFailure(code: GatewayCode.captchaRequired, message: '统一认证需要验证码');
    if (RegExp('用户名或密码|账号或密码|密码错误').hasMatch(msg)) {
      return const LoginFailure(code: GatewayCode.passwordWrong, message: '账号或密码不正确');
    }
    return LoginFailure(code: GatewayCode.loginFailed, message: msg.isEmpty || msg.length > 80 ? '统一认证登录失败' : msg);
  }

  KingoLoginResult _challenge(_ForcedChange pending) {
    _forced = pending;
    return KingoLoginResult(
      ok: true,
      needsCaptcha: false,
      passwordChange: PasswordChangeView(forced: true, prompt: '教务要求先修改密码才能继续登录', policy: pending.policy),
    );
  }

  Future<KingoResponse> _submitForcedCas(_ForcedChange pending, String password) async {
    final form = pending.cas!;
    final response = await _casPost(form.action, {
      'myid': form.fields['myid']!,
      'password': password,
      'password1': password,
      'strength': '${lyuapPasswordStrength(password)}',
      'execution': form.fields['execution']!,
      '_eventId': 'submit',
    });
    if (response.status >= 300) return response;
    final doc = html.parse(response.body);
    final next = _form(doc, response.body, form.action);
    if (next == null) _reject(GatewayCode.loginFailed, '统一认证已失效，请重新登录');
    pending.cas = _CasForm(next.action, {...form.fields, ...next.fields}, null, null);
    final msg = _message(doc);
    _reject(GatewayCode.passwordPolicyInvalid, msg.isEmpty || msg.length > 80 ? '新密码不符合教务要求' : msg);
  }

  Future<KingoLoginResult> _completeForced(String password) async {
    final pending = _forced;
    if (pending == null) _reject(GatewayCode.loginFailed, '请重新登录');
    _validate(pending.policy, pending.oldPassword, password);
    if (pending.cas case final form?) {
      final response = await _submitForcedCas(pending, password);
      _forced = null;
      return _ticket(form.action, response, password);
    }
    await _updateKingo(pending.kingo!, pending.oldPassword, password, forced: true);
    _forced = null;
    return _finishKingo('/frame/homes.action', password, changed: true);
  }

  String _modifyPath(bool forced) => '/frame/desk/showUserModifyPassword${forced ? '4PostLogin' : ''}.action';

  Future<Map<String, String>> _kingoFields({required bool forced}) async {
    final page = await _get(_modifyPath(forced));
    _throwIfExpired(page.body);
    final fields = _inputs(html.parse(page.body).documentElement!);
    if ((fields['userCode'] ?? '').isEmpty || (fields['loginId'] ?? '').isEmpty) throw const FormatException('教务改密页面缺少账号');
    return fields;
  }

  Future<void> _updateKingo(Map<String, String> fields, String oldPassword, String password, {required bool forced}) async {
    final referer = _modifyPath(forced);
    final keys = await _keys(referer);
    final body = encodeKingoUpdatePasswordBody(
      userCode: fields['userCode']!,
      loginId: fields['loginId']!,
      oldPassword: oldPassword,
      newPassword: password,
      deskey: keys.deskey,
      timestamp: keys.timestamp,
      phone: fields['txt_sjhm'] ?? '',
      question: fields['pwdquestion'] ?? '',
      answer: fields['pwdanswer'] ?? '',
    );
    final result = (await _post('/frame/desk/updatePassword.action', body, referer: referer)).body.trim();
    if (result == '1') return;
    if (result == '2') _reject(GatewayCode.passwordWrong, '原密码不正确');
    if (result.startsWith('3')) {
      final msg = result.replaceFirst(RegExp(r'^3[\s:：,，。！!、|.-]*'), '');
      _reject(GatewayCode.passwordPolicyInvalid, msg.isEmpty ? '新密码不符合教务要求' : msg);
    }
    _reject(GatewayCode.loginFailed, '教务密码修改失败');
  }

  Future<PasswordChangeView?> _changePassword(String account, String oldPassword, String password) async {
    cancelPasswordChange();
    if (casLoginUrl == null || casSafeBase == null) {
      _validate(PasswordPolicy.kingoDefault, oldPassword, password);
      Map<String, String> fields;
      try {
        fields = await _kingoFields(forced: false);
      } on KingoCallException catch (e) {
        if (e.failure.code != GatewayCode.sessionExpired) rethrow;
        clearSession();
        final result = await _loginDirect(account, oldPassword, captcha: '');
        if (!result.ok) {
          throw KingoCallException(result.failure ?? const LoginFailure(code: GatewayCode.captchaRequired, message: '请重新登录完成验证'));
        }
        if (result.needsPasswordChange) {
          await _completeForced(password);
          return null;
        }
        fields = await _kingoFields(forced: false);
      }
      if (fields['loginId'] != account) _reject(GatewayCode.loginFailed, '教务账号不一致');
      await _updateKingo(fields, oldPassword, password, forced: false);
      return null;
    }
    clearSession();
    final service = _casUri(Uri.parse('$casSafeBase/jsp/login.jsp'));
    final attempt = await _authenticate(service.toString(), account, oldPassword, '');
    if (attempt == null) throw const FormatException('统一认证页面异常');
    final (:action, :response) = attempt;
    if (response.status < 300) {
      final doc = html.parse(response.body);
      final form = _form(doc, response.body, action);
      if (form == null || !form.forced) throw KingoCallException(_loginError(_message(doc)));
      final policy = _policy(form.fields);
      _validate(policy, oldPassword, password);
      final result = await _submitForcedCas(_ForcedChange(oldPassword, policy, cas: form), password);
      await _follow(form.action, result, safe: true);
      return null;
    }
    await _follow(action, response, safe: true);
    final page = await _get('$casSafeBase/updatepwd.jsp');
    final fields = _inputs(html.parse(page.body).documentElement!);
    final code = fields['code'];
    if (code == null || code.isEmpty) throw const FormatException('改密页面缺少验证码令牌');
    final policy = _policy(fields);
    _validate(policy, oldPassword, password);
    _safe = _SafeChange(code, policy, oldPassword, password);
    return _safeView('请输入图中验证码以确认修改密码');
  }

  Future<CaptchaView> _safeImage() async {
    if (_safe == null) _reject(GatewayCode.operationFailed, '请重新开始修改密码');
    final image = await _getBytes('$casSafeBase/image.jsp?t=${DateTime.now().millisecondsSinceEpoch}', accept: 'image/*');
    return CaptchaView(
      prompt: '请输入图中验证码',
      hint: '请输入图中验证码',
      contentType: (image.headers['content-type'] ?? 'image/jpeg').split(';').first.trim(),
      imageBase64: base64Encode(image.bodyBytes),
    );
  }

  Future<PasswordChangeView> _safeView(String prompt) async =>
      PasswordChangeView(forced: false, prompt: prompt, policy: _safe!.policy, captcha: await _safeImage());

  Future<PasswordChangeView?> _submitSafe(String code) async {
    final pending = _safe;
    if (pending == null) _reject(GatewayCode.operationFailed, '请重新开始修改密码');
    final p = pending.policy;
    final updated = lyuapAsciiPass(pending.newPassword);
    final url = _casUri(Uri.parse('$casSafeBase/pwdchg.jsp'));
    final posted = await _casPost(url, {
      'code': pending.code,
      'minLength': '${p.minLength}',
      'maxLength': '${p.maxLength}',
      'numLength': '${p.minDigits}',
      'lettersLength': '${p.minLetters}',
      'specialCharLength': '${p.minSpecialChars}',
      'updatetype': '1',
      'pwd0': lyuapAsciiPass(pending.oldPassword),
      'pwd1': updated,
      'pwd2': updated,
      'strength': '${lyuapPasswordStrength(pending.newPassword)}',
      'yanimage': code,
    });
    final result = posted.status >= 300 ? (await _followResponse(url, posted, safe: true)).response : posted;
    final alerts = RegExp(r'''alert\(\s*['"]([^'"]+)['"]\s*\)''').allMatches(result.body).map((m) => m[1]!).join(' ');
    final visible = _message(html.parse(result.body));
    final msg = visible.isEmpty ? alerts : alerts.isEmpty ? visible : '$visible $alerts';
    if (msg.contains('成功') && !RegExp('失败|错误|不正确|未成功|不成功').hasMatch(msg)) {
      cancelPasswordChange();
      return null;
    }
    if (msg.contains('验证码')) return _safeView('验证码不正确，请重新输入');
    cancelPasswordChange();
    if (RegExp('原密码|旧密码').hasMatch(msg)) _reject(GatewayCode.passwordWrong, '原密码不正确');
    if (RegExp('规则|密码策略|强度|长度|不符合|相同|新密码').hasMatch(msg)) _reject(GatewayCode.passwordPolicyInvalid, '新密码不符合教务要求');
    _reject(GatewayCode.operationFailed, msg.isEmpty || msg.length > 80 ? '教务密码修改失败' : msg);
  }
}
