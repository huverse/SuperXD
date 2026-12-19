// 仅用于检索，不改写原始书名。按漫画常用词与项目用字选字，以 ICU 单字转写并校正日文异体字。
// 长文案：每行首字母、繁简字对、竖线、其余同音首字母汉字，同一份数据供两种检索使用。
const _alphabet = """a奧奥闇暗愛爱礙碍|安岸按挨案矮阿
b別别彆别剝剥辦办蔔卜変变變变備备寶宝賓宾幣币佈布幫帮並并併并報报撥拨擺摆盃杯闆板標标畢毕筆笔絆绊綁绑綳绷繃绷編编罷罢補补錶表貝贝敗败輩辈辯辩辺边邊边鏢镖閉闭飽饱|不丙便保倍八兵冰包北半博吧堡壁崩巴必把播本柄步比波爸版玻班病白百背臂薄被豹遍避部霸
c醜丑叢丛產产産产從从倉仓伝传傳传側侧償偿儲储冊册沖冲衝冲湊凑齣出創创廠厂厠厕廁厕廚厨參参喫吃場场處处寵宠塵尘嘗尝嚐尝層层牀床綵彩徹彻慘惨纔才撐撑殘残滄沧測测燦灿熾炽暢畅癡痴礎础稱称籌筹麤粗純纯綢绸纏缠恥耻聰聪艙舱蒼苍蟲虫襯衬觸触詞词誠诚財财賜赐車车辭辞遲迟埰采採采鈔钞剷铲鏟铲錯错長长闖闯陳陈齒齿|串乘仇充初刺叉喰城存寸尺差常成抽拆持插撤操春曾朝村查槽次此沉猜磁秤程穿窗策船草菜藏裁赤超踩辰重除魑
d東东丟丢兌兑黨党鼕冬凍冻動动單单疊叠弔吊獃呆墊垫墮堕奪夺対对對对導导島岛帯带帶带弾弹彈弹噹当當当悳德擔担擋挡搗捣擣捣撢掸撣掸敵敌闘斗鬥斗鬭斗斷断棟栋檔档燈灯點点獨独電电盜盗膽胆盪荡蕩荡訂订誕诞読读讀读調调諜谍荳豆達达遞递遯遁釘钉釣钓鈍钝鍛锻隊队頂顶頓顿|代但低倒兜典刀到哆地堆多大定底店度弟待得懂打抖掉段洞淡渡登的盾短端笛第等答蒂袋迪道都雕鵰鼎
e兒儿阨厄爾尔悪恶惡恶額额餌饵餓饿鵝鹅|二俄恩而
f豐丰倣仿彿佛鳳凤発发發发髮发墳坟復复複复奮奋婦妇廢废憤愤撫抚楓枫氾泛汎泛煩烦瘋疯紛纷縛缚縫缝罰罚膚肤範范訪访負负費费賦赋輔辅鋒锋閥阀風风飛飞飯饭|付份分副反否夫封幅房放方服法浮父番福符繁翻芙覆返防附非
g個个箇个関关關关剛刚颳刮國国夠够宮宫乾干幹干広广廣广帰归歸归慣惯掛挂罣挂擱搁桿杆槓杠搆构構构菓果櫃柜溝沟滾滚蓋盖綱纲給给観观觀观規规詭诡該该榖谷穀谷貢贡購购貫贯貴贵趕赶軌轨過过鋼钢鈎钩鉤钩顧顾館馆龜龟|乖供光公共割功勾古各告固孤官工怪感改攻故更根格概歌港灌管裹跟隔骨高鬼鼓
h夥伙會会劃划華华號号後后閧哄鬨哄嘩哗譁哗喚唤廻回迴回壞坏壺壶懷怀恆恒戶户護护揮挥換换覈核橫横歡欢毀毁燬毁匯汇彙汇漢汉渾浑環环畫画禍祸餬糊紅红繪绘緩缓衚胡鬍胡獲获穫获話话謊谎貨货賀贺轟轰輝辉還还韓韩鴻鸿鶴鹤黃黄黒黑|乎互何候函化合含和哈好孩幻很忽恢或昏晃毫河活浒海混滑火灰狐皇簧耗航花荷虎虹衡豪魂
j舉举僅仅價价藉借俱具軍军決决凈净淨净減减幾几撃击擊击劍剑劇剧勁劲巻卷捲卷堅坚夾夹奬奖獎奖姦奸姊姐薑姜姫姬嬌娇傢家將将儘尽盡尽侷局跼局屆届徑径驚惊懼惧擠挤據据舊旧機机傑杰極极槳桨檢检潔洁漿浆漸渐燼烬監监積积競竞牋笺箋笺簡简緊紧糾纠級级紀纪經经結结絕绝絶绝繼继績绩羈羁膠胶腳脚艦舰艱艰節节荊荆薦荐見见覺觉計计記记講讲訣诀謹谨賤贱踐践較较輯辑進进跡迹蹟迹醬酱鑑鉴鑒鉴鍵键鋸锯鏡镜間间階阶際际靜静駿骏雞鸡鷄鸡|久九交京今件佳假健剪加即及句叫吉君均基境嫁寄尖就居巨己建戒戟截拒捷接揭教景架激焦甲界疾矩禁箭籍精聚街角解警距近酒金降集
k虧亏剋克尅克況况凱凯睏困塊块殼壳誇夸寬宽庫库開开釦扣擴扩摳抠曠旷崑昆檻槛欵款潰溃窺窥課课顆颗餽馈饋馈|刻卡口可坤客康快括控柯框狂看科空考跨靠
l兩两臨临麗丽楽乐樂乐亂乱瞭了喨亮侖仑崙仑倫伦蘭兰涼凉凜凛劉刘勵励勞劳盧卢滷卤鹵卤曆历歷历厲厉釐厘呂吕嚨咙嘍喽嶺岭簾帘錄录録录憐怜戀恋懶懒僇戮攏拢攔拦撈捞斂敛歛敛來来欄栏樑梁稜棱樓楼淪沦淚泪漣涟濾滤濫滥瀾澜霊灵靈灵爐炉煉炼鍊炼爛烂貍狸獵猎瑯琅療疗禮礼離离籠笼籃篮類类纍累練练絡络綠绿緑绿縷缕羅罗聯联臉脸臘腊蘆芦萊莱蓮莲蘿萝藍蓝慮虑蠟蜡覽览論论諒谅賴赖輪轮輛辆連连邏逻鄰邻裏里裡里鏈链鐳镭陸陆隸隶靂雳領领魯鲁齡龄龍龙|令例六冷列利力另啦律拉料旅林流浪漏烈燎率理璃留略立粒老聊莉落蕾路辣郎量隆零雷露魉鹿
m麼么麽么買买們们賣卖嗎吗媽妈冪幂廟庙彌弥瀰弥夢梦沒没滿满滅灭貓猫瑪玛碼码祕秘綿绵脈脉懞蒙蠻蛮覓觅謀谋謎谜邁迈錨锚門门悶闷麵面馬马罵骂駡骂鳴鸣麥麦蔴麻|免冒名命墨妙妹媒密幕忙慢描摩敏明木末枚某模母每漫盟目矛磨祢秒米美萌迷魅魔默
n內内農农嚙啮囓啮齧啮孃娘寧宁唸念惱恼擬拟濃浓納纳紐纽腦脑膩腻諾诺鈕钮鬧闹難难鳥鸟|你南哪囊女奶尼年弄拿挪楠男能逆那
o歐欧|偶
p僕仆憑凭龐庞撲扑拋抛樸朴砲炮礮炮盤盘蘋苹評评譜谱貧贫賠赔舖铺鋪铺頻频飄飘騙骗|偏判匹品坡屏平批拍拼排旁普曝朋派片牌皮破碰票篇胖跑配霹魄
q喬乔親亲傾倾悽凄淒凄勸劝懃勤區区卻却啓启啟启墻墙牆墙寢寝豈岂慶庆棄弃強强慼戚搶抢麯曲權权槍枪棲栖橋桥気气氣气淺浅潛潜牽牵毬球瓊琼確确窮穷竊窃竅窍簽签籤签羣群翹翘薔蔷請请謙谦譴谴趨趋軀躯輕轻遷迁釺钎欽钦錢钱箝钳鉗钳驅驱騎骑齊齐|七且全其切券前千去取器圈奇契妻崎嵌恰情拳擎旗晴期棋求清渠犬秋秦穹缺起趣青
r擾扰潤润熱热紉纫絨绒繞绕榮荣認认讓让軟软閏闰|人仍任入刃如容忍日染柔溶然燃若
s絲丝喪丧書书傘伞傷伤獸兽刪删剎刹賸剩勢势昇升陞升廈厦叄叁雙双聖圣聲声嬸婶孫孙實实審审壽寿屍尸屬属歲岁帥帅師师慫怂懾慑搧扇掃扫損损蒐搜攝摄擻擞収收數数時时曬晒術术殺杀鬆松樞枢樹树瀋沈灑洒澀涩滲渗溼湿濕湿爍烁燒烧獅狮瑣琐碩硕俬私稅税竪竖豎竖筍笋篩筛紗纱紳绅紹绍綏绥繩绳縮缩繕缮聳耸肅肃腎肾勝胜捨舍蘇苏薩萨藷薯蝨虱雖虽蝕蚀視视設设識识訴诉試试詩诗說说説说誦诵誰谁賒赊贖赎賞赏賽赛贍赡輸输適适痠酸釋释鎖锁閃闪隨随順顺飾饰駛驶騷骚|三上世事什伸使侍刷匙十受史商善四士失始守室宿射少尚山市式思所手授擅斯是束死水深生申省矢石砂碎示社神稍算素索舒色蛇身述送速食首鼠
t體体鬀剃廳厅檯台臺台颱台嘆叹歎叹聽听団团團团糰团図图圖图頭头屜屉態态託托搨拓撻挞攤摊條条橢椭塗涂濤涛燙烫禿秃統统脫脱騰腾籐藤蛻蜕討讨談谈貼贴鐵铁銅铜題题|他停偷兔同土堂塔填天太套它屠庭徒投抬拖挑探推提替桶添炭特突童跳退透途通
w萬万為为爲为烏乌偉伟偽伪僞伪務务臥卧衛卫吳吴嗚呜餵喂圍围塢坞彎弯輓挽摀捂無无汙污渦涡溫温灣湾翫玩穩稳窩窝紋纹維维網网襪袜誣诬誤误謂谓違违問问聞闻霧雾頑顽|五亡伍位午味唯外威完尾往微悟我握文晚未武物王瓦魍
x習习鄉乡俠侠興兴寫写兇凶勛勋勳勋協协廂厢縣县敘叙籲吁嚮向曏向嚇吓鹹咸響响嘯啸噓嘘囂嚣學学憲宪尋寻峽峡蓆席倖幸絃弦卹恤懸悬戲戏挾挟攜携顯显曉晓洶汹洩泄瀉泻燻熏犧牺狹狭獻献現现癬癣係系繫系縴纤纖纤綫线線线細细絢绚綉绣繡绣緒绪續续羨羡脅胁蕭萧虛虚蝦虾蠍蝎釁衅銜衔襲袭訓训訊讯許许詢询詳详諧谐謝谢賢贤軒轩轄辖選选遜逊銷销閑闲閒闲険险險险項项須须鬚须驍骁鮮鲜|下些享仙信修像兄先卸吸哮喜型夏姓小希序形循心性息想效斜新旋星杏析校械洗消湘熄玄相秀笑箱翔血行西象邪醒限雄雪需香
y與与業业嚴严枒丫義义於于雲云亞亚億亿儀仪優优餘余傭佣養养勻匀醫医壓压厭厌葉叶員员詠咏齩咬嚥咽啞哑喲哟園园圓圆娛娱嬰婴醼宴堯尧嶼屿巖岩應应異异彞彝彥彦禦御憶忆憂忧懮忧悅悦癒愈願愿揚扬擁拥搖摇暈晕楊杨樣样櫻樱慾欲慇殷湧涌淵渊漁渔遊游煙烟菸烟燄焰爺爷猶犹獄狱瑤瑶瘍疡癰痈癢痒鹽盐硏研硯砚窯窑粵粤約约繹绎緣缘纓缨燿耀輿舆轝舆艷艳豔艳藝艺熒荧蔭荫葯药薬药藥药瑩莹螢萤營营藴蕴蘊蕴蟻蚁蠅蝇譽誉議议訝讶譯译詣诣語语誘诱誼谊諺谚謠谣謡谣贏赢躍跃踴踊軋轧轅辕運运遠远踰逾遺遗遙遥郵邮鬱郁鄖郧醖酝醞酝鑰钥銀银閱阅閲阅陽阳陰阴隱隐頁页預预穎颖顏颜顔颜飲饮驗验魚鱼鷹鹰|一乙也以依倚允元勇原又友右因域夜央妖宇已延引影意掩易映月有永沿洋浴源溢演漾牙用由疑眼硬移育英衣要言越迎逸遇邀野院音
z専专專专爭争眾众衆众姪侄偵侦債债茲兹準准鑿凿則则製制佔占隻只週周囑嘱譟噪墜坠壯壮妝妆粧妆嶄崭帳帐幟帜幀帧莊庄張张徵征誌志総总總总戦战戰战紮扎執执摺折擇择摯挚掙挣擲掷攢攒齋斋斬斩晝昼暫暂雜杂棗枣柵栅棧栈樁桩搾榨氈毡註注澤泽濁浊漲涨漬渍滯滞竈灶災灾燭烛狀状猙狰豬猪癥症皁皂皺皱盞盏眞真睜睁矚瞩磚砖種种築筑蹧糟縱纵紙纸組组織织終终綜综綻绽綴缀職职腫肿脹胀臟脏髒脏緻致蟄蛰裝装証证證证詛诅詐诈診诊謅诌誅诛諸诸諄谆貞贞責责賬账質质貯贮賊贼贓赃贜赃資资贅赘賺赚讚赞贊赞贈赠趙赵蹤踪転转轉转軸轴載载輾辗轍辙這这鄒邹鄭郑針针鍾钟鐘钟鑽钻鎮镇閘闸陣阵駐驻驟骤|中主之住佐作值做再助卓咒在址坐增子字宙展左座怎找指捉摘撞支政整族早智最柱桌止正治照珠直知祖租窄站章竹罩罪置者自至舟著葬蛛蜘走足追逐造遮阻障震""";

