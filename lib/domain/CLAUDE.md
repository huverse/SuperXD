# domain 领域核心

- 纯 Dart，不依赖 Flutter 或项目内其他层。share_card.dart 定义私信分享卡片协议，供 social、page、toolbox、local 共用。业务端口 CampusGateway 和视图类型供 page、application、gateway 共用。
- uuid 生成版本 id，timezone 定义校园时区，crypto 计算摘要，http 用于共用的有界请求内核，cryptography 用于 Ed25519 验签，html 解析动漫规则响应。

# 文件职责

- endpoint_route.dart 定义工作区线路键、健康与验证证据、选择事件、共享镜像端口和插件中心规范身份。目录签名域独立，只对插件中心命名空间核对规范化前后的原文路径。
- anime_ohos_media_port.dart 定义单路播放会话，setRate 返回生效倍速。anime_cast_port.dart 定义外播、投屏和播放状态。anime_export.dart 仅按任务键和文件种类授权导出。
- anime_offline_playlist.dart 为回环播放和 ZIP 导出共用 HLS 标签与属性白名单，重建本地引用并去掉分片标题。导出拒绝含密钥的清单。
- anime_maintenance_models.dart 定义默认关闭的追番检查、允许的间隔和后台需求。AnimeNoticeResult 区分未发送、结果未知和已发送。
- share_card.dart 的公开番单和一起看邀请按 maxItems、maxBytes 限制，拒绝凭据和私有链接。番名复用 AnimeSyncLocalFollow.isPortableTitle。anime_workspace_port.dart 的 AnimeWatchListPort 只接受已验证番单，见 anime_share_card_test.dart。
- anime_plugin_models.dart 的 parseAnimeAddRepoLink 与 parseAnimeBangumiCallback 校验模块、地址、指纹和授权参数。漫画链接由 mangaRepoLinkFromPluginCenter 复用既有通路。
- anime_catalog.dart 定义公共目录主机策略、结构化检索、错误分类和日历来源与完整性。镜像仅随本机 AnimeSettings 保存。
- anime_models.dart 的 AnimeWatchProgress 分开记录播放和同步时间。分集类型保持旧预告键，来源版本只存摘要。
- anime_models.dart 定义影院启动模式、番季集身份、追番状态与 Bangumi 编号、进度和剪辑校准。AnimeSettings 管设备偏好与离线配额，AnimeDefault 限制播放、弹幕和下载选项的类型与范围。
- anime_plugin_models.dart 区分规则格式与安装信任来源，保存授权范围与仓库公钥。解析请求与候选播放地址只在内存传递。
- anime_workspace_port.dart 定义设备级 AnimeWorkspacePort。工厂返回扩展了嗅探与弹幕的 AnimeGatewayPort。CinemaModePrefStore 独立于两种影院的数据库。
- AnimeSettingsUpdater 供多入口共享偏好读改写。AnimeWorkspaceResets 通知其他入口撤回旧页面，清除后重新开库。
- anime_kazumi_rule.dart 管 Kazumi 规则导入、脱敏分享、请求构造与 HTML 和 API 响应解析。规则脚本字段仅保留作往返和告警。anime_xpath.dart 限制表达式与 DOM 规模，同一响应共用查询预算。
- anime_rule_origins.dart 从当前规则生效的模板提取固定 HTTPS 来源。启用确认、选集与播放共用，变量和返回的链接不能扩大授权。
- anime_media_resolve.dart 定义隔离观察端口、授权主机与候选媒体校验。改 animeMediaObserverScript 须同步三端模板摘要，见 lib/device/CLAUDE.md。
- anime_danmaku_models.dart 管弹幕解析、合并、屏蔽预编译和弹弹play 签名。anime_subtitle_parser.dart 按字节与条数限制 SRT、WebVTT、ASS 和 SSA 字幕。
- anime_sync_models.dart 的 AnimeSyncSnapshot 按 _rowLimit 限制总记录数，分区合并进度、收藏和偏好等数据。规则仅恢复成待确认条目，凭据和执行权限不入快照。
- AnimeSyncTombstone 限制单删标记总数，另保留清空历史水位。AnimeCollectionLayer 区分收藏状态与评价，时间相同时删除优先。
- anime_sync_models.dart 的 AnimeOAuthAttempt 只撤销本次系统授权。AnimeSyncTitleException 通过本机编号片段定位旧番名，不回显原文。
- manga_models.dart 区分内部漫画源身份与 MihonSourceId，跨脚本与平台传十进制字符串。页引用、只读租约与阅读锚点均按原始页序定位。
- manga_challenge.dart 定义手动验证请求和隔离窗口端口。扩展交互标记限定单次重跑、同一图源、同一版本与操作。图源异常和聚合搜索失败可携带请求。
- manga_ports.dart 定义 MangaOAuthCallbackPort 和图源、页面资源、阅读解码、书架、追踪、备份、归档与脚本仲裁端口。MangaRequest 区分手动读图、预取和隐身。forceRefresh 仅供手动重取在线单页。每步脚本交还槽位后才等待外部操作。
- manga_ports.dart 的 MangaFilePickerPort 选取文件和目录。MangaPickedFile 和 MangaPickedDirectory 仅对临时副本提供 sessionDirectory，回收使用 discardMangaPickSession。
- manga_storage_location.dart 定义存储位置、授权目录条目与 MangaExternalStoragePort。MangaExternalStatPort 支持单项查询。MangaExternalPaths 统一相对路径、下载命名和删除白名单。MangaOfflineChapter.externalPath 为空时沿用私有目录。
- MangaExternalEntry.size 用负值表示未知，零表示空文件。manga_remote_models.dart 的 MangaExternalWriteNotPublished 表示确认未发布，MangaExternalWriteUnconfirmed 表示可能留下额外副本。解除提醒只核对原目录与 backupWarningRevision。
- manga_backup.dart 定义冻结基线的备份模型、字段存在性、预检报告、BackupLimits 与独立加密侧车元数据。
- manga_library_models.dart 定义书架摘要、漫画、分类、章节、历史与追踪记录，界面偏好和筛选条件，以及导入、导出、恢复与审查模型。MangaExportOptions.onMirrorResult 在交付收尾后单次回报外部副本结果，不写入备份。MangaResume 保存各入口共用的续读章节、页码与重读意图。remoteInstanceId 区分远端、移除源后的离线书与未绑定书目。
- manga_library_models.dart 的 isMangaImportFile 统一目录筛选，图片格式见 mangaImageExtensions，选择器上限见 mangaPickFileLimit、mangaPickDepthLimit 和 mangaPickByteLimit。
- manga_library_models.dart 的 MangaHistoryRecord 区分最近章读态、收藏与整书离线可读性。MangaUpdateEntry 带章节进度、书签、图源及下载资格。MangaUpdatesPageResult 保留上界与 MangaUpdateCursor。
- manga_settings_models.dart 定义设备级漫画设置、存储明细和目录筛选。defaultCategoryId 为空时有自定义分类才询问，零表示默认分类。MangaModuleSettings 的读图缓存档位见 pageCacheLimitsMb，设备偏好不参与侧车和 WebDAV 交换。
- manga_workspace_port.dart 经 MangaWorkspacePort 提供批量归档、目录导入、已有本地书名查询、按 Bangumi 编号或书名找收藏、设置、密码锁与存储维护。关闭密码锁经 current 复核发起时的授权。整队暂停与继续只操作对应状态的任务，撤销迁源返回保留的追踪绑定数。读图、封面清理和数据库回收分别返回释放字节，重建和会话清理返回处理条数。
- manga_workspace_port.dart 的 MangaShelfInsightPort 查询藏书总览、更新流、图源分组与迁移历史，记录置顶、最近使用及手动导出。对应模型见 manga_library_models.dart，downloadedOnly 只在本机生效。
- manga_workspace_port.dart 的可选 MangaActivityWorkspacePort 支持按 MangaUpdateFilter 翻页与整组查询、预计日历、批量重置历史和重发续读卡。MangaHistoryWidgetSyncException 表示清空已提交。
- manga_sidecar_models.dart 定义侧车的增强字段、绑定校验摘要与安全维护偏好。恢复后的排程告警见 MangaSidecarInspectReport。只按稳定书章标识匹配，自动开关不参与交换。
- manga_sync_models.dart 的 MangaSyncKey 负责在内存中生成和校验恢复码。同步限定 WebDAV HTTPS 目录，MangaRemoteValidator 区分强 ETag 与兼容校验，远端密文摘要与本机内容摘要分开。manga_widget.dart 只传最近一次非隐身阅读所需字段。
- manga_workspace_port.dart 定义 MangaWorkspacePort 与工厂，供百宝箱按设备访问书架、阅读器与备份。远端图源与下载见 MangaRemoteWorkspacePort，扩展、搜索、迁源与更新见 MangaExtensionWorkspacePort，追踪、维护和阅读统计见 MangaM5WorkspacePort。侧车、同步、书单与桌面卡见 MangaM6WorkspacePort。WebDAV 确认须传回本次弹窗的冲突对象。
- manga_workspace_port.dart 的 updateMaintenancePreferences 在写锁内应用单项设置。stageBackupDelivery 返回系统导出文件和交付后必须等待的 finish。
- manga_tracker_models.dart 以 Mihon 的 syncId 映射服务和状态码。统一回调地址和 MangaBaka 作品链接，兼容旧域名。账号摘要与授权请求不含令牌和 PKCE 校验串，追踪记录区分可同步与仅保留迁移记录。
- manga_maintenance_models.dart 定义默认关闭的自动维护偏好、调度需求、私有备份摘要与按校园日历排列的阅读热力图。自动备份可以离线执行，新章下载不单独唤醒系统。外部副本登记失败由 mirrorRegistrationFailed 独立报告，维护记录和排程警告见 MangaBackupWarning 和 MangaScheduleException。
- manga_remote_models.dart 定义自托管配置与无凭据摘要、目录和页引用、配置与 OPDS 链接存储端口、章节下载状态、离线记录与配额。MangaDownloadTask.running 统一队列操作与界面判断。parseMangaRemoteOrigin 限定 HTTPS 和本机回环例外。
- manga_workspace_port.dart 的可选 MangaDownloadReceiptPort 回传本次实际入队的章节。manga_remote_models.dart 的 MangaDownloadSnapshot 随本次读后清理广播按书分组的移除编号。
- manga_remote_models.dart 的 MangaDownloadTask 以 instanceId 标识所属图源实例。MangaDownloadFailureReason 区分认证、交互验证、限流、内容及存储故障，兼容旧任务的固定错误提示。
- MangaRemoteCoverRef 与 MangaRemotePageItem 按实例、地址、规范化请求头及可选解密声明（算法、IV 布局和密钥）生成缓存键。manga_workspace_port.dart 的 resolveRemoteCover 仅返回已核验的本机路径。
- manga_reader_models.dart 定义阅读偏好（含双击缩放与缩放后先平移）、单漫设置、章节会话、原图锚点、进度提交和瓦片契约。新增偏好为默认值时省略，保持旧侧车摘要。读图与验图共用 MangaReaderPageProbe.maxWorkingBytes。会话的 onClose 在页面句柄归还后释放阅读租约。写 viewer_flags 只替换模式或方向对应的位。
- manga_workspace_port.dart 的 canReuseReaderPrefetch 核对预读交接。openChapter 的 requireDownload 强制下载复验，verifyIndexedDownload 让邻章按当前离线索引核对文件。
- MangaImageDescrambleSpec 在 manga_reader_models.dart 校验几何、置换、种子和变换，块数上限见 maxBlocks。manga_plugin_models.dart 的 decodePage 同时校验图片权限和声明。
- manga_reader_geometry.dart 管 EXIF 坐标变换、整页底图与瓦片规划、拆页和双页配对、裁边、翻页热区与预取窗口。底图预算见 planReaderBaseTile，巨图仅取瓦片。MangaByteLruCache 按字节预留、修正和淘汰，缩容时在用条目保留至归还。缓存上限见 standardBytes 与 lowMemoryBytes。
- manga_chapter_recognition.dart 从标题识别章节号，提供自然排序 compareNatural。splitMangaFileName 和 inferCommonMangaTitle 为单章与批量导入推断书名和章名。
- manga_plugin_models.dart 定义扩展清单、签名目录与验签端口、分级、偏好、筛选、迁源和更新数据。聚合搜索保留图源的 retryAt。MangaPluginScope 计算升级新增权限，开启 includeSubdomains 需重审，共享后缀限制见 _wildcardHost。
- manga_plugin_models.dart 的 MangaUpcomingDaySummary 表示校园日计数，MangaUpcomingDayPage 按 MangaUpcomingCursor 续页。书目附本机封面、图源名和可选更新周期。
- manga_plugin_models.dart 校验可选线路、只读探测目标、responseFormat 与静态请求头。manga_route_probe.dart 按已有授权推导旧包线路，定义偏好快照、测速报告与体检摘要，端口见 MangaExtensionWorkspacePort。清单回归见 manga_route_probe_test.dart。
- manga_ports.dart 的 MangaRequest 跟踪当前操作是否请求 POST。manga_remote_models.dart 的 canFailoverRoute 要求真实目录 GET 的故障线路键，含 POST 的操作不重读。
- manga_plugin_models.dart 的 MangaPluginFilterDef.parseList 共用静态与动态筛选校验，动态项可继承清单标签。偏好和筛选由 optionLabels 映射显示名、hint 提供提示，提交仍用选项原值。
- manga_plugin_models.dart 的 parseMangaAddRepoLink 校验 superxd-manga://add-repo 的公网 HTTPS 目录地址和可选公钥指纹。MangaExtensionCatalog.decode 去重 languages，MangaCatalogPlugin.parseMetadata 校验可选简介和更新说明。
- manga_plugin_models.dart 的 MangaExtensionRepoSummary.isCompatible 读取当前仓库的兼容结果，缺省按构建号零判断。构建与 API 判定见 MangaCatalogPlugin.supportsAppBuild。
- MangaCatalogPlugin 的可选图标限定为扩展包同源公网 HTTPS。manga_workspace_port.dart 的 resolvePluginIcon 仅交付核验后的路径，已安装图标由 MangaInstalledPluginSummary 和 MangaSourceDescriptor 提供。
- MangaRepoSigningKey 校验 Ed25519 公钥并统一 SHA-256 指纹格式。manga_workspace_port.dart 的 MangaExtensionWorkspacePort 区分预览、同意添加、刷新和移除。仓库摘要的 signingKey 为空时仅接受官方签名，MangaOfficialSignerVerifier 可同时报告签名者。
- MangaPluginNetworkRule 的 allowsOrigin 按 HTTPS 源和端口核对链接与来源头，实际请求还校验路径段、方法和用途。allowedHeadersFor 合并命中规则的自定义请求头，新增授权需重审。validateHeaders 共用于请求、页面和封面。
- manga_remote_models.dart 的 MangaRemoteChapterItem.scanlator 保存可选汉化组或分组，长度上限见 maxScanlatorLength。
- manga_models.dart 的 MangaImageDecryptSpec 校验封面与正文页的 AES-CBC 声明，密钥仅在内存中使用。manga_script_crypto.dart 共用 AES 解码，图片和脚本分别受 mangaRemotePageByteLimit 与 mangaAesCiphertextLimit 限制，只用于图源内容。
- manga_text_normalize.dart 统一书架与搜索词的简繁、全角、假名折叠和首字母索引。迁源按标题相等、包含或相邻双字 Dice 评分。
- manga_query.dart 解析并求值书架搜索表达式。支持短语、逻辑组合、字段与数值条件，非法或超过 MangaQuery.parse 限额的表达式按原文关键词匹配。
- background_task.dart 定义消费者、周期合并、系统联网要求、执行预算与资源交接契约。animeMaintenance 用于追番更新检查。BackgroundPlanScheduler 接收合并后的网络要求，组合根见 app_background_sync.dart。
- display_orientation.dart 定义方向、系统栏租约与隐身防截屏端口。平台适配见 display_orientation_device.dart。

