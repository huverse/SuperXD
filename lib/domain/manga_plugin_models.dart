import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';

/// 仓库操作中可以直接展示的本地错误，避免回显外部响应。
abstract final class MangaRepoErrors {
  static const invalidFingerprint = MangaRemoteException(
    '公钥指纹格式无效，应为 64 位 SHA-256 十六进制',
    code: MangaErrorCode.restricted,
  );
  static const fingerprintMismatch = MangaRemoteException('仓库签名指纹与预期不一致', code: MangaErrorCode.corrupt);
  static const keyConflict = MangaRemoteException(
    '该地址已绑定不同签名公钥，请先移除旧仓库再重新添加',
    code: MangaErrorCode.conflict,
  );
  static const invalidCatalog = MangaRemoteException('扩展目录验签或格式检查失败', code: MangaErrorCode.corrupt);
  static const expired = MangaRemoteException('扩展目录不在有效期内', code: MangaErrorCode.restricted);
  static const all = [invalidFingerprint, fingerprintMismatch, keyConflict, invalidCatalog, expired];
}

final class MangaRepoSigningKey {
  MangaRepoSigningKey({required this.keyId, required this.publicKey}) {
    final bytes = tryDecodeBase64UrlNoPad(publicKey, length: 32);
    if (bytes == null || !_keyId.hasMatch(keyId)) throw const FormatException('仓库签名公钥无效');
    _fingerprint = sha256.convert(bytes).toString().toUpperCase();
  }

  static final _keyId = RegExp(r'^[a-z0-9][a-z0-9._-]{0,31}$');
  final String keyId;
  final String publicKey;
  late final String _fingerprint;
  String get fingerprint => _fingerprint;
  String get formattedFingerprint =>
      [for (var i = 0; i < fingerprint.length; i += 8) fingerprint.substring(i, i + 8)].join(' ');

  static String? normalizeFingerprint(String input) {
    final hex = input.replaceAll(RegExp(r'[\s:-]'), '').toUpperCase();
    return RegExp(r'^[0-9A-F]{64}$').hasMatch(hex) ? hex : null;
  }

  @override
  bool operator ==(Object other) =>
      other is MangaRepoSigningKey && other.keyId == keyId && other.publicKey == publicKey;

  @override
  int get hashCode => Object.hash(keyId, publicKey);
}

final class MangaAddRepoLink {
  const MangaAddRepoLink({required this.url, this.fingerprint});

  final Uri url;
  final String? fingerprint;
}

/// 深链只提供待检查的地址和可选指纹，不代表用户已信任该仓库。
MangaAddRepoLink? parseMangaAddRepoLink(Uri uri) {
  try {
    if (uri.scheme != 'superxd-manga' ||
        uri.authority != 'add-repo' ||
        uri.path.isNotEmpty && uri.path != '/' ||
        uri.hasFragment ||
        uri.toString().length > 4096) {
      return null;
    }
    final params = uri.queryParametersAll;
    // 禁止重复参数和同时传入两个指纹别名，避免不同接收端挑选不同值。
    if (!const {'url', 'fingerprint', 'fp'}.containsAll(params.keys) ||
        params.values.any((values) => values.length != 1) ||
        params.containsKey('fingerprint') && params.containsKey('fp')) {
      return null;
    }
    final url = _publicUri(params['url']?.single);
    final raw = params['fingerprint']?.single ?? params['fp']?.single;
    if (raw == null || raw.isEmpty) return MangaAddRepoLink(url: url);
    if (raw.length > 128 || _unsafe.hasMatch(raw)) return null;
    final fingerprint = MangaRepoSigningKey.normalizeFingerprint(raw);
    if (fingerprint == null) return null;
    return MangaAddRepoLink(url: url, fingerprint: fingerprint);
  } on FormatException {
    return null;
  }
}

typedef MangaVerifiedEnvelope = ({Uint8List payload, MangaRepoSigningKey signer, bool official});

abstract interface class MangaSignedEnvelopeVerifier {
  /// 只认内置的漫画签名公钥。
  Future<Uint8List> verify(Object? envelope);

  /// 仅用于首次信任预览，不授予后续刷新权限。
  Future<MangaVerifiedEnvelope> inspect(Object? envelope);

  Future<Uint8List> verifyPinned(Object? envelope, MangaRepoSigningKey pinnedKey);
}

/// 可在官方目录验签时一并报告签名者，供仓库详情展示，避免再次验签或读取自声明公钥。
abstract interface class MangaOfficialSignerVerifier implements MangaSignedEnvelopeVerifier {
  @override
  Future<Uint8List> verify(Object? envelope, {void Function(MangaRepoSigningKey signer)? onVerified});
}

final class MangaExtensionRepoSummary {
  const MangaExtensionRepoSummary({
    required this.id,
    required this.url,
    this.name,
    this.signingKey,
    this.verifiedSigner,
    this.version = 0,
    this.plugins = const [],
    this.compatiblePluginIds,
    this.expiresAt,
    this.batchEligible = true,
    this.repoIdentityKey,
  });

  final String id;
  final Uri url;
  final String? name;
  final MangaRepoSigningKey? signingKey;
  bool get official => signingKey == null;

  /// 缓存目录实际通过验签的公钥，仅供展示，不持久化。
  final MangaRepoSigningKey? verifiedSigner;
  final int version;
  final List<MangaCatalogPlugin> plugins;

  /// 当前目录中兼容此应用的在架扩展，不持久化。未知构建号时只接受无最低构建要求的条目。
  final Set<String>? compatiblePluginIds;
  final DateTime? expiresAt;
  final bool batchEligible;
  final String? repoIdentityKey;

  bool isCompatible(MangaCatalogPlugin plugin) =>
      !plugin.withdrawn && (compatiblePluginIds?.contains(plugin.id) ?? plugin.supportsAppBuild(0));
}

final class MangaExtensionRepoPreview {
  const MangaExtensionRepoPreview({
    required this.url,
    this.name,
    this.website,
    required this.version,
    required this.pluginCount,
    this.expiresAt,
    required this.signingKey,
    required this.official,
    this.trustedRepoId,
  });

  final Uri url;
  final String? name;
  final Uri? website;
  final int version;
  final int pluginCount;
  final DateTime? expiresAt;
  final MangaRepoSigningKey signingKey;
  final bool official;

  /// 同一地址已固定同一签名者时，直接按仓库编号刷新。
  final String? trustedRepoId;
  bool get alreadyTrusted => trustedRepoId != null;
}

final class MangaInstalledPluginSummary {
  const MangaInstalledPluginSummary({
    required this.manifest,
    this.repoId,
    this.iconPath,
    this.pendingIconPath,
    this.enabled = false,
    this.revoked = false,
    this.corrupted = false,
    this.pendingUpgrade,
    this.pendingVersion,
    this.pendingExpandedScope,
    this.previousVersion,
    this.previousManifest,
    this.previousCompatible = true,
    this.repoIdentityKey,
    this.sha256,
    this.previousSha256,
    this.pendingSha256,
  });

  // 包损坏时仍能定位并卸载。禁止从未通过完整性检查的文件读取名称、权限或图源。
  factory MangaInstalledPluginSummary.corrupted(String id) => MangaInstalledPluginSummary(
    manifest: MangaPluginManifest._(
      id: id,
      name: '文件损坏，请卸载后重装',
      version: const MangaPluginVersion(0, 0, 0),
      minAppBuild: 0,
      license: '',
      network: const [],
      pacing: const MangaPluginPacingRule(),
      rawSources: const [],
    ),
    revoked: true,
    corrupted: true,
  );

