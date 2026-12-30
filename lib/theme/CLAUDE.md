# theme 主题与通用视觉组件

定位：全应用共用的主题、配色、动效、玻璃材质和弹窗转场。只依赖本目录，唯一例外是日志出口 domain/campus_log.dart，不感知任何业务。设计语言见 UITEMP/design_language.md。

# 文件职责

- 色彩与主题：
  - campus_palette.dart 的 CampusPalette 定义雾蓝、藕粉、暮紫、燕麦各自的深浅色。默认值见 local/display_settings.dart 的 defaultPaletteId，Android launch_background 与 iOS LaunchBackground 要一致，见 appearance_settings_test.dart。
  - unreadMark 用于内容行的未读圆点，普通底与选中底对比度至少 3:1。带白字的底栏角标仍用 dangerFill。
  - accent 用于控件，与文字 primary 分离。dangerFill 用作破坏性底色。accentText、navAccent 和 attentionText 在对应实际底色上对比度至少 4.5:1。attention 用于只读插画，文字、图标和小点用 attentionText。tagColors 序号持久化，只能追加。
  - campus_tokens.dart 统一 CampusFontSize 与 CampusGap。新代码优先用令牌，theme 外的字号与间距字面量只减不增，由 code_conventions_test.dart 守护。
  - campus_tone.dart 提供 CampusTone，按 OKLCH 分调明度、彩度和色相，超 sRGB 则降彩度。红包主题和汉诺塔共用。
  - campus_theme.dart 的 campusTheme 生成 ThemeData，按钮显式带应用字体。AppBar 返回与 16 边距对齐、标题从 56 起。OutlinedButton 和 TextButton 用中性胶囊，输入框对卡片底至少 3:1，聚焦主色加粗。选中框白勾。
  - campusFieldGap 随浮标字号留空，campusSystemOverlay 保持系统栏透明。CampusScrollBehavior 弹性回弹、不拉伸玻璃，iOS 拖动收键盘。按压整块变暗不用水波。CampusBackground 仅作兼容。
  - campus_icons.dart 映射 Lucide（含教学评价 evaluation 与暂存 saveDraft）。反选用 invertSelection，与 replaceSchedule 共用替换图标及系统符号。CampusIcon 负责静态图标和 iOS 返回尖角，CampusMorphIcon 仅切换时挂形变。启动用 configureCampusIcons 与 precacheCampusMorphIcons。CampusMenuGlyph 自绘两长一短的侧栏图标。
- 模块共用组件：
  - campus_module_bar.dart 的 CampusModuleBar 处理返回、多选关闭和无痕图标，操作触区与视觉尺寸见类内决策。CampusModeTitle 按两种模式较长名称量宽，余宽不足切短名。CampusBarSearch 复用页面控制器与焦点，外壳接管返回时关闭 handleBack。
  - campus_tabs.dart 的 CampusTabs 按选中字重量宽，放不下时横滚并居中。PageController 驱动下划线，减少动画时只跟随选中项。
  - campus_setting_row.dart 的 CampusSettingGroup 统一组内列表与开关留白，长列表用 sliver 按需建行。CampusSettingRow 长状态折到下方，subtitleWarning 可标示异常摘要，忙碌和不可用时禁用操作，破坏操作省略导航箭头。
  - campus_metrics.dart 的 CampusMetrics 按最宽指标整组改排。嵌入已有卡片用 content，读屏可提供完整值。
  - campus_empty.dart 的 CampusActivityEmpty、CampusIllustratedEmpty 和 CampusActionCard 提供图标空态、扇形插画和行动卡。书架单独复用插画。
  - campus_section_header.dart 的 CampusSectionHeader 提供分区标题、数量与行尾操作，漫画日期头复用默认样式。
  - campus_batch_bar.dart 的 CampusBatchBar 与 CampusBatchButton 作为 CampusNavigationBar 的 replacement，共用悬浮栏面板。
  - campus_swipe_action.dart 的 CampusSwipeAction 左滑仅露出按钮，点按与读屏共用操作回调。
  - campus_skeleton.dart 的 CampusSkeletonGroup 通过 loading 切换骨架与内容，控制延迟和最短停留。CampusSkeletonBox 共用整组节拍及读屏标签。
