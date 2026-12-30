import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_plugin_models.dart' show MangaAddRepoLink, parseMangaAddRepoLink;
import 'package:superxd/domain/manga_remote_models.dart' show MangaRemoteException, mangaHttpsOrigin, validMangaDnsHost;

// [人工决策-2026-12-23 19:05:06] D3 兼容 Kazumi JSON 与 SuperXD 签名扩展。规则格式和信任来源分开记录。
enum AnimeRuleKind { kazumiJson, sxdAnime }

enum AnimeExtensionTrust { userImported, officialSigned, thirdPartyPinned }

enum AnimeRepoRefreshStatus { refreshed, skipped, denied, invalid, failed }

/// 与已有版本冲突同属 StateError，供仓库刷新区分摘要不符和目录回退。
final class AnimePluginDigestMismatch extends StateError {
  AnimePluginDigestMismatch() : super('同版本目录或扩展摘要已改变');
}

/// 插件中心的两种仓库共用公开地址和 SHA-256 指纹格式。链接本身不授予信任。
typedef AnimeAddRepoLink = MangaAddRepoLink;

AnimeAddRepoLink? parseAnimeAddRepoLink(Uri uri) => _parsePluginLink(uri, 'anime')?.link;

Uri? mangaRepoLinkFromPluginCenter(Uri uri) => _parsePluginLink(uri, 'manga')?.mangaUri;

({MangaAddRepoLink link, Uri mangaUri})? _parsePluginLink(Uri uri, String module) {
  try {
    if (uri.scheme != 'superxd-plugins' ||
        uri.authority != 'add-repo' ||
        uri.path.isNotEmpty ||
        uri.hasFragment ||
        uri.toString().length > 4096) {
      return null;
    }
    final fields = uri.queryParametersAll;
    if (!const {'module', 'url', 'fingerprint'}.containsAll(fields.keys) ||
        fields.values.any((values) => values.length != 1) ||
        fields.length != uri.query.split('&').length ||
        fields['module']?.single != module) {
      return null;
    }
    final url = fields['url']?.single;
    final fingerprint = fields['fingerprint']?.single;
    if (url == null || fingerprint != null && !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(fingerprint)) return null;
    // 复用漫画的原始路径与公网检查。先检验参数原文，不能让 Uri 折叠目标中的上级目录。
    final mangaUri = Uri(
      scheme: 'superxd-manga',
      host: 'add-repo',
      queryParameters: {'url': url, 'fingerprint': ?fingerprint},
    );
    final link = parseMangaAddRepoLink(mangaUri);
    if (link == null || !validMangaDnsHost(link.url.host)) return null;
    return (link: link, mangaUri: mangaUri);
  } on FormatException {
    return null;
  }
}

const animeBangumiRedirect = 'superxd-anime://oauth/bangumi';

/// 保留回调原文的路径边界。有效期和一次性 state 由持有 PKCE 事务的工作区核对。
Uri? parseAnimeBangumiCallback(String raw) {
  if (raw.length > 8192 ||
      !raw.startsWith('$animeBangumiRedirect?') ||
      RegExp(r'[\x00-\x20\x7f\\#]|%(?![0-9A-Fa-f]{2})').hasMatch(raw)) {
    return null;
  }
  try {
    final uri = Uri.parse(raw);
    final fields = uri.queryParametersAll;
    if (!const {'code', 'state', 'iss'}.containsAll(fields.keys) ||
        fields.values.any((values) => values.length != 1) ||
        fields.length != uri.query.split('&').length ||
        !RegExp(r'^[\x21-\x7e]+$').hasMatch(fields['code']?.single ?? '') ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(fields['state']?.single ?? '') ||
        fields.containsKey('iss') && fields['iss']?.single != 'https://bgm.tv') {
      return null;
    }
    return uri;
  } on FormatException {
    return null;
  }
}

/// 仓库与授权来源均只记公开 HTTPS 地址，沿用领域层对本地地址和私网的限制。
Uri _publicUrl(String raw) {
  try {
    return mangaHttpsOrigin(raw);
  } on MangaRemoteException {
    throw const FormatException('动漫扩展地址无效');
  }
}

DateTime _updatedAt(String raw) {
  final time = DateTime.tryParse(raw);
  if (time == null || !time.isUtc) throw const FormatException('动漫扩展更新时间无效');
  return time;
}

final class AnimePluginRepo {
  AnimePluginRepo({
    required this.repoId,
    required this.url,
    required this.name,
    required this.updatedAt,
    this.trust = AnimeExtensionTrust.userImported,
    this.pinnedPublicKey,
    this.enabled = false,
  }) {
    _publicUrl(url.toString());
    final pin = pinnedPublicKey;
    if (trust == AnimeExtensionTrust.thirdPartyPinned
        ? pin == null || tryDecodeBase64UrlNoPad(pin, length: 32) == null
        : pin != null) {
      throw const FormatException('动漫扩展仓库公钥与信任来源不匹配');
    }
  }

