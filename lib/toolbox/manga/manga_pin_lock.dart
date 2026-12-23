import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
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
  }

  Future<void> _protect() async {
    try {
      if (widget.display == null && campusIsAndroid) throw StateError('缺少窗口保护');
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
    _lifecycle.dispose();
    _shake.dispose();
    unawaited(widget.display?.setPrivacyCaptureSuppressed(_owner, false).catchError((Object error, StackTrace stack) {
      campusLog('[Manga] action=releasePin errorType=${error.runtimeType}\n$stack');
    }));
    super.dispose();
  }

  void _change(String digits) {
    setState(() {
      _digits = digits;
      _error = null;
    });
  }

  Future<void> _submit() async {
    if (_busy || _digits.length < 4) return;
    final attempt = ++_attempt;
    final pin = _digits;
    setState(() => _busy = true);
    String? message;
    try {
      if (widget.verify && !await widget.service.workspace.verifyMangaPin(pin)) {
        message = '密码错误，请重试';
      } else if (widget.confirm != null && pin != widget.confirm) {
        message = '两次输入不一致，请重试';
      }
    } catch (error, stack) {
      campusLog('[Manga] action=verifyPin errorType=${error.runtimeType}\n$stack');
      message = '无法验证密码，请重试';
    }
    if (!mounted || attempt != _attempt) return;
    if (message == null) {
      widget.onAccepted(pin);
      return;
    }
    setState(() {
      _digits = '';
      _busy = false;
      _error = message;
    });
    if (CampusMotion.allowed(context)) unawaited(_shake.forward(from: 0));
  }

  Widget _digit(int number) => Expanded(
    child: FilledButton(
      onPressed: _busy || _digits.length == 6 ? null : () => _change('$_digits$number'),
      child: Text('$number', style: const TextStyle(fontSize: CampusFontSize.dialogTitle)),
    ),
  );

  Widget _form(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: CampusGap.medium,
      children: [
        CampusIcon(CampusIcons.lock, size: 36, color: palette.primary),
        Text(widget.title, style: text.headlineMedium, textAlign: TextAlign.center),
        Semantics(
          liveRegion: true,
          child: Text(
            _error ?? '请输入 4 至 6 位数字密码',
            textAlign: TextAlign.center,
            style: text.bodyMedium?.copyWith(color: _error == null ? palette.onSurfaceVariant : palette.danger),
          ),
        ),
        AnimatedBuilder(
          animation: _shake,
          builder: (_, child) => Transform.translate(
            offset: Offset(math.sin(_shake.value * 6 * math.pi) * (1 - _shake.value) * CampusGap.medium, 0),
            child: child,
          ),
          child: Semantics(
            label: '已输入 ${_digits.length} 位',
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: CampusGap.large),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: CampusGap.medium,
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
        for (var row = 0; row < 3; row++)
          Row(
            spacing: CampusGap.medium,
            children: [for (var i = 1; i <= 3; i++) _digit(3 * row + i)],
          ),
        Row(
          spacing: CampusGap.medium,
          children: [
            Expanded(
              child: IconButton(
                tooltip: '退格',
                onPressed: _digits.isEmpty || _busy ? null : () => _change(_digits.substring(0, _digits.length - 1)),
                icon: const CampusIcon(CampusIcons.backspace),
              ),
            ),
            _digit(0),
            Expanded(
              child: FilledButton.icon(
                style: campusProminent.copyWith(padding: const WidgetStatePropertyAll(EdgeInsets.all(CampusGap.tight))),
                onPressed: _digits.length >= 4 && !_busy ? _submit : null,
                icon: _busy ? const CampusLoader(size: 18) : CampusIcon(widget.verify ? CampusIcons.unlock : CampusIcons.check, size: 18),
                label: Text(widget.verify ? '解锁' : '确认', textAlign: TextAlign.center),
              ),
            ),
          ],
        ),
      ],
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
              return CampusScrollFade(
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        CampusGap.large + padding.left,
                        padding.top + kToolbarHeight + CampusGap.medium,
                        CampusGap.large + padding.right,
                        padding.bottom + CampusGap.section,
                      ),
                      sliver: SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 360),
                            child: CampusOverlayGlass(
                              radius: 32,
                              floating: true,
                              child: Padding(padding: const EdgeInsets.all(CampusGap.large), child: _form(context)),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