  final MangaPluginManifest manifest;
  final String? repoId;
  final String? iconPath;
  final String? pendingIconPath;
  final bool enabled;
  final bool revoked;
  final bool corrupted;
  final MangaPluginManifest? pendingUpgrade;
  // 移除仓库后仍可在回退确认中说明将丢弃的版本，但不能据此恢复审批。
  final MangaPluginVersion? pendingVersion;
  final MangaPluginScope? pendingExpandedScope;
  final MangaPluginVersion? previousVersion;
  final MangaPluginManifest? previousManifest;
  final bool previousCompatible;
  final String? repoIdentityKey;
  final String? sha256;
  final String? previousSha256;
  final String? pendingSha256;
  String get id => manifest.id;
}

final class MangaSourceDescriptor {
  const MangaSourceDescriptor({
    required this.instanceId,
    required this.sourceId,
    required this.name,
    required this.kind,
    this.language = 'all',
    this.rating = ContentRating.everyone,
    this.enabled = true,
    this.pinned = false,
    this.pluginId,
    this.iconPath,
    this.remoteKind,
    this.filters = const [],
    this.dynamicFilters = false,
    this.preferences = const [],
  });

  final String instanceId;
  final MihonSourceId sourceId;
  final String name;
  final MangaRuntimeKind kind;
  final String language;
  final ContentRating rating;
  final bool enabled;
  final bool pinned;
  final String? pluginId;
  final String? iconPath;
  final MangaRemoteKind? remoteKind;
  final List<MangaPluginFilterDef> filters;
  final bool dynamicFilters;
  final List<MangaPluginPreferenceDef> preferences;
}

// [人工决策-2026-12-30 18:43:14] 漫本只截取纯英文数字长查询的前三词。输入草稿和其他图源保留原文。
String effectiveMangaSearchQuery(String? pluginId, String query) {
  if (pluginId != 'community.zh.manben' && pluginId != 'manben') return query;
  if (!RegExp(r'^[a-zA-Z0-9\s]+$').hasMatch(query)) return query;
  final words = query.trim().split(RegExp(r'\s+'));
  return words.length > 3 ? words.take(3).join(' ') : query;
}

/// 一条对应一个图源，失败项不夹带服务端错误正文。
final class MangaAggregateSearchHit {
  const MangaAggregateSearchHit({
    required this.source, this.items = const [], this.nextCursor, this.error, this.challenge, this.retryAt,
  });
  final MangaSourceDescriptor source;
  final List<MangaRemoteMangaItem> items;
  final String? nextCursor;
  bool get hasMore => nextCursor != null;
  final MangaErrorCode? error;
  final MangaChallengeRequest? challenge;
  final DateTime? retryAt;
}

enum MangaMigrationConfidence { high, medium, low }

final class MangaMigrationCandidate {
  const MangaMigrationCandidate({required this.source, required this.item, required this.score});
  final MangaSourceDescriptor source;
  final MangaRemoteMangaItem item;
  final double score;
  MangaMigrationConfidence get confidence => _confidence(score);
}

MangaMigrationConfidence _confidence(double score) => score >= 0.9
    ? MangaMigrationConfidence.high
    : score >= 0.65
    ? MangaMigrationConfidence.medium
    : MangaMigrationConfidence.low;

final class MangaMigrationChapterMatch {
  const MangaMigrationChapterMatch({
    required this.originalChapterId,
    required this.targetChapterId,
    required this.number,
    this.originalName = '',
    this.targetName = '',
  });
  final int originalChapterId;
  // 尚未入库的目标章节用负数标记，提交事务按远端键解析为真实编号。
  final int targetChapterId;
  final double number;
  final String originalName;
  final String targetName;
}

final class MangaMigrationDiff {
  const MangaMigrationDiff({
    required this.originalId,
    required this.targetId,
    required this.titleSimilarity,
    required this.score,
    required this.chapterCountDelta,
    required this.matches,
    required this.reasons,
    this.originalLatest,
    this.targetLatest,
    this.verifiedTitle = '',
    this.author,
    this.cover,
    this.coverPath,
    this.originalCoverPath,
    this.previewSnapshotRevision = '',
    this.chapterCount = 0,
    this.originalChapterCount = 0,
    this.unmatchedCount = 0,
    this.duplicateNumberCount = 0,
    this.progressCount = 0,
    this.newCategoryCount = 0,
    this.newTrackerCount = 0,
    this.retainedTrackerCount = 0,
    this.hasExistingNotes = false,
    this.hasExistingCustomCover = false,
    this.hasOriginalNotes = false,
    this.hasOriginalCustomCover = false,
  });

  final int originalId;
  /// 尚未入库时为零。提交后使用 MangaMigrationResult.targetId。
  final int targetId;
  final String verifiedTitle;
  String get targetTitle => verifiedTitle;
  final String? author;
  final MangaRemoteCoverRef? cover;
  String? get coverUrl => cover?.uri.toString();
  final String? coverPath;
  final String? originalCoverPath;
  final String previewSnapshotRevision;
  final int chapterCount;
  final int originalChapterCount;
  int get matchedCount => matches.length;
  final int unmatchedCount;
  final int duplicateNumberCount;
  final int progressCount;
  final int newCategoryCount;
  final int newTrackerCount;
  final int retainedTrackerCount;
  final bool hasExistingNotes;
  final bool hasExistingCustomCover;
  final bool hasOriginalNotes;
  final bool hasOriginalCustomCover;
  final double titleSimilarity;
  final double score;
  final int chapterCountDelta;
  final double? originalLatest;
  final double? targetLatest;
  final List<MangaMigrationChapterMatch> matches;
  final List<String> reasons;
  MangaMigrationConfidence get confidence => _confidence(score);
  bool get lowConfidenceWarning => confidence == MangaMigrationConfidence.low;
}

final class MangaMigrationOptions {
  const MangaMigrationOptions({
    this.keepOriginal = true,
    this.progress = true,
    this.categories = true,
    this.notes = true,
    this.cover = true,
    this.trackers = true,
  });
  final bool keepOriginal;
  final bool progress;
  final bool categories;
  final bool notes;
  final bool cover;
  final bool trackers;

  MangaMigrationOptions copyWith({
    bool? keepOriginal,
    bool? progress,
    bool? categories,
    bool? notes,
    bool? cover,
    bool? trackers,
  }) => MangaMigrationOptions(
    keepOriginal: keepOriginal ?? this.keepOriginal,
    progress: progress ?? this.progress,
    categories: categories ?? this.categories,
    notes: notes ?? this.notes,
    cover: cover ?? this.cover,
    trackers: trackers ?? this.trackers,
  );
}

final class MangaMigrationResult {
  const MangaMigrationResult({required this.migrationId, required this.originalId, required this.targetId});
  final int migrationId;
  final int originalId;
  final int targetId;
}

final class MangaUpdatePreferences {
  const MangaUpdatePreferences({
    this.maxContentRating = ContentRating.teen,
    this.smartUpdate = true,
    this.skipCompleted = true,
    this.skipUnread = false,
    this.skipUnstarted = false,
    this.refreshMetadata = false,
    this.excludedCategoryIds = const {},
  });

  final ContentRating maxContentRating;
  final bool smartUpdate;
  final bool skipCompleted;
  final bool skipUnread;
  final bool skipUnstarted;
  final bool refreshMetadata;
  final Set<int> excludedCategoryIds;
  MangaUpdatePreferences copyWith({
    ContentRating? maxContentRating,
    bool? smartUpdate,
    bool? skipCompleted,
    bool? skipUnread,
    bool? skipUnstarted,
    bool? refreshMetadata,
    Set<int>? excludedCategoryIds,
  }) => MangaUpdatePreferences(
    maxContentRating: maxContentRating ?? this.maxContentRating,
    smartUpdate: smartUpdate ?? this.smartUpdate,
    skipCompleted: skipCompleted ?? this.skipCompleted,
    skipUnread: skipUnread ?? this.skipUnread,
    skipUnstarted: skipUnstarted ?? this.skipUnstarted,
    refreshMetadata: refreshMetadata ?? this.refreshMetadata,
    excludedCategoryIds: excludedCategoryIds ?? this.excludedCategoryIds,
  );
}

