// 对照 Mihon e4329370（Apache-2.0）LocalSource 的书目、章节身份和元数据优先级独立实现。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_chapter_recognition.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_external_cache.dart';
import 'package:superxd/local/manga_local_cover.dart';
import 'package:superxd/local/manga_local_epub.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_local_metadata.dart';
import 'package:superxd/local/manga_local_store.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_rows.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

part 'package:superxd/local/manga_external_local.dart';

String _name(FileSystemEntity entry) => p.basename(entry.path);

/// 物理位置只留在工作区。归档条目按版本和索引寻址，页名仅供展示。
final class MangaLocalPage {
  const MangaLocalPage({
    required File this._file,
    required this.name,
    required this.revision,
    this.entryId,
    this.release,
    this.descramble,
  }) : resolve = null;

  /// 在线页与外部图片目录只保存解析器。每个开页任务独占一份文件租约，关闭时归还。
  const MangaLocalPage.deferred({required this.name, required this.revision, required this.resolve, this.descramble})
    : _file = null,
      entryId = null,
      release = null;

  final Future<MangaLocalPage> Function(MangaRequest request)? resolve;
  final Future<void> Function()? release;
  final File? _file;
  File get file => _file ?? (throw StateError('漫画页尚未解析'));
  final String name;
  final String revision;
  final String? entryId;
  final MangaImageDescrambleSpec? descramble;

  /// 缓存清单后目录或文件仍可能被换成链接。开页与导出前分别复核。
  Future<void> check() async {
    await checkMangaSelection(file);
    await checkLocalFile(file, entryId == null ? const MangaArchiveLimits().maxEntryBytes : mangaLocalImportLimit);
  }
}

/// 每次至多保留一本的章节描述和每章前十个页名。归档路径只由本机枚举或私有暂存产生。
final class MangaLocalSource {
  MangaLocalSource({
    required Directory baseDirectory,
    required Directory cacheDirectory,
    required MangaDatabase database,
    MangaExternalStoragePort? externalStorage,
    MangaExternalCache? externalCache,
  }) : _external = externalStorage == null
           ? null
           : _ExternalLocal(
               externalStorage,
               externalCache ??
                   MangaExternalCache(externalStorage, Directory(p.join(baseDirectory.path, 'cache', 'ext_bridge'))),
             ),
       _local = Directory(p.join(baseDirectory.path, 'local')),
       _cache = cacheDirectory,
       _database = database,
       _covers = MangaLocalCover(baseDirectory, database);

  final _ExternalLocal? _external;
  final Directory _local;
  final Directory _cache;
  final MangaDatabase _database;
  final MangaLocalCover _covers;

  Future<void> setCover(int mangaId, File? file) => _covers.setCover(mangaId, file);

  Future<void> _checkRoot() async {
    await checkLocalDirectory(_local.parent);
    await checkLocalDirectory(_local);
  }

  /// 备份 URL 不受信任。仅接受本地源的「书名/章节」身份，重新枚举有序页。
  Future<List<MangaLocalPage>> readerPages(
    String mangaUrl,
    String chapterUrl, {
    MangaRequest? request,
    String? firstPageName,
    void Function(Future<void> Function())? retainArchive,
  }) async {
    checkLocalName(mangaUrl);
    if (!chapterUrl.startsWith('$mangaUrl/')) throw const FormatException('章节不属于当前漫画');
    final name = chapterUrl.substring(mangaUrl.length + 1);
    checkLocalName(name);
    await _checkRoot();
    final external = _external;
    final location = await external?.storage.currentLocation();
    final bound = location?.mode == MangaStorageMode.external;
    var pages = <MangaLocalPage>[];
    if (bound && location!.available) {
      pages = await external!.readerPages(
        mangaUrl, name, _cache, request ?? mangaLocalRequest(MangaPurpose.read), location.bindingId, retainArchive,
      );
    }
    final fromPrivate = pages.isEmpty;
    if (fromPrivate) {
      try {
        pages = await _privatePages(mangaUrl, name, chapterUrl, request);
      } on FileSystemException {
        if (bound && !location!.available) throw _externalUnavailable;
        rethrow;
      }
    }
    if (pages.isEmpty) throw const FormatException('未找到支持的漫画页');
    // 扫描封面时最多跳过前五个冒充图片的条目。沿用已记录的首页，不为开章再次提取封面。
    if (fromPrivate && firstPageName != null) {
      final start = pages.indexWhere((page) => page.name == firstPageName);
      if (start > 0 && start <= _coverAttempts) pages.removeRange(0, start);
    }
    return List.unmodifiable(pages);
  }

