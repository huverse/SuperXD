import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/native_glass.dart';

// 鸿蒙智感握姿（@kit.MultimodalAwarenessKit）：左右手握持状态与官方弹簧曲线（出场 200/17、屏外切边 170/17）。
enum SmartReachHand { unknown, left, right, both }

const campusSmartReachEnterSpring = SpringDescription(mass: 1, stiffness: 200, damping: 17);
const campusSmartReachSwapSpring = SpringDescription(mass: 1, stiffness: 170, damping: 17);

SmartReachHand parseSmartReachHand(String? raw) => switch (raw) {
  'left' => SmartReachHand.left,
  'right' => SmartReachHand.right,
  'both' => SmartReachHand.both,
  _ => SmartReachHand.unknown,
};

// 单例管理智感握姿事件流，按需订阅并在无监听者时自动退订，非鸿蒙平台零开销。
class CampusSmartReach {
  CampusSmartReach._();

  static const _method = MethodChannel('superxd/smart_reach');
  static const _events = EventChannel('superxd/smart_reach_events');

  static final ValueNotifier<SmartReachHand> hand = ValueNotifier(SmartReachHand.unknown);
  static StreamSubscription<Object?>? _sub;
  static int _refs = 0;

  static Future<bool> isSupported() async {
    if (!campusOhos) return false;
    try {
      return await _method.invokeMethod<bool>('isSupported') ?? false;
    } catch (_) {
      return false;
    }
  }

  static void retain() {
    if (!campusOhos) return;
    _refs++;
    if (_refs > 1) return;
    unawaited(_syncInitial());
    _sub = _events.receiveBroadcastStream().listen(
      (event) {
        if (event is String) hand.value = parseSmartReachHand(event);
      },
      onError: (Object error, StackTrace stack) {
        campusLog('[SmartReach] action=stream errorType=${error.runtimeType}\n$stack');
      },
    );
  }

  static void release() {
    if (!campusOhos || _refs == 0) return;
    _refs--;
    if (_refs == 0) {
      unawaited(_sub?.cancel());
      _sub = null;
    }
  }

  static Future<void> _syncInitial() async {
    try {
      final raw = await _method.invokeMethod<String>('currentHand');
      hand.value = parseSmartReachHand(raw);
    } catch (_) {
    }
  }
}

// 鸿蒙防截屏隐私窗口与防窥保护（@kit.DeviceSecurityKit dlpAntiPeep + setWindowPrivacyMode）。
// 仅包在敏感信息页或恢复码弹窗上：挂入即开窗口防截屏，若系统防窥保护回报旁人注视则实时叠一层磨砂遮罩。
class CampusPrivacyGuard extends StatefulWidget {
  const CampusPrivacyGuard({super.key, required this.child, this.enabled = true});
  final Widget child;
  final bool enabled;

  static const _method = MethodChannel('superxd/anti_peep');
  static const _events = EventChannel('superxd/anti_peep_events');

