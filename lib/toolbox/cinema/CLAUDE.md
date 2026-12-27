# toolbox/cinema 电影院

定位：百宝箱里的在线影视（11-27 起不经功能开关、一直显示，人工决策见 domain/feature_flags.dart）：多源搜索、选集与播放，规则写法借鉴 Kazumi（GPL-3.0，出处见 assets/third_party_notices.txt）。搜索、选集与取流在手机上直连第三方片源（国内连不上的源的搜索与选集经开发者部署在 Cloudflare 上的境外转发，Worker 在 server/edge/cinema_forward.ts，人工决策见 cinema_rule.dart 的 CinemaRule.forward），自建中转只发签名的片源规则包，另替片名目录型的源（不给按片名搜的，如 wsy）查片名对应的编号（服务端 src/modules/cinema_catalog）；规则包不进公开仓库，维护者本机签名后上传（tool/cinema_rules.dart、tool/cinema_publish.sh）。四项用户选择与服务器负担的取舍见 cinema_service.dart 文件头的人工决策。

# 动漫模式

- cinema_shell.dart 读独立模式偏好，按需挂载并保留两种模式。animeFlag 关闭直接展示 cinema_page.dart，普通影院准备规则与动漫开库互不等待。
- anime_shell_page.dart 用 CampusNavigationBar 和 AnimatedBranches 管五栏、返回栈、回顶与多选底栏替换，各栏自带 CampusModuleBar 与单一模式胶囊。anime_service.dart 按工作区绑定 anime_ui_ports.dart，管理追番、分页货架、播放返回刷新、清除后重绑和退出收尾。
- 推荐页由 anime_discover_view.dart 与 anime_continue_strip.dart 承载四分栏与继续观看；时间表由 anime_timeline_view.dart、anime_week_strip.dart、anime_airing_card.dart、anime_timeline_filter_sheet.dart、anime_season_picker.dart 承载紧凑星期条、放送横卡与季选筛选；追番由 anime_follow_view.dart、anime_follow_filter_sheet.dart、anime_follow_add_sheet.dart、anime_follow_group_sheet.dart 承载边到边六分栏、多选批量栏、手动添加与分组管理；历史由 anime_history_view.dart 与 anime_history_row.dart 承载按日分组、左滑单删撤销与批量清理；共用搜索和分页见 anime_collection.dart。
- anime_section_host.dart 定义五栏、返回与底栏替换协议。anime_routes.dart 导出跨页入口参数，页面和弹层都经 AnimeService 登记撤回。
- anime_ui_kit.dart 统一内容宽度、密度菜单、骨架与状态反馈。AnimeEdgeStrip 和详情分栏按页裁剪，翻页经过的未访问栏只画骨架。anime_poster_card.dart 共用海报与骨架的密度断点，管理奖牌、多选和读屏。
- anime_shelf.dart 定义筛选、分页与批量结果。anime_service.dart 按状态和历史范围缓存货架，推荐密度随本机设置保存，仅看已下载和隐藏续播只保留在会话内。
- anime_restore_guide.dart 管恢复向导，anime_storage_page.dart 显示离线和封面占用、清理图片缓存。anime_follow_sheet.dart 管追番编辑弹层。插件中心地址由 anime_ui_ports.dart 可选注入。
- anime_ui_kit_test.dart 守护海报与骨架、目录错误、路由撤回、追番与历史货架，以及纯封面布局写出 SXDW1 时兼容旧端。
- 切换模式或栏目会取消续播准备。关闭开关时按工作区撤回动漫路由，保留覆盖其上的漫画页面。见 anime_app_integration_test.dart。
- anime_follow_view.dart 管手动添加、追番分组、排序、布局与状态。anime_history_view.dart 按校园日分组，单删或清空要确认。共用搜索和分页见 anime_collection.dart。
- 切换时 cinema_search_section.dart 撤回准备中的搜索与续播。动漫分支动画收尾后释放交互标记，隐藏面板暂停动画。
- anime_browse_port.dart 向 anime_discover_view.dart、anime_timeline_view.dart 和 anime_search_page.dart 提供热门新番、排行榜、放送表和检索。前台打开即按浏览权限取数。
- 推荐翻页跟随首批来源。搜索、图搜和季度请求独立取消，切换栏目、模式及收回浏览权限时停止旧请求。时间表读取全部在看。
- anime_image_search_page.dart 通过 anime_image_port.dart 以图搜番。anime_poster_card.dart 的 AnimePosterScope 按页面可见性和浏览权限取图，详情头图见 lib/theme/CLAUDE.md。
- anime_detail_page.dart 经 anime_detail_port.dart 取条目。anime_detail_rating.dart 管评分，anime_detail_tabs.dart 按需翻页读取分集与吐槽，anime_character_sheet.dart 展示角色详情，AnimeCommentsSliver 复用评论列表，分集评论使用真实分集编号。
- anime_detail_related.dart 按关联类型展示系列与原作。前往漫画时复核入口开关，经路由跳转，保留复制书名。
- anime_source_sheet.dart 经 anime_source_port.dart 聚合搜源、重搜、体检与取线路。验证页由用户手动完成。anime_source_episodes.dart 管分段选集和批量入队。
- anime_more_view.dart 提供统计和管理入口。anime_settings_page.dart 与 anime_settings_port.dart 管设备偏好，anime_settings_shield.dart 管屏蔽词。目录见 AnimeRoutes.settingsSections，旧画面入口转到播放。
- 公共目录镜像由工作区端口校验。showNsfw、filterHlsAds 和 kazumiRepository 仅存本机。清除全部数据从隐私与数据或存储页进入，只确认一次。见 anime_ui_settings.dart。
- anime_downloads_page.dart 经 anime_downloads_port.dart 订阅独立队列，按任务键操作，播放前复核成品。存储约定见 lib/local/CLAUDE.md。
- anime_extensions_page.dart 经 anime_extensions_port.dart 管 Kazumi 规则与签名扩展。anime_extensions_repo.dart 按目录地址验签与展示指纹，插件中心预置指纹。anime_extensions_review.dart 展示权限变化。
- anime_kazumi_shop.dart 按需构建分组列表，管在线检索、单项安装、镜像或自定目录与批量更新。见 anime_kazumi_shop_test.dart。
- anime_rule_editor_page.dart 编辑 anime_rule_draft.dart 中的草稿。anime_rule_diagnostics.dart 经 anime_rule_test_port.dart 测试搜索与选集，诊断直接运行，不授予安装权限。
- anime_downloads_port.dart 提供批量控制、附属重试和损坏成品清理。移除仓库、刷新、排序与置顶见 anime_extensions_port.dart。
- anime_sync_page.dart 分开管理追踪与备份。anime_sync_bangumi_auth.dart 与 anime_sync_bangumi.dart 经 anime_sync_bangumi_port.dart 授权并同步。
- anime_sync_bangumi_merge.dart 默认直接合并状态与分集，推送评价覆盖远端非空内容另确认。分集单独核对真实编号，保留本机播放位置与剪辑。
- anime_sync_webdav.dart 经 anime_sync_webdav_port.dart 配置并测试 WebDAV、同步快照和导出恢复加密备份。检查结果在原位显示，覆盖确认与恢复码见 anime_sync_webdav_dialogs.dart。
- anime_sync_webdav.dart 提供手动批量补齐资料和按版本忽略待审规则。仅恢复摘要，不自动启用扩展。
- anime_link_inbox.dart 按用途排队去重，单类上限见 _maxPendingPerKind，逐条过期。kazumi 链接保留原文交给规则导入卡片。加仓交给指纹确认页，灰度撤回取消本次自动授权。漫画仍使用原收件箱。见 anime_deep_links_test.dart。
- anime_share_sheet.dart 为番单与一起看邀请提供公开预览、复制和分享。anime_shared_list_page.dart 经确认导入并保留本机进度。见 anime_send_share_test.dart 和 anime_received_share_test.dart。
- anime_more_view.dart 在鸿蒙提供追番桌面卡片入口。无痕偏好和撤卡结果分别反馈。撤卡失败、提醒开关和通知授权见 anime_maintenance_ui_test.dart，离线媒体、字幕弹幕与加密快照导出见 anime_export_test.dart 和 anime_ui_downloads.dart。
- anime_foundation_test.dart 覆盖独立工作区、快捷入口与模式切换。anime_full_ui_test.dart 汇总五栏界面、选源、下载、扩展和同步用例。

