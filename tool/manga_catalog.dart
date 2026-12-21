// dart run tool/manga_catalog.dart --input 配置.json --packages 包目录 --output 暂存目录
//   --signing-key 仓库外私钥.pem (--previous 上次签名目录.json | --first) [--base-url 发布目录地址]
//   [--third-party --key-id 标识]
// 配置含 version、publishedAt、baseUrl（命令行可覆盖），可选 name、website、expiresAt、pluginMetadata 和 withdrawn。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/local/manga_plugin_package.dart';

import 'content_signing.dart';
import 'manga_plugin_pack.dart' show readMangaPluginMetadata;

Future<Uint8List> _packageBytes(File file) async {
  if (await file.length() > mangaPluginByteLimit) throw const FormatException('漫画扩展包过大');
  return file.readAsBytes();
}

/// 旧包可另附同名图标，不改包字节。同一条目只允许一种来源。
Future<({String extension, Uint8List bytes})?> _pluginIcon(File file, MangaPluginPackage package) async {
  final embedded = package.iconBytes;
  var icon = embedded == null ? null : (extension: package.iconExtension!, bytes: embedded);
  for (final entry in mangaPluginIconEntries.entries) {
    final sidecar = File(p.setExtension(file.path, '.${entry.key}'));
    final type = await FileSystemEntity.type(sidecar.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) continue;
    if (icon != null) throw const FormatException('扩展图标重复');
    if (type != FileSystemEntityType.file || await sidecar.length() > mangaPluginIconByteLimit) {
      throw const FormatException('扩展图标必须是 128 KiB 以内的普通文件');
    }
    final data = BytesBuilder(copy: false);
    await for (final chunk in sidecar.openRead(0, mangaPluginIconByteLimit + 1)) {
      data.add(chunk);
    }
    final bytes = data.takeBytes();
    if (mangaPluginIconExtension(bytes) != entry.value) throw const FormatException('扩展图标格式无效');
    icon = (extension: entry.value, bytes: bytes);
  }
  return icon;
}

Map<String, Map<String, Object?>> _configuredMetadata(Map<String, Object?> config) {
  if (!config.containsKey('pluginMetadata')) return const {};
  final raw = config['pluginMetadata'];
  if (raw is! Map<String, Object?> || raw.length > 200) throw const FormatException('扩展说明配置无效');
  final result = <String, Map<String, Object?>>{};
  for (final entry in raw.entries) {
    final data = entry.value;
    if (data is! Map<String, Object?> || !const {'summary', 'changelog'}.containsAll(data.keys)) {
      throw const FormatException('扩展说明需要 summary 或 changelog');
    }
    MangaCatalogPlugin.parseMetadata(data);
    result[entry.key] = data;
  }
  return result;
}

