import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/rollout.dart';

import 'content_signing.dart';

// 生成应用内更新的版本清单（发版流水线 .github/workflows/release.yml 调用，也可手动运行）：读 pubspec.yaml 的版本、目录里各架构的安装包（SuperXD-<版本名>-<架构>.apk）
// 与一份面向用户的简短更新说明，算出大小与 SHA-256，写成 <渠道>.json。清单与安卓安装包传到中转服务器的 releases 目录，
// 步骤见 CONTRIBUTING.md「版本与发布」。最低可用版本平时为 0，只有旧版已无法正常使用时才调高（会逼旧版必须更新）。
// 签名（人工决策见 lib/device/signed_content.dart）：中转按架构挑安装包后重新拼返回，所以每个架构各签一份载荷（渠道、架构、版本、
// 最低可用版本、更新说明、发布页与这个架构的安装包），放进 envelopes，中转原样透传；新客户端只认它。顶层的明文字段与 apks
// 留给 1.0.0-alpha.15 及以前不验签的旧客户端。--signing-key 可以给多把（换钥时新旧各签一份），每把都必须是源码里内置的受信公钥。
// 运行：
//   dart run tool/release_manifest.dart --apks <安装包目录> --notes <更新说明.txt> --out <输出目录> --signing-key <私钥.pem> [--channel alpha] [--min-supported 0] [--rollout 20,50,100]
// 分批更新（人工决策见 lib/domain/rollout.dart）：--rollout 是从发布时刻起每天一档的放量百分比（只增、最后一档 100），写进每个架构的签名载荷；
// 不给就是全量。明文字段不带它（中转按白名单校验明文清单，旧客户端也不认），发版后要暂停或直接全量改维护者本机的灰度配置、用 tool/rollout_publish.sh 上传。
// 中转按 128KB 封顶读清单文件（server/src/common/relay_limits.ts 的 appReleaseFileMaxBytes）：三份信封加明文，更新说明写满 4000 字也不到 70KB。
const releaseManifestFileMaxBytes = 128 * 1024;

// 一个架构的签名载荷：字段顺序固定，签的是 jsonEncode 出来的确切字节。
Map<String, Object?> releasePayload({
  required String channel,
  required String abi,
  required Map<String, Object?> manifest,
  required Map<String, Object?>? apk,
  List<Map<String, Object?>>? rollout,
}) => {
  'channel': channel,
  'abi': abi,
  'versionCode': manifest['versionCode'],
  'versionName': manifest['versionName'],
  'publishedAt': manifest['publishedAt'],
  'minSupportedVersionCode': manifest['minSupportedVersionCode'],
  'notes': manifest['notes'],
  'releasePage': manifest['releasePage'],
  'apk': apk == null ? null : {'file': apk['file'], 'size': apk['size'], 'sha256': apk['sha256']},
  'rollout': rollout,
};

// --rollout 20,50,100：从发布时刻起第 i 天放到第 i 个百分比；只增、最后一档 100、最多 rolloutStageLimit 档。
List<Map<String, Object?>> rolloutStagesOf(String spec, DateTime publishedAt) {
  final percents = [for (final part in spec.split(',')) int.tryParse(part.trim())];
  if (percents.isEmpty || percents.length > rolloutStageLimit || percents.any((percent) => percent == null || percent < 1 || percent > 100) || percents.last != 100) {
    throw const FormatException('--rollout 要写 1–100 的整数、逗号隔开、最后一档 100，如 20,50,100');
  }
  for (var index = 1; index < percents.length; index++) {
    if (percents[index]! <= percents[index - 1]!) throw const FormatException('--rollout 的百分比要逐档变大');
  }
  return [for (var index = 0; index < percents.length; index++) {'from': publishedAt.toUtc().add(Duration(days: index)).toIso8601String(), 'percent': percents[index]}];
}

String defaultReleasePage(String pubspecVersion) => 'https://github.com/huverse/SuperXD/releases/tag/v$pubspecVersion';

// [人工决策-2026-12-15 09:59:41] 鸿蒙与 iOS 共用 GitHub Release 页，用户下载未签名包后自行签名。清单公开可读，不携带下载令牌。
void _checkOhosPage(Object? value) {
  final uri = value is String ? Uri.tryParse(value) : null;
  if (uri == null || !uri.isScheme('https') || uri.host.isEmpty || uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment ||
      uri.toString() != value || uri.toString().length > 500 || uri.path.toLowerCase().endsWith('.apk')) {
    throw const FormatException('鸿蒙需要有效的 HTTPS 发布页，不能包含账号、查询参数或片段');
  }
}

Future<String> ohosReleaseVersion(File hap, int versionCode) async {
  final input = InputFileStream(hap.path);
  try {
    final file = ZipDecoder().decodeStream(input).findFile('module.json');
    if (file == null || file.size > 1024 * 1024) throw const FormatException('缺少有效的鸿蒙包信息');
    final data = jsonDecode(utf8.decode(file.content));
    if (data case {
      'app': {'bundleName': 'com.superxd.superxd', 'debug': false, 'versionCode': final int code, 'versionName': final String name},
      'module': {'name': 'entry'},
    } when code == versionCode && code > 0 && name.isNotEmpty && name.length <= 64) {
      return name;
    }
    throw const FormatException('需要与 pubspec 构建号一致的鸿蒙 Release 主包');
  } finally {
    await input.close();
  }
}

