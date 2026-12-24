import 'dart:async';
import 'dart:convert';

import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart' show AnimeFollowRecord;

/// 每个系统回调独立持有一次授权。灰度撤回后，即使重新开启也不能继续旧请求。
final class AnimeOAuthAttempt {
  AnimeOAuthAttempt(this._enabled);

  final bool Function() _enabled;
  final _cancelled = Completer<void>();

  bool get active => !_cancelled.isCompleted && _enabled();
  Future<void> get cancelled => _cancelled.future;

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }
}

/// 同一工作区内的异步写入按发起顺序执行。前一次失败只交给原调用方。
final class AnimeSyncLock {
  Future<void>? _tail;

  Future<T> synchronized<T>(Future<T> Function() action) async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await previous;
    try {
      return await action();
    } finally {
      if (identical(_tail, done.future)) _tail = null;
      done.complete();
    }
  }
}

typedef _Json = Map<String, Object?>;
const _invalid = FormatException('动漫同步记录无效');
const _rowLimit = 100000;

/// 请求及解压已限字节数。解码前再限制对象数和嵌套，避免小体积的密集空容器耗尽内存。
/// 快照最多有根、分区列表、记录和标签四层。文本内的标点不计入结构预算。
Map<String, Object?> decodeAnimeSyncJson(String text, {bool snapshot = false}) {
  final maxDepth = snapshot ? 4 : 32;
  var containers = snapshot ? 2 * _rowLimit + 10 : 32768;
  var separators = snapshot ? 18 * _rowLimit + 10 : 131072;
  var depth = 0;
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c == 0x22) {
      quoted = !quoted;
    } else if (quoted) {
      if (c == 0x5c) i++;
    } else if (c == 0x7b || c == 0x5b) {
      if (++depth > maxDepth || --containers < 0) throw _invalid;
    } else if (c == 0x7d || c == 0x5d) {
      if (--depth < 0) throw _invalid;
    } else if (c == 0x2c && --separators < 0) {
      throw _invalid;
    }
  }
  try {
    return jsonDecode(text) as _Json;
  } catch (_, stack) {
    Error.throwWithStackTrace(_invalid, stack);
  }
}

enum AnimeSyncStatus {
  watching(3),
  wish(1),
  watched(2),
  onHold(4),
  dropped(5);

  const AnimeSyncStatus(this.bangumiId);
  final int bangumiId;

  static AnimeSyncStatus fromBangumiId(int id) =>
      values.firstWhere((s) => s.bangumiId == id, orElse: () => throw _invalid);
}

DateTime _time(_Json row, [String key = 'updatedAt']) {
  final text = row[key];
  if (text is! String || text.length > 32) throw _invalid;
  final date = DateTime.tryParse(text);
  if (date == null || !date.isUtc || date.toIso8601String() != text) throw _invalid;
  return date;
}

final _badControl = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');
final _privateText = RegExp(
  r'://|//[\w.-]+/|(?:file|content|data|blob|javascript):|(?:%3a|%2f|%5c)|'
  r'(?:^|[\s=])(?:[a-z]:[\\/]|/[^\s/]+/|\\\\)|'
  r'(?:cookie|authorization|api[_-]?key|token|password|passwd|secret|session(?:id)?)["\x27]?\s*(?:[=:]|%3d)|'
  r'\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+|'
  r'\b(?:basic|bearer)\s+\S+|\bSXDA-|\.(?:m3u8|mp4|mkv|webm|avi|flv|mov)(?:\b|$)',
  caseSensitive: false,
);

bool _validText(String value, int max, {bool empty = false, bool portable = true}) =>
    value.length <= 2 * max &&
    (empty || value.trim().isNotEmpty) &&
    !_badControl.hasMatch(value) &&
    value.runes.length <= max &&
    (!portable || !_privateText.hasMatch(value));

void _text(String value, int max) {
  if (!_validText(value, max)) throw _invalid;
}

final _identifier = RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9_.:-]{0,191}$');

bool _validId(String id) => _identifier.hasMatch(id) && !_privateText.hasMatch(id);

void _checkId(String id) {
  if (!_validId(id)) throw _invalid;
}

abstract base class _Entry {
  _Entry(DateTime updatedAt) : updatedAt = updatedAt.toUtc();

  final DateTime updatedAt;
  String get _id;
  Map<String, Object?> toJson();
}

bool _validReview(int rate, String comment, List<String> tags, {required bool portable}) =>
    rate >= 0 && rate <= 10 && tags.length <= 10 &&
    _validText(comment, 380, empty: true, portable: portable) &&
    tags.every((tag) => _validText(tag, 10, portable: portable));