- 背景：
  - campus_hero_backdrop.dart 的 CampusHeroBackdrop 复用封面提供者，取首帧缩略图做模糊与对比度保护。高对比度或缺图时只用主题底色。见 anime_ui_hero.dart。
  - campus_background.dart 在 MaterialApp 上方只跑一份 CampusAtmosphere。CampusFogBackdrop 提供柔雾贴图及缩放系数。开浮层、转场、拖动、滚动和后台时暂停，空闲满 idleAfter 停止，恢复从同一相位继续。决策见 _ticking。
  - 云雾走 campusDecorTick，共用 AtmosphereCache。shaders/campus_fog.frag 单遍生成封顶 480px 贴图，未就绪回退 Canvas。iOS 以 10 位贴图和 shaders/campus_fog_blit.frag 在上屏时抖动，安卓在离屏时抖动。避免多层渐变叠出网格。
  - CampusWallpaper 按色调网格覆盖，高对比度隐藏。切换前按屏幕大小预解码再交叉淡化。FrostTexture 批画颗粒。CampusBackdrop 只在入场和转场垫同相位副本。恢复首帧轻暖层放 overlay 槽位。
  - wallpaper_tone.dart：壁纸色调网格 WallpaperTone（导入时解码成小图记每格最暗最亮像素）与可读下限 wallpaperVeilAlphas、wallpaperVeilAlpha：叠在最不利的像素上，正文、次要文字和主色文字都不低于 4.8:1。改动后要在模拟器上用高反差测试图复测。
- 动效与转场：
  - campus_motion.dart 的 CampusMotion 管装饰动效，减少动画、后台、不可见、路由被遮住及省电时停。campusDecorTick 按 50ms 共用节拍，仅有监听时计时。云雾空闲不影响此刻点的漾开。
  - campusInteractionActive 表示转场、切栏或侧栏移动，暂停云雾并让后台调度避让。campusDecorPaused 用于静态遮挡，只停装饰。CampusSlideMotion 与合并包装 CampusSlideScope 同步滑动与渐隐贴图（横向 PageView 须套 CampusSlideScope），campusSpringCurve 是无回弹转场曲线。
  - CampusFirstFrameVsync 在 offstage 预布局时冻结起点，限制起步帧步长。具体补偿与刷新率条件见 holdWhile 及类内判断。
  - campus_transitions.dart：统一时长（进入 360ms、返回 320ms、弹层 300ms；iOS 的页面推入与返回是系统的 500ms）与全部路由、弹窗：
    - 页面统一用 campusPage 和 CampusPageRoute，开发者模式按页面类名记推入和返回。新旧页并排平移，鸿蒙交接边与裁剪按同一进度对齐物理像素。_CampusCoverRoute 预布局时进度归零，避免首帧白闪。
    - 返回尾段紧接推入时同步三层覆盖和裁剪。退场及跟手返回开始时刹停惯性列表。上层有弹窗或弹层时垫同相位背景快照，停稳撤掉。
    - 跟手返回 _CampusBackGesture 只让最前面的页面响应，不用路由自带的 handleCommitBackGesture（它会把进度重置到 1 再倒放）。
    - iOS 的 _IosPageSlide 新页带左缘阴影，旧页左移三分之一并压暗，转场垫背景副本。_IosBackSwipe 任意位置右滑返回，内层横向手势优先。内嵌网页和地图等原生视图自行用 EagerGestureRecognizer。决策见 _IosPageSlide。
    - CampusEntryFade 是按代次重建的账号应用入场（盖背景副本淡出）。
    - showCampusNotice、showCampusConfirm 共用 CampusGlassDialog，破坏性主按钮用警示红。按钮至多两项且均放得下时等宽并排，否则竖排且主操作在上。日期选择器例外。常规弹窗单遍有界排版，紧凑等待框才用 IntrinsicWidth。
    - CampusDialogRoute 遮罩只压暗，保留面板玻璃。法务和模块同意弹窗用 waitForCampusRouteSettle 等页面或切栏落定。弹窗与弹层经 CampusOverlayDepthRoute 记深度。
    - showCampusToast 在根 Overlay 同时只放一条。CampusToastAnchor 只包常驻底栏或按钮。胶囊可点、横划或下划关闭，按住暂停，四周点穿，进出不裁阴影。读屏开着时有操作的提示不自动消失。新页面或浮层出现时收起，正常操作后用 hideCampusToast 撤过时提示。
    - showCampusSheet 用 CampusSheetPanel。短内容贴合，默认约 62% 屏高，轻点或上拉指示条展开至 88%。键盘出现时解除半高上限并整体上移，决策见类上。需要预览底层内容时可用 modalBarrierColor 调整遮罩。
  - animated_branches.dart 的 AnimatedBranches 保持分支状态，进出两页并排平移，iOS、减少动画与被覆盖时直接切换。人工决策见 didUpdateWidget。
  - campus_navigation_bar.dart 的 CampusFloatingBar 统一悬浮栏位置、宽度、提示锚点和底部占位；CampusAdaptiveNavScope 与 CampusAdaptiveNavigationBar 统一多栏子壳在 iOS 26+ / 鸿蒙 API 23+ 原生底栏与自绘悬浮玻璃底栏间的切换及多选操作条平滑替换。CampusBottomBarMask 只画点穿的背景色渐变。CampusNavigationBar.heightOf 含内边距，字号例外见主壳决策。
  - CampusNavigationBar 按 CampusNavItem 等分，图标形变与读屏选择态随提交，跨栏预览只更新两项。光随指动与果冻物理沿用主壳的人工决策。
  - campus_side_drawer.dart 的 CampusSideDrawer 支持按钮、右滑开启，跟手平移，按位置和速度以临界阻尼收尾。未合拢时裁剪壳页和遮罩，完全打开只持有 campusDecorPaused。点击余下页面、左滑或返回关闭。expand 全屏先收回，shift 同步原生底栏，dismissWhenCovered 在完全覆盖后合上。
  - campus_rolling_text.dart：数字滚动 CampusRollingText（同 iOS 实时活动的数字过渡）：只有变了的位滚动，倒数时方向相反，位按右对齐，减少动画时直接换；可带 strutStyle（数字和小一号的单位排一行、按单位那行定高时用，今天页此刻条）。
  - campus_marquee.dart 的 CampusMarquee 只让放不下的单行文字滚动。停留后匀速首尾相接，达到 rounds 停在开头。宽度、内容或动效资格变化时重置。静止渐隐末尾，禁用动效时用 child 或省略。
  - campus_refresh.dart：下拉刷新 CampusRefreshControl（基于 CupertinoSliverRefreshControl），放在 CustomScrollView 第一个 sliver，指示器是曲线动效、至少停留 600ms。
  - campus_loading.dart 提供 CampusLoader、CampusLoading、CampusLoadError、CampusBusyContent 和 showCampusWaiting。过 campusLoadingDelay 才显示，联网等待超过 8 秒说明对象。失败原处可重试，等待弹窗跟随已有任务收尾。
  - campus_loading.dart 的 CampusReloadGuard 用于同一对象回读，保留文字与滚动位置，阻止指针、键盘与读屏点击。首次加载和首错重试先显示加载态。
  - curve_geometry.dart：三种闭合曲线的几何与按弧长预采样。改编自 math-curve-loaders，不随项目以 GPL 再授权，见 assets/third_party_notices.txt 与文件内人工决策。