// 明文清单加每个架构各一份信封；没有这个架构的安装包时载荷里 apk 为空（客户端改用发布页）。
Future<Map<String, Object?>> signReleaseManifest(Map<String, Object?> manifest, {required String channel, required List<SigningKey> signers, List<Map<String, Object?>>? rollout}) async {
  final apks = (manifest['apks']! as List).cast<Map<String, Object?>>();
  if (channel == 'ohos') {
    if (apks.isNotEmpty) throw const FormatException('鸿蒙渠道不能包含安卓安装包');
    _checkOhosPage(manifest['releasePage']);
  }
  return {
    ...manifest,
    'envelopes': {
      for (final abi in releaseAbis)
        abi: await sealSignedEnvelope(
          utf8.encode(jsonEncode(releasePayload(channel: channel, abi: abi, manifest: manifest, apk: apks.where((item) => item['abi'] == abi).firstOrNull, rollout: rollout))),
          SignedContent.release,
          signers,
        ),
    },
  };
}

String encodeReleaseManifestFile(Map<String, Object?> manifest) {
  final json = '${const JsonEncoder.withIndent('  ').convert(manifest)}\n';
  final bytes = utf8.encode(json).length;
  if (bytes > releaseManifestFileMaxBytes) throw FormatException('清单 $bytes 字节，超过中转的上限 $releaseManifestFileMaxBytes');
  return json;
}

Future<void> main(List<String> args) async {
  try {
    await generateReleaseManifest(args);
  } on FormatException catch (error) {
    stderr.writeln('[ReleaseManifest] failed reason=${error.message}');
    exitCode = 2;
  }
}

Future<void> generateReleaseManifest(List<String> args, {List<TrustedSigningKey> keys = trustedSigningKeys}) async {
  final options = <String, String>{};
  final signingKeys = <String>[];
  for (var index = 0; index + 1 < args.length; index += 2) {
    if (args[index] == '--signing-key') {
      signingKeys.add(args[index + 1]);
    } else {
      options[args[index].replaceFirst('--', '')] = args[index + 1];
    }
  }
  final apks = options['apks'], notesFile = options['notes'], out = options['out'];
  final channel = options['channel'] ?? 'alpha';
  final minSupported = int.tryParse(options['min-supported'] ?? '0');
  final ohos = channel == 'ohos';
  final hap = options['hap'], releasePage = options['release-page'], testPage = options['test-page'];
  final pageOverride = releasePage ?? testPage;
  if (!RegExp(r'^[a-z][a-z0-9_-]{0,31}$').hasMatch(channel) || args.length.isOdd ||
      (releasePage != null && testPage != null) ||
      (ohos ? hap == null || apks != null : apks == null || hap != null || pageOverride != null) ||
      notesFile == null || out == null || signingKeys.isEmpty || minSupported == null || minSupported < 0) {
    throw const FormatException('usage: dart run tool/release_manifest.dart (--apks <dir> | --channel ohos --hap <file> [--release-page <https-url> | --test-page <https-url>]) --notes <file> --out <dir> --signing-key <pem> [--signing-key <pem>] [--channel alpha] [--min-supported 0] [--rollout 20,50,100]');
  }
  final version = RegExp(r'^version:\s*(\S+)\+(\d+)\s*$', multiLine: true).firstMatch(await File('pubspec.yaml').readAsString());
  if (version == null) {
    throw const FormatException('pubspec.yaml 里没有「版本名+构建号」格式的 version');
  }
  final versionCode = int.parse(version[2]!);
  final versionName = ohos ? await ohosReleaseVersion(File(hap!), versionCode) : version[1]!;
  // 鸿蒙包内版本名已转成数字段，标签始终取 pubspec 的原版本名。
  final page = pageOverride ?? defaultReleasePage(version[1]!);
  if (ohos) _checkOhosPage(page);
  final notes = (await File(notesFile).readAsString()).trim();
  if (notes.isEmpty || notes.length > 4000) {
    throw FormatException('更新说明要有内容且不超过 4000 字，现在 ${notes.length} 字');
  }
  final packages = <Map<String, Object>>[];
  if (!ohos) {
    for (final abi in releaseAbis) {
      final file = File('$apks/SuperXD-$versionName-$abi.apk');
      if (!await file.exists()) {
        stdout.writeln('[ReleaseManifest] skip abi=$abi reason=missing file=${file.path}');
        continue;
      }
      final digest = await sha256.bind(file.openRead()).first;
      packages.add({'abi': abi, 'file': file.uri.pathSegments.last, 'size': await file.length(), 'sha256': digest.toString()});
      stdout.writeln('[ReleaseManifest] abi=$abi size=${await file.length()} sha256=$digest');
    }
    if (packages.isEmpty) {
      throw const FormatException('目录里一个安装包都没有');
    }
  }
  final manifest = {
    'versionCode': versionCode,
    'versionName': versionName,
    'publishedAt': DateTime.now().toUtc().toIso8601String().replaceFirst(RegExp(r'\.\d+Z$'), 'Z'),
    'minSupportedVersionCode': minSupported,
    'notes': notes,
    'releasePage': page,
    'apks': packages,
  };
  final signers = [for (final path in signingKeys) await SigningKey.fromPemFile(path, SignedContent.release, keys: keys)];
  final spec = options['rollout'] ?? '';
  final rollout = spec.trim().isEmpty ? null : rolloutStagesOf(spec, DateTime.parse(manifest['publishedAt']! as String));
  final json = encodeReleaseManifestFile(await signReleaseManifest(manifest, channel: channel, signers: signers, rollout: rollout));
  stdout.writeln('[ReleaseManifest] action=sign keyIds=${signers.map((signer) => signer.trusted.keyId).join(',')} rollout=${rollout == null ? 'full' : spec}');
  final target = File('$out/$channel.json');
  await target.parent.create(recursive: true);
  await target.writeAsString(json);
  stdout.writeln('[ReleaseManifest] wrote=${target.path} channel=$channel versionCode=$versionCode minSupported=$minSupported');
}
