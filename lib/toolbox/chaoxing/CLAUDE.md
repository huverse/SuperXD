# chaoxing 学习通签到

定位：百宝箱里的一个工具，对接超星学习通的课堂签到。账号是学习通账号，与教务账号无关；协议按参考项目 ChaoxingSignFaker 的接口行为用 Dart 独立重写，不复制它的代码，也不依赖它的任何域名与服务。框架契约（注册表、服务、清除数据、下载）见上一级 lib/toolbox/CLAUDE.md。

# 文件职责

- 协议与数据：
  - chaoxing_models.dart：活动、课程、详情、账号模型与错误码 ChaoxingFailure；otherId 到 ChaoxingSignType 的映射（0 是「普通签到」，详情 ifphoto=1 才要照片）。上游没给开始时间时为空，如实当未知、不拿现在顶替，列表统一按 chaoxingNewestFirst 排。
  - chaoxing_crypto.dart：学习通固定的传输加密（AES-128-CBC）、MD5/SHA-256、设备公钥（设备信息 RSA 分块加密与 clientId 还原）与设备码的 AES-ECB。
  - chaoxing_device.dart：设备信息端口 ChaoxingDeviceProbe，按学习通客户端的字段与顺序组设备信息并 RSA 加密；按 OAID 算设备码，取不到返回空，由调用方退回固定随机码。
  - chaoxing_device_channel.dart：端口的原生实现（通道 superxd/chaoxing_device，见 ChaoxingDevice.kt；iOS 是 ChaoxingDevice.swift，按安卓字段报 iPhone 的真实机型与系统、OAID 给空，[人工决策] 在文件头；两个调用各有 3 秒兜底超时），由 toolbox_runtime.dart 注入。单独成文件是为了让协议链路不依赖 Flutter，tool/verify_chaoxing.dart 才能用纯 Dart 跑。
  - chaoxing_http.dart：请求封装与 Cookie 会话 ChaoxingCookieJar；模拟的客户端 ChaoxingClientProfile（学习通、学在西电、华理在线、自定义 UA 与包名），UA 随它走并带账号的固定标识/机型。签到域经 data-xxt.aichaoxing.com 发、保留原 Host；只读网络失败或明确 404 回原站一次，共享超时，提交结果未知不重发。只有显式指定 chaoxing.com 域的 Cookie 跨站共享，别名归到原站。每个会话最多 32 个站点，每个站点与共享区各 64 项。默认超时 15 秒（登录与用户信息 30 秒，见 chaoxing_client.dart 的人工决策）、响应上限 1MB、日志只记路径。
  - chaoxing_client.dart：登录、用户信息、重登与设备码。带得上设备信息就 POST（clientId 靠它下发），否则 GET；解析学校单位，登录后把会话 fid 改回所选单位。账号请求失败时优先展示经过筛选的 errorMsg，HTTP 失败保留原分类。
  - chaoxing_activity.dart：课程列表（只认带 cataName 的频道）、活动列表与详情、按班级号查班级名（gas/clazz）、签到前的班级检查。
  - chaoxing_signer.dart：新旧协议 preSign（302 或「校验失败」即不在班级；403 按会话过期报，由 accounts.run 重登一次再重发）直接返回状态。新版提交用 POST 表单及 Origin、Referer，旧群聊按旧路径。人脸透传 code，faceFail_ 原表单确认至多一次。success2 按失败处理，迟到按截止时间判断；出界认 errorLocation_ 与中文「不在可签到范围内，距教师指定签到地点X米」两种写法（距离可能是科学计数法）。
  - chaoxing_batch.dart：多人连签 ChaoxingBatchSigning：按勾选顺序逐个签、相邻间隔 200 毫秒；选了「仍然签到」的人跳过检查；位置刚出界时收紧偏移再试；连续扫码一人失败就停队，但已签过、不在班级、登录过期只跳过这个人。
  - chaoxing_lessons.dart：课表推断：两份课表（本应用课表、学习通课表 kb.chaoxing.com）都换成今天的课 ChaoxingLessonSlot；用哪份见 ChaoxingLessonSource 的人工决策（主源加自动备用，默认本应用课表，代签账号只用它自己的学习通课表）；正在上的课（前后半小时）按课名相似度对上课程，同名多班老师对得上的优先；这节课时段里发起、仍在进行的签到算「可能正在签到」（人工决策在 chaoxingLessonActivity，不知道开始时间的不算）。周次与日界按校园时区。
  - chaoxing_location.dart：坐标模型、坐标系转换（提交口径 BD-09；WGS-84 换 GCJ-02 与国内范围判断用 domain/china_coordinates.dart，和胖乖生活共用）、随机偏移、老师坐标能否用（chaoxingUsablePoint，只用来决定画不画范围圈）、出界距离的写法（chaoxingDistanceLabel）与位置负载。
  - chaoxing_photo.dart 的 chaoxingPrepareSignPhoto 保留整幅画面，按正确方向转 JPEG，去掉 EXIF。默认人脸照片的手动重处理走独立入口。
  - chaoxing_qrcode.dart：课堂签到二维码的解析（按键名解析 SIGNIN 与链接，兼容无 enc 的静态码）与过期查询（码里的 c/Code 是轮换签到码、不等于活动号时才查，人工决策在文件内）。
  - chaoxing_captcha.dart：滑块验证码：取配置与底图、按 280 宽的坐标空间提交非负拖动位置、换一次性 validate（按签到对象各自的会话取；三个 JSONP 接口都要带 callback）；自动找缺口 chaoxingCaptchaMatch（自写、不用模型：缺口块内部与底图逐列算归一化相关，认不准返回空，人工决策在文件内）。
  - chaoxing_face.dart：人脸识别签到：用设备公钥从 clientId 还原设备信息、算 signToken 换一次性 faceEnc；也取学习通里存着的人脸照片 objectId 与原图地址。
  - chaoxing_im.dart：群聊签到走环信：DES 解出登录下发的环信密码，按 URL 编码的表单换令牌、列群、拉漫游消息，用极简 protobuf 取签到附件；群按名字合并、置顶在前，只拉给定几个群的漫游。
  - chaoxing_credential_pack.dart：代签凭据包（手机号、密文密码、昵称、对方设备码、人脸照片 objectId，数量上限同 ChaoxingAccount.faceImageLimit）的编解码与一次性密钥封装（AES-256-GCM），以及二维码取件票（SXDC1:）。第 3 版增加设备码来源、冲突标记、账号设备标识与机型，第 1、2 版照样能解；包来自别人的二维码，一律按外部输入逐项校验。
  - chaoxing_pack_client.dart：代签凭据包的自建中转客户端：投递换取件号与作废口令、凭号取件（取走即删）、凭口令作废（老版本中转不给口令时跳过）。没配中转时代签入口不显示；chaoxingTicketLifetime（10 分钟）与中转一致。
