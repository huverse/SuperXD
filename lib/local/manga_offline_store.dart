import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart' show ArchiveFile, ZipFileEncoder;
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/local/manga_external_cache.dart';
import 'package:superxd/local/manga_local_cover.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_local_source.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';
import 'package:synchronized/synchronized.dart';
import 'package:uuid/uuid.dart';

const _pageLimit = 32 << 20;
const _nativeCbzBytes = 64 << 20;
const _maxCacheEntries = 4096;
const _corrupt = FormatException('漫画页不完整或内容损坏');
const _unavailable = MangaException(MangaErrorCode.externalStorageUnavailable, '外部存储目录不可用，请检查授权');
const _changed = MangaException(MangaErrorCode.conflict, '外部章节已变更，请在文件管理器中确认');
const _cancelled = MangaNativeException(MangaNativeStatus.cancelled);
const _metadataName = 'ComicInfo.xml';
const _layoutName = 'SuperXD-layout.json';
const _resolved = ':resolved:';
final _partName = RegExp(r'^(\d{4}\.(?:jpg|png|webp|jp2|avif|jxl))\.([0-9a-f]{64})\.([0-9a-f]{64})(?:\.(\d{1,6}))?\.part$');
final _cacheName = RegExp(r'^[0-9a-f]{64}$');
String _hash(String text) => sha256.convert(utf8.encode(text)).toString();
String _number(int index) => (index + 1).toString().padLeft(4, '0');

typedef _Part = ({String name, String path, int size, String digest, int tail, MangaImageDescrambleSpec? layout});
typedef MangaCachedPageLease = ({File file, Future<void> Function() release});
typedef MangaPageDigestCheck = void Function(int length, String sha256Hex);

String _partDigest(String image, Uint8List tail) =>
    tail.isEmpty ? image : sha256.convert([...image.codeUnits, ...tail]).toString();

/// 队列串行修改同一章节，读图缓存与下载配额各自计量。
/// 私有路径只用本机主键或摘要，外部章节用清洗后的展示名，页名和 ComicInfo 不接收服务端文本。
final class MangaOfflineStore {
  MangaOfflineStore(
    Directory baseDirectory, {
    int cacheLimit = pageCacheLimit,
    int nativeCbzBytes = _nativeCbzBytes,
    this._checkImageDigest = checkMangaImageDigest,
    MangaExternalStoragePort? externalStorage,
    MangaExternalCache? externalCache,
  }) : _external = externalStorage,
      _bridge = externalCache ?? (externalStorage == null
          ? null
          : MangaExternalCache(externalStorage, Directory(p.join(baseDirectory.path, 'cache', 'ext_bridge')))),
      _offline = Directory(p.join(baseDirectory.path, 'offline')),
      _staging = Directory(p.join(baseDirectory.path, 'staging')),
      _cache = Directory(p.join(baseDirectory.path, 'cache', 'pages')),
      _nativeLimit = nativeCbzBytes.clamp(0, _nativeCbzBytes) {
    _lru = MangaByteLruCache(maxBytes: cacheLimit.clamp(0, maxPageCacheLimit), onEvict: _evicted.add);
  }

  static const maxPageCacheLimit = 512 << 20;
  static const defaultPageCacheLimit = MangaModuleSettings.defaultPageCacheLimitMb << 20;
  static const pageCacheLimit = defaultPageCacheLimit;
  static const _cacheMaxAge = Duration(days: 7);
  // 单页至多 maxBlocks 组序号和变换。动态布局只在暂存时附于原图后，与图片一同原子发布。
  static const maxStagedLayoutBytes = 128 << 10;
  final Directory _offline;
  final Directory _staging;
  final Directory _cache;
  final MangaExternalStoragePort? _external;
  final MangaExternalCache? _bridge;
  final int _nativeLimit;
  final MangaPageDigestCheck _checkImageDigest;
  final _packing = Lock();
  final _storage = Lock();
  final _cacheLock = Lock();
  final _evicted = <File>[];
  late final MangaByteLruCache<String, File> _lru;
  final _pins = <String, int>{};
  final _refreshing = <String, Object>{};
  final _retired = <String>{};
  final _parts = <int, List<_Part>>{};
  final _layoutBytes = <int, int>{};
  final _revisions = <int, String>{};
  final _staged = <int, int>{};
  int _used = 0;
  int _stagingBytes = 0;

  int get usedBytes => _used;
  int get stagingBytes => _stagingBytes;
  int get cacheBytes => _lru.usedBytes;
  // 选择目录须与发布、删除串行。锁内只涉及文件，不再进入工作区的数据库锁。
  Future<T> withStorageLock<T>(Future<T> Function() action) => _storage.synchronized(action);
  int stagedBytes(int chapterId) => _staged[chapterId] ?? 0;
  MangaImageDescrambleSpec? stagedLayout(int chapterId, int index) => _parts[chapterId]![index].layout;

  void _setStaged(int id, int bytes) {
    _stagingBytes += bytes - (_staged.remove(id) ?? 0);
    if (bytes > 0) _staged[id] = bytes;
  }

  Directory _stage(int id) => Directory(p.join(_staging.path, '$id'));
  String _path(int id, bool cbz) => p.join(_offline.path, cbz ? '$id.cbz' : '$id');

