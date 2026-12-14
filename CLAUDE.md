# SuperXD 项目索引

本文件与各模块的 CLAUDE.md 共同组成项目索引。本文件只放每次会话都要遵守的全局结构、命令、跨模块不变量和改动流程；模块文件记文件职责、模块规则与测试，改那个目录时才加载。细节以代码注释和带 [人工决策] 标记的注释为准，索引只给地图和指针，同一事实只写一处。

- [人工决策-2026-09-29 21:40:28] 索引采用仓库内分层 CLAUDE.md（根目录加 lib 各模块），授权 AI 创建，并在每次改动时同步维护。用户全局 CLAUDE.md 仍由 AI 只提建议、由人工修改。
- [人工决策-2026-10-17 13:25:26] 索引按官方与大厂做法重整（用户四项都选推荐）：本文件控制在 200 行内，只放全局原则、命令与流程，具体超时、上限与测试清单下沉到模块文件；application 与学习通各建模块索引；守护测试按最近的 CLAUDE.md 登记；文件条目一两行，写职责、约束与人工决策位置，行为细节以代码为准。
- 模块索引共 19 个：lib 下 domain、edu、local、gateway、device、application、page、theme、toolbox、relay、social、playground 各一个，外加 lib/toolbox/chaoxing、lib/toolbox/express、lib/toolbox/cinema、lib/toolbox/life/zhuli、lib/toolbox/life/pangguai、lib/toolbox/lab/panache 与 lib/playground/puzzle。lib 根目录的 main.dart、app_services.dart、app_lifecycle.dart、app_shell.dart、router.dart、app_session.dart、app_diagnostics.dart、app_shortcuts.dart、app_background_sync.dart 登记在本文件。私信中转服务端在 server 目录，说明见 server/README.md；电影院的境外转发（Cloudflare Worker）在 server/edge，说明在同一份 README。
- test/project_structure_test.dart 兜底两条：lib 下每个 dart 文件按文件名登记在最近的 CLAUDE.md（从所在目录往上找到 lib 为止，都没有就是本文件）；索引里提到的 dart 或 kt 文件必须真实存在。
- 写法：纯文字，只用 # 标题、- 列表与 1. 编号；不写会随提交变化的数字（测试条数、提交号、库版本号），常量写名字或指到定义处。

# 定位

- 校园课表与成绩 Flutter 应用，支持 Android、iOS，另有原生鸿蒙测试版，见 docs/ohos.md（iOS 适配 11-19 用户确认已完成，自签安装与验证边界见「已知约束」），登录前选择学校：内置山东现代学院的青果 Kingo 教务适配，可自填同协议学校（其他学校未实测），也可从签名插件目录（中转主源、GitHub Pages 镜像）下载经审核的教务插件或在开发者模式安装本机插件；另有免教务登录的百宝箱（视频解析与下载、学习通签到、快递，以及电影院：在线搜片与播放，片源在手机上直连，国内连不上的源的搜索与选集经开发者部署在 Cloudflare 上的境外转发；另有生活，是校园生活服务的子模块列表，第一个子模块住理生活对接校园水控：登录、余额与优惠券、订单、洗浴（云端与蓝牙开关水）、充值与买券（支付宝 SDK）；第二个子模块胖乖生活对接校园共享洗衣机、吹风机与饮水机：短信登录（要时过网易易盾的人机验证）、扫码或按附近门店找设备、选档下单与支付宝付款、饮水机锁机取水与水卡充值，碰真钱，开关默认关）。
- 功能性私信：扫码互加好友后分享课表、短视频等卡片（界面配置卡片 11-16 删掉），没有文字聊天；要登录应用账号、每个应用账号一份（换手机可以接管）；经自建中转（server 目录，NestJS + MySQL + Redis）端到端加密转交；另有只走蓝牙的面对面私信（两人都打开面对面页时互发同样的卡片，不要中转与应用账号，见 lib/social/nearby_service.dart）。学习通代签的凭据包、应用内更新的版本清单与安装包、按需下载的衬线字体包、教务插件目录与在架包也放在这个中转；应用账号（自己的账号体系：用户名加密码、恢复码，与教务各管各的）、开发者的话、灰度配置、电影院的签名片源规则包、游乐场挑战与积分（含预接好未启用的积分时长券）、节日抽签、匿名健康回报也在这里。
- 公开 Alpha 测试，仓库公开、以 GPL-3.0 开源（curve_geometry.dart 例外，见 README 许可一节）。Flutter 与 Dart 版本以 CI 配置和 pubspec.yaml 为准，依赖锁定在 pubspec.lock。
- 相关文档：设计语言 UITEMP/design_language.md；README.md（定位、全部功能按用户定的轻重分档写、现状与已知限制、数据去向、架构与从源码构建，分档的 [人工决策] 在文件顶部注释；工具的操作细节链到 docs）；百宝箱说明 docs/toolbox.md、常见问题 docs/faq.md，README 截图与首屏拼图在 docs/images（tool/readme_demo.dart 的合成数据拍）；发布、签名与贡献约定 CONTRIBUTING.md；变更记录 CHANGELOG.md。功能、数据流向或隐私政策变了，README 的功能小节、现状与已知限制、数据去向与 docs 两页一起看要不要改。
- 教务适配公开规范：docs/edu_plugins/platform.md（内置、配置与脚本适配的端口、安全边界、签名分发与阶段验收）；参考插件在 edu_plugins/kingo，打包、验签、本机运行器与类型生成工具单源在 tool/edu_*，公开投稿仓库为 huverse/superxd-edu-plugins。
- packages/superxd_qjs：自维护的纯 Dart QuickJS 引擎包，来源、补丁、许可、vendor 哈希与升级步骤见包内 README.md，文件职责及分析命令见包内 CLAUDE.md；引擎接入冒烟在 edu_engine_smoke_test.dart，转换预算回归在 edu_engine_budget_test.dart，桥内存回归在 edu_engine_memory_test.dart，异步收尾在 edu_engine_lifecycle_test.dart。
- 学校与教务插件：application/edu_schools.dart、application/edu_plugins.dart 与 local/edu_school_memory.dart、local/edu_plugin_store.dart；自填学校配置可备份（最多 20 所），教务插件目录副本、插件包、同意记录与本机插件排除出系统备份与换机迁移；组合根在创建 AccountGateway 前加载学校注册表与插件编排，登录与后台按学校与适配绑定创建实例。

