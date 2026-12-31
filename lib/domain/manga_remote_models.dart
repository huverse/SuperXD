import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';

const mangaRemoteConsentVersion = 1;

final _instancePattern = RegExp(r'^[A-Za-z0-9_-]{1,80}$');
final _unsafeText = RegExp(r'[\x00-\x1f\x7f]');
final _hostLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
final _numericLabel = RegExp(r'^(?:[0-9]+|0x[0-9a-f]+)$');
final _authority = RegExp(r'^https?://(?:[a-z0-9.-]+|\[[a-f0-9.:]+\])(?::\d{1,5})?(?:[/?#]|$)', caseSensitive: false);
final _unsafeUrl = RegExp(r'[\s\\\x00-\x1f\x7f]|%(?![\da-f]{2})|%(?:0[\da-f]|1[\da-f]|7f|5c|2f)', caseSensitive: false);
final _unsafeTitle = RegExp(r'[\x00-\x1f\x7f]|://|https?%3a', caseSensitive: false);
final _credentialLabel = RegExp(r'(?:api[_-]?key|token|password)\s*[=:]|\b(?:Basic|Bearer)\s+\S+', caseSensitive: false);

bool validMangaInstanceId(String id) => _instancePattern.hasMatch(id);

/// 先检查原始地址，避免 Uri 解析时折叠反斜线、空用户和非标准主机字符。
bool validMangaHttpAuthority(String value) => _authority.hasMatch(value);

/// [人工决策-2026-12-24 17:20:00] 书名里的 Basic、Bearer、token 等可以是正文。
/// 真实凭据回显由持有凭据的连接器和 safeLabel 核对。书单外发和账号仍用 safeMangaRemoteText。
bool safeMangaTitle(String value, {int maxLength = 512}) =>
    value.length <= maxLength && value.trim().isNotEmpty && !_unsafeTitle.hasMatch(value);

bool safeMangaRemoteText(String value, {int maxLength = 512}) =>
    safeMangaTitle(value, maxLength: maxLength) && !_credentialLabel.hasMatch(value);

/// 拒绝不同系统可另解为 IP 的简写、混合进制和无效地址。
bool validMangaDnsHost(String host) {
  if (host.isEmpty || host.length > 253) return false;
  final labels = host.split('.');
  return labels.every(_hostLabel.hasMatch) && !labels.every(_numericLabel.hasMatch);
}

/// 无需开启私网选项的两个既有回环入口。
bool isMangaLoopbackHost(String host) => host == '127.0.0.1' || host == 'localhost';

bool _localDnsName(String host) =>
    !host.contains('.') || host.endsWith('.localhost') || host.endsWith('.local') ||
    host.endsWith('.internal') || host.endsWith('.lan') || host.endsWith('.home.arpa');

// [人工决策-2026-12-24 17:20:00] 自托管和 WebDAV 可用局域网明文地址。
// 不将所有非公网地址视为局域网，尤其排除链路本地、未指定和组播地址。
bool isMangaLocalHost(String host) {
  final address = InternetAddress.tryParse(host);
  return address == null ? validMangaDnsHost(host) && _localDnsName(host) : _localAddress(address);
}

bool _localAddress(InternetAddress address) {
  if (address.isLoopback) return true;
  final bytes = address.rawAddress;
  final offset = bytes.length - 4;
  if (offset != 0) {
    if (bytes[0] & 0xfe == 0xfc) return true;
    // ::ffff:a.b.c.d 按其中的 IPv4 归类。
    if (bytes[10] != 0xff || bytes[11] != 0xff || bytes.take(10).any((byte) => byte != 0)) return false;
  }
  final a = bytes[offset], b = bytes[offset + 1];
  return a == 10 || a == 127 || a == 172 && b >= 16 && b <= 31 || a == 192 && b == 168;
}

