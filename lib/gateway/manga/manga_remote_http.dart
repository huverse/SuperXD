import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_script_crypto.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/local/manga_plugin_package.dart';

typedef MangaRemoteResponse = ({Uint8List bytes, Map<String, String> headers, Uri uri, int statusCode});

typedef _SnapshotKey = (String, String, String);

/// 仅同一图源、同一次单书同步可读。保留原始字节，超过整轮剩余额度的响应不缓存。
final class MangaSnapshotCache {
  MangaSnapshotCache(this._request, this._sourceId);

  final MangaRequest _request;
  final String _sourceId;
  final _responses = <_SnapshotKey, MangaRemoteResponse>{};
  int _remaining = 16 << 20;

  _SnapshotKey _key(Uri uri, Map<String, String> outgoing, String encoding) {
    // _headers 已将头名转成小写。保留值的大小写，按实际发送的会话头区分。
    final names = outgoing.keys.toList()..sort();
    return (uri.toString(), jsonEncode([for (final name in names) [name, outgoing[name]]]), encoding);
  }

  void _save(_SnapshotKey key, MangaRemoteResponse response) {
    if (response.bytes.length > _remaining || response.headers['cf-mitigated']?.toLowerCase() == 'challenge') return;
    _remaining -= response.bytes.length;
    _responses[key] = response;
  }

  void dispose() {
    _responses.clear();
    _remaining = 0;
  }
}

enum _Payload { metadata, image, archive, icon }

// 读到足够的错误页前缀后立即取消流。成功图片仍须完整读取并校验长度。
final class _ErrorPrefixRead implements Exception {
  const _ErrorPrefixRead(this.head);
  final CampusHttpStreamHead head;
}

/// 脚本没有自托管配置、认证或私网权限。每跳实际发出前复核清单和限频。
typedef _Script = ({
  MangaPluginManifest manifest,
  String sourceId,
  Duration timeout,
  MangaSnapshotCache? cache,
  String responseEncoding,
  Duration? Function(Uri, String, DateTime) authorize,
  MangaChallengeRequest? Function(Uri, String) challenge,
});

/// 一份工作区的阅读和下载共用调度。逐跳按实际主机占槽，跨源后不恢复授权。
final class MangaRemoteHttp {
  MangaRemoteHttp({
    required this.network,
    http.Client? client,
    DateTime Function()? now,
    this._readSession,
  }) : _now = now ?? DateTime.now,
       _direct = CampusHttp('manga', client: client) {
    // 只有测试会注入客户端。公网连接必须在发送前核实真实对端。
    _public = client == null ? CampusHttp.publicOnly('manga') : _direct;
  }

  static const globalLimit = 4;
  static const perSourceLimit = 2;
  static const metadataLimit = 4 << 20;
  static const coverLimit = 8 << 20;
  static const pageLimit = mangaRemotePageByteLimit;
  static const _redirects = {301, 302, 303, 307, 308};
  static const _scriptRedirectHeaders = {'accept', 'accept-language', 'user-agent', 'accept-encoding'};
  static final _logMetadata = Uri(path: '/manga/metadata');
  static final _logPage = Uri(path: '/manga/page');
  static final _logProbe = Uri(path: '/manga/probe');
  static const _probeTimeout = Duration(seconds: 6);
  static const _probePrefix = 32 << 10;

  final NetworkPolicy network;
  final DateTime Function() _now;
  final Future<MangaChallengeSession?> Function(String sourceId)? _readSession;
  final CampusHttp _direct;
  late final CampusHttp _public;
  final _windows = <String, List<DateTime>>{};
  final _cooldowns = <String, DateTime>{};
  final _active = <_Slot>{};
  final _waiting = <_Slot>[];
  final _delayed = <_Slot>{};
  bool _closed = false;

