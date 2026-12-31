# gateway 网关

- 教务网关组合 edu 和 local，实现 domain 端口 CampusGateway 并管理账号生命周期。对上层返回 GatewayResult，按类型把异常转为 GatewayCode。漫画工作区独立于教务账号，见下文。

# 线路与插件中心

- endpoint_route_hub.dart 按完整业务键合并主动探测，订阅者独立计时，EndpointProbeProgress 保留派发与拒绝响应头，未发出不熔断。传输收尾后归还并发槽。Bangumi 的在途旧结果不能提前解除限流。纯速度推荐和切线共用 faster。回归见 endpoint_route_hub_test.dart。
- plugin_hub_distribution.dart 仅对固定地址、签名者和仓库身份匹配的中心重写传输地址，按用途核对摘要路径，按响应头与有界错误前缀分类。旧签名目录和同摘要资源缺失可切镜像，本机提交失败不影响验签状态。见 plugin_hub_distribution_test.dart。
- 单条镜像测速只核验目录和防回退水位，不提交新目录。镜像校验失败按签名域、用途与资源分别保留，同资源通过复核后解除。每镜像超出 _verificationLimit 时，本次 Hub 生命周期禁止手选。
- manga_extension_service.dart 启动先重放注册与撤回，旧安装由重验目录中的版本和包摘要证明归属。提交撤回后在存储锁内先失效整批租约与下载，再逐包清理，失败保留待办。
- anime_extension_service.dart 逐跳复核 HTTPS 和授权。图标交付前复核 SQLite 公钥、注册表身份与授权代次，复用同代已验签目录，上限见 _iconCatalogLimit。

# 动漫工作区 anime

