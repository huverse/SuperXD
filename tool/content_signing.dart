import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:superxd/device/anime_signed_verifier.dart';
import 'package:superxd/device/edu_distribution_source.dart';
import 'package:superxd/device/manga_signed_verifier.dart';

import 'package:cryptography/cryptography.dart';
import 'package:superxd/device/relay_note_feed.dart';
import 'package:superxd/device/relay_release_feed.dart';
import 'package:superxd/device/relay_rollout_feed.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/toolbox/cinema/cinema_rule.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/developer_note.dart';
import 'package:superxd/domain/rollout.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart' show animePublicUri;
import 'package:superxd/local/anime_plugin_package.dart' show animePluginByteLimit, validAnimePluginId;

import 'anime_plugin_pack.dart' show parseAnimeMetadata, readAnimeFile;

// 更新清单与开发者的话的签名与核对（人工决策见 lib/device/signed_content.dart）。release_manifest.dart、developer_notes.dart 用它签名；
// 流水线签完再用它的 check-release、check-notes 按客户端源码里内置的公钥与客户端的解析代码验一遍，对不上就停。
// 私钥是 PKCS#8 PEM（openssl genpkey -algorithm ed25519 生成），放在仓库外；这里只读文件，不打印私钥的任何部分。
// 运行：
//   dart run tool/content_signing.dart check-release <清单.json> --channel alpha
//   dart run tool/content_signing.dart check-notes <developer_notes.json>
//   dart run tool/content_signing.dart check-rollout <rollout.json>
//   dart run tool/content_signing.dart check-flags <flags.json>
//   dart run tool/content_signing.dart check-cinema <cinema.json>
//   dart run tool/content_signing.dart check-edu <catalog.json>
//   dart run tool/content_signing.dart check-manga <catalog.json> [--third-party]
//   PUB_HOSTED_URL=https://pub.dev dart run tool/content_signing.dart check-anime <catalog.json> [--third-party]
//   dart run tool/content_signing.dart public-key <私钥.pem>      换钥时取新钥的公钥，写进 lib/device/signed_content.dart
const releaseAbis = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];

final _ed25519 = Ed25519();

// openssl 生成的 Ed25519 私钥 DER 固定 48 字节：前 16 字节是版本与算法标识，后 32 字节是私钥种子。
const _pkcs8Ed25519Prefix = [0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20];

List<int> seedFromPem(String text) {
  final body = RegExp(r'-----BEGIN PRIVATE KEY-----([A-Za-z0-9+/=\s]+)-----END PRIVATE KEY-----').firstMatch(text)?[1];
  if (body == null) throw const FormatException('私钥不是 PKCS#8 PEM');
  final der = base64.decode(body.replaceAll(RegExp(r'\s'), ''));
  if (der.length != 48 || [for (var index = 0; index < 16; index++) der[index] == _pkcs8Ed25519Prefix[index]].contains(false)) {
    throw const FormatException('私钥不是 Ed25519');
  }
  return der.sublist(16);
}

Future<String> publicKeyOfSeed(List<int> seed) async => base64UrlNoPad((await (await _ed25519.newKeyPairFromSeed(seed)).extractPublicKey()).bytes);

// 一把能用的签名钥：私钥种子推出的公钥必须是源码里内置的那一把、且能签这类内容，否则拒绝（机密里的私钥和源码对不上就停）。
class SigningKey {
  SigningKey._(this.trusted, this._seed);
  final TrustedSigningKey trusted;
  final List<int> _seed;

  static Future<SigningKey> fromSeed(List<int> seed, SignedContent content, {List<TrustedSigningKey> keys = trustedSigningKeys}) async {
    final publicKey = await publicKeyOfSeed(seed);
    final trusted = keys.where((key) => key.publicKey == publicKey).firstOrNull;
    if (trusted == null) throw const FormatException('这把私钥的公钥不在 lib/device/signed_content.dart 的受信列表里');
    if (!trusted.contents.contains(content)) throw FormatException('${trusted.keyId} 不能签 ${content.name}');
    return SigningKey._(trusted, seed);
  }

