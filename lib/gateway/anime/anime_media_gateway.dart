import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart' show AnimeSidecarKind;
import 'package:superxd/domain/anime_subtitle_parser.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_media_playlist.dart';

/// url 只交给播放器。换源或退出时用 leaseId 撤销整棵资源树。
final class AnimeMediaLease {
  AnimeMediaLease._(this.leaseId, this.url, this.generation);
  final String leaseId;
  final Uri url;
  final int generation;

  // 仅在直连首个媒体实际返回清单并完成本地化后才交给播放器。复用同一授权和资源树。
  Uri? _detectedPlaylist;
  Uri? get detectedPlaylist => _detectedPlaylist;

  // 只给用户查看最近一次媒体请求，永不保存地址、参数、凭据或正文。
  ({String stage, int? status, String host})? _lastRequest;
  ({String stage, int? status, String host})? get lastRequest => _lastRequest;
}

/// [人工决策-2026-12-24 17:20:00] 媒体逐跳校验公网 HTTP(S)，播放器可用动态 CDN。
/// 片源撤权和代次隔离照旧，扩展的主机与路径限制仍用于附属文件。
/// 本机入口只认识宿主登记的资源编号，不接受播放器传入任意上游地址。
final class AnimeMediaGateway {
  AnimeMediaGateway({
    http.Client? client,
    this.onBeforeRequest,
    this.isGenerationCurrent,
    this.cookieJar,
  }) : _http = client == null
           ? CampusHttp.publicOnly('animeMedia')
           : CampusHttp('animeMedia', client: client);

  final AnimeBeforeRequest? onBeforeRequest;
  final bool Function(int generation)? isGenerationCurrent;
  final AnimeSourceCookieJar? cookieJar;
  final CampusHttp _http;
  final _leases = <String, _Lease>{};
  final _random = Random.secure();
  late final _token = _newId();
  Future<HttpServer>? _server;
  Future<void>? _closing;
  final _active = <_Transfer>{};

  static const _maxLeases = 8;
  static const _maxRequests = 64;
  static const _manifestLimit = 2 << 20;
  static const _streamLimit = 32 << 30;
  static const _timeout = Duration(seconds: 15);
  static const _streamTimeout = Duration(hours: 3);
  static const _redirects = {301, 302, 303, 307, 308};

  String _newId() => base64Url
      .encode(List.generate(16, (_) => _random.nextInt(256)))
      .replaceAll('=', '');

  /// WebView 已取回的非 GET 清单经 [body] 提供，始终以 [url] 解析相对引用。
  Future<AnimeMediaLease> registerHls(
    Uri url, {
    required Set<String> allowedHosts,
    required int generation,
    Map<String, String> headers = const {},
    String? sourceId,
    String? body,
    bool filterAds = false,
    Future<void>? cancel,
    bool Function(Uri)? allowTarget,
    bool Function()? isAuthorized,
  }) => _register(
    (AnimeMediaKind.playlist, url.removeFragment()),
    allowedHosts,
    generation,
    headers,
    cancel,
    body,
    sourceId,
    filterAds,
    allowTarget,
    isAuthorized,
  );

  Future<AnimeMediaLease> registerStream(
    Uri url, {
    required Set<String> allowedHosts,
    required int generation,
    Map<String, String> headers = const {},
    String? sourceId,
    bool filterAds = false,
    Future<void>? cancel,
    bool Function(Uri)? allowTarget,
    bool Function()? isAuthorized,
  }) => _register(
    (AnimeMediaKind.stream, url.removeFragment()),
    allowedHosts,
    generation,
    headers,
    cancel,
    null,
    sourceId,
    filterAds,
    allowTarget,
    isAuthorized,
  );

