# theme 主题与通用视觉组件

定位：全应用共用的主题、配色、动效、玻璃材质和弹窗转场。只依赖本目录，唯一例外是日志出口 domain/campus_log.dart，不感知任何业务。设计语言见 UITEMP/design_language.md。

# 文件职责

- 色彩与主题：
  - campus_palette.dart：设备级色彩角色 CampusPalette，四套配色（雾蓝、藕粉、暮紫、燕麦）各分浅深（苔灰 10-27 删掉），默认雾蓝（默认值在 local/display_settings.dart 的 defaultPaletteId，Android 启动窗口底色 launch_background 与 iOS 启动图的 LaunchBackground 颜色集都跟着它（appearance_settings_test.dart 守护），[人工决策] 在两处文件头与常量处）。accent 是控件激活色（开关轨道、滑杆、强调按钮底），与文字主色 primary 分开（primary 为可读压得深而灰，铺成大块会发闷）；dangerFill 是破坏性按钮的红底；accentText 是激活色作大号强调文字时用的颜色（深色提亮，对卡片底不低于 4.5:1）；navAccent 是鸿蒙 HdsTabs 底栏当前项着色（浅色略压深、深色提亮，八套配色在悬浮光感玻璃、实色退路与页面底色上对比度均不低于 4.5:1）；attention 是只读状态的提醒色（插画填色），当文字、小图标与小圆点时用 attentionText（浅色压深，八套配色卡片底与白底都不低于 4.5:1）；tagColors 是六种标签色，顺序即存储序号，只能在末尾追加。
  - campus_tokens.dart：字号与间距令牌 CampusFontSize（14、16、17、18、20、26，与主题的文字样式同一份）与 CampusGap（2、4、8、12、16、24），只镜像现值、不改样子；新代码写字号与 SizedBox 间距用它们，lib/theme 以外的数字字面量个数由 test/code_conventions_test.dart 冻结、只许减少（碰到的文件顺手换）。
  - campus_tone.dart：OKLCH 取色 CampusTone（同 CSS 的 oklch()：明度、彩度、色相分开调，换色相看起来一样亮，超出 sRGB 时降彩度）：色相取自一个颜色或直接给角度；节日红包的主题与汉诺塔的盘子共用，不另写一份。
  - campus_theme.dart：campusTheme 按配色和字体生成 ThemeData：按钮 textStyle 显式带应用字体（不带会回落系统字体）；AppBar 返回图标与内容左边距 16 对齐、标题从 56 起（人工决策见文件内）；OutlinedButton 与 TextButton 是中性胶囊；输入框边框是轮廓色 outline、聚焦时主色加粗（对卡片底不低于 3:1，[人工决策] 在 inputDecorationTheme）；复选框选中是激活色底白勾（同强调按钮的白字）。另有 campusFieldGap（带浮动标签输入框的上方间距，随字号缩放）、campusSystemOverlay（系统栏透明）、CampusScrollBehavior（弹性回弹、不加拉伸效果，拉伸会让里面的玻璃退成底色；iOS 上拖动滚动区收起键盘）；按压反馈不用水波、按下整块变暗。CampusBackground 是空包装，只为兼容现有调用点。
  - campus_icons.dart：CampusIcons 统一映射 Lucide 图标，CampusIcon 渲染（iOS 上返回画成向左尖角，同系统导航栏），CampusMorphIcon 做导航图标形变（静止时直接画无动画开销的 CampusIcon，切换期间才挂 MorphIcon；precacheCampusMorphIcons 启动时预热底栏图标形变路径），configureCampusIcons 启动时配置；CampusMenuGlyph 是今天页左上角拉出侧栏的三道横线（同 Claude：上两道一样长、最下一道一半，Lucide 没有这个比例，自己画）。
