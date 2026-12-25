import 'dart:convert';
import 'dart:io';

import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/campus_http.dart' show campusPublicAddress;

enum AnimeMediaFormat { hls, mp4, other, unknown }

enum AnimeMediaResolveStatus { found, cancelled, timedOut, blocked, unsupported, error }

String newAnimeResolveSessionId() => secureRandomBytes(16).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

final class AnimeMediaResolveRequest {
  AnimeMediaResolveRequest({
    String? sessionId,
    required this.episodePageUrl,
    required Set<String> allowedHosts,
    this.sourceId,
    this.cookie,
    this.userAgent,
    this.referer,
    this.useLegacyIframeParser = false,
    this.timeout = const Duration(seconds: 15),
  }) : sessionId = sessionId ?? newAnimeResolveSessionId(),
       allowedHosts = Set.unmodifiable(allowedHosts.map((host) => host.toLowerCase()));

  /// 调用方持有的取消标识。设备端每次执行另生成一次性标识，重用请求也不能接收旧结果。
  final String sessionId;
  final Uri episodePageUrl;
  final Set<String> allowedHosts;
  final String? sourceId;
  final String? cookie;
  final String? userAgent;
  final Uri? referer;
  String? get refererHeader => _refererHeader(referer, episodePageUrl);
  final bool useLegacyIframeParser;
  final Duration timeout;

  bool get isValid =>
      _sessionId.hasMatch(sessionId) &&
      timeout.inMilliseconds >= 1 &&
      timeout <= const Duration(minutes: 1) &&
      allowedHosts.isNotEmpty &&
      allowedHosts.length <= 16 &&
      allowedHosts.every(_publicHost) &&
      campusPublicUrl(episodePageUrl.toString(), allowedHosts: allowedHosts) != null &&
      (referer == null || campusPublicUrl(referer.toString()) != null) &&
      (sourceId == null || sourceId!.length <= 1024) &&
      (cookie == null || _header(cookie, 8192) != null) &&
      (userAgent == null || _header(userAgent, 512) != null);
}

final class AnimeMediaCandidate {
  const AnimeMediaCandidate({
    required this.url,
    required this.format,
    required this.httpMethod,
    required this.discoveredBy,
    this.manifestBody,
    this.origin,
    this.cookie,
    this.referer,
    this.userAgent,
  });

  final Uri url;
  final AnimeMediaFormat format;
  final String httpMethod;

  /// 本机播放与下载直接消费清单，不重放 POST。
  /// 正文仍不可信，取流时须逐项核对子清单、分片、密钥地址及实际连接对端。
  final String? manifestBody;
  final Uri? referer;
  final Uri? origin;
  final String? userAgent;
  final String? cookie;
  final String discoveredBy;

  /// Cookie 只供当前媒体所在站点使用。租约在跨域重定向和子资源请求时另行过滤。
  Map<String, String> get headers => {
    'referer': ?_refererHeader(referer, url),
    'origin': ?origin?.origin,
    'user-agent': ?userAgent,
    'cookie': ?cookie,
  };
}

final class AnimeMediaResolveOutcome {
  const AnimeMediaResolveOutcome({
    required this.status,
    this.candidates = const [],
    required this.elapsedMs,
    this.diagnosticCode,
  });

  final AnimeMediaResolveStatus status;
  final List<AnimeMediaCandidate> candidates;
  final int elapsedMs;
  final String? diagnosticCode;
}

// [人工决策-2026-12-24 17:20:00] 播放与续集可复用隔离观察，规则不能注入脚本。站点验证只由用户交互完成。
abstract interface class AnimeMediaResolvePort {
  bool get isSupported;
  Future<AnimeMediaResolveOutcome> resolve(AnimeMediaResolveRequest request);
  Future<void> cancel(String sessionId);
}

/// 验证窗口关闭后仅在本次工作区按番源、站点留存，禁止写入日志或离线元数据。
final class AnimeSourceVerification {
  const AnimeSourceVerification({required this.cookie, required this.userAgent});

  final String cookie;
  final String userAgent;

