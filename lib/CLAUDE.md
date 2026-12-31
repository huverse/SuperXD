# 动漫模式组合根

- 全局分层与路由门禁见仓库根 CLAUDE.md。各目录的文件清单和关键约束见最近的模块索引。
- app_shell.dart 随自建百宝箱创建与释放 EndpointRouteHub，联网偏好变化和恢复前台使旧读数失效。app_anime_binding.dart 绑定线路与验签图标端口，目录缺图标摘要时不向界面提供远程地址。
- app_shell.dart 在监听就绪后按用途分流原生冷启动链接，漫画与动漫分别检查灰度和前台条件。追番卡片点击和通知经 cinema.anime 入口进入。
- app_anime_widgets.dart 的 AnimeWidgetLifecycle 等应用账号加载后复核灰度，退号、换号或失权即撤卡并作废在途发布，失败时恢复前台补撤。点名截止时刻随快照交给鸿蒙。见 anime_widget_publisher_test.dart。
- app_anime_binding.dart 只对鸿蒙提供卡片发布与管理端口。无痕时清空桌面摘要，清除全部数据与页面退出并发时也须撤卡和撤排程。
- app_anime_binding.dart 将检索刷新传给目录客户端，绑定独立的 Bangumi 测速和海报端口，按当前权限过滤图片。保留目录来源、分集和关系身份，详情和 hydrateMissingSubjects 补齐占位资料。见 anime_browse_binding_test.dart、anime_catalog_binding_test.dart。
- app_anime_binding.dart 分开处理追踪层级和远端覆盖确认，WebDAV 绑定提供待审规则与旧追番跳过数量。
- app_anime_player.dart 只给鸿蒙动漫模式接原生纹理播放，普通影院沿用原内核。投屏、外播和离线导出分别绑定当前媒体和已完成任务。
- app_anime_player.dart 按清单编号或唯一名称匹配测速线路，保留原测量时间，按线路体检和回放结果择优，续播保留来源、分季和剪辑信息，首帧就绪后复核授权再认领条目。弹幕匹配与在线附属见 anime_dandan_binding_test.dart、anime_sources_binding_test.dart。
- 恢复下载经 downloadsReady 等待对账，recoverDownload 按原条目摘要与线路重新授权。仅手动恢复且只取直连，见 anime_app_ports.dart。
- app_services.dart 的 AnimeMaintenanceBinding 连接提醒偏好与统一调度器。main.dart 注入校园课表、联网和灰度，app_background_sync.dart 处理通知权限、前后台交接和偏好代次。
- anime_native_ecosystem_test.dart 覆盖真实媒体租约、投屏脱敏、同库导入与邀请、清除时撤卡与撤排程、深链分流和软链拒绝。调度与抢占另见 anime_background_sync_test.dart。
