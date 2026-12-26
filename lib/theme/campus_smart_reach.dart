import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/glass_panel.dart';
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
  static int _generation = 0;

  @visibleForTesting
  static void resetForTest() {
    _refs = 0;
    _generation++;
    unawaited(_sub?.cancel());
    _sub = null;
    hand.value = SmartReachHand.unknown;
  }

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
    unawaited(_syncInitial(++_generation));
    _sub = _events.receiveBroadcastStream().listen(
      (event) {
        if (event is String) {
          _generation++; // 实时事件优先于迟到的初始值。
          hand.value = parseSmartReachHand(event);
        }
      },
      onError: (Object error, StackTrace stack) {
        campusLog('[SmartReach] action=stream errorType=${error.runtimeType}\n$stack');
      },
    );
  }

  static void release() {
    if (_refs == 0) return;
    _refs--;
    if (_refs == 0) {
      _generation++;
      unawaited(_sub?.cancel());
      _sub = null;
    }
  }

  static Future<void> _syncInitial(int generation) async {
    try {
      final raw = await _method.invokeMethod<String>('currentHand');
      if (generation == _generation && raw != null) hand.value = parseSmartReachHand(raw);
    } catch (_) {
    }
  }
}

// 只包单颗悬浮控件。其他平台连 ticker 和握姿监听都不创建。
class CampusSmartReachAnchor extends StatelessWidget {
  const CampusSmartReachAnchor({
    super.key,
    required this.child,
    this.defaultAlignment = Alignment.bottomRight,
    this.leftAlignment = Alignment.bottomLeft,
    this.rightAlignment = Alignment.bottomRight,
  });

  final Widget child;
  final Alignment defaultAlignment;
  final Alignment leftAlignment;
  final Alignment rightAlignment;

  @override
  Widget build(BuildContext context) => campusOhos
      ? _GripAlignment(this)
      : Align(alignment: defaultAlignment, child: child);
}

class _GripAlignment extends StatefulWidget {
  const _GripAlignment(this.anchor);
  final CampusSmartReachAnchor anchor;

  @override
  State<_GripAlignment> createState() => _GripAlignmentState();
}

class _GripAlignmentState extends State<_GripAlignment> with SingleTickerProviderStateMixin {
  late final AnimationController _x;
  late Alignment _target;
  bool _reduce = false;

  Alignment get _alignment => switch (CampusSmartReach.hand.value) {
    SmartReachHand.left => widget.anchor.leftAlignment,
    SmartReachHand.right => widget.anchor.rightAlignment,
    _ => widget.anchor.defaultAlignment,
  };

  @override
  void initState() {
    super.initState();
    CampusSmartReach.retain();
    _target = _alignment;
    _x = AnimationController.unbounded(vsync: this, value: _target.x);
    CampusSmartReach.hand.addListener(_update);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduce = MediaQuery.disableAnimationsOf(context);
    if (_reduce) _x.value = _target.x;
  }

  @override
  void didUpdateWidget(_GripAlignment oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  void _update() {
    final next = _alignment;
    if (next == _target) return;
    _target = next;
    if (_reduce) {
      _x.value = next.x;
    } else {
      _x.animateWith(SpringSimulation(campusSmartReachSwapSpring, _x.value, next.x, _x.velocity, snapToEnd: true));
    }
  }

  @override
  void dispose() {
    CampusSmartReach.hand.removeListener(_update);
    CampusSmartReach.release();
    _x.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _x,
    child: widget.anchor.child,
    // 弹簧过冲也不能把点击区推到屏幕外。
    builder: (_, child) => Align(alignment: Alignment(_x.value.clamp(-1.0, 1.0), _target.y), child: child),
  );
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
  bool _maskCounted = false;

  void _setPeeping(bool next, {bool notify = true}) {
    if (next == _peeping) return;
    _peeping = next;
    if (next && !_maskCounted) {
      _maskCounted = true;
      shiftCampusPrivacyMaskDepth(1);
    } else if (!next && _maskCounted) {
      _maskCounted = false;
      shiftCampusPrivacyMaskDepth(-1);
    }
    if (notify && mounted) setState(() {});
  }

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
    _deactivate(notify: false);
    super.dispose();
  }

  void _activate() {
    if (_pushed) return;
    _pushed = true;
    unawaited(CampusPrivacyGuard._method.invokeMethod<bool>('pushPrivacy').catchError((Object _) => false));
    _sub = CampusPrivacyGuard._events.receiveBroadcastStream().listen(
      (event) {
        if (!mounted) return;
        _setPeeping(event == 'hide');
      },
      onError: (_) {},
    );
  }