final class MangaLibraryUpdateProgress {
  const MangaLibraryUpdateProgress({required this.completed, required this.total});
  final int completed;
  final int total;
}

final class MangaLibraryUpdateResult {
  const MangaLibraryUpdateResult({
    this.updated = 0,
    this.failed = 0,
    this.skipped = 0,
    this.cancelled = false,
  });
  final int updated;
  final int failed;
  final int skipped;
  final bool cancelled;
}

final class MangaUpcomingEntry {
  const MangaUpcomingEntry({
    required this.mangaId,
    required this.title,
    required this.nextUpdate,
    required this.day,
    this.coverPath,
    this.intervalDays,
    this.sourceName = '',
  });
  final int mangaId;
  final String title;
  final DateTime nextUpdate;
  final DateTime day;
  final String? coverPath;
  final int? intervalDays;
  final String sourceName;
}

final class MangaUpcomingDaySummary {
  const MangaUpcomingDaySummary({required this.day, required this.count});
  final DateTime day;
  final int count;
}

final class MangaUpcomingCursor {
  const MangaUpcomingCursor({required this.nextUpdate, required this.mangaId});
  final int nextUpdate;
  final int mangaId;

  @override
  bool operator ==(Object other) => other is MangaUpcomingCursor &&
      nextUpdate == other.nextUpdate && mangaId == other.mangaId;

  @override
  int get hashCode => Object.hash(nextUpdate, mangaId);
}

final class MangaUpcomingDayPage {
  const MangaUpcomingDayPage({required this.day, required this.items, this.nextCursor, required this.hasMore});
  final DateTime day;
  final List<MangaUpcomingEntry> items;
  final MangaUpcomingCursor? nextCursor;
  final bool hasMore;
}

final class MangaPluginPackage {
  const MangaPluginPackage({
    required this.manifest,
    required this.script,
    required this.license,
    required this.sha256,
    required this.bytes,
    this.iconBytes,
    this.iconExtension,
  });
  final MangaPluginManifest manifest;
  final String script;
  final String license;
  final String sha256;
  final Uint8List bytes;
  final Uint8List? iconBytes;
  final String? iconExtension;
}

enum MangaPluginPreferenceType { toggle, choice, text }

enum MangaPluginFilterType { select, toggle, sort, text }

enum MangaPluginCapability {
  popular,
  latest,
  search,
  filters,
  details,
  chapters,
  pages,
  resolveImage,
  resolveLink,
}

final class MangaPluginPreferenceDef {
  static const maxTextLength = 2048;

  const MangaPluginPreferenceDef({
    required this.id,
    required this.label,
    required this.type,
    this.sensitive = false,
    this.defaultValue = '',
    this.options = const [],
    this.optionLabels = const {},
    this.hint = '',
  });
  final String id;
  final String label;
  final MangaPluginPreferenceType type;
  final bool sensitive;
  final String defaultValue;
  final List<String> options;
  final Map<String, String> optionLabels;
  final String hint;

  String labelOf(String option) => optionLabels[option] ?? option;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'type': type.name,
    if (sensitive) 'sensitive': true,
    'defaultValue': defaultValue,
    if (options.isNotEmpty) 'options': options,
    if (optionLabels.isNotEmpty) 'optionLabels': optionLabels,
    if (hint.isNotEmpty) 'hint': hint,
  };

  bool accepts(String value) => switch (type) {
    MangaPluginPreferenceType.toggle => value == 'true' || value == 'false',
    MangaPluginPreferenceType.choice => options.contains(value),
    MangaPluginPreferenceType.text => value.length <= maxTextLength && !_unsafe.hasMatch(value),
  };
}

final class MangaPluginFilterDef {
  static const maxTextLength = 512;

  const MangaPluginFilterDef({
    required this.id,
    required this.label,
    required this.type,
    this.options = const [],
    this.optionLabels = const {},
    this.hint = '',
  });
  final String id;
  final String label;
  final MangaPluginFilterType type;
  final List<String> options;
  final Map<String, String> optionLabels;
  final String hint;

  String labelOf(String option) => optionLabels[option] ?? option;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'type': type.name,
    if (options.isNotEmpty) 'options': options,
    if (optionLabels.isNotEmpty) 'optionLabels': optionLabels,
    if (hint.isNotEmpty) 'hint': hint,
  };

  /// 仅动态筛选传入清单定义，允许省略 label。显式提供的字段须完整通过校验。
  static List<MangaPluginFilterDef> parseList(Object? raw, {List<MangaPluginFilterDef>? fallback}) {
    final filters = <MangaPluginFilterDef>[];
    final ids = <String>{};
    for (final value in _list(raw, 16)) {
      final item = _object(value);
      final id = _unique(item['id'], ids, _field);
      final type = _enum(MangaPluginFilterType.values, item['type']);
      final options = _options(item, type == MangaPluginFilterType.select || type == MangaPluginFilterType.sort);
      filters.add(
        MangaPluginFilterDef(
          id: id,
          label: fallback != null && !item.containsKey('label')
              ? fallback.where((field) => field.id == id).firstOrNull?.label ?? id
              : _text(item['label'], 64),
          type: type,
          options: options,
          optionLabels: _optionLabels(item, options),
          hint: _optionalText(item, 'hint', 160),
        ),
      );
    }
    return List.unmodifiable(filters);
  }

  bool accepts(String value) => switch (type) {
    MangaPluginFilterType.toggle => value == 'true' || value == 'false',
    MangaPluginFilterType.select || MangaPluginFilterType.sort => options.contains(value),
    MangaPluginFilterType.text => value.length <= maxTextLength && !_unsafe.hasMatch(value),
  };
}

enum MangaPluginRouteKind { api, site, reader, image, other }

enum MangaPluginProbeFormat { jsonItems }

final class MangaPluginRouteOptionDef {
  const MangaPluginRouteOptionDef({
    required this.value,
    this.probeUri,
    this.method = 'GET',
    this.headers = const {},
    this.purpose = 'metadata',
    this.expectedStatuses = const {},
    this.responseFormat,
  });

  final String value;

  /// 仅旧扩展推导出的手动切换项可为空。显式声明必须有受授权的探测地址。
  final Uri? probeUri;
  final String method;
  final Map<String, String> headers;
  final String purpose;

  /// 空集接受任意 2xx/3xx。图床授权路径可另接受 404，仅代表边缘可达。
  final Set<int> expectedStatuses;

  /// 只有声明了成功正文格式的元数据 GET 才能参与推荐，缺省只检查连通性。
  final MangaPluginProbeFormat? responseFormat;

  Map<String, Object?> toJson() => {
    'value': value,
    'probeUri': ?probeUri?.toString(),
    if (method != 'GET') 'method': method,
    if (headers.isNotEmpty) 'headers': headers,
    'purpose': purpose,
    if (expectedStatuses.isNotEmpty) 'expectedStatuses': expectedStatuses.toList(),
    'responseFormat': ?responseFormat?.name,
  };
}

final class MangaPluginRouteGroupDef {
  const MangaPluginRouteGroupDef({
    required this.prefId,
    required this.label,
    required this.kind,
    required this.options,
  });

  final String prefId;
  final String label;
  final MangaPluginRouteKind kind;
  final List<MangaPluginRouteOptionDef> options;

  // 老清单将封面和正文都标为 image，按明确的封面选项识别，避免刷新无关图片。
  bool get isCover => prefId.toLowerCase().startsWith('cover') || label.contains('封面') ||
      kind == MangaPluginRouteKind.image && label.contains('图床') && !label.contains('正文');

  Map<String, Object?> toJson() => {
    'prefId': prefId,
    'label': label,
    'kind': kind.name,
    'options': [for (final option in options) option.toJson()],
  };
}