# 动漫播放器

- anime_play_launch.dart 统一选集、续看和离线入口，重复或缺号分集使用来源内摘要，不按位置推断跨源身份。anime_player_args.dart 为在线媒体接收回环租约，为离线成品定位视频、弹幕与字幕。
- anime_ohos_media_engine.dart 适配 CinemaEngine，按物理像素同步画面尺寸，超分回显以系统事件为准。投屏时静音本机并在切集撤回旧授权，见 anime_device_player_test.dart。
- 首帧交接需要视频画面或播放时钟推进，片长不足以提交来源。网页、脚本和直连均可自动连播，逐集复核授权，离线列表预检结构与大小，切集复核摘要与代次，见 anime_offline_playback_test.dart。
- anime_player_page.dart 管换集、换源、全屏和进度写入。退后台排队暂停，候选交接和失败回退复核前台代次。anime_playback_session.dart 串行执行命令并管理媒体租约，投屏重选仍核对首次离线成品代次。见 anime_offline_lease_test.dart。
- Android 和 iOS 在线外播保留媒体签名参数，iOS 另可选 AirPlay。分集导出仅凭本次写入回执改为番名与集号，见 anime_export_test.dart。
- anime_player_controls.dart 管控件淡入淡出、手势、进度和连播。anime_switch_source_sheet.dart 按统一分集匹配候选。anime_oped_bar.dart 按剪辑校准片头片尾，只在播放轴跳转。
- anime_player_page.dart 和设置页共用内核、画面与手势偏好。按平台选默认内核，临时长按和房间倍速不回写。内核和超分不跨设备，见 anime_defaults_binding_test.dart。
- anime_player_options.dart 根据 cinema_engine.dart 的 CinemaEngineExtras 提供轨道、画面设置和脱敏取流诊断。createAnimeCinemaEngine 仅为动漫 mpv 配置缓存、断流重连与变速保调。anime_shader_assets.dart 仅为 mpv 加载 Anime4K 细节恢复着色器，不改变分辨率。
- anime_danmaku_sheet.dart 管弹幕导入、弹弹play 映射与偏移，按改动保存面板开关与样式。anime_subtitle_sheet.dart 管字幕轨道和本机字幕。离线播放只读本机文件。
- anime_danmaku_engine.dart 由单调媒体时钟驱动独立画布，播放器位置事件用于校时。弹幕控制器分配轨道，文字缓存上限见 textCacheCapacity。时钟、排轨与重绘见 anime_danmaku_subtitle_test.dart。
- anime_danmaku_sheet.dart 和 anime_subtitle_sheet.dart 按激活租约读取在线附属。弹弹play 匹配须有构建配置和授权，自动匹配唯一分集，无痕时只在会话使用。
- anime_shell_page.dart 接收私信邀请，anime_syncplay_sheet.dart 也可复制和粘贴可复用链接，匹配后预填服务器与房间，点击加入才连接，见 anime_invitation_test.dart。
- anime_syncplay_sheet.dart 默认 TLS，可单次选择明文 TCP，剧集身份不一致时拦截远端控制。聊天仅限会话内，保留上限见 AnimeSyncplayController 的 _messages。
- anime_player_page_test.dart 汇总播放、切源回退、媒体租约、字幕弹幕、片头片尾、着色器、一起看与资源回收用例。普通模式回归见下方测试。

