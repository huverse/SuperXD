import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/anime_export.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart' as rule;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/gateway/anime/anime_download_queue.dart';
import 'package:superxd/local/anime_offline_store.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

import 'anime_ui_support.dart';
import 'manga_ui_support.dart' show MangaWidgetTest;
import 'text_fit_support.dart';

final _sky = AnimeSubject(subjectId: 'sky', title: '合成星轨', updatedAt: DateTime.utc(2026));
final _sea = AnimeSubject(subjectId: 'sea', title: '合成的漫长海岸线和群山之间的风景', updatedAt: DateTime.utc(2026));

/// 只替换网络响应及测试番剧元数据，队列、配额、读写、校验、状态流均使用实际引擎。
class _DownloadEngine extends FakeAnimeWorkspace implements AnimeDownloadsPort {
  _DownloadEngine(this.store, this.queue);

  final AnimeOfflineStore store;
  final AnimeDownloadQueue queue;
  late AnimePlayLaunchRequest _request;

  @override
  Future<void> downloadsReady({bool retry = false}) => queue.start(retry: retry);

  @override
  Future<bool> enqueueEpisode(AnimePlayLaunchRequest request, {Future<bool?> Function()? confirmLegacy}) async {
    _request = request;
    await queue.enqueue(AnimeDownloadRequest(
      id: AnimeOfflineId(
        subjectId: request.subject.subjectId,
        episodeId: request.episodeId,
        sourceId: request.sourceId,
        roadKey: request.roadKey,
      ),
      url: Uri.parse(request.road!.episodes[request.episodeIndex].url),
      kind: AnimeDownloadKind.mp4,
    ));
    return true;
  }

  @override
  List<AnimeDownloadItem> get downloadTasks => [
    for (final task in queue.tasks)
      AnimeDownloadItem(
        taskKey: task.taskKey,
        subject: _request.subject,
        episodeId: task.id.episodeId,
        episode: _request.episode,
        episodeTitle: _request.episode.title,
        sourceId: task.id.sourceId,
        roadKey: task.id.roadKey,
        receivedBytes: task.receivedBytes,
        totalBytes: task.totalBytes,
        totalSegments: task.totalSegments,
        completedSegments: task.completedSegments,
        state: AnimeDownloadState.values.byName(task.status.name),
        failure: task.error == null ? null : AnimeDownloadFailure.values.byName(task.error!.name),
      ),
  ];

  @override
  int get downloadUsedBytes => store.usedBytes;
  @override
  Stream<void> get downloadChanges => queue.changes;
  @override
  Future<void> retryDownload(String taskKey) => queue.retry(taskKey);
  @override
  Future<void> deleteDownload(String taskKey) => queue.deleteEpisode(taskKey);
  @override
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId) async => null;

  @override
  Future<String?> offlinePath(String taskKey) async {
    final dir = await store.readable(taskKey);
    return dir == null ? null : '${dir.path}/video.mp4';
  }

  @override
  Future<void> close() => queue.close().whenComplete(store.close);
}

AnimeDownloadItem _task(
  int n,
  AnimeDownloadState state, {
  AnimeSubject? subject,
  int received = 1,
  int? total = 4 << 20,
  int? segments,
  int completed = 0,
  bool needsSource = false,
  String? sourceDigest,
  Map<AnimeSidecarKind, AnimeSidecarStatus> sidecarStatus = const {},
}) => AnimeDownloadItem(
  taskKey: 'task$n',
  subject: subject ?? _sky,
  episode: AnimeEpisode(
    subjectId: (subject ?? _sky).subjectId,
    seasonId: 's2',
    episodeId: 'ep$n',
    episodeNumber: n.toDouble(),
    title: '合成第$n集',
  ),
  episodeId: 'ep$n',
  episodeTitle: '合成第$n集',
  sourceId: 'source$n',
  sourceName: '合成源',
  roadKey: 'road$n',
  roadName: '线路甲',
  state: state,
  failure: state == AnimeDownloadState.failed ? AnimeDownloadFailure.network : null,
  receivedBytes: (state == AnimeDownloadState.completed ? 4 : received) << 20,
  totalBytes: total,
  completedSegments: completed,
  totalSegments: segments,
  needsSource: needsSource,
  sourceDigest: sourceDigest,
  sidecarStatus: sidecarStatus,
);