final class MangaPluginSourceDef {
  MangaPluginSourceDef({
    required this.pluginId,
    required this.stableId,
    this.verifiedPluginHub = false,
    required this.name,
    required this.language,
    required this.rating,
    required this.capabilities,
    this.filters = const [],
    this.preferences = const [],
    this.routes = const [],
    this.updateStrategy = UpdateStrategy.alwaysUpdate,
  });

  final String pluginId;
  final String stableId;
  final bool verifiedPluginHub;
  bool get allowsCoverRelay => verifiedPluginHub && _publicCoverPlugins.contains(pluginId);
  final String name;
  final String language;
  final ContentRating rating;
  final Set<MangaPluginCapability> capabilities;
  final List<MangaPluginFilterDef> filters;
  final List<MangaPluginPreferenceDef> preferences;
  final List<MangaPluginRouteGroupDef> routes;
  final UpdateStrategy updateStrategy;
  late final MihonSourceId sourceId = MihonSourceId.computeDefaultId(
    'superxd.js.$pluginId.$stableId',
    'all',
    1,
  );
  String get instanceId => 'js_${sourceId.decimal}';

  Map<String, Object?> toJson() => {
    'stableId': stableId,
    'name': name,
    'language': language,
    'rating': rating.name,
    'capabilities': [for (final cap in capabilities) cap.name],
    if (filters.isNotEmpty) 'filters': [for (final field in filters) field.toJson()],
    if (preferences.isNotEmpty) 'preferences': [for (final field in preferences) field.toJson()],
    if (routes.isNotEmpty) 'routes': [for (final group in routes) group.toJson()],
    if (updateStrategy != UpdateStrategy.alwaysUpdate) 'updateStrategy': updateStrategy.name,
  };
}

// [人工决策-2026-12-24 17:20:00] 漫画扩展按 SPDX 标识和表达式语法读取，不依赖教务许可白名单。
final _spdxId = RegExp(r'^(?:DocumentRef-[a-zA-Z0-9.-]+:LicenseRef-)?[a-zA-Z0-9][a-zA-Z0-9.-]*\+?$');

String _license(Object? raw) {
  final text = _text(raw, 512);
  var depth = 0;
  var operand = true, exception = false, canAddException = false;
  for (final token in text.replaceAll('(', ' ( ').replaceAll(')', ' ) ').split(' ')) {
    if (token.isEmpty) continue;
    if (operand) {
      if (token == '(' && !exception) {
        depth++;
        continue;
      }
      if (!_spdxId.hasMatch(token) ||
          const {'AND', 'OR', 'WITH', 'UNKNOWN', 'NONE', 'NOASSERTION'}.contains(token.toUpperCase())) {
        _invalid();
      }
      operand = false;
      canAddException = !exception;
      exception = false;
    } else if (token == ')' && depth > 0) {
      depth--;
      canAddException = false;
    } else if (token == 'WITH' && canAddException) {
      operand = exception = true;
    } else if (token == 'AND' || token == 'OR') {
      operand = true;
    } else {
      _invalid();
    }
  }
  if (operand || depth != 0) _invalid();
  return text;
}

final class MangaPluginVersion implements Comparable<MangaPluginVersion> {
  const MangaPluginVersion(this.major, this.minor, this.patch, {this.pre = '', this.build = ''});
  final int major;
  final int minor;
  final int patch;
  final String pre;
  final String build;

  static final _pattern = RegExp(
    r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)'
    r'(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$',
  );
  static final _numeric = RegExp(r'^\d+$');
  static final _leadingZero = RegExp(r'(?:^|\.)0\d+(?:\.|$)');

  factory MangaPluginVersion.parse(Object? input) {
    final parts = _pattern.firstMatch(_text(input, 96)) ?? _invalid();
    final pre = parts[4] ?? '';
    if (_leadingZero.hasMatch(pre)) _invalid();
    int number(int index) => int.tryParse(parts[index]!) ?? _invalid();
    return MangaPluginVersion(number(1), number(2), number(3), pre: pre, build: parts[5] ?? '');
  }

  @override
  int compareTo(MangaPluginVersion other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);
    if (pre == other.pre) return 0;
    if (pre.isEmpty || other.pre.isEmpty) return pre.isEmpty ? 1 : -1;
    final right = other.pre.split('.');
    final left = pre.split('.');
    for (var index = 0; index < left.length && index < right.length; index++) {
      final a = left[index];
      final b = right[index];
      if (a == b) continue;
      final numeric = _numeric.hasMatch(a);
      if (numeric != _numeric.hasMatch(b)) return numeric ? -1 : 1;
      if (numeric && a.length != b.length) return a.length.compareTo(b.length);
      return a.compareTo(b);
    }
    return left.length.compareTo(right.length);
  }

  @override
  String toString() => '$major.$minor.$patch${pre.isEmpty ? '' : '-$pre'}${build.isEmpty ? '' : '+$build'}';

  @override
  int get hashCode => Object.hash(major, minor, patch, pre, build);

  @override
  bool operator ==(Object other) =>
      other is MangaPluginVersion && build == other.build && compareTo(other) == 0;
}

/// 路径只按完整的段授权。服务器解码后可能改变分段或穿越目录的转义一律拒绝。
final class MangaPluginNetworkRule {
  const MangaPluginNetworkRule({
    required this.origin,
    required this.pathPrefix,
    required this.methods,
    required this.purpose,
    this.includeSubdomains = false,
    this.allowedHeaders = const {},
  });
  final Uri origin;
  final String pathPrefix;
  final Set<String> methods;
  final String purpose;
  final bool includeSubdomains;
  final Set<String> allowedHeaders;

  Map<String, Object?> toJson() => {
    'origin': origin.origin,
    'pathPrefix': pathPrefix,
    'methods': methods.toList(),
    'purpose': purpose,
    if (includeSubdomains) 'includeSubdomains': true,
    if (allowedHeaders.isNotEmpty) 'allowedHeaders': allowedHeaders.toList(),
  };

  bool _matches(String path) =>
      path == pathPrefix || path.startsWith(pathPrefix.endsWith('/') ? pathPrefix : '$pathPrefix/');

  bool allowsOrigin(Uri uri) =>
      uri.scheme == origin.scheme &&
      uri.hasAuthority &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      (includeSubdomains
          ? uri.port == origin.port && validMangaDnsHost(uri.host) &&
              (uri.host == origin.host || uri.host.endsWith('.${origin.host}'))
          : uri.origin == origin.origin);

  // [人工决策-2026-12-24 17:20:00] 图片 CDN 可声明 HTTP。已有 HTTPS 授权只允许
  // 重定向时切换到同一主机范围的默认 HTTP 端口，路径、用途和方法授权保持不变。
  bool allows(Uri uri, String method, String purpose, {bool imageRedirect = false}) {
    if (purpose != this.purpose || !methods.contains(method)) return false;
    var target = uri.removeFragment();
    if (imageRedirect && purpose == 'image' && uri.isScheme('http') && !uri.hasPort &&
        origin.isScheme('https') && !origin.hasPort) {
      target = target.replace(scheme: 'https');
    }
    return allowsOrigin(target) && _matches(uri.path.isEmpty ? '/' : uri.path) && !_unsafePath.hasMatch(uri.path);
  }
}

final class MangaPluginPacingRule {
  // [人工决策-2026-12-24 17:20:00] 未声明限频时采用每秒 16 次，仍尊重扩展的明确配置。
  static const defaultRequests = 16;
  const MangaPluginPacingRule({this.requests = defaultRequests, this.window = const Duration(seconds: 1)});
  final int requests;
  final Duration window;
}

const _publicCoverPlugins = {'community.zh.manhuazhijia', 'community.zh.komiic', 'community.zh.baozimanhua'};

