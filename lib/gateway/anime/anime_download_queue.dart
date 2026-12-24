import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_subtitle_parser.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/gateway/anime/anime_dandan_client.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_media_playlist.dart';
import 'package:superxd/local/anime_offline_store.dart';

enum AnimeDownloadKind { hls, mp4 }

typedef AnimeDownloadMetadata = ({
  AnimeSubject? subject,
  AnimeEpisode? episode,
});

enum AnimeDownloadStatus {
  queued,
  running,
  paused,
  failed,
  completed,
  cancelled,
}

enum AnimeDownloadError {
  restricted,
  quota,
  network,
  timeout,
  http,
  invalidMedia,
  storage,
}

/// 地址、来源头和授权主机仅在本次前台会话中保留。恢复进程后须由调用方重新解析。
final class AnimeDownloadRequest {
  AnimeDownloadRequest({
    required this.id,
    required this.url,
    required this.kind,
    Set<String>? allowedHosts,
    Map<String, String> headers = const {},
    this.bandwidth,
    this.metadata,
    this.sourceName = '',
    this.roadName = '',
    this.allowTarget,
    this.authorized,
    this.danDanEpisodeId,
    this.chConvert = 0,
    this.danmaku,
    this.subtitle,
    this.invalidDanmaku = false,
    this.invalidSubtitle = false,
    this.subtitleFormat = 'srt',
  }) : headers = _safeHeaders(headers),
       allowedHosts = Set.unmodifiable(
         (allowedHosts ?? {url.host}).map((host) => host.toLowerCase()),
       ) {
    if ((bandwidth != null && bandwidth! <= 0) ||
        danDanEpisodeId != null && (danDanEpisodeId! <= 0 || danmaku != null) ||
        chConvert < 0 ||
        chConvert > 2 ||
        metadata?.subject != null &&
            metadata!.subject!.subjectId != id.subjectId ||
        metadata?.episode != null &&
            (metadata!.episode!.subjectId != id.subjectId ||
                metadata!.episode!.episodeId != id.episodeId) ||
        this.allowedHosts.length > 128 ||
        this.allowedHosts.any((host) => host.length > 253) ||
        !const {'srt', 'ass', 'vtt'}.contains(subtitleFormat)) {
      throw ArgumentError('下载参数无效');
    }
  }

  final AnimeOfflineId id;
  final Uri url;
  final AnimeDownloadKind kind;
  final Set<String> allowedHosts;
  final Map<String, String> headers;
  final int? bandwidth;
  final AnimeDownloadMetadata? metadata;
  final String sourceName, roadName;
  final bool Function(Uri)? allowTarget;
  final bool Function()? authorized;
  final int? danDanEpisodeId;
  final int chConvert;
  final Uri? danmaku;
  final Uri? subtitle;
  final bool invalidDanmaku, invalidSubtitle;
  final String subtitleFormat;

  Set<AnimeSidecarKind> get _sidecars => {
    if (danmaku != null || danDanEpisodeId != null || invalidDanmaku)
      AnimeSidecarKind.danmaku,
    if (subtitle != null || invalidSubtitle) AnimeSidecarKind.subtitle,
  };

  static Map<String, String> _safeHeaders(Map<String, String> headers) {
    final safe = <String, String>{};
    for (final entry in headers.entries) {
      final key = entry.key.toLowerCase();
      final value = entry.value;
      if (safe.containsKey(key) ||
          !const {'user-agent', 'referer'}.contains(key) ||
          value.isEmpty ||
          value.length > 4096 ||
          value.codeUnits.any((n) => n < 32 || n > 126) ||
          key == 'referer' && animePublicUri(value) == null) {
        throw ArgumentError('媒体请求头无效');
      }
      safe[key] = value;
    }
    return Map.unmodifiable(safe);
  }

  void _check(Uri target) {
    if (!animePublicHttps(target) ||
        !allowedHosts.contains(target.host) ||
        allowTarget?.call(target) == false) {
      throw AnimeDownloadError.restricted;
    }
  }
}

/// 只统计视频正文，含断点续传已核验的前缀和复用的本地分片。
final class AnimeDownloadTask {
  const AnimeDownloadTask._(
    this.id,
    this.taskKey,
    this.status,
    this.error,
    this.receivedBytes,
    this.totalBytes,
    this.completedSegments,
    this.totalSegments,
    this.metadata,
    this.needsSource,
    this.sourceName,
    this.roadName,
    this.sidecarStatus,
  );
  final AnimeOfflineId id;
  final String taskKey;
  final AnimeDownloadStatus status;
  final AnimeDownloadError? error;
  final int receivedBytes;
  final int? totalBytes;
  final int completedSegments;
  final int? totalSegments;
  final AnimeDownloadMetadata? metadata;
  final bool needsSource;
  final String sourceName, roadName;
  final Map<AnimeSidecarKind, AnimeSidecarStatus> sidecarStatus;
}

final class _Job {
  _Job(this.id, this.status, [this.request]);
  final AnimeOfflineId id;
  // 大队列的进度每次刷新都要读取所有任务，稳定键只在首次使用时求一次摘要。
  late final String taskKey = id.taskKey;
  AnimeDownloadStatus status;
  AnimeDownloadRequest? request;
  AnimeDownloadMetadata? metadata;
  String sourceName = '', roadName = '';
  final sidecarStatus = <AnimeSidecarKind, AnimeSidecarStatus>{};
  bool get hasFailedSidecars => sidecarStatus.containsValue(AnimeSidecarStatus.failed);
  AnimeDownloadError? error;
  int received = 0;
  int? totalBytes;
  int completedSegments = 0;
  int? totalSegments;
  AnimeDownloadTask get snapshot => AnimeDownloadTask._(
    id,
    taskKey,
    status,
    error,
    received,
    totalBytes,
    completedSegments,
    totalSegments,
    metadata,
    (status == AnimeDownloadStatus.paused ||
            status == AnimeDownloadStatus.failed ||
            hasFailedSidecars) &&
        (request == null || request!.authorized?.call() == false),
    sourceName,
    roadName,
    sidecarStatus.isEmpty ? const {} : Map.unmodifiable(sidecarStatus),
  );
}