  void _deactivate({bool notify = true}) {
    if (!_pushed) return;
    _pushed = false;
    unawaited(_sub?.cancel());
    _sub = null;
    unawaited(CampusPrivacyGuard._method.invokeMethod<bool>('popPrivacy').catchError((Object _) => false));
    _setPeeping(false, notify: notify);
  }

  Future<void> _dismissMask() async {
    try {
      await CampusPrivacyGuard._method.invokeMethod<bool>('passAntiPeep');
    } catch (_) {
    }
    if (mounted) _setPeeping(false);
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
  const CampusKnockShareScope({super.key, required this.onActivate, required this.child, this.enabled = true, this.payloadKey});
  // 同一份载荷可能因页面刷新而重新创建闭包。提供标识时只按载荷变化重注册。
  final Object? payloadKey;
  final bool enabled;
  // 载荷提前准备好，回调直接提交给通道。数据变化时传入新的回调。
  final Future<void> Function() onActivate;
  final Widget child;

  @override
  State<CampusKnockShareScope> createState() => _CampusKnockShareScopeState();
}

class _CampusKnockShareScopeState extends State<CampusKnockShareScope> {
  // 保留未就绪页面的原始顺序，避免父页异步完成时抢走子页的载荷。
  static final _owners = <_CampusKnockShareScopeState>[];
  static _CampusKnockShareScopeState? _active;
  static bool _persistentBound = false;
  ModalRoute<Object?>? _route;
  bool _visible = false;
  bool _changed = false;

  static void _ensurePersistentCallback() {
    if (_persistentBound) return;
    _persistentBound = true;
    SchedulerBinding.instance.addPersistentFrameCallback((_) {
      if (_owners.isEmpty) return;
      _reconcile();
    });
  }

  // 一帧内路由可见性、离屏状态、数据和子树挂卸可能同时改变，只提交最终的栈顶。
  static bool _pending = false;
  static void _schedule() {
    if (_pending) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_pending) return;
      _reconcile();
    });
  }

  static void _reconcile() {
    _pending = false;
    final next = _owners.reversed
        .where((s) => s.mounted && s._visible && s.widget.enabled && !s._isOffstage())
        .firstOrNull;
    if (next == _active && next?._changed != true) return;
    _active = next;
    if (next == null) {
      unawaited(CampusOhosShare.clearKnock());
    } else {
      next._changed = false;
      unawaited(next.widget.onActivate());
    }
  }

  bool _isOffstage() {
    // 忽略新路由第 0 帧预布局期间 ModalRoute 自带的瞬态 route.offstage，避免切页瞬间闪发一次 clearKnockPayload。
    final ignoreRoutePreLayout = _route?.offstage ?? false;
    var hidden = false;
    context.visitAncestorElements((element) {
      final ancestor = element.widget;
      if (ancestor is SliverOffstage && ancestor.offstage) {
        hidden = true;
        return false;
      }
      if (!ignoreRoutePreLayout && ancestor is Offstage && ancestor.offstage) {
        hidden = true;
        return false;
      }
      final ro = element.renderObject;
      if (ro is RenderSliverOffstage && ro.offstage) {
        hidden = true;
        return false;
      }
      if (!ignoreRoutePreLayout && ro is RenderOffstage && ro.offstage) {
        hidden = true;
        return false;
      }
      return true;
    });
    if (hidden) return true;
    var node = context.findRenderObject();
    while (node != null) {
      if (node is RenderSliverOffstage && node.offstage) return true;
      if (!ignoreRoutePreLayout && node is RenderOffstage && node.offstage) return true;
      final parent = node.parent;
      if (parent is RenderIndexedStack) {
        final idx = parent.index;
        if (idx == null) return true;
        var child = parent.firstChild;
        var i = 0;
        while (child != null && !identical(child, node)) {
          child = parent.childAfter(child);
          i++;
        }
        if (child == null || idx != i) return true;
      }
      node = parent;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    if (campusOhos) {
      _owners.add(this);
      _ensurePersistentCallback();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!campusOhos) return;
    _route = ModalRoute.of(context);
    _visible = (ModalRoute.isCurrentOf(context) ?? true) && TickerMode.valuesOf(context).enabled;
    _schedule();
  }

  @override
  void didUpdateWidget(CampusKnockShareScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!campusOhos) return;
    if (widget.payloadKey != oldWidget.payloadKey ||
        (widget.payloadKey == null && widget.onActivate != oldWidget.onActivate)) {
      _changed = true;
    }
    if (_changed || widget.enabled != oldWidget.enabled) _schedule();
  }

  @override
  void dispose() {
    if (_owners.remove(this)) _schedule();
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