- edu_catalog.dart：教务签名目录的严格解析、配置学校选项、下载端口与授权范围子集比较（按路径段边界判断），数量和大小上限集中在这里。
- edu_plugin.dart：脚本插件清单严格解析、单个 SPDX 许可标识符格式、版本、网络声明与 $school 基础路径及路径段匹配辅助（[人工决策] 在 matchesEduPathPrefix 处）；字段错误携带路径，readCookies 只声明允许读取的 Cookie 名。

- campus_gateway.dart 的 PasswordPolicy、PasswordChangeView 表达改密规则和待输入项，EvaluationPort 表达可选教学评价端口（CampusGatewayEvaluation 扩展默认关闭）。edu_adapter.dart 的 EduPasswordAdapter 与 EduEvaluationAdapter 是内置可选端口，公开脚本能力不变。
- evaluation.dart：青果 S902 教学评价纯领域模型（EduCancelToken、EvaluationRound、EvaluationCourse、EvaluationForm、EvaluationDraft、EvaluationPreset、四态写结果 EvaluationWriteStatus/EvaluationWriteOutcome）及统一校验 validateEvaluationDraft、预设生成 buildEvaluationDraft 与快捷填分 quickFillEvaluationDraft；全部驻留内存、不写本机库。
- edu_adapter.dart：教务协议端口、能力、会话快照、不透明学期标识与显式空结果，成绩抬头的归属标识与显示名分开传递；数据只在宿主边界转成页面视图。
- school_profile.dart：学校配置、账号绑定、内置教务系统信息、来源与表单结果和存储端口；自填校验、固定 id 与上限共用，地址规范化复用 account.dart；SchoolBindingGuard 是登录落库与学校删除共用的互斥端口。

