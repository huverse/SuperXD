import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/local/manga_backup_service.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_external_cache.dart';
import 'package:superxd/local/manga_local_files.dart';

const _invalid = FormatException('私有备份清单损坏');
final _filename = RegExp(r'^auto_[0-9]{1,20}_[a-f0-9]{8}\.tachibk$');
final _manual = RegExp(r'^manga_[a-f0-9-]{36}\.tachibk$');
final _digest = RegExp(r'^[a-f0-9]{64}$');

typedef _Mirror = ({String name, String hash, int bytes});

/// 当前绑定的一份私有清单，按发布顺序轮转，不能凭用户文件的名字或修改时间认领。
final class _Mirrors {
  _Mirrors(this.target);
  final String target;
  int keep = 10;
  final pending = <String>[];
  final written = <_Mirror>[];

  static Future<_Mirrors> read(File file, String target) async {
    final index = _Mirrors(target);
    if (await localType(file.path) == FileSystemEntityType.notFound) return index;
    final data = jsonDecode(utf8.decode(await readLocalFile(file, 16 << 10))) as Map<String, Object?>;
    if (data['target'] != target) return index;
    final pending = data['pending'] as List<Object?>;
    final written = data['written'] as List<Object?>;
    index.keep = data['keep'] as int;
    if (index.keep < 1 || index.keep > 10 || pending.length > 10 || written.length > 10) throw _invalid;
    final seen = <String>{};
    for (final name in pending.cast<String>()) {
      if (!_filename.hasMatch(name) || !seen.add(name)) throw _invalid;
      index.pending.add(name);
    }
    for (final row in written) {
      if (row case [String name, String hash, int bytes]
          when (_filename.hasMatch(name) || _manual.hasMatch(name)) &&
              seen.add(name) &&
              _digest.hasMatch(hash) &&
              bytes > 0 &&
              bytes <= const BackupLimits().maxCompressedBytes) {
        index.written.add((name: name, hash: hash, bytes: bytes));
      } else {
        throw _invalid;
      }
    }
    return index;
  }

  Map<String, Object> toJson() => {
    'target': target,
    'keep': keep,
    'pending': pending.take(keep).toList(),
    'written': [
      for (final item in written) [item.name, item.hash, item.bytes],
    ],
  };
}

/// 工作区串行执行创建、预检和删除。系统唤醒只读独立的原子调度快照。
final class MangaAutoBackupStore {
  MangaAutoBackupStore(this._base, {this.beforeVerify, this.externalStorage, this.externalCache});
  final Directory _base;
  final Future<void> Function(File)? beforeVerify;
  final MangaExternalStoragePort? externalStorage;
  final MangaExternalCache? externalCache;
  Directory get _directory => Directory(p.join(_base.path, 'autobackup'));
  File get _index => File(p.join(_directory.path, 'index.json'));
  File get _mirrors => File(p.join(_directory.path, 'mirrors.json'));
  File get _schedule => File(p.join(_base.path, 'maintenance_schedule.json'));

  Future<MangaMaintenancePreferences> readSchedule() async {
    try {
      if (await localType(_base.path) == FileSystemEntityType.notFound) return const MangaMaintenancePreferences();
      await checkLocalDirectory(_base);
      if (await localType(_schedule.path) == FileSystemEntityType.notFound) return const MangaMaintenancePreferences();
      final data = jsonDecode(utf8.decode(await readLocalFile(_schedule, 4096)));
      return MangaMaintenancePreferences.fromJson(data as Map<String, Object?>);
    } catch (error, stack) {
      campusLog('[MangaBackup] action=read_schedule errorType=${error.runtimeType}\n$stack');
      return const MangaMaintenancePreferences();
    }
  }

  Future<void> writeSchedule(MangaMaintenancePreferences prefs) async {
    await _base.create(recursive: true);
    await checkLocalDirectory(_base);
    await _replace(_schedule, prefs.toJson(includeSummary: false));
  }

  Future<void> _replace(File file, Object value, {void Function()? checkActive}) async {
    final temp = File('${file.path}.tmp');
    // 上次被系统强制中止时可能留下同名临时文件。不能跟随链接写入。
    if (await localType(temp.path) == FileSystemEntityType.file) await temp.delete();
    await temp.create(exclusive: true);
    try {
      await temp.writeAsString(jsonEncode(value), flush: true);
      checkActive?.call();
      await temp.rename(file.path);
    } catch (_) {
      await temp.delete();
      rethrow;
    }
  }

