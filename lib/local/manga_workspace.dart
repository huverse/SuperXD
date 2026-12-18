import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/local/manga_backup_service.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_local_source.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_reader_codec.dart';

// 百宝箱只在前台打开。独占从恢复上次中断的替换开始，到关闭或清除完成才结束。
final _activeDatabases = <String>{};

Future<MangaWorkspacePort> openLocalMangaWorkspace(
  Directory baseDirectory, {
  Directory? cacheDirectory,
}) async {
  final base = Directory(p.normalize(baseDirectory.absolute.path));
  // sqflite_ohos 的 customDir 相对 RDB 根解析。文件复制、回滚与清除必须用物理路径。
  final storage = campusIsOhos ? Directory(p.join(await getDatabasesPath(), 'toolbox', 'manga')) : base;
  if (!_activeDatabases.add(storage.path)) {
    throw StateError('漫画工作区已打开');
  }
  try {
    await _prepareDirectory(base);
    if (storage.path != base.path) await _prepareDirectory(storage);
    await _prepareDirectory(Directory(p.join(base.path, 'local')));
    await _prepareDirectory(Directory(p.join(base.path, 'local_import')), reset: true);
    await _prepareDirectory(Directory(p.join(base.path, 'covers')));
    final dbPath = p.join(storage.path, 'manga.db');
    // 仅回收本工作区的临时副本和页面租约，保留同一缓存目录下的其他导出。
    final key = sha256.convert(utf8.encode(storage.path));
    final cache = Directory(p.join(cacheDirectory?.path ?? base.path, 'manga_temp_$key'));
    final db = MangaDatabase(dbPath, baseDirectory: base.path);
    final backup = MangaBackupService(db, storage, cache);
    final source = MangaLocalSource(baseDirectory: base, cacheDirectory: cache, database: db);
    await backup.recover();
    await _prepareDirectory(cache, reset: true);
    final workspace = _LocalWorkspace(base, storage, cache, db, backup, source);
    try {
      await db.open();
    } on DatabaseException catch (error, stack) {
      // 百宝箱清除数据前也会先取服务。仅当 SQLite 确认文件损坏时保留关闭和清除能力，
      // 不删库重建，读写均返回原错。鸿蒙把同类错误映射成无编号的固定消息。
      final code = (error.getResultCode() ?? 0) & 0xff;
      if (code != 11 &&
          code != 26 &&
          !(campusIsOhos && error.toString().startsWith('DatabaseException(file is not a database)'))) {
        rethrow;
      }
      workspace._corruption = (error, stack);
    }
    return workspace;
  } catch (_) {
    _activeDatabases.remove(storage.path);
    rethrow;
  }
}

Future<void> _prepareDirectory(Directory directory, {bool reset = false}) async {
  if (await FileSystemEntity.isLink(directory.path)) {
    throw const FileSystemException('漫画目录不能是符号链接');
  }
  if (reset && await directory.exists()) await directory.delete(recursive: true);
  await directory.create(recursive: true);
}

final class _LocalWorkspace implements MangaWorkspacePort {
  _LocalWorkspace(this._base, this._storage, this._cache, this._db, this._backup, this._source);

  final Directory _base;
  final Directory _storage;
  final Directory _cache;
  final MangaDatabase _db;
  final MangaBackupService _backup;
  final MangaLocalSource _source;
  late final _codec = MangaReaderCodec(_cache);
  // 物理页清单仅附着于本次会话，工作区不延长其寿命。重开章节时重新核对本机清单。
  final _pages = Expando<List<MangaLocalPage>>();
  final _sessions = <int, WeakReference<MangaReaderChapterSession>>{};
  final _opening = <Completer<void>, Completer<void>>{};
  Future<void> _tail = Future.value();
  Future<void>? _closing;
  Future<void>? _clearing;
  (DatabaseException, StackTrace)? _corruption;