abstract base class _Follow<Id> extends _Entry {
  _Follow({
    required this.subjectId,
    required this.status,
    required DateTime updatedAt,
    this.rate = 0,
    this.comment = '',
    List<String> tags = const [],
  }) : tags = List.unmodifiable(tags),
       super(updatedAt) {
    if (!_validReview(rate, comment, tags, portable: false)) throw _invalid;
  }

  final Id subjectId;
  final AnimeSyncStatus status;
  final int rate;
  final String comment;
  final List<String> tags;

  @override
  String get _id => '$subjectId';

  void _checkPortable() {
    if (_privateText.hasMatch(comment) || tags.any(_privateText.hasMatch)) throw _invalid;
  }

  @override
  Map<String, Object?> toJson() => {
    'subjectId': subjectId,
    'status': status.bangumiId,
    'rate': rate,
    'comment': comment,
    'tags': tags,
    'updatedAt': updatedAt.toIso8601String(),
  };
}

List<String> _tags(_Json row) {
  final tags = row['tags'] as List<Object?>;
  if (tags.length > 10) throw _invalid;
  return tags.cast<String>();
}

/// 旧番名可能包含路径或凭据，只给出能在追番列表搜到的本机编号片段。
final class AnimeSyncTitleException extends FormatException {
  AnimeSyncTitleException(String subjectId)
    : searchKey = _local.firstMatch(subjectId)?[1],
      super('追番名称无法同步');

  static final _local = RegExp(r'^local:(?:shared:)?([0-9a-f]{8})[0-9a-f-]{28,40}$');
  final String? searchKey;
}

/// 本机手动追番保留稳定编号和名称，未关联的条目不能交给 Bangumi 推送。
final class AnimeSyncLocalFollow extends _Follow<String> {
  AnimeSyncLocalFollow({
    required super.subjectId,
    required this.title,
    required super.status,
    required super.updatedAt,
    super.rate,
    super.comment,
    super.tags,
  }) {
    _checkId(subjectId);
    if (!isPortableTitle(title)) throw AnimeSyncTitleException(subjectId);
    _checkPortable();
  }

  static bool isPortableTitle(String title) => _validText(title, 256);
  static bool isPortableComment(String comment) => _validText(comment, 380, empty: true);
  static bool isPortableTag(String tag) => _validText(tag, 10);

  /// 旧库可能已有不适合备份的名称或站内评价。目录条目只同步编号，不传标题。
  static bool canExport(AnimeFollowRecord follow) {
    final id = follow.subject?.bangumiId;
    final online = id != null && follow.subjectId == 'bgm:$id';
    if (online) {
      if (id <= 0 || id > 0x7fffffff) return false;
    } else if (!_validId(follow.subjectId) ||
        !isPortableTitle(follow.subject?.displayTitle ?? follow.subjectId)) {
      return false;
    }
    return _validReview(follow.score, follow.comment, follow.tags, portable: true);
  }

  final String title;

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'title': title};

  factory AnimeSyncLocalFollow._parse(_Json row) => AnimeSyncLocalFollow(
    subjectId: row['subjectId'] as String,
    title: row['title'] as String,
    status: AnimeSyncStatus.fromBangumiId(row['status'] as int),
    updatedAt: _time(row),
    rate: row['rate'] as int,
    comment: row['comment'] as String,
    tags: _tags(row),
  );
}

/// 收藏与分集各自预览。仅同步评价时，不能创建另一端缺失的收藏。
enum AnimeCollectionLayer { all, status, review }

/// Bangumi 收藏记录。缺少可见性信息时不推断为公开。分集状态独立传输。
final class AnimeSyncCollection extends _Follow<int> {
  AnimeSyncCollection({
    required super.subjectId,
    required super.status,
    required super.updatedAt,
    super.rate,
    super.comment,
    super.tags,
    this.isPrivate,
  }) {
    if (subjectId <= 0 || subjectId > 0x7fffffff) throw _invalid;
  }

  final bool? isPrivate;

  bool overwritesReviewOf(AnimeSyncCollection remote) =>
      remote.rate != 0 && remote.rate != rate ||
      remote.comment.isNotEmpty && remote.comment != comment ||
      remote.tags.isNotEmpty &&
          (remote.tags.length != tags.length || remote.tags.indexed.any((pair) => tags[pair.$1] != pair.$2));

  bool sameContent(AnimeSyncCollection other) =>
      subjectId == other.subjectId &&
      status == other.status &&
      rate == other.rate &&
      comment == other.comment &&
      isPrivate == other.isPrivate &&
      tags.length == other.tags.length &&
      tags.indexed.every((pair) => other.tags[pair.$1] == pair.$2);

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'private': ?isPrivate};

  factory AnimeSyncCollection.fromJson(Map<String, Object?> row) {
    try {
      final item = AnimeSyncCollection(
        subjectId: row['subjectId'] as int,
        status: AnimeSyncStatus.fromBangumiId(row['status'] as int),
        updatedAt: _time(row),
        rate: row['rate'] as int,
        comment: row['comment'] as String,
        tags: _tags(row),
        isPrivate: row['private'] as bool?,
      );
      if (row.length != (item.isPrivate == null ? 6 : 7)) throw _invalid;
      return item;
    } catch (_) {
      throw _invalid;
    }
  }
}

