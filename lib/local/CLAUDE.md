# local 本地存储

设备上的持久化只依赖 domain，不访问网络，也不感知页面。数据库通常放在 getDatabasesPath 下，iOS 上组合根将其改到应用支持目录的 databases，Documents 留给「文件」App。漫画库随百宝箱工作区存放。

# 文件职责

- plugin_hub_preference.dart 原子保存漫画和动漫共用的一个镜像 ID，不随工作区备份或同步。
- cinema_mode_store.dart 的 FileCinemaModePrefStore 串行原子更新 toolbox/cinema/mode_pref.json，仅存启动模式与上次模式，缺失或损坏时回落普通模式，与两库无关。
- anime_maintenance_store.dart 在动漫目录内原子保存偏好、轮转游标与已播基线，保留上限见 AnimeMaintenanceStore.limit。清空时共享锁并作废旧版本。后台读取灰度用 rollout_memory.dart 的只读模式。
- anime_workspace.dart 的在看分页随追番写入、导入、恢复或清空失效。番单导入在事务内去重并校验实际保留的无编号番名，见 anime_webdav_binding_test.dart。
- anime_maintenance_store.dart 在锁内准备临时文件并确认投递状态，明确未发送时保留原水位和检查时间，见 anime_maintenance_test.dart。
- anime_offline_store.dart 在读锁内捕获成品代次，删除、重发和清空前先撤销租约并等传输结束。导出锁定分集至原生回执，见 anime_export_test.dart。
- anime_tombstones.dart 在删除事务内记录追番、分集或清空历史时间，按 AnimeSyncTombstone.limit 保留最近单删，不保存原文。见 anime_tombstones_local_test.dart。
- anime_database.dart 升级分批回填自定义分组、分集编号与实际播放时间。anime_workspace.dart 负责追番状态批查、分组与批量修改、在看时间表和续播，见 anime_storage_cases.dart、anime_follow_groups_test.dart。
- anime_episode_bangumi 用条目和真实分集编号定位季。无明确映射沿用 AnimeSeason.legacyId，跨季冲突见 anime_season_identity_test.dart。
- 片源检索别名仅存本机。旧离线任务保留原键，明确认领才按摘要迁移，见 anime_download_identity_test.dart。
- anime_database.dart 管独立的 toolbox/anime/anime.db。鸿蒙物理库在 RDB 同名子目录，跳过日志与同步策略设置。索引按追番分组、最近使用和季集顺序排列。
- anime_workspace.dart 的 openAnimeWorkspace 接受应用支持目录，同一设备各入口共享连接与清理锁。按番、季、集、剪辑、源与线路保留各自最新记录，清除时回收全部动漫数据，iOS 保留带备份排除标记的空目录。
- 离线任务恢复时 loadDownloadMetadata 只按队列中的番与集分批查元数据，同一番剧只读一份简介。
- anime_setting.data 保留本机线路偏好和中继授权，不加入 anime_sync_store.dart 的 _portableSettings。见 anime_storage_cases.dart 和 anime_webdav_binding_test.dart。
- anime_sync_store.dart 按行游标分批建快照。commitSyncState 在同一事务核对本机版本、恢复数据并替换 anime_sync_state 的唯一基线。
- anime_sync_store.dart 保留不适合跨设备传输的旧追番，导出和恢复预览报告跳过数量。快照同步关联分集、播放时间和删除标记。
- anime_sync_pending 按类型和编号保留待确认规则及屏蔽词删除标记。导入上限见 AnimeSyncSnapshot，本机删除标记不含原词，保留上限见 deleteShieldRule。
- 进度按番与集原位更新，追番和历史在分页前检索排序。搜索词保留最近 searchHistoryLimit 条，无痕时不写搜索与观看历史。见 anime_foundation_test.dart。
- 取消追番、单删或清空历史时，同事务回收本次失去最后一个关联的手填番剧。仍有追番、进度、季集、校准、源绑定或弹幕映射的保留。
- 动漫缓存只统计 cache 目录且不跟随符号链接。anime_offline_store.dart 按剧集、来源、条目摘要与线路管理 downloads。附属文件单独验收和补齐。重启只读成品标签并核算占用，播放前由 readable 校验文件摘要。成品、暂存和在途预扣共用 quotaBytes，按集或整番清除。
- anime_plugin_package.dart 预检扩展归档、清单、静态图标与网络权限，声明式规则和脚本互斥。anime_public_suffixes.dart 提供离线公共后缀表，来源与许可见文件头。
- anime_plugin_store.dart 的 registryRevision 标记仓库写入代次，anime_workspace.dart 的 loadPluginRepo 按仓库核对图标交付时的公钥。
- anime_plugin_store.dart 在发布下载的目录和包前复核授权，已提交的登记待办继续重放。保留一份仓库索引和最多 animePluginInstallLimit 个扩展。每个扩展只留当前、上版和待确认包，回滚保留已核对的最高版本。
- anime_tracker_vault.dart 在 superxd_anime_tracker 管 Bangumi 授权、换票待办和待核对写入。锁内匹配并消费系统回调，凭据提交前复核授权。自动回写绑定本次授权，换票保留，重新登录或换号默认关闭。
- anime_sync_vault.dart 把 WebDAV 凭据与密钥分存于 superxd_anime_sync 和 superxd_anime_keys。动漫凭据与密钥的命名空间均排除备份，与漫画隔离。
- WebDAV 只对相同地址、目录和用户名复用密码。导入恢复码时在锁内核对当前密钥指纹。
- manga_native_adapter.dart 的 MangaNativeArchiveAdapter 从注入的句柄解析器读取本机归档，提取后探图，默认计算摘要，阅读器可用 computeDigest 跳过回读。PageLease 只读且随取消或释放清理。MangaNativeImageService 按租约探测和解码瓦片。
- 两者在工作 isolate 调用 superxd_manga_native，排队和执行共用 MangaRequest 时限，取消传到原生标记。常规任务与巨图解码分别由 _slots 和 _giantSlots 限并发。原生内存边界见包内 README.md。
- manga_reader_codec.dart 持有阅读页句柄。目录图片直读，归档页用只读租约，在线页通过注入的解析器取得。导出或设封面可借同一清单与授权下的已开在线页，复验后使用，结束时归还。瓦片预算见 _tileRequest，巨图拒绝整帧解码。关闭时取消任务并回收租约。
- 非巨图底图直接解码，保留高分辨率共享帧。整帧格式每页共享同一采样倍率的细节解码，单帧上限见 _maxFrameBytes，工作区闲置帧上限见 _maxIdleFrames。普通 JPEG 按全图缩放后裁切，其他格式和重排遇到起点不对齐时逐块解码。
- manga_tachibk_codec.dart 实现 Gzip 与裸 Protobuf 逐本读写。BackupLimits 限制输入、解压量、单条、元数据、字段数与深度。readMetadata 只作投影，完整预检用 inspect 或 decode。
- 漫画备份解码回调只可写隔离区，整包校验通过前不得应用。偏好、仓库与签名键均待审，预检不会授权联网、调度或安装。
- manga_workspace.dart 用 openLocalMangaWorkspace 组合本地源、阅读页、数据库与备份服务，通过注入的端口接入远端和离线章节。转交当前线路快照、仓库复测与目录故障，中继授权改变时作废在途封面，测速结果不落盘。工作区位于应用支持目录的 toolbox/manga，鸿蒙物理库位于系统数据库目录的同名子目录。两处都随工具清除，不进系统备份或换机迁移。
- manga_workspace.dart 按会话记录实际清单来源。预读交接前核对下载限制与索引，按章复验见 lib/gateway/CLAUDE.md 和 manga_external_storage_test.dart。
- manga_external_cache.dart 用 MangaByteLruCache 管理外部物化文件，容量和数量见 maxBytes、_maxFiles。按专用目录计量和清理，临时保留在读的超额文件，归还后立即回收。原件不参与淘汰。测试见 manga_external_cache_test.dart。
- manga_external_local.dart 按层枚举外部 local，合并私有书目。书章同名时外部优先。归档页数在首次普通开章时补全，目录章逐页借用物化文件。导入仅发布已校验的暂存副本。
- manga_external_storage_test.dart 覆盖路径、扫描、导入、解码、下载、离线文件失配、计量、解除绑定与清除。工作区切换目录时与发布和删除互斥。清除仅撤授权并回收私有数据。
- manga_plugin_package.dart 校验扩展 ZIP 的条目、压缩方式、大小、CRC 与 UTF-8。清单、脚本和许可外可带一张 PNG 或 WebP，头尾和上限见 mangaPluginIconExtension、mangaPluginIconByteLimit。
- manga_plugin_store.dart 管 plugins 下的扩展、图标和目录原文，临时写入后改名。上限见 mangaPluginInstallLimit、mangaRepositoryLimit。每仓只留最近目录。每包保留当前、上版和待审槽，整个工作区另留单笔隔离暂存，注册待办完成后清理。
- manga_plugin_icon_cache.dart 共用原生探图和有界解码，目录图标按摘要存入 cache/manga_plugin_icons，独立额度见 maxBytes。与封面共用 manga_cover_cache.dart 的 MangaPreviewCache 和清理入口。回归见 manga_plugin_icon_test.dart。
- manga_tracker_vault.dart 在 superxd_manga_tracker 按服务保存一份已核验账号和一份限时 OAuth 待办。待办只存状态摘要、PKCE 校验串、客户端编号和过期时间，换票前取走。账号损坏时保留原件。清除漫画工具时连同其它凭据清理。
- manga_auto_backup.dart 独立读写 maintenance_schedule.json。autobackup 私有备份复读校验后改名，原子提交 index.json 后才清理旧清单中超出 backupKeepCount 的项。手动与自动镜像共用份数。
- mirrors.json 按绑定摘要区分待补、待核对与已发布项，上限见 _Mirrors.maxTargets、maxCopies。只淘汰无待办的旧绑定。满额时 index.json 随私有条目保留原绑定摘要，恢复容量后只向原目录补写。
- 写入前仅暂存一份 mirrors.json.intent。明确冲突或未发布时撤销意图，不按摘要认领。未发布的自动备份补写前仍须判空。残留意图和另名回收未确认项只在原绑定保留提醒，最近请求名上限见 maxCopies。用户核对后按版本解除，不操作外部文件。
- 写后待核对项与轮换前的原件复查大小和摘要。保留区须全部有效才可淘汰，缺失、截空或损坏只撤旧认领，大小未知或读取失败保留登记。正式清单保存失败与旧副本轮换失败分开回报。见 manga_external_backup_test.dart。
- mirrors.revoked 在复核前独立登记绑定摘要和文件名，上限见 _Mirrors.maxCopies。有效保留项和删除前暂不可读项解除保护。损坏、缺失、复核中断或已发出删除的项撤销认领，正式清单提交后才清理。删除回执丢失也不重试。
- manga_backup_support.dart 模拟桌面改名和暂存回收失败、轮换时副本异常、清单保存阻塞、删除失败与删除后丢回执，供通道、清单与交付提示测试共用。
- manga_workspace.dart 在首次访问、换绑及 stageBackupDelivery 交付收尾时，在串行锁内重读 backupKeepCount。读取失败暂停轮换，在途镜像交付结束后再核对。见 manga_backup_delivery_test.dart。
- manga_workspace.dart 在写锁内合并最新维护偏好，区分备份或侧车提交与后续记录和排程。见 manga_background_sync_test.dart、manga_backup_restore_test.dart 和 manga_sidecar_test.dart。
- manga_m6_database.dart 维护单行 manga_sync_state，升级保留旧强 ETag，新增兼容授权、校验类型、修改时间、密文摘要和长度。提取并按稳定标识合并侧车（含独立章节筛选覆盖与显式复位表），逐日取阅读统计最大值，桌面卡共用 MangaResume 决策。手动标记、离线开关及当前书发布或删除离线章节时刷新续读。恢复只接纳白名单偏好。
- manga_sidecar_codec.dart 用 SXDS1 绑定标准包摘要，口令或同步密钥独立派生，认证后限量解压。manga_sidecar_test.dart 守护往返、篡改、限额与合并。
- manga_sync_vault.dart 将 WebDAV 配置存入 superxd_manga_sync，主密钥存入 superxd_manga_keys 的 record，损坏时报错，恢复码校验见 domain 的 MangaSyncKey。移除 WebDAV 配置保留密钥。
- 漫画密码的加盐摘要仅存于 superxd_manga_keys 的 manga_pin。重置同步密钥只删 record，关闭密码锁只删 manga_pin。安全库或续读卡返回时授权已失效则恢复原记录并撤下续读卡。清除工具数据时一起清除。
- manga_m5_database.dart 读取追踪记录时规范化旧 MangaBaka 地址，保留备份原值。维护 manga_maintenance_pref 单行偏好与更新游标，manga_track_intent 按书和服务合并待同步进度，回读失败时移至队尾，解绑或更换作品时清除。以上数据和授权均不随标准包交换。
- manga_reading_daily 按校园日界保留最近 366 个阅读日，随清空历史清除。旧历史按章将时长与页码计入末次阅读日。日增量和完成时的追踪意向与进度同事务，隐身不写入。
- manga_source_vault.dart 用 superxd_manga_source 按实例保存一份敏感偏好，读取失败保留原件。撤销安装清理对应实例，工具清除时连同扩展目录与远端凭据一起清理。
- manga_extension_database.dart 管漫画库升级与检索回填。manga_search_overflow 只为升级时索引超长的旧字段保存按内容去重的固定副本，随工具清除。常规更新只写单行。
- manga_plugin_repo 记录名称、目录版本与第三方固定公钥。旧仓库只认官方签名。移除仓库时清除目录，保留已安装扩展。manga_plugin_source 记录安装摘要及启用和撤回状态。pluginSources 按安装归属关联验签水位，manga_plugin_package.dart 仅由宿主传入已核验的插件中心身份。
- manga_extension_database.dart 按规范仓库身份保存水位，目录与撤回、安装与清理分别同事务登记待办。最多保留 512 个仓库，插件上限见 mangaPluginWatermarkLimit，满额拒绝新增，清漫画数据时清除。升级和恢复见 manga_database_test.dart 与 manga_backup_restore_test.dart。
- manga_plugin_pref 存每源一份非敏感偏好与选线修订，另保留一行工作区全局选线序号，卸载扩展时保留。manga_update_pref 存一份更新偏好、最近检查与导出时刻。仓库授权、安装和更新偏好均不参与标准备份。
- 受信实例与书章绑定独立核对。syncPluginManga 和 syncRemoteManga 共用增量写入。manga_remote_database.dart 用 chapter_uploaded 按校园日采样有效上传，天数上限见 _uploadDayLimit。
- manga_extension_database.dart 用上传日间隔中位数预测周期，锚定最近有效上传。预计日历走 manga_upcoming 索引逐日计数，单日按预计时刻与书号翻页，旧整段接口保留原上限。
- 迁源按章节主键分批定位可见章节。manga_migration_log 与 manga_migration_chapter 保留最近十次迁源改动的撤销快照，清理封面时核对所有引用。批量标记和笔记重写按字段失效。快照保存迁入追踪行摘要，编辑或解绑时同事务失效，撤销只删除可核实且没有待同步记录的原绑定。
- manga_remote_vault.dart 通过 superxd_manga_remote 保存服务地址、凭据与 OPDS 完整链接，读取失败保留原数据，不回退到明文。删除实例清对应配置，清除工具数据时调用 deleteAll。manga_pending_link 每实例至多一行，仅含实例、书号、授权代次和回执，发布、撤销、换授权或删除时清理。
- manga_offline_store.dart 按章将脱敏的 SuperXD-layout.json 写入离线目录或 CBZ，限额见 MangaPageLayouts.maxBytes，随章节回收。manga_reader_codec.dart 由页句柄把相同声明交给原生瓦片解码。
- 动态解析的布局随暂存页一并校验，单页限额见 maxStagedLayoutBytes。发布时分离原图和布局，读回后继续使用在线页清单的锚点。
- manga_offline_store.dart 管 staging 暂存、offline 已发布章节和 cache/pages 读图缓存。缓存命中先筛长度，暂存和续传复用明文页摘要。缺少最终跳转地址的私服旧页同样拦截已知二维码，已发布章节不追溯。开库回收孤立文件。读图容量由 setPageCacheLimit 即时调整。初始化和退出阅读时依 _cacheMaxAge 回收过期页和临时文件，避让租约。条数见 _maxCacheEntries。隐身只用随租约释放的暂存。
- 在线预检与阅读器使用同一常规图和巨图预算。手动重试只重取单页，校验后改名替换。旧图有在读租约时交付暂存副本，最后一位归还后回收旧图。
- CBZ 用 writeCbz，超过 _nativeCbzBytes 时流式写入，避免整章常驻内存。ComicInfo.xml 只含页数，原生复检归档后同盘改名。关闭 CBZ 后按图片目录发布。外部绑定有效时将成品发布到 downloads，不保留私有成品。
- openChapter 仅排队查询位置与建立会话。每次开章重新枚举，重扫、恢复或关库会取消枚举。最近三章以弱引用复用会话页清单，最后一个阅读租约释放后才能清理章节。
- 单页导出按探测格式暂存 JPEG、PNG 或 WebP。iOS 保存 WebP 要转 JPEG，巨图在暂存前拒绝。
- 工作区启动与关闭时收回导入暂存及专属缓存。开库时 SQLite 报损坏则读写报错，仍允许用户在百宝箱确认清除。远端队列对账失败保留本地书架和清除能力，见 manga_database_test.dart 与 manga_download_queue_test.dart。
- manga_database.dart 的 findLibraryManga 以 Bangumi 追踪编号优先，再匹配无冲突的同名书架条目。manga_track_media 兼容新旧远端编号。
- manga_database.dart 管 manga.db（v15 新增可空 chapter_filter_override 列、稀疏复位表 manga_chapter_filter_reset 与部分索引 manga_filtered_books）。source 存图源，manga 按源与地址识别，chapter 按书与地址识别。category 的默认分类由触发器保护，reorderCategories 在事务内核对拖动前 (id,name) 有序快照后再原地重排，manga_category 保存用户分类。指定分类和入架在同一事务完成。findExactFavoriteByTitle 按原始书名二进制精确查重并排除自身。setChapters 分片提交已读和书签，每批只重算受影响的书。
- manga_app_pref.settings 用 JSON 保存一份设备级漫画设置，含默认关闭的自动切线和封面中继授权，旧记录缺读图上限时用默认档。升级按列补齐 manga_update_pref 的 skip_unstarted 和 refresh_metadata。删除分类同步清理入架、更新和自动下载规则中的引用。
- manga_database.dart 分批重建检索字段与书架摘要。unreadDownloads 按选书顺序与队列容量取可下载的未读章。manga_workspace.dart 统计目录占用和清理孤立封面时不跟随符号链接，读图缓存清理交给 manga_offline_store.dart 跳过在读租约。
- 设置漫画密码锁前先撤下桌面续读信息。开启后，阅读、恢复和 WebDAV 合并都只发布空卡片，关闭密码锁后恢复展示。
- manga_workspace.dart 实现 MangaActivityWorkspacePort。清空历史提交后再清卡，发布失败抛 MangaHistoryWidgetSyncException。syncReadingWidget 串行重读当前密码锁状态和快照并回报发布结果，保留备份预检。
- manga_shelf_insights.dart 管书架概览、图源分组、更新流与迁移历史。升级决策见 _shelfColumns。更新流和未读角标共用校园日界，仅收录入架后抓取的可见章。
- recentUpdatesPage 和 updatesForBookDay 共用首请求的 beforeMs、窗口天数与筛选。续页按抓取时间、书号、章号和章节主键定位，下载资格按 remoteChapters 校验并排除本地及离线章。
- manga_source_state 每个图源实例仅保留一条置顶与最近使用记录，移除源时清理。无痕模式跳过最近使用写入。迁移时间随撤销快照一同清理。
- manga_remote_database.dart 管远端书目与章节幂等同步，图源未提供有效简介时保留原值。remote_source 只存实例和图源标识、类型、显示名与同意版本。remote_binding 只登记本机同步的书和章，恢复的同编号书目不能据此自动联网。迁移只标记新建绑定，后续同步、阅读或下载解除对应标记。
- download_task 和 offline_chapter 各按章保留一条，分别通过清空终态和删除离线回收。manga_download_pref 只存一行。离线章保存页序摘要，与在线阅读共用原图锚点。external_path 为空时使用私有副本，否则记录 downloads 下相对路径，revision 附加根目录与文件清单摘要，测试见 manga_external_migration_test.dart。下载进度不使书架预检失效。
- manga_pending_delete 每个离线章最多一条读后删除计划。开库和到期时复核已读、书签、固定和在读状态。有外部下载时延至首次进入漫画再清理，删除离线章时一并回收，关闭读后删除清空计划。
- history 按章保存，可重置阅读时间或清空历史。manga_track 按书与追踪器保存，显示均分时将 AniList、MangaBaka、Kitsu 评分换算为十分制，备份保留原值。manga_pref 只存一行本机偏好。
- manga_database.dart 按原字形与折叠词检索历史章名，按整书可见章和 offline_book 判断离线续读。resetHistoryBooks 同事务分片归零阅读时刻并重算摘要，保留时长和阅读日统计。
- manga_reader_pref 保留一份全局阅读偏好，manga_book_reader_pref 按书保存双页纠偏与自动滚动间隔，chapter_anchor 每章只保留最后一次有效的原图锚点。
- 普通阅读按序号在同一事务更新进度、锚点、历史时刻和增量时长，按章节可见性和时间顺序增量更新单本摘要。标未读时清除对应锚点。隐身阅读跳过进度写入。
- chapter_scanlator 用空串表示无汉化组，配合 excluded_scanlator 过滤。manga_remote_database.dart 在章节新增或换组时同事务分批更新分组，支持清空。写入只重算受影响书目的 manga_library_summary，书架常规网格查询无需遍历章节。
- manga_rows.dart 在交换模型与单行字段之间转换，归一化收藏时间、汉化组与检索字段。设备文件路径不参与交换。
- checkMangaRow 拒绝含空字符的文本，单行 UTF-8 与二进制合计上限见漫画的 mangaBookByteLimit、章节与追踪的 mangaRowByteLimit。分类与图源名称由 checkMangaName 按 mangaNameByteLimit 限制。
- manga_library_query.dart 在分页前按图源、离线状态等筛选排序，限制可展示的设备封面路径。普通关键词也匹配可见章名、章号与本地文件名。列表按主键补取最近未读完章节的页码。仅限已下载覆盖三态筛选，保留本地书。侧车不携带或改动设备开关。
- manga_local_source.dart 按书扫描 local 下的目录和归档章节，阅读时按原页序解析文件或归档条目。导入时先在 local_import 校验，再同盘改名，不覆盖已有章节。暂存目录随工作区开关清理，导入的副本保留到清除工具数据。
- 批量归档按章合入同一本书，目录支持平铺图片、单书多章与多书分组。重复章与坏包计入跳过数。续导经 existingLocalBookKeys 按数据库与私有/外部落盘目录真实身份预检本地书，不再受 500 条收藏列表截断影响。
- manga_local_epub.dart 以 container.xml 定位 OPF，按 spine 解析图片与 XHTML、SVG 引用，无可用页时按图片名自然排序。拒绝越界路径，累计 XML 和页数上限见 _maxXmlBytes 与 mangaLocalEntries。
- manga_local_files.dart 拒绝符号链接和路径穿越。MangaImportBudget 让同次选择的所有书共用 mangaLocalImportLimit，批量归档与文件夹受 mangaPickFileLimit 限制。单书扫描按 mangaLocalEntries、mangaScanTextLimit 限制条目和文本，超限保留原库记录。
- manga_local_cover.dart 按文件头识别封面，原件保留上限见 mangaCoverLimit。巨图或过大文件取起始区域生成有界缩略图。encodeMangaCoverPreview 供本地和远端共用，全不透明用 JPEG，含透明像素用 PNG。更换后清理旧图，每书各用一张探测和自定义封面，迁源快照引用的旧图延迟清理。
- manga_cover_cache.dart 将远端封面在原生工作线程探测并缩小，提交前复核授权，兼容旧 PNG，缓存于 cache/manga_cover_cache，按修改时间恢复 LRU。容量、条数与输入上限见 maxBytes、_maxEntries 和 maxCoverBytes。清缓存不动书库副本。
- manga_library_query.dart 的 mangaCoverPath 依次核验用户封面和探测封面，拒绝链接。MangaCoverCache.saveToLibrary 仅在两者均无效时补图，提交核对两列旧值，冲突或失败回收无引用文件。
- manga_workspace.dart 分开清理读图页与外部物化副本、远端缩略图与无引用封面。manga_database.dart 按物理路径统计主库、WAL 和 SHM，compactDatabase 在工作区写锁内执行检查点与 VACUUM。
- manga_local_metadata.dart 解析 ComicInfo.xml 与 details.json，大小上限见 MangaLocalMetadata.maxBytes，拒绝文档类型声明与外部实体。归档内文件由 MangaNativeArchiveAdapter.readEntry 在租约内读取。
- manga_local_store.dart 按书名目录和章节相对路径更新本地源、汉化组与摘要。续导在同书事务内分页归并章序，临时表 local_chapter_order 用完即回收。重扫保留缺失章节、进度、书签、笔记和分类。
- manga_backup_service.dart 暂存并预检备份，核对文件摘要与书库代次。影子库用唯一文件名，避免鸿蒙复用主库连接。影子事务完成合并和完整性检查后关库替换，保留 .bak 供失败或中断后回滚。
- manga_backup_merge.dart 按分类名称映射，合并进度、历史与追踪记录。仅经 WebDAV 冲突二次确认时按远端覆盖同书章的笔记、收藏、进度与书签。影子恢复保留本机阅读偏好，已扫描的本地图书可补入缺失的阅读设置。备份页码领先时丢弃过期锚点。
- 同包内同章的历史时长先合计，再与本机取较大值，缺章跳过。
- 预检按书核对同一追踪器的远端作品编号冲突，暂存身份数上限见 _trackerLimit，语言标签长度限制见 _language。
- 仓库和偏好隔离到 backup_review_item，按摘要去重，可单独清除。只存标识摘要、类型、展示标签与敏感标记，不存偏好值或签名键。
- manga_backup_export.dart 按主键分批读取，每批查询前检查取消，逐本汇集章节、历史、分类与追踪，不导出待审项、远端连接配置、下载任务与离线文件。由备份服务经 encodeStream 写入缓存并用 inspect 复检。

