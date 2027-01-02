import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pointycastle/export.dart' as castle;

import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/leave/leave_client.dart';
import 'package:superxd/toolbox/leave/leave_models.dart';
import 'package:superxd/toolbox/leave/leave_page.dart';
import 'package:superxd/toolbox/leave/leave_service.dart';
import 'package:superxd/toolbox/leave/leave_simulation_page.dart';
import 'package:superxd/toolbox/leave/leave_store.dart';
import 'package:superxd/toolbox/leave/leave_vault.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'toolbox_test_support.dart';

String _encryptInfoForWidgetTest(Map<String, Object?> payload) {
  final key = Uint8List.fromList(base64.decode('anZHRFg2ekNaVmliZmExTA=='));
  final cipher = castle.PaddedBlockCipherImpl(
    castle.PKCS7Padding(),
    castle.ECBBlockCipher(castle.AESEngine()),
  )..init(
    true,
    castle.PaddedBlockCipherParameters<castle.CipherParameters, castle.CipherParameters?>(
      castle.KeyParameter(key),
      null,
    ),
  );
  return base64.encode(cipher.process(Uint8List.fromList(utf8.encode(jsonEncode(payload)))));
}

void main() {
  late ToolboxFixture fixture;

  setUp(() async {
    fixture = ToolboxFixture();
    await fixture.initialize();
  });

  tearDown(() async {
    await fixture.dispose();
  });

  ToolboxRuntime runtimeWith(LeaveService service) => ToolboxRuntime.testing(
    catalog: toolboxCatalog,
    store: fixture.store,
    downloads: fixture.manager,
    services: {LeaveService.serviceId: service},
  );

  testWidgets('模拟请假卡片置顶常驻，未登录点一键填充进入弹出登录引导', (tester) async {
    final service = LeaveService(
      vault: MemoryLeaveVault(),
      store: MemoryLeaveStore(),
    );
    addTearDown(service.close);

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: LeavePage(runtime: runtimeWith(service)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('模拟请假页面'), findsOneWidget);
    expect(find.text('打开模拟页'), findsOneWidget);
    expect(find.text('一键填充进入'), findsOneWidget);
    expect(find.text('请假'), findsOneWidget);
    expect(find.text('销假'), findsOneWidget);

    await tester.tap(find.text('一键填充进入'));
    await tester.pumpAndSettle();

    expect(find.text('此操作需登录'), findsOneWidget);
    expect(find.text('学习通签到登录'), findsOneWidget);
    expect(find.text('前往登录'), findsOneWidget);

    await tester.tap(find.text('前往登录'));
    await tester.pumpAndSettle();
    expect(find.text('此操作需登录'), findsNothing);
    expect(find.text('请在下方登录超星学习通账号'), findsOneWidget);
  });

  testWidgets('检测到学习通会话后展示账号提示，并可切换请假与销假及粘贴校验 Cookie', (tester) async {
    final mock = MockClient((request) async {
      if (request.url.path == '/data/common/cookie/userinfo') {
        final enc = _encryptInfoForWidgetTest({
          'oaCookieUserInfo': {'oaUidEnc': 'enc-uid', 'oaUid': 10001, 'oaName': '测试同学'},
        });
        return http.Response(
          jsonEncode({'success': true, 'data': enc}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/front/open/share/apps/forms/fore/events/requesturl') {
        return http.Response(
          jsonEncode({
            'success': true,
            'data': [
              {'cid': 2, 'val': '20250001'},
              {'cid': 4, 'val': '计算机学院'},
              {'cid': 6, 'val': '软件2501'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('ok', 200);
    });
    final vault = MemoryLeaveVault();
    final store = MemoryLeaveStore();
    final service = LeaveService(
      vault: vault,
      store: store,
      client: LeaveClient(client: mock),
    );
    addTearDown(service.close);

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: LeavePage(
          runtime: runtimeWith(service),
          readChaoxingSession: () async => (
            cookies: 'UID=10001',
            uid: '10001',
            name: '测试同学',
            phoneNumber: '13800000000',
            encryptedPassword: '',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('已检测到学习通账号（测试同学）'), findsOneWidget);

    await tester.tap(find.text('粘贴 Cookie'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'UID=10001; _uid=10001');
    await tester.tap(find.text('保存并校验 Cookie'));
    await tester.pumpAndSettle();

    expect(await vault.readCookies(), 'UID=10001; _uid=10001');
    expect(find.textContaining('测试同学（UID 10001）'), findsOneWidget);

    await tester.tap(find.text('销假'));
    await tester.pumpAndSettle();
    expect(find.text('销假参数'), findsOneWidget);
  });

  testWidgets('showLeaveLoginRequiredDialog 支持普通玻璃与 WebView 实底模式', (tester) async {
    LeaveSimulationLoginTarget? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                picked = await showLeaveLoginRequiredDialog(context, overWebView: true);
              },
              child: const Text('打开弹窗'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开弹窗'));
    await tester.pumpAndSettle();
    expect(find.text('此操作需登录'), findsOneWidget);
    await tester.tap(find.text('学习通签到登录'));
    await tester.pumpAndSettle();
    expect(picked, LeaveSimulationLoginTarget.chaoxing);
  });
}
