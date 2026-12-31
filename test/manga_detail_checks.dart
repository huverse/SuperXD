import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_downloads_page.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'form_layout_support.dart' show loadCampusFonts;
import 'manga_ui_support.dart' show MangaBatchWrites, MangaTestRuntime;
import 'text_fit_support.dart' show findDotted, scanTexts;

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _Workspace extends Fake with MangaBatchWrites implements MangaChallengeBridgePort, MangaDownloadReceiptPort {
  final verification = <String>[];

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => const [
    MangaSourceDescriptor(instanceId: 'test', sourceId: MihonSourceId(42), kind: MangaRuntimeKind.https, name: '合成书库'),
  ];

  @override
  Future<void> refreshRemoteManga(int mangaId, {bool automatic = false}) async {
    verification.add('刷新');
    if (verification.length == 1) {
      throw MangaRemoteException(
        '验证',
        code: MangaErrorCode.challengeRequired,
        challenge: MangaChallengeRequest(
          sourceId: 'test',
          sourceName: '合成书库',
          targetUrl: Uri.parse('https://test.example.org'),
          reason: MangaChallengeReason.protectedPage,
        ),
      );
    }
  }

  @override
  Future<MangaChallengeOutcome> open(MangaChallengeRequest request) async {
    verification.add('验证');
    return MangaChallengeOutcome(
      completed: true,
      session: MangaChallengeSession.sanitize(
        rawCookies: const {'test.example.org': 'synthetic'},
        allowedHosts: request.allowedHosts,
      ),
    );
  }

  @override
  Future<void> saveSourceSession(String sourceId, MangaChallengeSession session) async {
    expect(sourceId, 'test');
    expect(session.cookieForHost('test.example.org'), 'synthetic');
    verification.add('保存');
  }

  final offsets = <int>[];
  List<String>? chapterNames;
  bool replaceFirstChapter = false;
  bool complete = false;
  bool connected = false;
  String sourceUrl = 'book';
  bool downloadedOnly = false;
  final available = <int>{};
  bool recent = false;
  String? cover;
  final tasks = StreamController<List<MangaDownloadTask>>.broadcast();
  int? paused;
  int offlineReads = 0;
  Completer<Set<int>>? offlineReadPause;
  bool failOfflineRead = false;
  int deleteMangaCalls = 0;
  Completer<void>? deletePause;
  Future<void> Function(int mangaId)? onDeleteManga;
  final deleteChapterCalls = <int>[];
  Completer<void>? deleteChapterPause;
  Future<void> Function(int chapterId)? onDeleteChapter;

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => tasks.stream;

  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() async => const [];

  @override
  Future<Set<int>> offlineChapterIds(int mangaId) async {
    offlineReads++;
    final pending = offlineReadPause;
    offlineReadPause = null;
    if (pending != null) return pending.future;
    if (failOfflineRead) throw StateError('读取离线索引失败');
    return {...available};
  }

  @override
  Future<void> deleteOfflineManga(int mangaId) async {
    deleteMangaCalls++;
    await deletePause?.future;
    final delete = onDeleteManga;
    if (delete == null) {
      available.clear();
    } else {
      await delete(mangaId);
    }
  }

  @override
  Future<void> deleteOfflineChapter(int chapterId) async {
    deleteChapterCalls.add(chapterId);
    await deleteChapterPause?.future;
    final delete = onDeleteChapter;
    if (delete == null) {
      available.remove(chapterId);
    } else {
      await delete(chapterId);
    }
  }

  @override
  Future<void> pauseDownload(int chapterId) async => paused = chapterId;

  bool failWrite = false;
  String notes = '';
  MangaChapterFilter filter = const MangaChapterFilter();
  Set<String> excluded = {};
  int? previous;
  final readChanges = <(int, bool?)>[];
  final bookmarks = <int, bool>{};
  final queued = <int>[];
  List<int> candidates = [0];
  Set<int>? receipt;
  Completer<void>? pendingCandidates;
  int filterWrites = 0;
  Set<String>? savedExclusions;
  Completer<void>? filterWrite;
  int? failChapter;
  Completer<MangaRecord>? nextRead;
  Completer<void>? nextPage;
  Completer<void>? chapterWrite;
  final readerPrefs = Completer<MangaReaderPreferences>();

  @override
  Future<MangaReaderPreferences> readerPreferences() => readerPrefs.future;

  @override
  Future<MangaRecord> manga(int mangaId) async {
    final pending = nextRead;
    nextRead = null;
    return pending == null ? record(mangaId) : pending.future;
  }

  MangaResume? get _resume {
    if (downloadedOnly && available.isEmpty) return null;
    final id = downloadedOnly ? (available.toList()..sort()).first : recent ? 65 : 0;
    return MangaResume(
      chapterId: id,
      chapterName: recent && !downloadedOnly ? '第66话' : chapterNames?[id] ?? '章节 $id',
      chapterNumber: (id + 1).toDouble(),
      started: recent,
      restart: complete,
    );
  }

  MangaRecord record(int mangaId) => MangaRecord(
    id: mangaId,
    totalCount: chapterNames?.length ?? 320,
    unreadCount: complete ? 0 : chapterNames?.length ?? 318,
    coverPath: cover,
    customCover: cover != null,
    recentChapterId: recent ? 65 : null,
    recentChapterName: recent ? '第66话' : null,
    downloadedOnly: downloadedOnly,
    resume: _resume,
    remoteInstanceId: connected ? 'test' : null,
    chapterFilterOverride: chapterFilterOverrides[mangaId],
    data: BackupManga(
      source: connected ? const MihonSourceId(42) : MihonSourceId.local,
      title: '山川', url: sourceUrl, notes: notes, excludedScanlators: excluded,
    ),
    scanlators: const {'甲组', ''},
  );

  @override
  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    int offset = 0,
    int limit = 100,
  }) async {
    this.filter = filter;
    offsets.add(offset);
    final pending = nextPage;
    nextPage = null;
    if (pending != null) await pending.future;
    if (complete && filter.unread == MangaFilter.include) return [];
    return [
      for (var i = offset; i < offset + limit && i < (chapterNames?.length ?? 320); i++)
        MangaChapterRecord(
          id: i == 0 && replaceFirstChapter ? 900 : i,
          mangaId: mangaId,
          data: BackupChapter(
            url: i == 0 ? 'book/0.cbz' : 'book/$i',
            name: chapterNames?[i] ?? '章节 $i',
            chapterNumber: (i + 1 + (i >= 50 ? 3 : 0)).toDouble(),
            read: complete || chapterNames == null && (i == 1 || i == 2),
            bookmark: bookmarks[i] ?? false,
            lastPageRead: i == 1 ? 7 : 0,
          ),
          pageCount: 9,
          pageNames: i == 0 ? const ['folder/p1.png', 'folder/p2.png'] : const ['p1.png', 'p2.png'],
        ),
    ];
  }

  @override
  Future<void> setNotes(int mangaId, String notes) async {
    if (failWrite) throw StateError('写入失败');
    this.notes = notes;
  }

  @override
  Future<void> saveMangaChapterFilter(int mangaId, MangaChapterFilter? filter, {Set<String>? excludedScanlators}) async {
    filterWrites++;
    savedExclusions = excludedScanlators;
    await filterWrite?.future;
    await super.saveMangaChapterFilter(mangaId, filter, excludedScanlators: excludedScanlators);
  }

  @override
  Future<void> setExcludedScanlators(int mangaId, Set<String> scanlators) async {
    excluded = scanlators;
  }

  @override
  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark}) async {
    await chapterWrite?.future;
    if (failChapter == chapterId) throw StateError('写入失败');
    if (read != null) readChanges.add((chapterId, read));
    if (bookmark != null) bookmarks[chapterId] = bookmark;
  }

  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds, {void Function(Set<int>)? onAdded}) async {
    queued.addAll(chapterIds);
    onAdded?.call(receipt ?? chapterIds.toSet());
  }

  @override
  Future<({List<int> ids, bool limited})> unreadDownloads(Set<int> mangaIds) async {
    final pending = pendingCandidates;
    pendingCandidates = null;
    await pending?.future;
    return (ids: candidates, limited: false);
  }

  @override
  Future<void> markPreviousRead(int chapterId) async => previous = chapterId;
}

// 远端记录故意保留查询当时的离线标记，下载通知只改索引，不替换目录里的对象。
class _PreviewWorkspace extends _Workspace {
  @override
  MangaRecord record(int mangaId) => MangaRecord(
    id: mangaId,
    totalCount: 12000,
    sourceName: '合成图源',
    remoteInstanceId: 'test',
    downloadedOnly: true,
    resume: _resume,
    data: BackupManga(
      source: MihonSourceId.remote(7),
      title: '山川',
      url: 'book',
      author: '合成画社',
      genre: const ['旅行'],
      favorite: false,
    ),
  );

  @override
  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    int offset = 0,
    int limit = 100,
  }) async {
    offsets.add(offset);
    final offline = available.contains(0);
    final pending = nextPage;
    nextPage = null;
    if (pending != null) await pending.future;
    return [
      MangaChapterRecord(
        id: 0,
        mangaId: mangaId,
        data: BackupChapter(url: 'book/0', name: '初遇', chapterNumber: 1, scanlator: '译制组', lastPageRead: 3),
        offline: offline,
      ),
    ];
  }
}

Future<void> _menuAction(WidgetTester tester, String tooltip, String label) async {
  await tester.tap(find.byTooltip(tooltip));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Future<void> _openChapterInfo(WidgetTester tester, Finder chapter) async {
  await tester.longPress(chapter);
  await tester.pumpAndSettle();
  expect(find.byType(CampusBatchBar), findsOneWidget);
  await _menuAction(tester, '章节操作', '章节信息');
  expect(find.text('章节信息'), findsOneWidget);
}

Future<void> _dismissChapterInfo(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(find.text('章节信息'), findsNothing);
  expect(find.byType(CampusBatchBar), findsOneWidget);
  await tester.tap(find.byTooltip('关闭'));
  await tester.pumpAndSettle();
}

Finder _batchAction(String name) =>
    find.byWidgetPredicate((w) => w is CampusBatchButton && (w.action ?? w.label) == name);

Finder _confirmDelete() => find.descendant(of: find.byType(CampusGlassDialog), matching: find.text('删除'));

void checkMangaBatchBar(WidgetTester tester, List<String> actions, {Set<String> disabled = const {}}) {
  expect(tester.takeException(), isNull);
  final buttons = find.byType(CampusBatchButton);
  final targets = <Rect>[];
  expect(buttons, findsNWidgets(actions.length));
  for (final (i, action) in actions.indexed) {
    final button = tester.widget<CampusBatchButton>(buttons.at(i));
    final enabled = !disabled.contains(action);
    expect(button.action ?? button.label, action);
    expect(button.destructive, const {'移出书架', '删除离线'}.contains(action), reason: action);
    final ink = find.descendant(of: buttons.at(i), matching: find.byType(InkWell));
    expect(tester.widget<InkWell>(ink).onTap != null, enabled, reason: action);
    final bounds = tester.getRect(ink);
    expect(bounds.shortestSide, greaterThanOrEqualTo(48), reason: '$action $bounds');
    expect(targets.any(bounds.deflate(.001).overlaps), isFalse, reason: action);
    targets.add(bounds);
    final text = find.descendant(of: ink, matching: find.byType(Text));
    expect(text, findsOneWidget);
    expect(tester.getRect(text).intersect(bounds), tester.getRect(text), reason: action);
    final node = find.semantics.byLabel(action).evaluate().single;
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), enabled, reason: action);
    expect(node.rect.shortestSide, greaterThanOrEqualTo(48), reason: action);
  }
  expect(scanTexts(tester).where((issue) => issue.kind.contains('clip') || issue.kind == 'truncate'), isEmpty);
}

void mangaDetailPolishChecks() {
  Future<_PreviewWorkspace> open(WidgetTester tester, {
    bool offline = false, double scale = 1, Completer<void>? firstPage,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    final workspace = _PreviewWorkspace()
      ..downloadedOnly = true
      ..nextPage = firstPage;
    if (offline) workspace.available.add(0);
    addTearDown(workspace.tasks.close);
    final service = MangaService(workspace: workspace, publisher: _Publisher());
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: MangaDetailPage(runtime: ToolboxRuntime(catalog: (_) => const []), service: service, mangaId: 1),
    ));
    if (firstPage == null) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
    return workspace;
  }

  final published = MangaDownloadTask(
    chapterId: 0, mangaId: 1, instanceId: 'test', title: '山川', chapterName: '初遇',
    updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.published,
  );

  testWidgets('#13 发布后单选章节信息显示已离线，预览停留期间移除索引即时撤下标签', (tester) async {
    final workspace = await open(tester);
    workspace.available.add(0);
    workspace.tasks.add([published]);
    await tester.pumpAndSettle();
    expect(find.byTooltip('已离线'), findsOneWidget);
    await _openChapterInfo(tester, find.text('初遇'));
    expect(findDotted('已离线', containing: true), findsOneWidget);
    workspace.available.clear();
    workspace.tasks.add([]);
    await tester.pumpAndSettle();
    expect(findDotted('已离线', containing: true), findsNothing);
    expect(findDotted('未下载', containing: true), findsOneWidget);
    await _dismissChapterInfo(tester);
    expect(find.byTooltip('下载'), findsOneWidget);
    expect(workspace.offsets, [0]);
  });

  testWidgets('#13 发布广播先到，核对期间预览与章节行不提前认定已离线', (tester) async {
    final workspace = await open(tester);
    final read = workspace.offlineReadPause = Completer<Set<int>>();
    workspace.tasks.add([published]);
    await tester.pumpAndSettle();
    expect(workspace.offlineReadPause, isNull);
    expect(find.byTooltip('已离线'), findsNothing);
    expect(find.byTooltip('离线状态待核对'), findsOneWidget);
    await _openChapterInfo(tester, find.text('初遇'));
    expect(findDotted('离线状态待核对', containing: true), findsOneWidget);
    workspace.available.add(0);
    read.complete({0});
    await tester.pumpAndSettle();
    expect(findDotted('已离线', containing: true), findsOneWidget);
    await _dismissChapterInfo(tester);
    expect(find.byTooltip('已离线'), findsOneWidget);
    expect(workspace.offsets, [0]);
  });

  testWidgets('#13 首次分页挂起期间到期读后删除，章节行与预览均撤下已离线', (tester) async {
    final page = Completer<void>();
    final workspace = await open(tester, offline: true, firstPage: page);
    expect(workspace.offlineReads, 1);
    expect(workspace.offsets, [0]);
    expect(workspace.nextPage, isNull);
    expect(workspace.tasks.hasListener, isTrue);
    workspace.available.clear();
    workspace.tasks.add(MangaDownloadSnapshot([], removedByBook: {1: {0}}));
    workspace.tasks.add([]);
    await tester.pump();
    final reconcile = workspace.offlineReadPause = Completer<Set<int>>();
    page.complete();
    await tester.pump();
    await tester.pump();
    expect(workspace.offlineReads, 2);
    expect(find.byTooltip('离线状态待核对'), findsOneWidget);
    expect(find.byTooltip('已离线'), findsNothing);
    expect(find.text('开始阅读'), findsNothing);
    reconcile.complete({...workspace.available});
    await tester.pumpAndSettle();
    expect(find.byTooltip('下载'), findsOneWidget);
    expect(find.byTooltip('已离线'), findsNothing);
    expect(find.text('暂无可读的离线章节'), findsOneWidget);
    await _openChapterInfo(tester, find.text('初遇'));
    expect(findDotted('未下载', containing: true), findsOneWidget);
    expect(findDotted('已离线', containing: true), findsNothing);
    expect(workspace.offlineReads, 2);
    expect(workspace.offsets, [0]);
  });

  for (final fail in [false, true]) {
    testWidgets('#13 终态清空后到期读后删除，核对${fail ? '失败' : '成功'}同步撤下预览和章节行旧离线态', (tester) async {
      final workspace = await open(tester, offline: true);
      workspace.tasks.add([published]);
      await tester.pumpAndSettle();
      workspace.tasks.add([]);
      await tester.pumpAndSettle();
      expect(find.byTooltip('已离线'), findsOneWidget);
      await _openChapterInfo(tester, find.text('初遇'));
      expect(findDotted('已离线', containing: true), findsOneWidget);
      final reads = workspace.offlineReads;
      workspace.tasks.add(MangaDownloadSnapshot([], removedByBook: {2: {8}}));
      await tester.pumpAndSettle();
      expect(workspace.offlineReads, reads, reason: '其他书到期不触发本书核对');
      workspace.available.clear();
      workspace.failOfflineRead = fail;
      workspace.tasks.add(MangaDownloadSnapshot([], removedByBook: {1: {0}}));
      await tester.pumpAndSettle();
      expect(workspace.offlineReads, reads + 1);
      expect(findDotted('已离线', containing: true), findsNothing);
      expect(findDotted(fail ? '离线状态待核对' : '未下载', containing: true), findsOneWidget);
      await _dismissChapterInfo(tester);
      expect(find.byTooltip('已离线'), findsNothing);
      expect(find.byTooltip(fail ? '离线状态待核对' : '下载'), findsOneWidget);
      expect(find.text('开始阅读'), findsNothing);
      expect(workspace.offsets, [0]);
      if (fail) {
        workspace.failOfflineRead = false;
        await tester.tap(find.byTooltip('刷新离线状态'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('下载'), findsOneWidget);
      }
      expect(find.text('暂无可读的离线章节'), findsOneWidget);
    });
  }

  testWidgets('#13 初始已离线，核对失败后预览不沿用旧值，索引恢复后与章节行一致', (tester) async {
    final workspace = await open(tester, offline: true);
    await _openChapterInfo(tester, find.text('初遇'));
    expect(findDotted('已离线', containing: true), findsOneWidget);
    workspace.failOfflineRead = true;
    workspace.tasks.add([published]);
    await tester.pumpAndSettle();
    expect(findDotted('离线状态待核对', containing: true), findsOneWidget);
    expect(findDotted('已离线', containing: true), findsNothing);
    expect(find.byTooltip('已离线'), findsNothing);
    workspace.failOfflineRead = false;
    workspace.available.clear();
    workspace.tasks.add([]);
    await tester.pumpAndSettle();
    expect(findDotted('未下载', containing: true), findsOneWidget);
    await _dismissChapterInfo(tester);
    expect(find.byTooltip('下载'), findsOneWidget);
    await _openChapterInfo(tester, find.text('初遇'));
    expect(findDotted('已离线', containing: true), findsNothing);
    expect(workspace.offsets, [0]);
  });

  testWidgets('#13 索引回读期间多选不提交旧下载动作，回读完成切换为删离线', (tester) async {
    final workspace = await open(tester);
    final read = workspace.offlineReadPause = Completer<Set<int>>();
    workspace.tasks.add([published]);
    await tester.pumpAndSettle();
    final unread = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '下载未读章节');
    expect(tester.widget<IconButton>(unread).onPressed, isNull);
    await tester.longPress(find.text('初遇'));
    await tester.pumpAndSettle();
    CampusBatchButton action(String label) => tester.widget<CampusBatchButton>(_batchAction(label));
    expect(action('删除离线').onTap, isNull);
    expect(action('下载').onTap, isNull);
    workspace.available.add(0);
    read.complete({0});
    await tester.pumpAndSettle();
    expect(action('下载').onTap, isNull);
    expect(action('删除离线').onTap, isNotNull);
    expect(workspace.queued, isEmpty);
    expect(workspace.deleteChapterCalls, isEmpty);
  });

  testWidgets('#13 预览中恢复工作区，复用的章节编号不能沿用旧操作', (tester) async {
    final workspace = await open(tester, offline: true);
    await _openChapterInfo(tester, find.text('初遇'));
    expect(findDotted('已离线', containing: true), findsOneWidget);
    workspace.available.clear();
    tester.widget<MangaDetailPage>(find.byType(MangaDetailPage)).service.refresh(restored: true);
    await tester.pumpAndSettle();
    expect(find.text('章节已变更'), findsOneWidget);
    expect(findDotted('已离线', containing: true), findsNothing);
    expect(find.text('标记已读'), findsNothing);
    expect(workspace.readChanges, isEmpty);
  });

  for (final scale in [1.3, 2.0]) {
    testWidgets('详情多选在 304dp 和 320dp × $scale 的下载、删离线与读屏操作', (tester) async {
      await loadCampusFonts(tester);
      final workspace = await open(tester, scale: scale);
      final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('批量管理章节'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('全选'));
      await tester.pumpAndSettle();
      for (final offline in [false, true]) {
        if (offline) {
          workspace.available.add(0);
          workspace.tasks.add([published]);
        }
        for (final width in [304.0, 320.0]) {
          tester.view.physicalSize = Size(width, 720);
          await tester.pumpAndSettle();
          checkMangaBatchBar(
            tester, ['下载', '标记已读', '标记未读', '添加书签', '删除离线'],
            disabled: {offline ? '下载' : '删除离线'},
          );
        }
      }
      tester.semantics.tap(find.semantics.byLabel('删除离线'));
      await tester.pumpAndSettle();
      expect(find.text('删除离线章节？'), findsOneWidget);
      expect(workspace.deleteChapterCalls, isEmpty);
    });
  }

  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('详情头图、快捷操作与章节栏 $scale× 窄屏至横屏不裁字，触区至少 48dp', (tester) async {
      await open(tester, scale: scale);
      final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
      for (final size in [
        for (final width in [304.0, 320.0, 360.0, 390.0, 411.0, 600.0, 720.0]) Size(width, 820),
        const Size(720, 320),
      ]) {
        void check(Finder finder) {
          final area = tester.getSize(finder);
          expect(area.shortestSide, greaterThanOrEqualTo(48), reason: '$size $finder $area');
        }
        void checkText() {
          expect(tester.takeException(), isNull, reason: '$size');
          expect(scanTexts(tester).where((e) => e.kind.contains('clip') || e.kind == 'truncate'), isEmpty, reason: '$size');
        }
        scroll.jumpTo(0);
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        for (final label in ['合成画社', '加入书架', '分类', '追踪', '分享', '旅行']) {
          expect(find.text(label), findsOneWidget, reason: '$size $label');
          check(find.ancestor(of: find.text(label), matching: find.byType(InkWell)).first);
        }
        check(find.byType(CampusToastAnchor));
        checkText();
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
        for (final label in ['批量管理章节', '筛选与排序', '下载未读章节']) {
          check(find.byTooltip(label));
        }
        check(find.byType(MangaChapterDownloadButton));
        checkText();
      }
    });
  }
}

