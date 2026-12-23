import 'dart:async';

import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_tracker_models.dart';

final class DeviceMangaOAuthCallback implements MangaOAuthCallbackPort {
  const DeviceMangaOAuthCallback();

  static const _channel = MethodChannel('superxd/manga_oauth');
  static final _events = StreamController<Uri>.broadcast(
    onListen: () => _channel.setMethodCallHandler(_receive),
    onCancel: () => _channel.setMethodCallHandler(null),
  );

  static Uri? _decode(Object? raw) {
    if (raw is! String || raw.length > 8192 || RegExp(r'[\x00-\x20\x7f]').hasMatch(raw)) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null) return null;
    // 先核对未经 Uri 归一化的路径，避免上级目录、空端口等被折叠为允许的入口。
    final head = raw.split(RegExp('[?#]')).first;
    if (head == animeBangumiRedirect) return parseAnimeBangumiCallback(raw);
    if (head == 'superxd-plugins://add-repo' && raw.length <= 4096) {
      if (RegExp(r'\\|%(?![0-9a-fA-F]{2})').hasMatch(raw)) return null;
      return parseAnimeAddRepoLink(uri) != null ? uri : mangaRepoLinkFromPluginCenter(uri);
    }
    final provider = MangaTrackerProvider.callbackProvider(uri);
    if (provider != null && head == provider.oauthRedirect.toString()) return uri;
    if (raw.length > 4096 || (head != 'superxd-manga://add-repo' && head != 'superxd-manga://add-repo/')) return null;
    return parseMangaAddRepoLink(uri) == null ? null : uri;
  }

  static Future<void> _receive(MethodCall call) async {
    if (call.method != 'callback') return;
    final uri = _decode(call.arguments);
    if (uri != null) _events.add(uri);
  }

  @override
  Stream<Uri> get callbacks => _events.stream;

  @override
  Future<Uri?> takePendingCallback() async {
    try {
      final pending = await _channel.invokeMethod<Object>('takePending').timeout(const Duration(seconds: 3));
      // 旧宿主返回单条。三端新宿主一次交接四类各至多四条，沿已订阅的通道依次分流。
      if (pending is! List<Object?>) return _decode(pending);
      final delivered = <Uri>{};
      for (final raw in pending.take(16)) {
        final uri = _decode(raw);
        if (uri != null && delivered.add(uri)) _events.add(uri);
      }
      return null;
    } on MissingPluginException {
      // 桌面环境可手动粘贴回调。
      return null;
    } catch (error, stack) {
      campusLog('[MangaOAuth] action=takePending errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }
}
