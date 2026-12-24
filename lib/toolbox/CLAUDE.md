# toolbox 百宝箱

定位：设备级工具集，不需要教务登录，只依赖 domain 与 theme，不依赖教务相关的任何层，不读取教务凭据或 cookie；切换账号时下载任务不销毁。顶层模块包括视频解析与下载、学习通签到、快递（拼多多身份码与快递查询）、电影院、漫画、生活（校园生活服务的子模块列表，现在有住理生活与胖乖生活；电影院、生活与住理生活 11-27 起不经功能开关，胖乖生活保留默认开启的远程收回开关，人工决策见 domain/feature_flags.dart）与实验室（id lab，专门收纳测试性功能的子模块列表，本身不挂开关、一个看得见的实验子模块都没有时自动隐藏；当前子模块有手写文档 lab.panache，对接 Panache，开关 toolbox.lab.panache 默认开启、保留远程收回）。工具可以带子模块（规则见 toolbox_module.dart 的人工决策）。学习通的文件与规则在 chaoxing/CLAUDE.md，快递在 express/CLAUDE.md，电影院在 cinema/CLAUDE.md，漫画在 manga/CLAUDE.md，住理生活在 life/zhuli/CLAUDE.md，胖乖生活在 life/pangguai/CLAUDE.md，手写文档在 lab/panache/CLAUDE.md（生活与实验室下面的子模块各自同层互不依赖，test/project_structure_test.dart 守护，生活共用的放生活根目录），download、short_video 两个子目录与生活根目录的共用件登记在本文件。

# 文件职责

- toolbox_catalog.dart 经影院的共享入口打开公开番单。channel_file_publisher.dart 复用文件通道进行系统文本分享，鸿蒙碰一碰只在分享预览内生效。
- toolbox_catalog.dart 经工具门禁分发一起看邀请。toolbox_models.dart 的 MangaBookTarget 从路由接收原作书名和 Bangumi 编号，解锁后再定位。
- toolbox_runtime.dart 分别接收影院模式偏好、动漫工作区工厂、界面绑定和播放入口。动漫走独立队列，见 cinema/CLAUDE.md。
- toolbox_module.dart 的 ToolboxShortcut.flag 由路由、侧栏与桌面入口共同核对，关闭后回到所属工具。电影院保留原有两个分段。