- edu_plugin_store.dart：设备级本机插件文件（位于应用支持目录 edu_plugins 下，整目录排除出系统备份与换机迁移），最多 eduPluginInstallLimit 个，每插件只留当前一份，安装原子替换、删除即删；坏文件逐项丢弃，包大小与读取上限受限。

- edu_school_memory.dart：FileEduSchoolMemory 保存 edu_schools.json（配置保留在备份中），最多 customSchoolLimit 所学校和一个最近选校 id；文件上限 eduSchoolFileLimit，逐项重验并去重、坏项丢弃记日志、未知版本或坏文件按空处理。写入排队、临时文件改名，成功后才发布新快照；删除即清理。

- account_store.dart：账号索引与账号库定位。
  - account_index.db 有三张表：
    - account：账号键、来源、学号、显示名、旧库暂缓标记。显示名是教务姓名，同步课表时记下（saveDisplayName），登录时传空不覆盖已知的；会话被清后靠它补回（displayNameOf）。
    - active_account：活动账号指针，只有一行。
    - legacy_claim：旧库认领记录，只有一行，状态从 claimed 变为 done。
  - 账号键：对规范化后的来源 URL 与学号取 sha256。
    - 来源 URL 保留校园部署的 base path；端口、大小写和末尾斜线的等价写法共用同一个库。
    - 拒绝带凭据、查询或片段的来源。
  - 账号库路径为 accounts/账号键.db，打开时校验 owner。
  - 打开方式（人工决策在 open）：前台以 reclaim 打开，账号索引与账号库用单实例并回滚遗留的事务，接管同一进程里旧 Flutter 引擎留下的连接（sqflite 的原生连接在引擎销毁时不关，停在事务中间会一直锁库）；后台自动同步那份引擎用独立连接、用完关掉，而且前台与后台同一时刻只有一份用账号库（sqflite 全进程一条原生线程，两份各开连接会互等锁卡死，人工决策在 app_background_sync.dart 文件头 11-19 那条）；被系统叫停时 release 立即关掉它开过的全部连接（进行中的事务回滚，人工决策在 release）。
  - 旧版单库 superxd.db：用户确认归属后只认领一次，导入目标必须是该账号自己的库。
  - 账号索引的 school_id、adapter_id、adapter_version 记录适配绑定（旧行全空即默认内置学校）；bindingOf 与 saveBinding 只按账号键读写，bindingCountForAdapter 按 account_adapter_binding 索引统计插件占用；bindingCountForSchool 按 account_school_binding 索引统计包含非活动账号的学校占用，activate 可在激活事务内保存，换绑定不换身份键或业务库文件名。升级按缺列补齐，可重复执行，记录数量随已有账号行封顶。
