// 对照 Mihon e4329370（Apache-2.0）LocalSource 的书目、章节身份和元数据优先级独立实现。
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_chapter_recognition.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_local_cover.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_local_metadata.dart';
import 'package:superxd/local/manga_local_store.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

String _name(FileSystemEntity entry) => p.basename(entry.path);

/// 每次至多保留一本的章节描述和每章前十个页名。归档路径只由本机枚举或私有暂存产生。
final class MangaLocalSource {
  MangaLocalSource({
    required Directory baseDirectory,
    required Directory cacheDirectory,
    required MangaDatabase database,
  }) : _local = Directory(p.join(baseDirectory.path, 'local')),
       _cache = cacheDirectory,
       _database = database,
       _covers = MangaLocalCover(baseDirectory, database);

  final Directory _local;
  final Directory _cache;
  final MangaDatabase _database;
  final MangaLocalCover _covers;

  Future<void> setCover(int mangaId, File? file) => _covers.setCover(mangaId, file);

  Future<void> _checkRoot() async {
    await checkLocalDirectory(_local.parent);
    await checkLocalDirectory(_local);
  }

  Future<MangaImportResult> scanLocal() async {
    campusLog('[MangaLocal] action=scan');
    await _checkRoot();
    var books = 0;
    var chapters = 0;
    var skipped = 0;
    await for (final entry in _local.list(followLinks: false)) {
      if (entry is Link) skipped++;
      if (entry is! Directory || _name(entry).startsWith('.')) continue;
      final scan = _Scan(_cache);
      final _Book book;
      try {
        checkLocalName(_name(entry));
        book = await scan.book(entry);
      } on Exception catch (error, stack) {
        scan.skip(error, stack);
        skipped += scan.skipped;
        continue;
      }
      if (book.chapters.isNotEmpty) {
        await _save(book, imported: false);
        books++;
        chapters += book.chapters.length;
      }
      skipped += scan.skipped;
    }
    campusLog('[MangaLocal] action=scanned books=$books chapters=$chapters skipped=$skipped');
    return MangaImportResult(mangaCount: books, chapterCount: chapters, skipped: skipped);
  }

  Future<MangaImportResult> importArchive(File file, {required String title, required String fileName}) =>
      _import(title, fileName, (stage) => stageLocalArchive(file, stage, fileName));

  Future<MangaImportResult> importImages(List<File> files, {required String title, required String chapterName}) =>
      _import(title, chapterName, (stage) async {
        if (files.isEmpty || files.length > mangaLocalEntries) throw const FormatException('图片数量异常');
        final pages = await Directory(p.join(stage.path, 'pages')).create();
        var remaining = mangaLocalImportLimit;
        for (var i = 0; i < files.length; i++) {
          await checkMangaSelection(files[i]);
          final bytes = await readLocalFile(files[i], remaining.clamp(0, const MangaArchiveLimits().maxEntryBytes));
          remaining -= bytes.length;
          final extension = await probeLocalImage(bytes);
          final name = '${(i + 1).toString().padLeft(4, '0')}.$extension';
          await File(p.join(pages.path, name)).writeAsBytes(bytes, flush: true);
        }
        return (entity: pages, name: chapterName);
      });

