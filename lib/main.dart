import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker_android/image_picker_android.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'package:superxd/app_background_sync.dart';
import 'package:superxd/app_diagnostics.dart';
import 'package:superxd/app_lifecycle.dart';
import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/application/app_accounts.dart';
import 'package:superxd/application/app_moments.dart';
import 'package:superxd/application/auto_sync.dart';
import 'package:superxd/application/campus_reminders.dart';
import 'package:superxd/application/campus_timetable.dart';
import 'package:superxd/application/campus_widgets.dart';
import 'package:superxd/application/leisure.dart';
import 'package:superxd/application/network_preference.dart';
import 'package:superxd/application/quick_nav.dart';
import 'package:superxd/device/background_sync.dart';
import 'package:superxd/device/ble_nearby_radio.dart';
import 'package:superxd/device/backup_exclusion.dart';
import 'package:superxd/device/campus_notifications.dart';
import 'package:superxd/device/diagnostic_device.dart';
import 'package:superxd/device/app_shortcuts.dart';
import 'package:superxd/device/home_widget_publisher.dart';
import 'package:superxd/device/notification_reminders.dart';
import 'package:superxd/device/picture_export.dart';
import 'package:superxd/device/relay_font_pack_source.dart';
import 'package:superxd/device/sync_notifications.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/limited_splash.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/painting.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/credential_store.dart';
import 'package:superxd/local/developer_settings.dart';
import 'package:superxd/local/diagnostic_log.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/local/font_packs.dart';
import 'package:superxd/local/network_mode_memory.dart';
import 'package:superxd/local/legal_notice_memory.dart';
import 'package:superxd/local/painting_library.dart';
import 'package:superxd/local/quick_nav_memory.dart';
import 'package:superxd/page/about_page.dart' show warmPackageInfo;
import 'package:superxd/page/dynamic_splash.dart';
import 'package:superxd/page/painting_splash.dart';
import 'package:superxd/playground/playground_store.dart';
import 'package:superxd/social/identity_vault.dart';
import 'package:superxd/relay/app_account_vault.dart';
import 'package:superxd/social/nearby_service.dart';
import 'package:superxd/social/social_service.dart';
import 'package:superxd/social/social_spaces.dart';
import 'package:superxd/social/social_store.dart';
import 'package:superxd/theme/campus_glass_probe.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/third_party_licenses.dart';