- 玻璃：
  - native_glass.dart：鸿蒙播放器通过 setOhosCinemaLandscape 传达横片全屏意图，WindowOrientation.ets 按设备形态和窗口状态决定方向。系统组件按能力分流（[人工决策] 见文件头）：campusIos、campusOhos 分别识别 iOS 与鸿蒙，campusNativeOverlay 兼容原有引用、用于同步外观。campusNativeMenu 与 campusNativeAlert 仅 iOS 使用（17.4 起用 UIMenu，确认和提示用 UIAlertController），鸿蒙与安卓使用 Flutter 锚定菜单和玻璃弹窗。campusNativeDatePicker 保留 iOS 系统日历与鸿蒙系统滚轮（确定和选中文字跟随强调色，取消跟随深浅色）。campusSystemTabBar 在 iOS 26+（Liquid Glass）与 HarmonyOS API 23+（外挂原生 HdsTabs 悬浮沉浸光感 + 智感握姿左右跟手，API 版本经 campusOhosApiVersion 读取，启动时由 materialInfo 校准并通知已挂载的底栏、测试用 debugCampusOhosApiVersion）为真，iOS 16–18 与鸿蒙 API 17–22 自动回退自绘悬浮玻璃底栏。外观同步 NativeAppearanceSync（系统组件与状态栏跟应用的深浅色与控件激活色，组合根套在 MaterialApp.builder 里，鸿蒙单独传递 ThemeMode 并在跟随系统时解除原生颜色覆盖，dark_mode_test.dart 覆盖同色、异色切换）、低电量模式 nativeLowPower（iOS 低电量、安卓省电模式与 HarmonyOS 电源模式，组合根启动时经 watchNativeLowPower 要一次，之后原生在开关时发来；安卓侧是 PowerSave.kt，鸿蒙侧是 SuperXdNativeUiPlugin.ets）与 Surface 唤醒信号 nativeSurfaceWake（安卓侧 ResumeSurfaceGuard.kt、鸿蒙侧 EntryAbility onForeground 经同名通道 superxd/native_ui 发送 surfaceWake，Dart 侧立即调用 SchedulerBinding.scheduleForcedFrame() 并唤醒轻帧预热，打破白屏死等）；系统底栏 NativeTabBar（主壳、漫画与动漫五栏共用，支持自定义 dotColor、active 开关与离屏/浮层深度 campusOverlayDepth & campusOverlayMountedDepth 自动撤下）：原生 UITabBar / HdsTabs 直接挂在 Flutter 视图上（不是平台视图，玻璃取样的是下面 Flutter 画的内容），本组件逐帧把壳页进出转场（鸿蒙按 campusSpringCurve 全宽滑移、iOS 按 CupertinoPageTransition）、侧栏推开的 shift、新页面左边缘与显隐交给原生，自己只放一排读屏按钮，高度由原生排好后报上来；另有感知路由代理切轨的双向曲线包装 CampusRouteCurve（两端页面转场与系统底栏共用，消除返回尾段紧接推入时反向曲线锁死）。原生侧在 ios/Runner/NativeDialogs.swift、NativeGlassViews.swift 与 ohos/entry/src/main/ets/plugins/SuperXdNativeUiPlugin.ets、SuperXdTabBarPlugin.ets、pages/Index.ets。iOS 上不用平台视图做常驻组件（每帧多合成一层、转场时跟着挪位置掉帧、里面的系统玻璃取不到 Flutter 的背景）；没有玻璃档位，外观页不显示玻璃效果；带自定义内容的弹窗只压暗、不模糊整屏。
  - campus_smart_reach.dart：CampusSmartReachAnchor 仅在鸿蒙局部订阅并用切边弹簧跟手。CampusKnockShareScope 按路由可见性、TickerMode、离屏祖先（RenderOffstage/RenderSliverOffstage/IndexedStack）与 enabled 选取栈顶载荷，退栈恢复，最后一份撤销后清空。好友邀请经 SuperXdSharePlugin.ets 绑定有效期，test_share.mjs 模拟前后台、刷新和部分能力不可用。原生鸿蒙四件精品体验桥接（非鸿蒙平台零开销）：CampusSmartReach 订阅 SuperXdSmartReachPlugin（@kit.MultimodalAwarenessKit 智感握姿左右手实时状态与官方弹簧曲线 200/17、170/17）；CampusPrivacyGuard 接入 SuperXdAntiPeepPlugin（窗口防截屏 setWindowPrivacyMode + @kit.DeviceSecurityKit dlpAntiPeep 防窥注视实时模糊遮罩，用于恢复码弹窗、成绩页与漫画隐身阅读）；CampusOhosShare 与 CampusKnockShareScope 接入 SuperXdSharePlugin（@kit.ShareKit 碰一碰 knockShare、隔空传送 gesturesShare 与原生系统分享面板，绑定可分享页面生命周期且退后台自动注销）；CampusOhosWidget 经 `superxd/course_widget` 调用 API 18+ `formProvider.openFormManager` 一键拉起鸿蒙桌面课表卡片加桌页。
  - campus_symbols.dart 的 campusSymbol 与 campusSelectedSymbol 将 CampusIcons 映射到 SF Symbols（含常用菜单图标与底栏自动实心变体）。新增系统菜单、底栏或顶栏圆钮的图标要与 campus_icons.dart 同步登记，否则系统组件不画图标。
  - glass_panel.dart 的 GlassPanel 用于悬浮底栏。CampusTopBar 透明，安卓顶栏按钮共享稳定 BackdropKey，与跨分支底栏分开。CampusChrome 标记导航层，campusOverlayDepth 大于零时上下栏改实色；campusOverlayMountedDepth 保留到浮层路由真正 dispose（退场动画与暗色遮罩消失）才归零，campusPrivacyMaskDepth 在鸿蒙防窥遮罩显示期间加一、恢复或销毁时归零，三者共同供顶层原生底栏与粘贴按钮判断是否在场。
  - initializeCampusGlass 失败回退磨砂。开屏消失后用 warmCampusGlassPipelines 分拍预热，warmCampusTextSlice 和 warmCampusTextAtlas 按实际字号分帧预光栅化中文与图标。
  - campus_light_glass.dart 用 CampusLightGlass 做有界单遍背景模糊、通透底、斜面光和四段边缘流光。渐变按尺寸与颜色以有界 LRU 复用。父玻璃内用 vibrancy 和 CampusGlassMaterialize 同步显隐，避免子层二次模糊。
  - campus_glass_tier.dart 的 resolveCampusGlassTier 处理满档、磨砂与实色。无障碍或关闭用实色，简化、未就绪或限档用磨砂，完整模式锁满档。自动按 campusGlassBudgetMs 跟随刷新率，只在满档和磨砂间切换。CampusGlassScope 限制库档位，不改变树深。
  - CampusGlassGuard 通过 superxd/glass 对接 GlassGuard.kt、GlassGuard.swift。后者根据异常前台退出判断。点完整解除本版本限档。iOS 固定磨砂，无障碍实色，不按帧耗时升降也不限档。
  - campus_glass_probe.dart 的 CampusGlassProbe 在安卓前台无遮挡且底栏可见、档位稳定两秒后通过 PixelCopy 采样。近黑像素达到 97% 才报损坏、关闭并提示。正常档本进程不重测，隐藏时重置等待，iOS 与测试不接入。
  - campus_glass_material.dart 按导航、控件、浮层及配色生成 campusLightGlassSpec。悬浮底栏用近远双影，简化档只留轻模糊与细边，单层采样。开关和滑杆用 campusGlassSettings。改底色或提亮后，所有配色深浅两套的文字对比度至少 4.5:1。
  - campus_glass_blend.dart 的 CampusGlassBlend 首次动画换档才创建控制器。玻璃内容层最底下铺同形状实色盖板，渐显到不透明后才换档、再渐隐。
  - campus_glass_surface.dart 提供 CampusGlassSurface、CampusOverlayGlass、CampusOverlayReveal 与 CampusGlassPresence。共用一个面板时用 CampusGlassPresence.content 只切换无玻璃的前景图文。
  - campus_glass_button.dart 的 CampusGlassButtonSurface 视觉约 38dp、触区至少 48dp。导航用玻璃，内容用 CampusTonalSurface 或 CampusProminentSurface。_CampusButtonBox 保持子状态和树深，静息不挂控制器。CampusGlassCircleButton 限顶栏与悬浮，选中、忙碌、禁用与提醒点见类上决策。每屏或弹窗一个主操作，四级为强调、警示、普通、中性。句中用 campusLink。色调底文字至少 4.5:1。
  - campus_progress_ring.dart 的 CampusProgressRing 供圆钮和行内操作共用。确定进度平滑续接，未知进度只重绘弧线。动效资格跟随 CampusMotion。
  - campus_glass_menu.dart 的 CampusMenuButton 以圆钮自身为菜单锚点。campus_glass_button.dart 的 CampusRefreshButton 忙碌时禁用并显示内圈。两者沿用 CampusGlassCircleButton。
  - campus_paste_button.dart：跨端「粘贴」按钮 CampusPasteButton。安卓与 iOS 走标准 Clipboard.getData 并在空剪贴板给轻提示；鸿蒙（campusOhos）遵循免受限 ACL 路线，通过共享帧末对账（零空闲轮询、零帧延迟跟位）按离屏祖先（Offstage/SliverOffstage/Opacity/IndexedStack）、全部祖先 Scrollable 与视口/裁剪交集、侧栏、应用前后台与浮层深度（campusOverlayDepth & campusOverlayMountedDepth）动态仲裁唯一可见所有权，将视觉胶囊坐标、1.3× 封顶缩放字号（0.1vp 精度）、当前应用字体键（maple/serif/system）、实底色与当前测量文案（label）同步至 superxd/paste_button（原生侧 SuperXdPasteButtonPlugin.ets 读取系统安全控件真实本地化文案并在文案不一致时暂缓挂载待 Flutter 按真实宽度重排，同时仅在前台同步注册对应 500 字重权威字体文件并由 Index.ets 绑定 fontFamily）原位叠加系统 PasteButton 安全控件一步直粘；离屏、滚出、退后台或浮层覆盖时自动撤下并露出同文案、同字体、自然行高居中与 PasteIconStyle.LINES 逐像素同构几何图标（OhosPasteGlyph）的占位按钮。
  - campus_pull_button.dart：下拉触发的顶栏按钮 CampusPullButton（侧栏右上角的搜索）：平时是顶栏玻璃圆钮，往下拉时沿圆周描一圈激活色，到位铺满激活色、展开成带名字的胶囊；换图标时原地转过去；激活色画在玻璃上面一层，不给玻璃套半透明祖先；减少动画时不展开、不描圈。
  - campus_glass_press.dart：玻璃控件的按压物理 CampusGlassPress（按下鼓起、微小跟手果冻偏移、快按速度脉冲与松手过冲回位，减少动画时不形变；玻璃档位下叠绘鸿蒙 pointLight 触点体积漫射光斑与边缘流光增亮，首次按压时才创建弹簧控制器，静息态零画布提交）。
  - campus_glass_controls.dart 的 CampusGlassChip 选中用 selectedFill、激活细边和主色文字，高对比度才加勾。选中与按钮合成一个语义节点。减少动画时避开零时长 AnimatedSize。unavailable 用空心虚线，禁点且名称写原因。
  - CampusSwitchTile 和 CampusSlider 在 iOS 用 Cupertino 控件，滑杆铺满，CampusSliderMarks 对齐拇指行程。读屏和未起拖取消可能缺少 onChangeEnd，调用方兜底保存。页面不用 ChoiceChip、FilterChip、SwitchListTile、Slider。
  - campus_glass_menu.dart 的 showCampusMenu 在 iOS 用原生菜单，其他平台用弹出路由处理返回键、读屏模态和层数。库的 GlassMenu 直接插入 OverlayEntry，返回键会退出底下的页面。CampusMenuField 的 onOpenChanged 在展开前和收起后成对通知，取消也会收尾。
  - 自绘菜单优先向下，限高为可用空间与屏高 56% 中较小者，长列表居中当前项、滚动边缘渐隐，普通项转入危险操作时分隔。下拉框展开时着色并转动箭头，减少动画时直接到位。页面不再直接用 DropdownButtonFormField、PopupMenuButton、showModalBottomSheet。
