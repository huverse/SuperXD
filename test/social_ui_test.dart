import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pretty_qr_code/pretty_qr_code.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/local/legal_notice_memory.dart';
import 'package:superxd/page/conversation_page.dart';
import 'package:superxd/page/share_card_view.dart';
import 'package:superxd/page/friend_add_page.dart';
import 'package:superxd/page/friend_schedule_page.dart';
import 'package:superxd/page/legal_page.dart';
import 'package:superxd/page/message_page.dart';
import 'package:superxd/page/share_target_sheet.dart';
import 'package:superxd/page/shell_page.dart';
import 'package:superxd/page/social_dialogs.dart';
import 'package:superxd/social/identity_vault.dart';
import 'package:superxd/social/invite_code.dart';
import 'package:superxd/relay/app_account_vault.dart';
import 'package:superxd/social/social_service.dart';
import 'package:superxd/social/social_spaces.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/native_glass.dart';

import 'fake_relay.dart';
import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';
import 'text_fit_support.dart';
import 'share_card_test.dart' show sampleSchedule;

late Directory temporary;
var _databases = 0;

// 一台登录了应用账号的手机上的私信（每台单独的数据库目录）。
Future<SocialService> device(FakeRelay relay, [String? nickname]) async {
  final directory = Directory(path.join(temporary.path, 'ui_${_databases++}'))..createSync();
  final keys = MemoryAppAccountVault();
  final service = SocialService(spaces: SocialSpaces(vault: MemoryIdentityVault(), directory: directory.path), accountKeys: keys, transport: relay.transport(), serverKeys: FakeRelay.serverKeys);
  await service.switchAccount(await relay.signIn(keys));
  if (nickname != null) await service.enable(nickname);
  return service;
}

Future<(SocialService, SocialService)> friends(FakeRelay relay) async {
  final alice = await device(relay, '小红'), bob = await device(relay, '小明');
  await bob.redeem(InviteCode.decode((await alice.createInvite()).encode())!);
  await alice.refresh();
  return (alice, bob);
}

Widget app(Widget home, {DisplaySettings? display}) {
  final settings = display ?? DisplaySettings.memory();
  return ListenableBuilder(listenable: settings, builder: (context, _) => MaterialApp(
    theme: campusTheme(palette: CampusPalette.byId(settings.paletteId), fontFamily: settings.fontFamily),
    builder: (context, child) => DisplayScope(settings: settings, child: child!),
    home: home,
  ));
}