- 框架：
  - 漫画的图源凭据、追踪授权、WebDAV 凭据和密钥、私有备份、签名仓库、扩展及偏好、私有离线章节与缓存随本工具清除。外部存储只解除绑定。入口与清除提示见 toolbox_catalog.dart，私有下载队列和工作区见 manga/CLAUDE.md。
  - toolbox_runtime.dart：设备级组合根 ToolboxRuntime。卡片分享 shareCard、漫画文件选择器 mangaFilePicker、授权回调 mangaOAuthCallback、验证窗口 mangaChallengeBridge、续读卡 mangaWidget、窗口端口 displayOrientation 与漫画工作区工厂 openMangaWorkspace 由 app_shell.dart 注入，测试可省略。在应用支持目录的 toolbox 子目录下打开 toolbox.db、资源目录与下载目录；组装下载管理、后台传输与文件导出这些公共能力，不替任何工具组装业务对象；跟随前后台恢复下载。注册表由组合根传入，工具服务经 runtime.service 取用、退出时按接口统一关闭，打开失败不留缓存；提供 preparePreloadModules 按注册表 preload 声明在闲时打开服务、warmTextSamples 汇总已就绪 ToolboxWarmable 服务的字形预热样本，避免应用外壳耦合具体工具内部实现。组合根注入的能力：relayUrl（中转地址，只来自构建参数）、shareVideo（分享给好友，为空不显示入口，百宝箱不感知私信）、pickImage 与 pickImages（取图，缓存副本用完必须 discard）、扫码（给了 then 时扫码页直接换成要去的页面）、campusTimetable（本应用课表今天的课，只读，给学习通推断正在上的课；为空当没有课表）、pinShortcut（把工具登记的快捷入口放到桌面，系统不支持或测试时为空，页面据此不显示「添加到桌面」）、cinemaRules 与 versionCode（电影院的片源规则包，中转下发、device 层验签后的载荷，与本机构建号；没配中转时为空）、passes（积分时长券，人工决策见 domain/pass.dart；为空都不拦）、features（功能开关，同百宝箱首页与路由那份，工具里灰度中的一部分按它问，如电影院的解析；为空按各开关 fallback 判定）。
  - toolbox_catalog.dart：工具注册表 toolboxCatalog，工具与子模块只在这一处登记（名称、图标、页面、资源、服务与快捷入口），路由按这里的 id 生成免登录的工具路由与快捷入口路由；工具 id 全处统一（路由、服务、同意记录同一个 id，[人工决策] 在文件头）。电影院的 children 是首页的找片与解析两段，生活的 children 是它的子模块（住理生活 life.zhuli、胖乖生活 life.pangguai，后者登记开关 toolbox.life.pangguai），实验室的 children 是测试性子模块（手写文档 lab.panache，登记开关 toolbox.lab.panache）。
  - toolbox_module.dart：ToolboxModule 描述一个工具或子模块：id、名称、图标、页面构造器（由框架列出子模块的父模块不给）、可选的按需资源、可选的服务打开函数 openService（登记了就要给 clearedData 写明清除数据会删什么）、可选的好友分享卡片入口 openShared 与常用功能的快捷入口 shortcuts（ToolboxShortcut：工具内唯一且不改的 id、名字、图标与直达的页面；长按应用图标的菜单与「添加到桌面」都按它生成，接线在组合根 app_shortcuts.dart，谷歌建议全应用不超过 4 个），灰度中的工具登记的功能开关 flag（开着才显示与能进路由）、可选的列表顶部提示 notice（如实验室的实验性功能提示），以及子模块 children（[人工决策] 在类上：子模块 id 写成「父 id.子 id」、路由按点分层；父模块不给页面时框架列出子模块、子模块各有路由，给了页面时自己摆子模块、子模块没有路由）。树的工具函数 toolboxPath、toolboxTree、toolboxRoutable（有自己路由的）、toolboxClearable 与 toolboxClearedData（清除父模块时按子模块逐个清、逐个写）。ToolboxServiceContext 是框架交给工具服务的公共能力。
  - toolbox_page.dart：百宝箱首页 ToolboxPage（给了 parent 时是这个父模块的子模块列表，标题是父模块的名字，同一套卡片与左滑，一个都看不见时写「暂时没有可用的功能」）：有按需资源的工具可「卸载」，有本机数据的工具（自己或子模块登记了 openService）可「清除数据」；入口只有卡片左滑露出的圆角按钮（卡片右侧一律「›」，读屏操作菜单里有同一操作），点了须确认，同一时刻只开一张（人工决策见 _tile）；隐藏的工具（解锁 toolbox.<工具 id>，子模块是 toolbox.<父 id.子 id>，toolboxUnlockId，规则见服务端 unlock_rules.ts）对当前账号锁着时不显示入口，组合根经路由注入 UnlockAccess；灰度中的工具开关没开不显示（FeatureGate，同经路由注入）；由框架列出子模块的父模块一个看得见的子模块都没有时也不显示。首页与路由同一规则 toolboxVisible；路由门禁 toolboxRedirect 让看不见的那一层回到它的上一层。
  - toolbox_models.dart 定义取图回调 ToolboxImagePick、ToolboxException、ToolboxCancellation、ToolboxResource、ToolboxDownloadRequest、ToolboxDownload 及其状态机。下载管理原样存取工具附加的 origin。
  - 公共接口有 ToolboxTransfer、ToolboxFilePublisher、ToolboxService（close 与 clearData）及可选字形预热接口 ToolboxWarmable。
  - toolbox_store.dart：toolbox.db：downloads（下载记录）、consent（按来源与版本记录同意，清除工具数据时按工具 id 撤销）、resources（已装的按需资源）。旧版本的 toolbox_preferences、parse_history 属于短视频，由短视频库打开时搬走后删表。
  - toolbox_resource_manager.dart：重型按需资源的安装、校验（版本、sha256、字节数）与卸载；每个工具只留当前版本，卸载只删本工具的资源、不删用户已导出的文件。
  - toolbox_image.dart 的 ToolboxRemoteImage 按模块和 publicOnly 共用 CampusHttp，测试客户端用完即关。限并发与播放优先的人工决策见类头和 ToolboxImageGate。并发、时限与响应上限见 concurrency、timeout、limit。
  - 小图逐跳检查公网 HTTPS，排队后、跳转前和交付前重查 canRequest。按实际显示尺寸解码，失败移出图片缓存，不自动重试。临时目录按模块限量缓存，每 _diskCheckWrites 次写入或预计超限时复核。diskCacheBytes 和 clearDiskCacheOrThrow 按模块统计与清理，旧请求不能回填。
  - 禁止用 Image.network 和 NetworkImage，见 project_structure_test.dart。传输隔离和排队撤权见 toolbox_image_test.dart。
  - toolbox_url.dart：toolboxPublicUrl 只接受公开的 http 或 https 地址（拒绝本机、内网、带凭据或非标准端口，anyPort 时不限端口（电影院的媒体地址），长度上限 8192；地址判定用 domain/campus_http.dart 的 campusPublicAddress）；shortVideoInput 从分享文案中提取唯一的作品链接。