  Future<AnimeMediaLease> _register(
    _Target root,
    Set<String> allowedHosts,
    int generation,
    Map<String, String> headers,
    Future<void>? cancel,
    String? body,
    String? sourceId,
    bool filterAds,
    bool Function(Uri)? allowTarget,
    bool Function()? isAuthorized,
  ) async {
    if (_closing != null) throw StateError('媒体网关已关闭');
    if (body != null &&
        (body.length > _manifestLimit ||
            utf8.encode(body).length > _manifestLimit)) {
      throw ArgumentError('清单过大');
    }
    if (allowedHosts.length > 128 || allowedHosts.any((s) => s.length > 253)) {
      throw ArgumentError('媒体主机名单超限');
    }
    final hosts = allowedHosts.map((s) => s.toLowerCase()).toSet();
    if (!animePublicHttp(root.$2)) {
      throw ArgumentError('媒体地址无效或未授权');
    }
    final outgoing = animeMediaHeaders(headers);
    final id = _newId();
    var revoked = false;
    if (cancel != null) {
      Future<void> revoke() {
        revoked = true;
        return releaseLease(id);
      }

      unawaited(cancel.then((_) => revoke(), onError: (Object _) => revoke()));
    }
    final server = await (_server ??= _bind());
    // bind 可能在同一轮微任务先完成。发布入口前让已排队的取消回调先撤权。
    if (cancel != null) await Future<void>.value();
    if (revoked ||
        _closing != null ||
        isAuthorized?.call() == false ||
        !(isGenerationCurrent?.call(generation) ?? true)) {
      throw StateError('媒体授权已失效');
    }
    for (final lease in _leases.values.toList()) {
      if (!_current(lease)) unawaited(releaseLease(lease.id));
    }
    if (_leases.length >= _maxLeases) throw StateError('播放租约已满');
    final base = Uri.http('127.0.0.1:${server.port}', '/$_token/$id/');
    final lease = _Lease(
      id,
      generation,
      base,
      hosts,
      outgoing,
      body,
      sourceId,
      filterAds,
      allowTarget,
      isAuthorized,
    );
    final local = lease.localize(root.$2, root.$1);
    lease.handle = AnimeMediaLease._(id, local, generation);
    _leases[id] = lease;
    return lease.handle;
  }

