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
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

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
    await queue.enqueue(
      AnimeDownloadRequest(
        id: AnimeOfflineId(
          subjectId: request.subject.subjectId,
          episodeId: request.episodeId,
          sourceId: request.sourceId,
          roadKey: request.roadKey,
        ),
        url: Uri.parse(request.road!.episodes[request.episodeIndex].url),
        kind: AnimeDownloadKind.mp4,
      ),
    );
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
  int get downloadUsedBytes => used;
  int used = 1 << 30;
  Completer<List<AnimeCorruptArtifact>>? scanning;
  final historyLookups = <Set<String>>[];
  @override
  Future<Map<String, AnimeWatchProgress?>> loadTrackingProgress(String subjectId, Set<String> episodeIds) async {
    historyLookups.add(episodeIds);
    return {
      for (final id in episodeIds)
        id: AnimeWatchProgress(
          subjectId: subjectId,
          episodeId: id,
          updatedAt: DateTime.utc(2026),
          sourceId: id == 'ep6'
              ? ''
              : id == 'ep3'
              ? 'different'
              : id.replaceFirst('ep', 'source'),
          roadKey: id == 'ep6' || id == 'ep7' ? '' : id.replaceFirst('ep', 'road'),
          completed: id != 'ep2',
          syncedAt: id == 'ep5' ? DateTime.utc(2026) : null,
        ),
    };
  }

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
  Future<List<AnimeCorruptArtifact>> listCorruptArtifacts() async =>
      await scanning?.future ?? [(taskKey: 'bad', bytes: 2048)];
  @override
  Future<int> cleanCorruptArtifacts({Set<String>? taskKeys}) async {
    actions.add('clean/${taskKeys!.join(',')}');
    return taskKeys.length;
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
  bool recoveryAvailable = true;
  @override
  Future<bool> recoverDownload(String taskKey, {required Future<void> cancel, AnimeSidecarKind? sidecar}) async {
    actions.add('recover/$taskKey');
    return recoveryAvailable;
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
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
        child: child!,
      ),
      home: AnimeDownloadsPage(service: queue.service),
    ),
  );
  await tester.pump();
  return queue;
}

class _SourceQueue extends _Queue implements AnimeSourcePort, AnimeExtensionsPort {
  _SourceQueue(super.downloadTasks);

  @override
  Future<List<AnimeExtensionItem>> installedSources() async => [];

  @override
  Future<List<AnimeSourceBinding>> listSourceBindings(String subjectId) async => [];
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
  testWidgets('审计重新下载只清理选中损坏文件，确认后带原分集进入选源', (tester) async {
    final queue = _SourceQueue([_task(1, AnimeDownloadState.completed), _task(2, AnimeDownloadState.completed)]);
    queue.scanning = Completer<List<AnimeCorruptArtifact>>()
      ..complete([(taskKey: 'task1', bytes: 1024), (taskKey: 'task2', bytes: 4096)]);
    try {
      await animePump(tester, AnimeDownloadsPage(service: queue.service));
      await _press(tester, find.byTooltip('队列操作'));
      await _press(tester, find.text('检查离线文件'));
      await _press(tester, find.text('重新下载').first);
      expect(queue.actions, isEmpty);
      await _press(tester, find.text('清理并选源'));
      expect(queue.actions, ['clean/task1']);
      final source = tester.widget<AnimeSourceSheet>(find.byType(AnimeSourceSheet));
      expect(source.subject.subjectId, _sky.subjectId);
      expect(source.target?.episodeId, 'ep1');
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await queue.service.close();
    }
  });

  _downloadTest('多选确认期间任务由排队变成已完成，跳过已改变的任务', [_task(2, AnimeDownloadState.queued)], (tester, queue) async {
    await tester.longPress(find.text('合成第2集'));
    await tester.pumpAndSettle();
    await _press(tester, find.text('删除'));
    expect(findDotted('合成源 · 线路甲', containing: true), findsWidgets);
    queue.replace([_task(2, AnimeDownloadState.completed)]);
    await _press(tester, find.text('删除').last);
    expect(queue.actions, isEmpty);
    expect(find.text('1 集已变化，已跳过'), findsOneWidget);
  });