- account.dart：账号身份 AccountIdentity（教务来源 URL 加学号），以及旧库导入的状态与报告类型；normalizeEduOrigin 与 normalizeAccountIdentity 统一学校表单和账号库的来源规范化。
- campus_gateway.dart：
  - 业务端口 CampusGateway，覆盖会话、学期、课表、成绩、作息、开学日和课表版本的读取、同步与写入。所有方法都返回 GatewayResult，不抛异常。按功能拆成窄接口（[人工决策] 在接口上方）：CampusSessionPort、CampusTermPort、SchedulePort、GradesPort、BellsPort、SyncLedgerPort，CampusGateway 是它们的合集；同步步骤与以后的页面只依赖用到的那一块，加一类教务数据就加一个接口。
  - 视图类型：GatewayResult、GatewayError、ScheduleView、GradesView、BellsView、RevisionView 等。
- gateway_code.dart：错误码登记表 GatewayCode，每个常量配一行语义注释。新错误码先在这里登记再使用；测试里保留字面量，用来钉住线上取值。
- campus_log.dart：日志出口 campusLog。默认写 stderr；应用入口和设备端工具入口要注入 debugPrint，日志才会进入 logcat。campusDiagnostics 是开发者模式开关（组合根切换），campusRequestLog 是对外请求的诊断记录（只在开发者模式下记，只记路径，按原样不解码切段，像编号的段掩成 :id）。
- ohos_selector_copy.dart 限定鸿蒙文件选择器缓存副本的清理范围，教务插件和手写文档共用，campus_platform_test.dart 守护。
- campus_platform.dart：鸿蒙独立更新渠道，百宝箱下载由系统托管。跨三端（Android / iOS / HarmonyOS NEXT）纯 Dart 平台判别与能力口径（[人工决策-2026-12-10 20:20:00]）：基于 Platform.operatingSystem == 'ohos' 提供 campusOs、campusIsAndroid/Ios/Ohos、campusRelayPlatform、campusSupportsInAppPackageInstall 与 campusUsesInProcessDownload（带 debugCampusOsOverride 供测试），禁止共享代码直接引用官方 Flutter 3.47.2 不存在的 TargetPlatform.ohos。
- campus_http.dart：对外请求共用的有界请求内核 CampusHttp（一个模块一份，底层 http.Client 可注入，没注入时可给 keepIdle 让空闲连接留得久一些（生活两个子模块用，见 toolbox/life/life_http_brake.dart 的 lifeKeepIdle），[人工决策] 在类上方；CampusHttp.publicOnly 只连公网，连上后、发请求前按真实地址核对（campusPublicPeer：公网或代理软件的 fake-ip 段），是本机或内网就断开抛 CampusHttpPrivateAddress，给替第三方地址取东西的用，现在是电影院的本机代理；CampusHttp.traced 另按主机记新连接，超时改抛 CampusHttpTimeout（TimeoutException 的子类）带卡在哪一步 stage：reused、connect、response、body；别的内核照旧抛 TimeoutException，各模块日志的 errorType 不变；现在只有电影院的接口请求用，11-24 取证用）。公网地址的判定 campusPublicAddress 只在这里一份（百宝箱的 toolboxPublicUrl 也用它；映射 IPv4 与 NAT64 合成的按里面的 IPv4 认）。一次请求给定超时（管到读完响应体，到点中断连接，抛 TimeoutException；可另给无进展超时 idleTimeout，发出或收到一块就重新计时）、响应字节上限（声明的长度或读到的超了就停、中断连接，抛 CampusHttpTooLarge）与外部取消（抛 http.RequestAbortedException）；send 在底层不理会中断时也按时返回；断网等其余异常原样抛出，堆栈接上调用方那一串；每个请求经 campusRequestLog 记一条。只管机制，各模块的请求头、会话、错误码映射与日志文案在各自的封装里。请求体可以是 body、bodyBytes、multipart 或边读边发的 bodyStream（声明长度、不分块）。collect 让调用方自己累加响应体（教务成绩那条性能观察项、字体包下载的进度）。lib 里自己构造 http 客户端或请求的只许是它与还没迁过来的 iOS 下载传输（toolbox/download/http_transfer.dart，原因写在守护测试里），test/project_structure_test.dart 守护。
- CampusHttp.sendStream 在订阅前交给 onHeaders 决定接收、拒绝或仅读取 prefixLimit 字节，逐块等待 onChunk。取消或超时会中断传输，已开始的回调和清理完成后才退出。日志按实收字节计，见 campus_http_stream_test.dart。
- china_coordinates.dart：国内坐标系换算（纯计算，几个工具共用）：WGS-84 换 GCJ-02 wgs84ToGcj02 与国内范围判断 chinaOutOfRange；学习通签到、胖乖生活的附近门店与下单位置都用它，各工具自己的口径（学习通提交用的 BD-09）留在各自文件。
- campus_crypto.dart：各模块共用的密码学小工具，只在这里实现一遍：base64UrlNoPad 与严格解码 tryDecodeBase64UrlNoPad（只认无填充的规范写法、可要求字节数，不合格返回 null）、secureRandomBytes、verifyEd25519（长度不对算验不过）。私信、签名信封、诊断包、学习通代签包与发版工具都用它；各协议自己的布局、域前缀与加密构造留在各自文件。
- compact_storage.dart：运行期本机数据透明压缩与 SQLite 空间回收（[人工决策] 在文件头）：encodeCompactText/decodeCompactText 对超过阈值的大段 JSON 用 `SXZ\x01` + zlib 二进制直存（兼容旧版明文行并带流式解压上限），encodeCompactFileBytes/decodeCompactFileBytes 为本机 JSON 文件提供双向兼容的 gzip 压缩，configureCompactSqlite 与 reclaimCompactSqlite 统一管理增量页回收与 WAL 截断。
- campus_clock.dart：
  - campusTimeZone：校园时区的唯一定义。时区库用 latest_10y（前后各约五年的规则，换校园时区照样可用）。
  - campusToday：校园时区的今天。campusNow：校园时区今天的零点。
  - formatCampusRelative：展示时刻按远近写到分钟（今天、昨天、明天、今年写月日、跨年带年份，[人工决策] 在函数上），页面展示时刻都用它。formatCampusMoment：短写「10月17日 09:12」，历史版本按时刻指代某一版时用。
  - clockMinutes：把 HH:mm 转成分钟数。
  - campusMoment：校园日期加当天分钟换算成 UTC 绝对时刻。formatCampusClock：绝对时刻在校园时区的钟点 HH:mm（seconds 为真写到秒，胖乖使用中的预计结束时刻用）。
