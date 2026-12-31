import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_overlay.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_painter.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_viewport.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'toolbox_test_support.dart';

class _Lease implements DisplayLease {
  _Lease(this.owner, this.orientation, this.chrome);

  final Object owner;
  final DisplayOrientationRequest orientation;
  final DisplayUiChrome chrome;
  bool released = false;

  @override
  Future<void> get ready async {}

  @override
  Future<void> release() async => released = true;
}

class ReaderDisplay implements DisplayOrientationPort {
  final leases = <_Lease>[];
  final privacy = <(Object, bool)>[];
  Completer<void>? guard;

  @override
  DisplayLease acquire(Object owner, DisplayOrientationRequest orientation, DisplayUiChrome chrome) {
    final lease = _Lease(owner, orientation, chrome);
    leases.add(lease);
    return lease;
  }

  @override
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed) async {
    privacy.add((owner, suppressed));
    if (suppressed) await guard?.future;
  }
}

class ReaderAwake extends WakelockPlusPlatformInterface {
  bool on = false;

  @override
  Future<bool> get enabled async => on;

  @override
  Future<void> toggle({required bool enable}) async => on = enable;
}

// 按页索引交替红绿，宽图左红右蓝。由真实的纹理转换和画笔画到屏幕，核对双页顺序和滤镜。
class _Page implements MangaReaderPageHandle {
  _Page(this.chapterId, this.index, this.probe, this.decodeFailures);

  final Set<int> decodeFailures;

  final int chapterId;
  final int index;
  @override
  final MangaReaderPageProbe probe;
  final specs = <MangaReaderTileSpec>[];
  bool closed = false;

  @override
  Future<MangaReaderTilePixels> decodeTile(MangaReaderTileSpec spec, MangaRequest request) async {
    if (closed) throw StateError('关页后请求瓦片');
    if (decodeFailures.contains(index)) throw const FormatException('瓦片损坏');
    specs.add(spec);
    final bytes = Uint8List(spec.byteLength);
    for (var i = 0; i < bytes.length; i += 4) {
      final x = spec.source.x + (i ~/ 4 % spec.outputWidth) * spec.sampleSize;
      final channel = probe.width > probe.height ? (x < probe.width ~/ 2 ? 0 : 2) : index % 2;
      bytes[i + channel] = 255;
      bytes[i + 3] = 255;
    }
    return MangaReaderTilePixels(pixels: bytes, width: spec.outputWidth, height: spec.outputHeight, stride: spec.outputWidth * 4);
  }

  @override
  Future<void> close() async => closed = true;
}

const _pages = 7;

MangaChapterRecord _chapter(int id, {int pages = _pages, bool offline = false}) => MangaChapterRecord(
  id: id,
  mangaId: 11,
  offline: offline,
  data: BackupChapter(url: 'book/$id', name: '合成第$id话', chapterNumber: id.toDouble()),
  pageCount: pages,
);

class _Bridge extends Fake implements MangaChallengeBridgePort {}

class ReaderWorkspace extends Fake implements MangaWorkspacePort {
  @override
  Future<int> pruneCaches() async => 0;

  var prefs = const MangaReaderPreferences(mode: MangaReadingMode.ltr);
  var book = const MangaBookReaderSettings();
  var probe = const MangaReaderPageProbe(width: 256, height: 416);
  MangaChapterAnchor? anchor;
  int? recent;
  bool downloadedOnly = false;
  bool remote = false;
  bool failBookTitle = false;
  int bookReads = 0;
  final offline = <int>{};
  final opened = <int>[];
  final prefetched = <int>[];
  final offlineSessions = <MangaReaderChapterSession>{};
  final requiredDownloads = <int>[];
  int? missingDownload;
  final chapterChecks = <int, Completer<void>>{};
  final releasedChapters = <int>[];
  Completer<MangaWriteOutcome>? progress;
  int chapterCount = 2;
  int chapterIdBase = 0;
  int? duplicateNumber;
  int? insertedChapterNumber;
  final ranks = <(int, bool)>[];
  final windows = <(int, int, bool)>[];
  Completer<void>? rankGate;
  Completer<void>? windowGate;
  Completer<void>? pageOpenGate;
  bool staleWindow = false;
  final decodeFailures = <int>{};
  final otherFailures = <int>{};
  int pageCount = _pages;
  int missingAfter = 0;
  int errorIndex = 0;
  Exception? pageError;
  Future<MangaReaderPageProbe>? delayedPartner;
  final handles = <_Page>[];
  final commits = <MangaReaderProgressCommit>[];
  final bookmarks = <(int, bool?)>[];
  final covers = <(int, int, int)>[];
  Completer<void>? coverGate;

  @override
  Future<MangaReaderPreferences> readerPreferences() async => prefs;

  @override
  Future<MangaLibraryPreferences> preferences() async => MangaLibraryPreferences(downloadedOnly: downloadedOnly);

  @override
  Future<void> saveReaderPreferences(MangaReaderPreferences value) async => prefs = value;

  @override
  Future<MangaBookReaderSettings> bookReaderSettings(int mangaId) async => book;

  @override
  Future<void> saveBookReaderSettings(int mangaId, MangaBookReaderSettings value) async => book = value;

  @override
  Future<MangaRecord> manga(int mangaId) async {
    bookReads++;
    if (failBookTitle) throw StateError('书名查询失败');
    return MangaRecord(
      id: mangaId,
      recentChapterId: recent,
      recentChapterName: recent == null ? null : _chapter(recent!).name,
      resume: MangaResume(
        chapterId: recent ?? 1,
        chapterName: _chapter(recent ?? 1).name,
        chapterNumber: (recent ?? 1).toDouble(),
        started: recent != null,
      ),
      totalCount: chapterCount,
      unreadCount: chapterCount,
      downloadedOnly: downloadedOnly,
      remoteInstanceId: remote ? 'js_99' : null,
      data: BackupManga(source: remote ? const MihonSourceId(99) : MihonSourceId.local, title: '星海', url: 'book'),
    );
  }

  @override
  Future<({int? rank, int total})> chapterRank(
    int mangaId,
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
  }) async {
    ranks.add((chapterId, filter.descending));
    final gate = rankGate;
    rankGate = null;
    if (gate != null) await gate.future;
    final n = chapterId - chapterIdBase;
    final found = mangaId == 11 && n > 0 && n <= chapterCount;
    return (rank: found ? (filter.descending ? chapterCount - n : n - 1) : null, total: chapterCount);
  }

  MangaChapterRecord _directoryChapter(int id) {
    if (chapterIdBase == 0) return _chapter(id, pages: pageCount, offline: offline.contains(id));
    final n = id - chapterIdBase;
    return MangaChapterRecord(
      id: id,
      mangaId: 11,
      data: BackupChapter(
        url: 'book/$id', name: '合成第$n话', chapterNumber: (n == duplicateNumber ? n - 1 : n).toDouble(),
        scanlator: n.isEven ? '甲组' : '乙组', read: n % 3 == 0, lastPageRead: n % 3 == 1 ? 11 : 0,
      ),
      pageCount: pageCount,
    );
  }

  @override
  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    int offset = 0,
    int limit = 100,
  }) async {
    windows.add((offset, limit, filter.descending));
    final gate = windowGate;
    windowGate = null;
    if (gate != null) await gate.future;
    final shift = staleWindow ? 1 : 0;
    staleWindow = false;
    final inserted = !filter.descending ? insertedChapterNumber : null;
    final total = chapterCount + (inserted == null ? 0 : 1);
    return [
      for (var i = offset; i < offset + limit && i < total; i++)
        if (inserted != null && i == inserted)
          MangaChapterRecord(
            id: chapterIdBase + 20000 + inserted,
            mangaId: 11,
            data: BackupChapter(
              url: 'book/extra/$inserted',
              name: '合成第$inserted话（补）',
              chapterNumber: inserted.toDouble(),
              scanlator: '丙组',
            ),
            pageCount: pageCount,
          )
        else
          _directoryChapter(
            chapterIdBase + (filter.descending
                ? chapterCount - i
                : (inserted != null && i > inserted ? i : i + 1)) + shift,
          ),
    ];
  }

  @override
  Future<List<MangaHistoryRecord>> history({String query = '', int offset = 0, int limit = 100}) async => [
    MangaHistoryRecord(
      chapterId: recent ?? 2,
      mangaId: 11,
      title: '星海',
      chapterName: _chapter(recent ?? 2).name,
      readAt: 1700000000000,
      readDuration: 4000,
    ),
  ];

  @override
  bool canReuseReaderPrefetch(MangaReaderChapterSession session) =>
      !remote || (!offlineSessions.contains(session) && !downloadedOnly && !offline.contains(session.chapter.id));

  @override
  Future<MangaReaderChapterSession> openChapter(
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(sort: MangaChapterSort.number),
    Future<void>? cancel,
    bool incognito = false,
    bool prefetch = false,
    bool requireDownload = false,
    bool verifyIndexedDownload = false,
  }) async {
    (prefetch ? prefetched : opened).add(chapterId);
    if (requireDownload) requiredDownloads.add(chapterId);
    final restricted = remote && downloadedOnly;
    if ((restricted || requireDownload) && (!offline.contains(chapterId) || missingDownload == chapterId)) {
      throw const MangaException(MangaErrorCode.restricted, '暂无可读的离线章节');
    }
    if (verifyIndexedDownload && offline.contains(chapterId) && missingDownload == chapterId) {
      throw const MangaException(MangaErrorCode.conflict, '离线文件已变更');
    }
    if (chapterChecks[chapterId] case final check?) await check.future;
    final session = MangaReaderChapterSession(
      chapter: _directoryChapter(chapterId),
      offlineChapterIds: {...offline},
      onClose: () async => releasedChapters.add(chapterId),
      pages: List.generate(pageCount, (i) => MangaReaderPageDescriptor(pageIndex: i, name: '$i.png')),
      revision: 'revision-$chapterId',
      anchor: anchor,
      missingAfter: missingAfter,
      next: chapterCount > 1 && chapterId == 1 && (!restricted || offline.contains(2)) ? _chapter(2) : null,
      previous: chapterId == 2 ? _chapter(1) : null,
    );
    if (offline.contains(chapterId)) offlineSessions.add(session);
    return session;
  }

  @override
  Future<MangaReaderPageHandle> openReaderPage(int chapterId, int pageIndex, MangaRequest request) async {
    if (pageIndex == 0) {
      final gate = pageOpenGate;
      pageOpenGate = null;
      if (gate != null) await gate.future;
    }
    if ((pageIndex == errorIndex || otherFailures.contains(pageIndex)) && pageError != null) throw pageError!;
    final handle = _Page(
      chapterId, pageIndex, pageIndex == 1 && delayedPartner != null ? await delayedPartner! : probe, decodeFailures,
    );
    handles.add(handle);
    return handle;
  }

  @override
  Future<MangaWriteOutcome> commitReadingProgress(MangaReaderProgressCommit commit) async {
    commits.add(commit);
    final outcome = progress == null ? MangaWriteOutcome.applied : await progress!.future;
    if (outcome == MangaWriteOutcome.applied) recent = commit.chapterId;
    return outcome;
  }

  @override
  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark}) async => bookmarks.add((chapterId, bookmark));

  @override
  Future<void> setCoverFromPage(int mangaId, int chapterId, int pageIndex) async {
    covers.add((mangaId, chapterId, pageIndex));
    await coverGate?.future;
  }
}

final _viewport = find.byType(MangaReaderViewport);
final _progress = find.byKey(const ValueKey('manga-reader-progress'));
const _capture = ValueKey('reader-sample');

MangaReaderController _reader(WidgetTester tester) => tester.widget<MangaReaderViewport>(_viewport).controller;

Rect _firstPage(WidgetTester tester) {
  final canvas = tester.widget<CustomPaint>(find.byKey(const ValueKey('reader-canvas')));
  return (canvas.painter! as MangaReaderPainter).pages.first.bounds;
}

// 纹理上传需要引擎回调。只推进假时钟会让加载动画一直占用帧。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 200; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 3)));
    await tester.pump(const Duration(milliseconds: 32));
    if (!tester.binding.hasScheduledFrame) return;
  }
  fail('等待界面与瓦片收尾超时');
}

// 退页先停原生工作，等纹理转换收尾和控制器释放章节后再销毁服务。
Future<void> _waitForClose(WidgetTester tester, MangaReaderController reader) async {
  for (var i = 0; i < 300 && reader.session != null; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 3)));
    await tester.pump();
  }
  expect(reader.session, isNull);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  if (target.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(target);
    await _settle(tester);
  }
  await tester.tap(target);
  await _settle(tester);
}

// 手势识别器需等双击窗口走完才派发单击。
Future<void> _tapCanvas(WidgetTester tester, Offset point) async {
  await tester.tapAt(point);
  await tester.pump(const Duration(milliseconds: 400));
  await _settle(tester);
}

Future<void> _doubleTapCanvas(WidgetTester tester, Offset point) async {
  await tester.tapAt(point);
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tapAt(point);
  await _settle(tester);
}