/// 保留反代前缀和 OPDS 目录路径。解析不查 DNS，连接时还要用 CampusHttp.publicOnly 核对对端。
Uri parseMangaRemoteOrigin(String raw, {
  required bool allowPrivateNetwork,
  bool preserveDirectory = false,
  bool allowPublicHttpImage = false,
}) {
  const invalid = MangaRemoteException('请填写有效的 HTTPS 或局域网 HTTP 地址', code: MangaErrorCode.restricted);
  final text = raw.trim();
  // Uri 对端口延迟解析，预先限制位数，避免 FormatException 携带用户输入。
  if (text.length > 2048 || _unsafeUrl.hasMatch(text) || !validMangaHttpAuthority(text)) throw invalid;
  final uri = Uri.tryParse(text);
  if (uri == null || !uri.hasAuthority || uri.hasQuery || uri.hasFragment || uri.port < 1 || uri.port > 65535) {
    throw invalid;
  }
  final host = uri.host.replaceFirst(RegExp(r'\.$'), '');
  if (host.isEmpty || host.length > 253) throw invalid;
  final address = InternetAddress.tryParse(host);
  if (address == null && !validMangaDnsHost(host)) throw invalid;
  if (!isMangaLoopbackHost(host)) {
    final public = address == null ? !_localDnsName(host) : campusPublicAddress(address);
    if (!allowPrivateNetwork && !public) {
      throw const MangaRemoteException('请先开启局域网访问', code: MangaErrorCode.restricted);
    }
    if (uri.scheme == 'http' && (public ? !allowPublicHttpImage : address != null && !_localAddress(address))) {
      throw invalid;
    }
  }
  // OPDS 的相对链接依赖目录末尾的斜线。其余连接器追加固定 API 路径。
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  return uri.replace(host: host, path: preserveDirectory && path.isNotEmpty ? uri.path : path);
}

/// 公开书单与扩展仓库不适用自托管连接器的明文例外。
Uri mangaHttpsOrigin(String raw, {bool allowPrivateNetwork = false}) {
  const invalid = MangaException(MangaErrorCode.restricted, '请填写可用的 HTTPS 地址');
  try {
    final uri = parseMangaRemoteOrigin(raw, allowPrivateNetwork: allowPrivateNetwork);
    if (uri.scheme != 'https' || raw.trim() != raw) throw invalid;
    if (!allowPrivateNetwork && isMangaLoopbackHost(uri.host)) throw invalid;
    return uri;
  } on MangaRemoteException {
    throw invalid;
  }
}

// 队列错误可能隔日查看，保留冷却截止的完整日期与秒数。
const _retryPrefix = '图源限流，请在';
String mangaRetryMessage(DateTime until) =>
    '$_retryPrefix${formatCampusDate(campusInstant(until))} ${formatCampusClock(until, seconds: true)} 后重试';

enum MangaRemoteKind {
  suwayomi('Suwayomi'),
  komga('Komga'),
  kavita('Kavita'),
  opds('OPDS');

  const MangaRemoteKind(this.label);
  final String label;
}

enum MangaRemoteAuthKind { none, basic, bearer, apiKey }

enum MangaSendPhase { preSend, postSend }

/// 目录操作只交付稳定标识。多来源、跳转或无法唯一定位时不猜测线路。
final class MangaCatalogProvenance {
  const MangaCatalogProvenance(this.operation, this.packageRevision, this.configurationRevision, this.route,
      {this.transportFailure = false});
  final String operation, packageRevision;
  final int configurationRevision;
  final EndpointRouteKey? route;
  // 由传输层核实首跳，不能以脚本自报的 network 代替。
  final bool transportFailure;
  String? get uniqueRouteGroup => route?.groupId;
  String? get candidateId => route?.candidateId;
}

final class MangaRemoteException implements Exception {
  const MangaRemoteException(this.message, {
    this.code = MangaErrorCode.network, this.retryAt, this.statusCode, this.challenge, this.hasPost = false,
    this.provenance, this.sendPhase = MangaSendPhase.preSend, this.failoverRoute,
  });

  final String message;
  final MangaErrorCode code;
  final DateTime? retryAt;
  final int? statusCode;
  final MangaChallengeRequest? challenge;
  final bool hasPost;
  final MangaSendPhase sendPhase;
  final MangaCatalogProvenance? provenance;

  // 仅由真实目录 GET 的瞬态故障产生。网关还要核对原连接器和一次性授权。
  final EndpointRouteKey? failoverRoute;
  bool get replayEligible => !hasPost && sendPhase == MangaSendPhase.postSend && challenge == null &&
      (failoverRoute != null || provenance?.transportFailure == true && provenance?.route != null) &&
      (code == MangaErrorCode.timeout || code == MangaErrorCode.network) &&
      const {null, 408, 500, 502, 503, 504}.contains(statusCode);
  bool get canFailoverRoute => failoverRoute != null && replayEligible;

  @override
  String toString() => message;
}

final class MangaException extends MangaRemoteException {
  const MangaException(MangaErrorCode code, super.message) : super(code: code);
}

/// 仅用于已配置服务本身的连接被公网策略拦截。其他站点的跳转不能据此申请私网授权。
final class MangaServerPrivateAddress extends MangaRemoteException {
  const MangaServerPrivateAddress() : super('该地址指向局域网', code: MangaErrorCode.restricted);
}

