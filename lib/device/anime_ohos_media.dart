import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:superxd/device/anime_cast.dart';
import 'package:superxd/domain/anime_ohos_media_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';

final class DeviceAnimeOhosMedia implements AnimeOhosMediaPort {
  DeviceAnimeOhosMedia({required this.offlineRoot});

  final Directory offlineRoot;
  static const _channel = MethodChannel('superxd/anime_ohos_media');
  // 原生仅持有一个 EventSink。切源时共用一次 listen，最后一路离开才 cancel。
  static final _nativeEvents = const EventChannel(
    'superxd/anime_ohos_media/events',
  ).receiveBroadcastStream();
  static int _nextId = 0;
  final int _id = ++_nextId;
  final _events = StreamController<Map<Object?, Object?>>.broadcast();
  final _cancel = Completer<void>();
  StreamSubscription<Object?>? _subscription;
  bool _started = false;
  bool _ready = false;
  Future<void>? _closing;

  @override
  Stream<Map<Object?, Object?>> get events => _events.stream;

  @override
  Future<Map<Object?, Object?>> create(String url) async {
    if (_started || _cancel.isCompleted) throw StateError('播放会话已使用');
    _started = true;
    try {
      if (!campusIsOhos ||
          !(url.startsWith('http://127.0.0.1:') ||
              url.startsWith('/') && url.endsWith('/video.mp4')) ||
          !await isAnimePlaybackSource(url, offlineRoot)) {
        throw const FormatException('播放地址无效');
      }
      if (_cancel.isCompleted) throw StateError('播放已取消');
      _subscription = _nativeEvents.listen(
        (Object? value) {
          if (!_cancel.isCompleted &&
              value is Map<Object?, Object?> &&
              value['id'] == _id) {
            _events.add(value);
          }
        },
        onError: (Object error, StackTrace stack) {
          campusLog(
            '[AnimeMedia] action=event errorType=${error.runtimeType}\n$stack',
          );
          if (!_cancel.isCompleted) _events.add(const {'error': true});
        },
      );
      // 首轮打开和不支持超分时的普通策略重开各有 20 秒预算。
      final reply = await Future.any([
        _channel.invokeMapMethod<Object?, Object?>('create', {
          'id': _id,
          'url': url,
        }),
        _cancel.future.then<Map<Object?, Object?>?>((_) => null),
      ]).timeout(const Duration(seconds: 44));
      if (_cancel.isCompleted ||
          reply == null ||
          reply['id'] != _id ||
          reply['textureId'] is! int ||
          (reply['textureId'] as int) < 0) {
        throw StateError('播放器初始化失败');
      }
      _ready = true;
      return reply;
    } catch (_) {
      try {
        await dispose();
      } catch (error, stack) {
        campusLog(
          '[AnimeMedia] action=release_failed_open errorType=${error.runtimeType}\n$stack',
        );
      }
      rethrow;
    }
  }

  void _requireReady() {
    if (!_ready || _cancel.isCompleted) throw StateError('播放器尚未就绪');
  }

  @override
  Future<double> setRate(double rate) async {
    _requireReady();
    final reply = await _channel
        .invokeMapMethod<Object?, Object?>('setRate', {'rate': rate, 'id': _id})
        .timeout(const Duration(seconds: 5));
    final applied = reply?['appliedRate'];
    if (applied is! num ||
        !applied.isFinite ||
        applied < 0.125 ||
        applied > 4) {
      throw const FormatException('播放器倍速回执无效');
    }
    return applied.toDouble();
  }

  @override
  Future<void> command(
    String method, [
    Map<String, Object> arguments = const {},
  ]) async {
    _requireReady();
    if (!const {
      'play',
      'pause',
      'seek',
      'setVolume',
      'selectAudioTrack',
      'setSuperResolution',
      'setVideoWindowSize',
    }.contains(method)) {
      throw ArgumentError('未知的播放指令');
    }
    await _channel
        .invokeMethod<void>(method, {...arguments, 'id': _id})
        .timeout(const Duration(seconds: 5));
  }

  @override
  Future<void> dispose() => _closing ??= _close();

  Future<void> _close() async {
    _cancel.complete();
    final subscription = _subscription;
    await Future.wait([
      _events.close(),
      if (subscription != null) ...[
        subscription.cancel(),
        _channel
            .invokeMethod<void>('dispose', {'id': _id})
            .timeout(const Duration(seconds: 4)),
      ],
    ]);
  }
}
