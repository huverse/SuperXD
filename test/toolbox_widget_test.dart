import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/toolbox/download/channel_file_publisher.dart';
import 'package:superxd/toolbox/download/download_status.dart';
import 'package:superxd/toolbox/download/downloads_page.dart';
import 'package:superxd/toolbox/short_video/media_json.dart';
import 'package:superxd/toolbox/short_video/parse_history_page.dart';
import 'package:superxd/toolbox/short_video/short_video_page.dart';
import 'package:superxd/toolbox/toolbox_page.dart';
import 'package:superxd/toolbox/toolbox_module.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';
import 'package:superxd/toolbox/short_video/media_resource.dart';
import 'package:superxd/toolbox/short_video/parse_result.dart';
import 'package:superxd/toolbox/short_video/media_result_page.dart';

import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

// 等到正好一个：推入页面的转场期间新旧两页都在屏上，会先找到两个。转场计时会扣掉首帧到次帧的真实耗时
// （theme 的 CampusFirstFrameVsync），机器忙时两次 pump 之间真实时间超过 50ms，推进的假时间走完了转场还没完
// （10-31 全量里红过两次：下载管理页推入到 0.947，结果页与下载管理页各找到一个「等待下载」）。
Future<void> waitForWidget(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 100 && finder.evaluate().length != 1; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(finder, findsOneWidget);
}

