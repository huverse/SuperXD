import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_library_query.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_rows.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';
import 'package:uuid/uuid.dart';

const mangaCoverLimit = 20 << 20;

Future<String> probeLocalImage(Uint8List bytes) async {
  if (bytes.isEmpty || bytes.length > const MangaArchiveLimits().maxEntryBytes) {
    throw const FormatException('漫画图片大小异常');
  }
  return MangaNativeImageService.run(
    _coverRequest(),
    (bridge) => mangaImageExtension(bridge.probeMemory(bytes).format),
  );
}

MangaRequest _coverRequest() => mangaLocalRequest(MangaPurpose.browse, timeout: const Duration(seconds: 15));

/// 同一候选只探测一次。缩略与正文共用巨图并发槽，常规图保留字节和魔数对应的扩展名。
final class MangaCoverCandidate {
  MangaCoverCandidate._(this._bytes, String extension) : _info = (extension: extension, digest: _hash(_bytes));

  final Uint8List _bytes;
  final ({String extension, String digest}) _info;

  static Future<MangaCoverCandidate> probe(Uint8List bytes) async {
    if (bytes.isEmpty || bytes.length > mangaCoverLimit) {
      throw const FormatException('漫画图片大小异常');
    }
    return MangaNativeImageService.run(_coverRequest(), (bridge) {
      final info = bridge.probeMemory(bytes);
      if (!MangaReaderPageProbe(width: info.width, height: info.height).giant) {
        return MangaCoverCandidate._(bytes, mangaImageExtension(info.format));
      }
      return _preview(bridge, info, bytes: bytes);
    }, giant: true);
  }

  static Future<MangaCoverCandidate> fromFile(File file) async {
    final size = await checkLocalFile(file, const MangaArchiveLimits().maxEntryBytes);
    if (size <= mangaCoverLimit) {
      return probe(await readLocalFile(file, mangaCoverLimit));
    }
    // 大文件只按路径取缩略图，不整份读回 Dart。
    final path = file.path;
    return MangaNativeImageService.run(_coverRequest(), (bridge) {
      final info = bridge.probeFile(path);
      return _preview(bridge, info, path: path);
    }, giant: true);
  }

  static MangaCoverCandidate _preview(
    MangaNativeBridge bridge,
    MangaNativeImageInfo info, {
    Uint8List? bytes,
    String? path,
  }) {
    if (info.mode == MangaNativeDecodeMode.boundedFull) {
      throw UnsupportedError('该格式无法安全生成大图封面');
    }
    final short = math.min(info.width, info.height);
    final width = math.min(info.width, math.min(4096, short * 2));
    final height = math.min(info.height, math.min(4096, short * 2));
    var sample = 1;
    while (512 * sample < math.max(width, height)) {
      sample *= 2;
    }
    final tile = MangaTileRequest(
      x: 0,
      y: 0,
      width: width,
      height: height,
      sampleSize: sample,
      premultiplyAlpha: true,
      maxOutputBytes: 512 * 512 * 4,
      maxWorkingBytes: 8 << 20,
    );
    final MangaDecodedTile result;
    try {
      result = path == null ? bridge.decodeTileMemory(bytes!, tile) : bridge.decodeTileFile(path, tile);
    } on MangaNativeException catch (error, stack) {
      // 不把原图误判为伪图。扫描仍保留这页，手动设置时向调用方报告失败。
      Error.throwWithStackTrace(UnsupportedError('无法生成大图封面 ${error.status.name}'), stack);
    }
    // PNG 存储直通 alpha，编码前还原预乘色值。
    final rgba = result.pixels;
    for (var i = 0; i < rgba.length; i += 4) {
      final alpha = rgba[i + 3];
      if (alpha == 255 || alpha == 0) continue;
      for (var channel = i; channel < i + 3; channel++) {
        rgba[channel] = ((rgba[channel] * 255 + alpha ~/ 2) ~/ alpha).clamp(0, 255);
      }
    }
    final frame = image.Image.fromBytes(
      width: result.width,
      height: result.height,
      bytes: rgba.buffer,
      bytesOffset: rgba.offsetInBytes,
      rowStride: result.stride,
      numChannels: 4,
    );
    if (info.exifOrientation != 1) {
      frame.exif.imageIfd.orientation = info.exifOrientation;
    }
    final png = image.encodePng(info.exifOrientation == 1 ? frame : image.bakeOrientation(frame), level: 1);
    return MangaCoverCandidate._(png, 'png');
  }
}

