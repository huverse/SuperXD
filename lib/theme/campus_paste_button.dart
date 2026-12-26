import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_side_drawer.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';

// [人工决策-2026-12-15 21:50:00] 鸿蒙 6 读取系统剪贴板需受限 ACL 权限 READ_PASTEBOARD（不可写进自签包），
// 用户选定「原位叠加系统 PasteButton 安全控件」方案（仅鸿蒙生效，安卓/iOS 仍走 Clipboard.getData）：
// 路由落定、无浮层遮挡且按钮完全落在安全视口与全部祖先裁剪区内时，在 Index.ets 顶层同位置渲染原生 PasteButton 一步直粘，
// 滑动离开视口、切到离屏分栏、转场、退后台或有浮层遮挡时自动撤销原生叠加并显示 Flutter 原按钮占位；空剪贴板统一给轻提示。
class CampusPasteButton extends StatefulWidget {
  const CampusPasteButton({
    super.key,
    required this.onPasted,
    this.enabled = true,
    this.onEmpty,
  });

  final ValueChanged<String> onPasted;
  final bool enabled;
  final VoidCallback? onEmpty;

  @override
  State<CampusPasteButton> createState() => _CampusPasteButtonState();
}

typedef _PasteSyncPayload = ({String signature, Map<String, Object> payload});

class _CampusPasteButtonState extends State<CampusPasteButton> with WidgetsBindingObserver {
  static const _channel = MethodChannel('superxd/paste_button');
  static const _maxTextScale = 1.3;
  static final List<_CampusPasteButtonState> _instances = [];
  static _CampusPasteButtonState? _activeOwner;
  static bool _persistentBound = false;
  static bool _channelBound = false;
  static bool _reconcilePending = false;
  static int _nextId = 0;

  String _id = 'paste_${++_nextId}';
  final _pillKey = GlobalKey();
  ModalRoute<Object?>? _route;
  ValueListenable<bool>? _gesture;
  ValueListenable<double>? _drawerShift;
  List<ScrollPosition> _scrollPositions = const [];
  bool _tickerEnabled = true;
  bool _nativeActive = false;
  String? _sentSignature;

