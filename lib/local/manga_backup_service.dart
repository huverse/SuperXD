// 依 Mihon e4329370 (Apache-2.0) 的备份语义独立实现。
// 工作区持有独占队列。预检和确认之间不持有锁，也不保留选择器路径。
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';
import 'package:superxd/local/manga_backup_merge.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_tachibk_codec.dart';

final class MangaBackupService {
  MangaBackupService(
    this._db,
    this._directory,
    this._cache, {
    this.afterReplace,
  });

  final MangaDatabase _db;
  final Directory _directory;
  final Directory _cache;
  final Future<void> Function()? afterReplace;
  void Function()? beforeRestore;
  static const _codec = MangaTachibkCodec();
  static const _uuid = Uuid();
  File get _main => File(_db.dbPath);
  File get _bak => File('${_main.path}.bak');
  Directory get _shadow => Directory(p.join(_directory.path, 'shadow'));
  int _generation = 0;
  ({MangaBackupPlan plan, File file})? _staged;

  void invalidate() => _generation++;

  Future<void> close() async {
    final staged = _staged;
    if (staged != null) await discardBackup(staged.plan);
  }

  Future<void> discardBackup(MangaBackupPlan plan) async {
    final staged = _staged;
    if (staged == null || !identical(staged.plan, plan)) return;
    await _remove(staged.file);
    _staged = null;
  }

  Future<String> _revision() async {
    // RDB 对无 FROM 的部分 PRAGMA 不返回结果集，使用等价的 SQLite 表值函数。
    final result = await _db.raw.rawQuery(
      campusIsOhos
          ? 'SELECT * FROM pragma_data_version'
          : 'PRAGMA data_version',
    );
    return result.single.values.single.toString();
  }

  /// 侧车绑定实际校验过的标准包，不占用待确认的预检副本。
  Future<String> verifiedDigest(File file) async {
    await checkMangaSelection(file);
    await checkLocalFile(file, _codec.limits.maxExpandedBytes);
    final digest = _DigestSink();
    await _codec.inspect(digest.read(file));
    return digest.value;
  }

  Future<MangaBackupPlan> inspectBackup(
    File file, {
    String? expectedSha256,
  }) async {
    await close();
    final handle = _uuid.v4();
    final copy = File(p.join(_cache.path, 'import_$handle.tachibk'));
    await _cache.create(recursive: true);
    campusLog('[MangaBackup] action=inspect');
    try {
      await checkMangaSelection(file);
      if (await localType(file.path) != FileSystemEntityType.file) {
        throw const FormatException('备份文件无效');
      }
      // 裸 Protobuf 可比压缩包大。复制也要限量，不能只相信选择器报出的长度。
      var bytes = 0;
      await _write(
        copy,
        file.openRead().map((chunk) {
          bytes += chunk.length;
          if (bytes > _codec.limits.maxExpandedBytes) {
            throw const FormatException('备份超过限额');
          }
          return chunk;
        }),
      );
      if (bytes == 0) throw const FormatException('备份文件为空');
      final digest = _DigestSink();
      final report = await _codec.inspect(digest.read(copy));
      if (expectedSha256 != null && expectedSha256 != digest.value) {
        throw const FormatException('私有备份校验失败');
      }
      final revision = await _revision();
      final preview = _DigestSink();
      final conflicts = await MangaBackupMerge(_db.raw)
          .plan(preview.read(copy), _codec);
      if (preview.value != digest.value) throw StateError('备份内容有变化，请重新预检');
      final plan = MangaBackupPlan(
        report: report,
        plan: (
          input: (opaqueHandle: handle, sha256: digest.value),
          revision: revision,
          generation: _generation,
          estimatedBytes: await _main.length() + report.expandedBytes,
          records: report.mangaCount + report.chapterCount,
          missingSources: report.sourceIds
              .where((source) => !source.isLocal)
              .length,
          conflicts: conflicts,
          conversions: report.metadata.backupCategories
              .where((c) => c.idInFile != 0 && c.name.trim().isNotEmpty)
              .map((c) => c.name)
              .toSet()
              .length,
        ),
      );
      _staged = (plan: plan, file: copy);
      campusLog(
        '[MangaBackup] action=planned records=${plan.plan.records} conflicts=$conflicts',
      );
      return plan;
    } catch (_) {
      await _remove(copy);
      rethrow;
    }
  }

