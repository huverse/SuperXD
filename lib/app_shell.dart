import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/app_anime_player.dart';
import 'package:superxd/app_anime_widgets.dart';
import 'package:superxd/app_diagnostics.dart';
import 'package:superxd/app_lifecycle.dart';
import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shortcuts.dart';
import 'package:superxd/application/app_moments.dart';
import 'package:superxd/application/campus_timetable.dart';
import 'package:superxd/device/anime_media_resolver.dart';
import 'package:superxd/device/anime_signed_verifier.dart';
import 'package:superxd/device/display_orientation_device.dart';
import 'package:superxd/device/manga_challenge_bridge.dart';
import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/device/manga_file_picker.dart';
import 'package:superxd/device/manga_oauth_callback.dart';
import 'package:superxd/device/manga_signed_verifier.dart';
import 'package:superxd/device/manga_widget_publisher.dart';
import 'package:superxd/device/ohos_drop.dart';
import 'package:superxd/device/picture_export.dart';
import 'package:superxd/device/relay_cinema_feed.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/festival.dart';
import 'package:superxd/domain/nearby_radio.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/cinema_mode_store.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/local/plugin_hub_preference.dart';
import 'package:superxd/page/app_update_dialog.dart';
import 'package:superxd/page/developer_notes_page.dart';
import 'package:superxd/page/edu_plugins_page.dart';
import 'package:superxd/page/developer_page.dart';
import 'package:superxd/page/nearby_page.dart';
import 'package:superxd/page/festival/festival_catalog.dart';
import 'package:superxd/page/festival/festival_reward.dart';
import 'package:superxd/page/festival/reward_attachment.dart';
import 'package:superxd/page/festival/festival_stage.dart';
import 'package:superxd/page/image_copy_pick.dart';
import 'package:superxd/page/legal_page.dart';
import 'package:superxd/page/live_clock.dart';
import 'package:superxd/page/qr_scan_page.dart';
import 'package:superxd/page/share_target_sheet.dart';
import 'package:superxd/page/sync_merge_page.dart';
import 'package:superxd/page/text_size_range.dart';
import 'package:superxd/playground/playground_store.dart';
import 'package:superxd/router.dart';
import 'package:superxd/social/invite_code.dart';
import 'package:superxd/social/nearby_service.dart';
import 'package:superxd/social/social_service.dart';
import 'package:superxd/relay/relay_client.dart';
import 'package:superxd/theme/campus_background.dart';
import 'package:superxd/theme/campus_glass_probe.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/status_bar_scroll.dart';
import 'package:superxd/theme/wallpaper_tone.dart';
import 'package:superxd/toolbox/cinema/anime/anime_link_inbox.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_port.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

// 应用外壳（组合根，从 main.dart 拆出来）：SuperXdApp 按账号代次重建账号应用，账号应用挂路由、打扰时机、协议与更新弹窗、快捷入口与通知的推入。
// 奖品二维码存进相册（Download/SuperXD），用支付宝扫一扫从相册识别；临时文件放缓存、用完即删。
Future<bool> saveRewardPicture(Uint8List png) => _savePicture(png, 'reward');

Future<bool> _savePicture(Uint8List png, String kind) async {
  final name = 'SuperXD-$kind-${DateTime.now().microsecondsSinceEpoch}.png';
  final file = File(path.join((await getTemporaryDirectory()).path, name));
  try {
    await file.writeAsBytes(png, flush: true);
    return await publishPicture(file, name);
  } catch (error, stack) {
    campusLog('[Picture] action=save kind=$kind errorType=${error.runtimeType}\n$stack');
    return false;
  } finally {
    if (await file.exists()) await file.delete();
  }
}

// 点了系统通知要去的页面（同步结果通知进同步记录），由账号应用等会话恢复好再推入；只有组合根写它。
final notificationRoute = ValueNotifier<String?>(null);

class SuperXdApp extends StatefulWidget {
  const SuperXdApp({super.key, required this.session, this.services = const AppServices(), this.backgroundPhase, this.launch, this.splashGone, this.splashReveal});
  final AppSession session;
  // 组合根造好的设备级服务（见 app_services.dart）。
  final AppServices services;
  // 测试/截图固定装饰相位，不关闭业务转场或图标动画。
  final double? backgroundPhase;
  // 这次冷启动点的快捷入口 id（见 app_shortcuts.dart）。
  final String? launch;
  // 开屏是否走完（打扰时机等它，见 application/app_moments.dart）；为空当作没有开屏。
  final ValueListenable<bool>? splashGone;
  // 开屏溶解进度（0–1，供原生底栏随开屏同步淡入）；为空则沿用 splashGone。
  final ValueListenable<double>? splashReveal;

  @visibleForTesting
  static int debugPostSplashSteps = 0;

  @visibleForTesting
  static int debugResumeRewarmSlices = 0;

  @visibleForTesting
  static int debugSurfacePrimeCount = 0;

  @visibleForTesting
  static void resetDebugWarmCounters() {
    debugPostSplashSteps = 0;
    debugResumeRewarmSlices = 0;
    debugSurfacePrimeCount = 0;
  }

  @override
  State<SuperXdApp> createState() => _SuperXdAppState();
}

