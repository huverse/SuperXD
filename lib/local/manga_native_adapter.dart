import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:pool/pool.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';
import 'package:uuid/uuid.dart';

const _cancelled = MangaNativeException(MangaNativeStatus.cancelled);
const _notFound = MangaNativeException(MangaNativeStatus.notFound);

// 归档与解码共享上限。排队期间取消立即返回，已进入 C 的操作等 worker 退出再释放资源。
final _slots = Pool(2);

final class _Job {
  final _worker = MangaNativeWorker();
  final _ready = Completer<PoolResource>();
  Exception? _stopped;

  void _stop(Exception reason) {
    _stopped ??= reason;
    _worker.cancel();
    if (!_ready.isCompleted) _ready.completeError(_stopped!);
  }

  void _acquired(PoolResource slot) {
    if (_ready.isCompleted) {
      slot.release();
    } else {
      _ready.complete(slot);
    }
  }

  Future<T> run<T>(MangaRequest request, FutureOr<T> Function(MangaNativeBridge) work) async {
    final timeout = TimeoutException('漫画原生任务超时');
    final remaining = request.remaining;
    if (remaining == Duration.zero) throw timeout;
    final timer = Timer(remaining, () => _stop(timeout));
    _watchCancellation(request.cancel, WeakReference(this));
    unawaited(_slots.request().then(_acquired, onError: _ready.completeError));
    PoolResource? slot;
    try {
      slot = await _ready.future;
      if (request.remaining == Duration.zero) throw timeout;
      final result = await _worker.run(work);
      if (_stopped != null) throw _stopped!;
      if (request.remaining == Duration.zero) throw timeout;
      return result;
    } on MangaNativeException {
      if (_stopped != null) throw _stopped!;
      rethrow;
    } finally {
      timer.cancel();
      slot?.release();
    }
  }

  // 请求可跨多页共用，取消监听不应让已完成的任务常驻。
  static void _watchCancellation(Future<void> cancel, WeakReference<_Job> job) {
    void stop() => job.target?._stop(_cancelled);
    unawaited(cancel.then((_) => stop(), onError: (Object _) => stop()));
  }
}

/// 只接受宿主在当前授权代次内解析出的归档文件。临时目录由应用私有缓存提供。
final class MangaNativeArchiveAdapter implements MangaArchivePort {
  MangaNativeArchiveAdapter({
    required this._resolveArchive,
    required this._temporaryDirectory,
    this.limits = const MangaArchiveLimits(),
  });

  final File Function(MangaRequest request, String archiveHandle) _resolveArchive;
  final Directory _temporaryDirectory;
  final MangaArchiveLimits limits;
  final _active = <String, ({PageLease lease, int session, File file, String archiveHandle, String archivePath})>{};

  late final images = MangaNativeImageService(resolvePage: _resolvePage);

  File _resolvePage(MangaRequest request, PageLease page) {
    final item = _active[page.opaqueHandle];
    if (item == null || !identical(page, item.lease) || item.session != request.sessionGeneration) {
      throw _notFound;
    }
    _checkArchive(request, item.archiveHandle, item.archivePath);
    return item.file;
  }

  void _checkArchive(MangaRequest request, String handle, String expectedPath) {
    if (_resolveArchive(request, handle).path != expectedPath) throw _notFound;
  }

  @override
  Future<MangaBatch<MangaArchiveEntry>> list(MangaRequest request, String archiveHandle, {String? cursor}) async {
    if (cursor != null) {
      throw const MangaNativeException(MangaNativeStatus.invalidArgument);
    }
    final path = _resolveArchive(request, archiveHandle).path;
    final batch = await _list(request, path, limits);
    _checkArchive(request, archiveHandle, path);
    return batch;
  }

  @override
  Future<PageLease> open(MangaRequest request, String archiveHandle, String entryId, {required int maxBytes}) async {
    if (maxBytes <= 0) {
      throw const MangaNativeException(MangaNativeStatus.limitExceeded);
    }
    final path = _resolveArchive(request, archiveHandle).path;
    final pageLimits = MangaArchiveLimits(
      maxEntries: limits.maxEntries,
      maxEntryNameBytes: limits.maxEntryNameBytes,
      maxEntryBytes: limits.maxEntryBytes,
      maxTotalUncompressedBytes: limits.maxTotalUncompressedBytes,
      maxExtractBytes: maxBytes.clamp(1, limits.maxExtractBytes ?? limits.maxEntryBytes),
    );
    if (request.remaining == Duration.zero) throw TimeoutException('漫画原生任务超时');
    final directory = await _temporaryDirectory.createTemp('manga-');
    final file = File(p.join(directory.path, 'page'));
    try {
      final info = await _extract(request, path, entryId, file.path, pageLimits);
      _checkArchive(request, archiveHandle, path);
      final handle = const Uuid().v4();
      final lease = PageLease(
        opaqueHandle: handle,
        mime: info.mime,
        length: info.length,
        digest: info.digest,
        generation: request.authorizationGeneration,
        release: () async {
          _active.remove(handle);
          await directory.delete(recursive: true);
        },
      );
      _active[handle] = (
        lease: lease,
        session: request.sessionGeneration,
        file: file,
        archiveHandle: archiveHandle,
        archivePath: path,
      );
      _releaseOnCancel(request.cancel, WeakReference(lease));
      return lease;
    } catch (_) {
      try {
        await directory.delete(recursive: true);
      } catch (error, stack) {
        campusLog('[MangaNative] action=cleanup errorType=${error.runtimeType}\n$stack');
      }
      rethrow;
    }
  }