  /// 对账以库内已发布的章节为准。崩溃在改名后、落库前时回收无主成品。
  Future<Set<int>> initialize({required Set<int> keepStaging, required Iterable<MangaOfflineChapter> published}) async {
    await checkLocalDirectory(_offline.parent);
    for (final directory in [_offline, _staging, _cache.parent, _cache]) {
      if (await localType(directory.path) == FileSystemEntityType.notFound) {
        await directory.create();
      }
      await checkLocalDirectory(directory);
    }
    final expected = {
      for (final item in published)
        if (item.externalPath == null) _path(item.chapterId, item.asCbz): item,
    };
    _used = 0;
    final valid = <int>{};
    await for (final entry in _offline.list(followLinks: false)) {
      final item = expected[entry.path];
      if (item == null || !await hasPublished(item)) {
        await entry.delete(recursive: true);
      } else {
        _used += item.bytes;
        valid.add(item.chapterId);
      }
    }
    await _reconcileExternal(published.where((item) => item.externalPath != null), valid);
    _revisions.clear();
    _parts.clear();
    _layoutBytes.clear();
    _staged.clear();
    _stagingBytes = 0;
    await for (final entry in _staging.list(followLinks: false)) {
      final id = int.tryParse(p.basename(entry.path));
      if (entry is! Directory || id == null || !keepStaging.contains(id) || entry.path != _stage(id).path) {
        await entry.delete(recursive: true);
        continue;
      }
      var bytes = 0;
      await for (final page in entry.list(followLinks: false)) {
        if (page is File && _partName.hasMatch(p.basename(page.path))) {
          final size = await page.length();
          if (size > 0 && size <= _pageLimit + maxStagedLayoutBytes && bytes + size <= mangaLocalImportLimit) {
            bytes += size;
            continue;
          }
        }
        await page.delete(recursive: true);
      }
      _setStaged(id, bytes);
    }
    await initializePageCache();
    return valid;
  }

  // 只在离线索引中附加目录身份及文件清单摘要。读页前还原原始版本，在线与离线共用阅读锚点。
  static String _prefix(MangaStorageLocation location) =>
      'external:${_hash(location.bindingId ?? location.displayPath)}:';

  static List<String> _segments(MangaOfflineChapter chapter) {
    final path = chapter.externalPath!.split('/');
    MangaExternalPaths.validateRelativePath(path, allowedRoots: const {'downloads'});
    if (path.length != 4) throw _corrupt;
    return path;
  }

  Future<bool> canPublish() async {
    try {
      return (await _external?.currentLocation())?.available ?? true;
    } catch (error, stack) {
      campusLog('[MangaOffline] action=check_storage errorType=${error.runtimeType}\n$stack');
      return false;
    }
  }

  Future<String?> _boundPrefix() async {
    final location = await _external?.currentLocation();
    if (location == null || location.mode == MangaStorageMode.private) return null;
    if (!location.available) throw _unavailable;
    return _prefix(location);
  }

  Future<({String revision, String stamp})> _checkBinding(MangaOfflineChapter chapter) async {
    final prefix = await _boundPrefix();
    if (prefix == null || !chapter.revision.startsWith(prefix)) throw _unavailable;
    final end = chapter.revision.indexOf(':', prefix.length);
    if (end != prefix.length + 64) throw _corrupt;
    return (revision: chapter.revision.substring(end + 1), stamp: chapter.revision.substring(prefix.length, end));
  }

  // 只核实当前已授权目录。撤销、换目录或服务暂时不可用，都不能把未知结果当作已删除。
  Future<void> _reconcileExternal(Iterable<MangaOfflineChapter> chapters, Set<int> valid) async {
    if (chapters.isEmpty) return;
    String? prefix;
    try {
      prefix = await _boundPrefix();
    } catch (error, stack) {
      campusLog('[MangaOffline] action=location errorType=${error.runtimeType}\n$stack');
    }
    final books = <String, List<MangaOfflineChapter>>{};
    for (final chapter in chapters) {
      _used += chapter.bytes;
      valid.add(chapter.chapterId);
      if (prefix == null || !chapter.revision.startsWith(prefix)) continue;
      final path = chapter.externalPath!;
      (books[path.substring(0, path.lastIndexOf('/'))] ??= []).add(chapter);
    }
    // SAF 的 exists 需要逐层枚举子项。同一本书只枚举一次所在目录，避免按章重复跨通道扫描。
    final missing = <MangaOfflineChapter>[];
    try {
      for (final book in books.values) {
        final first = _segments(book.first);
        final files = book.length == 1
            ? null
            : (await _external!.listEntries(first.sublist(0, 3), maxDepth: 1)).map((e) => e.name).toSet();
        for (final chapter in book) {
          final path = _segments(chapter);
          if (files?.contains(path.last) == true || await _external!.exists(path)) continue;
          missing.add(chapter);
        }
      }
      if (missing.isEmpty || prefix != await _boundPrefix()) return;
    } catch (error, stack) {
      campusLog('[MangaOffline] action=reconcile errorType=${error.runtimeType}\n$stack');
      return;
    }
    for (final chapter in missing) {
      valid.remove(chapter.chapterId);
      _used -= chapter.bytes;
    }
  }

  Future<bool> hasPublished(MangaOfflineChapter offline) async {
    if (offline.externalPath != null) {
      return withStorageLock(() async {
        await _checkBinding(offline);
        return _external!.exists(_segments(offline));
      });
    }
    await checkLocalDirectory(_offline);
    final path = _path(offline.chapterId, offline.asCbz);
    if (offline.asCbz) {
      return await localType(path) == FileSystemEntityType.file && await File(path).length() == offline.bytes;
    }
    if (await localType(path) != FileSystemEntityType.directory) return false;
    var bytes = 0;
    var pages = 0;
    await for (final item in Directory(path).list(followLinks: false)) {
      if (item is! File) return false;
      final size = await item.length();
      if (p.basename(item.path) == _layoutName) {
        if (size <= 0 || size > MangaPageLayouts.maxBytes) return false;
      } else if (!isLocalImage(item.path) || ++pages > offline.pageCount) {
        return false;
      }
      bytes += size;
    }
    return bytes == offline.bytes && pages == offline.pageCount;
  }

