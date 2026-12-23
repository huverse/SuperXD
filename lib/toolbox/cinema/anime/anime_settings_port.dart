/// 播放器和离线队列的附加偏好。基础项仍使用工作区已有的 AnimeSettings。
/// 显式区分参数类型，避免误把倍速当作整数或将开关作为数值写回。
enum AnimeDefault<T extends Object> {
  playbackSpeed<double>(1),
  autoNext<bool>(true),
  episodeConcurrency<int>(2),
  segmentConcurrency<int>(3),
  scroll<bool>(true),
  top<bool>(true),
  bottom<bool>(false),
  danDan<bool>(true),
  bilibili<bool>(true),
  gamer<bool>(true),
  local<bool>(true),
  room<bool>(true),
  color<bool>(true),
  massive<bool>(false),
  deduplication<bool>(false),
  followSpeed<bool>(true),
  bold<bool>(false),
  lineHeight<double>(1.6),
  strokeWidth<double>(1.5),
  avoidBottomFraction<double>(0),
  offsetSec<int>(0),
  maxOnScreen<int>(100),
  maxPerSecond<int>(30),
  chConvert<int>(0),
  pauseOnEdit<bool>(true);

  const AnimeDefault(this.initial);
  final T initial;
}

/// 跟随工作区打开和独立清除。保存成功前保留原值，下载并发调整只作用于后续调度。
abstract interface class AnimeDefaultsPort {
  T currentDefault<T extends Object>(AnimeDefault<T> key);
  Future<void> saveDefault<T extends Object>(AnimeDefault<T> key, T value);
}
