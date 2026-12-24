import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_kazumi_rule.dart'
    show AnimeRuleSearchResult, animeKazumiRuleLimit;
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_script_arbiter.dart';
import 'package:superxd/local/anime_plugin_package.dart';
import 'package:superxd/local/anime_plugin_store.dart'
    show animePluginInstallLimit;

/// 每次调用独立取消，实际传输与脚本均应监听 cancel。
typedef AnimeSourceSearch<T> = Future<T> Function(
  String query,
  Future<void> cancel,
);

enum AnimeSearchStatus {
  ok,
  failed,
  timeout,
  cancelled,
  coolingDown,
  denied,
  rateLimited,
  needVerify,
}

final class AnimeSearchHit<T> {
  const AnimeSearchHit._(
    this.sourceId,
    this.status, {
    this.value,
    this.retryAt,
  });

  final String sourceId;
  final AnimeSearchStatus status;
  final T? value;
  final DateTime? retryAt;
}

enum AnimeRouteHealth { ok, needVerify, rateLimited, timeout, unavailable }

final class AnimeRouteResult {
  const AnimeRouteResult(
    this.id,
    this.health, {
    this.rttMs,
    this.statusCode,
    this.restricted = false,
  });

  final String id;
  final AnimeRouteHealth health;
  final int? rttMs;
  final int? statusCode;

  /// 本机策略或请求窗口拦截，不把未发出的请求当作线路故障。
  final bool restricted;
}

final class AnimeRouteReport {
  AnimeRouteReport(AnimePluginManifest manifest, List<AnimeRouteResult> results)
    : sourceId = manifest.id,
      version = manifest.version,
      routes = List.unmodifiable(results);

  final String sourceId;
  final int version;
  final List<AnimeRouteResult> routes;

  AnimeRouteResult? get fastest {
    AnimeRouteResult? best;
    for (final item in routes) {
      if (item.health != AnimeRouteHealth.ok || item.rttMs == null) continue;
      if (best == null || item.rttMs! < best.rttMs!) best = item;
    }
    return best;
  }
}

/// 每次实际起播记一条，重缓冲时长不含用户暂停，失败只计入成功率。
final class _PlaybackHistory {
  int _attempts = 0, _successes = 0;
  double _firstFrame = 0, _rebuffer = 0;

  void record(bool success, int? firstFrameMs, double rebufferRatio) {
    if (success &&
        (firstFrameMs == null ||
            firstFrameMs < 0 ||
            !(rebufferRatio >= 0 && rebufferRatio <= 1))) {
      throw ArgumentError('播放统计无效');
    }
    _attempts++;
    if (success) {
      _successes++;
      _firstFrame += (firstFrameMs! - _firstFrame) / _successes;
      _rebuffer += (rebufferRatio - _rebuffer) / _successes;
    }
  }

  double score(double match) {
    // 无样本的指标取中性值，首帧 1 秒与重缓冲占比 5% 各对应半分。
    final success = _attempts == 0 ? .5 : _successes / _attempts;
    final speed = _successes == 0 ? .5 : 1000 / (1000 + _firstFrame);
    final smoothness = _successes == 0 ? .5 : 1 / (1 + 20 * _rebuffer);
    return .4 * match + .35 * success + .15 * speed + .1 * smoothness;
  }
}

/// 手动改线或刷新扩展后，旧撤销不能覆盖新选择。
final class AnimeRouteSwitch {
  AnimeRouteSwitch._(this.sourceId, this.version, this.previous, this.selected);
  final String sourceId, previous, selected;
  final int version;

  bool _undone = false;
  String? undo({
    required String sourceId,
    required int version,
    required String current,
  }) {
    if (_undone ||
        sourceId != this.sourceId ||
        version != this.version ||
        current != selected) {
      return null;
    }
    _undone = true;
    return previous;
  }
}

final class _Ticket {
  final ready = Completer<void>();
  final stopped = Completer<void>();
  final done = Completer<void>();
  bool get cancelled => stopped.isCompleted;
  void cancel() {
    if (!cancelled) stopped.complete();
    if (!ready.isCompleted) ready.complete();
  }
}

