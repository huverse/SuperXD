import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_catalog.dart'
    show AnimeCatalogFailure, AnimeGatewayError;
import 'package:superxd/domain/anime_kazumi_rule.dart'
    show AnimeKazumiRule, animeIsCaptchaPage;
import 'package:superxd/domain/anime_media_resolve.dart' show campusPublicUrl;
import 'package:superxd/domain/anime_rule_origins.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/endpoint_route.dart';

export 'package:superxd/domain/anime_catalog.dart'
    show AnimeCatalogFailure, AnimeGatewayError;

/// 每次访问上游前调用，可直接返回 NetworkPolicy.allows 的结果。
/// 只有明确返回 true 才放行。命中本机缓存不触发联网。
typedef AnimeBeforeRequest = FutureOr<bool> Function();

/// 原始网络异常可能包含请求路径、带签名的地址或响应正文，跨层只传分类。
final class AnimeGatewayException extends AnimeCatalogFailure {
  const AnimeGatewayException(
    super.code, {
    super.statusCode,
    super.retryAfter,
    this.requiresVerification = false,
    EndpointFailureClass? failureClass,
  }) : _cause = failureClass;

  final bool requiresVerification;
  final EndpointFailureClass? _cause;

  // 展示分类保持兼容。只有已确认的传输失败和临时 HTTP 状态可重放公开读取。
  EndpointFailureClass get failureClass => _cause ?? switch (code) {
    AnimeGatewayError.cancelled => EndpointFailureClass.cancelled,
    AnimeGatewayError.denied || AnimeGatewayError.invalidInput => EndpointFailureClass.policyDenied,
    AnimeGatewayError.rateLimited => EndpointFailureClass.rateLimited,
    _ when requiresVerification => EndpointFailureClass.challengeRequired,
    AnimeGatewayError.tooLarge || AnimeGatewayError.invalidResponse => EndpointFailureClass.corruptContent,
    AnimeGatewayError.http => switch (statusCode) {
      401 || 403 => EndpointFailureClass.authRejected,
      404 => EndpointFailureClass.notFound,
      408 || 500 || 502 || 503 || 504 => EndpointFailureClass.serverTransient,
      _ => EndpointFailureClass.httpRejected,
    },
    _ => EndpointFailureClass.httpRejected,
  };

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
    Error.throwWithStackTrace(AnimeGatewayException(code, failureClass: error is TimeoutException
        ? EndpointFailureClass.localQueueExhausted : EndpointFailureClass.policyDenied), stack);
  }
  if (allowed == null) {
    throw const AnimeGatewayException(AnimeGatewayError.cancelled);
  }
  if (!allowed) throw const AnimeGatewayException(AnimeGatewayError.denied);
}

/// [人工决策-2026-12-24 17:20:00] 旧番源和动态 CDN 支持公网 HTTP 与非默认端口。
/// 与原生观察桥共用地址校验。CampusHttp.publicOnly 直连时另查实际对端。
Uri? animePublicUri(String raw, {bool allowHttp = false}) {
  final target = campusPublicUrl(raw, allowHttpMedia: allowHttp);
  return target == null || target.hasFragment ? null : target;
}

bool animePublicHttps(Uri uri) => uri.isScheme('https') && animePublicHttp(uri);

/// 播放页可能依赖锚点路由，实际取流时由媒体网关移除。
Uri? animePublicMediaUri(String raw) => campusPublicUrl(raw);

bool animePublicHttp(Uri uri) =>
    !uri.hasFragment && campusPublicUrl(uri.toString()) != null;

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

// [人工决策-2026-12-24 17:20:00] 规则使用浏览器默认头，手动验证后使用与 Cookie 配对的真实 UA。
const animeBrowserUserAgent =
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Mobile Safari/537.36';
const animeBrowserLanguage = 'zh-CN,zh;q=0.9,en;q=0.7';
final _unsafeHeader = RegExp(r'[^\x20-\x7e]');

Map<String, String> animeBrowserHeaders(AnimeKazumiRule rule, Uri target) {
  final agent = rule.userAgent.trim();
  final base = animePublicMediaUri(rule.baseUrl.trim());
  final referer = animePublicMediaUri(rule.referer.trim())?.removeFragment();
  final home = base == null || base.hasQuery
      ? base?.origin ?? target.origin
      : base.removeFragment().toString().replaceFirst(RegExp(r'/+$'), '');
  return {
    'user-agent':
        agent.isNotEmpty &&
            agent.length <= 512 &&
            !_unsafeHeader.hasMatch(agent)
        ? agent
        : animeBrowserUserAgent,
    'accept-language': animeBrowserLanguage,
    'referer': referer?.toString() ?? '$home/',
  };
}

