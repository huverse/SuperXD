import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:superxd/domain/anime_catalog.dart' show AnimeBangumiHostMode, BangumiCandidate;
import 'package:superxd/domain/anime_media_resolve.dart' show campusPublicUrl;

export 'package:superxd/domain/anime_catalog.dart' show AnimeBangumiHostMode, BangumiCandidate;

enum CinemaMode { normal, anime }
enum CinemaStartupMode { normal, anime, rememberLast }

enum AnimeEpisodeKind {
  main, sp, ova, op, ed, pv, mad, movie, recap, other;

  // 预告的历史、下载、房间与同步键沿用旧版 preview，不能随展示类型改名。
  String get storageName => this == pv ? 'preview' : name;

  static AnimeEpisodeKind fromName(String name) => name == 'preview' ? pv : values.byName(name);
}
enum AnimeFollowSort { recent, title, rating, airDate }
enum AnimeFollowLayout { grid, list, cover }
enum AnimeSkipMode { off, ask, automatic }

/// 不存在于状态表的附属资源未请求。已完成的主视频不受附属资源状态影响。
enum AnimeSidecarKind { danmaku, subtitle }
enum AnimeSidecarStatus { pending, completed, failed }

/// 损坏成品可能已无法读取身份，仅返回目录摘要和实际占用的配额。
typedef AnimeCorruptArtifact = ({String taskKey, int bytes});

/// 0 是本机「未追番」，不作为收藏类型发给 Bangumi。
enum AnimeFollowStatus {
  none(0, '未追番'),
  watching(3, '在看'),
  wish(1, '想看'),
  watched(2, '看过'),
  onHold(4, '搁置'),
  dropped(5, '抛弃');

  const AnimeFollowStatus(this.bangumiId, this.label);
  final int bangumiId;
  final String label;

  // 未知编号不能按 none 处理，避免同步时错误地移除追番。
  static AnimeFollowStatus fromBangumiId(int id) => values.firstWhere(
    (status) => status.bangumiId == id,
    orElse: () => throw const FormatException('未知的追番状态'),
  );
}

/// 内部标识不依赖追踪服务，离线番剧可以没有 Bangumi 编号。
final class AnimeSubject {
  const AnimeSubject({
    required this.subjectId,
    required this.title,
    required this.updatedAt,
    this.bangumiId,
    this.titleCn = '',
    this.coverUrl = '',
    this.coverMediumUrl = '',
    this.coverLargeUrl = '',
    this.summary = '',
    this.airDate,
    this.airTime,
    this.airWeekday = 0,
    this.rank = 0,
    this.ratingScore = 0,
    this.votes = 0,
    this.votesCount = const {},
    this.tags = const [],
    this.tagCounts = const {},
    this.metaTags = const [],
    this.aliases = const [],
    this.totalEpisodes = 0,
  });

  final String subjectId;
  final int? bangumiId;
  final String title;
  final String titleCn;
  final String coverUrl;
  final String coverMediumUrl;
  final String coverLargeUrl;
  final String summary;
  final DateTime? airDate;
  final String? airTime;

  /// 周一至周日为 1 至 7，0 代表未知。
  final int airWeekday;
  final int rank;
  final double ratingScore;
  final int votes;

  /// 评分档位（1 至 10）对应的票数。
  final Map<String, int> votesCount;
  final List<String> tags;
  final Map<String, int> tagCounts;
  final List<String> metaTags;
  final List<String> aliases;
  final int totalEpisodes;
  final DateTime updatedAt;

  String get displayTitle => titleCn.trim().isEmpty ? title : titleCn;

  Map<String, Object?> toJson() => {
    'subjectId': subjectId,
    'bangumiId': ?bangumiId,
    'title': title,
    'titleCn': titleCn,
    'coverUrl': coverUrl,
    'coverMediumUrl': coverMediumUrl,
    'coverLargeUrl': coverLargeUrl,
    'summary': summary,
    'airDate': ?airDate?.toUtc().toIso8601String(),
    'airTime': ?airTime,
    'airWeekday': airWeekday,
    'rank': rank,
    'ratingScore': ratingScore,
    'votes': votes,
    'votesCount': votesCount,
    'tags': tags,
    'tagCounts': tagCounts,
    'metaTags': metaTags,
    'aliases': aliases,
    'totalEpisodes': totalEpisodes,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  factory AnimeSubject.fromJson(Map<String, Object?> json) => AnimeSubject(
    subjectId: json.key('subjectId'),
    bangumiId: json['bangumiId'] as int?,
    title: json['title'] as String,
    titleCn: json['titleCn'] as String,
    coverUrl: json['coverUrl'] as String,
    coverMediumUrl: json['coverMediumUrl'] as String? ?? '',
    coverLargeUrl: json['coverLargeUrl'] as String? ?? '',
    summary: json['summary'] as String,
    airDate: json['airDate'] == null ? null : json.instant('airDate'),
    airTime: json['airTime'] as String?,
    airWeekday: json['airWeekday'] as int,
    rank: json['rank'] as int,
    ratingScore: (json['ratingScore'] as num).toDouble(),
    votes: json['votes'] as int,
    votesCount: Map<String, int>.unmodifiable(json['votesCount'] as Map<String, Object?>),
    tags: json.strings('tags'),
    tagCounts: Map<String, int>.unmodifiable(json['tagCounts'] as Map<String, Object?>? ?? const {}),
    metaTags: json['metaTags'] == null ? const [] : json.strings('metaTags'),
    aliases: json.strings('aliases'),
    totalEpisodes: json['totalEpisodes'] as int,
    updatedAt: json.instant('updatedAt'),
  );
}

final class AnimeSeason {
  // 未标季的旧目录与剪辑校准使用此键。不能从标题或放送季度推断作品季号。
  static const legacyId = 's1';

