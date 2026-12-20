import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/local/manga_local_cover.dart';
import 'package:superxd/local/manga_local_source.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

const _cancelled = MangaNativeException(MangaNativeStatus.cancelled);
const _limit = MangaNativeException(MangaNativeStatus.limitExceeded);
const _maxFrameBytes = 48 << 20;
const _maxIdleFrames = 2;

/// 工作区拥有所有开页任务和句柄，先停工作 isolate 再回收归档副本。
final class MangaReaderCodec {
  MangaReaderCodec(this._cache);

  final Directory _cache;
  final _active = <_ReaderPage>{};
  final _idleFrames = <_ReaderPage>{};
  Future<void>? _closing;

  // 只淘汰无人等待的共享帧，不关闭供回滚复用的归档租约。
  void _retainFrame(_ReaderPage page) {
    _idleFrames.add(page);
    if (_idleFrames.length > _maxIdleFrames) {
      final oldest = _idleFrames.first;
      _idleFrames.remove(oldest);
      oldest._frame = null;
    }
  }

  Future<MangaReaderPageHandle> open(MangaLocalPage page, MangaRequest request, {Future<void> Function()? onClose}) =>
      _open(page, request, onClose);

  @visibleForTesting
  Object? debugFrame(MangaReaderPageHandle page) => (page as _ReaderPage)._frame;

  Future<_ReaderPage> _open(MangaLocalPage page, MangaRequest request, Future<void> Function()? onClose) async {
    if (_closing != null) {
      await onClose?.call();
      throw _cancelled;
    }
    final handle = _ReaderPage(this, page, request.sessionGeneration, request.authorizationGeneration, onClose);
    _active.add(handle);
    _watch(request.cancel, WeakReference(handle));
    try {
      await handle._prepare(request);
      if (handle._closing != null) throw _cancelled;
      if (page.resolve != null && handle._lease == null) handle._onlineSource = page;
      return handle;
    } catch (_) {
      await handle.close();
      rethrow;
    }
  }

  static void _watch(Future<void> cancel, WeakReference<_ReaderPage> handle) {
    Future<void> stop() async {
      try {
        await handle.target?.close();
      } catch (error, stack) {
        campusLog('[MangaReaderCodec] action=release errorType=${error.runtimeType}\n$stack');
      }
    }

    unawaited(cancel.then((_) => stop(), onError: (Object _) => stop()));
  }

  /// 文件仅在这个回调内可用。设封面或导出时也按内容探测格式。
  Future<T> withPageFile<T>(
    MangaLocalPage page,
    MangaRequest request,
    Future<T> Function(File file, String extension, MangaReaderPageProbe probe) action, {
    Future<void> Function()? onClose,
  }) async {
    // 只借同一份章节清单、同一授权下已解析的在线原图。持有到复制结束，
    // 不因导出再向图源请求一次，也不把无痕页写回读图缓存。
    if (page.resolve != null && _closing == null) {
      final live = _active.where((handle) =>
          identical(handle._onlineSource, page) && handle._closing == null &&
          handle._authorization == request.authorizationGeneration).lastOrNull;
      if (live != null) {
        final task = _Task();
        live._tasks.add(task);
        try {
          await live._page.check();
          final file = live._page.file;
          final current = await MangaNativeImageService.probeLocalFile(request, file.path);
          if (current.revision != live._fileRevision) throw const MangaNativeException(MangaNativeStatus.notFound);
          return await action(file, mangaImageExtension(live._format), live.probe);
        } finally {
          live._tasks.remove(task);
          task.done.complete();
          await onClose?.call();
        }
      }
    }
    final handle = await _open(page, request, onClose);
    try {
      return await handle._run(request, (job) async {
        final lease = handle._lease;
        final file = lease == null ? handle._page.file : handle._archive.resolvePage(job, lease);
        return action(file, mangaImageExtension(handle._format), handle.probe);
      });
    } finally {
      await handle.close();
    }
  }

  Future<void> close() => _closing ??= _shutdown();

  Future<void> _shutdown() async {
    await Future.wait([for (final page in _active) page.close()]);
  }
}

final class _Task {
  final cancel = Completer<void>();
  final done = Completer<void>();

  void stop() {
    if (!cancel.isCompleted) cancel.complete();
  }

  // 取消信号也可能以错误结束。先接住它，避免文件校验尚未返回时产生未处理的异步错误。
  static void watch(Future<void> signal, WeakReference<_Task> task) {
    void stop() => task.target?.stop();
    unawaited(signal.then((_) => stop(), onError: (Object _) => stop()));
  }
}

/// 整帧由页面持有。各块独立取消，最后一块停止等待时才停原生解码。
final class _Frame {
  _Frame(this.sample);

  final int sample;
  final task = _Task();
  late final Future<MangaDecodedTile> result;
  int readers = 0;
}