  Future<HttpServer> _bind() async {
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen(
        (request) => unawaited(_serve(request)),
        onError: (Object error, StackTrace stack) => campusLog(
          '[AnimeMedia] action=listen errorType=${error.runtimeType}\n$stack',
        ),
      );
      return server;
    } catch (_) {
      _server = null;
      rethrow;
    }
  }

  bool _current(_Lease lease) =>
      _closing == null &&
      _leases[lease.id] == lease &&
      (lease.isAuthorized?.call() ?? true) &&
      (isGenerationCurrent?.call(lease.generation) ?? true);

  void _check(_Lease lease, _Transfer transfer) {
    if (!_current(lease) ||
        transfer.aborted.isCompleted ||
        transfer.authorized?.call() == false) {
      throw const _Failure(502);
    }
  }

  /// 只给持有当前租约的组合根读取，附属资源不注册到回环地址表。沿用媒体逐跳校验，
  /// 同时检查本次请求的用途和自动联网权限。退出、关闭弹幕和撤权均可独立取消。
  Future<Uint8List> readSidecar(
    AnimeMediaLease media,
    Uri target,
    AnimeSidecarKind kind, {
    required bool Function() authorized,
    required Future<void> cancel,
  }) async {
    final lease = _leases[media.leaseId];
    if (lease == null ||
        !_current(lease) ||
        !lease.permitsSidecar(target) ||
        !authorized()) {
      throw const AnimeGatewayException(AnimeGatewayError.denied);
    }
    if (_active.length >= _maxRequests) {
      throw const AnimeGatewayException(AnimeGatewayError.rateLimited);
    }
    final transfer = _Transfer.sidecar(authorized);
    lease.active.add(transfer);
    _active.add(transfer);
    final cancellation = cancel.asStream().listen(
      (_) => transfer.abort(),
      onError: (Object _) => transfer.abort(),
    );
    var timedOut = false;
    final timer = Timer(_timeout, () {
      timedOut = true;
      transfer.abort();
    });
    try {
      // 调用方可能在入队前就已取消。
      await Future<void>.value();
      final (_, bytes) = await _fetch(
        lease,
        transfer,
        (AnimeMediaKind.stream, target),
        null,
        sidecar: kind,
      );
      _check(lease, transfer);
      return bytes;
    } catch (error, stack) {
      final code = switch (error) {
        _ when timedOut || error is TimeoutException =>
          AnimeGatewayError.timeout,
        _ when transfer.aborted.isCompleted || !_current(lease) =>
          AnimeGatewayError.cancelled,
        _ when !authorized() => AnimeGatewayError.denied,
        CampusHttpTooLarge() => AnimeGatewayError.tooLarge,
        AnimeGatewayException(:final code) => code,
        _Failure(status: 429) => AnimeGatewayError.rateLimited,
        _Failure() => AnimeGatewayError.invalidResponse,
        _ => AnimeGatewayError.network,
      };
      Error.throwWithStackTrace(AnimeGatewayException(code), stack);
    } finally {
      timer.cancel();
      lease.active.remove(transfer);
      _active.remove(transfer);
      transfer.done.complete();
      await cancellation.cancel();
    }
  }

  void cancelDeniedSidecars() {
    for (final lease in _leases.values) {
      for (final transfer in lease.active) {
        if (transfer.authorized case final authorized?
            when !_current(lease) || !authorized()) {
          transfer.abort();
        }
      }
    }
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    final transfer = _Transfer(response);
    // 读写中途断开时 done 可能先失败。收尾统一在 close 等待。
    response.done.ignore();
    _Lease? activeLease;
    try {
      response.headers.set('cache-control', 'no-store');
      response.headers.set('x-content-type-options', 'nosniff');
      final uri = request.uri;
      final parts = uri.pathSegments;
      if (parts.length != 3 ||
          parts.first != _token ||
          uri.hasQuery ||
          request.headers.value('host') !=
              '127.0.0.1:${request.connectionInfo?.localPort}') {
        throw const _Failure(403);
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        throw const _Failure(405);
      }
      final lease = _leases[parts[1]];
      if (lease == null) throw const _Failure(404);
      if (!_current(lease)) {
        unawaited(releaseLease(lease.id));
        throw const _Failure(404);
      }
      final target = lease.lookup(parts[2]);
      if (target == null || !animePublicHttp(target.$2)) {
        throw const _Failure(404);
      }
      if (_active.length >= _maxRequests) throw const _Failure(503);
      activeLease = lease;
      _active.add(transfer);
      lease.active.add(transfer);
      if (target.$1 == AnimeMediaKind.stream) {
        await _fetch(lease, transfer, target, request);
      } else {
        final bytes = await _load(lease, transfer, target);
        _check(lease, transfer);
        response.headers.contentType = target.$1 == AnimeMediaKind.key
            ? ContentType.binary
            : ContentType('application', 'vnd.apple.mpegurl');
        response.contentLength = bytes.length;
        if (request.method != 'HEAD') transfer.add(bytes);
      }
    } catch (error, stack) {
      if (error is! _Failure && !transfer.aborted.isCompleted) {
        campusLog(
          '[AnimeMedia] action=serve errorType=${error.runtimeType}\n$stack',
        );
      }
      if (transfer.sent) {
        // 已经发出响应头，不能再用错误码覆盖，更不能把中断包装成完整的分块响应。
        response.deadline = Duration.zero;
        await Future<void>.delayed(Duration.zero);
      } else {
        final failure = error is _Failure ? error : const _Failure(502);
        response.statusCode = failure.status;
        response.contentLength = 0;
        response.headers.removeAll('content-range');
        if (failure.retryAfter case final delay?) {
          response.headers.set('retry-after', delay.inSeconds);
        }
        if (failure.unsatisfied case final range?) {
          response.headers.set('content-range', range);
        }
      }
    } finally {
      try {
        response.deadline = _timeout;
        await response.close();
      } catch (error, stack) {
        if (!transfer.aborted.isCompleted) {
          campusLog(
            '[AnimeMedia] action=closeResponse errorType=${error.runtimeType}\n$stack',
          );
        }
      } finally {
        response.deadline = null;
        if (activeLease != null) {
          activeLease.active.remove(transfer);
          _active.remove(transfer);
        }
        transfer.done.complete();
      }
    }
  }

  Future<Uint8List> _load(
    _Lease lease,
    _Transfer transfer,
    _Target target,
  ) async {
    final cached = lease.cache.get(target);
    if (cached != null) return cached;
    if (lease.firstLiveSnapshot case final first? when target == first.target) {
      lease.firstLiveSnapshot = null;
      if (first.age.elapsed < const Duration(seconds: 5)) return first.bytes;
    }
    final body = target == lease.targets.first ? lease.body : null;
    final (url, bytes) = body == null
        ? await _fetch(lease, transfer, target, null)
        : (target.$2, Uint8List(0));
    _check(lease, transfer);
    if (target.$1 == AnimeMediaKind.key) {
      if (bytes.length != 16) throw const _Failure(502);
      lease.cache.put(target, bytes, weight: bytes.length);
      return bytes;
    }
    final playlist = lease.rewrite(body ?? utf8.decode(bytes), url, target);
    final data = utf8.encode(playlist.text);
    if (playlist.cacheable) lease.cache.put(target, data, weight: data.length);
    return data;
  }

  /// 仅清单、密钥和有界附属文件累加到内存。媒体正文直接背压写回本机播放器。
  Future<(Uri, Uint8List)> _fetch(
    _Lease lease,
    _Transfer transfer,
    _Target target,
    HttpRequest? player, {
    AnimeSidecarKind? sidecar,
  }) async {
    final range = player == null ? null : _range(player);
    final bytes = BytesBuilder(copy: false);
    final stream = player != null;
    final limit = switch (target.$1) {
      AnimeMediaKind.key => 16,
      AnimeMediaKind.playlist => _manifestLimit,
      AnimeMediaKind.stream => switch (sidecar) {
        AnimeSidecarKind.subtitle => AnimeSubtitleParser.maxBytes,
        AnimeSidecarKind.danmaku => AnimeDanmakuParser.maxBytes,
        null => _streamLimit,
      },
    };
    var url = target.$2;
    // 附属文件沿用离线下载的请求头边界。跨域后即使跳回，也不恢复原片源的 Referer。
    var forwardHeaders = true;
    final visited = <Uri>{};
    for (var hop = 0; hop <= 5; hop++) {
      if (!(sidecar == null
              ? animePublicHttp(url)
              : lease.permitsSidecar(url)) ||
          !visited.add(url)) {
        throw const _Failure(502);
      }
      _check(lease, transfer);
      if (sidecar != null && url.origin != lease.targets.first.$2.origin) {
        forwardHeaders = false;
      }
      if (onBeforeRequest case final authorize?) {
        await checkAnimeAccess(authorize, transfer.aborted.future, _timeout);
        _check(lease, transfer);
      }
      final stage = switch (target.$1) {
        AnimeMediaKind.playlist => '清单',
        AnimeMediaKind.key => '密钥',
        AnimeMediaKind.stream => lease.targets.first == target ? '视频流' : '分片',
      };
      void record(int? status) {
        if (sidecar == null) {
          lease.handle._lastRequest = (
            stage: stage,
            status: status,
            host: url.host,
          );
        }
      }

      final sourceId = lease.sourceId;
      final decoder = AnimeMediaDecoder(limit, (chunk) async {
        _check(lease, transfer);
        if (stream) {
          await transfer.write(chunk);
        } else {
          bytes.add(chunk);
        }
      });
      record(null);
      final result = await _http.sendStream(
        player?.method ?? 'GET',
        url,
        headers: {
          if (forwardHeaders)
            ...animeMediaTargetHeaders(
              lease.headers,
              lease.targets.first.$2,
              url,
              session: sourceId == null
                  ? const {}
                  : cookieJar?.headersFor(sourceId, url) ?? const {},
            ),
          'accept-encoding': 'identity',
          'range': ?range,
        },
        followRedirects: false,
        timeout: stream ? _streamTimeout : _timeout,
        idleTimeout: _timeout,
        // 压缩密钥有额外封装字节，解压后仍只允许 16 字节。
        limit: max(limit, 1024),
        logUri: Uri(path: '/anime/media/${sidecar?.name ?? target.$1.name}'),
        cancel: transfer.aborted.future,
        onHeaders: (head) {
          _check(lease, transfer);
          record(head.statusCode);
          if (head.statusCode != 200 && !(stream && head.statusCode == 206)) {
            return CampusHttpStreamDecision.reject;
          }
          decoder.encoding =
              animeHeader(
                head.headers,
                'content-encoding',
              )?.trim().toLowerCase() ??
              'identity';
          if (stream) {
            transfer.setHeaders(head, compressed: decoder.compressed);
            if (player.method == 'HEAD') return CampusHttpStreamDecision.reject;
          }
          return CampusHttpStreamDecision.accept;
        },
        onChunk: decoder.add,
      );
      _check(lease, transfer);
      final head = result.head;
      final status = head.statusCode;
      if (_redirects.contains(status)) {
        final location = animeHeader(head.headers, 'location');
        if (location == null || location.trim().isEmpty) {
          throw const _Failure(502);
        }
        url = url.resolve(location).removeFragment();
        continue;
      }
      if (status == 429) {
        throw _Failure(
          429,
          retryAfter: animeRetryAfter(animeHeader(head.headers, 'retry-after')),
        );
      }
      if (status == 416 && stream) {
        final value = animeHeader(head.headers, 'content-range') ?? '';
        throw _Failure(
          416,
          unsatisfied: RegExp(r'^bytes \*/\d+$').hasMatch(value) ? value : null,
        );
      }
      if (status != 200 && !(stream && status == 206)) {
        throw const _Failure(502);
      }
      if (player?.method != 'HEAD') {
        await decoder.finish();
        if (stream) {
          _check(lease, transfer);
          final manifest = transfer.manifest;
          if (manifest == null) {
            transfer.finish(decoder.received);
          } else {
            lease.handle._lastRequest = (
              stage: '清单',
              host: url.host,
              status: status,
            );
            final text = utf8.decode(manifest.takeBytes());
            final playlist = lease.rewrite(text, url, target);
            final data = utf8.encode(playlist.text);
            if (target == lease.targets.first) {
              lease.publishPlaylist(
                target.$2,
                data,
                cacheable: playlist.cacheable,
              );
            }
            transfer.response.contentLength = data.length;
            transfer.add(data);
          }
        }
      }
      if (sidecar != null &&
          !decoder.compressed &&
          head.contentLength != null &&
          head.contentLength != bytes.length) {
        throw const _Failure(502);
      }
      return (url, bytes.takeBytes());
    }
    throw const _Failure(502);
  }

  /// 先同步撤销授权和所有待处理调用，再等待每条本机响应收尾。
  Future<void> releaseLease(String leaseId) async {
    final lease = _leases.remove(leaseId);
    if (lease == null) return;
    lease.clear();
    for (final transfer in lease.active) {
      transfer.abort();
    }
    await Future.wait(lease.active.map((t) => t.done.future));
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    final pending = Future.wait([
      for (final id in _leases.keys.toList()) releaseLease(id),
      for (final transfer in _active) transfer.done.future,
    ]);
    try {
      final server = await _server;
      await server?.close(force: true);
    } finally {
      _http.close();
      await pending;
    }
  }
}