- app_database.dart：单个账号的业务库 AppDatabase（版本号见 openDatabase 的 version）。
  - 表：
    - session：会话与 cookie，只有一行。同步更新快照或按旧请求清理时，用发起时的学号、快照及保存时刻核对当前行。
    - term：学期、当前学期标记、开学日。
    - schedule_revision：课表版本。
    - schedule_head：每学期的当前版本。
    - grades_cache：成绩载荷与学年摘要。
    - bells_cache：作息原始缓存。
    - term_bells_source：作息的采用来源绑定。
    - account_owner：库的归属，只有一行。
    - legacy_import_marker：旧库导入完成标记。
    - reminder_setting：课前提醒设置，每学期一行（v6 新增；v7 加状态栏胶囊开关 live，默认关闭）。
    - schedule_sync_hold：和本地改过的课表冲突、等用户来选的教务课表（v8 新增），每学期最多一行，dismissed 为选过保留本地（同一份不再等）；教务课表落成新版本时在同一事务里删掉。
    - auto_sync：自动同步的设置与上次结果（v8 新增），只有一行。
    - sync_record：同步记录（v9 新增，人工决策见 domain/sync_record.dart），每轮一行（时刻、自动还是手动、变化与失败的 JSON），写入时在同一事务里删到只剩最新 syncRecordLimit（50）行。
    - v10 将课表历史、待确认课表、成绩载荷与摘要、作息缓存和同步记录的大段 JSON 透明压缩为 zlib 二进制（见 domain/compact_storage.dart），读取兼容旧版明文并在事务外回收空闲页。
  - 课表写入（saveSchedule、syncSchedule、mergeSchedule、restoreRevision）在同一事务内完成：
    - mergeSchedule 一次写两版：先教务同步（下次三方合并的基准，latestEduCourses 走 (xn, xq, source, sequence) 索引取最近一版），合并结果不同时再写一版我的修改；教务这份和最近一版教务同步一样时只写我的修改。readAutoSync 认不出库里的名字时跳过那一项、不抛错。
    1. 读取 head，核对 expectedRevisionId。
    2. 写入新版本并更新 head。
    3. 裁剪到每学期 100 版，当前 head 与最近一次教务基线受保护。
  - 分页与批量：
    - 版本列表按 sequence 游标分页（revisionPage），单页最多 100 条。
    - 升级和导入之后的全量裁剪按学期分批进行。
    - 成绩学年摘要 summary_json 缺失时按需回填。
  - 开启了 SQLite 外键：schedule_head 引用 schedule_revision。
  - 表结构只通过 onCreate、onUpgrade 按版本号创建和迁移。
