import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:go_router/go_router.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/theme/animated_branches.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/manga_browse_view.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_library_view.dart';
import 'package:superxd/toolbox/manga/manga_more_view.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_pin_lock.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/manga_updates_page.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaPage extends StatefulWidget {
  const MangaPage({
    super.key,
    required this.runtime,
    this.resumeReading = false,
    this.target,
  });
  final bool resumeReading;
  final MangaBookTarget? target;

  final ToolboxRuntime runtime;

  @override
  State<MangaPage> createState() => _MangaPageState();
}

class _MangaPageState extends State<MangaPage> {
  late Future<MangaService> _ready = _open();

  Future<MangaService> _open() async {
    final runtime = widget.runtime;
    try {
      await runtime.initialize();
      return await runtime.service<MangaService>(
        MangaService.serviceId,
      );
    } catch (error, stack) {
      campusLog('[Manga] action=open errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  Future<void> _resume(MangaService service) async {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final revision = service.restoreRevision;
    final navigation = service.navigationRevision;
    if (service.applyingPrivacy) return;
    try {
      final row = (await service.workspace.history(limit: 1)).firstOrNull;
      if (!mounted || row == null || navigation != service.navigationRevision ||
          revision != service.restoreRevision || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      await resumeMangaHistory(context, service, widget.runtime, row);
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '请从历史记录继续阅读');
    }
  }

  @override
  void didUpdateWidget(MangaPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.runtime != oldWidget.runtime) _ready = _open();
  }

  @override
  Widget build(BuildContext context) => MangaStableInsets(child: _content());

  void _back() {
    if (widget.target != null && Navigator.canPop(context)) {
      Navigator.pop(context);
    } else {
      _leave(context);
    }
  }

  Widget _content() => FutureBuilder<MangaService>(
    future: _ready,
    builder: (context, snapshot) {
      final loaded = snapshot.connectionState == ConnectionState.done;
      final service = loaded ? snapshot.data : null;
      if (service != null) {
        return MangaAccessGuard(
          key: ObjectKey(service),
          runtime: widget.runtime,
          service: service,
          onLeave: _back,
          builder: (incognito) {
            final target = widget.target;
            if (target == null) return _MangaHome(runtime: widget.runtime, service: service, incognito: incognito);
            // 守卫核对密码与窗口保护后才查书。恢复可能复用编号，必须重新匹配。
            final features = widget.runtime.features;
            return StreamBuilder<void>(
              stream: features?.changes,
              builder: (context, _) {
                if (!(features?.isOn(mangaFlag) ?? mangaFlag.fallback)) {
                  return Scaffold(
                    appBar: mangaAppBar(context, '漫画', onBack: _back, incognito: incognito),
                    body: const Center(child: Text('漫画入口暂不可用')),
                  );
                }
                return ListenableBuilder(
                  listenable: service,
                  builder: (context, _) => _MangaBookLookup(
                    key: ValueKey((target.initialQuery, target.bangumiBookId, service.restoreRevision)),
                    runtime: widget.runtime,
                    service: service,
                    target: target,
                    onBack: _back,
                  ),
                );
              },
            );
          },
          onEnter: widget.resumeReading ? () => unawaited(_resume(service)) : null,
        );
      }
      return Scaffold(
        appBar: mangaAppBar(context, '漫画', onBack: _back, incognito: false),
        body: loaded && snapshot.hasError
            ? CampusLoadError(
                message: '无法打开漫画库',
                onRetry: () => setState(() {
                  _ready = _open();
                }),
              )
            : const CampusLoading(label: '正在打开漫画库'),
      );
    },
  );
}

class _MangaBookLookup extends StatefulWidget {
  const _MangaBookLookup({
    super.key,
    required this.runtime,
    required this.service,
    required this.target,
    required this.onBack,
  });

  final ToolboxRuntime runtime;
  final MangaService service;
  final MangaBookTarget target;
  final VoidCallback onBack;

  @override
  State<_MangaBookLookup> createState() => _MangaBookLookupState();
}

class _MangaBookLookupState extends State<_MangaBookLookup> {
  late Future<int?> _match = _lookup();

  Future<int?> _lookup() => readMangaData(() => widget.service.workspace.findLibraryManga(
    widget.target.initialQuery,
    bangumiBookId: widget.target.bangumiBookId,
  ));