- 背景：
  - campus_background.dart：CampusAtmosphere 是全应用唯一的背景循环（24 秒柔雾），放在 MaterialApp 上方，弹窗、弹层开着时停在原处（overlays 由组合根传 campusOverlayDepth），页面转场、分支切换、侧栏拖动与列表滚动期间同样暂停（campusInteractionActive 与滚动通知，停稳后从当前相位接着走，12-05 [人工决策] 在 _ticking 上方）；CampusWallpaper 是可选的自定义壁纸（静态图，按色调网格逐格铺淡化保证文字可读，高对比度时不显示）；FrostTexture 是固定颗粒纹理（底栏玻璃用，全部小圆点拼成一组一次画完：Impeller 没有栅格缓存，逐个画的上千个小圆每帧都要重新提交；不经离屏贴图，见关键规则）；CampusBackdrop 提供同相位的背景副本，只给入场遮罩和页面转场用（安卓只在压在弹窗上时，iOS 新页面盖在旧页面上时都垫）。换背景前先按屏幕尺寸解码（precacheImage），再交叉淡化。云雾不跟屏幕刷新逐帧走，按共用节拍 campusDecorTick 每秒推约 20 次（[人工决策] 在 _ticking 上方，先 iOS 后安卓），每次更新先画成半分辨率贴图 AtmosphereCache、每帧只贴图；自己监听前后台，离开前台立即停（后台不出帧不重建，等不到 CampusMotion 传过来）；没人操作满 idleAfter（8 秒，全局指针路由上没有任何指针事件）就停在原处，一碰从原处接着走，重新具备流动条件（回前台、开屏走完、弹窗关掉）时重新计（11-17 的 [人工决策] 同在 _ticking 上方）。
  - wallpaper_tone.dart：壁纸色调网格 WallpaperTone（导入时解码成小图记每格最暗最亮像素）与可读下限 wallpaperVeilAlphas、wallpaperVeilAlpha：叠在最不利的像素上，正文、次要文字和主色文字都不低于 4.8:1。改动后要在模拟器上用高反差测试图复测。