/// 多次搜索、单源重试共用并发上限。排队项被取消后直接唤醒。
final class _Slots {
  _Slots(this.limit);
  final int limit;
  final _active = <_Ticket>{};
  final _waiting = Queue<_Ticket>();

  void _start() {
    while (_active.length < limit && _waiting.isNotEmpty) {
      final ticket = _waiting.removeFirst();
      if (ticket.cancelled) continue;
      _active.add(ticket);
      ticket.ready.complete();
    }
  }

  Future<T> run<T>(_Ticket ticket, Future<T> Function() action) async {
    _waiting.add(ticket);
    _start();
    try {
      await ticket.ready.future;
      return await action();
    } finally {
      if (!_active.remove(ticket)) _waiting.remove(ticket);
      _start();
      ticket.done.complete();
    }
  }
}

final class _Failures {
  int count = 0;
  DateTime? retryAt;
  bool probing = false;
}

const _cancelled = AnimeGatewayException(AnimeGatewayError.cancelled);

final class AnimeSourceRouter {
  AnimeSourceRouter({
    required AnimeBeforeRequest onBeforeRequest,
    http.Client? client,
    AnimeRequestWindow? window,
    int concurrency = 4,
    this.sourceTimeout = const Duration(seconds: 15),
    this.probeTimeout = const Duration(seconds: 6),
    this.failureThreshold = 3,
    this.cooldown = const Duration(minutes: 1),
    DateTime Function()? now,
  }) : _access = onBeforeRequest,
       _http = client == null
           ? CampusHttp.publicOnly('AnimeProbe')
           : CampusHttp('AnimeProbe', client: client),
       _search = _Slots(RangeError.checkValueInInterval(concurrency, 1, 16)),
       _window = window ?? AnimeRequestWindow(now: now),
       _now = now ?? DateTime.now {
    if (sourceTimeout <= Duration.zero ||
        probeTimeout <= Duration.zero ||
        cooldown <= Duration.zero ||
        failureThreshold <= 0) {
      throw ArgumentError('搜索和体检限制无效');
    }
  }

  final Duration sourceTimeout, probeTimeout, cooldown;
  final int failureThreshold;
  final DateTime Function() _now;
  final AnimeBeforeRequest _access;
  final CampusHttp _http;
  final AnimeRequestWindow _window;
  final _Slots _search;
  final _probe = _Slots(4);
  final _jobs = <_Ticket, String>{};
  final _failures = <String, _Failures>{};
  final _history = <String, _PlaybackHistory>{};
  bool _closed = false;

  void cancelSource(String sourceId) {
    _history.remove(sourceId);
    _failures.remove(sourceId);
    for (final entry in _jobs.entries) {
      if (entry.value == sourceId) entry.key.cancel();
    }
  }

  Future<void> close() async {
    _closed = true;
    final jobs = _jobs.keys.toList();
    for (final ticket in jobs) {
      ticket.cancel();
    }
    await Future.wait(jobs.map((job) => job.done.future));
    _http.close();
  }

  /// 订阅才发起搜索。每个来源产生一个独立结果，按完成顺序交付。
  Stream<AnimeSearchHit<T>> search<T>(
    String query,
    Map<String, AnimeSourceSearch<T>> sources,
  ) {
    if (sources.length > animeKazumiRuleLimit + animePluginInstallLimit ||
        query.trim().isEmpty ||
        query.length > 16384) {
      throw ArgumentError('搜索参数无效');
    }
    final snapshot = Map.of(sources);
    final tickets = <_Ticket>[];
    late StreamController<AnimeSearchHit<T>> output;
    Future<void> run() async {
      try {
        await Future.wait(
          snapshot.entries.map((entry) async {
            final ticket = _Ticket();
            tickets.add(ticket);
            final result = await _one(entry.key, entry.value, query, ticket);
            if (output.hasListener) output.add(result);
          }),
        );
      } catch (error, stack) {
        if (output.hasListener) output.addError(error, stack);
      } finally {
        await output.close();
      }
    }

    output = StreamController(
      onListen: () => unawaited(run()),
      onCancel: () async {
        for (final ticket in tickets) {
          if (!ticket.done.isCompleted) ticket.cancel();
        }
        await Future.wait(tickets.map((ticket) => ticket.done.future));
      },
    );
    return output.stream;
  }