- 通用组件：
  - campus_surface.dart 的 CampusSurface 在边距足够时默认不裁剪，贴边内容抗锯齿裁剪。可点击或长按的卡片有按钮语义。campusSurfaceFill 常态 91% 不透明，无障碍时实色。
  - 纯列表卡用零内边距，长列表用 CampusSliverCard 和 CampusCardRow。留白放进行内，按压与选中贴合首尾外角，单行裁四角。独立行和弹层选项用 campus_theme.dart 的列表项圆角，见 campus_surface_test.dart。
  - campus_segmented.dart 的 CampusSegmented 用于两至三项单选。优先等宽，再按文字宽度分配，最后才省略。高度为触区加一行字的实际增量。拖动只在跨中点时重建文字，避免重复落位。轻微纵偏仍提交一次，重复点击选中段也触发 onSelected，供完整档重试。
  - campus_search_field.dart 的 CampusSearchField 使用胶囊和占位文字，空框沿用紧凑前缀，有字时为清空按钮保留完整触区。调用方可传 focusNode 控制焦点。切换 enableIMEPersonalizedLearning 时仅为仍聚焦的搜索框恢复输入连接。
  - campus_fog_scroll.dart 的 CampusFogScroll 让侧栏内容向顶部渐隐。未滚入时不挂遮罩，完整玻璃档用 ProgressiveBlur，保持固定槽位。透明过渡或不支持着色器时只淡出，滚动区内不放玻璃。不要用分段模糊，文字经过会有硬边。
  - campus_field_table.dart：详情里的「标签 值」两列行 CampusFieldTable（左列次要色按最宽标签对齐，值可选中复制，空值的行不画）；课程详情与成绩详情共用。
  - campus_prose.dart：按行排版的长说明 CampusProse（带 parse 有界行解析缓存与单行 buildLine，供长文页面按段懒加载构建；splitOnEntry 判断鸿蒙进场状态，paragraph 按 runLength 个完整字符分段绘制，仍用一个段落换行和读屏，theme_components_test.dart 守护）：「1. 正文」编号悬挂缩进，「登录：正文」冒号前的段内小标题半粗，以冒号结尾的整行是小节标题；协议、隐私政策、首次同意弹窗与学习通同意说明共用，文字原样显示。
  - campus_animated_list.dart 的 CampusAnimatedColumn、CampusAppear、CampusAnimatedSliverList 按稳定键做增删过渡。_CampusListTransition 保持树深、子状态和原横向对齐。仅进出项有控制器和裁剪，初显与减少动画时直接替换。定位等待 campusListDuration。
  - CampusMoveScope 与 CampusMove 按滚动内容坐标换位，present 为假时留树且高度归零。列表过渡只用于无玻璃内容，移动仅支持竖向。
  - dot_separated_text.dart 的 DotSeparatedText 按分隔符整项换行。点前用不换行空格，超长单项均衡折行并独占宽度，读屏读整句，表值仍可复制。共用组件收到字符串时用 campusDottedText。
  - campus_typesetting.dart 的 campusTextPainter、campusTextWidth、campusTextHeight 合并字距、系统粗体、字号与语言，按实际 Text 排版。图标首行用 campusLineInset，外框用 campusLineGrowth。BalancedText 在行数不变时平衡四行以内的短句，字体变更失效缓存。expandWhenWrapped 让折行项占满。
  - scroll_anchor.dart：滚动锚定 CampusAnchoredScrollController：hold 之后，整页重新排版（字号过渡、换字体）时在滚动区排版的同一帧里校正滚动位置，锚点停在原来的屏幕位置；过了最短时长还要等到一次不用校正、内容尺寸不再变的排版才放开（慢设备上过渡的最后一帧会晚到），最晚 settleLimit；手指一按或代码滚动就放开，到顶或到底校正不了的部分照常移动；越界回弹与低速收尾时不屏蔽子视图点击，只高速惯性飞滚时先刹停列表。界面页的字号与字体选项在用。
  - status_bar_scroll.dart：iOS 点状态栏回顶 CampusStatusBarScroll（组合根套在 MaterialApp.builder 里）：系统经 WidgetsBindingObserver.handleStatusBarTap 交来点按，分支页的滚动区挂在各自路由上、壳层 Scaffold 收不到，所以记住最近拖过的竖向滚动区，把它滚回开头（倒序列表是视觉上的顶端）；它不在最上层路由或分支不可见时不动。scrollToTop 给 iOS 再点当前底栏项时用。
  - scroll_edge_fade.dart 的 campusScrollPadding 和 CampusScrollTail 保留底部手势条空间。页面滚动区延伸到底，不套 SafeArea 底边。CampusScrollFade 覆盖常规滚动页面，弹窗、弹层、玻璃开关或视频子树除外。倒序列表按视觉上缘，首帧同步视口度量，短页不建渐隐层。
  - ScrollEdgeFade 只渐隐内容。默认云雾且仅二维平移时用屏幕对齐的逆透明薄条，跟随 CampusSlideMotion。壁纸、其他变换、弹窗或自绘头图（fogVeil 关闭）回退 dstIn，高对比度禁用渐隐。无悬浮栏时仅下方还有内容才淡出，排版校正后帧尾再对齐。
  - third_party_licenses.dart：registerCampusLicenses 把本项目 GPL-3.0 全文、第三方声明和两套字体许可注册进 LicenseRegistry。

