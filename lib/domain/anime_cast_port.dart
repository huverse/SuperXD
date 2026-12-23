/// 只携带当前播放所需的数据。地址随媒体租约过期，不作持久化。
final class AnimeCastMedia {
  const AnimeCastMedia({
    required this.assetId,
    required this.title,
    required this.subtitle,
    required this.url,
    this.mediaUri,
    required this.duration,
    required this.position,
    required this.rate,
    required this.playing,
  });

  final String assetId, title, subtitle, url;

  /// 鸿蒙离线 MP4 投屏时额外提供的回环租约，原文件路径仅供宿主校验与打开。
  final String? mediaUri;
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