  final String repoId;
  final Uri url;
  final String name;
  final DateTime updatedAt;
  final AnimeExtensionTrust trust;

  /// 第三方仓库由用户确认的 Ed25519 公钥，base64url 无填充。官方仓库使用内置公钥。
  final String? pinnedPublicKey;
  final bool enabled;

  Map<String, Object?> toJson() => {
    'repoId': repoId,
    'url': url.toString(),
    'name': name,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'trust': trust.name,
    'pinnedPublicKey': ?pinnedPublicKey,
    'enabled': enabled,
  };

  factory AnimePluginRepo.fromJson(Map<String, Object?> json) => AnimePluginRepo(
    repoId: json['repoId'] as String,
    url: parsePluginCatalogUrl(json['url'] as String),
    name: json['name'] as String,
    updatedAt: _updatedAt(json['updatedAt'] as String),
    trust: AnimeExtensionTrust.values.byName(json['trust'] as String),
    pinnedPublicKey: json['pinnedPublicKey'] as String?,
    enabled: json['enabled'] as bool,
  );
}

/// 只预览已验签的仓库。内置签名使用官方信任表，自荐公钥需在用户核对指纹后固定。
final class AnimeExtensionRepoPreview {
  const AnimeExtensionRepoPreview({
    required this.repo,
    required this.version,
    required this.pluginCount,
    this.keyId,
    this.fingerprint,
  });

  final AnimePluginRepo repo;
  final int version, pluginCount;
  final String? keyId, fingerprint;
}

/// 每条规则独立保存已同意的权限。实际发起请求仍需核对联网策略和连接对端。
final class AnimePermissionScope {
  const AnimePermissionScope({this.origins = const {}, this.allowPost = false, this.allowWebResolve = false});

  final Set<String> origins;
  final bool allowPost;
  final bool allowWebResolve;

  static Iterable<String> _checked(Iterable<String> values) sync* {
    for (final origin in values) {
      if (_publicUrl(origin).origin != origin) throw const FormatException('动漫规则授权来源无效');
      yield origin;
    }
  }

  Map<String, Object> toJson() => {
    'origins': _checked(origins).toList()..sort(),
    'allowPost': allowPost,
    'allowWebResolve': allowWebResolve,
  };

  factory AnimePermissionScope.fromJson(Map<String, Object?> json) => AnimePermissionScope(
    origins: Set.unmodifiable(_checked((json['origins'] as List<Object?>).cast<String>())),
    allowPost: json['allowPost'] as bool,
    allowWebResolve: json['allowWebResolve'] as bool,
  );
}

/// 已安装规则的索引。信任标记仅描述安装来源，加载扩展时仍须验签。
final class AnimeInstalledRule {
  AnimeInstalledRule({
    required this.ruleId,
    required this.name,
    required this.kind,
    required this.updatedAt,
    this.repoId,
    this.version = '',
    this.trust = AnimeExtensionTrust.userImported,
    this.permissions = const AnimePermissionScope(),
    this.enabled = false,
  }) {
    if (trust == AnimeExtensionTrust.thirdPartyPinned && repoId?.trim().isNotEmpty != true) {
      throw const FormatException('第三方签名扩展缺少仓库编号');
    }
  }

  final String ruleId;
  final String name;
  final AnimeRuleKind kind;
  final DateTime updatedAt;
  final String? repoId;
  final String version;
  final AnimeExtensionTrust trust;
  final AnimePermissionScope permissions;
  final bool enabled;

  Map<String, Object?> toJson() => {
    'ruleId': ruleId,
    'name': name,
    'kind': kind.name,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'repoId': ?repoId,
    'version': version,
    'trust': trust.name,
    'permissions': permissions.toJson(),
    'enabled': enabled,
  };

  factory AnimeInstalledRule.fromJson(Map<String, Object?> json) => AnimeInstalledRule(
    ruleId: json['ruleId'] as String,
    name: json['name'] as String,
    kind: AnimeRuleKind.values.byName(json['kind'] as String),
    updatedAt: _updatedAt(json['updatedAt'] as String),
    repoId: json['repoId'] as String?,
    version: json['version'] as String,
    trust: AnimeExtensionTrust.values.byName(json['trust'] as String),
    permissions: AnimePermissionScope.fromJson(json['permissions'] as Map<String, Object?>),
    enabled: json['enabled'] as bool,
  );
}

/// 解析请求和候选地址仅在内存传递。临时播放地址、查询参数和请求头不随规则保存。
final class AnimeMediaResolveRequest {
  const AnimeMediaResolveRequest({
    required this.subjectId,
    required this.episodeId,
    required this.sourceId,
    required this.roadKey,
    required this.pageUrl,
  });

  final String subjectId;
  final String episodeId;
  final String sourceId;
  final String roadKey;
  final Uri pageUrl;
}

final class AnimeMediaCandidate {
  const AnimeMediaCandidate({
    required this.url,
    this.label = '',
    this.headers = const {},
    this.isHls = false,
  });

  final Uri url;
  final String label;
  final Map<String, String> headers;
  final bool isHls;
}
