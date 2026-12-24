import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/page/account_page.dart';
import 'package:superxd/page/login_page.dart';
import 'package:superxd/page/school_pages.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_theme.dart';

import 'fixture_campus_gateway.dart';
import 'form_layout_support.dart';
import 'page_fixture_support.dart';

// 选择学校（人工决策见 lib/page/school_pages.dart 文件头）：登录页的学校字段、选择学校页与添加学校页，只用合成学校与合成账号。

class _Memory implements EduSchoolMemory {
  _Memory([this.state = const EduSchoolMemoryState()]);
  EduSchoolMemoryState state;
  // 给了就等它完成才写（测删除中的原地状态）。
  Completer<void>? saving;
  @override
  Future<EduSchoolMemoryState> load() async => state;
  @override
  Future<void> save(EduSchoolMemoryState value) async {
    await saving?.future;
    state = value;
  }
}

// 登录交给网关时记下所选学校；登录本身按失败返回，页面停在登录页。
class _LoginAccounts extends FixtureAccounts {
  _LoginAccounts(super.inner, {this.school}) : super(signedIn: school != null);
  final SchoolProfile? school;
  final schoolIds = <String?>[];
  @override
  SchoolProfile? get activeSchool => school;
  @override
  Future<GatewayResult<LoginView>> loginRemembered(String account, String password, {required bool remember, String? schoolId}) async {
    schoolIds.add(schoolId);
    return const GatewayResult(ok: false, source: 'edu', fetchedAt: 'stamp', error: GatewayError(code: 'LOGIN_FAILED', message: '合成登录失败'));
  }
}

final _otherSchool = SchoolProfile(id: customSchoolId('builtin.kingo', 'https://jw.example.edu'), name: '示例理工学院', adapterId: 'builtin.kingo', origin: 'https://jw.example.edu');
final _usedSchool = SchoolProfile(id: customSchoolId('builtin.kingo', 'http://jw.normal.example:8080'), name: '示例师范学院', adapterId: 'builtin.kingo', origin: 'http://jw.normal.example:8080');

Future<EduSchools> _schools(_Memory memory, {Map<String, int> used = const {}}) async {
  final schools = EduSchools(memory: memory, builtins: const [builtinKingoSchool], bindingCount: (id) async => used[id] ?? 0);
  await schools.load();
  return schools;
}

Future<_LoginAccounts> _pumpLogin(WidgetTester tester, EduSchools schools) async {
  final accounts = _LoginAccounts(FixtureCampusGateway(readText: (name) async => pageFixtures()[name]!));
  final session = AppSession(accounts);
  await session.restore();
  addTearDown(session.dispose);
  await tester.pumpWidget(SuperXdApp(session: session, backgroundPhase: .18, services: AppServices(display: DisplaySettings.memory(), schools: schools)));
  await tester.pumpAndSettle();
  return accounts;
}

