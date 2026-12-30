# device 设备能力

定位：系统能力与外部服务的适配器，只实现 domain 里定义的端口，只依赖 domain 和本目录。由组合根创建（main.dart 与 app_services.dart）并注入编排层，页面不直接依赖本层。

# 文件职责

- anime_ohos_media.dart 经 SuperXdAnimeMediaPlugin.ets 逐会话管理纹理、播放指令与事件。跳转结束按当前内核回读实际位置。API 20 起回传连续倍速，旧版回传离散档位，见 test_anime_media.mjs。超分仅限 API 18 起，只有 AVPlayer 终止状态下收到的错误码匹配当次超分拒绝才重建。见 anime_ohos_media_port_test.dart。
- anime_cast.dart 校验媒体来源，安卓 AnimeCastBridge.kt 用选择器和单文件只读授权，iOS AnimeCastBridge.swift 仅切系统路由。鸿蒙 SuperXdAnimeCastPlugin.ets 分开记录连接和静音，重选设备保留并核对原离线描述符。见 anime_cast_port_test.dart。
- anime_widget_publisher.dart 通过 SuperXdWidgetPlugin.ets 发布续播摘要和校园周排期，进度只看实际播放。AnimeCard.ets 三种尺寸只读展示字段，单日和整周上限见 CourseWidgetStore.ets。见 anime_widget_publisher_test.dart。
- CourseWidgetStore.ets 在读写与逐卡交付时拦截点名已到期的快照。anime_clear_pending 标记未确认撤卡，retryAnimeClear 在原生发布队列内复核，后续有效快照取代待撤状态。
- anime_external_export.dart 经工具文件通道发布私有成品，cache 下的临时导出目录串行使用、完成清理，下次导出回收异常残留。见 anime_export_test.dart。
- SuperXdToolboxFilesPlugin.ets 在复制前登记公共暂存文件，数量上限见 ANIME_TEMP_LIMIT。重新获权时按同目录、随机文件名、属主和文件编号核对，只回收本应用登记且不在途的文件。
- manga_oauth_callback.dart 按原始入口和协议校验插件中心与授权回调。三端按模块和用途各暂存最多 4 条冷启动链接，逐条保留 10 分钟，监听就绪后依次交接。见 manga_oauth_callback_test.dart。
- sync_notifications.dart 的追番提醒单独编号，只显示更新数量。权限检查和投递分别限时，发起投递后丢失回执按结果未知处理，见 anime_notification_test.dart。
- anime_signed_verifier.dart 的 DeviceAnimeSignedVerifier 只认 SignedContent.animePlugin。官方目录使用内置公钥，第三方按仓库固定公钥，见 lib/gateway/CLAUDE.md。
- anime_media_resolver.dart 经 superxd/anime_resolve 调用三端前台观察桥，按会话交接、取消和复核候选地址。原生端校验宿主固定脚本摘要，只替换会话号与布尔参数。
- 安卓 MainActivity.kt 通过 AnimeMediaResolveBridge.kt 绑定隔离进程服务 AnimeMediaResolveService，手动验证由同隔离进程内不导出、不设防截屏的 AnimeVerifyActivity 承载。iOS AppDelegate.swift 加载 Runner 编译的 AnimeMediaResolveBridge.swift，使用非持久化 WKWebView。
- 鸿蒙 EntryAbility.ets 注册 SuperXdAnimeResolvePlugin.ets，AnimeResolveDialog.ets 使用无痕 ArkWeb，与漫画验证窗口互斥。
- display_orientation_device.dart 的 DeviceDisplayOrientation 串行应用方向与系统栏租约，鸿蒙复用主窗口策略。安卓隐身状态经 MainActivity.kt 交给 ResumeSurfaceGuard.kt 使尾帧失效并保护窗口。
- 鸿蒙经 SuperXdAntiPeepPlugin.ets 串行等待隐私窗口确认，同一持有者去重。页面租约与防窥组件独立计数，见 display_orientation_test.dart 和 test_anti_peep.mjs。

- 鸿蒙原生插件共用 NativeError.ets 提取数值错误码，hilog 不能输出异常对象、用户路径或外部传入的意图参数。

