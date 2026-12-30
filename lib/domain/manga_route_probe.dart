import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';

/// 按当前绑定读取匿名测速记录。准备绑定只访问本机，不交付服务器凭据。
abstract interface class MangaEndpointPort implements EndpointRouteProvider {
  Future<void> prepareRouteSnapshots(String instanceId);
  List<EndpointGroupSnapshot> routeSnapshots(String instanceId);
  Future<void> probeRouteCandidate(String instanceId, String groupId, String candidateId, {Future<void>? cancel});
  Future<void> resetSourceRoutes(String instanceId, {required MangaPluginVersion expectedVersion});
  int coverRevision(String instanceId);
}

/// 目录体检与图源行共用入口判定。读取章节的 metadata 请求不属于目录。
bool mangaCatalogProbeGroup(MangaPluginRouteGroupDef group, {String? candidateId}) =>
    group.kind != MangaPluginRouteKind.reader && group.kind != MangaPluginRouteKind.image &&
    group.options.any((o) => (candidateId == null || o.value == candidateId) && o.purpose == 'metadata' && o.probeUri != null);

/// 体检与图源行只认同一个当前候选。目录优先，全部仅手动时单列授权入口。
MangaPluginRouteGroupDef? mangaHealthGroup(
  List<MangaPluginRouteGroupDef> groups,
  String? Function(String) current,
) {
  MangaPluginRouteGroupDef? first, active;
  for (final group in groups) {
    if (!group.options.any((o) => o.probeUri != null)) continue;
    first ??= group;
    final id = current(group.prefId);
    if (!group.options.any((o) => o.value == id && o.probeUri != null)) continue;
    if (mangaCatalogProbeGroup(group, candidateId: id)) return group;
    active ??= group;
  }
  // 有声明的目标但当前项仅手选时，未测速归属该项，不擅自探测其他地址。
  return active ?? first;
}

/// 旧包的手选偏好也可能叫 entry，诊断组不能覆盖真实偏好。
String mangaEntryGroup(List<MangaPluginRouteGroupDef> groups) =>
    groups.any((group) => group.prefId == 'entry') ? '@entry' : 'entry';

// 手选项没有探测协议，沿用同组的协议构建线路键，不借用它的地址发请求。
MangaPluginRouteOptionDef mangaRouteProtocol(MangaPluginRouteGroupDef group, MangaPluginRouteOptionDef option) =>
    option.probeUri != null ? option : group.options.where((o) => o.probeUri != null).firstOrNull ?? option;

/// 已声明时只采用扩展给出的探测目标。旧包按规则的原始路径前缀探测，不猜业务接口。
List<MangaPluginRouteGroupDef> deriveMangaSourceRouteGroups(
  MangaPluginManifest manifest,
  MangaPluginSourceDef source,
) {
  if (source.routes.isNotEmpty) return source.routes;
  return List.unmodifiable(_legacyGroups(manifest, source));
}

/// 快捷切换保留未声明测速的线路偏好，例如仅通过请求头选择地区的图床。
List<MangaPluginRouteGroupDef> mangaSourceRouteChoices(
  MangaPluginManifest manifest,
  MangaPluginSourceDef source,
) {
  final groups = deriveMangaSourceRouteGroups(manifest, source);
  if (source.routes.isEmpty) return groups;
  final declared = {for (final group in groups) group.prefId};
  return List.unmodifiable([
    for (final group in groups) _completeChoices(group, source),
    ..._legacyGroups(manifest, source, manualOnly: true, omit: declared),
  ]);
}

MangaPluginRouteGroupDef _completeChoices(MangaPluginRouteGroupDef group, MangaPluginSourceDef source) {
  final pref = source.preferences.firstWhere((p) => p.id == group.prefId);
  if (pref.options.length == group.options.length) return group;
  return MangaPluginRouteGroupDef(
    prefId: group.prefId,
    label: group.label,
    kind: group.kind,
    options: List.unmodifiable([
      ...group.options,
      for (final value in pref.options)
        if (!group.options.any((option) => option.value == value)) MangaPluginRouteOptionDef(value: value),
    ]),
  );
}

Iterable<MangaPluginRouteGroupDef> _legacyGroups(
  MangaPluginManifest manifest,
  MangaPluginSourceDef source, {
  bool manualOnly = false,
  Set<String> omit = const {},
}) sync* {
  for (final pref in source.preferences) {
    if (pref.type != MangaPluginPreferenceType.choice || pref.sensitive || omit.contains(pref.id)) continue;
    final id = pref.id.toLowerCase();
    final kind = switch (id) {
      'apihost' || 'apiline' || 'apiroute' => MangaPluginRouteKind.api,
      'sitehost' || 'siteline' || 'site' => MangaPluginRouteKind.site,
      'readerhost' || 'readerline' || 'readingline' => MangaPluginRouteKind.reader,
      'coverhost' || 'imagehost' || 'imageline' || 'cdn' || 'cdnhost' => MangaPluginRouteKind.image,
      _ => MangaPluginRouteKind.other,
    };
    final options = [for (final value in pref.options) _legacyOption(manifest, pref, kind, value)];
    final matched = options.where((o) => o.probeUri != null);
    if (matched.isEmpty && id != 'region' && id != 'line' && !id.endsWith('route') &&
        !const {'apiline', 'siteline', 'readerline', 'readingline', 'imageline', 'cdnline'}.contains(id) &&
        !_lineLabel(pref.label) && !pref.options.every((value) => _lineLabel(pref.labelOf(value)))) {
      continue;
    }
    yield MangaPluginRouteGroupDef(
      prefId: pref.id,
      label: pref.label,
      kind: matched.isNotEmpty && matched.every((o) => o.purpose == 'image') ? MangaPluginRouteKind.image : kind,
      options: List.unmodifiable(manualOnly
          ? pref.options.map((value) => MangaPluginRouteOptionDef(value: value))
          : options),
    );
  }
}

