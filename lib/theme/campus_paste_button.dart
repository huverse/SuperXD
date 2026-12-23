import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';

// [人工决策-2026-12-15 21:50:00] 鸿蒙 6 读取系统剪贴板需受限 ACL 权限 READ_PASTEBOARD（不可写进自签包），
// 用户选定「原位叠加系统 PasteButton 安全控件」方案（仅鸿蒙生效，安卓/iOS 仍走 Clipboard.getData）：
// 路由落定、无浮层遮挡且按钮完全落在安全视口内时，在 Index.ets 顶层同位置渲染原生 PasteButton 一步直粘，
// 滑动离开视口、转场中或有浮层遮挡时自动撤销原生叠加并显示 Flutter 原按钮占位；空剪贴板统一给轻提示。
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

class _CampusPasteButtonState extends State<CampusPasteButton> with WidgetsBindingObserver {
  static const _channel = MethodChannel('superxd/paste_button');
  static final List<_CampusPasteButtonState> _owners = [];
  static _CampusPasteButtonState? get _owner => _owners.isEmpty ? null : _owners.last;
  static int _nextId = 0;

  late final String _id = 'paste_${++_nextId}';
  final _pillKey = GlobalKey();
  ModalRoute<Object?>? _route;
  ValueListenable<bool>? _gesture;
  ScrollPosition? _scrollPosition;
  bool _postFrameScheduled = false;
  bool _nativeActive = false;
  String? _sentSignature;

