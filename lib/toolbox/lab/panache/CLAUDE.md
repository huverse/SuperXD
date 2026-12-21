# lab/panache 手写文档

定位：百宝箱「实验室」的第一个测试性子模块（`id: lab.panache`，路由 `/toolbox/lab/panache`，开关 `toolbox.lab.panache` 默认开启并保留远程收回入口，人工决策见 `domain/feature_flags.dart` 与 `panache_service.dart`）。以 SuperXD 原生界面对接开发者自建（或用户自填的）Panache 独立 Rust HTTP 服务（`SXP-Simon/Panache`，AGPL-3.0-only），只做干净的 HTTP 客户端调用，不复制上游代码；不依赖教务、私信或应用账号，与 `lib/toolbox/lab/` 下其他实验子模块互不依赖。

# 文件职责

- panache_models.dart：手写文档模型与限额：正文上限 `panacheMaxTextChars`（100000）、预设上限 `panachePresetLimit`（20）、上传附件上限 `panacheMaxUploadBytes`（20MB）、结果上限 `panacheMaxResultBytes`（64MB）；纸样 `PanachePaperPreset`、纸张尺寸 `PanacheSizePreset`、英文手写字体 `PanacheLatinFont`、墨色 `panacheInkSwatches`、导出格式 `PanacheExportFormat`、参数 `PanacheSettings`（含按 Panache `Parameters::from_form` 序列化 `toFormFields`、笔画粗细/柔化/成品柔焦 0.1 步进量化、等宽/方格落字与客户端自动整理开关 `autoFormat`）、命名预设 `PanacheNamedPreset`、横线识别结果 `PanachePaperIdentification`、任务状态 `PanacheTaskState` 与失败分类 `PanacheException`。
- panache_text_prep.dart：独立原创的 Clean-room Markdown 与 LaTeX 数学公式预处理器 `preparePanacheText` / `convertLatexMath`：在客户端将 `$...$`、`$$...$$`、`\(...\)`、`\[...\]`、`\frac`、`\sqrt`、上下标、希腊字母、数学运算符与常见 Markdown 标题/列表/粗体/表格转为 Panache 引擎可排版的语法，同时原样保留 `---` 分页、`>>>` 右对齐、`\begin{circuitikz}`、内嵌图片与 `⟦...⟧` 节点。
- panache_vault.dart：服务地址与访问令牌：构建期 `--dart-define=SUPERXD_PANACHE_URL` 与 `--dart-define=SUPERXD_PANACHE_TOKEN`（不进公开仓库）经 `buildDefaultPanacheEndpoint` 解析默认服务；`parsePanacheOrigin` 校验公网仅认 HTTPS（支持自定义端口）、本机回环放行 HTTP、拒绝内网地址与路径/凭据；用户自定义服务器配置经 `SecurePanacheVault` 存入独立系统安全存储命名空间 `superxd_panache`（排除出云备份与换机迁移，iOS 仅本机钥匙串），测试用 `MemoryPanacheVault`。
- panache_store.dart：本机工作台状态 `PanacheWorkspaceState`（草稿、当前参数与最多 20 组命名预设）：`FilePanacheStore` 原子写入 `toolbox/panache_state.json`，坏文件当空状态；测试用 `MemoryPanacheStore`。
- panache_client.dart：Panache HTTP 客户端 `PanacheClient`：全部请求一律经共用内核 `domain/campus_http.dart`（`CampusHttp('panache')`）发出，带 `Authorization: Bearer` 与 `Origin` 头、显式超时与响应上限、取消中断与开发者请求日志（任务号脱敏为 `:id`，不记令牌与正文）；捕获 `TlsException` / `IOException` 等底层异常并对服务端错误文案剥离网址与 IP 后再交给界面；支持健康与版本检查、字体列表、文档提取（`/api/textfileprocess`）、纸张横线识别（`/api/imagefileprocess`）、提交生成与轮询取消（`/api/generate_handwriting` 及 `/task/{id}`）和结果解码（单页 PNG / 多页 JSON base64 / PDF / ZIP）。
- panache_service.dart：百宝箱服务实现 `PanacheService`（`serviceId = 'lab.panache'`、`consentVersion = 'panache-1'`）：组合 `PanacheVault`、`PanacheStore`、`PanacheClient` 与 `ChannelFilePublisher`；负责默认/自定义服务解析与验证保存（不向界面暴露内置默认服务地址）、渲染前按 `autoFormat` 预处理正文、预览与成品生成、经缓存目录与原生一次性导出 `publishExternal` 落盘 PNG / PDF / ZIP（用完即删临时文件）并支持打开；`clearData` 清除自定义令牌与本机草稿/预设，框架同步撤回同意记录，已导出文件保留。
- panache_page.dart：导入文档与字体先核对大小，鸿蒙读完清理选择器副本。原生工作台页 `PanachePage`：冷热路径首帧均挂载稳定表单骨架（正文与公式输入、`.txt`/`.md` 本机直读与 `.docx`/`.pdf`/`.rtf` 服务端提取、纸张模板与拍纸横线识别、预览范围分段、生成/导出/取消与预览结果卡），首次发请求前征得同意，草稿与参数节流落盘。
- panache_sheets.dart：底部弹层集合：首次使用授权说明 `showPanacheConsentSheet`、服务设置与校验保存 `showPanacheServerSheet`（内置默认服务只写「当前：内置默认服务」，绝不展示默认服务器地址或 IP）、排版参数与命名预设管理 `showPanacheStyleSheet`（滚动区 `ListTile` 均自带透明 `Material` 防溢出）。
- panache_preview_page.dart：鸿蒙只为当前页创建受 panacheMaxResultBytes 限制的 PNG 缓存副本，写完才注册分享，换页、过期写入和退出都清理。全屏缩放预览页 `PanachePreviewPage`（经 `CampusPageRoute` 推入）：`InteractiveViewer` 双指放大查看手写细节、多页翻页与直接导出 PNG / PDF / ZIP。

# 关键规则

- 授权与密钥：首次发起文档提取、横线识别或渲染前必须经 `ToolboxStore` 确认 `panache-1` 同意；默认服务地址与令牌只经构建参数注入，不进公开仓库、界面、日志或自动记忆；自定义服务令牌只进系统安全存储 `superxd_panache`。
- 限额与清理：草稿最多 100000 字、命名预设最多 20 组、单文件上传限 20MB、结果下载限 64MB；拍纸经 `runtime.pickImage` 读字节后必须 `discard()`，导出临时文件在 `finally` 中立即删除；「清除数据」清空本机状态、令牌并撤回同意，不动公共目录已导出文件。
- 许可隔离：仅通过公开 HTTP API 通信，严禁复制 Panache（AGPL-3.0）的任何源码或资产进本仓库。

# 测试

- panache_test.dart：来源地址校验、参数序列化、安全存储与工作台持久化、HTTP 客户端（含上传/识别/轮询/取消/多页解码/错误码映射）、服务导出与清理、以及工作台/首次同意/服务设置/参数预设弹层界面测试。
- toolbox_submodule_test.dart、legal_page_test.dart、project_structure_test.dart、code_conventions_test.dart。