- week.dart：ISO 日期与周次计算。第几周从开学日所在周的周一起算（weekIndex、weekRange）。
- schedule_store.dart：课表核心模型与版本规则。
  - 模型：CourseRecord、CourseMeeting、TermRef、ScheduleRevision、ScheduleScope。
  - ScheduleStore 负责 edit、planSync、commitSync、commitMerge（先记一版教务同步作下次的基准，合并结果不同时再记一版我的修改；教务这份和上次同步的一样时不再重复记教务版本）、restore，以及内存中的版本裁剪。
  - fingerprint 判断内容是否变化；visibleCourses 按日或按周筛选课程。
- schedule_edit.dart：课表编辑规则。
  - 校验与规范化：validateSchedule、normalizeSchedule。
  - 管理课程按课名合并：courseGroups 把同名教学班合成一门，CourseSlot 是带老师与原教学班的时段（courseSlots、slotLabel），regroupCourse 保存时按老师分回教学班（人工决策在 courseGroups 上方）。
  - 管理课程里各门课按最早的上课时段排（[人工决策] 在 courseGroups 上方）。
  - 单时段与单周调整 changeSlot、removeSlot，冲突检测 courseOverlaps。
  - 变更对比 scheduleChanges，以及时段、周次的显示文案；节次文案只经 periodLabel（一节写「第3节」），学分只经 creditLabel（整数不带小数）。
