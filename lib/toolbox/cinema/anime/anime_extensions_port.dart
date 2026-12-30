import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_plugin_models.dart';

/// 只传递展示与授权所需的清单摘要，脚本、压缩包与签名信封留在工作区。
typedef AnimeExtensionScope = ({
  Uri origin,
  String pathPrefix,
  Set<String> methods,
  Set<String> allowedHeaders,
  bool includeSubdomains,
});

typedef AnimeExtensionVersion = ({
  int version,
  String sha256,
  String changelog,
  String mode,
  String maxContentRating,
  Set<String> capabilities,
  List<AnimeExtensionScope> network,
  ({int requests, Duration window}) pacing,
});

class AnimeExtensionItem {
  const AnimeExtensionItem({
    required this.id,
    required this.name,
    required this.enabled,
    this.pinned = false,
    this.revoked = false,
    this.compatible = true,
    this.canProbe = false,
    this.canRollback = false,
    this.repoId,
    this.rule,
    this.current,
    this.pending,
    this.icon,
  });

  final String id, name;
  final String? repoId;
  final bool enabled, revoked, compatible, canProbe, canRollback, pinned;
  final AnimeKazumiRule? rule;
  final AnimeExtensionVersion? current, pending;
  final Uint8List? icon;

  bool get isKazumi => repoId == null && rule != null;
  bool get canEnable => !revoked && compatible && rule?.requiresNewerEngine != true;
}

abstract interface class AnimePluginIconPort {
  Future<Uint8List?> resolvePluginIcon(String repoId, String pluginId, String expectedPackageSha, {Future<void>? cancel});
}

typedef AnimeExtensionOffer = ({
  String id,
  int version,
  String sha256,
  Uri url,
  bool compatible,
  String name,
  String summary,
  String changelog,
  Uri? iconUrl,
  String lang,
  String maxContentRating,
});

/// 同名 Kazumi 规则覆盖后来源 ID 不变。写入前复核本次目标的版本，包含尚不存在的目标。
final class AnimeSourceExpectation {
  AnimeSourceExpectation._(this._versions, this._byName);

  final Map<String, String?> _versions;
  final bool _byName;

  static String _fingerprint(AnimeExtensionItem row) => sha256.convert(utf8.encode(jsonEncode([
    row.id, row.name, row.repoId, row.enabled, row.revoked, row.compatible,
    row.current?.version, row.current?.sha256, row.pending?.sha256,
    row.rule?.toJson(),
  ]))).toString();

  factory AnimeSourceExpectation.items(Iterable<AnimeExtensionItem> rows) =>
      AnimeSourceExpectation._({for (final row in rows) row.id: _fingerprint(row)}, false);

  factory AnimeSourceExpectation.install(String id, AnimeExtensionItem? item) =>
      AnimeSourceExpectation._({id: item == null ? null : _fingerprint(item)}, false);

  factory AnimeSourceExpectation.rules(Iterable<String> names, Iterable<AnimeExtensionItem> installed) {
    final byName = {for (final item in installed) if (item.isKazumi) item.name.trim().toLowerCase(): item};
    return AnimeSourceExpectation._({
      for (final key in names.map((name) => name.trim().toLowerCase()))
        key: byName[key] == null ? null : _fingerprint(byName[key]!),
    }, true);
  }

  int get replacing => _versions.values.nonNulls.length;

  void verify(Iterable<AnimeExtensionItem> current) {
    final byKey = {
      for (final row in current)
        if (!_byName || row.isKazumi) (_byName ? row.name.trim().toLowerCase() : row.id): row,
    };
    for (final entry in _versions.entries) {
      final row = byKey[entry.key];
      if ((row == null ? null : _fingerprint(row)) != entry.value) throw const AnimeSourceChanged();
    }
  }
}

final class AnimeSourceChanged implements Exception {
  const AnimeSourceChanged();
}

/// 写入端必须在仓库互斥区内用 expected.verify 重查，再变更全部目标。目录下载后
/// 还要重查工作区代次和 offer，拒绝清除前或已经换版的旧请求。
abstract interface class AnimeExtensionsPort {
  /// 按置顶、用户指定顺序与稳定来源 ID 排序。
  Future<List<AnimeExtensionItem>> installedSources();
  Future<void> setSourceOrder(List<String> ids);
  Future<void> pinSource(String id, [bool pinned = true]);
  Future<void> removePluginRepo(String repoId, {AnimePluginRepo? expected});
  Future<Map<String, AnimeRepoRefreshStatus>> refreshAllRepos({
    bool Function()? isCurrent,
    Iterable<AnimePluginRepo>? expected,
  });
  Future<void> setEnabledAll(Iterable<String> ids, bool enabled, {required AnimeSourceExpectation expected});
  Future<void> uninstall(String id, {required AnimeSourceExpectation expected});
  Future<void> rollback(String id, {required AnimeSourceExpectation expected});
  Future<List<String>> importKazumi(String input, {required AnimeSourceExpectation expected});
  Future<AnimeExtensionRepoPreview> inspectExtensionRepo(Uri url, {String? expectedFingerprint});

  /// 添加时在持久化前最后一次核对 isCurrent，之后由工作区完成签名身份和列表登记。
  Future<void> fetchRepository(
    AnimePluginRepo repo, {
    String? keyId,
    bool adding = false,
    required bool Function() isCurrent,
  });
  Future<List<AnimeExtensionOffer>> catalog(String repoId);
  Future<void> install(String repoId, AnimeExtensionOffer offer, {required AnimeSourceExpectation expected});
  Future<void> approvePending(String id, {required String expectedSha256, required AnimeSourceExpectation expected});
}