/// 保留水位冲突码，仓库详情可单独识别同版本目录或扩展的摘要变化。
final class MangaPluginDigestMismatch extends MangaRemoteException {
  const MangaPluginDigestMismatch() : super('同版本目录或扩展摘要已改变', code: MangaErrorCode.conflict);
}

/// 已确认未发布。即使随后出现同名同内容文件，也不能认领为本次写入。
final class MangaExternalWriteNotPublished extends MangaException {
  const MangaExternalWriteNotPublished() : super(MangaErrorCode.notPublished, '外部目录未写入');
}

/// 只在系统安全存储和当前进程保留。书架绑定不含地址或凭据的 instanceId。
final class MangaRemoteServerConfig {
  MangaRemoteServerConfig({
    required this.instanceId,
    required this.kind,
    required this.displayName,
    required this.origin,
    this.authKind = MangaRemoteAuthKind.none,
    this.username = '',
    this.secret = '',
    this.allowPrivateNetwork = false,
    this.consentVersion = mangaRemoteConsentVersion,
    this.useRest = false,
    this.cacheId = '',
  });

  final String instanceId;
  final MangaRemoteKind kind;
  final String displayName;
  final Uri origin;
  final MangaRemoteAuthKind authKind;
  final String username;
  final String secret;
  final bool allowPrivateNetwork;
  final int consentVersion;
  final bool useRest;
  final String cacheId;

  bool sameCredentialsAs(MangaRemoteServerConfig other) =>
      authKind == other.authKind && username == other.username && secret == other.secret;

  bool matchesSummary(MangaRemoteServerSummary? saved) =>
      saved != null && saved.instanceId == instanceId && saved.kind == kind &&
      saved.displayName == displayName && saved.consentVersion == consentVersion;

  bool sameConfigurationAs(MangaRemoteServerConfig? saved) =>
      saved != null && matchesSummary(saved.summary) && saved.origin == origin &&
      saved.allowPrivateNetwork == allowPrivateNetwork && saved.useRest == useRest && sameCredentialsAs(saved);

  // 只在内存中计算一次，同时用于 Basic 请求头和识别服务端回显。
  late final String basicToken = base64Encode(utf8.encode('$username:$secret'));
  late final String _basicUnpadded = basicToken.replaceFirst(RegExp(r'=+$'), '');
  late final String _basicUrl = _basicUnpadded.replaceAll('+', '-').replaceAll('/', '_');
  late final RegExp _shortSecret = RegExp('(?:^|[^a-zA-Z0-9])${RegExp.escape(secret)}(?:[^a-zA-Z0-9]|\$)');

  MangaRemoteServerConfig copyWith({String? cacheId}) => MangaRemoteServerConfig(
    instanceId: instanceId,
    kind: kind,
    displayName: displayName,
    origin: origin,
    authKind: authKind,
    username: username,
    secret: secret,
    allowPrivateNetwork: allowPrivateNetwork,
    consentVersion: consentVersion,
    useRest: useRest,
    cacheId: cacheId ?? this.cacheId,
  );

  MangaRemoteServerSummary get summary => MangaRemoteServerSummary(
    instanceId: instanceId,
    kind: kind,
    displayName: displayName,
    consentVersion: consentVersion,
  );

  bool safeLabel(String value) {
    if (!safeMangaTitle(value) || value.trim() == username) return false;
    if (secret.isEmpty) return true;
    // 短密码按独立字段识别，避免把每个包含同一个数字的章节编号都当作凭据。
    if (secret.length < 4 ? _shortSecret.hasMatch(value) : value.contains(secret)) return false;
    if (authKind != MangaRemoteAuthKind.basic) return true;
    return !value.contains(_basicUnpadded) && !value.contains(_basicUrl);
  }

  // [人工决策-2026-12-24 17:20:00] 旧同意版本只用于兼容存储，读写和请求按当前配置校验。
  void validate() {
    parseMangaRemoteOrigin(origin.toString(), allowPrivateNetwork: allowPrivateNetwork);
    if (username.length > 256 ||
        secret.length > 8192 ||
        _unsafeText.hasMatch(username) ||
        _unsafeText.hasMatch(secret) ||
        !validMangaInstanceId(instanceId) ||
        !safeLabel(instanceId) ||
        cacheId.isNotEmpty && !validMangaInstanceId(cacheId) ||
        displayName.length > 80 ||
        !safeLabel(displayName)) {
      throw const MangaRemoteException('请检查图源名称和认证信息', code: MangaErrorCode.restricted);
    }
    if (authKind == MangaRemoteAuthKind.basic && (username.trim().isEmpty || username.contains(':')) ||
        authKind != MangaRemoteAuthKind.none && secret.isEmpty) {
      throw const MangaRemoteException('请填写完整的认证信息', code: MangaErrorCode.unauthorized);
    }
  }
}