  const AnimeSeason({
    required this.seasonId,
    required this.subjectId,
    this.seasonNumber = 1,
    this.title = '',
    this.airDate,
    this.episodeCount = 0,
  });

  final String seasonId;
  final String subjectId;
  final int seasonNumber;
  final String title;
  final DateTime? airDate;
  final int episodeCount;

  Map<String, Object?> toJson() => {
    'seasonId': seasonId,
    'subjectId': subjectId,
    'seasonNumber': seasonNumber,
    'title': title,
    'airDate': ?airDate?.toUtc().toIso8601String(),
    'episodeCount': episodeCount,
  };

  factory AnimeSeason.fromJson(Map<String, Object?> json) => AnimeSeason(
    seasonId: json.key('seasonId'),
    subjectId: json.key('subjectId'),
    seasonNumber: json['seasonNumber'] as int,
    title: json['title'] as String,
    airDate: json['airDate'] == null ? null : json.instant('airDate'),
    episodeCount: json['episodeCount'] as int,
  );
}

final class AnimeEpisode {
  const AnimeEpisode({
    required this.episodeId,
    required this.subjectId,
    required this.seasonId,
    this.kind = AnimeEpisodeKind.main,
    this.episodeNumber = 0,
    this.sortOrder = 0,
    this.title = '',
    this.titleCn = '',
    this.bangumiEpisodeId,
    this.durationMs = 0,
    this.airDate,
    this.duration = '',
    this.summary = '',
    this.commentCount = 0,
  });

  final String episodeId;
  final String subjectId;
  final String seasonId;
  final AnimeEpisodeKind kind;
  final double episodeNumber;
  final int sortOrder;
  final String title;
  final String titleCn;
  final int? bangumiEpisodeId;
  final int durationMs;
  final DateTime? airDate;
  // 目录时长可能是文字或未定，原样保留，不替代播放器测得的 durationMs。
  final String duration;
  final String summary;
  final int commentCount;

  Map<String, Object?> toJson() => {
    'episodeId': episodeId,
    'subjectId': subjectId,
    'seasonId': seasonId,
    'kind': kind.storageName,
    'episodeNumber': episodeNumber,
    'sortOrder': sortOrder,
    'title': title,
    'titleCn': titleCn,
    'bangumiEpisodeId': ?bangumiEpisodeId,
    'durationMs': durationMs,
    'airDate': ?airDate?.toUtc().toIso8601String(),
    'duration': duration,
    'summary': summary,
    'commentCount': commentCount,
  };

  factory AnimeEpisode.fromJson(Map<String, Object?> json) => AnimeEpisode(
    episodeId: json.key('episodeId'),
    subjectId: json.key('subjectId'),
    seasonId: json.key('seasonId'),
    kind: AnimeEpisodeKind.fromName(json['kind'] as String),
    episodeNumber: (json['episodeNumber'] as num).toDouble(),
    sortOrder: json['sortOrder'] as int,
    title: json['title'] as String,
    titleCn: json['titleCn'] as String,
    bangumiEpisodeId: json['bangumiEpisodeId'] as int?,
    durationMs: json['durationMs'] as int,
    airDate: json['airDate'] == null ? null : json.instant('airDate'),
    duration: json['duration'] as String? ?? '',
    summary: json['summary'] as String? ?? '',
    commentCount: json['commentCount'] as int? ?? 0,
  );
}

final class AnimeFollowQuery {
  const AnimeFollowQuery({
    this.status,
    this.customGroup,
    this.keyword = '',
    this.sort = AnimeFollowSort.recent,
    this.offset = 0,
    this.limit = 50,
  });

  /// null 查询全部已追番剧。
  final AnimeFollowStatus? status;
  /// null 不按自定义分组筛选，空串仅查未分组。
  final String? customGroup;
  final String keyword;
  final AnimeFollowSort sort;
  final int offset;
  final int limit;
}

final class AnimeFollowRecord {
  const AnimeFollowRecord({
    required this.subjectId,
    required this.status,
    required this.updatedAt,
    this.score = 0,
    this.comment = '',
    this.tags = const [],
    this.customGroup = '',
    this.subject,
  });