  // 影子恢复会关闭并替换主库，查询也需要排队。单次失败只传回该调用者。
  Future<T> _run<T>(Future<T> Function() action, {bool write = false}) async {
    if (_closing != null) throw StateError('漫画工作区已关闭');
    if (_corruption case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    try {
      await previous;
      if (write) _backup.invalidate();
      return await action();
    } finally {
      done.complete();
    }
  }

  Future<T> _write<T>(Future<T> Function() action) => _run(action, write: true);

  @override
  Future<MangaReaderPreferences> readerPreferences() => _run(_db.readerPreferences);

  @override
  Future<void> saveReaderPreferences(MangaReaderPreferences preferences) =>
      _write(() => _db.saveReaderPreferences(preferences));

  @override
  Future<MangaBookReaderSettings> bookReaderSettings(int mangaId) => _run(() => _db.bookReaderSettings(mangaId));

  @override
  Future<void> saveBookReaderSettings(int mangaId, MangaBookReaderSettings settings) =>
      _write(() => _db.saveBookReaderSettings(mangaId, settings));

  @override
  Future<MangaWriteOutcome> commitReadingProgress(MangaReaderProgressCommit commit) {
    if (commit.incognito) return Future.value(MangaWriteOutcome.applied);
    return _write(() async {
      final pages = await _sessionPages(commit.chapterId);
      final anchor = commit.anchor;
      if (pages.first.revision != anchor.revision || anchor.pageIndex < 0 || anchor.pageIndex >= pages.length) {
        return MangaWriteOutcome.rejected;
      }
      return _db.commitReadingProgress(commit);
    });
  }

  Future<List<MangaLocalPage>> _listPages(MangaReaderLocation location, MangaRequest? request) =>
      _source.readerPages(
        location.mangaUrl,
        location.chapterUrl,
        firstPageName: location.firstPageName,
        request: request,
      );

  void _invalidateSessions() {
    _sessions.clear();
    for (final cancel in _opening.keys) {
      if (!cancel.isCompleted) cancel.complete();
    }
  }

  // 外部信号可能跨章节共用，不让已经结束的开章任务随信号常驻。
  static void _forwardCancel(Future<void> cancel, WeakReference<Completer<void>> signal) {
    void stop(Object? _) {
      final current = signal.target;
      if (current != null && !current.isCompleted) current.complete();
    }
    unawaited(cancel.then<void>(stop, onError: stop));
  }

  @override
  Future<MangaReaderChapterSession> openChapter(
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(sort: MangaChapterSort.number),
    Future<void>? cancel,
  }) async {
    // 相邻章 EPUB 的枚举和 XML 提取可能较慢，数据库只排队查位置和生成会话。
    // 在这两步之间重扫、恢复或关库时让旧清单失效，晚到的结果不能进入新会话。
    final signal = Completer<void>();
    if (cancel != null) _forwardCancel(cancel, WeakReference(signal));
    final done = Completer<void>();
    final request = mangaLocalRequest(MangaPurpose.read, cancel: signal.future);
    void checkActive() {
      if (_closing != null || signal.isCompleted) throw const MangaNativeException(MangaNativeStatus.cancelled);
      if (request.remaining == Duration.zero) throw TimeoutException('漫画开章超时');
    }
    final location = await _run(() async {
      checkActive();
      final current = await _db.readerLocation(chapterId);
      _opening[signal] = done;
      return current;
    });
    try {
      checkActive();
      final pages = await _listPages(location, request);
      checkActive();
      final descriptors = List<MangaReaderPageDescriptor>.unmodifiable([
        for (final (index, page) in pages.indexed) MangaReaderPageDescriptor(pageIndex: index, name: page.name),
      ]);
      return await _run(() async {
        checkActive();
        final session = await _db.openChapter(
          chapterId,
          filter: filter,
          revision: pages.first.revision,
          pages: descriptors,
        );
        checkActive();
        _pages[session] = pages;
        _sessions.remove(chapterId);
        _sessions[chapterId] = WeakReference(session);
        if (_sessions.length > 3) _sessions.remove(_sessions.keys.first);
        return session;
      });
    } finally {
      _opening.remove(signal);
      done.complete();
    }
  }

  List<MangaLocalPage>? _cachedPages(int chapterId, {int? mangaId}) {
    final reference = _sessions.remove(chapterId);
    final session = reference?.target;
    if (session == null) return null;
    _sessions[chapterId] = reference!;
    if (mangaId != null && session.chapter.mangaId != mangaId) throw StateError('章节不属于这本漫画');
    return _pages[session];
  }

