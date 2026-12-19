@DefaultAsset('package:superxd_manga_native/superxd_manga_native.dart')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

part 'src/bindings.dart';
part 'src/types.dart';

/// 单次任务。取消只写原子标志，等 worker 退出后才释放共享内存。
final class MangaNativeWorker implements Finalizable {
  bool _started = false;
  bool _cancelled = false;
  Pointer<Int32> _flag = nullptr;

  void cancel() {
    _cancelled = true;
    if (_flag != nullptr) _cancel(_flag);
  }

  Future<T> run<T>(FutureOr<T> Function(MangaNativeBridge) work) async {
    if (_started) throw StateError('任务已运行');
    _started = true;
    if (_cancelled) {
      throw const MangaNativeException(MangaNativeStatus.cancelled);
    }
    _flag = calloc<Int32>();
    try {
      return await _run(work, _flag.address);
    } finally {
      calloc.free(_flag);
      _flag = nullptr;
    }
  }

  // 让闭包只捕获任务与地址，避免发送持有指针的 worker 或请求对象。
  static Future<T> _run<T>(
    FutureOr<T> Function(MangaNativeBridge) work,
    int address,
  ) => Isolate.run(() async {
    final flag = _WorkerFlag(Pointer.fromAddress(address));
    try {
      return await work(MangaNativeBridge._(flag));
    } finally {
      flag.pointer = nullptr;
    }
  }, debugName: 'MangaNative');
}

// 禁止携带标志的 bridge 再次跨 isolate 传递。
final class _WorkerFlag implements Finalizable {
  _WorkerFlag(this.pointer);
  Pointer<Int32> pointer;
}

/// 同步 FFI 入口。应用应在 [MangaNativeWorker.run] 的回调内使用。
final class MangaNativeBridge {
  const MangaNativeBridge() : _token = null;
  const MangaNativeBridge._(this._token);

  final _WorkerFlag? _token;
  Pointer<Int32> get _flag => _token?.pointer ?? nullptr;

  int get abiVersion => _abiVersion();
  int get supportedFormats => _supportedFormats();
  bool get isCancelled => _isCancelled(_flag);

  List<MangaNativeArchiveEntry> listFile(
    String path, {
    MangaArchiveLimits limits = const MangaArchiveLimits(),
  }) => using((arena) {
    final list = arena<_ArchiveList>();
    _check(
      _archiveListFile(
        _string(path, arena),
        limits._native(arena, _flag),
        list,
        nullptr,
        0,
      ),
    );
    arena.onReleaseAll(() => _archiveListFree(list));
    return List.generate(list.ref.count, (i) {
      final entry = list.ref.entries[i];
      return (
        index: entry.index,
        name: entry.name.toDartString(),
        size: entry.size,
      );
    }, growable: false);
  });

  Uint8List extractEntryToMemory(
    String path,
    int index, {
    MangaArchiveLimits limits = const MangaArchiveLimits(),
  }) => using((arena) {
    final data = arena<Pointer<Uint8>>();
    final length = arena<Size>();
    _check(
      _archiveExtractEntryToMemory(
        _string(path, arena),
        _uint32(index, 'index'),
        limits._native(arena, _flag),
        _flag,
        data,
        length,
        nullptr,
        0,
      ),
    );
    return _takeBytes(data.value, length.value);
  });

  /// 目标必须尚不存在。成功返回写入的字节数。
  int extractEntryToFile(
    String path,
    int index,
    String destination, {
    MangaArchiveLimits limits = const MangaArchiveLimits(),
  }) => using((arena) {
    final written = arena<Uint64>();
    _check(
      _archiveExtractEntryToFile(
        _string(path, arena),
        _uint32(index, 'index'),
        _string(destination, arena),
        limits._native(arena, _flag),
        _flag,
        written,
        nullptr,
        0,
      ),
    );
    return written.value;
  });