  static void _bindChannel() {
    if (_channelBound) return;
    _channelBound = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'pasted') return;
      final args = call.arguments;
      if (args is! Map) return;
      final id = args['id'] as String?;
      if (id == null) return;
      for (final instance in _instances.reversed) {
        if (instance._id == id && instance.mounted) {
          instance._handleNativePaste(
            args['text'] as String?,
            args['error'] as String?,
          );
          return;
        }
      }
    });
  }

  static void _ensurePersistentCallback() {
    if (_persistentBound) return;
    _persistentBound = true;
    // 只在 Flutter 已有渲染帧时随帧末对账，永不主动 scheduleFrame，保证空闲 0 帧开销且布局变化 0 帧延迟跟位。
    SchedulerBinding.instance.addPersistentFrameCallback(_onPersistentFrame);
  }

  static void _onPersistentFrame(Duration _) {
    if (_instances.isEmpty) return;
    _reconcileAll();
  }

  static void _scheduleReconcile() {
    if (_instances.isEmpty || _reconcilePending) return;
    _reconcilePending = true;
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) {
      if (!_reconcilePending) return;
      _reconcileAll();
    });
    if (binding.schedulerPhase == SchedulerPhase.idle ||
        binding.schedulerPhase == SchedulerPhase.postFrameCallbacks) {
      binding.scheduleFrame();
    }
  }

  static void _hideActiveNow() {
    final prev = _activeOwner;
    if (prev == null) return;
    _activeOwner = null;
    final hiddenId = prev._id;
    prev._sentSignature = '0';
    prev._id = 'paste_${++_nextId}';
    prev._invoke('hide', <String, Object>{'id': hiddenId});
  }

  static void _reconcileAll() {
    _reconcilePending = false;
    _CampusPasteButtonState? winner;
    _PasteSyncPayload? winnerSync;

    for (var i = _instances.length - 1; i >= 0; i--) {
      final candidate = _instances[i];
      final computed = candidate._computeSync();
      if (computed != null) {
        winner = candidate;
        winnerSync = computed;
        break;
      }
    }

    final prev = _activeOwner;
    if (winner == null) {
      if (prev != null) {
        _activeOwner = null;
        final hiddenId = prev._id;
        prev._sentSignature = '0';
        prev._id = 'paste_${++_nextId}';
        prev._invoke('hide', <String, Object>{'id': hiddenId});
      }
      return;
    }

    if (!identical(prev, winner)) {
      if (prev != null) {
        final hiddenId = prev._id;
        prev._sentSignature = '0';
        prev._id = 'paste_${++_nextId}';
        prev._invoke('hide', <String, Object>{'id': hiddenId});
      }
      _activeOwner = winner;
      winner._sentSignature = null;
    }

    if (winnerSync!.signature != winner._sentSignature) {
      winner._sentSignature = winnerSync.signature;
      winner._invoke('sync', winnerSync.payload);
    }
  }

  void _handleNativePaste(String? text, String? errorCode) {
    if (!mounted || !widget.enabled || !identical(_activeOwner, this)) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    if (errorCode != null) {
      showCampusToast(context, '无法读取剪贴板，请长按输入框或使用输入法粘贴');
      return;
    }
    if (text == null || text.isEmpty) {
      if (widget.onEmpty case final onEmpty?) {
        onEmpty();
      } else {
        showCampusToast(context, '剪贴板里没有文字');
      }
      return;
    }
    widget.onPasted(text);
  }

  Future<void> _pasteFallback() async {
    try {
      final value = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted || !widget.enabled) return;
      final text = value?.text;
      if (text == null || text.isEmpty) {
        if (campusOhos) {
          showCampusToast(context, '请将按钮完全露出后点击，或长按输入框粘贴');
        } else if (widget.onEmpty case final onEmpty?) {
          onEmpty();
        } else {
          showCampusToast(context, '剪贴板里没有文字');
        }
        return;
      }
      widget.onPasted(text);
    } catch (error, stack) {
      campusLog('[Paste] action=fallback errorType=${error.runtimeType}\n$stack');
      if (mounted) {
        showCampusToast(context, '无法读取剪贴板，请长按输入框粘贴');
      }
    }
  }

  void _invoke(String method, Map<String, Object?> arguments) {
    _channel.invokeMethod<void>(method, arguments).catchError((Object error, StackTrace stack) {
      campusLog('[PasteButton] action=$method errorType=${error.runtimeType}\n$stack');
    });
  }

  @override
  void initState() {
    super.initState();
    if (campusOhos) {
      _nativeActive = true;
      WidgetsBinding.instance.addObserver(this);
      campusOverlayDepth.addListener(_scheduleReconcile);
      campusOverlayMountedDepth.addListener(_scheduleReconcile);
      campusPrivacyMaskDepth.addListener(_scheduleReconcile);
      _instances.add(this);
      _bindChannel();
      _ensurePersistentCallback();
      _scheduleReconcile();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_nativeActive) return;
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    final route = ModalRoute.of(context);
    if (!identical(route, _route)) {
      _unbindRoute();
      _route = route;
      route?.animation?.addListener(_scheduleReconcile);
      route?.animation?.addStatusListener(_onRouteStatus);
      route?.secondaryAnimation?.addListener(_scheduleReconcile);
      route?.secondaryAnimation?.addStatusListener(_onRouteStatus);
      _gesture = route?.navigator?.userGestureInProgressNotifier;
      _gesture?.addListener(_scheduleReconcile);
    }
    final drawerShift = CampusSideDrawer.maybeOf(context)?.shift;
    if (!identical(drawerShift, _drawerShift)) {
      _drawerShift?.removeListener(_scheduleReconcile);
      _drawerShift = drawerShift;
      _drawerShift?.addListener(_scheduleReconcile);
    }
    _bindAncestorScrollables();
    _scheduleReconcile();
  }

  void _bindAncestorScrollables() {
    final next = <ScrollPosition>[];
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        next.add((element.state as ScrollableState).position);
      }
      return true;
    });
    if (_scrollPositions.length == next.length) {
      var same = true;
      for (var i = 0; i < next.length; i++) {
        if (!identical(_scrollPositions[i], next[i])) {
          same = false;
          break;
        }
      }
      if (same) return;
    }
    _unbindScrollables();
    _scrollPositions = next;
    for (final position in _scrollPositions) {
      position.addListener(_scheduleReconcile);
      position.isScrollingNotifier.addListener(_scheduleReconcile);
    }
  }

  void _refreshAncestorScrollables() {
    var index = 0;
    var changed = false;
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        final pos = (element.state as ScrollableState).position;
        if (index >= _scrollPositions.length || !identical(_scrollPositions[index], pos)) {
          changed = true;
        }
        index++;
      }
      return true;
    });
    if (!changed && index == _scrollPositions.length) return;
    _bindAncestorScrollables();
  }

  void _unbindScrollables() {
    for (final position in _scrollPositions) {
      position.removeListener(_scheduleReconcile);
      position.isScrollingNotifier.removeListener(_scheduleReconcile);
    }
    _scrollPositions = const [];
  }

  @override
  void didUpdateWidget(CampusPasteButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_nativeActive) return;
    _scheduleReconcile();
  }

  @override
  void didChangeMetrics() {
    if (_nativeActive) _scheduleReconcile();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_nativeActive) return;
    if (state != AppLifecycleState.resumed) {
      _hideActiveNow();
    } else {
      _scheduleReconcile();
    }
  }

  void _onRouteStatus(AnimationStatus _) => _scheduleReconcile();

  void _unbindRoute() {
    _route?.animation?.removeListener(_scheduleReconcile);
    _route?.animation?.removeStatusListener(_onRouteStatus);
    _route?.secondaryAnimation?.removeListener(_scheduleReconcile);
    _route?.secondaryAnimation?.removeStatusListener(_onRouteStatus);
    _gesture?.removeListener(_scheduleReconcile);
    _route = null;
    _gesture = null;
  }

  _PasteSyncPayload? _computeSync() {
    if (!_nativeActive || !mounted || !widget.enabled || !_tickerEnabled) return null;
    _refreshAncestorScrollables();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return null;

    final route = _route;
    final routeSettled = route == null ||
        (route.isActive &&
            route.isCurrent &&
            (route.animation?.isCompleted ?? true) &&
            (route.secondaryAnimation?.isDismissed ?? true));
    if (!routeSettled) return null;
    if (_gesture?.value ?? false) return null;
    if ((_drawerShift?.value ?? 0) != 0) return null;
    for (final position in _scrollPositions) {
      if (position.isScrollingNotifier.value) return null;
    }
    // 弹层/弹窗/菜单在退场动画结束（dispose）前暗色遮罩仍在屏，须以 campusOverlayMountedDepth 保持撤下，
    // 防止 didPop 第 0 帧提前在暗色遮罩最顶层闪白穿模；同时兼容直接修改 campusOverlayDepth 的浮层与防窥遮罩。
    if (campusOverlayDepth.value > 0 ||
        campusOverlayMountedDepth.value > 0 ||
        campusPrivacyMaskDepth.value > 0) {
      return null;
    }

    final box = _pillKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;

    final media = MediaQuery.maybeOf(context);
    if (media == null) return null;
    var visibleRect = Rect.fromLTRB(
      4,
      media.padding.top + kToolbarHeight + 4,
      media.size.width - 4,
      media.size.height - media.viewInsets.bottom - media.padding.bottom - 4,
    );
    if (visibleRect.isEmpty) return null;

    // 沿渲染树向上检查真实可见性（Offstage / SliverOffstage / Opacity / IndexedStack）并求所有视口与裁剪交集。
    RenderObject? node = box;
    while (node != null) {
      if (node is RenderOffstage && node.offstage) return null;
      if (node is RenderSliverOffstage && node.offstage) return null;
      if (node is RenderOpacity && node.opacity < 0.99) return null;
      if (node is RenderAnimatedOpacity && node.opacity.value < 0.99) return null;
      if (node is RenderSliverOpacity && node.opacity < 0.99) return null;
      if (node is RenderSliverAnimatedOpacity && node.opacity.value < 0.99) return null;

      if (!identical(node, box) && node is RenderBox && node.hasSize && node.attached) {
        Rect? localClip;
        if (node is RenderAbstractViewport) {
          localClip = Offset.zero & node.size;
        } else if (node is RenderClipRect && node.clipBehavior != Clip.none) {
          localClip = node.clipper?.getClip(node.size) ?? (Offset.zero & node.size);
        } else if (node is RenderClipRRect && node.clipBehavior != Clip.none) {
          localClip = node.clipper?.getClip(node.size).outerRect ?? (Offset.zero & node.size);
        } else if (node is RenderClipPath && node.clipBehavior != Clip.none) {
          localClip = node.clipper?.getClip(node.size).getBounds() ?? (Offset.zero & node.size);
        }
        if (localClip != null) {
          final globalClip = MatrixUtils.transformRect(node.getTransformTo(null), localClip);
          visibleRect = visibleRect.intersect(globalClip);
          if (visibleRect.isEmpty) return null;
        }
      }

      final parent = node.parent;
      if (parent is RenderIndexedStack) {
        final activeIndex = parent.index;
        if (activeIndex == null) return null;
        var child = parent.firstChild;
        var idx = 0;
        while (child != null && !identical(child, node)) {
          child = parent.childAfter(child);
          idx++;
        }
        if (child == null || idx != activeIndex) return null;
      }
      node = parent;
    }

    final origin = box.localToGlobal(Offset.zero);
    final size = box.size;
    final buttonRect = origin & size;
    if (size.width < 48 || size.height < 32) return null;
    final insideVisible =
        buttonRect.left >= visibleRect.left + 1 &&
        buttonRect.right <= visibleRect.right - 1 &&
        buttonRect.top >= visibleRect.top + 1 &&
        buttonRect.bottom <= visibleRect.bottom - 1;
    if (!insideVisible) return null;

    final palette = CampusPalette.of(context);
    final opaqueBg = _ohosCapsuleFill(palette).toARGB32();
    final fontColor = palette.primary.toARGB32();
    final scaledFontSize = media.textScaler.clamp(maxScaleFactor: _maxTextScale).scale(CampusFontSize.body);
    final fontSize = (scaledFontSize * 2).round() / 2;
    final x = (buttonRect.left * 2).round() / 2;
    final y = (buttonRect.top * 2).round() / 2;
    final w = (size.width * 2).round() / 2;
    final h = (size.height * 2).round() / 2;
    final sig = '1:$x:$y:$w:$h:$fontSize:$fontColor:$opaqueBg';
    return (
      signature: sig,
      payload: <String, Object>{
        'id': _id,
        'visible': true,
        'x': x,
        'y': y,
        'width': w,
        'height': h,
        'fontSize': fontSize,
        'iconSize': 16.0,
        'fontColor': fontColor,
        'bgColor': opaqueBg,
      },
    );
  }

  @override
  void dispose() {
    if (_nativeActive) {
      WidgetsBinding.instance.removeObserver(this);
      campusOverlayDepth.removeListener(_scheduleReconcile);
      campusOverlayMountedDepth.removeListener(_scheduleReconcile);
      campusPrivacyMaskDepth.removeListener(_scheduleReconcile);
      _drawerShift?.removeListener(_scheduleReconcile);
      _drawerShift = null;
      _unbindScrollables();
      _unbindRoute();
      _instances.remove(this);
      final wasActive = identical(_activeOwner, this);
      if (wasActive) {
        _activeOwner = null;
        _sentSignature = '0';
        _invoke('hide', <String, Object>{'id': _id});
      }
      if (_instances.isEmpty) {
        _channel.setMethodCallHandler(null);
        _channelBound = false;
      } else {
        _scheduleReconcile();
      }
    }
    super.dispose();
  }

  static Color _ohosCapsuleFill(CampusPalette palette) =>
      Color.alphaBlend(palette.onSurface.withValues(alpha: palette.isDark ? .10 : .07), palette.surface);

  @override
  Widget build(BuildContext context) {
    if (!_nativeActive) {
      return OutlinedButton.icon(
        onPressed: widget.enabled ? _pasteFallback : null,
        icon: const CampusIcon(CampusIcons.paste),
        label: const Text('粘贴'),
      );
    }
    // 鸿蒙占位按钮对齐顶层 ArkUI PasteButton 的实底色、16dp 线性粘贴框图标、6dp 间距与 1.3× 字号上限：
    // 开合弹层、滚动或转场撤下/恢复原生叠加时不再发生图标形态、字号与底色突变，亦避免安全控件文字裁切拒权。
    final palette = CampusPalette.of(context);
    final fill = _ohosCapsuleFill(palette);
    final pressedFill = Color.alphaBlend(
      palette.onSurface.withValues(alpha: palette.isDark ? .18 : .13),
      palette.surface,
    );
    final disabledFill = Color.alphaBlend(palette.onSurface.withValues(alpha: .05), palette.surface);
    final foreground = widget.enabled ? palette.primary : palette.onSurfaceVariant;
    final button = MediaQuery.withClampedTextScaling(
      maxScaleFactor: _maxTextScale,
      child: OutlinedButton(
        key: _pillKey,
        style: ButtonStyle(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12, vertical: 7)),
          minimumSize: const WidgetStatePropertyAll(Size(40, 38)),
          backgroundBuilder: (context, states, child) {
            final disabled = states.contains(WidgetState.disabled);
            final pressed = states.contains(WidgetState.pressed) && !disabled;
            return DecoratedBox(
              decoration: ShapeDecoration(
                color: disabled ? disabledFill : pressed ? pressedFill : fill,
                shape: StadiumBorder(
                  side: states.contains(WidgetState.focused) ? BorderSide(color: palette.onSurface, width: 2) : BorderSide.none,
                ),
              ),
              child: child,
            );
          },
        ),
        onPressed: widget.enabled ? _pasteFallback : null,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            OhosPasteGlyph(size: 16, color: foreground),
            const SizedBox(width: 6),
            Text('粘贴', style: TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w500, color: foreground)),
          ],
        ),
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Center(widthFactor: 1, child: button),
    );
  }
}

