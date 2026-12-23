import 'dart:convert';

import 'package:superxd/domain/campus_crypto.dart';

enum AnimeMediaFormat { hls, mp4, other, unknown }

enum AnimeMediaResolveStatus { found, cancelled, timedOut, blocked, unsupported, error }

String newAnimeResolveSessionId() =>
    secureRandomBytes(16).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

final class AnimeMediaResolveRequest {
  AnimeMediaResolveRequest({
    String? sessionId,
    required this.episodePageUrl,
    required Set<String> allowedHosts,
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
  final String? userAgent;
  final Uri? referer;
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
      (referer == null || campusPublicUrl(referer.toString(), allowedHosts: allowedHosts) != null) &&
      (userAgent == null || _userAgent.hasMatch(userAgent!) && userAgent!.trim().isNotEmpty);
}

final class AnimeMediaCandidate {
  const AnimeMediaCandidate({
    required this.url,
    required this.format,
    required this.httpMethod,
    required this.discoveredBy,
    this.manifestBody,
    this.referer,
    this.userAgent,
  });

  final Uri url;
  final AnimeMediaFormat format;
  final String httpMethod;

  /// 仅供本机播放器读取，不能重放原请求或继承页面凭据。
  /// 正文仍不可信，取流时须逐项核对子清单、分片、密钥地址及实际连接对端。
  final String? manifestBody;
  final Uri? referer;
  final String? userAgent;
  final String discoveredBy;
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

// [人工决策-2026-12-23 19:05:06] D5 仅前台手动触发隔离观察，规则没有脚本入口，也拿不到 WebView 会话。
abstract interface class AnimeMediaResolvePort {
  bool get isSupported;
  Future<AnimeMediaResolveOutcome> resolve(AnimeMediaResolveRequest request);
  Future<void> cancel(String sessionId);
}

const _maxManifestBytes = 2 * 1024 * 1024;
final _sessionId = RegExp(r'^[a-zA-Z0-9_.:-]{1,128}$');
final _userAgent = RegExp(r'^[\x20-\x7e]{1,512}$');
final _label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
final _dnsSuffix = RegExp(r'^[a-z]');
final _authority = RegExp(r'^(https?)://([a-zA-Z0-9.-]{1,253})(?::([0-9]{1,5}))?(?:[/?#]|$)');
final _unsafeUrl = RegExp(r'[\s\\\x00-\x1f\x7f]|%(?![\da-f]{2})|%(?:0[\da-f]|1[\da-f]|7f|5c)', caseSensitive: false);
final _directPath = RegExp(r'\.(?:m3u8|mp4)$', caseSensitive: false);
final _manifestHeader = RegExp(r'^\uFEFF?#EXTM3U(?:\r?\n|$)');

bool _publicHost(String host) {
  if (host.length > 253 || !host.contains('.')) return false;
  final labels = host.split('.');
  // WebView 会把十六进制、八进制和省略段的数字主机还原为 IP。此端口只授权完整 DNS 名。
  return labels.every(_label.hasMatch) &&
      _dnsSuffix.hasMatch(labels.last) &&
      !const {'localhost', 'local', 'internal', 'lan', 'localdomain', 'home', 'arpa', 'onion'}.contains(labels.last);
}

/// 先核对原始 authority，再按确切主机授权。仅做 URL 层判断，后续代理取流仍须核对连接对端。
Uri? campusPublicUrl(String value, {required Set<String> allowedHosts, bool allowHttpMedia = false}) {
  if (value.length > 8192 || _unsafeUrl.hasMatch(value)) return null;
  final match = _authority.firstMatch(value);
  if (match == null) return null;
  final host = match[2]!.toLowerCase();
  final secure = match[1] == 'https';
  if (!allowedHosts.contains(host) || !_publicHost(host) ||
      match[3] != null && match[3] != (secure ? '443' : '80')) {
    return null;
  }
  final uri = Uri.tryParse(value);
  if (uri == null || uri.host != host || uri.userInfo.isNotEmpty || uri.authority.contains('@') ||
      !secure && (!allowHttpMedia || !_directPath.hasMatch(uri.path))) {
    return null;
  }
  return uri;
}

AnimeMediaCandidate? _readCandidate(
  Map<Object?, Object?> raw,
  AnimeMediaResolveRequest request,
  bool allowHttpMedia,
) {
  final text = raw['url'];
  final source = raw['discoveredBy'];
  final method = raw['httpMethod'];
  final reportedFormat = raw['format'];
  if (text is! String || !const {'hls', 'mp4', 'other', 'unknown'}.contains(reportedFormat) ||
      source is! String || !const {'fetch', 'xhr', 'dom', 'intercept', 'iframe'}.contains(source) ||
      source == 'iframe' && !request.useLegacyIframeParser ||
      method is! String || method != 'GET' && method != 'POST') {
    return null;
  }
  final url = campusPublicUrl(
    text,
    allowedHosts: request.allowedHosts,
    allowHttpMedia: allowHttpMedia && method == 'GET',
  )?.removeFragment();
  if (url == null) return null;
  final body = raw['manifestBody'];
  if (method == 'POST') {
    if (reportedFormat != 'hls' || source != 'fetch' && source != 'xhr' ||
        body is! String || body.length > _maxManifestBytes ||
        !_manifestHeader.hasMatch(body) || utf8.encode(body).length > _maxManifestBytes) {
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
  // 不接受网页伪造的头、Cookie、诊断信息。回放只沿用宿主核准的头。
  return AnimeMediaCandidate(
    url: url,
    format: format,
    httpMethod: method,
    manifestBody: method == 'POST' ? body as String : null,
    referer: url.scheme == 'https' ? request.referer?.removeFragment() : null,
    userAgent: request.userAgent,
    discoveredBy: source,
  );
}

/// 不信任原生回包。限定检查量，按格式稳定分组，同一地址只交付一次。
List<AnimeMediaCandidate> sanitizeAnimeResolveCandidates(
  Iterable<Object?> raw, {
  required AnimeMediaResolveRequest request,
  bool allowHttpMedia = false,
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

/// 三端校验模板摘要后只替换十六进制会话号和布尔开关。只旁观原请求，不读凭据、不另发请求。
/// 变更模板须同步三端 SHA-256，见 tool/ohos/test_anime_resolve.mjs。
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
  const seen = new Set();
  const report = (address, httpMethod, discoveredBy, body, mime = '') => {
    try {
      if (!address || address.length > 8192 || seen.size >= 8) return;
      const url = new URL(address, document.baseURI);
      if (url.username || url.password || url.port) return;
      if (url.protocol !== 'https:' && !(allowHttpMedia && url.protocol === 'http:' &&
          httpMethod === 'GET' && /\.(m3u8|mp4)$/i.test(url.pathname))) return;
      const manifest = typeof body === 'string' && header.test(body);
      const format = manifest || /\.m3u8$/i.test(url.pathname) ? 'hls' :
        /\.mp4$/i.test(url.pathname) || /^video\/mp4\b/i.test(mime) ? 'mp4' : 'other';
      if (format === 'other' && discoveredBy !== 'dom') return;
      const message = {__proto__: null, sessionId, url: url.href, httpMethod, format, discoveredBy};
      if (httpMethod !== 'GET') {
        if (httpMethod !== 'POST' || !manifest || body.length > maxBytes ||
            new TextEncoder().encode(body).length > maxBytes) return;
        message.manifestBody = body;
      }
      const key = httpMethod + ' ' + url.href;
      if (seen.has(key)) return;
      seen.add(key);
      send(stringify(message));
    } catch (_) {}
  };

  // 流式读取克隆分支。首行不符即停，不把媒体文件或超大响应读入内存。
  let reading = 0;
  const inspect = async (response, method) => {
    if (!response.ok || !response.url || (method !== 'GET' && method !== 'POST')) return;
    const mime = response.headers.get('content-type') || '';
    if (method === 'GET') report(response.url, method, 'fetch', null, mime);
    if (reading >= 4 || !response.body || /^video\/mp4\b/i.test(mime) ||
        Number(response.headers.get('content-length')) > maxBytes) return;
    const reader = response.clone().body.getReader();
    reading++;
    try {
      const decoder = new TextDecoder('utf-8', {fatal: true});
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
  if (typeof window.fetch === 'function') {
    const fetch = window.fetch;
    window.fetch = function(input, init) {
      const result = fetch.apply(this, arguments);
      try {
        const method = String(init?.method || input?.method || 'GET').toUpperCase();
        result.then(response => inspect(response, method)).catch(() => {});
      } catch (_) {}
      return result;
    };
  }

  if (window.XMLHttpRequest) {
    const prototype = window.XMLHttpRequest.prototype;
    const open = prototype.open;
    const methods = new WeakMap();
    prototype.open = function(method) {
      const result = open.apply(this, arguments);
      if (!methods.has(this)) {
        this.addEventListener('load', () => {
          try {
            if (this.status < 200 || this.status >= 300) return;
            const type = this.responseType;
            let text = !type || type === 'text' ? this.responseText : null;
            if (type === 'arraybuffer' && this.response?.byteLength <= maxBytes) {
              text = new TextDecoder().decode(this.response);
            }
            report(this.responseURL, methods.get(this), 'xhr', text, this.getResponseHeader('content-type') || '');
          } catch (_) {}
        });
      }
      methods.set(this, String(method).toUpperCase());
      return result;
    };
  }

  const selector = legacy ? 'video,video source,iframe' : 'video,video source';
  const scan = (element, loaded = false) => {
    if (!element.matches?.(selector)) return;
    const frame = element.tagName === 'IFRAME';
    const address = loaded ? element.currentSrc : element.getAttribute('src')?.trim();
    if (address) report(address, 'GET', frame ? 'iframe' : 'dom', null, element.type);
    if (frame && legacy && address && address.length <= 8192) {
      try {
        const player = new URL(address, document.baseURI);
        if (player.protocol !== 'https:') return;
        for (const name of ['url', 'src', 'file']) {
          const link = player.searchParams.get(name);
          if (link && /^https?:\/\//i.test(link)) report(link, 'GET', 'iframe');
        }
      } catch (_) {}
    }
  };
  const subtree = root => {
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
  subtree(document);
})();''';