final class MangaPluginManifest {
  MangaPluginManifest._({
    required this.id,
    this.verifiedPluginHubDigest,
    required this.name,
    required this.version,
    required this.minAppBuild,
    required this.license,
    required this.network,
    required this.pacing,
    required List<Object?> rawSources,
  }) {
    final seen = <String>{};
    sources = List.unmodifiable([for (final raw in rawSources) _source(this, _object(raw), seen)]);
  }

  // 只从宿主已验证的安装记录取得，脚本清单不能声明或导出此资格。
  final String? verifiedPluginHubDigest;
  bool get verifiedPluginHub => verifiedPluginHubDigest != null;
  final String id;
  final String name;
  final MangaPluginVersion version;
  int get apiVersion => 1;
  final int minAppBuild;
  final String license;
  final List<MangaPluginNetworkRule> network;
  final MangaPluginPacingRule pacing;
  late final List<MangaPluginSourceDef> sources;
  late final MangaPluginScope scope = MangaPluginScope._(this);

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'version': version.toString(),
    'apiVersion': apiVersion,
    'minAppBuild': minAppBuild,
    'license': license,
    'network': [for (final rule in network) rule.toJson()],
    'pacing': {'requests': pacing.requests, 'windowMs': pacing.window.inMilliseconds},
    'sources': [for (final source in sources) source.toJson()],
  };

  static const maxRequestHeaders = 20;
  static const _headers = {'accept', 'accept-language', 'content-type', 'user-agent', 'x-requested-with'};
  static final _unsafeRef = RegExp(r'[\s\\]');

  Set<String> allowedHeadersFor(Uri uri, String method, String purpose) => {
    for (final rule in network)
      if (rule.allowedHeaders.isNotEmpty && rule.allows(uri, method, purpose)) ...rule.allowedHeaders,
  };

  /// 请求、页和封面共用。额外请求头逐跳按规则授权，来源头始终只能指回清单中的源。
  Map<String, String> validateHeaders(
    Object? raw, {
    required bool allowReferer,
    Set<String> extraHeaders = const {},
  }) {
    if (raw == null) return const {};
    const invalid = MangaRemoteException('扩展请求头超出授权', code: MangaErrorCode.restricted);
    if (raw is! Map<String, Object?> || raw.length > maxRequestHeaders) throw invalid;
    final result = <String, String>{};
    for (final entry in raw.entries) {
      final value = entry.value;
      if (!_headerName.hasMatch(entry.key) || value is! String || value.length > 1024 || _unsafe.hasMatch(value)) {
        throw invalid;
      }
      final key = entry.key.toLowerCase();
      if (result.containsKey(key)) throw invalid;
      if (key == 'referer' || key == 'origin') {
        if (!allowReferer || !validMangaHttpAuthority(value) || _unsafeRef.hasMatch(value)) throw invalid;
        final uri = Uri.tryParse(value);
        if (uri == null || !network.any((rule) => rule.allowsOrigin(uri))) throw invalid;
      } else if (!_headers.contains(key) && (!extraHeaders.contains(key) || _forbiddenHeader(key))) {
        throw invalid;
      }
      result[key] = value;
    }
    return Map.unmodifiable(result);
  }

  /// 探测只用静态公开请求头。HEAD 借用同地址、同用途的 GET 授权。
  Map<String, String> validateRouteHeaders(Uri uri, String method, String purpose, Object? headers) {
    const invalid = MangaRemoteException('线路测速超出授权', code: MangaErrorCode.restricted);
    if ((method != 'GET' && method != 'HEAD') ||
        uri.host.endsWith('.lan') ||
        !network.any((rule) => rule.allows(uri, 'GET', purpose))) {
      throw invalid;
    }
    try {
      if (uri.queryParameters.keys.any((key) => _credentialField.hasMatch(key) || _overrideMethod(key))) throw invalid;
    } on FormatException {
      throw invalid;
    }
    final result = validateHeaders(
      headers,
      allowReferer: true,
      extraHeaders: allowedHeadersFor(uri, 'GET', purpose),
    );
    for (final entry in result.entries) {
      if (_credentialField.hasMatch(entry.key) || _overrideMethod(entry.key) ||
          (entry.key == 'referer' || entry.key == 'origin') && entry.value.contains('?')) {
        throw invalid;
      }
    }
    return result;
  }

  /// pages 兼容纯地址和逐页声明。脚本给出的原始地址与 resolveImage 结果都要通过同一权限检查。
  Uri imageUri(Object? value) {
    if (value is! String || value.length > 8192) {
      throw const MangaRemoteException('扩展返回的图片地址无效', code: MangaErrorCode.corrupt);
    }
    final uri = Uri.tryParse(value);
    if (uri == null || !validMangaHttpAuthority(value) || !network.any((rule) => rule.allows(uri, 'GET', 'image'))) {
      throw const MangaRemoteException('图片地址超出扩展授权', code: MangaErrorCode.restricted);
    }
    return uri;
  }

  // 只接纳已确认的公开封面路径。图片权限本身也可能涵盖正文或需要会话的地址。
  bool allowsPublicCover(String instanceId, Uri uri) {
    if (!verifiedPluginHub || uri.scheme != 'https' || uri.hasPort ||
        uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty ||
        !sources.any((s) => s.instanceId == instanceId && s.allowsCoverRelay) ||
        !network.any((rule) => rule.allows(uri, 'GET', 'image'))) {
      return false;
    }
    return switch ((id, uri.host)) {
      ('community.zh.komiic', 'public.komiic.cc' || 'public.komiic.com') =>
        RegExp(r'^/comics/[\w-]{1,128}/cover\.(?:jpe?g|png|webp)$').hasMatch(uri.path),
      ('community.zh.manhuazhijia', 'lain.bgm.tv') =>
        RegExp(r'^/pic/cover/(?:[\w-]+/)*[\w-]+\.(?:jpe?g|png|webp)$').hasMatch(uri.path),
      ('community.zh.baozimanhua', 's1.baozicdn.com' || 's.baozicdn.com' || 's1.bzcdn.net') =>
        RegExp(r'^/(?:baozimhapp/)?cover/[\w-]+\.(?:jpe?g|png|webp)$').hasMatch(uri.path),
      _ => false,
    };
  }

  MangaRemoteCoverRef? decodeCover(Object? value) => _imageRef(value, cover: true);

  MangaRemoteCoverRef? _imageRef(Object? value, {bool cover = false}) {
    if (value == null) return null;
    final digest = cover ? verifiedPluginHubDigest : null;
    if (value is String) return MangaRemoteCoverRef(uri: imageUri(value), verifiedPluginHubDigest: digest);
    if (value is! Map<String, Object?> || value.containsKey('uri') == value.containsKey('url')) {
      throw const MangaRemoteException('扩展返回的图片引用无效', code: MangaErrorCode.corrupt);
    }
    final uri = imageUri(value['url'] ?? value['uri']);
    Map<String, String> headersFor(Uri target) => validateHeaders(
      value['headers'],
      allowReferer: true,
      extraHeaders: allowedHeadersFor(target, 'GET', 'image'),
    );
    final headers = headersFor(uri);
    final MangaImageDecryptSpec? decrypt;
    try {
      decrypt = value.containsKey('decrypt') ? MangaImageDecryptSpec.fromJson(value['decrypt']) : null;
    } on FormatException {
      throw const MangaRemoteException('扩展返回的图片引用无效', code: MangaErrorCode.corrupt);
    }
    final alternatives = <MangaRemoteCoverRef>[];
    if (cover && value.containsKey('alternates')) {
      final raw = value['alternates'];
      const invalid = MangaRemoteException('扩展返回的备用封面无效', code: MangaErrorCode.corrupt);
      if (raw is! List || raw.length > 2) throw invalid;
      for (final address in raw) {
        final alternate = imageUri(address);
        if (alternate.scheme != 'https') throw invalid;
        alternatives.add(MangaRemoteCoverRef(
          uri: alternate, headers: headersFor(alternate), decrypt: decrypt, verifiedPluginHubDigest: digest,
        ));
      }
    }
    return MangaRemoteCoverRef(uri: uri, headers: headers, decrypt: decrypt,
        alternates: List.unmodifiable(alternatives), verifiedPluginHubDigest: digest);
  }

  MangaRemotePageItem decodePage(Object? value, {MangaPageOwner? owner}) {
    try {
      final ref = _imageRef(value) ?? _invalid();
      final data = value is Map<String, Object?> ? value : const <String, Object?>{};
      owner?.check(ref.uri, data);
      return MangaRemotePageItem(
        uri: ref.uri,
        owner: owner,
        headers: ref.headers,
        decrypt: ref.decrypt,
        descramble: data.containsKey('descramble') ? MangaImageDescrambleSpec.fromJson(data['descramble']) : null,
      );
    } on FormatException {
      throw const MangaRemoteException('扩展返回的漫画页无效', code: MangaErrorCode.corrupt);
    }
  }

  factory MangaPluginManifest.decode(Object? input, {int? appBuild, String? verifiedPluginHubDigest}) {
    final data = _payload(input, 64 << 10);
    final id = _pluginId(data['id']);
    final build = _integer(data['minAppBuild'] ?? 0);
    if (_integer(data['apiVersion']) != 1 || appBuild != null && build > appBuild) {
      _invalid();
    }
    final pacing = _object(data['pacing'] ?? const <String, Object?>{});
    return MangaPluginManifest._(
      id: id,
      verifiedPluginHubDigest: verifiedPluginHubDigest,
      name: _text(data['name'], 80),
      version: MangaPluginVersion.parse(data['version']),
      minAppBuild: build,
      license: _license(data['license']),
      network: List.unmodifiable([for (final value in _list(data['network'], 32)) _network(value)]),
      pacing: MangaPluginPacingRule(
        requests: _integer(pacing['requests'] ?? MangaPluginPacingRule.defaultRequests, min: 1, max: 100),
        window: Duration(milliseconds: _integer(pacing['windowMs'] ?? 1000, min: 100, max: 600000)),
      ),
      rawSources: _list(data['sources'], 20, min: 1),
    );
  }
}

