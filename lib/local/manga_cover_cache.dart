import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_library_query.dart' show mangaCoverPath;
import 'package:superxd/local/manga_local_cover.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_rows.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';
import 'package:synchronized/synchronized.dart';
import 'package:uuid/uuid.dart';

const _invalid = FormatException('漫画封面不完整或超出限制');
final _key = RegExp(r'^[a-f0-9]{64}$');
final _name = RegExp(r'^([a-f0-9]{64})\.([a-f0-9]{64})\.(jpg|png|webp)$');

/// 封面与扩展图标各自限额，共用原子写入、磁盘 LRU 和中断回收。
abstract base class MangaPreviewCache {
  MangaPreviewCache(this._directory, this._limit, this._fileLimit);

  final int _fileLimit;
  static const _maxEntries = 4096;
  final Directory _directory;
  final int _limit;
  final _lock = Lock();
  final _evicted = <_Entry>[];
  late final _lru = MangaByteLruCache<String, _Entry>(maxBytes: _limit, onEvict: _evicted.add);
  bool _loaded = false;
  int _generation = 0;
  int get generation => _generation;

  Future<T> _run<T>(Future<T> Function() action, {bool load = true}) => _lock.synchronized(() async {
    await checkLocalDirectory(_directory.parent.parent);
    for (final dir in [_directory.parent, _directory]) {
      if (await localType(dir.path) == FileSystemEntityType.notFound) {
        _loaded = false;
        await dir.create();
      }
      await checkLocalDirectory(dir);
    }
    try {
      if (load && !_loaded) await _load();
      return await action();
    } catch (_) {
      // 例如写盘中断或驱逐失败，下一次先核实磁盘再更新额度。
      _loaded = false;
      rethrow;
    }
  });

  Future<void> _load() async {
    _lru.clear();
    _evicted.clear();
    final items = <({String key, _Entry entry, DateTime time})>[];
    await for (final file in _directory.list(followLinks: false)) {
      if (file is! File) continue;
      final match = _name.firstMatch(p.basename(file.path));
      final stat = await file.stat();
      if (match == null || stat.size <= 0 || stat.size > _fileLimit || items.length >= _maxEntries) {
        await file.delete();
        continue;
      }
      items.add((key: match[1]!, entry: _Entry(file, stat.size), time: stat.modified));
    }
    items.sort((a, b) => a.time.compareTo(b.time));
    for (final item in items) {
      _lru.remove(item.key);
      if (!_lru.put(item.key, item.entry, item.entry.size)) _evicted.add(item.entry);
    }
    await _flushEvictions();
    _loaded = true;
  }

  Future<void> _flushEvictions() async {
    for (final entry in _evicted) {
      if (await localType(entry.file.path) == FileSystemEntityType.file) await entry.file.delete();
    }
    _evicted.clear();
  }

  Future<int> size() => _run(() async => _lru.usedBytes);

  Future<int> clear() {
    _generation++;
    return _run(() async {
      // 清理时以实际文件为准，包含上次写盘中断残留的临时文件。
      var bytes = 0;
      await for (final file in mangaStorageFiles(_directory, const [])) {
        final size = await file.length();
        await file.delete();
        bytes += size;
      }
      _lru.clear();
      _evicted.clear();
      _loaded = true;
      return bytes;
    }, load: false);
  }

  Future<String?> lookup(String key, {String? expectedDigest, bool readOnly = false}) =>
      _run(() => _lookup(key, expectedDigest: expectedDigest, readOnly: readOnly));

  Future<String?> _lookup(String key, {String? expectedDigest, bool readOnly = false}) async {
    final entry = readOnly ? _lru.peek(key) : _lru[key];
    if (entry == null) return null;
    if ((expectedDigest == null || _name.firstMatch(p.basename(entry.file.path))?[2] == expectedDigest) &&
        await entry.valid(_fileLimit, recheck: expectedDigest != null)) {
      if (!readOnly) await entry.file.setLastModified(DateTime.now().toUtc());
      entry.verified = await entry.file.lastModified();
      return entry.file.path;
    }
    if (readOnly) return null;
    _lru.remove(key);
    await _flushEvictions();
    return null;
  }

  Future<String> storeVerified(String key, String digest, String extension, Uint8List bytes, int generation,
      {bool Function()? allowed}) {
    if (!_key.hasMatch(key) || !_key.hasMatch(digest) || !const {'jpg', 'png', 'webp'}.contains(extension) ||
        bytes.isEmpty || bytes.length > _limit || bytes.length > _fileLimit) {
      throw _invalid;
    }
    return _run(() async {
      const revoked = MangaNativeException(MangaNativeStatus.cancelled);
      bool current() => generation == _generation && (allowed?.call() ?? true);
      if (!current()) throw revoked;
      final hit = await _lookup(key);
      if (hit != null) return hit;
      if (_lru.length >= _maxEntries) _lru.remove(_lru.keys.first);
      final file = File(p.join(_directory.path, '$key.$digest.$extension'));
      final entry = _Entry(file, bytes.length);
      if (!_lru.put(key, entry, bytes.length)) throw _invalid;
      await _flushEvictions();
      final temp = File(p.join(_directory.path, '.${const Uuid().v4()}.tmp'));
      await temp.create(exclusive: true);
      try {
        await temp.writeAsBytes(bytes, flush: true);
        if (!current()) throw revoked;
        await temp.rename(file.path);
        if (!current()) {
          await file.delete();
          throw revoked;
        }
      } finally {
        if (await temp.exists()) await temp.delete();
      }
      entry.verified = await file.lastModified();
      return file.path;
    });
  }
}

