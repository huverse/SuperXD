import 'dart:async';

import 'package:superxd/domain/network_policy.dart';

enum MangaChallengeReason { interaction, protectedPage }

/// 隔离验证窗口返回的白名单域名会话，仅存安全存储并按主机匹配发送，绝不交付扩展脚本。
final class MangaChallengeSession {
  MangaChallengeSession({
    required Map<String, String> cookiesByHost,
    this.userAgent,
    required this.capturedAt,
    required this.expiresAt,
  }) : cookiesByHost = Map.unmodifiable(cookiesByHost);

  static const defaultTtl = Duration(hours: 12);
  static const maxHosts = 16;
  static const maxCookieBytesPerHost = 4096;
  static const maxTotalCookieBytes = 16384;
  static const maxUserAgentLength = 512;
  static final _hostPattern = RegExp(r'^[a-z0-9.-]{1,253}$');
  static final _control = RegExp(r'[\x00-\x1f\x7f]');

  final Map<String, String> cookiesByHost;
  final String? userAgent;
  final DateTime capturedAt;
  final DateTime expiresAt;

  bool get isEmpty => cookiesByHost.isEmpty && (userAgent == null || userAgent!.isEmpty);
  bool isValidAt(DateTime now) => !isEmpty && now.toUtc().isBefore(expiresAt.toUtc());

  String? cookieForHost(String host) => cookiesByHost[host.toLowerCase()];

  static bool isValidHost(String host) =>
      _hostPattern.hasMatch(host) && !host.startsWith('.') && !host.endsWith('.') && !host.contains('..');

  static MangaChallengeSession? sanitize({
    required Map<String, String> rawCookies,
    required Set<String> allowedHosts,
    String? rawUserAgent,
    DateTime? now,
    Duration ttl = defaultTtl,
  }) {
    final normalizedAllowed = {for (final host in allowedHosts) host.toLowerCase()};
    final cleaned = <String, String>{};
    var total = 0;
    for (final entry in rawCookies.entries) {
      if (cleaned.length >= maxHosts) break;
      final host = entry.key.trim().toLowerCase();
      final value = entry.value.trim();
      if (!normalizedAllowed.contains(host) || !isValidHost(host) || value.isEmpty) continue;
      if (value.length > maxCookieBytesPerHost || _control.hasMatch(value)) continue;
      if (total + value.length > maxTotalCookieBytes) continue;
      cleaned[host] = value;
      total += value.length;
    }
    String? ua;
    if (rawUserAgent != null) {
      final trimmed = rawUserAgent.trim();
      if (trimmed.isNotEmpty && trimmed.length <= maxUserAgentLength && !_control.hasMatch(trimmed)) {
        ua = trimmed;
      }
    }
    if (cleaned.isEmpty && ua == null) return null;
    final at = (now ?? DateTime.now()).toUtc();
    return MangaChallengeSession(
      cookiesByHost: cleaned,
      userAgent: ua,
      capturedAt: at,
      expiresAt: at.add(ttl),
    );
  }

  Map<String, Object?> toJson() => {
    'version': 1,
    'cookies': cookiesByHost,
    if (userAgent != null) 'userAgent': userAgent,
    'capturedAt': capturedAt.toUtc().toIso8601String(),
    'expiresAt': expiresAt.toUtc().toIso8601String(),
  };

  static MangaChallengeSession? fromJson(Map<String, Object?> row) {
    if (row['version'] != 1) return null;
    final rawCookies = row['cookies'];
    if (rawCookies is! Map<String, Object?>) return null;
    final capturedAt = DateTime.tryParse(row['capturedAt'] as String? ?? '')?.toUtc();
    final expiresAt = DateTime.tryParse(row['expiresAt'] as String? ?? '')?.toUtc();
    if (capturedAt == null || expiresAt == null || !expiresAt.isAfter(capturedAt)) return null;
    final cookies = <String, String>{};
    var total = 0;
    for (final entry in rawCookies.entries) {
      if (cookies.length >= maxHosts || entry.value is! String) return null;
      final host = entry.key.trim().toLowerCase();
      final value = (entry.value as String).trim();
      if (!isValidHost(host) || value.isEmpty || value.length > maxCookieBytesPerHost || _control.hasMatch(value)) {
        return null;
      }
      total += value.length;
      if (total > maxTotalCookieBytes) return null;
      cookies[host] = value;
    }
    final rawUa = row['userAgent'];
    String? ua;
    if (rawUa != null) {
      if (rawUa is! String) return null;
      final trimmed = rawUa.trim();
      if (trimmed.isEmpty || trimmed.length > maxUserAgentLength || _control.hasMatch(trimmed)) return null;
      ua = trimmed;
    }
    if (cookies.isEmpty && ua == null) return null;
    return MangaChallengeSession(
      cookiesByHost: cookies,
      userAgent: ua,
      capturedAt: capturedAt,
      expiresAt: expiresAt,
    );
  }
}

final class MangaChallengeOutcome {
  const MangaChallengeOutcome({required this.completed, this.session});
  static const cancelled = MangaChallengeOutcome(completed: false);

  final bool completed;
  final MangaChallengeSession? session;
}

/// 仅供前台访问已授权站点。目标来自配置或签名清单，不采纳响应正文或脚本给出的跳转地址。
final class MangaChallengeRequest {
  MangaChallengeRequest({
    required this.sourceId,
    required this.sourceName,
    required this.targetUrl,
    required this.reason,
    this.handle,
    this._operation,
    Set<String>? allowedHosts,
  }) : allowedHosts = Set.unmodifiable({
         for (final host in allowedHosts ?? {targetUrl.host}) host.toLowerCase(),
       });

  final String sourceId;
  final String sourceName;
  final Uri targetUrl;
  final Set<String> allowedHosts;
  final MangaChallengeReason reason;
  final String? handle;
  final String? _operation;

  // [人工决策-2026-12-24 17:20:00] 前台手动验证沿用手动浏览权限，后台任务不创建验证入口。
  static bool allowsPolicy(NetworkPolicy policy) =>
      policy.allows(NetworkService.mangaBrowse) && policy.allows(NetworkService.mangaRemote);

  bool canOpen(NetworkPolicy policy) => allowsPolicy(policy);

  // 仅在本次重跑调用链中传递用户确认。并行搜索、下载、其它版本的脚本拿不到它。
  static final _scope = Object();
  T retry<T>(T Function() operation) => _operation == null
      ? operation()
      : runZoned(operation, zoneValues: {_scope: _Interaction(this)});

  static String? takeInteraction(String sourceId, String Function() operation) {
    final value = Zone.current[_scope];
    if (value is! _Interaction || value.used || value.request.sourceId != sourceId ||
        value.request._operation != operation()) {
      return null;
    }
    value.used = true;
    return value.request.handle;
  }
}

final class _Interaction {
  _Interaction(this.request);
  final MangaChallengeRequest request;
  bool used = false;
}

/// 关闭隔离窗口前仅提取白名单域名的会话并立即销毁窗口数据区，站内会话绝不交给扩展脚本。
abstract interface class MangaChallengeBridgePort {
  Future<MangaChallengeOutcome> open(MangaChallengeRequest request);
}
