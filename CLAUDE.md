# SuperXD 项目索引

这里登记全局结构、命令、跨模块约束及改动流程。只在涉及相应目录时读模块 CLAUDE.md。行为细节以代码和人工决策注释为准，同一事实只写一处。

- [人工决策-2026-09-29 21:40:28] 索引采用仓库内分层 CLAUDE.md（根目录加 lib 各模块），授权 AI 创建，并在每次改动时同步维护。用户全局 CLAUDE.md 仍由 AI 只提建议、由人工修改。
- [人工决策-2026-10-17 13:25:26] 索引按官方与大厂做法重整（用户四项都选推荐）：本文件控制在 200 行内，只放全局原则、命令与流程，具体超时、上限与测试清单下沉到模块文件；application 与学习通各建模块索引；守护测试按最近的 CLAUDE.md 登记；文件条目一两行，写职责、约束与人工决策位置，行为细节以代码为准。
- lib 的各层见下文。子模块另有索引的目录包括 playground/puzzle、toolbox 下的 chaoxing、express、cinema、manga、life/zhuli、life/pangguai 和 lab/panache。
- test/project_structure_test.dart 检查 lib 的每个 Dart 文件在最近的 CLAUDE.md 按文件名登记，未命中时用根文件。索引里的 Dart 和 Kotlin 文件名必须存在。
- 写法：纯文字，只用 # 标题、- 列表与 1. 编号；不写会随提交变化的数字（测试条数、提交号、库版本号），常量写名字或指到定义处。

# 定位

- 校园课表与成绩 Flutter 应用，支持 Android、iOS 和原生鸿蒙测试版。内置山东现代学院 Kingo，自填同协议学校尚未实测，其他适配来自签名目录或开发者模式的本机插件。
- 百宝箱和游乐场自由模式免教务登录。住理生活、胖乖生活含真金支付和设备控制，功能开关及远程急停见 domain/feature_flags.dart。私信只发功能卡片，按应用账号端到端加密中转，面对面模式见 social/nearby_service.dart。
- server/README.md 说明中转、应用账号、分发与运营服务、电影院境外转发 server/edge 及部署约束。教务账号和应用账号各管各的。
- SuperXD Spring 正式发行版（保留原有包名与更新渠道），GPL-3.0，curve_geometry.dart 的许可例外见 README.md。设计见 UITEMP/design_language.md，平台见 docs/ohos.md，签名与贡献见 CONTRIBUTING.md，变更见 CHANGELOG.md。
- 改功能、数据流或隐私时核对 README.md 的功能分档、限制、数据去向和 docs/toolbox.md、docs/faq.md。分档决策见 README.md 顶部，docs/images 用 tool/readme_demo.dart 合成样本。
- 教务插件规范见 docs/edu_plugins/platform.md。参考适配在 edu_plugins/kingo，投稿仓库 huverse/superxd-edu-plugins 共用 tool/edu_*。学校及安装见 application/edu_schools.dart、application/edu_plugins.dart、local/edu_school_memory.dart、local/edu_plugin_store.dart。自填学校最多备份 20 所，插件排除规则见下。
- packages/superxd_qjs 的来源、补丁、许可、哈希和升级见包内 README.md，分析见包内 CLAUDE.md。引擎冒烟、预算、内存和收尾分别由 edu_engine_smoke_test.dart、edu_engine_budget_test.dart、edu_engine_memory_test.dart、edu_engine_lifecycle_test.dart 守护。
- packages/superxd_manga_native 管漫画归档和图像解码，源码清单、离线构建和升级见包内 README.md。阅读器的几何和契约见 lib/domain/CLAUDE.md，解码与存储见 lib/local/CLAUDE.md，自托管连接器、签名扩展、脚本仲裁和下载见 lib/gateway/CLAUDE.md，界面与交互见 lib/toolbox/manga/CLAUDE.md。

# 常用命令