  Future<List<MangaLocalPage>> _privatePages(
    String mangaUrl, String name, String chapterUrl, MangaRequest? request,
  ) async {
    final book = Directory(p.join(_local.path, mangaUrl));
    await checkLocalDirectory(book);
    final path = p.join(book.path, name);
    final type = await localType(path);
    final pages = <MangaLocalPage>[];
    if (type == FileSystemEntityType.directory) {
      final directory = Directory(path);
      final modified = (await directory.stat()).modified.toUtc().microsecondsSinceEpoch;
      final files = (await _Scan(
        _cache,
      )._entries(directory, request: request)).whereType<File>().where((file) => isLocalImage(file.path));
      final revision = sha256.convert(utf8.encode('$chapterUrl\x00$modified')).toString();
      for (final file in files) {
        pages.add(MangaLocalPage(file: file, name: _name(file), revision: revision));
      }
    } else if (type == FileSystemEntityType.file && isLocalArchive(name)) {
      final file = File(path);
      final archive = await openMangaLocalArchive(file, name, _cache, request ?? mangaLocalRequest(MangaPurpose.read));
      for (final item in archive.pages) {
        pages.add(
          MangaLocalPage(file: file, name: item.displayName, revision: archive.revision, entryId: item.entryId),
        );
      }
    } else {
      throw const FileSystemException('未找到本地章节');
    }
    return pages;
  }

  Future<MangaImportResult> scanLocal() async {
    campusLog('[MangaLocal] action=scan');
    await _checkRoot();
    var books = 0;
    var chapters = 0;
    var skipped = 0;
    Future<void> scanBook(Directory directory, {_ExternalLocal? external}) async {
      final scan = _Scan(_cache);
      final _Book book;
      try {
        checkLocalName(_name(directory));
        book = await scan.book(directory, external: external);
      } on Exception catch (error, stack) {
        scan.skip(error, stack);
        skipped += scan.skipped;
        return;
      }
      if (book.chapters.isNotEmpty) {
        await _save(book, imported: false);
        books++;
        chapters += book.chapters.length;
      }
      skipped += scan.skipped;
    }

    // 同名书在同一份文本预算内按相对章节名合并，保留私有独有章和原来的数据库主键。
    final external = _external;
    final merged = <String>{};
    if (external != null && await external.available()) {
      for (final entry in await external.entries(const ['local'])) {
        if (!entry.isDirectory || !merged.add(entry.name)) continue;
        await scanBook(Directory(p.join(_local.path, entry.name)), external: external);
      }
    }
    await for (final entry in _local.list(followLinks: false)) {
      if (entry is Link) skipped++;
      if (entry is! Directory || _name(entry).startsWith('.') || merged.contains(_name(entry))) continue;
      await scanBook(entry);
    }
    campusLog('[MangaLocal] action=scanned books=$books chapters=$chapters skipped=$skipped');
    return MangaImportResult(mangaCount: books, chapterCount: chapters, skipped: skipped);
  }

  Future<List<String>> localMangaTitles() async {
    // 只读选择器要用的目录键，按本地图源唯一索引取一页，不枚举章节与封面。
    final rows = await _database.raw.query(
      'manga',
      columns: ['remote_url'],
      where: 'source_id=? AND favorite=1',
      whereArgs: [MihonSourceId.local.decimal],
      orderBy: 'remote_url',
      limit: 500,
    );
    final titles = <String>[];
    for (final row in rows) {
      final name = row['remote_url'] as String;
      try {
        checkLocalName(name);
        titles.add(name);
      } on FormatException {
        // 外部备份中不能用作本地目录的标识不参与续导。
        continue;
      }
    }
    return titles;
  }