  Future<void> deletePublished(MangaOfflineChapter offline) async {
    if (offline.externalPath != null) {
      await withStorageLock(() async {
        final binding = await _checkBinding(offline);
        final path = _segments(offline);
        if (await _external!.exists(path)) {
          if (await _stamp(path, offline.asCbz, offline.bytes, offline.pageCount) != binding.stamp) throw _changed;
          await _external.deleteEntry(path);
        }
        _used = (_used - offline.bytes).clamp(0, _used);
      });
      return;
    }
    await checkLocalDirectory(_offline);
    final path = _path(offline.chapterId, offline.asCbz);
    if (await localType(path) == FileSystemEntityType.notFound) return;
    await _delete(path);
    _used = (_used - offline.bytes).clamp(0, _used);
  }

  Future<void> clearStaging(int chapterId) async {
    if (await localType(_staging.path) != FileSystemEntityType.notFound) {
      await checkLocalDirectory(_staging);
      await _delete(_stage(chapterId).path);
    }
    _setStaged(chapterId, 0);
    releaseStaging(chapterId);
  }

  /// 暂停不长期持有整章目录。继续时使用磁盘上的摘要重新建表。
  void releaseStaging(int chapterId) {
    _parts.remove(chapterId);
    _layoutBytes.remove(chapterId);
    _revisions.remove(chapterId);
  }

  /// 页清单变化或任一页摘要不符时，只复用从首页起连续核验成功的部分。
  Future<int> resumePages(int chapterId, String revision, {Future<void>? cancel}) async {
    await checkLocalDirectory(_staging);
    final stage = _stage(chapterId);
    if (await localType(stage.path) == FileSystemEntityType.notFound) {
      await stage.create();
    }
    await checkLocalDirectory(stage);
    final digest = _hash(revision);
    final parts = await _resume(stage.path, digest, _checkImageDigest, cancel);
    _revisions[chapterId] = digest;
    _parts[chapterId] = parts;
    _layoutBytes[chapterId] = parts.fold(0, (sum, page) => sum + page.tail);
    _setStaged(chapterId, parts.fold(0, (sum, page) => sum + page.size + page.tail));
    return parts.length;
  }

  Future<void> stagePage(
    int chapterId, int index, Uint8List bytes, {
    MangaImageDescrambleSpec? descramble, bool persistLayout = false, Future<void>? cancel,
  }) async {
    final parts = _parts[chapterId];
    if (parts == null || index != parts.length) throw StateError('暂存页序不连续');
    final layout = persistLayout ? descramble : null;
    final tail = layout == null ? Uint8List(0) : utf8.encode(jsonEncode(layout.toJson(forStorage: true)));
    final layoutBytes = _layoutBytes[chapterId]! + tail.length;
    final size = stagedBytes(chapterId) + bytes.length + tail.length;
    if (index >= mangaLocalEntries - 1 || size > mangaLocalImportLimit ||
        tail.length > maxStagedLayoutBytes || layoutBytes > MangaPageLayouts.maxBytes) {
      throw const MangaNativeException(MangaNativeStatus.limitExceeded);
    }
    await checkLocalDirectory(_staging);
    final stage = _stage(chapterId);
    await checkLocalDirectory(stage);
    final temp = await _temporaryPage(stage, bytes);
    try {
      final image = await _verify(temp.path, cancel, descramble: descramble);
      _checkImageDigest(bytes.length, image.digest);
      final name = '${_number(index)}.${image.extension}';
      final digest = _partDigest(image.digest, tail);
      final suffix = tail.isEmpty ? '' : '.${tail.length}';
      if (tail.isNotEmpty) await temp.writeAsBytes(tail, mode: FileMode.append, flush: true);
      final path = p.join(stage.path, '$name.${_revisions[chapterId]}.$digest$suffix.part');
      await temp.rename(path);
      parts.add((name: name, path: path, size: bytes.length, digest: digest, tail: tail.length, layout: layout));
      _layoutBytes[chapterId] = layoutBytes;
      _setStaged(chapterId, size);
    } finally {
      await _delete(temp.path);
    }
  }

