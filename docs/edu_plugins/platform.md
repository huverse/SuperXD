# SuperXD 教务插件平台规范 v0（草案）

- 日期：2026-12-02
- 本文是教务适配的公开规范起点，接口与安全要求的变更通过 PR 审核。
- 标「草案」的章节在对应阶段开工前定稿，定稿前不要按草案写死代码。

## 1. 目标与非目标

目标：
1. 教务对接从「写死一所学校」变成可选择：用户选学校；同一教务系统的学校只靠配置复用；新教务系统由开发者写 JS 插件，签名后下载启用，不用改应用代码、不用等发版。
2. 一份公开的接口标准，包括清单、数据契约、宿主能力、错误码、上限，以及开发与投稿流程。
3. 现有青果实现成为第一个内置适配，行为一点不变；现有跨模块不变量与带 [人工决策] 的规则对所有适配一律生效，由宿主强制。

第一版不做：
- 选课、评教等任何写操作。
- 网页登录方式。
- 考试安排、调课。
- 宿主代填密码。
- 自建开发者网站。
- 官方写正方、强智等其他系统的适配（没有测试账号）。

以上都在契约里留扩展位。

## 2. 已定决定

[人工决策-2026-12-02 13:24:50] 已确认的产品与架构决定：
2. 插件形态分三档：内置（Dart）、配置型（只有数据）、脚本型（JS 在沙箱里跑）。
3. 投稿与发布：
   - 新建独立的公开适配仓库，开发者提 PR，CI 自动检查。
   - 维护者合并后，流水线签名并传到中转与镜像。
   - 新建仓库前要用户确认名字。
4. 第一批范围：框架、青果迁移和青果 JS 参考插件全部做完（P0 到 P5）；官方只保证青果。
5. 青果代码里带人工决策的通用规则（第 7 节列表）仍然有效，搬到通用层后推广到所有教务适配，规则内容不变。

[人工决策-2026-12-02 16:28:17] 看过 P0 报告后用户选定：
6. 淘汰 flutter_js。flutter_qjs_next 与 dart_qjs 各做一个最小修补版，用同一套探针重测，再定引擎；这一轮叫 P0.5，与 P1 同时进行。
7. 开发者本机运行器「只装 Dart、不装 Flutter 就能用」是加分项，不是硬条件。选定的引擎做不到时，运行器用 flutter test 跑。

第一版默认约定：
- 账号身份键不变，仍是教务来源 URL 加学号；学校与适配只作为账号属性。老用户零迁移，同一学校换适配不丢数据。
- 第一版只做「账号密码加验证码」登录。
- 插件只读：清单的网络用途只有 auth 与 query。
- 插件目录与下载登记为新的联网服务。「仅本机」时用户手动安装照常，仅本机时停止后台刷新与自动更新。
- 插件签名用新的独立钥匙，只能签教务插件这一类内容，P4 私钥保存在维护者本机，P5 再移入适配仓库受保护环境；离线备用钥照旧受信。
- 适配仓库默认 GPL-3.0；每个插件在清单写许可，只认与 GPL-3.0 兼容的几种。

## 3. 术语

- 教务系统 system：一类协议，如 kingo（青果）、zf（正方）、qz（强智）、urp、eams（树维）、jinzhi（金智）、chaoxing_academic。
- 适配 adapter：某个 system 的协议实现。分内置（Dart）与脚本插件（JS）两种。
- 学校配置 school profile：某所学校用哪个适配，以及地址、名字、编码、作息、限流节奏等参数。只有数据。
- 插件包 plugin：可下载的签名包，类型是 script（JS 适配，可附带学校配置）。
- 宿主 host：应用本身，给脚本提供受限能力，并强制全部规则。

## 4. 总体架构

依赖方向沿用现有分层（test/project_structure_test.dart 守护），新增内容按层放：
- domain：
  - EduAdapter 端口与协议层数据类型。
  - SchoolProfile、插件清单与目录的类型。
  - 目录来源端口（device 实现）、插件存储端口（local 实现）。
  - 新错误码先在 gateway_code.dart 登记。
- edu：
  - 内置青果适配 KingoAdapter，由现有 KingoClient、编解码与解析改造而来。
  - 脚本适配 ScriptAdapter 与沙箱运行时（P3）。
  - 适配注册表：按 adapterId 找实现。
- gateway：
  - 通用 EduCampusGateway（由 KingoCampusGateway 改造），持有一个 EduAdapter，负责本地库、同步规则、成绩核对与错误码映射。
  - AccountGateway 按账号绑定的学校配置造适配，会话恢复、切换锁与代次逻辑不变。
- local：
  - 账号索引加学校与适配绑定。
  - 已装插件记录与包文件；插件状态存储，每账号每插件一份、有上限。
- device：签名目录与插件包的下载与验签（P4，新签名域 SXD1-eduplugin）。
- application：EduPlugins 编排目录刷新、安装、更新、回滚、卸载、兼容检查；学校注册表合并内置、已装、自填三种来源（P2）。
- page、theme 与 router、app_shell：
  - 学校选择、插件中心、详情与授权说明、开发者调试页。
  - 只依赖 application 与 domain 暴露的接口。
- server：两条只读接口，读发布目录里的签名目录与插件包，同 cinema.json 与安装包的做法（P4）。
- 适配仓库（独立仓库）：插件源码、合成样本、CI 检查、签名发布流水线（P5，与 P4 衔接）。

页面面向的 CampusGateway、AccountAccess 及其视图类型在 P1 不改，所以 P1 没有任何界面变化。

## 5. 三档适配与学校配置