# 常用命令

- 静态检查与测试：PUB_HOSTED_URL=https://pub.dev flutter analyze；PUB_HOSTED_URL=https://pub.dev flutter test test/<文件>.dart，必要时去掉文件名跑全量。本机默认镜像会改写 pubspec.lock，所以 flutter 命令一律加这个前缀，提交前确认 pubspec.lock 没变。
- 运行：flutter run 默认是 production flavor（开发包，与 Alpha 包并装、数据不共享）。私信与代签要 --dart-define=SUPERXD_RELAY=<中转地址>，地图（网页版高德）要 --dart-define=SUPERXD_AMAP_WEB_KEY=<key> 与 --dart-define=SUPERXD_AMAP_WEB_SECRET=<安全密钥>，视频解析的 BugPK 新版来源要 --dart-define=SUPERXD_SVPARSE_KEY=<key>，手写文档默认服务要 --dart-define=SUPERXD_PANACHE_URL=<地址> 与 --dart-define=SUPERXD_PANACHE_TOKEN=<令牌>，这些都不写进源码（发版流水线从 release 环境的机密注入）。
- 服务端：cd server，docker compose -f docker-compose.test.yml up -d --wait 起测试库后 npm test；npm run typecheck（境外转发的代码与测试一起查、一起跑；部署用 server/edge/deploy.sh，域名与白名单在仓库外，用法见文件头）。改了 server/sql 跑表结构漂移检查 scripts/schema_drift_check.sh，线上升级只经台账脚本 scripts/migrate_db.sh（用法见两个文件头与 server/README.md「表结构升级台账」）。
- 发版由流水线 .github/workflows/release.yml 全自动完成（安卓三个架构加 iOS 未签名包）：带新版本号的提交合并到 main 即构建与发布，不再要网页批准；只在用户明确要求发版时升版本，升版本放进这一轮那条 PR 的最后一个提交、不单开升版本 PR（11-19 起）；约定与本机构建见 CONTRIBUTING.md。
- 一轮改动开一条 PR（按主题分提交、CHANGELOG 只写一次），不叠多条 PR 逐条同步；本机只跑 analyze、所涉模块的测试与两个全局规范测试，全量交给 CI（跳过 CI 合并前本机仍跑全量）。
- 依赖升级由 Dependabot 每月提 PR（安全更新随时提）（.github/dependabot.yml）；main 合并要 CI 四个作业都过（分析测试、中转服务端、Android build、iOS build；PR 上 iOS 构建只在动了 iOS 相关时跑，其余跳过算通过，[人工决策] 在 ci.yml）；Gradle 依赖校验只核对 JitPack 与华为、荣耀仓库那几组（[人工决策] 在 android/build.gradle.kts），这几个包升级要重新生成校验文件；iOS 锁文件怎么从 CI 取、发布来源证明怎么核对、校验文件怎么重新生成，见 CONTRIBUTING.md「供应链」。

# 分层与依赖方向

目录即分层，依赖只许自上而下，由 test/project_structure_test.dart 守护（[人工决策] 在文件内；lib 里一律 package:superxd/ 导入，analysis_options 的 always_use_package_imports 同时挡）。出现反向依赖时先重新划分职责，不要绕过检查。百宝箱各工具、游乐场各游戏同层互不依赖，只依赖本层根目录与登记的共用目录（下载、挑战），同一测试守护。

- 根目录组合根：main.dart、app_services.dart、app_lifecycle.dart、app_shell.dart、router.dart、app_session.dart、app_diagnostics.dart、app_shortcuts.dart、app_background_sync.dart，可依赖任何层。
- page 页面：可依赖 domain、application、gateway、local、social、theme 与 app_session.dart；只经 CampusGateway 与 AccountAccess 访问业务，不直接接触 SQLite、KingoClient 或 cookie（例外只有外观页读写 DisplaySettings、开发者选项页读写开发者设置与本机日志）。
- toolbox 百宝箱：设备级、免登录，可依赖 domain、theme，不依赖教务相关任何层；分享给好友、读本应用课表（学习通推断正在上的课）、电影院的片源规则包（device 验签）与积分时长券都经组合根注入，不依赖 social、device 与 application；灰度中的工具按 domain 的 FeatureGate 问开关。
- playground 游乐场：服务页里的小游戏，设备级、自由模式免登录，同百宝箱只依赖 domain、theme；游戏的规则是纯 Dart（挑战模式的题库与服务器核对复用），长期路线（应用账号、灰度、积分与挑战）见 lib/playground/CLAUDE.md。
- social 私信：跟着当前应用账号的身份、好友、本机库与私信经中转的接口，依赖 domain 与 relay；页面经 SocialService 使用（错误码认 SocialCode，不依赖 relay）。
- relay 自建中转的签名请求（[人工决策] 在 test/project_structure_test.dart，11-17 从 social 拆出）：传输、设备身份、校时重发与「账号已注销」核对，应用账号与它签名的各个中转客户端（挑战与积分、节日抽签、解锁、灰度点名、诊断包认领），只依赖 domain、实现 domain 端口，由组合根注入；页面不直接依赖。
- application 应用编排：可依赖 domain、gateway。
- device 设备能力：系统通知、桌面小组件、应用更新等适配器，只实现 domain 端口、只依赖 domain，由组合根注入；页面不直接依赖。
- gateway 网关：账号生命周期与教务网关实现，可依赖 domain、edu、local。
- edu 教务协议与页面解析、local 本地存储：都只依赖 domain。
- domain 领域核心：纯 Dart 的类型、端口与规则，只依赖自身。
- theme 主题与通用视觉组件：只依赖自身，外加日志出口 domain/campus_log.dart。

# 组合根与路由门禁

