import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/app_shortcuts.dart';
import 'package:superxd/device/manga_widget_publisher.dart';
import 'package:superxd/domain/app_shortcut.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_widget.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/page/share_card_view.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_shared_list_page.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

final class _ShortcutPort extends Fake implements AppShortcutPort {}

// 验证路由到漫画页的真实接线，停在等待开库阶段，不访问磁盘。
final class _LoadingRuntime extends ToolboxRuntime {
  _LoadingRuntime() : super(catalog: toolboxCatalog);

  @override
  Future<void> initialize() => Completer<void>().future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const publisher = MangaWidgetPublisher();
  const channel = MethodChannel('superxd/course_widget');
  const reading = MangaWidgetSnapshot(
    hasReading: true,
    title: '星海',
    chapterName: '第一话',
    pageLabel: '第 3 页',
    mangaId: 9,
    updatedAtMs: 123,
  );
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  setUp(() {
    debugCampusOsOverride = CampusOs.ohos;
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'openMangaFormManager' ? true : null;
    });
  });
  tearDown(() {
    debugCampusOsOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('鸿蒙发布、清除和预览桌面漫画卡片均用各自的方法', () async {
    await publisher.publish(reading);
    await publisher.publish(const MangaWidgetSnapshot(hasReading: false, title: '旧标题', mangaId: 7));
    expect(await publisher.openFormManager(), isTrue);
    expect(calls.map((call) => call.method), ['publishManga', 'publishManga', 'openMangaFormManager']);
    Object? snapshot(int index) => jsonDecode((calls[index].arguments as Map<Object?, Object?>)['snapshot'] as String);
    expect(snapshot(0), reading.toJson());
    expect(snapshot(1), const MangaWidgetSnapshot(hasReading: false).toJson());
  });

  test('非鸿蒙平台和缺少通道的宿主不影响阅读', () async {
    for (final os in [CampusOs.android, CampusOs.ios, CampusOs.other]) {
      debugCampusOsOverride = os;
      await publisher.publish(reading);
      expect(await publisher.openFormManager(), isFalse);
    }
    expect(calls, isEmpty);
    debugCampusOsOverride = CampusOs.ohos;
    messenger.setMockMethodCallHandler(channel, null);
    await publisher.publish(reading);
    expect(await publisher.openFormManager(), isFalse);
  });

  testWidgets('免登录的续读入口只向漫画工具传入续读标记，普通打开仍看书架', (tester) async {
    final runtime = _LoadingRuntime();
    final shortcuts = AppShortcuts(port: _ShortcutPort(), tools: runtime.modules, pixelRatio: 1);
    addTearDown(shortcuts.dispose);
    final router = GoRouter(
      initialLocation: '/login',
      routes: [
        GoRoute(path: '/login', builder: (_, _) => const Text('登录')),
        GoRoute(path: '/toolbox', builder: (_, _) => const Text('百宝箱')),
        GoRoute(path: '/toolbox/manga', builder: (context, _) => runtime.module('manga')!.builder!(context)),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    shortcuts.open('nav.manga');
    expect(shortcuts.pending.value, '/toolbox/manga');
    openShortcut(router, shortcuts.pending, home: '/login');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<MangaPage>(find.byType(MangaPage)).resumeReading, isTrue);
    expect(shortcuts.pending.value, isNull);
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('登录'), findsOneWidget);
    shortcuts.open('nav.manga');
    openShortcut(router, shortcuts.pending, home: '/login');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('百宝箱'), findsOneWidget);
    router.go('/toolbox/manga');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<MangaPage>(find.byType(MangaPage)).resumeReading, isFalse);
  });

  testWidgets('书单消息只预览前三本，查看时由漫画注册项打开完整书单', (tester) async {
    final runtime = ToolboxRuntime(catalog: toolboxCatalog);
    final card = MangaReadingListShare(
      listTitle: '本月连载',
      createdAt: DateTime.utc(2026),
      items: const [
        MangaReadingListItem(title: '星海'),
        MangaReadingListItem(title: '远航'),
        MangaReadingListItem(title: '孤岛'),
        MangaReadingListItem(title: '重逢'),
      ],
    );
    Widget? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ShareCardView(
            card: card,
            outgoing: false,
            onOpenMangaList: () => opened = runtime.module('manga')!.openShared!(card),
          ),
        ),
      ),
    );
    for (final label in ['本月连载', '4 本漫画', '星海', '远航', '孤岛']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('重逢'), findsNothing);
    expect(opened, isNull);
    await tester.tap(find.text('查看书单'));
    expect(opened, isA<MangaSharedListPage>());
    expect((opened as MangaSharedListPage).card, same(card));
  });
}
