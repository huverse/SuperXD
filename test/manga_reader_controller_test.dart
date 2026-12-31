import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_rows.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

import 'manga_ui_support.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

MangaChapterRecord _chapter(int id, {int lastPage = 2}) => MangaChapterRecord(
  id: id,
  mangaId: 1,
  data: BackupChapter(url: 'book/$id', name: '合成第$id话', chapterNumber: id.toDouble(), lastPageRead: lastPage),
);

class _Workspace extends Fake implements MangaWorkspacePort {
  MangaDatabase? database;

  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings();

  @override
  Future<bool> hasMangaPin() async => false;

  final opened = <int>[];
  final prefetched = <int>[];
  final indexedDownloads = <int>{};
  final movedDownloads = <int>{};
  final onlineFallbacks = <int>[];
  final released = <int>[];
  final releasesAtPrune = <List<int>>[];

  @override
  Future<int> pruneCaches() async {
    releasesAtPrune.add([...released]);
    return 0;
  }

  final requested = <(int, MangaPurpose, bool)>[];
  MangaRemoteException? pageError;
  bool blockAuto = false;
  final writes = <MangaReaderProgressCommit>[];
  Completer<void>? waitingForProgress;
  final savedPreferences = <MangaReaderPreferences>[];
  final handles = <_Page>[];
  MangaReaderPageProbe probe = const MangaReaderPageProbe(width: 512, height: 60000);
  MangaBookReaderSettings book = const MangaBookReaderSettings();
  int lastPage = 2;
  bool lastChapter = false;
  bool blocked = false;
  bool failPrefetch = false;
  bool corrupt = false;
  int? blockedChapter;
  int? canceledChapter;
  MangaWriteOutcome outcome = MangaWriteOutcome.applied;

  @override
  Future<MangaReaderPreferences> readerPreferences() async {
    if (corrupt) throw const FormatException('阅读偏好损坏');
    return savedPreferences.lastOrNull ?? const MangaReaderPreferences(lowMemory: true);
  }

  @override
  Future<void> saveReaderPreferences(MangaReaderPreferences value) async => savedPreferences.add(value);

  @override
  Future<MangaBookReaderSettings> bookReaderSettings(int mangaId) async => book;

  @override
  Future<void> saveBookReaderSettings(int mangaId, MangaBookReaderSettings value) async => book = value;

  @override
  bool canReuseReaderPrefetch(MangaReaderChapterSession session) => !indexedDownloads.contains(session.chapter.id);

  @override
  Future<MangaReaderChapterSession> openChapter(
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    Future<void>? cancel,
    bool incognito = false,
    bool prefetch = false,
    bool requireDownload = false,
    bool verifyIndexedDownload = false,
  }) async {
    opened.add(chapterId);
    if (prefetch) prefetched.add(chapterId);
    if (movedDownloads.contains(chapterId)) {
      if (requireDownload || (verifyIndexedDownload && indexedDownloads.contains(chapterId))) {
        throw const MangaException(MangaErrorCode.conflict, '离线文件已变更');
      }
      onlineFallbacks.add(chapterId);
    }
    if (blockedChapter == chapterId) {
      await cancel;
      canceledChapter = chapterId;
      throw StateError('开章已取消');
    }
    return MangaReaderChapterSession(
      chapter: _chapter(chapterId, lastPage: lastPage),
      onClose: () async => released.add(chapterId),
      pages: List.generate(12, (i) => MangaReaderPageDescriptor(pageIndex: i)),
      revision: 'r$chapterId',
      anchor: chapterId == 2 ? _anchor(3) : null,
      previous: _chapter(chapterId - 1),
      next: lastChapter ? null : _chapter(chapterId + 1),
    );
  }

  @override
  Future<MangaReaderPageHandle> openReaderPage(int chapterId, int pageIndex, MangaRequest request) async {
    requested.add((pageIndex, request.purpose, request.incognito));
    if (blockAuto && !request.userInitiated) {
      throw const MangaRemoteException('禁止预取', code: MangaErrorCode.restricted);
    }
    if (pageError case final error?) throw error;
    final handle = _Page(chapterId, pageIndex, blocked, failPrefetch, probe, request);
    handles.add(handle);
    return handle;
  }

  @override
  Future<MangaWriteOutcome> commitReadingProgress(MangaReaderProgressCommit commit) async {
    writes.add(commit);
    await waitingForProgress?.future;
    return database == null ? outcome : await database!.commitReadingProgress(commit);
  }
}

class _Page implements MangaReaderPageHandle {
  _Page(this.chapterId, this.index, this.blocked, this.failPrefetch, this.probe, this.openRequest);

  final int chapterId;
  final int index;
  final MangaRequest openRequest;
  MangaReaderTileSpec? brokenTile;
  final bool blocked;
  final bool failPrefetch;
  bool closed = false;
  bool canceled = false;
  final requests = <MangaReaderTileSpec>[];

  @override
  final MangaReaderPageProbe probe;

  @override
  Future<MangaReaderTilePixels> decodeTile(MangaReaderTileSpec spec, MangaRequest request) async {
    requests.add(spec);
    if (brokenTile == spec) throw const FormatException('可见块损坏');
    if (failPrefetch && request.purpose == MangaPurpose.prefetch && index == 3) {
      throw const FormatException('预取块损坏');
    }
    if (blocked) {
      await request.cancel;
      canceled = true;
      throw StateError('已取消');
    }
    final pixels = Uint8List(spec.byteLength);
    for (var i = 3; i < pixels.length; i += 4) {
      pixels[i] = 255;
    }
    if (spec.sampleSize == 8) {
      // 裁边样本左右各四列黑边，中央灰色正文。
      for (var row = 0; row < spec.outputHeight; row++) {
        for (var column = 4; column < spec.outputWidth - 4; column++) {
          pixels[(row * spec.outputWidth + column) * 4 + 1] = 156;
        }
      }
    }
    return MangaReaderTilePixels(
      width: spec.outputWidth,
      height: spec.outputHeight,
      pixels: pixels,
      stride: spec.outputWidth * 4,
    );
  }

  @override
  Future<void> close() async => closed = true;
}

MangaChapterAnchor _anchor(int page) =>
    MangaChapterAnchor(pageIndex: page, revision: 'r2', x: .7, y: .2, half: PageHalf.left, sequence: 40);

