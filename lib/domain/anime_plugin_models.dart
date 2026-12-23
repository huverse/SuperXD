import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/manga_remote_models.dart' show MangaRemoteException, mangaHttpsOrigin;

// [人工决策-2026-12-23 19:05:06] D3 兼容 Kazumi JSON 与 SuperXD 签名扩展。规则格式和信任来源分开记录。
enum AnimeRuleKind { kazumiJson, sxdAnime }

enum AnimeExtensionTrust { userImported, officialSigned, thirdPartyPinned }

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
    url: Uri.tryParse(json['url'] as String) ?? (throw const FormatException('动漫扩展地址无效')),
    name: json['name'] as String,
    updatedAt: _updatedAt(json['updatedAt'] as String),
    trust: AnimeExtensionTrust.values.byName(json['trust'] as String),
    pinnedPublicKey: json['pinnedPublicKey'] as String?,
    enabled: json['enabled'] as bool,
  );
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