Future<void> _tapText(WidgetTester tester, String text) async {
  await tester.ensureVisible(find.text(text).last);
  await tester.tap(find.text(text).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('登录页最上面是学校，默认内置；添加学校时原地报错，加好后选中并记住，登录带上所选学校', (tester) async {
    final memory = _Memory();
    final schools = await _schools(memory);
    final accounts = await _pumpLogin(tester, schools);
    expect(find.byType(LoginPage), findsOneWidget);
    expect(find.text('学校'), findsOneWidget);
    expect(find.byTooltip('修改教务地址'), findsNothing);
    expect(find.text('山东现代学院'), findsOneWidget);

    await _tapText(tester, '山东现代学院');
    expect(find.text('选择学校'), findsOneWidget);
    expect(find.text('青果教务 · 内置'), findsNothing, reason: '说明行按项排，不是一整句');
    expect(find.byType(SchoolPickerPage), findsOneWidget);

    await _tapText(tester, '添加学校');
    expect(find.byType(SchoolAddPage), findsOneWidget);
    expect(find.text('学号和密码会直接发到这个地址，请只填学校官方的教务系统。'), findsOneWidget, reason: '授权说明要在');
    await _tapText(tester, '添加');
    expect(find.text('请输入学校名称'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, '学校名称'), '示例理工学院');
    await tester.enterText(find.widgetWithText(TextField, '教务地址'), 'jw.example.edu');
    await _tapText(tester, '添加');
    expect(find.text('请输入有效的 http 或 https 教务地址'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, '教务地址'), 'https://jw.example.edu/');
    await _tapText(tester, '添加');
    expect(find.byType(LoginPage), findsOneWidget, reason: '加好的学校直接当作选中，回到登录页');
    expect(find.text('示例理工学院'), findsOneWidget);
    expect(memory.state.custom.single.origin, 'https://jw.example.edu');
    expect(memory.state.lastSelectedSchoolId, memory.state.custom.single.id, reason: '选过的学校记住，下次默认');

    await tester.enterText(find.widgetWithText(TextField, '学号'), '20260001');
    await tester.enterText(find.widgetWithText(TextField, '密码'), 'synthetic');
    await tester.pump();
    await _tapText(tester, '登录');
    expect(accounts.schoolIds, [memory.state.custom.single.id]);
    expect(find.text('合成登录失败'), findsOneWidget);
  });

  testWidgets('选择学校页：按名字与地址搜索；删掉没人用的，还有账号在用的不删并说明', (tester) async {
    final memory = _Memory(EduSchoolMemoryState(custom: [_otherSchool, _usedSchool]));
    final schools = await _schools(memory, used: {_usedSchool.id: 2});
    await _pumpLogin(tester, schools);
    await _tapText(tester, '山东现代学院');

    await tester.enterText(find.byType(TextField).first, 'normal.example');
    await tester.pumpAndSettle();
    expect(find.text('示例师范学院'), findsOneWidget);
    expect(find.text('示例理工学院'), findsNothing);
    await tester.enterText(find.byType(TextField).first, '没有这所');
    await tester.pumpAndSettle();
    expect(find.text('没有找到「没有这所」'), findsOneWidget);
    expect(find.text('添加学校'), findsOneWidget, reason: '搜不到时照样能添加');
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();

    Future<void> remove(String name) async {
      final row = find.ancestor(of: find.text(name), matching: find.byType(ListTile));
      await tester.tap(find.descendant(of: row, matching: find.byTooltip('更多')));
      await tester.pumpAndSettle();
      await _tapText(tester, '删除');
      expect(find.text('删除「$name」？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.pumpAndSettle();
    }

    await remove('示例师范学院');
    expect(find.text('有2个账号在用，不能删除'), findsOneWidget);
    expect(memory.state.custom.map((school) => school.id), contains(_usedSchool.id));
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();

    await remove('示例理工学院');
    expect(memory.state.custom.map((school) => school.id), [_usedSchool.id]);
    expect(find.text('示例理工学院'), findsNothing);
    expect(find.text('已删除'), findsOneWidget);
    expect(find.text('山东现代学院'), findsOneWidget, reason: '内置学校没有删除');
  });

  // [人工决策-2026-12-02 21:49:40] 见 login_page.dart 的 _setSchool（P2 审查 R1）。
  testWidgets('换成另一所学校：清空密码、取消记住账号，保留学号；再选同一所不清；所选学校被删换回默认时同样清', (tester) async {
    final memory = _Memory(EduSchoolMemoryState(custom: [_otherSchool], lastSelectedSchoolId: _otherSchool.id));
    final schools = await _schools(memory);
    await _pumpLogin(tester, schools);
    expect(find.text('示例理工学院'), findsOneWidget);
    bool remembered() => tester.widget<Checkbox>(find.byKey(const ValueKey('remember-account'))).value == true;
    String field(String label) => tester.widget<TextField>(find.widgetWithText(TextField, label)).controller!.text;

    Future<void> fill() async {
      await tester.enterText(find.widgetWithText(TextField, '学号'), '20260001');
      await tester.enterText(find.widgetWithText(TextField, '密码'), 'synthetic');
      await tester.tap(find.byKey(const ValueKey('remember-account')));
      await tester.pumpAndSettle();
      expect(find.text('同意并开启'), findsNothing);
      expect(remembered(), isTrue);
    }

    await fill();
    await _tapText(tester, '示例理工学院');
    await _tapText(tester, '示例理工学院');
    expect(field('密码'), 'synthetic', reason: '再选同一所不清');
    expect(remembered(), isTrue);

    await _tapText(tester, '示例理工学院');
    await _tapText(tester, '山东现代学院');
    expect(find.text('山东现代学院'), findsOneWidget);
    expect(field('密码'), isEmpty);
    expect(remembered(), isFalse, reason: '换了去向，记住账号要按新学校重新确认');
    expect(field('学号'), '20260001');
    expect(find.byTooltip('修改教务地址'), findsNothing);

    await _tapText(tester, '山东现代学院');
    await _tapText(tester, '示例理工学院');
    await fill();
    await tester.runAsync(() => schools.removeCustom(_otherSchool.id));
    await tester.pumpAndSettle();
    expect(find.text('山东现代学院'), findsOneWidget, reason: '所选学校被删，换回默认学校');
    expect(field('密码'), isEmpty);
    expect(remembered(), isFalse);
  });

  testWidgets('已有账号的自填学校可改址，错误可原地纠正，保存后清密码并按新地址登录', (tester) async {
    final memory = _Memory(EduSchoolMemoryState(custom: [_usedSchool], lastSelectedSchoolId: _usedSchool.id));
    final schools = await _schools(memory, used: {_usedSchool.id: 1});
    final accounts = await _pumpLogin(tester, schools);
    final remember = find.byKey(const ValueKey('remember-account'));
    final password = find.widgetWithText(TextField, '密码');
    await tester.enterText(find.widgetWithText(TextField, '学号'), '20260001');
    await tester.enterText(password, 'synthetic');
    await tester.tap(remember);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('修改教务地址'));
    await tester.pumpAndSettle();
    final address = find.widgetWithText(TextField, '教务地址');
    expect(tester.widget<TextField>(address).controller!.text, _usedSchool.origin);
    await tester.enterText(address, 'invalid');
    await _tapText(tester, '保存');
    expect(find.text('请输入有效的 http 或 https 教务地址'), findsOneWidget);
    expect(memory.state.custom.single.id, _usedSchool.id);

    const next = 'https://new.example.edu:8443';
    await tester.enterText(address, next);
    await _tapText(tester, '保存');
    expect(memory.state.custom.single.origin, next);
    expect(memory.state.lastSelectedSchoolId, memory.state.custom.single.id);
    expect(tester.widget<TextField>(password).controller!.text, isEmpty);
    expect(tester.widget<Checkbox>(remember).value, isFalse);
    expect(accounts.schoolIds, isEmpty);
    await tester.enterText(password, 'synthetic-new');
    await _tapText(tester, '登录');
    expect(accounts.schoolIds, [customSchoolId('builtin.kingo', next)]);
  });

  testWidgets('删除学校时那一行原地转圈、点不了，删完收起', (tester) async {
    final memory = _Memory(EduSchoolMemoryState(custom: [_otherSchool]));
    final schools = await _schools(memory);
    await _pumpLogin(tester, schools);
    await _tapText(tester, '山东现代学院');
    final saving = memory.saving = Completer<void>();
    final row = find.ancestor(of: find.text('示例理工学院'), matching: find.byType(ListTile));
    await tester.tap(find.descendant(of: row, matching: find.byTooltip('更多')));
    await tester.pumpAndSettle();
    await _tapText(tester, '删除');
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.descendant(of: row, matching: find.byType(CampusLoader)), findsOneWidget);
    expect(find.descendant(of: row, matching: find.byTooltip('更多')), findsNothing, reason: '删除中不能再打开菜单');
    expect(tester.widget<ListTile>(row).onTap, isNull, reason: '删除中这一行点不了');
    saving.complete();
    await tester.pumpAndSettle();
    expect(find.text('示例理工学院'), findsNothing);
    expect(find.text('已删除'), findsOneWidget);
    expect(find.byType(CampusLoader), findsNothing);
  });

  // 12-02 模拟器（Pixel 7、411dp）上地址的错误提示被截成「…教务地…」：错误提示要能折行写全。
  testWidgets('添加学校页的错误提示在手机宽度下写全，不截断', (tester) async {
    tester.view.devicePixelRatio = 2.625;
    tester.view.physicalSize = const Size(1080, 2400);
    addTearDown(tester.view.reset);
    await loadCampusFonts(tester);
    final schools = await _schools(_Memory());
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: SchoolAddPage(schools: schools)));
    await tester.enterText(find.widgetWithText(TextField, '学校名称'), '示例理工学院');
    await tester.tap(find.text('添加').last);
    await tester.pumpAndSettle();
    final error = tester.renderObject<RenderParagraph>(find.text('请输入有效的 http 或 https 教务地址'));
    expect(error.didExceedMaxLines, isFalse);
  });

  testWidgets('教务账号页的账号卡写学校名', (tester) async {
    final accounts = _LoginAccounts(FixtureCampusGateway(readText: (name) async => pageFixtures()[name]!), school: _otherSchool);
    final session = AppSession(accounts);
    await session.restore();
    addTearDown(session.dispose);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: AccountPage(session: session, name: '同学甲')));
    await tester.pumpAndSettle();
    expect(find.text('示例理工学院'), findsOneWidget);
  });
}