class _SuperXdAppState extends State<SuperXdApp> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final _playground = widget.services.playground ?? PlaygroundStore.inSupportDirectory();
  final _mangaWidget = campusIsOhos ? const MangaWidgetPublisher() : null;
  final _mirror = PluginHubPreference(getApplicationSupportDirectory);
  EndpointRouteHub? _routeHub;
  late final ToolboxRuntime _toolbox = widget.services.toolbox ?? ToolboxRuntime(
    network: widget.services.network,
    mangaWidget: _mangaWidget,
    mangaOAuthCallback: const DeviceMangaOAuthCallback(),
    mangaFilePicker: const DeviceMangaFilePicker(),
    mangaChallengeBridge: DeviceMangaChallengeBridge(network: widget.services.network ?? const OnlineNetworkPolicy()),
    shareCard: switch ((widget.services.social, widget.services.nearby)) {
      (final social?, _) => (context, card) => showShareSheet(context, social: social, card: card),
      (null, final nearby?) => (context, card) => Navigator.of(context, rootNavigator: true).push<void>(
        CampusPageRoute<void>(name: 'NearbyPage', builder: (_) => NearbyPage(nearby: nearby, card: card)),
      ),
      (null, null) => null,
    },
    shareVideo: switch (widget.services.social) {
      final social? => (context, video) => showShareSheet(context, social: social, card: video),
      null => null,
    },
    // 课堂签到二维码、代签二维码与好友二维码共用扫码页，认不认由调用方给的 accept 决定。
    scanQrCode: (context, hint, accept, {then}) => Navigator.of(context).push<String>(
      CampusPageRoute(name: 'QrScanPage', builder: (_) => QrScanPage(hint: hint, accept: accept, then: then)),
    ),
    // 多人连签的二维码签到：取景页一直开着，签完所有人自动关。
    watchQrCode: (context, {required hint, required accept, required onCode, required until, required status}) =>
        Navigator.of(context).push<void>(
          CampusPageRoute(
            name: 'QrScanPage',
            builder: (_) => QrScanPage(hint: hint, accept: accept, onCode: onCode, until: until, status: status),
          ),
        ),
    // 人脸与签到照片的取图：与壁纸共用 page 层的取图，缓存副本用完即删。
    pickImage: pickImageCopy,
    // 多人拍照签到从相册一次选多张。
    pickImages: pickImagesCopy,
    // 工具与各自的服务都登记在注册表里；代签凭据包与私信共用同一个自建中转，地址同样只从构建参数来。
    catalog: toolboxCatalog,
    cinemaModePrefStore: FileCinemaModePrefStore.lazy(getApplicationSupportDirectory),
    bindAnimeUi: (workspace) => bindAnimeGatewayUi(
      workspace,
      animeWidgets: _animeWidgets,
      maintenance: switch (widget.services.animeMaintenance) {
        final binding? => AnimeMaintenancePort(load: binding.load, save: binding.save),
        null => null,
      },
      onCleared: widget.services.animeMaintenance?.cleared,
    ),
    openAnimePlayer: (context, service, request) => openAnimePlayer(
      context, service, request,
      displayOrientation: _toolbox.displayOrientation,
      savePng: (png) => _savePicture(png, 'anime'),
    ),
    openAnimeGatewayWorkspace: () async {
      final NetworkPolicy network = widget.services.network ?? const OnlineNetworkPolicy();
      return openAnimeGatewayWorkspace(
        await getApplicationSupportDirectory(),
        network: network,
        routeHub: _routeHub,
        appBuild: int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0,
        envelopeVerifier: const DeviceAnimeSignedVerifier().verify,
        mediaResolver: DeviceAnimeMediaResolver(
          canResolve: () => mounted &&
              WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
              (widget.services.features?.isOn(animeFlag) ?? animeFlag.fallback) &&
              network.allows(NetworkService.animeWebResolve),
        ),
      );
    },
    openMangaWorkspace: (base, {cacheDirectory}) async => openMangaGatewayWorkspace(
      base,
      routeHub: _routeHub,
      externalStorage: DeviceMangaExternalStorage(baseDirectory: base),
      cacheDirectory: cacheDirectory,
      network: widget.services.network,
      onWidgetChanged: _mangaWidget?.publish,
      appBuild: int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0,
      envelopeVerifier: const DeviceMangaSignedVerifier(),
      isForeground: () => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
      onMaintenanceChanged: (preferences) async {
        await widget.services.mangaMaintenance?.changed(preferences);
        if (mounted) _toolbox.peekService<MangaService>(MangaService.serviceId)?.refresh();
      },
      launchExternal: (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
    ),
    displayOrientation: DeviceDisplayOrientation(setOhosCinemaLandscape: setOhosCinemaLandscape),
    relayUrl: relayBaseUrl.isEmpty ? null : Uri.tryParse(relayBaseUrl),
    // 学习通签到按课表推断正在上的课：默认用当前教务账号本机的课表（只读本地、不联网），百宝箱不依赖教务相关的层。
    campusTimetable: () => campusTimetableToday(widget.session.gateway, signedIn: widget.session.loggedIn),
    // 工具页的「添加到桌面」：入口登记在注册表里，图标与名字由快捷入口接线统一给。
    // iOS 没有「添加到桌面」的接口，原生鸿蒙暂未接入桌面固定快捷方式，均不给入口。
    pinShortcut: widget.services.shortcuts == null || campusIsIos || campusIsOhos ? null : (toolId, shortcutId) => _shortcuts!.pin(toolId, shortcutId),
    // 电影院的片源规则包：同一个自建中转下发、在 device 层验签（人工决策见 toolbox/cinema/cinema_service.dart 文件头）；没配中转时只用本机缓存。
    cinemaRules: switch (relayBase()) {
      final base? => RelayCinemaFeed(base).fetch,
      null => null,
    },
    versionCode: () async => int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0,
    passes: widget.services.passes,
    // 工具里受灰度开关控制的部分（如电影院动漫模式）问的功能开关，同百宝箱首页与路由用的那份。
    features: widget.services.features,
  );
  late final AppShortcuts? _shortcuts = switch (widget.services.shortcuts) {
    final port? => AppShortcuts(
      port: port,
      tools: _toolbox.modules,
      features: _toolbox.features,
      pixelRatio: WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio,
      cacheDirectory: widget.services.shortcutsCache,
      renderIcons: !campusIsIos && !campusIsOhos,
    ),
    null => null,
  };

  BuildContext? Function()? _navigatorContext;
  MangaOAuthInbox? _mangaOAuth;
  AnimeLinkInbox? _animeLinks;
  late final _animeWidgets = AnimeWidgetLifecycle(
    features: _toolbox.features,
    accounts: widget.services.appAccounts,
    onChange: _resumeOAuth,
  );

  void _resumeOAuth() {
    _mangaOAuth?.resume();
    _animeLinks?.resume();
  }

  void _listenOAuth() {
    final port = _toolbox.mangaOAuthCallback;
    final legal = widget.services.legal;
    final features = _toolbox.features;
    if (port == null || legal == null || features == null) return;
    bool canOpen() => mounted && _navigatorContext?.call()?.mounted == true &&
        legal.agreedRevision != null &&
        (widget.splashGone?.value ?? true) && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    bool canConsume() => canOpen() && features.isOn(mangaFlag);
    final inbox = _mangaOAuth = MangaOAuthInbox(
      canConsume: canConsume,
      openService: () async {
        await _toolbox.initialize();
        if (!mounted) throw StateError('应用外壳已关闭');
        return _toolbox.service<MangaService>(MangaService.serviceId);
      },
      onAddRepo: (link) async {
        final service = await _toolbox.service<MangaService>(MangaService.serviceId);
        if (!canConsume()) return;
        final context = _navigatorContext?.call();
        if (context == null || !context.mounted) return;
        await openMangaAddRepoLink(context, _toolbox, service, link, canConsume: canConsume);
      },
      onResult: (message) {
        final context = _navigatorContext?.call();
        if (context != null && context.mounted) showCampusToast(context, message);
      },
    );
    final links = _animeLinks = AnimeLinkInbox(
      port: port,
      runtime: _toolbox,
      navigatorContext: () => _navigatorContext?.call(),
      canOpen: canOpen,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _resumeOAuth());
    widget.splashGone?.addListener(_resumeOAuth);
    unawaited(legal.agreed.then((_) => _resumeOAuth()));
    unawaited(inbox.listen(links));
  }
  Timer? _warmTimer;
  Timer? _shortcutTimer;
  Timer? _resumeWarmTimer;
  Timer? _resumeGlassHoldTimer;
  VoidCallback? _resumeGlassHold;
  VoidCallback? _splashListener;
  VoidCallback? _warmIdleListener;
  VoidCallback? _shortcutIdleListener;
  VoidCallback? _resumeIdleListener;
  DateTime? _pausedAt;
  bool _hadMemoryPressure = false;
  bool _warmStarted = false;
  static const _resumeRewarmAfter = Duration(seconds: 3);
  // 后台/熄屏返回后 SurfaceView 重建且 LTPO/GPU 常退回 60Hz 省电档：以 1×1 透明独立重绘层推送约 320ms 轻帧（单帧 <1ms、不失效玻璃），
  // 在用户伸手点按前先唤醒 Impeller 交换链、GPU 频点与 90Hz/120Hz 高刷显示，结束后自动卸载节点零常驻开销。
  late final _surfacePrimer = AnimationController(vsync: this, duration: const Duration(milliseconds: 320));
  final _primingSurface = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    if (widget.services.toolbox == null) {
      final hub = _routeHub = EndpointRouteHub(readMirror: _mirror.read, writeMirror: _mirror.write);
      widget.services.network?.addListener(hub.onNetworkChanged);
    }
    WidgetsBinding.instance.addObserver(this);
    nativeSurfaceWake.addListener(_onSurfaceWake);
    _listenOAuth();
    _animeWidgets.start();
    widget.services.mangaMaintenance?.register(() async {
      if (!mounted) throw StateError('应用外壳已关闭');
      await _toolbox.initialize();
      if (!mounted) throw StateError('应用外壳已关闭');
      return (await _toolbox.service<MangaService>(MangaService.serviceId)).workspace;
    });
    _surfacePrimer.addStatusListener((status) {
      if (!status.isAnimating && _primingSurface.value) _primingSurface.value = false;
    });
    final shortcuts = _shortcuts;
    if (shortcuts != null) {
      // 从快捷入口进来的这次前台不打扰（见 application/app_moments.dart）；流监听立即挂好，图标渲染与发布排在开屏结束后。
      shortcuts.pending.addListener(_onShortcutLaunch);
      final launch = widget.launch;
      if (launch != null) shortcuts.open(launch);
      shortcuts.listenLaunches();
    }
    final splashGone = widget.splashGone;
    if (splashGone == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(precacheCampusMorphIcons(context));
        unawaited(warmCampusGlassPipelines());
        _publishShortcuts();
      });
    } else if (splashGone.value) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _schedulePostSplashWarm());
    } else {
      // 开屏画作书写与溶解全程（0 ~ ~2.5s）严禁发起 GPU 着色器预编译、字形图集光栅化、形态图标解析或本机库预热，
      // 确保开屏手写动画（尤其首笔 S 回勾段）零主线程与光栅竞争；待开屏完全退场后再按 24ms 间隔分帧完成 <2ms 微切片预热。
      void onGone() {
        if (!splashGone.value) return;
        splashGone.removeListener(onGone);
        _splashListener = null;
        _schedulePostSplashWarm();
      }
      _splashListener = onGone;
      splashGone.addListener(onGone);
    }
  }

  void _publishShortcuts() {
    final shortcuts = _shortcuts;
    if (shortcuts == null || !mounted) return;
    unawaited(shortcuts.start().catchError((Object error, StackTrace stack) {
      campusLog('[Shortcuts] action=publish errorType=${error.runtimeType}\n$stack');
    }));
  }

  void _clearWarmIdleListener() {
    if (_warmIdleListener case final listener?) {
      campusInteractionActive.removeListener(listener);
      _warmIdleListener = null;
    }
  }

  void _clearShortcutIdleListener() {
    if (_shortcutIdleListener case final listener?) {
      campusInteractionActive.removeListener(listener);
      _shortcutIdleListener = null;
    }
  }

  void _scheduleShortcutsPublish() {
    if (_shortcuts == null || !mounted) return;
    _shortcutTimer?.cancel();
    _clearShortcutIdleListener();
    void trigger() {
      if (!mounted) return;
      if (campusInteractionActive.value) {
        void resumeWhenIdle() {
          if (campusInteractionActive.value) return;
          _clearShortcutIdleListener();
          if (mounted) _scheduleShortcutsPublish();
        }
        _shortcutIdleListener = resumeWhenIdle;
        campusInteractionActive.addListener(resumeWhenIdle);
        return;
      }
      _publishShortcuts();
    }
    _shortcutTimer = Timer(const Duration(milliseconds: 1800), trigger);
  }

  void _clearResumeIdleListener() {
    if (_resumeIdleListener case final listener?) {
      campusInteractionActive.removeListener(listener);
      _resumeIdleListener = null;
    }
  }

  void _releaseResumeGlassHold() {
    _resumeGlassHoldTimer?.cancel();
    _resumeGlassHoldTimer = null;
    _resumeGlassHold?.call();
    _resumeGlassHold = null;
  }

  void _schedulePostSplashWarm() {
    if (!mounted || _warmStarted) return;
    _warmStarted = true;
    var step = 0;
    void scheduleNext(Duration delay) {
      _warmTimer?.cancel();
      _clearWarmIdleListener();
      _warmTimer = Timer(delay, () async {
        if (!mounted) return;
        // 前景正在转场、拉侧栏或滚动时暂停预热队列，待交互结束停稳后再继续下一拍微切片。
        if (campusInteractionActive.value) {
          void resumeWhenIdle() {
            if (campusInteractionActive.value) return;
            _clearWarmIdleListener();
            if (mounted) scheduleNext(const Duration(milliseconds: 80));
          }
          _warmIdleListener = resumeWhenIdle;
          campusInteractionActive.addListener(resumeWhenIdle);
          return;
        }
        final more = await _runWarmSlice(step++);
        SuperXdApp.debugPostSplashSteps++;
        if (mounted && more) scheduleNext(const Duration(milliseconds: 24));
      });
    }
    scheduleNext(const Duration(milliseconds: 48));
  }

  void _scheduleResumeRewarm() {
    _resumeWarmTimer?.cancel();
    _clearResumeIdleListener();
    var slice = 0;
    void scheduleNext(Duration delay) {
      _resumeWarmTimer?.cancel();
      _clearResumeIdleListener();
      _resumeWarmTimer = Timer(delay, () async {
        if (!mounted) return;
        if (campusInteractionActive.value) {
          void resumeWhenIdle() {
            if (campusInteractionActive.value) return;
            _clearResumeIdleListener();
            if (mounted) scheduleNext(const Duration(milliseconds: 80));
          }
          _resumeIdleListener = resumeWhenIdle;
          campusInteractionActive.addListener(resumeWhenIdle);
          return;
        }
        final more = await _runResumeRewarmSlice(slice++);
        SuperXdApp.debugResumeRewarmSlices++;
        if (mounted && more) scheduleNext(const Duration(milliseconds: 24));
      });
    }
    scheduleNext(const Duration(milliseconds: 140));
  }

  @override
  void didHaveMemoryPressure() {
    _hadMemoryPressure = true;
  }

  void _primeSurfaceIfAllowed() {
    final reduceMotion = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations ||
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion;
    if (!reduceMotion && !nativeLowPower.value && (widget.splashGone?.value ?? true)) {
      if (_surfacePrimer.isAnimating) return;
      SuperXdApp.debugSurfacePrimeCount++;
      _primingSurface.value = true;
      unawaited(_surfacePrimer.forward(from: 0));
    }
  }

  void _onSurfaceWake() {
    if (!mounted) return;
    SchedulerBinding.instance.scheduleForcedFrame();
    _primeSurfaceIfAllowed();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _pausedAt ??= DateTime.now();
      _surfacePrimer.stop();
      if (_primingSurface.value) _primingSurface.value = false;
      _resumeWarmTimer?.cancel();
      _resumeWarmTimer = null;
      _clearResumeIdleListener();
      _releaseResumeGlassHold();
      return;
    }
    if (state != AppLifecycleState.resumed) return;
    _routeHub?.onForegroundResumed();
    _animeWidgets.resume();
    // 熄屏解锁或切回前台时立即下发强制帧，避免 paused→resumed 边界上的帧门控竞态把首帧推迟到系统超时。
    SchedulerBinding.instance.scheduleForcedFrame();
    // 后台或熄屏返回首 1.5s 暂缓液态玻璃掉帧计数，避免 OS 回收后的首几帧把玻璃质量误降级。
    _releaseResumeGlassHold();
    _resumeGlassHold = holdCampusGlassMeasurement();
    _resumeGlassHoldTimer = Timer(const Duration(milliseconds: 1500), _releaseResumeGlassHold);

    final pausedAt = _pausedAt;
    _pausedAt = null;
    final pausedFor = pausedAt == null ? Duration.zero : DateTime.now().difference(pausedAt);
    final shouldRewarm = _hadMemoryPressure || pausedFor >= _resumeRewarmAfter;
    _hadMemoryPressure = false;
    if (pausedAt != null) _primeSurfaceIfAllowed();
    if (shouldRewarm && (widget.splashGone?.value ?? true)) {
      _scheduleResumeRewarm();
    }
  }

  void _onShortcutLaunch() {
    if (_shortcuts?.pending.value != null) widget.services.moments?.taskLaunch();
  }

  static const _warmTitleSamples = ['视频解析', '管理课程', '历史版本', '下载管理', '课表', '游乐场', '学业', '百宝箱', '隐私政策'];

  static const _warmDrawerAndBodySamples = [
    '课表',
    '成绩',
    '学习通签到',
    '电影院',
    '住理生活',
    '快递',
    '胖乖生活',
    '视频解析',
    '游乐场',
    '学业',
    '同步记录',
    '个人开发者',
    '协议与政策',
    '本机保存',
    '网络权限',
    '开源许可',
  ];

  static const _warmRowSamples = [
    '最近解析',
    '清空本学期课程',
    '新增课程',
    '逻辑推理',
    '格子谜题',
    '移动与规划',
  ];

  static const _warmSecondarySamples = [
    '常用',
    '编辑',
    '最近',
    '搜索页面和功能',
    '更新日期',
    '星期一二三四五六日',
    '第1234567890周节',
    '教学楼实验室学年',
    '上午下午晚上',
    '·–:—/()',
  ];

  static const _warmControlSamples = [
    '解析来源',
    '自动',
    '作品链接',
    '粘贴链接或分享内容',
    '清空',
    '设置',
    '全部',
    '视频',
    '图集',
    '今天',
    '昨天',
    '第1–16周',
    '周一二三四五六日节',
    '学期年自由挑战',
  ];

  static const _warmIcons = [
    CampusIcons.back,
    CampusIcons.expand,
    CampusIcons.paste,
    CampusIcons.parse,
    CampusIcons.download,
    CampusIcons.settings,
    CampusIcons.next,
    CampusIcons.video,
    CampusIcons.images,
    CampusIcons.manage,
    CampusIcons.history,
    CampusIcons.add,
    CampusIcons.delete,
    CampusIcons.search,
    CampusIcons.close,
    CampusIcons.today,
    CampusIcons.grades,
    CampusIcons.academic,
    CampusIcons.cinema,
    CampusIcons.life,
    CampusIcons.parcel,
    CampusIcons.washer,
    CampusIcons.playground,
    CampusIcons.manageSchedule,
    CampusIcons.jumpToday,
    CampusIcons.privacy,
  ];

  List<String> _warmScheduleCourseNames() {
    final samples = <String>[];
    final terms = widget.session.gateway.peekTerms();
    final first = terms?.firstOrNull;
    if (first != null) {
      final schedule = widget.session.gateway.peekSchedule(ScheduleScope.term(first));
      if (schedule != null) {
        for (final course in schedule.courses.take(14)) {
          if (course.courseName.isNotEmpty) samples.add(course.courseName);
        }
      }
    }
    return samples;
  }

  List<String> _warmScheduleDetails() {
    final samples = <String>[];
    final terms = widget.session.gateway.peekTerms();
    final first = terms?.firstOrNull;
    if (first != null) {
      final schedule = widget.session.gateway.peekSchedule(ScheduleScope.term(first));
      if (schedule != null) {
        for (final course in schedule.courses.take(14)) {
          if (course.teacherName.isNotEmpty) samples.add(course.teacherName);
          for (final meeting in course.meetings.take(2)) {
            if (meeting.place.isNotEmpty) samples.add(meeting.place);
          }
        }
      }
    }
    return samples;
  }

  List<String> _warmToolboxSamples() => _toolbox.warmTextSamples().toList(growable: false);

  (String?, TextScaler, double) _textMetrics() {
    final navContext = _navigatorContext?.call();
    final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
    final fontFamily = navContext != null && navContext.mounted
        ? Theme.of(navContext).textTheme.bodyMedium?.fontFamily
        : (widget.services.display?.fontFamily ?? 'Maple Mono NF CN');
    final textScaler = navContext != null && navContext.mounted
        ? MediaQuery.textScalerOf(navContext)
        : TextScaler.noScaling;
    final dpr = navContext != null && navContext.mounted
        ? MediaQuery.devicePixelRatioOf(navContext)
        : (view?.devicePixelRatio ?? 3.0);
    return (fontFamily, textScaler, dpr);
  }

  Future<bool> _runResumeRewarmSlice(int slice) async {
    try {
      switch (slice) {
        case 0:
          await warmCampusGlassPipelines(stage: 0, force: true);
          return true;
        case 1:
          await warmCampusGlassPipelines(stage: 1, force: true);
          return true;
        case 2:
          final (fontFamily, textScaler, dpr) = _textMetrics();
          await warmCampusTextSlice(
            fontFamily: fontFamily,
            textScaler: textScaler,
            devicePixelRatio: dpr,
            fontSize: CampusFontSize.body,
            fontWeight: FontWeight.w400,
            samples: [..._warmDrawerAndBodySamples, ..._warmToolboxSamples()],
            icons: _warmIcons,
          );
          return true;
        case 3:
          final (fontFamily, textScaler, dpr) = _textMetrics();
          await warmCampusTextSlice(
            fontFamily: fontFamily,
            textScaler: textScaler,
            devicePixelRatio: dpr,
            fontSize: CampusFontSize.secondary,
            fontWeight: FontWeight.w500,
            samples: [..._warmSecondarySamples, ..._warmControlSamples, ..._warmScheduleDetails()],
          );
          return false;
        default:
          return false;
      }
    } catch (error, stack) {
      campusLog('[ResumeWarm] action=rewarm slice=$slice errorType=${error.runtimeType}\n$stack');
      return slice < 3;
    }
  }

  Future<bool> _runWarmSlice(int step) async {
    try {
      switch (step) {
        case 0:
          await warmCampusGlassPipelines(stage: 0);
          return true;
        case 1:
          await warmCampusGlassPipelines(stage: 1);
          return true;
        case 2:
          if (widget.services.toolbox == null) {
            await _toolbox.preparePreloadModules();
          }
          return true;
        case 3:
          final (fontFamily, textScaler, dpr) = _textMetrics();
          await warmCampusTextSlice(
            fontFamily: fontFamily,
            textScaler: textScaler,
            devicePixelRatio: dpr,
            fontSize: CampusFontSize.title,
            fontWeight: FontWeight.w600,
            samples: _warmTitleSamples,
            icons: _warmIcons,
          );
          return true;
        case 4:
          final (fontFamily, textScaler, dpr) = _textMetrics();
          await warmCampusTextSlice(
            fontFamily: fontFamily,
            textScaler: textScaler,
            devicePixelRatio: dpr,
            fontSize: CampusFontSize.body,
            fontWeight: FontWeight.w400,
            samples: _warmDrawerAndBodySamples,
          );
          return true;
        case 5:
          final (fontFamily, textScaler, dpr) = _textMetrics();
          await warmCampusTextSlice(
            fontFamily: fontFamily,
            textScaler: textScaler,
            devicePixelRatio: dpr,
            fontSize: CampusFontSize.body,
            fontWeight: FontWeight.w500,
            samples: [
              ..._warmRowSamples,
              ..._warmToolboxSamples(),
            ],
            maxGlyphs: 120,
          );
          return true;
        case 6:
          final (fontFamily, textScaler, dpr) = _textMetrics();
          await warmCampusTextSlice(
            fontFamily: fontFamily,
            textScaler: textScaler,
            devicePixelRatio: dpr,
            fontSize: CampusFontSize.body,
            fontWeight: FontWeight.w600,
            samples: [..._warmTitleSamples, ..._warmScheduleCourseNames()],
            maxGlyphs: 120,
          );
          return true;
        case 7:
          final (fontFamily, textScaler, dpr) = _textMetrics();
          await warmCampusTextSlice(
            fontFamily: fontFamily,
            textScaler: textScaler,
            devicePixelRatio: dpr,
            fontSize: CampusFontSize.secondary,
            fontWeight: FontWeight.w500,
            samples: [..._warmControlSamples, ..._warmSecondarySamples, ..._warmScheduleDetails()],
            maxGlyphs: 120,
          );
          return true;
        case 8 || 9 || 10 || 11:
          await precacheCampusMorphIconPair(context, step - 8);
          return true;
        case 12:
          warmLegalTiles();
          // 桌面长按快捷方式图标渲染与系统发布放宽到开屏后 1.8s 空闲执行，避免在 350ms 附近撞上用户首次拉开侧栏。
          _scheduleShortcutsPublish();
          return false;
        default:
          return false;
      }
    } on MissingPluginException {
      // 纯组件测试未挂载平台目录通道时跳过本步，继续完成剩余预热步。
      return step < 12;
    } catch (error, stack) {
      campusLog('[Toolbox] action=warm step=$step errorType=${error.runtimeType}\n$stack');
      return step < 12;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    nativeSurfaceWake.removeListener(_onSurfaceWake);
    widget.splashGone?.removeListener(_resumeOAuth);
    _animeWidgets.dispose();
    _mangaOAuth?.dispose();
    _mangaOAuth = null;
    _animeLinks?.dispose();
    _animeLinks = null;
    if (_splashListener case final listener?) {
      widget.splashGone?.removeListener(listener);
      _splashListener = null;
    }
    _clearWarmIdleListener();
    _clearShortcutIdleListener();
    _clearResumeIdleListener();
    _warmTimer?.cancel();
    _shortcutTimer?.cancel();
    _resumeWarmTimer?.cancel();
    _releaseResumeGlassHold();
    _surfacePrimer.dispose();
    _primingSurface.dispose();
    _shortcuts?.pending.removeListener(_onShortcutLaunch);
    _shortcuts?.dispose();
    if (_routeHub case final hub?) {
      widget.services.network?.removeListener(hub.onNetworkChanged);
      unawaited(_toolbox.close().whenComplete(hub.dispose).catchError((Object error, StackTrace stack) {
        campusLog('[Toolbox] action=close errorType=${error.runtimeType}\n$stack');
      }));
    }
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.session,
      // [人工决策-2026-09-24 20:40:27] 账号切换成功才替换页面上下文；旧账号路由和内存状态不能带入新账号。
      builder: (context, child) => _AccountApp(
        key: ValueKey(widget.session.generation),
        session: widget.session,
        services: widget.services,
        toolbox: _toolbox,
        playground: _playground,
        shortcuts: _shortcuts,
        splashGone: widget.splashGone,
        splashReveal: widget.splashReveal,
        backgroundPhase: widget.backgroundPhase,
        primingSurface: _primingSurface,
        surfacePrimer: _surfacePrimer,
        onNavigator: (getter) => _navigatorContext = getter,
      ),
    );
  }
}

