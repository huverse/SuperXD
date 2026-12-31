import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_library_view.dart';
import 'package:superxd/toolbox/manga/manga_maintenance_page.dart';
import 'package:superxd/toolbox/manga/manga_more_view.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_pin_lock.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/manga_shared_list_page.dart';
import 'package:superxd/toolbox/manga/manga_sync_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_settings_sheet.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

import 'manga_mihon_library_checks.dart';
import 'manga_mihon_reader_checks.dart';
import 'manga_ui_support.dart';
import 'text_fit_support.dart';

class _Display extends Fake implements DisplayOrientationPort {
  final owners = <Object>{};

  @override
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed) async {
    if (suppressed) {
      owners.add(owner);
    } else {
      owners.remove(owner);
    }
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });
  registerMihonLibraryChecks();
  registerMihonReaderChecks();
  group('漫画设置与密码锁', _settings);

  test('寻书参数兼容仅有标题的入口，拒绝无效编号和超出搜源限制的书名', () {
    expect(MangaBookTarget.fromExtra({'initialQuery': ' 合成漫画 '})?.initialQuery, '合成漫画');
    expect(MangaBookTarget.fromExtra({'initialQuery': '合成漫画', 'bangumiBookId': 19})?.bangumiBookId, 19);
    for (final extra in <Object>[
      'nav.manga',
      {'initialQuery': ' '},
      {'initialQuery': '甲' * 513},
      {'initialQuery': '甲\u0000乙'},
      {'initialQuery': '甲', 'bangumiBookId': '19'},
      {'initialQuery': '甲', 'bangumiBookId': 0},
    ]) {
      expect(MangaBookTarget.fromExtra(extra), isNull);
    }
  });

  test('旧版方向位只在菜单合并，保留跟随默认、自由旋转与反向竖屏', () {
    for (final (bits, expected) in const [
      MangaReaderOrientation.followDefault,
      MangaReaderOrientation.free,
      MangaReaderOrientation.portrait,
      MangaReaderOrientation.landscape,
      MangaReaderOrientation.portrait,
      MangaReaderOrientation.landscape,
      MangaReaderOrientation.reversePortrait,
    ].indexed) {
      final stored = mangaViewerOrientationOf(bits << 3);
      expect(mangaReaderOrientationChoice(stored), expected);
      expect(withMangaViewerOrientation(0, stored), bits << 3);
    }
  });

  testWidgets('工具页回读保留原列表和滚动位置，旧审批按钮不可点', (tester) async {
    final approvals = <String>[];
    Widget page(Future<String> future) => MaterialApp(
      theme: campusTheme(),
      home: MangaToolPage<String>(
        title: '授权',
        future: future,
        retry: () {},
        content: (value) => ListView(
          children: [
            const SizedBox(height: 400),
            FilledButton(onPressed: () => approvals.add(value), child: Text(value)),
            const SizedBox(height: 600),
          ],
        ),
      ),
    );
    await tester.pumpWidget(page(Future.value('旧授权')));
    expect(find.byType(CampusLoading), findsOneWidget);
    await tester.pump();
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    scroll.position.jumpTo(200);
    await tester.pump();
    final pending = Completer<String>();
    await tester.pumpWidget(page(pending.future));
    for (var i = 0; i < 5; i++) {
      expect(find.byType(CampusLoading), findsNothing);
      expect(find.text('旧授权'), findsOneWidget);
      expect(scroll.position.pixels, 200);
      await tester.tapAt(tester.getCenter(find.text('旧授权')));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(approvals, isEmpty);
    pending.complete('新授权');
    await tester.pump();
    await tester.pump();
    expect(tester.state<ScrollableState>(find.byType(Scrollable)), same(scroll));
    expect(scroll.position.pixels, 200);
    await tester.tap(find.text('新授权'));
    expect(approvals, ['新授权']);
  });
}