final class MangaRemoteServerSummary {
  const MangaRemoteServerSummary({
    required this.instanceId,
    required this.kind,
    required this.displayName,
    this.consentVersion = mangaRemoteConsentVersion,
  });

  final String instanceId;
  final MangaRemoteKind kind;
  final String displayName;
  final int consentVersion;
  MihonSourceId get sourceId => MihonSourceId.computeDefaultId('superxd.remote.$instanceId', 'all', 1);
}

final class MangaRemoteCatalogPage {
  const MangaRemoteCatalogPage({
    required this.items, this.nextCursor, this.provenance, this.hasPost = false, this.sendPhase = MangaSendPhase.preSend,
  });
  final List<MangaRemoteMangaItem> items;
  final String? nextCursor;
  final MangaCatalogProvenance? provenance;
  final bool hasPost;
  final MangaSendPhase sendPhase;
  bool get replayEligible => !hasPost && sendPhase == MangaSendPhase.postSend && provenance?.route != null;
}

String _imageKey(String instanceId, Uri uri, Map<String, String> headers, [MangaImageDecryptSpec? decrypt]) {
  final fields = {for (final item in headers.entries) item.key.toLowerCase(): item.value};
  final canonical = {for (final name in fields.keys.toList()..sort()) name: fields[name]};
  final identity = [
    instanceId, uri.toString(), canonical,
    if (decrypt != null) [decrypt.algorithm, decrypt.ivPrefixBytes, base64Encode(decrypt.keyBytes)],
  ];
  return sha256.convert(utf8.encode(jsonEncode(identity))).toString();
}

/// 地址、请求头与解密声明只用于本次取图。缓存标识不暴露可能包含的授权或密钥参数。
final class MangaRemoteCoverRef {
  const MangaRemoteCoverRef({
    required this.uri, this.headers = const {}, this.decrypt, this.alternates = const [], this.verifiedPluginHubDigest,
  });
  final Uri uri;
  final Map<String, String> headers;
  final MangaImageDecryptSpec? decrypt;
  final List<MangaRemoteCoverRef> alternates;

  // 仅宿主为已验签的插件中心安装包附加。不持久化，旧目录引用不能借同名的新安装获得中继权限。
  final String? verifiedPluginHubDigest;

  static const timeout = Duration(seconds: 45);
  // 前一张快速失败会把剩余时间留给下一张，排队和读缓存也计入同一截止时间。
  static Duration requestBudget(Duration elapsed, int remaining) =>
      elapsed >= timeout ? Duration.zero : (timeout - elapsed) ~/ remaining;

  // UI 和在途合并按整组候选隔离，磁盘按实际命中的图片复用目录预览。
  String cacheKey(String instanceId) => _imageKey(alternates.isEmpty && verifiedPluginHubDigest == null ? instanceId :
      jsonEncode([instanceId, ?verifiedPluginHubDigest, for (final ref in alternates) ref.imageKey(instanceId)]),
      uri, headers, decrypt);
  String imageKey(String instanceId) => _imageKey(instanceId, uri, headers, decrypt);
}

final class MangaRemoteMangaItem {
  const MangaRemoteMangaItem({
    required this.id,
    required this.title,
    this.navigationCursor,
    this.chapterCount,
    this.status,
    this.tags = const {},
    this.author,
    this.description,
    this.cover,
    this.coverPath,
    this.inLibrary = false,
  });
  final String id;
  final String title;
  final String? navigationCursor;
  final int? chapterCount;
  final MangaStatus? status;
  final Set<String> tags;
  final String? author;
  final String? description;
  final MangaRemoteCoverRef? cover;

  /// 只接收工作区核验过的本机封面，图源返回的链接不能作为文件路径。
  final String? coverPath;
  final bool inLibrary;
}

final class MangaRemoteChapterItem {
  const MangaRemoteChapterItem({required this.id, required this.name, this.number = -1, this.pageCount, this.scanlator});

  static const maxScanlatorLength = 120;

  final String id;
  final String name;
  final double number;
  final int? pageCount;
  final String? scanlator;
}

bool isBaoziSource(String pluginId) =>
    pluginId == 'community.zh.baozimanhua' || pluginId == 'community.zh.manhuazhijia';