  Future<AnimeSearchHit<T>> retrySource<T>(
    String id,
    String query,
    AnimeSourceSearch<T> source,
  ) => search(query, {id: source}).single;

  Future<AnimeSearchHit<T>> _one<T>(
    String id,
    AnimeSourceSearch<T> source,
    String query,
    _Ticket ticket,
  ) async {
    const cancelled = AnimeSearchStatus.cancelled;
    if (_closed) ticket.cancel();
    _jobs[ticket] = id;
    try {
      return await _search.run(ticket, () async {
        if (ticket.cancelled) return AnimeSearchHit<T>._(id, cancelled);
        final failures = _failures[id];
        final until = failures?.retryAt;
        if (until != null) {
          if (until.isAfter(_now().toUtc()) || failures!.probing) {
            return AnimeSearchHit<T>._(
              id,
              AnimeSearchStatus.coolingDown,
              retryAt: until,
            );
          }
          failures.probing = true;
        }

        try {
          final result = await Future.any<T>([
            Future<T>.sync(() => source(query, ticket.stopped.future)),
            ticket.stopped.future.then<T>((_) => throw _cancelled),
          ]).timeout(sourceTimeout);
          if (ticket.cancelled) return AnimeSearchHit<T>._(id, cancelled);
          _failures.remove(id);
          final status = result is AnimeRuleSearchResult && result.captchaDetected
              ? AnimeSearchStatus.needVerify
              : AnimeSearchStatus.ok;
          return AnimeSearchHit<T>._(id, status, value: result);
        } catch (error) {
          if (ticket.cancelled) return AnimeSearchHit<T>._(id, cancelled);
          ticket.cancel();
          final status = switch (error) {
            TimeoutException() ||
            AnimeGatewayException(
              code: AnimeGatewayError.timeout,
            ) => AnimeSearchStatus.timeout,
            AnimeGatewayException(requiresVerification: true) =>
              AnimeSearchStatus.needVerify,
            AnimeGatewayException(code: AnimeGatewayError.denied) =>
              AnimeSearchStatus.denied,
            AnimeGatewayException(code: AnimeGatewayError.cancelled) =>
              cancelled,
            AnimeGatewayException(code: AnimeGatewayError.rateLimited) =>
              AnimeSearchStatus.rateLimited,
            _ => AnimeSearchStatus.failed,
          };
          if (status == AnimeSearchStatus.failed ||
              status == AnimeSearchStatus.timeout) {
            final state = _failures.putIfAbsent(id, _Failures.new);
            if (++state.count >= failureThreshold) {
              state.retryAt = _now().toUtc().add(cooldown);
            }
            if (_failures.length > 256) _failures.remove(_failures.keys.first);
          }
          final wait = error is AnimeGatewayException ? error.retryAfter : null;
          return AnimeSearchHit<T>._(
            id,
            status,
            retryAt: wait != null &&
                    (status == AnimeSearchStatus.rateLimited || status == AnimeSearchStatus.needVerify)
                ? _now().toUtc().add(wait > AnimeRequestWindow.maxCooldown ? AnimeRequestWindow.maxCooldown : wait)
                : _failures[id]?.retryAt,
          );
        } finally {
          failures?.probing = false;
        }
      });
    } finally {
      _jobs.remove(ticket);
    }
  }

  void recordPlayback(
    String sourceId, {
    required bool success,
    int? firstFrameMs,
    double rebufferRatio = 0,
  }) {
    final history = _history[sourceId] ?? _PlaybackHistory();
    history.record(success, firstFrameMs, rebufferRatio);
    _history.remove(sourceId);
    _history[sourceId] = history;
    if (_history.length > 256) _history.remove(_history.keys.first);
  }

  /// 无成功样本时不把中性评分当成实测成功。首次择优仍需体检或本机成功记录。
  double? playbackScore(String sourceId, {double match = 1}) {
    final history = _history[sourceId];
    return history == null || history._successes == 0 ? null : history.score(match);
  }