String mangaImageExtension(MangaNativeFormat format) => switch (format) {
  MangaNativeFormat.jpeg => 'jpg',
  MangaNativeFormat.png => 'png',
  MangaNativeFormat.webp => 'webp',
  MangaNativeFormat.jp2 => 'jp2',
  MangaNativeFormat.avif => 'avif',
  MangaNativeFormat.jxl => 'jxl',
  _ => throw const FormatException('不支持的漫画图片格式'),
};

String _hash(List<int> bytes) => sha256.convert(bytes).toString().substring(0, 32);

/// 同书的探测封面与自定义封面各有一个归属前缀。内容变化时换文件名，使图像缓存随之更新。
final class MangaLocalCover {
  const MangaLocalCover(this.baseDirectory, this.database);

  final Directory baseDirectory;
  final MangaDatabase database;

  String _prefix(String key) => 'covers/${_hash(utf8.encode(key))}';

  Future<String> save(MangaCoverCandidate candidate, {required String key}) async {
    final bytes = candidate._bytes;
    final info = candidate._info;
    final name = '${_prefix(key)}${info.digest}.${info.extension}';
    final file = File(p.join(baseDirectory.path, name));
    await checkLocalDirectory(baseDirectory);
    await checkLocalDirectory(file.parent);
    final type = await localType(file.path);
    if (type == FileSystemEntityType.file && await file.length() == bytes.length) return name;
    if (type != FileSystemEntityType.notFound && type != FileSystemEntityType.file) {
      throw const FileSystemException('漫画封面路径异常');
    }
    final temp = File(p.join(file.parent.path, '.${const Uuid().v4()}.tmp'));
    await temp.create(exclusive: true);
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
      return name;
    } catch (_) {
      try {
        await temp.delete();
      } catch (error, stack) {
        campusLog('[MangaCover] action=cleanup errorType=${error.runtimeType}\n$stack');
      }
      rethrow;
    }
  }

  Future<void> setCover(int mangaId, File? file) async {
    final key = 'custom/$mangaId';
    if (file != null) await checkMangaSelection(file);
    final rows = await database.raw.query('manga', where: 'id=?', whereArgs: [mangaId]);
    if (rows.isEmpty) throw StateError('漫画不存在');
    final old = rows.single['custom_cover_path'] as String?;
    final next = file == null ? null : await save(await MangaCoverCandidate.fromFile(file), key: key);
    if (next == old) return;
    try {
      checkMangaRow({...rows.single, 'custom_cover_path': next}, book: true);
      final count = await database.raw.update(
        'manga',
        {'custom_cover_path': next},
        where: 'id=?',
        whereArgs: [mangaId],
      );
      if (count != 1) throw StateError('漫画封面未更新');
    } catch (_) {
      await discard(next, key: key);
      rethrow;
    }
    await discard(old, key: key);
  }

  /// 工作区串行调用。写入结果未知时也先复核归属与数据库指针，查询失败保留文件。
  Future<void> discard(String? relativePath, {required String key}) async {
    if (relativePath == null || !relativePath.startsWith(_prefix(key))) return;
    try {
      final path = await mangaCoverPath(baseDirectory.path, {'cover_path': relativePath});
      if (path == null) return;
      final local = key.startsWith('local/');
      final rows = await database.raw.query(
        'manga',
        columns: ['cover_path', 'custom_cover_path'],
        where: local ? "source_id='0' AND remote_url=?" : 'id=?',
        whereArgs: [local ? key.substring('local/'.length) : int.parse(key.substring('custom/'.length))],
      );
      if (rows.isNotEmpty && rows.single.containsValue(relativePath)) return;
      await File(path).delete();
    } catch (error, stack) {
      campusLog('[MangaCover] action=discard errorType=${error.runtimeType}\n$stack');
    }
  }
}