  void _bindChannel() {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'pasted') return;
      final args = call.arguments;
      if (args is! Map) return;
      final id = args['id'] as String?;
      if (id == null) return;
      for (final owner in _owners.reversed) {
        if (owner._id == id && owner.mounted) {
          owner._handleNativePaste(
            args['text'] as String?,
            args['error'] as String?,
          );
          return;
        }
      }
    });
  }

  void _handleNativePaste(String? text, String? errorCode) {
    if (!mounted || !widget.enabled) return;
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
      campusOverlayDepth.addListener(_scheduleSync);
      campusOverlayMountedDepth.addListener(_scheduleSync);
      final prev = _owner;
      _owners.add(this);
      prev?._sendHidden();
      _bindChannel();
      _scheduleSync();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_nativeActive) return;
    final route = ModalRoute.of(context);
    if (!identical(route, _route)) {
      _unbindRoute();
      _route = route;
      route?.animation?.addListener(_scheduleSync);
      route?.animation?.addStatusListener(_onRouteStatus);
      route?.secondaryAnimation?.addListener(_scheduleSync);
      route?.secondaryAnimation?.addStatusListener(_onRouteStatus);
      _gesture = route?.navigator?.userGestureInProgressNotifier;
      _gesture?.addListener(_scheduleSync);
    }
    final scroll = Scrollable.maybeOf(context)?.position;
    if (!identical(scroll, _scrollPosition)) {
      _scrollPosition?.removeListener(_scheduleSync);
      _scrollPosition?.isScrollingNotifier.removeListener(_scheduleSync);
      _scrollPosition = scroll;
      _scrollPosition?.addListener(_scheduleSync);
      _scrollPosition?.isScrollingNotifier.addListener(_scheduleSync);
    }
    _scheduleSync();
  }

  @override
  void didUpdateWidget(CampusPasteButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_nativeActive) return;
    _scheduleSync();
  }

  @override
  void didChangeMetrics() {
    if (_nativeActive) _scheduleSync();
  }

  void _onRouteStatus(AnimationStatus _) => _scheduleSync();

  void _unbindRoute() {
    _route?.animation?.removeListener(_scheduleSync);
    _route?.animation?.removeStatusListener(_onRouteStatus);
    _route?.secondaryAnimation?.removeListener(_scheduleSync);
    _route?.secondaryAnimation?.removeStatusListener(_onRouteStatus);
    _gesture?.removeListener(_scheduleSync);
    _route = null;
    _gesture = null;
  }

  void _scheduleSync() {
    if (!_nativeActive || !mounted || _postFrameScheduled) return;
    _postFrameScheduled = true;
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) {
      _postFrameScheduled = false;
      if (mounted) _syncNow();
    });
    if (binding.schedulerPhase == SchedulerPhase.idle || binding.schedulerPhase == SchedulerPhase.postFrameCallbacks) {
      binding.scheduleFrame();
    }
  }

  void _syncNow() {
    if (!_nativeActive || !mounted || _owner != this) return;
    final route = _route;
    final routeSettled = route == null ||
        (route.isActive &&
            route.isCurrent &&
            (route.animation?.isCompleted ?? true) &&
            (route.secondaryAnimation?.isDismissed ?? true));
    final gesturing = _gesture?.value ?? false;
    final scrolling = _scrollPosition?.isScrollingNotifier.value ?? false;
    // 弹层/弹窗/菜单在退场动画结束（dispose）前暗色遮罩仍在屏，须以 campusOverlayMountedDepth 保持撤下，
    // 防止 didPop 第 0 帧提前在暗色遮罩最顶层闪白穿模；同时兼容直接修改 campusOverlayDepth 的浮层与单测。
    final overlayCovered = campusOverlayDepth.value > 0 || campusOverlayMountedDepth.value > 0;
    final box = _pillKey.currentContext?.findRenderObject() as RenderBox?;
    if (!widget.enabled || !routeSettled || gesturing || scrolling || overlayCovered || box == null || !box.hasSize || !box.attached) {
      _sendHidden();
      return;
    }

    final media = MediaQuery.of(context);
    final origin = box.localToGlobal(Offset.zero);
    final size = box.size;
    final left = origin.dx;
    final top = origin.dy;
    final right = left + size.width;
    final bottom = top + size.height;
    final topSafe = media.padding.top + kToolbarHeight + 4;
    final bottomSafe = media.size.height - media.viewInsets.bottom - media.padding.bottom - 4;
    final insideViewport = size.width >= 48 &&
        size.height >= 32 &&
        left >= 4 &&
        right <= media.size.width - 4 &&
        top >= topSafe &&
        bottom <= bottomSafe;
    if (!insideViewport) {
      _sendHidden();
      return;
    }

    final palette = CampusPalette.of(context);
    final opaqueBg = _ohosCapsuleFill(palette).toARGB32();
    final fontColor = palette.primary.toARGB32();
    final x = (left * 2).round() / 2;
    final y = (top * 2).round() / 2;
    final w = (size.width * 2).round() / 2;
    final h = (size.height * 2).round() / 2;
    final sig = '1:$x:$y:$w:$h:$fontColor:$opaqueBg';
    if (sig == _sentSignature) return;
    _sentSignature = sig;
    _invoke('sync', <String, Object>{
      'id': _id,
      'visible': true,
      'x': x,
      'y': y,
      'width': w,
      'height': h,
      'fontSize': CampusFontSize.body,
      'iconSize': 16.0,
      'fontColor': fontColor,
      'bgColor': opaqueBg,
    });
  }

  void _sendHidden() {
    if (_sentSignature == '0') return;
    _sentSignature = '0';
    _invoke('hide', <String, Object>{'id': _id});
  }

  @override
  void dispose() {
    if (_nativeActive) {
      WidgetsBinding.instance.removeObserver(this);
      campusOverlayDepth.removeListener(_scheduleSync);
      campusOverlayMountedDepth.removeListener(_scheduleSync);
      _scrollPosition?.removeListener(_scheduleSync);
      _scrollPosition?.isScrollingNotifier.removeListener(_scheduleSync);
      _scrollPosition = null;
      _unbindRoute();
      final wasTop = _owner == this;
      _owners.remove(this);
      _invoke('hide', <String, Object>{'id': _id});
      if (wasTop) {
        final prev = _owner;
        if (prev != null && prev.mounted) {
          prev._sentSignature = null;
          prev._scheduleSync();
        } else {
          _channel.setMethodCallHandler(null);
        }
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
    // 鸿蒙占位按钮对齐顶层 ArkUI PasteButton 的实底色、16dp 线性粘贴框图标与 6dp 间距：
    // 开合弹层、滚动或转场撤下/恢复原生叠加时不再发生图标形态与底色突变。
    final palette = CampusPalette.of(context);
    final fill = _ohosCapsuleFill(palette);
    final pressedFill = Color.alphaBlend(
      palette.onSurface.withValues(alpha: palette.isDark ? .18 : .13),
      palette.surface,
    );
    final disabledFill = Color.alphaBlend(palette.onSurface.withValues(alpha: .05), palette.surface);
    final foreground = widget.enabled ? palette.primary : palette.onSurfaceVariant;
    final button = OutlinedButton(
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
          const Text('粘贴'),
        ],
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
