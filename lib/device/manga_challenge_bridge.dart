import 'dart:async';

import 'package:flutter/services.dart';

import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/network_policy.dart';

final class DeviceMangaChallengeBridge implements MangaChallengeBridgePort {
  DeviceMangaChallengeBridge({required this.network});
  final NetworkPolicy network;
  static const _channel = MethodChannel('superxd/manga_challenge');
  static const _blocked = MangaException(MangaErrorCode.restricted, '当前无法打开验证页');
  static const _unavailable = MangaException(MangaErrorCode.unsupported, '此设备无法打开隔离验证页');
  bool _active = false;

  @override
  Future<MangaChallengeOutcome> open(MangaChallengeRequest request) async {
    if (!request.canOpen(network) || _active) throw _blocked;
    final uri = request.targetUrl;
    final host = uri.host.toLowerCase();
    if (uri.scheme != 'https' || !uri.hasAuthority || host.isEmpty || !MangaChallengeSession.isValidHost(host) ||
        uri.userInfo.isNotEmpty || uri.authority.contains('@') || uri.hasQuery || uri.hasFragment ||
        uri.path.contains('//') || uri.toString().length > 2048 ||
        request.allowedHosts.isEmpty || request.allowedHosts.length > MangaChallengeSession.maxHosts ||
        !request.allowedHosts.contains(host) ||
        request.allowedHosts.any((item) => !MangaChallengeSession.isValidHost(item))) {
      throw _blocked;
    }
    mangaHttpsOrigin(uri.toString(), allowPrivateNetwork: true);
    _active = true;
    try {
      final raw = await _channel.invokeMethod<Object?>('open', {
        'targetUrl': uri.toString(),
        'allowedHosts': request.allowedHosts.toList(),
      }).timeout(const Duration(seconds: 190));
      if (!request.canOpen(network)) return MangaChallengeOutcome.cancelled;
      if (raw is bool) return MangaChallengeOutcome(completed: raw);
      if (raw is Map) {
        final completed = raw['completed'] == true;
        if (!completed) return MangaChallengeOutcome.cancelled;
        final rawCookies = <String, String>{};
        final cookies = raw['cookies'];
        if (cookies is Map) {
          for (final entry in cookies.entries) {
            if (entry.key is String && entry.value is String) {
              rawCookies[entry.key as String] = entry.value as String;
            }
          }
        }
        final session = MangaChallengeSession.sanitize(
          rawCookies: rawCookies,
          allowedHosts: request.allowedHosts,
          rawUserAgent: raw['userAgent'] is String ? raw['userAgent'] as String : null,
        );
        return MangaChallengeOutcome(completed: true, session: session);
      }
      return MangaChallengeOutcome.cancelled;
    } on MissingPluginException {
      throw _unavailable;
    } on PlatformException {
      throw _unavailable;
    } on TimeoutException {
      throw const MangaException(MangaErrorCode.timeout, '验证超时');
    } finally {
      _active = false;
    }
  }
}
