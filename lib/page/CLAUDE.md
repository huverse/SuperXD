# page 页面

定位：Flutter 页面与页面级组件。
- 可依赖 domain、application、social、theme、app_session.dart，gateway 只用 account_access.dart。local 限 display_settings.dart 及开发者和关于页用的 developer_settings.dart、diagnostic_log.dart。
- 业务经 CampusGateway、AccountAccess、SocialService、AppUpdates、AutoSync 等注入能力。页面不接数据库、教务客户端、中转或百宝箱。视频和公开漫画书单用路由注入的 VideoOpener 与 MangaListOpener，经注册表和工具门禁打开。

# 文件职责

- 壳层与导航：
  - shell_page.dart：底栏壳 ShellPage（今天、服务、消息、我的四个分支；在别的分支按返回先回今天，[人工决策] 在文件内）与可拖动底栏 DragNavigationBar：悬浮在安全区之上，内容延伸到玻璃下方，底栏占位作为各页的底部安全区；栏高标准字号下 58、加上下各 4 的外边距共 66（11-26 由 80 压下来），字号变大时只按文字那一行实际多出的高度长、文字最多放大 1.3 倍（同 Material 3 NavigationBar），图标与留白不随字号放大（heightOf，11-25 与 11-26 的 [人工决策] 在类上）；底栏全面采用华为鸿蒙 6 HdsTabs 果冻弹性物理 + pointLight（IlluminatedType.BORDER_CONTENT，12-06 [人工决策] 在类上）：按下整条悬浮玻璃栏轻盈鼓起、纵向与越界横向跟手呈保体积橡皮筋果冻拉伸、松手欠阻尼Q弹回位（常驻 Transform 在静息态传单位阵零额外图层、不重挂玻璃子树），当前/悬停项带轻盈浮起放大，静息态去掉死板内层选中胶囊框并以鲜明激活色 navAccent 直染填充图标与半粗体文字（高对比度模式下绘清晰轮廓框），触控、按住与滑动全程零延迟在独立 RepaintBoundary 画布上绘制耦合速度拉伸的液态果冻水滴核、激活色体积漫射光晕与跑道边缘流光，零折射着色器、滑动帧零子树重建；键盘弹出时底栏原地 Offstage 隐藏并停掉节拍、不拆掉玻璃树；「消息」带私信未读角标，「我的」在有没读的开发者的话时带一个不计数的小圆点（dots，未读状态没变时不重建底栏）。iOS 26 起换成挂在 Flutter 视图上的系统底栏 NativeTabBar（theme/native_glass.dart；iOS 16–18 用同安卓的自绘底栏，只是再点当前项同 iOS，[人工决策] 见 campusSystemTabBar），角标与小圆点照旧，拖动与悬浮由系统做，内容按系统报来的总高留位置，开屏走完（revealed）才出现；两端底栏都是提示条的锚点（theme 的 CampusToastAnchor），提示条停在底栏上方；再点当前项回到这一栏首页、已在首页时滚回顶部（[人工决策] 在 onSelected）。鸿蒙窗口至少 840dp 且有侧栏时，side_drawer.dart 常驻左侧并在栏内搜索，右侧使用自绘底栏。其他情况下给了 drawer 时整个壳包进侧栏 theme 的 CampusSideDrawer（只在今天这一栏能拉出，系统底栏跟着侧栏的位移走）。 鸿蒙底栏监听原生 API 版本，晚于首次构建收到时保留当前分支切换到 HdsTabs，shell_layout_test.dart 守护。
  - animated_branches.dart：分支切换 AnimatedBranches，保留每个分支的 Navigator；进出两页整屏并排平移且运动期显式裁剪在分支视口内（静息态 Clip.none 零额外图层），不淡入淡出（页内玻璃在半透明图层下取不到背景）。iOS 上直接切换、不滑动（[人工决策] 在 didUpdateWidget）；底栏壳被推入的页面盖着或切栏半途被新推入页覆盖时也立即收束直接切换，只让上面那页走转场（11-23 全应用切换走查）。
  - section_pages.dart 的服务页列学业、百宝箱、游乐场。我的页可回弹，仅头像卡、应用账号、界面和关于。头像写姓名，未知才写学号。配置中转后 AppAccountRow 显示登录状态和新信提示。SectionTitleBar 按标题实高增高。
