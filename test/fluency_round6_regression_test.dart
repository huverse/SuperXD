import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/application/quick_nav.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/painting.dart';
import 'package:superxd/domain/quick_nav.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/sync_record.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/local/quick_nav_memory.dart';
import 'package:superxd/page/legal_page.dart';
import 'package:superxd/page/painting_splash.dart';
import 'package:superxd/page/schedule_editor_page.dart';
import 'package:superxd/page/schedule_page.dart';
import 'package:superxd/page/side_drawer.dart';
import 'package:superxd/page/splash_signature.dart';
import 'package:superxd/playground/playground_catalog.dart';
import 'package:superxd/playground/playground_page.dart';
import 'package:superxd/playground/playground_store.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_fog_scroll.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/toolbox/short_video/short_video_page.dart';
import 'package:superxd/toolbox/short_video/short_video_store.dart';
import 'package:superxd/toolbox/toolbox_store.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';
import 'toolbox_test_support.dart';

void main() {
  testWidgets(
    '今天页侧边栏在签名手写中途推入 GoRouter 子页面时，首帧立即停笔、关顶雾并跨建路由帧冻结最近列表',
    (tester) async {
      final fixtures = pageFixtures();
      final session = AppSession(
        FixtureAccounts(
          FixtureCampusGateway(readText: (name) async => fixtures[name]!),
          signedIn: true,
        ),
      );
      await session.restore();
      final nav = QuickNav(
        memory: FileQuickNavMemory.memory(
          const QuickNavPrefs(recent: ['/grades', '/academic']),
        ),
      );
      final display = DisplaySettings.memory();
      await display.setGlassMode('full');
      await tester.pumpWidget(
        SuperXdApp(
          session: session,
          backgroundPhase: .18,
          services: AppServices(display: display, quickNav: nav),
        ),
      );
      await tester.pumpAndSettle();

      // 首次打开侧栏：以小步有上限推进，直到侧栏越过 85% 起笔门槛且签名进入落笔中段（> 0.15），
      // 不依赖固定两步时长，避免宿主调度慢导致首帧时钟补偿扣减后尚未起笔。
      await tester.tap(find.byTooltip('侧栏'));
      await tester.pump();

      SplashSignaturePainter signaturePainter() => tester
          .widgetList<CustomPaint>(
            find.descendant(
              of: find.byType(SideDrawerPanel),
              matching: find.byType(CustomPaint),
            ),
          )
          .map((paint) => paint.painter)
          .whereType<SplashSignaturePainter>()
          .single;

      for (var step = 0; step < 60 && signaturePainter().progress <= .15; step++) {
        await tester.pump(const Duration(milliseconds: 24));
      }

      final midStrokeProgress = signaturePainter().progress;
      expect(midStrokeProgress, greaterThan(.1));
      expect(midStrokeProgress, lessThan(.9));

      // 在「最近」区域第一项仍是「成绩」；此时点击推入声明式 GoRouter 路由「学业」。
      final targetItem = find.descendant(
        of: find.byType(SideDrawerPanel),
        matching: find.text('学业'),
      );
      expect(targetItem, findsOneWidget);
      final gradesBeforeTap = tester.getTopLeft(
        find.descendant(
          of: find.byType(SideDrawerPanel),
          matching: find.text('成绩'),
        ),
      );

      await tester.tap(targetItem);
      // 第 0 帧：GoRouter 正在挂载目标页，_covering 尚未就绪，但 _launching 已锁住最近列表且停掉签名动画。
      await tester.pump();
      final progressAtLaunch = signaturePainter().progress;
      final gradesFrame0 = tester.getTopLeft(
        find.descendant(
          of: find.byType(SideDrawerPanel),
          matching: find.text('成绩'),
        ),
      );
      expect(
        gradesFrame0.dy,
        gradesBeforeTap.dy,
        reason: '推入 GoRouter 页面首帧最近列表保持冻结不重排，避免与冷进页抢占主线程',
      );

      await tester.pump(const Duration(milliseconds: 80));
      final drawerFog = tester.widget<CampusFogScroll>(
        find
            .descendant(
              of: find.byType(SideDrawerPanel),
              matching: find.byType(CampusFogScroll),
            )
            .first,
      );
      expect(drawerFog.blur, isFalse);
      expect(
        signaturePainter().progress,
        progressAtLaunch,
        reason: '360ms 页面滑入期间左上角签名立即停笔，不再每帧提取贝塞尔子路径刷新纹理',
      );

      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      display.dispose();
      session.dispose();
    },
  );

  testWidgets(
    '课程管理页长课表改为懒加载且旁路静止裁剪层，热缓存命中时转场中途读库完成不触发二次重绘，路由诊断记实名',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(391, 852));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final logs = <String>[];
      final prevLog = campusLog;
      final prevDiag = campusDiagnostics;
      campusLog = logs.add;
      campusDiagnostics = true;
      addTearDown(() {
        campusLog = prevLog;
        campusDiagnostics = prevDiag;
      });

      final fixtures = {
        for (final name in [
          'schedule.json',
          'grades.json',
          'bells.json',
          'grades.empty.json',
          'bells.empty.json',
        ])
          name: File('assets/fixtures/$name').readAsStringSync(),
      };
      final manyCourses = [
        for (var i = 0; i < 24; i++)
          CourseRecord(
            localId: 'course_$i',
            courseCode: 'CS${100 + i}',
            courseName: '合成专业课程第${(i + 1).toString().padLeft(2, '0')}门',
            sectionId: '01',
            teacherName: '合成教师${(i % 6) + 1}',
            credit: 2,
            meetings: [
              CourseMeeting(
                weekday: (i ~/ 4) + 1,
                periodStart: ((i % 4) * 2) + 1,
                periodEnd: ((i % 4) * 2) + 2,
                weeks: const [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16],
                place: '合成教学楼${(i % 4) + 1}0${(i % 5) + 1}',
              ),
            ],
          ),
      ];
      final gateway = _WarmDelayedScheduleGateway(
        readText: (name) async => fixtures[name]!,
        courses: manyCourses,
        readDelay: const Duration(milliseconds: 40),
      );
      await tester.runAsync(gateway.prime);

      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: SchedulePage(gateway: gateway),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)),
      );
      await tester.pumpAndSettle();

      // 从课表页点「管理课程」推入 ScheduleEditorPage。
      await tester.tap(find.byTooltip('管理课程'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(logs, contains('[Route] action=push page=ScheduleEditorPage'));

      // 首帧依靠 peekSchedule + peekBells 同步直出，且 26 门课只按需挂载视口可见的少量卡片。
      expect(
        find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.text('合成专业课程第01门'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.text('合成专业课程第24门'),
        ),
        findsNothing,
        reason: '视口外的远端课程卡片懒加载不提前构建',
      );
      final sliverList = tester.renderObject<RenderSliverList>(
        find
            .descendant(
              of: find.byType(ScheduleEditorPage),
              matching: find.byType(SliverList),
            )
            .last,
      );
      var mountedCards = 0;
      for (
        RenderBox? child = sliverList.firstChild;
        child != null;
        child = sliverList.childAfter(child)
      ) {
        mountedCards++;
      }
      expect(mountedCards, lessThanOrEqualTo(9), reason: '首帧只构建屏内可见课程卡，不再一口气排完 26 张卡');

      // 静止态条目不挂 SizeTransition / FadeTransition，课程卡本身不挂 ClipRRectLayer。
      expect(
        find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.byType(SizeTransition),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
      final firstCardSurface = tester.widget<CampusSurface>(
        find
            .descendant(
              of: find.byType(ScheduleEditorPage),
              matching: find.byType(CampusSurface),
            )
            .first,
      );
      expect(firstCardSurface.clipBehavior, Clip.none);

      // 推进到转场第 60ms（异步 readSchedule/readBells 40ms 已返回且内容与热缓存一致）：卡片子树不应被重新标脏重排。
      final firstCardRender = tester.renderObject(
        find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.text('合成专业课程第01门'),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(gateway.readScheduleCalls, greaterThanOrEqualTo(1));
      expect(
        firstCardRender.debugNeedsLayout,
        isFalse,
        reason: '热缓存与异步读库一致时跳过转场中途冗余 setState',
      );

      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'CampusAnimatedColumn 与 CampusAnimatedSliverList 静止态零过渡包装层，增删时平滑展开收起并在落定后卸掉图层',
    (tester) async {
      var items = ['甲', '乙', '丙'];
      late StateSetter rebuild;
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: CampusMotion(
            child: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  rebuild = setState;
                  return CustomScrollView(
                    slivers: [
                      SliverToBoxAdapter(
                        child: CampusAnimatedColumn(
                          children: [
                            for (final item in items)
                              SizedBox(
                                key: ValueKey('col-$item'),
                                height: 40,
                                child: Text('列-$item'),
                              ),
                          ],
                        ),
                      ),
                      CampusAnimatedSliverList<String>(
                        items: items,
                        keyOf: (item) => ValueKey('sliver-$item'),
                        itemBuilder: (context, item, index, count) => SizedBox(
                          height: 40,
                          child: Text('片-$item'),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(SizeTransition), findsNothing, reason: '初次静止渲染零 SizeTransition');
      expect(find.byType(FadeTransition), findsNothing, reason: '初次静止渲染零 FadeTransition');
      expect(tester.layers.whereType<OpacityLayer>(), isEmpty, reason: '初次静止渲染零 OpacityLayer');

      // 插入一项、删除一项：渲染层按进度裁剪与淡入淡出，且不破坏子树身份。
      rebuild(() => items = ['甲', '丁', '丙']);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.layers.whereType<OpacityLayer>(), isNotEmpty, reason: '增删过渡期渲染层推入 OpacityLayer');
      expect(find.text('列-乙'), findsOneWidget, reason: '删除项在过渡期内收起淡出');
      expect(find.text('列-丁'), findsOneWidget, reason: '新增项在过渡期内展开淡入');
      expect(tester.getSize(find.ancestor(of: find.text('列-丁'), matching: find.byType(KeyedSubtree)).first).height, inExclusiveRange(0, 40));

      await tester.pumpAndSettle();
      expect(find.text('列-乙'), findsNothing);
      expect(find.text('片-乙'), findsNothing);
      expect(find.text('列-丁'), findsOneWidget);
      expect(find.text('片-丁'), findsOneWidget);
      expect(
        tester.layers.whereType<OpacityLayer>(),
        isEmpty,
        reason: '增删动画落定后渲染层立即释掉 OpacityLayer',
      );
      expect(find.byType(SizeTransition), findsNothing);
      expect(find.byType(FadeTransition), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    '90Hz 高刷屏下 CampusFirstFrameVsync 精准补偿约 20ms 的单帧超预算卡顿，且 GPU 管线与字形图集预热零异常',
    (tester) async {
      tester.view.display.refreshRate = 90;
      addTearDown(tester.view.display.resetRefreshRate);

      late NavigatorState navigator;
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Builder(
            builder: (context) {
              navigator = Navigator.of(context);
              return const Scaffold(body: Text('首页'));
            },
          ),
        ),
      );

      var fakeWallMicros = 0;
      final vsync = CampusFirstFrameVsync(
        navigator,
        monotonicMicros: () => fakeWallMicros,
      );
      final controller = AnimationController(
        duration: const Duration(milliseconds: 360),
        vsync: vsync,
      );

      unawaited(controller.forward());
      await tester.pump();
      // 首拍（t=0）就绪后，用注入的单调时钟确定性模拟 22ms 主线程构建/光栅卡顿（不依赖宿主机真实 sleep 抖动）：
      // 90Hz 下 22ms 慢帧被压缩为约 11.1ms 单帧步进，随后正常 11ms 帧不再被误扣。
      fakeWallMicros += 22000;
      await tester.pump(const Duration(milliseconds: 22));
      final afterStall = controller.value;
      expect(
        afterStall,
        lessThan(14 / 360),
        reason: '90Hz 下 22ms 慢帧被收窄为约 11.1ms 单帧步进，不直接跳过两帧滑入行程',
      );
      fakeWallMicros += 11000;
      await tester.pump(const Duration(milliseconds: 11));
      expect(
        controller.value - afterStall,
        closeTo(11 / 360, 0.004),
        reason: '正常 11ms 帧不应被时钟补偿误扣',
      );

      await tester.runAsync(() async {
        await warmCampusGlassPipelines();
        await warmCampusTextAtlas(
          fontFamily: 'Maple Mono NF CN',
          devicePixelRatio: 3.38,
          textScaler: const TextScaler.linear(0.85),
          samples: const ['视频解析', '最近解析', '管理课程'],
        );
      });
      expect(tester.takeException(), isNull);
      controller.dispose();
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'ShortVideoStore 冷打开未超上限且无过期项时跳过写事务，过期项仍正常清理；ShortVideoPage 最近解析走懒加载分组卡',
    (tester) async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final tempDir = Directory.systemTemp.createTempSync('sv_store_r6_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final legacyPath = path.join(tempDir.path, 'toolbox.db');
      final storePath = path.join(tempDir.path, 'short_video.db');

      int? dataVersion;
      await tester.runAsync(() async {
        final legacy = await ToolboxStore.open(legacyPath);
        final first = await ShortVideoStore.open(storePath, legacy: legacy);
        for (var i = 0; i < 5; i++) {
          await first.addHistory(
            id: 'h_$i',
            sourceUrl: Uri.parse('https://example.com/v/$i'),
            providerId: 'svparse',
            title: '近期合成作品标题 $i',
            kind: 'video',
          );
        }
        await first.close();

        final probe = await databaseFactory.openDatabase(
          storePath,
          options: OpenDatabaseOptions(readOnly: true),
        );
        final before =
            (await probe.rawQuery('PRAGMA data_version')).single['data_version']
                as int;
        final reopened = await ShortVideoStore.open(storePath, legacy: legacy);
        final after =
            (await probe.rawQuery('PRAGMA data_version')).single['data_version']
                as int;
        dataVersion = after - before;
        expect(reopened.recentHistory, hasLength(5));
        await reopened.close();
        await probe.close();
        await legacy.close();
      });
      expect(
        dataVersion,
        0,
        reason: '未超 80 条且无 30 天过期记录时，冷打开零 DELETE 写事务',
      );

      final fixture = ToolboxFixture();
      await tester.runAsync(() async {
        await fixture.initialize();
        for (var i = 0; i < 5; i++) {
          await fixture.shortVideo.store.addHistory(
            id: 'item_$i',
            sourceUrl: Uri.parse('https://example.com/item/$i'),
            providerId: 'svparse',
            title: '最近解析合成条目 $i',
            kind: 'video',
          );
        }
      });
      addTearDown(() => tester.runAsync(fixture.close));

      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: ShortVideoPage(runtime: fixture.runtime),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(ShortVideoPage),
          matching: find.byType(CampusSliverCard),
        ),
        findsOneWidget,
        reason: '最近解析列表走按需构建的 CampusSliverCard，不再包在整卡 Clip.antiAlias 的 Column 中',
      );
      expect(find.text('最近解析合成条目 4'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    '开屏画作书写期间（尤其首笔 S 回勾段）零预热抢占且画作入场省去第二层整屏 Opacity 图层，退场后分帧微切片收尾无残留计时器',
    (tester) async {
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      const painting = Painting(
        id: 'test-river',
        title: '合成河畔',
        note: '测试画作',
        asset: 'assets/paintings/test.jpg',
        width: 100,
        height: 100,
        focus: .5,
        sky: 0xFFD8E4EE,
        horizon: [0xFFC8D8E6, 0xFFD4E0EA],
      );
      final fixtures = pageFixtures();
      final session = AppSession(
        FixtureAccounts(
          FixtureCampusGateway(readText: (name) async => fixtures[name]!),
          signedIn: true,
        ),
      );
      await session.restore();
      final splashGone = ValueNotifier(false);

      await tester.pumpWidget(
        PaintingSplash(
          painting: painting,
          image: MemoryImage(png),
          ready: Future<void>.value(),
          shown: Future<void>.value(),
          onGone: () => splashGone.value = true,
          child: SuperXdApp(
            session: session,
            backgroundPhase: .18,
            splashGone: splashGone,
          ),
        ),
      );
      // 推进到开屏第 360ms（起笔后 260ms：正是首笔 S 底部向左上拐弯段，同时 _entry 仍在浮起 rise < 1）。
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 260));
      expect(splashGone.value, isFalse);

      // 开屏子树在入场期只保留最外层退场溶解那 1 个 Opacity（此时 opacity == 1 不建层），画作入场透明度直接乘进画笔，不再叠第二层整屏 Opacity saveLayer。
      final splashOpacities = tester.widgetList<Opacity>(
        find.descendant(
          of: find.byType(PaintingSplash),
          matching: find.byType(Opacity),
        ),
      );
      expect(
        splashOpacities,
        hasLength(1),
        reason: '画作入场期间不应在 ShaderMask 外再包一层整屏 Opacity saveLayer',
      );

      // 让开屏完整写完（2000ms）并溶解退场（+600ms），触发 splashGone = true。
      await tester.pump(const Duration(milliseconds: 1700));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(splashGone.value, isTrue);

      // 退场后推进 400ms，让 24ms 步进的 11 拍微切片预热队列全部跑完并自然收尾，无残留 Timer。
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      session.dispose();
    },
  );

  testWidgets(
    '游乐场首页按需构建可见游戏卡，课表天视图不预挂载竖排月份栏，法务长文支持空闲预展开',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(391, 852));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      expect(warmLegalTiles(), greaterThan(10));

      final store = PlaygroundStore.memory();
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: PlaygroundPage(
            store: store,
            games: playgroundCatalog,
            groups: playgroundGroups,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final renderedCards = tester
          .widgetList<CampusSurface>(
            find.descendant(
              of: find.byType(PlaygroundPage),
              matching: find.byType(CampusSurface),
            ),
          )
          .length;
      expect(
        renderedCards,
        lessThan(playgroundCatalog.length),
        reason: '游乐场首页按需虚拟化渲染，不在滑入首帧全量构建并光栅化全部 17 张游戏卡',
      );

      final gateway = _WarmDelayedScheduleGateway(
        readText: (name) async => File('assets/fixtures/$name').readAsStringSync(),
        courses: [
          CourseRecord(
            localId: 'course_0',
            courseCode: 'CS100',
            courseName: '数据结构',
            sectionId: '01',
            teacherName: '教师甲',
            credit: 2,
            meetings: [
              CourseMeeting(
                weekday: 1,
                periodStart: 1,
                periodEnd: 2,
                place: '教学楼101',
                weeks: const [1, 2, 3, 4],
              ),
            ],
          ),
        ],
        readDelay: Duration.zero,
      );
      await tester.runAsync(gateway.prime);
      // 方块测试字体较宽，给足宽度命中竖排左侧栏分支（真机 391dp Maple 字体即走此分支）。
      await tester.binding.setSurfaceSize(const Size(520, 852));
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: SchedulePage(gateway: gateway),
        ),
      );
      await tester.pumpAndSettle();
      // 391dp 默认字号天视图下不挂载竖排月份周次列表，切到学期视图才挂载并平滑展开。
      expect(find.text('9月'), findsNothing);
      await tester.tap(find.text('学期'));
      await tester.pumpAndSettle();
      expect(find.text('9月'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    '样式或字体参数变化而宽度与 TextScaler 不变时，课表顶栏/月周栏与游乐场列数与新建页完全一致',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(391, 852));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final fixtures = {
        for (final name in [
          'schedule.json',
          'grades.json',
          'bells.json',
          'grades.empty.json',
          'bells.empty.json',
        ])
          name: File('assets/fixtures/$name').readAsStringSync(),
      };
      final gateway = _WarmDelayedScheduleGateway(
        readText: (name) async => fixtures[name]!,
        courses: [
          CourseRecord(
            localId: 'course_style_1',
            courseCode: 'CS101',
            courseName: '样式失效回归课',
            sectionId: '01',
            teacherName: '教师',
            credit: 2,
            meetings: [
              CourseMeeting(
                weekday: 1,
                periodStart: 1,
                periodEnd: 2,
                weeks: const [1, 2, 3, 4],
                place: '101',
              ),
            ],
          ),
        ],
        readDelay: Duration.zero,
      );
      await tester.runAsync(gateway.prime);

      final titleSpacing = ValueNotifier<double>(0.0);
      addTearDown(titleSpacing.dispose);
      Widget buildScheduleApp(Key key) => ValueListenableBuilder<double>(
        valueListenable: titleSpacing,
        builder: (context, spacing, _) {
          final base = campusTheme();
          return MaterialApp(
            theme: base.copyWith(
              textTheme: base.textTheme.copyWith(
                titleLarge: base.textTheme.titleLarge?.copyWith(letterSpacing: spacing),
              ),
            ),
            home: SchedulePage(key: key, gateway: gateway),
          );
        },
      );

      await tester.pumpWidget(buildScheduleApp(const ValueKey('warm-schedule')));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextButton, '今天'), findsOneWidget);

      // 保持屏宽与 TextScaler 恒定，仅放大有效标题字距跨越折叠阈值：已挂载课表页应立即切为图标按钮，与新建页一致。
      titleSpacing.value = 60.0;
      await tester.pumpAndSettle();
      final warmedTodayLabels = find.text('今天').evaluate().length;
      await tester.pumpWidget(buildScheduleApp(const ValueKey('fresh-schedule')));
      await tester.pumpAndSettle();
      final freshTodayLabels = find.text('今天').evaluate().length;
      expect(warmedTodayLabels, freshTodayLabels);
      expect(warmedTodayLabels, 0);

      // 游乐场在恒定宽度（900dp）与恒定 TextScaler 下，仅改变有效 DefaultTextStyle 字距也应从双列立即切回单列。
      await tester.binding.setSurfaceSize(const Size(900, 852));
      final bodySpacing = ValueNotifier<double>(0.0);
      addTearDown(bodySpacing.dispose);
      final store = PlaygroundStore.memory();
      Widget buildPlaygroundApp(Key key) => ValueListenableBuilder<double>(
        valueListenable: bodySpacing,
        builder: (context, spacing, _) {
          final base = campusTheme();
          return MaterialApp(
            theme: base.copyWith(
              textTheme: base.textTheme.copyWith(
                bodyMedium: base.textTheme.bodyMedium?.copyWith(letterSpacing: spacing),
              ),
            ),
            home: PlaygroundPage(
              key: key,
              store: store,
              games: playgroundCatalog,
              groups: playgroundGroups,
            ),
          );
        },
      );
      await tester.pumpWidget(buildPlaygroundApp(const ValueKey('warm-play')));
      await tester.pumpAndSettle();
      expect(find.byType(IntrinsicHeight), findsWidgets, reason: '900dp 标准字距应排双列');

      bodySpacing.value = 30.0;
      await tester.pumpAndSettle();
      final warmedTwoCol = find.byType(IntrinsicHeight).evaluate().length;
      await tester.pumpWidget(buildPlaygroundApp(const ValueKey('fresh-play')));
      await tester.pumpAndSettle();
      final freshTwoCol = find.byType(IntrinsicHeight).evaluate().length;
      expect(warmedTwoCol, freshTwoCol);
      expect(warmedTwoCol, 0, reason: '放大字距后已挂载游乐场页应与新建页一致切为单列');

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'CampusFirstFrameVsync 在前向累计扣时后于构建期反向启动不会传入负 elapsed',
    (tester) async {
      var nowMicros = 0;
      late AnimationController controller;
      final recorded = <Duration>[];
      var reverseInBuild = false;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => _VsyncHost(
              monotonicMicros: () => nowMicros,
              onController: (c) => controller = c,
              triggerReverseInBuild: reverseInBuild,
              onTickValue: (d) => recorded.add(d),
            ),
          ),
        ),
      );

      // 模拟 forward 首帧遭遇真实 150ms 卡顿，使 _FirstFrameClock 累计大额 _skipped。
      unawaited(controller.forward());
      await tester.pump();
      nowMicros += 150000;
      await tester.pump(const Duration(milliseconds: 200));
      nowMicros += 16000;
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.isCompleted, isTrue);

      // 模拟 Navigator.didUpdateWidget 在 persistentCallbacks 构建期调用 reverse()：
      // Ticker._startTime 立即锁定当帧时间戳，次帧回调 elapsed > 0 时必须识别为新轮次、不出现负 elapsed。
      reverseInBuild = true;
      await tester.pumpWidget(
        MaterialApp(
          home: _VsyncHost(
            monotonicMicros: () => nowMicros,
            onController: (c) => controller = c,
            triggerReverseInBuild: true,
            onTickValue: (d) => recorded.add(d),
          ),
        ),
      );
      nowMicros += 16000;
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(controller.isDismissed, isTrue);
      expect(recorded.every((d) => !d.isNegative), isTrue);
    },
  );

  testWidgets(
    '课表页热直出后异步读回同内容拷贝不销毁 PageController，且管理课程返回第 0 帧不触发课表页整页重建',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(391, 852));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final fixtures = {
        for (final name in [
          'schedule.json',
          'grades.json',
          'bells.json',
          'grades.empty.json',
          'bells.empty.json',
        ])
          name: File('assets/fixtures/$name').readAsStringSync(),
      };
      final gateway = _WarmDelayedScheduleGateway(
        readText: (name) async => fixtures[name]!,
        courses: [
          CourseRecord(
            localId: 'course_pop_1',
            courseCode: 'CS201',
            courseName: '热直出回归课',
            sectionId: '01',
            teacherName: '教师甲',
            credit: 2,
            meetings: [
              CourseMeeting(
                weekday: 1,
                periodStart: 1,
                periodEnd: 2,
                weeks: const [1, 2, 3, 4, 5, 6, 7, 8],
                place: '教学楼A101',
              ),
            ],
          ),
        ],
        readDelay: Duration.zero,
      );
      await tester.runAsync(gateway.prime);

      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: const Scaffold(body: Text('root')),
        ),
      );
      await tester.pumpAndSettle();

      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(nav.push(CampusPageRoute<void>(name: 'SchedulePage', builder: (_) => SchedulePage(gateway: gateway))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final pageViewBefore = tester.widget<PageView>(find.byType(PageView));
      final controllerBefore = pageViewBefore.controller;

      // 推入落定后 _load() 异步读库返回新 List 拷贝，因内容与版本一致不得替换 PageController。
      await tester.pumpAndSettle();
      final pageViewAfter = tester.widget<PageView>(find.byType(PageView));
      expect(identical(pageViewAfter.controller, controllerBefore), isTrue);

      // 打开「管理课程」后触发 changedExternalState（模拟 GoRouter 系统返回重绘 Navigator）再返回：
      // 第 0 帧不得触发下层 SchedulePage 或正在退出的命令式 ScheduleEditorPage 整页重建。
      await tester.tap(find.byTooltip('管理课程'));
      await tester.pumpAndSettle();

      final editorRoute = peekCampusModalRoute(tester.element(find.byType(ScheduleEditorPage)))!;
      var scheduleRebuiltOnPop = false;
      var editorRebuiltOnPop = false;
      final prevRebuild = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
        if (element.widget is SchedulePage) scheduleRebuiltOnPop = true;
        if (element.widget is ScheduleEditorPage) editorRebuiltOnPop = true;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = prevRebuild);
      editorRoute.changedExternalState();
      nav.pop();
      await tester.pump();
      debugOnRebuildDirtyWidget = prevRebuild;

      expect(scheduleRebuiltOnPop, isFalse, reason: 'waitForCampusRouteSettle 不应把 SchedulePage 永久绑定到 ModalRoute');
      expect(editorRebuiltOnPop, isFalse, reason: 'CampusPageRoute 缓存根组件后 changedExternalState + pop 不应重建退出页');
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );
}