  static Future<SigningKey> fromPemFile(String path, SignedContent content, {List<TrustedSigningKey> keys = trustedSigningKeys}) async =>
      fromSeed(seedFromPem(await File(path).readAsString()), content, keys: keys);
}

// 对载荷原样的字节签名，每把钥一个签名。
Future<Map<String, Object>> sealSignedEnvelope(List<int> payload, SignedContent content, List<SigningKey> signers) async {
  if (signers.isEmpty || signers.length > signedEnvelopeSignatureMax) throw FormatException('签名钥要 1 到 $signedEnvelopeSignatureMax 把');
  final message = signedMessage(content, payload);
  return {
    'signed': base64UrlNoPad(payload),
    'signatures': [
      for (final signer in signers)
        {
          'keyId': signer.trusted.keyId,
          'sig': base64UrlNoPad((await _ed25519.sign(message, keyPair: await _ed25519.newKeyPairFromSeed(signer._seed))).bytes),
        },
    ],
  };
}

// 按中转的做法给每个架构拼出返回（明文字段加这个架构的信封），交给客户端的解析代码：每个架构都要验得过，且与明文字段一致。
Future<void> checkReleaseManifest(Map<String, Object?> manifest, {required String channel, String baseUrl = 'http://relay.invalid', List<TrustedSigningKey> keys = trustedSigningKeys}) async {
  final envelopes = manifest['envelopes'];
  final apks = manifest['apks'];
  if (envelopes is! Map || apks is! List) throw const FormatException('清单没有 envelopes 或 apks');
  for (final abi in releaseAbis) {
    final response = {...manifest, 'envelope': envelopes[abi]}
      ..remove('envelopes')
      ..remove('apks');
    final release = await parseSignedAppRelease(response, baseUrl: baseUrl, channel: channel, abi: abi, keys: keys);
    final apk = apks.whereType<Map<String, Object?>>().where((item) => item['abi'] == abi).firstOrNull;
    final same = release.versionCode == manifest['versionCode'] &&
        release.versionName == manifest['versionName'] &&
        release.publishedAt == DateTime.parse(manifest['publishedAt']! as String) &&
        release.minSupportedVersionCode == manifest['minSupportedVersionCode'] &&
        release.notes == manifest['notes'] &&
        release.releasePage.toString() == manifest['releasePage'] &&
        (apk == null
            ? release.apk == null
            : release.apk?.url.toString() == '$baseUrl/v1/app/files/${apk['file']}' && release.apk?.size == apk['size'] && release.apk?.sha256 == apk['sha256']);
    if (!same) throw FormatException('$abi 签名载荷与明文字段不一致');
    // iOS 取 arm64 那份、不要安装包。
    if (abi == 'arm64-v8a') await parseSignedAppRelease(response, baseUrl: baseUrl, channel: channel, abi: abi, packages: false, keys: keys);
    stdout.writeln('[ContentSigning] action=check_release abi=$abi versionCode=${release.versionCode} rollout=${release.rollout.map((stage) => stage.percent).join(',')} keyIds=${_keyIds(envelopes[abi])}');
  }
}

// 签好的文件必须带信封（中转上没放文件时的「空列表不带信封」只是服务端的返回，不是签好的文件）；验得过且与明文一致。
Future<void> checkDeveloperNotes(Map<String, Object?> file, {List<TrustedSigningKey> keys = trustedSigningKeys}) async {
  if (file['envelope'] == null) throw const FormatException('开发者的话没有签名信封');
  final signed = await decodeSignedDeveloperNotes(file, keys: keys);
  final plain = decodeDeveloperNotes(file);
  String digest(List<DeveloperNote> notes) => jsonEncode(encodeDeveloperNotes(notes));
  if (digest(signed) != digest(plain)) throw const FormatException('签名载荷与明文 notes 不一致');
  stdout.writeln('[ContentSigning] action=check_notes count=${signed.length} keyIds=${_keyIds(file['envelope'])}');
}