  @override
  Widget build(BuildContext context) => FutureBuilder<int?>(
    future: _match,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.done && !snapshot.hasError) {
        final id = snapshot.data;
        if (id != null) return MangaDetailPage(runtime: widget.runtime, service: widget.service, mangaId: id);
        return MangaGlobalSearchPage(
          runtime: widget.runtime,
          service: widget.service,
          detailBuilder: MangaDetailPage.new,
          initialQuery: widget.target.initialQuery,
          searchOnOpen: false,
        );
      }
      return Scaffold(
        appBar: mangaAppBar(context, '漫画', onBack: widget.onBack, incognito: false),
        body: snapshot.hasError
            ? CampusLoadError(
                message: '无法查询书架',
                onRetry: () => setState(() {
                  _match = _lookup();
                }),
              )
            : const CampusLoading(label: '正在查询书架'),
      );
    },
  );
}

/// 先保护窗口并验证密码，再检查仓库。新第三方签名者需本人确认。
Future<void> openMangaAddRepoLink(
  BuildContext context,
  ToolboxRuntime runtime,
  MangaService service,
  MangaAddRepoLink link, {
  required bool Function() canConsume,
}) async {
  bool allowed() => canConsume() && service.mangaUnlocked;
  Future<bool> prompt(BuildContext page) => promptAddMangaExtensionRepo(
    page, service, link.url, expectedFingerprint: link.fingerprint, canContinue: allowed,
  );
  if (allowed()) {
    await prompt(context);
    return;
  }

  Future<void> preview(BuildContext page) async {
    try {
      await waitForCampusRouteSettle(page);
      if (!page.mounted || ModalRoute.isCurrentOf(page) != true || !allowed()) return;
      await prompt(page);
    } catch (error, stack) {
      if (page.mounted && allowed()) showMangaError(page, error, stack, message: '无法打开扩展仓库');
    } finally {
      if (page.mounted && ModalRoute.isCurrentOf(page) == true) Navigator.pop(page);
    }
  }

  final route = CampusPageRoute<void>(
    builder: (page) => MangaAccessGuard(
      runtime: runtime,
      service: service,
      builder: (_) => MangaRepositoriesPage(runtime: runtime, service: service),
      onLeave: () => Navigator.pop(page),
      onEnter: () => unawaited(preview(page)),
    ),
  );
  await Navigator.push(context, route);
  await route.completed;
}

/// 先核对本机安全库，再创建书架和读取桌面续读记录。窗口租约独立于阅读器。
class MangaAccessGuard extends StatefulWidget {
  const MangaAccessGuard({
    super.key,
    required this.runtime,
    required this.service,
    required this.builder,
    required this.onLeave,
    this.onEnter,
  });

  final Widget Function(bool incognito) builder;
  final VoidCallback onLeave;
  final ToolboxRuntime runtime;
  final MangaService service;
  final VoidCallback? onEnter;

  @override
  State<MangaAccessGuard> createState() => _MangaAccessGuardState();
}