  /// 先完整检查临时副本，再以同盘改名发布单章。工作区独占写入，不覆盖同名章节。
  Future<MangaImportResult> _import(
    String title,
    String name,
    Future<({FileSystemEntity entity, String name})> Function(Directory) prepare,
  ) async {
    checkLocalName(title);
    checkLocalName(name);
    await _checkRoot();
    final directory = Directory(p.join(_local.path, title));
    final root = Directory(p.join(_local.parent.path, 'local_import'));
    await checkLocalDirectory(root);
    final stage = await root.createTemp('chapter-');
    try {
      campusLog('[MangaLocal] action=import');
      final copy = await prepare(stage);
      checkLocalName(copy.name);
      final created = await localType(directory.path) == FileSystemEntityType.notFound;
      if (created) await directory.create();
      FileSystemEntity? published;
      try {
        await checkLocalDirectory(directory);
        final target = p.join(directory.path, copy.name);
        if (await localType(target) != FileSystemEntityType.notFound) {
          throw const FormatException('同名章节已存在');
        }
        final scan = _Scan(_cache);
        final chapter = await scan.chapter(copy.entity, copy.name, needCover: true);
        final book = await scan.book(directory, imported: chapter);
        await _checkRoot();
        await checkLocalDirectory(directory);
        if (await localType(target) != FileSystemEntityType.notFound) {
          throw const FormatException('同名章节已存在');
        }
        published = await copy.entity.rename(target);
        await _save(book, imported: true);
        campusLog('[MangaLocal] action=imported skipped=${scan.skipped}');
        return MangaImportResult(mangaCount: 1, chapterCount: 1, skipped: scan.skipped);
      } catch (_) {
        try {
          await published?.delete(recursive: true);
          if (created) await directory.delete();
        } catch (error, stack) {
          _log('rollback', error, stack);
        }
        rethrow;
      }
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

  Future<List<FileSystemEntity>> _entries(Directory directory) async {
    await checkLocalDirectory(directory);
    final entries = <FileSystemEntity>[];
    await for (final item in directory.list(followLinks: false)) {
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
    entries.sort((a, b) => compareNatural(_name(a), _name(b)));
    return entries;
  }

  Future<_Book> book(Directory directory, {_Chapter? imported}) async {
    final url = _name(directory);
    final entries = await _entries(directory);
    final files = entries.whereType<File>();
    final meta = await _metadata(files, root: true);
    final budget = MangaScanBudget()..add(metadata: meta, pages: const []);
    MangaCoverCandidate? cover;
    for (final file in files) {
      if (p.basenameWithoutExtension(file.path).toLowerCase() != 'cover') continue;
      cover = await _optional(() async => MangaCoverCandidate.probe(await readLocalFile(file, mangaCoverLimit)));
      if (cover != null) break;
    }
    final chapters = <_Chapter>[];
    if (imported != null) {
      chapters.add(imported);
      cover ??= imported.cover;
    } else {
      for (final item in entries) {
        if (item is! Directory && !isLocalArchive(item.path)) continue;
        final entry = await _optional(() => chapter(item, _name(item), needCover: cover == null));
        if (entry == null) continue;
        budget.add(metadata: entry.info, pages: entry.pages);
        chapters.add(entry);
        cover ??= entry.cover;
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
    final file = recognizeChapter(chapter.name, mangaTitle: url);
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

  Future<MangaLocalMetadata?> _metadata(Iterable<File> files, {bool root = false}) async {
    for (final name in ['comicinfo.xml', if (root) 'details.json']) {
      final file = files.where((f) => _name(f).toLowerCase() == name).firstOrNull;
      if (file == null) continue;
      final data = await _optional(() async {
        final bytes = await readLocalFile(file, MangaLocalMetadata.maxBytes);
        return name == 'comicinfo.xml' ? MangaLocalMetadata.comicInfo(bytes) : MangaLocalMetadata.details(bytes);
      });
      if (data != null) return data;
    }
    return null;
  }

  Future<_Chapter> chapter(FileSystemEntity entry, String name, {required bool needCover}) async {
    MangaLocalMetadata? info;
    MangaCoverCandidate? cover;
    final pages = <String>[];
    // 首图可能只有图片后缀。坏图不作封面，继续找下一页。限制候选数，避免反复解压整包。
    var attempts = 0;
    Future<void> addPage(String path, Future<Uint8List> Function() read, {int? size}) async {
      if (needCover && cover == null && attempts < 5 && (size == null || size <= mangaCoverLimit)) {
        attempts++;
        cover = await _optional(() async => MangaCoverCandidate.probe(await read()));
        if (cover == null) return;
      }
      pages.add(path);
    }

    if (entry is Directory) {
      final files = (await _entries(entry)).whereType<File>();
      info = await _metadata(files);
      for (final image in files.where((file) => isLocalImage(file.path))) {
        await addPage(
          _name(image),
          () => readLocalFile(image, mangaCoverLimit),
          size: needCover && cover == null ? await image.length() : null,
        );
      }
    } else {
      final file = entry as File;
      await checkLocalFile(file, mangaLocalImportLimit);
      final adapter = MangaNativeArchiveAdapter(resolveArchive: (_, _) => file, temporaryDirectory: cache);
      final request = MangaRequest(
        requestId: 'local',
        sessionGeneration: 0,
        authorizationGeneration: 0,
        purpose: MangaPurpose.browse,
        userInitiated: true,
        timeout: const Duration(seconds: 30),
        cancel: Completer<void>().future,
      );
      final items = (await adapter.list(request, 'chapter')).items.toList()
        ..sort((a, b) => compareNatural(a.displayName, b.displayName));
      for (final item in items) {
        final path = item.displayName;
        if (path.split('/').any((part) => part.startsWith('.') || part == '__MACOSX')) continue;
        if (p.posix.basename(path).toLowerCase() == 'comicinfo.xml' && info == null) {
          info = await _optional(() async {
            final bytes = await adapter.readEntry(
              request,
              'chapter',
              item.entryId,
              maxBytes: MangaLocalMetadata.maxBytes,
            );
            return MangaLocalMetadata.comicInfo(bytes);
          });
        } else if (isLocalImage(path)) {
          await addPage(
            path,
            () => adapter.readEntry(request, 'chapter', item.entryId, maxBytes: mangaCoverLimit),
            size: item.size,
          );
        }
      }
    }
    if (pages.isEmpty) throw const FormatException('未找到支持的漫画页');
    return (
      fileName: name,
      name: entry is Directory ? name : p.withoutExtension(name),
      modified: (await entry.stat()).modified.toUtc().millisecondsSinceEpoch,
      count: pages.length,
      pages: pages.take(10).toList(),
      info: info,
      cover: cover,
    );
  }
}