  /// 续导按目录原名合并，元数据里的显示名、收藏状态和选择器页数均不参与判断。
  Future<Set<String>> existingLocalBookKeys(Iterable<String> titles, {Directory? autoDirectory}) async {
    final keys = <String>{};
    void add(String name) {
      checkLocalName(name);
      keys.add(name);
      if (keys.length > mangaPickFileLimit) throw const FormatException('漫画书目过多');
    }

    for (final title in titles) {
      add(title);
    }
    if (autoDirectory != null) {
      for (final folder in await _Scan(_cache).importFolders(autoDirectory, auto: true)) {
        add(folder.name);
      }
    }
    if (keys.isEmpty) return const <String>{};
    await _checkRoot();
    final existing = <String>{};
    Future<void> checkPrivate(String key) async {
      if (await localType(p.join(_local.path, key)) == FileSystemEntityType.directory) existing.add(key);
    }

    // 备份可能只有书目，用户也可能只放入了目录，还没有重扫。两边有一处就会续导。
    for (final page in mangaChunks(keys)) {
      final rows = await _database.raw.query(
        'manga',
        columns: ['remote_url'],
        where: 'source_id=? AND remote_url IN (${mangaSlots(page.length)})',
        whereArgs: [MihonSourceId.local.decimal, ...page],
      );
      existing.addAll(rows.map((row) => row['remote_url'] as String));
      await Future.wait([for (final key in page) if (!existing.contains(key)) checkPrivate(key)]);
    }
    final external = _external;
    if (external != null && await external.available(importing: true)) {
      final missing = keys.difference(existing);
      if (missing.length == 1) {
        final entry = await external.storage.lookupEntry(['local', missing.single]);
        if (entry?.isDirectory == true) existing.add(missing.single);
      } else if (missing.isNotEmpty) {
        for (final entry in await external.entries(const ['local'])) {
          if (entry.isDirectory && missing.contains(entry.name)) existing.add(entry.name);
        }
      }
    }
    return existing;
  }

  Future<MangaImportResult> importArchive(File file, {required String title, required String fileName}) =>
      _import(title, [_ImportChapter.archive(fileName, file)], MangaImportBudget());

  Future<MangaImportResult> importImages(List<File> files, {required String title, required String chapterName}) =>
      _import(title, [_ImportChapter.pages(chapterName, files, renumber: true)], MangaImportBudget());

  Future<MangaImportResult> importArchives(
    List<({File file, String fileName})> archives, {
    required String title,
  }) async {
    if (archives.isEmpty || archives.length > mangaPickFileLimit) throw const FormatException('归档数量异常');
    final chapters = <_ImportChapter>[];
    for (final item in archives) {
      final name = item.fileName;
      final extension = isLocalArchive(name) ? p.extension(name) : '';
      final chapter = splitMangaFileName(name).chapter;
      chapters.add(_ImportChapter.archive('$chapter$extension', item.file));
    }
    return _import(title, chapters, MangaImportBudget(), batch: true);
  }

  Future<MangaImportResult> importDirectory(Directory directory, {String? title}) async {
    if (title != null) checkLocalName(title);
    final scan = _Scan(_cache);
    final folders = await scan.importFolders(directory, auto: title == null);
    final budget = MangaImportBudget();
    var books = 0, chapters = 0, skipped = scan.skipped;
    for (final folder in folders) {
      final result = await _import(
        title ?? folder.name,
        folder.chapters(),
        budget,
        extras: folder.extras,
        batch: true,
      );
      books += result.mangaCount;
      chapters += result.chapterCount;
      skipped += result.skipped;
    }
    return MangaImportResult(mangaCount: books, chapterCount: chapters, skipped: skipped);
  }