bool _lineLabel(String label) => label.contains('线路') || label.contains('線路');

MangaPluginRouteOptionDef _legacyOption(
  MangaPluginManifest manifest,
  MangaPluginPreferenceDef pref,
  MangaPluginRouteKind kind,
  String value,
) {
  final manual = MangaPluginRouteOptionDef(value: value);
  final host = value.toLowerCase();
  if (!host.contains('.') || !validMangaDnsHost(host) || host.endsWith('.lan')) return manual;
  final purpose = kind == MangaPluginRouteKind.image ? 'image' : 'metadata';
  MangaPluginRouteOptionDef? fallback;
  for (final rule in manifest.network) {
    if (!rule.methods.contains('GET')) continue;
    if (rule.origin.host != host && (!rule.includeSubdomains || !host.endsWith('.${rule.origin.host}'))) continue;
    final uri = rule.origin.replace(host: host, path: rule.pathPrefix);
    if (!rule.allows(uri, 'GET', rule.purpose)) continue;
    final option = MangaPluginRouteOptionDef(
      value: value,
      probeUri: uri,
      purpose: rule.purpose,
      expectedStatuses: rule.purpose == 'image' ? const {200, 204, 301, 302, 303, 307, 308, 404} : const {},
    );
    if (purpose == rule.purpose) return option;
    fallback ??= option;
  }
  return fallback ?? manual;
}

/// 当前版本和非敏感偏好快照，供显示、切换及撤销时核对。
final class MangaSourceRoutes {
  const MangaSourceRoutes({
    required this.source,
    required this.groups,
    required this.values,
    required this.version,
  });

  final MangaPluginSourceDef source;
  final List<MangaPluginRouteGroupDef> groups;
  final Map<String, String> values;
  final MangaPluginVersion version;
}

enum MangaRouteHealth {
  unprobed('未测速'),
  available('可用'),
  challengeRequired('需验证'),
  rateLimited('限流'),
  timeout('超时'),
  unavailable('不可用'),
  unfinished('未测完'),
  blocked('联网已限制');

  const MangaRouteHealth(this.label);
  final String label;
}

final class MangaRouteProbeResult {
  const MangaRouteProbeResult({
    required this.prefId,
    required this.optionValue,
    required this.optionLabel,
    required this.health,
    this.rttMs,
    this.statusCode,
    this.reason = '',
    this.isCurrent = false,
    this.isRecommended = false,
    this.evidence = EndpointEvidenceLevel.none,
    this.failureClass = EndpointFailureClass.none,
    required this.checkedAt,
  });

  final String prefId;
  final String optionValue;
  final String optionLabel;
  final MangaRouteHealth health;
  final int? rttMs;
  final int? statusCode;
  final String reason;
  final bool isCurrent;
  final bool isRecommended;
  final EndpointEvidenceLevel evidence;
  final EndpointFailureClass failureClass;
  final DateTime checkedAt;

  MangaRouteProbeResult copyWith({bool? isCurrent, bool? isRecommended}) => MangaRouteProbeResult(
    prefId: prefId,
    optionValue: optionValue,
    optionLabel: optionLabel,
    health: health,
    rttMs: rttMs,
    statusCode: statusCode,
    reason: reason,
    isCurrent: isCurrent ?? this.isCurrent,
    isRecommended: isRecommended ?? this.isRecommended,
    evidence: evidence,
    failureClass: failureClass,
    checkedAt: checkedAt,
  );
}

final class MangaRouteGroupReport {
  const MangaRouteGroupReport({
    required this.group,
    required this.currentValue,
    required this.results,
    this.recommendedValue,
    this.switchedToValue,
    this.previousValue,
  });

  final MangaPluginRouteGroupDef group;
  final String currentValue;
  final List<MangaRouteProbeResult> results;
  final String? recommendedValue;
  final String? switchedToValue;
  final String? previousValue;
}

final class MangaSourceRouteProbeReport {
  const MangaSourceRouteProbeReport({
    required this.instanceId,
    required this.sourceName,
    required this.groups,
    required this.checkedAt,
    this.autoSwitched = false,
    this.version,
    this.packageRevision,
    this.selectionRevision,
  });

  final String instanceId;
  final String sourceName;
  final List<MangaRouteGroupReport> groups;
  final DateTime checkedAt;
  final bool autoSwitched;
  final MangaPluginVersion? version;
  final String? packageRevision;
  final int? selectionRevision;
}

final class MangaSourceHealthSummary {
  const MangaSourceHealthSummary({
    required this.instanceId,
    required this.sourceName,
    required this.health,
    this.bestRttMs,
    required this.availableRoutes,
    required this.totalRoutes,
    required this.summary,
    required this.checkedAt,
    this.routeKey,
  });

  final String instanceId;
  final String sourceName;
  final MangaRouteHealth health;
  final int? bestRttMs;
  final int availableRoutes;
  final int totalRoutes;
  final String summary;
  final DateTime checkedAt;
  final EndpointRouteKey? routeKey;
}