  Future<List<MangaLocalPage>> _sessionPages(int chapterId, {int? mangaId, MangaRequest? request}) async {
    final cached = _cachedPages(chapterId, mangaId: mangaId);
    if (cached != null) return cached;
    final location = await _db.readerLocation(chapterId);
    if (mangaId != null && location.mangaId != mangaId) throw StateError('章节不属于这本漫画');
    return _listPages(location, request);
  }

  @override
  Future<MangaReaderPageHandle> openReaderPage(int chapterId, int pageIndex, MangaRequest request) async {
    final pages = await _run(() => _sessionPages(chapterId, request: request));
    return _codec.open(pages[pageIndex], request);
  }

  @override
  Future<void> setCoverFromPage(int mangaId, int chapterId, int pageIndex) => _write(() async {
    final request = mangaLocalRequest(MangaPurpose.read);
    final pages = await _sessionPages(chapterId, mangaId: mangaId, request: request);
    await _codec.withPageFile(pages[pageIndex], request, (file, _, _) => _source.setCover(mangaId, file));
  });

  @override
  Future<File> stageReaderPageForExport(int chapterId, int pageIndex) => _run(() async {
    final request = mangaLocalRequest(MangaPurpose.read);
    final pages = await _sessionPages(chapterId, request: request);
    File? staged;
    try {
      return await _codec.withPageFile(pages[pageIndex], request, (file, extension, probe) async {
        if (!const {'jpg', 'png', 'webp'}.contains(extension)) {
          throw const FormatException('只支持保存 JPG、PNG 和 WebP 图片');
        }
        // iOS 原生发布时会把 WebP 整图转码为 JPEG。
        if (campusIsIos && extension == 'webp' && probe.giant) {
          throw const FormatException('此 WebP 图片过大，无法安全保存');
        }
        final size = await checkLocalFile(file, const MangaArchiveLimits().maxEntryBytes);
        await checkLocalDirectory(_cache);
        final copy = File(p.join(_cache.path, 'page_${request.requestId}.$extension'));
        await copy.create(exclusive: true);
        staged = copy;
        await file.openRead(0, size).pipe(copy.openWrite());
        if (await copy.length() != size || await file.length() != size) {
          throw const FileSystemException('保存时漫画页已变化');
        }
        return copy;
      });
    } catch (_) {
      try {
        await staged?.delete();
      } catch (error, stack) {
        campusLog('[MangaReader] action=cleanup_export errorType=${error.runtimeType}\n$stack');
      }
      rethrow;
    }
  });

  @override
  Future<MangaLibraryPreferences> preferences() => _run(_db.preferences);

  @override
  Future<void> savePreferences(MangaLibraryPreferences preferences) =>
      _write(() => _db.savePreferences(preferences));

  @override
  Future<List<MangaLibraryEntry>> library({
    MangaLibraryPreferences preferences = const MangaLibraryPreferences(),
    String query = '',
    bool favorite = true,
    int? categoryId,
    int offset = 0,
    int limit = 100,
  }) => _run(
    () => _db.library(
      preferences: preferences,
      query: query,
      favorite: favorite,
      categoryId: categoryId,
      offset: offset,
      limit: limit,
    ),
  );

  @override
  Future<MangaRecord?> manga(int mangaId) => _run(() => _db.manga(mangaId));