- 组合根分四个文件（[人工决策] 在 app_services.dart 与 app_lifecycle.dart）：main.dart 只管启动顺序，互不依赖的本机文件与系统调用同时发出、用 Future.wait 一起等；app_services.dart 是服务的造法与打包 AppServices（学校注册表 schools 经 openEduSchools 从设备配置及开发者模式的本机插件加载，eduPlugins 从同一注册表提供安装编排，前后台读取同一平台的开发者设置路径，学校删除和登录绑定共用该造法创建的变更锁，新功能加一个字段，外壳、账号应用与路由都从它取；自建中转的接法 RelayWiring 启动时算一次交给各造法，签名请求共用一个传输，各签名客户端经 transportFor 按所属联网服务套上出口策略、联网策略不许就在本机拒掉，见 lib/relay/CLAUDE.md）；app_lifecycle.dart 是生命周期钩子 AppHooks（同意之后、回到前台、前台可见三个时机统一登记，会联网的写明属于哪项联网服务，联网策略 domain/network_policy.dart 不允许时不做，测试在 app_lifecycle_test.dart；用真实造法与钩子按 main.dart 的先后接上假中转的接线测试在 composition_root_test.dart，main.dart 的接线改了它跟着改）与各功能的接线 watchX；app_shell.dart 还接收鸿蒙 SuperXdRequestsPlugin.ets 的限时系统分享与小艺查询，核对隐私状态、账号代次并要求当次确认，test_requests.mjs 验证冷启动和旧回调隔离。app_shell.dart 是应用外壳 SuperXdApp 与账号应用（开发者的话的附件渲染也在这里按类型登记，套成 NoteAttachmentScope；分享弹层没就绪时的直达套成 ShareGuide；教务插件编排套成 EduPluginsScope，包在导航器外面）。
- main.dart 启动顺序：
  1. 把日志出口注入为 debugPrint，接住没被处理的异步错误与框架报错（带堆栈走 campusLog）；打开本机诊断日志与开发者设置（诊断包上传也在这里接上，传完认领用的应用账号后面才建好、点了上传才读），把出口接成 logcat 加文件两份，按开发者模式切换诊断记录（app_diagnostics.dart 的 watchDeveloperMode）；再初始化时区库、图标与第三方许可。
  2. 先问这次是不是从快捷入口冷启动（是的话跳过开屏画作、这次也不轮换）；打开开屏画作库（local/painting_library.dart，按清单顺序取这次的一幅并马上开始解码）；先登记前台、让正在后台自己跑的自动同步交还账号库（claimAccountStore，见 app_background_sync.dart），再打开 AccountStore（reclaim：接管同一进程里旧引擎遗留的账号库连接，人工决策在 local/account_store.dart），组装 AppSession（含 AccountGateway 与 SecureCredentialStore，前台与后台建网关前都经 app_services.dart 的 openEduSchools 加载内置与设备自填学校，再注入 EduAdapters 的最新配置造法）、DisplaySettings（选着下载的字体包时在这里核对本机文件并注册，首帧就用上；缺了先用默认字体，同意协议与政策后再下回来，见 local/font_packs.dart）、私信 SocialService（每个应用账号一份，SocialSpaces 管库与身份）（中转未配置或格式不对时为不可用）、面对面私信 NearbyService（设备级，蓝牙插件等面对面页打开时才创建；watchNearby 让它跟着当前应用账号换读取范围，注销应用账号时 AppAccounts.onDeleted 也让它删掉并进那个账号的）、AppUpdates（没配中转或不是渠道构建时为空，渠道取 appFlavor，鸿蒙只查独立渠道）、开发者的话 DeveloperNotes（没配中转时为空）、应用账号 AppAccounts（没配中转时为空，要在应用更新与节日之前建好；用到账号的功能只认它给的当前应用账号 AppAccountRef，人工决策见 domain/app_account.dart）、节日 Festivals（登记来自 page/festival/festival_catalog.dart，抽签用当前应用账号签名，没配中转时只播动画不抽签）、挑战与积分 Challenges（跟着应用账号，没配中转时为空，游乐场不显示挑战）、联网偏好 NetworkPreference（network_mode.json，默认联网；仅本机时应用账号、经中转的私信、挑战积分与解锁、节日抽奖与健康回报不联网，解锁只认公开与下架、灰度与节日抽签按 Lv0，本机账号与记录都留着；它本身就是 AppHooks 的联网策略，人工决策见 domain/network_policy.dart 的 11-16 22:24:59 那条）与游乐场与积分的删除数据 Leisure（先删服务器上的再清本机游乐场记录与记着的等级，人工决策见 domain/leisure.dart）、灰度 Rollouts（本机随机编号与上次的配置在 rollout.json，没配中转时不联网；应用更新的自动检查按它分批）、解锁 Unlocks（清单跟着灰度配置，没配中转时为空，游戏与工具照常开着）、积分时长券 Passes（中转的 passes.json 写了才收，现在没写；没配中转时为空，人工决策见 domain/pass.dart）、今天页侧栏的常用与最近 QuickNav（quick_nav.json，设备级）与打扰时机 AppMoments；灰度 Rollouts 另作功能开关 AppServices.features 交给百宝箱与路由。
     - openEduSchools 还加载已验签的目录、插件包与授权，后台引擎只用本机文件。前台的 watchEduDistribution 在同意后与回到前台按校园日刷新。
  3. main.dart 采用极速两阶段引导（显式区分 initializing / ready / failed 三态，支持阶段 B 异常可重试恢复）：阶段 A 并行完成路径、快捷入口与开屏画作后即刻经 SplashBootstrap runApp 呈现 PaintingSplash（page/painting_splash.dart：首帧先露天空压降白屏，在画作与签名起笔前的静默窗把就绪主应用预挂至离屏槽位〔超时兜底则延至 D 落屏帧后挂载〕，全程零抢帧，写完仅停 120ms 即以 380ms easeOutCubic 溶解，点一下立即进入，超时未就绪仍保持可见等待面不露空占位，[人工决策] 在文件内；溶解完置 splashGone，打扰时机与非紧急后台钩子等它），阶段 B 在开屏画作后全并行完成日志、玻璃初始化（initializeCampusGlass）、账号库与本机账号恢复（session.restore，挂载主应用前定下代次避免路由树重建）；从快捷入口冷启动跳过开屏直达主应用（同样带初始化失败重试恢复）。安卓原生 ResumeSurfaceGuard.kt 在 onPause 异步抓半分辨率纯内存尾帧遮挡 onStop/重建期空白底色（带快照代次在配置变更/恢复后丢弃在途旧帧），并在 Surface 重建与回前台时经 superxd/native_ui 发送 surfaceWake 触发 Dart 强制首帧（scheduleForcedFrame）；runApp 之后向原生要一次低电量与省电模式状态（watchNativeLowPower），私信服务等用户同意协议与政策后再切到当前应用账号、之后跟着应用账号切换（watchSocial，已开启私信的会立即联网，仅本机时停下、改回联网接着用；注销应用账号时 AppAccounts.onDeleted 让它清掉那个账号的私信）；百宝箱的 shareVideo 接到私信分享弹层，路由把好友分享的视频交给注册表里认得这张卡片的工具（openShared）。
  4. 恢复会话后核对协议与政策（checkLegalNotice：没在首次启动弹窗里同意过的先征得同意，同意之前不联网；同意过的有实质变化时提示一次），再启动九个监听（都挂在 AppHooks 上）：watchAppHealth 记今天打开过、同意后与回到前台补发前几天的健康回报（人工决策见 domain/app_health.dart；致命错误由入口的错误出口与上次退出原因记进去，健康记录打开前先缓冲；启动档由 main.dart 在首帧上屏时记，慢帧档按帧耗时回调在内存里累加、切到后台时经 AppHooks.onHide 写盘），watchAutoSync 在同意后排好自动同步的后台任务、到期补跑（见 app_background_sync.dart），watchLocalSchedule 对账课前提醒与小组件，watchWidgetTheme 下发小组件配色（失败后下次显示设置变化时补发），watchAppUpdates 清旧安装包、同意后延迟 3 秒自动检查更新并在回前台时续做安装，watchAppAccounts 读本机的应用账号（与教务各管各的，人工决策见 domain/app_account.dart）并在同意后、回到前台时隔一天看一眼账号，watchRollouts 在同意后、回到前台时带版本号核对灰度配置（隔 30 秒，登录着应用账号时同一时机问点名；中转回复头里的版本号变了马上重取，人工决策见 domain/rollout.dart 的 RolloutSignals），watchUnlocks 在同意后才开始问这个账号能用哪些解锁、回到前台时隔一小时再问，watchMoments 启动与回到前台记今天打开过、同意后拉一次开发者的话、补抽上次没抽成的签（Festivals.refresh，登录了应用账号也补）、每次回到前台重新计这一次前台并再看一眼（信间隔不到一小时不联网）；协议弹窗与新版弹窗都由 _AccountApp 在根导航器上弹，登录页也能弹，一个提示只弹一次，协议弹窗开着时更新弹窗等它关掉。节日动画（边播边抽签，抽中的接着拆红包）、没揭晓的奖品、自动同步留下的课表冲突与新信等打扰时机的内容也由 _AccountApp 弹（_promptMoment：只在首页（底栏四个根页，未登录时是登录页）且上面没有推入页面、没有弹窗、协议已同意且没有待弹的提示、开屏走完时，停稳再弹）。