  /// 私有暂存校验后发布。失败只撤回私有新增项，已交给用户的外部原件可通过重扫恢复。
  Future<MangaImportResult> _import(
    String title,
    List<_ImportChapter> inputs,
    MangaImportBudget budget, {
    List<File> extras = const [],
    bool batch = false,
  }) async {
    checkLocalName(title);
    await _checkRoot();
    final directory = Directory(p.join(_local.path, title));
    final root = Directory(p.join(_local.parent.path, 'local_import'));
    await checkLocalDirectory(root);
    final external = await _external?.available(importing: true) == true ? _external : null;
    final created = external == null && await localType(directory.path) == FileSystemEntityType.notFound;
    if (external == null && !created) await checkLocalDirectory(directory);
    final existing = external == null
        ? null
        : {for (final entry in await external.entries(['local', title])) entry.name};
    final stage = await root.createTemp('book-');
    final published = <FileSystemEntity>[];
    final scan = _Scan(_cache);
    try {
      campusLog('[MangaLocal] action=import chapters=${inputs.length}');
      final copies = <String, FileSystemEntity>{};
      final chapters = <_Chapter>[];
      final text = MangaScanBudget();
      var needCover = true;
      Future<bool> occupied(String name) async {
        if (copies.containsKey(name)) return true;
        if (existing != null) return existing.contains(name);
        return !created && await localType(p.join(directory.path, name)) != FileSystemEntityType.notFound;
      }

      Future<bool> available(String name) async {
        checkLocalName(name);
        if (!await occupied(name)) return true;
        if (!batch) throw const FormatException('同名章节已存在');
        scan.skipped++;
        return false;
      }

      final ordered = await _sorted(inputs, _compareChapters);
      for (final (index, input) in ordered.indexed) {
        final before = scan.skipped;
        final _Chapter chapter;
        try {
          if (!await available(input.name)) continue;
          final part = await Directory(p.join(stage.path, '$index')).create();
          final copy = await input.prepare(part, budget);
          if (copy.name != input.name && !await available(copy.name)) continue;
          chapter = await scan.chapter(copy.entity, copy.name, needCover: needCover, importing: true);
          copies[copy.name] = copy.entity;
        } on Exception catch (error, stack) {
          if (!batch) rethrow;
          scan.skipped = before;
          scan.skip(error, stack);
          continue;
        }
        text.add(metadata: chapter.info, pages: chapter.pages);
        chapters.add(chapter);
        if (chapter.cover != null) needCover = false;
      }
      if (chapters.isEmpty) {
        campusLog('[MangaLocal] action=imported chapters=0 skipped=${scan.skipped}');
        return MangaImportResult(mangaCount: 0, chapterCount: 0, skipped: scan.skipped);
      }

      if (extras.isNotEmpty) {
        final extraDir = await Directory(p.join(stage.path, 'extras')).create();
        for (final file in extras) {
          final name = _name(file);
          if (await occupied(name)) continue;
          final copy = await scan._optional(() => budget.copy(
            file,
            File(p.join(extraDir.path, name)),
            maxBytes: _isCover(file) ? mangaCoverLimit : MangaLocalMetadata.maxBytes,
          ));
          if (copy != null) copies[name] = copy;
        }
      }
      await _checkRoot();
      if (external != null) {
        await external.publish(title, copies);
      } else {
        if (created) await directory.create();
        await checkLocalDirectory(directory);
        for (final copy in copies.entries) {
          final target = p.join(directory.path, copy.key);
          if (await localType(target) != FileSystemEntityType.notFound) throw const FormatException('同名章节已存在');
          published.add(await copy.value.rename(target));
        }
      }
      final book = await scan.book(directory, imported: chapters, text: text, external: external);
      await _save(book, imported: true);
      campusLog('[MangaLocal] action=imported chapters=${chapters.length} skipped=${scan.skipped}');
      return MangaImportResult(mangaCount: 1, chapterCount: chapters.length, skipped: scan.skipped);
    } catch (_) {
      for (final item in published.reversed) {
        try {
          await item.delete(recursive: true);
        } catch (error, stack) {
          _log('rollback', error, stack);
        }
      }
      if (created && await directory.exists()) {
        try {
          await directory.delete();
        } catch (error, stack) {
          _log('rollback', error, stack);
        }
      }
      rethrow;
    } finally {
      try {
        await stage.delete(recursive: true);
      } catch (error, stack) {
        _log('cleanup', error, stack);
      }
    }
  }