- life 生活根目录（子模块共用，子模块之间不互引）：
  - life_money.dart：金额换算 lifeCents（数或十进制文本按文本换成分、四舍五入，不经浮点）与 lifeYuan（分写成两位小数的元）。
  - life_alipay.dart：支付宝付款端口 LifeAlipay 与插件实现 TobiasLifeAlipay（tobias，内含支付宝 SDK；结果码只作提示，到账只认服务方；iOS 回调不一定回得来，各子模块回到前台也去查）。
  - life_http_brake.dart：各子模块统一的请求策略（11-28 用户选「都照住理：不限并发」，[人工决策] 在文件头）：不排队、不限并发、不固定间隔，超时与上限各子模块给、不自动重试；空闲连接留 lifeKeepIdle（50 秒，挑档位再下单的停顿后不用重新握手）；刹车 LifeHttpBrake：回 403、405、429 就停这个域名 30 秒（11-28 用户由 15 分钟改来），期间在本机直接拒掉、提示写还要等几秒。
- download 下载：
  - toolbox_download_manager.dart：通用下载管理 ToolboxDownloadManager，不认识任何工具的数据（[人工决策] 在 enqueue）。按工具 id 与 identity 加每项 id 去重；负责入队、暂停、继续、取消、校验、导出与清理，clearTool 清除一个工具的下载数据（已导出的文件不动）。每组 1–100 项、待处理任务组最多 10 个、同时传输最多 2 个。
  - background_transfer.dart：安卓用的后台传输 BackgroundTransfer，基于 background_downloader；没有通知权限时改用普通 WorkManager 任务，避免 ANR。
  - ohos_transfer.dart：鸿蒙 OhosTransfer 通过 SuperXdDownloadPlugin.ets 交给系统后台下载，私有目录内按任务编号保存临时文件。只保存系统任务编号与跳转计数，清除时一并删除。重启后只对确认未启动的原任务补一次启动，查询暂时失败则保留临时文件，回前台只补查未确认的状态，暂停和继续途中退出后按系统查询纠正记录，取消失败保留记录供手动取消。最多四次跳转，逐跳检查公网 HTTPS，禁止自动重试，系统支持设置超时时连接 30 秒、总时限一天。
  - http_transfer.dart：iOS 用的传输 HttpTransfer，在应用自己的进程里用 package:http 边收边写。自签包里系统后台下载建不了文件，所以不走它（[人工决策] 在文件头）。逐跳只认公网 https，等响应头与两块数据之间各 30 秒超时；逐块写文件、写完一块才收下一块（磁盘背压），写盘出错立即按失败结束并取消上游（11-28 审查 F08；写盘出错不当成被挂起，能续传也按失败报，11-28 复核）；暂停或中途断开时留着已下的部分，继续时按 Range 加 If-Range 续传，不能续传的不给暂停，不自动重试；只在前台下载，不发通知，状态只在内存里。
  - channel_file_publisher.dart 经 superxd/toolbox_files 调原生导出。publish 只认下载目录，失败记原生错误码与系统错误号。安卓 ToolboxFileExporter.kt 导出到 Download/SuperXD。
  - shareImage 仅向系统交付单页。安卓通过 CalendarFileProvider 对 calendar_export/manga_share 下的文件授予临时只读权限，鸿蒙使用 ShareKit。两端至多保留最近一张，下次分享或清除漫画数据时回收。iOS 面板退出后释放。
  - iOS ToolboxFileExporter.swift 的相册保存与 ZIP 分享见文件头人工决策。图片和视频只申请添加权限，WebP 转 JPEG，临时文件按后缀建硬链接，保存后删链接，返回 ph:// 条目号。PDF 和 .tachibk 存「文件」App 的 SuperXD。
  - publishExternal 只从应用缓存目录一次性导出图片、PDF、ZIP、.tachibk 与 .sxdsidecar，按文件名幂等，禁止分隔符与控制字符。调用见 diagnostic_device.dart、panache_service.dart 与 manga_service.dart。
  - downloads_page.dart：下载管理页 DownloadsPage，只列给定工具 id 的任务，按组展示，整组操作在⋯里，条目顺序稳定；给了 reopenLabel 时失败任务可交回调用方重做。
  - download_status.dart：结果页与下载页共用的状态文案、进度条 DownloadProgress 与操作按钮 downloadActions。