- 账号代次：SuperXdApp 以 session.generation 作 key 重建账号应用，切换账号时路由和页面内存状态整体丢弃（[人工决策] 在 app_shell.dart）。
- router.dart 门禁：会话恢复完成前停在 /boot；未登录只允许 /login、/legal 下的法务页、/toolbox 与已注册工具及其快捷入口、/playground 与各游戏的路由（[人工决策] 在文件内）；游乐场首页、消息页从这里拿到「去登录应用账号」回调（推入应用账号页 pushAppAccountPage，没登录教务也能进）；已登录访问 /login 回到 /today；锁着的游戏与隐藏的工具（解锁，规则见服务端 src/modules/unlock/unlock_rules.ts）连同快捷入口回到各自首页；游乐场一直能进（仅本机时没有挑战分段）；底栏壳有今天、服务、消息、我的四个分支，外包 LegacyImportGate；课表、成绩、切换账号、法务页、百宝箱与游乐场推入根导航器；今天页侧栏与搜索的入口目录也在这里汇总（学业、百宝箱含子模块与快捷入口、游乐场各游戏与几个设置页，显隐同门禁，进了登记的页面记进侧栏的最近，人工决策见 page/side_drawer.dart）。
- app_session.dart：把 AccountAccess 的账号变化转成路由刷新并暂存一次性提示；expire 只让发起时的那个代次失效，旧页面不能误登出新账号。
- app_diagnostics.dart：鸿蒙开发者模式额外记录系统卡顿计数，独立于异常退出。鸿蒙 Profile 构建记录无页面内容的转场起止标记，供 device_walk.py 对齐上屏时间。开发者模式的接线（[人工决策] 在文件头）：运行环境 appEnvironment（开发者模式第一次开着时才读）、按设置切换 campusDiagnostics 与卡顿内存统计（每 10 秒汇总、有慢帧才记）、前后台与页面切换记录（watchDeveloperMode 返回清理句柄供启动失败回滚撤回监听与生命周期观察者；watchRoutes 只记 go_router 的路径；命令式推入的页面由 theme 的 CampusPageRoute 按页面类名记推入与返回），切到后台时把日志写盘；recordExitReasons 每次启动记系统给的上次退出原因（异常的平时也进错误记录，异常的时刻另交给健康回报）；TextSizeWatch 在开发者模式下记字号状态（屏宽、像素密度、系统与应用字号、粗体、字体、推荐上限与会改排处），开着记一条、变了停 1 秒再记，当前这组进诊断摘要（[人工决策] 在类上，为优化字号推荐）。悬浮开发者工具由 app_shell.dart 的账号应用外壳套上（page/developer_page.dart 的 DeveloperOverlay）。开发者模式只多记日志、多给调试工具，不改任何业务行为。
- app_shortcuts.dart：鸿蒙工具卡与小艺经 nav.* 白名单直达课表、成绩、视频解析和学习通签到，纯跳转不返回业务数据。app_shell.dart 在协议同意后提示拖入内容。常用功能快捷入口的接线（人工决策在 toolbox/express/express_page.dart 的 _openIdentity）：把百宝箱注册表里登记的入口（ToolboxShortcut）画成自适应图标，经 device/app_shortcuts.dart 交给系统（长按应用图标的菜单、添加到桌面）；点了入口要去的页面记在 pending，账号应用等会话恢复好、回首页（今天或登录页）并推入（不在首页时两步在同一帧里做，只走一次转场，11-23），返回就回到首页。入口 id 是「工具 id.入口 id」、页面是 /toolbox/工具 id/入口 id，已发布的 id 不要改（桌面上的快捷方式按它找回页面）。测试在 app_shortcuts_test.dart（发布、后台点入口、添加到桌面、回首页与推入一帧做完）与 account_lifecycle_test.dart（冷启动直达与门禁）；原生 AppShortcuts.kt 只有设备实测。
- app_background_sync.dart：鸿蒙开库前并行等原生 claimHeadless 与端口交接，未取到锁时 main.dart 的启动重试重新申请，后台入口先问 ready 再同步。自动同步的接线（人工决策在 domain/auto_sync.dart；同一时刻只有一份引擎用账号库的人工决策在文件头 11-19 那条：sqflite 全进程只有一条原生线程，两份引擎各开连接互等锁会永久卡死）：前台一启动、开账号库之前就登记（同意协议与政策之前只登记，不接同步转交），后台那份自己跑着时前台先让它停下、关好账号库再开（HeadlessClaim）；系统后台任务每次另起一份 Flutter 引擎跑入口 autoSyncDispatcher，应用开着时经 IsolateNameServer 登记的端口交给前台那份同步（不让两份引擎同时动账号库、抢教务会话），应用不在时自己开账号库跑一轮（启动时只用本机会话恢复 restoreLocalSession，恢复不了就算了、不清活动账号；同步中遇到登录过期，记住了账号的照常自动重登一次再重放，用户 11-09 允许，隐私政策第二节写明），用户打开应用（前台登记了端口）就在下一检查点让给前台；每次任务有时限（iOS 25 秒、安卓 8 分钟，安卓被系统叫停也停），到点停在检查点；安卓叫停后等 3 秒，这一轮还没停下就收回它开的账号库连接（进行中的事务回滚，人工决策在 local/account_store.dart 的 release）再交还引擎；任务结果一律报成功，不交给系统的失败重试。watchAutoSync 决定时机：同意协议与政策之后，恢复会话、切换账号或退出时重读设置并排好或撤掉后台任务，回到前台时到期就补跑。后台那份只写账号库，课前提醒与小组件等下次打开应用时再对账（两者的原生通道只注册在前台引擎）。交给前台与自己跑一轮的逻辑测试在 app_background_sync_test.dart（前台没准备好时这次不跑、前台要回账号库与过期登记、交出去、过期登记撤掉重登、没同意不联网、恢复不了会话就跳过、到期跑一轮记结果、前台登记或过时限就让、叫停后收回连接），WorkManager 调度与原生只有设备实测。
- 页面从路由拿到 isAccountCurrent 与 onSessionExpired：异步结果回来后先确认仍属当前账号，再写界面。
- 编排（CampusSync、CampusReminders、CampusWidgets、AppUpdates）见 lib/application/CLAUDE.md。

