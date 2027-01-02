import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_http.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_page.dart';
import 'package:superxd/toolbox/leave/leave_models.dart';
import 'package:superxd/toolbox/leave/leave_page.dart';
import 'package:superxd/toolbox/leave/leave_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_shared_list_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_shell_page.dart';
import 'package:superxd/toolbox/cinema/cinema_shell.dart';
import 'package:superxd/toolbox/cinema/cinema_search_section.dart';
import 'package:superxd/toolbox/cinema/cinema_service.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_service.dart';
import 'package:superxd/toolbox/express/express_page.dart';
import 'package:superxd/toolbox/express/express_service.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_page.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_service.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_page.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_service.dart';
import 'package:superxd/toolbox/lab/panache/panache_page.dart';
import 'package:superxd/toolbox/lab/panache/panache_service.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_shared_list_page.dart';
import 'package:superxd/toolbox/short_video/short_video_page.dart';
import 'package:superxd/toolbox/short_video/short_video_service.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_module.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

// [人工决策-2026-09-27 20:12:08] 轻量逻辑随应用发布，只有重型纯资源按需；解析器无大资源，不显示假下载。
// [人工决策-2026-10-09 20:32:45] 工具只在这一处登记（名称、图标、页面、资源与自己的服务），工具 id 全处统一：
// 路由、服务与同意记录都用同一个 id；增删工具不改组合根。用户选定「收拢」。
List<ToolboxModule> toolboxCatalog(ToolboxRuntime runtime) => [
  ToolboxModule(
    id: ShortVideoService.serviceId,
    name: '视频解析',
    icon: CampusIcons.video,
    resource: runtime.resourceSpecifications[ShortVideoService.serviceId],
    builder: (context) => ShortVideoPage(runtime: runtime),
    openService: ShortVideoService.open,
    preload: true,
    clearedData: '下载记录、解析历史与来源设置',
    // [人工决策-2026-10-10 16:22:46] 好友分享的卡片经注册表的 openShared 找工具打开，组合根不再直接认识短视频页；用户选定「走注册表」。
    // 好友分享的作品：带着链接直接开始解析（首次使用来源仍先征得本人同意）。
    openShared: (card) => card is VideoShare ? ShortVideoPage(runtime: runtime, initialInput: card.sourceUrl, autoParse: true) : null,
  ),
  ToolboxModule(
    id: ChaoxingService.serviceId,
    name: '学习通签到',
    icon: CampusIcons.success,
    builder: (context) => ChaoxingPage(runtime: runtime),
    openService: ChaoxingService.open,
    clearedData: '学习通账号、密码、收藏位置与设置（再用要重新登录）',
  ),
  ToolboxModule(
    id: LeaveService.serviceId,
    name: '学习通请假',
    icon: CampusIcons.leave,
    builder: (context) => LeavePage(
      runtime: runtime,
      readChaoxingSession: () => _readLocalChaoxingSession(runtime),
    ),
    openService: LeaveService.open,
    clearedData: '超星 OA 登录凭据、学籍缓存、默认参数与提交记录',
  ),
  // [人工决策-2026-10-19 23:35:59] 新增快递工具（拼多多身份码与快递查询）：用户选定照做并接受公开仓库接入私有接口的风险、
  // 由移交 SDK 源码改造进 lib/toolbox/express（不原样引入）、复用项目已有 http 与 pretty_qr_code 只补 webview_flutter 与 barcode_widget。
  ToolboxModule(
    id: ExpressService.serviceId,
    name: '快递',
    icon: CampusIcons.parcel,
    builder: (context) => ExpressPage(runtime: runtime),
    openService: ExpressService.open,
    clearedData: '拼多多登录会话与设置（再用要重新登录）',
    // 取件身份码天天用、要快：长按应用图标或桌面快捷方式直达全屏身份码，返回是快递首页（人工决策见 express_page.dart 的 _openIdentity）。
    shortcuts: [
      ToolboxShortcut(id: ExpressPage.identityShortcut, label: '取件身份码', icon: CampusIcons.qrCode, builder: (context) => ExpressPage(runtime: runtime, openIdentity: true)),
    ],
  ),
  // 电影院（人工决策见 cinema/cinema_service.dart 文件头）。
  ToolboxModule(
    id: CinemaService.serviceId,
    name: '电影院',
    icon: CampusIcons.cinema,
    builder: (context) => CinemaShell(runtime: runtime),
    openShared: (card) {
      if (!(runtime.features?.isOn(animeFlag) ?? animeFlag.fallback)) return null;
      return switch (card) {
        AnimeWatchListShare() => AnimeSharedListPage(runtime: runtime, card: card),
        AnimeSyncPlayShare() => AnimeShellPage(runtime: runtime, invitation: card),
        _ => null,
      };
    },
    openService: (context) => CinemaService.open(
      context,
      feed: switch (runtime.cinemaRules) {
        final fetch? => CinemaRulesFeed(fetch: fetch, versionCode: runtime.versionCode ?? () async => 0),
        null => null,
      },
      relay: runtime.relayUrl,
    ),
    clearedData: '片源规则与看过的记录',
    // [人工决策-2026-12-23 19:05:06] D1 动漫模式直达由电影院登记，不占用找片分段。
    shortcuts: [
      ToolboxShortcut(
        id: 'anime',
        label: '动漫模式',
        icon: CampusIcons.episodes,
        flag: animeFlag,
        builder: (context) => CinemaShell(runtime: runtime, initialMode: CinemaMode.anime),
      ),
    ],
    // 首页里的几段（子模块，人工决策见 cinema_page.dart 的 _sections）：共用电影院的服务与数据，不各自登记服务与快捷入口。
    children: [
      ToolboxModule(id: CinemaSearchSection.sectionId, name: '找片', icon: CampusIcons.search, builder: (context) => const CinemaSearchSection()),
    ],
  ),
  ToolboxModule(
    id: MangaService.serviceId,
    name: '漫画',
    icon: CampusIcons.manga,
    flag: mangaFlag,
    // 进入页面后再读自身路由。pageBuilder 的 context 仍属于上一级。
    builder: (_) => Builder(
      builder: (context) {
        final extra = GoRouter.maybeOf(context) == null ? null : GoRouterState.of(context).extra;
        return MangaPage(runtime: runtime, resumeReading: extra == 'nav.manga', target: MangaBookTarget.fromExtra(extra));
      },
    ),
    openShared: (card) => card is MangaReadingListShare ? MangaSharedListPage(runtime: runtime, card: card) : null,
    openService: (context) => MangaService.open(
      context,
      runtime.openMangaWorkspace,
      challengeBridge: runtime.mangaChallengeBridge,
      filePicker: runtime.mangaFilePicker,
    ),
    // 长文案：清除前列明凭据、文件和记录的范围。
    clearedData: '漫画文件副本、封面、远端图源与凭据、扩展和仓库、图源偏好与密钥、私有离线下载、缓存、书架、分类、笔记、阅读与追踪记录、追踪授权与私有备份、WebDAV 凭据与加密密钥、续读卡片内容、待审项目和设置（请先保管恢复码）。外部目录仅解除绑定，保留所有原件',
  ),
  // 生活（11-22 两层灰度、11-27 删掉开关，人工决策见 domain/feature_flags.dart）：校园生活服务的子模块列表，页面由框架列出（规则见 toolbox_module.dart）；
  // 一个看得见的子模块都没有时不出现。子模块在 lib/toolbox/life 下，各自登记在这里的 children。
  ToolboxModule(
    id: 'life',
    name: '生活',
    icon: CampusIcons.life,
    children: [
      // 住理生活（人工决策见 life/zhuli/zhuli_service.dart 文件头）。
      ToolboxModule(
        id: ZhuliService.serviceId,
        name: '住理生活',
        icon: CampusIcons.coupon,
        builder: (context) => ZhuliPage(runtime: runtime),
        openService: ZhuliService.open,
        clearedData: '住理账号与密码、常用设备与最近使用（再用要重新登录）',
        shortcuts: [
          ToolboxShortcut(id: ZhuliPage.scanShortcut, label: '扫码洗浴', icon: CampusIcons.bath, builder: (context) => ZhuliPage(runtime: runtime, scanOnOpen: true)),
        ],
      ),
      // 胖乖生活（人工决策见 life/pangguai/pangguai_service.dart 文件头；碰真钱，默认开并保留远程收回入口，见 domain/feature_flags.dart）。
      ToolboxModule(
        id: PangguaiService.serviceId,
        name: '胖乖生活',
        icon: CampusIcons.washer,
        builder: (context) => PangguaiPage(runtime: runtime),
        openService: PangguaiService.open,
        clearedData: '胖乖账号的登录凭据与最近使用（再用要重新登录）',
        flag: pangguaiFlag,
      ),
    ],
  ),
  // 实验室（[人工决策-2026-12-09 16:42:00] 见 domain/feature_flags.dart）：专门收纳百宝箱测试性功能的子模块列表，页面由框架列出（规则见 toolbox_module.dart）；
  // 本身不设开关，一个看得见的实验子模块都没有时自动隐藏。子模块在 lib/toolbox/lab 下，同层互不依赖，各自登记在这里的 children。
  ToolboxModule(
    id: 'lab',
    name: '实验室',
    icon: CampusIcons.lab,
    children: [
      // 手写文档（Panache，人工决策见 domain/feature_flags.dart 与 toolbox/lab/panache/panache_service.dart；默认开，保留远程收回入口）。
      ToolboxModule(
        id: PanacheService.serviceId,
        name: '手写文档',
        icon: CampusIcons.handwriting,
        builder: (context) => PanachePage(runtime: runtime),
        openService: PanacheService.open,
        clearedData: '自定义服务配置、令牌、草稿与参数预设',
        flag: panacheFlag,
      ),
    ],
  ),
];