- 本机数据与服务：
  - chaoxing_service.dart：学习通的服务 ChaoxingService（实现 ToolboxService）：打开、关闭与清除库、安全存储、设备通道与代签中转客户端。清除数据删掉安全存储 superxd_chaoxing 命名空间的全部凭据与 chaoxing.db，不动学习通云盘与已导出的文件。清除数据时框架仍按 serviceId 撤掉旧版同意记录。
  - chaoxing_store.dart：chaoxing.db：账号索引（学校单位、设备码来源、备注名与排序、登录已失效标记）、收藏位置、按班级记住的签到位置、人脸照片索引、设置、置顶课程与群、账号标签、「这附近不再问」的地点与课表缓存。打开时按上限裁剪，删账号时连带清掉它的置顶、课表缓存与人脸照片索引；表结构只在 onUpgrade 按版本迁移；destroy 删库（清除数据用）。
  - chaoxing_vault.dart：密码与 Cookie 的存放，Secure 版用系统安全存储（命名空间 superxd_chaoxing，deleteAll 只清这个命名空间），测试用内存版。
  - chaoxing_accounts.dart：账号闭环：登录、恢复会话、补用户信息、切换学校单位、修复（重输密码）、删除、主账号与模拟客户端。
    - 会话过期自动重登一次并重放该次请求，重登被学习通拒绝时记「登录已失效」（[人工决策] 在 run）；主账号排第一（[人工决策] 在 list）。
    - 重新登录、修复与再导入保留备注名与排序；标签校验 saveTag；本人设备码优先用 OAID 算的；明确冲突后保存固定随机码，再登录不覆盖。账号设备标识与机型按账号保存，旧账号首次使用时补齐。