- auto_sync.dart：自动同步的规则与类型（[人工决策] 在文件头）：SyncContent（手动同步共用）、可选间隔 autoSyncIntervals、设置 AutoSyncSetting（years 为空表示当前学年）、上次结果 AutoSyncStatus、到期规则 autoSyncDue（早 15 分钟内算到期、没连上网的隔 15 分钟、登录过期暂停时后台不到期，用户打开着应用才照间隔试）、后台任务第一次的延迟 autoSyncDelay、等用户来选的教务课表 HeldScheduleSync、系统后台任务端口 BackgroundSyncScheduler（device 实现）。
- sync_record.dart：同步记录（[人工决策] 在文件头：每轮同步都留一条，自动同步有变化时发通知，冲突的进学业页待处理，课表变化可撤回）：SyncRecord（时刻、自动还是手动、变化、比对过和上次一样的几项 same、失败、是否没做完；toJson 与 fromRow 是本机库的读写边界，名字与条数有上限）、一类变化 SyncChange（课表 ScheduleSyncChange：新增、删除、改动的课与门数、第一次、等你来选、同步前那一版 before；成绩 GradeSyncChange：新出与改了的）、文案 syncChangeLine、syncChangeNames、syncRecordHeadline、syncSameLine（「课表、成绩都和上次一样」）、自动同步的通知 syncRecordNotice（第一次同步到的不通知，标题只写变了的那一类）、上限 syncRecordLimit（50 条）与 syncRecordNames、通知端口 SyncNotices（device 实现）。
- schedule_merge.dart：好友课表逐项合并的规则：planScheduleMerge 按课名配对（同管理课程），配上的那门课按时段比出差异（同一上课时间比周次、教室、教师，一样的改动合成一项；两边各剩的时段配成上课时间改动，多出来的是加上、去掉；学分对整门课），记下有没有同一个教学班；applyScheduleMerge 把勾了的套到自己的时段上再经 regroupCourse 分回教学班，加进来的课和自己课程标识撞了另起本地课程。人工决策在 page/schedule_import.dart。教务课表冲突的三方合并共用这套配对与差异，scheduleMergeOrigins 再拿两边各自和基准比，按课名分清是教务改的、你改的还是两边都改了（默认勾选由此定，人工决策在 auto_sync.dart）；applyEduMerge 落库时把整门都用教务的课（改动全勾上了，或你没改过、只是课程代码这类不显示的字段不同）换成教务的原样记录，结构和教务一致，下次同步才认得出你没改过。
- period_spans.dart：把当日课程按节次展开成 PeriodSpan（有课段与空档段），并决定补齐哪些节次。
- meeting_time.dart：按作息把节次换算成上课时刻 MeetingTime。
- course_occurrence.dart：courseOccurrences 把课表、开学日与作息展开成带 UTC 起止时刻的课程实例 CourseOccurrence，供课前提醒、日历导出、桌面小组件共用；节次文案统一用 CourseOccurrence.periods。
  - 按“时段 × 周次”直接定位日期，不逐天扫描。
  - 缺开学日或作息时返回空并带原因（OccurrenceGap），作息里找不到的节次计入 unresolved，不猜时刻。
  - CampusTimetable 是本应用课表某一天的课与用不了的原因（TimetableGap），交给百宝箱学习通签到推断正在上的课。
- course_reminder.dart：区分实况窗未获应用权益和用户关闭。课前提醒规则与端口，ReminderQuotaExceeded 保留系统限额内已成功发布的数量。
  - planReminders：未来 14 天、最多 128 条，提醒时刻已过的不安排。
  - CourseReminderPort：系统调度端口，由 device 层实现；ReminderCapability 表示通知与精确闹钟权限、系统有没有实时更新与用户是否允许，以及系统最多能挂多少条待发提醒 limit（iOS 64，planReminders 按它截断）。
  - 提醒设置类型 ReminderSetting 定义在 campus_gateway.dart（默认关闭、提前 15 分钟，档位 5/10/15/30；状态栏胶囊 live 默认关闭）。
- course_widget.dart：桌面小组件快照、含可选强调色的配色与端口。
  - widgetSnapshot：今天起 7 天、最多 200 次课；缺开学日或作息时只给状态。今天已下课的也保留，供“今日课程”变淡显示。
  - WidgetStatus 区分未登录、没有学期、缺开学日、缺作息与正常；快照带过期时刻，过期后小组件提示打开应用。
  - CourseWidgetPort 由 device 层实现；配色类型 WidgetTheme（浅深两套与深浅色模式）。
- ical.dart：buildIcal 把课程实例写成 iCalendar 文本（RFC 5545 最小子集，手写）。
  - 每次上课一个事件，时刻一律 UTC；转义、CRLF、75 八位组折行且不切断多字节字符。
  - UID 由学期、课程、日期、节次哈希而来，重复导入时更新同一事件；不含账号信息。单次最多 icalEventLimit（5000）个事件。
- grades.dart：成绩 JSON 的编解码与边界校验（GradeDataException）、学年摘要，以及筛选与排序（GradeFilter、GradeSort、selectGrades）；不及格的口径 gradeFailing（[人工决策] 在函数上）。
- share_card.dart：功能性私信的分享卡片协议。
  - MangaReadingListShare 校验公开书单与纯文本，最多 20 本、16 KiB，限公开 HTTPS 引用。见 manga_share_card_test.dart。
  - 卡片有类型名与版本号：ScheduleShare（课表快照：学期、开学日、课程、作息）、VideoShare（作品原链接、标题、作者、平台、类型，不含直链与封面）；删掉的类型（retiredShareTypes，现在只有 11-16 删掉的界面配置 appearance，[人工决策] 在 RetiredShare 上）解成 RetiredShare、写已不再支持、不能再发；不认识的类型或更高版本解成 UnknownShare，界面提示更新应用。
  - decodeShareCard 是外部输入的边界：结构、长度、范围逐项校验，课表再走 validateSchedule，失败抛 ShareCardException。shareCardSummary 给列表预览。
  - 新增卡片类型：这里加子类与编解码，页面 share_card_view.dart 加渲染。
- painting.dart：开屏画作 Painting（标题、说明、图片路径、尺寸、裁切焦点、顶边分段色与天空色）与来源端口 PaintingGallery（全部画作、这次开屏的那幅、存原图）；decodePaintings 逐项校验清单 assets/paintings/paintings.json（画作不写死在代码里，清单顺序即轮换顺序）。实现在 local/painting_library.dart，人工决策在 page/painting_splash.dart。
- limited_splash.dart 定义 LimitedSplashMode（视频与实时着色器）并在 limitedSplashes 登记限时开屏（含平安夜 × 罗曼首光《初光》11 天档期及按日切换的 romanSplashGreetingAt）。activeLimitedSplash 按 UTC 起止时刻匹配左闭右开档期，空表走常规画作。档期与素材校验见 dynamic_splash_test.dart 和 roman_christmas_splash_test.dart。
- app_update.dart：应用内更新的类型、规则与端口。
  - 类型：AppRelease（版本号、版本名、发布时刻、最低可用版本号、更新说明、发布页、这个架构的安装包 AppReleaseApk、分批放量表 rollout）、AppPackageIdentity、AppUpdateException、AppUpdateCancelled。
  - 规则：appUpdateUrgency（有更新版本才算，已装低于最低可用版本为必须更新）、appUpdateCheckDue（自动检查每个校园日一次，待必须更新时不限）、appUpdatePromptDue（跳过的版本不自动弹，必须更新不认跳过）。人工决策见文件内。
  - 端口：AppReleaseFeed、AppPackageFiles（device 实现）、AppInstaller（device 实现，原生见 AppUpdateInstaller.kt）、AppUpdateMemory（local 实现），由 application/app_updates.dart 编排。