  Future<void> _save(_Book book, {required bool imported}) async {
    final key = 'local/${book.manga.url}';
    String? cover;
    if (book.cover != null) {
      try {
        cover = await _covers.save(book.cover!, key: key);
      } on Exception catch (error, stack) {
        _log('cover', error, stack);
      }
    }
    try {
      final old = await saveLocalManga(
        _database,
        manga: book.manga,
        coverPath: cover,
        chapters: book.chapters,
        imported: imported,
      );
      await _covers.discard(old, key: key);
    } catch (_) {
      await _covers.discard(cover, key: key);
      rethrow;
    }
  }
}

void _log(String action, Object error, StackTrace stack) {
  campusLog('[MangaLocal] action=$action errorType=${error.runtimeType}\n$stack');
}

typedef _Book = ({BackupManga manga, List<MangaScannedChapter> chapters, MangaCoverCandidate? cover});

typedef _Chapter = ({
  String fileName,
  String name,
  int modified,
  int count,
  List<String> pages,
  MangaLocalMetadata? info,
  MangaCoverCandidate? cover,
});

const _coverAttempts = 5;
const mangaLocalArchiveHandle = 'chapter';

typedef MangaLocalArchive = ({
  MangaNativeArchiveAdapter adapter,
  String revision,
  List<MangaArchiveEntry> entries,
  List<MangaArchiveEntry> pages,
});

// 上万条目的自然排序会占用多个渲染帧，单独传递清单，避免捕获工作区和数据库连接。
Future<List<T>> _sorted<T>(List<T> entries, int Function(T, T) compare) async {
  if (entries.length < 512) return entries..sort(compare);
  return Isolate.run(() => entries..sort(compare));
}

int _compareFiles(FileSystemEntity a, FileSystemEntity b) => compareNatural(_name(a), _name(b));

int _compareChapters(_ImportChapter a, _ImportChapter b) => compareNatural(a.name, b.name);

int _compareArchiveEntries(MangaArchiveEntry a, MangaArchiveEntry b) {
  final order = compareNatural(a.displayName, b.displayName);
  return order != 0 ? order : compareNatural(a.entryId, b.entryId);
}

/// 导入暂存时文件尚未改名，格式由已校验的目标章节名称决定。
Future<MangaLocalArchive> openMangaLocalArchive(File file, String name, Directory cache, MangaRequest request) async {
  await checkLocalFile(file, mangaLocalImportLimit);
  final adapter = MangaNativeArchiveAdapter(resolveArchive: (_, _) => file, temporaryDirectory: cache);
  final batch = await adapter.list(request, mangaLocalArchiveHandle);
  final entries = await _sorted(
    batch.items
        .where((item) => !item.displayName.split('/').any((part) => part.startsWith('.') || part == '__MACOSX'))
        .toList(),
    _compareArchiveEntries,
  );
  // 系统选择器可能把 EPUB 后缀改成 .bin，导入器按 ZIP 文件头补成 .cbz。
  final epub =
      p.extension(name).toLowerCase() == '.epub' || entries.any((entry) => entry.displayName == mangaEpubContainer);
  final pages = epub
      ? await mangaEpubPages(adapter, request, mangaLocalArchiveHandle, entries)
      : entries.where((item) => isLocalImage(item.displayName)).toList();
  return (adapter: adapter, revision: batch.revision, entries: entries, pages: pages);
}

bool _isCover(File file) => p.basenameWithoutExtension(file.path).toLowerCase() == 'cover';

final class _ImportChapter {
  _ImportChapter.archive(this.name, File file) : archive = file, pages = const [], renumber = false;
  _ImportChapter.pages(this.name, this.pages, {this.renumber = false}) : archive = null;

  final String name;
  final File? archive;
  final List<File> pages;
  final bool renumber;