  Future<List<MangaAutoBackupEntry>> list() async {
    if (await localType(_directory.path) == FileSystemEntityType.notFound) return [];
    await checkLocalDirectory(_directory);
    if (await localType(_index.path) == FileSystemEntityType.notFound) return [];
    final bytes = await readLocalFile(_index, 16 << 10);
    try {
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      final rows = data['entries'] as List<Object?>;
      if (data['version'] != 1 || rows.length > 10) throw _invalid;
      final seen = <String>{};
      return rows.map((row) {
        final item = row as Map<String, Object?>;
        final entry = MangaAutoBackupEntry(
          fileName: item['fileName'] as String,
          sha256: item['sha256'] as String,
          createdAt: DateTime.parse(item['createdAt'] as String),
          bytes: item['bytes'] as int,
          mangaCount: item['mangaCount'] as int,
          chapterCount: item['chapterCount'] as int,
        );
        if (!_filename.hasMatch(entry.fileName) ||
            !seen.add(entry.fileName) ||
            !_digest.hasMatch(entry.sha256) ||
            !entry.createdAt.isUtc ||
            entry.bytes <= 0 ||
            entry.bytes > const BackupLimits().maxCompressedBytes ||
            entry.mangaCount < 0 ||
            entry.chapterCount < 0) {
          throw _invalid;
        }
        return entry;
      }).toList();
    } catch (_) {
      throw _invalid;
    }
  }

  Future<void> _publish(Iterable<MangaAutoBackupEntry> entries, {void Function()? checkActive}) => _replace(_index, {
    'version': 1,
    'entries': [
      for (final entry in entries)
        {
          'fileName': entry.fileName,
          'sha256': entry.sha256,
          'createdAt': entry.createdAt.toUtc().toIso8601String(),
          'bytes': entry.bytes,
          'mangaCount': entry.mangaCount,
          'chapterCount': entry.chapterCount,
        },
    ],
  }, checkActive: checkActive);

  Future<MangaAutoBackupEntry> createVerifiedBackup(
    MangaDatabase db, {
    required int keepCount,
    bool Function()? keepGoing,
  }) async {
    void checkActive() {
      if (keepGoing?.call() == false) throw StateError('私有备份已取消');
    }

    checkActive();
    await _directory.create(recursive: true);
    final previous = await list();
    final id = const Uuid().v4();
    final temp = File(p.join(_directory.path, 'auto_$id.tachibk.tmp'));
    final service = MangaBackupService(db, _base, _directory);
    final report = await service.exportVerified(
      temp,
      const MangaExportOptions(),
      checkActive: checkActive,
      beforeVerify: beforeVerify,
    );
    final now = DateTime.now().toUtc();
    final fileName = 'auto_${now.microsecondsSinceEpoch}_${id.substring(0, 8)}.tachibk';
    final path = p.join(_directory.path, fileName);
    final keep = keepCount.clamp(1, 10);
    late final MangaAutoBackupEntry entry;
    var staged = temp;
    try {
      checkActive();
      entry = MangaAutoBackupEntry(
        fileName: fileName,
        sha256: report.sha256,
        createdAt: now,
        bytes: await temp.length(),
        mangaCount: report.mangaCount,
        chapterCount: report.chapterCount,
      );
      if (await localType(path) != FileSystemEntityType.notFound) throw StateError('私有备份文件名冲突');
      checkActive();
      staged = await temp.rename(path);
      await _publish([entry, ...previous.take(keep - 1)], checkActive: checkActive);
    } catch (_) {
      await staged.delete();
      rethrow;
    }
    // 清单已原子提交，清理只限上份清单多出的文件。不能把清理失败当成备份失败。
    for (final old in previous.skip(keep - 1)) {
      try {
        await _remove(old);
      } catch (error, stack) {
        campusLog('[MangaBackup] action=prune errorType=${error.runtimeType}\n$stack');
      }
    }
    if (keepGoing?.call() != false) {
      await _mirror(automatic: entry, keepCount: keep, keepGoing: keepGoing);
    }
    return entry;
  }

  /// 仅接收 exportBackup 已复检的标准包，侧车和 WebDAV 暂存文件不经过这里。
  Future<void> mirrorExport(File source, {required int keepCount}) => _mirror(manual: source, keepCount: keepCount);

  /// 独立后台引擎可能没有目录通道。仅补写同一绑定下明确登记且仍在私有清单中的文件。
  Future<void> resumeMirrors() => _mirror();

