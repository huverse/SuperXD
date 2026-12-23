// 用法与配置见 docs/anime_source_sdk.md。整数版本供设备安装，SemVer 供目录展示与发布检查。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/manga_plugin_models.dart' show MangaRepoSigningKey;
import 'package:superxd/gateway/anime/anime_gateway_http.dart' show animePublicUri;
import 'package:superxd/local/anime_plugin_package.dart';

import 'anime_plugin_pack.dart' show parseAnimeMetadata, readAnimeFile, readAnimePluginMetadata;
import 'content_signing.dart';

typedef _Row = Map<String, Object?>;
typedef _Version = (String, int);

String _publicUrl(Object? value) {
  final uri = value is String ? animePublicUri(value) : null;
  if (uri == null || uri.hasQuery) throw const FormatException('动漫仓库需要无查询参数的公网 HTTPS 地址');
  return uri.toString().replaceFirst(RegExp(r'/+$'), '');
}

Map<String, _Row> _metadata(_Row config) {
  if (!config.containsKey('pluginMetadata')) return const {};
  const invalid = FormatException('动漫扩展说明配置无效');
  final raw = config['pluginMetadata'];
  if (raw is! _Row || raw.length > 200) throw invalid;
  final result = <String, _Row>{};
  for (final entry in raw.entries) {
    final row = entry.value;
    if (!validAnimePluginId(entry.key) ||
        row is! _Row ||
        !const {'semver', 'summary', 'changelog'}.containsAll(row.keys)) {
      throw invalid;
    }
    if (row.containsKey('semver')) animeSemver(row);
    parseAnimeMetadata(row);
    result[entry.key] = row;
  }
  return result;
}

Map<_Version, _Row> _withdrawn(_Row config, AnimeExtensionCatalog? old) {
  final past = {for (final row in old?.plugins ?? const <_Row>[]) (row['id'] as String, row['version'] as int): row};
  final result = {
    for (final entry in past.entries)
      if (entry.value['withdrawn'] == true) entry.key: entry.value,
  };
  final requested = config['withdrawn'] ?? const [];
  if (requested is! List<Object?> || requested.length > 200) throw const FormatException('下架列表无效');
  for (final raw in requested) {
    if (raw case {'id': final String id, 'version': final int version}) {
      final key = (id, version);
      final row = past[key];
      if (row == null) throw const FormatException('下架目标不在上一版目录中');
      result[key] = {...row, 'withdrawn': true};
    } else {
      throw const FormatException('下架条目需要 id 和整数版本');
    }
  }
  return result;
}

void _checkUpgrade(_Row? prior, _Row next) {
  if (prior == null) return;
  final number = next['version'] as int;
  final previous = prior['version'] as int;
  if (number == previous) {
    if (prior['withdrawn'] == true || prior['sha256'] != next['sha256'] || animeSemver(prior) != animeSemver(next)) {
      throw const FormatException('同版扩展不能重新上架、更改哈希或语义版本');
    }
  } else if (number < previous || animeSemver(next).compareTo(animeSemver(prior)) <= 0) {
    throw const FormatException('动漫扩展升级需要同时提升整数版本和语义版本');
  }
}

