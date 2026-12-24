import 'dart:async';

import 'package:quiver/collection.dart';

import 'package:superxd/toolbox/short_video/parse_result.dart';
import 'package:superxd/toolbox/short_video/parse_source.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/domain/campus_log.dart';

class ParseCoordinator {
  ParseCoordinator(
    List<ParseProvider> providers, {
    this.budget = const Duration(seconds: 30),
    DateTime Function()? clock,
  }) : providers = Map.unmodifiable({
         for (final provider in providers) provider.source.id: provider,
       }),
       _clock = clock ?? DateTime.now;
  final Map<String, ParseProvider> providers;
  final Duration budget;
  final DateTime Function() _clock;
  final statuses = <String, SourceStatus>{};
  final _nextStart = <String, DateTime>{};
  final _busy = <String>{};
  final _cache = LruMap<String, ({DateTime expires, ParseResult value})>(
    maximumSize: 20,
  );
  static const automatic = 'auto';

  // [人工决策-2026-12-24 17:20:00] 不再逐来源授权。自动并发尝试已启用来源，首个有效结果胜出；手动仅用指定来源。
  // [人工决策-2026-10-30 18:03:16] 曾按顺序试 BugPK 新版与旧版 BugPK；2026-12-15 用户要求移除旧版 BugPK，仅留 BugPK 新版（仍保留多源编排架构）。
  List<ParseProvider> candidates(String selected, Set<String> enabled) =>
      selected == automatic
      ? providers.values
            .where((provider) => enabled.contains(provider.source.id))
            .toList()
      : [?providers[selected]];

  Future<ParseOutcome> parse(
    Uri uri, {
    required String selected,
    required Set<String> enabled,
    required ToolboxCancellation cancellation,
    bool refresh = false,
    void Function(String)? onAttempt,
  }) async {
    const cancelled = ParseFailure(ParseFailureCode.cancelled, '操作已取消');
    const timeout = ParseFailure(ParseFailureCode.timeout, '本次解析已超时');
    if (cancellation.isCancelled) throw cancelled;
    if (budget <= Duration.zero) throw timeout;
    final sources = candidates(selected, enabled);
    if (sources.isEmpty) {
      throw const ParseFailure(ParseFailureCode.unavailable, '请先启用一个解析来源');
    }
    final watch = Stopwatch()..start();
    final pending = <(ParseProvider, String)>[];
    final attempts = <ParseAttempt>[];
    ParseFailure? lastFailure;
    // 先查完缓存再发起请求，避免另一来源命中缓存时仍把链接交给其他服务。
    for (final provider in sources) {
      if (!provider.supports(uri)) continue;
      final source = provider.source;
      final key = '${source.id}\u0000${source.version}\u0000$uri';
      final cached = _cache[key];
      if (!refresh && cached != null && cached.expires.isAfter(_clock())) {
        return ParseOutcome(cached.value, attempts: const [], fromCache: true);
      }
      _cache.remove(key);
      if (_busy.contains(source.id) ||
          (_nextStart[source.id]?.isAfter(_clock()) ?? false)) {
        lastFailure = const ParseFailure(
          ParseFailureCode.rateLimited,
          '请求频繁，请稍后再试',
        );
        attempts.add(
          ParseAttempt(
            providerId: source.id,
            elapsed: Duration.zero,
            failure: ParseFailureCode.rateLimited,
          ),
        );
        continue;
      }
      pending.add((provider, key));
    }
    if (pending.isEmpty) {
      throw lastFailure ??
          const ParseFailure(ParseFailureCode.unsupported, '所选来源暂不支持此链接');
    }

    // 各请求独立取消。即使某个实现不理会取消，也要及时回收它的占用且丢弃迟到结果。
    final won = Completer<void>();
    final stop = Future.any([won.future, cancellation.signal])
        .then<ParseResult?>((_) => null);
    ParseResult? winner;
    Future<void> attempt(ParseProvider provider, String key) async {
      if (cancellation.isCancelled) return;
      final remaining = budget - watch.elapsed;
      if (remaining <= Duration.zero) {
        lastFailure = timeout;
        return;
      }
      final limit = remaining < const Duration(seconds: 25)
          ? remaining
          : const Duration(seconds: 25);
      final source = provider.source;
      _busy.add(source.id);
      _nextStart[source.id] = _clock().add(source.interval);
      final current = ToolboxCancellation();
      final attemptWatch = Stopwatch()..start();
      try {
        onAttempt?.call(source.id);
        if (cancellation.isCancelled) return;
        final result = await Future.any<ParseResult?>([
          provider.resolve(uri, current),
          stop,
        ]).timeout(limit, onTimeout: () => throw timeout);
        if (result == null || cancellation.isCancelled || won.isCompleted) return;
        if (result.resources.isEmpty || result.providerId != source.id) {
          throw const ParseFailure(ParseFailureCode.provider, '解析结果不完整');
        }
        winner = result;
        won.complete();
        attempts.add(
          ParseAttempt(providerId: source.id, elapsed: attemptWatch.elapsed),
        );
        statuses[source.id] = SourceStatus(_clock(), true, attemptWatch.elapsed);
        _cache[key] = (
          expires: _clock().add(const Duration(minutes: 2)),
          value: result,
        );
      } catch (error, stack) {
        if (cancellation.isCancelled || won.isCompleted) return;
        campusLog(
          '[ShortVideo] action=source source=${source.id} errorType=${error.runtimeType}\n$stack',
        );
        final failure = error is ParseFailure
            ? error
            : const ParseFailure(ParseFailureCode.provider, '来源解析失败');
        lastFailure = failure;
        if (failure.retryAfter case final retry?) {
          _nextStart[source.id] = _clock().add(retry);
        }
        attempts.add(
          ParseAttempt(
            providerId: source.id,
            elapsed: attemptWatch.elapsed,
            failure: failure.code,
          ),
        );
        statuses[source.id] = SourceStatus(_clock(), false, attemptWatch.elapsed);
      } finally {
        current.cancel();
        _busy.remove(source.id);
      }
    }

    await Future.wait([
      for (final (provider, key) in pending) attempt(provider, key),
    ]);
    if (cancellation.isCancelled) throw cancelled;
    if (winner case final value?) return ParseOutcome(value, attempts: attempts);
    throw lastFailure ??
        const ParseFailure(ParseFailureCode.unavailable, '暂时没有可用来源');
  }

  void clearCache() => _cache.clear();
  void close() {
    for (final provider in providers.values) {
      provider.close();
    }
    _cache.clear();
  }
}
