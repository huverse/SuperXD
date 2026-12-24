import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/domain/anime_cast_port.dart';
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_http.dart' show campusPublicPeer;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/share_card.dart';

final _lease = RegExp(
  r'^http://127\.0\.0\.1:([1-9][0-9]{0,4})/[a-zA-Z0-9_-]{22}/[a-zA-Z0-9_-]{22}/0\.'
  r'(?:m3u8|mp4|m4s|mp3|aac|m4a|webm|mkv|flv|ts|vtt|ac3|mov|bin)$',
  caseSensitive: false,
);
final _digest = RegExp(r'^[a-f0-9]{64}$');
final _private = RegExp(
  r'cookie|token|authorization|bearer|password|secret|sessionid|(?:api|access)[_-]?key',
  caseSensitive: false,
);
final _invalid = RegExp(r'[\x00-\x1f\x7f\\]');

bool _validLease(String url) {
  final port = _lease.firstMatch(url)?[1];
  return port != null && int.parse(port) <= 65535;
}

/// 回环只接受 AnimeMediaGateway 生成的根资源，分片和密钥不能独立交给播放器。
/// 离线文件只接受应用私有下载目录下已发布的正片，不解析 file URI。
Future<bool> isAnimePlaybackSource(String url, Directory offlineRoot) async {
  if (url.isEmpty || url.length > 4096 || _invalid.hasMatch(url)) return false;
  if (url.startsWith('http://')) return _validLease(url);
  if (!p.isAbsolute(url) ||
      p.normalize(url) != url ||
      offlineRoot.path != p.join(offlineRoot.parent.parent.parent.path, 'toolbox', 'anime', 'downloads') ||
      !p.isWithin(offlineRoot.path, url)) {
    return false;
  }
  final media = File(url);
  final folder = media.parent;
  if (folder.parent.path != offlineRoot.path ||
      !_digest.hasMatch(p.basename(folder.path)) ||
      !const {'video.mp4', 'playlist.m3u8'}.contains(p.basename(url))) {
    return false;
  }
  try {
    // 从应用根目录向下逐层拒绝链接，含 toolbox、anime、downloads 和单集目录。
    for (final dir in [offlineRoot.parent.parent, offlineRoot.parent, offlineRoot, folder]) {
      if (await FileSystemEntity.type(dir.path, followLinks: false) != FileSystemEntityType.directory) return false;
    }
    return await FileSystemEntity.type(url, followLinks: false) == FileSystemEntityType.file;
  } on FileSystemException {
    return false;
  }
}

final class DeviceAnimeCast implements AnimeCastPort {
  DeviceAnimeCast({required this.offlineRoot, Future<List<InternetAddress>> Function(String)? lookup})
    : _lookup = lookup ?? InternetAddress.lookup;

  final Directory offlineRoot;
  final Future<List<InternetAddress>> Function(String) _lookup;
  static const _channel = MethodChannel('superxd/anime_cast');
  static int _serial = 0, _newest = 0;
  static DeviceAnimeCast? _active;
  final int _id = ++_serial;
  final _failures = StreamController<void>.broadcast();
  final _casting = StreamController<bool>.broadcast();
  final _commands = AnimeSyncLock();
  bool _disposed = false, _started = false;
  Future<void>? _closing;

  @override
  bool get syncPlayback => campusIsOhos;
  @override
  Stream<void> get failures => _failures.stream;
  @override
  Stream<bool> get casting => _casting.stream;

  static Future<void> _onEvent(MethodCall call) async {
    final owner = _active;
    if (owner == null || owner._disposed || call.arguments != owner._id) return;
    switch (call.method) {
      case 'casting':
        owner._casting.add(true);
      case 'castEnded':
        owner._casting.add(false);
      case 'castFailed':
        owner._casting.add(false);
        owner._failures.add(null);
    }
  }

  Map<String, Object> _metadata(AnimeCastMedia media) {
    if (!_digest.hasMatch(media.assetId) ||
        media.duration.isNegative ||
        media.position.isNegative ||
        !media.rate.isFinite ||
        media.rate < .125 ||
        media.rate > 3) {
      throw const FormatException('投屏状态无效');
    }
    return {
      'sessionId': _id,
      'assetId': media.assetId,
      'title': isPublicAnimeLabel(media.title, maxLength: 160) && !_private.hasMatch(media.title) ? media.title : '动漫',
      'subtitle': isPublicAnimeLabel(media.subtitle, maxLength: 96) && !_private.hasMatch(media.subtitle)
          ? media.subtitle
          : '',
      'duration': media.duration.inMilliseconds,
      'position': media.position.inMilliseconds,
      'rate': media.rate,
      'playing': media.playing,
      'url': media.url,
    };
  }