  final String subjectId;
  final AnimeFollowStatus status;
  final int score;
  final String comment;
  final List<String> tags;
  final String customGroup;
  final DateTime updatedAt;

  /// 列表联查的元数据，不在每条追番记录内重复存储。
  final AnimeSubject? subject;

  /// 分层同步可能保留未选字段的更新时间，提交前还要核对本次预览的业务值。
  bool sameRevision(AnimeFollowRecord? other) =>
      other != null &&
      subjectId == other.subjectId &&
      subject?.bangumiId == other.subject?.bangumiId &&
      updatedAt == other.updatedAt &&
      status == other.status &&
      score == other.score &&
      comment == other.comment &&
      customGroup == other.customGroup &&
      tags.length == other.tags.length &&
      tags.indexed.every((pair) => other.tags[pair.$1] == pair.$2);

  AnimeFollowRecord copyWith({
    AnimeFollowStatus? status,
    int? score,
    String? comment,
    List<String>? tags,
    String? customGroup,
    DateTime? updatedAt,
    AnimeSubject? subject,
  }) => AnimeFollowRecord(
    subjectId: subjectId,
    status: status ?? this.status,
    score: score ?? this.score,
    comment: comment ?? this.comment,
    tags: tags ?? this.tags,
    customGroup: customGroup ?? this.customGroup,
    updatedAt: updatedAt ?? this.updatedAt,
    subject: subject ?? this.subject,
  );

  Map<String, Object?> toJson() => {
    'subjectId': subjectId,
    'status': status.name,
    'score': score,
    'comment': comment,
    'tags': tags,
    'customGroup': customGroup,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  factory AnimeFollowRecord.fromJson(Map<String, Object?> json, {AnimeSubject? subject}) => AnimeFollowRecord(
    subjectId: json.key('subjectId'),
    status: AnimeFollowStatus.values.byName(json['status'] as String),
    score: json['score'] as int,
    comment: json['comment'] as String,
    tags: json.strings('tags'),
    customGroup: json['customGroup'] as String,
    updatedAt: json.instant('updatedAt'),
    subject: subject,
  );
}

final _animeSourceDigest = RegExp(r'^sha256:[0-9a-f]{64}$');

/// 进度与离线任务键只接受不可逆摘要，避免把临时参数当作可移植身份。
String? animeSourceDigest(Object? value) => switch (value) {
  null => null,
  String text when _animeSourceDigest.hasMatch(text) => text,
  _ => throw const FormatException('动漫条目摘要无效'),
};

final class AnimeWatchProgress {
  const AnimeWatchProgress({
    required this.subjectId,
    required this.episodeId,
    this.seasonId,
    required this.updatedAt,
    DateTime? lastPlayedAt,
    this.syncedAt,
    this.nextEpisode,
    this.sourceId = '',
    this.roadKey = '',
    this.sourceDigest,
    this._sourceRef,
    this.episodeNumber = 0,
    this.episodeTitle = '',
    this.positionMs = 0,
    this.durationMs = 0,
    this.completed = false,
    bool? playbackCompleted,
    this.cutDurationMs = 0,
    this.subject,
  }) : lastPlayedAt = lastPlayedAt ?? (syncedAt == null ? updatedAt : null),
       playbackCompleted = playbackCompleted ?? completed;

  final String subjectId;
  final String episodeId;
  final String? seasonId;
  final String sourceId;
  final String roadKey;
  final String? sourceDigest;
  // 每集绑定自己的公开条目，换到同源另一个版本不会影响旧集续看。仅存于本机。
  final String? _sourceRef;
  String? get sourceRef => animeResumableSourceRef(_sourceRef, sourceDigest);
  final double episodeNumber;
  final String episodeTitle;
  final int positionMs;
  final int durationMs;
  /// 收藏服务的已看状态也计入统计，但不能把本机尚未看完的播放轴清零。
  final bool completed;
  final bool playbackCompleted;
  final int cutDurationMs;
  /// 本行最后变更时间，供同步冲突仲裁。仅拉取已看状态时不推进播放时间。
  final DateTime updatedAt;
  final DateTime? lastPlayedAt;
  final DateTime? syncedAt;

  /// 在这条线路确认过的下一集，仅用于本机续播，不进入跨设备快照。
  final AnimeEpisode? nextEpisode;
  final AnimeSubject? subject;

  /// 与普通影院一致，剩余时长同时不超过片长 5% 和三分钟才算看完。
  static bool isCompleted({required int positionMs, required int durationMs}) {
    final remaining = durationMs - positionMs;
    return durationMs > 0 && remaining <= durationMs ~/ 20 && remaining <= 3 * Duration.millisecondsPerMinute;
  }