- anime_background_runner.dart 按 batchSize 轮转在看条目，请求和提交前复核追番代次、灰度、联网、校园安静期与预算。首次仅记基线，单轮合并提醒，见 anime_maintenance_test.dart。
- maintenance_network.dart 为漫画和动漫维护核对活动无线接口，不能保证传输期间系统默认路由不变。
- anime_offline_lease.dart 通过媒体网关提供本机分片和 iOS 外播、鸿蒙投屏 MP4 的限时访问。租约绑定首次核验的成品代次，离线 HLS 和本机密钥经授权租约读取，不向外暴露文件路径。见 anime_offline_lease_test.dart。
- anime_gateway_workspace.dart 的 openAnimeGatewayWorkspace 按设备目录共享服务与下载队列，最后一个入口关闭时释放。clearAll 停止旧服务后清动漫库、离线文件和独立凭据，再次访问可重建。见 anime_integration_wiring_test.dart。
- 多入口按设备串行读改写偏好，存储成功后更新离线配额与调度并发。联调可用 createClient 独立回放各上游传输。
- 启动离线对账不阻塞目录。写入和配额检查等待本代对账，关闭和清空等待收尾，重启不自动联网。
- 打开与本机读写不触网。工作区逐次核对 NetworkPolicy，前台目录和封面只核对 animeBrowse，自动维护另查 animeAuto。见 anime_foundation_test.dart。
- anime_gateway_http.dart 为浏览、图搜与弹幕封装公网请求、取消、超时和错误分类。AnimeTtlCache 限时、限条数与总权重。重定向逐跳复核，图搜上传和弹幕签名不转发。
- AnimeSourceCookieJar 只在工作区内按番源和精确 origin 保存交互验证结果。过期、来源变更或退出清理，供搜源、播放与下载共用。导入的 API Cookie 仅用于原站原阶段，不随规则持久化。
- anime_bangumi_client.dart 管发现、搜索和条目，作品和分集按上游原始页长翻页，主动刷新绕过缓存。showNsfw 默认关闭，变更后取消旧请求并清空缓存。anime_bangumi_query.dart 兼容导出领域查询条件。
- 公开目录按操作、分页协议、手选与模式选线。_probe 限制非末站时长，季度共用整轮预算。评论只走 p1。仅连接失败、传输超时和临时服务错误可换线，见 anime_catalog_gateway_test.dart 和 anime_catalog_binding_test.dart。
- anime_gateway_workspace.dart 转交选集身份、时间表批查与历史批量追番。线路选择写入成功才应用选线并取消旧请求。probeBangumiRoutes 经 EndpointRouteHub 调度匿名公开样本，缓存命中不计健康。其它句柄只接收已提交的设置变更。后台维护每次请求前复核目录模式、镜像与手选。
- anime_bangumi_covers.dart 校验测速样本首帧，按工作区、授权和网络代次接收海报读数。限流期间允许命中缓存，暂停同站取图。停用中继或切回仅官方时撤回在途图片和探测，见 anime_integration_wiring_test.dart。
- 自选镜像及 SUPERXD_ANIME_BANGUMI_MIRROR 可带 HTTPS 路径前缀，边缘转发见 server/edge/bangumi_forward.ts。内置公开镜像只接收 v0 和旧日历。镜像不带认证，账号同步只走官方。
- anime_bangumi_graph.dart 排列前传与续集，anime_bangumi_people.dart 解析人物、吐槽与分集。
- anime_trace_moe_client.dart 支持单次取消解码与传输，仅上传校正方向并脱敏的 JPEG 或用户选择的公网图片链接。anime_dandan_client.dart 管弹弹play 选集与弹幕缓存。构建时缺 SUPERXD_DANDAN_APPID 或 SUPERXD_DANDAN_SECRET 即停用该来源。
- anime_media_resolve_guard.dart 在调用原生桥和交付候选前核对 animeWebResolve，清除时取消在途会话。手动验证用 verifySource，观察按工作区、番源授权和 Cookie 分区。
- anime_media_gateway.dart 按授权代次签发回环租约，媒体与动态 CDN 逐跳验公网，跨站过滤凭据。扩展变更时旧租约失效。
- anime_media_playlist.dart 展开 HLS 变量，按偏好过滤普通点播中的插播组。直播、加密、初始化段与字节范围保留原序。
- anime_media_gateway.dart 的 readSidecar 只接受当前租约，逐跳核对来源、时限与字节数，撤权中断在途请求。见 anime_gateway_media.dart。
- anime_extension_service.dart 管 Kazumi 规则与签名扩展，官方验签经组合根注入，第三方仓库固定公钥。inspectExtensionRepo 验签后展示指纹。新装即启用，升级保留开关，扩权单独待审。
- 容量见 _repoLimit、animeKazumiRuleLimit、animePluginInstallLimit 和 _registryLimit。anime_kazumi_catalog.dart 管内置镜像轮换与自定目录，见 anime_kazumi_catalog_test.dart。
- 签名仓库身份、目录和一笔待登记记录原子落盘，持锁登记 SQLite 列表。中断后查询或操作前先对账，见 anime_extensions_binding_test.dart。
- 移除仓库时清理候选并撤权，保留已装包及其签名指纹与防回退水位至卸载。排序和置顶随安装数量受限。
- anime_extension_search.dart 在搜索、选集与解析时复查来源授权。验证页只保留最近一次失败入口，等待用户亲自操作。草稿只返回验证诊断，不保存入口。
- readAnimeResponse 为规则与脚本有界收取验证页。429 收到头即登记冷却，最长见 AnimeRequestWindow.maxCooldown。验证入口保留期从冷却结束起算，见 anime_search_cases.dart 和 anime_router_cases.dart。
- anime_script_arbiter.dart 按计算步骤借用 QuickJS，教务优先，等待网络或 DOM 查询前归还。anime_source_router.dart 管并发搜索、失败冷却和线路体检，与脚本共用 AnimeRequestWindow。
- 测速保留手动锁定。未签名规则只探测授权搜索站点的根路径，不携带查询词和自定义请求头。
- anime_download_queue.dart 管 HLS、MP4、弹幕与字幕的独立下载。任务达到 maxTasks 时拒绝新任务，移除后补入旧成品，见 anime_download_cases.dart。
- 重启恢复成品与暂停记录。用户继续时按公开条目引用或摘要重新解析，无后缀媒体按响应判别。POST 清单直接消费已观察的正文，队列总预算见 manifestBudgetBytes。离线校验与配额见 lib/local/CLAUDE.md。
- 公开条目引用仅在本机随分集进度、来源绑定与任务保存，清除时移除。MP4 进度包含续传前缀，HLS 按实际分片计数。主视频与附属文件分开验收和重试，清完成记录保留成品。身份兼容见 anime_download_identity_test.dart。
- anime_syncplay_client.dart 以生效倍速外推，暂停与缓冲冻结本机时钟。见 anime_syncplay_cases.dart。
- anime_syncplay_client.dart 的一起看连接与重连均需 animeSync，默认 TLS，显式 TCP 不发密码。普通房按标准文件名和集号匹配，旧房保留统一身份。仅传输中断和超时可触发退避重连。退出时按原会话核对，避免误关新房间。
- anime_bangumi_sync.dart 通过 animeTracker 核对授权、同步收藏与分集。分集只用 episode.id。自动回写另查授权开关、animeAuto 和无痕。写前保存意向，结果未知先回读核对。明确未授权时至多刷新重放一次。
- 系统回调按 state 摘要匹配后一次消费，验证与凭据提交前复核本次授权和灰度。手动粘贴仍先消费再校验，见 anime_sync_tracker_test.dart。
- anime_webdav_sync.dart 经 animeSync 同步 SuperXD/anime/ 下的 SXDW1 加密快照，换凭据或密钥时撤销旧会话。连接测试只查所配目录属性。默认要求强 ETag，分叉返回冲突，写入结果未知不重发。
- 合并前 validateSyncSnapshot 复核已有分集与季映射。跳过的旧追番不覆盖同编号远端，分别记录本机和远端基线。
- 冲突预览按两端分别计算新增、修改、删除和恢复。合并先比较时间再裁剪墓碑，初版快照无墓碑仍可读取。
- AnimeLocalBackup 的 ZIP 仅含 SuperXD/anime/snapshot.sxdw，大小上限见 maxBytes。导出与恢复无需服务器，恢复前确认覆盖并重新核对密钥指纹与本机版本。
- anime_gateway_clients_test.dart 覆盖协议、图搜和媒体租约。anime_extension_router_test.dart 覆盖双轨扩展、脚本仲裁与线路。anime_download_syncplay_test.dart 覆盖下载和一起看。动漫追踪和同步见 anime_sync_tracker_test.dart。