- 状态与流程：
  - chaoxing_controller.dart：页面状态：打开进主账号；账号切换按代次丢弃切换前的异步结果；登录与切换账号在会话开好就返回，列表在后台加载，加载完（成败都算）再后台刷新用户信息（人工决策在 _loadThenRefreshAccount）；登录失败返回原因交给表单显示，不写首页的 error；刷新课程与活动（最多并发三个课程请求，进行中与往期按 status 分；刷新不占账号忙，有一轮在拉就等它，只认最新一轮的结果）；签完只重拉这门课并合并进列表（refreshCourse，人工决策在方法上）；改学校单位或客户端先存好就返回，再清空列表重拉（[人工决策] 在 _reloadActivities）；课表推断（主课表存在设置 lesson_source，本应用课表经运行时注入的只读回调读；学习通课表为空隔 6 小时、读不到隔半小时才重拉；有课时每 5 秒重查这节课，最多 2 分钟；本账号在本应用里签成功或签到前检查说已签的只记内存，移出推断那组、在进行中标「已签到」，活动列表的 userStatus 实测不可靠）；扫码打开签到；收藏位置与「这附近不再问」（500 米内有就不问）。人脸照片与代签码交给两个子控制器（构造注入，不反向依赖本类）。
  - chaoxing_face_controller.dart：人脸照片子控制器：列表、上传（可只上传给这次用）、预览缓存（总字节封顶 20MB）、保存到本机、学习通默认照片的读取与重处理。
  - chaoxing_delegate_controller.dart：代签码子控制器：出示（封包投递换取件票与作废口令）与取件导入（解封后用对方设备码登录确认，按代签账号存入）；代签码携带实际使用的设备码和来源、冲突标记、账号设备标识与机型（[人工决策] 在文件内）。
  - chaoxing_sign_flow.dart：一个人的完整签到流程 ChaoxingSignFlow（签到前检查、拍照上传、人脸、提交，设备码明确冲突时换码仅重提一次，验证码先自动试一次、没过或认不准再弹手动滑块，换码与位置收紧重试）；会话与存储经 ChaoxingSignContext 注入。签到输入与回调类型也定义在这里。
  - chaoxing_qr_feed.dart：连续扫码时的最新二维码 ChaoxingQrFeed：要新码时有更新的就直接给，没有就等下一次扫到，取景页关掉以「已取消」结束。
