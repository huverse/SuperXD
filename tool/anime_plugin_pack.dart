// 脚本源码和旁文件的边界在这里。归档、静态图标和清单校验沿用客户端。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:superxd/domain/manga_plugin_models.dart' show MangaCatalogPlugin;
import 'package:superxd/local/anime_plugin_package.dart' as client;

const _notesLimit = 16 << 10;

// 去掉结尾的分隔符，避免系统把目录链接当成已解析的目录。
Future<FileSystemEntityType> _type(String path) => FileSystemEntity.type(p.joinAll(p.split(path)), followLinks: false);

Future<Uint8List> readAnimeFile(File file, int limit) async {
  if (await _type(file.path) != FileSystemEntityType.file) {
    throw const FormatException('动漫扩展文件不能是符号链接或特殊文件');
  }
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file || stat.size <= 0 || stat.size > limit) {
    throw const FormatException('动漫扩展文件必须是大小符合限制的非空普通文件');
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in file.openRead(0, stat.size + 1)) {
    bytes.add(chunk);
  }
  if (bytes.length != stat.size) throw const FormatException('读取期间动漫扩展文件已变更');
  return bytes.takeBytes();
}

/// 门户的简介与更新说明沿用漫画目录的纯文本限制。配置按字段覆盖后，空串清除该项。
Map<String, String> parseAnimeMetadata(Map<String, Object?> data) {
  try {
    return MangaCatalogPlugin.parseMetadata(data);
  } on FormatException {
    throw const FormatException('动漫扩展简介须为 160 字以内的单行纯文本，更新说明须为 1200 字以内的纯文本');
  }
}

Map<String, String> _parseChangelog(String text) {
  const invalid = FormatException('changelog.md 需依次填写唯一的 > Info 和 > Update 两段正文');
  final lines = const LineSplitter().convert(text.trim());
  final headings = [
    for (final (index, line) in lines.indexed)
      if (line.trimLeft().startsWith('>')) index,
  ];
  if (headings.length != 2 || lines.first.trim() != '> Info' || lines[headings.last].trim() != '> Update') {
    throw invalid;
  }
  final summary = lines.sublist(1, headings.last).join('\n').trim();
  final changelog = lines.skip(headings.last + 1).join('\n').trim();
  if (summary.isEmpty || changelog.isEmpty) throw invalid;
  return parseAnimeMetadata({'summary': summary, 'changelog': changelog});
}

File _metadataFile(File package) => File(p.setExtension(package.path, '.meta.json'));

Future<Map<String, Object?>> readAnimePluginMetadata(File package) async {
  final file = _metadataFile(package);
  final type = await _type(file.path);
  if (type == FileSystemEntityType.notFound) return const {};
  final data = jsonDecode(utf8.decode(await readAnimeFile(file, _notesLimit)));
  if (data is! Map<String, Object?> ||
      !const {'sha256', 'summary', 'changelog'}.containsAll(data.keys) ||
      data['sha256'] is! String ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(data['sha256'] as String)) {
    throw const FormatException('扩展说明必须绑定包摘要');
  }
  return {'sha256': data['sha256'], ...parseAnimeMetadata(data)};
}

Future<({client.AnimePluginPackage package, Map<String, String> notes})> _load(Directory dir) async {
  if (await _type(dir.path) != FileSystemEntityType.directory) {
    throw const FormatException('源码目录无效或为符号链接');
  }
  const required = {'manifest.json', 'index.js', 'LICENSE'};
  final files = <String, File>{};
  String? iconName;
  await for (final entity in dir.list(followLinks: false)) {
    final name = p.basename(entity.path);
    if (entity is Directory && name == 'samples') continue;
    final isIcon = name == 'icon.png' || name == 'icon.webp';
    if (entity is! File || !required.contains(name) && !isIcon && name != 'changelog.md') {
      throw const FormatException('源码目录含多余文件或符号链接');
    }
    if (isIcon) {
      if (iconName != null) throw const FormatException('只能提供一张动漫扩展图标');
      iconName = name;
    }
    files[name] = entity;
  }
  Future<String> text(String name, int limit) async {
    final file = files[name];
    if (file == null) throw FormatException('源码目录缺少 $name');
    return utf8.decode(await readAnimeFile(file, limit));
  }

  final manifest = jsonDecode(await text('manifest.json', 64 << 10));
  if (manifest is! Map<String, Object?> || manifest['mode'] != 'script') {
    throw const FormatException('动漫脚本扩展需要 script 模式的清单');
  }
  final notes = files.containsKey('changelog.md')
      ? _parseChangelog(await text('changelog.md', _notesLimit))
      : const <String, String>{};
  Uint8List? icon;
  if (iconName != null) {
    icon = await readAnimeFile(files[iconName]!, client.animePluginIconByteLimit);
    if ('icon.${client.animePluginIconExtension(icon)}' != iconName) {
      throw const FormatException('动漫扩展图标格式与文件名不符');
    }
  }
  final bytes = client.packAnimePlugin(
    manifest: manifest,
    script: await text('index.js', client.animePluginByteLimit),
    license: await text('LICENSE', client.animePluginByteLimit),
    icon: icon,
  );
  return (package: client.parseAnimePluginPackage(bytes), notes: notes);
}

Future<client.AnimePluginPackage> loadAnimePlugin(Directory dir) async => (await _load(dir)).package;

Future<client.AnimePluginPackage> packAnimePlugin(Directory dir, File output) async {
  if (!output.path.endsWith('.sxdanime')) throw const FormatException('输出文件需要 .sxdanime 后缀');
  if (await _type(output.parent.path) != FileSystemEntityType.directory) {
    throw const FormatException('输出目录无效或为符号链接');
  }
  final source = await dir.resolveSymbolicLinks();
  final parent = await output.parent.resolveSymbolicLinks();
  if (p.equals(source, parent) || p.isWithin(source, parent)) {
    throw const FormatException('请将扩展包输出到源码目录外');
  }
  final target = File(p.join(parent, p.basename(output.path)));
  final type = await _type(target.path);
  if (type != FileSystemEntityType.notFound && type != FileSystemEntityType.file) {
    throw const FormatException('扩展包输出不能是符号链接或特殊文件');
  }
  final loaded = await _load(dir);
  final package = loaded.package;
  await readAnimePluginMetadata(target);
  final stage = await Directory(parent).createTemp('.anime-');
  try {
    final file = await File(p.join(stage.path, 'plugin.sxdanime')).writeAsBytes(package.bytes, flush: true);
    // 即使移除说明也替换旧旁文件。两次原子替换之间中断时，签发工具可凭摘要拒绝混用。
    final data = {'sha256': package.sha256, ...loaded.notes};
    final notes = await _metadataFile(file).writeAsString(jsonEncode(data), flush: true);
    await notes.rename(_metadataFile(target).path);
    await file.rename(target.path);
  } finally {
    await stage.delete(recursive: true);
  }
  return package;
}

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('用法：anime_plugin_pack.dart <源码目录> <输出.sxdanime>');
    exitCode = 64;
    return;
  }
  try {
    final package = await packAnimePlugin(Directory(args.first), File(args.last));
    final manifest = package.manifest;
    stdout.writeln(
      '[AnimePack] result=ok id=${manifest.id} version=${manifest.version} '
      'bytes=${package.bytes.length} sha256=${package.sha256}',
    );
  } catch (error) {
    // 不输出文件内容、路径或原始 JSON 解析异常。
    final reason = error is FormatException && error.source == null ? error.message : error.runtimeType;
    stderr.writeln('[AnimePack] result=failed reason=$reason');
    exitCode = 1;
  }
}