- 动效与转场：
  - campus_motion.dart：CampusMotion 管理装饰动效的生命周期（减少动画、后台、分支不可见、路由不在最上层、iOS 低电量模式与安卓省电模式时都不播）；campusDecorTick 是慢装饰动效共用的 50ms 节拍（云雾与上课中此刻点的漾开同一拍出帧，有人听才计时；云雾空闲停下后漾开照旧听、照旧走，[人工决策] 在定义处）；campusInteractionActive 统计正在进行的页面转场、分支切换与侧栏跟手（供云雾避让）；玻璃控件专用的弹簧令牌；campusSpringCurve 是页面与分支转场曲线（临界阻尼、不回弹）；CampusFirstFrameVsync 按高刷屏（90/120Hz）物理刷新率动态计算单帧步长与慢帧阈值，补偿转场首段 180ms 内的主线程卡顿，首帧或次帧异步展开慢时转场不被吃掉。
  - campus_transitions.dart：统一时长（进入 360ms、返回 320ms、弹层 300ms；iOS 的页面推入与返回是系统的 500ms）与全部路由、弹窗：
    - campusPage 与 CampusPageRoute 是唯一的页面路由（不直接用 MaterialPageRoute，code_conventions_test.dart 守护；CampusPageRoute 在开发者模式下按页面类名记推入与返回）；页面转场新旧页整屏并排平移、不淡入淡出，退场返回或跟手返回启动首帧自动刹停本页仍在飞滚的惯性列表，避免整屏平移与新行排版光栅叠帧。页面推在弹窗或弹层之上时，进出转场期间垫一份同相位背景副本盖住弹窗（页面透明，不垫会叠成两层），副本拍成快照只贴图（直接画每帧要重画几层全屏渐变），停稳即撤。
    - 跟手返回 _CampusBackGesture 只让最前面的页面响应，不用路由自带的 handleCommitBackGesture（它会把进度重置到 1 再倒放）。
    - iOS 的页面转场同系统推入（_IosPageSlide：新页面盖进来带左边缘阴影、旧页面左移三分之一并变暗，新页面转场期间垫背景副本；曲线同 CupertinoPageRoute，底栏跟着走用同一对曲线），跟手返回是页面任意位置右滑（_IosBackSwipe，松手按速度与位置决定，收尾 350ms，里层横向手势优先；内嵌网页、地图这类原生视图不进 Flutter 的手势竞争，要自己带 EagerGestureRecognizer，code_conventions_test.dart 守护网页）；[人工决策] 在 _IosPageSlide 上方。
    - CampusEntryFade 是按代次重建的账号应用入场（盖背景副本淡出）。
    - 共享弹窗 showCampusNotice、showCampusConfirm（destructive 时主按钮警示红）与玻璃弹窗 CampusGlassDialog（按钮一到两个等宽并排，任一个放不下半宽或三个及以上时竖排、主操作在最上，[人工决策] 在操作区；常规与长文弹窗走有界单遍排版，仅无标题无按钮的紧凑等待框用 IntrinsicWidth；全应用弹窗都用它，日期选择器除外；弹窗遮罩两端统一只压暗、不套逐帧变半径的整屏模糊，面板自身保留浮层玻璃，12-05 [人工决策] 在 CampusDialogRoute）；waitForCampusRouteSettle 供启动法务提示与各模块同意说明在页面推入或切栏转场未完成时等候落定再弹，避免滑入峰值叠弹掉帧（12-06 [人工决策] 在函数上）。
    - showCampusToast 提示条：一律插进根 Overlay 浮在最上层（不用 SnackBar），同一时刻一条、新的顶掉旧的；停在最上层页面里 CampusToastAnchor 包着的底栏、底部按钮上方（同 Android 的 Snackbar.setAnchorView）；胶囊本身可点可划（点一下收起、下滑或左右滑划走、按着时暂停计时），四周透明留白照旧点穿；进出场是上浮显形、不裁剪（裁剪会把投影切成方框）；上面又推入页面或打开弹层、弹窗、菜单时自动收起；读屏开着时带操作的不自动收起（三条 [人工决策] 在函数上）。hideCampusToast 收起过时的提示（同 Snackbar.dismiss()，走同样的退场，减少动画时直接拿掉），用户接着做了一步正常操作时由调用方调。页面底部常驻的栏或主按钮要包 CampusToastAnchor；跟着内容滚动的按钮不包（提示条会停到页面中间压住上面的内容）。
    - showCampusSheet 与 CampusSheetPanel 是底部弹层（参考鸿蒙半模态 SheetSize.MEDIUM/LARGE 与 iOS 双档位：默认舒适半高约 62% 屏高封顶、矮内容紧致贴合，顶部带胶囊拖拽指示条可轻点或上拉展开至 88% 大档，键盘弹出时自动解除半高封顶并整块浮到键盘上方，12-06 [人工决策] 在类上）；弹窗与弹层都经 CampusOverlayDepthRoute 登记层数。
  - campus_side_drawer.dart：侧栏 CampusSideDrawer（今天页用，同 Claude、ChatGPT）：按钮或页面上从左往右滑拉出，手指拖多少走多少，松手按速度与位置决定开合，临界阻尼弹簧接着手指的速度收尾；页面透明共用背景，所以整个页面往右推、侧栏裁剪在页面左边让出的那段里（带一点视差），不叠画；页面压暗留一条，点它、往左滑或返回关上；侧栏只要未完全合上就保持 campusInteractionActive 暂停云雾刷新，避免右侧移位的玻璃层随云雾重绘；expand 展开成整屏（侧栏里的搜索，返回先收回）；shift 是页面此刻的位移（iOS 系统底栏跟着走）；dismissWhenCovered 之后推入的页面完全盖住时悄悄合上；减少动画时直接到位。
  - campus_rolling_text.dart：数字滚动 CampusRollingText（同 iOS 实时活动的数字过渡）：只有变了的位滚动，倒数时方向相反，位按右对齐，减少动画时直接换；可带 strutStyle（数字和小一号的单位排一行、按单位那行定高时用，今天页此刻条）。
  - campus_marquee.dart：单行放不下时横向滚动的文字 CampusMarquee（跑马灯，同 Apple Music 迷你播放条，今天页此刻条用，[人工决策] 在类上）：先停 3 秒、匀速滚过原文加间隔、首尾接上回到开头再停，最多滚 rounds 遍（默认 3，同安卓 TextView）就停在开头；停着时只渐隐尾端、滚动中首端随滚出渐显；内容或宽度变了、重新能动时从头算；放得下或装饰动效不能动（CampusMotion.allowed）时显示 child（没给就单行省略）。
  - campus_refresh.dart：下拉刷新 CampusRefreshControl（基于 CupertinoSliverRefreshControl），放在 CustomScrollView 第一个 sliver，指示器是曲线动效、至少停留 600ms。
  - campus_loading.dart：曲线加载 CampusLoader 与带文字的加载状态 CampusLoading（先占位不显示，过 campusLoadingDelay 还在加载才淡入，转场后一闪而过的加载提示像闪烁，11-23；整页样式自己居中；联网等待超过 8 秒说明在等谁）；CampusLoadError 是整块读取失败（原因加带图标的「重试」）；CampusBusyContent 让按钮原地切换忙碌态；showCampusWaiting 只在已有的异步操作期间显示等待弹窗，做完在最上面时照弹窗平常的样子退场。
  - curve_geometry.dart：三种闭合曲线的几何与按弧长预采样。改编自 math-curve-loaders，不随项目以 GPL 再授权，见 assets/third_party_notices.txt 与文件内人工决策。