SchoolProfile（P1 定型，P2 加来源）：
- id：发出后不改。
- name、aliases。
- adapterId：比如 builtin.kingo 或某个脚本插件 id。
- origin：教务来源 URL，同时就是账号身份的 source。
- options：适配要的参数。青果至少有 userAgent、pacing（数据查询配额与窗口）、作息页标题里的校名或标题匹配规则、学期写法。
- 来源：内置、插件、用户自填。

规则：
- 「山东现代学院」变成内置的一份学校配置，绑定 builtin.kingo。kingoBase、作息正则里的校名、kingo_campus_gateway 与 grades 里按 xq 拼学期名的写法，都改成从配置或适配里来。
- 同一 system 的其他学校，只要协议版本相同，加一份配置就能用。用户自填地址生成本机配置（P2），只能选内置或已装的适配。
- 青果特有的东西留在青果适配里：数据查询限流排队、成绩走导出接口、DES 登录、会话失效页面特征。它们作为青果适配的实现细节，原有 [人工决策] 注释跟着搬过去。

## 6. EduAdapter 端口（P1 定稿）

要求：
1. 只表达「和教务说话」这一层：登录（开始、提交验证码、刷新验证码）、核对会话或取身份、学期列表、课表、作息、成绩。每项是能力位，不支持的返回 UNSUPPORTED。
2. 输入输出都是纯数据，不碰本地库、不碰账号；出错抛带适配错误码的异常（第 12 节），由网关统一映射。
3. 会话状态（cookie 等）由适配导出为可序列化的会话快照，网关照现在的 cookieJson 一样存进账号库，恢复时交回适配。不同适配的快照格式由适配自己定，网关不解析。
4. 学期：
   - 适配返回不透明、长期稳定的学期 id 与显示名。
   - 青果账号已有数据的 TermRef.key（xn-xq）必须不变，不重写旧库。
   - 页面里按 xq 判断的地方（grades_page.dart:559）在 P2 改成用学期显示名，P1 不动页面。
5. 成绩：
   - 适配给出抬头（学号与学期名）、课程列表、可选的第二份原始成绩、教务给的合计行，以及「明确为空」标记。
   - 抬头核对与空页规则在网关里做，对所有适配一样。
   - 青果按学年学期正则核对学期名的那段，变成适配提供的「这页的学期是不是查询的那个」判定。
6. 课表与作息必须显式标「明确为空」；没有这个标记的空结果按格式错误处理、保留本地数据。
7. 不能为了抽象给青果多加一次 isolate 往返或请求；解析照旧在后台 isolate 里做。

## 7. 通用网关规则（由 KingoCampusGateway 搬来，对所有适配生效）

下面每条原有 [人工决策] 注释保留原时间戳，搬到新位置后再加一行：[人工决策-2026-12-02 13:24:50] 用户确认仍有效，从青果推广到所有教务适配。

- 课表只有明确无课才算空，权限、维护等错误不得生成空版本（原 parse_schedule.dart:124）。判定细节留在青果解析里；网关层要求所有适配显式标空。
- 同课程多教学班全部保留，门数按唯一课程代码核对（原 parse_schedule.dart:158）。
- 成绩只有明确无成绩语义才写空缓存（原 parse_grades.dart:168）。
- 成绩空页无抬头：两份都明确为空，并重新核对会话身份才接收；已有非空缓存绝不自动清空（原 kingo_campus_gateway.dart:206）。
- 只展示教务给的合计，不自行推算（原 kingo_campus_gateway.dart:215）。
- 作息来源只引用原始缓存（原 kingo_campus_gateway.dart:299）。
- 成绩同步与其他教务网络请求互斥（SYNC_BUSY）；限流时报 RATE_LIMITED 并停止本轮。
- 以下几条留在账号层，原样不动：
  - 启动不等教务（account_gateway.dart:69）。
  - 记住账号原地重新开启（account_gateway.dart:149）。
  - 来源加学号归属独立库（account_store.dart:110）。
  - 会话失效只自动恢复一次并重放；恢复时连不上只报原错误。
  - 自动同步期间不丢本机会话。

## 8. 账号与学校绑定

- 身份键不变，是 source 加 loginId 的哈希。
- 账号索引加学校配置 id 与适配 id、适配版本。旧行为空，意思是内置默认学校。
- 迁移要可重复执行，有测试覆盖从现有索引库升级。
- 换适配（比如内置青果换成青果 JS 版，或插件升级）不换身份、不丢数据，只改绑定。
- 适配不可用（插件被卸载、被下架、版本不兼容）时：
  - 账号照常能看本机数据。
  - 同步报新错误码 ADAPTER_UNAVAILABLE，页面提示去插件中心。
  - 不清账号、不转登录页。
- 后台自动同步（无界面引擎）要能按绑定造出同一个适配，包括脚本插件。

## 9. 脚本插件：包与清单 v1（P3 定稿）

插件包：
- 扩展名 .sxdedu，zip 格式，只认存储与 deflate 两种压缩。
- 里面只有 manifest.json 与 index.js（kind 为 script 时必须有），可另带 LICENSE；不许有目录、链接、重名、绝对路径或「..」。
- 上限：包 1MiB；解压后合计 2MiB；index.js 1MiB（UTF-8）；manifest.json 64KiB。
- 学校列表写在清单的 schools 里，不另带 schools.json。
- 文件哈希不写进清单：P4 的签名目录记整个包的 SHA-256；开发者模式装的本机包没有签名，标「未审核」。

清单 manifest.json（UTF-8 JSON）：
- 宿主按 apiVersion 严格解析：不认识的字段、类型不对、超出上限，整个包拒收，并写明是哪个字段。加字段要升 apiVersion。
- 身份与版本：
  - id：小写反向域名，^[a-z][a-z0-9]*(\.[a-z][a-z0-9-]*){1,4}$，最长 64，不许以 builtin. 开头。发出后不改；它同时是学校配置里的 adapterId。
  - name：1–40 字。description：最多 200 字。
  - version：MAJOR.MINOR.PATCH，不带预发布后缀；同一 id 同一版本，内容不许变。
  - apiVersion：1。
  - kind：script。配置型学校直接写进目录。
  - minAppBuild：整数，低于它的应用不装。
