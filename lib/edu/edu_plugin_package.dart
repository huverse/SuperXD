import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

import 'package:superxd/domain/edu_plugin.dart';

EduPluginPackage readEduPluginPackage(
  List<int> input, {
  required int appBuild,
}) {
  if (input.length > eduPluginPackageLimit) {
    throw const EduPluginInvalid('包', '超过1MiB');
  }
  final bytes = Uint8List.fromList(input);
  try {
    final directory = ZipDirectory()
      ..read(InputMemoryStream(bytes), verify: true);
    if (directory.filePosition < 0) {
      throw const EduPluginInvalid('包', '不是有效的 ZIP');
    }
    final names = <String>{};
    var total = 0;
    if (directory.fileHeaders.length < 2 || directory.fileHeaders.length > 3) {
      throw const EduPluginInvalid(
        '包',
        '只允许 manifest.json、index.js 和可选 LICENSE',
      );
    }
    for (final header in directory.fileHeaders) {
      final name = header.filename;
      if (!{'manifest.json', 'index.js', 'LICENSE'}.contains(name) ||
          !names.add(name)) {
        throw const EduPluginInvalid('包', '包含多余文件、目录、非法路径或重名');
      }
      final type = (header.externalFileAttributes >> 16) & 0xf000;
      if ((type != 0 && type != 0x8000) ||
          (header.externalFileAttributes & 0x10) != 0) {
        throw const EduPluginInvalid('包', '不允许目录或链接');
      }
      if (!{0, 8}.contains(header.compressionMethod) ||
          (header.generalPurposeBitFlag & 1) != 0) {
        throw const EduPluginInvalid('包', '只支持未加密的存储或 deflate 压缩');
      }
      final limit = name == 'manifest.json'
          ? eduPluginManifestLimit
          : name == 'index.js'
          ? eduPluginPackageLimit
          : eduPluginExpandedLimit;
      if (header.uncompressedSize < 0 || header.uncompressedSize > limit) {
        throw EduPluginInvalid(name, '解压大小超限');
      }
      total += header.uncompressedSize;
      if (total > eduPluginExpandedLimit) {
        throw const EduPluginInvalid('包', '解压后合计超过2MiB');
      }
      final file = header.file;
      if (file == null ||
          file.filename != name ||
          file.uncompressedSize != header.uncompressedSize) {
        throw const EduPluginInvalid('包', '文件头不一致');
      }
    }
    if (!names.containsAll({'manifest.json', 'index.js'})) {
      throw const EduPluginInvalid('包', '缺少 manifest.json 或 index.js');
    }
    final archive = ZipDecoder().decodeBytes(bytes, verify: true);
    final manifestBytes = archive.findFile('manifest.json')!.content;
    final scriptBytes = archive.findFile('index.js')!.content;
    for (final file in archive.files) {
      if (file.content.length != file.size) {
        throw const EduPluginInvalid('包', '解压长度不一致');
      }
    }
    final manifest = EduPluginManifest.decode(
      manifestBytes,
      appBuild: appBuild,
    );
    final script = utf8.decode(scriptBytes);
    return EduPluginPackage(
      manifest: manifest,
      script: script,
      digest: sha256.convert(bytes).toString(),
      bytes: bytes,
    );
  } on EduPluginInvalid {
    rethrow;
  } on Object {
    throw const EduPluginInvalid('包', '压缩格式、校验和或 UTF-8 内容无效');
  }
}