/// 用结构化规则判断路径收窄与权限扩大，界面只展示这次新增的权限。
final class MangaPluginScope {
  MangaPluginScope._(this._manifest, [MangaPluginManifest? approved]) {
    final extra = <String>{};
    for (final rule in _manifest.network) {
      for (final method in rule.methods) {
        if (approved != null &&
            approved.network.any(
              (old) =>
                  old.origin.origin == rule.origin.origin &&
                  (old.includeSubdomains || !rule.includeSubdomains) &&
                  old.methods.contains(method) &&
                  old.purpose == rule.purpose &&
                  old._matches(rule.pathPrefix) &&
                  old.allowedHeaders.containsAll(rule.allowedHeaders),
            )) {
          continue;
        }
        final usage = rule.purpose == 'image' ? '图片' : '目录';
        final origin = rule.includeSubdomains ? '${rule.origin.scheme}://*.${rule.origin.authority}' : rule.origin.origin;
        final target = '$usage $method $origin${rule.pathPrefix}';
        final headers = rule.allowedHeaders.toList()..sort();
        extra.add(headers.isEmpty ? target : '$target 请求头 ${headers.join(', ')}');
      }
    }
    final rate = _manifest.pacing;
    if (approved == null ||
        rate.requests > approved.pacing.requests ||
        rate.window < approved.pacing.window) {
      extra.add('每 ${rate.window.inMilliseconds} 毫秒 ${rate.requests} 次请求');
    }
    for (final source in _manifest.sources) {
      final old = approved?.sources.where((s) => s.stableId == source.stableId).firstOrNull;
      final id = source.stableId;
      if (old == null || source.rating.index > old.rating.index) extra.add('$id 分级 ${source.rating.name}');
      if (old?.updateStrategy == UpdateStrategy.onlyFetchOnce &&
          source.updateStrategy == UpdateStrategy.alwaysUpdate) {
        extra.add('$id 允许重复更新');
      }
      for (final cap in source.capabilities) {
        if (old?.capabilities.contains(cap) != true) extra.add('$id ${cap.name}');
      }
      for (final pref in source.preferences) {
        if (old?.preferences.any((p) => p.id == pref.id && p.sensitive == pref.sensitive) != true) {
          extra.add('$id ${pref.sensitive ? "敏感偏好" : "偏好"} ${pref.id}');
        }
      }
    }
    entries = Set.unmodifiable(extra);
  }

  final MangaPluginManifest _manifest;
  late final Set<String> entries;
  bool get isEmpty => entries.isEmpty;
  bool get isNotEmpty => entries.isNotEmpty;
  MangaPluginScope difference(MangaPluginScope approved) => MangaPluginScope._(_manifest, approved._manifest);
}

final class MangaCatalogPlugin {
  const MangaCatalogPlugin({
    required this.id,
    required this.name,
    required this.version,
    required this.url,
    required this.sha256,
    required this.size,
    this.iconUrl,
    this.iconSha256,
    this.withdrawn = false,
    this.minAppBuild = 0,
    this.apiVersion = 1,
    this.languages = const [],
    this.summary = '',
    this.changelog = '',
  });
  final String id;
  final String name;
  final MangaPluginVersion version;
  final Uri url;
  final String sha256;
  final int size;
  final Uri? iconUrl;
  final String? iconSha256;
  final bool withdrawn;
  final int minAppBuild;
  final int apiVersion;
  final List<String> languages;
  final String summary;
  final String changelog;

  bool supportsAppBuild(int appBuild) => apiVersion == 1 && minAppBuild <= appBuild;

  /// 打包、签发和客户端读取共用同一校验。空字段不参与签发。
  static Map<String, String> parseMetadata(Map<String, Object?> row) {
    final summary = _optionalText(row, 'summary', 160);
    final changelog = _optionalText(row, 'changelog', 1200, multiline: true);
    return {
      if (summary.isNotEmpty) 'summary': summary,
      if (changelog.isNotEmpty) 'changelog': changelog,
    };
  }
}

final class MangaExtensionCatalog {
  MangaExtensionCatalog._(this.version, this.publishedAt, this.expiresAt, this.plugins, this.current, {
    this.name,
    this.website,
  });
  final String? name;
  final Uri? website;
  final int version;
  final DateTime publishedAt;
  final DateTime? expiresAt;
  final List<MangaCatalogPlugin> plugins;
  final Map<String, MangaCatalogPlugin> current;

  bool withdrawn(String id, MangaPluginVersion version) =>
      plugins.any((p) => p.id == id && p.withdrawn && p.version.compareTo(version) == 0);