- 协议：
  - system：[a-z0-9_]{2,32}，比如 kingo、zf、qz、urp、eams、jinzhi。
  - systemName：给用户看的名字，1–20 字，比如「青果教务」。
  - capabilities：从 password、captcha、profile、terms、schedule、bells、grades 里选（同 domain 的 EduCapability），password、profile、terms 必须有。
- 学校：
  - schools：0–500 项。每项：
    - id：[a-z0-9-]{1,40}；宿主拼成「插件 id:学校 id」作学校配置 id。
    - name：1–40 字。
    - aliases：最多 10 个，各 1–40 字。
    - origin：http 或 https 的来源，规范化同 normalizeEduOrigin。
    - options：字符串到字符串，最多 32 项，各 200 字以内，原样交给脚本。
  - customAddress：布尔，为真时用户可以按这个教务系统自己添加学校（同内置青果）。
  - addressExample：给添加页的地址示例。
- 网络：
  - network：1–32 项，每项 origin、pathPrefix（以 / 开头）、methods（GET、POST 的子集）、purposes（auth、query 的子集）。
  - origin 只许写精确的来源，或写 $school，表示「当前学校的 origin」（清单里的学校和用户自填的学校都用它）。不许通配。
  - 请求放行要同时满足四条：来源与某项精确相等，路径以它的 pathPrefix 开头，方法在 methods 里，用途在 purposes 里。
  - pacing：0–16 项，每项是一份共用的配额：
    - pathPrefixes：1–8 个，各以 / 开头。请求路径（不含查询串）以其中任何一个开头，就算这份配额的一次，不分方法。
    - max（1–100）、windowMs（1000–600000）：任意 windowMs 内，这份配额最多放行 max 次，超了宿主排队等。
    - 一个请求同时落在几项里，要每一项都放行才发出，发出时每一项各记一次。
    - 排队记录在宿主的适配实例上，跨方法保留（同内置青果一个客户端一份），不随每次方法的新运行时清掉。
    - 排队等待的时间算进这次方法的总时长；cancelRequests 立即打断排队，被打断的不再发出。
    - 例：青果的课表数据页与成绩数据页共用「任意 10 秒最多 6 次」，写成一项，pathPrefixes 列两条路径；成绩导出接口与其他页面不写进去，不排队。
  - userAgent：可选，最多 300 字；没写用宿主默认。
  - charset：可选，auto（默认）、utf-8、gbk，是响应默认的解码方式。
  - readCookies：可选，0–8 个 cookie 名，各 [A-Za-z0-9_.-]{1,64}。只有写在这里的，脚本才能用 sxd.cookies.get 读（第 11 节），审核时逐个看用途。
- 元数据：
  - license：只认第 2 节第 15 条的名单，用 SPDX 写法。
  - repository：https 地址。
  - maintainers：1–5 项，每项 name（公开的昵称或组织名，不写实名）与可选的 contact（https 地址或邮箱）。
  - verified：可选，最多 200 字。作者自述验证过的学校与功能，只展示，不授权。
  - changelog：可选，最多 500 字。

## 10. 数据契约 v1（P3 定稿；与 domain 的 EduAdapter 数据类型一一对上）

通用：
- 脚本返回纯 JSON 数据：对象、数组、字符串、有限数字、布尔、null。宿主按下面的形状逐项校验。
- 不合格的结果整个作废，按 PAGE_CHANGED（UPSTREAM_FORMAT）处理、保留本地数据，日志写明是哪个字段。
- 文本先去掉首尾空白再校验长度；没写的可选字段当作空。

学期 {id, name, year, yearName?, order?}：
- id 写成「学年段-学期段」，两段各 [0-9A-Za-z_]{1,16}，比如 2025-0；year 必须等于 id 的学年段。
- 宿主直接拿 id 当本机库的学期键（TermRef 的 xn 与 xq），所以同一个学期的 id 永远不能变。青果 JS 版用 xn-xq，和内置青果一致，换适配不丢数据。
- name：1–40 字，比如「2025-2026学年第一学期」。yearName：可选，学年的显示名。
- order：可选整数，越大越新；没写就按列表顺序。
- 列表最多 100 项。

login({account, password, captcha}) 返回下面两种之一，失败一律抛 sxd.fail（第 11 节）：
- {status: 'ok', loginId, name?, terms?, currentTermId?}：loginId 不能为空，宿主拿它和之后的抬头核对。
- {status: 'captcha', captcha: {imageBase64, contentType, prompt?, hint?}}：图片最大 512KiB；contentType 只认 image/png、image/jpeg、image/gif、image/bmp。

refreshCaptcha() → captcha，格式同上。

profile() → {loginId, name?, currentTermId?}：宿主恢复会话、核对身份时用。

terms() → {terms: [学期], currentTermId?}。

schedule({term}) → {empty, courses, termName?, student?}，term 是 {id, name, year}：
- courses 每项 {code, name, sectionId, credit?, teacher?, meetings}。
- meetings 每项：
  - weekday：1–7。
  - periodStart、periodEnd：1–30，start 不大于 end。
  - place：可选。
  - weeks：1–53 的整数数组，不重复。
  - parity：可选，all、odd、even，默认 all。
- 无课必须写 empty: true，且 courses 为空；empty 为假而 courses 为空，按格式错误处理。
- student：可选 {loginId?, name?, className?}；写了 loginId，宿主就核对。
- 上限照 domain 的 validateSchedule：500 门、每门 100 个时段、各文本 200 字。