// 灰度配置同开发者的话：签好的文件必须带信封，验得过且与明文 flags 一致。
Future<void> checkRolloutConfig(Map<String, Object?> file, {List<TrustedSigningKey> keys = trustedSigningKeys}) async {
  if (file['envelope'] == null) throw const FormatException('灰度配置没有签名信封');
  final signed = await decodeSignedRolloutConfig(file, keys: keys);
  final plain = decodeRolloutConfig({'flags': file['flags'], if (file.containsKey('levels')) 'levels': file['levels'], if (file.containsKey('unlocks')) 'unlocks': file['unlocks']});
  if (jsonEncode(encodeRolloutConfig(signed)) != jsonEncode(encodeRolloutConfig(plain))) throw const FormatException('签名载荷与明文 flags、levels、unlocks 不一致');
  // 第 1 版要给 alpha.28 及以前的解码读：开关只有 id 加 percent 或 stages，多一个字段旧版本就整份拒收。
  if (signed.rules.values.any((rule) => rule.conditional)) throw const FormatException('第 1 版里有带条件或参数的开关');
  stdout.writeln('[ContentSigning] action=check_rollout flags=${signed.rules.length} keyIds=${_keyIds(file['envelope'])}');
}

// 第 2 版（flags.json）：只有版本号与签名信封，载荷用客户端的解码读得出（人工决策见 lib/domain/rollout.dart 文件头 11-16 那条）。
Future<RolloutConfig> checkFlagsConfig(Map<String, Object?> file, {List<TrustedSigningKey> keys = trustedSigningKeys}) async {
  if (file.length != 2 || file['version'] != 2 || file['envelope'] == null) throw const FormatException('第 2 版灰度配置要只有 version 2 与签名信封');
  final config = decodeRolloutConfig(jsonDecode(utf8.decode(await openSignedEnvelope(file['envelope'], SignedContent.rollout, keys: keys))));
  stdout.writeln('[ContentSigning] action=check_flags flags=${config.rules.length} keyIds=${_keyIds(file['envelope'])}');
  return config;
}

// 电影院的片源规则包（cinema.json）：只有版本号与签名信封，载荷用客户端的解码读得出（人工决策见 lib/toolbox/cinema/cinema_service.dart 文件头）。
Future<CinemaPackage> checkCinemaRules(Map<String, Object?> file, {List<TrustedSigningKey> keys = trustedSigningKeys}) async {
  if (file.length != 2 || file['version'] != 1 || file['envelope'] == null) throw const FormatException('片源规则包要只有 version 1 与签名信封');
  final package = decodeCinemaPackage(await openSignedEnvelope(file['envelope'], SignedContent.cinema, keys: keys));
  stdout.writeln('[ContentSigning] action=check_cinema version=${package.version} rules=${package.rules.length} keyIds=${_keyIds(file['envelope'])}');
  return package;
}

const _mangaEnvelopeLimit = 2 << 20;

Future<Uint8List> readMangaEnvelope(File file) async {
  try {
    if (await file.length() > _mangaEnvelopeLimit) throw const FormatException('漫画目录文件过大');
    return await file.readAsBytes();
  } on FileSystemException {
    throw const FormatException('无法读取漫画目录文件');
  }
}

Object? _mangaEnvelope(Uint8List bytes) {
  if (bytes.length > _mangaEnvelopeLimit) throw const FormatException('漫画目录文件过大');
  return jsonDecode(utf8.decode(bytes));
}

Future<MangaExtensionCatalog> checkMangaCatalog(Uint8List bytes, {List<TrustedSigningKey> keys = trustedSigningKeys}) async {
  final payload = await openSignedEnvelope(_mangaEnvelope(bytes), SignedContent.mangaPlugin, keys: keys);
  return MangaExtensionCatalog.decode(payload);
}

Future<({MangaExtensionCatalog catalog, MangaRepoSigningKey signer, bool official})> inspectMangaCatalog(Uint8List bytes) async {
  final verified = await const DeviceMangaSignedVerifier().inspect(_mangaEnvelope(bytes));
  return (catalog: MangaExtensionCatalog.decode(verified.payload), signer: verified.signer, official: verified.official);
}

