import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/page/account_page.dart';
import 'package:superxd/page/login_page.dart';
import 'package:superxd/theme/campus_theme.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

const _image = CaptchaView(
  prompt: '验证码',
  hint: '请填写',
  contentType: 'image/png',
  imageBase64: 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lN0AAAAASUVORK5CYII=',
);
GatewayResult<T> _ok<T>(T value, [String? input]) =>
    GatewayResult(ok: true, source: 'edu', fetchedAt: '', data: value, needsInput: input);

class _Accounts extends FixtureAccounts {
  _Accounts() : super(FixtureCampusGateway(readText: (key) async => pageFixtures()[key]!), signedIn: true);
  bool enabled = true, captcha = false;
  int loginCancelled = 0, attempts = 0, refreshes = 0, cancelled = 0;
  String? submitted;
  @override
  bool get canChangePassword => enabled;
  @override
  Future<void> cancelLogin() async {
    loginCancelled++;
  }

  @override
  Future<void> cancelPasswordChange() async {
    cancelled++;
  }

  @override
  Future<GatewayResult<LoginView>> loginRemembered(
    String account,
    String password, {
    required bool remember,
    String? schoolId,
  }) async => captcha ? _ok(const LoginView(captcha: _image), 'captcha') : submitLoginCaptcha('');
  @override
  Future<GatewayResult<LoginView>> submitLoginCaptcha(String code) async => _ok(
    const LoginView(
      passwordChange: PasswordChangeView(forced: true, prompt: '教务要求先修改密码才能继续登录', policy: PasswordPolicy.casDefault),
    ),
    'passwordChange',
  );
  @override
  Future<GatewayResult<LoginView>> submitLoginPasswordChange(String newPassword) async {
    attempts++;
    if (attempts == 1) {
      return const GatewayResult(
        ok: false,
        source: 'edu',
        fetchedAt: '',
        error: GatewayError(code: GatewayCode.passwordPolicyInvalid, message: '请换一个新密码'),
      );
    }
    return _ok(const LoginView(session: pageStudent));
  }

  @override
  Future<GatewayResult<PasswordChangeView?>> changeEduPassword({
    required String oldPassword,
    required String newPassword,
    required int expectedGeneration,
  }) async => _ok(
    const PasswordChangeView(forced: false, prompt: '请输入图中验证码以确认修改密码', policy: PasswordPolicy.casDefault, captcha: _image),
    'captcha',
  );
  @override
  Future<GatewayResult<CaptchaView>> refreshPasswordChangeCaptcha() async {
    refreshes++;
    return _ok(_image);
  }

  @override
  Future<GatewayResult<PasswordChangeView?>> submitPasswordChangeCaptcha(String code) async {
    submitted = code;
    return _ok(null);
  }
}

Future<void> tap(WidgetTester tester, String label) async {
  final target = find.text(label).last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> enter(WidgetTester tester, int i, String text) async {
  final field = find.byType(TextField).at(i);
  await tester.ensureVisible(field);
  await tester.enterText(field, text);
  await tester.pumpAndSettle();
}

Future<_Accounts> _mount(WidgetTester tester, {bool login = false, bool large = false, bool enabled = true}) async {
  final gateway = _Accounts()..enabled = enabled;
  final session = AppSession(gateway);
  addTearDown(session.dispose);
  if (large) {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(large ? 2 : 1)),
        child: child!,
      ),
      home: login ? LoginPage(gateway: gateway, session: session) : AccountPage(session: session, name: '合成账号'),
    ),
  );
  await tester.pumpAndSettle();
  return gateway;
}

void main() {
  for (final captcha in [false, true]) {
    testWidgets('登录改密、校验、重试与取消 captcha=$captcha', (tester) async {
      final g = await _mount(tester, login: true)
        ..captcha = captcha;
      await enter(tester, 0, 'A');
      await enter(tester, 1, 'OldPass123');
      await tester.tap(find.byKey(const ValueKey('agree-terms')));
      await tap(tester, '登录');
      if (captcha) {
        await enter(tester, 2, '1234');
        await tap(tester, '确定');
      }
      expect(find.text('修改教务密码'), findsOneWidget);
      if (!captcha) {
        await tap(tester, '取消');
        expect(g.loginCancelled, 1);
        return;
      }
      final first = find.byType(TextField).evaluate().length - 2;
      await enter(tester, first, 'short');
      await enter(tester, first + 1, 'short');
      expect(find.textContaining('8 至 20'), findsWidgets);
      expect(g.attempts, 0);
      for (final password in ['NewPass456', 'GoodPass789']) {
        await enter(tester, first, password);
        await enter(tester, first + 1, password);
        await tap(tester, '确定并登录');
        if (g.attempts == 1) expect(find.text('请换一个新密码'), findsOneWidget);
      }
      expect(g.attempts, 2);
      expect(find.text('修改教务密码'), findsNothing);
    });
  }
  testWidgets('适配未开放改密时隐藏入口', (tester) async {
    await _mount(tester, enabled: false);
    expect(find.text('修改教务密码'), findsNothing);
  });
  for (final large in [false, true]) {
    testWidgets('主动改密、刷新验证码与确认 large=$large', (tester) async {
      final g = await _mount(tester, large: large);
      await tap(tester, '修改教务密码');
      await enter(tester, 0, 'OldPass123');
      await enter(tester, 1, 'NewPass456');
      await enter(tester, 2, 'NewPass456');
      await tap(tester, '确认修改');
      expect(find.text('请输入图中验证码以确认修改密码'), findsOneWidget);
      await tap(tester, '刷新验证码');
      expect(g.refreshes, 1);
      await enter(tester, 0, '4321');
      await tap(tester, '确认修改');
      expect(g.submitted, '4321');
      expect(find.text('教务密码已修改'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  }
  testWidgets('主动改密取消清理临时会话', (tester) async {
    final g = await _mount(tester);
    await tap(tester, '修改教务密码');
    await tap(tester, '取消');
    expect(g.cancelled, 1);
  });
}
