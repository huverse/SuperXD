import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

MangaChapterRecord _chapter(int id) => MangaChapterRecord(
  id: id,
  mangaId: 1,
  data: BackupChapter(url: 'book/$id', name: '合成第$id话', chapterNumber: id.toDouble(), lastPageRead: 2),
);

class _Workspace extends Fake implements MangaWorkspacePort {
  final opened = <int>[];
  final prefetched = <int>[];
  final released = <int>[];
  final requested = <(int, MangaPurpose, bool)>[];
  MangaRemoteException? pageError;
  bool blockAuto = false;
  final writes = <MangaReaderProgressCommit>[];
  final savedPreferences = <MangaReaderPreferences>[];
  final handles = <_Page>[];
  bool blocked = false;
  bool failPrefetch = false;
  bool corrupt = false;
  int? blockedChapter;
  int? canceledChapter;
  MangaWriteOutcome outcome = MangaWriteOutcome.applied;

  @override
  Future<MangaReaderPreferences> readerPreferences() async {
    if (corrupt) throw const FormatException('阅读偏好损坏');
    return const MangaReaderPreferences(lowMemory: true);
  }

  @override
  Future<void> saveReaderPreferences(MangaReaderPreferences value) async => savedPreferences.add(value);

  @override
  Future<MangaBookReaderSettings> bookReaderSettings(int mangaId) async => const MangaBookReaderSettings();

  @override
  Future<MangaReaderChapterSession> openChapter(
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    Future<void>? cancel,
    bool incognito = false,
    bool prefetch = false,
  }) async {
    opened.add(chapterId);
    if (prefetch) prefetched.add(chapterId);
    if (blockedChapter == chapterId) {
      await cancel;
      canceledChapter = chapterId;
      throw StateError('开章已取消');
    }
    return MangaReaderChapterSession(
      chapter: _chapter(chapterId),
      onClose: () async => released.add(chapterId),
      pages: List.generate(12, (i) => MangaReaderPageDescriptor(pageIndex: i)),
      revision: 'r$chapterId',
      anchor: chapterId == 2 ? _anchor(3) : null,
      previous: _chapter(chapterId - 1),
      next: _chapter(chapterId + 1),
    );
  }

  @override
  Future<MangaReaderPageHandle> openReaderPage(int chapterId, int pageIndex, MangaRequest request) async {
    requested.add((pageIndex, request.purpose, request.incognito));
    if (blockAuto && !request.userInitiated) {
      throw const MangaRemoteException('禁止预取', code: MangaErrorCode.restricted);
    }
    if (pageError case final error?) throw error;
    final handle = _Page(pageIndex, blocked, failPrefetch);
    handles.add(handle);
    return handle;
  }

  @override
  Future<MangaWriteOutcome> commitReadingProgress(MangaReaderProgressCommit commit) async {
    writes.add(commit);
    return outcome;
  }
}

class _Page implements MangaReaderPageHandle {
  _Page(this.index, this.blocked, this.failPrefetch);

  final int index;
  final bool blocked;
  final bool failPrefetch;
  bool closed = false;
  bool canceled = false;
  final requests = <MangaReaderTileSpec>[];

  @override
  MangaReaderPageProbe get probe => const MangaReaderPageProbe(width: 512, height: 60000);

  @override
  Future<MangaReaderTilePixels> decodeTile(MangaReaderTileSpec spec, MangaRequest request) async {
    requests.add(spec);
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
    expect(workspace.writes, hasLength(1), reason: '换章后旧 revision 不得覆盖新章');
    expect(reader.session, isNull);
  });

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
