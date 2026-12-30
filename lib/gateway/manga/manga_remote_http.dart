import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_script_crypto.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/gateway/plugin_hub_distribution.dart';
import 'package:superxd/local/manga_plugin_package.dart';

typedef MangaRemoteResponse = ({Uint8List bytes, Map<String, String> headers, Uri uri, int statusCode});

/// 局域网明文只允许直连。对 .local 等本地域名，在实际建立连接、发送请求之前复核对端，
/// 不用先查 DNS 再按域名重连。覆盖范围仅限这一个 CampusHttp 的构造。
CampusHttp mangaLanHttp(String module, {http.Client? client}) => client == null
    ? HttpOverrides.runWithHttpOverrides(() => CampusHttp(module), _LanConnections())
    : CampusHttp(module, client: client);

final class _LanConnections extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => super.createHttpClient(context)
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = (uri, _, _) async {
      if (uri.scheme != 'http' || !isMangaLocalHost(uri.host)) throw CampusHttpPrivateAddress(uri.host);
      final task = await Socket.startConnect(uri.host, uri.port);
      return ConnectionTask.fromSocket(task.socket.then((socket) {
        if (isMangaLocalHost(socket.remoteAddress.address)) return socket;
        socket.destroy();
        throw CampusHttpPrivateAddress(uri.host);
      }), task.cancel);
    };
}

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
    // 调用方仅写入已经验过状态、完整性和验证页标记的成功响应。
    if (response.bytes.length > _remaining) return;
    _remaining -= response.bytes.length;
    _responses[key] = response;
  }

  void dispose() {
    _responses.clear();
    _remaining = 0;
  }
}

enum _Payload { metadata, image, archive, icon, extension }

// 读到足够的错误页前缀后立即取消流。成功图片仍须完整读取并校验长度。
final class _ErrorPrefixRead implements Exception {
  const _ErrorPrefixRead(this.head);
  final CampusHttpStreamHead head;
}

/// 脚本没有自托管配置、认证或私网权限。每跳实际发出前复核清单和限频。
typedef _Script = ({
  MangaPluginManifest manifest,
  MangaCatalogTrace? catalog,
  String sourceId,
  Duration timeout,
  MangaSnapshotCache? cache,
  String responseEncoding,
  Duration? Function(Uri, String, DateTime) authorize,
  MangaChallengeRequest? Function(Uri, String) challenge,
});

/// 同一次目录可执行多次脚本请求。只记派发阶段与唯一首跳来源，不保留路径和参数。
final class MangaCatalogTrace {
  MangaCatalogTrace({this.readOnlyReplay = false});
  final bool readOnlyReplay;
  MangaSendPhase _phase = MangaSendPhase.preSend;
  String? _origin;
  bool _mixed = false;
  MangaSendPhase get phase => _phase;
  String? get origin => _mixed || _phase == MangaSendPhase.preSend ? null : _origin;

  void _sent(Uri uri, int redirects) {
    _phase = MangaSendPhase.postSend;
    _origin ??= uri.origin;
    if (redirects > 0 || _origin != uri.origin) _mixed = true;
  }
}

/// 一份工作区的阅读和下载共用调度。逐跳按实际主机占槽，跨源后不恢复授权。
final class MangaRemoteHttp {
  MangaRemoteHttp({
    required this.network,
    http.Client? client,
    DateTime Function()? now,
    this._readSession,
    this._readBoundSession,
  }) : _now = now ?? DateTime.now,
       _direct = CampusHttp('manga', client: client) {
    // 只有测试会注入客户端。公网连接必须在发送前核实真实对端。
    _public = client == null ? CampusHttp.publicOnly('manga') : _direct;
    _lan = client == null ? mangaLanHttp('manga') : _direct;
  }

  // [人工决策-2026-12-24 17:20:00] 阅读、下载和前台测速共用并发预算，单源与单主机分别计数。
  static const globalLimit = 16;
  static const perSourceLimit = 6;
  static const metadataLimit = 4 << 20;
  static const coverLimit = 8 << 20;
  static const pageLimit = mangaRemotePageByteLimit;
  static const _redirects = {301, 302, 303, 307, 308};
  static const _transientStatuses = {408, 500, 502, 503, 504};
  static const _scriptRedirectHeaders = {'accept', 'accept-language', 'user-agent', 'accept-encoding'};
  static final _logMetadata = Uri(path: '/manga/metadata');
  static final _logPage = Uri(path: '/manga/page');
  static final _logProbe = Uri(path: '/manga/probe');
  static final _logExtension = Uri(path: '/manga/extensions');
  static const probeTimeout = Duration(seconds: 6);
  static const _probePrefix = 32 << 10;

  final NetworkPolicy network;
  final DateTime Function() _now;
  final Future<MangaChallengeSession?> Function(String sourceId)? _readSession;
  final Future<MangaChallengeSession?> Function(String id, String cacheId, bool readOnly)? _readBoundSession;
  final _drafts = Expando<({bool inherit, MangaChallengeSession? session})>();
  final _previewScope = Object();