- short_video 短视频：
  - short_video_service.dart：短视频的服务 ShortVideoService：自己组装解析来源（providers 按顺序登记，带密钥时仅登记 BugPK 新版，自动解析也按这个顺序）、打开自己的库、经框架下载管理下载（toolId 为 short_video）；清除数据取消并删本工具的下载记录、删库、撤各来源同意（含历史旧版 bugpk），已导出文件保留（[人工决策] 在文件内）。
  - short_video_store.dart：short_video.db：偏好（解析来源、参与自动解析的来源、历史开关）与解析历史；第一次打开从框架库搬旧数据（先写后删、不覆盖已有的）；destroy 删库。
  - parse_source.dart：解析来源端口：ParseSource（id、域名、适配版本、授权版本、最小请求间隔）与实现接口 ParseProvider。
  - parse_coordinator.dart：解析编排 ParseCoordinator：总预算 30 秒、单次最多 25 秒；成功结果进最多 20 条、保留 2 分钟的 LRU；按来源限制间隔，限流时按对方给的时间退避；自动模式最多依次试 3 个已启用且已同意的来源（[人工决策] 在文件内）。
  - parse_http.dart：解析用的 HTTP 封装（经共用内核 domain/campus_http.dart）：25 秒超时、响应上限 1MB、取消即中断连接，识别限流，退避限制在 1–300 秒。
  - svparse_video_parser.dart：BugPK 新版来源（api-new.ifphp.com 的 svparse，30 多个平台）：密钥 svparseKey 只在构建时经 --dart-define=SUPERXD_SVPARSE_KEY 注入、不进仓库，没带的包不登记；业务成功看 JSON 的 code（200），429 按限流退避（[人工决策] 在文件头）。
  - media_json.dart：统一 JSON 格式归一化 normalizeMediaJson：主视频与每个备用视频带上来源给的画质（原画、1080p 这类，其余档名不展示）、大小、时长与宽高，按外部输入核对范围；媒体地址只认公网 https。
  - parse_result.dart：解析结果 ParseResult、失败类型 ParseFailure 与失败码、每次尝试的记录。
  - media_resource.dart：结果里的单项媒体 MediaResource（视频、图片、音频，可带来源给的画质、大小、时长与分辨率），下载时由服务转成通用下载项。
  - short_video_controller.dart：短视频页状态：来源选择与启用、历史开关、解析与取消；从历史或下载任务重开时按原来源解析，不改写用户保存的来源选择。
  - short_video_page.dart：短视频页：冷热路径首帧均挂载同一套稳定表单骨架（解析来源、作品链接、操作按钮），不依赖预热且不在推入转场中途整页替换表单，冷启动服务就绪后待路由转场落定再挂载最近历史（用户主动点按解析/设置/下载管理时立即响应并原地反馈状态，退出动画开始或被无关页面盖住时按可取消操作代次贯穿等待准备、授权持久化与解析响应全程作废待执行导航与弹层并取消在途解析，仅允许非 iOS 自有授权弹窗暂时覆盖并在同意后继续，取消返回手势后恢复正常可用）；首次使用来源前要用户同意；最近解析与下载入口可直达结果页；解析设置在底部弹层（[人工决策] 在文件内）。autoParse 打开好友分享的作品时直接开始解析，首次使用来源仍先征得本人同意。
  - media_result_page.dart：鸿蒙碰一碰与隔空传送仅注册支持的公开作品路径，去除参数与片段，不发送原标题、作者和媒体直链。结果页：预览与逐项下载，下载按钮原地切换为进度、暂停继续，完成后变为打开；注入了 shareVideo 时可分享给好友（只发作品原链接与标题作者）。汇总「进行中」含排队项；视频那项下面写来源给的画质、大小、时长与分辨率（两条 [人工决策] 都在文件内）。
  - media_preview.dart：视频预览 MediaPreview 与图集预览 GalleryPreview（双指放大时锁住横向翻页，不抢平移手势）。
  - media_image.dart 的 MediaImage 共用连接并保留有界字节缓存，失败后手动重试。图集缩略图与手写预览共用 toolbox_image.dart 的 ToolboxImageButton，按压色画在图片上方并一起裁圆角。
  - parse_history_page.dart 的 ParseHistoryPage 支持删除单条与清空。ParseHistoryTile 在最近解析中由整卡裁首尾，在全部历史中逐行沿用列表主题圆角。

# 关键规则