  Future<({FileSystemEntity entity, String name})> prepare(Directory stage, MangaImportBudget budget) async {
    if (archive case final file?) return stageLocalArchive(file, stage, name, budget);
    if (pages.isEmpty || pages.length > mangaLocalEntries) throw const FormatException('图片数量异常');
    for (final (index, file) in pages.indexed) {
      final metadata = !renumber && _name(file).toLowerCase() == 'comicinfo.xml';
      final copy = await budget.copy(
        file,
        File(p.join(stage.path, renumber ? 'page' : _name(file))),
        maxBytes: metadata ? MangaLocalMetadata.maxBytes : const MangaArchiveLimits().maxEntryBytes,
      );
      if (metadata) continue;
      final extension = await probeLocalImage(copy);
      if (renumber) {
        final target = '${(index + 1).toString().padLeft(4, '0')}.$extension';
        await copy.rename(p.join(stage.path, target));
      }
    }
    return (entity: stage, name: name);
  }
}

final class _ImportFolder {
  _ImportFolder(this.name);
  final String name;
  final archives = <File>[];
  final images = <File>[];
  final extras = <File>[];
  final children = <_ImportFolder>[];

  List<_ImportChapter> chapters({String prefix = '', bool root = true}) {
    final result = <_ImportChapter>[];
    final childPrefix = root ? '' : '$prefix$name ';
    for (final file in archives) {
      result.add(_ImportChapter.archive('$childPrefix${_name(file)}', file));
    }
    if (images.isNotEmpty) {
      result.add(_ImportChapter.pages('$prefix$name', [
        ...images,
        if (!root) ...extras.where((file) => _name(file).toLowerCase() == 'comicinfo.xml'),
      ]));
    }
    for (final child in children) {
      result.addAll(child.chapters(prefix: childPrefix, root: false));
    }
    return result;
  }
}

final class _Scan {
  _Scan(this.cache);
  final Directory cache;
  int skipped = 0;

  void skip(Object error, StackTrace stack) {
    skipped++;
    _log('skip', error, stack);
  }

  Future<T?> _optional<T>(Future<T> Function() read) async {
    try {
      return await read();
    } on Exception catch (error, stack) {
      skip(error, stack);
      return null;
    }
  }

  Future<List<FileSystemEntity>> _entries(Directory directory, {MangaRequest? request}) async {
    var cancelled = false;
    if (request != null) {
      void stop(Object? _) => cancelled = true;
      unawaited(request.cancel.then<void>(stop, onError: stop));
    }
    void checkRequest() {
      if (cancelled) throw const MangaNativeException(MangaNativeStatus.cancelled);
      if (request?.remaining == Duration.zero) throw TimeoutException('漫画目录读取超时');
    }

    await checkLocalDirectory(directory);
    final entries = <FileSystemEntity>[];
    await for (final item in directory.list(followLinks: false)) {
      checkRequest();
      if (_name(item).startsWith('.')) continue;
      if (item is Link) {
        skipped++;
        continue;
      }
      try {
        checkLocalName(_name(item));
        entries.add(item);
      } on FormatException catch (error, stack) {
        skip(error, stack);
      }
      if (entries.length > mangaLocalEntries) throw const FormatException('漫画目录条目过多');
    }
    final sorted = await _sorted(entries, _compareFiles);
    checkRequest();
    return sorted;
  }

  int _fileCount = 0;
  int _directoryCount = 0;

  Future<List<_ImportFolder>> importFolders(Directory directory, {required bool auto}) async {
    await checkMangaSelection(directory);
    final root = await folder(directory);
    // 直接放图片的子目录是章节。若子目录内还有归档或下一级图册，则按书划分。
    final multiple = auto && root.archives.isEmpty && root.images.isEmpty &&
        root.children.any((child) => child.archives.isNotEmpty || child.children.isNotEmpty);
    return multiple ? root.children : [root];
  }

  Future<_ImportFolder> folder(Directory directory, {int depth = 0}) async {
    final result = _ImportFolder(_name(directory));
    if (++_directoryCount > mangaLocalEntries) throw const FormatException('漫画目录过多');
    for (final item in await _entries(directory)) {
      if (item is Directory && depth < mangaPickDepthLimit) {
        final child = await folder(item, depth: depth + 1);
        if (child.images.isNotEmpty || child.archives.isNotEmpty || child.children.isNotEmpty) {
          result.children.add(child);
        }
      } else if (item is File && isMangaImportFile(_name(item))) {
        if (++_fileCount > mangaPickFileLimit) throw const FormatException('漫画文件过多');
        if (isLocalArchive(item.path)) {
          result.archives.add(item);
        } else if (isLocalImage(item.path) && !_isCover(item)) {
          result.images.add(item);
        } else {
          result.extras.add(item);
        }
      }
    }
    return result;
  }