  Future<MangaRemoteResponse> send(
    MangaRemoteServerConfig config,
    Uri uri, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
    bool authenticate = true,
    bool sameOriginOnly = false,
    bool followRedirects = true,
  }) => _request(
    config,
    uri,
    _Payload.metadata,
    method,
    headers,
    body,
    purpose,
    cancel,
    authenticate,
    sameOriginOnly: sameOriginOnly,
    followRedirects: followRedirects,
  );

  /// 仓库小图没有图源身份，不读取验证会话，不随重定向发送。
  Future<Uint8List> pluginIcon(Uri uri, Future<void>? cancel) async {
    mangaHttpsOrigin(uri.toString());
    final response = await _request(
      null, uri, _Payload.icon, 'GET', const {}, null, MangaPurpose.prefetch, cancel, false,
      followRedirects: false,
    );
    if (response.statusCode != 200) throw _invalid;
    return response.bytes;
  }

  Future<Uint8List> page(
    MangaRemoteServerConfig config,
    Uri uri, {
    Map<String, String> headers = const {},
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
    bool archive = false,
  }) async {
    final response = await _request(
      config,
      uri,
      archive ? _Payload.archive : _Payload.image,
      'GET',
      headers,
      null,
      purpose,
      cancel,
      true,
    );
    return response.bytes;
  }

  Future<MangaRemoteResponse> script(
    MangaRequest request,
    MangaPluginManifest manifest,
    MangaHttpPlan plan, {
    String? sourceId,
    MangaSnapshotCache? cache,
    MangaImageDecryptSpec? decrypt,
    required bool image,
    required Duration timeout,
    required Duration? Function(Uri, String, DateTime) authorize,
    required MangaChallengeRequest? Function(Uri, String) challenge,
  }) => _request(
    null,
    plan.uri,
    image ? _Payload.image : _Payload.metadata,
    plan.method,
    plan.headers,
    plan.body,
    request.userInitiated ? request.purpose : MangaPurpose.maintenance,
    request.cancel,
    false,
    decrypt: image ? decrypt : null,
    script: (
      manifest: manifest, sourceId: sourceId ?? manifest.id,
      cache: !image && plan.method == 'GET' && cache != null &&
          identical(cache._request, request) && cache._sourceId == sourceId ? cache : null,
      responseEncoding: plan.responseEncoding,
      timeout: timeout, authorize: authorize, challenge: challenge,
    ),
  );

  // 与脚本共用滑动窗口。封面为详情和章节留位置，故障测速给目录重载留位置，章节续页与探测等待窗口开放。
  Duration? reservePluginRequest(MangaPluginManifest manifest, DateTime now, {int reserve = 0, bool wait = false}) {
    final pacing = manifest.pacing;
    final window = _windows.putIfAbsent(manifest.id, () => []);
    if (_windows.length > 64) _windows.remove(_windows.keys.first);
    window.removeWhere((time) => !time.add(pacing.window).isAfter(now));
    if (window.isNotEmpty && window.length >= pacing.requests - reserve) {
      final until = window.first.add(pacing.window);
      if (wait || reserve > 0) return until.difference(now);
      _limited(until, statusCode: null);
    }
    window.add(now);
    return null;
  }

  /// 只测用户当前选定的扩展线路或已同意的自托管入口。无认证、验证会话、缓存或跳转。
  /// 排队和限频等待计入总超时，RTT 从实际发送计至收到响应头。
  Future<({int statusCode, int rttMs, bool challenge})> probe({
    MangaPluginManifest? manifest,
    MangaPluginRouteOptionDef? option,
    MangaRemoteServerConfig? server,
    required Future<void> cancel,
    required bool Function() active,
    bool reserveReload = false,
  }) async {
    // 仅本机允许手动浏览。即使是只测目录，测速也必须额外通过 mangaAuto。
    void check() {
      _checkPolicy(MangaPurpose.browse, true);
      if (_closed || !active()) throw _cancelled;
    }

    try {
      check();
      final uri = server?.origin ?? option?.probeUri;
      if (uri == null || !uri.isScheme('https')) throw _unsafe;
      final method = option?.method ?? 'GET';
      final headers = {'accept-encoding': 'identity'};
      if (server != null) {
        if (option != null || manifest != null) throw _unsafe;
        server.validate();
        if (!server.allowPrivateNetwork && (uri.host == 'localhost' || uri.host == '127.0.0.1')) throw _unsafe;
        if (server.secret.isNotEmpty && _containsCredential(uri, {server.secret, server.basicToken})) throw _unsafe;
      } else {
        if (manifest == null || option == null) throw _unsafe;
        headers.addAll(manifest.validateRouteHeaders(uri, method, option.purpose, option.headers));
      }
      final transport = _directAllowed(server, uri) ? _direct : _public;
      final elapsed = Stopwatch()..start();
      while (true) {
        check();
        _checkCooldown(uri.host);
        // 不同主机是独立线路。同主机仍与阅读和下载共享并发上限。
        final slot = _Slot('probe:${uri.host}', uri.host, MangaPurpose.browse, cancel);
        try {
          await _acquire(slot, _probeTimeout - elapsed.elapsed);
          if (slot.stop.isCompleted) throw _cancelled;
          check();
          _checkCooldown(uri.host);
          final remaining = _probeTimeout - elapsed.elapsed;
          if (remaining <= Duration.zero) throw TimeoutException('图源请求超时');
          final now = _now().toUtc();
          final wait = manifest == null ? null : reservePluginRequest(
            manifest, now, reserve: reserveReload ? 1 : 0, wait: true,
          );
          if (wait != null) {
            await _waitForWindow(slot, now, wait, remaining);
            if (slot.stop.isCompleted) throw _cancelled;
            continue;
          }
          final result = await _probeOnce(transport, uri, method, headers, remaining, slot.stop.future);
          if (slot.stop.isCompleted) throw _cancelled;
          check();
          return result;
        } finally {
          _release(slot);
        }
      }
    } on MangaRemoteException {
      rethrow;
    } catch (error, stack) {
      _transportError(error, stack);
    }
  }

  Future<({int statusCode, int rttMs, bool challenge})> _probeOnce(
    CampusHttp transport,
    Uri uri,
    String method,
    Map<String, String> headers,
    Duration timeout,
    Future<void> cancel,
  ) async {
    late CampusHttpStreamHead head;
    var challenge = false;
    var remaining = _probePrefix;
    var tail = '';
    final rtt = Stopwatch()..start();
    try {
      await transport.sendStream(
        method,
        uri,
        headers: headers,
        timeout: timeout,
        cancel: cancel,
        followRedirects: false,
        logUri: _logProbe,
        // sendStream 先核对完整 Content-Length。长错误页只检查下方有界前缀。
        limit: metadataLimit,
        onHeaders: (response) {
          rtt.stop();
          head = response;
          final status = head.statusCode;
          if (status == 429) _recordCooldown(uri.host, head.headers['retry-after']);
          challenge = head.headers['cf-mitigated']?.toLowerCase() == 'challenge';
          return method == 'GET' && (status == 403 || status == 503) && !challenge &&
              (head.contentLength ?? 0) <= metadataLimit
              ? CampusHttpStreamDecision.accept
              : CampusHttpStreamDecision.reject;
        },
        onChunk: (chunk) {
          final take = chunk.length.clamp(0, remaining);
          final text = tail + String.fromCharCodes(chunk, 0, take).toLowerCase();
          remaining -= take;
          challenge = _challengeMarker(text);
          if (challenge || remaining == 0) throw _ErrorPrefixRead(head);
          // 保留跨分块标记的最短必要尾部，避免重复扫描整个前缀。
          tail = text.length < _challengeTitle.length ? text : text.substring(text.length - _challengeTitle.length + 1);
        },
      );
    } on _ErrorPrefixRead {
      // sendStream 已中止正文传输并回收连接。
    }
    return (statusCode: head.statusCode, rttMs: rtt.elapsedMilliseconds, challenge: challenge);
  }

  bool get allowsProbe => _allows(MangaPurpose.browse, true, false);

  bool _allows(MangaPurpose purpose, bool cover, bool icon) {
    final service = switch (purpose) {
      MangaPurpose.read || MangaPurpose.browse => NetworkService.mangaBrowse,
      MangaPurpose.download => NetworkService.mangaDownload,
      _ => NetworkService.mangaAuto,
    };
    return network.allows(service) &&
        network.allows(icon ? NetworkService.mangaExtensions : NetworkService.mangaRemote) &&
        (!cover || network.allows(NetworkService.mangaAuto)) &&
        (purpose != MangaPurpose.track || network.allows(NetworkService.mangaTracker));
  }

  void _checkPolicy(MangaPurpose purpose, bool cover, [bool icon = false]) {
    if (!_allows(purpose, cover, icon)) {
      throw const MangaRemoteException('联网偏好已阻止本次访问', code: MangaErrorCode.restricted);
    }
  }

  static Map<String, String> _headers(
    MangaRemoteServerConfig? config,
    Map<String, String> headers,
    bool authenticate,
    _Script? script,
    Set<String> extraHeaders,
  ) {
    if (config == null) {
      return {
        'accept-encoding': 'identity',
        ...script!.manifest.validateHeaders(headers, allowReferer: true, extraHeaders: extraHeaders),
      };
    }
    final result = <String, String>{'accept-encoding': 'identity'};
    if (authenticate) {
      switch (config.authKind) {
        case MangaRemoteAuthKind.none:
          break;
        case MangaRemoteAuthKind.basic:
          final token = config.basicToken;
          result['authorization'] = 'Basic $token';
        case MangaRemoteAuthKind.bearer:
          result['authorization'] = 'Bearer ${config.secret}';
        case MangaRemoteAuthKind.apiKey:
          if (config.kind != MangaRemoteKind.kavita) result['x-api-key'] = config.secret;
      }
    }
    for (final entry in headers.entries) {
      result[entry.key.toLowerCase()] = entry.value;
    }
    return result;
  }

  static const _unsafe = MangaRemoteException('图源请求地址或跳转不安全', code: MangaErrorCode.restricted);
  static const _invalid = MangaRemoteException('图源返回的内容不完整或格式异常', code: MangaErrorCode.corrupt);
  static const _cancelled = MangaRemoteException('请求已取消', code: MangaErrorCode.cancelled);

  // 仅已确认的实例本身能使用私网权限和回环例外。CDN、目录链接和重定向目标重新检查。
  static bool _directAllowed(MangaRemoteServerConfig? config, Uri target) {
    if (!target.hasAuthority ||
        target.host.isEmpty ||
        target.host.endsWith('.') ||
        target.userInfo.isNotEmpty ||
        target.authority.contains('@') ||
        target.hasFragment ||
        !const {'https', 'http'}.contains(target.scheme)) {
      throw _unsafe;
    }
    final same = config != null && target.origin == config.origin.origin;
    final loopback = target.host == '127.0.0.1' || target.host == 'localhost';
    if (!same && (loopback || target.scheme != 'https')) throw _unsafe;
    final direct = same && (config.allowPrivateNetwork || loopback);
    parseMangaRemoteOrigin(target.origin, allowPrivateNetwork: direct);
    return direct;
  }

  // 即使服务端将本次授权信息拼进跳转链接，也不能把它作为路径或参数交给 CDN。
  static bool _containsCredential(Uri uri, Set<String> credentials) {
    if (credentials.isEmpty) return false;
    final components = [
      ...uri.pathSegments,
      ...uri.queryParametersAll.keys,
      ...uri.queryParametersAll.values.expand((values) => values),
    ];
    return credentials.any(
      (secret) => components.any((value) => value == secret || secret.length >= 8 && value.contains(secret)),
    );
  }

  Future<MangaRemoteResponse> _request(
    MangaRemoteServerConfig? config,
    Uri uri,
    _Payload payload,
    String method,
    Map<String, String> headers,
    String? body,
    MangaPurpose purpose,
    Future<void>? cancel,
    bool authenticate, {
    bool sameOriginOnly = false,
    bool followRedirects = true,
    _Script? script,
    MangaImageDecryptSpec? decrypt,
  }) async {
    try {
      // 只有已绑定的 Komga 进度接口需要 PATCH。扩展仍只允许 GET、POST。
      final komgaProgress =
          method == 'PATCH' &&
          config?.kind == MangaRemoteKind.komga &&
          sameOriginOnly &&
          RegExp(r'/api/v1/books/[A-Za-z0-9_-]{1,128}/read-progress$').hasMatch(uri.path);
      if (method != 'GET' && method != 'POST' && !komgaProgress) throw _unsafe;
      config?.validate();
      if (payload == _Payload.image && method != 'GET') throw _unsafe;
      final origin = config?.origin.origin ?? uri.origin;
      final cover = payload == _Payload.image && purpose == MangaPurpose.browse;
      final icon = payload == _Payload.icon;
      if (script != null && body != null && (method != 'POST' || utf8.encode(body).length > 65536)) {
        throw _unsafe;
      }
      final budget =
          script?.timeout ?? (payload == _Payload.metadata || icon ? const Duration(seconds: 15) : const Duration(seconds: 60));
      final elapsed = Stopwatch()..start();
      Set<String> allowedHeaders() =>
          script?.manifest.allowedHeadersFor(uri, method, payload == _Payload.image ? 'image' : 'metadata') ?? const {};
      final outgoing = icon
          ? {'accept-encoding': 'identity', 'accept': 'image/png, image/webp'}
          : _headers(config, headers, authenticate, script, allowedHeaders());
      final scriptHeaders = script == null ? null : outgoing.keys.toSet();
      final sessionSource = config?.instanceId ?? script?.sourceId;
      if (_readSession != null && sessionSource != null && uri.scheme == 'https') {
        final session = await _readSession(sessionSource);
        if (session != null && session.isValidAt(_now())) {
          final cookie = session.cookieForHost(uri.host);
          if (cookie != null && !outgoing.containsKey('cookie')) outgoing['cookie'] = cookie;
          if (session.userAgent != null && !outgoing.containsKey('user-agent')) {
            outgoing['user-agent'] = session.userAgent!;
          }
        }
      }
      final credentials = {
        if (config != null && config.secret.isNotEmpty) config.secret,
        if (outgoing['authorization'] case final value?) value.split(' ').last,
        ?outgoing['x-api-key'],
        ?outgoing['cookie'],
      }..remove('');
      var redirects = 0;
      final cache = script?.cache;
      _SnapshotKey? cacheKey;
      while (true) {
        _checkPolicy(purpose, cover, icon);
        final direct = _directAllowed(config, uri);
        if (script != null) {
          final kind = payload == _Payload.image ? 'image' : 'metadata';
          if (uri.toString().length > 8192 || !script.manifest.network.any((rule) => rule.allows(uri, method, kind))) {
            throw const MangaRemoteException('扩展请求不在允许范围内', code: MangaErrorCode.restricted);
          }
          if (cache != null && redirects == 0) {
            if (_closed) throw _cancelled;
            cacheKey = cache._key(uri, outgoing, script.responseEncoding);
            final cached = cache._responses[cacheKey];
            if (cached != null) return cached;
          }
        }
        if (uri.origin != origin) {
          if (sameOriginOnly || _containsCredential(uri, credentials)) throw _unsafe;
          if (scriptHeaders != null) {
            // 只保留脚本声明且已获准的请求头，剥离验证会话。目标和新方法在发送前逐跳授权。
            outgoing.removeWhere((key, _) => !scriptHeaders.contains(key));
          } else {
            if (!authenticate || method != 'GET' || body != null) throw _unsafe;
            outgoing.removeWhere((key, _) => key != 'accept' && key != 'accept-encoding');
          }
        }
        _checkCooldown(uri.host);
        final source = icon ? 'catalog-icons' : config?.instanceId ?? script!.manifest.id;
        final slot = _Slot(source, uri.host, cover ? MangaPurpose.prefetch : purpose, cancel);
        final MangaRemoteResponse response;
        try {
          await _acquire(slot, budget - elapsed.elapsed);
          if (_closed || slot.stop.isCompleted) throw _cancelled;
          _checkPolicy(purpose, cover, icon);
          _checkCooldown(uri.host);
          final remaining = budget - elapsed.elapsed;
          if (remaining <= Duration.zero) throw TimeoutException('图源请求超时');
          final now = _now().toUtc();
          final wait = script?.authorize(uri, method, now);
          if (wait != null) {
            // 封面和章节续页等到清单的限频窗口再申请，未发送不算一次调用。等候期间让出网络槽位。
            await _waitForWindow(slot, now, wait, remaining);
            if (_closed || slot.stop.isCompleted) throw _cancelled;
            continue;
          }
          final transport = direct ? _direct : _public;
          if (payload == _Payload.metadata || icon) {
            final result = await transport.send(
              method,
              uri,
              timeout: remaining,
              limit: icon ? mangaPluginIconByteLimit : metadataLimit,
              headers: outgoing,
              body: body,
              followRedirects: false,
              cancel: slot.stop.future,
              logUri: script == null ? _logMetadata : Uri(path: '/manga/script/metadata'),
            );
            response = (bytes: result.bodyBytes, headers: result.headers, uri: uri, statusCode: result.statusCode);
          } else {
            final limit = cover ? coverLimit : pageLimit;
            final buffer = BytesBuilder(copy: false);
            CampusHttpStreamHead? inspecting;
            late CampusHttpStreamHead head;
            try {
              final result = await transport.sendStream(
                'GET',
                uri,
                timeout: remaining,
                idleTimeout: const Duration(seconds: 10),
                limit: limit,
                headers: outgoing,
                followRedirects: false,
                cancel: slot.stop.future,
                logUri: script == null ? _logPage : Uri(path: '/manga/script/page'),
                onHeaders: (head) {
                  if ((head.statusCode == 403 || head.statusCode == 503) &&
                      head.headers['cf-mitigated'] != 'challenge' && (head.contentLength ?? 0) <= limit) {
                    inspecting = head;
                  }
                  return head.statusCode == 200 || inspecting != null
                      ? CampusHttpStreamDecision.accept
                      : CampusHttpStreamDecision.reject;
                },
                onChunk: (chunk) {
                  final error = inspecting;
                  if (error == null) return buffer.add(chunk);
                  final remaining = _errorPrefix - buffer.length;
                  buffer.add(chunk.length <= remaining ? chunk : chunk.sublist(0, remaining));
                  if (buffer.length == _errorPrefix) throw _ErrorPrefixRead(error);
                },
              );
              head = result.head;
              if (head.statusCode == 200 && head.contentLength != null && result.receivedBytes != head.contentLength) {
                throw _invalid;
              }
            } on _ErrorPrefixRead catch (prefix) {
              head = prefix.head;
            }
            response = (
              bytes: buffer.takeBytes(),
              headers: head.headers,
              uri: uri,
              statusCode: head.statusCode,
            );
          }
          if (response.statusCode == 429) _limited(_recordCooldown(uri.host, response.headers['retry-after']));
          if (!_redirects.contains(response.statusCode)) {
            if (_needsInteraction(response, payload, script != null)) {
              MangaChallengeRequest? challenge;
              if (network.allows(NetworkService.mangaAuto) &&
                  (purpose == MangaPurpose.browse || purpose == MangaPurpose.read)) {
                if (script != null) {
                  challenge = script.challenge(uri, method);
                } else if (config != null && uri.scheme == 'https' && uri.origin == config.origin.origin) {
                  // 仅打开已确认的实例入口，绝不将图片、搜索词或带签名的请求地址传给网页。
                  challenge = MangaChallengeRequest(
                    sourceId: config.instanceId,
                    sourceName: config.displayName,
                    targetUrl: config.origin,
                    reason: MangaChallengeReason.protectedPage,
                  );
                }
              }
              throw MangaRemoteException('图源需要手动验证', code: MangaErrorCode.challengeRequired,
                statusCode: response.statusCode, challenge: challenge);
            }
            _checkResponse(response, payload);
            if (payload == _Payload.image && !_isImage(response.bytes, allowGif: decrypt != null)) {
              if (decrypt == null) throw _invalid;
              // 长度和验证页都按线上响应核对。解密占本次请求的并发名额，避免大页堆积。
              final bytes = await _decryptImage(response.bytes, decrypt);
              if (_closed || slot.stop.isCompleted) throw _cancelled;
              if (!_isImage(bytes, allowGif: true)) throw _invalid;
              return (bytes: bytes, headers: response.headers, uri: uri, statusCode: response.statusCode);
            }
            // 元数据传输已限 metadataLimit，且通过 2xx、完整性与验证页检查。跳转仍逐跳重新请求。
            if (cacheKey != null && redirects == 0) cache!._save(cacheKey, response);
            return response;
          }
        } finally {
          _release(slot);
        }
        // 写入被重定向时不能把目标页的 200 当成进度已生效。
        if (!followRedirects || komgaProgress) throw _unsafe;
        final location = response.headers['location'];
        if (++redirects > 4 || location == null || location.trim().isEmpty) throw _unsafe;
        uri = uri.resolve(location);
        if (response.statusCode == 303 || method == 'POST' && const {301, 302}.contains(response.statusCode)) {
          method = 'GET';
          body = null;
          outgoing.remove('content-type');
        }
        if (script != null) {
          // 同源也可能换路径或方法。每次只从上一跳保留获准的头，后续跳转不恢复已剥离的值。
          final allowed = allowedHeaders();
          outgoing.removeWhere((key, _) => !_scriptRedirectHeaders.contains(key) && !allowed.contains(key));
        }
      }
    } on MangaRemoteException {
      rethrow;
    } catch (error, stack) {
      _transportError(error, stack);
    }
  }

  // ClientException、TLS 错误和部分平台的重定向异常可能附带完整 URL。
  static Never _transportError(Object error, StackTrace stack) {
    final mapped = switch (error) {
      http.RequestAbortedException() => _cancelled,
      TimeoutException() => const MangaRemoteException('图源请求超时', code: MangaErrorCode.timeout),
      CampusHttpPrivateAddress() || FormatException() || ArgumentError() => _unsafe,
      CampusHttpTooLarge() => const MangaRemoteException('图源响应过大', code: MangaErrorCode.budgetExceeded),
      _ => const MangaRemoteException('无法连接图源，请检查网络和地址', code: MangaErrorCode.network),
    };
    Error.throwWithStackTrace(mapped, stack);
  }

  static const _errorPrefix = 16 << 10;
  static const _challengeTitle = '<title>just a moment';
  static bool _challengeMarker(String text) => text.contains('_cf_chl_opt') || text.contains(_challengeTitle);

  static bool _needsInteraction(MangaRemoteResponse response, _Payload payload, bool script) {
    final status = response.statusCode;
    if (status != 403 && status != 503 && status != 200) return false;
    if (response.headers['cf-mitigated']?.toLowerCase() == 'challenge') return true;
    final html = response.headers['content-type']?.toLowerCase().startsWith('text/html') == true;
    final error = status != 200;
    final data = response.bytes;
    if (!error && !html && (data.isEmpty || data.first > 32 && data.first != 60)) return false;
    final size = error || html ? _errorPrefix : 256;
    final start = utf8.decode(Uint8List.sublistView(data, 0, data.length.clamp(0, size)), allowMalformed: true)
        .trimLeft().toLowerCase();
    if (_challengeMarker(start)) return true;
    return !error && (!script || payload != _Payload.metadata) &&
        (html || start.startsWith('<!doctype html') || start.startsWith('<html'));
  }

  static void _checkResponse(MangaRemoteResponse response, _Payload payload) {
    final status = response.statusCode;
    if (status == 401 || status == 403) {
      throw MangaRemoteException('请检查图源授权', code: MangaErrorCode.unauthorized, statusCode: status);
    }
    if (status == 206) throw _invalid;
    if (status < 200 || status >= 300) {
      throw MangaRemoteException('图源请求失败（$status）', code: MangaErrorCode.network, statusCode: status);
    }
    final data = response.bytes;
    final length = int.tryParse(response.headers['content-length'] ?? '');
    if (length != null && data.length != length) throw _invalid;
    if (payload == _Payload.archive && !_isArchive(data)) throw _invalid;
  }

  static Future<Uint8List> _decryptImage(Uint8List bytes, MangaImageDecryptSpec decrypt) async {
    try {
      return await Isolate.run(() => mangaDecryptImage(bytes, decrypt));
    } catch (error, stack) {
      // 本机解密错误不能当成网络中断，避免队列再次下载整页。
      const failed = MangaRemoteException('图片解密失败', code: MangaErrorCode.hostExited);
      Error.throwWithStackTrace(error is FormatException ? _invalid : failed, stack);
    }
  }

  // 仅作入口魔数筛查，完整格式、截断和归档结构在落地前由本机原生适配器核实。
  static bool _isImage(Uint8List bytes, {required bool allowGif}) => switch (bytes) {
    [71, 73, 70, 56, 55 || 57, 97, ...] => allowGif, // GIF87a / GIF89a
    [0xff, 0xd8, 0xff, ...] ||
    [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10, ...] ||
    [82, 73, 70, 70, _, _, _, _, 87, 69, 66, 80, ...] || // RIFF WEBP
    [_, _, _, _, 102, 116, 121, 112, 97, 118, 105, 102 || 115, ...] || // ftyp avif/avis
    [0xff, 0x4f, 0xff, 0x51, ...] ||
    [0xff, 0x0a, ...] ||
    [0, 0, 0, 12, 106, 80, 32, 32, 13, 10, 0x87, 10, ...] ||
    [0, 0, 0, 12, 74, 88, 76, 32, 13, 10, 0x87, 10, ...] => true,
    _ => false,
  };

  static bool _isArchive(Uint8List bytes) => switch (bytes) {
    [0x50, 0x4b, 3, 4, ...] || [0x52, 0x61, 0x72, 0x21, ...] || [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c, ...] => true,
    _ => bytes.length >= 262 && String.fromCharCodes(bytes, 257, 262) == 'ustar',
  };

  void _checkCooldown(String host) {
    final until = _cooldowns[host];
    if (until == null) return;
    if (!until.isAfter(_now().toUtc())) {
      _cooldowns.remove(host);
      return;
    }
    _limited(until);
  }

  Never _limited(DateTime until, {int? statusCode = 429}) {
    throw MangaRemoteException(
      mangaRetryMessage(until),
      code: MangaErrorCode.rateLimited,
      retryAt: until,
      statusCode: statusCode,
    );
  }

  DateTime _recordCooldown(String host, String? after) {
    final now = _now().toUtc();
    final seconds = int.tryParse(after?.trim() ?? '');
    DateTime? until;
    if (seconds != null && seconds >= 0) {
      until = now.add(Duration(seconds: seconds.clamp(1, 31536000)));
    } else if (after != null) {
      try {
        until = HttpDate.parse(after).toUtc();
      } on HttpException {
        // 缺少有效 Retry-After 时短暂冷却，仍由用户手动重试。
      }
    }
    if (until == null || !until.isAfter(now)) until = now.add(const Duration(seconds: 30));
    final previous = _cooldowns.remove(host);
    _cooldowns[host] = previous != null && previous.isAfter(until) ? previous : until;
    if (_cooldowns.length > 128) _cooldowns.remove(_cooldowns.keys.first);
    return _cooldowns[host]!;
  }

  Future<void> _acquire(_Slot slot, Duration remaining) {
    if (_closed) throw _cancelled;
    _waiting.add(slot);
    _pump();
    return slot.ready.future.timeout(remaining);
  }

  Future<void> _waitForWindow(_Slot slot, DateTime now, Duration wait, Duration remaining) {
    if (wait <= Duration.zero || wait >= remaining) _limited(now.add(wait), statusCode: null);
    _active.remove(slot);
    _delayed.add(slot);
    _pump();
    return slot.stop.future.timeout(wait, onTimeout: () {});
  }

  void _release(_Slot slot) {
    _active.remove(slot);
    _delayed.remove(slot);
    _waiting.remove(slot);
    _pump();
  }

  // 只在有空槽时挑选。阅读优先，同优先级维持原来的排队顺序。
  void _pump() {
    while (!_closed && _active.length < globalLimit) {
      _Slot? next;
      for (final slot in _waiting) {
        if (slot.stop.isCompleted || next != null && next.priority <= slot.priority) continue;
        if (_active.where((item) => item.source == slot.source).length >= perSourceLimit ||
            _active.where((item) => item.host == slot.host).length >= perSourceLimit) {
          continue;
        }
        next = slot;
      }
      if (next == null) break;
      _waiting.remove(next);
      _active.add(next);
      next.ready.complete();
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final slot in [..._waiting, ..._active, ..._delayed]) {
      slot.cancel();
    }
    _direct.close();
    if (!identical(_direct, _public)) _public.close();
  }
}

final class _Slot {
  _Slot(this.source, this.host, MangaPurpose purpose, Future<void>? signal)
    : priority = switch (purpose) {
        MangaPurpose.read => 0,
        MangaPurpose.browse => 1,
        MangaPurpose.download => 2,
        _ => 3,
      } {
    if (signal != null) _forward(signal, WeakReference(this));
  }

  final String source;
  final String host;
  final int priority;
  final ready = Completer<void>();
  final stop = Completer<void>();

  // 一章的所有请求可共用同一个取消信号，已完成的请求和响应缓冲区不随信号常驻。
  static void _forward(Future<void> signal, WeakReference<_Slot> slot) {
    void cancel(Object? _) => slot.target?.cancel();
    unawaited(signal.then<void>(cancel, onError: cancel));
  }

  void cancel() {
    if (!ready.isCompleted) ready.complete();
    if (!stop.isCompleted) stop.complete();
  }
}
