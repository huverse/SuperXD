import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart';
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
  final String subtitleFormat;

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

/// 对外状态快照不含直链。receivedBytes 统计本次运行实际接收的字节。
final class AnimeDownloadTask {
  const AnimeDownloadTask._(
    this.id,
    this.taskKey,
    this.status,
    this.error,
    this.receivedBytes,
    this.metadata,
    this.needsSource,
    this.sourceName,
    this.roadName,
  );
  final AnimeOfflineId id;
  final String taskKey;
  final AnimeDownloadStatus status;
  final AnimeDownloadError? error;
  final int receivedBytes;
  final AnimeDownloadMetadata? metadata;
  final bool needsSource;
  final String sourceName, roadName;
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
  AnimeDownloadError? error;
  int received = 0;
  AnimeDownloadTask get snapshot => AnimeDownloadTask._(
    id,
    taskKey,
    status,
    error,
    received,
    metadata,
    (status == AnimeDownloadStatus.paused ||
            status == AnimeDownloadStatus.failed) &&
        (request == null || request!.authorized?.call() == false),
    sourceName,
    roadName,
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
           : CampusHttp('animeDownload', client: client);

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
  Future<void>? _startup;
  Future<void>? _closing;
  Future<void> _commands = Future.value();

  List<AnimeDownloadTask> get tasks =>
      List.unmodifiable(_jobs.values.map((j) => j.snapshot));
  AnimeDownloadTask? task(String key) => _jobs[key]?.snapshot;
  Stream<AnimeDownloadTask> get changes => _changes.stream;

  Future<void> start() {
    if (_closing != null) return Future.error(StateError('下载队列已关闭'));
    return _startup ??= _initialize();
  }

  Future<void> _initialize() async {
    for (final id in await _store.initialize()) {
      _jobs[id.taskKey] = _Job(id, AnimeDownloadStatus.paused);
    }
    await _restoreCompleted(notify: false);
  }

  // 旧版满队列只移除了成品的内存记录。删除腾出位置后，补入磁盘上尚未展示的旧成品。
  Future<void> _restoreCompleted({required bool notify}) async {
    final published = await _store.publishedIds(
      limit: maxTasks - _jobs.length,
      exclude: _jobs.keys.toSet(),
    );
    for (final id in published) {
      _jobs[id.taskKey] = _Job(id, AnimeDownloadStatus.completed);
    }
    final jobs = notify
        ? [for (final id in published) _jobs[id.taskKey]!]
        : _jobs.values;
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
    if (notify) {
      for (final job in jobs) {
        _changes.add(job.snapshot);
      }
    }
  }

  Future<void> _command(Future<void> Function() action) {
    if (_closing != null) return Future.error(StateError('下载队列已关闭'));
    final result = _commands.then((_) async {
      await (_startup ??= _initialize());
      await action();
    });
    // 当前指令的失败交调用方处理，后续指令仍可运行。
    _commands = result.catchError((Object _) {});
    return result;
  }

  Future<void> enqueue(AnimeDownloadRequest request) => _command(() async {
    final key = request.id.taskKey;
    final old = _jobs[key];
    if (old != null && old.status != AnimeDownloadStatus.completed) return;
    if (_jobs.length >= maxTasks && old == null) {
      throw StateError('动漫下载队列已满');
    }
    if (await _store.readable(key) != null) {
      final job = _Job(request.id, AnimeDownloadStatus.completed)
        ..metadata = request.metadata ?? old?.metadata;
      _jobs[key] = job;
      _changes.add(job.snapshot);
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
      job.status = AnimeDownloadStatus.running;
      job.received = 0;
      _changes.add(job.snapshot);
      final transfer = _Transfer(this, job);
      _active[key] = transfer;
      unawaited(_run(key, job, transfer));
    }
  }

  Future<void> _run(String key, _Job job, _Transfer transfer) async {
    try {
      await transfer.download();
      transfer.check();
      // 校验清单与文件可能耗时，提交成品目录前再核对一次授权。
      await _store.commit(key, beforePublish: transfer.check);
      job.request = null;
      job.status = AnimeDownloadStatus.completed;
    } catch (error, stack) {
      if (transfer.paused) {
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

  Future<void> pauseAll() => _command(_pauseAll);

  Future<void> _pauseAll() async {
    await Future.wait([..._pending, ..._active.keys].map(_pause));
  }

  Future<void> _pause(String key) async {
    final job = _jobs[key];
    if (job == null) return;
    if (_pending.remove(key)) {
      job.status = AnimeDownloadStatus.paused;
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
    if (full && _jobs.length < maxTasks) await _restoreCompleted(notify: true);
  }

  Future<void> resume(String key, {AnimeDownloadRequest? request}) =>
      _reschedule(key, AnimeDownloadStatus.paused, request);

  Future<void> retry(String key, {AnimeDownloadRequest? request}) =>
      _reschedule(key, AnimeDownloadStatus.failed, request);

  Future<void> _reschedule(
    String key,
    AnimeDownloadStatus from,
    AnimeDownloadRequest? request,
  ) => _command(() async {
    final job = _jobs[key];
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
    while (_active.isNotEmpty) {
      await Future.wait(_active.values.map((t) => t.done.future));
    }
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    try {
      await _commands;
      await _startup;
      await _pauseAll();
    } finally {
      _http.close();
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

  AnimeOfflineStore get store => queue._store;

  void pause() {
    paused = true;
    _stop();
  }

  void _stop() {
    _stopped = true;
    for (final call in _pending) {
      call.complete();
    }
    _pending.clear();
  }

  void check() {
    if (_stopped) throw AnimeDownloadError.network;
    if (request.authorized?.call() == false) {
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
            job.received += chunk.length;
            if (_progress.elapsedMilliseconds >= 150) {
              queue._changes.add(job.snapshot);
              _progress.reset();
            }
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
    if (request.danmaku case final target?) request._check(target);
    if (request.subtitle case final target?) request._check(target);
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
    if (request.danmaku case final url?) {
      await _sidecar(url, 'danmaku.json', json: true);
    }
    if (request.danDanEpisodeId case final episodeId?) {
      await _mappedDanmaku(episodeId);
    }
    if (request.subtitle case final url?) {
      await _sidecar(url, 'subtitle.${request.subtitleFormat}', json: false);
    }
  }

  Future<void> _sidecar(Uri url, String name, {required bool json}) async {
    check();
    if (await store.hasFile(key, name)) return;
    final (_, data) = await _bytes(
      url,
      json ? 8 << 20 : 2 << 20,
      danmaku: json,
    );
    final text = utf8.decode(data).trim();
    if (text.isEmpty || text.toLowerCase().startsWith('<html')) throw _invalid;
    if (json) {
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic> && decoded is! List<Object?>) {
        throw _invalid;
      }
    }
    await store.write(key, name, data);
  }

  /// 已映射的弹幕复用带签名的客户端。暂停只撤回本次消费，不取消播放器共用的请求。
  Future<void> _mappedDanmaku(int episodeId) async {
    check();
    if (await store.hasFile(key, 'danmaku.json')) return;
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
      await store.write(key, 'danmaku.json', data);
    } finally {
      _pending.remove(call);
    }
  }

  /// 续传的验证器绑定最终地址。重定向到别处时不外发原服务器的 ETag。
  Future<void> _binary(Uri url, String name, {bool mp4 = false}) async {
    if (await store.hasFile(key, name)) return;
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