- 界面：
  - chaoxing_page.dart：首页与登录表单（沿用启动时的应用协议和隐私同意，恢复与登录不再另查工具文案版本，导入代签仍单独确认。登录表单接系统自动填充；首页账号卡与切换账号列表的手机号打码 chaoxingMaskedPhone，[人工决策] 在 chaoxing_models.dart；切换账号弹层滚动区内每行自带透明 Material 与 16 圆角，防止选中底色与水波纹溢出到固定标题栏；失败原因在表单里原地显示，「登录其他账号」的弹层等登录结果、成功才关）：首页分「可能正在签到」与「进行中的签到」两组，底下是往期、群聊签到、按课程三个入口（排列见文件内人工决策）；账号操作在⋯菜单；顶栏「扫签到二维码」（玻璃圆钮，同应用其他页顶栏操作）直接打开那场签到（课程列表里没有也能签）；刷新只有下拉一个入口，同一时刻只转一个加载（人工决策在文件内）。账号卡的头像（与按课程页的课程封面）经百宝箱根目录的 ToolboxRemoteImage 取、按 44dp 解码。
  - chaoxing_sign_sheet.dart：签到弹层（手势可先获取后确认；静态码无需再开相机）：
    - 先取详情再按类型要输入（详情读不到时原地给重试，只重读详情）；多个账号时可多选签到对象，每人一行原地显示状态（点名字那一行也能勾选，不只勾选框），点某一行的重试或强制签到会先把这个人勾上。强制签到保留一次简短确认，取消不改勾选。
    - 打开即检查，勾选的人全被拦时按原因弹窗：「仍然签到」放行并强制这个人、只关弹窗，「为其他账号签到」把没签的勾上、留在页面（[人工决策] 在文件内）。
    - 二维码签到连续扫码，扫到就提交，过期检查只在取景页提示，过期以提交结果为准、那时再等新码（[人工决策] 在 _scanAndSign）；位置默认与签完问收藏见人工决策；开签前现拍的人脸只给这次用，签好再问存不存。
    - 时间行写「截止 今天 17:45 · 还剩 9 分钟」，一天以内才写还剩多久，弹层开着时每 30 秒自己刷新（_SignWindow）；全部签成功时轻触一次。
  - chaoxing_sign_location.dart：签到弹层里的位置选择（嵌着的地图、位置名称、收藏的选择标签、手动输入与管理收藏）；地图用不了时直接摊开经纬度并写明原因；状态归签到弹层。
  - chaoxing_map_page.dart：地图选点：嵌在签到弹层里的 ChaoxingInlineMap 与全屏页 ChaoxingMapPage（带着弹层已选的位置打开即选中；favorite 模式给管理收藏添加用，不预选），只经地图端口操作地图。定位回报只在拿来选点时记日志。地图按 GCJ-02 画；默认选中顺序、不画精度圈、系统定位没开的提示（「去打开」经原生 LocationSettings.kt / SuperXdLocationPlugin.ets 跳系统定位设置，iOS 的 LocationSettings.swift 只能跳到本应用的设置页）与平面卫星切换见文件内人工决策；地图没加载出来时正中给「重试」。地图可用要构建时带高德 Web 端 key 与安全密钥、在安卓、iOS 或原生鸿蒙上（chaoxingMapAvailable），没带时不出地图入口；鸿蒙端请求 Permission.location 同时涵盖精确与模糊位置并在仅授模糊位置时回退放行，主动点「定位到我」时不复用旧坐标且权限均被拒时提供「去设置」。
  - chaoxing_map_view.dart：地图端口：选点页给出要画成的样子 ChaoxingMapScene（标记、范围圈、平面卫星、定位请求），ChaoxingMapView 按内容比较、只把变了的交给地图（覆盖物重画会闪）；地图回报点按、定位结果（已是 GCJ-02）与加载状态。实现可替换，测试注入假地图。
  - chaoxing_web_map.dart：端口的网页版实现（[人工决策] 在文件头：删原生高德 SDK、改网页版）：内嵌网页装内置页面 assets/chaoxing_map/map.html（高德 JS API 2.0），经 JS 通道 SuperXdMap 收发 JSON。key 与安全密钥走构建参数 SUPERXD_AMAP_WEB_KEY、SUPERXD_AMAP_WEB_SECRET，不进源码，安全密钥在加载高德脚本前设置。页面装在 https://localhost 下（高德脚本里有 // 开头的地址，取位置要安全上下文），主框架只许停在这一页（chaoxingMapNavigation），页面的内容安全策略只放行 *.amap.com 与图块域名 *.is.autonavi.com；网页消息按外部输入逐项校验（chaoxingMapMessage：只认约定的几种、坐标与精度限范围、字符串限长限字符）。定位：安卓与 iOS 走网页的系统定位（安卓网页要位置时只给内置页、且应用已有定位权限才放行，不记住；iOS 用 Info.plist 的使用说明）；鸿蒙因 webview_flutter_harmonyos 隔离在覆盖包导致网页定位默认被拒（code=1），改由 ChaoxingOhosLocator 复用原生通道 superxd/location（@kit.LocationKit）先快速取点、粗定位时再补一次高精度细化。拿到的 WGS-84 均在本机换成 GCJ-02，不发给高德；回到前台时按平台恢复定位（安卓/iOS 重新启动网页定位，鸿蒙在尚未取得足够精确结果或本轮失败时补发定位）。拖动全归网页（EagerGestureRecognizer）。
  - chaoxing_code_cells.dart：签到码格子 ChaoxingCodeCells：真正的输入框（EditableText，自己不接点按）藏在格子底下，点格子或缝隙都经 requestKeyboard 叫键盘（键盘被收起后输入框仍聚焦，只 requestFocus 不会再弹）；输错标红保留到重新输入（[人工决策] 在文件头）。
  - chaoxing_gesture_field.dart：手势签到的 3×3 图案输入与获取后的图案预览：用原始指针事件，不走手势竞技场（弹层的拖动关闭抢不走）；画错的图案标红留到下一次按下（[人工决策] 在文件头）。
  - chaoxing_captcha_dialog.dart：滑块验证弹窗，底图上拖缺口块，不通过自动换一张。
  - chaoxing_face_crop.dart：鸿蒙固定比例取景、旋转、翻转与本机 JPEG 编码，预览与导出使用同一组坐标，决定见文件头。
  - chaoxing_image_pick.dart：人脸照片取图（相册或拍摄，进 3:4 裁剪页）、现场拍摄与相册一次选多张；取图用注入的 ToolboxImagePick，留下的文件读成字节后即删（人脸属于生物特征，不在缓存留存）。
  - chaoxing_face_sheet.dart：人脸照片弹层按滚动位置加载预览，显示用过几次、⋯里保存到本机与删除；「用学习通里存的那张」先重处理再入列表（[人工决策] 在文件内）。
  - chaoxing_account_sheet.dart：多账号管理弹层：主账号置顶不可拖，其余合成一个列表拖动排序（拖起的卡片保持圆角，不用默认的直角投影）；⋯里改备注名、设置标签、设为主账号与删除；登录已失效的行点警示图标重输密码修复；说明行只标例外（[人工决策] 见 chaoxing_store.dart 的 ownerLabel）。
  - chaoxing_tag_sheet.dart：账号标签的显示、管理与设置；颜色名与主题的 tagColors 一一对应（[人工决策] 在文件头）。
  - chaoxing_location_sheet.dart：收藏位置的管理弹层：地图能用时可在全屏地图上添加（起名必填，满 50 个不能再加，[人工决策] 在文件头），改名与删除。
  - chaoxing_share_page.dart 出示代签码，倒计时从投递时起算。重新生成、改附带照片或离页时立即撤下旧码并请求作废。投递期间改选按最新勾选补发，过期代次返回的码直接作废。
  - chaoxing_settings_sheet.dart：签到设置弹层（学校单位始终显示、只挂一个时只读，[人工决策] 在文件内；推断用哪份课表并只读写明这次实际用的哪份、模拟的客户端；点了就勾上，存的时候都不禁用，也不等列表）与修复账号时重输密码的对话框。
  - chaoxing_sign_notices.dart：签到弹层里的时间提示与签退提示；往期活动照样能签、提示可能记为迟到（[人工决策] 在文件内）。
  - chaoxing_activity_card.dart：各页共用的活动卡片、签到入口 ChaoxingSignLauncher、一组签到的列表页 ChaoxingActivitiesPage 与二级页刷新按钮（顶栏玻璃圆钮，刷新中在圆钮里原地转）；整页读取失败用 theme 的 CampusLoadError。
  - chaoxing_group_page.dart：群聊签到：先列群（一次请求、最多 200 个，可搜、可置顶、同名合并，课程入口预填搜索），点进一项才拉那几个群的消息（[人工决策] 在文件头）。
  - chaoxing_history_page.dart：往期签到页（status 不为 1 的活动），复用主列表那一次拉取，不额外请求；列表没读到时显示加载或原因与重试，不写「还没有」。
  - chaoxing_course_page.dart：按课程查看：可搜课名、老师与学校，可置顶，同名课程合并；课程没读到时同上。