  static Future<bool> isAntiPeepAvailable() async {
    if (!campusOhos) return false;
    try {
      return await _method.invokeMethod<bool>('isAvailable') ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  State<CampusPrivacyGuard> createState() => _CampusPrivacyGuardState();
}

class _CampusPrivacyGuardState extends State<CampusPrivacyGuard> {
  StreamSubscription<Object?>? _sub;
  bool _peeping = false;
  bool _pushed = false;

  @override
  void initState() {
    super.initState();
    if (widget.enabled && campusOhos) _activate();
  }

  @override
  void didUpdateWidget(CampusPrivacyGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enabled == oldWidget.enabled || !campusOhos) return;
    if (widget.enabled) {
      _activate();
    } else {
      _deactivate();
    }
  }

  @override
  void dispose() {
    _deactivate();
    super.dispose();
  }

  void _activate() {
    if (_pushed) return;
    _pushed = true;
    unawaited(CampusPrivacyGuard._method.invokeMethod<bool>('pushPrivacy').catchError((Object _) => false));
    _sub = CampusPrivacyGuard._events.receiveBroadcastStream().listen(
      (event) {
        if (!mounted) return;
        final hide = event == 'hide';
        if (hide != _peeping) setState(() => _peeping = hide);
      },
      onError: (_) {},
    );
  }

  void _deactivate() {
    if (!_pushed) return;
    _pushed = false;
    unawaited(_sub?.cancel());
    _sub = null;
    unawaited(CampusPrivacyGuard._method.invokeMethod<bool>('popPrivacy').catchError((Object _) => false));
    _peeping = false;
  }

  Future<void> _dismissMask() async {
    try {
      await CampusPrivacyGuard._method.invokeMethod<bool>('passAntiPeep');
    } catch (_) {
    }
    if (mounted) setState(() => _peeping = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!_peeping) return widget.child;
    final palette = CampusPalette.of(context);
    return Stack(
      fit: StackFit.passthrough,
      children: [
        ImageFiltered(imageFilter: ImageFilter.blur(sigmaX: 18, sigmaY: 18), child: widget.child),
        Positioned.fill(
          child: ColoredBox(
            color: palette.isDark ? const Color(0xBB0F1419) : const Color(0xBBEEF3F7),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CampusIcon(CampusIcons.privacy, size: 36, color: palette.primary),
                  const SizedBox(height: 12),
                  Text('已开启防窥遮罩', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: palette.onSurface)),
                  const SizedBox(height: 8),
                  OutlinedButton(onPressed: _dismissMask, child: const Text('继续查看')),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// 鸿蒙碰一碰（knockShare）、隔空传送（gesturesShare）与原生 ShareKit 系统分享面板。
class CampusOhosShare {
  CampusOhosShare._();

  static const _channel = MethodChannel('superxd/share_kit');

  static Future<bool> isHarmonyShareSupported() async {
    if (!campusOhos) return false;
    try {
      return await _channel.invokeMethod<bool>('isSupported') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setKnockLink({required String title, required String url, String description = '', String? thumbnailPath}) async {
    if (!campusOhos) return false;
    try {
      return await _channel.invokeMethod<bool>('setKnockPayload', {
            'kind': 'link',
            'title': title,
            'description': description,
            'content': url,
            'thumbnailPath': thumbnailPath ?? '',
          }) ??
          false;
    } catch (error, stack) {
      campusLog('[OhosShare] action=setKnockLink errorType=${error.runtimeType}\n$stack');
      return false;
    }
  }

  static Future<bool> setKnockFile({required String title, required String path, String mimeType = '', String description = '', String? thumbnailPath}) async {
    if (!campusOhos) return false;
    try {
      return await _channel.invokeMethod<bool>('setKnockPayload', {
            'kind': 'file',
            'title': title,
            'description': description,
            'path': path,
            'mimeType': mimeType,
            'thumbnailPath': thumbnailPath ?? '',
          }) ??
          false;
    } catch (error, stack) {
      campusLog('[OhosShare] action=setKnockFile errorType=${error.runtimeType}\n$stack');
      return false;
    }
  }

  static Future<bool> setKnockText({required String title, required String text, String description = '', int? expiresAt}) async {
    if (!campusOhos) return false;
    try {
      return await _channel.invokeMethod<bool>('setKnockPayload', {
            'expiresAt': ?expiresAt,
            'kind': 'text',
            'title': title,
            'description': description,
            'content': text,
          }) ??
          false;
    } catch (error, stack) {
      campusLog('[OhosShare] action=setKnockText errorType=${error.runtimeType}\n$stack');
      return false;
    }
  }

  static Future<void> clearKnock() async {
    if (!campusOhos) return;
    try {
      await _channel.invokeMethod<void>('clearKnockPayload');
    } catch (_) {
    }
  }

  static Future<bool> shareText({required String title, required String text, String description = ''}) async {
    if (!campusOhos) return false;
    try {
      return await _channel.invokeMethod<bool>('share', {
            'kind': 'text',
            'title': title,
            'description': description,
            'content': text,
          }) ??
          false;
    } catch (error, stack) {
      campusLog('[OhosShare] action=shareText errorType=${error.runtimeType}\n$stack');
      return false;
    }
  }

  static Future<bool> shareFile({required String title, required String path, String mimeType = '', String description = ''}) async {
    if (!campusOhos) return false;
    try {
      return await _channel.invokeMethod<bool>('share', {
            'kind': 'file',
            'title': title,
            'description': description,
            'path': path,
            'mimeType': mimeType,
          }) ??
          false;
    } catch (error, stack) {
      campusLog('[OhosShare] action=shareFile errorType=${error.runtimeType}\n$stack');
      return false;
    }
  }
}

// 绑定到可分享页面生命周期的碰一碰 / 隔空传送作用域：进入页面自动注册，离开自动撤销，避免后台误触发。
class CampusKnockShareScope extends StatefulWidget {
  const CampusKnockShareScope({super.key, required this.onActivate, required this.child});
  final Future<void> Function() onActivate;
  final Widget child;

  @override
  State<CampusKnockShareScope> createState() => _CampusKnockShareScopeState();
}

class _CampusKnockShareScopeState extends State<CampusKnockShareScope> {
  @override
  void initState() {
    super.initState();
    if (campusOhos) unawaited(widget.onActivate());
  }

  @override
  void dispose() {
    if (campusOhos) unawaited(CampusOhosShare.clearKnock());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// 鸿蒙 FormKit 卡片管理器入口（API 18+）：一键拉起系统加桌预览页，将「今日课表」卡片添加到桌面。
class CampusOhosWidget {
  CampusOhosWidget._();
  static const _channel = MethodChannel('superxd/course_widget');

  static Future<bool> openFormManager() async {
    if (!campusOhos) return false;
    try {
      return await _channel.invokeMethod<bool>('openFormManager') ?? false;
    } catch (error, stack) {
      campusLog('[OhosWidget] action=openFormManager errorType=${error.runtimeType}\n$stack');
      return false;
    }
  }
}
