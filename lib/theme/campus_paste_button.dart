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
      _owners.add(this);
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
    final overlayCovered = campusOverlayDepth.value > 0;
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
    final neutralOverlay = palette.onSurface.withValues(alpha: palette.isDark ? .10 : .07);
    final opaqueBg = Color.alphaBlend(neutralOverlay, palette.surface).toARGB32();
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

  @override
  Widget build(BuildContext context) {
    final button = OutlinedButton.icon(
      key: _nativeActive ? _pillKey : null,
      style: _nativeActive ? const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap) : null,
      onPressed: widget.enabled ? _pasteFallback : null,
      icon: const CampusIcon(CampusIcons.paste),
      label: const Text('粘贴'),
    );
    if (!_nativeActive) return button;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Center(widthFactor: 1, child: button),
    );
  }
}
