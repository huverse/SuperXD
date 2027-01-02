# leave 学习通请假

定位：百宝箱里的一个独立工具，迁移自 Continue-Qiu/Leave，提供超星 OA 请假/销假提交与本地模拟请假页面。不依赖学习通签到模块（同层隔离），不读取教务凭据或 cookie。框架契约见上一级 lib/toolbox/CLAUDE.md。

# 文件职责

- leave_models.dart：请假/销假草稿、账号信息、设置、提交记录（最多 30 条）与错误码；含 LeaveLocalChaoxingSession 会话快照、LeaveAutoFillStatus/LeaveAutoFillResult 三级降级结果与 LeaveSimulationProfile 8 项学籍基础信息映射及本地缓存编解码；defaultLeaveSchedule 按北京时间计算默认周五 12:00 至周日 18:00 时间区间。
- leave_crypto.dart：超星 OA cookie/userinfo 与关联字段查询的 AES-128-ECB 加解密、formIdValueData 的 zlib+XOR102+Base64 编码，以及学习通密码登录 AES-128-CBC 加密。
- leave_vault.dart：系统安全存储命名空间 superxd_leave，存放 OA Cookie 与可选记住的手机号（排除出安卓、iOS、鸿蒙云备份与设备迁移）；测试用内存实现 MemoryLeaveVault。
- leave_store.dart：本机默认表单、上次成功获取的 8 项学籍缓存 cachedProfile 与提交记录存储在 toolbox/leave_state.json（原子写回，最多保留 30 条）；测试用 MemoryLeaveStore。
- leave_client.dart：全程经 CampusHttp 发送请求（显式超时 25 秒、上限 2MB），封装密码/密文密码登录（逐跳手动跟随 chaoxing.com 重定向累积 Set-Cookie）、用户信息解密（fetchUserInfo 支持多跳预热与 apply.html 预热）、云盘照片上传与元数据查询、请假表单提交、销假表单提交（含关联请假编号查询）与日志脱敏 secretsMode。
- leave_service.dart：实现 ToolboxService（serviceId 为 chaoxing_leave），统一管理安全存储、本机记录（含 cachedProfile）、HTTP 客户端与清除数据。
- leave_web_login_page.dart：内嵌 WebView 登录超星 OA 并读取 document.cookie（带 EagerGestureRecognizer）。
- leave_simulation_page.dart：内联加载 assets/leave_simulation/ 下的纯本地模拟请假页面（HTML/CSS/JS，不调用真实提交接口），无应用顶栏全屏全局展示，支持图片选择；底部栏常驻「一键填充」按钮，经 LeaveAutoFill JS 通道按三级降级填充 8 项学籍与辅导员基础信息（严格排除照片、签名、宿舍号、个人/辅导员头像及请假选项与时间），未登录点击弹出共享引导弹窗 showLeaveLoginRequiredDialog。
- leave_page.dart：百宝箱工具主页面，顶部主推模拟请假页面卡片（由 toolbox_catalog.dart 注入只读学习通会话探测，常驻「一键填充进入」按钮并实现三级降级与登录引导，复用 _tryFetchOaProfile 与 showLeaveLoginRequiredDialog），下方提供账号登录/粘贴 Cookie/网页登录、请假与销假分段表单、照片上传、二次确认提交与提交记录。

# 关键规则

- 凭据与隐私：Cookie 与可选手机号只进系统安全存储 superxd_leave，不写日志；开启 secretsMode 后提交日志隐藏个人资料、签名、审批 ID 与响应详情。
- 模拟请假资源位于 assets/leave_simulation/，仅本地浏览器存储，不发起真实请假提交请求。
- 同层隔离：不导入 lib/toolbox/chaoxing/ 或其他百宝箱工具目录；外部请求统一经 CampusHttp。

# 测试

- 单元测试见 test/leave_test.dart（加解密与编码往返、默认时间边界、MockClient 请假/销假全链路、密码登录与上传、多跳重定向 Cookie 累积、缓存持久化与脱敏、资源白名单断言）。
- 组件测试见 test/leave_widget_test.dart（顶部模拟卡片与常驻按钮、三级未登录登录引导、学习通会话探测与 Cookie 校验、请假/销假切换与共享登录弹窗）。