  Map<String, Object?> toJson() => {
    'subjectId': subjectId,
    'episodeId': episodeId,
    'seasonId': ?seasonId,
    'sourceId': sourceId,
    'roadKey': roadKey,
    'sourceDigest': ?animeSourceDigest(sourceDigest),
    'sourceRef': ?sourceRef,
    'episodeNumber': episodeNumber,
    'episodeTitle': episodeTitle,
    'positionMs': positionMs,
    'durationMs': durationMs,
    'completed': completed,
    if (playbackCompleted != completed) 'playbackCompleted': playbackCompleted,
    'cutDurationMs': cutDurationMs,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'lastPlayedAt': lastPlayedAt?.toUtc().toIso8601String(),
    'syncedAt': ?syncedAt?.toUtc().toIso8601String(),
    'nextEpisode': ?nextEpisode?.toJson(),
  };

  factory AnimeWatchProgress.fromJson(Map<String, Object?> json, {AnimeSubject? subject}) => AnimeWatchProgress(
    subjectId: json.key('subjectId'),
    episodeId: json.key('episodeId'),
    seasonId: json['seasonId'] == null ? null : json.key('seasonId'),
    sourceId: json['sourceId'] as String,
    roadKey: json['roadKey'] as String,
    sourceDigest: animeSourceDigest(json['sourceDigest']),
    sourceRef: json['sourceRef'] as String?,
    episodeNumber: (json['episodeNumber'] as num).toDouble(),
    episodeTitle: json['episodeTitle'] as String,
    positionMs: json['positionMs'] as int,
    durationMs: json['durationMs'] as int,
    completed: json['completed'] as bool,
    playbackCompleted: json['playbackCompleted'] as bool?,
    cutDurationMs: json['cutDurationMs'] as int,
    updatedAt: json.instant('updatedAt'),
    lastPlayedAt: json['lastPlayedAt'] == null ? null : json.instant('lastPlayedAt'),
    syncedAt: json['syncedAt'] != null
        ? json.instant('syncedAt')
        // 旧库没有独立时间。首次从 Bangumi 拉回的已看记录无来源且从未推进播放轴。
        : !json.containsKey('lastPlayedAt') && json['completed'] == true &&
              json['sourceId'] == '' && json['positionMs'] == 0
        ? json.instant('updatedAt')
        : null,
    nextEpisode: json['nextEpisode'] == null
        ? null
        : AnimeEpisode.fromJson(json['nextEpisode'] as Map<String, Object?>),
    subject: subject,
  );
}

/// 同一季的不同剪辑单独校准。null 表示尚未标记，片头从零开始有效。
final class AnimeOpEdSegment {
  const AnimeOpEdSegment({
    required this.subjectId,
    required this.seasonId,
    required this.cutKey,
    required this.updatedAt,
    this.opStartMs,
    this.opEndMs,
    this.edStartMs,
    this.edEndMs,
    this.userCalibrated = false,
  });

  final String subjectId;
  final String seasonId;
  final String cutKey;
  final int? opStartMs;
  final int? opEndMs;
  final int? edStartMs;
  final int? edEndMs;
  final bool userCalibrated;
  final DateTime updatedAt;

  Map<String, Object?> toJson() => {
    'subjectId': subjectId,
    'seasonId': seasonId,
    'cutKey': cutKey,
    'opStartMs': ?opStartMs,
    'opEndMs': ?opEndMs,
    'edStartMs': ?edStartMs,
    'edEndMs': ?edEndMs,
    'userCalibrated': userCalibrated,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  factory AnimeOpEdSegment.fromJson(Map<String, Object?> json) => AnimeOpEdSegment(
    subjectId: json.key('subjectId'),
    seasonId: json.key('seasonId'),
    cutKey: json.key('cutKey'),
    opStartMs: json['opStartMs'] as int?,
    opEndMs: json['opEndMs'] as int?,
    edStartMs: json['edStartMs'] as int?,
    edEndMs: json['edEndMs'] as int?,
    userCalibrated: json['userCalibrated'] as bool,
    updatedAt: json.instant('updatedAt'),
  );
}

String animeSourceRefDigest(String ref) => 'sha256:${sha256.convert(utf8.encode(ref))}';

final _sourceRefId = RegExp(r'^[\w-][\w.-]{0,63}$');
final _sourceRefQuery = RegExp(r'^(?:id|vod_id|vodid|subject|show|series)=\d{1,18}$', caseSensitive: false);
final _privateRef = RegExp(
  r'(?:token|password|passwd|secret|credential|cookie|session|authorization|api[_-]?key|signature|bearer)|'
  r'\.(?:m3u8|mp4|mkv|webm|avi|flv|mov)(?:\b|$)|[\w-]{48,}|\beyJ[\w-]+\.[\w-]+\.[\w-]+',
  caseSensitive: false,
);

/// [人工决策-2026-12-24 17:20:00] 本机续播和下载保留公开条目页或站内编号。
/// 按原摘要核对，带临时凭据、非编号查询或媒体直链的条目仍走原搜源路径。
String? animeResumableSourceRef(String? raw, String? digest) {
  if (raw == null || digest == null || raw.length > 2048 || raw.isEmpty ||
      animeSourceRefDigest(raw) != digest || _privateRef.hasMatch(raw)) {
    return null;
  }
  if (_sourceRefId.hasMatch(raw)) return raw;
  final uri = campusPublicUrl(raw);
  if (uri == null || uri.hasFragment || uri.path.isEmpty || raw.contains('%') ||
      uri.path.contains('=') || uri.hasQuery && !_sourceRefQuery.hasMatch(uri.query)) {
    return null;
  }
  return raw;
}

final class AnimeSourceBinding {
  const AnimeSourceBinding({
    required this.subjectId,
    required this.sourceId,
    required this.sourceSubjectId,
    required this.updatedAt,
    this._sourceRef,
    this.searchAlias = '',
    this.roadKey = '',
  });

