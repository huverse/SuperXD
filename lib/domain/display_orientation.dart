// [人工决策-2026-12-18 17:20:23] 5A 影院和漫画共用窗口。主界面保持原有竖屏，页面只释放自己取得的租约。
enum DisplayOrientationRequest { portraitLocked, landscape, free, reversePortrait }

enum DisplayUiChrome { edgeToEdge, immersiveSticky }

abstract interface class DisplayLease {
  // 可在原生调用完成前释放。重复调用等同一次，均等待恢复完成。
  Future<void> get ready;
  Future<void> release();
}

abstract interface class DisplayOrientationPort {
  // 最新的有效租约决定方向与系统栏。应用失败时撤销本次租约，错误经 ready 返回。
  DisplayLease acquire(Object owner, DisplayOrientationRequest orientation, DisplayUiChrome chrome);

  // owner 按页面实例区分。隐身内容首帧前等开启成功，敏感内容完全离屏后再关闭或释放最后一个租约。
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed);
}