# 关键规则

- 请求量：打开与下拉整份刷新（1 加课程数个请求，实测 28 门课约 2 秒），签完只重拉那一门课；新增自动刷新先想清楚是否只涉及个别课程。
- 学习通改版时只动 chaoxing_activity.dart 与 chaoxing_signer.dart：活动列表、preSign 与提交结果的解析都集中在这两处。
- 用户信息 POST 设备信息、preSign 用列表级 ext、success2 按失败、迟到按截止时间、二维码坐标固定 -1、人脸只在位置与二维码签到上带、签到前查班级。参考项目里关掉的「签到习惯推荐」不做。
- 预检不再请求 analysis 和 analysis2。验证码通过后只补原表单的 validate，重新取 Cookie 和计算正文长度，已带 validate 仍被要求验证就停止。checkFace_ 的 enc2 独立续传。
- Cookie 在发送前按 Max-Age 和 Expires 清理，安全存储保留共享项的过期时刻。旧会话只恢复已知身份键，避免把站点会话发给签到域。更新域 Cookie 会清除各学习通站点的同名旧值。
- 凭据：不碰教务凭据与 cookie；学习通密码与 cookie 只进系统安全存储，业务库只存账号索引；本机不存签到记录与群消息。
- 扫码页在 page 层，百宝箱用组合根注入的 ToolboxQrScan（单次）与 ToolboxQrWatch（连续）取二维码原文，不依赖 page。
- 本应用课表经组合根注入的 ToolboxTimetable 读（application/campus_timetable.dart，只读本地、不联网），只在本机比对课名与时间，不发给学习通；不依赖教务相关的层。
- 原始设备信息与 OAID 只在用时现取，加密后只发给学习通，不在本机另存；账号的随机设备标识、使用的机型与设备码保存在账号行，随账号删除，条数受 accountLimit 限制。OAID 库自带的电话状态、存储、写设置与广告 ID 权限在清单里移除；它带入的华为、荣耀广告标识 SDK 列在隐私政策附录一（第三方 SDK 与服务），增删这类 SDK 时同步改隐私政策。
- 依赖仓库按组限定（android/build.gradle.kts 的 thirdPartyRepositoryGroups）：JitPack 只给 OAID 库与 uCrop，华为、荣耀仓库只给各自的组；新增走这几个仓库的依赖先登记它的组。
- 位置：提交口径 BD-09，WGS-84、GCJ-02 先在 chaoxing_location.dart 换算，再按小范围随机偏移（超范围时收紧到 0.00001 重试一次）；手输坐标按高德 GCJ-02；坐标系尚未用真账号校准。默认选点是这门课上次签到用的 → 上次签到用的 → 当前位置，地图用不了时预填进经纬度框；不拿老师的签到点当默认（11-09 删除「签到点附近」，人工决策在 chaoxing_map_page.dart，含别再加回的理由）。详情给了老师坐标时只画范围圈，-1 占位或不在国内范围的当没有（chaoxingUsablePoint）；不读签到前检查网页里的坐标；不做被判出界后连续提交探测距离。定位只在打开位置签到时申请（仅使用期间、不后台定位）；隐私政策第七节写位置签到与记住的位置、附录一列网页版高德（加载的域名与发去的数据）。
- 代签：
  - 凭据包用一次性随机密钥加密，密钥只在二维码里、不进服务器；密文经自建中转暂存，取件号一次性、10 分钟过期、取走即删；出示方换码或离开出示页即作废上一张（[人工决策] 见服务端 chaoxing_pack.service.ts）。
  - 投递、取件与作废各 15 秒超时、密文上限 2KB，除时钟偏差校正后的一次重发外不重试。
  - 导入的账号按他人账号对待（is_other_user），带对方的设备码；本机库里已有本人账号时拒绝导入自己的码；附带人脸照片要出示方勾选，默认不带。