Future<LeaveLocalChaoxingSession?> _readLocalChaoxingSession(ToolboxRuntime runtime) async {
  try {
    final chaoxing = await runtime.service<ChaoxingService>(ChaoxingService.serviceId);
    final records = await chaoxing.accounts.list();
    final own = records.where((record) => !record.isOtherUser).toList();
    if (own.isEmpty) return null;
    final primary = own.where((record) => !record.sessionExpired).firstOrNull ?? own.first;
    final rawCookies = await chaoxing.accounts.vault.readCookies(primary.phoneNumber);
    final encryptedPassword = await chaoxing.accounts.vault.readPassword(primary.phoneNumber) ?? '';
    final session = rawCookies == null ? const <String, String>{} : ChaoxingCookieJar(session: rawCookies).session;
    final cookieHeader = session.entries.map((entry) => '${entry.key}=${entry.value}').join('; ');
    final uid = primary.uid > 0 ? '${primary.uid}' : (primary.puid > 0 ? '${primary.puid}' : '');
    if (cookieHeader.isEmpty && primary.name.isEmpty && encryptedPassword.isEmpty) return null;
    return (
      cookies: cookieHeader,
      uid: uid,
      name: primary.name,
      phoneNumber: primary.phoneNumber,
      encryptedPassword: encryptedPassword,
    );
  } catch (_) {
    return null;
  }
}