  /// 私有暂存先验图和封包，外部发布由存储端完成。队列用 keepStaging 保留已核验的 .part，
  /// 以便发布成功、落库前的暂停或进程退出仍能从完整的暂存页恢复。
  Future<MangaOfflineChapter> publish({
    required int chapterId,
    required int mangaId,
    required int pageCount,
    required bool asCbz,
    String sourceName = '',
    String mangaTitle = '',
    String chapterName = '',
    MangaPageLayouts? layouts,
    String revision = '',
    bool resolvedLayouts = false,
    bool keepStaging = false,
    Future<void>? cancel,
  }) => _packing.synchronized(() async {
    final parts = _parts[chapterId];
    if (pageCount <= 0 || parts == null || parts.length != pageCount) {
      throw _corrupt;
    }
    // 在线开章时还没有逐页解析结果。离线附加实际布局摘要，回读校验后仍按在线清单定位锚点。
    if (resolvedLayouts && layouts != null) revision = '$revision$_resolved${layouts.digest}';
    if (layouts != null && (layouts.pageCount != pageCount || !revision.endsWith(':${layouts.digest}'))) {
      throw _corrupt;
    }
    if (layouts != null && asCbz && pageCount + 2 > mangaLocalEntries) {
      throw const MangaNativeException(MangaNativeStatus.limitExceeded);
    }
    await checkLocalDirectory(_offline);
    await checkLocalDirectory(_staging);
    await checkLocalDirectory(_stage(chapterId));
    final path = _path(chapterId, asCbz);
    if (await localType(path) != FileSystemEntityType.notFound) {
      throw StateError('此章节已离线');
    }
    final temp = '$path.tmp';
    final request = mangaLocalRequest(MangaPurpose.download, cancel: cancel, timeout: const Duration(minutes: 5));
    await _delete(temp);
    var renamed = false;
    try {
      final layoutBytes = layouts?.bytes.length ?? 0;
      final contentBytes = stagedBytes(chapterId) - _layoutBytes[chapterId]! + layoutBytes;
      final native = contentBytes <= _nativeLimit;
      await _pack(request, temp, parts, asCbz, native, layouts);
      final int size;
      if (asCbz) {
        final file = File(temp);
        size = await checkLocalFile(file, mangaLocalImportLimit);
        final entries = await _list(file, request);
        if (entries.items.length != pageCount + (layouts == null ? 1 : 2) ||
            layouts != null && (entries.items[pageCount].displayName != _layoutName ||
                entries.items[pageCount].size != layoutBytes) ||
            entries.items.last.displayName != _metadataName ||
            entries.items.last.size != _metadata(pageCount).length) {
          throw _corrupt;
        }
        for (final (index, page) in parts.indexed) {
          final item = entries.items[index];
          if (item.displayName != page.name || item.size != page.size) {
            throw _corrupt;
          }
        }
      } else {
        size = contentBytes;
        if (size > mangaLocalImportLimit) throw const MangaNativeException(MangaNativeStatus.limitExceeded);
      }
      final externalPath = await withStorageLock(() async {
        final prefix = await _boundPrefix();
        if (prefix == null) {
          if (asCbz) {
            await File(temp).rename(path);
          } else {
            await Directory(temp).rename(path);
          }
          renamed = true;
          return null;
        }
        final storage = _external!;
        var target = MangaExternalPaths.downloadPath(
          sourceName: sourceName,
          mangaTitle: mangaTitle,
          chapterName: chapterName,
          chapterId: chapterId,
          asCbz: asCbz,
        );
        if (await storage.exists(target)) {
          target = MangaExternalPaths.downloadPathDisambiguated(
            sourceName: sourceName,
            mangaTitle: mangaTitle,
            chapterName: chapterName,
            chapterId: chapterId,
            asCbz: asCbz,
          );
          if (await storage.exists(target)) throw const MangaException(MangaErrorCode.conflict, '外部目录已有同名章节');
        }
        // 提供方可能已经发布，回读元数据失败也不能当作图片损坏而批量再写一份。
        var written = false;
        try {
          if (asCbz) {
            await storage.writeFile(target, File(temp));
          } else {
            await storage.writeDirectory(target, Directory(temp));
          }
          written = true;
          final stamp = await _stamp(target, asCbz, size, pageCount);
          revision = '$prefix$stamp:$revision';
          await _delete(temp);
          return target.join('/');
        } catch (error, stack) {
          if (error is MangaExternalWriteUnconfirmed || !written && error is MangaRemoteException && const {
            MangaErrorCode.conflict, MangaErrorCode.externalStorageUnavailable,
            MangaErrorCode.noSpace, MangaErrorCode.notPublished,
          }.contains(error.code)) {
            rethrow;
          }
          Error.throwWithStackTrace(const MangaExternalWriteUnconfirmed(), stack);
        }
      });
      if (!keepStaging) await clearStaging(chapterId);
      _used += size;
      return MangaOfflineChapter(
        chapterId: chapterId,
        mangaId: mangaId,
        pageCount: pageCount,
        revision: revision,
        bytes: size,
        asCbz: asCbz,
        externalPath: externalPath,
        publishedAt: DateTime.now().toUtc(),
      );
    } catch (_) {
      try {
        await _delete(renamed ? path : temp);
      } catch (error, stack) {
        // 清理失败由开库对账回收，保留原发布错误和重试限制。
        campusLog('[MangaOffline] action=cleanup_publish errorType=${error.runtimeType}\n$stack');
      }
      rethrow;
    }
  });

  Future<MangaBatch<MangaArchiveEntry>> _list(File file, MangaRequest request) =>
      MangaNativeArchiveAdapter(resolveArchive: (_, _) => file, temporaryDirectory: _staging).list(request, 'chapter');

  Future<MangaExternalEntry> _externalArchive(List<String> path, int bytes) async {
    final entry = await _external!.lookupEntry(path);
    if (entry == null || entry.isDirectory || entry.size != bytes) throw _changed;
    return entry;
  }

  // SAF 只取元数据，避免在发布和删除时各额外物化一遍整章。
  Future<String> _stamp(List<String> path, bool asCbz, int bytes, int pageCount) async {
    final List<MangaExternalEntry> files;
    if (asCbz) {
      files = [await _externalArchive(path, bytes)];
    } else {
      final entries = await _externalImages(path, bytes, pageCount);
      files = [...entries.pages, ?entries.layout];
    }
    return _hash(jsonEncode([path, for (final entry in files) [entry.name, entry.size, entry.modifiedMs]]));
  }

  Future<({List<MangaExternalEntry> pages, MangaExternalEntry? layout})> _externalImages(
    List<String> path, int expectedBytes, int pageCount,
  ) async {
    final entries = await _external!.listEntries(path, maxDepth: 1);
    final pages = <MangaExternalEntry>[];
    MangaExternalEntry? layout;
    var bytes = 0;
    for (final entry in entries) {
      if (entry.isDirectory || entry.size <= 0) throw _changed;
      bytes += entry.size;
      if (entry.name == _layoutName) {
        if (entry.size > MangaPageLayouts.maxBytes || layout != null) throw _changed;
        layout = entry;
      } else {
        if (entry.size > _pageLimit || !isLocalImage(entry.name)) throw _changed;
        pages.add(entry);
      }
    }
    if (pages.length != pageCount || bytes != expectedBytes) throw _changed;
    pages.sort((a, b) => a.name.compareTo(b.name));
    for (final (index, entry) in pages.indexed) {
      if (p.withoutExtension(entry.name) != _number(index)) throw _changed;
    }
    return (pages: pages, layout: layout);
  }

