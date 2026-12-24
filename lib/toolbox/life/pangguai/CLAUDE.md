# toolbox/life/pangguai 胖乖生活

定位：百宝箱「生活」的第二个子模块（id life.pangguai，路由 /toolbox/life/pangguai），对接胖乖生活（com.qiekj.user 1.148.0）的校园共享设备：登录 → 扫码或按附近门店查看设备 → 打开设备 → 有档位的选档、没有的直接下一步 → 下单 → 支付宝付款 → 使用；品类是先付后用的洗衣机（含洗鞋、烘干）、吹风机，与扫 apwork.cn 码的饮水机（扣水卡）；原生的先用后付（饮水机、淋浴）以后再说。账号是胖乖账号（手机号加短信验证码），与教务、住理都无关。协议按用户 11-27 转交的另一个 AI 的移交包 v2.3（集成契约、Android Demo、实测记录，仓库外 ~/Projects/SelfProjects/API/shenghuo/pangguai）用 Dart 从头写。碰真钱，开关 toolbox.life.pangguai 默认开启、保留远程收回入口（domain/feature_flags.dart）。框架契约（子模块、服务、清除数据）见上两级 lib/toolbox/CLAUDE.md；和住理共用的金额换算与支付宝端口在 lib/toolbox/life 根目录（登记在 lib/toolbox/CLAUDE.md）。

- [人工决策] 在 pangguai_service.dart 文件头（11-27 晚用户四项选择：从头写、饮水机走原生接口、人机验证接易盾原生 SDK、系统定位自己写；其余照上一轮：多账号、第一版不用券与积分、只接支付宝、开关默认关）；11-30 用户要求全量开放，取代此前的分批放量，[人工决策] 在 domain/feature_flags.dart 的 pangguaiFlag 上。

# 文件职责