# 关键规则

- 玻璃只用于导航层与浮层：悬浮底栏、顶栏按钮、悬浮按钮、弹窗、菜单、弹层、提示条和开关。内容区的按钮与选择标签用色调胶囊，卡片和列表保持磨砂实卡，不叠玻璃。新增玻璃组件一律从 campus_glass_material 取材质、从 CampusGlassScope.tierOf 取档位，不在组件里写死 LiquidGlassSettings。
- 玻璃换档与玻璃、实色互换不得突变：经 CampusGlassBlend 的盖板过渡，盖板画在玻璃内容层里，不是玻璃的祖先。
- 玻璃显隐不得用祖先 Opacity、FadeTransition 或 ShaderMask（半透明图层下玻璃取不到背景，整段显示成底色实板）：浮层用 CampusOverlayReveal，控件用 CampusGlassPresence，页面与分支转场只平移不淡入淡出，入场用背景副本淡出。由 campus_glass_test.dart 的 expectGlassUnfaded、transition_sync_test.dart 与 account_lifecycle_test.dart 的转场中间帧检查守护。
- 给磨砂档加任何参数前，先确认不会让库多嵌一层 BackdropFilter。
- 颜色一律取 CampusPalette 的色彩角色，不在页面里写死色值；改配色要在深浅两套、所有配色、实际合成背景上测对比度。
- 必须尊重减少动画与无障碍设置：装饰动效用 CampusMotion.allowed 判断，业务转场不因装饰暂停而跳过。
- 背景只画一份：新页面不单独铺背景，也不给整页包遮罩（离屏遮罩会让玻璃取不到外层背景）；例外只有两处背景副本：账号应用入场的 360ms，以及页面推在弹窗、弹层上时的进出转场期间。
- 页面、弹窗和转场的时长以 campus_transitions.dart 为准，不在页面里另设。本层不写业务文案，也不做业务判断。
- 改视觉之前先读本目录的人工决策注释，以及自动记忆里被否决的方案（切日胶囊、云雾、字体压缩、玻璃滚动边缘），不要重提。
- 排版：按文字宽度定宽或决定排法的地方一律经 campus_typesetting.dart 量（测量口径与 Text 不一致时末字会被裁掉，iOS 粗体文本下最明显）；会在窄处折行的短句用 BalancedText，「甲 · 乙」用 DotSeparatedText（直接写进 Text 的由 code_conventions_test.dart 守护，只显示一行的写明 maxLines: 1）；新页面在 360dp 加 1.3 倍、411dp 标准两种条件下看过 Maple 与宋体再交。外框（底栏、顶栏、分段控件、按钮占位）的高不写成「设计高度 × 字号倍数」：图标、留白与触区不随字号放大，按「设计高度 + campusLineGrowth」或按里面文字实际量（11-25 用户截图大字号下底栏过高）；以文字为主的格子（学期横条与左侧栏的月、周格）照旧。
- 自绘图案不在 paint 里循环逐个画小图形（Impeller 没有栅格缓存，每帧都要重新提交）：小点拼成一组 drawRawPoints、虚线拼成一条路径，一次画完（10-27 iPhone 卡顿日志后改的颗粒与空档虚线）。
- 不用 toImageSync 画大半透明的离屏贴图：10-27 vivo V2408A（骁龙、2K 屏）上颗粒拼贴让每张卡片整排冒出绿黑虚线（推测没画到的像素拿到的是脏内存，细节在 FrostTexture 的注释）。云雾贴图先铺满底色，不受影响；红包粒子的贴图集（page/festival/reward_kit.dart）改成在 CPU 上算好像素再上传。只有云雾贴图能用 toImageSync，由 code_conventions_test.dart 守护。

