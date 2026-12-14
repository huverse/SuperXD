# playground/puzzle 益智板块

定位：益智板块的游戏，一个游戏一个子目录，规则（纯 Dart）与对局页各一个文件。框架与契约见 lib/playground/CLAUDE.md。

# 文件职责

- hanoi 汉诺塔（移动与规划）：
  - hanoi_rules.dart 的 HanoiRules 生成合法开局与目标。HanoiVariant 的经典、相邻、循环编码保持兼容。_HanoiSearch 按方向广搜最少步与解，按 _window 选目标并用 hanoiLooser 确认限制生效。每步编码起点 × 4 + 终点，限制见 hanoiMaxMoves、hanoiMaxDisks。高档按最少步数乘 hanoiStepPercent 对应比例后向下取整。旧版服务端向量见 challenge_judge_frozen.json。
  - hanoi_page.dart 支持点选与原始指针拖放，使用独占识别器。盘子同明度、按 OKLCH 色相排开，目标缩略图同号同色。拿起不提示可放位置。箭头和读屏表达方向，违规退回并提示，成功移动收起提示。挑战隐藏目标时标柱号，整塔移到其他任一柱就交服务器核对。
- nonogram 数织（格子谜题）：
  - nonogram_rules.dart 生成分块图案。按 _tiers 控制边长、行内段数和推理轮数，不出空行，入门避免对称造成题量不足。nonogramSolveLine 用动态规划推单行，nonogramLineSolve 须能无猜解完。答案为行优先的 0、1 字符串。
  - nonogram_page.dart 单指锁行或列拖涂、标叉，起点已有同类标记则擦除，否则后续只改空格。按笔撤销，第二指落下取消本笔并允许缩放。提示与格对齐，满足时淡出，读屏逐格操作。
- queens 八皇后（逻辑推理）：
  - queens_rules.dart 用 queensSolve 先推唯一候选再试探最窄行列，找到第二个解就停。锁定皇后到补法唯一，再去冗余，高档偏向深推理。按行存列号，空位为 -1。解码检查 queensMaxSize 和已知皇后冲突。
  - queens_page.dart 点击放取，长按只看攻击范围，锁定不可改。允许冲突并连线标色，按步撤销。小格可放大和平移。挑战问号行隐藏锁定皇后且不参与本机判断，原题交服务器核验。
- ice 冰面滑行（移动与规划）：
  - ice_rules.dart 用 iceMove 和 iceReplay 检查滑行，求解以位置、宝石和碎冰为状态。按 _plans 限制步数、机制与 iceWanderOdds。收齐宝石且限步内停在终点才通过，iceExits 只取与终点最少步数相同的出口。IceTile 只在末尾追加，步数和薄冰上限见 iceMaxMoves、iceMaxThin。拒收上限内不可解题，旧版只留服务端。
  - ice_page.dart 方向键或滑动，按距离播放，撤销倒放。停下才更新宝石和碎冰，静态层按题缓存。落洞或步数用完停用方向键并播报，可撤销或重来。候选出口仅标序号，不标终点。
- lights 点灯（格子谜题）：
  - lights_rules.dart 组合十字或斜十字、环面、两态或三态，LightsShape 编码稳定。lightsSolutions 在 GF(2) 或 GF(3) 上消元，lightsSolve 枚举解取最少下数。lightsMatters 验证变体有效，高档用满秩题。解码拒收全亮、不可解的题，答案最多 lightsMaxPresses 次。旧版向量留服务端。
  - lights_page.dart 一行展示并播报规则。热区含缝和卡边，按下格决定落点。按住只显示影响范围，含环面另一边。变化从当前亮度续接，三态撤销退一级。全亮按中心向外收尾，减少动画直接到位。
- knights 骑士与无赖（逻辑推理）：
  - knights_rules.dart 按座位和 KnightsClaimKind 编码声明，句式编号不变。枚举身份，要求每句真假与说话人身份一致且唯一。knightsReasoning 区分单句与联合推理，按档限制。解码只收参数合法且唯一的题。
  - knights_page.dart 卡片直接选身份、再点取消，按步撤销。填满后只标不一致者，挑战中隐藏人数的发言者不标。自由模式判错罚 wrongPenalty，见 _judge。正确后翻卡再弹结果。