  Future<List<MangaLocalPage>> readerPages(
    MangaOfflineChapter offline, {
    MangaRequest? request,
    void Function(Future<void> Function())? retainArchive,
  }) async {
    final job = request ?? mangaLocalRequest(MangaPurpose.read);
    if (offline.externalPath == null) {
      await checkLocalDirectory(_offline);
      return _filePages(offline, _path(offline.chapterId, offline.asCbz), offline.revision, job);
    }
    return withStorageLock(() async {
      final revision = (await _checkBinding(offline)).revision;
      final path = _segments(offline);
      if (!offline.asCbz) return _directoryPages(offline, path, revision, job);
      final entry = await _externalArchive(path, offline.bytes);
      final lease = await _bridge!.acquire(entry);
      var retained = false;
      try {
        final pages = await _filePages(offline, lease.file.path, revision, job);
        // 原生条目身份包含文件时间。保持整章租约，避免解码间隙被淘汰、重新物化后身份改变。
        if (retainArchive != null) {
          retainArchive(lease.release);
          retained = true;
        }
        return pages;
      } finally {
        if (!retained) await lease.release();
      }
    });
  }

  String _folderRevision(MangaOfflineChapter chapter, String anchor) => anchor.isNotEmpty
      ? anchor
      : _hash('${chapter.chapterId}/${chapter.publishedAt.microsecondsSinceEpoch}');

  Future<List<MangaLocalPage>> _directoryPages(
    MangaOfflineChapter chapter, List<String> path, String revision, MangaRequest job,
  ) async {
    final files = await _externalImages(path, chapter.bytes, chapter.pageCount);
    final anchor = _folderRevision(chapter, revision.split(_resolved).first);
    List<MangaImageDescrambleSpec?>? specs;
    if (files.layout case final entry?) {
      final lease = await _bridge!.acquire(entry);
      try {
        final bytes = await readLocalFile(lease.file, MangaPageLayouts.maxBytes);
        specs = await _readLayouts(job, bytes, revision, files.pages.length);
      } finally {
        await lease.release();
      }
    } else if (revision.contains(':')) {
      throw _corrupt;
    }
    final result = <MangaLocalPage>[];
    for (final (index, entry) in files.pages.indexed) {
      final layout = specs?[index];
      result.add(MangaLocalPage.deferred(
        name: entry.name,
        revision: anchor,
        descramble: layout,
        resolve: (_) => withStorageLock(() async {
          await _checkBinding(chapter);
          final lease = await _bridge!.acquire(entry);
          return MangaLocalPage(
            file: lease.file, name: entry.name, revision: anchor, descramble: layout, release: lease.release,
          );
        }),
      ));
    }
    return List.unmodifiable(result);
  }

  Future<List<MangaLocalPage>> _filePages(
    MangaOfflineChapter offline, String path, String storedRevision, MangaRequest job,
  ) async {
    final anchorRevision = storedRevision.split(_resolved).first;
    final pages = <MangaLocalPage>[];
    Uint8List? layouts;
    if (offline.asCbz) {
      final file = File(path);
      if (await checkLocalFile(file, mangaLocalImportLimit) != offline.bytes) {
        throw _corrupt;
      }
      final list = await _list(file, job);
      final revision = anchorRevision.isNotEmpty ? anchorRevision : list.revision;
      for (final item in list.items) {
        if (item.displayName == _metadataName) continue;
        if (item.displayName == _layoutName) {
          final size = item.size ?? 0;
          if (layouts != null || size <= 0 || size > MangaPageLayouts.maxBytes) throw _corrupt;
          final adapter = MangaNativeArchiveAdapter(resolveArchive: (_, _) => file, temporaryDirectory: _staging);
          layouts = await adapter.readEntry(job, 'chapter', item.entryId, maxBytes: MangaPageLayouts.maxBytes);
          continue;
        }
        pages.add(MangaLocalPage(file: file, name: item.displayName, revision: revision, entryId: item.entryId));
      }
    } else {
      final dir = Directory(path);
      await checkLocalDirectory(dir);
      final revision = _folderRevision(offline, anchorRevision);
      await for (final file in dir.list(followLinks: false)) {
        if (file is! File) throw _corrupt;
        if (p.basename(file.path) == _layoutName) {
          layouts = await readLocalFile(file, MangaPageLayouts.maxBytes);
          continue;
        }
        if (pages.length >= offline.pageCount) throw _corrupt;
        pages.add(MangaLocalPage(file: file, name: p.basename(file.path), revision: revision));
      }
      pages.sort((a, b) => a.name.compareTo(b.name));
    }
    if (pages.isEmpty || pages.length != offline.pageCount) throw _corrupt;
    if (storedRevision.contains(':') && layouts == null) throw _corrupt;
    final specs = layouts == null ? null : await _readLayouts(job, layouts, storedRevision, pages.length);
    for (final (index, page) in pages.indexed) {
      if (!isLocalImage(page.name) || p.withoutExtension(page.name) != _number(index)) {
        throw _corrupt;
      }
      if (specs?[index] case final layout?) {
        pages[index] = MangaLocalPage(
          file: page.file, name: page.name, revision: page.revision, entryId: page.entryId, descramble: layout,
        );
      }
    }
    return List.unmodifiable(pages);
  }

  Future<bool> _hasCacheDirectory() async =>
      await localType(_cache.parent.parent.path) == FileSystemEntityType.directory &&
      await localType(_cache.parent.path) == FileSystemEntityType.directory &&
      await localType(_cache.path) == FileSystemEntityType.directory;