# 测试

- campus_module_kit_test.dart 覆盖顶栏视觉尺寸与触区、分组对齐与按需构建、原地搜索、分栏跟手、左滑和读屏、骨架时序、减少动画、菜单符号及奖牌文字对比度。
- app_pr7_polish_test.dart 检查原地回读、菜单锚点、刷新互斥、原生符号与搜索框空态高度和清空触区。
- navigation_drag_test.dart 覆盖底栏拖动、跨栏图文复用、光随指动、弹性回位、栏目数变化与同一面板内的操作条切换。campus_glass_test.dart 检查悬浮栏双影、各配色对比度及自绘头图切换渐隐时保留滚动位置。
- campus_smart_reach_test.dart：握姿订阅、动画、嵌套分享、动态启用与页面载荷和临时文件生命周期。
- campus_smart_reach.dart 的 CampusPrivacyGuard 共用防窥事件订阅和窗口租约，保持内容元素，每次遮罩信号推进 hideRevision 并取消在途指针，遮罩期间隔离指针、焦点与读屏。嵌套与焦点恢复见 campus_privacy_guard_test.dart。
- campus_activity_theme_test.dart 检查未读点和选中日数量胶囊的合成对比度、输入法学习切换与外壳接管返回。
- campus_glass_button_state_test.dart 检查圆钮与行内进度的弧线、读屏、合成对比度、动画收尾和浮层采样。
- 玻璃与按钮：campus_glass_test.dart（含关闭档实色与显示自检、暂不可用的选择标签）、campus_glass_button_test.dart、campus_glass_menu_test.dart（锚点、限高、危险操作分隔、高对比度与下拉交互）。native_glass_test.dart 覆盖鸿蒙菜单和弹窗自绘、日期与外观通道，test_native_ui.mjs 覆盖原生日期颜色与回调、外观和材质能力。iOS 的系统组件分支也在 native_glass_test.dart（按 iOS 跑：系统弹窗、菜单的参数，开关滑杆与磨砂档、不建平台视图，系统底栏随推入与浮层交给原生的位置与显隐；原生长什么样只能在 iPhone 上看）。
- 背景、配色与深色：atmosphere_test.dart（含 iOS 云雾每秒约 20 次、低电量停住、没人操作 8 秒停住与一碰接着走（漾开照旧有节拍）、半分辨率贴图同直接画对照、颗粒拼贴同逐点画对照）、dark_mode_test.dart（含提醒文字色、选中着色、标签色与激活色文字的对比度）、wallpaper_test.dart。
- campus_motion_test.dart、transition_sync_test.dart、account_lifecycle_test.dart 守护动效、跟手返回和中间帧。campus_glass_test.dart 与 shell_layout_test.dart 守护提示条交互、锚点、读屏及底栏。
- theme_components_test.dart 检查长文、列表、回顶、弹层和键盘。typesetting_test.dart 检查实际测量口径、折行、分段分宽和点分隔文案。
- code_conventions_test.dart 守护统一路由、控件、玻璃图层、提示和滚动区规范。下载百分比圈和地图选点等例外以测试注释为准。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/theme
- 本目录的标记位于：主按钮形态、玻璃档位与限档、导航栏透明、透明顶栏、云雾背景、图标形变、配色、转场时长与路由契约、转场弹簧曲线与跟手返回、玻璃换档与弹窗期间栏的过渡、控件激活色与强调按钮、弹窗按钮排布、壁纸透明度语义、二级页顶栏间距、分段控件、提示条（弹层里浮最上层、锚点与点穿、可点可划）、装饰动效共用节拍、曲线授权、密码破译图标不用锁（campus_icons.dart）。
