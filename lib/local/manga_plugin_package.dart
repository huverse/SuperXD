import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

import 'package:superxd/domain/manga_plugin_models.dart';

const mangaPluginByteLimit = 1 << 20;
const _expandedLimit = 2 << 20;
const _limits = {'manifest.json': 64 << 10, 'index.js': mangaPluginByteLimit, 'LICENSE': _expandedLimit};
const _invalid = FormatException('漫画扩展包无效');

/// 不落盘解包。中央目录和本地文件头都检查原始路径，先限额，再使用带长度限制和 CRC 校验的解码器。
MangaPluginPackage parseMangaPluginPackage(List<int> input) {
  if (input.length > mangaPluginByteLimit) throw _invalid;
  final bytes = Uint8List.fromList(input);
  try {
    final directory = ZipDirectory();
    final files = <String, String>{};
    final data = ByteData.sublistView(bytes);
    int short(int offset) => data.getUint16(offset, Endian.little);
    var remaining = _expandedLimit;
    for (final header in directory.headers(InputMemoryStream(bytes), verify: true)) {
      final name = header.filename;
      final limit = _limits[name];
      final type = (header.externalFileAttributes >> 16) & 0xf000;
      final offset = header.localHeaderOffset;
      final flags = header.generalPurposeBitFlag;
      final size = header.uncompressedSize;
      if (limit == null ||
          files.containsKey(name) ||
          (type != 0 && type != 0x8000) ||
          header.externalFileAttributes & 0x10 != 0 ||
          flags & ~0x080e != 0 ||
          !const {0, 8}.contains(header.compressionMethod) ||
          size <= 0 ||
          size > limit ||
          size > remaining ||
          short(offset + 6) != flags ||
          short(offset + 8) != header.compressionMethod ||
          ascii.decode(Uint8List.sublistView(bytes, offset + 30, offset + 30 + short(offset + 26))) != name) {
        throw _invalid;
      }
      remaining -= size;
      final file = header.file!..verify = true;
      final content = file.getStream().toUint8List();
      if (content.length != size || getCrc32(content) != header.crc32) throw _invalid;
      files[name] = utf8.decode(content);
    }
    if (files.length != _limits.length || directory.numberOfThisDisk != 0) throw _invalid;
    return MangaPluginPackage(
      manifest: MangaPluginManifest.decode(jsonDecode(files['manifest.json']!)),
      script: files['index.js']!,
      license: files['LICENSE']!,
      sha256: sha256.convert(bytes).toString(),
      bytes: bytes,
    );
  } catch (_) {
    // JSON、编码与压缩异常可能包含脚本或清单原文。
    throw _invalid;
  }
}