bool _baoziHost(Uri uri) => uri.host == 'baozicdn.com' || uri.host.endsWith('.baozicdn.com') ||
    uri.host == 'bzcdn.net' || uri.host.endsWith('.bzcdn.net');

// [人工决策-2026-12-30 16:06:02] 包子图床的二维码也是可解码的 WebP，只凭完整明文摘要拦截。
const _baoziQrLength = 35264;
bool mangaImageNeedsDigest(int length) => length == _baoziQrLength;
void checkMangaImageDigest(int length, String sha256Hex) {
  if (mangaImageNeedsDigest(length) && sha256Hex == 'b39b317830a84c66321467c184b967d39907815255bb6282730c3d7cc3aee2d4') {
    throw const MangaRemoteException('图源返回了二维码占位图', code: MangaErrorCode.corrupt);
  }
}

void checkMangaImageBytes(Uint8List bytes, Uri uri, {bool verifiedBaoziSource = false, Uri? finalUri}) {
  if (mangaImageNeedsDigest(bytes.length) && (verifiedBaoziSource || _baoziHost(uri) ||
      finalUri != null && _baoziHost(finalUri))) {
    checkMangaImageDigest(bytes.length, sha256.convert(bytes).toString());
  }
}

/// 书章身份由宿主提供，正文清单、动态解析和逐跳重定向共用。书章身份不进入离线文件。
final class MangaPageOwner {
  MangaPageOwner(this.mangaKey, this.chapterKey, Iterable<Uri> imageOrigins, {
    String? verifiedPluginId,
    String? readerDirectory,
  }) : _verifiedSource = verifiedPluginId != null && isBaoziSource(verifiedPluginId),
       _mayResolveToBaozi = imageOrigins.any(_baoziHost) {
    if (verifiedPluginId == 'community.zh.manhuazhijia') {
      // 漫画之家的站内章节 ID 与图床槽位无换算关系，必须有本次阅读页的独立证据。
      if (readerDirectory == null) throw _corrupt;
      _directory = readerDirectory;
    }
  }
  static const _corrupt = MangaRemoteException('正文与目标作品或章节不符', code: MangaErrorCode.corrupt);
  static final _slots = RegExp(r'^(0|[1-9]\d{0,15})_(0|[1-9]\d{0,15})$');
  static final _page = RegExp(r'^/scomic/([\w-]+)/(\d+)/(\d+)(?:-[\w-]+)?/[\w-]+\.(?:jpg|jpeg|png|webp)$');

  static ({String slug, String section, String chapter, String directory})? pagePath(String path) {
    final page = _page.firstMatch(path);
    if (page == null) return null;
    return (slug: page[1]!, section: page[2]!, chapter: page[3]!, directory: path.substring(0, path.lastIndexOf('/')));
  }

  final String mangaKey, chapterKey;
  final bool _verifiedSource, _mayResolveToBaozi;
  String? _directory;

  bool get _checkSlug => _directory != null || _verifiedSource;
  // resolveImage 的原始地址可能尚未指向图床。隔离旧缓存时也要检查清单的图片授权。
  bool get guarded => _checkSlug || _mayResolveToBaozi;

  void check(Uri uri, [Map<String, Object?>? item]) {
    if (!_checkSlug && !_baoziHost(uri)) return;
    final page = pagePath(uri.path);
    if (page == null ||
        item != null && (item.containsKey('mangaKey') && item['mangaKey'] != mangaKey ||
            item.containsKey('chapterKey') && item['chapterKey'] != chapterKey)) {
      throw _corrupt;
    }
    if (_directory == null) {
      // 包子章节键是从零开始的分卷和章节槽位，图床同卷的章目录从一开始。
      // 先核实书、卷、章，才能锁定目录的随机后缀，脚本自报的键不能替代核对。
      final slots = _slots.firstMatch(chapterKey);
      if (slots == null || page.slug != mangaKey || page.section != slots[1] ||
          page.chapter != (int.parse(slots[2]!) + 1).toString()) {
        throw _corrupt;
      }
      _directory = page.directory;
    }
    if (_directory != page.directory) throw _corrupt;
  }
}

final class MangaRemotePageItem {
  const MangaRemotePageItem({
    required this.uri,
    this.owner,
    this.headers = const {},
    this.decrypt,
    this.descramble,
    this.archive = false,
    this.archiveEntryId,
    this.archiveHandle,
    this.releaseArchive,
  });
  final Uri uri;
  final MangaPageOwner? owner;
  bool get guarded => owner?.guarded == true || _baoziHost(uri);
  // 只隔离旧在线缓存和暂存页，保留原来的阅读锚点和已发布章节。
  String get guardRevision => guarded ? ':baozi-v2' : '';
  final Map<String, String> headers;
  final MangaImageDecryptSpec? decrypt;
  final MangaImageDescrambleSpec? descramble;
  final bool archive;
  final String? archiveEntryId;
  final Object? archiveHandle;
  final Future<void> Function()? releaseArchive;

