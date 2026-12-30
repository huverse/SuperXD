import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_plugin_icon_cache.dart';
import 'package:superxd/local/manga_plugin_package.dart';

const mangaPluginInstallLimit = 20;
// [人工决策-2026-12-24 17:20:00] 仓库与已安装扩展独立计数，放宽可信仓库数量。
const mangaRepositoryLimit = 50;
const _catalogLimit = 2 << 20;
const _slots = {'current', 'previous', 'pending'};
final _validId = RegExp(r'^[a-zA-Z0-9_-][a-zA-Z0-9._-]{0,159}$');
final _iconName = RegExp(r'^(.+)\.(current|previous|pending)\.[a-f0-9]{64}\.icon\.(png|webp)$');

/// 有效槽位由数据库中的摘要决定，写入中断时未登记的包不得运行。
final class MangaPluginStore {
  MangaPluginStore(Directory base) : _directory = Directory(p.join(base.path, 'plugins'));

  final Directory _directory;
  final _lock = Lock();
  final _verified = Expando<bool>();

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

  // 在替换任何槽位前预检，避免新图标无效时覆盖仍可回退的上版。
  Future<void> validateIcon(MangaPluginPackage package) async {
    final bytes = package.iconBytes;
    if (bytes == null || _verified[package] == true) return;
    if (await verifyMangaPluginIcon(bytes) != package.iconExtension) {
      throw const FormatException('漫画扩展图标格式不符');
    }
    _verified[package] = true;
  }

  // 路径随图标内容变化，防止升级或回退后仍命中旧的 FileImage。
  File _icon(File file, Digest digest, String? extension) {
    if (extension != 'png' && extension != 'webp') throw const FormatException('漫画扩展图标格式无效');
    return File('${file.path}.$digest.icon.$extension');
  }

  Future<String?> iconPath(MangaPluginPackage package, {String slot = 'current'}) => _lock.synchronized(() async {
    final bytes = package.iconBytes;
    if (bytes == null) return null;
    final digest = sha256.convert(bytes);
    final icon = _icon(_file(package.manifest.id, slot), digest, package.iconExtension);
    try {
      await _prepare();
      if (await FileSystemEntity.type(icon.path, followLinks: false) != FileSystemEntityType.file ||
          await icon.length() != bytes.length ||
          sha256.convert(await readLocalFile(icon, mangaPluginIconByteLimit)) != digest) {
        return null;
      }
      return icon.path;
    } on Exception catch (error, stack) {
      campusLog('[Manga] action=read_plugin_icon errorType=${error.runtimeType}\n$stack');
      return null;
    }
  });

  // 整个工作区一次只提交一个安装。注册前只写这份隔离副本，不挤占旧版或待审槽。
  File get _registration => _markerFile('.registration');

  Future<void> stageRegistration(MangaPluginPackage package) async {
    await validateIcon(package);
    await _lock.synchronized(() async {
      await _prepare();
      final ids = await _ids(false);
      if (!ids.contains(package.manifest.id) && ids.length >= mangaPluginInstallLimit) {
        throw StateError('漫画扩展存储已满');
      }
      await _stage(_registration, package.bytes);
    });
  }

  Future<Uint8List> stagedRegistration() => _lock.synchronized(() async {
    await checkLocalDirectory(_directory);
    return readLocalFile(_registration, mangaPluginByteLimit);
  });

  Future<void> discardRegistration() => removeMarker('.registration');

  Future<void> writePackage(MangaPluginPackage package, {String slot = 'current'}) async {
    if (!_slots.contains(slot)) throw const FormatException('漫画扩展槽位无效');
    await validateIcon(package);
    await _write(package.manifest.id, package.bytes, slot, package);
  }

  Future<void> write(String id, Uint8List bytes, {String slot = 'current'}) => _write(id, bytes, slot, null);