- 私信（只有分享卡片，没有文字聊天）：
  - message_page.dart 只显示私信，面对面入口常在。按登录、联网、开启、接管与暂时失败提供原地操作。接管须说明旧设备停用、好友可见和历史不迁移，见 social/social_service.dart。开启前展示数据处理说明与隐私政策。好友按活动排序，增删局部过渡，时间与角标各在对应行末。
  - nearby_page.dart：面对面私信页 NearbyPage（人工决策见 social/nearby_service.dart，消息页顶栏右侧「面对面」推入）：打开即 acquire 开蓝牙、关掉 release；第一次是设昵称卡（同意并开始，附隐私政策）；上方一行原地写蓝牙状态与下一步（重试、去设置），好友行写在不在附近；登录应用账号后第一次打开问一次并进（只能二选一）；⋯里修改昵称与删除面对面数据（先确认）；从分享弹层来时（card）点在附近的好友直接发这张卡，每行原地显示发送中、已发送或失败。
  - friend_add_page.dart：鸿蒙有效好友码经页面作用域注册。鸿蒙好友码过期或刷新时清除旧分享。添加好友（线上与面对面共用，nearby 为真时标题、加载与扫码文案按面对面，扫码用 scanNearbyInviteWithCamera；两种二维码扫错地方时说明去哪扫）：出示自己的二维码（浅色画，保证可扫）与倒计时，离开即作废；出示时本页屏幕亮度调到最高、离开恢复（screen_brightness，只改本应用窗口，[人工决策] 在 initState）；「扫一扫」扫对方的码。扫码函数可注入（InviteScanner）。
  - qr_scan_page.dart：通用扫码页 QrScanPage（给了 then 时认下的码不交回，扫码页直接换成要去的页面，只走一次转场，11-23 扫码洗浴先回首页再推时闪）：安卓与 iOS 取景与相册先用 zxing-cpp，失败后 wxscan 补认（本机解码、不联网；引擎决定在文件头与 qr_decode.dart）；原生鸿蒙端直走 `@kit.ScanKit` 原生免权限扫码界面（`superxd/scan_kit` `SuperXdScanKitPlugin.ets`，含系统自动拉近、暗光手电筒与相册 `detectBarcode.decode`，不在鸿蒙移植 `wxscan`/TFLite）。相机开好八秒仍没认出时原地提示拉近或换角度，业务拒绝与连续扫码的进度优先。取景按 1080p 整帧找码，中央小码首次定位即自动拉近，其余候选稳定后追焦（规则见 qr_tracking.dart），也可两指缩放与点 1×/2×/4× 拉近（两指一落下就认作缩放，不让 iOS 右滑返回抢走），点画面对焦，环境暗时取景框正下方（框外）出「轻触照亮」（开着灯时是「轻触关闭」），同一个码只交出一次；相册图用系统解码器缩到 2048 像素、在后台线程解。只认 QR，内容交给调用方的 accept 判断，认下就返回原文，不打开任何链接。好友二维码与课堂签到二维码共用。
  - qr_camera.dart 的 QrCameraView 取帧，支持注入解码和时钟。中央测光在安卓定期补设，点按后五秒复位，不支持的能力各只试一次。AmbientLight.kt 仅取景时监听环境光，iOS 按曝光参数估算。后台关闭相机，回前台重建。
  - 追焦先按方向转坐标，变焦后重映射，新目标撤旧 AF 再设 AE/AF。旧回调不影响新目标。曝光与缩放各自串行，手动缩放只留最新值。收敛期间不重复调参，迟到候选不抢手动控制。
  - qr_decode.dart 的 QrFallback 懒加载 wxscan，最多半秒一次，忙时丢帧。关闭后忽略迟到结果，等在途结束才释放。相机重开建新实例，相册单次释放。QrPixels 处理行填充。帧、结果只在内存，模型来自 assets/qr_models。
  - 整帧无结果且无中央小候选时精查中央半幅与四分之一幅。安卓灰度帧先转正再逆变换映射，保留无模型整帧退路。见 qr_decode_test.dart。
  - qr_tracking.dart 让中央小码首次即触发两倍步进，其他候选需稳定。自动倍率受硬件、边缘及八倍封顶约束，已解码与未解码的丢失复位时间不同。手动优先，方向换算见 qrRotatePoint。见 qr_tracking_test.dart 和 qr_scan_test.dart。
  - qr_exposure.dart 的 measureQrLight 采样目标、中央框及重叠分区，QrExposure 只下压过曝目标，保留黑白清晰的亮码。照度不可用才看整帧亮度，防止把曝光补偿当环境暗。iOS 换算见 qrSceneLux，离线依据见 tool/qr_night_sim.py。
  - conversation_page.dart 经 FriendMessaging 复用线上及面对面会话。新卡在下，对方左、自己右，最宽 82%。原位显示发送与重试，⋯ 可重发或只删本机。教务登录后才有课表分享栏，解好友后显示提示。决策见 _item。
  - share_card_view.dart 渲染课表、视频、公开漫画书单和兼容提示。书单只展示标题预览和数量，见 manga_widget_test.dart。课表可看、比、导入，旧界面配置卡已停用，未知类型提示更新应用。
  - friend_schedule_page.dart：好友课表与「共同空闲」（读本机同学期课表按日期对齐）；TA 的课表复用 schedule_week_grid.dart 的垂直周网格；没有同学期课表或缺开学日时如实说明；顶栏可导入到自己的课表。
  - schedule_merge_view.dart：逐项合并的列表行（MergeCheckRow、MergeChangedCourse、MergeWholeCourse），好友课表导入与教务课表合并共用。
  - schedule_import.dart：好友课表导入 importSharedSchedule：先读好本机课表再打开导入页（推入根导航器），顶部分段「逐项合并 / 整份替换」：逐项合并按 domain 的 planScheduleMerge 列出有改动的课（每处差异一行、原来的划掉，整门可半选）、TA有你没有的课、你有TA没有的课（勾上会删掉），默认只勾有同一个教学班的那几门课的改动；应用按钮原地转圈，与其余课重叠时先确认；都存成当前账号的新版本、可在历史版本恢复，开学日与作息不动，成功的提示条回到发起页显示；本机没有那个学期时说明原因、不联网（[人工决策] 在文件内）。会话卡片与好友课表页共用。
  - share_target_sheet.dart：加密卡片随弹层作用域恢复或撤销。鸿蒙单选好友后可授权系统传送加密卡片。分享弹层 showShareSheet（有面对面时最上面一行「面对面发送」推入面对面页，私信没就绪时弹层照样打开、下面写原因与去处理的按钮；私信没就绪或没有好友时按状态弹确认框，按钮经组合根套的 ShareGuide 直达应用账号页（登录、改为联网）或消息页（开启、加好友、接管、重试），去不了的只提示）：多选好友后逐个发送，每行原地显示状态，失败的可重发；课表页、百宝箱结果页共用。
  - social_dialogs.dart：错误码文案 socialErrorText、列表时间 socialShortTime、单行输入弹窗 showSocialTextInput。