  Future<_Book> book(
    Directory directory, {
    _ExternalLocal? external,
    List<_Chapter>? imported,
    MangaScanBudget? text,
  }) async {
    final url = _name(directory);
    final outside = await external?.entries(['local', url]) ?? const <MangaExternalEntry>[];
    final includePrivate = external == null ||
        imported == null && await localType(directory.path) == FileSystemEntityType.directory;
    final entries = includePrivate ? await _entries(directory) : const <FileSystemEntity>[];
    final files = entries.whereType<File>();
    final meta = await external?.metadata(this, outside, root: true) ?? await _metadata(files, root: true);
    final budget = (text ?? MangaScanBudget())..add(metadata: meta, pages: const []);
    var cover = await external?.cover(this, outside);
    for (final file in files) {
      if (cover != null) break;
      if (!_isCover(file)) continue;
      try {
        cover = await _optional(() async => MangaCoverCandidate.probe(await readLocalFile(file, mangaCoverLimit)));
      } on UnsupportedError catch (error, stack) {
        skip(error, stack);
      }
    }
    final chapters = <_Chapter>[];
    void add(_Chapter? entry) {
      if (entry == null) return;
      if (chapters.length >= mangaLocalEntries) throw const FormatException('漫画目录条目过多');
      budget.add(metadata: entry.info, pages: entry.pages);
      chapters.add(entry);
      cover ??= entry.cover;
    }
    if (imported != null) {
      chapters.addAll(imported);
      cover ??= imported.map((chapter) => chapter.cover).nonNulls.firstOrNull;
    } else {
      final seen = <String>{};
      for (final item in outside) {
        if (!item.isDirectory && !isLocalArchive(item.name)) continue;
        seen.add(item.name);
        add(await _optional(() => external!.chapter(this, item)));
      }
      for (final item in entries) {
        if (seen.contains(_name(item)) || item is! Directory && !isLocalArchive(item.path)) continue;
        add(await _optional(() => chapter(item, _name(item), needCover: cover == null)));
      }
    }
    final info = meta ?? chapters.map((c) => c.info).nonNulls.firstOrNull;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final manga = BackupManga(
      source: MihonSourceId.local,
      url: url,
      title: info?.title ?? url,
      author: info?.writer,
      artist: info?.artist,
      genre: info?.genre ?? const [],
      language: info?.language,
      status: info?.status,
      readingMode: info?.readingMode,
      description: info?.description,
      initialized: true,
      dateAdded: now,
    );
    String chapterName(_Chapter c) => c.info?.chapterTitle ?? normalizeChapterTitle(c.name, mangaTitle: url);
    chapters.sort((a, b) {
      final order = compareNatural(chapterName(b), chapterName(a));
      return order != 0 ? order : compareNatural(b.fileName, a.fileName);
    });
    return (
      manga: manga,
      cover: cover,
      chapters: [for (final (index, chapter) in chapters.indexed) _record(url, chapter, index, now)],
    );
  }

  MangaScannedChapter _record(String url, _Chapter chapter, int index, int now) {
    final info = chapter.info;
    final original = chapter.fileName;
    final sameNumber = chapter.name == url && splitMangaFileName(chapter.name).title.isEmpty;
    final file = recognizeChapter(chapter.name, mangaTitle: sameNumber ? '' : url);
    final title = info?.chapterTitle == null ? file : recognizeChapter(info!.chapterTitle!, mangaTitle: url);
    final guess = title.number == null ? file : title;
    final number = info?.number == null ? guess : recognizeChapter(info!.number!);
    final groups = info?.scanlators ?? const <String>[];
    return (
      data: BackupChapter(
        url: '$url/$original',
        name: info?.chapterTitle ?? normalizeChapterTitle(chapter.name, mangaTitle: url),
        volume: info?.volume ?? title.volume ?? file.volume,
        number: info?.number ?? guess.number,
        chapterNumber: number.chapterNumber,
        language: info?.language,
        scanlators: groups,
        scanlator: groups.isEmpty ? null : groups.join(', '),
        dateUpload: info?.uploadedAt?.millisecondsSinceEpoch ?? chapter.modified,
        dateFetch: now,
        sourceOrder: index,
      ),
      pageCount: chapter.count,
      pageNames: chapter.pages,
    );
  }