  final String subjectId;
  final String sourceId;
  final String sourceSubjectId;
  final String? _sourceRef;
  String? get sourceRef => animeResumableSourceRef(_sourceRef, sourceSubjectId);
  // 仅保存该番在这个来源上确认过的检索词，不随追番备份同步。
  final String searchAlias;
  final String roadKey;
  final DateTime updatedAt;

  Map<String, Object?> toJson() => {
    'subjectId': subjectId,
    'sourceId': sourceId,
    'sourceSubjectId': sourceSubjectId,
    'sourceRef': ?sourceRef,
    if (searchAlias.isNotEmpty) 'searchAlias': searchAlias,
    'roadKey': roadKey,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  factory AnimeSourceBinding.fromJson(Map<String, Object?> json) => AnimeSourceBinding(
    subjectId: json.key('subjectId'),
    sourceId: json.key('sourceId'),
    sourceSubjectId: json.key('sourceSubjectId'),
    sourceRef: json['sourceRef'] as String?,
    searchAlias: json['searchAlias'] as String? ?? '',
    roadKey: json['roadKey'] as String,
    updatedAt: json.instant('updatedAt'),
  );
}

final class AnimeRouteStat {
  const AnimeRouteStat({
    required this.sourceId,
    required this.roadKey,
    required this.updatedAt,
    this.successes = 0,
    this.failures = 0,
    this.firstFrameMs = 0,
  });

  final String sourceId;
  final String roadKey;
  final int successes;
  final int failures;
  final int firstFrameMs;
  final DateTime updatedAt;

  Map<String, Object?> toJson() => {
    'sourceId': sourceId,
    'roadKey': roadKey,
    'successes': successes,
    'failures': failures,
    'firstFrameMs': firstFrameMs,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  factory AnimeRouteStat.fromJson(Map<String, Object?> json) => AnimeRouteStat(
    sourceId: json.key('sourceId'),
    roadKey: json.key('roadKey'),
    successes: json['successes'] as int,
    failures: json['failures'] as int,
    firstFrameMs: json['firstFrameMs'] as int,
    updatedAt: json.instant('updatedAt'),
  );
}

final class AnimeDanmakuMap {
  const AnimeDanmakuMap({
    required this.subjectId,
    required this.episodeId,
    required this.danmakuId,
    required this.updatedAt,
    this.provider = '',
    this.offsetMs = 0,
  });

  final String subjectId;
  final String episodeId;
  final String danmakuId;
  final String provider;
  final int offsetMs;
  final DateTime updatedAt;

  int? get danDanEpisodeId {
    if (!const {'', 'dandan', 'dandanplay'}.contains(provider.toLowerCase())) return null;
    final id = int.tryParse(danmakuId.replaceFirst(RegExp('^dd:'), ''), radix: 10);
    return id != null && id > 0 ? id : null;
  }

  Map<String, Object?> toJson() => {
    'subjectId': subjectId,
    'episodeId': episodeId,
    'danmakuId': danmakuId,
    'provider': provider,
    'offsetMs': offsetMs,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  factory AnimeDanmakuMap.fromJson(Map<String, Object?> json) => AnimeDanmakuMap(
    subjectId: json.key('subjectId'),
    episodeId: json.key('episodeId'),
    danmakuId: json.key('danmakuId'),
    provider: json['provider'] as String,
    offsetMs: json['offsetMs'] as int,
    updatedAt: json.instant('updatedAt'),
  );
}

final class AnimeShieldRule {
  const AnimeShieldRule({
    required this.ruleId,
    required this.pattern,
    required this.updatedAt,
    this.regex = false,
    this.enabled = true,
  });

  final String ruleId;
  final String pattern;
  final bool regex;
  final bool enabled;
  final DateTime updatedAt;

  Map<String, Object?> toJson() => {
    'ruleId': ruleId,
    'pattern': pattern,
    'regex': regex,
    'enabled': enabled,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  factory AnimeShieldRule.fromJson(Map<String, Object?> json) => AnimeShieldRule(
    ruleId: json.key('ruleId'),
    pattern: json.key('pattern'),
    regex: json['regex'] as bool,
    enabled: json['enabled'] as bool,
    updatedAt: json.instant('updatedAt'),
  );
}

final class AnimeSearchHistoryItem {
  const AnimeSearchHistoryItem({required this.keyword, required this.updatedAt});