  // 草稿只按配置对象身份生效。换凭据后即使尚未验证，也不回落原实例会话。
  Future<void> withTestSession(
    MangaRemoteServerConfig config, MangaChallengeSession? session, Future<void> Function() probe, {required bool inherit}
  ) async {
    _drafts[config] = (inherit: inherit, session: session);
    try {
      await probe();
    } finally {
      _drafts[config] = null;
    }
  }

  Future<T> withPreviewSession<T>(String id, MangaChallengeSession? session, Future<T> Function() read) async {
    try {
      return await runZoned(read, zoneValues: {_previewScope: (id, () => session)});
    } finally {
      session = null;
    }
  }

  Future<MangaChallengeSession?> _session(String id, MangaRemoteServerConfig? config, MangaPurpose purpose) async {
    final draft = config == null ? null : _drafts[config];
    if (draft != null && (!draft.inherit || draft.session != null)) return draft.session;
    final scope = Zone.current[_previewScope] as (String, MangaChallengeSession? Function())?;
    final preview = scope?.$1 == id;
    final temporary = preview ? scope!.$2() : null;
    if (temporary != null) return temporary;
    if (_readBoundSession != null) {
      return _readBoundSession(id, config?.cacheId ?? '', preview || purpose == MangaPurpose.browse);
    }
    return _readSession?.call(id);
  }

  final CampusHttp _direct;
  late final CampusHttp _public;
  late final CampusHttp _lan;
  // 只关联本次真实 GET 的异常对象。脚本自报、排队超时、重定向和验证页均无凭据。
  final _sentFailures = Expando<String>();
  String? failedCatalogOrigin(MangaRemoteException error) => _sentFailures[error];
  final _catalogs = Expando<MangaCatalogTrace>();
  MangaCatalogTrace traceCatalog(MangaRequest request, {bool readOnlyReplay = false}) =>
      _catalogs[request] = MangaCatalogTrace(readOnlyReplay: readOnlyReplay);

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

  /// [人工决策-2026-12-24 17:20:00] 仓库分发允许跳转至公网 HTTPS CDN。首跳由目录约束，
  /// 后续允许签名查询串，全程不读取图源会话、不携带凭据。
  Future<Uint8List> extensionFile(Uri uri, int limit, Future<void> cancel, {
    bool automatic = false, Duration? timeout, EndpointProbeProgress? progress,
  }) => _distribution(uri, _Payload.extension, limit, cancel, automatic: automatic, timeout: timeout, progress: progress);

  Future<Uint8List> pluginIcon(Uri uri, Future<void>? cancel, {Duration? timeout}) =>
      _distribution(uri, _Payload.icon, mangaPluginIconByteLimit, cancel, timeout: timeout);

  Future<Uint8List> _distribution(
    Uri uri, _Payload payload, int limit, Future<void>? cancel, {
    bool automatic = false, Duration? timeout, EndpointProbeProgress? progress,
  }) async {
    mangaHttpsOrigin(uri.toString());
    final response = await _request(
      null, uri, payload, 'GET', const {}, null, automatic ? MangaPurpose.maintenance : MangaPurpose.browse, cancel, false,
      distributionLimit: limit, distributionTimeout: timeout, followRedirects: true, progress: progress,
    );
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
    if (!archive) checkMangaImageBytes(response.bytes, uri, finalUri: response.uri);
    return response.bytes;
  }

