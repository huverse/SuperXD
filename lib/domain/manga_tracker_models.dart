// 依 Mihon e4329370 (Apache-2.0) 的追踪标识与各服务状态码独立实现。
import 'package:superxd/domain/manga_ports.dart';

const _reading = {1: '在读', 2: '已完成', 3: '搁置', 4: '抛弃', 5: '计划'};
const _rereading = {..._reading, 6: '重读'};
const _bookshelf = {1: '未读', 2: '在读', 3: '已完成'};

/// 标识按 .tachibk 的 syncId 解释，不能按枚举下标存储。
enum MangaTrackerProvider {
  myAnimeList(1, 'MyAnimeList', {1: '在读', 2: '已完成', 3: '搁置', 4: '抛弃', 6: '计划', 7: '重读'}),
  aniList(2, 'AniList', _rereading, maxScore: 100),
  kitsu(3, 'Kitsu', _reading, scoreStep: 0.5),
  shikimori(4, 'Shikimori', _rereading),
  bangumi(5, 'Bangumi', {1: '想读', 2: '读过', 3: '在读', 4: '搁置', 5: '抛弃'}),
  komga(6, 'Komga', _bookshelf, maxScore: 0),
  mangaUpdates(7, 'MangaUpdates', {0: '在读', 1: '想读', 2: '已完成', 3: '未完成', 4: '搁置'}),
  kavita(8, 'Kavita', _bookshelf, maxScore: 0),
  suwayomi(9, 'Suwayomi', _bookshelf, maxScore: 0),
  hikka(10, 'Hikka', {0: '在读', 1: '已完成', 2: '搁置', 3: '抛弃', 4: '计划', 5: '重读'}),
  mangaBaka(11, 'MangaBaka', {1: '在读', 2: '已完成', 3: '暂停', 4: '抛弃', 5: '计划', 6: '重读', 7: '考虑中'}, maxScore: 100),
  comick(12, 'Comick', _reading);

  const MangaTrackerProvider(this.syncId, this.displayName, this.statuses, {this.maxScore = 10, this.scoreStep = 1});

  final int syncId;
  final String displayName;
  final Map<int, String> statuses;
  final int maxScore;
  final double scoreStep;

  static MangaTrackerProvider? fromSyncId(int id) {
    for (final provider in values) {
      if (provider.syncId == id) return provider;
    }
    return null;
  }

  String statusLabel(int status) => statuses[status] ?? '未知状态（$status）';
  int? statusCode(String label) => statuses.entries.where((e) => e.value == label).firstOrNull?.key;

  // 能力描述本机实现。迁移记录中的私密、日期等原字段仍照常保留。
  bool get supportsOAuthPkce => switch (this) {
    bangumi || mangaBaka || aniList || myAnimeList || shikimori => true,
    _ => false,
  };
  bool get supportsPersonalToken => supportsOAuthPkce || this == mangaUpdates;
  Uri get oauthRedirect => Uri.parse('superxd-manga://oauth/${name.toLowerCase()}');

  static MangaTrackerProvider? callbackProvider(Uri uri) {
    if (uri.scheme != 'superxd-manga' || uri.authority != 'oauth' || uri.toString().length > 8192) return null;
    for (final provider in values) {
      if (provider.supportsOAuthPkce && uri.path == '/${provider.name.toLowerCase()}') return provider;
    }
    return null;
  }

  bool get supportsAuth => supportsPersonalToken;
  bool get supportsSearch => supportsAuth;
  bool get supportsEnhancedRemoteSync => this == komga || this == kavita || this == suwayomi;
  bool get supportsSync => supportsAuth || supportsEnhancedRemoteSync;
  bool get preservedOnly => !supportsSync;
  String get authorizationLimit => switch (this) {
    kitsu => '需要密码授权，不收集第三方密码。',
    hikka => '暂无免密钥的公开 OAuth 授权。',
    comick => '上游授权尚不稳定。',
    _ => '',
  };
  String get unavailableReason => preservedOnly ? '$authorizationLimit完整保留备份追踪记录。' : '';
  bool get supportsPrivate => this == bangumi || this == mangaBaka || this == aniList || this == mangaUpdates;
  bool get supportsDates => this == mangaBaka || this == aniList || this == myAnimeList;
  bool get supportsDecimalChapter => this == mangaBaka || this == aniList || this == mangaUpdates;
  bool get supportsDeleteRemote => false;
}

const mangaBakaHost = 'mangabaka.org';
const mangaBakaApiHost = 'api.$mangaBakaHost';
String mangaBakaTrackingUrl(int id) => 'https://$mangaBakaHost/$id';

/// 旧备份可能只留作品链接。只读作品编号，域名、标题、查询参数均不转发。
int? mangaBakaMediaId(String trackingUrl) {
  if (trackingUrl.length > 2048) return null;
  final uri = Uri.tryParse(trackingUrl);
  if (uri == null || uri.scheme != 'https' || !{mangaBakaHost, 'mangabaka.dev'}.contains(uri.authority)) return null;
  final match = RegExp(r'^/(?:(?:series|manga|manhwa|manhua|novel|light-novel|other)/)?([0-9]+)(?:/[^/]*)?/?$').firstMatch(uri.path);
  final id = int.tryParse(match?.group(1) ?? '');
  return id != null && id > 0 ? id : null;
}