final class _ReaderPage implements MangaReaderPageHandle {
  _ReaderPage(this._owner, this._page, this._session, this._authorization, this._onClose);

  final Future<void> Function()? _onClose;

  final MangaReaderCodec _owner;
  MangaLocalPage? _onlineSource;
  MangaLocalPage _page;
  final int _session;
  final int _authorization;
  final _tasks = <_Task>{};
  late final MangaNativeArchiveAdapter _archive = MangaNativeArchiveAdapter(
    resolveArchive: (_, _) => _page.file,
    temporaryDirectory: _owner._cache,
  );
  PageLease? _lease;
  _Frame? _frame;
  late final String _fileRevision;
  Future<void>? _closing;
  late final MangaNativeFormat _format;

  @override
  late final MangaReaderPageProbe probe;

  Future<void> _prepare(MangaRequest request) async {
    final info = await _run(request, (job) async {
      if (_page.resolve case final resolve?) {
        _page = await resolve(job);
        if (_closing != null) throw _cancelled;
      }
      await _page.check();
      final entry = _page.entryId;
      if (entry != null) {
        // 提取结束后归档副本由句柄持有，取消单块不会提前删文件。
        final lease = await _archive.open(
          job, 'chapter', entry, maxBytes: _archive.limits.maxEntryBytes, computeDigest: false,
        );
        _lease = lease;
        return _archive.imageInfo(job, lease);
      }
      final result = await MangaNativeImageService.probeLocalFile(job, _page.file.path);
      _fileRevision = result.revision;
      return result.info;
    });
    try {
      _page.descramble?.validateDimensions(info.width, info.height);
    } on FormatException {
      throw const MangaRemoteException('漫画页分块与图像尺寸不符', code: MangaErrorCode.corrupt);
    }
    _format = info.format;
    probe = MangaReaderPageProbe(
      width: info.width,
      height: info.height,
      exifOrientation: info.exifOrientation,
      mode: switch (info.mode) {
        MangaNativeDecodeMode.region => MangaDecodeMode.region,
        MangaNativeDecodeMode.scanline => MangaDecodeMode.scanline,
        MangaNativeDecodeMode.boundedFull => MangaDecodeMode.boundedFull,
      },
    );
  }

  /// 每次取剩余时限，排队和工作 isolate 共用。瓦片本身及其页面均能中止本次任务。
  Future<T> _run<T>(
    MangaRequest request,
    Future<T> Function(MangaRequest job) action, {
    bool tile = false,
    _Task? shared,
  }) async {
    if (_closing != null) throw _cancelled;
    if (request.sessionGeneration != _session || request.authorizationGeneration != _authorization) {
      throw const MangaNativeException(MangaNativeStatus.notFound);
    }
    final task = shared ?? _Task();
    if (tile) _Task.watch(request.cancel, WeakReference(task));
    final job = MangaRequest(
      requestId: request.requestId,
      sessionGeneration: _session,
      authorizationGeneration: _authorization,
      purpose: request.purpose,
      userInitiated: request.userInitiated,
      incognito: request.incognito,
      forceRefresh: request.forceRefresh,
      // 共享任务由每个等待者按自己的剩余时限退出，首块超时不能中断后续块。
      timeout: shared == null ? request.remaining : const Duration(seconds: 30),
      cancel: task.cancel.future,
    );
    _tasks.add(task);
    try {
      final value = await action(job);
      if (tile && task.cancel.isCompleted) throw _cancelled;
      return value;
    } finally {
      _tasks.remove(task);
      task.done.complete();
    }
  }

  @override
  Future<MangaReaderTilePixels> decodeTile(MangaReaderTileSpec spec, MangaRequest request) =>
      _run(request, (job) async {
        final tile = _tileRequest(spec, probe);
        if (job.remaining == Duration.zero) throw TimeoutException('漫画瓦片解码超时');
        // 整页底图直接交付，不切片，也不挤掉缩放时复用的高清帧。
        if (probe.mode == MangaDecodeMode.boundedFull && !_isBaseTile(spec, probe)) {
          final sample = spec.sampleSize;
          final width = 1 + (probe.width - 1) ~/ sample;
          final height = 1 + (probe.height - 1) ~/ sample;
          final bytes = width * height * 4;
          // 普通 JPEG 按全图缩放后取整。其它格式和重排按瓦片原点采样，
          // 非对齐时整帧不含所需样点，仍交原生按原坐标解码。
          final aligned = tile.x % sample == 0 && tile.y % sample == 0;
          final scaledJpeg = _format == MangaNativeFormat.jpeg && _page.descramble == null;
          if (bytes <= _maxFrameBytes && (aligned || scaledJpeg)) {
            if (_frame?.sample != sample) _frame = null;
            final frame = _frame ??= _startFrame(job, tile, bytes);
            return _slice(await _readFrame(job, frame), spec);
          }
        }
        final result = await _decode(job, tile);
        return MangaReaderTilePixels(
          pixels: result.pixels,
          width: result.width,
          height: result.height,
          stride: result.stride,
        );
      }, tile: true);