- Flutter、Dart 版本看 CI 和 pubspec.yaml。所有 Flutter 命令加 PUB_HOSTED_URL=https://pub.dev 前缀，防止本机镜像改写 pubspec.lock。常用 flutter analyze、flutter test test/<文件>.dart。
- flutter run 默认 production 开发包，和 Spring 发行版并装且数据独立。按需用 --dart-define 注入 SUPERXD_RELAY、SUPERXD_AMAP_WEB_KEY、SUPERXD_AMAP_WEB_SECRET、SUPERXD_SVPARSE_KEY、SUPERXD_PANACHE_URL 和 SUPERXD_PANACHE_TOKEN。发版走 release 环境机密，不写进源码，构建与签名见 CONTRIBUTING.md。
- 服务端在 server 运行 docker compose -f docker-compose.test.yml up -d --wait，再运行 npm test 和 npm run typecheck，覆盖境外转发。部署见 server/edge/deploy.sh。改 server/sql 跑 scripts/schema_drift_check.sh，线上升级只用 scripts/migrate_db.sh 和表结构台账。
- 每轮一条 PR，按主题分提交。只有维护者明确要求发版才在最后一次提交升版本。合并前核对发版及其他自动生效路径的副作用。带新版本号合并到 main 会由 .github/workflows/release.yml 自动构建并发布安卓各架构和 iOS 未签名包，配置 OHOS_CLT_SHA256 时另发鸿蒙未签名 HAP。
- 本机跑全项目分析、所涉模块和两项全局测试，全量由 CI 运行。明确获准跳过 CI 合并前本机跑全量。必需检查、条件触发及合并流程见 CONTRIBUTING.md。
- .github/dependabot.yml 管依赖更新，QuickJS-NG 文档目录的例外见其中的人工决策。JitPack、华为和荣耀依赖升级后重生成校验文件，范围见 android/build.gradle.kts。iOS 锁文件、来源证明和供应链检查见 CONTRIBUTING.md。

# 分层与依赖方向

分层、导入、日志和同层隔离由 test/project_structure_test.dart 守护。lib 用 package:superxd/ 导入。反向依赖先调整职责。百宝箱工具、游乐场游戏只依赖本层根目录和登记的下载或挑战共用目录，同层互不依赖。

- 根目录组合根可依赖任何层，文件职责见下方组合根与路由门禁。
- page 依赖 domain、application、gateway、local、social、theme 与 app_session.dart。业务只经 CampusGateway 和 AccountAccess。外观页可用 DisplaySettings，开发者页可用开发者设置与本机日志。
- toolbox 与 playground 只依赖 domain、theme。工具经注入分享、读取课表、取验签片源规则和时长券，灰度问 FeatureGate。游戏规则用纯 Dart，挑战与题库见 lib/playground/CLAUDE.md。
- social 依赖 domain 与 relay。页面只用 SocialService 和 SocialCode。relay 只依赖 domain，负责设备签名、传输、校时及账号注销核对，各签名客户端由组合根注入。
- application 应用编排：可依赖 domain、gateway。
- device 设备能力：系统通知、桌面小组件、应用更新等适配器，只实现 domain 端口、只依赖 domain，由组合根注入；页面不直接依赖。
- gateway 管账号生命周期、教务网关与彼此独立的漫画、动漫工作区，可依赖 domain、edu、local。
- edu 教务协议与页面解析、local 本地存储：都只依赖 domain。
- domain 领域核心：纯 Dart 的类型、端口与规则，只依赖自身。
- theme 主题与通用视觉组件：只依赖自身，外加日志出口 domain/campus_log.dart。

# 组合根与路由门禁

- app_shell.dart 经 ToolboxRuntime 注入独立的电影院模式偏好与 openAnimeGatewayWorkspace。动漫快捷入口、侧栏和搜索共用 animeFlag，默认开放，远程关闭时直达回普通影院。鸿蒙静态长按菜单不打包灰度入口。见 lib/toolbox/cinema/CLAUDE.md。
- app_shell.dart 向动漫工作区注入联网策略、DeviceAnimeMediaResolver 与 DeviceAnimeSignedVerifier。三端隔离观察桥见 lib/device/CLAUDE.md。协议、扩展、独立下载与同步见 lib/gateway/CLAUDE.md。组合根回归见 anime_integration_wiring_test.dart。
- app_anime_binding.dart 用 bindAnimeGatewayUi 把当前工作区接到五栏界面。工具层只持有端口，见 lib/toolbox/cinema/CLAUDE.md。
- app_anime_player.dart 绑定搜源、取流、独立下载、弹幕与一起看。openAnimePlayer 复用当前句柄，保存本机完播进度后异步回写 Bangumi。
- app_anime_widgets.dart 管追番卡片生命周期。动漫三端能力的组合根与跨端回归见 lib/CLAUDE.md。鸿蒙原生测试入口与动漫扩展 CLI 见 tool/CLAUDE.md。
- anime_app_integration_test.dart 与 anime_app_ports.dart 覆盖工作区绑定、选集与续播、双模式切换、漫画跳转、联网和资源回收。
- anime_catalog_binding_test.dart 覆盖目录、分集与关联。偏好并发与重开见 anime_defaults_binding_test.dart。
- anime_sources_binding_test.dart 覆盖双轨片源播放、跨源匹配、撤权和网页门禁。扩展安装与草稿接线见 anime_extensions_binding_test.dart。
- anime_tracking_binding_test.dart 覆盖换号、完播回写与待办。anime_webdav_binding_test.dart 覆盖凭据隔离、快照冲突、加密备份和恢复。
- app_background_sync.dart 按用途过滤维护任务，教务先执行，单项失败继续下一项。动漫维护默认关闭，由 bindAnimeMaintenance 登记。动漫目录、鸿蒙 RDB 与凭据的备份排除见 legal_page_test.dart、test_backup.mjs 和 test_vault.mjs。