  // [人工决策-2026-12-24 17:20:00] 直链保留签名查询参数。仅对外播开放，鸿蒙状态与 AirPlay 不携带上游请求。
  Future<String?> _external(AnimeCastMedia media) async {
    final local = media.url.startsWith('/');
    final lease = _validLease(media.url);
    final args = <String, Object>{if (campusIsIos) 'player': media.player.name};
    if (local) {
      if (media.remoteUrl != null || !await isAnimePlaybackSource(media.url, offlineRoot)) return 'failed';
      if (!media.url.endsWith('/video.mp4')) return 'unsupported';
      if (campusIsAndroid) {
        args['url'] = media.url;
      } else {
        final uri = media.mediaUri;
        if (uri == null || !_validLease(uri) || !uri.endsWith('/0.mp4')) return 'failed';
        args['url'] = uri;
      }
    } else if (lease && media.remoteUrl == null) {
      args['url'] = media.url;
    } else {
      if (!lease && media.remoteUrl != null) return 'failed';
      final raw = media.remoteUrl?.toString() ?? media.url;
      final uri = campusPublicUrl(raw);
      if (uri == null || uri.hasFragment) return 'failed';
      final addresses = await _lookup(uri.host).timeout(const Duration(seconds: 5));
      if (addresses.isEmpty || !addresses.every(campusPublicPeer)) return 'failed';
      args['url'] = raw;
      // 只传公开请求头。Cookie、授权和插件自定义字段始终留在本机。
      for (final entry in media.headers.entries) {
        final value = entry.value;
        switch (entry.key.toLowerCase()) {
          case 'referer':
            final referer = campusPublicUrl(value);
            if (referer != null) args['referer'] = '${referer.origin}${referer.path}';
          case 'user-agent':
            if (value.length <= 512 && value.trim().isNotEmpty && !RegExp(r'[^\x20-\x7e]').hasMatch(value)) {
              args['userAgent'] = value;
            }
        }
      }
    }
    if (_disposed || media.isCurrent?.call() == false) return 'failed';
    return _channel.invokeMethod<String>('openExternalPlayer', args).timeout(const Duration(seconds: 5));
  }

  Future<String?> _send(String method, AnimeCastMedia media) async {
    if (_disposed || campusOs == CampusOs.other) return 'unsupported';
    if (method == 'openExternalPlayer') return _external(media);
    if (!await isAnimePlaybackSource(media.url, offlineRoot)) return 'failed';
    if (_disposed || media.isCurrent?.call() == false) return 'failed';
    if (campusIsIos) {
      // AirPlay 只切换系统输出，不把地址和元数据交给选择器。
      return _channel.invokeMethod<String>(method).timeout(const Duration(seconds: 5));
    }
    if (media.url.startsWith('/') && media.url.endsWith('/playlist.m3u8')) return 'unsupported';
    if (_id < _newest) return 'unsupported';
    final data = _metadata(media);
    final mediaUri = media.mediaUri;
    final offline = media.url.startsWith('/') && media.url.endsWith('/video.mp4');
    if (method == 'openCastPicker' && offline) {
      if (mediaUri == null ||
          !mediaUri.startsWith('http://') ||
          !mediaUri.endsWith('/0.mp4') ||
          !_validLease(mediaUri)) {
        return 'failed';
      }
      data['mediaUri'] = mediaUri;
    } else if (mediaUri != null) {
      return 'failed';
    }
    if (!_started) {
      _started = true;
      _newest = _id;
      _active = this;
      _channel.setMethodCallHandler(_onEvent);
    }
    return _channel.invokeMethod<String>(method, data).timeout(const Duration(seconds: 10));
  }

  @override
  Future<AnimeCastResult> open(AnimeCastMedia media) => _commands.synchronized(() async {
    final external = campusIsAndroid || campusIsIos && media.player != AnimeExternalPlayer.system;
    try {
      final result = await _send(external ? 'openExternalPlayer' : 'openCastPicker', media);
      if (_disposed) return AnimeCastResult.failed;
      return switch (result) {
        'ok' => external ? AnimeCastResult.external : AnimeCastResult.opened,
        'unsupported' => AnimeCastResult.unsupported,
        _ => AnimeCastResult.failed,
      };
    } on MissingPluginException {
      return AnimeCastResult.unsupported;
    } catch (error, stack) {
      campusLog('[AnimeCast] action=open errorType=${error.runtimeType}\n$stack');
      return AnimeCastResult.failed;
    }
  });

  @override
  Future<void> updatePlayback(AnimeCastMedia media) => _commands.synchronized(() async {
    if (!syncPlayback || _disposed) return;
    try {
      final result = await _send('updatePlayback', media);
      if (!_disposed && result != 'ok' && result != 'unsupported') throw StateError('投屏状态同步失败');
    } on MissingPluginException {
      // 旧宿主仍允许本机继续播放。
    }
  });

  @override
  Future<void> dispose() => _closing ??= _close();

  Future<void> _close() async {
    _disposed = true;
    if (_active == this) {
      _active = null;
      _channel.setMethodCallHandler(null);
    }
    unawaited(_casting.close());
    unawaited(_failures.close());
    if (!_started) return;
    try {
      final result = await _channel
          .invokeMethod<String>('dispose', {'sessionId': _id})
          .timeout(const Duration(seconds: 5));
      if (result != 'ok' && result != 'unsupported') throw StateError('释放投屏会话失败');
    } on MissingPluginException {
      // 宿主未提供此能力。
    }
  }
}