  Future<MangaDecodedTile> _decode(MangaRequest job, MangaTileRequest tile) async {
    final lease = _lease;
    if (lease != null) {
      return _archive.images.decodeTile(job, lease, tile, giant: probe.giant, descramble: _page.descramble);
    }
    await _page.check();
    return MangaNativeImageService.decodeTileFile(
      job,
      _page.file.path,
      tile,
      revision: _fileRevision,
      giant: probe.giant,
      descramble: _page.descramble,
    );
  }

  _Frame _startFrame(MangaRequest job, MangaTileRequest tile, int bytes) {
    final frame = _Frame(tile.sampleSize);
    final full = MangaTileRequest(
      x: 0,
      y: 0,
      width: probe.width,
      height: probe.height,
      sampleSize: tile.sampleSize,
      premultiplyAlpha: true,
      maxOutputBytes: bytes,
      maxWorkingBytes: tile.maxWorkingBytes,
    );
    frame.result = _run(job, (request) => _decode(request, full), shared: frame.task);
    return frame;
  }

  Future<MangaDecodedTile> _readFrame(MangaRequest job, _Frame frame) async {
    _owner._idleFrames.remove(this);
    frame.readers++;
    try {
      final result = await Future.any([
        frame.result,
        job.cancel.then<MangaDecodedTile>((_) => throw _cancelled),
      ]).timeout(job.remaining);
      if (_closing != null) throw _cancelled;
      return result;
    } catch (_) {
      if (frame.readers == 1) {
        if (identical(_frame, frame)) _frame = null;
        if (!frame.task.done.isCompleted) frame.task.stop();
      }
      rethrow;
    } finally {
      frame.readers--;
      if (frame.readers == 0 && identical(_frame, frame)) _owner._retainFrame(this);
    }
  }

  @override
  Future<void> close() => _closing ??= _shutdown();

  Future<void> _shutdown() async {
    _owner._idleFrames.remove(this);
    _frame = null;
    for (final task in _tasks) {
      task.stop();
    }
    try {
      await Future.wait([for (final task in _tasks) task.done.future]);
      await _lease?.close();
    } finally {
      try {
        await _page.release?.call();
      } finally {
        _owner._active.remove(this);
        await _onClose?.call();
      }
    }
  }
}

MangaReaderTilePixels _slice(MangaDecodedTile frame, MangaReaderTileSpec spec) {
  final x = spec.source.x ~/ spec.sampleSize;
  final y = spec.source.y ~/ spec.sampleSize;
  final width = spec.outputWidth;
  final height = spec.outputHeight;
  if (x + width > frame.width || y + height > frame.height) {
    throw const MangaNativeException(MangaNativeStatus.corrupt);
  }
  final stride = width * 4;
  final pixels = Uint8List(stride * height);
  var offset = y * frame.stride + x * 4;
  for (var row = 0; row < height; row++, offset += frame.stride) {
    pixels.setRange(row * stride, (row + 1) * stride, frame.pixels, offset);
  }
  return MangaReaderTilePixels(pixels: pixels, width: width, height: height, stride: stride);
}

bool _isBaseTile(MangaReaderTileSpec spec, MangaReaderPageProbe probe) =>
    !probe.giant && spec.source == (x: 0, y: 0, width: probe.width, height: probe.height);

MangaTileRequest _tileRequest(MangaReaderTileSpec spec, MangaReaderPageProbe probe) {
  final rect = spec.source;
  if (!const {1, 2, 4, 8}.contains(spec.sampleSize) ||
      rect.x < 0 ||
      rect.y < 0 ||
      rect.width <= 0 ||
      rect.height <= 0 ||
      rect.width > probe.width - rect.x ||
      rect.height > probe.height - rect.y) {
    throw const MangaNativeException(MangaNativeStatus.invalidArgument);
  }
  if (probe.giant && probe.mode == MangaDecodeMode.boundedFull) throw _limit;
  if (_isBaseTile(spec, probe)) {
    if (spec.outputWidth > 2048 || spec.outputHeight > 2048 || spec.byteLength > (16 << 20)) throw _limit;
  } else if (spec.outputWidth > 1024 ||
      spec.outputHeight > 1024 ||
      (spec.outputWidth > 514 && spec.outputHeight > 514)) {
    // 常规网格含一圈保护边，窄条带单边至多 1024。
    throw _limit;
  }
  return MangaTileRequest(
    x: rect.x,
    y: rect.y,
    width: rect.width,
    height: rect.height,
    sampleSize: spec.sampleSize,
    premultiplyAlpha: true,
    maxOutputBytes: spec.byteLength,
    // 渐进 JPEG 先核对原图 RGBA，再按同一上限分配 DCT 系数。
    maxWorkingBytes: probe.maxWorkingBytes,
  );
}