- 三端桌面图标与关于页使用 SuperXD 原创形象。Android 12 及以上与鸿蒙的系统启动图标保持透明，见 painting_ui_test.dart。README 横标在 assets/superxd，仅用于文档。
- main.dart 阶段 A 显示 page/painting_splash.dart，快捷入口不展示或轮换画作。阶段 B 并行本机初始化，前台先交接再开库，恢复会话后挂应用，失败可回滚重试。启动不访问教务，同意前不联网。见 local/painting_library.dart、local/font_packs.dart、ResumeSurfaceGuard.kt。
- app_services.dart 创建 AppServices。前后台用 openEduSchools 加载学校，改址、删除和登录绑定共用锁。签名客户端经 RelayWiring.transportFor 按 domain/network_policy.dart 限制联网。清理、时长券和节日见 leisure.dart、pass.dart、festival_catalog.dart。
- app_lifecycle.dart 的 AppHooks 登记同意、前后台及开屏后任务，联网任务注明服务。接线见 main.dart，健康回报见 app_health.dart。接线变更同步 app_lifecycle_test.dart、composition_root_test.dart。
- app_shell.dart 管账号应用、分享与插件作用域。checkLegalNotice 只在首次同意前阻断启动。鸿蒙小艺查课和验签卡片接收核对同意、前台、时限与账号代次，见 ohos_drop_test.dart、social_ui_test.dart 和 test_requests.mjs。
- app_shell.dart 向百宝箱注入 openMangaGatewayWorkspace，传入设备联网策略、外部授权浏览器、续读卡发布、排程回调和 DeviceMangaSignedVerifier。与 app_background_sync.dart 共用 DeviceMangaExternalStorage 目录端口，授权与缓存见 lib/device/CLAUDE.md。三端文件选择器、漫画深链与隔离验证窗口经 ToolboxRuntime 注入，见 lib/device/CLAUDE.md。漫画脚本按计算步骤借用 QuickJS，教务优先，等待网络前归还。漫画只经独立队列下载章节，不接入 ToolboxDownloadManager。
- app_session.dart 把 AccountAccess 变化交给路由，expire 只作用于发起代次。app_shell.dart 按 session.generation 重建 SuperXdApp 下的账号应用，切换时丢弃旧路由和页面状态。
- router.dart 恢复前停在 /boot。未登录只放行 /login、/legal、/toolbox、/playground 和已注册的公开入口，应用账号可独立登录。锁定游戏和隐藏工具退回各自首页，见 unlock_rules.ts。登录后 /login 回 /today。底栏四分支包 LegacyImportGate，侧栏、搜索与最近入口同门禁，见 side_drawer.dart。
- app_diagnostics.dart：鸿蒙开发者模式额外记录系统卡顿计数，独立于异常退出。鸿蒙 Profile 构建记录无页面内容的转场起止标记，供 device_walk.py 对齐上屏时间。开发者模式的接线（[人工决策] 在文件头）：运行环境 appEnvironment（开发者模式第一次开着时才读）、按设置切换 campusDiagnostics 与卡顿内存统计（每 10 秒汇总、有慢帧才记）、前后台与页面切换记录（watchDeveloperMode 返回清理句柄供启动失败回滚撤回监听与生命周期观察者；watchRoutes 只记 go_router 的路径；命令式推入的页面由 theme 的 CampusPageRoute 按页面类名记推入与返回），切到后台时把日志写盘；recordExitReasons 每次启动记系统给的上次退出原因（异常的平时也进错误记录，异常的时刻另交给健康回报）；TextSizeWatch 在开发者模式下记字号状态（屏宽、像素密度、系统与应用字号、粗体、字体、推荐上限与会改排处），开着记一条、变了停 1 秒再记，当前这组进诊断摘要（[人工决策] 在类上，为优化字号推荐）。悬浮开发者工具由 app_shell.dart 的账号应用外壳套上（page/developer_page.dart 的 DeveloperOverlay）。开发者模式只多记日志、多给调试工具，不改任何业务行为。
- app_shortcuts.dart：鸿蒙桌面卡与小艺经 nav.* 白名单直达课表、成绩、视频解析、漫画续读和学习通签到，纯跳转不返回业务数据。app_shell.dart 在协议同意后提示拖入内容。常用功能快捷入口的接线（人工决策在 toolbox/express/express_page.dart 的 _openIdentity）：把百宝箱注册表里登记的入口（ToolboxShortcut）画成自适应图标，经 device/app_shortcuts.dart 交给系统（长按应用图标的菜单、添加到桌面）；点了入口要去的页面记在 pending，账号应用等会话恢复好、回首页（今天或登录页）并推入（不在首页时两步在同一帧里做，只走一次转场，11-23），返回就回到首页。入口 id 是「工具 id.入口 id」、页面是 /toolbox/工具 id/入口 id，已发布的 id 不要改（桌面上的快捷方式按它找回页面）。测试在 app_shortcuts_test.dart（发布、后台点入口、添加到桌面、回首页与推入一帧做完）与 account_lifecycle_test.dart（冷启动直达与门禁）；原生 AppShortcuts.kt 只有设备实测。
- app_background_sync.dart 合并教务、漫画和动漫的系统周期需求。经 main.dart 注入 BackgroundTaskScheduler，关闭教务只撤教务需求。前台登记后先完成 HeadlessClaim 交接再开库，鸿蒙同时等原生锁并在后台先问 ready。未确认释放时不运行漫画或动漫维护。
- app_services.dart 的 MangaMaintenanceBinding 让前台维护借用百宝箱工作区。启动和唤醒先读 maintenance_schedule.json，关闭时不开漫画库。仅本机仍按偏好执行维护，见 manga_background_sync_test.dart。
- 教务先跑，未登录或本机会话恢复失败不影响后续消费者。系统停止、前台索回或超预算时中断请求并收回本轮资源，系统任务仍报成功。自动重登与重放见 domain/auto_sync.dart，交接、预算与竞争测试见 app_background_sync_test.dart。
- 页面从路由拿到 isAccountCurrent 与 onSessionExpired：异步结果回来后先确认仍属当前账号，再写界面。
- 编排（CampusSync、CampusReminders、CampusWidgets、AppUpdates）见 lib/application/CLAUDE.md。