- 今天：
  - today_page.dart：今天页 TodayPage（顶栏高按两行日期在当前字号与字体下量，至少 56、切日不跳；顶栏两侧玻璃圆钮、日期居中：左边拉出侧栏（有侧栏时，三道横线同 Claude，theme 的 CampusMenuGlyph）、右边同步，[人工决策] 在 _layout 的顶栏行；顶栏除日期与星期外显示当前周次「第X周」，长按激活 today_compass.dart 的双半球光感玻璃罗盘，上半圆滑动旋转切周次、下半圆滑动旋转切「日程」卡片与 schedule_week_grid.dart 的垂直「周课表」，展示模式持久保存在 DisplaySettings.todayScheduleMode）：读当前学期的课表与作息按日或按周浏览；同步按钮走 chooseSyncSelection → CampusSync.run → showCampusSyncReport，没同步时正中给「同步课表」；课表页的「去同步」经 TodaySyncRequest 回到这里打开同步范围（组合根创建，[人工决策] 在类上）；含作息来源确认与缺开学日引导；同步中离开时结果暂存、回来再提示；切回本页、回到前台或前台的自动同步记下结果时重读本地，学期、课表版本、开学日与作息都没变时不刷新内容（不整页重排）。顶部「此刻」卡（_ClassNow）显示上课中或下一节，课上完或没课时大字写状态、下面一行预告下一节（以后没课的日子也预告，不放右侧大号时刻，免得像课程卡），没课只在这张卡里说；到点换状态平滑过渡、开课前 15 分钟强调倒计时、开课前与下课前 5 分钟内按秒倒数、剩余时长一律带单位（「1小时29分」「4分59秒」）、倒计时换数字时滚动、上课中此刻点定时漾开；此刻卡能收成一条（11-26 傍晚去掉把手：没有跳转的卡（上课中、下一节）点一下展开或收起，不再看详情；有跳转的卡（课上完与没课、有下一节）点一下照旧跳到那天；所有状态长按展开或收起（带系统长按反馈），卡片上的上下滑一律归页面切日（11-26 晚：同一屏不要两种上下滑）；跳转的卡读屏另有收起与展开两个动作；收起记在显示设置的 classNowCollapsed、重开还是条；收着时开课前 5 分钟自动展开一次；条里「课名 · 教室」放不下时滚动播放，11-27 用户选定，见 theme 的 campus_marquee.dart）（[人工决策] 都在 _ClassNow 上方）；看别的日子时底栏上方居中显示回「今天」胶囊（[人工决策] 见 _layout，显示时也是提示条的锚点）；上课中此刻点的漾开跟云雾同一节拍（[人工决策] 在 _TimeTrack）；单击有课卡弹只读详情（_openCourse）。
  - today_compass.dart：鸿蒙单手握持时盘面、读数与命中圆心同步微偏，拖动时锁住圆心。今天页顶栏长按激活的圆形光感玻璃罗盘 TodayCompassController（[人工决策] 在文件头）：经根 OverlayEntry 浮在最上层并登记 campusOverlayDepth、暂停背景云雾；罗盘居中落在单手拇指舒适区（约 56% 屏高，远离顶栏与状态栏防断触），上方悬浮独立玻璃读数 HUD（显示大号周次、日期区间与 5 周滑动标尺，彻底避开手部视线遮挡）；支持单指长按水平拨动选周 / 下滑快切视图 / 滑入罗盘 1:1 控盘，以及松手或系统 PointerCancel 后自动切入居中留驻态（整屏追踪拖拽不断触、赤道滞回防边缘误跳、拨过本周给予轻震顿挫定位），上半圆 -165°..−15° 单调映射第 1..N 周并标出首末周与本周定位点，下半圆左/右扇区切换「日程」与「周课表」，死区/点外/返回键取消。
  - schedule_week_grid.dart：垂直周课表网格 ScheduleWeekGrid（[人工决策] 在文件头，今天页周课表模式与好友分享课表共用）：吸顶月/星期/日期栏（今日高亮胶囊、点日期切日，非教学范围内日期仅展示不可选）、左侧节次与作息起止时间轴、按本周实际有课最大节次自适应行数（至少 4 节，不被作息表 10/12 节或超出范围的非本周晚课撑出底端空排），并按当前字体族、字号缩放（0.80–1.32×）与本周卡片实测换行高度动态调整单节行高与外框总高（标准字号 4–12 节尽量一屏尽览、调大字号时同步长高保信息完整并平滑滚动）；单遍自绘纵横分割线与上午/下午/晚上作息分隔线、按学期课程去重排序轮转分配 10 组高分离度 OKLCH 色相（同课跨周固定且不撞色，深浅八套配色对比度 ≥ 4.5:1）、非本周空位淡显、重叠课角标与选择弹层、课程块与可选日期格完整挂接读屏 onTap 语义、今日高亮/上课中边框/半透实时时间线统一由 LiveClock 与前台恢复同步驱动（跨午夜不脱节）；独立滚动模式包 ScrollEdgeFade 与底栏安全区留白，嵌入模式（embedded）可放进外层列表。
  - side_drawer.dart 的 SideDrawerPanel 只在本次启动首次打开时写签名，滚动切换 Newsreader，合上或推页立即停。常用排在最近之前并去重。改动见类上人工决策。
  - 下拉搜索到位展开为全屏，弹键盘，退出重置进度。空查询列最近与分组，有内容时搜名字和别名。CampusFogScroll 模糊随转场撤掉，推页先记最近再冻结重排，完全覆盖后合侧栏。
  - quick_entry.dart 提供 QuickEntry 和 QuickCatalog。router.dart 汇总目录，灰度或解锁变化重读。quick_edit_page.dart 勾选即存、拖动排序，暂不可见项留在末尾。用 CampusMove 做换位。
  - today_day_navigation.dart 管上下拖动切日，阈值 64、上限 120。today_date_transition.dart 将日期与正文按同一进度交接，平移内的透明度紧贴重绘边界。
  - course_cards.dart 的 CourseDayCards 共用有课卡和虚线空档，按 classMoment 切状态，时长用 classDuration。开始前突出上课时刻，之后突出下课时刻。留不下六个课名字时把时刻并入第一行。空档按时长对数增高。revealNow 滚到当前或下一节。showCourseDetail 给课表页编辑入口，读屏整卡一句，见 _CourseCardBody。
  - live_clock.dart 的 LiveClock 整分唤醒，后台暂停。测试用 LiveClock.fixed，秒级更新只在真实时钟下启动。date_rail.dart 的 DateRail 按两行实际字宽定格，边距固定，逐项可点可读。
