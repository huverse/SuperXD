// 用法：dart run tool/edu_catalog.dart --input 配置.json --packages 包目录 --output 暂存目录
//          --signing-key 仓库外私钥.pem (--previous 上次签名目录.json | --first) [--snapshot 快照文件]
// 输入对象含 version、publishedAt（明确给 UTC）、schools（配置型学校）和可选 withdrawn
// （要下架的 {id,version} 列表；元数据从上次签名目录取）。包目录包含本期全部在架 .sxdedu。
// 初次签发用 --first。拼音来自维护者本机 ICU uconv；在同一版 ICU 上可重复构建。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:superxd/device/edu_distribution_source.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/edu/edu_plugin_package.dart';

import 'content_signing.dart';

Future<List<String>> schoolInitials(List<String> names) async {
  if (names.isEmpty) return [];
  final process = await Process.start('uconv', [
    '-f',
    'UTF-8',
    '-t',
    'UTF-8',
    '-x',
    'Han-Latin; Latin-ASCII; Lower',
  ]);
  final output = process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .toList();
  final errors = process.stderr.drain<void>();
  for (final name in names) {
    process.stdin.writeln(name.replaceAll(RegExp(r'[\r\n]'), ' '));
  }
  await process.stdin.close();
  final lines = await output;
  await errors;
  if (await process.exitCode != 0 || lines.length != names.length) {
    throw const FormatException('ICU 未能生成学校首字母');
  }
  return [
    for (final line in lines)
      RegExp('[a-z]+').allMatches(line).map((word) => word[0]![0]).join(),
  ];
}

void checkEduPublication(EduCatalog next, EduCatalog previous) {
  if (next.version <= previous.version) throw const FormatException('目录版本必须增加');
  final versions = {
    for (final item in previous.plugins) '${item.id}:${item.version}': item,
  };
  for (final item in next.plugins) {
    final old = versions['${item.id}:${item.version}'];
    if (old != null && old.sha256 != item.sha256) {
      throw const FormatException('同一插件版本不能更改哈希');
    }
  }
  final schools = {for (final s in next.schools) s.profile.id: s.profile};
  final previousIds = {for (final s in previous.schools) s.profile.id};
  final newAddresses = {
    for (final s in next.schools)
      if (!previousIds.contains(s.profile.id))
        (s.profile.adapterId, s.profile.origin),
  };
  for (final old in previous.schools.map((s) => s.profile)) {
    final current = schools[old.id];
    if (current != null && current.origin != old.origin) {
      throw const FormatException('学校不能改来源地址');
    }
    if (current == null && newAddresses.contains((old.adapterId, old.origin))) {
      throw const FormatException('学校不能改编号');
    }
    if (current == null && next.current.containsKey(old.adapterId)) {
      throw const FormatException('插件不能移除原有学校');
    }
  }
}

