import 'dart:async';
import 'dart:ui' show DisplayFeatureType;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_overlay.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_settings_sheet.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_viewport.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaReaderPage extends StatefulWidget {
  const MangaReaderPage({
    super.key,
    required this.runtime,
    required this.service,
    required this.chapterId,
    this.filter = const MangaChapterFilter(sort: MangaChapterSort.number),
    this.incognito,
    this.restart = false,
    this.onClosed,
  });

  final ToolboxRuntime runtime;
  final MangaService service;
  final int chapterId;
  final MangaChapterFilter filter;
  final bool? incognito;
  final bool restart;
  final Future<void> Function()? onClosed;

  @override
  State<MangaReaderPage> createState() => _MangaReaderPageState();
}

enum _PageAction { cover, save }

typedef _Window = (DisplayOrientationRequest, DisplayUiChrome);

class _MangaReaderPageState extends State<MangaReaderPage> {
  late final _reader = MangaReaderController(
    service: widget.service,
    chapterId: widget.chapterId,
    filter: widget.filter,
    incognito: widget.incognito,
    restart: widget.restart,
    onError: (message) {
      if (mounted && !_leaving) showCampusToast(context, message);
    },
  );
  late final _overlay = MangaReaderOverlay(controller: _reader, onBack: _back, onSettings: _settings);
  final _viewportKey = GlobalKey();
  late final _viewport = Listener(
    key: _viewportKey,
    onPointerDown: (_) => _reader.pauseAutoScroll(),
    child: Builder(
      builder: (context) {
        final features = MediaQuery.maybeDisplayFeaturesOf(context);
        final hinge = features
            ?.where(
              (f) =>
                  (f.type == DisplayFeatureType.hinge || f.type == DisplayFeatureType.fold) &&
                  f.bounds.height > f.bounds.width &&
                  f.bounds.left > 0 &&
                  f.bounds.right < MediaQuery.sizeOf(context).width,
            )
            .firstOrNull;
        return MangaReaderViewport(
          controller: _reader,
          onToggleOverlay: _reader.toggleOverlay,
          onPageActions: _pageActions,
          onVerify: widget.service.challengeBridge == null ? null : _verify,
          hinge: hinge?.bounds,
        );
      },
    ),
  );
  late final _display = widget.runtime.displayOrientation;
  late final AppLifecycleListener _lifecycle;
  final _owner = Object();
  final _leases = <DisplayLease>{};
  DisplayLease? _active;
  _Window? _window;
  int _windowGeneration = 0;
  bool _windowFailed = false;
  bool _private = false;
  bool _retained = false;
  bool _protected = false;
  bool _privacyFailed = false;
  int _privacyGeneration = 0;
  bool _leaving = false;
  bool _foreground = true;
  bool _busy = false;
  bool _awake = false;
  double? _brightness;
  late Record _last;

  // 纹理完成与锚点变更只重绘视口。方向、隐身等窗口操作不随每块瓦片重复执行。
  Record get _state => (_reader.session, _reader.loading, _reader.failed, _reader.preferences, _reader.orientation, _reader.overlayVisible);
  bool get _loaded => !_reader.loading && !_reader.failed && _reader.session != null;
  bool get _ready => _loaded && (_display == null || _active != null) && (!_reader.incognito || _protected);