grades({term}) → {effective: 成绩页, original?: 成绩页}。成绩页是 {empty, header, courses, summaries?}：
- header {loginId?, termId?, termName?, name?, className?}：
  - termId 是脚本自己判断「这一页是哪个学期」的结果。宿主只在 termId 等于请求的学期 id 时接收；没写或不一样，都当抬头不符、保留本地成绩（第 7 节）。
  - 写了 loginId 就核对。
- courses 每项 {code, name, credit?, score?, earnedCredit?, gradePoint?, usualScore?, midtermScore?, finalScore?, skillScore?, totalScore?, attributes?}：
  - 分数类字段是字符串或数字，原样展示。
  - attributes 是字符串到字符串，最多 20 项。
- summaries 每项 {category, earnedCredit?, gpa?, averageScore?, weightedAverage?}：只放教务页面上给的合计，不许脚本自己算（第 7 节）。
- 上限同 domain/grades.dart：每页 1000 条、单个文本 2000 字、整次结果 4MiB。

bells({term}) → {empty, periods, message?, termName?}：
- periods 每项：
  - period：1–30。
  - dayPart：morning、afternoon、evening；宿主按它补显示名（上午、下午、晚上）。
  - start、end：HH:mm，start 早于 end。
- 无作息必须写 empty: true。
- message：给用户看的一句说明，最多 60 字。

会话：
- cookie 由宿主按来源保管；脚本另可用 sxd.session 存少量字符串（第 11 节）。两者一起存成账号的会话快照，退出登录即清。
- 同一主版本内，新版本必须能读旧版本存的会话。主版本变了，宿主丢掉旧会话、要用户重新登录；账号与本机数据不动，绑定改成新版本。

## 11. 宿主能力 v1（P3 定稿；脚本里能用的全部东西）

入口：
- index.js 按普通脚本求值（不是模块），求值时必须恰好调用一次 defineAdapter(adapter)。
- adapter 按能力提供方法：
  - password 对应 login。
  - captcha 对应 refreshCaptcha。
  - profile、terms、schedule、grades、bells 各对应同名方法。
- 清单声明的能力必须有对应方法，没声明的不许有。方法可以是 async。
- 脚本里能用的只有 ECMAScript 本身加全局对象 sxd：没有 console、定时器、fetch、TextEncoder、模块加载，也没有 eval 与 Function 构造。

sxd.school：只读的 {id, name, origin, options}，是当前学校。

sxd.http.request(options) → Promise<response>：
- options：
  - url：绝对地址，或以 / 开头、相对当前学校的 origin。
  - method：GET、POST。
  - purpose：auth、query。
  - headers：可选；不许写 Cookie、Host、Content-Length、Transfer-Encoding、Connection。
  - body：可选。字符串，或 {form: {键: 值}, charset?}，由宿主按编码拼表单。
  - charset：auto、utf-8、gbk，覆盖清单的设置。
  - responseType：text 或 base64，默认 text。
  - timeoutMs：可选，只能比 25000 小。maxBytes：可选，只能比 4MiB 小。
- response：{status, url, headers, location?, text 或 base64}。headers 的键是小写，不含 set-cookie；location 只在 3xx 时有，已解析成绝对地址。
- 宿主不自动跟随重定向；要跟就自己再请求 location，每一跳照样核对 network、照样计数。
- 宿主负责：
  - network 核对、pacing 排队、cookie、User-Agent。
  - 超时：整体 25 秒，10 秒没有进展。响应上限。取消。
  - 按 charset 解码：auto 同青果，声明了 GB 系用 GBK，否则 UTF-8，UTF-8 解不开回退 GBK。
  - 开发者模式下经 campusRequestLog 记录。
- 非 2xx 照样返回，由脚本判断。网络失败、超时由宿主直接结束这次方法，报 NETWORK_FAILED、NETWORK_TIMEOUT。

sxd.html.parse(text) → 节点：
- 节点的方法：
  - select(css) → 节点数组；selectOne(css) → 节点或 null。
  - text()：去掉首尾空白、合并连续空白。
  - attr(name) → 字符串或 null。
  - tag。
  - children() → 节点数组。
- 节点只是句柄，解析在宿主侧做，方法结束就作废。

sxd.encoding（字节一律用 base64 字符串过桥）：
- encode(text, charset) → base64；decode(base64, charset) → text；charset 取 utf-8、gbk。
- toHex(base64)；fromHex(hex) → base64。
- urlEncode(text, charset)。

sxd.crypto（输入输出的字节都是 base64，摘要可选 hex）：
- md5、sha1、sha256(base64, {output: 'hex' | 'base64'})；hmacSha256(keyBase64, dataBase64)。
- cipher({algorithm, mode, padding, key, iv?, data, decrypt?}) → base64：
  - algorithm：des、3des、aes。
  - mode：ecb、cbc。
  - padding：pkcs7、zero、none。
- rsaEncrypt({modulusHex, exponentHex} 或 {publicKeyPem}, dataBase64) → base64，PKCS#1 v1.5。
  - 大数运算放在宿主做。脚本里不要自己算 BigInt：宿主打断不了，兜底会让这次方法失败。

sxd.session：
- get(key)、set(key, value)、delete(key)、clear()。
- 键 1–64 字，值是字符串，合计 64KiB。
- 存进会话快照，退出登录即清。不许存密码，审核时查。

