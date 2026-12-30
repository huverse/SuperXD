import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

import 'package:superxd/domain/manga_plugin_models.dart';

const mangaPluginByteLimit = 1 << 20;
const mangaPluginIconByteLimit = 128 << 10;
const mangaPluginIconEntries = {'icon.png': 'png', 'icon.webp': 'webp'};
const _expandedLimit = 2 << 20;
const _limits = {'manifest.json': 64 << 10, 'index.js': mangaPluginByteLimit, 'LICENSE': _expandedLimit};
const _invalid = FormatException('漫画扩展包无效');

/// 包和目录图标共用文件头与完整性初筛，安装或缓存前还需原生探图。
String? mangaPluginIconExtension(Uint8List bytes) {
  final size = bytes.length;
  if (size < 20 || size > mangaPluginIconByteLimit) return null;
  final data = ByteData.sublistView(bytes);
  if (data.getUint32(0) == 0x89504e47 &&
      data.getUint32(4) == 0x0d0a1a0a &&
      data.getUint32(size - 12) == 0 &&
      data.getUint32(size - 8) == 0x49454e44 &&
      data.getUint32(size - 4) == 0xae426082) {
    return 'png';
  }
  if (data.getUint32(0) == 0x52494646 &&
      data.getUint32(4, Endian.little) + 8 == size &&
      data.getUint32(8) == 0x57454250) {
    return 'webp';
  }
  return null;
}

/// 不落盘解包。中央目录和本地文件头都检查原始路径，先限额，再使用带长度限制和 CRC 校验的解码器。
MangaPluginPackage parseMangaPluginPackage(List<int> input, {bool verifiedPluginHub = false}) {
  if (input.length > mangaPluginByteLimit) throw _invalid;
  final bytes = Uint8List.fromList(input);
  try {
    final directory = ZipDirectory();
    final files = <String, String>{};
    Uint8List? iconBytes;
    String? iconExtension;
    final data = ByteData.sublistView(bytes);
    int short(int offset) => data.getUint16(offset, Endian.little);
    int word(int offset) => data.getUint32(offset, Endian.little);
    var remaining = _expandedLimit;
    for (final header in directory.headers(InputMemoryStream(bytes), verify: true)) {
      final name = header.filename;
      final extension = mangaPluginIconEntries[name];
      final limit = extension == null ? _limits[name] : mangaPluginIconByteLimit;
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
      if (extension != null) {
        if (iconBytes != null) throw _invalid;
        // 没有数据描述符时，图标的大小和 CRC 在两个头中必须一致。
        if (flags & 8 == 0 &&
            (word(offset + 14) != header.crc32 ||
                word(offset + 18) != header.compressedSize ||
                word(offset + 22) != size)) {
          throw _invalid;
        }
      }
      remaining -= size;
      final file = header.file!..verify = true;
      final content = file.getStream().toUint8List();
      if (content.length != size || getCrc32(content) != header.crc32) throw _invalid;
      if (extension == null) {
        files[name] = utf8.decode(content);
      } else {
        if (mangaPluginIconExtension(content) != extension) throw _invalid;
        // 未压缩条目可能引用整包缓冲区，图标单独持有只读副本。
        iconBytes = Uint8List.fromList(content).asUnmodifiableView();
        iconExtension = extension;
      }
    }
    if (files.length != _limits.length || directory.numberOfThisDisk != 0) throw _invalid;
    final digest = sha256.convert(bytes).toString();
    return MangaPluginPackage(
      manifest: MangaPluginManifest.decode(jsonDecode(files['manifest.json']!),
          verifiedPluginHubDigest: verifiedPluginHub ? digest : null),
      script: files['index.js']!,
      license: files['LICENSE']!,
      sha256: digest,
      bytes: bytes,
      iconBytes: iconBytes,
      iconExtension: iconExtension,
    );
  } catch (_) {
    // JSON、编码与压缩异常可能包含脚本或清单原文。
    throw _invalid;
  }
}
