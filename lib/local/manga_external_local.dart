part of 'package:superxd/local/manga_local_source.dart';

const _externalUnavailable = MangaException(MangaErrorCode.externalStorageUnavailable, '外部存储目录不可用，请检查授权');

int _compareExternal(MangaExternalEntry a, MangaExternalEntry b) => compareNatural(a.name, b.name);

/// 每次只取一层。物化副本不参与 URL、封面键或阅读锚点，清理缓存后仍能按原文件续读。
final class _ExternalLocal {
  const _ExternalLocal(this.storage, this.cache);

  final MangaExternalStoragePort storage;
  final MangaExternalCache cache;

  Future<bool> available({bool importing = false}) async {
    final location = await storage.currentLocation();
    if (location.mode != MangaStorageMode.external) return false;
    // 授权临时失效时，静默写到私有目录会让同名新章在重新授权后不可见。
    if (importing && !location.available) throw _externalUnavailable;
    return location.available;
  }

  Future<List<MangaExternalEntry>> entries(List<String> path) async {
    final items = await storage.listEntries(path, maxDepth: 1);
    if (items.length > mangaLocalEntries) throw const FormatException('漫画目录条目过多');
    final visible = <MangaExternalEntry>[];
    for (final item in items) {
      if (item.name.startsWith('.')) continue;
      try {
        checkLocalName(item.name);
        visible.add(item);
      } on FormatException catch (error, stack) {
        _log('externalName', error, stack);
      }
    }
    return _sorted(visible, _compareExternal);
  }

  Future<T> _read<T>(MangaExternalEntry entry, int limit, Future<T> Function(File) read) async {
    if (entry.size > limit) throw const FormatException('漫画文件过大');
    final lease = await cache.acquire(entry);
    try {
      return await read(lease.file);
    } finally {
      await lease.release();
    }
  }

  Future<MangaLocalMetadata?> metadata(_Scan scan, List<MangaExternalEntry> files, {bool root = false}) async {
    for (final name in ['comicinfo.xml', if (root) 'details.json']) {
      final file = files.where((f) => !f.isDirectory && f.name.toLowerCase() == name).firstOrNull;
      if (file == null) continue;
      final data = await scan._optional(
        () => _read(file, MangaLocalMetadata.maxBytes, (source) => scan._readMetadata(source, name)),
      );
      if (data != null) return data;
    }
    return null;
  }

  Future<MangaCoverCandidate?> cover(_Scan scan, List<MangaExternalEntry> files) async {
    var attempts = 0;
    for (final file in files) {
      if (file.isDirectory || !isLocalImage(file.name)) continue;
      if (p.basenameWithoutExtension(file.name).toLowerCase() != 'cover') continue;
      try {
        return await _read(file, mangaCoverLimit, MangaCoverCandidate.fromFile);
      } on UnsupportedError catch (error, stack) {
        scan.skip(error, stack);
      } on Exception catch (error, stack) {
        scan.skip(error, stack);
      }
      if (++attempts >= _coverAttempts) break;
    }
    return null;
  }

  Future<_Chapter> chapter(_Scan scan, MangaExternalEntry entry) async {
    // SAF 不能按偏移读取任意归档。扫描只登记目录项，开章才为这一章建立原生页清单。
    if (!entry.isDirectory) {
      if (entry.size > mangaLocalImportLimit) throw const FormatException('漫画归档过大');
      return (
        fileName: entry.name,
        name: p.withoutExtension(entry.name),
        modified: entry.modifiedMs,
        count: 0,
        pages: const <String>[],
        info: null,
        cover: null,
      );
    }
    final children = await entries(entry.relativePath);
    final images = children.where((item) => !item.isDirectory && isLocalImage(item.name)).toList();
    if (images.isEmpty) throw const FormatException('未找到支持的漫画页');
    return (
      fileName: entry.name,
      name: entry.name,
      modified: entry.modifiedMs,
      count: images.length,
      pages: [for (final item in images.take(mangaLocalPreviewLimit)) item.name],
      info: await metadata(scan, children),
      // 扫描没有显式封面的书也不复制章节图片，首图和其余页都留到实际阅读。
      cover: null,
    );
  }

  Future<List<MangaLocalPage>> readerPages(
    String title,
    String chapter,
    Directory temporary,
    MangaRequest request,
    String? bindingId,
    void Function(Future<void> Function())? retainArchive,
  ) async {
    final entry = await storage.lookupEntry(['local', title, chapter]);
    if (entry == null) return [];
    final identity = '$bindingId\x00$title/$chapter\x00${entry.modifiedMs}/${entry.size}';
    if (entry.isDirectory) {
      final images = (await entries(entry.relativePath)).where((e) => !e.isDirectory && isLocalImage(e.name));
      final manifest = StringBuffer(identity);
      for (final image in images) {
        manifest.write('\x00${image.name}\x00${image.modifiedMs}/${image.size}');
      }
      final revision = sha256.convert(utf8.encode(manifest.toString())).toString();
      return [
        for (final image in images)
          MangaLocalPage.deferred(
            name: image.name,
            revision: revision,
            resolve: (_) async {
              if (image.size > const MangaArchiveLimits().maxEntryBytes) throw const FormatException('漫画图片过大');
              final lease = await cache.acquire(image);
              try {
                // 物化期间可能完成换绑，旧清单不得显示新目录中的同名页面。
                await _checkBinding(bindingId);
                return MangaLocalPage(file: lease.file, name: image.name, revision: revision, release: lease.release);
              } catch (_) {
                await lease.release();
                rethrow;
              }
            },
          ),
      ];
    }
    if (!isLocalArchive(chapter)) return [];
    if (entry.size > mangaLocalImportLimit) throw const FormatException('漫画归档过大');
    final lease = await cache.acquire(entry);
    var retained = false;
    try {
      await _checkBinding(bindingId);
      final archive = await openMangaLocalArchive(lease.file, chapter, temporary, request);
      if (archive.pages.isEmpty) throw const FormatException('未找到支持的漫画页');
      final revision = sha256.convert(utf8.encode(identity)).toString();
      final pages = [
        for (final page in archive.pages)
          MangaLocalPage(file: lease.file, name: page.displayName, revision: revision, entryId: page.entryId),
      ];
      if (retainArchive != null) {
        retainArchive(lease.release);
        retained = true;
      }
      return pages;
    } finally {
      if (!retained) await lease.release();
    }
  }

  Future<void> _checkBinding(String? bindingId) async {
    final location = await storage.currentLocation();
    if (location.mode != MangaStorageMode.external || !location.available || location.bindingId != bindingId) {
      throw _externalUnavailable;
    }
  }

  Future<void> publish(String title, Map<String, FileSystemEntity> copies) async {
    for (final copy in copies.entries) {
      final path = ['local', title, copy.key];
      if (await storage.exists(path)) throw const FormatException('同名章节已存在');
      final source = copy.value;
      if (source is File) {
        await storage.writeFile(path, source);
      } else {
        await storage.writeDirectory(path, source as Directory);
      }
    }
  }
}