// 启动（组合根）：服务的造法在 app_services.dart，各时机的接线在 app_lifecycle.dart，应用外壳在 app_shell.dart。
// 互不依赖的本机文件与系统调用同时发出、一起等（[人工决策-2026-11-16 17:26:21] 启动并行，用户选定架构推荐方案）；用 Future.wait 等，出错时原样带出那一个的堆栈。
void main() async {
  final launch = Stopwatch()..start();
  // 日志出口注入debugPrint，Android上才进入logcat，见campus_log.dart；正式包先经脱敏再进控制台，避免原始链接或服务端 IP 进 logcat；本机日志打开前先暂存，打开后补记不丢首帧前错误。
  final rawConsole = debugPrint;
  void console(String message) => rawConsole(kReleaseMode ? scrubDiagnosticText(message) : message);
  final earlyLogs = <String>[];
  campusLog = (message) {
    earlyLogs.add(message);
    console(message);
  };
  WidgetsFlutterBinding.ensureInitialized();
  // 致命错误也记进分批更新的健康回报（人工决策见 domain/app_health.dart）：健康记录打开前先放进缓冲，打开后补记、之后直接记。
  // 上次退出原因另走 markExit：那时装的可能是升级前的版本，按出错时刻认版本（11-27 的人工决策见 domain/app_health.dart）。
  final fatalBefore = <DateTime>[], exitsBefore = <DateTime>[];
  void Function(DateTime at) markFatal = fatalBefore.add, markExit = exitsBefore.add;
  // 没被接住的异步错误（火忘式调用漏了 catch）也带堆栈走 campusLog，不只由引擎打到控制台。
  WidgetsBinding.instance.platformDispatcher.onError = (error, stack) {
    campusLog('[App] action=uncaught errorType=${error.runtimeType}\n$stack');
    markFatal(DateTime.now());
    return true;
  };
  // 框架报的错（构建、布局、绘制）同样带堆栈走 campusLog、进本机错误记录；调试包照旧在控制台打印原始异常详情，正式包不打原始异常字符串以防泄露地址。
  FlutterError.onError = (details) {
    campusLog('[App] action=flutter_error errorType=${details.exception.runtimeType}\n${details.stack ?? StackTrace.current}');
    markFatal(DateTime.now());
    if (!kReleaseMode) FlutterError.presentError(details);
  };

  // 阶段 A（极速开屏前置）：互不依赖的目录、快捷入口、系统栏与基础服务同时发出；取到开屏画作后立刻 runApp 出首帧，
  // 把账号库、安全凭据解密、显示设置、教务插件与各类本机存储全部并行压到开屏画作之后，彻底缩短冷启动纯白屏等待。
  final supportFuture = getApplicationSupportDirectory();
  final temporaryFuture = getTemporaryDirectory();
  final externalFuture = Platform.isAndroid ? getExternalStorageDirectory() : Future<Directory?>.value(null);
  final shortcuts = ChannelAppShortcuts();
  final launchTake = shortcuts.takeLaunch().catchError((Object error, StackTrace stack) {
    campusLog('[Shortcuts] action=take_launch errorType=${error.runtimeType}\n$stack');
    return null;
  });
  // Android 10–14默认不绘制到导航栏后，透明导航栏会露出原生窗口底色（浅色为白条）；15+系统已强制全面屏。
  final edgeToEdge = SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  // 平时只竖屏：iOS 的 Info.plist 为电影院全屏列了横向，这里锁回竖屏（安卓清单本来就写竖屏；人工决策见两处）。
  // 鸿蒙主窗口根据手机、折叠和多窗口状态管理方向，不能在这里覆盖它。
  final portrait = campusIsOhos ? Future<void>.value() : SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
  final glassLoad = CampusGlassGuard.load();
  final glassInit = initializeCampusGlass();
  unawaited(warmPackageInfo());
  // 先登记前台、让正在后台自己跑的自动同步停下交还账号库（同一时刻只有一份引擎用账号库，人工决策见 app_background_sync.dart 文件头 11-19 那条）。
  var foregroundClaim = claimAccountStore();
  // Android 上可与阶段 A 并行取库路径与开账号库；iOS 需等 support 目录后先把数据库目录迁到应用支持目录再开库。
  final Future<String>? androidDatabasesPath = Platform.isIOS ? null : getDatabasesPath();
  final Future<AccountStore>? androidStoreOpen = Platform.isIOS ? null : foregroundClaim.then((_) => AccountStore.open(reclaim: true));
  // 鸿蒙锁冲突可能早于阶段 B 返回。先接住错误，阶段 B 仍等原 Future 并显示重试。
  if (campusIsOhos) androidStoreOpen?.ignore();
  ensureCampusClock();
  configureCampusIcons();
  registerCampusLicenses();

  await Future.wait<Object?>([supportFuture, temporaryFuture, launchTake, edgeToEdge, portrait]);
  final support = await supportFuture, temporary = await temporaryFuture, launched = await launchTake;
  // 开屏画作（人工决策见 page/painting_splash.dart）：按清单顺序取这次的一幅，取到就马上开始解码并立即 runApp 呈现；
  // 从快捷入口冷启动则跳过开屏画作直达（人工决策见 toolbox/express/express_page.dart 的 _openIdentity），这次也不轮换画作。
  final paintings = await PaintingLibrary.open(
    bundle: rootBundle,
    memory: File(path.join(support.path, 'splash_painting.json')),
    temporary: Directory(path.join(temporary.path, 'paintings')),
    publish: publishPicture,
  );
  final limitedSplash = launched == null && paintings.limitedSplashEnabled ? activeLimitedSplash() : null;
  final painting = launched == null && limitedSplash == null ? paintings.next() : null;
  final view = WidgetsBinding.instance.platformDispatcher.views.first;
  final splashScreenSize = view.physicalSize / view.devicePixelRatio;
  final splashImage = limitedSplash != null
      ? dynamicSplashPosterImage(limitedSplash, splashScreenSize, view.devicePixelRatio)
      : painting == null
          ? null
          : paintingSplashImage(painting, splashScreenSize, view.devicePixelRatio);
  if (splashImage != null) {
    final stream = splashImage.resolve(ImageConfiguration.empty);
    late final ImageStreamListener decoded;
    decoded = ImageStreamListener((_, _) => stream.removeListener(decoded), onError: (Object error, StackTrace? stack) {
      stream.removeListener(decoded);
      campusLog('[Painting] action=decode errorType=${error.runtimeType}\n$stack');
    });
    stream.addListener(decoded);
  }
  final splashed = (limitedSplash != null || painting != null) && splashImage != null;
  final splashGone = ValueNotifier(!splashed);
  final splashReveal = ValueNotifier<double>(splashed ? 0.0 : 1.0);
  final releaseGlassHold = holdCampusGlassMeasurement();
  final settled = _waitForInteractiveSettle(splashGone);
  unawaited(settled.whenComplete(releaseGlassHold));
  Future<Duration>? firstFrame;
  var attemptCount = 0;

  Future<Widget> runPhaseB() => runBootstrapAttempt((scope) async {
    final attempt = attemptCount++;
    if (campusIsOhos && attempt > 0) {
      foregroundClaim = foregroundClaim.onError((_, _) => claimAccountStore());
    }
    // 阶段 B（后台全并行引导 + 失败清理作用域）：在开屏画作已上屏的同时，并行打开日志、账号库、安全存储会话、显示与教务配置，零串行瀑布；
    // 主要可失败的异步加载都在挂载全局监听（campusLog、watchDeveloperMode、AppHooks、通知订阅）之前完成，
    // 已知初始化失败路径由 BootstrapScope 按依赖逆序清理本轮已获取的资源与监听（共享单实例 SQLite 连接由进程级所有权接管，不盲关），
    // 确保用户点击「重试」时观察者、定时器与后台回调不重复累积；成功后的进程级关闭职责仍归应用生命周期。
    // iOS 上 sqflite 默认把库放在 Documents，那里开放给「文件」App 放导出的文件（会话 Cookie 在账号库里，不能露出去）：库改放应用支持目录的 databases。
    if (Platform.isIOS) await databaseFactory.setDatabasesPath(path.join(support.path, 'databases'));
    final deviceOnly = (campusIsIos || campusIsOhos) ? Directory(path.join(support.path, 'device_only')) : support;
    final databasesPath = attempt == 0 && androidDatabasesPath != null ? androidDatabasesPath : getDatabasesPath();
    // AccountStore(reclaim: true) 为进程级单实例 SQLite 连接（人工决策见 local/account_store.dart），失败重试时不关闭共享连接，由下次 open 接管复用。
    final storeOpen = attempt == 0 && androidStoreOpen != null
        ? androidStoreOpen
        : foregroundClaim.then((_) => AccountStore.open(reclaim: true));
    // 诊断包上传走同一个自建中转（人工决策见 domain/diagnostic_upload.dart）；没配中转时为空，开发者选项里不出现上传。
    // 登录着应用账号时传完紧接着认领到账号下（application/account_diagnostics.dart 包一层）；应用账号在后面才建好，认领只在用户点了上传以后才读它。
    late final AppAccounts? appAccounts;
    // 联网偏好（人工决策见 domain/network_policy.dart 的 11-16 22:24:59 那条）在下面并行打开；诊断包认领只在用户点了上传以后才读它。
    late final NetworkPreference network;
    bool networkOnline() => network.online;
    // 自建中转：地址与签名请求的传输只建一份，下面各个造法共用（没配中转时为空，见 app_services.dart 的 RelayWiring）；
    // 签名请求的出口策略按联网偏好拒掉仅本机时不许的服务，发请求时才问它（那时联网偏好早已打开）。
    final relay = relayWiring(allows: (service) => network.allows(service));
    final diagnostics = diagnosticsOf(relay, () => appAccounts, online: networkOnline);
    final logsOpen = scope.track(
      externalFuture.then((external) => DiagnosticLog.open(
        directory: Directory(path.join((external ?? deviceOnly).path, 'logs')),
        exports: Directory(path.join(temporary.path, 'diagnostics_export')),
        publish: publishDiagnosticArchive,
        uploader: diagnostics,
      )),
      (logs) => logs.flush(settle: true),
    );
    final developerOpen = scope.track(
      DeveloperSettings.open(File(path.join(deviceOnly.path, 'developer.json'))),
      (developer) => developer.dispose(),
    );
    final legalOpen = LegalNoticeMemory.open(File(path.join(support.path, 'legal_notice.json')));
    final schoolsOpen = scope.track(
      storeOpen.then((store) async {
        final legal = await legalOpen;
        return openEduSchools(
          support,
          store,
          developer: await developerOpen,
          distributionBase: relay?.base,
          canDownload: () => legal.agreedRevision != null,
          canRefresh: () => legal.agreedRevision != null && network.allows(NetworkService.eduPlugins),
        );
      }),
      (schools) => schools.dispose(),
    );
    // 衬线等要下载的字体（人工决策见 domain/font_pack.dart）：文件在应用支持目录的 font_packs（排除备份）；选着的在显示设置打开时核对并注册，
    // 升级上来还没下的等同意协议与政策之后自动下回来（见下面 ensureFontPack）；没配中转时下不了。
    final fontPacks = FontPackLibrary(directory: Directory(path.join(support.path, 'font_packs')), source: switch (relay) {
      final relay? => RelayFontPackSource(relay.base),
      null => null,
    });
    // DisplaySettings.dispose() 只撤销自身 Notifier 与字体包监听，不盲关进程级单实例 display_settings.db 连接，重试时可无缝接管。
    final displayOpen = scope.track(
      DisplaySettings.open(wallpaperDirectory: Directory(path.join(support.path, 'display', 'wallpaper')), fontPacks: fontPacks),
      (display) => display.dispose(),
    );
    final networkOpen = FileNetworkModeMemory.open(File(path.join(support.path, 'network_mode.json')), legacy: File(path.join(support.path, 'leisure.json')));
    // 今天页侧栏的常用与最近（人工决策见 page/side_drawer.dart）：设备级，只存本机。
    final quickOpen = FileQuickNavMemory.open(File(path.join(support.path, 'quick_nav.json')));
    final healthOpen = scope.track(appHealthOf(support, relay), (health) => health.dispose());
    final notesOpen = scope.track(developerNotes(support, relay), (notes) => notes?.dispose());

    await Future.wait<Object?>([logsOpen, developerOpen, storeOpen, displayOpen, glassLoad, glassInit, databasesPath, networkOpen, legalOpen, quickOpen, schoolsOpen, healthOpen, notesOpen]);
    final logs = await logsOpen;
    final developer = await developerOpen, store = await storeOpen, display = await displayOpen;
    final socialDirectory = await databasesPath, legal = await legalOpen;
    final health = await healthOpen, notes = await notesOpen;
    network = NetworkPreference(memory: await networkOpen);
    scope.register(network.dispose);
    final quickNav = QuickNav(memory: await quickOpen);
    scope.register(quickNav.dispose);

    final schools = await schoolsOpen;
    final session = AppSession(AccountGateway(store: store, credentials: SecureCredentialStore(), adaptersFactory: () => eduAdaptersOf(schools), schoolBindingGuard: schools.withSchoolBinding));
    scope.register(session.dispose);
    final reminders = CampusReminders(gateway: session.gateway, port: NotificationReminders());
    final widgetPort = HomeWidgetPublisher();
    final widgets = CampusWidgets(gateway: session.gateway, port: widgetPort);
    // 私信（人工决策见 social/social_service.dart）：每个应用账号一份，库在数据库目录（旧版的 social.db 与 social 文件夹，见 social/social_spaces.dart）；
    // 挂账号用应用账号的设备密钥签名，中转说账号不在了让应用账号马上核一次。
    final social = SocialService(
      spaces: SocialSpaces(vault: SecureIdentityVault(), directory: socialDirectory),
      accountKeys: relay?.accountKeys ?? SecureAppAccountVault(),
      transport: relay?.transportFor(NetworkService.social),
      accountGone: () => unawaited(appAccounts?.check(force: true)),
      polling: true,
      interactionBusy: campusInteractionActive,
    );
    scope.register(social.dispose);
    // 面对面私信（蓝牙，人工决策见 social/nearby_service.dart）：设备级，身份在私信的安全存储命名空间（nearby 一项），库是 social 文件夹里的 nearby.db（同私信排除备份）；
    // 蓝牙插件只在面对面页打开时才创建，这里只造服务、不碰蓝牙。
    final nearby = NearbyService(radio: BleNearbyRadio(), vault: SecureIdentityVault(), openStore: () async {
      final folder = Directory(path.join(socialDirectory, SocialSpaces.accountFolder));
      await folder.create(recursive: true);
      return SocialStore.open(path.join(folder.path, 'nearby.db'));
    });
    scope.register(nearby.dispose);
    appAccounts = appAccountsOf(relay, onDeleted: (account) {
      unawaited(social.forgetAccount(account));
      unawaited(nearby.forgetAccount(account.accountId));
    });
    if (appAccounts case final accounts?) scope.register(accounts.dispose);
    // 仅本机时（联网偏好）解锁只认公开与下架、不联网，灰度与节日抽签不按等级加权、不问点名（11-16 起取代娱乐与积分的开关，见 domain/leisure.dart）。
    final challenges = challengesOf(relay, appAccounts);
    // 第二批：灰度配置、应用内更新、节日、时长券、前台账号库占用与本机账号会话全部并发打开（restore 只读本机 SQLite 与凭据，挂载主应用前定下账号代次）。
    final rolloutsOpen = scope.track(
      rolloutsOf(support, relay, appAccounts, challenges, online: networkOnline),
      (rollouts) => rollouts.dispose(),
    );
    final updatesOpen = scope.track(
      rolloutsOpen.then((rollouts) => appUpdates(support, relay, rollouts)),
      (updates) => updates?.dispose(),
    );
    final festivalsOpen = scope.track(
      festivalsOf(support, relay, appAccounts, online: networkOnline),
      (festivals) => festivals.dispose(),
    );
    final passesOpen = passesOf(support, relay, appAccounts, online: networkOnline);
    final sessionRestore = session.restore().catchError((Object error, StackTrace stack) {
      campusLog('[AppSession] action=restore errorType=${error.runtimeType}\n$stack');
    });
    await Future.wait<Object?>([rolloutsOpen, updatesOpen, festivalsOpen, passesOpen, sessionRestore, foregroundClaim]);
    final rollouts = await rolloutsOpen, updates = await updatesOpen, festivals = await festivalsOpen, passes = await passesOpen;
    final foregroundClaimed = await foregroundClaim;

    // 提交阶段（零 await）：全部本机存储与服务已就绪，一次性接通全局日志、开发者监听、生命周期钩子与后台对账。
    final previousLog = campusLog;
    scope.register(() => campusLog = previousLog);
    campusLog = logs.tee(rawConsole, scrubConsole: kReleaseMode);
    for (final line in earlyLogs) {
      logs.record(line);
    }
    final stopDeveloperWatch = watchDeveloperMode(developer, logs, environment: appEnvironment);
    scope.register(stopDeveloperWatch);
    // 选壁纸走系统照片选择器：不申请存储权限，只拿到用户选中的那一张（API 36 起插件默认如此，更低版本须显式打开）。
    final picker = ImagePickerPlatform.instance;
    if (picker is ImagePickerAndroid) picker.useAndroidPhotoPicker = true;
    // 玻璃显示自检只在安卓上截图（iOS 是系统组件与固定磨砂档），人工决策见 theme/campus_glass_tier.dart 的 11-16 那条。
    if (!campusIos) campusGlassProbe = CampusGlassGuard.probe;
    final unlocks = unlocksOf(relay, rollouts, appAccounts, accountOn: networkOnline);
    final playground = PlaygroundStore.inSupportDirectory();
    // 删除数据清本机的游乐场记录与记着的等级（服务器上的由 Leisure 经挑战与积分先删，仅本机时只删本机）；联网偏好变了、删了数据，解锁都重新判定。
    final leisure = Leisure(deleteRemote: challenges?.deleteData, signedIn: () => network.online && (challenges?.signedIn ?? false), clearLocal: () async {
      await playground.clear();
      await rollouts.forgetLevel();
    });
    scope.register(leisure.dispose);
    if (unlocks != null) {
      leisure.addListener(unlocks.reconsider);
      network.addListener(unlocks.reconsider);
      scope.register(() {
        leisure.removeListener(unlocks.reconsider);
        network.removeListener(unlocks.reconsider);
      });
    }
    // 自动同步（人工决策见 domain/auto_sync.dart）：设备级，经账号门面跟着当前账号；后台任务的入口与时机在 app_background_sync.dart。
    final backgroundTasks = BackgroundTaskScheduler(WorkmanagerSyncScheduler(autoSyncDispatcher));
    final autoSync = AutoSync(gateway: session.gateway, generation: () => session.generation, scheduler: backgroundTasks, notices: SyncNotifications());
    // 点了同步结果通知进同步记录（人工决策见 domain/sync_record.dart）：冷启动由通知拉起时取一次，开着或在后台时点了经流交来；
    // 都等会话恢复好、先回首页再推入（同快捷入口，见 app_shell.dart 的 _AccountAppState._onShortcut）。
    void openNotification(String? payload) {
      if (payload == syncRecordsPayload) notificationRoute.value = '/academic/records';
      if (payload == animeUpdatesPayload) notificationRoute.value = '/toolbox/cinema/anime';
    }
    final notificationSubscription = campusNotificationTaps.stream.listen(openNotification);
    scope.register(notificationSubscription.cancel);
    // 打扰时机（人工决策见 application/app_moments.dart）：上下课的安静期按当前账号本机今天的课算，只读本地。
    final moments = AppMoments(notes: notes, festivals: festivals, autoSync: autoSync, updates: updates, timetable: () => campusTimetableToday(session.gateway, signedIn: session.loggedIn));
    scope.register(moments.dispose);
    final manga = bindMangaMaintenance(support, network, backgroundTasks, foregroundClaimed);
    final anime = bindAnimeMaintenance(
      support, network, backgroundTasks, foregroundClaimed, features: rollouts,
      timetable: moments.timetable, accounts: appAccounts,
    );
    scope.register(foregroundClaimed.detachAnime);
    final services = AppServices(animeMaintenance: anime, mangaMaintenance: manga, display: display, reminders: reminders, social: social, nearby: nearby, updates: updates, legal: legal, developer: developer, logs: logs, paintings: paintings, shortcuts: shortcuts, shortcutsCache: Directory(path.join(temporary.path, 'shortcuts')), notes: notes, festivals: festivals, appAccounts: appAccounts, diagnostics: diagnostics, challenges: challenges, unlocks: unlocks, playground: playground, leisure: leisure, moments: moments, autoSync: autoSync, health: health, network: network, features: rollouts, passes: passes, quickNav: quickNav, schools: schools);
    final app = SuperXdApp(session: session, services: services, launch: launched, splashGone: splashGone, splashReveal: splashReveal);
    // 各功能在同意协议与政策之后、回到前台时做什么，统一挂在生命周期钩子上（见 app_lifecycle.dart）。
    final hooks = AppHooks(agreed: legal.agreed, policy: network, settled: settled);
    scope.register(hooks.dispose);
    // 私信跟着当前应用账号；打开失败只影响私信（状态 failed），不影响应用。已开启私信的会立即联网收取，所以等用户同意协议与政策之后再打开。
    watchSocial(social, appAccounts, hooks, network: network);
    watchNearby(nearby, appAccounts);
    // 选着字体包而本机没有（升级上来原先就选着衬线的）：同意之后下回来，装好界面就换过去；失败下次启动再试。
    hooks.afterAgreed('FontPacks', display.ensureFontPack, service: NetworkService.fontPack);
    watchLocalSchedule(session, hooks, reminders: reminders, widgets: widgets);
    watchWidgetTheme(display, widgetPort);
    if (updates != null) watchAppUpdates(updates, hooks);
    if (schools.plugins?.distribution case final distribution?) watchEduDistribution(distribution, hooks);
    watchMoments(moments, hooks, notes: notes, festivals: festivals, appAccounts: appAccounts);
    watchAutoSync(session, autoSync, hooks, foregroundClaimed, mangaSupport: support);
    if (appAccounts != null) watchAppAccounts(appAccounts, hooks);
    watchRollouts(rollouts, hooks);
    watchAppHealth(health, hooks);
    if (unlocks != null) watchUnlocks(unlocks, hooks);
    hooks.afterSettled('PlaygroundWarm', () => playground.ready.then<void>((_) {}));

    scope.commit();
    earlyLogs.clear();
    for (final at in fatalBefore) {
      unawaited(health.markFatal(at));
    }
    for (final at in exitsBefore) {
      unawaited(health.markExit(at));
    }
    markFatal = (at) => unawaited(health.markFatal(at));
    markExit = (at) => unawaited(health.markExit(at));
    unawaited(recordExitReasons(marker: File(path.join(support.path, 'last_exit_seen')), read: readExitReasons, onAbnormal: (at) => markExit(at)));
    // iOS 与 HarmonyOS 默认把应用数据带进云备份与换机迁移：与安卓 data_extraction_rules.xml 排除的同一批在这里标记排除；iOS 钥匙串见 DeviceOnlyData.swift，鸿蒙备份规则见 ohos/.../backup_config.json。
    // [人工决策-2026-12-04 19:57:41] 整个 edu_plugins 目录排除出备份与换机迁移，会话快照留在账号库。
    if (campusIsIos || campusIsOhos) {
      unawaited(excludeFromBackup(
        folders: [
          for (final folder in ['toolbox', 'backgroundDownloaderTaskRecords', 'backgroundDownloaderResumeData', 'backgroundDownloaderDatabase', 'font_packs', 'edu_plugins']) Directory(path.join(support.path, folder)),
          Directory(path.join(support.path, 'toolbox', 'anime')),
          deviceOnly,
          Directory(path.join(socialDirectory, SocialSpaces.accountFolder)),
        ],
        files: [
          File(path.join(socialDirectory, SocialSpaces.legacyDatabase)),
          File(path.join(socialDirectory, '${SocialSpaces.legacyDatabase}-wal')),
          File(path.join(socialDirectory, '${SocialSpaces.legacyDatabase}-shm')),
        ],
      ));
    }
    unawaited(campusNotificationLaunch().then(openNotification).catchError((Object error, StackTrace stack) => campusLog('[Notifications] action=launch errorType=${error.runtimeType}\n$stack')));
    // 首帧上屏：健康回报的启动档按这段时长记（只记档位次数，人工决策见 domain/app_health.dart 的 11-17 那条）。
    final recordedFirstFrame = firstFrame ?? WidgetsBinding.instance.waitUntilFirstFrameRasterized.then((_) => launch.elapsed);
    unawaited(recordedFirstFrame.then((elapsed) {
      if (campusDiagnostics) campusLog('[App] action=first_frame ms=${elapsed.inMilliseconds}');
      return health.markLaunch(elapsed);
    }));
    // 低电量（iOS）与省电模式（安卓）时装饰动效停下，先要一次当前状态（见 theme/native_glass.dart 的 nativeLowPower）。
    unawaited(watchNativeLowPower());
    unawaited(checkLegalNotice(legal));
    return app;
  });

  if (splashed) {
    final initialApp = runPhaseB()..ignore();
    runApp(SplashBootstrap(
      painting: painting,
      limitedSplash: limitedSplash,
      image: splashImage,
      appReady: initialApp,
      onRetry: runPhaseB,
      onRevealProgress: (value) => splashReveal.value = value,
      onGone: () {
        splashReveal.value = 1.0;
        splashGone.value = true;
      },
    ));
    firstFrame = WidgetsBinding.instance.waitUntilFirstFrameRasterized.then((_) => launch.elapsed);
  } else {
    runApp(_DirectBootstrap(loadApp: runPhaseB, onStarted: () {
      firstFrame ??= WidgetsBinding.instance.waitUntilFirstFrameRasterized.then((_) => launch.elapsed);
    }));
  }
}