String _keyIds(Object? envelope) => switch (envelope) {
  {'signatures': final List<Object?> signatures} => [for (final item in signatures) if (item case {'keyId': final String keyId}) keyId].join(','),
  _ => '',
};

Future<void> main(List<String> args) async {
  try {
    switch (args) {
      case ['check-release', final path, '--channel', final channel]:
        await checkReleaseManifest(jsonDecode(await File(path).readAsString()) as Map<String, Object?>, channel: channel);
      case ['check-notes', final path]:
        await checkDeveloperNotes(jsonDecode(await File(path).readAsString()) as Map<String, Object?>);
      case ['check-rollout', final path]:
        await checkRolloutConfig(jsonDecode(await File(path).readAsString()) as Map<String, Object?>);
      case ['check-flags', final path]:
        await checkFlagsConfig(jsonDecode(await File(path).readAsString()) as Map<String, Object?>);
      case ['check-cinema', final path]:
        await checkCinemaRules(jsonDecode(await File(path).readAsString()) as Map<String, Object?>);
      case ['check-manga', final path]:
        final catalog = await checkMangaCatalog(await readMangaEnvelope(File(path)));
        stdout.writeln('[MangaCatalog] action=verify version=${catalog.version} plugins=${catalog.plugins.length}');
      case ['check-manga', final path, '--third-party']:
        final result = await inspectMangaCatalog(await readMangaEnvelope(File(path)));
        stdout.writeln(
          '[MangaCatalog] action=verify mode=${result.official ? 'official' : 'third_party'} '
          'version=${result.catalog.version} plugins=${result.catalog.current.length} '
          'keyId=${result.signer.keyId} fingerprint=${result.signer.formattedFingerprint}',
        );
      case ['check-anime', final path]:
        final catalog = await checkAnimeCatalog(await readAnimeEnvelope(File(path)));
        stdout.writeln('[AnimeCatalog] action=verify mode=official version=${catalog.version} plugins=${catalog.current.length}');
      case ['check-anime', final path, '--third-party']:
        final result = await inspectAnimeCatalog(await readAnimeEnvelope(File(path)));
        stdout.writeln(
          '[AnimeCatalog] action=verify mode=${result.official ? 'official' : 'third_party'} '
          'version=${result.catalog.version} plugins=${result.catalog.current.length} '
          'keyId=${result.signer.keyId} fingerprint=${result.signer.formattedFingerprint}',
        );
      case ['check-edu', final path]:
        final source = RelayEduDistribution(const []);
        try {
          final file = File(path);
          if (await file.length() > eduCatalogEnvelopeLimit) throw const FormatException('教务目录文件过大');
          final copy = await source.verify(Uint8List.fromList(await file.readAsBytes()));
          stdout.writeln('[EduCatalog] action=verify version=${copy.catalog.version}');
        } finally { source.close(); }
      case ['public-key', final path]:
        stdout.writeln(await publicKeyOfSeed(seedFromPem(await File(path).readAsString())));
      default:
        stderr.writeln('usage: PUB_HOSTED_URL=https://pub.dev dart run tool/content_signing.dart check-release <file> --channel <channel> | check-notes <file> | check-rollout <file> | check-flags <file> | check-cinema <file> | check-edu <file> | check-manga <file> [--third-party] | check-anime <file> [--third-party] | public-key <pem>');
        exitCode = 64;
    }
  } on FormatException catch (error) {
    stderr.writeln('[ContentSigning] failed reason=${error.message}');
    exitCode = 1;
  } on SignedEnvelopeException catch (error) {
    stderr.writeln('[ContentSigning] failed errorType=SignedEnvelopeException reason=${error.reason}');
    exitCode = 1;
  } on EduPluginInvalid catch (error) {
    stderr.writeln('[ContentSigning] failed field=${error.field} reason=${error.reason}');
    exitCode = 1;
  } on CinemaRuleException catch (error) {
    stderr.writeln('[ContentSigning] failed errorType=CinemaRuleException reason=${error.message}');
    exitCode = 1;
  }
}

