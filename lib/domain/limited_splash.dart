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
  });

  final String id;
  final String title;
  final String note;
  final String badgeLabel;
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
  // 屏幕顶端极夜底色（对齐三端系统启动窗深色 #141A22，冷启零黑闪）与底端深海冰蓝。
  final int skyTop;
  final int abyssBottom;
  // 签名墨色起止渐变（冰银 → 暖金，与画面冰晶光带同色域）。
  final int inkStart;
  final int inkEnd;

  double get aspect => width / height;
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

// [人工决策-2026-12-24 12:44:34] 首期档期已结束，移除素材与登记，保留限时开屏和重温入口供后续档期复用。
final limitedSplashes = <LimitedSplash>[];

LimitedSplash? activeLimitedSplash([DateTime? now]) {
  final instant = now ?? debugLimitedSplashNowOverride ?? DateTime.now();
  for (final splash in limitedSplashes) {
    if (splash.isActiveAt(instant)) return splash;
  }
  return null;
}
