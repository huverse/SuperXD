import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';

export 'package:superxd/domain/anime_sync_models.dart' show AnimeCollectionLayer;

enum AnimeTrackingStrategy { newestFirst, localFirst, remoteFirst }

enum AnimeTrackingDirection { push, pull, unchanged }

/// 页面只收到可展示的授权摘要。待办操作与授权、原写入意向绑定。
typedef AnimeTrackingAccount = ({
  String nickname,
  String username,
  bool pkce,
  bool linkedFromShared,
  bool needsReauth,
  AnimeTrackingPending? pending,
});

typedef AnimeTrackingPending = ({
  int subjectId,
  AnimeSyncCollection? collection,
  bool overwritesReview,
  List<int> episodeIds,
  Future<void> Function({bool confirmReviewOverwrite}) retry,
  Future<void> Function() discard,
});

typedef AnimeTrackingChange = ({
  String title,
  AnimeSyncCollection? local,
  AnimeSyncCollection? remote,
  AnimeSyncCollection merged,
  AnimeTrackingDirection direction,
});

/// 分集有独立的已看标记。只传递经过 Bangumi 核对的 episode.id。
typedef AnimeTrackingEpisodes = ({
  List<int> push,
  List<int> pull,
  Future<void> Function() apply,
});

/// 回写仅接收用户勾选的条目号。网关持有预览凭据，提交前重新核对。
typedef AnimeTrackingPreview = ({
  List<AnimeTrackingChange> changes,
  Set<int> reviewOverwrites,
  Future<void> Function(
    Set<int> selected,
    void Function(int done) progress,
    bool Function() stopped, {
    Set<int> confirmedReviewOverwrites,
  }) apply,
  Future<AnimeTrackingEpisodes> Function(int subjectId) episodes,
});

typedef AnimeBangumiPort = AnimeTrackingPort;

abstract interface class AnimeTrackingPort {
  Future<AnimeTrackingAccount?> trackingAccount();
  Future<void> connectPat(String token, {bool linkedFromShared = false, String? expectedUsername});
  Future<Uri> beginOAuth(String clientId);
  Future<void> completeOAuth(Uri callback);
  /// 系统可能交付上一轮授权的回调。未匹配时静默忽略，保留当前事务。
  Future<bool> completeSystemOAuth(Uri callback, AnimeOAuthAttempt attempt);
  Future<void> disconnectTracker();
  Future<AnimeTrackingPreview> previewTracking(
    AnimeTrackingStrategy strategy, {
    AnimeCollectionLayer layer = AnimeCollectionLayer.status,
  });
}

/// 只操作最近一次读取的授权。重新绑定后不沿用前一账号的完播同步选择。
abstract interface class AnimeAutoTrackingPort implements AnimeTrackingPort {
  bool get autoPushEnabled;
  Future<void> autoPush(AnimeWatchProgress progress);
  Future<void> setAutoPush(bool enabled, {required String username});
}
