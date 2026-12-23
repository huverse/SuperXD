/// 一路 AVPlayer 与纹理共用同一个句柄，换源期间旧路和候选路各持有一份。
abstract interface class AnimeOhosMediaPort {
  Stream<Map<Object?, Object?>> get events;
  Future<Map<Object?, Object?>> create(String url);
  Future<void> command(
    String method, [
    Map<String, Object> arguments = const {},
  ]);
  Future<void> dispose();
}
