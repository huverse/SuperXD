import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/device/ohos_drop.dart';
import 'package:superxd/local/legal_notice_memory.dart';
import 'package:superxd/page/legal_page.dart';
import 'package:superxd/page/today_page.dart';
import 'package:superxd/domain/campus_platform.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('拖入链接只识别单个公开作品地址，拒绝伪域名、凭据和本地地址', () {
    OhosDropTarget classify(String text) => classifyOhosDrop(OhosDropPayload(kind: OhosDropKind.text, text: text));
    expect(classify('分享 https://v.douyin.com/demo/ 打开'), OhosDropTarget.shortVideo);
    expect(classify('https://b23.tv/demo'), OhosDropTarget.shortVideo);
    for (final value in ['普通文本', 'https://douyin.com.example.org/demo', 'https://127.0.0.1/a',
      'https://user@douyin.com/demo', 'file:///demo', 'https://douyin.com/a https://b23.tv/b']) {
      expect(classify(value), OhosDropTarget.text);
    }
  });

  test('文档与图片按扩展名或图片类型归类，不读文件', () {
    for (final ext in ['txt', 'MD', 'docx', 'pdf', 'rtf']) {
      expect(classifyOhosDrop(OhosDropPayload(kind: OhosDropKind.file, path: '/cache/ohos_drop/item.$ext')), OhosDropTarget.document);
    }
    expect(classifyOhosDrop(const OhosDropPayload(kind: OhosDropKind.file, mimeType: 'image/png')), OhosDropTarget.image);
    expect(classifyOhosDrop(const OhosDropPayload(kind: OhosDropKind.file, path: 'demo.pdf.bin')), OhosDropTarget.file);
    expect(OhosDropPayload.decode({'kind': 'file', 'path': 'file://docs/item.pdf'}), isNull);
    expect(OhosDropPayload.decode({'kind': 'text', 'text': 'x' * 4097}), isNull);
    expect(OhosDropPayload.decode({'kind': 'text', 'text': 'a\u0000b'}), isNull);
  });

  test('非鸿蒙不访问通道，鸿蒙仅接收合法的暂存和实时消息', () async {
    const channel = MethodChannel('superxd/ohos_drop');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'takePending');
      calls++;
      return {'kind': 'link', 'text': 'https://b23.tv/demo'};
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugCampusOsOverride = null;
    });
    final bridge = OhosDropBridge();
    debugCampusOsOverride = CampusOs.android;
    expect(await bridge.takePending(), isNull);
    expect(await bridge.drops.isEmpty, isTrue);
    expect(calls, 0);
    debugCampusOsOverride = CampusOs.ohos;
    final received = <OhosDropPayload>[];
    final sub = bridge.drops.listen(received.add);
    addTearDown(sub.cancel);
    expect((await bridge.takePending())?.kind, OhosDropKind.link);
    expect(calls, 1);
    for (final kind in ['invalid', 'file']) {
      await messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(MethodCall('onDrop', {
        'kind': kind, 'path': '/cache/ohos_drop/drop-1.pdf', 'mimeType': 'application/pdf',
      })), null);
    }
    expect(received.single.mimeType, 'application/pdf');
    expect(received.single.path, '/cache/ohos_drop/drop-1.pdf');
  });

  testWidgets('同意前丢弃冷启动拖入，同意后只提示，主动复制才写入剪贴板', (tester) async {
    const channel = MethodChannel('superxd/ohos_drop');
    const requests = MethodChannel('superxd/ohos_requests');
    const link = {'kind': 'link', 'text': 'https://v.douyin.com/demo/'};
    final messenger = tester.binding.defaultBinaryMessenger;
    final copied = <Object?>[];
    debugCampusOsOverride = CampusOs.ohos;
    messenger.setMockMethodCallHandler(channel, (_) async => link);
    messenger.setMockMethodCallHandler(requests, (_) async => null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add(call.arguments);
      return null;
    });
    addTearDown(() {
      debugCampusOsOverride = null;
      for (final testChannel in [channel, requests, SystemChannels.platform]) {
        messenger.setMockMethodCallHandler(testChannel, null);
      }
    });
    final fixtures = pageFixtures();
    final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true));
    await session.restore();
    final legal = LegalNoticeMemory.memory();
    await tester.pumpWidget(SuperXdApp(session: session, backgroundPhase: .18, services: AppServices(legal: legal)));
    await tester.pumpAndSettle();
    expect(find.textContaining('已接收链接'), findsNothing);
    await legal.markAgreed(legalRevision);
    await messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(const MethodCall('onDrop', link)), null);
    await tester.pumpAndSettle();
    expect(find.textContaining('已接收链接'), findsOneWidget);
    expect(find.byType(TodayPage), findsOneWidget);
    expect(copied, isEmpty);
    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(copied.single, {'text': link['text']});
    await tester.pumpWidget(const SizedBox());
    session.dispose();
    legal.dispose();
  });
}