void main() {
  late _Workspace workspace;
  late ValueNotifier<MangaDetailPage> detailPage;
  Future<void> open(WidgetTester tester, {
    bool complete = false, bool connected = false, bool recent = false, bool downloadedOnly = false, String? cover,
    MangaChapterFilter? savedFilter,
    CampusPalette? palette, List<String>? chapterNames,
    Set<int>? initialAvailable, bool pinEnabled = false, bool wrapInRoute = false, Set<int> bookmarked = const {},
  }) async {
    workspace = _Workspace()
      ..chapterNames = chapterNames
      ..complete = complete
      ..downloadedOnly = downloadedOnly
      ..recent = recent
      ..cover = cover
      ..connected = connected;
    if (savedFilter != null) workspace.chapterFilterOverrides[1] = MangaChapterFilterCodec.encode(savedFilter);
    if (initialAvailable != null) workspace.available.addAll(initialAvailable);
    workspace.bookmarks.addAll({for (final id in bookmarked) id: true});
    addTearDown(workspace.tasks.close);
    final service = MangaService(workspace: workspace, publisher: _Publisher(), challengeBridge: workspace)
      ..mangaPinEnabled = pinEnabled;
    addTearDown(service.dispose);
    final detail = MangaDetailPage(
      runtime: ToolboxRuntime(catalog: (_) => const []),
      service: service,
      mangaId: 1,
    );
    detailPage = ValueNotifier(detail);
    addTearDown(detailPage.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 730);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(palette: palette),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: wrapInRoute ? const Scaffold() : ValueListenableBuilder(
          valueListenable: detailPage,
          builder: (_, page, _) => page,
        ),
      ),
    );
    if (wrapInRoute) {
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(navigator.push<void>(CampusPageRoute<void>(builder: (_) => detail)));
    }
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label, {bool longPress = false}) async {
    final tool = const {'筛选与排序', '全选', '取消全选', '反选', '批量管理章节', '关闭封面大图'}.contains(label);
    final target = switch (label) {
      '删除' => _confirmDelete(),
      '删除离线' when _batchAction(label).evaluate().isNotEmpty => _batchAction(label),
      _ => tool ? find.byTooltip(label) : find.text(label),
    };
    if (target.hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
    }
    if (longPress) {
      await tester.longPress(target);
    } else {
      await tester.tap(target);
    }
    await tester.pumpAndSettle();
  }

  testWidgets('八套配色的已读章节使用不透明次要文字，卡片上符合 AA 对比度', (tester) async {
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      await open(tester, palette: palette);
      final ink = tester.widget<Text>(find.text('章节 1')).style!.color!;
      expect(ink, palette.onSurfaceVariant);
      expect(ink.a, 1);
      final a = ink.computeLuminance() + .05;
      final b = palette.surface.computeLuminance() + .05;
      expect(a > b ? a / b : b / a, greaterThanOrEqualTo(4.5), reason: palette.label);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('书名随详情滚动进入顶栏，回到封面后收起', (tester) async {
    await open(tester);
    final title = find.descendant(of: find.byType(AppBar), matching: find.text('山川'));
    expect(title, findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    expect(tester.getRect(find.byType(AppBar)).contains(tester.getCenter(title)), isTrue);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(title, findsNothing);
  });

  testWidgets('章节横滑按 56dp 触发读标记和书签，边缘、短滑、纵滚和多选不触发', (tester) async {
    await open(tester);
    final row = find.text('章节 0');
    Future<void> swipe(double dx, {double x = 180, double dy = 0}) async {
      await tester.dragFrom(Offset(x, tester.getCenter(row).dy), Offset(dx, dy));
      await tester.pumpAndSettle();
    }

    await swipe(100, x: 24);
    await swipe(-100, x: 336);
    await swipe(55);
    await swipe(-55);
    await swipe(12, dy: -90);
    final vertical = await tester.startGesture(tester.getCenter(row));
    await vertical.moveBy(const Offset(60, -70));
    await vertical.up();
    await tester.pumpAndSettle();
    expect(workspace.readChanges, isEmpty);
    expect(workspace.bookmarks, isEmpty);
    final origin = tester.getCenter(row);
    await swipe(56);
    expect(workspace.readChanges, [(0, true)]);
    expect(tester.getCenter(row), origin);
    await swipe(-56);
    expect(workspace.bookmarks, {0: true});
    expect(tester.getCenter(row).dy, origin.dy);
    final drag = await tester.startGesture(Offset(180, origin.dy));
    final x = tester.getCenter(row).dx;
    await drag.moveBy(const Offset(-60, 0));
    await drag.moveBy(const Offset(-60, 0));
    await drag.moveBy(const Offset(-30, 0));
    // 超过视觉上限后回拉 30，手指净位移 120，仍应停在 84 并触发。
    await drag.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(x - tester.getCenter(row).dx, closeTo(84, .1));
    expect(workspace.bookmarks, {0: true});
    await drag.up();
    await tester.pumpAndSettle();
    expect(workspace.bookmarks, {0: false});
    expect(tester.getCenter(row), origin);
    await tap(tester, '批量管理章节');
    await swipe(110);
    await swipe(-110);
    expect(workspace.readChanges, [(0, true)]);
    expect(workspace.bookmarks, {0: false});
    expect(find.text('选择章节'), findsOneWidget);
  });

  for (final names in const [['第66话'], ['第66话', '第67话', '第68话']]) {
    testWidgets('详情 ${names.length} 章的按压和多选填色从卡顶连续贴到卡底', (tester) async {
      final palette = CampusPalette.darkValues.first;
      await open(tester, chapterNames: names, palette: palette);
      await tap(tester, '批量管理章节');
      final card = tester.renderObject<RenderSliver>(find.byType(CampusSliverCard));
      final fill = find.byWidgetPredicate((w) => w is ColoredBox && w.color == palette.selectedFill);
      var bottom = 0.0;
      for (final (i, name) in names.indexed) {
        final title = find.text(name);
        final row = find.ancestor(of: title, matching: find.byType(CampusCardRow));
        final slice = tester.widget<CampusCardRow>(row);
        expect(slice.first, i == 0);
        expect(slice.last, i == names.length - 1);
        expect(slice.radius, 24);

        // 先等按压高亮完全显现，再越过长按阈值触发区间选择。
        final press = await tester.startGesture(tester.getCenter(title));
        await tester.pump(kPressTimeout);
        await tester.pump(const Duration(milliseconds: 250));
        final ink = find.ancestor(of: title, matching: find.byType(InkWell));
        final box = tester.renderObject<RenderBox>(ink);
        final context = tester.element(ink);
        expect(Material.of(context), paints..rect(rect: Offset.zero & box.size, color: Theme.of(context).highlightColor));
        expect(box.localToGlobal(Offset.zero, ancestor: card), Offset(0, bottom));
        expect(box.size.width, card.constraints.crossAxisExtent);
        expect(box.size.height, greaterThanOrEqualTo(60));
        final pressed = tester.getRect(ink);
        bottom += box.size.height;

        await tester.pump(kLongPressTimeout);
        await press.up();
        await tester.pumpAndSettle();
        expect(tester.getRect(find.descendant(of: row, matching: fill)), pressed);
      }
      expect(bottom, card.geometry!.scrollExtent);
      expect(find.text('已选 ${names.length} 章'), findsOneWidget);
    });
  }

  testWidgets('章节多选长按从最近选中项向前补齐连续区间', (tester) async {
    await open(tester);
    await tap(tester, '批量管理章节');
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -140));
    await tester.pumpAndSettle();
    await tap(tester, '章节 0');
    await tap(tester, '章节 4');
    await tap(tester, '章节 2', longPress: true);
    expect(find.text('章节信息'), findsNothing);
    expect(find.text('已选 4 章'), findsOneWidget);
    await tap(tester, '书签');
    expect(workspace.bookmarks, {0: true, 2: true, 3: true, 4: true});
  });

  testWidgets('未保存笔记在关闭、向下拖动和系统返回时询问，继续编辑保留草稿，放弃不写入', (tester) async {
    await open(tester);
    await _menuAction(tester, '漫画操作', '编辑笔记');
    await tester.enterText(find.byType(TextField), '未完成的笔记');
    await tester.pump();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的笔记更改？'), findsOneWidget);
    await tap(tester, '继续编辑');
    expect(find.text('未完成的笔记'), findsOneWidget);
    await tester.fling(find.text('编辑笔记'), const Offset(0, 220), 1200);
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的笔记更改？'), findsOneWidget);
    await tap(tester, '继续编辑');
    expect(find.text('未完成的笔记'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的笔记更改？'), findsOneWidget);
    await tap(tester, '放弃');
    expect(find.byType(TextField), findsNothing);
    expect(workspace.notes, isEmpty);
  });

  for (final restored in [false, true]) {
    testWidgets('下载刷新时安全设置读取失败，重试后${restored ? '恢复备份不能沿用旧笔记' : '解锁仍可保存草稿'}', (tester) async {
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.resumed);
      final store = _HomeWorkspace()..usedBytes = 0;
      final service = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(service.dispose);
      final runtime = MangaTestRuntime(service);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator, theme: campusTheme(), home: MangaPage(runtime: runtime),
      ));
      await tester.pumpAndSettle();
      store.events.add(const []);
      await tester.pumpAndSettle();
      unawaited(navigator.currentState!.push(CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(runtime: runtime, service: service, mangaId: 1),
      )));
      await tester.pumpAndSettle();
      await _menuAction(tester, '漫画操作', '编辑笔记');
      const draft = '本次未保存的合成笔记';
      await tester.enterText(find.byType(TextField), draft);
      await tester.pump();
      final editor = tester.widget<EditableText>(find.byType(EditableText));
      expect(editor.focusNode.hasFocus, isTrue);
      expect(find.semantics.byLabel('保存').evaluate(), isNotEmpty);

      service.mangaPinEnabled = !restored;
      store.failHomeReads = true;
      store.usedBytes = 4096;
      store.events.add([MangaDownloadTask(
        chapterId: 0, mangaId: 1, instanceId: 'test', title: '山川', chapterName: '章节 0',
        updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.published,
      )]);
      await tester.pumpAndSettle();
      expect(find.text('无法读取漫画安全设置'), findsOneWidget);
      expect(find.text('重试').hitTestable(), findsOneWidget);
      expect(find.semantics.byLabel('离开漫画').evaluate(), isNotEmpty);
      expect(find.byType(MangaDetailPage), findsNothing);
      expect(find.text(draft), findsNothing);
      expect(find.text('保存', skipOffstage: false).hitTestable(), findsNothing);
      expect(find.semantics.byLabel('保存').evaluate(), isEmpty);
      expect(editor.focusNode.hasFocus, isFalse);
      expect(service.mangaUnlocked, isFalse);
      expect(store.notes, isEmpty);

      if (!restored) {
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.paused);
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(find.text(draft), findsNothing);
        for (final digit in '1234'.split('')) {
          await tester.tap(find.text(digit));
          await tester.pump();
        }
        await tap(tester, '解锁');
        expect(find.text('无法读取漫画安全设置'), findsOneWidget);
        expect(find.text(draft), findsNothing);
        expect(service.mangaUnlocked, isFalse);
      }
      store.failHomeReads = false;
      await tap(tester, '重试');
      expect(service.mangaUnlocked, isTrue);
      expect(find.text(draft), findsOneWidget);
      expect(tester.widget<EditableText>(find.byType(EditableText)).controller, same(editor.controller));
      if (restored) {
        service.refresh(restored: true);
        await tester.pumpAndSettle();
      }
      await tap(tester, '保存');
      expect(store.notes, restored ? isEmpty : draft);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('归档章节预览只列页数和来源，不显示归档内的路径', (tester) async {
    await open(tester);
    await _openChapterInfo(tester, find.text('章节 0'));
    expect(find.textContaining('p1.png'), findsNothing);
    expect(find.byWidgetPredicate((w) => w is DotSeparatedText && w.text.contains('共 9 页 · 本地归档')), findsOneWidget);
  });

  testWidgets('详情窄屏下滚动续载，跨页提示缺章，预览不写进度，此前已读须确认', (tester) async {
    await open(tester);
    expect(find.text('下一页'), findsNothing);
    final button = tester.getRect(find.byType(CampusToastAnchor));
    await tester.scrollUntilVisible(find.text('可能缺少 3 话'), 500);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(CampusToastAnchor)), button);
    expect(workspace.offsets, [0, 49]);
    expect(find.text('可能缺少 3 话').hitTestable(), findsOneWidget);
    expect(find.text('章节 50').hitTestable(), findsOneWidget);
    await _openChapterInfo(tester, find.text('章节 50'));
    expect(find.textContaining('p1.png'), findsOneWidget);
    expect(find.text('标记此前已读'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _menuAction(tester, '章节操作', '标记此前已读');
    expect(workspace.previous, isNull);
    await tap(tester, '标记已读');
    expect(workspace.previous, 50);
  });

  testWidgets('滚过驻留窗口后可逆向加载，更早的跨页缺章提示仍在', (tester) async {
    await open(tester);
    await tester.scrollUntilVisible(find.text('章节 319'), 630);
    await tester.pumpAndSettle();
    expect(find.text('章节 319').hitTestable(), findsOneWidget);
    expect(workspace.offsets, containsAllInOrder([0, 49, 99, 149, 199, 249, 299]));
    await tester.scrollUntilVisible(find.text('可能缺少 3 话'), -630);
    await tester.pumpAndSettle();
    expect(find.text('章节 50').hitTestable(), findsOneWidget);
    expect(workspace.offsets.where((n) => n == 49), hasLength(2));
  });

  for (final replaced in [false, true]) {
    testWidgets('D1 单选首章滚出驻留页后补读章节信息，${replaced ? '同位置换章时拒绝预览' : '只显示原章'}', (tester) async {
      await open(tester);
      await tap(tester, '章节 0', longPress: true);
      await tester.scrollUntilVisible(find.text('章节 319'), 630);
      await tester.pumpAndSettle();
      expect(find.text('章节 0'), findsNothing);
      expect(workspace.offsets, containsAllInOrder([0, 49, 99, 149, 199, 249, 299]));
      workspace.replaceFirstChapter = replaced;
      final queries = workspace.offsets.length;
      await _menuAction(tester, '章节操作', '章节信息');
      expect(workspace.offsets.skip(queries), [0]);
      expect(find.text('章节已变更，请重新选择'), replaced ? findsOneWidget : findsNothing);
      expect(find.text('章节 0'), replaced ? findsNothing : findsOneWidget);
      expect(findDotted('本地归档', containing: true), replaced ? findsNothing : findsOneWidget);
      expect(workspace.readChanges, isEmpty);
    });
  }

  testWidgets('D3 首窗直接按本书偏好查询，静默回读保留筛选，换书后恢复各自排序', (tester) async {
    const saved = MangaChapterFilter(
      sort: MangaChapterSort.fetchDate, descending: true, unread: MangaFilter.include, bookmarked: MangaFilter.exclude,
    );
    await open(tester, savedFilter: saved);
    expect(workspace.offsets, [0]);
    expect(MangaChapterFilterCodec.encode(workspace.filter), MangaChapterFilterCodec.encode(saved));
    workspace.chapterFilterOverrides[1] = 0;
    await tester.drag(find.text('章节 0'), const Offset(-100, 0));
    await tester.pumpAndSettle();
    expect(workspace.bookmarks, {0: true});
    expect(workspace.offsets, [0, 0]);
    expect(MangaChapterFilterCodec.encode(workspace.filter), MangaChapterFilterCodec.encode(saved));
    for (final (id, order) in [(2, MangaChapterSort.number), (1, MangaChapterSort.sourceOrder)]) {
      final page = detailPage.value;
      detailPage.value = MangaDetailPage(runtime: page.runtime, service: page.service, mangaId: id);
      await tester.pumpAndSettle();
      expect(workspace.filter.sort, order);
      expect(workspace.filter.descending, isFalse);
      expect(workspace.filter.bookmarked, MangaFilter.any);
      expect(workspace.filter.unread, MangaFilter.any);
    }
    expect(workspace.offsets, [0, 0, 0, 0]);
    expect(workspace.filterWrites, 0);
  });

  for (final scenario in ['被抢占', '失败', '失败并手动重试']) {
    testWidgets('D3 已提交的筛选在回读$scenario后仍用于下一次查询', (tester) async {
      await open(tester);
      final stale = workspace.record(1);
      final reload = workspace.nextRead = Completer<MangaRecord>();
      await tap(tester, '筛选与排序');
      await tap(tester, '未读');
      await tap(tester, '排序');
      await tap(tester, '话号');
      await tap(tester, '应用');
      expect(workspace.nextRead, isNull);
      const saved = MangaChapterFilter(sort: MangaChapterSort.number, descending: true, unread: MangaFilter.include);
      final encoded = MangaChapterFilterCodec.encode(saved);
      expect(workspace.chapterFilterOverrides[1], encoded);
      expect(workspace.offsets, [0]);
      if (scenario != '被抢占') {
        reload.completeError(StateError('合成详情回读失败'));
        await tester.pumpAndSettle();
        expect(find.text('章节设置已更新'), findsNothing);
      }
      if (scenario == '失败并手动重试') {
        expect(find.text('更新漫画详情失败'), findsOneWidget);
        await tap(tester, '重试');
        expect(workspace.bookmarks, isEmpty);
      } else {
        await tester.drag(find.text('章节 0'), const Offset(-100, 0));
        await tester.pumpAndSettle();
        expect(workspace.bookmarks, {0: true});
      }
      if (scenario == '被抢占') {
        reload.complete(stale);
        await tester.pumpAndSettle();
      }
      expect(workspace.filterWrites, 1);
      expect(workspace.offsets, [0, 0]);
      expect(MangaChapterFilterCodec.encode(workspace.filter), encoded);
      await tap(tester, '筛选与排序');
      expect(find.text('仅未读'), findsOneWidget);
      await tap(tester, '排序');
      expect(find.text('降序'), findsOneWidget);
    });
  }

  testWidgets('D3 筛选事务失败时保留原目录、排序及汉化组，不自动重试', (tester) async {
    await open(tester);
    final save = workspace.filterWrite = Completer<void>();
    await tap(tester, '筛选与排序');
    await tap(tester, '甲组');
    await tap(tester, '排序');
    await tap(tester, '获取时间');
    await tester.tap(find.text('应用'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(workspace.filterWrites, 1);
    expect(workspace.savedExclusions, {'甲组'});
    expect(workspace.offsets, [0]);
    save.completeError(StateError('合成写入失败'));
    await tester.pumpAndSettle();
    expect(workspace.filterWrites, 1);
    expect(workspace.chapterFilterOverrides, isEmpty);
    expect(workspace.excluded, isEmpty);
    expect(workspace.filter.sort, MangaChapterSort.number);
    expect(find.text('章节 0'), findsOneWidget);
    expect(find.textContaining('合成写入失败'), findsNothing);
  });

  testWidgets('章节未读、书签、排序与汉化组同时应用，页面只重查一次', (tester) async {
    await open(tester);
    await tap(tester, '筛选与排序');
    await tap(tester, '未读');
    await tap(tester, '书签');
    expect(find.text('仅未读'), findsOneWidget);
    expect(find.text('有书签'), findsOneWidget);
    await tap(tester, '甲组');
    await tap(tester, '排序');
    await tap(tester, '话号');
    expect(find.text('降序'), findsOneWidget);
    expect(workspace.offsets, [0]);
    await tap(tester, '应用');
    expect(workspace.excluded, {'甲组'});
    expect(workspace.filterWrites, 1);
    expect(workspace.savedExclusions, {'甲组'});
    expect(workspace.chapterFilterOverrides[1], MangaChapterFilterCodec.encode(workspace.filter));
    expect(workspace.filter.unread, MangaFilter.include);
    expect(workspace.filter.bookmarked, MangaFilter.include);
    expect(workspace.filter.descending, isTrue);
    expect(workspace.offsets, [0, 0]);
  });

  testWidgets('章节三态筛选与排序可统一重置，应用前不查库', (tester) async {
    await open(tester);
    await tap(tester, '筛选与排序');
    for (final label in ['未读', '书签', '未读', '书签']) {
      await tap(tester, label);
    }
    expect(find.text('仅已读'), findsOneWidget);
    expect(find.text('无书签'), findsOneWidget);
    await tap(tester, '甲组');
    await tap(tester, '排序');
    await tap(tester, '上传时间');
    await tap(tester, '上传时间');
    expect(find.text('降序'), findsOneWidget);
    await tap(tester, '重置');
    expect(find.text('升序'), findsOneWidget);
    await tap(tester, '筛选');
    expect(find.text('不限'), findsNWidgets(2));
    expect(workspace.offsets, [0]);
    await tap(tester, '应用');
    expect(workspace.filter.unread, MangaFilter.any);
    expect(workspace.filter.bookmarked, MangaFilter.any);
    expect(workspace.filter.sort, MangaChapterSort.number);
    expect(workspace.excluded, isEmpty);
    expect(workspace.filterWrites, 1);
    expect(workspace.chapterFilterOverrides, {1: null});
  });

  testWidgets('阅读器返回后逐帧检查继续阅读和章节操作，回读完成直接切到重读', (tester) async {
    await open(tester, recent: true, savedFilter: const MangaChapterFilter(sort: MangaChapterSort.fetchDate, descending: true));
    final primary = find.ancestor(of: find.text('继续阅读'), matching: find.byType(FilledButton));
    await tester.tap(primary);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(MangaReaderPage, skipOffstage: false), findsOneWidget);
    final order = tester.widget<MangaReaderPage>(find.byType(MangaReaderPage, skipOffstage: false)).filter;
    expect(order.sort, MangaChapterSort.number);
    expect(order.descending, isFalse);
    final pending = workspace.nextRead = Completer<MangaRecord>();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    // 让控制器在退场完成后才收尾，随后挂起详情页的本机回读。
    workspace.readerPrefs.complete(const MangaReaderPreferences());
    await tester.pump();
    expect(workspace.nextRead, isNull);
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.widget<FilledButton>(primary).onPressed, isNotNull, reason: '返回后第 $frame 帧');
      expect(find.byWidgetPredicate(
        (w) => w is CampusGlassCircleButton && w.label == '筛选与排序' && w.onPressed != null,
      ), findsOneWidget);
      final batch = find.ancestor(of: find.text('批量选择'), matching: find.byWidgetPredicate((w) => w is TextButton && w.enabled));
      expect(batch, findsOneWidget);
      for (final label in ['已入架', '分类', '追踪', '分享', '章节 0']) {
        final action = find.ancestor(of: find.text(label), matching: find.byType(InkWell));
        expect(tester.widget<InkWell>(action.first).onTap, isNotNull, reason: label);
      }
    }
    workspace.complete = true;
    pending.complete(workspace.record(1));
    await tester.pumpAndSettle();
    expect(primary, findsNothing);
    final restart = find.ancestor(of: find.text('重读'), matching: find.byType(FilledButton));
    expect(tester.widget<FilledButton>(restart).enabled, isTrue);
  });

  testWidgets('回读期间双击只打开一次阅读器，退出后较早的回读不能覆盖新进度', (tester) async {
    await open(tester, recent: true);
    final old = workspace.record(1);
    final filtering = workspace.nextRead = Completer<MangaRecord>();
    await tap(tester, '筛选与排序');
    await tap(tester, '应用');
    expect(workspace.nextRead, isNull);
    final primary = find.ancestor(of: find.text('继续阅读'), matching: find.byType(FilledButton));
    final read = tester.widget<FilledButton>(primary).onPressed!;
    read();
    read();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final reader = find.byType(MangaReaderPage, skipOffstage: false);
    expect(tester.widget<MangaReaderPage>(reader).chapterId, 65);
    workspace.complete = true;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    workspace.readerPrefs.complete(const MangaReaderPreferences());
    await tester.pumpAndSettle();
    expect(find.text('重读'), findsOneWidget);
    filtering.complete(old);
    await tester.pumpAndSettle();
    expect(find.text('重读'), findsOneWidget);
  });

  testWidgets('章节写入和回读不禁用主按钮，写入前开始的旧回读不能覆盖新进度', (tester) async {
    await open(tester, recent: true);
    final old = workspace.record(1);
    final pending = workspace.nextRead = Completer<MangaRecord>();
    await tap(tester, '筛选与排序');
    await tap(tester, '应用');
    expect(workspace.nextRead, isNull);
    final write = workspace.chapterWrite = Completer<void>();
    await tester.drag(find.text('章节 0'), const Offset(100, 0));
    await tester.pumpAndSettle();
    final primary = find.ancestor(of: find.text('继续阅读'), matching: find.byType(FilledButton));
    expect(tester.widget<FilledButton>(primary).enabled, isTrue);
    final newer = workspace.nextRead = Completer<MangaRecord>();
    write.complete();
    await tester.pumpAndSettle();
    expect(workspace.readChanges, [(0, true)]);
    expect(workspace.nextRead, isNull);
    expect(tester.widget<FilledButton>(primary).enabled, isTrue);
    expect(find.text('已标记已读'), findsNothing);
    workspace.complete = true;
    newer.complete(workspace.record(1));
    await tester.pumpAndSettle();
    expect(find.text('已标记已读'), findsOneWidget);
    expect(find.text('重读'), findsOneWidget);
    pending.complete(old);
    await tester.pumpAndSettle();
    expect(find.text('重读'), findsOneWidget);
    expect(workspace.offsets, [0, 0]);
  });

  testWidgets('阅读器系统栏收起再恢复，详情的顶栏、封面和继续阅读位置保持不动', (tester) async {
    const bars = FakeViewPadding(top: 32, bottom: 24);
    tester.view.padding = bars;
    tester.view.viewPadding = bars;
    await open(tester, recent: true);
    final targets = [find.byTooltip('返回'), find.byType(MangaCoverTile), find.text('继续阅读'), find.text('第66话')];
    final before = targets.map(tester.getRect).toList();
    expect(tester.getRect(find.byType(CampusToastAnchor)).bottom, 730 - 24 - 12);
    for (final padding in [FakeViewPadding.zero, bars]) {
      tester.view.padding = padding;
      tester.view.viewPadding = padding;
      await tester.pump();
      expect(targets.map(tester.getRect), before);
    }
  });

  testWidgets('详情封面支持放大，关闭和轻点背景都能退出', (tester) async {
    await open(tester, cover: 'assets/font_previews/maple.png');
    final cover = find.bySemanticsLabel('查看封面大图');
    await tester.tap(cover);
    await tester.pumpAndSettle();
    final viewer = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    expect(viewer.minScale, 1);
    expect(viewer.maxScale, 4);
    expect(find.text('重置封面').hitTestable(), findsOneWidget);
    await tap(tester, '关闭封面大图');
    expect(find.byType(InteractiveViewer), findsNothing);
    await tester.tap(cover);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(24, 36));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  testWidgets('详情全选后取消或反选均退出，点掉最后一章也退出', (tester) async {
    await open(tester, chapterNames: ['甲章', '乙章', '丙章', '丁章']);
    for (final action in ['取消全选', '反选']) {
      await tap(tester, '批量管理章节');
      await tap(tester, '甲章');
      expect(find.text('已选 1 章'), findsOneWidget);
      await tap(tester, '全选');
      expect(find.text('已选 4 章'), findsOneWidget);
      expect(find.byTooltip('取消全选'), findsOneWidget);
      await tap(tester, action);
      expect(find.text('已选 0 章'), findsNothing);
      expect(find.byTooltip('反选'), findsNothing);
      expect(find.byTooltip('批量管理章节'), findsOneWidget);
    }
    await tap(tester, '批量管理章节');
    await tap(tester, '乙章');
    await tap(tester, '乙章');
    expect(find.byTooltip('批量管理章节'), findsOneWidget);
  });

  testWidgets('详情批量选择与长按多选共用读标记、书签和下载操作', (tester) async {
    await open(tester, connected: true);
    final first = find.byType(CampusCardRow).first;
    final height = tester.getSize(first).height;
    await tap(tester, '批量管理章节');
    expect(tester.getSize(first).height, height, reason: '勾选标记替换下载按钮后，章节不能变矮');
    expect(find.text('选择章节'), findsOneWidget);
    await tap(tester, '全选');
    expect(find.text('已选 50 章'), findsOneWidget);
    await tap(tester, '反选');
    expect(find.text('已选 0 章'), findsNothing);
    await tap(tester, '批量管理章节');
    await tap(tester, '章节 0');
    await tap(tester, '章节 3');
    expect(find.text('已选 2 章'), findsOneWidget);
    await tap(tester, '标已读');
    expect(workspace.readChanges, [(0, true), (3, true)]);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 640));
    await tester.pumpAndSettle();
    await tap(tester, '章节 1', longPress: true);
    expect(find.text('已选 1 章'), findsOneWidget);
    await tap(tester, '章节 2');
    await tap(tester, '书签');
    expect(workspace.bookmarks, {1: true, 2: true});
    await tap(tester, '批量管理章节');
    await tap(tester, '章节 1');
    await tap(tester, '下载');
    expect(workspace.queued, [1]);
  });

  testWidgets('批量写入中断后保留未完成项，重试不重复标记', (tester) async {
    await open(tester);
    final previousLog = campusLog;
    final logs = <String>[];
    campusLog = logs.add;
    addTearDown(() => campusLog = previousLog);
    await tap(tester, '批量管理章节');
    await tap(tester, '章节 0');
    await tap(tester, '章节 3');
    workspace.failChapter = 3;
    await tap(tester, '标已读');
    expect(find.text('已选 1 章'), findsOneWidget);
    expect(logs.join(), contains('errorType=StateError'));
    expect(workspace.readChanges, [(0, true)]);
    workspace.failChapter = null;
    await tap(tester, '标已读');
    expect(workspace.readChanges, [(0, true), (3, true)]);
  });

  testWidgets('标记未读前仅在有阅读页码时确认，取消不写入', (tester) async {
    await open(tester);
    await tester.drag(find.text('章节 1'), const Offset(100, 0));
    await tester.pumpAndSettle();
    expect(find.text('将重置本章阅读页码，保留历史和书签。'), findsOneWidget);
    await tap(tester, '取消');
    expect(workspace.readChanges, isEmpty);
    await tester.drag(find.text('章节 1'), const Offset(100, 0));
    await tester.pumpAndSettle();
    await tap(tester, '标记未读');
    expect(workspace.readChanges, [(1, false)]);
    await tester.drag(find.text('章节 2'), const Offset(100, 0));
    await tester.pumpAndSettle();
    expect(workspace.readChanges, [(1, false), (2, false)]);
  });

  testWidgets('笔记写入失败时保留输入，可以原地重试', (tester) async {
    await open(tester);
    await _menuAction(tester, '漫画操作', '编辑笔记');
    await tester.enterText(find.byType(TextField), '草稿');
    final previousLog = campusLog;
    final logs = <String>[];
    campusLog = logs.add;
    addTearDown(() => campusLog = previousLog);
    workspace.failWrite = true;
    await tap(tester, '保存');
    expect(find.text('草稿'), findsOneWidget);
    expect(workspace.notes, isEmpty);
    expect(logs.join(), isNot(contains('草稿')));
    expect(find.text('笔记保存失败，请重试'), findsOneWidget);
    workspace.failWrite = false;
    await tap(tester, '保存');
    expect(workspace.notes, '草稿');
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('已读完全书显示单一重读主按钮，窄屏下四项快捷操作与精装封面可见', (tester) async {
    await open(tester, complete: true);
    expect(tester.getSize(find.byType(MangaCoverTile)), const Size(120, 180));
    for (final label in ['已入架', '分类', '追踪', '分享']) {
      expect(find.text(label).hitTestable(), findsOneWidget);
    }
    expect(find.text('重读').hitTestable(), findsOneWidget);
    expect(find.text('开始阅读'), findsNothing);
    expect(find.text('继续阅读'), findsNothing);
    expect(tester.getRect(find.byType(CampusToastAnchor)).bottom, 730 - 12);
    await tap(tester, '筛选与排序');
    await tap(tester, '未读');
    await tap(tester, '排序');
    await tap(tester, '话号');
    await tap(tester, '应用');
    expect(find.text('没有符合条件的章节'), findsOneWidget);
    final button = find.ancestor(of: find.text('重读'), matching: find.byType(FilledButton));
    expect(tester.widget<FilledButton>(button).enabled, isTrue);
    // 目录仍按用户选择筛选，重读来自书目续读决策，无需二次查询目录。
    expect(workspace.filter.unread, MangaFilter.include);
    expect(workspace.filter.sort, MangaChapterSort.number);
    expect(workspace.filter.descending, isTrue);
    expect(workspace.offsets, [0, 0]);
  });

  for (final limit in [5, 10, 25]) {
    testWidgets('D6 接下来 $limit 话按候选顺序直接提交，按实际回执计数', (tester) async {
      await open(tester, connected: true);
      workspace.candidates = List.generate(30, (index) => 79 - index * 2);
      workspace.receipt = {79, 75};
      await _menuAction(tester, '下载未读章节', '接下来 $limit 话');
      expect(find.text('下载未读章节？'), findsNothing);
      expect(workspace.queued, workspace.candidates.take(limit));
      expect(find.text('已将 2 章加入下载队列'), findsOneWidget);
    });
  }

  testWidgets('D6 短批次等待候选时恢复工作区，旧编号不能入队', (tester) async {
    await open(tester, connected: true);
    final query = workspace.pendingCandidates = Completer<void>();
    await tester.tap(find.byTooltip('下载未读章节'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('接下来 5 话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(workspace.pendingCandidates, isNull);
    detailPage.value.service.refresh(restored: true);
    await tester.pump();
    query.complete();
    await tester.pumpAndSettle();
    expect(workspace.queued, isEmpty);
    expect(find.text('已加入下载队列'), findsNothing);
  });

  testWidgets('D6 多选下载回执为空时明确提示未新增', (tester) async {
    await open(tester, connected: true);
    workspace.receipt = {};
    await tap(tester, '章节 0', longPress: true);
    await tap(tester, '下载');
    expect(workspace.queued, [0]);
    expect(find.text('没有新增下载任务'), findsOneWidget);
    expect(find.text('已加入下载队列'), findsNothing);
  });

  testWidgets('单章下载进度只更新本章按钮，点击原地暂停，发布后显示已离线', (tester) async {
    await open(tester, connected: true, downloadedOnly: true);
    expect(find.text('暂无可读的离线章节'), findsOneWidget);
    final header = tester.widget<Text>(find.text('山川'));
    final downloads = find.byWidgetPredicate((widget) => widget is IconButton && widget.tooltip == '下载');
    final other = tester.widget<IconButton>(downloads.at(1));
    Future<void> progress(int pages) async {
      workspace.tasks.add([
        MangaDownloadTask(
          chapterId: 0,
          mangaId: 1,
          instanceId: 'test',
          title: '山川',
          chapterName: '章节 0',
          updatedAt: DateTime.utc(2026),
          status: pages == 10 ? MangaDownloadStatus.published : MangaDownloadStatus.downloading,
          completedPages: pages,
          totalPages: 10,
        ),
      ]);
      await tester.pumpAndSettle();
    }
    await progress(3);
    expect(tester.widget<MangaProgressRing>(find.byType(MangaProgressRing)).progress, .3);
    await progress(8);
    expect(tester.widget<MangaProgressRing>(find.byType(MangaProgressRing)).progress, .8);
    expect(tester.widget<Text>(find.text('山川')), same(header));
    expect(tester.widget<IconButton>(downloads.first), same(other));
    await tester.tap(find.byTooltip('暂停下载'));
    await tester.pumpAndSettle();
    expect(workspace.paused, 0);
    workspace.available.add(0);
    await progress(10);
    expect(find.byTooltip('已离线'), findsOneWidget);
    expect(find.text('开始阅读'), findsOneWidget);
    workspace.available.clear();
    workspace.tasks.add([]);
    await tester.pumpAndSettle();
    expect(find.text('暂无可读的离线章节'), findsOneWidget);
    expect(workspace.offsets, [0]);
  });

  group('详情删除离线', () {
    const all = {0, 1, 2};
    const unavailable = MangaRemoteException('外部存储目录不可用，请重新授权', code: MangaErrorCode.externalStorageUnavailable);
    late MangaService service;
    var refreshes = 0;

    Future<void> openOffline(WidgetTester tester, {
      Set<int> available = all, bool downloadedOnly = false, bool pinEnabled = false, bool wrapInRoute = false,
      Set<int> bookmarked = const {},
    }) async {
      await open(
        tester,
        connected: true,
        chapterNames: const ['章节 0', '章节 1', '章节 2'],
        initialAvailable: available,
        bookmarked: bookmarked,
        downloadedOnly: downloadedOnly,
        recent: downloadedOnly,
        pinEnabled: pinEnabled,
        wrapInRoute: wrapInRoute,
      );
      service = tester.widget<MangaDetailPage>(find.byType(MangaDetailPage)).service;
      refreshes = 0;
      service.addListener(() => refreshes++);
    }

    Finder chapterButton(int id, String label) {
      final row = find.ancestor(of: find.text('章节 $id'), matching: find.byType(CampusCardRow));
      return find.descendant(of: row, matching: find.byTooltip(label));
    }

    void expectOffline(Set<int> ids) {
      expect(workspace.available, ids);
      for (final id in all) {
        expect(chapterButton(id, ids.contains(id) ? '已离线' : '下载'), findsOneWidget, reason: '章节 $id');
      }
    }

    void expectSelected(Set<int> ids) {
      expect(find.text('已选 ${ids.length} 章'), findsOneWidget);
      for (final id in all) {
        final check = find.byWidgetPredicate((w) => w is Semantics && w.properties.checked == ids.contains(id));
        expect(find.ancestor(of: find.text('章节 $id'), matching: check), findsOneWidget, reason: '章节 $id');
      }
    }

    Future<void> closeSelection(WidgetTester tester) async {
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
    }

    Future<void> bookDialog(WidgetTester tester) async {
      await tester.tap(find.byTooltip('漫画操作'));
      await tester.pumpAndSettle();
      await tap(tester, '删除全书离线');
      expect(find.text('删除全书离线？'), findsOneWidget);
    }

    Future<void> deleteBook(WidgetTester tester) async {
      await bookDialog(tester);
      await tap(tester, '删除');
      expect(workspace.deleteMangaCalls, 1);
    }

    Future<void> deleteSelection(WidgetTester tester) async {
      await tap(tester, '删除离线');
      await tap(tester, '删除');
    }

    Future<void> removeFirstThenFail(int mangaId) async {
      workspace.available.remove(0);
      throw unavailable;
    }

    Future<void> failChapterCleanup(int id) async {
      workspace.available.remove(id);
      throw StateError('文件清理失败');
    }

    void expectPartial() {
      expect(find.textContaining('已移除 1 章'), findsOneWidget);
      expect(find.text('已删除离线副本'), findsNothing);
    }

    InkWell batchButton(WidgetTester tester, String label) =>
        tester.widget<InkWell>(find.descendant(of: _batchAction(label), matching: find.byType(InkWell)));

    Finder resumeAt(int id) => find.descendant(
      of: find.ancestor(of: find.text('继续阅读'), matching: find.byType(FilledButton)),
      matching: find.text('章节 $id'),
    );

    Future<void> publish(WidgetTester tester, int id) async {
      workspace.tasks.add([
        MangaDownloadTask(
          chapterId: id,
          mangaId: 1,
          instanceId: 'test',
          title: '山川',
          chapterName: '章节 $id',
          updatedAt: DateTime.utc(2026),
          status: MangaDownloadStatus.published,
        ),
      ]);
      await tester.pump();
    }

    // 删除挂起时进度环持续转动，只推进到确认框或页面退场。
    Future<void> waitForExit(WidgetTester tester, Finder target) async {
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (target.evaluate().isEmpty) break;
      }
      expect(target, findsNothing);
    }

    Future<Completer<void>> pauseBookDeletion(WidgetTester tester) async {
      final pause = workspace.deletePause = Completer<void>();
      await bookDialog(tester);
      await tester.tap(_confirmDelete());
      await waitForExit(tester, find.byType(CampusGlassDialog, skipOffstage: false));
      expect(workspace.deleteMangaCalls, 1);
      return pause;
    }

    MangaService replaceService(_Workspace next) {
      final replacement = MangaService(workspace: next, publisher: _Publisher());
      addTearDown(next.tasks.close);
      addTearDown(replacement.dispose);
      return replacement;
    }

    Future<void> beginBatch(WidgetTester tester) async {
      await tap(tester, '批量管理章节');
      await tap(tester, '全选');
      await tap(tester, '删除离线');
      expect(find.text('删除离线章节？'), findsOneWidget);
    }

    testWidgets('M2 未读下载确认期间详情切换书目又切回，旧确认不能入队', (tester) async {
      await openOffline(tester, available: {});
      await tester.tap(find.byTooltip('下载未读章节'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部未读'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('下载未读章节？'), findsOneWidget);
      for (final id in [2, 1]) {
        detailPage.value = MangaDetailPage(runtime: detailPage.value.runtime, service: service, mangaId: id);
        await tester.pumpAndSettle();
      }
      await tap(tester, '下载');
      expect(workspace.queued, isEmpty);
      expect(find.text('已加入下载队列'), findsNothing);
      expect(chapterButton(0, '下载'), findsOneWidget);
    });

    for (final change in ['替换服务', '恢复备份', '切换书目']) {
      testWidgets('B01 $change 清空选择和旧详情，旧确认不能删除复用编号的章节', (tester) async {
        await openOffline(tester);
        final owner = tester.element(find.byType(MangaDetailPage));
        await beginBatch(tester);
        service.refresh();
        await tester.pump();
        expectSelected(all);
        expect(workspace.offsets, [0]);
        final next = change == '替换服务' ? _Workspace() : workspace;
        next
          ..connected = true
          ..chapterNames = workspace.chapterNames
          ..available.clear()
          ..available.addAll({1, 2});
        final loading = next.nextRead = Completer<MangaRecord>();
        final nextService = next == workspace ? service : replaceService(next);
        final book = change == '切换书目' ? 2 : 1;
        if (change == '恢复备份') {
          service.refresh(restored: true);
        } else {
          detailPage.value = MangaDetailPage(runtime: detailPage.value.runtime, service: nextService, mangaId: book);
        }
        await tester.pump();
        expect(tester.element(find.byType(MangaDetailPage)), same(owner));
        expect(next.nextRead, isNull);
        expect(find.textContaining('已选'), findsNothing);
        expect(find.text('章节 0'), findsNothing);
        expect(find.byTooltip('漫画操作'), findsNothing);
        expect(_batchAction('删除离线'), findsNothing);
        nextService.refresh();
        await tester.pump();
        expect(find.text('章节 0'), findsNothing);
        loading.complete(next.record(book));
        await tester.pumpAndSettle();
        await tap(tester, '删除');
        expect(workspace.deleteChapterCalls, isEmpty);
        expect(next.deleteChapterCalls, isEmpty);
        expect(next.deleteMangaCalls, 0);
        expect(chapterButton(0, '下载'), findsOneWidget);
        expect(chapterButton(1, '已离线'), findsOneWidget);
        expect(find.byTooltip('批量管理章节'), findsOneWidget);
        expect(next.offsets, next == workspace ? [0, 0] : [0]);
      });
    }

    for (final restore in [false, true]) {
      testWidgets('B01 ${restore ? '恢复备份' : '替换服务'}后旧删除收尾不释放新多选的忙态', (tester) async {
        await openOffline(tester);
        final old = workspace.deleteChapterPause = Completer<void>();
        workspace.onDeleteChapter = (_) async => throw unavailable;
        await beginBatch(tester);
        await tester.tap(_confirmDelete());
        await waitForExit(tester, find.byType(CampusGlassDialog, skipOffstage: false));
        expect(workspace.deleteChapterCalls, [0]);
        final next = restore ? workspace : (_Workspace()
          ..connected = true
          ..chapterNames = workspace.chapterNames
          ..available.addAll(all));
        if (restore) {
          service.refresh(restored: true);
        } else {
          detailPage.value = MangaDetailPage(runtime: detailPage.value.runtime, service: replaceService(next), mangaId: 1);
        }
        await tester.pumpAndSettle();
        expect(find.textContaining('已选'), findsNothing);
        final current = next.deleteChapterPause = Completer<void>();
        await beginBatch(tester);
        await tester.tap(_confirmDelete());
        await waitForExit(tester, find.byType(CampusGlassDialog, skipOffstage: false));
        final reads = next.offlineReads;
        old.complete();
        await tester.pump();
        await tester.pump();
        expectSelected(all);
        expect(batchButton(tester, '删除离线').onTap, isNull);
        expect(next.offlineReads, reads);
        expect(find.text('外部存储目录不可用，请检查授权'), findsNothing);
        next.onDeleteChapter = null;
        current.complete();
        await tester.pumpAndSettle();
        expect(next.deleteChapterCalls, [if (restore) 0, 0, 1, 2]);
        expect(next.available, isEmpty);
        expect(find.text('已删除离线副本'), findsOneWidget);
      });
    }

    testWidgets('P01 整书确认说明外部目录和阅读记录，取消不删除', (tester) async {
      await openOffline(tester);
      await bookDialog(tester);
      final body = tester.widget<Text>(find.textContaining('保留阅读记录')).data!;
      await tap(tester, '取消');
      expect(workspace.deleteMangaCalls, 0);
      expectOffline(all);
      expect(body, contains('外部目录'));
    });

    testWidgets('整书删除确认后等候离线索引时重锁再解锁，原确认失效并释放忙态', (tester) async {
      await openOffline(tester, pinEnabled: true);
      service.reportAccess(workspace, unlocked: true);
      await bookDialog(tester);
      final indexed = workspace.offlineReadPause = Completer<Set<int>>();
      await tester.tap(_confirmDelete());
      await waitForExit(tester, find.byType(CampusGlassDialog, skipOffstage: false));
      expect(workspace.offlineReadPause, isNull);
      expect(service.hasActiveOfflineDelete, isTrue);
      service.reportAccess(workspace, unlocked: false);
      service.reportAccess(workspace, unlocked: true);
      indexed.complete(all);
      await tester.pumpAndSettle();
      expect(service.hasActiveOfflineDelete, isFalse);
      expect(refreshes, 0);
      expect(workspace.deleteMangaCalls, 0);
      expectOffline(all);
      expect(find.text('已删除离线副本'), findsNothing);
      await deleteBook(tester);
      expectOffline({});
      expect(refreshes, 1);
    });

    testWidgets('P02 多选确认说明章数和外部目录，取消保留选择', (tester) async {
      await openOffline(tester);
      await tap(tester, '批量管理章节');
      await tap(tester, '章节 0');
      await tap(tester, '章节 1');
      await tap(tester, '删除离线');
      final body = tester.widget<Text>(find.textContaining('保留阅读记录')).data!;
      await tap(tester, '取消');
      expect(workspace.deleteChapterCalls, isEmpty);
      expectSelected({0, 1});
      expect(body, contains('2 章'));
      expect(body, contains('外部目录'));
    });

    testWidgets('D1 混选确认期间新章发布改变了离线交集，原确认失效并保留全选', (tester) async {
      await openOffline(tester, available: {1});
      await beginBatch(tester);
      expect(find.textContaining('删除所选中 1 章的离线副本，其余 2 章不受影响'), findsOneWidget);
      workspace.available.add(2);
      await publish(tester, 2);
      await tester.pumpAndSettle();
      await tap(tester, '删除');
      expectSelected(all);
      expect(workspace.deleteChapterCalls, isEmpty);
      await tap(tester, '删除离线');
      expect(find.textContaining('删除所选中 2 章的离线副本，其余 1 章不受影响'), findsOneWidget);
      await tap(tester, '删除');
      expect(workspace.deleteChapterCalls, [1, 2]);
      expectSelected({0});
    });

    testWidgets('D1 混选确认期间锁屏再解锁，离线交集相同也要重新确认', (tester) async {
      await openOffline(tester, available: {1}, pinEnabled: true);
      service.reportAccess(workspace, unlocked: true);
      await beginBatch(tester);
      service.reportAccess(workspace, unlocked: false);
      service.reportAccess(workspace, unlocked: true);
      await tap(tester, '删除');
      expectSelected(all);
      expect(workspace.deleteChapterCalls, isEmpty);
      expect(workspace.available, {1});
      await deleteSelection(tester);
      expect(workspace.deleteChapterCalls, [1]);
      expectSelected({0, 2});
    });

    testWidgets('D1 混选部分清理失败且核对失败，恢复时只移出已确认离线目标，保留未下载章和书签', (tester) async {
      await openOffline(tester, available: {0, 2}, bookmarked: {1});
      workspace.onDeleteChapter = (id) {
        workspace.failOfflineRead = true;
        return failChapterCleanup(id);
      };
      await beginBatch(tester);
      await tap(tester, '删除');
      expect(workspace.deleteChapterCalls, [0]);
      expectSelected(all);
      expect(batchButton(tester, '删除离线').onTap, isNull);
      expect(batchButton(tester, '下载').onTap, isNull);
      workspace.failOfflineRead = false;
      await tester.tap(find.byTooltip('刷新离线状态'));
      await tester.pumpAndSettle();
      expectSelected({1, 2});
      workspace.onDeleteChapter = null;
      await deleteSelection(tester);
      expect(workspace.deleteChapterCalls, [0, 2]);
      expectSelected({1});
      expect(find.byTooltip('取消书签'), findsOneWidget);
      expect(batchButton(tester, '删除离线').onTap, isNull);
    });

    testWidgets('P03 整书第二章授权失效，仅第一章恢复下载并提示部分移除', (tester) async {
      await openOffline(tester);
      workspace.onDeleteManga = removeFirstThenFail;
      await deleteBook(tester);
      expectOffline({1, 2});
      expectPartial();
    });

    testWidgets('P04 没有已发布任务时整书部分失败仍主动核对索引并通知书库', (tester) async {
      await openOffline(tester);
      late int beforeFailure;
      workspace.onDeleteManga = (id) {
        beforeFailure = workspace.offlineReads;
        return removeFirstThenFail(id);
      };
      await deleteBook(tester);
      expect(workspace.offlineReads, greaterThan(beforeFailure));
      expect(refreshes, 1);
      expectOffline({1, 2});
    });

    Future<void> failSecondChapter(WidgetTester tester) async {
      await openOffline(tester);
      workspace.onDeleteChapter = (id) async {
        if (id == 1) throw unavailable;
        workspace.available.remove(id);
      };
      await tap(tester, '批量管理章节');
      await tap(tester, '全选');
      await deleteSelection(tester);
      expect(workspace.deleteChapterCalls, [0, 1]);
      expectSelected({1, 2});
    }

    testWidgets('P05 多选第二章失败只保留未完成项，退出多选后按钮与离线记录一致', (tester) async {
      await failSecondChapter(tester);
      expectPartial();
      await closeSelection(tester);
      expectOffline({1, 2});
      expect(refreshes, 1);
    });

    testWidgets('P06 多选失败后直接重试，不重复删除已成功的第一章', (tester) async {
      await failSecondChapter(tester);
      workspace.onDeleteChapter = null;
      await deleteSelection(tester);
      expect(workspace.deleteChapterCalls, [0, 1, 1, 2]);
      expectOffline({});
    });

    testWidgets('P07 多选第一章已移除索引但文件清理失败，待删选择不再包含它', (tester) async {
      await openOffline(tester);
      workspace.onDeleteChapter = failChapterCleanup;
      await tap(tester, '批量管理章节');
      await tap(tester, '全选');
      await deleteSelection(tester);
      expect(workspace.deleteChapterCalls, [0]);
      expectSelected({1, 2});
      expectPartial();
      await closeSelection(tester);
      expectOffline({1, 2});
      expect(refreshes, 1);
    });

    testWidgets('P08 整书索引均已移除后抛错，只提示文件清理可能未完成', (tester) async {
      await openOffline(tester);
      workspace.onDeleteManga = (_) async {
        workspace.available.clear();
        throw StateError('文件清理失败');
      };
      await deleteBook(tester);
      expectOffline({});
      expect(find.textContaining('离线记录已移除'), findsOneWidget);
      expect(find.textContaining('文件清理可能未完成'), findsOneWidget);
      expect(find.textContaining('其余章节'), findsNothing);
      expect(find.text('已删除离线副本'), findsNothing);
      expect(refreshes, 1);
    });

    testWidgets('P09 首章授权失效且索引不变，保留离线按钮并只显示脱敏错误', (tester) async {
      await openOffline(tester);
      workspace.onDeleteManga = (_) async => throw unavailable;
      await deleteBook(tester);
      expectOffline(all);
      expect(find.text('外部存储目录不可用，请检查授权'), findsOneWidget);
      expect(find.textContaining('请重新授权'), findsNothing);
    });

    testWidgets('P09 多选首章授权失效且索引不变，保留全部选择和删除操作', (tester) async {
      await openOffline(tester);
      workspace.onDeleteChapter = (_) async => throw unavailable;
      await tap(tester, '批量管理章节');
      await tap(tester, '全选');
      await deleteSelection(tester);
      expect(workspace.deleteChapterCalls, [0]);
      expectSelected(all);
      expect(batchButton(tester, '删除离线').onTap, isNotNull);
      expect(find.text('外部存储目录不可用，请检查授权'), findsOneWidget);
      expect(workspace.queued, isEmpty);
    });

    testWidgets('P10 整书核对失败后禁止旧续读，点击提示条刷新恢复离线状态', (tester) async {
      await openOffline(tester, downloadedOnly: true);
      expect(resumeAt(0), findsOneWidget);
      late int beforeFailure;
      workspace.onDeleteManga = (_) async {
        beforeFailure = workspace.offlineReads;
        workspace.available.remove(0);
        workspace.failOfflineRead = true;
        throw unavailable;
      };
      await deleteBook(tester);
      expect(find.textContaining('暂时无法核对'), findsOneWidget);
      expect(workspace.offlineReads, greaterThan(beforeFailure));
      expect(find.text('已删除离线副本'), findsNothing);
      expect(find.byTooltip('处理中'), findsNothing);
      expect(refreshes, 1);
      expect(find.text('继续阅读'), findsNothing);
      expect(find.text('刷新离线状态'), findsOneWidget);
      workspace.failOfflineRead = false;
      final reads = workspace.offlineReads;
      await tap(tester, '刷新');
      expect(workspace.offlineReads, reads + 1);
      expectOffline({1, 2});
      expect(resumeAt(1), findsOneWidget);
      await bookDialog(tester);
      await tap(tester, '取消');
      expect(workspace.deleteMangaCalls, 1);
    });

    for (final recovery in ['自动回读', '手动刷新', '发布通知']) {
      testWidgets('B02 首章清理和核对失败，$recovery 保留书签与区间起点并仅重试剩余章节', (tester) async {
        await openOffline(tester, bookmarked: {1, 2});
        await tap(tester, '批量管理章节');
        await tap(tester, '全选');
        final reconcile = Completer<Set<int>>();
        workspace.onDeleteChapter = (id) {
          workspace.offlineReadPause = reconcile;
          return failChapterCleanup(id);
        };
        final reload = workspace.nextRead = Completer<MangaRecord>();
        await tap(tester, '删除离线');
        await tester.tap(_confirmDelete());
        await waitForExit(tester, find.byType(CampusGlassDialog, skipOffstage: false));
        expect(workspace.deleteChapterCalls, [0]);
        expect(workspace.offlineReadPause, isNull);
        reconcile.completeError(StateError('暂时无法核对'));
        await tester.pumpAndSettle();
        expect(workspace.nextRead, isNull);
        expectSelected(all);
        expect(batchButton(tester, '删除离线').onTap, isNull);
        expect(batchButton(tester, '下载').onTap, isNull);
        expect(find.byTooltip('刷新离线状态'), findsOneWidget);
        // 回读目录时书签已变化，重试仍须使用进入多选时的元数据。
        workspace.bookmarks.clear();
        workspace.failOfflineRead = recovery != '自动回读';
        reload.complete(workspace.record(1));
        await tester.pumpAndSettle();
        if (recovery != '自动回读') {
          expect(find.textContaining('暂时无法核对'), findsOneWidget);
          expect(batchButton(tester, '删除离线').onTap, isNull);
          workspace.failOfflineRead = false;
          final reads = workspace.offlineReads;
          if (recovery == '手动刷新') {
            await tap(tester, '刷新');
          } else {
            await publish(tester, 1);
            await tester.pumpAndSettle();
          }
          expect(workspace.offlineReads, reads + 1);
        } else {
          expectPartial();
        }
        expectSelected({1, 2});
        expect(find.byTooltip('取消书签'), findsOneWidget);
        expect(batchButton(tester, '删除离线').onTap, isNotNull);
        expect(workspace.queued, isEmpty);
        expect(workspace.deleteChapterCalls, [0]);
        // 先收起可能遮住第三章的提示，长按原终点不能把第一章补回。
        await tester.pump(const Duration(seconds: 7));
        await tester.pumpAndSettle();
        await tap(tester, '章节 2', longPress: true);
        expectSelected({1, 2});
        workspace.onDeleteChapter = null;
        await deleteSelection(tester);
        expect(workspace.deleteChapterCalls, [0, 1, 2]);
        expect(workspace.available, isEmpty);
      });
    }

    testWidgets('B02 核对失败后混选未下载章节，不能重新下载待核对项', (tester) async {
      await openOffline(tester, available: {0, 1});
      await tap(tester, '批量管理章节');
      await tap(tester, '章节 0');
      await tap(tester, '章节 1');
      workspace.onDeleteChapter = (id) {
        workspace.failOfflineRead = true;
        return failChapterCleanup(id);
      };
      await deleteSelection(tester);
      await tap(tester, '全选');
      expectSelected(all);
      expect(batchButton(tester, '下载').onTap, isNull);
      expect(workspace.queued, isEmpty);
      workspace.failOfflineRead = false;
      await tester.tap(find.byTooltip('刷新离线状态'));
      await tester.pumpAndSettle();
      expectSelected({1, 2});
      expect(batchButton(tester, '下载').onTap, isNotNull);
      expect(workspace.deleteChapterCalls, [0]);
    });

    testWidgets('P11 删除前发起的离线回读迟到，不覆盖整书删除结果', (tester) async {
      await openOffline(tester);
      await publish(tester, 0);
      await tester.pumpAndSettle();
      // 用清空终态触发旧回读，避免已发布任务本身把按钮固定为「已离线」。
      final snapshot = {...workspace.available};
      final old = workspace.offlineReadPause = Completer<Set<int>>();
      workspace.tasks.add([]);
      await tester.pump();
      expect(workspace.offlineReadPause, isNull);
      await deleteBook(tester);
      expectOffline({});
      old.complete(snapshot);
      await tester.pumpAndSettle();
      expectOffline({});
    });

    testWidgets('P11 旧详情加载晚于删除收尾，不覆盖新续读与目录', (tester) async {
      await openOffline(tester, downloadedOnly: true);
      final old = workspace.record(1);
      final read = workspace.nextRead = Completer<MangaRecord>();
      await tap(tester, '筛选与排序');
      await tap(tester, '应用');
      expect(workspace.nextRead, isNull);
      workspace.onDeleteManga = removeFirstThenFail;
      await deleteBook(tester);
      expect(resumeAt(1), findsOneWidget);
      final reads = workspace.offlineReads;
      read.complete(old);
      await tester.pumpAndSettle();
      expect(resumeAt(1), findsOneWidget);
      expectOffline({1, 2});
      expect(workspace.offlineReads, reads);
      expect(workspace.offsets, [0, 0]);
    });

    testWidgets('P12 删除期间合并发布与清空终态通知，收尾以最新离线索引为准', (tester) async {
      await openOffline(tester, available: {0, 1});
      workspace.onDeleteManga = removeFirstThenFail;
      final pause = await pauseBookDeletion(tester);
      expect(workspace.tasks.hasListener, isTrue);
      final before = workspace.offlineReads;
      workspace.available.add(2);
      await publish(tester, 2);
      workspace.tasks.add([]);
      await tester.pump();
      final during = workspace.offlineReads;
      pause.complete();
      await tester.pumpAndSettle();
      expectOffline({1, 2});
      expect(during - before, lessThan(2), reason: '删除期间不逐条重查离线索引');
      expect(workspace.offlineReads, greaterThan(during));
    });

    testWidgets('P12 删除期间的通知在收尾详情读取失败时仍触发一次补读', (tester) async {
      await openOffline(tester, available: {0, 1}, downloadedOnly: true);
      final pause = await pauseBookDeletion(tester);
      final reads = workspace.offlineReads;
      await publish(tester, 2);
      workspace.tasks.add([]);
      await tester.pump();
      expect(workspace.offlineReads, reads);
      final reload = workspace.nextRead = Completer<MangaRecord>();
      pause.complete();
      await tester.pump();
      expect(workspace.nextRead, isNull);
      expect(workspace.available, isEmpty);
      workspace.available.add(2);
      reload.completeError(StateError('详情暂不可用'));
      await tester.pumpAndSettle();
      expect(workspace.offlineReads, reads + 1);
      expectOffline({2});
      expect(resumeAt(2), findsOneWidget);
      expect(workspace.deleteMangaCalls, 1);
    });

    for (final fail in [false, true]) {
      testWidgets('#13 多选删除收尾分页挂起，新发布${fail ? '核对与补读都失败' : '核对成功'}时预览和章节行共用快照', (tester) async {
        await openOffline(tester, available: {0, 2}, downloadedOnly: true);
        await tap(tester, '批量管理章节');
        await tap(tester, '章节 2');
        final page = workspace.nextPage = Completer<void>();
        await deleteSelection(tester);
        expect(workspace.nextPage, isNull);
        expectOffline({0});
        final reads = workspace.offlineReads;
        final notification = workspace.offlineReadPause = Completer<Set<int>>();
        workspace.available.add(1);
        await publish(tester, 1);
        await tester.pumpAndSettle();
        expect(workspace.offlineReadPause, isNull);
        expect(chapterButton(1, '已离线'), findsNothing);
        expect(chapterButton(1, '下载'), findsOneWidget);
        final waiting = find.descendant(
          of: find.ancestor(of: find.text('章节 1'), matching: find.byType(CampusCardRow)),
          matching: find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '下载'),
        );
        expect(tester.widget<IconButton>(waiting).onPressed, isNull);
        await _openChapterInfo(tester, find.text('章节 1'));
        expect(findDotted('未下载', containing: true), findsOneWidget);
        if (fail) {
          workspace.failOfflineRead = true;
          notification.completeError(StateError('通知核对失败'));
        } else {
          notification.complete({0, 1});
        }
        await tester.pumpAndSettle();
        page.complete();
        await tester.pumpAndSettle();
        expect(workspace.offlineReads, reads + (fail ? 2 : 1));
        expect(findDotted(fail ? '未下载' : '已离线', containing: true), findsOneWidget);
        await _dismissChapterInfo(tester);
        expect(chapterButton(0, '已离线'), findsOneWidget);
        expect(chapterButton(1, fail ? '下载' : '已离线'), findsOneWidget);
        expect(chapterButton(2, '下载'), findsOneWidget);
        expect(resumeAt(0), findsOneWidget);
        expect(workspace.deleteChapterCalls, [2]);
        expect(workspace.queued, isEmpty);
        if (fail) {
          workspace.failOfflineRead = false;
          workspace.tasks.add([]);
          await tester.pumpAndSettle();
          expectOffline({0, 1});
        }
      });
    }

    testWidgets('B03 新通知读取失败保留已取回的有效快照，待处理通知只补读一次', (tester) async {
      await openOffline(tester, downloadedOnly: true);
      workspace.onDeleteManga = removeFirstThenFail;
      final pause = await pauseBookDeletion(tester);
      await publish(tester, 1);
      final page = workspace.nextPage = Completer<void>();
      pause.complete();
      await tester.pump();
      expect(workspace.nextPage, isNull);
      expect(workspace.available, {1, 2});
      final reads = workspace.offlineReads;
      final notification = workspace.offlineReadPause = Completer<Set<int>>();
      workspace.tasks.add([]);
      await tester.pump();
      expect(workspace.offlineReadPause, isNull);
      notification.completeError(StateError('较新的回读失败'));
      await tester.pump();
      expect(workspace.offlineReads, reads + 1);
      final followUp = workspace.offlineReadPause = Completer<Set<int>>();
      page.complete();
      await tester.pump();
      await tester.pump();
      expect(workspace.offlineReadPause, isNull);
      expect(resumeAt(1), findsOneWidget);
      expectOffline({1, 2});
      followUp.completeError(StateError('补读失败'));
      await tester.pumpAndSettle();
      expect(workspace.offlineReads, reads + 2);
      expectPartial();
      expect(resumeAt(1), findsOneWidget);
      expectOffline({1, 2});
    });

    testWidgets('B05 挂载中锁屏，整书部分失败且详情与通知回读都失败，只写脱敏日志', (tester) async {
      await openOffline(tester, pinEnabled: true);
      service.reportAccess(workspace, unlocked: true);
      workspace.onDeleteManga = removeFirstThenFail;
      final pause = await pauseBookDeletion(tester);
      final logs = <String>[];
      final previousLog = campusLog;
      campusLog = logs.add;
      addTearDown(() => campusLog = previousLog);
      service.reportAccess(workspace, unlocked: false);
      final reload = workspace.nextRead = Completer<MangaRecord>();
      pause.complete();
      await tester.pump();
      expect(workspace.nextRead, isNull);
      expect(workspace.available, {1, 2});
      reload.completeError(StateError('合成异常正文'));
      await tester.pumpAndSettle();
      expect(find.byType(MangaDetailPage), findsOneWidget);
      expect(find.textContaining('已移除'), findsNothing);
      expect(find.text('更新漫画详情失败'), findsNothing);
      expect(find.text('刷新'), findsNothing);
      workspace.failOfflineRead = true;
      await publish(tester, 1);
      await tester.pumpAndSettle();
      expect(find.text('离线状态更新失败'), findsNothing);
      expect(find.text('已删除离线副本'), findsNothing);
      expect(logs.join(), contains('action=deleteOffline'));
      expect(logs.join(), contains('action=detail'));
      expect(logs.join(), contains('action=refreshOffline'));
      expect(logs.join(), isNot(contains('合成异常正文')));
      expect(refreshes, 1);
    });

    testWidgets('B06 部分删除的静默加载被区间选择打断，仍提示部分失败', (tester) async {
      await openOffline(tester);
      workspace.onDeleteChapter = failChapterCleanup;
      await tap(tester, '批量管理章节');
      await tap(tester, '全选');
      final reload = workspace.nextRead = Completer<MangaRecord>();
      await deleteSelection(tester);
      expect(workspace.nextRead, isNull);
      expectSelected({1, 2});
      expect(find.textContaining('已移除'), findsNothing);
      await tap(tester, '章节 0', longPress: true);
      expectSelected(all);
      reload.complete(workspace.record(1));
      await tester.pumpAndSettle();
      expectPartial();
      expectSelected(all);
      expect(workspace.deleteChapterCalls, [0]);
      expect(workspace.offsets, [0]);
    });

    testWidgets('P13 仅限已下载时整书部分删除，续读切到仍离线的第二章', (tester) async {
      await openOffline(tester, available: {0, 1}, downloadedOnly: true);
      final primary = find.ancestor(of: find.text('继续阅读'), matching: find.byType(FilledButton));
      final first = find.descendant(of: primary, matching: find.text('章节 0'));
      expect(first, findsOneWidget);
      workspace.onDeleteManga = removeFirstThenFail;
      await deleteBook(tester);
      expect(first, findsNothing);
      expect(find.descendant(of: primary, matching: find.text('章节 1')), findsOneWidget);
      expect(tester.widget<FilledButton>(primary).enabled, isTrue);
    });

    for (final partial in [false, true]) {
      testWidgets('P14 整书删除中退出详情，${partial ? '部分失败' : '成功'}后仍通知书库且不访问已销毁页面', (tester) async {
        await openOffline(tester, pinEnabled: true, wrapInRoute: true);
        service.reportAccess(workspace, unlocked: true);
        if (partial) workspace.onDeleteManga = removeFirstThenFail;
        final pause = await pauseBookDeletion(tester);
        Navigator.pop(tester.element(find.byType(MangaDetailPage)));
        await waitForExit(tester, find.byType(MangaDetailPage, skipOffstage: false));
        service.reportAccess(workspace, unlocked: null);
        expect(refreshes, 0);
        pause.complete();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(workspace.available, partial ? {1, 2} : <int>{});
        expect(refreshes, 1);
      });
    }

    Future<Completer<void>> pauseSingleDeletion(WidgetTester tester) async {
      final gate = workspace.deleteChapterPause = Completer<void>();
      await tester.tap(chapterButton(0, '已离线'));
      await tester.pumpAndSettle();
      await tap(tester, '删除离线');
      await tester.tap(_confirmDelete());
      await waitForExit(tester, find.byType(CampusGlassDialog, skipOffstage: false));
      expect(workspace.deleteChapterCalls, [0]);
      expect(refreshes, 0);
      return gate;
    }

    testWidgets('P14b 单章已移除索引但文件清理失败，按钮恢复下载并通知书库', (tester) async {
      await openOffline(tester);
      workspace.onDeleteChapter = failChapterCleanup;
      final pause = await pauseSingleDeletion(tester);
      pause.complete();
      await tester.pumpAndSettle();
      expectOffline({1, 2});
      expect(refreshes, 1);
      expect(find.text('下载操作失败'), findsOneWidget);
    });

    testWidgets('B04 已发布单章删除只查一次离线索引，通知回读结束后才提示成功', (tester) async {
      await openOffline(tester);
      await publish(tester, 0);
      await tester.pumpAndSettle();
      final reads = workspace.offlineReads;
      final pause = await pauseSingleDeletion(tester);
      final refresh = workspace.offlineReadPause = Completer<Set<int>>();
      workspace.available.remove(0);
      workspace.tasks.add([]);
      await tester.pump();
      expect(workspace.offlineReads, reads + 1);
      pause.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('已删除离线副本'), findsNothing);
      expect(workspace.offlineReads, reads + 1);
      refresh.complete({1, 2});
      await tester.pumpAndSettle();
      expectOffline({1, 2});
      expect(workspace.offlineReads, reads + 1);
      expect(find.text('已删除离线副本'), findsOneWidget);
      expect(refreshes, 1);
    });

    testWidgets('B04 终态已清空时其他章节先发布，仍在目标删除落库后核对', (tester) async {
      await openOffline(tester, available: {0});
      final reads = workspace.offlineReads;
      final pause = await pauseSingleDeletion(tester);
      workspace.available.add(1);
      await publish(tester, 1);
      await tester.pump();
      expect(workspace.offlineReads, reads);
      pause.complete();
      await tester.pumpAndSettle();
      expect(workspace.offlineReads, reads + 1);
      expectOffline({1});
      expect(refreshes, 1);
    });

    testWidgets('#13 到期删除立即核对，不消耗仍在途的单章删除收尾', (tester) async {
      await openOffline(tester, downloadedOnly: true);
      final pause = await pauseSingleDeletion(tester);
      final reads = workspace.offlineReads;
      workspace.available.remove(1);
      workspace.tasks.add(MangaDownloadSnapshot([], removedByBook: {1: {1}}));
      await tester.pump();
      await tester.pump();
      expect(chapterButton(1, '下载'), findsOneWidget);
      expect(workspace.offlineReads, reads + 1);
      pause.complete();
      await tester.pumpAndSettle();
      expectOffline({2});
      expect(resumeAt(2), findsOneWidget);
      expect(workspace.offlineReads, reads + 2);
      expect(workspace.deleteChapterCalls, [0]);
      expect(refreshes, 1);
    });

    testWidgets('B06 单章删除成功但回读失败，合并提示且刷新后才能续读', (tester) async {
      await openOffline(tester, downloadedOnly: true);
      final pause = await pauseSingleDeletion(tester);
      workspace.failOfflineRead = true;
      pause.complete();
      await tester.pumpAndSettle();
      expect(workspace.available, {1, 2});
      expect(find.text('已删除离线副本，离线状态更新失败'), findsOneWidget);
      expect(find.text('离线状态更新失败'), findsNothing);
      expect(find.text('继续阅读'), findsNothing);
      workspace.failOfflineRead = false;
      await tap(tester, '刷新离线状态');
      expect(resumeAt(1), findsOneWidget);
      expectOffline({1, 2});
      expect(workspace.deleteChapterCalls, [0]);
    });

    testWidgets('B03 单章删除成功但两次回读失败，更早的详情加载不能解除不确定态或恢复已删章续读', (tester) async {
      await openOffline(tester, downloadedOnly: true);
      final page = workspace.nextPage = Completer<void>();
      // 先借书签改写触发静默详情回读，它会在分页处挂起并持有删除前的离线快照。
      await tester.drag(find.text('章节 2'), const Offset(-100, 0));
      await tester.pumpAndSettle();
      expect(workspace.nextPage, isNull);
      workspace.failOfflineRead = true;
      await tester.tap(find.descendant(
        of: find.ancestor(of: find.text('章节 0'), matching: find.byType(CampusCardRow)),
        matching: find.byTooltip('已离线'),
      ));
      await tester.pumpAndSettle();
      await tap(tester, '删除离线');
      await tap(tester, '删除');
      expect(workspace.available, {1, 2});
      expect(find.text('已删除离线副本，离线状态更新失败'), findsOneWidget);
      expect(find.text('继续阅读'), findsNothing);
      expect(find.text('刷新离线状态'), findsOneWidget);
      // 放行更早发起的详情加载，其收尾补读也失败：旧快照绝不能清除不确定态或恢复已删的第 0 章续读。
      page.complete();
      await tester.pumpAndSettle();
      expect(find.text('继续阅读'), findsNothing);
      expect(find.text('刷新离线状态'), findsOneWidget);
      // 恢复可读后手动刷新，才解除不确定态并切换到仍离线的第 1 章。
      workspace.failOfflineRead = false;
      await tap(tester, '刷新离线状态');
      expect(resumeAt(1), findsOneWidget);
      expectOffline({1, 2});
    });

    testWidgets('H01 单章删除与多选删除交错，收尾详情与补读都失败时仍阻止已删章节续读', (tester) async {
      await openOffline(tester, available: {0, 1, 2}, downloadedOnly: true);
      expect(resumeAt(0), findsOneWidget);
      final singlePause = await pauseSingleDeletion(tester);
      // 单章 0 删除进行中切入多选，发起删除 1、2。
      await tap(tester, '批量管理章节');
      await tap(tester, '章节 1');
      await tap(tester, '章节 2');
      final batchPause = Completer<void>();
      workspace.onDeleteChapter = (id) async {
        if (id == 1) await batchPause.future;
        workspace.available.remove(id);
      };
      await tap(tester, '删除离线');
      await tester.tap(_confirmDelete());
      await waitForExit(tester, find.byType(CampusGlassDialog, skipOffstage: false));
      // 单章 0 在多选删除期间完成并通知详情，此时 _deletingOffline 为真。
      workspace.available.remove(0);
      singlePause.complete();
      await tester.pump();
      await tester.pump();
      // 多选 1、2 完成，但收尾详情回读与后续补读均失败。
      final reload = workspace.nextRead = Completer<MangaRecord>();
      workspace.failOfflineRead = true;
      batchPause.complete();
      await tester.pump();
      expect(workspace.nextRead, isNull);
      reload.completeError(StateError('收尾详情读取失败'));
      await tester.pumpAndSettle();
      expect(workspace.available, isEmpty);
      expect(find.text('继续阅读'), findsNothing);
      expect(find.text('刷新离线状态'), findsOneWidget);
      // 恢复后手动刷新才能解除不确定态。
      workspace.failOfflineRead = false;
      await tap(tester, '刷新离线状态');
      expect(find.text('刷新离线状态'), findsNothing);
      expect(find.text('继续阅读'), findsNothing);
    });

    testWidgets('H01 多选静默回读挂起时单章删除回读失败，旧分页不能开放已删章节续读', (tester) async {
      await openOffline(tester, available: {0, 1, 2}, downloadedOnly: true);
      expect(resumeAt(0), findsOneWidget);
      await tap(tester, '批量管理章节');
      await tap(tester, '章节 2');
      final page = workspace.nextPage = Completer<void>();
      await tap(tester, '删除离线');
      await tester.tap(_confirmDelete());
      await waitForExit(tester, find.byType(CampusGlassDialog, skipOffstage: false));
      // 多选删除 2 后已进入 _reloadingAfterDelete 静默回读，并在分页处挂起（此时旧快照仍含 0、1）。
      expect(workspace.nextPage, isNull);
      workspace.failOfflineRead = true;
      await tester.tap(find.descendant(
        of: find.ancestor(of: find.text('章节 0'), matching: find.byType(CampusCardRow)),
        matching: find.byTooltip('已离线'),
      ));
      await tester.pumpAndSettle();
      await tap(tester, '删除离线');
      await tap(tester, '删除');
      expect(workspace.available, {1});
      expect(find.text('已删除离线副本，离线状态更新失败'), findsOneWidget);
      expect(find.text('继续阅读'), findsNothing);
      expect(find.text('刷新离线状态'), findsOneWidget);
      // 放行旧分页且补读也失败：绝不能解除不确定态或恢复已删第 0 章续读。
      page.complete();
      await tester.pumpAndSettle();
      expect(find.text('继续阅读'), findsNothing);
      expect(find.text('刷新离线状态'), findsOneWidget);
      workspace.failOfflineRead = false;
      await tap(tester, '刷新离线状态');
      expect(resumeAt(1), findsOneWidget);
      expectOffline({1});
    });

    testWidgets('H02 单章删除回读在途时，立即封锁已删除章节的离线续读入口', (tester) async {
      await openOffline(tester, available: {0, 1}, downloadedOnly: true);
      expect(resumeAt(0), findsOneWidget);
      final refresh = workspace.offlineReadPause = Completer<Set<int>>();
      await tester.tap(find.descendant(
        of: find.ancestor(of: find.text('章节 0'), matching: find.byType(CampusCardRow)),
        matching: find.byTooltip('已离线'),
      ));
      await tester.pumpAndSettle();
      await tap(tester, '删除离线');
      await tester.tap(_confirmDelete());
      await waitForExit(tester, find.byType(CampusGlassDialog, skipOffstage: false));
      await tester.pump();
      expect(workspace.available, {1});
      expect(workspace.offlineReadPause, isNull);
      // 回读尚未完成期间，绝不能仍显示旧的章节 0 续读入口。
      expect(find.text('继续阅读'), findsNothing);
      expect(find.text('刷新离线状态'), findsOneWidget);
      refresh.complete({1});
      await tester.pumpAndSettle();
      expect(resumeAt(1), findsOneWidget);
    });

    testWidgets('M04 单章与多选均进入待核对后，切换选区至单章目标仍维持删除与下载封锁', (tester) async {
      await openOffline(tester, available: {0, 1}, downloadedOnly: true);
      final singlePause = await pauseSingleDeletion(tester);
      await tap(tester, '批量管理章节');
      await tap(tester, '章节 1');
      final batchPause = Completer<void>();
      workspace.onDeleteChapter = (id) async {
        if (id == 1) {
          await batchPause.future;
          throw unavailable;
        }
        workspace.available.remove(id);
      };
      await tap(tester, '删除离线');
      await tester.tap(_confirmDelete());
      await waitForExit(tester, find.byType(CampusGlassDialog, skipOffstage: false));
      // 单章 0 在多选删除期间完成；随后多选 1 失败且核对与回读都失败。
      workspace.available.remove(0);
      singlePause.complete();
      await tester.pump();
      await tester.pump();
      workspace.failOfflineRead = true;
      batchPause.complete();
      await tester.pumpAndSettle();
      // 保留多选，先勾选 0 再取消 1：单章 0 同样受待核对保护，删除离线钮不可点。
      await tap(tester, '章节 0');
      await tap(tester, '章节 1');
      expect(batchButton(tester, '删除离线').onTap, isNull);
      // 恢复后刷新可解除待核对。
      workspace.failOfflineRead = false;
      await closeSelection(tester);
      await tap(tester, '刷新离线状态');
      expectOffline({1});
    });

    testWidgets('M05 连续两批多选删除中，第二批未改变索引不能吞掉第一批已提交的书库刷新', (tester) async {
      final store = _HomeWorkspace()
        ..connected = true
        ..available.addAll({0, 1})
        ..usedBytes = 4096;
      final homeService = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(homeService.dispose);
      final runtime = _HomeRuntime(homeService);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        theme: campusTheme(),
        home: MangaPage(runtime: runtime),
      ));
      await tester.pumpAndSettle();
      store.events.add(const []);
      await tester.pump();
      await tester.pump();
      var homeRefreshes = 0;
      homeService.addListener(() => homeRefreshes++);
      unawaited(navigator.currentState!.push(CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(runtime: runtime, service: homeService, mangaId: 1),
      )));
      await tester.pumpAndSettle();
      // 第一批：删除 0 移除索引但清理抛错（占用不变），保留 1，并让首批收尾静默加载挂起。
      store.onDeleteChapter = (id) async {
        if (id == 0) {
          store.available.remove(0);
          throw StateError('私密文件清理失败');
        }
        throw unavailable;
      };
      await tap(tester, '批量管理章节');
      await tap(tester, '章节 0');
      await tap(tester, '章节 1');
      final reload1 = store.nextRead = Completer<MangaRecord>();
      await tap(tester, '删除离线');
      await tester.tap(_confirmDelete());
      await waitForExit(tester, find.byType(CampusGlassDialog, skipOffstage: false));
      await tester.pump();
      expect(store.nextRead, isNull);
      expect(store.available, {1});
      // 第一批静默回读尚未结束时直接重试 1（推进 _deleteOpSeq），第二批失败且不改变索引。
      await tap(tester, '删除离线');
      await tap(tester, '删除');
      reload1.complete(await store.manga(1));
      await tester.pumpAndSettle();
      // 第一批已提交的书库刷新绝不能因 _deleteOpSeq 推进被吞掉。
      expect(homeRefreshes, 1);
    });

    for (final locked in [false, true]) {
      testWidgets('B05 B06 单章删除与延迟回读均失败，${locked ? '锁屏不提示' : '仅提示删除错误'}', (tester) async {
        await openOffline(tester, pinEnabled: true);
        service.reportAccess(workspace, unlocked: true);
        workspace.onDeleteChapter = (_) async => throw unavailable;
        final pause = await pauseSingleDeletion(tester);
        final refresh = workspace.offlineReadPause = Completer<Set<int>>();
        if (locked) service.reportAccess(workspace, unlocked: false);
        pause.complete();
        await tester.pump();
        await tester.pump();
        expect(workspace.offlineReadPause, isNull);
        expect(find.text('外部存储目录不可用，请检查授权'), findsNothing);
        refresh.completeError(StateError('回读失败'));
        await tester.pumpAndSettle();
        expect(find.text('外部存储目录不可用，请检查授权'), locked ? findsNothing : findsOneWidget);
        expect(find.text('离线状态更新失败'), findsNothing);
        expect(refreshes, 1);
      });
    }

    testWidgets('P14b 单章删除中切入多选销毁按钮，仍然回读并通知书库', (tester) async {
      await openOffline(tester);
      workspace.onDeleteChapter = failChapterCleanup;
      final reads = workspace.offlineReads;
      final pause = await pauseSingleDeletion(tester);
      await tap(tester, '批量管理章节');
      expect(find.byType(MangaChapterDownloadButton), findsNothing);
      pause.complete();
      await tester.pumpAndSettle();
      expect(workspace.offlineReads, reads + 1);
      expect(refreshes, 1);
      expect(find.text('下载操作失败'), findsNothing);
      await closeSelection(tester);
      expectOffline({1, 2});
      expect(tester.takeException(), isNull);
    });

    for (final restore in [false, true]) {
      testWidgets('B01 单章${restore ? '恢复备份' : '替换服务'}后清空已发布任务，旧确认失效', (tester) async {
        workspace = _Workspace();
        service = replaceService(workspace);
        final active = ValueNotifier(service);
        addTearDown(active.dispose);
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          home: ValueListenableBuilder(
            valueListenable: active,
            builder: (_, value, _) => Scaffold(
              body: MangaChapterDownloads(
                service: value,
                mangaId: 1,
                child: const MangaChapterDownloadButton(chapterId: 0, offline: false),
              ),
            ),
          ),
        ));
        await publish(tester, 0);
        await tester.pumpAndSettle();
        final button = tester.element(find.byType(MangaChapterDownloadButton));
        await tester.tap(find.byTooltip('已离线'));
        await tester.pumpAndSettle();
        await tap(tester, '删除离线');
        final first = workspace;
        final next = restore ? workspace : _Workspace();
        if (restore) {
          service.refresh(restored: true);
        } else {
          active.value = replaceService(next);
        }
        await tester.pump();
        expect(tester.element(find.byType(MangaChapterDownloadButton)), same(button));
        expect(find.byTooltip('已离线'), findsNothing);
        expect(find.byTooltip('下载'), findsOneWidget);
        expect(next.tasks.hasListener, isTrue);
        if (!restore) expect(workspace.tasks.hasListener, isFalse);
        workspace = next;
        await publish(tester, 0);
        await tester.pumpAndSettle();
        expect(find.byTooltip('已离线'), findsOneWidget);
        await tap(tester, '删除');
        expect(first.deleteChapterCalls, isEmpty);
        expect(next.deleteChapterCalls, isEmpty);
      });
    }
  });

  group('下载队列删除离线', () {
    late _QueueWorkspace first;
    late MangaService service;
    late ValueNotifier<MangaService?> active;
    final page = find.byType(MangaDownloadsPage, skipOffstage: false);
    final menu = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '任务操作');

    MangaService serviceFor(_QueueWorkspace store) {
      final result = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(result.dispose);
      return result;
    }

    MangaDownloadTask published(String title) => MangaDownloadTask(
      chapterId: 7, mangaId: 1, instanceId: 'test', title: title, chapterName: '第一话',
      updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.published,
    );

    Future<void> showTask(WidgetTester tester, _QueueWorkspace store, String title, {bool behindDialog = false}) async {
      await tester.pump();
      expect(store.events.hasListener, isTrue);
      store.events.add([published(title)]);
      await tester.pump();
      await tester.pump();
      expect(find.text('已结束'), findsOneWidget);
      expect(find.text(title), findsNothing);
      expect(menu, findsNothing);
      if (behindDialog) return;
      await tap(tester, '已结束');
      expect(find.text(title), findsOneWidget);
      expect(tester.widget<IconButton>(menu).onPressed, isNotNull);
    }

    Future<void> openQueue(WidgetTester tester) async {
      first = _QueueWorkspace();
      service = serviceFor(first);
      active = ValueNotifier<MangaService?>(service);
      addTearDown(active.dispose);
      final runtime = ToolboxRuntime(catalog: (_) => const []);
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: ValueListenableBuilder(
          valueListenable: active,
          builder: (_, current, _) => current == null ? const Scaffold() : MangaDownloadsPage(service: current, runtime: runtime),
        ),
      ));
      await showTask(tester, first, '旧书');
    }

    Future<void> dialog(WidgetTester tester) async {
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tap(tester, '删除离线');
      expect(find.text('删除离线章节？'), findsOneWidget);
    }

    Future<Completer<void>> startDelete(WidgetTester tester, _QueueWorkspace store) async {
      final gate = store.deleteChapterPause = Completer<void>();
      await dialog(tester);
      await tester.tap(_confirmDelete());
      final closing = find.byType(CampusGlassDialog, skipOffstage: false);
      for (var frame = 0; frame < 30 && closing.evaluate().isNotEmpty; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(closing, findsNothing);
      expect(store.deleteChapterCalls, [7]);
      expect(tester.widget<IconButton>(menu).onPressed, isNull);
      return gate;
    }

    for (final restore in [false, true]) {
      testWidgets('B01 ${restore ? '恢复备份' : '替换服务'}后丢弃旧订阅，旧确认不删除复用编号的新任务', (tester) async {
        await openQueue(tester);
        final owner = tester.element(page);
        await dialog(tester);
        final next = restore ? first : _QueueWorkspace();
        final loading = next.loading = Completer<void>();
        if (restore) {
          next.events = StreamController<List<MangaDownloadTask>>.broadcast();
          addTearDown(next.events.close);
          service.refresh(restored: true);
        } else {
          active.value = serviceFor(next);
        }
        await tester.pump();
        expect(tester.element(page), same(owner));
        expect(first.tasks.hasListener, isFalse);
        expect(next.events.hasListener, isFalse);
        expect(find.text('旧书'), findsNothing);
        expect(menu, findsNothing);
        loading.complete();
        await showTask(tester, next, '新书', behindDialog: true);
        first.tasks.add([published('迟到的旧任务')]);
        await tester.pump();
        await tap(tester, '删除');
        expect(first.deleteChapterCalls, isEmpty);
        expect(next.deleteChapterCalls, isEmpty);
        await tap(tester, '已结束');
        expect(find.text('新书'), findsOneWidget);
        expect(find.text('迟到的旧任务'), findsNothing);
      });
    }

    testWidgets('B01 旧服务删除收尾不能释放新服务同编号任务的忙态', (tester) async {
      await openQueue(tester);
      final old = await startDelete(tester, first);
      final next = _QueueWorkspace();
      var refreshes = 0;
      active.value = serviceFor(next)..addListener(() => refreshes++);
      await tester.pump();
      await showTask(tester, next, '新书');
      final current = await startDelete(tester, next);
      old.complete();
      await tester.pump();
      await tester.pump();
      expect(refreshes, 0);
      expect(tester.widget<IconButton>(menu).onPressed, isNull);
      expect(find.byTooltip('打开'), findsNothing);
      current.complete();
      await tester.pumpAndSettle();
      expect(refreshes, 1);
      expect(tester.widget<IconButton>(menu).onPressed, isNotNull);
      expect(next.deleteChapterCalls, [7]);
    });

    for (final state in ['前台', '锁屏', '销毁']) {
      testWidgets('P14b 队列删除异常时刷新书库并记录脱敏堆栈，提示遵守页面状态（$state）', (tester) async {
        await openQueue(tester);
        service.mangaPinEnabled = true;
        service.reportAccess(first, unlocked: true);
        var refreshes = 0;
        service.addListener(() => refreshes++);
        final gate = await startDelete(tester, first);
        if (state == '锁屏') service.reportAccess(first, unlocked: false);
        if (state == '销毁') active.value = null;
        await tester.pump();
        expect(page, state == '销毁' ? findsNothing : findsOneWidget);
        expect(refreshes, 0);
        final previousLog = campusLog;
        final logs = <String>[];
        campusLog = logs.add;
        addTearDown(() => campusLog = previousLog);
        final stack = StackTrace.current;
        gate.completeError(StateError('合成文件路径'), stack);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(refreshes, 1);
        expect(first.deleteChapterCalls, [7]);
        expect(find.text('操作失败，请重试'), state == '前台' ? findsOneWidget : findsNothing);
        expect(find.textContaining('合成文件路径'), findsNothing);
        expect(logs.where((line) => line.contains('errorType=StateError')).single, contains(stack.toString()));
        expect(logs.join(), isNot(contains('合成文件路径')));
      });
    }
    for (final mode in ['单章', '整书', '队列', '队列慢配额']) {
      testWidgets('B04 挂载真实漫画首页监听下载流时，$mode删除只触发一次书库刷新', (tester) async {
        final store = _HomeWorkspace();
        final homeService = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(homeService.dispose);
        final runtime = _HomeRuntime(homeService);
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(MaterialApp(
          navigatorKey: navigator,
          theme: campusTheme(),
          home: MangaPage(runtime: runtime),
        ));
        await tester.pumpAndSettle();
        final targetId = mode == '单章' || mode == '整书' ? 0 : 7;
        MangaDownloadTask item() => MangaDownloadTask(
          chapterId: targetId, mangaId: 1, instanceId: 'test', title: '星图', chapterName: '第一话',
          updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.published,
        );
        // 首次快照被首页基线消费。
        store.events.add([item()]);
        await tester.pump();
        await tester.pump();
        var homeRefreshes = 0;
        homeService.addListener(() => homeRefreshes++);
        Completer<void>? slowQuota;
        if (mode == '单章' || mode == '整书') {
          store.connected = true;
          store.available.add(0);
          unawaited(navigator.currentState!.push(CampusPageRoute<void>(
            builder: (_) => MangaDetailPage(runtime: runtime, service: homeService, mangaId: 1),
          )));
          await tester.pumpAndSettle();
          store.events.add([item()]);
          await tester.pump();
          await tester.pump();
          if (mode == '单章') {
            final target = find.descendant(
              of: find.ancestor(of: find.text('章节 0'), matching: find.byType(CampusCardRow)),
              matching: find.byTooltip('已离线'),
            );
            await tester.tap(target);
            await tester.pumpAndSettle();
            await tap(tester, '删除离线');
            await tap(tester, '删除');
          } else {
            await tester.tap(find.byTooltip('漫画操作'));
            await tester.pumpAndSettle();
            await tap(tester, '删除全书离线');
            await tap(tester, '删除');
          }
        } else {
          unawaited(navigator.currentState!.push(CampusPageRoute<void>(
            builder: (_) => MangaDownloadsPage(runtime: runtime, service: homeService),
          )));
          for (var i = 0; i < 12; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          await showTask(tester, store, '星图');
          await dialog(tester);
          if (mode == '队列慢配额') slowQuota = store.quotaPause = Completer<void>();
          await tester.tap(_confirmDelete());
          for (var i = 0; i < 12; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          if (slowQuota != null) {
            expect(homeRefreshes, 1);
            slowQuota.complete();
          }
        }
        await tester.pumpAndSettle();
        if (mode == '整书') {
          expect(store.deleteMangaCalls, 1);
        } else {
          expect(store.deleteChapterCalls, [targetId]);
        }
        expect(homeRefreshes, 1);
      });
    }

    testWidgets('M01 挂载真实漫画首页监听下载流时，多选连续删除三章只触发一次书库刷新', (tester) async {
      final store = _HomeWorkspace()
        ..connected = true
        ..available.addAll({0, 1, 2})
        ..usedBytes = 12288;
      final remaining = {0, 1, 2};
      MangaDownloadTask taskFor(int id) => MangaDownloadTask(
        chapterId: id, mangaId: 1, instanceId: 'test', title: '星图', chapterName: '第$id话',
        updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.published,
      );
      store.onAfterDeleteChapter = (id) {
        remaining.remove(id);
        store.usedBytes = remaining.length * 4096;
        store.events.add([for (final item in remaining) taskFor(item)]);
      };
      final homeService = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(homeService.dispose);
      final runtime = _HomeRuntime(homeService);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        theme: campusTheme(),
        home: MangaPage(runtime: runtime),
      ));
      await tester.pumpAndSettle();
      store.events.add([for (final item in remaining) taskFor(item)]);
      await tester.pump();
      await tester.pump();
      var homeRefreshes = 0;
      homeService.addListener(() => homeRefreshes++);
      unawaited(navigator.currentState!.push(CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(runtime: runtime, service: homeService, mangaId: 1),
      )));
      await tester.pumpAndSettle();
      store.events.add([for (final item in remaining) taskFor(item)]);
      await tester.pump();
      await tester.pump();
      await tap(tester, '批量管理章节');
      await tap(tester, '章节 0');
      await tap(tester, '章节 1');
      await tap(tester, '章节 2');
      await tap(tester, '删除离线');
      await tap(tester, '删除');
      await tester.pumpAndSettle();
      expect(store.deleteChapterCalls.toSet(), {0, 1, 2});
      expect(homeRefreshes, 1);
    });

    testWidgets('M02 终态已清空且删除中发生无关刷新，私密文件清理失败不改变占用时仍补一次书库刷新', (tester) async {
      final store = _HomeWorkspace()
        ..connected = true
        ..available.add(0)
        ..usedBytes = 4096;
      final homeService = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(homeService.dispose);
      final runtime = _HomeRuntime(homeService);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        theme: campusTheme(),
        home: MangaPage(runtime: runtime),
      ));
      await tester.pumpAndSettle();
      // 终态任务已清空，队列流为空但磁盘占用仍为 4096。
      store.events.add(const []);
      await tester.pump();
      await tester.pump();
      var homeRefreshes = 0;
      homeService.addListener(() => homeRefreshes++);
      unawaited(navigator.currentState!.push(CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(runtime: runtime, service: homeService, mangaId: 1),
      )));
      await tester.pumpAndSettle();
      final deleteGate = Completer<void>();
      store.onDeleteChapter = (id) async {
        await deleteGate.future;
        // 索引已删除但私密文件清理抛错，占用和空任务流均不变。
        store.available.remove(id);
        throw StateError('私密文件清理失败');
      };
      final target = find.descendant(
        of: find.ancestor(of: find.text('章节 0'), matching: find.byType(CampusCardRow)),
        matching: find.byTooltip('已离线'),
      );
      await tester.tap(target);
      await tester.pumpAndSettle();
      await tap(tester, '删除离线');
      await tester.tap(_confirmDelete());
      final closing = find.byType(CampusGlassDialog, skipOffstage: false);
      for (var frame = 0; frame < 30 && closing.evaluate().isNotEmpty; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      // 删除进行中发生无关业务刷新，绝不能抵消删除收尾刷新。
      homeService.refresh();
      await tester.pump();
      expect(homeRefreshes, 1);
      deleteGate.complete();
      await tester.pumpAndSettle();
      expect(store.available, isEmpty);
      expect(homeRefreshes, 2);
    });

    testWidgets('M03 慢配额读取跨越删除收尾，期间新章节发布并清空终态仍触发书库刷新', (tester) async {
      final store = _HomeWorkspace();
      final homeService = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(homeService.dispose);
      final runtime = _HomeRuntime(homeService);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        theme: campusTheme(),
        home: MangaPage(runtime: runtime),
      ));
      await tester.pumpAndSettle();
      MangaDownloadTask taskFor(int id, String title) => MangaDownloadTask(
        chapterId: id, mangaId: 1, instanceId: 'test', title: title, chapterName: '第$id话',
        updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.published,
      );
      store.events.add([taskFor(7, '星图')]);
      await tester.pump();
      await tester.pump();
      var homeRefreshes = 0;
      homeService.addListener(() => homeRefreshes++);
      unawaited(navigator.currentState!.push(CampusPageRoute<void>(
        builder: (_) => MangaDownloadsPage(runtime: runtime, service: homeService),
      )));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await showTask(tester, store, '星图');
      await dialog(tester);
      final slowQuota = store.quotaPause = Completer<void>();
      await tester.tap(_confirmDelete());
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(homeRefreshes, 1);
      // 慢配额尚未返回期间，新章节 8 发布（即便占用与原值一致）且紧接着清空终态任务。
      store.usedBytes = 4096;
      store.events.add([taskFor(8, '新章')]);
      await tester.pump();
      store.events.add(const []);
      await tester.pump();
      slowQuota.complete();
      await tester.pumpAndSettle();
      expect(homeRefreshes, 2);
    });

    testWidgets('M06 无变更删除结束早于慢配额返回，期间并发发布仍触发书库刷新', (tester) async {
      final store = _HomeWorkspace()
        ..connected = true
        ..available.add(0)
        ..usedBytes = 4096;
      final homeService = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(homeService.dispose);
      final runtime = _HomeRuntime(homeService);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        theme: campusTheme(),
        home: MangaPage(runtime: runtime),
      ));
      await tester.pumpAndSettle();
      MangaDownloadTask taskFor(int id) => MangaDownloadTask(
        chapterId: id, mangaId: 1, instanceId: 'test', title: '星图', chapterName: '第$id话',
        updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.published,
      );
      store.events.add([taskFor(0)]);
      await tester.pump();
      await tester.pump();
      var homeRefreshes = 0;
      homeService.addListener(() => homeRefreshes++);
      unawaited(navigator.currentState!.push(CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(runtime: runtime, service: homeService, mangaId: 1),
      )));
      await tester.pumpAndSettle();
      final deleteGate = Completer<void>();
      store.onDeleteManga = (_) async {
        await deleteGate.future;
        throw const MangaRemoteException('外部存储目录不可用', code: MangaErrorCode.externalStorageUnavailable);
      };
      await tester.tap(find.byTooltip('漫画操作'));
      await tester.pumpAndSettle();
      await tap(tester, '删除全书离线');
      await tester.tap(_confirmDelete());
      final closing = find.byType(CampusGlassDialog, skipOffstage: false);
      for (var frame = 0; frame < 30 && closing.evaluate().isNotEmpty; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      // 删除期间章节 2 正常发布，首页慢配额挂起。
      final slowQuota = store.quotaPause = Completer<void>();
      store.usedBytes = 8192;
      store.events.add([taskFor(0), taskFor(2)]);
      await tester.pump();
      // 删除失败且未移除任何索引（shouldRefresh == false），删除作用域先结束。
      deleteGate.complete();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(homeRefreshes, 0);
      // 随后慢配额返回，不能因为历史 duringDelete 永久挂起，应立即刷新书库。
      slowQuota.complete();
      await tester.pumpAndSettle();
      expect(homeRefreshes, 1);
    });

    testWidgets('L03 删除前挂起的旧配额迟到，不污染新代次基线且后续纯进度不重复刷新', (tester) async {
      final store = _HomeWorkspace();
      final homeService = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(homeService.dispose);
      final runtime = _HomeRuntime(homeService);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        theme: campusTheme(),
        home: MangaPage(runtime: runtime),
      ));
      await tester.pumpAndSettle();
      MangaDownloadTask taskFor(int id, MangaDownloadStatus status) => MangaDownloadTask(
        chapterId: id, mangaId: 1, instanceId: 'test', title: '星图', chapterName: '第$id话',
        updatedAt: DateTime.utc(2026), status: status,
      );
      store.events.add([taskFor(7, MangaDownloadStatus.published)]);
      await tester.pump();
      await tester.pump();
      var homeRefreshes = 0;
      homeService.addListener(() => homeRefreshes++);
      unawaited(navigator.currentState!.push(CampusPageRoute<void>(
        builder: (_) => MangaDownloadsPage(runtime: runtime, service: homeService),
      )));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await showTask(tester, store, '星图');
      // 队列页已就绪后，先挂起一条删除前的普通下载进度事件配额读取（仍含已发布章节 7）。
      final staleQuota = store.quotaPause = Completer<void>();
      addTearDown(() {
        if (!staleQuota.isCompleted) staleQuota.complete();
      });
      store.events.add([
        taskFor(7, MangaDownloadStatus.published),
        taskFor(9, MangaDownloadStatus.downloading),
      ]);
      await tester.pump();
      final publishedMenu = find.descendant(of: find.byKey(const ValueKey(7)), matching: menu);
      await tester.ensureVisible(publishedMenu);
      await tester.pump();
      await tester.tap(publishedMenu);
      await tester.pumpAndSettle();
      await tap(tester, '删除离线');
      expect(find.text('删除离线章节？'), findsOneWidget);
      await tester.tap(_confirmDelete());
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(homeRefreshes, 1);
      // 删除收尾后，再发送一条不含新发布的进度快照，随后放行删除前的旧配额。
      store.events.add([taskFor(9, MangaDownloadStatus.downloading)]);
      await tester.pump();
      staleQuota.complete();
      await tester.pumpAndSettle();
      expect(homeRefreshes, 1);
    });

    testWidgets('M07 无广播删除冲突收尾后，后续独立读后删除仍触发书库刷新', (tester) async {
      final store = _HomeWorkspace()
        ..connected = true
        ..available.addAll({0, 1})
        ..usedBytes = 8192;
      final homeService = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(homeService.dispose);
      final runtime = _HomeRuntime(homeService);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        theme: campusTheme(),
        home: MangaPage(runtime: runtime),
      ));
      await tester.pumpAndSettle();
      MangaDownloadTask taskFor(int id) => MangaDownloadTask(
        chapterId: id, mangaId: 1, instanceId: 'test', title: '星图', chapterName: '第$id话',
        updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.published,
      );
      store.events.add([taskFor(0), taskFor(1)]);
      await tester.pump();
      await tester.pump();
      var homeRefreshes = 0;
      homeService.addListener(() => homeRefreshes++);
      unawaited(navigator.currentState!.push(CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(runtime: runtime, service: homeService, mangaId: 1),
      )));
      await tester.pumpAndSettle();
      // 删除 0 因外部文件指纹冲突抛错且不发送队列快照，但收尾仍显式刷新一次（epoch 0 -> 1）。
      store.onDeleteChapter = (_) async =>
          throw const MangaRemoteException('外部文件已变更', code: MangaErrorCode.conflict);
      final target = find.descendant(
        of: find.ancestor(of: find.text('章节 0'), matching: find.byType(CampusCardRow)),
        matching: find.byTooltip('已离线'),
      );
      await tester.tap(target);
      await tester.pumpAndSettle();
      await tap(tester, '删除离线');
      await tap(tester, '删除');
      await tester.pumpAndSettle();
      expect(homeRefreshes, 1);
      // 随后章节 1 到期自动读后删除，队列广播只剩 {0} 且占用下降：绝不能被新代次基线吞掉！
      store.usedBytes = 4096;
      store.events.add([taskFor(0)]);
      await tester.pumpAndSettle();
      expect(homeRefreshes, 2);
    });

    testWidgets('M08 重叠删除先刷新后无变更收尾，期间独立读后删除仍触发第二次书库刷新', (tester) async {
      final store = _HomeWorkspace()
        ..connected = true
        ..available.addAll({0, 1})
        ..usedBytes = 12288;
      final homeService = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(homeService.dispose);
      final runtime = _HomeRuntime(homeService);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        theme: campusTheme(),
        home: MangaPage(runtime: runtime),
      ));
      await tester.pumpAndSettle();
      MangaDownloadTask taskFor(int id, {int mangaId = 1}) => MangaDownloadTask(
        chapterId: id, mangaId: mangaId, instanceId: 'test', title: '星图', chapterName: '第$id话',
        updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.published,
      );
      // 初始离线含本书 0、1 以及另一本书 9。
      store.events.add([taskFor(0), taskFor(1), taskFor(9, mangaId: 2)]);
      await tester.pump();
      await tester.pump();
      var homeRefreshes = 0;
      homeService.addListener(() => homeRefreshes++);
      unawaited(navigator.currentState!.push(CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(runtime: runtime, service: homeService, mangaId: 1),
      )));
      await tester.pumpAndSettle();
      final deleteA = Completer<void>();
      final deleteB = Completer<void>();
      addTearDown(() {
        if (!deleteA.isCompleted) deleteA.complete();
        if (!deleteB.isCompleted) deleteB.complete();
      });
      store.onDeleteChapter = (id) async {
        if (id == 0) {
          await deleteA.future;
          store.available.remove(0);
          return;
        }
        await deleteB.future;
        throw const MangaRemoteException('外部文件已变更', code: MangaErrorCode.conflict);
      };
      store.onAfterDeleteChapter = (id) {
        if (id == 0) {
          store.usedBytes = 8192;
          store.events.add([taskFor(1), taskFor(9, mangaId: 2)]);
        }
      };
      // 1. 发起单章 A (0) 删除并挂起。
      final target0 = find.descendant(
        of: find.ancestor(of: find.text('章节 0'), matching: find.byType(CampusCardRow)),
        matching: find.byTooltip('已离线'),
      );
      await tester.tap(target0);
      await tester.pumpAndSettle();
      await tap(tester, '删除离线');
      await tester.tap(_confirmDelete());
      final closing = find.byType(CampusGlassDialog, skipOffstage: false);
      for (var frame = 0; frame < 30 && closing.evaluate().isNotEmpty; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      // 2. A 在途时切入多选删除 B (1) 并挂起。
      await tap(tester, '批量管理章节');
      await tap(tester, '章节 1');
      await tap(tester, '删除离线');
      await tester.tap(_confirmDelete());
      for (var frame = 0; frame < 30 && closing.evaluate().isNotEmpty; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      // 3. A 先完成并显式刷新书库（epoch 0 -> 1），此时 B 仍在活动。
      deleteA.complete();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(homeRefreshes, 1);
      // 4. B 仍在核对/收尾期间，另一本书的章节 9 到期自动读后删除。
      store.usedBytes = 4096;
      store.events.add([taskFor(1)]);
      await tester.pump();
      await tester.pump();
      // 5. B 冲突无变更收尾，不应吞掉章节 9 的独立读后删除，最终应刷新 2 次。
      deleteB.complete();
      await tester.pumpAndSettle();
      expect(homeRefreshes, 2);
    });

    testWidgets('L03 多章删除一快一慢配额交错，不将中间快照写入新代次基线且纯进度不重刷', (tester) async {
      final store = _HomeWorkspace()
        ..connected = true
        ..available.addAll({0, 1})
        ..usedBytes = 8192;
      final remaining = {0, 1};
      MangaDownloadTask taskFor(int id, [MangaDownloadStatus status = MangaDownloadStatus.published]) => MangaDownloadTask(
        chapterId: id, mangaId: 1, instanceId: 'test', title: '星图', chapterName: '第$id话',
        updatedAt: DateTime.utc(2026), status: status,
      );
      Completer<void>? slowSecond;
      store.onAfterDeleteChapter = (id) {
        remaining.remove(id);
        store.usedBytes = remaining.length * 4096;
        if (id == 1) {
          slowSecond = store.quotaPause = Completer<void>();
          addTearDown(() {
            if (slowSecond != null && !slowSecond!.isCompleted) slowSecond!.complete();
          });
        }
        store.events.add([for (final item in remaining) taskFor(item)]);
      };
      final homeService = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(homeService.dispose);
      final runtime = _HomeRuntime(homeService);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        theme: campusTheme(),
        home: MangaPage(runtime: runtime),
      ));
      await tester.pumpAndSettle();
      store.events.add([taskFor(0), taskFor(1)]);
      await tester.pump();
      await tester.pump();
      var homeRefreshes = 0;
      homeService.addListener(() => homeRefreshes++);
      unawaited(navigator.currentState!.push(CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(runtime: runtime, service: homeService, mangaId: 1),
      )));
      await tester.pumpAndSettle();
      await tap(tester, '批量管理章节');
      await tap(tester, '章节 0');
      await tap(tester, '章节 1');
      await tap(tester, '删除离线');
      await tester.tap(_confirmDelete());
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(homeRefreshes, 1);
      // 放行第二章慢配额，随后再发一条纯进度空发布快照：绝不能触发二次刷新。
      slowSecond?.complete();
      await tester.pump();
      store.events.add([taskFor(9, MangaDownloadStatus.downloading)]);
      await tester.pumpAndSettle();
      expect(homeRefreshes, 1);
    });

    for (final when in ['退场中', '退出后']) {
      testWidgets('L05 从队列直达下载设置，页面$when保存失败不向新页面提示', (tester) async {
        final store = _HomeWorkspace();
        final saveGate = Completer<void>();
        final saves = <bool>[];
        addTearDown(() {
          if (!saveGate.isCompleted) saveGate.complete();
        });
        store.onSaveDownloadPreferences = (next) async {
          saves.add(next.saveAsCbz);
          await saveGate.future;
          throw StateError('保存失败');
        };
        final queueService = MangaService(workspace: store, publisher: _Publisher());
        addTearDown(store.tasks.close);
        addTearDown(queueService.dispose);
        final runtime = _HomeRuntime(queueService);
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          home: MangaDownloadsPage(runtime: runtime, service: queueService),
        ));
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await showTask(tester, store, '星图');
        await tester.tap(find.byTooltip('下载操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('下载设置').hitTestable());
        await tester.pumpAndSettle();
        expect(find.byType(MangaDownloadSettingsPage), findsOneWidget);
        await tester.ensureVisible(find.text('保存为 CBZ'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('保存为 CBZ'));
        await tester.pump();
        expect(saves, [false]);
        // 模拟保存挂起时清栈，强制离开受 PopScope 保护的设置页。
        Navigator.of(tester.element(find.text('保存为 CBZ'))).pop();
        await tester.pump();
        final settings = find.byType(MangaDownloadSettingsPage, skipOffstage: false);
        if (when == '退场中') {
          expect(settings, findsOneWidget);
          saveGate.complete();
          await tester.pump();
        }
        for (var i = 0; i < 20 && settings.evaluate().isNotEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(settings, findsNothing);
        store.events.add([published('星图')]);
        if (!saveGate.isCompleted) saveGate.complete();
        await tester.pumpAndSettle();
        expect(find.byType(MangaDownloadsPage), findsOneWidget);
        expect(find.text('操作未完成，请核对当前设置'), findsNothing);
        expect(find.text('保存失败'), findsNothing);
      });
    }

    testWidgets('B05 L04 挂载真实漫画首页在锁屏或非前台路由时，安全设置与概览失败不弹提示条仅写日志', (tester) async {
      final store = _HomeWorkspace();
      final homeService = MangaService(workspace: store, publisher: _Publisher());
      addTearDown(store.tasks.close);
      addTearDown(homeService.dispose);
      final runtime = _HomeRuntime(homeService);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        theme: campusTheme(),
        home: MangaPage(runtime: runtime),
      ));
      await tester.pumpAndSettle();
      final logs = <String>[];
      final previousLog = campusLog;
      campusLog = logs.add;
      addTearDown(() => campusLog = previousLog);
      // 场景一：锁屏时首页读取失败仅写日志不弹提示条。
      homeService.mangaPinEnabled = true;
      homeService.reportAccess(store, unlocked: false);
      store.failHomeReads = true;
      homeService.refresh();
      await tester.pumpAndSettle();
      expect(find.text('漫画安全设置读取失败，请重新打开'), findsNothing);
      expect(find.text('漫画概览读取失败'), findsNothing);
      expect(logs.join(), contains('action=loadPrivacy'));
      expect(logs.join(), contains('action=overview'));
      // 场景二：已解锁但被子路由覆盖（非前台路由）时，首页概览失败也不在顶层弹条覆盖子页结果。
      homeService.reportAccess(store, unlocked: true);
      unawaited(navigator.currentState!.push(CampusPageRoute<void>(builder: (_) => const Scaffold(body: Text('子页面')))));
      await tester.pumpAndSettle();
      homeService.refresh();
      await tester.pumpAndSettle();
      expect(find.text('漫画安全设置读取失败，请重新打开'), findsNothing);
      expect(find.text('漫画概览读取失败'), findsNothing);
    });
  });

  testWidgets('详情刷新章节直接打开验证，保存会话后仅重读一次', (tester) async {
    await open(tester, connected: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    detailPage.value.service.reportAccess(workspace, unlocked: true);
    await _menuAction(tester, '漫画操作', '刷新章节');
    expect(find.text('图源需要验证'), findsNothing);
    expect(workspace.verification, ['刷新', '验证', '保存', '刷新']);
    expect(workspace.offsets, [0, 0]);
  });

  testWidgets('D4 网页打开拒绝图源键、私网与敏感参数，公开链接仅点按后外开，失败可见', (tester) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    final launched = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'launch');
      expect(call.arguments['useWebView'], isFalse);
      expect(call.arguments['useSafariVC'], isFalse);
      launched.add(call.arguments['url'] as String);
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await open(tester, connected: true);
    for (final source in ['book', 'https://127.0.0.1/read', 'https://books.example.org/read?token=sample']) {
      workspace.sourceUrl = source;
      detailPage.value.service.refresh(restored: true);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('漫画操作'));
      await tester.pumpAndSettle();
      expect(find.text('网页打开'), findsNothing);
      expect(find.text('编辑笔记'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
    workspace.sourceUrl = 'https://books.example.org/read/42';
    detailPage.value.service.refresh(restored: true);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('漫画操作'));
    await tester.pumpAndSettle();
    expect(launched, isEmpty);
    await tap(tester, '网页打开');
    expect(launched, [workspace.sourceUrl]);
    expect(find.text('无法打开浏览器'), findsOneWidget);
  });

  Future<void> openCategories(WidgetTester tester, _CategoryHistoryWorkspace store) async {
    final service = MangaService(workspace: store, publisher: _Publisher());
    addTearDown(store.tasks.close);
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaDetailPage(service: service, runtime: ToolboxRuntime(catalog: (_) => const []), mangaId: 1),
    ));
    await tester.pumpAndSettle();
  }

  for (final entry in ['加入书架', '分类']) {
    testWidgets('D8 $entry 遇同名收藏，取消或查看已有都不入架，不展示旧分类草稿', (tester) async {
      final store = _CategoryHistoryWorkspace()..favoriteTitles.addAll({1: '山川', 7: '山川'});
      await openCategories(tester, store);
      await tap(tester, entry);
      expect(store.duplicateLookups, [('山川', 1)]);
      for (final action in ['仍要加入', '查看已有', '迁移']) {
        expect(find.text(action), findsOneWidget);
      }
      expect(find.byType(CheckboxListTile), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(store.selection, isNull);
      await tap(tester, entry);
      await tap(tester, '查看已有');
      expect(tester.widget<MangaDetailPage>(find.byType(MangaDetailPage)).mangaId, 7);
      expect(find.text('已入架'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.widget<MangaDetailPage>(find.byType(MangaDetailPage)).mangaId, 1);
      expect(store.selection, isNull);
    });
  }

  testWidgets('D8 明确仍要加入后才按默认分类收藏本书，原收藏保持不动', (tester) async {
    final store = _CategoryHistoryWorkspace()..favoriteTitles[7] = '山川';
    await openCategories(tester, store);
    await tap(tester, '加入书架');
    expect(store.selection, isNull);
    await tap(tester, '仍要加入');
    expect(store.selection, isEmpty);
    expect(find.text('已入架'), findsOneWidget);
    expect(store.duplicateLookups, [('山川', 1)]);
  });

  testWidgets('D8 迁移以回读后的同名收藏为原书，排除同源图源，返回后不收藏候选', (tester) async {
    final store = _CategoryHistoryWorkspace()..favoriteTitles[7] = '山川';
    await openCategories(tester, store);
    await tap(tester, '分类');
    await tap(tester, '迁移');
    final migration = tester.widget<MangaMigrationPage>(find.byType(MangaMigrationPage));
    expect(migration.book.id, 7);
    expect(migration.book.favorite, isTrue);
    expect(find.text('请先添加远端图源或启用其他扩展'), findsOneWidget);
    expect(find.text('按书名搜索'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(store.offsets, [0, 0]);
    expect(store.selection, isNull);
    expect(find.text('加入书架'), findsOneWidget);
  });

  testWidgets('D8 确认期间同名收藏已移出书架，不迁移也不顺势入架', (tester) async {
    final store = _CategoryHistoryWorkspace()..favoriteTitles[7] = '山川';
    await openCategories(tester, store);
    await tap(tester, '加入书架');
    store.favoriteTitles.clear();
    await tap(tester, '迁移');
    expect(find.byType(MangaMigrationPage), findsNothing);
    expect(store.selection, isNull);
    expect(find.text('同名收藏已变更，请重新操作'), findsOneWidget);
  });

  testWidgets('D8 查重挂起期间恢复工作区，旧结果不能绕过新一代确认', (tester) async {
    final store = _CategoryHistoryWorkspace();
    final query = store.pendingLookup = Completer<int?>();
    await openCategories(tester, store);
    await tester.tap(find.text('加入书架'));
    await tester.pump();
    expect(store.duplicateLookups, [('山川', 1)]);
    tester.widget<MangaDetailPage>(find.byType(MangaDetailPage)).service.refresh(restored: true);
    await tester.pump();
    query.complete(null);
    await tester.pumpAndSettle();
    expect(store.selection, isNull);
    expect(find.text('加入书架'), findsOneWidget);
  });

  testWidgets('未入架详情保留既有分类，不被自动入架分类覆盖', (tester) async {
    final store = _CategoryHistoryWorkspace()..existing = {9};
    await openCategories(tester, store);
    await tap(tester, '加入书架');
    expect(store.selection, {9});
    expect(find.text('已入架'), findsOneWidget);
  });

  testWidgets('D7 已收藏漫画删除原分类并复用编号，取消选择器后重开仍不勾选新分类', (tester) async {
    final store = _CategoryHistoryWorkspace()
      ..selection = {9}
      ..customCategory = '长篇';
    await openCategories(tester, store);
    await tap(tester, '分类');
    bool? checked() => tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value;
    expect(find.text('长篇'), findsOneWidget);
    expect(checked(), isTrue);
    await tap(tester, '管理');
    await _menuAction(tester, '分类操作', '删除分类');
    await tap(tester, '删除');
    expect(store.selection, isEmpty);
    await tester.tap(find.byTooltip('新建分类'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '短篇');
    await tester.tap(find.descendant(of: find.byType(CampusGlassDialog), matching: find.text('保存')));
    await tester.pumpAndSettle();
    expect(store.customCategory, '短篇');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('短篇'), findsOneWidget);
    expect(checked(), isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNothing);
    await tap(tester, '分类');
    expect(find.text('短篇'), findsOneWidget);
    expect(checked(), isFalse);
    expect(store.selection, isEmpty);
  });

  testWidgets('未入架详情可当场新建分类，勾选后随收藏一次保存', (tester) async {
    final store = _CategoryHistoryWorkspace();
    await openCategories(tester, store);
    await tap(tester, '分类');
    await tap(tester, '新建');
    await tap(tester, '创建');
    expect(find.text('请输入分类名称'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '  短篇  ');
    await tap(tester, '创建');
    expect(find.text('短篇'), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value, isTrue);
    expect(store.selection, isNull);
    await tester.tap(find.text('加入书架').last);
    await tester.pumpAndSettle();
    expect(store.selection, {9});
    expect(find.text('已入架'), findsOneWidget);
  });

  testWidgets('历史空态可直接导入和接入图源，续读显示实际页码，离线无可读章时不跳转', (tester) async {
    final store = _CategoryHistoryWorkspace();
    final service = MangaService(workspace: store, publisher: _Publisher());
    addTearDown(store.tasks.close);
    addTearDown(service.dispose);
    var browse = false;
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaHistoryView(
        service: service,
        runtime: ToolboxRuntime(catalog: (_) => const []),
        onBrowse: () => browse = true,
      ),
    ));
    await tester.pumpAndSettle();
    await tap(tester, '接入图源');
    expect(browse, isTrue);
    await tap(tester, '导入本地漫画');
    expect(find.text('归档文件'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    store.rows.add(MangaHistoryRecord(
      mangaId: 1, chapterId: 65, title: '山川', chapterName: '第66话',
      readAt: DateTime.utc(2026, 1, 1, 6, 20).millisecondsSinceEpoch, readDuration: 5000, lastPageRead: 1,
    ));
    service.refresh();
    await tester.pumpAndSettle();
    expect(find.text('第66话'), findsOneWidget);
    expect(findDotted('第2页 · 14:20', containing: true), findsOneWidget);
    await tester.tap(find.text('山川'));
    await tester.pumpAndSettle();
    expect(find.text('暂无可读的离线章节'), findsOneWidget);
  });
}

class _CategoryHistoryWorkspace extends _Workspace {
  Set<int>? selection;
  Set<int> existing = {};
  String? customCategory;
  final rows = <MangaHistoryRecord>[];
  final duplicateLookups = <(String, int)>[];
  Completer<int?>? pendingLookup;

  @override
  Future<int?> findExactFavoriteByTitle(String title, {required int excludeMangaId}) {
    duplicateLookups.add((title, excludeMangaId));
    return pendingLookup?.future ?? super.findExactFavoriteByTitle(title, excludeMangaId: excludeMangaId);
  }

  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings(defaultCategoryId: 0);

  @override
  Future<MangaRecord> manga(int mangaId) async => MangaRecord(
    id: mangaId,
    totalCount: 320,
    unreadCount: 318,
    downloadedOnly: true,
    remoteInstanceId: 'test',
    categoryIds: Set.unmodifiable(selection ?? existing),
    data: BackupManga(
      source: mangaId == 1 ? const MihonSourceId(11) : const MihonSourceId(42),
      title: '山川', url: 'book', favorite: mangaId == 1 ? selection != null : favoriteTitles.containsKey(mangaId),
    ),
  );

  @override
  Future<List<MangaCategory>> categories() async => [
    const MangaCategory(id: 0, order: 0, name: '默认'),
    if (customCategory case final name?) MangaCategory(id: 9, order: 1, name: name),
  ];

  @override
  Future<MangaModuleOverview> overview() async => MangaModuleOverview(
    totalCount: 1, categoryCounts: {if (selection?.contains(9) ?? false) 9: 1},
  );

  @override
  Future<void> deleteCategory(int id) async {
    expect(id, 9);
    customCategory = null;
    selection?.remove(id);
  }

  @override
  Future<int> createCategory(String name) async {
    expect(name, '短篇');
    customCategory = name;
    return 9;
  }

  @override
  Future<void> setFavorite(Set<int> mangaIds, bool favorite, {Set<int>? categoryIds}) async {
    expect(mangaIds, {1});
    expect(favorite, isTrue);
    expect(selection, isNull);
    selection = categoryIds ?? existing;
  }

  @override
  Future<List<MangaHistoryRecord>> history({String query = '', int offset = 0, int limit = 100}) async => rows;
}

class _QueueWorkspace extends _Workspace {
  late StreamController<List<MangaDownloadTask>> events = tasks;
  Completer<void>? loading;

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() {
    final stream = events.stream;
    final wait = loading;
    return wait == null ? stream : wait.future.asStream().asyncExpand((_) => stream);
  }

  @override
  Future<MangaDownloadPreferences> downloadPreferences() async => const MangaDownloadPreferences();

  @override
  Future<MangaDownloadQuotaUsage> downloadQuota() async => const MangaDownloadQuotaUsage(quotaBytes: 2 << 30, usedBytes: 0);
}

class _HomeRuntime extends Fake implements ToolboxRuntime {
  _HomeRuntime(this._service);
  final MangaService _service;

  @override
  Future<void> initialize() async {}

  @override
  Future<T> service<T extends ToolboxService>(String id) async => _service as T;

  @override
  DisplayOrientationPort? get displayOrientation => null;

  @override
  ToolboxImagePick? get pickImage => null;
}

class _HomeWorkspace extends _QueueWorkspace {
  bool failHomeReads = false;
  int usedBytes = 4096;
  Completer<void>? quotaPause;
  void Function(int chapterId)? onAfterDeleteChapter;
  Future<void> Function(MangaDownloadPreferences prefs)? onSaveDownloadPreferences;

  @override
  Future<MangaMaintenancePreferences> maintenancePreferences() async => const MangaMaintenancePreferences();

  @override
  Future<void> saveDownloadPreferences(MangaDownloadPreferences preferences) async {
    if (onSaveDownloadPreferences != null) {
      await onSaveDownloadPreferences!(preferences);
    }
  }

  @override
  Future<bool> hasMangaPin() async => false;

  @override
  Future<bool> verifyMangaPin(String pin) async => pin == '1234';

  @override
  Future<MangaModuleSettings> moduleSettings() async {
    if (failHomeReads) throw StateError('安全设置读取失败');
    return const MangaModuleSettings();
  }

  @override
  Future<MangaReaderPreferences> readerPreferences() async => const MangaReaderPreferences();

  @override
  Future<MangaModuleOverview> overview() async {
    if (failHomeReads) throw StateError('概览读取失败');
    return const MangaModuleOverview(totalCount: 1);
  }

  @override
  Future<List<MangaCategory>> categories() async => const [MangaCategory(id: 0, name: '默认', order: 0)];

  @override
  Future<MangaLibraryPreferences> preferences() async => const MangaLibraryPreferences();

  @override
  Future<List<MangaLibraryEntry>> library({
    int? categoryId,
    bool favorite = true,
    bool downloadedOnly = false,
    MihonSourceId? sourceId,
    String query = '',
    MangaLibraryPreferences preferences = const MangaLibraryPreferences(),
    int offset = 0,
    int limit = 60,
  }) async => const [];

  @override
  Future<MangaDownloadQuotaUsage> downloadQuota() async {
    await quotaPause?.future;
    return MangaDownloadQuotaUsage(quotaBytes: 2 << 30, usedBytes: usedBytes);
  }

  @override
  Future<void> deleteOfflineChapter(int chapterId) async {
    await super.deleteOfflineChapter(chapterId);
    if (onAfterDeleteChapter != null) {
      onAfterDeleteChapter!(chapterId);
      return;
    }
    usedBytes = 0;
    events.add(const []);
  }

  @override
  Future<void> deleteOfflineManga(int mangaId) async {
    await super.deleteOfflineManga(mangaId);
    usedBytes = 0;
    events.add(const []);
  }
}