- 玻璃：
  - native_glass.dart：iOS 上的系统组件（[人工决策] 在文件头：10-26 换成系统组件，10-27 真机后改成只留底栏与系统弹出的组件，其余由 Flutter 画）：campusIos 判断是不是 iOS；campusSystemTabBar 只在 iOS 26 起为真（系统底栏是 Liquid Glass），iOS 16–18 用自绘悬浮玻璃底栏（[人工决策] 在定义处，系统版本 campusIosVersion，测试用 debugCampusIosVersion 模拟旧系统）；系统弹窗 showNativeAlert（showCampusConfirm、showCampusNotice 走它）、从控件处弹出的系统菜单 showNativeMenu（showCampusMenu 走它，iOS 17.4 起是 UIMenu，更早是 action sheet）、系统日期选择 showNativeDatePicker（底部面板里的系统日历，只取年月日、按给的时区换算）、外观同步 NativeAppearanceSync（系统组件跟应用的深浅色与控件激活色，组合根套在 MaterialApp.builder 里）、低电量模式 nativeLowPower（iOS 低电量与安卓省电模式，组合根启动时经 watchNativeLowPower 要一次，之后原生在开关时发来；安卓侧是 PowerSave.kt，同名通道 superxd/native_ui 只有这一项）；系统底栏 NativeTabBar：原生 UITabBar 直接挂在 Flutter 视图上（不是平台视图，玻璃取样的是下面 Flutter 画的内容），本组件逐帧把壳页的位移（含侧栏推开的 shift）、新页面左边缘与显隐交给原生，自己只放一排读屏按钮，高度由原生排好后报上来。原生侧在 ios/Runner/NativeDialogs.swift 与 NativeGlassViews.swift。iOS 上不用平台视图做常驻组件（每帧多合成一层、转场时跟着挪位置掉帧、里面的系统玻璃取不到 Flutter 的背景）；没有玻璃档位，外观页不显示玻璃效果；带自定义内容的弹窗只压暗、不模糊整屏。
  - campus_symbols.dart：系统组件用的 SF Symbols 对照 campusSymbol（CampusIcons 到 SF Symbols 名）；新增会进系统菜单、底栏或顶栏圆钮的图标时在这里登记，没登记的在系统组件里不画图标。
  - glass_panel.dart：鸿蒙沉浸光感玻璃面板 GlassPanel（现只用于悬浮跑道底栏）、透明顶栏 CampusTopBar（安卓端以原生 BackdropGroup 让顶栏并排按钮共享单次背景采样）、导航层标记 CampusChrome、玻璃初始化 initializeCampusGlass（失败退回磨砂）、管线预热 warmCampusGlassPipelines（开屏期间在离屏画布异步预编译渐进模糊、圆角与超椭圆卡片描边、高斯模糊与滚动边缘渐隐遮罩管线）与字形图集预热 warmCampusTextAtlas（按当前设备缩放比与字号预光栅化二级页常用中文与图标字形）；campusOverlayDepth 是正在显示的弹窗层数，大于 0 时顶栏和底栏改实色，不让玻璃叠玻璃。
  - campus_light_glass.dart：鸿蒙沉浸光感玻璃核心渲染器 CampusLightGlass（含父玻璃内的 CampusLightGlass.vibrancy 零模糊子层与 CampusGlassMaterialize 内层同步显隐，12-06 [人工决策] 在类上）：单遍有界硬件高斯模糊（BackdropFilter.grouped）+ 自适应珠光/曜石通透材质底 + 左上斜向微面光 + 4 段斜向边缘流光（Directional Specular Rim Flow Light），渐变 Shader 按量化尺寸与色值做有界 LRU 复用，帧内零离屏贴图与整屏自定义着色器。
  - campus_glass_tier.dart：三档（满档、磨砂、实色）与 resolveCampusGlassTier（无障碍与「关闭」走实色，简化、未就绪或限档走磨砂，完整固定满档，自动跟随实测、只在满档与磨砂之间切，库报标准也画磨砂；人工决策见文件内）；自动档运行中降档的预算按屏幕刷新率 campusGlassBudgetMs（120Hz 是 8ms，库在最慢 5% 的帧超过 1.5 倍时降）。CampusGlassScope 向下传模式与限档，wrap 按当前模式收紧 GlassAdaptiveScope 的 minQuality/maxQuality/initialQuality（「完整」锁死 premium 不暗降，「简化」「关闭」与限档锁 minimal 不空转升降，不按模式增减树层以避免整个应用重建，campus_glass_test.dart 守护）；玻璃组件统一用 tierOf 取档位。CampusGlassGuard 经通道 superxd/glass 读写原生限档状态（安卓 GlassGuard.kt；iOS GlassGuard.swift 读不到退出原因，改记切后台前是否还在前台，前台时异常结束才算），点「完整」解除本版本限档（人工决策见文件内）。iOS 固定磨砂档（无障碍时实色），不按帧耗时升降、没有限档。
  - campus_glass_probe.dart：玻璃显示自检 CampusGlassProbe（人工决策见 campus_glass_tier.dart 的 11-16 那条）：底栏 GlassPanel 以某个玻璃档位稳定 2 秒后，经组合根接上的 campusGlassProbe（安卓 GlassGuard.kt 的 probe，PixelCopy 截 Flutter 的 SurfaceView）截它那块，近乎纯黑的像素占到 97% 才算画坏、发 campusGlassBroken，组合根改成「关闭」并提示；截过且正常的档位本进程不再截，弹窗开着、不在前台时不截，栏没露出来（TickerMode 关：冷启动时开屏画作盖着、被推入的页面盖住）时不计时、露出来再从头计；iOS 与测试不接、不计时。
  - campus_glass_material.dart：玻璃光学材质表，按角色（navigation、control、overlay）、配色与档位生成鸿蒙沉浸光感参数 campusLightGlassSpec（满档含高斯雾化、珠光/曜石通透底、斜向微面光与 4 段边缘流光；简化档收至轻量模糊与单色细边；两档均单层采样不加饱和度二层滤镜，12-06 [人工决策] 在类上），并保留供开关与滑杆使用的 campusGlassSettings。底色与提亮都按四套配色深浅色实测取，改动后重测玻璃上文字的对比度（不低于 4.5:1）。
  - campus_glass_blend.dart：玻璃换档的过渡 CampusGlassBlend：玻璃内容层最底下铺同形状实色盖板，渐显到不透明后才换档、再渐隐。
  - campus_glass_surface.dart：按钮与手势反馈共用的玻璃材质 CampusGlassSurface、浮层面板 CampusOverlayGlass、浮层显隐 CampusOverlayReveal 与控件出现消失 CampusGlassPresence（AnimatedOpacity 的玻璃版）。
  - campus_glass_button.dart：全局 FilledButton 背景 CampusGlassButtonSurface：视觉约 38dp、触区至少 48dp；在导航层或玻璃面板里是玻璃胶囊，内容区画色调胶囊 CampusTonalSurface；圆形按钮 CampusGlassCircleButton 只用于顶栏操作与悬浮按钮。按钮四级：强调 campusProminent（每屏、每个弹窗一个主操作）、警示 campusDestructive、普通、中性；句中链接用 campusLink（规则见文件内人工决策）。色调胶囊底色改动后重测按钮文字对比度（不低于 4.5:1）。
  - campus_pull_button.dart：下拉触发的顶栏按钮 CampusPullButton（侧栏右上角的搜索）：平时是顶栏玻璃圆钮，往下拉时沿圆周描一圈激活色，到位铺满激活色、展开成带名字的胶囊；换图标时原地转过去；激活色画在玻璃上面一层，不给玻璃套半透明祖先；减少动画时不展开、不描圈。
  - campus_glass_press.dart：玻璃控件的按压物理 CampusGlassPress（按下鼓起、微小跟手果冻偏移、快按速度脉冲与松手过冲回位，减少动画时不形变；玻璃档位下叠绘鸿蒙 pointLight 触点体积漫射光斑与边缘流光增亮，静息态零画布提交）。
  - campus_glass_controls.dart：选择标签 CampusGlassChip（选中着色：浅激活色底、激活色实线细边、主色文字，定义在 CampusPalette.selectedFill，卡片与菜单选中项共用，[人工决策] 在 campus_palette.dart；不带勾，高对比度下才给勾号让位、淡入，[人工决策] 在 build；选中状态与按钮合成一个读屏节点，否则读屏听不到“已选中”；减少动画时不包 AnimatedSize，它时长为 0 会在自己的布局里报错；unavailable 是暂时选不了的（被占用、出不了）：虚线空心、文字次要色、点不了，原因由调用方写进名字，普通禁用只压淡一点、和能选的分不清，11-28）、开关行 CampusSwitchTile（可带前置图标 leading）、滑杆 CampusSlider（GlassSlider 1.25.2+ 读屏增减同步回调 onChangeEnd，CupertinoSlider 读屏增减与手势未起拖取消仍不回调，调用方保留兜底保存；iOS 上两者是 Flutter 的 CupertinoSwitch、CupertinoSlider，iOS 样式滑杆要撑满整行；可带 CampusSliderMarks 在下方画一段带名字的色条与带名字的刻度，按这一种滑杆的拇指行程对齐，名字挤时色条的名字换到下一行）。页面不再直接用 ChoiceChip、FilterChip、SwitchListTile、Slider（筹码类由 code_conventions_test.dart 守护）。
  - campus_glass_menu.dart：玻璃菜单 showCampusMenu（是路由：返回键关闭、读屏模态、登记层数；不用库的 GlassMenu，它直接插 OverlayEntry，返回键会退出底下的页面）与下拉字段 CampusMenuField。页面不再直接用 DropdownButtonFormField、PopupMenuButton、showModalBottomSheet。
