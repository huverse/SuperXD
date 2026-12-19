# manga 漫画

- 百宝箱独立入口 /toolbox/manga，无需教务登录。toolbox.manga 默认关闭，首页和路由共用门禁。登记见上层 toolbox_catalog.dart，存储与备份规则见 lib/local/CLAUDE.md。
- 通过 ToolboxRuntime 注入的工厂访问 MangaWorkspacePort。自托管访问、签名扩展和下载见 lib/gateway/CLAUDE.md。恢复备份不会授予图源或追踪访问权，不自动联网或加载插件。

# 文件职责

- manga_service.dart 管工作区打开、统一图源同步、下载通知、关闭与清除数据。系统备份与私有备份共用确认和副本回收。导出经 publishExternal 发布 .tachibk、加密侧车或单页图片，发布结束清理缓存副本，清除数据不动已导出的文件。
- manga_page.dart 保留书架、历史与管理三段。图源、下载、搜源与更新也可从管理页进入。鸿蒙桌面卡片经 resumeReading 续读最近的非隐身章节。
- manga_service.dart 的 MangaOAuthInbox 限时暂存最多 16 条去重的回调，仅在前台、已同意协议并放行漫画时消费。manga_trackers_page.dart 订阅对应授权结果，保留手动输入。
- manga_trackers_page.dart 管追踪授权、逐书绑定、拉取、编辑推送及本机解绑。授权页入场前关闭恢复快照，退场后解除。支持范围见 manga_tracker_models.dart。
- manga_sync_page.dart 管 WebDAV 设置、私网、弱校验兼容和自动同步同意、一次性恢复码、密钥指纹与版本冲突处理。进入前通过 manga_ui.dart 的 pushMangaPrivate 停用恢复快照，退出后解除。
- manga_share_sheet.dart 通过工作区生成公开书单，预览、蓝牙、好友和鸿蒙分享使用同一卡片。数量和字节上限见 domain 的 share_card.dart。收到书单后只显示文字，点书名下的搜源按钮才查询。
- manga_stats_page.dart 绘制按校园日历分组的阅读热力图，点选或读屏可查看单日详情。日统计见 lib/local/CLAUDE.md。
- manga_maintenance_page.dart 管维护开关、间隔、保留份数、立即运行与停止、私有备份预检和删除。恢复确认复用 manga_backup_page.dart。
- manga_extensions_page.dart 管签名仓库、启停扩展、升级权限差异、回退和图源偏好。编辑偏好前停用恢复快照，弹层退场后恢复。
- manga_global_search_page.dart 按所选图源分组展示搜索结果，单源可重试，变更范围或离页取消查询。进入详情和阅读器时不改收藏。
- manga_migration_page.dart 供详情页按书名查找目标、核对章号和置信度，用户确认后才迁移，结果页可撤销。
- manga_updates_page.dart 管前台更新、离页与后台取消、分类排除和按校园时区分组的预计更新日历。与扩展管理共用内容分级。
- manga_remote_sources_page.dart 管实例配置、测试、首次连接同意与私有网络授权，与全局搜源共用目录下钻、详情、入架与在线阅读。
- manga_downloads_page.dart 展示章节队列、页进度和配额，支持暂停、继续、取消、重试、调序和清空终态。可设置离线配额、CBZ 和读后删除。
- manga_ui.dart 只允许当前前台路由经用户确认打开独立无痕验证窗口。验证完成后将白名单域名会话写入安全存储并立即清理窗口，目录、搜源、详情和阅读器按原操作重试一次，不自动弹窗。
- manga_ui.dart 提供声明式偏好与筛选表单、内容分级、本机数据加载页、脱敏错误提示和封面组件。旧封面先核对原图尺寸，备份中的远端缩略图不触发联网。
- manga_library_view.dart 管分类、未收藏书目和表达式搜索。多选可批量分配分类、改已读状态、移出或加入书架。
- manga_library_tiles.dart 绘制紧凑网格、舒适网格、列表、纯封面及批量选择标记。
- manga_library_settings.dart 管布局、排序和三态筛选弹层，应用后由书架保存偏好。
- manga_paged_list.dart 供书架与历史共用，按滚动进度加载，合并连续搜索，详情更新后刷新已加载条目并保留滚动位置。单组驻留上限见 _window。
- manga_category_picker.dart 供详情与书架共用，支持三态分类分配。
- manga_detail_page.dart 管书目、分类、笔记、汉化组和阅读标记。提供阅读与章节信息预览、远端刷新、单章与未读章节下载、删除离线、自托管进度回写与鸿蒙单本书分享。
- manga_history_view.dart 取每本书最近一章按日期分组。支持续读、搜索、单章或按书重置与全部清空，只有清空才删除阅读时长与热力图。
- manga_categories_page.dart 管用户分类的新建、重命名、排序和删除，保留系统默认分类。
- manga_backup_page.dart 管本地扫描、归档与图片导入、备份预检、确认恢复、结果摘要、导出范围、加密侧车校验与鸿蒙续读卡片入口。待审项只读，可清除，不能应用或授权。
- 取图用完调用 discard，选文件用完清理移动端临时副本。鸿蒙只经 discardOhosSelectorCopy 删除选择器缓存副本。

