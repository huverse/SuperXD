import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/anime_models.dart';

export 'package:superxd/domain/anime_models.dart' show AnimeDefault;

/// 跟随工作区打开和独立清除。保存成功前保留原值，下载并发调整只作用于后续调度。
abstract interface class AnimeDefaultsPort {
  T currentDefault<T extends Object>(AnimeDefault<T> key);
  Future<void> saveDefault<T extends Object>(AnimeDefault<T> key, T value);
}

/// 追番提醒随设备保存。组合根在保存时处理通知权限并更新统一后台调度。
final class AnimeMaintenancePort {
  const AnimeMaintenancePort({required this.load, required this.save});

  final Future<AnimeMaintenancePreferences> Function() load;
  final Future<void> Function(AnimeMaintenancePreferences) save;
}