enum MangaTrackerAuthMode { oauth2, personalToken }

enum MangaTrackerSyncState {
  synced('已同步'),
  pending('待同步'),
  unknown('待核对'),
  failed('失败');

  const MangaTrackerSyncState(this.label);
  final String label;
}

final class MangaTrackerAccountSummary {
  const MangaTrackerAccountSummary({
    required this.provider,
    required this.accountId,
    required this.displayName,
    required this.authMode,
    required this.connectedAt,
    this.expiresAt,
    this.needsReauth = false,
  });

  final MangaTrackerProvider provider;
  final String accountId;
  final String displayName;
  final MangaTrackerAuthMode authMode;
  final DateTime connectedAt;
  final DateTime? expiresAt;
  final bool needsReauth;
}

/// 仅在授权页短暂持有。PKCE 校验串留在网关。
final class MangaTrackerOAuthChallenge {
  const MangaTrackerOAuthChallenge({
    required this.provider,
    required this.authorizationUrl,
    required this.redirectUri,
    required this.state,
    required this.expiresAt,
  });

  final MangaTrackerProvider provider;
  final Uri authorizationUrl;
  final Uri redirectUri;
  final String state;
  final DateTime expiresAt;
}

final class MangaTrackerSearchItem {
  const MangaTrackerSearchItem({
    required this.provider,
    required this.mediaId,
    required this.title,
    this.altTitle = '',
    this.totalChapters = 0,
    this.trackingUrl = '',
    this.statusText = '',
    this.scoreText = '',
  });

  final MangaTrackerProvider provider;
  final int mediaId;
  final String title;
  final String altTitle;
  final int totalChapters;
  final String trackingUrl;
  final String statusText;
  final String scoreText;
}

final class MangaTrackerEntryView {
  const MangaTrackerEntryView({
    required this.mangaId,
    required this.provider,
    required this.mediaId,
    this.libraryId = 0,
    required this.title,
    this.trackingUrl = '',
    this.lastChapterRead = 0,
    this.totalChapters = 0,
    this.score = 0,
    this.status = 0,
    this.startedAt,
    this.finishedAt,
    this.private = false,
    this.syncState = MangaTrackerSyncState.synced,
    this.legacyManualVerify = false,
  });

  final int mangaId;
  final MangaTrackerProvider provider;
  final int mediaId;
  final int libraryId;
  final String title;
  final String trackingUrl;
  final double lastChapterRead;
  final int totalChapters;
  final double score;
  final int status;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final bool private;
  final MangaTrackerSyncState syncState;
  final bool legacyManualVerify;
  bool get preservedOnly => !provider.supportsSync;

  MangaTrackerEntryView copyWith({
    int? libraryId,
    String? title,
    String? trackingUrl,
    double? lastChapterRead,
    int? totalChapters,
    double? score,
    int? status,
    DateTime? startedAt,
    DateTime? finishedAt,
    bool replaceDates = false,
    bool? private,
    MangaTrackerSyncState? syncState,
  }) => MangaTrackerEntryView(
    mangaId: mangaId,
    provider: provider,
    mediaId: mediaId,
    libraryId: libraryId ?? this.libraryId,
    title: title ?? this.title,
    trackingUrl: trackingUrl ?? this.trackingUrl,
    lastChapterRead: lastChapterRead ?? this.lastChapterRead,
    totalChapters: totalChapters ?? this.totalChapters,
    score: score ?? this.score,
    status: status ?? this.status,
    startedAt: replaceDates ? startedAt : startedAt ?? this.startedAt,
    finishedAt: replaceDates ? finishedAt : finishedAt ?? this.finishedAt,
    private: private ?? this.private,
    syncState: syncState ?? this.syncState,
    legacyManualVerify: legacyManualVerify,
  );
}

/// 日期未填写时沿用最新远端值，明确清空须单独标记。自动同步仅提交进度。
final class MangaTrackerUpdateDraft {
  const MangaTrackerUpdateDraft({
    this.status,
    this.lastChapterRead,
    this.score,
    this.startedAt,
    this.finishedAt,
    this.clearStartedAt = false,
    this.clearFinishedAt = false,
    this.private,
    this.confirmedLegacyMediaId,
  }) : assert(!clearStartedAt || startedAt == null),
       assert(!clearFinishedAt || finishedAt == null);

  final int? status;
  final double? lastChapterRead;
  final double? score;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final bool clearStartedAt;
  final bool clearFinishedAt;
  final bool? private;

  /// 用户已在追踪服务核对旧版推送，仅允许拉取对应作品的记录。
  final int? confirmedLegacyMediaId;

  bool get editsStart => clearStartedAt || startedAt != null;
  bool get editsFinish => clearFinishedAt || finishedAt != null;
}

final class MangaTrackerSyncOutcome {
  const MangaTrackerSyncOutcome({required this.outcome, this.entry, this.message = ''});

  final MangaWriteOutcome outcome;
  final MangaTrackerEntryView? entry;
  final String message;
}
