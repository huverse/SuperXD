import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:superxd/page/about_page.dart';
import 'package:superxd/page/legal_page.dart';
import 'package:superxd/page/third_party_page.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/third_party_licenses.dart';

import 'form_layout_support.dart';
import 'text_fit_support.dart';

void main() {
  final info = PackageInfo(appName: 'SuperXD Alpha', packageName: 'com.superxd.superxd.alpha', version: '1.0.0-alpha.2', buildNumber: '3');

  Future<List<Uri>> pumpAbout(WidgetTester tester, {bool opens = true}) async {
    final opened = <Uri>[];
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (context, state) => AboutPage(packageInfo: Future.value(info), openUrl: (url) async { opened.add(url); return opens; })),
      GoRoute(path: '/legal/:kind', builder: (context, state) => LegalPage(privacy: state.pathParameters['kind'] == 'privacy')),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: router));
    await tester.pumpAndSettle();
    return opened;
  }

  testWidgets('关于页显示版本，协议与政策可进可回，源代码与反馈交给浏览器', (tester) async {
    final opened = await pumpAbout(tester);
    expect(find.text('SuperXD Alpha'), findsOneWidget);
    expect(find.text('版本 1.0.0-alpha.2（3）'), findsOneWidget);
    // 名称上方有应用图标，署名可能在第一屏下面。
    expect(find.bySemanticsLabel('应用图标'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Powered&Design By Galaxyous'), 100);
    expect(find.text('Powered&Design By Galaxyous'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('用户协议'), -100);
    for (final (label, title) in [('用户协议', '协议说明'), ('隐私政策', '摘要')]) {
      await tester.tap(find.text(label)); await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      await tester.tap(find.byTooltip('返回')); await tester.pumpAndSettle();
      expect(find.byType(AboutPage), findsOneWidget);
    }
    await tester.tap(find.text('源代码')); await tester.pumpAndSettle();
    await tester.tap(find.text('反馈问题')); await tester.pumpAndSettle();
    expect(opened, [Uri.parse('https://github.com/huverse/SuperXD'), Uri.parse('https://github.com/huverse/SuperXD/issues')]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏放大字号时各套明暗配色保留品牌图标和随主题变色的应用名', (tester) async {
    await loadCampusFonts(tester);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 760);
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final spring = PackageInfo(appName: 'SuperXD Spring', packageName: info.packageName, version: '2.0.0-spring.1', buildNumber: '20001');
    final about = AboutPage(packageInfo: SynchronousFuture(spring));
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      await tester.pumpWidget(MaterialApp(theme: campusTheme(palette: palette), home: about));
      await tester.pumpAndSettle();
      final name = find.text(spring.appName);
      final icon = find.bySemanticsLabel('应用图标');
      expect(tester.widget<Text>(name).style?.color, palette.onSurface);
      expect(tester.getBottomLeft(icon).dy, lessThan(tester.getTopLeft(name).dy));
      expect(scanTexts(tester).where((issue) => issue.text == spring.appName || issue.text.startsWith('版本 ')), isEmpty);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('没有浏览器时原地提示链接，不静默失败', (tester) async {
    await pumpAbout(tester, opens: false);
    await tester.tap(find.text('源代码')); await tester.pumpAndSettle();
    expect(find.textContaining('没有可打开链接的浏览器'), findsOneWidget);
    expect(find.textContaining(sourceRepositoryUrl), findsOneWidget);
  });

  testWidgets('开源许可页列出本项目 GPL、第三方组件，并可进入全部依赖许可', (tester) async {
    // 漫画许可使声明超过 50 KiB，Flutter 在 isolate 解码，假时钟无法等待它返回。
    await tester.runAsync(warmThirdPartyNotices);
    await pumpAbout(tester);
    await tester.tap(find.text('开源许可')); await tester.pumpAndSettle();
    expect(find.byType(ThirdPartyPage), findsOneWidget);
    expect(find.textContaining('GNU General Public License v3.0'), findsOneWidget);
    expect(find.textContaining('math-curve-loaders'), findsOneWidget);
    // 不点进去：依赖许可页在假时钟里读 LicenseRegistry 不会结束，会拖住后面的用例；该页由 campus_glass_test 注入许可流单独测。
    expect(find.text('全部依赖许可'), findsOneWidget);
    final visibleBlocks = tester.widgetList<Text>(find.descendant(
      of: find.byType(ThirdPartyPage), matching: find.byType(Text),
    )).map((text) => text.data?.length ?? text.textSpan!.toPlainText().length);
    expect(visibleBlocks.fold(0, (sum, size) => sum + size), lessThan(1600),
        reason: '首屏不排版整节第三方声明');
    await tester.scrollUntilVisible(find.textContaining('Maple Mono NF CN'), 300,
        scrollable: find.descendant(of: find.byType(ThirdPartyPage), matching: find.byType(Scrollable)).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Maple Mono NF CN'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('鸿蒙开源许可进场时按短片段绘制，保留完整可选的声明段落', (tester) async {
    debugCampusOhosOverride = true;
    addTearDown(() => debugCampusOhosOverride = null);
    await tester.runAsync(warmThirdPartyNotices);
    await pumpAbout(tester);
    await tester.tap(find.text('开源许可'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    // 独立读取原文，对照分片后的可选文本。
    final source = File('assets/third_party_notices.txt').readAsStringSync();
    final intro = find.textContaining('本文件说明');
    final text = tester.widget<Text>(intro);
    final runs = (text.textSpan! as TextSpan).children!;
    expect(runs.length, greaterThan(1));
    expect(runs.first.toPlainText().characters.length, 8);
    expect(text.textSpan!.toPlainText(), source.split('一、本项目').first.trimRight());
    await tester.pumpAndSettle();
    expect(find.ancestor(of: intro, matching: find.byType(SelectionArea)), findsOneWidget);
    expect(tester.widget<Text>(intro).textSpan!.toPlainText(), text.textSpan!.toPlainText());
    await tester.scrollUntilVisible(find.textContaining('Maple Mono NF CN'), 320,
        scrollable: find.descendant(of: find.byType(ThirdPartyPage), matching: find.byType(Scrollable)).first);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.textContaining('Maple Mono NF CN')).data, isNotNull);
  });

  testWidgets('许可登记包含本项目 GPL 全文、字体与漫画原生组件', (tester) async {
    // 独立验证 LicenseRegistry 读取完整资源。
    rootBundle.clear();
    registerCampusLicenses();
    // 大于 50KB 的资源经 compute 读取，要在真实异步区里等。
    final entries = (await tester.runAsync(() => LicenseRegistry.licenses.toList()))!;
    String textOf(String package) => entries.where((entry) => entry.packages.contains(package)).expand((entry) => entry.paragraphs).map((paragraph) => paragraph.text).join('\n');
    expect(textOf('SuperXD'), contains('GNU GENERAL PUBLIC LICENSE'));
    expect(textOf('Maple Mono NF CN'), contains('SIL Open Font License'));
    expect(textOf('Noto Serif SC'), contains('SIL OPEN FONT LICENSE'));
    final notices = textOf('SuperXD 第三方组件与改编来源');
    expect(notices, contains('SuperXD 原创品牌形象'));
    expect(notices, contains('liquid_glass_widgets 1.25.2'));
    expect(notices, allOf(contains('@yidun/captcha'), contains('Microsoft Corporation')));
    final manifest = jsonDecode(File('packages/superxd_manga_native/SOURCES_UPSTREAM.json').readAsStringSync()) as Map<String, dynamic>;
    final sources = (manifest['sources'] as List<dynamic>).cast<Map<String, dynamic>>();
    expect(notices, contains('superxd_manga_native'));
    for (final source in sources) {
      expect(notices, contains("${source['name']} ${source['version']}"));
    }
    expect(notices, contains('This software is based in part on the work of the Independent JPEG Group.'));
  });
}