  Future<void> _write(
    String id,
    Uint8List bytes,
    String slot,
    MangaPluginPackage? package,
  ) => _lock.synchronized(() async {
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
    // 两份先写临时文件。图标按内容寻址，新包改名前旧包仍能命中原图。
    final temp = File(p.join(_directory.path, '.writing'));
    final tempIcon = File(p.join(_directory.path, '.writing-icon'));
    File? icon;
    File? created;
    try {
      await _stage(temp, bytes);
      if (package case MangaPluginPackage(iconBytes: final data?, :final iconExtension)) {
        icon = _icon(file, sha256.convert(data), iconExtension);
        await _stage(tempIcon, data);
        if (await localType(icon.path) == FileSystemEntityType.notFound) created = icon;
        await tempIcon.rename(icon.path);
      }
      await temp.rename(file.path);
      created = null;
    } finally {
      if (created != null && await created.exists()) await created.delete();
      if (await temp.exists()) await temp.delete();
      if (await tempIcon.exists()) await tempIcon.delete();
    }
    if (!catalog) await _removeIcons(id, {slot}, keep: icon?.path);
  });

  Future<void> _stage(File temp, Uint8List bytes) async {
    if (await FileSystemEntity.isFile(temp.path)) await temp.delete();
    await temp.create(exclusive: true);
    await temp.writeAsBytes(bytes, flush: true);
  }

  Future<void> _removeIcons(String id, Set<String> slots, {String? keep}) async {
    await for (final item in _directory.list(followLinks: false)) {
      if (item is Directory || item.path == keep) continue;
      final match = _iconName.firstMatch(p.basename(item.path));
      if (match != null && match[1] == id && slots.contains(match[2])) await item.delete();
    }
  }

  Future<void> remove(String id, {String? slot}) => _lock.synchronized(() async {
    await _prepare();
    final slots = slot == null ? _slots : {slot};
    for (final key in slots) {
      final file = _file(id, key);
      if (await file.exists()) await file.delete();
    }
    if (slot != 'catalog') await _removeIcons(id, slots);
  });

  Future<Uint8List?> readCatalog(String repoId) => read(repoId, slot: 'catalog');
  Future<void> writeCatalog(String repoId, Uint8List bytes) => write(repoId, bytes, slot: 'catalog');
  Future<void> removeCatalog(String repoId) => remove(repoId, slot: 'catalog');

  File _markerFile(String name) {
    if (!RegExp(r'^\.[a-z0-9_.-]{1,64}$').hasMatch(name)) {
      throw const FormatException('漫画扩展标记无效');
    }
    return File(p.join(_directory.path, name));
  }

  Future<String?> readMarker(String name) => _lock.synchronized(() async {
    final file = _markerFile(name);
    if (await localType(_directory.path) != FileSystemEntityType.directory) return null;
    if (await localType(file.path) != FileSystemEntityType.file) return null;
    return file.readAsString();
  });

  Future<void> writeMarker(String name, String value) => _lock.synchronized(() async {
    await _prepare();
    final file = _markerFile(name);
    final temp = File(p.join(_directory.path, '.writing-marker'));
    try {
      await _stage(temp, Uint8List.fromList(utf8.encode(value)));
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  });

  Future<void> removeMarker(String name) => _lock.synchronized(() async {
    final file = _markerFile(name);
    if (await localType(file.path) == FileSystemEntityType.file) {
      await file.delete();
    }
  });

  Future<bool> hasAnyPackageFile(String id) => _lock.synchronized(() async {
    if (await localType(_directory.path) != FileSystemEntityType.directory) return false;
    for (final slot in _slots) {
      if (await localType(_file(id, slot).path) != FileSystemEntityType.notFound) return true;
    }
    await for (final item in _directory.list(followLinks: false)) {
      final match = _iconName.firstMatch(p.basename(item.path));
      if (match != null && match[1] == id) return true;
    }
    return false;
  });

  Future<void> deleteAll() => _lock.synchronized(() async {
    await _prepare();
    await _directory.delete(recursive: true);
  });
}