/// 验证会话仅保留在工作区内存，精确匹配番源、协议、主机和端口。跳到其他站点不能沿用。
final class AnimeSourceCookieJar {
  AnimeSourceCookieJar({DateTime Function()? now})
    : _sessions = AnimeTtlCache(
        capacity: 128,
        ttl: const Duration(hours: 2),
        maxWeight: 512 << 10,
        now: now,
      );

  final AnimeTtlCache<(String, String, String?), Map<String, String>> _sessions;

  // [人工决策-2026-12-24 17:20:00] API 规则声明的 Cookie 仅用于原站原阶段。
  // 不写入规则库，不交给网页与媒体，用户手动验证的新会话优先。
  void rememberRule(String id, AnimeKazumiRule rule) {
    void remember(String action, String? origin, Map<String, Object?> headers) {
      if (origin == null) return;
      final fields = headers.entries.where((e) => e.key.toLowerCase() == 'cookie');
      if (fields.length != 1) return;
      final value = fields.single.value;
      if (value is! String || value.length > 8192 || !value.contains('=') || _unsafeHeader.hasMatch(value)) return;
      _sessions.put((id, origin, action), Map.unmodifiable({'cookie': value}), weight: value.length);
    }

    if (rule.searchMode == 'api') {
      remember('anime/search', animeRuleSearchOrigin(rule), rule.searchApiConfig.request.headers);
    }
    if (rule.chapterMode == 'api') {
      remember('anime/chapters', animeRuleChapterApiOrigin(rule), rule.chapterApiConfig.request.headers);
    }
  }

  bool save(
    String sourceId,
    Uri url, {
    required String cookie,
    required String userAgent,
  }) {
    if (sourceId.isEmpty ||
        !animePublicHttp(url) ||
        cookie.length > 8192 ||
        userAgent.length > 512 ||
        userAgent.trim().isEmpty ||
        _unsafeHeader.hasMatch(cookie) ||
        _unsafeHeader.hasMatch(userAgent)) {
      return false;
    }
    _sessions.put(
      (sourceId, url.origin, null),
      Map.unmodifiable({
        if (cookie.trim().isNotEmpty) 'cookie': cookie,
        'user-agent': userAgent,
      }),
      weight: cookie.length + userAgent.length,
    );
    return true;
  }

  Map<String, String> headersFor(String sourceId, Uri url, {String? action}) {
    if (!animePublicHttp(url.removeFragment())) return const {};
    final session = _sessions.get((sourceId, url.origin, null));
    if (session != null || action == null) return session ?? const {};
    return _sessions.get((sourceId, url.origin, action)) ?? const {};
  }

  void clearSource(String id) => _sessions.removeWhere((key) => key.$1 == id);
  void clear() => _sessions.clear();
}

bool animeChallengeHeader(Map<String, String> headers) =>
    animeHeader(headers, 'cf-mitigated')?.toLowerCase() == 'challenge';

/// 只识别验证页，不执行规则中的验证码脚本，不解析或回传页面凭据。
bool animeRequiresVerification(
  int status,
  Map<String, String> headers,
  String body,
) {
  if (animeChallengeHeader(headers)) return true;
  if (status != 200 && !_restrictedStatus.contains(status)) return false;
  final preview = body.substring(0, body.length.clamp(0, 64 << 10)).trimLeft();
  final html =
      preview.startsWith('<') ||
      (animeHeader(
            headers,
            'content-type',
          )?.toLowerCase().contains('text/html') ??
          false);
  if (status == 403 && (html || preview.isEmpty)) return true;
  if (status == 200 && !html) return false;
  return animeIsCaptchaPage(preview) ||
      status != 200 &&
          (preview.toLowerCase().contains('captcha') || preview.contains('验证码'));
}

const _restrictedStatus = {403, 429, 503};
const animeRedirectStatuses = {301, 302, 303, 307, 308};
const _portableHeaders = {'accept', 'accept-language', 'user-agent'};

typedef AnimeHttpResponse = ({
  CampusHttpStreamHead head,
  String text,
  Duration? retryAfter,
});