# 漫画工作区 manga

- manga_gateway_workspace.dart 的 openMangaGatewayWorkspace 组合本地工作区、安全存储、连接器和章节下载队列。先读本地源或已发布的离线章节，仅限已下载时禁止读页回落远端，仅手动重试的阅读请求可跳过单页缓存。清除数据同时清理凭据和工作区文件。MangaExternalStoragePort 由组合根注入，下载队列与本地源共用工作区的目录及物化缓存。
- manga_gateway_workspace.dart 的 readerPages 将离线或在线来源随清单交回。邻章预读与切换共用同一章的索引查询，有离线记录而原件缺失时禁止回落远端。
- resolveRemoteCover 按同书预览、详情、搜索及原生备选补图，候选共用 _coverPool 和 MangaRemoteCoverRef.timeout。换图床保留原生候选，遇到挑战即停止。仅允许验签仓库、当前包及封面引用均匹配的公开图源经 manga_remote_http.dart 的 relayCover 匿名直连 wsrv.nl。
- _coverRevisions 按图源有界保留，撤权后失效。resolveRemoteCover 合并相同请求，最后一个订阅者离开时取消。前台浏览可取图，仅限已下载只读缓存。无痕命中不续期，未命中交付内存缩略图。普通单书同步经 mangaCoverPath 核验后补齐缺失或失效封面，失败保留书目。并发换图见 manga_gateway_workspace_test.dart。
- resolvePluginIcon 复用封面调度与取消，仅接受已绑定仓库的有效签名条目，刷新或移除时撤销。manga_remote_http.dart 的 pluginIcon 检查 mangaBrowse 和 mangaExtensions，与 extensionFile 共用无凭据的公网 HTTPS 逐跳校验。安装和缓存测试见 manga_plugin_icon_test.dart。
- manga_tracker_service.dart 处理六家直连追踪。验证账号后才保存令牌，授权挑战限时单用，仅接受本应用回调。MangaBaka 的个人令牌与 OAuth 使用不同请求头。自动追踪先回读，禁止创建收藏或回退进度，结果未知留待核对。见 manga_tracker_service_test.dart。
- manga_tracker_service.dart 与浏览器授权共用客户端 ID 校验。手动推送基于最新远端记录逐项合成日期，清空按服务编码。写后回读、拉取和维护共用待核对字段与章号。旧版待核对意向仅在用户确认对应作品后按远端进度解除，见 manga_m6_trackers_test.dart。
- manga_enhanced_tracker.dart 复用自托管实例绑定与凭据回写章节进度，见 manga_m6_trackers_test.dart。
- manga_webdav_sync.dart 经 CampusHttp 访问同源 HTTPS 或局域网 HTTP 目录，不跟随重定向。只保留一份 SXDW1 加密快照与公开计数清单。远端清单缺少有效时间或计数时摘要未知，版本复核独立保留。限制见 _snapshotLimit，优先强 ETag 和条件写入。显式兼容模式预检密文，条件头被拒后仅允许手动再次比对再降级，写后逐字节回读。快照已确认时保留同步结果，并单独报告本机记录或排程故障。见 manga_webdav_sync_test.dart。
- manga_background_runner.dart 先读维护快照，启用且到期才经所有权协调器开库。前台借用工作区，交还时只打断本轮。停机和交接见 manga_background_sync_test.dart。
- manga_maintenance.dart 在本轮预算内依次处理书架、追踪、私有备份和可选的加密同步。自动同步按追踪周期检查，版本冲突时停写。仅本机允许到期的本地备份。摘要分别报告私有备份和外部副本登记结果，排程失败时保留摘要并回读偏好。书架以游标轮转，每轮最多更新 20 本、自动入队 20 章，自动下载逐跳检查 mangaAuto，iOS 入队前复核前台状态。
- manga_extension_service.dart 的 inspectExtensionRepo 验签并匹配已有信任。每个地址只保留最近一次预览，上限见 mangaRepositoryLimit。确认绑定签名身份和授权代次，同版要求同信封摘要。移除后保留已安装包，停止目录更新和待审升级。
- manga_extension_service.dart 的 checkExtensionUpdates 在写锁外限并发取目录，提交前复核仓库、签名与版本。启动只查已安装扩展所属仓库，手动检查全部，不自动安装。上限见 mangaRepositoryLimit。
- manga_extension_service.dart 的 extensionRepos 保留不兼容条目与原图标授权，按当前构建和 API 标记兼容性。安装与批准待审升级时复核，人工决策见 extensionRepos，回归见 manga_extension_catalog_test.dart。
- manga_extension_service.dart 在停用落库后逐源清理验证会话。分级收紧提交后先摘除全部越级绑定，再逐源关闭连接、取消下载并汇总错误。回归见 manga_extension_catalog_test.dart。
- manga_extension_service.dart 校验签名目录、版本、撤回、构建号、SPDX 声明与包摘要，拒绝 `superxd.builtin.` 保留前缀，并在打开或读取时幂等清理旧版已退役的 `superxd.builtin.json_catalog` 遗留记录、未完成下载（含后台未启动队列时的 `cancelServerPersisted`）与偏好（保留书架与离线章）；外围安全库或包文件清理失败时经 `.retire_builtin_pending` 待办标记隔离记录并在下次开库自动续清，不毒化网关与其他扩展。外部扩展新装即启用，同仓升级保留启停状态，权限扩大只暂存，批准后生效。损坏包单独隔离。敏感偏好不进脚本。更改授权后撤销在途任务，已发布的离线章仍可读。
- manga_route_workspace.dart 通过当前绑定提供只读快照。单项复测与图源体检都不改选线。首次绑定恢复选择，切线在提交前复核工作区、网络、授权与偏好，撤销核对包摘要、版本、现值与持久选择修订。manga_extension_service.dart 对单纯换线只替换连接器，保留下载队列。
- manga_route_probe_service.dart 只推荐通过格式校验的线路，未派发的探测单列为未测完。manga_remote_http.dart 的 probe 与脚本共用请求窗口和冷却，限时及验证页前缀见 probeTimeout、_probePrefix。前台探测检查 mangaBrowse 和 mangaRemote。
- manga_route_probe_test.dart 守护并发、限流、脱敏、取消和切换阈值。manga_route_workspace_test.dart 覆盖授权、存储、故障转移、体检与前后台门禁。
- manga_script_arbiter.dart 对漫画之家按实际章节响应核实书籍别名和正文目录（覆盖完整 slug 反向归属、未绑定纯数字回链统一要求同章号、禁止未绑定冒用已知书别名与多图/跨键封面核验及查询参数白名单）。包子按书键与卷章槽位校验。清单、动态解析和逐跳请求共用同一归属。manga_download_queue.dart 对受影响的暂存页隔离守卫版本，保留已发布的章节和阅读锚点。
- manga_script_arbiter.dart 每次只持有一个纯计算步骤的漫画优先级租约，交还后由 MangaScriptExecutor 与 manga_remote_http.dart 共用请求队列和主机冷却。_Budget 区分章节和普通入口的累计时限、步数和请求次数。教务抢占只重算本步，见 manga_script_arbiter_test.dart。
- manga_extension_service.dart 的 snapshot 仅在同一本书的一次同步内复用成功 GET，退出即清理。manga_remote_http.dart 的 MangaSnapshotCache 按地址、实际请求头与编码区分，单次上限同 metadataLimit，响应体合计最多 16 MiB。
- manga_extension_service.dart 的 _FilterCache 按实例与普通偏好指纹保留最近 32 项。打开筛选时按需执行，成功缓存 6 小时，失败沿用旧值或清单，30 秒或限流冷却后再试。
- manga_search_migration.dart 的 browseSource 只把网址交给扩展分支，manga_extension_service.dart 按元数据站点和 resolveLink 能力路由，不回退关键词搜索。
- manga_script_arbiter.dart 与 CLI 共用目录、详情、章节、页面、resolveLink 和 resolveImage 校验。章节 scanlator 兼容 group，pages 兼容 getPageList。按授权规则及命中子域生成验证入口，后台和下载不生成入口。宿主助手、响应头及编码见 docs/manga_source_sdk.md。
- manga_search_migration.dart 只对真实首跳 GET 的临时故障签发一次换线资格，限唯一匹配的当前目录组及原连接器。换线仍保留历史 GET 来源，manga_remote_http.dart 在实际派发前拒绝自动重读中的 POST。验证见 manga_route_workspace_test.dart。
- manga_search_migration.dart 合并图源置顶状态，按 globalSearchConcurrency 并行搜源。迁源保留成功候选，无候选且搜索不完整时报告图源错误和限流截止时间。按稳定章键叠加增量后只匹配唯一的非负章号，写入和提交前复核授权。扩展目录与安装检查 mangaExtensions。
- manga_search_migration.dart 手动更新检查 mangaBrowse，到期检查 mangaAuto，抓取和通知新章前复核收藏。移出书架后取消该书的排队和在途请求，计入跳过并推进游标。未取消时记录最近检查。跳过规则与元数据刷新见 MangaUpdatePreferences，自动下载的分类排除只影响入队。
- manga_script_runtime_test.dart 覆盖真实脚本、教务优先、千章分页、逐跳请求头和响应头、单书 GET 复用、链接路由、动态筛选和 Next.js 提取边界。manga_extension_catalog_test.dart 守护签名域、吊销、权限复审、回滚、分组筛选及扩展封面入架和在线、离线重组。manga_search_migration_update_test.dart 覆盖搜索、迁源、日历与离线阅读。
- manga_remote_http.dart 经 CampusHttp 逐跳校验地址，公网默认用 publicOnly。自托管目录逐跳同源，跨源移除认证头。扩展按清单校验请求头，重定向按目标和实际方法裁剪，同源也不恢复移除的头。图片、详情、章节和读页等 GET 等待清单限频窗口时让出网络槽位，不重试 429。日志用脱敏 logUri。
- 扩展声明 decrypt 的图片先核对传输长度和验证页，在同一并发名额内用 Isolate 解密，明文图直接透传。缓存和离线章只接收经原生探图的明文。见 manga_script_arbiter_test.dart 和 manga_extension_catalog_test.dart。
- 响应限额见 metadataLimit、coverLimit 和 pageLimit，传输层不重试。429 按主机共享冷却，时限与主机数上限见 _recordCooldown。
- 手动浏览、搜索、封面与阅读器邻页预取检查 mangaBrowse 和 mangaRemote，手动下载检查 mangaDownload 和 mangaRemote。自动刷新受 mangaAuto 限制，策略见 domain/network_policy.dart。
- manga_remote_connector.dart 定义浏览、章节和读页接口，书名允许认证词及双斜线，仍拒绝完整链接和实际凭据回显。封面复用实例认证，脚本封面跳过 MangaImageResolver 的章节解析。页地址与请求头只在内存中传递。
- manga_remote_connectors.dart 适配 Suwayomi GraphQL 与手选 REST、Komga、Kavita 并接入 OPDS。Kavita 的并发认证共用同一请求，密钥和令牌不得进入日志。
- manga_opds.dart 读取 Atom 与 JSON 目录、同源 OpenSearch、归档和图片。XML 按事件解析，拒绝文档类型和外部实体。OPDS 归档按租约清理，整包同样受 pageLimit 限制。只保留最近一页，游标和待选目录引用各不超过 _maxItems 的两倍。迁移定位符按实例复用一个安全槽，绑定回执、书号和授权代次，提交后发布，开库或核对时补齐。
- manga_download_queue.dart 按 downloadConcurrency 调度，每章用 _pageWorkers 并行取图，按页序核验落盘，失败或取消时等所有任务收尾。与阅读共用 MangaRemoteHttp 并发限制。队列上限见 MangaDownloadPreferences.maxTasks。启动先应用读图缓存上限再核对任务与文件，整队或单章暂停均保留已核验页，继续只唤醒已暂停任务，取消清除暂存。重启后由用户继续。外部章节发布使用图源、书名和章名。手动删除与读后删除须先核对授权和文件，成功后才清除索引。
- manga_download_queue.dart 在锁内圈定按书取消的任务并中断在途请求，锁外等各任务落库收尾。调序固定已结束位置。重试和继续前先检查待核对凭据。批量重试只取未冻结的普通失败。解除冻结后重新调度排队章，见 manga_server_editor_test.dart。
- manga_download_queue.dart 与 manga_maintenance.dart 在自动入队落库的同一串行区复核收藏，手动下载不受限制。去重落库后、调度前发入队回执。到期删除即使没有终态任务也广播本批离线索引变化，见 manga_download_queue_test.dart。
- 下载任务按 instanceId 归属图源，失败按错误码映射 MangaDownloadFailureReason，入库仅保留脱敏提示。认证过期使用 authRequired，交互验证保留独立原因，重试清除旧错误。
- 章节清单的请求头、解密与重组声明参与续传摘要。逐页获取动态声明，暂停后沿用已核验页的布局，发布时核验完整布局。解密密钥不入库。
- 下载章清单与图片前按需复核 Wi-Fi。仅超时和临时网络失败退避重试，每章共用 downloadRetries 次，认证、限流、验证和写盘失败不重试。
- 下载配额含已发布、暂存、在途页和打包副本，预留 MangaDownloadPreferences.headroomBytes。读后删除默认关闭，保护书签、已固定章节和在读租约。
- manga_remote_http.dart 的 mangaLanHttp 供自托管和 WebDAV 共用，局域网 HTTP 直连并在发送前核对实际对端。图片 CDN 可声明 HTTP 或由授权入口跳转，明文和未授权目标不携带验证会话。
- manga_remote_http.dart 识别常见验证页。会话仅按已授权的 HTTPS 目标主机匹配。自托管会话绑定 cacheId，换凭据草稿不得继承。迁移预览只在本次请求内使用临时会话。前台验证保留查询和片段，含实例凭据的地址不进入验证窗口。
- manga_remote_http_test.dart 覆盖并发、真实回环连接、分发跳转、交互验证与逐跳会话。manga_remote_models_test.dart 核对私网地址、OPDS 定位符及书名边界。
- manga_remote_connectors_test.dart 覆盖连接器协议、地址和凭据边界、联网策略与冷却。manga_download_queue_test.dart 覆盖旧库迁移、并发、断点、配额、原子发布、隐身、单页重取、并发租约、断网阅读与已开页导出。
- manga_gateway_workspace_test.dart 核对授权与书库绑定、换凭据与删除、封面合并与清理、仅本机策略、清除时在途请求和 OPDS 临时归档回收。维护回归覆盖游标轮转、仅无线网络、iOS 转后台、切换仅本机与取消。

