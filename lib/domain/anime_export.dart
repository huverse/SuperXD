/// 只允许导出已完成任务的媒体与附属文件。页面没有传入任意文件路径的入口。
enum AnimeExportKind { mp4, hls, danmakuJson, danmakuXml, subtitle }

final class AnimeProtectedMedia implements Exception {
  const AnimeProtectedMedia();
}

/// 文件已保存，改名失败或结果未知。不得自动再次导出。
final class AnimeExportRenameFailed implements Exception {
  const AnimeExportRenameFailed();
}

abstract interface class AnimeExportPort {
  Future<List<AnimeExportKind>> exportChoices(String taskKey);

  /// 校验成功后、交给系统前再次核对当前页面。撤回或取消时返回 false。
  Future<bool> exportEpisode(String taskKey, AnimeExportKind kind, {required bool Function() current});
}
