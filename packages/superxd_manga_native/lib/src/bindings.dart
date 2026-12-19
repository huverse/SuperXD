part of '../superxd_manga_native.dart';

// 与 src/sxd_manga_native.h 保持字段顺序和 ABI 宽度一致，size_t 随目标平台变化。
final class _ArchiveLimits extends Struct {
  @Uint32()
  external int maxEntries;
  @Uint32()
  external int maxEntryNameBytes;
  @Uint64()
  external int maxEntryBytes;
  @Uint64()
  external int maxTotalUncompressedBytes;
  external Pointer<Int32> cancelFlag;
  @Uint64()
  external int maxExtractBytes;
}

final class _ArchiveEntry extends Struct {
  external Pointer<Utf8> name;
  @Uint64()
  external int size;
  @Uint32()
  external int index;
}

final class _ArchiveList extends Struct {
  external Pointer<_ArchiveEntry> entries;
  @Uint32()
  external int count;
}

final class _CbzEntry extends Struct {
  external Pointer<Utf8> name;
  external Pointer<Uint8> data;
  @Size()
  external int length;
}

final class _ImageInfo extends Struct {
  @Uint32()
  external int format;
  @Uint32()
  external int width;
  @Uint32()
  external int height;
  @Uint32()
  external int decodeMode;
  @Uint32()
  external int exifOrientation;
  @Uint32()
  external int isAnimated;
  @Uint32()
  external int frameCount;
  @Uint32()
  external int hasAlpha;
}

final class _TileRequest extends Struct {
  @Uint32()
  external int x;
  @Uint32()
  external int y;
  @Uint32()
  external int width;
  @Uint32()
  external int height;
  @Uint32()
  external int sampleSize;
  @Uint32()
  external int premultiplyAlpha;
  @Uint64()
  external int maxOutputBytes;
  @Uint64()
  external int maxWorkingBytes;
}

final class _DescrambleSpec extends Struct {
  @Uint32()
  external int mode;
  @Uint32()
  external int rows;
  @Uint32()
  external int cols;
  @Uint32()
  external int tileWidth;
  @Uint32()
  external int tileHeight;
  @Uint32()
  external int mapping;
  @Uint32()
  external int remainder;
  @Uint32()
  external int algorithm;
  @Uint32()
  external int seed;
  @Uint32()
  external int orderCount;
  @Uint32()
  external int transformCount;
  external Pointer<Uint32> order;
  external Pointer<Uint32> transforms;
}

final class _DecodedTile extends Struct {
  external Pointer<Uint8> pixels;
  @Size()
  external int byteLength;
  @Uint32()
  external int width;
  @Uint32()
  external int height;
  @Uint32()
  external int stride;
  @Uint32()
  external int format;
}

@Native<Uint32 Function()>(symbol: 'sxd_manga_abi_version')
external int _abiVersion();

@Native<Uint32 Function()>(symbol: 'sxd_manga_supported_formats')
external int _supportedFormats();

@Native<Void Function(Pointer<Void>)>(symbol: 'sxd_manga_free')
external void _free(Pointer<Void> ptr);

@Native<Void Function(Pointer<Int32>)>(symbol: 'sxd_manga_cancel')
external void _cancel(Pointer<Int32> flag);

@Native<Bool Function(Pointer<Int32>)>(symbol: 'sxd_manga_is_cancelled')
external bool _isCancelled(Pointer<Int32> flag);

@Native<
  Int32 Function(
    Pointer<Utf8>,
    Pointer<_ArchiveLimits>,
    Pointer<_ArchiveList>,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'sxd_manga_archive_list_file')
external int _archiveListFile(
  Pointer<Utf8> path,
  Pointer<_ArchiveLimits> limits,
  Pointer<_ArchiveList> outList,
  Pointer<Utf8> errBuf,
  int errCap,
);

@Native<Void Function(Pointer<_ArchiveList>)>(
  symbol: 'sxd_manga_archive_list_free',
)
external void _archiveListFree(Pointer<_ArchiveList> list);

@Native<
  Int32 Function(
    Pointer<Utf8>,
    Uint32,
    Pointer<_ArchiveLimits>,
    Pointer<Int32>,
    Pointer<Pointer<Uint8>>,
    Pointer<Size>,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'sxd_manga_archive_extract_entry_to_memory')