- credential_store.dart：
  - CredentialStore：记住账号的凭据存取接口。
  - 鸿蒙 SuperXdSecureStoragePlugin.ets 在前后台共享密钥初始化任务，hasKeyItem 区分密钥缺失和查询异常，迁移写失败保留旧密文、受影响的读取报错，下次访问再迁移，独立测试包跨安装迁移的两个阶段见 docs/ohos.md。
  - SecureCredentialStore：基于系统安全存储的实现，按账号键保存带版本号的 JSON。
- display_settings.dart：设备级显示设置。
  - DisplaySettings 存在 display_settings.db，包括字号（text_scale：0 是跟随系统，否则是字号条上选的实际显示大小 80%–200%、5% 一档，跟随系统时也不小于 80%、最多到组合根量的推荐上限，[人工决策] 在 textSizeMin 处）、配色（四套，默认 defaultPaletteId 雾蓝；改任何一项都先同步更新内存并通知界面刷新，完整快照在 _saveLock 内串行合并落库、失败回滚，存过的保持原值，[人工决策] 在常量处）、字体（默认 Maple；安卓与 iOS 都多一项系统字体 systemFont，fontFamily 为空即系统字体，[人工决策] 在 systemFont 处；衬线是下载的字体包）、深浅色、玻璃效果（auto、full、reduced、off，默认 auto；off 是 11-16 加的「关闭」实色档），以及自定义壁纸（文件名、色调网格、模糊与淡化 0–100）与今天页此刻卡收起与否（classNowCollapsed，v9 加的列）及今天页展示模式（todayScheduleMode，'daily' / 'week'，v10 加的列；改这两项都不通知整个应用重建，页面单独听，同 wallpaperLook；DisplayScope.read 只取不依赖）。v6 把旧的三档下标按原效果换算成连续量；v7 把删掉的苔灰换成雾蓝、iOS 存着的系统字体一次性换成 Maple；v8 把字号从系统字号上的倍数换成实际大小（原来的标准跟随系统，较大及以上换成当时的系统字号 × 倍数）。
  - wallpaperLook 是壁纸模糊与淡化的当前外观：previewWallpaper 只改它、不落库，背景单独监听；setWallpaperLook 立即更新外观并在保存锁内落库，落库后不回写外观（保存期间继续拖动不会被拽回）。
  - 壁纸文件交给 WallpaperStore；复制、落库、删旧文件在保存锁内一次完成。启动时文件丢失则按未设置处理，并清理残留文件。
  - DisplayScope 负责向下传递；CampusTextScale 把字号（跟随系统或选的大小；跟随时最多到 followLimit，由组合根的 page/text_size_range.dart 的 TextSizeComfort 量好传入）按线性缩放交给全应用，变化时在 duration 内连续过渡（组合根套在 MaterialApp.builder 里，减少动画时直接换，[人工决策] 在类上），systemOf 给界面页取系统本来的字号。
  - 字体包（人工决策见 domain/font_pack.dart）：fontPacks 是组合根注入的 FontPackLibrary（测试与内存实例为空，此时字体包里的字体当作已装好）。fontId 是选的字体，fontInUse 是界面实际用的：选的字体包还没装好（升级上来、下载中、文件坏了）时先用默认字体、选择保留，装好再换过去，只在实际用的字体变了才通知（下载进度不让整个应用重建）。open 时选着字体包就核对本机文件并注册（首帧之前，不联网）；chooseFont（界面页点选）先下载、核对、注册好再换上，期间又点了别的就作罢；ensureFontPack 由组合根在同意协议与政策之后调，把选着却没装的下回来；deleteFontPack 正在用就先换回默认字体再删文件。
