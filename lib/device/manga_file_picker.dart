import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/validation.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_ports.dart';

/// 移动端只传本次选择的缓存路径，避免通用插件在平台线程把归档读入内存。
final class DeviceMangaFilePicker implements MangaFilePickerPort {
  const DeviceMangaFilePicker();

  static const _channel = MethodChannel('superxd/manga_files');
  static const _invalid = FormatException('漫画文件选择结果无效');
  static final _forbidden = RegExp(r'[/\\:*?"<>|\x00-\x1f\x7f-\x9f]');

  @override
  Future<List<MangaPickedFile>> pickFiles({bool multiple = false}) async {
    if (campusOs == CampusOs.other) {
      final files = multiple ? await openFiles() : [?await openFile()];
      return [for (final file in files) MangaPickedFile(file: File(file.path), name: file.name)];
    }

    final rows = await _channel.invokeMethod<Object?>('pickFiles', {'multiple': multiple});
    if (rows is! List) throw _invalid;
    if (rows.isEmpty) return const [];
    return _parseSession(rows.first, (root) {
      if (rows.length > (multiple ? mangaPickFileLimit : 1)) throw _invalid;
      final files = <MangaPickedFile>[];
      for (final row in rows) {
        final item = _item(row, root);
        files.add(MangaPickedFile(file: File(item.path), name: item.name, sessionDirectory: root));
      }
      return files;
    });
  }

  @override
  Future<MangaPickedDirectory?> pickDirectory() async {
    if (campusOs == CampusOs.other) {
      final path = await getDirectoryPath();
      if (path == null) return null;
      final directory = Directory(path);
      return MangaPickedDirectory(
        directory: directory,
        name: p.basename(path),
        fileCount: await _count(directory),
      );
    }

    final Object? row;
    try {
      row = await _channel.invokeMethod<Object?>('pickDirectory');
    } on PlatformException catch (error) {
      if (error.code == 'FOLDER_UNSUPPORTED') throw UnsupportedError('此设备不支持选择文件夹');
      rethrow;
    }
    if (row == null) return null;
    return _parseSession(row, (root) {
      if (row case {'fileCount': int count} when count >= 0 && count <= mangaPickFileLimit) {
        final item = _item(row, root);
        return MangaPickedDirectory(
          directory: Directory(item.path),
          name: item.name,
          fileCount: count,
          sessionDirectory: root,
        );
      }
      throw _invalid;
    });
  }

  // 只信任首项经过校验的根。后续条目混入其他会话时整批拒收，不触碰其他目录。
  static Future<T> _parseSession<T>(Object? first, T Function(Directory root) parse) async {
    final root = await _session(first);
    try {
      return parse(root);
    } catch (_) {
      await discardMangaPickSession(root);
      rethrow;
    }
  }

  // iOS 的 FileManager 和 NSSearchPathForDirectoriesInDomains 可能给出不同的系统别名。
  static String _cachePath(String path) =>
      campusIsIos && path.startsWith('/private/var/') ? path.substring('/private'.length) : path;

  // UI 将递归回收此目录。逐层拒绝链接，并且只接受缓存下的本次 UUID 目录。
  static Future<Directory> _session(Object? row) async {
    if (row case {'root': String root}) {
      final cache = await getTemporaryDirectory();
      final parent = p.join(cache.path, 'manga_pick');
      final id = p.basename(root);
      if (UuidValidation.isValidUUID(fromString: id) &&
          _cachePath(root) == _cachePath(p.join(parent, id)) &&
          await FileSystemEntity.type(parent, followLinks: false) == FileSystemEntityType.directory &&
          await FileSystemEntity.type(root, followLinks: false) == FileSystemEntityType.directory) {
        return Directory(root);
      }
    }
    throw _invalid;
  }

  static ({String name, String path}) _item(Object? row, Directory session) {
    if (row case {'root': String root, 'name': String name, 'path': String path}) {
      if (root == session.path &&
          name.trim().isNotEmpty &&
          !name.startsWith('.') &&
          !_forbidden.hasMatch(name) &&
          path == p.join(root, name)) {
        return (name: name, path: path);
      }
    }
    throw _invalid;
  }

  // 桌面端只统计，不复制原件。与三端选择器保持同一深度和文件上限。
  static Future<int> _count(Directory directory) async {
    if (await FileSystemEntity.type(directory.path, followLinks: false) != FileSystemEntityType.directory) throw _invalid;
    var count = 0;
    var remaining = (mangaPickDepthLimit + 1) * mangaPickFileLimit;
    Future<void> visit(Directory folder, int depth) async {
      await for (final entry in folder.list(followLinks: false)) {
        if (--remaining < 0) throw _invalid;
        final name = p.basename(entry.path);
        if (name.startsWith('.')) continue;
        if (entry is Directory && depth < mangaPickDepthLimit) {
          await visit(entry, depth + 1);
        } else if (entry is File && isMangaImportFile(name)) {
          if (++count > mangaPickFileLimit) throw _invalid;
        }
      }
    }

    await visit(directory, 0);
    return count;
  }
}
