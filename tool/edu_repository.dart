// 适配仓库共享检查和发布准备，工作流只拼这些命令。
// dart run tool/edu_repository.dart check <repo> <out> [--previous catalog.json]
// dart run tool/edu_repository.dart build <repo> <out> --at <UTC> --key <仓库外.pem> [--previous catalog.json]
// 演练用 --test-key 代替 --key，只认固定测试公钥，不能生成正式客户端信任的目录。
// dart run tool/edu_repository.dart verify <out> <catalogURL> <pluginsURL>
// out 是专用空暂存目录。所有命令从主仓库根目录执行。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:superxd/device/edu_distribution_source.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/edu_plugin.dart';

import 'edu_catalog.dart';
import 'edu_plugin_pack.dart' as pack;
import 'edu_runner.dart';
import 'content_signing.dart';

Future<({List<TrustedSigningKey> keys, SigningKey signer})>
eduCheckSigner() async {
  final seed = List<int>.filled(32, 7);
  final keys = [
    TrustedSigningKey('edu-dry-run', await publicKeyOfSeed(seed), {
      SignedContent.eduPlugin,
    }),
  ];
  return (
    keys: keys,
    signer: await SigningKey.fromSeed(
      seed,
      SignedContent.eduPlugin,
      keys: keys,
    ),
  );
}

Future<Map<String, dynamic>> catalogPayload(
  Uint8List bytes,
  List<TrustedSigningKey> keys,
) async {
  final copy = await RelayEduDistribution(const [], keys: keys).verify(bytes);
  final envelope = jsonDecode(utf8.decode(copy.envelope));
  return jsonDecode(
    utf8.decode(
      await openSignedEnvelope(envelope, SignedContent.eduPlugin, keys: keys),
    ),
  ) as Map<String, dynamic>;
}

Future<void> checkEduRepository(Directory repo, Directory output) async {
  if (await output.exists()) throw const FormatException('out 必须是新的暂存目录');
  await output.create(recursive: true);
  await for (final item in Directory(
    '${repo.path}/plugins',
  ).list(followLinks: false)) {
    if (item is Link) throw const FormatException('插件目录不允许链接');
  }
  final directories = [
    Directory('${repo.path}/template'),
    ...await Directory('${repo.path}/plugins')
        .list(followLinks: false)
        .where((f) => f is Directory)
        .cast<Directory>()
        .toList(),
  ];
  if (directories.length > 201) throw const FormatException('插件数量超过目录上限');
  final ids = <String>{};
  for (final directory in directories) {
    await for (final file in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (file is Link) throw const FormatException('插件与样本不允许链接');
    }
    final manifest = EduPluginManifest.decode(
      await File('${directory.path}/manifest.json').readAsBytes(),
      appBuild: int.parse(
        File('pubspec.yaml')
            .readAsStringSync()
            .split(RegExp(r'\nversion: '))[1]
            .split('\n')[0]
            .split('+')[1],
      ),
    );
    if (directory != directories.first &&
        directory.uri.pathSegments.where((p) => p.isNotEmpty).last !=
            manifest.id) {
      throw const FormatException('插件目录名必须等于 id');
    }
    if (directory != directories.first && !ids.add(manifest.id)) {
      throw const FormatException('插件 id 重复');
    }
    final scan = await Process.run('node', [
      'tool/edu_scan.mjs',
      directory.path,
    ]);
    if (scan.exitCode != 0) throw FormatException('投稿扫描 ${scan.stderr}');
    await runEduSamples(directory);
    if (directory != directories.first) {
      await pack.packEduPlugin(
        directory,
        File('${output.path}/${manifest.id}.sxdedu'),
      );
    }
  }
  if (await File('${repo.path}/types/edu_plugin.d.ts').readAsString() !=
      await File('types/edu_plugin.d.ts').readAsString()) {
    throw const FormatException('类型声明与工具钉子不一致');
  }
}