  void writeCbz(String destination, List<MangaCbzEntry> entries) =>
      using((arena) {
        final count = _uint32(entries.length, 'entries.length', min: 1);
        final native = arena<_CbzEntry>(count);
        for (var i = 0; i < count; i++) {
          if (isCancelled) {
            throw const MangaNativeException(MangaNativeStatus.cancelled);
          }
          final entry = entries[i];
          native[i]
            ..name = _string(entry.name, arena)
            ..data = _input(entry.data, arena)
            ..length = entry.data.length;
        }
        _check(
          _archiveWriteCbz(
            _string(destination, arena),
            native,
            count,
            _flag,
            nullptr,
            0,
          ),
        );
      });

  MangaNativeImageInfo probeMemory(Uint8List data) => _probe(
    (arena, out) => _imageProbeMemory(
      _input(data, arena),
      data.length,
      _flag,
      out,
      nullptr,
      0,
    ),
  );

  MangaNativeImageInfo probeFile(String path) => _probe(
    (arena, out) =>
        _imageProbeFile(_string(path, arena), _flag, out, nullptr, 0),
  );

  MangaNativeImageInfo _probe(int Function(Arena, Pointer<_ImageInfo>) call) =>
      using((arena) {
        final out = arena<_ImageInfo>();
        _check(call(arena, out));
        final info = out.ref;
        return (
          format: _format(info.format),
          width: info.width,
          height: info.height,
          mode: MangaNativeDecodeMode.values[info.decodeMode],
          exifOrientation: info.exifOrientation,
          isAnimated: info.isAnimated != 0,
          frameCount: info.frameCount,
          hasAlpha: info.hasAlpha != 0,
        );
      });

  MangaDecodedTile decodeTileMemory(
    Uint8List data,
    MangaTileRequest request, {
    MangaNativeDescrambleSpec? descramble,
  }) => _tile((arena, out) {
    final tile = request._native(arena);
    final spec = descramble?._native(arena);
    final bytes = _input(data, arena);
    return spec == null
        ? _imageDecodeTileMemory(bytes, data.length, tile, _flag, out, nullptr, 0)
        : _imageDecodeTileMemoryDescrambled(bytes, data.length, tile, spec, _flag, out, nullptr, 0);
  });

  MangaDecodedTile decodeTileFile(
    String path,
    MangaTileRequest request, {
    MangaNativeDescrambleSpec? descramble,
  }) => _tile((arena, out) {
    final tile = request._native(arena);
    final spec = descramble?._native(arena);
    final file = _string(path, arena);
    return spec == null
        ? _imageDecodeTileFile(file, tile, _flag, out, nullptr, 0)
        : _imageDecodeTileFileDescrambled(file, tile, spec, _flag, out, nullptr, 0);
  });

  MangaDecodedTile _tile(int Function(Arena, Pointer<_DecodedTile>) call) =>
      using((arena) {
        final out = arena<_DecodedTile>();
        _check(call(arena, out));
        final tile = out.ref;
        return (
          pixels: _takeBytes(tile.pixels, tile.byteLength),
          width: tile.width,
          height: tile.height,
          stride: tile.stride,
          format: _format(tile.format),
        );
      });
}

MangaNativeFormat _format(int mask) =>
    MangaNativeFormat.values.singleWhere((format) => format.mask == mask);

// 仅传播结构化状态，不接收含路径或用户输入的第三方诊断串。
void _check(int code) {
  if (code != 0) throw MangaNativeException(MangaNativeStatus.values[code]);
}

Pointer<Utf8> _string(String value, Arena arena) {
  if (value.contains('\x00')) {
    throw const MangaNativeException(MangaNativeStatus.invalidArgument);
  }
  return value.toNativeUtf8(allocator: arena);
}

Pointer<Uint8> _input(Uint8List data, Arena arena) {
  if (data.isEmpty) return nullptr;
  final pointer = arena<Uint8>(data.length);
  pointer.asTypedList(data.length).setAll(0, data);
  return pointer;
}

Uint8List _takeBytes(Pointer<Uint8> data, int length) {
  try {
    return length == 0
        ? Uint8List(0)
        : Uint8List.fromList(data.asTypedList(length));
  } finally {
    _free(data.cast());
  }
}