- app_shortcut.dart：常用功能快捷入口 AppShortcut（id、名字、自适应图标 PNG）与系统端口 AppShortcutPort（发布到长按应用图标的菜单、请求添加到桌面、取这次冷启动的入口、应用在后台时点入口的流）；device/app_shortcuts.dart 实现，组合根 app_shortcuts.dart 接线。
- developer_note.dart：（11-16 起信可带附件 NoteAttachment：类型加编号，每封最多 developerNoteAttachmentMax 个，现在只有 reward；人工决策在类上）开发者的话 DeveloperNote（编号即 notes 目录里的文件名、标题、发出时刻、正文）与上限（最近 developerNoteLimit 封、标题与正文字数）；decodeDeveloperNotes 是清单的外部输入边界；developerNoteLetter 决定该弹哪封（最新一封、没弹过、发出不满 14 天）；端口 DeveloperNoteFeed（device 实现）与 DeveloperNoteMemory（local 实现）。人工决策在文件头。
- festival.dart：（11-16 起另有没资格的结果 FestivalIneligible、活动状态 RewardStatus 与端口方法 status，11-18 起发完为止的活动这一批领完了 FestivalSoldOut 与状态 soldOut（不算领过，补货后还能领），信里领的奖品带 keepThrough 留到活动结束后 3 天，规则见服务端 reward_odds.ts 的 11-16 那条）节日 FestivalOccasion（编号、名字、校园时区的起止日期、抽奖活动编号）、奖品 FestivalPrize（口令或二维码内容、附言、揭晓过没有）、抽签结果 FestivalDraw（抽中、没抽中、活动不在进行）；活跃天数规则 festivalActiveDays（近 30 天）、奖品保留 festivalPrizeKept（节日结束后 3 天）；本机记录 FestivalRecord 与端口 FestivalMemory（local 实现）、抽签 FestivalRewardClient（relay 实现，用当前应用账号 AppAccountRef 签名；仅本机时 levels 为假，请服务器不按等级加权），中转说账号已不在时抛 FestivalNotSignedIn，账号建立不满规定天数时结果是 FestivalTooNew（eligibleAt 起再抽）。人工决策在文件头，概率模型在服务端 server/src/modules/reward/reward_odds.ts。
- diagnostic_upload.dart：诊断包上传的端口 DiagnosticUploader（device 实现，回执 DiagnosticReceipt 带诊断编号与一次性认领口令）、应用账号下的诊断包端口 DiagnosticAccountClient（relay 实现，认领、列出、删除，记录是 DiagnosticRecord）、DiagnosticUploadException 与没登录的 DiagnosticNotSignedIn、服务器保留天数 diagnosticUploadKeepDays（与服务端 relay_limits.ts 一致）；人工决策在文件头（用户确认后才传、内容同导出的日志包、本机加密、凭诊断编号联系开发者；11-14 上传照旧匿名，登录着应用账号时凭口令认领到账号下，应用账号页能看能删，注销一并删）。
- app_account.dart：应用账号（[人工决策] 在文件内：11-15 起自己的账号体系，用户名加密码、恢复码、与教务各管各的，取代 11-13 的中转代登录与当天早些时候的设备核对）：登录着的应用账号在这台设备上的把手 AppAccountRef（账号号与设备密钥的 slot；用到账号的功能只认它，[人工决策] 在类上）与带用户名的 AppAccountSession；用户名与密码的规则 validAppUsername、normalizeAppUsername、validAppPassword；恢复码 generateRecoveryCode（15 字节随机数写成 24 位 Crockford base32）、formatRecoveryCode、normalizeRecoveryCode（容错 O、I、L 与分隔符）；扫码登录的票据 AppAccountJoin（二维码内容 payload 与 parse、6 位核对码，expiresAt 按本机时钟）与批准方批准前看到的请求方 AppAccountJoinRequest（机型与属地）、AppAccountSummary、失败 AppAccountException（AppAccountFailure 分类，notSignedIn 是这把设备密钥已不属于任何账号，deleted 是账号已注销）与中转端口 AppAccountClient（relay 实现，含 inspectJoin、cancelJoin；19:18:31 那条人工决策记账号安全加固），由 application/app_accounts.dart 编排。
- rollout.dart：客户端保留未知平台条件且不命中，签发端只允许仍受支持的旧版可读的平台（见 tool/rollout_config.dart）。灰度与分批更新（[人工决策] 在文件头，含按积分等级加权；11-16 两条：混合判定与本机签名上传）：分桶 rolloutBucket（与服务端 rollout_bucket.ts 共用 server/test/vectors/rollout_v1.json）与 rolloutIncludes（可带等级，门槛按整数算）、开关 RolloutRule（定值或按时刻的放量表 RolloutStage，percentAt 取此刻的档；第 2 版另有条件 from、until、platforms、channels、minVersion、maxVersion、minLevel、minAccountDays，applies 判条件，与命中时给的参数 params，conditional 表示第 1 版放不下）、配置 RolloutConfig（另带积分等级的门槛 levels，六个数从 0 起严格递增，服务端算等级读同一份；与解锁清单 unlocks，每项 RolloutUnlock 是编号、名字与等级门槛、价格、抽签比例、公开时刻、下架）与它的外部输入边界 decodeRolloutConfig、decodeRolloutStages、自动暂停的名单 decodeRolloutPaused（不签名、只少提示，RolloutConfig.paused）（发版清单的放量表共用）、给第 1 版接口的旧版视图 RolloutConfig.legacy、分批更新的开关名 appUpdateRolloutId；点名 RolloutTarget 与问点名的回复 RolloutTargets（另带账号建立的时刻）及其外部输入边界 decodeRolloutTargets；端口 RolloutFeed（device 实现，fetch 带上次的版本号、没变给出 RolloutFetch.config 为空）、RolloutMemory（local 实现，另记当前主体的等级、只因等级进的批次与问到的点名，以及两个版本号）与 RolloutTargetClient（relay 实现，回 RolloutTargetsFetch，targets 为空是没变）；11-20 起改了立即生效（[人工决策] 在 RolloutSignals 上）：中转回复头 rolloutConfigHeader、rolloutTargetsHeader 带版本号，传输层经 RolloutSignals 报给编排，rolloutEtagOf 去掉 ETag 的引号。
- feature_flags.dart：功能开关登记 FeatureFlag 与 featureFlags（[人工决策] 在文件头）：要灰度的功能、逻辑或界面在这里登记一项（id 发出后不改、配置没写时的 fallback），代码只经 Rollouts.isOn 与 Rollouts.param 问，下线后移除。默认开启且保留远程急停的有胖乖生活 pangguaiFlag（toolbox.life.pangguai）、手写文档 panacheFlag（toolbox.lab.panache）与漫画入口 mangaFlag（toolbox.manga）；动漫模式 animeFlag（toolbox.cinema.anime）默认关闭，仅通过远程灰度/点名开启。已删开关在私有配置里的旧项，留到旧版本都低于最低可用版本再删（人工决策在文件内）。FeatureGate 是给不依赖 application 的页面（百宝箱）问开关的端口（Rollouts 实现，组合根经 AppServices.features 注入）。
- pass.dart：积分时长券（人工决策在文件头，预接好、不启用）：券 PassOffer（编号、名字、积分、天数）、失败 PassException（PassFailure）、中转端口 PassClient（relay 实现，清单免签名、自己的券与购买签名）、本机记录端口 PassMemory（local 实现）、页面用的端口 PassAccess（application 实现：中转的 passes.json 写了这项而当前账号没有没到期的券才 locked）；外部输入边界 decodePassOffers、decodePassHeld；刷新间隔 passRefreshGap（同一应用账号隔这么久才真去拉，force 不等）。不写进灰度配置（旧版本解析灰度配置是严格的）。
- challenge.dart：挑战与积分（人工决策见 lib/playground/challenge/challenge_rules.dart）：挑战列表 ChallengeCatalog 与 ChallengeSummary（含门票 ticket）、挑战卡带关卡图（每关档位 tiers 与边 edges）；一局 ChallengeRun（服务器时刻、罚时、终章 ChallengeFinal、关卡 ChallengeLevel 的状态（含等开门）、字母、预计用时、要求的最少步数、门 ChallengeGate、门上的数改写哪一处 ChallengeConsume（valueOf 按余数加偏移算）、加试题跟在哪一关、开着或过了时的题面、结算 ChallengeResult）、判定 ChallengeVerdict（碎片只在这里给一次、追加的加试题）、开门与终章的结果 ChallengeEntry、积分 PointsSummary（余额、要过期的、近 12 个月获得 earned、等级 level 与到下一级要的 nextLevelAt，等级档数 pointsLevelCount）与流水 PointsEntry、PointsBatch；失败 ChallengeException（ChallengeFailure，runActive 附进行中那一局、runOver 与 levelLocked 附服务器的现状、pointsShort 是积分不够付门票）；中转端口 ChallengeClient（relay 实现，按 AppAccountRef 用那个应用账号签名；deleteData 删这个账号的积分、挑战与解锁）与游乐场用的 ChallengeHub（application 实现，跟着当前的应用账号，changes 通知登录状态变化；不再要求登录教务）。
- unlock.dart：解锁（隐藏服务与新游戏抢先玩，规则见服务端 src/modules/unlock/unlock_rules.ts，清单是 rollout.dart 的 RolloutUnlock）：这个账号此刻的状态 UnlockState（等级与能用的编号）、失败 UnlockException（UnlockFailure）、中转端口 UnlockClient（relay 实现）与页面用的 UnlockAccess（application 实现：locked、offer、purchasable、refresh、buy，changes 通知变化）。
- nearby_radio.dart：面对面私信的传输端口 NearbyRadio（device 实现，人工决策见 social/nearby_service.dart）：状态 NearbyRadioState（没开、启动中、就绪、蓝牙关着、没权限、安卓 11 定位开关关着、不支持、失败）、附近的手机 NearbyPeer（这一次的连接标识与读到的出现标记）、发送失败 NearbyRadioException（rejected 是对方没收下）；只送字节、不认人。
- network_policy.dart 登记 NetworkService 与按用途核对的 NetworkPolicy。仅本机按 localModeDenied 只暂停应用账号、中转私信、挑战积分、解锁、节日抽奖和健康回报。教务插件、漫画与动漫按各自偏好联网，见 network_mode_test.dart。
- quick_nav.dart：今天页侧栏的常用与最近（人工决策见 page/side_drawer.dart 的 SideDrawerPanel）：QuickNavPrefs（常用为空表示没编辑过、用组合根给的默认；最近最新在前、最多 quickRecentLimit 个；fromJson 是本机文件的外部输入边界，常用最多 quickPinnedLimit 个）、本机记录端口 QuickNavMemory（local 实现）、搜索排序 quickNavRank（名字开头、名字里有、别名里有三档）。
- app_health.dart：分批更新的健康回报与新版本反馈（[人工决策] 在文件头，服务端判定见 server/src/modules/app_health/app_health_rules.ts）：按校园日加版本的一项 HealthDay（11-27 起同一天每个用过的版本一项，[人工决策] 在文件头；版本、有没有致命错误、发过没有、只在本机的 since 给上次退出原因认版本，11-17 起另有本机原始数：各启动档的次数 launches 与帧数、慢帧数，发出去的只是中位启动档 launchTier 与慢帧档 frameTier，档位界线 healthLaunchBounds、healthSlowBounds、少于 healthFrameMinimum 帧不报）与本机记录 HealthRecord（另有当前版本第一次打开的日子与反馈交过没有）、只留最近几天 healthRecent（最多 healthEntryLimit 项）、某一刻在用的那一项 healthDayAt、该发的 healthDue、给不给反馈入口 healthFeedbackOpen、失败 AppHealthException（rejected 是服务器拒收）、中转端口 AppHealthClient（device 实现）与本机记录端口 AppHealthMemory（local 实现）。
- leisure.dart：娱乐与积分开关的来由（[人工决策] 在文件头：11-15 两条，11-16 起由联网偏好取代、不再单独收起游乐场），没有代码；删除数据在 application/leisure.dart。
- font_pack.dart：字体包（不随安装包、选用时从自建中转下载的字体，[人工决策] 在文件头）：FontPack（字体 id、注册用的族名、各字重文件）与 FontPackFile（文件名、字重、大小、SHA-256），登记表 fontPacks 现在只有衬线 serif；文件就是仓库 font_packs 目录里的同名文件（tool/font_subset.py 生成，文件名带内容哈希），换内容就换名字、旧文件留到用它的版本都低于最低可用版本；状态 FontPackStatus（没下载、下载中、文件齐全未注册、已装好、失败）；下载端口 FontPackSource（device 实现）、FontPackException、FontPackCancelled。本机文件与注册在 local/font_packs.dart。
- interruption.dart：打扰时机的上下课安静期 classQuietUntil（开课前 20 分钟到开课后 5 分钟、下课前 5 分钟到下课后 10 分钟，相连的并成一段，返回这段结束的时刻）；人工决策在文件头，其余条件见 application/app_moments.dart。
- common_free.dart：好友课表与自己课表的共同空闲。compareWeek 按好友那一周的日期对齐双方周次（任一方缺开学日时按相同周次），busyPeriods 求某周每天占用的节次，commonFree 合并双方都空的连续节次并配上作息时刻；周末任一方有课才显示周末。

