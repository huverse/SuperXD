import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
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
typedef _PrivateIndex = ({List<MangaAutoBackupEntry> entries, Map<String, String> unregistered});

enum _Match { absent, changed, verified }

/// 每个目录按确认完成顺序轮换。只存绑定摘要，不记录目录路径。
final class _Mirrors {
  _Mirrors(this.target);
  static const maxTargets = 16;
  // 包括尚未收到写入回执和暂时无法清理的项。达到上限时先核对，不能挤掉未决记录。
  static const maxCopies = 32;
  final String target;
  int keep = 10;
  final pending = <String>[];
  final unknown = <_Mirror>[];
  final written = <_Mirror>[];
  // 本次撤销的请求名。仅缺失的自动副本可保留原有的待补资格。
  final revoked = <String, bool>{};
  // 只留请求名用于提醒。归属不明的文件没有轮换资格，也不按名重试。
  final unconfirmed = <String>[];
  String? get warningRevision =>
      unconfirmed.isEmpty ? null : sha256.convert(utf8.encode(jsonEncode([target, ...unconfirmed]))).toString();
  bool legacyIntents = false;

  static Future<List<_Mirrors>> read(File file) async {
    if (await localType(file.path) == FileSystemEntityType.notFound) return [];
    final data = jsonDecode(utf8.decode(await readLocalFile(file, 128 << 10))) as Map<String, Object?>;
    // 旧清单本身就是一个目标，首次更新时一并迁移。
    final rows = switch (data['version']) {
      null => [data],
      2 => data['targets'] as List<Object?>,
      _ => throw _invalid,
    };
    if (rows.length > maxTargets) throw _invalid;
    final targets = <String>{};
    return [
      for (final row in rows.cast<Map<String, Object?>>()) _Mirrors._parse(row, targets),
    ];
  }

  _Mirrors._parse(Map<String, Object?> data, Set<String> targets) : target = data['target'] as String {
    if (!_digest.hasMatch(target) || !targets.add(target)) throw _invalid;
    keep = data['keep'] as int;
    final names = data['pending'] as List<Object?>;
    if (keep < 1 || keep > 10 || names.length > 10) throw _invalid;
    for (final name in names.cast<String>()) {
      if (!_filename.hasMatch(name) || pending.contains(name)) throw _invalid;
      pending.add(name);
    }
    final seen = <String>{};
    void parse(Object? rows, List<_Mirror> items) {
      for (final row in rows as List<Object?>) {
        if (row case [String name, String hash, int bytes]
            when (_filename.hasMatch(name) || _manual.hasMatch(name)) &&
                seen.add(name) &&
                seen.length <= maxCopies &&
                _digest.hasMatch(hash) &&
                bytes > 0 &&
                bytes <= const BackupLimits().maxCompressedBytes) {
          items.add((name: name, hash: hash, bytes: bytes));
        } else {
          throw _invalid;
        }
      }
    }

    parse(data['written'], written);
    if (pending.any(seen.contains)) throw _invalid;
    // 未确认的自动写入同时保留待补资格，核对为缺失才可重写。
    parse(data['unknown'] ?? const [], unknown);
    legacyIntents = unknown.isNotEmpty && data['afterWrite'] != true;
    final isolated = data['unconfirmed'] as List<Object?>? ?? const <Object?>[];
    if (isolated.length > maxCopies) throw _invalid;
    for (final name in isolated.cast<String>()) {
      if ((!_filename.hasMatch(name) && !_manual.hasMatch(name)) || !seen.add(name) || pending.contains(name)) {
        throw _invalid;
      }
      unconfirmed.add(name);
    }
  }

  void removeClaim(String name, {bool keepPending = false}) {
    if (!keepPending) pending.remove(name);
    unknown.removeWhere((item) => item.name == name);
    written.removeWhere((item) => item.name == name);
  }

  void revoke(String name, {required bool keepPending}) {
    removeClaim(name, keepPending: keepPending);
    revoked[name] = keepPending;
  }