Future<MangaExtensionCatalog> buildMangaCatalog({
  required Map<String, Object?> config,
  required Directory packages,
  required Directory output,
  required List<SigningKey> signers,
  List<TrustedSigningKey> keys = trustedSigningKeys,
  bool thirdParty = false,
  Uint8List? previous,
  String? baseUrl,
}) async {
  // 续签时用本次私钥对应的公钥核对上一版，不能采信旧文件自己声明的公钥。
  final verificationKeys = thirdParty ? [for (final signer in signers) signer.trusted] : keys;
  if (thirdParty && verificationKeys.any((key) => !key.contents.contains(SignedContent.mangaPlugin))) {
    throw const FormatException('签名钥未授权签发漫画目录');
  }
  final old = previous == null ? null : await checkMangaCatalog(previous, keys: verificationKeys);
  final version = config['version'];
  if (version is! int || version <= (old?.version ?? 0)) throw const FormatException('目录版本必须增加');
  final base = baseUrl ?? config['baseUrl'];
  if (base is! String) throw const FormatException('请指定 baseUrl 或 --base-url');
  final Uri origin;
  try {
    origin = mangaHttpsOrigin(base);
  } on MangaRemoteException {
    throw const FormatException('漫画目录需要公网 HTTPS 地址');
  }
  final past = {for (final p in old?.plugins ?? const <MangaCatalogPlugin>[]) (p.id, p.version): p};
  final configured = _configuredMetadata(config);
  final withdrawn = {for (final e in past.entries) if (e.value.withdrawn) e.key};
  final requested = config['withdrawn'] ?? const [];
  if (requested is! List<Object?>) throw const FormatException('下架列表无效');
  for (final item in requested) {
    if (item case {'id': final String id, 'version': final String version}) {
      final key = (id, MangaPluginVersion.parse(version));
      if (!past.containsKey(key)) throw const FormatException('下架目标不在上一版目录中');
      withdrawn.add(key);
    } else {
      throw const FormatException('下架条目需要 id 和 version');
    }
  }

  final entries = <Map<String, Object?>>[];
  for (final key in withdrawn) {
    final item = past[key]!;
    entries.add({
      'id': item.id, 'name': item.name, 'version': item.version.toString(),
      'url': item.url.toString(), 'sha256': item.sha256, 'size': item.size,
      'iconUrl': ?item.iconUrl?.toString(),
      'iconSha256': ?item.iconSha256,
      'minAppBuild': item.minAppBuild, 'apiVersion': item.apiVersion, 'withdrawn': true,
      if (item.languages.isNotEmpty) 'languages': item.languages,
      if (item.summary.isNotEmpty) 'summary': item.summary,
      if (item.changelog.isNotEmpty) 'changelog': item.changelog,
    });
  }
  final files = <String, File>{};
  // 图标是独立的只读副本，按摘要去重，不在内存中保留整批压缩包。
  final icons = <String, Uint8List>{};
  await for (final file in packages.list(followLinks: false)) {
    if (!file.path.endsWith('.sxdmanga')) continue;
    if (file is! File) throw const FormatException('漫画扩展包必须是普通文件');
    final package = parseMangaPluginPackage(await _packageBytes(file));
    final manifest = package.manifest;
    final key = (manifest.id, manifest.version);
    final prior = past[key];
    if (prior != null && prior.sha256 != package.sha256) {
      throw const FormatException('同一扩展版本不能更改哈希');
    }
    if (withdrawn.contains(key)) continue;
    // 普通升级不保留历史包。沿用客户端的 SemVer 优先级，单改构建标签也不能替换在架版本。
    final active = old?.current[manifest.id];
    if (active != null && manifest.version != active.version && manifest.version.compareTo(active.version) <= 0) {
      throw const FormatException('在架扩展只能保留原包或提升语义版本');
    }
    if (entries.length >= 200) throw const FormatException('漫画扩展目录条目过多');
    final metadata = await readMangaPluginMetadata(file);
    if (metadata.containsKey('sha256') && metadata['sha256'] != package.sha256) {
      throw const FormatException('扩展说明与包摘要不匹配，请重新打包');
    }
    files[package.sha256] = file;
    final icon = await _pluginIcon(file, package);
    String? iconHash;
    String? iconUrl;
    if (icon != null) {
      iconHash = sha256.convert(icon.bytes).toString();
      final name = '$iconHash.${icon.extension}';
      icons[name] = icon.bytes;
      iconUrl = '$origin/icons/$name';
    }
    entries.add({
      'id': manifest.id, 'name': manifest.name, 'version': manifest.version.toString(),
      'url': '$origin/plugins/${package.sha256}.sxdmanga', 'sha256': package.sha256, 'size': package.bytes.length,
      'iconUrl': ?iconUrl,
      'iconSha256': ?iconHash,
      'minAppBuild': manifest.minAppBuild, 'apiVersion': manifest.apiVersion,
      'languages': {for (final source in manifest.sources) source.language.toLowerCase()}.toList()..sort(),
      // 目录配置逐字段覆盖包旁的说明，显式空串清除对应字段。
      ...MangaCatalogPlugin.parseMetadata({...metadata, ...?configured[manifest.id]}),
    });
  }
  entries.sort((a, b) {
    final id = (a['id'] as String).compareTo(b['id'] as String);
    return id != 0 ? id : (a['version'] as String).compareTo(b['version'] as String);
  });
  final payload = utf8.encode(jsonEncode({
    'format': 1,
    'version': version,
    if (config['name'] != null) 'name': config['name'],
    if (config['website'] != null) 'website': config['website'],
    'publishedAt': config['publishedAt'],
    if (config['expiresAt'] != null) 'expiresAt': config['expiresAt'],
    'plugins': entries,
  }));
  MangaExtensionCatalog.decode(payload);
  final envelope = await sealSignedEnvelope(payload, SignedContent.mangaPlugin, signers);
  if (thirdParty) {
    envelope['signers'] = [
      for (final key in verificationKeys) {'keyId': key.keyId, 'publicKey': key.publicKey},
    ];
  }
  final bytes = utf8.encode(jsonEncode(envelope));
  final catalog = thirdParty ? (await inspectMangaCatalog(bytes)).catalog : await checkMangaCatalog(bytes, keys: keys);

  // 包逐个复核，最后再替换目录。构建中断时，上一次签名目录仍指向原来的内容寻址文件。
  final plugins = await Directory('${output.path}/plugins').create(recursive: true);
  final stage = await output.createTemp('.manga-');
  try {
    if (icons.isNotEmpty) {
      final directory = Directory('${output.path}/icons');
      if (await FileSystemEntity.isLink(directory.path)) throw const FormatException('图标目录不能是符号链接');
      await directory.create();
      for (final entry in icons.entries) {
        final file = await File('${stage.path}/${entry.key}').writeAsBytes(entry.value, flush: true);
        await file.rename('${directory.path}/${entry.key}');
      }
    }
    for (final entry in files.entries) {
      final copy = await _packageBytes(entry.value);
      if (sha256.convert(copy).toString() != entry.key) throw const FormatException('构建期间扩展包已变化');
      final name = '${entry.key}.sxdmanga';
      final file = await File('${stage.path}/$name').writeAsBytes(copy, flush: true);
      await file.rename('${plugins.path}/$name');
    }
    final file = await File('${stage.path}/catalog.json').writeAsBytes(bytes, flush: true);
    await file.rename('${output.path}/catalog.json');
  } finally {
    await stage.delete(recursive: true);
  }
  return catalog;
}