# 跨模块不变量（改动前逐条自查）

1. 账号按教务来源 URL 与确认学号识别。按身份哈希分 SQLite 库并验 owner。索引库只存列表、活动指针与旧库认领。AccountGateway 串行切换、退出和导入，旧上下文先拒新请求再等在途结束。
2. CampusGateway 不抛异常，统一返回 GatewayResult。失败码先登记在 domain/gateway_code.dart，页面和同步只按码分支，message 只展示。
3. 收到 SESSION_EXPIRED 停止并交 onSessionExpired。记住账号时网关至多自动重登并重放一次，仍失败不再恢复。教务不可达保留原错、不判失效。启动只恢复本机数据，见 account_gateway.dart 的 restoreSession。
4. 只接受明确无课、无成绩的空结果。权限、维护、截断或未知页面报错并保留本地。自定义课表用最近教务基线三方合并，手动由用户选，自动不覆盖、暂存待问。跨学期作息须明确确认，普通同步不改绑定。
5. 编辑、恢复和覆盖带 expectedRevisionId，同事务核对 head，不符返回 REVISION_CONFLICT。版本有上限，保护当前 head 与最近教务基线，见 lib/domain/CLAUDE.md。
6. 绝对时刻存 UTC ISO 字符串。仅 domain/campus_clock.dart 的 campusTimeZone 定义校园时区，今天、周次和倒计时由它计算，展示用 formatCampusRelative 到分钟。
7. 凭据：用户明确勾选记住账号且认证成功后才写入系统安全存储（关闭后在账号页重新开启也要先登录核对成功）；业务 SQLite、账号索引和日志一律不存密码；用户关闭记住账号或主动退出时立即删除凭据。应用账号的密码与恢复码在本机用中转公钥封装后才发出，中转只存 scrypt 哈希；教务密码与摘要都不出手机（人工决策见 domain/app_account.dart）。
8. 教务插件目录、当前与上版包、待办及同意记录，百宝箱、下载、游乐场本机成绩、联网偏好、外观和字体包、更新记录与安装包、法务同意和修订号、开发者设置与日志均按设备保留。切换教务账号不清学习通、住理生活或胖乖生活账号。
   - 私信身份、好友与本机库按应用账号隔离，切换或退出不清，删除条件见下。面对面身份和库属设备，已并入的好友仅限对应应用账号，注销时删。见 lib/social/CLAUDE.md。
   - 系统安全存储的所有命名空间均排除云备份与设备迁移，含记住账号、私信身份、应用账号、学习通、拼多多、住理生活、胖乖生活、手写文档、漫画远端图源与扩展敏感偏好，以及漫画和动漫各自的追踪授权、同步凭据与同步密钥。
   - 同样排除本机日志目录、下载的字体包目录 font_packs、教务插件目录 edu_plugins 与开发者设置 developer.json。
   - 新增命名空间同步更新安卓两份备份规则和鸿蒙 backup_config.json，iOS 给同名的仅本机级别 IOSOptions。排除的目录同步加进 main.dart 的 excludeFromBackup。守护见 legal_page_test.dart。
   - 桌面小组件显示的是当前账号的课，跟着账号切换，退出登录即清空；只有它的配色跟随设备设置。
   - 自定义壁纸只经系统照片选择器读用户选中的一张，复制到应用私有目录，不上传、不申请存储权限。
   - 百宝箱不读取教务凭据或 cookie；学习通密码与 cookie 只进系统安全存储，本机不存签到记录。学习通的原始设备信息与 OAID 只在登录、补用户信息时现取，加密后只发给学习通，不落库；账号另存随机设备标识、使用机型与设备码，随代签包分享。
   - 私信身份私钥只在系统安全存储，私钥与私信库（social.db 与 social 文件夹）都排除出云备份与设备迁移；只有用户「关闭私信」（先删服务端设备，再清本机）或注销应用账号（服务端连带删）才删除。
   - 百宝箱有本机数据的工具可在首页「清除数据」（工具自己删库与凭据，框架撤同意记录），已导出的文件与上游服务器上的数据不动；工具只在 toolbox_catalog.dart 一处登记。
   - 短视频按用户所选来源和启用设置解析，普通影院按验签规则搜索、选集与云解析，见 lib/toolbox/CLAUDE.md 与 cinema 模块索引。
   - 开发者的话的本机记录（最近的信、读过与弹过的编号）与节日的本机记录（近 30 天打开过的日期、播过抽过的节日、奖品）属于设备；节日抽奖要登录应用账号、按人只抽一次（人工决策见 domain/festival.dart）。