  final String keyword;
  final DateTime updatedAt;

  Map<String, Object?> toJson() => {'keyword': keyword, 'updatedAt': updatedAt.toUtc().toIso8601String()};

  factory AnimeSearchHistoryItem.fromJson(Map<String, Object?> json) =>
      AnimeSearchHistoryItem(keyword: json.key('keyword'), updatedAt: json.instant('updatedAt'));
}

/// 播放器和离线队列的附加偏好。基础项仍使用工作区已有的 AnimeSettings。
/// 显式区分参数类型，避免误把倍速当作整数或将开关作为数值写回。
enum AnimeDefault<T extends Object> {
  // [人工决策-2026-12-24 21:21:00] 推荐密度与播放、画面、手势和弹幕选项写入动漫偏好，独立于普通影院。
  discoverDensity<int>(0),
  // -1 表示沿用平台默认内核。其他索引与画面、超分档位均按已发布顺序追加。
  playbackEngine<int>(-1),
  videoFit<int>(0),
  shaderPreset<int>(0),
  systemSuperResolution<bool>(false),
  holdSpeed<double>(2),
  doubleTapPlayback<bool>(true),
  volumeOnLeft<bool>(false),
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

  static const holdSpeeds = [0.0, 1.5, 2.0, 3.0];

  const AnimeDefault(this.initial);
  final T initial;

  // 旧版或损坏的值只回退对应项。枚举同时限制允许持久化的键与数值范围。
  T? _decode(Object? raw) {
    final value = initial is double && raw is num ? raw.toDouble() : raw;
    if (value is! T) return null;
    if (value is bool) return value;
    if (value is! num || !value.isFinite) return null;
    if (this == holdSpeed) return holdSpeeds.contains(value) ? value : null;
    final (min, max) = switch (this) {
      discoverDensity => (0, 2),
      playbackEngine => (-1, 1),
      videoFit => (0, 4),
      shaderPreset => (0, 3),
      playbackSpeed => (.5, 3),
      episodeConcurrency => (1, 5),
      segmentConcurrency => (1, 8),
      lineHeight => (1, 3),
      strokeWidth => (0, 3),
      avoidBottomFraction => (0, .5),
      offsetSec => (-30, 30),
      maxOnScreen => (10, 500),
      maxPerSecond => (1, 100),
      chConvert => (0, 2),
      _ => throw StateError('未知的数值设置'),
    };
    return value >= min && value <= max ? value : null;
  }
}

final class AnimeDefaultValues {
  const AnimeDefaultValues._(this._values);

  final Map<AnimeDefault<Object>, Object> _values;

  factory AnimeDefaultValues._decode(Object? raw) {
    if (raw is! Map<String, Object?>) return const AnimeDefaultValues._({});
    return AnimeDefaultValues._({
      for (final key in AnimeDefault.values) key: ?key._decode(raw[key.name]),
    });
  }
}

final class AnimeSettings {
  const AnimeSettings({
    this.startupMode = CinemaStartupMode.normal,
    this.bangumiHostMode = AnimeBangumiHostMode.auto,
    this.bangumiMirror = '',
    this.bangumiPinnedApiCandidate = '',
    this.bangumiPinnedCoverCandidate = '',
    bool coverRelayEnabled = false,
    this.coverRelayConsentGiven = false,
    this.showNsfw = false,
    this.kazumiRepository = '',
    this.filterHlsAds = false,
    this.followLayout = AnimeFollowLayout.grid,
    this.followSort = AnimeFollowSort.recent,
    this.incognito = false,
    this.skipMode = AnimeSkipMode.off,
    this.danmakuEnabled = false,
    this.danmakuOpacity = 0.8,
    this.danmakuSpeed = 1,
    this.danmakuFontSize = 20,
    this.danmakuArea = 0.5,
    this.offlineQuotaBytes = defaultOfflineQuotaBytes,
    this._defaults = const AnimeDefaultValues._({}),
  }) : coverRelayEnabled = coverRelayEnabled && coverRelayConsentGiven;

  // [人工决策-2026-12-23 19:05:06] D8 动漫离线内容独立计量，私有目录默认 8 GiB。
  static const defaultOfflineQuotaBytes = 8 << 30;
  final CinemaStartupMode startupMode;
  // 路径仅作用于本机公共目录，不随同步快照传播，也不用于追踪和授权。
  final AnimeBangumiHostMode bangumiHostMode;
  final String bangumiMirror;
  final String bangumiPinnedApiCandidate;
  final String bangumiPinnedCoverCandidate;
  // [人工决策-2026-12-30 17:31:23] 动漫单独同意后才可经 wsrv.nl 代取公开封面。手选和授权都只留本机。
  final bool coverRelayEnabled;
  final bool coverRelayConsentGiven;
  (AnimeBangumiHostMode, String, String, bool) get catalogConfiguration =>
      (bangumiHostMode, bangumiMirror, bangumiPinnedApiCandidate, showNsfw);
  (bool, bool, String) get coverConfiguration =>
      (coverRelayEnabled, coverRelayConsentGiven, bangumiPinnedCoverCandidate);
  bool get allowCoverRelay =>
      bangumiHostMode != AnimeBangumiHostMode.official && coverRelayEnabled && coverRelayConsentGiven;

