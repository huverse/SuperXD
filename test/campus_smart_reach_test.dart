import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/page/calendar_export.dart';
import 'package:superxd/page/edu_plugins_page.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/lab/panache/panache_preview_page.dart';
import 'package:superxd/toolbox/short_video/media_result_page.dart';
import 'package:superxd/toolbox/short_video/parse_result.dart';

import 'toolbox_test_support.dart';

class _Storage extends Fake implements EduPluginStorage {}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const methods = MethodChannel('superxd/smart_reach');
  const events = MethodChannel('superxd/smart_reach_events');
  const share = MethodChannel('superxd/share_kit');
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final reach = <String>[];
  final calls = <MethodCall>[];
  const probe = Key('probe');
  Widget anchor({bool reduce = false}) => MediaQuery(
    data: MediaQueryData(disableAnimations: reduce),
    child: const CampusSmartReachAnchor(child: SizedBox.square(key: probe, dimension: 40)),
  );
  Map<Object?, Object?> payload() => calls.last.arguments as Map;
  setUp(() {
    reach.clear();
    calls.clear();
    debugCampusOhosOverride = true;
    for (final channel in [methods, events]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        reach.add(call.method);
        return null;
      });
    }
    messenger.setMockMethodCallHandler(share, (call) async {
      calls.add(call);
      return call.method == 'clearKnockPayload' ? null : true;
    });
  });
  tearDown(() {
    CampusSmartReach.resetForTest();
    debugCampusOhosOverride = null;
    for (final channel in [methods, events, share, paths]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  testWidgets('非鸿蒙直接使用默认对齐，不订阅握姿也不注册分享', (tester) async {
    debugCampusOhosOverride = false;
    await tester.pumpWidget(
      CampusKnockShareScope(
        onActivate: () => CampusOhosShare.setKnockText(title: '测试', text: '测试'),
        child: anchor(),
      ),
    );
    CampusSmartReach.hand.value = SmartReachHand.left;
    await tester.pump();
    expect(tester.getCenter(find.byKey(probe)), const Offset(780, 580));
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(reach, isEmpty);
    expect(calls, isEmpty);
  });

  testWidgets('左右手由弹簧切边，双手和未知回到默认侧，卸载退订', (tester) async {
    double x() => tester.getCenter(find.byKey(probe)).dx;
    await tester.pumpWidget(anchor());
    expect(reach, ['currentHand', 'listen']);
    expect(x(), 780);
    for (final hand in [
      SmartReachHand.left,
      SmartReachHand.right,
      SmartReachHand.left,
      SmartReachHand.both,
      SmartReachHand.left,
      SmartReachHand.unknown,
    ]) {
      CampusSmartReach.hand.value = hand;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(x(), inExclusiveRange(20, 780));
      await tester.pumpAndSettle();
      expect(x(), hand == SmartReachHand.left ? 20 : 780);
    }
    await tester.pumpWidget(const SizedBox());
    expect(reach, ['currentHand', 'listen', 'cancel']);
  });

  testWidgets('减少动画即时切换，迟到的初始值不覆盖新事件，共用一条订阅', (tester) async {
    final initial = Completer<String>();
    messenger.setMockMethodCallHandler(methods, (call) => initial.future);
    CampusSmartReach.retain();
    await tester.pumpWidget(anchor(reduce: true));
    await messenger.handlePlatformMessage(events.name, const StandardMethodCodec().encodeSuccessEnvelope('left'), (_) {});
    await tester.pump();
    initial.complete('right');
    await tester.pump();
    expect(tester.getCenter(find.byKey(probe)).dx, 20);
    CampusSmartReach.hand.value = SmartReachHand.both;
    await tester.pump();
    expect(tester.getCenter(find.byKey(probe)).dx, 780);
    await tester.pumpWidget(const SizedBox());
    expect(reach, ['listen']);
    CampusSmartReach.release();
    await tester.pump();
    expect(reach, ['listen', 'cancel']);
  });

  testWidgets('嵌套路由推入与返回只替换栈顶，退出最外层才清空', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    Widget scope(String text) => CampusKnockShareScope(
      onActivate: () => CampusOhosShare.setKnockText(title: '合成卡片', text: text),
      child: const SizedBox(),
    );
    await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: scope('甲')));
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => scope('乙')));
    await tester.pumpAndSettle();
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(calls.map((call) => (call.arguments as Map)['content']), ['甲', '乙', '甲']);
    await tester.pumpWidget(const SizedBox());
    expect(calls.last.method, 'clearKnockPayload');
  });

  testWidgets('下层异步就绪不抢占，禁用上层恢复最新下层，禁用全部清空', (tester) async {
    Widget tree(bool first, bool second, String value) => CampusKnockShareScope(
      enabled: first,
      onActivate: () => CampusOhosShare.setKnockText(title: '合成', text: value),
      child: CampusKnockShareScope(enabled: second, onActivate: sendFile, child: const SizedBox()),
    );
    await tester.pumpWidget(tree(false, false, '甲'));
    expect(calls, isEmpty);
    await tester.pumpWidget(tree(false, true, '甲'));
    expect(payload()['path'], '/cache/preview.png');
    expect(payload()['mimeType'], 'image/png');
    await tester.pumpWidget(tree(true, true, '乙'));
    expect(calls, hasLength(1));
    await tester.pumpWidget(tree(true, false, '乙'));
    expect(payload()['content'], '乙');
    await tester.pumpWidget(tree(false, false, '乙'));
    expect(calls.map((c) => c.method), ['setKnockPayload', 'setKnockPayload', 'clearKnockPayload']);
  });

  testWidgets('教务插件页只注册公开教程，离开清空', (tester) async {
    final plugins = EduPlugins(
      storage: _Storage(),
      read: (_) => throw UnimplementedError(),
      checkPackage: (_) async {},
      bindingCount: (_) async => 0,
      developerMode: () => false,
      mutationLock: Lock(),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: EduPluginsPage(plugins: plugins),
      ),
    );
    expect(calls.single.method, 'setKnockPayload');
    expect(payload()['kind'], 'link');
    expect(payload()['content'], eduPluginTutorialUrl);
    await tester.pumpWidget(const SizedBox());
    expect(calls.last.method, 'clearKnockPayload');
  });

  testWidgets('短视频只传公开作品链接，丢弃参数、片段、私密标题和作者，拒绝非作品地址', (tester) async {
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    addTearDown(fixture.close);
    Widget page(String source) => MaterialApp(
      theme: campusTheme(),
      home: MediaResultPage(
        runtime: fixture.runtime,
        service: fixture.shortVideo,
        outcome: ParseOutcome(
          ParseResult(
            sourceUrl: Uri.parse(source),
            providerId: 'bugpk',
            title: 'privateTitle',
            author: 'privateAuthor',
            resources: ToolboxFixture.video.resources,
          ),
          attempts: const [],
        ),
      ),
    );
    const work = 'https://v.douyin.com/Example/';
    await tester.pumpWidget(page('$work?token=secret#private'));
    expect(calls.single.method, 'setKnockPayload');
    expect(payload()['content'], work);
    expect(payload().toString(), isNot(contains('private')));
    await tester.pumpWidget(page(work));
    expect(calls, hasLength(1), reason: '作品没变时不重注册');
    await tester.pumpWidget(page('https://user:secret@v.douyin.com/Example/'));
    expect(calls.last.method, 'clearKnockPayload');
    await tester.pumpWidget(page('https://www.douyin.com/user/secret'));
    expect(calls, hasLength(2));
    await tester.pumpWidget(page(work));
    await tester.pumpWidget(const SizedBox());
    expect(calls.last.method, 'clearKnockPayload');
  });

  Future<Directory> cache(WidgetTester tester) async {
    final folder = (await tester.runAsync(() => Directory.systemTemp.createTemp('share_test_')))!;
    addTearDown(() => folder.delete(recursive: true));
    messenger.setMockMethodCallHandler(paths, (_) async => folder.path);
    return folder;
  }

  testWidgets('分享日历文件只在导出弹层存活期间生效', (tester) async {
    final dir = await cache(tester);
    final old = File('${dir.path}/calendar_export/old.ics')..createSync(recursive: true);
    final image = File('${dir.path}/calendar_export/manga_share/test.png')..createSync(recursive: true);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    expect(calls, isEmpty);
    await tester.runAsync(() async {
      unawaited(shareCalendarFile(context, 'test.ics', 'BEGIN:VCALENDAR'));
      for (var i = 0; i < 100 && ModalRoute.of(context)!.isCurrent; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(payload()['mimeType'], 'text/calendar');
    expect(payload()['path'], '${dir.path}/calendar_export/test.ics');
    expect(old.existsSync(), isFalse);
    expect(image.existsSync(), isTrue);
    Navigator.pop(context);
    await tester.pumpAndSettle();
    expect(calls.last.method, 'clearKnockPayload');
  });

  testWidgets('手写文档只交出当前页 PNG，翻页换文件，退出清理', (tester) async {
    final dir = await cache(tester);
    final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
    final page = PanachePreviewPage(pages: [png, png], initialIndex: 0, onExport: (_, _) async {});
    Future<void> settle() async {
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
        if (calls.isNotEmpty && calls.last.method == 'setKnockPayload') return;
      }
    }

    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: page));
    await settle();
    expect(payload()['mimeType'], 'image/png');
    final first = File(payload()['path'] as String);
    expect(first.readAsBytesSync(), png);
    calls.clear();
    await tester.tap(find.text('下一页'));
    await tester.pump();
    await settle();
    expect(payload()['path'], isNot(first.path));

    await tester.pumpWidget(const SizedBox());
    expect(calls.last.method, 'clearKnockPayload');
    await tester.runAsync(() async {
      for (var i = 0; i < 100 && dir.listSync().isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(dir.listSync(), isEmpty);
  });
}

Future<void> sendFile() => CampusOhosShare.setKnockFile(title: '预览', path: '/cache/preview.png', mimeType: 'image/png');