/// [人工决策-2026-12-23 19:05:06] 动漫独立队列。每个工作区持有一份，重启不自动联网。
/// 入队回执等待暂存登记完成。用户指令串行，网络和不同集的落盘不占用指令队列。
final class AnimeDownloadQueue {
  AnimeDownloadQueue({
    required this._store,
    required this.onBeforeRequest,
    this.onBeforeDanmakuRequest,
    this.danDan,
    this.loadMetadata,
    http.Client? client,
    int episodeConcurrency = 2,
    int segmentConcurrency = 3,
  }) : _episodeConcurrency = RangeError.checkValueInInterval(
         episodeConcurrency,
         1,
         5,
       ),
       _segmentConcurrency = RangeError.checkValueInInterval(
         segmentConcurrency,
         1,
         8,
       ),
       _http = client == null
           ? CampusHttp.publicOnly('animeDownload')
           : CampusHttp('animeDownload', client: client) {
    _store.onInvalidSidecar = (key, kind) {
      final job = _jobs[key];
      if (_closing != null || job == null || job.status != AnimeDownloadStatus.completed ||
          job.sidecarStatus[kind] != AnimeSidecarStatus.completed) {
        return;
      }
      job.sidecarStatus[kind] = AnimeSidecarStatus.failed;
      _changes.add(job.snapshot);
    };
  }

  static const maxTasks = 512;
  final AnimeOfflineStore _store;
  final AnimeBeforeRequest onBeforeRequest;
  final AnimeBeforeRequest? onBeforeDanmakuRequest;
  final AnimeDanDanClient? danDan;
  final Future<Map<(String, String), AnimeDownloadMetadata>> Function(
    Set<(String, String)>,
  )?
  loadMetadata;
  int _episodeConcurrency;
  int _segmentConcurrency;
  int get episodeConcurrency => _episodeConcurrency;
  int get segmentConcurrency => _segmentConcurrency;

  // 不打断在途下载。提高上限时立即调度排队中的任务，降档时等现有任务自然结束。
  void updateConcurrency(int episodes, int segments) {
    RangeError.checkValueInInterval(episodes, 1, 5);
    RangeError.checkValueInInterval(segments, 1, 8);
    final previous = _episodeConcurrency;
    _episodeConcurrency = episodes;
    _segmentConcurrency = segments;
    if (episodes > previous) _pump();
  }

  final CampusHttp _http;
  final _jobs = <String, _Job>{};
  final _active = <String, _Transfer>{};
  final _changes = StreamController<AnimeDownloadTask>.broadcast();
  final _pending = <String>[];
  bool _restoreAfterRemoval = true;
  Future<void>? _reconcileReady;
  bool _reconcileFailed = false;
  Future<void>? _closing;
  Future<void> _commands = Future.value();

  List<AnimeDownloadTask> get tasks =>
      List.unmodifiable(_jobs.values.map((j) => j.snapshot));
  AnimeDownloadTask? task(String key) => _jobs[key]?.snapshot;
  Stream<AnimeDownloadTask> get changes => _changes.stream;

  /// 同一工作区只核算一次。失败后阻断写入，下载页明确重试时才重新扫描。
  Future<void> start({bool retry = false}) {
    if (_closing != null) return Future.error(StateError('下载队列已关闭'));
    if (retry && _reconcileFailed) _reconcileReady = null;
    return _reconcileReady ??= _initialize();
  }

  Future<void> _initialize() async {
    _reconcileFailed = false;
    try {
      for (final id in await _store.initialize()) {
        _jobs[id.taskKey] = _Job(id, AnimeDownloadStatus.paused);
      }
      await _restoreCompleted(notify: false);
    } catch (_) {
      _jobs.clear();
      _reconcileFailed = true;
      rethrow;
    }
  }

  // 旧版满队列只移除了成品的内存记录。删除腾出位置后，补入磁盘上尚未展示的旧成品。
  Future<void> _restoreCompleted({required bool notify}) async {
    final sidecars = <String, Map<AnimeSidecarKind, AnimeSidecarStatus>>{};
    final published = await _store.publishedIds(
      limit: maxTasks - _jobs.length,
      exclude: _jobs.keys.toSet(),
      onSidecars: (key, status) => sidecars[key] = status,
    );
    for (final id in published) {
      _jobs[id.taskKey] = _Job(id, AnimeDownloadStatus.completed)
        ..sidecarStatus.addAll(sidecars[id.taskKey]!);
    }
    final jobs = notify
        ? [for (final id in published) _jobs[id.taskKey]!]
        : _jobs.values;
    await _loadLabels(jobs);
    if (notify) {
      for (final job in jobs) {
        _changes.add(job.snapshot);
      }
    }
  }

  /// 续播只补读本番已隐藏成品的标签，不把它们塞回下载队列。
  Future<List<AnimeDownloadTask>> completedForPlayback(String subjectId) async {
    await start();
    final jobs = <_Job>[], hidden = <_Job>[];
    for (final id in _store.publishedFor(subjectId)) {
      final job = _jobs[id.taskKey];
      if (job == null) {
        hidden.add(_Job(id, AnimeDownloadStatus.completed));
      } else if (job.status == AnimeDownloadStatus.completed) {
        jobs.add(job);
      }
    }
    await _loadLabels(hidden);
    return [for (final job in jobs.followedBy(hidden)) job.snapshot];
  }