void _duration(int value) {
  if (value < 0 || value > 0x7fffffff) throw _invalid;
}

/// 时间轴属于统一剧集，既不使用集序作为远端编号，也不携带播放地址或来源线路。
final class AnimeSyncProgress extends _Entry {
  AnimeSyncProgress({
    required this.subjectId,
    required this.episodeId,
    this.seasonId,
    required DateTime updatedAt,
    DateTime? lastPlayedAt,
    DateTime? syncedAt,
    required this.positionMs,
    required this.durationMs,
    this.completed = false,
    bool? playbackCompleted,
    this.bangumiEpisodeId,
    this.cutDurationMs = 0,
  }) : lastPlayedAt = lastPlayedAt?.toUtc() ??
           (syncedAt == null && !_legacyWatched(bangumiEpisodeId, completed, positionMs) ? updatedAt.toUtc() : null),
       playbackCompleted = playbackCompleted ?? completed,
       syncedAt = syncedAt?.toUtc() ??
           (lastPlayedAt == null && _legacyWatched(bangumiEpisodeId, completed, positionMs) ? updatedAt.toUtc() : null),
       super(updatedAt) {
    _checkId(subjectId);
    _checkId(episodeId);
    if (seasonId case final season?) _checkId(season);
    if (bangumiEpisodeId case final id?) {
      if (id <= 0 || id > 0x7fffffff) throw _invalid;
    }
    _duration(positionMs);
    _duration(durationMs);
    _duration(cutDurationMs);
    if (durationMs > 0 && positionMs > durationMs) throw _invalid;
  }

  final String subjectId;
  final String episodeId;
  final String? seasonId;
  final int? bangumiEpisodeId;
  final int positionMs;
  final int durationMs;
  final int cutDurationMs;
  final bool completed;
  final bool playbackCompleted;
  final DateTime? lastPlayedAt;
  final DateTime? syncedAt;

  // 初版拉取 Bangumi 已看只记了真实分集号、已看和零进度，沿用原布局可保持同步基线。
  static bool _legacyWatched(int? id, bool completed, int position) => id != null && completed && position == 0;

  @override
  String get _id => '$subjectId/$episodeId';

  @override
  Map<String, Object?> toJson() => {
    'subjectId': subjectId,
    'episodeId': episodeId,
    'seasonId': ?seasonId,
    'bangumiEpisodeId': bangumiEpisodeId,
    'positionMs': positionMs,
    'durationMs': durationMs,
    'cutDurationMs': cutDurationMs,
    'completed': completed,
    if (playbackCompleted != completed) 'playbackCompleted': playbackCompleted,
    'updatedAt': updatedAt.toIso8601String(),
    // 普通播放与旧快照的表示一致，避免无内容变化的同步分叉。
    if (!_legacyWatched(bangumiEpisodeId, completed, positionMs) || lastPlayedAt != null || syncedAt != updatedAt) ...{
      if (syncedAt != null || lastPlayedAt != updatedAt || _legacyWatched(bangumiEpisodeId, completed, positionMs))
        'lastPlayedAt': lastPlayedAt?.toIso8601String(),
      'syncedAt': ?syncedAt?.toIso8601String(),
    },
  };

  factory AnimeSyncProgress._parse(_Json row) => AnimeSyncProgress(
    subjectId: row['subjectId'] as String,
    episodeId: row['episodeId'] as String,
    seasonId: row['seasonId'] as String?,
    bangumiEpisodeId: row['bangumiEpisodeId'] as int?,
    positionMs: row['positionMs'] as int,
    durationMs: row['durationMs'] as int,
    cutDurationMs: row['cutDurationMs'] as int,
    completed: row['completed'] as bool,
    playbackCompleted: row['playbackCompleted'] as bool?,
    updatedAt: _time(row),
    lastPlayedAt: row['lastPlayedAt'] == null ? null : _time(row, 'lastPlayedAt'),
    syncedAt: row['syncedAt'] == null ? null : _time(row, 'syncedAt'),
  );
}

final class AnimeSyncSegment extends _Entry {
  AnimeSyncSegment({
    required this.subjectId,
    required this.seasonId,
    required this.cutKey,
    required DateTime updatedAt,
    this.opStartMs,
    this.opEndMs,
    this.edStartMs,
    this.edEndMs,
    this.userCalibrated = false,
  }) : super(updatedAt) {
    _checkId(subjectId);
    _checkId(seasonId);
    _checkId(cutKey);
    for (final (start, end) in [(opStartMs, opEndMs), (edStartMs, edEndMs)]) {
      if (start != null) _duration(start);
      if (end != null) _duration(end);
      if (start != null && end != null && end <= start) throw _invalid;
    }
  }