// 界面先于入队出现；等点击发起的入队在测试时钟里跑完再推送传输事件，避免锁被挂起的调度占住。
// 上限只在失败时用满；CI 慢磁盘上 100 次（约 1 秒）曾不够。
Future<void> waitUntil(WidgetTester tester, bool Function() done) async {
  for (var attempt = 0; attempt < 1000 && !done(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(done(), isTrue);
}

// 记录打开与清除次数的工具服务，测框架的服务生命周期。
class _CountingService implements ToolboxService {
  var cleared = false;
  var closed = false;
  @override
  Future<void> close() async => closed = true;
  @override
  Future<void> clearData() async => cleared = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ToolboxFixture fixture;
  setUp(() async {
    fixture = ToolboxFixture();
    await fixture.initialize();
  });
  tearDown(() async {
    await fixture.close();
  });

  test('清除数据：服务自己清、撤掉按工具 id 记的同意，下次取用重新打开一份；打开失败不留缓存，重试能再打开', () async {
    final opened = <_CountingService>[];
    var failNext = true;
    Future<ToolboxService> open(ToolboxServiceContext context) async {
      if (failNext) {
        failNext = false;
        throw const ToolboxException('打开失败');
      }
      final service = _CountingService();
      opened.add(service);
      return service;
    }

    final runtime = ToolboxRuntime.testing(
      catalog: (_) => [ToolboxModule(id: 'counting', name: '计数工具', icon: CampusIcons.toolbox, builder: (_) => const SizedBox(), openService: open)],
      store: fixture.store,
      downloads: fixture.manager,
      base: fixture.directory,
    );
    // 第一次打开失败：不把失败的结果缓存住，再取一次就真的重新打开。
    await expectLater(runtime.service<ToolboxService>('counting'), throwsA(isA<ToolboxException>()));
    final first = await runtime.service<_CountingService>('counting');
    expect(identical(await runtime.service<_CountingService>('counting'), first), isTrue);

    await fixture.store.grantConsent('counting', 'v1');
    await fixture.store.grantConsent('other', 'v1');
    await runtime.clearData('counting');
    expect(first.cleared, isTrue);
    expect(await fixture.store.consent('counting', 'v1'), isFalse);
    expect(await fixture.store.consent('other', 'v1'), isTrue, reason: '只撤本工具的同意');
    final reopened = await runtime.service<_CountingService>('counting');
    expect(identical(reopened, first), isFalse);
    expect(opened, hasLength(2));
  });

  testWidgets('首页卡片只在下载中显示进度条，保存失败待重试时不挂一条满格的线', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ToolboxPage(runtime: fixture.runtime)));
    await tester.pumpAndSettle();
    late String id;
    await tester.runAsync(() async => id = await fixture.downloadVideo());
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    fixture.publisher.fail = true;
    await tester.runAsync(() => fixture.finish(id, ToolboxFixture.mp4));
    // 下载完先进不带错误的待保存、再导出失败，要等到真的失败。
    await waitUntil(tester, () => fixture.manager.byId(id)!.saveFailed);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('结果页在视频下面写来源给的画质、大小、时长与分辨率，没给的那项不占行', (tester) async {
    final result = ParseResult(
      sourceUrl: Uri.parse('https://example.com/detail'),
      providerId: 'bugpk',
      title: '带画质的视频',
      author: '',
      resources: [
        MediaResource(id: 'video', kind: MediaKind.video, url: Uri.parse('https://cdn.example.com/a.mp4'), label: '视频', quality: '原画', bytes: 1238455, duration: const Duration(milliseconds: 12736), width: 1080, height: 1920),
        MediaResource(id: 'backup_0', kind: MediaKind.video, url: Uri.parse('https://cdn.example.com/b.mp4'), label: '备用1'),
      ],
    );
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MediaResultPage(service: fixture.shortVideo, runtime: fixture.runtime, outcome: ParseOutcome(result, attempts: const []))));
    await tester.pump(const Duration(milliseconds: 300));
    expect(findDotted('原画 · 1.2 MB · 0:13 · 1080×1920'), findsOneWidget);
    expect(find.textContaining(' MB'), findsOneWidget, reason: '备用那项来源没给信息，不多一行');
    await tester.pumpWidget(const SizedBox());
  });

  test('原生导出失败时记下错误码与系统错误号再抛给下载管理', () async {
    const channel = MethodChannel('superxd/toolbox_files');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code: 'SAVE_FAILED', message: '保存失败，请重试', details: 'PHPhotosErrorDomain 3302'));
    final previousLog = campusLog;
    final logs = <String>[];
    campusLog = logs.add;
    try {
      await expectLater(
        ChannelFilePublisher().publish(id: 'a', source: '/tmp/a.part', filename: 'SuperXD_a.jpg', mimeType: 'image/jpeg'),
        throwsA(isA<PlatformException>()),
      );
    } finally {
      campusLog = previousLog;
      messenger.setMockMethodCallHandler(channel, null);
    }
    expect(logs, ['[ToolboxFiles] action=publish errorType=SAVE_FAILED details=PHPhotosErrorDomain 3302']);
  });

  testWidgets('轻量工具直接可用，不显示虚假的资源下载安装', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: ToolboxPage(runtime: fixture.runtime),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('视频解析'), findsOneWidget);
    expect(find.byTooltip('下载资源'), findsNothing);
    expect(find.byTooltip('管理资源'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首次点解析直接得到结果，不弹窗或写来源同意记录，下载状态可见', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: ShortVideoPage(runtime: fixture.runtime),
      ),
    );
    await waitForWidget(tester, find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField),
      'https://v.douyin.com/example/',
    );
    await tester.pump();
    await tester.tap(find.text('解析'));
    await tester.pump();
    expect(find.text('第三方解析'), findsNothing);
    await waitForWidget(tester, find.text('下载视频'));
    await tester.pumpAndSettle();
    expect(fixture.parser.calls, 1);
    expect(await tester.runAsync(() => fixture.store.consent('bugpk', 'bugpk-short-video-1')), isFalse);
    expect(find.text('下载视频'), findsOneWidget);
    await tester.tap(find.text('下载视频'));
    await waitForWidget(tester, find.text('等待下载'));
    expect(find.text('下载视频'), findsNothing);
    expect(find.text('取消下载'), findsOneWidget);
    await tester.tap(find.byTooltip('下载管理'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await waitForWidget(tester, find.text('等待下载'));
    expect(find.text('取消下载'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('最近解析与历史点击直达结果页，命中缓存且不改保存的来源', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: ShortVideoPage(runtime: fixture.runtime),
      ),
    );
    await waitForWidget(tester, find.byType(TextField));
    await tester.pumpAndSettle();
    expect(find.text('最近解析'), findsNothing);
    await tester.enterText(
      find.byType(TextField),
      'https://v.douyin.com/example/',
    );
    await tester.pump();
    await tester.tap(find.text('解析'));
    await tester.pump();
    await waitForWidget(tester, find.text('下载视频'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await waitForWidget(tester, find.text('最近解析'));
    await tester.pumpAndSettle();
    expect(findDotted('视频 · BugPK · ', containing: true), findsOneWidget);
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(findDotted('最近一次成功 · ', containing: true), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合成视频'));
    await waitForWidget(tester, find.text('下载视频'));
    await tester.pumpAndSettle();
    expect(find.textContaining('最近缓存'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await waitForWidget(tester, find.text('全部'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部'));
    await waitForWidget(tester, find.byTooltip('删除此条'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合成视频'));
    await waitForWidget(tester, find.text('下载视频'));
    await tester.pumpAndSettle();
    expect(fixture.parser.calls, 1);
    String? saved;
    await tester.runAsync(
      () async =>
          saved = await fixture.shortVideo.store.preference('parse_source'),
    );
    expect(saved, isNull);
    // 清除解析缓存要有回应（11-09 用户反馈点了没反应）：弹层关掉后出提示条，再打开同一条要重新解析。
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('清除解析缓存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除解析缓存'));
    await tester.pumpAndSettle();
    expect(find.text('已清除解析缓存'), findsOneWidget);
    await tester.tap(find.text('合成视频'));
    await waitForWidget(tester, find.text('下载视频'));
    await tester.pumpAndSettle();
    expect(fixture.parser.calls, 2);
    expect(find.textContaining('最近缓存'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('解析历史逐条删除与清空后列表即时刷新，不误报失败', (tester) async {
    await tester.runAsync(() async {
      for (final name in ['甲', '乙']) {
        await fixture.shortVideo.store.addHistory(
          id: 'history_$name',
          sourceUrl: Uri.parse('https://example.com/$name'),
          providerId: 'bugpk',
          title: '合成历史$name',
          kind: 'video',
        );
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: ParseHistoryPage(
          store: fixture.shortVideo.store,
          providers: fixture.shortVideo.coordinator.providers,
        ),
      ),
    );
    await waitForWidget(tester, find.text('合成历史甲'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('合成历史甲'),
          matching: find.byType(ParseHistoryTile),
        ),
        matching: find.byTooltip('删除此条'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await waitUntil(tester, () => find.text('合成历史甲').evaluate().isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('删除未完成，请重试'), findsNothing);
    expect(find.text('合成历史乙'), findsOneWidget);
    List<Map<String, Object?>> rows = const [];
    await tester.runAsync(() async => rows = await fixture.shortVideo.store.history());
    expect(rows.map((row) => row['title']), ['合成历史乙']);
    await tester.tap(find.byTooltip('清空历史'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await waitForWidget(tester, find.text('还没有解析历史'));
    await tester.pumpAndSettle();
    expect(find.text('删除未完成，请重试'), findsNothing);
    await tester.runAsync(() async => rows = await fixture.shortVideo.store.history());
    expect(rows, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('HTTP 的 HLS 清单可预览和复制，不当成单文件下载', (tester) async {
    final result = normalizeMediaJson({
      'url': 'http://cdn.example.com:8080/media/index.m3u8?version=2',
    }, Uri.parse('https://example.com/work'), 'bugpk');
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MediaResultPage(
          service: fixture.shortVideo,
          runtime: fixture.runtime,
          outcome: ParseOutcome(result, attempts: const []),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('预览'), findsOneWidget);
    expect(find.text('复制链接'), findsOneWidget);
    expect(find.text('下载视频'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('结果页下载进度原地刷新，保存完成后切换为打开', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MediaResultPage(
          service: fixture.shortVideo,
          runtime: fixture.runtime,
          outcome: ParseOutcome(ToolboxFixture.video, attempts: const []),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('下载视频'));
    await waitForWidget(tester, find.text('等待下载'));
    await waitUntil(tester, () => fixture.transfer.enqueueCount == 1);
    final id = fixture.manager.forTool('short_video').single.id;
    await tester.runAsync(() async {
      fixture.transfer.send(
        ToolboxTransferUpdate(
          id,
          ToolboxDownloadState.downloading,
          progress: .42,
          totalBytes: 10 * 1048576,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.text('下载中'), findsOneWidget);
    expect(find.text('42%'), findsOneWidget);
    expect(find.text('4.2 / 10.0 MB'), findsOneWidget);
    expect(find.text('暂停'), findsOneWidget);
    await tester.runAsync(() async {
      await fixture.finish(id, ToolboxFixture.mp4);
      await fixture.waitFor(id, ToolboxDownloadState.saved);
    });
    await tester.pump();
    expect(find.text('已保存到本地'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '打开'), findsOneWidget);
    expect(find.text('下载视频'), findsNothing);
    expect(find.text('预览'), findsNothing);
    await tester.tap(find.text('打开'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('下载管理页按序号稳定排列，整组操作收进菜单', (tester) async {
    final gallery = ParseResult(
      sourceUrl: Uri.parse('https://example.com/gallery'),
      providerId: 'bugpk',
      title: '合成图集',
      author: '',
      resources: List.generate(
        12,
        (index) => MediaResource(
          id: 'image_$index',
          kind: MediaKind.image,
          url: Uri.parse('https://cdn.example.com/$index.png'),
          label: '图片${index + 1}',
        ),
      ),
    );
    await tester.runAsync(() async {
      await fixture.shortVideo.download(gallery, gallery.resources);
      final failed = fixture.manager
          .forTool('short_video')
          .firstWhere((item) => item.resourceId == 'image_10');
      fixture.transfer.send(
        ToolboxTransferUpdate(
          failed.id,
          ToolboxDownloadState.failed,
          error: '网络中断',
        ),
      );
      await fixture.waitFor(failed.id, ToolboxDownloadState.failed);
    });
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.4)),
          child: child!,
        ),
        home: DownloadsPage(runtime: fixture.runtime, toolId: 'short_video', reopenLabel: '重新解析'),
      ),
    );
    await tester.pump();
    expect(find.text('进行中 1'), findsOneWidget);
    expect(findDotted('已保存 0/12 · 进行中 11 · 未完成 1'), findsOneWidget);
    expect(find.text('图片 1'), findsNothing);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('取消全部'), findsOneWidget);
    expect(find.text('删除记录'), findsNothing);
    await tester.tapAt(Offset.zero);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('查看全部 12 项'));
    await tester.pump();
    await tester.scrollUntilVisible(find.text('图片 11'), 200);
    final row = tester.widget<DownloadProgress>(
      find.ancestor(
        of: find.text('图片 11'),
        matching: find.byType(DownloadProgress),
      ),
    );
    expect(row.item.resourceId, 'image_10');
    expect(find.text('网络中断'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('重新解析未完成项'), 200);
    expect(
      find.widgetWithText(FilledButton, '重新解析未完成项'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('左滑只是揭示卸载，取消确认保持安装；卡片右侧没有⋯，读屏菜单里有同一个操作', (tester) async {
    await tester.runAsync(() async {
      final id = await fixture.manager.downloadResource('large_tool');
      await fixture.finish(id, ToolboxFixture.resourceBytes);
      await fixture.waitFor(id, ToolboxDownloadState.installed);
    });
    final module = ToolboxModule(
      id: 'large_tool',
      name: '测试资源工具',
      icon: CampusIcons.toolbox,
      resource: ToolboxFixture.resource,
      builder: (_) => const SizedBox(),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: ToolboxPage(runtime: fixture.runtime, modules: [module]),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('管理资源'), findsNothing);
    // 右滑不再揭示（Android 左边缘右滑是返回手势）。
    await tester.drag(find.text('测试资源工具'), const Offset(260, 0));
    await tester.pumpAndSettle();
    expect(find.text('卸载'), findsNothing);
    await tester.drag(find.text('测试资源工具'), const Offset(-260, 0));
    await tester.pumpAndSettle();
    expect(fixture.resources.installed('large_tool'), isTrue);
    await tester.tap(find.text('卸载').first);
    await tester.pumpAndSettle();
    expect(find.text('卸载测试资源工具？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(fixture.resources.installed('large_tool'), isTrue);
    // 点了按钮滑块就合上，不停在半开。
    expect(find.text('卸载'), findsNothing);
    final semantics = tester.ensureSemantics();
    final node = tester.getSemantics(find.text('测试资源工具'));
    const action = CustomSemanticsAction(label: '卸载');
    expect(node.getSemanticsData().customSemanticsActionIds, contains(CustomSemanticsAction.getIdentifier(action)));
    node.owner!.performAction(node.id, SemanticsAction.customAction, CustomSemanticsAction.getIdentifier(action));
    semantics.dispose();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '卸载'));
    await tester.pumpAndSettle();
    // 卸载要删文件、写库，CI 曾在约 200 毫秒的固定预算内没完成；等到真正卸载。
    await waitUntil(tester, () => !fixture.resources.installed('large_tool'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('下载资源'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('五主题明暗和窄屏大字号无溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final brightness in Brightness.values) {
      for (final palette in CampusPalette.forBrightness(brightness)) {
        await tester.pumpWidget(
          MaterialApp(
            theme: campusTheme(palette: palette),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.4)),
              child: child!,
            ),
            home: ShortVideoPage(key: UniqueKey(), runtime: fixture.runtime),
          ),
        );
        await waitForWidget(tester, find.byType(TextField));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('图集结果大字号布局与逐张下载入口可见', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final result = ParseResult(
      sourceUrl: Uri.parse('https://example.com/gallery'),
      providerId: 'bugpk',
      title: '图集',
      author: '',
      resources: List.generate(
        3,
        (index) => MediaResource(
          id: 'image_$index',
          kind: MediaKind.image,
          url: Uri.parse('https://cdn.example.com/$index.png'),
          label: '图片${index + 1}',
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.4)),
          child: child!,
        ),
        home: MediaResultPage(
          service: fixture.shortVideo,
          runtime: fixture.runtime,
          outcome: ParseOutcome(result, attempts: const []),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('全部下载'), findsOneWidget);
    await tester.tap(find.text('全部下载'));
    await waitForWidget(tester, findDotted('已保存 0/3 · 进行中 3'));
    await waitUntil(tester, () => fixture.transfer.enqueueCount == 3);
    expect(find.text('全部下载'), findsNothing);
    final failed = fixture.manager
        .forTool('short_video')
        .firstWhere((item) => item.resourceId == 'image_1');
    await tester.runAsync(() async {
      fixture.transfer.send(
        ToolboxTransferUpdate(failed.id, ToolboxDownloadState.failed),
      );
      await fixture.waitFor(failed.id, ToolboxDownloadState.failed);
    });
    await tester.pump();
    expect(findDotted('已保存 0/3 · 进行中 2 · 未完成 1'), findsOneWidget);
    expect(find.text('下载其余1张'), findsOneWidget);
    await tester.scrollUntilVisible(find.byTooltip('重新下载第2张'), 200);
    expect(find.byTooltip('取消下载第1张'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('图集排队等导出显示中性等待，导出失败才给重试保存', (tester) async {
    final result = ParseResult(
      sourceUrl: Uri.parse('https://example.com/slow_gallery'),
      providerId: 'bugpk',
      title: '慢导出图集',
      author: '',
      resources: List.generate(
        2,
        (index) => MediaResource(
          id: 'image_$index',
          kind: MediaKind.image,
          url: Uri.parse('https://cdn.example.com/$index.png'),
          label: '图片${index + 1}',
        ),
      ),
    );
    const png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MediaResultPage(
          service: fixture.shortVideo,
          runtime: fixture.runtime,
          outcome: ParseOutcome(result, attempts: const []),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('全部下载'));
    await waitUntil(tester, () => fixture.transfer.enqueueCount == 2);
    final items = {
      for (final item in fixture.manager.forTool('short_video'))
        item.resourceId!: item.id,
    };
    await tester.runAsync(() async {
      // 闸门须在真实异步区创建：假时钟区建的 Completer 完成后要靠 pump 才传播，用例失败时 tearDown 放闸也传不出去。
      fixture.publisher.gate = Completer<void>();
      await fixture.finish(items['image_0']!, png);
      await fixture.waitFor(items['image_0']!, ToolboxDownloadState.saving);
      await fixture.finish(items['image_1']!, png);
      await fixture.waitFor(
        items['image_1']!,
        ToolboxDownloadState.awaitingSave,
      );
    });
    await tester.pump();
    await tester.scrollUntilVisible(find.byTooltip('取消下载第2张'), 200);
    expect(find.byTooltip('重试保存第2张'), findsNothing);
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byTooltip('取消下载第2张'),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: DownloadsPage(runtime: fixture.runtime, toolId: 'short_video', reopenLabel: '重新解析'),
      ),
    );
    await tester.pump();
    expect(find.text('等待保存'), findsOneWidget);
    expect(find.text('重试保存'), findsNothing);
    expect(find.text('取消下载'), findsNothing);
    fixture.publisher.fail = true;
    fixture.publisher.gate!.complete();
    await waitUntil(
      tester,
      () => items.values.every((id) => fixture.manager.byId(id)!.saveFailed),
    );
    expect(find.text('待保存'), findsNWidgets(2));
    expect(find.widgetWithText(FilledButton, '重试保存'), findsNWidgets(2));
    fixture.publisher.fail = false;
    await tester.tap(find.widgetWithText(FilledButton, '重试保存').first);
    await waitUntil(
      tester,
      () =>
          fixture.manager.byId(items['image_0']!)!.state ==
          ToolboxDownloadState.saved,
    );
    expect(find.widgetWithText(FilledButton, '重试保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('工具页导航实际打开轻量功能', (tester) async {
    final router = GoRouter(
      initialLocation: '/toolbox',
      routes: [
        GoRoute(
          path: '/toolbox',
          builder: (_, _) => ToolboxPage(runtime: fixture.runtime),
        ),
        GoRoute(
          path: '/toolbox/short_video',
          builder: (_, _) => ShortVideoPage(runtime: fixture.runtime),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(theme: campusTheme(), routerConfig: router),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('视频解析'));
    await tester.pump();
    await waitForWidget(tester, find.byType(TextField));
    await tester.pumpAndSettle();
    expect(find.text('作品链接'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    router.dispose();
  });
}