- river 过河问题（移动与规划）：
  - river_rules.dart 的 RiverVariant 含农夫、大人与小孩、父子、家庭及桥与火把。riverCheck 在开船时检查船上、两岸、划船资格与火把。riverSolve 求最少次数或最短分钟，riverNeeded 核对机制生效。RiverRole.code、riverFamilyNames 和 riverPrey 只追加。解码校验角色、开局和可解性，最多 riverMaxCrossings 次。
  - challengeDraw 排除 riverChallengeless 的桥与火把，避免题面泄露碎片。自由模式和判定仍支持。决定见该方法。
  - river_page.dart 点人上船或下船，标出划手，桥题按分钟。违规不动并指出原因与相关人，下次有效操作收提示。靠岸后船上人计入该岸，撤销退回整次渡河及耗时。读屏包含位置和划船资格。
- boxes 推箱子（移动与规划）：
  - boxes_rules.dart 从完成局面倒推，按 _tiers 挑最少推数和换向、换箱段数。boxesSolve 用正向 A* 核对最优解，按箱子位置与玩家可达区去重。boxesStep 和 boxesReplay 逐步判，答案按方向编码，最多 boxesMaxMoves 步。
  - boxes_page.dart 滑动或按方向键走一格，撞墙或推不动不计步。状态仅计推数，撤销按步且连箱子退回。静态层按题和配色缓存，完成后依次跳动再弹结果。
- twentyfour 24 点（数字计算）：
  - twentyfour_rules.dart 以 TwentyFourValue 精确计算有理数，允许负数。普通及以下限四则，困难起加乘方与精确开方，指数、结果和步数上限见 twentyFourMaxExponent、twentyFourLimit、twentyFourMaxSteps。开方排除 0、1。twentyFourAnalyze 合并等价解，困难与专家的解数限制及分数要求见文件头。
  - 运算集随题面发送。每步存两张牌的位置和运算码，开方两位置相同，二元结果放第二张。twentyFourMerge 与 twentyFourReplay 校验重放，拒收无解题。
  - twentyfour_page.dart 点卡与运算合成，分数上下排列。开方原位换值且保留选中。运算键随题显示，窄屏六键两行，算式和读屏表达幂与根号。违规说明原因，撤销倒放。挑战选定问号牌后，同步桌面和撤销记录，重来保留。
- flash 记忆闪光（记忆与反应）：
  - flash_rules.dart 的 FlashVariant 编码稳定。位置、顺序、倒序和数字顺序分档，每轮含备用组，点错轮换。flashPattern 的镜像只改左右位置，flashExposure 决定亮起时长。flashTap 判单次，flashMistakes 重放计错并对应 penalties。最多 flashMaxAttempts 次，旧版向量留服务器。
  - flash_page.dart 点开始计时，按规则展示和接收作答。数字顺序点第一格或到时原位藏数，镜像也不移动。点错后画面和读屏都只标亮过的位置及序号，不暴露镜像，见 _answerOf 与 challenge_rules.dart。提示行留高。使用 Timer 保持亮灭时长，减少动画只去渐变，后台返回重亮本组。
- balance 天平称球（逻辑推理）：
  - balance_rules.dart 的 pools 决定题型与档位。balanceTight 要求给定次数刚好够用。balanceRespond 不预定假球，按剩余求解所需的最坏次数选回答，同分按种子与轮次定。balanceSolvable、balanceSolve 用极小极大或球对位集求解，balanceTreeBits 评估策略树。
  - 答案重放等量称法和结果，最后仅剩指认的情况才通过。「都是真的」为空列表且不带轻重。拒收组合矛盾、超过 balanceMaxTotal 或给定次数内无解的题。双假球不和标准球、未知轻重或可能都真混用。
  - balance_page.dart 支持放盘、拿回和标记，标准球不能标或指认。空盘或不等量拒称，称量不撤销，耗尽次数只可指认。按题型选轻重、两个假球或都真。自由模式指认错误罚 wrongPenalty，见 _confirm。读屏逐球提供位置和记号。
- mines 扫雷（格子谜题）：
  - mines_rules.dart 从非边缘安全起点出题，邻格无雷。minesSolve 按单格、子集、全局逐层推理，拒绝需猜或开局已清题。minesDeep 与 minesSeconds 控制推理量和用时。minesStep、minesReplay 校验翻开与连开，答案不含插旗，不允许踩雷、重复翻或越界。
  - mines_page.dart 长按在两种模式下都切换插旗，移动越界或第二指取消。旗数匹配才允许数字连开，读屏提供自定义操作。踩雷前能撤销，棋盘可缩放和平移。
  - 自由模式踩雷揭开全部雷、锁盘停表且不可撤销，原地提供重来和换题，该题不再记成绩。挑战只露踩到的雷并交服务器记错，交上前不能重来，断网允许重交，无换题。见 _lose 上方人工决策。