Future<void> _waitForTexture(bool Function() ready) async {
  for (var i = 0; i < 500; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('等待阅读纹理上传超时');
}

void main() {
  late _Workspace workspace;
  late MangaService service;
  late MangaReaderController reader;
  late List<String> errors;

  void setupReader({bool restart = false}) {
    workspace = _Workspace();
    errors = [];
    service = MangaService(workspace: workspace, publisher: _Publisher());
    reader = MangaReaderController(service: service, chapterId: 2, restart: restart, onError: errors.add);
    addTearDown(service.dispose);
  }

  // 捕捉引擎实际创建的底图，验证转交的是同一张图，未转交时也已回收。
  Future<ui.Image> warmNext(WidgetTester tester, {bool manifestReady = false}) async {
    final previous = ui.Image.onCreate;
    final images = <ui.Image>[];
    ui.Image.onCreate = (image) {
      previous?.call(image);
      images.add(image);
    };
    try {
      workspace.probe = const MangaReaderPageProbe(width: 128, height: 160);
      await reader.load();
      if (manifestReady) {
        reader.reportAnchor(_anchor(8));
        await tester.pump(const Duration(milliseconds: 500));
        expect(workspace.prefetched, [3]);
        expect(workspace.requested, isEmpty);
      }
      reader.reportAnchor(_anchor(9));
      await tester.pump(manifestReady ? Duration.zero : const Duration(milliseconds: 500));
      // 纹理上传依赖真实引擎，上传后的回调仍由测试时钟推进。
      for (var i = 0; i < 300; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 3)));
        await tester.pump();
        if (images.isNotEmpty && workspace.handles.single.closed) break;
      }
      expect(workspace.requested, [(0, MangaPurpose.prefetch, false)]);
      final page = workspace.handles.single;
      expect(page.chapterId, 3);
      expect(page.closed, isTrue);
      expect(page.requests, [planReaderBaseTile(workspace.probe, lowMemory: true)]);
      expect(images.single.debugDisposed, isFalse);
      return images.single;
    } finally {
      ui.Image.onCreate = previous;
    }
  }

  testWidgets('重读从第一页开始，沿用原进度序号，换章仍恢复上次位置', (tester) async {
    setupReader(restart: true);
    await reader.load();
    expect(reader.initialAnchor, isNull);
    expect(reader.pageIndex, 0);
    reader.reportAnchor(_anchor(0));
    await reader.changeChapter(true);
    expect(workspace.writes.single.anchor.sequence, 41);
    expect(workspace.writes.single.anchor.pageIndex, 0);
    expect(reader.pageIndex, 2);
    await reader.close();
  });

  testWidgets('首屏之前不预取章节，首锚后串行预热，切章复用并刷新进度', (tester) async {
    setupReader();
    await reader.load();
    expect(reader.pageIndex, 3);
    expect(reader.initialAnchor?.half, PageHalf.left);
    await tester.pump(const Duration(seconds: 5));
    expect(workspace.opened, [2]);
    reader.reportAnchor(_anchor(4));
    await tester.pump(const Duration(milliseconds: 500));
    expect(workspace.opened, [2, 3]);
    await tester.pump(const Duration(milliseconds: 500));
    expect(workspace.opened, [2, 3, 1]);
    expect(workspace.writes, isEmpty);
    await reader.changeChapter(true);
    expect(workspace.opened, [2, 3, 1]);
    expect(workspace.writes.single.anchor.sequence, 41);
    expect(workspace.writes.single.anchor.pageIndex, 4);
    expect(reader.session?.chapter.id, 3);
    expect(reader.pageIndex, 2);
    reader.reportAnchor(_anchor(5));
    await reader.close();
    expect(workspace.prefetched, [3, 1]);
    expect(workspace.released, unorderedEquals([2, 3, 1]));
    expect(workspace.releasesAtPrune.single, workspace.released);
    expect(workspace.writes, hasLength(1), reason: '换章后旧 revision 不得覆盖新章');
    expect(reader.session, isNull);
  });

  for (final prefetchAgain in [false, true]) {
    testWidgets('默认在线模式移走整章，${prefetchAgain ? "重新预读后" : "立即"}再次点下一章均保留原章', (tester) async {
      setupReader();
      workspace.indexedDownloads.add(3);
      await reader.load();
      final current = reader.session!;
      expect(current.next!.offline, isFalse);
      reader.reportAnchor(_anchor(4));
      await tester.pump(const Duration(milliseconds: 500));
      expect(workspace.prefetched, [3]);
      workspace.movedDownloads.add(3);

      const message = '本章文件已变更，请核对离线文件';
      await reader.changeChapter(true);
      expect(errors, [message]);
      expect(reader.session, same(current));
      expect(workspace.released, [3]);
      if (prefetchAgain) {
        reader.setForeground(false, keepTextures: true);
        reader.setForeground(true);
        reader.reportAnchor(_anchor(4));
        await tester.pump(const Duration(milliseconds: 500));
        expect(workspace.prefetched, [3, 3]);
      }
      await reader.changeChapter(true);
      expect(errors, [message, message]);
      expect(reader.session, same(current));
      expect(reader.pageIndex, 4);
      expect(workspace.onlineFallbacks, isEmpty);

      if (prefetchAgain) {
        workspace.indexedDownloads.remove(3);
      } else {
        workspace.movedDownloads.remove(3);
      }
      await reader.changeChapter(true);
      expect(reader.session?.chapter.id, 3);
      expect(workspace.onlineFallbacks, [if (prefetchAgain) 3]);
      await reader.close();
    });
  }

  testWidgets('进入末三页只预热下一章首页，切章首次通知时探图和底图已就绪', (tester) async {
    setupReader();
    workspace.lastPage = 0;
    final image = await warmNext(tester, manifestReady: true);
    reader.reportAnchor(_anchor(10));
    reader.reportAnchor(_anchor(11));
    await tester.pump(const Duration(milliseconds: 500));
    expect(workspace.requested, hasLength(1));
    expect(reader.baseImage(0), isNull);
    final frames = <ui.Image?>[];
    reader.addListener(() {
      frames.add(reader.loading ? null : reader.baseImage(0));
    });
    final changing = reader.changeChapter(true);
    expect(frames.first, same(image));
    expect(reader.session?.chapter.id, 3);
    expect(reader.pageIndex, 0);
    expect(reader.probe(0), same(workspace.probe));
    expect(reader.baseSpec(0), workspace.handles.single.requests.single);
    await changing;
    expect(workspace.writes.single.chapterId, 2);
    expect(workspace.writes.single.anchor.pageIndex, 11);
    expect(workspace.released, unorderedEquals([1, 2]));
    workspace.blockAuto = true;
    reader.requestTiles({0: []});
    await tester.pump();
    expect(workspace.requested.where((request) => request.$1 == 0), hasLength(1));
    expect(reader.baseImage(0), same(image));
    await reader.close();
    expect(image.debugDisposed, isTrue);
    expect(workspace.released, unorderedEquals([1, 2, 3]));
  });

  testWidgets('三十轮退后台、切隐身、换内存档、跳往别章与退出均不遗留预热底图或句柄', (tester) async {
    for (var i = 0; i < 30; i++) {
      setupReader();
      final image = await warmNext(tester);
      switch (i % 5) {
        case 0:
          reader.setForeground(false, keepTextures: true);
        case 1:
          reader.setIncognito(true);
        case 2:
          await reader.updatePreferences(reader.preferences.copyWith(lowMemory: false));
        case 3:
          await reader.changeChapter(false);
          expect(reader.baseImage(0), isNull);
        case 4:
          await reader.close();
      }
      expect(image.debugDisposed, isTrue, reason: '第${i + 1}轮');
      await reader.close();
      expect(workspace.handles.every((page) => page.closed), isTrue);
      expect(workspace.released, unorderedEquals(workspace.opened));
    }
  });

  testWidgets('预热解码在途退出时取消请求并等待归还句柄', (tester) async {
    setupReader();
    workspace.probe = const MangaReaderPageProbe(width: 128, height: 160);
    workspace.blocked = true;
    await reader.load();
    reader.reportAnchor(_anchor(11));
    await tester.pump(const Duration(milliseconds: 500));
    final pending = workspace.handles.single;
    expect(pending.requests, hasLength(1));
    await reader.close();
    expect(pending.canceled && pending.closed, isTrue);
    expect(errors, isEmpty);
  });

  testWidgets('退后台取消下一章清单后，回前台可重新预热同一章', (tester) async {
    setupReader();
    workspace.blockedChapter = 3;
    await reader.load();
    reader.reportAnchor(_anchor(9));
    await tester.pump(const Duration(milliseconds: 500));
    reader.setForeground(false);
    await tester.pump();
    expect(workspace.canceledChapter, 3);
    expect(workspace.requested, isEmpty);
    workspace.blockedChapter = null;
    reader.setForeground(true);
    reader.reportAnchor(_anchor(9));
    await tester.pump(const Duration(milliseconds: 500));
    expect(workspace.prefetched, [3, 3]);
    expect(workspace.requested, [(0, MangaPurpose.prefetch, false)]);
    await reader.close();
    expect(workspace.released, unorderedEquals([2, 3]));
  });

  for (final blocked in [true, false]) {
    testWidgets('${blocked ? '禁止预取' : '巨图无整页底图'}时不反复尝试，换章仍能手动读页', (tester) async {
      setupReader();
      workspace.blockAuto = blocked;
      await reader.load();
      reader.reportAnchor(_anchor(9));
      await tester.pump(const Duration(milliseconds: 500));
      reader.reportAnchor(_anchor(10));
      reader.reportAnchor(_anchor(11));
      await tester.pump(const Duration(milliseconds: 500));
      expect(workspace.requested, [(0, MangaPurpose.prefetch, false)]);
      if (!blocked) {
        expect(workspace.handles.single.closed, isTrue);
        expect(workspace.handles.single.requests, isEmpty);
      }
      expect(errors, isEmpty);
      await reader.changeChapter(true);
      expect(reader.baseImage(0), isNull);
      reader.requestTiles({0: []});
      await tester.pump();
      expect(workspace.requested.last, (0, MangaPurpose.read, false));
      expect(reader.probe(0), same(workspace.probe));
      await reader.close();
    });
  }

  testWidgets('可见页需要验证时同步图源状态，不自动打开验证窗口', (tester) async {
    setupReader();
    await reader.load();
    final request = MangaChallengeRequest(
      sourceId: 'example',
      sourceName: '合成图源',
      targetUrl: Uri.https('books.example.org', '/'),
      reason: MangaChallengeReason.protectedPage,
    );
    workspace.pageError = MangaRemoteException('需要验证', code: MangaErrorCode.challengeRequired, challenge: request);
    reader.requestTiles({3: []});
    await tester.pump();
    expect(reader.pageChallenge(3), same(request));
    expect(service.needsVerification('example'), isTrue);
    expect(workspace.requested, hasLength(1));
    await reader.close();
  });

  testWidgets('手动读页传递隐身状态，限流提示截止时间，失败只在主动重试后再发', (tester) async {
    setupReader();
    await reader.load();
    reader.setIncognito(true);
    final until = DateTime.utc(2026, 12, 1, 9, 15, 26);
    workspace.pageError = MangaRemoteException('限流', code: MangaErrorCode.rateLimited, retryAt: until);
    reader.requestTiles({3: []});
    await tester.pump();
    expect(workspace.requested.single, (3, MangaPurpose.read, true));
    expect(reader.pageFailed(3), isTrue);
    expect(errors.single, mangaRetryMessage(until));
    await tester.pump(const Duration(minutes: 1));
    expect(workspace.requested, hasLength(1));
    workspace.pageError = null;
    reader.retryPage(3);
    await tester.pump();
    expect(reader.probe(3), isNotNull);
    expect(workspace.requested, hasLength(2));
    await reader.close();
  });

  testWidgets('重试的句柄回来前移出视口，下一次可见仍要绕过旧缓存', (tester) async {
    setupReader();
    await reader.load();
    workspace.pageError = const MangaRemoteException('图片损坏', code: MangaErrorCode.corrupt);
    reader.requestTiles({3: []});
    await tester.pump();
    workspace.pageError = null;
    reader.retryPage(3);
    reader.requestTiles({});
    await tester.pump();
    expect(workspace.handles.single.closed, isTrue);
    expect(reader.probe(3), isNull);
    reader.requestTiles({3: []});
    await tester.pump();
    expect(reader.probe(3), isNotNull);
    expect(workspace.requested, hasLength(3));
    expect(workspace.handles.every((page) => page.openRequest.forceRefresh), isTrue);
    await reader.close();
  });

  test('细块损坏后手动重载只清除该页旧图、探图和裁边，并强制取新图', () async {
    setupReader();
    workspace.blockAuto = true;
    workspace.probe = const MangaReaderPageProbe(width: 1500, height: 1800);
    await reader.load();
    await reader.updatePreferences(reader.preferences.copyWith(cropBorders: true));
    final tiles = planReaderTiles(width: 1500, height: 1800);
    reader.requestTiles({3: [tiles.first], 4: []});
    await _waitForTexture(() => reader.image(3, tiles.first) != null && reader.crop(3) != null &&
        reader.baseImage(3) != null && reader.baseImage(4) != null);
    final other = reader.baseImage(4)!;
    final base = reader.baseImage(3)!;
    final fine = reader.image(3, tiles.first)!;
    final page = workspace.handles.firstWhere((p) => p.index == 3);
    expect(page.openRequest.forceRefresh, isFalse);
    page.brokenTile = tiles[1];
    reader.requestTiles({3: [tiles.first, tiles[1]], 4: []});
    await _waitForTexture(() => reader.pageFailed(3));
    expect(page.closed, isTrue);
    workspace.probe = const MangaReaderPageProbe(width: 480, height: 640);
    reader.retryPage(3);
    expect(reader.pageFailed(3), isFalse);
    expect(reader.probe(3), isNull);
    expect(reader.crop(3), isNull);
    expect(reader.baseSpec(3), isNull);
    expect(reader.baseImage(3), isNull);
    expect(reader.image(3, tiles.first), isNull);
    expect(base.debugDisposed && fine.debugDisposed, isTrue);
    expect(reader.baseImage(4), same(other));
    await _waitForTexture(() => reader.crop(3) != null && reader.baseImage(3) != null);
    final refreshed = workspace.handles.lastWhere((p) => p.index == 3);
    expect(refreshed.openRequest.forceRefresh, isTrue);
    expect(refreshed.openRequest.purpose, MangaPurpose.read);
    expect(refreshed.requests, isNot(contains(tiles[1])), reason: '换图后不能沿用旧探图的越界坐标');
    expect(reader.probe(3), same(workspace.probe));
    expect(reader.crop(3)!.size, const ui.Size(480, 640));
    expect(reader.baseImage(3)!.width, 480);
    expect(reader.baseImage(4), same(other));
    await reader.close();
  });

  testWidgets('调速入口只记录本章实际启动，暂停和失败留章保留，成功切章重置', (tester) async {
    setupReader();
    reader.toggleAutoScroll();
    expect(reader.autoScrollUsed, isFalse);
    await reader.load();
    reader.toggleAutoScroll();
    reader.pauseAutoScroll();
    expect(reader.autoScrollUsed, isTrue);
    workspace.indexedDownloads.add(3);
    workspace.movedDownloads.add(3);
    await reader.changeChapter(true);
    expect(reader.session!.chapter.id, 2);
    expect(reader.autoScrollUsed, isTrue);
    workspace.movedDownloads.clear();
    await reader.changeChapter(true);
    expect(reader.session!.chapter.id, 3);
    expect(reader.autoScrollUsed, isFalse);
    await reader.close();
  });

  testWidgets('自动翻页采用本书间隔，读到末章最后一页即停止', (tester) async {
    setupReader();
    workspace.lastChapter = true;
    workspace.book = const MangaBookReaderSettings(autoScrollSeconds: 2);
    await reader.load();
    reader.jumpToPage(10);
    var steps = 0;
    reader.onStep = (forward) {
      if (forward) steps++;
      reader.showPage(11);
    };
    reader.toggleAutoScroll();
    expect(reader.autoScrollSeconds, 2);
    expect(reader.autoScrolling, isTrue);
    expect(reader.continuousAutoScroll, isFalse);
    await tester.pump(const Duration(milliseconds: 1999));
    expect(steps, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(steps, 1);
    expect(reader.autoScrolling, isFalse);
    await tester.pump(const Duration(seconds: 8));
    expect(steps, 1);
    reader.showPage(11, completed: false);
    reader.toggleAutoScroll();
    expect(reader.autoScrolling, isTrue, reason: '长页或拆页尚未到达末端');
    reader.showPage(11, completed: true);
    expect(reader.autoScrolling, isFalse);
    reader.toggleAutoScroll();
    expect(reader.autoScrolling, isFalse, reason: '读完后不再空转');
    await reader.close();
  });

  testWidgets('末章过渡卡请求下一章无目标时主动取消已有定时器', (tester) async {
    setupReader();
    workspace.lastChapter = true;
    await reader.load();
    var steps = 0;
    reader.onStep = (_) => steps++;
    reader.toggleAutoScroll();
    expect(reader.autoScrolling, isTrue);
    await reader.changeChapter(true);
    expect(reader.autoScrolling, isFalse);
    await tester.pump(Duration(seconds: reader.autoScrollSeconds * 3));
    expect(steps, 0);
    expect(workspace.opened, [2]);
    await reader.close();
  });

  testWidgets('分页读图失败立即暂停，连续阅读交由视口按帧滚动', (tester) async {
    setupReader();
    await reader.load();
    var steps = 0;
    reader.onStep = (_) => steps++;
    reader.toggleAutoScroll();
    workspace.pageError = const MangaRemoteException('页面不可用', code: MangaErrorCode.restricted);
    reader.requestTiles({3: []});
    await tester.pump();
    expect(reader.pageFailed(3), isTrue);
    expect(reader.autoScrolling, isFalse);
    reader.jumpToPage(4);
    await reader.updatePreferences(reader.preferences.copyWith(mode: MangaReadingMode.webtoon, autoScrollSeconds: 3));
    reader.toggleAutoScroll();
    expect(reader.continuousAutoScroll, isTrue);
    expect(reader.autoScrollSeconds, 3);
    await tester.pump(const Duration(seconds: 15));
    expect(steps, 0);
    reader.pauseAutoScroll();
    expect(reader.continuousAutoScroll, isFalse);
    await reader.close();
  });

  testWidgets('两秒防抖只交末次可见坐标，末页不等防抖，后台不续提预取', (tester) async {
    setupReader();
    await reader.load();
    reader.reportAnchor(_anchor(4));
    await tester.pump(const Duration(milliseconds: 1000));
    reader.reportAnchor(_anchor(5));
    await tester.pump(const Duration(milliseconds: 1999));
    expect(workspace.writes, isEmpty);
    reader.reportAnchor(_anchor(5));
    await tester.pump(const Duration(milliseconds: 1));
    expect(workspace.writes.single.anchor.pageIndex, 5);
    reader.reportAnchor(_anchor(11), completed: true);
    await tester.pump();
    expect(workspace.writes.last.completed, isTrue);
    expect(workspace.writes.last.anchor.sequence, 42);
    await reader.changeChapter(false);
    reader.reportAnchor(const MangaChapterAnchor(pageIndex: 0, revision: 'r1', sequence: 0));
    reader.setForeground(false);
    await tester.pump(const Duration(seconds: 5));
    expect(workspace.opened, [2, 3, 1]);
    expect(workspace.writes.last.chapterId, 1);
    await reader.close();
  });

  testWidgets('退场后迟到的阅读器设置不能覆盖更多页刚开启的无痕', (tester) async {
    setupReader();
    await reader.load();
    reader.reportAnchor(_anchor(4));
    final pending = workspace.waitingForProgress = Completer<void>();
    final progress = reader.flushProgress();
    await tester.pump();
    expect(workspace.writes, hasLength(1));
    await reader.updatePreferences(reader.preferences.copyWith(grayscale: true));
    final closing = reader.close();
    await service.setIncognito(true);
    expect(workspace.savedPreferences, isNotEmpty);
    expect(workspace.savedPreferences.last.incognito, isTrue);
    pending.complete();
    await progress;
    await closing;
    expect(workspace.savedPreferences.last.grayscale, isTrue);
    expect(workspace.savedPreferences.last.incognito, isTrue);
    expect(errors, isEmpty);
  });

  testWidgets('下载刷新时安全设置回读失败，重试后原阅读器继续落库翻页、完读、时长和退场锚点', (tester) async {
    setupReader();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    final db = workspace.database = MangaDatabase(inMemoryDatabasePath);
    await tester.resolve(db.open());
    addTearDown(db.close);
    await tester.resolve(db.raw.insert('manga', mangaRow(
      BackupManga(source: MihonSourceId.local, url: 'book', title: '合成漫画', favorite: true),
    )));
    await tester.resolve(db.raw.insert('chapter', {'id': 2, 'manga_id': 1, ...chapterRow(_chapter(2).data)}));
    await tester.resolve(MangaDatabase.recompute(db.raw, 1));
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaAccessGuard(
        service: service, runtime: MangaTestRuntime(service), onLeave: () {}, builder: (_) => const Scaffold(),
      ),
    ));
    await tester.pumpAndSettle();
    await reader.load();
    final pages = reader.session!.pages;
    final navigation = service.navigationRevision;
    workspace.corrupt = true;
    service.refreshOffline();
    await tester.pumpAndSettle();
    expect(service.applyingPrivacy, isTrue);
    expect(service.navigationRevision, greaterThan(navigation));
    reader.reportAnchor(_anchor(4));
    await reader.flushProgress();
    expect(workspace.writes, isEmpty);
    workspace.corrupt = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(service.applyingPrivacy, isFalse);
    expect(service.mangaUnlocked, isTrue);
    reader.reportAnchor(_anchor(5));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.resolve(reader.flushProgress());
    expect((await tester.resolve(db.openChapter(2, pages: pages, revision: 'r2'))).anchor?.pageIndex, 5);
    reader.reportAnchor(_anchor(11), completed: true);
    await tester.resolve(reader.flushProgress());
    reader.reportAnchor(_anchor(7));
    await tester.resolve(reader.close());
    final saved = await tester.resolve(db.openChapter(2, pages: pages, revision: 'r2'));
    expect(saved.chapter.read, isTrue);
    expect(saved.anchor?.pageIndex, 7);
    expect((await tester.resolve(db.history())).single.readDuration, greaterThan(0));
    expect(errors, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('恢复撤销在途邻章预读和排队的本书设置', (tester) async {
    setupReader();
    await reader.load();
    workspace.blockedChapter = 3;
    final pending = workspace.waitingForProgress = Completer<void>();
    reader.reportAnchor(_anchor(4));
    final progress = reader.flushProgress();
    await reader.updateBook(reader.book.copyWith(autoScrollSeconds: 9));
    await tester.pump(const Duration(milliseconds: 500));
    expect(workspace.prefetched, [3]);
    service.refresh(restored: true);
    await tester.pump();
    expect(workspace.canceledChapter, 3);
    pending.complete();
    await progress;
    await reader.close();
    expect(workspace.book.autoScrollSeconds, isNull);
    expect(workspace.released, [2]);
  });

  testWidgets('恢复事务尚未返回时本书设置防抖到期，进锁复核代次后不得覆盖恢复结果', (tester) async {
    setupReader();
    await reader.load();
    final restoreGate = Completer<void>();
    final restoredBook = const MangaBookReaderSettings(autoScrollSeconds: 4);
    await reader.updateBook(reader.book.copyWith(autoScrollSeconds: 9));
    final restoring = service.restorePreferences(() async {
      workspace.book = restoredBook;
      await restoreGate.future;
    });
    // 240ms 防抖在恢复事务仍持锁、restoreRevision 尚未推进时到期。
    await tester.pump(const Duration(milliseconds: 500));
    expect(reader.expired, isFalse);
    restoreGate.complete();
    await restoring;
    await tester.pump();
    await reader.close();
    expect(workspace.book.autoScrollSeconds, 4);
    expect(errors, isEmpty);
  });

  for (final restore in [true, false]) {
    testWidgets('${restore ? "恢复备份" : "替换工作区"}后旧阅读器的排队锚点和退场进度均失效', (tester) async {
      setupReader();
      final owner = Object();
      service.reportAccess(owner, unlocked: true);
      await reader.load();
      reader.reportAnchor(_anchor(5));
      final queued = reader.flushProgress();
      if (restore) {
        service.refresh(restored: true);
      } else {
        service.reportAccess(owner, unlocked: null);
      }
      await queued;
      reader.reportAnchor(_anchor(11), completed: true);
      await reader.close();
      expect(workspace.writes, isEmpty);
    });
  }

  testWidgets('恢复备份尚未完成时拒绝排队锚点，恢复代次改变后拒绝退场进度', (tester) async {
    setupReader();
    await reader.load();
    reader.reportAnchor(_anchor(4));
    final queued = reader.flushProgress();
    final pending = Completer<void>();
    final restoring = service.restorePreferences(() => pending.future);
    await queued;
    expect(workspace.writes, isEmpty);
    pending.complete();
    await restoring;
    reader.reportAnchor(_anchor(5));
    await reader.close();
    expect(workspace.writes, isEmpty);
  });

  testWidgets('重试读回的无痕模式已变化，旧阅读会话失效', (tester) async {
    setupReader();
    await reader.load();
    final owner = Object();
    service.reportPrivacy(owner, confirmed: false);
    service.confirmReaderMode(true);
    service.reportPrivacy(owner, confirmed: true);
    reader.reportAnchor(_anchor(11), completed: true);
    await reader.close();
    expect(workspace.writes, isEmpty);
  });

  testWidgets('外部切入无痕后旧阅读器的排队锚点与退场均不再提交', (tester) async {
    setupReader();
    await reader.load();
    reader.reportAnchor(_anchor(3));
    final pending = workspace.waitingForProgress = Completer<void>();
    final first = reader.flushProgress();
    await tester.pump();
    reader.reportAnchor(_anchor(4));
    final queued = reader.flushProgress();
    final change = service.setIncognito(true);
    expect(service.applyingPrivacy, isTrue);
    reader.reportAnchor(_anchor(5));
    await change;
    pending.complete();
    await first;
    await queued;
    reader.reportAnchor(_anchor(6));
    await reader.close();
    expect(workspace.writes.single.anchor.pageIndex, 3);
    expect(workspace.savedPreferences.single.incognito, isTrue);
  });

  testWidgets('退后台锁定时只保存排队的普通阅读设置，不改无痕偏好', (tester) async {
    setupReader();
    final owner = Object();
    service.mangaPinEnabled = true;
    service.reportAccess(owner, unlocked: true);
    await reader.load();
    reader.reportAnchor(_anchor(4));
    final pending = workspace.waitingForProgress = Completer<void>();
    final progress = reader.flushProgress();
    await tester.pump();
    await reader.updatePreferences(reader.preferences.copyWith(grayscale: true));
    reader.setForeground(false);
    service.reportAccess(owner, unlocked: false);
    pending.complete();
    await progress;
    await reader.close();
    expect(workspace.savedPreferences.single.grayscale, isTrue);
    expect(workspace.savedPreferences.single.incognito, isFalse);
    expect(errors, isEmpty);
  });

  testWidgets('正常转隐身仅保存进入前的锚点，隐身翻页及退后台不写历史', (tester) async {
    setupReader();
    await reader.load();
    reader.reportAnchor(_anchor(4));
    reader.setIncognito(true);
    expect(reader.incognito, isTrue);
    reader.reportAnchor(_anchor(11), completed: true);
    reader.setForeground(false);
    await tester.pump(const Duration(seconds: 3));
    expect(workspace.savedPreferences.single.incognito, isTrue);
    reader.setForeground(true);
    reader.reportAnchor(_anchor(8));
    await reader.close();
    expect(workspace.writes.single.anchor.pageIndex, 4);
    expect(workspace.writes.single.completed, isFalse);
    expect(workspace.opened, [2]);
  });

  for (final id in [2, 3]) {
    testWidgets('退出时取消${id == 2 ? '正在打开的当前章' : '邻章预取'}，不再重试或记录进度', (tester) async {
      setupReader();
      workspace.blockedChapter = id;
      final opening = reader.load();
      await tester.pump();
      if (id == 3) {
        reader.setIncognito(true);
        reader.reportAnchor(_anchor(3));
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(workspace.opened.last, id);
      await reader.close();
      await opening;
      expect(workspace.canceledChapter, id);
      expect(workspace.opened.length, id - 1);
      expect(workspace.writes, isEmpty);
      expect(errors, isEmpty);
    });
  }

  testWidgets('偏好错误时不开章，手动重试恢复，设置合并写入且进度冲突反馈给界面', (tester) async {
    setupReader();
    workspace.corrupt = true;
    await reader.load();
    expect(reader.failed, isTrue);
    expect(workspace.opened, isEmpty);
    workspace.corrupt = false;
    await reader.load();
    expect(reader.failed, isFalse);
    for (var i = 1; i <= 10; i++) {
      await reader.updatePreferences(reader.preferences.copyWith(brightness: i / 10));
    }
    await tester.pump(const Duration(milliseconds: 240));
    expect(workspace.savedPreferences.single.brightness, 1);
    workspace.outcome = MangaWriteOutcome.unknown;
    reader.reportAnchor(_anchor(6));
    reader.setForeground(false);
    await tester.pump();
    expect(errors.single, contains('进度'));
    await reader.close();
    expect(workspace.writes, hasLength(1));
  });

  // 预留三份像素时，第二组的第六张底图会超过标准内存预算。
  for (final (width, height, prefetch) in const [(2400, 3600, 4), (2674, 3840, 3)]) {
    testWidgets('优先解码两张可见底图，$width×$height 可并行预取 $prefetch 页，同级瓦片不重复请求', (tester) async {
      setupReader();
      workspace.probe = MangaReaderPageProbe(width: width, height: height);
      workspace.blocked = true;
      await reader.load();
      await reader.updatePreferences(reader.preferences.copyWith(lowMemory: false));
      final tiles = planReaderTiles(width: width, height: height, physicalScale: .5);
      final base = MangaReaderTileSpec(source: (x: 0, y: 0, width: width, height: height), sampleSize: 2);
      reader.requestTiles({3: tiles, 4: tiles});
      await tester.pump();
      final decoding = workspace.handles.where((page) => page.requests.isNotEmpty);
      expect(decoding.map((page) => page.index), containsAll([3, 4]));
      expect(decoding, hasLength(2 + prefetch));
      for (final page in decoding) {
        expect(page.requests, [base]);
      }
      expect(decoding.where((page) => page.openRequest.purpose == MangaPurpose.prefetch), hasLength(prefetch));
      await reader.close();
      expect(decoding.every((page) => page.canceled && page.closed), isTrue);
    });
  }

  test('初次探图即解整页，放大补细块时保留底图，退出一并释放', () async {
    setupReader();
    workspace.probe = const MangaReaderPageProbe(width: 1500, height: 2000);
    workspace.blockAuto = true;
    await reader.load();
    reader.requestTiles({3: []});
    await _waitForTexture(() => reader.baseImage(3) != null);
    final base = reader.baseImage(3)!;
    expect((base.width, base.height), (750, 1000));
    expect(reader.baseSpec(3)?.sampleSize, 2);
    final fine = planReaderTiles(width: 1500, height: 2000).first;
    reader.requestTiles({3: [fine]});
    expect(reader.baseImage(3), same(base));
    await _waitForTexture(() => reader.image(3, fine) != null);
    final detail = reader.image(3, fine)!;
    expect(reader.baseImage(3), same(base));
    expect(workspace.handles.single.requests, [reader.baseSpec(3), fine]);
    await reader.close();
    expect(base.debugDisposed && detail.debugDisposed, isTrue);
    expect(workspace.handles.single.closed, isTrue);
  });

  testWidgets('放大开页先解底图，移出窗口取消普通页在途请求仍保留句柄', (tester) async {
    setupReader();
    workspace.probe = const MangaReaderPageProbe(width: 1500, height: 2000);
    workspace.blockAuto = true;
    workspace.blocked = true;
    await reader.load();
    final fine = planReaderTiles(width: 1500, height: 2000).first;
    reader.requestTiles({3: [fine]});
    await tester.pump();
    final page = workspace.handles.single;
    expect(page.requests, [reader.baseSpec(3), fine]);
    reader.requestTiles({9: [fine]});
    await tester.pump();
    expect(page.canceled, isTrue);
    expect(page.closed, isFalse);
    reader.setForeground(false);
    await tester.pump();
    expect(workspace.handles.every((page) => page.canceled && page.closed), isTrue);
    await reader.close();
  });

  test('按滚动方向预热前后整页，拖动预览不改当前页，后台回收纹理与租约', () async {
    setupReader();
    workspace.probe = const MangaReaderPageProbe(width: 128, height: 160);
    await reader.load();
    await reader.updatePreferences(reader.preferences.copyWith(lowMemory: false));
    final tiles = planReaderTiles(width: 128, height: 160);
    reader.requestTiles({5: tiles}, velocity: -100);
    await _waitForTexture(() => [1, 2, 3, 4, 5, 6, 7].every((i) => reader.baseImage(i) != null));
    expect(workspace.handles.map((page) => page.index), unorderedEquals([1, 2, 3, 4, 5, 6, 7]));
    final retained = reader.baseImage(1)!;
    reader.requestTiles({5: tiles});
    await _waitForTexture(() => reader.baseImage(8) != null && reader.baseImage(9) != null);
    final current = reader.pageIndex;
    reader.prefetchPage(11);
    reader.prefetchPage(11);
    await _waitForTexture(() => reader.baseImage(11) != null);
    final preview = reader.baseImage(11)!;
    expect(reader.pageIndex, current);
    expect(workspace.requested.where((item) => item.$1 == 11).single.$2, MangaPurpose.prefetch);
    expect(workspace.handles.every((page) => page.requests.length == 1), isTrue);
    reader.setForeground(false);
    expect(retained.debugDisposed && preview.debugDisposed, isTrue);
    expect(reader.baseImage(5), isNull);
    await reader.close();
    expect(workspace.handles.every((page) => page.closed), isTrue);
  });

  test('低内存向前预取两页向后预取一页，复用近期句柄，远页租约受上限约束', () async {
    setupReader();
    workspace.probe = const MangaReaderPageProbe(width: 128, height: 160);
    await reader.load();
    final tiles = planReaderTiles(width: 128, height: 160);
    reader.requestTiles({3: tiles});
    await _waitForTexture(() => [2, 3, 4, 5].every((i) => reader.baseImage(i) != null));
    expect(workspace.handles.map((page) => page.index), unorderedEquals([2, 3, 4, 5]));
    final first = workspace.handles.singleWhere((page) => page.index == 3);
    final image = reader.baseImage(3)!;
    reader.requestTiles({5: tiles});
    await _waitForTexture(() => reader.baseImage(6) != null && reader.baseImage(7) != null);
    expect(first.closed, isFalse);
    reader.requestTiles({3: tiles});
    expect(reader.baseImage(3), same(image));
    expect(workspace.handles.where((page) => page.index == 3).single, same(first));
    reader.requestTiles({9: tiles});
    await _waitForTexture(() => [8, 9, 10, 11].every((i) => reader.baseImage(i) != null));
    final held = workspace.handles.where((page) => !page.closed);
    expect(held.length, lessThanOrEqualTo(6));
    expect(held.map((page) => page.index), containsAll([8, 9, 10, 11]));
    await reader.close();
    expect(held, isEmpty);
    expect(image.debugDisposed, isTrue);
  });

  test('缩出后可见页多于低内存句柄上限，底图仍全部上屏并可预览远页', () async {
    setupReader();
    workspace.probe = const MangaReaderPageProbe(width: 128, height: 80);
    await reader.load();
    final tiles = planReaderTiles(width: 128, height: 80);
    final visible = {for (var i = 1; i <= 7; i++) i: tiles};
    reader.requestTiles(visible);
    await _waitForTexture(() => visible.keys.every((i) => reader.baseImage(i) != null));
    reader.prefetchPage(11);
    await _waitForTexture(() => reader.baseImage(11) != null);
    final held = workspace.handles.where((page) => !page.closed);
    expect(held.length, lessThanOrEqualTo(6));
    reader.requestTiles(visible);
    expect(visible.keys.every((i) => reader.baseImage(i) != null), isTrue);
    expect(workspace.handles.where((page) => visible.containsKey(page.index)), hasLength(7));
    await reader.close();
    expect(held, isEmpty);
  });

  test('低内存缩出同屏十二页高清图，所有可见图像均有底图且不超预算', () async {
    setupReader();
    workspace.probe = const MangaReaderPageProbe(width: 2500, height: 2500);
    await reader.load();
    workspace.blockAuto = true;
    reader.requestTiles({3: []});
    await _waitForTexture(() => reader.baseImage(3) != null);
    final previous = reader.baseImage(3)!;
    final tiles = planReaderTiles(width: 2500, height: 2500, physicalScale: .1);
    final visible = {for (var i = 0; i < reader.pageCount; i++) i: tiles};
    reader.requestTiles(visible);
    expect(reader.baseImage(3), same(previous), reason: '新档上传前仍显示原图');
    await _waitForTexture(() => visible.keys.every((i) => reader.baseImage(i) != null));
    final images = [for (final i in visible.keys) reader.baseImage(i)!];
    final bytes = images.fold(0, (sum, image) => sum + image.width * image.height * 4);
    expect(bytes, lessThanOrEqualTo(MangaByteLruCache.lowMemoryBytes));
    final held = workspace.handles.where((page) => !page.closed);
    expect(held.length, lessThanOrEqualTo(6));
    await reader.close();
    expect(held, isEmpty);
    expect(previous.debugDisposed, isTrue);
    expect(images.every((image) => image.debugDisposed), isTrue);
  });

  test('低内存整页纹理滚过字节上限仍能预取至章末，回收旧图且不重复解码', () async {
    setupReader();
    workspace.probe = const MangaReaderPageProbe(width: 1228, height: 1280);
    await reader.load();
    final tiles = planReaderTiles(width: 1228, height: 1280);
    reader.requestTiles({0: tiles});
    await _waitForTexture(() => [0, 1, 2].every((i) => reader.baseImage(i) != null));
    final first = reader.baseImage(0)!;
    // 每页接近 6 MiB，12 页超过低内存档。每次把上一轮的末页留在新窗口内。
    for (final page in [3, 6, 9]) {
      reader.requestTiles({page: tiles});
      final window = [page - 1, page, page + 1, page + 2];
      await _waitForTexture(() => window.every((i) => reader.baseImage(i) != null));
    }
    expect(first.debugDisposed, isTrue);
    expect(workspace.requested.where((item) => item.$1 == 11).single.$2, MangaPurpose.prefetch);
    expect(workspace.handles.expand((page) => page.requests), hasLength(12));
    final images = [for (var i = 0; i < 12; i++) ?reader.baseImage(i)];
    expect(images.length * reader.baseSpec(9)!.byteLength, lessThanOrEqualTo(64 << 20));
    await reader.close();
    expect(images.every((image) => image.debugDisposed), isTrue);
    expect(workspace.handles.every((page) => page.closed), isTrue);
  });

  test('巨图缩放只回退到同页相交的较粗瓦片，按从粗到细叠画', () async {
    setupReader();
    workspace.blockAuto = true;
    await reader.load();
    List<MangaReaderTileSpec> tiles(double scale) =>
        planReaderTiles(width: 512, height: 60000, physicalScale: scale);
    final coarse = tiles(.25);
    final medium = tiles(.5).first;
    final fine = tiles(1).first;
    reader.requestTiles({3: [coarse.first, coarse.last]});
    await _waitForTexture(() => reader.image(3, coarse.first) != null && reader.image(3, coarse.last) != null);
    reader.requestTiles({3: [medium, tiles(.5).last]});
    await _waitForTexture(() => reader.image(3, medium) != null);
    expect(reader.baseSpec(3), isNull);
    expect(reader.fallbackTiles(3, fine).map((tile) => tile.spec), [coarse.first, medium]);
    expect(reader.fallbackTiles(3, medium).single.image, same(reader.image(3, coarse.first)));
    expect(reader.fallbackTiles(4, fine), isEmpty);
    expect(reader.paintFallback(3, fine).single.spec, medium);
    expect(reader.paintFallback(3, tiles(1)[2]).single.spec, coarse.first,
        reason: '仅保护边重叠的中档块不能遮住覆盖核心的粗块');
    await reader.close();
  });

  test('巨图从原尺寸直接缩小，复用相交的高清块且不触发额外解码', () async {
    setupReader();
    workspace.blockAuto = true;
    await reader.load();
    final fine = planReaderTiles(width: 512, height: 60000);
    final coarse = planReaderTiles(width: 512, height: 60000, physicalScale: .5).first;
    reader.requestTiles({3: fine.take(3).toList()});
    await _waitForTexture(() => fine.take(3).every((spec) => reader.image(3, spec) != null));
    final page = workspace.handles.single;
    final requests = page.requests.length;
    expect(reader.fallbackTiles(3, coarse), isEmpty);
    expect(reader.paintFallback(3, coarse).map((tile) => tile.spec), unorderedEquals(fine.take(2)));
    expect(reader.paintFallback(4, coarse), isEmpty);
    expect(page.requests, hasLength(requests));
    await reader.close();
  });

  testWidgets('巨图离开近邻即取消并归还，普通页预取窗口不能把它留住', (tester) async {
    setupReader();
    workspace.blocked = true;
    await reader.load();
    await reader.updatePreferences(reader.preferences.copyWith(lowMemory: false));
    final first = planReaderTiles(width: 512, height: 60000).first;
    reader.requestTiles({3: [first]});
    await tester.pump();
    final giant = workspace.handles.singleWhere((page) => page.index == 3);
    expect(giant.requests, [first]);
    reader.requestTiles({5: [first]}, velocity: -100);
    await tester.pump();
    expect(giant.canceled && giant.closed, isTrue);
    expect(workspace.handles.where((page) => page.index == 3), hasLength(1));
    await reader.close();
    expect(workspace.handles.every((page) => page.closed), isTrue);
  });

  testWidgets('新视口取消旧块，关页等候全部句柄回收，不将取消误报为加载失败', (tester) async {
    setupReader();
    workspace.blocked = true;
    await reader.load();
    final plan = planReaderTiles(width: 512, height: 60000);
    reader.requestTiles({
      0: [plan.first, plan[1]],
    });
    await tester.pump();
    final first = workspace.handles.first;
    expect(first.requests.length, 2);
    reader.requestTiles({
      8: [plan.last],
    }, velocity: 4);
    await tester.pump();
    expect(first.closed, isTrue);
    expect(first.canceled, isTrue);
    expect(reader.pageFailed(0), isFalse);
    expect(workspace.handles.any((handle) => handle.index == 8), isTrue);
    await Future.wait([reader.close(), reader.close()]);
    expect(workspace.handles.every((handle) => handle.closed), isTrue);
    expect(errors, isEmpty);
  });

  testWidgets('超长条漫按小块取样，裁边映回原图时保留高度', (tester) async {
    setupReader();
    await reader.load();
    await reader.updatePreferences(reader.preferences.copyWith(cropBorders: true, mode: MangaReadingMode.webtoon));
    reader.requestTiles({3: []});
    await tester.pump();
    final sample = workspace.handles.single.requests.single;
    expect(sample.outputWidth, 64);
    expect(sample.outputHeight, 512);
    final rect = reader.crop(3)!;
    expect(rect.left, 32);
    expect(rect.right, 480);
    expect(rect.top, 0);
    expect(rect.bottom, 60000);
    await reader.close();
  });

  test('自动读页被拒后不重复预取，用户翻到该页按手动请求打开', () async {
    setupReader();
    workspace.blockAuto = true;
    await reader.load();
    final tiles = planReaderTiles(width: 512, height: 60000);
    reader.requestTiles({
      3: [tiles.first],
    });
    for (var i = 0; i < 500 && !workspace.requested.any((r) => r.$1 == 4); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(workspace.requested.where((r) => r.$1 == 4).single.$2, MangaPurpose.prefetch);
    expect(reader.pageFailed(4), isFalse);
    reader.requestTiles({4: []});
    for (var i = 0; i < 500 && reader.probe(4) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(reader.probe(4), isNotNull);
    expect(workspace.requested.where((r) => r.$1 == 4).last.$2, MangaPurpose.read);
    expect(errors, isEmpty);
    await reader.close();
  });

  test('长图相邻预取块失败不覆盖可见的正常图块、不自动重试', () async {
    setupReader();
    workspace.failPrefetch = true;
    await reader.load();
    final tiles = planReaderTiles(width: 512, height: 60000);
    final visible = {
      3: [tiles[1]],
    };
    reader.requestTiles(visible);
    for (var i = 0; i < 500 && workspace.handles.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    reader.requestTiles(visible);
    expect(workspace.handles.expand((handle) => handle.requests), contains(tiles[1]));
    for (var i = 0; i < 500 && reader.image(3, tiles[1]) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(reader.image(3, tiles[1]), isNotNull);
    expect(reader.pageFailed(3), isFalse);
    await reader.close();
  });

  test('低内存大视口中预取不挤掉固定纹理，切换内存档回收图像', () async {
    setupReader();
    await reader.load();
    final tiles = planReaderTiles(width: 512, height: 60000).take(44).toList();
    reader.requestTiles({3: tiles});
    for (var i = 0; i < 500 && reader.image(3, tiles.last) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final first = reader.image(3, tiles.first);
    expect(first, isNotNull);
    expect(reader.image(3, tiles.last), isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(workspace.handles.expand((handle) => handle.requests).length, lessThanOrEqualTo(46));
    expect(first!.debugDisposed, isFalse);
    await reader.updatePreferences(reader.preferences.copyWith(lowMemory: false));
    expect(first.debugDisposed, isTrue);
    expect(workspace.handles.every((handle) => handle.closed), isTrue);
    await reader.close();
  });
}