# 跨模块不变量（改动前逐条自查）

1. 账号隔离：账号身份是教务来源 URL 加教务确认的学号；每个账号按身份哈希用独立的 SQLite 库并校验 owner；账号索引库只存账号列表、活动账号指针和旧库认领记录。切换、退出、导入都经 AccountGateway 的切换锁，旧上下文先停止接收新请求并等在途请求结束。
2. 网关不抛异常：CampusGateway 的所有方法都返回 GatewayResult，失败带一个在 domain/gateway_code.dart 登记过的错误码。页面与同步只按错误码分支，message 只用来展示；新错误码先登记再使用。
3. 会话失效：拿到 SESSION_EXPIRED 立即停止后续请求并交给 onSessionExpired。开启了记住账号时 AccountGateway 自动恢复登录一次并重放这次请求，恢复失败或重放后仍失效就不再自动恢复；恢复时教务连不上只报原错误、不算失效。启动只用本机数据，不访问教务（人工决策在 account_gateway.dart 的 restoreSession）。
4. 同步不误覆盖：教务页面只有明确的无课、无成绩语义才当空结果，权限、维护、截断或无法识别的页面一律报错并保留本地数据；本地已有自定义课表版本时，手动同步进合并页由用户选（三方合并，基准是最近一次教务同步的版本），自动同步一律不覆盖、留到打扰时机问；采用其他学期的作息须用户明确确认，普通同步不改变已有的作息绑定。
5. 课表版本：编辑、恢复和确认覆盖都带 expectedRevisionId，在同一事务里核对当前 head，不一致返回 REVISION_CONFLICT；每学期版本数有上限，当前 head 与最近一次教务基线受保护（规则见 lib/domain/CLAUDE.md）。
6. 时间：绝对时刻一律存 UTC 的 ISO 字符串；校园时区只在 domain/campus_clock.dart 的 campusTimeZone 一处定义，今天、周次、倒计时等业务日界都经 campus_clock 计算；展示时间用 formatCampusRelative（按远近写到分钟）。
7. 凭据：用户明确勾选记住账号且认证成功后才写入系统安全存储（关闭后在账号页重新开启也要先登录核对成功）；业务 SQLite、账号索引和日志一律不存密码；用户关闭记住账号或主动退出时立即删除凭据。应用账号的密码与恢复码在本机用中转公钥封装后才发出，中转只存 scrypt 哈希；教务密码与摘要都不出手机（人工决策见 domain/app_account.dart）。
8. 设备级数据：教务插件目录、签名插件当前与上一版本、待办和同意记录属于设备。百宝箱、下载任务、游乐场的本机成绩与联网偏好、显示设置（配色、字体、字号、深浅色、玻璃、自定义壁纸）与下载的字体包、学习通账号与收藏、住理生活与胖乖生活账号、应用更新的检查记录与下载中的安装包、协议与政策的同意与已读修订号、开发者设置与本机日志都属于设备，切换教务账号时保留。私信身份与好友 11-14 起属于应用账号（每个应用账号在这台手机上一份，见 lib/social/CLAUDE.md），切换或退出教务、退出应用账号都不清本机，注销应用账号才清。面对面私信的身份与库属于设备（并进应用账号的好友只在登录那个账号时显示，注销时删）。
   - 系统安全存储的每个命名空间（记住账号、私信身份、应用账号、学习通、拼多多、住理生活、胖乖生活、手写文档）、本机日志目录、下载的字体包目录 font_packs、教务插件目录 edu_plugins 与开发者设置 developer.json 都排除出云备份与设备迁移，新增命名空间要同时加进两份备份规则，iOS 上还要给同名的 IOSOptions（仅本机级别），排除的目录同步加进 main.dart 的 excludeFromBackup，test/legal_page_test.dart 守护。
   - 桌面小组件显示的是当前账号的课，跟着账号切换，退出登录即清空；只有它的配色跟随设备设置。
   - 自定义壁纸只经系统照片选择器读用户选中的一张，复制到应用私有目录，不上传、不申请存储权限。
   - 百宝箱不读取教务凭据或 cookie；学习通密码与 cookie 只进系统安全存储，本机不存签到记录。学习通的原始设备信息与 OAID 只在登录、补用户信息时现取，加密后只发给学习通，不落库；账号另存随机设备标识、使用机型与设备码，随代签包分享。
   - 私信身份私钥只在系统安全存储，私钥与私信库（social.db 与 social 文件夹）都排除出云备份与设备迁移；只有用户「关闭私信」（先删服务端设备，再清本机）或注销应用账号（服务端连带删）才删除。
   - 百宝箱有本机数据的工具可在首页「清除数据」（工具自己删库与凭据，框架撤同意记录），已导出的文件与上游服务器上的数据不动；工具只在 toolbox_catalog.dart 一处登记。
   - 第三方解析来源逐个来源、按授权版本单独征得同意，自动模式只尝试已启用且已同意的来源。
   - 开发者的话的本机记录（最近的信、读过与弹过的编号）与节日的本机记录（近 30 天打开过的日期、播过抽过的节日、奖品）属于设备；节日抽奖要登录应用账号、按人只抽一次（人工决策见 domain/festival.dart）。
