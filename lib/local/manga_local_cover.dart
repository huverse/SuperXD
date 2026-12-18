import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_library_query.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_rows.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';
import 'package:uuid/uuid.dart';

const mangaCoverLimit = 20 << 20;
const _coverPixels = 64 << 20;

Future<String> probeLocalImage(Uint8List bytes) async => (await _probe(bytes, cover: false)).extension;

/// 探测合格后才可保存，同一候选不反复启动工作 isolate。
final class MangaCoverCandidate {
  MangaCoverCandidate._(this._bytes, this._info);

  final Uint8List _bytes;
  final _ImageProbe _info;

  static Future<MangaCoverCandidate> probe(Uint8List bytes) async =>
      MangaCoverCandidate._(bytes, await _probe(bytes, cover: true));
}

// 用原生探图器识别内容，扩展名与 MIME 均不作为信任依据。大图摘要也在工作 isolate 里计算。
typedef _ImageProbe = ({String extension, String digest});

Future<_ImageProbe> _probe(Uint8List bytes, {required bool cover}) async {
  final limit = cover ? mangaCoverLimit : const MangaArchiveLimits().maxEntryBytes;
  if (bytes.isEmpty || bytes.length > limit) throw const FormatException('漫画图片大小异常');
  final worker = MangaNativeWorker();
  final timer = Timer(const Duration(seconds: 15), worker.cancel);
  try {
    return await worker.run(_probeJob(bytes, cover));
  } finally {
    timer.cancel();
  }
}

// 独立构造闭包，避免跨 isolate 发送计时器与原生 worker。
_ImageProbe Function(MangaNativeBridge) _probeJob(Uint8List bytes, bool cover) => (bridge) {
  final info = bridge.probeMemory(bytes);
  if (cover && info.height > _coverPixels ~/ info.width) {
    throw const FormatException('封面像素过多');
  }
  final extension = switch (info.format) {
    MangaNativeFormat.jpeg => 'jpg',
    MangaNativeFormat.png => 'png',
    MangaNativeFormat.webp => 'webp',
    MangaNativeFormat.jp2 => 'jp2',
    MangaNativeFormat.avif => 'avif',
    MangaNativeFormat.jxl => 'jxl',
    _ => throw const FormatException('不支持的漫画图片格式'),
  };
  return (extension: extension, digest: cover ? _hash(bytes) : '');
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
    final next = file == null
        ? null
        : await save(await MangaCoverCandidate.probe(await readLocalFile(file, mangaCoverLimit)), key: key);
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