- notification_reminders.dart：NotificationReminders 实现课前提醒端口 CourseReminderPort。鸿蒙代理提醒错误 1700002 单独转换成额度不足，已安排数量由原生回传。
  - 用 flutter_local_notifications 按校园时区定时通知；开机后由插件的接收器重新排定（清单里的 ScheduledNotificationBootReceiver）。
  - 只管理自己 id 段内的提醒（最多 reminderLimit 条），不调用 cancelAll，避免撤掉下载进度等其他通知；待发提醒与本次规划一致时跳过重复撤排。
  - 有精确闹钟权限时准时调度，没有时改用可能延迟的普通调度；通知渠道 course_reminder，状态栏图标 ic_stat_reminder。
  - iOS：启动时不弹通知权限，用户打开提醒时再申请；本地通知本来就准时；每个应用最多挂 64 条待发通知，capability 报 limit 64，编排按它只排最近的 64 条；前台也弹由 AppDelegate.swift 把通知中心回调交给插件；课前通知是「时间敏感」级别（专注模式下也显示，要描述文件带这项权限，[人工决策] 在 _details）。
  - iOS 的胶囊是实时活动（ios/Runner/CourseBridge.swift 的 CourseLive，iOS 16.2 起，[人工决策] 在那里）：应用在后台时系统不让自己开始，所以开着胶囊也照常发课前通知；每次打开或回到前台交来计划时，正处在提醒时刻到下课之间的那节课开始或更新实时活动，其余的结束。画面在小组件扩展 ios/CourseWidgets/CourseLiveActivity.swift（锁屏与灵动岛，课前倒数到上课、上课中倒数到下课并画进度），两边共用 ios/Shared/CourseActivity.swift。
  - 开了状态栏胶囊（live）时不经插件定时，改经通道 superxd/course_live 把计划（钟点按校园时区写好）交给原生 CourseLive.kt 发 Android 16 实时更新（OPPO 流体云按同一接口显示；插件不支持「请求提升」）。两条路同一时刻只走一条，切换时另一条交空计划。
  - CourseLive.kt：计划存私有的 superxd_course_live 偏好（已排除系统备份），条数同 reminderLimit；只排下一个时刻的一个闹钟（有精确闹钟权限时准时），到点发出或改写再排下一个；开课前倒数到开课、上课中倒数到下课（系统按 when 显示剩余分钟），setTimeoutAfter 下课自动消失；只在首次发出时响铃；用户划掉的这节不再补发；开机、应用更新、改时间或时区时由 CourseLiveReceiver 重新处理。能力查询给用户是否允许（canPostPromotedNotifications）与系统有没有实时更新（允许，或有实时更新设置页可去开；Android 16 首版没有这一页，不给开关），「开启胶囊」打开这个设置页（清单 queries 里声明了它）。
  - HarmonyOS：设备能力、场景权益与用户设置分别判定，未获权益只排普通提醒。经通道 `superxd/course_reminder` 交给原生 `SuperXdReminderPlugin.ets`（`@kit.BackgroundTasksKit` `reminderAgentManager` + `@kit.NotificationKit` `notificationManager`，上限 28 条日历代理提醒；Dart 传绝对时间戳 `fireAtMs` 与设备本地时区偏移签名，原生 `new Date(fireAtMs)` 转为设备本地 `LocalDateTime`；未完整排定或通知未开时清签名并报错，确保下次对账可补排），并经通道 `superxd/course_live` 接入 `SuperXdLiveViewPlugin.ets`（`@kit.LiveViewKit` 实况窗接入系统托管的 `LiveViewTimer.countdownPreset` + `PickupLayout`、`capsuleCountdownPreset` 与精确下课 `aliveTime`，且 `primary.content` 不放 `${placeholder.timer}` 避免归零后残留“距上课 00:00”，以严格 FIFO 串行队列防并发对账冲突并处理 `1003500006`/`1003500009` 恢复、不因瞬时错误清空 `active_key`，同时登记独立于自动同步的轻量 `LIVE_VIEW_WORK_ID` 延迟对账任务；在未接云端 Push Kit 的本地模式下，受鸿蒙系统限制无法保证后台定时本地创建实况窗或冻结期自动续接第二段下课倒计时——退后台归零时翻牌为静态「上课中」状态并由 `aliveTime` 到下课自毁，回到前台或延迟任务唤醒时切为下课倒计时；同时课前代理提醒始终保持开启，同 iOS 实时活动兜底口径；个人调试签名无 AGC 商业权益时静默降级）。
