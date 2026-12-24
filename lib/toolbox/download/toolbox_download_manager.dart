import 'dart:async';
import 'dart:io';
import 'dart:math' show min;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException, PlatformException;
import 'package:mime/mime.dart';
import 'package:path/path.dart' as path;
import 'package:synchronized/synchronized.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_resource_manager.dart';
import 'package:superxd/toolbox/toolbox_store.dart';
import 'package:superxd/toolbox/toolbox_url.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';

// mime 2.1.0 的文件头表只认 avc1/iso2/isom/mp41/mp42 五种 ftyp 品牌和 ID3、FF FB 开头的 mp3；
// m4a（M4A ）、QuickTime（qt  ）、iso5/iso6/M4V 等 MP4 与无 ID3 且帧头不是 FF FB 的 mp3 都识别不出，默认表查不到时再查这里。
final _supplementalMediaTypes = MimeTypeResolver.empty()
  ..addMagicNumber(
    [0, 0, 0, 0, ...'ftypqt  '.codeUnits],
    'video/quicktime',
    mask: [0, 0, 0, 0, ...List.filled(8, 0xFF)],
  )
  ..addMagicNumber(
    [0, 0, 0, 0, ...'ftyp'.codeUnits],
    'video/mp4',
    mask: [0, 0, 0, 0, ...List.filled(4, 0xFF)],
  )
  // MPEG 音频 Layer III 帧同步：同步位全 1、层位 01，版本与 CRC 位不限（FF E2/E3/F2/F3/FA/FB）。
  ..addMagicNumber([0xFF, 0xE2], 'audio/mpeg', mask: [0xFF, 0xE6]);

class ToolboxDownloadManager extends ChangeNotifier {
  // [人工决策-2026-12-24 17:20:00] 放宽待处理组数与并发。启动、回前台均按任务状态恢复，不因创建满一天取消。
  static const _maxJobs = 100;
  static const _maxTransfers = 6;
  // ToolboxStore.downloads 的读取上限，超过后重启可能把未加载的临时文件视作孤立文件。
  static const _maxRecoveryRows = 1120;

  ToolboxDownloadManager({
    required this.store,
    required this.transfer,
    required this.publisher,
    required this.directory,
    required this.resources,
  });
  final ToolboxStore store;
  final ToolboxTransfer transfer;
  final ToolboxFilePublisher publisher;
  final Directory directory;
  final ToolboxResourceManager resources;
  final _downloads = <String, ToolboxDownload>{};
  final _locks = <String, Lock>{};
  final _enqueueLock = Lock();
  final _pumpLock = Lock();
  final _publishing = Lock();
  final _buffer = <String, ToolboxTransferUpdate>{};
  final _stoppingJobs = <String>{};
  final _pendingLookups = <String>{};
  final _pendingOperations = <Future<void>>{};
  StreamSubscription<ToolboxTransferUpdate>? _subscription;
  bool _closed = false;
  bool _ready = false;
  bool foreground = true;
  List<ToolboxDownload> forTool(String toolId) =>
      _downloads.values.where((item) => item.toolId == toolId).toList()..sort(
        (a, b) => a.terminal != b.terminal
            ? (a.terminal ? 1 : -1)
            : b.createdAt.compareTo(a.createdAt),
      );
  ToolboxDownload? byId(String id) => _downloads[id];
  List<ToolboxDownload> job(String id) =>
      _downloads.values.where((item) => item.jobId == id).toList();
  File file(ToolboxDownload download) =>
      File(path.join(directory.path, download.filename));
  Lock _lock(String id) => _locks.putIfAbsent(id, Lock.new);
  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> _save(ToolboxDownload download) async {
    await store.putDownload(download);
    _downloads[download.id] = download;
    _notify();
  }

