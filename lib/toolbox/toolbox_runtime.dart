import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/course_occurrence.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_widget.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/pass.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/toolbox/download/channel_file_publisher.dart';
import 'package:superxd/toolbox/download/background_transfer.dart';
import 'package:superxd/toolbox/download/http_transfer.dart';
import 'package:superxd/toolbox/download/ohos_transfer.dart';
import 'package:superxd/toolbox/download/toolbox_download_manager.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_module.dart';
import 'package:superxd/toolbox/toolbox_resource_manager.dart';
import 'package:superxd/toolbox/toolbox_store.dart';

// 把作品分享给好友：百宝箱不感知私信，由组合根注入（为空时不显示分享入口）。
typedef ToolboxVideoShare = Future<void> Function(BuildContext context, VideoShare video);

// 本应用课表今天的课（学习通签到按它推断正在上的课）：百宝箱不依赖教务相关的层，由组合根注入只读回调；只在本机比对课名，不发给任何人。
typedef ToolboxTimetable = Future<CampusTimetable> Function();

// 扫码：相机页面在 page 层，百宝箱不依赖它，由组合根注入。
// hint 是取景页的提示语，accept 返回非空表示不认这个内容（原地提示），认下就把原文交回来；取消返回空。
// 给了 then 时认下的码不交回（返回空），扫码页直接换成 then 的页面（只走一次转场，返回回到扫码前那一页；扫码洗浴用）。
typedef ToolboxQrScan = Future<String?> Function(BuildContext context, String hint, String? Function(String raw) accept, {Widget Function(String raw)? then});

// 取一张图（相册或相机）：取图与缓存副本清理在 page 层，百宝箱不依赖它，由组合根注入。
// 返回压缩后的副本路径与 discard（删掉这次取图留在缓存里的副本），用完必须调用 discard；取消返回空。
typedef ToolboxImagePick = Future<({String path, Future<void> Function() discard})?> Function({
  required ImageSource source,
  required double maxSide,
  required int quality,
});

// 从相册一次选多张（最多 limit 张），清理规矩同 ToolboxImagePick；一张没选返回空。
typedef ToolboxImagesPick = Future<({List<String> paths, Future<void> Function() discard})?> Function({
  required double maxSide,
  required int quality,
  required int limit,
});

// 连续扫码：取景页一直开着，每认下一个新码就交给 onCode，until 完成后自动关上；status 是取景页上的进度文字。
// 用户按返回提前关掉时，返回的 Future 完成。
typedef ToolboxQrWatch =
    Future<void> Function(
      BuildContext context, {
      required String hint,
      required String? Function(String raw) accept,
      required void Function(String raw) onCode,
      required Future<void> until,
      required ValueListenable<String?> status,
    });

// 把工具登记的一个快捷入口放到桌面（同支付宝付款码页的「添加到桌面」）：由组合根注入（系统不支持或测试时为空，页面不显示这个按钮）。
// 桌面弹窗请用户确认；桌面不支持时返回 false。
typedef ToolboxShortcutPin = Future<bool> Function(String toolId, String shortcutId);

// 取电影院的片源规则包（自建中转下发、验签通过的载荷字节）：验签在 device 层，百宝箱不依赖它，由组合根注入（没配中转时为空，电影院只用本机缓存）。
typedef ToolboxSignedFetch = Future<Uint8List> Function();

// 工具注册表：组合根传入（见 toolbox_catalog.dart），框架只按 ToolboxModule 认工具，不认识任何工具的类型。
typedef ToolboxCatalog = List<ToolboxModule> Function(ToolboxRuntime runtime);