/// [人工决策-2026-12-24 17:20:00] 播放和下载共用浏览器媒体头，禁止播放器注入头。
Map<String, String> animeMediaHeaders(Map<String, String> headers) {
  final result = <String, String>{};
  for (final entry in headers.entries) {
    final name = entry.key.toLowerCase();
    final value = entry.value;
    if (!const {'user-agent', 'referer', 'origin', 'cookie'}.contains(name) ||
        result.containsKey(name) ||
        value.isEmpty ||
        value.length > 8192 ||
        value.codeUnits.any((n) => n < 32 || n > 126)) {
      throw ArgumentError('不支持的媒体请求头');
    }
    if (name == 'referer' || name == 'origin') {
      final uri = animePublicMediaUri(value);
      if (uri == null ||
          name == 'origin' &&
              (uri.hasQuery || uri.path != '' && uri.path != '/')) {
        throw ArgumentError('媒体来源地址无效');
      }
      result[name] = name == 'origin' ? uri.origin : value;
    } else {
      result[name] = value;
    }
  }
  return result;
}

/// WebView 的 Cookie 绑定实际媒体源。跨域不向下游泄露 Cookie 和防盗链参数。
Map<String, String> animeMediaTargetHeaders(
  Map<String, String> headers,
  Uri source,
  Uri target, {
  Map<String, String> session = const {},
}) {
  final same = source.origin == target.origin;
  final ref = headers['referer'];
  final stripQuery =
      ref != null &&
      ref.contains('?') &&
      (!same || Uri.parse(ref).origin != target.origin);
  // 观察桥刚取得的 Cookie 与 UA 优先。跨域时只用目标站自己的验证会话。
  final useSession =
      session.isNotEmpty && (!same || !headers.containsKey('cookie'));
  if (same && !stripQuery && !useSession) return headers;
  return {
    for (final entry in headers.entries)
      if (same || entry.key != 'cookie')
        entry.key: stripQuery && entry.key == 'referer'
            ? entry.value.split('?').first
            : entry.value,
    if (useSession) ...session,
  };
}