enum BootstrapPhase { initializing, ready, failed }

// 启动尝试的资源清理作用域（覆盖已知初始化失败与重试路径）：跟踪本轮已获取的服务与监听；
// 若提交前失败，按依赖逆序清理已就绪项并接住并发批中晚于失败才解析的 Future，避免重试时累积重复监听、定时器或服务实例。
class BootstrapScope {
  final _cleanups = <Future<void> Function()>[];
  bool _committed = false;
  bool _rolledBack = false;

  void register(FutureOr<void> Function() cleanup) {
    if (_committed) return;
    if (_rolledBack) {
      unawaited(Future.sync(cleanup).catchError(_logCleanupError));
      return;
    }
    _cleanups.add(() => Future.sync(cleanup));
  }

  Future<T> track<T>(Future<T> future, FutureOr<void> Function(T value) release) {
    return future.then((value) {
      if (_rolledBack) {
        unawaited(Future.sync(() => release(value)).catchError(_logCleanupError));
      } else if (!_committed) {
        _cleanups.add(() => Future.sync(() => release(value)));
      }
      return value;
    });
  }

  void commit() {
    _committed = true;
    _cleanups.clear();
  }

  Future<void> rollback() async {
    if (_committed || _rolledBack) return;
    _rolledBack = true;
    final tasks = _cleanups.reversed.toList(growable: false);
    _cleanups.clear();
    for (final cleanup in tasks) {
      try {
        await cleanup();
      } catch (error, stack) {
        _logCleanupError(error, stack);
      }
    }
  }

