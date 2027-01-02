import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:morphnext/morphnext.dart';

import 'package:superxd/theme/campus_motion.dart';

abstract final class CampusIcons {
  static const today = LucideIcons.calendar;
  static const todaySelected = LucideIcons.calendarDays;
  // 今天页视图切换罗盘：日程卡片与垂直周课表。
  static const dailySchedule = LucideIcons.layoutList;
  static const weekGrid = LucideIcons.table2;
  static const services = LucideIcons.layoutGrid;
  static const servicesSelected = LucideIcons.layoutDashboard;
  static const messages = LucideIcons.messageSquare;
  static const messagesSelected = LucideIcons.messagesSquare;
  static const account = LucideIcons.userRound;
  static const mainAccount = LucideIcons.userRoundCheck;
  static const tag = LucideIcons.tag;
  static const tags = LucideIcons.tags;
  static const accountSelected = LucideIcons.contactRound;
  static const grades = LucideIcons.fileChartColumn;
  static const back = LucideIcons.arrowLeft;
  static const next = LucideIcons.chevronRight;
  static const previous = LucideIcons.chevronLeft;
  static const expand = LucideIcons.chevronDown;
  static const collapse = LucideIcons.chevronUp;
  static const arrowUp = LucideIcons.arrowUp;
  static const close = LucideIcons.x;
  static const eye = LucideIcons.eye;
  static const eyeClosed = LucideIcons.eyeClosed;
  static const search = LucideIcons.search;
  static const filter = LucideIcons.slidersHorizontal;
  static const sync = LucideIcons.refreshCw;
  static const edit = LucideIcons.pencil;
  static const manageSchedule = LucideIcons.calendarCog;
  static const history = LucideIcons.history;
  static const add = LucideIcons.plus;
  static const lock = LucideIcons.lockKeyhole;
  static const unlock = LucideIcons.lockKeyholeOpen;
  static const switchAccount = LucideIcons.usersRound;
  static const download = LucideIcons.download;
  static const toolbox = LucideIcons.box;
  static const video = LucideIcons.video;
  // 电影院（百宝箱的在线影视）与它的选集、换源。
  static const cinema = LucideIcons.clapperboard;
  static const episodes = LucideIcons.listVideo;
  static const manga = LucideIcons.bookMarked;
  static const bookmark = LucideIcons.bookmark;
  static const follow = LucideIcons.heart;
  static const gridView = services;
  static const coverView = LucideIcons.galleryVertical;
  static const library = LucideIcons.library;
  static const compass = LucideIcons.compass;
  static const folder = LucideIcons.folder;
  static const cloudOff = LucideIcons.cloudOff;
  static const hatGlasses = LucideIcons.hatGlasses;
  static const shieldAlert = LucideIcons.shieldAlert;
  // 百宝箱的「生活」（校园生活服务，子模块列表）与住理生活的优惠券、订单。
  static const life = LucideIcons.houseHeart;
  static const coupon = LucideIcons.ticketPercent;
  static const orders = LucideIcons.receiptText;
  // 住理生活的洗浴：开水关水、收藏到常用设备、输入设备号、按楼栋选设备。
  static const bath = LucideIcons.showerHead;
  static const favorite = LucideIcons.star;
  static const unfavorite = LucideIcons.starOff;
  static const deviceNumber = LucideIcons.keyboard;
  static const building = LucideIcons.building2;
  static const swapDevice = LucideIcons.arrowLeftRight;
  // 胖乖生活的洗衣机（含洗鞋、烘干）、吹风机、饮水机与附近门店。
  static const washer = LucideIcons.washingMachine;
  static const dryer = LucideIcons.wind;
  static const water = LucideIcons.glassWater;
  static const store = LucideIcons.store;
  // 住理生活的充值与买券（用支付宝付）。
  static const wallet = LucideIcons.wallet;
  static const shop = LucideIcons.shoppingBag;
  // 百宝箱「实验室」（测试性功能列表）与子模块「手写文档」（Panache）：烧瓶与羽毛笔图标。
  static const lab = LucideIcons.flaskConical;
  static const handwriting = LucideIcons.feather;
  static const image = LucideIcons.image;
  static const images = LucideIcons.images;
  static const camera = LucideIcons.camera;
  static const dragHandle = LucideIcons.gripVertical;
  // 排顺序、选播哪几个（开屏画作的播放顺序）。
  static const arrange = LucideIcons.arrowUpDown;
  // 学业（课表、成绩、教学评价与同步的入口）与等你来选的教务课表。
  static const academic = LucideIcons.graduationCap;
  static const evaluation = LucideIcons.clipboardCheck;
  static const saveDraft = LucideIcons.save;
  static const pendingSync = LucideIcons.calendarSync;
  static const audio = LucideIcons.music;
  static const pause = LucideIcons.pause;
  static const resume = LucideIcons.play;
  static const open = LucideIcons.externalLink;
  // 从文件安装（开发者模式的教务插件页）：选一个本机文件装进来，不用外链箭头（同页还有真正打开浏览器的一行）。
  static const installFile = LucideIcons.fileUp;
  static const web = LucideIcons.globe;
  static const settings = LucideIcons.settings;
  static const paste = LucideIcons.clipboardPaste;
  static const copy = LucideIcons.copy;
  static const manage = LucideIcons.ellipsis;
  static const delete = LucideIcons.trash2;
  static const logout = LucideIcons.logOut;
  static const success = LucideIcons.circleCheck;
  static const selectMultiple = LucideIcons.listChecks;
  static const invertSelection = LucideIcons.replace;
  static const warning = LucideIcons.circleAlert;
  static const info = LucideIcons.info;
  static const check = LucideIcons.check;
  static const reminder = LucideIcons.bell;
  static const exportCalendar = LucideIcons.calendarArrowUp;
  static const parse = LucideIcons.wandSparkles;
  static const termStart = LucideIcons.calendar1;
  static const leave = LucideIcons.calendarClock;
  static const jumpToday = LucideIcons.locateFixed;
  static const locateMe = LucideIcons.navigation;
  static const fullscreen = LucideIcons.maximize2;
  static const satelliteMap = LucideIcons.satellite;
  static const flatMap = LucideIcons.map;
  static const addPlace = LucideIcons.mapPinPlus;
  static const place = LucideIcons.mapPin;
  static const login = LucideIcons.logIn;
  static const restore = LucideIcons.rotateCcw;
  static const share = LucideIcons.share2;
  static const send = LucideIcons.send;
  static const qrCode = LucideIcons.qrCode;
  static const scanFace = LucideIcons.scanFace;
  static const scan = LucideIcons.scanQrCode;
  static const addFriend = LucideIcons.userPlus;
  // 面对面私信（蓝牙）。
  static const nearby = LucideIcons.bluetooth;
  static const removeFriend = LucideIcons.userMinus;
  static const palette = LucideIcons.palette;
  static const commonFree = LucideIcons.calendarCheck2;
  static const importSchedule = LucideIcons.import;
  static const replaceSchedule = LucideIcons.replace;
  static const mergeSchedule = LucideIcons.gitMerge;
  static const scanImage = LucideIcons.imageUp;
  static const flashlight = LucideIcons.flashlight;
  static const terms = LucideIcons.fileText;
  static const privacy = LucideIcons.shieldCheck;
  static const sourceCode = LucideIcons.codeXml;
  static const feedback = LucideIcons.messageSquareWarning;
  // 新版本反馈的好与不好。
  static const thumbsUp = LucideIcons.thumbsUp;
  static const thumbsDown = LucideIcons.thumbsDown;
  static const pin = LucideIcons.pin;
  static const unpin = LucideIcons.pinOff;
  static const course = LucideIcons.bookOpen;
  static const dayOff = LucideIcons.coffee;
  static const parcel = LucideIcons.package;
  static const phone = LucideIcons.smartphone;
  static const unbind = LucideIcons.unlink;
  static const logistics = LucideIcons.truck;
  static const developer = LucideIcons.bug;
  static const logs = LucideIcons.scrollText;
  static const exportLogs = LucideIcons.fileArchive;
  static const letter = LucideIcons.mailOpen;
  static const gift = LucideIcons.gift;
  static const celebrate = LucideIcons.partyPopper;
  // 游乐场：入口、益智板块、换一道题、新纪录、撤销与各游戏的图标。
  static const playground = LucideIcons.gamepad2;
  static const puzzle = LucideIcons.puzzle;
  static const shuffle = LucideIcons.shuffle;
  static const trophy = LucideIcons.trophy;
  static const undo = LucideIcons.undo2;
  static const flag = LucideIcons.flag;
  static const hanoi = LucideIcons.layers;
  static const nonogram = LucideIcons.grid3x3;
  static const queens = LucideIcons.crown;
  static const ice = LucideIcons.snowflake;
  static const boxes = LucideIcons.boxes;
  static const lights = LucideIcons.lightbulb;
  // 骑士与无赖：游戏图标是半边实心的盾（一半真话一半假话），标签上骑士是盾、无赖是面具。
  static const knights = LucideIcons.shieldHalf;
  static const knight = LucideIcons.shield;
  static const knave = LucideIcons.venetianMask;
  static const river = LucideIcons.sailboat;
  // 过河问题的桥与火把：「过桥」按钮与桥上那支火把。
  static const torch = LucideIcons.flame;
  // 24 点：游戏图标是计算器，对局页的运算键是加减乘除号，困难起多乘方（x 带上标）与开方（根号）。
  static const twentyfour = LucideIcons.calculator;
  static const operatorAdd = LucideIcons.plus;
  static const operatorSubtract = LucideIcons.minus;
  static const operatorMultiply = LucideIcons.x;
  static const operatorDivide = LucideIcons.divide;
  static const operatorPower = LucideIcons.superscript;
  static const operatorRoot = LucideIcons.radical;
  static const flash = LucideIcons.brain;
  // 天平称球：游戏图标与「称一下」是天平；自己做的记号「可能偏重」是向下的箭头（沉下去），「可能偏轻」用 arrowUp，「好球」用 check。
  static const balance = LucideIcons.scale;
  static const arrowDown = LucideIcons.arrowDown;
  static const mines = LucideIcons.bomb;
  // 数回：套索是一笔绕成的圈。
  static const loop = LucideIcons.lasso;
  // 逻辑网格推理：带勾的方格表。
  static const logicgrid = LucideIcons.grid2x2Check;
  // 密码破译：游戏图标是密码框（一排圆点），答案格旁的退格键。
  // [人工决策-2026-11-14 16:00:28] 不用打开的锁：挑战总览里锁着的关是合上的锁，两把锁挨着会把这一关看成「已解锁」（用户选推荐）。
  static const cipher = LucideIcons.rectangleEllipsis;
  static const backspace = LucideIcons.delete;
  static const schulte = LucideIcons.timer;
  // 画线入杯：游戏图标是画线的笔，底部操作「重画」是橡皮、放球时的「停下」是方块。
  static const pour = LucideIcons.pencilLine;
  static const erase = LucideIcons.eraser;
  static const stop = LucideIcons.squareStop;
  // 游乐场挑战与积分：挑战、钥匙、积分、限时、锁着的关、没过的关。
  static const challenge = LucideIcons.target;
  static const key = LucideIcons.keyRound;
  static const points = LucideIcons.coins;
  static const timer = LucideIcons.hourglass;
  static const locked = LucideIcons.lockKeyhole;
  static const failed = LucideIcons.circleX;
  // 电影院播放器：下一集、退出全屏、倍速、画面比例、亮度、音量（静音）、跳过片头。
  static const skipNext = LucideIcons.skipForward;
  static const exitFullscreen = LucideIcons.minimize2;
  static const speed = LucideIcons.gauge;
  static const aspectRatio = LucideIcons.ratio;
  static const brightness = LucideIcons.sun;
  static const volume = LucideIcons.volume2;
  static const mute = LucideIcons.volumeX;
  static const skipIntro = LucideIcons.chevronsRight;
  static const captions = LucideIcons.captions;
  static const pictureInPicture = LucideIcons.pictureInPicture2;
  static const mirror = LucideIcons.flipHorizontal2;
  static const route = LucideIcons.route;
  static const fastForward = LucideIcons.fastForward;
}