- loop 数回（格子谜题）：
  - loop_rules.dart 从连通无洞的区域生成单圈，删数字时限制 _removalBudget。loopSolve 先推理再试探，数到第二解即停。解码必须在 loopDecodeBudget 内证得唯一。LoopGrid 索引先横后竖，保持兼容。答案为边的二进制串，loopInside 给碎片，loopDeduce 仅供测试。
  - loop_page.dart 点边或拖动画线、标叉和擦除，按笔撤销。拦截分叉并提示，超出数字标警示色。挑战问号格不参与本机判断和提示。小格可缩放，读屏逐格提供四边操作。
- logicgrid 逻辑网格推理（逻辑推理）：
  - logicgrid_rules.dart 用两两排除表做约束传播，最少候选优先分支，数到第二解即停。删线索时超节点预算重出，题面要求参数合法、解唯一、线索无冗余。logicGridKinds 仅追加，LogicGridClueKind 的 code 保持兼容。座位是唯一有序类。
  - logicgrid_page.dart 固定表头，表格和线索分区滚动。弹层填值、挪值或排除，挪值一起撤销，线索使用标记不记步。填满判错仅标不成立的线索并滚至首处，自由模式按 _judge 罚时。挑战提交失败保留重交。
- cipher 密码破译（逻辑推理）：
  - cipher_rules.dart 每组数字互异。cipherHint 计算同位和错位提示，重复数字不多算。cipherSolve 数到第二解即停，cipherReasoning 控制单行和联合推理。删冗余线索，解码拒绝不唯一题，答案还需满足位数、范围及不重复。
  - cipher_page.dart 跨行和键盘联动数字记号，填数与记号均可撤销。答案区停在底部，过矮时整体滚动。填满后点确认，判错只标不符行，挑战隐藏位置数的行不标。答案变动清错，正确后依次亮起再弹结果。
- schulte 舒尔特方格（记忆与反应，拼手速、不进挑战）：
  - schulte_rules.dart 单色顺点，专家按黑升红降交替且黑先。schulteTarget 给目标顺序，按种子洗牌。SchulteVariant 编码不改。每数只出现一次，答案只记正确点按，顺序与总数都要一致。
  - schulte_page.dart 开始前遮住数字和颜色，读屏只露开始。按下选格、抬手计次，超容差作废，各指独立。误点罚 1 秒，重复已点格不罚。换题和重来清空并遮盖。红黑兼用实心和描边区分，用时含罚时写到 0.1 秒。见 _started 和罚时的人工决策。
- pour 画线入杯（物理，只进自由模式）：
  - pour_rules.dart 使用整数厘米坐标，y 向下。PourSimulation 用 forge2d 固定 pourStep 与子步，线段静止、风车匀速。球全部入杯且连续 0.5 秒近静止才通过，越界或超过 pourMaxSteps 失败。判定只保证同机稳定，PourKind 编码不改。
  - _tiers 选题型与墨水。参考线、上下移动 6 单位及按手指重描均须能进，空画不能进，多笔少一笔、绕障或风车走直坡不能过。pourAnswerValid 查坐标、数量、墨水和起点距离，pourStars 按参考线长定星。generateSteps 与同步出题共用规则，在物理世界释放后暂停。
  - pour_page.dart 按 pourMinSegment 取点，墨尽或碰球停笔。放球期间只能停下，不能绘制。按真实时间推进，每帧最多追 4 步，后台暂停。缓存静态路径，墨水条提示星级，结果写星数但不持久化。减少动画时直接到位，读屏提供布局、墨水和结果。

# 加一个游戏的步骤

1. 在本目录建子目录，照 hanoi 目录的命名写规则文件（实现 PuzzleRules，只用 PuzzleRandom 出题，出题前用求解器确认可解，需要唯一解的确认唯一；解码里跑求解器的要有试探上限，同数回、逻辑网格；以后改了题面编解码写法就覆写 puzzleVersion 加一）与对局页文件（PlaySession 加 PlayFrame，棋盘自己画；文字 14 号起、触区至少 48 或可放大；违规用 playRejected，落子用 playTick；解开先放收尾动画再 showPlayResult）。
2. 在 playground_catalog.dart 登记到用户定的子类里（id 发出后不改），写一句话玩法与玩法说明；服务器核不了的（拼手速、物理模拟）challengeable 写假。
   能进挑战的：对局页收外壳出好的第一道题 first 与 PlayChallenge，一并交给会话（first: widget.first, challenge: widget.challenge），完成时 finish 带答案，判对错类在玩家确认时走 session.judge（挑战模式交服务器，错了才在本机标出哪里不对）；最少几步这类靠参考解的写法在挑战模式省掉（reference 为空）。再在 challenge/challenge_rules.dart 登记规则、把判定移植到 server/src/modules/challenge/judges（judgedVersions 登记它认得的题面写法版本）、在 test/challenge_vectors_test.dart 的样例里加一道、重跑 tool/challenge_vectors.dart，两端测试都要过。