  static void _logCleanupError(Object error, StackTrace stack) {
    campusLog('[App] action=bootstrap_cleanup errorType=${error.runtimeType}\n$stack');
  }
}

Future<T> runBootstrapAttempt<T>(Future<T> Function(BootstrapScope scope) body) async {
  final scope = BootstrapScope();
  try {
    return await body(scope);
  } catch (_) {
    await scope.rollback();
    rethrow;
  }
}

// 冷启动零等待外壳：明确区分 initializing / ready / failed 三态；
// 阶段 A 取到开屏画作后立即出首帧露出天空（大幅压缩纯白屏），在天空先在、画作与签名尚未起笔的 ~150–250ms 静默窗内把就绪主应用提前挂进离屏槽位
// （最长等 420ms 兜底），随后同步启动画作浮起与 S–D 一笔手写（全程零构建抢帧），写完仅停 120ms 即以 380ms easeOutCubic 溶解；
// 若初始化超时仍处于 initializing，开屏保持可见不露出空占位；若进入 failed 则切换为可重试的恢复界面。
class SplashBootstrap extends StatefulWidget {
  const SplashBootstrap({
    super.key,
    this.painting,
    this.limitedSplash,
    required this.image,
    required this.appReady,
    required this.onGone,
    this.onRevealProgress,
    this.onRetry,
    this.shown,
  }) : assert(painting != null || limitedSplash != null);
  final Painting? painting;
  final LimitedSplash? limitedSplash;
  final ImageProvider image;
  final Future<Widget> appReady;
  final VoidCallback onGone;
  final ValueChanged<double>? onRevealProgress;
  final Future<Widget> Function()? onRetry;
  final Future<void>? shown;