  List<String> rankSources(
    Map<String, double> matches, {
    String? lockedSourceId,
    Map<String, int> rttMs = const {},
    Set<String> unavailable = const {},
  }) {
    final scores = <String, double>{};
    final order = <String, int>{};
    for (final entry in matches.entries) {
      order[entry.key] = order.length;
      if (!(entry.value >= 0 && entry.value <= 1)) {
        throw ArgumentError('匹配度应在零到一之间');
      }
      scores[entry.key] = (_history[entry.key] ?? _PlaybackHistory()).score(
        entry.value,
      );
    }
    return scores.keys.toList()..sort((a, b) {
      if (a == b) return 0;
      if (a == lockedSourceId) return -1;
      if (b == lockedSourceId) return 1;
      if (unavailable.contains(a) != unavailable.contains(b)) return unavailable.contains(a) ? 1 : -1;
      final score = scores[b]!.compareTo(scores[a]!);
      if (score != 0) return score;
      final speed = (rttMs[a] ?? double.infinity).compareTo(rttMs[b] ?? double.infinity);
      return speed == 0 ? order[a]!.compareTo(order[b]!) : speed;
    });
  }

  /// 对同一工作区的所有体检共享四个名额。只发一次 GET，不把重定向
  /// 当作已验证的可用线路。由宿主传入 requireEnabled 的清单，并在
  /// service.changes 时调用 cancelSource。与搜索共用 AnimeRequestWindow。
  Future<AnimeRouteReport> probeRoutes(
    AnimePluginManifest manifest, {
    Future<void>? cancel,
  }) async {
    if (_closed) throw _cancelled;
    final tickets = <_Ticket>[];
    void abort() {
      for (final ticket in tickets) {
        ticket.cancel();
      }
    }

    final external = cancel?.asStream().listen(
      (_) => abort(),
      onError: (Object _) => abort(),
    );
    try {
      final results = await Future.wait(
        manifest.routes.map((route) async {
          final ticket = _Ticket();
          tickets.add(ticket);
          _jobs[ticket] = manifest.id;
          try {
            return await _probe.run(
              ticket,
              () => _measure(manifest, route.id, route.url, ticket),
            );
          } finally {
            _jobs.remove(ticket);
          }
        }),
      );
      if (_closed || tickets.any((job) => job.cancelled)) throw _cancelled;
      return AnimeRouteReport(manifest, results);
    } finally {
      await external?.cancel();
    }
  }

  /// 无签名规则只探测已授权搜索站点的根路径，不携带搜索词、查询参数或自定义请求头。
  Future<AnimeRouteResult> probeOrigin(
    String id,
    Uri origin, {
    required Future<void> cancel,
  }) async {
    if (_closed) throw _cancelled;
    if (!animePublicHttp(origin) || origin.toString() != origin.origin) {
      throw const AnimeGatewayException(AnimeGatewayError.denied);
    }
    final ticket = _Ticket();
    _jobs[ticket] = id;
    final external = cancel.asStream().listen(
      (_) => ticket.cancel(),
      onError: (Object _) => ticket.cancel(),
    );
    try {
      return await _probe.run(
        ticket,
        () => _measure(null, 'origin', origin, ticket),
      );
    } finally {
      _jobs.remove(ticket);
      await external.cancel();
    }
  }