9. 对外网络：
   - 教务目录与包由 device 层经 CampusHttp 拉取，中转失败后回退 GitHub Pages（huverse.github.io），未配中转也可用 Pages。仅本机时停自动刷新与更新，用户手动下载仍可用。
   - 每个外部请求都有显式超时与响应上限，只发必要字段；具体数值写在所属模块（教务 edu、解析 toolbox、代签 chaoxing、电影院 cinema、私信 social、应用账号与它签名的节日抽签、挑战、解锁等 relay、应用更新、开发者的话、灰度配置、诊断包上传与字体包下载 device）。
   - 除会话自动恢复后的一次重放、时钟偏差校正后的一次重发、私信中转不认这台设备时重新挂到应用账号后的一次重放外，不自动重试；学习通明确设备码冲突或人脸确认时各至多一次续提、新线路只读请求的回退见 chaoxing 模块索引；私信收取的长轮询是持续接收通道，失败后退避继续；自动同步按间隔来，没连上网的隔 15 分钟后再试，都不算重试，后台任务也不交给系统重试。
   - 教务默认只在用户点同步时访问；自动同步是用户开启后的例外（默认关闭），登录过期时只暂停、不转登录页。
   - CampusSync 每个实例内按顺序逐项请求，今天页和成绩页各持有一个实例；成绩同步与其他教务网络请求互斥（SYNC_BUSY）；教务限流时报 RATE_LIMITED，本轮立即停止。
10. 数据保留：新增只增不删的数据，必须同时给出上限或清理策略，写进所属模块 CLAUDE.md；服务端信箱与设备的保留见 server/README.md。
11. 日志：只经 domain/campus_log.dart 的 campusLog 输出，应用入口必须注入 debugPrint 才进 logcat；格式为 [模块] action=... errorType=...，错误附完整堆栈；不写原始 HTML、链接、凭据与实名信息。由 test/project_structure_test.dart 守护。
    - 同一份输出另写进本机文件（local/diagnostic_log.dart）：平时只记错误，开发者模式记全部；保存期限与掩码规则见 lib/local/CLAUDE.md，隐私政策第十三节与附录三同步写明。
    - 只在开发者模式下才有意义的诊断记录（请求耗时、页面切换、卡顿内存）先看 campusDiagnostics，对外请求统一经 campusRequestLog 记，只记路径、不记域名与查询串。
    - 新模块接入开发者模式：日志照常走 campusLog、错误带 errorType= 或堆栈即自动进本机日志与错误记录；对外请求一律经共用内核 domain/campus_http.dart 发（超时、响应上限、取消与 campusRequestLog 都在那里），不再手写封装、也不用 Flutter 自带的 Image.network 与 NetworkImage（百宝箱的小网络图用 toolbox/toolbox_image.dart），还没迁过来的 iOS 下载传输自己调 campusRequestLog（test/project_structure_test.dart 守护）；新页面优先挂 go_router 路由（按路径记），命令式推入的页面经 CampusPageRoute 按页面类名记推入与返回。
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
- 文字最小 14px；带浮动标签的输入框，上方间距随字号缩放（campusFieldGap）。
- 同一行混排不同字号：汉字按行中线对齐，不按基线或底边；数字连单位按基线，整组和别的字排一行时按单位那行定高（strut），别让大数字把单位压下去；同字号的字必须在同一条基线上（11-11、11-26 两次截图指出）。
- 提示条一律 showCampusToast，停在底栏与页面底部按钮上方，点一下或划一下就收起、四周留白点穿；页面底部常驻的栏或主按钮包 CampusToastAnchor（规则见 theme/campus_transitions.dart 的人工决策）。没有可见结果的操作（清缓存、收藏等）点完要有提示条。
- 节日动画、新信这类不是用户要的内容只在打扰时机出现：上下课前后的安静期、从快捷入口进来的那次前台都不出现，每次回到前台最多一件（规则见 domain/interruption.dart 与 application/app_moments.dart）。

# 改动前检查清单

1. 读本文件和涉及目录的 CLAUDE.md，确认改动落在哪一层、依赖方向是否允许。
2. 在涉及的文件及其调用方检索人工决策：grep -rn 人工决策- lib test android/app。修改带标记的代码前，先请用户确认该决策仍然有效；用户新确认的决策，在代码处加 [人工决策-北京时间] 注释（TZ=Asia/Shanghai date，精确到秒）。
3. 查自动记忆（MEMORY.md 索引）里的相关主题：授权边界、验收证据、被否决的视觉方案、设备证据、百宝箱第三方结论、版本控制与发布。
4. 对照上面的跨模块不变量逐条自查。遇到业务取舍，先向用户说明，并给出方案让用户选择。
5. 改完后验证：flutter analyze 加所涉模块 CLAUDE.md「测试」一节列的测试，必要时全量；影响界面或运行行为的改动要在模拟器上看实际效果；提交前确认 pubspec.lock 没变。
6. 同步索引与记录：新增、删除、搬迁文件，或改变职责、流程、库表、限额时，在同一提交里更新最近的 CLAUDE.md；在 CHANGELOG 的 Unreleased 下记一条。

# 测试