  @override
  State<SplashBootstrap> createState() => _SplashBootstrapState();
}

class _SplashBootstrapState extends State<SplashBootstrap> {
  static const _premountWaitCap = Duration(milliseconds: 420);
  BootstrapPhase _phase = BootstrapPhase.initializing;
  Widget? _app;
  int _attempt = 0;
  bool _firstFrameShown = false;
  bool _animationStarted = false;
  bool _mountAllowed = false;
  bool _splashGone = false;
  Timer? _startCapTimer;
  final _shown = Completer<void>();
  final _ready = Completer<void>();

  @override
  void initState() {
    super.initState();
    // 防止阶段 B 在首帧挂载 PaintingSplash 之前极速失败时，_ready.completeError 因尚无监听而被 Dart 视作未捕获异常；
    // PaintingSplash 挂载后仍会经 ready.then(onError) 收到该失败并立即退场进入恢复界面。
    _ready.future.ignore();
    (widget.shown ?? WidgetsBinding.instance.waitUntilFirstFrameRasterized).then((_) {
      if (!mounted) return;
      _firstFrameShown = true;
      if (_phase != BootstrapPhase.initializing) {
        _mountAndStartAnimation();
      } else {
        // 正常设备阶段 B 在首帧后 ~150ms 即完成，等它静默预挂好主应用再起笔；超时兜底防止极慢设备滞留空天空。
        _startCapTimer = Timer(_premountWaitCap, _startAnimation);
      }
    });
    _observeLoad(widget.appReady);
  }