3. 测试放这个游戏自己的文件（文件名用 playground_ 加游戏 id 加 _test，几个游戏并行开发时互不冲突）：规则部分测每档出题可解、参考解通过、违规不算、编解码往返与坏输入，页面部分走完一局并弹出结果；汉诺塔与数织的写法在 playground_rules_test.dart 与 playground_ui_test.dart。
4. 在本文件与 lib/playground/CLAUDE.md 的测试一节登记，在 CHANGELOG 的 Unreleased 下记一条（几个游戏并行开发时由合并的人统一写一条）；在模拟器上 360dp 加 1.3 倍字号与 411dp 标准两种条件下、深浅两色看过再交。

# 关键规则

- 棋盘上的拖动（涂、拖、滑）一律在棋盘范围内一落指就赢下手势竞争（EagerGestureRecognizer 或自己写的同类识别器），否则 iOS 的页面任意位置右滑返回（约 18dp 就认横向拖动）会抢走手势、整页滑走。
- 难易口径分两层（人工决策见 puzzle_rules.dart 的 11-14 23:11 那条）：complexity 按求解要走的步数与推理深度，只在本游戏里排难易、同档相近、档间单调上升；expectedSeconds 由 puzzlePace 把它换成预计用时（每个游戏的节奏系数写在旁边），difficulty 1–10 一律按预计用时取对数、跨游戏可比，挑战模式的出题、参考用时与计分都用它，服务器再按真实过关用时回调。新游戏两个都要写。
- 视觉照设计语言：颜色取 CampusPalette 的角色、不写死色值（棋子配色可从激活色推出）；动效克制、减少动画时直接到位；一次画完的图形拼成一条路径，不在 paint 里逐个画小图形。

# 测试

- 规则：playground_rules_test.dart；页面：playground_ui_test.dart。
- 八皇后：playground_queens_test.dart；冰面滑行：playground_ice_test.dart；点灯：playground_lights_test.dart；骑士与无赖：playground_knights_test.dart；过河问题：playground_river_test.dart；推箱子：playground_boxes_test.dart；24 点：playground_twentyfour_test.dart；记忆闪光：playground_flash_test.dart；天平称球：playground_balance_test.dart；扫雷：playground_mines_test.dart；数回：playground_loop_test.dart；逻辑网格：playground_logicgrid_test.dart；密码破译：playground_cipher_test.dart；舒尔特方格：playground_schulte_test.dart；画线入杯：playground_pour_test.dart（各自的规则与页面都在自己的文件里）。
- iOS 上棋盘里的横向拖动不被页面右滑返回抢走：数织与汉诺塔在 playground_ui_test.dart，冰面滑行、推箱子、扫雷、数回与画线入杯在自己的测试里。

# 人工决策检索

- 命令：grep -rn 人工决策- lib/playground/puzzle
- 本目录的标记在 hanoi/hanoi_page.dart 文件头（拿起时不亮出能放的柱子；11-19 盘子按 OKLCH 色相排开、写号码、目标同款盘子）、hanoi/hanoi_rules.dart 的 hanoiStepPercent 处（挑战高档放宽到最少步数 1.2 倍）、twentyfour/twentyfour_rules.dart 文件头（24 点允许负数、困难起加乘方与开方、专家档的要求）、mines/mines_page.dart 的 _lose 上方（踩雷即结束、长按插旗；踩过雷的题不记成绩、挑战里不揭开全部雷并计错交）、knights/knights_page.dart 与 logicgrid/logicgrid_page.dart 的 _judge、balance/balance_page.dart 的 _confirm（自由模式判错罚时）、knights/knights_page.dart 的 _submit（挑战里填满即交的判对错类连不上时提示条带「重交」，逻辑网格同）、river/river_rules.dart 的 challengeDraw 上（挑战里不出桥与火把）、flash/flash_page.dart 的阶段提示行（保留）、_answerOf 上方（点错后按亮过的格标、不露出镜像）、 schulte/schulte_page.dart 的 _started 上（开局盖住、用时写到 0.1 秒；点错罚时 1 秒取代点错不罚时）与 balance/balance_rules.dart 的 pools 上方（普通档 9 到 11 个球取代 10 个球、可能都是真的、删 16 个球称 4 次）；用户对游戏清单的选择在 lib/playground/playground_catalog.dart 文件头。
