part of 'package:superxd/device/manga_external_storage.dart';

Future<FileSystemEntityType> _type(String path) => FileSystemEntity.type(path, followLinks: false);

Future<void> _ensureDirectory(String path) async {
  if (await _type(path) == FileSystemEntityType.notFound) await Directory(path).create();
  if (await _type(path) != FileSystemEntityType.directory) throw _invalid;
}

/// 桌面只持久化用户选择的根。解绑不打开外部目录，原件不参与应用缓存回收。
final class _ExternalDirectory {
  _ExternalDirectory(this.base);

  final Directory base;
  File get _config => File(p.join(base.path, 'external_storage.json'));

  Future<String?> _binding() async {
    final file = _config;
    final type = await _type(file.path);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file ||
        await _type(base.path) != FileSystemEntityType.directory ||
        await file.length() > 128 << 10) {
      throw _invalid;
    }
    if (jsonDecode(await file.readAsString()) case {'bindingId': String id} when id.isNotEmpty) return id;
    throw _invalid;
  }

  Future<MangaStorageLocation> location({CampusOs os = CampusOs.other}) async {
    final desktop = os == CampusOs.other;
    String? path;
    var available = false;
    try {
      path = await _binding();
      if (path == null) {
        return MangaStorageLocation(
          mode: MangaStorageMode.private,
          supportsCustomPicker: os != CampusOs.ohos,
          supportsAppDocumentsShortcut: os == CampusOs.ios,
        );
      }
      if (desktop) {
        await _checkRoot(path);
        available = true;
      }
    } catch (error, stack) {
      campusLog('[MangaStorage] action=checkDirectory errorType=${error.runtimeType}\n$stack');
    }
    return MangaStorageLocation(
      mode: MangaStorageMode.external,
      displayPath: desktop ? path ?? '' : '',
      supportsCustomPicker: os != CampusOs.ohos,
      supportsAppDocumentsShortcut: os == CampusOs.ios,
      bindingId: path,
      available: available,
      error: available ? null : _expired,
    );
  }

  static Future<void> _noLinks(FileSystemEntity entity) async {
    final path = entity.absolute.path;
    if (p.split(path).contains('..') || !p.equals(await entity.resolveSymbolicLinks(), path)) {
      throw const FileSystemException('漫画目录不能包含符号链接');
    }
  }

  Future<void> _checkRoot(String path) async {
    if (!p.isAbsolute(path) ||
        p.equals(path, base.path) ||
        p.isWithin(base.path, path) ||
        p.isWithin(path, base.path) ||
        await _type(path) != FileSystemEntityType.directory) {
      throw const FileSystemException('请选择独立的外部目录');
    }
    final dir = Directory(path);
    await _noLinks(dir);
    if (!Platform.isWindows) {
      final mode = (await dir.stat()).mode;
      if (mode & 0x124 == 0 || mode & 0x92 == 0 || mode & 0x49 == 0) {
        throw const FileSystemException('所选目录不可读写');
      }
    }
  }

  Future<MangaStorageLocation> bind(String selection) async {
    if (!p.isAbsolute(selection) || p.split(selection).contains('..')) throw _invalid;
    final path = p.normalize(selection);
    await _checkRoot(path);
    await base.create(recursive: true);
    if (await _type(base.path) != FileSystemEntityType.directory) throw _invalid;
    for (final name in MangaExternalPaths.roots) {
      await _ensureDirectory(p.join(path, name));
    }
    final file = _config;
    final temp = await File('${file.path}.${const Uuid().v4()}').create(exclusive: true);
    try {
      await temp.writeAsString(jsonEncode({'bindingId': path, 'displayPath': path}), flush: true);
      await temp.rename(file.path);
    } finally {
      if (await _type(temp.path) == FileSystemEntityType.file) await temp.delete();
    }
    return MangaStorageLocation(mode: MangaStorageMode.external, displayPath: path, bindingId: path);
  }

  Future<void> clear() async {
    final type = await _type(_config.path);
    if (type == FileSystemEntityType.notFound) return;
    if (await _type(base.path) != FileSystemEntityType.directory) throw _invalid;
    if (type == FileSystemEntityType.link) {
      await Link(_config.path).delete();
    } else if (type == FileSystemEntityType.file) {
      await _config.delete();
    } else {
      throw _invalid;
    }
  }

  /// 逐层检查已存在的父目录。不能只核对末段，否则可通过父级链接绕到其他书或本地原件。
  Future<String> _resolve(List<String> parts, {bool createParents = false}) async {
    final root = await _binding();
    if (root == null) throw const FileSystemException('外部存储目录未绑定');
    await _checkRoot(root);
    var path = root;
    for (var i = 0; i < parts.length; i++) {
      path = p.join(path, parts[i]);
      if (createParents && i < parts.length - 1) {
        await _ensureDirectory(path);
      } else {
        final type = await _type(path);
        if (type != FileSystemEntityType.directory &&
            type != FileSystemEntityType.notFound &&
            !(i == parts.length - 1 && type == FileSystemEntityType.file)) {
          throw _invalid;
        }
      }
    }
    return path;
  }

  Future<bool> exists(List<String> parts) async => await _type(await _resolve(parts)) != FileSystemEntityType.notFound;

  Future<MangaExternalEntry?> statEntry(List<String> parts) async {
    final path = await _resolve(parts);
    if (await _type(path) == FileSystemEntityType.notFound) return null;
    return _entry(parts, await FileStat.stat(path));
  }

  MangaExternalEntry _entry(List<String> parts, FileStat stat) {
    if (stat.type != FileSystemEntityType.file && stat.type != FileSystemEntityType.directory) throw _invalid;
    return MangaExternalEntry(
      relativePath: parts,
      name: parts.last,
      isDirectory: stat.type == FileSystemEntityType.directory,
      size: stat.type == FileSystemEntityType.file ? stat.size : 0,
      modifiedMs: stat.modified.millisecondsSinceEpoch,
    );
  }

  Future<File> original(List<String> parts, int? size, int? modifiedMs) async {
    final file = File(await _resolve(parts));
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size > _maxFileBytes ||
        (size != null && stat.size != size) ||
        (modifiedMs != null && stat.modified.millisecondsSinceEpoch != modifiedMs)) {
      throw const FileSystemException('外部文件已变化或无法读取，请重新扫描');
    }
    return file;
  }

  Stream<MangaExternalEntry> entries(List<String> dir, int maxDepth) async* {
    final folder = Directory(await _resolve(dir));
    if (await _type(folder.path) == FileSystemEntityType.notFound) return;
    var remaining = _maxEntries;
    Stream<MangaExternalEntry> visit(Directory parent, List<String> prefix, int depth) async* {
      await for (final item in parent.list(followLinks: false)) {
        if (--remaining < 0) throw const FormatException('漫画目录文件过多');
        if (item is Link) continue;
        final name = p.basename(item.path);
        final parts = [...prefix, name];
        try {
          MangaExternalPaths.validateRelativePath(parts, allowedRoots: MangaExternalPaths.roots);
        } on ArgumentError {
          // 用户目录中的无效名称不能中断其余书籍扫描。受管目录删除前必须完整核对清单。
          if (dir.first == 'local') continue;
          rethrow;
        }
        final stat = await item.stat();
        if (stat.type != FileSystemEntityType.file && stat.type != FileSystemEntityType.directory) continue;
        yield _entry(parts, stat);
        if (item is Directory && depth > 1) yield* visit(item, parts, depth - 1);
      }
    }

    yield* visit(folder, dir, maxDepth);
  }

  Future<int> measure(List<String> dir) async {
    var total = 0;
    await for (final item in entries(dir, _maxDepth)) {
      total += item.size;
    }
    return total;
  }

  /// 源文件先在目标目录中流式写入独立暂存区，全部完成后再一次改名发布。
  Future<void> publish(List<String> parts, FileSystemEntity source) async {
    await _noLinks(source);
    final path = await _resolve(parts, createParents: true);
    Future<void> checkVacant() async {
      if (await _type(path) != FileSystemEntityType.notFound) {
        throw const MangaException(MangaErrorCode.conflict, '外部目录已有同名文件');
      }
    }

    await checkVacant();
    if (source is Directory && (p.equals(source.absolute.path, path) || p.isWithin(source.absolute.path, path))) {
      throw _invalid;
    }
    var remaining = _maxEntries;
    Future<FileSystemEntity> copy(FileSystemEntity item, String output, int depth) async {
      if (--remaining < 0 || depth > _maxDepth) throw const FormatException('漫画目录过大');
      final type = await _type(item.path);
      if (item is File && type == FileSystemEntityType.file) {
        final size = await item.length();
        if (size > _maxFileBytes) throw const FormatException('漫画文件过大');
        final file = await File(output).create(exclusive: true);
        await item.openRead(0, size).pipe(file.openWrite());
        if (await file.length() != size || await item.length() != size) throw _invalid;
        return file;
      }
      if (item is! Directory || type != FileSystemEntityType.directory) throw _invalid;
      final directory = await Directory(output).create();
      await for (final child in item.list(followLinks: false)) {
        final name = p.basename(child.path);
        MangaExternalPaths.validateRelativePath([parts.first, name], allowedRoots: MangaExternalPaths.roots);
        await copy(child, p.join(output, name), depth + 1);
      }
      return directory;
    }

    final temp = await Directory(p.dirname(path)).createTemp('.superxd-');
    try {
      final staged = await copy(source, p.join(temp.path, 'entry'), 0);
      if (await _resolve(parts) != path) throw _invalid;
      await checkVacant();
      await staged.rename(path);
    } finally {
      if (await _type(temp.path) == FileSystemEntityType.directory) await temp.delete(recursive: true);
    }
  }

  Future<void> delete(List<String> parts) async {
    final path = await _resolve(parts);
    final type = await _type(path);
    if (type == FileSystemEntityType.notFound) return;
    if (type == FileSystemEntityType.file) {
      await File(path).delete();
    } else if (type == FileSystemEntityType.directory && parts.first == 'downloads') {
      final chapter = Directory(path);
      var remaining = _maxEntries;
      await for (final entry in chapter.list(recursive: true, followLinks: false)) {
        if (entry is Link || --remaining < 0) throw _invalid;
      }
      await chapter.delete(recursive: true);
    } else {
      throw _invalid;
    }
    if (parts.first != 'downloads') return;
    for (var i = parts.length - 1; i >= 2; i--) {
      final parent = Directory(await _resolve(parts.sublist(0, i)));
      if (!await parent.list(followLinks: false).isEmpty) break;
      await parent.delete();
    }
  }
}