- 第三方来源：每个来源、每个授权版本都单独征得同意，旧的同意不扩大到新来源或新版本；自动模式只试已启用且已同意的来源，不并发广播链接；接入新来源或把链接发给新服务之前，先让用户确认。
- 网络：解析总预算 30 秒、单次响应上限 1MB；媒体地址必须是公网 https，拒绝本机和内网地址。真实作品链接只在用户授权后联调，离线测试一律用合成数据。
- 解析历史：只存本机 short_video.db，最多 80 条且保留 30 天；默认开启（未设置视为开启，用户关了保持关闭）；不保存签名的媒体地址，删历史不删已下载的文件。
- 下载与导出：
  - 导出成功以原生侧 is_pending=0 且哈希一致为准（background_downloader 在清除 pending 失败时仍报成功，所以自写 MediaStore 适配）；插件接受暂停请求不代表已暂停，要等实际的状态事件。
  - 导出前只按文件头识别类型（先查 mime 默认表，再查下载管理补充的规则），不按 Content-Type 或链接后缀兜底；音频的 MP4 容器按 audio/mp4 导出。
  - 待保存不带错误时是中性等待（排队导出或等回前台），带错误才显示重试保存，判定见 ToolboxDownload.saveFailed。
  - 已结束的下载记录最多保留 100 项且 30 天；创建超过 24 小时仍未完成的任务在启动时取消。导出的文件归用户所有，卸载工具、清除数据都不删。
- 清除数据：工具服务自己清（ToolboxService.clearData），框架再撤掉按工具 id 记的同意记录并从缓存拿掉服务；登记了 openService 的工具必须给 clearedData。
- 轻量逻辑随应用发布，只有重型纯资源才按需安装；解析器没有大资源，不显示假的下载安装过程。
- 性能观察项：结果页和下载页随进度通知整页重建，没有真机 profile 证据前不要改。

# 测试

- app_pr7_polish_test.dart 挂起百宝箱和解析历史的重试，核对等待期间撤下上次错误和重试入口。解析历史删除后回读用 CampusReloadGuard 保留滚动位置并禁用旧行。
- toolbox_widget_test.dart、toolbox_download_test.dart：首页、注册表与下载管理。
- toolbox_submodule_test.dart：子模块框架（真实注册表的 id 与路径不撞、段落不登记服务与入口、电影院两段、电影院与生活不经开关；路径与有自己路由的模块；显隐与路由门禁回上一层；清除父模块逐个清子模块；列表页与左滑清除）；子模块的快捷入口在 app_shortcuts_test.dart。
- background_transfer_test.dart：安卓后台传输的插件状态换算、失败原因日志、进度与交给插件的任务参数（插件本身与原生下载只有设备实测）。
- ohos_transfer_test.dart 与 test_transfer.mjs：系统下载跳转、进度、暂停、取消和重接，含首次启动前中断、监听未注册完、部分任务查询和取消失败。
- http_transfer_test.dart：iOS 传输（整段下载、跳转只认 https、失败状态、Range 续传、中途断开、不能续传不给暂停、接在下载管理上走完导出；写盘途中经 IOOverrides 换成按脚本写的文件：写进一块后磁盘满、慢磁盘背压、写到一半取消、关文件出错）。
- toolbox_media_features_test.dart：短视频库迁移、旧下载记录兼容、按工具清空下载、清除数据、分享卡片按注册表打开。
- short_video_parser_test.dart、media_image_test.dart、toolbox_image_test.dart（小网络图按显示大小解码、只认公网 https、上限与时限、失败不留缓存、模块共用一份、同时取的上限与播放优先）；支撑在 toolbox_test_support.dart。
- 手动入口：tool/verify_toolbox.dart（Android 原生下载与导出）。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/toolbox android/app/src
- 本目录（不含学习通）的标记位于：子模块框架（toolbox_module.dart 的 ToolboxModule）、免登录与设备级归属（toolbox_runtime.dart）、资源卸载范围（toolbox_resource_manager.dart）、单点登记与工具 id 统一、好友分享走注册表（toolbox_catalog.dart）、卸载确认与清除数据（toolbox_page.dart）、下载管理通用化（toolbox_download_manager.dart）、iOS 改在进程内下载（http_transfer.dart）、短视频服务化与清除数据（short_video_service.dart）、历史默认开启（short_video_store.dart）、来源选择（parse_coordinator.dart）、接入 BugPK 新版（svparse_video_parser.dart）、汇总「进行中」含排队项（media_result_page.dart、downloads_page.dart）、结果页显示画质与大小（media_result_page.dart）、解析设置底部弹层（short_video_page.dart）、小网络图共用连接与播放优先（toolbox_image.dart 的 ToolboxRemoteImage 与 ToolboxImageGate）；公共目录导出在 ToolboxFileExporter.kt。