void configureCampusIcons() =>
    MorphCache.configure(maxMorphs: 32, maxBytes: 4 * 1024 * 1024);

const campusMorphIconPairs = <(IconData, IconData)>[
  (CampusIcons.today, CampusIcons.todaySelected),
  (CampusIcons.services, CampusIcons.servicesSelected),
  (CampusIcons.messages, CampusIcons.messagesSelected),
  (CampusIcons.account, CampusIcons.accountSelected),
];

Future<void> precacheCampusMorphIconPair(BuildContext context, int index) {
  if (index < 0 || index >= campusMorphIconPairs.length) return Future<void>.value();
  final direction = Directionality.maybeOf(context) ?? TextDirection.ltr;
  final (from, to) = campusMorphIconPairs[index];
  return precacheMorph(context, from: from, to: to, bidirectional: true, textDirection: direction).catchError((Object _) {});
}

// 开屏结束后分帧预先解析底栏四对形变图标的字形与路径计划，进入应用后第一次切栏不再现场读字体。
Future<void> precacheCampusMorphIcons(BuildContext context) => Future.wait([
  for (var i = 0; i < campusMorphIconPairs.length; i++) precacheCampusMorphIconPair(context, i),
]);

// 拉出侧栏的三道横线（今天页左上角，11-23 用户要求同 Claude）：上两道一样长、最下一道一半，左对齐，整组在图标框里居中，圆头；
// Lucide 里没有这个比例（alignLeft 是长短交错），所以自己画。颜色跟按钮的图标色（IconTheme），读屏名由外面的按钮给。
class CampusMenuGlyph extends StatelessWidget {
  const CampusMenuGlyph({super.key, this.size = 20, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _MenuGlyphPainter(color ?? IconTheme.of(context).color ?? const Color(0xFF000000)));
}

class _MenuGlyphPainter extends CustomPainter {
  const _MenuGlyphPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = size.width * .09
      ..strokeCap = StrokeCap.round;
    final long = size.width * .8, left = (size.width - long) / 2, gap = size.height * .29, middle = size.height / 2;
    canvas
      ..drawLine(Offset(left, middle - gap), Offset(left + long, middle - gap), paint)
      ..drawLine(Offset(left, middle), Offset(left + long, middle), paint)
      ..drawLine(Offset(left, middle + gap), Offset(left + long / 2, middle + gap), paint);
  }