typedef _Target = (AnimeMediaKind, Uri);

final class _Lease {
  _Lease(
    this.id,
    this.generation,
    this.base,
    this.hosts,
    this.headers,
    this.body,
    this.sourceId,
    this.filterAds,
    this.allowTarget,
    this.isAuthorized,
  );
  final String id;
  final int generation;
  final Uri base;
  final Set<String> hosts;
  final Map<String, String> headers;
  final String? body;
  final String? sourceId;
  final bool filterAds;
  late final AnimeMediaLease handle;
  final bool Function(Uri)? allowTarget;
  final bool Function()? isAuthorized;

  bool permitsSidecar(Uri url) =>
      animePublicHttp(url) &&
      hosts.contains(url.host) &&
      (allowTarget?.call(url) ?? true);

  final active = <_Transfer>{};
  final targets = <_Target>[];
  final _names = <_Target, String>{};
  final cache = AnimeTtlCache<_Target, Uint8List>(
    capacity: 64,
    maxWeight: 8 << 20,
    ttl: const Duration(minutes: 2),
  );
  int _urlSize = 0;

  // 保留播放器识别格式所需的扩展名。资源表到顶后整份拒绝，不挤掉已发放的分片。
  static final _extension = RegExp(
    r'\.(?:mp4|m4s|mp3|aac|m4a|webm|mkv|flv|ts|vtt|ac3|mov)$',
    caseSensitive: false,
  );