- 课表：
  - schedule_page.dart：鸿蒙离开今天后额外显示跟手返回胶囊，更多菜单可写入系统日历或分享日历文件。课表页 SchedulePage：鸿蒙 API 18 起可在更多菜单打开系统课表卡片预览，schedule_experience_test.dart 校验版本、取消与失败。天、学期、学年三种范围（从学年点进某学期或点「今天」时分段控件同步切回「学期」，当前学期在学年列表高亮，12-09 [人工决策] 在 _openTerm），可设开学日；同一账号会话内经 ScheduleViewMemory 暂存所看学期、范围与日期月周，并结合网关同步热缓存首帧直接原位渲染，管理课程未改动返回时不重复读库（12-05 [人工决策] 在 ScheduleViewMemory）；标题旁写第几周，学期视图打开即展开所看日期的月与周、本周写「本周」（[人工决策] 在 _drilled）；左侧月份周次栏按最宽的一项定宽（Maple 标准字号在 360dp 上放得下），窄屏、大字号下放不下时收成卡片上方的一行横条（semesterRailWidth、semesterRailFits，两条 [人工决策] 在函数上，推荐字号也按它），各周的展开收起是 _Expand（同 Flutter ExpansionTile：收起时各周照旧画着、跟着空位一起收拢，收完才拿掉），横条同左侧栏一样有过渡（切天与学期时展开收起、点月份各周横向展开、选周滑到中间，跨月时滑到点的月份或所看的那周与展开收起同帧同曲线一起走（_StripScroll 在排版时按进度校正滚动位置），点右边的月份不会被挤出屏幕；减少动画时横条与左侧栏的月份展开都直接换），顶栏放不下标题时「今天」只留图标；列表铺到屏幕底边、末尾留出底部安全区，下缘按 CampusScrollFade 淡出；单击有课卡看只读详情、长按展开；无课时段可新增课程或安排已有课程；没同步的学期给「去同步」（onSync）；顶栏只留「今天」胶囊、「管理课程」与⋯（开学日、课前提醒、导出到日历、分享给好友，后两项按注入的服务显示）。
  - text_size_range.dart：字号条的推荐范围（下限是标准 comfortableTextSizeMin，字号条本身最小 80%）：comfortableTextSize 按屏宽与当前字体，用页面自己的改排规则（schedule_page 的 semesterRailFits、course_cards 的 courseCardColumnsFit、schedule_page 的 scheduleTitleFits；今天页顶栏 11-23 起两侧都是圆钮、不再改排）找主要页面保持原排法的最大字号，学期视图左侧栏最先撑不住，所以推荐上限就是左侧栏的上限（[人工决策] 在文件头）；textSizeAdaptations 说明某个字号下哪里会改排；扫描结论记在文件头。TextSizeComfort 是组合根在 MaterialApp.builder 里量的同一个上限（垫一层主题正文样式与页面同口径，屏宽、粗体、字体变了才重量），交给 CampusTextScale 作跟随系统的上限，TextSizeComfort.of 给开发者模式的字号记录取上限与改排处。
  - calendar_export.dart 的 syncTermToOhosCalendar 与文件导出共用时段校验。鸿蒙 SuperXdCalendarExportPlugin.ets 仅在主动写入时申请日历读写权限，按学期替换本机「SuperXD 课表」日程并设置课前提醒。拒权或失败可改用 .ics。calendar_export_test.dart 和 tool/ohos/test_calendar.mjs 验证时间、回退和账户隔离。
  - calendar_export.dart：鸿蒙「分享日历文件」复用导出校验，分享弹层存活时才注册 text/calendar，普通导入不注册。导出到日历 exportTermCalendar：当前所看学期写成 .ics 交给日历应用；缺开学日或作息时说明原因不导出，找不到的节次不猜时刻；文件只放缓存 calendar_export 文件夹（每次先清空），经原生 CalendarExporter.kt 交出（iOS 是 CalendarExporter.swift：快速查看预览这份日历，在里面「全部添加」导入，是否给出这个按钮要真机确认）。交付函数可注入（openCalendar）。
  - reminder_dialog.dart：鸿蒙分开显示通知授权、代理提醒额度和实况窗权益，额度不足时显示实际安排条数并保留关闭入口。首次读取失败结束加载。课前提醒设置 showReminderSettings：开关、提前时间与状态栏胶囊按学期保存（系统有实时更新才给胶囊开关），状态行如实显示安排结果，需要处理的给「开启通知」「准时提醒」「开启胶囊」。
  - schedule_calendar.dart：课表页月份轨道与周次轨道的纯函数。
  - schedule_editor_page.dart 按课名合并教学班，按需建列表。热缓存和库结果相同不重绘。点卡编辑，⋯ 删除可撤销。提供新增、清空、建空课表和历史入口。
  - course_editor_page.dart 整门共享课名与学分，教师和地点按时段编辑，保存按教师拆回。点时段直接改，复制和移除进菜单。快捷选周仅高亮完全匹配项，见 _SlotDialog 与 _weekGrid。
  - schedule_history_page.dart 的历史时间线按日期分组、序号游标分页，区分同步、手改和恢复。先预览新增、删除、回改，再带当前 head 恢复。
  - term_start_dialog.dart 设置开学日。iOS 和鸿蒙用系统日期，成功提示首周日期，失败弹窗。