  /// 仅供本机导入器读取有界的 ComicInfo 和封面，租约和文件路径都不外传。
  Future<Uint8List> readEntry(
    MangaRequest request,
    String archiveHandle,
    String entryId, {
    required int maxBytes,
  }) async {
    final lease = await open(request, archiveHandle, entryId, maxBytes: maxBytes);
    try {
      final bytes = await _resolvePage(request, lease).readAsBytes();
      _resolvePage(request, lease);
      if (request.remaining == Duration.zero) throw TimeoutException('漫画原生任务超时');
      return bytes;
    } finally {
      await lease.close();
    }
  }

  static void _releaseOnCancel(Future<void> cancel, WeakReference<PageLease> lease) {
    Future<void> release() async {
      try {
        await lease.target?.close();
      } catch (error, stack) {
        campusLog('[MangaNative] action=release errorType=${error.runtimeType}\n$stack');
      }
    }

    unawaited(cancel.then((_) => release(), onError: (Object _) => release()));
  }
}

// 只向 worker 传值对象，避免闭包捕获包含 UI、Future 或其他租约的宿主。
Future<MangaBatch<MangaArchiveEntry>> _list(MangaRequest request, String path, MangaArchiveLimits limits) =>
    _Job().run(request, (bridge) {
      final revision = _revision(path);
      final entries = bridge.listFile(path, limits: limits);
      if (_revision(path) != revision) throw _notFound;
      return MangaBatch<MangaArchiveEntry>(
        items: entries.map((entry) => (entryId: '$revision-${entry.index}', displayName: entry.name, size: entry.size)),
        complete: true,
        revision: revision,
      );
    });

// 归档句柄由宿主校验。版本只用于拒绝重新列出前已变化的条目，不作为授权凭证。
String _revision(String path) {
  final stat = FileStat.statSync(path);
  if (stat.type != FileSystemEntityType.file) throw _notFound;
  return sha256
      .convert(utf8.encode('$path\x00${stat.size}/${stat.modified.toUtc()}/${stat.changed.toUtc()}'))
      .toString();
}

typedef _PageInfo = ({String mime, String digest, int length});

Future<_PageInfo> _extract(
  MangaRequest request,
  String path,
  String entryId,
  String destination,
  MangaArchiveLimits limits,
) => _Job().run(request, (bridge) async {
  final revision = _revision(path);
  if (!entryId.startsWith('$revision-') || entryId.length > revision.length + 11) {
    throw _notFound;
  }
  final index = int.tryParse(entryId.substring(revision.length + 1), radix: 10);
  if (index == null || index < 0 || index >= limits.maxEntries || entryId != '$revision-$index') {
    throw _notFound;
  }
  final length = bridge.extractEntryToFile(path, index, destination, limits: limits);
  if (_revision(path) != revision) throw _notFound;
  final digest = await sha256
      .bind(
        File(destination).openRead().map((chunk) {
          if (bridge.isCancelled) throw _cancelled;
          return chunk;
        }),
      )
      .first;
  final mime = length == 0 ? 'application/octet-stream' : _pageMime(bridge, destination);
  return (length: length, digest: digest.toString(), mime: mime);
});

// 归档可含 ComicInfo.xml 等元数据。只有魔数未识别时交付通用类型，损坏图像仍报错。
String _pageMime(MangaNativeBridge bridge, String destination) {
  try {
    return switch (bridge.probeFile(destination).format) {
      MangaNativeFormat.jpeg => 'image/jpeg',
      MangaNativeFormat.png => 'image/png',
      MangaNativeFormat.webp => 'image/webp',
      MangaNativeFormat.jp2 => 'image/jp2',
      MangaNativeFormat.avif => 'image/avif',
      MangaNativeFormat.jxl => 'image/jxl',
      _ => throw const MangaNativeException(MangaNativeStatus.unsupported),
    };
  } on MangaNativeException catch (error) {
    if (error.status != MangaNativeStatus.unsupported) rethrow;
    return 'application/octet-stream';
  }
}

/// M2 上传纹理前的只读页面解码服务，输出由 Dart 持有的 RGBA8888 瓦片。
final class MangaNativeImageService {
  const MangaNativeImageService({required this._resolvePage});

  final File Function(MangaRequest request, PageLease page) _resolvePage;

  Future<MangaNativeImageInfo> probe(MangaRequest request, PageLease page) =>
      _read(request, page, (bridge, path) => bridge.probeFile(path));

  Future<MangaDecodedTile> decodeTile(MangaRequest request, PageLease page, MangaTileRequest tile) =>
      _read(request, page, (bridge, path) => bridge.decodeTileFile(path, tile));

  Future<T> _read<T>(MangaRequest request, PageLease page, T Function(MangaNativeBridge, String) read) async {
    if (page.generation != request.authorizationGeneration) throw _notFound;
    final path = _resolvePage(request, page).path;
    final value = await _Job().run(request, (bridge) => read(bridge, path));
    if (_resolvePage(request, page).path != path) throw _notFound;
    return value;
  }
}