# 文件职责

- cinema_rule.dart：规则包的外部输入边界 decodeCinemaPackage（验签后的载荷字节 → CinemaPackage）：规则 CinemaRule 是 Kazumi 的 API 模式（请求模板 CinemaRequest、搜索 CinemaSearchConfig（11-21 起可写分类路径 categoryPath，规则包第 6 版写的是 type_name，旧版本忽略）、选集 CinemaChapterConfig 的 delimited 与 nested 两种）加电影院的扩展（规则 id、海报年份备注路径；11-20 起搜索配置可带 chapters：搜索回复每一条自带的剧集，路径相对每条记录、格式同选集，旧版本忽略）；旧版规则包顶层的 parsers 字段静默忽略。11-20 起片名目录型的源放在顶层 catalogRules（CinemaCatalogConfig：给中转抓片名用的 update 请求，带 @hours、@page，手机只核对写法；搜索请求用 @ids），解出来接在普通源后面、同一个列表；1.0.0-alpha.34 不认这个字段、照旧只用普通源。11-21 起规则包顶层可写境外转发地址 forward（只认 https，不带端口与查询串），规则写 forward: true 的搜索与选集经它（只支持 GET），host 带上转发主机，旧版本忽略这两个字段、照旧直连。JSONPath 只认 Kazumi 限定的写法（validateCinemaJsonPath）；上限 cinemaRuleLimit（两种合计）、cinemaPackageMaxBytes，不合格整包不用。
- cinema_rule_engine.dart：规则引擎（移植 Kazumi 的 ApiRuleStrategy，纯计算，缓存编译后的 JSONPath）：prepareCinemaRequest 填 @变量（url 里按 URL 编码、表单按 form 编码），parseCinemaSearch（取出分类 category；写了 search.chapters 的每条按自己的记录解出剧集，不套详情的 $.list[0]；一条没取到时，回复里有列表容器（空数组或 null）是搜不到，连容器都没有（HTTP 200 的「服务器繁忙」）或是别的类型报错、算这个源失败；上游的 msg 不进日志，可能带着片名）、parseCinemaChapters 与共用的 parseCinemaRoads（只留能直接播的媒体地址，空线路整条不要，相对地址按请求地址补全，集名缺省按序号起名）；回复不看 Content-Type 直接按 JSON 解。
- cinema_models.dart：搜到的一条 CinemaHit（category 是分类，roads 是搜索自带的剧集）、各片源最近的播放结果 CinemaSourceStat 与片源排序 rankCinemaSources、标注 cinemaSourceStatLabel、聚合后的一部片 CinemaTitle（各源的海报按先后留着，取不到换下一家；片源只经 addSource 加、加了在 changes 上通知（纯 Dart 的同步流，模型不依赖 Flutter），打开着的选集页与播放页用 appendCinemaSources 接在菜单末尾；category 是第一个回来的源给的分类）、一条片源 CinemaSourceRef（carried 是搜索自带的剧集，跟着这一次的搜索结果走、不进选集缓存）、选集 CinemaRoad 与 CinemaEpisode、失败 CinemaFailure（页面按 kind 分组只写源名 name：连不上、拒绝访问、出错（CinemaFailureKind），原因 message 只进日志；paused 是连续失败暂停着的，kind 照暂停前最后一次）、边搜边给的快照 CinemaSearchResult（pending 是还没回来的源数）、看过的 CinemaHistory（finished：剩下不到片长 5% 或 3 分钟，取更短的，[人工决策] 在 getter 上）；换源找同一集 cinemaMatchEpisode（原名、集号 cinemaEpisodeNumber、两边都只有一集）；换源后片长对不上 cinemaCutDiffers（[人工决策] 在函数上）；片名折叠 cinemaFold（去空白、全角折半角、小写，没有 NFKC 时只折这两类）与聚合键 cinemaTitleKey（折叠加四位年份，分类带预告、解说、花絮的另加后缀单独成条，[人工决策] 在函数上）、媒体地址判定 cinemaMediaUrl。
- cinema_http.dart：对外请求封装（经共用内核 CampusHttp，模块 cinema；接口请求一份（CampusHttp.traced，超时带卡在哪一步 stage，转发那头超时写 forward，进开发者模式的 search_source 日志，11-24 用户选先取证、不下架时好时坏的源），本机代理替第三方地址取东西的另一份只连公网 CampusHttp.publicOnly）：默认桌面浏览器 UA、不带 Referer（规则写了才带），接口请求另带 accept 与 accept-language（cinemaApiHeaders，规则写了同名头以规则为准）；接口 15 秒、2MB，清单 25 秒、8MB；本机代理取清单时自己跟跳转（最多 5 跳，各跳共用一个总时限，拿最终地址补相对路径），可取消；接口回 401、403、407、429、451 或 Cloudflare 人机验证页（cinemaChallenge：回复头 cf-mitigated，经转发时认页面特征）算片源拒绝，转发自己出的错不算；第三方给的媒体地址只认公网 cinemaPublicUrl（本机、内网、单段主机名、.local 不认，端口不限；每一跳核对，连接时另按真实地址核，11-22 Codex 复核 P1；播放器自己跟的分片跳转管不到，家庭 NAS 不支持）；不自动重试。text 带 forward 时发给境外转发（原地址在查询串 u，请求头照带），转发自己出的错（回复头 x-forward-error）按直连时的原因报。CinemaShared 是几处共用的一次请求：每处可以各自不等了，都不等了才中断。
- cinema_playlist.dart：m3u8 改写（纯计算）：子清单与 AES 密钥回到本机代理，分片与初始化段换成绝对地址交给播放器直连，其余一行不动、一个分片不删（11-21 起不再去广告，规则里的 adBlocker 不读，[人工决策] 在文件头）；腾讯 CDN 域名前置的还原 cinemaUnwrapHost；打开前预取用的各码率地址 cinemaVariants 与第一把密钥 cinemaFirstKey。
- cinema_proxy.dart：手机上的本机代理 CinemaProxy：只监听 127.0.0.1 随机端口，路径带随机令牌；p 取清单并改写，k 取密钥（16 字节，按地址加请求头记、keyLifetime 内有效、最多 64 把）；交给播放器的分片与初始化段有一个指向本机或内网就整份清单回 502；每路播放换掉时 release，还在等的请求随之不等了；分片清单第一个分片的路径首段像域名时原地址与替代地址同时探（原地址优先，共用 probeBudget），结论按主机加请求头记 probeKnownFor（没定论的 probeUnsureFor），主清单不探；点播与主清单缓存 playlistLifetime（直播不缓存），warm 预取（可取消）：主清单再取各码率子清单（最多 warmVariants 个）、第一把密钥与探测，打开前先等它备好再交给播放器（mpv 5 秒读不到就放弃，[人工决策] 在文件头），「重新载入」的预取（fresh）不用缓存、重新探测；播放器等不及先断开的记 client_gone；缓存与探测结论只让当前有效的那次写；开发者模式下逐份记播放器来取的清单预取过没有、用没用上缓存、跳没跳转与密钥用时（预取命中率，不记地址）。视频字节不经代理也不经服务器。
- cinema_store.dart：本机库 cinema.db（单实例、回滚遗留事务，第 2 版起有播放记录，第 4 版起有设置表 preference，现在只记播放内核）：上次验签通过的规则包、旧版同意记录（仅保留旧数据）、看过的记录（最多 cinemaHistoryLimit 条、cinemaHistoryLifetime 没再看的删掉，写入与读取时都清）、第 3 版起看过的片在各源的编号 title_source（每部最多 cinemaTitleSourceLimit 个，跟着看过的记录删）、各片源最近播成与没播成的时刻与首帧用时 source_stat（每个源一行，cinemaSourceStatLifetime 没再播的删掉）。
- cinema_catalog.dart：片名目录型的源 CinemaCatalog（[人工决策] 在文件头）：片名 POST 给中转（不进地址）拿回最多 catalogHitLimit 个编号（decodeCatalogIds 是外部输入边界），再把编号一次发给这个源取详情，按中转给的先后排；没配中转时报错、进暂不可用。手机上不下载、不存目录。
- cinema_service.dart：服务 CinemaService：规则包（本机缓存，两次拉取至少隔一小时，版本只升不降，minClient 高于本机构建号的不换，拉不到照旧用本机的，失败后 retryGap 内不再拉；搜索用 usable，按开库和写入时记录的拉取时间检查缓存，后台检查不阻塞搜索与强制刷新）、多源并行搜索（一次全发，最多 searchConcurrency 路、每源 20 条，同一个源同一个词正在搜就一起等，最近一分钟的结果直接用（searchCacheLifetime，只记成功的，fresh 不用，[人工决策] 在常量上），边搜边给快照，按片名加年份聚合、按第一次出现的先后排只往后加，失败的进 failures，开发者模式下逐源记排队、用时、结果分类（search_source），真去请求的记网络与解析用时、字节（search_fetch），整轮记首条与全部结束，都不记片名；片名目录型的源经 CinemaCatalog 问中转）、连续失败暂停（pauseAfter 次后暂停 pauseFor（11-21 起 2 分钟），只在内存，resume 立即恢复，[人工决策] 在常量上）、选集（内存缓存 chaptersLimit 部、chaptersLifetime，键带规则包版本；搜索自带的剧集挂在片源上（carried，一次搜索最多 carriedEpisodeLimit 集），chapters 先看缓存再看 carried；同一部片同时只发一次，各处可单独取消；fresh 跳过缓存，旧请求晚回来不覆盖新的）、交给播放器的地址（本机或内网的不交出、报地址不对；m3u8 先等本机代理预取备好再经它交出，用完 release；CinemaPlayable.playlist 标明是 HLS，系统播放器要明说格式）、本机记下的播放内核 enginePreference 与 chooseEngine、预取 warm、播放记录 sourceStats 与 recordPlayback、片源显示名 cinemaSourceLabel；播放页的「找其他片源」findMoreSources（点了才按片名走一次搜索，跳过这部片已有的源与 recentFailure 内刚失败的，同聚合键的源接进这部片，[人工决策] 在方法上）；清除数据删整个 cinema 目录。四项用户选择与服务器负担的取舍在文件头 [人工决策]。
- cinema_page.dart：首页外壳（本机有规则包时先显示、后台更新，时长券不挡页面）：准备服务、规则包与看过的记录，再按注册表摆电影院登记的段（子模块，toolbox_catalog.dart 里电影院的 children，11-22 [人工决策] 在 _sections）：按登记的先后，两段以上才出分段切换（当前仅登记找片一段，不显示分段切换），灰度中的段开关没开不显示，开关变了立即刷新、回到第一段；各段一直挂着（SliverOffstage，切走只是不显示，输入与结果都在），段落经 CinemaScope 取服务与准备好的看过的记录，忙着时（搜索中）报上来、不能切段；中转写了时长券而当前账号没换时显示兑换卡（人工决策见 domain/pass.dart），换了的在切换下面写时长到哪天。
- cinema_search_section.dart：找片一段 CinemaSearchSection（id cinema.search）：看过的是横向海报条、⋯ 里删除先确认；搜索结果（边搜边显示，写还在搜几个源，搜索中输入框照常可改、改了词重新搜）、暂不可用的源按原因分组只写名字（连不上、拒绝访问、出错各一行，11-22 [人工决策] 在 _onQuery），有暂停着的给「重试暂停的源」；清空搜索框回到看过的并中断没搜完的（[人工决策] 在 _onQuery 与 _historySlivers）；搜索结果写年份、分类与备注；结果显示着时再按搜索同一个词是重新搜（fresh）；搜索结果点开一律进选集页（不做单集电影直接播，[人工决策] 在 _openTitle）；看过的点开直接进播放页，片源菜单里带上本机记下的别的源（[人工决策] 在 _resume），看完了的从下一集开头，记下的都不行在播放页找其他片源。
- cinema_consent.dart 保留搜索和播放页的调用接口。cinemaChapters 直接取选集，见文件头的人工决策。
- cinema_detail_page.dart：选集页：大标题下写年份、分类、备注与几个源（DotSeparatedText 按项换行，11-24 折出过孤字「源」）；顶栏片名在正文大标题滚出去后才出现（[人工决策] 在 _onScroll）；选片源（按播放记录排一次、标注，之后来的源接在末尾）、选线路、点一集播放（CinemaEpisodeGrid），上次看到的那集标成选中、可接着看（看完了的变成看下一集或从头看）；取到选集后预取接着看那一集，播放时把选集交给播放页；换源、离开时取消这一处的等待。
- cinema_player_page.dart：从 CinemaScope 经找片与续播入口接收 displayOrientation，全屏申请租约，退出和销毁时释放。播放页（播放内核经 CinemaEngine，createCinemaEngine 按本机记下的选择建；「播放内核」菜单写正在用的、换了记在本机并在当前位置用新内核重开（倍速音量带过去）；按默认或本机记下的选择开的系统播放器首帧前打不开（open 抛错或首帧前报错）时这一页退回 mpv 一次并弹提示条，日志记 engine_fallback；在「播放内核」里手动选过之后这一页不再自动换内核，系统播放器打不开就原地写打不开、中间的按钮换成「改用 mpv」（同手动选 mpv，12-04 [人工决策] 在 cinema_engine.dart 文件头）；打不开的原因（打码后）与播放器报错带 errorType 进错误记录；首帧按 cinemaFirstFrame：从中途开的要等时钟越过起点或打开中见过的最早位置；打开中收到跳转改成在目标位置重开；过期的打开只交回自己的那一路；卡住缓冲时位置照样连着往前走一秒多按没卡住算（一下跳过 cinemaStallStep 的是跳转，从跳到的位置重新起算）；竖屏画面区至少 16:9（[人工决策] 在算高度处）；片源与播放内核在一张设置卡片里，一项一行 CinemaSettingRow）：竖屏上面画面（高度跟片子的真实比例，竖片最多占屏高 cinemaPortraitMaxHeight）下面选集（CinemaEpisodeGrid；线路分段（四条以上是下拉）只换看哪条线路的集数，点了某一集才换过去播）与换源（先记下旧片源看到哪再切；cinemaMatchEpisode 找同一集；之后来的源接在菜单末尾）、找其他片源（按钮原地转圈）、重新载入、15 秒还在缓冲提示换源；选集页给的选集直接用（重新载入才强制重取）；每次打开记一次播放结果（首帧与出错只认播放器当前项是这次交出去的媒体，旧视频晚到的事件不算；出错即结束这次打开、放开换源，换源没成时还原原来的错误）、快播完预取下一集（离开时取消）、换掉时交回本机代理并取消旧请求；「重新载入」连清单缓存与探测一起重来；记看到哪按 CinemaSaveSchedule（每 10 秒；暂停、跳转后 1 秒合并着记；切到后台、换集换源、离开时立即记；进度还没动、出错时不记），记的时候片源多了就把这部片的各个源也记下；换源后片长对不上提示可能是别的剪辑（cinemaCutDiffers）；开发者模式下记每次打开（第几次、源、起播位置、本机代理的 stream）、首帧、卡住缓冲多久（连带卡住与收回时往前缓冲了多少、网络层下载速率，mpv 才有）、每次跳转的目标、发出时在不在缓存里、真正恢复用了多久与落点（CinemaPlaybackTruth）；打开中或卡住缓冲时让小网络图先等（ToolboxImageGate）、不预取下一集；播放器报错的原话进日志前去掉网址（cinemaLogSafe）；全屏在同一页里切（画面与控件经 GlobalKey 挪过去），横片转真横屏，退出按剩余租约恢复方向（人工决策见 _setFullscreen 和 display_orientation.dart）。
- cinema_engine.dart：播放内核（[人工决策] 在文件头，11-21 真机对照后用户选定）：接口 CinemaEngine（字段名照 media_kit，播放页与控件只换类型），mpv 实现 CinemaMpvEngine（media_kit 加 CinemaPlaybackTruth）与系统播放器 CinemaSystemEngine（video_player：安卓 ExoPlayer、iOS AVPlayer；每个媒体一个控制器，回看缓冲 backBuffer，进度每 tick 问一次，请求头经 cinemaSystemHeaders 改成标准写法；换媒体时上一个的 play 没回来就等它回来再释放，video_player 在这个空档里释放会留下永远不取消的定时器）；网络层下载速率 inputRate（mpv 才有）；安卓默认系统播放器、iOS 默认 mpv（cinemaDefaultEngine、cinemaEngineOf；iOS 的 AVPlayer 经本机代理 http://127.0.0.1 取清单，iOS 17 起要 ATS 的 NSAllowsLocalNetworking，[人工决策] 在 ios/Runner/Info.plist），打不开抛 CinemaEngineException（message 带平台异常的错误码与原话，播放页打码后记）；测试用 debugCinemaEngineFactory 换掉真的内核。
- cinema_playback_truth.dart：播放器的真实状态 CinemaPlaybackTruth（11-21 Codex 总交接第 12.5 节与复核）：直接问 libmpv。跳转两个指标：原生恢复（seeking 变回 no 且此刻位置在目标 seekTolerance 内，挡掉上一次晚到的 no；不要求先看到 yes，命中缓存时通知会合并）与目标处走起来（恢复后时钟越过目标 playingLead，mpv 的时钟跟着输出的画面走，不是屏幕截帧）；begin 发出时记目标在不在缓存里（true、false、读不到为 null），连着跳只认最后一次，reset 在换媒体时放弃还在等的。缓存段三种：真实的几段、明确没有（空列表）、读不到（null）（cinemaSeekableRanges，外部输入边界）；同一份 demuxer-cache-state 另读网络层下载速率 inputRate。首帧时 decoder 记硬解与版本。测试替身问不到，经 notify 喂值。
- cinema_player_controls.dart：鸿蒙全屏锁键跟手切边，双手或未知回到左侧。播放器控件与手势 CinemaPlayerControls（[人工决策] 在文件头，借鉴 Kazumi 与主流平台）：单击显隐、双击暂停继续、长按倍速、左右滑调进度（松手才跳）、左半边上下滑亮度（只改本应用窗口，离开恢复）、右半边音量；上栏倍速与画面比例 CinemaFit，播放暂停在下栏与画面中间各一颗（共用 _playButton，图标都写点了会怎样；中间那颗只在控件显示着、中间没有加载动画、报错、拖动或调节提示、连播倒数与面板时出现），上下栏的渐变底色不接点击（竖屏画面矮时原来盖住中间按钮与点画面显隐）；下栏播放、下一集、带缓冲段的进度（已缓冲按真实的几段画，明确没有不画，读不到时只画当前位置到缓存末端，cinemaCachedSpans；片长还不知道时两边写 --:--、不画圆点）（画与点按共用左右缩进 _progressInset）、所有跳转发出时（命令交给播放器之前）经 onSeek 告诉播放页、选集（全屏）、全屏；全屏可锁定；续播的从头播放（出画后停 cinemaResumeHint、旁边可关，点画面收起控件或跳转了一并收起，竖屏时它在就不放中间那颗，11-25 [人工决策] 在文件头）、播完倒数 cinemaAutoNext 连播下一集（跳转、又播起来或播完的状态撤销时作废；没有跳过片头，11-21 用户要求删掉，[人工决策] 在文件头）。不用 media_kit 自带的控件（它的转圈会叠在我们的加载动画上）。
- cinema_poster.dart：列表一行 CinemaPosterRow、看过的横向海报条里的一张 CinemaHistoryCard（海报底边是进度，下面片名一行、集数与⋯一行，heightOf 按字号量出整条的高）与海报 CinemaPoster（经百宝箱的小网络图，只认公网 https，按先后取、取不到换下一张）；formatCinemaDuration。
- cinema_episodes.dart：一条线路的选集 CinemaEpisodeGrid（选集页与播放页共用，[人工决策] 在文件头）：标题行「选集 · 共 N 集」、倒序在同一行右边，分段另起一行；一格同宽（按这一段最长的集名量、放得下几列排几列），超过 cinemaEpisodePage 集分段、只建当前一段，打开与选中那集变了时翻到它所在的一段，可倒序。