  testWidgets('下载配额、分组与附件在窄屏和宽屏、深浅色与大字号下均可阅读', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final queue = _Queue([
      _task(12, AnimeDownloadState.running, total: null, segments: 200, completed: 84),
      _task(
        2,
        AnimeDownloadState.completed,
        sidecarStatus: const {AnimeSidecarKind.subtitle: AnimeSidecarStatus.failed},
      ),
    ])..used = 8 << 30;
    try {
      for (final width in [320.0, 360.0, 390.0, 411.0, 600.0, 720.0, 900.0]) {
        tester.view.physicalSize = Size(width, 980);
        for (final scale in [1.0, 1.3, if (width == 360) 2.0]) {
          for (final palette in [CampusPalette.values.first, CampusPalette.darkValues.first]) {
            await tester.pumpWidget(
              MaterialApp(
                theme: campusTheme(palette: palette),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale), highContrast: scale == 2, boldText: scale == 2),
                  child: child!,
                ),
                home: AnimeDownloadsPage(service: queue.service),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(
              scanTexts(tester).where((t) => t.kind.contains('clip') || t.kind == 'truncate'),
              isEmpty,
              reason: '$width × $scale',
            );
          }
        }
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await queue.service.close();
    }
  });

  _downloadTest(
    '按集序展开与收起，字节总量优先于分片，活跃数随队列刷新',
    [_task(12, AnimeDownloadState.paused), _task(3, AnimeDownloadState.running, segments: 200, completed: 84)],
    (tester, queue) async {
      expect(tester.getTopLeft(find.text('合成第3集')).dy, lessThan(tester.getTopLeft(find.text('合成第12集')).dy));
      expect(findDotted('正在下载 1 集'), findsOneWidget);
      expect(findDotted('84/200 片', containing: true), findsNothing);
      expect(_bars(tester, '本集下载进度').first, .25);
      await _press(tester, find.text(_sky.title));
      expect(find.text('合成第3集'), findsNothing);
      queue.replace([
        _task(12, AnimeDownloadState.running),
        _task(3, AnimeDownloadState.running, total: 0, segments: 200, completed: 84),
      ]);
      await tester.pumpAndSettle();
      expect(findDotted('正在下载 2 集'), findsOneWidget);
      expect(find.text('合成第3集'), findsNothing);
      await _press(tester, find.text(_sky.title));
      expect(_bars(tester, '本集下载进度').first, .42);
      expect(findDotted('84/200 片 · 42%', containing: true), findsOneWidget);
      queue.replace([_task(3, AnimeDownloadState.running, total: null, segments: 100, completed: 29)]);
      await tester.pumpAndSettle();
      expect(findDotted('29/100 片 · 29%', containing: true), findsOneWidget);
    },
  );

  _downloadTest(
    '批量操作只处理所选且状态允许的分集，关闭与系统返回均退出多选',
    [_task(1, AnimeDownloadState.running), _task(2, AnimeDownloadState.paused), _task(3, AnimeDownloadState.running)],
    (tester, queue) async {
      Future<void> select() async {
        await _press(tester, find.byTooltip('队列操作'));
        await _press(tester, find.text('选择'));
        await _press(tester, find.text('合成第1集'));
        await _press(tester, find.text('合成第2集'));
        expect(find.text('已选 2 集'), findsOneWidget);
        expect(find.byType(CampusBatchBar), findsOneWidget);
      }

      await select();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(CampusBatchBar), findsNothing);
      expect(find.text('离线下载'), findsOneWidget);
      await select();
      await _press(tester, find.byTooltip('关闭'));
      await select();
      await _press(tester, find.text('暂停'));
      expect(queue.actions, ['pause/task1']);
      await select();
      await _press(tester, find.text('继续'));
      expect(queue.actions.last, 'resume/task2');
      await select();
      await _press(tester, find.text('删除'));
      await _press(tester, find.text('取消'));
      expect(queue.actions.length, 2);
      await _press(tester, find.text('删除'));
      await _press(tester, find.text('删除').last);
      expect(queue.actions, ['pause/task1', 'resume/task2', 'delete/task1', 'delete/task2']);
      expect(find.text('合成第3集'), findsOneWidget);
      expect(find.byType(CampusBatchBar), findsNothing);
    },
  );

  _downloadTest(
    '删除已看完按番核对本机完播和版本，确认前列集数与字节，可取消',
    [
      _task(1, AnimeDownloadState.completed),
      _task(2, AnimeDownloadState.completed),
      _task(3, AnimeDownloadState.completed),
      _task(4, AnimeDownloadState.paused),
      _task(5, AnimeDownloadState.completed),
      _task(6, AnimeDownloadState.completed),
      _task(7, AnimeDownloadState.completed),
    ],
    (tester, queue) async {
      for (final action in ['取消', '删除']) {
        await _press(tester, find.byTooltip('队列操作'));
        await _press(tester, find.text('删除已看完'));
        expect(find.text('删除已看完的分集？'), findsOneWidget);
        expect(findDotted('合成第1集 · 4 MB', containing: true), findsOneWidget);
        expect(findDotted('合成第2集', containing: true), findsNothing);
        expect(findDotted('合成第3集', containing: true), findsNothing);
        expect(findDotted('合成第5集', containing: true), findsNothing);
        expect(findDotted('合成第6集', containing: true), findsNothing);
        expect(findDotted('合成第7集', containing: true), findsNothing);
        expect(queue.actions, isEmpty);
        await _press(tester, find.text(action));
      }
      expect(queue.actions, ['delete/task1']);
      expect(queue.historyLookups, [
        {'ep1', 'ep2', 'ep3', 'ep5', 'ep6', 'ep7'},
        {'ep1', 'ep2', 'ep3', 'ep5', 'ep6', 'ep7'},
      ]);
    },
  );

  _downloadTest(
    '检查离线文件区分损坏分集与残留，取消后不接收迟到结果',
    [_task(1, AnimeDownloadState.completed), _task(2, AnimeDownloadState.completed)],
    (tester, queue) async {
      final gate = queue.scanning = Completer<List<AnimeCorruptArtifact>>();
      final results = <int>[];
      Future<void> inspect() => AnimeDownloadAuditSheet.show(
        tester.element(find.byType(AnimeDownloadsPage)),
        queue.service,
        onScanned: results.add,
      );
      final dismissed = inspect();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _press(tester, find.text('取消'));
      await dismissed;
      gate.complete([(taskKey: 'task1', bytes: 4096), (taskKey: 'bad', bytes: 2048)]);
      await tester.pumpAndSettle();
      expect(results, isEmpty);
      expect(queue.actions, isEmpty);
      final scanned = inspect();
      await tester.pumpAndSettle();
      expect(results, [6144]);
      expect(findDotted('1 集不完整 · 1 份残留文件 · 可回收 6 KB'), findsOneWidget);
      await _press(tester, find.text('清理残留'));
      await _press(tester, find.text('清理'));
      await scanned;
      expect(results, [6144, 0]);
      expect(queue.actions, ['clean/task1,bad']);
    },
  );

  _downloadTest('用量达到九成显示调整上限，低于九成收起', [], (tester, queue) async {
    queue.used = ((8 << 30) * 9) ~/ 10;
    queue.replace([]);
    await tester.pumpAndSettle();
    expect(find.text('调整上限'), findsNothing);
    queue.used += 1;
    queue.replace([]);
    await tester.pumpAndSettle();
    expect(find.text('配额即将用完'), findsOneWidget);
    expect(find.text('调整上限'), findsOneWidget);
    expect(find.byType(CampusIllustratedEmpty), findsOneWidget);
    expect(find.byType(CampusModuleBar), findsOneWidget);
  });

  _downloadTest('满队列批量变更只在下一帧读取一次最新快照', [_task(1, AnimeDownloadState.queued)], (tester, queue) async {
    final before = queue.reads;
    for (var i = 1; i <= AnimeDownloadQueue.maxTasks; i++) {
      queue.replace([_task(i, AnimeDownloadState.paused)]);
    }
    await tester.pumpAndSettle();
    expect(queue.reads - before, 1);
    expect(find.text('合成第${AnimeDownloadQueue.maxTasks}集'), findsOneWidget);
  });

  _downloadTest(
    'HLS 按分片显示进度，不能按已收字节推测总量',
    [_task(1, AnimeDownloadState.running, total: null, segments: 8, completed: 3)],
    (tester, queue) async {
      expect(_bars(tester, '本集下载进度').single, 3 / 8);
      expect(findDotted('3/8 片', containing: true), findsOneWidget);
    },
  );

  _downloadTest(
    '队列菜单透传批量操作，清除失败和完成记录均先确认',
    [
      _task(1, AnimeDownloadState.queued),
      _task(2, AnimeDownloadState.paused),
      _task(3, AnimeDownloadState.failed),
      _task(4, AnimeDownloadState.completed),
    ],
    (tester, queue) async {
      await _press(tester, find.byTooltip('全部暂停'));
      queue.replace([_task(1, AnimeDownloadState.paused), ...queue.downloadTasks.skip(1)]);
      await tester.pumpAndSettle();
      await _press(tester, find.byTooltip('全部继续'));
      for (final label in ['恢复离线记录', '清除失败任务', '清理完成记录']) {
        await _press(tester, find.byTooltip('队列操作'));
        await _press(tester, find.text(label));
        if (label == '清除失败任务') await _press(tester, find.text('清除'));
        if (label == '清理完成记录') await _press(tester, find.text('清理'));
      }
      expect(queue.actions, ['pause', 'resume', 'restore', 'clear-failed', 'clear-completed']);
    },
  );

  _downloadTest('无队列记录时仍可检查无法解析身份的损坏目录，取消不清理', [], (tester, queue) async {
    await _press(tester, find.byTooltip('队列操作'));
    await _press(tester, find.text('检查离线文件'));
    for (final option in ['取消', '清理']) {
      expect(findDotted('2 KB', containing: true), findsOneWidget);
      await _press(tester, find.text('清理残留'));
      expect(queue.actions, isEmpty);
      await _press(tester, find.text(option));
    }
    expect(queue.actions, ['clean/bad']);
  });

  testWidgets('离线对账期间不误报空队列，失败后重试才展示任务和真实用量', (tester) async {
    final queue = _Queue([_task(1, AnimeDownloadState.paused)])..reconcile = Completer<void>();
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: AnimeDownloadsPage(service: queue.service),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('还没有离线番剧'), findsNothing);
      expect(find.text('合成第1集'), findsNothing);
      expect(_bars(tester, '离线空间用量'), isEmpty);
      queue.reconcile!.completeError(StateError('模拟对账失败'));
      await tester.pumpAndSettle();
      expect(find.text('读不到离线目录'), findsOneWidget);
      await _press(tester, find.text('重试'));
      expect(find.text('合成第1集'), findsOneWidget);
      expect(_bars(tester, '离线空间用量'), isNotEmpty);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await queue.service.close();
    }
  });

  _downloadTest(
    '弹幕失败时保留播放和单独重试入口，不重复请求成功的字幕',
    [
      _task(
        1,
        AnimeDownloadState.completed,
        sidecarStatus: const {
          AnimeSidecarKind.danmaku: AnimeSidecarStatus.failed,
          AnimeSidecarKind.subtitle: AnimeSidecarStatus.completed,
        },
      ),
    ],
    (tester, queue) async {
      expect(find.byTooltip('离线播放'), findsOneWidget);
      expect(find.text('弹幕失败'), findsOneWidget);
      await _press(tester, find.text('重试'));
      expect(queue.actions, ['retry/task1/danmaku']);
      queue.actions.clear();
      await _press(tester, find.byTooltip('分集操作'));
      expect(find.text('重试字幕'), findsNothing);
      await _press(tester, find.text('重试弹幕'));
      expect(queue.actions, ['retry/task1/danmaku']);
    },
  );

  _downloadTest('导出选项跨帧返回时保留分集菜单锚点，选择后只导出指定文件', [_task(1, AnimeDownloadState.completed)], (tester, queue) async {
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
      expect(find.text('还没有离线番剧'), findsOneWidget);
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
      expect(find.text('还没有离线番剧'), findsOneWidget);
      expect(file.existsSync(), isFalse);
      expect(store.usedBytes, 0);
      expect(requests, 2);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.resolve(service.close());
    }
  });

  _downloadTest(
    '离线按番分组，360dp 大字号下进度更新不改变分集顺序',
    [
      _task(1, AnimeDownloadState.running),
      _task(2, AnimeDownloadState.completed, subject: _sea),
      _task(3, AnimeDownloadState.paused, received: 2),
    ],
    (tester, queue) async {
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
      expect(findDotted('下载中 · 3 MB · 75%'), findsOneWidget);
      expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(third).dy));
      await tester.ensureVisible(find.text(_sea.title));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
    },
  );

  _downloadTest('流式下载未知总量时只展示实收字节，避免误报百分比', [_task(1, AnimeDownloadState.running, total: null)], (tester, queue) async {
    expect(_bars(tester, '本集下载进度').single, isNull);
    expect(findDotted('下载中 · 1 MB'), findsOneWidget);
    queue.replace([_task(1, AnimeDownloadState.running, received: 2)]);
    await tester.pumpAndSettle();
    expect(_bars(tester, '本集下载进度').single, .5);
    expect(findDotted('下载中 · 2 MB · 50%'), findsOneWidget);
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
    expect(find.text('读不到离线目录'), findsOneWidget);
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

  _downloadTest('排队分集可设优先，列表保持原分集顺序', [_task(1, AnimeDownloadState.paused), _task(2, AnimeDownloadState.queued)], (
    tester,
    queue,
  ) async {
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

  _downloadTest(
    '保留条目摘要的任务由用户点继续后定位原版本，不先弹出选源',
    [_task(1, AnimeDownloadState.paused, needsSource: true, sourceDigest: 'sha256:${'a' * 64}')],
    (tester, queue) async {
      await _press(tester, find.byTooltip('继续下载'));
      expect(queue.actions, ['recover/task1']);
      expect(find.byTooltip('关闭选源'), findsNothing);
    },
  );

  _downloadTest(
    '原条目不可用时直接打开选源，取消不会续传其它条目',
    [_task(1, AnimeDownloadState.paused, needsSource: true, sourceDigest: 'sha256:${'b' * 64}')],
    (tester, queue) async {
      queue.recoveryAvailable = false;
      await _press(tester, find.byTooltip('继续下载'));
      expect(find.byTooltip('关闭选源'), findsOneWidget);
      final close = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '关闭选源');
      expect(tester.getSize(close), const Size.square(kMinInteractiveDimension));
      expect(tester.widget<AnimeSourceSheet>(find.byType(AnimeSourceSheet)).target?.episodeId, 'ep1');
      await _press(tester, find.byTooltip('关闭选源'));
      expect(queue.actions, ['recover/task1']);
    },
  );

  _downloadTest('恢复后缺少直链的任务打开选源弹层，取消时不直接续传', [_task(1, AnimeDownloadState.paused, needsSource: true)], (
    tester,
    queue,
  ) async {
    expect(find.byTooltip('继续下载'), findsNothing);
    await tester.tap(find.byTooltip('重新选源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byTooltip('关闭选源'), findsOneWidget);
    expect(tester.widget<AnimeSourceSheet>(find.byType(AnimeSourceSheet)).target?.episodeId, 'ep1');
    await _press(tester, find.byTooltip('关闭选源'));
    expect(queue.actions, isEmpty);
    expect(find.byTooltip('重新选源'), findsOneWidget);
  });

  _downloadTest('分集删除可取消，确认后保留同番的其他集', [_task(1, AnimeDownloadState.completed), _task(2, AnimeDownloadState.failed)], (
    tester,
    queue,
  ) async {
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

  _downloadTest(
    '整部删除经确认，仅移除选定番剧的离线分集',
    [
      _task(1, AnimeDownloadState.completed),
      _task(2, AnimeDownloadState.paused),
      _task(3, AnimeDownloadState.completed, subject: _sea),
    ],
    (tester, queue) async {
      await _press(tester, find.byTooltip('番剧操作').first);
      await _press(tester, find.text('删除整部'));
      expect(queue.actions, isEmpty);
      await _press(tester, find.text('删除'));
      expect(queue.actions, ['clear/sky']);
      expect(find.text(_sky.title), findsNothing);
      expect(find.text(_sea.title), findsOneWidget);
      expect(find.byTooltip('离线播放'), findsOneWidget);
    },
  );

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
    expect(find.text('还没有离线番剧'), findsOneWidget);
    expect(find.text('去找番'), findsNothing);
    expect(find.text('1 GB / 8 GB'), findsOneWidget);
    expect(_bars(tester, '离线空间用量').single, 1 / 8);
    await _press(tester, find.byTooltip('队列操作'));
    await _press(tester, find.text('下载设置'));
    await _press(tester, find.text('离线配额'));
    await _press(tester, find.text('16 GiB'));
    await _press(tester, find.byTooltip('返回'));
    expect(queue.stored.offlineQuotaBytes, 16 << 30);
    expect(find.text('1 GB / 16 GB'), findsOneWidget);
    expect(_bars(tester, '离线空间用量').single, 1 / 16);
    await _press(tester, find.byTooltip('队列操作'));
    await _press(tester, find.text('下载设置'));
    await _press(tester, find.text('离线配额'));
    await _press(tester, find.text('1 GiB'));
    await _press(tester, find.byTooltip('返回'));
    expect(find.text('配额已满'), findsOneWidget);
    expect(find.text('调整上限'), findsOneWidget);
    expect(_bars(tester, '离线空间用量').single, 1);
  });
}