9. 对外网络：
   - 教务目录与包由 device 层经 CampusHttp 拉取，中转失败后回退 GitHub Pages（huverse.github.io），未配中转也可用 Pages。仅本机不限制教务目录与更新。
   - 外部请求只发必要字段，显式设超时和响应上限。具体值按来源查 edu、toolbox 及各工具、relay 或 device 的模块索引。
   - 默认不自动重试。会话自动恢复、时钟偏差校正、私信设备重新挂到应用账号后各至多重放一次。漫画章节下载遇临时网络错误按偏好有限重试，见 lib/gateway/CLAUDE.md。
   - 学习通明确设备码冲突或人脸确认时各至多一次续提，新线路只读请求的回退见 chaoxing 模块索引。私信收取长轮询失败后退避继续。自动同步按间隔执行，没连上网的隔 15 分钟后再试。后台任务不交给系统重试。
   - 教务默认只在用户点同步时访问；自动同步是用户开启后的例外（默认关闭），登录过期时只暂停、不转登录页。
   - CampusSync 每个实例内按顺序逐项请求，今天页和成绩页各持有一个实例；成绩同步与其他教务网络请求互斥（SYNC_BUSY）；教务限流时报 RATE_LIMITED，本轮立即停止。
10. 数据保留：新增只增不删的数据，必须同时给出上限或清理策略，写进所属模块 CLAUDE.md；服务端信箱与设备的保留见 server/README.md。
11. 日志只经 domain/campus_log.dart 的 campusLog，入口注入 debugPrint。格式 [模块] action=... errorType=...，错误附完整堆栈。不记原始 HTML、链接、凭据或实名信息。
    - local/diagnostic_log.dart 平时只收错误，开发者模式收全部。保留和掩码见 lib/local/CLAUDE.md，隐私政策第十三节及附录三同步。诊断数据先检查 campusDiagnostics。
    - 外部请求统一走 domain/campus_http.dart 的 CampusHttp，集中处理超时、响应上限、取消与 campusRequestLog。只记路径，去掉域名和查询串。iOS 旧下载传输自行记录。禁用 Image.network 和 NetworkImage，工具小图用 toolbox/toolbox_image.dart。
    - 页面优先 go_router 按路径记，命令式推入用 CampusPageRoute 按页面类名记。