  Future<void> _loadLabels(Iterable<_Job> jobs) async {
    if (jobs.isEmpty) return;
    try {
      final rows = await loadMetadata?.call({
        for (final job in jobs) (job.id.subjectId, job.id.episodeId),
      });
      for (final job in jobs) {
        job.metadata = rows?[(job.id.subjectId, job.id.episodeId)];
      }
    } catch (error, stack) {
      // 标签读取失败仍允许用户按任务标识播放与删除离线文件。
      campusLog(
        '[AnimeDownload] action=metadata errorType=${error.runtimeType}\n$stack',
      );
    }
  }

  Future<void> _command(Future<void> Function() action) {
    if (_closing != null) return Future.error(StateError('下载队列已关闭'));
    final result = _commands.then((_) async {
      await (_reconcileReady ??= _initialize());
      await action();
    });
    // 当前指令的失败交调用方处理，后续指令仍可运行。
    _commands = result.catchError((Object _) {});
    return result;
  }

  /// 核验大文件时允许操作其他任务，提交时复核认领前的任务代次与目标空位。
  Future<void> claimLegacy(AnimeOfflineId previous, AnimeOfflineId id) async {
    final oldKey = previous.taskKey;
    final job = _jobs[oldKey];
    if (job == null || !identical(job.id, previous) || oldKey != id.legacy.taskKey || _jobs.containsKey(id.taskKey)) {
      throw StateError('离线任务已变化');
    }
    final status = job.status;
    final published = status == AnimeDownloadStatus.completed;
    if (published && await _store.readable(oldKey) == null) throw const FormatException('旧成品不可用');
    await _command(() async {
      if (_jobs[oldKey] != job || job.status != status || _jobs.containsKey(id.taskKey) ||
          _active.containsKey(oldKey) || _pending.contains(oldKey)) {
        throw StateError('离线任务已变化');
      }
      await _store.claimLegacy(id, published: published);
      final replacement = _Job(id, job.status)
        ..metadata = job.metadata
        ..sourceName = job.sourceName
        ..roadName = job.roadName
        ..error = job.error
        ..sidecarStatus.addAll(job.sidecarStatus)
        ..received = job.received
        ..totalBytes = job.totalBytes
        ..completedSegments = job.completedSegments
        ..totalSegments = job.totalSegments;
      _jobs.remove(oldKey);
      _jobs[replacement.taskKey] = replacement;
      job.status = AnimeDownloadStatus.cancelled;
      _changes.add(job.snapshot);
      _changes.add(replacement.snapshot);
    });
  }

  Future<void> enqueue(AnimeDownloadRequest request) => _command(() async {
    final key = request.id.taskKey;
    final old = _jobs[key];
    if (old != null && old.status != AnimeDownloadStatus.completed) return;
    if (_jobs.length >= maxTasks && old == null) {
      throw StateError('动漫下载队列已满');
    }
    final restored = old ?? _Job(request.id, AnimeDownloadStatus.completed);
    if (await _store.readable(key, onSidecars: old == null ? restored.sidecarStatus.addAll : null) != null) {
      restored.metadata = request.metadata ?? old?.metadata;
      if (restored.hasFailedSidecars && !_active.containsKey(key) && !_pending.contains(key)) {
        restored.request = request;
      }
      _jobs[key] = restored;
      _changes.add(restored.snapshot);
      return;
    }
    final job = _Job(request.id, AnimeDownloadStatus.queued, request);
    await _queue(job);
  });

  Future<void> _queue(_Job job) async {
    job.metadata = job.request?.metadata ?? job.metadata;
    if (job.request case final request?) {
      job.sourceName = request.sourceName;
      job.roadName = request.roadName;
    }
    final key = job.taskKey;
    try {
      await _store.stage(job.id);
      job.status = AnimeDownloadStatus.queued;
      job.error = null;
      _pending.add(key);
    } on AnimeOfflineQuotaExceeded {
      job.status = AnimeDownloadStatus.failed;
      job.error = AnimeDownloadError.quota;
    }
    _jobs[key] = job;
    _changes.add(job.snapshot);
    _pump();
  }

  void _pump() {
    while (_closing == null &&
        _active.length < episodeConcurrency &&
        _pending.isNotEmpty) {
      final key = _pending.removeAt(0);
      final job = _jobs[key]!;
      if (job.status != AnimeDownloadStatus.completed) {
        job.status = AnimeDownloadStatus.running;
        job.received = 0;
        job.totalBytes = null;
        job.completedSegments = 0;
        job.totalSegments = null;
      }
      _changes.add(job.snapshot);
      final transfer = _Transfer(this, job);
      _active[key] = transfer;
      unawaited(_run(key, job, transfer));
    }
  }

  Future<void> _run(String key, _Job job, _Transfer transfer) async {
    try {
      if (job.status != AnimeDownloadStatus.completed) {
        await transfer.download();
        transfer.check();
        // 先发布主媒体。附件没有下载完、重试失败或撤权，都不回滚主视频。
        final requested = transfer.request._sidecars;
        await _store.commit(key, beforePublish: transfer.check, sidecars: requested);
        job.status = AnimeDownloadStatus.completed;
        for (final kind in requested) {
          job.sidecarStatus[kind] = AnimeSidecarStatus.pending;
        }
        if (requested.isNotEmpty) _changes.add(job.snapshot);
      }
      await transfer.downloadSidecars();
      if (!job.hasFailedSidecars) job.request = null;
    } catch (error, stack) {
      if (job.status == AnimeDownloadStatus.completed) {
        _interruptSidecars(job);
        campusLog('[AnimeDownload] action=sidecars errorType=${error.runtimeType}\n$stack');
      } else if (transfer.paused) {
        job.status = AnimeDownloadStatus.paused;
      } else {
        job.status = AnimeDownloadStatus.failed;
        job.error = _classify(error);
        campusLog(
          '[AnimeDownload] action=download code=${job.error!.name} errorType=${error.runtimeType}\n$stack',
        );
      }
    } finally {
      _active.remove(key);
      _changes.add(job.snapshot);
      transfer.done.complete();
      _pump();
    }
  }