  /// 本机工作区无需启动下载队列。恢复时一并检查有效期，不为清理再扫一遍缓存。
  Future<void> initializePageCache() => _cacheLock.synchronized(() async {
    if (!await _hasCacheDirectory()) return;
    if (_pins.isNotEmpty || _refreshing.isNotEmpty) throw StateError('读图缓存正在使用');
    _lru.clear();
    _evicted.clear();
    _retired.clear();
    final cutoff = DateTime.now().toUtc().subtract(_cacheMaxAge);
    final items = <({File file, int size, DateTime time})>[];
    await for (final entry in _cache.list(followLinks: false)) {
      if (entry is! File) continue;
      if (_cacheName.hasMatch(p.basename(entry.path)) && items.length < _maxCacheEntries) {
        final stat = await entry.stat();
        if (stat.size > 0 && stat.size <= _pageLimit && !stat.modified.isBefore(cutoff)) {
          items.add((file: entry, size: stat.size, time: stat.modified));
          continue;
        }
      }
      await entry.delete();
    }
    items.sort((a, b) => a.time.compareTo(b.time));
    for (final item in items) {
      if (!_lru.put(p.basename(item.file.path), item.file, item.size)) {
        _evicted.add(item.file);
      }
    }
    await _flushEvictions();
  });

  Future<int> _flushEvictions({String? replacing, bool measure = false}) async {
    if (_evicted.isEmpty || !await _hasCacheDirectory()) return 0;
    var bytes = 0;
    while (_evicted.isNotEmpty) {
      final file = _evicted.last;
      if (file.path != replacing && await localType(file.path) == FileSystemEntityType.file) {
        if (measure) bytes += await file.length();
        await file.delete();
      }
      _evicted.removeLast();
    }
    return bytes;
  }

  Future<int> setPageCacheLimit(int limitBytes) => _cacheLock.synchronized(() async {
    _lru.resize(limitBytes.clamp(0, maxPageCacheLimit));
    return _flushEvictions(measure: true);
  });

  /// 退出阅读器时锁外流式筛选。只对候选逐项加锁，复核路径、租约和命中时更新的修改时间。
  Future<int> pruneExpiredPageCache({Duration maxAge = _cacheMaxAge}) async {
    if (maxAge.isNegative) throw ArgumentError.value(maxAge, 'maxAge');
    if (!await _hasCacheDirectory()) return 0;
    final cutoff = DateTime.now().toUtc().subtract(maxAge);
    var bytes = 0;
    await for (final file in _cache.list(followLinks: false)) {
      if (file is! File) continue;
      final key = p.basename(file.path);
      final temp = key.endsWith('.tmp');
      if (!temp && (!_cacheName.hasMatch(key) || !(await file.stat()).modified.isBefore(cutoff))) continue;
      bytes += await _cacheLock.synchronized(() async {
        if (_pins.containsKey(key) || !await _hasCacheDirectory() ||
            await localType(file.path) != FileSystemEntityType.file) {
          return 0;
        }
        final stat = await file.stat();
        if (!temp && !stat.modified.isBefore(cutoff)) return 0;
        await file.delete();
        _lru.remove(key);
        // 文件已回收，保留此前失败且待清理的其他条目。
        if (_evicted.isNotEmpty && _evicted.last.path == file.path) _evicted.removeLast();
        return stat.size;
      });
    }
    return bytes;
  }

  // 与读图的命中、落盘使用同一把锁。在读租约仍需从原路径解码，保留到下次清理。
  Future<int> clearPageCache() => _cacheLock.synchronized(() async {
    var bytes = 0;
    await for (final file in mangaStorageFiles(_offline.parent, const ['cache', 'pages'])) {
      final key = p.basename(file.path);
      final indexed = file.parent.path == _cache.path;
      if (indexed && _pins.containsKey(key)) continue;
      final size = await file.length();
      await file.delete();
      bytes += size;
      if (indexed) _lru.remove(key);
    }
    // 本次删除已经回收实物，避免重复清理或误删后续同名文件。
    _evicted.clear();
    return bytes;
  });

  MangaCachedPageLease _pin(String key, File file) {
    _lru.pin(key);
    _pins.update(key, (count) => count + 1, ifAbsent: () => 1);
    var released = false;
    return (
      file: file,
      release: () => _cacheLock.synchronized(() async {
        if (released) return;
        released = true;
        _lru.unpin(key);
        if (_pins.update(key, (count) => count - 1) != 0) return;
        _pins.remove(key);
        if (_retired.remove(key)) _lru.remove(key);
        await _flushEvictions();
      }),
    );
  }

  Future<MangaCachedPageLease?> _hit(String key) async {
    if (_retired.contains(key)) return null;
    final file = _lru[key];
    if (file == null) return null;
    await checkLocalDirectory(_cache.parent);
    await checkLocalDirectory(_cache);
    if (await localType(file.path) == FileSystemEntityType.file) {
      // 旧缓存只存原始请求键。私服也可能跳转到图床，不能靠首跳或脚本身份豁免。
      final length = await file.length();
      if (mangaImageNeedsDigest(length)) {
        final digest = await sha256.bind(file.openRead(0, length)).first;
        _checkImageDigest(length, digest.toString());
      }
      if (!_pins.containsKey(key)) await file.setLastModified(DateTime.now().toUtc());
      return _pin(key, file);
    }
    _lru.remove(key);
    await _flushEvictions();
    return null;
  }