  // [人工决策-2026-12-24 17:20:00] 成人用户可在本机主动开启 Bangumi 分级条目，默认隐藏。
  final bool showNsfw;
  final String kazumiRepository;
  final bool filterHlsAds;
  final AnimeFollowLayout followLayout;
  final AnimeFollowSort followSort;
  final bool incognito;
  final AnimeSkipMode skipMode;
  final bool danmakuEnabled;
  final double danmakuOpacity;
  final double danmakuSpeed;
  final double danmakuFontSize;
  final double danmakuArea;
  final int offlineQuotaBytes;
  final AnimeDefaultValues _defaults;

  T readDefault<T extends Object>(AnimeDefault<T> key) => (_defaults._values[key] as T?) ?? key.initial;

  AnimeSettings withDefault<T extends Object>(AnimeDefault<T> key, T value) {
    final checked = key._decode(value);
    if (checked == null) throw ArgumentError.value(value, key.name);
    return copyWith(defaults: AnimeDefaultValues._({..._defaults._values, key: checked}));
  }

  AnimeSettings copyWith({
    CinemaStartupMode? startupMode,
    AnimeBangumiHostMode? bangumiHostMode,
    String? bangumiMirror,
    String? bangumiPinnedApiCandidate,
    String? bangumiPinnedCoverCandidate,
    bool? coverRelayEnabled,
    bool? coverRelayConsentGiven,
    bool? showNsfw,
    String? kazumiRepository,
    bool? filterHlsAds,
    AnimeFollowLayout? followLayout,
    AnimeFollowSort? followSort,
    bool? incognito,
    AnimeSkipMode? skipMode,
    bool? danmakuEnabled,
    double? danmakuOpacity,
    double? danmakuSpeed,
    double? danmakuFontSize,
    double? danmakuArea,
    int? offlineQuotaBytes,
    AnimeDefaultValues? defaults,
  }) => AnimeSettings(
    startupMode: startupMode ?? this.startupMode,
    bangumiHostMode: bangumiHostMode ?? this.bangumiHostMode,
    bangumiMirror: bangumiMirror ?? this.bangumiMirror,
    // 改址不能把旧镜像的手选意图转给新站。
    bangumiPinnedApiCandidate: bangumiPinnedApiCandidate ?? switch (this.bangumiPinnedApiCandidate) {
      BangumiCandidate.custom when bangumiMirror != null && bangumiMirror != this.bangumiMirror => '',
      final id => id,
    },
    bangumiPinnedCoverCandidate: bangumiPinnedCoverCandidate ?? this.bangumiPinnedCoverCandidate,
    coverRelayEnabled: coverRelayEnabled ?? this.coverRelayEnabled,
    coverRelayConsentGiven: coverRelayConsentGiven ?? this.coverRelayConsentGiven,
    showNsfw: showNsfw ?? this.showNsfw,
    kazumiRepository: kazumiRepository ?? this.kazumiRepository,
    filterHlsAds: filterHlsAds ?? this.filterHlsAds,
    followLayout: followLayout ?? this.followLayout,
    followSort: followSort ?? this.followSort,
    incognito: incognito ?? this.incognito,
    skipMode: skipMode ?? this.skipMode,
    danmakuEnabled: danmakuEnabled ?? this.danmakuEnabled,
    danmakuOpacity: danmakuOpacity ?? this.danmakuOpacity,
    danmakuSpeed: danmakuSpeed ?? this.danmakuSpeed,
    danmakuFontSize: danmakuFontSize ?? this.danmakuFontSize,
    danmakuArea: danmakuArea ?? this.danmakuArea,
    offlineQuotaBytes: offlineQuotaBytes ?? this.offlineQuotaBytes,
    defaults: defaults ?? _defaults,
  );