class _MangaAccessGuardState extends State<MangaAccessGuard> {
  final _owner = Object();
  final _snapshotOwner = Object();
  bool _suppressSnapshot = false;
  final _privacyLock = Lock();
  late final _display = widget.runtime.displayOrientation;
  late final AppLifecycleListener _lifecycle;
  bool _entered = false;
  // null 代表原生调用结果未知，下一次即使请求值相同也必须重新确认。
  bool? _protected = false;
  late Future<bool> _privacyCheck;
  late final VoidCallback _unregisterGuard;
  int _revision = 0;
  bool _failed = false;
  MangaModuleSettings? _settings;
  OverlayEntry? _cover;
  bool _locked = false;
  bool _checking = false;
  DateTime? _hiddenAt;
  Timer? _grace;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onInactive: _inactive, onHide: _hide, onResume: _resume);
    widget.service.reportAccess(_owner, unlocked: false);
    _unregisterGuard = widget.service.registerPrivacyGuard(_confirmed, _beforeWrite);
    widget.service.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    _unregisterGuard();
    widget.service.removeListener(_reload);
    _lifecycle.dispose();
    _grace?.cancel();
    _snapshot(false);
    _removeCover();
    widget.service.reportPrivacy(_owner, confirmed: true);
    widget.service.reportAccess(_owner, unlocked: null);
    unawaited(_privacyLock.synchronized(() async {
      if (_protected == false) return;
      try {
        await _display?.setPrivacyCaptureSuppressed(_owner, false);
      } catch (error, stack) {
        campusLog('[Manga] action=releasePrivacy errorType=${error.runtimeType}\n$stack');
      }
    }));
    super.dispose();
  }

  void _beforeWrite() {
    _revision++;
    if (_entered && _protected != true) _blockForCheck();
  }

  void _reload() {
    if (widget.service.writingPrivacy) return;
    _privacyCheck = _loadPrivacy();
  }

  // 下载回读也会触发 refresh。旧查询被取代时必须等新的核对完成。
  Future<bool> _confirmed() async {
    while (mounted) {
      final pending = _privacyCheck;
      final ok = await pending;
      if (pending == _privacyCheck) return ok;
    }
    return false;
  }

  Future<bool> _loadPrivacy() async {
    final revision = ++_revision;
    final service = widget.service;
    final workspace = service.workspace;
    // 用户切到后台时，密码写入或关闭操作可能还在等待安全库返回。
    if (_entered) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (!service.mangaPinEnabled && _locked) {
        _unlock();
      } else if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
        _hide();
      }
    }
    // 写入可能已提交，窗口尚未受保护时先遮住整个栈，包括设置页和编辑弹层。
    if (_entered && service.applyingPrivacy && _protected != true) _blockForCheck();
    try {
      final initial = _settings == null;
      final (settings, reader, pin) = await (
        workspace.moduleSettings(),
        workspace.readerPreferences(),
        initial ? workspace.hasMangaPin() : Future.value(service.mangaPinEnabled),
      ).wait;
      if (!mounted || revision != _revision) return false;
      final protect = switch (settings.secureScreenMode) {
        MangaSecureScreenMode.off => false,
        MangaSecureScreenMode.incognito => reader.incognito,
        MangaSecureScreenMode.always => true,
      };
      await _privacyLock.synchronized(() async {
        if (!mounted || revision != _revision || protect == _protected) return;
        if (_entered && protect) _blockForCheck();
        _protected = null;
        if (_display == null && (campusIsAndroid || campusIsOhos)) throw StateError('缺少窗口保护');
        await _display?.setPrivacyCaptureSuppressed(_owner, protect);
        _protected = protect;
      });
      if (!mounted || revision != _revision) return false;
      service.secureScreenMode = settings.secureScreenMode;
      service.confirmReaderMode(reader.incognito);
      if (initial) service.mangaPinEnabled = pin;
      service.reportPrivacy(_owner, confirmed: true);
      setState(() {
        _checking = false;
        _failed = false;
        _settings = settings;
      });
      if (_entered && !_locked && _cover != null) _allowAccess();
      if (!service.mangaPinEnabled && !_entered) _enter();
      return true;
    } catch (error, stack) {
      campusLog('[Manga] action=loadPrivacy errorType=${error.runtimeType}\n$stack');
      if (!mounted || revision != _revision) return false;
      service.reportPrivacy(_owner, confirmed: false);
      setState(() {
        _checking = false;
        _failed = true;
      });
      if (_entered) {
        service.reportAccess(_owner, unlocked: false);
        _showCover();
      }
      return false;
    }
  }

  void _enter() {
    if (_entered) return;
    setState(() => _entered = true);
    widget.service.reportAccess(_owner, unlocked: true);
    if (widget.onEnter != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _cover == null) widget.onEnter?.call();
      });
    }
  }

  // 安卓会在 Flutter 收到 hidden 前准备恢复尾帧。先在失焦时停采，
  // 只在真正转入后台后开始计时，避免拉开通知栏就锁定。
  void _inactive() {
    if (_entered && widget.service.mangaPinEnabled && _protected != true) _snapshot(true);
  }

  void _snapshot(bool value) {
    if (_suppressSnapshot == value) return;
    _suppressSnapshot = value;
    unawaited(_display?.setPrivacyCaptureSuppressed(_snapshotOwner, value).catchError((Object error, StackTrace stack) {
      campusLog('[Manga] action=protectSnapshot enabled=$value errorType=${error.runtimeType}\n$stack');
    }));
  }

  // 进入后台先把整个路由栈移到屏外，包括已推入的阅读器和弹层。系统冻结计时器时，
  // 回前台仍要按绝对时刻复核；已经到期的锁不能通过再次切后台延长。
  void _hide() {
    if (!_entered || !widget.service.mangaPinEnabled || _locked) return;
    _locked = true;
    _inactive();
    final delay = Duration(minutes: _settings!.lockTimeoutMinutes);
    widget.service.reportAccess(_owner, unlocked: false, hidden: true);
    _hiddenAt = DateTime.now().toUtc();
    if (delay > Duration.zero) _grace = Timer(delay, () => _grace = null);
    _showCover();
  }

  void _blockForCheck() {
    if (_checking) return;
    _checking = true;
    _showCover();
  }

  // 只有用户明确离开才退出子路由。临时错误和 PIN 共用不透明根遮罩，保留原路由状态。
  void _leaveCovered() {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    Navigator.of(context).popUntil((current) => current == route);
    widget.onLeave();
  }

  Widget _blocked() => Scaffold(
    body: SafeArea(
      child: Column(children: [
        Expanded(
          child: _checking
              ? const CampusLoading(label: '正在核对窗口保护')
              : CampusLoadError(message: '无法读取漫画安全设置', onRetry: _reload),
        ),
        TextButton.icon(onPressed: _leaveCovered, icon: const CampusIcon(CampusIcons.back), label: const Text('离开漫画')),
      ]),
    ),
  );

  void _showCover() {
    if (_cover != null) {
      _cover!.markNeedsBuild();
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    hideCampusToast();
    _cover = OverlayEntry(
      opaque: true,
      builder: (_) => BlockSemantics(
        child: FocusScope(
          autofocus: true,
          child: _locked ? _pin(_unlock, _leaveCovered) : _blocked(),
        ),
      ),
    );
    Overlay.of(context, rootOverlay: true).insert(_cover!);
    shiftCampusOverlayDepth(1);
    shiftCampusOverlayMountedDepth(1);
  }

  void _resume() {
    if (_cover == null) _snapshot(false);
    final start = _hiddenAt;
    _hiddenAt = null;
    if (start == null || _grace == null) return;
    final elapsed = DateTime.now().toUtc().difference(start);
    if (!elapsed.isNegative && elapsed < Duration(minutes: _settings!.lockTimeoutMinutes)) _unlock();
  }

  void _unlock() {
    _snapshot(false);
    _grace?.cancel();
    _grace = null;
    _hiddenAt = null;
    _locked = false;
    if (_failed || _checking) {
      _showCover();
    } else {
      _allowAccess();
    }
  }

  void _allowAccess() {
    _removeCover();
    widget.service.reportAccess(_owner, unlocked: true);
  }

  void _removeCover() {
    if (_cover == null) return;
    shiftCampusOverlayDepth(-1);
    shiftCampusOverlayMountedDepth(-1);
    _cover!.remove();
    _cover!.dispose();
    _cover = null;
  }

  Widget _pin(VoidCallback accepted, VoidCallback back) => MangaPinLockView(
    display: widget.runtime.displayOrientation,
    service: widget.service,
    onAccepted: (_) => accepted(),
    onBack: back,
  );

  @override
  Widget build(BuildContext context) {
    if (!_entered && (_settings == null || _failed)) {
      return Scaffold(
        appBar: mangaAppBar(context, '漫画', onBack: widget.onLeave, incognito: false),
        body: _failed
            ? CampusLoadError(message: '无法读取漫画安全设置', onRetry: _reload)
            : const CampusLoading(label: '正在打开漫画库'),
      );
    }
    if (!_entered) return _pin(_enter, widget.onLeave);
    return CampusPrivacyGuard(
      enabled: _protected == true,
      child: widget.builder(widget.service.confirmedIncognito),
    );
  }
}