class _ResumeSurfacePrimePainter extends CustomPainter {
  _ResumeSurfacePrimePainter(this.animation) : super(repaint: animation);
  final Animation<double> animation;

  @override
  void paint(Canvas canvas, Size size) {
    if (!animation.isAnimating) return;
    // 1×1 物理像素极微透明度点：仅在后台恢复后 320ms 内触发轻帧提交以唤醒交换链与高刷频点，视觉完全不可见。
    final alpha = ((animation.value * 2).floor().isEven ? 1 : 2) / 255.0;
    canvas.drawRect(const Rect.fromLTWH(0, 0, 1, 1), Paint()..color = Color.fromRGBO(0, 0, 0, alpha));
  }

  @override
  bool shouldRepaint(_ResumeSurfacePrimePainter oldDelegate) => oldDelegate.animation != animation;
}

// 根导航器上推入、退出页面（含命令式推入的二级页，路由配置看不到它们）时提醒打扰时机重看一眼。
class _MomentObserver extends NavigatorObserver {
  _MomentObserver(this.changed);
  final VoidCallback changed;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => changed();
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => changed();
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => changed();
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => changed();
}

class _AccountApp extends StatefulWidget {
  const _AccountApp({super.key, required this.session, required this.services, required this.toolbox, required this.playground, this.shortcuts, this.splashGone, this.splashReveal, this.backgroundPhase, required this.primingSurface, required this.surfacePrimer, this.onNavigator});
  final AppSession session;
  final AppServices services;
  final ToolboxRuntime toolbox;
  final PlaygroundStore playground;
  final AppShortcuts? shortcuts;
  final ValueListenable<bool>? splashGone;
  final ValueListenable<double>? splashReveal;
  final double? backgroundPhase;
  final ValueListenable<bool> primingSurface;
  final Animation<double> surfacePrimer;
  final ValueChanged<BuildContext? Function()>? onNavigator;

