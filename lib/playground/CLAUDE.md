# playground 游乐场

游乐场是服务页的设备级游戏入口。只依赖 domain 和 theme。自由模式免教务登录、纯本机，切换账号保留成绩。各游戏见 puzzle/CLAUDE.md。

- [人工决策-2026-11-12 21:00:20] 用户提出游乐场（自由模式与挑战模式）、积分与灰度，并要求架构按长期设计、分类按大厂做法。用户选定的全部选项写在 playground_catalog.dart 与下面的「长期路线」，代码处的注释只写结论。

# 架构

- playground_catalog.dart 按板块、子类、游戏登记，只登记实装游戏。已发布的游戏 id、档位名和题面版本关系到本机记录、题库和积分，保持兼容。
- 每个游戏由纯 Dart 规则和页面组成。PuzzleRules 按种子与档位出题、判定并编解码。页面复用 PlaySession 管理计时和成绩，PlayFrame 提供操作外壳。
- 挑战由 server/src/modules/challenge 下发关卡图。tool/challenge_bank.dart 用相同规则和保密种子离线出题，服务器判定与 Dart 共用 server/test/vectors/challenge_judge_v1.json。配置、计分和题库可独立更新，新游戏需要客户端发版。
- PlayChallenge 将同一对局页切到挑战模式。关卡题面和档位固定，判定、计时和积分由服务器负责，不换题也不记本机成绩。拼手速和物理模拟的游戏只进自由模式。
- 挑战与积分经组合根注入 domain 的 ChallengeHub（application/challenges.dart 实现）和登录应用账号的回调。仅本机时隐藏挑战、停解锁和等级加权，保留游乐场入口。决策见 domain/leisure.dart、domain/network_policy.dart。

# 长期路线（用户 11-12 选定，做到哪一阶段在哪一阶段落代码与人工决策）

1. 框架和自由模式在本机运行，各游戏的分类与计时口径由注册表决定。
2. 应用账号独立于教务，使用用户名、密码和恢复码。灰度按开关与账号哈希分桶，放量只增、支持关停，配置在仓库外签名下发。见 domain/app_account.dart 与 domain/rollout.dart。
3. 限时挑战分六、八、十、十二连环，支持串联、并联与混合，按上一关结果选题。过关只展示一次碎片，后续用和或积开门并改写条件或目标，终章输入碎片总和。异常快追加加试，高档有步数要求。见 challenge/challenge_rules.dart。
   - 计分看难度、用时、错交、加权过关率、深度、全通及余时，用时项最低四成。相同挑战只补最佳成绩差额。积分逐笔满 12 个月过期，临期先扣。流水只增，满 13 个月归档。
4. 节日抽奖、私信好友与诊断包按应用账号归属，抽奖身份见 domain/festival.dart。
5. 积分用途（11-14 夜做完，用户选择见服务端 points.service.ts 与 points_level.ts 的 [人工决策-2026-11-14 20:20:18]）：积分能花（额外挑战场次的门票，开局即扣、不退），另按近 12 个月获得的总数定等级 Lv0–Lv5（花了不减）；等级给灰度、隐藏服务与红包加权（封顶 3 倍），隐藏服务与新游戏抢先玩按等级门槛、价格、抽签或公开时刻解锁。

# 文件职责

- puzzle_rules.dart：规则契约 PuzzleRules（题面写法版本 puzzleVersion 从 1 起、改了编解码写法就在这个游戏的规则里覆写加一，挑战按「游戏@版本」下发；complexity 只在本游戏里排难易，expectedSeconds 是预计用时，difficulty 由预计用时按 puzzleDifficulty 取对数，跨游戏可比；puzzlePace 把 complexity 换成秒）、档位 PuzzleTier（入门到专家，name 发出后不改）、出题结果 PuzzleDraw（题面与参考解）、可复现随机数 PuzzleRandom（xoshiro128**，种子按 splitmix32 式展开）与解码小工具 puzzleInt、puzzleInts；挑战特性（[人工决策-2026-11-16 17:26:21]，能进挑战的游戏在自己的规则里覆写）：题库出题入口 challengeDraw（默认同 generate，tool/challenge_bank.dart 用它；过河问题排除桥与火把）、碎片 fragment、收碎片的方式 intake（PuzzleIntake：补条件或改目标）、能补的条件 slots（ChallengeSlot）与位置个数 slotRange、高档的最少步数 minimum 与答案最多能走几步 stepLimit（默认正好最少，汉诺塔放宽到 1.2 倍，人工决策在 challenge_rules.dart 的 11-17 14:17:05 那条）、答案里自带的失误 penalties（记忆闪光点错次数，服务端判定同口径）。人工决策在文件头（长期架构与 11-14 23:11 的预计用时标尺）。
- playground_game.dart 定义 PlaygroundSection、PlaygroundGroup、PlaygroundGame 和页面构造参数。登记项声明挑战资格、罚时、用时精度和 PlayClock。默认见题计时，舒尔特与记忆闪光显式开始，扫雷见题即计时。
- challenge 挑战（人工决策都在 challenge_rules.dart 文件头）：
  - challenge_rules.dart 集中注册挑战规则和 challengeGameTokens。碎片、改题位置、目标及步数从各游戏规则取得，不在这里分游戏写判定。协议和计分选择见文件头。
  - play_challenge.dart 构造关卡时解题一次，提供提交、回执 PlayVerdict、关名、碎片算式和步数提示。未知游戏、档位、题面或改写位置抛 FormatException，总览提示更新应用。
  - challenge_run.dart 的 ChallengeRunController 按服务器时间及罚时倒计时，处理开门、终章、结束与回前台刷新。按关内提交序号去重，丢回复时原样重交。同步服务端状态，页面关闭后不再通知。
  - challenge_run_page.dart 画关卡图，同一节点只出现一次。只有能进入、开门或重做的关卡提供读屏点击。门上展示算式，输错原地扣 20 秒，笔记留本机。计时只更新当前行，到点只拉一次，失败等回前台。提前结束须确认。
  - challenge_home.dart 处理登录引导、挑战目录、积分概览与进度。一次只开一局。开始前说明计时不暂停和门票开局即扣不退，积分不足不可开始，已有对局引导续玩。
  - points_page.dart 显示余额、30 天内临期积分、等级与分页流水。未配置门槛时隐藏等级。通过 UnlockAccess 确认购买，共用 unlockTerms。
