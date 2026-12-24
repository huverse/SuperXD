/// 一路 AVPlayer 与纹理共用同一个句柄，换源期间旧路和候选路各持有一份。
abstract interface class AnimeOhosMediaPort {
  Stream<Map<Object?, Object?>> get events;
  Future<Map<Object?, Object?>> create(String url);

  /// 返回 AVPlayer 使用的倍速，旧系统可能映射到邻近档位。
  Future<double> setRate(double rate);
  Future<void> command(
    String method, [
    Map<String, Object> arguments = const {},
  ]);
  Future<void> dispose();
}
