part of 'package:superxd/device/manga_external_storage.dart';

Future<FileSystemEntityType> _type(String path) => FileSystemEntity.type(path, followLinks: false);

Future<void> _ensureDirectory(String path) async {
  if (await _type(path) == FileSystemEntityType.notFound) await Directory(path).create();
  if (await _type(path) != FileSystemEntityType.directory) throw _invalid;
}

/// 仅在测试的 IOOverrides 作用域内注入末次判空后的竞态。正常返回仍须走系统独占发布。
@visibleForTesting
abstract base class MangaPublishOverrides extends IOOverrides {
  Future<void> beforePublish(FileSystemEntity staged, String destination);
}

/// File.rename 在 POSIX 上会替换迟到的同名原件。发布文件只能使用原子拒绝覆盖的系统调用。
abstract final class _DesktopFilePublication {
  static final _libc = Platform.isWindows ? DynamicLibrary.open('ucrtbase.dll') : DynamicLibrary.process();
  static final _malloc = _libc.lookupFunction<Pointer<Uint8> Function(UintPtr), Pointer<Uint8> Function(int)>('malloc');
  static final _free = _libc.lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>('free');
  static final _errno = _libc.lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
    Platform.isMacOS ? '__error' : '__errno_location',
    isLeaf: true,
  );
  static final _renameAt2 = _libc.lookupFunction<
    Int32 Function(Int32, Pointer<Uint8>, Int32, Pointer<Uint8>, Uint32),
    int Function(int, Pointer<Uint8>, int, Pointer<Uint8>, int)
  >('renameat2');
  static final _renameExclusive = _libc.lookupFunction<
    Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Uint32),
    int Function(Pointer<Uint8>, Pointer<Uint8>, int)
  >('renamex_np');
  static final _link = _libc.lookupFunction<
    Int32 Function(Pointer<Uint8>, Pointer<Uint8>),
    int Function(Pointer<Uint8>, Pointer<Uint8>)
  >('link');
  static final _kernel = DynamicLibrary.open('kernel32.dll');
  static final _moveFile = _kernel.lookupFunction<
    Int32 Function(Pointer<Uint16>, Pointer<Uint16>, Uint32),
    int Function(Pointer<Uint16>, Pointer<Uint16>, int)
  >('MoveFileExW');
  static final _lastError = _kernel.lookupFunction<Uint32 Function(), int Function()>('GetLastError', isLeaf: true);

  static Never _failed(int code) {
    if (Platform.isWindows ? code == 80 || code == 183 : code == 17) throw _storageConflict;
    throw FileSystemException('外部文件发布失败', '', OSError('独占发布失败', code));
  }

  // 只有系统或文件系统不支持独占改名时才允许改用硬链接。旧 libc 可能没有 renameat2 符号。
  static bool _tryRename(Pointer<Uint8> from, Pointer<Uint8> to, Pointer<Int32> errno) {
    if (Platform.isLinux) {
      if (!_libc.providesSymbol('renameat2')) return false;
      const atFdcwd = -100;
      const renameNoReplace = 1;
      if (_renameAt2(atFdcwd, from, atFdcwd, to, renameNoReplace) == 0) return true;
      final code = errno.value;
      if (code == 38 || code == 22 || code == 95) return false; // ENOSYS, EINVAL, EOPNOTSUPP
      _failed(code);
    }
    const renameExcl = 4;
    if (_renameExclusive(from, to, renameExcl) == 0) return true;
    final code = errno.value;
    if (code == 45 || code == 22) return false; // ENOTSUP, EINVAL
    _failed(code);
  }

  static Future<void> publish(File staged, String path) async {
    final windows = Platform.isWindows;
    if (!windows && !Platform.isLinux && !Platform.isMacOS) throw const FileSystemException('不支持独占发布');
    // 两条路径共用一次分配，各自以零结尾。先解析释放函数，避免分配后查找符号失败。
    final from = windows ? staged.path.codeUnits : utf8.encode(staged.path);
    final to = windows ? path.codeUnits : utf8.encode(path);
    final length = from.length + to.length + 2;
    final free = _free;
    final buffer = _malloc(length * (windows ? 2 : 1));
    if (buffer == nullptr) throw const FileSystemException('无法分配文件路径');
    try {
      final List<int> units = windows ? buffer.cast<Uint16>().asTypedList(length) : buffer.asTypedList(length);
      units.setAll(0, from);
      units[from.length] = 0;
      units.setAll(from.length + 1, to);
      units[length - 1] = 0;
      if (windows) {
        final wide = buffer.cast<Uint16>();
        final lastError = _lastError;
        // 首次调用可能触发 JIT 解析，提前完成以免冲掉 MoveFileExW 的线程错误码。
        lastError();
        if (_moveFile(wide, wide + (from.length + 1), 0) == 0) _failed(lastError());
        return;
      }
      final target = buffer + (from.length + 1);
      final errno = _errno();
      if (_tryRename(buffer, target, errno)) return;
      if (_link(buffer, target) != 0) _failed(errno.value);
    } finally {
      free(buffer);
    }
    // link 已发布目标。这里只移除原暂存名，回收失败不能让调用方再次发布。
    try {
      await staged.delete();
    } catch (error, stack) {
      campusLog('[MangaStorage] action=unlinkStaged errorType=${error.runtimeType}\n$stack');
    }
  }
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
      size: stat.type == FileSystemEntityType.directory ? 0 : stat.size < 0 ? -1 : stat.size,
      modifiedMs: stat.modified.millisecondsSinceEpoch,
    );
  }

  Future<File> original(List<String> parts, int? size, int? modifiedMs) async {
    final file = File(await _resolve(parts));
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size < 0 ||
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
      if (item.size < 0) throw const FileSystemException('无法确认外部文件大小');
      total += item.size;
    }
    return total;
  }

  /// 源文件先在目标目录中流式写入独立暂存区，全部完成后再发布。
  Future<void> publish(List<String> parts, FileSystemEntity source) async {
    Future<void> checkVacant(String path) async {
      if (await _type(path) != FileSystemEntityType.notFound) throw _storageConflict;
    }

    var remaining = _maxEntries;
    Future<FileSystemEntity> copy(FileSystemEntity item, String output, int depth) async {
      if (--remaining < 0 || depth > _maxDepth) throw const FormatException('漫画目录过大');
      final type = await _type(item.path);
      if (item is File && type == FileSystemEntityType.file) {
        final size = await item.length();
        if (size < 0 || size > _maxFileBytes) throw const FormatException('漫画文件大小异常');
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

    Directory? temp;
    var publicationStarted = false;
    try {
      await _noLinks(source);
      final path = await _resolve(parts, createParents: true);
      await checkVacant(path);
      if (source is Directory && (p.equals(source.absolute.path, path) || p.isWithin(source.absolute.path, path))) {
        throw _invalid;
      }
      final folder = await Directory(p.dirname(path)).createTemp('.superxd-');
      temp = folder;
      final staged = await copy(source, p.join(folder.path, 'entry'), 0);
      final original = await FileStat.stat(staged.path);
      if (original.type != (staged is File ? FileSystemEntityType.file : FileSystemEntityType.directory)) throw _invalid;
      if (await _resolve(parts) != path) throw _invalid;
      try {
        await checkVacant(path);
        publicationStarted = true;
        final overrides = IOOverrides.current;
        if (overrides is MangaPublishOverrides) await overrides.beforePublish(staged, path);
        if (staged is File) {
          await _DesktopFilePublication.publish(staged, path);
        } else {
          await staged.rename(path);
        }
      } catch (failure, stack) {
        // 末次判空和系统独占发布均可能发现冲突。确认收回原位暂存后才能报告明确拒写。
        final conflict = failure == _storageConflict || failure is PathExistsException;
        temp = null;
        try {
          if (!conflict) {
            if (await _resolve(parts) != path) throw _invalid;
            await checkVacant(path);
            // type 查不到也可能是目录失权。仅在异常路径枚举父目录，确认目标确实不存在。
            var budget = _maxEntries;
            await for (final entry in Directory(p.dirname(path)).list(followLinks: false)) {
              if (--budget < 0 || p.equals(entry.path, path)) throw _invalid;
            }
            await checkVacant(path);
          }
          await _noLinks(folder);
          if (await _type(staged.path) != original.type) throw _invalid;
          final checked = await FileStat.stat(staged.path);
          if (checked.type != original.type || checked.size != original.size ||
              checked.modified != original.modified || checked.changed != original.changed) {
            throw _invalid;
          }
          await staged.delete(recursive: staged is Directory);
          await folder.delete();
        } catch (error, cleanupStack) {
          campusLog('[MangaStorage] action=verifyRename errorType=${error.runtimeType}\n$cleanupStack');
          Error.throwWithStackTrace(const MangaExternalWriteUnconfirmed(), stack);
        }
        if (conflict) Error.throwWithStackTrace(_storageConflict, stack);
        Error.throwWithStackTrace(const MangaExternalWriteNotPublished(), stack);
      }
    } catch (error, stack) {
      // 导入与下载保留原有路径、格式校验异常。备份尚未改名时不能按丢失回执认领。
      if (publicationStarted || error == _storageConflict || error is MangaExternalWriteUnconfirmed ||
          (parts.first != 'autobackup' && error is FormatException)) {
        rethrow;
      }
      Error.throwWithStackTrace(const MangaExternalWriteNotPublished(), stack);
    } finally {
      // 冲突或改名异常已单独回收。此处只收尾复制中断或成功发布留下的暂存区。
      try {
        if (temp != null && await _type(temp.path) == FileSystemEntityType.directory) await temp.delete(recursive: true);
      } catch (error, stack) {
        campusLog('[MangaStorage] action=cleanupPublish errorType=${error.runtimeType}\n$stack');
      }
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