final _index = _buildIndex();
final _space = RegExp(r'\s+');
final _punctuation = RegExp(r'[\s\p{P}\p{S}]', unicode: true);

({Map<int, int> fold, Map<int, int> initials}) _buildIndex() {
  final fold = <int, int>{};
  final initials = <int, int>{};
  for (final line in _alphabet.split('\n')) {
    final letter = line.codeUnitAt(0);
    final separator = line.indexOf('|');
    assert(separator.isOdd && line.runes.length == line.length);
    for (var i = 1; i < separator; i += 2) {
      final canonical = line.codeUnitAt(i + 1);
      fold[line.codeUnitAt(i)] = canonical;
      initials[canonical] = letter;
    }
    for (var i = separator + 1; i < line.length; i++) {
      initials[line.codeUnitAt(i)] = letter;
    }
  }
  return (fold: fold, initials: initials);
}

String normalizeMangaSearchText(String input) {
  if (input.isEmpty) return '';
  final buffer = StringBuffer();
  for (final unit in input.codeUnits) {
    buffer.writeCharCode(switch (unit) {
      0x3000 => 0x20,
      >= 0xff01 && <= 0xff5e => unit - 0xfee0,
      >= 0x30a1 && <= 0x30f6 => unit - 0x60,
      >= 0x4e00 && <= 0x9fff => _index.fold[unit] ?? unit,
      _ => unit,
    });
  }
  return buffer.toString().toLowerCase().trim().replaceAll(_space, ' ');
}