  static AnimeSourceVerification? fromReply(Map<Object?, Object?> reply) {
    final cookie = reply['cookie'] == '' ? '' : _header(reply['cookie'], 8192);
    final agent = _header(reply['userAgent'], 512);
    if (cookie == null || agent == null) return null;
    return AnimeSourceVerification(cookie: cookie, userAgent: agent);
  }
}

abstract interface class AnimeSourceVerificationPort implements AnimeMediaResolvePort {
  Future<AnimeSourceVerification?> verifySource(Uri url, {String? sessionId, void Function()? onBackground});
}

extension AnimeInteractiveResolver on AnimeMediaResolvePort {
  Future<AnimeSourceVerification?> verifySource(Uri url, {String? sessionId, void Function()? onBackground}) {
    final resolver = this;
    if (resolver is AnimeSourceVerificationPort) {
      return resolver.verifySource(url, sessionId: sessionId, onBackground: onBackground);
    }
    return Future.value();
  }
}

const _maxManifestBytes = 2 * 1024 * 1024;
final _sessionId = RegExp(r'^[a-zA-Z0-9_.:-]{1,128}$');
final _invalidHeader = RegExp(r'[^\x20-\x7e]');

String? _header(Object? value, int limit) =>
    value is String && value.length <= limit && !_invalidHeader.hasMatch(value) && value.trim().isNotEmpty
    ? value
    : null;

final _label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
final _dnsSuffix = RegExp(r'^[a-z]');
final _authority = RegExp(r'^(https?)://(\[[0-9:.a-fA-F]{2,45}\]|[a-zA-Z0-9.-]{1,253})(?::([0-9]{1,5}))?(?:[/?#]|$)');
final _unsafeUrl = RegExp(r'[\s\\\x00-\x1f\x7f]|%(?![\da-f]{2})|%(?:0[\da-f]|1[\da-f]|7f|5c)', caseSensitive: false);
final _manifestHeader = RegExp(r'^\uFEFF?#EXTM3U(?:\r?\n|$)');

bool _publicHost(String host) {
  if (host.length > 253 || host.contains('%')) return false;
  // 拒绝 WebView 会按八进制、十六进制或省略段还原的歧义数字地址。
  final ip = InternetAddress.tryParse(host);
  if (ip != null) return (host.contains(':') || host == ip.address) && campusPublicAddress(ip);
  if (!host.contains('.')) return false;
  final labels = host.split('.');
  return labels.every(_label.hasMatch) &&
      _dnsSuffix.hasMatch(labels.last) &&
      !const {'localhost', 'local', 'internal', 'lan', 'localdomain', 'home', 'arpa', 'onion'}.contains(labels.last);
}

/// [人工决策-2026-12-24 17:20:00] 只对初始来源页核对授权。媒体允许动态公网 CDN 和自定义端口，代理另查连接对端。
Uri? campusPublicUrl(String value, {Set<String>? allowedHosts, bool allowHttpMedia = true}) {
  if (value.length > 8192 || _unsafeUrl.hasMatch(value)) return null;
  final match = _authority.firstMatch(value);
  if (match == null || !allowHttpMedia && match[1] != 'https') return null;
  final authority = match[2]!.toLowerCase();
  final host = authority.startsWith('[') ? authority.substring(1, authority.length - 1) : authority;
  if (allowedHosts != null && !allowedHosts.contains(host) || !_publicHost(host)) return null;
  final uri = Uri.tryParse(value);
  if (uri == null || uri.host != host || uri.userInfo.isNotEmpty || uri.port < 1 || uri.port > 65535) return null;
  return uri;
}

// 播放页可能带一次性签名。跨站点请求只保留来源和路径，片段从不作为请求头发送。
String? _refererHeader(Uri? source, Uri target) {
  if (source == null) return null;
  if (source.origin == target.origin) return source.removeFragment().toString();
  return '${source.origin}${source.path}';
}

Uri? _referrer(Object? value) => value is String ? campusPublicUrl(value)?.removeFragment() : null;