  Uri localize(Uri uri, AnimeMediaKind kind) {
    final url = uri.removeFragment();
    if (!animePublicHttp(url)) throw const _Failure(502);
    final target = (kind, url);
    final name = _names.putIfAbsent(target, () {
      final size = url.toString().length;
      if (targets.length >= 32768 || _urlSize + size > 8 << 20) {
        throw const _Failure(502);
      }
      _urlSize += size;
      final extension = switch (kind) {
        AnimeMediaKind.playlist => '.m3u8',
        AnimeMediaKind.key => '.key',
        AnimeMediaKind.stream => _extension.firstMatch(url.path)?[0] ?? '.bin',
      };
      targets.add(target);
      return '${targets.length - 1}$extension';
    });
    return base.resolve(name);
  }

  _Target? lookup(String name) {
    final id = int.tryParse(name.split('.').first);
    if (id == null || id < 0 || id >= targets.length) return null;
    final target = targets[id];
    // 原生播放和外播只接受编号 0。格式校正后两种后缀都指向同一份清单。
    if (id == 0 &&
        handle.detectedPlaylist != null &&
        (name == '0.m3u8' || name == _names[target])) {
      return (AnimeMediaKind.playlist, target.$2);
    }
    return _names[target] == name ? target : null;
  }

  // ExoPlayer 依赖格式提示。首次按直连打开后若实际是 HLS，使用 .m3u8
  // 回环地址重开，避免二次消费带签名的原请求。直播首份快照只可短暂交接一次。
  ({_Target target, Uint8List bytes, Stopwatch age})? firstLiveSnapshot;

  void publishPlaylist(Uri source, Uint8List bytes, {required bool cacheable}) {
    final target = (AnimeMediaKind.playlist, source);
    handle._detectedPlaylist = base.resolve('0.m3u8');
    if (cacheable) {
      cache.put(target, bytes, weight: bytes.length);
    } else {
      firstLiveSnapshot = (
        target: target,
        bytes: bytes,
        age: Stopwatch()..start(),
      );
    }
  }

  final _imports = <_Target, Map<String, String>>{};