  /// 传输与探图不占缓存锁。隐身既不访问磁盘缓存也不更新 LRU，最后一块瓦片用完即删除副本。
  Future<MangaCachedPageLease> acquirePage(
    String key,
    Future<Uint8List> Function() fetch, {
    required bool incognito,
    bool forceRefresh = false,
    Future<void>? cancel,
  }) async {
    final id = _hash(key);
    if (!incognito && !forceRefresh) {
      final hit = await _cacheLock.synchronized(() => _hit(id));
      if (hit != null) return hit;
    }
    final refresh = !incognito && forceRefresh ? Object() : null;
    if (refresh != null) _refreshing[id] = refresh;
    File? staged;
    try {
      final bytes = await fetch();
      if (mangaImageNeedsDigest(bytes.length)) _checkImageDigest(bytes.length, sha256.convert(bytes).toString());
      await checkLocalDirectory(_staging);
      final temp = staged = await _temporaryPage(_staging, bytes);
      await _verify(temp.path, cancel, download: false);
      if (!incognito) {
        final cached = await _cacheLock.synchronized(() async {
          if (bytes.length > _lru.maxBytes) return null;
          // 晚到的旧重试只交付临时副本，不得覆盖新请求的结果。
          if (refresh != null && refresh != _refreshing[id]) return null;
          final hit = forceRefresh ? null : await _hit(id);
          if (hit != null) {
            await _delete(temp.path);
            return hit;
          }
          await checkLocalDirectory(_cache.parent);
          await checkLocalDirectory(_cache);
          if (_pins.containsKey(id)) {
            // 另一个句柄按原路径校验并解码，最后一位归还时再回收旧图。
            _retired.add(id);
            return null;
          }
          if (forceRefresh) _lru.remove(id);
          if (_lru.length >= _maxCacheEntries) {
            final oldest = _lru.keys.where((k) => !_pins.containsKey(k)).firstOrNull;
            if (oldest == null) return null;
            _lru.remove(oldest);
          }
          if (!_lru.reserve(id, bytes.length)) {
            await _flushEvictions();
            return null;
          }
          try {
            final path = p.join(_cache.path, id);
            await _flushEvictions(replacing: path);
            final file = await temp.rename(path);
            _lru.put(id, file, bytes.length);
            return _pin(id, file);
          } catch (_) {
            _lru.remove(id);
            rethrow;
          }
        });
        if (cached != null) return cached;
      }
      return (file: temp, release: () => _delete(temp.path));
    } catch (_) {
      if (staged != null) await _delete(staged.path);
      rethrow;
    } finally {
      if (refresh != null && refresh == _refreshing[id]) _refreshing.remove(id);
    }
  }
}

Future<void> _delete(String path) async {
  if (await localType(path) != FileSystemEntityType.notFound) {
    await File(path).delete(recursive: true);
  }
}

Future<File> _temporaryPage(Directory dir, Uint8List bytes) async {
  if (bytes.isEmpty || bytes.length > _pageLimit) throw _corrupt;
  final file = File(p.join(dir.path, '${const Uuid().v4()}.tmp'));
  await file.create(exclusive: true);
  try {
    await file.writeAsBytes(bytes, flush: true);
    if (await file.length() != bytes.length) throw _corrupt;
    return file;
  } catch (_) {
    await _delete(file.path);
    rethrow;
  }
}

Future<({String extension, String digest})> _verify(
  String path, Future<void>? cancel, {
  bool download = true, MangaImageDescrambleSpec? descramble,
}) =>
    MangaNativeImageService.run(
      mangaLocalRequest(download ? MangaPurpose.download : MangaPurpose.read, cancel: cancel),
      (bridge) async {
        final file = File(path);
        final size = await checkLocalFile(file, _pageLimit);
        final image = bridge.probeFile(path);
        try {
          descramble?.validateDimensions(image.width, image.height);
        } on FormatException {
          throw const MangaRemoteException('漫画页分块与图像尺寸不符', code: MangaErrorCode.corrupt);
        }
        final format = image.format;
        // 原生探图可以仅读文件头。位置和尺寸正常也不能接收传输中截断的常见格式。
        if (size < 12) throw _corrupt;
        final input = await file.open();
        final ByteData data;
        try {
          if (format != MangaNativeFormat.webp) await input.setPosition(size - 12);
          final bytes = await input.read(12);
          if (bytes.length != 12) throw _corrupt;
          data = ByteData.sublistView(bytes);
        } finally {
          await input.close();
        }
        final complete = switch (format) {
          MangaNativeFormat.png =>
            data.getUint32(0) == 0 && data.getUint32(4) == 0x49454e44 && data.getUint32(8) == 0xae426082,
          MangaNativeFormat.jpeg => data.getUint16(10) == 0xffd9,
          MangaNativeFormat.webp => data.getUint32(4, Endian.little) + 8 == size,
          _ => true,
        };
        if (!complete) throw _corrupt;
        // JXL、AVIF、JPEG 2000 等截断时仍可能通过探图。只解码最后一个像素，
        // 让解码器实际消费图像数据，内存上限与阅读器一致，巨图不展开整帧。
        final probe = MangaReaderPageProbe(width: image.width, height: image.height);
        if (probe.giant && image.mode == MangaNativeDecodeMode.boundedFull) {
          throw const MangaNativeException(MangaNativeStatus.limitExceeded);
        }
        final workingBytes = probe.maxWorkingBytes;
        bridge.decodeTileFile(
          path,
          MangaTileRequest(
            x: image.width - 1,
            y: image.height - 1,
            width: 1,
            height: 1,
            maxOutputBytes: 4,
            maxWorkingBytes: workingBytes,
          ),
        );
        if (descramble != null) {
          // 末像素校验原始流完整性，另取一个逻辑像素确认带旋转或余边的布局能无损铺满。
          try {
            bridge.decodeTileFile(
              path,
              MangaTileRequest(x: 0, y: 0, width: 1, height: 1, maxOutputBytes: 4, maxWorkingBytes: workingBytes),
              descramble: mangaNativeSpec(descramble),
            );
          } on MangaNativeException catch (error) {
            if (error.status != MangaNativeStatus.invalidArgument) rethrow;
            throw const MangaRemoteException('漫画页分块无法完整拼合', code: MangaErrorCode.corrupt);
          }
        }
        final digest = download ? (await sha256.bind(file.openRead()).first).toString() : '';
        return (extension: mangaImageExtension(format), digest: digest);
      },
      giant: true,
    );

