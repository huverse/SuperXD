import 'package:superxd/domain/campus_clock.dart';

// 限时开屏的画面来源：video 播放随包的无音轨视频，shader 由片段着色器实时绘制（不依赖视频解码）。
enum LimitedSplashMode { video, shader }

// [人工决策-2026-12-15 23:15:00] 首个限时动态开屏（SuperXD Spring 2.0.0-spring.1 发布）：
// 固定北京时间 2026-12-16 00:00:00 至 2026-12-23 00:00:00（7 天档期）内，每次正常冷启动优先展示动态视频开屏
// （纯画面无音轨，随时轻点或点「跳过」秒进，不打乱用户静态画作轮换位置），档期结束后自动切回常规开屏画作轮换；
// 档期内同步在「关于 › 开屏画作」顶部呈现限时卡片供重温，期满自动隐藏。画面版权归原权利人所有，不随 GPL 授权。
class LimitedSplash {
  const LimitedSplash({
    required this.id,
    required this.title,
    required this.note,
    required this.badgeLabel,
    required this.videoAsset,
    required this.posterAsset,
    required this.width,
    required this.height,
    required this.duration,
    required this.startsAt,
    required this.endsAt,
    required this.topHorizon,
    required this.bottomHorizon,
    required this.skyTop,
    required this.abyssBottom,
    required this.inkStart,
    required this.inkEnd,
    this.credit = '',
  }) : mode = LimitedSplashMode.video;

  // 实时着色器开屏：posterAsset 就是着色器采样的底片，也用于重温卡片；没有视频与天幕采样色。
  const LimitedSplash.shader({
    required this.id,
    required this.title,
    required this.note,
    required this.badgeLabel,
    required this.posterAsset,
    required this.width,
    required this.height,
    required this.duration,
    required this.startsAt,
    required this.endsAt,
    required this.skyTop,
    required this.abyssBottom,
    required this.inkStart,
    required this.inkEnd,
    required this.credit,
  }) : mode = LimitedSplashMode.shader,
       videoAsset = '',
       topHorizon = const [],
       bottomHorizon = const [];

  final LimitedSplashMode mode;
  final String id;
  final String title;
  final String note;
  final String badgeLabel;
  // 影像来源署名，显示在重温卡片上；为空不显示。
  final String credit;
  final String videoAsset;
  final String posterAsset;
  final int width;
  final int height;
  final Duration duration;
  // 限时窗口按 UTC 绝对时刻判定，左闭右开 [startsAt, endsAt)。
  final DateTime startsAt;
  final DateTime endsAt;
  // 视频稳态画面顶边与底边 6 段中位采样色（ARGB），用于竖屏上下无接缝羽化融合。
  final List<int> topHorizon;
  final List<int> bottomHorizon;
  // 屏幕顶端极夜底色（对齐三端系统启动窗深色 #141A22，冷启零黑闪）与底端深色。
  final int skyTop;
  final int abyssBottom;
  // 签名墨色起止渐变（冰银 → 暖金）。
  final int inkStart;
  final int inkEnd;

  double get aspect => width / height;
  // 档期总天数。
  int get totalDays => remainingDaysAt(startsAt);

  bool isActiveAt(DateTime instant) {
    final utc = instant.toUtc();
    return !utc.isBefore(startsAt) && utc.isBefore(endsAt);
  }

  // 档期内剩余展示天数（向上取整，至少 1 天）；档期外返回 0。
  int remainingDaysAt(DateTime instant) {
    if (!isActiveAt(instant)) return 0;
    final remaining = endsAt.difference(instant.toUtc()).inMicroseconds;
    return (1 + (remaining - 1) ~/ Duration.microsecondsPerDay).clamp(1, 30);
  }
}

// 仅测试覆写当前时钟用，生产环境为 null。
DateTime? debugLimitedSplashNowOverride;

// [人工决策-2026-12-24 12:44:34] 首期档期已结束，已移除素材与登记；本期上线自制实时着色器限时开屏《初光》。
// 罗曼空间望远镜首光 × 平安夜（北京时间 2026-12-24 00:00 至 2027-01-04 00:00，共 11 天）。
// 底片是 NASA 2026-12-07 发布的猎户座大星云拼接影像的裁切版，机构署名取自 NASA 原文的 Credits 行。
final roman2026ChristmasSplash = LimitedSplash.shader(
  id: 'roman_2026_christmas',
  title: '初光',
  note: '罗曼望远镜首光 · 圣诞限时开屏',
  badgeLabel: 'FIRST LIGHT · CHRISTMAS EVE',
  posterAsset: 'assets/paintings/roman_2026_orion.webp',
  width: 1200,
  height: 1159,
  duration: const Duration(milliseconds: 5600),
  startsAt: DateTime.utc(2026, 12, 23, 16, 0, 0),
  endsAt: DateTime.utc(2027, 1, 3, 16, 0, 0),
  skyTop: 0xFF141A22,
  abyssBottom: 0xFF070B14,
  inkStart: 0xFFE6F1FB,
  inkEnd: 0xFFFFE2AE,
  // 长文案：NASA 公有领域影像来源署名与二次裁切调色标注。
  credit: '影像 NASA、STScI、Caltech/IPAC · 公有领域 · 已裁切调色',
);

// 签名下方的主标与问候。档期从平安夜跨到元旦，按校园时区的当天取，免得新年里还写平安夜快乐。
typedef SplashGreeting = ({String label, String message});

SplashGreeting romanSplashGreetingAt(DateTime instant) {
  final day = campusInstant(instant);
  return switch ((day.month, day.day)) {
    (12, 25) => (label: 'FIRST LIGHT · CHRISTMAS DAY', message: '向深空凝望 · 圣诞快乐'),
    (12, > 25) => (label: 'FIRST LIGHT · WINTER 2026', message: '向深空凝望 · 岁末安好'),
    (1, _) => (label: 'FIRST LIGHT · NEW YEAR 2027', message: '向深空凝望 · 新年快乐'),
    _ => (label: roman2026ChristmasSplash.badgeLabel, message: '向深空凝望 · 平安夜快乐'),
  };
}

final limitedSplashes = <LimitedSplash>[roman2026ChristmasSplash];

LimitedSplash? activeLimitedSplash([DateTime? now]) {
  final instant = now ?? debugLimitedSplashNowOverride ?? DateTime.now();
  for (final splash in limitedSplashes) {
    if (splash.isActiveAt(instant)) return splash;
  }
  return null;
}