- 原生鸿蒙开发与走查见 docs/ohos.md。前台宿主 EntryAbility.ets 为 Impeller 开启并行字形光栅化，按引擎的批量门槛调度。tool/ohos 的 flutter_ohos.sh 在退出时恢复主工程依赖配置，使用独立 SDK 和覆写。ohos_walk_catalog_test.dart 校验路由、门禁和静态快捷入口与工具注册表一致，device_walk.py 通过 hdc 检查前台并走查（terms、cipher 可单测协议和密码破译），frame_metrics.py 对齐 Flutter 各阶段、图层提交和上屏时间，walk_report.py 输出逐路径报告并分列首间隔与后续间隔。revisions.env 固定两份 SDK 源码提交，check_lock.py 只比较 OHPM 外部包，test_check_lock.py 覆盖路径与包校验。sandbox.py 在独立副本创建旧版写入和新版恢复两组 HAP，分阶段核对模块与版本号，OpenHarmonyTestRunner.ets 只在独立包内执行 Hypium 存储测试，run_sandbox.py 一次安装独立包的两个模块，核对版本、覆盖和 Hypium 结果，test_sandbox.py 验证隔离与失败判定，test_vault.mjs 用模拟存储执行迁移和并发回归。check_hap.py 检查 Release HAP 的体积预算、未用模型和明文 HTTP 地址，保留内置教务与回环。test_device_walk.py、test_flutter_ohos.py 和 test_check_hap.py 由鸿蒙工作流运行。test_orientation.mjs 核对折叠、分屏和影片方向恢复。test_work.mjs 模拟前台替换、停止和文件锁交接，独立包 suite 的 backgroundHandoff 核对真实插件与合成停止回调。
- release_cleanup_test.dart：在临时目录执行发版工作流的 rsync 清理命令，核对教务发布目录、当前安装包与字体保留，过期文件删除；需要本机有 bash 和 rsync。
- 改哪个模块先跑该模块 CLAUDE.md「测试」一节；全局规范测试 project_structure_test.dart（分层（含 export、不许相对导入）、同层工具与游戏互不依赖、日志、请求记录、索引登记）与 code_conventions_test.dart（setState、IconButton tooltip、路由、lib/theme 以外不用 Material 的筹码加载圆环与下拉刷新、页面滚动区渐隐与不包 SafeArea 底边、顶栏玻璃圆钮、toImageSync 只用于云雾贴图、内嵌网页拖动归网页、界面文案长度、界面文案引号用「」、「甲 · 乙」说明行按项换行、字号与间距字面量只许减少），每次都跑。改发版工具或 CHANGELOG 版本节时跑 release_changelog_test.dart。
- 基准图 golden_test.dart：登录、服务、我的、界面、成绩、百宝箱（含左滑露出的按钮）深浅两套，只在 Linux 上比、容差万分之一；改了样子是有意的，看过 test/failures 的差异图（CI 失败时是产物 golden-failures）再 flutter test --update-goldens test/golden_test.dart 重生成一起提交。界面库升级与主题改动都靠它把关。
- 共用的测试支撑：flutter_test_config.dart（test 下每个文件的入口配置，游乐场快得不正常的门槛按真实时间算、测试里默认关掉）、fixture_campus_gateway.dart（合成数据教务网关，读 assets/fixtures）、page_fixture_support.dart（整应用页面测试的合成账号与教务数据）、toolbox_test_support.dart、form_layout_support.dart、text_fit_support.dart（扫一屏文字的裁切、孤字与单独成行的标点）、app_update_fakes.dart、content_signing_support.dart（测试用签名钥）、fake_relay.dart、chaoxing_fake_server.dart、chaoxing_fake_hub.dart。
- CI 把全量测试按文件大小分 4 片并行、带覆盖率跑，汇总作业 Flutter analyze and test 合并四份覆盖率后由 tool/coverage_check.dart 算 lib 的行覆盖率，低于工具里的门槛就失败（[人工决策] 在 ci.yml）；本机复现先 flutter test --coverage 再 dart run 它。CI 与发版里会触发原生构建钩子的命令经 tool/ci_native_retry.sh 跑：sqlite3、wxscan 的 TFLite 与 libmpv 预编译库按版本缓存，只有它们下载失败时才整条重跑，最多 3 次；各包钩子的结果另按 pubspec.lock 缓存，依赖没变时 wxscan 不再现装 Rust 工具链、现编。Android build 编完开发包的 arm64 profile 包后由 tool/apk_size_check.dart 查体积预算（超了失败，有意变大在同一个 PR 里调高预算并写原因，口径见文件头）。Relay server test 同样带覆盖率跑服务端测试（npm run coverage），报告是产物 relay-coverage，先不设门槛。
- edu_plugins/kingo：GPL-3.0-or-later 的青果 JS 参考插件，清单与纯 JS 源码；对拍在 edu_script_kingo_test.dart，共用配额在 edu_script_pacing_test.dart。
- ios_engine_smoke.dart：iOS CI 模拟器入口先加载 JS 引擎求值再进正式 main，失败退出；复用原调试构建，正式包入口不变。
- edu_runner.dart：用合成样本离线运行脚本的全部能力，差异带位置与掩码预览，预期失败用单行结果；edu_runner_test.dart 验证请求匹配、预算和输出契约。
- edu_types.dart：从 platform.md 生成 types/edu_plugin.d.ts，CI 检查产物是否过时。
- edu_repository.dart、edu_scan.mjs、edu_stage.dart：适配仓库共用的投稿检查、目录准备和公网核对工具，运行方式见文件头。edu_scan_test.mjs 检查错误位置与敏感值隐藏，服务端 CI 安装依赖后运行。
- edu_plugin_pack.dart：本机插件目录确定性打包，校验 .sxdedu 文件范围与大小；运行方式见文件头。
- tool 下其余是手动入口，不进 CI（发版三个工具由发版流水线调用），运行方式见各文件头：
  - 访问真实服务，只在授权环境与授权账号上手动运行：verify_edu.dart、verify_grades.dart（教务）、verify_chaoxing.dart（学习通，输出脱敏）。
  - 经真实中转、只用合成数据：verify_social.dart、verify_chaoxing_pack.dart。
  - 设备与原生验证：verify_toolbox.dart（原生下载导出）、verify_chaoxing_map.dart（网页版高德选点，要 SUPERXD_AMAP_WEB_KEY 与 SUPERXD_AMAP_WEB_SECRET）、motion_release_test.dart（发布包的图标字体）、android_smoke.sh（安卓模拟器启动冒烟，模拟器要用真显卡；CI 没有显卡跑不了）。
  - 诊断包：open_diagnostic.dart（解开用户上传的诊断包、生成开发者密钥对，只读写本机文件）。
  - 发版：release_changelog.dart（从 CHANGELOG 取更新说明与 Release 正文，正文模板 release_body.md）、release_manifest.dart（生成更新清单并按架构签名，鸿蒙渠道核对 Release HAP 后只签测试页）、content_signing.dart（清单、开发者的话与灰度配置的签名，以及签完按客户端内置公钥再验一遍的 check-release、check-notes、check-rollout、check-flags；私钥在仓库外，人工决策见 lib/device/signed_content.dart），开发者的话流水线另用它与 developer_notes.dart；灰度配置不在仓库（人工决策见 lib/domain/rollout.dart 文件头 11-16 那两条），维护者本机用 rollout_publish.sh（调 rollout_config.dart 签出第 1、2 版两份并核对、传中转、公网核对）。
  - 电影院：cinema_rules.dart（把维护者本机的私有规则包签成中转用的 cinema.json，规则包不进仓库）与 cinema_publish.sh（签名、核对、上传、公网核对，用法见文件头）；content_signing.dart 另有 check-cinema。
  - 挑战：challenge_vectors.dart（生成双端判定向量 server/test/vectors/challenge_judge_v1.json，规则改了就重跑；本机对拍可加 --seeds）、challenge_bank.dart（用保密种子 CHALLENGE_BANK_SEED 出题库，连同仓库 challenge/config.json 由流水线 challenge.yml 传到中转发布目录的 challenge 下，中转热加载）。
  - 扫码：qr_night_sim.py（夜间扫码离线评测：按相机成像合成夜里的取景帧，用同一个 zxing-cpp 比较曝光策略与判暗信号，Python，用法见文件头）。
  - 生成与演示：painting_colors.dart（开屏画作清单里的尺寸与天空色，加画时跑）、readme_demo.dart（README 截图）、font_previews.dart（字体预览图）、font_subset.py（字体裁剪：Maple 与衬线字体包按 tool/font_charset.txt 裁，侧栏字样的 Newsreader 斜体只留「SuperXD」七个字母，逐字节可复现，用法见文件头）、schedule_smoke.dart、glass_preview.dart、motion_preview.dart。