  // 单独走公网客户端。没有脚本请求头、会话注入或跳转，封面仍与原图共享槽位、预算和清单限频。
  Future<Uint8List> relayCover(Uri native, {
    required String sourceId, required MangaPluginManifest manifest, required bool Function() allowed,
    required Duration timeout, Future<void>? cancel,
  }) async {
    if (!manifest.allowsPublicCover(sourceId, native)) throw _unsafe;
    final target = Uri.https('wsrv.nl', '/', {'url': native.toString()});
    final clock = Stopwatch()..start();
    while (true) {
      final slot = _Slot(manifest.id, target.host, MangaPurpose.prefetch, cancel);
      var phase = MangaSendPhase.preSend;
      Duration remaining() {
        if (_closed || slot.stop.isCompleted || !allowed()) throw _cancelled;
        _checkPolicy(MangaPurpose.browse, _Payload.image);
        if (clock.elapsed >= timeout) throw TimeoutException('封面超时');
        return timeout - clock.elapsed;
      }
      Future<void> checkSession() async {
        final session = await _readSession?.call(sourceId).timeout(remaining());
        if (session != null && session.isValidAt(_now())) throw _unsafe;
      }
      try {
        await _acquire(slot, remaining());
        await checkSession();
        final budget = remaining();
        _checkCooldown(target.host);
        final now = _now().toUtc();
        final wait = reservePluginRequest(manifest, now, wait: true);
        if (wait != null) {
          await _waitForWindow(slot, now, wait, budget);
          if (slot.stop.isCompleted) throw _cancelled;
          continue;
        }
        phase = MangaSendPhase.postSend;
        final result = await _public.send('GET', target, timeout: budget, limit: coverLimit,
            followRedirects: false, logUri: Uri(path: '/manga/cover'), cancel: slot.stop.future);
        await checkSession();
        remaining();
        final response = (bytes: result.bodyBytes, headers: result.headers, uri: target, statusCode: result.statusCode);
        if (_redirects.contains(result.statusCode)) throw _unsafe;
        if (result.statusCode == 429) _limited(_recordCooldown(target.host, result.headers['retry-after']), sent: true);
        if (_needsInteraction(response, _Payload.image, false)) {
          throw const MangaRemoteException('中继需要验证', code: MangaErrorCode.challengeRequired,
              sendPhase: MangaSendPhase.postSend);
        }
        _checkResponse(response, _Payload.image, catalogGet: false);
        if (!_isImage(response.bytes, allowGif: false)) throw _invalid;
        checkMangaImageBytes(response.bytes, native, verifiedBaoziSource: manifest.verifiedPluginHub && isBaoziSource(manifest.id));
        return response.bytes;
      } on MangaRemoteException {
        rethrow;
      } catch (error, stack) {
        _transportError(error, stack, phase: phase);
      } finally {
        _release(slot);
      }
    }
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
  }) {
    if (plan.method == 'POST') {
      request.markPost();
      if (_catalogs[request]?.readOnlyReplay == true) {
        return Future.error(const MangaRemoteException('线路已更改，请手动刷新', code: MangaErrorCode.restricted,
            hasPost: true));
      }
    }
    return _request(
      null, plan.uri, image ? _Payload.image : _Payload.metadata, plan.method, plan.headers, plan.body,
      request.userInitiated || request.purpose == MangaPurpose.prefetch ? request.purpose : MangaPurpose.maintenance,
      request.cancel, false,
      decrypt: image ? decrypt : null,
      script: (
        manifest: manifest, sourceId: sourceId ?? manifest.id,
        catalog: image ? null : _catalogs[request],
        cache: !image && plan.method == 'GET' && cache != null &&
            identical(cache._request, request) && cache._sourceId == sourceId ? cache : null,
        responseEncoding: plan.responseEncoding,
        timeout: timeout, authorize: authorize, challenge: challenge,
      ),
    );
  }

  // 与脚本共用滑动窗口。故障测速给目录重载留位置，封面、章节续页与探测等待窗口开放。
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
  Future<({int statusCode, int rttMs, bool challenge, bool protocolValid, DateTime? retryAfter})> probe({
    MangaPluginManifest? manifest,
    MangaPluginRouteOptionDef? option,
    MangaRemoteServerConfig? server,
    required Future<void> cancel,
    required bool Function() active,
    bool reserveReload = false,
    Duration timeout = probeTimeout,
    EndpointProbeProgress? progress,
  }) async {
    // [人工决策-2026-12-24 17:20:00] 手动测速和封面与前台目录使用同一联网策略。
    void check() {
      _checkPolicy(MangaPurpose.browse, _Payload.metadata);
      if (_closed || !active()) throw _cancelled;
    }

    try {
      check();
      final uri = server?.origin ?? option?.probeUri;
      if (uri == null) throw _unsafe;
      final method = option?.method ?? 'GET';
      final headers = {'accept-encoding': 'identity'};
      if (server != null) {
        if (option != null || manifest != null) throw _unsafe;
        server.validate();
        if (!server.allowPrivateNetwork && isMangaLoopbackHost(uri.host)) throw _unsafe;
        if (server.secret.isNotEmpty && _containsCredential(uri, {server.secret, server.basicToken})) throw _unsafe;
      } else {
        if (manifest == null || option == null) throw _unsafe;
        headers.addAll(manifest.validateRouteHeaders(uri, method, option.purpose, option.headers));
      }
      final transport = _transport(server, uri, image: option?.purpose == 'image');
      final elapsed = Stopwatch()..start();
      while (true) {
        check();
        _checkCooldown(uri.host);
        // 不同主机是独立线路。同主机仍与阅读和下载共享并发上限。
        final slot = _Slot('probe:${uri.host}', uri.host, MangaPurpose.browse, cancel);
        try {
          await _acquire(slot, timeout - elapsed.elapsed);
          if (slot.stop.isCompleted) throw _cancelled;
          check();
          _checkCooldown(uri.host);
          final remaining = timeout - elapsed.elapsed;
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
          progress?.sending();
          final result = await _probeOnce(transport, uri, method, headers, remaining, slot.stop.future,
              metadata: option?.purpose == 'metadata', format: option?.responseFormat, progress: progress);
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

  Future<({int statusCode, int rttMs, bool challenge, bool protocolValid, DateTime? retryAfter})> _probeOnce(
    CampusHttp transport,
    Uri uri,
    String method,
    Map<String, String> headers,
    Duration timeout,
    Future<void> cancel, {
    required bool metadata,
    required MangaPluginProbeFormat? format,
    required EndpointProbeProgress? progress,
  }) async {
    late CampusHttpStreamHead head;
    int? statusReceived;
    DateTime? retryAfter;
    final body = BytesBuilder(copy: false);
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
        limit: metadataLimit,
        prefixLimit: _probePrefix,
        onHeaders: (response) {
          rtt.stop();
          head = response;
          final status = statusReceived = head.statusCode;
          if (status == 429) retryAfter = _recordCooldown(uri.host, head.headers['retry-after']);
          challenge = _challengeHeader(status, head.headers);
          progress?.received(status, challenge: challenge, rttMs: rtt.elapsedMilliseconds, retryAfter: retryAfter);
          if (method != 'GET' || challenge) return CampusHttpStreamDecision.reject;
          return status == 403 || _transientStatuses.contains(status) || status == 200 && (metadata || _html(head.headers))
              ? CampusHttpStreamDecision.prefix : CampusHttpStreamDecision.reject;
        },
        onChunk: (chunk) {
          if (format != null && head.statusCode == 200) body.add(chunk);
          final text = tail + String.fromCharCodes(chunk).toLowerCase();
          remaining -= chunk.length;
          challenge = _challengeMarker(text, head.statusCode);
          if (challenge) {
            progress?.received(head.statusCode, challenge: true, rttMs: rtt.elapsedMilliseconds);
            throw _ErrorPrefixRead(head);
          }
          // 保留跨分块标记的最短必要尾部，避免重复扫描整个前缀。
          tail = text.length <= _markerTail ? text : text.substring(text.length - _markerTail);
        },
      );
    } on _ErrorPrefixRead {
      // sendStream 已中止正文传输并回收连接。
    } catch (error, stack) {
      // 头部已确定拒绝访问或要求验证。错误页断流不能把它改判成可换线的传输失败。
      if (error is http.RequestAbortedException) rethrow;
      if (_transientStatuses.contains(statusReceived)) challenge = true;
      if (!challenge && !const {401, 403, 429}.contains(statusReceived)) {
        rethrow;
      }
      campusLog('[Manga] action=probeErrorBody status=$statusReceived errorType=${error.runtimeType}\n$stack');
    }
    // 完整的小型响应才可验证。旧包、授权前缀和未声明格式的目标始终只证明连通。
    final valid = !challenge && remaining > 0 && body.isNotEmpty && !_html(head.headers) &&
        (!_identityEncoding(head.headers) || head.contentLength == null || head.contentLength == body.length) && switch (format) {
          MangaPluginProbeFormat.jsonItems => _validJsonItems(body.takeBytes()),
          null => false,
        };
    return (statusCode: head.statusCode, rttMs: rtt.elapsedMilliseconds, challenge: challenge,
        protocolValid: valid, retryAfter: retryAfter);
  }

  static bool _validJsonItems(Uint8List body) {
    try {
      final data = jsonDecode(utf8.decode(body));
      // 只接受约定的目录成功结构。禁止夹带 error、message 等登录或维护响应字段。
      if (data is! Map<String, Object?> || !const {'items', 'code', 'success'}.containsAll(data.keys) ||
          data.containsKey('code') && data['code'] != 0 || data.containsKey('success') && data['success'] != true) {
        return false;
      }
      final items = data['items'];
      return items is List<Object?> && items.every((item) => switch (item) {
        {'key': String key, 'title': String title} => key.trim().isNotEmpty && title.trim().isNotEmpty,
        _ => false,
      });
    } on FormatException {
      return false;
    }
  }

  bool get allowsProbe => _allows(MangaPurpose.browse, _Payload.metadata);

  bool _allows(MangaPurpose purpose, _Payload payload) {
    final service = switch (purpose) {
      MangaPurpose.read || MangaPurpose.browse || MangaPurpose.prefetch => NetworkService.mangaBrowse,
      MangaPurpose.download => NetworkService.mangaDownload,
      _ => NetworkService.mangaAuto,
    };
    return network.allows(service) &&
        network.allows(payload == _Payload.icon || payload == _Payload.extension
            ? NetworkService.mangaExtensions : NetworkService.mangaRemote) &&
        (purpose != MangaPurpose.track || network.allows(NetworkService.mangaTracker));
  }

  void _checkPolicy(MangaPurpose purpose, _Payload payload) {
    if (!_allows(purpose, payload)) {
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

  static const distributionQueueTimeout = MangaRemoteException('扩展请求排队超时', code: MangaErrorCode.budgetExceeded);
  static const _unsafe = MangaRemoteException('图源请求地址或跳转不安全', code: MangaErrorCode.restricted);
  static const _invalid = MangaRemoteException('图源返回的内容不完整或格式异常', code: MangaErrorCode.corrupt);
  static const _cancelled = MangaRemoteException('请求已取消', code: MangaErrorCode.cancelled);

  // [人工决策-2026-12-24 17:20:00] 明文仅限已配置的局域网实例或无认证的公网图床。
  // 仅已确认的实例本身能使用私网权限和回环例外。CDN、目录链接和重定向目标重新检查。
  CampusHttp _transport(MangaRemoteServerConfig? config, Uri target, {required bool image}) {
    if (!target.hasAuthority ||
        target.host.isEmpty ||
        target.host.endsWith('.') ||
        target.host == 'wsrv.nl' || target.host.endsWith('.wsrv.nl') ||
        target.host == 'weserv.nl' || target.host.endsWith('.weserv.nl') ||
        target.userInfo.isNotEmpty ||
        target.authority.contains('@') ||
        !const {'https', 'http'}.contains(target.scheme)) {
      throw _unsafe;
    }
    final same = config != null && target.origin == config.origin.origin;
    final loopback = isMangaLoopbackHost(target.host);
    if (!same && loopback) throw _unsafe;
    final direct = same && (config.allowPrivateNetwork || loopback);
    parseMangaRemoteOrigin(target.origin, allowPrivateNetwork: direct, allowPublicHttpImage: image && !same);
    if (!direct) return _public;
    return target.scheme == 'http' ? _lan : _direct;
  }

  // 即使服务端将本次授权信息拼进跳转链接，也不能把它作为路径或参数交给 CDN。
  static bool _containsCredential(Uri uri, Set<String> credentials) {
    if (credentials.isEmpty) return false;
    final components = [
      ...uri.pathSegments,
      ...uri.queryParametersAll.keys,
      ...uri.queryParametersAll.values.expand((values) => values),
      if (uri.hasFragment) Uri.decodeComponent(uri.fragment),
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
    int? distributionLimit,
    Duration? distributionTimeout,
    EndpointProbeProgress? progress,
    _Script? script,
    MangaImageDecryptSpec? decrypt,
  }) async {
    var phase = MangaSendPhase.preSend;
    try {
      script?.catalog?._phase = MangaSendPhase.preSend;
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
      final distribution = distributionLimit != null;
      if (script != null && body != null && (method != 'POST' || utf8.encode(body).length > 65536)) {
        throw _unsafe;
      }
      final budget = distributionTimeout ?? script?.timeout ?? switch (payload) {
        _Payload.extension => const Duration(seconds: 30),
        _Payload.metadata || _Payload.icon => const Duration(seconds: 15),
        _ => const Duration(seconds: 60),
      };
      final elapsed = Stopwatch()..start();
      Set<String> allowedHeaders() =>
          script?.manifest.allowedHeadersFor(uri, method, payload == _Payload.image ? 'image' : 'metadata') ?? const {};
      final outgoing = distribution
          ? {'accept-encoding': 'identity', if (payload == _Payload.icon) 'accept': 'image/png, image/webp'}
          : _headers(config, headers, authenticate, script, allowedHeaders());
      final sessionSource = config?.instanceId ?? script?.sourceId;
      MangaChallengeSession? session;
      var sessionRead = false;
      final credentials = {
        if (config != null && config.secret.isNotEmpty) config.secret,
        if (outgoing['authorization'] case final value?) value.split(' ').last,
        ?outgoing['x-api-key'],
      }..remove('');
      void rememberCookie(String cookie) {
        credentials.add(cookie);
        for (final pair in cookie.split(';')) {
          final value = pair.substring(pair.indexOf('=') + 1).trim();
          if (value.length >= 8) credentials.add(value);
        }
      }
      if (outgoing['cookie'] case final String cookie) rememberCookie(cookie);
      var redirects = 0;
      final cache = script?.cache;
      _SnapshotKey? cacheKey;
      while (true) {
        progress?.queued();
        phase = MangaSendPhase.preSend;
        _checkPolicy(purpose, payload);
        final transport = _transport(config, uri, image: payload == _Payload.image);
        if (uri.toString().length > 8192) throw _unsafe;
        var declared = uri.origin == origin;
        if (script != null) {
          final kind = payload == _Payload.image ? 'image' : 'metadata';
          declared = script.manifest.network.any((rule) => rule.allows(uri, method, kind, imageRedirect: redirects > 0));
          // 公网图床可由已授权的图片入口重定向，不接受脚本直接发来的未声明地址。
          if (!declared && (redirects == 0 || payload != _Payload.image || uri.origin == origin)) {
            throw const MangaRemoteException('扩展请求不在允许范围内', code: MangaErrorCode.restricted);
          }
        }
        if (uri.origin != origin) {
          if (sameOriginOnly || _containsCredential(uri, credentials)) throw _unsafe;
          outgoing.remove('authorization');
          outgoing.remove('x-api-key');
          if (!declared) {
            if (config != null && !authenticate || method != 'GET' || body != null) throw _unsafe;
            outgoing.removeWhere((key, _) => key != 'accept' && key != 'accept-encoding');
          }
        }
        if (script != null && uri.scheme == 'http') {
          outgoing.removeWhere((key, _) => !_scriptRedirectHeaders.contains(key) && key != 'referer' && key != 'origin');
          // 降级到明文时不能把签名查询参数借来源头带给图床。
          for (final key in const ['referer', 'origin']) {
            if (outgoing[key] case final value?) {
              outgoing[key] = key == 'origin' ? Uri.parse(value).origin : value.split('?').first;
            }
          }
        }
        // [人工决策-2026-12-24 17:20:00] 会话按每一跳的已授权主机重新匹配，避免把上一站的 Cookie 转交给下一站。
        final actual = {...outgoing};
        final allowSession = declared && uri.scheme == 'https';
        if (allowSession && !sessionRead && sessionSource != null) {
          session = await _session(sessionSource, config, purpose);
          sessionRead = true;
        }
        if (allowSession && session != null && session.isValidAt(_now())) {
          final cookie = session.cookieForHost(uri.host);
          if (cookie != null) {
            actual['cookie'] ??= cookie;
            rememberCookie(cookie);
          }
          if (session.userAgent != null && (cookie != null || uri.origin == origin)) {
            actual['user-agent'] ??= session.userAgent!;
          }
        }
        if (cache != null && script != null && redirects == 0) {
          if (_closed) throw _cancelled;
          cacheKey = cache._key(uri, actual, script.responseEncoding);
          final cached = cache._responses[cacheKey];
          if (cached != null) return cached;
        }
        _checkCooldown(uri.host);
        final source = distribution ? 'catalog' : config?.instanceId ?? script!.manifest.id;
        final slot = _Slot(source, uri.host, cover || payload == _Payload.icon ? MangaPurpose.prefetch : purpose, cancel);
        final MangaRemoteResponse response;
        try {
          try {
            await _acquire(slot, budget - elapsed.elapsed);
          } on TimeoutException {
            if (distribution) throw distributionQueueTimeout;
            rethrow;
          }
          if (_closed || slot.stop.isCompleted) throw _cancelled;
          _checkPolicy(purpose, payload);
          _checkCooldown(uri.host);
          final remaining = budget - elapsed.elapsed;
          if (remaining <= Duration.zero) {
            if (distribution) throw distributionQueueTimeout;
            throw TimeoutException('图源请求超时');
          }
          final now = _now().toUtc();
          final wait = script?.authorize(uri, method, now);
          if (wait != null) {
            // 封面和章节续页等到清单的限频窗口再申请，未发送不算一次调用。等候期间让出网络槽位。
            await _waitForWindow(slot, now, wait, remaining);
            if (_closed || slot.stop.isCompleted) throw _cancelled;
            continue;
          }
          // 锚点交给前台验证窗口，传输只发送路径和查询参数。跳转由外层逐跳验证。
          final wireUri = uri.removeFragment();
          final catalogGet = payload == _Payload.metadata && script != null && method == 'GET' &&
              purpose == MangaPurpose.browse && redirects == 0;
          phase = MangaSendPhase.postSend;
          script?.catalog?._sent(uri, redirects);
          if (distribution) {
            final result = await PluginHubDistribution.readResponse(
              transport, wireUri, timeout: remaining, limit: distributionLimit, headers: actual,
              logUri: _logExtension, cancel: slot.stop.future, progress: progress,
              isChallenge: (head) => _challengeHeader(head.statusCode, head.headers) ||
                  head.statusCode == 200 && _html(head.headers),
            );
            if (_closed || slot.stop.isCompleted) throw _cancelled;
            final head = result.head;
            response = (bytes: result.bytes, headers: head.headers, uri: uri, statusCode: head.statusCode);
            if (head.statusCode == 200 && _identityEncoding(head.headers) && head.contentLength != null &&
                result.bytes.length != head.contentLength && !_needsInteraction(response, payload, false)) {
              throw _invalid;
            }
          } else if (catalogGet) {
            // 只有到达传输层、尚未收到响应头的临时网络错误能取得发送证据。
            // 已收到拒绝、限流或验证头再断流时，不能当作首次连接失败重放。
            final bytes = BytesBuilder(copy: false);
            var received = false;
            try {
              final result = await transport.sendStream(
                method, wireUri, timeout: remaining, limit: metadataLimit, headers: actual, cancel: slot.stop.future,
                logUri: Uri(path: '/manga/script/metadata'),
                onHeaders: (head) {
                  received = true;
                  if (_challengeHeader(head.statusCode, head.headers)) return CampusHttpStreamDecision.reject;
                  return CampusHttpStreamDecision.accept;
                },
                onChunk: bytes.add,
              );
              response = (bytes: bytes.takeBytes(), headers: result.head.headers, uri: uri, statusCode: result.head.statusCode);
            } catch (error, stack) {
              if (!received && !_closed && !slot.stop.isCompleted && error is! http.RequestAbortedException &&
                  (error is TimeoutException || error is SocketException || error is http.ClientException)) {
                final failed = MangaRemoteException(
                  error is TimeoutException ? '图源请求超时' : '无法连接图源，请检查网络和地址',
                  code: error is TimeoutException ? MangaErrorCode.timeout : MangaErrorCode.network,
                  sendPhase: MangaSendPhase.postSend,
                );
                _sentFailures[failed] = uri.origin;
                Error.throwWithStackTrace(failed, stack);
              }
              rethrow;
            }
          } else if (payload == _Payload.metadata) {
            final result = await transport.send(
              method,
              wireUri,
              timeout: remaining,
              limit: metadataLimit,
              headers: actual,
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
            CampusHttpStreamHead? challenged;
            late CampusHttpStreamHead head;
            // 错误正文中途断流时 403 仍是拒绝，503 不能排除验证页，禁止当作断网再投递给备图或中继。
            Never incomplete(int status) => throw status == 403
                ? MangaRemoteException('请检查图源授权', code: MangaErrorCode.unauthorized,
                    statusCode: status, sendPhase: phase)
                : MangaRemoteException('无法确认图源是否需要验证', code: MangaErrorCode.challengeRequired,
                    statusCode: status, sendPhase: phase);
            try {
              final result = await transport.sendStream(
                'GET',
                wireUri,
                timeout: remaining,
                idleTimeout: const Duration(seconds: 10),
                limit: limit,
                headers: actual,
                followRedirects: false,
                cancel: slot.stop.future,
                logUri: script == null ? _logPage : Uri(path: '/manga/script/page'),
                onHeaders: (head) {
                  if (_challengeHeader(head.statusCode, head.headers)) {
                    challenged = head;
                    return CampusHttpStreamDecision.reject;
                  }
                  if (head.statusCode == 403 || _transientStatuses.contains(head.statusCode)) {
                    if ((head.contentLength ?? 0) > limit) incomplete(head.statusCode);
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
              if (inspecting != null && head.contentLength != null && result.receivedBytes != head.contentLength) {
                incomplete(head.statusCode);
              }
              if (challenged == null && head.statusCode == 200 && head.contentLength != null &&
                  result.receivedBytes != head.contentLength) {
                throw _invalid;
              }
            } on _ErrorPrefixRead catch (prefix) {
              head = prefix.head;
            } catch (error) {
              if (_closed || slot.stop.isCompleted) throw _cancelled;
              // 拒收后的流清理也可能超时，仍按原响应头生成手动验证入口。
              if (challenged case final marked?) {
                head = marked;
              } else {
                if (error is http.RequestAbortedException) throw _cancelled;
                if (inspecting case final denied?) incomplete(denied.statusCode);
                rethrow;
              }
            }
            response = (
              bytes: buffer.takeBytes(),
              headers: head.headers,
              uri: uri,
              statusCode: head.statusCode,
            );
          }
          if (_closed || slot.stop.isCompleted) throw _cancelled;
          if (response.statusCode == 429) _limited(_recordCooldown(uri.host, response.headers['retry-after']), sent: true);
          if (!_redirects.contains(response.statusCode) || _challengeHeader(response.statusCode, response.headers)) {
            if (_needsInteraction(response, payload, script != null)) {
              if (distribution) {
                throw MangaRemoteException('扩展分发需要验证', code: MangaErrorCode.challengeRequired,
                    statusCode: response.statusCode, sendPhase: MangaSendPhase.postSend);
              }
              MangaChallengeRequest? challenge;
              if (declared && uri.scheme == 'https' && MangaChallengeRequest.allowsPolicy(network) &&
                  (purpose == MangaPurpose.browse || purpose == MangaPurpose.read)) {
                // 不把换票接口（如 Kavita 的 apiKey）、回显会话或写请求当作 WebView 的 GET 地址。
                final safeGet = method == 'GET' && !_containsCredential(uri, credentials);
                if (script != null && safeGet) {
                  challenge = script.challenge(uri, method);
                } else if (config != null) {
                  challenge = MangaChallengeRequest(
                    sourceId: config.instanceId,
                    sourceName: config.displayName,
                    targetUrl: safeGet ? uri : config.origin,
                    reason: MangaChallengeReason.protectedPage,
                  );
                }
              }
              throw MangaRemoteException('图源需要手动验证', code: MangaErrorCode.challengeRequired,
                statusCode: response.statusCode, challenge: challenge, sendPhase: MangaSendPhase.postSend);
            }
            _checkResponse(response, payload, catalogGet: catalogGet);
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
      if (error is CampusHttpPrivateAddress && config != null && !config.allowPrivateNetwork &&
          uri.origin == config.origin.origin && error.host == uri.host && !isMangaLocalHost(uri.host)) {
        Error.throwWithStackTrace(const MangaServerPrivateAddress(), stack);
      }
      _transportError(error, stack, phase: phase);
    }
  }

  // ClientException、TLS 错误和部分平台的重定向异常可能附带完整 URL。
  static Never _transportError(Object error, StackTrace stack, {MangaSendPhase phase = MangaSendPhase.preSend}) {
    final mapped = switch (error) {
      http.RequestAbortedException() => _cancelled,
      TimeoutException() => MangaRemoteException('图源请求超时', code: MangaErrorCode.timeout, sendPhase: phase),
      CampusHttpPrivateAddress() || FormatException() || ArgumentError() => _unsafe,
      CampusHttpTooLarge() => const MangaRemoteException('图源响应过大', code: MangaErrorCode.budgetExceeded),
      _ => MangaRemoteException('无法连接图源，请检查网络和地址', code: MangaErrorCode.network, sendPhase: phase),
    };
    Error.throwWithStackTrace(mapped, stack);
  }

  static const _errorPrefix = 16 << 10;
  static const _markerTail = 48;
  // IOClient 可能已经解压响应，线上压缩长度不能与解压后的字节数比较。
  static bool _identityEncoding(Map<String, String> headers) =>
      (headers['content-encoding'] ?? 'identity').toLowerCase() == 'identity';

  static bool _html(Map<String, String> headers) {
    final type = headers['content-type']?.toLowerCase();
    return type != null && (type.startsWith('text/html') || type.startsWith('application/xhtml+xml'));
  }

  // [人工决策-2026-12-24 17:20:00] 只识别需要交互的页面。普通 403/503 JSON 和正常的 HTML 图源仍按原路径处理。
  static bool _challengeHeader(int status, Map<String, String> headers) {
    if (headers['cf-mitigated']?.trim().toLowerCase() == 'challenge') return true;
    if (status != 403 && !_transientStatuses.contains(status)) return false;
    final server = headers['server']?.toLowerCase() ?? '';
    return (status == 403 || status == 503) && _html(headers) ||
        server.contains('ddos-guard') || server.contains('akamaighost') ||
        headers.containsKey('x-akamai-error') || headers.containsKey('x-ddos-guard');
  }

  // 正常的站点也会嵌入防护脚本。200 页面只认明确的验证页标记。
  static bool _challengeMarker(String text, int status) =>
      text.contains('_cf_chl_opt') || text.contains('<title>just a moment') ||
      text.contains('<title>ddos-guard') || text.contains('check.ddos-guard.net/check.js') ||
      text.contains('akamai bot manager') || text.contains('errors.edgesuite.net/') ||
      status != 200 && (text.contains('ddos-guard') || text.contains('akamai') ||
          text.contains('/akam/13/') || text.contains('/cdn-cgi/challenge-platform/')) ||
      (status == 403 || status == 503) && (text.contains('<html') || text.contains('<!doctype html') || text.contains('<body'));

  static bool _needsInteraction(MangaRemoteResponse response, _Payload payload, bool script) {
    final status = response.statusCode;
    if (_challengeHeader(status, response.headers)) return true;
    if (status != 403 && !_transientStatuses.contains(status) && status != 200) return false;
    final html = _html(response.headers);
    final error = status != 200;
    final data = response.bytes;
    if (!error && !html && (data.isEmpty || data.first > 32 && data.first != 60)) return false;
    final size = error || html ? _errorPrefix : 256;
    final start = utf8.decode(Uint8List.sublistView(data, 0, data.length.clamp(0, size)), allowMalformed: true)
        .trimLeft().toLowerCase();
    if (_challengeMarker(start, status)) return true;
    return !error && (!script || payload != _Payload.metadata) &&
        (html || start.startsWith('<!doctype html') || start.startsWith('<html'));
  }

  void _checkResponse(MangaRemoteResponse response, _Payload payload, {required bool catalogGet}) {
    final status = response.statusCode;
    if (status == 401 || status == 403) {
      throw MangaRemoteException('请检查图源授权', code: MangaErrorCode.unauthorized, statusCode: status,
          sendPhase: MangaSendPhase.postSend);
    }
    if (status < 200 || status >= 300) {
      final failed = MangaRemoteException('图源请求失败（$status）', code: MangaErrorCode.network,
          statusCode: status, sendPhase: MangaSendPhase.postSend);
      if (catalogGet && _transientStatuses.contains(status)) _sentFailures[failed] = response.uri.origin;
      throw failed;
    }
    if (status != 200 && (status == 206 || payload != _Payload.metadata)) {
      throw MangaRemoteException(_invalid.message, code: _invalid.code, statusCode: status,
          sendPhase: MangaSendPhase.postSend);
    }
    final data = response.bytes;
    final length = int.tryParse(response.headers['content-length'] ?? '');
    if (length != null && data.length != length && _identityEncoding(response.headers)) throw _invalid;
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

  Never _limited(DateTime until, {int? statusCode = 429, bool sent = false}) {
    throw MangaRemoteException(
      mangaRetryMessage(until),
      code: MangaErrorCode.rateLimited,
      retryAt: until,
      statusCode: statusCode,
      sendPhase: sent ? MangaSendPhase.postSend : MangaSendPhase.preSend,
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
    if (!identical(_direct, _lan)) _lan.close();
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