  static AnimeDownloadError _classify(Object error) => switch (error) {
    AnimeDownloadError() => error,
    AnimeOfflineQuotaExceeded() => AnimeDownloadError.quota,
    AnimeGatewayException(code: AnimeGatewayError.timeout) ||
    TimeoutException() => AnimeDownloadError.timeout,
    CampusHttpPrivateAddress() ||
    AnimeGatewayException() => AnimeDownloadError.restricted,
    http.ClientException() ||
    SocketException() ||
    HttpException() ||
    TlsException() => AnimeDownloadError.network,
    CampusHttpTooLarge() ||
    FormatException() => AnimeDownloadError.invalidMedia,
    _ => AnimeDownloadError.storage,
  };

  Future<void> pause(String key) => _command(() => _pause(key));

  void _interruptSidecars(_Job job) {
    job.sidecarStatus.updateAll((_, status) =>
      status == AnimeSidecarStatus.pending ? AnimeSidecarStatus.failed : status);
  }

  Future<void> pauseAll() => _command(_pauseAll);

  /// 仅中止正在获取的弹幕，不暂停同集的视频和字幕。
  void cancelDanmaku() {
    for (final transfer in _active.values) {
      transfer.cancelDanmaku();
    }
  }

  /// 队列只继续仍有授权的任务。需要重新搜源的由绑定层在用户发起时另行处理。
  Future<void> resumeAll({bool Function()? current}) => _command(() async {
    final paused = _jobs.values.where((job) => job.status == AnimeDownloadStatus.paused).toList();
    for (final job in paused) {
      if (_closing != null || current?.call() == false) break;
      if (job.request == null || job.request!.authorized?.call() == false) continue;
      await _queue(job);
    }
  });

  /// 清队列仅移除显示记录，仍保留视频、附件和配额。重开或手动刷新可恢复成品。
  Future<void> clearCompleted() => _command(() async {
    final keys = [
      for (final job in _jobs.values)
        if (job.status == AnimeDownloadStatus.completed &&
            !_active.containsKey(job.taskKey) &&
            job.sidecarStatus.values.every((status) => status == AnimeSidecarStatus.completed))
          job.taskKey,
    ];
    if (keys.isEmpty) return;
    _restoreAfterRemoval = false;
    await _removeJobs(keys);
  });

  Future<void> restoreCompleted() => _command(() async {
    _restoreAfterRemoval = true;
    await _restoreCompleted(notify: true);
  });

  Future<void> clearFailed() => _command(() async {
    final keys = [
      for (final job in _jobs.values)
        if (job.status == AnimeDownloadStatus.failed) job.taskKey,
    ];
    final removed = <String>[];
    try {
      for (final key in keys) {
        await _store.discard(key);
        removed.add(key);
      }
    } finally {
      await _removeJobs(removed);
    }
  });

  Future<List<AnimeCorruptArtifact>> listCorruptArtifacts() async {
    await start();
    // 全盘核验可能很久。不要占住暂停、删除等队列指令。
    return _store.listCorruptArtifacts(skip: _active.containsKey);
  }

  Future<int> cleanCorruptArtifacts({Set<String>? taskKeys}) async {
    final keys = taskKeys?.toSet() ?? {
      for (final item in await listCorruptArtifacts()) item.taskKey,
    };
    var removed = 0;
    for (final key in keys) {
      await _command(() async {
        if (_active.containsKey(key) || _pending.contains(key)) return;
        if (!await _store.cleanCorruptArtifact(key)) return;
        removed++;
        await _removeJobs([key]);
      });
    }
    return removed;
  }

  Future<void> _pauseAll() async {
    await Future.wait([..._pending, ..._active.keys].map(_pause));
  }

  Future<void> _pause(String key) async {
    final job = _jobs[key];
    if (job == null) return;
    if (_pending.remove(key)) {
      if (job.status == AnimeDownloadStatus.completed) {
        _interruptSidecars(job);
      } else {
        job.status = AnimeDownloadStatus.paused;
      }
      _changes.add(job.snapshot);
    }
    final running = _active[key];
    if (running != null) {
      running.pause();
      await running.done.future;
    }
  }

  Future<void> cancel(String key) => _command(() async {
    await _pause(key);
    final job = _jobs[key];
    if (job == null || job.status == AnimeDownloadStatus.completed) return;
    await _store.discard(key);
    await _removeJobs([key]);
  });

  /// 删除入口先让在途下载收尾，再连同暂停记录一起清理，允许用户立即重新入队。
  Future<void> deleteEpisode(String key) => _command(() async {
    await _pause(key);
    await _store.deleteEpisode(key);
    await _removeJobs([key]);
  });

  Future<void> deleteSubject(String subjectId) => _command(() async {
    final keys = [
      for (final job in _jobs.values)
        if (job.id.subjectId == subjectId) job.taskKey,
    ];
    await Future.wait(keys.map(_pause));
    await _store.deleteSubject(subjectId);
    await _removeJobs(keys);
  });

  Future<void> _removeJobs(List<String> keys) async {
    final full = _jobs.length >= maxTasks;
    for (final key in keys) {
      final job = _jobs.remove(key);
      if (job == null) continue;
      job.status = AnimeDownloadStatus.cancelled;
      job.error = null;
      _changes.add(job.snapshot);
    }
    if (_restoreAfterRemoval && full && _jobs.length < maxTasks) {
      await _restoreCompleted(notify: true);
    }
  }

  Future<void> resume(String key, {AnimeDownloadRequest? request, AnimeOfflineId? expectedId}) =>
      _reschedule(key, AnimeDownloadStatus.paused, request, expectedId);

  Future<void> retry(String key, {AnimeDownloadRequest? request, AnimeOfflineId? expectedId}) =>
      _reschedule(key, AnimeDownloadStatus.failed, request, expectedId);