- 成绩：
  - grades_page.dart 的 GradesPage 只同步成绩。GradesViewMemory 按账号代次保留范围、学年、学期、模式和筛选，热缓存首帧原位渲染。切换时预读目标本机数据，淡出到底再换。学期名按名称去掉学年，不依赖教务代码。
  - 搜索仅局部刷新，筛选、排序在弹层即选即生效。列表按需构建，分数靠右，不及格明确标注并用警示色。见 _filterLabel、domain/grades.dart 的 gradeFailing。绩点缺失写「—」，明确无成绩只画空状态。详见 _summaryFigures、_emptyGrades 与 _details。
- 学业：
  - academic_catalog.dart 在 academicFeatures 登记稳定路径、名字、图标及构造器。AcademicHost 由路由传入网关、会话、同步、提醒、分享与视图记忆。同步步骤只在 application/campus_sync.dart 的 campusSyncSteps 登记。
  - academic_page.dart 汇总当前学期、周次、最近同步和待处理课表。同步与今天页共用选择、合并和作息来源确认。这里是自动同步设置的唯一入口。前台同步结果更新时只重读本机。
  - sync_records_page.dart 列手动与自动同步历史，成绩通知直达。详情按类别显示变化、未变项或待处理入口。撤回须确认，基于当前 head 将同步前课表存为新版本，见 domain/sync_record.dart。
- 同步：
  - sync_selection_dialog.dart 默认读本地学期，手动刷新才联网。学年和内容均支持多选。
  - sync_merge_page.dart 区分逐项合并和整份替换，只默认勾选仅教务修改项。无勾选保留本地，替换与删除先确认。无差异直接用教务。页面只返回选择，落库前校验结果，见 domain/auto_sync.dart。
  - 手动 resolveScheduleSync 退出保留本地，未读到本机课表时暂存。showHeldScheduleSync 弹前重读暂存，返回即稍后处理。账号销毁时也要交回结果，不能挂起同步。
  - auto_sync_dialog.dart 点选即存开关、间隔、学年和内容，至少保留一项。上次自动时刻从记录读取，运行、失败和暂停如实显示。
  - campus_sync_dialogs.dart 的 showCampusSyncReport 列本轮变化与未处理项，可重登或重同步。限流时说明稍后再试，不给立即重试。chooseBellsSource 负责跨学期作息确认。
