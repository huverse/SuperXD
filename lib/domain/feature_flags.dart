// 功能开关登记（[人工决策-2026-11-16 17:05:21] 灰度改「混合判定」，规则见 rollout.dart 文件头）：要灰度的功能、逻辑或界面在这里登记一项，
// 代码只经登记的开关问 Rollouts.isOn 与 Rollouts.param，不散落字符串。id 发出后不改（公共配置与服务器的点名都按它认）；
// fallback 是配置里没写这个开关时的值（新功能一般关，要逐步关停的老功能开）。全量或下线后删掉这一项、代码里的判断与配置里的同名开关。
class FeatureFlag {
  const FeatureFlag(this.id, {required this.fallback});
  final String id;
  final bool fallback;
}

// 页面与百宝箱问开关的端口（application 的 Rollouts 实现，组合根经 AppServices.features 注入）：配置、点名或等级变了 changes 发一次。
abstract interface class FeatureGate {
  bool isOn(FeatureFlag flag);
  Stream<void> get changes;
}

// [人工决策-2026-11-23 22:09:09] 电影院、生活与住理生活全量（用户要求「解禁所有灰度测试功能」，选「配置放到 100%」，没选「代码里删掉开关」）：
// 灰度配置里这三个开关写 100%，代码与 fallback 不动，开关留作远程急停（住理碰真钱与私有接口，出事改配置一小时内关掉）；
// 稳定一两个版本后照上面的规矩删掉这三项、代码里的判断与配置里的同名开关。电影院的解析不在内（用户选「继续关着」，见 cinemaParseFlag）。
// [人工决策-2026-11-27 13:14:15] 照上一条删掉 toolbox.cinema、toolbox.life、toolbox.life.zhuli（用户选「现在删代码」，没选「再等几天数据」：
// 41–44 四个版本全量下没用到急停，用户量小、再等也攒不出能说明问题的数据）。电影院、生活与住理生活从此不经开关、一直显示。
// 私有灰度配置里的三项先留着：44 及以前的版本 fallback 是关，配置里没了就会藏起这三个工具，等它们都低于最低可用版本再删。
// 生活下面以后的子模块碰真钱的，照 11-22 那条仍各自登记开关、先点名给开发者测（框架照旧按 ToolboxModule.flag 判）。

// [人工决策-2026-12-21 22:34:00] 百宝箱四项原默认关闭的功能开关（电影院 › 解析、生活 › 胖乖生活、实验室 › 手写文档、漫画）全部改为默认开启（fallback: true），
// 无中转配置或离线时直接可用，仍保留 FeatureFlag 与 FeatureGate 接线作为中转远程急停入口（配置写 0% 即可收回）。

// [人工决策-2026-11-20 22:39:37] 电影院的「解析」（播放页地址交给云解析）原默认关（规则包第 4 版拿掉云解析源，直链照样能播）；
// 2026-12-21 起改为默认开启（保留开关作为远程急停）。
const cinemaParseFlag = FeatureFlag('toolbox.cinema.parse', fallback: true);

// [人工决策-2026-12-23 19:05:06] D11 动漫模式和快捷入口共用开关，开发期默认关闭。
// [人工决策-2026-12-24 12:35:32] 动漫模式默认开启，保留远程急停开关。首次进入电影院仍显示普通模式。
// [人工决策-2026-12-25 14:43:12] 发版前将动漫模式重新设为默认隐藏（fallback: false，保留代码与远程点名开关），
// 电影院对外仅展示普通模式，待后续体验打磨成熟后再向普通用户开放。
const animeFlag = FeatureFlag('toolbox.cinema.anime', fallback: false);

// [人工决策-2026-11-22 18:46:09] 百宝箱的「生活」与它的子模块两层灰度（用户选「两层灰度，先给你测」，没选「生活直接上、子模块灰度」「都直接全量」）：
// 生活的开关 toolbox.life 与每个子模块自己的开关（住理生活是 toolbox.life.zhuli，随子模块登记）都默认关，先在灰度配置里点名给开发者测再放量；
// 子模块会动真钱（充值、买券、洗浴扣费），不随版本直接发给所有人。生活下面一个看得见的子模块都没有时，生活本身也不出现（toolboxVisible）。
// 11-27 这两个开关随全量删掉（见上面 11-27 那条），子模块各自登记开关的规矩不变。

// [人工决策-2026-11-27 23:34:29] 胖乖生活（生活的第二个子模块，碰真钱：洗衣机、吹风机下单付款，饮水机扣水卡）照 11-27 13:14:15 那条的最后一句登记自己的开关：
// 默认关，先在中转点名给开发者测，再看要不要放量（用户 11-27 晚确认照上一轮）。人工决策的其余部分见 toolbox/life/pangguai/pangguai_service.dart 文件头。
// [人工决策-2026-11-28 17:01:02] 随 1.0.0-alpha.45 分批放量（用户定的起点、每隔几小时加多少与上限，写在私有灰度配置的 stages 里，不进公开仓库）：
// 用户知情真实付款、付完开机、取水扣费与易盾弹窗还没在真机上走过，iOS 原生部分只有 CI 编译；fallback 不改，出事改配置收回、不用发版。
// [人工决策-2026-11-30 18:08:40] 用户要求「胖乖生活全量解禁放开，然后发版」：私有灰度配置改为 100%，取代上一条分批放量；保留开关作为远程收回入口。
// 2026-12-21 起 fallback 改为 true（无配置或离线也默认开启，保留远程收回入口）。
const pangguaiFlag = FeatureFlag('toolbox.life.pangguai', fallback: true);

// [人工决策-2026-12-08 23:24:52] 百宝箱新增灰度工具「手写文档」（对接自建 Panache 开源手写渲染服务）：
// 用户三项均选推荐——① 原生 SuperXD 界面调用 Panache HTTP API（不内嵌 WebView、不复制 AGPL 代码）；
// ② 默认服务地址与令牌在构建期经 --dart-define 注入（SUPERXD_PANACHE_URL / SUPERXD_PANACHE_TOKEN，不进公开仓库），模块设置允许用户自填服务器覆盖；
// ③ 登记灰度开关（2026-12-21 起改为默认开启，保留远程收回入口）。
// [人工决策-2026-12-09 16:42:00] 百宝箱新增「实验室」（id lab）父模块专门收纳测试性功能，并将「手写文档」迁入其子模块（lab.panache，路由 /toolbox/lab/panache）：
// 照「生活」父模块最佳实践，实验室本身不挂独立开关（由框架 toolboxVisible 自动判定：至少有一个可见实验子模块才显示），
// 实验子模块各自登记开关（手写文档由未发布的 toolbox.panache 统一为 toolbox.lab.panache，与子模块 id 及 toolboxUnlockId 口径一致）。
const panacheFlag = FeatureFlag('toolbox.lab.panache', fallback: true);

// [人工决策-2026-12-18 17:20:23] 1A 漫画是百宝箱的设备级独立工具，免教务登录；2026-12-21 起改为默认开启（保留开关作为远程急停）。
const mangaFlag = FeatureFlag('toolbox.manga', fallback: true);

const featureFlags = <FeatureFlag>[cinemaParseFlag, pangguaiFlag, panacheFlag, mangaFlag, animeFlag];
