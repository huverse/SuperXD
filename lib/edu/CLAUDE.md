# edu 教务协议与页面解析

定位：实现教务适配端口，内置青果负责 HTTP 协议、登录加密和页面解析，只依赖 domain，不访问数据库，也不感知账号。出错时直接抛异常（KingoCallException、FormatException、TimeoutException 或网络异常），由 gateway 层统一转成 GatewayResult。

# 文件职责

- script_adapter.dart：脚本实现 EduAdapter，会话快照、能力检查、错误映射、跨全来源 Cookie 与长 session 值的文案掩码及方法调用；跨主版本需重登时报 SESSION_EXPIRED（[人工决策] 在 requiresLogin 拦截处）。
- script_data.dart：脚本协议结果逐类校验，只接收明确空结果与有效数据，学期 id 对应本机键，作息 dayPart 允许空串；成绩的 termId 用于归属核对，termName 用于展示。

- script_runtime.dart：worker 复用但每方法新引擎、取槽时登记教务优先等待，取消只中断本次租约。监督墙钟、协作取消收尾宽限与原生终结器守护的名额回收；HTTP 在持有适配的 isolate 执行，同步能力在 worker 执行。
- script_bootstrap.dart：脚本入口、能力检查与动态执行加固，宿主桥留在闭包内。

- script_http.dart：脚本的受限 HTTP 出口（$school 去基础路径、按路径段匹配，[人工决策] 在 matchesEduPathPrefix）、请求预算、取消、跨方法的多路径共用滑动窗口配额（多项命中同时记账）与按来源的 Cookie（引号内逗号不切分）；请求记录由 CampusHttp 在持有适配的 isolate 发出。
- script_host.dart：每方法的同步 HTML 句柄、编码、密码学（RSA 模数限制 512–4096 位且指数不超过模数位长）及 session 能力，不直接联网。
- edu_plugin_package.dart：ZIP 文件清单、路径、压缩方式、解压上限与 UTF-8 校验，读包后返回清单与脚本。

- kingo_adapter.dart：内置青果实现 EduAdapter 与 EduEvaluationAdapter（按学校配置 supportsEvaluation 开放教学评价），转换协议结果、保管会话快照与青果学期语义，不增加请求或解析 isolate。
- builtin_schools.dart：内置学校地址、名称、UA、查询配额、supportsEvaluation 与作息标题配置。
- kingo_evaluation.dart（kingo_client.dart 的 part）：青果 S902 提交教学评价表网络协议（轮次、DataTable 课程列表、单门评价表与非幂等 save.action 暂存/正式提交），复用 KingoClient 的 10 秒 6 次滑动限流窗口、同源检查与操作级 EduCancelToken，按 dispatched 精确区分 confirmed/rejected/uncertain/notRun，并拦截直接 HTTP 406 限流。
- parse_evaluation.dart：S902 tableId 分支判定、轮次/课程（jxpj 反转义）/单门指标与问卷表单解析、保序多值表单构建（buildEvaluationSubmitFields / encodeOrderedForm）与保存回执解析。
- edu_adapters.dart：按账号绑定创建适配；缺失或版本不兼容时返回只允许本地恢复的不可用适配（经 knownSchools 保留本机存着的校名）。create 可接学校 id；已绑定账号按学校 id、适配 id 和版本匹配，未知学校不回退默认。

- kingo_password.dart：KingoClient 的统一认证、受限跳转、强制与主动改密。统一认证 Cookie 按路径只留在内存，青果独立保管，会话快照只含青果数据。改密验证码只展示学校图片，用户手填。kingo_password_test.dart 用合成响应核对两条路径、改密规则、签名与隔离。
- kingo_client.dart：HTTP 客户端 KingoClient。
  - 教务地址与请求参数来自 SchoolProfile，kingoBase 是兼容工具的默认入口。统一设置请求头，维护 cookie 罐（jar、pageSession）。
  - 每次请求 25 秒超时，另有 10 秒无进展超时（idleTimeout：连不上、没回应、响应体中途停住都算）；只允许与 base 同源的地址，不跟随重定向。
  - 会话失效的判定：重定向到登录页，或页面内容提示重新登录。非 2xx 响应报 UPSTREAM_HTTP。
  - 教务限流：几秒内连续约 10 次数据查询（课表、成绩数据页）后，会跳转 406 页（“请求太过频繁”）。
    - 数据查询按滑动窗口排队，任意 10 秒内最多 6 次（dataQuota、dataWindow）；其他页面不排队。成绩走导出接口，实测不限流、不排队（[人工决策] 在 dataQuota 上方）。
    - 排队中的请求可被 cancelRequests 立即打断。
    - 仍跳到 406 页时报 RATE_LIMITED，不自动重试。
  - cancelRequests 作废在途请求，取消后迟到的响应不得改写 cookie；dispose 之后拒绝发起请求。
  - 一个会话里只取一次：成绩查询页给的入学年级（fetchGradeForm）、作息查询前要打开的公开课表页；重新登录与 dispose 时清掉。
  - 请求经共用内核 domain/campus_http.dart 发：超时管到读完响应体，到点或 cancelRequests 都中断连接。成绩取页面「导出」用的导出接口 xscj.stuckcj_data_exp.jsp（与数据页同一份成绩 HTML，数据页对部分校外来源回 0 字节正文），导出回空正文才退回数据页 xscj.stuckcj_data.jsp（原因见 _grades 上方注释）；成绩响应按块读取，上限 4MB（读法经内核的 collect 保持原样）；其余页面上限 pageLimit（4MB），超了按格式错误报、保留本地数据。接口实测与可用的其他教务接口见自动记忆 edu-interface-map（不进仓库）。
  - 解码：content-type 或页面前 1000 字节声明 GB 系字符集时用 GBK，否则用 UTF-8；UTF-8 解码失败时回退 GBK。
  - 课表、作息与成绩页的解析（建整棵 DOM）放在后台 isolate 里（_offMain，Isolate.run），不占主线程的帧；进出只有页面字符串与纯数据结果，解析抛的 FormatException 原样带回。
  - 登录流程：
    1. 配置统一认证的学校先走 HTTPS 单点登录，未提供表单、服务不可用或账号密码错误时回退青果直连。锁定时停止。直连先获取登录页会话。
    2. 直连按脚本标记获取临时盐，再取临时 DES 密钥和时间戳。缺标记或空盐用经典签名。
    3. 需要验证码时拉取验证码图片。
    4. 教务要求先改密时保留暂态，改密完成后才交付身份和学期。
  - 取数：个人信息、学期列表（含公开页标注的当前学期；学期下拉要登录着的会话，回「凭证已失效」按会话失效抛出，11-18 修）、课表、成绩表单、有效成绩与原始成绩两份、作息。