  @override
  State<_AccountApp> createState() => _AccountAppState();
}

class _AccountAppState extends State<_AccountApp> {
  late final _router = buildRouter(session: widget.session, services: widget.services, toolbox: widget.toolbox, playground: widget.playground, splashGone: widget.splashGone, splashReveal: widget.splashReveal, saveRewardPicture: saveRewardPicture, observers: [_MomentObserver(_onMoment)]);
  late final VoidCallback _unwatchRoutes;
  late final _display = widget.services.display ?? DisplaySettings.memory();

  StreamSubscription<OhosDropPayload>? _drops;

  Future<void> _listenDrops() async {
    final bridge = OhosDropBridge();
    _drops = bridge.drops.listen(_showDrop);
    final pending = await bridge.takePending();
    if (mounted && pending != null) _showDrop(pending);
  }

  void _showDrop(OhosDropPayload payload) {
    if (!mounted) return;
    final legal = widget.services.legal;
    if (legal?.agreedRevision == null || _legalOpen) return;
    final context = _router.routerDelegate.navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    final message = switch (classifyOhosDrop(payload)) {
      OhosDropTarget.shortVideo => '已接收链接，可复制后粘贴到视频解析',
      OhosDropTarget.document => '已接收文档，可在手写文档中选择原文件导入',
      OhosDropTarget.image => '已接收图片',
      OhosDropTarget.text => '已接收拖入文本',
      OhosDropTarget.file => '已接收文件',
    };
    final text = payload.text;
    showCampusToast(context, message, action: text == null ? null : '复制', onAction: text == null ? null : () async {
      if (!mounted) return;
      try {
        await Clipboard.setData(ClipboardData(text: text));
        if (context.mounted) showCampusToast(context, '已复制');
      } catch (_) {
        if (context.mounted) showCampusToast(context, '复制失败');
      }
    });
  }