- 通用组件：
  - campus_surface.dart：通用卡片表面 CampusSurface（不铺颗粒图层；四边内边距留足时默认不裁剪以省去 ClipRRectLayer，贴边子视图自动抗锯齿裁剪，也可显式传 clipBehavior，12-05 [人工决策] 在类上），可带点击与长按（读屏报按钮；长按带系统的长按反馈）；卡片底色 campusSurfaceFill（平时 91% 不透明，高对比度与读屏导航时不透明），卡片、搜索框与快递登录的胶囊框共用。按需建的长列表做成一张卡片用 CampusSliverCard（底色、描边、圆角同上，画在整段 sliver 后面，没有颗粒纹理）加每行的 CampusCardRow（透明 Material 接按下变暗、首尾行按卡片圆角裁剪）。
  - campus_segmented.dart：内容区分段控件 CampusSegmented，二至三项的单选一律用它（规则见文件内人工决策）；等分放不下最长的文字时按文字宽度分配各段（同 iOS 的按内容分宽），连按文字分都放不下才等分加省略；高为 48 加文字那一行比标准字号多出的高度；嵌在滚动列表里点按带轻微纵偏（不超 _tapSlop）被外层滚动器取消 InkWell 时仍按落点段提交并与 InkWell 去重。
  - campus_search_field.dart：搜索框 CampusSearchField：胶囊形、底色描边同卡片，占位文字不用浮动标签，有字时出「清空搜索」；成绩页与学习通群聊签到、按课程共用，页面不再自己拼搜索用的 TextField；要由调用方拿焦点时给 focusNode（侧栏进入搜索时弹键盘）。
  - campus_fog_scroll.dart：浮在云雾上的顶部 CampusFogScroll（侧栏用，同 Claude 侧栏顶上的标题）：内容滚到顶部下面时越往上越淡、融进背景柔雾（未滚入时完全旁路离屏遮罩层、滚入后复用渐变着色器），完整玻璃档另叠渐进模糊（玻璃库的 ProgressiveBlur，开启过渡期量化步进并独立重绘边界，避免亚像素帧重建双通道滤镜；原来分六段各自模糊，段界在滚上来的字上切出硬边，11-23 用户真机截图后换掉），不支持着色器滤镜时只淡出；顶上一行浮在最上面；滚动区里不能放玻璃；blur 为假时只淡出（调用方整块在做半透明过渡时）。
  - campus_field_table.dart：详情里的「标签 值」两列行 CampusFieldTable（左列次要色按最宽标签对齐，值可选中复制，空值的行不画）；课程详情与成绩详情共用。
  - campus_prose.dart：按行排版的长说明 CampusProse（带 parse 有界行解析缓存与单行 buildLine，供长文页面按段懒加载构建）：「1. 正文」编号悬挂缩进，「登录：正文」冒号前的段内小标题半粗，以冒号结尾的整行是小节标题；协议、隐私政策、首次同意弹窗与学习通同意说明共用，文字原样显示。
  - campus_animated_list.dart：列表增删的过渡（[人工决策] 在文件头，时长 campusListDuration，要等过渡走完再定位的调用方用它）：CampusAnimatedColumn 按 key 比对前后子项，新的展开淡入、去掉的原地收起；CampusAppear 给按需建的长列表里新到的一项展开；CampusAnimatedSliverList 是按需建的长列表（SliverList.builder）的增删过渡，同 CampusAnimatedColumn 的规则，只有正在进出的条目挂动画控制器与裁剪、透明度子树，静止态条目原样直出零多余图层（好友列表与课程管理共用）。第一次显示不动画、减少动画时直接换，只用于没有玻璃的内容区列表。过渡不改条目的横向排布：条目始终铺满列表宽度，按内容收窄的条目（会话卡片）照旧靠左或靠右，不被居中。CampusMoveScope 与 CampusMove 是条目换位置的过渡（同 iOS 表格的 moveRow、RecyclerView 的移动动画，11-23 编辑常用用）：经 move 改数据，各项从改之前看上去的位置滑到新位置、新出现的淡入，present 为假的留在树里、高度为零、淡出；位置按滚动内容算，中途滚动不跑偏；只给竖向列表、没有玻璃的内容区。
  - dot_separated_text.dart：「甲 · 乙」式说明行 DotSeparatedText：按「 · 」分项放进 Wrap 换行（separator 给「，」时按句分，挑战的预告与钥匙行用），不把词拆成孤字，点前是不换行空格（一项自己折行时「·」不单独成行），一项本身比一行长时均衡折行并占满这一行（11-14 挑战预告折出「? 列，」后加），读屏读整句；page 层、百宝箱与游乐场共用；style 可不给，沿用外层的默认样式（列表副标题、按钮标签）。campusDottedText 给拿到字符串的共用组件用（提示条、弹窗正文、菜单项、加载提示）：没有「 · 」照原来的写法，有的按行拆开、带「 · 」的行按项换行（11-24 用户要求全应用一律按项换行）；资料表的值另包 SelectionArea 照样能复制。
  - campus_typesetting.dart：排版口径（10-27 iPhone 系统字体下时刻被裁后加）：campusTextPainter、campusTextWidth、campusTextHeight 按 Text 实际排版的口径量文字（合并默认样式的字距、系统粗体文本时加粗、字号缩放、语言；单行高频测量带有界 LRU 缓存），凡按文字尺寸决定布局的都用它，不自己 new TextPainter；小图标对齐一段文字的第一行用 campusLineInset（按实际行高量，不写死行高倍数）；外框随字号长高用 campusLineGrowth（一行字比标准字号多出的高度）；BalancedText 是短句均衡换行（同 CSS text-wrap: balance，单行放得下直接走固有宽度快路径、同约束宽度复用上次均衡结果，行数不变取最窄宽度，只管四行以内，支持外层 IntrinsicHeight），课名、教室、短提示与弹窗正文用它避免末行剩一两个字；expandWhenWrapped 让折了行的仍占满给的宽度（Wrap 里的一项，不让下一项挤到它右边）。
  - scroll_anchor.dart：滚动锚定 CampusAnchoredScrollController：hold 之后，整页重新排版（字号过渡、换字体）时在滚动区排版的同一帧里校正滚动位置，锚点停在原来的屏幕位置；过了最短时长还要等到一次不用校正、内容尺寸不再变的排版才放开（慢设备上过渡的最后一帧会晚到），最晚 settleLimit；手指一按或代码滚动就放开，到顶或到底校正不了的部分照常移动；越界回弹与低速收尾时不屏蔽子视图点击，只高速惯性飞滚时先刹停列表。界面页的字号与字体选项在用。
  - status_bar_scroll.dart：iOS 点状态栏回顶 CampusStatusBarScroll（组合根套在 MaterialApp.builder 里）：系统经 WidgetsBindingObserver.handleStatusBarTap 交来点按，分支页的滚动区挂在各自路由上、壳层 Scaffold 收不到，所以记住最近拖过的竖向滚动区，把它滚回开头（倒序列表是视觉上的顶端）；它不在最上层路由或分支不可见时不动。scrollToTop 给 iOS 再点当前底栏项时用。
  - scroll_edge_fade.dart：页面滚动区的底边 campusScrollPadding（内边距再加手势条高度）与 CustomScrollView 末尾的 CampusScrollTail：滚动区不包 SafeArea 的底边、画到屏幕底，滚到底时最后一项停在手势条上方（11-23 用户截图指出很多页底部像被截断，code_conventions_test.dart 守护）；ScrollEdgeFade 在浮动玻璃栏下只渐隐内容本身（子树里不能再放玻璃，渐隐带量化至 2dp 步进并复用有界着色器缓存）；CampusScrollFade 是页面滚动区的柔和边缘：有滚动区的页面都包（code_conventions_test.dart 守护；弹层、弹窗是玻璃面板不包），子树有玻璃开关或视频的页面不包；倒序列表（会话页最新在下）按视觉上缘那一端算，首帧排版结束即就地把子树视口度量同步给 RenderObject（长列表首帧即带好下缘渐隐、避免转场第 1 帧整屏重绘，内容未溢出底栏留白区的短页面直接旁路离屏 ShaderMaskLayer），没有浮动栏时下面还有内容就同样让下缘自身淡出（最多 24，滚到底不淡，ScrollEdgeFade 的 tail），滚动位置在排版当中被校正时等这一帧画完再静默对齐状态。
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

