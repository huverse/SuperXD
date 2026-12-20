import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/app_session.dart';
import 'package:superxd/page/login_page.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

void main() {
  testWidgets('登录页学校选择器的按压反馈贴合描边，输入框不遮挡高亮', (tester) async {
    final schools = await fixtureSchools();
    addTearDown(schools.dispose);
    final accounts = FixtureAccounts(FixtureCampusGateway(readText: (name) async => pageFixtures()[name]!), signedIn: false);
    final session = AppSession(accounts);
    addTearDown(session.dispose);
    await session.restore();
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: LoginPage(gateway: accounts, session: session, schools: schools),
    ));
    await tester.pumpAndSettle();

    final field = find.widgetWithText(InputDecorator, '学校');
    final decoration = tester.widget<InputDecorator>(field).decoration;
    final radius = BorderRadius.circular(CampusGap.medium);
    expect(decoration.filled, isFalse);
    final ink = Material.of(tester.element(field)) as RenderBox;
    expect(ink.size, tester.getSize(field));
    final highlight = paints..rrect(rrect: radius.toRRect(Offset.zero & ink.size));
    expect(ink, isNot(highlight));

    final gesture = await tester.startGesture(tester.getCenter(field));
    await tester.pumpAndSettle();
    expect(ink, highlight);
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(ink, isNot(highlight));
  });
}