- font_packs.dart：FontPackLibrary 管下载的字体包（人工决策见 domain/font_pack.dart）：文件放应用支持目录 font_packs（排除出系统备份与换机迁移，iOS 由组合根标记），每个文件核对大小与 SHA-256 才用（下载完一次、注册前读文件时再一次，都在后台 isolate 里读与算），用 FontLoader 注册（registerFontPack，测试可注入）；下载经组合根注入的 FontPackSource（device 层，没配中转时为空、只能用已经下好的）；同一个包同时只装一份；进度按整百分比通知；失败留着已下好的字重、重试只下缺的，取消与删除把这个包的文件全删。保留与清理：只留登记表里现有的文件（每个包几 MB 的固定一组），打开时删掉别的（旧版本、下载残留）；换字体不删，用户可在界面页⋯里删除，系统清除数据或卸载即删。
- wallpaper_store.dart：WallpaperStore 管理壁纸文件，放在应用支持目录 display/wallpaper 下，只保留当前一份，单图上限 20MB；每次导入用新文件名。
- app_update_memory.dart：FileAppUpdateMemory 实现应用更新的检查记录端口 AppUpdateMemory：应用支持目录下固定大小的 app_update.json（上次检查成功的时刻 UTC、跳过的版本、是否待必须更新），先写临时文件再改名；读到坏文件当没有记录。不放数据库：只有三个字段，不随数据增长。
- legal_notice_memory.dart：LegalNoticeMemory 记用户协议与隐私政策同意过、看过哪一版：应用支持目录下固定大小的 legal_notice.json（同意与已读两个修订号），写法同上；check 决定弹什么（没在首次启动弹窗里同意过的先征得同意，新装与老用户都算；同意过的有实质变化时提示一次，[人工决策] 在方法上），takePending 一次运行只取一次（pending 表示还有没取走的，打扰时机等它先弹），点「同意」后 markAgreed、点「知道了」后 markSeen；agreed 在同意后完成，组合根等它再联网。
- diagnostic_log.dart：本机诊断日志 DiagnosticLog，campusLog 的第二份输出（组合根用 tee 接上），写进应用专属外部目录的 logs（Android/data/包名/files/logs，连电脑可 adb pull，其他应用读不到，卸载即删；取不到时退回应用支持目录的 logs；两处都已排除备份与换机迁移；iOS 没有外部目录，放在应用支持目录 device_only/logs，组合根标记排除）。
  - 平时只记错误（消息带 errorType= 或堆栈，堆栈的调试包写法与 --split-debug-info 正式包的写法都认），开发者模式记全部；先进内存缓冲，每 2 秒或切到后台时批量追加，写盘出错只报到控制台。
  - 日志目录上的读写（追加、轮换改名、清理压缩、读取、打包、删除）都排在同一把锁上（synchronized 的 Lock），读到一半不会撞上改名；两处同时导出共用一次。
  - 打开时不等清理：清理与跨天压缩排进写入队列，不拖慢启动；存储出错（外部存储暂时不可用等）也只报到控制台，不挡应用启动。
  - 上限（常量在文件头）：错误记录 errors.log 写满 diagnosticErrorLimit 改名成 errors.1.log，两份合计约 1MB；开发者模式日志按校园日分文件、单个超过 diagnosticFileLimit 另起分卷（只往当天最新一卷追加，卷号就是先后），保留 diagnosticKeepDays 天、总量不超过 diagnosticTotalLimit，打开与每次写入后从最旧的删起。
  - 落盘前把链接（含 www. 开头与不带协议的域名加路径）与手机号（含 +86 前缀与空格、短横分隔）掩掉（日志可能被导出、贴进公开 Issue）；recent 只读最新的一段（diagnosticViewBytes、最多 diagnosticViewLimit 条）给查看页，errorKinds 读整份错误记录，两者的读文件、解压与解析都在后台 isolate 里做；clearDiagnostics 只删开发者模式日志，clear 全删。
  - 同类错误聚合（[人工决策] 在类上）：签名 diagnosticErrorSignature 是掩码后首行再掩掉编号与数字，带堆栈的再接上前三帧出错位置的短摘要（正式包用 virt 偏移），上次退出原因（diagnosticExitHead）不参与合并；同一签名 diagnosticRepeatWindow 内只记第一条全文、其余计数，窗口到了补一条 action=repeat（count、seconds、last），同时记着的签名不超过 diagnosticRepeatKinds；flush(settle) 在导出、切到后台与按种类汇总前全部结算，clear 时一并忘掉。errorKinds 按种类汇总错误、summary 拼诊断摘要。
  - 早于今天的开发者模式日志在后台 isolate 里压成 .log.gz（超过保留天数的先删、不压），查看时解开读、导出原样放进 zip。
  - textSize 是组合根在开发者模式下随变化更新的字号状态，摘要与 about.txt 写在运行环境后面。
  - export 把全部日志加 about.txt（运行环境、字号状态、导出时刻）在后台 isolate 里打成 zip，经组合根注入的 publish 存进 Download/SuperXD，临时包放缓存的 diagnostics_export、用完即删。
  - upload 打同一个包交给组合根注入的 DiagnosticUploader（device 层：本机加密后传到中转，人工决策见 domain/diagnostic_upload.dart），回上传回执（诊断编号与认领口令；组合根注入的是 application 的 AccountDiagnostics，登录着应用账号时传完认领），临时包用完即删；没配中转时不注入，canUpload 为假、开发者选项里不出现上传。