  Map<String, Object> toJson() => {
    'startupMode': startupMode.name,
    'bangumiHostMode': bangumiHostMode.name,
    if (bangumiMirror.isNotEmpty) 'bangumiMirror': bangumiMirror,
    'bangumiPinnedApiCandidate': _checkedPin(bangumiPinnedApiCandidate, BangumiCandidate.apiIds),
    'bangumiPinnedCoverCandidate': _checkedPin(bangumiPinnedCoverCandidate, BangumiCandidate.coverIds),
    'coverRelayEnabled': coverRelayEnabled,
    'coverRelayConsentGiven': coverRelayConsentGiven,
    'showNsfw': showNsfw,
    if (kazumiRepository.isNotEmpty) 'kazumiRepository': kazumiRepository,
    'filterHlsAds': filterHlsAds,
    'followLayout': followLayout.name,
    'followSort': followSort.name,
    'incognito': incognito,
    'skipMode': skipMode.name,
    'danmakuEnabled': danmakuEnabled,
    'danmakuOpacity': danmakuOpacity,
    'danmakuSpeed': danmakuSpeed,
    'danmakuFontSize': danmakuFontSize,
    'danmakuArea': danmakuArea,
    'offlineQuotaBytes': offlineQuotaBytes,
    if (_defaults._values.isNotEmpty) 'defaults': {for (final item in _defaults._values.entries) item.key.name: item.value},
  };

  static String _pin(Object? id, Set<String> allowed, String mirror) => switch (id) {
    BangumiCandidate.custom when mirror.trim().isEmpty => '',
    String value when allowed.contains(value) => value,
    _ => '',
  };

  String _checkedPin(String id, Set<String> allowed) {
    if (_pin(id, allowed, bangumiMirror) != id) {
      throw const FormatException('Bangumi 线路无效');
    }
    return id;
  }

  factory AnimeSettings.fromJson(Map<String, Object?> json) {
    const defaults = AnimeSettings();
    T option<T extends Enum>(String key, List<T> values, T fallback) =>
        values.firstWhere((value) => value.name == json[key], orElse: () => fallback);
    double positive(String key, double fallback, {double? max}) => switch (json[key]) {
      num n when n.isFinite && n > 0 && (max == null || n <= max) => n.toDouble(),
      _ => fallback,
    };

    final mirror = switch (json['bangumiMirror']) {
      String raw when raw.length <= 512 => raw,
      _ => '',
    };
    return AnimeSettings(
      defaults: AnimeDefaultValues._decode(json['defaults']),
      startupMode: option('startupMode', CinemaStartupMode.values, defaults.startupMode),
      bangumiHostMode: option('bangumiHostMode', AnimeBangumiHostMode.values, defaults.bangumiHostMode),
      bangumiMirror: mirror,
      // 旧版或已下线的候选回落自动，保留其余本机偏好。
      bangumiPinnedApiCandidate: _pin(json['bangumiPinnedApiCandidate'], BangumiCandidate.apiIds, mirror),
      bangumiPinnedCoverCandidate: _pin(json['bangumiPinnedCoverCandidate'], BangumiCandidate.coverIds, mirror),
      coverRelayEnabled: json['coverRelayEnabled'] == true,
      coverRelayConsentGiven: json['coverRelayConsentGiven'] == true,
      showNsfw: json['showNsfw'] == true,
      kazumiRepository: switch (json['kazumiRepository']) {
        String raw when raw.length <= 2048 => raw,
        _ => '',
      },
      filterHlsAds: json['filterHlsAds'] == true,
      followLayout: option('followLayout', AnimeFollowLayout.values, defaults.followLayout),
      followSort: option('followSort', AnimeFollowSort.values, defaults.followSort),
      // 无痕状态损坏时阻止历史写入，不能按默认值继续。
      incognito: switch (json['incognito']) {
        bool value => value,
        _ when !json.containsKey('incognito') => defaults.incognito,
        _ => throw const FormatException('无痕模式设置无效'),
      },
      skipMode: option('skipMode', AnimeSkipMode.values, defaults.skipMode),
      danmakuEnabled: json['danmakuEnabled'] == true,
      danmakuOpacity: positive('danmakuOpacity', defaults.danmakuOpacity, max: 1),
      danmakuSpeed: positive('danmakuSpeed', defaults.danmakuSpeed),
      danmakuFontSize: positive('danmakuFontSize', defaults.danmakuFontSize),
      danmakuArea: positive('danmakuArea', defaults.danmakuArea, max: 1),
      offlineQuotaBytes: switch (json['offlineQuotaBytes']) {
        int n when n > 0 => n,
        _ => defaultOfflineQuotaBytes,
      },
    );
  }
}

final class AnimeWorkspaceStats {
  const AnimeWorkspaceStats({
    this.watchingCount = 0,
    this.followCount = 0,
    this.watchedEpisodes = 0,
    this.ruleCount = 0,
    this.cacheBytes = 0,
  });

  final int watchingCount;
  final int followCount;
  final int watchedEpisodes;
  final int ruleCount;
  final int cacheBytes;
}

extension on Map<String, Object?> {
  String key(String name) => switch (this[name]) {
    String value when value.trim().isNotEmpty => value,
    _ => throw FormatException('动漫记录缺少 $name'),
  };

  List<String> strings(String name) => List<String>.unmodifiable(this[name] as List<Object?>);

  DateTime instant(String name) {
    final value = DateTime.tryParse(key(name));
    if (value == null || !value.isUtc) throw FormatException('动漫记录时间无效 $name');
    return value;
  }
}