  Future<void> _mirror({
    MangaAutoBackupEntry? automatic,
    File? manual,
    int? keepCount,
    bool Function()? keepGoing,
  }) async {
    final port = externalStorage;
    if (port == null) return;
    try {
      if (keepCount == null && await localType(_mirrors.path) == FileSystemEntityType.notFound) return;
      final location = await port.currentLocation();
      final binding = location.bindingId ?? location.displayPath;
      if (location.mode != MangaStorageMode.external || binding.isEmpty) return;
      if (!location.available && (automatic == null || location.bindingId == null)) return;
      await _directory.create(recursive: true);
      await checkLocalDirectory(_directory);
      final index = await _Mirrors.read(_mirrors, sha256.convert(utf8.encode(binding)).toString());
      if (keepCount != null) index.keep = keepCount.clamp(1, 10);
      if (automatic != null) {
        index.pending.insert(0, automatic.fileName);
        // 写入前先登记，进程中断也只补当前目录。重启后不覆盖任何同名文件。
        await _replace(_mirrors, index.toJson());
      }
      if (!location.available || (index.pending.isEmpty && manual == null)) return;
      Future<void> publish(File source, _Mirror item) async {
        final path = ['autobackup', item.name];
        if (await port.exists(path)) return;
        await port.writeFile(path, source);
        index.written.insert(0, item);
      }

      if (index.pending.isNotEmpty) {
        final entries = {for (final entry in await list()) entry.fileName: entry};
        final available = manual == null ? index.keep : index.keep - 1;
        for (final name in index.pending.take(available).toList().reversed) {
          if (keepGoing?.call() == false) return;
          final entry = entries[name];
          if (entry == null) continue;
          final file = File(p.join(_directory.path, name));
          final item = (name: name, hash: entry.sha256, bytes: entry.bytes);
          if (name == automatic?.fileName || await _matches(file, item)) await publish(file, item);
        }
        index.pending.clear();
      }
      if (manual != null) {
        final name = p.basename(manual.path);
        if (!_manual.hasMatch(name)) throw _invalid;
        final bytes = await checkLocalFile(manual, const BackupLimits().maxCompressedBytes);
        await publish(manual, (
          name: name,
          hash: (await sha256.bind(manual.openRead()).first).toString(),
          bytes: bytes,
        ));
      }
      final obsolete = index.written.skip(index.keep).toList();
      if (obsolete.isNotEmpty) index.written.length = index.keep;
      await _replace(_mirrors, index.toJson());
      if (obsolete.isEmpty || keepGoing?.call() == false) return;
      final cache = externalCache ?? MangaExternalCache(port, Directory(p.join(_base.path, 'cache', 'ext_bridge')));
      for (final old in obsolete) {
        if (keepGoing?.call() == false) return;
        try {
          final path = ['autobackup', old.name];
          final file = await port.lookupEntry(path);
          if (file == null || file.isDirectory || file.size != old.bytes) continue;
          final lease = await cache.acquire(file);
          try {
            if (!await _matches(lease.file, old)) continue;
            final latest = await port.lookupEntry(path);
            if (latest != null &&
                !latest.isDirectory &&
                latest.size == old.bytes &&
                latest.modifiedMs == file.modifiedMs) {
              await port.deleteEntry(path);
            }
          } finally {
            await lease.release();
          }
        } catch (error, stack) {
          campusLog('[MangaBackup] action=prune_mirror errorType=${error.runtimeType}\n$stack');
        }
      }
    } catch (error, stack) {
      // 已提交的私有清单和已验证的导出文件始终有效。
      campusLog('[MangaBackup] action=mirror errorType=${error.runtimeType}\n$stack');
    }
  }

  static Future<bool> _matches(File file, _Mirror item) async =>
      await localType(file.path) == FileSystemEntityType.file &&
      await file.length() == item.bytes &&
      (await sha256.bind(file.openRead(0, item.bytes)).first).toString() == item.hash;

  Future<void> _remove(MangaAutoBackupEntry entry) async {
    final file = File(p.join(_directory.path, entry.fileName));
    if (await localType(file.path) == FileSystemEntityType.file) await file.delete();
  }

  MangaAutoBackupEntry _find(List<MangaAutoBackupEntry> entries, String fileName) =>
      entries.where((entry) => entry.fileName == fileName).firstOrNull ?? (throw StateError('私有备份不存在'));

  Future<MangaBackupPlan> inspect(String fileName, MangaBackupService service) async {
    final entry = _find(await list(), fileName);
    final file = File(p.join(_directory.path, entry.fileName));
    if (await checkLocalFile(file, entry.bytes) != entry.bytes) {
      throw const FormatException('私有备份校验失败');
    }
    // 校验真正用于恢复的隔离副本，避免预检前额外通读文件或检查后原件被调换。
    return service.inspectBackup(file, expectedSha256: entry.sha256);
  }

  Future<void> delete(String fileName) async {
    final entries = await list();
    final target = _find(entries, fileName);
    await _publish(entries.where((entry) => entry != target));
    try {
      await _remove(target);
    } catch (_) {
      await _publish(entries);
      rethrow;
    }
  }
}
