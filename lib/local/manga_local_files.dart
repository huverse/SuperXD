import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/local/manga_local_metadata.dart';

const mangaLocalImportLimit = 2 << 30;
const mangaLocalEntries = 10000;
const mangaScanTextLimit = 8 << 20;
const _images = {'.jpg', '.jpeg', '.png', '.webp', '.avif', '.jp2', '.j2k', '.jxl'};

bool isLocalArchive(String path) => mangaArchiveExtensions.contains(p.extension(path).toLowerCase());
bool isLocalImage(String path) => _images.contains(p.extension(path).toLowerCase());

/// 每书常驻的元数据和页名摘要按 UTF-16 单元累计。只限制留存文本，原始 XML 逐章释放。
final class MangaScanBudget {
  int _remaining = mangaScanTextLimit;

  void add({required MangaLocalMetadata? metadata, required List<String> pages}) {
    final data = metadata;
    for (final value in [
      ...pages,
      if (data != null) ...[
        data.title,
        data.chapterTitle,
        data.volume,
        data.number,
        data.writer,
        data.artist,
        data.description,
        data.language,
        ...data.genre,
        ...data.scanlators,
      ],
    ]) {
      _remaining -= value?.length ?? 0;
      if (_remaining < 0) throw const FormatException('单本漫画元数据过多');
    }
  }
}

final _invalid = RegExp(r'[\\/\x00-\x1f\uD800-\uDFFF]|^[A-Za-z]:', unicode: true);

/// 只使用单个可见路径段。不可拼入备份里的 URL、元数据或归档条目名。
void checkLocalName(String value) {
  if (value.trim().isEmpty || value.startsWith('.') || _invalid.hasMatch(value) || utf8.encode(value).length > 255) {
    throw const FormatException('漫画目录或文件名无效');
  }
}

Future<FileSystemEntityType> localType(String path) => FileSystemEntity.type(path, followLinks: false);

/// 选择器返回的路径必须指向原位置，拒绝通过父级链接绕出目录。
/// 允许系统标准路径别名。最终文件仍由 checkLocalFile 单独核实类型。
Future<void> checkMangaSelection(File file) async {
  final parent = file.absolute.parent;
  final path = p.normalize(parent.path);
  if (p.split(parent.path).contains('..')) throw const FileSystemException('漫画文件路径无效');
  final resolved = await parent.resolveSymbolicLinks();
  if (resolved == path) return;
  // 系统路径只解析到用户级根目录，之后的全部子路径必须原样保留。
  final alias = switch (campusOs) {
    CampusOs.ios => RegExp(r'^/var(?=/)'),
    CampusOs.android => RegExp(r'^/(?:data/(?:user/\d+|data)|storage/emulated/\d+)(?=/)'),
    _ => null,
  };
  final prefix = alias?.firstMatch(path)?[0];
  if (prefix != null && resolved == await Directory(prefix).resolveSymbolicLinks() + path.substring(prefix.length)) {
    return;
  }
  throw const FileSystemException('漫画文件路径包含链接');
}

Future<void> checkLocalDirectory(Directory directory) async {
  if (await localType(directory.path) != FileSystemEntityType.directory) {
    throw const FileSystemException('无效的漫画目录');
  }
}

Future<int> checkLocalFile(File file, int maximum) async {
  if (await localType(file.path) != FileSystemEntityType.file) {
    throw const FileSystemException('漫画文件类型无效');
  }
  final size = await file.length();
  if (size <= 0 || size > maximum) throw const FormatException('漫画文件大小异常');
  return size;
}

Future<Uint8List> readLocalFile(File file, int maxBytes) async {
  final size = await checkLocalFile(file, maxBytes);
  final input = await file.open();
  try {
    final bytes = await input.read(size);
    if (bytes.length != size || await input.length() != size) {
      throw const FileSystemException('漫画文件已变化');
    }
    return bytes;
  } finally {
    await input.close();
  }
}

/// 选择器可能只保留 .bin。补出惯用后缀，归档是否安全仍以原生完整目录检查为准。
Future<({File entity, String name})> stageLocalArchive(File source, Directory stage, String name) async {
  await checkMangaSelection(source);
  final size = await checkLocalFile(source, mangaLocalImportLimit);
  final copy = File(p.join(stage.path, 'archive'));
  await source.openRead(0, size).pipe(copy.openWrite());
  if (await copy.length() != size || await source.length() != size) {
    throw const FileSystemException('导入时归档已变化');
  }
  if (isLocalArchive(name)) return (entity: copy, name: name);
  final input = await copy.open();
  try {
    final header = await input.read(262);
    final suffix = switch (header) {
      [0x50, 0x4b, ...] => '.cbz',
      [0x52, 0x61, 0x72, 0x21, ...] => '.cbr',
      [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c, ...] => '.cb7',
      _ when header.length == 262 && ascii.decode(header.sublist(257), allowInvalid: true) == 'ustar' => '.cbt',
      _ => throw const FormatException('不支持的漫画归档格式'),
    };
    final base = name.toLowerCase().endsWith('.bin') ? p.withoutExtension(name) : name;
    return (entity: copy, name: '$base$suffix');
  } finally {
    await input.close();
  }
}
