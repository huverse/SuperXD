// 确定性打包，离线运行器与分发工具共用应用的 ZIP 和清单校验。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/local/manga_plugin_package.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('用法：manga_plugin_pack.dart <插件目录> <输出.sxdmanga>');
    exitCode = 2;
    return;
  }
  try {
    final package = await packMangaPlugin(Directory(args[0]), File(args[1]));
    final manifest = package.manifest;
    stdout.writeln(
      '[MangaPack] result=ok id=${manifest.id} version=${manifest.version} '
      'bytes=${package.bytes.length} sha256=${package.sha256} sources=${manifest.sources.length}',
    );
    for (final entry in manifest.scope.entries) {
      stdout.writeln('- $entry');
    }
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  } on FileSystemException catch (error) {
    stderr.writeln('漫画扩展读写失败，${error.message}');
    exitCode = 1;
  }
}

Future<String?> _optionalText(File file) async {
  final type = await FileSystemEntity.type(file.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return null;
  const limit = 16 << 10;
  if (type != FileSystemEntityType.file || await file.length() > limit) {
    throw const FormatException('扩展说明必须是 16 KiB 以内的普通文件');
  }
  return file.openRead(0, limit + 1).transform(utf8.decoder).join();
}

File _metadataFile(File package) => File(p.setExtension(package.path, '.meta.json'));

Future<Map<String, Object?>> readMangaPluginMetadata(File package) async {
  final text = await _optionalText(_metadataFile(package));
  if (text == null) return const {};
  final data = jsonDecode(text);
  if (data is! Map<String, Object?> ||
      !const {'summary', 'changelog', 'sha256'}.containsAll(data.keys) ||
      data.containsKey('sha256') && data['sha256'] is! String) {
    throw const FormatException('扩展说明文件无效');
  }
  MangaCatalogPlugin.parseMetadata(data);
  return data;
}

Future<MangaPluginPackage> packMangaPlugin(Directory dir, File output) async {
  if (!output.path.endsWith('.sxdmanga')) throw const FormatException('输出文件需要 .sxdmanga 后缀');
  final source = await dir.resolveSymbolicLinks();
  final parent = await output.parent.resolveSymbolicLinks();
  if (p.equals(source, parent) || p.isWithin(source, parent)) {
    throw const FormatException('请将扩展包输出到源码目录外');
  }
  final target = p.join(parent, p.basename(output.path));
  final type = await FileSystemEntity.type(target, followLinks: false);
  if (type != FileSystemEntityType.notFound && type != FileSystemEntityType.file) {
    throw const FormatException('扩展包输出不能是符号链接或特殊文件');
  }
  final package = await loadMangaPlugin(dir);
  final changelog = await _optionalText(File(p.join(source, 'changelog.md')));
  final old = await readMangaPluginMetadata(File(target));
  // 同一文件系统内原子替换，不直接写入已有文件或其硬链接。
  final stage = await Directory(parent).createTemp('.manga-');
  try {
    final file = await File(p.join(stage.path, 'plugin.sxdmanga')).writeAsBytes(package.bytes, flush: true);
    if (changelog != null || old.containsKey('sha256')) {
      if (old['sha256'] == null && old['changelog'] != null && old['changelog'] != changelog) {
        throw const FormatException('手写扩展说明与 changelog.md 冲突');
      }
      // 自动生成的说明绑定包摘要。两次替换之间若中断，签发工具会拒绝混用。
      final metadata = {
        'sha256': package.sha256,
        ...MangaCatalogPlugin.parseMetadata({...old, 'changelog': changelog ?? ''}),
      };
      final sidecar = await _metadataFile(file).writeAsString(jsonEncode(metadata), flush: true);
      await sidecar.rename(_metadataFile(File(target)).path);
    }
    await file.rename(target);
  } finally {
    await stage.delete(recursive: true);
  }
  return package;
}

Future<MangaPluginPackage> loadMangaPlugin(Directory dir) async {
  const names = ['manifest.json', 'index.js', 'LICENSE'];
  final files = <String, File>{};
  String? iconName;
  await for (final entity in dir.list(followLinks: false)) {
    final name = p.basename(entity.path);
    if (entity is Directory && name == 'samples') continue;
    if (entity is File && name == 'changelog.md') continue;
    final isIcon = mangaPluginIconEntries.containsKey(name);
    if (entity is! File || !isIcon && !names.contains(name)) {
      throw const FormatException('插件目录含多余文件或符号链接');
    }
    if (isIcon) {
      if (iconName != null) throw const FormatException('插件目录只能有一个图标');
      iconName = name;
    }
    files[name] = entity;
  }
  final archive = Archive();
  var remaining = mangaPluginByteLimit;
  for (final name in [...names, ?iconName]) {
    final file = files[name];
    if (file == null) throw FormatException('插件目录缺少 $name');
    final stat = await file.stat();
    if (name == iconName && stat.size > mangaPluginIconByteLimit) {
      throw const FormatException('扩展图标不能超过 128 KiB');
    }
    if (stat.type != FileSystemEntityType.file || stat.size <= 0 || stat.size > remaining) {
      throw FormatException('$name 必须是大小符合限制的非空文件');
    }
    final content = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, stat.size)) {
      content.add(chunk);
    }
    final bytes = content.takeBytes();
    if (bytes.length != stat.size) throw FormatException('读取期间 $name 已变更');
    remaining -= bytes.length;
    archive.add(ArchiveFile.bytes(name, bytes)
      ..mode = 0x81a4
      ..compression = CompressionType.none);
  }
  final bytes = ZipEncoder().encodeBytes(archive, level: 0, modified: DateTime.utc(1980));
  // archive 的 UT 扩展字段使用 UTC，但两处 DOS 时间会转为本地时区。
  // 固定为 1980-01-01 00:00，保证跨时区的目录签名引用相同摘要。
  final data = ByteData.sublistView(bytes);
  final directory = ZipDirectory()..read(InputMemoryStream(bytes));
  var central = directory.centralDirectoryOffset;
  for (final header in directory.fileHeaders) {
    data.setUint32(header.localHeaderOffset + 10, 0x00210000, Endian.little);
    data.setUint32(central + 12, 0x00210000, Endian.little);
    // 文件名固定为 ASCII，无文件注释。
    central += 46 + header.filename.length + (header.extraField?.length ?? 0);
  }
  return parseMangaPluginPackage(bytes);
}