# 关键规则

- cinema_search_section.dart 从准备片源规则前开始核对搜索代次，准备期间改词、清空会撤回该次提交。首页和选集页重试时收起旧错误，换源和重取选集期间撤下旧选集并禁用「接着看」。
- cinema_detail_page.dart 展开片源菜单即撤销等待中的续播，关闭前禁止推入播放页。cinema_page.dart 在时长券锁定或灰度关闭时清除已卸载分段的忙碌状态。
- 普通影院按首次启动同意和验签规则发起搜索与选集，换主机、改走转发也不重复确认，旧授权记录不再读写。选集、清单与跳转只认公网，见 cinema_http.dart 的 cinemaPublicUrl。转发白名单更新顺序见 server/README.md。
- 播放：控件全部自己画（mpv 的 Video 用 NoVideoControls，系统播放器只画 VideoPlayer 画面），加载动画只有一份；屏幕常亮只由播放页管（打开中与播放中没出错时常亮，暂停、播完、出错与离开放开，[人工决策] 在 cinema_player_page.dart 的 _syncAwake），mpv 的 Video 自带的那份关着；内核按 cinema_engine.dart（安卓默认系统播放器）；libmpv 的同步 FFI 调用跑在界面线程上，解码线程卡住会连带界面无响应；不要改用 mediacodec_embed 这类直出 Surface 的输出（11-19 模拟器上解码器等不到消费者，返回时卡死），用 media_kit 默认配置。
- 不自动重试（跨模块不变量 9）；超时与上限都在 cinema_http.dart。
- 规则包与时长券都不写进灰度配置：旧版本解析灰度配置是严格的，多一个字段整份拒收。
- 保留：看过的最多 50 条、180 天；播放记录每个源一行、30 天；选集只在内存 10 分钟、64 部（搜索自带的跟着搜索结果，一次搜索最多 carriedEpisodeLimit 集）；最近的搜索结果只在内存 1 分钟、64 份、估算 4MB；看过的片在各源的编号每部最多 32 个、跟着看过的记录删；本机代理的清单 5 分钟、16 份，密钥 5 分钟、64 把，探测结论 30 分钟（没定论 1 分钟）、64 条；规则包只留一份；手机不存片名目录（在中转上，保留见 server/README.md）；源的连续失败与暂停只在内存。
- 片名目录型的源：片名只发给中转（请求体里，中转不落库、不写日志），源只收到编号；隐私政策第九节写明（修订 12 起）。