AnimeMediaCandidate? _readCandidate(Map<Object?, Object?> raw, AnimeMediaResolveRequest request, bool allowHttpMedia) {
  final text = raw['url'];
  final source = raw['discoveredBy'];
  final method = raw['httpMethod'];
  final reportedFormat = raw['format'];
  if (text is! String ||
      !const {'hls', 'mp4', 'other', 'unknown'}.contains(reportedFormat) ||
      source is! String ||
      !const {'fetch', 'xhr', 'dom', 'intercept', 'iframe'}.contains(source) ||
      method is! String ||
      method != 'GET' && method != 'POST') {
    return null;
  }
  final url = campusPublicUrl(text, allowHttpMedia: allowHttpMedia)?.removeFragment();
  if (url == null) return null;
  final body = raw['manifestBody'];
  if (method == 'POST') {
    if (reportedFormat != 'hls' ||
        source != 'fetch' && source != 'xhr' ||
        body is! String ||
        body.length > _maxManifestBytes ||
        !_manifestHeader.hasMatch(body) ||
        utf8.encode(body).length > _maxManifestBytes) {
      return null;
    }
  }
  final path = url.path.toLowerCase();
  final format = switch (reportedFormat) {
    _ when method == 'POST' || path.endsWith('.m3u8') => AnimeMediaFormat.hls,
    _ when path.endsWith('.mp4') => AnimeMediaFormat.mp4,
    'hls' => AnimeMediaFormat.hls,
    'mp4' => AnimeMediaFormat.mp4,
    'other' => AnimeMediaFormat.other,
    _ => AnimeMediaFormat.unknown,
  };
  // 原生仅取目标站的 Cookie，禁止页面向观察桥自行填入。来源与 UA 按请求头格式二次校验。
  final origin = _referrer(raw['origin']);
  return AnimeMediaCandidate(
    url: url,
    format: format,
    httpMethod: method,
    manifestBody: method == 'POST' ? body as String : null,
    referer: _referrer(raw['referer']) ?? request.referer?.removeFragment(),
    origin: origin == null ? null : Uri.parse(origin.origin),
    userAgent: _header(raw['userAgent'], 512) ?? request.userAgent,
    cookie: _header(raw['cookie'], 8192),
    discoveredBy: source,
  );
}

/// 不信任原生回包。限定检查量，按格式稳定分组，同一地址只交付一次。
List<AnimeMediaCandidate> sanitizeAnimeResolveCandidates(
  Iterable<Object?> raw, {
  required AnimeMediaResolveRequest request,
  bool allowHttpMedia = true,
}) {
  if (!request.isValid) return const [];
  final buckets = <AnimeMediaFormat, List<AnimeMediaCandidate>>{};
  for (final item in raw.take(64)) {
    if (item is! Map<Object?, Object?>) continue;
    final candidate = _readCandidate(item, request, allowHttpMedia);
    if (candidate != null) (buckets[candidate.format] ??= []).add(candidate);
  }
  final seen = <Uri>{};
  return List.unmodifiable(
    AnimeMediaFormat.values
        .expand((format) => buckets[format] ?? const <AnimeMediaCandidate>[])
        .where((candidate) => seen.add(candidate.url))
        .take(8),
  );
}