- 账号与设置：
  - login_page.dart 登录与切换账号共用。换学校或所选学校被删时清密码并取消记住，保留学号和同意。ADAPTER_CONSENT_REQUIRED 经授权后同组输入只重试一次，拒绝即停。学校选择见 school_pages.dart，决策见 _setSchool 和 _consent。
  - 登录按钮常亮，缺项原地说明。下方同意行整句读屏、可点勾选，协议与政策整组换行。支持自动填充、验证码和记住账号确认，未登录仍可进百宝箱、游乐场、关于与法务。
  - school_pages.dart 的 SchoolPickerPage 按目录间隔检查，按校名、简称、首字母或自填地址搜索。可用、需下载和暂不可用按首次出现分组且顺序稳定。显示来源、审核、维护者、大小与不可用原因，本机插件标未审核。下载、进度、取消都留在原行。
  - 需要新版才支持的学校若已有待同意候选就直接展示说明。授权后才选中，拒绝留在本页。高对比度才画对勾。自填项删除先确认，在用时写阻止原因，适配已删仍允许移除学校。
  - SchoolAddPage 显示账号交给谁、教务和插件固定地址。失效适配改回首项并提示，保留输入。校验错误就地完整显示，添加后直接选中。只通过 EduSchools 和 EduPlugins 操作，插件入口见 edu_plugins_page.dart。
  - account_dialogs.dart 的 handleLoginChallenge 串联验证码和强制改密。主动改密按能力开放，可刷新验证码，见 edu_password_ui_test.dart。LegacyImportGate 负责旧数据认领，askEduPassword 供记住账号和换适配核对密码。
  - account_page.dart 的教务账号卡显示学校、学号和班级。关闭记住立即删凭据，重开先核对密码，有未同意插件先授权再核对。旧数据存在才显示导入。切换与退出经会话处理，应用账号只从「我的」进入。
  - _adapterRows 区分内置和插件，注明账号当前版本、审核、不可用原因和下次同步待切版本，跨主版本须重登。切换同源适配重新核对教务密码。回滚确认区分继续用当前版、换到较新版和恢复旧版。
  - app_account_page.dart 处理独立应用账号，见 domain/app_account.dart。未登录或仅本机时仍可读已有信与奖品。凭据格式先在本机校验。登录、注册、找回和扫码分开。恢复码分组显示，经 sensitive_clipboard.dart 复制，点「我已保存」才关闭。
  - 换恢复码、退出、注销、仅本机和删除游乐场与积分均先确认。仅本机保留登录、暂停管理。仅本机或未登录只删本机娱乐数据。已登录时按服务能力显示诊断包，退出、注销和删除各自独立。
  - app_account_join_page.dart 新机出示五分钟有效的二维码、六位核对码和倒计时，三秒询问一次。刷新或离开作废票据并恢复亮度。approveAppAccountJoin 批准前展示机型、属地、核对码与非本人勿确认，见函数上决定。
  - sensitive_clipboard.dart 经 SensitiveClipboard.kt 标记敏感并在一分钟后核对原内容再清，失焦等回来。iOS 见 AppDelegate.swift，只放本机并到期清除，实机待核。缺通道回退普通复制。决策见 domain/app_account.dart。
  - diagnostic_uploads_page.dart 打开才按应用账号联网列诊断包，展示编号、时间、大小和保留期。可复制编号，确认后连服务器包和记录一起删。见 domain/diagnostic_upload.dart。
  - appearance_page.dart 的字号条默认跟随系统并限制到推荐上限，见 text_size_range.dart 和 local 的 textSizeMin。拖动只预览，过档轻震、越上限重震并解释改排。松手保存，取消或读屏调节停止后补存，离开时保存剩余预览。改字号与字体用 CampusAnchoredScrollController 保持锚点。
  - 字体预览由 tool/font_previews.dart 预制。系统字体明确用平台默认族。衬线包见 domain/font_pack.dart，原地下载、取消与重试，成功才切换。缺包暂用 Maple，删使用中字体先确认并回退。设置即时生效，DisplaySettings 串行落盘。
  - 玻璃自动、完整、简化、关闭四档，限档时选完整解除限制。显示自检见 campus_glass_probe.dart，iOS 不显示选项。自定义壁纸只走系统选择器。
  - image_copy_pick.dart：通用取图 pickImageCopy 与多选 pickImagesCopy，返回副本路径与 discard；只删插件这次新留在缓存里的副本，鸿蒙也清理拍照取消时预建的文件。壁纸、相册识别二维码共用，并经组合根注入百宝箱。
  - developer_page.dart：鸿蒙演示页的分享也随可见作用域切换。开发者选项 DeveloperPage（开关（关闭时装了本机教务插件就写明会停用；签名发布的不跟开发者模式）、日志卡下面的「教务插件」入口（组合根给了插件编排才有，从 edu_plugins_page.dart 的 EduPluginsScope 取；下面一行写本机插件个数）、日志导出与清除、上传诊断包（配了中转才有；每次先确认写明内容、去向与保留期，按钮上原地显示加密中与上传百分比，传完换成诊断编号、点了复制，记到了应用账号下时提示条写明，人工决策见 domain/diagnostic_upload.dart）、复制诊断摘要、连电脑的拉取命令 developerPullLogsCommand（安卓 `adb pull`，原生鸿蒙映射为 `hdc file recv`）、性能浮层、节日预览（播登记的每一次节日动画与两种红包揭晓，不改日期、不抽签）、运行环境、原生鸿蒙专属「鸿蒙底栏对比」（真机同屏 A/B 对照原生 `HdsTabs` 与自绘 `DragNavigationBar`）；关闭开发者模式删开发者模式日志）、日志查看 DeveloperLogPage（全部或错误、错误按种类合并写出现几次、搜索、点开看全文与复制）与悬浮开发者工具 DeveloperOverlay（开发者模式下浮在所有页面上、可拖动贴边，点开可标记当前页面与一句说明、查看日志、导出、进开发者选项；自带一层 Overlay，开关时不改页面的父级结构，按钮用轻量高透实色圆钮避免顶层无分组模糊拖慢全应用光栅，性能浮层也画在这层里、不用 MaterialApp 的开关（那个会给整页加一层 Stack、换父级重建），[人工决策] 在类上）。
  - edu_plugins_page.dart：鸿蒙只分享固定的公开适配教程链接。鸿蒙导入后只清理选择器副本。教务插件（[人工决策] 在文件头：17:58:14 是 P3 的开发者页，22:47:01 是 P4 合成一页与三处入口，12-04 15:27:04 是 P5 的投稿入口）：作用域 EduPluginsScope（组合根套在导航器外面）；入口显隐 eduPluginsVisible（装着签名插件、目录里有插件或开着开发者模式，选择学校页与教务账号页用）；授权说明 showEduPluginConsent（底部弹层：插件名、版本、维护者与审核（本机插件写维护者与「本机安装，未审核」），一句学号和密码会交给插件，能连的地址原样写协议与路径（$school 写所选学校的教务地址并列它的地址）、能读的 cookie，新版本多出来的标「新增」；按这次给人看的 digest 同意，权限变多的新版本同意时由编排重新下载、核对后换上，已装的版本没同意过时按第一次用写、不标新增（外部审查 2.3），这时按钮的位置原地显示进度与取消、不让关弹层（取消不弹窗、留在说明里，旧版照用）；插件中心点的更新另写不同意就继续用旧版）；列表页 EduPluginsPage（打开时让目录按一小时间隔检查；「已安装」「可下载」两组（只有一组时不写组名），这一页开着时每个插件留在第一次出现的组；已装的写教务系统与版本、维护者与审核（本机的写「本机安装，未审核」）、下架或要新版应用写原因，有新版本写「待同意」或「待更新」，「更新」放在文字下面（updateEduPlugin：待同意的先看授权说明；待更新的先下载，权限变多再问，后台已下好多要权限的候选时直接问（eduCandidate：只认多要了权限的候选，主版本更新没多要的照常下载换上），换上主版本不同的提示要重新登录）；可下载的写大小（不满 1MB 按 KB，eduSize）与维护者，点了在那一行原地下载（进度、取消），装好先弹授权说明；最下面一行小字写目录检查时刻，没查成写一句（原因只在开发者模式下写）；本机插件、列表末尾一行「写一个插件」（外链样式同关于页「源代码」，打开适配仓库的教程 eduPluginTutorialUrl，打不开写出地址）、页底「从文件安装」（文件图标 CampusIcons.installFile；先说明本机插件未审核、登录时能拿到学号和密码，再经系统选文件（file_selector，不按类型过滤，超过插件包上限的不读），装好直接进详情，失败原样写编排给的原因）只在开发者模式下）；详情页 EduPluginDetailPage（有新版本时一张卡写多要了什么或要重新登录、给「查看并更新」或「更新」，下载中原地显示进度；权限：能连的地址原样写出协议、端口与来源里的路径，路径前缀写「这个地址下的全部路径」或「只限…开头的路径」，与能读的 cookie；信息（来源、维护者、上一版本等）；有上一版时「回滚到 x.y.z」（rollbackEduPlugin，先确认，教务账号页共用；上一版比现在的新时写「换成 x」，eduRollbackLabel，12-04 [人工决策] 在函数上）；开发者模式下「自检」原地转圈，通过只写插件本身检查通过、没有联网，与运行日志；最底下单独一组红字删除、带图标，先确认、还有账号在用时原样写原因）；运行日志页 EduPluginLogsPage（最新在上，只在内存里）。只经 application 的 EduPlugins 与它的签名分发 EduDistribution。学校列表里插件学校的「本机插件，未审核」一行、原地下载进度 EduDownloadProgress、只读提醒 EduAttention 与组名 EduGroupTitle 也从这里取。
  - developer_notes_page.dart：开发者的话（人工决策见 domain/developer_note.dart）：列表页 DeveloperNotesPage（从新到旧、没读的标小圆点、下拉刷新、没有信时写「还没有内容」；标题均衡折行）、读信页（标题、正文原样显示可复制、落款写日期）与弹出的信 showDeveloperNoteLetter（玻璃弹窗里读全文，还有别的没读时多一个「查看全部」）；点开一封即记成读过。什么时候弹由组合根按打扰时机决定（application/app_moments.dart）。信的附件按类型取 NoteAttachmentScope 里组合根登记的渲染（app_shell.dart 登记 reward），没登记或返回空的不显示。
  - festival/reward_attachment.dart 按活动和应用账号检查资格。未登录引导登录，没资格不显示，领取原地等待，领过再问服务器。活动结束、未抽中、批次用尽与天数不足区分说明。
  - festival/festival_stage.dart 的 showFestivalCelebration 走独立浮层，不改下层转场和弹窗深度。点击或返回淡出，减少动画时用静态问候。festivalSystemOverlay 保持浅图标和透明导航栏。见 domain/festival.dart。
  - festival/festival_catalog.dart 按每次节日登记唯一且稳定的编号、场景和主题。由维护者指定后再加。未登记主题用 reward_glow.dart 的默认流光卡。
  - festival/festival_reward.dart 管星尘开启和奖品卡。点开后按口令或二维码提供复制、保存及支付宝入口。减少动画或从我的红包再看时直达卡片，无粒子和震动。支付宝链接未在真机验证。主题选择见文件头。
  - festival/reward_kit.dart 提供 RewardTheme、RewardPalette、RewardSurface、RewardLook 与 RewardScene。按 CampusTone 取色。shaders/reward_aurora.frag 由 RewardShaders 缓存，未就绪走退路。RewardSprites 在 CPU 生成像素再上传，未加载不画粒子。
  - festival/reward_card.dart 的 RewardContainer 允许外圈流光溢出，内容卡高至少为宽的 1.3 倍。口令置半透明白框，二维码白底，节日名有宋体包时才用宋体。
  - festival/reward_glow.dart 以种子和相邻色相产生默认流光。festival/reward_stardust.dart 画星尘盘、发光核心和蓄力收放，粒子用 drawRawAtlas 批绘。
  - about_page.dart 使用测试期图标 assets/app_icon.webp，汇总版本、更新、法务、开屏画作、开源许可、源码和反馈。连点版本七次开开发者模式。按注入能力显示入口，新版安装 14 天内未反馈才给新版本反馈，见 app_feedback_dialog.dart。
  - painting_splash.dart 的 PaintingSplash 贴底铺画，只缩小取样区域推近，顶边渐隐至天空。只显示应用签名，按明暗选择墨色。paintingSplashImage 按实际像素解码，系统启动颜色与遮罩见 MainActivity.kt、styles.xml 和 painting_ui_test.dart。
  - dynamic_splash.dart 的 DynamicSplash 与 DynamicSplashReplayRoute 实现「穹境画卷」限时动态开屏：以极夜冰蓝与采样天幕无接缝融合 16:9 静默 H.264 视频（顶/底三次缓动羽化避开底部书法字）、全屏 120fps 落雪光尘、冰金微光 SuperXD 签名与 SPRING 副标、环形进度跳过胶囊，支持减弱动画与解码异常无感回退静态关键帧，并保持 Offstage/TickerMode 与 onRevealProgress 联动原生底栏。
  - SplashBootstrap 配置的两阶段启动在起笔前静默预挂就绪主应用，慢设备延后。就绪前点按或超时仍保留可见等待，失败进入可重试状态。挂载回调避开构建期。Offstage 与 TickerMode 隔离下层，先放出一帧再溶解，结束移除开屏并调 onGone，不重建应用。时间参数及减少动画见类上决策。
  - splash_signature.dart 用 Hobby 曲线、倾角和书写节奏生成连笔 SuperXD。改字形只改节点，SplashSignaturePainter 按长度推进，圆头线宽随签名缩放。
  - paintings_page.dart 按用户顺序展示，允许勾选和拖动即存，至少一幅参与开屏。保存进度和成功原位呈现，点图放大全屏、双指缩放、点按或返回缩回。见 domain/painting.dart。
  - app_update_dialog.dart 的可选更新能稍后或跳过，用户点更新才下载，核验、授权与安装原地切换。强制更新不可关闭。
  - legal_page.dart 对应 /legal/service 与 /legal/privacy。正文用 CampusProse，鸿蒙进场分段绘制，更新日期数字和单位不拆。隐私政策按功能写接收方、存储和删除。学习通看第七节，附录依次列第三方、权限、期限、iOS 和鸿蒙差异。服务端共性只在首节写，期限与上限只在附录三写。
  - 改处理方式、SDK、权限或上限时同步正文、附录和 legalUpdated。实质变化递增 legalRevision 并更新 legalChanges。首次由 askLegalConsent 征同意，拒绝二次确认后退出。更新用 showLegalUpdateNotice，点「知道了」才算已读。鸿蒙首次附迁移说明。决策见文件头及函数，守护见 legal_page_test.dart。
  - app_feedback_dialog.dart 要求明确选择好用与否，附言可选且最多 200 字。原地等待，成功回关于页提示，失败写原因。见 domain/app_health.dart。
  - licenses_page.dart：全部依赖许可 CampusLicensesPage 与应用署名 GalaxyousAttribution。
  - third_party_page.dart 按段懒载 assets/third_party_notices.txt。鸿蒙进场分片绘制仍允许整段选择，见 about_page_test.dart。