// 页面里的加载动画循环播放，不能 pumpAndSettle；按固定步长推进，让数据库与加密的异步完成。
Future<void> advance(WidgetTester tester, [int frames = 12]) async {
  for (var index = 0; index < frames; index++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

// 等真实异步（生成密钥、写库）完成再断言：固定帧数在 CI 慢磁盘上不够，上限只在失败时才会用满。
Future<void> advanceUntil(WidgetTester tester, bool Function() done) async {
  for (var tick = 0; tick < 1000 && !done(); tick++) {
    await advance(tester, 1);
  }
  expect(done(), isTrue);
  await advance(tester);
}

// 只实现好友课表页用到的读取方法。
class _MyScheduleGateway implements CampusGateway {
  _MyScheduleGateway(this.courses, {this.termStartDate});
  final List<CourseRecord> courses;
  final String? termStartDate;
  static const term = TermRef(xn: '2026', xq: '0', label: '2026-2027学年第一学期');
  GatewayResult<T> _ok<T>(T data) => GatewayResult(ok: true, source: 'test', fetchedAt: '', data: data);
  @override
  Future<GatewayResult<List<TermRef>>> listTerms() async => _ok([term]);
  @override
  Future<GatewayResult<ScheduleView>> readSchedule(ScheduleScope scope) async =>
      _ok(ScheduleView(term: term, student: const SessionView(loginId: 'me', name: '我', className: ''), courses: courses, termStartDate: termStartDate, revisionId: 'r1'));
  @override
  Future<GatewayResult<BellsView>> readBells(TermRef term) async => _ok(BellsView(empty: true, message: '', term: term, periods: const []));
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(invocation.memberName.toString());
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() => temporary = Directory.systemTemp.createTempSync('social_ui'));
  tearDown(() => temporary.deleteSync(recursive: true));

  testWidgets('未开启时填昵称开启：昵称不合规原地提示，开启后显示添加好友', (tester) async {
    final relay = FakeRelay();
    final social = (await tester.runAsync(() => device(relay)))!;
    await tester.pumpWidget(app(Scaffold(body: MessagePage(social: social))));
    await advance(tester);
    expect(find.text('开启私信'), findsOneWidget);
    expect(find.text('隐私政策'), findsOneWidget);
    await tester.tap(find.text('同意并开启'));
    await advance(tester, 3);
    expect(find.textContaining('昵称为 1–20 个字'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '小红');
    await tester.tap(find.text('同意并开启'));
    await advanceUntil(tester, () => social.status == SocialStatus.ready && find.text('添加好友').evaluate().isNotEmpty);
    expect(find.text('添加好友'), findsOneWidget);
    expect(find.textContaining('还没有好友'), findsOneWidget);
  });

  // 人工决策见 social/social_service.dart 文件头（11-14）：私信跟着应用账号。
  testWidgets('仅本机：一张卡写明不经服务器收发，点「改为联网」交给应用账号页，不联网', (tester) async {
    final relay = FakeRelay();
    final directory = Directory(path.join(temporary.path, 'offline'))..createSync();
    final social = SocialService(spaces: SocialSpaces(vault: MemoryIdentityVault(), directory: directory.path), accountKeys: MemoryAppAccountVault(), transport: relay.transport(), serverKeys: FakeRelay.serverKeys);
    await tester.runAsync(() async {
      await social.setOffline(true);
      await social.switchAccount(null);
    });
    var opened = 0;
    await tester.pumpWidget(app(Scaffold(body: MessagePage(social: social, openAccount: (_) => opened++))));
    await advance(tester);
    expect(find.text('仅本机时不经服务器收发私信'), findsOneWidget);
    await tester.tap(find.text('改为联网'));
    expect(opened, 1);
    expect(relay.calls, isEmpty);
  });

  testWidgets('没登录应用账号：一张卡写明要先登录，点「去登录」交给账号页', (tester) async {
    final relay = FakeRelay();
    final directory = Directory(path.join(temporary.path, 'signed_out'))..createSync();
    final social = SocialService(spaces: SocialSpaces(vault: MemoryIdentityVault(), directory: directory.path), accountKeys: MemoryAppAccountVault(), transport: relay.transport(), serverKeys: FakeRelay.serverKeys);
    await tester.runAsync(() => social.switchAccount(null));
    var opened = 0;
    await tester.pumpWidget(app(Scaffold(body: MessagePage(social: social, openAccount: (_) => opened++))));
    await advance(tester);
    expect(find.text('登录应用账号后使用私信'), findsOneWidget);
    await tester.tap(find.text('去登录'));
    expect(opened, 1);
    expect(relay.calls, isEmpty);
  });

  testWidgets('私信在另一台手机上：点「在这台手机上使用」先确认写明后果，确认后接管、好友名单从服务器来；会话里写「对方换了设备」', (tester) async {
    final relay = FakeRelay();
    final (alice, bob) = (await tester.runAsync(() => friends(relay)))!;
    final accountId = relay.accountSocial.entries.firstWhere((entry) => entry.value == alice.deviceId).key;
    final keys = MemoryAppAccountVault();
    final moved = SocialService(spaces: SocialSpaces(vault: MemoryIdentityVault(), directory: (Directory(path.join(temporary.path, 'new_phone'))..createSync()).path), accountKeys: keys, transport: relay.transport(), serverKeys: FakeRelay.serverKeys);
    await tester.runAsync(() async {
      await moved.switchAccount(await relay.signIn(keys, accountId: accountId));
      await expectLater(moved.enable('小红'), throwsA(isA<SocialException>()));
    });
    await tester.pumpWidget(app(Scaffold(body: MessagePage(social: moved))));
    await advance(tester);
    expect(find.text('私信在另一台手机上'), findsOneWidget);
    await tester.tap(find.text('在这台手机上使用'));
    await advance(tester);
    expect(find.text('在这台手机上使用私信？'), findsOneWidget);
    expect(find.textContaining('好友会看到你换了设备'), findsOneWidget);
    await tester.tap(find.text('使用'));
    await advanceUntil(tester, () => moved.status == SocialStatus.ready && find.text('添加好友').evaluate().isNotEmpty);
    expect(moved.friends.single.deviceId, bob.deviceId);

    await tester.runAsync(() => bob.refresh(reconcile: true));
    await tester.pumpWidget(app(ConversationPage(social: bob, friendId: moved.deviceId!)));
    await advance(tester);
    expect(find.text('对方换了设备'), findsOneWidget);
  });

  testWidgets('好友列表：预览、未读角标；进入会话后清零，卡片按类型渲染', (tester) async {
    final relay = FakeRelay();
    final (alice, bob) = (await tester.runAsync(() => friends(relay)))!;
    await tester.runAsync(() async {
      await bob.send(alice.deviceId!, sampleSchedule());
      await bob.send(alice.deviceId!, const VideoShare(sourceUrl: 'https://v.example.com/1', title: '合成作品', author: '作者甲', platform: 'douyin', kind: 'video'));
      await alice.refresh();
    });
    await tester.pumpWidget(app(Scaffold(body: MessagePage(social: alice))));
    await advance(tester);
    expect(find.text('小明'), findsOneWidget);
    expect(find.text('[视频] 合成作品'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    await tester.tap(find.text('小明'));
    // 进入会话后标记已读要写库，CI 曾在固定帧数内没写完（未读仍为 2）。
    await advanceUntil(tester, () => alice.unread == 0);
    expect(find.byType(ConversationPage), findsOneWidget);
    expect(find.text('2026-2027学年第一学期'), findsOneWidget);
    expect(find.text('合成作品'), findsOneWidget);
    expect(find.text('查看与对比'), findsOneWidget);
    expect(find.text('打开'), findsOneWidget);
    expect(find.textContaining('已成为好友'), findsOneWidget);
    expect(alice.unread, 0);
  });

  testWidgets('下拉刷新：应用自己的曲线指示随拉动描出，拉够即刷新收到新卡片，完成后收起；不用 Material 转圈', (tester) async {
    final relay = FakeRelay();
    final (alice, bob) = (await tester.runAsync(() => friends(relay)))!;
    await tester.pumpWidget(app(Scaffold(body: MessagePage(social: alice))));
    await advanceUntil(tester, () => find.text('小明').evaluate().isNotEmpty);
    await tester.runAsync(() => bob.send(alice.deviceId!, const VideoShare(sourceUrl: 'https://v.example.com/2', title: '新作品', author: '作者乙', platform: 'douyin', kind: 'video')));
    expect(find.text('[视频] 新作品'), findsNothing);
    final reveal = find.byWidgetPredicate((widget) => widget is CustomPaint && widget.painter is CurveRevealPainter);
    final rest = tester.getTopLeft(find.text('小明')).dy;
    final gesture = await tester.startGesture(tester.getCenter(find.text('小明')));
    await gesture.moveBy(const Offset(0, 20));
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump();
    // 没拉够：只描出一部分曲线，还没有开始刷新。
    expect(reveal, findsOneWidget);
    final partial = (tester.widget<CustomPaint>(reveal).painter! as CurveRevealPainter).fraction;
    expect(partial, inExclusiveRange(0, 1));
    await gesture.moveBy(const Offset(0, 160));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(find.byType(CampusLoader), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await advanceUntil(tester, () => find.text('[视频] 新作品').evaluate().isNotEmpty);
    await advanceUntil(tester, () => find.byType(CampusLoader).evaluate().isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.getTopLeft(find.text('小明')).dy, closeTo(rest, .5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('旧版本发来的界面配置卡片写已不再支持，没有操作按钮', (tester) async {
    await tester.pumpWidget(app(const Scaffold(body: ShareCardView(card: RetiredShare(type: 'appearance', version: 1), outgoing: false))));
    await tester.pump();
    expect(find.text('这种卡片已不再支持'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
  });

  for (final scale in [1.3, 2.0]) {
    testWidgets('好友列表 360dp ×$scale：时间与名字同一行、未读角标与预览同一行，大字号不溢出', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final relay = FakeRelay();
      final (alice, bob) = (await tester.runAsync(() => friends(relay)))!;
      await tester.runAsync(() async {
        await bob.send(alice.deviceId!, const VideoShare(sourceUrl: 'https://v.example.com/7', title: '合成作品', author: '作者乙', platform: 'douyin', kind: 'video'));
        await alice.refresh();
      });
      await tester.pumpWidget(MediaQuery(data: MediaQueryData.fromView(tester.view).copyWith(textScaler: TextScaler.linear(scale)), child: app(Scaffold(body: MessagePage(social: alice)))));
      await advanceUntil(tester, () => find.text('1').evaluate().isNotEmpty);
      expect(tester.takeException(), isNull);
      final name = tester.getRect(find.text('小明'));
      final time = tester.getRect(find.text(socialShortTime(alice.friends.single.lastActivity)));
      final preview = tester.getRect(find.text('[视频] 合成作品'));
      final badge = tester.getRect(find.text('1'));
      expect(time.left, greaterThan(name.right));
      expect(time.center.dy, closeTo(name.center.dy, name.height / 2));
      expect(badge.center.dy, closeTo(preview.center.dy, preview.height / 2));
      expect(badge.top, greaterThanOrEqualTo(time.bottom));
    });
  }

  testWidgets('会话卡片：对方的贴左、自己的贴右，有没有时间行都一样，不被居中', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final relay = FakeRelay();
    final (alice, bob) = (await tester.runAsync(() => friends(relay)))!;
    // 都在加好友后 5 分钟内：两张卡片上方都没有时间行（以前正是这种卡片被收窄后居中）。
    await tester.runAsync(() async {
      await bob.send(alice.deviceId!, sampleSchedule());
      await alice.send(bob.deviceId!, const VideoShare(sourceUrl: 'https://v.example.com/8', title: '我发的作品', author: '作者丁', platform: 'douyin', kind: 'video'));
      await alice.refresh();
    });
    await tester.pumpWidget(app(ConversationPage(social: alice, friendId: bob.deviceId!)));
    await advanceUntil(tester, () => find.text('我发的作品').evaluate().isNotEmpty && find.text('查看与对比').evaluate().isNotEmpty);
    final received = tester.getRect(find.ancestor(of: find.text('查看与对比'), matching: find.byType(CampusSurface)).first);
    final sent = tester.getRect(find.ancestor(of: find.text('我发的作品'), matching: find.byType(CampusSurface)).first);
    expect(received.left, 16);
    expect(sent.right, 360 - 16);
  });

  testWidgets('会话底栏：没登录教务时没有可发的、不画这一栏；对方删除好友后写明无法发送', (tester) async {
    final relay = FakeRelay();
    final (alice, bob) = (await tester.runAsync(() => friends(relay)))!;
    await tester.pumpWidget(app(ConversationPage(social: bob, friendId: alice.deviceId!)));
    await advance(tester);
    expect(find.text('分享课表'), findsNothing, reason: '没有教务网关时不提供分享课表');
    expect(find.text('分享界面'), findsNothing, reason: '界面配置卡片已删掉');
    await tester.runAsync(() async {
      await alice.removeFriend(bob.deviceId!);
      await bob.refresh(reconcile: true);
    });
    await advance(tester);
    expect(find.text('对方已解除好友，无法发送'), findsOneWidget);
  });

  testWidgets('会话卡片右上有可见的⋯：删除标警示色并确认，取消不删、确认后只删本机', (tester) async {
    final relay = FakeRelay();
    final (alice, bob) = (await tester.runAsync(() => friends(relay)))!;
    await tester.runAsync(() async {
      await bob.send(alice.deviceId!, const VideoShare(sourceUrl: 'https://v.example.com/9', title: '待删作品', author: '作者丙', platform: 'douyin', kind: 'video'));
      await alice.refresh();
    });
    // 按 Android 的触区密度量（桌面测试平台默认紧凑密度，IconButton 只有 40）。
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    // 玻璃菜单的弹簧展开在测试时钟里收不住，关掉动画走静态路径（见验收记忆）。
    await tester.pumpWidget(MediaQuery(data: MediaQueryData.fromView(tester.view).copyWith(disableAnimations: true), child: app(ConversationPage(social: alice, friendId: bob.deviceId!))));
    await advanceUntil(tester, () => find.text('待删作品').evaluate().isNotEmpty);
    final more = find.byTooltip('卡片操作');
    expect(more, findsOneWidget);
    final button = find.ancestor(of: more, matching: find.byType(IconButton));
    expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    // ⋯ 在卡片右上角：与卡片右缘、上缘贴齐，不压到卡片标题行的类型文字。
    final card = find.ancestor(of: find.text('待删作品'), matching: find.byType(CampusSurface));
    expect(tester.getTopRight(button).dx, closeTo(tester.getTopRight(card).dx - 2, 1));
    expect(tester.getTopRight(button).dy, closeTo(tester.getTopRight(card).dy + 2, 1));
    expect(tester.getRect(button).overlaps(tester.getRect(find.text('视频'))), isFalse);

    Future<void> chooseDelete() async {
      await tester.tap(more);
      await advance(tester, 4);
      final item = find.text('删除（仅本机）');
      expect(item, findsOneWidget);
      // 破坏性项用警示色。
      expect(tester.widget<Text>(item).style?.color, CampusPalette.byId('mist').danger);
      await tester.tap(item);
      await advance(tester, 4);
    }

    await chooseDelete();
    expect(find.text('删除这张卡片？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await advance(tester, 4);
    expect(find.text('待删作品'), findsOneWidget);

    await chooseDelete();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await advanceUntil(tester, () => find.text('待删作品').evaluate().isEmpty);
    expect(relay.mailbox, isEmpty, reason: '删除只动本机，不发任何消息');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('分享弹层：多选好友发送，每行原地显示已发送，按钮变为完成', (tester) async {
    final relay = FakeRelay();
    final (alice, bob) = (await tester.runAsync(() => friends(relay)))!;
    await tester.pumpWidget(app(Scaffold(body: Builder(builder: (context) => Center(child: TextButton(onPressed: () => showShareSheet(context, social: bob, card: sampleSchedule()), child: const Text('打开分享')))))));
    await tester.tap(find.text('打开分享'));
    await advance(tester, 6);
    expect(find.text('[课表] 2026-2027学年第一学期'), findsOneWidget);
    await tester.tap(find.text('小红'));
    await advance(tester, 2);
    await tester.tap(find.text('发送给 1 位好友'));
    await advanceUntil(tester, () => find.text('已发送').evaluate().isNotEmpty);
    expect(find.text('已发送'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(relay.mailbox.single.recipient, alice.deviceId);
  });

  testWidgets('鸿蒙系统分享直接准备好友密文，碰一碰不可用时交给系统面板，收件验签去重', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const share = MethodChannel('superxd/share_kit');
    const requests = MethodChannel('superxd/ohos_requests');
    const drops = MethodChannel('superxd/ohos_drop');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    debugCampusOsOverride = CampusOs.ohos;
    debugCampusOhosOverride = true;
    messenger.setMockMethodCallHandler(share, (call) async {
      calls.add(call);
      return call.method == 'share';
    });
    for (final channel in [requests, drops]) {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
    }
    addTearDown(() {
      debugCampusOsOverride = null;
      debugCampusOhosOverride = null;
      for (final channel in [share, requests, drops]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    final relay = FakeRelay();
    final (alice, bob) = (await tester.runAsync(() => friends(relay)))!;
    await tester.pumpWidget(app(Scaffold(body: Builder(builder: (context) => Center(child: TextButton(onPressed: () => showShareSheet(context, social: bob, card: sampleSchedule()), child: const Text('打开分享')))))));
    await tester.tap(find.text('打开分享'));
    await advance(tester, 6);
    await tester.tap(find.text('小红'));
    await advance(tester, 2);
    await tester.tap(find.text('系统分享加密卡片'));
    await advance(tester, 2);
    expect(find.text('准备分享'), findsNothing);
    await advanceUntil(tester, () => calls.any((call) => call.method == 'share'));
    final text = calls.singleWhere((call) => call.method == 'share').arguments['content'] as String;
    expect(text, startsWith(SocialService.systemCardPrefix));
    expect(text, isNot(contains('2026-2027学年第一学期')));
    expect(calls.singleWhere((call) => call.method == 'setKnockPayload').arguments['content'], text);
    expect(relay.mailbox, isEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    debugCampusOhosOverride = null;
    final fixtures = pageFixtures();
    final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true));
    await session.restore();
    final legal = LegalNoticeMemory.memory(agreedRevision: legalRevision - 1, seenRevision: legalRevision - 1);
    await tester.pumpWidget(SuperXdApp(session: session, backgroundPhase: .18, services: AppServices(legal: legal, social: alice)));
    await tester.pumpAndSettle();
    expect(alice.unread, 0);
    for (var i = 0; i < 2; i++) {
      final call = MethodCall('receive', {'value': text, 'expires': DateTime.now().millisecondsSinceEpoch + 30000});
      var replied = false;
      unawaited(messenger.handlePlatformMessage(requests.name, requests.codec.encodeMethodCall(call), (data) {
        expect(requests.codec.decodeEnvelope(data!), isNull);
        replied = true;
      }));
      await advanceUntil(tester, () => replied);
      expect(find.textContaining('接收「'), findsNothing);
      expect(alice.unread, 1);
    }
    final messages = (await tester.runAsync(() => alice.conversation(bob.deviceId!)))!;
    expect(messages.where((message) => message.card is ScheduleShare), hasLength(1));
    expect(relay.mailbox, isEmpty);
    final sender = (await tester.runAsync(() => device(relay, '同学甲')))!;
    final invitation = (await tester.runAsync(sender.createInvite))!;
    final request = MethodCall('receive', {'value': invitation.encode(), 'expires': DateTime.now().millisecondsSinceEpoch + 30000});
    await messenger.handlePlatformMessage(requests.name, requests.codec.encodeMethodCall(request), null);
    await advance(tester, 4);
    expect(find.text('私信好友邀请「同学甲」'), findsOneWidget);
    expect(find.text('添加私信好友？'), findsNothing);
    expect(alice.friends, hasLength(1));
    await tester.tap(find.text('添加'));
    await advanceUntil(tester, () => alice.friends.length == 2);
    expect(alice.friends.any((friend) => friend.deviceId == sender.deviceId), isTrue);
    await tester.pumpWidget(const SizedBox());
    session.dispose();
    legal.dispose();
  });

  testWidgets('分享弹层：未开启私信或没有好友时只提示，不弹列表', (tester) async {
    final relay = FakeRelay();
    final lonely = (await tester.runAsync(() => device(relay, '独行')))!;
    await tester.pumpWidget(app(Scaffold(body: Builder(builder: (context) => Center(child: TextButton(onPressed: () => showShareSheet(context, social: lonely, card: sampleSchedule()), child: const Text('打开分享')))))));
    await tester.tap(find.text('打开分享'));
    await advance(tester, 6);
    expect(find.textContaining('还没有好友'), findsOneWidget);
  });

  // 私信没就绪也留在分享弹层，能去处理时按钮直达应用账号页或消息页。
  testWidgets('分享弹层：没登录应用账号、仅本机、没开启私信、没有好友时给直达按钮；去不了的只提示', (tester) async {
    final relay = FakeRelay();
    final opened = <String>[];
    Future<void> open(SocialService social, {bool guided = true}) async {
      Widget home = Scaffold(body: Builder(builder: (context) => Center(child: TextButton(onPressed: () => showShareSheet(context, social: social, card: sampleSchedule()), child: const Text('打开分享')))));
      if (guided) home = ShareGuide(openAccount: (_) => opened.add('account'), openMessages: (_) => opened.add('messages'), child: home);
      await tester.pumpWidget(app(home));
      await tester.tap(find.text('打开分享'));
      await advance(tester, 6);
    }
    Future<SocialService> bare({bool offline = false}) async {
      final directory = Directory(path.join(temporary.path, 'share_${_databases++}'))..createSync();
      final social = SocialService(spaces: SocialSpaces(vault: MemoryIdentityVault(), directory: directory.path), accountKeys: MemoryAppAccountVault(), transport: relay.transport(), serverKeys: FakeRelay.serverKeys);
      if (offline) await social.setOffline(true);
      await social.switchAccount(null);
      return social;
    }

    for (final (social, title, action, target) in [
      ((await tester.runAsync(bare))!, '先登录应用账号', '去登录', 'account'),
      ((await tester.runAsync(() => bare(offline: true)))!, '现在是仅本机', '去改为联网', 'account'),
      ((await tester.runAsync(() => device(relay)))!, '还没开启私信', '去开启', 'messages'),
      ((await tester.runAsync(() => device(relay, '独行')))!, '还没有好友', '去添加', 'messages'),
    ]) {
      await open(social);
      expect(find.text(title), findsOneWidget);
      await tester.tap(find.text(action));
      await advance(tester, 4);
      expect(opened.removeLast(), target, reason: title);
      // 关闭弹层不跳转。
      await open(social);
      expect(find.text('取消'), findsNothing);
      await tester.tap(find.byTooltip('关闭'));
      await advance(tester, 4);
      expect(opened, isEmpty, reason: title);
    }
    // 去不了（组合根没给直达，如没登录教务时消息页进不去）就只提示，不给按钮。
    await open((await tester.runAsync(() => device(relay)))!, guided: false);
    expect(find.text('还没开启私信'), findsOneWidget);
    expect(find.text('去开启'), findsNothing);
    expect(find.text('知道了'), findsNothing);
    expect(find.byTooltip('关闭'), findsOneWidget);
  });

  testWidgets('好友课表：默认共同空闲，按周列出双方都没课的时段', (tester) async {
    final share = ScheduleShare(
      term: _MyScheduleGateway.term,
      termStartDate: '2026-09-07',
      courses: [CourseRecord(courseCode: 'A', courseName: '高等数学', sectionId: '1', credit: 4, teacherName: '', meetings: [CourseMeeting(weekday: 1, periodStart: 1, periodEnd: 2, place: '', weeks: [1, 2])])],
      bells: const [
        BellPeriod(period: 1, dayPart: '', dayPartCode: '', start: '08:00', end: '08:45'),
        BellPeriod(period: 2, dayPart: '', dayPartCode: '', start: '08:55', end: '09:40'),
        BellPeriod(period: 3, dayPart: '', dayPartCode: '', start: '10:00', end: '10:45'),
        BellPeriod(period: 4, dayPart: '', dayPartCode: '', start: '10:55', end: '11:40'),
      ],
    );
    final mine = [CourseRecord(courseCode: 'B', courseName: '大学英语', sectionId: '2', credit: 2, teacherName: '', meetings: [CourseMeeting(weekday: 1, periodStart: 3, periodEnd: 3, place: '', weeks: [1])])];
    await tester.binding.setSurfaceSize(const Size(400, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(app(FriendSchedulePage(friendName: '小明', share: share, sharedAt: '2026-10-04T08:00:00.000Z', gateway: _MyScheduleGateway(mine, termStartDate: '2026-09-07'))));
    await advance(tester);
    // 第 1 周（今天在学期之后时取最后一周 2；先回到第 1 周）。
    // 学期只有两周，最多点一次就到；给个上限，翻不到时直接报出来，不让用例卡到整体超时。
    for (var step = 0; step < 20 && find.text('第 1 周').evaluate().isEmpty; step++) {
      await tester.tap(find.byTooltip('上一周'));
      await tester.pump();
    }
    expect(find.text('第 1 周'), findsOneWidget, reason: '翻回第 1 周');
    expect(find.text('本周共同空闲'), findsOneWidget);
    expect(find.text('周一 第4节 10:55–11:40'), findsOneWidget);
    expect(find.text('周二 第1–4节 08:00–11:40'), findsOneWidget);
    await tester.tap(find.text('TA的课表'));
    await tester.pump();
    // 格子窄时课名按字数均分到两行（「高等／数学」），不逐字甩出最后一个字。
    expect(find.byWidgetPredicate((widget) => widget is Text && widget.data?.replaceAll('\n', '') == '高等数学'), findsOneWidget);
    expect(find.text('本周共同空闲'), findsNothing);
  });

  group('好友课表导入', () {
    const term = TermRef(xn: '2026', xq: '0', label: '2026-2027学年第一学期');
    final fixtures = {for (final name in ['schedule.json', 'grades.json', 'grades.empty.json', 'bells.json', 'bells.empty.json']) name: File('assets/fixtures/$name').readAsStringSync()};
    CourseRecord course(String code, String name, int weekday) => CourseRecord(courseCode: code, courseName: name, sectionId: 'S$code', credit: 2, teacherName: '合成教师', meetings: [
      CourseMeeting(weekday: weekday, periodStart: 9, periodEnd: 10, place: '合成楼', weeks: [1, 2, 3]),
    ]);
    Future<FixtureCampusGateway> openPage(WidgetTester tester, ScheduleShare share) async {
      final gateway = FixtureCampusGateway(readText: (name) async => fixtures[name]!);
      await tester.binding.setSurfaceSize(const Size(400, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(app(FriendSchedulePage(friendName: '小明', share: share, sharedAt: '2026-10-04T08:00:00.000Z', gateway: gateway)));
      await advance(tester);
      await tester.tap(find.byTooltip('导入到我的课表'));
      await advance(tester, 4);
      return gateway;
    }
    Future<ScheduleView> mine(WidgetTester tester, FixtureCampusGateway gateway) async => (await tester.runAsync(() => gateway.readSchedule(const ScheduleScope.term(term))))!.data!;

    testWidgets('整份替换：确认后存成新版本，原来的教务版本留在历史里', (tester) async {
      final share = ScheduleShare(term: term, courses: [course('X1', '高等数学', 6), course('X2', '大学英语', 7)], bells: const []);
      final gateway = await openPage(tester, share);
      expect(find.text('导入小明的课表'), findsOneWidget);
      await tester.tap(find.text('整份替换'));
      await advance(tester, 4);
      await tester.tap(find.text('替换这学期的课表'));
      await advance(tester, 4);
      expect(find.text('替换这学期的课表？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '替换'));
      await advanceUntil(tester, () => find.textContaining('已换成小明的课表').evaluate().isNotEmpty);
      final view = await mine(tester, gateway);
      expect(view.courses.map((course) => course.courseName), ['高等数学', '大学英语']);
      final history = (await tester.runAsync(() => gateway.listScheduleRevisions(term)))!.data!;
      expect(history.map((row) => row.summary), ['导入小明分享的课表', '从教务同步']);
    });

    testWidgets('逐项合并：TA有你没有的课默认不勾，勾上一门加进来；一样的课只写有几门', (tester) async {
      final owned = coursesFromJson((jsonDecode(fixtures['schedule.json']!) as Map)['data']['courses']).first;
      final share = ScheduleShare(term: term, courses: [owned, course('X1', '高等数学', 6), course('X2', '大学英语', 7)], bells: const []);
      final gateway = await openPage(tester, share);
      final before = (await mine(tester, gateway)).courses;
      expect(findDotted('小明有你没有 · 2 门'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.ancestor(of: find.text('应用改动'), matching: find.byType(FilledButton))).onPressed, isNull, reason: '什么都没勾时不能应用');
      await tester.tap(find.text('高等数学'));
      await tester.pump();
      // 两边一样的课不逐门列出，只在最下面写有几门。
      await tester.scrollUntilVisible(find.text('其余 1 门两边一样'), 300, scrollable: find.byType(Scrollable).last);
      await tester.tap(find.text('应用 1 项改动'));
      await advanceUntil(tester, () => find.textContaining('已合并小明的课表').evaluate().isNotEmpty);
      final view = await mine(tester, gateway);
      expect(view.courses, hasLength(before.length + 1));
      expect(view.courses.last.courseName, '高等数学');
      final history = (await tester.runAsync(() => gateway.listScheduleRevisions(term)))!.data!;
      expect(history.first.summary, '合并小明分享的课表：加 1 门');
    });

    testWidgets('逐项合并：同一个教学班的改动默认勾上，可只改教室不改教师；勾上你有TA没有的课会删掉', (tester) async {
      final courses = coursesFromJson((jsonDecode(fixtures['schedule.json']!) as Map)['data']['courses']);
      final owned = courses.first;
      final moved = CourseRecord(
        courseCode: owned.courseCode,
        courseName: owned.courseName,
        sectionId: owned.sectionId,
        credit: owned.credit,
        teacherName: '合成新教师',
        meetings: [for (final meeting in owned.meetings) CourseMeeting(weekday: meeting.weekday, periodStart: meeting.periodStart, periodEnd: meeting.periodEnd, place: '合成新教室', weeks: meeting.weeks)],
      );
      // TA的课表少了最后一门，其余一样。
      final share = ScheduleShare(term: term, courses: [moved, ...courses.skip(1).take(courses.length - 2)], bells: const []);
      final gateway = await openPage(tester, share);
      expect(findDotted('有改动 · 1 门'), findsOneWidget);
      expect(find.text('同一个教学班'), findsOneWidget);
      expect(find.text('合成新教室'), findsOneWidget);
      expect(find.text('应用 2 项改动'), findsOneWidget, reason: '同一个教学班的改动默认都勾上');
      await tester.tap(find.text('合成新教师'));
      await tester.pump();
      expect(find.text('应用 1 项改动'), findsOneWidget);
      final last = courses.last.courseName;
      await tester.scrollUntilVisible(find.text(last), 200, scrollable: find.byType(Scrollable).last);
      await tester.tap(find.text(last));
      await tester.pump();
      expect(find.text('会从你的课表删掉'), findsOneWidget);
      await tester.tap(find.text('应用 2 项改动'));
      await advanceUntil(tester, () => find.textContaining('已合并小明的课表').evaluate().isNotEmpty);
      final view = await mine(tester, gateway);
      final updated = view.courses.firstWhere((course) => courseKey(course) == courseKey(owned));
      expect(updated.meetings.map((meeting) => meeting.place).toSet(), {'合成新教室'});
      expect(updated.teacherName, owned.teacherName);
      expect(view.courses.map((course) => course.courseName), isNot(contains(last)));
      expect(view.courses, hasLength(courses.length - 1));
    });
  });

  testWidgets('添加好友：出示二维码带倒计时；对方一扫原地提示已添加；扫对方码后返回新好友', (tester) async {
    final relay = FakeRelay();
    final alice = (await tester.runAsync(() => device(relay, '小红')))!;
    final bob = (await tester.runAsync(() => device(relay, '小明')))!;
    final carol = (await tester.runAsync(() => device(relay, '小青')))!;
    final carolCode = (await tester.runAsync(() => carol.createInvite()))!;
    final semantics = tester.ensureSemantics();
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    String? result;
    await tester.pumpWidget(app(Builder(builder: (context) => Center(child: TextButton(
      onPressed: () async => result = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => FriendAddPage(social: alice, scan: (_) async => carolCode))),
      child: const Text('打开'),
    )))));
    await tester.tap(find.text('打开'));
    // 生成邀请是真实异步（签名密钥、写库），CI 慢磁盘上固定帧数等不到（10-22 #108 的 CI 偶发过一次），等到二维码出来为止。
    await advanceUntil(tester, () => find.bySemanticsLabel(RegExp('我的好友二维码')).evaluate().isNotEmpty);
    expect(find.bySemanticsLabel(RegExp('我的好友二维码')), findsOneWidget);
    expect(find.byType(PrettyQrView), findsOneWidget);
    expect(find.textContaining('后失效'), findsOneWidget);
    // bob 扫码加 alice（二维码编码本身由 social_protocol_test 覆盖）：问候到达后（应用里由长轮询送达，这里手动拉一次）原地提示。
    await tester.runAsync(() async {
      await bob.redeem(InviteCode.decode((await alice.createInvite()).encode())!);
      await alice.refresh();
    });
    await advance(tester);
    expect(find.textContaining('已添加：小明'), findsOneWidget);
    await tester.tap(find.text('扫一扫'));
    await advanceUntil(tester, () => result != null);
    expect(result, carol.deviceId);
    expect(alice.friends.map((friend) => friend.nickname), containsAll(['小明', '小青']));
    semantics.dispose();
  });

  testWidgets('底栏消息角标：显示未读数，读屏读出条数', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: DragNavigationBar(selected: 0, onSelected: (_) {}, badges: const [0, 0, 3, 0])))));
    await tester.pump();
    expect(find.text('3'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('消息，3 条未读')), findsOneWidget);
    semantics.dispose();
  });
}