class ToolboxRuntime with WidgetsBindingObserver {
  ToolboxRuntime({
    required this.catalog,
    this.resourceSpecifications = const {},
    this.shareVideo,
    this.shareCard,
    this.mangaWidget,
    this.mangaOAuthCallback,
    this.mangaFilePicker,
    this.mangaChallengeBridge,
    this.network,
    this.scanQrCode,
    this.watchQrCode,
    this.pickImage,
    this.pickImages,
    this.relayUrl,
    this.campusTimetable,
    this.pinShortcut,
    this.cinemaRules,
    this.cinemaModePrefStore,
    this.openAnimeGatewayWorkspace,
    this.displayOrientation,
    this.openMangaWorkspace,
    this.versionCode,
    this.passes,
    this.features,
  });
  ToolboxRuntime.testing({
    required this.catalog,
    required ToolboxStore store,
    required ToolboxDownloadManager downloads,
    this.shareVideo,
    this.shareCard,
    this.mangaWidget,
    this.mangaOAuthCallback,
    this.mangaFilePicker,
    this.mangaChallengeBridge,
    this.network,
    this.scanQrCode,
    this.watchQrCode,
    this.pickImage,
    this.pickImages,
    this.campusTimetable,
    this.pinShortcut,
    this.cinemaRules,
    this.cinemaModePrefStore,
    this.openAnimeGatewayWorkspace,
    this.displayOrientation,
    this.openMangaWorkspace,
    this.versionCode,
    this.passes,
    this.features,
    // 外部已经打开好的服务（测试直接给实例）：runtime 只代为转交，不负责关闭。
    Map<String, ToolboxService>? services,
    // 给了目录时按注册表的 openService 真的打开服务（测清除后重开、打开失败重试）。
    Directory? base,
  }) : resourceSpecifications = downloads.resources.specifications,
       relayUrl = null {
    _base = base;
    _external.addAll(services ?? const <String, ToolboxService>{});
    _store = store;
    _downloads = downloads;
    _isInitialized = true;
    _initialization = SynchronousFuture<void>(null);
  }
  final Map<String, ToolboxResource> resourceSpecifications;
  final ToolboxVideoShare? shareVideo;
  final Future<void> Function(BuildContext context, ShareCard card)? shareCard;
  final MangaWidgetPort? mangaWidget;
  final MangaOAuthCallbackPort? mangaOAuthCallback;
  final MangaFilePickerPort? mangaFilePicker;
  final MangaChallengeBridgePort? mangaChallengeBridge;
  final NetworkPolicy? network;
  final ToolboxQrScan? scanQrCode;
  final ToolboxQrWatch? watchQrCode;
  final ToolboxImagePick? pickImage;
  final ToolboxImagesPick? pickImages;
  // 为空时（测试、只装了百宝箱的入口）当没有本应用课表。
  final ToolboxTimetable? campusTimetable;
  final ToolboxShortcutPin? pinShortcut;
  final ToolboxSignedFetch? cinemaRules;
  // 启动分流和动漫工作区独立于普通影院服务，直达动漫无需取片源规则。
  final CinemaModePrefStore? cinemaModePrefStore;
  // 普通入口和快捷入口各借用一个句柄，嗅探、弹幕和清理共用工作区的联网策略与生命周期。
  final AnimeWorkspaceFactory? openAnimeGatewayWorkspace;
  final DisplayOrientationPort? displayOrientation;
  final MangaWorkspaceFactory? openMangaWorkspace;
  // 本机安装的构建号（规则包的最低客户端按它比）；为空（测试）当 0。
  final Future<int> Function()? versionCode;
  // 积分时长券（人工决策见 domain/pass.dart）：要用积分换时长的工具（电影院）按它拦；为空（没配中转、测试）都不拦。
  final PassAccess? passes;
  // 功能开关（domain/feature_flags.dart 登记）：工具里灰度中的一部分（如电影院的解析）按它问；为空（没配中转、测试）当都关。
  final FeatureGate? features;
  final ToolboxCatalog catalog;
  // 顶层工具；子模块挂在各自的 children 下（规则见 ToolboxModule）。
  late final List<ToolboxModule> modules = catalog(this);

  // 按 id 找注册表里的一个模块（含子模块），没有返回空。
  ToolboxModule? module(String id) => toolboxTree(modules).where((module) => module.id == id).firstOrNull;

  // 自建中转（私信与学习通代签共用）的地址，只从构建参数来；没配时为空，用到它的工具自己退化。
  final Uri? relayUrl;

  // 每个工具自己负责打开、关闭与清除自己的服务：框架只提供目录与公共能力，打开函数登记在注册表，
  // 工具页面首次使用时经 service 取用（打开一次后缓存到应用退出，或清除数据时关掉）。
  final _external = <String, ToolboxService>{};
  final _resolved = <String, ToolboxService>{};
  final _opened = <String, Future<ToolboxService>>{};
  Directory? _base;
  ToolboxStore? _store;
  ToolboxDownloadManager? _downloads;
  Future<void>? _initialization;
  bool _isInitialized = false;
  bool get isInitialized => _isInitialized;
  ToolboxStore get store => _store!;
  ToolboxDownloadManager get downloads => _downloads!;

  Future<ToolboxService> _service(String id) => _opened.putIfAbsent(id, () {
    final opener = module(id)?.openService;
    if (opener == null) throw const ToolboxException('这个工具的服务还没有配置');
    if (_base == null) throw const ToolboxException('百宝箱还没有准备好，稍后再试');
    // 打开失败不留在缓存里，页面上点「重试」才能真的再打开一次。
    return opener(ToolboxServiceContext(base: _base!, store: store, downloads: downloads, relayUrl: relayUrl)).then((resolved) {
      if (_opened.containsKey(id)) _resolved[id] = resolved;
      return resolved;
    }, onError: (Object error, StackTrace stack) {
      _opened.remove(id);
      _resolved.remove(id);
      Error.throwWithStackTrace(error, stack);
    });
  });