const _animeLimit = 2 << 20;
const _badCatalog = FormatException('动漫目录格式无效');
typedef _Row = Map<String, Object?>;

Future<Uint8List> readAnimeEnvelope(File file) async {
  try {
    return await readAnimeFile(file, _animeLimit);
  } on FileSystemException {
    throw const FormatException('无法读取动漫目录文件');
  }
}

_Row _animeJson(Uint8List bytes) {
  try {
    final value = jsonDecode(utf8.decode(bytes));
    if (value is _Row) return value;
  } on FormatException {
    // 解析错误中可能含外部提供的原文。
  }
  throw _badCatalog;
}

_Row _animeEnvelope(Uint8List bytes) {
  if (bytes.isEmpty || bytes.first == 0xef || bytes.length > _animeLimit) throw _badCatalog;
  return _animeJson(bytes);
}

DateTime _animeTime(Object? raw) {
  if (raw is! String || !RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z$').hasMatch(raw)) {
    throw _badCatalog;
  }
  final value = DateTime.tryParse(raw);
  if (value == null || !raw.startsWith(value.toIso8601String().substring(0, 19))) throw _badCatalog;
  return value;
}

bool _isHash(Object? value) => value is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

void _animeAssets(_Row row) {
  final url = row['url'];
  final size = row['size'];
  final build = row['minAppBuild'] ?? 0;
  final uri = url is String ? animePublicUri(url) : null;
  if (uri == null ||
      uri.hasQuery ||
      !_isHash(row['sha256']) ||
      size is! int ||
      size < 1 ||
      size > animePluginByteLimit ||
      build is! int ||
      build < 0 ||
      build > 0x7fffffff) {
    throw _badCatalog;
  }
  if (row.containsKey('iconUrl') || row.containsKey('iconSha256')) {
    final hash = row['iconSha256'];
    final icon = row['iconUrl'];
    if (!_isHash(hash) ||
        icon is! String ||
        !{'png', 'webp'}.any((ext) => uri.resolve('../icons/$hash.$ext').toString() == icon)) {
      throw _badCatalog;
    }
  }
}

MangaPluginVersion animeSemver(Map<String, Object?> row) {
  try {
    return MangaPluginVersion.parse(row.containsKey('semver') ? row['semver'] : "${row['version']}.0.0");
  } on FormatException {
    throw const FormatException('动漫扩展的 semver 无效');
  }
}

// 应用内的 _Catalog 仅在 AnimeExtensionService 写仓库时可用。命令行只读解析相同字段，
// 同时保留客户端不存储的签发说明、图标和跨期最高版。真实安装与撤回见工具链测试。
final class AnimeExtensionCatalog {
  AnimeExtensionCatalog._(this.repoId, this.version);
  final String repoId;
  final int version;
  final plugins = <_Row>[];
  final current = <String, _Row>{};
  final latest = <String, _Row>{};

