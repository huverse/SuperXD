part of '../superxd_manga_native.dart';

// 顺序与 ABI v1 的状态码、格式位和解码模式一致。
enum MangaNativeStatus {
  ok,
  invalidArgument,
  io,
  unsupported,
  corrupt,
  limitExceeded,
  cancelled,
  unsafePath,
  encryptedArchive,
  notFound,
  outOfMemory,
}

final class MangaNativeException implements Exception {
  const MangaNativeException(this.status);
  final MangaNativeStatus status;

  @override
  String toString() => 'MangaNativeException(${status.name})';
}

enum MangaNativeFormat {
  zip,
  tar,
  rar,
  rar5,
  sevenZip,
  jpeg,
  png,
  webp,
  jp2,
  avif,
  jxl;

  int get mask => 1 << index;
}

enum MangaNativeDecodeMode { region, scanline, boundedFull }

final class MangaArchiveLimits {
  const MangaArchiveLimits({
    this.maxEntries = 10000,
    this.maxEntryNameBytes = 1024,
    this.maxEntryBytes = 64 << 20,
    this.maxTotalUncompressedBytes = 2 << 30,
    this.maxExtractBytes,
  });

  final int maxEntries;
  final int maxEntryNameBytes;
  final int maxEntryBytes;
  final int maxTotalUncompressedBytes;
  final int? maxExtractBytes;

  Pointer<_ArchiveLimits> _native(Arena arena, Pointer<Int32> flag) {
    final limits = arena<_ArchiveLimits>();
    limits.ref
      ..maxEntries = _uint32(maxEntries, 'maxEntries', min: 1)
      ..maxEntryNameBytes = _uint32(
        maxEntryNameBytes,
        'maxEntryNameBytes',
        min: 1,
      )
      ..maxEntryBytes = _bytes(maxEntryBytes, 'maxEntryBytes')
      ..maxTotalUncompressedBytes = _bytes(
        maxTotalUncompressedBytes,
        'maxTotalUncompressedBytes',
      )
      ..cancelFlag = flag
      ..maxExtractBytes = maxExtractBytes == null
          ? 0
          : _bytes(maxExtractBytes!, 'maxExtractBytes');
    return limits;
  }
}

typedef MangaNativeArchiveEntry = ({int index, String name, int size});
typedef MangaCbzEntry = ({String name, Uint8List data});

typedef MangaNativeImageInfo = ({
  MangaNativeFormat format,
  int width,
  int height,
  MangaNativeDecodeMode mode,
  int exifOrientation,
  bool isAnimated,
  int frameCount,
  bool hasAlpha,
});

/// 使用原图坐标，旋转与镜像由展示层按 EXIF 处理。
final class MangaTileRequest {
  const MangaTileRequest({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.sampleSize = 1,
    this.premultiplyAlpha = false,
    this.maxOutputBytes = 16 << 20,
    this.maxWorkingBytes = 64 << 20,
  });

  final int x;
  final int y;
  final int width;
  final int height;
  final int sampleSize;
  final bool premultiplyAlpha;
  final int maxOutputBytes;
  final int maxWorkingBytes;

  Pointer<_TileRequest> _native(Arena arena) {
    final request = arena<_TileRequest>();
    request.ref
      ..x = _uint32(x, 'x')
      ..y = _uint32(y, 'y')
      ..width = _uint32(width, 'width', min: 1)
      ..height = _uint32(height, 'height', min: 1)
      ..sampleSize = _uint32(sampleSize, 'sampleSize', min: 1)
      ..premultiplyAlpha = premultiplyAlpha ? 1 : 0
      ..maxOutputBytes = _bytes(maxOutputBytes, 'maxOutputBytes')
      ..maxWorkingBytes = _bytes(maxWorkingBytes, 'maxWorkingBytes');
    return request;
  }
}

// 索引与 SxdDescrambleSpec 各字段的 C 枚举保持一致。
enum MangaNativeLayout { grid, fixedTile, stripHorizontal, stripVertical }
enum MangaNativeMapping { destToSrc, srcToDest }
enum MangaNativeRemainder { keepTrailing, includeInLast }
enum MangaNativeShuffle { explicit, lcg32, xorshift32, mulberry32, md5Strip }
enum MangaNativeTransform { none, flipH, flipV, rot90, rot180, rot270 }

/// 输入为已规范化的 32 位种子或显式置换。逐块变换按目标块序号排列。
final class MangaNativeDescrambleSpec {
  const MangaNativeDescrambleSpec({
    required this.mode,
    this.rows = 0,
    this.cols = 0,
    this.tileWidth = 0,
    this.tileHeight = 0,
    this.slices = 0,
    this.mapping = MangaNativeMapping.destToSrc,
    this.remainder = MangaNativeRemainder.keepTrailing,
    this.algorithm = MangaNativeShuffle.explicit,
    this.seed = 0,
    this.order = const [],
    this.transforms = const [],
  });

  final MangaNativeLayout mode;
  final int rows, cols, tileWidth, tileHeight, slices;
  final MangaNativeMapping mapping;
  final MangaNativeRemainder remainder;
  final MangaNativeShuffle algorithm;
  final int seed;
  final List<int> order;
  final List<MangaNativeTransform> transforms;

  Pointer<_DescrambleSpec> _native(Arena arena) {
    final orderCount = order.length;
    final transformCount = transforms.length;
    final horizontal = mode == MangaNativeLayout.stripHorizontal;
    final vertical = mode == MangaNativeLayout.stripVertical;
    if (orderCount > 4096 || transformCount > 4096 ||
        (horizontal || vertical ? rows != 0 || cols != 0 : slices != 0)) {
      throw const MangaNativeException(MangaNativeStatus.invalidArgument);
    }
    final spec = arena<_DescrambleSpec>();
    spec.ref
      ..mode = mode.index
      ..rows = _uint32(horizontal ? slices : vertical ? 1 : rows, 'rows')
      ..cols = _uint32(vertical ? slices : horizontal ? 1 : cols, 'cols')
      ..tileWidth = _uint32(tileWidth, 'tileWidth')
      ..tileHeight = _uint32(tileHeight, 'tileHeight')
      ..mapping = mapping.index
      ..remainder = remainder.index
      ..algorithm = algorithm.index
      ..seed = _uint32(seed, 'seed')
      ..orderCount = orderCount
      ..transformCount = transformCount
      ..order = orderCount == 0 ? nullptr : arena<Uint32>(orderCount)
      ..transforms = transformCount == 0 ? nullptr : arena<Uint32>(transformCount);
    for (var i = 0; i < orderCount; i++) {
      spec.ref.order[i] = _uint32(order[i], 'order');
    }
    for (var i = 0; i < transformCount; i++) {
      spec.ref.transforms[i] = transforms[i].index;
    }
    return spec;
  }
}

/// pixels 是 Dart 持有的 RGBA8888 副本，stride 单位为字节。
typedef MangaDecodedTile = ({
  Uint8List pixels,
  int width,
  int height,
  int stride,
  MangaNativeFormat format,
});

// FFI 赋值前检查，防止负数与大整数被静默截断为更宽松的预算或另一个条目。
int _uint32(int value, String name, {int min = 0}) =>
    RangeError.checkValueInInterval(value, min, 0xffffffff, name);

int _bytes(int value, String name) =>
    RangeError.checkValueInInterval(value, 1, 0x7fffffffffffffff, name);