void _leave(BuildContext context) {
  final router = GoRouter.maybeOf(context);
  if (!Navigator.canPop(context)) {
    router?.go('/toolbox');
    return;
  }
  // 从桌面续读或搜索直达时，上一页可能是首页。左上按钮仍退到百宝箱，系统返回沿用原路由栈。
  final stack = router?.routerDelegate.currentConfiguration.matches;
  if (router != null && stack != null && stack.length > 1 && stack[stack.length - 2].matchedLocation != '/toolbox') {
    unawaited(router.pushReplacement<void>('/toolbox'));
    return;
  }
  Navigator.pop(context);
}

enum _Section { library, updates, history, browse, more }

class _MangaHome extends StatefulWidget {
  const _MangaHome({required this.runtime, required this.service, required this.incognito});

  final bool incognito;

  final ToolboxRuntime runtime;
  final MangaService service;

  @override
  State<_MangaHome> createState() => _MangaHomeState();
}

class _MangaHomeState extends State<_MangaHome> implements MangaShellHost {
  _Section _section = _Section.library;
  final _visited = {_Section.library};
  final _pressed = <int>{};
  final _scroll = [for (final _ in _Section.values) ScrollController(keepScrollOffset: false)];
  final _batch = MangaLibraryBatch();
  final _libraryKey = GlobalKey<MangaLibraryViewState>();
  final _updates = GlobalKey<MangaUpdatesPageState>();
  final _history = GlobalKey<MangaHistoryViewState>();
  final _more = GlobalKey<MangaMoreViewState>();
  Object? _replacementOwner;
  Widget? _replacement;
  bool? _downloadedOnly;
  bool _changingMode = false;
  final _browseKey = GlobalKey<MangaBrowseViewState>();
  bool _searching = false;
  bool _clearing = false;
  @override
  bool get incognito => widget.incognito;
  @override
  bool? get downloadedOnly => _downloadedOnly;
  int _revision = 0;
  var _overview = const MangaModuleOverview();
  StreamSubscription<List<MangaDownloadTask>>? _downloads;
  VoidCallback? _removeDeleteEnded;