  Future<AnimeRouteResult> _measure(
    AnimePluginManifest? manifest,
    String routeId,
    Uri url,
    _Ticket ticket,
  ) async {
    if (ticket.cancelled) throw _cancelled;
    final timer = Stopwatch()..start();
    int? status, rtt;
    Map<String, String> headers = const {};
    var restricted = false;
    var health = AnimeRouteHealth.unavailable;
    try {
      if (!animePublicHttp(url) || manifest?.allows(url, 'GET') == false) {
        throw const AnimeGatewayException(AnimeGatewayError.denied);
      }
      var remaining = probeTimeout;
      while (true) {
        await checkAnimeAccess(_access, ticket.stopped.future, remaining);
        if (ticket.cancelled) throw _cancelled;
        remaining = probeTimeout - timer.elapsed;
        if (remaining <= Duration.zero) {
          throw const AnimeGatewayException(AnimeGatewayError.timeout);
        }
        final wait = _window.reserveOrWait(manifest, url);
        if (wait == null) break;
        if (wait >= remaining) {
          throw const AnimeGatewayException(AnimeGatewayError.rateLimited);
        }
        // 同一清单的后续线路等到下一个窗口再复核授权。取消时同时撤销等待定时器。
        final next = Completer<void>();
        final wake = Timer(wait, next.complete);
        try {
          await Future.any([next.future, ticket.stopped.future]);
        } finally {
          wake.cancel();
        }
        if (ticket.cancelled) throw _cancelled;
        remaining = probeTimeout - timer.elapsed;
        if (remaining <= Duration.zero) {
          throw const AnimeGatewayException(AnimeGatewayError.rateLimited);
        }
      }
      // RTT 从实际发送至收到响应头，不计本机权限判定或正文耗时。
      timer.reset();
      // 收齐有界前缀再解码，避免 UTF-8 中文验证提示跨分块被拆开。
      final prefix = BytesBuilder(copy: false);
      const prefixLimit = 32 << 10;
      try {
        await _http.sendStream(
          'GET',
          url,
          timeout: remaining,
          limit: 2 << 20,
          cancel: ticket.stopped.future,
          followRedirects: false,
          logUri: Uri(path: '/anime/probe'),
          onHeaders: (head) {
            rtt = timer.elapsedMilliseconds;
            status = head.statusCode;
            if (status == 429) {
              final delay = animeRetryAfter(
                animeHeader(head.headers, 'retry-after'),
              );
              _window.coolDown(url, delay ?? const Duration(seconds: 30));
            }
            headers = head.headers;
            final type = animeHeader(headers, 'content-type')?.toLowerCase();
            final html = type == null || type.contains('text/html');
            return (status == 403 || status == 503 || status == 429 || status == 200 && html) &&
                    (head.contentLength ?? 0) <= 2 << 20
                ? CampusHttpStreamDecision.accept
                : CampusHttpStreamDecision.reject;
          },
          onChunk: (chunk) {
            final left = prefixLimit - prefix.length;
            prefix.add(chunk.length <= left ? chunk : chunk.sublist(0, left));
            if (prefix.length == prefixLimit) throw const _EnoughPrefix();
          },
        );
      } on _EnoughPrefix {
        // 只识别验证页的有界前缀。
      }
      final preview = utf8.decode(prefix.takeBytes(), allowMalformed: true);
      health = switch (status ?? 0) {
        final code
            when animeRequiresVerification(code, headers, preview) =>
          AnimeRouteHealth.needVerify,
        429 => AnimeRouteHealth.rateLimited,
        >= 200 && < 300 => AnimeRouteHealth.ok,
        _ => AnimeRouteHealth.unavailable,
      };
    } on AnimeGatewayException catch (error) {
      restricted = true;
      health = switch (error.code) {
        AnimeGatewayError.rateLimited => AnimeRouteHealth.rateLimited,
        AnimeGatewayError.timeout => AnimeRouteHealth.timeout,
        AnimeGatewayError.cancelled => throw _cancelled,
        _ => AnimeRouteHealth.unavailable,
      };
    } on TimeoutException {
      health = AnimeRouteHealth.timeout;
    } on CampusHttpPrivateAddress {
      restricted = true;
    } on Exception {
      if (ticket.cancelled) throw _cancelled;
    }
    if (ticket.cancelled) throw _cancelled;
    return AnimeRouteResult(
      routeId,
      health,
      rttMs: rtt,
      statusCode: status,
      restricted: restricted,
    );
  }

  /// [人工决策-2026-12-23 19:05:06] 保留手动锁定，默认只报告测速结果。
  /// 实际切换由调用方复核当前清单版本、来源及线路后应用。
  static AnimeRouteSwitch? maybeAutoFailover(
    AnimeRouteReport report, {
    required String current,
    bool enabled = false,
    bool locked = false,
  }) {
    if (!enabled || locked) return null;
    final before = report.routes.where((e) => e.id == current).firstOrNull;
    final best = report.fastest;
    if (before == null ||
        best == null ||
        before.restricted ||
        best.id == current) {
      return null;
    }
    if (before.health == AnimeRouteHealth.ok) {
      final ms = before.rttMs;
      if (ms == null || ms - best.rttMs! < 80 || (ms - best.rttMs!) * 5 < ms) {
        return null;
      }
    }
    return AnimeRouteSwitch._(
      report.sourceId,
      report.version,
      current,
      best.id,
    );
  }
}

final class _EnoughPrefix implements Exception {
  const _EnoughPrefix();
}