  final String subjectId;
  final String seasonId;
  final String cutKey;
  final int? opStartMs;
  final int? opEndMs;
  final int? edStartMs;
  final int? edEndMs;
  final bool userCalibrated;

  @override
  String get _id => '$subjectId/$seasonId/$cutKey';

  @override
  Map<String, Object?> toJson() => {
    'subjectId': subjectId,
    'seasonId': seasonId,
    'cutKey': cutKey,
    'opStartMs': opStartMs,
    'opEndMs': opEndMs,
    'edStartMs': edStartMs,
    'edEndMs': edEndMs,
    'userCalibrated': userCalibrated,
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory AnimeSyncSegment._parse(_Json row) => AnimeSyncSegment(
    subjectId: row['subjectId'] as String,
    seasonId: row['seasonId'] as String,
    cutKey: row['cutKey'] as String,
    opStartMs: row['opStartMs'] as int?,
    opEndMs: row['opEndMs'] as int?,
    edStartMs: row['edStartMs'] as int?,
    edEndMs: row['edEndMs'] as int?,
    userCalibrated: row['userCalibrated'] as bool,
    updatedAt: _time(row),
  );
}

final class AnimeSyncDanmaku extends _Entry {
  AnimeSyncDanmaku({
    required this.subjectId,
    required this.episodeId,
    required this.danmakuId,
    required this.provider,
    required DateTime updatedAt,
    this.offsetMs = 0,
  }) : super(updatedAt) {
    _checkId(subjectId);
    _checkId(episodeId);
    _checkId(danmakuId);
    if (provider.isNotEmpty) _checkId(provider);
    if (offsetMs < -0x7fffffff || offsetMs > 0x7fffffff) throw _invalid;
  }

  final String subjectId;
  final String episodeId;
  final String danmakuId;
  final String provider;
  final int offsetMs;

  @override
  String get _id => '$subjectId/$episodeId';

  @override
  Map<String, Object?> toJson() => {
    'subjectId': subjectId,
    'episodeId': episodeId,
    'danmakuId': danmakuId,
    'provider': provider,
    'offsetMs': offsetMs,
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory AnimeSyncDanmaku._parse(_Json row) => AnimeSyncDanmaku(
    subjectId: row['subjectId'] as String,
    episodeId: row['episodeId'] as String,
    danmakuId: row['danmakuId'] as String,
    provider: row['provider'] as String,
    offsetMs: row['offsetMs'] as int,
    updatedAt: _time(row),
  );
}

/// 删除记录仅保留编号和时间，不能把被删除的词重新带入备份。
final class AnimeSyncShield extends _Entry {
  AnimeSyncShield({
    required this.ruleId,
    required DateTime updatedAt,
    String pattern = '',
    bool regex = false,
    bool enabled = true,
    this.deleted = false,
  }) : pattern = deleted ? '' : pattern,
       regex = !deleted && regex,
       enabled = !deleted && enabled,
       super(updatedAt) {
    _checkId(ruleId);
    if (deleted) return;
    _text(pattern, AnimeDanmakuShield.maxLength);
    if (AnimeDanmakuShield([regex ? '/$pattern/' : pattern]).errors.isNotEmpty) throw _invalid;
  }

  final String ruleId;
  final String pattern;
  final bool regex;
  final bool enabled;
  final bool deleted;

  @override
  String get _id => ruleId;

  @override
  Map<String, Object?> toJson() => {
    'ruleId': ruleId,
    'deleted': deleted,
    if (!deleted) ...{'pattern': pattern, 'regex': regex, 'enabled': enabled},
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory AnimeSyncShield._parse(_Json row) {
    final deleted = row['deleted'] as bool;
    return AnimeSyncShield(
      ruleId: row['ruleId'] as String,
      pattern: deleted ? '' : row['pattern'] as String,
      regex: !deleted && (row['regex'] as bool),
      enabled: !deleted && (row['enabled'] as bool),
      deleted: deleted,
      updatedAt: _time(row),
    );
  }
}

/// 恢复只产生待确认清单，此类型不能表达安装权限、仓库地址、启用状态或脚本。
final class AnimePendingRule extends _Entry {
  AnimePendingRule({
    required this.ruleId,
    required this.name,
    required this.kind,
    required DateTime updatedAt,
    this.version = '',
  }) : super(updatedAt) {
    _checkId(ruleId);
    _text(name, 128);
    if (version.isNotEmpty) _checkId(version);
    if (kind != 'kazumiJson' && kind != 'sxdAnime') throw _invalid;
  }

  final String ruleId;
  final String name;
  final String kind;
  final String version;

  @override
  String get _id => '$kind/$ruleId';

