import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/toolbox/cinema/anime/anime_play_launch.dart';

enum AnimeDownloadState { queued, running, paused, failed, completed }

enum AnimeDownloadFailure { restricted, quota, network, timeout, http, invalidMedia, storage }

/// 只交付展示所需的元数据。直链、授权请求头、离线文件路径不随任务列表流转。
final class AnimeDownloadItem {
  const AnimeDownloadItem({
    required this.taskKey,
    required this.subject,
    required this.episodeId,
    required this.episodeTitle,
    required this.sourceId,
    required this.roadKey,
    required this.state,
    this.episode,
    this.sourceName = '',
    this.roadName = '',
    this.failure,
    this.receivedBytes = 0,
    this.totalBytes,
    this.needsSource = false,
  });

  final String taskKey, episodeId, episodeTitle, sourceId, roadKey;
  final String sourceName, roadName;
  final AnimeSubject subject;
  final AnimeEpisode? episode;
  final AnimeDownloadState state;
  final AnimeDownloadFailure? failure;

  // 同一轮下载的实收字节。未知总量时不能用配额或其他分集的大小推算进度。
  final int receivedBytes;
  final int? totalBytes;
  final bool needsSource;
}

/// 元数据按稳定的任务键缓存。先订阅再取快照，变化通知到达后重读内存状态。
abstract interface class AnimeDownloadsPort {
  List<AnimeDownloadItem> get downloadTasks;
  Stream<void> get downloadChanges;
  int get downloadUsedBytes;

  /// 同番、集、来源和线路若已暂停或失败，使用本次授权重新解析的请求恢复下载。
  Future<bool> enqueueEpisode(AnimePlayLaunchRequest request);
  Future<void> pauseDownload(String taskKey);
  Future<void> resumeDownload(String taskKey);
  Future<void> retryDownload(String taskKey);
  Future<void> prioritizeDownload(String taskKey);
  Future<void> deleteDownload(String taskKey);
  Future<void> deleteSubjectDownloads(String subjectId);

  /// 播放前校验文件，仅返回本次可读的本机清单或视频路径。
  Future<String?> offlinePath(String taskKey);
}
