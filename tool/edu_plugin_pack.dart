// 确定性打包：PUB_HOSTED_URL=https://pub.dev dart run tool/edu_plugin_pack.dart <插件目录> <输出.sxdedu>
// 只打包公开契约规定的文件；固定时间、顺序、权限和存储压缩，同输入逐字节相同。
import 'dart:io';

import 'package:archive/archive.dart';

import 'package:superxd/edu/edu_plugin_package.dart';
import 'package:superxd/domain/edu_plugin.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('用法：edu_plugin_pack.dart <插件目录> <输出.sxdedu>');
    exitCode = 2;
    return;
  }
  try {
    await packEduPlugin(Directory(args[0]), File(args[1]));
    stdout.writeln('[EduPack] result=ok bytes=${await File(args[1]).length()}');
  } on EduPluginInvalid catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  }
}

Future<void> packEduPlugin(Directory directory, File output) async {
  final files = directory.listSync();
  if (files.any(
    (file) =>
        !(file is Directory &&
            file.uri.pathSegments.where((s) => s.isNotEmpty).last ==
                'samples') &&
        (file is! File ||
            !{
              'manifest.json',
              'index.js',
              'LICENSE',
            }.contains(file.uri.pathSegments.last)),
  )) {
    throw const FormatException('插件目录包含多余文件');
  }
  final archive = Archive();
  for (final name in ['manifest.json', 'index.js', 'LICENSE']) {
    final file = File('${directory.path}/$name');
    if (!file.existsSync() && name == 'LICENSE') continue;
    final bytes = file.readAsBytesSync();
    archive.add(
      ArchiveFile(name, bytes.length, bytes)
        ..mode = 0x81a4
        ..compression = CompressionType.none,
    );
  }
  final bytes = ZipEncoder().encode(
    archive,
    level: 0,
    modified: DateTime.utc(1980),
  );
  readEduPluginPackage(bytes, appBuild: 0x7fffffff);
  await output.writeAsBytes(bytes, flush: true);
}
