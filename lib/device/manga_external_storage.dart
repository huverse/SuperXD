import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:synchronized/synchronized.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';

part 'package:superxd/device/manga_external_directory.dart';

const _maxEntries = 10000;
const _maxFileBytes = 2 << 30;
const _maxDepth = 16;
const _invalid = FormatException('漫画存储目录返回的数据无效');
const _expired = '目录授权已失效，请重新选择';
const _storageConflict = MangaException(MangaErrorCode.conflict, '外部目录已有同名文件');

/// 原生端持有目录授权，Dart 只传经校验的相对路径段。桌面直接访问所选目录。
final class DeviceMangaExternalStorage
    implements MangaExternalStoragePort, MangaExternalCacheOwner, MangaExternalStatPort {
  DeviceMangaExternalStorage({
    required Directory baseDirectory,
    CampusOs? os,
    Future<String?> Function()? directoryPicker,
  }) : _os = os ?? campusOs,
       _directory = _ExternalDirectory(Directory(p.normalize(baseDirectory.absolute.path))),
       _picker = directoryPicker ?? getDirectoryPath;

  static const _channel = MethodChannel('superxd/manga_storage');
  static final _extension = RegExp(r'^\.[a-zA-Z0-9]{1,10}$');
  static final _cacheName = RegExp(r'^[a-f0-9]{64}(?:\.[a-zA-Z0-9]{1,10})?$');
  final CampusOs _os;
  final _ExternalDirectory _directory;
  final Future<String?> Function() _picker;
  final _desktopWrites = Lock();

  bool get _desktop => _os == CampusOs.other;

  MangaStorageLocation _location(Object? raw) {
    if (raw case {'mode': String mode, 'displayPath': String path, 'available': bool available}) {
      final external = mode == 'external';
      if (!external && mode != 'private') throw _invalid;
      final id = raw['bindingId'];
      if (id != null && id is! String || (external && available && (id is! String || id.isEmpty))) throw _invalid;
      return MangaStorageLocation(
        mode: external ? MangaStorageMode.external : MangaStorageMode.private,
        displayPath: external ? path : '',
        bindingId: external ? id as String? : null,
        available: available,
        supportsCustomPicker: _os != CampusOs.ohos,
        supportsAppDocumentsShortcut: _os == CampusOs.ios,
        error: available ? null : _expired,
      );
    }
    throw _invalid;
  }

  @override
  Future<MangaStorageLocation> currentLocation() async {
    if (_desktop) return _directory.location();
    try {
      return _location(await _channel.invokeMethod<Object?>('currentLocation'));
    } on MissingPluginException {
      // 独立后台引擎可能没有宿主通道。只认私有配置里的目录身份，绝不据此访问外部文件。
      return _directory.location(os: _os);
    }
  }

  Future<MangaStorageLocation?> _bindNative(String method) async {
    final raw = await _channel.invokeMethod<Object?>(method);
    return raw == null ? null : _location(raw);
  }

  @override
  Future<MangaStorageLocation?> pickExternalDirectory() async {
    if (!_desktop) return _bindNative('pickExternalDirectory');
    final path = await _picker();
    if (path == null) return null;
    return _desktopWrites.synchronized(() => _directory.bind(path));
  }

  @override
  Future<MangaStorageLocation?> bindAppPublicDirectory() async {
    if (_desktop) return null;
    return _bindNative('bindAppPublicDirectory');
  }

  @override
  Future<void> clearExternalDirectory() async {
    if (_desktop) return _desktopWrites.synchronized(_directory.clear);
    await _channel.invokeMethod<void>('clearExternalDirectory');
  }

  static List<String> _checked(List<String> segments, {bool child = false}) {
    final path = List<String>.unmodifiable(segments);
    MangaExternalPaths.validateRelativePath(path, allowedRoots: MangaExternalPaths.roots);
    if (path.length > _maxDepth) throw ArgumentError('漫画目录层级过多');
    if (child && path.length < 2) throw ArgumentError('请选择漫画目录中的文件或子目录');
    return path;
  }

  @override
  Future<List<MangaExternalEntry>> listEntries(List<String> relativeDir, {int maxDepth = 3}) async {
    final dir = _checked(relativeDir);
    RangeError.checkValueInInterval(maxDepth, 1, _maxDepth);
    if (_desktop) return _directory.entries(dir, maxDepth).toList();
    final rows = await _channel.invokeMethod<Object?>('listEntries', {'relativePath': dir, 'maxDepth': maxDepth});
    if (rows is! List || rows.length > _maxEntries) throw _invalid;
    return [for (final row in rows) _entry(row, dir, maxDepth)];
  }

  @override
  Future<MangaExternalEntry?> statEntry(List<String> relativePath) async {
    final path = _checked(relativePath);
    if (_desktop) return _directory.statEntry(path);
    final raw = await _channel.invokeMethod<Object?>('statEntry', {'relativePath': path});
    if (raw == null) return null;
    final item = _entry(raw, path.sublist(0, path.length - 1), 1);
    if (item.name != path.last) throw _invalid;
    return item;
  }

  static MangaExternalEntry _entry(Object? raw, List<String> dir, int depth) {
    if (raw
        case {
          'relativePath': List<Object?> segments,
          'name': String name,
          'isDirectory': bool isDirectory,
          'size': int? size,
          'modifiedMs': int modifiedMs,
        }
        when (size == null || size >= -1) && segments.length > dir.length && segments.length <= dir.length + depth) {
      if (segments.last != name || segments.any((part) => part is! String)) throw _invalid;
      for (var i = 0; i < dir.length; i++) {
        if (segments[i] != dir[i]) throw _invalid;
      }
      return MangaExternalEntry(
        relativePath: _checked(segments.cast<String>()),
        name: name,
        isDirectory: isDirectory,
        size: size ?? -1,
        modifiedMs: modifiedMs,
      );
    }
    throw _invalid;
  }

  @override
  Future<Directory> externalCacheDirectory() async {
    if (_desktop) return Directory(p.join(_directory.base.path, 'cache', 'ext_bridge'));
    return Directory(p.join((await getTemporaryDirectory()).path, 'manga_ext_cache'));
  }

  // iOS 的 NSSearchPathForDirectoriesInDomains 与 FileManager 有时给出不同的系统别名。
  String _cachePath(String path) =>
      _os == CampusOs.ios && path.startsWith('/private/var/') ? path.substring('/private'.length) : path;

  @override
  Future<File> materializeFile(
    List<String> relativePath,
    Directory cacheDir, {
    int? expectedSize,
    int? expectedModifiedMs,
  }) async {
    final path = _checked(relativePath, child: true);
    if (expectedSize != null) RangeError.checkValueInInterval(expectedSize, 0, _maxFileBytes);
    if (_desktop) return _directory.original(path, expectedSize, expectedModifiedMs);

    // 原生只接受系统私有缓存中的这一个目录。原生会补入目录身份和实时文件属性再算最终文件名。
    final cache = await externalCacheDirectory();
    await _ensureDirectory(cache.path);
    final digest = sha256.convert(utf8.encode('${path.join('/')}:${expectedSize ?? 0}:${expectedModifiedMs ?? 0}'));
    final ext = p.extension(path.last);
    final result = await _channel.invokeMethod<Object?>('copyToCache', {
      'relativePath': path,
      'cachePath': p.join(cache.path, _extension.hasMatch(ext) ? '$digest$ext' : '$digest'),
      'expectedSize': ?expectedSize,
      'expectedModifiedMs': ?expectedModifiedMs,
    });
    if (result is! String || !_cacheName.hasMatch(p.basename(result))) throw _invalid;
    final file = File(p.join(cache.path, p.basename(result)));
    if (_cachePath(result) != _cachePath(file.path) ||
        await _type(cache.path) != FileSystemEntityType.directory ||
        await _type(file.path) != FileSystemEntityType.file) {
      throw _invalid;
    }
    final size = await file.length();
    if (size > _maxFileBytes || (expectedSize != null && size != expectedSize)) throw _invalid;
    return file;
  }

  @override
  Future<void> writeFile(List<String> relativePath, File sourceFile) => _publish(relativePath, sourceFile);

  @override
  Future<void> writeDirectory(List<String> relativeDir, Directory sourceDir) => _publish(relativeDir, sourceDir);

  Future<void> _publish(List<String> relativePath, FileSystemEntity source) async {
    final path = _checked(relativePath, child: true);
    final base = _directory.base.path;
    final origin = source.absolute.path;
    // 备份的写入意图已落盘，本地拒绝源文件也必须明确撤销意图。
    final invalidSource = path.first == 'autobackup' ? const MangaExternalWriteNotPublished() : _invalid;
    if (p.split(origin).contains('..') || p.equals(base, origin) || p.isWithin(origin, base)) throw invalidSource;
    // 私有工作区只允许导出已验证的导入、下载暂存与标准备份。
    if (p.isWithin(base, origin)) {
      final parts = p.split(p.relative(origin, from: base));
      final allowed = switch (path.first) {
        'local' => parts.first == 'local_import',
        'downloads' => parts.first == 'offline' || parts.first == 'staging',
        'autobackup' =>
          source is File &&
              (parts.first == 'autobackup' || parts.first.startsWith('manga_temp_')) &&
              parts.last.endsWith('.tachibk') &&
              path.last.endsWith('.tachibk'),
        _ => false,
      };
      if (!allowed || parts.length < 2) throw invalidSource;
    }
    if (_desktop) return _desktopWrites.synchronized(() => _directory.publish(path, source));
    try {
      await _channel.invokeMethod<void>(source is File ? 'writeFile' : 'writeDirectory', {
        'relativePath': path,
        'sourcePath': origin,
      });
    } on PlatformException catch (error) {
      // 另名回收或冲突复查不明时，不能按请求名认领。普通回执丢失保留原始类型。
      if (error.code == 'STORAGE_CONFLICT') throw _storageConflict;
      if (error.code == 'STORAGE_NOT_PUBLISHED') throw const MangaExternalWriteNotPublished();
      if (error.code == 'STORAGE_UNCONFIRMED') throw const MangaExternalWriteUnconfirmed();
      rethrow;
    }
  }

  @override
  Future<bool> exists(List<String> relativePath) async {
    final path = _checked(relativePath);
    if (_desktop) return _directory.exists(path);
    return await _channel.invokeMethod<bool>('exists', {'relativePath': path}) ?? (throw _invalid);
  }

  @override
  Future<void> deleteEntry(List<String> relativePath) async {
    final path = _checked(relativePath);
    MangaExternalPaths.validateDeletePath(path);
    if (_desktop) return _desktopWrites.synchronized(() => _directory.delete(path));
    await _channel.invokeMethod<void>('deleteEntry', {'relativePath': path});
  }

  @override
  Future<int> measureBytes(List<String> relativeDir) async {
    final dir = _checked(relativeDir);
    if (_desktop) return _directory.measure(dir);
    final size = await _channel.invokeMethod<int>('measureBytes', {'relativePath': dir});
    if (size == null || size < 0) throw _invalid;
    return size;
  }
}