- 玻璃与按钮：campus_glass_test.dart（含关闭档实色与显示自检、暂不可用的选择标签）、campus_glass_button_test.dart；iOS 的系统组件分支：native_glass_test.dart（按 iOS 跑：系统弹窗、菜单的参数，开关滑杆与磨砂档、不建平台视图，系统底栏随推入与浮层交给原生的位置与显隐；原生长什么样只能在 iPhone 上看）。
- 背景、配色与深色：atmosphere_test.dart（含 iOS 云雾每秒约 20 次、低电量停住、没人操作 8 秒停住与一碰接着走（漾开照旧有节拍）、半分辨率贴图同直接画对照、颗粒拼贴同逐点画对照）、dark_mode_test.dart（含提醒文字色、选中着色、标签色与激活色文字的对比度）、wallpaper_test.dart。
- 动效与转场：campus_motion_test.dart、transition_sync_test.dart（含 iOS 推入与任意位置右滑返回）、account_lifecycle_test.dart（入场与转场中间帧）。
- 提示条：campus_glass_test.dart（玻璃胶囊、锚点上方、点一下收起与留白点穿、下滑横划与快甩划走、按着暂停计时、投影不裁剪、被新弹层或页面盖住就收起、读屏不自动收起、弹层里浮最上层、hideCampusToast 收起）、shell_layout_test.dart（停在两端底栏上方）。
- 通用组件：theme_components_test.dart（长说明排版、列表增删过渡（含按需建的列表只建看得见的行、首尾行裁成卡片圆角）、滚动锚定、底部弹层挂根导航器、点状态栏回顶、iOS 拖动收起键盘）；typesetting_test.dart（测量与 Text 同口径含粗体文本与字距、均衡换行、分段控件按字分宽、说明行的点不单独成行、说明行一项比一行长时均衡折行并占满这一行）。
- 规范守护：code_conventions_test.dart（不直接用 MaterialPageRoute、lib/theme 以外不直接用 Material 的筹码、加载圆环与下拉刷新（短视频结果页的下载百分比圈暂留）、toImageSync 只用于云雾贴图、内嵌网页拖动归网页、setState 不返回 Future、只有图标的 IconButton 带 tooltip、⋯菜单破坏性项标警示色、有滚动区的页面包滚动边缘渐隐、页面滚动区不包 SafeArea 的底边、顶栏右侧操作用玻璃圆钮〔地图选点页例外，见测试注释〕、「甲 · 乙」不直接交给 Text）。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/theme
- 本目录的标记位于：主按钮形态、玻璃档位与限档、导航栏透明、透明顶栏、云雾背景、图标形变、配色、转场时长与路由契约、转场弹簧曲线与跟手返回、玻璃换档与弹窗期间栏的过渡、控件激活色与强调按钮、弹窗按钮排布、壁纸透明度语义、二级页顶栏间距、分段控件、提示条（弹层里浮最上层、锚点与点穿、可点可划）、装饰动效共用节拍、曲线授权、密码破译图标不用锁（campus_icons.dart）。