  Future<void> initialize() async {
    await directory.create(recursive: true);
    for (final item in await store.downloads()) {
      _downloads[item.id] = item;
    }
    _subscription = transfer.updates.listen((update) {
      if (!_downloads.containsKey(update.id)) return;
      if (!_ready) {
        _buffer[update.id] = update;
        return;
      }
      late final Future<void> operation;
      operation = _onUpdate(update)
          .then((_) => _pump())
          .catchError((Object error, StackTrace stack) {
            campusLog(
              '[ToolboxDownload] action=update errorType=${error.runtimeType}\n$stack',
            );
          })
          .whenComplete(() => _pendingOperations.remove(operation));
      _pendingOperations.add(operation);
    });
    await transfer.initialize();
    await resources.restore();
    for (final snapshot in List<ToolboxDownload>.of(_downloads.values)) {
      final item = _downloads[snapshot.id];
      if (item == null) continue; // 恢复前面的任务时可能已清理过期的终态组。
      if (item.terminal) {
        await _clean(item);
        continue;
      }
      if (item.state == ToolboxDownloadState.cancelling) {
        await _cancelOnRecovery(item);
        continue;
      }
      if ((item.state == ToolboxDownloadState.queued ||
              item.state == ToolboxDownloadState.paused) &&
          !item.submitted) {
        continue;
      }
      if (item.transferring ||
          item.state == ToolboxDownloadState.paused ||
          item.state == ToolboxDownloadState.pausing) {
        await _restoreTransfer(item);
      } else {
        await _save(item.change(state: ToolboxDownloadState.verifying));
        await _onUpdate(
          ToolboxTransferUpdate(item.id, ToolboxDownloadState.verifying),
        );
      }
    }
    _ready = true;
    for (final update in List<ToolboxTransferUpdate>.of(_buffer.values)) {
      await _onUpdate(update);
    }
    _buffer.clear();
    final active = _downloads.values
        .where((item) => !item.terminal)
        .map((item) => item.filename)
        .toSet();
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File && !active.contains(path.basename(entity.path))) {
        await entity.delete();
      }
    }
    await _prune();
    await _pump();
    _notify();
  }

  bool _serviceError(Object error) =>
      campusIsOhos && (error is PlatformException || error is TimeoutException || error is MissingPluginException);

  Future<void> _cancelOnRecovery(ToolboxDownload item) async {
    try {
      await cancel(item.id);
    } catch (error) {
      // cancel 已记下失败原因和取消中状态。鸿蒙系统服务暂不可用时，允许用户稍后手动取消。
      if (!_serviceError(error) || _downloads[item.id]?.state != ToolboxDownloadState.cancelling) rethrow;
    }
  }

  Future<void> _restoreTransfer(ToolboxDownload item) async {
    ToolboxTransferUpdate? update;
    try {
      final buffered = _buffer.remove(item.id);
      // 进程中断时，暂停指令与落库可能只完成一步。普通进度回调不能代替系统当前状态。
      final checkPause = campusIsOhos && !item.transferring;
      update = checkPause ? await transfer.lookup(item.id) : buffered ?? await transfer.lookup(item.id);
    } catch (error, stack) {
      if (!_serviceError(error)) rethrow;
      // 只有系统明确确认丢失时才能清理临时文件。回前台时补查本机状态，不重发下载请求。
      if (!_closed && identical(_downloads[item.id], item)) _pendingLookups.add(item.id);
      campusLog('[ToolboxDownload] action=lookup errorType=${error.runtimeType}\n$stack');
      return;
    }
    if (_closed || !identical(_downloads[item.id], item)) return;
    await _onUpdate(
      update ?? ToolboxTransferUpdate(item.id, ToolboxDownloadState.failed, error: '下载已中断，请重新解析后下载'),
      restoring: campusIsOhos ? item : null,
    );
  }

  // [人工决策-2026-10-10 16:22:46] 下载管理是百宝箱的通用能力，不认识任何工具的数据（以前写死短视频与它的媒体模型）；用户选定「通用化」。
  // 任何工具都可以下载：toolId 决定记录归谁（下载页、清除数据按它分），identity 加每项 id 去重，
  // origin 是工具自己的附加信息（原样存取）。同一批 1–100 项。
  // [人工决策-2026-12-24 17:20:00] 公网媒体可用 HTTP，工具资源仍要求 HTTPS 并核验哈希。
  Future<List<String>> enqueue({
    required String toolId,
    required String title,
    required String identity,
    Map<String, String> origin = const {},
    required List<ToolboxDownloadRequest> items,
  }) => _enqueueLock.synchronized(() async {
    if (items.isEmpty || items.length > 100) {
      throw const ToolboxException('每次请选择1至100项媒体');
    }
    final existing = <String>[];
    final fresh = <ToolboxDownloadRequest>[];
    final selected = <String>{};
    final known = {
      for (final item in _downloads.values)
        if (item.toolId == toolId &&
            item.identity == identity &&
            (!item.terminal || item.state == ToolboxDownloadState.saved))
          item.resourceId: item.id,
    };
    for (final resource in items) {
      toolboxPublicUrl(
        resource.url.toString(),
        httpsOnly: resource.kind == ToolboxDownloadKind.resource,
      );
      if (!selected.add(resource.id)) continue;
      final duplicate = known[resource.id];
      if (duplicate != null) {
        existing.add(duplicate);
      } else {
        fresh.add(resource);
      }
    }
    if (fresh.isEmpty) return existing;
    _checkCapacity(fresh.length);
    await transfer.requestNotifications();
    final groupId = const Uuid().v4();
    final now = DateTime.now().toUtc();
    final additions = <ToolboxDownload>[];
    for (final resource in fresh) {
      final id = const Uuid().v4();
      final item = ToolboxDownload(
        id: id,
        toolId: toolId,
        kind: resource.kind,
        filename: '$id.part',
        createdAt: now,
        updatedAt: now,
        state: ToolboxDownloadState.queued,
        url: resource.url,
        title: title,
        groupId: groupId,
        groupTotal: fresh.length,
        resourceId: resource.id,
        identity: identity,
        origin: origin,
      );
      additions.add(item);
    }
    await store.putDownloads(additions);
    for (final item in additions) {
      _downloads[item.id] = item;
    }
    _notify();
    await _prune();
    await _pump();
    return [...existing, ...additions.map((item) => item.id)];
  });

  Future<String> downloadResource(String toolId) =>
      _enqueueLock.synchronized(() async {
        final spec = resources.specifications[toolId]!;
        final duplicate = _downloads.values
            .where((item) => item.toolId == toolId && !item.terminal)
            .firstOrNull;
        if (duplicate != null) return duplicate.id;
        _checkCapacity(1);
        toolboxPublicUrl(spec.url.toString(), httpsOnly: true);
        await transfer.requestNotifications();
        final id = const Uuid().v4();
        final now = DateTime.now().toUtc();
        await _save(
          ToolboxDownload(
            id: id,
            toolId: toolId,
            kind: ToolboxDownloadKind.resource,
            filename: '$id.part',
            createdAt: now,
            updatedAt: now,
            state: ToolboxDownloadState.queued,
            url: spec.url,
            title: '工具资源',
            resourceVersion: spec.version,
            resourceBytes: spec.bytes,
            resourceHash: spec.sha256,
          ),
        );
        await _pump();
        return id;
      });

  void _checkCapacity(int additions) {
    final pendingJobs = {
      for (final item in _downloads.values)
        if (!item.terminal) item.jobId,
    };
    if (pendingJobs.length >= _maxJobs) {
      throw const ToolboxException('待处理任务已满，请先完成或取消现有任务');
    }
    if (_downloads.length + additions > _maxRecoveryRows) {
      throw const ToolboxException('下载记录已满，请先清理已完成的任务或减少选择');
    }
  }

  int get _activeTransfers => _downloads.values
      .where(
        (item) =>
            item.submitted &&
            (item.transferring ||
                item.state == ToolboxDownloadState.pausing ||
                item.state == ToolboxDownloadState.cancelling),
      )
      .length;

  Future<void> _pump() => _pumpLock.synchronized(() async {
    if (!_ready || _closed) return;
    var count = _activeTransfers;
    if (count >= _maxTransfers) return;
    final queued = _downloads.values
        .where(
          (item) =>
              item.state == ToolboxDownloadState.queued &&
              !item.submitted &&
              !_stoppingJobs.contains(item.jobId),
        )
        .toList();
    for (final snapshot in queued) {
      if (count >= _maxTransfers) break;
      await _lock(snapshot.id).synchronized(() async {
        final item = _downloads[snapshot.id];
        if (item == null ||
            item.state != ToolboxDownloadState.queued ||
            item.submitted) {
          return;
        }
        await _save(item.change(submitted: true));
        try {
          await transfer.enqueue(_downloads[item.id]!);
          count++;
        } catch (error, stack) {
          campusLog(
            '[ToolboxDownload] action=enqueue errorType=${error.runtimeType}\n$stack',
          );
          await _save(
            item.change(
              state: ToolboxDownloadState.failed,
              error: switch (error) {
                TimeoutException() => '启动下载超时，请稍后重试',
                SocketException() => '下载连接失败，请检查网络',
                FileSystemException() => '无法写入下载文件，请检查存储空间',
                _ => '未能启动下载，请重新解析',
              },
              clearUrl: true,
            ),
          );
        }
      });
    }
  });

  Future<void> _onUpdate(ToolboxTransferUpdate update, {ToolboxDownload? restoring}) async {
    if (!_downloads.containsKey(update.id)) return;
    await _lock(update.id).synchronized(() async {
      final previous = _downloads[update.id];
      if (restoring != null && !identical(previous, restoring)) return;
      if (previous == null ||
          previous.terminal ||
          previous.state == ToolboxDownloadState.cancelling) {
        return;
      }
      if (update.state == ToolboxDownloadState.queued ||
          update.state == ToolboxDownloadState.downloading) {
        if (!previous.transferring && restoring == null) return;
        _pendingLookups.remove(update.id);
        final active = previous.change(
          state: update.state,
          progress: update.progress,
          totalBytes: update.totalBytes,
        );
        if (previous.transferring) {
          _downloads[update.id] = active;
          _notify();
        } else {
          await _save(active);
        }
        return;
      }
      _pendingLookups.remove(update.id);
      if (update.state == ToolboxDownloadState.paused) {
        if (previous.transferring ||
            previous.state == ToolboxDownloadState.pausing) {
          await _save(previous.change(state: ToolboxDownloadState.paused));
        }
        return;
      }
      if (update.state == ToolboxDownloadState.verifying) {
        if (previous.state == ToolboxDownloadState.saving ||
            previous.state == ToolboxDownloadState.awaitingSave) {
          return;
        }
        await _finish(
          previous.change(
            state: ToolboxDownloadState.verifying,
            mimeType: update.mimeType,
          ),
        );
      } else {
        await _save(
          previous.change(
            state: update.state,
            error: update.error,
            clearUrl: true,
          ),
        );
        await _clean(previous);
      }
    });
  }

  Future<void> _finish(ToolboxDownload item) async {
    await _save(item);
    try {
      final source = file(item);
      if (!await source.exists() || await source.length() == 0) {
        throw const ToolboxException('下载文件不完整，请重试');
      }
      if (item.kind == ToolboxDownloadKind.resource) {
        final spec = resources.specifications[item.toolId];
        if (spec == null ||
            spec.version != item.resourceVersion ||
            spec.sha256 != item.resourceHash) {
          throw const ToolboxException('资源版本已变更，请重新下载');
        }
        await resources.install(item.toolId, source);
        await _save(
          item.change(
            state: ToolboxDownloadState.installed,
            progress: 1,
            clearUrl: true,
          ),
        );
        await transfer.forget(item.id);
      } else {
        final handle = await source.open();
        late final List<int> header;
        try {
          header = await handle.read(512);
        } finally {
          await handle.close();
        }
        // 只认文件头，不拿 Content-Type 或链接后缀兜底：CDN 常回 octet-stream，错误页也可能带媒体类型，兜底会把错误页当媒体保存。
        final sniffed =
            lookupMimeType('download', headerBytes: header) ??
            _supplementalMediaTypes.lookup('download', headerBytes: header);
        // MP4 容器也装纯音频，音频资源统一按 audio/mp4 导出为 .m4a。
        final mime =
            item.kind == ToolboxDownloadKind.audio && sniffed == 'video/mp4'
            ? 'audio/mp4'
            : sniffed;
        final allowed = switch (item.kind) {
          ToolboxDownloadKind.image => const {
            'image/jpeg',
            'image/png',
            'image/webp',
            'image/gif',
          },
          ToolboxDownloadKind.audio => const {
            'audio/mpeg',
            'audio/mp4',
            'audio/aac',
            'audio/ogg',
            'audio/wav',
          },
          _ => const {
            'video/mp4',
            'video/webm',
            'video/quicktime',
            'video/x-matroska',
            'video/x-msvideo',
          },
        };
        if (mime == null ||
            !allowed.contains(mime) ||
            (item.mimeType != null &&
                (item.mimeType!.contains('text/') ||
                    item.mimeType!.contains('json') ||
                    item.mimeType!.contains('mpegurl')))) {
          throw const ToolboxException('下载结果不是可保存的媒体文件');
        }
        final ready = item.change(
          state: ToolboxDownloadState.awaitingSave,
          mimeType: mime,
          progress: 1,
        );
        await _save(ready);
        await transfer.forget(item.id);
        if (foreground) await _publish(ready);
      }
    } catch (error, stack) {
      campusLog(
        '[ToolboxDownload] action=finish errorType=${error.runtimeType}\n$stack',
      );
      await _save(
        item.change(
          state: ToolboxDownloadState.failed,
          error: error is ToolboxException ? error.message : '文件处理失败，请重试',
          clearUrl: true,
        ),
      );
      await _clean(item);
    }
    await _prune();
  }

  // 与 _onUpdate→_finish→_publish 持同一把逐项锁：排队中再点保存会等前一次导出结束，再按最新状态判断，不会重复导出或把已保存回退。
  Future<void> save(String id) => _lock(id).synchronized(() async {
    final item = _downloads[id];
    if (item?.state == ToolboxDownloadState.awaitingSave) await _publish(item!);
  });
  Future<void> _publish(
    ToolboxDownload item,
  ) => _publishing.synchronized(() async {
    if (!foreground) return;
    await _save(item.change(state: ToolboxDownloadState.saving));
    try {
      final extension = switch (item.mimeType) {
        'video/webm' => 'webm',
        'video/quicktime' => 'mov',
        'video/x-matroska' => 'mkv',
        'video/x-msvideo' => 'avi',
        'image/jpeg' => 'jpg',
        'image/png' => 'png',
        'image/webp' => 'webp',
        'image/gif' => 'gif',
        'audio/mpeg' => 'mp3',
        'audio/mp4' => 'm4a',
        'audio/aac' => 'aac',
        'audio/ogg' => 'ogg',
        'audio/wav' => 'wav',
        _ => 'mp4',
      };
      final uri = await publisher.publish(
        id: item.id,
        source: file(item).path,
        filename: 'SuperXD_${item.id}.$extension',
        mimeType: item.mimeType!,
      );
      // 导出没交回文件地址（平台通道的返回值，按外部输入对待）；带上错误才归为需用户重试，无错误的待保存会显示成排队等待。
      if (uri == null) {
        await _save(
          item.change(
            state: ToolboxDownloadState.awaitingSave,
            error: '保存未完成，可重试保存',
          ),
        );
        return;
      }
      await _save(
        item.change(
          state: ToolboxDownloadState.saved,
          savedUri: uri,
          clearUrl: true,
        ),
      );
      campusLog('[ToolboxDownload] action=saved');
    } catch (error, stack) {
      campusLog(
        '[ToolboxDownload] action=publish errorType=${error.runtimeType}\n$stack',
      );
      await _save(
        item.change(
          state: ToolboxDownloadState.awaitingSave,
          error: '保存未完成，可重试保存',
        ),
      );
      return;
    }
    try {
      await _clean(item);
    } catch (error, stack) {
      campusLog(
        '[ToolboxDownload] action=clean_saved errorType=${error.runtimeType}\n$stack',
      );
    }
  });

  Future<void> resume() async {
    foreground = true;
    for (final item in List<ToolboxDownload>.of(_downloads.values)) {
      if (item.state == ToolboxDownloadState.cancelling) continue;
      if (_pendingLookups.remove(item.id)) {
        if (identical(_downloads[item.id], item)) await _restoreTransfer(item);
        continue;
      }
      if (item.state == ToolboxDownloadState.awaitingSave) await save(item.id);
    }
    await _pump();
  }

  Future<void> pauseTask(String id) async {
    await _lock(id).synchronized(() async {
      final item = _downloads[id];
      if (item == null || !item.transferring) return;
      if (!item.submitted) {
        await _save(item.change(state: ToolboxDownloadState.paused));
        return;
      }
      await _save(item.change(state: ToolboxDownloadState.pausing));
      if (!await transfer.pause(id)) {
        await _save(item);
        throw const ToolboxException('该资源不支持暂停，可取消后重新解析');
      }
      await _save(item.change(state: ToolboxDownloadState.paused));
    });
    await _pump();
  }

  Future<void> resumeTask(String id) async {
    await _pumpLock.synchronized(
      () => _lock(id).synchronized(() async {
        final item = _downloads[id];
        if (item == null || item.state != ToolboxDownloadState.paused) return;
        if (!item.submitted) {
          await _save(item.change(state: ToolboxDownloadState.queued));
          return;
        }
        if (_activeTransfers >= _maxTransfers) {
          throw const ToolboxException('已有 $_maxTransfers 个传输任务，请稍后继续');
        }
        if (!await transfer.resume(id)) {
          throw const ToolboxException('无法继续下载，请重新解析');
        }
        await _save(item.change(state: ToolboxDownloadState.queued));
      }),
    );
    await _pump();
  }

  Future<void> cancel(String id, {bool dispatch = true}) async {
    await _lock(id).synchronized(() async {
      final item = _downloads[id];
      if (item == null || item.terminal) return;
      _pendingLookups.remove(item.id);
      await _save(item.change(state: ToolboxDownloadState.cancelling));
      try {
        if (item.submitted) await transfer.cancel(id);
        await _clean(item);
        await _save(
          item.change(state: ToolboxDownloadState.cancelled, clearUrl: true),
        );
      } catch (error, stack) {
        campusLog(
          '[ToolboxDownload] action=cancel errorType=${error.runtimeType}\n$stack',
        );
        await _save(
          item.change(
            state: ToolboxDownloadState.cancelling,
            error: '任务仍在停止，请重试取消',
          ),
        );
        rethrow;
      }
    });
    if (dispatch) await _pump();
  }

  Future<void> cancelJob(String groupId) async {
    _stoppingJobs.add(groupId);
    try {
      for (final item in job(groupId).where((item) => !item.terminal)) {
        await cancel(item.id, dispatch: false);
      }
    } finally {
      _stoppingJobs.remove(groupId);
    }
    await _pump();
  }

  Future<void> deleteJob(String groupId) => _enqueueLock.synchronized(() async {
    final items = job(groupId);
    if (items.any((item) => !item.terminal)) {
      throw const ToolboxException('请先取消进行中的任务');
    }
    for (final item in items) {
      await _lock(item.id).synchronized(() async {
        await _clean(item);
        await store.removeDownload(item.id);
        _downloads.remove(item.id);
      });
      _locks.remove(item.id);
    }
    _notify();
  });
  // 清除一个工具的下载数据：先取消进行中的，再删掉它全部下载记录与未导出的临时文件；已导出到公共目录的文件归用户，不动。
  // 按需资源的安装记录不在其列（卸载资源另走 uninstall）。
  Future<void> clearTool(String toolId) => _enqueueLock.synchronized(() async {
    final items = [for (final item in forTool(toolId)) if (item.kind != ToolboxDownloadKind.resource) item];
    for (final item in items.where((item) => !item.terminal)) {
      await cancel(item.id, dispatch: false);
    }
    for (final item in items) {
      await _lock(item.id).synchronized(() => _clean(item));
      _downloads.remove(item.id);
      _locks.remove(item.id);
    }
    await _removeRecords(items);
    _notify();
    await _pump();
  });
  Future<void> uninstall(String toolId) => _enqueueLock.synchronized(() async {
    for (final item in forTool(toolId).where((item) => !item.terminal)) {
      await cancel(item.id, dispatch: false);
    }
    await resources.uninstall(toolId);
    _notify();
    await _pump();
  });
  Future<void> open(String id) async {
    final item = _downloads[id]!;
    try {
      await publisher.open(item.savedUri!, item.mimeType!);
    } catch (error, stack) {
      campusLog(
        '[ToolboxDownload] action=open errorType=${error.runtimeType}\n$stack',
      );
      throw const ToolboxException('本地文件无法打开，可在下载管理删除记录后重新下载');
    }
  }

  Future<void> _clean(ToolboxDownload item) async {
    final source = file(item);
    if (await source.exists()) await source.delete();
    await transfer.forget(item.id);
  }

  // 旧版 SQLite 的单条语句可能只支持 999 个绑定参数，批量清理按片传给 IN 查询。
  Future<void> _removeRecords(List<ToolboxDownload> items) async {
    const batch = 500;
    for (var start = 0; start < items.length; start += batch) {
      final end = min(start + batch, items.length);
      await store.removeDownloads([for (var i = start; i < end; i++) items[i].id]);
    }
  }

  Future<void> _prune() async {
    final groups = <String, List<ToolboxDownload>>{};
    for (final item in _downloads.values) {
      groups.putIfAbsent(item.jobId, () => []).add(item);
    }
    final done =
        groups.values
            .where((items) => items.every((item) => item.terminal))
            .toList()
          ..sort((a, b) => b.first.updatedAt.compareTo(a.first.updatedAt));
    var retained = 0;
    final obsolete = <ToolboxDownload>[];
    final cutoff = DateTime.now().toUtc().subtract(const Duration(days: 30));
    for (final items in done) {
      retained += items.length;
      if (retained > 100 ||
          items.every((item) => item.updatedAt.isBefore(cutoff))) {
        obsolete.addAll(items);
      }
    }
    for (final item in obsolete) {
      await _clean(item);
      _downloads.remove(item.id);
      _locks.remove(item.id);
    }
    await _removeRecords(obsolete);
  }

  Future<void> close() async {
    _closed = true;
    await _subscription?.cancel();
    await Future.wait(_pendingOperations);
    await transfer.close();
    super.dispose();
  }
}