  @override
  Map<String, Object?> toJson() => {
    'ruleId': ruleId,
    'name': name,
    'kind': kind,
    'version': version,
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory AnimePendingRule._parse(_Json row) => AnimePendingRule(
    ruleId: row['ruleId'] as String,
    name: row['name'] as String,
    kind: row['kind'] as String,
    version: row['version'] as String,
    updatedAt: _time(row),
  );
}

/// 每项独立合并。只接受可移植的显示与播放偏好。联网开关、设备授权、无痕开关留在本机。
final class AnimeSyncPreference extends _Entry {
  AnimeSyncPreference({required this.name, required this.value, required DateTime updatedAt}) : super(updatedAt) {
    final v = value;
    if (v is! String && v is! num) throw _invalid;
    final valid = switch (name) {
      'followLayout' => v == 'grid' || v == 'list' || v == 'cover',
      'followSort' => const {'recent', 'title', 'rating', 'airDate'}.contains(v),
      'skipMode' => const {'off', 'ask', 'automatic'}.contains(v),
      'danmakuArea' || 'danmakuOpacity' => v is num && v > 0 && v <= 1,
      'danmakuSpeed' => v is num && v > 0 && v <= 10,
      'danmakuFontSize' => v is num && v >= 14 && v <= 128,
      _ => false,
    };
    if (!valid) throw _invalid;
  }

  final String name;
  final Object value;

  @override
  String get _id => name;

  @override
  Map<String, Object?> toJson() => {
    'name': name,
    // SXDW1 旧端只认 grid 和 list。本机合并、回写仍使用原布局。
    'value': name == 'followLayout' && value == 'cover' ? 'grid' : value,
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory AnimeSyncPreference._parse(_Json row) {
    if (row['name'] == 'followLayout' && row['value'] == 'cover') throw _invalid;
    return AnimeSyncPreference(name: row['name'] as String, value: row['value']!, updatedAt: _time(row));
  }
}

List<T> _ordered<T extends _Entry>(List<T> entries) {
  if (entries.length > _rowLimit) throw _invalid;
  final result = entries.toList()..sort((a, b) => a._id.compareTo(b._id));
  for (var i = 1; i < result.length; i++) {
    if (result[i - 1]._id == result[i]._id) throw _invalid;
  }
  return List.unmodifiable(result);
}

// 同一时刻先保留删除和完播，其余按固定编码破平局。交换两端仍得到相同快照。
T _newer<T extends _Entry>(T a, T b) {
  if (a is AnimeSyncProgress && b is AnimeSyncProgress) return _mergeProgress(a, b) as T;
  final time = a.updatedAt.compareTo(b.updatedAt);
  if (time != 0) return time > 0 ? a : b;
  if (a is AnimeSyncShield && b is AnimeSyncShield && a.deleted != b.deleted) return a.deleted ? a : b;
  return jsonEncode(a.toJson()).compareTo(jsonEncode(b.toJson())) >= 0 ? a : b;
}

// 较新的同步标记可以更新已看状态，但不能覆盖另一台设备较新的播放位置或剪辑。
AnimeSyncProgress _mergeProgress(AnimeSyncProgress a, AnimeSyncProgress b) {
  AnimeSyncProgress tie() {
    if (a.playbackCompleted != b.playbackCompleted) return a.playbackCompleted ? a : b;
    if (a.positionMs != b.positionMs) return a.positionMs > b.positionMs ? a : b;
    return jsonEncode(a.toJson()).compareTo(jsonEncode(b.toJson())) >= 0 ? a : b;
  }

  if (a.seasonId != null && b.seasonId != null && a.seasonId != b.seasonId ||
      a.bangumiEpisodeId != null && b.bangumiEpisodeId != null && a.bangumiEpisodeId != b.bangumiEpisodeId) {
    throw const FormatException('分集关联冲突');
  }

  final state = switch (a.updatedAt.compareTo(b.updatedAt)) {
    > 0 => a,
    < 0 => b,
    _ when a.completed != b.completed => a.completed ? a : b,
    _ => tie(),
  };
  final played = switch ((a.lastPlayedAt, b.lastPlayedAt)) {
    (null, null) => state,
    (null, _) => b,
    (_, null) => a,
    (final first?, final second?) => first == second ? tie() : first.isAfter(second) ? a : b,
  };
  final seasonId = a.seasonId ?? b.seasonId;
  final episodeId = a.bangumiEpisodeId ?? b.bangumiEpisodeId;
  if (identical(played, state) && state.bangumiEpisodeId == episodeId && state.seasonId == seasonId) {
    return state;
  }
  return AnimeSyncProgress(
    subjectId: played.subjectId,
    episodeId: played.episodeId,
    seasonId: seasonId,
    bangumiEpisodeId: episodeId,
    updatedAt: state.updatedAt,
    syncedAt: state.syncedAt,
    completed: state.completed,
    lastPlayedAt: played.lastPlayedAt,
    playbackCompleted: played.playbackCompleted,
    positionMs: played.positionMs,
    durationMs: played.durationMs,
    cutDurationMs: played.cutDurationMs,
  );
}

List<T> _combine<T extends _Entry>(List<T> local, List<T> remote) {
  final byId = {for (final entry in local) entry._id: entry};
  for (final entry in remote) {
    final current = byId[entry._id];
    byId[entry._id] = current == null ? entry : _newer(current, entry);
  }
  return byId.values.toList();
}

/// 仅同步业务编号与 UTC 删除时间。清空历史水位独立保留，不占单删的配额。
final class AnimeSyncTombstone extends _Entry {
  AnimeSyncTombstone({
    required this.kind,
    required DateTime updatedAt,
    this.subjectId = '',
    this.episodeId = '',
  }) : super(updatedAt) {
    if (kind != follow && kind != history && kind != clearHistory) throw _invalid;
    if (kind == clearHistory ? subjectId.isNotEmpty : !isPortableId(subjectId)) throw _invalid;
    if (kind == history ? !isPortableId(episodeId) : episodeId.isNotEmpty) throw _invalid;
  }