  String cacheKey(String instanceId) => _imageKey(instanceId, uri, headers, decrypt);
}

/// 凭据库与书库摘要跨存储提交。每个工作区只允许保留一份未核对写入。
typedef MangaServerWrite = ({MangaRemoteServerConfig? old, MangaRemoteServerConfig next});

abstract interface class MangaRemoteVaultPort {
  Future<MangaServerWrite?> pendingWrite();
  Future<void> prepareWrite(MangaServerWrite write);
  Future<void> finishWrite();
  Future<void> removeUnpublished(String instanceId);
  Future<List<MangaRemoteServerSummary>> list();
  Future<MangaRemoteServerConfig?> read(String instanceId);
  Future<void> save(MangaRemoteServerConfig config);
  Future<void> remove(String instanceId);
  Future<void> deleteAll();
}

/// OPDS 完整链接可能含有签名或密钥，只能以不透明键引用。
abstract interface class MangaRemoteLinkVaultPort {
  Future<void> saveLink(String instanceId, String key, Uri uri, {String cacheId = ''});
  Future<Uri?> readLink(String instanceId, String key, {String cacheId = ''});
}

enum MangaDownloadStatus {
  queued,
  resolving,
  downloading,
  verifying,
  archiving,
  published,
  paused,
  authRequired,
  failed,
  cancelled,
}

/// 队列只持久化这些脱敏提示。旧版任务与重启后的任务共用同一份映射。
enum MangaDownloadFailureReason {
  unauthorized(MangaErrorCode.unauthorized, '请更新图源认证信息后重试'),
  challengeRequired(MangaErrorCode.challengeRequired, '图源要求验证'),
  noSpace(MangaErrorCode.noSpace, '离线空间不足，请清理或调高配额'),
  rateLimited(MangaErrorCode.rateLimited, '图源限流，请稍后重试'),
  network(MangaErrorCode.network, '网络连接失败，请检查网络后重试'),
  timeout(MangaErrorCode.timeout, '下载超时'),
  restricted(MangaErrorCode.restricted, '图源访问受限'),
  corrupt(MangaErrorCode.corrupt, '下载内容不完整或格式异常'),
  externalStorageUnavailable(MangaErrorCode.externalStorageUnavailable, '外部存储目录不可用，请检查授权'),
  conflict(MangaErrorCode.conflict, '外部目录已有同名章节'),
  writeUnknown(MangaErrorCode.writeUnknown, '外部写入未确认，请先核对目录'),
  other(null, '下载失败，请检查图源和剩余空间');

  const MangaDownloadFailureReason(this._code, this.message);
  final MangaErrorCode? _code;
  final String message;

  static MangaDownloadFailureReason fromCode(MangaErrorCode? code) =>
      values.firstWhere((item) => item._code == code, orElse: () => other);

  static MangaDownloadFailureReason? _fromStored(MangaDownloadStatus status, String? error) {
    if (status != MangaDownloadStatus.failed || error == null) return null;
    if (error.startsWith(_unsavedPrefix)) error = error.substring(_unsavedPrefix.length);
    if (error.startsWith(_retryPrefix)) return rateLimited;
    return values.firstWhere((item) => item.message == error, orElse: () => other);
  }
}

const _unsavedPrefix = '无法保存任务状态，请检查存储空间。';

/// 读后删除时随队列广播本批实际移除的索引。清空终态后任务列表可能完全不变。
final class MangaDownloadSnapshot extends UnmodifiableListView<MangaDownloadTask> {
  MangaDownloadSnapshot(Iterable<MangaDownloadTask> tasks, {required Map<int, Set<int>> removedByBook})
      : removedByBook = Map.unmodifiable({
          for (final entry in removedByBook.entries) entry.key: Set<int>.unmodifiable(entry.value),
        }),
        super(List<MangaDownloadTask>.of(tasks, growable: false));

  final Map<int, Set<int>> removedByBook;
}

final class MangaDownloadTask {
  const MangaDownloadTask({
    required this.chapterId,
    required this.mangaId,
    required this.instanceId,
    required this.title,
    required this.chapterName,
    required this.updatedAt,
    this.status = MangaDownloadStatus.queued,
    this.position = 0,
    this.completedPages = 0,
    this.totalPages = 0,
    this.bytes = 0,
    this._error,
    this._failureReason,
  });