12. 界面实现：确认和提示统一用 theme/campus_transitions.dart 的 showCampusConfirm 与 showCampusNotice；setState 回调不得返回 Future，给 Future 字段赋值时用块体；只有图标的 IconButton 必须带 tooltip 作读屏标签。后两条由 test/code_conventions_test.dart 守护。
13. 公开内容不出现实名：
    - [人工决策-2026-10-15 20:20:38] 仓库公开，代码、测试数据、文档、提交信息、PR 与 Issue 的正文和评论一律不写真实姓名、手机号、学号等实名信息（含真实课表里的教师名）。
    - 写设备验证记录时，账号用「账号甲」「账号乙」等代称，测试数据用合成名字。
    - [人工决策-2026-10-15 20:24:01] 发现时已在 git 历史里的（初始提交测试数据里的一个教师名）只改当前版本，不重写历史（用户选定：重写要强推 main 与标签、所有提交号变动）。

# 界面约定（来自用户反馈，细节见自动记忆）

- 耗时操作在发起位置原地显示状态：等待、进度、可暂停或取消，完成后原地切换为下一步动作（如「打开」）。
- 可点击元素一律做成带图标的按钮。状态信息只读，不用主色；主色只留给按钮和图标。整组操作和破坏性操作收进⋯菜单，并保留确认。
- 液态玻璃只用于导航层与浮层；内容区按钮与标签用色调胶囊，顶栏透明、内容滚动时自身渐隐（见 lib/theme/CLAUDE.md）。
- 会变化的列表按稳定键排序，状态变化时条目不跳动。
- 文案简洁，少放说明性文字；账号授权、旧数据归属、删除或覆盖确认以及必要的错误文案必须保留。一句话超过 40 个字要在上面三行内写「// 长文案：原因」，test/code_conventions_test.dart 守护（[人工决策] 在测试处）。
- 手势、方向等偏离常见习惯的要求，先提醒用户确认再实现。
- 常规文字最小 14px，悬浮底栏标签与角标例外见 theme/campus_tokens.dart；带浮动标签的输入框，上方间距随字号缩放（campusFieldGap）。
- 同一行混排不同字号：汉字按行中线对齐，不按基线或底边；数字连单位按基线，整组和别的字排一行时按单位那行定高（strut），别让大数字把单位压下去；同字号的字必须在同一条基线上（11-11、11-26 两次截图指出）。
- 提示条一律 showCampusToast，停在底栏与页面底部按钮上方，点一下或划一下就收起、四周留白点穿；页面底部常驻的栏或主按钮包 CampusToastAnchor（规则见 theme/campus_transitions.dart 的人工决策）。没有可见结果的操作（清缓存、收藏等）点完要有提示条。
- 节日动画、新信这类不是用户要的内容只在打扰时机出现：上下课前后的安静期、从快捷入口进来的那次前台都不出现，每次回到前台最多一件（规则见 domain/interruption.dart 与 application/app_moments.dart）。

# 研发与审查

- 按完整用户场景纵向拆分任务，明确基线、文件归属、共享契约与验收证据；并行修改使用独立工作树，共享文件与集成接线由唯一负责人收敛，避免横切空壳与越界写入。
- 按整条 PR 的最终新增与删除行数、源码文件数和风险决定审查范围；视觉与高风险条件可同时命中，全部适用审查通过后才允许合入。
- 高风险改动由独立审查者先核需求与不变量再查实现；审查未完成、必要证据缺失或存在未闭环 P0/P1 时不得放行。
- 自动审查最多一轮初审加一轮增量复审；复审继承既有问题与验收标准，只查修复、补丁回归与本轮显性漏检，触及上限、连修熔断或争议时交维护者仲裁。
- 界面、原生、外网与服务端按实际影响补充验收，已合并版本发现新缺陷开启新一轮修复；细节见 CONTRIBUTING.md。