# 教务网关文件职责

- edu_errors.dart：适配失败到网关码的统一映射；内置兼容码的人工决策在文件头。

- account_access.dart：账号生命周期接口 AccountAccess。教务改密默认不支持。
- 强制改密复用 edu_auth.dart 登录暂态，策略不符可续交。主动改密由 account_gateway.dart 单独创建适配，取消或切换即释放，成功时在切换锁下仅更新已保存的凭据。静默重登遇到强制改密暂停，不删凭据。回归见 edu_password_gateway_test.dart。
  - 继承 ChangeNotifier，并实现 CampusGateway。
  - 提供代次 generation、当前会话与身份、记住账号（含已登录时输密码重新开启 rememberWithPassword）、登出与会话过期、旧库导入状态。
  - 页面和 AppSession 只依赖这个接口；login 与 loginRemembered 可传 schoolId，省略仍用内置学校；activeSchool 与 activeAdapterBinding 给账号页读当前学校与绑定。
  - scheduleChanges：学期、课表、作息、开学日或提醒设置在本机写入成功后通知，组合根据此重新对账课前提醒；默认实现从不通知。
  - recordSync、readSyncRecords：同步记录（人工决策见 domain/sync_record.dart），默认实现不接库（测试替身用），AccountGateway 转给账号库。