# 阅读器 reader

- manga_reader_page.dart 协调生命周期、按键、亮度与常亮。方向和系统栏只经 DisplayOrientationPort 租用，离页释放。隐身时同步申请安卓防截屏，鸿蒙交给 CampusPrivacyGuard。
- manga_reader_controller.dart 管当前章与相邻两章的预取和取消、进度提交、前台计时、阅读设置和自动滚动。隐身跳过进度、历史和时长，退出释放会话资源。
- manga_reader_textures.dart 管页面句柄、裁边采样、瓦片解码与上传、预取和取消。纹理按 MangaByteLruCache 的字节上限记账，淘汰和关页时释放。
- manga_reader_viewport.dart 统一分页与连续阅读的手势、翻页、滚动和章节过渡，叠加负亮度遮罩与墨水屏刷新。
- manga_reader_layout.dart 把双页、竖向折痕避让、拆页、旋转和缩放映射到原图坐标，计算可见瓦片与恢复位置。
- manga_reader_painter.dart 绘制可见瓦片的核心区域，按需应用灰阶、反色和颜色混合。
- manga_reader_overlay.dart 提供玻璃顶底栏、进度拖动预览和阅读快捷操作。
- manga_reader_settings_sheet.dart 提供模式、通用、滤镜与显示设置。

# 测试

- manga_ui_test.dart 覆盖入口和路由门禁、书架、详情、历史、分类、备份与清除数据。
- manga_m6_ui_test.dart 守护同步冲突和本机模式、侧车摘要不匹配确认、书单预览与分享上限、追踪分组、宽屏双页与折痕避让。
- manga_m5_ui_test.dart 覆盖追踪授权与快照保护、绑定和推送确认、迁移记录、热力图点选、维护开关与私有备份恢复和删除。
- manga_m4_ui_test.dart 覆盖首页与详情导航、扩展授权与偏好、分组搜索和重试、低置信确认和撤销、更新进度和日历。
- manga_remote_ui_test.dart 覆盖实例同意与入架、验证返回前台、刷新章节、离线下载与删除、队列和配额交互、清除数据。
- manga_reader_controller_test.dart 检查章节预取、进度和隐身切换、请求取消、失败重试与退出清理。
- manga_reader_layout_test.dart 核对原图定位、旋转与镜像、双页顺序、拆页中缝和大画幅可见瓦片预算。
- manga_reader_ui_test.dart 覆盖两处阅读入口、模式与手势、进度条、自动滚动、折叠屏双页绘制、隐身、方向租约和生命周期。
- manga_detail_checks.dart 补充窄屏大字号、跨页缺章、筛选、标记此前已读和笔记失败重试。manga_library_checks.dart 检查共用列表的搜索防抖、分页和旧结果丢弃。
- 框架注册和显隐规则见 toolbox_submodule_test.dart。三端备份排除见 legal_page_test.dart，鸿蒙导出白名单见 test_toolbox_files.mjs。