sxd.cookies.get(name) → 字符串或 null（只读）：
- name 必须写在清单的 readCookies 里，否则算脚本出错。
- 读的是宿主替当前学校的 origin 保管的那一份 cookie，也就是宿主发往 sxd.school.origin 时会带上的值；清单 network 里的其他来源一律读不到。
- 按名字取：同名的以最近一次 Set-Cookie 为准；已过期或被删掉的返回 null；值原样返回，不解码。HttpOnly 不影响读取，它防的是网页里的脚本，插件是审核过的宿主侧代码。
- 不能写、不能删。cookie 值不许写进 sxd.log、sxd.session 与 sxd.fail 的文案。
- 为什么能给：脚本本来就能带着这些 cookie 请求学校，能连的地址又只有清单里审核过的那几个，所以读到值并不多开出口。青果登录在页面没有 _ssessionid 时要拿 JSESSIONID 拼加密表单（lib/edu/kingo_client.dart 的 login），没有这一项就做不到和内置青果一致。

sxd.log(level, message)：
- level 取 debug、info、warn。
- 只在开发者模式下记，经 campusLog 掩码，每条最多 500 字。
- 不许写页面原文、cookie、密码。

sxd.fail(code, message) → 一个错误对象，用 throw sxd.fail(...) 抛出：
- code 只能是第 12 节表里的适配错误码。
- message 可以给用户看：1–60 字、单行；空着或超长时，宿主用这个码的标准文案。
- 抛出别的东西（普通 Error、字符串等）一律算脚本出错：对外报 ADAPTER_FAILED，日志记 SCRIPT_ERROR。

预算（P3 的起点；用青果 JS 版实测后可以调，调了写回本节）：
- JS 堆：每个运行时 64MiB。
- 执行时间：单段连续执行 2 秒；一次方法累计执行 5 秒，不含等网络。
- 一次方法的总时长：前台 60 秒；后台不超过这一轮同步剩下的时间，到点同 cancelRequests，立即放弃。
- 一次方法最多 32 个请求，每一跳重定向都算。
- 单个响应、单次过桥的数据、一次方法的结果：各 4MiB。
- 一次方法里 html.parse 最多 32 次，解析的文本合计 16MiB。
- 全局只有一个活动脚本。一次方法用一个新的运行时，结束即销毁，不跨方法、不跨账号复用；方法之间靠会话快照接上。

超限的处理：
- 引擎能打断的（普通死循环、正则回溯、堆超限），当场中断。
- 引擎打断不了的（大数运算），由监督方兜底：脚本跑在单独的 worker isolate 里，监督方按墙钟到点就放弃这个 worker，下次另起。
- 被放弃、还没退出的 worker 同时最多 1 个；已经有 1 个时，不再起新脚本，直接报 ADAPTER_FAILED，等它退出（第 2 节第 10 条）。
- 以上对外一律报 ADAPTER_FAILED，日志记内部原因 RESOURCE_LIMIT；页面只认登记过的网关码。

## 12. 错误码

脚本适配和插件只能用下面这一组，宿主映射到 gateway_code.dart：

[人工决策-2026-12-02 16:57:16] 内置青果保留已发布的细分登录错误（包括密码错误次数、短信验证、账号状态与登录失败），由统一映射保留原有界面行为；这组兼容错误不向脚本适配开放。

| 适配错误码 | 映射到 |
| --- | --- |
| INVALID_CREDENTIALS | PASSWORD_WRONG |
| ACCOUNT_LOCKED | ACCOUNT_LOCKED |
| CAPTCHA_REQUIRED、CAPTCHA_WRONG | CAPTCHA_REQUIRED |
| SESSION_EXPIRED | SESSION_EXPIRED |
| RATE_LIMITED | RATE_LIMITED |
| PAGE_CHANGED | UPSTREAM_FORMAT |
| NOT_AVAILABLE（维护、未开放） | SERVER_UNAVAILABLE |
| UNSUPPORTED | 新登记 ADAPTER_UNSUPPORTED |

宿主自己产生的错误：
- 网络失败：NETWORK_FAILED。
- 超时：NETWORK_TIMEOUT。
- HTTP 非 2xx：UPSTREAM_HTTP。
- 资源超限、脚本崩溃：新登记 ADAPTER_FAILED。RESOURCE_LIMIT、SCRIPT_ERROR 这类细分原因只进日志与开发者模式，不作为网关码。
- 适配不可用：新登记 ADAPTER_UNAVAILABLE。

新码先登记再用，测试里保留字面量。

- 脚本插件尚未获得用户同意：ADAPTER_CONSENT_REQUIRED。

## 13. 安全模型

1. 只装签名目录里列出、SHA-256 对得上的包。签名信封沿用 lib/device/signed_content.dart，新增内容类型 eduPlugin（域前缀 SXD1-eduplugin），钥匙见第 2 节默认。
2. 网络范围是主要防线：插件就算拿到明文密码，也只能发往清单里、审核时逐条核对过的学校地址。
3. 第一次用某个脚本插件登录前，宿主说明「账号和密码会交给这个插件、它能连哪些地址、能读哪些 cookie、由谁维护、是否审核过」，用户同意后才继续；插件更新使地址或 cookie 变多时，重新征得同意。宿主在 application 层强制（第 14 节），界面绕不过去。内置适配的学校不弹（第 2 节 P4 定稿那几条）。
4. 开发者模式可以装本机未签名插件：标「未审核」，不自动更新，关掉开发者模式就停用。
5. 插件状态排除出云备份与设备迁移；教务密码仍只在系统安全存储（不变量 7）。
6. 卸载时删包文件与插件状态；本机课表、成绩不删。
7. 运行时不是完整沙箱，对外也不能这么说。威胁模型是：代码经过审核和签名，运行时只是多层防护。原因是 JS 引擎和应用在同一个进程里，isolate 不是操作系统级的隔离，引擎本身的内存漏洞仍可能影响应用。具体防护（P0 后定）：
   - 堆上限、中断回调，以及第 11 节的监督 isolate 墙钟兜底。
   - 不装任何默认的网络、定时器与 Web 接口（几个候选包默认会装 fetch），唯一的外网出口是 campus_http。
   - 启动时删掉 eval，并锁住各类函数原型的 constructor（P0 实测只删全局名字挡不住）。
   - 只加载插件源码，不加载任何字节码。
   - 审核规则禁止 eval、new Function，以及从网络取代码来执行。