  // 已打开或外部注入的服务直接同步取用（首帧直出，不等微任务）；还没打开时返回空。
  T? peekService<T extends ToolboxService>(String id) => (_external[id] ?? _resolved[id]) as T?;

  // 按模块注册表的可选声明（preload == true）在闲时准备服务；宿主无需认识具体工具类型。
  Future<void> preparePreloadModules() async {
    await initialize();
    for (final item in toolboxTree(modules)) {
      if (!item.preload || item.openService == null) continue;
      await service<ToolboxService>(item.id);
    }
  }

  // 汇总已就绪模块声明的字形预热样本（ToolboxWarmable），避免外壳直接读取模块内部数据结构。
  Iterable<String> warmTextSamples() sync* {
    final seen = <String>{};
    for (final entry in [..._external.entries, ..._resolved.entries]) {
      if (!seen.add(entry.key)) continue;
      final value = entry.value;
      if (value case final ToolboxWarmable warmable) yield* warmable.warmTextSamples;
    }
  }

  // 取一个工具的服务：注册表里没登记 openService 或还没初始化完成时抛错。
  // 已就绪或测试注入的服务同步可得（SynchronousFuture）：await 它不占事件循环一轮，widget 测试里裸 await 普通 Future 会挂死，页面也能首帧直出。
  Future<T> service<T extends ToolboxService>(String id) {
    final ready = _external[id] ?? _resolved[id];
    if (ready != null) return SynchronousFuture<T>(ready as T);
    return _service(id).then((service) => service as T);
  }

  // 清除一个工具在本机的全部数据：服务自己清库与凭据并关闭，框架再撤掉它的同意记录（按工具 id 记）。
  // 清完从缓存里拿掉，下次打开工具时重新打开一份空的服务。父模块（生活）清的是它下面每个有数据的子模块。
  Future<void> clearData(String id) async {
    final found = module(id);
    for (final each in found == null ? [id] : toolboxClearable(found).map((module) => module.id)) {
      await _clearOne(each);
    }
  }

  Future<void> _clearOne(String id) async {
    final service = await this.service<ToolboxService>(id);
    // 拿掉缓存的那份打开过程（上面刚等完），不再等它。
    unawaited(_opened.remove(id));
    _resolved.remove(id);
    _external.remove(id);
    await service.clearData();
    await store.revokeConsent(id);
  }

  // [人工决策-2026-09-27 20:12:08] 百宝箱免教务登录，设备级任务独立于账号；不读取教务凭据，切账号不销毁下载。
  Future<void> initialize() {
    if (_isInitialized) return SynchronousFuture<void>(null);
    return _initialization ??= _initialize().catchError((
      Object error,
      StackTrace stack,
    ) {
      campusLog(
        '[Toolbox] action=initialize errorType=${error.runtimeType}\n$stack',
      );
      _initialization = null;
      Error.throwWithStackTrace(error, stack);
    });
  }

  Future<void> _initialize() async {
    final base = Directory(
      path.join((await getApplicationSupportDirectory()).path, 'toolbox'),
    );
    await base.create(recursive: true);
    _base = base;
    final store = await ToolboxStore.open(path.join(base.path, 'toolbox.db'));
    final resources = ToolboxResourceManager(
      directory: Directory(path.join(base.path, 'resources')),
      store: store,
      specifications: resourceSpecifications,
    );
    final directory = Directory(path.join(base.path, 'downloads'));
    final downloads = ToolboxDownloadManager(
      store: store,
      // 鸿蒙任务交给系统，只有 iOS 自签包在本进程下载。
      transfer: campusIsOhos ? OhosTransfer() : campusUsesInProcessDownload ? HttpTransfer(directory.path) : BackgroundTransfer(directory.path),
      publisher: ChannelFilePublisher(),
      directory: directory,
      resources: resources,
    );
    downloads.foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    try {
      await downloads.initialize();
    } catch (error, stack) {
      await downloads.close();
      await store.close();
      Error.throwWithStackTrace(error, stack);
    }
    _store = store;
    _downloads = downloads;
    _isInitialized = true;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final manager = _downloads;
    if (manager == null) return;
    manager.foreground = state == AppLifecycleState.resumed;
    if (manager.foreground) {
      manager.resume().catchError((Object error, StackTrace stack) {
        campusLog(
          '[Toolbox] action=resume errorType=${error.runtimeType}\n$stack',
        );
      });
    }
  }

  Future<void> close() async {
    WidgetsBinding.instance.removeObserver(this);
    await _downloads?.close();
    await _store?.close();
    // 只关自己打开的服务；外部注入的（测试）由注入方关闭。
    _resolved.clear();
    for (final pending in _opened.values) {
      try {
        await (await pending).close();
      } catch (error, stack) {
        campusLog('[Toolbox] action=service_close errorType=${error.runtimeType}\n$stack');
      }
    }
  }
}
