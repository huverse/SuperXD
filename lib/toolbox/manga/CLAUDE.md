# manga 漫画

- 百宝箱独立入口 /toolbox/manga，无需教务登录。toolbox.manga 默认开启（保留远程急停），首页和路由共用门禁。登记见上层 toolbox_catalog.dart，存储与备份规则见 lib/local/CLAUDE.md。
- 通过 ToolboxRuntime 注入的工厂访问 MangaWorkspacePort。自托管访问、签名扩展和下载见 lib/gateway/CLAUDE.md。恢复备份不会授予图源或追踪访问权，不自动联网或加载插件。

# 文件职责

- manga_service.dart 管工作区打开、统一图源同步、下载通知、关闭与清除数据。系统备份与私有备份共用确认和副本回收。仅在内存保留最近要求验证的图源编号，上限见 setNeedsVerification。单页系统分享经 shareImage，副本回收见上层索引。导出经 publishExternal 发布 .tachibk、加密侧车或单页图片，发布结束清理缓存副本，清除数据不动已导出的文件。
- manga_page.dart 复用 CampusFloatingBar 和分支动画，按需挂载书架、更新、历史、浏览、更多。处理键盘和底部安全区，鸿蒙续读卡经 resumeReading 与历史共用续读入口。
- manga_page.dart 的 _editing 统一处理搜索和书架、更新、扩展多选。首页与迁移独立扩展页共用 manga_parts.dart 的 MangaEditingSwipe，返回规则见 _back 的人工决策。
- manga_parts.dart 提供顶栏、跟随翻页和横拖的 MangaTabs、分组卡、日期头、设置行、进度环与书架空态。行内下载和顶栏操作共用主题的 CampusProgressRing。manga_cover.dart 管书封角标、选择态和详情头图，按极值控制三种文字的对比度。
- manga_metrics.dart 供更多和阅读统计共用，按实际字宽调整列数，读屏保留完整值。
- manga_more_view.dart 分列本地漫画与离线占用，汇总书库和同步状态，提供设置、仅限已下载、无痕模式、下载队列、分类、统计、扩展仓库、追踪、同步、备份、公开书单与维护入口。清除复用注册表提示和框架清理。
- manga_settings_page.dart 按设置标题和关键词搜索，展示当前值并在返回时回读。manga_settings_sections.dart 管书架、阅读器、下载、浏览与图源、追踪、安全与隐私和高级设置。
- manga_storage_settings.dart 按平台能力选择外部目录，授权失效可重选，恢复私有目录先确认。变更后由 manga_service.dart 重扫本地漫画并刷新占用，与书架和更新页共用扫描结果提示。支持调整读图上限、分别清理读图与封面缓存、回收数据库空间。备份保留设置与后台维护共用。
- manga_pin_lock.dart 管数字密码输入与验证。manga_page.dart 首次解锁后才加载书架或桌面续读，切后台遮盖子路由，回前台复核锁定时限。模块、密码页和阅读器分别持有防截屏请求。
- manga_service.dart 的 MangaOAuthInbox 限时暂存最多 16 条去重的追踪回调与仓库链接，协议同意、漫画放行、开屏结束且应用在前台时消费。锁定或无法核对时不发全局授权提示，manga_trackers_page.dart 仍接收授权结果并保留手动输入。
- manga_page.dart 的 openMangaAddRepoLink 经 MangaAccessGuard 解锁后才检查仓库。手动添加与链接共用 manga_extensions_page.dart 的 promptAddMangaExtensionRepo，验签并展示公钥指纹，用户确认后才保存仓库并固定第三方公钥。
- manga_trackers_page.dart 管追踪授权、逐书绑定、拉取、编辑推送及本机解绑。授权页入场前关闭恢复快照，退场后解除。支持范围见 manga_tracker_models.dart。
- manga_brand_icons.dart 按追踪服务与自托管类型展示 Mihon 原图，OPDS 用通用书本。矢量按需无损解压，来源见 assets/third_party_notices.txt。
- manga_plugin_icon.dart 用 MangaCover 显示本机图标，目录行离屏取消，旧包回退拼图。浏览、搜源和迁移复用图源标识。深浅色与取消测试见 manga_plugin_icon_test.dart。
- manga_plugin_icon.dart 的 MangaIconProbe 异步量不透明主体，用于放大居中，并决定是否画内发丝线。只缓存数值，条数、并发与倍率上限见类内常量。度量失败按原样展示，显示失败的占位图保持原尺寸、居中且无描边。不套 MangaIconFrame，避免双框。
- manga_sync_page.dart 管 WebDAV 设置、私网、弱校验兼容和自动同步同意、一次性恢复码、密钥指纹与版本冲突处理。地址、目录和账号都相同才沿用密码，关闭恢复码须确认保存或放弃。进入前通过 manga_ui.dart 的 pushMangaPrivate 停用恢复快照，退出后解除。
- manga_share_sheet.dart 通过工作区生成公开书单，预览、蓝牙、好友和鸿蒙分享使用同一卡片。数量和字节上限见 domain 的 share_card.dart。manga_shared_list_page.dart 只显示公开文字，点搜源时经 MangaAccessGuard 解锁并应用防截屏策略。
- manga_stats_page.dart 绘制按校园日历分组的阅读热力图，按月标注，触摸与读屏共用逐日选区，无活跃日显示空态。日统计见 lib/local/CLAUDE.md。
- manga_maintenance_page.dart 管维护开关、间隔、保留份数、立即运行与停止、私有备份预检和删除。标出待登记项与归属未确认的外部副本，解除提醒不动文件。恢复确认复用 manga_backup_page.dart。
- manga_extensions_page.dart 供浏览、更多与设置共用。仓库详情可复制指纹、刷新和确认移除，保留已安装扩展。无第三方仓库和外部扩展时首次引导与内置源并存。吊销状态优先于待审更新，不兼容版本禁用安装与升级。
- 扩展按名称、编号、图源名和语言筛选，切换筛选清空选择。全部更新、全部启停与多选启停仅处理匹配项且须确认。人工决策见 manga_extensions_page.dart。
- 扩展工具行常态只占一行，批量操作收进右侧菜单，见 _toolRows。批次进度只读，不用 mangaAction 的忙碌按钮。列表把名称末尾的全角括号拆成副说明，搜索、读屏、详情与确认仍用原名。
- 浏览与迁移推入的独立扩展管理共用 manga_extensions_page.dart 的 selectionBar。清空选择保留顶栏，返回先退出多选。仅有待审更新时仍提供批量菜单，吊销和损坏项不可选。
- 目录回读期间禁用顶栏全选和反选，仍可关闭多选。manga_parts.dart 的 mangaAppBar 按实际余宽切换紧凑计数，保留完整读屏文案。
- 批量确认和结果提示复核当前路由、前台和解锁状态。锁屏或目录修订变化后旧确认失效。扩展详情监听 extensionRevision，过期须关闭后重新核对。
- manga_service.dart 的 updateExtensions 与 setExtensionsEnabled 共享进度。批末和单项写入 changeExtension 经 refreshExtensions 推进 extensionRevision，部分失败也回读。扩展页复用回读结果，新增权限另行批准。
- manga_service.dart 停用报错后按已安装状态核对。确认停用时清同包全部内存验证标记，单项和批量均提示会话清理失败，持久会话只由网关清理。
- manga_extensions_page.dart 管可安装扩展简介、更新说明展开、图源会话、启停、升级权限差异、回退和图源偏好。编辑偏好前停用恢复快照，弹层退场后恢复。
- manga_global_search_page.dart 按所选图源分组展示搜索结果，单源可重试。只选一个脚本图源时可手动打开筛选。取消查询时保留已显示的书名并停止取封面，进入详情和阅读器时不改收藏。
- manga_migration_view.dart 按图源选书，展示最近迁移，确认撤销后提示保留的追踪绑定数，记录回读期间保留列表并禁用旧操作。manga_migration_page.dart 缺目标时直达添加服务与扩展管理，按书名查找目标、核对章号和置信度，确认后才迁移。
- manga_updates_page.dart 管下拉和按钮检查、停止、更新范围、纯本地重扫与近一个月的更新流。多选仅切换已加载并展开的章节，保留折叠项，列表回读同步已选下载资格且未提交项不被入队清掉。批量下载依赖队列串行回执精确归因，删除和取消确认按列表代次防操作旧行；批量写入收尾前保留多选，部分失败只重试未提交章节。
- manga_upcoming_page.dart 只展示未来两周预测。更新和预测日期按校园时区。
- manga_chapter_download.dart 供书架和详情共用未读批量下载，更新和详情每个列表单订阅，按章通知可见按钮。支持排队、暂停、继续、取消、重试和删除离线，与队列共用删除确认并明确包含外部下载。单章删除等待发布任务移除触发的回读，无对应通知时主动核对，删除抛错也通知书库。
- manga_browse_view.dart 用 PageView 保活图源、扩展与迁移。扩展多选时锁定正文和分栏条切换。重选浏览只回顶当前子栏。图源栏管理分组、置顶、最近使用、筛选和内容分级。无痕模式不记最近使用。
- 图源行固定保留操作槽，置顶、线路与测速及会话重试都在菜单里。标题不足五个汉字宽时「最新」也收进菜单。轻量按钮与行内延迟只读的人工决策见 _row 与 _status。
- 图源菜单返回时复核服务、活动分栏、当前路由、前台解锁和锁屏与扩展修订。会话仅在回读等待时沿用旧值，读取失败和移除图源时淘汰。
- 图源栏监听 extensionRevision，立即停止旧体检并清除脚本图源结果。操作中或离栏时的变更合并到下一次回读。分栏拖动遵循正文禁拖状态，见 manga_parts.dart。
- 体检重测期间上轮结果逐项让位，本轮结束或停止只保留已完成项。浏览和迁移入口保存图源偏好或切换线路时只清除对应图源的结果，取消批量菜单不清除。
- manga_route_sheet.dart 提供选线、测速、自动切换与切回。manga_catalog.dart 只在前台目录临时失败时尝试一次换线和重读。交互见 manga_route_sheet_test.dart。
- manga_server_editor.dart 按类型配置自托管实例，私有网络和首次连接须确认。manga_catalog.dart 管目录网格与列表、热门与最新切换、游标翻页、筛选和会话清除确认，与全局搜源共用目录下钻、封面及入架状态。两处仅打开筛选时读取动态定义，退场取消，缓存见 lib/gateway/CLAUDE.md。
- manga_downloads_page.dart 展示章节队列、页进度和配额，支持整队或单章暂停和继续、取消、重试、置顶、置底、逐项调序和清空终态。可设置离线配额、CBZ 和读后删除。
- 详情、单章按钮与队列按服务和 restoreRevision 隔离快照、订阅和操作，详情另核对书目编号。切换后旧确认失效，普通书库刷新不重置选择，离线删除经 beginOfflineDelete/endOfflineDelete 与首页下载监听合并刷新。锁屏或非前台路由退场后删除与首页读取异常只记脱敏日志。
- manga_ui.dart 只允许当前前台路由经用户确认打开独立无痕验证窗口。验证完成后将白名单域名会话写入安全存储并立即清理窗口，目录、搜源、详情和阅读器按原操作重试一次，不自动弹窗。
- manga_ui.dart 提供声明式偏好与筛选表单、内容分级、本机数据加载页、脱敏错误提示和封面组件。表单显示标签和提示，提交原值。布尔筛选可恢复不限并省略该键，偏好保留二态开关。
- manga_catalog.dart 翻页沿用已提交的关键词，保留输入草稿。目录和全局搜源共用入架标签，测宽及配色决定见 _LibraryBadge。manga_global_search_page.dart 在动态定义变空时撤下旧筛选结果，有关键词才重搜。
- manga_ui.dart 首帧复用在屏封面，旧封面先核对原图尺寸，备份中的远端缩略图不触发联网。MangaStableInsets 稳定漫画首页与详情页进出阅读器时的安全区。
- manga_ui.dart 的 mangaReloadGuard 在图源、扩展、MangaToolPage、分类与备份待审区回读时保留内容和滚动位置，阻止触摸和键盘操作旧数据。
- manga_ui.dart 的 MangaRemoteCover 优先书库封面，缺失时经工作区解析，换书与销毁时取消。目录和搜源各自只记最近的缩略图路径，数量上限见 _maxPaths，磁盘缓存和联网策略见 lib/gateway/CLAUDE.md。
- manga_library_view.dart 管分类、未收藏书目、表达式搜索、关键词搜源、当前筛选内随机选书与快捷续读。多选跨分类保留，批量下载未读、分配分类、改已读状态、移出或加入书架。
- manga_ui.dart 的 mangaSelectionActions 供书架、详情、更新和扩展共用。全选再点取消全选，取消或反选清空后退出，扩展例外见 selectionBar。
- 书架下拉按收藏来源决定更新或重扫，仅本机与仅限已下载只重扫本地。与更新栏共用 manga_ui.dart 的结果提示，见 manga_m4_ui_test.dart。
- manga_library_tiles.dart 绘制紧凑网格、宽松网格、带续读页码的列表、纯封面及批量选择标记，按方向选择列数，按偏好显示角标和续读按钮。六/七列高密度网格在单元内保留 48dp 续读触区与骑缝视觉圆，窄屏按 48dp 自动降列，封面按压高亮绘制于不透明封面上层。
- manga_library_view.dart、manga_updates_page.dart、manga_history_view.dart、manga_category_picker.dart 与 manga_chapter_download.dart 统一前台生命周期、PIN、路由与服务代次门禁；书架与详情多选底栏按宽自适应短标签，选择态顶栏前导区收窄至 48dp 而普通页保持 56dp。
- manga_library_settings.dart 提供书架与章节共用的筛选排序面板。书架的筛选、排序和显示在等高面板即时保存，清除筛选保留排序，设备级开关优先于已离线筛选。章节待应用后统一查询。
- manga_paged_list.dart 供书架、更新、历史及选书共用，按需分页并合并连续搜索，支持下拉刷新和按 projection 原地补取列表字段。onItemsChanged 通知顶栏可选范围，换范围等待或失败期间通过 mangaListGuard 阻止触摸、键盘、读屏与迟到确认操作旧行同时保留滚动位置。加载、错误和空态也接受纵向拖动。单组驻留上限见 _window。章节目录与公开书单通过 shrinkWrap 按内容收高。
- manga_category_picker.dart 供详情、目录与书架共用，支持原地新建分类，按默认入架分类自动分配或询问。确认时收藏和分类一起落库，取消不改收藏。
- manga_detail_page.dart 管书目、封面大图、收藏与分类、逐书追踪与分享、笔记退出确认、汉化组、章节滑动操作和区间多选。按需续载章节并回收远页，支持阅读、远端刷新、下载及自托管进度回写，头图可见时关闭云雾遮盖。
- manga_detail_page.dart 从阅读器返回时原地回读。_loadSeq 管详情，_deleteOpSeq 管删除结果，_committedOfflineRevision 只随有效快照推进。MangaChapterDownloads 包裹整页 body 并在首次读离线索引前建订阅，章节行与预览统一读取权威离线状态并响应到期读后删除广播。删除期间合并离线通知，收尾回读续读与驻留页，未覆盖的通知最多补读一次。
- 离线删除确认说明包含外部目录下载、保留阅读记录。整书和多选删除抛错后核对目标，索引移除不保证文件清理成功。核对失败暂停相关多选下载、删除和仅限已下载的续读，静默回读、手动刷新或队列通知成功后剔除已移除的目标，保留其余选择的排序位置和书签。删除写入不自动重试。
- manga_history_view.dart 按日期分组展示最近章节与页码，空态可导入本地漫画或接入图源。支持续读、搜索、单条删除按钮与长按删除（默认删本书全部历史，可取消勾选仅删本章回退）及全部清空，只有清空才删除阅读时长与热力图。
- manga_categories_page.dart 管用户分类的新建、重命名、排序和删除，保留系统默认分类。
- manga_import.dart 供书架空态、本地图源和导入页共用。确认面板原地显示导入进度，单选归档预填书名与章名，多选合并为一本，目录可按子目录分书，支持选已有本地书或导入图片。
- manga_backup_page.dart 管导入与备份、预检、确认恢复、导出范围、加密侧车校验与鸿蒙续读卡片入口。双入口见页首人工决策。分别展示外部副本结果和系统交付结果。待审项只读，可清除，不能应用或授权。
- 取图用完调用 discard，选文件和文件夹经 MangaService.filePicker，完成、取消或失败后仅回收本次选择的会话目录。桌面原件不清理。

