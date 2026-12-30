import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

Future<String?> requestMangaPin(
  BuildContext context,
  MangaService service, {
  required String title,
  required DisplayOrientationPort? display,
  bool verify = false,
  String? confirm,
}) async {
  if (ModalRoute.isCurrentOf(context) != true) return null;
  final route = CampusPageRoute<String>(
    builder: (page) => MangaPinLockView(
      service: service,
      display: display,
      title: title,
      verify: verify,
      confirm: confirm,
      onBack: () => Navigator.maybePop(page),
      onAccepted: (pin) {
        if (ModalRoute.isCurrentOf(page) == true) Navigator.pop(page, pin);
      },
    ),
  );
  final result = await Navigator.push(context, route);
  await route.completed;
  return result;
}

/// 只在窗口保护就绪后挂载数字键盘。设置密码、进入漫画和后台再锁定共用。
class MangaPinLockView extends StatefulWidget {
  const MangaPinLockView({
    super.key,
    required this.service,
    required this.display,
    required this.onBack,
    required this.onAccepted,
    this.title = '漫画已锁定',
    this.verify = true,
    this.confirm,
  });

  final MangaService service;
  final DisplayOrientationPort? display;
  final VoidCallback onBack;
  final ValueChanged<String> onAccepted;
  final String title;
  final bool verify;
  final String? confirm;

  @override
  State<MangaPinLockView> createState() => _MangaPinLockViewState();
}

