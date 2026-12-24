import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_catalog.dart'
    show AnimeCatalogFailure, AnimeGatewayError;
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/manga_remote_models.dart'
    show validMangaDnsHost, validMangaHttpAuthority;

export 'package:superxd/domain/anime_catalog.dart'
    show AnimeCatalogFailure, AnimeGatewayError;

/// 每次访问上游前调用，可直接返回 NetworkPolicy.allows 的结果。
/// 只有明确返回 true 才放行。命中本机缓存不触发联网。
typedef AnimeBeforeRequest = FutureOr<bool> Function();

/// 原始网络异常可能包含请求路径、带签名的地址或响应正文，跨层只传分类。
final class AnimeGatewayException extends AnimeCatalogFailure {
  const AnimeGatewayException(super.code, {super.statusCode, super.retryAfter});

  @override
  String toString() => 'AnimeGatewayException(${code.name}, $statusCode)';
}

/// 取消与策略检查并行等待。取消后，即使策略迟到并放行也不能发出请求。
Future<void> checkAnimeAccess(
  AnimeBeforeRequest guard,
  Future<void> cancel,
  Duration timeout,
) async {
  final bool? allowed;
  try {
    allowed = await Future.any<bool?>([
      Future<bool>.sync(guard),
      cancel.then<bool?>((_) => null),
    ]).timeout(timeout);
  } catch (error, stack) {
    final code = error is TimeoutException
        ? AnimeGatewayError.timeout
        : AnimeGatewayError.denied;
    Error.throwWithStackTrace(AnimeGatewayException(code), stack);
  }
  if (allowed == null) {
    throw const AnimeGatewayException(AnimeGatewayError.cancelled);
  }
  if (!allowed) throw const AnimeGatewayException(AnimeGatewayError.denied);
}

/// 先查原文，拒绝 Uri 可能规范化掉的反斜线、空用户与异常端口。
Uri? animePublicUri(String raw) {
  if (raw.length > 8192 ||
      raw.contains(RegExp(r'[\x00-\x20\x7f\\]')) ||
      !validMangaHttpAuthority(raw)) {
    return null;
  }
  final uri = Uri.tryParse(raw);
  return uri != null && animePublicHttps(uri) ? uri : null;
}

/// [人工决策-2026-12-23 19:05:06] 仅放行公网 HTTPS。这里只做地址校验，
/// 连接时仍由 CampusHttp.publicOnly 根据实际对端拦截解析到内网的域名。
bool animePublicHttps(Uri uri) {
  try {
    if (!uri.isScheme('https') ||
        !uri.hasAuthority ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.toString().length > 8192) {
      return false;
    }
    final host = uri.host;
    if (host.isEmpty || host.contains('%')) return false;
    final address = InternetAddress.tryParse(host);
    if (address != null) return campusPublicAddress(address);
    if (!host.contains('.') || !validMangaDnsHost(host)) return false;
    return !const {
      'localhost',
      'local',
      'localdomain',
      'internal',
      'lan',
      'home',
      'arpa',
    }.contains(host.split('.').last);
  } on FormatException {
    return false;
  }
}

/// 注入的传输不一定像 IOClient 一样统一将响应头转为小写。
String? animeHeader(Map<String, String> headers, String name) {
  final value = headers[name];
  if (value != null) return value;
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == name) return entry.value;
  }
  return null;
}

/// Retry-After 支持秒数和 HTTP 日期，缺失、畸形或溢出时留给上层决定。
Duration? animeRetryAfter(String? value) {
  if (value == null || value.length > 128) return null;
  final trimmed = value.trim();
  if (RegExp(r'^[0-9]+$').hasMatch(trimmed)) {
    final seconds = int.tryParse(trimmed);
    if (seconds == null ||
        seconds > 0x7fffffffffffffff ~/ Duration.microsecondsPerSecond) {
      return null;
    }
    return Duration(seconds: seconds);
  }
  try {
    final remaining = HttpDate.parse(trimmed)
        .difference(DateTime.now().toUtc());
    return remaining.isNegative ? Duration.zero : remaining;
  } on Exception {
    return null;
  }
}

/// Bangumi、图搜与弹幕共用。每个请求独立持有取消信号，完成后及时解除引用。
final class AnimeGatewayHttp {
  AnimeGatewayHttp(String module, {http.Client? client, this.onBeforeRequest})
    : _http = client == null
          ? CampusHttp.publicOnly(module)
          : CampusHttp(module, client: client);

  final CampusHttp _http;
  final AnimeBeforeRequest? onBeforeRequest;
  final _pending = <Completer<void>>{};
  final _automatic = <Completer<void>>{};
  var _generation = 0;
  bool _closed = false;

  int get generation => _generation;

  void checkGeneration(int generation) {
    if (_closed || generation != _generation) {
      throw const AnimeGatewayException(AnimeGatewayError.cancelled);
    }
  }

  void cancelPending() {
    _generation++;
    for (final request in _pending) {
      if (!request.isCompleted) request.complete();
    }
    _pending.clear();
  }

  void cancelAutomatic() {
    for (final request in _automatic) {
      if (!request.isCompleted) request.complete();
    }
    _automatic.clear();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    cancelPending();
    _http.close();
  }

