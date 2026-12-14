import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/kingo_adapter.dart';
import 'package:superxd/edu/kingo_client.dart';
import 'package:superxd/edu/kingo_codec.dart';
import 'package:superxd/edu/kingo_des.dart';
import 'package:superxd/edu/login_rules.dart';

const account = '20260000001', old = 'OldPass123', updated = 'NewPass456';
const cas = 'https://cas.sdxd.edu.cn:8081';
const classic = SchoolProfile(id: 'classic', name: '合成学校', adapterId: 'builtin.kingo', origin: kingoBase);
const signIn =
    """<form action="/lyuapServer/login" id='fm1'><input value="lt1" name="lt"><input name="execution" value="e1s1"></form>
<script>new RSAKeyPair('03', "", "fffffffb")</script>""";
String forced(String execution) =>
    '<form id="fm1" action="/lyuapServer/$execution"><input name="execution" value="$execution"><input name="myid" value="id"><input name="password1"><input name="minLength" value="10"></form>';
http.Response page(String text, [String? cookie]) =>
    http.Response(text, 200, headers: {'content-type': 'text/html; charset=utf-8', 'set-cookie': ?cookie});
http.Response redirect(String path, [String? cookie]) =>
    http.Response('', 302, headers: {'location': path, 'set-cookie': ?cookie});
Matcher failure(String code) => throwsA(isA<KingoCallException>().having((e) => e.failure.code, 'code', code));

class School {
  bool expired = false;
  String? salt;
  String policy = '1';
  String update = '1';
  String safeReply = '修改成功';
  int images = 0;
  final requests = <http.Request>[];
  http.Response Function(http.Request)? login;
  late final transport = MockClient((r) async {
    requests.add(r);
    final path = r.url.path;
    final cookies = r.headers['cookie'] ?? '';
    if (r.url.origin == cas) {
      expect(cookies, isNot(contains('KINGO')));
      if (path.startsWith('/lyuapServer')) {
        if (r.method == 'POST') expect(cookies, contains('JSESSIONID=CAS'));
        if (login != null) return login!(r);
        return r.method == 'GET'
            ? page(signIn, 'JSESSIONID=CAS; Path=/lyuapServer, CASTGC=T; Path=/')
            : redirect('$kingoBase/caslogin?ticket=ST-test');
      }
      expect(cookies, contains('CASTGC=T'));
      expect(cookies, isNot(contains('JSESSIONID=CAS')));
      if (path == '/safe/jsp/login.jsp') return page('', 'JSESSIONID=SAFE; Path=/safe');
      expect(cookies, contains('JSESSIONID=SAFE'));
      if (path == '/safe/updatepwd.jsp') return page('<input name="code" value="token"><input name="numLength" value="3">');
      if (path == '/safe/image.jsp') return http.Response.bytes([++images], 200);
      if (path == '/safe/pwdchg.jsp') return page(safeReply);
      fail('意外的统一认证请求');
    }
    expect(r.url.origin, kingoBase);
    expect(cookies, isNot(anyOf(contains('CASTGC'), contains('JSESSIONID=CAS'), contains('SAFE'))));
    if (path == '/caslogin') return redirect('/caslogin;jsessionid=KINGO', 'JSESSIONID=KINGO; Path=/');
    if (path.contains(';jsessionid')) return redirect('/frame/homes.html');
    if (path == '/frame/homes.html') expect(cookies, contains('JSESSIONID=KINGO'));
    if (path == '/cas/login.action') return page('var _ssessionid="S";', 'JSESSIONID=KINGO; Path=/');
    if (path.endsWith('SetKingoEncypt.jsp') && salt != null) return page('getEncParams_salt');
    if (r.url.queryParameters['method'] == 'getTempSalt') return page(salt!);
    if (r.url.queryParameters['method'] == 'getTempDeskey') return page('key');
    if (r.url.queryParameters['method'] == 'getTempNowtime') return page('123');
    if (path == '/cas/logon.action') return page('{"status":200,"result":"/frame/homes.html"}');
    if (path.endsWith('SetMainInfo.jsp')) {
      return page("G_USER_CODE='SYNTH_USER_CODE';_loginid='$account';_isPasswordPolicy='$policy';");
    }
    if (path.contains('showUserModifyPassword')) {
      if (expired) {
        expired = false;
        return redirect('/cas/login.action');
      }
      return page('<input name="loginId" value="$account"><input name="userCode" value="SYNTH_USER_CODE">');
    }
    if (path.endsWith('updatePassword.action')) return page(update);
    if (path.endsWith('getDropLists.action')) return page('[{"code":"2026-0","name":"第一学期"}]');
    return page('');
  });
  http.Response form(http.Request r) => page(signIn, 'JSESSIONID=CAS; Path=/lyuapServer, CASTGC=T; Path=/');
  KingoClient client({bool direct = false}) {
    final c = direct ? KingoClient(school: classic, client: transport) : KingoClient(client: transport);
    addTearDown(c.dispose);
    return c;
  }
}

