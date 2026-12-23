import 'package:superxd/domain/anime_models.dart';

export 'package:superxd/domain/anime_models.dart' show AnimeDefault;

/// 跟随工作区打开和独立清除。保存成功前保留原值，下载并发调整只作用于后续调度。
abstract interface class AnimeDefaultsPort {
  T currentDefault<T extends Object>(AnimeDefault<T> key);
  Future<void> saveDefault<T extends Object>(AnimeDefault<T> key, T value);
}