  final int chapterId;
  final int mangaId;
  final String instanceId;
  final String title;
  final String chapterName;
  final DateTime updatedAt;
  final MangaDownloadStatus status;
  final int position;
  final int completedPages;
  final int totalPages;
  final int bytes;
  final String? _error;
  final MangaDownloadFailureReason? _failureReason;

  String? get error => _error ?? _failureReason?.message;
  MangaDownloadFailureReason? get failureReason => status == MangaDownloadStatus.authRequired
      ? MangaDownloadFailureReason.unauthorized
      : _failureReason ?? MangaDownloadFailureReason._fromStored(status, _error);

  bool get isFinished => status == MangaDownloadStatus.published || status == MangaDownloadStatus.cancelled;
  bool get needsAttention => status == MangaDownloadStatus.authRequired || status == MangaDownloadStatus.failed;

  bool _sameChapter(MangaDownloadTask latest) =>
      chapterId == latest.chapterId && mangaId == latest.mangaId && instanceId == latest.instanceId;

  bool sameUnfinishedAs(MangaDownloadTask? latest) =>
      latest != null && _sameChapter(latest) && !isFinished && !latest.isFinished;

  bool sameTargetAs(MangaDownloadTask? latest) => latest != null && _sameChapter(latest) &&
      status == latest.status && failureReason == latest.failureReason &&
      (!needsAttention || updatedAt == latest.updatedAt);

  /// 旧版外部发布丢失回执也会留下 other 的固定提示，只允许单项核对。
  bool get canBatchRetry {
    if (status != MangaDownloadStatus.failed) return false;
    final reason = failureReason;
    if (reason == null || error != reason.message) return false;
    return reason == MangaDownloadFailureReason.timeout ||
        reason == MangaDownloadFailureReason.corrupt || reason == MangaDownloadFailureReason.network;
  }

  /// 后续调序可能将这条内存快照落库，重开后仍须保留相同引导和批量重试限制。
  MangaDownloadTask unsavedFailure() {
    final reason = failureReason ?? MangaDownloadFailureReason.other;
    final message = reason == MangaDownloadFailureReason.rateLimited ? error ?? reason.message : reason.message;
    return copyWith(
      status: status == MangaDownloadStatus.authRequired ? status : MangaDownloadStatus.failed,
      failureReason: reason,
      error: '$_unsavedPrefix$message',
      updatedAt: DateTime.now().toUtc(),
    );
  }

  bool get running => switch (status) {
    MangaDownloadStatus.queued ||
    MangaDownloadStatus.resolving ||
    MangaDownloadStatus.downloading ||
    MangaDownloadStatus.verifying ||
    MangaDownloadStatus.archiving => true,
    _ => false,
  };