- campus_notifications.dart：本应用系统通知的共用初始化 initializeCampusNotifications（插件在一个进程里只认最后一次 initialize 的点按回调，课前提醒与同步结果共用这一份）、点了通知的 payload 流 campusNotificationTaps 与冷启动由通知拉起时取一次的 campusNotificationLaunch（组合根接到同步记录页）；HarmonyOS 课前提醒直接走 `superxd/course_reminder` 代理提醒，不经 `flutter_local_notifications`。
- sync_notifications.dart：SyncNotifications 实现 domain 的 SyncNotices（人工决策见 domain/sync_record.dart）：渠道 sync_result「同步结果」，固定编号 620000（新的盖掉旧的），点开带 syncRecordsPayload 进学业页的同步记录；没有通知权限时不发只记日志；request 在打开自动同步时申请通知权限；后台同步那份引擎里同样能发；HarmonyOS 经 `superxd/course_reminder` 的 `showSyncNotice`/`requestNotifications` 走原生 `@kit.NotificationKit` 通知（不触碰 `flutter_local_notifications`）。
- ohos_drop.dart：经 SuperXdDropPlugin.ets 接收鸿蒙中转站拖入，冷启动只留最后一条，文本最多 4096 字符，文件最多 20 MiB，私有缓存 ohos_drop 在下次拖入时清理。仅本机分类，用户点复制才写剪贴板。测试见 ohos_drop_test.dart 与 test_drop.mjs。
- home_widget_publisher.dart：HomeWidgetPublisher 实现桌面小组件端口 CourseWidgetPort。
  - 经通道 superxd/course_widget 把快照与配色（JSON）交给原生侧 CourseWidgets.kt，存进私有的 superxd_course_widget 偏好（已排除系统备份）。
  - 钟点、日期在这里按校园时区算好；原生侧只用快照带的 campusTimeZone 判断“今天”，按系统时间挑当前与下一节。
  - 原生侧在上下课时刻与校园日界用非精确闹钟（不需要权限，系统可能推迟最多约 10 分钟）刷新；改系统时间或时区时也重画；桌面上没有小组件时撤销闹钟。
  - 没用 home_widget 插件：它强制引入 Glance 与 Compose 运行时，而这里只需保存快照与刷新 RemoteViews。
  - iOS：CourseBridge.swift 把同一份快照与配色写进 App Group 共享容器的 widget 目录（排除 iCloud 备份，同安卓不备份小组件数据；不用共享的 UserDefaults，那份会进备份）再让系统重排时间线；小组件在扩展 ios/CourseWidgets（WidgetKit，最低 iOS 16.2）：下一节（小号与锁屏）、接下来两节（中号）、今日课程（大号），规则与提示文案同安卓（home_widget_test.dart 守护文案一致），时间线排到 24 小时内的上下课、校园日界与快照过期时刻。App Group 名不写死，由 ios/Shared/SharedGroup.swift 从安装包的描述文件读（自签证书各人不同）。
  - 鸿蒙 CourseWidgetStore.ets 按实例保存明日视图至校园日结束，删除时一并清理。ToolboxCard.ets 单独登记，只随主题刷新。test_schedule.mjs 检查隔离与翻日。
  - HarmonyOS：SuperXdWidgetPlugin.ets 把快照与配色经 ApplicationContext 存进 `superxd_course_widget` 偏好（与 FormExtensionAbility 和 WorkScheduler 共享同一文件），并立即刷新全部已添加的 `SuperXdFormAbility`（`form_config.json` 2×2 / 2×4 / 4×4 `CourseCard.ets`）；支持 API 18+ `formProvider.openFormManager` 一键拉起系统卡片加桌预览页。 CourseWidgetStore.ets 按设备资源配置或手动模式选色，CourseCard.ets 在地点或上课状态改变时更新行内容。