- 人脸：照片存在学习通云盘，本机只记 objectId 与使用情况；签到时选了就用选的，否则随机挑一张（没通过过的先避开）；一张都没有时开签前补给（学习通里有默认照片先问重处理，否则现拍）。clientId 与环信密码只在用户信息接口下发，环信密码不落库；缺 clientId 或解不出 cid、sc 时提示重开工具或切换到该账号刷新资料，不发未签名请求。验证须 status 为 1 且 enc 非空，CFR002 和签到环境异常单列失败，停止提交。经原生通道取真机设备信息换 clientId 的路径还没验。
- 群聊：环信令牌、群列表与漫游消息每次现拉；列群不拉消息，点进一项才拉那几个群（工作量只随这次看的群增长）。
- 上限（常量在 chaoxing_store.dart，打开库时裁剪）：账号 21 个（自己登录的与代签的合计）、收藏位置 50、每人人脸照片 15（与凭据包共用 ChaoxingAccount.faceImageLimit）、每个账号置顶课程 100、置顶的群 200、账号标签 20（名字 12 个字以内）、按班级记住的签到位置 200 个班、「这附近不再问」的地点 50、学习通课表缓存每个账号一行且 7 天过期。
- 地图是网页版高德，任何架构都能跑（x86_64 模拟器也有地图），要联网加载高德的脚本与图块；没有原生 SDK，也就没有混淆规则与清单声明的要求。

# 测试

