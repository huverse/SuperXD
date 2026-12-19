import 'dart:async';

import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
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
    final provider = MangaTrackerProvider.callbackProvider(uri);
    if (provider == null || raw.split(RegExp('[?#]')).first != provider.oauthRedirect.toString()) return null;
    return uri;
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
      return _decode(await _channel.invokeMethod<Object>('takePending').timeout(const Duration(seconds: 3)));
    } on MissingPluginException {
      // 桌面环境可手动粘贴回调。
      return null;
    } catch (error, stack) {
      campusLog('[MangaOAuth] action=takePending errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }
}