  void _observeLoad(Future<Widget> future) {
    final attempt = ++_attempt;
    future.then((app) {
      if (!mounted || attempt != _attempt) return;
      _app = app;
      _phase = BootstrapPhase.ready;
      if (!_ready.isCompleted) _ready.complete();
      if (_firstFrameShown && !_animationStarted) {
        // 首帧天空已上屏且尚未起笔：立即挂载到离屏槽位，待本次离屏构建落完后再起笔，彻底消除 S 与 D 尾段卡顿。
        _mountAndStartAnimation();
      } else if (_mountAllowed || _splashGone) {
        setState(() {});
      }
    }, onError: (Object error, StackTrace stack) {
      if (!mounted || attempt != _attempt) return;
      campusLog('[App] action=bootstrap errorType=${error.runtimeType}\n$stack');
      setState(() {
        _phase = BootstrapPhase.failed;
        _mountAllowed = true;
      });
      if (!_ready.isCompleted) _ready.completeError(error, stack);
      _startAnimation();
    });
  }

  void _retry() {
    final reload = widget.onRetry;
    if (reload == null || _phase != BootstrapPhase.failed || !mounted) return;
    setState(() => _phase = BootstrapPhase.initializing);
    _observeLoad(reload());
  }

  void _mountAndStartAnimation() {
    if (!mounted) return;
    _startCapTimer?.cancel();
    _startCapTimer = null;
    if (!_mountAllowed) {
      setState(() => _mountAllowed = true);
    }
    if (_animationStarted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _startAnimation());
  }