  @override
  void initState() {
    super.initState();
    _last = _state;
    _reader.addListener(_changed);
    _lifecycle = AppLifecycleListener(onStateChange: _lifecycleChanged);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.detached) _lifecycleChanged(state);
    unawaited(_reader.load());
  }

  void _lifecycleChanged(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_leaving || _foreground == active) return;
    _foreground = active;
    _reader.setForeground(active);
    _updateScreen();
  }

  void _changed() {
    if (_leaving || _last == _state) return;
    setState(() => _last = _state);
    if (!_loaded) {
      _retained = false;
    } else {
      _retained = _viewportKey.currentContext != null;
      _updateWindow();
      if (_private != _reader.incognito) _updatePrivacy(_reader.incognito);
    }
    _updateScreen();
  }

  void _log(String action, Object error, StackTrace stack) {
    campusLog('[MangaReader] action=$action errorType=${error.runtimeType}\n$stack');
  }

  Future<void> _attempt(String action, Future<void> Function() run) async {
    try {
      await run();
    } catch (error, stack) {
      _log(action, error, stack);
    }
  }

  void _updateWindow() {
    final display = _display;
    if (display == null) return;
    final orientation = switch (_reader.orientation) {
      MangaReaderOrientation.landscape || MangaReaderOrientation.lockedLandscape => DisplayOrientationRequest.landscape,
      MangaReaderOrientation.portrait || MangaReaderOrientation.lockedPortrait => DisplayOrientationRequest.portraitLocked,
      MangaReaderOrientation.reversePortrait => DisplayOrientationRequest.reversePortrait,
      MangaReaderOrientation.followDefault || MangaReaderOrientation.free => DisplayOrientationRequest.free,
    };
    final chrome = _reader.preferences.fullscreen ? DisplayUiChrome.immersiveSticky : DisplayUiChrome.edgeToEdge;
    final next = (orientation, chrome);
    if (_window == next) return;
    _window = next;
    _windowFailed = false;
    unawaited(_rotate(display, next, ++_windowGeneration));
  }

  // 新租约生效后才归还旧租约，避免中间恢复竖屏或意外撤掉同一 owner 的隐身保护。
  Future<void> _rotate(DisplayOrientationPort display, _Window request, int generation) async {
    DisplayLease? lease;
    try {
      lease = display.acquire(_owner, request.$1, request.$2);
      _leases.add(lease);
      await lease.ready;
      if (_leaving || generation != _windowGeneration) return;
      final previous = _active;
      setState(() => _active = lease);
      if (previous != null) await _release(previous);
    } catch (error, stack) {
      _log('orientation', error, stack);
      if (!mounted || _leaving || generation != _windowGeneration) return;
      if (_active == null) {
        setState(() => _windowFailed = true);
      } else {
        showCampusToast(context, '屏幕方向切换失败');
      }
    } finally {
      if (!_leaving && lease != null && lease != _active) await _release(lease);
    }
  }

  Future<void> _release(DisplayLease lease) async {
    if (_leases.remove(lease)) await _attempt('release', lease.release);
  }

  void _updatePrivacy(bool enabled) {
    final generation = ++_privacyGeneration;
    _private = enabled;
    _protected = false;
    _privacyFailed = false;
    if (enabled) {
      unawaited(_protect(generation));
    } else {
      // 退出隐身先提交普通模式的画面，再让原生恢复采集。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_leaving && generation == _privacyGeneration) unawaited(_unprotect());
      });
    }
  }

  Future<void> _protect(int generation) async {
    try {
      final display = _display;
      if (display == null && campusIsAndroid) throw StateError('缺少窗口保护');
      await display?.setPrivacyCaptureSuppressed(_owner, true);
      if (_leaving || generation != _privacyGeneration) return;
      setState(() => _protected = true);
    } catch (error, stack) {
      _log('privacy', error, stack);
      if (_leaving || generation != _privacyGeneration) return;
      setState(() => _privacyFailed = true);
    }
  }

  Future<void> _unprotect() async {
    final display = _display;
    if (display != null) await _attempt('restore_capture', () => display.setPrivacyCaptureSuppressed(_owner, false));
  }

  void _updateScreen() {
    final prefs = _reader.preferences;
    final active = !_leaving && _foreground && _reader.session != null && !_reader.failed;
    final awake = active && prefs.keepScreenOn;
    if (_awake != awake) {
      _awake = awake;
      unawaited(_attempt('wakelock', () => WakelockPlus.toggle(enable: awake)));
    }
    // 负值由画布在最低应用亮度之上叠加黑幕，绝不改系统全局亮度。
    final brightness = active && prefs.customBrightness ? prefs.brightness.clamp(0.0, 1.0) : null;
    if (_brightness != brightness) {
      _brightness = brightness;
      unawaited(
        _attempt(
          'brightness',
          () => brightness == null
              ? ScreenBrightness.instance.resetApplicationScreenBrightness()
              : ScreenBrightness.instance.setApplicationScreenBrightness(brightness),
        ),
      );
    }
  }

  void _leave() {
    if (_leaving) return;
    _leaving = true;
    // 返回键与返回手势都在退场开始时停表并提交一次进度，纹理留到退场结束。
    _reader.setForeground(false, keepTextures: true);
    _updateScreen();
  }

  @override
  void dispose() {
    _reader.removeListener(_changed);
    _lifecycle.dispose();
    _leave();
    // 隐身状态贯穿整个退场动画。等页面从树中移除后再退出安全窗口。
    if (_privacyGeneration > 0) unawaited(_unprotect());
    for (final lease in _leases.toList()) {
      unawaited(_release(lease));
    }
    final onClosed = widget.onClosed;
    unawaited(
      _attempt('close', () async {
        await _reader.close();
        await onClosed?.call();
      }),
    );
    super.dispose();
  }

  void _back() {
    if (_leaving || _busy || ModalRoute.isCurrentOf(context) != true) return;
    unawaited(Navigator.maybePop(context));
  }

  Future<void> _settings() async {
    _reader.pauseAutoScroll();
    await showMangaReaderSettings(context, _reader);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (!_ready || _leaving || !_foreground || _busy || campusOverlayDepth.value != 0 || ModalRoute.isCurrentOf(context) != true) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final prefs = _reader.preferences;
    final rtl = _reader.mode == MangaReadingMode.rtl;
    final forward = switch (key) {
      LogicalKeyboardKey.audioVolumeUp when prefs.volumeKeys => prefs.invertVolume,
      LogicalKeyboardKey.audioVolumeDown when prefs.volumeKeys => !prefs.invertVolume,
      LogicalKeyboardKey.arrowRight => !rtl,
      LogicalKeyboardKey.arrowLeft => rtl,
      LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.pageUp => false,
      LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.pageDown || LogicalKeyboardKey.space => true,
      _ => null,
    };
    if (forward == null) return KeyEventResult.ignored;
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      _reader.pauseAutoScroll();
      _reader.step(forward);
    }
    return KeyEventResult.handled;
  }

  Future<void> _pageActions(int index) async {
    if (_busy || !_ready || _leaving) return;
    _reader.pauseAutoScroll();
    _busy = true;
    final session = _reader.session;
    try {
      final choice = await showCampusSheet<_PageAction>(
        context: context,
        builder: (sheet) => MangaSheet(
          title: '第 ${index + 1} 页',
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(CampusGap.large),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: CampusGap.small,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () => Navigator.pop(sheet, _PageAction.cover),
                  icon: const CampusIcon(CampusIcons.image),
                  label: const Text('设为封面'),
                ),
                FilledButton.tonalIcon(
                  onPressed: () => Navigator.pop(sheet, _PageAction.save),
                  icon: const CampusIcon(CampusIcons.download),
                  label: const Text('保存图片'),
                ),
              ],
            ),
          ),
        ),
      );
      if (choice == null || !mounted || _leaving || session != _reader.session) return;
      if (choice == _PageAction.cover) {
        final confirm = await showCampusConfirm(context, title: '将第 ${index + 1} 页设为封面？', message: '此操作会替换本书当前封面。', action: '设置');
        if (!confirm || !mounted || _leaving || session != _reader.session) return;
        await showCampusWaiting<void>(context, label: '设置封面', operation: () => _reader.setCover(index));
        if (mounted) showCampusToast(context, '已设为封面');
      } else {
        final saved = await showCampusWaiting<Uri?>(context, label: '保存图片', operation: () => _reader.savePage(index));
        if (mounted) showCampusToast(context, saved == null ? '未保存图片' : '图片已保存');
      }
    } catch (error, stack) {
      if (mounted) {
        showMangaError(context, error, stack);
      } else {
        _log('page_action', error, stack);
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _verify([int? page]) async {
    final request = page == null ? _reader.chapterChallenge : _reader.pageChallenge(page);
    if (request == null || _leaving || !_foreground) return;
    final done = await confirmMangaInteraction(
      context,
      widget.service.challengeBridge,
      _display,
      request,
      saveSession: widget.service.workspace.saveSourceSession,
    );
    if (!done || !mounted || _leaving || !_foreground) return;
    widget.service.setNeedsVerification(request.sourceId, false);
    if (page == null && request == _reader.chapterChallenge) {
      await request.retry(_reader.load);
    } else if (page != null && request == _reader.pageChallenge(page)) {
      request.retry(() => _reader.retryPage(page));
    }
  }

  Widget _placeholder(BuildContext context) {
    final Widget body;
    if (_reader.failed) {
      body = _reader.chapterChallenge == null || widget.service.challengeBridge == null
          ? CampusLoadError(message: '无法打开这一章', onRetry: _reader.load)
          : Center(
              child: FilledButton.tonalIcon(
                onPressed: _verify,
                icon: const CampusIcon(CampusIcons.web),
                label: const Text('进行验证'),
              ),
            );
    } else if (_windowFailed || _privacyFailed) {
      body = CampusLoadError(
        message: _privacyFailed ? '无法开启无痕保护' : '无法设置阅读窗口',
        onRetry: () => setState(() {
          if (_windowFailed) {
            _window = null;
            _updateWindow();
          }
          if (_private) _updatePrivacy(true);
        }),
      );
    } else {
      body = const CampusLoading(label: '正在打开章节');
    }
    return ColoredBox(
      color: CampusPalette.of(context).surface,
      child: Stack(
        fit: StackFit.expand,
        children: [
          body,
          Positioned(
            left: MediaQuery.viewPaddingOf(context).left + CampusGap.small,
            top: MediaQuery.viewPaddingOf(context).top + CampusGap.small,
            child: CampusGlassCircleButton(icon: const CampusIcon(CampusIcons.back), label: '返回', onPressed: _back),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    onPopInvokedWithResult: (didPop, result) {
      if (didPop) _leave();
    },
    child: CampusPrivacyGuard(
      enabled: _reader.incognito,
      child: Material(
        color: Colors.black,
        child: Focus(
          autofocus: true,
          onKeyEvent: _key,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 首次隐身不挂载漫画。阅读中打开保护时保持视口的原图锚点与缩放，确认前完全离屏。
              if (_ready || _retained)
                Offstage(
                  offstage: !_ready,
                  child: TickerMode(enabled: _ready, child: _viewport),
                ),
              if (!_ready) _placeholder(context) else if (_reader.overlayVisible) _overlay,
            ],
          ),
        ),
      ),
    ),
  );
}