8. 引擎版本固定、能复现，并跟踪上游安全公告。上游修了影响我们的漏洞，就在下一个版本跟进。P0 已发现的问题，P3 开工前要在所选引擎上修掉或有兜底：
   - next 内置 QuickJS 的 BigInt 中断绕过（上游 #546）与捕获变量计数（上游 #589 修复没进发布包）。
   - dart_qjs 内置 quickjs-ng 0.15.0 落在已公开的释放后使用漏洞范围，0.16.0 修复。

## 14. 分发 v1（P4 定稿；适配仓库与流水线在 P5）

### 14.1 目录

- 签名：
  - 新内容类型 eduPlugin，域前缀 SXD1-eduplugin 加换行，信封与验签沿用 lib/device/signed_content.dart。
  - 受信的只有新的教务插件钥（只签 eduPlugin）与离线备用钥；发版钥、信件钥签了也不认。
- 载荷是 UTF-8 JSON，严格解析：不认识的字段、类型不对、超出上限，整份拒收，日志写明是哪个字段。载荷最多 1MiB。字段：
  - format：1。
  - version：正整数，每次发布加一。客户端只换成更大的，等于本机的当作没变，小于的丢掉。
  - publishedAt：UTC 的 ISO 字符串，只用来展示与排查。
  - plugins：0–200 项，一项是某个插件的某个版本：
    - id、version、apiVersion、minAppBuild、name、systemName、description：同包内清单的字段与规则（第 9 节）。
    - file：发布目录里的文件名，^[a-z0-9][a-z0-9._-]{0,99}\.sxdedu$。
    - size：字节数，不超过 1MiB（第 9 节的包上限）。
    - sha256：整个包的 SHA-256，64 位小写十六进制。
    - maintainers：名字列表，同清单的 maintainers[].name。
    - withdrawn：可选，为真表示这个版本下架。
    - 同一 id 最多一项没下架的（就是当前版本），下架的版本可以另列，用来停用已装的。同一 id 同一 version 只能出现一次。
  - schools：0–3000 项：
    - id：发出后不改。脚本插件的学校写「插件 id:学校 id」，必须是那个插件当前版本清单里的学校（同第 9 节的拼法）；绑定内置适配的配置型学校写「catalog:学校 id」。学校 id 都是 [a-z0-9-]{1,40}。
    - name、aliases：同清单。
    - initials：可选，拼音首字母，[a-z]{1,40}，由发布工具生成，给搜索用。
    - adapterId：内置适配的 id（如 builtin.kingo），或本目录里某个插件的 id。
    - origin：同 normalizeEduOrigin，发出后不改。
    - options：同清单（字符串到字符串，最多 32 项）。青果配置可用 userAgent、bellsSchoolName（非空且无控制字符）、dataQuota（1–100）、dataWindowMs（1000–600000）。整数用无前导零的十进制字符串；未列出的键拒收。
- 脚本插件学校以包内清单为准：目录里的那几项只是索引，给没装插件时显示「需要下载」。发布工具保证两边一致。

### 14.2 中转

只读、免签名、不带标识，做法同电影院规则包与安装包，放在现有的 v1/app 下：
- GET /v1/app/edu/catalog：原样返回发布目录 edu/catalog.json（就是签名信封）。带 ETag，客户端带 If-None-Match，没变回 304（同灰度配置）。服务端只核外形与大小，不解析内容。
- GET /v1/app/edu/plugins/:file：从发布目录 edu/plugins/ 下发 .sxdedu。文件名白名单同 14.1 的 file；用 sendFile，支持 Range 与条件请求（同 files/:name）。
- 限流、文件上限与同时下载上限写进 server/src/common/relay_limits.ts，附原因。目录文件按载荷 1MiB 加信封与 base64 定上限；插件包 1MiB，超了当放错文件拒绝。
- 发布目录换文件即生效。

### 14.3 来源与镜像（[人工决策-2026-12-03 20:46:23]，第 2 节第 16 条）

- 客户端有一张来源表，每项是目录地址与插件包地址的拼法。P4 只有中转一项。
- 依次尝试：连不上、超时、非 2xx、超大、验签失败，才换下一个；验签失败的来源这一轮不再用。
- 镜像不受信：目录本机验签、包本机核哈希。P5 适配仓库建好后加 GitHub（地址另行确认）。

### 14.4 客户端

- 目录：
  - 本机只留一份，设备级文件，验签通过才落盘。
  - 应用可以内置一份签名目录快照（assets）：本机没有目录，或内置的 version 更大时用它，首次使用与离线照常。真实快照等第一次上架内容时再放，P4 先把机制与测试做好。
  - 刷新时机：同意协议与政策之后，前台每个校园日一次（同自动检查更新）；打开选择学校页与插件中心时，距上次超过一小时也刷新。
  - 登记新联网服务（插件目录与下载）。联网策略不许时不刷新；「仅本机」时不在后台刷新、不自动更新，用户在界面上点的下载照常（第 2 节已定）。