Future<void> verifyEduSite(
  Directory output,
  Uri catalogUrl,
  Uri pluginsUrl, {
  List<TrustedSigningKey> keys = trustedSigningKeys,
}) async {
  final client = CampusHttp('edu_publish');
  try {
    final local = await File('${output.path}/catalog.json').readAsBytes();
    final response = await client.send(
      'GET',
      catalogUrl,
      timeout: const Duration(seconds: 30),
      limit: eduCatalogEnvelopeLimit,
      followRedirects: false,
    );
    if (response.statusCode != 200 || !sameBytes(local, response.bodyBytes)) {
      throw const FormatException('公网目录与本次产物不同');
    }
    final catalog = await catalogPayload(local, keys);
    for (final item in catalog['plugins'] as List) {
      final plugin = EduCatalogPlugin.parse(item, 'plugins');
      if (plugin.withdrawn) continue;
      final package = File('${output.path}/plugins/${plugin.file}');
      if (!await package.exists() ||
          await package.length() != plugin.size ||
          sha256.convert(await package.readAsBytes()).toString() !=
              plugin.sha256) {
        throw const FormatException('本次目录引用的包缺失或哈希不符');
      }
    }
    await for (final file in Directory('${output.path}/plugins').list()) {
      if (file is! File) throw const FormatException('暂存目录包含非文件');
      final remote = await client.send(
        'GET',
        pluginsUrl.resolve(file.uri.pathSegments.last),
        timeout: const Duration(seconds: 60),
        limit: eduPluginPackageLimit,
        followRedirects: false,
      );
      if (remote.statusCode != 200 ||
          !sameBytes(await file.readAsBytes(), remote.bodyBytes)) {
        throw const FormatException('公网包与本次产物不同');
      }
    }
  } finally {
    client.close();
  }
}

bool sameBytes(List<int> a, List<int> b) =>
    a.length == b.length && sha256.convert(a) == sha256.convert(b);
Future<void> main(List<String> args) async {
  String? opt(String name) {
    final i = args.indexOf(name);
    return i < 0 ? null : args[i + 1];
  }

  try {
    if (args.length < 3) {
      throw const FormatException('见 edu_repository.dart 文件头用法');
    }
    final command = args[0];
    if (command == 'verify') {
      await verifyEduSite(
        Directory(args[1]),
        Uri.parse(args[2]),
        Uri.parse(args[3]),
        keys: args.contains('--test-key')
            ? (await eduCheckSigner()).keys
            : trustedSigningKeys,
      );
      return;
    }
    final repo = Directory(args[1]).absolute,
        output = Directory(args[2]).absolute;
    final previous = opt('--previous');
    final old = previous == null ? null : await File(previous).readAsBytes();
    final test = command == 'check' || args.contains('--test-key');
    final ephemeral = await eduCheckSigner();
    final keys = test ? ephemeral.keys : trustedSigningKeys;
    // PR 中的上一份目录仍须按正式公钥验证。
    final previousKeys = command == 'check' && !args.contains('--test-key')
        ? trustedSigningKeys
        : keys;
    final prior = old == null ? null : await catalogPayload(old, previousKeys);
    await checkEduRepository(repo, Directory('${output.path}/packages'));
    final raw = readJson(
      File('${repo.path}/schools.json'),
      eduCatalogPayloadLimit,
    ) as Map<String, dynamic>;
    if (raw.keys.any((k) => !{'schools', 'withdrawn'}.contains(k))) {
      throw const FormatException(
        'schools.json 只含 schools、withdrawn；版本和时间由发布计算',
      );
    }
    final config = {
      ...raw,
      'version': (prior?['version'] as int? ?? 0) + 1,
      'publishedAt': opt('--at') ?? '2026-01-01T00:00:00Z',
    };
    // 检查使用临时签名，但上一版先用正式公钥验过，再重封作比较。
    final compare = prior == null
        ? null
        : command == 'check'
        ? utf8.encode(
            jsonEncode(
              await sealSignedEnvelope(
                utf8.encode(jsonEncode(prior)),
                SignedContent.eduPlugin,
                [ephemeral.signer],
              ),
            ),
          )
        : old;
    await buildEduCatalog(
      config: config,
      packages: Directory('${output.path}/packages'),
      output: Directory('${output.path}/edu'),
      signers: [
        test
            ? ephemeral.signer
            : await SigningKey.fromPemFile(
                opt('--key')!,
                SignedContent.eduPlugin,
              ),
      ],
      keys: keys,
      previous: compare,
    );
    final target = File('${output.path}/edu/catalog.json');
    final next = await catalogPayload(await target.readAsBytes(), keys);
    final unchanged =
        prior != null &&
        eduSampleDifference(prior['plugins'], next['plugins']) == null &&
        eduSampleDifference(prior['schools'], next['schools']) == null;
    if (unchanged) await target.writeAsBytes(old!);
    await File('${output.path}/state.json').writeAsString(
      jsonEncode({
        'changed': !unchanged,
        'empty':
            prior == null &&
            (next['plugins'] as List).isEmpty &&
            (next['schools'] as List).isEmpty,
        'version': unchanged ? prior['version'] : next['version'],
      }),
    );
    stdout.writeln(
      command == 'check'
          ? '[EduRepository] action=check result=ok comparedPrevious=${prior != null}'
          : '[EduRepository] action=build changed=${!unchanged}',
    );
  } catch (error, stack) {
    stderr.writeln(
      error is FormatException
          ? error.message
          : error is EduPluginInvalid
          ? error.message
          : '${error.runtimeType}\n$stack',
    );
    exitCode = 1;
  }
}