  @override
  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    int offset = 0,
    int limit = 100,
  }) => _run(() => _db.chapters(mangaId, filter: filter, offset: offset, limit: limit));

  @override
  Future<void> setFavorite(Set<int> mangaIds, bool favorite) {
    final ids = Set.of(mangaIds);
    return _write(() => _db.setFavorite(ids, favorite));
  }

  @override
  Future<void> setNotes(int mangaId, String notes) => _write(() => _db.setNotes(mangaId, notes));

  @override
  Future<void> setCover(int mangaId, File? file) => _write(() => _source.setCover(mangaId, file));

  @override
  Future<void> setExcludedScanlators(int mangaId, Set<String> scanlators) {
    final groups = Set.of(scanlators);
    return _write(() => _db.setExcludedScanlators(mangaId, groups));
  }

  @override
  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark}) =>
      _write(() => _db.setChapter(chapterId, read: read, bookmark: bookmark));

  @override
  Future<void> markPreviousRead(int chapterId) => _write(() => _db.markPreviousRead(chapterId));

  @override
  Future<void> markAllRead(Set<int> mangaIds, bool read) {
    final ids = Set.of(mangaIds);
    return _write(() => _db.markAllRead(ids, read));
  }

  @override
  Future<List<MangaCategory>> categories() => _run(_db.categories);

  @override
  Future<int> createCategory(String name) => _write(() => _db.createCategory(name));

  @override
  Future<void> renameCategory(int id, String name) => _write(() => _db.renameCategory(id, name));

  @override
  Future<void> moveCategory(int id, int delta) => _write(() => _db.moveCategory(id, delta));

  @override
  Future<void> deleteCategory(int id) => _write(() => _db.deleteCategory(id));

  @override
  Future<void> assignCategories(Set<int> mangaIds, {Set<int> add = const {}, Set<int> remove = const {}}) {
    final ids = Set.of(mangaIds), added = Set.of(add), removed = Set.of(remove);
    return _write(() => _db.assignCategories(ids, add: added, remove: removed));
  }

  @override
  Future<List<MangaHistoryRecord>> history({String query = '', int offset = 0, int limit = 100}) =>
      _run(() => _db.history(query: query, offset: offset, limit: limit));

  @override
  Future<void> resetHistory({int? chapterId, int? mangaId}) =>
      _write(() => _db.resetHistory(chapterId: chapterId, mangaId: mangaId));

  @override
  Future<void> clearHistory() => _write(_db.clearHistory);

  @override
  Future<MangaImportResult> scanLocal() => _write(() {
    _invalidateSessions();
    return _source.scanLocal();
  });

  @override
  Future<MangaImportResult> importArchive(File file, {required String title, required String fileName}) =>
      _write(() => _source.importArchive(file, title: title, fileName: fileName));

  @override
  Future<MangaImportResult> importImages(
    List<File> files, {
    required String title,
    required String chapterName,
  }) {
    final images = List.of(files);
    return _write(() => _source.importImages(images, title: title, chapterName: chapterName));
  }

  @override
  Future<MangaBackupPlan> inspectBackup(File file) => _run(() => _backup.inspectBackup(file));

  @override
  Future<MangaRestoreSummary> restoreBackup(MangaBackupPlan plan) => _run(() {
    _invalidateSessions();
    return _backup.restoreBackup(plan);
  });

  @override
  Future<void> discardBackup(MangaBackupPlan plan) => _run(() => _backup.discardBackup(plan));

  @override
  Future<List<MangaBackupReviewItem>> reviewItems({int offset = 0, int limit = 100}) =>
      _run(() => _db.reviewItems(offset: offset, limit: limit));

  @override
  Future<void> clearReviewItems({int? id}) => _write(() => _db.clearReviewItems(id: id));

  @override
  Future<File> exportBackup(MangaExportOptions options) => _run(() => _backup.exportBackup(options));

  @override
  Future<void> close() => _closing ??= _shutdown(clear: false);

  @override
  Future<void> clearData() {
    if (_closing != null && _clearing == null) {
      return Future.error(StateError('漫画工作区已关闭'));
    }
    return _clearing ??= _closing = _shutdown(clear: true);
  }

  Future<void> _shutdown({required bool clear}) async {
    await _tail;
    try {
      _invalidateSessions();
      await Future.wait([
        _codec.close(),
        _backup.close(),
        _db.close(),
        for (final done in _opening.values) done.future,
      ]);
      if (await _cache.exists()) await _cache.delete(recursive: true);
      final stage = Directory(p.join(_base.path, 'local_import'));
      if (await stage.exists()) await stage.delete(recursive: true);
      if (clear) {
        if (_corruption != null) await databaseFactory.deleteDatabase(_db.dbPath);
        if (_storage.path != _base.path) await _storage.delete(recursive: true);
        await _base.delete(recursive: true);
      }
    } finally {
      _activeDatabases.remove(_storage.path);
    }
  }
}
