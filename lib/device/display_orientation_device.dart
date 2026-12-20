import 'package:flutter/services.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';

// [人工决策-2026-12-18 17:20:23] 5A 主窗口统一仲裁。鸿蒙将横屏意图传给原生窗口策略，保留折叠、多窗口判断。
class DeviceDisplayOrientation implements DisplayOrientationPort {
  DeviceDisplayOrientation({required this.setOhosCinemaLandscape});

  final Future<void> Function(bool landscape) setOhosCinemaLandscape;
  static const _native = MethodChannel('superxd/native_ui');
  static const _antiPeep = MethodChannel('superxd/anti_peep');
  final _lock = Lock();
  final _stack = <_Lease>[];
  final _private = Set<Object>.identity();

  @override
  DisplayLease acquire(Object owner, DisplayOrientationRequest orientation, DisplayUiChrome chrome) {
    final lease = _Lease(this, owner, orientation, chrome);
    _stack.add(lease);
    lease.ready = _lock.synchronized(() async {
      if (_stack.lastOrNull != lease) return;
      try {
        await _apply();
      } catch (error, stack) {
        try {
          await _remove(lease);
        } catch (rollback, trace) {
          campusLog('[Display] action=rollback errorType=${rollback.runtimeType}\n$trace');
        }
        Error.throwWithStackTrace(error, stack);
      }
    });
    return lease;
  }

  Future<void> _remove(_Lease lease) async {
    final top = _stack.lastOrNull == lease;
    if (!_stack.remove(lease)) return;
    await Future.wait([
      if (top) _apply(),
      if (!_stack.any((item) => identical(item.owner, lease.owner))) _privacy(lease.owner, false),
    ]);
  }

  Future<void> _apply() async {
    final top = _stack.lastOrNull;
    final orientation = top?.orientation ?? DisplayOrientationRequest.portraitLocked;
    final chrome = top?.chrome ?? DisplayUiChrome.edgeToEdge;
    // 其中一项失败也要尝试恢复另一项，等待两项都已结束才能交给下一位。
    await Future.wait([
      SystemChrome.setEnabledSystemUIMode(chrome == DisplayUiChrome.immersiveSticky ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge),
      if (campusIsOhos)
        setOhosCinemaLandscape(orientation == DisplayOrientationRequest.landscape)
      else
        SystemChrome.setPreferredOrientations(switch (orientation) {
          DisplayOrientationRequest.landscape => const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
          DisplayOrientationRequest.portraitLocked => const [DeviceOrientation.portraitUp],
          DisplayOrientationRequest.reversePortrait => [campusIsIos ? DeviceOrientation.portraitUp : DeviceOrientation.portraitDown],
          DisplayOrientationRequest.free => const [],
        }),
    ]);
  }

  @override
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed) =>
      _lock.synchronized(() => _privacy(owner, suppressed));

  Future<void> _privacy(Object owner, bool suppressed) async {
    if (_private.contains(owner) == suppressed) return;
    // 完成原生确认才提交计数，开启失败不能让后续页面误认为已受保护。
    if (campusIsAndroid && (suppressed ? _private.isEmpty : _private.length == 1)) {
      await _native.invokeMethod<void>('setPrivacyMode', {'enabled': suppressed});
    }
    if (campusIsOhos) {
      // 鸿蒙窗口租约与防窥订阅独立计数。释放失败也已归还引用，下次开启必须重新确认。
      if (!suppressed) {
        _private.remove(owner);
        if (_private.isEmpty) await _antiPeep.invokeMethod<bool>('popPrivacy', 'display');
        return;
      }
      if (_private.isEmpty && await _antiPeep.invokeMethod<bool>('pushPrivacy', 'display') != true) {
        throw StateError('隐私窗口未确认');
      }
    }
    if (suppressed) {
      _private.add(owner);
    } else {
      _private.remove(owner);
    }
  }
}

class _Lease implements DisplayLease {
  _Lease(this.device, this.owner, this.orientation, this.chrome);
  final DeviceDisplayOrientation device;
  final Object owner;
  final DisplayOrientationRequest orientation;
  final DisplayUiChrome chrome;
  @override
  late final Future<void> ready;
  Future<void>? _releasing;

  @override
  Future<void> release() => _releasing ??= device._lock.synchronized(() => device._remove(this));
}