/// 三端只注入宿主随包携带的模板。观察原请求，不再发起网络请求，不访问页面凭据。
const animeMediaObserverScript = r'''(() => {
  'use strict';
  const sessionId = '__ANIME_SESSION__';
  const legacy = __ANIME_LEGACY__;
  const allowHttpMedia = __ANIME_HTTP__;
  const bridge = window.SuperXdAnime || window.webkit?.messageHandlers?.SuperXdAnime;
  if (!bridge || window.__superXdAnimeInstalled) return;
  const send = bridge.postMessage.bind(bridge);
  const stringify = JSON.stringify;
  window.__superXdAnimeInstalled = true;

  const maxBytes = 2097152;
  const header = /^\uFEFF?#EXTM3U(?:\r?\n|$)/;
  const playlistType = /^application\/(?:vnd\.apple\.mpegurl|x-mpegurl)\b/i;
  const mediaPath = /\.(m3u8|mp4)$/i;
  const seen = new Set();
  const report = (address, httpMethod, discoveredBy, body, mime = '', range = false) => {
    try {
      if (!address || address.length > 8192 || seen.size >= 8) return;
      const url = new URL(address, document.baseURI);
      if (url.username || url.password || url.port === '0') return;
      if (url.protocol !== 'https:' && !(allowHttpMedia && url.protocol === 'http:')) return;
      url.hash = '';
      const manifest = typeof body === 'string' && header.test(body);
      const format = manifest || playlistType.test(mime) || /\.m3u8$/i.test(url.pathname) ? 'hls' :
        /\.mp4$/i.test(url.pathname) || /^video\/mp4\b/i.test(mime) ? 'mp4' : 'other';
      if (format === 'other' && discoveredBy !== 'dom' && !range && !/^video\//i.test(mime)) return;
      const message = {__proto__: null, sessionId, url: url.href, httpMethod, format, discoveredBy};
      if (httpMethod !== 'GET') {
        if (httpMethod !== 'POST' || !manifest || body.length > maxBytes ||
            new TextEncoder().encode(body).length > maxBytes) return;
        message.manifestBody = body;
      }
      if (window.location?.href) {
        message.referer = window.location.href.split('#')[0];
        message.origin = window.location.origin;
      }
      message.userAgent = window.navigator?.userAgent;
      const key = httpMethod + ' ' + url.href;
      if (seen.has(key)) return;
      seen.add(key);
      send(stringify(message));
    } catch (_) {}
  };

  // 克隆流只读到清单末尾。普通响应首行不符即停，原始请求照常交给页面。
  let reading = 0;
  const inspect = async (response, method, range) => {
    if (!response.ok || !response.url || (method !== 'GET' && method !== 'POST')) return;
    const mime = response.headers.get('content-type') || '';
    if (method === 'GET') report(response.url, method, 'fetch', null, mime, range || response.status === 206);
    if (reading >= 4 || !response.body || /^video\//i.test(mime) ||
        Number(response.headers.get('content-length')) > maxBytes) return;
    const reader = response.clone().body.getReader();
    reading++;
    try {
      const decoder = new TextDecoder();
      let size = 0;
      let text = '';
      while (true) {
        const chunk = await reader.read();
        if (chunk.done) break;
        size += chunk.value.byteLength;
        if (size > maxBytes) return;
        text += decoder.decode(chunk.value, {stream: true});
        if (text.length >= 9 && !header.test(text)) return;
        if (method === 'GET' && /^#EXTM3U\r?\n/.test(text)) {
          report(response.url, method, 'fetch', text);
          return;
        }
      }
      text += decoder.decode();
      if (header.test(text)) report(response.url, method, 'fetch', text);
    } finally {
      reading--;
      reader.cancel().catch(() => {});
    }
  };
  const byteRange = value => /^\s*bytes\s*=/i.test(value);
  const hasRange = headers => {
    if (!headers) return false;
    if (typeof headers.get === 'function') return byteRange(headers.get('range'));
    const entries = Array.isArray(headers) ? headers : Object.entries(headers);
    return entries.some(([name, value]) => /^range$/i.test(name) && byteRange(value));
  };
  if (typeof window.fetch === 'function') {
    const fetch = window.fetch;
    const methods = new WeakMap();
    window.fetch = function(input, init) {
      const result = fetch.apply(this, arguments);
      try {
        const method = String(init?.method || input?.method || 'GET').toUpperCase();
        const range = hasRange(init?.headers ?? input?.headers);
        result.then(response => {
          methods.set(response, method);
          return inspect(response, method, range);
        }).catch(() => {});
      } catch (_) {}
      return result;
    };
    // 旧 WebView 只有 Response.text()，页面主动取正文时也能捕获 POST 清单。
    const prototype = window.Response?.prototype;
    if (typeof prototype?.text === 'function') {
      const text = prototype.text;
      prototype.text = function() {
        const result = text.apply(this, arguments);
        const method = methods.get(this);
        if (method && this.ok) {
          result.then(body => report(this.url, method, 'fetch', body)).catch(() => {});
        }
        return result;
      };
    }
  }

  if (window.XMLHttpRequest) {
    const prototype = window.XMLHttpRequest.prototype;
    const open = prototype.open;
    const setHeader = prototype.setRequestHeader;
    const requests = new WeakMap();
    if (typeof setHeader === 'function') {
      prototype.setRequestHeader = function(name, value) {
        const result = setHeader.apply(this, arguments);
        const request = requests.get(this);
        if (request && /^range$/i.test(name) && byteRange(value)) request.range = true;
        return result;
      };
    }
    prototype.open = function(method) {
      const result = open.apply(this, arguments);
      if (!requests.has(this)) {
        this.addEventListener('load', () => {
          try {
            if (this.status < 200 || this.status >= 300) return;
            const type = this.responseType;
            let text = !type || type === 'text' ? this.responseText : null;
            if (type === 'arraybuffer' && this.response?.byteLength <= maxBytes) {
              text = new TextDecoder().decode(this.response);
            }
            const request = requests.get(this);
            report(this.responseURL, request.method, 'xhr', text,
              this.getResponseHeader('content-type') || '', request.range || this.status === 206);
          } catch (_) {}
        });
      }
      requests.set(this, {method: String(method).toUpperCase(), range: false});
      return result;
    };
  }

  // 父页只能猜出参数中的媒体地址。先让子页以实际来源和 Cookie 上报，加载失败再用父页兜底。
  const pendingFrames = new Map();
  const inspectPlayer = (address, frame) => {
    if (!address || address.length > 8192 || seen.size >= 8) return;
    try {
      const player = new URL(address, document.baseURI);
      if (player.protocol !== 'https:' && player.protocol !== 'http:') return;
      if (mediaPath.test(player.pathname)) report(player.href, 'GET', 'iframe');
      if (!player.search) return;
      if (frame) {
        const previous = pendingFrames.get(frame);
        if (previous?.address === address || (!previous && pendingFrames.size >= 16)) return;
        if (previous) clearTimeout(previous.timer);
        const timer = setTimeout(() => {
          pendingFrames.delete(frame);
          if (frame.isConnected !== false && frame.getAttribute('src')?.trim() === address) inspectPlayer(address);
        }, 1500);
        pendingFrames.set(frame, {address, timer});
        return;
      }
      // 不猜参数名，兼容绝对、相对地址和多重编码。
      for (const parameter of player.searchParams.values()) {
        let value = parameter.trim();
        for (let depth = 0; depth < (legacy ? 4 : 3); depth++) {
          if (seen.size >= 8) return;
          if (!/^(?:https?%3a)?%2f/i.test(value) && /\.(?:m3u8|mp4)(?:[?#\s"'<>]|$)/i.test(value)) {
            const links = value.match(/(?:https?:)?\/\/[^\s"'<>]+/gi);
            for (const link of links || [value]) {
              try {
                const target = new URL(link, player);
                if (mediaPath.test(target.pathname)) report(target.href, 'GET', 'iframe');
              } catch (_) {}
            }
            break;
          }
          if (!value.includes('%')) break;
          try { value = decodeURIComponent(value); } catch (_) { break; }
        }
      }
    } catch (_) {}
  };
  const selector = 'video,source,iframe';
  const scan = (element, loaded = false) => {
    if (seen.size >= 8 || !element.matches?.(selector)) return;
    // 离屏观察窗口没有可见区域，懒加载的播放器可能永远不触发。
    if (element.tagName === 'IFRAME' && element.loading === 'lazy') element.loading = 'eager';
    const address = loaded ? element.currentSrc : element.getAttribute('src')?.trim();
    if (!address) return;
    if (element.tagName === 'IFRAME') inspectPlayer(address, element);
    else if (element.tagName !== 'SOURCE' || element.parentElement?.tagName !== 'PICTURE') {
      report(address, 'GET', 'dom', null, element.type);
    }
  };
  const subtree = root => {
    if (seen.size >= 8) return;
    scan(root);
    root.querySelectorAll?.(selector).forEach(element => scan(element));
  };
  new MutationObserver(changes => {
    for (const change of changes) {
      if (change.type === 'attributes') scan(change.target);
      else change.addedNodes.forEach(subtree);
    }
  }).observe(document, {subtree: true, childList: true, attributes: true, attributeFilter: ['src']});
  document.addEventListener('loadedmetadata', event => scan(event.target, true), true);
  inspectPlayer(window.location?.href);
  subtree(document);
})();''';