  MangaDownloadTask copyWith({
    MangaDownloadStatus? status,
    int? position,
    int? completedPages,
    int? totalPages,
    int? bytes,
    String? error,
    MangaDownloadFailureReason? failureReason,
    bool clearError = false,
    DateTime? updatedAt,
  }) => MangaDownloadTask(
    chapterId: chapterId,
    mangaId: mangaId,
    instanceId: instanceId,
    title: title,
    chapterName: chapterName,
    status: status ?? this.status,
    position: position ?? this.position,
    completedPages: completedPages ?? this.completedPages,
    totalPages: totalPages ?? this.totalPages,
    bytes: bytes ?? this.bytes,
    // 文案与原因一起替换。仅改序、更新进度时保留原有配对。
    error: clearError ? null : error ?? (failureReason == null ? _error : null),
    failureReason: clearError ? null : failureReason ?? (error == null ? _failureReason : null),
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

/// [人工决策-2026-12-31 22:15:35] 调序以未结束任务为单位，终态槽位固定。乐观更新和锁内提交共用相同规则。
List<MangaDownloadTask> moveMangaDownloadOrder(List<MangaDownloadTask> tasks, int chapterId, int delta) {
  final active = tasks.where((task) => !task.isFinished).toList();
  final from = active.indexWhere((task) => task.chapterId == chapterId);
  if (from < 0) return tasks;
  final to = (from + delta).clamp(0, active.length - 1);
  if (from == to) return tasks;
  active.insert(to, active.removeAt(from));
  return _fillDownloadSlots(tasks, active);
}

List<MangaDownloadTask> groupMangaDownloadOrder(List<MangaDownloadTask> tasks, int mangaId, {required bool toTop}) {
  final book = <MangaDownloadTask>[];
  final others = <MangaDownloadTask>[];
  for (final task in tasks) {
    if (task.isFinished) continue;
    (task.mangaId == mangaId ? book : others).add(task);
  }
  if (book.isEmpty || others.isEmpty) return tasks;
  return _fillDownloadSlots(tasks, toTop ? [...book, ...others] : [...others, ...book]);
}

List<MangaDownloadTask> _fillDownloadSlots(List<MangaDownloadTask> tasks, List<MangaDownloadTask> active) {
  List<MangaDownloadTask>? result;
  var next = 0;
  for (final (i, slot) in tasks.indexed) {
    if (slot.isFinished) continue;
    final task = active[next++];
    if (task.chapterId == slot.chapterId) continue;
    (result ??= tasks.toList())[i] = task.copyWith(position: slot.position);
  }
  return result ?? tasks;
}

/// 保存到私有章节的有界清单。只接受已经校验的声明，绝不写入原始地址、请求头或种子文本。
final class MangaPageLayouts {
  MangaPageLayouts._(this.pageCount, this.bytes) : digest = sha256.convert(bytes).toString();

  static const maxBytes = 2 << 20;
  final int pageCount;
  final Uint8List bytes;
  final String digest;

  /// 页清单来自受限脚本。按页编码并在下载前检查整章限额，不复制整章置换数组。
  static MangaPageLayouts? fromPages(List<MangaRemotePageItem> pages) {
    if (!pages.any((page) => page.descramble != null)) return null;
    final buffer = BytesBuilder(copy: false)..add(utf8.encode('{"v":1,"pages":['));
    for (final (index, page) in pages.indexed) {
      if (index > 0) buffer.addByte(','.codeUnitAt(0));
      buffer.add(utf8.encode(jsonEncode(page.descramble?.toJson(forStorage: true))));
      if (buffer.length + 2 > maxBytes) {
        throw const MangaRemoteException('章节的分块声明过大', code: MangaErrorCode.budgetExceeded);
      }
    }
    buffer.add(']}'.codeUnits);
    return MangaPageLayouts._(pages.length, buffer.takeBytes().asUnmodifiableView());
  }
}

/// 旧章修订号不变。重组章节多绑定一份声明摘要，离线能独立验证，不需要原始地址。
String mangaRemoteRevision(
  String instanceId, String mangaKey, String chapterKey, List<MangaRemotePageItem> pages, {
  MangaPageLayouts? layouts,
}) {
  final identity = [instanceId, mangaKey, chapterKey, for (final page in pages) page.uri.path];
  final revision = sha256.convert(utf8.encode(jsonEncode(identity))).toString();
  final data = layouts ?? MangaPageLayouts.fromPages(pages);
  return data == null ? revision : '$revision:${data.digest}';
}

final class MangaOfflineChapter {
  const MangaOfflineChapter({
    required this.chapterId,
    required this.mangaId,
    required this.pageCount,
    required this.bytes,
    required this.asCbz,
    required this.publishedAt,
    this.pinned = false,
    this.revision = '',
    this.externalPath,
  });
  final int chapterId;
  final int mangaId;
  final int pageCount;
  final int bytes;
  final bool asCbz;
  final DateTime publishedAt;
  final bool pinned;
  final String revision;

  /// 从 downloads 开始的外部公共目录相对路径。空值沿用私有离线目录。
  final String? externalPath;
}

final class MangaDownloadPreferences {
  const MangaDownloadPreferences({this.quotaBytes = 2 << 30, this.saveAsCbz = true, this.deleteAfterRead = false});

  static const maxTasks = 1000;
  static const headroomBytes = 256 << 20;
  final int quotaBytes;
  final bool saveAsCbz;
  final bool deleteAfterRead;

  MangaDownloadPreferences copyWith({int? quotaBytes, bool? saveAsCbz, bool? deleteAfterRead}) =>
      MangaDownloadPreferences(
        quotaBytes: quotaBytes ?? this.quotaBytes,
        saveAsCbz: saveAsCbz ?? this.saveAsCbz,
        deleteAfterRead: deleteAfterRead ?? this.deleteAfterRead,
      );
}

final class MangaDownloadQuotaUsage {
  const MangaDownloadQuotaUsage({
    required this.quotaBytes,
    required this.usedBytes,
    this.reservedBytes = 0,
    this.stagingBytes = 0,
    this.cacheBytes = 0,
  });
  final int quotaBytes;
  final int usedBytes;
  final int reservedBytes;
  final int stagingBytes;
  final int cacheBytes;
}