- developer_note_memory.dart：FileDeveloperNoteMemory 实现开发者的话的本机记录 DeveloperNoteMemory：应用支持目录下的 developer_notes.json（上次拉到的信、读过与弹过的编号（弹过存在 closed，旧版本的 shown 不认，人工决策在文件头）、上次拉取成功的时刻 UTC 与那时的构建号 build），信最多 developerNoteLimit 封、编号只留还在清单里的，大小有上限；写法同 legal_notice.json，写入经锁一个接一个，读到坏文件当没有记录。
- festival_memory.dart：FileFestivalMemory 实现节日的本机记录 FestivalMemory：应用支持目录下的 festival.json（近 30 天打开过的校园日、最近 festivalHistoryLimit 次播过与抽过的节日、抽中的奖品），写法同 legal_notice.json，读到坏文件或坏项丢掉；各项有上限，奖品由 application/festivals.dart 按节日结束后 3 天清。奖品另记 keepThrough（信里领的红包留到哪天，11-16 起；格式不对当节日的奖品）。
- app_health_memory.dart：FileAppHealthMemory 实现分批更新健康回报的本机记录 AppHealthMemory（人工决策见 domain/app_health.dart）：应用支持目录下的 health.json（最近几天每天每个用过的版本一项（含启动档次数、帧数与慢帧数、这个版本这天第一次记下的时刻，坏的当没有），最多 healthEntryLimit 项；另有当前版本第一次打开的日子、反馈交过没有），写法同 legal_notice.json，坏项丢掉、坏文件当没有；大小固定有界。
- rollout_memory.dart：FileRolloutMemory 实现灰度的本机记录 RolloutMemory（人工决策见 domain/rollout.dart）：应用支持目录下的 rollout.json（这台设备的随机编号，没登录应用账号时分桶用、只在本机不上传；上次拉到的配置与时刻；当前主体的积分等级、只因等级进的批次与 11-16 起问到的点名和账号建立的时刻，换了主体从头记；11-20 起另记配置与点名的版本号，条件请求用，格式不对当没记过），写法同 legal_notice.json，坏文件当没有、编号重新生成，等级与批次格式不对的当没记过、点名格式不对的当没问过；只有一份配置、批次与点名各最多 rolloutRuleLimit 个，不随使用增长。
- pass_memory.dart：FilePassMemory 实现积分时长券的本机记录 PassMemory（人工决策见 domain/pass.dart）：应用支持目录下的 pass.json（上次拉到的券清单与当前应用账号买到哪天，换账号从头记），写法同 legal_notice.json，坏文件当没有；清单最多 passOfferLimit 项、只记一个账号，大小有界。
- painting_library.dart：PaintingLibrary 实现 domain 的 PaintingGallery：启动时读随安装包的画作清单，按用户排的顺序（arranged：排过的在前、清单新加的接在后面）从上次那幅往后取第一幅要播的作这次开屏（next，一次运行只取一次；上次那幅刚关掉也从它的位置往后找），arrange 存顺序与不播的几幅（至少留一幅播，人工决策见 domain/painting.dart），limitedSplashEnabled/setLimitedSplashEnabled 存限时动态开屏冷启动开关（默认开）；记录是应用支持目录下的 splash_painting.json（上次那幅、顺序、不播的与 limitedEnabled，只记清单里有的 id，大小随清单封顶；写法同 legal_notice.json、写入排队，读到坏文件按清单顺序全都播、从第一幅起）；save 把原图拷到缓存、经组合根注入的 publish（device/picture_export.dart）存进 Download/SuperXD，用完即删。
- network_mode_memory.dart：FileNetworkModeMemory 实现联网偏好的本机记录 NetworkModeMemory（人工决策见 domain/network_policy.dart 的 11-16 22:24:59 那条）：应用支持目录下固定大小的 network_mode.json，写法同 developer.json（先写临时文件再改名、写入排队）；没有文件或坏文件当联网；只是一项偏好，不排除备份。还没有它时看一次旧的 leisure.json：关过的老用户改为仅本机并写下来，再删掉旧文件（[人工决策] 在类上，11-17 14:17:05）。
- quick_nav_memory.dart：FileQuickNavMemory 实现侧栏常用与最近的本机记录 QuickNavMemory（规则见 domain/quick_nav.dart）：应用支持目录下的 quick_nav.json，属于设备、切换账号保留；写法同 network_mode.json（先写临时文件再改名、写入排队），坏文件当没有；大小有界（常用随入口目录封顶、最近 5 个），只是偏好，不排除备份。
- developer_settings.dart：DeveloperSettings 记开发者模式与性能浮层两个开关：应用支持目录下固定大小的 developer.json（iOS 放 device_only 下），写法同 legal_notice.json，写入经锁一个接一个（连点开关不交错）；已排除备份与换机迁移（[人工决策] 在类上）；关掉开发者模式时性能浮层一起关，读到坏文件当都关着。
- legacy_import.dart：旧单库导入 importLegacyDatabase。
  - 旧库只读打开，只支持 user_version 1–2。
  - 按主键游标每批读取 200 行。发生冲突时一律保留目标数据，计为跳过。
  - 旧版本 id 加前缀，避免与现有 id 冲突。
  - 只绑定本次真正导入的作息与版本；不导入旧会话。
  - 写入完成标记，保证重复导入幂等。