class _Queue extends Fake implements AnimeWorkspacePort, AnimeDownloadsPort, AnimeExportPort {
  _Queue(this._downloadTasks);
  final _events = StreamController<void>.broadcast();
  final actions = <String>[];
  final launched = <AnimePlayLaunchRequest>[];
  late final service = AnimeService(workspace: this, onOpenPlayer: (request) async => launched.add(request));
  AnimeSettings stored = const AnimeSettings();
  Completer<String?>? verification;
  Completer<void>? pausing;
  final choices = Completer<List<AnimeExportKind>>();
  Completer<void>? reconcile;

  @override
  Future<void> downloadsReady({bool retry = false}) async {
    if (retry) reconcile = null;
    await reconcile?.future;
  }

  @override
  Future<List<AnimeExportKind>> exportChoices(String taskKey) => choices.future;

  @override
  Future<bool> exportEpisode(String taskKey, AnimeExportKind kind, {required bool Function() current}) async {
    if (!current()) return false;
    actions.add('export/$taskKey/${kind.name}');
    return true;
  }

  List<AnimeDownloadItem> _downloadTasks;
  int reads = 0;
  @override
  List<AnimeDownloadItem> get downloadTasks {
    reads++;
    return _downloadTasks;
  }
  @override
  Stream<void> get downloadChanges => _events.stream;
  @override
  int get downloadUsedBytes => 1 << 30;

  @override
  Future<void> pauseAll() async => actions.add('pause');
  @override
  Future<void> resumeAll({Future<void>? cancel}) async => actions.add('resume');
  @override
  Future<void> clearCompleted() async => actions.add('clear-completed');
  @override
  Future<void> clearFailed() async => actions.add('clear-failed');
  @override
  Future<void> restoreCompleted() async => actions.add('restore');
  @override
  Future<List<AnimeCorruptArtifact>> listCorruptArtifacts() async => [(taskKey: 'bad', bytes: 2048)];
  @override
  Future<int> cleanCorruptArtifacts({Set<String>? taskKeys}) async {
    actions.add('clean/${taskKeys!.single}');
    return 1;
  }

  void replace(List<AnimeDownloadItem> tasks) {
    _downloadTasks = tasks;
    _events.add(null);
  }

  @override
  Future<void> pauseDownload(String taskKey) async {
    actions.add('pause/$taskKey');
    await pausing?.future;
  }

  @override
  Future<void> resumeDownload(String taskKey) async => actions.add('resume/$taskKey');
  @override
  Future<bool> recoverDownload(String taskKey, {required Future<void> cancel, AnimeSidecarKind? sidecar}) async {
    actions.add('recover/$taskKey');
    return true;
  }
  @override
  Future<void> retryDownload(String taskKey) async => actions.add('retry/$taskKey');
  @override
  Future<void> retrySidecars(String taskKey, {AnimeSidecarKind? kind}) async =>
      actions.add('retry/$taskKey/${kind?.name}');
  @override
  Future<void> prioritizeDownload(String taskKey) async => actions.add('first/$taskKey');

  @override
  Future<void> deleteDownload(String taskKey) async {
    actions.add('delete/$taskKey');
    replace(downloadTasks.where((e) => e.taskKey != taskKey).toList());
  }

  @override
  Future<void> deleteSubjectDownloads(String subjectId) async {
    actions.add('clear/$subjectId');
    replace(downloadTasks.where((e) => e.subject.subjectId != subjectId).toList());
  }

  @override
  Future<String?> offlinePath(String taskKey) async {
    actions.add('verify/$taskKey');
    return verification == null ? '/sample/$taskKey.mp4' : await verification!.future;
  }