# 关键规则

- 异步结果写界面前先检查 mounted，涉及账号的再检查 isAccountCurrent；遇到 SESSION_EXPIRED 交给 onSessionExpired。
- 分支页用 TickerMode 判断是否可见；今天分支重新可见时只刷新本地数据、不联网，并展示暂存的同步报告。
- 页面通常只读本地，联网由用户发起。成绩页只同步成绩，刷新学期需点击。自动更新与已启用的自动同步由组合根或后台任务触发。私信由 SocialService 前台长轮询收取，refresh 同步通知，禁止在构建期间调用。
- 好友分享的课表可查看、对比，写进自己的课表只经 schedule_import.dart（用户确认后存成新版本）；视频交给百宝箱重新解析，首次使用来源仍由本人同意。
- 今天页只读课表，编辑入口只在课表页；课表页的有课卡与空档只在长按时展开，今天页单击有课卡看详情。
- 弹窗统一走 showCampusDialog 系列：确认用 showCampusConfirm，提示用 showCampusNotice，耗时操作用 showCampusWaiting。setState 回调不得返回 Future。
- 切日、底栏拖动等手势：拖动中只预览不提交，正常松手和系统取消分别处理；方向或手势类改动先对照 today_page.dart、today_day_navigation.dart 的人工决策，以及记忆里被否决的视觉方案。
- 「甲 · 乙」按项换行用 DotSeparatedText，单行显式 maxLines: 1，见 code_conventions_test.dart。
- 面向用户的节次、学分与时刻只用 domain 的 periodLabel、creditLabel 与 formatCampusRelative，页面不自己拼「第x–x节」或带秒的时间。
- schedule_calendar.dart 的 semesterDays、weekDates 只有测试在用，删除前先改测试。

