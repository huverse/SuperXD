// 下载地址可换，目录身份、签名载荷与固定公钥不随镜像改变。
const kOfficialPluginHubCanonicalBase = 'https://huverse.github.io/superxd-plugins-hub/';
const kOfficialPluginHubMangaCatalogUrl = '${kOfficialPluginHubCanonicalBase}catalog.json';
const kOfficialPluginHubAnimeCatalogUrl = '${kOfficialPluginHubCanonicalBase}anime/catalog.json';
const kOfficialPluginHubKeyId = 'superxd-community';
const kOfficialPluginHubAnimeRepoId = 'superxd-anime';
const kOfficialPluginHubPublicKey = 'Rz30NFUGnOG-ST3GVoIUroxaAcTOUdfHuFMNsx8pHuY';
// 对解码后的 Ed25519 公钥取 SHA-256。
const kOfficialPluginHubPinnedKeyHex = 'C97F8C8463F85B16F5D86CB8D7A22B1D6361DA253246F3D2E3176FE91E5ABA6E';
const kOfficialPluginHubMangaFloor = 8, kOfficialPluginHubAnimeFloor = 1;

/// URI 解析会折叠路径并去掉默认端口。只用解析结果识别主机，原文按规范首跳地址检查。
void checkPluginHubRawUrl(String rawUrl) {
  final uri = Uri.tryParse(rawUrl);
  if (uri?.host != 'huverse.github.io' && uri?.host != 'huverse.github.io.') return;
  // 同域也托管第三方仓库。原文和规范化后任一路径落入中心时才执行严格检查。
  const root = '/superxd-plugins-hub';
  bool hubPath(String path) => path == root || path.startsWith('$root/');
  final sourcePath = rawUrl.replaceFirst(RegExp(r'^[^:]+://[^/\\]*'), '').split(RegExp('[?#]')).first;
  if (!hubPath(sourcePath.replaceAll('\\', '/')) && !hubPath(Uri.decodeComponent(uri!.path))) return;
  if (!rawUrl.startsWith('https://huverse.github.io/') || rawUrl != uri.toString() ||
      rawUrl.contains(RegExp(r'[%\\?#]|\.\.|/\./')) || rawUrl.substring(8).contains('//')) {
    throw const FormatException('插件中心地址不规范');
  }
}

Uri parsePluginCatalogUrl(String rawUrl) {
  checkPluginHubRawUrl(rawUrl);
  return Uri.parse(rawUrl);
}

enum EndpointHubMirrorId {
  testingCf('https://testingcf.jsdelivr.net/gh/huverse/superxd-plugins-hub@main/dist/', '大陆镜像 1'),
  cdn('https://cdn.jsdelivr.net/gh/huverse/superxd-plugins-hub@main/dist/', '大陆镜像 2'),
  pages(kOfficialPluginHubCanonicalBase, '官方 Pages');

  const EndpointHubMirrorId(this.baseUrl, this.label);
  final String baseUrl, label;
}

enum EndpointScope { mangaSource, animeBangumi, pluginHub, animeSource }
enum EndpointSelectionOrigin { auto, manual, autoSwitched }
enum EndpointEvidenceLevel { none, connectivity, protocolValid, contentVerified }
enum EndpointHealthStatus {
  unknown, probing, available, challengeRequired, rateLimited, timeout, unreachable, blocked, verificationFailed, rollbackRejected,
}

enum EndpointFailureClass {
  none, localQueueExhausted, policyDenied, privateHostDenied, cancelled, authRejected, rateLimited,
  challengeRequired, transportError, timeout, serverTransient, corruptContent, signatureOrHashInvalid, rollbackDetected, notFound, httpRejected;

  bool get transient => this == transportError || this == timeout || this == serverTransient;
}

/// 只用稳定标识，不存原始请求地址、关键词、会话或凭据。主机仅用于探测调度。
final class EndpointRouteKey {
  const EndpointRouteKey({
    required this.scope, required this.serviceId, required this.operation, required this.protocol,
    required this.groupId, required this.candidateId, required this.networkGeneration,
    this.workspaceGeneration = 0, this.packageRevision = '', this.configurationRevision = 0, this.authGeneration = 0,
    String? workspaceId,
  }) : workspaceId = workspaceId ?? serviceId;

  final EndpointScope scope;
  final String workspaceId, serviceId, operation, protocol, groupId, candidateId, packageRevision;
  final int workspaceGeneration, configurationRevision, authGeneration, networkGeneration;