  static const _requests = MethodChannel('superxd/ohos_requests');
  bool _handlingRequest = false;
  AppLifecycleListener? _requestsLifecycle;
  int _requestEpoch = 0;

  Future<void> _connectRequests(bool active) async {
    if (!campusIsOhos) return;
    _requestsLifecycle?.dispose();
    _requestEpoch++;
    if (active) {
      _requestsLifecycle = AppLifecycleListener(onHide: () => _requestEpoch++);
    }
    _requests.setMethodCallHandler(active ? _handleRequest : null);
    try {
      await _requests.invokeMethod<void>(active ? 'ready' : 'detach').timeout(const Duration(seconds: 3));
    } catch (error, stack) {
      campusLog('[Requests] action=connect errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<String?> _handleRequest(MethodCall call) async {
    if (_handlingRequest || call.method != 'receive') return null;
    final args = call.arguments;
    if (args is! Map || args['value'] is! String || args['expires'] is! int) return null;
    final value = args['value'] as String, expires = args['expires'] as int;
    final epoch = _requestEpoch, generation = widget.session.generation;
    final account = widget.services.appAccounts?.current;
    final legal = widget.services.legal;
    bool current() => mounted && epoch == _requestEpoch && generation == widget.session.generation && account == widget.services.appAccounts?.current &&
        DateTime.now().millisecondsSinceEpoch < expires && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (value.length > 90 * 1024 || expires > DateTime.now().millisecondsSinceEpoch + 31000) return null;
    _handlingRequest = true;
    try {
      while (mounted && epoch == _requestEpoch && DateTime.now().millisecondsSinceEpoch < expires &&
          (_legalOpen || !(widget.splashGone?.value ?? true) || _router.routerDelegate.navigatorKey.currentContext == null ||
              WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (!current() || legal?.agreedRevision == null || _momentOpen || campusOverlayDepth.value > 0) return null;
      final context = _router.routerDelegate.navigatorKey.currentContext;
      if (context == null || !context.mounted) return null;
      if (value == 'course') {
        // [人工决策-2026-12-24 17:20:00] 小艺直查本机下一节课，退到后台、超时或切换账号后不交付。
        if (!widget.session.loggedIn) return null;
        final reply = await nextCourseAnswer(widget.session.gateway, signedIn: widget.session.loggedIn);
        return current() ? reply : null;
      }
      final social = widget.services.social;
      if (value.startsWith(SocialService.systemCardPrefix)) {
        if (social == null || social.status != SocialStatus.ready) {
          showCampusToast(context, '请先开启私信，再接收卡片');
          return null;
        }
        // [人工决策-2026-12-24 17:20:00] 好友卡片解密验签并核对有效期后直接收进消息，不自动打开或导入。
        final added = await social.receiveSystemCard(value, (_, _) async => current() && context.mounted);
        if (current() && context.mounted) showCampusToast(context, added ? '已收到，请在消息中查看' : '卡片重复或已失效');
        return null;
      }
      final local = value.startsWith(nearbyInvitePrefix);
      final code = InviteCode.decode(value, prefix: local ? nearbyInvitePrefix : invitePrefix);
      if (code == null) return null;
      final nearby = widget.services.nearby;
      final recipient = social?.deviceId;
      if (!local && (recipient == null || social?.status != SocialStatus.ready)) {
        showCampusToast(context, '请先开启私信，再添加好友');
        return null;
      }
      if (code.expiresAt <= (local ? DateTime.now().millisecondsSinceEpoch : social!.serverNow)) {
        showCampusToast(context, '好友码已过期');
        return null;
      }
      // [人工决策-2026-12-24 17:20:00] 外部好友邀请不弹窗，点提示条的「添加」后才交换身份。
      Future<void> addFriend() async {
        if (!current() || !context.mounted || _handlingRequest) return;
        _handlingRequest = true;
        try {
          if (code.expiresAt <= (local ? DateTime.now().millisecondsSinceEpoch : social!.serverNow)) {
            showCampusToast(context, '好友码已过期');
            return;
          }
          if (local) {
            if (nearby == null) return;
            await nearby.open();
            if (!current() || !context.mounted) return;
            if (nearby.status != NearbyStatus.ready) {
              showCampusToast(context, '请先在面对面页设置昵称');
              return;
            }
            nearby.acquire();
            try {
              if (nearby.radioState == NearbyRadioState.starting) {
                await nearby.radio.changes.firstWhere((_) => nearby.radioState != NearbyRadioState.starting).timeout(const Duration(seconds: 15));
              }
              if (!current() || code.expiresAt <= DateTime.now().millisecondsSinceEpoch) return;
              await nearby.redeem(code);
            } finally {
              nearby.release();
            }
          } else {
            if (social == null || recipient != social.deviceId || social.status != SocialStatus.ready) return;
            await social.redeem(code);
          }
          if (current() && context.mounted) showCampusToast(context, '已添加好友');
        } catch (error, stack) {
          campusLog('[Requests] action=add_friend errorType=${error.runtimeType}\n$stack');
          if (current() && context.mounted) showCampusToast(context, '添加未完成，请核对好友和有效期');
        } finally {
          _handlingRequest = false;
        }
      }

      showCampusToast(context, '${local ? "面对面" : "私信"}好友邀请「${code.nickname}」', action: '添加', onAction: () => unawaited(addFriend()));
    } catch (error, stack) {
      campusLog('[Requests] action=receive errorType=${error.runtimeType}\n$stack');
      final context = mounted ? _router.routerDelegate.navigatorKey.currentContext : null;
      if (value != 'course' && current() && context != null && context.mounted) showCampusToast(context, '分享未完成，请核对好友和有效期');
    } finally {
      _handlingRequest = false;
    }
    return null;
  }

  // 应用更新等首次同意完成后再展示。
  bool _legalOpen = false;
  late final StreamSubscription<CampusGlassTier> _glassBroken;

  @override
  void initState() {
    super.initState();
    unawaited(_connectRequests(true));
    if (campusIsOhos) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_listenDrops());
      });
    }
    widget.onNavigator?.call(() => _router.routerDelegate.navigatorKey.currentContext);
    widget.services.updates?.addListener(_promptUpdate);
    widget.services.legal?.addListener(_onLegal);
    widget.shortcuts?.pending.addListener(_onShortcut);
    notificationRoute.addListener(_onShortcut);
    _router.routerDelegate.addListener(_onShortcut);
    _onShortcut();
    _unwatchRoutes = watchRoutes(_router);
    _glassBroken = campusGlassBroken.stream.listen((tier) => unawaited(_onGlassBroken(tier).catchError((Object error, StackTrace stack) => campusLog('[CampusGlass] action=switch_off errorType=${error.runtimeType}\n$stack'))));
    for (final source in _momentSources) {
      source?.addListener(_onMoment);
    }
    // 换了账号代次时，上一个账号应用没来得及弹的提示由这里接着弹。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _onLegal();
      _promptUpdate();
      _onMoment();
    });
  }

  // 打扰时机的界面条件（业务条件与人工决策见 application/app_moments.dart）：只在首页（底栏四个根页，未登录时是登录页）且上面没有推入别的页面
  // （各页都推在根导航器上）、没有弹窗弹层、协议与政策已同意、开屏走完、应用在前台；这些一有变化就重新计时，
  // 停稳 _momentSettle（转场、弹窗收起都走完）再看。
  static const _homes = {'/today', '/service', '/message', '/mine', '/login'};
  static const _momentSettle = Duration(milliseconds: 900);
  late final _momentSources = <Listenable?>[widget.services.moments, _router.routerDelegate, campusOverlayDepth, widget.splashGone, widget.services.legal];
  Timer? _momentTimer;
  bool _momentOpen = false;

  void _onMoment() {
    if (widget.services.moments == null) return;
    _momentTimer?.cancel();
    _momentTimer = Timer(_momentSettle, () => unawaited(_promptMoment()));
  }

  bool get _momentIdle {
    final legal = widget.services.legal, lifecycle = WidgetsBinding.instance.lifecycleState;
    return mounted && !_handlingRequest && !_legalOpen && !_momentOpen && campusOverlayDepth.value == 0 && (widget.splashGone?.value ?? true) &&
        (legal == null || legal.agreedRevision != null) &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
        _homes.contains(_router.routerDelegate.currentConfiguration.uri.path) && !(_router.routerDelegate.navigatorKey.currentState?.canPop() ?? true);
  }

  Future<void> _promptMoment() async {
    final moments = widget.services.moments;
    if (moments == null || !_momentIdle) return;
    final moment = await moments.next();
    final context = _router.routerDelegate.navigatorKey.currentContext;
    if (moment == null || context == null || !context.mounted || !_momentIdle) return;
    moments.begin(moment);
    _momentOpen = true;
    try {
      switch (moment) {
        case CelebrationMoment(:final occasion):
          await _celebrate(context, occasion);
        case RewardMoment(:final prize):
          await _reveal(context, prize);
        case SyncConflictMoment(:final held):
          await showHeldScheduleSync(context, autoSync: widget.services.autoSync!, gateway: widget.session.gateway, held: held);
        case NoteLetterMoment(:final note):
          await showDeveloperNoteLetter(context, notes: widget.services.notes!, note: note);
          moments.closed(moment);
      }
    } finally {
      _momentOpen = false;
    }
  }

  // 节日：边播动画边抽签，抽中的放完动画接着揭晓；动画放完时结果还没回来的最多再等 _drawWait，等不到的抽中了下次回到前台再揭晓。
  // 有抽奖但没登录应用账号（人工决策见 domain/festival.dart）：动画放完提示一句，可以直接去账号页登录，登录后回来补抽；应用账号建立不满规定天数的提示从哪天起能抽。
  static const _drawWait = Duration(seconds: 3);

  Future<void> _celebrate(BuildContext context, FestivalOccasion occasion) async {
    final festivals = widget.services.festivals!;
    final signIn = festivals.needsSignIn(occasion);
    final drawing = festivals.draw(occasion).catchError((Object error, StackTrace stack) {
      campusLog('[Festival] action=draw errorType=${error.runtimeType}\n$stack');
      return null;
    });
    final scene = festivalCatalog.where((item) => item.occasion.id == occasion.id).firstOrNull;
    if (scene != null) await showFestivalCelebration(context, scene);
    if (signIn && context.mounted) {
      final appAccounts = widget.services.appAccounts;
      showCampusToast(context, '登录应用账号就能参加这次抽奖', action: appAccounts == null ? null : '去登录', onAction: appAccounts == null ? null : () => pushAppAccountPage(context, widget.services, saveRewardPicture: saveRewardPicture));
      return;
    }
    final result = await drawing.timeout(_drawWait, onTimeout: () => null);
    if (!context.mounted) return;
    switch (result) {
      case FestivalWon(:final prize):
        await _reveal(context, prize);
      case FestivalTooNew(:final eligibleAt):
        showCampusToast(context, '应用账号${formatCampusRelative(eligibleAt.toIso8601String())}起能参加抽奖');
      default:
        break;
    }
  }

  Future<void> _reveal(BuildContext context, FestivalPrize prize) {
    final festivals = widget.services.festivals!;
    unawaited(festivals.markRevealed(prize));
    return showFestivalReward(context, prize: prize, title: festivals.occasionName(prize.occasion), saveQrCode: saveRewardPicture);
  }

  void _onLegal() => unawaited(_promptLegal());

  // 快捷入口要去的页面（见 app_shortcuts.dart 的 openShortcut）：入口来了、路由变了都看一眼；在这一帧之后做，不在路由的通知里改路由。
  // 快捷入口与点通知要去的页面（notificationRoute）同一种走法：会话恢复好、先回首页再推入；同时有两个时先处理快捷入口。
  void _onShortcut() {
    final shortcuts = widget.shortcuts;
    if (shortcuts?.pending.value == null && notificationRoute.value == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final home = widget.session.loggedIn ? '/today' : '/login';
      if (shortcuts?.pending.value != null) {
        openShortcut(_router, shortcuts!.pending, home: home);
      } else {
        openShortcut(_router, notificationRoute, home: home);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // [人工决策-2026-12-24 17:20:00] 首次同意才挂弹窗。兼容外部直接调用 legal.check 留下的更新记录。
  Future<void> _promptLegal() async {
    final legal = widget.services.legal;
    if (legal == null || _legalOpen || !legal.pending || !mounted) return;
    if (legal.agreedRevision != null) {
      legal.takePending();
      await checkLegalNotice(legal);
      return;
    }
    _legalOpen = true;
    try {
      final initialContext = _router.routerDelegate.navigatorKey.currentContext;
      if (initialContext != null && initialContext.mounted) {
        await waitForCampusRouteSettle(initialContext);
      }
      final context = _router.routerDelegate.navigatorKey.currentContext;
      if (context == null || !context.mounted || !mounted) return;
      final pending = legal.takePending();
      if (pending == null || !await askLegalConsent(context)) return;
      try {
        await legal.markAgreed(pending.revision);
      } catch (error, stack) {
        campusLog('[Legal] action=mark errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      _legalOpen = false;
    }
    _promptUpdate();
    _onMoment();
  }

  // 自动检查查到新版时弹更新弹窗：挂在根导航器上，登录页与已登录页面都能弹；一个提示只弹一次。
  void _promptUpdate() {
    final updates = widget.services.updates;
    final context = _router.routerDelegate.navigatorKey.currentContext;
    final legal = widget.services.legal;
    if (updates == null || context == null || !mounted || _legalOpen || (legal != null && legal.agreedRevision == null)) return;
    if (updates.takePrompt() == null) return;
    unawaited(showAppUpdateDialog(context, updates));
  }

  @override
  void dispose() {
    unawaited(_drops?.cancel());
    unawaited(_connectRequests(false));
    widget.services.updates?.removeListener(_promptUpdate);
    widget.services.legal?.removeListener(_onLegal);
    widget.shortcuts?.pending.removeListener(_onShortcut);
    notificationRoute.removeListener(_onShortcut);
    _router.routerDelegate.removeListener(_onShortcut);
    for (final source in _momentSources) {
      source?.removeListener(_onMoment);
    }
    _momentTimer?.cancel();
    unawaited(_glassBroken.cancel());
    _unwatchRoutes();
    _router.dispose();
    if (widget.services.display == null) _display.dispose();
    super.dispose();
  }

  // 玻璃画坏了（显示自检截到整块近乎纯黑，人工决策见 theme/campus_glass_tier.dart 的 11-16 那条）：这台手机改成关闭并提示，用户可在界面页再改回。
  Future<void> _onGlassBroken(CampusGlassTier tier) async {
    if (_display.glassMode == 'off') return;
    campusLog('[CampusGlass] action=switch_off from=${_display.glassMode} tier=${tier.name}');
    await _display.setGlassMode('off');
    final context = _router.routerDelegate.navigatorKey.currentContext;
    if (context != null && context.mounted) showCampusToast(context, '玻璃效果在这台手机上显示异常，已关闭');
  }

  // 色调网格缺失或损坏时按未设置壁纸处理，回到云雾；同一份网格只解码一次。
  (String, WallpaperTone)? _tone;
  CampusWallpaper? _wallpaper() {
    final file = _display.wallpaperFile, encoded = _display.wallpaperTone;
    if (file == null || encoded == null) return null;
    if (_tone?.$1 != encoded) {
      final tone = WallpaperTone.decode(encoded);
      if (tone == null) return null;
      _tone = (encoded, tone);
    }
    return CampusWallpaper(image: FileImage(file), tone: _tone!.$2, look: _display.wallpaperLook);
  }

  // 开发者的话的附件怎么画（人工决策见 domain/developer_note.dart 的附件）：红包交给节日模块的 RewardAttachment，信件页不认识红包。
  late final Map<String, NoteAttachmentBuilder> _noteAttachments = {
    if (widget.services.festivals case final festivals?)
      'reward': (context, attachment) => RewardAttachment(
        festivals: festivals,
        campaign: attachment.ref,
        saveQrCode: saveRewardPicture,
        accountChanges: widget.services.appAccounts,
        onSignIn: widget.services.appAccounts == null ? null : (context) => pushAppAccountPage(context, widget.services, saveRewardPicture: saveRewardPicture),
      ),
  };

  // 开发者选项里的「教务插件」从这里取插件编排（page/edu_plugins_page.dart 的 EduPluginsScope），套在导航器外面，推进来的页面都拿得到。
  Widget _plugins(Widget navigator) => EduPluginsScope(plugins: widget.services.eduPlugins, child: navigator);

  // 缓存当前配色与字体对应的浅深两套 ThemeData：campusTheme 内部带有按钮 backgroundBuilder 闭包，每次重调都会生成不相等的新 ThemeData，
  // 若不缓存，只改玻璃效果或字号也会误触发 MaterialApp 的 260ms AnimatedTheme 全应用逐帧插值重建。
  (String, String?)? _themeKey;
  ThemeData? _lightTheme;
  ThemeData? _darkTheme;

  (ThemeData, ThemeData) _themes() {
    final key = (_display.paletteId, _display.fontFamily);
    if (_themeKey != key || _lightTheme == null || _darkTheme == null) {
      _themeKey = key;
      _lightTheme = campusTheme(palette: CampusPalette.byId(key.$1), fontFamily: key.$2);
      _darkTheme = campusTheme(palette: CampusPalette.byId(key.$1, brightness: Brightness.dark), fontFamily: key.$2);
    }
    return (_lightTheme!, _darkTheme!);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(listenable: Listenable.merge([_display, campusGlassCapped]), builder: (context, _) {
      final (lightTheme, darkTheme) = _themes();
      return MaterialApp.router(
      title: 'SuperXD', theme: lightTheme,
      darkTheme: darkTheme,
      themeMode: _display.themeMode, routerConfig: _router, scrollBehavior: const CampusScrollBehavior(),
      themeAnimationDuration: WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations || WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion ? Duration.zero : const Duration(milliseconds: 260),
      locale: const Locale('zh', 'CN'), supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      // 跟随系统时字号最多到这台手机的推荐上限（[人工决策] 见 local/display_settings.dart 的 textSizeMin），上限由 TextSizeComfort 按页面规则量。
      // 分享弹层在私信没就绪时直达能处理的那一页（见 page/share_target_sheet.dart 的 ShareGuide）：应用账号页（配了中转才有），
      // 消息页（在底栏壳里，没登录教务时进不去，不给）。
      builder: (context, child) => ShareGuide(
        openAccount: widget.services.appAccounts == null ? null : (context) => pushAppAccountPage(context, widget.services, saveRewardPicture: saveRewardPicture),
        openMessages: widget.session.loggedIn ? (context) => _router.go('/message') : null,
        openNearby: switch (widget.services.nearby) {
          final nearby? => (context, card) => unawaited(Navigator.of(context, rootNavigator: true).push(CampusPageRoute<void>(name: 'NearbyPage', builder: (_) => NearbyPage(nearby: nearby, card: card)))),
          null => null,
        },
        child: NoteAttachmentScope(builders: _noteAttachments, child: DisplayScope(settings: _display, child: TextSizeComfort(builder: (context, comfortable) => CampusTextScale(
        textSize: _display.textSize,
        followLimit: comfortable,
        child: AnnotatedRegion<SystemUiOverlayStyle>(value: campusSystemOverlay(CampusPalette.of(context)), child: NativeAppearanceSync(themeMode: _display.themeMode, child: CampusStatusBarScroll(child: CampusGlassScope.wrap(mode: CampusGlassMode.values.byName(_display.glassMode), capped: campusGlassCapped.value, child: CampusMotion(child: CampusAtmosphere(phase: widget.backgroundPhase, wallpaper: _wallpaper(), overlays: campusOverlayDepth, resumeGrace: CampusAtmosphere.defaultResumeGrace, overlay: ValueListenableBuilder<bool>(
          valueListenable: widget.primingSurface,
          builder: (context, priming, _) => priming
              ? Positioned(
                  left: 0,
                  top: 0,
                  width: 1,
                  height: 1,
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: RepaintBoundary(
                        child: CustomPaint(painter: _ResumeSurfacePrimePainter(widget.surfacePrimer)),
                      ),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ), child: CampusEntryFade(child: LiveClock(child: switch ((widget.services.developer, widget.services.logs)) {
        // 开发者模式下浮在所有页面上的开发者工具按钮（见 page/developer_page.dart 的 DeveloperOverlay）；字号状态记录见 app_diagnostics.dart 的 TextSizeWatch。
        (final developer?, final logs?) => TextSizeWatch(developer: developer, logs: logs, display: _display, child: DeveloperOverlay(developer: developer, logs: logs, navigator: _router.routerDelegate.navigatorKey, location: () => _router.routerDelegate.currentConfiguration.uri.path, child: _plugins(child!))),
        _ => _plugins(child!),
      })))))))),
      ))))),
    );
    });
  }
}