void main() {
  test('加盐、分块 RSA、强度与 UTF16', () {
    expect(saltedLoginToken('plain', '123', 'salt'), 'aaf2fd573bc5d1225bebdc69dd9a47b3');
    expect(lyuapRsaEncrypt('A', '03', 'fffffffb'), '000430c1');
    expect(
      lyuapRsaEncrypt("中!'()*~", '03', 'fffffffb'),
      '51aad614 23d2992d 84af109b ed02a5f0 cbccff0b de09e4a3 bac870ed 001e85f8',
    );
    expect(lyuapAsciiPass('A中'), 'asciiB65B20013');
    expect(lyuapPasswordStrength('Aa1!'), 0);
    expect(lyuapPasswordStrength('Aa1!!'), 4);
  });
  test('明文顺序、重复编码与经典签名', () {
    final body = encodeKingoUpdatePasswordBody(
      userCode: 'U',
      loginId: 'ABC',
      oldPassword: 'a+',
      newPassword: 'abc123!',
      deskey: 'key',
      timestamp: '123',
    );
    final plain = strDec(ascii.decode(base64Decode(body.split('&').first.substring(7))), 'key', null, null);
    expect(
      plain,
      'txt_mm_expression=13&txt_mm_length=7&txt_mm_userzh=1&userCode=U&loginId=ABC&oldPassword=a%2B&newPassword=abc123!&newPassword2=abc123!&txt_sjhm=&pwdquestion=&pwdanswer=&myoldpwd=a%2525252B&mynewpwd=abc123!',
    );
    expect(body, endsWith('&token=${loginToken(plain, "123")}&timestamp=123'));
  });
  test('规则按长度、字符种类、空格和旧密码校验', () {
    const p = PasswordPolicy.casDefault;
    for (final bad in ['a12', 'a' * 21 + '12', 'abcdefgh1', '12345678', 'ab cd123', 'a_bc1234', '中文abcd12', old]) {
      expect(p.validate(bad, oldPassword: old), isNotNull);
    }
    expect(p.validate(updated), isNull);
    expect(const PasswordPolicy(minSpecialChars: 1).validate(updated), isNotNull);
  });
  for (final salt in [null, '', ' salt ']) {
    test('直连签名 salt=$salt', () async {
      final s = School()..salt = salt;
      await s.client(direct: true).login(account, old);
      final plain = buildLoginPlain(account, old, 'S', '');
      expect(
        s.requests.singleWhere((r) => r.url.path.endsWith('logon.action')).body,
        contains('&token=${salt == null || salt.isEmpty ? loginToken(plain, "123") : saltedLoginToken(plain, "123", "salt")}&'),
      );
    });
  }
  test('CAS 跳转与快照只保留青果会话', () async {
    final s = School();
    final a = KingoAdapter(client: s.client());
    expect((await a.login(account, old)).terms, hasLength(1));
    expect(s.requests.first.url.queryParameters['service'], '$kingoBase/caslogin');
    expect(a.exportSession(), contains('KINGO'));
    expect(a.exportSession(), isNot(contains('CASTGC')));
  });
  test('CAS 登录验证码刷新和续交仍使用原会话', () async {
    final s = School();
    var count = 0;
    s.login = (r) {
      if (r.url.path.endsWith('captcha.jsp')) {
        expect(r.headers['cookie'], contains('JSESSIONID=CAS'));
        return http.Response.bytes([++count], 200);
      }
      if (r.method == 'GET') return s.form(r);
      if (r.bodyFields['captcha'] == '') {
        return page('$signIn<p class="errors">验证码错误</p><img src="/lyuapServer/captcha.jsp">');
      }
      expect(r.bodyFields['captcha'], '1234');
      return redirect('$kingoBase/caslogin?ticket=ST-test');
    };
    final a = KingoAdapter(client: s.client());
    expect((await a.login(account, old)).captcha!.imageBase64, 'AQ==');
    expect(a.canRefreshCaptcha, true);
    expect((await a.refreshCaptcha()).imageBase64, 'Ag==');
    expect((await a.login(account, old, captcha: '1234')).loginId, account);
    expect(s.requests.where((r) => r.url.path == '/cas/logon.action'), isEmpty);
  });
  test('CAS 验证码图片在站外时不请求也不回退', () async {
    final s = School();
    s.login = (r) =>
        r.method == 'GET' ? s.form(r) : page('$signIn<p id="msg">请输入验证码</p><img src="https://other.example/captcha.jsp">');
    expect((await s.client().login(account, old)).failure?.code, GatewayCode.captchaRequired);
    expect(s.requests, hasLength(2));
  });
  test('统一认证表单不能将密码提交到青果 HTTP 地址', () async {
    final s = School();
    s.login = (r) => page(signIn.replaceFirst('/lyuapServer/login', '$kingoBase/login'));
    await expectLater(s.client().login(account, old), throwsFormatException);
    expect(s.requests, hasLength(1));
  });
  test('主动改密按实时策略检查，未通过时不请求验证码', () async {
    final s = School();
    s.login = (r) => r.method == 'GET' ? s.form(r) : redirect('$cas/safe/jsp/login.jsp?ticket=ST-test');
    final c = s.client();
    await expectLater(
      c.changePassword(account: account, oldPassword: old, newPassword: 'NewPass12'),
      failure(GatewayCode.passwordPolicyInvalid),
    );
    expect(s.images, 0);
  });
  for (final (message, code) in [
    ('原密码不正确', GatewayCode.passwordWrong),
    ('新密码不符合规则', GatewayCode.passwordPolicyInvalid),
    ('未成功，操作失败', GatewayCode.operationFailed),
  ]) {
    test('主动改密错误分类 $code', () async {
      final s = School()..safeReply = message;
      s.login = (r) => r.method == 'GET' ? s.form(r) : redirect('$cas/safe/jsp/login.jsp?ticket=ST-test');
      final c = s.client();
      await c.changePassword(account: account, oldPassword: old, newPassword: updated);
      await expectLater(c.submitPasswordChangeCaptcha('1234'), failure(code));
      expect(s.requests.where((r) => r.url.path.endsWith('pwdchg.jsp')), hasLength(1));
    });
  }
  test('青果会话失效时在临时客户端重新验证一次', () async {
    final s = School()..expired = true;
    final c = s.client(direct: true);
    expect(await c.changePassword(account: account, oldPassword: old, newPassword: updated), isNull);
    expect(s.requests.where((r) => r.url.path == '/cas/logon.action'), hasLength(1));
    expect(s.requests.where((r) => r.url.path.endsWith('updatePassword.action')), hasLength(1));
  });
  test('拒绝外站跳转', () async {
    final s = School();
    s.login = (r) => r.method == 'GET' ? s.form(r) : redirect('https://other.example/');
    await expectLater(s.client().login(account, old), throwsFormatException);
  });
  test('CAS 强制改密保留新 execution 并继续登录', () async {
    final s = School();
    s.login = (r) => r.method == 'GET'
        ? s.form(r)
        : switch (r.url.path) {
            '/lyuapServer/login' => page(forced('e1s2')),
            '/lyuapServer/e1s2' => page('${forced("e1s3")}<p id="msg">密码不符合规则</p>'),
            _ => redirect('$kingoBase/caslogin?ticket=ST-test'),
          };
    final c = s.client();
    expect((await c.login(account, old)).passwordChange!.policy.minLength, 10);
    await expectLater(c.completeForcedPasswordChange('Short123'), failure(GatewayCode.passwordPolicyInvalid));
    await expectLater(c.completeForcedPasswordChange(updated), failure(GatewayCode.passwordPolicyInvalid));
    expect((await c.completeForcedPasswordChange('GoodPass123')).terms, hasLength(1));
    expect(s.requests.singleWhere((r) => r.url.path.endsWith('e1s3')).bodyFields['execution'], 'e1s3');
  });
  for (final error in ['锁定', '用户名或密码错误', '503', 'timeout', '无表单']) {
    test('CAS 登录处理 $error', () async {
      final s = School();
      s.login = (r) {
        if (error == '503') return http.Response('', 503);
        if (error == 'timeout') throw http.ClientException('offline');
        if (error == '无表单') return page('');
        return r.method == 'GET' ? s.form(r) : page('<p class="errors">$error</p>');
      };
      final result = await s.client().login(account, old);
      expect(result.ok, error != '锁定');
      if (error == '锁定') {
        expect(result.failure!.code, GatewayCode.accountLocked);
        expect(s.requests.length, 2);
      }
    });
  }
  for (final policy in ['0', '2']) {
    test('青果强制 $policy', () async {
      final s = School()
        ..policy = policy
        ..update = '3：密码不符合规则';
      final c = s.client(direct: true);
      expect((await c.login(account, old)).needsPasswordChange, true);
      await expectLater(c.completeForcedPasswordChange(updated), failure(GatewayCode.passwordPolicyInvalid));
      s.update = '1';
      expect((await c.completeForcedPasswordChange(updated)).terms, hasLength(1));
    });
  }
  for (final fast in [true, false]) {
    test('主动改密 fast=$fast', () async {
      final s = School();
      s.login = (r) => r.method == 'GET'
          ? s.form(r)
          : fast && r.url.path.endsWith('/login')
          ? page(forced('e1s2'))
          : redirect('$cas/safe/jsp/login.jsp?ticket=ST-test');
      final a = KingoAdapter(client: s.client());
      final view = await a.startPasswordChange(account: account, oldPassword: old, newPassword: updated);
      if (fast) {
        expect(view, isNull);
        expect(s.images, 0);
        return;
      }
      expect(view!.captcha!.imageBase64, 'AQ==');
      expect((await a.refreshPasswordChangeCaptcha()).imageBase64, 'Ag==');
      s.safeReply = '验证码错误';
      expect((await a.submitPasswordChangeCaptcha('0000'))!.captcha!.imageBase64, 'Aw==');
      s.safeReply = '修改成功';
      expect(await a.submitPasswordChangeCaptcha('1111'), isNull);
      expect(s.requests.last.bodyFields, containsPair('pwd1', lyuapAsciiPass(updated)));
      expect(s.requests.last.bodyFields, containsPair('yanimage', '1111'));
      expect(s.requests.last.bodyFields, containsPair('numLength', '3'));
    });
  }
  test('青果主动改密校验旧密码', () async {
    final s = School()..update = '2';
    final c = s.client(direct: true)..jar['JSESSIONID'] = 'KINGO';
    Future<PasswordChangeView?> start() => c.changePassword(account: account, oldPassword: old, newPassword: updated);
    await expectLater(start(), failure(GatewayCode.passwordWrong));
    s.update = '1';
    expect(await start(), isNull);
  });
  test('CAS /safe/pwdchg.jsp 支持脚本弹窗提示与同源跳转，Cookie 路径尾斜杠归一化', () async {
    var pwdCalls = 0;
    final sentCookies = <String>[];
    final transport = MockClient((r) async {
      final p = r.url.path;
      if (r.url.origin == cas) {
        sentCookies.add(r.headers['cookie'] ?? '');
        if (p == '/lyuapServer/login' && r.method == 'GET') {
          return page(signIn, 'JSESSIONID=CAS1; Path=/lyuapServer/, CASTGC=T; Path=/');
        }
        if (p == '/lyuapServer/login' && r.method == 'POST') {
          return redirect('$cas/safe/jsp/login.jsp?ticket=ST-test', 'JSESSIONID=CAS2; Path=/lyuapServer');
        }
        if (p == '/safe/jsp/login.jsp') return page('', 'JSESSIONID=SAFE; Path=/safe/');
        if (p == '/safe/updatepwd.jsp') return page('<input name="code" value="token">');
        if (p == '/safe/image.jsp') return http.Response.bytes([1], 200, headers: {'content-type': 'image/jpeg; charset=UTF-8'});
        if (p == '/safe/pwdchg.jsp') {
          pwdCalls++;
          if (pwdCalls == 1) return page("<script>alert('验证码不正确！');history.back();</script>");
          return redirect('$cas/safe/result.jsp');
        }
        if (p == '/safe/result.jsp') return page("<script>alert('密码修改成功！');</script>");
      }
      fail('意外请求 ${r.url}');
    });
    final c = KingoClient(client: transport);
    addTearDown(c.dispose);
    final view = await c.changePassword(account: account, oldPassword: old, newPassword: updated);
    expect(view!.captcha!.contentType, 'image/jpeg');
    final retry = await c.submitPasswordChangeCaptcha('0000');
    expect(retry, isNotNull);
    expect(await c.submitPasswordChangeCaptcha('1111'), isNull);
    // POST 到 /lyuapServer/login 时只带一份 JSESSIONID（不因尾斜杠重复）。
    expect(RegExp('JSESSIONID=').allMatches(sentCookies[1]), hasLength(1));
  });
}