/// 工作区独占。实例、地址和请求头只参与缓存键计算，文件名另含缩略图摘要，避免复用旧帧。
final class MangaCoverCache extends MangaPreviewCache {
  MangaCoverCache(Directory cacheDirectory, {int limit = maxBytes})
    : super(Directory(p.join(cacheDirectory.path, 'manga_cover_cache')), limit.clamp(0, maxBytes), maxCoverBytes);

  // [人工决策-2026-12-24 17:20:00] 加大封面缓存，单张输入和解码预算保持不变。
  static const maxBytes = 128 << 20;
  static const maxCoverBytes = 8 << 20;

  /// 无痕模式只交付内存缩略图，不写缓存或书库。
  Future<Uint8List> preview(Uint8List bytes, {Future<void>? cancel}) async => (await _decode(bytes, cancel)).$1;

  Future<String> store(String key, Uint8List bytes, {Future<void>? cancel, bool Function()? allowed}) async {
    if (!_key.hasMatch(key)) throw _invalid;
    final generation = _generation;
    final (preview, digest, extension) = await _decode(bytes, cancel);
    return storeVerified(key, digest, extension, preview, generation, allowed: allowed);
  }

  /// 调用方持有工作区串行锁。只填补探测封面，不覆盖用户在请求期间设定的封面。
  Future<void> saveToLibrary(MangaDatabase db, int mangaId, String path) async {
    final key = _name.firstMatch(p.basename(path))?[1];
    if (key == null) throw _invalid;
    final rows = await db.raw.query('manga', where: 'id=?', whereArgs: [mangaId]);
    if (rows.isEmpty) return;
    final row = rows.single;
    if (await mangaCoverPath(db.baseDirectory, row) != null) return;
    final prevCover = row['cover_path'], prevCustom = row['custom_cover_path'];
    final bytes = await _run(() async {
      if (await _lookup(key) != path) throw _invalid;
      return readLocalFile(File(path), maxCoverBytes);
    });
    final candidate = await MangaCoverCandidate.probe(bytes);
    final library = MangaLocalCover(Directory(db.baseDirectory), db);
    final name = await library.save(candidate, key: 'remote/$mangaId');
    var saved = false;
    try {
      checkMangaRow({...row, 'cover_path': name}, book: true);
      final count = await db.raw.update(
        'manga', {'cover_path': name},
        where: 'id=? AND cover_path IS ? AND custom_cover_path IS ?',
        whereArgs: [mangaId, prevCover, prevCustom],
      );
      saved = count == 1;
    } finally {
      if (!saved) await db.discardUnreferencedCover(name);
    }
  }
}

final class _Entry {
  _Entry(this.file, this.size);
  final File file;
  final int size;
  DateTime? verified;

  Future<bool> valid(int limit, {required bool recheck}) async {
    if (await localType(file.path) != FileSystemEntityType.file) return false;
    final stat = await file.stat();
    if (stat.size != size) return false;
    if (!recheck && stat.modified == verified) return true;
    final path = file.path;
    return Isolate.run(() async {
      final bytes = await readLocalFile(File(path), limit);
      return _name.firstMatch(p.basename(path))?[2] == sha256.convert(bytes).toString();
    });
  }
}

// 独立作用域让 isolate 只捕获图像字节，避免并发查图时连同缓存锁一起传递。
Future<(Uint8List, String, String)> _decode(Uint8List bytes, Future<void>? cancel) {
  if (bytes.length < 12 || bytes.length > MangaCoverCache.maxCoverBytes) throw _invalid;
  final request = mangaLocalRequest(MangaPurpose.browse, cancel: cancel, timeout: const Duration(seconds: 15));
  return MangaNativeImageService.run(request, (bridge) => _thumbnail(bridge, bytes));
}

/// [人工决策-2026-12-24 17:20:00] 接受尾部填充，由原生探图和有界解码判断能否生成静态缩略图。
(Uint8List, String, String) _thumbnail(MangaNativeBridge bridge, Uint8List bytes) {
  final info = bridge.probeMemory(bytes);
  const supported = {
    MangaNativeFormat.jpeg, MangaNativeFormat.png, MangaNativeFormat.webp, MangaNativeFormat.avif, MangaNativeFormat.jxl,
  };
  if (!supported.contains(info.format) || MangaReaderPageProbe(width: info.width, height: info.height).giant) {
    throw _invalid;
  }
  var sample = 1;
  while (info.width > 512 * sample || info.height > 512 * sample) {
    sample *= 2;
  }
  final tile = bridge.decodeTileMemory(bytes, MangaTileRequest(
    x: 0, y: 0, width: info.width, height: info.height, sampleSize: sample,
    maxOutputBytes: 512 * 512 * 4, maxWorkingBytes: 16 << 20,
  ));
  final (preview, extension) = encodeMangaCoverPreview(tile, info.exifOrientation);
  return (preview, sha256.convert(preview).toString(), extension);
}