  /// 只调度失败的附件，沿用集并发和取消机制。重启后必须重新解析同一任务的授权。
  Future<void> retrySidecars(
    String key, {
    AnimeSidecarKind? kind,
    AnimeDownloadRequest? request,
    AnimeOfflineId? expectedId,
  }) => _command(() async {
    final job = _jobs[key];
    if (expectedId != null && !identical(job?.id, expectedId)) {
      throw StateError('离线任务已变化');
    }
    if (job == null || job.status != AnimeDownloadStatus.completed ||
        !job.hasFailedSidecars || _active.containsKey(key) || _pending.contains(key)) {
      return;
    }
    final source = request ?? job.request;
    if (source == null || source.id.taskKey != key || source.authorized?.call() == false) {
      throw ArgumentError('附件重试需要重新选择原线路和分集');
    }
    final retry = source._sidecars.where((item) =>
      (kind == null || kind == item) && job.sidecarStatus[item] == AnimeSidecarStatus.failed).toList();
    if (retry.isEmpty) {
      if (kind == null || job.sidecarStatus[kind] == AnimeSidecarStatus.failed) {
        throw StateError('当前来源未提供所选附件');
      }
      return;
    }
    job.request = source;
    for (final item in retry) {
      job.sidecarStatus[item] = AnimeSidecarStatus.pending;
    }
    _pending.add(key);
    _changes.add(job.snapshot);
    _pump();
  });

  Future<void> _reschedule(
    String key,
    AnimeDownloadStatus from,
    AnimeDownloadRequest? request,
    AnimeOfflineId? expectedId,
  ) => _command(() async {
    final job = _jobs[key];
    if (expectedId != null && !identical(job?.id, expectedId)) throw StateError('离线任务已变化');
    if (job == null || job.status != from) return;
    if ((request ?? job.request)?.id.taskKey != key) {
      throw ArgumentError('继续下载需要同一集和线路的有效地址');
    }
    job.request = request ?? job.request;
    await _queue(job);
  });

  Future<void> prioritize(String key) => _command(() async {
    if (_pending.remove(key)) _pending.insert(0, key);
  });

  Future<void> waitIdle() async {
    await _commands;
    await _reconcileReady;
    while (_active.isNotEmpty) {
      await Future.wait(_active.values.map((t) => t.done.future));
    }
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    try {
      await _commands;
      // 对账失败已在启动边界记录并交给下载操作。关闭只等它完成，仍须能清除损坏目录。
      await _reconcileReady?.catchError((Object _) {});
      await _pauseAll();
    } finally {
      _http.close();
      _store.onInvalidSidecar = null;
      for (final job in _jobs.values) {
        job.request = null;
      }
      // 文件和传输已收尾。暂停中的界面订阅要等恢复后才能消费 done，不能占住工作区清理。
      unawaited(_changes.close());
    }
  }
}

const _invalid = AnimeDownloadError.invalidMedia;
const _manifestLimit = 2 << 20;
const _videoLimit = 32 << 30;
const _idleTimeout = Duration(seconds: 20);
final _contentRange = RegExp(r'^bytes (\d{1,18})-(\d{1,18})/(\d{1,18})$');
String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

/// 每个 HTTP 调用有独立的取消信号。结束后立即移除，避免长清单累计数千个监听。
final class _Transfer {
  _Transfer(this.queue, this.job) : request = job.request!, key = job.taskKey;
  final AnimeDownloadQueue queue;
  final _Job job;
  final AnimeDownloadRequest request;
  final String key;
  final done = Completer<void>();
  final _pending = <Completer<void>>{};
  final _progress = Stopwatch()..start();
  bool paused = false;
  bool _stopped = false;
  bool _downloadingDanmaku = false;
  bool _danmakuRevoked = false;

  AnimeOfflineStore get store => queue._store;

  void pause() {
    paused = true;
    _stop();
  }

  void _stop() {
    _stopped = true;
    _cancelCalls();
  }

  void cancelDanmaku() {
    if (!_downloadingDanmaku) return;
    _danmakuRevoked = true;
    _cancelCalls();
  }

  void _cancelCalls() {
    for (final call in _pending) {
      call.complete();
    }
    _pending.clear();
  }

  void check() {
    if (_stopped) throw AnimeDownloadError.network;
    if ((_downloadingDanmaku && _danmakuRevoked) || request.authorized?.call() == false) {
      throw AnimeDownloadError.restricted;
    }
  }

  Future<Uri> _get(
    Uri url, {
    required int limit,
    required FutureOr<void> Function(List<int>) onChunk,
    FutureOr<void> Function(CampusHttpStreamHead, Uri)? onHeaders,
    Map<String, String> Function(Uri)? headers,
    bool streaming = false,
    bool danmaku = false,
  }) async {
    final visited = <Uri>{};
    var forwardHeaders = url.origin == request.url.origin;
    for (var hop = 0; hop <= 5; hop++) {
      check();
      request._check(url);
      if (!visited.add(url)) throw _invalid;
      final call = Completer<void>();
      _pending.add(call);
      try {
        await checkAnimeAccess(
          queue.onBeforeRequest,
          call.future,
          _idleTimeout,
        );
        final guard = queue.onBeforeDanmakuRequest;
        if (danmaku && guard != null) {
          await checkAnimeAccess(guard, call.future, _idleTimeout);
        }
        check();
        request._check(url);
        final result = await queue._http.sendStream(
          'GET',
          url,
          headers: {
            if (forwardHeaders) ...request.headers,
            'accept-encoding': 'identity',
            ...?headers?.call(url),
          },
          timeout: streaming ? const Duration(hours: 3) : _idleTimeout,
          idleTimeout: _idleTimeout,
          limit: limit,
          cancel: call.future,
          followRedirects: false,
          logUri: Uri(path: '/anime/download'),
          onHeaders: (head) async {
            check();
            if (head.statusCode != 200 &&
                !(head.statusCode == 206 && headers != null)) {
              return CampusHttpStreamDecision.reject;
            }
            final encoding = animeHeader(head.headers, 'content-encoding');
            if (encoding != null && encoding.toLowerCase() != 'identity') {
              throw _invalid;
            }
            if (head.statusCode == 200 &&
                animeHeader(head.headers, 'content-range') != null) {
              throw _invalid;
            }
            if ((head.contentLength ?? 0) > limit) throw _invalid;
            await onHeaders?.call(head, url);
            return CampusHttpStreamDecision.accept;
          },
          onChunk: (chunk) async {
            check();
            await onChunk(chunk);
          },
        );
        check();
        final head = result.head;
        if (const {301, 302, 303, 307, 308}.contains(head.statusCode)) {
          final location = animeHeader(head.headers, 'location');
          if (location == null ||
              location.trim().isEmpty ||
              location.length > 8192) {
            throw _invalid;
          }
          final next = url.resolve(location).removeFragment();
          request._check(next);
          forwardHeaders &= next.origin == url.origin;
          url = next;
          continue;
        }
        if (result.decision == CampusHttpStreamDecision.reject) {
          if (head.statusCode == 206) throw _invalid;
          throw AnimeDownloadError.http;
        }
        if (result.receivedBytes == 0 ||
            (head.contentLength != null &&
                result.receivedBytes != head.contentLength)) {
          throw _invalid;
        }
        return url;
      } finally {
        _pending.remove(call);
      }
    }
    throw _invalid;
  }

