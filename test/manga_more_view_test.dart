import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_categories_page.dart';
import 'package:superxd/toolbox/manga/manga_more_view.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/manga_shared_list_page.dart';
import 'package:superxd/toolbox/manga/manga_upcoming_page.dart';
import 'package:superxd/toolbox/toolbox_module.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

const _title = '合成星图与海上列车的漫长旅途（冬季特别篇）';

class _Workspace extends Fake implements MangaWorkspacePort {
  @override
  Future<List<MangaLibraryEntry>> library({
    MangaLibraryPreferences preferences = const MangaLibraryPreferences(),
    String query = '',
    bool favorite = true,
    bool downloadedOnly = false,
    MihonSourceId? sourceId,
    int? categoryId,
    int offset = 0,
    int limit = 100,
  }) async => const [MangaLibraryEntry(id: 1, title: '星图')];

  @override
  Future<MangaReadingListShare> buildPublicReadingList(Iterable<int> mangaIds, {String listTitle = '我的漫画书单'}) async =>
      MangaReadingListShare(
        listTitle: listTitle,
        createdAt: DateTime.utc(2025, 12, 18),
        items: const [MangaReadingListItem(title: '星图', author: '合成作者', chapterCount: 120)],
      );

  @override
  Future<List<MangaCategory>> categories() async => const [
    MangaCategory(id: 0, name: '默认', order: 0),
    MangaCategory(id: 1, name: _title, order: 1),
  ];

  @override
  Future<MangaModuleOverview> overview() async =>
      const MangaModuleOverview(totalCount: 12, categoryCounts: {1: 12});

  int? calendarDays;

  @override
  Future<List<MangaUpcomingEntry>> upcomingCalendar({int days = 30}) async {
    calendarDays = days;
    final today = campusInstant();
    return [MangaUpcomingEntry(mangaId: 1, title: _title, nextUpdate: today, day: today)];
  }

  @override
  Future<int> localMangaBytes() async => 125 << 29;

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => Stream.value(const []);

  @override
  Future<MangaDownloadQuotaUsage> downloadQuota() async =>
      const MangaDownloadQuotaUsage(quotaBytes: 128 << 30, usedBytes: 99 << 29);

  @override
  Future<MangaLibraryPreferences> preferences() async => const MangaLibraryPreferences();

  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings();

  @override
  Future<MangaReaderPreferences> readerPreferences() async => const MangaReaderPreferences();

  @override
  Future<MangaDownloadPreferences> downloadPreferences() async => const MangaDownloadPreferences();

  @override
  Future<MangaMaintenancePreferences> maintenancePreferences() async => const MangaMaintenancePreferences();

  @override
  Future<List<MangaTrackerAccountSummary>> trackerAccounts() async => const [];

  @override
  Future<MangaReadingHeatmap> readingHeatmap({int days = 366, DateTime? now}) async => const MangaReadingHeatmap(
    days: [], totalDurationMs: 0, totalPagesRead: 0, totalChaptersCompleted: 0,
    activeDays: 0, currentStreak: 0, longestStreak: 0, generatedDay: '2024-01-01',
  );
}

class _SettingsWorkspace extends _Workspace {
  Completer<void>? pending;
  int attempts = 0;
  int pins = 0;
  int sessions = 0;

  @override
  Future<bool> hasMangaPin() async => pins == 0;

  @override
  Future<bool> verifyMangaPin(String pin) async => pin == '3297';

  @override
  Future<void> clearMangaPin({bool Function()? current}) async {
    attempts++;
    await pending?.future;
    if (current?.call() ?? true) pins++;
  }

  @override
  Future<int> clearAllSourceSessions() async => ++sessions;
}

class _LockOnPop extends NavigatorObserver {
  _LockOnPop(this.lock);

  final VoidCallback lock;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute) lock();
  }
}

class _ClearRuntime extends MangaTestRuntime {
  _ClearRuntime(super.manga);

  int clears = 0;

  @override
  ToolboxModule? module(String id) => id != MangaService.serviceId ? null : ToolboxModule(
    id: id, name: '漫画', icon: CampusIcons.manga, clearedData: '合成书库', openService: (_) async => manga,
  );