  // 网络变化仅使测速失效，不能清掉已保存的手选或丢失旧读数。
  Record get group => (scope, workspaceId, workspaceGeneration, serviceId, operation, protocol, groupId,
      packageRevision, configurationRevision, authGeneration);

  @override
  bool operator ==(Object other) => other is EndpointRouteKey && group == other.group &&
      candidateId == other.candidateId && networkGeneration == other.networkGeneration;

  @override
  int get hashCode => Object.hash(group, candidateId, networkGeneration);
}

final class EndpointCandidateSnapshot {
  const EndpointCandidateSnapshot({
    required this.candidateId, required this.label, required this.host, this.status = EndpointHealthStatus.unknown,
    this.evidence = EndpointEvidenceLevel.none, this.rttMs, this.statusCode, this.failureClass = EndpointFailureClass.none,
    this.probedAt, this.retryAfter, this.isRecommended = false, this.isProbing = false, this.invalidated = false,
  });

  final String candidateId, label, host;
  final EndpointHealthStatus status;
  final EndpointEvidenceLevel evidence;
  final int? rttMs, statusCode;
  final EndpointFailureClass failureClass;
  final DateTime? probedAt, retryAfter;
  final bool isRecommended, isProbing, invalidated;

  static const ttl = Duration(minutes: 10);
  bool cooling([DateTime? now]) => !invalidated && status == EndpointHealthStatus.rateLimited &&
      (retryAfter?.isAfter(now ?? DateTime.now()) ?? false);
  bool isStale([DateTime? now]) => invalidated || probedAt != null && (now ?? DateTime.now()).difference(probedAt!) >= ttl;
  // [人工决策-2026-12-30 14:10:57] 只要可达，超过 900ms 仍是慢线路。
  static const slowThresholdMs = 300;
  bool get isSlow => status == EndpointHealthStatus.available && (rttMs ?? 0) >= slowThresholdMs;
}

final class EndpointGroupSnapshot {
  EndpointGroupSnapshot({
    required this.scope, required this.serviceId, required this.groupId, required this.label,
    required this.currentCandidateId, required this.selectionOrigin, required this.selectionRevision,
    required this.lastProbedAt, required Iterable<EndpointCandidateSnapshot> candidates,
    this.lastSuccessAt, this.activeMirrorId, this.lastFailureClass, this.lastFailureMirrorId, this.currentKey,
  }) : candidates = List.unmodifiable(candidates);

  final EndpointScope scope;
  final String serviceId, groupId, label;
  final String? currentCandidateId;
  /// 只在调用方所查候选仍是当前选择时提供，供临时读数核对配置、授权和网络代次。
  final EndpointRouteKey? currentKey;
  final EndpointSelectionOrigin selectionOrigin;
  final int selectionRevision;
  final DateTime? lastProbedAt, lastSuccessAt;
  final EndpointHubMirrorId? activeMirrorId, lastFailureMirrorId;
  final EndpointFailureClass? lastFailureClass;
  final List<EndpointCandidateSnapshot> candidates;
}

final class EndpointSelectionEvent {
  const EndpointSelectionEvent({
    required this.scope, required this.serviceId, required this.groupId, required this.candidateId,
    required this.previousCandidateId, required this.origin, required this.selectionRevision, required this.at,
  });

  final EndpointScope scope;
  final String serviceId, groupId, candidateId;
  final String? previousCandidateId;
  final EndpointSelectionOrigin origin;
  final int selectionRevision;
  final DateTime at;
}

abstract interface class EndpointRoutePort {
  Stream<void> get changes;
  Stream<EndpointSelectionEvent> get selections;
  EndpointGroupSnapshot snapshot(EndpointRouteKey key);
  EndpointGroupSnapshot get mirrorSnapshot;
  EndpointHubMirrorId? get preferredMirror;
  Future<void> selectMirror(EndpointHubMirrorId? mirror);
}

abstract interface class EndpointRouteProvider {
  EndpointRoutePort? get endpointRoutes;
}

/// 仅验证指定镜像的目录，不改本机版本、水位和选择。
abstract interface class PluginCatalogProbe {
  Future<void> probeCatalog(String repoId, EndpointHubMirrorId mirror, Future<void> cancel);
}

abstract interface class PluginCatalogVersion {
  Future<int> verifiedCatalogVersion(String repoId);
}

typedef PluginCatalogStatus = ({DateTime? success, EndpointHubMirrorId mirror, EndpointFailureClass failure});

/// 共享镜像测速，但只显示本签名域的目录结果，不把包或图标下载算作刷新。
abstract interface class PluginHubCatalogHistory {
  PluginCatalogStatus? catalogStatus(Uri url);
}