Future<AnimeExtensionCatalog> buildAnimeCatalog({
  required Map<String, Object?> config,
  required Directory packages,
  required Directory output,
  required List<SigningKey> signers,
  List<TrustedSigningKey> keys = trustedSigningKeys,
  bool thirdParty = false,
  Uint8List? previous,
  String? baseUrl,
}) async {
  const content = SignedContent.animePlugin;
  final signingKeys = signers.map((signer) => signer.trusted).toList();
  if (signers.isEmpty ||
      thirdParty && signers.length != 1 ||
      signingKeys.map((key) => key.keyId).toSet().length != signers.length ||
      signingKeys.any((key) => !key.contents.contains(content) || !keyIdPattern.hasMatch(key.keyId))) {
    throw const FormatException('动漫签名身份无效，第三方仓库只允许一把签名钥');
  }
  // 续签只信任当前私钥对应的身份或官方受信表。允许重新签发过期目录，仍须验证旧签名。
  final pin = thirdParty ? signingKeys.single : null;
  final old = previous == null
      ? null
      : await checkAnimeCatalog(previous, keys: keys, pinnedKey: pin, allowExpired: true);
  final repoId = config['repoId'];
  if (repoId is! String || !validAnimePluginId(repoId) || old != null && repoId != old.repoId) {
    throw const FormatException('仓库标识无效或与上一版不符');
  }
  final version = config['version'];
  if (version is! int || version <= (old?.version ?? 0)) throw const FormatException('目录版本必须增加');
  final base = _publicUrl(baseUrl ?? config['baseUrl']);
  final name = config['name'];
  if (name != null &&
      (name is! String ||
          name.isEmpty ||
          name.length > 80 ||
          name.trim() != name ||
          name.contains(RegExp(r'[\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069<>]')))) {
    throw const FormatException('动漫仓库名称无效');
  }
  final configured = _metadata(config);
  final withdrawn = _withdrawn(config, old);
  final entries = withdrawn.values.toList();
  final files = <String, File>{};
  final icons = <String, Uint8List>{};
  final active = <String>{};
  if (await FileSystemEntity.type(p.normalize(packages.path), followLinks: false) != FileSystemEntityType.directory) {
    throw const FormatException('扩展包目录无效');
  }
  await for (final file in packages.list(followLinks: false)) {
    if (!file.path.endsWith('.sxdanime')) continue;
    if (file is! File) throw const FormatException('动漫扩展包必须是普通文件');
    final package = parseAnimePluginPackage(await readAnimeFile(file, animePluginByteLimit));
    final manifest = package.manifest;
    final id = manifest.id;
    final key = (id, manifest.version);
    final removed = withdrawn[key];
    if (removed != null) {
      if (removed['sha256'] != package.sha256) throw const FormatException('撤回的版本不能更改哈希');
      continue;
    }
    if (entries.length >= 200 || !active.add(id)) throw const FormatException('目录条目过多或同一扩展重复上架');
    final metadata = await readAnimePluginMetadata(file);
    if (metadata.isNotEmpty && metadata['sha256'] != package.sha256) {
      throw const FormatException('扩展说明与包摘要不匹配，请重新打包');
    }
    final notes = {...metadata, ...?configured[id]};
    final item = <String, Object?>{
      'id': id,
      'name': manifest.name,
      'version': manifest.version,
      'semver': notes['semver'] ?? '${manifest.version}.0.0',
      'url': '$base/plugins/${package.sha256}.sxdanime',
      'sha256': package.sha256,
      'size': package.bytes.length,
      'minAppBuild': manifest.minAppBuild,
      'lang': manifest.lang,
      'maxContentRating': manifest.maxContentRating,
      ...parseAnimeMetadata(notes),
    };
    _checkUpgrade(old?.latest[id], item);
    if (package.iconBytes case final bytes?) {
      final digest = sha256.convert(bytes).toString();
      final filename = '$digest.${package.iconExtension}';
      icons[filename] = bytes;
      item['iconUrl'] = '$base/icons/$filename';
      item['iconSha256'] = digest;
    }
    files[package.sha256] = file;
    entries.add(item);
  }
  entries.sort((a, b) {
    final byId = (a['id'] as String).compareTo(b['id'] as String);
    return byId != 0 ? byId : (a['version'] as int).compareTo(b['version'] as int);
  });
  // 暂时缺席不等于撤回。只保存缺席且未撤回的最高版，防止隔期同版换包或降级。
  final history = [
    if (old != null)
      for (final id in old.latest.keys.toList()..sort())
        if (!active.contains(id) && !withdrawn.containsKey((id, old.latest[id]!['version'])))
          {
            for (final field in ['id', 'version', 'sha256']) field: old.latest[id]![field],
            'semver': animeSemver(old.latest[id]!).toString(),
          },
  ];
  final payload = utf8.encode(
    jsonEncode({
      'format': 1,
      'repoId': repoId,
      'version': version,
      'name': ?name,
      if (config['website'] != null) 'website': _publicUrl(config['website']),
      'publishedAt': config['publishedAt'],
      'expiresAt': ?config['expiresAt'],
      'plugins': entries,
      if (history.isNotEmpty) 'history': history,
    }),
  );
  AnimeExtensionCatalog.decode(payload);
  final envelope = await sealSignedEnvelope(payload, content, signers);
  if (thirdParty) {
    final key = signingKeys.single;
    envelope['signers'] = [
      {'keyId': key.keyId, 'publicKey': key.publicKey},
    ];
  }
  final bytes = utf8.encode(jsonEncode(envelope));
  final catalog = await checkAnimeCatalog(bytes, keys: keys, pinnedKey: pin);
  await _publish(output, files, icons, bytes, previous);
  return catalog;
}

// POSIX 的文件锁属于进程，工具入口所在的 isolate 还需防止并发重入。
final _publishing = <String>{};