  Future<MangaRestoreSummary> restoreBackup(
    MangaBackupPlan plan, {
    MangaSidecarPayload? sidecar,
    bool preferRemote = false,
  }) async {
    final staged = _staged;
    if (staged == null || !identical(staged.plan, plan)) {
      throw StateError('预检已失效');
    }
    try {
      if (_generation != plan.plan.generation ||
          await localType(staged.file.path) != FileSystemEntityType.file ||
          (await sha256.bind(staged.file.openRead()).first).toString() !=
              plan.plan.input.sha256 ||
          await _revision() != plan.plan.revision) {
        throw StateError('备份或本机书库有变化，请重新预检');
      }
      beforeRestore?.call();
      invalidate();
      campusLog('[MangaBackup] action=restore');
      await _db.checkpoint();
      try {
        await _db.close();
        final result = await _mergeAndReplace(plan, staged.file, sidecar, preferRemote);
        campusLog('[MangaBackup] action=restored books=${result.mangaCount}');
        return result;
      } catch (error, stack) {
        campusLog(
          '[MangaBackup] action=rollback errorType=${error.runtimeType}\n$stack',
        );
        await _db.close();
        await recover();
        await _db.open(mustExist: true);
        rethrow;
      }
    } finally {
      await discardBackup(plan);
    }
  }

  Future<MangaRestoreSummary> _mergeAndReplace(
    MangaBackupPlan plan,
    File input,
    MangaSidecarPayload? sidecar,
    bool preferRemote,
  ) async {
    if (await _bak.exists()) throw StateError('书库待回滚');
    await _shadow.create();
    if (await FileSystemEntity.isLink(_shadow.path)) throw StateError('影子目录无效');
    // 鸿蒙 worker 用文件名索引连接，不能仅换目录。
    final copy = File(p.join(_shadow.path, 'manga_shadow_${_uuid.v4()}.db'));
    // 从本机整库复制，只合并标准书库与侧车白名单，保留签名水位、待办、选线修订和封面中继授权。
    await _main.copy(copy.path);
    // 鸿蒙 RDB 自管日志。关闭后如仍有 WAL，须与数据库文件作为一组搬移。
    await _copySideFiles(_main, copy);
    final shadow = MangaDatabase(copy.path);
    late final MangaRestoreSummary summary;
    await shadow.open(mustExist: true);
    try {
      summary = await shadow.raw.transaction((tx) async {
        final digest = _DigestSink();
        final result = await MangaBackupMerge(tx, preferRemote: preferRemote)
            .restore(digest.read(input), _codec, plan.report);
        if (digest.value != plan.plan.input.sha256) {
          throw StateError('备份内容有变化，请重新预检');
        }
        // 同步的标准包与增强数据必须同时通过影子库校验，任一步失败均不替换主库。
        if (sidecar != null) await MangaM6Database.mergeSidecar(tx, sidecar);
        await _verify(tx);
        return result;
      });
      await shadow.checkpoint();
    } finally {
      await shadow.close();
    }

    // .bak 是切换中的持久标记。旧 WAL 先备好，直到新库重开验证成功才提交。
    await _removeOldSideFiles();
    await _copySideFiles(_main, _bak);
    await _main.rename(_bak.path);
    await _clearSideFiles();
    await copy.rename(_main.path);
    for (final suffix in _persistent) {
      final side = File('${copy.path}$suffix');
      if (await side.exists()) await side.rename('${_main.path}$suffix');
    }
    await afterReplace?.call();
    await _db.open(mustExist: true);
    await _verify(_db.raw);
    await _cleanShadow();
    await discardBackup(plan);
    await _bak.delete();
    await _cleanOldSideFiles();
    return summary;
  }

  Future<void> _verify(DatabaseExecutor db) async {
    final rows = await db.rawQuery(
      campusIsOhos
          ? 'SELECT * FROM pragma_integrity_check'
          : 'PRAGMA integrity_check',
    );
    if (rows.length != 1 || rows.single.values.single != 'ok') {
      throw StateError('漫画书库校验失败');
    }
  }

  /// 在主库打开之前执行，回滚中断后仍可再次恢复。
  Future<void> recover() async {
    for (final path in [
      _main.path,
      _bak.path,
      for (final suffix in _sideFiles) '${_main.path}$suffix',
      for (final suffix in _persistent) '${_bak.path}$suffix',
    ]) {
      if (await FileSystemEntity.isLink(path)) {
        throw const FileSystemException('漫画数据库路径无效');
      }
    }
    if (await _bak.exists()) {
      await _clearSideFiles();
      await _copySideFiles(_bak, _main);
      await _bak.rename(_main.path);
    }
    await _cleanOldSideFiles();
    await _cleanShadow();
  }

