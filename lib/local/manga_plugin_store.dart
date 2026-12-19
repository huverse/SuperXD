import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

import 'package:superxd/local/manga_plugin_package.dart';

const mangaPluginInstallLimit = 20;
const mangaRepositoryLimit = 20;
const _catalogLimit = 2 << 20;
const _slots = {'current', 'previous', 'pending'};
final _validId = RegExp(r'^[a-zA-Z0-9_-][a-zA-Z0-9._-]{0,159}$');

/// 文件只存包和已验签的目录副本。有效槽位由数据库中的摘要决定，写入中断时未登记的包不得运行。
final class MangaPluginStore {
  MangaPluginStore(Directory base) : _directory = Directory(p.join(base.path, 'plugins'));

  final Directory _directory;
  final _lock = Lock();

  File _file(String id, String slot) {
    if (!_validId.hasMatch(id) || !_slots.contains(slot) && slot != 'catalog') {
      throw const FormatException('漫画扩展文件标识无效');
    }
    return File(p.join(_directory.path, '$id.$slot'));
  }

  Future<void> _prepare() async {
    if (await FileSystemEntity.isLink(_directory.path)) throw const FileSystemException('漫画扩展目录异常');
    await _directory.create(recursive: true);
  }

  Future<Set<String>> _ids(bool catalogs) async {
    final ids = <String>{};
    await for (final item in _directory.list(followLinks: false)) {
      final name = p.basename(item.path);
      final slot = p.extension(name);
      if (slot.isEmpty || (catalogs ? slot != '.catalog' : !_slots.contains(slot.substring(1)))) continue;
      final id = p.basenameWithoutExtension(name);
      if (_validId.hasMatch(id)) ids.add(id);
      if (ids.length > (catalogs ? mangaRepositoryLimit : mangaPluginInstallLimit)) {
        throw StateError('漫画扩展存储超限');
      }
    }
    return ids;
  }

  Future<List<String>> list() => _lock.synchronized(() async {
    await _prepare();
    return (await _ids(false)).toList()..sort();
  });

  Future<Uint8List?> read(String id, {String slot = 'current'}) => _lock.synchronized(() async {
    await _prepare();
    final file = _file(id, slot);
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file ||
        await file.length() > (slot == 'catalog' ? _catalogLimit : mangaPluginByteLimit)) {
      throw const FormatException('漫画扩展文件异常');
    }
    return file.readAsBytes();
  });

  Future<void> write(String id, Uint8List bytes, {String slot = 'current'}) => _lock.synchronized(() async {
    final file = _file(id, slot);
    final catalog = slot == 'catalog';
    if (bytes.isEmpty || bytes.length > (catalog ? _catalogLimit : mangaPluginByteLimit)) {
      throw const FormatException('漫画扩展文件大小无效');
    }
    await _prepare();
    final ids = await _ids(catalog);
    if (!ids.contains(id) && ids.length >= (catalog ? mangaRepositoryLimit : mangaPluginInstallLimit)) {
      throw StateError('漫画扩展存储已满');
    }
    // 工作区独占，单个临时文件可回收上次写入被中断时的副本。
    final temp = File(p.join(_directory.path, '.writing'));
    if (await FileSystemEntity.isFile(temp.path)) await temp.delete();
    await temp.create(exclusive: true);
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  });

  Future<void> remove(String id, {String? slot}) => _lock.synchronized(() async {
    await _prepare();
    for (final key in slot == null ? _slots : {slot}) {
      final file = _file(id, key);
      if (await file.exists()) await file.delete();
    }
  });

  Future<Uint8List?> readCatalog(String repoId) => read(repoId, slot: 'catalog');
  Future<void> writeCatalog(String repoId, Uint8List bytes) => write(repoId, bytes, slot: 'catalog');
  Future<void> removeCatalog(String repoId) => remove(repoId, slot: 'catalog');

  Future<void> deleteAll() => _lock.synchronized(() async {
    await _prepare();
    await _directory.delete(recursive: true);
  });
}
