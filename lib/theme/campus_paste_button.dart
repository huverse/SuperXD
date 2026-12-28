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

  @visibleForTesting
  static void debugResetOhosLabel() => _CampusPasteButtonState._ohosLabel = _CampusPasteButtonState._defaultLabel;

  @override
  State<CampusPasteButton> createState() => _CampusPasteButtonState();
}

typedef _PasteSyncPayload = ({String signature, Map<String, Object> payload});

class _CampusPasteButtonState extends State<CampusPasteButton> with WidgetsBindingObserver {
  static const _channel = MethodChannel('superxd/paste_button');
  static const _maxTextScale = 1.3;
  static const _defaultLabel = '粘贴';
  static String _ohosLabel = _defaultLabel;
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
      winner._invokeSync(winnerSync.payload);
    }
  }

  static void _applyOhosLabel(String next) {
    final trimmed = next.trim();
    if (trimmed.isEmpty || trimmed == _ohosLabel) return;
    _ohosLabel = trimmed;
    for (final instance in List<_CampusPasteButtonState>.of(_instances)) {
      if (!instance.mounted) continue;
      instance._sentSignature = null;
      instance._markLabelChanged();
    }
    _scheduleReconcile();
  }

  void _markLabelChanged() {
    if (!mounted) return;
    setState(() {});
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

  void _invokeSync(Map<String, Object> arguments) {
    _channel.invokeMethod<Object?>('sync', arguments).then((result) {
      if (!mounted || !_nativeActive || !campusOhos) return;
      if (result is String) {
        _applyOhosLabel(result);
      }
    }).catchError((Object error, StackTrace stack) {
      campusLog('[PasteButton] action=sync errorType=${error.runtimeType}\n$stack');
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
  void didChangeLocales(List<Locale>? locales) {
    if (!_nativeActive) return;
    _sentSignature = null;
    _scheduleReconcile();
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

  static String _ohosFontKey(String? fontFamily) => switch (fontFamily) {
    'Maple Mono NF CN' => 'maple',
    'Noto Serif SC' => 'serif',
    _ => 'system',
  };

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
    final themeFont = Theme.of(context).textTheme.bodyLarge?.fontFamily;
    final fontFamily = _ohosFontKey(themeFont);
    final scaledFontSize = media.textScaler.clamp(maxScaleFactor: _maxTextScale).scale(CampusFontSize.body);
    final fontSize = (scaledFontSize * 10).round() / 10;
    final x = (buttonRect.left * 10).round() / 10;
    final y = (buttonRect.top * 10).round() / 10;
    final w = (size.width * 10).round() / 10;
    final h = (size.height * 10).round() / 10;
    final label = _ohosLabel;
    final sig = '1:$x:$y:$w:$h:$fontSize:$fontColor:$opaqueBg:$fontFamily:$label';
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
        'fontFamily': fontFamily,
        'label': label,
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
    final fontFamily = Theme.of(context).textTheme.bodyLarge?.fontFamily;
    // 清除 outlinedButtonTheme 的 height: 1.25（比例行距会把 Maple 等字体视觉上移约 1px），
    // 按字体自然度量垂直居中，与顶层 ArkUI PasteButton 内部 Text 对齐。
    final labelStyle = TextStyle(
      fontFamily: fontFamily,
      fontSize: CampusFontSize.body,
      fontWeight: FontWeight.w500,
      color: foreground,
    );
    final button = MediaQuery.withClampedTextScaling(
      maxScaleFactor: _maxTextScale,
      child: OutlinedButton(
        key: _pillKey,
        style: ButtonStyle(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12, vertical: 7)),
          minimumSize: const WidgetStatePropertyAll(Size(40, 38)),
          textStyle: WidgetStatePropertyAll(labelStyle),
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
            Flexible(
              child: Text(
                _ohosLabel,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.fade,
                style: labelStyle,
              ),
            ),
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

// 鸿蒙 PasteButton（PasteIconStyle.LINES）同构线性粘贴框图标（对齐 OpenHarmony Apache-2.0
// ohos_paste_button_line.svg 24×24 几何路径），仅用于鸿蒙原生叠加撤下时的 Flutter 占位按钮，
// 避免与顶层安全控件切换时发生图标变脸与横移。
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

  static final Path _unitPath = _buildUnitPath();

  static Path _buildUnitPath() {
    final path = Path()..fillType = PathFillType.nonZero;
    // 基于 24×24 坐标与 (2, 2) 平移，与鸿蒙系统 PasteIconStyle.LINES 逐像素对齐。
    const dx = 2.0;
    const dy = 2.0;

    // 1) 前景虚线圆角方框：左下角
    path
      ..moveTo(1.5 + dx, 16.397 + dy)
      ..lineTo(1.5 + dx, 16.750453 + dy)
      ..cubicTo(1.5 + dx, 17.6599717 + dy, 2.1940361 + dx, 18.4074121 + dy, 3.08146332 + dx, 18.4921992 + dy)
      ..lineTo(3.25 + dx, 18.5002091 + dy)
      ..lineTo(4.117 + dx, 18.5 + dy)
      ..lineTo(4.117 + dx, 20.0 + dy)
      ..lineTo(3.25 + dx, 20.0 + dy)
      ..cubicTo(1.45507456 + dx, 20.0 + dy, 0.0 + dx, 18.5451283 + dy, 0.0 + dx, 16.750453 + dy)
      ..lineTo(0.0 + dx, 16.397 + dy)
      ..close();

    // 2) 下边中段短线
    path.addRect(const Rect.fromLTRB(6.176 + dx, 18.5 + dy, 11.323 + dx, 20.0 + dy));

    // 3) 右下角
    path
      ..moveTo(17.5 + dx, 16.397 + dy)
      ..lineTo(17.5 + dx, 16.750453 + dy)
      ..cubicTo(17.5 + dx, 18.5451283 + dy, 16.0449254 + dx, 20.0 + dy, 14.25 + dx, 20.0 + dy)
      ..lineTo(13.382 + dx, 20.0 + dy)
      ..lineTo(13.382 + dx, 18.5 + dy)
      ..lineTo(14.25 + dx, 18.5002091 + dy)
      ..cubicTo(15.1596455 + dx, 18.5002091 + dy, 15.9071901 + dx, 17.8062697 + dy, 15.991989 + dx, 16.9189662 + dy)
      ..lineTo(16.0 + dx, 16.750453 + dy)
      ..lineTo(16.0 + dx, 16.397 + dy)
      ..close();

    // 4) 左右中段短线
    path
      ..addRect(const Rect.fromLTRB(0.0 + dx, 8.161 + dy, 1.5 + dx, 14.338 + dy))
      ..addRect(const Rect.fromLTRB(16.0 + dx, 8.161 + dy, 17.5 + dx, 14.338 + dy));

    // 5) 左上角
    path
      ..moveTo(4.117 + dx, 2.5 + dy)
      ..lineTo(4.117 + dx, 3.999 + dy)
      ..lineTo(3.25 + dx, 3.99979092 + dy)
      ..cubicTo(2.34035453 + dx, 3.99979092 + dy, 1.59280988 + dx, 4.69373028 + dy, 1.50801101 + dx, 5.58103381 + dy)
      ..lineTo(1.5 + dx, 5.749547 + dy)
      ..lineTo(1.5 + dx, 6.102 + dy)
      ..lineTo(0.0 + dx, 6.102 + dy)
      ..lineTo(0.0 + dx, 5.749547 + dy)
      ..cubicTo(0.0 + dx, 3.95487175 + dy, 1.45507456 + dx, 2.5 + dy, 3.25 + dx, 2.5 + dy)
      ..close();

    // 6) 右上角
    path
      ..moveTo(14.25 + dx, 2.5 + dy)
      ..cubicTo(16.0449254 + dx, 2.5 + dy, 17.5 + dx, 3.95487175 + dy, 17.5 + dx, 5.749547 + dy)
      ..lineTo(17.5 + dx, 6.102 + dy)
      ..lineTo(16.0 + dx, 6.102 + dy)
      ..lineTo(16.0 + dx, 5.749547 + dy)
      ..cubicTo(16.0 + dx, 4.84002832 + dy, 15.3059639 + dx, 4.09258786 + dy, 14.4185367 + dx, 4.00780081 + dy)
      ..lineTo(14.25 + dx, 3.99979092 + dy)
      ..lineTo(13.382 + dx, 3.999 + dy)
      ..lineTo(13.382 + dx, 2.5 + dy)
      ..close();

    // 7) 上边中段短线
    path.addRect(const Rect.fromLTRB(6.176 + dx, 2.5 + dy, 11.323 + dx, 3.999 + dy));

    // 8) 右上叠层背板 L 形轮廓
    path
      ..moveTo(13.590287 + dx, 0.0 + dy)
      ..cubicTo(15.8190838 + dx, 0.0 + dy, 16.6272994 + dx, 0.23206403 + dy, 17.4421143 + dx, 0.66783176 + dy)
      ..cubicTo(18.2569291 + dx, 1.10359949 + dy, 18.8964005 + dx, 1.74307093 + dy, 19.3321682 + dx, 2.55788574 + dy)
      ..cubicTo(19.767936 + dx, 3.37270056 + dy, 20.0 + dx, 4.18091615 + dy, 20.0 + dx, 6.409713 + dy)
      ..lineTo(20.0 + dx, 12.3722296 + dy)
      ..cubicTo(20.0 + dx, 14.1552671 + dy, 19.8143488 + dx, 14.8018396 + dy, 19.4657346 + dx, 15.4536914 + dy)
      ..cubicTo(19.2202776 + dx, 15.9126561 + dy, 18.8940321 + dx, 16.3020799 + dy, 18.4949174 + dx, 16.6140435 + dy)
      ..cubicTo(18.4981214 + dx, 16.4695118 + dy, 18.5 + dx, 16.316606 + dy, 18.5 + dx, 16.1541722 + dy)
      ..lineTo(18.5 + dx, 6.3458278 + dy)
      ..cubicTo(18.5 + dx, 4.97563815 + dy, 18.3663256 + dx, 4.28341544 + dy, 17.9811141 + dx, 3.56313259 + dy)
      ..cubicTo(17.6264537 + dx, 2.89997522 + dy, 17.1000248 + dx, 2.3735463 + dy, 16.4368674 + dx, 2.01888586 + dy)
      ..cubicTo(15.7646034 + dx, 1.65935514 + dy, 15.1167829 + dx, 1.51894119 + dy, 13.9193798 + dx, 1.50181725 + dy)
      ..lineTo(3.8458278 + dx, 1.5 + dy)
      ..cubicTo(3.68310622 + dx, 1.5 + dy, 3.5299464 + dx, 1.50188529 + dy, 3.38516578 + dx, 1.50585327 + dy)
      ..cubicTo(3.69792007 + dx, 1.10596794 + dy, 4.0873439 + dx, 0.77972241 + dy, 4.54630859 + dx, 0.53426541 + dy)
      ..cubicTo(5.19816044 + dx, 0.18565122 + dy, 5.84473292 + dx, 0.0 + dy, 7.6277704 + dx, 0.0 + dy)
      ..close();

    // 9) 居中加号（竖臂 + 左臂）与右臂断开切口
    path
      ..moveTo(8.75 + dx, 6.25 + dy)
      ..cubicTo(9.1642136 + dx, 6.25 + dy, 9.5 + dx, 6.58578644 + dy, 9.5 + dx, 7.0 + dy)
      ..lineTo(9.5 + dx, 15.5 + dy)
      ..cubicTo(9.5 + dx, 15.9142136 + dy, 9.1642136 + dx, 16.25 + dy, 8.75 + dx, 16.25 + dy)
      ..cubicTo(8.3357864 + dx, 16.25 + dy, 8.0 + dx, 15.9142136 + dy, 8.0 + dx, 15.5 + dy)
      ..lineTo(8.0 + dx, 12.0 + dy)
      ..lineTo(4.5 + dx, 12.0 + dy)
      ..cubicTo(4.08578644 + dx, 12.0 + dy, 3.75 + dx, 11.6642136 + dy, 3.75 + dx, 11.25 + dy)
      ..cubicTo(3.75 + dx, 10.8357864 + dy, 4.08578644 + dx, 10.5 + dy, 4.5 + dx, 10.5 + dy)
      ..lineTo(8.0 + dx, 10.5 + dy)
      ..lineTo(8.0 + dx, 7.0 + dy)
      ..cubicTo(8.0 + dx, 6.58578644 + dy, 8.3357864 + dx, 6.25 + dy, 8.75 + dx, 6.25 + dy)
      ..close();

    path
      ..moveTo(13.0 + dx, 10.5 + dy)
      ..cubicTo(13.4142136 + dx, 10.5 + dy, 13.75 + dx, 10.8357864 + dy, 13.75 + dx, 11.25 + dy)
      ..cubicTo(13.75 + dx, 11.6642136 + dy, 13.4142136 + dx, 12.0 + dy, 13.0 + dx, 12.0 + dy)
      ..lineTo(10.5 + dx, 12.0 + dy)
      ..lineTo(10.5 + dx, 10.5 + dy)
      ..close();

    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / 24, size.height / 24)
      ..drawPath(
        _unitPath,
        Paint()
          ..color = color
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_OhosPasteGlyphPainter oldDelegate) => oldDelegate.color != color;
}