  factory MangaExtensionCatalog.decode(Object? input) {
    final data = _payload(input, 1 << 20);
    if (_integer(data['format']) != 1) _invalid();
    final published = _time(data['publishedAt']);
    final expiry = data['expiresAt'] == null ? null : _time(data['expiresAt']);
    if (expiry != null && !expiry.isAfter(published)) _invalid();
    final seen = <String>{};
    final plugins = <MangaCatalogPlugin>[];
    final current = <String, MangaCatalogPlugin>{};
    for (final raw in _list(data['plugins'], 200)) {
      final row = _object(raw);
      final id = _pluginId(row['id']);
      final version = MangaPluginVersion.parse(row['version']);
      if (id.startsWith('superxd.builtin.') || !seen.add('$id:$version')) _invalid();
      final url = _publicUri(row['url']);
      final iconUrl = row['iconUrl'] == null ? null : _publicUri(row['iconUrl']);
      if (iconUrl == null) {
        if (row['iconSha256'] != null) _invalid();
      } else if (iconUrl.origin != url.origin) {
        _invalid();
      }
      final metadata = MangaCatalogPlugin.parseMetadata(row);
      final item = MangaCatalogPlugin(
        id: id,
        name: _text(row['name'] ?? id, 80),
        version: version,
        url: url,
        sha256: _catalogHash(row['sha256']),
        iconUrl: iconUrl,
        iconSha256: row['iconSha256'] == null ? null : _catalogHash(row['iconSha256']),
        size: _integer(row['size'], min: 1, max: 1 << 20),
        withdrawn: _flag(row, 'withdrawn'),
        minAppBuild: _integer(row['minAppBuild'] ?? 0),
        apiVersion: _integer(row['apiVersion'] ?? 1, min: 1),
        languages: row.containsKey('languages') ? _catalogLanguages(row['languages']) : const [],
        summary: metadata['summary'] ?? '',
        changelog: metadata['changelog'] ?? '',
      );
      if (!item.withdrawn) {
        if (current.containsKey(id)) _invalid();
        current[id] = item;
      }
      plugins.add(item);
    }
    return MangaExtensionCatalog._(
      _integer(data['version'], min: 1, max: 0x1fffffffffffff),
      published,
      expiry,
      List.unmodifiable(plugins),
      Map.unmodifiable(current),
      name: data['name'] == null ? null : _text(data['name'], 80),
      website: data['website'] == null ? null : _publicUri(data['website']),
    );
  }
}

final _unsafe = RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]');
final _unsafeDisplay = RegExp(r'[\x80-\x9f\u2028\u2029]|</?[a-zA-Z][^<>]*>|<!--');
final _unsafePath = RegExp(
  r'%(?:0[\da-f]|1[\da-f]|25|2e|2f|3b|5c|7f)|(?:^|/)\.{1,2}(?:[;/]|$)|\\',
  caseSensitive: false,
);
final _package = RegExp(r'^[a-z][a-z0-9_-]*(?:\.[a-z][a-z0-9_-]*)+$');
final _stable = RegExp(r'^[a-z][a-z0-9_-]*$');
final _field = RegExp(r'^[a-zA-Z][a-zA-Z0-9_-]*$');
final _languageTag = RegExp(r'^[a-z]+(?:-[a-z0-9]+)*$');

Never _invalid() => throw const FormatException('漫画扩展清单或目录无效');

Map<String, Object?> _object(Object? value) => value is Map<String, Object?> ? value : _invalid();

Map<String, Object?> _payload(Object? data, int max) {
  try {
    if (data is List<int>) {
      if (data.length > max) _invalid();
      data = utf8.decode(data);
    }
    if (data is String) {
      if (data.length > max || utf8.encode(data).length > max) _invalid();
      data = jsonDecode(data);
    }
    return _object(data);
  } on FormatException {
    _invalid();
  }
}

List<Object?> _list(Object? data, int max, {int min = 0}) {
  if (data is! List<Object?> || data.length < min || data.length > max) _invalid();
  return data;
}

int _integer(Object? value, {int min = 0, int max = 0x7fffffff}) =>
    value is int && value >= min && value <= max ? value : _invalid();

bool _flag(Map<String, Object?> item, String key) {
  if (!item.containsKey(key)) return false;
  final value = item[key];
  return value is bool ? value : _invalid();
}

String _text(Object? input, int max) =>
    input is String &&
        input.isNotEmpty &&
        input.length <= max &&
        !_unsafe.hasMatch(input) &&
        input.trim() == input
    ? input
    : _invalid();

String _displayText(Object? value, int max, {bool multiline = false}) {
  if (value is! String || value.length > max || _unsafeDisplay.hasMatch(value)) _invalid();
  if (!multiline) return _text(value, max);
  if (_unsafe.hasMatch(value.replaceAll(RegExp(r'\r?\n'), ''))) _invalid();
  return value;
}

String _optionalText(Map<String, Object?> item, String key, int max, {bool multiline = false}) {
  if (!item.containsKey(key) || item[key] == '') return '';
  return _displayText(item[key], max, multiline: multiline);
}

String _pluginId(Object? data) {
  final id = _text(data, 80);
  return _package.hasMatch(id) ? id : _invalid();
}

String _catalogHash(Object? data) {
  final hash = _text(data, 64);
  return RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ? hash : _invalid();
}

List<String> _catalogLanguages(Object? data) {
  final tags = <String>{};
  for (final item in _list(data, 16)) {
    final tag = _text(item, 24).toLowerCase();
    if (!_languageTag.hasMatch(tag)) _invalid();
    tags.add(tag);
  }
  return List.unmodifiable(tags);
}

String _unique(Object? value, Set<String> seen, RegExp pattern) {
  final id = _text(value, 48);
  if (!pattern.hasMatch(id) || !seen.add(id)) _invalid();
  return id;
}

DateTime _time(Object? value) {
  final input = _text(value, 40);
  final date = DateTime.tryParse(input);
  if (date == null ||
      !RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z$').hasMatch(input) ||
      !input.startsWith(date.toIso8601String().substring(0, 19))) {
    _invalid();
  }
  return date;
}

Uri _publicUri(Object? value, {bool image = false}) {
  final input = _text(value, 2048);
  checkPluginHubRawUrl(input);
  try {
    final uri = parseMangaRemoteOrigin(
      input, allowPrivateNetwork: false, preserveDirectory: true, allowPublicHttpImage: image,
    );
    if (isMangaLoopbackHost(uri.host) || _unsafePath.hasMatch(input)) {
      _invalid();
    }
    return uri;
  } on MangaRemoteException {
    _invalid();
  }
}

// [人工决策-2026-12-24 17:20:00] 二级公共后缀之下的注册域可通配。共享托管平台仍需再限定租户与图源。
const _publicSuffixes = {
  'co.uk', 'org.uk', 'ac.uk', 'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn', 'com.hk',
  'com.tw', 'org.tw', 'edu.tw', 'co.jp', 'ne.jp', 'or.jp', 'ac.jp', 'go.jp', 'co.kr', 'or.kr',
  'com.au', 'com.br', 'com.sg',
};
const _sharedSuffixes = {
  'github.io', 'githubusercontent.com', 'pages.dev', 'workers.dev',
  'vercel.app', 'netlify.app', 'herokuapp.com', 'appspot.com', 'cloudfront.net', 'amazonaws.com',
  'azurewebsites.net', 'r2.dev', 's3.amazonaws.com',
};

bool _wildcardHost(String host) {
  if (!validMangaDnsHost(host)) return false;
  final dot = host.indexOf('.');
  return dot != -1 && !_publicSuffixes.contains(host) &&
      !_sharedSuffixes.contains(host) && !_sharedSuffixes.contains(host.substring(dot + 1));
}

final _headerName = RegExp(r'^[a-z0-9][a-z0-9-]{0,47}$', caseSensitive: false);
final _credentialField = RegExp(
  r'authorization|cookie|password|token|secret|session|(?:^|[-_])(?:auth|pwd|(?:api[-_]?)?key|signature)(?:$|[-_])',
  caseSensitive: false,
);

bool _overrideMethod(String key) => const {
  '_method', 'x-http-method-override', 'x-http-method', 'x-method-override', 'x-original-url', 'x-rewrite-url',
}.contains(key.toLowerCase());

// [人工决策-2026-12-24 17:20:00] 可显式声明 referer 和 origin，值仍由 validateHeaders 核对来源。
bool _forbiddenHeader(String name) =>
    name.startsWith('proxy-') ||
    name.startsWith('x-forwarded-') ||
    const {
      'host', 'cookie', 'set-cookie', 'connection', 'keep-alive', 'te', 'trailer', 'transfer-encoding',
      'upgrade', 'content-length', 'expect', 'forwarded', 'via', 'accept-encoding',
    }.contains(name);