- playground_catalog.dart 决定游戏归类、顺序与计时，见文件头人工决策。playground_store.dart 以队列和临时文件替换写入 playground/playground.json，损坏当空，写失败记日志并保留内存状态。clear 对应应用账号页删除游乐场与积分数据。
- play_frame.dart 的 PlaySession 管自由计时、切后台暂停、罚时、成绩与结束。预出题仅限支持挑战的纯 Dart 规则，注入测试种子时关闭。PlayFirst 档位一致才可用。挑战用服务器题面，失联时保留提交供 resubmit，关闭后忽略迟到结果。
  - 判错罚时 wrongPenalty 取预计用时四分之一，按 5 秒取整且至少 5 秒。tooFast 须同时低于 playTooFastRatio 对应时长和 playTooFastFloor，计算含罚时。显式开始的两款游戏豁免，测试默认关闭该门槛，见 test/flutter_test_config.dart。
  - PlayFrame 管操作栏、档位、状态和棋盘。换档有进度先确认，状态放不下整项换行，罚时预留位置，底栏用 CampusToastAnchor。前台走表按秒局部刷新，结果按 timeInTenths 决定是否显示十分之一秒并向下取整。
  - 挑战页写关名、档位和剩余时间，只能从头来。展示改写条件与步数限制，到点连同弹层回总览。共用档位色、棋盘外框和触感也在此文件。
- play_controls.dart 提供 PlaySwipeRecognizer、PlayDirectionPad 与 PlayPinch。方向 0 上、1 右、2 下、3 左。棋盘触摸优先于 iOS 返回，双指缩放锚定手指中点。
- play_result.dart 独立管理结果弹层。无效成绩说明原因，不给成功标识和触感。挑战在原处等核对，失败后原样重交就恢复核对态，成功展示碎片和加试，关闭回总览。
- playground_page.dart 的 PlaygroundPage 等本机记录就绪时显示加载态，随后列出最近与按子类排列的卡片，按最高难度档显示最好成绩。锁定 game.<游戏 id> 时展示条件、可购买先确认，不进最近，下架隐藏。挑战按需挂载并保留状态。
  - PlaygroundGameHost 等本机记录，转场结束再记最近。首题后台预生成最多等 firstPatience，画线入杯用 drawSteps 分帧验证。记录版本驱动局部更新，卡片图文隔离重绘，见 playground_ui_test.dart。

# 关键规则