  @override
  bool shouldRepaint(_MenuGlyphPainter oldDelegate) => oldDelegate.color != color;
}

class CampusIcon extends StatelessWidget {
  const CampusIcon(
    this.icon, {
    super.key,
    this.size,
    this.color,
    this.semanticLabel,
  });
  final IconData icon;
  final double? size;
  final Color? color;
  final String? semanticLabel;
  @override
  Widget build(BuildContext context) {
    // iOS 的返回是向左的尖角（同系统导航栏），安卓是箭头。
    final glyph = icon == CampusIcons.back && defaultTargetPlatform == TargetPlatform.iOS ? CampusIcons.previous : icon;
    final child = Icon(
      glyph,
      size: size,
      color: color,
      semanticLabel: semanticLabel,
    );
    return icon == CampusIcons.back || icon == CampusIcons.next
        ? Transform.flip(
            flipX: Directionality.of(context) == TextDirection.rtl,
            child: child,
          )
        : child;
  }
}

class CampusMorphIcon extends StatefulWidget {
  const CampusMorphIcon({
    super.key,
    required this.from,
    required this.to,
    required this.selected,
    this.size = 24,
    this.color,
  });
  final IconData from;
  final IconData to;
  final bool selected;
  final double size;
  final Color? color;
  @override
  State<CampusMorphIcon> createState() => _CampusMorphIconState();
}