- 应用内更新的三个适配器，由 application/app_updates.dart 编排：
  - relay_release_feed.dart：RelayReleaseFeed 实现 AppReleaseFeed（载荷里的分批放量表 rollout 经 domain 的 decodeRolloutStages 校验，没有是全量）（packages 为假时不要安装包：iOS 按 arm64 取同一份清单、只看版本，弹窗给「去发布页下载」，[人工决策] 在 app_services.dart 的 appUpdates），GET 自建中转的 /v1/app/releases/<渠道>?abi=（请求免设备签名），经共用请求内核 CampusHttp：单次 15 秒超时、响应上限 64KB、不重试；RELEASE_NOT_FOUND 当这个渠道还没有发布。parseSignedAppRelease 只认返回里 envelope 验签通过的载荷（明文字段留给旧客户端，一律不用），没有签名或验不过记 errorType=SignedEnvelopeException 并按失败处理、不提示更新；parseAppReleasePayload 把载荷当外部输入逐项校验，渠道与架构必须是本机的（防重放），安装包只认本服务下载路径里的文件名。appAbiName 把正在运行的架构映射成安装包架构名。
  - app_package_files.dart：CacheAppPackageFiles 实现 AppPackageFiles。安装包放在缓存的 app_update 文件夹（原生 FileProvider 只开放这里），只留一个版本；background_downloader 的独立命名空间 superxd_update 下载（回调与百宝箱的下载互不相干），有通知权限时以前台任务跑并在通知栏显示进度（规则同百宝箱 background_transfer.dart）；SHA-256 在后台 isolate 里算；prune 删掉版本号不高于已装版本的包与残留。
  - app_installer_channel.dart：ChannelAppInstaller 实现 AppInstaller，经通道 superxd/app_update 调原生 AppUpdateInstaller.kt：能否安装（Android 8 起要用户允许「安装未知应用」）、打开授权设置、读安装包的包名版本号并比对签名证书、以只读授权交给系统安装器。