- 出题只用 PuzzleRandom，不用 dart:math 的 Random（挑战题库与服务器要逐位复现）；规则文件不引 Flutter（tool 下的题库工具要能直接跑）。
- 给能进挑战的游戏换题面写法（puzzleVersion 加一）：先 dart run tool/challenge_vectors.dart --freeze <游戏>（把旧版本的向量搬进 server/test/vectors/challenge_judge_frozen.json），再改规则与版本号，服务端 judges.ts 给这个游戏加上新版本的判定、旧版本的留着（已发布的旧客户端还报旧版本），最后重跑向量工具；合并部署后由 challenge.yml 生成新版本题库，旧版本题库文件留在中转。服务端 challenge.e2e.test.ts 用当前向量入门档的题当题库、按第 1 版（旧文件名、只报游戏名）放，换了版本的游戏要加进 legacy 改从冻结的「游戏@1」取（11-17 冰面与汉诺塔升版本时 CI 踩过）。几个游戏同时换版本合并时，冻结文件取各家的并集，当前向量用本工具重生成。
- 判定按规则，不和参考解逐项比；每道题出之前用求解器确认可解，需要唯一解的游戏（如数织）确认唯一。
- 本机只留每游戏每档的最好用时与步数、上次档位、playgroundRecentLimit 条最近游戏和最近一局的挑战笔记。成绩不排除出云备份。
- 对局页：自由模式按登记项的 clock 开始计时（题一出现、第一下或对局页自己的「开始」），同一道题从头来清零重新计时、这一题之后不记成绩（对局页自己记的判错次数跟着清）；违规的操作轻震、退回，不算步数；解开后先放完收尾动画再弹结果；换档换题时页面自己清棋盘再调 session。
- 防乱点刷成绩（11-17 用户要求，各游戏的作弊机器人摸底与结论见下面一条）：有即时对错、错了不罚的就罚时（舒尔特点错 1 秒，骑士与无赖、逻辑网格判错与天平称球指认错罚 wrongPenalty），亮出答案的不记成绩（扫雷踩雷），从头来过的不记成绩（12-04 起从头来清零），快得不正常的不记成绩（换一道题接着蒙碰出的一两秒），挑战里试错一律交服务器计错交、不在本机白给对错。
- 11-17 摸底的特殊情况是冰面和八皇后入门题较小，随机尝试也可能极快通过。保留题型，由计时门槛筛掉异常成绩。手动实验见本机 build/superxd_verify。
- 棋盘上的文字（提示数字等）用应用字体 14 号起，跟着字号缩放；格子太小时给双指缩放，不把字缩到 14 以下。
- 不写「挑战」二字到自由模式的按钮上（那是挑战模式的名字）。
- 物理模拟用 forge2d（Box2D v3 的 Dart 绑定，C 源码由构建钩子按目标平台编译、经 FFI 调用，不依赖 Flutter，规则文件里也能跑；本机跑测试要有 clang 或 gcc，Box2D 的 MIT 声明写在 assets/third_party_notices.txt）；浮点模拟只保证同一台设备上判定稳定，所以用它的游戏 challengeable 为假。

# 测试

- playground_rules_test.dart 检查随机数逐位复现、规则判定、编解码、题量和耗时，并覆盖数织难度及汉诺塔变体最短解。
- playground_ui_test.dart 检查首页、成绩与存储、背景预出题、首题超时、计时和罚时、换档、结果、重绘、汉诺塔和数织交互。对应游戏的专用测试同时覆盖规则、坏输入和对局页。
- playground_queens_test.dart 核对唯一补法、锁定与冲突提示、撤销及大棋盘缩放。
- playground_ice_test.dart 核对滑动、碎冰与宝石、步数、随机成功率和 iOS 横滑。
- playground_lights_test.dart 核对两态与三态、环面和斜向邻接、零空间、求解与触摸反馈。
- playground_knights_test.dart 核对句式、推理和唯一解，检查判错、罚时、重开与防猜。
- playground_river_test.dart 核对过河限制和最短解，验证挑战排除桥与火把及整次撤销。
- playground_boxes_test.dart 核对最少推数、推行判定、滑动与撤销。
- playground_twentyfour_test.dart 核对有理数、乘方开方、等价解、回放与大字号运算键。
- playground_flash_test.dart 核对亮灭时序、镜像顺序、错点、后台恢复、挑战提示和读屏一致性。
- playground_balance_test.dart 核对理论上限、秤的选择、指认与标准球、最坏情形和罚时。
- playground_mines_test.dart 核对无猜求解、翻开与插旗、踩雷终局、挑战重交和手势。
- playground_loop_test.dart 核对数回推理、唯一性与解码预算，检查连画、擦除、撤销、分叉和缩放。
- playground_logicgrid_test.dart 核对约束传播、最小线索集、解码限制和判错标记。
- playground_cipher_test.dart 核对重复数字提示、有界求解、线索必要性、填数与撤销。
- playground_schulte_test.dart 核对顺序与红黑交替、揭开计时、误点罚时、触摸与读屏。
- playground_pour_test.dart 核对参考线、同机模拟、墨水、星级、障碍、分帧与后台暂停。
- account_lifecycle_test.dart 核对免教务登录的入口与课表门禁。unlock_test.dart 检查卡片显隐、购买和解锁，编排见 lib/application/CLAUDE.md。
- challenge_test.dart 覆盖签名、账号、门票、碎片、改题、读屏开门和终章、步数、加试、幂等提交、重交等待、迟到回执、到点返回、等级及大字号布局。
- challenge_vectors_test.dart 核对题面版本、题库分档、种子、碎片、最少步数与上限边界。服务端对拍、出题和积分见 server/test 下 challenge_judge、challenge_rules、challenge.e2e。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/playground lib/router.dart lib/page/section_pages.dart lib/page/login_page.dart
- 本目录的标记在 puzzle_rules.dart 文件头（长期架构）、playground_catalog.dart 文件头（登记与 17 个游戏）、challenge/challenge_rules.dart 文件头（挑战的三项选择）；入口在 router.dart（免登录）、section_pages.dart（服务页入口）、login_page.dart（登录页入口）。