  static AnimeExtensionCatalog decode(Uint8List payload, {bool allowExpired = false}) {
    if (payload.length > 1 << 20) throw _badCatalog;
    final data = _animeJson(payload);
    final repo = data['repoId'];
    final version = data['version'];
    final entries = data['plugins'];
    final history = data['history'] ?? const [];
    if (data['format'] is! int ||
        data['format'] != 1 ||
        repo is! String ||
        !validAnimePluginId(repo) ||
        version is! int ||
        version <= 0 ||
        version > 0x1fffffffffffff ||
        entries is! List<Object?> ||
        entries.length > 200 ||
        history is! List<Object?> ||
        history.length > 1024) {
      throw _badCatalog;
    }
    final now = DateTime.now().toUtc();
    final published = _animeTime(data['publishedAt']);
    final expiry = data['expiresAt'] == null ? null : _animeTime(data['expiresAt']);
    if (published.isAfter(now.add(const Duration(minutes: 5))) ||
        expiry != null && (!expiry.isAfter(published) || !allowExpired && !expiry.isAfter(now))) {
      throw const FormatException('动漫目录不在有效期内');
    }
    final catalog = AnimeExtensionCatalog._(repo, version);
    final seen = <(String, int)>{};
    final absent = <String>{};
    for (final (index, row) in [...entries, ...history].indexed) {
      if (row is! _Row) throw _badCatalog;
      final id = row['id'];
      final number = row['version'];
      if (id is! String ||
          !validAnimePluginId(id) ||
          number is! int ||
          number < 1 ||
          number > 0x7fffffff ||
          !seen.add((id, number))) {
        throw _badCatalog;
      }
      final prior = catalog.latest[id];
      final newer = prior == null || number > (prior['version'] as int);
      animeSemver(row);
      if (index >= entries.length) {
        if (!newer ||
            !absent.add(id) ||
            catalog.current.containsKey(id) ||
            !_isHash(row['sha256']) ||
            row.containsKey('withdrawn')) {
          throw _badCatalog;
        }
      } else {
        if (row.containsKey('withdrawn') && row['withdrawn'] is! bool) throw _badCatalog;
        parseAnimeMetadata(row);
        if (row['withdrawn'] != true) {
          if (catalog.current.containsKey(id)) throw _badCatalog;
          _animeAssets(row);
          catalog.current[id] = row;
        }
        catalog.plugins.add(row);
      }
      if (newer) catalog.latest[id] = row;
    }
    if (catalog.latest.length > 1024 || catalog.current.keys.any((id) => catalog.latest[id] != catalog.current[id])) {
      throw _badCatalog;
    }
    return catalog;
  }
}

Future<AnimeExtensionCatalog> checkAnimeCatalog(
  Uint8List bytes, {
  List<TrustedSigningKey> keys = trustedSigningKeys,
  TrustedSigningKey? pinnedKey,
  bool allowExpired = false,
}) async {
  final envelope = _animeEnvelope(bytes);
  // 与 AnimeExtensionService._open 一致。设备验签回调只接收公钥，入口另查唯一的签名标识。
  if (pinnedKey != null) {
    final signatures = envelope['signatures'];
    if (!pinnedKey.contents.contains(SignedContent.animePlugin) ||
        signatures is! List<Object?> ||
        signatures.length != 1 ||
        signatures.single is! _Row ||
        (signatures.single as _Row)['keyId'] != pinnedKey.keyId) {
      throw const SignedEnvelopeException('unverified');
    }
  }
  final payload = await DeviceAnimeSignedVerifier(keys: keys)
      .verify(envelope, pinnedPublicKeyBase64: pinnedKey?.publicKey);
  return AnimeExtensionCatalog.decode(payload, allowExpired: allowExpired);
}

// 自荐公钥只用于预览。续签必须把本次私钥对应的身份交给 checkAnimeCatalog。
Future<({AnimeExtensionCatalog catalog, MangaRepoSigningKey signer, bool official})> inspectAnimeCatalog(
  Uint8List bytes,
) async {
  final envelope = _animeEnvelope(bytes);
  const verifier = DeviceAnimeSignedVerifier();
  for (final key in trustedSigningKeys.where((key) => key.contents.contains(SignedContent.animePlugin))) {
    try {
      final payload = await DeviceAnimeSignedVerifier(keys: [key]).verify(envelope);
      return (
        catalog: AnimeExtensionCatalog.decode(payload),
        signer: MangaRepoSigningKey(keyId: key.keyId, publicKey: key.publicKey),
        official: true,
      );
    } on SignedEnvelopeException catch (error) {
      if (error.reason != 'unverified') rethrow;
    }
  }
  if (envelope
      case {
        'signatures': [{'keyId': final String id}],
        'signers': [{'keyId': final String declared, 'publicKey': final String publicKey}],
      }
      when declared == id) {
    final signer = MangaRepoSigningKey(keyId: id, publicKey: publicKey);
    final payload = await verifier.verify(envelope, pinnedPublicKeyBase64: signer.publicKey);
    return (catalog: AnimeExtensionCatalog.decode(payload), signer: signer, official: false);
  }
  throw const SignedEnvelopeException('unverified');
}