# 改动前检查清单

1. 按改动路径读最近的 CLAUDE.md 和适用的上层约束，核对分层与跨模块不变量。已在当前上下文且未变的内容可复用。
2. 在改动文件及调用方查找人工决策标记，覆盖实际涉及的平台与服务端。修改带标记的代码前先请用户确认。新确认的决定在代码处记录 [人工决策-北京时间]，用 TZ=Asia/Shanghai date 取时，精确到秒。
3. 长期记忆以 Claude Code 的项目记忆为准，按任务查 MEMORY.md。真实操作查授权，验证查设备和验收证据，界面查被否决方案，第三方接入查对应工具，提交或发布查版本控制。记忆不可用时说明证据缺口，不推定授权。
4. 我当前的指令优先于 skill 里的指令。业务取舍给出方案让用户选择。已授权的常规工作做到验收完成。密钥与凭据、删除、付款、对外发布和不可逆操作先核实明确授权。
5. 按常用命令和测试章节完成全项目静态检查、涉及模块及两项全局测试。界面或运行行为改动按平台实际验证，补充必要真机证据，明确未验证项。提交前核对依赖锁无非预期变化。
6. 文件、职责、流程、库表或限额变化时，同一提交更新最近的 CLAUDE.md。每轮统一在 CHANGELOG 的 Unreleased 下记一条。

# 测试

- 每次跑 project_structure_test.dart 和 code_conventions_test.dart。前者检查分层、索引、日志与请求，后者检查路由、文案、无障碍和组件用法。改发版工具或版本节跑 release_changelog_test.dart。release_cleanup_test.dart 用 bash、rsync 验证发布清理。
- golden_test.dart 在 Linux 按 goldenTolerance 比较深浅色。先审阅 test/failures 或 CI 的 golden-failures 差异图，确认有意变化后由集成负责人执行 flutter test --update-goldens test/golden_test.dart 并重跑；基准图不能替代实际交互和转场验收。
- 测试入口 flutter_test_config.dart。合成网关、页面、百宝箱和排版支撑见 fixture_campus_gateway.dart、page_fixture_support.dart、toolbox_test_support.dart、form_layout_support.dart、text_fit_support.dart。更新、签名、中转和学习通替身见 app_update_fakes.dart、content_signing_support.dart、fake_relay.dart、chaoxing_fake_server.dart、chaoxing_fake_hub.dart。
- CI 按文件分片，tool/coverage_check.dart 查合并覆盖率。服务端 npm run coverage 只出报告。tool/ci_native_retry.sh 只在 sqlite3、wxscan 的 TFLite、libmpv 或漫画源码包下载与校验报错时整条重跑，最多三次。tool/apk_size_check.dart 查 arm64 profile 体积，有意增长在同一 PR 调预算并说明理由。

# 平台与工具入口