# 阅读器 reader

- manga_reader_page.dart 协调生命周期、按键、亮度、常亮与单页操作，沉浸模式按工具栏切换系统栏。退场开始即归还 DisplayOrientationPort 的方向和系统栏租约，隐身保护独立保留到退场结束，鸿蒙等待系统确认后显示，防窥监听由 CampusPrivacyGuard 负责。退场进度保存异常仅提示仍在前台的调用页。
- manga_reader_controller.dart 管目录离线限制、跳章规则、当前章与相邻两章的预取和取消、进度提交、前台计时、阅读设置和分页自动翻页。邻章预读和切换按同一索引复验，失败保留原章。无痕跳过进度、历史和时长，退出归还会话后异步清理过期读图页。
- manga_reader_textures.dart 优先调度可见底图和细节瓦片，按速度和拖动预览预取，处理裁边、取消和句柄复用。并发和句柄上限见 _maxJobs、_maxPrefetchJobs 和 _maxOpenHandles，纹理按 MangaByteLruCache 记账。挂起和退出回收句柄与纹理。
- 临近章末仅预热下一章首页底图，计入现有预算。连续短页按同屏页数分摊底图预算。手动重试清除该页纹理、探图和裁边，强制重取在线页。
- manga_reader_viewport.dart 管边缘翻页、单手缩放、逐帧自动滚动、轻触暂停、工具栏收起、负亮度遮罩与墨水屏刷新。连续模式在画布首尾显示换章入口，分页保留过渡卡。读屏激活独立切换菜单。完读要核对末组实际显示，屏外预取不能触发。
- manga_reader_layout.dart 把双页、竖向折痕避让、拆页、旋转和缩放映射到原图坐标，计算可见瓦片、翻页前平移、连续短页补齐与失败占位，恢复位置并定位章节提示。
- 连续和双页阅读保留屏内读屏目标，自动滚动按实际可用平移、页组与过渡卡判断。连续换章先收回弹性位移。见 manga_reader_ui_test.dart。
- manga_reader_painter.dart 在整页底图上用细节瓦片替换相应区域，避免半透明像素重复合成。无底图时与视口共用 paintFallback 复用其他采样档的瓦片，按需应用灰阶、反色和颜色混合。
- manga_reader_overlay.dart 提供书名与章名、玻璃顶底栏、章节目录、进度拖动预览与预取、读屏逐页调整、阅读快捷操作，仅双页布局显示双页纠偏。按滑杆拇指行程补齐 48dp 触区。紧凑模式下快捷项过宽时横滚，余高不足时顶栏合并为可横滚的单行。
- manga_reader_settings_sheet.dart 区分本书与全局设置，滤镜预览隐藏工具栏。与全局阅读设置共用控件。方向菜单合并旧值的显示，见 mangaReaderOrientationChoice 的人工决策。