  // 鸿蒙 RDB 还可能伴有双写恢复文件。共享内存索引始终由新连接重建。
  static const _persistent = ['-wal', '-dwr', '-compare'];
  static const _sideFiles = [..._persistent, '-shm', '-journal'];

  Future<void> _copySideFiles(File from, File to) async {
    for (final suffix in _persistent) {
      final side = File('${from.path}$suffix');
      if (await side.exists()) await side.copy('${to.path}$suffix');
    }
  }

  Future<void> _removeOldSideFiles() async {
    for (final suffix in _persistent) {
      await _remove(File('${_bak.path}$suffix'));
    }
  }

  Future<void> _cleanOldSideFiles() async {
    // .bak 删除已提交。清理的失败不改变恢复结果，下次开库时继续清理。
    try {
      await _removeOldSideFiles();
    } catch (error, stack) {
      campusLog(
        '[MangaBackup] action=cleanSideFiles errorType=${error.runtimeType}\n$stack',
      );
    }
  }

  Future<void> _clearSideFiles() async {
    for (final suffix in _sideFiles) {
      await _remove(File('${_main.path}$suffix'));
    }
  }

  Future<void> _cleanShadow() async {
    if (await _shadow.exists()) await _shadow.delete(recursive: true);
  }

  Future<void> _remove(File file) async {
    if (await file.exists()) await file.delete();
  }

  Future<void> _write(File file, Stream<List<int>> bytes) async {
    final sink = await file.open(mode: FileMode.write);
    try {
      await for (final chunk in bytes) {
        await sink.writeFrom(chunk);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  Future<File> exportBackup(MangaExportOptions options) async {
    await _cache.create(recursive: true);
    final output = File(p.join(_cache.path, 'manga_${_uuid.v4()}.tachibk'));
    await exportVerified(output, options);
    return output;
  }

  /// 手动与自动导出共用串行书库快照，逐本编码，复读时同时校验摘要和条数。
  Future<({String sha256, int mangaCount, int chapterCount})> exportVerified(
    File output,
    MangaExportOptions options, {
    void Function()? checkActive,
    Future<void> Function(File)? beforeVerify,
  }) async {
    campusLog('[MangaBackup] action=export');
    checkActive?.call();
    await output.create(exclusive: true);
    try {
      final revision = await _revision();
      final merge = MangaBackupMerge(_db.raw);
      final metadata = await merge.exportMetadata(
        options,
        checkActive: checkActive,
      );
      checkActive?.call();
      var books = 0;
      var chapters = 0;
      final stream = merge.exportManga(options, checkActive: checkActive).map((
        book,
      ) {
        checkActive?.call();
        books++;
        chapters += book.chapters.length;
        return book;
      });
      final original = _DigestSink();
      final encoded = _codec.encodeStream(stream, metadata: metadata);
      await _write(output, original.collect(encoded, checkActive));
      checkActive?.call();
      await beforeVerify?.call(output);
      final digest = _DigestSink();
      final report = await _codec.inspect(
        digest.collect(output.openRead(), checkActive),
      );
      if (!report.isGzip ||
          digest.value != original.value ||
          report.mangaCount != books ||
          report.chapterCount != chapters ||
          await _revision() != revision) {
        throw StateError('备份校验失败');
      }
      campusLog(
        '[MangaBackup] action=exported books=$books chapters=$chapters',
      );
      return (sha256: digest.value, mangaCount: books, chapterCount: chapters);
    } catch (_) {
      await _remove(output);
      rethrow;
    }
  }
}

/// 校验编解码器实际收到的字节，不能只比较读前的文件状态。
final class _DigestSink implements Sink<Digest> {
  late final String value;

  Stream<List<int>> read(File file) => collect(file.openRead(), null);

  Stream<List<int>> collect(
    Stream<List<int>> input,
    void Function()? checkActive,
  ) async* {
    final hash = sha256.startChunkedConversion(this);
    await for (final chunk in input) {
      checkActive?.call();
      hash.add(chunk);
      yield chunk;
    }
    hash.close();
  }

  @override
  void add(Digest data) => value = data.toString();

  @override
  void close() {}
}