class _MangaPinLockViewState extends State<MangaPinLockView> with SingleTickerProviderStateMixin {
  final _owner = Object();
  late Future<void> _ready = _protect();
  late final _shake = AnimationController(vsync: this, duration: const Duration(milliseconds: 300));
  var _digits = '';
  String? _error;
  bool _busy = false;
  int _attempt = 0;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _reset);
    CampusPrivacyGuard.hideChanges.addListener(_cancelSubmit);
  }

  void _cancelSubmit() {
    _attempt++;
    if (_busy) setState(() => _busy = false);
  }

  Future<void> _protect() async {
    try {
      if (widget.display == null && (campusIsAndroid || campusIsOhos)) throw StateError('缺少窗口保护');
      await widget.display?.setPrivacyCaptureSuppressed(_owner, true);
    } catch (error, stack) {
      campusLog('[Manga] action=protectPin errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  void _reset() {
    _attempt++;
    setState(() {
      _digits = '';
      _error = null;
      _busy = false;
    });
  }

  @override
  void dispose() {
    CampusPrivacyGuard.hideChanges.removeListener(_cancelSubmit);
    _lifecycle.dispose();
    _shake.dispose();
    unawaited(widget.display?.setPrivacyCaptureSuppressed(_owner, false).catchError((Object error, StackTrace stack) {
      campusLog('[Manga] action=releasePin errorType=${error.runtimeType}\n$stack');
    }));
    super.dispose();
  }

  void _haptic(Future<void> feedback) {
    unawaited(feedback.catchError((Object error, StackTrace stack) {
      campusLog('[Manga] action=pinHaptic errorType=${error.runtimeType}\n$stack');
    }));
  }

  // 实体键盘沿用触屏键盘的忙态、长度和手动确认规则。
  void _digit(int number) {
    if (!_busy && _digits.length < 6) _change('$_digits$number');
  }

  void _backspace() {
    if (!_busy && _digits.isNotEmpty) _change(_digits.substring(0, _digits.length - 1));
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) unawaited(_submit());
    } else if (key == LogicalKeyboardKey.backspace) {
      if (event is KeyDownEvent) _backspace();
    } else {
      final first = key.keyId >= LogicalKeyboardKey.numpad0.keyId
          ? LogicalKeyboardKey.numpad0 : LogicalKeyboardKey.digit0;
      final digit = key.keyId - first.keyId;
      if (digit < 0 || digit > 9) return KeyEventResult.ignored;
      if (event is KeyDownEvent) _digit(digit);
    }
    return KeyEventResult.handled;
  }

  void _change(String digits) {
    _haptic(HapticFeedback.selectionClick());
    setState(() {
      _digits = digits;
      _error = null;
    });
  }

  Future<void> _submit() async {
    if (_busy || _digits.length < 4 || CampusPrivacyGuard.isPeeping) return;
    final hideRevision = CampusPrivacyGuard.hideRevision;
    final attempt = ++_attempt;
    final pin = _digits;
    setState(() => _busy = true);
    String? message;
    try {
      if (widget.verify && !await widget.service.workspace.verifyMangaPin(pin)) {
        message = _wrong;
      } else if (widget.confirm != null && pin != widget.confirm) {
        message = _mismatch;
      }
    } catch (error, stack) {
      campusLog('[Manga] action=verifyPin errorType=${error.runtimeType}\n$stack');
      message = _failure;
    }
    if (!mounted || attempt != _attempt || CampusPrivacyGuard.isPeeping ||
        hideRevision != CampusPrivacyGuard.hideRevision) {
      return;
    }
    if (message == null) {
      _haptic(HapticFeedback.lightImpact());
      widget.onAccepted(pin);
      return;
    }
    setState(() {
      _digits = '';
      _busy = false;
      _error = message;
    });
    _haptic(HapticFeedback.heavyImpact());
    if (CampusMotion.allowed(context)) unawaited(_shake.forward(from: 0));
  }

  Widget _keypad(BuildContext context, double diameter, double horizontal, double vertical) {
    final palette = CampusPalette.of(context);
    final style = ButtonStyle(
      shape: const WidgetStatePropertyAll(CircleBorder()),
      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      backgroundBuilder: (_, states, child) {
        final pressed = states.contains(WidgetState.pressed) || states.contains(WidgetState.focused);
        return DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: palette.onSurface.withValues(
              alpha: palette.isDark ? (pressed ? .18 : .10) : (pressed ? .13 : .07),
            ),
          ),
          child: child,
        );
      },
    );
    final digitStyle = Theme.of(context).textTheme.bodyLarge!.copyWith(
      fontSize: CampusFontSize.headline, height: 1.2, fontWeight: FontWeight.w500, color: palette.onSurface,
    );
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);

    Widget key(int number) => SizedBox.square(
      dimension: diameter,
      child: TextButton(
        style: style,
        onPressed: _busy || _digits.length == 6 ? null : () => _digit(number),
        child: Text('$number', textScaler: scaler, style: digitStyle),
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: vertical,
      children: [
        for (var row = 0; row < 3; row++)
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: horizontal,
            children: [for (var i = 1; i <= 3; i++) key(3 * row + i)],
          ),
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: horizontal,
          children: [
            SizedBox.square(dimension: diameter),
            key(0),
            SizedBox.square(
              dimension: diameter,
              child: IconButton(
                tooltip: '退格',
                onPressed: _digits.isEmpty || _busy ? null : _backspace,
                icon: const CampusIcon(CampusIcons.backspace),
              ),
            ),
          ],
        ),
      ],
    );
  }

  static const _wrong = '密码错误，请重试';
  static const _mismatch = '两次输入不一致，请重试';
  static const _failure = '无法验证密码，请重试';
  static const _hint = '请输入4至6位数字密码';
  static const _dotsWidth = 6 * CampusGap.medium + 5 * CampusGap.large;

  Widget _header(BuildContext context, double width, bool standard) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    // 狭屏不足一行时也给所有错误留出相同高度，键盘和确认按钮不随错误跳动。
    double hintHeight = 0;
    for (final sample in const [_hint, _mismatch, _failure, _wrong]) {
      final line = campusTextPainter(context, sample, style: text.bodyMedium, maxWidth: width);
      hintHeight = math.max(hintHeight, line.height);
      line.dispose();
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (standard) ...[
          CampusIcon(CampusIcons.lock, size: 32, color: palette.primary),
          const SizedBox(height: CampusGap.medium),
        ],
        BalancedText(
          widget.title,
          style: text.titleLarge?.copyWith(fontSize: CampusFontSize.dialogTitle, fontWeight: FontWeight.w600),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: CampusGap.small),
        Semantics(
          liveRegion: true,
          child: SizedBox(
            height: hintHeight,
            child: Center(
              child: BalancedText(
                _error ?? _hint,
                textAlign: TextAlign.center,
                style: text.bodyMedium?.copyWith(color: _error == null ? palette.onSurfaceVariant : palette.danger),
              ),
            ),
          ),
        ),
        SizedBox(height: standard ? CampusGap.section : CampusGap.medium),
        AnimatedBuilder(
          animation: _shake,
          builder: (_, child) => Transform.translate(
            offset: Offset(math.sin(_shake.value * 6 * math.pi) * (1 - _shake.value) * CampusGap.medium, 0),
            child: child,
          ),
          child: Semantics(
            label: '已输入 ${_digits.length} 位',
            child: SizedBox(
              width: _dotsWidth,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (var i = 0; i < 6; i++)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i < _digits.length ? palette.onSurface : null,
                        border: Border.all(color: palette.outline),
                      ),
                      child: const SizedBox.square(dimension: CampusGap.medium),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _form(BuildContext context, BoxConstraints bounds) {
    final split = bounds.maxHeight < 480 || (bounds.maxHeight < 600 && bounds.maxWidth > bounds.maxHeight);
    final standard = bounds.maxHeight >= 600;
    const minKeypad = 3 * kMinInteractiveDimension + 2 * CampusGap.medium;
    final minWidth = minKeypad + (split ? _dotsWidth + CampusGap.small : 0);
    final margin = ((bounds.maxWidth - minWidth) / 2).clamp(0.0, CampusGap.large);
    final width = bounds.maxWidth - 2 * margin;
    final diameter = split ? kMinInteractiveDimension
        : ((width - 2 * CampusGap.medium) / 3).clamp(kMinInteractiveDimension, standard ? 72.0 : 64.0);
    final spare = width - 3 * diameter - (split ? _dotsWidth + CampusGap.small : 0);
    final gap = (spare / 2).clamp(CampusGap.medium, CampusGap.section);
    final keypad = _keypad(context, diameter, gap, standard ? CampusGap.medium : CampusGap.small);
    final remaining = width - 3 * diameter - 2 * gap;
    // 320dp 分栏时收掉栏间留白，六个圆点仍能保留 16dp 间隔。
    final between = (remaining - _dotsWidth).clamp(0.0, CampusGap.section);
    final leftWidth = split ? (remaining - between).clamp(0.0, 264.0) : math.min(360.0, width);

    // 极矮或放大文字时，单独滚动超出部分，让确认按钮始终留在安全区内。
    Widget scroll(Widget child) => CampusScrollFade(
      child: SingleChildScrollView(primary: false, child: child),
    );

    final form = SizedBox(
      width: leftWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: scroll(Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _header(context, leftWidth, standard),
                if (!split) ...[
                  SizedBox(height: standard ? CampusGap.section : CampusGap.large),
                  keypad,
                ],
              ],
            )),
          ),
          const SizedBox(height: CampusGap.large),
          SizedBox(
            width: split && between < CampusGap.small ? math.max(0.0, leftWidth - CampusGap.large) : 264,
            child: FilledButton.icon(
              style: campusProminent.copyWith(
                minimumSize: const WidgetStatePropertyAll(Size(0, kMinInteractiveDimension)),
                padding: const WidgetStatePropertyAll(EdgeInsets.all(CampusGap.tight)),
              ),
              onPressed: _digits.length >= 4 && !_busy ? _submit : null,
              icon: _busy ? const CampusLoader(size: 18) : CampusIcon(widget.verify ? CampusIcons.unlock : CampusIcons.check, size: 18),
              label: Text(widget.verify ? '解锁' : '确认', textAlign: TextAlign.center),
            ),
          ),
        ],
      ),
    );
    return Center(
      child: split ? Row(
        mainAxisSize: MainAxisSize.min,
        spacing: between,
        children: [form, scroll(keypad)],
      ) : form,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final padding = MediaQuery.paddingOf(context);
    return CampusPrivacyGuard(
      child: Scaffold(
        backgroundColor: palette.surface,
        extendBodyBehindAppBar: true,
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leading: Center(
            child: CampusGlassCircleButton(
              icon: const CampusIcon(CampusIcons.back),
              label: '返回',
              onPressed: widget.onBack,
              size: 44,
            ),
          ),
        ),
        body: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [palette.backgroundTop, palette.backgroundBottom],
            ),
          ),
          child: FutureBuilder<void>(
            future: _ready,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const CampusLoading(label: '正在保护屏幕');
              }
              if (snapshot.hasError) {
                return CampusLoadError(
                  message: '屏幕保护开启失败',
                  onRetry: () => setState(() {
                    _ready = _protect();
                  }),
                );
              }
              return Focus(
                autofocus: true,
                onKeyEvent: _key,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(padding.left, padding.top + kToolbarHeight, padding.right, padding.bottom),
                  child: LayoutBuilder(builder: _form),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