MangaPluginNetworkRule _network(Object? raw) {
  final rule = _object(raw);
  final purpose = _text(rule['purpose'], 8);
  final origin = _publicUri(rule['origin'], image: purpose == 'image');
  final includeSubdomains = _flag(rule, 'includeSubdomains');
  // parseMangaRemoteOrigin 会移除末尾的点。通配授权还要校验原始主机。
  if (includeSubdomains && !_wildcardHost(Uri.parse(rule['origin'] as String).host)) _invalid();
  final path = _text(rule['pathPrefix'], 512);
  final methods = {for (final m in _list(rule['methods'], 2, min: 1)) _text(m, 4)};
  final allowedHeaders = <String>{};
  if (rule.containsKey('allowedHeaders')) {
    for (final raw in _list(rule['allowedHeaders'], 16)) {
      final name = _unique(raw, allowedHeaders, _headerName);
      if (name != name.toLowerCase() || _forbiddenHeader(name)) _invalid();
    }
  }
  if (origin.path.isNotEmpty && origin.path != '/' ||
      !path.startsWith('/') ||
      path.contains('//') ||
      _unsafePath.hasMatch(path) ||
      Uri(path: path).path != path ||
      !const {'metadata', 'image'}.contains(purpose) ||
      !const {'GET', 'POST'}.containsAll(methods)) {
    _invalid();
  }
  return MangaPluginNetworkRule(
    origin: Uri.parse(origin.origin),
    includeSubdomains: includeSubdomains,
    pathPrefix: path,
    methods: Set.unmodifiable(methods),
    purpose: purpose,
    allowedHeaders: Set.unmodifiable(allowedHeaders),
  );
}

T _enum<T extends Enum>(List<T> values, Object? input) {
  for (final value in values) {
    if (value.name == input) return value;
  }
  _invalid();
}

List<String> _options(Map<String, Object?> value, bool hasOptions) {
  final list = _list(value['options'] ?? const <Object?>[], hasOptions ? 40 : 0, min: hasOptions ? 1 : 0);
  final options = {for (final item in list) _text(item, 80)};
  if (options.length != list.length) _invalid();
  return List.unmodifiable(options);
}

Map<String, String> _optionLabels(Map<String, Object?> item, List<String> options) {
  if (!item.containsKey('optionLabels')) return const {};
  final labels = _object(item['optionLabels']);
  if (labels.length > options.length || !labels.keys.every(options.contains)) _invalid();
  return Map.unmodifiable({for (final entry in labels.entries) entry.key: _displayText(entry.value, 64)});
}

MangaPluginSourceDef _source(MangaPluginManifest manifest, Map<String, Object?> row, Set<String> seen) {
  final preferences = <MangaPluginPreferenceDef>[];
  final preferenceIds = <String>{};
  for (final raw in _list(row['preferences'] ?? const <Object?>[], 16)) {
    final item = _object(raw);
    final type = _enum(MangaPluginPreferenceType.values, item['type']);
    final options = _options(item, type == MangaPluginPreferenceType.choice);
    final value =
        item['defaultValue'] ??
        switch (type) {
          MangaPluginPreferenceType.choice => options.first,
          MangaPluginPreferenceType.toggle => 'false',
          MangaPluginPreferenceType.text => '',
        };
    final pref = MangaPluginPreferenceDef(
      id: _unique(item['id'], preferenceIds, _field),
      label: _text(item['label'], 64),
      type: type,
      options: options,
      optionLabels: _optionLabels(item, options),
      hint: _optionalText(item, 'hint', 160),
      defaultValue: value is String ? value : _invalid(),
      sensitive: _flag(item, 'sensitive'),
    );
    if (!pref.accepts(pref.defaultValue)) _invalid();
    preferences.add(pref);
  }
  final stableId = _unique(row['stableId'], seen, _stable);
  return MangaPluginSourceDef(
    pluginId: manifest.id,
    stableId: stableId,
    verifiedPluginHub: manifest.verifiedPluginHub && manifest.id == 'community.zh.$stableId',
    name: _text(row['name'], 80),
    language: _text(row['language'], 24),
    rating: _enum(ContentRating.values, row['rating']),
    capabilities: Set.unmodifiable([
      for (final item in _list(row['capabilities'], MangaPluginCapability.values.length, min: 1))
        _enum(MangaPluginCapability.values, item),
    ]),
    filters: MangaPluginFilterDef.parseList(row['filters'] ?? const <Object?>[]),
    preferences: List.unmodifiable(preferences),
    routes: row.containsKey('routes') ? _routes(manifest, preferences, row['routes']) : const [],
    updateStrategy: _enum(UpdateStrategy.values, row['updateStrategy'] ?? UpdateStrategy.alwaysUpdate.name),
  );
}

List<MangaPluginRouteGroupDef> _routes(
  MangaPluginManifest manifest,
  List<MangaPluginPreferenceDef> preferences,
  Object? raw,
) {
  final groups = <MangaPluginRouteGroupDef>[];
  final ids = <String>{};
  for (final value in _list(raw, preferences.length)) {
    final item = _object(value);
    final id = _unique(item['prefId'], ids, _field);
    final pref = preferences.where((p) => p.id == id).firstOrNull;
    if (pref == null || pref.sensitive || pref.type != MangaPluginPreferenceType.choice) _invalid();
    final kind = _enum(MangaPluginRouteKind.values, item['kind']);
    final seen = <String>{};
    final options = <MangaPluginRouteOptionDef>[];
    for (final row in _list(item['options'], pref.options.length, min: 1)) {
      final option = _object(row);
      final key = _text(option['value'], 80);
      if (!pref.accepts(key) || !seen.add(key)) _invalid();
      options.add(_routeOption(manifest, kind, key, option));
    }
    groups.add(MangaPluginRouteGroupDef(
      prefId: id,
      label: _displayText(item['label'], 64),
      kind: kind,
      options: List.unmodifiable(options),
    ));
  }
  return List.unmodifiable(groups);
}

MangaPluginRouteOptionDef _routeOption(
  MangaPluginManifest manifest,
  MangaPluginRouteKind kind,
  String value,
  Map<String, Object?> row,
) {
  final input = _text(row['probeUri'], 2048);
  final purpose = _text(row['purpose'], 8);
  // Uri 解析会折叠路径穿越，先按清单公网规则检查原始地址，再保留静态查询参数。
  final base = _publicUri(input.split('?').first, image: purpose == 'image');
  final uri = Uri.tryParse(input);
  if (uri == null || uri.hasFragment || base.host != uri.host || _unsafePath.hasMatch(input)) _invalid();
  final method = row.containsKey('method') ? _text(row['method'], 4) : 'GET';
  final Map<String, String> headers;
  try {
    headers = manifest.validateRouteHeaders(
      uri, method, purpose, row.containsKey('headers') ? _object(row['headers']) : null,
    );
  } on MangaRemoteException {
    _invalid();
  }
  final format = row.containsKey('responseFormat') ? _enum(MangaPluginProbeFormat.values, row['responseFormat']) : null;
  if (format != null && (method != 'GET' || purpose != 'metadata')) _invalid();
  final statuses = <int>{};
  if (row.containsKey('expectedStatuses')) {
    for (final raw in _list(row['expectedStatuses'], 201, min: 1)) {
      final code = _integer(raw, min: 200, max: 404);
      if (!statuses.add(code)) _invalid();
      if (code < 400) continue;
      if (code != 404 || kind != MangaPluginRouteKind.image || purpose != 'image' || uri.hasQuery ||
          !manifest.network.any((rule) => rule.allows(uri, 'GET', purpose))) {
        _invalid();
      }
    }
  }
  return MangaPluginRouteOptionDef(
    value: value,
    probeUri: uri,
    method: method,
    purpose: purpose,
    headers: headers,
    expectedStatuses: Set.unmodifiable(statuses),
    responseFormat: format,
  );
}