- 安装：
  - 只装目录里列出、没下架、minAppBuild 与 apiVersion 满足的版本。
  - 下载后先核大小与 SHA-256，再按第 9 节读包；包内清单的 id 与 version 必须和目录项一样。
  - 每个插件留当前与上一个版本两份。签名插件最多 20 个。安装时记下哈希，每次读取都核对，对不上就丢弃、按没装处理。
  - 签名发布的与开发者模式本机装的，同一 id 只能有一种：另一种已在时拒绝并写明原因。
  - 下载可以取消；中途的临时文件，失败、取消或完成都删掉。
- 授权说明与同意（第 13 节第 3 条）：
  - 只对脚本插件（签名发布的与本机装的都要）。
  - 用插件学校登录前，application 层核对同意记录；没同意返回 ADAPTER_CONSENT_REQUIRED，界面据此弹授权说明（能连的地址逐条、能读的 cookie、维护者、审核状态），同意后重试。切换账号同样核对。
  - 同意记录是设备级，按插件 id 记下同意时「能连的地址加 cookie 名」的集合；之后的版本是这个集合的子集就不再问。卸载插件即删。
  - 会话失效后的自动重登与后台自动同步，只用已同意的版本，不弹窗。
- 更新（[人工决策-2026-12-03 20:46:23]，第 2 节第 17 条）：
  - 刷新目录后，有更高版本就在后台下载、验签放好。
  - 能连的地址与 cookie 名是已同意集合的子集：直接换上，上一版本保留。
  - 超出了：继续用旧版本，新版本标「待同意」；用户在插件中心或下次用它登录时同意后再换。
  - 等待用户决定时保存候选的权限与哈希，保留当前与上一个包。同意时重新下载并核验候选包。
  - 主版本变了：不自动换，标「待更新」，用户在插件中心点更新后换上，按 P3 的绑定规则丢会话、要求重新登录。
  - 换版本不打断进行中的同步：这一轮用旧版本跑完，下一轮用新版本。
- 回滚：用户在插件中心或账号页回滚到上一版本（上一版本没下架、仍兼容）。回滚后两份对调；主版本不同就照绑定规则要求重新登录。
- 下架：
  - 目录把某版本标下架：已装的这个版本立即停用。
  - 有没下架的新版本就按更新规则换（超出已同意范围仍要等同意，在那之前适配不可用）；没有就适配不可用（ADAPTER_UNAVAILABLE），账号照常看本机数据（第 8 节）。
  - 不自动回滚；用户可以手动回滚到没下架的上一版本。
  - 目录里不再列某个插件不算下架，已装的照常用。
- 换适配：同一来源地址的另一个学校配置（不同适配）之间可以改绑定，账号与数据不动；换了要重新登录，脚本插件照样先同意。
- 卸载：还有账号绑着不卸（同 P3）。卸载删两份包文件与同意记录；本机课表、成绩不删。
- 学校注册表：
  - 来源多两种：目录里的配置型学校、已装签名插件的学校。目录里有、但插件还没装的学校标「需要下载」，带插件的名字、大小、维护者。
  - 账号用到的目录学校记进本机（同自己添加的学校），目录以后不列了也照常能用；目录里同 id 的 options 更新了就跟着更新。
  - 配置型学校统一显示目录维护者。
  - 每一项都能拿到维护者与审核状态：内置、经签名发布（审核过）、本机安装（未审核）、自己添加（没人审过）。

### 14.5 签名钥匙与发布工具（[人工决策-2026-12-03 20:46:23]，第 2 节第 18 条）

- 新钥只签 eduPlugin，命名照 TrustedSigningKey 现有的写法；离线备用钥也能签。
- 私钥在维护者电脑上、仓库外。维护者用 OpenSSL 生成 Ed25519 私钥，用 tool/content_signing.dart public-key 导出公钥登记在客户端。私钥不进仓库、不进对话。
- 发布工具（同 cinema_rules.dart 与 cinema_publish.sh）：
  - tool/edu_catalog.dart：从一组 .sxdedu 与配置型学校表生成目录载荷，生成拼音首字母，签名后用客户端的解析代码再验一遍（同 content_signing.dart 的 check-cinema）。同样的输入逐字节一样。
  - 对照上一版目录检查：version 只升；同一 id 同一版本的哈希不变；学校 id 与 origin 不改；插件新版本不删已有的学校。
  - 可以同时输出内置快照文件。
  - tool/edu_publish.sh：签名、核对、上传中转发布目录、公网核对。上传就是部署，要用户当次同意。

### 14.6 上限与数据保留（不变量 10）

- 目录一份；签名插件最多 20 个、每个两个版本；同意记录随插件，卸载即删；下载临时文件用完即删。
- 都是设备级，切换教务账号保留。备份规则跟 P3 的本机插件目录一致；恢复后按记下的哈希核对，对不上丢弃。
- 具体数值与清理时机写进对应模块的 CLAUDE.md。

### 14.7 适配仓库（P5）

- 每个插件一个目录（清单、源码、合成样本），另有配置型学校表。
- CI 做格式校验、契约测试（只用合成样本，不访问真实学校）、网络范围与危险调用扫描。
- 维护者合并后，流水线用 14.5 的工具打包、签目录，传到中转发布目录，并推到 GitHub 镜像。

## 15. 界面（P2 起实施）