- chaoxing_ticket_ui_test.dart 覆盖换码失败、生成中改选、离页后投递完成的作废处理和照片预览的按需加载、重试状态。
- chaoxing_cookie_test.dart 覆盖站点隔离、过期、别名、回退请求与华理在线预设。chaoxing_login_error_test.dart 覆盖错误文案筛选与登录失效判断。
- chaoxing_upgrade_test.dart 覆盖验证码续提保持表单、设备冲突的单次恢复、并发与重登持久化、旧库迁移，Cookie 与新线路的重发边界、人脸确认上限、静态码和新版凭据包。

- chaoxing_protocol_test.dart：协议、设备信息与设备码、学校单位、课表推断与坐标转换、人脸设备信息与验证响应、普通照片完整性、验证码自动找缺口（合成题目 syntheticCaptcha 在 chaoxing_fake_server.dart）。
- chaoxing_store_test.dart：本机库、上限与升级。chaoxing_batch_test.dart：多人连签的顺序、间隔、停止与强制。
- chaoxing_map_test.dart：嵌着的地图与全屏选点（假地图：系统定位没开、默认选点跟着变准、范围圈不重画、加载失败重试、卫星图审图号、鸿蒙原生定位状态机与权限策略）与网页版的纯逻辑（网页消息校验、导航拦截、页面填参、内置页面的内容安全策略与安全密钥先于脚本）；鸿蒙原生 `SuperXdLocationPlugin.ets` 桥接测试见 `tool/ohos/test_location.mjs`。
- chaoxing_face_crop_test.dart：鸿蒙取景框比例、旋转、翻转、缩放与确认取消。
- chaoxing_ui_test.dart：界面流程（旧版同意记录、登录、强制确认取消、各类签到、多人连签、代签导入、群聊、标签、人脸照片、签完问收藏），用 chaoxing_fake_server.dart 与 chaoxing_fake_hub.dart。
- chaoxing_pack_test.dart、chaoxing_delegate_test.dart：凭据包编解码，两台设备之间的出示与导入（chaoxing_fake_hub.dart 是内存中转）。
- chaoxing_regression_test.dart：审查整改与真机反馈的回归。chaoxing_im_test.dart：DES、protobuf 附件解析与环信链路。
- 手动入口（只在授权的测试账号上运行，运行方式见文件头）：tool/verify_chaoxing.dart（真实学习通，输出脱敏）、tool/verify_chaoxing_map.dart（要 SUPERXD_AMAP_WEB_KEY 与 SUPERXD_AMAP_WEB_SECRET）、tool/verify_chaoxing_pack.dart（经真实中转往返，只用合成凭据）。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/toolbox/chaoxing
- Wave A 的同意与确认、会话、照片、校验和表单变更按 [人工决策-2026-12-24 17:20:00] 检索。
- 标记位于：签到码与手势输错的反馈（chaoxing_code_cells.dart、chaoxing_gesture_field.dart）、往期提示（chaoxing_sign_notices.dart）、预检弹窗、签完问收藏与二维码过期检查只作提示（chaoxing_sign_sheet.dart、chaoxing_qrcode.dart）、地图默认选点与定位提示（chaoxing_map_page.dart）、地图改网页版高德（chaoxing_web_map.dart）、收藏管理（chaoxing_location_sheet.dart）、账号说明只标例外（chaoxing_store.dart）、学校单位始终显示（chaoxing_settings_sheet.dart）、主账号与登录已失效（chaoxing_accounts.dart）、账号管理（chaoxing_account_sheet.dart）、标签（chaoxing_tag_sheet.dart）、群聊先列群（chaoxing_group_page.dart）、人脸照片先重处理（chaoxing_face_sheet.dart）、代签码只带真实设备码（chaoxing_delegate_controller.dart）、首页入口排列、刷新只留下拉与加载只显示一处（chaoxing_page.dart）、超时（chaoxing_client.dart）、验证码先自动试一次（chaoxing_captcha.dart）、刷新不挡活动列表、按 status 分进行中和往期、改单位或客户端清空重拉、签完只重拉这门课（chaoxing_controller.dart）、推断用哪份课表与按这节课算（chaoxing_lessons.dart）、活动名与类型名相同只显示一个（chaoxing_models.dart）。