# 关键规则

- 课表版本：
  - 来源只有两种：edu（教务同步）和 user（编辑、恢复）。操作类型有 edit、sync、restore 三种。
  - planSync 的判定：
    - 还没有 head 时，直接插入。
    - 内容指纹相同时，返回 unchanged。
    - 当前 head 来自用户时，返回 needs_confirm，由用户选（SyncPlan.base 带上三方合并的基准，由网关在冲突时补上）。
    - 当前 head 来自教务时，直接插入新版本。
  - restore 一律生成新的 user 版本，所以之后的教务替换必须确认，历史不会倒退覆盖。
  - 内容没有变化时，edit 和 restore 都返回原 head，不产生新版本。
  - 每学期最多保留 scheduleRevisionLimit（100）个版本，新 head 与最近一次 edu 版本受保护。持久化层 local/app_database.dart 在事务内按同一规则裁剪。
- 课表校验上限：
  - 每学期最多 500 门课，每门课最多 100 个时段。
  - 周次 1–53，节次 1–30。
  - 课程名称 1–200 字，教师和地点各不超过 200 字，学分 0–100。
  - 同一课程不得出现重复的“时段加周次”。
- 单周调整只移除原时段中的这一周。调整全部时段或整门课程，必须由用户明确选择。
- 按课名合并只在管理课程里：存储仍是每个教学班一条记录，保存时老师没变的时段回原教学班，改了老师的先并进同老师的、再占用没有时段了的教学班，都没有才新建本地课程。
- 恢复版本的说明写恢复到哪个时刻的样子（formatCampusMoment），不写版本序号。
- 节次展开：白天按采用的作息补齐节次，晚课只按当日课程延伸。全天没课时仍是空日，不补出不存在的钟点。
- 成绩：
  - 载荷上限 4MB，课程上限 1000 条，单个文本上限 2000 字。
  - 结构不符时抛 GradeDataException，由网关转成 GRADE_DATA_INVALID 并保留原成绩。