- 鸿蒙 SuperXdBackgroundSyncPlugin.ets 串行核对系统排程，保留周期相同的任务。前台转交按通道与轮次取消，和 SuperXdSyncWorkAbility.ets 通过进程内回调及应用目录的两个固定空锁文件协调开库。启动、停止宽限与独立进程验证见 docs/ohos.md。SuperXdReminderPlugin.ets 只清理本应用登记的课前提醒和中断时尚未落盘的专用区间日历任务，失败留编号。每条提醒以 COURSE_NOTIFICATION_BASE 加序号单独通知。SuperXdWidgetPlugin.ets 串行发布并等待各卡片更新，CourseWidgetStore.ets 写失败时使缓存失效，删除卡片时清除尺寸。test_schedule.mjs 覆盖排程、跨日和部分更新失败。
- background_sync.dart：WorkmanagerSyncScheduler 实现自动同步的后台任务端口 BackgroundSyncScheduler（人工决策见 domain/auto_sync.dart）：workmanager 插件，安卓是 WorkManager 周期任务、合并需求包含本机备份时解除联网要求（改间隔用 UPDATE，不重排时间），iOS 是后台刷新（标识 autoSyncTaskId 同时登记在 ios/Runner/Info.plist 与 AppDelegate.swift，时机由系统定），HarmonyOS 经 `superxd/background_sync` 接入 `SuperXdBackgroundSyncPlugin.ets` 与 `SuperXdSyncWorkAbility.ets`（`@kit.BackgroundTasksKit` `WorkSchedulerExtensionAbility`，持久化周期下限见 MIN_REPEAT_CYCLE_MINUTES，合并私有备份时以存储空间正常为触发条件；唤醒时若前台引擎存活则经 `runSync` 转交前台单库同步，并将 `onWorkStop` 经 `stopSync` + `runId` 透传至前台同步检查点与在途脚本取消；应用未运行时启动无界面 `FlutterEngine` 执行 `ohosAutoSyncEntrypoint` 并在结束后刷新桌面卡片与复核实况窗）；入口 dispatcher 由组合根传入。系统唤醒只有设备实测。
- relay_note_feed.dart：RelayNoteFeed 实现开发者的话的拉取端口 DeveloperNoteFeed：GET 自建中转的 /v1/app/notes（请求免设备签名、不带任何标识），经共用请求内核 CampusHttp：单次 15 秒超时、响应上限 1MB、不重试；decodeSignedDeveloperNotes 只认 envelope 验签通过的载荷（明文 notes 留给旧客户端），载荷交给 domain 的 decodeDeveloperNotes 校验；唯一例外是中转还没放过信时的「空列表不带信封」按没有信处理（与扣下内容等效）。
- edu_distribution_source.dart：来源表固定中转优先、GitHub Pages 其次，未配中转也用 Pages（huverse.github.io）。教务目录与插件按来源顺序经 CampusHttp 获取，目录 15 秒、eduCatalogEnvelopeLimit，包 1 分钟、目录声明大小且最大 1MiB。目录按 eduPlugin 域验签，包按声明的大小与哈希核对，下载可取消；多来源失败保留原字段错误，避免重复目录前缀。
- manga_oauth_callback.dart 接收冷启动和热启动事件，核对原始路径，只交付追踪授权回调和经 parseMangaAddRepoLink 校验的仓库链接。manga_oauth_callback_test.dart 覆盖通道、门禁和重放。
- manga_file_picker.dart 经 superxd/manga_files 选择文件或目录，校验 manga_pick 下的会话与文件路径。桌面经 file_selector 引用原件。通道、清理与越界检查见 manga_file_picker_test.dart。
- manga_external_storage.dart 经 superxd/manga_storage 接入 MangaExternalStorage.kt、MangaExternalStorage.swift 与 SuperXdMangaStoragePlugin.ets。STORAGE_CONFLICT 映射为 MangaErrorCode.conflict。物化副本限系统缓存下的 manga_ext_cache，通道、冲突与越界检查见 manga_external_channel_test.dart 和 test_manga_storage.mjs。
- 四端外部发布前失败按未发布处理。重名后须确认暂存回收才报冲突。其他改名失败仅在目标缺失且原位暂存回收成功时报告 STORAGE_NOT_PUBLISHED，复查或回收不明按 STORAGE_UNCONFIRMED 隔离。鸿蒙确认同一文件已移至目标时保留丢回执核对。
- 安卓 SAF 改名抛错后复查原 URI 和同名项。成功返回另名文档时只按返回 URI 回收，确认该文档消失才报冲突。原生提供方竞态仍需设备复验。文件大小未知和空文件分别传递，计量不累加未知值。
- manga_external_directory.dart 负责桌面目录授权与原件访问。绑定仅记在私有 external_storage.json，拒绝符号链接，解绑保留外部目录。边界与集成见 manga_external_device_test.dart 和 manga_external_storage_test.dart。
- 桌面文件经 dart:ffi 独占发布。Linux 与 macOS 不支持独占改名时用硬链接拒绝覆盖，Windows 禁止替换。末次判空后迟到的原件与暂存回收见 manga_external_backup_test.dart。
- MangaFilePicker.kt、MangaFilePicker.swift 与 SuperXdMangaFilesPlugin.ets 在各端流式复制到独立缓存会话，限制目录深度、文件数与总字节，失败回收。鸿蒙守护见 test_manga_files.mjs。
- manga_challenge_bridge.dart 在联网模式打开用户确认的 HTTPS 隔离无痕验证窗口，限定声明白名单主机，不支持隔离时拒绝；关闭前仅提取白名单域名会话 Cookie 与 User-Agent 并立即销毁窗口数据区，见 manga_challenge_bridge_test.dart。原生文件见根索引。
- manga_widget_publisher.dart 经鸿蒙桌面通道独立发布漫画续读卡与打开卡片管理，其它平台跳过。见 manga_widget_test.dart 与 test_schedule.mjs。
- manga_signed_verifier.dart 限定 SignedContent.mangaPlugin 签名域，首次预览可校验仓库声明的公钥，刷新只用内置或该仓库已固定的公钥。人工决策见类注释，多签与跨域测试见 manga_extension_catalog_test.dart。
- signed_content.dart：更新清单、开发者的话、灰度配置、电影院片源规则包及教务、漫画与动漫插件的签名校验（[人工决策] 在文件头）：信封 {signed: 载荷字节的 base64url, signatures: [{keyId, sig}]}，Ed25519，签名原文 = 内容类型的域前缀（SXD1-release、SXD1-notes、SXD1-rollout、SXD1-cinema、SXD1-eduplugin、SXD1-mangaplugin、SXD1-animeplugin）+ 载荷字节；trustedSigningKeys 内置教务插件专用公钥及其它公钥及各自能签的内容（发版钥签清单，开发者的话钥签开发者的话、灰度配置与片源规则包，离线备用钥都能签，官方漫画目录与动漫扩展当前只认这把钥），任一验过即可；openSignedEnvelope 是外部输入边界。签名与流水线核对在 tool/content_signing.dart（读这张表，私钥对不上就停）；换钥步骤见 CONTRIBUTING.md。签名挡不住冻结与回滚，不加过期时间。
- relay_app_health.dart：RelayAppHealthClient 实现健康回报与新版本反馈的端口 AppHealthClient（人工决策见 domain/app_health.dart）：POST /v1/app/health（另带启动档 launch 与慢帧档 frames，只有档位、没有的不带）与 /v1/app/feedback，免签名、不带任何标识，经 CampusHttp 发，单次 15 秒超时、回复上限 4KB、不重试；204 成功，429 是限流，其余 4xx 记成服务器拒收（健康回报不再重发）。
- relay_rollout_feed.dart：RelayRolloutFeed 实现灰度配置的拉取端口 RolloutFeed（人工决策见 domain/rollout.dart）：先 GET 自建中转的第 2 版 /v1/app/flags（只有签名信封，开关带条件与参数），中转还没放第 2 版（信封为空）或旧中转回 404 时退回第 1 版 /v1/app/rollout（都免签名、不带任何标识）；第 2 版回复里不签名的 paused（健康回报自动暂停的分批更新）经 decodeRolloutPaused 带进配置，只少提示，经共用请求内核 CampusHttp：单次 15 秒超时、响应上限 64KB、不重试；decodeSignedRolloutConfig 只认 rollout 类信封验签通过的载荷（明文 flags 一律不用），中转还没放过配置时的「空列表不带信封」按空配置处理。11-20 起第 2 版带上次的版本号发条件请求（If-None-Match），304 给出没变，全量回复记下 ETag（人工决策见 domain/rollout.dart 的 RolloutSignals）。
- relay_cinema_feed.dart：RelayCinemaFeed 取电影院的片源规则包（人工决策见 toolbox/cinema/cinema_service.dart 文件头）：GET 自建中转的 /v1/app/cinema（免签名、不带任何标识），经共用请求内核 CampusHttp（模块 cinema）：单次 15 秒超时、响应上限 512KB、不重试；只认 cinema 类信封验签通过的载荷，中转还没放规则包（信封为空）按拿不到处理；载荷的解析与校验在电影院自己那边。组合根经百宝箱运行时的 cinemaRules 交给电影院。
- relay_font_pack_source.dart：RelayFontPackSource 实现字体包的下载端口 FontPackSource（人工决策见 domain/font_pack.dart）：GET 自建中转的 /v1/app/files/<文件名>（免签名、不带任何标识，同安装包下载），经共用请求内核 CampusHttp：每个文件整次最多 3 分钟，响应上限是登记的大小，取消即中断连接，不重试，请求记录在内核里记（模块 font_pack）；边收边报进度（内核的 collect），收完写进目标文件。SHA-256 由 local/font_packs.dart 核对。
- picture_export.dart：publishPicture 把缓存里的一张图经原生一次性导出（ToolboxFileExporter.kt，通道 superxd/toolbox_files）存进 Download/SuperXD，同名已存过直接算存好；开屏画作的「保存到相册」用，由组合根交给 local/painting_library.dart；节日奖品的「保存二维码」也经它（组合根的 saveRewardPicture）。
- app_shortcuts.dart：ChannelAppShortcuts 实现 AppShortcutPort。iOS 是 AppShortcuts.swift：只有长按图标的菜单、没有添加到桌面（组合根不给 pinShortcut），菜单图标只能用 SF Symbols，入口 id 到图标名在文件里登记（新增入口要一起加）；按插件登记收场景回调，冷启动的入口先记下给 Dart 取一次。安卓经通道 superxd/app_shortcuts 调原生 AppShortcuts.kt（ShortcutManager）：动态快捷方式整份替换（同 id 的桌面快捷方式跟着换名字与图标）；requestPinShortcut 由桌面弹窗请用户确认，桌面不支持返回 false；冷启动带来的入口 id 由 MainActivity 先记下、Dart 取一次；应用在后台时经 onNewIntent 调 launch 交回。启动标志用 CLEAR_TOP 加 SINGLE_TOP，只把已有界面拉到前台，不加 CLEAR_TASK（那会整个冷启动）。HarmonyOS 经 `shortcuts_config.json`（静态长按快捷方式）+ `insight_intent.json`（小艺意图框架 `SuperXdInsightExecutor.ets`，含 `ViewTodaySchedule` -> `nav.today`）+ `SuperXdShortcutsPlugin.ets`（解析 `shortcutId`、直接 `route` 与 FormKit 卡片 `params.route`）分发冷启动 `takeLaunch` 与热启动 `onNewWant`/`launch` 回调，组合根不给 `pinShortcut`。
- 鸿蒙 SuperXdDiagnosticsPlugin.ets 保留最近十条退出分类和数值，不回传异常与线程原文。watchOhosJank 只向已开启开发者诊断的引擎发送主线程与滚动卡顿计数，test_diagnostics.mjs 核对事件分类和字段过滤。
- diagnostic_device.dart：本机诊断日志用到的系统能力，由组合根交给 local/diagnostic_log.dart 与 app_diagnostics.dart（readDeviceModel 另交给应用账号的中转客户端：扫码登录出示二维码时带上给人看的机型，安卓厂商加型号、iOS 机型名、鸿蒙经通用 `BaseDeviceInfo.data` 读品牌加机型）：readDeviceEnvironment 经 device_info_plus 读系统版本与机型（写进日志包的运行环境；鸿蒙端经 `formatOhosEnvironment` 解析 `osFullName`/`sdkApiVersion`/`brand`/`marketName`）；publishDiagnosticArchive 把缓存里打好的 zip 经原生一次性导出（ToolboxFileExporter.kt，与百宝箱共用通道 superxd/toolbox_files）存进 Download/SuperXD；readExitReasons 经通道 superxd/diagnostics 调原生 ProcessExitReasons.kt，读系统记下的最近几次进程退出原因（Android 11 起的 ApplicationExitInfo，只返回给定时刻之后的，ANR 附主线程堆栈，从 "main" 那行起 80 行、最多 8KB，一条读不出只把这条置空）；每次启动都调，通道处理放在后台线程（MainActivity.kt 的 makeBackgroundTaskQueue），不占主线程。iOS 上运行环境读 iosInfo；退出原因由 ProcessExitReasons.swift 订阅 MetricKit 诊断报告（崩溃记 CRASH、卡死记 ANR，CPU 与写盘超限按后台记），系统在之后某次启动才交来，存进 device_only/exit_reasons.json、只留最近 20 条。
- 诊断包上传的两个文件（人工决策见 domain/diagnostic_upload.dart），由组合根注入 local/diagnostic_log.dart：
  - diagnostic_seal.dart：诊断包信封 sealDiagnostic（一次性 X25519 与开发者公钥 diagnosticRecipientKey 协商、HKDF-SHA256、AES-256-GCM，布局写在文件头）；openDiagnostic 只有 tool/open_diagnostic.dart 与测试在用（解包），删除前先改它们。不依赖 Flutter，工具用 dart run 直接解。开发者私钥只在开发者本机，换钥见工具文件头。
  - relay_diagnostic_upload.dart：RelayDiagnosticUpload 实现 DiagnosticUploader：先在后台 isolate 里加密成缓存里的临时密文，再经共用请求内核 CampusHttp POST 自建中转的 /v1/diagnostics 二进制请求体（免签名、密文文件边读边发、声明长度不分块）；包大，不用一刀切的超时：连续 30 秒没有进展就中止（内核的 idleTimeout）、整次最多 5 分钟，响应上限 8KB，不重试；回执只认 8 位 Crockford base32 的诊断编号，认领口令只认 16 字节的 base64url、没有或不对当没有（parseDiagnosticReceipt），临时密文传完即删。