- 登录页：最上面加「学校」。学校选择页可以搜名字、简称和拼音首字母，分「这台手机上可用」「需要下载」「暂不可用」三组；目录里的配置型学校写「SuperXD 收录」，签名插件的学校写维护者与审核状态；末尾「添加学校」用来自填地址。
- 下载与授权：在选学校处原地显示下载进度，可取消；完成后出授权说明（能连的地址逐条、能读的 cookie、维护者与审核状态），同意后直接选中。用插件学校登录或换适配时遇到没同意的版本，同样先出授权说明，同意后重试。
- 账号页：显示学校与适配版本，可以换适配或回滚。
- 教务插件（[人工决策-2026-12-03 22:47:01]）：入口在选择学校页底部、教务账号页与开发者选项，没装插件、目录为空、也没开开发者模式时前两处不显示。分「已安装」「可下载」两组，可更新、回滚、卸载，已安装里写出「待同意」「待更新」「已下架」。
- 开启开发者模式后，同一页多出本机插件与「从文件安装」，选择 .sxdedu 文件；插件详情另有运行日志与契约自检。自检在本机完成。
- 协议与政策文案（隐私政策修订 21）：写明插件目录与插件包经中转、目录的检查时机、插件登录前的授权说明，「仅本机」时不自动检查和更新。
- 界面只用 application 层给的接口：学校注册表、插件编排、同意记录。对应阶段的 PR 会记录接口。

## 16. 开发者体验（P5）

- 文档：接口标准（本规范的公开版）、从零写插件教程、各系统已知差异、投稿流程、给开发者用 AI 写插件的提示词模板。
- 工具：
  - 从契约生成的 TypeScript 类型声明。
  - 本机运行器：用 Dart 实现，复用应用里同一套运行时，读合成样本模拟学校，跑完插件全部能力并核对输出。
  - 打包与自检命令。
- 参考插件：青果 JS 版，和内置青果用同一批合成样本，输出必须一致。

## 17. 隐私、合规与数据保留

- 隐私政策：第二节改成「你选择的学校教务系统」；新增「教务插件目录与下载」去向（中转与镜像，只下载、不上传账号数据）；说明插件由谁维护和审核；修订号加一。用户协议同步改。
- 不变量 8 与 10：
  - 插件包与状态属于设备与账号，各自写清上限与清理时机。
  - 目录只留一份、插件留两个版本。
  - 插件状态有总量上限，卸载即删。
- 安卓网络安全配置与 test/legal_page_test.dart 中「教务地址同 kingoBase」的核对，改为对内置学校配置核对。

## 18. 验收标准（按阶段验证）

- 每次：
  - PUB_HOSTED_URL=https://pub.dev flutter analyze。
  - 所涉模块 CLAUDE.md「测试」一节，加 project_structure_test 与 code_conventions_test。
  - 改了 server 时跑服务端测试与 typecheck。
  - 提交前 pubspec.lock 没变；引入新依赖的阶段除外，并写明原因。
- P1：
  - 现有教务相关测试只允许机械改名（构造函数、类型名），断言一行不改，全部通过。
  - 新增：适配契约测试（青果适配加 MockClient 合成页面）、网关对任意假适配都执行第 7 节规则的测试、账号索引迁移测试。
  - 全量测试通过；模拟器上登录、同步课表、成绩、作息、自动同步、切换账号走一遍（真实教务账号按用户授权使用，没授权只用合成数据）。
- P3：
  - 青果 JS 版与内置版对同一批合成样本输出一致。
  - 越界访问、重定向越界、死循环、超内存、超大响应、超时、超请求次数都有测试，确认被拦下并报对错误码。
  - 后台引擎里能跑。
- P4：
  - 目录：验签失败（错钥、错域、篡改）、版本降级与同版本、格式不合格（逐字段）、内置快照与本机目录谁新用谁、离线用旧目录、来源表第一个连不上或验签失败换下一个，都有测试。
  - 安装：大小或哈希对不上、包内清单与目录项不一致、minAppBuild 或 apiVersion 不满足、已下架、与本机装的同 id 冲突、上限，都被拒并写明原因；读取已装的包时哈希对不上就丢弃。
  - 更新与回滚：地址与 cookie 是已同意的子集时自动换、超出时等同意、主版本等用户点、进行中的同步用旧版本跑完、回滚（含主版本不同要重新登录）、下架停用与不自动回滚、目录不列了照常用。
  - 同意：没同意时登录返回 ADAPTER_CONSENT_REQUIRED；同意记录按插件记、子集不再问、卸载即删；后台自动同步只用已同意的版本。
  - 联网：登记的新联网服务受「仅本机」与联网策略约束；仅本机时不在后台刷新与更新，用户点的下载照常。
  - 发布工具：同输入同输出；对照上一版目录检查版本只升、学校 id 与 origin 不变、插件不删学校；签完用客户端代码再验一遍。
  - 服务端：两条接口、ETag 与 304、Range、文件名白名单、文件缺失、超大文件、限流，跑服务端测试与 typecheck。

## 19. 实施阶段

| 阶段 | 范围 |
| --- | --- |
| P0 / P0.5 | 运行时验证与修补版比较，确定依赖与资源限制 |
| P1 | 协议端口、青果内置适配、通用网关、账号绑定与升级；页面行为保持原样 |
| P2 | 学校注册表、学校选择与自填地址、协议政策更新 |
| P3 | 脚本运行时、受限宿主能力、青果 JS 参考适配与本机调试 |
| P4 | 签名分发、目录镜像、安装更新回滚与插件中心 |
| P5 | 独立适配仓库、投稿 CI、文档与开发工具 |

## 20. 路线图

- P0.5 比较 flutter_qjs_next 与 dart_qjs 修补版后确定运行时；flutter_js 已淘汰。只安装 Dart 即可运行开发工具是加分项，不作为必需条件。
- P3 引入运行时前，核对引擎安全修复、完成预算与取消验证，并按实测更新包体预算；当前 CI 的单架构 profile APK 仍可能包含插件的其他架构原生库，不能用单个 .so 估计它的总体增量。
- P3 定稿插件许可白名单、包大小与解压上限、状态保留和协议契约。
- P5 公布独立适配仓库及投稿入口，并定 GitHub 镜像地址。
- 网页登录、考试安排、调课、宿主代填密码和更多官方适配留待后续评估；不属于第一版承诺。