  void quarantine(String name) {
    removeClaim(name);
    unconfirmed.remove(name);
    unconfirmed.insert(0, name);
    if (unconfirmed.length > maxCopies) unconfirmed.removeLast();
  }

  void confirm(_Mirror item) {
    unknown.remove(item);
    pending.remove(item.name);
    written.insert(0, item);
  }

  Map<String, Object> toJson() => {
    'target': target,
    'keep': keep,
    'pending': pending,
    if (unconfirmed.isNotEmpty) 'unconfirmed': unconfirmed,
    if (!legacyIntents) 'afterWrite': true,
    'unknown': [
      for (final item in unknown) [item.name, item.hash, item.bytes],
    ],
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
  File get _intent => File('${_mirrors.path}.intent');
  File get _revoked => File(p.join(_directory.path, 'mirrors.revoked'));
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

  Future<List<MangaAutoBackupEntry>> list() async => (await _readIndex()).entries;

  Future<_PrivateIndex> _readIndex() async {
    final unregistered = <String, String>{};
    final empty = (entries: <MangaAutoBackupEntry>[], unregistered: unregistered);
    if (await localType(_directory.path) == FileSystemEntityType.notFound) return empty;
    await checkLocalDirectory(_directory);
    if (await localType(_index.path) == FileSystemEntityType.notFound) return empty;
    final bytes = await readLocalFile(_index, 16 << 10);
    try {
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      final rows = data['entries'] as List<Object?>;
      if (data['version'] != 1 || rows.length > 10) throw _invalid;
      final seen = <String>{};
      final entries = rows.map((row) {
        final item = row as Map<String, Object?>;
        final target = item['mirrorTarget'] as String?;
        final entry = MangaAutoBackupEntry(
          fileName: item['fileName'] as String,
          sha256: item['sha256'] as String,
          createdAt: DateTime.parse(item['createdAt'] as String),
          bytes: item['bytes'] as int,
          mangaCount: item['mangaCount'] as int,
          chapterCount: item['chapterCount'] as int,
          mirrorRegistrationFailed: target != null,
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
        if (target != null) {
          if (!_digest.hasMatch(target)) throw _invalid;
          unregistered[entry.fileName] = target;
        }
        return entry;
      }).toList();
      return (entries: entries, unregistered: unregistered);
    } catch (_) {
      throw _invalid;
    }
  }

  Future<void> _publish(_PrivateIndex index, {void Function()? checkActive}) => _replace(_index, {
    'version': 1,
    'entries': [
      for (final entry in index.entries)
        {
          'fileName': entry.fileName,
          'mirrorTarget': ?index.unregistered[entry.fileName],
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
    final previous = await _readIndex();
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
    late final _PrivateIndex committed;
    MangaStorageLocation? location;
    var registrationFailed = false;
    try {
      location = await externalStorage?.currentLocation();
    } catch (error, stack) {
      registrationFailed = true;
      campusLog('[MangaBackup] action=mirror_location errorType=${error.runtimeType}\n$stack');
    }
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
      // 与私有包一起提交原绑定。即使目标清单全部占满，待办也随私有条目有界保留。
      final entries = [entry, ...previous.entries.take(keep - 1)];
      final unregistered = <String, String>{
        for (final old in entries) old.fileName: ?previous.unregistered[old.fileName],
      };
      if (location?.mode == MangaStorageMode.external) {
        final target = _targetOf(location!);
        if (target == null) {
          registrationFailed = true;
        } else {
          unregistered[fileName] = target;
        }
      }
      committed = (entries: entries, unregistered: unregistered);
      await _publish(committed, checkActive: checkActive);
    } catch (_) {
      await staged.delete();
      rethrow;
    }
    // 清单已原子提交，清理只限上份清单多出的文件。不能把清理失败当成备份失败。
    for (final old in previous.entries.skip(keep - 1)) {
      try {
        await _remove(old);
      } catch (error, stack) {
        campusLog('[MangaBackup] action=prune errorType=${error.runtimeType}\n$stack');
      }
    }
    if (committed.unregistered.containsKey(fileName) && keepGoing?.call() != false) {
      await _mirror(committed: committed, location: location, keepCount: keep, keepGoing: keepGoing);
    }
    return registrationFailed || committed.unregistered.containsKey(fileName)
        ? entry.copyWith(mirrorRegistrationFailed: true)
        : entry;
  }

  static String? _targetOf(MangaStorageLocation location) {
    final binding = location.bindingId;
    return binding == null || binding.isEmpty ? null : sha256.convert(utf8.encode(binding)).toString();
  }

  // 工作区独占目录，前台和维护共用该实例。系统交付期间磁盘上仍是待核对项，
  // 服务在 finally 归还；若进程中断，下次开库可直接核对，无需依赖临时源文件。
  final _delivering = <String, String>{};

  /// 仅接收 exportBackup 已复检的标准包，侧车和 WebDAV 暂存文件不经过这里。
  Future<MangaBackupMirrorResult> mirrorExport(File source, {required int keepCount, bool holdForDelivery = false}) =>
      _mirror(manual: source, keepCount: keepCount, holdForDelivery: holdForDelivery);

  Future<MangaBackupMirrorResult> finishDelivery(File source, {required int? keepCount}) async {
    final name = p.basename(source.path);
    final target = _delivering.remove(name);
    if (target == null || keepCount == null) return MangaBackupMirrorResult.unknown;
    return _mirror(delivery: (name: name, target: target), keepCount: keepCount);
  }

  /// 独立后台引擎可能没有目录通道。仅补写同一绑定下明确登记且仍在私有清单中的文件。
  Future<void> resumeMirrors({required int keepCount}) async {
    await _mirror(keepCount: keepCount);
  }

  // 工作区串行操作，每轮只核对一个绑定。独立刷盘，不能依赖 mirrors.json.tmp 可写。
  Future<void> _saveRevocations(_Mirrors index, {String? checking}) async {
    if (checking == null && index.revoked.isEmpty) {
      await _revoked.delete();
      return;
    }
    await _replace(_revoked, {
      'target': index.target,
      'names': {...index.revoked, ?checking: false},
    });
  }

  Future<List<_Mirrors>> _loadMirrors() async {
    final targets = await _Mirrors.read(_mirrors);
    if (await localType(_revoked.path) == FileSystemEntityType.notFound) return targets;
    final data = jsonDecode(utf8.decode(await readLocalFile(_revoked, 4096))) as Map<String, Object?>;
    final index = targets.where((item) => item.target == data['target']).firstOrNull;
    final names = data['names'] as Map<String, Object?>;
    if (index == null || names.isEmpty || names.length > _Mirrors.maxCopies) throw _invalid;
    for (final entry in names.entries) {
      if (!_filename.hasMatch(entry.key) && !_manual.hasMatch(entry.key)) throw _invalid;
      index.revoke(entry.key, keepPending: entry.value as bool);
    }
    // 未能提交时停止本轮，不能让新绑定覆盖上一轮的撤销记录，也不能提前返回旧认领。
    await _saveMirrors(targets);
    return targets;
  }

  Future<void> _saveMirrors(List<_Mirrors> targets, {File? stage}) async {
    await _replace(stage ?? _mirrors, {
      'version': 2,
      'targets': [for (final index in targets) index.toJson()],
    });
    if (stage != null) return;
    for (final index in targets) {
      if (index.revoked.isEmpty) continue;
      await _revoked.delete();
      index.revoked.clear();
    }
  }

  Future<String?> backupWarningRevision(MangaStorageLocation location) async {
    final target = _targetOf(location);
    if (target == null || location.mode != MangaStorageMode.external) return null;
    try {
      if (await localType(_directory.path) == FileSystemEntityType.notFound) return null;
      await checkLocalDirectory(_directory);
      if (await localType(_intent.path) != FileSystemEntityType.notFound) {
        final staged = await _Mirrors.read(_intent);
        if (staged.first.target == target) return '';
      }
      final targets = await _Mirrors.read(_mirrors);
      final warning = targets.where((item) => item.target == target).firstOrNull?.warningRevision;
      return warning != null && !location.available ? '' : warning;
    } catch (error, stack) {
      campusLog('[MangaBackup] action=read_mirror_warning errorType=${error.runtimeType}\n$stack');
      return '';
    }
  }

  Future<void> acknowledgeWarning(MangaStorageLocation location, String revision) async {
    await checkLocalDirectory(_directory);
    final target = _targetOf(location);
    final targets = await _loadMirrors();
    final index = targets.where((item) => item.target == target).firstOrNull;
    if (!location.available || index == null || index.warningRevision != revision ||
        await localType(_intent.path) != FileSystemEntityType.notFound) {
      throw StateError('外部目录或待核对项已变化');
    }
    index.unconfirmed.clear();
    await _saveMirrors(targets);
  }

  // 暂存清单的首个绑定、首个 unknown 是本次请求。中断可能发生在发布前、后或明确拒写后。
  // 只合并这一个提醒，绝不提升整份快照。先落盘再撤意图，重复恢复也不会认领外部文件。
  Future<void> _recoverIntent(List<_Mirrors> targets) async {
    if (await localType(_intent.path) == FileSystemEntityType.notFound) return;
    final staged = (await _Mirrors.read(_intent)).first;
    final name = staged.unknown.first.name;
    final index = targets.where((item) => item.target == staged.target).firstOrNull ?? _Mirrors(staged.target);
    if (!targets.contains(index)) {
      if (targets.length >= _Mirrors.maxTargets) throw _invalid;
      targets.add(index);
    }
    index.quarantine(name);
    await _saveMirrors(targets);
    await _intent.delete();
  }

  // 先保护本次核对项，防止发现损坏后磁盘已无法写入。核对中断时宁可放弃认领。
  // 删除一旦发出，异常也可能只丢了回执。保留撤销，避免下轮误删用户放回的同名同摘要原件。
  Future<_Match> _checkCopy(_Mirrors index, _Mirror item, {bool prune = false}) async {
    await _saveRevocations(index, checking: item.name);
    _Match? match;
    var deleteStarted = false;
    try {
      match = await _inspectCopy(item, beforeDelete: prune ? () => deleteStarted = true : null);
      return match;
    } finally {
      if ((match == null && !deleteStarted) || (match == _Match.verified && !prune)) {
        await _saveRevocations(index);
      } else {
        final retry = match == _Match.absent && index.pending.contains(item.name);
        index.revoke(item.name, keepPending: retry);
        if (retry) await _saveRevocations(index);
      }
    }
  }

  Future<_Match> _inspectCopy(_Mirror item, {void Function()? beforeDelete}) async {
    final port = externalStorage!;
    final path = ['autobackup', item.name];
    bool matchesSize(MangaExternalEntry entry) {
      if (entry.isDirectory) return false;
      if (entry.size < 0) throw const FileSystemException('无法确认外部备份大小');
      // 清单只接受正长度，截空文件在读取前后都能明确判为损坏。
      return entry.size == item.bytes;
    }

    final file = await port.lookupEntry(path);
    if (file == null) return _Match.absent;
    if (!matchesSize(file)) return _Match.changed;
    final cache = externalCache ?? MangaExternalCache(port, Directory(p.join(_base.path, 'cache', 'ext_bridge')));
    final lease = await cache.acquire(file);
    try {
      if (!await _matches(lease.file, item)) return _Match.changed;
      final latest = await port.lookupEntry(path);
      if (latest == null) return _Match.absent;
      if (!matchesSize(latest)) return _Match.changed;
      if (latest.modifiedMs != file.modifiedMs) {
        throw const FileSystemException('核对期间外部备份已变化');
      }
      if (beforeDelete != null) {
        beforeDelete();
        await port.deleteEntry(path);
      }
      return _Match.verified;
    } finally {
      // 工作副本回收失败不能掩盖外部文件已损坏或已删除的结论。
      try {
        await lease.release();
      } catch (error, stack) {
        campusLog('[MangaBackup] action=release_mirror errorType=${error.runtimeType}\n$stack');
      }
    }
  }

  // 仅在发布清单已经持久化后轮换。优先回报本次手动副本的复验结果。
  Future<MangaBackupMirrorResult?> _rotate(_Mirrors index, bool Function()? keepGoing, {String? manualName}) async {
    // 缩减份数时，清单头部的副本可能已被移走或替换。保留区未逐份复验通过前禁止淘汰。
    for (final retained in index.written.take(index.keep).toList()) {
      if (keepGoing?.call() == false) return null;
      try {
        if (await _checkCopy(index, retained) != _Match.verified) {
          // 明确缺失或被替换，只撤销该项的旧认领，不能据此删除其他文件。
          return retained.name == manualName
              ? MangaBackupMirrorResult.unverified
              : MangaBackupMirrorResult.rotationFailed;
        }
      } catch (error, stack) {
        campusLog('[MangaBackup] action=verify_retained errorType=${error.runtimeType}\n$stack');
        return retained.name == manualName ? MangaBackupMirrorResult.unknown : MangaBackupMirrorResult.rotationFailed;
      }
    }
    MangaBackupMirrorResult? failure;
    for (final old in index.written.skip(index.keep).toList()) {
      if (keepGoing?.call() == false) break;
      try {
        await _checkCopy(index, old, prune: true);
      } catch (error, stack) {
        failure = MangaBackupMirrorResult.rotationFailed;
        campusLog('[MangaBackup] action=prune_mirror errorType=${error.runtimeType}\n$stack');
      }
    }
    return failure;
  }

  // 返回值仅跟踪本次手动导出。补写旧的自动备份不代表本次副本已写入。
  Future<MangaBackupMirrorResult> _mirror({
    _PrivateIndex? committed,
    MangaStorageLocation? location,
    File? manual,
    required int keepCount,
    bool Function()? keepGoing,
    bool holdForDelivery = false,
    ({String name, String target})? delivery,
  }) async {
    final port = externalStorage;
    if (port == null) return MangaBackupMirrorResult.unbound;
    final automatic = committed?.entries.first;
    var result = delivery == null ? MangaBackupMirrorResult.notWritten : MangaBackupMirrorResult.unknown;
    try {
      if (manual == null && committed == null && await localType(_directory.path) == FileSystemEntityType.notFound) {
        return result;
      }
      location ??= await port.currentLocation();
      if (location.mode != MangaStorageMode.external) {
        return delivery == null ? MangaBackupMirrorResult.unbound : result;
      }
      final target = _targetOf(location);
      if (target == null || (!location.available && automatic == null)) return result;
      if (delivery != null && target != delivery.target) return result;
      await _directory.create(recursive: true);
      await checkLocalDirectory(_directory);
      final targets = await _loadMirrors();
      await _recoverIntent(targets);
      final current = targets.where((item) => item.target == target).firstOrNull;
      final privateIndex = committed ?? (delivery == null && manual == null ? await _readIndex() : null);
      final registering = privateIndex?.unregistered.containsValue(target) ?? false;
      if (current == null && manual == null && !registering) return result;
      final index = current ?? _Mirrors(target);
      if (current != null) targets.remove(current);
      targets.insert(0, index);
      // 保留份数是整个工作区的设置。判断旧绑定是否还欠清理也要用本轮的值。
      final keep = keepCount.clamp(1, 10);
      final keepChanged = index.keep != keep;
      for (final item in targets) {
        item.keep = keep;
      }
      if (privateIndex != null) {
        // 私有清单才是待补源的依据，缩小外部保留份数不能截断仍有效的 pending。
        final valid = privateIndex.entries.map((entry) => entry.fileName).toSet();
        for (final item in targets) {
          item.pending.removeWhere((name) => !valid.contains(name));
        }
        if (registering) {
          final pending = index.pending.toSet();
          for (final name in valid) {
            if (privateIndex.unregistered[name] == target &&
                !index.unconfirmed.contains(name) && !index.written.any((copy) => copy.name == name)) {
              pending.add(name);
            }
          }
          index.pending
            ..clear()
            ..addAll(valid.where(pending.contains));
        }
      }
      if (targets.length > _Mirrors.maxTargets) {
        final retired = targets.lastIndexWhere(
          (item) => item != index && item.pending.isEmpty && item.unknown.isEmpty &&
              item.unconfirmed.isEmpty && item.written.length <= item.keep,
        );
        if (retired < 0) throw StateError('外部备份待核对目录已达上限');
        targets.removeAt(retired);
      }
      if (registering && privateIndex != null) {
        // 先登记，再解除私有清单上的待办。中断后按文件名合并，不会重复发布。
        await _saveMirrors(targets);
        final remaining = Map.of(privateIndex.unregistered)..removeWhere((_, value) => value == target);
        await _publish((entries: privateIndex.entries, unregistered: remaining));
        privateIndex.unregistered.removeWhere((_, value) => value == target);
      }
      if (!location.available) return result;
      if (manual == null && index.pending.isEmpty && index.unknown.isEmpty && index.written.length <= index.keep) {
        if (keepChanged) await _saveMirrors(targets);
        return result;
      }

      // 旧版本在调用提供方之前就把意图写入 unknown，同名冲突也可能遗留其中。
      // 仅在原绑定解除这些意图，已有文件由用户保管。自动待补仍须先判空。
      if (index.legacyIntents) {
        index.unknown.clear();
        index.legacyIntents = false;
      }
      // 未收到回执时绝不盲写或按文件名认领。只有确认缺失的自动备份才能继续补写。
      for (final item in index.unknown.toList().reversed) {
        if (keepGoing?.call() == false) return result;
        if (_delivering.containsKey(item.name) || delivery != null && delivery.name != item.name) continue;
        try {
          final match = await _checkCopy(index, item);
          if (match == _Match.verified) {
            index.confirm(item);
            if (delivery != null) result = MangaBackupMirrorResult.written;
          } else if (delivery != null) {
            result = MangaBackupMirrorResult.unverified;
          }
        } catch (error, stack) {
          campusLog('[MangaBackup] action=verify_mirror errorType=${error.runtimeType}\n$stack');
        }
      }

      Future<void> publish(File source, _Mirror item) async {
        final path = ['autobackup', item.name];
        if (index.unconfirmed.contains(item.name)) {
          if (source == manual) result = MangaBackupMirrorResult.unconfirmed;
          return;
        }
        if (index.unknown.any((copy) => copy.name == item.name)) return;
        if (await port.exists(path)) {
          index.pending.remove(item.name);
          return;
        }
        index.written.removeWhere((copy) => copy.name == item.name);
        if (index.written.length + index.unknown.length >= _Mirrors.maxCopies) return;
        // 先撤销旧认领。暂存清单只有在收到成功或普通回执异常后才能成为正式清单。
        await _saveMirrors(targets);
        index.unknown.insert(0, item);
        try {
          await _saveMirrors(targets, stage: _intent);
        } finally {
          // 提升失败时本轮后续保存也不能把这份意图写入可认领区。
          index.unknown.remove(item);
        }

        Future<void> promote() async {
          await _intent.rename(_mirrors.path);
          index.unknown.insert(0, item);
          if (source == manual && holdForDelivery) _delivering[item.name] = target;
        }

        if (source == manual) result = MangaBackupMirrorResult.unknown;
        try {
          await port.writeFile(path, source);
        } catch (error) {
          if (error is MangaExternalWriteUnconfirmed) {
            // 提供方可能留下另名副本。请求名即使同摘要也可能是用户的原件。
            if (source == manual) result = MangaBackupMirrorResult.unconfirmed;
            index.quarantine(item.name);
            await _saveMirrors(targets);
            await _intent.delete();
            return;
          }
          if (error is MangaException && error.code == MangaErrorCode.notPublished) {
            // 尚未发布，不能按摘要认领随后同步的原件。自动备份只保留待补资格，重试前仍须判空。
            if (source == manual) result = MangaBackupMirrorResult.notWritten;
            await _intent.delete();
            return;
          }
          if (error is! MangaException || error.code != MangaErrorCode.conflict) {
            // 回执丢失，保留待核对项。下次须复验大小和摘要。
            await promote();
            rethrow;
          }
          // 判空与发布之间出现同名文件。即使摘要相同，明确拒绝的写入也不能认领。
          index.pending.remove(item.name);
          if (source == manual) result = MangaBackupMirrorResult.notWritten;
          await _intent.delete();
          await _saveMirrors(targets);
          return;
        }
        await promote();
        if (source == manual && holdForDelivery) return;
        index.confirm(item);
        if (source == manual) result = MangaBackupMirrorResult.written;
      }

      if (delivery == null && index.pending.isNotEmpty) {
        final entries = {for (final entry in privateIndex?.entries ?? await list()) entry.fileName: entry};
        final available = manual == null ? index.keep : index.keep - 1;
        index.pending.removeWhere((name) => !entries.containsKey(name));
        for (final name in index.pending.take(available).toList().reversed) {
          if (keepGoing?.call() == false) return result;
          final entry = entries[name]!;
          final file = File(p.join(_directory.path, name));
          final item = (name: name, hash: entry.sha256, bytes: entry.bytes);
          try {
            if (name != automatic?.fileName && !await _matches(file, item)) {
              index.pending.remove(name);
              continue;
            }
            await publish(file, item);
          } catch (error, stack) {
            // 仍有意图时停止本轮，下一次发布前须先隔离，不能覆盖中断证据。
            if (await localType(_intent.path) != FileSystemEntityType.notFound) rethrow;
            // 单份备份暂不可读或写入未确认，不影响本轮其他文件。
            campusLog('[MangaBackup] action=publish_pending errorType=${error.runtimeType}\n$stack');
          }
        }
      }
      if (manual != null) {
        final name = p.basename(manual.path);
        if (!_manual.hasMatch(name)) throw _invalid;
        final bytes = await checkLocalFile(manual, const BackupLimits().maxCompressedBytes);
        await publish(manual, (
          name: name,
          hash: (await sha256.bind(manual.openRead(0, bytes)).first).toString(),
          bytes: bytes,
        ));
      }
      // 只在保存正式清单时判定登记失败，保留更具体的复验或轮换结果。
      Future<void> saveResults() async {
        try {
          await _saveMirrors(targets);
        } catch (_) {
          if (result == MangaBackupMirrorResult.written) result = MangaBackupMirrorResult.indexFailed;
          rethrow;
        }
      }

      // 最后一份写入意图已包含此前的补写进度，等系统交付完成后再核对和轮换。
      if (holdForDelivery && result == MangaBackupMirrorResult.unknown) return result;
      await saveResults();
      if (index.written.length > index.keep) {
        final failure = await _rotate(
          index,
          keepGoing,
          manualName: delivery?.name ?? (manual == null ? null : p.basename(manual.path)),
        );
        if (failure != null && result == MangaBackupMirrorResult.written) result = failure;
        await saveResults();
      }
    } catch (error, stack) {
      campusLog('[MangaBackup] action=mirror errorType=${error.runtimeType}\n$stack');
    }
    return result;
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
    final index = await _readIndex();
    final target = _find(index.entries, fileName);
    await _publish((entries: index.entries.where((entry) => entry != target).toList(), unregistered: index.unregistered));
    try {
      await _remove(target);
    } catch (_) {
      await _publish(index);
      rethrow;
    }
  }
}