# 关键规则

- edu_distribution_storage.dart：目录和下载校验信息位于设备的 edu_plugins/distribution（随 edu_plugins 排除出云备份与换机迁移，人工决策在 main.dart 与备份规则文件）。最多 eduSignedInstallLimit 个签名插件，各留两个包，每次加载核对哈希。同意和待办随插件删除，用过的目录配置随账号保留，启动时清理无绑定项。

- 前台的本机库（账号库、显示设置，以及私信与百宝箱各自的库）一律经 databaseFactory.openDatabase 单实例打开、显式写 rollbackActiveTransactionOnOpen（sqflite 默认只在调试包回滚）并开启 WAL 与 NORMAL 同步（内存库除外），退出再进入时接回旧引擎的连接并回滚停在中间的事务，只读查询（如 loadTermStore）不抢写事务锁；新增本机库照做，account_store_test.dart 守护。
- 每个账号独立一个库。库内 owner 与当前身份不一致时直接拒绝打开；不认领没有 owner 的旧库。
- 切换账号时保留各账号的数据；退出登录只清会话，不删除缓存。
- 凭据只在用户明确同意记住账号且认证成功后写入系统安全存储；业务库、账号索引和日志都不存密码。
- 显示设置、开发者设置与本机日志属于设备，切换账号时保留。显示设置保存时在锁内合并完整快照，快速连续修改不会互相覆盖。
- 新增表或列时：
  - 只在 onUpgrade 里按版本号迁移，并同步更新 test/schedule_migration_test.dart 或对应的迁移测试。
  - 只增不删的表，必须同时给出上限或清理策略。