// 鸿蒙 PasteButton（PasteIconStyle.LINES）同构线性粘贴框图标（原创几何绘制），
// 仅用于鸿蒙原生叠加撤下时的 Flutter 占位按钮，避免与顶层安全控件切换时发生图标变脸。
@visibleForTesting
class OhosPasteGlyph extends StatelessWidget {
  const OhosPasteGlyph({super.key, required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(painter: _OhosPasteGlyphPainter(color)),
  );
}

class _OhosPasteGlyphPainter extends CustomPainter {
  const _OhosPasteGlyphPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.65 * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // 1) 右上角叠层轮廓（L 形圆角背板，呼应系统粘贴框右上双层线框）
    final back = Path()
      ..moveTo(6.6 * s, 2.7 * s)
      ..lineTo(16.8 * s, 2.7 * s)
      ..quadraticBezierTo(21.1 * s, 2.7 * s, 21.1 * s, 7.0 * s)
      ..lineTo(21.1 * s, 16.4 * s);
    canvas.drawPath(back, stroke);

    // 2) 前景虚线圆角方框（四角短弧 + 四边居中短线）
    const left = 2.8;
    const top = 5.4;
    const right = 18.6;
    const bottom = 21.2;
    const r = 2.6;
    const arm = 1.1;
    final corners = Path()
      // 左上角
      ..moveTo((left + r + arm) * s, top * s)
      ..lineTo((left + r) * s, top * s)
      ..quadraticBezierTo(left * s, top * s, left * s, (top + r) * s)
      ..lineTo(left * s, (top + r + arm) * s)
      // 右上角
      ..moveTo((right - r - arm) * s, top * s)
      ..lineTo((right - r) * s, top * s)
      ..quadraticBezierTo(right * s, top * s, right * s, (top + r) * s)
      ..lineTo(right * s, (top + r + arm) * s)
      // 右下角
      ..moveTo(right * s, (bottom - r - arm) * s)
      ..lineTo(right * s, (bottom - r) * s)
      ..quadraticBezierTo(right * s, bottom * s, (right - r) * s, bottom * s)
      ..lineTo((right - r - arm) * s, bottom * s)
      // 左下角
      ..moveTo((left + r + arm) * s, bottom * s)
      ..lineTo((left + r) * s, bottom * s)
      ..quadraticBezierTo(left * s, bottom * s, left * s, (bottom - r) * s)
      ..lineTo(left * s, (bottom - r - arm) * s);
    canvas.drawPath(corners, stroke);

    // 四边中段短线
    canvas
      ..drawLine(Offset(8.7 * s, top * s), Offset(12.7 * s, top * s), stroke)
      ..drawLine(Offset(8.7 * s, bottom * s), Offset(12.7 * s, bottom * s), stroke)
      ..drawLine(Offset(left * s, 11.3 * s), Offset(left * s, 15.3 * s), stroke)
      ..drawLine(Offset(right * s, 11.3 * s), Offset(right * s, 15.3 * s), stroke);

    // 3) 居中加号
    const cx = (left + right) / 2;
    const cy = (top + bottom) / 2;
    canvas
      ..drawLine(Offset(cx * s, (cy - 3.4) * s), Offset(cx * s, (cy + 3.4) * s), stroke)
      ..drawLine(Offset((cx - 3.4) * s, cy * s), Offset((cx + 3.4) * s, cy * s), stroke);
  }

  @override
  bool shouldRepaint(_OhosPasteGlyphPainter oldDelegate) => oldDelegate.color != color;
}