# 已知约束

- 平台：Android 最低 Android 11（系统 SQLite 3.28，原因与守护见 android/app/build.gradle.kts 的人工决策），验证以模拟器（API 36、API 34）为主，只在少数真机上走过部分功能。原生通道在 android/app/src 下（入口 MainActivity.kt），各自登记在使用它的模块 CLAUDE.md。
- 屏幕方向：shell_layout_test.dart 还覆盖鸿蒙 API 切换、窄窗到大屏尺寸变化与无障碍布局。鸿蒙手机全屏默认竖向，横片全屏例外，平板、展开折叠屏与多窗口交给系统。安卓主界面锁竖屏、iOS 只竖屏（[人工决策] 在清单的 MainActivity；Android 16 起系统对大屏设备会忽略这个设置，属正常；test/shell_layout_test.dart 守护）。
- iOS：宿主在 ios 目录（入口 ios/Runner/AppDelegate.swift；小组件与实时活动的扩展在 ios/CourseWidgets，两边共用的在 ios/Shared；最低 iOS 16 与渠道配置的人工决策在 ios/Podfile），原生代码同样登记在使用它的模块 CLAUDE.md。本机是 Linux、没有 Mac，iOS 只在 CI 里编译（正式包与模拟器调试包的启动冒烟两台 Mac 同时跑、由 iOS build 汇总，冒烟截图在产物 ios-simulator-smoke，[人工决策] 在 ci.yml），产物是未签名 ipa，测试者用全能签加自己的证书签名安装（人工决策在 ci.yml）；没有模拟器与本机调试，iOS 结论只认用户 iPhone 上的结果。系统启动图只铺默认配色的底色（LaunchBackground）；应用自己的隐私清单 ios/Runner/PrivacyInfo.xcprivacy 登记原生代码用到的需说明理由的接口（现在只有 UserDefaults），新增这类接口时同步。ATS 只开本机网络（NSAllowsLocalNetworking，电影院的系统播放器经本机代理取清单，[人工决策] 在 Info.plist，test/legal_page_test.dart 守护），公网照旧受 ATS 保护。iOS 适配 11-19 用户确认已完成，原生能力与安卓对齐（小组件与实时活动在扩展里，证书只绑一个应用 ID 时签不进、去掉插件即可）；逐项真机结论以用户 iPhone 的回报为准。
- 安卓上退出再进入会新建 Flutter 引擎而进程还在，sqflite 的原生连接不随引擎关：前台的本机库一律单实例打开并显式写回滚开关，后台引擎被叫停时收回自己的连接（人工决策在 local/account_store.dart，test/account_store_test.dart 守护）。
- 鸿蒙原生 network_config.json 仅放行内置教务和影院回环，组件与版本限制见 docs/ohos.md。安卓明文 HTTP 只对教务、中转与本机代理的回环地址 127.0.0.1 放行（系统播放器 ExoPlayer 经电影院的本机代理取清单）：清单引用的网络安全配置由 android/app/build.gradle.kts 构建时生成（教务地址写在脚本里，同内置学校配置；中转取构建参数 SUPERXD_RELAY，是 http 才放），其余原生网络一律 HTTPS；Dart 的请求不受它管。test/legal_page_test.dart 守护。
- 对外开放文件只经两个 FileProvider：CalendarFileProvider（缓存 calendar_export 文件夹）与 AppUpdateFileProvider（缓存 app_update 文件夹，清单声明 REQUEST_INSTALL_PACKAGES）。
- release 包开启 R8：接入不带混淆规则的原生 SDK 时要在 android/app/proguard-rules.pro 写 keep 规则，jar 里的组件还要自己在清单里声明（现在没有这类 SDK：原生高德 11-10 随地图改网页版删掉，test/legal_page_test.dart 守护它与规则同进同出）。CI 另编开发包的 arm64 profile 包（Android build，11-19 起是必需检查；没有模拟器冒烟，软件渲染下模拟器会崩）；release 包与 R8 只在发版流水线构建，正式发版前可先试跑，用试跑产物在 arm 设备或带 ARM 转译的模拟器上走一遍原生功能。
- 暂不改动的事项（只被测试使用的公开方法、性能观察项、单校写死）记在对应模块 CLAUDE.md 的关键规则里，改动前先看。