- AppDatabase 的 revisionSummaries、termStartDate、gradesPayload、insertRevision、openMemory 只有测试或工具在用，删除前先改测试。

# 测试

- anime_extension_router_test.dart 覆盖归档校验、扩展安装与回滚。anime_download_syncplay_test.dart 覆盖离线配额与恢复。anime_sync_tracker_test.dart 覆盖动漫凭据分域和损坏保护。

- manga_native_test.dart 用真实小归档和图像验证原生桥、格式探测、缩小网点保真、瓦片重组、预算、取消与临时副本清理。manga_native_image_support.dart 逐行生成无损长图并提供像素对照。
- manga_reader_codec_test.dart 运行时生成长图，验证原生瓦片解码、图片 EPUB、取消和重复开关时的资源回收。
- manga_reader_hd_progressive_test.dart 合成高清渐进 JPEG，验证在线预检和截断拒收，对照原生瓦片检查各采样倍率、边界、重排、共享解码、取消和关页释放。
- manga_reader_persistence_test.dart 验证旧库升级、备份中的 viewer_flags、锚点与时长、隐身零写入及从原页设封面。
- manga_tachibk_codec_test.dart 验证流式互操作、历史字段与默认值、损坏和超限输入。有 protoc 时交叉核对线格式。
- manga_heatmap_test.dart 验证迁移回填、日界、连续阅读与强度、进度和追踪意向的原子性及隐身零写入。
- manga_database_test.dart 验证分类入架、摘要、远端换组与跨批回滚、汉化组筛选、偏好、历史与章节检索、旧库回填、仓库公钥迁移与损坏、图源状态回收、更新日界、离线续读与迁源撤销。
- manga_database_test.dart 覆盖批量重置历史与续读卡补发。manga_updates_activity_test.dart 守护更新游标、整组和下载资格。manga_upcoming_activity_test.dart 覆盖上传日采样、完整日计数和同毫秒翻页。
- manga_offline_store_test.dart 守护读图缩容、在读租约、过期与临时页回收、链接隔离和已发布 CBZ。
- manga_settings_test.dart 验证设置升级与回读、缓存档位与独立清理、数据库占用和回收、侧车兼容、密码与同步密钥隔离、存储统计与清理、索引和摘要重建及图源验证会话清除。
- manga_local_source_test.dart 用真实归档与图片夹具验证导入、元数据、封面、安全边界和重扫保留进度。
- manga_local_import_test.dart 验证批量归档、三种目录布局、续导判重、失败清理和移除来源后的原页读取。
- manga_backup_restore_test.dart 验证合并与重放、审查隔离、影子库替换与失败回滚、导出往返、扩展授权隔离与私有备份校验轮换。

- edu_schools_test.dart：学校配置文件的读写、版本、字段校验、数量与文件大小上限；edu_school_account_test.dart：账号跨学校隔离、删除占用和后台重新加载。

- 联网偏好的本机记录：network_mode_test.dart；游乐场记录清空：leisure_test.dart。
- 账号库与旧库：account_store_test.dart、account_isolation_test.dart、legacy_import_test.dart；教务适配绑定与旧索引升级：account_adapter_migration_test.dart。
- 课表与作息持久化：schedule_version_test.dart、schedule_migration_test.dart、bells_persistence_test.dart；等用户来选的教务课表、自动同步设置与 v8 升级：auto_sync_test.dart。
- 显示设置与壁纸：appearance_settings_test.dart、wallpaper_test.dart；字体包的本机文件、核对、注册与显示设置的接线：font_pack_test.dart；开屏画作的轮换、播放顺序与保存：painting_test.dart；应用更新检查记录：app_update_test.dart；开发者的话的本机记录：developer_notes_test.dart；节日的本机记录：festival_test.dart；灰度的本机记录：rollout_test.dart；协议已读记录：legal_page_test.dart；本机日志与开发者设置：diagnostic_log_test.dart。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/local
- 本目录的标记位于以下几处：
  - 账号库归属与旧库认领
  - 版本上限与裁剪
  - 凭据保存条件
  - 显示设置的设备归属与深浅色
  - 配色（删苔灰）与字体默认值（默认 Maple、安卓与 iOS 都可选系统字体，v7 一次性迁移）
  - 协议的同意与更新提示的判定
  - 本机日志的同类错误聚合口径（diagnostic_log.dart 类上）
  - 开发者设置排除备份（developer_settings.dart 类上）