class _VsyncHost extends StatefulWidget {
  const _VsyncHost({
    required this.monotonicMicros,
    required this.onController,
    required this.triggerReverseInBuild,
    required this.onTickValue,
  });
  final int Function() monotonicMicros;
  final ValueChanged<AnimationController> onController;
  final bool triggerReverseInBuild;
  final ValueChanged<Duration> onTickValue;

  @override
  State<_VsyncHost> createState() => _VsyncHostState();
}

class _VsyncHostState extends State<_VsyncHost> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: CampusFirstFrameVsync(
      this,
      guardOnstageFrames: 6,
      monotonicMicros: widget.monotonicMicros,
    ),
    duration: const Duration(milliseconds: 300),
  )..addListener(() {
      final elapsed = _controller.lastElapsedDuration;
      if (elapsed != null) widget.onTickValue(elapsed);
    });
  bool _reversed = false;

  @override
  void initState() {
    super.initState();
    widget.onController(_controller);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.triggerReverseInBuild && !_reversed) {
      _reversed = true;
      unawaited(_controller.reverse());
    }
    return const SizedBox.shrink();
  }
}

class _WarmDelayedScheduleGateway extends FixtureCampusGateway
    implements WarmCampusGateway {
  _WarmDelayedScheduleGateway({
    required super.readText,
    required this.courses,
    required this.readDelay,
  });

  late TermRef term;
  final List<CourseRecord> courses;
  final Duration readDelay;
  ScheduleView? _warmSchedule;
  BellsView? _warmBells;
  int readScheduleCalls = 0;

  Future<void> prime() async {
    await restoreSession();
    term = (await listTerms()).data!.first;
    await saveScheduleRevision(
      term,
      courses,
      '预置26门合成课',
      expectedRevisionId: null,
    );
    await setTermStart(term, '2025-09-01');
    _warmSchedule = (await super.readSchedule(ScheduleScope.term(term))).data;
    _warmBells = (await super.readBells(term)).data;
  }

  @override
  List<TermRef>? peekTerms() => [term];

  @override
  ScheduleView? peekSchedule(ScheduleScope scope) =>
      scope.kind == 'term' && scope.term.key == term.key ? _warmSchedule : null;

  @override
  BellsView? peekBells(TermRef target) =>
      target.key == term.key ? _warmBells : null;

  @override
  ({GradesView view, String fetchedAt})? peekGrades(TermRef term) => null;

  @override
  List<GradeTermOverview>? peekGradeYear(String year) => null;

  @override
  (bool, SyncRecord?) peekLatestSyncRecord() => (false, null);

  @override
  Future<GatewayResult<SyncRecord?>> readLatestSyncRecord() async {
    final all = await readSyncRecords();
    return GatewayResult(
      ok: all.ok,
      source: all.source,
      fetchedAt: all.fetchedAt,
      error: all.error,
      needsInput: all.needsInput,
      data: all.data?.firstOrNull,
    );
  }

  @override
  Future<GatewayResult<ScheduleView>> readSchedule(ScheduleScope scope) async {
    readScheduleCalls++;
    await Future<void>.delayed(readDelay);
    return super.readSchedule(scope);
  }

  @override
  Future<GatewayResult<BellsView>> readBells(TermRef target) async {
    await Future<void>.delayed(readDelay);
    return super.readBells(target);
  }
}