  void _startAnimation() {
    _startCapTimer?.cancel();
    _startCapTimer = null;
    if (_animationStarted || !mounted) return;
    _animationStarted = true;
    if (!_shown.isCompleted) _shown.complete();
  }

  void _onReadyToMountChild() {
    if (_mountAllowed || !mounted) return;
    setState(() => _mountAllowed = true);
  }

  void _handleGone() {
    if (mounted && !_splashGone) {
      setState(() => _splashGone = true);
    }
    widget.onGone();
  }

  @override
  void dispose() {
    _startCapTimer?.cancel();
    super.dispose();
  }

  Widget _buildChild() => switch (_phase) {
    BootstrapPhase.ready when (_mountAllowed || _splashGone) && _app != null => _app!,
    BootstrapPhase.failed => _BootstrapRecoveryApp(onRetry: widget.onRetry == null ? null : _retry),
    BootstrapPhase.initializing when _splashGone => const _BootstrapLoadingApp(),
    _ => const SizedBox.shrink(),
  };

  @override
  Widget build(BuildContext context) {
    if (widget.limitedSplash case final limited?) {
      return DynamicSplash(
        splash: limited,
        poster: widget.image,
        ready: _ready.future,
        shown: _shown.future,
        onGone: _handleGone,
        onRevealProgress: widget.onRevealProgress,
        onReadyToMountChild: _onReadyToMountChild,
        waitForReadyOnTap: true,
        startWriteAfter: const Duration(milliseconds: 120),
        child: _buildChild(),
      );
    }
    return PaintingSplash(
      painting: widget.painting!,
      image: widget.image,
      ready: _ready.future,
      shown: _shown.future,
      onGone: _handleGone,
      onRevealProgress: widget.onRevealProgress,
      onReadyToMountChild: _onReadyToMountChild,
      waitForReadyOnTap: true,
      // 天空先在期间已预挂主应用，随后 40ms 起笔、1600ms 书写、仅停 120ms 即溶解（会话已在挂载前恢复，无需 450ms settle）。
      startWriteAfter: const Duration(milliseconds: 40),
      minimumDelay: const Duration(milliseconds: 1760),
      settleDelay: Duration.zero,
      child: _buildChild(),
    );
  }
}