  @override
  void initState() {
    super.initState();
    _batch.addListener(_librarySelectionChanged);
    widget.service.addListener(_refresh);
    _refresh();
    _observeDownloads();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || incognito || !widget.service.mangaUnlocked ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
          ModalRoute.isCurrentOf(context) == false ||
          widget.runtime.network?.allows(NetworkService.mangaAuto) == false ||
          widget.runtime.network?.allows(NetworkService.mangaExtensions) == false) {
        return;
      }
      unawaited(widget.service.checkExtensionUpdates(automatic: true));
    });
  }

  @override
  void dispose() {
    widget.service.removeListener(_refresh);
    _removeDeleteEnded?.call();
    _removeDeleteEnded = null;
    unawaited(_downloads?.cancel().catchError(_downloadError));
    for (final controller in _scroll) {
      controller.dispose();
    }
    _batch.dispose();
    super.dispose();
  }

  void _selectionChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void _librarySelectionChanged() {
    if (_batch.active) {
      final bar = MangaBatchBar(batch: _batch, service: widget.service, host: this);
      if (!setReplacement(_batch, bar)) _batch.close();
    } else {
      clearReplacement(_batch);
    }
  }

  // 切栏时 _section 先改变，保活分支下一帧才收到 active。期间只认当前分支的实际选择者。
  Object? get _selectionOwner => switch (_section) {
    _Section.library => _batch.active ? _batch : null,
    _Section.history => _history.currentState?.selecting == true ? _history.currentState : null,
    _Section.updates => _updates.currentState?.selecting == true ? _updates.currentState : null,
    _Section.browse => _browseKey.currentState?.selectionOwner,
    _Section.more => null,
  };

  @override
  bool ownsReplacement(Object owner) =>
      mounted && identical(_selectionOwner, owner) && identical(_replacementOwner, owner);

  @override
  bool setReplacement(Object owner, Widget bar) {
    if (!mounted || !identical(_selectionOwner, owner)) return false;
    _replacementOwner = owner;
    _replacement = bar;
    _selectionChanged();
    return true;
  }

  @override
  void clearReplacement(Object owner) {
    if (!mounted || !identical(owner, _replacementOwner)) return;
    // 保留上一栏供 CampusGlassPresence 淡出，迟到的旧页回调不能撤下新栏。
    _replacementOwner = null;
    _selectionChanged();
  }

  @override
  Future<bool> setIncognito(bool value) => _changeMode(() => widget.service.setIncognito(value));

  @override
  Future<bool> setDownloadedOnly(bool value) => _changeMode(() async {
    await widget.service.setDownloadedOnly(value);
    _showDownloadedOnly(value);
  });

  void _showDownloadedOnly(bool? value) {
    if (mounted && value != _downloadedOnly) setState(() => _downloadedOnly = value);
  }

  Future<bool> _changeMode(Future<void> Function() change) async {
    if (!mounted || _changingMode || _clearing || !widget.service.mangaUnlocked ||
        ModalRoute.isCurrentOf(context) != true) {
      return false;
    }
    setState(() => _changingMode = true);
    final service = widget.service;
    final lock = service.lockRevision;
    final restore = service.restoreRevision;
    bool current() => mounted && service.mangaUnlocked && service.lockRevision == lock &&
        service.restoreRevision == restore && ModalRoute.isCurrentOf(context) == true;
    try {
      await change();
      return current();
    } catch (error, stack) {
      if (mounted && current()) {
        showMangaError(context, error, stack, message: '模式切换失败，请重试');
      } else {
        campusLog('[Manga] action=changeMode errorType=${error.runtimeType}\n$stack');
      }
      return false;
    } finally {
      if (mounted) setState(() => _changingMode = false);
    }
  }

  @override
  void openModeSetting({required bool incognito}) {
    if (_selecting || _clearing) return;
    _select(_Section.more);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _section == _Section.more) _more.currentState?.revealMode(incognito: incognito);
    });
  }

  // 已完成任务可能先于读后删除被清空，额外比对队列内存中的离线占用。
  // 只有发布章节或占用变化才刷新，暂存页进度和任务排序不重查书架。
  void _observeDownloads() {
    try {
      final service = widget.service;
      var hasBaseline = false;
      var baselineSeq = 0;
      var lastBytes = 0;
      var lastChapters = <int>{};
      var hasStreamSnapshot = false;
      var streamSeq = 0;
      var lastStreamChapters = <int>{};
      var checking = false;
      var pending = false;
      var pendingSeq = 0;
      var pendingEpoch = 0;
      var pendingChapters = <int>{};
      var deferredAfterDelete = false;
      var deferredEpoch = 0;
      var deferredSeq = 0;
      var deferredBytes = 0;
      var deferredChapters = <int>{};
      ({int epoch, Set<int> chapters})? syncTarget;
      final newlyPublished = <int>{};

      Future<void> drain() async {
        if (checking) return;
        checking = true;
        try {
          while (pending && mounted && !_clearing) {
            pending = false;
            final seq = pendingSeq;
            final epoch = pendingEpoch;
            final chapters = pendingChapters;
            final published = Set<int>.of(newlyPublished);
            newlyPublished.clear();
            try {
              final bytes = (await service.workspace.downloadQuota()).usedBytes;
              if (!mounted || _clearing) return;
              if (service.offlineRefreshEpoch != epoch) {
                // 跨代过期配额绝不写回比较基线，避免污染新代次造成重复或遗漏刷新。
                continue;
              }
              if (!hasBaseline) {
                hasBaseline = true;
                baselineSeq = seq;
                lastBytes = bytes;
                lastChapters = chapters;
                continue;
              }
              if (service.hasActiveOfflineDelete) {
                deferredAfterDelete = true;
                deferredEpoch = epoch;
                deferredSeq = seq;
                deferredBytes = bytes;
                deferredChapters = chapters;
                newlyPublished.addAll(published);
                if (!pending) {
                  pendingSeq = seq;
                  pendingChapters = chapters;
                }
                continue;
              }
              deferredAfterDelete = false;
              final target = syncTarget;
              if (target != null && target.epoch == epoch) {
                // 显式离线刷新已覆盖删除终态快照；仅在收尾后确有新发布或章节集合继续变化时再刷新。
                syncTarget = null;
                baselineSeq = seq;
                lastBytes = bytes;
                lastChapters = chapters;
                if (published.isNotEmpty || !setEquals(chapters, target.chapters)) {
                  service.refresh();
                }
                continue;
              }
              if (published.isEmpty && bytes == lastBytes && setEquals(chapters, lastChapters)) {
                baselineSeq = seq;
                continue;
              }
              baselineSeq = seq;
              lastBytes = bytes;
              lastChapters = chapters;
              service.refresh();
            } catch (error, stack) {
              _downloadError(error, stack);
            }
          }
        } finally {
          checking = false;
        }
      }

      var lastObservedEpoch = service.offlineRefreshEpoch;
      _removeDeleteEnded = service.addOfflineDeleteEndedListener(() {
        if (!mounted || _clearing) return;
        final epoch = service.offlineRefreshEpoch;
        final epochAdvanced = epoch != lastObservedEpoch;
        lastObservedEpoch = epoch;
        if (epochAdvanced) {
          final hadDeferred = deferredAfterDelete && deferredSeq == streamSeq;
          deferredAfterDelete = false;
          if (streamSeq == baselineSeq) {
            // 删除未触发队列广播（例如冲突无变化），原基线仍然准确，不能吞掉后续独立读后删除。
            syncTarget = null;
          } else if (hadDeferred) {
            baselineSeq = streamSeq;
            lastBytes = deferredBytes;
            lastChapters = deferredChapters;
            syncTarget = null;
            if (!pending) newlyPublished.clear();
          } else {
            // 仅按本次显式刷新时刻的快照同步基线，避免慢配额或重叠删除覆盖后续独立事件。
            syncTarget = (epoch: epoch, chapters: Set<int>.of(lastStreamChapters));
            if (!pending && !service.hasActiveOfflineDelete) {
              newlyPublished.clear();
              pendingSeq = streamSeq;
              pendingEpoch = epoch;
              pendingChapters = lastStreamChapters;
              pending = true;
              unawaited(drain());
            }
          }
          return;
        }
        if (service.hasActiveOfflineDelete) return;
        if (!deferredAfterDelete) {
          final target = syncTarget;
          if (target != null && target.epoch == epoch && !pending) {
            newlyPublished.clear();
            pendingSeq = streamSeq;
            pendingEpoch = epoch;
            pendingChapters = lastStreamChapters;
            pending = true;
            unawaited(drain());
          }
          return;
        }
        deferredAfterDelete = false;
        if (epoch != deferredEpoch) return;
        pendingSeq = streamSeq;
        pendingEpoch = epoch;
        pending = true;
        unawaited(drain());
      });

      _downloads = service.watchDownloads().listen((tasks) {
        final epoch = service.offlineRefreshEpoch;
        final chapters = {
          for (final task in tasks)
            if (task.status == MangaDownloadStatus.published) task.chapterId,
        };
        if (pending && pendingEpoch != epoch) newlyPublished.clear();
        if (hasStreamSnapshot) {
          for (final id in chapters) {
            if (!lastStreamChapters.contains(id)) newlyPublished.add(id);
          }
        }
        hasStreamSnapshot = true;
        streamSeq++;
        lastStreamChapters = chapters;
        pendingSeq = streamSeq;
        pendingEpoch = epoch;
        pendingChapters = chapters;
        pending = true;
        unawaited(drain());
      }, onError: _downloadError);
    } catch (error, stack) {
      // 仅接入本地工作区时仍可正常打开书架。
      _downloadError(error, stack);
    }
  }

  void _downloadError(Object error, StackTrace stack) {
    campusLog('[Manga] action=watchDownloads errorType=${error.runtimeType}\n$stack');
  }

  void _refresh() async {
    if (_clearing) return;
    final revision = ++_revision;
    final workspace = widget.service.workspace;
    try {
      final overview = await workspace.overview();
      if (!mounted || _clearing || revision != _revision) return;
      setState(() => _overview = overview);
    } catch (error, stack) {
      campusLog('[Manga] action=overview errorType=${error.runtimeType}\n$stack');
      if (mounted && !_clearing && revision == _revision &&
          (!widget.service.mangaPinEnabled || widget.service.mangaUnlocked) &&
          ModalRoute.isCurrentOf(context) != false) {
        showCampusToast(context, '漫画概览读取失败');
      }
    }
  }

  void _select(_Section section) {
    if (_section == section || _clearing || _selecting || _changingMode) return;
    // IgnorePointer 只拦截新命中。另一指切栏时取消正文里尚未成立的长按和轻触。
    for (final pointer in _pressed) {
      WidgetsBinding.instance.cancelPointer(pointer);
    }
    _pressed.clear();
    FocusScope.of(context).unfocus();
    setState(() {
      _section = section;
      _visited.add(section);
      _searching = false;
    });
  }

  void _reselect(int index) {
    if (_selecting || _clearing) return;
    final controller = switch (_Section.values[index]) {
      _Section.library => _libraryKey.currentState?.activeController,
      _Section.browse => _browseKey.currentState?.activeController,
      _ => _scroll[index],
    };
    if (controller == null || !controller.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      controller.jumpTo(0);
    } else {
      unawaited(controller.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic));
    }
  }

  void _toggleSearch() {
    if (_searching) FocusScope.of(context).unfocus();
    setState(() => _searching = !_searching);
  }

  bool get _editing => _searching || _selecting;
  bool get _selecting => _selectionOwner != null;

  // [人工决策-2026-12-19 18:53:32] 普通浏览时左上返回及 iOS 侧滑直接离开，系统返回先回书架。
  // [人工决策-2026-12-22 17:36:37] 三种返回都先退出书架、更新或扩展多选，以及当前搜索。
  void _back() {
    if (_section == _Section.history && (_history.currentState?.closeSelection() ?? false)) return;
    if (_section == _Section.updates && (_updates.currentState?.closeSelection() ?? false)) return;
    if (_section == _Section.browse && (_browseKey.currentState?.closeSelection() ?? false)) return;
    if (_batch.active) {
      _batch.close();
    } else if (_searching) {
      _toggleSearch();
    } else {
      _leave(context);
    }
  }

  void _import() => unawaited(importLocalManga(context, widget.service, serviceOf: () => widget.service));

  void _browse() => _select(_Section.browse);

  Widget _panel(_Section section) {
    if (!_visited.contains(section)) return const SizedBox.shrink();
    final active = section == _section;
    final controller = _scroll[section.index];
    final runtime = widget.runtime;
    final service = widget.service;
    return switch (section) {
      _Section.library => MangaLibraryView(
        key: _libraryKey,
        host: this,
        onDownloadedOnlyChanged: _showDownloadedOnly,
        runtime: runtime,
        service: service,
        controller: controller,
        active: active,
        onBack: _back,
        searching: active && _searching,
        onSearch: _toggleSearch,
        incognito: incognito,
        onImport: _import,
        onBrowse: _browse,
        onMore: () => _select(_Section.more),
        overview: _overview,
        batch: _batch,
      ),
      _Section.updates => MangaUpdatesPage(
        host: this,
        key: _updates,
        onSelectionChanged: _selectionChanged,
        runtime: runtime,
        service: service,
        controller: controller,
        active: active,
        onBack: _back,
        onBrowse: _browse,
        onLibrary: () => _select(_Section.library),
        incognito: incognito,
        lastCheckedAt: _overview.lastCheckedAt,
      ),
      _Section.history => MangaHistoryView(
        key: _history,
        host: this,
        runtime: runtime,
        service: service,
        controller: controller,
        active: active,
        onBack: _back,
        searching: active && _searching,
        onSearch: _toggleSearch,
        incognito: incognito,
        onLibrary: () => _select(_Section.library),
        onBrowse: _browse,
        bookCount: _overview.totalCount,
      ),
      _Section.browse => MangaBrowseView(
        host: this,
        key: _browseKey,
        onSelectionChanged: _selectionChanged,
        runtime: runtime,
        service: service,
        controller: controller,
        active: active,
        onBack: _back,
        incognito: incognito,
      ),
      _Section.more => MangaMoreView(
        key: _more,
        host: this,
        runtime: runtime,
        service: service,
        controller: controller,
        active: active,
        onBack: _back,
        onLibrary: () => _select(_Section.library),
        incognito: incognito,
        overview: _overview,
        onClearing: (value) => setState(() => _clearing = value),
      ),
    };
  }

  List<CampusNavItem> _navItems(BuildContext context) => [
    const CampusNavItem(label: '书架', icon: CampusIcons.library),
    CampusNavItem(
      label: '更新',
      icon: CampusIcons.reminder,
      badge: _overview.unreadUpdates,
      semanticHint: _overview.unreadUpdates > 0 ? '${_overview.unreadUpdates} 章未读' : null,
    ),
    const CampusNavItem(label: '历史', icon: CampusIcons.history),
    const CampusNavItem(label: '浏览', icon: CampusIcons.compass),
    CampusNavItem(
      label: '更多',
      icon: CampusIcons.manage,
      dot: incognito,
      dotColor: CampusPalette.of(context).attentionText,
      semanticHint: incognito ? '无痕模式已开启' : null,
    ),
  ];

  @override
  Widget build(BuildContext context) => CampusAdaptiveNavScope(
    builder: (context, nativeHeight) {
      final media = MediaQuery.of(context);
      final keyboard = media.viewInsets.bottom > 0;
      final showReplacement = _replacementOwner != null && ownsReplacement(_replacementOwner!);
      final reserved = CampusFloatingBar.reservedOf(context, nativeHeight: showReplacement ? null : nativeHeight);
      final body = media.copyWith(
        padding: media.padding.copyWith(bottom: reserved),
        viewPadding: media.viewPadding.copyWith(bottom: reserved),
      );
      return PopScope(
        canPop: !_clearing && !_changingMode && !_editing && (campusIos || _section == _Section.library),
        onPopInvokedWithResult: (popped, _) {
          if (popped || _clearing || _changingMode) return;
          if (_editing) {
            _back();
          } else {
            _select(_Section.library);
          }
        },
        // 持久化可能先于原生窗口确认。此时继续显示原位进度，但不能按旧的无痕标识进入阅读器。
        child: ExcludeSemantics(
          excluding: _changingMode,
          child: ExcludeFocus(
            excluding: _changingMode,
            child: IgnorePointer(
              ignoring: _clearing || _changingMode,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: MediaQuery(
                      data: keyboard ? media : body,
                      child: MangaEditingSwipe(
                        onBack: _editing && !_clearing ? _back : null,
                        child: Listener(
                          onPointerDown: (event) => _pressed.add(event.pointer),
                          onPointerUp: (event) => _pressed.remove(event.pointer),
                          onPointerCancel: (event) => _pressed.remove(event.pointer),
                          child: AnimatedBranches(
                            index: _section.index,
                            children: [for (final section in _Section.values) _panel(section)],
                          ),
                        ),
                      ),
                    ),
                  ),
                  CampusAdaptiveNavigationBar(
                    items: _navItems(context),
                    selected: _section.index,
                    onSelected: (index) => _select(_Section.values[index]),
                    onReselected: _reselect,
                    keyboard: keyboard,
                    active: !_clearing,
                    nativeHeight: nativeHeight,
                    replacement: _replacement ?? const SizedBox.shrink(),
                    showReplacement: showReplacement,
                    wrapFlutterMaterial: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