# 测试

- today_compass_test.dart：鸿蒙罗盘安全偏移、拖动时圆心不移和订阅释放。schedule_experience_test.dart 覆盖跟手回到今天。

- 今天与课表：side_drawer_test.dart（今天页顶栏与三道横线、按钮与右滑拉出、点压暗处与返回关上、常用默认与编辑（勾上取消时滑到新位置、空了的分组标题淡出）、最近、下拉进搜索与搜索结果、按返回退出搜索后圈从头算、签名跟着滚动换成 Newsreader、从侧栏打开页面后合上、入口目录的显隐、常用与最近的规则与本机记录）、today_navigation_test.dart、today_date_transition_test.dart、schedule_experience_test.dart、schedule_editor_ui_test.dart、schedule_calendar_test.dart、course_clock_performance_test.dart、calendar_export_test.dart。
- grades_ui_test.dart、sync_ui_test.dart、sync_merge_test.dart、academic_test.dart 检查成绩、同步与冲突、自动设置、待处理和撤回。
- navigation_drag_test.dart、shell_layout_test.dart 验证分支、底栏和平台切换。form_spacing_test.dart 使用 form_layout_support.dart。排版、文案和字号改动跑 text_layout_test.dart，text_fit_support.dart 扫描 360dp 大字号、宋体粗体和 411dp 标准下的裁切及孤字。
- school_pages_test.dart 查选校、换校清密、自填校验和在用不可删。edu_password_ui_test.dart 查改密和验证码。
- appearance_settings_test.dart、wallpaper_test.dart、legal_page_test.dart、about_page_test.dart、app_update_ui_test.dart 查外观、协议、许可与更新。painting_ui_test.dart 查预挂、首帧溶解和顺序调整。
- app_account_test.dart 查注册、恢复码、扫码批准、诊断包、联网偏好与删除边界。account_lifecycle_test.dart 查账号入口、切换、节日、新信和游乐场门禁。
- festival_test.dart 和 reward_sprites_test.dart 查舞台、红包、信件附件、按钮和贴图。nearby_ui_test.dart 查面对面状态与分享。
- social_ui_test.dart、share_card_test.dart 和 schedule_merge_test.dart 查接管、换设备、分享引导、卡片、好友课表合并及替换。
- developer_mode_test.dart 查诊断包授权、状态与编号。edu_distribution_ui_test.dart 查目录分组、下载取消、授权重试、候选版本、切换和回滚。edu_plugins_ui_test.dart 查本机导入、权限与目的地、文件上限、删除、自检与运行日志。
- qr_scan_test.dart 查权限、模式、去重、超时提示、手势、测光与生命周期。qr_tracking_test.dart 查选码、限幅、坐标和手动接管。qr_decode_test.dart 查真实模型、候选、限频和关闭，使用 qr_distant_blurred.png、qr_small_candidate.png、qr_tiny_candidate.png、qr_tight_edge.png 合成样本。
- qr_exposure_test.dart 查偏心过曝、明暗区分和收敛。AmbientLight.kt 与夜间真实效果只认设备测试，tool/qr_night_sim.py 供离线比较。
- 页面测试的合成数据网关是 fixture_campus_gateway.dart（读 assets/fixtures）。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/page
- 决策按功能查对应文件。重点看切日与底栏手势、课程编辑与导入、成绩汇总、同步中止、账号与旧库、法务、字体与壁纸、开屏、私信、节日、更新和扫码曝光。