Future<void> buildEduCatalog({
  required Map<String, dynamic> config,
  required Directory packages,
  required Directory output,
  required List<SigningKey> signers,
  required List<TrustedSigningKey> keys,
  Uint8List? previous,
  File? snapshot,
}) async {
  final verifier = RelayEduDistribution(const [], keys: keys);
  try {
    final old = previous == null
        ? null
        : (await verifier.verify(previous)).catalog;
    final entries = <Map<String, Object?>>[];
    final schools = [
      for (final school in config['schools'] as List)
        Map<String, Object?>.from(school as Map),
    ];
    for (final (index, school) in schools.indexed) {
      // 脚本学校只能来自包清单。校验输入后再与包的学校索引合并。
      EduCatalogSchool.parse(school, 'schools[$index]', {});
    }
    final files = <String, File>{};
    for (final file
        in await packages
            .list(followLinks: false)
            .where((f) => f is File && f.path.endsWith('.sxdedu'))
            .cast<File>()
            .toList()) {
      if (await file.length() > eduPluginPackageLimit) {
        throw const FormatException('插件包过大');
      }
      final package = readEduPluginPackage(
        await file.readAsBytes(),
        appBuild: 0x7fffffffffffffff,
      );
      final manifest = package.manifest,
          json = manifest.json,
          fileName = '${package.digest}.sxdedu';
      files[fileName] = file;
      entries.add({
        for (final key in [
          'id',
          'version',
          'apiVersion',
          'minAppBuild',
          'name',
          'systemName',
          'description',
        ])
          key: json[key],
        'file': fileName,
        'size': package.bytes.length,
        'sha256': package.digest,
        'maintainers': [
          for (final item in json['maintainers'] as List) item['name'],
        ],
      });
      for (final school in manifest.schools) {
        schools.add(EduCatalogSchool(school, null).toJson());
      }
    }
    if (previous != null) {
      final payload = await openSignedEnvelope(
        jsonDecode(utf8.decode(previous)),
        SignedContent.eduPlugin,
        keys: keys,
      );
      final past = (jsonDecode(utf8.decode(payload)) as Map)['plugins'] as List;
      final requested = {
        for (final item in (config['withdrawn'] as List? ?? []))
          '${item['id']}:${item['version']}',
      };
      for (final p in past.cast<Map<String, dynamic>>()) {
        if (requested.remove('${p['id']}:${p['version']}') ||
            p['withdrawn'] == true) {
          entries.add({...p, 'withdrawn': true});
        }
      }
      if (requested.isNotEmpty) throw const FormatException('下架目标不在上一版目录中');
    } else if ((config['withdrawn'] as List? ?? []).isNotEmpty) {
      throw const FormatException('首次发布没有可下架的版本');
    }
    int order(Map<String, Object?> a, Map<String, Object?> b) {
      final id = (a['id'] as String).compareTo(b['id'] as String);
      return id != 0
          ? id
          : (a['version'] as String? ?? '').compareTo(
              b['version'] as String? ?? '',
            );
    }

    schools.sort(order);
    entries.sort(order);
    final initials = await schoolInitials([
      for (final school in schools) school['name'] as String,
    ]);
    for (final (i, school) in schools.indexed) {
      if (initials[i].isNotEmpty) {
        school.putIfAbsent('initials', () => initials[i]);
      }
    }
    final payload = utf8.encode(
      jsonEncode({
        'format': 1,
        'version': config['version'],
        'publishedAt': config['publishedAt'],
        'plugins': entries,
        'schools': schools,
      }),
    );
    final catalog = EduCatalog.decode(payload);
    if (old != null) checkEduPublication(catalog, old);
    final bytes = utf8.encode(
      jsonEncode(
        await sealSignedEnvelope(payload, SignedContent.eduPlugin, signers),
      ),
    );
    await verifier.verify(bytes);
    final out = Directory('${output.path}/plugins');
    await out.create(recursive: true);
    for (final entry in files.entries) {
      final target = File('${out.path}/${entry.key}');
      await entry.value.copy(target.path);
      final copy = readEduPluginPackage(
        await target.readAsBytes(),
        appBuild: 0x7fffffffffffffff,
      );
      if ('${copy.digest}.sxdedu' != entry.key) {
        throw const FormatException('构建期间输入插件已变化');
      }
    }
    await File('${output.path}/catalog.json').writeAsBytes(bytes, flush: true);
    if (snapshot != null) await snapshot.writeAsBytes(bytes, flush: true);
  } finally {
    verifier.close();
  }
}

Future<void> main(List<String> args) async {
  String? option(String key) {
    final i = args.indexOf(key);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  try {
    final config = option('--input'),
        packages = option('--packages'),
        out = option('--output'),
        key = option('--signing-key'),
        previous = option('--previous'),
        snapshot = option('--snapshot');
    if (config == null ||
        packages == null ||
        out == null ||
        key == null ||
        (previous == null) != args.contains('--first')) {
      throw const FormatException(
        '需要 --input、--packages、--output、--signing-key，以及 --previous 或 --first',
      );
    }
    await buildEduCatalog(
      config:
          jsonDecode(await File(config).readAsString()) as Map<String, dynamic>,
      packages: Directory(packages),
      output: Directory(out),
      signers: [await SigningKey.fromPemFile(key, SignedContent.eduPlugin)],
      keys: trustedSigningKeys,
      previous: previous == null ? null : await File(previous).readAsBytes(),
      snapshot: snapshot == null ? null : File(snapshot),
    );
  } catch (error) {
    stderr.writeln(
      error is EduPluginInvalid
          ? error.message
          : error is FormatException
          ? error.message
          : '生成失败（${error.runtimeType}）',
    );
    exitCode = 1;
  }
}