/// 脚本和普通网关共用有界收包。重定向不收正文，验证页不超预算才解析。
/// 429 的冷却由响应头决定，正文超限或传输中断都不能清除已经收到的限流。
Future<AnimeHttpResponse> readAnimeResponse(
  CampusHttp client,
  String method,
  Uri uri, {
  required Duration timeout,
  required int limit,
  required Future<void> cancel,
  required Uri logUri,
  required Map<String, String> headers,
  String? body,
  List<int>? bodyBytes,
  bool forScript = false,
  Duration Function(Uri, Duration)? onRateLimit,
  void Function(CampusHttpStreamHead, Duration?)? onHeaders,
}) async {
  final bytes = BytesBuilder(copy: false);
  CampusHttpStreamHead? refusal;
  Duration? retryAfter;
  final CampusHttpStreamResult response;
  try {
    response = await client.sendStream(
      method,
      uri,
      timeout: timeout,
      limit: limit,
      cancel: cancel,
      logUri: logUri,
      headers: headers,
      body: body,
      bodyBytes: bodyBytes,
      onHeaders: (head) {
        final status = head.statusCode;
        retryAfter = animeRetryAfter(animeHeader(head.headers, 'retry-after'));
        onHeaders?.call(head, retryAfter);
        if (animeRedirectStatuses.contains(status)) {
          return CampusHttpStreamDecision.reject;
        }
        if (status == 429) {
          // 收到头就阻止同主机的并发请求抢跑，不等验证页读完。
          if (onRateLimit != null) {
            retryAfter = onRateLimit(uri, retryAfter ?? const Duration(seconds: 30));
          }
        }
        // 等待验证正文期间发生断流或超限，不能覆盖已知拒绝并误触发换线。
        if (status == 429 || !forScript && (status == 403 || status == 401 || animeChallengeHeader(head.headers))) {
          refusal = head;
        }
        if (forScript && status != 429 || status >= 200 && status < 300) {
          return CampusHttpStreamDecision.accept;
        }
        return _restrictedStatus.contains(status) && (head.contentLength ?? 0) <= limit
            ? CampusHttpStreamDecision.accept
            : CampusHttpStreamDecision.reject;
      },
      onChunk: bytes.add,
    );
  } on Exception catch (error) {
    final head = refusal;
    if (head == null || error is http.RequestAbortedException) rethrow;
    return (head: head, text: '', retryAfter: retryAfter);
  }
  final head = response.head;
  final ok = head.statusCode >= 200 && head.statusCode < 300;
  return (
    head: head,
    text: utf8.decode(bytes.takeBytes(), allowMalformed: forScript || !ok),
    retryAfter: retryAfter,
  );
}