Future<String> runMangaCatalogCommand(List<String> args) async {
  const requiredOptions = {'--input', '--packages', '--output', '--signing-key'};
  const usage = FormatException(
    '需要 --input、--packages、--output、--signing-key，以及 --previous 或 --first，'
    '可选 --base-url，第三方仓库另加 --third-party --key-id <id>',
  );
  final options = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    final key = args[i];
    if (options.containsKey(key)) throw usage;
    if (key == '--first' || key == '--third-party') {
      options[key] = '';
    } else {
      if (!const {...requiredOptions, '--previous', '--base-url', '--key-id'}.contains(key) ||
          ++i >= args.length || args[i].startsWith('--')) {
        throw usage;
      }
      options[key] = args[i];
    }
  }
  final previous = options['--previous'];
  final keyId = options['--key-id'];
  if (!options.keys.toSet().containsAll(requiredOptions) ||
      (previous == null) != options.containsKey('--first') ||
      (keyId != null) != options.containsKey('--third-party')) {
    throw usage;
  }
  if (keyId != null && !keyIdPattern.hasMatch(keyId)) throw const FormatException('--key-id 无效');
  final config = jsonDecode(await File(options['--input']!).readAsString());
  if (config is! Map<String, Object?>) throw const FormatException('配置必须是 JSON 对象');
  final path = options['--signing-key']!;
  const content = SignedContent.mangaPlugin;
  final SigningKey signer;
  if (keyId == null) {
    signer = await SigningKey.fromPemFile(path, content);
  } else {
    final seed = seedFromPem(await File(path).readAsString());
    final key = TrustedSigningKey(keyId, await publicKeyOfSeed(seed), const {content});
    signer = await SigningKey.fromSeed(seed, content, keys: [key]);
  }
  final catalog = await buildMangaCatalog(
    config: config,
    packages: Directory(options['--packages']!),
    output: Directory(options['--output']!),
    signers: [signer],
    thirdParty: keyId != null,
    previous: previous == null ? null : await readMangaEnvelope(File(previous)),
    baseUrl: options['--base-url'],
  );
  if (keyId == null) return '[MangaCatalog] result=ok version=${catalog.version} plugins=${catalog.plugins.length}';
  final key = MangaRepoSigningKey(keyId: keyId, publicKey: signer.trusted.publicKey);
  return '[MangaCatalog] result=ok mode=third_party version=${catalog.version} plugins=${catalog.current.length} '
      'keyId=$keyId fingerprint=${key.formattedFingerprint}';
}

Future<void> main(List<String> args) async {
  try {
    stdout.writeln(await runMangaCatalogCommand(args));
  } catch (error) {
    stderr.writeln('[MangaCatalog] failed reason=${error is FormatException ? error.message : error.runtimeType}');
    exitCode = 1;
  }
}