- pangguai_protocol.dart：请求协议（纯计算）：两个域名、报给胖乖的版本、渠道与 UA、请求头 phoneBrand 报 SuperXD、易盾业务 ID；签名 pangguaiSign 与下单的位置签名 pangguaiRiskSign（SHA-256，照官方 App；appSecret 是安装包里人人共用的客户端常量，同住理的平台密钥）。
- pangguai_http.dart：请求封装 PangguaiHttp（经共用内核 CampusHttp，模块 pangguai）：全是 POST（表单，饮水机几个是 multipart），整次 15 秒、响应上限 1MB、不跟随跳转、不自动重试；凭据放请求头 Authorization 与表单 token 两处；每条回复顶层的 t 是胖乖服务器的毫秒时间，记下它与手机时钟的差（差一天以上的不认），now 给出按服务器校正的「现在」（倒计时用，手机时钟可注入）；请求策略同住理（11-28 统一，人工决策在 ../life_http_brake.dart）：不排队、不限并发（原来排队且「结束后再等 1 秒」，诊断包 TJEHRHFR 里点下单到拉起支付宝约 10 秒），回 403、405、429 按 life_http_brake.dart 冷却，见下文限流；业务码整数 0 才算成、2 是登录失效，合作方 apwork 认 success。提示经 lifeErrorNotice 过滤，日志只记路径和短业务码。
- pangguai_models.dart：失败分类 PangguaiFailure（含不能重发的请求没等到回复的 unsure、用户关掉人机验证的 cancelled）、PangguaiException、价变了的 PangguaiPriceChanged；外部输入边界 decode*：账户、设备 PangguaiDevice（payment 分先付后用与先用后付，状态码可能是数字，不能下单的原因 unusable）、档位 PangguaiSku（洗衣机的 unit 是约几分钟、吹风机的时长档 PangguaiTier 来自 extAttr 的 perPrice、status 为假不能选）、下单的 items（pangguaiItems：洗衣一次 1、吹风写分钟数、soldType 一定带）、试算实付、下单回执、订单 PangguaiOrder（0 待付款、1 已取消（自己取消的与没付被胖乖关掉的，11-28 真机查明，原先错当待付款）、2 使用中、3 已完成，预计结束时刻只是线索）、只认支付宝 APP 支付串、附近门店、门店机型与设备（10 空闲、20 使用中）、饮水机 PangguaiWater（登录凭据与扫码给的合作方会话分开，充值标识从 redirectUrl 取）、锁机与取水状态、用水记录、水卡充值档位与跳支付宝小程序的链接 pangguaiRechargeUri；手机位置 PangguaiPosition（GCJ-02，类型放这里，客户端因此是纯 Dart、能编成命令行探针）；金额按分（lifeCents）；使用中的剩余时间写法 pangguaiLeft（「还剩 2:31」，一小时以上带小时，到点「快好了」）；胖乖的时间是不带时区的北京时间（对方协议的写法，不是业务时区），pangguaiMoment 按 IANA 名 Asia/Shanghai 换成 UTC。
- pangguai_client.dart：接口 PangguaiClient：登录三步（要不要人机验证、核对易盾结果、发短信、手机号加验证码登录）、账户、扫码、设备详情、档位、试算（不用优惠）、下单（位置与签名在请求头，没等到回复报 unsure）、订单详情与列表（页从 1 起、一页 10）、支付宝渠道与预支付、取消（cancel 把单变成已取消，接着 hidden 从列表拿掉；不是待付款的胖乖回 3122）、附近门店（GCJ-02 坐标、一页 10）、门店机型、门店设备（orgId 传 0、一页 20）、饮水机扫码、锁机（不用积分，没等到回复报 unsure）、取水状态、用水记录、水卡充值档位。
- pangguai_vault.dart：账号的系统安全存储（命名空间 superxd_pangguai，已加进两份备份排除规则，iOS 钥匙串仅本机级别）：最多 pangguaiAccountLimit 个账号的手机号、登录凭据与昵称、当前账号；按外部输入读；测试用内存版。
- pangguai_devices.dart：扫到的码 pangguaiParseCode（胖乖链接的 NQT、IMEI、SN，单独的 NQT 与 32 或 35 位十六进制的饮水机码（实物照片确认两种，完整原串交给饮水机接口），别的不认）；本机最近使用 PangguaiDeviceStore（工具目录下的 pangguai_devices.json，按手机号分开，每个账号最多 pangguaiRecentLimit 台；外部输入，坏了当没有，写临时文件再改名；测试用内存版）。
- pangguai_location.dart：位置端口 PangguaiLocator 与通道实现（superxd/location：安卓 android/app/src/main/kotlin/com/superxd/superxd/DeviceLocation.kt 用系统 LocationManager，iOS ios/Runner/DeviceLocation.swift 用 CoreLocation，都不带谷歌闭源库）：找附近门店、打开设备页（已允许过位置时先读一次备用，不弹授权）与下单时取，权限由 permission_handler 问（仅使用期间），5 分钟内取过的直接用，系统给的 WGS-84 经 domain/china_coordinates.dart 换成 GCJ-02；去设置时没权限到本应用设置页、定位关着到系统定位设置（通道 superxd/location_settings）。只有真机能验。
- pangguai_captcha.dart：人机验证端口 PangguaiCaptcha 与通道实现（superxd/pangguai_captcha：安卓 PangguaiCaptcha.kt 用易盾 io.github.yidun:captcha 3.7.1.1，依赖的 Glide 在 android/app/build.gradle.kts 显式升到 AndroidX 版 4.16；iOS ios/Runner/PangguaiCaptcha.swift 用 CocoaPods 的 NTESVerifyCode 3.8.6）：两边都关上报 disableReport（不装易盾的崩溃收集），通过回 validate、关掉回空。鸿蒙 SuperXdCaptchaPlugin.ets 调用原生易盾，关闭异常统计和调试日志。限时见 LOAD_MS 和 INTERACTION_MS，test_captcha.mjs 覆盖取消、超时、解绑和旧回调。实际业务凭证仅真机可验。
- pangguai_service.dart：服务 PangguaiService（实现 ToolboxService，serviceId life.pangguai）：要人机验证时先过易盾再交给胖乖核对（发码与登录前都问）；登录成功才记凭据、切换、退出（只删本机凭据）；run 带着凭据做一次请求，凭据失效抛 notSignedIn（登录要短信，不能后台重登）；ongoing 是首页的进行中（使用中的，与 payWindow 内新建、没付的；按服务器校正的时间比）；now 是按胖乖服务器校正的「现在」；inspect 打开设备（详情与档位一起取，记进最近使用）；quote 试算；warmLocation 打开设备页时先读一次位置（11-28 用户选定，[人工决策] 在方法上）；place 下单（先取位置（先读的那次还在路上就等它），再把试算（按页面试算过的 items）与重取详情、档位一起发，详情变了 items 不一样就按新的再试算一次，都核对过才下单，价变了不下单，零元的不下）；prepay 付款前核对订单与金额（订单页刚读到的直接用，没给就重查）、只走支付宝渠道；cancel 只取消没付的；water 打开饮水机；unlock 锁机前重扫拿新会话、核对水种、水卡与余额门槛。没有业务库；清除数据删安全存储与最近使用。
- pangguai_login.dart：登录表单 PangguaiLoginForm（手机号、短信验证码，发码与登录互斥，发码后 60 秒才能再发，接系统自动填充；给了手机号时是重新登录这个账号、号不能改）与加账号、重新登录的页面 PangguaiLoginPage。
- pangguai_page.dart：首页 PangguaiPage：没登录是登录表单；登录了是账号卡（昵称与打码手机号 pangguaiMaskedPhone，⋯ 里切换、添加与退出）、进行中的订单（使用中写预计几点几分几秒结束与秒级倒计时）、用设备（扫码与附近门店一行两个等宽，最近使用默认两台、点「全部」展开）、订单入口，下拉刷新；凭据失效时原地重新登录；扫码经 runtime 的 ToolboxQrScan，胖乖码直接换成设备页、饮水机码换成饮水机页。
- pangguai_shop_page.dart：附近门店 PangguaiNearbyPage（打开时取位置，没权限或定位关着原地写明并给「去设置」；门店写距离、空闲几台与地址，「加载更多」）与门店 PangguaiShopPage（机型的选择标签，设备写名字与状态，「加载更多」，点进设备页）。
- pangguai_device_page.dart：设备页 PangguaiDevicePage（给 goodsId，扫码进来的给 code）：不能下单的写原因；洗衣机选程序（约几分钟、价、说明，选中着色），吹风机、烘干机先选位置再选时长（关着的时长不列）；被占用的程序与位置照样列出、写「暂不可用」点不了（位置是虚线空心的选择标签）；只有一个能选的档位、一个时长的直接选好；选好就试算（马上算；正在算时又改了只记最后的选择、回来再算一次，同一时刻最多一个），按钮写服务端的实付；设备能用就调 warmLocation 先读位置；下单时价变了写新价请人再点，要位置时原地写明并给「去设置」，下单结果不确定时锁定当前选择，只给「看订单」。重进先接回 PangguaiPlacement，等原请求结束，有订单号就打开原单，没有就看订单列表。
- pangguai_order_page.dart 的 PangguaiOrderPage 只在新单首读与设备页确认的 expectedCents 一致时自动付款，变价须手动确认。手动付款重查，刷新、取消与付款互斥。核对入口与人工决策见文件头。
- PangguaiOrdersPage 分页加载。PangguaiCountdown 按胖乖预计结束时刻和校正后的当前时间逐秒倒数，首页共用。仅已确认使用中的详情在前台每 15 秒重查，到点显示「快好了」，等胖乖确认完成。
- pangguai_water_page.dart：饮水机页 PangguaiWaterPage：选水种、共享水卡与余额；开启成功在取水操作处显示最多四秒的临时确认块（水种名、勾选图标与按键说明、读屏liveRegion，已确认结束/恢复可用、换水种或再次操作提前收起），始终保留选择区，可继续用其他水种或经顶栏返回，不额外放返回首页按钮，出水/停止按机器按钮。页面可见时每 4 秒串行扫描所有水种可用性与余额，各水路独立；刚开启的水种短暂本机标记，扫描出现占用后交回扫描状态，仍是旧空闲且有编号时才补查本次状态，没编号则按下一次扫描更新。不展示阻塞取水页、不自动改选水种。后台/被盖住暂停、回来立即查，查询与锁机隔离；失败或监测满 10 分钟/150 轮时给刷新。开启后/水种恢复后延迟补记录最多三次，轮询不写最近使用；结果不确定给「看用水记录」；充值点了才读档位，跳支付宝小程序前与锁机互斥，重扫核对商户、区域、账号与完整档位，变化后重新选择，回来重读余额。