  Future<(Uri, Uint8List)> _bytes(
    Uri target,
    int limit, {
    bool danmaku = false,
  }) async {
    final bytes = BytesBuilder(copy: false);
    final finalUrl = await _get(
      target,
      limit: limit,
      onChunk: bytes.add,
      danmaku: danmaku,
    );
    return (finalUrl, bytes.takeBytes());
  }

  Future<void> download() async {
    request._check(request.url);
    final plan = request.kind == AnimeDownloadKind.hls
        ? await _playlist()
        : null;
    check();
    // 直链、分片清单或附件变化均不能与旧暂存拼接。磁盘只持有指纹。
    await store.prepare(
      key,
      _digest(
        jsonEncode([
          request.kind.name,
          request.url.toString(),
          request.headers,
          plan?.fingerprint,
          request.danmaku?.toString(),
          request.subtitle?.toString(),
          request.subtitleFormat,
          if (request.danDanEpisodeId != null) ...[
            request.danDanEpisodeId,
            request.chConvert,
          ],
        ]),
      ),
    );
    check();
    if (plan == null) {
      await _binary(request.url, 'video.mp4', mp4: true);
    } else {
      await _segments(plan);
      check();
      if (!await store.hasFile(key, 'playlist.m3u8')) {
        await store.write(key, 'playlist.m3u8', utf8.encode(plan.text));
      }
    }
  }

  Future<void> downloadSidecars() async {
    for (final kind in AnimeSidecarKind.values) {
      if (job.sidecarStatus[kind] != AnimeSidecarStatus.pending) continue;
      try {
        _downloadingDanmaku = kind == AnimeSidecarKind.danmaku;
        check();
        switch (kind) {
          case AnimeSidecarKind.danmaku:
            if (request.danDanEpisodeId case final episodeId?) {
              await _mappedDanmaku(episodeId);
            } else if (request.danmaku case final url?) {
              await _sidecar(url, 'danmaku.json', json: true);
            } else {
              throw AnimeDownloadError.restricted;
            }
          case AnimeSidecarKind.subtitle:
            final url = request.subtitle;
            if (url == null) throw AnimeDownloadError.restricted;
            await _sidecar(url, 'subtitle.${request.subtitleFormat}', json: false);
        }
        job.sidecarStatus[kind] = AnimeSidecarStatus.completed;
      } catch (error, stack) {
        job.sidecarStatus[kind] = AnimeSidecarStatus.failed;
        if (!paused) {
          campusLog(
            '[AnimeDownload] action=sidecar kind=${kind.name} '
            'code=${AnimeDownloadQueue._classify(error).name} errorType=${error.runtimeType}\n$stack',
          );
        }
      } finally {
        _downloadingDanmaku = false;
      }
      queue._changes.add(job.snapshot);
    }
  }

  Future<void> _sidecar(Uri url, String name, {required bool json}) async {
    check();
    final (_, data) = await _bytes(
      url,
      json ? 8 << 20 : 2 << 20,
      danmaku: json,
    );
    await Isolate.run(() {
      if (json) {
        if (utf8.decode(data).trimLeft().startsWith('<')) throw _invalid;
        AnimeDanmakuParser.parseFile(data);
      } else if (AnimeSubtitleParser.parse(utf8.decode(data)).cues.isEmpty) {
        throw _invalid;
      }
    });
    check();
    await _publishSidecar(name, data);
  }

  Future<void> _publishSidecar(String name, List<int> data) async {
    final call = Completer<void>();
    _pending.add(call);
    try {
      await store.addSidecar(
        key,
        name,
        data,
        cancel: call.future,
        beforePublish: check,
        authorize: () async {
          check();
          await checkAnimeAccess(queue.onBeforeRequest, call.future, _idleTimeout);
          if (_downloadingDanmaku && queue.onBeforeDanmakuRequest != null) {
            await checkAnimeAccess(queue.onBeforeDanmakuRequest!, call.future, _idleTimeout);
          }
          check();
        },
      );
    } finally {
      _pending.remove(call);
    }
  }