- ble_nearby_radio.dart：BleNearbyRadio 实现面对面私信的传输端口 NearbyRadio（人工决策见 social/nearby_service.dart）：插件 bluetooth_low_energy，只在面对面页打开时创建两个管理器（创建即初始化，iOS 弹蓝牙权限）；鸿蒙用 SuperXdNearbyPlugin.ets 的独立扫描器、广播和 GATT，打开页面申请附近设备权限，离页或退后台关闭，单次会话最多跟踪 64 台手机和 8 条未完成收件；外围广播服务号 nearbyServiceUuid（不带名字）、开只读的出现标记与可写的收件两个特征，中心按服务号扫描、看到新手机连上读一次出现标记再断开，15 秒没再看到算走开；发送连上后按这次能写的长度（不超过 512、不用长写）切帧（nearbyFrames：首帧带总长，最后一帧的回应即收没收下），收件按发件手机拼帧（NearbyAssembler，单条上限 nearbyPayloadLimit、拼到一半 30 秒没下一帧作废）；连接一次只做一件事。权限：安卓 12 起附近的设备（扫描声明 neverForLocation），安卓 11 位置且定位开关开着，iOS 由系统问。帧与拼帧在 nearby_test.dart，鸿蒙通道与原生模拟分别由 ohos_nearby_test.dart、test_nearby.mjs 覆盖，跨端互通需双机测试。
- backup_exclusion.dart：excludeFromBackup 在 iOS 与 HarmonyOS 由组合根调用：iOS 没有安卓 data_extraction_rules.xml 那样的规则文件，组合根把同一批只属于本机的目录（先建好）与私信库交给原生 ios/Runner/DeviceOnlyData.swift（通道 superxd/backup）标记不进 iCloud 备份与换机迁移；HarmonyOS 打包期排除由应用级声明式 `backup_config.json` 1:1 覆盖（`/data/storage/el2/base/files/...`、`/data/storage/el2/base/preferences/` 与 `/data/storage/el2/database/rdb/social*`/`toolbox/`），`SuperXdBackupExtension.ets` 在 `onBackupEx` 审计 `superxd_backup_exclusions` 动态排除列表是否已被静态规则覆盖并在 `onRestoreEx` 仅按静态清单清理仅本机数据与敏感 Preferences；会被整个替换的文件（开发者设置）放进标记过的 device_only 目录。DeviceOnlyData.swift 另在每次新装后第一次启动时清掉钥匙串里上次安装留下的条目（iOS 卸载不删钥匙串），要赶在 Dart 读钥匙串之前，由 AppDelegate.swift 调用。 test_backup.mjs 核对声明、目录边界与恢复失败，独立包直接调用备份与恢复回调。