  // 整份改写通过后才发布编号。失败时回滚本轮刚追加的资源，避免留下可猜测的本机入口。
  ({String text, bool cacheable}) rewrite(
    String text,
    Uri url,
    _Target target,
  ) {
    final before = targets.length;
    final size = _urlSize;
    try {
      final exports = <String, String>{};
      final result = rewriteAnimeMediaPlaylist(
        text,
        url,
        localize,
        filterAds: filterAds,
        imports: _imports[target] ?? const {},
        exports: exports,
      );
      if (exports.isNotEmpty && targets.length > before) {
        _urlSize += exports.entries.fold<int>(
          0,
          (n, e) => n + e.key.length + e.value.length,
        );
        if (_urlSize > 8 << 20) throw const _Failure(502);
        for (final child in targets.skip(before)) {
          if (child.$1 == AnimeMediaKind.playlist) _imports[child] = exports;
        }
      }
      return result;
    } catch (_) {
      while (targets.length > before) {
        _names.remove(targets.removeLast());
      }
      _urlSize = size;
      rethrow;
    }
  }

  void clear() {
    cache.clear();
    handle._detectedPlaylist = null;
    firstLiveSnapshot = null;
    _imports.clear();
    headers.clear();
    _names.clear();
    targets.clear();
  }
}

final class _Failure implements Exception {
  const _Failure(this.status, {this.retryAfter, this.unsatisfied});
  final int status;
  final Duration? retryAfter;
  final String? unsatisfied;
}

final _rangePattern = RegExp(r'^bytes=(\d{0,18})-(\d{0,18})$');
final _contentRange = RegExp(r'^bytes (\d{1,18})-(\d{1,18})/(\d{1,18}|\*)$');

String? _range(HttpRequest request) {
  final values = request.headers['range'];
  if (values == null) return null;
  final match = _rangePattern.firstMatch(values.join(','));
  if (match == null) throw const _Failure(416);
  final start = int.tryParse(match[1]!);
  final end = int.tryParse(match[2]!);
  if (start == null ? (end ?? 0) == 0 : end != null && start > end) {
    throw const _Failure(416);
  }
  return match.input;
}

final class _Transfer {
  _Transfer(this._response) : authorized = null;
  _Transfer.sidecar(this.authorized) : _response = null;
  final HttpResponse? _response;
  HttpResponse get response => _response!;
  final bool Function()? authorized;
  final aborted = Completer<void>();
  final done = Completer<void>();
  bool sent = false;
  final _prefix = <int>[];

  void abort() {
    if (aborted.isCompleted) return;
    aborted.complete();
    if (sent) response.deadline = Duration.zero;
  }

  void add(List<int> bytes) {
    sent = true;
    response.add(bytes);
  }

  void setHeaders(CampusHttpStreamHead head, {required bool compressed}) {
    final rawType = animeHeader(head.headers, 'content-type') ?? '';
    final type = rawType.split(';').first.trim().toLowerCase();
    if (type.contains('dash+xml')) throw const _Failure(502);
    if (type.contains('mpegurl')) {
      if (!compressed &&
          (head.contentLength ?? 0) > AnimeMediaGateway._manifestLimit) {
        throw const _Failure(502);
      }
      _asPlaylist();
      return;
    }
    response.statusCode = head.statusCode;
    if (head.statusCode == 206) {
      // [人工决策-2026-12-24 17:20:00] CDN 可按块对齐范围，按响应的实际区间回传。
      // 压缩时 dart:io 可能已解码，传输长度不能当作播放器收到的正文长度。
      final value = animeHeader(head.headers, 'content-range') ?? '';
      final actual = _contentRange.firstMatch(value.trim().toLowerCase());
      if (actual == null) throw const _Failure(502);
      final start = int.parse(actual[1]!);
      final end = int.parse(actual[2]!);
      final total = int.tryParse(actual[3]!);
      if (start > end ||
          total != null && end >= total ||
          !compressed &&
              head.contentLength != null &&
              head.contentLength != end - start + 1) {
        throw const _Failure(502);
      }
      response.headers.set('content-range', actual.input);
      if (!compressed) response.contentLength = end - start + 1;
    } else if (!compressed && head.contentLength != null) {
      response.contentLength = head.contentLength!;
    }
    if (animeHeader(head.headers, 'accept-ranges') == 'bytes' ||
        head.statusCode == 206) {
      response.headers.set('accept-ranges', 'bytes');
    }
    response.headers.contentType =
        type.startsWith('audio/') ||
            type.startsWith('video/') ||
            type == 'text/vtt' ||
            type == 'application/mp4'
        ? ContentType.parse(type)
        : ContentType.binary;
    response.bufferOutput = false;
  }