  static const limit = 10000;
  static const follow = 'follow';
  static const history = 'history';
  static const clearHistory = 'history_cleared_at';
  static bool isPortableId(String id) => _validId(id);

  final String kind;
  final String subjectId;
  final String episodeId;

  @override
  String get _id => switch (kind) {
    clearHistory => clearHistory,
    history => '$history/$subjectId/$episodeId',
    _ => '$follow/$subjectId',
  };

  @override
  Map<String, Object?> toJson() => {
    'kind': kind,
    if (kind != clearHistory) 'subjectId': subjectId,
    if (kind == history) 'episodeId': episodeId,
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory AnimeSyncTombstone._parse(_Json row) => AnimeSyncTombstone(
    kind: row['kind'] as String,
    subjectId: row['subjectId'] as String? ?? '',
    episodeId: row['episodeId'] as String? ?? '',
    updatedAt: _time(row),
  );
}

String _deletionKey(_Entry entry) => switch (entry) {
  AnimeSyncCollection() => 'follow/bgm:${entry.subjectId}',
  AnimeSyncLocalFollow() => 'follow/${entry.subjectId}',
  AnimeSyncProgress() => 'history/${entry._id}',
  _ => throw StateError('此分区没有删除标记'),
};

/// 合并对一端的影响。四项互斥，只有确切的单删标记才能判定为恢复。
typedef AnimeSyncChanges = ({int added, int updated, int deleted, int resurrected});
typedef AnimeSyncMergePreview = ({AnimeSyncChanges local, AnimeSyncChanges remote});

/// [人工决策-2026-12-23 19:05:06] D9 动漫同步独立分域。只打包这些业务字段，
/// 凭据、链接、设备位置与执行权限没有序列化入口。规则只向待确认区交付。
final class AnimeSyncSnapshot {
  AnimeSyncSnapshot({
    List<AnimeSyncCollection> collections = const [],
    List<AnimeSyncLocalFollow> localFollows = const [],
    List<AnimeSyncProgress> progress = const [],
    List<AnimeSyncSegment> segments = const [],
    List<AnimeSyncDanmaku> danmaku = const [],
    List<AnimeSyncShield> shields = const [],
    List<AnimeSyncPreference> preferences = const [],
    List<AnimePendingRule> pendingRules = const [],
    List<AnimeSyncTombstone> tombstones = const [],
  }) : collections = _ordered(collections),
       localFollows = _ordered(localFollows),
       progress = _ordered(progress),
       segments = _ordered(segments),
       danmaku = _ordered(danmaku),
       shields = _ordered(shields),
       preferences = _ordered(preferences),
       pendingRules = _ordered(pendingRules),
       tombstones = _ordered(tombstones) {
    if (_groups.values.fold<int>(0, (total, rows) => total + rows.length) > _rowLimit ||
        shields.where((item) => !item.deleted && item.enabled).length > AnimeDanmakuShield.maxRules) {
      throw _invalid;
    }
    for (final item in this.collections) {
      // 站内短评可能包含链接或凭据信息，不允许原样进入跨设备快照。
      item._checkPortable();
    }
    // 同一快照必须表达唯一状态，不能让直接恢复与合并对同一份数据得出不同结果。
    if (this.localFollows.isNotEmpty && this.collections.isNotEmpty) {
      final keys = {for (final item in this.collections) _deletionKey(item)};
      if (this.localFollows.any((item) => keys.contains(_deletionKey(item)))) throw _invalid;
    }
    if (tombstones.isNotEmpty) {
      final clearedAt = historyClearedAt;
      if (tombstones.length > AnimeSyncTombstone.limit + (clearedAt == null ? 0 : 1)) throw _invalid;
      final keys = {for (final item in tombstones) item._id};
      bool alsoDeleted(_Entry item) => keys.contains(_deletionKey(item));
      if (this.collections.any(alsoDeleted) || this.localFollows.any(alsoDeleted)) throw _invalid;
      for (final item in progress) {
        if (alsoDeleted(item) || clearedAt != null && !(item.lastPlayedAt ?? item.updatedAt).isAfter(clearedAt)) {
          throw _invalid;
        }
      }
      for (final item in tombstones) {
        if (item.kind == AnimeSyncTombstone.history && clearedAt != null && !item.updatedAt.isAfter(clearedAt)) {
          throw _invalid;
        }
      }
    }
  }