- kingo_codec.dart：登录加密与签名。登录参数先经 DES 加密，再转码并做 Base64；签名按协议选择经典或加盐 MD5，另含统一认证 RSA 分块与两种改密编码；另提供课表查询参数用的 Base64。
- kingo_des.dart：移植自教务前端的 DES 实现。strEnc 用于登录，strDec 只在测试中使用。
- login_rules.dart：登录与页面结果判定。
  - explainLogin 把教务状态码和提示映射为 LoginFailure（带 GatewayCode）。
  - explainPage 识别页面里的会话失效。
  - 另含验证码判定与提示文案，以及登录明文的拼装 buildLoginPlain；固定向量 server/test/vectors/kingo_login_v1.json 钉住登录参数（contract_test.dart 守护；11-15 以前服务端代登录教务时两边共用，服务端那份已删）。
- parse_terms.dart：把学期下拉列表的 JSON 解析为 ParsedTerm（学年 xn、学期 xq、名称）。
- parse_schedule.dart：
  - 把课表页 HTML 解析为 ParsedSchedule。
  - 辅助函数：expandWeeks 展开周次表达式与单双周；parseMeetings 解析上课时段文本。
  - 解析失败抛 ScheduleParseException。
- parse_grades.dart：按列名解析成绩页 HTML，包括有效成绩、原始成绩、分类汇总和抬头信息；buildGradeBody 拼装查询表单。
- parse_bells.dart：把作息页 HTML 解析为节次、时段（上午、下午、晚上）和起止时间；起止两格都空的节次（学校没填，如 2022-2023 学年第一学期第 8 节）跳过、不进结果，其余照常。页面标题按学校配置匹配。

# 关键规则

- ScriptAdapter 经组合根注入的同意检查在交给脚本凭据或执行查询前生效；主版本变更要求重新登录并报 SESSION_EXPIRED，供网关按记住账号自动重登一次。

- 只有明确语义才算空：
  - 课表：只有明确的无课提示才视为空。权限、维护等错误不得生成空版本去覆盖本地课表。
  - 成绩：只有明确的无成绩语义才写入空缓存。未知、维护、权限或被截断的页面，不得清空已同步的成绩。
  - 作息：页面必须含作息标题；缺少时间数据时，只有“未设置作息时间”才算空。
- 课表的课程门数按唯一课程代码核对。同一课程可能拆成多个教学班，全部保留。
- 解析失败时抛 FormatException，或抛带 UPSTREAM_FORMAT 的 KingoCallException。网关据此报错，保留已有缓存。
- 日志不写原始 HTML、链接、cookie 或凭据。
- 学校与协议分开：内置默认配置保持原来源；配置变化不重写已有账号的身份键。
- 性能观察项：成绩响应分块累加，没有真机 profile 证据前不要改。

# 测试

- manga_qjs_arbiter_test.dart 验证并发漫画分步脚本让位教务与旧槽中断隔离。

- edu_runner_test.dart：运行器复用 ScriptAdapter 的合成青果全能力、请求差异、输出契约与预算。

- kingo_adapter_contract_test.dart：通过 MockClient 与合成页面验证适配登录、验证码、学期、课表、作息、成绩、失效、限流及请求配置与次数。

- 修改解析规则时先在这些测试里加合成样本：contract_test.dart、kingo_client_response_test.dart、sync_boundary_regression_test.dart、grades_test.dart。
- 真实页面只在授权环境下用 tool/verify_edu.dart、tool/verify_grades.dart 手动核对，样本不入库。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/edu
- 本目录的标记位于课表空页判定、多教学班保留、成绩空缓存判定、数据查询配额与脚本跨主版本按会话失效处理五处。

- 脚本测试：edu_plugin_manifest_test.dart、edu_plugin_package_test.dart、edu_script_http_test.dart、edu_script_runtime_test.dart、edu_script_host_test.dart、edu_script_crypto_test.dart、edu_script_adapter_test.dart、edu_script_pacing_test.dart、edu_script_kingo_test.dart、edu_script_limits_test.dart、edu_script_data_test.dart。

- 脚本资源：每运行时堆64MiB、连续2秒、累计5秒、方法前台60秒（后台取剩余时限），每方法32请求/32次HTML/16MiB解析，单响应/桥/结果4MiB。节点句柄按DOM去重、方法结束清理；Cookie和session仅随会话快照，退出清理；开发者日志正文仅在内存保留200条/插件，campusLog 只记录操作和级别。