# 测试

- manga_ui_test.dart 覆盖门禁、五栏入口矩阵、单分类零占位、书架、详情、历史、分类、归档与目录导入、单页系统分享、临时副本回收、备份与清除数据。manga_navigation_test.dart 守护五栏滚动、拖动与读屏、浏览子栏切换与回顶、头图对比度。
- manga_ui_support.dart 提供漫画测试运行环境，协调本机文件操作和组件时钟。
- manga_browse_geometry_test.dart 检查四边命中、折叠最新、迟到菜单、重复体检行高、会话回读、无痕多选计数、参考源原名、待审多选与批次读屏进度。
- manga_plugin_icon_test.dart 用合成 PNG 检查主体边界、发丝线、缩放、去重、排队、淘汰、热缓存文件失效回退、换图与解码释放，另查原品牌边框。
- manga_more_view_test.dart 覆盖概览读屏与字号、长分类、公开书单和预计日历。manga_stats_ui_test.dart 核对热力图空态、月名、触区与逐日读屏。
- manga_migration_view_test.dart 守护回读与撤销、目标失败和正常空结果、长标题与字号。
- manga_trackers_layout_test.dart 核对追踪服务、搜索与编辑的长标题、空态与字号。
- manga_backup_delivery_test.dart 以本机目录验证系统交付异常、重名后暂存回收失败与另名副本的明文提醒，区分手动副本复验失败、清单登记异常和旧副本清理失败。
- manga_external_storage_ui_test.dart 覆盖存储位置搜索、各端入口、绑定后扫描和占用刷新、授权失效与恢复默认确认。
- manga_mihon_parity_ui_test.dart 守护工具页回读与旧数据交互限制、设置搜索与回读、备份保留份数、方向旧值与设置页签缩放、密码锁和 iOS 防截屏说明。manga_mihon_library_checks.dart 覆盖书架与图源目录，manga_mihon_reader_checks.dart 覆盖阅读器目录、拖动预取、缩放时底图像素、工具栏与系统栏联动、常亮、滤镜预览与连续换章。
- manga_m6_ui_test.dart 守护恢复码关闭确认、凭据沿用、同步冲突和本机模式、侧车摘要不匹配确认、书单预览与分享上限、追踪分组、宽屏双页与折痕避让。
- manga_m5_ui_test.dart 覆盖追踪授权与快照保护、绑定和推送确认、迁移记录、热力图点选、维护开关、外部副本披露与私有备份恢复和删除。
- manga_m4_ui_test.dart 覆盖仓库深链解锁与确认、验签预览与移除、首次引导、扩展筛选与批次回读、锁屏迟到确认与提示、简介与更新说明、详情修订失效、吊销待审、验证会话部分失败、体检失效、两处顶栏回读保护和多选返回。
- 同文件另测图源置顶、偏好与动态筛选、游标翻页、封面取消与路径复用、分组搜索和重试、迁移入口与撤销、更新下拉和多选、同日展开、日历、存储摘要与队列调序。
- manga_remote_ui_test.dart 覆盖桌面与历史离线续读不联网、实例同意与入架、目录与搜源封面及离线限制、搜源与详情验证、验证返回前台与会话清理、刷新章节、离线下载与删除、队列和配额交互、清除数据。
- manga_contrast_test.dart 核对目录与搜源的入架标签对比度、字体缩放和网格列宽。manga_route_sheet_test.dart 核对线路状态对比度、窄屏排版、选线与两处测速取消。
- manga_reader_controller_test.dart 检查底图调度、预热交接、预取和句柄上限、进度和无痕切换、请求取消、失败重试与退出清理。
- manga_reader_layout_test.dart 核对原图定位、旋转与镜像、双页顺序、拆页中缝、缩放边界、连续阅读首尾、短页铺满、失败页与页间位移、可见瓦片预算。
- manga_reader_hud_test.dart 用 Maple 字体验证阅读进度读屏、自动滚动门禁、三种滑杆的双向边缘点按和拖动、安全区变化时的端点和气泡显隐、标题硬换行、极矮窗口和双页快捷项触区、玻璃底文字对比度。裁切扫描见 text_fit_support.dart。
- manga_reader_ui_test.dart 覆盖阅读入口、离线目录切换、读屏菜单、退出保存失败、重试与验证按钮对比度、单手缩放、边缘翻页、末组完读、进度条、自动滚动与暂停、折叠屏双页绘制与纠偏、无痕、方向租约和生命周期。
- manga_detail_checks.dart 补充阅读器返回时按钮可用性、窄屏大字号、跨页缺章、筛选、已读文字对比度、吸顶书名、章节按压与多选边界、手势、标记此前已读与笔记保护。另测详情与队列复用编号、删除确认、部分失败、延后核对、通知合并、续读、锁屏及离页收尾。
- manga_library_checks.dart 检查共用列表的搜索防抖、分页、旧结果丢弃与批量下载。manga_shelf_detail_polish_test.dart 与 manga_shelf_feed_checks.dart 守护六/七列触区与按压高亮、真实多选底栏排版、详情离线双真相与到期读后删除、列表代次保护、更新下载回执归因与前台异步门禁。
- 框架注册和显隐规则见 toolbox_submodule_test.dart。三端备份排除见 legal_page_test.dart，鸿蒙导出白名单见 test_toolbox_files.mjs。