  final List<AnimeSyncCollection> collections;
  final List<AnimeSyncLocalFollow> localFollows;
  final List<AnimeSyncProgress> progress;
  final List<AnimeSyncSegment> segments;
  final List<AnimeSyncDanmaku> danmaku;
  final List<AnimeSyncShield> shields;
  final List<AnimeSyncPreference> preferences;
  final List<AnimePendingRule> pendingRules;
  final List<AnimeSyncTombstone> tombstones;

  DateTime? get historyClearedAt {
    for (final item in tombstones) {
      if (item.kind == AnimeSyncTombstone.clearHistory) return item.updatedAt;
    }
    return null;
  }

  Map<String, List<_Entry>> get _groups => {
    'collections': collections,
    'localFollows': localFollows,
    'progress': progress,
    'segments': segments,
    'danmaku': danmaku,
    'shields': shields,
    'preferences': preferences,
    'pendingRules': pendingRules,
    if (tombstones.isNotEmpty) 'tombstones': tombstones,
  };

  Map<String, Object?> toJson() => {
    // 没有删除标记时沿用初版字节布局，避免升级让原同步基线无故分叉。
    'version': tombstones.isEmpty ? 1 : 2,
    for (final group in _groups.entries) group.key: [for (final entry in group.value) entry.toJson()],
  };

  factory AnimeSyncSnapshot.fromJson(Map<String, Object?> json) {
    // 缺失分区不能解释为空列表。未知字段（包括恢复授权和脚本）整份拒收。
    var remaining = _rowLimit;
    List<T> read<T extends _Entry>(String key, T Function(_Json) parse) {
      final rows = json[key] as List<Object?>;
      remaining -= rows.length;
      if (remaining < 0 || key == 'tombstones' && rows.length > AnimeSyncTombstone.limit + 1) throw _invalid;
      return rows.map((raw) {
        final row = raw as _Json;
        final item = parse(row);
        final fields = item.toJson();
        if (fields.length != row.length || !fields.keys.every(row.containsKey)) throw _invalid;
        return item;
      }).toList();
    }

    try {
      final version = json['version'];
      if (version is! int || !(version == 1 && json.length == 9 || version == 2 && json.length == 10)) {
        throw _invalid;
      }
      return AnimeSyncSnapshot(
        collections: read('collections', AnimeSyncCollection.fromJson),
        localFollows: read('localFollows', AnimeSyncLocalFollow._parse),
        progress: read('progress', AnimeSyncProgress._parse),
        segments: read('segments', AnimeSyncSegment._parse),
        danmaku: read('danmaku', AnimeSyncDanmaku._parse),
        shields: read('shields', AnimeSyncShield._parse),
        preferences: read('preferences', AnimeSyncPreference._parse),
        pendingRules: read('pendingRules', AnimePendingRule._parse),
        tombstones: version == 1 ? const [] : read('tombstones', AnimeSyncTombstone._parse),
      );
    } catch (_) {
      throw _invalid;
    }
  }

  /// 跳过的本机追番不参与同步。计算本机基线时排除这些编号，覆盖远端时原样保留其远端状态。
  AnimeSyncSnapshot replaceFollows(Set<String> ids, {AnimeSyncSnapshot? from}) {
    if (ids.isEmpty) return this;
    bool selected(AnimeSyncTombstone item) => item.kind == AnimeSyncTombstone.follow && ids.contains(item.subjectId);
    return AnimeSyncSnapshot(
      collections: [
        ...collections.where((item) => !ids.contains('bgm:${item.subjectId}')),
        if (from != null) ...from.collections.where((item) => ids.contains('bgm:${item.subjectId}')),
      ],
      localFollows: [
        ...localFollows.where((item) => !ids.contains(item.subjectId)),
        if (from != null) ...from.localFollows.where((item) => ids.contains(item.subjectId)),
      ],
      tombstones: [
        ...tombstones.where((item) => !selected(item)),
        if (from != null) ...from.tombstones.where(selected),
      ],
      progress: progress,
      segments: segments,
      danmaku: danmaku,
      shields: shields,
      preferences: preferences,
      pendingRules: pendingRules,
    );
  }

