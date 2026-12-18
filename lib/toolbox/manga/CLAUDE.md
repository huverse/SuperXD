# manga 漫画

- 百宝箱独立入口 /toolbox/manga，无需教务登录。toolbox.manga 默认关闭，首页和路由共用门禁。登记见上层 toolbox_catalog.dart，存储与备份规则见 lib/local/CLAUDE.md。
- 通过 ToolboxRuntime 注入的工厂访问 MangaWorkspacePort，只处理本机内容。备份里的远端图源、追踪记录只供迁移，不联网、不加载外部插件。

# 文件职责

- manga_service.dart 管工作区打开、刷新、关闭与清除数据。导出经 publishExternal 发布 .tachibk，发布结束清理缓存副本，清除数据不动已导出的文件。
- manga_page.dart 是书架、历史与管理的入口，提供搜索、导入和更多操作。
- manga_ui.dart 提供通用弹层、脱敏错误提示和本机封面组件，备份中的远端缩略图不触发联网。
- manga_library_view.dart 管分类、未收藏书目和表达式搜索。多选可批量分配分类、改已读状态、移出或加入书架。
- manga_library_tiles.dart 绘制紧凑网格、舒适网格、列表、纯封面及批量选择标记。
- manga_library_settings.dart 管布局、排序和三态筛选弹层，应用后由书架保存偏好。
- manga_paged_list.dart 供书架与历史共用，按滚动进度加载，合并连续搜索，详情更新后刷新已加载条目并保留滚动位置。单组驻留上限见 _window。
- manga_category_picker.dart 供详情与书架共用，支持三态分类分配。
- manga_detail_page.dart 展示封面、元数据与章节，管理收藏、分类、笔记、汉化组和阅读标记。点章节只预览信息和页名摘要，完整阅读器留待后续接入。
- manga_history_view.dart 取每本书最近一章按日期分组。支持搜索、单章或按书重置与全部清空，只有清空才删除阅读时长。
- manga_categories_page.dart 管用户分类的新建、重命名、排序和删除，保留系统默认分类。
- manga_backup_page.dart 管本地扫描、归档与图片导入、备份预检、确认恢复、结果摘要和导出范围。待审项只读，可清除，不能应用或授权。
- 取图用完调用 discard，选文件用完清理移动端临时副本。鸿蒙只经 discardOhosSelectorCopy 删除选择器缓存副本。

# 测试

- manga_ui_test.dart 覆盖入口和路由门禁、书架、详情、历史、分类、备份与清除数据。
- manga_detail_checks.dart 补充窄屏大字号、跨页缺章、筛选、标记此前已读和笔记失败重试。manga_library_checks.dart 检查共用列表的搜索防抖、分页和旧结果丢弃。
- 框架注册和显隐规则见 toolbox_submodule_test.dart。三端备份排除见 legal_page_test.dart，鸿蒙导出白名单见 test_toolbox_files.mjs。