- MangaOAuthBridge.kt、MangaOAuthBridge.swift、SuperXdMangaOAuthPlugin.ets 由前台宿主接收漫画授权回调和添加扩展仓库的深链，见 test_manga_oauth.mjs。仓库确认与密码锁见 lib/toolbox/manga/CLAUDE.md。MangaChallengeBridge.kt、MangaChallengeBridge.swift 与 SuperXdMangaChallengePlugin.ets 提供隔离窗口，鸿蒙视图为 MangaChallengeDialog.ets，见 test_manga_challenge.mjs。
- 鸿蒙住理生活蓝牙水控的地址直连、独立扫描回退、取消与写帧由 test_zhuli_ble.mjs 守护。
- 鸿蒙下载与导出文件的预览、系统打开和只读授权由 test_toolbox_files.mjs 守护。
- 鸿蒙未签名包自签安装与验收见 docs/ohos.md 和 tool/ohos。日历读写与自签包名由 test_calendar.mjs、test_schedule.mjs 守护。revisions.env 锁 SDK，flutter_ohos.sh 隔离并恢复依赖。EntryAbility.ets 设置字形光栅化。Index.ets 的 HdsTabs 样式和占位由 test_tab_bar.mjs 守护。ohos_walk_catalog_test.dart 查入口，device_walk.py、frame_metrics.py、walk_report.py 查前台、帧时序和逐路径上屏。
- sandbox.py、run_sandbox.py、OpenHarmonyTestRunner.ets 仅在独立包验证迁移和后台交接。check_lock.py 查 OHPM 外部包，check_hap.py 查 Release 体积、模型与明文地址。对应 test_sandbox.py、test_check_lock.py、test_check_hap.py、test_device_walk.py、test_flutter_ohos.py。存储、方向与交接见 test_vault.mjs、test_orientation.mjs、test_work.mjs。
- 教务对拍与配额见 edu_script_kingo_test.dart、edu_script_pacing_test.dart。edu_runner.dart 用合成样本离线验证，见 edu_runner_test.dart。edu_types.dart 从 platform.md 生成 types/edu_plugin.d.ts，edu_plugin_pack.dart 确定性打包。投稿和分发见 edu_repository.dart、edu_scan.mjs、edu_scan_test.mjs、edu_stage.dart。
- 漫画图源开发见 docs/manga_source_sdk.md。manga_runner.dart 用 QuickJS 回放样本或单步调试（含 resolveLink 和图片解密，输出省略解密密钥），manga_plugin_pack.dart 确定性打包并可另存更新说明，manga_catalog.dart 合并可选说明并签发目录，content_signing.dart check-manga 复验。第三方模式显式传 --third-party，官方签名维持内置公钥。端到端测试见 manga_source_toolchain_test.dart。
- 仅在授权环境用授权账号运行 verify_edu.dart、verify_grades.dart、verify_chaoxing.dart。verify_social.dart、verify_chaoxing_pack.dart 经真实中转且只用合成数据。verify_toolbox.dart、verify_chaoxing_map.dart、motion_release_test.dart 验设备，android_smoke.sh 需真显卡。open_diagnostic.dart 只处理本机文件。
- release_changelog.dart 用 release_body.md 生成发布说明。release_manifest.dart 签清单，鸿蒙渠道核验 Release HAP 后独立签发 ohos.json，默认指向 pubspec 版本对应的 GitHub Release 页，中转不传 HAP。content_signing.dart 签名并按内置公钥复验，见 signed_content.dart。开发者的话见 developer_notes.dart。灰度见 rollout.dart、rollout_config.dart、rollout_publish.sh。私钥、灰度配置和影院规则包都在仓库外。
- cinema_rules.dart 和 cinema_publish.sh 签发 cinema.json 并核对。挑战改判定时用 challenge_vectors.dart 重生成 challenge_judge_v1.json。challenge.yml 用 challenge_bank.dart 和 CHALLENGE_BANK_SEED 生成题库，连同 challenge/config.json 分发。
- qr_night_sim.py 评估夜间扫码。画作、演示和字体见 painting_colors.dart、readme_demo.dart、font_previews.dart、font_subset.py、font_charset.txt。预览见 schedule_smoke.dart、glass_preview.dart、motion_preview.dart。

# 已知约束

- Android 最低 11，系统 SQLite 最低 3.28，见 android/app/build.gradle.kts。重进可换引擎而保留进程，本机库单实例打开，后台被叫停收回连接，见 account_store_test.dart。模拟器以 API 36 和 34 为主，证据与真机结果分开。
- 安卓主界面和 iOS 竖屏，Android 16 大屏可能忽略锁定。影院和漫画通过 display_orientation.dart 申请方向租约。鸿蒙手机全屏默认竖向，平板、展开折叠屏和多窗口交系统。见 MainActivity.kt 和 shell_layout_test.dart。
- iOS 最低版本见 ios/Podfile。宿主 ios/Runner/AppDelegate.swift，扩展 ios/CourseWidgets，共用代码 ios/Shared。Linux 本机不验证 iOS，CI 编译和 ios_engine_smoke.dart 启动冒烟不代表用户 iPhone 实测。未签名 ipa 用个人证书安装，单应用 ID 签不了扩展时可去掉插件。
- iOS 新增需说明理由的接口要更新 PrivacyInfo.xcprivacy。Info.plist 的 ATS 放开本机网络与媒体。鸿蒙 network_config.json 仅放行内置教务和影院回环。安卓原生允许 HTTP，正式包仍检查中转地址，Dart 请求按用途校验。
- 安卓日历、更新和动漫外播分别用 CalendarFileProvider、AppUpdateFileProvider 和 AnimeFileProvider。限 calendar_export、app_update 和单集只读 MP4，更新声明 REQUEST_INSTALL_PACKAGES。接入原生 SDK 核对 R8、android/app/proguard-rules.pro 与清单，见 legal_page_test.dart。正式包和 R8 由发版工作流验证。
- 暂缓事项、性能观察和单校限制见模块关键规则。