- account_gateway.dart：AccountAccess 的实现 AccountGateway，同时实现 EvaluationPort（评教读取走 recover: true 并为单门表单绑定代次与 sessionRevision，非幂等写入走 recover: false 并阻断跨账号/旧修订/恢复中提交）。这个门面只负责选中固定的账号上下文。
  - 活动上下文包含身份、会话和该账号专属的 EduCampusGateway。
    - 业务调用经 _dispatch 转发，并记录在途请求数。
    - 账号变化后，迟到的调用返回 ACCOUNT_CHANGED。
    - 写入类调用经 _notifyWrite 包一层，成功后触发 scheduleChanges。
  - 切换锁：登录落定、退出、会话过期、旧库导入和关闭都在同一把锁里执行。切换前，旧上下文先停止接收请求，并等在途请求全部结束。
  - 登录：
    - adaptersFactory 在每次造适配时取注册表的最新学校配置；学校 id 固定在本次登录暂态，验证码续提与自动重登沿用绑定，未知学校不会退回默认学校。schoolBindingGuard 由组合根注入，账号切换锁内再取学校变更锁，核对学校仍存在后才开账号库，直到提交或回滚完成才释放；教务认证不占学校锁。
    - 每次尝试都新建一个 EduAuth 和一个客户端，用尝试编号（epoch）防止旧尝试回写。
    - 成功后依次写会话、激活账号索引，再按用户选择写入或删除凭据。任何一步失败都回滚到原值。
    - 只核对（rememberWithPassword，关闭后重新开启记住账号）：以当前学号走同一套尝试与验证码流程，认证成功只写凭据，不换会话与客户端、不加代次（[人工决策] 在方法上）。
  - 脚本适配恢复及下一次联网调用时同主版本保留快照（本机会话行缺失不算换版失败，绑定在换上后才写，摘要变化清掉 recoveryBlocked 并通知）并更新绑定；主版本变化清协议会话、保留本机身份和数据，同步时报 SESSION_EXPIRED 进入自动重登。内置适配仍严格比版本。
  - restoreLocalSession：只用本机会话恢复，给后台自动同步启动时用：恢复不了就算了，不拿记住的账号登录、不清活动账号指针、不写提示（之后同步中遇到失效照常按下面「同步中会话失效」自动重登）。
  - keepSessionDuring：自动同步期间教务说会话失效也不丢本机会话行（不打断，人工决策见 domain/auto_sync.dart）；在切换锁里写回，期间账号变了、或账号索引里的当前账号已不是它（另一份引擎退出了登录）就不动，手动操作遇到失效仍按原规则清掉。这期间自动重登没成只算这一轮，结束时恢复进来时的「不再自动恢复」标记。
  - 启动恢复（不访问教务，人工决策在 restoreSession 上）：
    1. 先用本地会话恢复。
    2. 本地会话行没了但保存了凭据时，用本机数据进应用（姓名从账号索引补，班级等同步再学），第一次同步按下面「同步中会话失效」自动重登。
    3. 没保存凭据的进登录页；读凭据出错时提示手动登录、不清活动账号指针。
  - 同步中会话失效：
    - 保存了凭据时，自动重新登录，再重放这次请求；并发请求共用同一次恢复。
    - 重登时教务连不上（超时、连接失败、限流、教务不给结果、HTTP 错误，见 _unreachable）报原错误码，不转登录，也不挡下次自动重登。
    - 密码错误、错误次数超限或账号锁定时删除凭据；这些、要验证码或重放后仍失效，都报会话失效（页面转登录），该上下文不再自动恢复。
  - 登录成功、会话恢复成功、退出和导入完成时，代次 generation 都会加一。
  - 姓名：登录不给，同步课表时教务才给。学到后记进账号索引的显示名，并更新活动会话、发通知（我的页随之刷新）；登录时会话行里没有就从账号索引补回，自动重登后把当前会话已知的写回（会话失效时整行会话已被清）。
