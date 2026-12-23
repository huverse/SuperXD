import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as path;
import 'package:synchronized/synchronized.dart';

import 'package:superxd/application/quick_nav.dart';
import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/local/edu_plugin_store.dart';
import 'package:superxd/local/edu_distribution_storage.dart';
import 'package:superxd/device/edu_distribution_source.dart';
import 'package:superxd/edu/edu_plugin_package.dart';
import 'package:superxd/edu/script_adapter.dart';
import 'package:superxd/edu/edu_adapters.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/application/account_diagnostics.dart';
import 'package:superxd/application/app_accounts.dart';
import 'package:superxd/application/app_health.dart';
import 'package:superxd/application/app_moments.dart';
import 'package:superxd/application/app_updates.dart';
import 'package:superxd/application/auto_sync.dart';
import 'package:superxd/application/campus_reminders.dart';
import 'package:superxd/application/challenges.dart';
import 'package:superxd/application/developer_notes.dart';
import 'package:superxd/application/festivals.dart';
import 'package:superxd/application/leisure.dart';
import 'package:superxd/application/network_preference.dart';
import 'package:superxd/application/rollouts.dart';
import 'package:superxd/application/passes.dart';
import 'package:superxd/application/unlocks.dart';
import 'package:superxd/device/app_installer_channel.dart';
import 'package:superxd/device/app_package_files.dart';
import 'package:superxd/device/diagnostic_device.dart';
import 'package:superxd/device/relay_diagnostic_upload.dart';
import 'package:superxd/device/relay_note_feed.dart';
import 'package:superxd/device/relay_release_feed.dart';
import 'package:superxd/device/relay_app_health.dart';
import 'package:superxd/device/relay_rollout_feed.dart';
import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/app_account.dart';
import 'package:superxd/domain/app_shortcut.dart';
import 'package:superxd/domain/challenge.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/painting.dart';
import 'package:superxd/domain/pass.dart';
import 'package:superxd/domain/rollout.dart';
import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/local/edu_school_memory.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/domain/unlock.dart';
import 'package:superxd/local/app_update_memory.dart';
import 'package:superxd/local/developer_note_memory.dart';
import 'package:superxd/local/developer_settings.dart';
import 'package:superxd/local/diagnostic_log.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/local/festival_memory.dart';
import 'package:superxd/local/legal_notice_memory.dart';
import 'package:superxd/local/app_health_memory.dart';
import 'package:superxd/local/rollout_memory.dart';
import 'package:superxd/page/festival/festival_catalog.dart';
import 'package:superxd/playground/playground_store.dart';
import 'package:superxd/relay/app_account_vault.dart';
import 'package:superxd/relay/relay_app_account.dart';
import 'package:superxd/relay/relay_challenge_client.dart';
import 'package:superxd/relay/relay_client.dart';
import 'package:superxd/relay/relay_diagnostic_account.dart';
import 'package:superxd/relay/relay_egress.dart';
import 'package:superxd/relay/relay_flag_target_client.dart';
import 'package:superxd/relay/relay_reward_client.dart';
import 'package:superxd/relay/relay_unlock_client.dart';
import 'package:superxd/social/nearby_service.dart';
import 'package:superxd/social/social_service.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';
import 'package:superxd/local/pass_memory.dart';
import 'package:superxd/relay/relay_pass_client.dart';