external int _archiveExtractEntryToMemory(
  Pointer<Utf8> path,
  int entryIndex,
  Pointer<_ArchiveLimits> limits,
  Pointer<Int32> cancelFlag,
  Pointer<Pointer<Uint8>> outData,
  Pointer<Size> outLen,
  Pointer<Utf8> errBuf,
  int errCap,
);

@Native<
  Int32 Function(
    Pointer<Utf8>,
    Uint32,
    Pointer<Utf8>,
    Pointer<_ArchiveLimits>,
    Pointer<Int32>,
    Pointer<Uint64>,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'sxd_manga_archive_extract_entry_to_file')
external int _archiveExtractEntryToFile(
  Pointer<Utf8> path,
  int entryIndex,
  Pointer<Utf8> destPath,
  Pointer<_ArchiveLimits> limits,
  Pointer<Int32> cancelFlag,
  Pointer<Uint64> outWritten,
  Pointer<Utf8> errBuf,
  int errCap,
);

@Native<
  Int32 Function(
    Pointer<Utf8>,
    Pointer<_CbzEntry>,
    Uint32,
    Pointer<Int32>,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'sxd_manga_archive_write_cbz')
external int _archiveWriteCbz(
  Pointer<Utf8> destPath,
  Pointer<_CbzEntry> entries,
  int entryCount,
  Pointer<Int32> cancelFlag,
  Pointer<Utf8> errBuf,
  int errCap,
);

@Native<
  Int32 Function(
    Pointer<Uint8>,
    Size,
    Pointer<Int32>,
    Pointer<_ImageInfo>,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'sxd_manga_image_probe_memory')
external int _imageProbeMemory(
  Pointer<Uint8> data,
  int length,
  Pointer<Int32> cancelFlag,
  Pointer<_ImageInfo> outInfo,
  Pointer<Utf8> errBuf,
  int errCap,
);

@Native<
  Int32 Function(
    Pointer<Utf8>,
    Pointer<Int32>,
    Pointer<_ImageInfo>,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'sxd_manga_image_probe_file')
external int _imageProbeFile(
  Pointer<Utf8> path,
  Pointer<Int32> cancelFlag,
  Pointer<_ImageInfo> outInfo,
  Pointer<Utf8> errBuf,
  int errCap,
);

@Native<
  Int32 Function(
    Pointer<Uint8>,
    Size,
    Pointer<_TileRequest>,
    Pointer<Int32>,
    Pointer<_DecodedTile>,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'sxd_manga_image_decode_tile_memory')
external int _imageDecodeTileMemory(
  Pointer<Uint8> data,
  int length,
  Pointer<_TileRequest> request,
  Pointer<Int32> cancelFlag,
  Pointer<_DecodedTile> outTile,
  Pointer<Utf8> errBuf,
  int errCap,
);

@Native<
  Int32 Function(
    Pointer<Utf8>,
    Pointer<_TileRequest>,
    Pointer<Int32>,
    Pointer<_DecodedTile>,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'sxd_manga_image_decode_tile_file')
external int _imageDecodeTileFile(
  Pointer<Utf8> path,
  Pointer<_TileRequest> request,
  Pointer<Int32> cancelFlag,
  Pointer<_DecodedTile> outTile,
  Pointer<Utf8> errBuf,
  int errCap,
);

@Native<
  Int32 Function(
    Pointer<Uint8>, Size, Pointer<_TileRequest>, Pointer<_DescrambleSpec>,
    Pointer<Int32>, Pointer<_DecodedTile>, Pointer<Utf8>, Size,
  )
>(symbol: 'sxd_manga_image_decode_tile_memory_descrambled')
external int _imageDecodeTileMemoryDescrambled(
  Pointer<Uint8> data,
  int length,
  Pointer<_TileRequest> request,
  Pointer<_DescrambleSpec> spec,
  Pointer<Int32> cancelFlag,
  Pointer<_DecodedTile> outTile,
  Pointer<Utf8> errBuf,
  int errCap,
);

@Native<
  Int32 Function(
    Pointer<Utf8>, Pointer<_TileRequest>, Pointer<_DescrambleSpec>,
    Pointer<Int32>, Pointer<_DecodedTile>, Pointer<Utf8>, Size,
  )
>(symbol: 'sxd_manga_image_decode_tile_file_descrambled')
external int _imageDecodeTileFileDescrambled(
  Pointer<Utf8> path,
  Pointer<_TileRequest> request,
  Pointer<_DescrambleSpec> spec,
  Pointer<Int32> cancelFlag,
  Pointer<_DecodedTile> outTile,
  Pointer<Utf8> errBuf,
  int errCap,
);