# 关键规则

- 本层不做业务判断：要安排哪些提醒、小组件显示哪些课由 application 下的 campus_reminders.dart、campus_widgets.dart 决定，本层只负责整体替换；要不要更新、装不装由 app_updates.dart 决定。
- 权限只在用户操作时申请（打开提醒、点“开启通知”或“准时提醒”），启动时不弹权限。

# 测试

- anime_foundation_test.dart 通过 anime_platform_cases.dart 验证动漫扩展签名域隔离与公钥用途。
- anime_media_resolve_test.dart 守护平台通道、授权主机、超时与取消。test_anime_resolve.mjs 核对三端模板摘要、iOS 编译登记与鸿蒙窗口收尾。

- display_orientation_test.dart 验证窗口租约仲裁、异常回滚与隐身计数。方向调用范围见 shell_layout_test.dart，安卓实际截屏需设备验证。

- reminder_test.dart（课前提醒）、home_widget_test.dart（小组件）、app_update_test.dart（清单验签与解析、安装包文件与清理）、content_signing_test.dart（内置公钥表、信封与域前缀、私钥文件、发版清单工具的签名与核对、体积上限）、rollout_test.dart（灰度配置的验签与拉取、发版清单的放量表）、developer_notes_test.dart（开发者的话的验签与签名工具）、font_pack_test.dart（字体包下载：路径、进度、各种失败的说明、取消）、diagnostic_upload_test.dart（诊断包信封与上传：只有对应私钥解得开、请求形状、各种失败的说明、没有进展时中止）；测试用的签名钥在 content_signing_support.dart。
- 原生侧（CourseWidgets.kt、CourseLive.kt、AppUpdateInstaller.kt）只有设备实测，单测里的替身证明不了原生比对写对了；ColorOS 流体云要在 OPPO 真机上看。