Future<void> _publish(
  Directory output,
  Map<String, File> files,
  Map<String, Uint8List> icons,
  Uint8List bytes,
  Uint8List? previous,
) async {
  if (await FileSystemEntity.isLink(p.normalize(output.path))) throw const FormatException('发布目录不能是符号链接');
  await output.create(recursive: true);
  final path = await output.resolveSymbolicLinks();
  // 信封每次都由 rename 替换。锁文件独立且常驻，避免后来的进程锁住另一个文件。
  final lock = File(p.join(path, '.catalog.lock'));
  final type = await FileSystemEntity.type(lock.path, followLinks: false);
  if (type != FileSystemEntityType.notFound && type != FileSystemEntityType.file) {
    throw const FormatException('签发锁必须是普通文件');
  }
  const busy = FormatException('无法独占签发目录，请检查权限或等待其他签发任务结束');
  if (!_publishing.add(path)) throw busy;
  RandomAccessFile? handle;
  try {
    try {
      handle = await lock.open(mode: FileMode.append);
      await handle.lock(FileLock.exclusive);
    } on FileSystemException {
      throw busy;
    }
    await _publishLocked(Directory(path), files, icons, bytes, previous);
  } finally {
    try {
      await handle?.close();
    } finally {
      _publishing.remove(path);
    }
  }
}

// 在同一文件系统暂存。包按摘要逐个复核，最后才替换目录，失败时旧目录仍可使用。
Future<void> _publishLocked(
  Directory output,
  Map<String, File> files,
  Map<String, Uint8List> icons,
  Uint8List bytes,
  Uint8List? previous,
) async {
  // 同一输出目录不能首签覆盖，也不能从旧快照分叉。写包前先查一次，替换信封前再核对。
  Future<void> checkPrevious() async {
    final target = File(p.join(output.path, 'catalog.json'));
    final type = await FileSystemEntity.type(target.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.file ||
        previous == null ||
        sha256.convert(await readAnimeEnvelope(target)) != sha256.convert(previous)) {
      throw const FormatException('请使用输出目录当前的 catalog.json 作为 --previous 续签');
    }
  }

  await checkPrevious();
  final plugins = Directory(p.join(output.path, 'plugins'));
  final images = Directory(p.join(output.path, 'icons'));
  for (final dir in [plugins, images]) {
    if (await FileSystemEntity.isLink(p.normalize(dir.path))) throw const FormatException('发布目录不能是符号链接');
    if (dir != images || icons.isNotEmpty) await dir.create(recursive: true);
  }
  final stage = await output.createTemp('.anime-');
  Future<void> write(Directory directory, String name, Uint8List data) async {
    final target = p.join(directory.path, name);
    if (await FileSystemEntity.isLink(target)) throw const FormatException('发布文件不能是符号链接');
    final file = await File(p.join(stage.path, name)).writeAsBytes(data, flush: true);
    await file.rename(target);
  }

  try {
    for (final entry in icons.entries) {
      await write(images, entry.key, entry.value);
    }
    for (final entry in files.entries) {
      final copy = await readAnimeFile(entry.value, animePluginByteLimit);
      if (sha256.convert(copy).toString() != entry.key) throw const FormatException('构建期间扩展包已变化');
      await write(plugins, '${entry.key}.sxdanime', copy);
    }
    await checkPrevious();
    await write(output, 'catalog.json', bytes);
  } finally {
    await stage.delete(recursive: true);
  }
}

Future<String> runAnimeCatalogCommand(List<String> args) async {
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
          ++i >= args.length ||
          args[i].startsWith('--')) {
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
  final config = jsonDecode(utf8.decode(await readAnimeFile(File(options['--input']!), 1 << 20)));
  if (config is! Map<String, Object?>) throw const FormatException('配置必须是 JSON 对象');
  final path = options['--signing-key']!;
  const content = SignedContent.animePlugin;
  final seed = seedFromPem(utf8.decode(await readAnimeFile(File(path), 16 << 10)));
  final signer = await SigningKey.fromSeed(
    seed,
    content,
    keys: keyId == null
        ? trustedSigningKeys
        : [
            TrustedSigningKey(keyId, await publicKeyOfSeed(seed), const {content}),
          ],
  );
  final catalog = await buildAnimeCatalog(
    config: config,
    packages: Directory(options['--packages']!),
    output: Directory(options['--output']!),
    signers: [signer],
    thirdParty: keyId != null,
    previous: previous == null ? null : await readAnimeEnvelope(File(previous)),
    baseUrl: options['--base-url'],
  );
  if (keyId == null) return '[AnimeCatalog] result=ok version=${catalog.version} plugins=${catalog.current.length}';
  final key = MangaRepoSigningKey(keyId: keyId, publicKey: signer.trusted.publicKey);
  return '[AnimeCatalog] result=ok mode=third_party version=${catalog.version} plugins=${catalog.current.length} '
      'keyId=$keyId fingerprint=${key.formattedFingerprint}';
}

Future<void> main(List<String> args) async {
  try {
    stdout.writeln(await runAnimeCatalogCommand(args));
  } catch (error) {
    stderr.writeln(
      '[AnimeCatalog] failed reason=${error is FormatException && error.source == null ? error.message : error.runtimeType}',
    );
    exitCode = 1;
  }
}