- edu_auth.dart：一次登录的暂态 EduAuth。
  - 账号密码只在本次认证过程中暂存；提交验证码时沿用同一个会话。
  - 用 epoch 和 busy 标记防止并发提交与迟到回写。
  - persistSession 把会话和学期写入账号库。固定账号网关和切换门面共用这一个方法。
- edu_campus_gateway.dart：固定账号的 CampusGateway 实现 EduCampusGateway，只依赖 EduAdapter 的协议能力。
  - 读操作只读本地库，例如 readSchedule、readGrades、readGradeYear、readBells；同时实现 WarmCampusGateway，按本机库写修订号维护内存热缓存（启动与切账号后经 warmPrimary 预热当前学期），供页面首帧同步 peek、省去推入首帧的空白占位。
  - 同步操作访问教务网络：syncTerms、syncSchedule、syncGrades、syncBells；另实现 EvaluationPort（与常规教务网络同步双向互斥冲突报 SYNC_BUSY，远端确认成功后本地快照写入异常不改判可重试失败）。成绩同步与其他网络同步互斥，冲突时返回 SYNC_BUSY。
  - syncSchedule：写库和更新姓名前，核对适配返回的非空学号与当前会话。发现本地有自定义版本时不写入，只返回确认文案；由 planScheduleSync 判断（冲突时带上基准，最近一次教务同步的版本），再由 commitScheduleSync（整份）或 commitScheduleMerge（逐项合并）提交。
  - holdScheduleSync、readHeldScheduleSyncs：等用户来选的教务课表；readAutoSync、saveAutoSyncSetting、recordAutoSync：自动同步的设置与上次结果；recordSync、readSyncRecords：同步记录（最多 50 条）；都只读写本机账号库。
  - syncGrades：
    - 两份成绩页的抬头学号和学期都必须一致。脚本按学期 id 核对，以教务显示名或所查学期名入缓存。
    - 学校的空成绩页没有抬头。此时要求两份都明确为空，并重新核对会话身份；已有非空缓存时不覆盖。
    - 只展示教务明确给出的“合计”，不自行推算。
  - useBellsSource：只能采用某学期的原始缓存，而且时间必须完整有效。
  - 同一个脚本适配的网络同步在读快照至写回间互斥。成功时更新现有会话行中的快照，取消、失效或已被新会话替代的响应不能重建旧会话。
  - _guard 把异常映射为错误码：
    - GradeDataException → GRADE_DATA_INVALID
    - RevisionConflict → REVISION_CONFLICT
    - ScheduleConflict → SYNC_CONFLICT
    - ScheduleValidation → INVALID_SCHEDULE
    - KingoCallException → 异常自带的错误码；会话失效时同时清除会话和 cookie（自动同步经 keepSessionDuring 写回）
    - 超时 → NETWORK_TIMEOUT
    - 格式异常 → UPSTREAM_FORMAT
    - 网络异常 → NETWORK_FAILED
    - 数据库异常 → LOCAL_STORAGE_FAILED
    - 其他异常 → OPERATION_FAILED

