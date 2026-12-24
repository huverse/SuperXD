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
    this.sourceDigest,
    required this.state,
    this.episode,
    this.sourceName = '',
    this.roadName = '',
    this.failure,
    this.receivedBytes = 0,
    this.totalBytes,
    this.completedSegments = 0,
    this.totalSegments,
    this.needsSource = false,
    this.sidecarStatus = const {},
  });

  final String taskKey, episodeId, episodeTitle, sourceId, roadKey;
  final String? sourceDigest;
  final String sourceName, roadName;
  final AnimeSubject subject;
  final AnimeEpisode? episode;
  final AnimeDownloadState state;
  final AnimeDownloadFailure? failure;

  // 视频正文含已核验的本机前缀。HLS 按分片数展示，不推算字节总量。
  final int receivedBytes;
  final int? totalBytes;
  final int completedSegments;
  final int? totalSegments;
  final bool needsSource;
  final Map<AnimeSidecarKind, AnimeSidecarStatus> sidecarStatus;
}

/// 对账完成后，先订阅再取快照。变化通知到达后重读内存状态。
abstract interface class AnimeDownloadsPort {
  Future<void> downloadsReady({bool retry = false});
  List<AnimeDownloadItem> get downloadTasks;
  Stream<void> get downloadChanges;
  int get downloadUsedBytes;

  /// 仅相同条目复用。旧版缺摘要时由用户决定认领、另下或取消；省略回调即另下。
  Future<bool> enqueueEpisode(AnimePlayLaunchRequest request, {Future<bool?> Function()? confirmLegacy});
  Future<void> pauseDownload(String taskKey);
  Future<void> pauseAll();
  Future<void> resumeAll({Future<void>? cancel});
  Future<bool> recoverDownload(String taskKey, {required Future<void> cancel, AnimeSidecarKind? sidecar});
  Future<void> clearCompleted();
  Future<void> restoreCompleted();
  Future<void> clearFailed();
  Future<List<AnimeCorruptArtifact>> listCorruptArtifacts();
  Future<int> cleanCorruptArtifacts({Set<String>? taskKeys});
  Future<void> resumeDownload(String taskKey);
  Future<void> retryDownload(String taskKey);
  Future<void> retrySidecars(String taskKey, {AnimeSidecarKind? kind});
  Future<void> prioritizeDownload(String taskKey);
  Future<void> deleteDownload(String taskKey);
  Future<void> deleteSubjectDownloads(String subjectId);

  /// 播放前校验文件，仅返回本次可读的本机清单或视频路径。
  Future<String?> offlinePath(String taskKey);
}