void _settings() {
  late _Display display;
  late MangaTestRuntime runtime;

  void check(String title, WidgetTesterCallback verify) {
    testWidgets(title, (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 730);
      addTearDown(tester.view.reset);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      display = _Display();
      runtime = await openMangaTestRuntime(tester, displayOrientation: display);
      try {
        await verify(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.resolve(runtime.manga.close());
      }
      expect(display.owners, isEmpty, reason: '退出后应释放所有窗口保护');
    });
  }

  Future<void> open(WidgetTester tester) => tester.pumpWidget(MaterialApp(
    theme: campusTheme(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(1.3)),
      child: child!,
    ),
    home: MangaPage(runtime: runtime),
  ));

  Future<void> hub(WidgetTester tester) async {
    await tester.tapWhenReady(find.text('更多'));
    await tester.see(find.byType(MangaMoreView));
    final list = find.descendant(of: find.byType(MangaMoreView), matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(find.text('设置'), 300, scrollable: list);
    await tester.tapWhenReady(find.text('设置'));
    await tester.see(find.byType(MangaSettingsPage));
  }

  Future<void> pin(WidgetTester tester, String digits, {bool verify = true}) async {
    final keypad = find.byType(MangaPinLockView);
    await tester.see(keypad);
    for (final digit in digits.split('')) {
      await tester.tap(find.descendant(of: keypad, matching: find.text(digit)));
      await tester.pump();
    }
    await tester.tapWhenReady(find.descendant(of: keypad, matching: find.text(verify ? '解锁' : '确认')));
  }

  Future<void> background(WidgetTester tester, {Duration elapsed = Duration.zero}) async {
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.paused);
    try {
      await tester.pump(elapsed);
    } finally {
      change(AppLifecycleState.hidden);
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.resumed);
      await tester.pump();
    }
  }

  bool selected(WidgetTester tester, String label) {
    final row = find.ancestor(of: find.text(label), matching: find.byType(CampusSettingRow));
    return tester.widget<Switch>(find.descendant(of: row, matching: find.byType(Switch))).value;
  }

  check('360dp 与 1.3 倍字号从更多逐一打开八组设置，滚动到底并回读更改', (tester) async {
    final workspace = runtime.manga.workspace;
    await tester.resolve(workspace.savePreferences(const MangaLibraryPreferences(
      view: MangaViewMode.list,
      sort: MangaSort.lastRead,
      descending: true,
      unread: MangaFilter.include,
      downloadedOnly: true,
    )));
    await open(tester);
    await hub(tester);
    const groups = {
      '书架': ('竖屏列数', '排除分类'),
      '阅读器': ('默认阅读', '墨水屏翻页刷新'),
      '下载': ('配额上限', '排除分类'),
      '浏览与图源': ('管理扩展仓库', '全局搜源并发数'),
      '追踪': ('读完自动同步进度', '管理追踪账号'),
      '数据与存储': ('本地漫画', '保留份数'),
      '安全与隐私': ('防截屏策略', '设置密码'),
      '高级': ('清除全部图源验证会话', '清除全部漫画数据'),
    };
    for (final MapEntry(key: label, value: (first, last)) in groups.entries) {
      await tester.tapWhenReady(find.text(label));
      await tester.see(find.text(first));
      expect(find.descendant(of: find.byType(AppBar), matching: find.text(label)), findsOneWidget);
      Future<void> reveal(String row) async {
        await tester.ensureVisible(find.text(row));
        await tester.pump();
        expect(find.text(row).hitTestable(), findsOneWidget);
      }
      switch (label) {
        case '书架':
          await tester.tapWhenReady(find.text(first));
          await tester.tapWhenReady(find.text('3 列'));
          await tester.see(find.text('3 列'));
          expect((await tester.resolve(workspace.moduleSettings())).portraitColumns, 3);
          await reveal('跳过未开始阅读');
          await tester.tapWhenReady(find.text('跳过未开始阅读'));
          await tester.until(() => selected(tester, '跳过未开始阅读'), '更新规则保存完成');
          expect((await tester.resolve(workspace.updatePreferences())).skipUnstarted, isTrue);
        case '阅读器':
          await reveal('始终显示底部信息栏');
          await tester.tapWhenReady(find.text('始终显示底部信息栏'));
          expect((await tester.resolve(workspace.readerPreferences())).showInfoBar, isTrue);
        case '下载':
          await tester.tapWhenReady(find.text('仅 Wi-Fi 下载'));
          await tester.until(() => selected(tester, '仅 Wi-Fi 下载'), '离线下载限制保存完成');
          expect((await tester.resolve(workspace.moduleSettings())).downloadWifiOnly, isTrue);
        case '浏览与图源':
          const autoRoute = '自动切至最快线路';
          await reveal(autoRoute);
          expect(selected(tester, autoRoute), isFalse);
          await tester.tapWhenReady(find.text(autoRoute));
          await tester.until(() => selected(tester, autoRoute), '线路偏好保存完成');
          await reveal(last);
          await tester.tapWhenReady(find.text(last));
          await tester.tapWhenReady(find.text('2'));
          await tester.see(find.text('2'));
          final settings = await tester.resolve(workspace.moduleSettings());
          expect(settings.globalSearchConcurrency, 2);
          expect(settings.autoSwitchFastestRoute, isTrue);
        case '追踪':
          await tester.tapWhenReady(find.text('仅 Wi-Fi 同步'));
          await tester.until(() => !selected(tester, '仅 Wi-Fi 同步'), '追踪同步限制保存完成');
          expect((await tester.resolve(workspace.maintenancePreferences())).wifiOnly, isFalse);
        case '数据与存储':
          await tester.see(find.byKey(const ValueKey('manga-storage-usage')));
          await reveal('数据库');
          expect(find.text('数据库'), findsOneWidget);
          await reveal('读图缓存上限');
          expect(find.text('128 MiB'), findsOneWidget);
          await tester.tapWhenReady(find.text('读图缓存上限'));
          await tester.tapWhenReady(find.text('64 MiB'));
          await tester.see(find.text('64 MiB'));
          expect((await tester.resolve(workspace.moduleSettings())).pageCacheLimitMb, 64);
          await tester.tapWhenReady(find.byTooltip('清理读图页缓存'));
          await tester.see(find.text('已释放 0 B'));
          await tester.tap(find.text('已释放 0 B'));
          await tester.until(() => find.text('已释放 0 B').evaluate().isEmpty, '提示条收起');
          for (final action in ['清理封面缓存', '回收数据库空间']) {
            final button = find.byTooltip(action);
            await tester.ensureVisible(button);
            await tester.pump();
            expect(button.hitTestable(), findsOneWidget);
          }
        case '安全与隐私':
          await tester.tapWhenReady(find.text(first));
          await tester.tapWhenReady(find.text('漫画全程开启'));
          await tester.until(() => display.owners.isNotEmpty, '保存后立即开启窗口保护');
          expect((await tester.resolve(workspace.moduleSettings())).secureScreenMode, MangaSecureScreenMode.always);
        case '高级':
          await tester.tapWhenReady(find.text('重置书架筛选与排序'));
          await tester.tapWhenReady(find.text('确认'));
          await tester.see(find.text('已重置书架筛选与排序'));
          final saved = await tester.resolve(workspace.preferences());
          expect(saved.view, MangaViewMode.list);
          expect(saved.downloadedOnly, isTrue);
          expect(saved.sort, MangaSort.alphabetical);
          expect(saved.descending, isFalse);
          expect(saved.unread, const MangaLibraryPreferences().unread);
      }
      final idle = find.byWidgetPredicate((w) => w is MangaToolPage<Object> && !w.saving);
      await tester.until(() => idle.evaluate().isNotEmpty, '等待「$label」写入和回读完成');
      await reveal(last);
      expect(find.text(last), findsOneWidget);
      expect(tester.takeException(), isNull, reason: label);
      await tester.binding.handlePopRoute();
      await tester.see(find.byType(MangaSettingsPage));
    }
  });

  check('逐项匹配设置与同义词，键盘提交定位唯一命中项，返回后回读摘要', (tester) async {
    await open(tester);
    await hub(tester);
    await tester.see(findDotted('从右到左 · 双击 2.0×'));
    final field = find.byType(TextField);
    Future<void> search(String query) async {
      await tester.enterText(field, query);
      await tester.pump();
    }

    for (final (query, section) in const [
      ('角标', '书架'), ('双击', '阅读器'), ('常亮', '阅读器'), ('音量', '阅读器'),
      ('缩放后先平移', '阅读器'), ('颜色滤镜', '阅读器'), ('滤镜与显示', '阅读器'),
      ('CBZ', '下载'), ('扩展仓库', '浏览与图源'), ('同步进度', '追踪'), ('备份', '数据与存储'),
      ('拼音', '高级'), ('密码', '安全与隐私'), ('测速', '浏览与图源'), ('线路', '浏览与图源'),
    ]) {
      await search(query);
      expect(find.textContaining('$section › '), findsWidgets, reason: query);
    }
    await search('无此选项');
    expect(find.text('没有匹配的设置'), findsOneWidget);
    await search('Wi-Fi');
    expect(find.text('仅 Wi-Fi 下载'), findsOneWidget);
    expect(find.text('仅 Wi-Fi 同步'), findsOneWidget);
    expect(find.textContaining('书架 › '), findsNothing);
    await search('wifi');
    await tester.tapWhenReady(find.text('下载 › 下载队列'));
    await tester.see(find.byType(MangaDownloadSettingsPage));
    expect(find.text('仅 Wi-Fi 下载').hitTestable(), findsOneWidget);
    await tester.tapWhenReady(find.text('仅 Wi-Fi 下载'));
    await tester.until(() => selected(tester, '仅 Wi-Fi 下载'), '下载偏好保存完成');
    await tester.binding.handlePopRoute();
    await tester.tapWhenReady(find.byTooltip('清空搜索'));
    await tester.see(findDotted('2 GiB · 仅 Wi-Fi'));

    await search('常亮');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.see(find.byType(MangaReaderGlobalSettingsPage));
    await tester.see(find.text('屏幕常亮').hitTestable());
    expect(find.text('默认阅读'), findsOneWidget);
    await tester.tapWhenReady(find.text('双击缩放'));
    final idle = find.byWidgetPredicate((w) => w is MangaToolPage<Object> && !w.saving);
    await tester.until(() => idle.evaluate().isNotEmpty, '等待关闭双击缩放写入');
    await tester.binding.handlePopRoute();
    await tester.tapWhenReady(find.byTooltip('清空搜索'));
    await tester.see(findDotted('从右到左 · 双击缩放已关闭'));
    expect(findDotted('从右到左 · 双击 2.0×'), findsNothing);
  });

  check('方向菜单合并重复项，阅读设置三页签在各宽度与字号下完整可读', (tester) async {
    // 旧版 viewerFlags 的方向位 5 表示 lockedLandscape，保留未知位与阅读模式。
    const flags = 0x4020ffc0 | (5 << 3) | 1;
    final reader = MangaReaderController(service: runtime.manga, chapterId: 1)
      ..book = const MangaBookReaderSettings(viewerFlags: flags, autoScrollSeconds: 120)
      ..preferences = MangaReaderPreferences.fromJson({
        'orientation': 'lockedPortrait',
        'tapLayout': 'kindlish',
        'widePageMode': 'rotateCcw',
        'filterColor': 0x33ffcc88,
      });
    addTearDown(reader.dispose);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold()));
    final sheet = showMangaReaderSettings(
      tester.element(find.byType(Scaffold)), reader, onDisplayPreview: (_) {},
    );
    await tester.see(find.text('本书方向'));
    final fields = find.byType(CampusMenuField<MangaReaderOrientation>);
    final choices = tester.widgetList<CampusMenuField<MangaReaderOrientation>>(fields).toList();
    expect(choices.first.label, '本书方向');
    expect(choices.first.value, MangaReaderOrientation.landscape);
    expect(choices.first.items.map((item) => item.label), ['跟随默认', '自由旋转', '竖屏', '横屏', '反向竖屏']);
    expect(choices.last.label, '默认屏幕方向');
    expect(choices.last.value, MangaReaderOrientation.portrait);
    expect(choices.last.items.map((item) => item.label), ['自由旋转', '竖屏', '横屏', '反向竖屏']);

    for (final tab in ['模式', '通用', '滤镜与显示']) {
      await tester.tapWhenReady(find.text(tab));
      for (final width in [320.0, 360.0, 390.0, 411.0, 600.0, 720.0]) {
        for (final scale in [1.0, 1.3, 2.0]) {
          tester.view.physicalSize = Size(width, 640);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          await tester.pumpAndSettle();
          final reason = '$tab $width dp × $scale';
          expect(tester.takeException(), isNull, reason: reason);
          expect(find.text(tab).hitTestable(), findsOneWidget, reason: reason);
          final texts = find.descendant(of: find.byType(MangaSheet), matching: find.byType(Text));
          for (final element in texts.evaluate()) {
            final paragraph = element.findRenderObject();
            if (paragraph is! RenderParagraph || !paragraph.hasSize) continue;
            expect(paragraph.didExceedMaxLines, isFalse, reason: '$reason ${paragraph.text.toPlainText()}');
          }
        }
      }
    }
    await tester.tapWhenReady(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await sheet;
    expect(reader.book.viewerFlags, flags);
    expect(reader.preferences.toJson()['orientation'], 'lockedPortrait');
  });

  check('维护和存储在关闭自动备份时也共享保留份数，双向修改后均回读', (tester) async {
    final service = runtime.manga;
    Future<void> show(Widget page) async {
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: page));
      final row = find.text('保留份数');
      await tester.see(row);
      await tester.ensureVisible(row);
      await tester.pump();
      expect(find.text('备份间隔'), findsOneWidget);
    }

    Finder selectedCount(int n) => find.descendant(
      of: find.byWidgetPredicate((w) => w is MangaToolPage<Object> && !w.saving),
      matching: find.text('$n 份'),
    );

    await show(MangaMaintenancePage(service: service, runtime: runtime));
    await tester.tapWhenReady(find.text('4 份'));
    await tester.tapWhenReady(find.text('2 份'));
    await tester.see(selectedCount(2));
    expect((await tester.resolve(service.workspace.maintenancePreferences())).backupKeepCount, 2);

    await show(MangaStorageSettingsPage(runtime: runtime, service: service));
    await tester.see(selectedCount(2));
    await tester.tapWhenReady(find.text('保留份数'));
    await tester.tapWhenReady(find.text('5 份'));
    await tester.see(selectedCount(5));
    expect((await tester.resolve(service.workspace.maintenancePreferences())).backupKeepCount, 5);

    await show(MangaMaintenancePage(service: service, runtime: runtime));
    await tester.see(selectedCount(5));
  });

  check('iOS 解释系统截屏限制，不显示无效的防截屏策略选项', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: MangaSecuritySettingsPage(runtime: runtime, service: runtime.manga),
      ));
      await tester.see(find.text('iOS 不支持阻止系统截屏'));
      expect(find.text('防截屏策略'), findsNothing);
      expect(find.text('设置密码'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  check('默认防截屏跟随无痕模式，关闭后仍保护独立密码输入', (tester) async {
    final workspace = runtime.manga.workspace;
    await open(tester);
    await hub(tester);
    await tester.tapWhenReady(find.text('安全与隐私'));
    await tester.see(find.text('仅无痕与凭据页'));
    expect(display.owners, isEmpty);
    await tester.tapWhenReady(find.text('无痕模式'));
    await tester.until(() => selected(tester, '无痕模式') && display.owners.isNotEmpty, '无痕模式开启后应用保护');
    await tester.tapWhenReady(find.text('防截屏策略'));
    await tester.tapWhenReady(find.text('关闭'));
    await tester.until(() => display.owners.isEmpty, '切换策略后释放窗口保护');
    expect((await tester.resolve(workspace.readerPreferences())).incognito, isTrue);
    expect((await tester.resolve(workspace.moduleSettings())).secureScreenMode, MangaSecureScreenMode.off);
    await tester.tapWhenReady(find.text('设置密码'));
    await tester.see(find.text('设置新密码'));
    expect(display.owners, hasLength(1));
    await tester.binding.handlePopRoute();
    await tester.until(() => display.owners.isEmpty, '中途返回后释放密码页保护');
    expect(await tester.resolve(workspace.hasMangaPin()), isFalse);
  });

  check('全程防截屏先于书架，PIN 错误不挂载书架，切到后台再锁住已打开的设置页', (tester) async {
    final workspace = runtime.manga.workspace;
    await tester.resolve(workspace.saveModuleSettings(const MangaModuleSettings(
      secureScreenMode: MangaSecureScreenMode.always,
    )));
    await tester.resolve(workspace.setMangaPin('019276'));
    await open(tester);
    await tester.see(find.text('漫画已锁定'));
    expect(display.owners, hasLength(2));
    final library = find.byType(MangaLibraryView, skipOffstage: false);
    expect(library, findsNothing);
    await pin(tester, '0192');
    await tester.see(find.text('密码错误，请重试'));
    expect(library, findsNothing);
    await pin(tester, '019276');
    await tester.see(find.text('书架还是空的'));
    expect(display.owners, hasLength(1));
    final owner = display.owners.single;
    await hub(tester);
    await background(tester);
    await tester.see(find.text('漫画已锁定'));
    expect(find.text('安全与隐私').hitTestable(), findsNothing);
    await pin(tester, '019276');
    await tester.see(find.text('安全与隐私'));
    expect(display.owners.single, same(owner));
  });

  check('公开书单可以预览，点击查找时先解锁再加载图源和书名', (tester) async {
    const title = '合成星图';
    const localTitle = '$title续篇';
    await tester.resolve(runtime.manga.workspace.importImages(
      [File('test/fixtures/manga_native/page.png')], title: localTitle, chapterName: '第一话',
    ));
    await tester.resolve(runtime.manga.workspace.setMangaPin('57182'));
    final card = MangaReadingListShare(
      listTitle: '合成书单',
      items: const [MangaReadingListItem(title: title)],
      createdAt: DateTime.utc(2026, 1, 2),
    );
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaSharedListPage(runtime: runtime, card: card),
    ));
    expect(find.text(title), findsOneWidget);
    await tester.tapWhenReady(find.byTooltip('在全局搜源中查找'));
    await tester.see(find.text('漫画已锁定'));
    expect(find.byType(MangaGlobalSearchPage, skipOffstage: false), findsNothing);
    await pin(tester, '57182');
    await tester.see(find.byType(MangaGlobalSearchPage));
    await tester.see(find.text(title));
    await tester.see(find.text(localTitle));
    expect(find.text('已在书架'), findsOneWidget);
    await background(tester);
    await tester.see(find.text('漫画已锁定'));
    expect(find.text(title).hitTestable(), findsNothing);
    expect(find.text('已在书架').hitTestable(), findsNothing);
  });

  check('原作寻书必须先解锁，同名收藏直达详情，切后台继续受密码保护', (tester) async {
    const target = MangaBookTarget(initialQuery: '合成星图', bangumiBookId: 19);
    final workspace = runtime.manga.workspace;
    await tester.resolve(workspace.importImages(
      [File('test/fixtures/manga_native/page.png')], title: target.initialQuery, chapterName: '第一话',
    ));
    await tester.resolve(workspace.setMangaPin('57182'));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: runtime, target: target)));
    await tester.see(find.text('漫画已锁定'));
    expect(find.byType(MangaDetailPage, skipOffstage: false), findsNothing);
    expect(find.byType(MangaGlobalSearchPage, skipOffstage: false), findsNothing);
    await pin(tester, '57182');
    await tester.see(find.byType(MangaDetailPage));
    await tester.see(find.text('第一话'));
    expect(find.byType(MangaGlobalSearchPage), findsNothing);
    await background(tester);
    await tester.see(find.text('漫画已锁定'));
    expect(find.text('第一话').hitTestable(), findsNothing);
  });

  check('关联书名未命中时只预填全局搜源，手动搜索后才出现结果', (tester) async {
    const target = MangaBookTarget(initialQuery: '合成星图', bangumiBookId: 19);
    const sequel = '合成星图续篇';
    await tester.resolve(runtime.manga.workspace.importImages(
      [File('test/fixtures/manga_native/page.png')], title: sequel, chapterName: '第一话',
    ));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: runtime, target: target)));
    await tester.see(find.byType(MangaGlobalSearchPage));
    await tester.see(find.text(target.initialQuery));
    await tester.pumpAndSettle();
    expect(find.text(sequel), findsNothing);
    await tester.tapWhenReady(find.byTooltip('搜索'));
    await tester.see(find.text(sequel));
    expect(find.text('已在书架'), findsOneWidget);
  });

  check('二次确认设置四位 PIN，短暂切后台保留页面，达到一分钟后须再次解锁', (tester) async {
    final workspace = runtime.manga.workspace;
    await open(tester);
    await hub(tester);
    await tester.tapWhenReady(find.text('安全与隐私'));
    await tester.tapWhenReady(find.text('设置密码'));
    await tester.see(find.text('设置新密码'));
    expect(display.owners, isNotEmpty);
    await pin(tester, '4321', verify: false);
    await tester.see(find.text('再次输入新密码'));
    await pin(tester, '4320', verify: false);
    await tester.see(find.text('两次输入不一致，请重试'));
    expect(await tester.resolve(workspace.hasMangaPin()), isFalse);
    await pin(tester, '4321', verify: false);
    await tester.tapWhenReady(find.text('切后台自动锁定'));
    await tester.tapWhenReady(find.text('1 分钟'));
    await tester.see(find.text('1 分钟'));
    expect((await tester.resolve(workspace.moduleSettings())).lockTimeoutMinutes, 1);
    await background(tester);
    await tester.see(find.text('修改密码'));
    expect(find.byType(MangaPinLockView), findsNothing);
    await background(tester, elapsed: const Duration(minutes: 1));
    await tester.see(find.text('漫画已锁定'));
    await pin(tester, '4321');
    await tester.tapWhenReady(find.text('关闭密码锁'));
    await tester.see(find.text('验证当前密码'));
    await pin(tester, '4321');
    await tester.tapWhenReady(find.text('关闭'));
    await tester.see(find.text('设置密码'));
    expect(await tester.resolve(workspace.hasMangaPin()), isFalse);
    expect(display.owners, isEmpty);
  });

  for (final restore in [false, true]) {
    check('关闭密码锁二次确认跨过${restore ? '备份恢复' : '重新解锁'}后不再生效', (tester) async {
      final service = runtime.manga;
      await tester.resolve(service.workspace.setMangaPin('3297'));
      await open(tester);
      await tester.see(find.text('漫画已锁定'));
      await pin(tester, '3297');
      await hub(tester);
      await tester.tapWhenReady(find.text('安全与隐私'));
      await tester.tapWhenReady(find.text('关闭密码锁'));
      await tester.see(find.text('验证当前密码'));
      await pin(tester, '3297');
      await tester.see(find.text('关闭漫画密码锁？'));
      if (restore) {
        service.refresh(restored: true);
      } else {
        await background(tester);
        await tester.see(find.text('漫画已锁定'));
        await pin(tester, '3297');
      }
      await tester.tapWhenReady(find.text('关闭'));
      await tester.see(find.text('关闭密码锁'));
      expect(await tester.resolve(service.workspace.hasMangaPin()), isTrue);
      expect(service.mangaPinEnabled, isTrue);
    });
  }

  check('工具页单页滚动区贴顶排列，设置下拉菜单右缘对齐触发项', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaSyncPage(service: runtime.manga, runtime: runtime),
    ));
    await tester.see(find.text('尚未同步'));
    final appBarBottom = tester.getBottomLeft(find.byType(AppBar)).dy;
    final cardTop = tester.getTopLeft(find.text('尚未同步')).dy;
    expect(cardTop - appBarBottom, lessThan(80));

    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaSecuritySettingsPage(runtime: runtime, service: runtime.manga),
    ));
    await tester.see(find.text('防截屏策略'));
    await tester.tapWhenReady(find.text('防截屏策略'));
    await tester.see(find.text('漫画全程开启'));
    final menuRect = tester.getRect(find.byType(CampusOverlayGlass).last);
    final screenWidth = tester.getSize(find.byType(Scaffold)).width;
    expect(menuRect.right, greaterThan(screenWidth - 48));
    expect(menuRect.left, greaterThan(24));
  });
}