class _CampusMorphIconState extends State<CampusMorphIcon>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    value: widget.selected ? 1 : 0,
  );
  bool _allowed = false;

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener((_) {
      if (mounted) setState(() {});
    });
  }

  void _update({bool animate = false}) {
    final target = widget.selected ? 1.0 : 0.0;
    if (!_allowed || !animate) {
      _controller.stop();
      _controller.value = target;
      return;
    }
    _controller.animateTo(target, curve: Curves.easeInOutCubic);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final allowed = CampusMotion.allowed(context);
    if (allowed != _allowed) {
      _allowed = allowed;
      _update();
    }
  }

  @override
  void didUpdateWidget(CampusMorphIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) _update(animate: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // [人工决策-2026-09-25 14:45:43] 图标仅随真实选中/展开状态形变；260ms无弹跳，减少动画或不可见时直接显示目标态。
  // 静止时一律画轻量字体图标 CampusIcon，只在 260ms 形变进行中才挂 MorphIcon（字形已在开屏期预热），
  // 避免推入退出二级页切换路由焦点时把底栏四个 MorphIcon 反复卸载重建。
  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: !_allowed || !_controller.isAnimating
        ? CampusIcon(
            widget.selected ? widget.to : widget.from,
            size: widget.size,
            color: widget.color,
          )
        : MorphIcon(
            from: widget.from,
            to: widget.to,
            progress: _controller,
            size: widget.size,
            color: widget.color,
          ),
  );
}