# 关键规则

- 下单：详情、档位与试算（三个一起发，11-28 夜起；试算先按页面的 items 发，详情回来算出的 items 不一样就按新的再试一次）→ 下单用同一个凭据连着发，点「下单」时整串重发，不沿用打开页面时取的；下单的 items 与它前面那次试算一字不差、按刚取的详情算；扫码进入时定位失败可用空经纬度签名下单，是否接受由胖乖决定。门店和最近使用仍要求位置，见 place 的人工决策；结果不确定（没等到回复）不重发，请人先看订单。
- 金额：只显示胖乖给的数，下单前以试算的实付为准，下单前或新单首读变价都先停下请人确认；第一版不用券与积分（试算不带优惠、饮水不用积分抵扣），手里有券的人会比官方 App 付得多。付款只接支付宝 APP 支付串（收款方是胖乖），到账只认胖乖的订单状态，支付串不进日志。
- 查单结果见 pangguai_models.dart 的 PangguaiPayment。只有非待核的使用中、已完成才确认到账。交给支付宝后，取消或失败只缩短核对，未确认只能查原单。冲突终态不记确认日志，不显示付款时刻、倒计时，不自动刷新。
- pangguai_service.dart 的 place 在取位置前按账号和 goodsId 占位。未提交或明确拒绝可重下。已有同号订单或同账号其他设备仍无号时，bindPlacement 拒绝绑定，只给看订单。原单终态只释放原设备，无号占位随账号或服务清理。
- prepay 返回支付串前按账号绑定原串的 SHA-256 摘要与 orderId。只留摘要和归属，跨单复用或超过 historyLimit 的新摘要转待核，原单结束不淘汰摘要。
- readOrder 按 id 核对原单 orderNo 与实付分值。试算、查单和充值档位的金额与赠额须精确到分，允许尾零。冲突编号达到 historyLimit 且均有待核关联时禁止本账号付款和取消。饱和期间首次收到的无归属终态保留待核和设备占位，既有待核原单核实后再查详情。
- orderPage 经 reconcileBatch 先按整页核对编号和金额，锁定冲突后再提交无冲突行。首次同批归属矛盾时不能凭单行重查认领。回退仅展示缓存终态，保留冲突关联。待核只凭归属明确的原单详情终态释放。
- 已查看与终态历史各保留最近 historyLimit 笔。淘汰终态时移除其无待核依赖的冲突关联，编号归属不转给其他订单。
- 以上记录限同一服务实例内存，退出或挤出账号、成功删除凭据和服务关闭时清理。原实例删除凭据失败保留记录。M4 涉及 toolbox_runtime.dart 先移除服务缓存再清数据，失败后重开新实例可能丢失记录，框架改动不在本专项范围内。
- 开机：先付后用的设备由胖乖服务器在付款成功后下发开机，客户端没有启动设备的接口；预计结束时刻会变、到点不等于完成，以订单状态为准。没付的单胖乖不给关单时刻，首页只提 10 分钟内的。
- 提示条：三页的付款区、下单区与选择卡跟着内容滚动，不包 CampusToastAnchor（包了提示条会停到页面中间压住上面的卡片，11-28 真机截图）。
- 饮水机：锁机后人在机器上按键出水与停止；结束状态不等于扣了费，订单与余额晚一点才出来，一次查不到别急着再锁；余额涨了也不当成某一笔充值到账的凭据。
- 限流：请求策略同住理（不限并发），403、405、429 暂停同域名自动请求。页面明确手动重试或刷新经 LifeHttpBrake.manualRetry 发出，响应含 HTTP 状态，自动查询不绕过冷却。新增轮询或批量请求前先想会不会撞防火墙（校园网出口共用 IP）。付款那几步之间别插没用的请求（首页刷新等关页面时再做）。
- 凭据：登录凭据等同登录态，只进系统安全存储，退出账号或清除数据即删；胖乖不给过期时间，失效（业务码 2）时请用户重新收短信登录。
- 第三方：发码与登录沿用首次启动的协议同意，保留易盾交互，见 pangguai_login.dart 的人工决策。隐私政策与用户协议里写胖乖、易盾 SDK、apwork 与位置，改采集或去向要同步。
- 保留：账号最多 10 个；本机只存最近使用（每个账号 6 台），不存订单、余额与用水记录。
- 没做（第一版）：优惠券与积分、胖乖余额与其他付款方式、加购、预约、原生的先用后付（饮水机、淋浴）、蓝牙、退款、绑卡与停卡、水卡充值记录。

# 测试

- app_pr7_polish_test.dart 检查首页重试等待态。pangguai_test.dart 检查附近门店、门店设备和订单翻页时只显示一个加载图标，覆盖去重复同意、扫码定位失败的空坐标与变价核对、冷却与手动重试。饮水机充值回归核对重扫时商户、账号和档位变化，发码、登录和充值覆盖同帧连点。
- pangguai_test.dart 用合成数据覆盖协议、编解码、请求、账号与凭据、设备流程、饮水机、附近门店、注册表和开关。付款覆盖建单与取消在途重进、双设备逆序与丢回复、跨单复用支付串、同批双序、双满容量、饱和跨批核对与恢复、终态回退与淘汰、冲突展示与日志、SDK 交付次数和账号清理。
- 真实后端与真机只在授权账号上手动验（要用户给胖乖测试账号并转告短信验证码；真实下单付款要用户点头），探针放 build/superxd_verify，不进仓库；易盾、系统定位与支付宝只有真机能验。