  /// [action] 只传固定动作名。禁止自动跳转，防止把凭据转交其他主机。
  Future<String> send(
    String method,
    Uri uri, {
    required String action,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
    Future<void>? cancel,
    bool Function()? allowed,
    Duration timeout = const Duration(seconds: 15),
    int limit = 4 << 20,
  }) async {
    final start = generation;
    checkGeneration(start);
    if (!animePublicHttps(uri)) {
      throw const AnimeGatewayException(AnimeGatewayError.invalidInput);
    }
    final stop = Completer<void>();
    _pending.add(stop);
    if (allowed != null) _automatic.add(stop);
    void checkCancelled() {
      checkGeneration(start);
      if (stop.isCompleted) {
        throw const AnimeGatewayException(AnimeGatewayError.cancelled);
      }
    }

    final elapsed = Stopwatch()..start();
    try {
      if (cancel != null) {
        _forwardCancel(cancel, stop);
        // 解码、排队或上一页结束时可能已取消，不得再创建网络请求。
        await Future<void>.value();
        checkCancelled();
      }
      final guard = onBeforeRequest;
      if (guard != null) {
        await checkAnimeAccess(guard, stop.future, timeout);
        checkCancelled();
      }
      if (allowed != null) {
        await checkAnimeAccess(allowed, stop.future, timeout - elapsed.elapsed);
        checkCancelled();
      }
      final remaining = timeout - elapsed.elapsed;
      if (remaining <= Duration.zero) {
        throw const AnimeGatewayException(AnimeGatewayError.timeout);
      }

      // 先验响应头。即使限流页声明了超大正文，也保留状态和冷却时间。
      final bytes = BytesBuilder(copy: false);
      final response = await _http.sendStream(
        method,
        uri,
        timeout: remaining,
        limit: limit,
        cancel: stop.future,
        logUri: Uri(path: '/$action'),
        headers: headers,
        body: body,
        bodyBytes: bodyBytes,
        followRedirects: false,
        onHeaders: (head) => head.statusCode >= 200 && head.statusCode < 300
            ? CampusHttpStreamDecision.accept
            : CampusHttpStreamDecision.reject,
        onChunk: bytes.add,
      );
      checkCancelled();
      if (response.decision == CampusHttpStreamDecision.reject) {
        final head = response.head;
        throw AnimeGatewayException(
          switch (head.statusCode) {
            429 => AnimeGatewayError.rateLimited,
            402 => AnimeGatewayError.quotaExceeded,
            _ => AnimeGatewayError.http,
          },
          statusCode: head.statusCode,
          retryAfter: animeRetryAfter(animeHeader(head.headers, 'retry-after')),
        );
      }
      return utf8.decode(bytes.takeBytes());
    } on AnimeGatewayException {
      checkCancelled();
      rethrow;
    } catch (error, stack) {
      checkCancelled();
      final code = switch (error) {
        http.RequestAbortedException() => AnimeGatewayError.cancelled,
        CampusHttpPrivateAddress() => AnimeGatewayError.denied,
        CampusHttpTooLarge() => AnimeGatewayError.tooLarge,
        TimeoutException() => AnimeGatewayError.timeout,
        FormatException() => AnimeGatewayError.invalidResponse,
        _ => AnimeGatewayError.network,
      };
      Error.throwWithStackTrace(AnimeGatewayException(code), stack);
    } finally {
      _pending.remove(stop);
      _automatic.remove(stop);
      if (!stop.isCompleted) stop.complete();
    }
  }

  // 延迟完成的信号只保留通知器，不引用已经结束的传输或响应体。
  static void _forwardCancel(Future<void> cancel, Completer<void> stop) {
    void abort() {
      if (!stop.isCompleted) stop.complete();
    }

    unawaited(cancel.then((_) => abort(), onError: (Object _) => abort()));
  }
}

/// LRU 同时限制条数和总权重。命中只更新淘汰次序，不延长数据的有效期。
final class AnimeTtlCache<K, V> {
  AnimeTtlCache({
    required this.capacity,
    required this.ttl,
    required this.maxWeight,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final int capacity;
  final Duration ttl;
  final int maxWeight;
  final DateTime Function() _now;
  final _entries = <K, ({V value, DateTime expires, int weight})>{};
  int _weight = 0;

  V? get(K key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    if (!_now().isBefore(entry.expires)) {
      _weight -= entry.weight;
      return null;
    }
    _entries[key] = entry;
    return entry.value;
  }

  void put(K key, V value, {required int weight}) {
    _weight -= _entries.remove(key)?.weight ?? 0;
    if (capacity <= 0 ||
        weight < 0 ||
        weight > maxWeight ||
        ttl <= Duration.zero) {
      return;
    }
    while (_entries.length >= capacity || _weight > maxWeight - weight) {
      _weight -= _entries.remove(_entries.keys.first)!.weight;
    }
    _entries[key] = (value: value, expires: _now().add(ttl), weight: weight);
    _weight += weight;
  }

  void clear() {
    _entries.clear();
    _weight = 0;
  }
}