Uri? resolveAnimeRedirect(Uri from, String? location, bool allowHttp) {
  if (location == null ||
      location.isEmpty ||
      location.length > 8192 ||
      location.contains(RegExp(r'[\x00-\x20\x7f\\]'))) {
    return null;
  }
  try {
    final relative = Uri.parse(location);
    final raw = relative.hasScheme
        ? location
        : relative.hasAuthority
        ? '${from.scheme}:$location'
        : from.resolveUri(relative).toString();
    return campusPublicUrl(raw, allowHttpMedia: allowHttp)?.removeFragment();
  } on FormatException {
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

  /// [action] 只传固定动作名。跨站仅保留公开浏览器头，重新匹配该站点的验证会话。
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
    bool allowHttp = false,
    bool followRedirects = true,
    Map<String, String> Function(Uri target, String method)? beforeSend,
    void Function(Uri target)? onResponseUri,
    void Function(String body)? onRestrictedBody,
    Duration Function(Uri, Duration)? onRateLimit,
    void Function(CampusHttpStreamHead, Duration?)? onHeaders,
  }) async {
    final start = generation;
    checkGeneration(start);
    if (allowHttp ? !animePublicHttp(uri) : !animePublicHttps(uri)) {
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
      // [人工决策-2026-12-24 17:20:00] 允许站点与目录跳转。由网关逐跳跟随，
      // 使请求窗口、实际对端检查以及不同来源的凭据隔离在重定向后仍然有效。
      final visited = <(String, Uri)>{};
      while (true) {
        final guard = onBeforeRequest;
        for (final check in [guard, allowed]) {
          if (check == null) continue;
          await checkAnimeAccess(check, stop.future, timeout - elapsed.elapsed);
          checkCancelled();
        }
        final remaining = timeout - elapsed.elapsed;
        if (remaining <= Duration.zero) {
          throw const AnimeGatewayException(AnimeGatewayError.timeout,
              failureClass: EndpointFailureClass.localQueueExhausted);
        }
        if (visited.length > 5 || !visited.add((method, uri))) {
          throw const AnimeGatewayException(AnimeGatewayError.http);
        }
        final response = await readAnimeResponse(
          _http,
          method,
          uri,
          timeout: remaining,
          limit: limit,
          cancel: stop.future,
          logUri: Uri(path: '/$action'),
          headers: {...headers, ...?beforeSend?.call(uri, method)},
          body: body,
          bodyBytes: bodyBytes,
          onRateLimit: onRateLimit,
          onHeaders: onHeaders,
        );
        checkCancelled();
        final head = response.head;
        final status = head.statusCode;
        if (followRedirects && animeRedirectStatuses.contains(status) && !animeChallengeHeader(head.headers)) {
          final next = resolveAnimeRedirect(
            uri,
            animeHeader(head.headers, 'location'),
            allowHttp,
          );
          if (next == null) {
            throw AnimeGatewayException(
              AnimeGatewayError.denied,
              statusCode: status,
            );
          }
          if (status == 303 ||
              method == 'POST' && (status == 301 || status == 302)) {
            method = 'GET';
            body = null;
            bodyBytes = null;
            headers = {...headers}
              ..removeWhere((k, _) => k.toLowerCase().startsWith('content-'));
          }
          if (next.origin != uri.origin) {
            // 307/308 保留方法和正文，不向跨站点重放用户提交的内容。
            if (method != 'GET' && method != 'HEAD' ||
                body != null ||
                bodyBytes != null) {
              throw AnimeGatewayException(
                AnimeGatewayError.denied,
                statusCode: status,
              );
            }
            headers = {...headers}
              ..removeWhere(
                (k, _) => !_portableHeaders.contains(k.toLowerCase()),
              );
          }
          uri = next;
          continue;
        }
        onResponseUri?.call(uri);
        final ok = status >= 200 && status < 300;
        final text = response.text;
        final challenge = animeRequiresVerification(status, head.headers, text);
        if (!ok || challenge) {
          if (!challenge &&
              _restrictedStatus.contains(status) &&
              text.isNotEmpty) {
            onRestrictedBody?.call(text);
          }
          throw AnimeGatewayException(
            switch (status) {
              429 => AnimeGatewayError.rateLimited,
              402 => AnimeGatewayError.quotaExceeded,
              _ => AnimeGatewayError.http,
            },
            statusCode: status,
            // 旧规则把无正文的 403 也交给用户核验。目录测速在没有验证证据时只记拒绝访问。
            failureClass: status == 403 && text.trim().isEmpty && !animeChallengeHeader(head.headers)
                ? EndpointFailureClass.authRejected : null,
            requiresVerification: challenge,
            retryAfter: response.retryAfter,
          );
        }
        return text;
      }
    } on AnimeGatewayException {
      checkCancelled();
      rethrow;
    } catch (error, stack) {
      checkCancelled();
      final code = switch (error) {
        http.RequestAbortedException() => AnimeGatewayError.cancelled,
        CampusHttpPrivateAddress() => AnimeGatewayError.network,
        CampusHttpTooLarge() => AnimeGatewayError.tooLarge,
        TimeoutException() => AnimeGatewayError.timeout,
        FormatException() => AnimeGatewayError.invalidResponse,
        _ => AnimeGatewayError.network,
      };
      final cause = switch (error) {
        CampusHttpPrivateAddress() => EndpointFailureClass.privateHostDenied,
        TimeoutException() => EndpointFailureClass.timeout,
        http.RequestAbortedException() => EndpointFailureClass.cancelled,
        SocketException() || TlsException() || HttpException() ||
          http.ClientException() => EndpointFailureClass.transportError,
        _ => null,
      };
      Error.throwWithStackTrace(AnimeGatewayException(code, failureClass: cause), stack);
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

  void put(K key, V value, {required int weight, DateTime? retainFrom}) {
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
    final now = _now();
    final start = retainFrom != null && retainFrom.isAfter(now) ? retainFrom : now;
    _entries[key] = (value: value, expires: start.add(ttl), weight: weight);
    _weight += weight;
  }

  void removeWhere(bool Function(K key) test) {
    _entries.removeWhere((key, item) {
      if (!test(key)) return false;
      _weight -= item.weight;
      return true;
    });
  }

  void clear() {
    _entries.clear();
    _weight = 0;
  }
}
