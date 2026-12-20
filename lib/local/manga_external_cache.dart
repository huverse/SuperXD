import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/local/manga_local_files.dart';

/// 只回收专用缓存中的工作副本。桌面可能直接交还用户原件，永远不登记为可淘汰文件。
final class MangaExternalLease {
  MangaExternalLease._(this.file, [this._release]);

  final File file;
  Future<void> Function()? _release;

  Future<void> release() async {
    final action = _release;
    _release = null;
    await action?.call();
  }
}

final class MangaExternalCache {
  MangaExternalCache(this._storage, this._fallback, {this.maxBytes = 256 << 20});

  final MangaExternalStoragePort _storage;
  final Directory _fallback;
  final int maxBytes;
  final _lock = Lock();
  Directory? _directory;
  bool _closed = false;

  // 串行完成物化和淘汰，避免刚命中的同名文件被上一次异步清理删除。
  final _evicted = <File>[];
  final _leases = <String, int>{};
  final _temporary = <String, int>{};
  late final _cache = MangaByteLruCache<String, File>(maxBytes: maxBytes, onEvict: _evicted.add);
  static const _maxFiles = 10000;

  int get usedBytes => _cache.usedBytes + _temporary.values.fold(0, (n, bytes) => n + bytes);

  Future<Directory> _prepare() async {
    if (_directory case final dir?) return dir;
    final storage = _storage;
    final dir = storage is MangaExternalCacheOwner
        ? await (storage as MangaExternalCacheOwner).externalCacheDirectory()
        : _fallback;
    if (await localType(dir.path) == FileSystemEntityType.notFound) await dir.create(recursive: true);
    await checkMangaSelection(dir);
    await checkLocalDirectory(dir);
    // 同一工作区的前后台引擎互斥。首次借用时回收上次进程中断遗留的物化文件。
    await for (final item in dir.list(followLinks: false)) {
      if (item is File) await item.delete();
    }
    return _directory = dir;
  }

  Future<void> _drain() async {
    if (_evicted.isEmpty) return;
    final directory = _directory!;
    await checkMangaSelection(directory);
    await checkLocalDirectory(directory);
    while (_evicted.isNotEmpty) {
      final file = _evicted.last;
      if (await localType(file.path) == FileSystemEntityType.file) await file.delete();
      _evicted.removeLast();
    }
  }

  Future<MangaExternalLease> acquire(MangaExternalEntry entry) => _lock.synchronized(() async {
    if (_closed) throw StateError('漫画缓存已关闭');
    if (entry.isDirectory || entry.size < 0 || entry.size > mangaLocalImportLimit) {
      throw const FormatException('漫画文件大小异常');
    }
    final directory = await _prepare();
    await _drain();
    final file = await _storage.materializeFile(
      entry.relativePath,
      directory,
      expectedSize: entry.size,
      expectedModifiedMs: entry.modifiedMs,
    );
    final key = file.absolute.path;
    if (!p.equals(p.dirname(key), directory.absolute.path)) return MangaExternalLease._(file);
    if (!_cache.pin(key) && !_temporary.containsKey(key)) {
      final size = await checkLocalFile(file, mangaLocalImportLimit);
      if (_cache.length >= _maxFiles) {
        final oldest = _cache.keys.where((id) => !_leases.containsKey(id)).firstOrNull;
        if (oldest != null) _cache.remove(oldest);
      }
      // 归档可能超过整个缓存预算。只为在读租约保留，用完立即收回。
      if (entry.relativePath.first == 'autobackup' || _cache.length >= _maxFiles || !_cache.put(key, file, size)) {
        _temporary[key] = size;
      } else {
        _cache.pin(key);
      }
      await _drain();
    }
    _leases.update(key, (n) => n + 1, ifAbsent: () => 1);
    return MangaExternalLease._(
      file,
      () => _lock.synchronized(() async {
        if (_closed) return;
        _cache.unpin(key);
        final remaining = _leases[key]! - 1;
        if (remaining != 0) {
          _leases[key] = remaining;
          return;
        }
        _leases.remove(key);
        if (_temporary.remove(key) != null) {
          _evicted.add(file);
          await _drain();
        }
      }),
    );
  });

  Future<int> clear() => _lock.synchronized(() async {
    final before = usedBytes;
    for (final key in _cache.keys.toList()) {
      if (!_leases.containsKey(key)) _cache.remove(key);
    }
    await _drain();
    return before - usedBytes;
  });

  Future<void> close({bool clearData = false}) => _lock.synchronized(() async {
    _closed = true;
    if (clearData) await _prepare();
    _cache.clear();
    _evicted.addAll(_temporary.keys.map(File.new));
    _temporary.clear();
    _leases.clear();
    await _drain();
  });
}