class _DirectBootstrap extends StatefulWidget {
  const _DirectBootstrap({required this.loadApp, required this.onStarted});
  final Future<Widget> Function() loadApp;
  final VoidCallback onStarted;

  @override
  State<_DirectBootstrap> createState() => _DirectBootstrapState();
}

class _DirectBootstrapState extends State<_DirectBootstrap> {
  BootstrapPhase _phase = BootstrapPhase.initializing;
  Widget? _app;
  int _attempt = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final attempt = ++_attempt;
    widget.loadApp().then((app) {
      if (!mounted || attempt != _attempt) return;
      widget.onStarted();
      setState(() {
        _app = app;
        _phase = BootstrapPhase.ready;
      });
    }, onError: (Object error, StackTrace stack) {
      if (!mounted || attempt != _attempt) return;
      campusLog('[App] action=bootstrap errorType=${error.runtimeType}\n$stack');
      setState(() => _phase = BootstrapPhase.failed);
    });
  }

  @override
  Widget build(BuildContext context) => switch (_phase) {
    BootstrapPhase.ready when _app != null => _app!,
    BootstrapPhase.failed => _BootstrapRecoveryApp(onRetry: () {
      setState(() => _phase = BootstrapPhase.initializing);
      _load();
    }),
    _ => const _BootstrapLoadingApp(),
  };
}

class _BootstrapLoadingApp extends StatelessWidget {
  const _BootstrapLoadingApp();

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: campusTheme(),
    home: const Scaffold(body: Center(child: CampusLoading(label: '正在准备'))),
  );
}

class _BootstrapRecoveryApp extends StatelessWidget {
  const _BootstrapRecoveryApp({this.onRetry});
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: campusTheme(),
    home: Scaffold(
      body: SafeArea(
        child: CampusLoadError(
          message: '启动遇到问题，请重试',
          onRetry: onRetry ?? () {},
        ),
      ),
    ),
  );
}

Future<void> _waitForInteractiveSettle(ValueNotifier<bool> splashGone) async {
  if (!splashGone.value) {
    final gone = Completer<void>();
    void listener() {
      if (!splashGone.value || gone.isCompleted) return;
      splashGone.removeListener(listener);
      gone.complete();
    }
    splashGone.addListener(listener);
    await gone.future;
  }
  await Future<void>.delayed(const Duration(milliseconds: 600));
}
