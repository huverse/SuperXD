import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_overlay.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_settings_sheet.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_sheet.dart';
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

enum _PageAction { cover, save, share }

typedef _Window = (DisplayOrientationRequest, DisplayUiChrome);

class _MangaReaderPageState extends State<MangaReaderPage> with SingleTickerProviderStateMixin {
  late final _reader = MangaReaderController(
    service: widget.service,
    chapterId: widget.chapterId,
    filter: widget.filter,
    incognito: widget.incognito,
    restart: widget.restart,
    onError: (message) {
      if (!mounted || _leaving) return;
      // 换章复验失败时上一帧还是占位页，等原章底栏重新排版后再测提示条锚点。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_leaving) _toast(message);
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    },
  );
  late final AnimationController _hud;
  final _bookTitle = ValueNotifier('');
  int? _titleId;
  // [人工决策-2026-12-30 22:16:47] 阅读栏固定居中，目录移到底栏，拖动仅预览页码。
  // 鸿蒙隐身继续等待窗口保护，防窥覆盖画布与根导航器上的阅读弹层。
  Widget _overlay(Rect? hinge, Size canvasSize) => MangaReaderOverlay(
    hinge: hinge,
    canvasSize: canvasSize,
    service: widget.service,
    controller: _reader,
    bookTitle: _bookTitle,
    onToast: _toast,
    onBack: _back,
    onSettings: _settings,
  );
  bool _reduceMotion = false;
  final _viewportKey = GlobalKey();
  final _toastKey = GlobalKey();

  void _toast(String message) => showCampusToast(_toastKey.currentContext ?? context, message);

  late final _display = widget.runtime.displayOrientation;
  late final AppLifecycleListener _lifecycle;
  final _owner = Object();
  // 设备层会在归还最后一个方向租约时自动解除同一 owner 的保护。隐身需要独立保留到退场结束。
  final _privacyOwner = Object();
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
  PageRoute<dynamic>? _returnRoute;
  MediaQueryData? _readerMedia;
  EdgeInsets _canvasPadding = EdgeInsets.zero;
  bool _foreground = true;
  bool _resumed = true;
  bool _visible = true;
  bool _busy = false;
  bool _displayPreview = false;
  bool _awake = false;
  double? _brightness;
  late Record _last;

  // 纹理完成与锚点变更只重绘视口。方向、隐身等窗口操作不随每块瓦片重复执行。
  Record get _state => (
    _reader.session,
    _reader.loading,
    _reader.failed,
    _reader.preferences,
    _reader.orientation,
    _reader.overlayVisible,
    _reader.autoScrolling,
    _reader.tapZonePreviewVisible ? _reader.previewLayout : null,
    _showInfo ? _reader.pageIndex : null,
  );
  bool get _showInfo => !_displayPreview && _reader.preferences.showInfoBar && !_reader.overlayVisible;
  bool get _loaded => !_reader.loading && !_reader.failed && _reader.session != null;
  bool get _requiresPrivacy => _reader.requiresPrivacy;
  bool get _ready => _loaded && (_display == null || _active != null) && (!_requiresPrivacy || _protected);

