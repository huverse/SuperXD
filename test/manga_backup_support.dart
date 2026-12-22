import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/domain/manga_storage_location.dart';

/// 末次判空后放入真实用户文件。保留系统 File 和独占发布调用，由操作系统返回冲突。
final class MangaLateOriginal extends MangaPublishOverrides {
  MangaLateOriginal({this.blockCleanup = false});
  final bool blockCleanup;
  late final File original;
  late final File extra;
  late final List<int> bytes;

  @override
  Future<void> beforePublish(FileSystemEntity staged, String destination) async {
    final file = staged as File;
    bytes = blockCleanup ? await file.readAsBytes() : [0, 255, 42, 13, 10];
    original = await File(destination).create(exclusive: true);
    await original.writeAsBytes(bytes, flush: true);
    if (blockCleanup) {
      // 留下同内容的额外副本，让真实的非递归目录删除报非空，不能靠 finally 再删一次。
      extra = await file.copy(p.join(file.parent.path, 'extra.tachibk'));
    }
  }
}

enum MangaRenameFault { refused, cleanup, occupied, moved, replaced }

/// 只拦截桌面随机暂存区的 entry。复制、复查与清单读写仍经过真实文件系统。
final class MangaRenameOverrides extends MangaPublishOverrides {
  MangaRenameOverrides(this.fault);

  final MangaRenameFault fault;
  int attempts = 0;
  int cleanups = 0;

  @override
  Future<void> beforePublish(FileSystemEntity staged, String destination) async {
    await (staged as _StagedFile).rename(destination);
  }

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return p.basename(path) == 'entry' && p.basename(p.dirname(path)).startsWith('.superxd-')
        ? _StagedFile(file, this)
        : file;
  }
}

final class _StagedFile extends Fake implements File {
  _StagedFile(this.file, this.script);

  final File file;
  final MangaRenameOverrides script;

  @override
  String get path => file.path;

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    await file.create(recursive: recursive, exclusive: exclusive);
    return this;
  }

  @override
  IOSink openWrite({FileMode mode = FileMode.write, Encoding encoding = utf8}) =>
      file.openWrite(mode: mode, encoding: encoding);

  @override
  Future<int> length() => file.length();

  @override
  Future<File> rename(String newPath) async {
    script.attempts++;
    if (script.fault == MangaRenameFault.occupied) await file.copy(newPath);
    if (script.fault == MangaRenameFault.moved) await file.rename(newPath);
    if (script.fault == MangaRenameFault.replaced) await file.writeAsBytes([4, 5, 6, 7], flush: true);
    throw const FileSystemException('改名失败');
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) {
    script.cleanups++;
    if (script.fault == MangaRenameFault.cleanup) throw const FileSystemException('暂存回收失败');
    return file.delete(recursive: recursive);
  }
}

enum MangaRotationFault {
  missing('本次副本缺失', reads: 1),
  truncated('本次副本截空', reads: 1),
  unknownSize('本次副本大小未知', reads: 1),
  damaged('本次副本等长损坏'),
  unreadable('本次副本读取失败'),
  prune('旧副本删除失败');

  const MangaRotationFault(this.label, {this.reads = 2});
  final String label;
  final int reads;
}

/// 首次核验在读取前后各查一次元数据。到轮换复验才改变真实目录中的手动副本。
final class MangaRotationStorage extends Fake implements MangaExternalStoragePort, MangaExternalStatPort {
  MangaRotationStorage(this.storage, this.folder, this.fault, {this.blockIndex, this.loseDeleteReceipt = false});

  final DeviceMangaExternalStorage storage;
  final Directory folder;
  final MangaRotationFault fault;
  final Directory? blockIndex;
  final bool loseDeleteReceipt;
  final deletions = <String>[];
  int _manualStats = 0;
  int manualReads = 0;

  @override
  Future<MangaStorageLocation> currentLocation() => storage.currentLocation();

  @override
  Future<bool> exists(List<String> relativePath) => storage.exists(relativePath);

  @override
  Future<void> writeFile(List<String> relativePath, File sourceFile) => storage.writeFile(relativePath, sourceFile);

  @override
  Future<MangaExternalEntry?> statEntry(List<String> relativePath) async {
    if (relativePath.last.startsWith('manga_') && ++_manualStats == 3) {
      final file = File(p.join(folder.path, relativePath.last));
      if (fault == MangaRotationFault.missing) {
        await file.delete();
      } else if (fault == MangaRotationFault.truncated) {
        await file.writeAsBytes(const <int>[], flush: true);
        await blockIndex?.create();
      } else if (fault == MangaRotationFault.unknownSize) {
        final entry = (await storage.statEntry(relativePath))!;
        return MangaExternalEntry(
          relativePath: entry.relativePath,
          name: entry.name,
          isDirectory: false,
          size: -1,
          modifiedMs: entry.modifiedMs,
        );
      } else if (fault == MangaRotationFault.damaged) {
        final modified = await file.lastModified();
        final bytes = await file.readAsBytes();
        bytes[0] ^= 1;
        await file.writeAsBytes(bytes, flush: true);
        await file.setLastModified(modified);
      }
    }
    return storage.statEntry(relativePath);
  }

  @override
  Future<File> materializeFile(
    List<String> relativePath,
    Directory cacheDir, {
    int? expectedSize,
    int? expectedModifiedMs,
  }) {
    if (relativePath.last.startsWith('manga_') && ++manualReads == 2 && fault == MangaRotationFault.unreadable) {
      throw const FileSystemException('轮换复验时无法读取');
    }
    return storage.materializeFile(
      relativePath,
      cacheDir,
      expectedSize: expectedSize,
      expectedModifiedMs: expectedModifiedMs,
    );
  }

  @override
  Future<void> deleteEntry(List<String> relativePath) async {
    deletions.add(relativePath.last);
    if (fault == MangaRotationFault.prune && !loseDeleteReceipt) throw const FileSystemException('旧副本无法删除');
    await storage.deleteEntry(relativePath);
    if (loseDeleteReceipt) {
      await blockIndex?.create();
      throw const FileSystemException('旧副本已删除但回执丢失');
    }
  }
}