  AnimeSyncSnapshot merge(AnimeSyncSnapshot remote) {
    final deleted = {for (final item in _combine(tombstones, remote.tombstones)) item._id: item};
    final clear = deleted.remove(AnimeSyncTombstone.clearHistory);
    if (clear != null) {
      deleted.removeWhere((_, item) =>
          item.kind == AnimeSyncTombstone.history && !item.updatedAt.isAfter(clear.updatedAt));
    }

    bool survives(_Entry item) {
      final key = _deletionKey(item);
      final removal = deleted[key];
      if (removal == null) return true;
      // 拉取已看不会变成一次真实播放，不能清除用户的单删标记。
      final edited = item is AnimeSyncProgress ? item.lastPlayedAt : item.updatedAt;
      if (edited == null || !edited.isAfter(removal.updatedAt)) return false;
      deleted.remove(key);
      return true;
    }

    // 先隔离清空前的播放，避免合并较新的远端已看后，把已删除的播放位置和时间带回来。
    List<AnimeSyncProgress> afterClear(List<AnimeSyncProgress> rows) =>
        clear == null ? rows : rows.where((item) => (item.lastPlayedAt ?? item.updatedAt).isAfter(clear.updatedAt)).toList();

    // 初版缺少目录缓存时会把 bgm 编号放入手填分区。只有另一端已有对应收藏才确认关联。
    final catalog = {for (final item in _combine(collections, remote.collections)) 'bgm:${item.subjectId}': item};
    final local = <AnimeSyncLocalFollow>[];
    for (final item in _combine(localFollows, remote.localFollows)) {
      final known = catalog[item.subjectId];
      if (known == null) {
        if (survives(item)) local.add(item);
      } else if (item.updatedAt.isAfter(known.updatedAt)) {
        catalog[item.subjectId] = AnimeSyncCollection(
          subjectId: known.subjectId,
          status: item.status,
          rate: item.rate,
          comment: item.comment,
          tags: item.tags,
          updatedAt: item.updatedAt,
          isPrivate: known.isPrivate,
        );
      }
    }
    final online = catalog.values.where(survives).toList();
    final history = _combine(afterClear(progress), afterClear(remote.progress)).where(survives).toList();
    // 先让双方全部墓碑参与本次仲裁，最后再按本机相同的时间和编号顺序回收。
    final retained = deleted.values.toList();
    if (retained.length > AnimeSyncTombstone.limit) {
      retained.sort((a, b) {
        final time = b.updatedAt.compareTo(a.updatedAt);
        if (time != 0) return time;
        final kind = a.kind.compareTo(b.kind);
        if (kind != 0) return kind;
        final subject = a.subjectId.compareTo(b.subjectId);
        return subject != 0 ? subject : a.episodeId.compareTo(b.episodeId);
      });
      retained.length = AnimeSyncTombstone.limit;
    }
    if (clear != null) retained.add(clear);
    return AnimeSyncSnapshot(
      collections: online,
      localFollows: local,
      progress: history,
      segments: _combine(segments, remote.segments),
      danmaku: _combine(danmaku, remote.danmaku),
      shields: _combine(shields, remote.shields),
      preferences: _combine(preferences, remote.preferences),
      pendingRules: _combine(pendingRules, remote.pendingRules),
      tombstones: retained,
    );
  }

  /// 按最终实际存活的记录比较。删除标记本身和水位不计数，屏蔽词同理。
  AnimeSyncChanges changesFrom(AnimeSyncSnapshot before, {Set<String> skippedFollows = const {}}) {
    var added = 0, updated = 0, deleted = 0, resurrected = 0;
    final removed = {for (final item in before.tombstones) item._id};
    // 追番跨分区回填只是更新，同一编号不能既计作新增又计作删除。
    final original = before._groups;
    for (final group in _groups.entries) {
      if (group.key == 'tombstones' || group.key == 'localFollows') continue;
      final follows = group.key == 'collections';
      final previous = <String, _Entry>{
        for (final entry in original[group.key]!) (follows ? _deletionKey(entry) : entry._id): entry,
        if (follows) for (final entry in before.localFollows) _deletionKey(entry): entry,
      };
      final current = follows ? <_Entry>[...group.value, ...localFollows] : group.value;
      for (final entry in current) {
        if (entry is AnimeSyncCollection && skippedFollows.contains('bgm:${entry.subjectId}') ||
            entry is AnimeSyncLocalFollow && skippedFollows.contains(entry.subjectId)) {
          continue;
        }
        final prior = previous.remove(follows ? _deletionKey(entry) : entry._id);
        final existed = prior != null && !(prior is AnimeSyncShield && prior.deleted);
        if (entry is AnimeSyncShield && entry.deleted) {
          if (existed) deleted++;
        } else if (existed) {
          if (!identical(prior, entry) && jsonEncode(prior) != jsonEncode(entry)) updated++;
        } else if (prior is AnimeSyncShield ||
            (entry is _Follow || entry is AnimeSyncProgress) && removed.contains(_deletionKey(entry))) {
          resurrected++;
        } else {
          added++;
        }
      }
      deleted += previous.values.where((item) => !(item is AnimeSyncShield && item.deleted)).length;
    }
    return (added: added, updated: updated, deleted: deleted, resurrected: resurrected);
  }
}