// 组合根造好的设备级服务（[人工决策-2026-11-16 17:26:21] 组合根改应用模块，用户选定架构推荐方案）：打包成一份交给应用外壳、账号应用与路由，
// 新功能只在这里加一个字段，不再在 SuperXdApp、账号应用与 buildRouter 三处各加一个参数。为空的表示这项没有（没配中转、测试没给），页面照各自的规则藏起入口。
class AppServices {
  const AppServices({this.display, this.toolbox, this.mangaMaintenance, this.animeMaintenance, this.playground, this.reminders, this.social, this.nearby, this.updates, this.legal, this.developer, this.logs, this.paintings, this.shortcuts, this.shortcutsCache, this.notes, this.festivals, this.appAccounts, this.diagnostics, this.challenges, this.unlocks, this.leisure, this.moments, this.autoSync, this.health, this.network, this.features, this.passes, this.quickNav, this.schools});
  // 显示设置；为空时用一份只在内存里的。
  final DisplaySettings? display;
  // 百宝箱运行时；为空时外壳按注册表自己建。
  final ToolboxRuntime? toolbox;
  // 由应用外壳提供百宝箱的唯一工作区，后台转交前台时按需借用。
  final MangaMaintenanceBinding? mangaMaintenance;
  final AnimeMaintenanceBinding? animeMaintenance;
  // 游乐场的本机记录（切换账号保留）；为空时用应用支持目录里的那份。
  final PlaygroundStore? playground;
  final CampusReminders? reminders;
  // 私信服务，切换账号不重建；为空时私信入口显示未配置。
  final SocialService? social;
  // 面对面私信（蓝牙，人工决策见 social/nearby_service.dart）：不要中转，设备级；为空时消息页没有「面对面」。
  final NearbyService? nearby;
  // 应用内更新；为空时关于页不显示检查更新、也不弹更新。
  final AppUpdates? updates;
  // 协议与政策看过哪一版；为空时不做更新提示。
  final LegalNoticeMemory? legal;
  // 开发者模式与本机日志；为空时关于页不能开启开发者模式。
  final DeveloperSettings? developer;
  final DiagnosticLog? logs;
  // 开屏画作；为空时关于页不显示「开屏画作」。
  final PaintingGallery? paintings;
  // 常用功能的快捷入口（系统端口，接线见 app_shortcuts.dart）；为空时不发布入口、页面不显示「添加到桌面」。
  final AppShortcutPort? shortcuts;
  // 快捷入口图标 PNG 的磁盘缓存目录（临时目录 shortcuts）；为空时现画。
  final Directory? shortcutsCache;
  // 开发者的话；为空时应用账号页不显示这一行。
  final DeveloperNotes? notes;
  // 节日；为空时不播节日动画、应用账号页没有「我的红包」。
  final Festivals? festivals;
  final AppAccounts? appAccounts;
  final AccountDiagnostics? diagnostics;
  final Challenges? challenges;
  final UnlockAccess? unlocks;
  // 游乐场与积分的删除数据（人工决策见 domain/leisure.dart）；为空时应用账号页没有「删除游乐场与积分」这一组。
  final Leisure? leisure;
  // 打扰时机（人工决策见 application/app_moments.dart）；为空时节日动画、新信都不出现。
  final AppMoments? moments;
  // 自动同步；为空时「同步范围」里没有自动同步入口，也不会有课表冲突的打扰时机。
  final AutoSync? autoSync;
  // 分批更新的健康回报与新版本反馈（人工决策见 domain/app_health.dart）。
  final AppHealth? health;
  // 联网偏好（仅本机或联网，人工决策见 domain/network_policy.dart 的 11-16 22:24:59 那条）；测试里为空当联网。
  final NetworkPreference? network;
  // 功能开关（application 的 Rollouts，人工决策见 domain/rollout.dart）；为空时（测试）按各开关的 fallback 判定。
  final FeatureGate? features;
  // 积分时长券（人工决策见 domain/pass.dart；预接好、不启用）；没配中转时为空，要换时长的服务都不拦。
  final PassAccess? passes;
  // 今天页侧栏的常用与最近（人工决策见 page/side_drawer.dart）；为空时（测试）今天页没有侧栏。
  final QuickNav? quickNav;
  // 学校注册表（设备级配置，P2）：启动时加载后交给账号门面与登录页。
  final EduSchools? schools;
  EduPlugins? get eduPlugins => schools?.plugins;
}

typedef AnimeMaintenanceBinding = ({
  Future<AnimeMaintenancePreferences> Function() load,
  Future<void> Function(AnimeMaintenancePreferences preferences) save,
  Future<void> Function() cleared,
});

typedef MangaMaintenanceBinding = ({
  void Function(Future<MangaWorkspacePort> Function() open) register,
  Future<void> Function(MangaMaintenancePreferences preferences) changed,
});