# 教务网关关键规则

- 账号换适配用 changeAdapter，在同源学校之间重新登录；该账号已开启记住账号时一并更新已存凭据（[人工决策] 在方法上）。同步轮次由 withSyncAdapter 固定适配，脚本自动重登也复用该版本与配额；切账号后旧轮次返回 ACCOUNT_CHANGED。

- 新增 CampusGateway 方法的步骤：
  1. 在 domain 端口里加方法签名。
  2. 在 EduCampusGateway 里实现。
  3. 在 AccountGateway 里经 _dispatch 转发；需要会话恢复的网络同步传 recover: true。
  4. 补齐 test/fixture_campus_gateway.dart 和各测试替身。
- 任何异常都不得穿出网关。新的失败类型先在 domain/gateway_code.dart 登记。
- 旧上下文的迟到结果一律丢弃（返回 ACCOUNT_CHANGED），不得写入新账号的库，也不得改动新会话。
- 登录密码只在 EduAuth 里暂存到认证结束。认证成功后，只有用户选择了记住账号，才交给 CredentialStore。

# 测试

- edu_distribution_binding_test.dart：签名安装、同意、同步轮次固定版本（含失效自动重登）、跨主版本回滚与换适配的旧代次保护。

- edu_plugin_upgrade_test.dart、edu_plugin_background_test.dart：脚本升级、模式开关、后台入口按绑定造适配；cancelActiveRequests 统一取消内置青果与脚本适配在途任务（cancelScriptRequests 保留仅脚本取消），系统后台叫停时立即调用。
- edu_school_binding_race_test.dart：先删除则晚到登录不写索引、账号库或凭据，先绑定则删除等待后报占用，取消与文件写入失败释放锁。
- edu_school_account_test.dart：自填学校登录、同学号跨校独立库、自动重登与重启、学校缺失本机读取、后台同步按绑定造适配。

- edu_script_gateway_regression_test.dart：脚本课表归属、跨方法会话与 Cookie 重启、取消和晚到失效、成绩学期 ID 与显示名及旧缓存回读。
- edu_adapter_gateway_test.dart：非青果适配的快照、能力、显式空、抬头、合计、作息来源、互斥、错误码与缺失适配恢复。
- account_isolation_test.dart、account_lifecycle_test.dart、remembered_session_test.dart、kingo_gateway_test.dart、kingo_auth_test.dart（一次登录的各条分支：验证码、密码错误与锁定、迟到回写、处理中重复提交、异常换码与落库）、sync_boundary_regression_test.dart。
- 页面与同步用的合成数据网关是 test/fixture_campus_gateway.dart（读 assets/fixtures），新增端口方法时一并补齐。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/gateway
- 本目录的标记位于以下几处：
  - 成绩空页的接收条件
  - 只展示教务合计
  - 作息来源只引用原始缓存