String mangaPinyinInitials(String input) => _initials(normalizeMangaSearchText(input));

String _initials(String normalized) {
  final buffer = StringBuffer();
  for (final unit in normalized.codeUnits) {
    if (unit >= 0x61 && unit <= 0x7a || unit >= 0x30 && unit <= 0x39) {
      buffer.writeCharCode(unit);
    } else if (_index.initials[unit] case final letter?) {
      buffer.writeCharCode(letter);
    }
  }
  return buffer.toString();
}

/// 换行分字段，归一化后的搜索词不含换行，短语不会跨字段命中。
String mangaSearchIndexText(Iterable<String> fields) {
  final values = <String>{};
  for (final field in fields) {
    final normalized = normalizeMangaSearchText(field);
    if (normalized.isEmpty) continue;
    final compact = normalized.replaceAll(_punctuation, '');
    final initials = _initials(normalized);
    values.add(normalized);
    if (compact.isNotEmpty) values.add(compact);
    if (initials.isNotEmpty) values.add(initials);
  }
  return values.join('\n');
}

/// 不用首字母推断同书。短标题被长标题包含时，按覆盖比例降权，其余按相邻双字多重集算 Dice。
double mangaTitleSimilarity(String a, String b) {
  final left = normalizeMangaSearchText(a).replaceAll(_punctuation, '');
  final right = normalizeMangaSearchText(b).replaceAll(_punctuation, '');
  if (left.isEmpty || right.isEmpty) return 0;
  if (left == right) return 1;
  final x = left.runes.toList(), y = right.runes.toList();
  if (x.length < 2 || y.length < 2) return 0;
  if (left.contains(right) || right.contains(left)) {
    final ratio = x.length < y.length ? x.length / y.length : y.length / x.length;
    return 0.5 + 0.5 * ratio;
  }
  // 两个 Unicode 标量各占 21 位。
  final grams = <int, int>{};
  for (var i = 1; i < x.length; i++) {
    final key = (x[i - 1] << 21) | x[i];
    grams[key] = (grams[key] ?? 0) + 1;
  }
  var overlap = 0;
  for (var i = 1; i < y.length; i++) {
    final key = (y[i - 1] << 21) | y[i];
    final count = grams[key] ?? 0;
    if (count > 0) {
      overlap++;
      grams[key] = count - 1;
    }
  }
  return 2 * overlap / (x.length + y.length - 2);
}