  @override
  void initState() {
    super.initState();
    _hud = AnimationController(vsync: this, duration: const Duration(milliseconds: 180), value: 1)
      ..addStatusListener((status) {
        if (status == AnimationStatus.dismissed) setState(() {});
      });
    _last = _state;
    _reader.addListener(_changed);
    _lifecycle = AppLifecycleListener(onStateChange: _lifecycleChanged);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.detached) _lifecycleChanged(state);
    unawaited(_reader.load());
  }

  @override
  void didUpdateWidget(MangaReaderPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service)) _reader.detachService();
  }

  void _lifecycleChanged(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    _syncForeground();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion && _hud.isAnimating) _hud.value = _reader.overlayVisible ? 1 : 0;
    // 回到前台时密码锁可能仍遮住整条阅读路由。通过解锁后再恢复计时与常亮。
    _visible = TickerMode.valuesOf(context).enabled;
    _syncForeground();
  }

  void _syncForeground() {
    final active = _resumed && _visible;
    if (_leaving || _foreground == active) return;
    _foreground = active;
    _reader.setForeground(active);
    _updateScreen();
  }

  void _changed() {
    if (_leaving) return;
    if (_reader.expired) {
      setState(_leave);
      return;
    }
    if (_last == _state) return;
    if (_reader.overlayVisible != _hud.isForwardOrCompleted) {
      if (_reduceMotion) {
        _hud.value = _reader.overlayVisible ? 1 : 0;
      } else if (_reader.overlayVisible) {
        unawaited(_hud.animateTo(1, curve: Curves.easeOutCubic));
      } else {
        unawaited(_hud.animateBack(0, curve: Curves.easeOutCubic));
      }
    }
    setState(() => _last = _state);
    // 跨帧核对目标章节时让原画布离屏保留，核对失败后继续沿用缩放和位移。
    _retained = _reader.session != null && _viewportKey.currentContext != null;
    if (_loaded) {
      final id = _reader.session!.chapter.mangaId;
      if (id != _titleId) {
        _titleId = id;
        _bookTitle.value = '';
        unawaited(_attempt('book_title', () async {
          final title = await _reader.bookTitle(id);
          if (mounted && !_leaving && id == _titleId) _bookTitle.value = title;
        }));
      }
      _updateWindow();
      if (_private != _requiresPrivacy) _updatePrivacy(_requiresPrivacy);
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
    final immersive = _reader.preferences.fullscreen && !_reader.overlayVisible;
    final chrome = immersive ? DisplayUiChrome.immersiveSticky : DisplayUiChrome.edgeToEdge;
    final next = (orientation, chrome);
    if (_window == next) return;
    _window = next;
    _windowFailed = false;
    unawaited(_rotate(display, next, ++_windowGeneration));
  }

  // 新租约生效后才归还旧租约，避免中间恢复竖屏。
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
        _toast('屏幕方向切换失败');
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
      if (display == null && (campusIsAndroid || campusIsOhos)) throw StateError('缺少窗口保护');
      await display?.setPrivacyCaptureSuppressed(_privacyOwner, true);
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
    if (display != null) await _attempt('restore_capture', () => display.setPrivacyCaptureSuppressed(_privacyOwner, false));
  }

  void _updateScreen() {
    final prefs = _reader.preferences;
    final active = !_leaving && _foreground && _reader.session != null && !_reader.failed;
    final awake = active && (prefs.keepScreenOn || _reader.autoScrolling);
    if (_awake != awake) {
      _awake = awake;
      unawaited(_attempt('wakelock', () => WakelockPlus.toggle(enable: awake)));
    }
    // 零值恢复系统亮度，负值只在漫画画布上叠加黑幕，保留工具栏与重试按钮的亮度。
    final brightness = active && prefs.customBrightness && prefs.brightness > 0 ? prefs.brightness.clamp(0.0, 1.0) : null;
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

  void _leave({bool popped = false}) {
    if (_leaving) return;
    _leaving = true;
    if (popped) {
      // didPop 成功后栈顶已是调用页。谓词始终返回 true，只记录路由，不再弹出任何页面。
      Navigator.of(context).popUntil((route) {
        if (route is PageRoute<dynamic>) _returnRoute = route;
        return true;
      });
    }
    for (final lease in _leases.toList()) {
      unawaited(_release(lease));
    }
    // 返回键与返回手势都在退场开始时停表并提交一次进度，纹理留到退场结束。
    _reader.setForeground(false, keepTextures: true);
    _updateScreen();
  }

  @override
  void dispose() {
    _reader.removeListener(_changed);
    _lifecycle.dispose();
    _leave();
    _hud.dispose();
    _bookTitle.dispose();
    // 隐身状态贯穿整个退场动画。等页面从树中移除后再退出安全窗口。
    if (_privacyGeneration > 0) unawaited(_unprotect());
    final onClosed = widget.onClosed;
    final service = widget.service;
    unawaited(
      _attempt('close', () async {
        await _reader.close();
        final message = _reader.exitProgressError;
        final route = _returnRoute;
        if (message != null && route != null && route.isCurrent) {
          final caller = route.subtreeContext;
          final lifecycle = WidgetsBinding.instance.lifecycleState;
          if (caller != null && caller.mounted && (lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
              (!service.mangaPinEnabled || service.mangaUnlocked)) {
            showCampusToast(caller, message);
          }
        }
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
    final restore = _reader.overlayVisible;
    await showMangaReaderSettings(context, _reader, canvasSize: () => _canvasSize, onDisplayPreview: (visible) {
      if (!mounted || _leaving || visible == _displayPreview) return;
      setState(() => _displayPreview = visible);
      if (visible) {
        _reader.hideOverlay();
      } else if (restore && !_reader.overlayVisible) {
        _reader.toggleOverlay();
      }
    });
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
      _reader.hideOverlay();
      _reader.step(forward);
    }
    return KeyEventResult.handled;
  }

  Future<void> _pageActions(int index) async {
    if (_busy || !_ready || _leaving) return;
    _reader.pauseAutoScroll();
    _busy = true;
    final session = _reader.session!;
    final hide = CampusPrivacyGuard.hideRevision;
    bool valid() => mounted && !_leaving && !_reader.expired && session == _reader.session &&
        (!_requiresPrivacy || hide == CampusPrivacyGuard.hideRevision && !CampusPrivacyGuard.isPeeping);
    try {
      final choice = await showCampusSheet<_PageAction>(
        context: context,
        builder: (sheet) => MangaReaderSheet(
          controller: _reader,
          child: MangaSheet(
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
                  FilledButton.tonalIcon(
                    onPressed: () => Navigator.pop(sheet, _PageAction.share),
                    icon: const CampusIcon(CampusIcons.share),
                    label: const Text('分享图片'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final canvas = _viewportKey.currentContext;
      if (choice == null || canvas == null || !canvas.mounted || !valid()) return;
      if (choice == _PageAction.cover) {
        final confirm = await showCampusConfirm(canvas,
            title: '将第 ${index + 1} 页设为封面？', message: '此操作会替换本书当前封面。', action: '设置');
        if (!confirm || !canvas.mounted || !valid()) return;
        await showCampusWaiting<void>(canvas, label: '设置封面', operation: () => _reader.setCover(index));
        if (valid()) _toast('已设为封面');
      } else if (choice == _PageAction.share) {
        final shared = await showCampusWaiting<bool>(
          canvas,
          label: '准备分享',
          operation: () => widget.service.shareReaderPage(session.chapter.id, index),
        );
        if (valid() && !shared) _toast('未分享图片');
      } else {
        final saved = await showCampusWaiting<Uri?>(canvas, label: '保存图片', operation: () => _reader.savePage(index));
        if (valid()) _toast(saved == null ? '未保存图片' : '图片已保存');
      }
    } catch (error, stack) {
      if (mounted && valid()) {
        showMangaError(_toastKey.currentContext ?? context, error, stack);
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
    final chapter = widget.chapterId;
    final access = MangaInteraction(
      () => widget.service, request.sourceId,
      matches: () => !_leaving && _foreground && chapter == widget.chapterId &&
          request == (page == null ? _reader.chapterChallenge : _reader.pageChallenge(page)),
    );
    final done = await confirmMangaInteraction(context, access, _display, request);
    if (!done || !mounted || !access.current(context)) return;
    widget.service.setNeedsVerification(request.sourceId, false);
    if (page == null) {
      await request.retry(_reader.load);
    } else {
      request.retry(() => _reader.retryPage(page));
    }
  }

  Color _canvasColor(BuildContext context) => switch (_reader.preferences.background) {
    MangaReaderBackground.black => Colors.black,
    MangaReaderBackground.white => Colors.white,
    MangaReaderBackground.gray => const Color(0xff777777),
    MangaReaderBackground.auto => CampusPalette.of(context).surface,
  };

  Widget _placeholder(BuildContext context) {
    final background = _canvasColor(context);
    final dark = background.computeLuminance() <= .5;
    final palette = CampusPalette.of(context);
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
    final content = ColoredBox(
      color: background,
      child: Stack(
        fit: StackFit.expand,
        children: [
          body,
          Positioned(
            left: MediaQuery.viewPaddingOf(context).left + CampusGap.small,
            top: MediaQuery.viewPaddingOf(context).top + CampusGap.small,
            child: dark
                ? IconButton(
                    tooltip: '返回',
                    style: ButtonStyle(backgroundColor: WidgetStatePropertyAll(Colors.white.withValues(alpha: .14))),
                    icon: const CampusIcon(CampusIcons.back, color: Colors.white),
                    onPressed: _back,
                  )
                : CampusGlassCircleButton(icon: const CampusIcon(CampusIcons.back), label: '返回', onPressed: _back),
          ),
        ],
      ),
    );
    if (!dark || palette.isDark) return content;
    return Theme(
      data: campusTheme(
        palette: CampusPalette.byId(palette.id, brightness: Brightness.dark),
        fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
      ),
      child: content,
    );
  }

  // 工具栏始终自行避让系统区域。短边留白只改变阅读画布，折痕和手势都用画布坐标。
  EdgeInsets get _insets {
    if (_reader.preferences.cutoutShortEdges) return EdgeInsets.zero;
    return _readerMedia!.orientation == Orientation.landscape
        ? EdgeInsets.only(left: _canvasPadding.left, right: _canvasPadding.right)
        : EdgeInsets.only(top: _canvasPadding.top, bottom: _canvasPadding.bottom);
  }

  Size get _canvasSize => _insets.deflateSize(_readerMedia!.size);

  Widget _viewport(Rect? hinge) {
    final insets = _insets;
    final pane = mangaReaderPane(_canvasSize, hinge);
    return Padding(
      padding: insets,
      child: MangaReaderDialogScope(
        controller: _reader,
        child: MangaReaderViewport(
          key: _viewportKey,
          controller: _reader,
          onToggleOverlay: _reader.toggleOverlay,
          onPageActions: _pageActions,
          onVerify: widget.service.challengeBridge == null ? null : _verify,
          hinge: hinge,
          infoBar: _ready && _showInfo
              ? FadeTransition(
                  opacity: ReverseAnimation(_hud),
                  child: Padding(
                    padding: EdgeInsets.only(left: pane.left, right: _canvasSize.width - pane.right),
                    child: MediaQuery.removeViewPadding(
                      context: context,
                      removeLeft: insets.left > 0 || pane.left > 0,
                      removeRight: insets.right > 0 || pane.right < _canvasSize.width,
                      removeBottom: insets.bottom > 0,
                      child: _InfoBar(page: _reader.pageIndex + 1, total: _reader.pageCount),
                    ),
                  ),
                )
              : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_reader.expired) {
      // 只在路由可见（未被密码锁遮挡）且居顶时退出自己的路由。根导航器上的弹层先自行收尾，退回本页时再核对。
      if (_visible && ModalRoute.isCurrentOf(context) == true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _visible && ModalRoute.isCurrentOf(context) == true) unawaited(Navigator.maybePop(context));
        });
      }
      return const Material(child: Center(child: Text('阅读会话已失效，请重新打开')));
    }
    final media = MediaQuery.of(context);
    // 归还租约后系统栏已恢复，仍在退场的画布和工具栏沿用最后一帧的安全区。
    if (!_leaving || _readerMedia?.size != media.size) {
      // 工具栏用实时安全区。画布保留同一窗口内的短边留白，避免系统栏隐显时重排。
      if (_readerMedia?.size != media.size) _canvasPadding = EdgeInsets.zero;
      _canvasPadding = media.viewPadding.clamp(_canvasPadding, EdgeInsetsGeometry.infinity).resolve(null);
      _readerMedia = media;
    }
    final prefs = _reader.preferences;
    // 系统栏透明，图标明暗跟随阅读背景，避免浅色主题下黑色画布看不清时钟。
    final dark = _canvasColor(context).computeLuminance() <= .5 ||
        (_ready && prefs.cutoutShortEdges && prefs.customBrightness && prefs.brightness <= -.5);
    final palette = CampusPalette.byId(CampusPalette.of(context).id, brightness: dark ? Brightness.dark : Brightness.light);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: campusSystemOverlay(palette),
      child: MediaQuery(data: _readerMedia!, child: Builder(builder: _surface)),
    );
  }

  Widget _surface(BuildContext context) {
    final media = MediaQuery.of(context);
    final hinge = mangaReaderHinge(media);
    final pane = mangaReaderPane(media.size, hinge);
    // 阅读提示气泡按规格固定居中左屏。内容画布与过渡卡仍等宽放右屏。
    final toastPane = hinge == null ? pane : Rect.fromLTRB(0, 0, hinge.left, media.size.height);
    final insets = _insets;
    final canvasHinge = hinge != null && hinge.left > insets.left && hinge.right < media.size.width - insets.right
        ? hinge.translate(-insets.left, -insets.top)
        : null;
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) _leave(popped: true);
      },
      child: CampusPrivacyGuard(
        enabled: _requiresPrivacy,
        child: Material(
          color: _canvasColor(context),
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
                    child: TickerMode(enabled: _ready, child: _viewport(canvasHinge)),
                  ),
                if (!_ready)
                  Padding(
                    padding: EdgeInsets.only(left: pane.left, right: media.size.width - pane.right),
                    child: _placeholder(context),
                  )
                else ...[
                  if (!_hud.isDismissed)
                    IgnorePointer(
                      ignoring: !_reader.overlayVisible,
                      child: ExcludeSemantics(
                        excluding: !_reader.overlayVisible,
                        child: CampusOverlayReveal(animation: _hud, child: _overlay(hinge, _canvasSize)),
                      ),
                    ),
                  if (_reader.tapZonePreviewVisible)
                    Padding(
                      padding: insets,
                      child: _TapZones(
                        hinge: canvasHinge,
                        layout: _reader.previewLayout,
                        rtl: _reader.mode == MangaReadingMode.rtl,
                        mirror: _reader.preferences.invertTap,
                      ),
                    ),
                ],
                // 仅限制提示条查找的根 Overlay。画布、快捷菜单和导航仍沿用原路由。
                if (hinge != null)
                  Positioned.fromRect(
                    rect: toastPane,
                    child: LookupBoundary(
                      child: Overlay.wrap(child: SizedBox.shrink(key: _toastKey)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoBar extends StatefulWidget {
  const _InfoBar({required this.page, required this.total});

  final int page;
  final int total;

  @override
  State<_InfoBar> createState() => _InfoBarState();
}

class _InfoBarState extends State<_InfoBar> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _scheduleMinute();
  }

  void _scheduleMinute() {
    final now = DateTime.now().toUtc();
    final elapsed = Duration(seconds: now.second, milliseconds: now.millisecond);
    _timer = Timer(const Duration(minutes: 1) - elapsed, () {
      setState(() {});
      _scheduleMinute();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Widget _counter(BuildContext context, BoxConstraints box) {
    const style = TextStyle(
      color: Colors.white,
      fontSize: CampusFontSize.secondary,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    final page = '第 ${widget.page} / ${widget.total} 页';
    final time = formatCampusClock(DateTime.now());
    final label = '$page · $time';
    bool fits(String value) => campusTextWidth(context, value, style: style) <= box.maxWidth;
    if (fits(label)) return Text(label, maxLines: 1, style: style);
    final pages = fits(page) ? page : '${widget.page}/${widget.total}';
    return Text('$pages\n$time', semanticsLabel: label, textAlign: TextAlign.center, style: style);
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    key: const ValueKey('manga-reader-info-bar'),
    child: Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: MediaQuery.viewPaddingOf(context).copyWith(top: 0) + const EdgeInsets.all(CampusGap.small),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(CampusGap.large),
              side: BorderSide(color: Colors.white.withValues(alpha: .10), width: 0),
            ),
            color: Colors.black.withValues(alpha: .68),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: CampusGap.tight, horizontal: CampusGap.medium),
            child: LayoutBuilder(builder: _counter),
          ),
        ),
      ),
    ),
  );
}

class _TapZones extends StatelessWidget {
  const _TapZones({required this.layout, required this.rtl, required this.mirror, required this.hinge});

  final Rect? hinge;

  final MangaTapLayout layout;
  final bool rtl;
  final bool mirror;

  // 与实际触摸共用命中测试，按行合并相同热区。中间行已有的动作只标一次。
  List<Widget> _zones(Size size) {
    final zones = <Widget>[];
    final seen = <MangaTapAction>{};
    for (final row in [1, 0, 2]) {
      final top = mangaTapGrid[row];
      final bottom = mangaTapGrid[row + 1];
      MangaTapAction actionAt(int column) => hitTestTapZone(
        layout,
        (mangaTapGrid[column] + mangaTapGrid[column + 1]) / 2,
        (top + bottom) / 2,
        rtl: rtl,
      );
      final current = <MangaTapAction>{};
      for (var start = 0; start < 3;) {
        final action = actionAt(start);
        var end = start + 1;
        while (end < 3 && actionAt(end) == action) {
          end++;
        }
        final (label, color) = switch (action) {
          MangaTapAction.previous => ('上一页', const Color(0xA12D5A9B)),
          MangaTapAction.next => ('下一页', const Color(0xA109725D)),
          MangaTapAction.menu => ('菜单', const Color(0xA173477E)),
        };
        final left = (mirror ? 1 - mangaTapGrid[end] : mangaTapGrid[start]) * size.width;
        final width = (mangaTapGrid[end] - mangaTapGrid[start]) * size.width;
        final fold = hinge?.translate(-left, 0);
        // 热区仍按整个画布命中，只有标签让开折痕。
        final crosses = fold != null && fold.right > 0 && fold.left < width;
        final pane = mangaReaderPane(Size(width, size.height), crosses ? fold : null);
        zones.add(
          Positioned(
            left: left,
            top: top * size.height,
            width: width,
            height: (bottom - top) * size.height,
            child: ColoredBox(
              color: color,
              child: seen.contains(action)
                  ? null
                  : Padding(
                      padding: EdgeInsets.only(left: pane.left, right: width - pane.right),
                      child: Center(
                        child: DecoratedBox(
                          decoration: const ShapeDecoration(shape: StadiumBorder(), color: Colors.black87),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: CampusGap.tight, horizontal: CampusGap.small),
                            child: Text(label, style: const TextStyle(color: Colors.white, fontSize: CampusFontSize.body)),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        );
        current.add(action);
        start = end;
      }
      seen.addAll(current);
    }
    return zones;
  }

  @override
  Widget build(BuildContext context) {
    final preview = LayoutBuilder(
      builder: (context, constraints) => Stack(fit: StackFit.expand, children: _zones(constraints.biggest)),
    );
    return IgnorePointer(
      key: const ValueKey('manga-reader-tap-zones'),
      child: MediaQuery.disableAnimationsOf(context)
          ? preview
          : TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 120),
              builder: (_, opacity, child) => Opacity(opacity: opacity, child: child),
              child: preview,
            ),
    );
  }
}