// 随包附带的教务目录快照：直接读资源字节，不再为判断单个文件在不在而解析整份 AssetManifest。
Future<Uint8List?>? _bundledEduCatalog;
Future<Uint8List?> _readBundledEduCatalog() => _bundledEduCatalog ??= () async {
  try {
    final data = await rootBundle.load('assets/edu/catalog.json');
    return Uint8List.fromList(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
  } on FlutterError {
    return null;
  }
}();

// 前台和无界面后台共用：本机配置先加载，账号网关才可同步按绑定造适配。

Future<EduSchools> openEduSchools(
  Directory support,
  AccountStore accounts, {
  DeveloperSettings? developer,
  int? appBuild,
  bool headless = false,
  String? distributionBase,
  bool Function()? canRefresh,
  bool Function()? canDownload,
}) async {
  final settings =
      developer ??
      await DeveloperSettings.open(
        File(path.join(campusIsIos ? path.join(support.path, 'device_only') : support.path, 'developer.json')),
      );
  final lock = Lock();
  final build = appBuild ?? int.parse((await PackageInfo.fromPlatform()).buildNumber);
  final feed = RelayEduDistribution(eduDistributionLocations(distributionBase));
  final directory = Directory(path.join(support.path, 'edu_plugins'));
  final storage = FileEduDistribution(
    Directory(path.join(directory.path, 'distribution')),
    readSnapshot: _readBundledEduCatalog,
  );
  final distribution = EduDistribution(
    source: feed,
    storage: storage,
    appBuild: build,
    readStored: (bytes) => readEduPluginPackage(bytes, appBuild: 0x7fffffffffffffff),
    canRefresh: canRefresh ?? () => false,
    canDownload: canDownload ?? () => false,
  );
  final plugins = EduPlugins(
    distribution: distribution,
    storage: FileEduPluginStorage(directory),
    read: (bytes) => readEduPluginPackage(bytes, appBuild: build),
    bindingCount: accounts.bindingCountForAdapter,
    developerMode: () => settings.enabled,
    mutationLock: lock,
    checkPackage: (plugin) async {
      final school =
          plugin.manifest.schools.firstOrNull ??
          SchoolProfile(
            id: 'check',
            name: '契约自检',
            adapterId: plugin.manifest.id,
            origin: plugin.manifest.json['addressExample'] as String,
          );
      final adapter = ScriptAdapter(school: school, plugin: plugin);
      try {
        await adapter.check();
      } finally {
        adapter.dispose();
      }
    },
  );
  await plugins.load();
  for (final stored in await storage.retainedSchools(await accounts.boundCatalogSchools(), prune: !headless)) {
    distribution.retained[stored.profile.id] = stored;
  }
  final memory = await FileEduSchoolMemory.open(File(path.join(support.path, 'edu_schools.json')));
  final schools = EduSchools(
    memory: memory,
    builtins: const [builtinKingoSchool],
    bindingCount: accounts.bindingCountForSchool,
    mutationLock: lock,
    plugins: plugins,
  );
  await schools.load();
  plugins.addListener(schools.pluginsChanged);
  settings.addListener(plugins.developerModeChanged);
  plugins.onDispose = () {
    settings.removeListener(plugins.developerModeChanged);
    feed.close();
  };
  return schools;
}

EduAdapters eduAdaptersOf(EduSchools schools, {DateTime? deadline}) => EduAdapters(
  schools: schools.profiles,
  knownSchools: [
    for (final entry in schools.schools) entry.profile,
    for (final plugin in schools.plugins?.installed ?? const <InstalledEduPlugin>[])
      for (final school in plugin.package.manifest.schools) school,
  ],
  factories: {
    if (schools.plugins case final plugins?)
      for (final plugin in plugins.usable)
        plugin.package.manifest.id: (school) {
          final id = plugin.package.manifest.id;
          final adapter = ScriptAdapter(
            school: school,
            plugin: plugin.package,
            enabled: () {
              final installed = plugins.byId(id);
              if (!plugins.isAvailable(plugin) || installed?.source != plugin.source) return false;
              return !plugin.unreviewed || installed?.package.digest == plugin.package.digest;
            },
            requiresConsent: (interactiveLogin) =>
                !plugins.consented(plugin) ||
                interactiveLogin && plugins.distribution?.pending(id) == EduUpdatePending.consent,
            onLog: (level, message) => plugins.record(id, level, message),
          )..deadline = deadline;
          if (plugin.unreviewed) {
            plugins.configurationChanges.addListener(adapter.cancelRequests);
            adapter.onDispose = () => plugins.configurationChanges.removeListener(adapter.cancelRequests);
          }
          return adapter;
        },
  },
);

// 中转服务地址来自构建参数 SUPERXD_RELAY；未配置或格式不对时私信与应用更新都不可用，不猜默认地址。
String? relayBase() {
  if (relayBaseUrl.isEmpty) return null;
  final uri = Uri.tryParse(relayBaseUrl);
  if (uri == null || !uri.isScheme('http') && !uri.isScheme('https') || uri.host.isEmpty || relayBaseUrl.endsWith('/')) {
    campusLog('[Relay] action=config errorType=INVALID_RELAY_URL');
    return null;
  }
  return relayBaseUrl;
}

// 自建中转的接法：地址给不签名的设备侧客户端（更新清单、开发者的话、灰度配置、健康回报、诊断包上传、字体包），签名请求共用一个传输（一套连接池），
// 应用账号的设备密钥在系统安全存储。组合根启动时算一次交给下面各个造法；组合根接线测试（test/composition_root_test.dart）换成假中转与内存密钥库。
// 出口策略（审查 P2-2，relay/relay_egress.dart）：每个签名客户端拿 transportFor(它属于的联网服务)，联网策略 allows 不许时在本机拒掉、不发出；
// 各服务与钩子里原有的判断照旧（不起无用的请求），合规由出口兜底。用应用账号身份发的点名与诊断包认领归应用账号（仅本机时灰度配置与诊断包上传照旧、只是不带账号）。
class RelayWiring {
  RelayWiring({required this.base, required this.transport, required this.allows, AppAccountVault? accountKeys, this.signals})
      : accountKeys = accountKeys ?? SecureAppAccountVault();
  final String base;
  final RelayTransport transport;
  // 签名传输把回复头里的灰度版本号报到这里，灰度编排从这里听（人工决策见 domain/rollout.dart 的 RolloutSignals）；测试的假中转为空。
  final RolloutSignals? signals;
  // 发请求时才问（联网偏好在启动第一批里才打开，比这份接法晚）。
  final bool Function(NetworkService service) allows;
  final AppAccountVault accountKeys;

  // 某一项联网服务用的签名传输：同一个连接池，套上按这项服务拒绝的出口策略。
  RelayTransport transportFor(NetworkService service) => EgressRelayTransport(transport, service: service, allows: allows);
}

RelayWiring? relayWiring({required bool Function(NetworkService service) allows}) {
  final base = relayBase();
  if (base == null) return null;
  final signals = RolloutSignals();
  return RelayWiring(base: base, transport: HttpRelayTransport(base, signals: signals), allows: allows, signals: signals);
}

// 应用内更新走同一个自建中转，渠道就是构建渠道（appFlavor，如 alpha）；没配中转、不是渠道构建（测试）或认不出架构时不检查更新。
// [人工决策-2026-10-26 22:08:25] iOS 不能在应用里安装（用户选定「检查新版后去下载页」）：按 arm64 取同一份清单，只看版本与更新说明、不要安装包，
// 弹窗里给「去发布页下载」，由用户下载未签名包后自己重新签名安装。
Future<AppUpdates?> appUpdates(Directory support, RelayWiring? relay, Rollouts rollouts) async {
  final base = relay?.base, channel = campusReleaseChannel(appFlavor), abi = campusSupportsInAppPackageInstall ? appAbiName(Abi.current()) : 'arm64-v8a';
  if (base == null || channel == null || abi == null) return null;
  final installed = int.tryParse((await PackageInfo.fromPlatform()).buildNumber);
  if (installed == null) return null;
  return AppUpdates(
    feed: RelayReleaseFeed(base, channel: channel, abi: abi, packages: campusSupportsInAppPackageInstall),
    files: CacheAppPackageFiles(),
    installer: ChannelAppInstaller(),
    memory: await FileAppUpdateMemory.open(File(path.join(support.path, 'app_update.json'))),
    installedVersionCode: installed,
    foreground: () => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    inBatch: rollouts.inUpdateBatch,
  );
}

// 灰度（人工决策见 domain/rollout.dart）：配置走同一个自建中转（没配中转时只用本机存着的，一般为空）；本机随机编号与上次的配置在 rollout.json。
// 分桶主体是当前应用账号的账号号，没登录用本机随机编号；渠道同应用更新（测试与没有渠道的构建记作 development）。
// 分批更新的健康回报与意见（人工决策见 domain/app_health.dart）：本机记录 health.json；没配中转时不发、关于页不给反馈入口。
Future<AppHealth> appHealthOf(Directory support, RelayWiring? relay) async => AppHealth(
  memory: await FileAppHealthMemory.open(File(path.join(support.path, 'health.json'))),
  channel: appFlavor ?? 'development',
  platform: campusRelayPlatform,
  versionCode: int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0,
  client: switch (relay) {
    final relay? => RelayAppHealthClient(relay.base),
    null => null,
  },
);

// 积分等级经挑战与积分的签名请求取（取不到时 Challenges 已记日志，这里按没取到算）。
// 11-16 起（人工决策见 domain/rollout.dart 文件头 11-16 那条）：开关的平台与版本号条件按这台设备判定；登录着应用账号时同一时机问点名（用这个账号的设备密钥签名）。
// 仅本机时（online 为假）不取等级、按 Lv0，也不问点名（记着的照旧用）。
Future<Rollouts> rolloutsOf(Directory support, RelayWiring? relay, AppAccounts? appAccounts, Challenges? challenges, {required bool Function() online}) async {
  final targets = relay == null ? null : RelayFlagTargetClient(vault: relay.accountKeys, transport: relay.transportFor(NetworkService.appAccount));
  return Rollouts(
  memory: await FileRolloutMemory.open(File(path.join(support.path, 'rollout.json'))),
  channel: appFlavor ?? 'development',
  platform: campusRelayPlatform,
  versionCode: int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0,
  targets: switch ((targets, appAccounts)) {
    (final client?, final accounts?) => (etag) async => switch (online() ? accounts.current : null) {
      final account? => client.mine(account, etag: etag),
      null => null,
    },
    _ => null,
  },
  accountId: () => appAccounts?.accountId,
  signals: relay?.signals,
  levelsOn: online,
  level: switch (challenges) {
    final hub? => () async {
      try {
        return (await hub.points()).level;
      } on ChallengeException {
        return null;
      }
    },
    null => null,
  },
  feed: switch (relay) {
    final relay? => RelayRolloutFeed(relay.base),
    null => null,
  },
);
}

// 积分时长券（人工决策见 domain/pass.dart）：清单与自己的券问同一个中转（花积分同解锁，仅本机时不联网）；本机记录在 pass.json，没配中转时为空。
Future<Passes?> passesOf(Directory support, RelayWiring? relay, AppAccounts? appAccounts, {required bool Function() online}) async {
  if (relay == null) return null;
  return Passes(
    memory: await FilePassMemory.open(File(path.join(support.path, 'pass.json'))),
    client: RelayPassClient(vault: relay.accountKeys, transport: relay.transportFor(NetworkService.unlock)),
    account: () => appAccounts?.current,
    accountId: () => appAccounts?.accountId,
    accountGone: appAccounts == null ? null : () => appAccounts.check(force: true),
    online: online,
  );
}

// 解锁（人工决策见服务端 src/modules/unlock/unlock_rules.ts）：清单跟着灰度配置，这个账号能用哪些问同一个中转（应用账号签名）；没配中转时为空，游戏与工具都照常开着。
Unlocks? unlocksOf(RelayWiring? relay, Rollouts rollouts, AppAccounts? appAccounts, {required bool Function() accountOn}) {
  if (relay == null || appAccounts == null) return null;
  return Unlocks(rollouts: rollouts, appAccounts: appAccounts, client: RelayUnlockClient(vault: relay.accountKeys, transport: relay.transportFor(NetworkService.unlock)), accountOn: accountOn);
}

// 开发者的话走同一个自建中转；没配中转时为空，「我的」页不显示这一行。
Future<DeveloperNotes?> developerNotes(Directory support, RelayWiring? relay) async {
  if (relay == null) return null;
  return DeveloperNotes(
    feed: RelayNoteFeed(relay.base),
    memory: await FileDeveloperNoteMemory.open(File(path.join(support.path, 'developer_notes.json'))),
    build: int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0,
  );
}

// 节日（人工决策见 domain/festival.dart）：登记在 page/festival/festival_catalog.dart；没配中转时只播动画、不抽签。
// 抽签用当前应用账号的设备密钥签名（relay/relay_reward_client.dart）；没登录应用账号不抽，中转说账号已不在时让应用账号马上核一次。
// 登录应用账号后补抽在 app_lifecycle.dart 的 watchMoments 里接（同意协议与政策之后才联网）。
// 仅本机时（online 为假，人工决策见 domain/network_policy.dart 的 11-16 22:24:59 那条）不抽签、不领红包，也不按等级加权。
Future<Festivals> festivalsOf(Directory support, RelayWiring? relay, AppAccounts? appAccounts, {required bool Function() online}) async {
  return Festivals(
    occasions: [for (final scene in festivalCatalog) scene.occasion],
    memory: await FileFestivalMemory.open(File(path.join(support.path, 'festival.json'))),
    client: relay == null || appAccounts == null ? null : RelayRewardClient(vault: relay.accountKeys, transport: relay.transportFor(NetworkService.festival)),
    account: () => appAccounts?.current,
    accountGone: () => unawaited(appAccounts?.check(force: true)),
    levelsOn: online,
    online: online,
  );
}

// 诊断包上传（人工决策见 domain/diagnostic_upload.dart）：没配中转时为空；配了就是包着中转上传的 AccountDiagnostics，登录着应用账号时传完认领到账号下，
// 账号页也经它看与删自己认领过的包。
// 仅本机时（online 为假）上传照旧、只是不认领到应用账号下。
AccountDiagnostics? diagnosticsOf(RelayWiring? relay, AppAccounts? Function() appAccounts, {required bool Function() online}) {
  if (relay == null) return null;
  return AccountDiagnostics(
    uploader: RelayDiagnosticUpload(relay.base),
    client: RelayDiagnosticAccountClient(vault: relay.accountKeys, transport: relay.transportFor(NetworkService.appAccount)),
    account: () => online() ? appAccounts()?.current : null,
    accountGone: () => unawaited(appAccounts()?.check(force: true)),
  );
}

// 应用账号（人工决策见 domain/app_account.dart）走同一个自建中转；没配中转时为空，账号页不显示那一组。
// 这台设备一把设备密钥，存在自己的安全存储命名空间（relay/app_account_vault.dart），与私信身份互不关联。
AppAccounts? appAccountsOf(RelayWiring? relay, {void Function(AppAccountRef account)? onDeleted}) {
  if (relay == null) return null;
  return AppAccounts(client: RelayAppAccountClient(vault: relay.accountKeys, transport: relay.transportFor(NetworkService.appAccount), deviceModel: readDeviceModel), onDeleted: onDeleted);
}

// 挑战与积分（人工决策见 playground/challenge/challenge_rules.dart）：同应用账号走自建中转，用那个应用账号的设备密钥签名；
// 没配中转时为空，游乐场不显示「挑战」。
Challenges? challengesOf(RelayWiring? relay, AppAccounts? appAccounts) {
  if (relay == null || appAccounts == null) return null;
  return Challenges(appAccounts: appAccounts, client: RelayChallengeClient(vault: relay.accountKeys, transport: relay.transportFor(NetworkService.challenge)));
}