  @override
  Future<void> saveSettings(AnimeSettings settings) async => stored = settings;
  @override
  Future<AnimeWatchProgress> loadProgress(String subjectId, String episodeId) async {
    actions.add('progress/$subjectId/$episodeId');
    return AnimeWatchProgress(
      subjectId: subjectId,
      episodeId: episodeId,
      roadKey: 'road4',
      sourceId: 'source4',
      updatedAt: DateTime.utc(2026),
      positionMs: 145000,
      durationMs: 1200000,
    );
  }

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async => [];
  @override
  Future<List<AnimeWatchProgress>> listContinueWatching(int limit) async => [];
  @override
  Future<AnimeWorkspaceStats> stats() async => const AnimeWorkspaceStats();
  @override
  Future<void> close() async => _events.close();
}

Future<_Queue> _open(WidgetTester tester, List<AnimeDownloadItem> tasks) async {
  final queue = _Queue(tasks);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 800);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: campusTheme(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
      child: child!,
    ),
    home: AnimeDownloadsPage(service: queue.service),
  ));
  await tester.pump();
  return queue;
}

Future<void> _press(WidgetTester tester, Finder finder) async {
  if (finder.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }
  await tester.tap(finder);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

Iterable<double?> _bars(WidgetTester tester, String label) => tester
    .widgetList<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
    .where((bar) => bar.semanticsLabel == label)
    .map((bar) => bar.value);

void _downloadTest(
  String name,
  List<AnimeDownloadItem> tasks,
  Future<void> Function(WidgetTester tester, _Queue queue) exercise,
) {
  testWidgets(name, (tester) async {
    final queue = await _open(tester, tasks);
    try {
      await exercise(tester, queue);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      if (queue.verification case final gate? when !gate.isCompleted) gate.complete(null);
      if (queue.pausing case final gate? when !gate.isCompleted) gate.complete();
      await queue.service.close();
    }
  });
}

void main() => downloadsTests();

void downloadsTests() {
  _downloadTest('满队列批量变更只在下一帧读取一次最新快照', [_task(1, AnimeDownloadState.queued)], (tester, queue) async {
    final before = queue.reads;
    for (var i = 1; i <= AnimeDownloadQueue.maxTasks; i++) {
      queue.replace([_task(i, AnimeDownloadState.paused)]);
    }
    await tester.pumpAndSettle();
    expect(queue.reads - before, 1);
    expect(find.text('合成第${AnimeDownloadQueue.maxTasks}集'), findsOneWidget);
  });

  _downloadTest('HLS 按分片显示进度，不能按已收字节推测总量', [
    _task(1, AnimeDownloadState.running, total: null, segments: 8, completed: 3),
  ], (tester, queue) async {
    expect(_bars(tester, '本集下载进度').single, 3 / 8);
    expect(findDotted('3/8 片', containing: true), findsOneWidget);
  });

  _downloadTest('队列菜单透传批量操作，清除失败和完成记录均先确认', [
    _task(1, AnimeDownloadState.queued),
    _task(2, AnimeDownloadState.paused),
    _task(3, AnimeDownloadState.failed),
    _task(4, AnimeDownloadState.completed),
  ], (tester, queue) async {
    for (final label in ['全部暂停', '全部继续', '恢复离线记录', '清除失败任务', '清除已完成记录']) {
      await _press(tester, find.byTooltip('队列操作'));
      await _press(tester, find.text(label));
      if (label.startsWith('清除')) await _press(tester, find.text('清除'));
    }
    expect(queue.actions, ['pause', 'resume', 'restore', 'clear-failed', 'clear-completed']);
  });

  _downloadTest('无队列记录时仍可检查无法解析身份的损坏目录，取消不清理', [], (tester, queue) async {
    for (final option in ['取消', '清理']) {
      await _press(tester, find.byTooltip('队列操作'));
      await _press(tester, find.text('检查损坏文件'));
      expect(find.textContaining('2 KiB'), findsOneWidget);
      expect(queue.actions, isEmpty);
      await _press(tester, find.text(option));
    }
    expect(queue.actions, ['clean/bad']);
  });

  testWidgets('离线对账期间不误报空队列，失败后重试才展示任务和真实用量', (tester) async {
    final queue = _Queue([_task(1, AnimeDownloadState.paused)])..reconcile = Completer<void>();
    try {
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: AnimeDownloadsPage(service: queue.service)));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('还没有离线任务'), findsNothing);
      expect(find.text('合成第1集'), findsNothing);
      expect(_bars(tester, '离线空间用量'), isEmpty);
      queue.reconcile!.completeError(StateError('模拟对账失败'));
      await tester.pumpAndSettle();
      expect(find.text('读取下载任务失败'), findsOneWidget);
      await _press(tester, find.text('重试'));
      expect(find.text('合成第1集'), findsOneWidget);
      expect(_bars(tester, '离线空间用量'), isNotEmpty);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await queue.service.close();
    }
  });

  _downloadTest('弹幕失败时保留播放和单独重试入口，不重复请求成功的字幕', [
    _task(1, AnimeDownloadState.completed, sidecarStatus: const {
      AnimeSidecarKind.danmaku: AnimeSidecarStatus.failed,
      AnimeSidecarKind.subtitle: AnimeSidecarStatus.completed,
    }),
  ], (tester, queue) async {
    expect(find.byTooltip('离线播放'), findsOneWidget);
    expect(findDotted('弹幕失败', containing: true), findsOneWidget);
    await _press(tester, find.byTooltip('分集操作'));
    expect(find.text('重试字幕'), findsNothing);
    await _press(tester, find.text('重试弹幕'));
    expect(queue.actions, ['retry/task1/danmaku']);
  });

  _downloadTest('导出选项跨帧返回时保留分集菜单锚点，选择后只导出指定文件', [
    _task(1, AnimeDownloadState.completed),
  ], (tester, queue) async {
    await _press(tester, find.byTooltip('分集操作'));
    await tester.tap(find.text('导出到本地文件'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(queue.actions, isEmpty);
    queue.choices.complete([AnimeExportKind.mp4, AnimeExportKind.danmakuXml]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('视频 MP4'), findsOneWidget);
    await _press(tester, find.text('弹幕 XML'));
    expect(queue.actions, ['export/task1/danmakuXml']);
    expect(find.text('已导出到本地文件'), findsOneWidget);
  });

  testWidgets('真实队列和离线存储经页面重试、校验播放、确认删除并归还配额', (tester) async {
    final root = Directory.systemTemp.createTempSync('anime-ui-offline-');
    addTearDown(() => root.delete(recursive: true));
    final store = AnimeOfflineStore(root);
    const media = '\x00\x00\x00\x14ftypisom12345678';
    var requests = 0;
    final queue = AnimeDownloadQueue(
      store: store,
      onBeforeRequest: () => true,
      client: MockClient((request) async {
        requests++;
        return requests == 1
            ? http.Response('', 503)
            : http.Response.bytes(media.codeUnits, 200, headers: {'content-type': 'video/mp4'});
      }),
    );
    final engine = _DownloadEngine(store, queue);
    final launches = <AnimePlayLaunchRequest>[];
    final service = AnimeService(workspace: engine, onOpenPlayer: (play) async => launches.add(play));
    try {
      await tester.resolve(queue.start());
      await animePump(tester, AnimeDownloadsPage(service: service));
      expect(find.text('还没有离线任务'), findsOneWidget);
      final request = AnimePlayLaunchRequest(
        subject: _sky,
        sourceId: 'test-source',
        road: const rule.AnimeRuleRoad('线路甲', [
          rule.AnimeRuleEpisode('合成分集', 'https://media.example.org/sample.mp4', 3, rule.AnimeEpisodeKind.regular),
        ]),
      );
      expect(await tester.resolve(engine.enqueueEpisode(request)), isTrue);
      await tester.resolve(queue.waitIdle());
      await tester.pumpAndSettle();
      expect(findDotted('来源响应异常', containing: true), findsOneWidget);
      expect(requests, 1);
      await tester.tap(find.byTooltip('重试下载'));
      await tester.resolve(queue.waitIdle());
      await tester.pumpAndSettle();
      expect(queue.tasks.single.status, AnimeDownloadStatus.completed);
      expect(requests, 2);
      expect(_bars(tester, '离线空间用量').single, greaterThan(0));
      await tester.tap(find.byTooltip('离线播放'));
      await tester.until(() => launches.isNotEmpty, '等待文件校验和离线播放回调');
      final launch = launches.single;
      expect(launch.episodeId, request.episodeId);
      final file = File(launch.offlinePath!);
      expect(file.readAsBytesSync(), media.codeUnits);
      await tester.pumpAndSettle();
      await _press(tester, find.byTooltip('分集操作'));
      await _press(tester, find.text('删除本集'));
      await tester.tap(find.text('删除'));
      await tester.until(() => queue.tasks.isEmpty, '等待删除离线文件');
      await tester.pumpAndSettle();
      expect(find.text('还没有离线任务'), findsOneWidget);
      expect(file.existsSync(), isFalse);
      expect(store.usedBytes, 0);
      expect(requests, 2);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.resolve(service.close());
    }
  });

  _downloadTest('离线按番分组，360dp 大字号下进度更新不改变分集顺序', [
    _task(1, AnimeDownloadState.running),
    _task(2, AnimeDownloadState.completed, subject: _sea),
    _task(3, AnimeDownloadState.paused, received: 2),
  ], (tester, queue) async {
    expect(find.text(_sky.title), findsOneWidget);
    expect(find.text(_sea.title), findsOneWidget);
    final first = find.text('合成第1集');
    final third = find.text('合成第3集');
    expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(third).dy));
    expect(_bars(tester, '本集下载进度'), contains(.25));
    expect(tester.getTopLeft(third).dy, lessThan(tester.getTopLeft(find.text(_sea.title)).dy));
    queue.replace([...queue.downloadTasks.skip(1), _task(1, AnimeDownloadState.running, received: 3)]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(_bars(tester, '本集下载进度'), contains(.75));
    expect(findDotted('下载中 · 3 MiB · 75%'), findsOneWidget);
    expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(third).dy));
    await tester.ensureVisible(find.text(_sea.title));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
  });

  _downloadTest('流式下载未知总量时只展示实收字节，避免误报百分比', [_task(1, AnimeDownloadState.running, total: null)], (tester, queue) async {
    expect(_bars(tester, '本集下载进度').single, isNull);
    expect(findDotted('下载中 · 1 MiB'), findsOneWidget);
    queue.replace([_task(1, AnimeDownloadState.running, received: 2)]);
    await tester.pumpAndSettle();
    expect(_bars(tester, '本集下载进度').single, .5);
    expect(findDotted('下载中 · 2 MiB · 50%'), findsOneWidget);
  });

  _downloadTest('暂停请求结束后保留订阅失败提示，重试后能接到新分集', [_task(1, AnimeDownloadState.running)], (tester, queue) async {
    final gate = queue.pausing = Completer<void>();
    await tester.tap(find.byTooltip('暂停下载'));
    await tester.pump();
    expect(queue.actions, ['pause/task1']);
    queue._events.addError(StateError('合成订阅失败'), StackTrace.current);
    await tester.pumpAndSettle();
    expect(queue._events.hasListener, isFalse);
    queue.replace([_task(1, AnimeDownloadState.paused)]);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('读取下载任务失败'), findsOneWidget);
    await _press(tester, find.text('重试'));
    expect(find.text('合成第1集'), findsOneWidget);
    expect(find.byTooltip('继续下载'), findsOneWidget);
    queue.replace([_task(2, AnimeDownloadState.queued)]);
    await tester.pumpAndSettle();
    expect(find.text('合成第1集'), findsNothing);
    expect(find.text('合成第2集'), findsOneWidget);
  });

  _downloadTest('下载中暂停和继续只作用于同一任务，完成后切换到离线播放', [_task(1, AnimeDownloadState.running)], (tester, queue) async {
    await tester.tap(find.byTooltip('暂停下载'));
    await tester.pump();
    expect(queue.actions, ['pause/task1']);
    queue.replace([_task(1, AnimeDownloadState.paused)]);
    await tester.pumpAndSettle();
    expect(find.byTooltip('暂停下载'), findsNothing);
    await _press(tester, find.byTooltip('继续下载'));
    expect(queue.actions, ['pause/task1', 'resume/task1']);
    queue.replace([_task(1, AnimeDownloadState.completed)]);
    await tester.pumpAndSettle();
    expect(find.byTooltip('离线播放'), findsOneWidget);
  });

  _downloadTest('下载失败可原地重试，恢复后撤回重试入口', [_task(2, AnimeDownloadState.failed)], (tester, queue) async {
    expect(findDotted('网络异常', containing: true), findsOneWidget);
    await _press(tester, find.byTooltip('重试下载'));
    expect(queue.actions, ['retry/task2']);
    queue.replace([_task(2, AnimeDownloadState.running)]);
    await tester.pump();
    await tester.pump();
    expect(find.byTooltip('重试下载'), findsNothing);
    expect(find.byTooltip('暂停下载'), findsOneWidget);
  });

  _downloadTest('排队分集可设优先，列表保持原分集顺序', [_task(1, AnimeDownloadState.paused), _task(2, AnimeDownloadState.queued)], (tester, queue) async {
    await _press(tester, find.byTooltip('分集操作').last);
    await _press(tester, find.text('优先下载'));
    expect(queue.actions, ['first/task2']);
    expect(find.text('已优先下载本集'), findsOneWidget);
    expect(tester.getTopLeft(find.text('合成第1集')).dy, lessThan(tester.getTopLeft(find.text('合成第2集')).dy));
  });

  _downloadTest('菜单打开期间分集已开始下载，忽略过期的优先下载请求', [_task(1, AnimeDownloadState.queued)], (tester, queue) async {
    await _press(tester, find.byTooltip('分集操作'));
    queue.replace([_task(1, AnimeDownloadState.running)]);
    await tester.pumpAndSettle();
    await _press(tester, find.text('优先下载'));
    expect(queue.actions, isEmpty);
    expect(find.text('已优先下载本集'), findsNothing);
    expect(findDotted('下载中', containing: true), findsOneWidget);
  });

  _downloadTest('保留条目摘要的任务由用户点继续后定位原版本，不先弹出选源', [
    _task(1, AnimeDownloadState.paused, needsSource: true, sourceDigest: 'sha256:${'a' * 64}'),
  ], (tester, queue) async {
    await _press(tester, find.byTooltip('继续下载'));
    expect(queue.actions, ['recover/task1']);
    expect(find.byTooltip('关闭选源'), findsNothing);
  });

  _downloadTest('恢复后缺少直链的任务打开选源弹层，取消时不直接续传', [
    _task(1, AnimeDownloadState.paused, needsSource: true),
  ], (tester, queue) async {
    expect(find.byTooltip('继续下载'), findsNothing);
    await tester.tap(find.byTooltip('重新选源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byTooltip('关闭选源'), findsOneWidget);
    await _press(tester, find.byTooltip('关闭选源'));
    expect(queue.actions, isEmpty);
    expect(find.byTooltip('重新选源'), findsOneWidget);
  });

  _downloadTest('分集删除可取消，确认后保留同番的其他集', [_task(1, AnimeDownloadState.completed), _task(2, AnimeDownloadState.failed)], (tester, queue) async {
    for (final option in ['取消', '删除']) {
      await _press(tester, find.byTooltip('分集操作').first);
      await _press(tester, find.text('删除本集'));
      expect(queue.actions, isEmpty);
      await _press(tester, find.text(option));
    }
    expect(queue.actions, ['delete/task1']);
    expect(find.text('合成第1集'), findsNothing);
    expect(find.text('合成第2集'), findsOneWidget);
  });

  _downloadTest('整部删除经确认，仅移除选定番剧的离线分集', [
    _task(1, AnimeDownloadState.completed),
    _task(2, AnimeDownloadState.paused),
    _task(3, AnimeDownloadState.completed, subject: _sea),
  ], (tester, queue) async {
    await _press(tester, find.byTooltip('番剧操作').first);
    await _press(tester, find.text('删除整部'));
    expect(queue.actions, isEmpty);
    await _press(tester, find.text('删除'));
    expect(queue.actions, ['clear/sky']);
    expect(find.text(_sky.title), findsNothing);
    expect(find.text(_sea.title), findsOneWidget);
    expect(find.byTooltip('离线播放'), findsOneWidget);
  });

  _downloadTest('点击已完成分集校验文件并传递离线路径、分集与来源', [_task(4, AnimeDownloadState.completed)], (tester, queue) async {
    await _press(tester, find.text('合成第4集'));
    expect(queue.actions, ['verify/task4', 'progress/sky/ep4']);
    final launch = queue.launched.single;
    expect(launch.subject.subjectId, _sky.subjectId);
    expect(launch.offlinePath, '/sample/task4.mp4');
    expect(launch.episodeId, 'ep4');
    expect(launch.episode.episodeNumber, 4);
    expect(launch.episode.seasonId, 's2');
    expect(launch.episode.title, '合成第4集');
    expect(launch.sourceId, 'source4');
    expect(launch.roadKey, 'road4');
    expect(launch.resumeMs, 145000);
  });

  _downloadTest('无痕播放仍检查离线文件，跳过历史进度读取', [_task(4, AnimeDownloadState.completed)], (tester, queue) async {
    expect(await queue.service.setIncognito(true), isTrue);
    await _press(tester, find.byTooltip('离线播放'));
    expect(queue.actions, ['verify/task4']);
    expect(queue.launched.single.resumeMs, 0);
    expect(queue.launched.single.episode.episodeNumber, 4);
  });

  _downloadTest('离线文件核验期间显示进度，校验失败不打开播放器', [_task(1, AnimeDownloadState.completed)], (tester, queue) async {
    final gate = queue.verification = Completer<String?>();
    await tester.tap(find.byTooltip('离线播放'));
    await tester.pump();
    expect(find.byType(CampusProgressRing), findsOneWidget);
    await tester.tap(find.text('合成第1集'));
    await tester.pump();
    expect(queue.actions, ['verify/task1']);
    expect(queue.launched, isEmpty);
    gate.complete(null);
    await tester.pumpAndSettle();
    expect(queue.actions, ['verify/task1']);
    expect(queue.launched, isEmpty);
    expect(find.byType(CampusProgressRing), findsNothing);
    expect(find.text('离线文件不可用，请重新下载'), findsOneWidget);
  });

  _downloadTest('等待离线文件时离开下载页，撤回队列订阅并丢弃迟到的播放请求', [_task(4, AnimeDownloadState.completed)], (tester, queue) async {
    final gate = queue.verification = Completer<String?>();
    await tester.tap(find.byTooltip('离线播放'));
    await tester.pump();
    expect(queue.actions, ['verify/task4']);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(queue._events.hasListener, isFalse);
    gate.complete('/sample/task4.mp4');
    await tester.pumpAndSettle();
    expect(queue.launched, isEmpty);
    expect(tester.takeException(), isNull);
  });

  _downloadTest('下载页调整默认 8 GiB 配额，已用空间占比同步更新', [], (tester, queue) async {
    expect(find.text('还没有离线任务'), findsOneWidget);
    expect(find.text('8 GiB'), findsOneWidget);
    expect(_bars(tester, '离线空间用量').single, 1 / 8);
    await _press(tester, find.text('离线配额'));
    await _press(tester, find.text('16 GiB'));
    expect(queue.stored.offlineQuotaBytes, 16 << 30);
    expect(find.text('16 GiB'), findsOneWidget);
    expect(_bars(tester, '离线空间用量').single, 1 / 16);
    await _press(tester, find.text('离线配额'));
    await _press(tester, find.text('1 GiB'));
    expect(findDotted('已用 1 GiB · 配额已满'), findsOneWidget);
    expect(_bars(tester, '离线空间用量').single, 1);
  });
}