// 等引擎异步生成真正的 ui.Image。测试时钟只推进一小步，避免跨过进度防抖窗口。
Future<ui.Image> _tile(WidgetTester tester, ReaderWorkspace workspace, int index) async {
  for (var i = 0; i < 300; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 3)));
    await tester.pump(const Duration(milliseconds: 1));
    if (_viewport.evaluate().isEmpty) continue;
    final reader = _reader(tester);
    for (final page in workspace.handles.where((handle) => handle.index == index)) {
      for (final spec in page.specs) {
        final image = reader.image(index, spec);
        if (image != null) {
          await tester.pump();
          return image;
        }
      }
    }
  }
  fail('第 ${index + 1} 页未生成纹理');
}

Future<(int, int, int)> _pixel(WidgetTester tester, {double x = 0.5, double y = 0.5}) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_capture));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      final i = ((image.height * y).floor() * image.width + (image.width * x).floor()) * 4;
      return (data.getUint8(i), data.getUint8(i + 1), data.getUint8(i + 2));
    } finally {
      image.dispose();
    }
  }))!;
}

Future<void> verifyStationaryReader(WidgetTester tester) async {
  final bars = find.byType(CampusOverlayGlass);
  expect(bars, findsAtLeastNWidgets(2));
  final rail = find.ancestor(of: _progress, matching: find.byType(RotatedBox));
  List<Rect> rects() => [
    tester.getRect(find.byKey(const ValueKey('manga-reader-header'))),
    tester.getRect(find.byKey(const ValueKey('manga-reader-footer'))), tester.getRect(rail.evaluate().isEmpty ? _progress : rail),
  ];
  final initial = rects();
  expect(initial.first.width, 640);
  expect(initial[1].width, 640);
  for (final hand in [SmartReachHand.left, SmartReachHand.right, SmartReachHand.both]) {
    CampusSmartReach.hand.value = hand;
    for (var i = 0; i < 38; i++) {
      await tester.pump(Duration(milliseconds: i == 37 ? 8 : 16));
      expect(rects(), initial, reason: '$hand 第 ${i + 1} 帧');
    }
  }
}

final settleReader = _settle;
final waitForReaderClose = _waitForClose;