Future<List<_Part>> _resume(
  String path, String revision, MangaPageDigestCheck checkImageDigest, Future<void>? cancel,
) => MangaNativeImageService.run(
  mangaLocalRequest(MangaPurpose.download, cancel: cancel, timeout: const Duration(minutes: 5)),
  (bridge) async {
    final stage = Directory(path);
    final files = <File>[];
    await for (final file in stage.list(followLinks: false)) {
      if (file is File && files.length < mangaLocalEntries && _partName.hasMatch(p.basename(file.path))) {
        files.add(file);
      } else {
        await file.delete(recursive: true);
      }
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    final parts = <_Part>[];
    var layoutBytes = 0;
    for (final file in files) {
      if (bridge.isCancelled) throw _cancelled;
      final match = _partName.firstMatch(p.basename(file.path))!;
      final name = match[1]!;
      final digest = match[3]!;
      final tailSize = int.parse(match[4] ?? '0');
      final size = await file.length() - tailSize;
      if (match[2] == revision &&
          name.startsWith('${_number(parts.length)}.') &&
          size > 0 && size <= _pageLimit &&
          tailSize <= MangaOfflineStore.maxStagedLayoutBytes && layoutBytes + tailSize <= MangaPageLayouts.maxBytes) {
        final image = (await sha256.bind(file.openRead(0, size)).first).toString();
        // 摘要取自实际图像，不含尾部布局。暂存文件没有最终跳转地址。
        checkImageDigest(size, image);
        final tail = BytesBuilder(copy: false);
        if (tailSize > 0) await file.openRead(size, size + tailSize).forEach(tail.add);
        final bytes = tail.takeBytes();
        if (bytes.length == tailSize && _partDigest(image, bytes) == digest) {
          final layout = bytes.isEmpty ? null : MangaImageDescrambleSpec.fromJson(jsonDecode(utf8.decode(bytes)));
          parts.add((name: name, path: file.path, size: size, digest: digest, tail: tailSize, layout: layout));
          layoutBytes += tailSize;
          continue;
        }
      }
      await file.delete();
    }
    return parts;
  },
);

Uint8List _metadata(int pages) =>
    utf8.encode('<?xml version="1.0" encoding="UTF-8"?><ComicInfo><PageCount>$pages</PageCount></ComicInfo>');

String _layoutText(Uint8List data) {
  final text = utf8.decode(data);
  if (RegExp(r'[\[{,]').allMatches(text).skip(1 << 18).isNotEmpty) throw _corrupt;
  return text;
}

// 只持久化按页序排列的规范化声明。旧章节没有此条目，原图与 ComicInfo 均保持原样。
Future<List<MangaImageDescrambleSpec?>> _readLayouts(MangaRequest request, Uint8List data, String revision, int count) =>
    MangaNativeImageService.run(request, (bridge) {
      if (revision.isNotEmpty && !revision.endsWith(':${sha256.convert(data)}')) throw _corrupt;
      final decoded = jsonDecode(_layoutText(data));
      if (decoded case {'v': 1, 'pages': final List<Object?> pages} when pages.length == count) {
        return [for (final value in pages) value == null ? null : MangaImageDescrambleSpec.fromJson(value)];
      }
      throw _corrupt;
    });

/// 原生 writeCbz 的 FFI 桥在写入前复制所有条目。大章逐页流式写 ZIP Store，
/// 避免同时持有两份整章，仍统一交给原生归档读取器复查页序、名称和长度。
Future<void> _pack(
  MangaRequest request, String path, List<_Part> parts, bool cbz, bool native, MangaPageLayouts? layouts,
) =>
    MangaNativeImageService.run(request, (bridge) async {
      // 动态布局在逐页取图后才完整，发布前按离线读回的同一预算检查。
      if (layouts != null) _layoutText(layouts.bytes);
      final entries = <MangaCbzEntry>[];
      final stream = cbz && !native ? (ZipFileEncoder()..create(path, level: ZipFileEncoder.store)) : null;
      if (!cbz) await Directory(path).create();
      try {
        for (final part in parts) {
          if (bridge.isCancelled) throw _cancelled;
          final source = File(part.path);
          final raw = await readLocalFile(source, _pageLimit + MangaOfflineStore.maxStagedLayoutBytes);
          if (raw.length != part.size + part.tail) throw _corrupt;
          final bytes = Uint8List.sublistView(raw, 0, part.size);
          final tail = Uint8List.sublistView(raw, part.size);
          if (_partDigest(sha256.convert(bytes).toString(), tail) != part.digest) throw _corrupt;
          if (!cbz) {
            await File(p.join(path, part.name)).writeAsBytes(bytes, flush: true);
          } else if (stream != null) {
            stream.addArchiveFile(ArchiveFile.bytes(part.name, bytes));
          } else {
            entries.add((name: part.name, data: bytes));
          }
        }
        if (layouts != null) {
          final bytes = layouts.bytes;
          if (!cbz) {
            await File(p.join(path, _layoutName)).writeAsBytes(bytes, flush: true);
          } else if (stream != null) {
            stream.addArchiveFile(ArchiveFile.bytes(_layoutName, bytes));
          } else {
            entries.add((name: _layoutName, data: bytes));
          }
        }
        if (!cbz) return;
        final info = _metadata(parts.length);
        if (stream != null) {
          stream.addArchiveFile(ArchiveFile.bytes(_metadataName, info));
        } else {
          entries.add((name: _metadataName, data: info));
          bridge.writeCbz(path, entries);
        }
      } finally {
        await stream?.close();
      }
    });
