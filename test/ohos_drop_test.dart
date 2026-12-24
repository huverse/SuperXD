import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/device/ohos_drop.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/local/legal_notice_memory.dart';
import 'package:superxd/page/legal_page.dart';
import 'package:superxd/page/today_page.dart';
import 'package:superxd/domain/campus_platform.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

class _SwitchingAccounts extends FixtureAccounts {
  _SwitchingAccounts(super.inner) : super(signedIn: true);

  @override
  int generation = 1;
}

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

  testWidgets('小艺直接查询下一节课，首次同意、有效期、前台和账号代次仍生效', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const requests = MethodChannel('superxd/ohos_requests');
    const drops = MethodChannel('superxd/ohos_drop');
    final messenger = tester.binding.defaultBinaryMessenger;
    debugCampusOsOverride = CampusOs.ohos;
    for (final channel in [requests, drops]) {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
    }
    addTearDown(() {
      debugCampusOsOverride = null;
      for (final channel in [requests, drops]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    final fixtures = pageFixtures();
    VoidCallback? onRead;
    final accounts = _SwitchingAccounts(FixtureCampusGateway(readText: (name) async {
      onRead?.call();
      return fixtures[name]!;
    }));
    final today = campusNow();
    await accounts.inner.setTermStart(pageTerm, formatCampusDate(today.subtract(Duration(days: today.weekday - 1))));
    final session = AppSession(accounts);
    await session.restore();
    final legal = LegalNoticeMemory.memory();
    await tester.pumpWidget(SuperXdApp(session: session, backgroundPhase: .18, services: AppServices(legal: legal)));
    await tester.pumpAndSettle();
    Future<Object?> query({int ttl = 30000}) async {
      final call = MethodCall('receive', {'value': 'course', 'expires': DateTime.now().millisecondsSinceEpoch + ttl});
      final result = Completer<Object?>();
      unawaited(messenger.handlePlatformMessage(requests.name, requests.codec.encodeMethodCall(call), (data) {
        result.complete(requests.codec.decodeEnvelope(data!));
      }));
      await tester.pumpAndSettle();
      expect(find.text('允许小艺查询下一节课？'), findsNothing);
      expect(result.isCompleted, isTrue);
      return result.future;
    }

    expect(await query(), isNull);
    await legal.markAgreed(legalRevision - 1);
    expect(await query(ttl: -1), isNull);
    expect(await query(ttl: 60000), isNull);
    for (var i = 0; i < 2; i++) {
      final answer = await query();
      expect(answer, matches(RegExp(r'^.+，\d+月\d+日 \d\d:\d\d，.+$')));
      expect(answer, isNot(contains(pageStudent.loginId)));
      expect(answer, isNot(contains('合成教师')));
    }
    onRead = () {
      onRead = null;
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    };
    expect(await query(), isNull);
    expect(onRead, isNull);
    onRead = () {
      onRead = null;
      accounts.generation++;
    };
    expect(await query(), isNull);
    expect(accounts.generation, 2);
    await tester.pumpWidget(const SizedBox());
    session.dispose();
    legal.dispose();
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