- 时间：今天、周次等业务日界只通过 campus_clock 和 week 计算；持久化的时间是 UTC ISO 字符串，展示时才转成校园时区。

# 测试

- anime_foundation_test.dart 守护动漫默认隐藏与远程开关、联网矩阵、追番编号、完播阈值、扩展信任与工作区持久化。
- anime_xpath_rule_test.dart 守护受限 XPath、规则兼容与分享脱敏。anime_danmaku_subtitle_test.dart 覆盖弹幕和字幕。快照合并与拒收边界见 anime_sync_tracker_test.dart。

- manga_domain_test.dart 守护漫画源编号、阅读锚点、章节访问状态、追踪标识、自动维护调度、历史与更新默认值、筛选和游标判等。备份互操作见 local 的 manga_tachibk_codec_test.dart。
- manga_plugin_network_test.dart 覆盖通配子域、权限重审、请求头并集、禁用头、限额、图片引用和解密声明。manga_script_crypto_test.dart 核对 NIST SP 800-38A 向量、填充与图片和脚本各自的输入上限。
- manga_reader_geometry_test.dart 覆盖阅读方向与坐标换算、整页底图和跨采样绘制、超长图瓦片边界、奇数宽拆页、双页纠偏、裁边、热区、字节预算与预取。
- manga_text_normalize_test.dart 覆盖多语索引、字段查询和迁源相似度，数据库回填见 local 的 manga_database_test.dart。
- manga_query_test.dart 覆盖章节号识别、自然排序、搜索条件组合与非法输入。
- manga_chapter_recognition_test.dart 覆盖归档后缀、汉化组、书名括号、卷章拆分、纯章号和多文件共同书名。
- app_background_sync_test.dart 守护多消费者调度与交接，display_orientation_test.dart 守护窗口租约。

- edu_distribution_test.dart：签名目录字段、上限与错误路径，发布与运行时使用同一套校验。

- 教务适配错误码与通用协议规则：edu_adapter_gateway_test.dart。

- 课表：schedule_edit_test.dart、schedule_merge_test.dart、schedule_version_test.dart、period_day_test.dart。
- 课程实例与下游：reminder_test.dart、calendar_export_test.dart、home_widget_test.dart。
- 成绩、卡片与更新规则：grades_test.dart、share_card_test.dart、app_update_test.dart；开屏画作清单与轮换：painting_test.dart。
- 同步记录（读写边界、文案与通知）：sync_record_test.dart。
- 开发者的话与打扰时机（清单解析、弹信规则、安静期）：developer_notes_test.dart；节日规则：festival_test.dart；联网偏好：network_mode_test.dart。
- 字体包（登记与仓库文件一致、本机文件与下载）：code_conventions_test.dart、font_pack_test.dart。
- 灰度与分批更新（分桶向量含等级加权、配置解析、编排、签名下发、发版清单的放量表、本机记的等级与批次；第 2 版的条件与参数、两份签名、拉取退回第 1 版、点名的判定、本机记录与中转客户端）：rollout_test.dart。
- 面向用户的文案写法（节次、学分、按远近写的时刻、不及格）：campus_text_test.dart。
- 有界请求内核（超时管到响应体、取消、响应上限、请求记录、堆栈、公网地址与只连公网、记连接的内核按真连接分出超时卡在哪一步）：campus_http_test.dart；密码学小工具（严格解码、验签）：campus_crypto_test.dart。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/domain
- 本目录的标记位于灰度（rollout.dart 文件头，含 11-16 混合判定与本机签名上传两条）、功能开关登记（feature_flags.dart 文件头）、自动同步与三方合并（auto_sync.dart 文件头）、共用请求内核（campus_http.dart 的 CampusHttp）、日志出口、节次展开、单周调整、按课名合并、版本恢复、开发者的话（developer_note.dart 文件头）、打扰时机的安静期（interruption.dart 文件头）、节日（festival.dart 文件头）、娱乐与积分的开关（leisure.dart 文件头）、诊断包上传（diagnostic_upload.dart 文件头）、字体裁剪与字体包（font_pack.dart 文件头）。

- edu_plugin_manifest_test.dart：清单逐字段拒绝、单个 SPDX 许可标识符格式、readCookies、pacing.pathPrefixes 共用配额与版本规则。
