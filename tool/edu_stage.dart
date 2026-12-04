// 发布脚本的数据步骤，始终用客户端受信表验签。--test-key 仅用于离线演练。
// fetch <catalogURL> <file>：404 返回退出码3，其它失败退出1。
// retain <stage/edu> <oldCatalog> <oldPackagesURL>：保留新旧两份目录所需包，核对旧包哈希。
// 以上命令可带 --test-key。fetch 不解析信封（后续 build/retain 验签）。
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/device/signed_content.dart';

import 'edu_repository.dart';

Future<void> main(List<String> args) async {
  final client = CampusHttp('edu_publish');
  try {
    if (args.first == 'fetch') {
      final response = await client.send(
        'GET',
        Uri.parse(args[1]),
        timeout: const Duration(seconds: 30),
        limit: eduCatalogEnvelopeLimit,
        followRedirects: false,
      );
      if (response.statusCode == 404) {
        exitCode = 3;
        return;
      }
      if (response.statusCode != 200) throw const FormatException('目录获取失败');
      await File(args[2]).writeAsBytes(response.bodyBytes);
      return;
    }
    if (!{'retain', 'hydrate'}.contains(args.first)) {
      throw const FormatException('见文件头用法');
    }
    final keys = args.contains('--test-key')
        ? (await eduCheckSigner()).keys
        : trustedSigningKeys;
    final previous = await File(args[2]).readAsBytes();
    final old = await catalogPayload(previous, keys);
    final root = Directory(args[1]);
    final next = await catalogPayload(
      await File('${root.path}/catalog.json').readAsBytes(),
      keys,
    );
    if (args.first == 'retain' &&
        (old['version'] as int) >= (next['version'] as int)) {
      throw const FormatException('保留的旧目录必须更早');
    }
    final withdrawnInNext = {
      for (final raw in next['plugins'] as List)
        if (EduCatalogPlugin.parse(raw, 'plugins').withdrawn)
          '${(raw as Map)['id']}:${raw['version']}',
    };
    for (final raw in old['plugins'] as List) {
      final plugin = EduCatalogPlugin.parse(raw, 'plugins');
      if (plugin.withdrawn ||
          withdrawnInNext.contains('${plugin.id}:${plugin.version}')) {
        continue;
      }
      final file = File('${root.path}/plugins/${plugin.file}');
      if (!await file.exists()) {
        final response = await client.send(
          'GET',
          Uri.parse(args[3]).resolve(plugin.file),
          timeout: const Duration(seconds: 60),
          limit: plugin.size,
          followRedirects: false,
        );
        if (response.statusCode != 200) {
          throw const FormatException('上一目录引用的包缺失');
        }
        await file.writeAsBytes(response.bodyBytes);
      }
      final bytes = await file.readAsBytes();
      if (bytes.length != plugin.size ||
          sha256.convert(bytes).toString() != plugin.sha256) {
        throw const FormatException('旧包校验失败');
      }
    }
    if (args.first == 'retain') {
      await File('${root.path}/previous.json').writeAsBytes(previous);
    }
  } catch (error) {
    stderr.writeln(
      error is FormatException ? error.message : '发布准备失败 ${error.runtimeType}',
    );
    exitCode = 1;
  } finally {
    client.close();
  }
}