  /// 已映射的弹幕复用带签名的客户端。暂停只撤回本次消费，不取消播放器共用的请求。
  Future<void> _mappedDanmaku(int episodeId) async {
    check();
    final client = queue.danDan;
    if (client == null) throw AnimeDownloadError.restricted;
    final call = Completer<void>();
    _pending.add(call);
    try {
      check();
      await checkAnimeAccess(queue.onBeforeRequest, call.future, _idleTimeout);
      if (queue.onBeforeDanmakuRequest case final guard?) {
        await checkAnimeAccess(guard, call.future, _idleTimeout);
      }
      check();
      final items = await Future.any([
        client.fetchComments(episodeId, chConvert: request.chConvert),
        call.future.then<List<AnimeDanmakuItem>>(
          (_) => throw AnimeDownloadError.network,
        ),
      ]);
      check();
      final data = await Isolate.run(() => utf8.encode(jsonEncode(items)));
      check();
      if (data.length > AnimeDanmakuParser.maxBytes) throw _invalid;
      await _publishSidecar('danmaku.json', data);
    } finally {
      _pending.remove(call);
    }
  }

  void _report({bool force = false}) {
    if (!force && _progress.elapsedMilliseconds < 150) return;
    queue._changes.add(job.snapshot);
    _progress.reset();
  }

  /// 续传的验证器绑定最终地址。重定向到别处时不外发原服务器的 ETag。
  Future<void> _binary(Uri url, String name, {bool mp4 = false}) async {
    final saved = await store.verifiedLength(key, name);
    if (saved != null) {
      job.received += saved;
      if (mp4) {
        job.totalBytes = saved;
        _report(force: true);
      }
      return;
    }
    final partial = mp4 ? await store.partial(key, check: check) : null;
    final etag = partial?.etag;
    bool canResume(Uri target) =>
        partial != null &&
        partial.length > 0 &&
        (partial.total == null || partial.total! > partial.length) &&
        etag != null &&
        AnimeOfflineStore.strongTag.hasMatch(etag) &&
        partial.targetHash == _digest(target.toString());
    AnimeOfflineWriter? writer;
    int? remaining;
    final prefix = <int>[];
    try {
      await _get(
        url,
        streaming: true,
        limit: _videoLimit,
        headers: !mp4
            ? null
            : (target) => canResume(target)
                  ? {'range': 'bytes=${partial!.length}-', 'if-range': etag!}
                  : const {},
        onHeaders: (head, target) async {
          final responseTag = animeHeader(head.headers, 'etag');
          final strong =
              responseTag != null &&
                  AnimeOfflineStore.strongTag.hasMatch(responseTag)
              ? responseTag
              : null;
          final type =
              animeHeader(
                head.headers,
                'content-type',
              )?.split(';').first.trim().toLowerCase() ??
              '';
          if (type.contains('mpegurl') ||
              type.contains('dash+xml') ||
              type == 'text/html' ||
              type == 'application/json') {
            throw _invalid;
          }
          var offset = 0;
          remaining = head.contentLength;
          if (head.statusCode == 206) {
            if (!canResume(target) || strong != etag) throw _invalid;
            final match = _contentRange.firstMatch(
              animeHeader(head.headers, 'content-range') ?? '',
            );
            if (match == null) throw _invalid;
            offset = int.parse(match[1]!);
            final end = int.parse(match[2]!);
            final total = int.parse(match[3]!);
            if (offset != partial!.length ||
                end < offset ||
                end != total - 1 ||
                partial.total != null && partial.total != total ||
                total > _videoLimit ||
                head.contentLength != null &&
                    head.contentLength != total - offset) {
              throw _invalid;
            }
            remaining = total - offset;
            prefix.addAll(partial.prefix);
          }
          writer = await store.open(
            key,
            name,
            expectedBytes: remaining,
            appendOffset: offset,
            etag: mp4 ? strong : null,
            targetHash: mp4 ? _digest(target.toString()) : null,
          );
          if (mp4) {
            // 206 校验通过才计入前缀。上游改回 200 时从零计算。
            job.received = offset;
            job.totalBytes = remaining == null ? null : offset + remaining!;
            _report(force: true);
          }
        },
        onChunk: (chunk) async {
          if (remaining != null) {
            remaining = remaining! - chunk.length;
            if (remaining! < 0) throw _invalid;
          }
          if (prefix.length < 64) {
            prefix.addAll(chunk.take(64 - prefix.length));
            final text = utf8
                .decode(prefix, allowMalformed: true)
                .trimLeft()
                .toLowerCase();
            if (prefix.length == 64 &&
                    ('#extm3u'.startsWith(text) ||
                        '<html'.startsWith(text) ||
                        '<!doctype'.startsWith(text)) ||
                text.startsWith('#extm3u') ||
                text.startsWith('<html') ||
                text.startsWith('<!doctype')) {
              throw _invalid;
            }
          }
          await writer!.write(chunk);
          job.received += chunk.length;
          _report(force: job.received == chunk.length);
        },
      );
      if (remaining != null && remaining != 0) throw _invalid;
      await writer!.finish();
    } finally {
      await writer?.close();
    }
  }

  Future<_Plan> _playlist() async {
    var url = request.url;
    final visited = <Uri>{};
    for (var depth = 0; depth <= 3; depth++) {
      if (!visited.add(url)) throw _invalid;
      final (base, bytes) = await _bytes(url, _manifestLimit);
      final plan = _Plan();
      final raw = utf8.decode(bytes);
      final rewritten = rewriteAnimeMediaPlaylist(raw, base, (target, kind) {
        request._check(target);
        return plan.localize(target, kind);
      });
      final child = plan.select(rewritten.text, request.bandwidth);
      if (child == null) {
        plan.fingerprint = _digest(jsonEncode([base.toString(), raw]));
        return plan;
      }
      url = child;
    }
    throw _invalid;
  }

