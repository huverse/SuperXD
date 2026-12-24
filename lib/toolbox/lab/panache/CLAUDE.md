# lab/panache 手写文档

定位：百宝箱「实验室」的第一个测试性子模块（`id: lab.panache`，路由 `/toolbox/lab/panache`，开关 `toolbox.lab.panache` 默认开启并保留远程收回入口，人工决策见 `domain/feature_flags.dart` 与 `panache_service.dart`）。以 SuperXD 原生界面对接开发者自建（或用户自填的）Panache 独立 Rust HTTP 服务（`SXP-Simon/Panache`，AGPL-3.0-only），只做干净的 HTTP 客户端调用，不复制上游代码；不依赖教务、私信或应用账号，与 `lib/toolbox/lab/` 下其他实验子模块互不依赖。

# 文件职责

- panache_models.dart：手写文档模型与限额：正文上限 `panacheMaxTextChars`（100000）、预设上限 `panachePresetLimit`（20）、上传附件上限 `panacheMaxUploadBytes`（20MB）、结果上限 `panacheMaxResultBytes`（64MB）；纸样 `PanachePaperPreset`、纸张尺寸 `PanacheSizePreset`、英文手写字体 `PanacheLatinFont`、墨色 `panacheInkSwatches`、导出格式 `PanacheExportFormat`、参数 `PanacheSettings`（含按 Panache `Parameters::from_form` 序列化 `toFormFields`、笔画粗细/柔化/成品柔焦 0.1 步进量化、等宽/方格落字与客户端自动整理开关 `autoFormat`）、命名预设 `PanacheNamedPreset`、横线识别结果 `PanachePaperIdentification`、任务状态 `PanacheTaskState` 与失败分类 `PanacheException`。
- panache_text_prep.dart：独立原创的 Clean-room Markdown 与 LaTeX 数学公式预处理器 `preparePanacheText` / `convertLatexMath`：在客户端将 `$...$`、`$$...$$`、`\(...\)`、`\[...\]`、`\frac`、`\sqrt`、上下标、希腊字母、数学运算符与常见 Markdown 标题/列表/粗体/表格转为 Panache 引擎可排版的语法，同时原样保留 `---` 分页、`>>>` 右对齐、`\begin{circuitikz}`、内嵌图片与 `⟦...⟧` 节点。
- panache_vault.dart 的 parsePanacheOrigin 接受 HTTP 与 HTTPS、自选端口、内网和回环地址，拒绝路径、查询、片段与内嵌凭据。默认服务见 buildDefaultPanacheEndpoint，自定义配置用 SecurePanacheVault。
- panache_store.dart：本机工作台状态 `PanacheWorkspaceState`（草稿、当前参数与最多 20 组命名预设）：`FilePanacheStore` 原子写入 `toolbox/panache_state.json`，坏文件当空状态；测试用 `MemoryPanacheStore`。
- panache_client.dart 通过 CampusHttp 对接健康检查、字体、文档提取、横线识别、生成、轮询、取消和结果下载。请求有超时与响应上限，不跟随重定向，任务号脱敏。界面只展示 HTTP 状态码和已知错误码对应的本机文案。
- panache_service.dart 的 PanacheService 管服务设置、排版预处理、预览和导出。自定义令牌去首尾空白后须非空，验证通过才保存。服务标识与人工决策见类头。
- panache_page.dart 工作台配置后预取字体，用户直接发起识别、预览和导出。TXT 与 Markdown 在本机导入，DOCX、PDF 与 RTF 经服务提取。文档与字体先核对大小，鸿蒙读完清理选择器副本。
- panache_sheets.dart 提供服务设置和排版预设，删除预设保留确认。内置默认服务不展示地址与令牌。协议、主机或端口变更时清除预填的旧令牌。验证中关闭弹层会中断请求并跳过保存。
- panache_preview_page.dart：鸿蒙只为当前页创建受 panacheMaxResultBytes 限制的 PNG 缓存副本，写完才注册分享，换页、过期写入和退出都清理。全屏缩放预览页 `PanachePreviewPage`（经 `CampusPageRoute` 推入）：`InteractiveViewer` 双指放大查看手写细节、多页翻页与直接导出 PNG / PDF / ZIP。

# 关键规则

- 沿用首次启动同意，手写文档不再单独授权。默认服务地址与令牌只由 SUPERXD_PANACHE_URL 和 SUPERXD_PANACHE_TOKEN 注入，不进仓库、界面、日志或记忆。自定义令牌只进系统安全存储 superxd_panache，排除备份与迁移，iOS 仅本机可用。
- 草稿、预设、附件和结果上限见 panache_models.dart。拍纸读完调用 discard()，导出后清理临时文件。清除数据只清本机状态与令牌，保留公共目录已导出文件。
- 许可隔离：仅通过公开 HTTP API 通信，严禁复制 Panache（AGPL-3.0）的任何源码或资产进本仓库。

# 测试

- panache_test.dart 覆盖来源校验、短令牌、拒绝跳转、参数序列化、凭据与工作台持久化、请求与错误脱敏、导出与清理、首次直接生成、服务设置和预设弹层。
- toolbox_submodule_test.dart、legal_page_test.dart、project_structure_test.dart、code_conventions_test.dart。