# 测试

- cinema_test.dart 还覆盖准备失败后重试、规则准备期间清空或改词、换源与重取选集时的加载态、迟到的统计与续播、iOS 原生片源菜单等待与取消，以及旧版规则包 parsers 兼容与合成多段灰度切换。
- cinema_test.dart：播放内核（各平台默认、记下的选择、系统播放器的请求头、首帧口径、播放页退回 mpv 并提示与换内核、手动选的系统播放器打不开不自动换回而给「改用 mpv」、打开中点从头播放改成重开、卡住缓冲时跳转不算恢复、续播直接取选集、换源前先记看到哪与四条以上线路的下拉、换媒体时等 play 回来再释放、打开中与播放中屏幕常亮而暂停出错离开放开）、播放器的真实状态（缓存状态的 JSON 取出几段、明确为空与读不到分开、跳转计时的位置归属与上一次晚到的 no、原生恢复与走起来分开、cached 记 unknown、换媒体放弃、进度条按真实几段画缓存、先告诉播放页再交给播放器）、播放器控件（中间与下栏的播放暂停同一个意思、打开中与出错时中间不放、片长未知写 --:--、没有跳过片头、连播倒数在跳转与又播起来时作废、续播的从头播放停满收起与关闭、点画面与跳转收起、竖屏时不和中间那颗叠）、规则包校验（含 catalogRules、旧版空/非空 parsers 静默兼容；境外转发的地址写法、只支持 GET）、规则引擎（POST 表单编码、搜索与苹果 CMS 选集的四条交接向量、相对地址、搜不到与回复里没有列表分开）、聚合键、域名前置、清单改写与不删分片、换源找同一集与集号、看完了的门槛、片源只增不跳、片长对不上的门槛、预告片与解说单独成条、看到哪的保存时机、本机库的保留（读的时候也清过期的）、服务（暂不可用按原因分组（人机验证单独记日志、暂停着的照最后一次）、交给播放器的地址只认公网、首次选集和换主机直接请求、走境外转发的源发给转发地址且相对地址按原地址补全、转发自己出的错按直连原因算、改走转发不受旧记录影响、规则包缓存与只升不降、拉不到用本机的、搜索聚合与失败、边搜边给快照、一次全发与接口请求头、连续失败暂停与重试、繁忙回复算失败、一次搜索 5 个源各 20 条点开不再请求详情、搜索自带剧集的上限、找其他片源只接同聚合键的且不搜已有与刚失败的源、最近的搜索结果、同一个词正在搜只发一次、开发者模式的搜索诊断不带片名、看过的片的各个源、片名目录型的源问中转再只发编号给源、中转回复的外部输入边界、没配中转时进暂不可用、选集缓存与共用请求、各处单独取消、旧请求不覆盖新缓存、后台刷新不挡搜索、规则包失败退避、播放记录与排序、本机库升级、选集与播放地址、旧规则包写着 adBlocker 也不删分片、清除数据）、搜索自带剧集按每条解、跳转共用总时限、本机代理（令牌、改写、密钥只取一次、密钥按请求头分与有效期、只认公网（子清单、密钥、跳转、分片、初始化段）、跳转、502、探测原地址优先与结论有效期、主清单不探、交回即中断、预取与点播清单缓存、重新载入的预取不用缓存并重新探测、预取可取消、开发者模式下记预取命中与密钥用时、打开前先备好各码率子清单与第一把密钥）、页面（选集网格的同宽分段与倒序；首页看过的海报条删除先确认、搜索中可改词、暂不可用按原因分组只写源名、清空回到看过的；选集页顶栏片名滚出去才出现、标题下的说明行各种屏宽与大字号下不折出孤字、停在上次那集的一段、晚回来的源接在菜单末尾、看完了的接着看变成下一集或从头看；首页搜索结果写分类、预告片单独一条、一分钟内再搜用最近的结果、结果显示着时再按是重新搜；进度条点画出来的起点是 0、终点是片尾、每次跳完告诉播放页；出错时不显示从头播放）、灰度开关藏起入口、电影院仅留找片无分段切换。
- 境外转发的 Worker 在 server/test/edge_cinema_forward.test.ts（白名单、只转 GET、跳转只跟白名单、上限与超时、只带几个请求头、限流）。
- 时长券在 pass_test.dart（客户端）与 server/test/pass.e2e.test.ts；中转的片名目录在 server/test/cinema_catalog.e2e.test.ts。
- 播放器控件的手势、全屏转向、亮度音量、连播要真的播放内核，只在设备上验（进度条的换算用记下跳转的播放器替身测）；播放页经 debugCinemaEngineFactory 换成假内核可以测（现有：系统播放器打不开退回 mpv、手动选的不自动换回、「播放内核」换了记在本机并重开、屏幕常亮（另换掉 wakelockPlusPlatformInstance）），片源菜单、找其他片源与换源仍只有设备实测（共用的 appendCinemaSources、cinemaMatchEpisode 与 findMoreSources 有单测）；两个真内核本身（ExoPlayer 与 libmpv 的跳转、缓冲）只有设备实测，对照探针在 build/superxd_verify；全屏转向的守护在 shell_layout_test.dart。
- 真实片源只在本机手动验（探针脚本放 build/superxd_verify，不进仓库）；播放画面模拟器上是黑的（软件渲染），画面只认真机。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/toolbox/cinema
- 本目录的标记位于：首页段落改成登记的子模块（cinema_page.dart 的 _sections）、电影院的四项选择与服务器负担（cinema_service.dart 文件头）、搜索和选集免重复确认（cinema_consent.dart 文件头）、播放内核与手动选的不自动换回（cinema_engine.dart 文件头）、境外转发（cinema_rule.dart 的 CinemaRule.forward 与 cinema_service.dart 文件头 11-21 那条，Worker 在 server/edge/cinema_forward.ts 文件头）、边搜边显示与连续失败暂停（cinema_service.dart 的 pauseAfter）、片名目录型的源（cinema_catalog.dart 文件头）、播放器重做与续播的从头播放改短能关（cinema_player_controls.dart 文件头）、屏幕常亮（cinema_player_page.dart 的 _syncAwake）、预取与播放记录（cinema_service.dart 的 warm 与 sourceStats）、找其他片源（cinema_service.dart 的 findMoreSources）、看完了（cinema_models.dart 的 CinemaHistory.finished）、搜索结果一律进选集页（cinema_search_section.dart 的 _openTitle）、续播先用本机记下的源（cinema_search_section.dart 的 _resume）、最近的搜索结果（cinema_service.dart 的 searchCacheLifetime）、换源后片长对不上（cinema_models.dart 的 cinemaCutDiffers）、预告片与解说单独成条（cinema_models.dart 的 cinemaTitleKey）、不再去广告（cinema_playlist.dart 文件头）、先备好再交给播放器（cinema_proxy.dart 文件头）、只留找片后的界面优化（cinema_search_section.dart 的 _onQuery 与 _historySlivers、cinema_episodes.dart 文件头、cinema_detail_page.dart 的 _onScroll）；云解析移除的在 domain/feature_flags.dart；小网络图共用连接与播放优先的在 toolbox_image.dart。
