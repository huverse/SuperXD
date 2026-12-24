/// 安卓和鸿蒙由系统选择目标，iOS 由播放页指定外播应用，默认 AirPlay。
enum AnimeExternalPlayer { system, vlc, infuse, senPlayer, nPlayer }

/// 只携带当前播放所需的数据。上游签名地址和请求头不作持久化。
final class AnimeCastMedia {
  const AnimeCastMedia({
    required this.assetId,
    required this.title,
    required this.subtitle,
    required this.url,
    this.mediaUri,
    this.remoteUrl,
    this.headers = const {},
    this.player = AnimeExternalPlayer.system,
    this.isCurrent,
    required this.duration,
    required this.position,
    required this.rate,
    required this.playing,
  });

  final String assetId, title, subtitle, url;

  /// 鸿蒙和 iOS 离线 MP4 的回环租约，沙盒路径不交给外部应用。
  final String? mediaUri;
  // [人工决策-2026-12-24 17:20:00] 用户手动外播时才交付上游地址与公开的播放请求头。
  final Uri? remoteUrl;
  final Map<String, String> headers;
  final AnimeExternalPlayer player;
  final bool Function()? isCurrent;
  final Duration duration, position;
  final double rate;
  final bool playing;
}

/// 系统选择器打开不代表远端已接管播放。只有交给外部应用后才直接暂停本机。
enum AnimeCastResult { opened, external, unsupported, failed }

abstract interface class AnimeCastPort {
  bool get syncPlayback;
  Stream<void> get failures;
  Stream<bool> get casting;
  Future<AnimeCastResult> open(AnimeCastMedia media);
  Future<void> updatePlayback(AnimeCastMedia media);
  Future<void> dispose();
}