  @override
  Future<void> clearData(String id) async {
    expect(id, MangaService.serviceId);
    clears++;
  }
}

void main() {
  for (final pin in [true, false]) {
    final label = pin ? '关闭密码锁' : '清除全部图源验证会话';
    for (final change in ['锁定', '锁定后解锁', '恢复备份', '切换服务', '失焦', '路由被覆盖']) {
      testWidgets('$label${pin ? '等待安全库' : '等待原生确认'}期间$change，重试仅提交一次', (tester) async {
        final lifecycle = tester.binding.handleAppLifecycleStateChanged;
        lifecycle(AppLifecycleState.resumed);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 990);
        addTearDown(tester.view.reset);
        final owner = Object();
        MangaService fresh() {
          final service = MangaService(workspace: _SettingsWorkspace(), publisher: FakePublisher())
            ..mangaPinEnabled = true
            ..reportAccess(owner, unlocked: true);
          addTearDown(service.dispose);
          return service;
        }

        final original = fresh();
        final old = original.workspace as _SettingsWorkspace;
        final state = ValueNotifier(original);
        addTearDown(state.dispose);
        final nav = GlobalKey<NavigatorState>();
        const channel = MethodChannel('superxd/native_ui');
        final messenger = tester.binding.defaultBinaryMessenger;
        final confirm = Completer<int>();
        var dialogs = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'alert') return null;
          dialogs++;
          return confirm.future;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.pumpWidget(MaterialApp(
          navigatorKey: nav, theme: campusTheme(),
          home: ValueListenableBuilder(
            valueListenable: state,
            builder: (_, service, _) => pin
                ? MangaSecuritySettingsPage(runtime: MangaTestRuntime(service), service: service)
                : MangaAdvancedSettingsPage(runtime: MangaTestRuntime(service), service: service, onClearData: (_) async {}),
          ),
        ));

        Future<void> submit() async {
          await tester.tapWhenReady(find.text(label));
          if (pin) {
            await tester.see(find.text('验证当前密码'));
            for (final digit in '3297'.split('')) {
              await tester.tap(find.text(digit));
              await tester.pump();
            }
            await tester.tapWhenReady(find.text('解锁'));
            await tester.pump(const Duration(seconds: 1));
          }
          await tester.pump();
        }

        if (pin) {
          confirm.complete(1);
          old.pending = Completer<void>();
        }
        await submit();
        expect(dialogs, 1);
        expect(old.attempts, pin ? 1 : 0);
        switch (change) {
          case '锁定':
            original.reportAccess(owner, unlocked: false);
          case '锁定后解锁':
            original.reportAccess(owner, unlocked: false);
            original.reportAccess(owner, unlocked: true);
          case '恢复备份':
            original.refresh(restored: true);
          case '切换服务':
            state.value = fresh();
          case '失焦':
            lifecycle(AppLifecycleState.inactive);
          case '路由被覆盖':
            unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const SizedBox())));
        }
        await tester.pump();
        if (pin) {
          old.pending!.complete();
        } else {
          confirm.complete(1);
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(original.mangaPinEnabled, isTrue);
        expect(state.value.mangaPinEnabled, isTrue);
        final current = state.value.workspace as _SettingsWorkspace;
        for (final workspace in {old, current}) {
          expect(workspace.pins, 0);
          expect(workspace.sessions, 0);
        }
        expect(find.text('漫画密码锁已关闭'), findsNothing);
        expect(find.textContaining('个验证会话'), findsNothing);
        if (change == '路由被覆盖') nav.currentState!.pop();
        if (change == '失焦') lifecycle(AppLifecycleState.resumed);
        if (change == '锁定') original.reportAccess(owner, unlocked: true);
        await tester.pumpAndSettle();
        await submit();
        expect(dialogs, 2);
        expect(current.pins, pin ? 1 : 0);
        expect(current.sessions, pin ? 0 : 1);
        expect(state.value.mangaPinEnabled, !pin);
        await tester.see(find.text(pin ? '漫画密码锁已关闭' : '已清除 1 个验证会话'));
        await tester.pumpWidget(const SizedBox.shrink());
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
    }
  }

  for (final advanced in [false, true]) {
    for (final change in ['锁定', '锁定后解锁', '恢复备份', '切换服务', '离开栏目', if (advanced) '退出子页时重锁', '仍然有效']) {
      testWidgets('${advanced ? "高级设置" : "更多"}清除漫画数据，确认期间$change', (tester) async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 1100);
        addTearDown(tester.view.reset);
        final owner = Object();
        MangaService fresh() {
          final service = MangaService(workspace: _Workspace(), publisher: FakePublisher())
            ..mangaPinEnabled = true
            ..reportAccess(owner, unlocked: true);
          addTearDown(service.dispose);
          return service;
        }
        final service = fresh();
        final runtime = _ClearRuntime(service);
        final controller = ScrollController();
        final state = ValueNotifier((service: service, active: true));
        addTearDown(controller.dispose);
        addTearDown(state.dispose);
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          navigatorObservers: [
            if (change == '退出子页时重锁') _LockOnPop(() {
              service.reportAccess(owner, unlocked: false);
              service.reportAccess(owner, unlocked: true);
            }),
          ],
          home: ValueListenableBuilder(
            valueListenable: state,
            builder: (_, value, _) => runtime.clears > 0 ? const SizedBox.shrink() : MangaMoreView(
              service: value.service, runtime: runtime, active: value.active,
              onBack: () => state.value = (service: service, active: false),
              onClearing: (_) {}, incognito: false, controller: controller,
              overview: const MangaModuleOverview(),
            ),
          ),
        ));
        await tester.pumpAndSettle();
        if (advanced) {
          await tester.tap(find.text('设置'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('高级'));
          await tester.pumpAndSettle();
        } else {
          controller.jumpTo(controller.position.maxScrollExtent);
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text(advanced ? '清除全部漫画数据' : '清除漫画数据'));
        await tester.pumpAndSettle();
        expect(find.text('清除漫画数据？'), findsOneWidget);
        expect(runtime.clears, 0);

        switch (change) {
          case '锁定':
            service.reportAccess(owner, unlocked: false);
          case '锁定后解锁':
            service.reportAccess(owner, unlocked: false);
            service.reportAccess(owner, unlocked: true);
            expect(service.mangaUnlocked, isTrue);
            expect(service.lockRevision, 1);
          case '恢复备份':
            service.refresh(restored: true);
          case '切换服务':
            state.value = (service: fresh(), active: true);
          case '离开栏目':
            state.value = (service: service, active: false);
        }
        await tester.pumpAndSettle();
        await tester.tap(find.text('清除'));
        await tester.pumpAndSettle();
        expect(find.text('清除漫画数据？'), findsNothing);
        if (change == '退出子页时重锁') expect(service.lockRevision, greaterThan(0));
        expect(runtime.clears, change == '仍然有效' ? 1 : 0);
      });
    }
  }

  testWidgets('320dp 两倍字号下完整展示长分类、书单和日历书名，切换日期显示空态', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final workspace = _Workspace();
    final service = MangaService(workspace: workspace, publisher: FakePublisher());
    addTearDown(service.dispose);
    final runtime = MangaTestRuntime(service);
    final card = await service.workspace.buildPublicReadingList([1], listTitle: _title);
    for (final page in [
      MangaCategoriesPage(service: service),
      MangaSharedListPage(runtime: runtime, card: card),
      MangaUpcomingPage(service: service, runtime: runtime),
    ]) {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: page,
      ));
      await tester.pumpAndSettle();
      expect(find.text(_title), findsOneWidget);
      tester.checkMangaLayout('${page.runtimeType} 长标题');
      if (page is MangaCategoriesPage) {
        expect(find.text('12本'), findsOneWidget);
        expect(find.byType(ReorderableDragStartListener), findsOneWidget);
        await tester.checkMangaTarget(find.ancestor(of: find.byTooltip('分类操作'), matching: find.byType(IconButton)));
      }
      if (page is MangaSharedListPage) {
        final search = find.ancestor(of: find.text('星图'), matching: find.byType(InkWell));
        expect((await tester.checkMangaTarget(search)).height, greaterThanOrEqualTo(64));
        expect(find.byTooltip('在全局搜源中查找'), findsOneWidget);
        tester.checkMangaLayout('书单操作');
      }
    }
    // 旧工作区没有按日接口，仍应在客户端分组计数，不补写未知的更新周期。
    expect(workspace.calendarDays, 14);
    expect(find.descendant(of: find.byKey(const ValueKey('manga-upcoming-count-0')), matching: find.text('1')), findsOneWidget);
    expect(find.textContaining('约每'), findsNothing);
    await tester.checkMangaTarget(find.ancestor(of: find.text('明天'), matching: find.byType(InkWell)));
    await tester.tap(find.text('明天'));
    await tester.pumpAndSettle();
    expect(find.text('当天暂无预计更新'), findsOneWidget);
    await tester.tap(find.byTooltip('回到今天'));
    await tester.pumpAndSettle();
    expect(find.text(_title), findsOneWidget);
    tester.checkMangaLayout('旧工作区日历回到今天');
  });

  testWidgets('更多页按宽度和字号重排，概览读出完整数值，滚到底部各组摘要都不省略', (tester) async {
    final runtime = MangaTestRuntime(MangaService(workspace: _Workspace(), publisher: FakePublisher()));
    final controller = ScrollController();
    addTearDown(runtime.manga.dispose);
    addTearDown(controller.dispose);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final synced = DateTime.utc(2023, 12, 18, 3, 4);
    final overview = MangaModuleOverview(
      totalCount: 1234567,
      lastExportAt: synced.millisecondsSinceEpoch,
      lastSyncedAt: synced.millisecondsSinceEpoch,
    );
    final scroll = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
    for (final width in mangaLayoutWidths) {
      for (final scale in mangaLayoutScales) {
        tester.view.physicalSize = Size(width, 640);
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: MangaMoreView(
            service: runtime.manga,
            runtime: runtime,
            active: true,
            onBack: () {},
            onClearing: (_) {},
            incognito: false,
            controller: controller,
            overview: overview,
          ),
        ));
        controller.jumpTo(0);
        await tester.pumpAndSettle();
        for (final label in [
          '藏书，1234567', '本地漫画，62.5 GiB', '离线缓存，49.5 GiB',
          '上次同步，${formatCampusRelative(synced.toIso8601String())}',
        ]) {
          expect(find.bySemanticsLabel(label), findsOneWidget);
        }
        final reason = '$width dp × $scale';
        tester.checkMangaLayout('$reason 概览');
        for (final label in [
          '设置', '下载队列', '分类管理', '阅读统计', '扩展仓库', '追踪服务',
          'WebDAV 加密同步', '导入与备份', '公开书单分享', '后台维护与自动备份', '清除漫画数据',
        ]) {
          final row = find.ancestor(of: find.text(label), matching: find.byType(InkWell));
          if (row.evaluate().isEmpty) {
            await tester.scrollUntilVisible(row, 300, scrollable: scroll);
            await tester.pumpAndSettle();
          }
          await tester.checkMangaTarget(row);
          tester.checkMangaLayout('$reason $label');
          if (label == '公开书单分享') {
            await tester.tap(row);
            await tester.pumpAndSettle();
            await tester.tapWhenReady(find.text('星图'));
            await tester.pumpAndSettle();
            expect(find.text('已选 1 / 20 本'), findsOneWidget);
            await tester.checkMangaTarget(mangaActionButton('复制文字'));
            final preview = mangaActionButton('预览');
            await tester.checkMangaTarget(preview);
            tester.checkMangaLayout('$reason 选书');
            await tester.tap(preview);
            await tester.pumpAndSettle();
            expect(find.textContaining('我的漫画书单'), findsOneWidget);
            tester.checkMangaLayout('$reason 公开内容预览');
            for (var depth = 0; depth < 2; depth++) {
              await tester.tap(find.byTooltip('关闭').last);
              await tester.pumpAndSettle();
            }
          }
        }
        expect(find.text('清除漫画数据').hitTestable(), findsOneWidget);
      }
    }
  });
}