  /// 工作协程数固定。任一片失败即叫停其它在途请求，并等待文件关闭后才允许重试。
  Future<void> _segments(_Plan plan) async {
    job.totalSegments = plan.totalSegments;
    _report(force: true);
    final files = plan.resources.entries.iterator;
    Object? failure;
    StackTrace? trace;
    Future<void> worker() async {
      try {
        while (!_stopped && files.moveNext()) {
          final name = files.current.key;
          final url = files.current.value;
          if (name.endsWith('.key')) {
            if (await store.hasFile(key, name)) continue;
            final (_, bytes) = await _bytes(url, 16);
            if (bytes.length != 16) throw _invalid;
            await store.write(key, name, bytes);
          } else {
            await _binary(url, name);
            // 初始化段和密钥不占集内分片数。重复 URI 共用文件，计入所有引用。
            final references = plan.segmentRefs[name] ?? 0;
            job.completedSegments += references;
            _report(force: job.completedSegments == references ||
                job.completedSegments == job.totalSegments);
          }
        }
      } catch (error, stack) {
        failure ??= error;
        trace ??= stack;
        _stop();
      }
    }

    await Future.wait([
      for (var i = 0; i < queue.segmentConcurrency; i++) worker(),
    ]);
    if (failure != null) Error.throwWithStackTrace(failure!, trace!);
  }
}

final _attribute = RegExp(
  r'\s*([A-Z0-9-]+)\s*=\s*("[^"]*"|[^,\s"]+)\s*(?=,|$)',
);

Map<String, String> _attributes(String line) {
  final attributes = <String, String>{};
  for (var start = line.indexOf(':') + 1; start <= line.length;) {
    final match = _attribute.matchAsPrefix(line, start);
    if (match == null || attributes.containsKey(match[1])) throw _invalid;
    attributes[match[1]!] = match[2]!;
    start = match.end + 1;
  }
  return attributes;
}

/// 清单引用先全部检查，确认资源树可离线后再写第一片。重复的分片引用保留在原位置，
/// 共用本机文件使隐式 BYTERANGE 偏移、重复密钥以及初始化片段仍指向同一资源。
final class _Plan {
  final resources = <String, Uri>{};
  final segmentRefs = <String, int>{};
  int totalSegments = 0;
  final _variants = <String, Uri>{};
  final _names = <(Uri, AnimeMediaKind), String>{};
  int _segments = 0;
  int _keys = 0;
  int _referenceBytes = 0;
  late final String fingerprint;
  late final String text;

  Uri localize(Uri target, AnimeMediaKind kind) {
    final name = _names.putIfAbsent((target, kind), () {
      _referenceBytes += target.toString().length;
      if (_referenceBytes > 8 << 20) throw _invalid;
      if (kind == AnimeMediaKind.playlist) {
        final id = 'variant_${_variants.length}';
        _variants[id] = target;
        return id;
      }
      final id = kind == AnimeMediaKind.key
          ? 'key_${_keys++}.key'
          : 'seg_${_segments++}.ts';
      resources[id] = target;
      return id;
    });
    return Uri(path: name);
  }

  Uri? select(String playlist, int? requested) {
    final output = StringBuffer();
    int? bandwidth;
    Uri? selected;
    var best = 0;
    var media = false;
    var expectingSegment = false;
    var ended = false;
    var externalAudio = false;
    for (final line in LineSplitter.split(playlist)) {
      if (!line.startsWith('#')) {
        if (bandwidth != null) {
          final target = _variants[line];
          if (target == null || media) throw _invalid;
          if (bandwidth > best &&
              (requested == null || bandwidth == requested)) {
            best = bandwidth;
            selected = target;
          }
          bandwidth = null;
        } else {
          if (!expectingSegment || !resources.containsKey(line) || ended) {
            throw _invalid;
          }
          segmentRefs[line] = (segmentRefs[line] ?? 0) + 1;
          totalSegments++;
          expectingSegment = false;
        }
        output.writeln(line);
        continue;
      }
      final tag = line.split(':').first.toUpperCase();
      switch (tag) {
        case '#EXT-X-STREAM-INF':
          final value = _attributes(line)['BANDWIDTH'];
          final parsed = value == null ? null : int.tryParse(value);
          if (parsed == null || parsed <= 0 || media) throw _invalid;
          bandwidth = parsed;
        case '#EXT-X-MEDIA':
          final attr = _attributes(line);
          if (attr['TYPE'] == 'AUDIO' && attr.containsKey('URI')) {
            externalAudio = true;
          }
        case '#EXTINF':
          if (ended || expectingSegment || selected != null) throw _invalid;
          media = expectingSegment = true;
        case '#EXT-X-KEY':
          final attr = _attributes(line);
          if (attr['METHOD'] == 'NONE') {
            if (attr.containsKey('URI')) throw _invalid;
          } else if (attr['METHOD'] != 'AES-128' ||
              !attr.containsKey('URI') ||
              (attr['KEYFORMAT'] ?? '"identity"') != '"identity"') {
            throw _invalid;
          }
        case '#EXT-X-ENDLIST':
          if (ended ||
              expectingSegment ||
              !media ||
              line.toUpperCase() != tag) {
            throw _invalid;
          }
          ended = true;
        case '#EXTM3U':
        case '#EXT-X-VERSION':
        case '#EXT-X-PLAYLIST-TYPE':
        case '#EXT-X-TARGETDURATION':
        case '#EXT-X-MEDIA-SEQUENCE':
        case '#EXT-X-DISCONTINUITY-SEQUENCE':
        case '#EXT-X-DISCONTINUITY':
        case '#EXT-X-INDEPENDENT-SEGMENTS':
        case '#EXT-X-BYTERANGE':
        case '#EXT-X-PROGRAM-DATE-TIME':
        case '#EXT-X-MAP':
        case '#EXT-X-PART':
        case '#EXT-X-GAP':
        case '#EXT-X-START':
          break;
        default:
          // 不把源站注释、未知播放器指令或直播控制标签带到离线播放器。
          if (tag == '#EXT-X-SKIP' || tag == '#EXT-X-PRELOAD-HINT') {
            throw _invalid;
          }
          continue;
      }
      output.writeln(line);
    }
    if (externalAudio || bandwidth != null) throw _invalid;
    if (_variants.isNotEmpty) {
      if (selected == null || media) throw _invalid;
      return selected;
    }
    if (!ended || !media || expectingSegment) throw _invalid;
    text = output.toString();
    return null;
  }
}