  // 无后缀的媒体可能直到上游返回头部或正文才能确认为 HLS。先缓冲，再逐项本地化。
  BytesBuilder? manifest;

  void _asPlaylist() {
    manifest = BytesBuilder(copy: false);
    response.statusCode = 200;
    response.contentLength = -1;
    response.headers.removeAll('content-range');
    response.headers.removeAll('accept-ranges');
    response.headers.contentType = ContentType(
      'application',
      'vnd.apple.mpegurl',
    );
  }

  void _bufferPlaylist(List<int> bytes) {
    if (manifest!.length + bytes.length > AnimeMediaGateway._manifestLimit) {
      throw const _Failure(502);
    }
    manifest!.add(bytes);
  }

  Future<void> write(List<int> bytes) async {
    if (bytes.isEmpty) return;
    if (manifest != null) {
      _bufferPlaylist(bytes);
      return;
    }
    if (!sent) {
      final buffered = _prefix.length;
      _prefix.addAll(bytes.take(64 - buffered));
      final text = utf8
          .decode(_prefix, allowMalformed: true)
          .trimLeft()
          .toUpperCase();
      if (text.startsWith('#EXTM3U')) {
        _asPlaylist();
        if (buffered > 0) _bufferPlaylist(_prefix.sublist(0, buffered));
        _bufferPlaylist(bytes);
        return;
      }
      if ('#EXTM3U'.startsWith(text) ||
          (_prefix.first == 0xef && _prefix.length < 3)) {
        if (_prefix.length == 64) throw const _Failure(502);
        return;
      }
      if (buffered > 0) add(_prefix.sublist(0, buffered));
    }
    add(bytes);
    await response.flush().timeout(AnimeMediaGateway._timeout);
  }

  void finish(int receivedBytes) {
    if (response.contentLength >= 0 &&
        receivedBytes != response.contentLength) {
      throw const _Failure(502);
    }
    if (!sent && _prefix.isNotEmpty) add(_prefix);
  }
}

/// dart:io 通常已解开 gzip，部分上游或注入的客户端仍给出压缩内容。
/// 只探测前两个字节，增量解码时也等待播放器消费，并按解压后大小再限一次。
final class AnimeMediaDecoder {
  AnimeMediaDecoder(this.limit, this.consume);
  final int limit;
  final Future<void> Function(List<int> bytes) consume;
  late final String encoding;
  bool get compressed => encoding != 'identity' && encoding.isNotEmpty;
  int received = 0;
  RawZLibFilter? _inflater;
  int? _first;
  bool _checked = false;

  Future<void> _emit(List<int> chunk) {
    received += chunk.length;
    if (received > limit) throw CampusHttpTooLarge(limit);
    return consume(chunk);
  }

  Future<void> add(List<int> chunk) async {
    if (chunk.isEmpty) return;
    if (compressed && !_checked) {
      if (_first != null) {
        chunk = Uint8List.fromList([_first!, ...chunk]);
        _first = null;
      } else if (chunk.length == 1) {
        _first = chunk.first;
        return;
      }
      _checked = true;
      if (encoding == 'gzip' && chunk[0] == 0x1f && chunk[1] == 0x8b) {
        _inflater = RawZLibFilter.inflateFilter(gzip: true);
      } else if (encoding == 'deflate') {
        final zlibHeader =
            chunk[0] & 15 == 8 && (chunk[0] * 256 + chunk[1]) % 31 == 0;
        _inflater = RawZLibFilter.inflateFilter(raw: !zlibHeader);
      }
    }
    if (_inflater case final decoder?) {
      decoder.process(chunk, 0, chunk.length);
      await _drain(decoder, end: false);
    } else {
      await _emit(chunk);
    }
  }

  Future<void> _drain(RawZLibFilter decoder, {required bool end}) async {
    while (true) {
      final data = decoder.processed(flush: end, end: end);
      if (data == null) return;
      await _emit(data);
    }
  }

  Future<void> finish() async {
    if (_first case final byte?) await _emit([byte]);
    if (_inflater case final decoder?) await _drain(decoder, end: true);
  }
}