  Future<MangaLocalMetadata> _readMetadata(File file, String name) async {
    final bytes = await readLocalFile(file, MangaLocalMetadata.maxBytes);
    return name == 'comicinfo.xml' ? MangaLocalMetadata.comicInfo(bytes) : MangaLocalMetadata.details(bytes);
  }

  Future<MangaLocalMetadata?> _metadata(Iterable<File> files, {bool root = false}) async {
    for (final name in ['comicinfo.xml', if (root) 'details.json']) {
      final file = files.where((f) => _name(f).toLowerCase() == name).firstOrNull;
      if (file == null) continue;
      final data = await _optional(() => _readMetadata(file, name));
      if (data != null) return data;
    }
    return null;
  }

  Future<_Chapter> chapter(
    FileSystemEntity entry,
    String name, {
    required bool needCover,
    bool importing = false,
  }) async {
    MangaLocalMetadata? info;
    MangaCoverCandidate? cover;
    final pages = <String>[];
    // 各章分别验证首页，只有取封面时才保留图像内容。限制伪图回退次数，避免反复解压整包。
    var attempts = 0;
    Future<void> addPage(String path, Future<MangaCoverCandidate?> Function() probe) async {
      if (pages.isEmpty && (needCover || importing && entry is File)) {
        try {
          cover = await probe();
        } on UnsupportedError catch (error, stack) {
          // 超出封面预算的长图仍须交给瓦片阅读器。
          _log('cover', error, stack);
        } on Exception catch (error, stack) {
          if (++attempts >= _coverAttempts) rethrow;
          skip(error, stack);
          return;
        }
      }
      pages.add(path);
    }

    if (entry is Directory) {
      final files = (await _entries(entry)).whereType<File>();
      info = await _metadata(files);
      for (final image in files.where((file) => isLocalImage(file.path))) {
        await addPage(_name(image), () => MangaCoverCandidate.fromFile(image));
      }
    } else {
      final request = mangaLocalRequest(MangaPurpose.browse);
      final archive = await openMangaLocalArchive(entry as File, name, cache, request);
      for (final item in archive.entries) {
        if (p.posix.basename(item.displayName).toLowerCase() != 'comicinfo.xml') continue;
        info = await _optional(() async {
          final bytes = await archive.adapter.readEntry(
            request,
            mangaLocalArchiveHandle,
            item.entryId,
            maxBytes: MangaLocalMetadata.maxBytes,
          );
          return MangaLocalMetadata.comicInfo(bytes);
        });
        if (info != null) break;
      }
      for (final item in archive.pages) {
        await addPage(item.displayName, () async {
          final lease = await archive.adapter.open(
            request,
            mangaLocalArchiveHandle,
            item.entryId,
            maxBytes: const MangaArchiveLimits().maxEntryBytes,
          );
          try {
            archive.adapter.imageInfo(request, lease);
            if (!needCover) return null;
            return await MangaCoverCandidate.fromFile(archive.adapter.resolvePage(request, lease));
          } finally {
            await lease.close();
          }
        });
      }
    }
    if (pages.isEmpty) throw const FormatException('未找到支持的漫画页');
    return (
      fileName: name,
      name: entry is Directory ? name : p.withoutExtension(name),
      modified: (await entry.stat()).modified.toUtc().millisecondsSinceEpoch,
      count: pages.length,
      pages: pages.take(mangaLocalPreviewLimit).toList(),
      info: info,
      cover: cover,
    );
  }
}