void main() {
  late ReaderWorkspace workspace;
  late ReaderDisplay display;
  late ReaderAwake awake;
  late MangaService service;
  late ToolboxRuntime runtime;
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const brightness = MethodChannel('github.com/aaassseee/screen_brightness');
  final brightnessCalls = <MethodCall>[];

  setUp(() {
    workspace = ReaderWorkspace();
    display = ReaderDisplay();
    runtime = ToolboxRuntime(catalog: (_) => const [], displayOrientation: display);
    service = MangaService(workspace: workspace, publisher: FakePublisher(), challengeBridge: _Bridge());
    final original = wakelockPlusPlatformInstance;
    awake = ReaderAwake();
    wakelockPlusPlatformInstance = awake;
    brightnessCalls.clear();
    messenger.setMockMethodCallHandler(brightness, (call) async {
      brightnessCalls.add(call);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(brightness, null);
      wakelockPlusPlatformInstance = original;
      service.dispose();
    });
  });

  Future<void> open(
    WidgetTester tester, {
    Widget? home,
    int chapterId = 1,
    bool narrow = false,
    CampusPalette? palette,
    Size? size,
    double? scale,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size ?? (narrow ? const Size(360, 730) : const Size(412, 820));
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(palette: palette),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale ?? (narrow ? 1.3 : 1))),
          child: RepaintBoundary(key: _capture, child: child),
        ),
        home: home ?? MangaReaderPage(runtime: runtime, service: service, chapterId: chapterId),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    final reader = _viewport.evaluate().isNotEmpty ? _reader(tester) : null;
    await tester.pumpWidget(const SizedBox());
    if (reader != null) await _waitForClose(tester, reader);
    expect(display.leases.where((lease) => !lease.released), isEmpty);
    expect(workspace.handles.where((handle) => !handle.closed), isEmpty);
    expect(awake.on, isFalse);
  }

  testWidgets('同一阅读路由换服务后旧会话的翻页与退场不会写入任一工作区', (tester) async {
    final replacement = ReaderWorkspace();
    final other = MangaService(workspace: replacement, publisher: FakePublisher());
    addTearDown(other.dispose);
    final binding = ValueNotifier(service);
    addTearDown(binding.dispose);
    await open(tester, home: ValueListenableBuilder(
      valueListenable: binding,
      builder: (_, current, _) => MangaReaderPage(runtime: runtime, service: current, chapterId: 1),
    ));
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    binding.value = other;
    await tester.pump();
    reader.reportAnchor(const MangaChapterAnchor(pageIndex: 1, revision: 'revision-1', sequence: 1));
    await reader.flushProgress();
    await close(tester);
    expect(workspace.commits, isEmpty);
    expect(replacement.commits, isEmpty);
  });

  testWidgets('入退沉浸时保留安全区，打开键盘时按系统避让，调整窗口后重新采样', (tester) async {
    const content = SizedBox(key: ValueKey('内容'));
    Future<EdgeInsets> padding(MediaQueryData media) async {
      await tester.pumpWidget(MediaQuery(data: media, child: const MangaStableInsets(child: content)));
      return MediaQuery.paddingOf(tester.element(find.byWidget(content)));
    }

    const safe = EdgeInsets.only(top: 30, bottom: 24);
    const window = MediaQueryData(size: Size(400, 800));
    expect(await padding(window.copyWith(padding: const EdgeInsets.only(top: 30), viewPadding: safe)), safe);
    final element = tester.element(find.byWidget(content));
    expect(await padding(window), safe);
    expect(await padding(window.copyWith(viewInsets: const EdgeInsets.only(bottom: 220))), EdgeInsets.zero);
    expect(await padding(window), safe);
    expect(tester.element(find.byWidget(content)), same(element));
    expect(await padding(window.copyWith(size: const Size(800, 400))), EdgeInsets.zero);
  });

  testWidgets('阅读玻璃栏内用无边框按钮，收起立刻穿透，滑动渐隐结束卸载，再打开滑入', (tester) async {
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    final hud = find.byType(MangaReaderOverlay);
    final top = find.byTooltip('返回');
    final bottom = find.byTooltip('阅读模式');
    final header = find.ancestor(of: top, matching: find.byType(CampusOverlayGlass));
    expect(header, findsOneWidget);
    expect(find.descendant(of: header, matching: find.byType(CampusGlassCircleButton)), findsNothing);
    expect(find.descendant(of: header, matching: find.byType(IconButton)), findsNWidgets(2));
    final topY = tester.getCenter(top).dy;
    final bottomY = tester.getCenter(bottom).dy;
    final opacity = CampusOverlayReveal.maybeOf(tester.element(hud))!;
    reader.toggleOverlay();
    await tester.pump();
    expect(top.hitTestable(), findsNothing);
    expect(bottom.hitTestable(), findsNothing);
    expect(find.ancestor(of: hud, matching: find.byWidgetPredicate((w) => w is ExcludeSemantics && w.excluding)), findsWidgets);
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity.value, inExclusiveRange(0, 1));
    expect(tester.getCenter(top).dy, lessThan(topY));
    expect(tester.getCenter(bottom).dy, greaterThan(bottomY));
    // 动画结束后的第一帧派发 dismissed。
    await tester.pump(const Duration(milliseconds: 101));
    expect(opacity.status, AnimationStatus.dismissed);
    expect(hud, findsNothing);
    expect(top, findsNothing);
    reader.toggleOverlay();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity.value, inExclusiveRange(0, 1));
    expect(tester.getCenter(top).dy, lessThan(topY));
    expect(tester.getCenter(bottom).dy, greaterThan(bottomY));
    await tester.pump(const Duration(milliseconds: 101));
    expect(opacity.status, AnimationStatus.completed);
    expect(tester.getCenter(top).dy, topY);
    expect(tester.getCenter(bottom).dy, bottomY);
    await close(tester);
  });

  testWidgets('减少动画时阅读栏同帧收起和显示', (tester) async {
    await open(tester, home: MediaQuery(
      data: const MediaQueryData(size: Size(412, 820), disableAnimations: true),
      child: MangaReaderPage(runtime: runtime, service: service, chapterId: 1),
    ));
    final reader = _reader(tester);
    reader.toggleOverlay();
    await tester.pump();
    expect(find.byType(MangaReaderOverlay), findsNothing);
    reader.toggleOverlay();
    await tester.pump();
    expect(find.byTooltip('返回').hitTestable(), findsOneWidget);
    await _tile(tester, workspace, 0);
    final width = _firstPage(tester).width;
    final center = tester.getCenter(_viewport);
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(center);
    await tester.pump();
    expect(reader.overlayVisible, isFalse);
    expect(_firstPage(tester).width, closeTo(width * reader.preferences.doubleTapScale, .01));
    await tester.pump(kDoubleTapMinTime);
    await close(tester);
  });

  testWidgets('滚轮与轻拖立即收起阅读栏，轻拖松手不误开菜单', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(mode: MangaReadingMode.webtoon);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    final center = tester.getCenter(_viewport);
    final drag = await tester.startGesture(center);
    await drag.moveBy(const Offset(0, -12));
    expect(reader.overlayVisible, isFalse);
    await drag.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(reader.overlayVisible, isFalse);
    await _tapCanvas(tester, center);
    expect(reader.overlayVisible, isTrue);
    await tester.sendEventToBinding(PointerScrollEvent(position: center, scrollDelta: const Offset(0, 120)));
    await tester.pump();
    expect(reader.overlayVisible, isFalse);
    expect(_firstPage(tester).top, -120);
    await close(tester);
  });

  Future<void> performAction(WidgetTester tester, String label, ui.SemanticsAction action) async {
    final node = tester.getSemantics(find.bySemanticsLabel(label));
    expect(node.getSemanticsData().hasAction(action), isTrue);
    node.owner!.performAction(node.id, action);
    await _settle(tester);
  }

  testWidgets('类 Kindle 画布读屏激活唤回菜单，翻页语义与触摸热区各自生效', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(tapLayout: MangaTapLayout.kindlish);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    Future<void> activate(ui.SemanticsAction action) => performAction(tester, '第 ${reader.pageIndex + 1} 页', action);

    await activate(ui.SemanticsAction.increase);
    expect(reader.pageIndex, 1);
    expect(reader.overlayVisible, isFalse);
    await activate(ui.SemanticsAction.tap);
    expect(reader.pageIndex, 1);
    expect(find.byTooltip('章节目录').hitTestable(), findsOneWidget);
    expect(find.byTooltip('阅读设置').hitTestable(), findsOneWidget);
    await activate(ui.SemanticsAction.decrease);
    expect(reader.pageIndex, 0);
    await _tapCanvas(tester, tester.getCenter(_viewport));
    expect(reader.pageIndex, 1);
    expect(reader.overlayVisible, isFalse);
    await close(tester);
  });

  testWidgets('进度条两侧按阅读方向显示当前页和总页数，跳页后同步', (tester) async {
    await open(tester, narrow: true);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    expect(tester.getRect(_progress).left - tester.getRect(find.text('1')).right, greaterThanOrEqualTo(8));
    expect(tester.getRect(find.text('7')).left - tester.getRect(_progress).right, greaterThanOrEqualTo(8));
    await reader.updateBook(reader.book.copyWith(mode: MangaReadingMode.rtl));
    await _settle(tester);
    reader.jumpToPage(2);
    await _tile(tester, workspace, 2);
    await _settle(tester);
    expect(tester.getCenter(find.text('7')).dx, lessThan(tester.getRect(_progress).left));
    expect(tester.getCenter(find.text('3')).dx, greaterThan(tester.getRect(_progress).right));
    await close(tester);
  });

  testWidgets('单章目录贴合内容，长目录限高且可继续滚动加载', (tester) async {
    workspace.chapterCount = 1;
    await open(tester);
    await _tile(tester, workspace, 0);
    await _tap(tester, find.byTooltip('章节目录'));
    final panel = find.byType(CampusSheetPanel);
    expect(find.byKey(const ValueKey('manga-reader-chapter-1')), findsOneWidget);
    expect(tester.getSize(panel).height, lessThan(220));
    await _tap(tester, find.byTooltip('关闭'));
    workspace.chapterCount = 70;
    await _tap(tester, find.byTooltip('章节目录'));
    expect(tester.getSize(panel).height, inExclusiveRange(300, 600));
    final list = find.descendant(of: panel, matching: find.byType(Scrollable));
    await tester.scrollUntilVisible(find.text('合成第70话'), 420, scrollable: list);
    await _settle(tester);
    expect(find.text('合成第70话').hitTestable(), findsOneWidget);
    await _tap(tester, find.byTooltip('关闭'));
    await close(tester);
  });

  testWidgets('仅限已下载时目录保留全部章节，点未下载章不挂起当前画布，已下载可正常跳转', (tester) async {
    workspace
      ..remote = true
      ..chapterCount = 3
      ..offline.addAll([1, 3]);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    reader.jumpToPage(1);
    final image = await _tile(tester, workspace, 1);
    final active = reader.session;
    workspace.downloadedOnly = true;
    await _tap(tester, find.byTooltip('章节目录'));
    await _tap(tester, find.byKey(const ValueKey('manga-reader-chapter-2')));
    expect(find.text('本章尚未下载'), findsOneWidget);
    expect(workspace.opened, [1]);
    expect(reader.session, same(active));
    expect(reader.pageIndex, 1);
    expect(image.debugDisposed, isFalse);
    expect(find.text('无法打开这一章'), findsNothing);
    await _tap(tester, find.byTooltip('章节目录'));
    await _tap(tester, find.byKey(const ValueKey('manga-reader-chapter-3')));
    expect(reader.session?.chapter.id, 3);
    expect(workspace.bookReads, 1, reason: '目录切章复用阅读器书名查询得到的来源');
    await close(tester);
  });

  testWidgets('邻章预读成功后离线标记过期，目录点选时重新核对并保留原章页码', (tester) async {
    workspace
      ..downloadedOnly = true
      ..remote = true
      ..offline.addAll([1, 2]);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    reader.jumpToPage(1);
    await _tile(tester, workspace, 1);
    await tester.pump(const Duration(milliseconds: 600));
    expect(workspace.prefetched, [2]);
    workspace.missingDownload = 2;
    await _tap(tester, find.byTooltip('章节目录'));
    await _tap(tester, find.byKey(const ValueKey('manga-reader-chapter-2')));
    expect(workspace.opened, [1, 2]);
    expect(workspace.releasedChapters, [2]);
    expect(find.text('本章尚未下载'), findsOneWidget);
    expect(reader.session?.chapter.id, 1);
    expect(reader.pageIndex, 1);
    expect(find.byTooltip('章节目录').hitTestable(), findsOneWidget);
    await close(tester);
  });

  testWidgets('仅限已下载时通过下一章进入预读后缺页的章节也保留原章', (tester) async {
    workspace
      ..downloadedOnly = true
      ..remote = true
      ..offline.addAll([1, 2]);
    await open(tester);
    final reader = _reader(tester);
    final active = reader.session;
    await _tile(tester, workspace, 0);
    await tester.pump(const Duration(milliseconds: 600));
    expect(workspace.prefetched, [2]);
    final check = workspace.chapterChecks[2] = Completer<void>();
    await tester.tap(find.byTooltip('下一章'));
    await tester.pump();
    expect(workspace.opened, [1, 2]);
    check.completeError(const MangaException(MangaErrorCode.conflict, '缺页'));
    await _settle(tester);
    expect(reader.session, same(active));
    expect(workspace.releasedChapters, isNot(contains(1)));
    expect(find.text('本章文件已变更，请核对离线文件'), findsOneWidget);
    await close(tester);
  });

  for (final failTitle in [false, true]) {
    testWidgets('${failTitle ? "书名查询失败且仅限已下载" : "默认在线模式"}，邻章首页预热后缺页也保留原章', (tester) async {
      workspace
        ..remote = true
        ..failBookTitle = failTitle
        ..downloadedOnly = failTitle
        ..offline.addAll([1, 2])
        ..pageCount = 3;
      await open(tester);
      final reader = _reader(tester);
      final current = reader.session!;
      expect(current.next!.offline, isFalse, reason: '邻章游标没有投影离线标记');
      final image = await _tile(tester, workspace, 0);
      await tester.pump(const Duration(milliseconds: 600));
      for (var i = 0; i < 300 && !workspace.handles.any((h) => h.chapterId == 2 && h.closed); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 3)));
        await tester.pump();
      }
      expect(workspace.bookReads, 1);
      final warm = workspace.handles.singleWhere((h) => h.chapterId == 2);
      expect((warm.index, warm.closed), (0, true));
      expect(warm.specs, isNotEmpty);
      final check = workspace.chapterChecks[2] = Completer<void>();
      await tester.tap(find.byTooltip('下一章'));
      await tester.pump();
      expect(workspace.requiredDownloads, [2]);
      expect(workspace.releasedChapters, [2]);
      check.completeError(const MangaException(MangaErrorCode.conflict, '第 3 页缺失'));
      await _settle(tester);
      expect(find.text('本章文件已变更，请核对离线文件'), findsOneWidget);
      expect(reader.session, same(current));
      expect(reader.pageIndex, 0);
      expect(image.debugDisposed, isFalse);
      expect(workspace.releasedChapters, isNot(contains(1)));
      await close(tester);
    });
  }

  testWidgets('书名查询失败后切到仅限已下载，直接开章也不能接管之前的在线预读', (tester) async {
    workspace
      ..remote = true
      ..failBookTitle = true
      ..offline.add(1);
    await open(tester);
    final reader = _reader(tester);
    final current = reader.session;
    await _tile(tester, workspace, 0);
    await tester.pump(const Duration(milliseconds: 600));
    expect(workspace.prefetched, [2]);
    workspace.downloadedOnly = true;
    await reader.openChapter(2);
    await _settle(tester);
    expect(workspace.requiredDownloads, [2]);
    expect(workspace.releasedChapters, [2]);
    expect(reader.session, same(current));
    expect(find.text('本章尚未下载'), findsOneWidget);
    await close(tester);
  });

  for (final (reason, error, message) in [
    ('缺页', const MangaException(MangaErrorCode.conflict, '外部章节已变更'), '本章文件已变更，请核对离线文件'),
    ('授权失效', const MangaException(MangaErrorCode.externalStorageUnavailable, '目录不可用'), '外部存储目录不可用，请检查授权'),
    ('清单损坏', const FormatException('漫画页不完整或内容损坏'), '本章内容不完整或格式异常'),
  ]) {
    testWidgets('仅限已下载从目录打开非邻章，$reason 时保留原章租约、纹理和缩放，修复后可切章', (tester) async {
      final check = Completer<void>();
      workspace
        ..downloadedOnly = true
        ..remote = true
        ..chapterCount = 3
        ..offline.addAll([1, 2, 3])
        ..chapterChecks[3] = check;
      await open(tester);
      await _tile(tester, workspace, 0);
      final reader = _reader(tester);
      final active = reader.session!;
      expect(active.next?.id, 2);
      reader.jumpToPage(1);
      await _tile(tester, workspace, 1);
      await _doubleTapCanvas(tester, tester.getCenter(_viewport));
      if (!reader.overlayVisible) reader.toggleOverlay();
      await _settle(tester);
      final bounds = _firstPage(tester);
      expect(bounds.width, greaterThan(tester.getSize(_viewport).width));
      final image = reader.baseImage(1)!;
      final third = find.byKey(const ValueKey('manga-reader-chapter-3'));
      await _tap(tester, find.byTooltip('章节目录'));
      await tester.tap(third);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(workspace.opened, [1, 3]);
      expect(reader.loading, isTrue);
      expect(reader.session, same(active));
      expect(image.debugDisposed, isFalse);
      expect(workspace.releasedChapters, isNot(contains(1)));
      check.completeError(error);
      await _settle(tester);
      expect(find.text(message), findsOneWidget);
      expect(find.text('无法打开这一章'), findsNothing);
      expect(reader.session, same(active));
      expect(reader.pageIndex, 1);
      expect(reader.baseImage(1), same(image));
      expect(_firstPage(tester), bounds);
      expect(workspace.releasedChapters, isNot(contains(1)));

      expect(find.byTooltip('章节目录').hitTestable(), findsOneWidget);
      workspace.chapterChecks.remove(3);
      await _tap(tester, find.byTooltip('章节目录'));
      await _tap(tester, third);
      expect(reader.session?.chapter.id, 3);
      expect(workspace.releasedChapters.where((id) => id == 1), hasLength(1));
      await close(tester);
    });
  }

  testWidgets('仅限已下载允许目录切换本地章节', (tester) async {
    workspace.downloadedOnly = true;
    await open(tester);
    await _tile(tester, workspace, 0);
    await _tap(tester, find.byTooltip('章节目录'));
    await _tap(tester, find.byKey(const ValueKey('manga-reader-chapter-2')));
    expect(_reader(tester).session?.chapter.id, 2);
    expect(find.text('本章尚未下载'), findsNothing);
    await close(tester);
  });

  testWidgets('弹层空列表按内容收缩，搜索栏平滑展开并遵守减少动画设置', (tester) async {
    Widget sheet({required bool search, bool reduced = false}) => MaterialApp(
      theme: campusTheme(),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: Material(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: MangaPagedList<String>(
                service: service,
                shrinkWrap: true,
                searching: search,
                hint: '搜索',
                load: (_, _, _) async => [],
                sliverBuilder: (_, _) => const SliverToBoxAdapter(),
                emptyBuilder: (_, _) => const Text('暂无章节'),
              ),
            ),
          ),
        ),
      ),
    );
    double height() => tester.getSize(find.byType(MangaPagedList<String>)).height;
    await tester.pumpWidget(sheet(search: false));
    await tester.pumpAndSettle();
    final collapsed = height();
    expect(collapsed, lessThan(140));
    await tester.pumpWidget(sheet(search: true));
    await tester.pump(const Duration(milliseconds: 80));
    final during = height();
    await tester.pump(const Duration(milliseconds: 140));
    expect(during, inExclusiveRange(collapsed, height()));
    await tester.pumpWidget(sheet(search: false, reduced: true));
    expect(height(), collapsed);
  });

  testWidgets('隐身退场首帧释放窗口租约，防截屏持续到页面移除', (tester) async {
    workspace.recent = 2;
    workspace.prefs = workspace.prefs.copyWith(incognito: true);
    await open(tester, home: Scaffold(body: MangaHistoryView(runtime: runtime, service: service)));
    await _tap(tester, find.text('合成第2话'));
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    final lease = display.leases.last;
    final owner = display.privacy.single.$1;
    expect(lease.owner, isNot(same(owner)), reason: '最后一份租约释放时设备层会撤销同一 owner 的防截屏');
    final page = find.byType(MangaReaderPage);
    double dockY() => tester.getCenter(_progress).dy - tester.getTopLeft(page).dy;
    final before = dockY();
    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    expect(_viewport, findsOneWidget);
    expect(lease.released, isTrue);
    expect(display.privacy, [(owner, true)]);
    tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 24);
    tester.view.padding = tester.view.viewPadding;
    await tester.pump(const Duration(milliseconds: 32));
    expect(dockY(), closeTo(before, .01));
    await _settle(tester);
    await _waitForClose(tester, reader);
    expect(display.privacy, [(owner, true), (owner, false)]);
    await close(tester);
  });

  for (final (mode, drag) in [
    (MangaReadingMode.ltr, const Offset(-220, 0)),
    (MangaReadingMode.rtl, const Offset(220, 0)),
    (MangaReadingMode.vertical, const Offset(0, -410)),
    (MangaReadingMode.webtoon, const Offset(0, -600)),
    (MangaReadingMode.continuousVertical, const Offset(0, -600)),
  ]) {
    testWidgets('${mode.name} 按阅读方向滑动，绘出下一页并释放纹理', (tester) async {
      workspace.prefs = workspace.prefs.copyWith(mode: mode);
      await open(tester);
      final reader = _reader(tester);
      final first = await _tile(tester, workspace, 0);
      expect(reader.mode, mode);
      expect(reader.pageIndex, 0);
      expect(await _pixel(tester), (255, 0, 0));
      final center = tester.getCenter(_viewport);
      await tester.timedDragFrom(center - drag / 2, drag, const Duration(milliseconds: 800));
      await _settle(tester);
      final second = await _tile(tester, workspace, 1);
      expect(reader.pageIndex, 1);
      expect(await _pixel(tester), (0, 255, 0));
      await close(tester);
      expect(first.debugDisposed, isTrue);
      expect(second.debugDisposed, isTrue);
    });
  }

  testWidgets('中间收放工具栏，两侧热区与键盘、音量键按方向翻页', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(volumeKeys: true);
    await open(tester);
    await _tile(tester, workspace, 0);
    final center = tester.getCenter(_viewport);
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(find.byTooltip('阅读模式'), findsOneWidget);
    await _tapCanvas(tester, center);
    expect(find.byTooltip('返回').hitTestable(), findsNothing);
    expect(find.byTooltip('阅读模式').hitTestable(), findsNothing);
    await _tapCanvas(tester, center + const Offset(170, 0));
    expect(_reader(tester).pageIndex, 1);
    await _tapCanvas(tester, center - const Offset(170, 0));
    expect(_reader(tester).pageIndex, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await _settle(tester);
    expect(_reader(tester).pageIndex, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.audioVolumeDown);
    await _tile(tester, workspace, 2);
    expect(_reader(tester).pageIndex, 2);
    await _tapCanvas(tester, center);
    await _tap(tester, find.byTooltip('添加书签'));
    expect(workspace.bookmarks, [(1, true)]);
    expect(find.byTooltip('取消书签'), findsOneWidget);
    await close(tester);
  });

  testWidgets('关闭双击缩放后，抬手同帧收起工具栏和热区翻页', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(doubleTapZoom: false);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    final center = tester.getCenter(_viewport);
    expect(reader.overlayVisible, isTrue);
    await tester.tapAt(center);
    await tester.pump();
    expect(reader.overlayVisible, isFalse);
    await tester.tapAt(center + const Offset(170, 0));
    await tester.pump();
    expect(reader.pageIndex, 1);
    await close(tester);
  });

  testWidgets('单手双击按住下拉放大、上推缩小，超过长按时间也不弹菜单，松手回弹', (tester) async {
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    final width = _firstPage(tester).width;
    final anchor = tester.getCenter(_viewport);
    await tester.tapAt(anchor);
    await tester.pump(const Duration(milliseconds: 80));
    final drag = await tester.startGesture(anchor);
    await drag.moveBy(const Offset(0, 20));
    await tester.pump();
    final started = _firstPage(tester).width;
    expect(started, greaterThan(width));
    await drag.moveBy(const Offset(0, 140));
    await tester.pump(kLongPressTimeout);
    final enlarged = _firstPage(tester);
    expect(enlarged.width, greaterThan(started));
    expect(enlarged.center.dx, closeTo(anchor.dx, .01));
    expect(enlarged.center.dy, closeTo(anchor.dy, .01));
    expect(find.text('设为封面'), findsNothing);
    await drag.moveTo(anchor - const Offset(0, 200));
    await tester.pump();
    expect(_firstPage(tester).width, inInclusiveRange(width * .72, width - 1));
    await drag.up();
    await _settle(tester);
    expect(_firstPage(tester).width, closeTo(width, .01));
    expect(reader.pageIndex, 0);
    expect(reader.overlayVisible, isFalse);
    await close(tester);
  });

  testWidgets('第二击在翻页热区先按住再拖动，首击不会在长按超时后补发', (tester) async {
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    final point = tester.getCenter(_viewport) + const Offset(150, 0);
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 250));
    final finger = await tester.startGesture(point + const Offset(20, 0));
    await tester.pump(kLongPressTimeout);
    expect(find.text('设为封面'), findsNothing);
    await finger.moveBy(const Offset(0, 90));
    await tester.pump();
    expect(_firstPage(tester).width, greaterThan(tester.getSize(_viewport).width));
    await finger.up();
    await _settle(tester);
    expect(reader.pageIndex, 0);
    expect(reader.overlayVisible, isFalse);
    await close(tester);
  });

  for (final gesture in ['双击', '双指']) {
    testWidgets('$gesture放大后左右平移不误触翻页，再次双击恢复翻页', (tester) async {
      await open(tester);
      await _tile(tester, workspace, 0);
      final center = tester.getCenter(_viewport);
      if (gesture == '双指') {
        final left = await tester.startGesture(center - const Offset(40, 0), pointer: 1);
        final right = await tester.startGesture(center + const Offset(40, 0), pointer: 2);
        for (var i = 0; i < 5; i++) {
          await left.moveBy(const Offset(-20, 0));
          await right.moveBy(const Offset(20, 0));
          await tester.pump(const Duration(milliseconds: 20));
        }
        await left.up();
        await right.moveBy(const Offset(2, 0));
        await right.up();
        await _settle(tester);
        expect(_firstPage(tester).width, greaterThan(tester.getSize(_viewport).width));
      } else {
        await _doubleTapCanvas(tester, center);
      }
      await tester.dragFrom(center, const Offset(-160, 0));
      await _settle(tester);
      expect(_reader(tester).pageIndex, 0);
      await _doubleTapCanvas(tester, center);
      await tester.dragFrom(center, const Offset(-160, 0));
      await _settle(tester);
      expect(_reader(tester).pageIndex, 1);
      await close(tester);
    });
  }

  for (final (mode, drag) in [
    (MangaReadingMode.ltr, const Offset(-300, 0)),
    (MangaReadingMode.rtl, const Offset(300, 0)),
    (MangaReadingMode.vertical, const Offset(0, -450)),
  ]) {
    testWidgets('${mode.name} 放大后先拖到边缘，再向同方向拖才翻页，正反向均可', (tester) async {
      workspace.prefs = workspace.prefs.copyWith(mode: mode);
      await open(tester);
      await _tile(tester, workspace, 0);
      final reader = _reader(tester);
      final center = tester.getCenter(_viewport);
      for (final (delta, index) in [(drag, 0), (-drag, 1)]) {
        await _doubleTapCanvas(tester, center);
        expect(_firstPage(tester).width, greaterThan(tester.getSize(_viewport).width));
        for (final expected in [index, 1 - index]) {
          await tester.dragFrom(center - delta / 2, delta);
          await _settle(tester);
          expect(reader.pageIndex, expected);
        }
      }
      await close(tester);
    });
  }

  testWidgets('缩放后导航先平移至右缘、再到底端、最后翻页，关闭平移可直接翻页', (tester) async {
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    final center = tester.getCenter(_viewport);
    final size = tester.getSize(_viewport);
    await _doubleTapCanvas(tester, center);
    final original = _firstPage(tester);
    reader.step(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    expect(_firstPage(tester).right, inExclusiveRange(size.width, original.right));
    await tester.pump(const Duration(milliseconds: 110));
    expect(_firstPage(tester).right, closeTo(size.width, .01));
    expect(_firstPage(tester).bottom, original.bottom);
    reader.step(true);
    await _settle(tester);
    expect(reader.pageIndex, 0);
    expect(_firstPage(tester).bottom, closeTo(size.height, .01));
    reader.step(true);
    await _settle(tester);
    expect(reader.pageIndex, 1);
    await reader.updatePreferences(reader.preferences.copyWith(navigatePan: false));
    await _doubleTapCanvas(tester, center);
    reader.step(false);
    await _settle(tester);
    expect(reader.pageIndex, 0);
    await close(tester);
  });

  testWidgets('从右到左的宽图按一屏宽度向左阅读，后退平移回右侧', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(mode: MangaReadingMode.rtl, scaleMode: MangaScaleMode.fitHeight);
    workspace.probe = const MangaReaderPageProbe(width: 1600, height: 820);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    final width = tester.getSize(_viewport).width;
    expect(_firstPage(tester).right, closeTo(width, .01));
    reader.step(true);
    await _settle(tester);
    expect(_firstPage(tester).right, closeTo(width * 2, .01));
    reader.step(false);
    await _settle(tester);
    expect(_firstPage(tester).right, closeTo(width, .01));
    expect(reader.pageIndex, 0);
    await close(tester);
  });

  testWidgets('分页双指缩小可越过原始大小，松手平滑回弹，不触发翻页', (tester) async {
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    final center = tester.getCenter(_viewport);
    final width = _firstPage(tester).width;
    final left = await tester.startGesture(center - const Offset(140, 0), pointer: 1);
    final right = await tester.startGesture(center + const Offset(140, 0), pointer: 2);
    await left.moveBy(const Offset(108, 0));
    await right.moveBy(const Offset(-108, 0));
    await tester.pump();
    final shrunk = _firstPage(tester).width;
    expect(shrunk, inInclusiveRange(width * .72, width * .9));
    expect(reader.overlayVisible, isFalse);
    await left.up();
    await right.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(_firstPage(tester).width, inExclusiveRange(shrunk, width));
    await tester.pump(const Duration(milliseconds: 120));
    expect(_firstPage(tester).width, closeTo(width, .01));
    expect(reader.pageIndex, 0);
    await close(tester);
  });

  testWidgets('分页首章沿用白色画布，反向滑动退回本章', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(background: MangaReaderBackground.white);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    reader.step(false);
    await _settle(tester);
    expect(find.text('前面没有章节了'), findsOneWidget);
    expect(find.text('返回本章'), findsOneWidget);
    expect(await _pixel(tester, y: .2), (255, 255, 255));
    await tester.dragFrom(tester.getCenter(_viewport), const Offset(-200, 0));
    await _settle(tester);
    expect(find.text('返回本章'), findsNothing);
    expect(reader.pageIndex, 0);
    expect(await _pixel(tester), (255, 0, 0));
    await close(tester);
  });

  testWidgets('连续竖向首尾提示跟随页面，缺章提示不遮图，越过阈值松手才换章', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(mode: MangaReadingMode.continuousVertical, showInfoBar: true);
    workspace.probe = const MangaReaderPageProbe(width: 360, height: 1060);
    workspace.missingAfter = 2;
    tester.view.viewPadding = const FakeViewPadding(bottom: 24);
    await open(tester, narrow: true);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    final header = find.byKey(const ValueKey('manga-reader-inline-header'));
    final footer = find.byKey(const ValueKey('manga-reader-inline-footer'));
    expect(_firstPage(tester).top, 0);
    expect(header, findsNothing);
    final drag = await tester.startGesture(const Offset(180, 240));
    await drag.moveBy(const Offset(0, 120));
    await tester.pump();
    expect(reader.overlayVisible, isFalse);
    expect(tester.getBottomLeft(header).dy, closeTo(_firstPage(tester).top, .01));
    await drag.moveBy(const Offset(0, 200));
    await drag.up();
    await _settle(tester);
    expect(_firstPage(tester).top, MangaReaderLayout.inlineEdgeHeight);
    expect(find.text('前面没有章节了'), findsOneWidget);
    expect(await _pixel(tester), (255, 0, 0));
    reader.jumpToPage(_pages - 1);
    await _tile(tester, workspace, _pages - 1);
    final scroll = await tester.startGesture(const Offset(180, 670));
    await scroll.moveBy(const Offset(0, -606));
    await tester.pump();
    expect(tester.getTopLeft(footer).dy, closeTo(_firstPage(tester).bottom, .01));
    expect(find.text('中间缺少 2 章'), findsOneWidget);
    expect(find.text('继续上拉进入下一章'), findsOneWidget);
    expect(find.text('返回本章'), findsNothing);
    await scroll.up();
    await _settle(tester);
    expect(tester.getBottomLeft(footer).dy, closeTo(730, .01));
    expect(find.byKey(const ValueKey('manga-reader-info-bar')), findsNothing);
    expect(tester.getBottomLeft(find.text('继续上拉进入下一章')).dy, lessThanOrEqualTo(730 - 24));
    final pull = await tester.startGesture(const Offset(180, 480));
    await pull.moveBy(const Offset(0, -400));
    await tester.pump();
    expect(find.text('松手进入下一章'), findsOneWidget);
    expect(reader.session!.chapter.id, 1);
    await pull.cancel();
    await _settle(tester);
    expect(reader.session!.chapter.id, 1);
    expect(tester.getBottomLeft(footer).dy, closeTo(730, .01));
    final commit = await tester.startGesture(const Offset(180, 480));
    await commit.moveBy(const Offset(0, -400));
    // 最后一次移动与抬手之间可能没有新的一帧。
    await commit.up();
    await _tile(tester, workspace, 0);
    expect(reader.session!.chapter.id, 2);
    expect(find.text('返回本章'), findsNothing);
    await tester.pump(kDoubleTapMinTime);
    await close(tester);
  });

  for (final mode in [MangaReadingMode.continuousVertical, MangaReadingMode.webtoon]) {
    for (final key in [false, true]) {
      final input = key ? 'PageDown 接管上拉' : '上拉';
      testWidgets('${mode.name} $input换章失败后恢复正常页尾，反向拖动不会再次换章', (tester) async {
        workspace
          ..prefs = workspace.prefs.copyWith(mode: mode)
          ..probe = const MangaReaderPageProbe(width: 360, height: 1060)
          ..pageCount = 1
          ..remote = true
          ..downloadedOnly = true
          ..offline.addAll([1, 2]);
        await open(tester, narrow: true);
        await _tile(tester, workspace, 0);
        final reader = _reader(tester);
        final current = reader.session!;
        final center = tester.getCenter(_viewport);
        await _doubleTapCanvas(tester, center);
        await tester.sendEventToBinding(PointerScrollEvent(position: center, scrollDelta: const Offset(0, 3000)));
        await _settle(tester);
        final footer = find.byKey(const ValueKey('manga-reader-inline-footer'));
        expect(tester.getRect(footer).bottom, closeTo(730, .01));
        final bounds = _firstPage(tester);
        expect(bounds.width, greaterThan(360));
        final image = reader.baseImage(0)!;
        await reader.flushProgress();
        final anchor = workspace.commits.last.anchor;
        workspace.missingDownload = 2;
        final pull = await tester.startGesture(const Offset(180, 480));
        await pull.moveBy(const Offset(0, -400));
        await tester.pump();
        expect(find.text('松手进入下一章'), findsOneWidget);
        if (key) {
          await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
          await _settle(tester);
          expect(find.text('松手进入下一章'), findsNothing);
          expect(_firstPage(tester), bounds);
        }
        await pull.up();
        await _settle(tester);
        expect(find.text('本章尚未下载'), findsOneWidget);
        expect(tester.getRect(footer).bottom, closeTo(730, .01));
        expect(_firstPage(tester), bounds);
        expect(reader.baseImage(0), same(image));
        expect(reader.session, same(current));
        expect(workspace.releasedChapters, isNot(contains(1)));
        await reader.flushProgress();
        final kept = workspace.commits.last.anchor;
        expect((kept.pageIndex, kept.x, kept.y), (anchor.pageIndex, anchor.x, anchor.y));
        final reverse = await tester.startGesture(center);
        await reverse.moveBy(const Offset(0, 60));
        await tester.pump();
        expect(tester.getRect(footer).bottom, greaterThan(730));
        await reverse.up();
        await _settle(tester);
        expect(workspace.opened, [1, 2]);
        expect(reader.session, same(current));
        hideCampusToast();
        await tester.pump(kDoubleTapMinTime);
        await close(tester);
      });
    }

    testWidgets('${mode.name} 连续短页逐页读屏跨帧保持焦点，续读后主动滚动才恢复跟随', (tester) async {
      workspace
        ..prefs = workspace.prefs.copyWith(mode: mode)
        ..probe = const MangaReaderPageProbe(width: 320, height: 280)
        ..pageCount = 3;
      const size = Size(320, 640);
      await open(tester, size: size);
      final reader = _reader(tester);
      reader.jumpToPage(2);
      await _tile(tester, workspace, 2);
      await _settle(tester);
      expect(reader.pageIndex, 2);
      for (final target in [1, 0, 1]) {
        final action = target < reader.pageIndex ? ui.SemanticsAction.decrease : ui.SemanticsAction.increase;
        await performAction(tester, '阅读进度', action);
        await _tile(tester, workspace, target);
        await tester.pump(const Duration(milliseconds: 64));
        await reader.flushProgress();
        expect(reader.pageIndex, target);
        expect(workspace.commits.last.anchor.pageIndex, target);
        expect(tester.getSemantics(find.bySemanticsLabel('阅读进度')).value, '第 ${target + 1} 页，共 3 页');
      }
      expect(reader.canAutoScroll, isFalse, reason: '末页在屏内，正文已不能向下滚动');
      await close(tester);
      workspace.anchor = workspace.commits.last.anchor;
      await open(tester, size: size);
      await _tile(tester, workspace, 1);
      await _tile(tester, workspace, 2);
      await _settle(tester);
      final resumed = _reader(tester);
      expect(resumed.pageIndex, 1);
      await tester.sendEventToBinding(PointerScrollEvent(
        position: tester.getCenter(_viewport),
        scrollDelta: const Offset(0, 50),
      ));
      await _settle(tester);
      expect(resumed.pageIndex, 2);
      await close(tester);
    });

    testWidgets('${mode.name} 320dp 两倍字号的常驻信息栏在换章卡入屏时隐藏，退出后恢复', (tester) async {
      workspace.prefs = workspace.prefs.copyWith(mode: mode, showInfoBar: true);
      workspace.probe = const MangaReaderPageProbe(width: 320, height: 1000);
      workspace.missingAfter = 2;
      workspace.pageCount = 1001;
      tester.view.viewPadding = const FakeViewPadding(bottom: 28);
      await open(tester, size: const Size(320, 640), scale: 2);
      await _tile(tester, workspace, 0);
      final reader = _reader(tester);
      reader.hideOverlay();
      reader.jumpToPage(workspace.pageCount - 1);
      await _tile(tester, workspace, workspace.pageCount - 1);
      await _settle(tester);
      final info = find.byKey(const ValueKey('manga-reader-info-bar'));
      final footer = find.byKey(const ValueKey('manga-reader-inline-footer'));
      final counter = find.descendant(of: info, matching: find.byType(Text));
      expect(tester.widget<Text>(counter).data, contains('\n'));
      expect(footer, findsNothing);
      Future<void> wheel(double dy) async {
        await tester.sendEventToBinding(PointerScrollEvent(position: tester.getCenter(_viewport), scrollDelta: Offset(0, dy)));
        await tester.pump();
      }

      await wheel(400);
      expect(footer, findsOneWidget);
      expect(info, findsNothing);
      await wheel(220);
      expect(info, findsNothing);
      expect(tester.getRect(footer).bottom, closeTo(640, .01));
      final button = find.text('进入下一章').hitTestable();
      expect(button, findsOneWidget);
      final hint = tester.getRect(find.text('继续上拉进入下一章'));
      expect(tester.getRect(button).bottom, lessThanOrEqualTo(hint.top));
      expect(hint.bottom, lessThanOrEqualTo(640 - 28));
      await wheel(-300);
      expect(footer, findsNothing);
      expect(info, findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  }

  for (final position in MangaProgressPosition.values) {
    testWidgets('${position.name} 进度条按住只预览，松手才跳页', (tester) async {
      workspace.prefs = workspace.prefs.copyWith(progressPosition: position);
      await open(tester);
      await _tile(tester, workspace, 0);
      final center = tester.getCenter(_progress);
      if (position == MangaProgressPosition.verticalLeft) expect(center.dx, lessThan(100));
      if (position == MangaProgressPosition.verticalRight) expect(center.dx, greaterThan(300));
      final drag = await tester.startGesture(center);
      await tester.pump();
      final bubble = find.byKey(const ValueKey('manga-reader-scrub-preview'));
      expect(find.descendant(of: bubble, matching: find.text('第 4 / 7 页')), findsOneWidget);
      expect(find.text(position == MangaProgressPosition.horizontal ? '4' : '4 / 7'), findsOneWidget);
      expect(_reader(tester).pageIndex, 0);
      await drag.up();
      await _tile(tester, workspace, 3);
      await _settle(tester);
      expect(bubble, findsNothing);
      expect(_reader(tester).pageIndex, 3);
      expect(find.text(position == MangaProgressPosition.horizontal ? '4' : '4 / 7'), findsOneWidget);
      final cancel = await tester.startGesture(center);
      await cancel.moveBy(position == MangaProgressPosition.horizontal ? const Offset(45, 0) : const Offset(0, 90));
      await tester.pump();
      expect(find.text(position == MangaProgressPosition.horizontal ? '4' : '4 / 7'), findsNothing);
      await cancel.cancel();
      await _settle(tester);
      expect(bubble, findsNothing);
      expect(_reader(tester).pageIndex, 3);
      expect(find.text(position == MangaProgressPosition.horizontal ? '4' : '4 / 7'), findsOneWidget);
      await close(tester);
    });
  }

  testWidgets('折叠屏展开后自动切换双页，实际绘制避开偏心竖向铰链', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(doublePageMode: MangaDoublePageMode.wide, doublePageCoverAlone: false);
    await open(tester);
    await _tile(tester, workspace, 0);
    expect(_reader(tester).pageIndex, 0);
    expect(find.byTooltip('双页纠偏'), findsNothing);
    tester.view.physicalSize = const Size(760, 800);
    tester.view.displayFeatures = const [
      ui.DisplayFeature(
        bounds: Rect.fromLTWH(310, 0, 32, 800),
        type: ui.DisplayFeatureType.hinge,
        state: ui.DisplayFeatureState.postureFlat,
      ),
    ];
    await _settle(tester);
    await _tile(tester, workspace, 1);
    expect(find.byTooltip('双页纠偏').hitTestable(), findsOneWidget);
    expect(await _pixel(tester, x: .2), (255, 0, 0));
    expect(await _pixel(tester, x: .43), (0, 0, 0));
    expect(await _pixel(tester, x: .75), (0, 255, 0));
    tester.view.resetDisplayFeatures();
    await _settle(tester);
    expect(await _pixel(tester, x: .43), (255, 0, 0));
    await close(tester);
  });

  testWidgets('双页按 RTL 右起，长按左侧仅设置左页为封面，纠偏改为单独首页', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(
      mode: MangaReadingMode.rtl,
      doublePageMode: MangaDoublePageMode.always,
      doublePageCoverAlone: false,
    );
    await open(tester);
    await _tile(tester, workspace, 0);
    await _tile(tester, workspace, 1);
    expect(await _pixel(tester, x: .75), (255, 0, 0));
    expect(await _pixel(tester, x: .25), (0, 255, 0));
    expect(_reader(tester).pageIndex, 1);
    await tester.longPressAt(tester.getCenter(_viewport) - const Offset(100, 0));
    await _settle(tester);
    await _tap(tester, find.text('设为封面'));
    expect(workspace.covers, isEmpty);
    await _tap(tester, find.text('设置'));
    expect(workspace.covers, [(11, 1, 1)]);
    await _tap(tester, find.byTooltip('双页纠偏'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(workspace.book.doublePageShift, isTrue);
    expect(_reader(tester).pageIndex, 0);
    expect(await _pixel(tester, x: .25), (255, 0, 0));
    await close(tester);
  });

  for (final mode in [MangaReadingMode.ltr, MangaReadingMode.rtl]) {
    testWidgets('${mode.name} 末章双页读屏退到组首页，末组与过渡卡都停用自动滚动和常亮', (tester) async {
      workspace
        ..prefs = workspace.prefs.copyWith(
          mode: mode,
          doublePageMode: MangaDoublePageMode.always,
          doublePageCoverAlone: false,
          keepScreenOn: false,
          autoScrollSeconds: 1,
        )
        ..chapterCount = 1
        ..pageCount = 4;
      await open(tester);
      final reader = _reader(tester);
      reader.jumpToPage(3);
      await _tile(tester, workspace, 2);
      await _tile(tester, workspace, 3);
      await _settle(tester);
      expect(reader.pageIndex, 3);
      await performAction(tester, '阅读进度', ui.SemanticsAction.decrease);
      expect(reader.pageIndex, 2);
      final auto = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '自动滚动');
      expect(tester.widget<IconButton>(auto).onPressed, isNull);
      reader.step(true);
      await _settle(tester);
      expect(find.text('后面没有章节了'), findsOneWidget);
      reader.toggleOverlay();
      await _settle(tester);
      expect(tester.widget<IconButton>(auto).onPressed, isNull);
      reader.toggleAutoScroll();
      await tester.pump(const Duration(seconds: 4));
      expect(reader.autoScrolling, isFalse);
      expect(reader.overlayVisible, isTrue);
      expect(awake.on, isFalse);
      expect(workspace.opened, [1]);
      await close(tester);
    });

    testWidgets('${mode.name} 双页读屏从第四页逐页退回上一组，视口回写与续读锚点都保留目标', (tester) async {
      workspace.prefs = workspace.prefs.copyWith(
        mode: mode,
        doublePageMode: MangaDoublePageMode.always,
        doublePageCoverAlone: false,
      );
      await open(tester);
      final reader = _reader(tester);
      reader.jumpToPage(3);
      await _tile(tester, workspace, 2);
      await _tile(tester, workspace, 3);
      await _settle(tester);
      expect(reader.pageIndex, 3);
      for (final target in [2, 1, 0, 1, 2]) {
        final action = target < reader.pageIndex ? ui.SemanticsAction.decrease : ui.SemanticsAction.increase;
        await performAction(tester, '阅读进度', action);
        await _tile(tester, workspace, target);
        await tester.pump();
        await reader.flushProgress();
        expect(reader.pageIndex, target);
        expect(workspace.commits.last.anchor.pageIndex, target);
        expect(find.bySemanticsLabel(target < 2 ? '第 1 至 2 页' : '第 3 至 4 页'), findsOneWidget);
        expect(tester.getSemantics(find.bySemanticsLabel('阅读进度')).value, '第 ${target + 1} 页，共 $_pages 页');
      }
      await close(tester);
      workspace.anchor = workspace.commits.last.anchor;
      await open(tester);
      await _tile(tester, workspace, 2);
      await _tile(tester, workspace, 3);
      await _settle(tester);
      expect(_reader(tester).pageIndex, 2, reason: '重新进入时保留本组前一页的读屏锚点');
      await close(tester);
    });

    testWidgets('${mode.name} 同屏双页各有长按语义，伙伴页离屏时画布只操作当前可见页', (tester) async {
      workspace.probe = const MangaReaderPageProbe(width: 800, height: 800);
      workspace.prefs = workspace.prefs.copyWith(
        mode: mode,
        doublePageMode: MangaDoublePageMode.always,
        doublePageCoverAlone: false,
      );
      await open(tester);
      final reader = _reader(tester);
      await _tile(tester, workspace, 0);
      await _tile(tester, workspace, 1);
      await _settle(tester);
      Future<void> checkAction(String label, int page) async {
        await performAction(tester, label, ui.SemanticsAction.longPress);
        expect(find.text('第 $page 页'), findsOneWidget);
        expect(find.text('设为封面'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await _settle(tester);
      }

      await checkAction('第 1 页', 1);
      await checkAction('第 2 页', 2);
      await reader.updatePreferences(reader.preferences.copyWith(scaleMode: MangaScaleMode.fitHeight));
      reader.jumpToPage(0);
      await _settle(tester);
      expect(await _pixel(tester), (255, 0, 0));
      await checkAction('第 1 至 2 页', 1);
      await performAction(tester, '阅读进度', ui.SemanticsAction.increase);
      expect(await _pixel(tester), (0, 255, 0));
      await checkAction('第 1 至 2 页', 2);
      await close(tester);
    });

    testWidgets('${mode.name} 双页适高跳到末组，屏外末页底图不记进度，读至末沿才完成', (tester) async {
      workspace.pageCount = 2;
      workspace.probe = const MangaReaderPageProbe(width: 800, height: 800);
      workspace.prefs = workspace.prefs.copyWith(
        mode: mode,
        doublePageMode: MangaDoublePageMode.always,
        doublePageCoverAlone: false,
        scaleMode: MangaScaleMode.fitHeight,
      );
      await open(tester);
      final reader = _reader(tester);
      tester.view.physicalSize = const Size(400, 800);
      reader.jumpToPage(1);
      await _tile(tester, workspace, 1);
      await _settle(tester);
      await reader.flushProgress();
      expect(await _pixel(tester), (255, 0, 0));
      expect(reader.baseImage(1), isNotNull);
      expect(workspace.commits.last.anchor.pageIndex, 0);
      for (var i = 0; i < 3; i++) {
        expect(workspace.commits.any((c) => c.completed), isFalse);
        reader.step(true);
        await _settle(tester);
      }
      expect(await _pixel(tester), (0, 255, 0));
      expect(workspace.commits.where((c) => c.completed).single.anchor.pageIndex, 1);
      await close(tester);
    });
  }

  testWidgets('末页旋转重排并放大后，底边和阅读方向末沿都到达才完成', (tester) async {
    workspace.pageCount = 1;
    workspace.prefs = workspace.prefs.copyWith(scaleMode: MangaScaleMode.fitHeight);
    workspace.probe = const MangaReaderPageProbe(width: 1600, height: 700);
    await open(tester);
    await _tile(tester, workspace, 0);
    tester.view.physicalSize = const Size(800, 400);
    await _settle(tester);
    final center = tester.getCenter(_viewport);
    await _doubleTapCanvas(tester, center);
    await tester.dragFrom(const Offset(780, 200), const Offset(-760, 0));
    await _settle(tester);
    expect(_firstPage(tester).right, closeTo(800, .01));
    expect(_firstPage(tester).bottom, greaterThan(400));
    final reader = _reader(tester);
    await reader.flushProgress();
    expect(workspace.commits.any((c) => c.completed), isFalse);
    final finger = await tester.startGesture(const Offset(440, 320));
    await finger.moveBy(const Offset(0, -260));
    await tester.pump(kDoubleTapMinTime);
    expect(_firstPage(tester).bottom, closeTo(400, .01));
    expect(workspace.commits.any((c) => c.completed), isFalse);
    await finger.up();
    await _settle(tester);
    expect(_firstPage(tester).bottom, closeTo(400, .01));
    expect(workspace.commits.where((c) => c.completed), hasLength(1));
    await close(tester);
  });

  testWidgets('封面独占后末组有一页损坏，重试绘出两页才完成', (tester) async {
    workspace.pageCount = 3;
    workspace.errorIndex = 1;
    workspace.pageError = const FormatException('损坏的伙伴页');
    workspace.prefs = workspace.prefs.copyWith(doublePageMode: MangaDoublePageMode.always);
    await open(tester);
    final reader = _reader(tester);
    reader.jumpToPage(2);
    await _tile(tester, workspace, 2);
    await _settle(tester);
    expect(find.text('重新加载'), findsOneWidget);
    await reader.flushProgress();
    expect(workspace.commits.any((c) => c.completed), isFalse);
    workspace.pageError = null;
    await _tapCanvas(tester, tester.getCenter(find.text('重新加载')));
    await _tile(tester, workspace, 1);
    expect(await _pixel(tester, x: .25), (0, 255, 0));
    expect(workspace.commits.where((c) => c.completed).single.anchor.pageIndex, 2);
    await close(tester);
  });

  testWidgets('伙伴页探测迟到后变成独立宽图，临时双页不能提前记为完读', (tester) async {
    final partner = Completer<MangaReaderPageProbe>();
    workspace.pageCount = 3;
    workspace.delayedPartner = partner.future;
    workspace.prefs = workspace.prefs.copyWith(doublePageMode: MangaDoublePageMode.always);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    reader.step(true);
    await _tile(tester, workspace, 2);
    await tester.pump(const Duration(milliseconds: 300));
    expect(reader.probe(1), isNull);
    partner.complete(const MangaReaderPageProbe(width: 640, height: 320));
    await _settle(tester);
    expect(reader.pageIndex, 1);
    await reader.flushProgress();
    expect(workspace.commits.any((c) => c.completed), isFalse);
    reader.step(true);
    await _settle(tester);
    expect(workspace.commits.where((c) => c.completed).single.anchor.pageIndex, 2);
    await close(tester);
  });

  testWidgets('末页更改拆半方向后按新顺序显示两半才完成', (tester) async {
    workspace.pageCount = 1;
    workspace.probe = const MangaReaderPageProbe(width: 511, height: 300);
    workspace.prefs = workspace.prefs.copyWith(widePageMode: MangaWidePageMode.split);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    expect(await _pixel(tester), (255, 0, 0));
    await reader.updatePreferences(reader.preferences.copyWith(widePageMode: MangaWidePageMode.splitReverse));
    await _settle(tester);
    await reader.flushProgress();
    expect(await _pixel(tester), (0, 0, 255));
    expect(workspace.commits.any((c) => c.completed), isFalse);
    reader.step(true);
    await _settle(tester);
    expect(await _pixel(tester), (255, 0, 0));
    expect(workspace.commits.where((c) => c.completed).single.anchor.half, PageHalf.left);
    await close(tester);
  });

  testWidgets('奇数宽图拆分按半页上报，旋转使用原图左右两侧', (tester) async {
    workspace.probe = const MangaReaderPageProbe(width: 511, height: 300);
    workspace.prefs = workspace.prefs.copyWith(widePageMode: MangaWidePageMode.split);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    expect(await _pixel(tester), (255, 0, 0));
    reader.step(true);
    await _settle(tester);
    expect(await _pixel(tester), (0, 0, 255));
    await reader.flushProgress();
    expect(workspace.commits.last.anchor.half, PageHalf.right);
    expect(workspace.commits.last.anchor.x, greaterThan(0.5));
    expect(workspace.commits.last.anchor.pageIndex, 0);
    await reader.updatePreferences(reader.preferences.copyWith(widePageMode: MangaWidePageMode.rotateCw));
    await _settle(tester);
    expect(await _pixel(tester, y: .25), (255, 0, 0));
    expect(await _pixel(tester, y: .75), (0, 0, 255));
    await close(tester);
  });

  testWidgets('章末过渡显示缺章，可退回或确认继续下一章', (tester) async {
    workspace.missingAfter = 3;
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    reader.jumpToPage(_pages - 1);
    await _tile(tester, workspace, _pages - 1);
    reader.step(true);
    await _settle(tester);
    expect(find.text('中间缺少 3 章'), findsOneWidget);
    expect(find.textContaining('合成第2话'), findsOneWidget);
    await _tapCanvas(tester, tester.getCenter(find.text('返回本章')));
    expect(find.text('中间缺少 3 章'), findsNothing);
    expect(reader.session!.chapter.id, 1);
    expect(reader.pageIndex, _pages - 1);
    reader.step(true);
    await _settle(tester);
    await _tapCanvas(tester, tester.getCenter(find.text('进入下一章')));
    await _tile(tester, workspace, 0);
    expect(reader.session!.chapter.id, 2);
    expect(reader.pageIndex, 0);
    await close(tester);
  });

  testWidgets('条漫惯性滚动时首次轻触只刹停，再点才展开工具栏', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(mode: MangaReadingMode.webtoon);
    workspace.probe = const MangaReaderPageProbe(width: 412, height: 4096);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    final center = tester.getCenter(_viewport);
    await tester.flingFrom(center, const Offset(0, -240), 2400);
    await tester.pump();
    final released = _firstPage(tester).top;
    await tester.pump(const Duration(milliseconds: 32));
    final moving = _firstPage(tester).top;
    expect(moving, lessThan(released));
    await _tapCanvas(tester, center);
    expect(_firstPage(tester).top, moving);
    expect(reader.overlayVisible, isFalse);
    await _tapCanvas(tester, center);
    expect(reader.overlayVisible, isTrue);
    await close(tester);
  });

  testWidgets('条漫自动滚动按每帧间隔和本书速度位移，长帧限幅，首触热区只暂停', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(mode: MangaReadingMode.webtoon);
    workspace.book = const MangaBookReaderSettings(autoScrollSeconds: 2);
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    reader.toggleAutoScroll();
    await tester.pump();
    await tester.pump();
    final height = tester.getSize(_viewport).height;
    for (final micros in [8333, 11111, 16667, 500000]) {
      final top = _firstPage(tester).top;
      await tester.pump(Duration(microseconds: micros));
      expect(top - _firstPage(tester).top, closeTo(height * micros.clamp(0, 100000) / 2000000, .001));
    }
    final top = _firstPage(tester).top;
    final touch = await tester.startGesture(tester.getCenter(_viewport) + const Offset(170, 0));
    expect(reader.autoScrolling, isFalse);
    await touch.up();
    await tester.pump(const Duration(milliseconds: 400));
    await _settle(tester);
    expect(_firstPage(tester).top, top);
    expect(reader.pageIndex, 0);
    expect(reader.overlayVisible, isFalse);
    await close(tester);
  });

  for (final mode in [MangaReadingMode.continuousVertical, MangaReadingMode.webtoon]) {
    testWidgets('${mode.name} 末页仍能滚动，抵达正文末端禁用按钮，滚回同页后恢复', (tester) async {
      workspace.prefs = workspace.prefs.copyWith(mode: mode);
      workspace.probe = const MangaReaderPageProbe(width: 412, height: 1000);
      await open(tester);
      final reader = _reader(tester);
      reader.jumpToPage(_pages - 1);
      await _tile(tester, workspace, _pages - 1);
      await _settle(tester);
      final auto = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '自动滚动');
      bool enabled() => tester.widget<IconButton>(auto).onPressed != null;
      Future<void> scroll(double dy) async {
        await tester.sendEventToBinding(PointerScrollEvent(position: tester.getCenter(_viewport), scrollDelta: Offset(0, dy)));
        await _settle(tester);
        reader.toggleOverlay();
        await _settle(tester);
        expect(reader.pageIndex, _pages - 1);
      }

      expect(enabled(), isTrue);
      await scroll(180);
      expect(_firstPage(tester).bottom, closeTo(tester.getSize(_viewport).height, .01));
      expect(enabled(), isFalse);
      reader.toggleAutoScroll();
      expect(reader.autoScrolling, isFalse);
      expect(reader.overlayVisible, isTrue);
      await scroll(-80);
      expect(enabled(), isTrue);
      reader.toggleAutoScroll();
      expect(reader.autoScrolling, isTrue);
      reader.pauseAutoScroll();
      await close(tester);
    });
  }

  testWidgets('条漫自动滚动停在正文末端，不进入章节提示', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(mode: MangaReadingMode.webtoon, autoScrollSeconds: 1);
    workspace.probe = const MangaReaderPageProbe(width: 412, height: 834);
    await open(tester);
    final reader = _reader(tester);
    reader.jumpToPage(_pages - 1);
    await _tile(tester, workspace, _pages - 1);
    reader.toggleAutoScroll();
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(_firstPage(tester).bottom, closeTo(820, .01));
    expect(find.byKey(const ValueKey('manga-reader-inline-footer')), findsNothing);
    expect(reader.autoScrolling, isFalse);
    await close(tester);
  });

  testWidgets('自动翻页触屏立即暂停，松开后不自行恢复', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(autoScrollSeconds: 2);
    await open(tester);
    await _tile(tester, workspace, 0);
    await _tap(tester, find.byTooltip('自动滚动'));
    final reader = _reader(tester);
    expect(reader.autoScrolling, isTrue);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(reader.pageIndex, 1);
    final touch = await tester.startGesture(tester.getCenter(_viewport));
    await tester.pump();
    expect(reader.autoScrolling, isFalse);
    await touch.up();
    await tester.pump(const Duration(seconds: 5));
    expect(reader.pageIndex, 1);
    expect(reader.overlayVisible, isFalse);
    await close(tester);
  });

  testWidgets('滤镜叠在瓦片上，灰阶、反色、负亮度均改变画面像素，退出重置亮度', (tester) async {
    await open(tester);
    await _tile(tester, workspace, 0);
    expect(await _pixel(tester), (255, 0, 0));
    final reader = _reader(tester);
    await reader.updatePreferences(reader.preferences.copyWith(grayscale: true));
    await _settle(tester);
    final gray = await _pixel(tester);
    expect(gray.$1, inExclusiveRange(5, 120));
    expect(gray.$1, gray.$2);
    expect(gray.$2, gray.$3);
    await reader.updatePreferences(reader.preferences.copyWith(grayscale: false, invertColors: true));
    await _settle(tester);
    expect(await _pixel(tester), (0, 255, 255));
    await reader.updatePreferences(reader.preferences.copyWith(customBrightness: true, brightness: -0.5));
    await _settle(tester);
    final dim = await _pixel(tester);
    expect(dim.$1, 0);
    expect(dim.$2, inExclusiveRange(0, 240));
    expect(dim.$3, dim.$2);
    await reader.updatePreferences(reader.preferences.copyWith(brightness: 0.75));
    await _settle(tester);
    expect(brightnessCalls.last.method, 'setApplicationScreenBrightness');
    expect(brightnessCalls.last.arguments, {'brightness': 0.75});
    await close(tester);
    expect(brightnessCalls.last.method, 'resetApplicationScreenBrightness');
  });

  for (final (label, palette) in [('重新加载', CampusPalette.values.first), ('进行验证', CampusPalette.darkValues.first)]) {
    testWidgets('「$label」的文字、图标和底色跟随阅读背景', (tester) async {
      workspace.pageError = label == '重新加载'
          ? const FormatException('损坏的测试页')
          : MangaRemoteException(
              '需要验证',
              code: MangaErrorCode.challengeRequired,
              challenge: MangaChallengeRequest(
                sourceId: 'example',
                sourceName: '合成图源',
                targetUrl: Uri.https('books.example.org', '/'),
                reason: MangaChallengeReason.protectedPage,
              ),
            );
      await open(tester, palette: palette);
      final reader = _reader(tester);
      for (final (background, dark) in [
        (MangaReaderBackground.black, true),
        (MangaReaderBackground.gray, true),
        (MangaReaderBackground.white, false),
        (MangaReaderBackground.auto, palette.isDark),
      ]) {
        await reader.updatePreferences(reader.preferences.copyWith(background: background));
        await _settle(tester);
        final text = find.text(label);
        final icon = find.descendant(of: _viewport, matching: find.byType(Icon));
        final foreground = dark ? Colors.white : palette.onSurface;
        for (final target in [text, icon]) {
          final glyphs = find.descendant(of: target, matching: find.byType(RichText));
          expect(tester.renderObject<RenderParagraph>(glyphs).text.style?.color, foreground, reason: background.name);
        }
        expect(
          tester.element(text).findAncestorWidgetOfExactType<Material>()!.color,
          !dark
              ? palette.surface
              : background == MangaReaderBackground.gray
              ? Colors.black.withValues(alpha: 0.55)
              : Colors.white.withValues(alpha: 0.16),
          reason: background.name,
        );
      }
      await close(tester);
    });
  }

  testWidgets('低内存条漫缩至 45% 后可同时绘出十二张短图，最下方有像素', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(mode: MangaReadingMode.webtoon, lowMemory: true);
    workspace.pageCount = 12;
    workspace.probe = const MangaReaderPageProbe(width: 400, height: 150);
    await open(tester);
    _reader(tester).hideOverlay();
    await _settle(tester);
    final width = _firstPage(tester).width;
    final left = await tester.startGesture(const Offset(60, 1), pointer: 1);
    final right = await tester.startGesture(const Offset(352, 1), pointer: 2);
    await left.moveBy(const Offset(126, 0));
    await right.moveBy(const Offset(-126, 0));
    await tester.pump();
    await left.up();
    await right.up();
    await _settle(tester);
    expect(_firstPage(tester).width, closeTo(width * .45, .01));
    final canvas = tester.widget<CustomPaint>(find.byKey(const ValueKey('reader-canvas')));
    expect((canvas.painter! as MangaReaderPainter).pages, hasLength(12));
    expect(await _pixel(tester, x: .45, y: .975), (255, 0, 0));
    await close(tester);
  });

  testWidgets('连续阅读能滚过损坏的第一页，第二页正常绘制', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(mode: MangaReadingMode.continuousVertical);
    workspace.pageError = const FormatException('损坏的测试页');
    await open(tester);
    await _settle(tester);
    expect(find.text('重新加载'), findsOneWidget);
    final reader = _reader(tester);
    final center = tester.getCenter(_viewport);
    for (var i = 0; i < 2; i++) {
      await tester.sendEventToBinding(PointerScrollEvent(position: center, scrollDelta: const Offset(0, 460)));
      await _settle(tester);
    }
    await _tile(tester, workspace, 1);
    expect(find.text('重新加载'), findsNothing);
    expect(reader.pageIndex, 1);
    expect(await _pixel(tester), (0, 255, 0));
    await close(tester);
  });

  testWidgets('读不到原图时不记进度，手动重载恢复后再写入', (tester) async {
    workspace.pageError = const FormatException('损坏的测试页');
    await open(tester);
    await _settle(tester);
    expect(find.text('重新加载'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(workspace.commits, isEmpty);
    final button = await _pixel(tester);
    expect(button.$1, greaterThan(0));
    final reader = _reader(tester);
    await reader.updatePreferences(reader.preferences.copyWith(customBrightness: true, brightness: -1));
    await _settle(tester);
    expect(await _pixel(tester), button, reason: '旧配置最低亮度也不能遮暗重试按钮');
    workspace.pageError = null;
    await _tap(tester, find.text('重新加载'));
    await _tile(tester, workspace, 0);
    expect((await _pixel(tester)).$1, closeTo(64, 1));
    await reader.updatePreferences(reader.preferences.copyWith(brightness: 0));
    await _settle(tester);
    expect(await _pixel(tester), (255, 0, 0));
    await close(tester);
    expect(workspace.commits.last.anchor.pageIndex, 0);
  });

  testWidgets('墨水屏刷新仅在翻页时闪白，设置半透明叠色后实际像素混合', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(eInk: true, filterColor: 0x800000ff);
    await open(tester);
    await _tile(tester, workspace, 0);
    final mixed = await _pixel(tester);
    expect(mixed.$1, closeTo(127, 1));
    expect(mixed.$2, 0);
    expect(mixed.$3, closeTo(128, 1));
    final reader = _reader(tester);
    reader.step(true);
    await _tile(tester, workspace, 1);
    await tester.pump();
    expect(await _pixel(tester), (255, 255, 255));
    await tester.pump(const Duration(milliseconds: 200));
    final restored = await _pixel(tester);
    expect(restored.$1, 0);
    expect(restored.$2, closeTo(127, 1));
    expect(restored.$3, closeTo(128, 1));
    await close(tester);
  });

  testWidgets('单漫快捷切换阅读模式和横屏，旧租约释放，离页退出沉浸', (tester) async {
    await open(tester, narrow: true);
    await _tile(tester, workspace, 0);
    await _tap(tester, find.byTooltip('阅读模式'));
    await _tap(tester, find.text('从右到左'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(workspace.book.mode, MangaReadingMode.rtl);
    expect(_reader(tester).mode, MangaReadingMode.rtl);
    await _tap(tester, find.byTooltip('屏幕方向'));
    await _tap(tester, find.text('横屏'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(workspace.book.orientation, MangaReaderOrientation.landscape);
    final active = display.leases.where((lease) => !lease.released).single;
    expect(active.orientation, DisplayOrientationRequest.landscape);
    expect(_reader(tester).overlayVisible, isTrue);
    expect(active.chrome, DisplayUiChrome.edgeToEdge);
    tester.view.physicalSize = const Size(730, 360);
    await _settle(tester);
    expect(find.byTooltip('阅读设置').hitTestable(), findsOneWidget);
    await close(tester);
  });

  testWidgets('隐身先等待安卓禁采，再显示内容，翻页、退后台和退出均不写进度', (tester) async {
    debugCampusOsOverride = CampusOs.android;
    addTearDown(() => debugCampusOsOverride = null);
    workspace.prefs = workspace.prefs.copyWith(incognito: true);
    final guard = display.guard = Completer<void>();
    await open(tester);
    expect(display.privacy.single.$2, isTrue);
    expect(_viewport, findsNothing);
    expect(find.text('合成第1话'), findsNothing);
    guard.complete();
    await tester.pump();
    await tester.pump();
    await _tile(tester, workspace, 0);
    expect(tester.widget<CampusPrivacyGuard>(find.byType(CampusPrivacyGuard)).enabled, isTrue);
    _reader(tester).jumpToPage(_pages - 1);
    await _tile(tester, workspace, _pages - 1);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(_reader(tester).pageIndex, _pages - 1);
    await pauseAndResume(tester);
    await close(tester);
    expect(display.privacy.last, (display.privacy.first.$1, false));
    expect(workspace.commits, isEmpty);
  });

  testWidgets('安卓隐身保护失败时保留遮挡，重试通过后才呈现内容', (tester) async {
    debugCampusOsOverride = CampusOs.android;
    addTearDown(() => debugCampusOsOverride = null);
    workspace.prefs = workspace.prefs.copyWith(incognito: true);
    display.guard = Completer<void>();
    await open(tester);
    display.guard!.completeError(StateError('未取得防截屏权限'));
    await tester.pump();
    await tester.pump();
    expect(_viewport, findsNothing);
    expect(find.text('合成第1话'), findsNothing);
    display.guard = null;
    await _tap(tester, find.text('重试'));
    await _tile(tester, workspace, 0);
    expect(display.privacy.where((entry) => entry.$2), hasLength(2));
    await close(tester);
    expect(display.privacy.last.$2, isFalse);
    expect(workspace.commits, isEmpty);
  });

  testWidgets('零宽折痕下封面确认和等待框限于右屏，鸿蒙无痕防窥作废在途确认', (tester) async {
    debugCampusOsOverride = CampusOs.ohos;
    debugCampusOhosOverride = true;
    const privacy = MethodChannel('superxd/anti_peep');
    const events = MethodChannel('superxd/anti_peep_events');
    messenger.setMockMethodCallHandler(privacy, (_) async => true);
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(privacy, null);
      messenger.setMockMethodCallHandler(events, null);
      debugCampusOsOverride = null;
      debugCampusOhosOverride = null;
    });
    tester.view.displayFeatures = [
      const ui.DisplayFeature(
        bounds: Rect.fromLTWH(420, 0, 0, 900),
        type: ui.DisplayFeatureType.fold,
        state: ui.DisplayFeatureState.postureFlat,
      ),
    ];
    workspace.prefs = workspace.prefs.copyWith(incognito: true);
    await open(tester, size: const Size(840, 900));
    await _tile(tester, workspace, 0);
    Future<void> signal(String event) async {
      await messenger.handlePlatformMessage(events.name, const StandardMethodCodec().encodeSuccessEnvelope(event), (_) {});
      await tester.pump();
      await tester.pump();
    }
    Future<void> confirm() async {
      await tester.longPressAt(const Offset(540, 450));
      await _settle(tester);
      await _tap(tester, find.text('设为封面'));
      expect(tester.getRect(find.byType(CampusGlassDialog)).left, greaterThanOrEqualTo(420));
    }
    await confirm();
    final action = find.text('设置');
    final touch = await tester.startGesture(tester.getCenter(action));
    await signal('hide');
    expect(action.hitTestable(), findsNothing);
    expect(find.text('已开启防窥遮罩'), findsNWidgets(2));
    await touch.up();
    await signal('pass');
    await _tap(tester, action);
    expect(workspace.covers, isEmpty);
    final waiting = workspace.coverGate = Completer<void>();
    await confirm();
    await tester.tap(action);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('设置封面'), findsOneWidget);
    expect(tester.getRect(find.byType(CampusGlassDialog)).left, greaterThanOrEqualTo(420));
    await signal('hide');
    expect(find.text('已开启防窥遮罩'), findsNWidgets(2));
    waiting.complete();
    await signal('pass');
    await _settle(tester);
    expect(workspace.covers, [(11, 1, 0)]);
    await close(tester);
  });

  testWidgets('鸿蒙隐身等待窗口、遮挡画布和弹层、取消拖动，整个生命周期不访问握姿通道', (tester) async {
    debugCampusOsOverride = CampusOs.ohos;
    debugCampusOhosOverride = true;
    final events = <String>[];
    const channels = [
      MethodChannel('superxd/anti_peep'),
      MethodChannel('superxd/anti_peep_events'),
      MethodChannel('superxd/smart_reach'),
      MethodChannel('superxd/smart_reach_events'),
    ];
    for (final channel in channels) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        events.add('${channel.name}/${call.method}');
        return channel == channels.first ? true : null;
      });
    }
    addTearDown(() {
      CampusSmartReach.resetForTest();
      for (final channel in channels) {
        messenger.setMockMethodCallHandler(channel, null);
      }
      debugCampusOsOverride = null;
      debugCampusOhosOverride = null;
    });
    workspace.prefs = workspace.prefs.copyWith(incognito: true);
    final guard = display.guard = Completer<void>();
    await open(tester, size: const Size(840, 900));
    expect(display.privacy.single.$2, isTrue);
    expect(_viewport, findsNothing);
    expect(find.text('合成第1话'), findsNothing);
    guard.complete();
    await tester.pump();
    await tester.pump();
    await _tile(tester, workspace, 0);
    expect(events, contains('superxd/anti_peep/pushPrivacy'));
    expect(events, contains('superxd/anti_peep_events/listen'));
    await _settle(tester);
    await verifyStationaryReader(tester);
    final reader = _reader(tester);
    Future<void> signal(String event) async {
      await messenger.handlePlatformMessage('superxd/anti_peep_events', const StandardMethodCodec().encodeSuccessEnvelope(event), (_) {});
      await tester.pump();
      await tester.pump();
    }

    final drag = await tester.startGesture(tester.getCenter(_progress));
    await tester.pump();
    expect(find.text('第 4 / 7 页'), findsOneWidget);
    await signal('hide');
    expect(find.text('已开启防窥遮罩'), findsOneWidget);
    expect(find.text('第 4 / 7 页'), findsNothing);
    await drag.up();
    await signal('pass');
    expect(reader.pageIndex, 0);
    expect(find.text('已开启防窥遮罩'), findsNothing);
    await _tap(tester, find.byTooltip('阅读模式'));
    final item = find.text('从右到左');
    expect(item.hitTestable(), findsOneWidget);
    await signal('hide');
    expect(item.hitTestable(), findsNothing);
    await signal('pass');
    await tester.tapAt(const Offset(20, 100));
    await _settle(tester);
    expect(item, findsNothing);
    expect(reader.mode, MangaReadingMode.ltr);
    for (final tip in ['章节目录', '阅读设置', '单页操作']) {
      if (tip == '单页操作') {
        await tester.longPressAt(tester.getCenter(_viewport));
        await _settle(tester);
      } else {
        await _tap(tester, find.byTooltip(tip));
      }
      final panel = find.byType(CampusSheetPanel);
      final target = tip == '章节目录' ? find.byKey(const ValueKey('manga-reader-chapter-2')) : find.byTooltip('关闭');
      expect(target.hitTestable(), findsOneWidget);
      final pressed = await tester.startGesture(tester.getCenter(target));
      await signal('hide');
      expect(find.text('已开启防窥遮罩'), findsNWidgets(2));
      expect(target.hitTestable(), findsNothing);
      await pressed.up();
      await signal('pass');
      expect(panel, findsOneWidget);
      expect(reader.session!.chapter.id, 1);
      await _tap(tester, find.byTooltip('关闭'));
    }
    workspace.chapterCount = 1;
    await _tap(tester, find.byTooltip('章节目录'));
    await signal('hide');
    expect(find.byTooltip('关闭').hitTestable(), findsNothing);
    await close(tester);
    expect(events, containsAllInOrder(['superxd/anti_peep_events/cancel', 'superxd/anti_peep/popPrivacy']));
    expect(events.where((e) => e.contains('smart_reach')), isEmpty);
    expect(display.privacy, [(display.privacy.first.$1, true), (display.privacy.first.$1, false)]);
    expect(workspace.commits, isEmpty);
  });

  testWidgets('设置三页签窄屏大字可用，无痕仅从更多页切换，滤镜立即生效', (tester) async {
    debugCampusOsOverride = CampusOs.android;
    addTearDown(() => debugCampusOsOverride = null);
    await open(tester, narrow: true);
    await _tile(tester, workspace, 0);
    await _tap(tester, find.byTooltip('阅读设置'));
    expect(find.text('模式'), findsOneWidget);
    await _tap(tester, find.text('通用'));
    expect(find.text('隐身阅读'), findsNothing);
    expect(find.text('无痕模式'), findsNothing);
    expect(workspace.prefs.incognito, isFalse);
    await _tap(tester, find.text('滤镜与显示'));
    await _tap(tester, find.text('灰阶'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(workspace.prefs.grayscale, isTrue);
    await _tap(tester, find.byTooltip('关闭'));
    expect(find.text('灰阶'), findsNothing);
    await close(tester);
  });

  for (final (scenario, rejected, movedOn) in [
    ('系统返回，写入被拒', true, false),
    ('按钮返回，写入异常', false, false),
    ('系统返回，写入完成前另开页面', true, true),
  ]) {
    testWidgets('$scenario，退场进度只向仍在前台的调用页反馈', (tester) async {
      const origin = Text('阅读入口');
      await open(tester, home: const Scaffold(body: origin));
      final navigator = Navigator.of(tester.element(find.byWidget(origin)));
      unawaited(navigator.push(CampusPageRoute<void>(
        builder: (_) => MangaReaderPage(runtime: runtime, service: service, chapterId: 1),
      )));
      await _settle(tester);
      final reader = _reader(tester);
      final progress = workspace.progress = Completer<MangaWriteOutcome>();
      reader.jumpToPage(1);
      await _tile(tester, workspace, 1);
      expect(workspace.commits, isEmpty);
      if (rejected) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.byTooltip('返回'));
      }
      await _settle(tester);
      expect(_viewport, findsNothing);
      expect(find.byWidget(origin), findsOneWidget);
      expect(workspace.commits.single.anchor.pageIndex, 1);
      if (movedOn) {
        unawaited(navigator.push(CampusPageRoute<void>(builder: (_) => const Scaffold(body: Text('另一页')))));
        await _settle(tester);
      }
      if (rejected) {
        progress.complete(MangaWriteOutcome.rejected);
      } else {
        progress.completeError(StateError('写入异常'));
      }
      await _waitForClose(tester, reader);
      await _settle(tester);
      expect(workspace.commits, hasLength(1));
      if (movedOn) {
        expect(find.text('另一页'), findsOneWidget);
        expect(find.textContaining('阅读进度保存'), findsNothing);
      } else {
        expect(find.text(rejected ? '阅读进度保存失败' : '阅读进度保存结果未知，请核对'), findsOneWidget);
      }
      await close(tester);
    });
  }

  testWidgets('翻页防抖，后台与换章立即写锚点，恢复前台后可继续读，末页即时标记', (tester) async {
    await open(tester);
    await _tile(tester, workspace, 0);
    final reader = _reader(tester);
    expect(awake.on, isTrue);
    reader.jumpToPage(1);
    await _tile(tester, workspace, 1);
    await tester.pump(const Duration(seconds: 1));
    reader.jumpToPage(2);
    await _tile(tester, workspace, 2);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(workspace.commits, isEmpty);
    await tester.pump(const Duration(milliseconds: 500));
    expect(workspace.commits.single.anchor.pageIndex, 2);
    reader.jumpToPage(3);
    await _tile(tester, workspace, 3);
    await pauseAndResume(
      tester,
      paused: () {
        expect(workspace.commits.last.anchor.pageIndex, 3);
        expect(awake.on, isFalse);
      },
    );
    reader.jumpToPage(4);
    await _tile(tester, workspace, 4);
    await _tap(tester, find.byTooltip('下一章'));
    await _tile(tester, workspace, 0);
    expect(workspace.commits.last.chapterId, 1);
    expect(workspace.commits.last.anchor.pageIndex, 4);
    expect(reader.session!.chapter.id, 2);
    reader.jumpToPage(_pages - 1);
    await _tile(tester, workspace, _pages - 1);
    await tester.pump();
    expect(workspace.commits.last.chapterId, 2);
    expect(workspace.commits.last.completed, isTrue);
    await close(tester);
  });

  testWidgets('音量反向与 RTL 翻页，关闭硬件接管后不吞按键，打开设置时不能继续翻页', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(volumeKeys: true, invertVolume: true, mode: MangaReadingMode.rtl);
    await open(tester);
    final reader = _reader(tester);
    await _tile(tester, workspace, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.audioVolumeUp);
    await _settle(tester);
    expect(reader.pageIndex, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await _tile(tester, workspace, 2);
    expect(reader.pageIndex, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.audioVolumeDown);
    await _settle(tester);
    expect(reader.pageIndex, 1);
    expect(reader.overlayVisible, isFalse);
    await _tapCanvas(tester, tester.getCenter(_viewport));
    await _tap(tester, find.byTooltip('阅读设置'));
    await tester.sendKeyEvent(LogicalKeyboardKey.audioVolumeDown);
    await _settle(tester);
    expect(reader.pageIndex, 1);
    await _tap(tester, find.byTooltip('关闭'));
    await reader.updatePreferences(reader.preferences.copyWith(volumeKeys: false));
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.audioVolumeUp), isFalse);
    await _settle(tester);
    expect(reader.pageIndex, 1);
    await close(tester);
  });

  testWidgets('真横屏、反向竖屏和普通系统栏快速切换，最终只保留最新租约', (tester) async {
    await open(tester);
    final reader = _reader(tester);
    await _tile(tester, workspace, 0);
    for (final mode in [...MangaReaderOrientation.values, ...MangaReaderOrientation.values]) {
      unawaited(reader.updateBook(reader.book.copyWith(orientation: mode)));
    }
    await reader.updatePreferences(reader.preferences.copyWith(fullscreen: false));
    await _settle(tester);
    final lease = display.leases.where((l) => !l.released).single;
    expect(lease.orientation, DisplayOrientationRequest.reversePortrait);
    expect(lease.chrome, DisplayUiChrome.edgeToEdge);
    await close(tester);
  });

  testWidgets('用户还在等待保护时退页，后续回包不能重新上屏', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(incognito: true);
    display.guard = Completer<void>();
    await open(tester);
    expect(_viewport, findsNothing);
    await close(tester);
    expect(display.privacy.last.$2, isFalse);
    display.guard!.complete();
    await tester.pump();
    expect(display.privacy.last.$2, isFalse);
    expect(workspace.handles, isEmpty);
  });

  testWidgets('iOS 页面横向右滑优先 RTL 翻页', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(mode: MangaReadingMode.rtl);
    await open(
      tester,
      home: MangaDetailPage(runtime: runtime, service: service, mangaId: 11),
    );
    await _tap(tester, find.text('开始阅读'));
    await _tile(tester, workspace, 0);
    final center = tester.getCenter(_viewport);
    await tester.timedDragFrom(center - const Offset(140, 0), const Offset(280, 0), const Duration(milliseconds: 900));
    await _settle(tester);
    expect(_viewport, findsOneWidget);
    expect(_reader(tester).pageIndex, 1);
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('超长条漫从原图锚点恢复，向下滚动只解新增瓦片，离页保存新坐标', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(mode: MangaReadingMode.webtoon);
    workspace.probe = const MangaReaderPageProbe(width: 412, height: 100000);
    workspace.anchor = const MangaChapterAnchor(pageIndex: 2, revision: 'revision-1', sequence: 10, y: 0.6);
    await open(tester);
    await _tile(tester, workspace, 2);
    final reader = _reader(tester);
    expect(reader.pageIndex, 2);
    List<MangaReaderTileSpec> tiles() => workspace.handles.where((h) => h.index == 2).expand((h) => h.specs).toList();
    expect(tiles().any((spec) => (spec.core.y - 60000).abs() < 1024), isTrue);
    await tester.timedDragFrom(const Offset(206, 670), const Offset(0, -500), const Duration(milliseconds: 500));
    await _settle(tester);
    final prior = tester.state(_viewport);
    display.guard = Completer<void>();
    reader.setIncognito(true);
    await tester.pump();
    expect(_viewport, findsNothing);
    expect(find.text('合成第1话'), findsNothing);
    display.guard!.complete();
    await _settle(tester);
    expect(tester.state(_viewport), same(prior));
    final before = workspace.commits.last.anchor;
    expect(before.y, greaterThan(.6));
    expect(display.privacy.last.$2, isTrue);
    reader.setIncognito(false);
    await _settle(tester);
    expect(display.privacy.last.$2, isFalse);
    await close(tester);
    expect(workspace.commits.last.anchor.sequence, greaterThan(before.sequence));
    expect(workspace.commits.last.anchor.y, closeTo(before.y, .0001));
    expect(tiles().length, lessThan(16), reason: '不应解出约两百块的整页');
    expect(tiles().every((spec) => spec.outputWidth <= 514 && spec.outputHeight <= 514), isTrue);
    expect(workspace.commits.last.anchor.pageIndex, 2);
    expect(workspace.commits.last.anchor.y, greaterThan(.6));
    expect(workspace.commits.last.anchor.sequence, greaterThan(10));
  });

  for (final (source, label, chapter) in [('首次详情', '开始阅读', 1), ('最近详情', '继续阅读', 2), ('章节行', '合成第2话', 2), ('历史', '合成第2话', 2)]) {
    testWidgets('$source 直达对应章节，返回时释放方向租约并保存进度', (tester) async {
      workspace.recent = source == '最近详情' || source == '历史' ? 2 : null;
      await open(
        tester,
        home: source == '历史'
            ? Scaffold(
                body: MangaHistoryView(runtime: runtime, service: service),
              )
            : MangaDetailPage(runtime: runtime, service: service, mangaId: 11),
      );
      await _tap(tester, find.textContaining(label).first);
      await _tile(tester, workspace, 0);
      expect(_reader(tester).session!.chapter.id, chapter);
      expect(display.leases.last.released, isFalse);
      if (source == '历史') {
        await _tap(tester, find.byTooltip('上一章'));
        await _tile(tester, workspace, 0);
        expect(_reader(tester).session!.chapter.id, 1);
      }
      _reader(tester).jumpToPage(2);
      await _tile(tester, workspace, 2);
      final current = _reader(tester);
      await _tap(tester, find.byTooltip('返回'));
      await _waitForClose(tester, current);
      await _settle(tester);
      expect(_viewport, findsNothing);
      if (source != '历史') expect(find.textContaining('继续阅读'), findsOneWidget);
      if (source == '历史') {
        expect(find.text('合成第1话'), findsOneWidget);
        expect(find.text('合成第2话'), findsNothing);
      }
      expect(workspace.commits.last.chapterId, source == '历史' ? 1 : chapter);
      expect(workspace.commits.last.anchor.pageIndex, 2);
      expect(display.leases.last.released, isTrue);
      await close(tester);
    });
  }
}

Future<void> pauseAndResume(WidgetTester tester, {VoidCallback? paused}) async {
  void change(AppLifecycleState state) => tester.binding.handleAppLifecycleStateChanged(state);
  change(AppLifecycleState.inactive);
  change(AppLifecycleState.hidden);
  change(AppLifecycleState.paused);
  try {
    await tester.pump();
    paused?.call();
  } finally {
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.resumed);
    await tester.pump();
  }
}
